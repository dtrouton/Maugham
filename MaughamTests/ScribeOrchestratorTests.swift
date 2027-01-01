import XCTest
import MaughamCore
@testable import Maugham

/// **Scribe's run, end to end against a real project** (handwritten pages
/// plan 2, Task 3): the production environment (`.production`) over a
/// notebook of three photographs, with only the session replaced. Every
/// runner the run makes is a `ScriptedRunner` the test keeps, so what each
/// session was sent, and how many sessions there were, is asserted directly.
/// No test launches the CLI: `makeRunner` and `writeMCPConfig` are replaced.
@MainActor
final class ScribeOrchestratorTests: XCTestCase {

    private var keepAlive: [DocumentStore] = []

    override func tearDown() async throws {
        for ds in keepAlive { await ds.close() }
        keepAlive = []
        try await super.tearDown()
    }

    // MARK: - The scripted session

    /// One session: answers its one message by `answer` (nil holds the turn
    /// open until the test releases it, or a cancel or shutdown does).
    @MainActor
    final class ScriptedRunner: CompilerRunner {
        let model: String
        private(set) var sends: [(message: String, preamble: String?)] = []
        private(set) var shutdowns = 0
        var isRunning = false
        var sessionEpoch = 1
        /// False models a result already on its way when the shutdown lands.
        var releasesOnShutdown = true
        let answer: (String) -> CompilerRunEvent?
        let onHold: (ScriptedRunner) -> Void
        private var held: CheckedContinuation<CompilerRunEvent, Never>?

        init(model: String, answer: @escaping (String) -> CompilerRunEvent?,
             onHold: @escaping (ScriptedRunner) -> Void) {
            self.model = model
            self.answer = answer
            self.onHold = onHold
        }

        func send(message: String, systemPreamble: String?) async -> CompilerRunEvent {
            sends.append((message, systemPreamble))
            if let event = answer(message) { return event }
            isRunning = true
            return await withCheckedContinuation { continuation in
                held = continuation
                onHold(self)
            }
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
            shutdowns += 1
            if releasesOnShutdown {
                release(.failed(.sessionDied(detail: CompilerRunFailure.Detail.sessionShutDown)))
            }
        }

        var isRead: Bool { sends.first?.message.hasPrefix("Transcribe one") == true }
        var isCheck: Bool { sends.first?.message.hasPrefix("Check a transcription") == true }
        var isBlankCheck: Bool { sends.first?.message.hasPrefix("Check whether") == true }
        func names(_ pageId: String) -> Bool {
            sends.first?.message.contains("document_id \"\(pageId)\"") == true
        }
    }

    /// A one-shot signal a held runner opens.
    @MainActor
    final class Held {
        private var waiting: CheckedContinuation<ScriptedRunner, Never>?
        private var arrived: ScriptedRunner?
        func open(_ runner: ScriptedRunner) {
            if let waiting { self.waiting = nil; waiting.resume(returning: runner) } else { arrived = runner }
        }
        func wait() async -> ScriptedRunner {
            if let arrived { return arrived }
            return await withCheckedContinuation { waiting = $0 }
        }
    }

    // MARK: - Fixture

    private struct Book {
        let url: URL
        let store: ProjectStore
        let ds: DocumentStore
        let preferences: UserPreferences
        let notebook: ResearchItem
        let pages: [ResearchItem]
        let scribe: ScribeOrchestrator
    }

    private final class Box<T> {
        var value: T
        init(_ value: T) { self.value = value }
    }

    /// Every runner a book's Scribe made, in order.
    private var runners: [ScriptedRunner] = []
    /// What a page's read answers, by page id; the default reads its words.
    private var readAnswers: [String: CompilerRunEvent?] = [:]
    private var checkAnswer: CompilerRunEvent? = .resultText(#"{"doubts": [{"quote": "of", "reason": "the page says off"}]}"#)
    private var blankCheckAnswer: CompilerRunEvent? = .resultText(#"{"has_writing": false}"#)
    private var held = Held()

    /// A read answer that holds the turn open.
    static let hold: CompilerRunEvent? = nil

    static func words(_ title: String) -> String { "The words of \(title)." }

    private func defaultRead(_ message: String, pages: [ResearchItem]) -> CompilerRunEvent? {
        guard let page = pages.first(where: { message.contains("document_id \"\($0.id)\"") }) else {
            return .failed(.unusableOutput)
        }
        if let scripted = readAnswers[page.id] { return scripted }
        return .resultText("""
            {"text": "\(Self.words(page.title))", "doubts": [{"quote": "words", "reason": "smudged"}], \
            "left_out": [{"region": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.05}}], \
            "continues_from_previous": true}
            """)
    }

    private func openBook(pageCount: Int = 3) async throws -> Book {
        let root = TestTemp.root.appendingPathComponent("scribe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = try await ProjectFactory.createCollectionProject(named: "Notebooks", in: root)
        let store = try await ProjectStore.load(from: url)
        let ds = try await DocumentStore.open(url: url)
        store.documentStore = ds
        ds.projectStore = store
        keepAlive.append(ds)
        let scans = try await store.addResearchItem(parentId: nil, title: "Scans", kind: nil)
        for i in 1...pageCount {
            let source = root.appendingPathComponent("IMG_000\(i).jpg")
            try Data("page \(i)".utf8).write(to: source)
            _ = try await store.addResearchAsset(parentId: scans.id, fromURL: source)
        }
        let notebook = try await store.makeNotebook(ids: [scans.id])
        let pages = try XCTUnwrap(notebook.children)
        XCTAssertEqual(pages.map(\.title), (1...pageCount).map { "Page \($0)" }, "premise")

        let preferences = UserPreferences(defaults: UserDefaults(suiteName: "ScribeTests-\(UUID().uuidString)")!)
        preferences.mcpEnabled = true
        var environment = ScribeOrchestrator.Environment.production(
            store: store, documentStore: ds, projectURL: url, preferences: preferences, model: "standard")
        let config = root.appendingPathComponent("mcp.json")
        environment.writeMCPConfig = {
            try Data("{}".utf8).write(to: config)
            return config
        }
        environment.makeRunner = { [unowned self] _, model in
            let runner = ScriptedRunner(
                model: model,
                answer: { [unowned self] message in
                    if message.hasPrefix("Check a transcription") { return self.checkAnswer }
                    if message.hasPrefix("Check whether") { return self.blankCheckAnswer }
                    return self.defaultRead(message, pages: pages)
                },
                onHold: { [unowned self] in self.held.open($0) })
            self.runners.append(runner)
            return runner
        }
        let scribe = ScribeOrchestrator()
        scribe.configure(environment: environment)
        return Book(url: url, store: store, ds: ds, preferences: preferences,
                    notebook: notebook, pages: pages, scribe: scribe)
    }

    private func noteBody(_ book: Book) throws -> String? {
        guard let note = ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store),
              let path = note.path else { return nil }
        return try String(contentsOf: book.url.appendingPathComponent(path), encoding: .utf8)
    }

    private func record(_ book: Book) -> NotebookRecord {
        NotebookRecord.load(forNotebook: book.notebook.id, in: book.url)
    }

    /// **The note and the record agree** (Review Focus 4): a page is `read`
    /// exactly when its section stands with the hash the record holds, and
    /// a page that is not read has no section Scribe wrote.
    private func assertAgree(_ book: Book, file: StaticString = #filePath, line: UInt = #line) throws {
        let sections = TranscriptionSections(parsing: try noteBody(book) ?? "")
        let record = record(book)
        for page in book.pages {
            let entry = record.page(page.id)
            let section = sections.section(forPage: page.title)
            switch entry.state {
            case .read:
                XCTAssertEqual(section?.contentHash, entry.scribeHash,
                               "\(page.title) is read: its section is what Scribe wrote", file: file, line: line)
            case .unread, .failed:
                XCTAssertNil(section, "\(page.title) is \(entry.state): it has no section", file: file, line: line)
            }
        }
    }

    // MARK: - A run

    /// **Three pages, one note, one record**: each page read in its own
    /// session and checked in another (six sessions, one message each, each
    /// ended), the sections in page order, the record holding what Scribe
    /// wrote and the read's doubts with the check's. Disable experiment for
    /// "one message per session": reuse the read's runner for the check in
    /// `turn` and the counts fail.
    func test_aThreePageRunReadsEachPageInItsOwnSessionsIntoOneNote() async throws {
        let book = try await openBook()

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages.map(\.outcome), Array(repeating: .read(checkFailure: nil), count: 3))
        XCTAssertFalse(summary.stopped)
        XCTAssertEqual(book.scribe.runState, .finished(summary))

        XCTAssertEqual(runners.count, 6, "a fresh session for each read and each check")
        XCTAssertEqual(Set(runners.map { ObjectIdentifier($0) }).count, 6, "never the same session twice")
        for (index, runner) in runners.enumerated() {
            XCTAssertEqual(runner.sends.count, 1, "session \(index) is sent exactly one message")
            XCTAssertEqual(runner.shutdowns, 1, "session \(index) is ended when it answers")
            XCTAssertEqual(runner.sends.first?.preamble,
                           ScribeBriefing.sessionPreamble(projectId: ProjectIdentifier.id(for: book.url)))
            XCTAssertEqual(runner.model, "standard")
        }
        for (index, page) in book.pages.enumerated() {
            let read = runners[index * 2], check = runners[index * 2 + 1]
            XCTAssertTrue(read.isRead && read.names(page.id), "page \(index + 1)'s read")
            XCTAssertTrue(check.isCheck && check.names(page.id), "page \(index + 1)'s check")
            // D2: the check is shown the page and the text, never the read's turn.
            let checkMessage = try XCTUnwrap(check.sends.first?.message)
            XCTAssertTrue(checkMessage.contains(Self.words(page.title)))
            XCTAssertFalse(checkMessage.contains("smudged"), "the read's doubts are not the check's to see")
            XCTAssertFalse(checkMessage.contains("Transcribe one"), "the read's message is not the check's")
        }
        // The previous page's ending comes from the note.
        XCTAssertTrue(try XCTUnwrap(runners[2].sends.first?.message).contains(Self.words("Page 1")))
        XCTAssertFalse(try XCTUnwrap(runners[0].sends.first?.message).contains("previous page ends"))

        let sections = TranscriptionSections(parsing: try XCTUnwrap(try noteBody(book)))
        XCTAssertEqual(sections.sections.map(\.title), ["Page 1", "Page 2", "Page 3"])
        XCTAssertEqual(sections.sections.map(\.text), book.pages.map { Self.words($0.title) })
        let record = record(book)
        for page in book.pages {
            let entry = record.page(page.id)
            XCTAssertEqual(entry.state, .read)
            XCTAssertEqual(entry.doubts.map(\.quote), ["words", "of"], "the read's doubts, then the check's")
            XCTAssertEqual(entry.leftOut.count, 1)
            XCTAssertNil(entry.failure)
            XCTAssertNil(entry.checkFailure)
            XCTAssertNotNil(entry.readAt)
        }
        XCTAssertNil(record.page(book.pages[0].id).continuesFromPrevious,
                     "the first page's continues_from_previous is ignored")
        XCTAssertEqual(record.page(book.pages[1].id).continuesFromPrevious, true)
        try assertAgree(book)
        let note = try XCTUnwrap(ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store))
        XCTAssertEqual(try ResearchNoteRecord.read(forItem: note.id, in: book.url)?.writtenBy, .assistant,
                       "the note is the assistant's words until the writer edits them")
    }

