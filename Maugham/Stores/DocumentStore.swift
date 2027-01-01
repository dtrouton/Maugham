import Foundation
import MaughamCore
import AppKit
import os

// Subsystem from the running bundle id so dev/stable logs separate without
// hardcoding "com.maugham" (tripwire 13 spirit).
private let documentStoreLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "DocumentStore")

/// Project-scoped store that owns the NSFilePresenter, the registry of
/// per-document `Document` actors, session tracking, UI state, manifest IO,
/// and rename/copy/move file orchestration. The op-log, autosave, conflict
/// detection, and burst scheduling all live on `Document` (Stage 3 of the
/// document-first-class refactor); DocumentStore routes external presenter
/// callbacks to the matching Document via the registry.
@MainActor
@Observable
public final class DocumentStore {

    public let projectURL: URL

    /// Loaded from `.maugham/ui-state.json` on open; nil-defaulted if absent.
    public private(set) var uiState: UIState

    internal var presenter: NSFilePresenter? { return _presenter }
    private var _presenter: ProjectFolderPresenter?

    /// The capture inbox for this project window (MaughamPhone sync target).
    /// Lazily created on first access; the InboxPane reads `entries`, the
    /// `.inbox` presenter arm refreshes it, and (Phase C) the transcription
    /// worker writes Whisper results back. MainActor-isolated because InboxStore
    /// is `@MainActor @Observable`.
    @MainActor private var _inboxStore: InboxStore?
    @MainActor var inboxStore: InboxStore {
        if let s = _inboxStore { return s }
        // **Built off the same identity source the document loads use**
        // (`Document.loadIdentities`, `Document.registryCacheForTesting`)
        // rather than `InboxStore`'s own `.current` defaults. In production
        // the two are the same quartet and the same shared cache, so nothing
        // moves; what it buys is that a store opened on a temp project cannot
        // judge its CAPTURES by one set of keys and its CHAPTERS by another —
        // which is a store whose `heldLinesByDevice` answers about two
        // different books.
        let s = InboxStore(
            projectURL: projectURL,
            deviceId: Document.loadIdentities.author.deviceId,
            identity: Document.loadIdentities.author,
            identities: Document.loadIdentities,
            cache: Document.registryCacheForTesting)
        _inboxStore = s
        return s
    }

    @MainActor private var _transcriptionWorker: InboxTranscriptionWorker?
    @MainActor var transcriptionWorker: InboxTranscriptionWorker {
        if let w = _transcriptionWorker { return w }
        let w = InboxTranscriptionWorker(
            inboxStore: inboxStore,
            transcriber: Self.makeTranscriber())
        _transcriptionWorker = w
        return w
    }

    /// Re-arm an inbox audio entry for transcription and kick the worker. Resets
    /// the entry to `.onDeviceDraft` (clearing any failure error) and pokes the
    /// worker, which reads the current Settings model fresh — so this is also the
    /// "I switched to a better model, redo this clip" path. Backs the InboxPane
    /// "Transcribe Again" gesture.
    @MainActor
    func retranscribe(_ entry: InboxEntry) async {
        await inboxStore.requestRetranscription(id: entry.id)
        transcriptionWorker.onInboxChanged()
    }

    /// Production transcriber. Returns a WhisperKitTranscriber on Apple Silicon;
    /// nil on Intel so the worker stays inert there. Fully testable via injection.
    @MainActor private static func makeTranscriber() -> Transcriber? {
        #if arch(arm64)
        return WhisperKitTranscriber()
        #else
        return nil
        #endif
    }

    private var uiStateScheduler: DebounceScheduler<UIState>!

    /// Content-signature echo of the manifest bytes we last wrote (or loaded at
    /// open). Mirrors `Document.lastDiskEcho` for the project manifest: lets
    /// `handleManifestChanged` distinguish our own coordinated `writeManifest`
    /// (echo → no archive) from a genuine external change (content differs →
    /// archive). See `ManifestEcho` + findings 1.2 / O2.
    private var lastWrittenManifest: ManifestEcho?

    /// **The closed documents' held lines** (signed op log P3 plan 3, carry
    /// C4) — every stored property the sweep in
    /// `DocumentStore+ClosedHeldLines.swift` needs, declared here because an
    /// extension cannot. Read and written only there (and by the close moves
    /// below, through `rememberClosedProvenance`).
    @ObservationIgnored var closedProvenance: [String: OpLogProvenance] = [:]
    /// Bumped whenever something other than a sweep writes a document's entry
    /// (a close moving its live provenance in), so a sweep that read the same
    /// document before that write does not overwrite the fresher answer.
    @ObservationIgnored var closedProvenanceStamps: [String: Int] = [:]
    /// Bumped by `invalidateTrust`: a pass that resolved its table under an
    /// older epoch lands nothing, because that table has just been forgotten.
    @ObservationIgnored var closedTrustEpoch = 0
    /// The tail of the chained passes, for a test to await.
    @ObservationIgnored var closedSweepTask: Task<Void, Never>?
    /// A whole-book pass is queued and has not started yet — a second request
    /// would read exactly what it will.
    @ObservationIgnored var closedSweepQueued = false
    /// Closed documents the presenter saw an op-log file land in, drained by
    /// the presenter's existing debounce (`pendingAnnounceScheduler`).
    @ObservationIgnored var closedReclassifyPending: Set<String> = []
    /// Open documents the presenter saw an op-log file land in, announced by
    /// the same debounce. A set rather than the scheduler's single payload, so
    /// a closed document's callback arriving in the same burst cannot drop an
    /// open one's announcement.
    @ObservationIgnored var pendingAnnounceDocIds: Set<String> = []
    /// How many closed-document passes have landed. Test only.
    @ObservationIgnored var closedPassesLandedForTesting = 0

    /// The manuscript paths a promotion (`withdrawForPromotion`) or a new
    /// piece's landing (`withdrawForLanding`) holds, each with the loads
    /// waiting for it to be given back.
    @ObservationIgnored private var withdrawn: [String: PathHoldState] = [:]
    /// Moves each time a held path is given back (`giveBack`). Observed: `EditorHost` loads again on it, so
    /// an editor the promotion closed under is never left on the husk.
    private(set) var withdrawalReturns = 0

    /// A manifest from another device that arrived while a structural verb
    /// was running, held until `structuralVerbsSettled` decides who wrote last
    /// (F7 fix round, I1). Nil almost always.
    @ObservationIgnored private var deferredManifest: Data?

    /// A settle is queued for the next main-actor turn (`scheduleStructuralSettle`).
    @ObservationIgnored private var settleScheduled = false

    /// Callers of `waitForStructuralVerbs`, resumed once a settle has run with
    /// no verb in flight.
    @ObservationIgnored private var settleWaiters: [CheckedContinuation<Void, Never>] = []

    /// Test seam: runs inside `relocate(plan:)` and `relocateUserContent` after
    /// the affected Documents are closed and before any file moves — the wait a
    /// structural verb holds its copy of the structure across. Nil in production.
    @ObservationIgnored internal var relocateWillMove: (@MainActor () async -> Void)?

    /// Test seam: runs at the top of `writeManifest`, inside the caller's
    /// save — the moment a manifest from elsewhere can land mid-save. Nil in
    /// production.
    @ObservationIgnored internal var writeManifestWillWrite: (@MainActor () async -> Void)?

    /// Test seam: awaited in `raiseToThisBuildsNumber` after its first read
    /// found a number below this build's and before the door reads again
    /// (#170 N4), so a test can change the manifest in between. Nil in
    /// production.
    @ObservationIgnored internal var raiseWillReadAtTheDoorForTesting: (@MainActor () async -> Void)?

    /// Test hook: keeps `healTheSchemaGateIfNarrowed` from running. The open
    /// and every adopted manifest start it unawaited, so a test that lowers
    /// the number and then asks what one verb wrote could see its raise.
    @ObservationIgnored internal var holdsTheSchemaHealForTesting = false

    /// The `ProjectStore` looking at this project, where one is. Set by
    /// `ProjectWindow` at open time, beside `ProjectStore.documentStore`, and
    /// weak for the same reason: the window owns them both and neither must
    /// outlive it.
    ///
    /// **One reader, and it is a cache refresh rather than a second writer**
    /// (P3b Task 3). `ProjectStore` holds the manifest and re-encodes its own
    /// copy on every structural save, and `schemaVersion` is a DECODED field
    /// carried through that round trip — so the schema gate the first narrowing
    /// writes (`gateOldBuildsOut`) would be undone by the writer's next chapter
    /// rename if the live store went on believing the old number. The gate
    /// writes the bytes through this store's own coordinated door and then
    /// tells the open store what disk now says. Nil is a real and ordinary
    /// state — a headless store, a transient one, a test — and the gate is on
    /// disk either way.
    weak var projectStore: ProjectStore?

    /// **What this window may offer, per document** — the posture door's
    /// state (P3c Task 2). Everything about it lives in
    /// `DocumentStore+Posture.swift`; this is only the one stored property an
    /// extension cannot declare. Per STORE, so per window: the root's *Edit
    /// Anyway* (plan ruling R2) lifts the posture in this window alone.
    let postureBook = PostureBook()

    /// **Whose each research item is, for the research posture**
    /// (`DocumentStore+ResearchPosture`, RULING-65): derived once per manifest
    /// change, so a mount that asks in its `body` and the note door's every
    /// write cost a buffer comparison (tripwire 4).
    @ObservationIgnored let researchHomesCache = ResearchHomesCache()

    /// **The book's figures, derived** (report plan 6a Task 7): one cache per
    /// window, keyed by each stream's file token and the registry's facts.
    /// Trust is not in its key, so `invalidateTrust` drops it whole (R-6a-6).
    /// Everything about it lives in `DocumentStore+Figures.swift`.
    let figureCache = FigureCache()

    /// The figures this window holds open, by figure id — what the
    /// presenter's figure arm reloads. Written by `openFigure`/`closeFigure`.
    var openFigures: [String: FigureDocument] = [:]

    /// The open figures someone asked to keep (`openFigure(figureId:)`), as
    /// against those only lent for one act (`withFigureHost`); a lent host
    /// closes when its last loan ends unless someone asked to keep it.
    @ObservationIgnored var keptFigureOpens: Set<String> = []
    /// How many `withFigureHost` loans each figure's host is under now.
    @ObservationIgnored var figureHostLoans: [String: Int] = [:]

    /// Figure streams the presenter reported changed, drained by the
    /// debounced figure pass (`figureChangeScheduler`).
    var pendingFigureChanges: Set<String> = []

    /// The figures the last workbook assembly could not read (R-6a-7), by
    /// name with the error — logged by the render pass and kept here.
    var lastUnreadableFigures: [(name: String, error: String)] = []

    /// The figures the last pass found parked, open hosts' folds winning
    /// (`FigureWorkbook.parked` after `overlay`) — the one answer for
    /// flagging the figures that read them (plan 6b Task 9).
    var lastParkedFigures: Set<String> = []

    /// How many times a figure read resolved the registry's trust table
    /// (`figureTrust()`); a test counts it to prove a picture's *Use in
    /// document* resolves none (report plan 6b Task 6 review M-2).
    var figureTrustResolutions = 0

    /// Each snapshot source file's hash, keyed by its path and kept while its
    /// size and modification date hold (`snapshotSourcesChanged`): a card
    /// fill re-hashes only a file that moved. Rebuilt each pass, so a source
    /// no figure names any more is forgotten. Accepted limit: a different
    /// file of the same size copied over it keeping the modification date
    /// (`cp -p`, `rsync -t`) reads as unchanged.
    @ObservationIgnored var snapshotSourceHashes: [String: SnapshotSourceHash] = [:]

    /// How many snapshot source files were hashed in full; a test counts it
    /// to prove an unchanged file is never hashed again.
    @ObservationIgnored var snapshotSourceHashings = 0

    var _figureChangeScheduler: DebounceScheduler<Int>?

    /// **Every window's figure cards** (report plan 7a Task 3; final review
    /// I1): each `EditorHost` on this project owns a cache and adds it here
    /// while attached (`attachFigureCardCache`), since every window on a
    /// project shares this store; the figure triggers in
    /// `DocumentStore+Figures.swift` tell all of them to fill
    /// (`invalidateFigureCards`). Weak: the store never keeps a host's cache
    /// alive, and one window closing leaves the others refreshing.
    @ObservationIgnored let figureCardCaches = NSHashTable<FigureCardCache>.weakObjects()

    /// **Every Research table open in a grid, one host per item** (report
    /// plan 8b Task 7; `openResearchTable`): every grid on an item edits the
    /// same table. `flushPendingSave` settles each, so ⌘S, the typed mover's
    /// pre-move flush and the store's close reach it as they reach a note's.
    /// Bumped when a Research table save keeps a version, and on every
    /// restore: the inspector's version list reloads on it.
    var researchVersionsRevision = 0
    /// **The note door's state** (`ResearchNoteDoor`): per note, the bytes
    /// known, the writer's run, the last kept hash, and the saves in flight.
    /// Not observed: a save invalidates no view.
    @ObservationIgnored let researchNoteDoor = ResearchNoteDoor()
    /// **Work that lands right after the notes' pending edits do**, on every
    /// flush (⌘S, a window's close, ⌘Q): a notebook's desk hands over the
    /// restamp of the checked pages typed on (handwritten pages plan 3, D3),
    /// so the check lands with the save it covers, never on a timer the quit
    /// outruns. Keyed by its owner; each runs once and is taken out as it runs.
    @ObservationIgnored private var noteFlushFollowers: [ObjectIdentifier: @MainActor () async -> Void] = [:]
    @ObservationIgnored private(set) var researchTables: [String: ResearchTableHost] = [:]
    @ObservationIgnored private(set) var researchTableUses: [String: Int] = [:]
    @ObservationIgnored private var researchTableOpenings: [String: Task<ResearchTableHost, Error>] = [:]
    @ObservationIgnored private var researchTableClosings: [String: Task<Bool, Never>] = [:]

    /// **Some figure's state may have moved** — bumped by every figure
    /// trigger that refills the cards (`invalidateFigureCards`: an open host's
    /// op, the presenter's figure pass, a trust change). Observable, for a
    /// reader with no `FigureCardCache` that must re-ask something async:
    /// the window's subject sweep asks whether its figure is now parked
    /// (`SubjectValidationModifier`). A count, nothing else.
    var figureRevision = 0

    /// The deferred render of every table figure at window open (R-6a-11);
    /// cancelled by `close()`.
    var _openFigureRenderTask: Task<Void, Never>?

    /// Tracks the active writing session in-memory. Driven by
    /// `recordSessionActivity(...)` and the idle timer below; flushed on
    /// app quit via `flushSessionOnQuit()`.
    private let sessionTracker = SessionTracker()

    /// Start timestamp of the in-memory writing session, or nil if no
    /// session is active. Consumed by the editor status footer to render
    /// the session time range (e.g. `session 18:00–19:07`).
    public var currentSessionStart: Date? {
        sessionTracker.activeSession?.startedAt
    }

    /// Net word delta of the currently-active session — the live count of
    /// words added (or removed, if negative) since the session started.
    /// Returns 0 when no session is active. Moves when a burst settles
    /// (`settleWordCount()` writes the observable `lastKnownProjectWordCount`,
    /// only when its value changes), so SwiftUI views reading this property
    /// re-render as the words land — not on every keystroke.
    public var liveSessionWordsNet: Int {
        guard let session = sessionTracker.activeSession else { return 0 }
        return lastKnownProjectWordCount - session.startWordCount
    }

    private var idleTimerToken: DispatchWorkItem?
    /// The live project-wide word count the session measures against: set
    /// by `recordSessionActivity`, moved by each settled burst and by
    /// `excludeForeignWords`. Used by `flushSessionOnQuit` and the idle timer
    /// (each settles first) so the session's net delta is computed against
    /// the live total. Written through `setLastKnownProjectWordCount`.
    private var lastKnownProjectWordCount: Int = 0

    /// The latest text of a typing burst, not yet counted (typing loop plan 1).
    /// Holding the `String` is free; counting it is the whole-document walk a
    /// keystroke no longer pays. `settleWordCount()` consumes it.
    private struct PendingWordCount {
        let documentId: String
        let text: String
        let mode: any WritingMode
        weak var store: ProjectStore?
    }
    @ObservationIgnored private var pendingWordCount: PendingWordCount?

    /// Whole-document word counts the typing path has run — one per settled
    /// burst, never one per keystroke. The typing-loop probe reads it.
    @ObservationIgnored internal private(set) var wordCountRunCount = 0

    /// How long a burst rests before its words are counted. A test sets
    /// `.zero` and awaits `wordCountSettleScheduler.flush()`.
    @ObservationIgnored var wordCountSettleDelay: Duration = .milliseconds(350) {
        didSet {
            _wordCountSettleScheduler?.cancel()
            _wordCountSettleScheduler = nil
        }
    }

    /// The burst's trailing edge. Built on first use, with the delay then in
    /// force; changing the delay discards it (and its pending run — the burst
    /// itself stays pending until the next keystroke or reader settles it).
    @ObservationIgnored private var _wordCountSettleScheduler: DebounceScheduler<Int>?
    var wordCountSettleScheduler: DebounceScheduler<Int> {
        if let existing = _wordCountSettleScheduler { return existing }
        let scheduler = DebounceScheduler<Int>(delay: wordCountSettleDelay) { [weak self] _ in
            self?.settleWordCount()
        }
        _wordCountSettleScheduler = scheduler
        return scheduler
    }
    @ObservationIgnored private var wordCountBurstGeneration = 0

    /// **Count the pending burst now** — called before every read of the
    /// project total as final: the trailing edge, the idle timer, quit and
    /// close, a piece opening, another device's words arriving or leaving,
    /// and every non-view reader of `ProjectStore`'s counts. Nothing pending,
    /// nothing done.
    ///
    /// The live total moves by the burst's OWN difference (what it counts
    /// minus what the cache held for that piece), not to `projectWordCount`:
    /// a reader that settles after it has already moved the cache for
    /// another device's words (`excludeForeignWords`'s callers) would
    /// otherwise see those words in the total twice — once here, once in
    /// its own shift.
    func settleWordCount() {
        guard let burst = pendingWordCount else { return }
        pendingWordCount = nil
        _wordCountSettleScheduler?.cancel()
        guard let store = burst.store else { return }
        let count = countBurst(burst.text, mode: burst.mode)
        let prior = store.cachedWordCount(for: burst.documentId) ?? 0
        store.recordWordCount(forDocumentId: burst.documentId, wordCount: count)
        setLastKnownProjectWordCount(lastKnownProjectWordCount + count - prior)
    }

    /// **The typing path's one whole-document count**, and the only place
    /// `wordCountRunCount` moves, so the probe's count cannot drift from the
    /// work. `TripwireGrepTests.countedLists[".wordCount("]` pins the type's
    /// count sites: a bare `mode.wordCount(newText)` put back in
    /// `recordEditorTextWrite` is an extra one.
    private func countBurst(_ text: String, mode: any WritingMode) -> Int {
        wordCountRunCount += 1
        return mode.wordCount(text)
    }

    /// `lastKnownProjectWordCount` is observed (`liveSessionWordsNet` reads
    /// it, and `ProjectWindow`'s body reads that): it is written only when
    /// its value changes, so a keystroke inside a word invalidates nothing.
    private func setLastKnownProjectWordCount(_ value: Int) {
        guard value != lastKnownProjectWordCount else { return }
        lastKnownProjectWordCount = value
    }

