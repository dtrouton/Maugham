import Foundation
import AppKit
import MaughamCore

/// **A figure refused at its own door** (report plan 6a Task 6): this Mac may
/// not change this table's or image's content — an author of another piece, a
/// reviewer, the assistant or the translator. Thrown BEFORE anything is
/// written: no op, no state change, no ⌘Z registered. `what` is the refusal
/// noun the read side uses for the same line (`RefusedWhat.figure`), so the
/// door and the partition name one thing.
public struct FigureEditRefused: LocalizedError, Equatable {
    public let what: RefusedWhat
    /// The refusing verb, as its guard spells it.
    public let site: String

    public init(site: String, what: RefusedWhat = .figure) {
        self.site = site
        self.what = what
    }

    public var errorDescription: String? {
        "this Mac may not change this figure, so the table was left as it was"
    }
}

/// **A figure parked in Research refuses every edit** (ruling P-5, report
/// plan 6b Task 7): its content lives in the Research working copy until it
/// is brought back, and its stream folds nothing meanwhile. Thrown before
/// anything is written.
public struct FigureParkedRefused: LocalizedError, Equatable {
    /// The refusing verb, as its guard spells it.
    public let site: String
    public let kind: FigureKind?

    public var errorDescription: String? { Self.notice(for: kind) }

    /// What the writer is told: "This table is in Research." (a picture's
    /// own word for a picture).
    static func notice(for kind: FigureKind?) -> String {
        kind == .image ? "This picture is in Research." : "This table is in Research."
    }
}

/// **A return from Research that stopped part way** (report plan 6b Task 8):
/// the resume and `applied` of `of` changes landed, then an append failed. The
/// figure was parked again (`parkedAgain`), so *Use in document* on the same
/// copy brings back what is left.
public struct FigureBringBackIncomplete: LocalizedError, Equatable {
    public let applied: Int
    public let of: Int
    public let parkedAgain: Bool

    public var errorDescription: String? {
        parkedAgain
            ? "Only part of the figure came back (\(applied) of \(of) changes), so it was put back in Research. Try Use in Document again."
            : "Only part of the figure came back (\(applied) of \(of) changes), and it could not be put back in Research."
    }
}

/// **A sort another figure's range would change** (report plan 7c, the
/// ruling on review C1): `figureName` adds up a range of the rows a sort
/// would reorder, and a sort rewrites no other figure's formulas, so it is
/// refused before anything is written. The host says `sentence` as a notice.
public struct FigureSortRefused: LocalizedError, Equatable {
    public let figureName: String
    public var sentence: String {
        "Couldn't sort the table — “\(figureName)” reads a range of its rows, and sorting would change which rows that range covers."
    }
    public var errorDescription: String? { sentence }
}

/// **An edit that names something the figure does not have** — a row or
/// column that is not live, a table edit on an image. Nothing is written.
public struct FigureEditInvalid: LocalizedError, Equatable {
    public let reason: String
    public var errorDescription: String? { reason }
}

/// **What a checkpoint restore did to one figure** (report plan 6c Task 2,
/// ruling Q-1) — `FigureDocument.restoreToCheckpoint`'s answer, which the
/// restore names to the writer.
public enum FigureRestoreOutcome: Equatable, Sendable {
    /// `opCount` ops were appended and the figure stands as it did then.
    case restored(opCount: Int)
    /// The figure already stood as it did then: nothing was appended.
    case unchanged
    /// The figure is parked in Research: nothing was appended ("in Research —
    /// bring it back first").
    case skippedParked
    /// The figure went to Research, or came back, since the checkpoint
    /// (controller ruling, final review I5): nothing was appended. Winding it
    /// back across a park would quietly revert what came back from Research.
    case skippedWentToResearch
    /// The checkpoint's picture (`hash`) is no longer on disk: the rest was
    /// restored (`opCount` ops), the picture left as it is.
    case skippedPicture(hash: String, opCount: Int)
    /// The restore stopped after `opCount` of its ops landed (`why`). What
    /// landed stays; restoring again is safe and does only what is left.
    case partlyRestored(opCount: Int, why: Stop)

    /// Why a restore stopped part way.
    public enum Stop: Equatable, Sendable {
        /// Another device's lines were read into the figure meanwhile: the
        /// rest was worked out against what it was before, so it stopped.
        case changedElsewhere
        /// An op could not be written to the figure's history (the error's
        /// description).
        case notRecorded(String)
    }
}

/// **One grid visit, as one undoable step** (report plan 7d Task 5): the
/// ops the grid wrote between `beginVisit` and `endVisit` — through verbs
/// handed the visit's undo manager, and that manager's own undos and redos —
/// in order, with the compensation that takes them all back (`undo`, last op
/// first) and the one that puts them back with the same ids (`redo`).
struct FigureVisit: Equatable {
    let ops: [FigureReturnDiff.Change]
    /// Each of `ops`' op id, where the visit recorded it: what a row or
    /// column delete's undo asks the merged stream (`sliceAtDelete`, D7).
    let opIds: [String?]
    let undo: [FigureReturnDiff.Change]
    let redo: [FigureReturnDiff.Change]

    /// What the writer is told when a visit cannot be taken back as one step.
    static let noUndoSentence = "Couldn't undo the table's changes as one step — one of them can't be undone."
    /// What the writer is told when something the visit touched has changed
    /// since — neutral: it may be this Mac's own figure window (final review I4).
    static func changedSentence(redo: Bool) -> String {
        "Couldn't \(redo ? "redo" : "undo") the table edit — it has changed since."
    }

    /// False when one of `ops` has no inverse: a visit is taken back whole or
    /// not at all (`FigureInverse.compensating`), and `reason` says so.
    var isUndoable: Bool { !undo.isEmpty }
    var reason: String? { isUndoable ? nil : Self.noUndoSentence }

    /// A suggestion accepted in the visit carries its note's id
    /// (`Change.sourceAnnotationId`), and so do its inverses: the visit's undo
    /// reopens the note as it puts the cell back, and its redo accepts again.
    init(ops: [FigureReturnDiff.Change], opIds: [String?] = []) {
        let undo = FigureInverse.compensating(ops)
        self.ops = ops
        self.opIds = opIds
        self.undo = undo
        self.redo = FigureInverse.compensating(undo)
    }
}

/// **The content hashes of the pictures one restore read** (final review
/// M6): a whole-project restore asks for each image figure's picture by
/// hash, and `figures/` is hashed once for all of them, not per figure. A
/// file is known by its path, size and modification date, so one the
/// restore wrote over meanwhile is hashed again.
@MainActor
final class FigurePictureHashes {
    private var known: [String: (stamp: String, hash: String?)] = [:]

    nonisolated init() {}

    /// The first of `candidates` whose bytes hash to `hash`, hashing off the
    /// main actor only the files not already known.
    func first(in candidates: [URL], matching hash: String) async -> URL? {
        var unknown: [(url: URL, stamp: String)] = []
        for url in candidates {
            let stamp = Self.stamp(of: url)
            if let seen = known[url.path], seen.stamp == stamp {
                if seen.hash == hash { return url }
            } else {
                unknown.append((url, stamp))
            }
        }
        let hashed = await Task.detached {
            unknown.map { ($0.url, $0.stamp, try? FigureImageResolver.contentHash(of: $0.url)) }
        }.value
        for (url, stamp, each) in hashed { known[url.path] = (stamp, each) }
        hashCount += hashed.count
        return hashed.first { $0.2 == hash }?.0
    }

    /// How many times this has hashed a file (test seam).
    private(set) var hashCount = 0

    private static func stamp(of url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "\(values?.fileSize ?? -1)|\(values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)"
    }
}

/// **The open figure on the Mac** (report plan 6a, ruling D-d): a table's or
/// an image's own op-logged document, a sibling of `Document` and never one.
///
/// - **The stream is the truth** for content and lifecycle (ruling D-e);
///   `state` is `FigureDeriver`'s fold of it. Name, kind, piece and path are
///   the manifest registry's (`FigureRecord`).
/// - **The load emits nothing** — no bootstrap, no recovery fold, no anchors.
///   A figure is born from an explicit `figureCreate` (`ProjectStore.createFigure`),
///   so `Permit.isALoadEmission` is false for every figure kind and there is
///   nothing here for `authorEmissionDevice` to redirect.
/// - **Every mutator asks the FIGURE's posture** (`Posture.Verb.editFigure`,
///   the class carrying the manifest's `FigureRecord.piece`) behind its
///   `requireWritable("…")` guard — the window's door where a window holds
///   the figure, so the piece's yields and *Edit Anyway* apply (R-6a-8);
///   never a piece's posture, which would answer for a figure of the whole
///   book too. In a piece nobody has claimed the figure's own class follows
///   the piece's text exactly, Option A and the starter's yield included
///   (Denver's ruling R-D4, `Permit.startersPiece(of:)`). A refusal
///   throws `FigureEditRefused` before anything is written.
/// - **Undo appends a compensating op** (ADR 0023) built by
///   `FigureInverse.inverse`, registered through `OpUndoRegistrar` with this
///   document as the target (`registerFigureUndo`). A row or column delete
///   records what it took (`FigureState.removedSlice`, ruling P-2), so its
///   undo revives it in its own slot with its cells, pins and width; an
///   undone insert redoes as a revive (`reviveRow`/`reviveColumn`, ruling
///   P-1). Every undo and redo is drift-guarded: when another
///   device has since changed what the op wrote, it declines out loud rather
///   than clobber (`InlineToggleUndo`'s rule).
@MainActor
@Observable
public final class FigureDocument {

    public let figureId: String
    public let projectURL: URL
    public let actor: DeviceActor
    public let session: String

    /// The figure as its stream says it is.
    public private(set) var state: FigureState

    /// What the load's files were made of (verified, held, set aside).
    public private(set) var provenance: OpLogProvenance?

    /// Closed: abandoned by contract; every mutator refuses.
    public private(set) var isClosed = false

    /// **The figure's open notes on live cells, as this host shows them**
    /// (report plan 9c-2): observed, so an open grid sees a note arrive or
    /// be answered with no change to `state`. Rebuilt once per change that
    /// can move it — a note's line, a reload, a structure edit that moves
    /// the cells a note sits on (`openCellNotesMayHaveMoved`) — never per
    /// draw or per selection (`annotations()` re-derives every call).
    public private(set) var openCellNotes: FigureCellNotes = .none

    /// The last rebuild saw an open cell-anchored note, live or orphaned: a
    /// structure edit can move (or revive) its cell only then.
    @ObservationIgnored private var hasOpenAnchoredNotes = false
    /// A run of ops (a sort, a batch, a ⌘Z's compensation, a restore, a
    /// return) holds the rebuild until its last op (`holdOpenCellNotes`).
    @ObservationIgnored private var openCellNotesHeld = 0
    @ObservationIgnored private var openCellNotesOwed = false
    /// Test seam: how many times `openCellNotes` was rebuilt.
    @ObservationIgnored private(set) var openCellNotesRebuildCount = 0

    /// Whose amendment to a note stands (`Document.judgedAmendments`, the
    /// load's): what `annotations()` judges the stream's notes by.
    @ObservationIgnored private(set) var annotationAmendments: AnnotationAmendments = .honourEverything

    /// The device string this document's own ops are signed under — the
    /// loading actor's key, from the same `LocalIdentities` the store chains
    /// with (`Document.loadIdentities`).
    let device: String
    let opStore: OpLogStore
    /// Every op this document has read or written, in fold order — what
    /// `state` is re-derived from when an append fails.
    @ObservationIgnored private(set) var _ops: [Op]

    /// **Each device's own stream in append order**, by op id
    /// (`OpLogStore.loadDiagnosedStreams`), this host's commits added as they
    /// are made: what a park records it had read (`parkedFrontier`: each
    /// stream's last op), and what a return reads that against.
    @ObservationIgnored private(set) var streams: [String: [String]]

    /// The newest op id this host has folded: every op it mints sorts after
    /// it (`commit`), so a local edit never sorts before one already here.
    @ObservationIgnored private var newestOpId: String?

    /// The window's posture door, where a window holds this figure (ruling
    /// R-6a-8): the figure's piece owner and starter yields and *Edit Anyway*
    /// come from it. Nil for a figure no window holds, which asks Core's
    /// `PostureDoor` directly (`RulingPerformer`'s windowless precedent).
    @ObservationIgnored public weak var documentStore: DocumentStore?

    /// Test seam: the async hop of the last undo/redo (`Document`'s mirror).
    @ObservationIgnored internal var _lastUndoWorkTask: Task<Void, Never>?

    /// **This host's own ops no read has shown it yet** — committed (or
    /// committing) here, by op id. A reload whose read began before one of
    /// them reached the stream would otherwise drop it from `state` until
    /// the echo's reload ~300 ms later, and the next edit's `prior` and a
    /// ⌘Z's drift guard would read the regressed table (final review I-5).
    /// `reload` carries every one its read lacks; one is forgotten once a
    /// read has SEEN it in the stream — applied, held or refused — or when
    /// its append fails (residual N-1).
    @ObservationIgnored private var unconfirmedLocalOpIds: Set<String> = []

    /// **The unconfirmed ops whose append has returned** — each is in the
    /// stream, so any read that BEGINS after it is added has seen it, whatever
    /// that read made of it. A read that held or refused one does not list it
    /// among its applied ops, so "the read contains it" alone would carry it
    /// over the derivation until close (final re-review N-1).
    @ObservationIgnored private var appendedLocalOpIds: Set<String> = []

    /// Bumped by every `reload`: a read that a later reload overtook does not
    /// land over the later one's answer.
    @ObservationIgnored private(set) var reloadGeneration = 0

    /// Test seam: runs in `reload` after the read and before it lands — where
    /// a local commit racing the read is put. Nil in production.
    static var afterReloadReadForTesting: (@MainActor (FigureDocument) async -> Void)?

    /// Test seam: the amendment table every read judges notes by, in place
    /// of the registry's (a reopen the fold does not honour, without a
    /// reviewer's whole registry). Nil in production.
    static var amendmentsForTesting: AnnotationAmendments?

    /// Test seam: thrown from just before `commit`'s append, to prove what a
    /// failed append leaves behind. Nil in production.
    static var beforeCommitAppendForTesting: ((Op) throws -> Void)?

    /// Where `setImage` keeps the pictures its ⌘Z and redo put back — the
    /// one replaced and the one that replaced it, by content hash — for this
    /// open document only: a temporary folder, never `.maugham/` (nothing
    /// syncs it), removed at `close()`.
    @ObservationIgnored private(set) var imageUndoFolder: URL?

    /// This figure's checkpoint restore (`restoreToCheckpoint`), which holds
    /// the last restore's notes.
    @ObservationIgnored private lazy var checkpointRestore = FigureCheckpointRestore(host: self)

