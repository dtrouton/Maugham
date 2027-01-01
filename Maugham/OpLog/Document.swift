import Foundation
import MaughamCore
import AppKit
import os

// Subsystem from the running bundle id so dev/stable logs separate without
// hardcoding "com.maugham" (tripwire 13 spirit). Mirrors DocumentStore's logger.
// `internal` (not `private`) so the `Document+*.swift` peer extensions can log
// source-of-truth op-append failures through the same facility.
internal let documentLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "Document")

/// Per-manuscript canonical state. Owns its op log + pending buffer +
/// burst scheduler + autosave + conflict detection. The single
/// `displayText` property is the only observed text-state; SwiftUI body
/// re-evaluates against it, and every internal mutation path writes
/// `_displayText` exactly once at the end so updateNSView always sees a
/// consistent (textView, text) pair.
///
/// See docs/superpowers/specs/2026-05-19-document-first-class-oplog-design.md
@MainActor
@Observable
public final class Document {

    // === Public observed state ===
    public private(set) var displayText: String = ""
    public var cursorLocation: Int = 0

    /// True once `close()` has run. A closed Document is ABANDONED by contract:
    /// its `@State` box can stay retained by a dead SwiftUI scene graph
    /// (`StoredLocation<Optional<Document>>` under `GraphHost.sharedGraph` — see
    /// `docs/superpowers/notes/2026-07-02-scene-storage-spike.md`), which we
    /// cannot nil from outside. So `close()` HUSKS the heavy in-memory state
    /// (paragraphs / sequence / displayText / op-log mirror / caches — after the
    /// disk truth is durably written) to make the stranded instance weightless,
    /// and every mutation entry point no-ops (logged) on a closed doc rather than
    /// resurrecting the husk. Mirror of `EditorCoordinator.detach()`.
    public private(set) var isClosed = false

    /// **Whether this Document may still write its `.md`** (F7 fix round,
    /// Denver's ruling 2026-09-23). Cleared by `stopRendering()` when another
    /// device has moved or trashed the piece while it was open here: the file
    /// is no longer at `url`, and an autosave or the flush in `close()` would
    /// put it back there, which is tripwire 14's phantom arriving from another
    /// Mac. The op log and the pending mirror are still written, so no word is
    /// lost; only the derived render is withheld.
    public private(set) var rendersToDisk = true

    /// Stop rendering the `.md` for good. See `rendersToDisk`.
    ///
    /// **Exact: after this returns, nothing writes at `url`.** The autosave
    /// renders and writes off the main actor, so the observable flag alone
    /// would let a write already past its last main-actor check land at the
    /// old path. `renderPermit` is the flag's off-main twin, checked under its
    /// lock immediately before the bytes are written; revoking it waits out
    /// at most the one atomic write holding that lock. Both are flipped here
    /// and nowhere else, so they cannot disagree.
    public func stopRendering() {
        renderPermit.revoke()
        rendersToDisk = false
    }

    /// The off-main twin of `rendersToDisk`. See `stopRendering()`.
    @ObservationIgnored private let renderPermit = RenderPermit()

    /// Recovery spec §4: the read-only partial open. Set only by
    /// `Document.load(recovery: .readOnlyPartial)`; a doc carrying this state
    /// can write NOTHING — every path that reaches `opStore.append` or
    /// `pending.recordChange` refuses through `rejectMutationIfNotWritable`
    /// (or its throwing sibling `requireWritable`, for the entry points that
    /// owe their caller a value), no autosave scheduler exists, and `close()`
    /// husks without flushing, sealing, or clearing.
    ///
    /// The guarantee is held by a CENSUS, not by this sentence:
    /// `ReadOnlyRecoveryTests.test_everyOpLogWriterConsultsTheWritabilityChokePoint`
    /// scans `Document*.swift` and fails on a writer that skips the choke
    /// point, so a mutation entry point added later cannot quietly fall
    /// outside the claim. Its allowlist is the whole set of exemptions.
    public struct ReadOnlyRecoveryState: Equatable, Sendable {
        public let unreadableFiles: [CheckpointLoad.UnreadableFile]
        public init(unreadableFiles: [CheckpointLoad.UnreadableFile]) {
            self.unreadableFiles = unreadableFiles
        }
    }
    public internal(set) var readOnlyRecovery: ReadOnlyRecoveryState?
    public var isReadOnlyRecovery: Bool { readOnlyRecovery != nil }

    /// What the load found this document's history to be MADE OF (signed op
    /// log P1): how many lines of each op-log file this device can vouch for,
    /// how many are merely history, and how many it refused to apply.
    ///
    /// Stamped by BOTH doors — the strict `Document.load` and the read-only
    /// recovery load — because "what is this made of" is a fair question about
    /// a partial view too, and a recovery view is exactly where a writer most
    /// wants the answer. Nil only for a `Document` built by some other route.
    ///
    /// A fact, never a verdict: nothing here decides whether the document may
    /// be opened. `HistoryPane` is what says it out loud, and it says only the
    /// two things a writer can act on knowing — unsigned history, and lines
    /// set aside — never the ordinary unsealed tail.
    ///
    /// **Re-stamped by `handleExternalLogChange` as well as by the load** (P2b):
    /// a stranger's file arriving through sync changes what this document is
    /// made of without producing a single applied op, and a count frozen at
    /// open would have every surface reading it describe a folder that has
    /// moved on.
    public internal(set) var provenance: OpLogProvenance?

    /// **How many lines of THIS device's own files are kept in History** — set
    /// aside or held (P3c Task 3, controller ruling K). Stamped beside
    /// `provenance` from the same load (`OpLogProvenance.ownLinesKeptInHistory`,
    /// whose own-stream slugs the load enumerated), so the editor's standing
    /// line reads a stored Int and never walks the files or the identities.
    public internal(set) var ownLinesKeptInHistory: Int = 0

    /// **Who, among the holders `provenance` is counting, opened THIS piece**
    /// (P3b Task 7, spec §4.5).
    ///
    /// The partition holds a line it cannot judge and a line that started a
    /// piece nobody has claimed under the very same holder string, and only
    /// the walk knows which is which (`AmendmentPermits.recordStartedAPiece`).
    /// It is a fact about this DOCUMENT — the question is *is this piece hers*
    /// — so it is stamped here beside the counts rather than on a file's own
    /// provenance, and the docId it is about is this document's.
    ///
    /// Re-stamped by `handleExternalLogChange` for `provenance`'s reason: her
    /// first paragraph of a new chapter ARRIVES through sync, which produces
    /// no applied op at all. Empty for every book that has narrowed nobody.
    public internal(set) var startedAPiece: Set<String> = []

    /// **The holders among `startedAPiece` whose piece had been TAKEN from
    /// them** (P3b smoke F9, Q1) — the walk's own answer
    /// (`AmendmentPermits.whoKeptWritingInATakenPiece`), stamped beside it for
    /// the same reason, so History's banner can say the truth on a draw.
    public internal(set) var keptWritingInATakenPiece: Set<String> = []

    /// The pending file `load` found but could not recover (RULING-54,
    /// M9-OL-010): un-bursted keystrokes from a crashed session, already
    /// preserved in the quarantine record. Stamped by `Document.load` and
    /// CONSUMED ONCE by the first window-bound surface (EditorHost), which
    /// posts the document notice — load itself must not post, because a
    /// windowless post is dropped by the receive helpers' liveness guard and
    /// the writer is never told. A load that never binds a window (an MCP
    /// statement flow) leaves the stamp unconsumed; the quarantine record is
    /// the durable truth either way.
    public struct PendingRecoveryFailure: Equatable, Sendable {
        /// Why the file was not folded — the two are different facts and the
        /// writer is owed different sentences. RULING-54's case is *we could
        /// not read it, and what could be salvaged is in a quarantine record*;
        /// P3a Task 8's is *we read nothing and touched nothing, because this
        /// Mac may not write this piece yet* — where saying anything was set
        /// aside would be untrue.
        public enum Cause: Equatable, Sendable {
            case unreadable
            case notPermitted
        }
        public let name: String
        public let reason: String
        public let cause: Cause
        public init(name: String, reason: String, cause: Cause = .unreadable) {
            self.name = name
            self.reason = reason
            self.cause = cause
        }
    }
    public internal(set) var unrecoveredPendingFailure: PendingRecoveryFailure?

    /// **What this device's own hand may write into THIS document** (P3a Task
    /// 8), resolved once by `Document.load` and asked by every emission the
    /// load path or a derivation makes on its own account.
    ///
    /// Stamped rather than asked per op for the reason `provenance` is: the
    /// answer costs a registry read and (only where it could matter) a manifest
    /// decode, and a document emits many lines. Every `Document` built any
    /// other way — the read-only recovery view, a direct construction in a test
    /// — carries `.unrestricted`, which is the whole book, from the start, and
    /// is exactly what every project on disk before P3 means.
    internal private(set) var localWritePermit: LocalWritePermit = .unrestricted

    /// **The one setter for the stamp** (P3c Task 2). The load stamps it once;
    /// the posture door (`DocumentStore+Posture.swift`) re-stamps every open
    /// document on each trust change, so a demotion arriving mid-session stops
    /// `mayWriteThePendingFile`, the task anchors, the rebalance and the
    /// automation guard at the next keystroke — and a promotion restores them
    /// — with no reopen. Both callers take the value from
    /// `OpLogStore.localWritePermit`, the one builder (tripwire 46).
    internal func stamp(localWritePermit permit: LocalWritePermit) {
        self.localWritePermit = permit
    }

    /// How many external re-reads got past the echo guard — applied a change
    /// another hand made (P3c plan 2, ruling H fix round 2). The posture door
    /// reads it to re-stamp Option A only after such a re-read; an echo of
    /// this device's own append leaves it where it was.
    @ObservationIgnored internal var externalChangesApplied = 0

    /// Test-observable: how many times Option A's re-stamp asked the builder.
    @ObservationIgnored internal private(set) var starterRestampsForTesting = 0

    /// **Option A's stamp follows the lines** (P3c plan 2, controller ruling
    /// H) — asked by the posture door (`DocumentStore
    /// .withPostureFollowingReStamp`) after an external re-read that applied a
    /// change, in the same main-actor turn as the door's own epoch bump (plan
    /// 1's ruling AG: the stamp and the drawn answer change together).
    ///
    /// `writesAsItsStarter` turns on whether a book author has written this
    /// piece's text — a fact about its LINES, which is exactly what an
    /// external re-read brings in. The load and a trust change are the only
    /// other re-stamps, and neither fires when a root's burst syncs in; without
    /// this her editor would keep offering words the same re-read has just
    /// started setting aside. Asked only of a stamp that carries the arm, so
    /// every other Document pays nothing. The builder is the one builder
    /// (tripwire 46), asked exactly as the load asks it.
    ///
    /// **And the yield's arm too** (Ruling U, carried in P3 plan 3): a book
    /// author's hand over a piece somebody else started carries
    /// `unsettledStarter` only while nobody has written its text
    /// (`unownedPiece` → `.nobodyHasWrittenItsText`) — the same fact about
    /// its lines, so another book author's text arriving lifts the root's
    /// yield at this re-read rather than at the next trust change. The cost
    /// is one `unownedPiece` walk per applied re-read, on stamped documents
    /// only.
    internal func restampWhereItsStarterArmMayHaveClosed() {
        guard localWritePermit.writesAsItsStarter
            || localWritePermit.unsettledStarter != nil else { return }
        starterRestampsForTesting += 1
        let projectURL = opStore.projectURL
        let docId = self.docId
        // One manifest read for the class and the starter (P3 plan 3 Task 6).
        stamp(localWritePermit: opStore.localWritePermit(
            as: localWritePermit.actor,
            placement: ManifestPlacement(docId: docId, in: projectURL)))
    }

    /// **Whose annotation it is** (P3a Task 6, spec §4.2) — resolved once by
    /// `Document.load`, beside `localWritePermit` and for its reason.
    ///
    /// The annotation projection is rebuilt on every invalidation, which
    /// includes the burst boundary, so the rule cannot be resolved there: the
    /// answer costs a registry read and a P256 verify per record. Every
    /// `Document` built any other way carries `honourEverything`, which is what
    /// the deriver did before P3a.
    internal var annotationAmendments: AnnotationAmendments = .honourEverything

    /// **What the seal over each note's creation line says** (shell p5
    /// Task 1), as the last load or re-read read it (`LineSigners`). Assigned
    /// whole by each read through `adoptSealReadings(_:)`, never edited.
    ///
    /// Not observed: a change bumps `annotationsVersion`, which is what a
    /// surface keys its redraw on.
    @ObservationIgnored internal private(set) var noteSealReadings: [String: SealReading] = [:]

    /// The notes THIS Document appended, under what their seal WILL say —
    /// first-hand, so a new note's owner is known before that seal lands: the
    /// actor whose stream (and key) it went to, or `.uncovered` where that
    /// key cannot sign and no seal will ever come. Consulted only while the
    /// read has no covering seal to report; dropped once one does.
    @ObservationIgnored internal var noteSealReadingsAppendedHere: [String: SealReading] = [:]

    /// **Whose note this is** — the one answer the margin asks
    /// (`NoteOwner.of`, the one reader of a note's stamp, and only where no
    /// seal covers its line). A seal always wins; `.unknown` is never mine.
    func noteOwner(_ annotation: Annotation) -> NoteOwner {
        NoteOwner.of(sealReading(annotation.id), stampedBy: annotation.author)
    }

    /// The seal reading for one note: the read's, unless it has no covering
    /// seal yet and this Document appended the note itself.
    internal func sealReading(_ annotationId: String) -> SealReading? {
        let read = noteSealReadings[annotationId]
        guard read == nil || read == .uncovered else { return read }
        return noteSealReadingsAppendedHere[annotationId] ?? read
    }

    /// **Take a load's or re-read's readings** (fix round 1, I-2 and M-6).
    /// A first-hand entry the read now covers with a seal is dropped — the
    /// seal is the answer from here on, even where it disagrees. Answers
    /// whether any note's reading changed, so a re-read that applied no new
    /// op (a seal-only arrival, a retirement) still invalidates the marks.
    @discardableResult
    internal func adoptSealReadings(_ readings: [String: SealReading]) -> Bool {
        let ids = Set(noteSealReadings.keys).union(readings.keys)
            .union(noteSealReadingsAppendedHere.keys)
        let before = ids.map { sealReading($0) }
        noteSealReadings = readings
        for (id, reading) in readings where reading != .uncovered {
            noteSealReadingsAppendedHere[id] = nil
        }
        return ids.map { sealReading($0) } != before
    }

    /// **Whether this Document's pending file is this Document's to spend**
    /// (P3a Task 8).
    ///
    /// A load that may not write this piece's manuscript text declines to READ
    /// the pending file at all — a buffer with something in it is a buffer the
    /// next close turns into an op — and a Document that declined to read it
    /// must not write over it either. `close()` would otherwise delete it
    /// (Issue 2a's clean-close rule) and `performAutosave` would overwrite it
    /// with an empty mirror, both of which spend the writer's un-bursted
    /// keystrokes on a session that never recovered them.
    ///
    /// Derived from the stamped permit rather than remembered separately, so
    /// the condition that declined the read and the condition that declines the
    /// write are the same expression and cannot drift apart.
    internal var mayWriteThePendingFile: Bool { mayWriteItsText }

    /// **May this device's own hand write this document's text?** (P3c
    /// whole-branch fix wave, C1) — the one question every out-of-editor
    /// manuscript writer (project Replace, the rename's wiki-link sweep) asks
    /// of a `Document` it holds before `setFullText`. A burst's EMISSION is
    /// deliberately not permit-guarded — the editor's membrane is in front of
    /// the keystroke — so a writer that reaches `setFullText` from outside the
    /// editor must ask first, or it signs text every read then sets aside.
    /// The stamp is the answer the load made and every trust change re-stamps.
    internal var mayWriteItsText: Bool {
        localWritePermit.allows(.op(.typingBurst)) == .yes
    }

    /// Consume-once: returns the failure and marks it delivered, so a second
    /// surface cannot re-post the same notice.
    public func consumePendingRecoveryFailure() -> PendingRecoveryFailure? {
        defer { unrecoveredPendingFailure = nil }
        return unrecoveredPendingFailure
    }

    // === Internal state ===
    // Several of these are `internal` rather than `private` because the
    // method bodies that touch them live in `Document+*.swift` peer
    // extensions (Swift has no cross-file same-type `private`). They remain
    // logically private to the Document type cluster.
    internal let url: URL
    public let docId: String
    internal let device: String
    internal let session: String
    private let presenter: NSFilePresenter?
    internal let opStore: OpLogStore
    internal let pending: PendingBuffer
    internal let burstScheduler: BurstScheduler

    internal var paragraphs: [String: String]
    internal var sequence: [String]

    /// Snapshot of "the last bytes we know are on disk, because we put them
    /// there." Used by `handleExternalDiskChange` to skip echoes: when the
    /// presenter fires after our own autosave or our own ingest, `diskMd`
    /// will equal `lastDiskEcho.bytes` and the change is a no-op.
    ///
    /// Mutation is restricted to the autosave path — see
    /// `EchoState.afterWrite(bytes:)`. Anything else trying to assign here is a
    /// contract violation; the typed wrapper exists specifically to keep that
    /// surface small.
    internal var lastDiskEcho: EchoState

    internal var _annotationsCache: [Annotation] = []
    internal var _annotationsCacheValid: Bool = false
    public internal(set) var annotationsVersion: Int = 0

    // Task cache mirrors the annotation cache pattern. Invalidated alongside
    // every annotation invalidation site so paragraph mutations, lifecycle
    // ops, and external-log merges all refresh task derivation too.
    // See `docs/superpowers/specs/2026-05-23-tasks-design.md` §6.
    internal var _tasksCache: [WriterTask] = []
    internal var _tasksCacheValid: Bool = false
    public internal(set) var tasksVersion: Int = 0

    /// Re-entrancy guard for `rebuildTasksCache`. Appending rebalance ops
    /// triggers `invalidateTasksCache()` (rebalance ops are
    /// `.taskPriorityChange`, an invalidating kind). Without this guard the
    /// next `tasks(filter:)` call would rebuild again. The rebalance is
    /// mathematically idempotent (next derive emits zero rebalance ops since
    /// priorities are now well-spaced), so this guard makes the invariant
    /// *enforceable in tests* — not because there's a correctness hole.
    internal var _isRebuildingTasks: Bool = false

    /// Mirror of every op append for synchronous annotation derivation.
    /// Populated at load(...) with the result of opStore.load, then kept
    /// in sync by every mutation path that calls opStore.append.
    internal var _opLogMirror: [Op] = []

    /// `restoreStanding`'s memo (P3 plan 3 Task 5), keyed by annotation id.
    /// Ignored by observation: it is filled from inside a view's `body`.
    @ObservationIgnored internal var restoreStandingMemo: [String: RestoreStanding] = [:]

    /// Test-observable: how many times `restoreStanding` walked rather than
    /// answering from its memo.
    @ObservationIgnored internal var restoreStandingWalksForTesting = 0

    /// `maughamNotes()`'s memo (told-not-silent plan 2, Task 4): its inputs
    /// are the mirror and the amendment table, `restoreStandingMemo`'s own.
    /// Kept across a local typing line that cannot make a note (`appendToMirror`).
    @ObservationIgnored internal var maughamNotesMemo: MaughamNoteMemo?

    /// `revertRefusals()`'s memo (review M5a; tripwire 4: the Settled
    /// section asks it in `body`). Its inputs are the mirror (cleared with
    /// `restoreStandingMemo`, below), and the page's order and `liveHomes`
    /// (the memo's key: a join or split typed and not yet saved changes
    /// them), and `watch`, the words an answer turns on where an accept split
    /// or emptied its paragraph (never the page's: a copy of `paragraphs`
    /// held here would be copied whole by the next keystroke). Ignored by
    /// observation: it is filled from inside a `body`.
    @ObservationIgnored internal var revertRefusalsMemo:
        (sequence: [String], homes: ParagraphHomes, watch: RevertWatch?,
         refused: [String: SuggestionSplice.Reshaped], bringsBack: Set<String>)?

    /// The log's half of those answers, kept until the log changes: a Return
    /// changes the page's order and re-reads the page alone.
    @ObservationIgnored internal var revertLog: RevertLog?

    /// Test-observable: the lines and paragraphs those answers read.
    @ObservationIgnored internal var revertWorkForTesting = 0

    /// Test-observable: how many times `revertRefusals` walked the page
    /// rather than answering from its memo.
    @ObservationIgnored internal var revertRefusalsWalksForTesting = 0

    /// **Clear `restoreStanding`'s memo** — called at every site that assigns
    /// or appends to `_opLogMirror` or assigns `annotationAmendments` (P3 plan
    /// 3 Task 5). A site that changes either without calling this leaves a
    /// stale Restore drawn on the Deleted row. Maugham's notes are worked out
    /// from the same two inputs, so their memo is cleared here too, as is
    /// `revertRefusals`'s.
    internal func invalidateRestoreStandingMemo() {
        restoreStandingMemo.removeAll()
        maughamNotesMemo = nil
        revertRefusalsMemo = nil
        revertLog = nil
    }

    /// The ONE mirror-append (RULING-36: the timeline is the writer's own,
    /// under any clock). `handleExternalLogChange` replaces the mirror with a
    /// sorted merge; a LOCAL op minted after that sorts before a merged-in
    /// peer op from an ahead clock, and a raw append would leave the mirror
    /// unsorted — `currentFoldBasis`'s "last is newest" premise false, and a
    /// rewind prefix rendering the peer's text (M5-AN-046/047). Normal appends
    /// (monotonic local ULIDs) stay O(1); the re-sort runs only in the skew
    /// case the invariant exists to survive.
    ///
    /// Maugham's notes keep their memo across a local typing line that sorts
    /// last and cannot make one (`MaughamNoteMemo.advanced`, Task 7 fix round
    /// 1; ruling R8): a flush that names no noted paragraph costs no derive.
    internal func appendToMirror(_ op: Op) {
        #if DEBUG
        warmNoteMemoForCheck()
        #endif
        let sortsLast = _opLogMirror.last.map { $0.opId < op.opId } ?? true
        let notes = sortsLast ? maughamNotesMemo?.advanced(by: op) : nil
        seenLinesFolded.add(op.opId)
        if mergesInFlight > 0 { writtenDuringMerge.append(op) }
        if let last = _opLogMirror.last, op.opId < last.opId {
            _opLogMirror.append(op)
            _opLogMirror.sort { $0.opId < $1.opId }
        } else {
            _opLogMirror.append(op)
        }
        invalidateRestoreStandingMemo()
        if let notes {
            maughamNotesMemo = notes
            #if DEBUG
            checkKeptNoteMemo(notes, after: op)
            #endif
        }
        noteWritten(op)
    }

    // MARK: - Step 2: what this Document's lines say about membership (#162)
    //
    // A paragraph leaves the text only by a line that names it in `removed`,
    // with the change it saw last as its witness; a line names the ids it
    // mints in `created` (spec 2026-12-03-paragraph-order-step2-design.md,
    // rules 1–3). These four are how a writer here knows what to name.

    /// The log's re-mint aliases (`DerivedState.aliases`) as this Document
    /// last took the log in: a copy id → the original it lands on.
    @ObservationIgnored internal var aliases: [String: String] = [:]

