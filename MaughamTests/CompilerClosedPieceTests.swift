import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A check or round whose piece closes mid-run** (#155 E1, L1; decisions D1
/// and D2).
///
/// ADR 0035 encourages clicking around the tree, and a tree click closes the
/// open piece. The run was never told: `finish` parsed against a document that
/// was gone, dropped every anchored finding, minted nothing, and still filed
/// the near-empty report and moved the marker. These tests drive the
/// PRODUCTION environment over a project on disk — only the subprocess and its
/// config file are substituted — and close the piece the way `EditorHost`
/// does (`close()`, then `unregister(path:)`) between the send and the answer.
@MainActor
final class CompilerClosedPieceTests: XCTestCase {

    private var temporaries: [URL] = []

    override func tearDown() async throws {
        Document.segmentSealThresholdForTesting = nil
        for url in temporaries { try? FileManager.default.removeItem(at: url) }
        temporaries = []
    }

    // MARK: - Fixtures

    /// Records what it was sent and holds every turn open until `release`.
    @MainActor
    private final class HeldRunner: CompilerRunner {
        private(set) var sends: [String] = []
        var isRunning = false
        var sessionEpoch = 1
        var lastTurnTiming: RunTiming?
        var onSend: (() -> Void)?
        private var held: CheckedContinuation<CompilerRunEvent, Never>?

        func send(message: String, systemPreamble: String?) async -> CompilerRunEvent {
            sends.append(message)
            isRunning = true
            onSend?()
            return await withCheckedContinuation { held = $0 }
        }

        func release(_ event: CompilerRunEvent) {
            isRunning = false
            let continuation = held
            held = nil
            continuation?.resume(returning: event)
        }

        func cancelCurrentRun() {
            release(.failed(.sessionDied(detail: CompilerRunFailure.Detail.cancelled)))
        }
        func shutdown() {
            release(.failed(.sessionDied(detail: CompilerRunFailure.Detail.sessionShutDown)))
        }
        func setPartialHandler(_ handler: (@MainActor (String) -> Void)?) {}
        func setProgressHandler(_ handler: (@MainActor (RunProgress) -> Void)?) {}
    }

    private final class Box<T> {
        var value: T
        init(_ value: T) { self.value = value }
    }

    private struct Harness {
        let orchestrator: CompilerOrchestrator
        let diagnostics: DiagnosticsStore
        let document: Document
        let store: ProjectStore
        let documentStore: DocumentStore
        let root: URL
        let docPath: String
    }

    private static let docId = "ch-1"
    private static let lane = CompilerOrchestrator.ActivePass(
        id: "pass-line", name: "Line", editorName: "Gould", brief: nil)

    private func makeHarness(
        runner: HeldRunner,
        mayRunRound: (@MainActor (String) async -> Bool?)? = nil,
        isQuitting: @escaping @MainActor () -> Bool = { false }
    ) async throws -> Harness {
        let root = TestTemp.root.appendingPathComponent("CompilerClosedPiece-\(UUID())")
        temporaries.append(root)
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("manuscript"),
                               withIntermediateDirectories: true)
        let docPath = "manuscript/ch1.md"
        try "The fog came.\n\nIt stayed for three days.\n".write(
            to: root.appendingPathComponent(docPath), atomically: true, encoding: .utf8)
        let chapter = StructureItem(id: Self.docId, title: "Chapter 1", type: .document,
                                    path: docPath)
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [chapter], research: [])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: root.appendingPathComponent("project.maugham.json"))

        let store = try await ProjectStore.load(from: root)
        let documentStore = try await DocumentStore.open(url: root)
        store.documentStore = documentStore
        let document = try await Document.load(
            url: root.appendingPathComponent(docPath),
            device: "test-mac", session: "s", presenter: nil)
        documentStore.register(document: document, for: docPath)

        let device = DeviceSlug.make(from: "test-mac")
        let diagnostics = DiagnosticsStore(projectRoot: root, device: device)
        let configURL = root.appendingPathComponent("compiler-mcp.json")
        var environment = CompilerOrchestrator.Environment.production(
            store: store, documentStore: documentStore, projectURL: root,
            declaredWorld: DeclaredWorldStore(projectRoot: root, device: device),
            bible: BibleStore(projectRoot: root, device: device),
            preferences: UserPreferences(
                defaults: UserDefaults(suiteName: "CompilerClosedPiece-\(UUID())")!),
            isQuitting: isQuitting,
            onRunAcknowledged: { _ in })
        environment.writeMCPConfig = {
            try Data("{}".utf8).write(to: configURL, options: .atomic)
            return configURL
        }
        environment.makeRunner = { _, _ in runner }
        // A round's lane, without a review board: the lane is not the subject.
        environment.roundEditor = { _ in Self.lane }
        if let mayRunRound { environment.mayRunRound = mayRunRound }
        let orchestrator = CompilerOrchestrator()
        orchestrator.configure(environment: environment, diagnostics: diagnostics)
        return Harness(orchestrator: orchestrator, diagnostics: diagnostics,
                       document: document, store: store, documentStore: documentStore,
                       root: root, docPath: docPath)
    }

    /// Two continuity questions, one on each paragraph.
    private func twoQuestions(_ first: String, _ second: String) -> String {
        """
        {"section":"conformance","checks":[]}
        {"section":"continuity","questions":[{"cites":"the fog","refs":["\(first)"],"question":"Whose fog is it?"},{"cites":"three days","refs":["\(second)"],"question":"Why three?"}]}
        {"section":"reader","reports":[]}
        {"section":"facts","candidates":[]}
        """
    }

    private func oneQuestion(_ paragraphId: String) -> String {
        """
        {"section":"conformance","checks":[]}
        {"section":"continuity","questions":[{"cites":"the fog","refs":["\(paragraphId)"],"question":"Whose fog is it?"}]}
        {"section":"reader","reports":[]}
        {"section":"facts","candidates":[]}
        """
    }

    private func awaitSends(_ count: Int, on runner: HeldRunner) async {
        let reached = expectation(description: "\(count) send(s) reached the runner")
        if runner.sends.count >= count {
            reached.fulfill()
        } else {
            runner.onSend = { if runner.sends.count >= count { reached.fulfill() } }
        }
        await fulfillment(of: [reached], timeout: 5)
        runner.onSend = nil
    }

    /// The run has ended — `finish` loads and closes files, so real time passes.
    private func awaitRunEnded(_ orchestrator: CompilerOrchestrator) async throws {
        for _ in 0..<500 where orchestrator.isRunning {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(orchestrator.isRunning, "precondition: the run ended")
    }

    /// The writer clicks another piece: `EditorHost`'s teardown, in its order.
    private func closeThePiece(_ fx: Harness) async {
        await fx.document.close()
        fx.documentStore.unregister(path: fx.docPath)
    }

    /// The piece as it stands on disk, read the way the next open reads it.
    private func compilerNotesOnDisk(_ fx: Harness) async throws -> [Annotation] {
        let reread = try await Document.load(
            url: fx.root.appendingPathComponent(fx.docPath),
            device: "test-mac", session: "reread", presenter: nil)
        defer { Task { await reread.close() } }
        return reread.annotations(filter: AnnotationFilter(statuses: [.open]))
            .filter(\.isCompilerAuthored)
    }

    private func isPieceClosed(_ state: CompilerOrchestrator.RunState,
                               kind: RunKind) -> Bool {
        guard case .failed(let docId, let k, .pieceClosed(let title, let named), _) = state else {
            return false
        }
        return docId == Self.docId && k == kind && named == kind && title == "Chapter 1"
    }

    // MARK: - 1. The notes land on the piece

    func test_aCheckWhosePieceClosedMidRunLandsItsNotesOnThePiece() async throws {
        let runner = HeldRunner()
        let fx = try await makeHarness(runner: runner)
        let ids = fx.document.sequence
        XCTAssertEqual(ids.count, 2, "precondition: two paragraphs")

        fx.orchestrator.runRequested(docId: Self.docId, kind: .check)
        await awaitSends(1, on: runner)
        await closeThePiece(fx)
        runner.release(.resultText(twoQuestions(ids[0], ids[1])))
        try await awaitRunEnded(fx.orchestrator)

        let notes = try await compilerNotesOnDisk(fx)
        XCTAssertEqual(Set(notes.map(\.paragraphId)), Set(ids),
                       "both questions land on the piece the run read, though it "
                       + "closed before the answer came back; got \(notes.count)")
        XCTAssertEqual(fx.diagnostics.lastCheck(docId: Self.docId)?.mintedNotes, 2,
                       "and the report is filed with them")
        XCTAssertEqual(fx.orchestrator.runState, .idle)
        XCTAssertNil(fx.documentStore.document(forDocId: Self.docId),
                     "the landing does not reopen the piece behind the writer")
    }

    // MARK: - 2. A run that cannot land is not filed

    func test_aCheckWhosePieceWasTrashedMidRunIsNotFiled() async throws {
        let runner = HeldRunner()
        let fx = try await makeHarness(runner: runner)
        let ids = fx.document.sequence

        // A first check over the piece, filed: the standing report and marker.
        fx.orchestrator.runRequested(docId: Self.docId, kind: .check)
        await awaitSends(1, on: runner)
        runner.release(.resultText(oneQuestion(ids[0])))
        try await awaitRunEnded(fx.orchestrator)
        let standing = try XCTUnwrap(fx.diagnostics.lastCheck(docId: Self.docId))
        let marker = try XCTUnwrap(fx.diagnostics.lastOpId(docId: Self.docId))

        // New prose, a second check, and the piece trashed before the answer.
        fx.document.setFullText("The fog came.\n\nIt stayed for three days.\n\nThen it left.")
        fx.orchestrator.runRequested(docId: Self.docId, kind: .check)
        await awaitSends(2, on: runner)
        try await fx.store.deleteStructureItem(id: Self.docId)
        runner.release(.resultText(twoQuestions(ids[0], ids[1])))
        try await awaitRunEnded(fx.orchestrator)

        XCTAssertTrue(isPieceClosed(fx.orchestrator.runState, kind: .check),
                      "the writer is told the notes couldn't be added; got "
                      + "\(fx.orchestrator.runState)")
        XCTAssertEqual(fx.diagnostics.lastCheck(docId: Self.docId)?.id, standing.id,
                       "the standing report is not overwritten by a run that landed nothing")
        XCTAssertEqual(fx.diagnostics.lastOpId(docId: Self.docId), marker,
                       "and the marker does not move past prose whose notes were lost")
    }

    func test_aRoundWhosePieceWasTrashedMidRunSpendsNoRoundNumber() async throws {
        let runner = HeldRunner()
        let fx = try await makeHarness(runner: runner)
        let ids = fx.document.sequence

        fx.orchestrator.runRequested(docId: Self.docId, kind: .round)
        await awaitSends(1, on: runner)
        runner.release(.resultText(oneQuestion(ids[0])))
        try await awaitRunEnded(fx.orchestrator)
        XCTAssertEqual(fx.diagnostics.latestRound(forPass: Self.lane.id, docId: Self.docId), 1,
                       "precondition: round 1 is filed")

        fx.orchestrator.runRequested(docId: Self.docId, kind: .round)
        await awaitSends(2, on: runner)
        try await fx.store.deleteStructureItem(id: Self.docId)
        runner.release(.resultText(twoQuestions(ids[0], ids[1])))
        try await awaitRunEnded(fx.orchestrator)

        XCTAssertTrue(isPieceClosed(fx.orchestrator.runState, kind: .round),
                      "got \(fx.orchestrator.runState)")
        XCTAssertEqual(fx.diagnostics.latestRound(forPass: Self.lane.id, docId: Self.docId), 1,
                       "a round that was not filed spends no number: the next one is round 2 again")
    }

    /// D2's sentence, verbatim, through the one failure switch — in the
    /// run's own word (fix round 1's ruling).
    func test_thePieceClosedSentenceNamesThePiece() {
        XCTAssertEqual(
            RoundNarrative.failureCopy(.pieceClosed(title: "Chapter 1", kind: .check)),
            "\u{201C}Chapter 1\u{201D} closed before the check came back, and its "
                + "notes couldn't be added. Run it again from the piece.")
        XCTAssertEqual(
            RoundNarrative.failureCopy(.pieceClosed(title: "Chapter 1", kind: .round)),
            "\u{201C}Chapter 1\u{201D} closed before the round came back, and its "
                + "notes couldn't be added. Run it again from the piece.")
    }

    // MARK: - The failure is seen from the piece the writer moved to

    /// **Shown away from its piece** (fix round 1): the failure exists only
    /// once the writer has left the piece, so both surfaces name it whatever
    /// piece they are drawn for. Any other failure stays its own piece's.
    func test_aPieceClosedFailureIsShownOnAnotherPiece() {
        let at = Date()
        let check = CompilerOrchestrator.RunState.failed(
            docId: Self.docId, kind: .check,
            failure: .pieceClosed(title: "Chapter 1", kind: .check), at: at)
        XCTAssertEqual(
            CheckNarrative.headerState(runState: check, lastRun: nil, noteCount: 0, docId: "ch-2"),
            .failed(.pieceClosed(title: "Chapter 1", kind: .check), at: at),
            "the check's pane on piece B names the closed piece A")
        let round = CompilerOrchestrator.RunState.failed(
            docId: Self.docId, kind: .round,
            failure: .pieceClosed(title: "Chapter 1", kind: .round), at: at)
        XCTAssertEqual(
            ReviewRoundCockpit.phase(runState: round, docId: "ch-2"),
            .failed(.pieceClosed(title: "Chapter 1", kind: .round), at: at),
            "the round cockpit on piece B names the closed piece A")

        // Control: any other failure stays the failing piece's own.
        XCTAssertEqual(
            CheckNarrative.headerState(
                runState: .failed(docId: Self.docId, kind: .check, failure: .unusableOutput, at: at),
                lastRun: nil, noteCount: 0, docId: "ch-2"),
            .neverRun)
        XCTAssertEqual(
            ReviewRoundCockpit.phase(
                runState: .failed(docId: Self.docId, kind: .round, failure: .unusableOutput, at: at),
                docId: "ch-2"),
            .idle)
    }

    // MARK: - A quit during the landing

    /// **A quit that begins in the posture wait loads nothing** (fix round 1):
    /// the document would be one Q5's quit sweep never sees. Not filed, and
    /// not reported — the app is quitting.
    func test_aQuitBegunBeforeTheLandingLoadsMintsNothingAndFilesNothing() async throws {
        let runner = HeldRunner()
        let quitting = Box(false)
        let fx = try await makeHarness(runner: runner, isQuitting: { quitting.value })
        let ids = fx.document.sequence

        fx.orchestrator.runRequested(docId: Self.docId, kind: .check)
        await awaitSends(1, on: runner)
        await closeThePiece(fx)
        quitting.value = true
        runner.release(.resultText(twoQuestions(ids[0], ids[1])))
        try await awaitRunEnded(fx.orchestrator)

        XCTAssertEqual(fx.orchestrator.runState, .idle, "no banner while the app quits")
        XCTAssertNil(fx.diagnostics.lastCheck(docId: Self.docId), "nothing is filed")
        let notes = try await compilerNotesOnDisk(fx)
        XCTAssertTrue(notes.isEmpty, "and nothing is minted; got \(notes.count)")
    }

    /// **And one that begins during the load mints nothing either**: the
    /// landing asks again once the document is loaded, before the mint.
    func test_aQuitBegunDuringTheLandingLoadMintsNothing() async throws {
        let runner = HeldRunner()
        let asks = Box(0)
        // False when asked after the posture wait, true from the next ask on —
        // the one made after the load.
        let fx = try await makeHarness(runner: runner, isQuitting: {
            asks.value += 1
            return asks.value > 1
        })
        let ids = fx.document.sequence

        fx.orchestrator.runRequested(docId: Self.docId, kind: .check)
        await awaitSends(1, on: runner)
        await closeThePiece(fx)
        runner.release(.resultText(twoQuestions(ids[0], ids[1])))
        try await awaitRunEnded(fx.orchestrator)

        XCTAssertGreaterThan(asks.value, 1, "precondition: asked again after the load")
        XCTAssertNil(fx.diagnostics.lastCheck(docId: Self.docId), "nothing is filed")
        let notes = try await compilerNotesOnDisk(fx)
        XCTAssertTrue(notes.isEmpty, "a quit begun during the load mints nothing; got \(notes.count)")
        XCTAssertNil(fx.documentStore.document(forDocId: Self.docId))
    }

    /// **The post-posture guard, pinned directly** (whole-branch M1): a quit
    /// that has begun by the time the posture answers is asked about ONCE,
    /// there, and nothing after it runs — no load, so no post-load ask and no
    /// close to ask about rotation.
    func test_aQuitBegunByThePostureAnswerIsAskedOnceAndLoadsNothing() async throws {
        let runner = HeldRunner()
        let asks = Box(0)
        let fx = try await makeHarness(runner: runner, isQuitting: {
            asks.value += 1
            return true
        })
        let ids = fx.document.sequence

        fx.orchestrator.runRequested(docId: Self.docId, kind: .check)
        await awaitSends(1, on: runner)
        await closeThePiece(fx)
        runner.release(.resultText(twoQuestions(ids[0], ids[1])))
        try await awaitRunEnded(fx.orchestrator)

        XCTAssertEqual(asks.value, 1,
                       "the post-posture guard answers it; nothing past it asks again")
        let notes = try await compilerNotesOnDisk(fx)
        XCTAssertTrue(notes.isEmpty, "nothing is minted; got \(notes.count)")
    }

    private func segmentCount(_ fx: Harness) -> Int {
        OpLogStore.opLogFileURLs(forDocId: Self.docId, in: fx.root)
            .filter { $0.pathExtension == "mzseg" }.count
    }

    /// **A quit that begins between two notes mints no more, and the landing's
    /// document closes the way the quit closes every document** (M1): no
    /// rotation (D3). Asks: 1 after the posture, 2 after the load, 3 before
    /// the first note, 4 before the second — the quit has begun by then.
    func test_aQuitBegunMidMintMintsNoMoreAndTheCloseRotatesNothing() async throws {
        let runner = HeldRunner()
        let asks = Box(0)
        let fx = try await makeHarness(runner: runner, isQuitting: {
            asks.value += 1
            return asks.value > 3
        })
        let ids = fx.document.sequence

        fx.orchestrator.runRequested(docId: Self.docId, kind: .check)
        await awaitSends(1, on: runner)
        await closeThePiece(fx)
        Document.segmentSealThresholdForTesting = 1
        runner.release(.resultText(twoQuestions(ids[0], ids[1])))
        try await awaitRunEnded(fx.orchestrator)

        XCTAssertEqual(segmentCount(fx), 0, "a quit underway rotates nothing (D3)")
        Document.segmentSealThresholdForTesting = nil
        let notes = try await compilerNotesOnDisk(fx)
        XCTAssertEqual(notes.count, 1, "the note after the quit began is not minted")
    }

    /// Control: the same landing with no quit mints both and rotates, so the
    /// count above is a real observation.
    func test_aLandingWithNoQuitMintsEveryNoteAndRotatesAsAnyCloseDoes() async throws {
        let runner = HeldRunner()
        let fx = try await makeHarness(runner: runner)
        let ids = fx.document.sequence

        fx.orchestrator.runRequested(docId: Self.docId, kind: .check)
        await awaitSends(1, on: runner)
        await closeThePiece(fx)
        Document.segmentSealThresholdForTesting = 1
        runner.release(.resultText(twoQuestions(ids[0], ids[1])))
        try await awaitRunEnded(fx.orchestrator)

        XCTAssertGreaterThan(segmentCount(fx), 0, "a landing's close rotates outside a quit")
        Document.segmentSealThresholdForTesting = nil
        let notes = try await compilerNotesOnDisk(fx)
        XCTAssertEqual(notes.count, 2)
    }

    // MARK: - 3. L1: closed during the posture wait

    func test_aRoundWhosePieceClosesDuringThePostureWaitSaysSo() async throws {
        let runner = HeldRunner()
        var answer: CheckedContinuation<Bool?, Never>?
        let asked = expectation(description: "the posture was asked")
        let fx = try await makeHarness(runner: runner, mayRunRound: { _ in
            await withCheckedContinuation { continuation in
                answer = continuation
                asked.fulfill()
            }
        })

        fx.orchestrator.runRequested(docId: Self.docId, kind: .round)
        await fulfillment(of: [asked], timeout: 5)
        await closeThePiece(fx)
        answer?.resume(returning: true)
        try await awaitRunEnded(fx.orchestrator)

        XCTAssertTrue(runner.sends.isEmpty, "nothing was sent for a piece that is gone")
        XCTAssertTrue(isPieceClosed(fx.orchestrator.runState, kind: .round),
                      "a press the flash acknowledged is not dropped silently; got "
                      + "\(fx.orchestrator.runState)")
    }

    // MARK: - #155 E1b: the mint runs in one main-actor turn

    /// **No close or quit can begin between two notes** (#155 E1b, dropped
    /// on this fact): the open piece's mint never yields the main actor, so
    /// a main-actor job enqueued just before it runs only after every note
    /// has landed. `stillCurrent` is the observation point — asked before
    /// each note, it records whether the job has run yet. The op-log half of
    /// the fact is MaughamCore's `OpLogAppendNeverSuspendsTests`; this pins
    /// the whole loop, `addAnnotation` and both note kinds included.
    func test_theOpenPiecesMintRunsInOneMainActorTurn() async throws {
        let runner = HeldRunner()
        let fx = try await makeHarness(runner: runner)
        let ids = fx.document.sequence
        let notes = [
            CompilerNote(kind: .query, paragraphId: ids[0], body: "Whose fog?", fingerprint: "fp-1"),
            CompilerNote(kind: .comment, paragraphId: ids[1], body: "Why three?", fingerprint: "fp-2"),
            CompilerNote(kind: .craftNote, paragraphId: nil, body: "The weather.", fingerprint: "fp-3"),
        ]
        let context = CompilerMintContext(
            docId: Self.docId, runId: "run-1", passId: nil, round: nil,
            freshEyes: false, editorName: "Claude")
        let jobRan = Box(false)
        let seen = Box<[Bool]>([])

        Task { @MainActor in jobRan.value = true }
        let outcome = await CompilerOrchestrator.Environment.mintCompilerNotes(
            notes, context, into: fx.document,
            stillCurrent: { seen.value.append(jobRan.value); return true })
        let ranDuringTheMint = jobRan.value

        XCTAssertEqual(outcome.minted, 3, "precondition: every note landed")
        XCTAssertEqual(seen.value, [false, false, false],
                       "no main-actor job ran between two notes")
        XCTAssertFalse(ranDuringTheMint, "nor before the mint returned")

        // Control: the harness sees a yield. The same job, past one, has run.
        for _ in 0..<10 where !jobRan.value { await Task.yield() }
        XCTAssertTrue(jobRan.value, "control: a yield lets the enqueued job run")
        await closeThePiece(fx)
    }

    // MARK: - 4. The dedupe backstop runs on the landing path

    func test_theLandingPathDoesNotMintAFindingAlreadyOpenOnThePiece() async throws {
        let runner = HeldRunner()
        let fx = try await makeHarness(runner: runner)
        let ids = fx.document.sequence

        // An open piece's round raises the finding once.
        fx.orchestrator.runRequested(docId: Self.docId, kind: .round)
        await awaitSends(1, on: runner)
        runner.release(.resultText(oneQuestion(ids[0])))
        try await awaitRunEnded(fx.orchestrator)
        XCTAssertEqual(fx.document.annotations(filter: AnnotationFilter(statuses: [.open]))
            .filter(\.isCompilerAuthored).count, 1, "precondition: one open note")

        // A second round raises it again, and the piece closes before it lands.
        fx.orchestrator.runRequested(docId: Self.docId, kind: .round)
        await awaitSends(2, on: runner)
        await closeThePiece(fx)
        runner.release(.resultText(oneQuestion(ids[0])))
        try await awaitRunEnded(fx.orchestrator)

        XCTAssertEqual(fx.orchestrator.runState, .idle)
        let notes = try await compilerNotesOnDisk(fx)
        XCTAssertEqual(notes.count, 1,
                       "a finding already open on the piece is not minted a second "
                       + "time because the piece was closed when it came back")
    }
}