    /// Debounced save scheduler for `PartialRestorePicker`'s clean render
    /// (`scheduleFileSave`). A Research note's editor has its own slot per
    /// note in the note door (`scheduleNoteSave`); Documents
    /// run their own autosave internally (see `Document.performAutosave`).
    private var fileSaveScheduler: DebounceScheduler<FileSavePayload>!

    /// Brief's pending lines by piece (`scheduleBriefLine`), and their one
    /// debounce. Not observed: nothing draws from them.
    @ObservationIgnored private var pendingBriefLines: [String: String] = [:]
    @ObservationIgnored private var _briefLineScheduler: DebounceScheduler<Int>?
    private var briefLineScheduler: DebounceScheduler<Int> {
        if let existing = _briefLineScheduler { return existing }
        let scheduler = DebounceScheduler<Int>(delay: .milliseconds(500)) { [weak self] _ in
            await self?.writePendingBriefLines()
        }
        _briefLineScheduler = scheduler
        return scheduler
    }

    /// The synced paths a debounced save has already refused and logged
    /// (tripwire 58): a note whose manifest path leaves the project is
    /// refused on every save, and said once, not once per typing pause.
    @ObservationIgnored private(set) var refusedSavePathsLogged: Set<String> = []

    /// What the debounce slot holds: a file's text by path (a manuscript's
    /// clean render, `PartialRestorePicker`).
    private struct FileSavePayload: Sendable {
        let path: String
        let text: String
    }

    /// A debounced save refused for a synced path that leaves the project
    /// (tripwire 58): logged once per path, not once per typing pause.
    func logRefusedSave(path: String, reason: String) {
        guard refusedSavePathsLogged.insert(path).inserted else { return }
        documentStoreLog.error("Research-note autosave refused for \(path, privacy: .public): \(reason, privacy: .public)")
    }

    private init(projectURL: URL, uiState: UIState) {
        self.projectURL = projectURL
        self.uiState = uiState
    }

    /// This Mac's own name, as a DISPLAY string — "Denver's MacBook", the words
    /// People & Devices shows beside whatever label the writer chooses.
    ///
    /// A name, never an identity. This device IS its key's fingerprint
    /// (tripwire 35): two Macs can answer to one name — the shipped default
    /// twice over, or a machine restored from another's backup — and a device
    /// identified that way shares an op-log file with a stranger. Nothing ever
    /// reads this back to decide anything; it is the sentence a human
    /// recognises their own machine by.
    static var thisMacsName: String {
        thisMacsNameForTesting ?? Host.current().localizedName ?? "This Mac"
    }

    /// A fixed name for `thisMacsName`, so a fixture a test dumps never holds
    /// the host's real names (`MacFigureFixtureDump`). Nil in production.
    static var thisMacsNameForTesting: String?

    /// `thisMacsNameForTesting`'s twin for `thisWritersName`.
    static var thisWritersNameForTesting: String?

    /// The writer's own name, as a DISPLAY string — "Denver", the label a first
    /// root record carries for the person who wrote it (P2 smoke find 2).
    ///
    /// `thisMacsName`'s twin and, like it, a name and never an identity: this
    /// device is its key's fingerprint (tripwire 35) and nothing reads either of
    /// these back to decide anything. Two strings rather than one because a
    /// person record holds both — the label is who the writer is, the own name
    /// is which of their machines — and labelling the root with the MACHINE had
    /// People & Devices say the same words in three rows over one Mac.
    /// `RegistryPresence.rootLabel` falls back to the machine's name when an
    /// account has none.
    static var thisWritersName: String { thisWritersNameForTesting ?? NSFullUserName() }

    /// **Why this Mac's person claim could not be made or written at the
    /// last open**, or nil (your devices are you, Task 6; Task 3's carry).
    ///
    /// Never an obstacle: the open goes on with the claim this Mac's record
    /// already carried (`.keep`), so the device record, the root and both
    /// silent admissions still happen. It is a programming defect rather than
    /// a state — a claim made here for this Mac that does not verify for it —
    /// so it is said where a developer looks (a `.fault` in the unified log,
    /// which Console shows by default) and kept here for a surface and a test.
    /// There is nothing a writer could do about it, which is why no window
    /// draws it.
    internal var personClaimProblem: String?

    /// **This open changed whose device this Mac is** (#103): its record held
    /// a verified claim for one person key and now names another, so every
    /// other Mac will ask about it again. Session-scoped — People & Devices
    /// says it once (`PeopleAndDevicesModel.personKeyChangedNotice`) until
    /// the writer dismisses it.
    private(set) var personKeyChanged = false

    /// The writer read the notice: People & Devices stops drawing it.
    func dismissPersonKeyChange() { personKeyChanged = false }

    /// **The silent admissions run one at a time** (Task 6 fix round). Each
    /// pass reads the registry, decides, and writes; two overlapping refreshes
    /// would both read *nobody here yet* and both admit — two arrival events
    /// for one device. So `admitRecognised` and `admitRemembered` queue
    /// behind whichever pass is running (`serialisingSilentAdmission`), and a
    /// second request finds the first one's records already on disk.
    private var silentAdmissionTail: Task<Void, Never>?

    /// Run `body` after every silent admission already queued has finished.
    func serialisingSilentAdmission<T: Sendable>(
        _ body: @escaping @MainActor () async -> T
    ) async -> T {
        let previous = silentAdmissionTail
        let pass = Task { @MainActor () -> T in
            await previous?.value
            return await body()
        }
        silentAdmissionTail = Task { _ = await pass.value }
        return await pass.value
    }

    /// **This Mac says who it is — and, where it can, whose it is.** The
    /// rule is Core's and shared with the phone (tripwire 19):
    /// `RegistryPresence.claimIntent` decides `.set`/`.keep` (never
    /// `.remove`), and `RegistryPresence.declareDevice` writes the record,
    /// re-writing it with `.keep` when the claim is refused. What stays here
    /// is the Mac's saying of it: a problem is logged as a `.fault` and
    /// returned for `personClaimProblem`, and a change of person key is
    /// returned for `personKeyChanged`.
    ///
    /// Throws what the registry read and write throw, exactly as the bare
    /// `ensureDeviceRecord` it replaces did.
    @discardableResult
    nonisolated static func declareThisMac(
        in url: URL, identities: LocalIdentities, name: String,
        claim: (intent: PersonClaimIntent, problem: String?),
        presenter: NSFilePresenter?
    ) throws -> RegistryPresence.DeviceDeclaration {
        let declared = try RegistryPresence.declareDeviceReporting(
            in: url, identities: identities, name: name, kind: .mac,
            presenter: presenter, claim: claim)
        if let problem = declared.problem {
            documentStoreLog.fault(
                "this Mac: \(problem, privacy: .public) — in \(url.lastPathComponent, privacy: .public); the record keeps the claim it had")
        }
        if declared.personKeyChanged {
            documentStoreLog.info(
                "this Mac now claims a different person key in \(url.lastPathComponent, privacy: .public)")
        }
        return declared
    }

    /// One line per thing a recognition pass did, and one per link it was
    /// refused. A refusal is information, not a failure: it is the label rules
    /// saying *do not link*, which the writer resolves at People & Devices.
    nonisolated static func logRecognition(
        _ pass: RegistryPresence.RecognitionPass, in url: URL
    ) {
        for record in pass.admitted {
            documentStoreLog.info(
                "admitted \(DeviceCode.short(record.person), privacy: .public) as \(record.label, privacy: .public) in \(url.lastPathComponent, privacy: .public), recognised by its person claim")
        }
        for record in pass.linked {
            documentStoreLog.info(
                "linked a person key to \(DeviceCode.short(record.person), privacy: .public) (\(record.label, privacy: .public)) in \(url.lastPathComponent, privacy: .public)")
        }
        // `.debug`, not `.info` (whole-branch review, minor 5): a refusal
        // is a steady state — the same key under another label is refused
        // at every open until the writer settles it — and saying it at every
        // open at `.info` fills the log with one unchanged fact.
        for refusal in pass.refusedLinks {
            documentStoreLog.debug(
                "did not link a person key in \(url.lastPathComponent, privacy: .public): \(refusal, privacy: .public)")
        }
        for declined in pass.declined {
            documentStoreLog.info(
                "recognised but asking in \(url.lastPathComponent, privacy: .public): \(declined, privacy: .public)")
        }
    }