    /// Where each id's attachments live (`DerivedState.homes`: the aliases,
    /// then the joins that hold, and split halves) as this Document last took
    /// the log in; a note's paragraph and an Accept's target read it.
    /// Lifecycle: `aliases`'s. Set only by `takeIn` (the load, a merge, a read
    /// of the log after a merge's own line); a burst this Document writes, a
    /// flush and `applyExternalText` leave it as it was (a join typed here is
    /// not in it until the log is taken in again); a crash loses nothing, the
    /// next load derives it from the log.
    @ObservationIgnored internal var homes: ParagraphHomes = .none

    /// **The joins and splits this Document's own lines wrote since it last
    /// took the log in** (plan 2a Task 6): absorbed → survivor and the line
    /// that wrote the join (a Revert asks whether it is newer than the
    /// accept, review I1), and each split with the line that wrote it. `homes` is the log as last taken
    /// in, so without these a note on a paragraph joined here would show on
    /// a paragraph off the page, and the sweep would archive it, until the
    /// next merge. Lifecycle: added to by `noteWritten` (every rule-5 line
    /// this Document appends); a `restored` mark on a later own line drops
    /// the join of that paragraph; emptied by `takeIn` (load, merge,
    /// adoption), whose `homes` then holds them; a flush and
    /// `applyExternalText` leave them; a crash loses nothing (the next load
    /// derives them). Read only by `liveHomes`.
    @ObservationIgnored internal var joinsWrittenSinceTakeIn: [String: (into: String, line: String)] = [:]
    @ObservationIgnored internal var splitsWrittenSinceTakeIn: [(from: String, into: String, line: String)] = []
    /// **The guesses this Document's own lines wrote since it last took the
    /// log in** (plan 2a Task 7), as the joins above and for their reason:
    /// each guessed removal naming a successor (left out → successor, line)
    /// and each id marked `guessed` (→ line). Lifecycle: added to by
    /// `noteWritten`; a `restored` mark on a later own line drops that
    /// paragraph's; emptied by `takeIn`; a flush and `applyExternalText`
    /// leave them; a crash loses nothing. Read only by `liveHomes`.
    @ObservationIgnored internal var guessedOutWrittenSinceTakeIn: [String: (into: String, line: String)] = [:]
    @ObservationIgnored internal var guessedWrittenSinceTakeIn: [String: String] = [:]

    /// **The paragraphs a merge took off this page while the writer's typing
    /// in them was unsaved, because a peer's holding join absorbed them**
    /// (review I4; re-review N2 keys the removal door's skip on this, not on
    /// "the log's joins absorbed it", which would also cover the writer's
    /// own join once undone). Lifecycle: filled by the merge
    /// (`handleExternalLogChange`, `unsavedInAbsorbed`); an id is spent when
    /// a line this Document writes carries its change (`noteWritten`: the
    /// burst, or a merge's own flush). A merge adds afresh; a flush that
    /// writes nothing of an id leaves it; a crash loses it with the buffer's
    /// Document (the recovery reads the pending file, and never skips);
    /// `applyExternalText` leaves it (no write).
    @ObservationIgnored internal var takenOffByAMerge: Set<String> = []

    /// **Where each id's attachments live on this page now** (plan 2a Task
    /// 6): `homes`, plus the joins and splits this Document wrote since
    /// (`joinsWrittenSinceTakeIn`) and those it holds unwritten
    /// (`PendingBuffer.joins`/`.splits`, the joins resolved as the line will
    /// write them, `resolvedJoins`; a pending split only where its half is on
    /// this page, as the line writes it: a half that left before the flush
    /// cut nothing a reader needs). What a note's paragraph, an Accept's
    /// target and the sweep read, so a joined paragraph's notes are on its
    /// survivor at once and the sweep archives none of them. `homes` itself
    /// when there is nothing of this Document's own (no cost).
    internal var liveHomes: ParagraphHomes {
        let pendingJoins = pending.joinMarks(), pendingSplits = pending.splitMarks()
        let pendingGuesses = pending.guessMarks()
        guard !(joinsWrittenSinceTakeIn.isEmpty && splitsWrittenSinceTakeIn.isEmpty
                && pendingJoins.isEmpty && pendingSplits.isEmpty && pendingGuesses.isEmpty
                && guessedOutWrittenSinceTakeIn.isEmpty && guessedWrittenSinceTakeIn.isEmpty) else { return homes }
        let page = Set(sequence)
        var joins = joinsWrittenSinceTakeIn.mapValues(\.into)
        var joinLines = joinsWrittenSinceTakeIn.mapValues(\.line)
        for (absorbed, survivor) in Document.resolvedJoins(pendingJoins, keeps: page.contains) {
            joins[absorbed] = survivor
            joinLines[absorbed] = nil  // not written yet: newer than every line
        }
        var splits: [(from: String, into: String, line: String?)] =
            splitsWrittenSinceTakeIn.map { ($0.from, $0.into, $0.line) }
        for (half, from) in pendingSplits.sorted(by: { $0.key < $1.key }) where page.contains(half) {
            splits.append((from: from, into: half, line: nil))
        }
        // The fallback's guesses (Task 7), written and not yet: a successor
        // only where it stands on this page, as the line writes it.
        var guessedOut = guessedOutWrittenSinceTakeIn.map { (id: $0.key, into: $0.value.into, line: Optional($0.value.line)) }
        for (id, into) in pendingGuesses.removed where !into.isEmpty && page.contains(into) && !page.contains(id) {
            guessedOut.append((id: id, into: into, line: nil))
        }
        var guessed = guessedWrittenSinceTakeIn.map { (id: $0.key, line: Optional($0.value)) }
        // As the line writes them: only beside a guessed removal still owed.
        if pendingGuesses.removed.keys.contains(where: { !page.contains($0) }) {
            for id in pendingGuesses.guessed where page.contains(id) { guessed.append((id: id, line: nil)) }
        }
        return homes.adding(joins: joins, joinLines: joinLines, splits: splits, order: sequence, guessedOut: guessedOut, guessed: guessed)
    }

    /// A merge's adoption of the log that could not run yet: the next burst
    /// that leaves nothing unwritten runs it (`adoptTheLogIfSettled`).
    @ObservationIgnored internal var _adoptionOwed = false
    /// The words of each copy a words-only re-mint left unmatched
    /// (`DerivedState.unmatchedCopies`), as its re-mint wrote them, keyed by
    /// the copy's id. A copy aliases onto an original only when the original
    /// shows its words, so a burst giving a paragraph one of these words may
    /// make an alias of the writer's OWN line (`ownLineMayAlias`).
    @ObservationIgnored internal var unmatchedCopyWords: [String: String] = [:]
    /// Test-observable: how many times the adoption derived the log.
    @ObservationIgnored internal var adoptionDerivesForTesting = 0

    /// **Where the safety net reports** (RULING-69, design Part 5): words a
    /// merge or its adoption took off the page with nothing to explain it
    /// (`UnexplainedLoss`). `DocumentStore.register` hands it the session's
    /// `UnexplainedLossStore`; with none, the net does not look.
    @ObservationIgnored internal var unexplainedLossSink: (@MainActor ([UnexplainedLoss.Lost]) -> Void)?
    /// The lines merges brought in since the last adoption: what the
    /// adoption's net reads as arrived (`adoptTheLogIfSettled`).
    @ObservationIgnored internal var arrivedSinceAdoption: [Op] = []
    /// The paragraphs and lines that departed for trust (RULING-67) at the
    /// merges since the last adoption, carried to the adoption's net with
    /// `arrivedSinceAdoption` (Task 7/8 fix round, I1 at the adoption).
    @ObservationIgnored internal var departedSinceAdoption: (ids: Set<String>, lines: [Op]) = ([], [])
    /// Test seam: plants a fault in the order a merge or an adoption is about
    /// to show, so a test can see the net catch it. Nil in production.
    @ObservationIgnored internal var publishedStateWillChangeForTesting: ((inout [String]) -> Void)?
    /// Test-observable: full derives of the log run ON THE MAIN ACTOR by a
    /// merge, its burst's adoption included (final review F3, I1).
    @ObservationIgnored internal var mainActorDerivesForTesting = 0

    /// Each paragraph's latest change as this Document knows it: the log's
    /// `DerivedState.latestChange` when it last took the log in, advanced by
    /// every step-2 line it writes. A removal's witness.
    @ObservationIgnored internal var latestChange: [String: String] = [:]

    /// The paragraphs the log holds, as this Document last took the log in or
    /// wrote an order: the basis a line's removals are measured from (those
    /// ids minus the ids its order names).
    @ObservationIgnored internal var orderTakenIn: [String] = []

    /// **What a render of this page vouches for its order and membership**
    /// (plan 2a Task 5b; `RenderIds.order`): the line whose order stands and
    /// the removal holding off each paragraph held off, by root. Lifecycle:
    /// set whole by `takeIn` (load, merge, adoption) from the derived
    /// `orderVouch`; advanced by `noteWritten` for every step-2 line this
    /// Document writes (a line that arranges becomes the witness; its
    /// removals are added; a paragraph it restores leaves the list); read by
    /// `runAutosave` only. A flush and `applyExternalText` leave it; a crash
    /// loses nothing (the next load derives it).
    @ObservationIgnored internal var orderVouch: Op.VouchedOrder?

    /// Every paragraph id a line this Document has read or written gives
    /// text. It only grows: a paragraph whose lines departed (RULING-67) is
    /// not new when the writer types in it, so the line does not mark it
    /// `created` and it stays out (spec rule 2a). An id outside it is a mint.
    @ObservationIgnored internal var idsGivenText: Set<String> = []

    /// The witness a paragraph taken out here had when the merge that
    /// followed arrived, kept until a line writes the removal: the deletion
    /// saw that change, not the peer's words the merge brought (RULING-68).
    @ObservationIgnored internal var removalWitnesses: [String: String] = [:]

    /// The ids Remove This One took out that the next line removes exactly
    /// (`Op.Removal.isExact`: that id only, never its original through a
    /// later alias). Set by the press before its delete; spent when a line
    /// writes the removal (`noteWritten`).
    @ObservationIgnored internal var exactRemovals: Set<String> = []

    /// A step-2 line this Document wrote: its words are the latest it knows,
    /// its removals are spent, and its order is what the log now holds.
    /// Keyed by the root a copy id means (`aliases`), as the log keys it:
    /// a later removal of the original is witnessed by the copy's newest
    /// line, not the original's older one (final review R2-1).
    ///
    /// A copy this line removes exactly while it aliases onto an original
    /// (`ParagraphMembership.exactAliased`) is that id alone: its change is
    /// not the original's newest, and its removal leaves the original, and
    /// the original's witness, standing (plan 5 Task 5 fix round 2).
    private func noteWritten(_ op: Op) {
        guard op.orderRule != nil else { return }
        let exactAliased = Deriver.exactAliased(op, aliases: aliases)
        for change in op.changes {
            takenOffByAMerge.remove(change.paragraphId)
            idsGivenText.insert(change.paragraphId)
            if exactAliased.contains(change.paragraphId) { continue }
            latestChange[aliases[change.paragraphId] ?? change.paragraphId] = op.opId
        }
        // The joins and splits this line records stand in the log from now;
        // until the log is taken in again they are this Document's to read
        // (`liveHomes`). A paragraph it brings back is no longer joined.
        if (op.orderRule ?? 0) >= Op.recordedOrderRule {
            for removal in op.removed ?? [] where !removal.isGuess {
                if let into = removal.into { joinsWrittenSinceTakeIn[removal.paragraphId] = (into, op.opId) }
            }
            for removal in op.removed ?? [] where removal.isGuess {
                if let into = removal.into { guessedOutWrittenSinceTakeIn[removal.paragraphId] = (into, op.opId) }
            }
            for id in op.guessed ?? [] { guessedWrittenSinceTakeIn[id] = op.opId }
            for split in op.splits ?? [] {
                splitsWrittenSinceTakeIn.append((from: split.from, into: split.into, line: op.opId))
            }
        }
        for id in op.restored ?? [] {
            joinsWrittenSinceTakeIn[id] = nil
            guessedOutWrittenSinceTakeIn[id] = nil
        }
        if op.sequence != nil { arrangedFromOverride = nil }
        for removal in op.removed ?? [] {
            exactRemovals.remove(removal.paragraphId)
            if exactAliased.contains(removal.paragraphId) {
                removalWitnesses[removal.paragraphId] = nil
                continue
            }
            let root = aliases[removal.paragraphId] ?? removal.paragraphId
            latestChange[root] = nil
            removalWitnesses[root] = nil
            removalWitnesses[removal.paragraphId] = nil
        }
        if let order = op.sequence { orderTakenIn = order }
        noteVouchedOrder(op)
    }

    /// `orderVouch` after this Document's own step-2 line `op` (its
    /// lifecycle is on the property). A stand-in witness is a line that
    /// moves the prose, as in the cold fold (#173 V1).
    private func noteVouchedOrder(_ op: Op) {
        let root: (String) -> String = { [aliases] in aliases[$0] ?? $0 }
        var held: [String: Op.VouchedRemoval] = [:]
        for r in orderVouch?.removed ?? [] { held[r.paragraphId] = r }
        let exactAliased = Deriver.exactAliased(op, aliases: aliases)
        let mirror = _opLogMirror
        for removal in op.removed ?? [] where !exactAliased.contains(removal.paragraphId) && !removal.isExact {
            let records = (op.orderRule ?? 0) >= Op.recordedOrderRule
            let witness = Op.VouchedRemoval.standInWitness(removal.witness, line: op, paragraph: root(removal.paragraphId),
                                                      ops: mirror,
                                                      applies: { Deriver.appliesToManuscript(mirror[$0].kind) },
                                                      root: root)
            held[root(removal.paragraphId)] = Op.VouchedRemoval(
                paragraph: root(removal.paragraphId), line: op.opId, witness: witness,
                into: records ? removal.into.map(root) : nil, guess: records && removal.isGuess)
        }
        for id in op.restored ?? [] { held[root(id)] = nil }
        var witness = orderVouch.map { ($0.witness, $0.device) }
        if op.arranges(aliases: aliases) { witness = (op.opId, op.device) }
        guard let witness else { orderVouch = nil; return }
        orderVouch = Op.VouchedOrder(witness: witness.0, device: witness.1,
                                     removed: held.values.sorted { $0.paragraphId < $1.paragraphId })
    }

    /// Take in what the log derives (the load, a merge, a read of the log
    /// after a merge's own line).
    internal func takeIn(_ state: Deriver.DerivedState, ops: [Op]) {
        latestChange = state.latestChange
        orderTakenIn = state.sequence
        aliases = state.aliases
        homes = state.homes
        orderVouch = state.orderVouch
        joinsWrittenSinceTakeIn = [:]
        splitsWrittenSinceTakeIn = []
        guessedOutWrittenSinceTakeIn = [:]
        guessedWrittenSinceTakeIn = [:]
        unmatchedCopyWords = Document.copyWords(state.unmatchedCopies, in: _opLogMirror)
        for op in ops { for change in op.changes { idsGivenText.insert(change.paragraphId) } }
        let held = Set(orderTakenIn)
        removalWitnesses = removalWitnesses.filter { held.contains($0.key) }
    }

    /// Before a merge: each paragraph taken out here and not yet written
    /// keeps the witness it had, whatever the merge brings.
    internal func holdRemovalWitnesses() {
        let live = Set(sequence)
        for id in orderTakenIn where !live.contains(id) && removalWitnesses[id] == nil {
            if let witness = latestChange[id] { removalWitnesses[id] = witness }
        }
    }

    /// The removals a line carrying `changes` and ordering the text as
    /// `order` carries: each paragraph the log holds that `order` leaves out,
    /// witnessed by the change this Document held as its latest — this very
    /// line (`opId`) when it also carries the writer's own unwritten words for
    /// it. A paragraph made and taken out again before any line was written
    /// (a Return typed away) is in the line's changes only, and the line takes
    /// it out the same way: its words reach the history, never the text.
    ///
    /// **Through the aliases** (Task 4 fix round 2). A re-minted copy's id
    /// means its original in the log (`aliases`). Every id taken out is
    /// resolved to its root first: where the root is still in `order`, the
    /// writer took out a duplicate and the line removes nothing; otherwise the
    /// removal names the root, once, so deleting a lone copy still sticks.
    /// The removals for this Document's next line: `removals(leavingOut:…)`
    /// over the order it last took in, its latest changes, its aliases and
    /// the witnesses it holds.
    internal func removals(
        leavingOut order: [String], changes: [Op.ParagraphChange], opId: String,
        joins: [String: String] = [:], guesses: [String: String] = [:]
    ) -> [Op.Removal] {
        Document.removals(
            leavingOut: order, changes: changes, opId: opId, basis: orderTakenIn,
            latestChange: latestChange, aliases: aliases, heldWitnesses: removalWitnesses,
            exact: exactRemovals.union(unmatchedCopyWords.keys), joins: joins, guesses: guesses,
            absorbedByTheLog: { [takenOffByAMerge] in takenOffByAMerge.contains($0) })
    }

    /// **Where each pending join's words stand on a page** (plan 2a Task 6):
    /// each absorbed id → the paragraph its words went into, followed through
    /// the other pending joins (A into B, then B into C before one line: A's
    /// words are in C) to one the page keeps (`keeps`). A join whose way ends
    /// at a paragraph the page does not keep (its survivor deleted before the
    /// flush) is no join: the absorbed paragraph's removal is plain.
    /// One answer for the line (`removals`) and the live notes (`liveHomes`).
    internal nonisolated static func resolvedJoins(
        _ joins: [String: String], keeps: (String) -> Bool
    ) -> [String: String] {
        var out: [String: String] = [:]
        for (absorbed, survivor) in joins {
            var at = survivor, seen: Set<String> = [absorbed]
            while !keeps(at), seen.insert(at).inserted, let next = joins[at] { at = next }
            if keeps(at), at != absorbed { out[absorbed] = at }
        }
        return out
    }

    /// **The one door a manuscript `Op.Removal` is built through** (final
    /// review F1). Every writer that takes a paragraph out of the text — a
    /// burst, the load's crash recovery, a rewind — hands its own state here:
    /// `basis` is the order the line is measured from (the ids the log holds),
    /// `latestChange` each paragraph's latest change as the writer knows it,
    /// `aliases` the log's re-mint aliases, `heldWitnesses` the witnesses a
    /// merge held (`holdRemovalWitnesses`). A writer that built its removals
    /// by hand once named a copy id's ORIGINAL out of the text (C1, C2).
    /// Census: `TripwireGrepTests.test_manuscriptRemovalsAreBuiltThroughOneDoor`.
    ///
    /// `exact`: the ids whose removal means that id alone (`Op.Removal
    /// .isExact`): every copy that is unmatched now, however it is taken out
    /// (a hand delete, the crash recovery, a rewind, Remove This One), and
    /// whatever Remove This One took out (plan 5 Task 4 fix round 1; fix
    /// wave I1). An unmatched copy has no alias, so its removal names itself;
    /// marked exact, it keeps meaning that id alone if later history aliases
    /// it onto an original the writer kept on the page beside it.
    ///
    /// `guesses` (plan 2a Task 7): each id a fallback left out → its likely
    /// successor ("" for none; `PendingBuffer.guessedOut`). Its removal is
    /// marked `guess`, `into` the successor only where that stands on this
    /// line's page; a join of the same id wins (it is the door's, not a guess).
    ///
    /// `absorbedByTheLog` (review I4): a paragraph a join in the log already
    /// took off the page. The writer's typing in it, merged off their page
    /// while unsaved, is written as a change and no removal: the join took it
    /// out, and a plain removal by this line would end the fold's hold on
    /// those words (RULING-75).
    internal nonisolated static func removals(
        leavingOut order: [String], changes: [Op.ParagraphChange], opId: String,
        basis: [String], latestChange: [String: String], aliases: [String: String],
        heldWitnesses: [String: String], exact: Set<String> = [], joins: [String: String] = [:],
        guesses: [String: String] = [:], absorbedByTheLog: (String) -> Bool = { _ in false }
    ) -> [Op.Removal] {
        func root(_ id: String) -> String { aliases[id] ?? id }
        let kept = Set(order.map(root))
        // `joins` (plan 2a Task 6): the joins the identity door chose and no
        // line has written (`PendingBuffer.joins`, absorbed → survivor). A
        // removal of an absorbed paragraph names where its words went
        // (`into`), only where they stand on this line's page; nil: plain.
        let joinedInto = joins.isEmpty ? [:] : resolvedJoins(joins) { kept.contains(root($0)) }
        // A guessed removal (Task 7): no join of it, and its successor, where
        // it stands on this page.
        func guessed(_ id: String, _ r: String) -> Bool {
            joinedInto[id] == nil && joinedInto[r] == nil && (guesses[id] ?? guesses[r]) != nil
        }
        func into(_ id: String, _ r: String) -> String? {
            if let join = joinedInto[id] ?? joinedInto[r] { return join }
            guard let successor = guesses[id] ?? guesses[r], !successor.isEmpty,
                  kept.contains(root(successor)), root(successor) != r else { return nil }
            return successor
        }
        let changedHere = Set(changes.map { root($0.paragraphId) })
        let held = Set(basis)
        var candidates = basis
        for change in changes where !held.contains(change.paragraphId)
            && !absorbedByTheLog(root(change.paragraphId)) {
            candidates.append(change.paragraphId)
        }
        var named: Set<String> = []
        var out: [Op.Removal] = []
        let changedIds = Set(changes.map(\.paragraphId)), inOrder = Set(order)
        for id in candidates {
            let r = root(id)
            // A duplicate taken out while its original stands (the window: a
            // copy aliased beside its original) removes nothing, but its words
            // in this line are the deleted paragraph's, never the original's:
            // an exact removal of the copy keeps them off the original
            // (`ParagraphMembership.exactAliased`; plan 5 Task 5 fix round 1).
            if kept.contains(r), r != id, !inOrder.contains(id), changedIds.contains(id),
               named.insert(id).inserted {
                out.append(.init(paragraphId: id, witness: opId, exact: true))
                continue
            }
            guard !kept.contains(r), named.insert(r).inserted else { continue }
            let isExact = r == id && exact.contains(id)
            if changedHere.contains(r) {
                out.append(.init(paragraphId: r, witness: opId, exact: isExact, into: into(id, r), guess: guessed(id, r)))
            } else if let witness = heldWitnesses[r] ?? heldWitnesses[id]
                        ?? latestChange[r] ?? latestChange[id] {
                out.append(.init(paragraphId: r, witness: witness, exact: isExact, into: into(id, r),
                                 guess: guessed(id, r)))
            }
        }
        return out
    }