    /// The open grid visit's ops, in order (`beginVisit`); nil between visits.
    @ObservationIgnored private var visitRecord: [FigureReturnDiff.Change]?
    /// `visitRecord`'s op ids, one per entry.
    @ObservationIgnored private var visitOpIds: [String?] = []
    /// **What a visit's undo put back for each delete it revived**, by the
    /// delete's op id (D7): its redo deletes again only over exactly this.
    @ObservationIgnored private var visitPutBack: [String: FigureRemovedSlice] = [:]
    /// **The delete a visit's redo last wrote**, by the visit's original
    /// delete op id: the next undo reads the merged stream at it (D7).
    /// Both maps are tiny and are forgotten at `close`.
    @ObservationIgnored private var visitLatestDelete: [String: String] = [:]
    /// The undo manager whose writes the open visit records (the grid's own).
    @ObservationIgnored private weak var visitManager: UndoManager?

    private init(
        figureId: String, projectURL: URL, actor: DeviceActor, session: String,
        opStore: OpLogStore, ops: [Op], streams: [String: [String]], provenance: OpLogProvenance?
    ) {
        self.figureId = figureId
        self.projectURL = projectURL
        self.actor = actor
        self.session = session
        self.opStore = opStore
        self.device = Document.loadIdentities[actor].deviceId
        self._ops = ops
        self.streams = streams
        self.newestOpId = ops.map(\.opId).max()
        self.provenance = provenance
        self.state = Self.derive(ops)
    }

    // MARK: - Load

    /// **The one door a figure opens through.** It keeps `Document.load`'s
    /// read guarantees and none of its writes:
    /// - an ops directory that exists but cannot be listed throws (RULING-54);
    /// - the history is read by `OpLogStore.loadDiagnosed` — trust, the permit
    ///   partition (which resolves this stream's class to `.figure` from the
    ///   registry) and the foreign-stream watch — over a store built by
    ///   `Document.makeLoadOpStore`, so the two loaders share one identity;
    /// - undecodable lines are recorded by `IntegrityQuarantine`, best-effort;
    /// - nothing is appended. A figure has no "bootstrap from file" case, and
    ///   `figures/<name>.csv` is never read (tripwire 20).
    ///
    /// `actor`, never a device string (tripwire 38).
    ///
    /// `documentStore` is **required**: a window passes its own store
    /// (`DocumentStore.openFigure` is the door a window opens a figure
    /// through), so the figure asks the window's posture and renders its CSV;
    /// only a caller with no window passes an explicit nil — it asks Core's
    /// door directly, and renders nothing.
    public static func load(
        figureId: String, projectURL: URL, actor: DeviceActor,
        session: String, presenter: NSFilePresenter?,
        documentStore: DocumentStore?
    ) async throws -> FigureDocument {
        let opStore = Document.makeLoadOpStore(projectURL: projectURL, presenter: presenter)
        let (ops, streams, provenance, amendments) = try await readHistory(
            figureId: figureId, projectURL: projectURL, opStore: opStore)
        let doc = FigureDocument(
            figureId: figureId, projectURL: projectURL, actor: actor,
            session: session, opStore: opStore, ops: ops, streams: streams, provenance: provenance)
        doc.annotationAmendments = amendments
        doc.documentStore = documentStore
        doc.rebuildOpenCellNotes()
        return doc
    }

    /// Re-read the stream after another device's lines changed it (the
    /// presenter's figure arm, `DocumentStore.applyPendingFigureChanges`).
    /// The same read as the load; writes nothing.
    ///
    /// **A local op that commits during the read is kept**: the read cannot
    /// contain an op appended after it began, so every op of this host's own
    /// that the read lacks (`unconfirmedLocalOpIds`) is carried after it, in
    /// the order it was committed — what the incremental fold already shows.
    ///
    /// **A local op the read has seen is not carried**, applied or not: one
    /// whose append returned before the read began is in the stream the read
    /// walked, so if the read held or refused it, `state` agrees with that
    /// verdict rather than keeping the op until close (residual N-1).
    ///
    /// **A reload overtaken by a later one waits for it** before returning
    /// (it lands nothing of its own: the later read is newer). So `await
    /// reload()` always means *the state is at least as current as when I
    /// called* — what every caller assumes, `DocumentStore.addFigureAnnotation`
    /// posting its change straight after, a test asserting what it appended.
    /// A read that throws, or a close, releases its waiters — so if the later
    /// read throws, a waiter returns with the state as it was, not newer.
    public func reload() async throws {
        guard !isClosed else { return }
        reloadGeneration += 1
        let generation = reloadGeneration
        defer { reloadSettled(generation) }
        let inTheStreamBeforeTheRead = appendedLocalOpIds
        let (ops, read, provenance, amendments) = try await Self.readHistory(
            figureId: figureId, projectURL: projectURL, opStore: opStore)
        if let hook = Self.afterReloadReadForTesting { await hook(self) }
        guard !isClosed else { return }
        guard generation == reloadGeneration else {
            await reloadLanded(through: reloadGeneration)
            return
        }
        let seen = Set(ops.map(\.opId)).union(inTheStreamBeforeTheRead)
        unconfirmedLocalOpIds.subtract(seen)
        appendedLocalOpIds.subtract(seen)
        let carried = _ops.filter { unconfirmedLocalOpIds.contains($0.opId) }
        _ops = ops + carried
        var streams = read
        for op in carried { streams[op.device, default: []].append(op.opId) }
        self.streams = streams
        newestOpId = max(newestOpId ?? "", ops.map(\.opId).max() ?? "")
        self.provenance = provenance
        annotationAmendments = amendments
        state = Self.derive(_ops)
        rebuildOpenCellNotes()
    }

    /// The newest reload generation that has finished (landed, thrown, or
    /// itself waited out), and the overtaken reloads waiting on a later one.
    @ObservationIgnored private var settledReloadGeneration = 0
    @ObservationIgnored private var reloadWaiters: [(through: Int, resume: CheckedContinuation<Void, Never>)] = []

    /// Returns once reload `generation` (or a later one) has finished, or
    /// the document has closed.
    private func reloadLanded(through generation: Int) async {
        guard !isClosed, settledReloadGeneration < generation else { return }
        await withCheckedContinuation { reloadWaiters.append((generation, $0)) }
    }

    /// Reload `generation` finished: release every waiter it satisfies.
    private func reloadSettled(_ generation: Int) {
        settledReloadGeneration = max(settledReloadGeneration, generation)
        let ready = reloadWaiters.filter { $0.through <= settledReloadGeneration || isClosed }
        reloadWaiters.removeAll { $0.through <= settledReloadGeneration || isClosed }
        for waiter in ready { waiter.resume.resume() }
    }