    public static func open(url: URL) async throws -> DocumentStore {
        let uiState = UIState.loadOrEmpty(from: UIState.fileURL(inProject: url))

        let store = DocumentStore(projectURL: url, uiState: uiState)
        store.uiStateScheduler = DebounceScheduler<UIState>(
            delay: .milliseconds(500)
        ) { [weak store] state in
            await store?.persistUIState(state)
        }
        store.fileSaveScheduler = DebounceScheduler<FileSavePayload>(
            delay: .milliseconds(750)
        ) { [weak store] payload in
            guard let store else { return }
            do {
                try await store.performFileSave(path: payload.path, text: payload.text)
            } catch ProjectStoreError.unsafeProjectPath(let path, let reason) {
                store.logRefusedSave(path: path, reason: reason)
            } catch {
                documentStoreLog.error("Debounced file save failed for \(payload.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        // Log scratch stragglers from a previous crashed multi-rename.
        // 2a accepts manual cleanup; future milestone may auto-recover.
        let scratchDir = url.appendingPathComponent(".maugham/scratch")
        if let entries = try? FileManager.default
            .contentsOfDirectory(atPath: scratchDir.path),
           !entries.isEmpty {
            documentStoreLog.warning("WARNING: \(entries.count, privacy: .public) stragglers in \(scratchDir.path, privacy: .public) — likely from a crashed reorder/tidy. Manual inspection recommended.")
        }

        // Seed the manifest echo from the bytes on disk at open, so the first
        // presenter callback (if it's our own subsequent write, or an unchanged
        // re-read) doesn't trigger a spurious conflict archive.
        let manifestURL = url.appendingPathComponent(ProjectManifest.fileName)
        if let data = try? Data(contentsOf: manifestURL) {  // adr-0018-ok: project manifest JSON read, not manuscript
            store.lastWrittenManifest = .initialLoad(bytes: data)
        }

        let presenter = ProjectFolderPresenter(
            projectURL: url, delegate: store)
        NSFileCoordinator.addFilePresenter(presenter)
        store._presenter = presenter

        // This Mac says who it is, BEFORE it touches anything in the book (P2a,
        // spec §2.1 and §3). Two acts and the order between them is the
        // contract: the device record names this Mac's actor keys, and the root
        // record — written only in a book with nobody in it yet — takes its
        // label from that record's name, so this device's own name is decided
        // in exactly one place.
        //
        // First in the open, ahead of the seal sweep, because everything after
        // this line writes: a seal a reader meets should already have the
        // record that says whose key made it. Best-effort with the sweep's own
        // shape — a registry folder that will not read must not cost the writer
        // their project — and quiet, because a record already saying this
        // touches no file. A Mac with no enclave writes neither, and says so
        // once per process (`RegistryPresence`).
        //
        // **And whose it is** (your devices are you, Task 6): the writer's
        // person key, found or created in iCloud Keychain, signs a claim that
        // rides on this Mac's device record. Looked up off the main actor (a
        // keychain query), and nil — no claim, today's behaviour — wherever
        // the store cannot answer.
        let personKeyStore = PersonKeyAccess.store
        let writersName = thisWritersName
        let personKey = await Task.detached(priority: .userInitiated) {
            PersonKey.findOrCreate(in: personKeyStore, seedName: writersName)
        }.value
        do {
            let declared = try declareThisMac(
                in: url, identities: Document.loadIdentities, name: thisMacsName,
                claim: RegistryPresence.claimIntent(
                    forDevice: Document.loadIdentities.author.fingerprint,
                    personKey: personKey),
                presenter: store.presenter)
            store.personClaimProblem = declared.problem
            store.personKeyChanged = declared.personKeyChanged
            try RegistryPresence.ensureRootIfEmpty(
                in: url, identities: Document.loadIdentities,
                writerName: thisWritersName, presenter: store.presenter)
            // **First, everyone whose device says whose it is** (your devices
            // are you, Task 6). BEFORE the remembered admission (the
            // controller's C1b): a device both remembered and recognised is
            // let in here, with its person's own permit off the timeline, and
            // never reaches the memory path, which installs the whole book. It
            // also links this Mac's own key to its root record, and every
            // admitted device's verified claim key to that device's record
            // (PK-3). A root's act only: on somebody else's book it writes
            // nothing.
            //
            // Its own `do`, so a recognition that could not read does not also
            // cost the remembered admission below.
            //
            // **Both open-time passes run in `serialisingSilentAdmission`**
            // (2026-10-18 sweep, SW3), the queue the mid-session verbs use.
            // Nothing can race them today: the folder presenter is registered
            // by now, but nothing it reaches before `open` returns calls a
            // silent verb (`registryChanged` admits nobody, and no window
            // exists yet to refresh the sheet). That is a fact about timing;
            // the queue (per store) makes "one silent admission at a time" a
            // fact about the code.
            do {
                let recognised = await store.serialisingSilentAdmission {
                    Result {
                        try RegistryPresence.admitRecognised(
                            in: url, identities: Document.loadIdentities,
                            cache: Document.loadRegistryCache,
                            mark: {
                                try DocumentStore.rememberedAdmissionMark(
                                    forPerson: $0, in: url,
                                    identities: Document.loadIdentities,
                                    cache: Document.loadRegistryCache,
                                    state: Document.loadDeviceState)
                            },
                            presenter: store.presenter)
                    }
                }
                let pass = try recognised.get()
                logRecognition(pass, in: url)
                if pass.changedTheRegister {
                    store.invalidateTrust()
                    MaughamEvent.postAdmissionSettled(projectURL: url)
                }
            } catch {
                documentStoreLog.error(
                    "open-time recognition failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            // And then everyone this writer has already named (decision B2,
            // spec §4.2). The sheet is worth putting up once per device; the
            // second book it syncs into gets the remembered label without
            // asking, and History says so. `admitRemembered` admits nobody
            // unless this Mac is a root here, so on somebody else's book this
            // writes nothing.
            //
            // Before the seal sweep and before any `Document.load`, so the
            // first read of this project already judges by the admissions this
            // open decided rather than holding a device's lines for the length
            // of one session.
            //
            // **The mark closure is the one `DocumentStore.admitRemembered`
            // passes** (P3a Task 7, fix round 2). This call had none, so the
            // open-time silent admission signed an event with an EMPTY mark
            // while the mid-session one signed a swept mark for the same act —
            // and an empty mark is *everything after the beginning*, which for
            // a re-admission would judge a whole history under the new permit.
            // Two paths, one act, one answer.
            //
            // A sweep that throws skips the silent admission and does not
            // block the open: the `catch` below logs it, the devices already
            // admitted stand, and the next open runs the whole thing again.
            let admitted = try await store.serialisingSilentAdmission {
                Result {
                    try RegistryPresence.admitRemembered(
                        in: url, identities: Document.loadIdentities,
                        cache: Document.loadRegistryCache,
                        memory: Document.loadAdmissionMemory,
                        mark: {
                            try DocumentStore.rememberedAdmissionMark(
                                forPerson: $0, in: url,
                                identities: Document.loadIdentities,
                                cache: Document.loadRegistryCache,
                                state: Document.loadDeviceState)
                        },
                        presenter: store.presenter)
                }
            }.get()
            for record in admitted {
                documentStoreLog.info(
                    "admitted \(DeviceCode.short(record.person), privacy: .public) as \(record.label, privacy: .public) in \(url.lastPathComponent, privacy: .public), remembered from an earlier book")
            }
            // Nothing is open yet, so this is a no-op in the ordinary case —
            // said anyway, and through the one verb, because an admission that
            // did not invalidate trust is the failure this whole path exists to
            // avoid, and a later reader of this code should not have to work
            // out that `open` is special.
            if !admitted.isEmpty {
                store.invalidateTrust()
                MaughamEvent.postAdmissionSettled(projectURL: url)
            }
        } catch {
            documentStoreLog.error(
                "open-time registry presence failed for \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        // **The closed documents' held lines** (carry C4): after the silent
        // admission, so the pass judges by what this open decided. Off the
        // main actor and not awaited — the sheet may first describe itself
        // from the open documents and the inbox and re-describe when this
        // lands (ruling C4-1).
        store.sweepClosedProvenance()
        // What the register looked like when this open finished writing to it:
        // the baseline a registry change arriving later is compared against,
        // so the callbacks for this open's OWN writes above settle nothing.
        store.noteRegistrySettled()
        // The posture door's first table, off the main actor and awaited, so
        // the first view that asks finds it warm (P3c Task 2).
        await store.postureOpened()

        // **The open's gate** (told-not-silent plan 4, Task 2; plan 5, R-A):
        // the book is raised to `ProjectManifest.currentSchemaVersion` before
        // the open returns, so no told-rule line or words-only re-mint
        // reaches disk in a book an older build could still open and derive
        // differently. Awaited, unlike the narrowing heal below; never throws
        // (`raiseToThisBuildsNumber`). After the registry presence, which
        // writes first by its own contract.
        await store.raiseToThisBuildsNumber()

        // Project-open seal maintenance (ADR 0016 / growth spec §5.2): rotate
        // any of THIS Mac's oversized per-doc tails (e.g. grown while another
        // app instance crashed before close, or a crash-window leftover).
        // Idempotent; only slugs naming one of this device's own four actors;
        // awaited inline so it cannot race the first Document.load (spec §9.2
        // default: seal on open AND close — revisit if open-time cost shows up
        // in the fixture). Uses the just-wired presenter so the seal's
        // coordinated read/delete don't bounce back as our own external-change
        // callbacks.
        //
        // This is the ONE place every local actor rotates, and it is the one
        // place that is safe (the whole-branch review's I3): it runs before the
        // first `Document.load`, so no live appender exists to have its tail
        // deleted underneath it.
        let opsDirNames = ((try? FileManager.default.contentsOfDirectory(
            at: url.appendingPathComponent(".maugham/ops"),
            includingPropertiesForKeys: nil)) ?? []).map(\.lastPathComponent)
        let sealStore = OpLogStore(
            projectURL: url, presenter: store.presenter,
            identities: Document.loadIdentities,
            state: Document.deviceStateForTesting ?? .shared)
        // The project stream LAST, and named by hand: the manuscript-id reader
        // `docIds(inOpsDirectoryFilenames:)` excludes `__project__` by
        // contract (it answers doc ids, and the stream holds no manuscript
        // content), so a sweep that only iterated it would leave the one op log
        // with no ceiling. `__project__` rotates at the same threshold as every
        // other tail (Denver, 2026-09-09), and here is its only boundary — a
        // document also rotates at close, and the project stream has no close.
        let sweptDocIds = OpLogStore.docIds(inOpsDirectoryFilenames: opsDirNames).sorted()
            + [ProjectStore.projectTasksDocId]
        for docId in sweptDocIds {
            // The chain seal FIRST, then the rotation — `Document.close()`'s
            // order, for its reason (signed op log P1): a segment must end on
            // a seal line so its whole span is verified inside the container.
            // Best-effort, per doc, so one doc's failure never stops the
            // sweep.
            //
            // The AUTHOR's tail alone (the whole-branch review's I1). This
            // store is fresh, so it has no `linesSinceSeal` counters to decide
            // from, and `appendSeal` cannot discover that a file has nothing
            // unsealed without a coordinated read and a full chain verify of
            // it — four per document, on a sixty-chapter novel, before the
            // writer sees a window. The crash-window leftover this exists for
            // is the writer's own; another actor's is sealed on that actor's
            // next write, by its own cadence and its own close.
            do {
                _ = try await sealStore.sealChain(docId: docId, actor: .author)
            } catch {
                documentStoreLog.error(
                    "open-time chain seal failed for \(docId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
            // Every local actor's tail, not the author's alone (P1b): the
            // assistant, the translator and Maugham each write a per-doc file
            // of their own here, and a sweep naming one slug leaves the other
            // three to grow unbounded. Rotation is decided on a `fileExists`
            // and an `attributesOfItem` — nothing here reads a file that is
            // under the threshold.
            for identity in sealStore.identities.all {
                do {
                    _ = try await sealStore.sealTailIfNeeded(
                        docId: docId, deviceSlug: identity.slug,
                        threshold: Document.segmentSealThresholdForTesting
                            ?? OpLogStore.segmentSealThreshold)
                } catch {
                    documentStoreLog.error(
                        "open-time op-log seal failed for \(docId, privacy: .public) / \(identity.deviceId, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        // Transcribe audio that synced while the app was closed: the presenter
        // only fires for changes after open, so pre-existing eligible captures
        // (the common phone-captured-while-Mac-closed case) need one initial
        // scan. Inert when there's no transcriber (non-Apple-Silicon) or no
        // eligible `.none`/`.onDeviceDraft` audio.
        store.transcriptionWorker.onInboxChanged()

        // **Put the gate back on a narrowed book that has lost it** (P3b fix
        // round 1, ruling 2). Detached and unawaited on purpose: it resolves
        // the register to ask one question, it changes nothing about this open,
        // and a project must not wait on it. It cannot throw — see
        // `healTheSchemaGateIfNarrowed`, which is also what the tests drive, so
        // nothing here is a decision a test has to wait for.
        Task { [weak store] in await store?.healTheSchemaGateIfNarrowed() }

        return store
    }

    /// **App quit's first phase for this project** (#152 Q5): every open
    /// Document's burst and pending mirror reach disk, and nothing seals.
    /// `ProjectSession.flushForQuit` runs it for every open project before
    /// any `close(forQuit:)`; the close's own first pass then finds nothing
    /// left, or catches a Document opened in between.
    public func flushForQuit() async {
        for doc in Array(openDocuments.values) {
            await doc.flushForQuit()
        }
    }

    /// `forQuit` is ⌘Q's close (`ProjectSession.closeForQuit`): every
    /// Document closes without segment rotation (D3, #152 Q4; see
    /// `Document.close(rotatingSegments:)`). Any other close rotates.
    public func close(forQuit: Bool = false) async {
        await close(rotatingSegments: { !forQuit })
    }

    /// As `close(forQuit:)`, but each Document asks `rotatingSegments` as it
    /// closes, after every one's words are on disk: a project close the quit
    /// overtakes rotates nothing (`ProjectSession.close()`, #167 T6).
    public func close(rotatingSegments: @MainActor () -> Bool) async {
        // A pending burst is counted, and the trailing edge disarmed, before
        // anything reads the total for the last time.
        settleWordCount()
        // Flush an in-progress session first so it lands in sessions.json
        // before the presenter is removed and writes become uncoordinated.
        await flushSessionOnQuit()
        try? await flushPendingSave(commitOpenEdits: true)
        await uiStateScheduler.flush()
        // Drain the document registry (zombie-window teardown, load-bearing
        // half): `_openDocuments` is a STRONG `[path: Document]` map. It rides
        // ProjectWindow's retained scene @State (SwiftUI's GraphHost.sharedGraph
        // never dismantles a closed WindowGroup scene), so a Document left
        // registered survives window close even after ProjectWindow.onDisappear
        // nils its @State — the surviving strong edge is `_openDocuments`, not
        // the nil'd @State (`leaks --trace`: DocumentStore._openDocuments →
        // DictionaryStorage → Document). EditorHost.onDisappear also
        // closes+unregisters, but that races nested-onDisappear ordering; the
        // single `close()` the window's session makes when the window is
        // really gone (`ProjectSession.close()`, reached from
        // `ProjectWindow.onDisappear`'s liveness guard) drains the registry
        // regardless. Close each doc (idempotent — DocumentDoubleCloseTests)
        // so its final burst/autosave still flush through the installed
        // presenter, THEN remove the presenter. Snapshot first so the terminal
        // close can't observe a mutating map.
        //
        // **Two passes** (#152 Q5): every open Document's burst and pending
        // mirror reach disk first, and only then does any of them seal. One
        // pass closed them one by one, so the second piece's last typing sat
        // in memory for as long as the first piece's seal held its file
        // coordination, and a quit cut short there lost it.
        let openDocs = Array(openDocuments.values)
        openDocuments.removeAll()
        for doc in openDocs {
            await doc.flushForQuit()
        }
        for doc in openDocs {
            await doc.close(rotatingSegments: rotatingSegments())
        }
        // And the figures, the same way and for the same reason (report plan
        // 6a Task 7): each is sealed by its close while the presenter is still
        // installed, and no pending figure pass may write after it is gone.
        await closeFigures()
        if let presenter = _presenter {
            NSFileCoordinator.removeFilePresenter(presenter)
            self._presenter = nil
        }
    }

    /// Mutate UI state. The new value is persisted on a 500ms debounce.
    public func updateUIState(_ transform: (inout UIState) -> Void) {
        var draft = uiState
        transform(&draft)
        guard draft != uiState else { return }
        uiState = draft
        uiStateScheduler.schedule(draft)
    }

    /// Pick who reads this project's Author checks — or `nil` to un-pick and
    /// go back to the default rule (two loops P2).
    ///
    /// A named verb rather than a `updateUIState { $0.authorReaderChoice = … }`
    /// at each call site, because this is the only field of the UI state whose
    /// value is resolved against the manifest before it means anything: the
    /// picker, the header and the run all ask
    /// `ProjectManifest.authorReader(choice:statementText:)` what it resolves
    /// to, and one door in is what keeps the write side as small as the read
    /// side is.
    public func setAuthorReaderChoice(_ choice: AuthorReaderChoice?) {
        updateUIState { $0.authorReaderChoice = choice }
    }

    /// Open or fold To resolve's head — one setting for the window
    /// (`UIState.resolveHeadOpen`, `ResolveHeadFold`).
    public func setResolveHeadOpen(_ open: Bool) {
        guard uiState.resolveHeadOpen != open else { return }
        updateUIState { $0.resolveHeadOpen = open }
    }

    /// Record that the writer has seen these set-aside records — the archive
    /// filenames `SetAsideAcknowledgement.name(for:in:)` resolves (signed op
    /// log P2a, D2).
    ///
    /// **Unions, never replaces.** Two panes draw the sentence — the History
    /// pane about a document's records, the Inbox about the manifest stream's —
    /// and acknowledging one must not un-acknowledge what the other already
    /// said. An empty press is a no-op rather than a clear, so a pane with
    /// nothing standing cannot quietly forget the set.
    ///
    /// **Nothing under `.maugham/conflicts/` is touched.** The archives are
    /// forensics and stay; what the writer put down is the sentence, not the
    /// evidence, which is why the History pane's disclosure goes on listing
    /// every record afterwards.
    ///
    /// A named verb rather than an `updateUIState { … }` at each call site, for
    /// `setAuthorReaderChoice`'s reason above: two panes write this field, and
    /// one door in is what keeps them from spelling the union differently.
    public func acknowledgeSetAsideRecords(_ names: Set<String>) {
        guard !names.isEmpty else { return }
        updateUIState { $0.acknowledgedSetAsideRecords.formUnion(names) }
    }

    /// **Record the captures this Mac has made from a door** (P3b Task 8;
    /// reshaped in fix round 2's C1) — the door's own key, and the ids of the
    /// captures that LANDED.
    ///
    /// Ids rather than a once-flag, because a held span is live: the stream
    /// goes on being written to, and a flag would leave every paragraph that
    /// arrived after the first press with no way in. It is also what lets a
    /// send that lands only partly be re-pressed for the rest (M2).
    ///
    /// **Unions, never replaces**, for `acknowledgeSetAsideRecords`' reason
    /// one method up: two doors write this and one must not forget what the
    /// other recorded. An empty set is a no-op rather than a clear. Nothing
    /// under `.maugham/conflicts/` is touched — the archives are evidence, and
    /// what this Mac has handed its writer is this Mac's memory.
    public func recordRecoveredCapturesSent(
        door key: String, ids: Set<String>
    ) {
        guard !key.isEmpty, !ids.isEmpty else { return }
        updateUIState { $0.sentRecoveredOpIds[key, default: []].formUnion(ids) }
    }

    // MARK: - Non-Document file save path (research notes, partial-restore)

    /// Schedule a coordinated write of `text` to `path` on a 750ms debounce.
    /// For a file that is neither a manuscript `Document` (Documents autosave
    /// internally) nor a Research note (`scheduleNoteSave`): today
    /// `PartialRestorePicker`'s clean render.
    public func scheduleFileSave(for path: String, text: String) {
        guard fileSaveScheduler != nil else { return }
        fileSaveScheduler.schedule(FileSavePayload(path: path, text: text))
    }

    /// **The editor's debounced save of a Research note**: 750ms after the
    /// last keystroke, by item id, through the note door (`saveResearchNote`),
    /// so the path is asked at the save and the text it replaces can be kept.
    /// One pending text per note: scheduling note B never drops note A's.
    func scheduleNoteSave(itemId: String, text: String) {
        researchNoteDoor.schedule(itemId, text: text, in: self)
    }

    /// `work` runs on the next flush, once every pending note edit has
    /// landed (`noteFlushFollowers`); nil takes `key`'s back.
    func followNoteFlush(_ key: ObjectIdentifier, _ work: (@MainActor () async -> Void)?) {
        noteFlushFollowers[key] = work
    }

    /// **Brief's line, saved 500 ms after the last edit** (shell p3 final
    /// wave, I1) — the old Inspector's debounce, kept by the field that
    /// replaced it. One pending line per piece: scheduling piece B never drops
    /// piece A's. `flushPendingSave` writes whatever is pending, so ⌘S, a
    /// window's close and ⌘Q (`ProjectSession.closeForQuit` → `close`) land a
    /// line the writer typed and never left — the field's own commit (blur,
    /// Return, disappear) flushes the same slot.
    func scheduleBriefLine(docId: String, line: String) {
        pendingBriefLines[docId] = line
        briefLineScheduler.schedule(0)
    }

    /// Write every pending Brief line now.
    func flushBriefLines() async {
        await _briefLineScheduler?.flush()
    }

    private func writePendingBriefLines() async {
        let lines = pendingBriefLines
        pendingBriefLines = [:]
        guard let store = projectStore else { return }
        for (docId, line) in lines.sorted(by: { $0.key < $1.key }) {
            do {
                try await store.updateInspector(id: docId, synopsis: line)
            } catch {
                MaughamEvent.postNotice(error.localizedDescription, projectURL: projectURL)
            }
        }
    }

    /// Flush any pending `scheduleFileSave`/`scheduleNoteSave` immediately, and
    /// wait for every note save in flight — and every open
    /// Research table's pending save (`researchTables`). `commitOpenEdits`
    /// also commits a cell being typed in a Research grid: the writer's own
    /// verbs only (⌘S, the store's close at a window's close and ⌘Q); a
    /// background flush leaves it open (`ResearchTableHost.settle`). The
    /// typed mover flushes without it: a grid's open edit saves later to
    /// wherever the item then is (its path is asked at the save).
    public func flushPendingSave(commitOpenEdits: Bool = false) async throws {
        for table in Array(researchTables.values) { await table.settle(commitOpenEdits: commitOpenEdits) }
        for closing in Array(researchTableClosings.values) { _ = await closing.value }
        if let fileSaveScheduler { await fileSaveScheduler.flush() }
        // Every note's pending edit, saved now (a flush saves even when the
        // version it replaces cannot be kept: `ResearchNoteDoor.whenTheKeepFails`),
        // and every note save in flight (the debounce's own run, or a direct
        // `saveResearchNote`) landed before the flush returns: ⌘S, the typed
        // mover and the close all wait for them.
        await researchNoteDoor.settle(in: self)
        // What follows a note's save (a desk's restamp): after the edits it
        // covers have landed, before the close removes the presenter.
        while let key = noteFlushFollowers.keys.first, let work = noteFlushFollowers.removeValue(forKey: key) {
            await work()
        }
        // And Brief's line (final wave, I1): a manifest write, so it lands
        // before the close removes the presenter.
        await flushBriefLines()
    }

    /// **Research item `itemId`'s table, for a grid** — the one this store
    /// holds open, or read now (after a host still closing on it has written
    /// its last save). Each call is one use; `releaseResearchTable` gives it
    /// back. Throws what the read throws (`ResearchTableHost.load`).
    ///
    /// Callers that arrive while the table is being read share one opening
    /// (`researchTableOpenings`). The first back from it registers the host
    /// it read — no one else has held it. Each later one takes the host now
    /// registered, the identical instance, when it is live (#138 R2): never
    /// the one it was handed, which a caller ahead of it may have let go
    /// meanwhile. With none live, the table is opened again — once; a second
    /// opening let go before this caller is back throws
    /// `ResearchTableHost.ClosedWhileOpening`. A closing or closed host is
    /// never registered or handed back, and a closed entry is replaced.
    func openResearchTable(itemId: String) async throws -> ResearchTableHost {
        for _ in 0..<2 {
            if let closing = researchTableClosings[itemId] { _ = await closing.value }
            if let live = liveResearchTable(itemId) {
                researchTableUses[itemId, default: 0] += 1
                return live
            }
            let opening = researchTableOpenings[itemId] ?? Task { @MainActor in
                try await ResearchTableHost.load(itemId: itemId, store: self)
            }
            researchTableOpenings[itemId] = opening
            let host: ResearchTableHost
            do {
                host = try await opening.value
            } catch {
                if researchTableOpenings[itemId] == opening { researchTableOpenings[itemId] = nil }
                throw error
            }
            if researchTableOpenings[itemId] == opening {
                // First back: a new host no one has held, in place of any closed entry.
                researchTableOpenings[itemId] = nil
                researchTables[itemId] = host
                researchTableUses[itemId] = 1
                return host
            }
            if let live = liveResearchTable(itemId) {
                researchTableUses[itemId, default: 0] += 1
                return live
            }
            // The host this opening read was let go before this caller was back.
        }
        throw ResearchTableHost.ClosedWhileOpening()
    }

    /// The host registered for `itemId`, unless it has closed.
    private func liveResearchTable(_ itemId: String) -> ResearchTableHost? {
        guard let host = researchTables[itemId], !host.isClosed else { return nil }
        return host
    }

    /// One use of a Research table given back; the last closes it — its last
    /// save written before another grid may read the file again. A host that
    /// is not the registered one (closed, or replaced) is no use: a no-op.
    func releaseResearchTable(_ host: ResearchTableHost) async {
        let id = host.itemId
        guard researchTables[id] === host else { return }
        let uses = (researchTableUses[id] ?? 1) - 1
        guard uses <= 0 else {
            researchTableUses[id] = uses
            return
        }
        researchTableUses[id] = nil
        researchTables[id] = nil
        // True when its last save landed (`settleResearchTable` asks).
        let closing = Task { @MainActor () -> Bool in
            await host.close()
            return !host.isDirty
        }
        researchTableClosings[id] = closing
        _ = await closing.value
        if researchTableClosings[id] == closing { researchTableClosings[id] = nil }
    }

    /// **Research item `itemId`'s grid, settled** — its open edit committed and
    /// its pending save written — before a verb reads the file (*Use in
    /// Document*, *Bring Back to Figures*). **True when the file now holds
    /// what the grid shows**: no grid has it open, or its host is clean after
    /// the settle. False when the flush kept the edits aside (the host is
    /// still unsaved, or closed so): the file is stale, and a verb that would
    /// read it refuses (hardening 11-11 final review G2).
    @discardableResult
    func settleResearchTable(itemId: String) async -> Bool {
        let host = researchTables[itemId]
        await host?.settle(commitOpenEdits: true)
        let closedClean = await researchTableClosings[itemId]?.value ?? true
        return closedClean && !(host?.isDirty ?? false)
    }

    /// **Research item `itemId`'s table put back to a kept `version`** (report
    /// plan 9d Task 3) through its host, whether or not a grid has it open:
    /// an open grid shows the restored table at once; with none, the table is
    /// opened for the restore and let go (its save landed). Refused under a
    /// view-only share (`shareIsReadOnly`, the window's), as every grid edit
    /// is. Throws what `ResearchTableHost.restore` throws.
    @discardableResult
    func restoreResearchTable(itemId: String, to version: ResearchVersion,
                              shareIsReadOnly: Bool) async throws -> ResearchTableHost.Restored {
        if shareIsReadOnly { throw ResearchTableHost.Refused(reason: .viewOnlyShare) }
        let host = try await openResearchTable(itemId: itemId)
        do {
            let restored = try await host.restore(version)
            await releaseResearchTable(host)
            return restored
        } catch {
            await releaseResearchTable(host)
            throw error
        }
    }

    /// **A Research table open in a grid at or under `relativePath`, about to
    /// go to the Trash, commits its open cell and writes** — the delete is the
    /// writer's own verb, so the trashed copy holds what was typed (task 7
    /// re-review R2-1). Only those tables: the mover's own flush leaves every
    /// other grid's open cell alone.
    private func settleResearchTablesBeingTrashed(at relativePath: String) async {
        guard !researchTables.isEmpty, let research = projectStore?.manifest.research else { return }
        let trashed = relativePath.lowercased()
        for (id, host) in Array(researchTables) {
            guard let path = TreeWalk.find(id: id, in: research)?.path?.lowercased(),
                  path == trashed || path.hasPrefix(trashed + "/") else { continue }
            await host.settle(commitOpenEdits: true)
        }
    }

    /// **A file under the project changed on disk**: when it is a Research
    /// asset a figure can read — a table a `research:` formula pins, or a
    /// table, picture or PDF a figure was made from — every window's figure
    /// cards refill (sweep 11-01 S1, #131: the card owners watch
    /// `manifest.research` by identity, which a content change leaves alone),
    /// grid open or not. A Research table open in a grid on it is asked
    /// whether to read it again (`ResearchTableHost.fileMayHaveChanged`), and
    /// a note or card the note door (`ResearchNoteDoor.fileMayHaveChanged`).
    func researchFileMayHaveChanged(at relativePath: String) {
        guard let research = projectStore?.manifest.research else { return }
        let changed = relativePath.lowercased()
        if TreeWalk.first(in: research, where: {
            $0.path?.lowercased() == changed && Self.aFigureCanRead($0)
        }) != nil {
            invalidateFigureCards()
        }
        if let note = researchNoteItem(atPath: relativePath) {
            Task { @MainActor in await researchNoteDoor.fileMayHaveChanged(itemId: note.id, in: self) }
        }
        guard !researchTables.isEmpty else { return }
        for (id, host) in researchTables {
            guard let path = TreeWalk.find(id: id, in: research)?.path,
                  path.lowercased() == relativePath.lowercased() else { continue }
            Task { @MainActor in await host.fileMayHaveChanged() }
        }
    }

    /// Whether a figure can read `item`'s file: a `research:` pin reads a
    /// table, and *Use in document* makes a figure from a table, picture or
    /// PDF (`ProjectStore.useInDocument`), whose card says when it changed.
    private static func aFigureCanRead(_ item: ResearchItem) -> Bool {
        guard item.type == .asset else { return false }
        switch item.kind {
        case .table?, .image?, .pdf?: return true
        case .document?, .audio?, .link?, nil: return false
        }
    }

    /// A synced project-relative path as a URL inside this project, or
    /// `ProjectStoreError.unsafeProjectPath` (tripwire 58;
    /// `ProjectStore.resolvedProjectPath(_:under:)`).
    nonisolated func resolvedProjectPath(_ relative: String) throws -> URL {
        try ProjectStore.resolvedProjectPath(relative, under: projectURL)
    }

    /// The URL a write, copy, move, rename or delete changes
    /// (`ProjectStore.resolvedProjectPathToChange(_:under:)`).
    nonisolated func resolvedProjectPathToChange(_ relative: String) throws -> URL {
        try ProjectStore.resolvedProjectPathToChange(relative, under: projectURL)
    }

    /// `internal` (not `private`) so `ProjectStore+Palette.swift`'s
    /// `paletteCoordinatedWrite(_:to:)` funnel can call it directly for
    /// immediate (non-debounced) coordinated writes — palette card saves
    /// are await-and-done, unlike `scheduleFileSave`'s 750ms debounce.
    /// Expects nothing of the file (`FileExpectation.anything`): the
    /// manuscript's clean render, whose truth is the op log.
    func performFileSave(path: String, text: String) async throws {
        try await performFileSave(path: path, text: text, expecting: .anything)
    }

    /// Test seam: runs on the save path just before the coordinator is
    /// entered — after a door read the file and awaited, before its write
    /// (#138 R3). Nil in production.
    static var beforeCoordinatedWriteForTesting: (() -> Void)?

    /// **The coordinated whole-file write, checked against what the caller
    /// read** (#138 R3). A door reads the file, keeps what it replaces, and
    /// awaits other work before it writes; bytes another program or another
    /// Mac put there meanwhile would be written over unseen. So, inside the
    /// one coordinated write — which holds the write claim, so nothing
    /// coordinated lands between the check and the write — the file is read
    /// and compared with `expecting`; a mismatch writes nothing and throws
    /// `FileSaveError.changedSinceRead` (the door reads again). The
    /// comparison sits inside the block for `writeManifest`'s reason.
    func performFileSave(path: String, text: String, expecting: FileExpectation) async throws {
        let url = try resolvedProjectPathToChange(path)
        Self.beforeCoordinatedWriteForTesting?()
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordError: NSError?
        var saveError: Error?
        coordinator.coordinate(
            writingItemAt: url, options: .forReplacing, error: &coordError
        ) { writeURL in
            do {
                guard expecting.isMet(byFileAt: writeURL) else { throw FileSaveError.changedSinceRead }
                try text.data(using: .utf8)?
                    .write(to: writeURL, options: [.atomic])
            } catch {
                saveError = error
            }
        }
        if let coordError { throw coordError }
        if let saveError { throw saveError }
    }

    /// Coordinated atomic manifest write. Uses the same coordinator as
    /// document writes so external watchers see the change cleanly.
    ///
    /// **It is RAISE-ONLY for `schemaVersion`** (P3b fix round 1, Critical 1).
    /// The manifest is one object rewritten whole from a copy each store read
    /// at open, so a Mac that has this book open when another one narrows it is
    /// holding the old number and its next chapter rename would write the gate
    /// away — from a machine that narrowed nobody and noticed nothing. The
    /// comparison is against what is on disk and it happens INSIDE the
    /// coordinated block, which is what closes the in-process
    /// encode-then-`await` window as well as the two-Mac one. The rule itself
    /// is `ProjectManifest.raising`, spelled once and shared with
    /// `ProjectStore.saveManifest`'s legacy direct path; for every un-narrowed
    /// book it hands back the caller's own bytes untouched.
    ///
    /// **`onlyIfDiskStillHolds` makes it a compare-and-swap** (review M1). A
    /// caller that read the file and is writing it back changed — the schema
    /// raises — passes the bytes it read. If another device's manifest has
    /// landed since, the door writes nothing, stamps no echo and returns
    /// false: written over, those bytes would be lost whole, and stamped as
    /// this window's own echo they would never be adopted either. The check
    /// is made inside the same coordinated block as the write, so nothing
    /// coordinated can land between the two. With no expectation it always
    /// writes and returns true.
    @discardableResult
    public func writeManifest(
        _ data: Data, onlyIfDiskStillHolds expected: Data? = nil
    ) async throws -> Bool {
        await writeManifestWillWrite?()
        let manifestURL = projectURL.appendingPathComponent(ProjectManifest.fileName)
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordError: NSError?
        var writeError: Error?
        // What was actually written — the echo, the shadow and the live store
        // all have to agree with the FILE, not with what the caller handed in.
        var written = data
        // The number that was on disk when this write took its turn, so a
        // manifest from a LATER build can be said out loud rather than
        // silently clamped (fix round 2).
        var foundOnDisk: Int?
        var diskMoved = false
        coordinator.coordinate(
            writingItemAt: manifestURL, options: .forReplacing, error: &coordError
        ) { writeURL in
            do {
                if let expected,
                   (try? Data(contentsOf: writeURL)) != expected {  // adr-0018-ok: project manifest JSON read, not manuscript
                    diskMoved = true
                    return
                }
                foundOnDisk = ProjectManifest.schemaVersion(ofFileAt: writeURL)
                let bytes = ProjectManifest.raising(data, toAtLeast: foundOnDisk)
                written = bytes
                let tmpURL = writeURL.appendingPathExtension("tmp")
                try bytes.write(to: tmpURL, options: [.atomic])
                _ = try FileManager.default.replaceItemAt(writeURL, withItemAt: tmpURL)
                // Stamp the echo synchronously inside the coordinated block,
                // so a presenter callback racing this write can't see a
                // half-updated state. The bytes are exactly what we wrote.
                // (`Document`'s autosave writes off the main actor and so
                // records its bytes as in flight first: `EchoState.writing`.)
                self.lastWrittenManifest = .afterWrite(bytes: bytes)
            } catch {
                writeError = error
            }
        }
        if let coordError { throw coordError }
        if let writeError { throw writeError }
        if diskMoved { return false }

        // **A manifest from a later build was here** (fix round 2). This build
        // has just written its own number over it, which is the only thing it
        // may honestly do — but it has also overwritten a file it could not
        // fully understand, and that is worth a line. The mid-session too-new
        // manifest is a pre-existing gap: `decodeGuardingSchema` guards the
        // OPEN and nothing guards a session already under way.
        if let foundOnDisk, foundOnDisk > ProjectManifest.currentSchemaVersion {
            documentStoreLog.error(
                "manifest at \(self.projectURL.lastPathComponent, privacy: .public) declared schema \(foundOnDisk, privacy: .public), which this build (\(ProjectManifest.currentSchemaVersion, privacy: .public)) cannot read; wrote this build's own number rather than one it could not reopen")
        }

        // A raise that happened at the door has to reach the copy that will be
        // encoded next, or the very next save asks the door to do it again —
        // correct, but it would mean the writer's own store spends the rest of
        // the session disagreeing with the file it is looking at. Raise-only,
        // and capped at this build's own number for `raising`'s reason (fix
        // round 2): a live copy carrying a schema this build cannot reopen
        // would be stamped onto the next save from memory, with the door never
        // consulted. `written` is already clamped; the `min` says the invariant
        // out loud rather than inheriting it.
        if let floor = ProjectManifest.schemaVersion(of: written),
           let live = projectStore {
            let capped = min(floor, ProjectManifest.currentSchemaVersion)
            if live.manifest.schemaVersion < capped {
                live.manifest.schemaVersion = capped
            }
        }

        // Mirror the just-saved manifest into a verified shadow so a later corrupt
        // or truncated `project.maugham.json` can be recovered without a full restore
        // (`ProjectStore.load` falls back to it). Best-effort — never fail the save.
        try? ManifestShadow.write(written, in: projectURL)
        return true
    }

    /// What `raiseTheManifestOnDisk` did.
    enum ManifestRaise {
        /// The raised bytes are on disk.
        case wrote
        /// The manifest already held the number; nothing was written.
        case alreadyRaised
        /// Another device's manifest landed under every attempt; nothing was
        /// written over it. The last one is taken on as any other device's
        /// save is, by the presenter or the next read.
        case keptChanging
    }

    /// **Read the manifest, decide, and write it back only if nobody else
    /// wrote in between** (review M1) — the shape every schema raise takes.
    ///
    /// `decide` is handed the bytes on disk and returns the bytes to write,
    /// or nil when they already carry the number. The write goes through the
    /// one door with what was read as its expectation; when another device's
    /// manifest landed since the read, `readManifest` takes it on and the
    /// decision is made again on top of it — it may already be high enough.
    /// Bounded, because a manifest that changes under every attempt is better
    /// left to the next try than written over: each caller says what giving
    /// up means for it.
    func raiseTheManifestOnDisk(
        _ decide: (Data) throws -> Data?
    ) async throws -> ManifestRaise {
        for _ in 0..<3 {
            let data = try await readManifest()
            guard let raised = try decide(data) else { return .alreadyRaised }
            if try await writeManifest(raised, onlyIfDiskStillHolds: data) {
                return .wrote
            }
        }
        return .keptChanging
    }

    /// **Put the gate back on a NARROWED book that has lost it** (P3b fix
    /// round 1, ruling 2).
    ///
    /// ## Why a door is not enough
    ///
    /// `writeManifest` stops a store from lowering the number. It cannot undo
    /// an old number that is already there: iCloud's conflict pick takes one of
    /// two manifests whole and no Mac is consulted, and every Mac still running
    /// the build before that fix writes the old number without asking. So the
    /// gate needs a second half that does not depend on any particular machine
    /// noticing — and it has one for free, because **narrowing is sticky and
    /// derivable from the signed events by every P3 Mac in the book**. Any of
    /// them can re-assert it, and they will all agree, because they are reading
    /// the same signed records.
    ///
    /// ## The rule, both directions
    ///
    /// A book whose register carries a narrowing permit and whose manifest is
    /// below `ProjectManifest.narrowingSchemaVersion` is raised to it — never
    /// to `currentSchemaVersion`, which would shut permit-capable builds out
    /// of a book that gained nothing they cannot read (ruling R5). **A book with no narrowing permit
    /// is never touched** — no register at all, or a register in which everyone
    /// is still an author of the whole book, means nothing about who may write
    /// what has changed and shutting older Macs out of it would be a gate
    /// nobody asked for. Both halves are pinned byte-for-byte.
    ///
    /// The question is asked of `TrustTable.hasNarrowingPermits`, which reads
    /// every entry of every timeline — never by comparing a rung here
    /// (tripwire 47).
    ///
    /// ## What it will not do
    ///
    /// **It never fails an open and it never throws.** A registry folder that
    /// will not read, a manifest that is not there, a disk that will not take
    /// the write: each is logged and the project opens. A gate is worth less
    /// than the writer's afternoon.
    ///
    /// **It is off the load path.** The resolve happens on a detached task, and
    /// nothing in `Document.load` reaches it — P3a measured that a suspension
    /// point added there reds three tests, and this is project-open work: once
    /// per window, not once per chapter.
    ///
    /// **It is not a root's privilege.** Any P3 Mac in the book may raise the
    /// number, including a reviewer's. The manifest is unsigned and cooperative
    /// — it is not part of what the register vouches for — and the alternative
    /// is a book that stays ungated until its root next opens it.
    func healTheSchemaGateIfNarrowed() async {
        guard !holdsTheSchemaHealForTesting else { return }
        let manifestURL = projectURL.appendingPathComponent(ProjectManifest.fileName)
        guard let onDisk = ProjectManifest.schemaVersion(ofFileAt: manifestURL),
              onDisk < ProjectManifest.narrowingSchemaVersion else { return }

        let projectURL = self.projectURL
        let identities = Document.loadIdentities
        let cache = Document.loadRegistryCache
        let narrowed = await Task.detached(priority: .utility) { () -> Bool in
            guard let resolved = try? TrustResolution.resolveVerified(
                projectURL: projectURL, identities: identities, cache: cache)
            else { return false }
            return resolved.table.hasNarrowingPermits
        }.value
        guard narrowed else { return }

        do {
            // Through the same door as any other save, so the write is
            // coordinated, the echo is stamped and the shadow follows — and
            // only over the bytes it read: a manifest another device saved
            // meanwhile is taken on and raised, never written over (M1). The
            // door's own raise-only rule is a no-op here: these bytes already
            // carry the higher number.
            let target = ProjectManifest.narrowingSchemaVersion
            switch try await raiseTheManifestOnDisk({ data in
                guard let found = ProjectManifest.schemaVersion(of: data),
                      found < target else { return nil }
                return ProjectManifest.raising(data, toAtLeast: target)
            }) {
            case .wrote:
                documentStoreLog.info(
                    "Raised the manifest schema of a narrowed book from \(onDisk, privacy: .public) to \(target, privacy: .public) at \(projectURL.lastPathComponent, privacy: .public)")
            case .alreadyRaised:
                break
            case .keptChanging:
                documentStoreLog.error(
                    "Left the manifest schema of a narrowed book at \(projectURL.lastPathComponent, privacy: .public) unraised: another device's manifest kept landing over it; the next open tries again")
            }
        } catch {
            documentStoreLog.error(
                "Could not raise the manifest schema of a narrowed book at \(projectURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// **A book this build opens is raised to this build's number**
    /// (`ProjectManifest.currentSchemaVersion`; told-not-silent plan 4, Task
    /// 2, for 11; plan 5, R-A, for 12).
    ///
    /// An older build does not know this build's order rules: at 10 it
    /// would reorder told-rule lines (order rule 3) silently, which is the
    /// loss the rule exists to say out loud; at 11 it would match a re-mint
    /// written under order rule 4 by position where this build matches it by
    /// words alone (RULING-72), so the two would show different pages and
    /// this build's "Remove This One" could remove the original there.
    /// `decodeGuardingSchema` already makes an older build refuse a manifest
    /// above its own number, so the whole gate is putting this build's number
    /// on disk before this build writes anything those rules govern.
    ///
    /// `healTheSchemaGateIfNarrowed`'s shape with no register question: every
    /// book this build opens is one this build has opened. If the number on
    /// disk is readable and below this build's number the manifest is
    /// written back through the store's own coordinated door, raised by
    /// `ProjectManifest.raising` and changed in nothing else. A book already
    /// at the number costs one minimal read and no write.
    ///
    /// **Awaited by the open, before it returns** — unlike the heal. A
    /// told-rule line must not reach disk in a book whose gate is not yet
    /// written, and the first `Document.load` comes after the open.
    ///
    /// **It never fails an open and it never throws.** A manifest with no
    /// readable number (a torn write, mid-sync) is left exactly as it is; a
    /// write the disk refuses is logged, and so is a manifest that another
    /// device kept saving over every attempt (it is taken on, never written
    /// over). Either way the book opens and the next open tries again.
    ///
    /// On both paths the live store, where one is wired, is lifted to the
    /// number too (`keepTheLiveStoreAtThisBuildsNumber`), so its next save
    /// carries it.
    ///
    /// **Not holding the gate is told, never silent** (#170 N4): each way
    /// the raise can fail is a fault in the log naming the book, and the
    /// answer says which (`SchemaRaise`). This build still writes its own
    /// rules meanwhile; the live store's next save carries the number and the
    /// next open asks again.
    @discardableResult
    func raiseToThisBuildsNumber() async -> SchemaRaise {
        defer { keepTheLiveStoreAtThisBuildsNumber() }
        let manifestURL = projectURL.appendingPathComponent(ProjectManifest.fileName)
        guard let onDisk = ProjectManifest.schemaVersion(ofFileAt: manifestURL) else {
            documentStoreLog.fault(
                "Left the manifest at \(self.projectURL.lastPathComponent, privacy: .public) unraised: its schema number could not be read; the schema gate is not held")
            return .notHeld(.unreadableNumber)
        }
        guard onDisk < ProjectManifest.currentSchemaVersion else { return .alreadyHeld }
        do {
            // The same door as every other save: coordinated, the echo
            // stamped, the shadow following, and only over the bytes it read
            // (M1): a manifest another device saved meanwhile is taken on and
            // raised, never written over. Its own raise-only rule is a no-op
            // here, since these bytes already carry the higher number. A
            // manifest whose number cannot be read by then is left alone, as
            // at the top.
            let target = ProjectManifest.currentSchemaVersion
            await raiseWillReadAtTheDoorForTesting?()
            // What the door's last read found: the honest answer when it
            // writes nothing (no re-read after it, which could see a third
            // state).
            var foundAtTheDoor: Int?
            switch try await raiseTheManifestOnDisk({ data in
                foundAtTheDoor = ProjectManifest.schemaVersion(of: data)
                guard let found = foundAtTheDoor, found < target else { return nil }
                return ProjectManifest.raising(data, toAtLeast: target)
            }) {
            case .wrote:
                documentStoreLog.info(
                    "Raised the manifest schema from \(onDisk, privacy: .public) to \(target, privacy: .public) at \(self.projectURL.lastPathComponent, privacy: .public)")
                return .raised
            case .alreadyRaised:
                // The door wrote nothing: another device raised it meanwhile,
                // or its number became unreadable at the door (left alone, as
                // at the top; told, as there).
                guard foundAtTheDoor == nil else { return .alreadyHeld }
                documentStoreLog.fault(
                    "Left the manifest at \(self.projectURL.lastPathComponent, privacy: .public) unraised: its schema number could not be read at the write; the schema gate is not held")
                return .notHeld(.unreadableNumber)
            case .keptChanging:
                documentStoreLog.fault(
                    "Left the manifest at \(self.projectURL.lastPathComponent, privacy: .public) unraised: another device's manifest kept landing over it; the schema gate is not held; the next open tries again")
                return .notHeld(.keptChanging)
            }
        } catch {
            documentStoreLog.fault(
                "Could not raise the manifest schema to \(ProjectManifest.currentSchemaVersion, privacy: .public) at \(self.projectURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public); the schema gate is not held")
            return .notHeld(.writeRefused)
        }
    }

    /// What `raiseToThisBuildsNumber` found (#170 N4): whether the number on
    /// disk now gates older builds out, and if not, why.
    enum SchemaRaise: Equatable {
        /// The disk already held this build's number (or a newer one).
        case alreadyHeld
        /// This call wrote it.
        case raised
        /// The gate is not held: older builds can still open the book.
        case notHeld(Reason)

        enum Reason: Equatable {
            /// No number could be read (a torn write, mid-sync): left as it is.
            case unreadableNumber
            /// The disk refused the write.
            case writeRefused
            /// Another device's manifest landed over every attempt.
            case keptChanging
        }
    }

    /// **The live store holds at least this build's number** (plan 4, Task
    /// 2; plan 5, R-A).
    ///
    /// `ProjectStore` re-encodes its own copy on every structural save and
    /// `schemaVersion` is a decoded field carried through that round trip, so
    /// a raise written behind its back would be undone by the next save the
    /// moment the disk said less (`gateOldBuildsOut`'s reason, for 9). Called
    /// by `raiseToThisBuildsNumber` and by `ProjectSession.open` once the two stores
    /// are wired — the session loads its `ProjectStore` before this store
    /// opens, so at the open's own raise there is nobody wired to tell.
    /// Never downwards: a live number above this build's is a newer build's.
    func keepTheLiveStoreAtThisBuildsNumber() {
        if let live = projectStore,
           live.manifest.schemaVersion < ProjectManifest.currentSchemaVersion {
            live.manifest.schemaVersion = ProjectManifest.currentSchemaVersion
        }
    }

    /// Coordinated read for callers outside ProjectStore.
    public func readManifest() async throws -> Data {
        // A manifest held for a structural verb is settled first (m1): read now,
        // the gate or the heal would write the HELD bytes back, the echo would
        // become the held content, and the settle would then conclude that
        // this window wrote last and archive it without ever adopting it.
        while true {
            await waitForStructuralVerbs()
            let data = try coordinatedManifestRead()
            // **Bytes nobody here wrote are taken on before anyone writes them
            // back** (F7 fix round, M2). Both callers — the narrowing gate and
            // the heal — hand what they read to `writeManifest`, which records
            // the bytes it writes as this window's own echo. A manifest from
            // another device whose presenter callback had not yet run would then
            // read as an echo and never be adopted. (What lands AFTER this read
            // is the door's to refuse: `raiseTheManifestOnDisk` writes only
            // over the bytes it read here, review M1.)
            if ManifestEcho.afterWrite(bytes: data) != lastWrittenManifest {
                handleManifestChanged()
            }
            // Held because a verb began in between: wait for that one too.
            if deferredManifest == nil { return data }
        }
    }

    private func coordinatedManifestRead() throws -> Data {
        let manifestURL = projectURL.appendingPathComponent(ProjectManifest.fileName)
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordError: NSError?
        var data: Data?
        var readError: Error?
        coordinator.coordinate(
            readingItemAt: manifestURL, options: [], error: &coordError
        ) { readURL in
            do {
                data = try Data(contentsOf: readURL)  // adr-0018-ok: project manifest JSON read, not manuscript
            } catch {
                readError = error
            }
        }
        if let coordError { throw coordError }
        if let readError { throw readError }
        return data ?? Data()
    }

    /// Read sessions.json from disk via NSFileCoordinator. Returns
    /// `.empty` if the file doesn't exist or doesn't decode.
    public func loadSessionLog() async throws -> SessionLog {
        let logURL = projectURL.appendingPathComponent(".maugham/sessions.json")
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordError: NSError?
        var loaded: SessionLog = .empty
        coordinator.coordinate(
            readingItemAt: logURL, options: [], error: &coordError
        ) { url in
            guard let data = try? Data(contentsOf: url),  // adr-0018-ok: sessions.json read, not manuscript
                  let log = try? {
                      let decoder = JSONDecoder()
                      decoder.dateDecodingStrategy = .iso8601
                      return try decoder.decode(SessionLog.self, from: data)
                  }(),
                  log.schemaVersion <= SessionLog.currentSchemaVersion else {
                loaded = .empty
                return
            }
            loaded = log
        }
        if let coordError { throw coordError }
        return loaded
    }

    /// Append an event by reading the existing log, merging the new event,
    /// and writing back. Coordinated through NSFileCoordinator. Safe under
    /// iCloud divergence — append-only logs union-merge correctly.
    public func appendSessionEvent(_ event: SessionEvent) async throws {
        let scratchDir = projectURL.appendingPathComponent(".maugham")
        try FileManager.default.createDirectory(
            at: scratchDir, withIntermediateDirectories: true)

        let existing = try await loadSessionLog()
        let next = SessionLog.merged(
            existing,
            SessionLog(events: [event]))

        let logURL = projectURL.appendingPathComponent(".maugham/sessions.json")
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordError: NSError?
        var writeError: Error?
        coordinator.coordinate(
            writingItemAt: logURL, options: .forReplacing, error: &coordError
        ) { url in
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(next)
                try data.write(to: url, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let coordError { throw coordError }
        if let writeError { throw writeError }
        MaughamEvent.post(.maughamSessionLogChanged, to: .project(for: projectURL))
    }

    /// Records all the side-effects that must fire when the editor writes
    /// new text into a Document. Keeps `newText` as the pending burst (its
    /// count lands in the project's per-document cache when the burst
    /// settles — `settleWordCount()`), and pings the SessionTracker so the
    /// session starts and its idle timer re-arms on every keystroke.
    ///
    /// **Load-bearing.** This is the single bridge between the editor and
    /// the project-level word/session bookkeeping. Skipping this call (or
    /// any of its three operations) means:
    ///
    /// - `ProjectStore.projectWordCount` returns stale data.
    /// - `DocumentStore.sessionTracker.activeSession` never starts.
    /// - `SessionLog` stays empty (no events appended on idle/quit).
    /// - The status footer's `wordsToday` and `liveSessionWordsNet` show 0.
    ///
    /// The document-first-class refactor (commit `b37609a`, 2026-05-19)
    /// silently lost these calls when text writes moved from EditorHost
    /// into `Document.setFullText`; the regression hid for three days. If
    /// you're considering removing this method or its call site in
    /// `EditorHost`, the same regression returns.
    public func recordEditorTextWrite(
        documentId: String,
        newText: String,
        mode: any WritingMode,
        store: ProjectStore
    ) {
        // **Nothing is counted here** (typing loop plan 1): the whole-document
        // count was 10.9 ms of a 38.4 ms keystroke at 250 KB. The burst's text
        // is kept and counted once, at the trailing edge or by the first
        // reader that needs the total as final (`settleWordCount()`). When it
        // IS counted, it is `wordCount(_:)`, never `metrics(_:)`: metrics runs
        // a whole-document Fountain parse for pageCount that this path
        // discards (2026-06-10 live profile).
        //
        // Another piece's burst is that piece's: settled before this one is
        // taken, so a piece switch inside the delay loses no words.
        if let pending = pendingWordCount, pending.documentId != documentId {
            settleWordCount()
        }
        pendingWordCount = PendingWordCount(
            documentId: documentId, text: newText, mode: mode, store: store)
        // The session takes the total as cached: a session starting on this
        // keystroke starts from the words before the burst, so the burst's
        // words are the session's.
        recordSessionActivity(
            documentId: documentId,
            projectWordCount: store.projectWordCount)
        wordCountBurstGeneration &+= 1
        wordCountSettleScheduler.schedule(wordCountBurstGeneration)
    }

    /// Called by EditorHost on every text change. Records activity with the
    /// SessionTracker and (re)arms the 30-minute idle timer. When the timer
    /// fires without further activity, the session is finalised and appended
    /// to `.maugham/sessions.json`.
    public func recordSessionActivity(
        documentId: String,
        projectWordCount: Int
    ) {
        setLastKnownProjectWordCount(projectWordCount)
        sessionTracker.recordTextChange(
            at: Date(), projectWordCount: projectWordCount)

        idleTimerToken?.cancel()
        let token = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // The burst's words are the session's: counted before the
                // total is read as final.
                self.settleWordCount()
                // `lastKnownProjectWordCount` rather than a value captured
                // here: it is this keystroke's total unless another device's
                // piece arrived or left since, in which case
                // `excludeForeignWords` has moved it and the baseline together.
                if let event = self.sessionTracker.endSessionIfIdle(
                    at: Date(),
                    currentProjectWordCount: self.lastKnownProjectWordCount) {
                    try? await self.appendSessionEvent(event)
                }
            }
        }
        idleTimerToken = token
        DispatchQueue.main.asyncAfter(
            deadline: .now() + SessionTracker.idleThreshold,
            execute: token)
    }

    /// **Another device's words never enter this writer's session** (F7,
    /// Denver's ruling 2026-09-23). An adoption that added or removed pieces
    /// moved the project total by `delta`; the live total and the session's
    /// baseline move together, so `liveSessionWordsNet` and the event the
    /// session ends with count only what was typed here.
    ///
    /// A burst still pending is settled first, by its own difference
    /// (`settleWordCount`), so the typed words land as the writer's whatever
    /// the caller has already done to the cache.
    func excludeForeignWords(_ delta: Int) {
        settleWordCount()
        guard delta != 0, sessionTracker.activeSession != nil else { return }
        lastKnownProjectWordCount += delta
        sessionTracker.shiftBaseline(by: delta)
    }

    /// **Re-read an open Document after its op log changed outside this
    /// writer's hand** (F7 final round, I1) — a co-author's burst syncing in, a
    /// record arriving that lets a held span through or refuses one, *Theirs*,
    /// an admission, a revocation. The ONE way this store calls
    /// `handleExternalLogChange`: the words that arrive or leave that way were
    /// not typed here, so the piece's count moves to what it now holds and the
    /// session's baseline moves with it (`excludeForeignWords`). Without this
    /// the next keystroke's `recordEditorTextWrite` counted the whole text and
    /// the session gained — or lost — another person's words.
    ///
    /// The counts run only when the text CHANGED: this is also the route of
    /// every echo of this Mac's own appends, where `handleExternalLogChange`
    /// returns without touching `displayText`, and an unchanged String compares
    /// equal on its storage without walking it.
    ///
    /// **Only what the re-read itself brought in is excluded** (final round,
    /// N1). The re-read suspends — the burst flush's append, the load — and a
    /// keystroke landing in that window is counted into the session by
    /// `recordEditorTextWrite` AND appears in the text the re-read leaves. The
    /// setter keeps the count cache current, so what it recorded meanwhile is
    /// the cache's own movement, and that much of the difference stays the
    /// writer's.
    func reReadAfterExternalChange(_ document: Document) async throws {
        let path = openDocuments.first { $0.value === document }?.key
        let before = document.displayText
        // The cache must hold what was typed before the re-read, or the
        // burst's words would read as arrived ones.
        settleWordCount()
        let cachedAtEntry = projectStore?.cachedWordCount(for: document.docId)
        // Ruling H: a re-read can re-stamp Option A's arm; the drawn posture
        // follows it in the same turn.
        try await withPostureFollowingReStamp(of: document) {
            try await document.handleExternalLogChange()
        }
        let after = document.displayText
        guard after != before, let path, let store = projectStore else { return }
        // Keystrokes that landed while the re-read was suspended are a
        // pending burst, not yet in the cache: counted now, so the cache's
        // movement below is what they typed.
        settleWordCount()
        let mode = WritingModeFactory.mode(for: path)
        let was = mode.wordCount(before)
        let now = mode.wordCount(after)
        let typedMeanwhile = (store.cachedWordCount(for: document.docId) ?? was)
            - (cachedAtEntry ?? was)
        store.recordWordCount(forDocumentId: document.docId, wordCount: now)
        excludeForeignWords(now - was - typedMeanwhile)
    }

    /// Called from app-quit hook. Finalises any active session immediately
    /// using the most recently observed project word count and appends it
    /// to the log. Best-effort — quit may interrupt the write.
    public func flushSessionOnQuit() async {
        idleTimerToken?.cancel()
        idleTimerToken = nil
        // ⌘Q inside the settle delay: the burst's words are in the event.
        settleWordCount()
        if let event = sessionTracker.endSessionImmediately(
            at: Date(),
            currentProjectWordCount: lastKnownProjectWordCount) {
            try? await appendSessionEvent(event)
        }
    }

    // MARK: - Typed user-content mover (tripwire 14, enforce-by-construction)
    //
    // `relocate(plan:)`, `relocateUserContent(...)`, and `trash(...)` are THE
    // only legal way to move or delete a path the user might be editing
    // (manuscript `.md`/`.fountain`, a Collection piece folder, or a research
    // note/folder). Each runs the close-before-FS-surgery discipline —
    // `document(for:)?.close() + unregister()` for every affected open Document
    // PLUS `flushPendingSave()` for the path-keyed research-note debounce —
    // INTERNALLY, before any FS call, so no caller can forget either half.
    // A pending autosave (manuscript) or debounced research-note write would
    // otherwise land at the OLD path moments after a coordinated move, leaving
    // a phantom file (tripwire 14; findings 1.3 / 1.6). `TripwireGrepTests`
    // forbids raw `FileManager.moveItem`/`moveToTrash`/`String.write(to:` on
    // manuscript / piece-folder paths outside this file + `Document`.
    //
    // INTERNAL non-user-path moves (scratch/staging, `executeCopy` Duplicate,
    // `.maugham/` writes) are deliberately NOT routed here — they don't touch a
    // path the user is editing, so the close/flush discipline doesn't apply.

    /// Execute a `RenamePlan` (rename / reorder of user-editable paths). Phase 1
    /// moves colliding items to scratch; Phase 2 moves scratch items to final
    /// destinations and direct items to their final destinations. Coordinated
    /// through NSFileCoordinator. Closes+unregisters every open Document at a
    /// moved path AND flushes the research-note debounce BEFORE any move
    /// (tripwire 14). The caller saves the manifest afterward (Phase 3).
    public func relocate(plan: RenamePlan) async throws {
        guard !plan.steps.isEmpty else { return }
        try refuseWhileLanding(plan.steps.map(\.oldRelativePath))
        // Every step's two paths came from the manifest (or were derived from
        // it): all resolved inside the project before anything closes or
        // moves, so one unsafe step refuses the whole plan (tripwire 58).
        var resolved: [String: URL] = [:]
        for step in plan.steps {
            for relative in [step.oldRelativePath, step.newRelativePath] {
                resolved[relative] = try resolvedProjectPathToChange(relative)
            }
        }

        // Close+unregister+flush every affected user-editable path before the
        // coordinated moves. The 750ms autosave on an open Document (or a
        // queued research-note `scheduleFileSave`) would otherwise race the
        // move and re-create the file at the OLD path — same race class as
        // renameStructureItem / renamePiece, surfaced here when a binder
        // reorder renumbers multiple siblings at once. Docs re-load via
        // EditorHost.loadDocumentIfNeeded when the writer re-selects them.
        await closeFlushAndUnregister(
            affectedPaths: plan.steps.map(\.oldRelativePath))
        await relocateWillMove?()

        let scratchDir = projectURL.appendingPathComponent(".maugham/scratch")
        try FileManager.default.createDirectory(
            at: scratchDir, withIntermediateDirectories: true)

        // Every completed move in execution order, so a mid-plan throw can
        // unwind: a half-executed plan otherwise strands files at new paths
        // (or in scratch) while the caller's manifest rewrite — Phase 3 —
        // never runs (2026-07-19 sweep W5).
        var completed: [(from: URL, to: URL)] = []
        defer {
            // Best-effort cleanup of empty scratch dir (both exit paths).
            if let contents = try? FileManager.default
                .contentsOfDirectory(atPath: scratchDir.path),
               contents.isEmpty {
                try? FileManager.default.removeItem(at: scratchDir)
            }
        }
        do {
            // Phase 1: move colliding items to scratch with unique names.
            var scratchMap: [(scratchURL: URL, finalRelativePath: String)] = []
            for step in plan.scratchSteps {
                let oldURL = resolved[step.oldRelativePath]!
                let scratchURL = scratchDir.appendingPathComponent(UUID().uuidString)
                try await coordinatedMove(from: oldURL, to: scratchURL)
                completed.append((oldURL, scratchURL))
                scratchMap.append((scratchURL, step.newRelativePath))
            }

            // Phase 2a: direct (non-colliding) renames.
            for step in plan.directSteps {
                let oldURL = resolved[step.oldRelativePath]!
                let newURL = resolved[step.newRelativePath]!
                try await coordinatedMove(from: oldURL, to: newURL)
                completed.append((oldURL, newURL))
            }

            // Phase 2b: scratch items to final destinations.
            for entry in scratchMap {
                let finalURL = resolved[entry.finalRelativePath]!
                try await coordinatedMove(from: entry.scratchURL, to: finalURL)
                completed.append((entry.scratchURL, finalURL))
            }
        } catch {
            // Unwind in reverse, best-effort — a file the unwind can't
            // restore is no worse off than before this change.
            for (from, to) in completed.reversed() {
                try? await coordinatedMove(from: to, to: from)
            }
            throw error
        }

        // Phase 3: caller saves the manifest.
    }

    /// Relocate user-editable content whose move can't be expressed as a flat
    /// `RenamePlan` — e.g. a Collection piece's two-phase temp-suffix folder
    /// swap, or a research note plus its sibling `<slug>_assets/` folder. Runs
    /// the close-before-FS-surgery discipline for every `affectedPath`
    /// (close+unregister open Documents, flush the research-note debounce)
    /// BEFORE invoking `perform`, which does the bespoke FS surgery. This keeps
    /// the tripwire-14 discipline structural while letting each caller preserve
    /// its own collision-avoidance / asset-folder logic.
    ///
    /// `affectedPaths` are project-relative; for a folder move, pass the open
    /// manuscript path(s) inside it (the ones that could be in `openDocuments`).
    /// The flush is path-agnostic (it drains the whole research-note scheduler),
    /// so research notes anywhere under a moved folder are covered.
    public func relocateUserContent(
        affectedPaths: [String],
        perform: () async throws -> Void
    ) async throws {
        try refuseWhileLanding(affectedPaths)
        await closeFlushAndUnregister(affectedPaths: affectedPaths)
        await relocateWillMove?()
        try await perform()
    }

    /// Move a user-editable path (and its descendants) into the project trash.
    /// Closes+unregisters any open Document at `relativePath` and flushes the
    /// research-note debounce BEFORE the trash move (tripwire 14), then delegates
    /// to `trashStore.moveToTrash`. `TrashStore` lives on `ProjectStore`, so it's
    /// passed in; this is the only blessed trash entry point for user content.
    /// `landing` is a landing's own token, for the new piece it takes back.
    @discardableResult
    public func trash(
        relativePath: String,
        using trashStore: TrashStore,
        itemMetadata: Data,
        originalParentId: String?,
        originalIndex: Int,
        displayTitle: String,
        subject: TrashSubject,
        landing: UUID? = nil
    ) async throws -> TrashEntry {
        try refuseWhileLanding([relativePath], landing: landing)
        await settleResearchTablesBeingTrashed(at: relativePath)
        await closeFlushAndUnregister(affectedPaths: [relativePath])
        return try await trashStore.moveToTrash(
            fileRelativePath: relativePath,
            itemMetadata: itemMetadata,
            originalParentId: originalParentId,
            originalIndex: originalIndex,
            displayTitle: displayTitle,
            subject: subject,
            trashedBy: await Self.trashedByLabel(in: projectURL))
    }

    /// **Who this Mac is, in the words a trash entry records** (F7 final
    /// round, M1 — Denver's ruling that a piece trashed on another device
    /// closes with a notice naming who moved it).
    ///
    /// The name this book's register gives this Mac's writer — the label, and
    /// the machine's own name beside it when the two differ — so another Mac
    /// reads the same words People & Devices shows it. A book with no record
    /// of this Mac (keyless, or not yet written) falls back to the machine's
    /// own name. A DISPLAY string, never an identity (tripwire 35): nothing
    /// reads it back to decide anything. The register is read off the main
    /// actor; a read that fails costs the label, never the trash.
    static func trashedByLabel(in projectURL: URL) async -> String {
        let identities = Document.loadIdentities
        let cache = Document.loadRegistryCache
        let machine = thisMacsName
        let named: String? = await Task.detached(priority: .userInitiated) {
            guard let registry = try? TrustResolution.resolveVerified(
                projectURL: projectURL, identities: identities, cache: cache).registry,
                  let me = registry.person(identities.author.fingerprint)
            else { return nil }
            return me.ownName.isEmpty || me.ownName == me.label
                ? me.label : "\(me.label) (\(me.ownName))"
        }.value
        return named ?? machine
    }

    /// The shared close-before-FS-surgery primitive. For each affected
    /// project-relative path: close+unregister the open Document (if any) so
    /// its autosave can't re-create the file at the old path. Then flush the
    /// path-keyed research-note debounce ONCE so a queued `scheduleFileSave`
    /// can't land at an old path post-move. Both halves run BEFORE any caller
    /// FS surgery — this is what makes tripwire 14 unbypassable. The flush is
    /// best-effort (`try?`): a flush failure must not abort the move.
    private func closeFlushAndUnregister(affectedPaths: [String]) async {
        for path in affectedPaths {
            if let openDoc = openDocuments[path] {
                await openDoc.close()
                openDocuments.removeValue(forKey: path)
                rememberClosedProvenance(of: openDoc)
            }
        }
        // Drain the research-note debounce so no pending save lands at the old
        // path after the move. A flush failure must not abort the move (the FS
        // surgery still needs to proceed), but — per the M1.1 de-`try?`
        // discipline — it must NOT be swallowed silently: record it so a lost
        // last-edit before a move leaves a forensic trace.
        do {
            try await flushPendingSave()
        } catch {
            documentStoreLog.error(
                "closeFlushAndUnregister: pre-move flushPendingSave failed; proceeding with the move (a pending research-note save may be lost): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - A piece withdrawn for its promotion (shell p4 Task 11)

    /// **The promotion closes only what it moves** (shell p4 Task 11, call 6).
    /// It used to `close()` this whole store — every open `Document` drained,
    /// every figure closed, the presenter removed — and neither a success nor
    /// a failure reopened it, so the Collection window went on over a dead
    /// store: typing in another piece reached no op log, and a peer's sync
    /// was never seen. Now the piece's own `Document` is flushed, closed and
    /// unregistered here (the typed mover's close, `closeFlushAndUnregister`),
    /// its path is held until `returnFromPromotion`, and nothing else is
    /// touched: the presenter stays installed throughout (its staging-move
    /// callbacks find no open `Document` at the moved path and nothing to do).
    @discardableResult
    func withdrawForPromotion(path: String) async -> PromotionHold {
        let hold = PromotionHold(path: path)
        // A hold already standing on this path is another promotion's: never
        // replaced, so that promotion's return stays its own (fix round 1,
        // M1). The entry point refuses a second promotion before it gets here.
        if withdrawn[path] == nil {
            withdrawn[path] = PathHoldState(token: hold.token, why: .promotion)
        }
        await closeFlushAndUnregister(affectedPaths: [path])
        return hold
    }

    /// The promotion is over, success or failure: the path is given back,
    /// every load that waited on it goes on, and `withdrawalReturns` moves so
    /// an editor left on the closed `Document` loads again — the piece the
    /// rollback put back, or nothing, if the piece is now a reference. **Only
    /// by the hold that took it**: a return carrying another promotion's
    /// token gives back nothing (fix round 1, M1).
    func returnFromPromotion(_ hold: PromotionHold) {
        guard withdrawn[hold.path]?.token == hold.token else { return }
        giveBack(hold.path)
    }

    private func giveBack(_ path: String) {
        guard let state = withdrawn.removeValue(forKey: path) else { return }
        withdrawalReturns &+= 1
        for load in state.waiting { load.resume() }
    }

    // MARK: - A new piece withdrawn for its landing

    /// **A new piece is its landing's alone until the landing is over** (#175
    /// I3). The binder lists it while its pictures are still being kept, and an
    /// editor that opened it then put the words without them in the op log: the
    /// landing found other words than its own, and sent the piece to the Trash
    /// under the writer's cursor. Called where the row is added, before
    /// anything waits, so no load can come first. `landing` is the landing's
    /// own token: with it `loadManuscript` lets the landing's load through.
    func withdrawForLanding(path: String, by landing: UUID) {
        guard withdrawn[path] == nil else { return }
        withdrawn[path] = PathHoldState(token: landing, why: .landing)
    }

    /// Landed or taken back: what `landing` holds is given back, and an editor
    /// waiting on it opens the piece, or finds it gone. Nothing where it holds
    /// nothing, so a landing that failed before it had a path may call it too.
    func landingIsOver(_ landing: UUID) {
        for path in withdrawn.filter({ $0.value.token == landing }).keys { giveBack(path) }
    }

    /// A landing writes at the path it was given, so nobody but `landing`
    /// moves or trashes a new piece, or a folder it is in, until it has
    /// landed. Asked by the three movers, and by a promotion, which stages the
    /// piece's file itself, before anything closes.
    func refuseWhileLanding(_ paths: [String], landing: UUID? = nil) throws {
        for (held, hold) in withdrawn where hold.why == .landing && hold.token != landing {
            guard paths.contains(where: { held == $0 || held.hasPrefix($0 + "/") }) else { continue }
            if let refusal = refusalWhileHeld(path: held, title: nil, landing: landing) { throw refusal }
        }
    }

    /// Why `path` may not be loaded now; nil where nobody holds it but `landing`.
    private func refusalWhileHeld(path: String, title: String?, landing: UUID?) -> (any ManuscriptWithdrawn)? {
        guard let hold = withdrawn[path], hold.token != landing else { return nil }
        switch hold.why {
        case .promotion:
            return ManuscriptBeingPromoted(title: title, path: path, manifest: projectStore?.manifest)
        case .landing:
            let listed = projectStore.flatMap { TreeWalk.first(in: $0.manifest.structure, where: { $0.path == path }) }?.title
            return ManuscriptBeingImported(title: title ?? listed ?? (path as NSString).lastPathComponent)
        }
    }

    /// Whether a promotion or a landing holds `path` now.
    func isWithdrawn(path: String) -> Bool {
        withdrawn[path] != nil
    }

    /// How many loads wait on `path`'s hold now — what a test reads to know
    /// a waiter has reached the wait, without a clock.
    func loadsWaiting(path: String) -> Int {
        withdrawn[path]?.waiting.count ?? 0
    }

    /// **A load of `path` waits while it is held** — the statement
    /// gate's shape (`ProjectStore.lockStatementOpen`) for a manuscript: a
    /// `Document` loaded mid-promotion would register at a path whose file is
    /// staged away, and re-create it there. Returns at once when nothing holds
    /// it. Never a timer: the promotion's or the landing's `defer` resumes it.
    func waitWhileWithdrawn(path: String) async {
        guard withdrawn[path] != nil else { return }
        await withCheckedContinuation { (load: CheckedContinuation<Void, Never>) in
            withdrawn[path]?.waiting.append(load)
        }
    }

    /// Whether `path` still names a manuscript this store's book holds — a
    /// loose document, never a reference's link file (a promotion that
    /// succeeded turned the piece into one).
    func pathNamesAManuscript(_ path: String) -> Bool {
        guard let projectStore else { return true }
        return TreeWalk.first(in: projectStore.manifest.structure, where: {
            $0.path == path && $0.type == .document && $0.pieceKind != .reference
        }) != nil
    }

    /// **The door every manuscript load by path passes** (shell p4 Task 11
    /// fix round 1, I1). The hold above protected `EditorHost` alone; Replace
    /// and Replace All, a figure's relabel, the wiki-link rename sweep, a
    /// piece's first render and every MCP read transient-loaded the held path
    /// — appending to an op log the promotion leaves behind and rendering a
    /// stray `.md` beside the link file, or blocking the rollback's move-back.
    /// Here a held path is refused (`ManuscriptBeingPromoted`: a writer says
    /// it, a reader skips it), and a load that was already reading when the
    /// promotion took the path — or that outlived a promotion which turned the
    /// path into a reference's — is closed and refused rather than handed
    /// out. `TripwireGrepTests.test_everyManuscriptLoadPassesThePromotionDoor`
    /// counts every other `Document.load(` in production.
    ///
    /// A path a new piece's landing holds is refused the same way
    /// (`ManuscriptBeingImported`), except to that landing, which passes its
    /// token as `landing`.
    static func loadManuscript(
        path: String, title: String? = nil, url: URL, actor: DeviceActor, session: String,
        presenter: NSFilePresenter?, recovery: DocumentRecoveryMode? = nil,
        editingAnyway: Bool = false, landing: UUID? = nil,
        through store: DocumentStore?
    ) async throws -> Document {
        if let held = store?.refusalWhileHeld(path: path, title: title, landing: landing) { throw held }
        let returnsBefore = store?.withdrawalReturns
        let doc: Document
        if let recovery {
            doc = try await Document.load(url: url, actor: actor, session: session,
                                          presenter: presenter, recovery: recovery)
        } else {
            // `editingAnyway`: the writer's Edit Anyway over a locked chapter
            // (RULING-71, `DocumentStore.editAnyway(docId:)`). Only the editor
            // passes it; every other caller waits as before.
            doc = try await Document.load(url: url, actor: actor, session: session,
                                          presenter: presenter,
                                          editingAnyway: editingAnyway)
        }
        guard let store else { return doc }
        if let held = store.refusalWhileHeld(path: path, title: title, landing: landing) {
            await doc.close()
            throw held
        }
        if store.withdrawalReturns != returnsBefore && !store.pathNamesAManuscript(path) {
            await doc.close()
            throw ManuscriptBeingPromoted(title: title, path: path, manifest: store.projectStore?.manifest)
        }
        return doc
    }

    /// Coordinated atomic write of `text` to `fileURL`. Used by the research
    /// asset-rename path to rewrite a just-moved note's internal `_assets/`
    /// refs through NSFileCoordinator (not a raw `String.write`). Call only
    /// from inside a `relocateUserContent(perform:)` closure for user content.
    public func coordinatedWrite(text: String, to fileURL: URL) async throws {
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordError: NSError?
        var writeError: Error?
        coordinator.coordinate(
            writingItemAt: fileURL, options: .forReplacing, error: &coordError
        ) { writeURL in
            do {
                try text.data(using: .utf8)?.write(to: writeURL, options: [.atomic])
            } catch {
                writeError = error
            }
        }
        if let coordError { throw coordError }
        if let writeError { throw writeError }
    }

    /// Coordinated copy of a file or folder. Used by Duplicate.
    public func executeCopy(from sourceURL: URL, to destinationURL: URL) async throws {
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordError: NSError?
        var copyError: Error?
        coordinator.coordinate(
            readingItemAt: sourceURL, options: [],
            writingItemAt: destinationURL, options: .forReplacing,
            error: &coordError
        ) { readURL, writeURL in
            do {
                try FileManager.default.copyItem(at: readURL, to: writeURL)
            } catch {
                copyError = error
            }
        }
        if let coordError { throw coordError }
        if let copyError { throw copyError }
    }

    /// Coordinated move of a file or folder. Wraps NSFileCoordinator's
    /// reading + writing pair for the source/destination. Public so the bespoke
    /// user-content movers (piece-folder swap, research-asset rename) can run
    /// their FS surgery coordinated AND through the typed mover — call it only
    /// from inside a `relocateUserContent(perform:)` closure, never raw.
    public func coordinatedMove(from sourceURL: URL, to destinationURL: URL) async throws {
        let coordinator = NSFileCoordinator(filePresenter: presenter)
        var coordError: NSError?
        var moveError: Error?
        coordinator.coordinate(
            writingItemAt: sourceURL, options: .forMoving,
            writingItemAt: destinationURL, options: .forReplacing,
            error: &coordError
        ) { fromURL, toURL in
            do {
                try FileManager.default.moveItem(at: fromURL, to: toURL)
            } catch {
                moveError = error
            }
        }
        if let coordError { throw coordError }
        if let moveError { throw moveError }
        await Self.afterCoordinatedMoveForTesting?(sourceURL, destinationURL)
    }

    /// Test seam: runs once a `coordinatedMove` has landed, before the
    /// bespoke move's next step (#145: a save held between a piece
    /// reorder's two phases). Nil in production.
    static var afterCoordinatedMoveForTesting: (@MainActor (URL, URL) async -> Void)?

    private func persistUIState(_ state: UIState) async {
        do {
            try state.write(toProject: projectURL)
        } catch {
            // UI state is best-effort; log but don't surface to user.
        }
    }

    // MARK: - Document registry

    /// Open `Document` instances keyed by manuscript-relative path. Populated
    /// by `EditorHost` when it loads a document, cleared when the editor
    /// switches away. The presenter routes external change callbacks through
    /// this registry to the owning Document.
    private var openDocuments: [String: Document] = [:]

    /// The session's safety-net record (RULING-69), set by
    /// `ProjectSession.open`; weak, the session owns it. Each registered
    /// document reports to it.
    @ObservationIgnored weak var unexplainedLosses: UnexplainedLossStore?
    /// The session's identity-fallback counts, set by `ProjectSession.open`;
    /// weak, the session owns it. Read by Project Settings; documents find
    /// it by their project folder (`IdentityFallbackCounter.counter(forProjectKey:)`).
    @ObservationIgnored weak var identityFallbacks: IdentityFallbackCounter?

    /// The recovery pane's read-only partial view is refused. Whoever asks the
    /// registry takes the answer for the whole chapter (publishing, Claude's
    /// reads, search, checks); a chapter it does not hold is read from its op
    /// log, which says so when a history file can't be read.
    public func register(document: Document, for path: String) {
        guard !document.isReadOnlyRecovery else {
            documentStoreLog.error("a partial view of \(path, privacy: .public) was not registered as its open document")
            return
        }
        openDocuments[path] = document
        // The safety net: a merge into this open document that takes words
        // off its page with nothing to explain it records them here.
        document.unexplainedLossSink = { [weak self] losses in self?.unexplainedLosses?.record(losses) }
        // **The words a piece holds when it opens were not typed in this
        // session** (F7 second fix round, m3). The count cache may not hold
        // this piece at all — another device's piece whose op log had not
        // synced when the manifest was adopted, or whose words arrived while
        // it was closed — and the first keystroke would then record its whole
        // count as the writer's. Counting it here, and moving the session's
        // baseline by whatever that changed, leaves the first keystroke with
        // only what it typed.
        //
        // A burst pending for another piece is settled first, so its words
        // are in the cache before this piece's `prior` is read.
        settleWordCount()
        if let store = projectStore {
            let count = WritingModeFactory.mode(for: path).wordCount(document.displayText)
            let prior = store.cachedWordCount(for: document.docId) ?? 0
            store.recordWordCount(forDocumentId: document.docId, wordCount: count)
            excludeForeignWords(count - prior)
        }
        // **A load is how this window finds out somebody is waiting** (signed
        // op log P2b, spec §4.1). The counts are a property of a load, and
        // registering is the one moment a finished load becomes visible to
        // anything outside the editor — so the sheet's *at project open*
        // trigger is here rather than on a timer or a poll of the folder.
        // Nothing is posted when nothing is held, which is every ordinary
        // project.
        announcePendingHistory(of: document)
        // An open document answers for itself (the union's rule); its closed
        // entry is dropped so the only one it can ever get back is the live
        // provenance it carries when it closes.
        forgetClosedProvenance(ofDocId: document.docId)
    }

    /// Device fingerprints this store has already announced as waiting.
    ///
    /// What makes the post *once per stranger* rather than once per callback.
    /// Never emptied: a device announced and then admitted must not be
    /// announced again when another of its files syncs in, and a device the
    /// writer said *Not now* to is the window's business (`dismissed`), not
    /// this store's.
    private var announcedPendingDevices: Set<String> = []

    // MARK: - A registry change arriving (P3b review, Important #1)

    /// The register as this window last settled it — every record's name and
    /// modification time (`TrustResolution.signatureEntries`), or nil before
    /// the open recorded one. `invalidateTrust` records it, because every verb
    /// of this Mac's own that writes a record calls that verb afterwards, so a
    /// presenter callback for one of those writes finds nothing new.
    private var settledRegistry: [String: String]?

    /// Record the register as it stands now as the one this window has
    /// settled on.
    func noteRegistrySettled() {
        settledRegistry = Dictionary(
            TrustResolution.signatureEntries(of: projectURL)
                .map { ($0.file, $0.stamp) },
            uniquingKeysWith: { _, last in last })
    }

    /// How many times a registry change re-judged the open documents. Test
    /// only: an echo must leave it where it was.
    private(set) var registrySettlesForTesting = 0

    /// **Is this change something another Mac wrote?** — pure, so both
    /// directions are pinned with no folder.
    ///
    /// No change at all is an echo. So is a change to THIS device's own device
    /// record alone: that is `RegistryPresence.declareActor` adding a key this
    /// Mac minted mid-session (F6), which moves no verdict here — this device's
    /// own keys read as its own whatever its record says. Anything else — a
    /// person record, a claim, an event, another device's record — may move a
    /// verdict and is not an echo.
    nonisolated static func registryChangeIsAnEcho(
        before: [String: String], after: [String: String], myDevice: String
    ) -> Bool {
        let changed = Set(before.keys).union(after.keys)
            .filter { before[$0] != after[$0] }
        let mine = "\(RegistryDirectory.devices.rawValue)/\(myDevice).json"
        return changed.allSatisfy { $0 == mine }
    }

    private var _registryChangeScheduler: DebounceScheduler<Int>?
    private var registryChangeScheduler: DebounceScheduler<Int> {
        if let existing = _registryChangeScheduler { return existing }
        let scheduler = DebounceScheduler<Int>(delay: .milliseconds(500)) { [weak self] _ in
            await self?.registryChanged()
        }
        _registryChangeScheduler = scheduler
        return scheduler
    }

    /// Removed Elsewhere's re-derivation when a let-go record arrives. Built on
    /// first use for the same reason as the registry's scheduler.
    private var _letGoRefreshScheduler: DebounceScheduler<Int>?
    private var letGoRefreshScheduler: DebounceScheduler<Int> {
        if let existing = _letGoRefreshScheduler { return existing }
        let scheduler = DebounceScheduler<Int>(delay: .milliseconds(500)) { [weak self] _ in
            await self?.projectStore?.refreshRemovedElsewhere()
        }
        _letGoRefreshScheduler = scheduler
        return scheduler
    }

    /// Run a pending let-go refresh now rather than after the debounce — for a
    /// test that has just delivered the callback.
    func flushLetGoRefreshForTesting() async {
        await _letGoRefreshScheduler?.flush()
    }

    /// Run a pending presenter announcement now rather than after the
    /// debounce — for a test that has just delivered an op-log callback.
    func flushPendingAnnounceForTesting() async {
        await _pendingAnnounceScheduler?.flush()
    }

    /// Run a pending registry settle now rather than after the debounce —
    /// for a test that has just delivered the callback.
    func flushRegistryChangeForTesting() async {
        await _registryChangeScheduler?.flush()
    }

    /// **A record another Mac wrote has landed: judge again.** `admit`'s own
    /// third act — forget every table, re-read every open document, say so —
    /// because a record that syncs in AFTER the lines it vouches for changes
    /// their verdict without any op-log file changing, and until this route
    /// existed such a line stayed held until another op landed or the book was
    /// reopened. Off the typing path (it runs from the presenter, debounced),
    /// and never for this Mac's own writes (`registryChangeIsAnEcho`).
    private func registryChanged() async {
        let current = Dictionary(
            TrustResolution.signatureEntries(of: projectURL)
                .map { ($0.file, $0.stamp) },
            uniquingKeysWith: { _, last in last })
        let before = settledRegistry ?? [:]
        if Self.registryChangeIsAnEcho(
            before: before, after: current,
            myDevice: Document.loadIdentities.author.fingerprint) {
            settledRegistry = current
            return
        }
        registrySettlesForTesting += 1
        invalidateTrust()
        for document in everyOpenDocument() {
            do { try await reReadAfterExternalChange(document) }
            catch {
                documentStoreLog.error(
                    "re-read after a registry change failed for \(document.docId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        MaughamEvent.postAdmissionSettled(projectURL: projectURL)
    }

    /// The presenter's path to `announcePendingHistory`, coalesced.
    ///
    /// A device syncing into this project delivers one callback per FILE, and a
    /// device that has written as several actors across several chapters is
    /// several files landing within a second or two of each other. The
    /// newcomer guard already collapses that to one post *per fingerprint*, but
    /// a phone and an iPad arriving together would still be two — so the
    /// presenter's side waits a second and asks once for whatever the burst
    /// turned out to contain. Built lazily for `DebounceScheduler`'s own reason:
    /// it captures the store.
    ///
    /// `register`'s path is deliberately NOT debounced: a document finishing
    /// its load is one event, the writer is looking at that document now, and a
    /// second of silence before the question would be a second of them reading
    /// a draft that is quietly missing somebody's notes.
    /// Built on first use rather than `lazy`, which `@Observable` refuses, and
    /// on the `_inboxStore` idiom this class already uses for the same reason.
    private var _pendingAnnounceScheduler: DebounceScheduler<String>?
    private var pendingAnnounceScheduler: DebounceScheduler<String> {
        if let existing = _pendingAnnounceScheduler { return existing }
        let scheduler = DebounceScheduler<String>(delay: .seconds(1)) { [weak self] _ in
            guard let self else { return }
            // The closed documents the burst touched, re-classified off the
            // main actor (carry C4), then every open one it touched announced.
            self.reclassifyPendingClosedDocuments()
            let open = self.pendingAnnounceDocIds
            self.pendingAnnounceDocIds = []
            for docId in open.sorted() {
                guard let document = self.document(forDocId: docId) else { continue }
                self.announcePendingHistory(of: document)
            }
        }
        _pendingAnnounceScheduler = scheduler
        return scheduler
    }

    /// Tell this project's windows that a device is waiting — **only when a
    /// fingerprint nothing has announced yet turns up**.
    ///
    /// The predicate is `provenance`, never the registry: pending exists only
    /// relative to a chain this device belongs to (decision B3), and the load
    /// has already asked that question once. Asking it again here would be a
    /// second opinion about who is a stranger.
    ///
    /// **Two guards, and the second is the review's Important 3.** A bare
    /// `pendingLines > 0` posts on EVERY external-change callback — including
    /// this device's own typing echoes, which is what the echo guard in
    /// `handleExternalLogChange` exists for — and each post costs the receiving
    /// window a detached `TrustResolution.resolveVerified`: a folder read plus
    /// a P256 verification per record. For as long as anything was pending, the
    /// writer's own keystrokes drove a registry re-verification per burst,
    /// which is tripwire 3's shape.
    ///
    /// **Whether a new fingerprint is really a STRANGER is deliberately not
    /// decided here.** `AdmissionDecision.requests` is the one authority on
    /// that — it answers no request for a fingerprint carrying any person
    /// record — and it already runs on the receiving side. Answering the same
    /// question here would put a verified registry read back on the keystroke
    /// path in order to duplicate a rule living one hop away. So this narrows
    /// the post to *something not seen before is held*, and the window decides
    /// whether there is anything to ask about.
    private func announcePendingHistory(of document: Document) {
        // **Strangers only** (P3a Task 5's D5). The load stamps which of the
        // held devices this book has no person record for, using the table it
        // already resolved — so the narrowing costs this path nothing, and the
        // rule is `Registry.isStrangerDevice`'s, asked once, in Core. A line
        // held because its signer's permit is one this build cannot judge
        // belongs to an ADMITTED device: announcing it would put an Admit…
        // sheet in front of the writer about somebody already in the book.
        let waiting = Set((document.provenance?.pendingStrangersByDevice ?? [:])
            .filter { $0.value > 0 }.keys)
        let newcomers = waiting.subtracting(announcedPendingDevices)
        // **And §4.5's question, which this path was silent about** (P3b Task 7
        // fix round 1, C2). The sheet had no trigger that fired in the piece
        // case at all: the narrowing above is to STRANGERS, and a person who
        // may write some of this book is not one. So the question was only
        // ever reachable at a project open, which is to say it was never shown
        // to anybody mid-session.
        //
        // **Off the load's own stamp, so this path reads no folder**
        // (tripwire 3's shape, and the review's Important 3 that narrowed this
        // function). `Document.startedAPiece` is decided by the walk that just
        // ran; whether there is anything to ASK about — is this Mac the root
        // that could answer it, has the writer already closed it — stays the
        // receiving window's question, where the verified read already lives.
        //
        // **Its own memory, never `announcedPendingDevices`.** That set is
        // keyed by FINGERPRINT and is never emptied, so folding a piece
        // question into it would silence the admission question about the same
        // device for the life of the store — and one writer opening a second
        // chapter is a second question, which a fingerprint cannot tell from
        // the first.
        let started = Set(
            document.startedAPiece.map { pieceQuestionKey($0, document.docId) })
        // **The memory is read only where there is a question to ask about**
        // (fix round 3, minor 6). `closedPieceQuestions` parses this device's
        // whole per-book memory, and this function runs on every load and on
        // every external-change callback — which includes this device's own
        // typing echoes. A book with no piece question pays nothing.
        let unasked: Set<String>
        if started.isEmpty {
            unasked = []
        } else {
            let closed = Set(closedPieceQuestions().map {
                pieceQuestionKey($0.person, $0.docId)
            })
            unasked = started.subtracting(announcedPieceQuestions)
                .subtracting(closed)
        }
        guard !newcomers.isEmpty || !unasked.isEmpty else { return }
        announcedPendingDevices.formUnion(newcomers)
        announcedPieceQuestions.formUnion(unasked)
        MaughamEvent.postAdmissionRequested(projectURL: projectURL)
    }

    /// The (holder, piece) pair a piece question is asked once per.
    ///
    /// A person is a device fingerprint and carries no slash, so the first
    /// separator splits them — `OpLogDeviceState`'s own key shape, kept the
    /// same so the two memories are read the same way.
    private nonisolated func pieceQuestionKey(
        _ person: String, _ docId: String
    ) -> String { "\(person)/\(docId)" }

    /// Piece questions this store has already asked the window about.
    ///
    /// Separate from `announcedPendingDevices` for the reason stated above: one
    /// is about a DEVICE and the other about a device and a PIECE, and folding
    /// them would make the first silence the second.
    private var announcedPieceQuestions: Set<String> = []

    public func unregister(path: String) {
        if let closing = openDocuments.removeValue(forKey: path) {
            rememberClosedProvenance(of: closing)
        }
    }

    public func document(for path: String) -> Document? {
        openDocuments[path]
    }

    public func document(forDocId docId: String) -> Document? {
        openDocuments.values.first(where: { $0.docId == docId })
    }

    // MARK: - Admission (signed op log P2b, spec §4.1)

    /// **Let a device into this book, and apply what it had waiting** — the one
    /// production path behind the admission sheet's Admit.
    ///
    /// Three acts, and the order is the contract:
    ///
    /// 1. `RegistryAdmission.admit` writes the person record, signed by this
    ///    Mac's author key, and remembers the label (decision B2). It refuses
    ///    rather than writing a record nobody accepts — this Mac not being a
    ///    root here, or the device already being under another root — and the
    ///    refusal is thrown, never swallowed: a sheet that closed on a write
    ///    that did not happen is exactly the silence RULING-7 forbids.
    /// 2. Every open document's store and the inbox forget the table they
    ///    resolved, so the next read judges by the registry as it now stands.
    ///    The signature check inside `OpLogStore.trust` would usually notice
    ///    the folder changed; saying so outright is what makes spec §4.1's
    ///    *the held ops apply immediately* a fact rather than a hope about a
    ///    modification time.
    /// 3. Every open document re-reads its log, so the notes appear in the
    ///    draft the writer is looking at rather than the next time they open
    ///    it. The re-read is the ordinary external-change path — nothing about
    ///    admission rewrites a line.
    ///
    /// The write runs off the main actor: it is a folder read, a P256
    /// signature and a verified re-read, and this class is `@MainActor`.
    ///
    /// **`permit` is which rung the sheet let them in at** (P3 spec §7.1). It
    /// defaults to the whole book, which is what every P2 admission meant and
    /// what the sheet still asks for until P3b gives it a control — so this
    /// signature widening moves nothing about an existing book.
    ///
    /// The mark is `seenPositions`: where this Mac had read to in their streams
    /// when it let them in. **For an admission it is informational**, because
    /// an `admitted` event's permit governs everything the person ever wrote on
    /// both sides of its mark (`PermitTimeline.opening(before:)`, and the
    /// reason is that a stranger's held lines are SEEN, so they would otherwise
    /// fall to the book-author default the moment she was admitted as a
    /// reviewer). It is load-bearing for a RE-admission of somebody revoked,
    /// which `RegistryAdmission` mints as `readmitted` for exactly that reason.
    @discardableResult
    public func admit(
        device fingerprint: String, label: String, ownName: String,
        permit: Permit = .bookAuthor
    ) async throws -> PersonRecord {
        let projectURL = self.projectURL
        let author = Document.loadIdentities.author
        let cache = Document.loadRegistryCache
        let memory = Document.loadAdmissionMemory
        // Refused rather than recorded short, for the revocation's reason: a
        // re-admission's mark is where the new permit STARTS, so a mark that
        // came back empty over an unreadable chapter would put everything that
        // person ever wrote under the permit they are being let back in with —
        // a demotion at the door, reaching back through the book.
        let mark = try await seenMarkOrRefuse(forPerson: fingerprint)
        // **What this act will actually install** (Task 1's review, Minor 7).
        // `RegistryAdmission.admit` over a person already standing here writes
        // no event and moves no permit — it is a rename at most, and their own
        // stored role goes back into their record. Asked of the permit this
        // caller HANDED rather than of the one that will be written, the two
        // prices below would be paid for an act that writes neither: a walk of
        // every op-log file in the book, and a schema raise that shuts older
        // builds out of a book nobody has narrowed. So the question is asked
        // once, in Core, and the answer decides both.
        let installing = try await permitThisAdmissionInstalls(
            asked: permit, for: fingerprint)
        // **A narrowing admission takes the book's photograph too** (P3b
        // Task 1). Letting somebody in as a reviewer narrows the book exactly
        // as demoting somebody does, so it carries the same
        // `UnsignedSnapshot`; a book-author admission — which is every
        // admission before this milestone — sweeps nothing and writes no such
        // field.
        var unsigned: PermitMark?
        if let installing {
            unsigned = try await sweptUnsignedSnapshot(
                for: installing, act: .admission)
            // **And it gates older builds out of the book, before the event**
            // (P3b Task 3). Letting somebody in as a reviewer narrows the book
            // exactly as demoting somebody does, so it owes the same gate — and
            // an admission that narrows nobody never reaches it and leaves the
            // manifest untouched.
            try await gateOldBuildsOut(before: installing, act: .admission)
        }
        let record = try await Task.detached(priority: .userInitiated) {
            try RegistryAdmission.admit(
                device: fingerprint, label: label, ownName: ownName,
                role: permit.wireRole, scope: permit.wireScope,
                pieces: permit.wirePieces, mark: mark, unsigned: unsigned,
                in: projectURL, by: author, cache: cache, memory: memory)
        }.value

        invalidateTrust()
        for document in everyOpenDocument() {
            do { try await reReadAfterExternalChange(document) }
            catch {
                documentStoreLog.error(
                    "re-read after admitting \(DeviceCode.short(fingerprint), privacy: .public) failed for \(document.docId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        MaughamEvent.postAdmissionSettled(projectURL: projectURL)
        return record
    }

    /// Forget every resolved trust table in this project, so the next read of
    /// anything builds a fresh one.
    ///
    /// The ONE verb for it, because an admission that reached some readers and
    /// not others is a book where the same key is trusted in the editor and a
    /// stranger in the Inbox. The inbox is refreshed rather than merely
    /// invalidated: its rows carry a byline resolved from the table, and a row
    /// already on screen would otherwise go on saying *not yet admitted* about
    /// a device that now has a name.
    func invalidateTrust() {
        noteRegistrySettled()
        // Every posture this window holds was answered off the table being
        // forgotten here (P3c Task 2).
        postureTrustChanged()
        for document in everyOpenDocument() { document.opStore.invalidateTrust() }
        // **And the closed pieces' words** (F7 final round, I1). The derived
        // cache keys on op-log file mtimes, and a trust change moves no file:
        // after *Theirs*, an admission or a revocation the same log derives to
        // different words, so the cache is dropped and every closed piece is
        // recounted — off this call, one table for the pass, none of it in the
        // writer's session (`recountFromOpLogs`). Open pieces are counted by
        // the re-read that follows every call of this verb.
        // **And the figures** (R-6a-6): a figure's derived table is keyed by
        // its files and the registry, never by trust, so a changed table
        // drops every line; each open figure's store forgets its table too,
        // and the open figures re-read and re-render off this call.
        figureTrustChanged()
        if let store = projectStore {
            store.derivedCache.invalidateAll()
            // A statement's log derives to different words too.
            store.noteStatementTextChanged()
            store.recountFromOpLogs(ProjectStore.collectDocuments(in: store.manifest.structure))
        }
        // **And the closed pieces' held lines** (carry C4): the same log
        // holds different lines under a changed table — a revocation refuses
        // a span that was pending, an admission applies one — so the closed
        // map is re-swept, off this call.
        closedTrustEpoch += 1
        sweepClosedProvenance()
        // Only when one already exists: this is also called from `open`, where
        // building an inbox store to tell it to forget nothing would be a
        // whole subsystem started by a no-op.
        guard let inbox = _inboxStore else { return }
        inbox.invalidateTrust()
        Task { await inbox.refresh() }
    }

    /// All currently-open `Document` instances. Used by `ProjectStore` for
    /// cross-project task aggregation (it sums their `tasksVersion`s into
    /// the aggregation cache key, and calls `tasks(filter:)` on each).
    /// Closed documents are out-of-scope for this read — their inline tasks
    /// only surface after the user opens the doc. Pane-created project-scope
    /// tasks live in `.maugham/ops/__project__.jsonl` and are read via
    /// `ProjectStore.projectTasksOpLog()` instead.
    public func allOpenDocuments() -> [Document] {
        Array(openDocuments.values)
    }

    /// **Every open `Document` a trust change must reach** — the manuscript
    /// registry and the statements a pane holds open (shell p3 final wave,
    /// I4). A statement is deliberately in no registry here
    /// (`StatementEditorHost`), so a loop over `allOpenDocuments()` alone
    /// left an open intent judging by the old table and showing the old
    /// words until reopened. The one spelling: forgetting a table, re-reading
    /// after a trust change and re-stamping a posture all iterate this
    /// (`TrustReReadsStatementsTests`' census).
    func everyOpenDocument() -> [Document] {
        allOpenDocuments() + (projectStore?.liveStatementDocuments ?? [])
    }
}

/// One promotion's hold on its piece's path (`withdrawForPromotion`): only
/// the hold that took a path gives it back (`returnFromPromotion`).
struct PromotionHold: Equatable {
    let path: String
    let token = UUID()
}

/// A held path's hold and the loads waiting for it.
struct PathHoldState {
    enum Why { case promotion, landing }
    let token: UUID
    let why: Why
    var waiting: [CheckedContinuation<Void, Never>] = []
}

/// What `DocumentStore.loadManuscript` refuses a held path with, whoever holds
/// it: a reader skips the piece and a writer says why.
protocol ManuscriptWithdrawn: LocalizedError {}

/// **A new piece an import has not finished with**
/// (`DocumentStore.withdrawForLanding`).
struct ManuscriptBeingImported: ManuscriptWithdrawn, Equatable {
    let title: String
    var errorDescription: String? {
        "\u{201C}\(title)\u{201D} is still being imported \u{2014} try again in a moment."
    }
}

/// **A manuscript a promotion is moving** (`DocumentStore.loadManuscript`):
/// a writer refuses and says this; a reader skips the piece.
public struct ManuscriptBeingPromoted: ManuscriptWithdrawn, Equatable {
    public let title: String?
    /// The piece's own noun (shell closing A9): a script in a Collection
    /// says "script"; `.piece` with no project or no such piece.
    let noun: PieceNoun
    init(title: String?, path: String? = nil, manifest: ProjectManifest? = nil) {
        self.title = title
        self.noun = manifest.map { manifest in
            PieceNoun.of(path.flatMap { path in TreeWalk.first(in: manifest.structure, where: { $0.path == path }) },
                         in: manifest)
        } ?? .piece
    }
    public var errorDescription: String? {
        if let title {
            return "\u{201C}\(title)\u{201D} is being promoted to its own project \u{2014} try again in a moment."
        }
        return "This \(noun.singular) is being promoted to its own project \u{2014} try again in a moment."
    }
}

extension DocumentStore: ProjectFolderPresenterDelegate {

    public func presenterDidChangeSubitem(at url: URL) {
        switch MaughamSidecarPath.classify(url: url, projectURL: projectURL) {

        case .manifest:
            handleManifestChanged()

        case .opLog(let docId):
            // **A statement's log moved** — a peer's sync, a merge, or our own
            // append (no `Document` here holds one, so nothing else notices a
            // closed statement change). One bump; readers re-derive by token.
            //
            // **While a pane holds it open, the open `Document` re-reads**,
            // through the manuscript's own re-read (`reReadAfterExternalChange`
            // → `Document.handleExternalLogChange`: un-bursted typing flushed
            // first, the merged log re-derived, the display recomputed — which
            // reaches the pane's editor through its one binding and
            // `EditorSurface`'s one `applyExternalText`). Without it the pane
            // kept the stale paragraphs, and the writer's next keystroke in a
            // paragraph a peer had changed wrote over the peer's words, or a
            // sequence op from the stale order dropped their paragraph (shell
            // plan 3 Task 4 fix 2, item 5). A statement is in no registry here,
            // so the re-read's word count is skipped (no path), as it should be.
            // Our own flush is the re-read's echo (nothing new): no bump, so
            // the corkboard's index does not restart per burst; a foreign
            // arrival bumps once it is applied.
            if let store = projectStore,
               store.manifest.statements.contains(where: { $0.id == docId }) {
                if let live = store.openStatementDocument(id: docId) {
                    Task { @MainActor in
                        let applied = live.externalChangesApplied
                        try? await self.reReadAfterExternalChange(live)
                        if live.externalChangesApplied != applied { store.noteStatementTextChanged() }
                    }
                } else {
                    store.noteStatementTextChanged()
                }
            }
            // **A figure's stream** (report plan 6a Task 7): the cache forgets
            // it, an open figure re-reads, and it and every table whose
            // formulas name it re-render — debounced, since a device arrives
            // as a burst. The arm below still runs (no `Document` holds a
            // figure, so it is the closed arm): the project's note listing
            // hears of it, and the stream is re-swept for held lines like any
            // other the manifest lists (`sweptDocIds` carries the figures) —
            // an OPEN figure answers for itself in `heldLines()` and is
            // skipped by that pass.
            if DocumentClass.isFigureDocId(docId) {
                figureStreamChanged(docId)
            }
            if let doc = document(forDocId: docId) {
                Task { @MainActor in
                    // The merge announces `.maughamAnnotationsChanged` itself,
                    // past its echo guard: this callback also fires on our OWN
                    // appends, and announcing here would put a project-wide
                    // walk on every typing burst (M3 P2 Task 9).
                    try? await self.reReadAfterExternalChange(doc)
                    // **A stranger's file arriving through sync** (spec §4.1's
                    // second trigger). The re-read above is what discovers it,
                    // and the same predicate guards the post as at register
                    // time — a fingerprint nothing has announced yet, never the
                    // shape of a filename — so this stays silent on every one
                    // of our own appends. Debounced, because a device arrives
                    // as a burst of files rather than as one.
                    self.pendingAnnounceDocIds.insert(docId)
                    self.pendingAnnounceScheduler.schedule(docId)
                }
            } else {
                // **The document is not open, so nothing else can notice.**
                // A peer device's note arriving through sync used to end
                // exactly here — the `if` above resolved nothing and the arm
                // returned — while the board's open-notes column and the
                // queue's project scope both count notes in closed pieces.
                // No echo to guard against: this window appends nothing to a
                // log it has not opened.
                MaughamEvent.postAnnotationsChanged(
                    docId: docId, projectURL: projectURL)
                // **And its held lines are re-counted** (carry C4): a
                // stranger's span syncing into a chapter nobody has open is
                // exactly what the closed map exists to see. Coalesced by the
                // same debounce as the open arm, so a device arriving as a
                // burst of files is one pass.
                closedReclassifyPending.insert(docId)
                pendingAnnounceScheduler.schedule(docId)
            }

        case .checkpoints:
            MaughamEvent.post(.maughamCheckpointAdded, to: .project(for: projectURL))

        case .registry:
            // A record arrived — or this Mac wrote one. Debounced, because a
            // device syncing in delivers several records at once, and decided
            // after the wait by `registryChanged`, which is where an echo of
            // this Mac's own write is told apart from somebody else's record.
            registryChangeScheduler.schedule(0)

        case .letGo:
            // A device's let-go record — another Mac emptied its Trash, or
            // this Mac just did. Removed Elsewhere is re-derived (its file
            // reads run off the main actor), debounced because a sync delivers
            // a burst of callbacks. Nothing here is on the typing path: a
            // let-go is written only by a permanent deletion.
            letGoRefreshScheduler.schedule(0)

        case .translationRounds:
            // A round ledger changed on disk — a sync arrival or a restore
            // (our own verbs' writes echo here too, harmlessly): the edition
            // rows re-read on the event they already hear (#155 L5).
            MaughamEvent.postTranslationRoundChanged(projectURL: projectURL)

        case .otherProjectFile(let relativePath):
            // Manuscripts live alongside research notes and binder content
            // outside `.maugham/`. The registry's path-keyed lookup is the
            // authoritative way to recognize a manuscript here — anything
            // not registered is research, binder metadata, or user-dropped
            // files. A Research table open in a grid is told (report plan 8b
            // Task 7: an outside change is read again, never overwritten), and
            // a Research asset a figure can read refills the figure cards.
            researchFileMayHaveChanged(at: relativePath)
            guard let doc = document(for: relativePath) else { return }
            let projectRoot = projectURL
            Task { @MainActor in
                let mdURL = projectRoot.appendingPathComponent(relativePath) // local-path: the presenter's own sub-item, relative to this project — a file event, not a synced field
                guard let data = try? Data(contentsOf: mdURL),  // adr-0018-ok: sanctioned external-change detector — .md bytes handed to handleExternalDiskChange; op log stays authoritative
                      let diskText = String(data: data, encoding: .utf8)
                else { return }
                try? await doc.handleExternalDiskChange(diskMd: diskText)
            }

        case .notebook:
            // A notebook's record changed: another Mac's read arriving (or
            // this Mac's own write echoing, harmlessly). The tree's notebook
            // lines read the records again (`NotebookReadingModifier`).
            MaughamEvent.postNotebookRecordChanged(projectURL: projectURL)

        case .inbox(_, _):
            // A capture (or a Mac-side status transition) landed in `.maugham/inbox/`.
            // Refresh is a direct call — deliberately NOT a notification (ADR 0021).
            Task { @MainActor in
                await inboxStore.refresh()
                // Poke the transcription worker on ANY inbox change, not just
                // `.audio` file events: a new audio capture surfaces as both an
                // `.m4a` and a manifest row, arriving as separate sync events in
                // either order. If the audio file event fires before its manifest
                // row exists, an audio-only trigger would scan, find nothing
                // eligible, and never re-run. The worker filters to eligible
                // audio internally, so non-audio pokes are cheap no-ops.
                transcriptionWorker.onInboxChanged()
            }

        case .sessionLog, .uiState, .conflictBackup, .scratch, .pending, .trash,
             .publishTemplate, .publishStyles, .publishConfig, .publishAsset,
             .publishBuild, .publicationsLog, .publicationSnapshot, .exports,
             .researchTable, .researchVersion, .researchNote, .renderIds, .unknownSidecar,
             .outsideProject:
            // No presenter routing today. Each case has a named owner in
            // `Maugham/Stores/AREA.md`; wiring one up is "add a case branch"
            // rather than "extend a string cascade".
            return
        }
    }

    public func presenterDidObserveDirectoryChange() {
        // Phase 1e doesn't react to directory-level changes; the per-file
        // callbacks handle our cases. Phase 2+ may use this for binder
        // refresh on external file additions.
    }

    private func handleManifestChanged() {
        let manifestURL = projectURL.appendingPathComponent(ProjectManifest.fileName)
        guard let data = try? Data(contentsOf: manifestURL) else { return }  // adr-0018-ok: project manifest JSON read, not manuscript

        // Content-hash echo guard (findings 1.2 + O2). If the disk content
        // matches what we last wrote, loaded at open or adopted below, this
        // callback is an echo — NOT an external change. A content hash (not a
        // whole-second-truncated timestamp) means a same-second external change
        // is still detected (O2).
        let diskEcho = ManifestEcho.afterWrite(bytes: data)
        if diskEcho == lastWrittenManifest {
            return
        }

        // Decoded through the OPEN's own guard. A torn write is not a manifest
        // at all and is ignored until the whole file lands. A manifest from a
        // LATER build is refused rather than adopted: this build would decode
        // it lossily and its next structural save would drop whatever it could
        // not represent. Its bytes are archived so they outlive that save
        // (`writeManifest` logs the overwrite) — the pre-F7 behaviour, kept for
        // the one case where this window cannot honestly take the file on.
        let incoming: ProjectManifest
        do {
            incoming = try ProjectManifest.decodeGuardingSchema(data)
        } catch let tooNew as ProjectManifest.SchemaTooNewError {
            documentStoreLog.error(
                "manifest at \(self.projectURL.lastPathComponent, privacy: .public) arrived at schema \(tooNew.found, privacy: .public), which this build (\(tooNew.supported, privacy: .public)) cannot read; kept this window's copy and archived the incoming one")
            archiveManifestForConflict(data: data)
            lastWrittenManifest = diskEcho
            return
        } catch {
            return
        }
        // **Held, not adopted, while a structural verb is running** (F7 fix
        // round, I1). Several verbs copy part of the structure, await file
        // surgery and then write the copy back, so an adoption that landed in
        // that wait would be undone and the incoming manifest lost with nothing
        // archived. The echo is left alone, so the bytes still read as someone
        // else's when `structuralVerbsSettled` decides who wrote last. A
        // manifest that arrives on top of one already held is the later outside
        // write, which makes the held one its loser.
        if let live = projectStore, live.structuralVerbDepth > 0 {
            if let superseded = deferredManifest, superseded != data {
                archiveManifestForConflict(data: superseded)
            }
            deferredManifest = data
            return
        }
        lastWrittenManifest = diskEcho
        // A piece the incoming manifest no longer lists stops counting now,
        // rather than at the next sweep (carry C4). In memory, no disk.
        pruneClosedProvenance(keepingDocIdsOf: incoming)

        // **Adopt it** (F7, 2026-09-23). The master spec: "Last-writer-wins;
        // the loser is `.maugham/conflicts/manifest-<ts>.json`." Until this fix
        // the handler archived the INCOMING manifest and never assigned the
        // live one, so another Mac's chapter never appeared here and this
        // window's next structural save wrote its stale copy over it — the
        // winner archived and the loser kept. Now the copy this window held is
        // the loser. A headless store has no live copy, so nothing can lose.
        if let live = projectStore {
            let adoption = live.adoptExternalManifest(incoming)
            if adoption.replacedSomething,
               let loser = try? ProjectManifest.encodeForDisk(adoption.previous) {
                archiveManifestForConflict(data: loser)
            }
            if adoption.overUnsavedChange {
                documentStoreLog.error(
                    "adopted another device's manifest at \(self.projectURL.lastPathComponent, privacy: .public) over a structural change of this window's own that never reached disk; that change is in .maugham/conflicts/")
            }
            // The verified shadow mirrors the manifest this window now holds,
            // so a later corrupt file recovers to it and not to the copy it
            // just replaced. Best-effort, as at every save.
            try? ManifestShadow.write(data, in: projectURL)
            // Another device's pieces arriving or leaving moved the project's
            // total, and none of those words were typed here.
            excludeForeignWords(adoption.wordCountDelta)
            letGoOfPiecesMovedElsewhere(adoption, store: live)
            // A figure record that arrived, moved piece or changed name or
            // path: its stream is judged again and its render follows.
            figureRegistryAdopted(
                from: adoption.previous.figures ?? [], to: adoption.adopted.figures ?? [])
        }
        // A piece that moved or a statement that arrived is a document whose
        // CLASS may have changed, and whose writers may have (P3c Task 2).
        postureManifestAdopted(incoming)

        // **A manifest that arrived from somewhere else is the other half of
        // the gate's problem** (P3b fix round 1, ruling 2). This is the path an
        // iCloud conflict pick and a pre-fix Mac's save both come down, and
        // either can have landed a number below this build's on a book that has
        // been narrowed. Raise-only, narrowed-only, never blocking: whichever
        // copy lost has already been archived above.
        Task { [weak self] in await self?.healTheSchemaGateIfNarrowed() }
    }

    /// **Settle a manifest held while a structural verb ran** (F7 fix round,
    /// I1). Called by `ProjectStore.endStructuralVerb` as the outermost verb
    /// finishes, which is after its save. Three outcomes:
    ///
    /// - The file is what this window last wrote: the verb saved AFTER the
    ///   held manifest arrived, so this window is the later writer and the held
    ///   manifest is the loser. It is archived and the window keeps its own.
    /// - The file is still the held manifest: the verb wrote nothing (it threw,
    ///   or had nothing to save), so the held manifest is adopted now.
    /// - The file is something newer again: the held one lost to that later
    ///   outside write and is archived, and the newer one is taken on the
    ///   ordinary way.
    ///
    /// A genuine concurrent structural edit is settled last-writer-wins, as the
    /// master spec says; nothing here merges.
    func structuralVerbsSettled() {
        settleScheduled = false
        // A verb that began between the schedule and now keeps the hold; its
        // own end schedules the next settle.
        if let live = projectStore, live.structuralVerbDepth > 0 { return }
        defer { resumeSettleWaiters() }
        guard let held = deferredManifest else { return }
        deferredManifest = nil
        let manifestURL = projectURL.appendingPathComponent(ProjectManifest.fileName)
        guard let disk = try? Data(contentsOf: manifestURL) else {  // adr-0018-ok: project manifest JSON read, not manuscript
            archiveManifestForConflict(data: held)
            return
        }
        if ManifestEcho.afterWrite(bytes: disk) == lastWrittenManifest {
            documentStoreLog.info(
                "another device's manifest arrived at \(self.projectURL.lastPathComponent, privacy: .public) while a structural change was being written here; this window wrote last, so the incoming one is in .maugham/conflicts/")
            archiveManifestForConflict(data: held)
            return
        }
        if disk != held {
            archiveManifestForConflict(data: held)
        }
        handleManifestChanged()
    }

    /// Called by `ProjectStore.endStructuralVerb` as the outermost verb ends.
    /// The settle runs on the NEXT main-actor turn rather than inside the
    /// verb's `defer` (F7 second fix round, m2): a verb that rolls its own
    /// change back in a `catch` after a failed save does so synchronously on
    /// the throw, so deferring one turn lets that rollback land BEFORE a held
    /// manifest is adopted — otherwise the rollback would write the verb's old
    /// fields onto the manifest another device just wrote.
    func scheduleStructuralSettle() {
        guard !settleScheduled else { return }
        settleScheduled = true
        Task { @MainActor [weak self] in self?.structuralVerbsSettled() }
    }

    /// Suspend until no structural verb is running and any held manifest has
    /// been settled. `readManifest` waits here, so the narrowing gate and the
    /// heal never read — and then write back — a manifest that is being held
    /// (F7 second fix round, m1). Not for use from inside a structural verb:
    /// the verb would wait for itself.
    func waitForStructuralVerbs() async {
        while (projectStore?.structuralVerbDepth ?? 0) > 0 || settleScheduled {
            await withCheckedContinuation { settleWaiters.append($0) }
        }
    }

    private func resumeSettleWaiters() {
        let waiting = settleWaiters
        settleWaiters = []
        for waiter in waiting { waiter.resume() }
    }

    /// **A piece open here that another device moved or trashed** (F7 fix
    /// round, Denver's rulings 2026-09-23).
    ///
    /// Each such Document stops rendering its `.md` at once — its file is no
    /// longer at the path it holds, and a flush there would put a phantom back
    /// (tripwire 14) — and leaves the registry, so a presenter callback for the
    /// old path finds nothing. Closing it then flushes its last keystrokes into
    /// the op log, which belongs to the piece wherever it now lives.
    ///
    /// - **Moved or renamed:** the editor follows on its own, because its
    ///   reload is keyed on the item's path (tripwire 22) and the adoption just
    ///   changed that path.
    /// - **Gone from the structure:** the editor has no item to show and takes
    ///   no more keystrokes, and the writer is told. Trash is named only when
    ///   Trash holds the piece, and then so is WHO moved it there — the
    ///   entry's `trashedBy`, which this build records when it trashes (F7
    ///   final round, M1); an entry without one says "another device".
    private func letGoOfPiecesMovedElsewhere(
        _ adoption: ManifestAdoption, store: ProjectStore
    ) {
        var closing: [Document] = []
        for moved in adoption.moved {
            if let doc = openDocuments.removeValue(forKey: moved.oldPath) {
                doc.stopRendering()
                closing.append(doc)
                rememberClosedProvenance(of: doc)
            }
        }
        var trashedOpen: [ManifestAdoption.Removed] = []
        for removed in adoption.removed {
            if let doc = openDocuments.removeValue(forKey: removed.oldPath) {
                doc.stopRendering()
                closing.append(doc)
                trashedOpen.append(removed)
            }
        }
        guard !adoption.removed.isEmpty || !closing.isEmpty else { return }
        let projectURL = self.projectURL
        let anyRemoved = !adoption.removed.isEmpty
        Task { @MainActor [weak store] in
            for doc in closing { await doc.close() }
            // **Absence is not trash** (F7 second fix round, I-B). A piece can
            // leave the structure without going to Trash — an older build
            // saving its stale window over this book drops every piece it never
            // saw — so Trash is named only where Trash actually holds it, and
            // the window's list is refreshed so the promise can be kept.
            var entries: [TrashEntry] = []
            if anyRemoved, let store {
                entries = (try? await store.trashStore.list()) ?? store.trashEntries
                store.trashEntries = entries
            }
            for removed in trashedOpen {
                let trashed = entries.first { Self.entry($0, holds: removed.id) }
                MaughamEvent.postNotice(
                    trashed.map {
                        Self.trashedElsewhereNotice(title: removed.title, by: $0.trashedBy)
                    } ?? Self.removedElsewhereNotice(title: removed.title),
                    projectURL: projectURL)
            }
        }
    }

    /// Whether a trash entry is the deletion of the structure item `id`. The
    /// entry's metadata is the item as it stood, so its own `id` field says.
    private static func entry(_ entry: TrashEntry, holds id: String) -> Bool {
        struct Probe: Decodable { let id: String }
        return (try? JSONDecoder().decode(Probe.self, from: entry.itemMetadata))?.id == id
    }

    /// The sentence the writer reads when a piece they had open was moved to
    /// Trash on another device. It names who moved it when the trash record
    /// says (`TrashEntry.trashedBy`), and "another device" when it does not —
    /// an entry an older build wrote. Static so a test can read the words.
    static func trashedElsewhereNotice(title: String, by who: String?) -> String {
        guard let who, !who.isEmpty else {
            return "“\(title)” was moved to Trash on another device, so it has been closed here. It can be restored from Trash."
        }
        return "“\(title)” was moved to Trash by \(who) on another device, so it has been closed here. It can be restored from Trash."
    }

    /// The sentence for a piece that left the binder WITHOUT going to Trash.
    /// It names what happened to the binder and not who did it, in Removed
    /// Elsewhere's own words (review M6): the archived outline cannot tell a
    /// stale outline another device saved from an addition that lost a
    /// last-writer-wins race, so no device is blamed. The way back is *Removed
    /// Elsewhere*, below the binder (Denver's ruling, 2026-09-24): the adoption
    /// that closed it has just archived the outline that held it, which is what
    /// that list reads (`RemovedElsewhere`), so the promise holds from this
    /// moment.
    static func removedElsewhereNotice(title: String) -> String {
        "“\(title)” left the binder when two devices\u{2019} outlines crossed, so it has been closed here. Its words are still in this book, and it is not in Trash — restore it from Removed Elsewhere, below the binder."
    }

    private func archiveManifestForConflict(data: Data) {
        let conflictsDir = projectURL.appendingPathComponent(".maugham/conflicts")
        try? FileManager.default.createDirectory(
            at: conflictsDir, withIntermediateDirectories: true)
        let backupURL = conflictsDir
            .appendingPathComponent(ManifestConflictArchive.fileName(for: Date()))
        // LOG (sync, non-throwing context): this is the conflict backup — the
        // *loser* of a cloud manifest conflict, i.e. the safety net itself. A
        // swallowed `try?` would let that safety net vanish silently on a write
        // error, exactly when it's needed. Surface the failure.
        do { try data.write(to: backupURL, options: [.atomic]) }
        catch {
            documentStoreLog.error(
                "conflict-backup write failed at \(backupURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// **What a save expects the file to hold as it writes** (#138 R3): the
/// bytes its door read at the start of this save. Checked inside
/// `DocumentStore.performFileSave`'s coordinated write.
enum FileExpectation: Equatable {
    /// No check: the manuscript's clean render (`scheduleFileSave`), whose
    /// truth is the op log — an outside `.md` edit is discarded by design.
    case anything
    /// The file holds bytes whose `ContentHash.of` is this.
    case bytesHashing(String)
    /// There was no file at the read (a note door save that makes it).
    case absent

    /// Whether the file at `url` is what was expected — read plainly: the
    /// caller is inside the coordinated write, which holds the claim.
    func isMet(byFileAt url: URL) -> Bool {
        switch self {
        case .anything:
            return true
        case .absent:
            return !FileManager.default.fileExists(atPath: url.path)
        case .bytesHashing(let hash):
            guard let data = try? Data(contentsOf: url) else { return false } // adr-0018-ok: a Research file's bytes compared before its save; not manuscript
            return ContentHash.of(data) == hash
        }
    }
}

/// Why `performFileSave(path:text:expecting:)` wrote nothing.
enum FileSaveError: Error, Equatable, LocalizedError {
    /// The file no longer held what the save's door read: something outside
    /// Maugham wrote it in between.
    case changedSinceRead

    var errorDescription: String? {
        switch self {
        case .changedSinceRead: return "it changed outside Maugham while it was being saved."
        }
    }
}