    /// **The one function a manuscript line's join and split records reach
    /// it through** (plan 2a Task 6), beside its step-2 marks: the burst's
    /// line and the crash recovery's. `removed` comes from the removal door
    /// (`removals`, which writes a join as a removal's `into`); `splits` are
    /// the splits the door chose and no line has written (`PendingBuffer
    /// .splits`, half → from), written as `SplitRecord(from:into:)` beside
    /// the line that marks the half `created`, and only where the half
    /// stands on this line's page (a half deleted, or joined away, before
    /// the flush cut nothing a reader needs: neither is written, review M1).
    /// And, on a line
    /// that carries an order, the order it was arranged from (`base`).
    /// Census: `TripwireGrepTests.test_joinAndSplitRecordsAreBuiltInOneFunction`.
    internal nonisolated static func recordedLine(
        _ op: Op, removed: [Op.Removal], created: [String], restored: [String] = [],
        splits pending: [String: String], guessed pendingGuesses: Set<String> = [], arrangedFrom base: [String],
        homes: ParagraphHomes, lastOrder: (String) -> [String]?
    ) -> Op {
        let made = Set(created)
        let page = op.sequence.map(Set.init)
        let splits = pending.keys.sorted().compactMap { half -> Op.SplitRecord? in
            guard let from = pending[half], made.contains(half), page?.contains(half) ?? true else { return nil }
            return Op.SplitRecord(from: from, into: half)
        }
        // The ids a fallback guessed (plan 2a Task 7; `PendingBuffer.guessed`),
        // where this line's page holds them (a line with no order: the
        // paragraphs it gives words), and only on a line that writes a guessed
        // removal: a guess whose left-out ids all came back before the flush
        // was undone, and marks nothing (closeout review, Minor 2). Census:
        // `test_guessesAreMarkedInOneFunction`.
        let named = Set(op.changes.map(\.paragraphId))
        let guessed = !removed.contains(where: \.isGuess) ? []
            : pendingGuesses.sorted().filter { page?.contains($0) ?? named.contains($0) }
        // The order the line rearranged (D5), on every line that carries
        // one. A line bringing back a paragraph its base lacks is compared by
        // the fold against the base with the return in it (review I1), so
        // the base is written as it stood, except beside a paragraph new
        // since (`returnsBesideANewOne`). Census:
        // `test_arrangedFromIsWrittenInOneFunction`.
        let arranges = op.sequence.map { order in
            Document.returnsBesideANewOne(
                Set(op.restored ?? []).union(restored), on: order, base: base, homes: homes, lastOrder: lastOrder)
        } ?? true
        return op.markedStepTwo(removed: removed, created: created, restored: restored, splits: splits,
                                guessed: guessed, arrangedFrom: arranges ? [] : base)
    }

    /// **Whether `order` brings a paragraph back beside one it has not stood
    /// with**: one of `restored`, not in `base`, next to a paragraph the last
    /// order that held it (`lastOrder`) did not hold. The fold would put it
    /// back in its old place, and the new one, hung on what stood there
    /// without it, on the wrong side of it at the next open. Such a line says
    /// no base, so its order arranges, over a move another device made and
    /// this one has not seen. Any other return keeps its base, and that move.
    /// `lastOrder` is asked only of a paragraph that returns, and paragraphs
    /// in a row that one order held are read against one set of it
    /// (`setMade`, for tests, on each made).
    internal nonisolated static func returnsBesideANewOne(
        _ restored: Set<String>, on order: [String], base: [String], homes: ParagraphHomes,
        lastOrder: (String) -> [String]?, setMade: () -> Void = {}
    ) -> Bool {
        guard !restored.isEmpty else { return false }
        let returning = Set(restored.map(homes.original)).subtracting(base.map(homes.original))
        var held: [String] = [], stoodWith: Set<String> = []
        return order.indices.contains { i in
            guard returning.contains(homes.original(of: order[i])), let last = lastOrder(order[i]) else { return false }
            // The log hands out one array for one order, so `!=` is no scan.
            if last != held {
                (held, stoodWith) = (last, Set(last.map(homes.original)))
                setMade()
            }
            return [i - 1, i + 1].contains { order.indices.contains($0) && !stoodWith.contains(homes.original(of: order[$0])) }
        }
    }

    /// **What a line carries when the writer takes out one of two paragraphs
    /// the log reads as one** (pure; plan 5 Task 5 fix rounds 1 and 2). In
    /// the window a copy stands beside the original it aliases onto, and the
    /// log holds one text for both (`logged`, by root). The writer's line
    /// leaves `order`; `screen` is what each id on it shows.
    ///
    /// - A root taken out while another id keeps it on the screen (Remove
    ///   This One on the original, round 2): its own changes, the empty text
    ///   `deleteParagraph` records among them, are not the paragraph's words,
    ///   which stand under the kept id; the line leaves them out.
    /// - Either one taken out, the other kept (the copy, round 1, or the
    ///   root): the kept id's words as the screen shows them are re-written
    ///   over what the log holds (its `prior`, so nothing reads as replaced
    ///   unseen) unless the line already changes the kept paragraph. Without
    ///   it the deleted one's words, written earlier, stood on the paragraph
    ///   the writer kept. Where newer typing from another device stands, the
    ///   fold leaves this re-write unapplied, untold: its words are an older
    ///   version the standing one descends from (`ParagraphMembership`'s
    ///   typed-on-top lineage; round 2, I-2).
    internal nonisolated static func lineChanges(
        _ changes: [Op.ParagraphChange], leavingOut order: [String], taken: [String],
        aliases: [String: String], screen: [String: String], logged: (String) -> String?
    ) -> [Op.ParagraphChange] {
        guard !aliases.isEmpty else { return changes }
        func root(_ id: String) -> String { aliases[id] ?? id }
        let inOrder = Set(order)
        var keptAs: [String: String] = [:]
        for id in order where keptAs[root(id)] == nil || id == root(id) { keptAs[root(id)] = id }
        var out = changes.filter { change in
            let id = change.paragraphId
            return inOrder.contains(id) || root(id) != id || keptAs[id] == nil
        }
        let typedKept = Set(changes.filter { inOrder.contains($0.paragraphId) }.map { root($0.paragraphId) })
        var done: Set<String> = []
        for id in taken + changes.map(\.paragraphId) where !inOrder.contains(id) {
            let r = root(id)
            guard let kept = keptAs[r], kept != id, !typedKept.contains(r), done.insert(r).inserted,
                  let words = screen[kept], let was = logged(r), was != words else { continue }
            out.append(.init(paragraphId: kept, prior: was, next: words))
        }
        return out
    }

    /// The text the log holds for `root` (its latest change, under its own
    /// id or an alias), read off the mirror.
    private func loggedText(of root: String) -> String? {
        guard let opId = latestChange[root],
              let op = _opLogMirror.last(where: { $0.opId == opId }) else { return nil }
        let exactAliased = Deriver.exactAliased(op, aliases: aliases)
        return op.changes.last {
            (aliases[$0.paragraphId] ?? $0.paragraphId) == root && !exactAliased.contains($0.paragraphId)
        }?.next
    }

    /// **The words this Mac last saw for a paragraph that left: a return's
    /// `prior`** (recorded, not guessed, plan 1 Task 5 fix rounds 1 to 3).
    /// The newest, by opId, of the changes the log offers for it: each
    /// change a removal of it witnessed, by any device (the editor's deletion
    /// writes no emptied text, so those are the words it took out;
    /// `deleteParagraph`'s line logged the emptied text and is its own
    /// witness, and its emptied text is the prior a return over it must
    /// carry: the fold's standing text after that line is the emptied text,
    /// and a return whose prior is the words it emptied is judged as typed
    /// over words that never stood: a cold derive shows it empty (Task 8
    /// fix round 1, M2, measured); another device's removal witnessed the words it took out,
    /// revised or not), and its latest change as this Document knows it
    /// (`latestChange`: typing flushed after an earlier return, before a
    /// deletion not yet written). Nil only for a paragraph no line of the
    /// log gave words to.
    ///
    /// Removals are read as the fold reads them: an exact one (Remove This
    /// One's) names its own id alone, never the original it aliases onto, and
    /// a change an exact removal keeps off the original is not the original's
    /// (`Deriver.exactAliased`). With this `prior` the told rule judges a
    /// return as it judges any change: over words another device wrote since,
    /// it is never a silent overwrite (`ParagraphMembership.noteReplaced`).
    internal func wordsLastSeen(of id: String) -> String? {
        let root = aliases[id] ?? id
        // Each removal of it, by any device, offers the change it witnessed.
        var witnessed: [(opId: String, exact: Bool)] = []
        for op in _opLogMirror {
            for removal in op.removed ?? [] {
                let names = removal.isExact
                    ? removal.paragraphId == id
                    : (aliases[removal.paragraphId] ?? removal.paragraphId) == root
                if names { witnessed.append((removal.witness, removal.isExact)) }
            }
        }
        // A copy removed exactly has no change of its own in `latestChange`,
        // which keys by the original.
        if !witnessed.contains(where: \.exact), let latest = latestChange[root] {
            witnessed.append((latest, false))
        }
        guard let chosen = witnessed.max(by: { $0.opId < $1.opId }),
              let op = _opLogMirror.last(where: { $0.opId == chosen.opId }) else { return nil }
        let keptOff = Deriver.exactAliased(op, aliases: aliases)
        return op.changes.last {
            chosen.exact ? $0.paragraphId == id
                : (aliases[$0.paragraphId] ?? $0.paragraphId) == root && !keptOff.contains($0.paragraphId)
        }?.next
    }

    /// **The ids a writer's deletion hands the orphan sweep** (pure; plan 5
    /// Task 5 fix round 1, I1). A paragraph whose words still stand under
    /// another id is not removed: in the window a copy stands beside the
    /// original it aliases onto, a note on either is read on the original,
    /// and taking one of the two out leaves the other, and the note's
    /// paragraph, on the screen. The sweep itself trusts the set it is handed
    /// (M5-AN-042); this decides what goes in it.
    internal nonisolated static func removedForTheSweep(
        _ removed: Set<String>, standing: [String], aliases: [String: String]
    ) -> Set<String> {
        guard !aliases.isEmpty, !removed.isEmpty else { return removed }
        let roots = Set(standing.map { aliases[$0] ?? $0 })
        return removed.filter { !roots.contains(aliases[$0] ?? $0) }
    }

    /// Each unmatched copy's words, as its re-mint wrote them (visible text).
    internal nonisolated static func copyWords(
        _ unmatched: [UnmatchedCopy], in ops: [Op]
    ) -> [String: String] {
        guard !unmatched.isEmpty else { return [:] }
        // One pass over the log, indexing only the re-mints named (fix wave
        // M6): a screenplay's re-mint leaves dozens of copies, and this runs
        // on the main actor at the load, each merge and each adoption.
        let wanted = Set(unmatched.map(\.reMintOpId))
        var reMints: [String: [String: String]] = [:]
        for op in ops where wanted.contains(op.opId) {
            var words: [String: String] = [:]
            for change in op.changes { words[change.paragraphId] = change.next }
            reMints[op.opId] = words
        }
        var out: [String: String] = [:]
        for copy in unmatched {
            guard let words = reMints[copy.reMintOpId]?[copy.paragraphId] else { continue }
            out[copy.paragraphId] = Deriver.visibleText(words)
        }
        return out
    }

    /// **The writer's own line may alias a copy onto its original** (plan 5
    /// Task 5 fix round 1, I4). A copy left unmatched pairs with an original
    /// once the original shows its words; a burst that gives some other
    /// paragraph those words may do that. Only a derive can say, so the
    /// adoption is owed: it runs once nothing is left unwritten, as a
    /// merge's does, and the screen then shows the paragraph once, as the
    /// folder does. Cheap and empty unless an unmatched copy stands.
    internal func ownLineMayAlias(_ changes: [Op.ParagraphChange]) -> Bool {
        guard !unmatchedCopyWords.isEmpty, !changes.isEmpty else { return false }
        let words = Set(unmatchedCopyWords.values)
        return changes.contains { change in
            unmatchedCopyWords[change.paragraphId] == nil
                && words.contains(Deriver.visibleText(change.next))
        }
    }

    /// The ids these changes give text for the first time: the mints a
    /// line marks `created`.
    internal func mints(in changes: [Op.ParagraphChange]) -> [String] {
        var seen: Set<String> = []
        return changes.map(\.paragraphId).filter {
            !idsGivenText.contains($0) && seen.insert($0).inserted
        }
    }

    /// After a merge's own line: in a step-2 log, with nothing left unwritten,
    /// the screen is what the log derives. The merge's rebase keeps the
    /// writer's order and words; the log may still say more — a paragraph the
    /// writer took out comes back for the peer's unseen words (RULING-68), a
    /// re-minted copy lands on the original ids — and the two must not part.
    ///
    /// **Owed, never dropped** (fix round 1, I1). A key typed while the
    /// merge's burst was being written leaves something unwritten, and the
    /// screen may meanwhile show a re-minted copy beside its original; a later
    /// deletion of that copy would then take the original out of the log. So
    /// the adoption is owed (`_adoptionOwed`) and `emitBurst` runs it the
    /// moment a burst leaves nothing unwritten, in the same main-actor turn as
    /// that burst's `forgetEmitted`, before the writer can type again.
    internal func adoptTheLogIfSettled() {
        guard _opLogMirror.contains(where: { $0.orderRule != nil }) else {
            _adoptionOwed = false
            arrivedSinceAdoption = []
            departedSinceAdoption = ([], [])
            return
        }
        guard pending.isEmpty(), !_orderingChangedSinceLoad else {
            _adoptionOwed = true
            return
        }
        _adoptionOwed = false
        let arrived = arrivedSinceAdoption
        let departed = departedSinceAdoption
        arrivedSinceAdoption = []
        departedSinceAdoption = ([], [])
        adoptionDerivesForTesting += 1
        mainActorDerivesForTesting += 1
        let state = Document.reconcile(derived: Deriver.deriveWithSequenceFallback(ops: _opLogMirror))
        takeIn(state, ops: [])
        var adopted = state.sequence
        publishedStateWillChangeForTesting?(&adopted)
        guard adopted != sequence || state.paragraphs != paragraphs else { return }
        // The safety net (RULING-69): the page before the adoption, judged
        // against the page it leaves, in this same turn.
        let netBefore = pageForTheNet()
        let removed = Set(sequence).subtracting(adopted)
        paragraphs = state.paragraphs
        sequence = adopted
        if let reason = SweepReason.externalLog(removed: removed) { flagSweep(reason) }
        // The text moved again under the editor: never a preserved undo.
        _undoCoherentApplyPending = false
        recomputeDisplayText()
        invalidateAnnotationsCache()
        invalidateTasksCache()
        if let netBefore {
            watchTheNet(before: netBefore, arrived: arrived, ops: _opLogMirror, departed: departed.ids,
                        departedLines: departed.lines, absorbed: state.absorbedVersions)
        }
        if rendersOnItsOwnAccount { autosaveScheduler.schedule(()) }
    }

    /// Diagnostic accessor: size of the in-memory op log mirror.
    public var opLogMirrorCount: Int { _opLogMirror.count }

    /// Synchronous read of the in-memory op log mirror. Distinct from
    /// `opLog()` (the disk-backed async accessor) — this reads what's been
    /// observed by every in-process mutation path. Used by tests + the task
    /// cache to derive tasks without an async hop.
    public var opLogSnapshot: [Op] { _opLogMirror }

    /// Append `op` to this document's persistent op store AND to the in-memory
    /// mirror in a single step, so the opId-set echo guard in
    /// `Document+ExternalChange` recognises it as self-authored and filters it
    /// on the next NSFilePresenter callback.
    ///
    /// Use this for ops whose write is initiated *outside* the normal
    /// `flushBurstNow` / annotation path but must still be reflected in the
    /// live Document's mirror — currently only the checkpoint breadcrumb op
    /// written by `CheckpointCapture.run`.
    public func appendMirrored(_ op: Op) async throws {
        // A checkpoint breadcrumb is derived from the doc's state, so on a
        // read-only recovery view it would stamp a durable marker over a
        // PARTIAL history — the one write that later reads would trust.
        if rejectMutationIfNotWritable("appendMirrored") { return }
        try await opStore.append(op)
        appendToMirror(op)
    }

    /// Sticky flag: true once the doc has ever had an annotation op
    /// (creation OR lifecycle). Lets the hot typing path short-circuit
    /// per-keystroke annotation work (invalidateAnnotationsCache + sweep)
    /// when the document has never seen an annotation, which is the common
    /// case. Set at load() time by scanning the mirror, and stays true once
    /// flipped — annotations are append-only, so the flag only ratchets up.
    internal var _hasAnyAnnotationOps: Bool = false

    /// Last observed cursor position from the editor's selection-change
    /// notifications. Updated via `recordCursorAt(_:)`. Used by `setFullText`
    /// as the pre-edit cursor input to V2 task-anchor alignment when an
    /// explicit value isn't passed by the caller (e.g., legacy code paths
    /// and tests that don't thread cursor info).
    private var _lastSeenCursor: Int? = nil

    /// Pending post-edit cursor position, captured by the editor coordinator
    /// inside `textDidChange` just before the binding setter fires. Consumed
    /// by the next `setFullText` call (cleared in the process). When unset,
    /// V2 alignment degrades to per-paragraph (no cross-paragraph cut/paste
    /// detection) — see spec §2.4.3.
    private var _pendingPostEditCursor: Int? = nil

    // MARK: The identity door's state (`Document+EditIdentity.swift`)

    /// **The committed edits the editor reported since the last delivery**,
    /// in order, each against the text before it (`CommittedEdit`). Plain
    /// unobserved storage, like `_pendingPostEditCursor` (tripwires 3, 6).
    /// - Created: `recordCommittedEdit(_:)` appends (Task 4 wires the editor;
    ///   until then nothing does in production).
    /// - Ended: the next `setFullText` consumes all of it, whatever the
    ///   answer (`chooseIdentities` empties it before choosing), and a
    ///   refused `setFullText` (a closed or read-only document) drops it.
    ///   `noteTextChangedOutsideTheDoor()` drops it: a merge, a restore, an
    ///   insert/delete/reorder, a suggestion's accept or a load replaced the
    ///   page (and `applyExternalText` the editor's text), so edits reported
    ///   against the old text are never applied to a later one.
    /// - A flush or autosave leaves it alone (it changes no text). A crash
    ///   loses it with the rest of memory; nothing is persisted.
    @ObservationIgnored internal var _recordedEdits: [CommittedEdit] = []

    /// **The editor committed an edit it cannot describe** (a drag from the
    /// editor dropped in it, `EditIdentityNote.unreportableEdit`): the next
    /// delivery falls back as `.unsupportedAct`. Created by
    /// `noteEditIdentity`; ended exactly where `_recordedEdits` is (consumed
    /// by the next `setFullText`, dropped by a refused one and by
    /// `noteTextChangedOutsideTheDoor()`, and by
    /// `.undeliveredEditsAbandoned`). Never persisted.
    @ObservationIgnored internal var _recordedEditsUnreportable = false

    /// **What earlier deliveries leave for later ones** (undo groups, cut
    /// markers, a held emptied line, a burst's typed runs): the one
    /// `ParagraphEditIdentity.Memory` of this document's editor buffer.
    /// - Created: `init()` with the document; grown by every `choose` that
    ///   succeeds and by the editor's notes (`noteEditIdentity`: a burst's
    ///   start, a boundary, a release).
    /// - Ended (reseeded, everything dropped; skipped while it holds
    ///   nothing to drop, `Memory.isBlank`): by `choose` itself on any failure; by
    ///   every fallback, `.noReport` included; by
    ///   `noteTextChangedOutsideTheDoor()`, which
    ///   `recomputeDisplayText()` calls whenever the page it renders is not
    ///   the one the door left (load, every merge and `takeIn`,
    ///   `applyRestore`, `insertParagraph`/`deleteParagraph`/`reorder`, a
    ///   suggestion's accept and its revert) and the husk calls at `close()`;
    ///   and at every delivery, edits or not, when `sequence` is not the
    ///   order the door last left (`_identityBaselineOrder`), a change no
    ///   render announced.
    /// - A flush or autosave leaves it alone. `applyExternalText` follows a
    ///   render, which already reseeded it, so an undo the text view still
    ///   holds from before falls back as `.staleBaseline`. A crash loses it:
    ///   the next session starts from `init()`.
    ///
    /// Read and written in `Document+EditIdentity.swift` only
    /// (`EditIdentityEditorTests.test_theDoorsMemoryIsTouchedInOneFileOnly`):
    /// a stored property cannot be private to an extension's file, so the
    /// census holds it. Whether it holds anything a reseed would drop is
    /// read off the memory itself (`Memory.isBlank`), never a flag.
    @ObservationIgnored internal var _identityMemory = ParagraphEditIdentity.Memory()

    /// **The view whose stack the memory's undo, redo, burst and held line
    /// describe** (`Document+EditIdentity.swift`'s `takeTheStack`).
    /// - Created: by the first report from a wired view
    ///   (`recordCommittedEdit`/`noteEditIdentity` with a reporter).
    /// - Replaced: by a report from another view (a second window on this
    ///   document, or a view mounted after the first went), which first
    ///   drops that stack from the memory and the undelivered edits; and by
    ///   every write from outside the editor (`takeTheWritersReport`, a
    ///   reporter of its own each call that no view ever matches), so the
    ///   editor's next report drops whatever that write left in the memory.
    /// - Never cleared: a reseed leaves no stack to own, and a stale owner
    ///   only makes the next view's first report drop an empty one. A merge,
    ///   a flush or an autosave leave it alone; a crash loses it with the
    ///   memory, and nothing is persisted.
    @ObservationIgnored internal var _identityStackOwner: EditIdentityReporter?

    /// The order the door last stood on: set by every `setFullText` and by
    /// every reseed. A `sequence` that differs at the next delivery changed
    /// outside the door with nothing announcing it, and the memory is
    /// reseeded first. (An `Array ==` on the same buffer costs nothing.)
    @ObservationIgnored internal var _identityBaselineOrder: [String] = []

    /// **The last answer the door chose from edits**: its join's `absorbed`
    /// and split's `split` are held pending by `recordTheDeliverysJoinsAndSplits`
    /// (plan 2a Task 6); tests read the rest. Set by every
    /// delivery `choose` answered; nil after a fallback and after
    /// `noteTextChangedOutsideTheDoor()`. Never persisted; a crash, a merge
    /// and `applyExternalText` leave nothing behind.
    @ObservationIgnored internal var lastIdentityOutcome: ParagraphEditIdentity.Outcome?

    /// This document's project folder as `IdentityFallbackCounter` keys it,
    /// computed at the first fallback: where every fallback is counted,
    /// whoever loaded the document (`noteIdentityFallback`).
    @ObservationIgnored internal var _identityFallbackProjectKey: String?

    /// Per-instance memo of candidate shingle/bigram sets for the
    /// `RenderFilter.restorePairs` fuzzy-match tiers. Candidate paragraph texts
    /// are stable across keystrokes (only the edited paragraph changes), so
    /// caching their (pure) set computation by text value pays off across the
    /// keystroke stream. Semantics-identical to the uncached path — see
    /// `RenderFilter.ShingleSetCache`. Dropped on `close()`.
    internal let _shingleSetCache = RenderFilter.ShingleSetCache()

    /// Pending orphan-annotation sweep carrying the *exact* paragraph ids
    /// observed disappearing since the last sweep. Replaces the older
    /// `_pendingOrphanSweep: Bool` flag — see `SweepReason.swift` for the
    /// rationale.
    ///
    /// Sweep is gated on this value rather than on `!pending.isEmpty()`
    /// because paragraph DELETIONS don't write anything to `pending` —
    /// `setFullText` only records changes for paragraphs in `nextParsed`,
    /// so a deletion produces an empty pending. Without the explicit
    /// removed-set, the alternatives were either spurious sweeps (a
    /// transient `Document` close fires `flushBurstNow` against a
    /// reconstructed sequence and falsely archives every paragraph-anchored
    /// annotation whose id isn't in the reconstructed view) or missed
    /// sweeps (gate on pending and never run sweep on legitimate deletions).
    internal var _pendingSweep: SweepReason? = nil