    /// The read, and the amendment table its notes are judged by — the one
    /// a manuscript load builds (`Document.judgedAmendments`), so a figure's
    /// notes project here as the project walk projects them.
    private static func readHistory(
        figureId: String, projectURL: URL, opStore: OpLogStore
    ) async throws -> ([Op], [String: [String]], OpLogProvenance, AnnotationAmendments) {
        try OpLogStore.verifyOpsDirectoryListable(in: projectURL)
        let permits = AmendmentPermits()
        let loaded = try await opStore.loadDiagnosedStreams(docId: figureId, amendmentPermits: permits)
        if !loaded.diagnostics.skipped.isEmpty {
            // Forensics, never a gate: the figure still opens.
            let stamp = ISO8601DateFormatter.quarantineStamp(from: Date())
            do {
                _ = try IntegrityQuarantine.record(
                    skipped: loaded.diagnostics.skipped,
                    forDocId: figureId, in: projectURL, stamp: stamp)
            } catch {
                documentLog.error(
                    "figure quarantine-record write failed for \(figureId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return (loaded.ops, loaded.streams, loaded.provenance,
                amendmentsForTesting
                    ?? Document.judgedAmendments(opStore: opStore, permits: permits, docId: figureId))
    }

    /// The figure's own ops only: a note anchored on a cell rides the same
    /// stream and is the annotation layer's, not the table's — bar an
    /// accepted suggestion, whose one op writes the cell too
    /// (`FigureOpPayload.folds`).
    private static func derive(_ ops: [Op]) -> FigureState {
        FigureDeriver.derive(ops.filter(FigureOpPayload.folds))
    }

    /// Seal this device's tail and refuse every later write.
    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        visitPutBack = [:]
        visitLatestDelete = [:]
        reloadSettled(reloadGeneration)
        if let imageUndoFolder { try? FileManager.default.removeItem(at: imageUndoFolder) }
        imageUndoFolder = nil
        do { _ = try await opStore.sealChain(docId: figureId) } catch {
            documentLog.error(
                "figure seal at close failed for \(self.figureId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - The door

    /// **May this device's own hand change this figure?** The FIGURE's
    /// posture — its class is `.figure(id:, piece:)` from the registry — never
    /// a piece's (in a piece nobody has claimed it answers as the piece's text
    /// does, ruling R-D4). Asked fresh at every
    /// press, so a demotion that landed since the load closes the door.
    ///
    /// **The window's door where a window holds it** (ruling R-6a-8): figure
    /// edits follow the same window posture as the piece's text, so the
    /// piece owner's and starter's yields and *Edit Anyway* apply —
    /// `DocumentStore.settledPosture`, the acting accessor. With no window,
    /// Core's `PostureDoor` directly. A `.settling` answer refuses.
    func mayEditHere() async -> Bool {
        await mayHere(.editFigure)
    }

    /// **May this device's own hand do `verb` here?** `mayEditHere`'s
    /// question for any verb, by the same door: the window's settled
    /// posture where a window holds the figure, else Core's. A note's
    /// dispositions ask `.acceptOrReject` or `.dispose` through it
    /// (`requireNoteDisposition`); a `.settling` answer refuses.
    func mayHere(_ verb: Posture.Verb) async -> Bool {
        guard !isClosed else { return false }
        let posture: Posture
        if let documentStore {
            posture = await documentStore.settledPosture(forDocId: figureId, as: actor)
        } else {
            posture = PostureDoor.posture(
                forDocId: figureId, in: projectURL, as: actor, using: opStore)
        }
        guard !isClosed, !posture.isSettling else { return false }
        return posture.allows(verb)
    }

    /// The guard every mutator opens with — the spelling tripwire 52's
    /// population is derived from. A closed document throws
    /// `DocumentNotWritableError`; a figure parked in Research throws
    /// `FigureParkedRefused` (ruling P-5), asked again after the posture's
    /// await; a posture that refuses throws `FigureEditRefused`
    /// (`RefusedWhat.figure`).
    func requireWritable(_ site: StaticString) async throws {
        if isClosed {
            documentLog.error(
                "\(site, privacy: .public) called on a closed FigureDocument \(self.figureId, privacy: .public); no-op")
            throw DocumentNotWritableError(site: "\(site)")
        }
        try refuseIfParked(site)
        guard await mayEditHere() else {
            documentLog.error(
                "\(site, privacy: .public) refused on \(self.figureId, privacy: .public): this device may not change this figure")
            throw FigureEditRefused(site: "\(site)")
        }
        // A park that landed during the posture's await closes the door too.
        try refuseIfParked(site)
    }

    /// **The one verb that runs on a parked figure**: its return
    /// (`resumeFromResearch`), whose own guard asks that it IS parked.
    private static let mayRunWhileParked: Set<String> = ["resumeFromResearch"]

    private func refuseIfParked(_ site: StaticString) throws {
        guard state.parked != nil, !Self.mayRunWhileParked.contains("\(site)") else { return }
        documentLog.error(
            "\(site, privacy: .public) refused on \(self.figureId, privacy: .public): the figure is parked in Research")
        throw FigureParkedRefused(site: "\(site)", kind: state.kind)
    }

    /// **The door a note's disposition opens with** (report plan 9c-1) —
    /// `requireWritable`'s shape for the verb the disposition IS, never
    /// `.editFigure`: Reject asks `.acceptOrReject`, Stet, Archive and Reopen
    /// `.dispose`, and an accept asks `.acceptOrReject` after
    /// `requireWritable` (it writes the cell too). Closed throws
    /// `DocumentNotWritableError`, parked `FigureParkedRefused` (asked again
    /// after the await), a refusing posture `FigureNoteError.notPermitted`.
    /// A spelling tripwire 52's population is derived from.
    func requireNoteDisposition(_ site: StaticString, _ verb: Posture.Verb) async throws {
        if isClosed {
            documentLog.error(
                "\(site, privacy: .public) called on a closed FigureDocument \(self.figureId, privacy: .public); no-op")
            throw DocumentNotWritableError(site: "\(site)")
        }
        try refuseIfParked(site)
        guard await mayHere(verb) else {
            documentLog.error(
                "\(site, privacy: .public) refused on \(self.figureId, privacy: .public): this device may not answer this figure's notes")
            throw FigureNoteError.notPermitted
        }
        try refuseIfParked(site)
    }

    // MARK: - Mutators

    /// Set (or clear, with nil) one cell. `prior` is the cell it replaces.
    ///
    /// **A formula reading a Research table takes its pins** (spec §4.3):
    /// each source cell it reads that this cell holds no pin on is pinned
    /// here — the figure's own pin on it where another cell holds one, else
    /// the value read now (`FigurePins.entry`). They join the edit's ⌘Z: its
    /// undo clears them with the cell, its redo takes them again. A source
    /// that will not read takes none; the ref shows `#REF!` until a refresh.
    /// A pin whose append fails throws after the render, the edit and the
    /// pins that landed still undoable.
    public func setCell(_ cell: Cell?, at key: CellKey, undoManager: UndoManager? = nil) async throws {
        try await requireWritable("setCell")
        try requireTable()
        guard isLive(key) else { throw FigureEditInvalid(reason: "that cell's row or column is gone") }
        let prior = state.table[key]
        guard prior != cell else { return }
        var entryPins: [PinWrite] = []
        if let pins = await researchEntryPins(writing: cell, at: key) {
            entryPins = pins
            // The read awaited: the door and the cell are asked again.
            try await requireWritable("setCell")
            guard isLive(key), state.table[key] == prior else {
                throw FigureEditInvalid(reason: "the cell changed while its Research sources were read")
            }
        }
        let op = try await commit(
            .figureCellSet, FigureOpPayload(cell: key, next: cell, prior: prior), render: entryPins.isEmpty)
        let (pinOps, pinFailure) = await appendEntryPins(entryPins)
        let pinned = pinOps.compactMap { op in op.figure.flatMap { p in p.cell.flatMap { c in p.pin.map { (c, $0) } } } }
        registerFigureUndo(
            undoManager, actionName: "Edit Cell", forward: op, alongside: pinOps,
            stillAsWritten: { d in
                d.isLive(key) && d.state.table[key] == cell
                    && pinned.allSatisfy { d.state.pins[$0.0]?.contains($0.1) == true }
            },
            redo: { [weak undoManager] d in
                guard d.isLive(key), d.state.table[key] == prior else { return d.decline(.drifted) }
                await d.redoing { try await d.setCell(cell, at: key, undoManager: undoManager) }
            })
        if let pinFailure { throw pinFailure }
    }

    /// **The pins a cell write takes from the Research it reads** (spec
    /// §4.3) — `setCell`'s and an accepted suggestion's one probe. Nil when
    /// the cell reads no Research or no window holds the figure: nothing was
    /// awaited. Otherwise the entry pins (none when the sources did not
    /// read), and the caller asks its doors and its cell again, because the
    /// read awaited. The cheap gate is syntactic (`FigurePins.readsResearch`):
    /// it needs no parked set or book; the entry itself reads the real ones.
    func researchEntryPins(writing cell: Cell?, at key: CellKey) async -> [PinWrite]? {
        guard case .formula(let f)? = cell?.content, FigurePins.readsResearch(f), let documentStore else { return nil }
        var probe = state
        probe.table.setCell(cell, at: key)
        do {
            return try await documentStore.entryPins(for: probe, cells: [key])
        } catch {
            documentLog.error(
                "figure \(self.figureId, privacy: .public): a formula's Research sources did not read, so it takes no pins: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// **Append a cell write's entry pins** after it, then render once: the
    /// ops that landed (they join the write's ⌘Z) and the append failure, if
    /// one stopped them. Nothing, and no render, for no pins.
    func appendEntryPins(_ pins: [PinWrite]) async -> (ops: [Op], failure: Error?) {
        guard !pins.isEmpty else { return ([], nil) }
        var ops: [Op] = []
        var failure: Error?
        do {
            for w in pins {
                ops.append(try await commit(.figurePinSet, FigureOpPayload(cell: w.cell, pin: w.pin), render: false))
            }
        } catch {
            documentLog.error(
                "figure \(self.figureId, privacy: .public): a formula's pins were not all written: \(error.localizedDescription, privacy: .public)")
            failure = error
        }
        await documentStore?.figureHostAppended(figureId)
        return (ops, failure)
    }

    /// Insert a row after `after` (nil = first). Answers its minted id.
    @discardableResult
    public func insertRow(after: RowID?, undoManager: UndoManager? = nil) async throws -> RowID {
        try await requireWritable("insertRow")
        try requireTable()
        if let after, state.table.rowSlotIndex(of: after) == nil {
            throw FigureEditInvalid(reason: "no such row to insert after")
        }
        let id = RowID(TableID.mint(excluding: usedIDs))
        let op = try await commit(.figureStructure, FigureOpPayload(structure: .insertRow(id, after: after)))
        registerFigureUndo(
            undoManager, actionName: "Insert Row", forward: op,
            stillAsWritten: { d in d.rowIsUntouched(id) },
            redo: { [weak undoManager] d in
                guard d.rowIsDeleted(id) else { return d.decline(.drifted) }
                await d.redoing {
                    try await d.reviveRow(id, removed: FigureRemovedSlice(), undoManager: undoManager)
                }
            })
        return id
    }

    /// Insert a column after `after` (nil = first). Answers its minted id.
    @discardableResult
    public func insertColumn(after: ColumnID?, undoManager: UndoManager? = nil) async throws -> ColumnID {
        try await requireWritable("insertColumn")
        try requireTable()
        if let after, state.table.columnSlotIndex(of: after) == nil {
            throw FigureEditInvalid(reason: "no such column to insert after")
        }
        let id = ColumnID(TableID.mint(excluding: usedIDs))
        let op = try await commit(.figureStructure, FigureOpPayload(structure: .insertColumn(id, after: after)))
        registerFigureUndo(
            undoManager, actionName: "Insert Column", forward: op,
            stillAsWritten: { d in d.columnIsUntouched(id) },
            redo: { [weak undoManager] d in
                guard d.columnIsDeleted(id) else { return d.decline(.drifted) }
                await d.redoing {
                    try await d.reviveColumn(id, removed: FigureRemovedSlice(), undoManager: undoManager)
                }
            })
        return id
    }

    /// Delete a row. The op carries what the row held (ruling P-2), so ⌘Z
    /// revives it in its own slot — declined once another device has
    /// revived it since. The revive puts back what the MERGED stream says
    /// the row held at the delete (`FigureState.sliceAtDelete`, decision D7),
    /// so another device's write sorting before the delete comes back too;
    /// the redo declines once the revived row holds anything the undo did
    /// not put back.
    public func deleteRow(_ id: RowID, undoManager: UndoManager? = nil) async throws {
        try await requireWritable("deleteRow")
        try requireTable()
        guard state.table.rowIndex(of: id) != nil else { throw FigureEditInvalid(reason: "that row is gone") }
        let op = try await commit(
            .figureStructure, FigureOpPayload(structure: .deleteRow(id), removed: state.removedSlice(row: id)))
        let putBack = PutBackSlice()
        registerFigureUndo(
            undoManager, actionName: "Delete Row", forward: op,
            stillAsWritten: { d in d.rowIsDeleted(id) },
            inversesAtUndo: { d in
                // Only when a reload's read held or refused the delete, dropping it from `_ops`; the is-deleted guard declines first then.
                guard let merged = FigureState.sliceAtDelete(op.opId, in: d._ops) else { return nil }
                putBack.slice = merged
                return [.init(kind: .figureStructure, payload: FigureOpPayload(structure: .reviveRow(id), removed: merged))]
            },
            redo: { [weak undoManager] d in
                // Only while the row holds exactly what the undo put back: a
                // cell another device typed into it since is not deleted again.
                guard d.state.table.rowIndex(of: id) != nil, let slice = putBack.slice,
                      d.state.removedSlice(row: id) == slice else {
                    return d.decline(.drifted)
                }
                await d.redoing { try await d.deleteRow(id, undoManager: undoManager) }
            })
    }

    /// Delete a column; the column's twin of `deleteRow`, its width carried too.
    public func deleteColumn(_ id: ColumnID, undoManager: UndoManager? = nil) async throws {
        try await requireWritable("deleteColumn")
        try requireTable()
        guard state.table.columnIndex(of: id) != nil else { throw FigureEditInvalid(reason: "that column is gone") }
        let op = try await commit(
            .figureStructure, FigureOpPayload(structure: .deleteColumn(id), removed: state.removedSlice(column: id)))
        let putBack = PutBackSlice()
        registerFigureUndo(
            undoManager, actionName: "Delete Column", forward: op,
            stillAsWritten: { d in d.columnIsDeleted(id) },
            inversesAtUndo: { d in
                // Only when a reload's read held or refused the delete, dropping it from `_ops`; the is-deleted guard declines first then.
                guard let merged = FigureState.sliceAtDelete(op.opId, in: d._ops) else { return nil }
                putBack.slice = merged
                return [.init(kind: .figureStructure, payload: FigureOpPayload(structure: .reviveColumn(id), removed: merged))]
            },
            redo: { [weak undoManager] d in
                guard d.state.table.columnIndex(of: id) != nil, let slice = putBack.slice,
                      d.state.removedSlice(column: id) == slice else {
                    return d.decline(.drifted)
                }
                await d.redoing { try await d.deleteColumn(id, undoManager: undoManager) }
            })
    }

    /// **Bring a deleted row back in its own slot** with `removed` (ruling
    /// P-1) — an undone insert's redo, with an empty slice. Its own undo
    /// deletes it again, and only while the row still holds exactly what
    /// the revive put back (for an empty slice: R-6a-13's untouched row).
    func reviveRow(
        _ id: RowID, removed: FigureRemovedSlice, undoManager: UndoManager?
    ) async throws {
        try await requireWritable("reviveRow")
        try requireTable()
        guard rowIsDeleted(id) else { throw FigureEditInvalid(reason: "that row is not removed") }
        let op = try await commit(.figureStructure, FigureOpPayload(structure: .reviveRow(id), removed: removed))
        let restored = state.removedSlice(row: id)
        registerFigureUndo(
            undoManager, actionName: "Insert Row", forward: op,
            stillAsWritten: { d in d.state.table.rowIndex(of: id) != nil && d.state.removedSlice(row: id) == restored },
            redo: { [weak undoManager] d in
                guard d.rowIsDeleted(id) else { return d.decline(.drifted) }
                await d.redoing {
                    try await d.reviveRow(id, removed: removed, undoManager: undoManager)
                }
            })
    }

    /// The column's twin of `reviveRow`; a width counts as content too.
    func reviveColumn(
        _ id: ColumnID, removed: FigureRemovedSlice, undoManager: UndoManager?
    ) async throws {
        try await requireWritable("reviveColumn")
        try requireTable()
        guard columnIsDeleted(id) else { throw FigureEditInvalid(reason: "that column is not removed") }
        let op = try await commit(.figureStructure, FigureOpPayload(structure: .reviveColumn(id), removed: removed))
        let restored = state.removedSlice(column: id)
        registerFigureUndo(
            undoManager, actionName: "Insert Column", forward: op,
            stillAsWritten: { d in
                d.state.table.columnIndex(of: id) != nil && d.state.removedSlice(column: id) == restored
            },
            redo: { [weak undoManager] d in
                guard d.columnIsDeleted(id) else { return d.decline(.drifted) }
                await d.redoing {
                    try await d.reviveColumn(id, removed: removed, undoManager: undoManager)
                }
            })
    }

    /// Move a row to just after `after` (nil = first).
    public func moveRow(_ id: RowID, after: RowID?, undoManager: UndoManager? = nil) async throws {
        try await requireWritable("moveRow")
        try requireTable()
        guard state.table.rowIndex(of: id) != nil, after != id else { throw FigureEditInvalid(reason: "that row cannot move there") }
        if let after, state.table.rowSlotIndex(of: after) == nil {
            throw FigureEditInvalid(reason: "no such row to move after")
        }
        let priorAfter = rowPredecessor(id) ?? nil
        guard priorAfter != after else { return }
        let op = try await commit(.figureStructure, FigureOpPayload(
            structure: .moveRow(id, after: after, priorAfter: priorAfter)))
        registerFigureUndo(
            undoManager, actionName: "Move Row", forward: op,
            stillAsWritten: { d in d.state.table.rowIndex(of: id) != nil && d.rowPredecessor(id) == .some(after) },
            redo: { [weak undoManager] d in
                guard d.state.table.rowIndex(of: id) != nil, d.rowPredecessor(id) == .some(priorAfter) else {
                    return d.decline(.drifted)
                }
                await d.redoing { try await d.moveRow(id, after: after, undoManager: undoManager) }
            })
    }

    /// Move a column to just after `after` (nil = first).
    public func moveColumn(_ id: ColumnID, after: ColumnID?, undoManager: UndoManager? = nil) async throws {
        try await requireWritable("moveColumn")
        try requireTable()
        guard state.table.columnIndex(of: id) != nil, after != id else { throw FigureEditInvalid(reason: "that column cannot move there") }
        if let after, state.table.columnSlotIndex(of: after) == nil {
            throw FigureEditInvalid(reason: "no such column to move after")
        }
        let priorAfter = columnPredecessor(id) ?? nil
        guard priorAfter != after else { return }
        let op = try await commit(.figureStructure, FigureOpPayload(
            structure: .moveColumn(id, after: after, priorAfter: priorAfter)))
        registerFigureUndo(
            undoManager, actionName: "Move Column", forward: op,
            stillAsWritten: { d in d.state.table.columnIndex(of: id) != nil && d.columnPredecessor(id) == .some(after) },
            redo: { [weak undoManager] d in
                guard d.state.table.columnIndex(of: id) != nil, d.columnPredecessor(id) == .some(priorAfter) else {
                    return d.decline(.drifted)
                }
                await d.redoing { try await d.moveColumn(id, after: after, undoManager: undoManager) }
            })
    }

    /// Header rows: 0 or 1 (`FigureTable` clamps; so does this, so the op
    /// says what the table will hold).
    public func setHeaderRows(_ rows: Int, undoManager: UndoManager? = nil) async throws {
        try await requireWritable("setHeaderRows")
        try requireTable()
        let rows = min(max(rows, 0), 1)
        let prior = state.table.headerRows
        guard prior != rows else { return }
        let op = try await commit(.figureSettings, FigureOpPayload(settings: .headerRows(rows, prior: prior)))
        registerFigureUndo(
            undoManager, actionName: "Header Row", forward: op,
            stillAsWritten: { d in d.state.table.headerRows == rows },
            redo: { [weak undoManager] d in
                guard d.state.table.headerRows == prior else { return d.decline(.drifted) }
                await d.redoing { try await d.setHeaderRows(rows, undoManager: undoManager) }
            })
    }

    /// Whether the last row is a total row.
    public func setTotalRow(_ total: Bool, undoManager: UndoManager? = nil) async throws {
        try await requireWritable("setTotalRow")
        try requireTable()
        let prior = state.table.hasTotalRow
        guard prior != total else { return }
        let op = try await commit(.figureSettings, FigureOpPayload(settings: .totalRow(total, prior: prior)))
        registerFigureUndo(
            undoManager, actionName: "Total Row", forward: op,
            stillAsWritten: { d in d.state.table.hasTotalRow == total },
            redo: { [weak undoManager] d in
                guard d.state.table.hasTotalRow == prior else { return d.decline(.drifted) }
                await d.redoing { try await d.setTotalRow(total, undoManager: undoManager) }
            })
    }

    /// A column's width; nil is the automatic width. Written as the fold
    /// keeps it (#157 G8): at most `FigureTable.maxColumnWidth`, a
    /// non-finite width as the automatic one, so the op, the table and the
    /// ⌘Z drift guard all read the same width.
    public func setColumnWidth(_ column: ColumnID, _ width: Double?, undoManager: UndoManager? = nil) async throws {
        let width = width.flatMap { $0.isFinite ? min($0, FigureTable.maxColumnWidth) : nil }
        try await requireWritable("setColumnWidth")
        try requireTable()
        guard state.table.columnIndex(of: column) != nil else { throw FigureEditInvalid(reason: "that column is gone") }
        let prior = state.table.columnWidths[column]
        guard prior != width else { return }
        let op = try await commit(.figureSettings, FigureOpPayload(
            settings: .columnWidth(column, width, prior: prior)))
        registerFigureUndo(
            undoManager, actionName: "Column Width", forward: op,
            stillAsWritten: { d in
                d.state.table.columnIndex(of: column) != nil && d.state.table.columnWidths[column] == width
            },
            redo: { [weak undoManager] d in
                guard d.state.table.columnIndex(of: column) != nil,
                      d.state.table.columnWidths[column] == prior else { return d.decline(.drifted) }
                await d.redoing { try await d.setColumnWidth(column, width, undoManager: undoManager) }
            })
    }

    // MARK: - Batch verbs (report plan 7c Task 1)

    /// **Set (or clear, with nil) many cells as one visit** — a format over a
    /// selection, ⌫ over a range, Σ. One door check (asked again after a
    /// Research read, below), one op per cell that
    /// changes (in table order), one render, and **one ⌘Z** that restores
    /// every cell (`registerFigureUndo`'s visit).
    ///
    /// - Every key must be live, or nothing is written (`FigureEditInvalid`).
    /// - **Every Research-reading formula takes its entry pins through one
    ///   read** (`DocumentStore.entryPins(for:cells:)`), as `setCell` does for
    ///   one: the door and every cell are asked again after it.
    /// - The drift guard covers every cell and pin it wrote; the redo re-runs
    ///   the batch while every cell still holds what it replaced.
    /// - An append that fails part way renders what landed, registers its
    ///   ⌘Z, and throws.
    public func setCells(
        _ edits: [CellKey: Cell?], actionName: String, undoManager: UndoManager? = nil
    ) async throws {
        try await requireWritable("setCells")
        try requireTable()
        guard edits.keys.allSatisfy(isLive) else {
            throw FigureEditInvalid(reason: "a cell's row or column is gone")
        }
        let table = state.table
        let changes: [(key: CellKey, next: Cell?, prior: Cell?)] = edits
            .compactMap { key, next in table[key] == next ? nil : (key, next, table[key]) }
            .sorted { a, b in
                let ra = table.rowIndex(of: a.key.row)!, rb = table.rowIndex(of: b.key.row)!
                return ra != rb ? ra < rb : table.columnIndex(of: a.key.column)! < table.columnIndex(of: b.key.column)!
            }
        guard !changes.isEmpty else { return }
        let stillPrior: (FigureDocument) -> Bool = { d in
            changes.allSatisfy { d.isLive($0.key) && d.state.table[$0.key] == $0.prior }
        }
        var entryPins: [PinWrite] = []
        let formulaKeys = Set(changes.compactMap { c -> CellKey? in
            guard case .formula(let f)? = c.next?.content, FigurePins.readsResearch(f) else { return nil }
            return c.key
        })
        if !formulaKeys.isEmpty, let documentStore {
            var probe = state
            for c in changes { probe.table.setCell(c.next, at: c.key) }
            do {
                entryPins = try await documentStore.entryPins(for: probe, cells: formulaKeys)
            } catch {
                documentLog.error(
                    "figure \(self.figureId, privacy: .public): a batch's Research sources did not read, so it takes no pins: \(error.localizedDescription, privacy: .public)")
            }
            // The read awaited: the door and every cell are asked again.
            try await requireWritable("setCells")
            guard stillPrior(self) else {
                throw FigureEditInvalid(reason: "a cell changed while its Research sources were read")
            }
        }
        var written: [Op] = []
        var failure: Error?
        do {
            for c in changes {
                written.append(try await commit(
                    .figureCellSet, FigureOpPayload(cell: c.key, next: c.next, prior: c.prior), render: false))
            }
            for w in entryPins {
                written.append(try await commit(.figurePinSet, FigureOpPayload(cell: w.cell, pin: w.pin), render: false))
            }
        } catch {
            documentLog.error(
                "figure \(self.figureId, privacy: .public): a batch was not all written: \(error.localizedDescription, privacy: .public)")
            failure = error
        }
        guard let first = written.first else { throw failure ?? FigureEditInvalid(reason: "nothing was written") }
        await documentStore?.figureHostAppended(figureId)
        let landed = written.compactMap(\.figure)
        let cells = landed.filter { $0.pin == nil }.compactMap { p in p.cell.map { ($0, p.next) } }
        let pins = landed.compactMap { p in p.pin.flatMap { pin in p.cell.map { ($0, pin) } } }
        let redoEdits = Dictionary(uniqueKeysWithValues: changes.prefix(cells.count).map { ($0.key, $0.next) })
        let redoPriors = Array(changes.prefix(cells.count))
        registerFigureUndo(
            undoManager, actionName: actionName, forward: first, alongside: Array(written.dropFirst()),
            stillAsWritten: { d in
                cells.allSatisfy { d.isLive($0.0) && d.state.table[$0.0] == $0.1 }
                    && pins.allSatisfy { d.state.pins[$0.0]?.contains($0.1) == true }
            },
            redo: { [weak undoManager] d in
                guard redoPriors.allSatisfy({ d.isLive($0.key) && d.state.table[$0.key] == $0.prior }) else {
                    return d.decline(.drifted)
                }
                await d.redoing {
                    try await d.setCells(redoEdits, actionName: actionName, undoManager: undoManager)
                }
            })
        if let failure { throw failure }
    }

    /// **Sort the body rows by one column, as one visit** (ruling R7c-7):
    /// `FigureSort.order` over `values` — each cell's computed value, which the
    /// caller holds, read once — turned into row moves, so each row keeps its
    /// cells and every single-cell reference follows its row. Header and total
    /// rows stay put. An order already sorted writes nothing.
    ///
    /// - **Every range keeps its positional span** (the ruling on review C1):
    ///   this figure's own ranges whose span the moves would change are
    ///   re-anchored in the same visit (`FigureRangeAnchors.reanchoredCells`),
    ///   so a total's `SUM` over the body adds up the same rows' worth.
    /// - **Another figure's range into the reordered rows refuses the sort up
    ///   front** (`FigureSortRefused`, said as a notice naming that figure):
    ///   no other figure's formulas are rewritten, and nothing is written.
    ///   Asked of the window's assembled book; windowless, there is none.
    /// - The door is asked before that read and again after it; one render,
    ///   **one ⌘Z** restoring the order and the formulas, declined once the
    ///   order or a rewritten formula has changed since; the redo sorts by
    ///   the values this sort read.
    public func sortRows(
        by column: ColumnID, ascending: Bool, values: (CellKey) -> CellValue,
        actionName: String, undoManager: UndoManager? = nil
    ) async throws {
        try await requireWritable("sortRows")
        try requireTable()
        guard state.table.columnIndex(of: column) != nil else { throw FigureEditInvalid(reason: "that column is gone") }
        let before = state.table.rows
        // What this sort reads, once: the order and the redo both use it.
        let read = Dictionary(uniqueKeysWithValues: before.map { ($0, values(CellKey(row: $0, column: column))) })
        let readValue: (CellKey) -> CellValue = { read[$0.row] ?? .empty }
        guard FigureSort.order(table: state.table, values: readValue, column: column, ascending: ascending) != before
        else { return }
        let others = try await otherFigureTables()
        // The read awaited: the door and the table are asked again.
        try await requireWritable("sortRows")
        guard state.table.rows == before, state.table.columnIndex(of: column) != nil else {
            throw FigureEditInvalid(reason: "the table changed while the sort was being prepared")
        }
        let old = state.table
        let order = FigureSort.order(table: old, values: readValue, column: column, ascending: ascending)
        // Each row of `order` in turn goes just after the one before it,
        // unless it already follows it; a scratch copy says which do.
        var scratch = old
        var moves: [(row: RowID, after: RowID?)] = []
        for (i, row) in order.enumerated() {
            let after = i == 0 ? nil : order[i - 1]
            let live = scratch.rows
            guard let at = live.firstIndex(of: row) else { continue }
            if at == 0 ? after == nil : live[at - 1] == after { continue }
            scratch.moveRow(row, after: after)
            moves.append((row, after))
        }
        for other in others {
            let reads = other.table.cells.values.contains { cell in
                guard case .formula(let f) = cell.content else { return false }
                return FigureRangeAnchors.spanChanges(in: f, readingFigure: figureId, old: old, new: scratch)
            }
            if reads {
                let refused = FigureSortRefused(figureName: other.name)
                documentLog.error(
                    "figure \(self.figureId, privacy: .public): sort refused, \(other.id, privacy: .public) reads a range of its rows")
                MaughamEvent.postNotice(refused.sentence, projectURL: projectURL)
                throw refused
            }
        }
        let rewrites = FigureRangeAnchors.reanchoredCells(old: old, new: scratch, ownId: figureId)
            .sorted { $0.key.row.raw == $1.key.row.raw ? $0.key.column.raw < $1.key.column.raw : $0.key.row.raw < $1.key.row.raw }
        var written: [Op] = []
        var failure: Error?
        holdOpenCellNotes()
        defer { releaseOpenCellNotes() }
        do {
            for m in moves {
                let priorAfter = rowPredecessor(m.row) ?? nil
                written.append(try await commit(.figureStructure, FigureOpPayload(
                    structure: .moveRow(m.row, after: m.after, priorAfter: priorAfter)), render: false))
            }
            for (key, cell) in rewrites {
                written.append(try await commit(
                    .figureCellSet, FigureOpPayload(cell: key, next: cell, prior: old[key]), render: false))
            }
        } catch {
            documentLog.error(
                "figure \(self.figureId, privacy: .public): a sort was not all written: \(error.localizedDescription, privacy: .public)")
            failure = error
        }
        guard let first = written.first else { throw failure ?? FigureEditInvalid(reason: "nothing was written") }
        await documentStore?.figureHostAppended(figureId)
        let landedMoves = Array(moves.prefix(written.count))
        let landedCells = Array(rewrites.prefix(max(written.count - moves.count, 0)))
        let sorted = state.table.rows
        registerFigureUndo(
            undoManager, actionName: actionName, forward: first, alongside: Array(written.dropFirst()),
            stillAsWritten: { d in
                d.state.table.rows == sorted
                    && landedMoves.allSatisfy { d.rowPredecessor($0.row) == .some($0.after) }
                    && landedCells.allSatisfy { d.state.table[$0.key] == $0.value }
            },
            redo: { [weak undoManager] d in
                guard d.state.table.rows == before else { return d.decline(.drifted) }
                await d.redoing {
                    try await d.sortRows(
                        by: column, ascending: ascending, values: { read[$0.row] ?? .empty },
                        actionName: actionName, undoManager: undoManager)
                }
            })
        if let failure { throw failure }
    }

    /// The op kinds a batch may carry: a table's content, never its life.
    private static let batchKinds: Set<OpKind> = [
        .figureCellSet, .figureStructure, .figureSettings, .figurePinSet, .figurePinClear,
    ]

    /// **Apply planned changes as one visit** (report plan 7d Task 2): a paste
    /// that grows the table, an import, a delete of several rows or columns.
    /// `expecting` is the state they were planned against: once the figure
    /// differs, nothing is written. One door check (asked again after a
    /// Research read), the changes in order, one render, **one ⌘Z** that
    /// takes every change back.
    ///
    /// - Refused, writing nothing (`FigureEditInvalid`): a kind that is not a
    ///   table's content, or a change that does not apply or misstates what it
    ///   replaces (`FigureReturnDiff.applied`), or one without an undo.
    /// - **Research-reading formulas take their entry pins** through one read
    ///   (`DocumentStore.entryPins(for:cells:)`), as `setCells` does.
    /// - The undo and the redo each ask `FigureReturnDiff.applied` of what they
    ///   would append — every inverse (or redone change) still describes what
    ///   it replaces — and decline as drifted otherwise. The redo re-applies
    ///   the same ids (an insert comes back as a revive).
    /// - An append that fails part way renders what landed, registers its
    ///   ⌘Z, and throws.
    public func applyChanges(
        _ changes: [FigureReturnDiff.Change], expecting: FigureState,
        actionName: String, undoManager: UndoManager? = nil
    ) async throws {
        try await requireWritable("applyChanges")
        try requireTable()
        guard !changes.isEmpty else { return }
        guard state == expecting else {
            throw FigureEditInvalid(reason: "the table changed while the change was being prepared")
        }
        guard changes.allSatisfy({ Self.batchKinds.contains($0.kind) }),
              let planned = FigureReturnDiff.applied(changes, onto: state),
              !FigureInverse.compensating(visit: changes.map { ($0.kind, $0.payload) }).isEmpty
        else { throw FigureEditInvalid(reason: "the changes don't fit the table") }
        var entryPins: [PinWrite] = []
        let formulaKeys = Set(changes.compactMap { c -> CellKey? in
            guard c.kind == .figureCellSet, case .formula(let f)? = c.payload.next?.content,
                  FigurePins.readsResearch(f) else { return nil }
            return c.payload.cell
        })
        if !formulaKeys.isEmpty, let documentStore {
            do {
                entryPins = try await documentStore.entryPins(for: planned, cells: formulaKeys)
            } catch {
                documentLog.error(
                    "figure \(self.figureId, privacy: .public): a batch's Research sources did not read, so it takes no pins: \(error.localizedDescription, privacy: .public)")
            }
            // The read awaited: the door and the table are asked again.
            try await requireWritable("applyChanges")
            guard state == expecting else {
                throw FigureEditInvalid(reason: "the table changed while its Research sources were read")
            }
        }
        var written: [Op] = []
        var failure: Error?
        holdOpenCellNotes()
        defer { releaseOpenCellNotes() }
        do {
            for c in changes {
                written.append(try await commit(c.kind, c.payload, render: false))
            }
            for w in entryPins {
                written.append(try await commit(.figurePinSet, FigureOpPayload(cell: w.cell, pin: w.pin), render: false))
            }
        } catch {
            documentLog.error(
                "figure \(self.figureId, privacy: .public): a batch was not all written: \(error.localizedDescription, privacy: .public)")
            failure = error
        }
        guard let first = written.first else { throw failure ?? FigureEditInvalid(reason: "nothing was written") }
        await documentStore?.figureHostAppended(figureId)
        let visit = written.compactMap { op in op.figure.map { (op.kind, $0) } }
        let undo = FigureInverse.compensating(visit: visit)
        let redo = FigureInverse.compensating(visit: undo)
            .map { FigureReturnDiff.Change(kind: $0.0, payload: $0.1) }
        let undoChanges = undo.map { FigureReturnDiff.Change(kind: $0.0, payload: $0.1) }
        registerFigureUndo(
            undoManager, actionName: actionName, forward: first, alongside: Array(written.dropFirst()),
            stillAsWritten: { d in FigureReturnDiff.applied(undoChanges, onto: d.state) != nil },
            redo: { [weak undoManager] d in
                guard FigureReturnDiff.applied(redo, onto: d.state) != nil else { return d.decline(.drifted) }
                await d.redoing {
                    try await d.applyChanges(redo, expecting: d.state, actionName: actionName, undoManager: undoManager)
                }
            })
        if let failure { throw failure }
    }

    /// Every other table figure in the window's book, by id and name — what a
    /// sort asks whether another figure reads a range of its rows. Empty
    /// without a window.
    private func otherFigureTables() async throws -> [(id: String, name: String, table: FigureTable)] {
        guard let documentStore, let book = try await documentStore.assembledFigures() else { return [] }
        let names = Dictionary(
            (documentStore.projectStore?.manifest.figures ?? []).map { ($0.id, $0.name) },
            uniquingKeysWith: { a, _ in a })
        return book.workbook.tables
            .filter { $0.key != figureId }
            .sorted { $0.key < $1.key }
            .map { (id: $0.key, name: names[$0.key] ?? $0.key, table: $0.value) }
    }

    /// **Replace an image figure's picture** (report plan 6a Task 9): the
    /// file under `figures/` is replaced through the window's coordinated
    /// door (`DocumentStore.replaceFigureImage`), then one `figureImageSet`
    /// is appended carrying the new file's name and hash and the picture it
    /// replaced (`priorImage`) — a recorded, attributed change.
    ///
    /// - The file keeps its name, so every figure line pointing at it keeps
    ///   resolving: a picture in another format than the figure's file is
    ///   refused (`FigureEditInvalid`), after HEIC and the like are re-encoded
    ///   as PNG (`FigureIngest.copyableFile`). The same picture again writes
    ///   nothing.
    /// - **⌘Z puts the old picture back**, bytes and op: both pictures are
    ///   kept for this open document (`imageUndoFolder`), and the undo
    ///   restores the file before it appends the inverse. A figure's FIRST
    ///   picture has no inverse (`FigureInverse` answers nil), so nothing is
    ///   registered; its record's path gains the extension
    ///   (`ProjectStore.recordFigureImagePath`).
    ///
    /// Needs the window that holds the figure (`documentStore`): the file is
    /// written through its coordinated door.
    public func setImage(fromURL source: URL, undoManager: UndoManager? = nil) async throws {
        try await requireWritable("setImage")
        _ = try await replacePicture(
            fromURL: source, seen: nil, site: "setImage", actionName: "Replace Picture",
            undoManager: undoManager,
            again: { [weak undoManager] d, kept in try await d.setImage(fromURL: kept, undoManager: undoManager) })
    }

    /// **`setImage`'s body, and *Refresh from Source*'s for a picture**
    /// (RULING-66, decision D3): the file replaced through the window's
    /// coordinated door, then one `figureImageSet` — and, with `seen`, the
    /// seen line after it, the two one ⌘Z (`registerFigureUndo`'s
    /// `alongside:`). The door (`site`) is asked again after the file's
    /// awaits, before anything is replaced. `again` is the redo's body,
    /// handed the kept copy of the new picture. Answers false — writing
    /// nothing — when the picture is the one the figure already shows.
    private func replacePicture(
        fromURL source: URL, seen: FigureSourceSeen?, site: StaticString, actionName: String,
        undoManager: UndoManager?,
        again: @escaping @MainActor (FigureDocument, URL) async throws -> Void
    ) async throws -> Bool {
        guard state.kind == .image else {
            throw FigureEditInvalid(reason: "this figure is not an image")
        }
        guard let documentStore else {
            throw FigureEditInvalid(reason: "a picture is replaced only in a window that holds the figure")
        }
        let copyable = try await Task.detached { try FigureIngest.copyableFile(for: source) }.value
        defer { if copyable.isTemporary { FigureIngest.removeTemporary(copyable.url) } }
        let ext = copyable.url.pathExtension.lowercased()
        let prior = state.image
        let filename: String
        if let prior {
            filename = prior.filename
            let current = (prior.filename as NSString).pathExtension.lowercased()
            guard Self.sameImageFormat(current, ext) else {
                throw FigureEditInvalid(
                    reason: "this figure's picture is a .\(current) file; a .\(ext) picture can't replace it")
            }
        } else {
            guard let record = documentStore.projectStore?.manifest.figures?
                .first(where: { $0.id == figureId }) else {
                throw FigureEditInvalid(reason: "this figure is not in the book's list of figures")
            }
            filename = (record.path as NSString).lastPathComponent + "." + ext
        }
        // The name came from the op log or a synced record: written to only
        // when it is one plain file inside `figures/`, and `figures/` itself
        // is inside the book on disk (`SafeRelativePath.resolveFile`).
        let destination: URL
        do {
            destination = try SafeRelativePath.resolveFile(
                named: filename, in: ProjectStore.figuresFolder, under: projectURL)
        } catch {
            throw FigureEditInvalid(reason: "this figure's file name is not a file in figures/")
        }
        let hash = try await Task.detached { try FigureImageResolver.contentHash(of: copyable.url) }.value
        guard hash != prior?.contentHash else { return false }
        // The reads awaited: the door is asked again, and the figure must
        // still show the picture this replaces, before anything changes.
        try await requireWritable(site)
        guard state.image == prior else {
            throw FigureEditInvalid(reason: "the picture changed while the new one was being read")
        }
        if let seen, let source = state.source, source.answeredHash(seen: state.sourceSeen) != seen.priorContentHash {
            throw FigureEditInvalid(reason: "the figure's source changed while the new picture was being read")
        }

        // Both pictures kept before anything changes, so ⌘Z and redo can put
        // either back; the prior one only if it is still on disk.
        let keptPrior = prior.flatMap { try? keepForUndo(destination, hash: $0.contentHash) }
        let keptNext = try keepForUndo(copyable.url, hash: hash)
        try await documentStore.replaceFigureImage(at: destination, withCopyOf: copyable.url)

        let next = FigureImageRef(filename: filename, contentHash: hash)
        let op: Op
        do {
            op = try await commit(.figureImageSet, FigureOpPayload(image: next, priorImage: prior))
        } catch {
            // The op never landed, so the file goes back to the picture the
            // op log still names: the publisher stages what the file holds.
            // A first picture has none to go back to.
            if let keptPrior {
                do { try await documentStore.replaceFigureImage(at: destination, withCopyOf: keptPrior) } catch {
                    documentLog.error(
                        "figure \(self.figureId, privacy: .public): the picture could not be put back after a failed append: \(error.localizedDescription, privacy: .public)")
                }
            }
            throw error
        }
        if prior == nil {
            try await documentStore.projectStore?.recordFigureImagePath(
                figureId: figureId, path: "\(ProjectStore.figuresFolder)/\(filename)")
        }
        // The seen line rides the picture's ⌘Z. One that fails to append
        // leaves the picture's own step, and says so.
        var alongside: [Op] = []
        var seenFailure: Error?
        if let seen, seen.contentHash != seen.priorContentHash {
            do { alongside.append(try await commit(.figureSettings, FigureOpPayload(sourceSeen: seen))) } catch {
                seenFailure = error
            }
        }
        let wroteSeen = alongside.isEmpty ? nil : seen
        registerFigureUndo(
            undoManager, actionName: actionName, forward: op, alongside: alongside,
            stillAsWritten: { d in d.state.image == next && (wroteSeen == nil || d.state.sourceSeen == wroteSeen) },
            restoring: { d in
                guard let keptPrior, let store = d.documentStore else {
                    throw FigureEditInvalid(reason: "the replaced picture is no longer kept")
                }
                try await store.replaceFigureImage(at: destination, withCopyOf: keptPrior)
            },
            unrestoring: { d in
                try await d.documentStore?.replaceFigureImage(at: destination, withCopyOf: keptNext)
            },
            redo: { d in
                guard d.state.image == prior else { return d.decline(.drifted) }
                await d.redoing { try await again(d, keptNext) }
            })
        if let seenFailure { throw seenFailure }
        return true
    }

    /// **An image figure's picture takes a new file name** — its rename's
    /// half (`ProjectStore.renameFigure`, ruling P-3): the file under
    /// `figures/` is moved through the window's typed mover, then one
    /// `figureImageSet` is appended carrying the same hash and the new name,
    /// so the next `setImage` writes the new file. The op failing moves the
    /// file back. A figure with no picture yet has no file to move: nothing
    /// is written. Not registered for ⌘Z: a rename is undone by renaming.
    func renameImageFile(to filename: String) async throws {
        try await requireWritable("renameImageFile")
        guard state.kind == .image else {
            throw FigureEditInvalid(reason: "this figure is not an image")
        }
        guard let documentStore else {
            throw FigureEditInvalid(reason: "a picture is renamed only in a window that holds the figure")
        }
        guard let prior = state.image, prior.filename != filename else { return }
        // Both names are checked as one plain file inside `figures/`: the old
        // came from the op log, the new from a synced record's name.
        let from: URL
        let to: URL
        do {
            from = try SafeRelativePath.resolveFile(
                named: prior.filename, in: ProjectStore.figuresFolder, under: projectURL)
            to = try SafeRelativePath.resolveFile(
                named: filename, in: ProjectStore.figuresFolder, under: projectURL)
        } catch {
            throw FigureEditInvalid(reason: "this figure's file name is not a file in figures/")
        }
        try await documentStore.moveFigureFile(from: from, to: to)
        do {
            try await commit(.figureImageSet, FigureOpPayload(
                image: FigureImageRef(filename: filename, contentHash: prior.contentHash),
                priorImage: prior))
        } catch {
            // The op never landed: the file goes back to the name the op log
            // still says.
            do { try await documentStore.moveFigureFile(from: to, to: from) } catch {
                documentLog.error(
                    "figure \(self.figureId, privacy: .public): the picture could not be moved back after a failed append: \(error.localizedDescription, privacy: .public)")
            }
            throw error
        }
    }

    /// **Park this figure in Research** (spec §4.2, ruling P-5) — *Send to
    /// Research*'s op (`ProjectStore.sendToResearch`): one `figureParked`
    /// carrying the working copy's path, content hash and Research item.
    ///
    /// - **Refused when the figure changed since the copy was made**
    ///   (`expecting`, the state the caller wrote the copy from): the copy
    ///   must hold exactly what is parked, so nothing is appended and
    ///   `FigureEditInvalid` says so.
    /// - **`alongside` runs synchronously, after every check and before the
    ///   op folds**, so nothing can land between them — the send removes the
    ///   figure's line from its manuscript there. It throwing appends nothing.
    /// - **The op sorts after every op this host has read** (`commit`'s
    ///   `after:`), so an edit the copy holds, from a device whose clock ran
    ///   ahead, still folds before the park rather than being dropped by it.
    /// - **It records what this host had read** (`parkedFrontier`: per device,
    ///   the last op of its own stream in append order), so the return can tell the state
    ///   the copy was written from from an edit that sorts before the park but
    ///   arrived after it (`FigureReturnDiff.base(of:streams:frontier:)`).
    /// - Not registered for ⌘Z (ruling P-8): a park is undone by bringing the
    ///   figure back. From here on every mutator refuses
    ///   (`FigureParkedRefused`).
    func parkInResearch(
        path: String, hash: String, itemId: String, expecting: FigureState,
        alongside: @MainActor () throws -> Void
    ) async throws {
        try await requireWritable("parkInResearch")
        guard state == expecting else {
            throw FigureEditInvalid(reason: "the figure changed while it was being sent to Research")
        }
        try alongside()
        try await commit(
            .figureParked,
            FigureOpPayload(parkedPath: path, parkedHash: hash, parkedItemId: itemId,
                            parkedFrontier: streams.compactMapValues(\.last)))
    }

    // MARK: - Research pins (report plan 6b Task 9, spec §4.3, R-D2)

    /// **Where each source this figure's pins read stands** — every Research
    /// table its formulas name, and every figure they read that is parked in
    /// Research (`FigurePins.status`). For plans 7–9's markers and publish
    /// notes. Empty with no window, or when the sources will not read (logged).
    ///
    /// **Never from a view body or per frame**: it assembles the book, resolves
    /// trust and reads every source file. A surface caches the answer on the
    /// host and asks again after `figureHostAppended` or a presenter change.
    public func pinStatus() async -> [String: PinStatus] {
        guard let sources = await readPinSources() else { return [:] }
        return FigurePins.status(of: state, sources: sources)
    }

    /// **Compare**: each position this figure reads through a pin whose value
    /// a refresh would change, old beside new (`FigurePins.compare`). Empty
    /// with no window, or when the sources will not read (logged).
    public func comparePins() async -> [PinComparison] {
        guard let sources = await readPinSources() else { return [] }
        return FigurePins.compare(state: state, sources: sources)
    }

    private func readPinSources() async -> PinSources? {
        guard let documentStore else { return nil }
        do { return try await documentStore.pinSources(for: state) } catch {
            documentLog.error(
                "figure \(self.figureId, privacy: .public): its Research sources did not read: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// **Refresh** (spec §4.3, Denver's ruling R-D2): re-read every source
    /// this figure's pins read — a Research table at each pinned position, a
    /// parked figure's working copy at the cell's position in its parked
    /// table — and write the pins that moved, into THIS figure only, as
    /// `figurePinSet` ops each carrying the pin it replaces (`priorPin`).
    ///
    /// - **This figure's door** (`.editFigure`, through `requireWritable`),
    ///   asked before the read and again after it; nothing is read for a Mac
    ///   that may not write it. Needs the window's store to read the sources.
    /// - A source that is gone keeps its values; nothing is written for it.
    /// - **One ⌘Z** (ruling P-8) for the whole refresh, through
    ///   `registerFigureUndo`'s visit: the inverses, last first, declined when
    ///   another device has since changed a pin it wrote. Redo refreshes again.
    public func refreshPins(undoManager: UndoManager? = nil) async throws {
        try await requireWritable("refreshPins")
        try requireTable()
        guard let documentStore else {
            throw FigureEditInvalid(reason: "Research can only be read from the book's window")
        }
        let sources = try await documentStore.pinSources(for: state)
        // The read awaited: the door is asked again before anything is written.
        try await requireWritable("refreshPins")
        let writes = FigurePins.refresh(state: state, sources: sources, at: Date())
        guard !writes.isEmpty else { return }
        var written: [Op] = []
        var failure: Error?
        do {
            for w in writes {
                written.append(try await commit(
                    .figurePinSet, FigureOpPayload(cell: w.cell, pin: w.pin, priorPin: w.prior), render: false))
            }
        } catch {
            failure = error
        }
        await documentStore.figureHostAppended(figureId)
        // One ⌘Z for what landed: the drift guard asks every pin it wrote is
        // still on its cell; redo refreshes again.
        if let first = written.first {
            let pins = writes.prefix(written.count).map { ($0.cell, $0.pin) }
            registerFigureUndo(
                undoManager, actionName: "Refresh from Research", forward: first, alongside: Array(written.dropFirst()),
                stillAsWritten: { d in pins.allSatisfy { d.state.pins[$0.0]?.contains($0.1) == true } },
                redo: { [weak undoManager] d in
                    await d.redoing { try await d.refreshPins(undoManager: undoManager) }
                })
        }
        if let failure { throw failure }
    }

    // MARK: - A changed snapshot (RULING-66, #157 G1)

    /// **Keep This Copy** (RULING-66, decision D2): the writer has seen that
    /// the Research item this figure was made from changed (or went), and
    /// keeps the figure as it is. One `figureSettings` carrying `sourceSeen`
    /// — `currentHash`, the source's hash now (nil: gone), over the hash the
    /// copy answered to — so the "changed" mark clears until the source
    /// changes again (`FigureSource.hasChanged(currentHash:seen:)`).
    ///
    /// - **This figure's door** (`.editFigure`, through `requireWritable`);
    ///   refused while parked.
    /// - Nothing is written when the copy already answers to `currentHash`.
    /// - **One ⌘Z** (`registerFigureUndo`): the inverse swaps the hashes, so
    ///   the mark comes back; its drift guard is `sourceSeen` as written.
    ///   `actionName` is the step's name (a picture refreshed to the bytes
    ///   it already shows records only this line, as Refresh from Source).
    public func keepThisCopy(
        currentHash: String?, actionName: String = "Keep This Copy", undoManager: UndoManager? = nil
    ) async throws {
        try await requireWritable("keepThisCopy")
        guard let source = state.source else {
            throw FigureEditInvalid(reason: "this figure was not made from a Research item")
        }
        let prior = source.answeredHash(seen: state.sourceSeen)
        guard prior != currentHash else { return }
        let seen = FigureSourceSeen(contentHash: currentHash, priorContentHash: prior)
        let op = try await commit(.figureSettings, FigureOpPayload(sourceSeen: seen))
        registerFigureUndo(
            undoManager, actionName: actionName, forward: op,
            stillAsWritten: { d in d.state.sourceSeen == seen },
            redo: { [weak undoManager] d in
                guard let source = d.state.source, source.answeredHash(seen: d.state.sourceSeen) == prior else {
                    return d.decline(.drifted)
                }
                await d.redoing {
                    try await d.keepThisCopy(currentHash: currentHash, actionName: actionName, undoManager: undoManager)
                }
            })
    }

    /// **Refresh from Source** (RULING-66, decision D3): the figure becomes
    /// what its Research item reads as now (`read`, from
    /// `ProjectStore.readFigureSourceToRefresh`), and the seen line records
    /// the hash it was refreshed from, so the "changed" mark clears.
    ///
    /// - **A table**: the changes that make the figure's table the source's
    ///   (`FigureReturnDiff.changes` with the figure as both base and
    ///   current), so a row or column that matches keeps its id and the
    ///   notes and translations on it stay anchored; the cells come out as
    ///   *Use in Document* would make them now. The seen line rides the same
    ///   visit (`applyChanges`): one door check, one ⌘Z for both.
    /// - **A picture**: the picture replaced and the seen line, one ⌘Z
    ///   (`replacePicture`); the same bytes again record the seen line alone.
    /// - **This figure's door** (`.editFigure`), asked before and again
    ///   after every await; refused while parked. A read of another item, or
    ///   of another kind, is refused (`FigureEditInvalid`).
    func refreshFromSource(_ read: FigureSourceRead, undoManager: UndoManager? = nil) async throws {
        try await requireWritable("refreshFromSource")
        guard let source = state.source, source.researchItemId == read.source.researchItemId else {
            throw FigureEditInvalid(reason: "this figure was not made from that Research item")
        }
        let prior = source.answeredHash(seen: state.sourceSeen)
        let seen = FigureSourceSeen(contentHash: read.source.contentHash, priorContentHash: prior)
        let actionName = "Refresh from Source"
        switch (state.kind, read.content) {
        case (.table?, .table(let table)):
            var used = Set(state.table.rowSlots.map(\.id.raw)).union(state.table.columnSlots.map(\.id.raw))
            var changes = FigureReturnDiff.changes(
                from: state, onto: state, to: table.read,
                sidecar: table.sidecar, sidecarPositions: .copy,
                names: table.names, problems: table.problems,
                mintRow: { let id = TableID.mint(excluding: used); used.insert(id); return RowID(id) },
                mintColumn: { let id = TableID.mint(excluding: used); used.insert(id); return ColumnID(id) }).ops
            if prior != seen.contentHash {
                changes.append(FigureReturnDiff.Change(kind: .figureSettings, payload: FigureOpPayload(sourceSeen: seen)))
            }
            guard !changes.isEmpty else { return }
            try await applyChanges(changes, expecting: state, actionName: actionName, undoManager: undoManager)
        case (.image?, .picture(let file)):
            let wrote = try await replacePicture(
                fromURL: file, seen: seen, site: "refreshFromSource", actionName: actionName,
                undoManager: undoManager,
                again: { [weak undoManager] d, kept in
                    try await d.refreshFromSource(FigureSourceRead(source: read.source, content: .picture(kept)),
                                                  undoManager: undoManager)
                })
            if !wrote {
                try await keepThisCopy(currentHash: read.source.contentHash, actionName: actionName,
                                       undoManager: undoManager)
            }
        default:
            throw FigureEditInvalid(reason: "its source is no longer the kind of item this figure was made from")
        }
    }

    /// **Bring this figure back from Research** (spec §4.2 "Coming back",
    /// ruling P-7) — `ProjectStore.bringBack`'s op: a `figureResumed`, then
    /// `changes` (`FigureReturnDiff`'s, for a table whose copy changed), then,
    /// for a picture whose copy changed, the copy in place of its file and one
    /// `figureImageSet`.
    ///
    /// - **The resume comes first**: content ordered between the park and the
    ///   resume folds nothing (ruling P-5); `commit` mints every op after the
    ///   newest this host has folded, so a park minted ahead of this Mac's
    ///   clock still sorts before the resume, and each change after it.
    /// - **Signed by whoever brings it back** (this host's actor) and carrying
    ///   `SynthesisSource.broughtBackFromResearch`, every one.
    /// - **Refused unless the figure is parked and still `expecting`**, the
    ///   state the changes were made against: nothing is appended.
    /// - **Every change is checked to apply before anything is appended**
    ///   (`FigureReturnDiff.everyChangeApplies`). An append that still fails after the
    ///   resume parks the figure again exactly as it was — the changes that
    ///   landed stay, and count as written from at the retry
    ///   (`FigureReturnDiff.base`) — and throws `FigureBringBackIncomplete`.
    /// - The picture is replaced before anything is appended and put back if
    ///   the resume or its op fails.
    /// - Not registered for ⌘Z (ruling P-8): a return is undone by sending the
    ///   figure to Research again. The render follows once, at the end.
    func resumeFromResearch(
        changes: [FigureReturnDiff.Change], picture: (url: URL, hash: String)?, expecting: FigureState
    ) async throws {
        try await requireWritable("resumeFromResearch")
        guard state.parked != nil else {
            throw FigureEditInvalid(reason: "this figure is not in Research")
        }
        guard state == expecting else {
            throw FigureEditInvalid(reason: "the figure changed while it was being brought back")
        }
        let reason = Op.Provenance(synthesisSource: .broughtBackFromResearch)
        guard let parking = state.parked else { throw FigureEditInvalid(reason: "this figure is not in Research") }
        guard FigureReturnDiff.everyChangeApplies(changes, onto: state) else {
            throw FigureEditInvalid(reason: "the copy's changes don't fit the figure")
        }
        var newImage: FigureOpPayload?
        var putPictureBack: (() async -> Void)?
        if let picture {
            (newImage, putPictureBack) = try await placeReturningPicture(picture)
        }
        var applied = 0
        var resumed = false
        holdOpenCellNotes()
        defer { releaseOpenCellNotes() }
        do {
            // It names the park it resumes: a copy of an earlier park,
            // brought back after the figure was sent again, folds nothing.
            let resume = try await commit(
                .figureResumed, FigureOpPayload(parkedItemId: parking.itemId), provenance: reason, render: false)
            resumed = true
            // Each names its resume (`returnOf`, final review M-2): a return
            // whose resume another Mac's beat folds none of its ops.
            for change in changes {
                var payload = change.payload
                payload.returnOf = resume.opId
                try await commit(change.kind, payload, provenance: reason, render: false)
                applied += 1
            }
            if var newImage {
                newImage.returnOf = resume.opId
                try await commit(.figureImageSet, newImage, provenance: reason, render: false)
            }
        } catch {
            // The picture op is the last: unless it landed, the file goes back
            // to the picture the op log still names.
            if let newImage, state.image != newImage.image { await putPictureBack?() }
            guard resumed else {
                await documentStore?.figureHostAppended(figureId)
                throw error
            }
            // Part way: parked again exactly as it was, so the copy still
            // routes back here and a retry brings back what is left.
            var parkedAgain = true
            do {
                try await commit(.figureParked, FigureOpPayload(
                    parkedPath: parking.path, parkedHash: parking.hash, parkedItemId: parking.itemId,
                    parkedFrontier: parking.frontier), render: false)
            } catch {
                parkedAgain = false
                documentLog.error(
                    "figure \(self.figureId, privacy: .public): a return stopped part way and could not be parked again: \(error.localizedDescription, privacy: .public)")
            }
            await documentStore?.figureHostAppended(figureId)
            throw FigureBringBackIncomplete(
                applied: applied, of: changes.count + (newImage == nil ? 0 : 1), parkedAgain: parkedAgain)
        }
        await documentStore?.figureHostAppended(figureId)
    }

    // MARK: - Checkpoint restore (report plan 6c Task 2, rulings Q-1, Q-2)

    /// **Wind this figure back to a checkpoint** — to the figure at its op
    /// `pointer`, as ordinary figure ops stamped `sourceCheckpoint`, behind
    /// this figure's door; the notes it would strand answered with it
    /// (RULING-28). The restore is `FigureCheckpointRestore.run`'s.
    func restoreToCheckpoint(
        _ checkpointId: String, through pointer: String,
        pictureHashes: FigurePictureHashes = FigurePictureHashes()
    ) async throws -> FigureRestoreOutcome {
        try await checkpointRestore.run(checkpointId, through: pointer, pictureHashes: pictureHashes)
    }

    /// What `restoreToCheckpoint(_:through:)` would do to this figure's notes,
    /// writing nothing. Nil where the restore would skip the figure, refuse it,
    /// or throw before its first op. RULING-28's BEFORE half: the revert
    /// sheet counts it, from the preparation the restore itself runs
    /// (`FigureCheckpointRestore.notesPreview`).
    func restoreNotesPreview(_ checkpointId: String, through pointer: String) async -> FigureRestoreNotes? {
        await checkpointRestore.notesPreview(checkpointId, through: pointer)
    }

    /// **The notes the last `restoreToCheckpoint` answered** (RULING-28's
    /// AFTER half), by id — what the restore sheet names beside its outcome.
    var lastRestoreNotes: FigureRestoreNotes { checkpointRestore.lastNotes }

    /// Test seam: runs in `restoreToCheckpoint` between one landed op and the
    /// next (a cell change, a note line or the picture) — where another
    /// device's reload is put. Nil in production.
    static var betweenRestoreOpsForTesting: (@MainActor (FigureDocument) async -> Void)? {
        get { FigureCheckpointRestore.betweenOpsForTesting }
        set { FigureCheckpointRestore.betweenOpsForTesting = newValue }
    }

    /// A returning picture's copy in place of this figure's file, kept name
    /// and all, and its `figureImageSet` payload — with how to put the old
    /// picture back. Through the window's coordinated door.
    func placeReturningPicture(
        _ picture: (url: URL, hash: String)
    ) async throws -> (FigureOpPayload, () async -> Void) {
        guard state.kind == .image, let prior = state.image else {
            throw FigureEditInvalid(reason: "this figure has no picture to bring back over")
        }
        guard let documentStore else {
            throw FigureEditInvalid(reason: "a picture is brought back only in a window that holds the figure")
        }
        let current = (prior.filename as NSString).pathExtension.lowercased()
        let ext = picture.url.pathExtension.lowercased()
        guard Self.sameImageFormat(current, ext) else {
            throw FigureEditInvalid(
                reason: "this figure's picture is a .\(current) file; a .\(ext) picture can't replace it")
        }
        let destination: URL
        do {
            destination = try SafeRelativePath.resolveFile(
                named: prior.filename, in: ProjectStore.figuresFolder, under: projectURL)
        } catch {
            throw FigureEditInvalid(reason: "this figure's file name is not a file in figures/")
        }
        let kept = try? keepForUndo(destination, hash: prior.contentHash)
        try await documentStore.replaceFigureImage(at: destination, withCopyOf: picture.url)
        let figureId = self.figureId
        return (
            FigureOpPayload(image: FigureImageRef(filename: prior.filename, contentHash: picture.hash),
                            priorImage: prior),
            { [weak documentStore] in
                guard let kept, let documentStore else { return }
                do { try await documentStore.replaceFigureImage(at: destination, withCopyOf: kept) } catch {
                    documentLog.error(
                        "figure \(figureId, privacy: .public): the picture could not be put back after a failed return: \(error.localizedDescription, privacy: .public)")
                }
            })
    }

    /// `jpg` and `jpeg` are one format; every other extension is its own.
    static func sameImageFormat(_ a: String, _ b: String) -> Bool {
        let jpeg: Set<String> = ["jpg", "jpeg"]
        return a == b || (jpeg.contains(a) && jpeg.contains(b))
    }

    /// A copy of `file` in `imageUndoFolder`, named by its hash; the copy
    /// already there when the same picture was kept before.
    private func keepForUndo(_ file: URL, hash: String) throws -> URL {
        let fm = FileManager.default
        let folder: URL
        if let imageUndoFolder {
            folder = imageUndoFolder
        } else {
            folder = fm.temporaryDirectory.appendingPathComponent(
                "maugham-figure-undo-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            imageUndoFolder = folder
        }
        let kept = folder.appendingPathComponent(hash).appendingPathExtension(file.pathExtension)
        if !fm.fileExists(atPath: kept.path) { try fm.copyItem(at: file, to: kept) }
        return kept
    }

    // MARK: - Undo

    /// Why an undo or redo did not happen — said, never swallowed.
    enum FigureUndoDecline: Equatable {
        /// What the op wrote has changed since (here or on another device).
        case drifted
        /// This Mac may no longer change this figure.
        case notPermitted
        /// The picture an undo would put back is no longer kept.
        case pictureNotKept
        /// The undo or redo could not be written to the figure's history.
        case notRecorded
        /// The redo no longer fits the figure (`FigureEditInvalid`'s reason:
        /// a row or column gone, a picture no longer kept) — said as that,
        /// never as a failed save (residual N-4).
        case cannotRedo(String)
        /// The figure is parked in Research (ruling P-5); its notice.
        case parked(FigureKind?)
        /// A grid visit holds an op with no inverse (`FigureVisit.reason`).
        case visitHasNoUndo
        /// What a whole visit touched has changed since — by this Mac's own
        /// figure window, an undo, a restore, or another device: neutral,
        /// because the visit's undo cannot tell which (final review I4).
        case visitChanged(redo: Bool)
        /// A settling ⌘Z reopened the note, then could not put back the
        /// answer it displaced: the note is back but open.
        case notePutBack

        /// Why a drifted undo or redo declines — neutral, as the visit's is
        /// (final re-review N2): the change since may be this Mac's own (its
        /// figure window, another undo, a restore) as well as another device's.
        static let changedSince = "it has changed since"

        var sentence: String {
            switch self {
            case .drifted:
                "Couldn't undo the change to the figure — \(Self.changedSince)."
            case .notPermitted:
                "Couldn't change the table — this Mac can no longer change this figure."
            case .pictureNotKept:
                "Couldn't put the picture back — the one it replaced is no longer kept."
            case .notRecorded:
                "Couldn't change the figure — the change could not be saved."
            case .cannotRedo(let reason):
                "Couldn't redo the change to the figure — \(reason)."
            case .parked(let kind):
                FigureParkedRefused.notice(for: kind)
            case .visitHasNoUndo:
                FigureVisit.noUndoSentence
            case .visitChanged(let redo):
                FigureVisit.changedSentence(redo: redo)
            case .notePutBack:
                "Couldn't put the note's earlier answer back — the note is back but open."
            }
        }
    }

    func decline(_ why: FigureUndoDecline) {
        documentLog.error("figure undo declined on \(self.figureId, privacy: .public): \(String(describing: why), privacy: .public)")
        MaughamEvent.postNotice(why.sentence, projectURL: projectURL)
    }

    /// A redo re-enters the forward mutator; a refusal there is said as one,
    /// and an edit that no longer fits as that — only a failed write is
    /// "could not be saved".
    func redoing(_ body: () async throws -> Void) async {
        do { try await body() } catch is FigureEditRefused {
            decline(.notPermitted)
        } catch let note as FigureNoteError {
            decline(note == .notPermitted ? .notPermitted : .cannotRedo(note.reason))
        } catch let parked as FigureParkedRefused {
            decline(.parked(parked.kind))
        } catch let invalid as FigureEditInvalid {
            decline(.cannotRedo(invalid.reason))
        } catch {
            documentLog.error("figure redo failed on \(self.figureId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            decline(.notRecorded)
        }
    }

    /// **The one ⌘Z registration for a figure op** — the mechanism
    /// `OpKindUndoExhaustivenessTests` names. The inverse is
    /// `FigureInverse.inverse` of the forward op's payload — a delete's is a
    /// revive carrying the slice it took; where it answers nil (a first
    /// image, a delete that recorded no slice) nothing is registered.
    /// `alongside` makes it one visit (`FigureInverse.compensating`, all or
    /// nothing): a formula's entry pins with its cell edit, a pin refresh's
    /// sets. The undo:
    /// 1. **the door** — this Mac must still be allowed to change the figure
    ///    (the window's posture, yields included);
    /// 2. **drift guard** — `stillAsWritten` must hold (the cell still holds
    ///    the op's `next`, the row is still where the move put it, …), or it
    ///    declines rather than clobber another device's write;
    /// 3. `restoring`, where the op's content lives outside the stream (an
    ///    image's file): put back first, and a failure there appends nothing;
    /// 4. appends the compensating op, registering nothing further (the
    ///    registrar has already put `redo` on the redo stack). A failed append
    ///    runs `unrestoring` (the file back to what the op log names) and
    ///    says so (`.notRecorded`).
    ///
    /// `inversesAtUndo`, where given, replaces the payload's inverses with
    /// ones computed at undo time, after the guard (a row or column delete's
    /// revive carries the merged stream's slice, decision D7); nil from it
    /// declines as drifted.
    func registerFigureUndo(
        _ undoManager: UndoManager?, actionName: String, forward: Op, alongside: [Op] = [],
        stillAsWritten: @escaping @MainActor (FigureDocument) -> Bool,
        restoring: (@MainActor (FigureDocument) async throws -> Void)? = nil,
        unrestoring: (@MainActor (FigureDocument) async throws -> Void)? = nil,
        inversesAtUndo: (@MainActor (FigureDocument) -> [FigureReturnDiff.Change]?)? = nil,
        redo: @escaping @MainActor (FigureDocument) async -> Void
    ) {
        // An accept carries its note's id beside the payload, so its inverse
        // reopens the note as it puts the cell back (report plan 9c-1); an
        // accept that wrote no cell (ruling R-B) is its note's status-only
        // line, whose inverse reopens the note alone.
        let recorded = ([forward] + alongside).compactMap { op -> (FigureReturnDiff.Change, String)? in
            let note = op.provenance?.sourceAnnotationId
            guard let payload = op.figure else {
                guard op.kind == .claudeAccept, let note else { return nil }
                return (.statusOnly(op.kind, annotationId: note), op.opId)
            }
            return (FigureReturnDiff.Change(kind: op.kind, payload: payload, sourceAnnotationId: note), op.opId)
        }
        let visit = recorded.map(\.0)
        // A write handed the open visit's manager joins the visit — before
        // the guard, so one with no inverse is in it and says so at its end.
        if isVisitManager(undoManager) {
            visitRecord?.append(contentsOf: visit)
            visitOpIds.append(contentsOf: recorded.map { Optional($0.1) })
        }
        let inverses = FigureInverse.compensating(visit)
        guard visit.count == alongside.count + 1, !inverses.isEmpty else { return }
        OpUndoRegistrar.register(
            undoManager, actionName: actionName, target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { [weak undoManager] d in
                await d.appendCompensation(
                    inverses, stillAsWritten: stillAsWritten, restoring: restoring, unrestoring: unrestoring,
                    recordingFor: undoManager, resolving: inversesAtUndo)
            },
            redo: redo)
    }

    /// **The inner path of every figure ⌘Z** (`registerFigureUndo`'s undo,
    /// and `undoVisit`/`redoVisit`): the door, parked, the drift guard,
    /// `restoring`, then `ops` appended with one render after the last.
    /// Answers whether they landed; every refusal is said (`decline`). An
    /// undo on the open visit's manager (`recordingFor`) joins the visit.
    @discardableResult
    private func appendCompensation(
        _ ops: [FigureReturnDiff.Change],
        stillAsWritten: @MainActor (FigureDocument) -> Bool,
        restoring: (@MainActor (FigureDocument) async throws -> Void)? = nil,
        unrestoring: (@MainActor (FigureDocument) async throws -> Void)? = nil,
        recordingFor manager: UndoManager? = nil,
        drifted: FigureUndoDecline = .drifted,
        resolving: (@MainActor (FigureDocument) -> [FigureReturnDiff.Change]?)? = nil,
        committed: (@MainActor (FigureDocument, Int, Op) -> Void)? = nil
    ) async -> Bool {
        guard !isClosed else { return false }
        guard await mayEditHere() else { decline(.notPermitted); return false }
        // A compensation that reopens or re-accepts a note answers it too:
        // the disposition door the forward accept asked.
        if ops.contains(where: { $0.sourceAnnotationId != nil }), await !mayHere(.acceptOrReject) {
            decline(.notPermitted); return false
        }
        // After the door's await, so nothing lands between the check
        // and the append. A parked figure folds nothing (ruling P-5).
        guard state.parked == nil else { decline(.parked(state.kind)); return false }
        guard stillAsWritten(self) else { decline(drifted); return false }
        var ops = ops
        if let resolving {
            guard let resolved = resolving(self) else { decline(drifted); return false }
            ops = resolved
        }
        do { try await restoring?(self) } catch {
            documentLog.error("figure undo could not restore \(self.figureId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            decline(.pictureNotKept)
            return false
        }
        holdOpenCellNotes()
        defer { releaseOpenCellNotes() }
        do {
            // A visit renders once, after its last inverse — none when every
            // op is a note's status-only line, which writes no cell and is
            // appended with no payload. An accept or its revert is stamped
            // with the note it answers, and the notes are announced once
            // after the run.
            let renders = ops.contains { !$0.isStatusOnly }
            for (i, change) in ops.enumerated() {
                let op = try await commit(
                    change.kind, change.isStatusOnly ? nil : change.payload, provenance: noteProvenance(change),
                    render: renders && i == ops.count - 1)
                if isVisitManager(manager) {
                    visitRecord?.append(change)
                    visitOpIds.append(op.opId)
                }
                committed?(self, i, op)
            }
            if ops.contains(where: { $0.sourceAnnotationId != nil }) {
                MaughamEvent.postAnnotationsChanged(docId: figureId, projectURL: projectURL)
            }
            return true
        } catch {
            if ops.count > 1 { await documentStore?.figureHostAppended(figureId) }
            documentLog.error("figure undo append failed on \(self.figureId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            // What `restoring` put back goes back to what the op
            // log still names, so the file and the history agree.
            do { try await unrestoring?(self) } catch {
                documentLog.error("figure undo could not re-place \(self.figureId, privacy: .public) after a failed append: \(error.localizedDescription, privacy: .public)")
            }
            // Said, not only logged: the ⌘Z was consumed and the
            // figure is as it was.
            decline(.notRecorded)
            return false
        }
    }

    // MARK: - Grid visits (report plan 7d Task 5)

    /// **Start recording a grid visit** of the grid's own writes: every op a
    /// verb handed `undoManager` writes (forward edits, batches, sorts, a
    /// redo re-entering its verb) and every undo that manager runs joins the
    /// visit, until `endVisit`. Any other writer — a checkpoint restore, a
    /// return, another undo manager, another device — is not recorded: where
    /// it touches what the visit wrote, the visit's undo declines as drifted.
    /// Visits don't nest: a begin while one is open keeps the open one and
    /// answers false — the caller does not own a visit, and must neither
    /// count on its writes being recorded nor end the open one (final review
    /// I1: two grids on one host).
    @discardableResult
    func beginVisit(undoManager: UndoManager) -> Bool {
        guard visitRecord == nil else {
            documentLog.error("figure \(self.figureId, privacy: .public): a visit began while one was open; the open one goes on")
            return false
        }
        visitRecord = []
        visitOpIds = []
        visitManager = undoManager
        return true
    }

    /// **Stop recording**: the visit, or nil when it recorded nothing. A
    /// visit holding an op with no inverse comes back with `isUndoable`
    /// false and its `reason`, never dropped.
    func endVisit() -> FigureVisit? {
        defer { visitRecord = nil; visitOpIds = []; visitManager = nil }
        guard let ops = visitRecord, !ops.isEmpty else { return nil }
        return FigureVisit(ops: ops, opIds: visitOpIds)
    }

    /// **Stop recording the visit `manager` owns**: as `endVisit()`, but
    /// only when the open visit is `manager`'s — a grid that did not begin
    /// the open visit never ends it (nil, the visit going on).
    func endVisit(ownedBy manager: UndoManager) -> FigureVisit? {
        guard visitRecord != nil, visitManager === manager else { return nil }
        return endVisit()
    }

    /// The open visit has recorded a write (the fold's step is owed one).
    var visitHasRecorded: Bool { !(visitRecord?.isEmpty ?? true) }

    private func isVisitManager(_ manager: UndoManager?) -> Bool {
        guard let manager, visitRecord != nil, let visitManager else { return false }
        return manager === visitManager
    }

    /// **Take a whole visit back** as one step: its compensation appended
    /// through the inner path of every figure ⌘Z (one render), declined
    /// whole — and said — once anything it touched changed since (R7d-10).
    @discardableResult
    func undoVisit(_ visit: FigureVisit) async -> Bool {
        guard visit.isUndoable else { decline(.visitHasNoUndo); return false }
        return await appendCompensation(visit.undo,
                                 stillAsWritten: { d in
                                     guard let undo = d.visitUndoAtUndoTime(visit) else { return false }
                                     return FigureReturnDiff.applied(
                                         undo, onto: d.state, noteCells: d.noteCells(for: undo)) != nil
                                         && d.notesStillAnswer(undo)
                                 },
                                 drifted: .visitChanged(redo: false),
                                 resolving: { d in d.visitUndoAtUndoTime(visit, recording: true) })
    }

    /// **A visit's undo with each delete's revive carrying the merged
    /// stream's slice at that delete** (`sliceAtDelete`, D7), as the delete's
    /// own ⌘Z does; nil when one cannot be read. With `recording`, what each
    /// revive puts back is kept for the redo's check.
    private func visitUndoAtUndoTime(_ visit: FigureVisit, recording: Bool = false) -> [FigureReturnDiff.Change]? {
        var undo = visit.undo
        for i in undo.indices {
            switch undo[i].payload.structure {
            case .reviveRow?, .reviveColumn?: break
            default: continue
            }
            // `undo[i]` inverts `ops[n - 1 - i]`: the delete it revives.
            let forward = visit.ops.count - 1 - i
            // The delete now in effect: the visit's own, or its redo's latest.
            guard visit.opIds.indices.contains(forward), let deleteId = visit.opIds[forward],
                  let merged = FigureState.sliceAtDelete(visitLatestDelete[deleteId] ?? deleteId, in: _ops)
            else { return nil }
            var payload = undo[i].payload
            payload.removed = merged
            undo[i] = .init(kind: undo[i].kind, payload: payload, sourceAnnotationId: undo[i].sourceAnnotationId)
            if recording { visitPutBack[deleteId] = merged }
        }
        return undo
    }

    /// **A visit's redo with each delete again naming exactly what the undo
    /// put back** (D7): `FigureReturnDiff.applied` then declines it unless
    /// the row or column holds just that. Nil when the undo put nothing back.
    private func visitRedoAtRedoTime(_ visit: FigureVisit) -> [FigureReturnDiff.Change]? {
        var redo = visit.redo
        for j in redo.indices {
            // `redo[j]` writes `ops[j]` again.
            guard visit.ops[j].kind == .figureStructure else { continue }
            switch visit.ops[j].payload.structure {
            case .deleteRow?, .deleteColumn?: break
            default: continue
            }
            guard visit.opIds.indices.contains(j), let deleteId = visit.opIds[j],
                  let putBack = visitPutBack[deleteId] else { return nil }
            var payload = redo[j].payload
            payload.removed = putBack
            redo[j] = .init(kind: redo[j].kind, payload: payload, sourceAnnotationId: redo[j].sourceAnnotationId)
        }
        return redo
    }

    /// **Put an undone visit back**, the same ids again (an insert's row
    /// revives); declined whole once what the undo wrote changed since, said
    /// as a redo ("Couldn't redo …").
    @discardableResult
    func redoVisit(_ visit: FigureVisit) async -> Bool {
        guard visit.isUndoable else { decline(.visitHasNoUndo); return false }
        return await appendCompensation(visit.redo,
                                 stillAsWritten: { d in
                                     guard let redo = d.visitRedoAtRedoTime(visit) else { return false }
                                     return FigureReturnDiff.applied(
                                         redo, onto: d.state, noteCells: d.noteCells(for: redo)) != nil
                                         && d.notesStillAnswer(redo)
                                 },
                                 drifted: .visitChanged(redo: true),
                                 resolving: { d in d.visitRedoAtRedoTime(visit) },
                                 committed: { d, j, op in
                                     // `redo[j]` re-writes `ops[j]`: a delete's next undo reads this one.
                                     switch visit.ops[j].payload.structure {
                                     case .deleteRow?, .deleteColumn?:
                                         if visit.opIds.indices.contains(j), let original = visit.opIds[j] {
                                             d.visitLatestDelete[original] = op.opId
                                         }
                                     default: break
                                     }
                                 })
    }

    /// Await the last undo/redo's async hop — a test's wait, and what the
    /// grid awaits before it plans a batch against `state` (plan 7d Task 3).
    func awaitPendingUndoWork() async {
        await _lastUndoWorkTask?.value
    }

    // MARK: - Writing

    /// Fold the op into `state` first (so a second press in the same turn
    /// reads the new state), then append; a failed append takes it back out.
    /// The op's id sorts strictly after the newest op this host has folded, and
    /// after `after`, even when this Mac's clock is behind the device that
    /// wrote it (`ULID.generate(atMillis:)`).
    ///
    /// `provenance` rides the op (a return's reason, ruling P-7). With
    /// `render: false` the caller renders once itself, after a run of ops.
    ///
    /// `payload` is nil only for a note's status-only line (`commitNoteOp`):
    /// what folds onto the table (`FigureOpPayload.folds`) is folded, and a
    /// note's other lines ride the stream for the annotation layer.
    @discardableResult
    func commit(
        _ kind: OpKind, _ payload: FigureOpPayload?, after floor: String? = nil,
        provenance: Op.Provenance? = nil, render: Bool = true
    ) async throws -> Op {
        guard !isClosed else { throw DocumentNotWritableError(site: "commit") }
        var opId = ULID.generate()
        // After the newest op this host has folded, and after `floor`: a
        // device whose clock ran ahead never puts this Mac's next edit behind
        // what it already shows.
        let floor = max(floor ?? "", newestOpId ?? "")
        if !floor.isEmpty, opId <= floor, let millis = ULID.timestampMillis(of: floor) {
            opId = ULID.generate(atMillis: millis + 1)
        }
        let op = Op(
            opId: opId, docId: figureId, at: Date(), device: device,
            session: session, kind: kind, changes: [], provenance: provenance, figure: payload)
        _ops.append(op)
        streams[device, default: []].append(op.opId)
        newestOpId = op.opId
        unconfirmedLocalOpIds.insert(op.opId)
        let shapeBefore = TableShape(state.table)
        if FigureOpPayload.folds(op) { FigureDeriver.fold(op, into: &state) }
        openCellNotesMayHaveMoved(by: op, shapeBefore: shapeBefore)
        do {
            try Self.beforeCommitAppendForTesting?(op)
            try await opStore.append(op)
            // Only while unconfirmed: a read that already contained it has
            // forgotten it, and must not leave this id behind.
            if unconfirmedLocalOpIds.contains(op.opId) { appendedLocalOpIds.insert(op.opId) }
        } catch {
            unconfirmedLocalOpIds.remove(op.opId)
            _ops.removeAll { $0.opId == op.opId }
            streams[device]?.removeAll { $0 == op.opId }
            let shapeBefore = TableShape(state.table)
            state = Self.derive(_ops)
            openCellNotesMayHaveMoved(by: op, shapeBefore: shapeBefore)
            throw error
        }
        // The render follows every op this host appends (report plan 6a
        // Task 7): `figures/<name>.csv` and every table reading this one.
        // Windowless, there is no coordinated door to write through.
        if render { await documentStore?.figureHostAppended(figureId) }
        return op
    }

    /// **Append another actor's note creation and adopt it into this host
    /// without a reload** (hardening 11-11 W6) — what `DocumentStore.
    /// addFigureAnnotation` does for an MCP note on a figure this window holds.
    /// The op is already built and signed by the device it names (the
    /// assistant's), so it is appended as it stands; the host folds nothing onto
    /// the table (a creation never folds, `FigureOpPayload.folds`), carries it
    /// in `_ops` and `streams` and rebuilds `openCellNotes`, and treats it as
    /// unconfirmed until a read sees it, as `commit` does.
    ///
    /// **It does not bump `reloadGeneration`**: a restore in flight worked out
    /// its plan against the fold, and a note changes no cell, so the plan is
    /// still right; the restore's generation check stays exactly as strict for
    /// a real reload. Refuses an op for another figure, one that is not a
    /// note's creation, and one that would fold (MCP writes no cell).
    func adoptNoteCreation(_ op: Op) async throws {
        guard !isClosed else { throw DocumentNotWritableError(site: "adoptNoteCreation") }
        // Checked here, not trusted from the one caller: the op is appended
        // as it stands, so it must be a note's creation on THIS figure.
        guard op.docId == figureId, DocumentStore.figureNoteCreationKinds.contains(op.kind) else {
            throw FigureEditInvalid(reason: "only a note's creation on this figure is adopted")
        }
        guard !FigureOpPayload.folds(op) else {
            throw FigureEditInvalid(reason: "a note's creation writes no cell")
        }
        let at = _ops.firstIndex { $0.opId > op.opId } ?? _ops.endIndex
        _ops.insert(op, at: at)
        streams[op.device, default: []].append(op.opId)
        newestOpId = max(newestOpId ?? "", op.opId)
        unconfirmedLocalOpIds.insert(op.opId)
        rebuildOpenCellNotes()
        do {
            try await opStore.append(op)
            if unconfirmedLocalOpIds.contains(op.opId) { appendedLocalOpIds.insert(op.opId) }
        } catch {
            unconfirmedLocalOpIds.remove(op.opId)
            _ops.removeAll { $0.opId == op.opId }
            streams[op.device]?.removeAll { $0 == op.opId }
            rebuildOpenCellNotes()
            throw error
        }
    }

    // MARK: - Open cell notes (report plan 9c-2)

    /// The rows and columns in order: what a note's top-left cell is
    /// counted against. A cell's value moving leaves it as it was.
    private struct TableShape: Equatable {
        let rows: [RowID]
        let columns: [ColumnID]
        init(_ table: FigureTable) { rows = table.rows; columns = table.columns }
    }

    /// **`openCellNotes` rebuilt from the stream** — one projection
    /// (`annotations()`) against the table this host shows. Assigned only
    /// when it differs, so an observer hears a real change only; and then
    /// the window's cards refill (a card reads an open host's notes first).
    private func rebuildOpenCellNotes() {
        openCellNotesRebuildCount += 1
        let notes = annotations()
        hasOpenAnchoredNotes = notes.contains { $0.status == .open && $0.figureAnchor != nil }
        let next = FigureCellNotes(notes: notes, table: state.table)
        guard next != openCellNotes else { return }
        openCellNotes = next
        documentStore?.invalidateFigureCards()
    }

    /// **After `op` folded (or was taken back out)**: a note's line always
    /// rebuilds, at once — inside a run too, so an answer given during a long
    /// restore or batch takes its dot away now (note lines are rare); a
    /// structure edit only while an open note is anchored, and only when the
    /// rows or columns moved (an insert, a delete, a move, a sort's step),
    /// waiting inside a run for the run's end. A cell edit never rebuilds.
    private func openCellNotesMayHaveMoved(by op: Op, shapeBefore: TableShape) {
        if FigureNoteLifecycle.kinds.contains(op.kind) {
            rebuildOpenCellNotes()
            return
        }
        guard hasOpenAnchoredNotes, TableShape(state.table) != shapeBefore else { return }
        if openCellNotesHeld > 0 {
            openCellNotesOwed = true
        } else {
            rebuildOpenCellNotes()
        }
    }

    /// A run of ops begins: `openCellNotes` is rebuilt once, at its end
    /// (`releaseOpenCellNotes`), however many of its ops move it.
    func holdOpenCellNotes() { openCellNotesHeld += 1 }

    func releaseOpenCellNotes() {
        openCellNotesHeld -= 1
        guard openCellNotesHeld == 0, openCellNotesOwed else { return }
        openCellNotesOwed = false
        rebuildOpenCellNotes()
    }

    // MARK: - A note's lines (report plan 9c-1)

    /// **Append a note's lifecycle line** as `FigureAnnotationOps` built it,
    /// through `commit` — minted after the newest op folded here, folded
    /// when it writes a cell (an accept), rolled back when the append fails.
    /// Only a disposition verb behind `requireNoteDisposition` calls it; a
    /// kind that is not a note's lifecycle is refused.
    @discardableResult
    func commitNoteOp(_ built: Op, render: Bool) async throws -> Op {
        guard FigureNoteLifecycle.kinds.contains(built.kind), built.provenance?.sourceAnnotationId != nil else {
            throw FigureEditInvalid(reason: "a \(built.kind.rawValue) line is not a note's disposition")
        }
        return try await commit(built.kind, built.figure, provenance: built.provenance, render: render)
    }

    /// Who is writing a note's line here: this host's device and session.
    var noteStamp: FigureAnnotationOps.Stamp {
        FigureAnnotationOps.Stamp(figureId: figureId, device: device, session: session)
    }

    /// The provenance a compensation re-minting an accept or its revert
    /// carries: the note it answers. Nil for every figure kind.
    private func noteProvenance(_ change: FigureReturnDiff.Change) -> Op.Provenance? {
        change.sourceAnnotationId.map {
            FigureAnnotationOps.lifecycleProvenance(annotationId: $0, stamp: noteStamp)
        }
    }

    /// **Where each note a status-only line in `changes` answers stands**:
    /// its anchor cell and suggested content, for `FigureReturnDiff.applied`
    /// to ask in order — so a visit's undo or redo of an accept that wrote no
    /// cell checks the cell as the direct ⌘Z and ⇧⌘Z do. A note that is not
    /// a one-cell suggestion (or is withdrawn) is left out, and its line is
    /// refused.
    func noteCells(for changes: [FigureReturnDiff.Change]) -> [String: FigureReturnDiff.NoteCell] {
        let named = Set(changes.filter(\.isStatusOnly).compactMap(\.sourceAnnotationId))
        guard !named.isEmpty else { return [:] }
        var out: [String: FigureReturnDiff.NoteCell] = [:]
        for note in annotations() where named.contains(note.id) {
            out[note.id] = FigureReturnDiff.NoteCell(suggestion: note)
        }
        return out
    }

    /// **Would each note `changes` answers move as they say?** Walked in
    /// order over the notes as they stand: a revert needs its note accepted
    /// (and leaves it open), an accept needs it open (and leaves it
    /// accepted). A visit's undo or redo that would reopen a note someone
    /// has rejected since — or accept one settled since — declines whole.
    func notesStillAnswer(_ changes: [FigureReturnDiff.Change]) -> Bool {
        let named = changes.filter { $0.sourceAnnotationId != nil }
        guard !named.isEmpty else { return true }
        var status = Dictionary(
            annotations().map { ($0.id, $0.status) }, uniquingKeysWith: { a, _ in a })
        for change in named {
            guard let id = change.sourceAnnotationId else { continue }
            switch change.kind {
            case .claudeAcceptRevert:
                guard status[id] == .accepted else { return false }
                status[id] = .open
            case .claudeAccept:
                guard status[id] == .open else { return false }
                status[id] = .accepted
            default:
                return false
            }
        }
        return true
    }

    // MARK: - Reading the table

    func requireTable() throws {
        guard state.kind == .table else {
            throw FigureEditInvalid(reason: "this figure is not a table")
        }
    }

    func isLive(_ key: CellKey) -> Bool {
        state.table.rowIndex(of: key.row) != nil && state.table.columnIndex(of: key.column) != nil
    }

    /// **May an insert's undo take this row back?** (ruling R-6a-13) Only
    /// while it is live, holds no cell and no pin: the inverse is a delete
    /// with an empty slice, so its redo would bring the row back empty — a row
    /// another device has typed into since is left standing (Review Focus 5).
    func rowIsUntouched(_ id: RowID) -> Bool {
        state.table.rowIndex(of: id) != nil
            && !state.table.cells.keys.contains { $0.row == id }
            && !state.pins.keys.contains { $0.row == id }
    }

    /// The column's twin of `rowIsUntouched`; a width set on it counts too.
    func columnIsUntouched(_ id: ColumnID) -> Bool {
        state.table.columnIndex(of: id) != nil
            && state.table.columnWidths[id] == nil
            && !state.table.cells.keys.contains { $0.column == id }
            && !state.pins.keys.contains { $0.column == id }
    }

    /// Is `id` a tombstone — held once, deleted now? What a revive needs.
    func rowIsDeleted(_ id: RowID) -> Bool {
        state.table.rowSlotIndex(of: id) != nil && state.table.rowIndex(of: id) == nil
    }

    func columnIsDeleted(_ id: ColumnID) -> Bool {
        state.table.columnSlotIndex(of: id) != nil && state.table.columnIndex(of: id) == nil
    }

    /// Every row and column id this table has ever held, tombstones too: a
    /// fresh id must not collide with a deleted one.
    private var usedIDs: Set<String> {
        Set(state.table.rowSlots.map(\.id.raw)).union(state.table.columnSlots.map(\.id.raw))
    }

    /// The slot just before `id` (`.some(nil)` = it is first), or nil when
    /// `id` has no slot — what a move's `priorAfter` records.
    private func rowPredecessor(_ id: RowID) -> RowID?? {
        guard let i = state.table.rowSlotIndex(of: id) else { return nil }
        return .some(i == 0 ? nil : state.table.rowSlots[i - 1].id)
    }

    private func columnPredecessor(_ id: ColumnID) -> ColumnID?? {
        guard let i = state.table.columnSlotIndex(of: id) else { return nil }
        return .some(i == 0 ? nil : state.table.columnSlots[i - 1].id)
    }
}

/// **What a row or column delete's ⌘Z put back** (decision D7): the merged
/// stream's slice, known only at undo time, which the redo then checks the
/// row or column still holds exactly.
@MainActor
private final class PutBackSlice {
    var slice: FigureRemovedSlice?
}