    /// **A failed page writes nothing, and the run goes on** (D8), whichever
    /// way the read fails: the session dies, the reply does not parse, the
    /// reply holds two report objects (S2). Page 2 is `failed` with its
    /// reason, has no section and no check; pages 1 and 3 are read. Disable
    /// experiment: land a failed page's (empty) read in `readPage`'s failure
    /// arm and `assertAgree` fails on page 2.
    func test_aMiddlePageFailingWritesNothingAndTheRunGoesOn() async throws {
        let twoObjects = #"{"text": "A.", "doubts": []} {"text": "B.", "doubts": []}"#
        let arms: [(String, CompilerRunEvent)] = [
            ("the session died", .failed(.sessionDied(detail: "the bridge went away"))),
            ("an unreadable reply", .resultText("I could not read the page.")),
            ("two report objects", .resultText(twoObjects)),
        ]
        for (arm, event) in arms {
            runners = []
            let book = try await openBook()
            readAnswers = [book.pages[1].id: event]

            let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

            guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(arm): \(outcome)") }
            XCTAssertEqual(summary.pages.map(\.pageTitle), ["Page 1", "Page 2", "Page 3"], arm)
            guard case .failed(let reason) = summary.pages[1].outcome else {
                return XCTFail("\(arm): page 2 \(summary.pages[1].outcome)")
            }
            XCTAssertEqual(record(book).page(book.pages[1].id).state, .failed, arm)
            XCTAssertEqual(record(book).page(book.pages[1].id).failure, reason, arm)
            XCTAssertNil(TranscriptionSections(parsing: try noteBody(book) ?? "").section(forPage: "Page 2"), arm)
            XCTAssertEqual(runners.filter { $0.isCheck && $0.names(book.pages[1].id) }.count, 0,
                           "\(arm): a page that did not land is not checked")
            XCTAssertEqual(record(book).page(book.pages[2].id).state, .read, "\(arm): the run went on")
            try assertAgree(book)
        }
    }