    /// How many notes the sweep has archived since the last burst boundary
    /// reported (RULING-32). The ruling asks for a BATCHED, quiet summary at
    /// the writing pause — silent in the moment, never a prompt — so the count
    /// accumulates across however many sweeps a burst window contains and
    /// `flushBurstNow` says it once. Reset by that report, not by the sweep,
    /// which is why it is a running total rather than the last sweep's size.
    /// Per-instance, never persisted; a close() flush reports whatever is left.
    internal var _sweptSinceLastReport: Int = 0

    /// What the annotation undos have DECLINED since the last report
    /// (RULING-22), counted per verb — the sweep's shape above (RULING-32),
    /// applied to the same problem one column over.
    ///
    /// One ⌘Z over a bulk action fires one undo closure PER NOTE
    /// (`NSUndoManager.groupsByEvent` folds a batch's registrations into a
    /// single event group, pinned by `AnnotationBulkActionsTests`), and each
    /// closure re-checks its own note before it acts. So a batch two of whose
    /// notes drifted used to post the SINGULAR sentence twice into a toast slot
    /// that holds one: the writer read "Couldn't undo stetting the note",
    /// which was false about the number and silent about the notes that did
    /// come back. Accumulate quietly, spend one sentence at the boundary.
    /// Per-instance, never persisted.
    internal var _declinedUndosSinceLastReport: [UndoDecline: Int] = [:]

    /// The scheduled spend of `_declinedUndosSinceLastReport` — see
    /// `declineUndo(_:)` for why one main-actor hop IS the burst boundary here.
    /// Nil whenever nothing is owed. Awaited by `awaitPendingUndoWork()`.
    internal var _undoDeclineReportTask: Task<Void, Never>?

    /// The annotation undos that can decline at fire time (RULING-22), and
    /// what each of them says.
    ///
    /// **The singular is byte-identical to what each site posted before this
    /// existed** — the four single-note decline tests are the proof — and the
    /// plural lives on the same line as the singular so the two cannot drift
    /// apart. A verb added here without a plural won't compile.
    ///
    /// The first four are REFUSALS — the undo declined to act because the note
    /// drifted. `putBack` is the odd one and belongs here anyway: the second
    /// half of a stet's, reject's or archive's undo (#41 A2, #128 — putting
    /// back the answer the decision displaced) FAILED after the reopen had
    /// landed, so the writer's note is open again with its earlier
    /// accept/reject/archive missing. That reads from the queue exactly like
    /// the pre-A2 defect, and a defect the writer cannot tell from a bug is
    /// one they will report as a bug — so it says so rather than reaching
    /// `documentLog` alone.
    ///
    /// `notPermitted` (P3c Task 5) is a refusal of the other kind: nothing
    /// drifted, but this Mac may no longer write that act in this piece — a
    /// demotion landed between the press and its ⌘Z or ⇧⌘Z. The door refused
    /// the compensating op before it was written (`refusingLoudly`).
    internal enum UndoDecline: Hashable, CaseIterable {
        case annotationEdit, acceptNote, stet, triage, putBack, notPermitted
        /// The reject, archive and pane-Reopen undos' drift declines (#51).
        case reject, archive, reopen
        /// A task op this Mac's permit refuses (P3c Task 8's task door).
        case taskNotPermitted
        /// A restore this Mac's permit refuses (P3c whole-branch fix wave,
        /// C1's restore door) — a History restore's ⌘Z or ⇧⌘Z after a demotion.
        case restoreNotPermitted
        /// A suggestion's accept or revert this Mac may not write right now
        /// (#79) — a yield (Edit Anyway lifts it) or a demotion, so it names
        /// neither "no longer" nor a restore.
        case suggestionNotPermitted
        /// Maugham's notes (told-not-silent plan 2): Keep This's ⌘Z on a note
        /// no longer settled; Use The Other's on a paragraph changed since.
        case keepThis, useTheOther
        /// Use The Other's ⌘Z refused by the text's doors — the stamp, or the
        /// window's yield (Edit Anyway lifts it) — so it says neither "no
        /// longer" nor "answer notes": it is the page's words it may not move.
        case useTheOtherText
        /// ⇧⌘Z of an answer to one of Maugham's notes, refused (Task 7): the
        /// text's doors (`redoUseTheOtherText`), the paragraph moved on or its
        /// record gone (`redoUseTheOtherMoved`), the note answered elsewhere
        /// (`redoUseTheOtherAnswered`), Keep This's and Reopen's drift.
        case redoUseTheOtherText, redoUseTheOtherMoved, redoUseTheOtherAnswered
        /// ⇧⌘Z of Use The Other whose line sorted before the change it meant
        /// to undo: this Mac's clock is behind (final review M2).
        case redoUseTheOtherClock
        case redoKeepThis, redoReopenMaughamNote
        /// A possible duplicate (plan 5, Part 4): Keep Both's ⌘Z on a note no
        /// longer settled; Remove This One's on a paragraph back already, or
        /// refused by the text's doors; their ⇧⌘Z, as Use The Other's.
        case keepBoth, removeThisOne, removeThisOneText
        /// Remove This One's ⌘Z after later history made the copy an alias
        /// of its original: the paragraph stands once; nothing to bring back.
        case removeThisOneMerged
        case redoRemoveThisOneText, redoRemoveThisOneMoved, redoRemoveThisOneAnswered
        case redoKeepBoth
        /// The safety net's Restore (plan 5 Task 8): its ⌘Z on a paragraph
        /// changed or gone since, or refused by the text's doors; its ⇧⌘Z
        /// refused by them.
        case restoreLostWords, restoreLostWordsText, redoRestoreLostWordsText
        /// A suggestion's revert (accept's ⌘Z, a Revert's ⇧⌘Z) whose paragraph
        /// was joined, split or guessed away since the accept (#173 R3), or
        /// whose own paragraphs were changed: said in Core's words,
        /// `SuggestionSplice.revertRefusedSentence`; or left the text
        /// (`revertGoneSentence`).
        case revertJoined, revertSplit, revertGuessed, revertChanged, revertGone
        /// A suggestion's undo or redo over a paragraph that has changed
        /// since (another device's words among them): nothing is written.
        case suggestionMoved

        /// One sentence for however many notes of this verb declined. A batch
        /// that ALSO undid some notes says nothing about them: the queue has
        /// the reopened rows in it, and a decline that spends its clause
        /// counting successes buries what the writer needs to act on.
        func sentence(count: Int) -> String {
            guard count > 1 else { return singular }
            return switch self {
            case .annotationEdit:
                "Couldn't undo \(count) note edits — they changed on another device."
            case .acceptNote:
                "Couldn't undo accepting \(count) notes — they changed on another device."
            case .stet:
                "Couldn't undo stetting \(count) notes — they changed on another device."
            case .reject:
                "Couldn't undo rejecting \(count) notes — they changed on another device."
            case .archive:
                "Couldn't undo archiving \(count) notes — they changed on another device."
            case .reopen:
                "Couldn't undo reopening \(count) notes — they changed on another device."
            case .triage:
                "Couldn't undo \(count) triage marks — they changed on another device."
            case .putBack:
                "Couldn't put back \(count) notes' earlier resolutions — they're open again."
            case .notPermitted:
                "Couldn't change \(count) notes — this Mac can no longer answer notes here."
            case .taskNotPermitted:
                "Couldn't change \(count) to-dos — this Mac can no longer file to-dos here."
            case .restoreNotPermitted:
                "Couldn't undo \(count) restores — this Mac can no longer change this text."
            case .suggestionNotPermitted:
                "Couldn't undo \(count) suggestions — this Mac can't change this text right now."
            case .keepThis:
                "Couldn't undo Keep This on \(count) notes — they changed on another device."
            case .useTheOther:
                "Couldn't undo Use The Other in \(count) paragraphs — they have changed since."
            case .useTheOtherText:
                "Couldn't undo Use The Other in \(count) paragraphs — this Mac can't change this text right now."
            case .redoUseTheOtherText:
                "Couldn't redo Use The Other in \(count) paragraphs — this Mac can't change this text right now."
            case .redoUseTheOtherMoved:
                "Couldn't redo Use The Other in \(count) paragraphs — they have changed since."
            case .redoUseTheOtherAnswered:
                "Couldn't redo Use The Other on \(count) notes — they were answered on another device."
            case .redoUseTheOtherClock:
                "Couldn't redo Use The Other in \(count) paragraphs — this Mac's clock is behind another device's."
            case .redoKeepThis:
                "Couldn't redo Keep This on \(count) notes — they changed on another device."
            case .redoReopenMaughamNote:
                "Couldn't redo reopening \(count) notes — they changed on another device."
            case .keepBoth:
                "Couldn't undo Keep Both on \(count) notes — they changed on another device."
            case .removeThisOne:
                "Couldn't undo Remove This One in \(count) paragraphs — they have changed since."
            case .removeThisOneText:
                "Couldn't undo Remove This One in \(count) paragraphs — this Mac can't change this text right now."
            case .removeThisOneMerged:
                "Couldn't undo Remove This One in \(count) paragraphs — their history arrived, and each stands once."
            case .redoRemoveThisOneText:
                "Couldn't redo Remove This One in \(count) paragraphs — this Mac can't change this text right now."
            case .redoRemoveThisOneMoved:
                "Couldn't redo Remove This One in \(count) paragraphs — they have changed since."
            case .redoRemoveThisOneAnswered:
                "Couldn't redo Remove This One on \(count) notes — they were answered on another device."
            case .redoKeepBoth:
                "Couldn't redo Keep Both on \(count) notes — they changed on another device."
            case .restoreLostWords:
                "Couldn't undo Restore in \(count) paragraphs — they have changed since."
            case .restoreLostWordsText:
                "Couldn't undo Restore in \(count) paragraphs — this Mac can't change this text right now."
            case .redoRestoreLostWordsText:
                "Couldn't redo Restore in \(count) paragraphs — this Mac can't change this text right now."
            case .revertJoined, .revertSplit, .revertGuessed, .revertChanged:
                SuggestionSplice.revertRefusedSentence(reshaped, count: count)
            case .revertGone:
                SuggestionSplice.revertGoneSentence(count: count)
            case .suggestionMoved:
                "\(count) suggestions were left as they were — their paragraphs have changed since."
            }
        }

        /// The revert declines' reason, in Core's terms.
        private var reshaped: SuggestionSplice.Reshaped {
            switch self {
            case .revertSplit: .split
            case .revertGuessed: .guessed
            case .revertChanged: .changed
            default: .joined
            }
        }

        private var singular: String {
            switch self {
            case .annotationEdit:
                "Couldn't undo the note edit — it changed on another device."
            case .acceptNote:
                "Couldn't undo accepting the note — it changed on another device."
            case .stet:
                "Couldn't undo stetting the note — it changed on another device."
            case .reject:
                "Couldn't undo rejecting the note — it changed on another device."
            case .archive:
                "Couldn't undo archiving the note — it changed on another device."
            case .reopen:
                "Couldn't undo reopening the note — it changed on another device."
            case .triage:
                "Couldn't undo the triage mark — it changed on another device."
            case .putBack:
                "Couldn't put back the note's earlier resolution — it's open again."
            case .notPermitted:
                "Couldn't change that note — this Mac can no longer answer notes here."
            case .taskNotPermitted:
                "Couldn't change that to-do — this Mac can no longer file to-dos here."
            case .restoreNotPermitted:
                "Couldn't undo the restore — this Mac can no longer change this text."
            case .suggestionNotPermitted:
                "Couldn't undo the suggestion — this Mac can't change this text right now."
            case .keepThis:
                "Couldn't undo Keep This — the note changed on another device."
            case .useTheOther:
                "Couldn't undo Use The Other — the paragraph has changed since."
            case .useTheOtherText:
                "Couldn't undo Use The Other — this Mac can't change this text right now."
            case .redoUseTheOtherText:
                "Couldn't redo Use The Other — this Mac can't change this text right now."
            case .redoUseTheOtherMoved:
                "Couldn't redo Use The Other — the paragraph has changed since."
            case .redoUseTheOtherAnswered:
                "Couldn't redo Use The Other — the note was answered on another device."
            case .redoUseTheOtherClock:
                "Couldn't redo Use The Other — this Mac's clock is behind another device's."
            case .redoKeepThis:
                "Couldn't redo Keep This — the note changed on another device."
            case .redoReopenMaughamNote:
                "Couldn't redo reopening the note — it changed on another device."
            case .keepBoth:
                "Couldn't undo Keep Both — the note changed on another device."
            case .removeThisOne:
                "Couldn't undo Remove This One — the paragraph has changed since."
            case .removeThisOneText:
                "Couldn't undo Remove This One — this Mac can't change this text right now."
            case .removeThisOneMerged:
                "Couldn't undo Remove This One — the paragraph's history arrived, and it stands once."
            case .redoRemoveThisOneText:
                "Couldn't redo Remove This One — this Mac can't change this text right now."
            case .redoRemoveThisOneMoved:
                "Couldn't redo Remove This One — the paragraph has changed since."
            case .redoRemoveThisOneAnswered:
                "Couldn't redo Remove This One — the note was answered on another device."
            case .redoKeepBoth:
                "Couldn't redo Keep Both — the note changed on another device."
            case .restoreLostWords:
                "Couldn't undo Restore — the paragraph has changed since."
            case .restoreLostWordsText:
                "Couldn't undo Restore — this Mac can't change this text right now."
            case .redoRestoreLostWordsText:
                "Couldn't redo Restore — this Mac can't change this text right now."
            case .revertJoined, .revertSplit, .revertGuessed, .revertChanged:
                SuggestionSplice.revertRefusedSentence(reshaped)
            case .revertGone:
                SuggestionSplice.revertGoneSentence()
            case .suggestionMoved:
                "The suggestion was left as it was — its paragraph has changed since."
            }
        }
    }

    /// One-shot: the next external buffer apply (`applyExternalText`) was
    /// produced by a document-local mutation that registered its own
    /// UndoManager action (accept/revert of a suggestion) — the editor must
    /// NOT clear the undo stack for that one apply or it wipes the fresh
    /// registration. NOT observable (tripwire 6): consumed via
    /// `consumeUndoCoherentApplyFlag()` from EditorSurface.updateNSView.
    /// Discharged by the bound editor's next update pass whether or not a
    /// replace occurs; a Document with no attached editor keeps it armed only
    /// until first load (makeNSView seeds the buffer, so the first update
    /// pass discharges it without preserving).
    internal var _undoCoherentApplyPending = false

    /// One-shot read+clear. See `_undoCoherentApplyPending`.
    public func consumeUndoCoherentApplyFlag() -> Bool {
        let v = _undoCoherentApplyPending
        _undoCoherentApplyPending = false
        return v
    }

    /// Handle to the async work-hop spawned by the last undo/redo of an accepted
    /// suggestion. `NSUndoManager.undo()` invokes its handler synchronously, but
    /// the revert / re-accept it triggers is async (op-log append), so it hops to
    /// a detached task. This handle lets a caller `await` that hop's completion —
    /// used only by tests, which must know the op has landed (and the task has
    /// torn down) before they assert / close. Not observable.
    internal var _lastUndoWorkTask: Task<Void, Never>?

    /// Test seam: await the async revert/re-accept triggered by the last
    /// undo/redo, if any. No-op when nothing is pending.
    ///
    /// The decline report (`declineUndo`) is awaited AFTER the work hop and
    /// not instead of it: the closure schedules the report as it declines, so
    /// the task to wait on does not exist until the hop has run. Reading the
    /// property here rather than capturing it above is what makes one call
    /// enough for a single decline — which is why the single-note tests need
    /// no `settle` loop.
    public func awaitPendingUndoWork() async {
        await _lastUndoWorkTask?.value
        await _undoDeclineReportTask?.value
    }

    /// Accumulated "paragraph ordering changed since the last sequence-bearing
    /// burst" flag (growth spec §4.2). Set by every in-place sequence mutator;
    /// cleared ONLY after a *successful* sequence-bearing append — on append
    /// failure it survives so the durable re-flush still carries the ordering
    /// signal (T7). Per-instance, not persisted — same lifecycle shape as
    /// `_pendingSweep`.
    ///
    /// **A burst carries the order only when this writer changed it** (Task
    /// 1d, design 2026-12-02). A line with `sequence` replaces the whole order
    /// on every Mac, newest wins, so an order the writer did not change, from a
    /// Mac that had not yet read another's new paragraph, took that paragraph
    /// out of the text everywhere. So there is no first-burst anchor and no
    /// keyframe floor (growth spec §4.1 rules 2 and 3, retired): `Document.load`
    /// leaves it set only when the log holds no order at all (a legacy log),
    /// where the first burst still anchors one.
    internal var _orderingDirty: Bool = true

    /// Whether a REAL ordering mutation happened since this Document was loaded.
    /// Distinct from `_orderingDirty` (which stays TRUE after a load of a log
    /// with no order, to anchor one): this inits FALSE and flips true only at the genuine
    /// ordering-change sites (`setFullText`'s sequenceChanged branch, insert /
    /// delete / reorder). It gates ONLY the ordering-only burst arm in
    /// `flushBurstNow` — without it, an UNTOUCHED doc's `close()` would see
    /// `_orderingDirty == true` (its init value) and append a junk
    /// `{changes: [], sequence}` op on every open/close cycle, turning every
    /// transient Document load (MCP annotation reads, task reads, wiki-rename,
    /// search-replace, binder navigation) into an op-log writer and letting that
    /// junk op's newest-ULID explicit sequence revert a peer device's not-yet-
    /// synced delete / reorder. Cleared alongside `_orderingDirty` after a
    /// successful sequence-bearing append. Per-instance, never persisted.
    internal var _orderingChangedSinceLoad: Bool = false

    /// Bumped by every ordering change, with the two flags above
    /// (`markOrderingChanged`). `flushBurstNow` reads it before its append's
    /// suspension and resets the flags afterwards only if it has not moved: a
    /// Return or a delete made while the burst was being written is not in the
    /// `sequence` that burst carried (H1, #152). Per-instance, never persisted.
    private var _orderingGeneration: Int = 0

    /// The one way an ordering change is recorded: both flags and the
    /// generation, together.
    internal func markOrderingChanged() {
        _orderingDirty = true
        _orderingChangedSinceLoad = true
        _orderingGeneration &+= 1
    }

    /// **The pending buffer exactly as the task-anchor splice left it, and only
    /// where the splice is the whole of what is in it** (signed op log P3b
    /// Task 3, handoff ruling 3).
    ///
    /// The third of the load path's three unlabelled `typingBurst` emissions is
    /// the burst that carries `applyMintedAnchors`' splice. It is not a separate
    /// append — it goes out through `flushBurstNow` like any other burst — so
    /// the label can only be written where the two can be told apart, and they
    /// share one buffer: the writer's keystrokes and the splice's anchors both
    /// arrive as `pending.recordChange`.
    ///
    /// The discriminator is a VALUE rather than a flag, and it fails safe.
    /// `applyMintedAnchors` records the buffer's contents only when the buffer
    /// was EMPTY before it spliced; the flush labels the burst only when what it
    /// is about to send is equal to that recording. So:
    ///
    /// - the writer typed first ⇒ nothing was recorded ⇒ unlabelled;
    /// - the writer typed afterwards ⇒ the snapshot no longer matches ⇒
    ///   unlabelled;
    /// - a recordChange site added later ⇒ the snapshot no longer matches ⇒
    ///   unlabelled, with no edit needed at the new site.
    ///
    /// Every one of those failures is *a load burst that says nothing*, which is
    /// exactly the state v0.40 shipped; the failure the other way — the writer's
    /// own words labelled as the app's housekeeping — cannot be reached from
    /// here. Per-instance, never persisted; the label is provenance and moves no
    /// judgment (`SynthesisSource.anchorSplice`).
    internal var _pendingIsTheAnchorSpliceAlone: [Op.ParagraphChange]?

    /// F7 ping-pong damping. The discard handler auto-rewrites the `.md` with
    /// op-log truth on every while-open external edit. If op-log sync lags the
    /// `.md` (iCloud's normal failure mode), a version-skewed peer keeps
    /// writing anchored files, or two Macs judge a piece's lines differently
    /// (one holds what the other applies), two devices bounce rewrites
    /// indefinitely. After `discardDampThreshold` discards in a session we
    /// stop auto-rewriting (still snapshot, op log still authoritative in
    /// memory) and log ONCE. Any local edit re-arms rewriting (via
    /// `noteLocalEdit`).
    ///
    /// EVERY discard counts, a byte-identical re-delivery included (P3 plan
    /// 3's whole-branch Critical). Two Macs whose renders differ alternate
    /// between two byte-strings, so after the first round every delivery is a
    /// repeat; the old distinct-bytes count stayed at 1 and the pair traded
    /// rewrites without bound. The cost is that a presenter re-firing for the
    /// same bytes spends one of the threshold's discards — damping then
    /// engages early, which only stops a rewrite of a derived render.
    /// Plain per-instance state (not observable) — same lifecycle as
    /// `_orderingDirty`; reset on `noteLocalEdit`, never persisted.
    internal static let discardDampThreshold = 3
    internal var _discardCount = 0
    internal var _discardDampLogged = false

    /// Re-arm discard rewriting after a local edit — the writer is clearly the
    /// live source again, so a subsequent external divergence is a fresh event,
    /// not part of a bounce. Called from every local-edit path
    /// (`setFullText`/`setParagraph`) when a real change occurs. Cheap: an Int
    /// reset on the typing hot path.
    func noteLocalEdit() {
        guard _discardCount != 0 || _discardDampLogged else { return }
        _discardCount = 0
        _discardDampLogged = false
    }

    /// Internal autosave debounce (replaces DocumentStore.scheduleSave).
    internal var autosaveScheduler: DebounceScheduler<Void>!

    /// Test-observable count of close-time burst-flush failures that were
    /// handled (logged + pending durably re-flushed) rather than swallowed.
    /// Lets a regression test assert the failure was surfaced non-silently.
    /// Production code never reads it.
    internal private(set) var closeBurstFlushFailures: Int = 0

    /// Test-only override for the seal threshold used by close()/open-time
    /// maintenance. Production reads `OpLogStore.segmentSealThreshold`.
    internal static var segmentSealThresholdForTesting: Int? = nil

    /// Test-only override for this device's four writers and the chain memory
    /// every `Document.load` hands its `OpLogStore`. Production leaves both nil
    /// and gets `LocalIdentities.current` / `OpLogDeviceState.shared`.
    ///
    /// Why a seam at all (`segmentSealThresholdForTesting`'s shape): a test
    /// that asserts a SEAL was written needs identities that can sign, and the
    /// machine running the suite may have none — CI's VM has no Secure Enclave,
    /// so every actor there is the unsigned token twin and `sealChain`
    /// correctly writes nothing. Injecting
    /// `LocalIdentities.softwareForTesting()` makes the seal assertable without
    /// making the production path conditional on anything.
    ///
    /// **All four, not one** (P1b): a `Document.load` now names an ACTOR and
    /// derives its device string from this value, so a seam holding only the
    /// author would have an assistant load sign as the machine's real assistant
    /// key while its store trusted the fixture's. One value, four writers, no
    /// way for the two to disagree.
    ///
    /// A test that sets these MUST clear them in `tearDown`: they are
    /// process-wide, and a leaked signer would silently change what every
    /// later test's load can vouch for.
    internal static var localIdentitiesForTesting: LocalIdentities? = nil
    internal static var deviceStateForTesting: OpLogDeviceState? = nil

    /// Test-only overrides for the two device-local memories admission reads and
    /// writes: what this device last verified of a project's registry, and what
    /// it calls each device it has let in (signed op log P2b, spec §2.4).
    ///
    /// Both are process-wide files beside this machine's real keys, and both
    /// are WRITTEN by an admission — so a suite that admitted a fixture's
    /// throwaway key would leave a label for it in the writer's own memory
    /// forever. Same rule as the two seams above: a test that sets one clears
    /// it in `tearDown`.
    internal static var registryCacheForTesting: RegistryCache? = nil
    internal static var admissionMemoryForTesting: AdmissionMemory? = nil

    /// The ONE construction of an `OpLogStore` on a load path, so the two
    /// doors (strict and read-only recovery) cannot end up with different
    /// identities — which would mean one of them vouching for lines the other
    /// sets aside.
    internal static func makeLoadOpStore(
        projectURL: URL, presenter: NSFilePresenter?
    ) -> OpLogStore {
        OpLogStore(
            projectURL: projectURL,
            presenter: presenter,
            identities: loadIdentities,
            state: loadDeviceState,
            cache: loadRegistryCache)
    }

    /// This device's memory of the registries it has verified — the injected
    /// one when a suite has it, the process-wide one otherwise. Passing it
    /// explicitly rather than leaving `OpLogStore`'s `cache: nil` default is
    /// behaviour-identical in production (`TrustResolution` falls back to
    /// `.shared`), and is what lets a suite's admission and its loads reason
    /// about ONE memory instead of two.
    internal static var loadRegistryCache: RegistryCache {
        registryCacheForTesting ?? .shared
    }

    /// What this writer calls each device they have admitted (decision B2).
    internal static var loadAdmissionMemory: AdmissionMemory {
        admissionMemoryForTesting ?? .shared
    }

    /// This device's four writers — the injected quartet when a suite has one,
    /// this machine's own otherwise. The ONE place a load path asks who this
    /// device is, so the store that signs an op and the actor lookup that named
    /// its device string can never come from two different answers.
    internal static var loadIdentities: LocalIdentities {
        localIdentitiesForTesting ?? .current
    }

    /// What this device remembers about the op-log files it has written — the
    /// injected memory when a suite has one, the process-wide one otherwise.
    ///
    /// `makeLoadOpStore` spells the same fallback for the store it builds; this
    /// is for the readers that walk a FILE without one (the revocation mark's
    /// project-wide sweep), so a suite's injected state reaches them too rather
    /// than leaving them judging against this machine's real remembered heads.
    internal static var loadDeviceState: OpLogDeviceState {
        deviceStateForTesting ?? .shared
    }

    /// Test-only artificial delay injected inside the detached task-op disk
    /// append (`appendTaskOpInternal`). Makes the close-time drain race
    /// deterministically reproducible: with a delay set, an undrained
    /// `close()` returns before the append lands. Production leaves it nil.
    internal static var _testDelayTaskAppends: Duration? = nil

    /// In-flight detached task-op disk appends, keyed by a monotonic token so
    /// each self-prunes on completion (the set stays near-empty in steady
    /// state). `close()` drains these before husking so a prompt quit can't
    /// drop a task op or its ⌘Z compensating op (E1). See
    /// `appendTaskOpInternal` / `drainTaskAppends`.
    internal var inFlightTaskAppends: [UInt64: Task<Void, Never>] = [:]
    internal var _nextTaskAppendToken: UInt64 = 0

    internal init(
        url: URL, docId: String, device: String, session: String,
        presenter: NSFilePresenter?, opStore: OpLogStore,
        pending: PendingBuffer, burstScheduler: BurstScheduler,
        paragraphs: [String: String], sequence: [String],
        lastDiskEcho: EchoState
    ) {
        self.url = url
        self.docId = docId
        self.device = device
        self.session = session
        self.presenter = presenter
        self.opStore = opStore
        self.pending = pending
        self.burstScheduler = burstScheduler
        self.paragraphs = paragraphs
        self.sequence = sequence
        self.lastDiskEcho = lastDiskEcho
    }

    internal func recomputeDisplayText() {
        var rendered = ""
        for id in sequence {
            guard let text = paragraphs[id] else { continue }
            if !rendered.isEmpty { rendered.append("\n\n") }
            // Strip per-task `<!--t-XXXXXX-->` anchors from each paragraph
            // for editor display. The anchors are intentionally kept in
            // `paragraphs[id]` so V2 alignment can round-trip them through
            // `setFullText`; they only matter on disk + in op-log derivation,
            // never as visible glyphs in the editor. Mirror of how paragraph
            // anchors live in the .md but never in `displayText`.
            rendered.append(RenderFilter.stripTaskAnchorsInline(text))
        }
        // The page changed outside the identity door (a load, a merge, a
        // restore, a primitive, an accept): the door's memory and any
        // unconsumed edits describe another text. The one choke point for
        // them all; an unchanged render keeps both.
        let changedOutsideTheDoor = rendered != displayText || sequence != _identityBaselineOrder
        let oldText = displayText
        displayText = rendered
        if changedOutsideTheDoor { noteTextChangedOutsideTheDoor(from: oldText, oldOrder: _identityBaselineOrder) }
    }

    /// The opId of the newest op this Document has folded — the basis a stamped
    /// pending sequence is measured against (Issue 2b). `_opLogMirror` is kept in
    /// opId order by every append path, so its last element is the newest.
    internal var currentFoldBasis: String? { _opLogMirror.last?.opId }

    /// **What the pending file is stamped with** (fix round 2, I3): the one
    /// place a stamp is built, so no writer stamps an order and forgets what
    /// it saw. The lines folded (`seenLinesFolded`, kept as the mirror
    /// changes), the order taken in, and the witness of each paragraph in it
    /// the writer has taken out (what its removal would carry, read as the
    /// removal door reads it). O(paragraphs) for the witnesses, as the order
    /// the stamp writes already is; never O(lines).
    internal var pendingStamp: PendingBuffer.Stamp {
        func root(_ id: String) -> String { aliases[id] ?? id }
        let kept = Set(sequence.map(root))
        var witnesses: [String: String] = [:]
        for id in orderTakenIn where !kept.contains(root(id)) {
            let r = root(id)
            if let witness = removalWitnesses[r] ?? removalWitnesses[id] ?? latestChange[r] ?? latestChange[id] {
                witnesses[id] = witness
            }
        }
        return PendingBuffer.Stamp(
            basis: currentFoldBasis, seen: seenLinesFolded,
            orderTakenIn: orderTakenIn, witnesses: witnesses, arrangedFrom: arrangedFromOverride)
    }

    /// **The order the writer's unsaved rearrangement started from, where a
    /// merge has since moved `orderTakenIn` past it** (plan 2a Task 6, carry
    /// (a)). A line's `arrangedFrom` must be an order that stood when the
    /// writer began rearranging: a merge that keeps the writer's unsaved
    /// reorder (`rebasedOrder`) takes the merged order in as the new basis,
    /// and recording THAT would claim the writer rearranged an order they
    /// never saw. Lifecycle: set by the merge (`handleExternalLogChange`,
    /// through `rebasedLineBase`), only when the screen's order rearranges
    /// the merge's base and it is nil, to that base (so a second merge keeps
    /// the first one's); ended
    /// (nil) by the next own line that carries an order (`noteWritten`) and
    /// by a merge where the writer's re-minted copy stands; a flush writes it
    /// and then ends it; the autosave stamps it into the pending file
    /// (`Stamp.arrangedFrom`), so a crash's recovery burst writes it;
    /// `applyExternalText` leaves it. Read by `arrangedFrom`.
    @ObservationIgnored internal var arrangedFromOverride: [String]?

    /// **The order a rebased line was arranged from** (Task 6 review I2):
    /// one answer for the live merge and the crash recovery, which both
    /// rebase the writer's order (`page`) from the order it took in
    /// (`taken`) onto the log's.
    /// - The base a merge saved for an unsaved rearrangement (`saved`).
    /// - Else `taken`, only where the page rearranges it over the ids both
    ///   hold (the writer moved something: that is the order they moved
    ///   from).
    /// - Else nil: the order the log derives. A page that only added,
    ///   deleted or returned keeps the derived order's arrangement, peers'
    ///   moves included, so its line is a placement; `taken` there would
    ///   record a rearrangement the writer never made.
    internal nonisolated static func rebasedLineBase(
        saved: [String]?, taken: [String]?, page: [String]
    ) -> [String]? {
        if let saved { return saved }
        guard let taken else { return nil }
        let inTaken = Set(taken), onPage = Set(page)
        return taken.filter(onPage.contains) != page.filter(inTaken.contains) ? taken : nil
    }

    /// The order the next line that carries one says it was arranged from:
    /// the one an earlier merge saved (`arrangedFromOverride`), else the
    /// order taken in.
    internal var arrangedFrom: [String] { arrangedFromOverride ?? orderTakenIn }

    /// **The lines `_opLogMirror` holds, as the pending file records them**
    /// (fix round 2, M1): added to line by line in `appendToMirror`, and
    /// recomputed only where the mirror is assigned whole (`refoldMirror`):
    /// the load, a merge's re-read, the husk. So the autosave's stamp never
    /// walks the log on the main actor.
    @ObservationIgnored internal private(set) var seenLinesFolded = PendingBuffer.SeenLines(opIds: [])

    /// The mirror assigned whole: the one place `seenLinesFolded` is recomputed.
    internal func refoldMirror(_ ops: [Op]) {
        _opLogMirror = ops
        invalidateRestoreStandingMemo()
        seenLinesFolded = PendingBuffer.SeenLines(opIds: ops.lazy.map(\.opId))
    }

    /// Test seam: called off the main actor with the bytes and `url`, after
    /// the run's last main-actor check and before the coordinated,
    /// permit-checked write. Tests gate (block), fail (throw) or observe a
    /// write through it. Nil in production.
    @ObservationIgnored internal var autosaveWriteHook: (@Sendable (Data, URL) throws -> Void)?

    /// Test seam: called inside the off-main render closure, so a test can
    /// prove the render runs off the main thread. Nil in production.
    @ObservationIgnored internal var autosaveRenderHook: (@Sendable () -> Void)?

    /// How many autosaves have been queued. Test-observable: lets a test know
    /// a second call is waiting behind a held write.
    @ObservationIgnored internal private(set) var autosaveRunsQueued = 0

    /// The last autosave queued. Each run awaits the one before it, so runs
    /// are strictly serial (typing loop plan 1, Task 2). `close()` drains it.
    @ObservationIgnored private var autosaveRunTail: Task<Result<Void, any Error>, Never>?