    /// Every page failing ends the run `.failed`, each page with its reason.
    func test_aRunWhoseEveryPageFailedEndsFailed() async throws {
        let book = try await openBook(pageCount: 2)
        readAnswers = Dictionary(uniqueKeysWithValues: book.pages.map { ($0.id, .resultText("no")) })

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.failed(book.notebook.id, .everyPageFailed(let summary))) = outcome else {
            return XCTFail("\(outcome)")
        }
        XCTAssertEqual(summary.failedCount, 2)
        XCTAssertNil(try noteBody(book), "no page landed, so no note was made")
        try assertAgree(book)
    }

    /// **The check failing leaves the page read**, with the failure noted.
    func test_aCheckThatFailsLeavesThePageReadWithItsFailureNoted() async throws {
        let book = try await openBook(pageCount: 1)
        checkAnswer = .resultText("not json")

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.finished(let summary)) = outcome,
              case .read(let checkFailure?) = summary.pages.first?.outcome else { return XCTFail("\(outcome)") }
        let entry = record(book).page(book.pages[0].id)
        XCTAssertEqual(entry.state, .read)
        XCTAssertEqual(entry.checkFailure, checkFailure)
        XCTAssertEqual(entry.doubts.map(\.quote), ["words"], "only the read's own doubts")
        try assertAgree(book)
    }

    /// **A blank page is checked before it lands** (review wave F3): a
    /// fresh session asked only whether the page holds writing; "none"
    /// lands an empty section, read and checked.
    func test_aBlankPageLandsAsAnEmptySection() async throws {
        let book = try await openBook()
        readAnswers = [book.pages[1].id: .resultText(#"{"text": "", "blank": true, "doubts": []}"#)]

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages[1].outcome, .blank(checkFailure: nil))
        let section = try XCTUnwrap(TranscriptionSections(parsing: try XCTUnwrap(try noteBody(book)))
            .section(forPage: "Page 2"))
        XCTAssertEqual(section.text, "")
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .read)
        XCTAssertNil(record(book).page(book.pages[1].id).checkFailure)
        let checks = runners.filter { $0.names(book.pages[1].id) && !$0.isRead }
        XCTAssertEqual(checks.count, 1, "one check")
        XCTAssertTrue(checks.allSatisfy(\.isBlankCheck), "asked whether there is writing, not a text compare")
        XCTAssertFalse(try XCTUnwrap(checks.first?.sends.first?.message).contains("blank\": true"),
                       "the check is not told what the read found")
        try assertAgree(book)
    }

    /// **A blank read the check disputes is a failed page** (F3): nothing
    /// written, `failed` with its reason. Disable experiment: ignore the
    /// blank check's `true` in `readPage` and page 2 lands as read.
    func test_aBlankReadTheCheckDisputesFailsThePage() async throws {
        let book = try await openBook()
        readAnswers = [book.pages[1].id: .resultText(#"{"text": "", "blank": true, "doubts": []}"#)]
        blankCheckAnswer = .resultText(#"{"has_writing": true}"#)

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages[1].outcome, .failed(ScribeOrchestrator.blankDisputed))
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .failed)
        XCTAssertNil(TranscriptionSections(parsing: try noteBody(book) ?? "").section(forPage: "Page 2"))
        try assertAgree(book)
    }

    /// A blank check that cannot run leaves the page read, its failure
    /// noted, as for any page's check (F3).
    func test_aBlankCheckThatFailsLeavesThePageReadWithItsFailureNoted() async throws {
        let book = try await openBook(pageCount: 1)
        readAnswers = [book.pages[0].id: .resultText(#"{"blank": true}"#)]
        blankCheckAnswer = .resultText("I am not sure.")

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.finished(let summary)) = outcome,
              case .blank(let failure?) = summary.pages.first?.outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(record(book).page(book.pages[0].id).state, .read)
        XCTAssertEqual(record(book).page(book.pages[0].id).checkFailure, failure)
        try assertAgree(book)
    }

    /// **A page the reader could not see is failed, never blank** (F3).
    /// Disable experiment: drop `readPage`'s `unseen` guard and the page
    /// lands as an empty section.
    func test_aPageTheReaderCouldNotSeeFails() async throws {
        let book = try await openBook(pageCount: 2)
        readAnswers = [book.pages[0].id: .resultText(#"{"unseen": true}"#)]

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages[0].outcome, .failed(ScribeOrchestrator.pageUnseen))
        XCTAssertNil(TranscriptionSections(parsing: try noteBody(book) ?? "").section(forPage: "Page 1"))
        XCTAssertFalse(runners.contains { $0.names(book.pages[0].id) && !$0.isRead }, "nothing to check")
        try assertAgree(book)
    }

    // MARK: - Stop, a second run, one at a time

    /// **Stop Reading mid-run keeps page 1**: the read of page 2 is killed in
    /// flight; page 2 is as it was (unread), page 3 is never sent, and the
    /// run ends finished with `stopped`.
    func test_cancelMidRunKeepsWhatLanded() async throws {
        let book = try await openBook()
        readAnswers = [book.pages[1].id: Self.hold]

        let run = Task { await book.scribe.transcribe(notebookId: book.notebook.id) }
        let page2 = await held.wait()
        XCTAssertEqual(book.scribe.runState,
                       .reading(notebookId: book.notebook.id, page: 2, of: 3, pageId: book.pages[1].id))
        book.scribe.cancel()
        let outcome = await run.value

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(summary.stopped)
        XCTAssertEqual(summary.pages.map(\.pageTitle), ["Page 1"])
        XCTAssertEqual(page2.shutdowns, 1, "the killed session is ended")
        XCTAssertEqual(record(book).page(book.pages[0].id).state, .read)
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .unread, "the writer stopped it: not failed")
        XCTAssertFalse(runners.contains { $0.names(book.pages[2].id) }, "page 3 was never sent")
        XCTAssertFalse(book.scribe.isRunning)
        try assertAgree(book)
    }

    /// **A second run reads only unread and failed pages**, and the page it
    /// lands goes in its place among the others.
    func test_aSecondRunReadsOnlyWhatIsUnreadOrFailed() async throws {
        let book = try await openBook()
        readAnswers = [book.pages[1].id: .resultText("garbled")]
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .failed, "premise")

        readAnswers = [:]
        runners = []
        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages.map(\.pageTitle), ["Page 2"])
        XCTAssertTrue(runners.allSatisfy { $0.names(book.pages[1].id) }, "only page 2 was sent")
        XCTAssertEqual(TranscriptionSections(parsing: try XCTUnwrap(try noteBody(book))).sections.map(\.title),
                       ["Page 1", "Page 2", "Page 3"])
        XCTAssertNil(record(book).page(book.pages[1].id).failure)

        let again = await book.scribe.transcribe(notebookId: book.notebook.id)
        XCTAssertEqual(again, .refused(.nothingToRead))
        try assertAgree(book)
    }

    /// **One run at a time**, refused plainly; the AI toggle off spawns
    /// nothing.
    func test_aSecondRequestWhileOneRunsIsRefused_andClaudeOffSpawnsNothing() async throws {
        let book = try await openBook()
        readAnswers = [book.pages[0].id: Self.hold]
        let run = Task { await book.scribe.transcribe(notebookId: book.notebook.id) }
        let first = await held.wait()

        let second = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[2].id,
                                                 consentedHash: nil)
        XCTAssertEqual(second, .refused(.busy(notebookId: book.notebook.id)))
        first.release(.resultText(#"{"text": "One.", "doubts": []}"#))
        _ = await run.value

        runners = []
        book.preferences.mcpEnabled = false
        let off = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[0].id,
                                              consentedHash: nil)
        XCTAssertEqual(off, .refused(.claudeIsOff))
        XCTAssertTrue(runners.isEmpty, "Claude off spawns nothing")
    }

    // MARK: - D7: the writer's words

    /// The writer's own edit of `page`'s text, saved through the note door.
    private func writerEdits(_ book: Book, _ page: String, to words: String) async throws -> String {
        let note = try XCTUnwrap(ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store))
        let body = try XCTUnwrap(try noteBody(book))
        let current = try XCTUnwrap(TranscriptionSections(parsing: body).section(forPage: page)).text
        let edited = body.replacingOccurrences(of: current, with: words)
        guard case .saved = await book.ds.saveResearchNote(itemId: note.id, text: edited, from: book.store) else {
            XCTFail("premise: the writer edited \(page)")
            return body
        }
        return edited
    }

    /// **Read Again never overwrites the writer** (D7): the writer changes
    /// page 2's text; Read Again without their consent is refused naming the
    /// page and the text they would be agreeing to replace, and spends
    /// nothing; with that hash, the page is read and replaced. Disable
    /// experiment: make `standing` answer `.mayReplace` and the refusal
    /// assertions fail.
    func test_readAgainOnAPageTheWriterEditedIsRefusedWithoutConsent() async throws {
        let book = try await openBook()
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        let edited = try await writerEdits(book, "Page 2", to: "The writer's own words.")
        runners = []

        let refused = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id,
                                                  consentedHash: nil)
        let hash = TranscriptionSections.contentHash(ofText: "The writer's own words.")
        XCTAssertEqual(refused, .refused(.asksBeforeReplacing(pageTitle: "Page 2", sectionHash: hash, standing: .writersEdit)))
        XCTAssertTrue(runners.isEmpty, "nothing was spent")
        XCTAssertEqual(try noteBody(book), edited)
        XCTAssertFalse(book.scribe.isRunning)

        let replaced = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id,
                                                   consentedHash: hash)
        guard case .ended(.finished(let summary)) = replaced else { return XCTFail("\(replaced)") }
        XCTAssertEqual(summary.pages.map(\.outcome), [.read(checkFailure: nil)])
        let body = try XCTUnwrap(try noteBody(book))
        XCTAssertTrue(body.contains(Self.words("Page 2")))
        XCTAssertFalse(body.contains("The writer's own words."))
        try assertAgree(book)
    }

    /// **Consent covers the text the writer was asked about, not what they
    /// type after** (review wave F1): they press Replace, and while the page
    /// is being read they edit it again. The read comes back and is not
    /// landed. Disable experiment: in `standing`, accept any section when a
    /// `consentedHash` is given, and the writer's later words are replaced.
    func test_anEditMadeAfterReplaceIsKept() async throws {
        let book = try await openBook()
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        _ = try await writerEdits(book, "Page 2", to: "First edit.")
        let asked = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id,
                                                consentedHash: nil)
        guard case .refused(.asksBeforeReplacing(_, let hash, _)) = asked else { return XCTFail("\(asked)") }
        readAnswers = [book.pages[1].id: Self.hold]

        let run = Task {
            await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id, consentedHash: hash)
        }
        let read = await held.wait()
        let later = try await writerEdits(book, "Page 2", to: "Typed after Replace.")
        read.release(.resultText(#"{"text": "Scribe's second reading.", "doubts": []}"#))
        let outcome = await run.value

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages.map(\.outcome), [.keptWritersText])
        XCTAssertEqual(try noteBody(book), later, "the edit made after Replace stands")
    }

    /// **Text Scribe holds no record of is kept, and told as that** (review
    /// wave F2): the record is lost (or the note was written by a
    /// conversation). Transcribe reads every page as unread, keeps each
    /// section as it is and spends nothing, each page `.keptUnrecordedText`
    /// (not "your edits"); Read Again asks, saying the page has text, not
    /// that it was edited; consenting replaces it. Disable experiment: answer
    /// `.writersEdit` for a section with no record in `standing` and the
    /// outcome and `edited` assertions fail.
    func test_aNoteWithSectionsButNoRecordIsKeptAndReadAgainAsks() async throws {
        let book = try await openBook()
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        let body = try XCTUnwrap(try noteBody(book))
        try FileManager.default.removeItem(at: NotebookRecord.fileURL(forNotebook: book.notebook.id, in: book.url))
        runners = []

        let transcribed = await book.scribe.transcribe(notebookId: book.notebook.id)
        guard case .ended(.finished(let kept)) = transcribed else { return XCTFail("\(transcribed)") }
        XCTAssertEqual(kept.pages.map(\.outcome), Array(repeating: .keptUnrecordedText, count: 3),
                       "the record can go without costing a word")
        XCTAssertEqual(try noteBody(book), body)
        XCTAssertTrue(runners.isEmpty)

        let asked = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id,
                                                consentedHash: nil)
        let hash = TranscriptionSections.contentHash(ofText: Self.words("Page 2"))
        XCTAssertEqual(asked, .refused(.asksBeforeReplacing(pageTitle: "Page 2", sectionHash: hash, standing: .notRecorded)))
        XCTAssertTrue(runners.isEmpty)
        let replaced = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id,
                                                   consentedHash: hash)
        guard case .ended(.finished(let summary)) = replaced else { return XCTFail("\(replaced)") }
        XCTAssertEqual(summary.pages.map(\.outcome), [.read(checkFailure: nil)])
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .read)
    }

    /// **D7 at ingest**: the writer edits page 2 WHILE its Read Again is
    /// out. The read comes back and is not landed; the writer's words stand.
    /// Disable experiment: drop `land`'s `standing` guard and the writer's
    /// words are replaced.
    func test_aWriterEditDuringTheReadIsKept() async throws {
        let book = try await openBook()
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        readAnswers = [book.pages[1].id: Self.hold]

        let run = Task {
            await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id, consentedHash: nil)
        }
        let read = await held.wait()
        let edited = try await writerEdits(book, "Page 2", to: "Typed while Scribe read.")
        read.release(.resultText(#"{"text": "Scribe's second reading.", "doubts": []}"#))
        let outcome = await run.value

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages.map(\.outcome), [.keptWritersText])
        XCTAssertEqual(try noteBody(book), edited)
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .read, "the record is as it was")
    }

    /// **A read page whose section is gone is read again by Transcribe**
    /// (review wave F7): the writer deletes page 2's section; Transcribe
    /// reads page 2 alone and puts it back in its place. Disable experiment:
    /// filter on the record's state alone and Transcribe answers
    /// `.nothingToRead`.
    func test_aReadPageWhoseSectionWasDeletedIsReadAgainByTranscribe() async throws {
        let book = try await openBook()
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        let note = try XCTUnwrap(ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store))
        let body = try XCTUnwrap(try noteBody(book))
        let section = try XCTUnwrap(TranscriptionSections(parsing: body).section(forPage: "Page 2"))
        guard case .saved = await book.ds.saveResearchNote(
            itemId: note.id, text: body.replacingOccurrences(of: section.raw, with: ""), from: book.store) else {
            return XCTFail("premise")
        }
        runners = []

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages.map(\.pageTitle), ["Page 2"])
        XCTAssertEqual(TranscriptionSections(parsing: try XCTUnwrap(try noteBody(book))).sections.map(\.title),
                       ["Page 1", "Page 2", "Page 3"])
        try assertAgree(book)
    }

    // MARK: - Plan 3, D4: a checked page

    /// The writer confirms page `index`'s text as it stands (Task 5's verb,
    /// written straight into the record here).
    private func confirm(_ book: Book, page index: Int, state: NotebookRecord.State? = nil) throws {
        let section = try XCTUnwrap(TranscriptionSections(parsing: try noteBody(book) ?? "")
            .section(forPage: book.pages[index].title))
        XCTAssertTrue(ScribeIngest.updatePage(book.pages[index].id, of: book.notebook.id, in: book.store) { page in
            page.confirmedHash = section.contentHash
            page.confirmedAt = Date()
            if let state { page.state = state }
        })
    }

    /// **Transcribe never touches a checked page** (D4): page 2 is checked
    /// but its record says failed, page 3 failed; Transcribe takes page 3
    /// alone and page 2's text and check stand. Disable experiments: drop
    /// Transcribe's `.checked` filter and `summary.pages` names "Page 2"
    /// (`["Page 2", "Page 3"]` is not `["Page 3"]`); drop `standing`'s
    /// checked arm as well and page 2 is read and replaced.
    func test_transcribeLeavesACheckedPage() async throws {
        let book = try await openBook()
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        let before = try XCTUnwrap(try noteBody(book))
        try confirm(book, page: 1, state: .failed)
        XCTAssertTrue(ScribeIngest.updatePage(book.pages[2].id, of: book.notebook.id, in: book.store) {
            $0.state = .failed
        })
        runners = []

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages.map(\.pageTitle), ["Page 3"])
        XCTAssertEqual(runners.filter(\.isRead).count, 1)
        XCTAssertTrue(runners.allSatisfy { $0.names(book.pages[2].id) }, "every session is page 3's, none page 2's")
        let after = TranscriptionSections(parsing: try XCTUnwrap(try noteBody(book)))
        XCTAssertEqual(after.section(forPage: "Page 2")?.raw,
                       TranscriptionSections(parsing: before).section(forPage: "Page 2")?.raw)
        XCTAssertNotNil(record(book).page(book.pages[1].id).confirmedHash, "the check stands")
    }

    /// **Read Again on a checked page asks first, whoever wrote it** (D4):
    /// Scribe's own text, untouched since, confirmed; Read Again is refused
    /// with `.checked` and spends nothing; with consent it is read, replaced,
    /// and the check is cleared. Disable experiment: drop `standing`'s
    /// checked arm and the first Read Again runs (`.ended(.finished(…))` is
    /// not `.refused(.asksBeforeReplacing(… standing: .checked))`).
    func test_readAgainOnACheckedPageAsksAndReplacingClearsTheCheck() async throws {
        let book = try await openBook()
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        try confirm(book, page: 1)
        let body = try XCTUnwrap(try noteBody(book))
        runners = []

        let asked = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id,
                                                consentedHash: nil)
        let hash = TranscriptionSections.contentHash(ofText: Self.words("Page 2"))
        XCTAssertEqual(asked, .refused(.asksBeforeReplacing(pageTitle: "Page 2", sectionHash: hash,
                                                            standing: .checked)))
        XCTAssertTrue(runners.isEmpty, "nothing was spent")
        XCTAssertEqual(try noteBody(book), body)
        XCTAssertEqual(ReadAgainAsk(notebookId: book.notebook.id, pageId: book.pages[1].id, pageTitle: "Page 2",
                                    consentedHash: hash, standing: .checked).title,
                       "Page 2 is checked. Read it again and replace its text?")

        readAnswers = [book.pages[1].id: .resultText(#"{"text": "A second reading.", "doubts": []}"#)]
        let replaced = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id,
                                                   consentedHash: hash)
        guard case .ended(.finished(let summary)) = replaced else { return XCTFail("\(replaced)") }
        XCTAssertEqual(summary.pages.map(\.outcome), [.read(checkFailure: nil)])
        XCTAssertEqual(TranscriptionSections(parsing: try noteBody(book) ?? "").section(forPage: "Page 2")?.text,
                       "A second reading.")
        XCTAssertNil(record(book).page(book.pages[1].id).confirmedHash, "replacing clears the check")
        XCTAssertNil(record(book).page(book.pages[1].id).confirmedAt)
    }

    /// The run's notice for a page kept because it is checked.
    func test_aKeptCheckedPageIsTold() {
        let summary = ScribeOrchestrator.Summary(
            notebookId: "nb", pages: [.init(pageId: "p2", pageTitle: "Page 2", outcome: .keptCheckedText)],
            stopped: false, at: Date())
        XCTAssertEqual(NotebookReading.notice(for: .finished(summary), notebookTitle: { _ in nil })?.message,
                       "Page 2 is checked, so it was not read again.")
    }

    // MARK: - Teardown

    /// **Nothing ingests after detach**: the window closes while page 2's
    /// read is out; the run is abandoned, page 2 is as it was, page 3 never
    /// read, and Scribe is idle and unwired.
    func test_detachMidRunIngestsNothingAfter() async throws {
        let book = try await openBook()
        readAnswers = [book.pages[1].id: Self.hold]
        let run = Task { await book.scribe.transcribe(notebookId: book.notebook.id) }
        let page2 = await held.wait()

        book.scribe.detach()
        let outcome = await run.value

        XCTAssertEqual(outcome, .abandoned)
        XCTAssertEqual(page2.shutdowns, 1)
        XCTAssertEqual(book.scribe.runState, .idle)
        XCTAssertNil(book.scribe.configuredModel, "unwired")
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .unread)
        XCTAssertFalse(runners.contains { $0.names(book.pages[2].id) })
        try assertAgree(book)
        let unwired = await book.scribe.transcribe(notebookId: book.notebook.id)
        XCTAssertEqual(unwired, .refused(.notWired))
    }

    /// **A result already on its way when Claude is turned off lands
    /// nothing** (the generation is checked after the suspension). Two
    /// guards stand: `readPage`'s after `turn`, and `land`'s `stillWanted`.
    /// Disable experiment: drop both and page 2 lands; either alone holds.
    func test_aResultArrivingAfterShutdownLandsNothing() async throws {
        let book = try await openBook()
        readAnswers = [book.pages[1].id: Self.hold]
        let run = Task { await book.scribe.transcribe(notebookId: book.notebook.id) }
        let page2 = await held.wait()
        page2.releasesOnShutdown = false

        book.scribe.shutdown()
        page2.release(.resultText(#"{"text": "Too late.", "doubts": []}"#))
        let outcome = await run.value

        XCTAssertEqual(outcome, .abandoned)
        XCTAssertFalse(try XCTUnwrap(try noteBody(book)).contains("Too late."))
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .unread)
        XCTAssertNotNil(book.scribe.configuredModel, "shutdown keeps Scribe usable")
        try assertAgree(book)
    }

    /// **The depth menu's model reaches Scribe's next turn** (S8).
    func test_aModelChangeReachesTheNextTurn() async throws {
        let book = try await openBook(pageCount: 1)
        book.scribe.updateModel("deep")

        _ = await book.scribe.transcribe(notebookId: book.notebook.id)

        XCTAssertEqual(runners.map(\.model), ["deep", "deep"])
    }

    // MARK: - The note door

    /// **A first body write that does not land takes the empty note back**
    /// and fails the page: no note is left, the record says failed, and the
    /// next page makes the note afresh. The door is made to refuse by making
    /// the new note's file unreadable as it reads it.
    func test_aFirstWriteTheDoorRefusesTakesTheEmptyNoteBack() async throws {
        let book = try await openBook(pageCount: 1)
        var refusedOnce = false
        book.ds.researchNoteDoor.willReadForTesting = { itemId in
            guard !refusedOnce,
                  let item = TreeWalk.find(id: itemId, in: book.store.manifest.research),
                  let path = item.path else { return }
            refusedOnce = true
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0], ofItemAtPath: book.url.appendingPathComponent(path).path)
        }
        defer { book.ds.researchNoteDoor.willReadForTesting = nil }

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.failed(_, .everyPageFailed(let summary))) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(refusedOnce, "premise: the door was refused")
        guard case .failed = summary.pages.first?.outcome else { return XCTFail("\(summary)") }
        XCTAssertNil(ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store),
                     "the empty note was taken back")
        XCTAssertEqual(record(book).page(book.pages[0].id).state, .failed)
        try assertAgree(book)
    }

    // MARK: - Review wave (2026-12-20)

    /// **A page renamed inside its notebook carries its marker** (F4): the
    /// note's `[[Page 2]]` becomes `[[The harbour]]`, its text and every
    /// other byte as they were, so the page still reads as Scribe's and Read
    /// Again does not ask. Disable experiment: drop the
    /// `carryTranscriptionMarker` call in `updateResearchItem` and the marker
    /// assertion fails.
    func test_renamingAPageRenamesItsMarker() async throws {
        let book = try await openBook()
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        let before = try XCTUnwrap(try noteBody(book))

        try await book.store.updateResearchItem(id: book.pages[1].id, title: "The harbour")

        let after = try XCTUnwrap(try noteBody(book))
        XCTAssertEqual(after, before.replacingOccurrences(of: "[[Page 2]]", with: "[[The harbour]]"))
        let sections = TranscriptionSections(parsing: after)
        XCTAssertEqual(sections.section(forPage: "The harbour")?.contentHash,
                       record(book).page(book.pages[1].id).scribeHash, "still Scribe's text")
        runners = []
        let again = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id,
                                                consentedHash: nil)
        guard case .ended(.finished) = again else { return XCTFail("not asked: \(again)") }
    }

    /// **Two pages with one title stop Scribe on that notebook** (F4): a
    /// research move keeps an item's title, so a `Page 1` moved in from
    /// another notebook sits beside this one's. Transcribe and Read Again are
    /// refused, naming the title, and nothing is spent.
    func test_twoPagesWithOneTitleAreRefused() async throws {
        let book = try await openBook(pageCount: 2)
        let other = try await book.store.addResearchItem(parentId: nil, title: "More", kind: nil)
        let source = TestTemp.root.appendingPathComponent("IMG_0099-\(UUID().uuidString).jpg")
        try Data("another page".utf8).write(to: source)
        _ = try await book.store.addResearchAsset(parentId: other.id, fromURL: source)
        let second = try await book.store.makeNotebook(ids: [other.id])
        let stray = try XCTUnwrap(second.children?.first)
        XCTAssertEqual(stray.title, "Page 1", "premise")

        try await book.store.moveResearchItems(ids: [stray.id], to: .group(book.notebook.id))

        let titles = try XCTUnwrap(TreeWalk.find(id: book.notebook.id, in: book.store.manifest.research)?.children)
            .filter { $0.kind == .image }.map(\.title)
        XCTAssertEqual(titles.filter { $0 == "Page 1" }.count, 2, "a move leaves two pages called Page 1")
        let transcribe = await book.scribe.transcribe(notebookId: book.notebook.id)
        XCTAssertEqual(transcribe, .refused(.duplicatePageTitle("Page 1")))
        let readAgain = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id,
                                                    consentedHash: nil)
        XCTAssertEqual(readAgain, .refused(.duplicatePageTitle("Page 1")))
        XCTAssertTrue(runners.isEmpty)
        XCTAssertFalse(book.scribe.isRunning)
    }

    /// **A page whose title cannot head its section stops Scribe on that
    /// notebook** (plan 3 review, F1): its text could never be found in the
    /// note again, so each landing would add another copy. Transcribe and
    /// Read Again are refused, naming the page, and nothing is spent.
    /// Disable experiment: drop the `unmarkableTitle` guard from `admit` and
    /// the run starts:
    /// `XCTAssertEqual failed: ("ended(…)") is not equal to ("refused(…unmarkablePageTitle("Left ]] right"))")`.
    func test_aPageTitleThatCannotBeAMarkerIsRefused() async throws {
        let book = try await openBook(pageCount: 2)
        try await book.store.updateResearchItem(id: book.pages[1].id, title: "Left ]] right")
        let transcribe = await book.scribe.transcribe(notebookId: book.notebook.id)
        XCTAssertEqual(transcribe, .refused(.unmarkablePageTitle("Left ]] right")))
        let readAgain = await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[0].id,
                                                    consentedHash: nil)
        XCTAssertEqual(readAgain, .refused(.unmarkablePageTitle("Left ]] right")))
        XCTAssertTrue(runners.isEmpty)
        XCTAssertFalse(book.scribe.isRunning)
    }

    /// **A refusal is found before a session is spent, ends the run, and
    /// marks no page** (F5). Disable experiment: drop `readPage`'s
    /// `environment.refusal` ask and sessions are spawned.
    func test_aRefusalFoundUpFrontSpendsNothingAndMarksNoPage() async throws {
        let book = try await openBook()
        var environment = ScribeOrchestrator.Environment.production(
            store: book.store, documentStore: book.ds, projectURL: book.url, preferences: book.preferences)
        environment.writeMCPConfig = { TestTemp.root.appendingPathComponent("unused.json") }
        environment.makeRunner = { [unowned self] _, model in
            let runner = ScriptedRunner(model: model, answer: { _ in .failed(.unusableOutput) }, onHold: { _ in })
            self.runners.append(runner)
            return runner
        }
        environment.refusal = { _ in "Refused, for the test." }
        book.scribe.configure(environment: environment)

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        XCTAssertEqual(outcome, .ended(.failed(notebookId: book.notebook.id, failure: .refused("Refused, for the test."))))
        XCTAssertTrue(runners.isEmpty, "no session spent")
        XCTAssertEqual(record(book), NotebookRecord(), "no page marked")
        XCTAssertFalse(book.scribe.isRunning)
    }

    /// **Not a Notebook mid-run ends the run, said truly** (F5, F7): the
    /// writer turns the notebook back into a plain group while page 2 is
    /// read. Page 2 lands nothing and is not marked failed; page 3 is never
    /// sent; the run says the group is no longer a notebook.
    func test_notANotebookMidRunEndsTheRunWithoutMarkingPages() async throws {
        let book = try await openBook()
        readAnswers = [book.pages[1].id: Self.hold]
        let run = Task { await book.scribe.transcribe(notebookId: book.notebook.id) }
        let page2 = await held.wait()

        try await book.store.setResearchGroupRole(id: book.notebook.id, to: nil)
        page2.release(.resultText(#"{"text": "Late.", "doubts": []}"#))
        let outcome = await run.value

        XCTAssertEqual(outcome, .ended(.failed(notebookId: book.notebook.id,
                                               failure: .refused(ScribeIngest.noLongerANotebook))))
        XCTAssertEqual(record(book).page(book.pages[0].id).state, .read)
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .unread, "not marked failed")
        XCTAssertFalse(runners.contains { $0.names(book.pages[2].id) })
        XCTAssertFalse(try XCTUnwrap(try noteBody(book)).contains("Late."))
    }

    /// **A record that cannot be written after the note landed is its own
    /// outcome** (F6): the words are in the note, the page is not called
    /// failed, `recordFailure` is not called, and no check is spent on it.
    /// The record is made unwritable by a file where its folder goes.
    /// Disable experiment: map `.landedNotRecorded` to `failPage` and the
    /// outcome and `failures` assertions fail.
    func test_aRecordThatWontWriteAfterTheNoteLandedIsToldAsWrittenNotRecorded() async throws {
        let book = try await openBook(pageCount: 1)
        let folder = try NotebookRecord.fileURL(forNotebook: book.notebook.id, in: book.url).deletingLastPathComponent()
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        var failures = 0
        var environment = ScribeOrchestrator.Environment.production(
            store: book.store, documentStore: book.ds, projectURL: book.url, preferences: book.preferences)
        let config = TestTemp.root.appendingPathComponent("mcp-\(UUID().uuidString).json")
        environment.writeMCPConfig = { try Data("{}".utf8).write(to: config); return config }
        environment.makeRunner = { [unowned self] _, model in
            let runner = ScriptedRunner(model: model, answer: { [unowned self] message in
                self.defaultRead(message, pages: book.pages)
            }, onHold: { _ in })
            self.runners.append(runner)
            return runner
        }
        let recordFailure = environment.recordFailure
        environment.recordFailure = { failures += 1; recordFailure($0, $1, $2) }
        book.scribe.configure(environment: environment)

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages.map(\.outcome), [.writtenNotRecorded])
        XCTAssertEqual(failures, 0, "never recorded as a failure")
        XCTAssertNotNil(TranscriptionSections(parsing: try XCTUnwrap(try noteBody(book))).section(forPage: "Page 1"))
        XCTAssertEqual(runners.count, 1, "the read only: no check without a record to hold it")
    }

    /// **A bridge config that cannot be written ends the run and marks no
    /// page** (F7), as `Failure.run` says. Disable experiment: fail the page
    /// in `readPage`'s nil-turn arm and page 1 is recorded failed.
    func test_aBridgeConfigThatWontWriteEndsTheRunWithoutMarkingPages() async throws {
        let book = try await openBook()
        var environment = ScribeOrchestrator.Environment.production(
            store: book.store, documentStore: book.ds, projectURL: book.url, preferences: book.preferences)
        environment.writeMCPConfig = { throw CocoaError(.fileWriteNoPermission) }
        book.scribe.configure(environment: environment)

        let outcome = await book.scribe.transcribe(notebookId: book.notebook.id)

        XCTAssertEqual(outcome, .ended(.failed(notebookId: book.notebook.id,
                                               failure: .run(ScribeOrchestrator.bridgeConfigFailure))))
        XCTAssertEqual(record(book), NotebookRecord(), "no page marked")
    }

    // MARK: - The notebook changes while it is read (#176 S1)

    private static func reading(_ words: String) -> CompilerRunEvent {
        .resultText(#"{"text": "\#(words)", "doubts": []}"#)
    }

    private func sections(_ book: Book) throws -> [String: String] {
        let all = TranscriptionSections(parsing: try noteBody(book) ?? "").sections
        XCTAssertEqual(Set(all.map(\.title)).count, all.count, "no title heads two sections")
        return Dictionary(all.map { ($0.title, $0.text) }, uniquingKeysWith: { first, _ in first })
    }

    private func titles(_ book: Book) throws -> [String] {
        TranscriptionSections(parsing: try noteBody(book) ?? "").sections.map(\.title)
    }

    private func read(_ pageId: String) throws -> String {
        try XCTUnwrap(runners.first { $0.isRead && $0.names(pageId) }?.sends.first?.message)
    }

    /// Transcribes `book`, and makes `change` while page `index` is out.
    private func transcribe(_ book: Book, whilePageIsRead index: Int, reply: CompilerRunEvent? = nil,
                            _ change: () async throws -> Void) async throws -> ScribeOrchestrator.Outcome {
        readAnswers = [book.pages[index].id: Self.hold]
        let run = Task { await book.scribe.transcribe(notebookId: book.notebook.id) }
        let out = await held.wait()
        try await change()
        out.release(reply ?? Self.reading("What page \(index + 1) says."))
        return await run.value
    }

    /// **A page renamed while the run goes on lands under the title it has**,
    /// renamed before it is read and while its own read is out; the writer's
    /// summary says that title, and the page is then read: Transcribe has
    /// nothing left. Disable experiment: make `land` find the page's title
    /// from the pages the run began with and the section is `Page 2`.
    func test_aPageRenamedMidRunLandsUnderItsPresentTitle() async throws {
        for index in [0, 1] {
            runners = []
            held = Held()
            let book = try await openBook()

            let outcome = try await transcribe(book, whilePageIsRead: index) {
                try await book.store.updateResearchItem(id: book.pages[1].id, title: "Kitchen")
            }

            guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertEqual(summary.pages.map(\.pageTitle), ["Page 1", "Kitchen", "Page 3"])
            XCTAssertEqual(summary.readCount, 3)
            XCTAssertEqual(try titles(book), ["Page 1", "Kitchen", "Page 3"], "while page \(index + 1) was read")
            let check = try XCTUnwrap(runners.first { $0.isCheck && $0.names(book.pages[1].id) }?.sends.first?.message)
            XCTAssertTrue(check.contains("Kitchen"), "the check after it is told the title too")
            if index == 0 { XCTAssertTrue(try read(book.pages[1].id).contains("Kitchen"), "so is its reader") }
            readAnswers = [:]
            let again = await book.scribe.transcribe(notebookId: book.notebook.id)
            XCTAssertEqual(again, .refused(.nothingToRead), "the desk and Scribe find it under its title")
        }
    }

    /// **The title is asked after the landing's last wait** — where the note
    /// stands, where this page makes it, and on the second time round: the
    /// title moves while the note settles, while the new note is made, and
    /// under a save that is turned back because the file changed; and while the
    /// save itself waits, the file as it was (the door asks again before it
    /// writes). It is moved
    /// in the manifest alone, as a rename stands between the manifest and the
    /// note. Disable experiments: take `present` before the settle (or before
    /// `addResearchTextNote`, or before the loop), or drop the save's `onlyWhile`,
    /// and that arm lands `Page 2`.
    func test_aRenameWhileTheLandingWaitsIsSeen() async throws {
        enum Arm: CaseIterable { case settling, newNote, secondTime, underTheSave, underTheFirstSave }
        for arm in Arm.allCases {
            runners = []
            held = Held()
            let book = try await openBook(pageCount: 2)
            let index = arm == .newNote || arm == .underTheFirstSave ? 0 : 1
            var moved = false
            @MainActor func rename() {
                moved = true
                book.store.mutateResearchItem(id: book.pages[index].id) { $0.title = "Kitchen" }
            }
            defer { book.ds.researchNoteDoor.willReadForTesting = nil }

            let outcome = try await transcribe(book, whilePageIsRead: index) {
                let door = book.ds.researchNoteDoor
                switch arm {
                case .settling:
                    let note = try XCTUnwrap(ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store))
                    book.ds.scheduleNoteSave(itemId: note.id, text: "Mine.\n\n" + (try XCTUnwrap(try noteBody(book))))
                    door.willReadForTesting = { _ in if !moved { rename() } }
                case .newNote:
                    let other = try await book.store.addResearchTextNote(parentId: nil, title: "Elsewhere")
                    book.ds.scheduleNoteSave(itemId: other.id, text: "Typed elsewhere.")
                    door.willReadForTesting = { if $0 == other.id, !moved { rename() } }
                case .underTheSave, .underTheFirstSave:
                    door.willReadForTesting = { itemId in
                        let note = ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store)
                        if itemId == note?.id, !moved { rename() }
                    }
                case .secondTime:
                    door.willReadForTesting = { itemId in
                        guard !moved, let path = TreeWalk.find(id: itemId, in: book.store.manifest.research)?.path
                        else { return }
                        rename()
                        let file = book.url.appendingPathComponent(path)
                        let body = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                        try? Data(("From another Mac.\n\n" + body).utf8).write(to: file)
                    }
                }
            }

            guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(arm): \(outcome)") }
            XCTAssertTrue(moved, "premise: \(arm)")
            XCTAssertEqual(summary.readCount, 2, "\(arm)")
            XCTAssertEqual(try titles(book), index == 0 ? ["Kitchen", "Page 2"] : ["Page 1", "Kitchen"], "\(arm)")
            XCTAssertEqual(try sections(book)["Kitchen"], "What page \(index + 1) says.", "\(arm)")
        }
    }

    /// **A page deleted while the run goes on is passed over**: before it is
    /// read no session is spent on it, and while its own read is out nothing
    /// is written for it, whether the read came back or failed. The summary
    /// does not name it. Disable experiment: answer the page from the pages
    /// the run began with in `present` and `whereabouts` and page 2 lands.
    func test_aPageDeletedMidRunIsPassedOver() async throws {
        for (index, reply) in [(0, Self.reading("One.")), (1, Self.reading("Two.")),
                               (1, .resultText("garbled")),
                               (1, .resultText(#"{"text": "", "blank": true, "doubts": []}"#))] {
            runners = []
            held = Held()
            let book = try await openBook()

            let outcome = try await transcribe(book, whilePageIsRead: index, reply: reply) {
                try await book.store.deleteResearchItems(ids: [book.pages[1].id])
            }

            guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertEqual(summary.pages.map(\.pageId), [book.pages[0].id, book.pages[2].id])
            XCTAssertEqual(summary.readCount, 2, "a page that went is not counted as read")
            XCTAssertNil(NotebookReading.notice(for: .finished(summary), notebookTitle: { _ in nil }))
            XCTAssertEqual(try titles(book), ["Page 1", "Page 3"])
            XCTAssertNil(record(book).pages[book.pages[1].id], "nothing is recorded for it")
            XCTAssertEqual(runners.filter { $0.names(book.pages[1].id) }.count, index, "no session is spent on it")
        }
    }

    /// **The first page goes while it is being read, as the note is made for
    /// it**: the empty note goes with it, and the next page makes the one
    /// note. Disable experiment: drop `landOnANewNote`'s second `present` and
    /// the page lands.
    func test_aPageGoneWhileItsNoteIsMadeTakesTheNoteBack() async throws {
        let book = try await openBook(pageCount: 2)
        defer { book.ds.researchNoteDoor.willReadForTesting = nil }

        let outcome = try await transcribe(book, whilePageIsRead: 0) {
            let other = try await book.store.addResearchTextNote(parentId: nil, title: "Elsewhere")
            book.ds.scheduleNoteSave(itemId: other.id, text: "Typed elsewhere.")
            book.ds.researchNoteDoor.willReadForTesting = { itemId in
                guard itemId == other.id else { return }
                book.store.mutateResearchItem(id: book.notebook.id) { group in
                    group.children?.removeAll { $0.id == book.pages[0].id }
                }
            }
        }

        guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(summary.pages.map(\.pageTitle), ["Page 2"])
        XCTAssertEqual(try titles(book), ["Page 2"])
        let notes = TreeWalk.find(id: book.notebook.id, in: book.store.manifest.research)?.children?
            .filter { $0.kind == .document }
        XCTAssertEqual(notes?.map(\.title), ["Transcription"])
    }

    /// **A page moved while the run goes on is read and lands by its present
    /// place**: page 3 goes first, before it is read and while its read is
    /// out. Its reader is told its place and given no ending where nothing
    /// stands before it; what it said of continuing the page before it is
    /// kept only while that page is still there. Disable experiments: take
    /// the order from the run's start and the section lands last; keep
    /// `continuesFromPrevious` whatever stands before the page and the
    /// second arm records true.
    func test_aPageMovedMidRunIsReadAndLandsWhereItStands() async throws {
        for index in [0, 2] {
            runners = []
            held = Held()
            let book = try await openBook()

            let outcome = try await transcribe(
                book, whilePageIsRead: index,
                reply: .resultText(#"{"text": "Out.", "doubts": [], "continues_from_previous": true}"#)
            ) {
                try await book.store.moveResearchItem(id: book.pages[2].id, toParentId: book.notebook.id, atIndex: 0)
                let now = TreeWalk.find(id: book.notebook.id, in: book.store.manifest.research)?.children
                XCTAssertEqual(now?.filter { $0.kind == .image }.map(\.title), ["Page 3", "Page 1", "Page 2"], "premise")
            }

            guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertEqual(summary.readCount, 3)
            XCTAssertEqual(try titles(book), ["Page 3", "Page 1", "Page 2"], "moved while page \(index + 1) was read")
            XCTAssertNil(record(book).page(book.pages[2].id).continuesFromPrevious)
            if index == 0 {
                let message = try read(book.pages[2].id)
                XCTAssertTrue(message.contains("page 1 of 3"), message)
                XCTAssertFalse(message.contains("previous page ends"), "nothing stands before it")
            }
        }
    }

    /// Holds a rename between the manifest's new title and the note's marker.
    private func whileAMarkerWaits(_ book: Book, _ index: Int, _ title: String,
                                   _ body: () async throws -> Void) async throws {
        let (arrived, arrive) = AsyncStream<Void>.makeStream()
        let (go, release) = AsyncStream<Void>.makeStream()
        ProjectStore.beforeMarkerCarryForTesting = {
            ProjectStore.beforeMarkerCarryForTesting = nil
            arrive.finish()
            for await _ in go {}
        }
        defer { ProjectStore.beforeMarkerCarryForTesting = nil }
        let rename = Task { _ = try await book.store.updateResearchItem(id: book.pages[index].id, title: title) }
        for await _ in arrived {}
        do { try await body() } catch { release.finish(); throw error }
        release.finish()
        try await rename.value
        XCTAssertTrue(book.store.markerCarries.isEmpty, "the rename is carried, and forgotten")
    }

    /// **The page before it renamed: its ending still reaches the reader**,
    /// even while its marker waits to be carried. Disable experiment: answer
    /// `transcription` without `carryingMarkers` and page 2's reader is given
    /// no ending.
    func test_aRenameOfThePreviousPageKeepsItsEnding() async throws {
        let book = try await openBook(pageCount: 2)
        readAnswers = [book.pages[1].id: .resultText("garbled")]
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        XCTAssertEqual(try titles(book), ["Page 1"], "premise")
        readAnswers = [:]
        runners = []

        try await whileAMarkerWaits(book, 0, "Harbour") {
            XCTAssertEqual(try titles(book), ["Page 1"], "premise: the note still says the old title")
            _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        }

        XCTAssertTrue(try read(book.pages[1].id).contains(Self.words("Page 1")))
        XCTAssertEqual(try titles(book), ["Harbour", "Page 2"])
    }

    /// **Read Again's landing, while the page's rename waits to reach the
    /// note, replaces the page's own section** and leaves no second one: the
    /// writer's edit under the old title is still theirs, and is kept.
    /// Disable experiment: parse `current.text` in `land` without
    /// `carryingMarkers` and the note holds both `Page 2` and `Kitchen`.
    func test_aRenameRacingALandingLeavesOneSection() async throws {
        for edited in [false, true] {
            runners = []
            held = Held()
            readAnswers = [:]
            let book = try await openBook()
            _ = await book.scribe.transcribe(notebookId: book.notebook.id)
            readAnswers = [book.pages[1].id: Self.hold]
            let run = Task {
                await book.scribe.readAgain(notebookId: book.notebook.id, pageId: book.pages[1].id, consentedHash: nil)
            }
            let out = await held.wait()
            if edited { _ = try await writerEdits(book, "Page 2", to: "The writer's own.") }

            try await whileAMarkerWaits(book, 1, "Kitchen") {
                out.release(Self.reading("A second reading."))
                let outcome = await run.value
                guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
                XCTAssertEqual(summary.pages.map(\.outcome), [edited ? .keptWritersText : .read(checkFailure: nil)])
            }

            XCTAssertEqual(try titles(book), ["Page 1", "Kitchen", "Page 3"])
            XCTAssertEqual(try sections(book)["Kitchen"], edited ? "The writer's own." : "A second reading.")
        }
    }

    /// Two renames of one page, the second overtaking the first's marker:
    /// the section ends under the last title. Disable experiment: carry to
    /// the title each rename was given and it ends under `Kitchen`.
    func test_twoRenamesCloseTogetherEndAtTheLastTitle() async throws {
        let book = try await openBook(pageCount: 2)
        _ = await book.scribe.transcribe(notebookId: book.notebook.id)
        try await whileAMarkerWaits(book, 1, "Kitchen") {
            try await book.store.updateResearchItem(id: book.pages[1].id, title: "Scullery")
        }
        XCTAssertEqual(try titles(book), ["Page 1", "Scullery"])
    }

    /// **Two pages given one title mid-run end the run, said**, as they stop
    /// one starting: the page that was out is not written under a title that
    /// is another page's too. Disable experiment: drop `titleRefusal` from
    /// `standingRefusal` and the run reads on.
    func test_aTitleSharedMidRunEndsTheRun() async throws {
        let book = try await openBook()
        let outcome = try await transcribe(book, whilePageIsRead: 1) {
            try await book.store.updateResearchItem(id: book.pages[2].id, title: "Page 2")
        }
        XCTAssertEqual(outcome, .ended(.failed(notebookId: book.notebook.id,
                                               failure: .refused(NotebookReading.duplicateTitle("Page 2")))))
        XCTAssertEqual(try titles(book), ["Page 1"])
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .unread)
    }

    /// **A check that comes back for a notebook that has gone** (#176 S7): in
    /// the Trash, its doubts join the record a restore brings back; destroyed,
    /// its record is not made again. Disable experiment: drop `updatePage`'s
    /// guard and the destroyed notebook's record is written.
    func test_aCheckOfANotebookThatHasGoneNeverMakesItsRecordAgain() async throws {
        for destroyed in [false, true] {
            held = Held()
            checkAnswer = Self.hold
            let book = try await openBook(pageCount: 1)
            let run = Task { await book.scribe.transcribe(notebookId: book.notebook.id) }
            let check = await held.wait()
            XCTAssertTrue(check.isCheck, "premise")
            let file = try NotebookRecord.fileURL(forNotebook: book.notebook.id, in: book.url)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "premise: the page landed")

            try await book.store.deleteResearchItems(ids: [book.notebook.id])
            if destroyed { try await book.store.emptyTrash() }
            XCTAssertEqual(FileManager.default.fileExists(atPath: file.path), !destroyed, "premise")
            check.release(.resultText(#"{"doubts": [{"quote": "of", "reason": "the page says off"}]}"#))
            _ = await run.value

            XCTAssertEqual(FileManager.default.fileExists(atPath: file.path), !destroyed)
            XCTAssertEqual(record(book).page(book.pages[0].id).doubts.map(\.quote), destroyed ? [] : ["words", "of"])
        }
    }

    /// **A read-through that starts while the run goes on stops it, said**
    /// (#176 S6): the chapter the notebook is research of is put in
    /// read-through while page 2's read is out. Page 2 lands nothing and is
    /// not marked; page 3 is never read. Disable experiment: drop the
    /// read-through ask from `standingRefusal` and both land.
    func test_aReadThroughStartedMidRunStopsTheRun() async throws {
        let book = try await openBook()
        let piece = try await book.store.addLoosePiece(title: "Quay", format: .markdown)
        try await book.store.linkResearch(researchId: book.notebook.id, toDocumentId: piece.id)
        defer { book.store.readThroughPieceIds = { [] } }

        let outcome = try await transcribe(book, whilePageIsRead: 1) {
            book.store.readThroughPieceIds = { [piece.id] }
        }

        let title = try XCTUnwrap(TreeWalk.find(id: book.notebook.id, in: book.store.manifest.research)?.title)
        XCTAssertEqual(outcome, .ended(.failed(notebookId: book.notebook.id, failure: .refused(
            "\u{201C}Quay\u{201D} is in read-through \u{2014} resume writing it to change \u{201C}\(title)\u{201D}."))))
        XCTAssertEqual(try titles(book), ["Page 1"])
        XCTAssertEqual(record(book).page(book.pages[1].id).state, .unread)
        XCTAssertFalse(runners.contains { $0.names(book.pages[2].id) })
    }

    /// **It starts, or the page goes, while the page's save waits**: the door
    /// asks again just before it writes, so nothing lands, and a note made for
    /// it goes too. Disable experiment: drop the save's `onlyWhile` and the
    /// page lands.
    func test_aReadThroughOrADeletionUnderTheSaveLandsNothing() async throws {
        for (index, deleted) in [(0, false), (1, false), (0, true), (1, true)] {
            runners = []
            held = Held()
            let book = try await openBook(pageCount: 2)
            let piece = try await book.store.addLoosePiece(title: "Quay", format: .markdown)
            try await book.store.linkResearch(researchId: book.notebook.id, toDocumentId: piece.id)
            defer {
                book.store.readThroughPieceIds = { [] }
                book.ds.researchNoteDoor.willReadForTesting = nil
            }
            var changed = false

            let outcome = try await transcribe(book, whilePageIsRead: index) {
                book.ds.researchNoteDoor.willReadForTesting = { itemId in
                    let note = ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store)
                    guard itemId == note?.id, !changed else { return }
                    changed = true
                    if deleted {
                        book.store.mutateResearchItem(id: book.notebook.id) { group in
                            group.children?.removeAll { $0.id == book.pages[index].id }
                        }
                    } else {
                        book.store.readThroughPieceIds = { [piece.id] }
                    }
                }
            }

            XCTAssertTrue(changed, "premise")
            let arm = "page \(index + 1), \(deleted ? "deleted" : "read-through")"
            if deleted {
                guard case .ended(.finished) = outcome else { return XCTFail("\(arm): \(outcome)") }
                XCTAssertEqual(try titles(book), ["Page \(2 - index)"], arm)
            } else {
                guard case .ended(.failed(_, .refused(let said))) = outcome else { return XCTFail("\(arm): \(outcome)") }
                XCTAssertTrue(said.contains("is in read-through"), said)
                XCTAssertEqual(try noteBody(book) == nil, index == 0, "\(arm): an empty note is not left")
                XCTAssertEqual(try titles(book), index == 0 ? [] : ["Page 1"], arm)
            }
            XCTAssertEqual(record(book).page(book.pages[index].id).state, .unread, arm)
        }
    }

    /// **The new note is the writer's as soon as it is listed**: what they
    /// type in it while Scribe still waits stays, and the page lands beneath.
    /// Disable experiment: save the first page without an expectation and
    /// their words are replaced.
    func test_theWritersFirstWordsInTheNewNoteAreKept() async throws {
        for pageGoes in [false, true] {
            runners = []
            held = Held()
            let book = try await openBook(pageCount: 2)
            defer { book.ds.researchNoteDoor.willReadForTesting = nil }
            var typed = false

            let outcome = try await transcribe(book, whilePageIsRead: 0) {
                let other = try await book.store.addResearchTextNote(parentId: nil, title: "Elsewhere")
                book.ds.scheduleNoteSave(itemId: other.id, text: "Typed elsewhere.")
                book.ds.researchNoteDoor.willReadForTesting = { itemId in
                    guard itemId == other.id, !typed,
                          let note = ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store) else { return }
                    typed = true
                    book.ds.scheduleNoteSave(itemId: note.id, text: "Mine first.")
                    if pageGoes {
                        book.store.mutateResearchItem(id: book.notebook.id) { group in
                            group.children?.removeAll { $0.id == book.pages[0].id }
                        }
                    }
                }
            }

            guard case .ended(.finished(let summary)) = outcome else { return XCTFail("\(outcome)") }
            XCTAssertTrue(typed, "premise")
            XCTAssertEqual(summary.readCount, pageGoes ? 1 : 2)
            let body = try XCTUnwrap(try noteBody(book))
            XCTAssertTrue(body.hasPrefix("Mine first."), body)
            XCTAssertEqual(try titles(book), pageGoes ? ["Page 2"] : ["Page 1", "Page 2"])
            let notes = TreeWalk.find(id: book.notebook.id, in: book.store.manifest.research)?.children?.filter { $0.kind == .document }
            XCTAssertEqual(notes?.map(\.title), ["Transcription"], "and there is one note")
        }
    }

    /// **The page goes while its note is made, and the empty note cannot be
    /// taken back whole**: the writer is told where it is. Disable experiment:
    /// drop `takeBack`'s notice and nothing is said.
    func test_aNewNoteThatCannotBeTakenBackIsTold() async throws {
        let book = try await openBook(pageCount: 2)
        var said: [String] = []
        let token = NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let m = note.userInfo?[MaughamEvent.noticeMessageKey] as? String { said.append(m) }
        }
        defer {
            NotificationCenter.default.removeObserver(token)
            ProjectStore.beforeTakingBackTheNoteForTesting = nil
            book.ds.researchNoteDoor.willReadForTesting = nil
        }

        _ = try await transcribe(book, whilePageIsRead: 0) {
            let other = try await book.store.addResearchTextNote(parentId: nil, title: "Elsewhere")
            book.ds.scheduleNoteSave(itemId: other.id, text: "Typed elsewhere.")
            book.ds.researchNoteDoor.willReadForTesting = { itemId in
                guard itemId == other.id,
                      let path = ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store)?.path else { return }
                book.store.mutateResearchItem(id: book.notebook.id) { group in
                    group.children?.removeAll { $0.id == book.pages[0].id }
                }
                ProjectStore.beforeTakingBackTheNoteForTesting = {
                    ProjectStore.beforeTakingBackTheNoteForTesting = nil
                    try? Data("From another Mac.".utf8).write(to: book.url.appendingPathComponent(path))
                }
            }
        }

        XCTAssertEqual(said, ["The page is no longer in the notebook; the note \u{201C}Transcription\u{201D} was moved to the Trash because its file changed outside Maugham."])
    }

    /// **A page may be called what the note is called**: the note keeps its
    /// title beside it, so Scribe finds it again. Disable experiment: let the
    /// note step past its siblings' titles and every page makes a note more.
    func test_aPageCalledTranscriptionLeavesTheNoteItsTitle() async throws {
        let book = try await openBook(pageCount: 2)
        try await book.store.updateResearchItem(id: book.pages[0].id, title: "Transcription")

        _ = await book.scribe.transcribe(notebookId: book.notebook.id)

        XCTAssertEqual(try titles(book), ["Transcription", "Page 2"])
        let notes = TreeWalk.find(id: book.notebook.id, in: book.store.manifest.research)?.children?.filter { $0.kind == .document }
        XCTAssertEqual(notes?.map(\.title), ["Transcription"])
        let again = await book.scribe.transcribe(notebookId: book.notebook.id)
        XCTAssertEqual(again, .refused(.nothingToRead))
    }
}