    /// Render the op-log truth to the clean `.md` and write it.
    ///
    /// Returns only when THIS call's write has landed or failed (callers rely
    /// on it: the 750 ms scheduler, `close()`, the structural verbs that
    /// render before a move or a restore). The render and the coordinated
    /// write run off the main actor; the guards, the pending-mirror flush and
    /// the snapshot of `paragraphs`/`sequence` run on it.
    ///
    /// **Writes never go backwards.** Every call queues one run behind the
    /// previous one, and a run takes its snapshot only when its turn comes —
    /// so runs write in snapshot order, and no snapshot older than one already
    /// written is ever written. The queue is entered synchronously, before the
    /// first suspension, which is what lets `close()` drain everything a
    /// caller has started.
    internal func performAutosave() async throws {
        // Data-safety guard: a husked doc's `materialize()` is empty, so an
        // autosave firing after close() would write an EMPTY .md over the real
        // manuscript. close() drains every queued run BEFORE husking, so this
        // only rejects a stray post-close scheduler tail. A read-only recovery
        // doc has no scheduler at all, so this arm is belt for a hand-driven
        // call.
        if rejectMutationIfNotWritable("performAutosave") { return }
        autosaveRunsQueued += 1
        let previous = autosaveRunTail
        let run = Task { @MainActor () -> Result<Void, any Error> in
            _ = await previous?.value
            do {
                try await self.runAutosave()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        autosaveRunTail = run
        try await run.value.get()
    }

    /// One autosave, run in its turn (see `performAutosave`).
    private func runAutosave() async throws {
        // Re-asked in the run's turn: `close()` drains the queue before it
        // sets `isClosed`, so this is belt; a recovery doc never gets here.
        guard !isClosed, !isReadOnlyRecovery else { return }
        // Mirror pending buffer to disk for crash recovery. Carry the live
        // paragraph order so recovery is op-log-domain — not reconstructed from
        // the .md (ADR 0019). Stamp the basis (newest folded opId) so load can
        // tell a current pending order from one superseded by peer ops (Issue 2b).
        pending.setSequence(self.sequence, stampedFrom: pendingStamp)
        // The pending file is now the ONLY crash-recovery source (ADR 0019 made
        // the .md a clean derived render, no longer a fallback). A swallowed
        // `try?` here would drop the recovery mirror silently; record the
        // failure non-silently (matches close()'s catch) — the autosave still
        // proceeds to write the .md, but the forensic trace tells us the
        // pending mirror is stale.
        //
        // P3a Task 8: unless this Document declined to READ that file, in
        // which case it holds a crashed session's keystrokes this device may
        // not fold — and writing this Document's own (empty, or newer) mirror
        // over them would spend them. The `.md` below is still written: it is a
        // derived render of the op log, not a signed write.
        if mayWriteThePendingFile {
            do {
                try await pending.flushToDisk()
            } catch {
                documentLog.error(
                    "pending mirror flush failed for doc \(self.docId, privacy: .public); crash recovery may lose the un-bursted tail: \(error.localizedDescription, privacy: .public)")
            }
        }

        // A piece another device moved or trashed has no file at `url` any
        // more, and writing one would be a phantom (see `rendersToDisk`).
        // Asked in the run's turn, so a run queued before `stopRendering()`
        // writes nothing.
        guard !isClosed, rendersToDisk else { return }

        // The snapshot: value copies, so a `setFullText` during the render or
        // the write changes nothing here (it schedules a run of its own).
        let paragraphs = self.paragraphs
        let sequence = self.sequence
        // The companion's inputs, taken with the snapshot (`RenderIds.make`):
        // an id is named only where a line already holds its words — given
        // text by a line read or written (`idsGivenText`), and nothing of it
        // still in the pending buffer.
        let logged = self.idsGivenText
        let unwritten = Set(pending.snapshot().map(\.paragraphId)).union(pending.returnedIds)
        // Each named id's witness: the line this Document holds as its latest
        // change, by the root a copy id means (`noteWritten`, `takeIn`), with
        // what the told rule judges it by (`Op.Vouch.rendered`). The open that
        // reuses the id vouches for it with this (`Op.vouched`).
        let latestChange = self.latestChange
        let aliases = self.aliases
        let orderVouch = self.orderVouch
        let mirror = self._opLogMirror
        let holdsBlanks = DocumentFormat.ofManuscript(url: url).preservesHeldBlankLines
        // ADR 0019: the on-disk file is the clean display form (no ¶id / t-
        // anchors). The op log + in-memory NSTextStorage keep the anchors.
        let renderHook = self.autosaveRenderHook
        let (bytes, companion) = try await Self.offMain { () -> (String, RenderIds?) in
            renderHook?()
            let anchored = Materializer.materialize(paragraphs: paragraphs, sequence: sequence)
            let clean = MarkdownDisplayFilter.stripAnchors(anchored)
            // The witnesses' lines, found in one pass over the mirror.
            let wanted = Set(latestChange.values)
            var lineOf: [String: Op] = [:]
            for op in mirror where wanted.contains(op.opId) { lineOf[op.opId] = op }
            return (clean, RenderIds.make(
                anchored: anchored, clean: clean, preservesHeldBlankLines: holdsBlanks,
                logged: { logged.contains($0) && !unwritten.contains($0) },
                vouch: { id in
                    let root = aliases[id] ?? id
                    guard let opId = latestChange[root] ?? latestChange[id] else { return nil }
                    // A witness line not in the mirror cannot say what the told
                    // rule judges it by: the entry is left unnamed, never a
                    // prior-less vouch for a line that may be told.
                    guard let line = lineOf[opId] else { return nil }
                    return Op.Vouch.rendered(id, root: root, latest: line, aliases: aliases)
                },
                order: orderVouch, root: { aliases[$0] ?? $0 }))
        }
        // The render suspended: ask again before anything reaches the disk.
        guard !isClosed, rendersToDisk else { return }

        // **The echo knows the bytes in flight.** Recorded on the main actor
        // before the write starts, so a presenter callback for this write that
        // beats the landing hop below is still ours — and the landed bytes
        // stay ours too, for a callback about the PREVIOUS write.
        lastDiskEcho = lastDiskEcho.writing(bytes)
        let url = self.url
        let hook = self.autosaveWriteHook
        let permit = self.renderPermit
        nonisolated(unsafe) let presenter = self.presenter
        let wrote: Bool
        do {
            wrote = try await Self.offMain {
                try Self.coordinatedWrite(
                    Data(bytes.utf8), to: url, presenter: presenter,
                    permit: permit, hook: hook)
            }
        } catch {
            // Nothing landed (the write is atomic): the landed echo still
            // describes what is on disk.
            lastDiskEcho = lastDiskEcho.writeFailed()
            throw error
        }
        // `stopRendering()` came while the bytes were on their way: nothing
        // was written, and the landed echo still describes the disk.
        guard wrote else {
            lastDiskEcho = lastDiskEcho.writeFailed()
            return
        }
        lastDiskEcho = .afterWrite(bytes: bytes)
        await writeRenderIds(companion)
    }

    /// Test seam: runs off the main actor just before the companion is
    /// written or removed; a throw stands for a crash between the `.md` write
    /// and the companion's. Nil in production.
    @ObservationIgnored internal var renderIdsWriteHook: (@Sendable () throws -> Void)?

    /// **The render's companion** (`RenderIds`), written after its `.md`
    /// landed, in the same queued run, off the main actor: this device's file
    /// for this document replaced by `companion`, or removed where the render
    /// could name nothing. A hint, so a failure is logged and never thrown:
    /// the `.md` is written, and a companion left from an earlier render no
    /// longer matches its bytes. Crash between the two writes: the same.
    private func writeRenderIds(_ companion: RenderIds?) async {
        let projectRoot = opStore.projectURL
        let docId = self.docId
        let slug = DeviceSlug.make(from: device)
        let hook = self.renderIdsWriteHook
        do {
            try await Self.offMain {
                try hook?()
                if let companion {
                    try RenderIds.write(companion, projectRoot: projectRoot, docId: docId, device: slug)
                } else {
                    try RenderIds.remove(projectRoot: projectRoot, docId: docId, device: slug)
                }
            }
        } catch {
            documentLog.error(
                "render-ids companion not written for doc \(docId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Wait until every queued autosave run has finished, including any a
    /// finishing run's caller queued meanwhile. `close()` calls it before it
    /// husks, with no suspension between the last check and `isClosed`.
    private func drainAutosaveRuns() async {
        while let tail = autosaveRunTail {
            _ = await tail.value
            if autosaveRunTail == tail {
                autosaveRunTail = nil
                return
            }
        }
    }

    /// Run `work` on a global queue, off the main thread and off the
    /// cooperative pool (the coordinated write blocks its thread).
    nonisolated private static func offMain<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }

    /// The coordinated atomic write of the `.md`. Synchronous; called off
    /// the main actor. Returns false when the render permit was revoked and
    /// nothing was written.
    ///
    /// The test hook runs first, outside the coordination: two coordinated
    /// writers of one file in one process queue behind each other, so a hook
    /// held inside the block would order the writes by itself and hide
    /// whether the run queue does (`AutosaveOffMainTests`' disable
    /// experiment). The permit is asked inside the accessor block, under its
    /// lock, immediately before the bytes go down; the lock is held across
    /// the atomic write and nothing else — never a coordination wait, never
    /// an `await`.
    nonisolated private static func coordinatedWrite(
        _ data: Data, to url: URL, presenter: NSFilePresenter?,
        permit: RenderPermit,
        hook: (@Sendable (Data, URL) throws -> Void)?
    ) throws -> Bool {
        try hook?(data, url)
        let coord = NSFileCoordinator(filePresenter: presenter)
        var coordErr: NSError?
        var writeErr: Error?
        var wrote = false
        coord.coordinate(
            writingItemAt: url, options: .forReplacing, error: &coordErr
        ) { wu in
            do {
                wrote = try permit.writeIfGranted {
                    try data.write(to: wu, options: .atomic)
                }
            } catch {
                writeErr = error
            }
        }
        if let coordErr { throw coordErr }
        if let writeErr { throw writeErr }
        return wrote
    }

    /// **Whether `url` names a place inside `root`** — `Document.load`'s guard
    /// (tripwire 58): no `..` component, and its path below the root passes
    /// `SafeRelativePath.resolve`. Lexical, so a writer's own symlinked chapter
    /// or manuscript folder opens. Asked of the spelled URLs and of their
    /// symlink-resolved forms, so `/var` against `/private/var` is not an
    /// escape. A `Document`'s `url` never changes, so the load's answer holds
    /// for every later autosave.
    nonisolated static func isInsideProject(_ url: URL, root: URL) -> Bool {
        guard !url.pathComponents.contains("..") else { return false }
        let spellings = [(url.standardizedFileURL, root.standardizedFileURL),
                         (url.resolvingSymlinksInPath(), root.resolvingSymlinksInPath())]
        for (file, folder) in spellings {
            var prefix = folder.path
            if !prefix.hasSuffix("/") { prefix += "/" }
            guard file.path.hasPrefix(prefix) else { continue }
            let relative = String(file.path.dropFirst(prefix.count))
            if (try? SafeRelativePath.resolve(relative, under: root)) != nil { return true }
        }
        return false
    }

    /// Returns the current text of the paragraph with the given id, or nil
    /// if the id isn't in `sequence`. Read-only; mutation goes through
    /// `setParagraph(id:text:)`. Used by editor click handlers (e.g.,
    /// markdown-checkbox toggle) to read the in-memory paragraph before
    /// writing a flipped variant back.
    public func paragraph(id: String) -> String? {
        return paragraphs[id]
    }

    /// Returns the paragraph id of the paragraph containing `location` in
    /// `displayText`, or nil if no paragraph id can be determined.
    ///
    /// `location` is a **UTF-16 offset** expressed against `displayText`
    /// (i.e. the value of `textView.selectedRange.location` in the editor,
    /// which is an `NSRange` over `textView.string` — the stripped display
    /// form).  Both the clamp and the per-paragraph length must therefore use
    /// `NSString.length` (UTF-16 code units), not Swift `String.count`
    /// (Unicode grapheme clusters), and must operate on the **stripped**
    /// paragraph text — the same form that `recomputeDisplayText` produces —
    /// so that emoji (U+1F389 = 2 UTF-16 units, 1 grapheme) and task anchors
    /// (stripped by `RenderFilter.stripTaskAnchorsInline`) don't shift offsets.
    ///
    /// This mirrors `displayRange(forParagraphId:)` and the private
    /// `TaskAnchorAlignment.cursorParagraph`, both of which already use
    /// `(stripped as NSString).length`.
    ///
    /// Cost: O(characters up to `location`). Fine at human typing speed
    /// (a few times per second) even for large manuscripts (~100 KB).
    public func paragraphId(at location: Int) -> String? {
        // Walk paragraphs in sequence order — the same order as displayText —
        // accumulating the UTF-16 display-offset to find which paragraph the
        // cursor is in, then return that paragraph's id.
        let displayLength = (displayText as NSString).length
        let clamped = max(0, min(location, displayLength))
        var offset = 0
        for id in sequence {
            guard let text = paragraphs[id] else { continue }
            // Strip inline task anchors before measuring — they are invisible
            // in displayText, so raw text.count would over-count the length
            // and push subsequent paragraphs' offset windows forward.
            let stripped = RenderFilter.stripTaskAnchorsInline(text)
            let length = (stripped as NSString).length
            // The paragraph covers [offset, offset + length).
            // The "\n\n" separator is at [offset+length, offset+length+2).
            // Cursor at offset+length is still "inside" this paragraph
            // (end of its content, before the separator).
            if clamped <= offset + length {
                return id
            }
            offset += length + 2  // +2 for "\n\n" separator (2 UTF-16 code units)
        }
        // Cursor is past all paragraphs — return the last id if any.
        return sequence.last
    }

    /// Returns the paragraph id at `location` (a UTF-16 offset into
    /// `displayText`) AND that paragraph's UTF-16 range within `displayText`,
    /// or nil if no paragraph can be determined. Used by the review toolbar to
    /// translate an absolute selection into a paragraph-relative span anchor.
    ///
    /// Same walk + same stripped/UTF-16 length discipline as `paragraphId(at:)`
    /// (anchors are invisible in `displayText`, so measure the stripped form in
    /// UTF-16 code units).
    public func paragraphRange(at location: Int) -> (id: String, range: NSRange)? {
        let displayLength = (displayText as NSString).length
        let clamped = max(0, min(location, displayLength))
        var offset = 0
        var lastId: String?
        var lastRange = NSRange(location: 0, length: 0)
        for id in sequence {
            guard let text = paragraphs[id] else { continue }
            let stripped = RenderFilter.stripTaskAnchorsInline(text)
            let length = (stripped as NSString).length
            if clamped <= offset + length {
                return (id, NSRange(location: offset, length: length))
            }
            lastId = id
            lastRange = NSRange(location: offset, length: length)
            offset += length + 2  // +2 for "\n\n" separator
        }
        // Cursor past all paragraphs — return the last paragraph if any.
        if let lastId { return (lastId, lastRange) }
        return nil
    }

    /// Returns the NSRange within `displayText` covering the paragraph with
    /// the given id, or nil if the id isn't in `sequence`. Used by editor
    /// navigation (e.g., clicking an annotation row jumps the textView to
    /// the anchored paragraph). The range corresponds to the stripped
    /// display form — anchors aren't visible there — and to the structure
    /// that `recomputeDisplayText` produces: paragraphs joined by "\n\n".
    public func displayRange(forParagraphId paragraphId: String) -> NSRange? {
        // Compute offsets against the STRIPPED form (what the editor shows).
        // `paragraphs[id]` carries `<!--t-XXXXXX-->` task anchors that don't
        // appear in displayText. Using raw lengths here drifted every
        // paragraph's offset by the cumulative anchor-character count of
        // prior paragraphs — the last paragraph was most wrong, which is
        // why "click last task" missed the target paragraph (Bug 1) and
        // earlier clicks landed a few characters past paragraph start
        // (Bug 3).
        var offset = 0
        for id in sequence {
            guard let text = paragraphs[id] else { continue }
            let stripped = RenderFilter.stripTaskAnchorsInline(text)
            let length = (stripped as NSString).length
            if id == paragraphId {
                return NSRange(location: offset, length: length)
            }
            offset += length
            offset += 2  // "\n\n" separator between paragraphs
        }
        return nil
    }

    /// **Every paragraph's display range, in one pass** (shell p5 Task 2,
    /// fix round 1): `displayRange(forParagraphId:)` for the whole sequence
    /// at the cost of one call, so View ▸ Margin places all its marks
    /// without a walk per mark.
    public func displayRanges() -> [String: NSRange] {
        var ranges: [String: NSRange] = [:]
        ranges.reserveCapacity(sequence.count)
        var offset = 0
        for id in sequence {
            guard let text = paragraphs[id] else { continue }
            let length = (RenderFilter.stripTaskAnchorsInline(text) as NSString).length
            if ranges[id] == nil { ranges[id] = NSRange(location: offset, length: length) }
            offset += length + 2
        }
        return ranges
    }

    public func materialize() -> String {
        return Materializer.materialize(
            paragraphs: paragraphs, sequence: sequence)
    }

    /// Returns the full op log for this document, ordered by `op_id`
    /// (ULID timestamp-prefixed → chronologically stable across devices).
    /// Prefers the in-memory mirror populated at `load(...)`; falls back
    /// to a disk read only if the mirror hasn't been seeded yet.
    public func opLog() async throws -> [Op] {
        if !_opLogMirror.isEmpty { return _opLogMirror }
        return try await opStore.load(docId: docId)
    }

    // MARK: - Cursor side-channel for V2 task-anchor alignment

    /// Record the latest selection-change cursor offset. Called by the
    /// editor coordinator's `textViewDidChangeSelection` so V2 alignment in
    /// `setFullText` knows where the caret was *before* a text edit. Plain
    /// storage — no version bump, no cache invalidation, no observable
    /// surface. Cheap to call on every selection change.
    public func recordCursorAt(_ offset: Int) {
        _lastSeenCursor = offset
    }

    /// Record the post-edit cursor position captured by the editor
    /// coordinator inside `textDidChange`, just before the binding setter
    /// fires. Consumed by the next `setFullText` call. Like
    /// `recordCursorAt(_:)`, this is plain storage — no observation.
    public func recordPostEditCursor(_ offset: Int) {
        _pendingPostEditCursor = offset
    }

    // === Mutation API (Task 6) ===
    /// `reporting` is the one way a writer outside an editor view tells the
    /// identity door what it did, in the same call as the write
    /// (`WriterReport`; `TripwireGrepTests.test_everySetFullTextCallerNamesItsAct`):
    /// nil only from an editor's binding, whose view reports its own edits
    /// through the side channel.
    public func setFullText(
        _ text: String,
        preEditCursor: Int? = nil,
        postEditCursor: Int? = nil,
        reporting report: WriterReport? = nil
    ) {
        // A closed doc is husked + abandoned; a late binding write (e.g. a
        // still-referenced zombie) must no-op rather than resurrect the husk
        // (which would parse `text` against empty prior state and re-populate
        // paragraphs). documentLog.error records the misuse.
        if rejectMutationIfNotWritable("setFullText") {
            // The editor's text and this page part here; what it reported
            // describes a delivery that never landed.
            _recordedEdits = []
            _recordedEditsUnreportable = false
            return
        }
        if let report { takeTheWritersReport(report) }
        // Parse-once keystroke path (perf fix B). The prior stored state is
        // already in hand as `paragraphs`/`sequence` — the load path and this
        // method's own orphan-prune below enforce `paragraphs.keys ⊆ sequence`,
        // so `{id: paragraphs[id]}` over `sequence` IS the same {id: anchored
        // text} map that `parse(materialize(paragraphs, sequence))` produced
        // before. We therefore skip the prior-side materialize→parse roundtrip
        // (two whole-doc parses) AND the next-side re-parse (another two): the
        // ONLY new bytes are the display `text`, so we parse exactly that once
        // and let `RenderFilter.restorePairs` reattach ids in-process.
        //
        // `priorById` carries the *anchored* prior text (V2 alignment + change
        // detection need the anchors). `restorePairs`, by contrast, compares
        // against anchor-STRIPPED text (the displayed text is anchor-free), so
        // it gets its own stripped map. Two distinct dictionaries — kept
        // distinct deliberately (see RenderFilter.restorePairs doc).
        var priorById: [String: String] = [:]
        var priorByIdStripped: [String: String] = [:]
        for id in sequence {
            guard let anchored = paragraphs[id] else { continue }
            priorById[id] = anchored
            // Strip is the identity for any paragraph carrying no `<!--`
            // (a task anchor is `<!--t-…-->`), so skip the regex for the
            // overwhelming majority of paragraphs — only the anchored few
            // pay the NSRegularExpression. Behavior-identical: the regex
            // literal requires `<!--` to match.
            priorByIdStripped[id] = anchored.contains("<!--")
                ? RenderFilter.stripTaskAnchorsInline(anchored)
                : anchored
        }

        // The held-blank rule (E1) is the format's: `DocumentFormat
        // .preservesHeldBlankLines`, the same question Bootstrap and
        // `Document.load` ask, so the same doc splits into the same ¶s on
        // every path.
        let heldBlanks = DocumentFormat.ofManuscript(url: url).preservesHeldBlankLines
        let displayParsed = ParagraphParser.parse(text, preservesHeldBlankLines: heldBlanks)
        // `pairs`: ids in display order paired with the (anchor-free) display
        // text. Chosen from the edits the editor reported when there are
        // any; otherwise, and whenever they cannot be used, by the words
        // (`RenderFilter.restorePairs`), a named and counted fallback.
        let pairs = chooseIdentities(
            for: text, displayParsed: displayParsed, priorByIdStripped: priorByIdStripped,
            preservesHeldBlankLines: heldBlanks)

        // V2 task-anchor alignment (spec §2.4.1). Inputs:
        //   - priorById[id] is the *anchored* prior paragraph text.
        //   - pairs[*].text is the *anchor-free* new paragraph text
        //     (the display text strips task anchors).
        // The aligner re-injects task anchors per paragraph, runs a
        // cross-paragraph correlation pass to detect cut/paste with
        // cursor bias, and reports anchors that couldn't be paired —
        // those become .taskArchive ops at the end of this method.
        let effectivePre = preEditCursor ?? _lastSeenCursor
        let effectivePost = postEditCursor ?? _pendingPostEditCursor
        _pendingPostEditCursor = nil
        let alignment = TaskAnchorAlignment.align(
            priorById: priorById,
            nextParagraphs: pairs.map { (id: $0.id, text: $0.text) },
            priorSequence: sequence,
            nextSequence: pairs.map(\.id),
            preEditCursor: effectivePre,
            postEditCursor: effectivePost)

        // Collect changes and the new sequence. Use the V2-restored
        // (anchor-bearing) paragraph text rather than the raw display
        // text so the on-disk .md keeps its anchors across the round-trip.
        var changes: [Op.ParagraphChange] = []
        var newSequence: [String] = []
        var returnedHere: Set<String> = []
        for case .returned(let id) in lastIdentityOutcome?.slots ?? [] { returnedHere.insert(id) }
        for pair in pairs {
            let id = pair.id
            newSequence.append(id)
            let restored = alignment.restoredById[id] ?? pair.text
            // A paragraph the door brought back (`.returned`) was not on the
            // page: its `prior` is what this Mac last saw of it, and its words
            // are recorded even where they are those words.
            let onPage = priorById[id]
            let prior = onPage ?? (returnedHere.contains(id) ? wordsLastSeen(of: id) : nil)
            if onPage == nil || prior != restored {
                changes.append(.init(paragraphId: id, prior: prior, next: restored))
                pending.recordChange(
                    paragraphId: id, prior: prior, next: restored)
            }
        }

        // Update internal derived state.
        var newParagraphs: [String: String] = paragraphs
        for change in changes {
            newParagraphs[change.paragraphId] = change.next
        }
        let sequenceChanged = (newSequence != sequence)
        if sequenceChanged {
            markOrderingChanged()
        }
        // Detect paragraph DELETIONS — any id in the prior sequence that's
        // missing from the next sequence. Flag a sweep so the next burst
        // flush archives annotations anchored to removed paragraphs.
        let removedIds = Set(self.sequence).subtracting(Set(newSequence))
        if let reason = SweepReason.userTyped(
            removed: Document.removedForTheSweep(removedIds, standing: newSequence, aliases: aliases)) {
            flagSweep(reason)
        }
        // Prune `paragraphs` entries whose ids left `sequence` — without
        // this, merging two paragraphs (or any edit that drops a
        // paragraph_id) leaves its last-known text lingering in the map.
        // The inline-task deriver walks every paragraph entry (not just
        // sequence members) so an orphan paragraph would surface as a
        // phantom task in the Tasks pane until the next reload. Same
        // invariant we enforce at load time (`paragraphs.keys ⊆ sequence`)
        // applied live during editing. Annotations sweep is already
        // gated on `removedIds` via the SweepReason above, so this is
        // safe — annotations attached to removed paragraphs flow through
        // their own archive path.
        for orphanId in removedIds {
            newParagraphs.removeValue(forKey: orphanId)
        }
        self.paragraphs = newParagraphs
        self.sequence = newSequence
        _identityBaselineOrder = newSequence
        // A paragraph the door saw come back is marked returned, so the burst
        // that writes its words brings it back on every device.
        recordTheDeliverysReturns()
        recordTheDeliverysJoinsAndSplits(pairs)

        // Tickle the burst scheduler so the typing_burst op fires on
        // idle / max thresholds.
        if !changes.isEmpty || sequenceChanged {
            burstScheduler.recordActivity()
            autosaveScheduler.schedule(())
            noteLocalEdit()   // F7: a local edit re-arms discard rewriting
        }

        // Inline-task fast path. Tasks pane reactivity expects "type
        // `- [ ]` → row appears" within a keystroke or two. Without this,
        // the cache only invalidates on burst flush (30s idle), so newly
        // typed checkboxes don't surface until the user idles or switches
        // documents. Scan only the affected paragraph deltas — non-
        // checkbox typing stays off the observable-write hot loop per
        // the annotation-storm reasoning above.
        let touchesTasks = changes.contains { change in
            Self.changeTouchesTaskMarkup(
                prior: change.prior, next: change.next)
        }
        // Also invalidate when a paragraph was REMOVED — its inline
        // tasks vanish even though no `change` exists for the removed
        // id (setFullText only emits changes for parsed paragraphs).
        // Without this, merging two checkbox paragraphs leaves the
        // pre-merge inline tasks frozen in the cache.
        if touchesTasks || !removedIds.isEmpty
            || !alignment.archivedAnchors.isEmpty {
            invalidateTasksCache()
        }

        // V2 alignment Pass 3: emit .taskArchive ops for every prior task
        // anchor that couldn't be paired with a new line. The cause is
        // recorded in `provenance.userResponse = "user-deleted"` so the
        // history pane can distinguish writer-deleted-the-line from explicit
        // kebab-Archive. These ops route through appendTaskOpInternal which
        // invalidates the cache (already done above, idempotent).
        for archived in alignment.archivedAnchors {
            let synth = "inline:\(docId):\(archived.anchorId)"
            let op = Op(
                opId: ULID.generate(),
                docId: docId, at: Date(),
                device: device, session: session,
                kind: .taskArchive,
                changes: [], sequence: nil,
                provenance: Op.Provenance(
                    sessionId: session,
                    userResponse: "user-deleted",
                    taskId: synth))
            appendTaskOpInternal(op)
        }

        // Intentionally NO per-keystroke annotation work here. Earlier
        // attempts to invalidate the annotation cache and schedule a sweep
        // on every keystroke created an observable-write storm: Annotations pane
        // observes `annotations(filter:)`, whose evaluation transitively
        // observes `paragraphs` on the @Observable Document. Bumping
        // `annotationsVersion` on every keystroke triggered cascading
        // re-renders (AttributeGraph cycle detection + NSHostingView
        // reentrant-layout warnings + applyExternalText feedback into
        // NSTextView that desynced its spellchecker ranges).
        //
        // Staleness + paragraph-deletion auto-archive run at typing-burst
        // flush time (flushBurstNow) instead, which fires every 30s idle /
        // 90s max. That's invisible to the user but eliminates the hot
        // observable-write path.

        // ONE @Observable write at the end — but mirror the user's input
        // VERBATIM rather than re-rendering from paragraphs. ParagraphParser
        // strips trailing whitespace and newlines from paragraph text; a
        // round-trip through recomputeDisplayText() would shorten what the
        // user just typed (e.g. pressing Enter at end of paragraph yields
        // textView.string="Hello\n" but paragraphs={id:"Hello"} renders to
        // "Hello"). SwiftUI then sees displayText shorter than textView.string
        // and fires applyExternalText, which clobbers cursor position and —
        // when NSSpellChecker / inline-prediction has a pending marked-range
        // mid-correction — underflows the selection fixup and crashes
        // (`Range {N, UInt.max-2} out of bounds`).
        //
        // The canonical state for ops lives in paragraphs/sequence (updated
        // above). The .md on disk is materialized via materialize(). Both of
        // those paths normalize whitespace, which is the existing data-loss
        // tradeoff we already documented. But the live editor view must
        // stay byte-for-byte synchronized with textView.string while the
        // user is typing, or NSTextView's invariants break.
        displayText = text
    }

    public func setParagraph(id: String, text: String) {
        if rejectMutationIfNotWritable("setParagraph") { return }
        if rejectTextWriteIfNotPermitted("setParagraph") { return }
        let prior = paragraphs[id]
        guard prior != text else { return }
        pending.recordChange(paragraphId: id, prior: prior, next: text)
        paragraphs[id] = text
        burstScheduler.recordActivity()
        autosaveScheduler.schedule(())
        noteLocalEdit()   // F7: a local edit re-arms discard rewriting
        // Inline tasks are derived from paragraph text. The pane checkbox
        // click handler routes through here for status flips, and writers
        // expect the pane to refresh immediately — not at the 30s burst
        // boundary. Cheap guard: only invalidate when checkbox markup is
        // actually touched, keeping non-checkbox typing off the
        // observable-write hot path (see setFullText note for the cycle
        // /reentrant-layout history).
        if Self.changeTouchesTaskMarkup(prior: prior, next: text) {
            invalidateTasksCache()
        }
        recomputeDisplayText()
    }

    public func insertParagraph(after: String?, text: String) -> String {
        if rejectMutationIfNotWritable("insertParagraph") { return "" }
        if rejectTextWriteIfNotPermitted("insertParagraph") { return "" }
        // Unique against the doc's live id population (birthday hazard over
        // the ~1.05M id space — see ParagraphID.mintUnique).
        // …and against every id a line has given text (fix round 1, M1): a
        // reused one is not marked `created`, and a removal of the paragraph
        // it once named could cover the new one.
        let newId = ParagraphID.mintUnique(
            excluding: Set(sequence).union(paragraphs.keys).union(idsGivenText))
        paragraphs[newId] = text
        if let after, let idx = sequence.firstIndex(of: after) {
            sequence.insert(newId, at: idx + 1)
        } else {
            sequence.append(newId)
        }
        markOrderingChanged()
        pending.recordChange(paragraphId: newId, prior: nil, next: text)
        burstScheduler.recordActivity()
        autosaveScheduler.schedule(())
        // Annotation cache + sweep are deferred to flushBurstNow to keep
        // the keystroke path off the observable-write hot loop. See note in
        // setFullText for the cycle-detection / reentrant-layout reasoning.
        recomputeDisplayText()
        return newId
    }

    /// **The one way a paragraph that left returns under its own id**
    /// (recorded, not guessed, plan 1 Task 5; design part 3). Posture is the
    /// caller's: the identity door's delivery (⌘Z, a cut's paste, an emptied
    /// line retyped) or a restore that has asked it.
    ///
    /// Puts `id` back after `after` (nil: first) with `text`, records the
    /// change (a `restored` mark alone brings nothing back into play,
    /// `ParagraphMembership`), and marks it returned (`PendingBuffer
    /// .markReturned`): the next burst writes `restored: [id]` beside its
    /// words, and once that line lands reopens the notes the deletion sweep
    /// archived on it (`reopenNotesOwedToReturns`). The change's `prior` is
    /// what this Mac last saw of it (`wordsLastSeen`), so the told rule
    /// judges it.
    ///
    /// - `id` already on the page (the door's delivery has placed it, with its
    ///   words): nothing moves, nothing is written twice, its words stand;
    ///   only the return is marked.
    /// - `after` not on the page: no place is guessed. Nothing changes, and
    ///   the answer is false for the caller to tell.
    ///
    /// The page re-renders through `recomputeDisplayText()`, so the door's
    /// memory starts again from it, as for every change outside the door.
    @discardableResult
    func returnParagraph(id: String, after: String?, text: String) -> Bool {
        if rejectMutationIfNotWritable("returnParagraph") { return false }
        if sequence.contains(id) {
            pending.markReturned(id)
            pending.dropJoin(absorbed: id)
            pending.dropGuess(id)
            return true
        }
        if rejectTextWriteIfNotPermitted("returnParagraph") { return false }
        let index: Int
        if let after {
            guard let at = sequence.firstIndex(of: after) else {
                documentLog.error(
                    "returnParagraph refused on \(self.docId, privacy: .public): the paragraph to follow is not on the page")
                return false
            }
            index = at + 1
        } else {
            index = 0
        }
        paragraphs[id] = text
        sequence.insert(id, at: index)
        markOrderingChanged()
        pending.recordChange(paragraphId: id, prior: wordsLastSeen(of: id), next: text)
        pending.markReturned(id)
        pending.dropJoin(absorbed: id)
        pending.dropGuess(id)
        burstScheduler.recordActivity()
        autosaveScheduler.schedule(())
        noteLocalEdit()
        if Self.changeTouchesTaskMarkup(prior: nil, next: text) { invalidateTasksCache() }
        recomputeDisplayText()
        return true
    }

    public func deleteParagraph(id: String) {
        if rejectMutationIfNotWritable("deleteParagraph") { return }
        if rejectTextWriteIfNotPermitted("deleteParagraph") { return }
        guard paragraphs[id] != nil else { return }
        let priorText = paragraphs[id]
        paragraphs.removeValue(forKey: id)
        sequence.removeAll { $0 == id }
        markOrderingChanged()
        if let reason = SweepReason.userTyped(
            removed: Document.removedForTheSweep([id], standing: sequence, aliases: aliases)) {
            flagSweep(reason)
        }
        // Record deletion as an op with empty next text (consumer-visible
        // marker that the paragraph went away; sequence change carries the
        // ordering).
        pending.recordChange(paragraphId: id, prior: priorText, next: "")
        burstScheduler.recordActivity()
        autosaveScheduler.schedule(())
        // Annotation cache + sweep are deferred to flushBurstNow to keep
        // the keystroke path off the observable-write hot loop. See note in
        // setFullText for the cycle-detection / reentrant-layout reasoning.
        recomputeDisplayText()
    }

    public func reorder(sequence: [String]) {
        if rejectMutationIfNotWritable("reorder") { return }
        if rejectTextWriteIfNotPermitted("reorder") { return }
        self.sequence = sequence
        markOrderingChanged()
        // No paragraph-change ops for pure reorder; the next typing_burst
        // emission will carry the new sequence as its `sequence` field.
        burstScheduler.recordActivity()
        autosaveScheduler.schedule(())
        // Annotation cache + sweep are deferred to flushBurstNow to keep
        // the keystroke path off the observable-write hot loop. See note in
        // setFullText for the cycle-detection / reentrant-layout reasoning.
        recomputeDisplayText()
    }

    /// Say something to the writer. `Document` has no view, so this is the
    /// whole of its writer-facing surface: a project-scoped
    /// `.maughamDocumentNotice` the open window renders in its toast
    /// (`RewindModifier`). Used where the alternative was `documentLog` and
    /// nothing else — a declined ⌘Z (RULING-7, RULING-22) or a batch of
    /// auto-archived notes (RULING-32).
    ///
    /// `opStore.projectURL` is the project root, not this doc's file, so the
    /// scope matches what `RewindModifier` subscribes with.
    internal func notifyWriter(_ message: String) {
        MaughamEvent.postNotice(message, projectURL: opStore.projectURL)
    }

    /// An annotation undo refused at fire time (RULING-22). Never posts in the
    /// moment — it accumulates, and one report at the boundary spends whatever
    /// the burst declined (`_declinedUndosSinceLastReport`).
    ///
    /// **The boundary is one main-actor hop after the last of the batch's undo
    /// closures.** `NSUndoManager.undo()` runs every closure in the event group
    /// SYNCHRONOUSLY, and each hops its op-log append into a fresh
    /// `Task { @MainActor }` (`OpUndoRegistrar`) — so by the time the FIRST
    /// decline runs, every sibling's task is already enqueued on this actor,
    /// and the report task created here is enqueued behind all of them. A
    /// declining closure never suspends (the drift re-check is a synchronous
    /// read of the derived projection), so every decline in the burst has
    /// landed in the dictionary before the report runs. No timer, no debounce,
    /// nothing to tune: the hop IS the boundary, and it is the same one
    /// `awaitPendingUndoWork()` lets a test stand on.
    internal func declineUndo(_ decline: UndoDecline) {
        _declinedUndosSinceLastReport[decline, default: 0] += 1
        guard _undoDeclineReportTask == nil else { return }
        _undoDeclineReportTask = Task { @MainActor [weak self] in
            self?.reportDeclinedUndos()
        }
    }

    /// Spend the burst's declines: one sentence per verb that declined, in
    /// `UndoDecline`'s own order so a batch spanning two verbs says the same
    /// two sentences in the same order every time (a dictionary's is not
    /// stable). One deliberate click is one verb, so two sentences is the rare
    /// case — and two honest ones beat one that names neither verb.
    private func reportDeclinedUndos() {
        _undoDeclineReportTask = nil
        let counts = _declinedUndosSinceLastReport
        _declinedUndosSinceLastReport = [:]
        for decline in UndoDecline.allCases {
            guard let n = counts[decline], n > 0 else { continue }
            notifyWriter(decline.sentence(count: n))
        }
    }

    /// **Waits for a merge in flight** (Task 1d). The merge takes in another
    /// Mac's order and writes the writer's own rebased on it
    /// (`handleExternalLogChange`); a burst written in the middle, by the
    /// timer, ⌘S, a compiler check or a close, would carry the order from
    /// before the merge and, being newest, take the other Mac's new paragraphs
    /// out of the text on every Mac. The merge's own flush is `emitBurst`.
    ///
    /// **One flush at a time** (#167 T5). A caller that arrives while a burst
    /// is being written waits for it, then writes once more only if something
    /// is still unwritten (typing made during that append). Two at once would
    /// each emit the buffer as they found it: the second line carries the
    /// paragraph's old `prior` over the first's words (a told-rule note about
    /// the writer's own typing), and the two forgets leave an entry whose
    /// before equals its after. The merge wait is asked again after each wait,
    /// since a merge can begin while this one waits for the flight.
    public func flushBurstNow() async throws {
        var waited = false
        while true {
            await awaitNoMergeInFlight()
            guard burstInFlight else { break }
            waited = true
            await awaitBurstLanded()
        }
        if waited && nothingUnwritten { return }
        try await emitBurst()
    }

    /// **Nothing is waiting to be written**: no paragraph change pending, no
    /// ordering change since the load, and no return on the page unwritten. The one predicate behind both
    /// waiters' skips (`flushBurstNow`, `emitBurst`) and `emitBurstOnce`'s
    /// emit gate, so a waiter skips only what that gate would not write.
    ///
    /// A skipping waiter also skips the flight's seal, its orphan sweep and
    /// its summary: the flight it waited for ran all three. One overlap is
    /// older than the single flight and not widened by it (final review
    /// D-b): `emitBurstOnce` clears `_pendingSweep` after awaiting its own
    /// sweep, so a sweep flagged by another restore inside that await is
    /// cleared unrun — an open note left over a removed paragraph, no words
    /// lost.
    internal var nothingUnwritten: Bool {
        pending.isEmpty() && !_orderingChangedSinceLoad && !aReturnIsUnwritten
    }

    /// A paragraph marked returned (`PendingBuffer.returned`) that is on the
    /// page: its `restored` mark is unwritten even where its words are not
    /// (an earlier flight carried them, or spent an equal entry), so the
    /// emit gate writes it and a waiter does not skip it.
    private var aReturnIsUnwritten: Bool {
        pending.returnedIds.contains { sequence.contains($0) }
    }

    /// The burst itself: `flushBurstNow` without the merge wait. Called
    /// directly only from inside the merge, which is what the wait waits for.
    /// It joins the one flight all the same: a merge that began during a
    /// flush's append writes after that append, never beside it.
    internal func emitBurst() async throws {
        var waited = false
        while burstInFlight {
            waited = true
            await awaitBurstLanded()
        }
        if waited && nothingUnwritten { return }
        // The flight runs in this caller, inline: an uncontended flush
        // suspends exactly where it always did (an unstructured Task here
        // moved every caller's next step a hop later). No suspension between
        // the check above and this line, so no second flight can start.
        burstInFlight = true
        defer {
            burstInFlight = false
            let waiters = burstWaiters
            burstWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        try await emitBurstOnce()
    }

    /// Parks until the burst in flight has landed (or failed). A waiter
    /// re-checks `burstInFlight` on waking: another waiter may have started
    /// the next flight first.
    private func awaitBurstLanded() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            burstWaiters.append(waiter)
        }
    }

    /// One burst, as it always was: what `emitBurst` runs in its flight.
    private func emitBurstOnce() async throws {
        // Everything below this line appends ops, clears the pending buffer or
        // sweeps annotations — writes, every one. `close()` calls it while the
        // doc is still writable, so the normal path is unaffected; this rejects
        // a stray post-close call (which would append against husked state) and
        // a recovery doc's flush (spec §4: a partial view writes nothing).
        if rejectMutationIfNotWritable("flushBurstNow") { return }
        let hadPending = !pending.isEmpty()
        // Emit an op when there are pending TEXT changes OR an ordering-only
        // edit that recorded nothing in the pending buffer but flipped
        // `_orderingDirty` (a paragraph DELETE or a pure REORDER — `setFullText`
        // only records changes for paragraphs still present, so a deletion
        // leaves `pending` empty). Without the second arm, a delete-then-quit
        // emitted no op at all: the ordering change never reached the op log,
        // so the next load re-derived the pre-delete order and the paragraph
        // resurrected (F1). The sequence-only burst (`changes: []`, explicit
        // `sequence`) is that change's durable record — for this session and
        // for cross-device sync.
        //
        // Gated on `_orderingChangedSinceLoad` (NOT `_orderingDirty`): the
        // latter inits TRUE to anchor the first burst's keyframe, so an
        // untouched doc's close() would otherwise emit a junk sequence-only op
        // every open/close cycle. `_orderingChangedSinceLoad` inits FALSE and
        // flips true only on a genuine delete / reorder / insert, so this arm
        // fires only when ordering actually changed with nothing in `pending`.
        // Returned, not yet flushed (`PendingBuffer.returned`): read with the
        // snapshot, spent only once the line lands. A paragraph marked and on
        // the page is written even when nothing else is (`nothingUnwritten`).
        let returnMarks = pending.returnedMarks()
        // Joined and split, not yet written (`PendingBuffer.joins`, plan 2a
        // Task 6): read with the snapshot, spent only once the line lands.
        let joinMarks = pending.joinMarks(), splitMarks = pending.splitMarks()
        // Guessed, not yet written (`PendingBuffer.guessed`, plan 2a Task 7):
        // read with the snapshot, spent only once the line lands.
        let guessMarks = pending.guessMarks()
        // The paragraphs this line brings back (`restored`), whose notes the
        // deletion sweep archived are reopened once it has landed.
        var restoredByThisLine: [String] = []
        // Together: `!nothingUnwritten`, the waiters' skip negated.
        if !nothingUnwritten {
            let changes = hadPending ? pending.snapshot() : []
            // Keyframed sequence emission (ADR 0016 / growth spec §4.1):
            // attach `sequence` only when this writer changed the ordering
            // since the last sequence-bearing burst (`_orderingDirty`; see it
            // for why there is no first-burst anchor or floor). Otherwise emit
            // nil — the deriver carries the last explicit sequence forward
            // (`Deriver.derive`), so cross-Mac merge still sees every ordering
            // change. An ordering-only burst only reaches here with
            // `_orderingDirty` set, so `emitSequence` is always true for it —
            // the sequence IS its payload.
            let emitSequence = _orderingDirty
            // What this burst emits, fixed before it awaits the append (H1,
            // #152): `changes` above, and the ordering generation its
            // `sequence` reflects. The clear below is relative to this
            // snapshot, so a change made during the append stays for the next
            // burst. Today nothing can make one: the append never yields the
            // main actor (`OpLogAppendNeverSuspendsTests`, #174), and the H1
            // tests make the window synchronously through
            // `beforeChainedAppendForTesting`. The guard is defence against a
            // suspension being added to the append later.
            let orderingGenerationEmitted = _orderingGeneration
            // P3a Task 8: a burst is manuscript text, and manuscript text is
            // the AUTHOR's whatever actor opened this document. The redirect is
            // a no-op for the writer's own editor (loaded `.author`) and for
            // every test device string; it fires for a document opened through
            // MCP or by the translation pipeline, whose only route into the
            // pending buffer is the load path's own anchor splice
            // (`applyMintedAnchors`) — a line the permission table refuses to
            // those actors and that the permit partition would set aside.
            //
            // **And where this burst IS that splice and nothing else, it says
            // so** (P3b Task 3, handoff ruling 3). See
            // `_pendingIsTheAnchorSpliceAlone` for why the discriminator is a
            // value comparison and why every way it can be wrong leaves the
            // burst unlabelled rather than calling the writer's words
            // housekeeping. The label is provenance: `PermitPartition
            // .writtenOp` decodes a KIND and nothing else, so it reaches no
            // permission table in either direction.
            let isTheAnchorSpliceAlone =
                hadPending && _pendingIsTheAnchorSpliceAlone == changes
            // A step-2 line (#162): the paragraphs its order takes out of the
            // log's, each with the change the writer saw last, and the ids it
            // gives text for the first time.
            let opId = ULID.generate()
            let order = emitSequence ? sequence : nil
            var carried = Document.lineChanges(
                changes, leavingOut: order ?? sequence, taken: orderTakenIn, aliases: aliases,
                screen: paragraphs, logged: { self.loggedText(of: $0) })
            // A return is written beside its words, and only for a paragraph
            // this line's order holds: a mark on one that left again would
            // outrank the removal written in the same line. A marked paragraph
            // whose words the buffer no longer holds (an earlier burst spent an
            // equal entry: returned during its append with the words it had
            // carried) brings its standing words itself, since a `restored`
            // mark alone brings nothing back into play.
            let standing = Set(order ?? sequence)
            let carriedIds = Set(carried.map(\.paragraphId))
            for id in returnMarks.keys.sorted() where standing.contains(id) && !carriedIds.contains(id) {
                if let words = paragraphs[id] {
                    carried.append(.init(paragraphId: id, prior: wordsLastSeen(of: id), next: words))
                }
            }
            let restored = carried.map(\.paragraphId).filter {
                returnMarks[$0] != nil && standing.contains($0)
            }
            let op = Op(
                opId: opId,
                docId: docId, at: Date(),
                device: Document.authorEmissionDevice(loadedAs: device),
                session: session,
                kind: .typingBurst,
                changes: carried,
                sequence: order,
                provenance: isTheAnchorSpliceAlone
                    ? Op.Provenance(synthesisSource: .anchorSplice)
                    : nil
            )
            // Once for the line, not once for each paragraph it brings back
            // (#177 U6): beside a join or split since the last load it is
            // worked out over the whole page.
            let homes = liveHomes
            let line = Document.recordedLine(
                op,
                removed: removals(
                    leavingOut: order ?? sequence, changes: carried, opId: opId, joins: joinMarks,
                    guesses: guessMarks.removed),
                created: mints(in: carried),
                restored: restored, splits: splitMarks, guessed: guessMarks.guessed, arrangedFrom: arrangedFrom,
                homes: homes, lastOrder: { self.logForReverts().lastOrder(holding: $0, homes: homes) })
            try await opStore.append(line)
            if let landed = burstAppendDidLandForTesting {
                burstAppendDidLandForTesting = nil
                try await landed()
            }
            appendToMirror(line)
            // Spent, whichever way it was answered: the buffer this recording
            // described has just gone out.
            _pendingIsTheAnchorSpliceAlone = nil
            // Clear the ordering signal ONLY after the append succeeded — a
            // throw above leaves `_orderingDirty` set so the close()-path
            // durable re-flush still carries it (spec §4.2 / T7) — and ONLY
            // if no ordering change happened during the append: a paragraph
            // split or deleted meanwhile is not in the `sequence` just
            // written, and clearing the flags would leave it out of every
            // later one until the next ordering change (H1).
            let orderingSettled = _orderingGeneration == orderingGenerationEmitted
            if emitSequence && orderingSettled {
                _orderingDirty = false
                _orderingChangedSinceLoad = false
            }
            // The clear is a no-op on the buffer for the ordering-only arm
            // (already empty) but also resets the durable `seq` + removes the
            // on-disk pending file, so the freshly-emitted order isn't left
            // behind as a phantom `{sequence, changes: []}` recovery candidate.
            //
            // **Unless the file is not this Document's to spend** (P3a Task 8,
            // C1). This Document's EMISSION is deliberately not permit-guarded
            // — refusing a keystroke silently is P3c's membrane's job and not
            // this seam's — but the removal is a different act on a different
            // object: the op above carries the writer's NEW words into the op
            // log, while the file holds a crashed session's that this device
            // declined to read. Deleting them here would undo the load's
            // promise one keystroke later, and the load has already told the
            // writer they are safe. So the buffer is forgotten and the file is
            // left: the same `forgetEmitted`, minus the unlink.
            //
            // Compare-and-clear (#146): `close()` reaches this after the
            // burst's append, across the close's own real suspensions (the
            // append itself never yields), and a same-path Document reopened
            // meanwhile may have written its own file there. A live Document's file is
            // its own last write, so the compare removes it as before.
            //
            // Relative to the snapshot (H1): the buffer forgets an entry only
            // while it still equals what this op carried, and the file is
            // removed only when nothing is left to recover from it — an entry
            // or an ordering change made during the append keeps both, and the
            // autosave that change scheduled rewrites the file from them.
            pending.forgetReturned(returnMarks)
            pending.forgetJoins(joinMarks)
            pending.forgetSplits(splitMarks)
            pending.forgetGuesses(guessMarks)
            restoredByThisLine = restored
            let settled = pending.forgetEmitted(
                changes, orderingSettled: orderingSettled)
            // A merge's adoption owed since a key landed in its burst: now,
            // with nothing unwritten and no suspension since the forget.
            if ownLineMayAlias(carried) { _adoptionOwed = true }
            if settled && _adoptionOwed { adoptTheLogIfSettled() }
            let mayWriteFile = mayWriteThePendingFile
            if mayWriteFile && settled {
                try await pending.removeFileIfUnchanged()
            } else if mayWriteFile {
                // **And a file left behind is re-stamped now** (#152 I1). An
                // autosave that ran during the append stamped the PRE-burst
                // basis (the mirror learns of this op only above), so the file
                // it wrote claims to predate a burst its newer text actually
                // follows. A crash before the next autosave would then load it
                // as stale: the paragraphs this burst touched are skipped and
                // a new one recovers with no sequence. Re-persisting the
                // forgotten-down buffer with the current order and basis makes
                // the file say what it is.
                pending.setSequence(self.sequence, stampedFrom: pendingStamp)
                do {
                    try await pending.flushToDisk()
                } catch {
                    documentLog.error(
                        "pending mirror re-stamp after a burst failed for doc \(self.docId, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
            // Inline tasks are derived from paragraph text — any pending
            // typing change may have added/removed/toggled a `- [ ]` line, and
            // a deleted paragraph can carry inline tasks too. Invalidate
            // unconditionally on burst; the cache rebuilds lazily on the next
            // `tasks(filter:)` read.
            invalidateTasksCache()
        } else {
            // Nothing to write: any mark left names a paragraph that left the
            // page again, so it has nothing to bring back and is spent.
            pending.forgetReturned(returnMarks)
        }

        // Seal what this burst just wrote (signed op log P1, spec §4.3's
        // third trigger — a burst IS "typing followed by idle"). One
        // signature over the whole run since the last seal, so the tail
        // this device wrote is not merely chained (tamper-EVIDENT) but
        // signed. Best-effort by construction: `sealChain` answers false
        // rather than throwing on a device with no key and on a file with
        // nothing new, and a genuine failure is LOGGED and dropped —
        // sealing is maintenance, and it must never cost the writer the
        // burst that has already landed. Enclave signing is ~4.5 ms once
        // per burst, which is the accepted price — and it stays ONE
        // signature because `sealChain` decides from its own
        // `linesSinceSeal` counters (the whole-branch review's I1). A
        // burst wrote into the writer's file, so the writer's file is what
        // is read, verified and signed; the assistant's and the
        // translator's are not opened at all.
        //
        // Asked even when there was nothing to emit: any line written since
        // the last seal by another verb (an accept, which is no longer
        // re-emitted; a note or its status) is sealed at this pause all the
        // same. With no line unsealed it asks the counters and stops.
        do {
            _ = try await opStore.sealChain(docId: docId)
        } catch {
            documentLog.error(
                "burst seal failed for \(self.docId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }

        // A paragraph back on the page gets its to-dos back (fix round 1,
        // I4): synchronous, through the task door, no annotation needed.
        if !restoredByThisLine.isEmpty { reopenTasksOwedToReturns() }

        // Annotation maintenance — two separate gates:
        //
        // 1. Cache invalidation on `hadPending`: any paragraph text
        //    change means staleness may have flipped on existing
        //    annotations whose priorText snapshot no longer matches
        //    paragraphs[pid]. Refresh the cache so isStale recomputes.
        //
        // 2. Sweep on `_pendingSweep`: only run the orphan archive pass
        //    when this Document instance observed a paragraph being
        //    removed since the last sweep, and only against that exact
        //    removed set. This avoids transient-Document close (via MCP's
        //    `withAnnotationDocument` for `list_annotations`) from running
        //    sweep against a sequence reconstructed from disk that's
        //    missing in-memory paragraph ids the live editor has minted
        //    but not yet bursted — which falsely archived every
        //    paragraph-anchored annotation in the process.
        if _hasAnyAnnotationOps {
            if hadPending {
                invalidateAnnotationsCache()
            }
            // Before the sweep: a paragraph back on the page gets its notes
            // back; one that left again since is the sweep's.
            if !restoredByThisLine.isEmpty {
                await reopenNotesOwedToReturns()
            }
            if let reason = _pendingSweep {
                if let gone = pendingSweepLessWhatStands(reason) {
                    await sweepOrphanedAnnotations(reason: gone)
                }
                _pendingSweep = nil
            }
        }

        // RULING-32 — the batched summary, at the writing pause. This IS the
        // burst boundary: the writer has stopped, so a quiet line costs them
        // nothing, where the same line during the burst would interrupt
        // typing. It is deliberately a report and not a prompt (the ruling
        // chose the batched option over tell-at-the-time), and it counts every
        // sweep since the last report rather than the last sweep alone —
        // deleting four paragraphs in one burst is one sentence, not four.
        if _sweptSinceLastReport > 0 {
            let n = _sweptSinceLastReport
            _sweptSinceLastReport = 0
            notifyWriter(
                "While you edited: \(n) \(n == 1 ? "note" : "notes") archived.")
        }
    }

    /// **Single-flight** (F7 second fix round, I-A). `isClosed` only flips at
    /// the END of the close, after a dozen suspensions, so two closers arriving
    /// together — a remote rename's adoption and `EditorHost`'s reload, or
    /// `appWillTerminate` racing `onDisappear` — both used to pass the guard and
    /// run the whole close twice: the pending burst appended twice, the chain
    /// sealed twice, the tail rotated twice. The first caller starts the close;
    /// every later caller awaits that same close and returns when it is done.
    ///
    /// **The first caller runs the close inline**, as it always has, rather
    /// than in a `Task` of its own: callers rely on its synchronous prefix
    /// running before they next suspend, and a close deferred behind whatever
    /// the main actor had queued broke a statement pane's scope change
    /// (`StatementEditorMountTests.test_changingScopeFlushesTheOutgoingStatement`).
    ///
    /// **`rotatingSegments: false` is the quit close** (D3, #152 Q4): it seals
    /// the chain but does not rotate the tail into a segment. Rotation is an
    /// unbounded synchronous file coordination that `QuitCoordinator`'s bound
    /// cannot pre-empt, and the project-open sweep rotates every oversized
    /// tail anyway, so skipping it at quit loses nothing. Every other close —
    /// a piece switch, a project close — rotates as before. A caller that
    /// joins a close already running gets that close, flag and all.
    public func close(rotatingSegments: Bool = true) async {
        await close(rotatingSegments: { rotatingSegments })
    }

    /// **As `close(rotatingSegments:)`, but the close asks whether to rotate
    /// when it gets there**, after every suspension before the seal: a close
    /// that ⌘Q overtakes passes `{ !isQuitting() }` and rotates nothing
    /// (final review M1, as `DocumentStore.close(rotatingSegments:)` does
    /// for a project's pieces, #167 T6).
    public func close(rotatingSegments: @escaping @MainActor () -> Bool) async {
        guard !isClosed else { return }
        if closeWaiters != nil {
            await withCheckedContinuation { closeWaiters?.append($0) }
            return
        }
        closeWaiters = []
        await performClose(rotatingSegments: rotatingSegments)
        let waiting = closeWaiters ?? []
        closeWaiters = nil
        for waiter in waiting { waiter.resume() }
    }

    /// Non-nil while a close is running: the callers waiting for it. See
    /// `close()`.
    @ObservationIgnored private var closeWaiters: [CheckedContinuation<Void, Never>]?

    /// How many times the body of a close has run. Test-observable: a single-
    /// flight close runs it once however many callers arrive.
    @ObservationIgnored internal private(set) var closeBodyRuns = 0

    /// Test seam: awaited at the top of the close body, so a test can hold a
    /// close open across a real suspension while a second caller arrives. Nil
    /// in production.
    @ObservationIgnored internal var closeBodyWillRun: (@MainActor () async -> Void)?

    /// Test seam: awaited at the top of `handleExternalLogChange`, past its
    /// writability guard, so a test can land a keystroke inside a re-read the
    /// way one lands during its real suspensions. Nil in production.
    @ObservationIgnored internal var externalLogChangeWillBegin: (@MainActor () async -> Void)?

    /// Test seam: awaited in `handleExternalLogChange` as its off-main
    /// derive (`deriveForMerge`) returns, so a test can write a line of this
    /// Mac's (an accept) inside that suspension (#170 N2). Nil in production.
    @ObservationIgnored internal var mergeDeriveDidReturnForTesting: (@MainActor () async -> Void)?

    /// Test seam: awaited in `handleExternalLogChange` as its load
    /// (`loadDiagnosed`) returns, before it compares what it read with the
    /// mirror, so a test can write a line of this Mac's that the read did not
    /// see (#170 N2). Nil in production.
    @ObservationIgnored internal var mergeLoadDidReturnForTesting: (@MainActor () async -> Void)?

    /// How many `handleExternalLogChange` calls are past their guards. A burst
    /// and a second merge wait for none (`awaitNoMergeInFlight`), so nothing
    /// writes an order from before the merge while it is suspended (Task 1d).
    /// A count, not a flag: a waiter that gives up (below) lets merges overlap.
    @ObservationIgnored internal private(set) var mergesInFlight = 0

    /// The callers waiting for the merges in flight, each answered `true`
    /// when they finish or `false` when its bound passes.
    @ObservationIgnored private var mergeWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    /// **No wait is unbounded** (Task 1d fix round, I3). A merge's load can
    /// sit in a registry resolve that does not return; before Task 1d nothing
    /// waited for it, so the burst timer, ⌘S, a check, a rewind and a close
    /// must not now wait for ever. Past this bound the caller goes on: a burst
    /// still carries an order only where the writer changed one.
    internal static let mergeWaitBound: Duration = .seconds(5)

    /// Test seam: a shorter bound for this Document, so a test can press over
    /// a merge that outlasts the wait without waiting for it (`.zero`: every
    /// wait gives up at once). Nil in production.
    @ObservationIgnored internal var mergeWaitBoundForTesting: Duration?

    /// Whether anybody waits for a merge now, for a test that must know a wait
    /// has begun.
    internal var isWaitingOnAMerge: Bool { !mergeWaiters.isEmpty }

    /// Returns once no merge is in flight, or once `mergeWaitBound` has passed.
    internal func awaitNoMergeInFlight() async {
        let deadline = ContinuousClock.now.advanced(by: mergeWaitBoundForTesting ?? Self.mergeWaitBound)
        while mergesInFlight > 0 {
            let id = UUID()
            let finished = await withCheckedContinuation {
                (waiter: CheckedContinuation<Bool, Never>) in
                mergeWaiters[id] = waiter
                Task { @MainActor in
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    self.mergeWaiters.removeValue(forKey: id)?.resume(returning: false)
                }
            }
            if !finished {
                documentLog.error(
                    "a merge of \(self.docId, privacy: .public) has not finished within the bound; going on without it")
                return
            }
        }
    }

    /// **The lines this Document wrote while a merge was in flight** (#170
    /// N2): an accept, a revert, an archive, a note — the verbs that wait for
    /// a merge only when there is typing to save. The merge read the log
    /// before them and derives off the main actor; it folds them back in
    /// rather than assign a mirror without them (and never reads one as a
    /// line that departed). Kept from the first merge's begin to the last's
    /// end.
    @ObservationIgnored internal private(set) var writtenDuringMerge: [Op] = []

    internal func beginMerge() {
        if mergesInFlight == 0 { writtenDuringMerge = [] }
        mergesInFlight += 1
    }

    internal func endMerge() {
        mergesInFlight -= 1
        guard mergesInFlight == 0 else { return }
        writtenDuringMerge = []
        let waiting = mergeWaiters
        mergeWaiters = [:]
        for waiter in waiting.values { waiter.resume(returning: true) }
    }

    /// Test seam: awaited after close's seals and before its final drain, so
    /// a test can land a late autosave there. Nil in production.
    @ObservationIgnored internal var closeWillFinishForTesting: (@MainActor () async -> Void)?

    /// Test seam: awaited in `flushBurstNow` after its op is on disk and before
    /// the mirror learns of it, so a test can run an autosave (or a crash's
    /// reload) in the window where `currentFoldBasis` is still the pre-burst op
    /// (#152 I1). Nil in production.
    @ObservationIgnored internal var burstAppendDidLandForTesting: (@MainActor () async throws -> Void)?
    /// One-shot: Remove This One has saved the writer's unsaved typing and
    /// not yet looked at the copy again (a merge landing here is "during
    /// the press").
    @ObservationIgnored internal var removeThisOneDidSaveTypingForTesting: (@MainActor () async throws -> Void)?

    /// Test seam: awaited just before close's chain seal, so a test can hold
    /// one Document at its seal and look at the others (#152 Q5). Nil in
    /// production.
    @ObservationIgnored internal var closeSealWillRunForTesting: (@MainActor () async -> Void)?

    /// How many times a close asked for segment rotation. Test-observable:
    /// the quit close asks none (D3).
    @ObservationIgnored internal private(set) var segmentRotationsForTesting = 0

    /// **⌘Q's first pass** (#152 Q5): this Document's last words reach disk,
    /// the burst into the op log (or, on a failed append, the pending
    /// mirror), and its trailing autosave runs, with no seal.
    /// `DocumentStore.close()` runs this over every open Document before any
    /// of them seals, so a seal held on one piece's coordination never keeps
    /// another's typing in memory only. It is the close's own flush
    /// (`flushBeforeSeal`); the close that follows finds nothing left and
    /// seals. A no-op on a closed, closing or read-only recovery Document: a
    /// close already running is doing this itself.
    ///
    /// A close that arrives while this runs waits for it first, so two
    /// flushes never emit the same burst twice.
    public func flushForQuit() async {
        guard !isClosed, closeWaiters == nil, !isReadOnlyRecovery else { return }
        if let running = quitFlush { await running.value; return }
        let flush = Task { @MainActor in
            await self.quitFlushWillRunForTesting?()
            _ = await self.flushBeforeSeal()
        }
        quitFlush = flush
        await flush.value
        quitFlush = nil
    }

    /// Test seam: awaited at the start of a quit flush, so a test can make
    /// one book's flush slow and watch another's seal. Nil in production.
    @ObservationIgnored internal var quitFlushWillRunForTesting: (@MainActor () async -> Void)?

    /// Non-nil while `flushForQuit` runs; a close awaits it before its own.
    @ObservationIgnored private var quitFlush: Task<Void, Never>?

    /// True while a burst is being written (#167 T5); `emitBurst` and
    /// `flushBurstNow` park in `burstWaiters` until it lands, and the flight
    /// resumes them all as it ends, thrown or not.
    @ObservationIgnored private var burstInFlight = false
    @ObservationIgnored private var burstWaiters: [CheckedContinuation<Void, Never>] = []

    /// Everything a close must have on disk before it seals, in order: the
    /// in-flight undo hop, the detached task-op appends, the burst (once more
    /// if its own append left changes unsettled, H1), and the trailing
    /// autosave with every run already queued. Answers whether the burst
    /// flush succeeded; on a failure the pending buffer has been re-persisted
    /// where this Document may write it. The ONE pre-seal flush:
    /// `flushForQuit` and `performClose` both call it.
    private func flushBeforeSeal() async -> Bool {
        // Let any in-flight ⌘Z undo/redo hop finish on the LIVE (non-husked) doc
        // before husking (whole-branch review, 2026-07-11). An op-log undo runs
        // its mutation in `_lastUndoWorkTask`'s async hop (OpUndoRegistrar); a
        // COMPOUND undo (inline-task archive) restores paragraph text (guarded
        // `applyRestore`/`setFullText`) AND appends a status inverse
        // (`appendTaskOpInternal`) and reopens swept annotations. If close() husked
        // mid-hop, the text side would no-op (isClosed guard) while the op side
        // still appended — a TORN op log on reload. Awaiting the hop first makes
        // the undo apply atomically on a live doc; the isClosed guards on the op
        // funnels (fix 1b) are the belt for any hop that still resumes post-husk.
        // `nil?.value` is a no-op when no undo is pending. Drained AFTER, because
        // the hop's `appendTaskOpInternal` spawns a fresh detached append this
        // must then catch.
        await _lastUndoWorkTask?.value
        // Drain the detached task-op disk appends BEFORE anything else (E1).
        // `appendTaskOpInternal` updates the in-memory mirror synchronously
        // then disk-appends in a fire-and-forget Task; without this drain a
        // prompt quit returns from close() before those appends land and the
        // task op (or its ⌘Z compensating op) is silently lost on relaunch.
        // Drained ahead of flushBurstNow, which only invalidates the tasks
        // cache and so spawns no further task appends.
        await drainTaskAppends()
        // Flush any pending burst so editorial classification survives the
        // close (matches EditorHost's onDocChange behaviour).
        //
        // `close()` runs on app quit AND every FS-surgery path. The burst this
        // flushes is the LAST edits before the close — exactly the ones we most
        // want to survive — so a swallowed `try?` here was a Tier-0
        // silent-manuscript-loss bug (sweep 7). On append failure we must not
        // drop the burst silently.
        //
        // Recovery guarantee: `flushBurstNow` clears the pending buffer ONLY
        // after a successful `opStore.append` — so on an append failure the
        // in-memory `PendingBuffer` is still intact. We durably re-persist it
        // to `.maugham/pending/<docId>.<slug>.pending.jsonl` (`PendingBuffer`
        // owns that path; it is NOT under `.maugham/ops/`, which the mark
        // sweep's `PermitMark.stream` reads and which the pending file has
        // never been in), which the next
        // `Document.load` folds back into a real op via the crash-recovery
        // path. That makes the durable re-persist explicit and local to
        // `close()` rather than leaning on `performAutosave`'s incidental
        // `flushToDisk`. We also record the failure non-silently (os.Logger +
        // a test-observable counter) so the drop leaves a forensic trace.
        var burstFlushSucceeded = true
        do {
            try await flushBurstNow()
            // A keystroke, Return or delete made during that burst's own append
            // is still pending (H1, #152): the close is the last burst there is,
            // so it carries those too. One more is enough to settle what the
            // writer could do in one suspension; anything later stays pending
            // and keeps the file below.
            if !pending.isEmpty() || _orderingChangedSinceLoad {
                try await flushBurstNow()
            }
        } catch {
            burstFlushSucceeded = false
            // Carry the live paragraph order onto the re-persisted pending buffer
            // (mirrors performAutosave) so crash recovery is op-log-domain — the
            // recovered burst restores ordering without the .md (ADR 0019). Stamp
            // the basis so load can distinguish this recovery order from one
            // superseded by peer ops (Issue 2b).
            //
            // **The same exception as everywhere else** (P3a Task 8, C1): a
            // Document that declined to READ this file must not write over it.
            // Here that costs something real — this Document's un-bursted
            // keystrokes stay in memory and go no further — and it is still the
            // right way round: they are words this device may not write into
            // the book at all, while what is already in that file is a crashed
            // session's that a load under a wider permit CAN fold. Between
            // failing to persist words that would be set aside anyway and
            // destroying words that would be applied, the file wins. Logged
            // either way, and the sentence says which happened.
            pending.setSequence(self.sequence, stampedFrom: pendingStamp)
            let rePersisted = mayWriteThePendingFile
            if rePersisted { try? await pending.flushToDisk() }
            closeBurstFlushFailures += 1
            documentLog.error(
                "close() burst flush failed for doc \(self.docId, privacy: .public); \(rePersisted ? "pending buffer re-flushed to disk for crash recovery" : "pending buffer NOT re-flushed: this device may not write this document, and the file holds an earlier session's keystrokes", privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        // Flush any pending autosave so the .md reflects the final state, then
        // wait for every run already queued (a scheduler-fired one has no
        // pending payload left for `flush()` to find): the render and write
        // run off the main actor, and none may be in flight when this husks.
        await autosaveScheduler.flush()
        await drainAutosaveRuns()
        return burstFlushSucceeded
    }

    private func performClose(rotatingSegments: @MainActor () -> Bool) async {
        closeBodyRuns += 1
        await closeBodyWillRun?()
        // Idempotent: a closed doc is already husked and its disk truth written,
        // so a second close (DocumentStore drain + EditorHost belt, or
        // appWillTerminate racing onDisappear) returns immediately rather than
        // re-running the flush machinery over husked state.
        guard !isClosed else { return }
        // A read-only recovery doc closes by husking alone: it has nothing to
        // flush (mutations refused), must not seal (maintenance writes), and
        // must not clear the pending file (it belongs to the REAL open that
        // follows recovery). It also has no autosave scheduler to flush.
        if isReadOnlyRecovery {
            isClosed = true
            huskInMemoryState()
            return
        }
        await quitFlush?.value
        let burstFlushSucceeded = await flushBeforeSeal()

        // Seal-on-close, chain half FIRST (signed op log P1): sign this
        // device's own live tail before the rotation below may turn it into an
        // immutable segment, so a sealed segment ENDS on a seal line and its
        // whole span is verified inside the container. The other order rotates
        // an unsealed span away where nothing can ever sign it. This is
        // load-bearing for ops that arrive OUTSIDE the burst path — an
        // annotation, a task op, a checkpoint breadcrumb — since a burst seals
        // itself. Best-effort for the rotation's own reason.
        await closeSealWillRunForTesting?()
        do {
            _ = try await opStore.sealChain(docId: docId)
        } catch {
            documentLog.error(
                "close() chain seal failed for \(self.docId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        // Rotation (ADR 0016 / growth spec §5.2): this device's own oversized
        // tails become immutable compressed segments. Threshold-gated (usually
        // a no-op) and best-effort — a seal failure must never block close; the
        // next close or project-open maintenance retries. Never mid-typing,
        // never another device's file, never the legacy unsuffixed file
        // (sealTailIfNeeded's scope rules).
        //
        // THIS Document's own actor and no other (P1b, narrowed by the
        // whole-branch review's I3). Rotation DELETES the tail it turns into a
        // segment, and every MCP annotation or task call is a Document loaded
        // as the assistant — so a close that swept all four would delete the
        // file the writer's own open Document is appending to, from a call the
        // writer never made. The other three actors' oversized tails are the
        // project-open sweep's job (`DocumentStore.open`), which runs before
        // any Document exists and therefore races none of them. The rotation
        // carries the key of the actor whose slug names it
        // (`sealTailIfNeeded`'s sidecar rule), so nothing signs for anybody
        // else. AFTER `sealChain` above, for its reason: a segment must end on
        // a seal line.
        // Not at quit (D3): see `close(rotatingSegments:)`.
        if rotatingSegments(), let mine = opStore.identities.identity(forDeviceId: device) {
            segmentRotationsForTesting += 1
            do {
                _ = try await opStore.sealTailIfNeeded(
                    docId: docId,
                    deviceSlug: mine.slug,
                    threshold: Self.segmentSealThresholdForTesting
                        ?? OpLogStore.segmentSealThreshold)
            } catch {
                documentLog.error(
                    "op-log seal failed for \(self.docId, privacy: .public) / \(mine.deviceId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        // Drop the per-keystroke shingle/bigram memo — the doc is going away.
        _shingleSetCache.clear()

        // Husk (mirror of EditorCoordinator.detach()): the disk truth is now
        // durably written (burst flushed, trailing autosave flushed, tail
        // sealed; pending cleared just below), so drop the O(doc) in-memory
        // state. This is the load-bearing memory win — a closed Document's `@State`
        // box can stay retained by a dead SwiftUI scene graph
        // (`StoredLocation<Optional<Document>>` under `GraphHost.sharedGraph`;
        // window close never dismantles it and we can't nil another view's
        // @State), so husking makes that stranded instance weightless. `isClosed`
        // (set FIRST) gates every mutation path so nothing resurrects the husk;
        // `performAutosave` also bails on it, so no stray scheduler tail can
        // write the now-empty `materialize()` over the on-disk manuscript.
        //
        if let closeWillFinish = closeWillFinishForTesting { await closeWillFinish() }
        // Drained once more, for a run a scheduler tail queued during the seal
        // above: no suspension separates the drain's last check from
        // `isClosed`, so nothing is in flight, and nothing queued later passes
        // `performAutosave`'s guard.
        await drainAutosaveRuns()
        isClosed = true

        // Issue 2a: a CLEAN close leaves NO pending file. The burst flush above
        // already persisted every un-bursted change as real ops and cleared the
        // pending buffer; the trailing autosave then re-created a
        // `{sequence, changes: []}` mirror that has ZERO recovery value now — but
        // if left on disk it is a stale ordering assertion that a peer's
        // while-closed delete/reorder (syncing in before the next open) could
        // reawaken. Remove it. On a FAILED burst flush the pending file is the
        // sole recovery source (re-persisted in the catch above) — keep it.
        // P3a Task 8's second clause: a Document that declined to READ its
        // pending file must not delete it either — those are the writer's
        // un-bursted keystrokes, waiting for a load that may fold them.
        // AFTER `isClosed` (#143 Q2): an autosave queued during the seals
        // re-creates the mirror, so only a clear no run can follow removes it:
        // from here on `performAutosave` and `runAutosave` stop at `isClosed`.
        // Compare-and-clear (#146): a same-path Document reopened while this
        // close was in flight may have written its own file; it stays.
        // And only when the buffer is settled (H1): a change no burst carried
        // is in that file and nowhere else, for the next load to fold.
        if burstFlushSucceeded && mayWriteThePendingFile
            && pending.isEmpty() && !_orderingChangedSinceLoad {
            try? await pending.clearIfUnchanged()
        }
        huskInMemoryState()
    }

    /// Drop the O(doc) in-memory state. Called from `close()` once the disk
    /// truth is durably written, and directly by the read-only recovery close
    /// (which has no disk truth to write). Callers set `isClosed` FIRST, so
    /// every mutation path is already gated before the state goes.
    private func huskInMemoryState() {
        paragraphs = [:]
        sequence = []
        displayText = ""
        noteTextChangedOutsideTheDoor()
        refoldMirror([])
        invalidateRestoreStandingMemo()
        _annotationsCache = []
        _annotationsCacheValid = false
        _tasksCache = []
        _tasksCacheValid = false
        // Drop the last-written-bytes snapshot (a full manuscript copy) while
        // honouring EchoState's two-call-site construction contract.
        lastDiskEcho = .afterWrite(bytes: "")
    }

    /// One choke point for "this instance must not mutate": closed (husked,
    /// abandoned) or read-only recovery (spec §4 — nothing derived from a
    /// partial view is ever written). Callers no-op; documentLog records it.
    ///
    /// The closed arm: a late mutation (a still-referenced zombie, an MCP
    /// misuse, a scheduler tail) must no-op rather than operate on husked state
    /// or resurrect it. Data safety is unaffected — the disk truth was written
    /// before husking.
    /// **The floor under the paragraph primitives** (P3c whole-branch fix wave,
    /// re-review item 1): `setParagraph`, `insertParagraph`, `deleteParagraph`
    /// and `reorder` write a typing burst, and nothing but the editor's
    /// membrane stood in front of a burst — so a caller outside the editor
    /// (History's recovered-orphans Append, the inline checkbox's ⌘Z) signed
    /// text every read then set aside. Guarded INSIDE, so a future caller
    /// cannot skip it. The load path emits through none of these (its
    /// bootstrap, pending fold and anchor splice are the author's by tripwire
    /// 38 and go through their own emitters), and the editor's typing is
    /// `setFullText`, which stays unguarded on purpose: a keystroke that beat
    /// a demotion's refresh is kept in History, never dropped.
    ///
    /// Silent here by necessity (these return nothing to say it with), so
    /// every production caller ASKS `mayWriteItsText` first and says the
    /// refusal in its own words; this is what stands behind a caller that
    /// forgets.
    internal func rejectTextWriteIfNotPermitted(_ site: StaticString) -> Bool {
        guard !mayWriteItsText else { return false }
        documentLog.error(
            "\(site, privacy: .public) refused on \(self.docId, privacy: .public): this device may not write this document's text; no-op")
        return true
    }

    internal func rejectMutationIfNotWritable(_ site: StaticString) -> Bool {
        if isClosed {
            documentLog.error(
                "\(site, privacy: .public) called on a closed Document \(self.docId, privacy: .public); no-op (the instance is abandoned by contract)")
            return true
        }
        if isReadOnlyRecovery {
            documentLog.error(
                "\(site, privacy: .public) called on a read-only recovery Document \(self.docId, privacy: .public); no-op (nothing derived from a partial view is written)")
            return true
        }
        return false
    }

    /// The throwing form of `rejectMutationIfNotWritable`, for the mutation
    /// entry points that return a VALUE and so have no honest no-op to return
    /// (`addAnnotation` owes its caller an id, `restoreToOp` a result). Same
    /// choke point, same log line — a refusal here is loud rather than a
    /// fabricated success.
    internal func requireWritable(_ site: StaticString) throws {
        if rejectMutationIfNotWritable(site) {
            throw DocumentNotWritableError(site: "\(site)")
        }
    }

    /// The NARROWER arm of the choke point: refuse a read-only recovery view's
    /// write while leaving a CLOSED doc's behaviour byte-for-byte as it was.
    ///
    /// Used only where a closed-doc append is pinned by the behavioural
    /// register — claim **M5-AN-048**, which characterises five annotation
    /// mutators (craft-note creation, archive, reject, withdraw, edit) as
    /// appending to a husked doc. Its filing is `NO_RULING_REACHES`, so that is
    /// a characterised inconsistency rather than protected behaviour: widening
    /// these to the full guard would *improve* it to 7-of-7, but it would also
    /// re-decide a register claim, which belongs in its own change with the
    /// claim and its filing moving alongside. The recovery rung needs only the
    /// recovery arm, so that is all it takes.
    ///
    /// When M5-AN-048 is closed, the sites taking this arm collapse back onto
    /// `rejectMutationIfNotWritable` / `requireWritable` and this pair goes.
    /// They are enumerated in ONE place — `ReadOnlyRecoveryTests`'
    /// `narrowGuardAllowlist`, which is also what permits them: the census
    /// treats this arm as a guard only for a name on that list, so a new
    /// writer reaching for it is an offender. Count that array, not this
    /// comment, which said "four" over three sites.
    internal func rejectMutationIfReadOnlyRecovery(_ site: StaticString) -> Bool {
        guard isReadOnlyRecovery else { return false }
        documentLog.error(
            "\(site, privacy: .public) called on a read-only recovery Document \(self.docId, privacy: .public); no-op (nothing derived from a partial view is written)")
        return true
    }

    /// Throwing form of `rejectMutationIfReadOnlyRecovery`, for the
    /// value-returning entry points. Same M5-AN-048 scoping.
    internal func requireNotReadOnlyRecovery(_ site: StaticString) throws {
        if rejectMutationIfReadOnlyRecovery(site) {
            throw DocumentNotWritableError(site: "\(site)")
        }
    }
}

/// **`Document.rendersToDisk`'s off-main twin** (typing loop plan 1's
/// whole-branch fix wave). The autosave's write runs on a global queue; this
/// is what it asks, under the lock, immediately before the bytes go down, so
/// `stopRendering()` is exact: once `revoke()` returns, no write at the old
/// path is in progress or still to come. Revoking waits for the lock, so it
/// waits out at most the one atomic write holding it. `@unchecked Sendable`:
/// `granted` is only touched under `lock`.
final class RenderPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var granted = true

    /// Withdraw the permit for good, waiting out a write in progress.
    func revoke() {
        lock.lock()
        granted = false
        lock.unlock()
    }

    /// Runs `write` under the lock if the permit still stands; false if it
    /// was revoked (and `write` did not run). Synchronous: the lock is never
    /// held across a suspension.
    func writeIfGranted(_ write: () throws -> Void) rethrows -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard granted else { return false }
        try write()
        return true
    }
}
