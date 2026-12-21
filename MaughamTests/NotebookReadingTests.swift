import XCTest
import SwiftUI
import MaughamCore
@testable import Maugham

/// **What the writer sees of Scribe** (handwritten pages plan 2, Task 4): the
/// offers on a notebook and its pages, the row's line, the refusals and the
/// end-of-run notice, as pure values of (notebook, record, run, AI toggle);
/// the window's cache read off the disk; and the tree's verbs driven against
/// a Scribe whose environment is closures (no CLI, no mounted view).
@MainActor
final class NotebookReadingTests: XCTestCase {

    // MARK: - Values

    private static func page(_ id: String, _ title: String) -> ResearchItem {
        ResearchItem(id: id, title: title, type: .asset, kind: .image, path: "research/\(id).jpg",
                     addedAt: Date())
    }

    private static func notebook(_ id: String = "nb", pages: Int = 4, note: Bool = true) -> ResearchItem {
        var children = (1...pages).map { page("p\($0)", "Page \($0)") }
        if note {
            children.insert(ResearchItem(id: "t", title: "Transcription", type: .asset, kind: .document,
                                         path: "research/t.md", addedAt: Date()), at: 1)
        }
        return ResearchItem(id: id, title: "Notebook, 20 December 2026", type: .group, kind: nil,
                            path: "research/\(id)", addedAt: Date(), children: children, role: .notebook)
    }

    private static func record(_ states: [String: NotebookRecord.State]) -> NotebookRecord {
        NotebookRecord(pages: states.mapValues { NotebookRecord.Page(state: $0) })
    }

    private static let off = NotebookReading.claudeIsOff

    // MARK: - The notebook's offer

    func test_nothingRead_offersTranscribe() {
        let offer = NotebookReading.offer(for: Self.notebook(), notebook: nil, record: NotebookRecord(),
                                          liveNotebookId: nil, claudeIsOn: true)
        XCTAssertEqual(offer, NotebookReadingOffer(verb: .transcribe(notebookId: "nb"),
                                                   title: "Transcribe", refusal: nil))
    }

    func test_somePagesRead_offersTranscribeRemainingPages() {
        let offer = NotebookReading.offer(for: Self.notebook(), notebook: nil,
                                          record: Self.record(["p1": .read, "p3": .failed]),
                                          liveNotebookId: nil, claudeIsOn: true)
        XCTAssertEqual(offer?.title, "Transcribe Remaining Pages")
        XCTAssertEqual(offer?.verb, .transcribe(notebookId: "nb"))
        // A failed page is not read: Transcribe, not Remaining, when nothing is.
        XCTAssertEqual(NotebookReading.offer(for: Self.notebook(), notebook: nil,
                                             record: Self.record(["p3": .failed]),
                                             liveNotebookId: nil, claudeIsOn: true)?.title, "Transcribe")
    }

    func test_transcribeIsNotOfferedWhenEveryPageIsRead() {
        let all = Self.record(["p1": .read, "p2": .read, "p3": .read, "p4": .read])
        XCTAssertNil(NotebookReading.offer(for: Self.notebook(), notebook: nil, record: all,
                                           liveNotebookId: nil, claudeIsOn: true))
        // Control: one page short of all, it is offered.
        let short = Self.record(["p1": .read, "p2": .read, "p3": .read])
        XCTAssertNotNil(NotebookReading.offer(for: Self.notebook(), notebook: nil, record: short,
                                              liveNotebookId: nil, claudeIsOn: true))
    }

    func test_whileItsNotebookIsRead_stopReadingReplacesTranscribe_evenWithClaudeOff() {
        let offer = NotebookReading.offer(for: Self.notebook(), notebook: nil, record: NotebookRecord(),
                                          liveNotebookId: "nb", claudeIsOn: false)
        XCTAssertEqual(offer, NotebookReadingOffer(verb: .stopReading, title: "Stop Reading", refusal: nil))
    }

    func test_theVerbsAreDisabledWithTheAppsSentenceWhenClaudeIsOff() {
        XCTAssertEqual(Self.off, "Claude access is off in Settings \u{2014} turn on "
                       + "\u{201C}Allow Claude to connect (MCP)\u{201D} to transcribe your notebooks.")
        let transcribe = NotebookReading.offer(for: Self.notebook(), notebook: nil, record: NotebookRecord(),
                                               liveNotebookId: nil, claudeIsOn: false)
        XCTAssertEqual(transcribe?.title, "Transcribe", "still drawn")
        XCTAssertEqual(transcribe?.refusal, Self.off)
        let nb = Self.notebook()
        let readAgain = NotebookReading.offer(for: Self.page("p1", "Page 1"), notebook: nb,
                                              record: Self.record(["p1": .read]),
                                              liveNotebookId: nil, claudeIsOn: false)
        XCTAssertEqual(readAgain?.refusal, Self.off)
        let reading = NotebookReading()
        XCTAssertEqual(NotebookReading.refusal(liveNotebookId: nil, claudeIsOn: false, notebookId: nil), Self.off)
        XCTAssertEqual(reading.inboxRefusal, NotebookReading.notWired, "no Scribe yet")
        // Control: on, nothing running, nothing refuses.
        XCTAssertNil(NotebookReading.offer(for: Self.notebook(), notebook: nil, record: NotebookRecord(),
                                           liveNotebookId: nil, claudeIsOn: true)?.refusal)
        XCTAssertNil(NotebookReading.offer(for: Self.page("p1", "Page 1"), notebook: nb,
                                           record: Self.record(["p1": .read]),
                                           liveNotebookId: nil, claudeIsOn: true)?.refusal)
    }

    func test_anotherNotebookBeingRead_disablesTranscribeAndReadAgain() {
        let transcribe = NotebookReading.offer(for: Self.notebook(), notebook: nil, record: NotebookRecord(),
                                               liveNotebookId: "other", claudeIsOn: true)
        XCTAssertEqual(transcribe?.refusal, NotebookReading.anotherNotebookIsBeingRead)
        let nb = Self.notebook()
        XCTAssertEqual(NotebookReading.offer(for: Self.page("p1", "Page 1"), notebook: nb,
                                             record: Self.record(["p1": .read]),
                                             liveNotebookId: "nb", claudeIsOn: true)?.refusal,
                       NotebookReading.thisNotebookIsBeingRead)
    }

    /// **Read Again on any page of a notebook, whatever its state** (review
    /// wave F2): an unread page may hold text Scribe has no record of (a lost
    /// record, a conversation's), and Read Again is how it is replaced.
    func test_readAgainIsOfferedOnEveryPageWhateverItsState() {
        let nb = Self.notebook()
        let record = Self.record(["p1": .read, "p2": .failed])
        func offer(_ id: String) -> NotebookReadingOffer? {
            NotebookReading.offer(for: Self.page(id, id), notebook: nb, record: record,
                                  liveNotebookId: nil, claudeIsOn: true)
        }
        XCTAssertEqual(offer("p1"), NotebookReadingOffer(verb: .readAgain(notebookId: "nb", pageId: "p1"),
                                                         title: "Read Again", refusal: nil))
        XCTAssertEqual(offer("p2")?.verb, .readAgain(notebookId: "nb", pageId: "p2"))
        XCTAssertEqual(offer("p3")?.verb, .readAgain(notebookId: "nb", pageId: "p3"), "an unread page too")
    }

    /// **Two pages with one title draw both verbs disabled, naming it**
    /// (review wave F4).
    func test_twoPagesWithOneTitleDrawTheVerbsDisabled() {
        var nb = Self.notebook(pages: 3)
        nb.children?.append(Self.page("p9", "Page 2"))
        let sentence = "Two pages are both called \u{201C}Page 2\u{201D}. Rename one, then transcribe."
        XCTAssertEqual(NotebookReading.offer(for: nb, notebook: nil, record: NotebookRecord(),
                                             liveNotebookId: nil, claudeIsOn: true)?.refusal, sentence)
        XCTAssertEqual(NotebookReading.offer(for: Self.page("p1", "Page 1"), notebook: nb, record: NotebookRecord(),
                                             liveNotebookId: nil, claudeIsOn: true)?.refusal, sentence)
        XCTAssertEqual(NotebookReading.sentence(for: .duplicatePageTitle("Page 2")), sentence)
        // Control: titles that differ refuse nothing.
        XCTAssertNil(NotebookReading.offer(for: Self.notebook(pages: 3), notebook: nil, record: NotebookRecord(),
                                           liveNotebookId: nil, claudeIsOn: true)?.refusal)
    }

    /// **A page whose title cannot head its section draws both verbs
    /// disabled, naming it** (plan 3 review, F1), with Scribe's own sentence.
    /// Disable experiment: drop the unmarkable ask from `titleRefusal`:
    /// `("nil") is not equal to ("Optional("A page called “Left ]] right”
    /// can’t head its text in the transcription. Rename it, then transcribe.")")`.
    func test_aPageTitleThatCannotBeAMarkerDrawsTheVerbsDisabled() {
        var nb = Self.notebook(pages: 2)
        nb.children?.append(Self.page("p9", "Left ]] right"))
        let sentence = "A page called \u{201C}Left ]] right\u{201D} can\u{2019}t head its text in the transcription. "
            + "Rename it, then transcribe."
        XCTAssertEqual(NotebookReading.titleRefusal(nb), sentence)
        XCTAssertEqual(NotebookReading.offer(for: nb, notebook: nil, record: NotebookRecord(),
                                             liveNotebookId: nil, claudeIsOn: true)?.refusal, sentence)
        XCTAssertEqual(NotebookReading.sentence(for: .unmarkablePageTitle("Left ]] right")), sentence)
        XCTAssertNil(NotebookReading.titleRefusal(Self.notebook(pages: 2)))
    }

    private func cacheRoot() throws -> URL {
        let root = TestTemp.root.appendingPathComponent("reading-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// **A page row finds its notebook in the cache**, built at reload, never
    /// by walking the tree in a row's body (tripwire 4).
    func test_theCacheOffersOnANotebooksPagesOnly() throws {
        let reading = NotebookReading()
        let nb = Self.notebook()
        let plain = ResearchItem(id: "g", title: "Scans", type: .group, kind: nil, path: "research/g",
                                 addedAt: Date(), children: [Self.page("x", "IMG_1")])
        XCTAssertNil(reading.offer(for: nb.children![0]), "before a reload the cache knows no page")
        reading.reload(research: [nb, plain], projectURL: try cacheRoot())
        XCTAssertEqual(reading.notebookOfPage["p1"]?.id, "nb")
        XCTAssertEqual(reading.offer(for: nb.children![0])?.verb, .readAgain(notebookId: "nb", pageId: "p1"))
        XCTAssertNil(reading.offer(for: Self.page("x", "IMG_1")), "not a notebook's page")
        XCTAssertNil(reading.offer(for: plain))
        XCTAssertNil(reading.offer(for: nb.children![1]), "the transcription is not a page")
        XCTAssertEqual(reading.offer(for: nb)?.title, "Transcribe")
        XCTAssertNil(reading.offer(for: nb, mayChange: false), "hidden, never disabled")
    }

    /// **A page recorded read whose section is gone reads unread** (review
    /// wave F7), in the row's count and the Transcribe offer; a note that
    /// will not read changes nothing. Disable experiment: store the loaded
    /// record unadjusted in `reload` and the count reads 2 of 4.
    func test_aReadPageWhoseSectionIsGoneCountsAsUnread() throws {
        let root = try cacheRoot()
        let nb = Self.notebook()
        try NotebookRecord.write(Self.record(["p1": .read, "p2": .read]), forNotebook: "nb", in: root)
        let body = TranscriptionSections.markerLine(forPage: "Page 1") + "\n\nOne.\n"
        let reading = NotebookReading()

        reading.reload(research: [nb], projectURL: root, transcription: { _ in body })
        XCTAssertEqual(reading.lines["nb"], "1 of 4 pages read")
        XCTAssertEqual(reading.offer(for: nb)?.title, "Transcribe Remaining Pages")

        reading.reload(research: [nb], projectURL: root, transcription: { _ in nil })
        XCTAssertEqual(reading.lines["nb"], "2 of 4 pages read", "an unreadable note says nothing new")
        reading.reload(research: [Self.notebook(note: false)], projectURL: root, transcription: { _ in "x" })
        XCTAssertNil(reading.lines["nb"], "no note: nothing read")
    }

    // MARK: - The row's line

    func test_theLiveLineNamesTheNotebooksPage_notTheRunsCount() {
        let nb = Self.notebook()
        // Transcribe Remaining Pages: the run's first of one is the notebook's third of four.
        XCTAssertEqual(NotebookReading.statusLine(
            notebook: nb, record: Self.record(["p1": .read, "p2": .read]),
            runState: .reading(notebookId: "nb", page: 1, of: 2, pageId: "p3")), "Reading page 3 of 4")
        XCTAssertEqual(NotebookReading.statusLine(
            notebook: nb, record: NotebookRecord(),
            runState: .checking(notebookId: "nb", page: 1, of: 1, pageId: "p4")), "Checking page 4 of 4")
        // Another notebook's run: this one says its record.
        XCTAssertEqual(NotebookReading.statusLine(
            notebook: nb, record: Self.record(["p1": .read]),
            runState: .reading(notebookId: "other", page: 1, of: 1, pageId: "p1")), "1 of 4 pages read")
    }

    func test_atRest_theLineIsTheRecords() {
        let nb = Self.notebook()
        XCTAssertNil(NotebookReading.statusLine(notebook: nb, record: NotebookRecord(), runState: .idle))
        XCTAssertEqual(NotebookReading.statusLine(notebook: nb, record: Self.record(["p1": .read, "p2": .read,
                                                                                     "p3": .read]),
                                                  runState: .idle), "3 of 4 pages read")
        XCTAssertEqual(NotebookReading.statusLine(notebook: nb, record: Self.record(["p1": .read, "p4": .failed]),
                                                  runState: .idle),
                       "1 of 4 pages read \u{00B7} Page 4 couldn\u{2019}t be read")
        XCTAssertEqual(NotebookReading.statusLine(notebook: nb, record: Self.record(["p2": .failed, "p4": .failed]),
                                                  runState: .idle),
                       "0 of 4 pages read \u{00B7} 2 pages couldn\u{2019}t be read")
        XCTAssertEqual(NotebookReading.statusLine(notebook: Self.notebook(pages: 1, note: false),
                                                  record: Self.record(["p1": .read]), runState: .idle),
                       "1 of 1 page read")
    }

    /// A blank page is recorded read with an empty section (`ScribeIngest`):
    /// it is counted read, never a page that couldn't be read, and the run's
    /// notice says it is blank.
    func test_aBlankPageIsNotCountedAsAFailure() {
        let nb = Self.notebook(pages: 2, note: false)
        let blank = NotebookRecord(pages: [
            "p1": .init(state: .read, scribeHash: TranscriptionSections.contentHash(ofText: "x")),
            "p2": .init(state: .read, scribeHash: TranscriptionSections.contentHash(ofText: ""))])
        XCTAssertEqual(NotebookReading.statusLine(notebook: nb, record: blank, runState: .idle),
                       "2 of 2 pages read")
        let summary = ScribeOrchestrator.Summary(
            notebookId: "nb",
            pages: [.init(pageId: "p1", pageTitle: "Page 1", outcome: .read(checkFailure: nil)),
                    .init(pageId: "p2", pageTitle: "Page 2", outcome: .blank(checkFailure: nil))],
            stopped: false, at: Date())
        let notice = NotebookReading.notice(for: .finished(summary), notebookTitle: { _ in "Notebook" })
        XCTAssertEqual(notice?.message, "\u{201C}Notebook\u{201D}: Page 2 is blank.")
        XCTAssertFalse(notice?.message.contains("couldn\u{2019}t") ?? true)
    }

    // MARK: - What a run's end tells

    private static func summary(_ pages: [(String, ScribeOrchestrator.PageOutcome)],
                                stopped: Bool = false) -> ScribeOrchestrator.Summary {
        ScribeOrchestrator.Summary(
            notebookId: "nb",
            pages: pages.enumerated().map { .init(pageId: "p\($0.offset)", pageTitle: $0.element.0,
                                                  outcome: $0.element.1) },
            stopped: stopped, at: Date())
    }

    func test_aRunThatWentWellTellsNothingBeyondTheLine() {
        let clean = Self.summary([("Page 1", .read(checkFailure: nil)), ("Page 2", .read(checkFailure: nil))])
        XCTAssertNil(NotebookReading.notice(for: .finished(clean), notebookTitle: { _ in "N" }))
        // Stopped by the writer, with the check of the page in flight stopped: nothing to tell.
        let stopped = Self.summary([("Page 1", .read(checkFailure: ScribeOrchestrator.checkStopped))],
                                   stopped: true)
        XCTAssertNil(NotebookReading.notice(for: .finished(stopped), notebookTitle: { _ in "N" }))
        XCTAssertNil(NotebookReading.notice(for: .idle, notebookTitle: { _ in "N" }))
        XCTAssertNil(NotebookReading.notice(
            for: .reading(notebookId: "nb", page: 1, of: 1, pageId: "p"), notebookTitle: { _ in "N" }))
    }

    func test_aRunTellsWhatFailedWhatWasKeptAndWhatWasNotChecked() {
        let reason = RoundNarrative.failureCopy(.unusableOutput, session: .transcription)
        let summary = Self.summary([
            ("Page 1", .failed(reason)), ("Page 2", .keptWritersText), ("Page 3", .failed(reason)),
            ("Page 4", .read(checkFailure: "The check stalled.")), ("Page 5", .read(checkFailure: nil))])
        let notice = NotebookReading.notice(for: .finished(summary), notebookTitle: { $0 == "nb" ? "Notebook" : nil })
        XCTAssertEqual(notice, NotebookReadingNotice(
            notebookId: "nb",
            message: "\u{201C}Notebook\u{201D}: Page 1 and Page 3 couldn\u{2019}t be read \u{2014} "
                + reason + " "
                + "Your edits to Page 2 were kept. "
                + "Page 4 couldn\u{2019}t be checked \u{2014} The check stalled."))
    }

    func test_aRunThatCouldNotStartSaysWhy() {
        let notice = NotebookReading.notice(for: .failed(notebookId: "nb", failure: .run(.cliNotFound)),
                                            notebookTitle: { _ in nil })
        XCTAssertEqual(notice?.message, RoundNarrative.failureCopy(.cliNotFound, session: .transcription))
        let every = Self.summary([("Page 1", .failed("Gone."))])
        XCTAssertEqual(NotebookReading.notice(for: .failed(notebookId: "nb", failure: .everyPageFailed(every)),
                                              notebookTitle: { _ in nil })?.message,
                       "Page 1 couldn\u{2019}t be read \u{2014} Gone.")
    }

    func test_listsReadAsProse() {
        XCTAssertEqual(NotebookReading.listed(["Page 1"]), "Page 1")
        XCTAssertEqual(NotebookReading.listed(["Page 1", "Page 2"]), "Page 1 and Page 2")
        XCTAssertEqual(NotebookReading.listed(["A", "B", "C"]), "A, B and C")
    }

    func test_everyRefusalIsSaid_exceptTheOneThatIsAsked() {
        XCTAssertEqual(NotebookReading.sentence(for: .claudeIsOff), Self.off)
        XCTAssertEqual(NotebookReading.sentence(for: .busy(notebookId: "x")),
                       NotebookReading.anotherNotebookIsBeingRead)
        XCTAssertEqual(NotebookReading.sentence(for: .nothingToRead), "Every page of this notebook has been read.")
        XCTAssertNotNil(NotebookReading.sentence(for: .notWired))
        XCTAssertNotNil(NotebookReading.sentence(for: .notANotebook))
        XCTAssertNotNil(NotebookReading.sentence(for: .noSuchPage))
        XCTAssertNil(NotebookReading.sentence(for: .asksBeforeReplacing(pageTitle: "Page 2", sectionHash: "h",
                                                                        standing: .writersEdit)))
        XCTAssertEqual(ReadAgainAsk(notebookId: "nb", pageId: "p2", pageTitle: "Page 2", consentedHash: "h",
                                    standing: .writersEdit).title,
                       "Page 2\u{2019}s text has been edited. Read it again and replace your edits?")
        // Text Scribe holds no record of was not "edited": the question says only what is true.
        XCTAssertEqual(ReadAgainAsk(notebookId: "nb", pageId: "p2", pageTitle: "Page 2", consentedHash: "h",
                                    standing: .notRecorded).title,
                       "Page 2 already has text. Read it again and replace that text?")
    }

    /// The review wave's outcomes, each told in its own true sentence.
    func test_unrecordedTextUnrecordedWordsAndARefusalAreEachSaid() {
        let summary = Self.summary([("Page 1", .keptUnrecordedText), ("Page 2", .writtenNotRecorded),
                                    ("Page 3", .blank(checkFailure: "The check stalled."))])
        XCTAssertEqual(NotebookReading.notice(for: .finished(summary), notebookTitle: { _ in nil })?.message,
                       "Page 1 already has text in Transcription. Use Read Again to replace it. "
                       + "Page 2\u{2019}s text was written to Transcription, but Maugham couldn\u{2019}t record "
                       + "reading it, so Read Again will ask before replacing it. "
                       + "Page 3 couldn\u{2019}t be checked \u{2014} The check stalled. Page 3 is blank.")
        XCTAssertFalse(NotebookReading.notice(for: .finished(Self.summary([("Page 1", .keptUnrecordedText)])),
                                              notebookTitle: { _ in nil })?.message.contains("edits") ?? true,
                       "text Scribe has no record of is never called the writer's edits")
        XCTAssertEqual(NotebookReading.notice(for: .failed(notebookId: "nb", failure: .refused("Stopped.")),
                                              notebookTitle: { _ in "N" })?.message, "\u{201C}N\u{201D}: Stopped.")
    }

    // MARK: - The window's cache

    func test_theCacheReadsEachNotebooksRecord_andFollowsTheRun() throws {
        let root = try cacheRoot()
        let nb = Self.notebook()
        try NotebookRecord.write(Self.record(["p1": .read, "p2": .failed]), forNotebook: "nb", in: root)
        let reading = NotebookReading()

        reading.reload(research: [nb], projectURL: root)
        XCTAssertEqual(reading.lines["nb"], "1 of 4 pages read \u{00B7} Page 2 couldn\u{2019}t be read")

        reading.follow(runState: .reading(notebookId: "nb", page: 1, of: 3, pageId: "p2"),
                       liveNotebookId: "nb", claudeIsOn: true)
        XCTAssertEqual(reading.lines["nb"], "Reading page 2 of 4")
        XCTAssertEqual(reading.offer(for: nb)?.verb, .stopReading)

        // Another Mac's read arrives: the record is read again.
        try NotebookRecord.write(Self.record(["p1": .read, "p2": .read, "p3": .read, "p4": .read]),
                                 forNotebook: "nb", in: root)
        reading.follow(runState: .idle, liveNotebookId: nil, claudeIsOn: true)
        XCTAssertEqual(reading.lines["nb"], "1 of 4 pages read \u{00B7} Page 2 couldn\u{2019}t be read",
                       "nothing re-read until told")
        reading.reload(research: [nb], projectURL: root)
        XCTAssertEqual(reading.lines["nb"], "4 of 4 pages read")
        XCTAssertNil(reading.offer(for: nb))
    }

    /// The presenter's `.notebook` arm tells the window (another Mac's read).
    func test_aNotebookRecordArrivingIsPostedToTheProject() async throws {
        let root = TestTemp.root.appendingPathComponent("presenter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = try await ProjectFactory.createNovelProject(named: "Arrivals", in: root)
        let ds = try await DocumentStore.open(url: url)
        defer { Task { await ds.close() } }
        let expectation = XCTNSNotificationExpectation(name: .maughamNotebookRecordChanged)
        ds.presenterDidChangeSubitem(at: url.appendingPathComponent(".maugham/notebooks/res-1a2b3c4d.json"))
        await fulfillment(of: [expectation], timeout: 5)
    }

    // MARK: - The tree's verbs

    private var runners: [ScribeOrchestratorTests.ScriptedRunner] = []
    private var landings: [ScribeOrchestrator.Landing] = []

    /// A Scribe over a two-page notebook whose Page 2 the writer edited.
    private func scribe(enabled: Bool = true) -> ScribeOrchestrator {
        let pages = [ScribeOrchestrator.Notebook.Page(id: "p1", title: "Page 1"),
                     ScribeOrchestrator.Notebook.Page(id: "p2", title: "Page 2")]
        let body = [TranscriptionSections.markerLine(forPage: "Page 1"), "", "Scribe's words.", "",
                    TranscriptionSections.markerLine(forPage: "Page 2"), "", "The writer's own words.", ""]
            .joined(separator: "\n")
        let record = NotebookRecord(pages: [
            "p1": .init(state: .read, scribeHash: TranscriptionSections.contentHash(ofText: "Scribe's words.")),
            "p2": .init(state: .read, scribeHash: TranscriptionSections.contentHash(ofText: "What Scribe read."))])
        let config = TestTemp.root.appendingPathComponent("mcp-\(UUID().uuidString).json")
        let environment = ScribeOrchestrator.Environment(
            projectId: "project",
            isEnabled: { enabled },
            notebook: { id in id == "nb" ? .init(id: "nb", pages: pages) : nil },
            record: { _ in record },
            transcription: { _ in body },
            crossedOut: { .leaveOut },
            writeMCPConfig: {
                try Data("{}".utf8).write(to: config)
                return config
            },
            makeRunner: { [unowned self] _, model in
                let runner = ScribeOrchestratorTests.ScriptedRunner(
                    model: model,
                    answer: { message in
                        message.hasPrefix("Check a transcription")
                            ? .resultText(#"{"doubts": []}"#)
                            : .resultText(#"{"text": "A new reading."}"#)
                    },
                    onHold: { _ in })
                self.runners.append(runner)
                return runner
            },
            land: { [unowned self] landing in
                self.landings.append(landing)
                return .landed
            },
            recordFailure: { _, _, _ in },
            recordCheck: { _, _, _ in })
        let scribe = ScribeOrchestrator()
        scribe.configure(environment: environment)
        return scribe
    }

    private func tree() async throws -> (BinderTreeVerbs, BinderTreeSectionsState, ProjectStore) {
        let root = TestTemp.root.appendingPathComponent("verbs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = try await ProjectFactory.createNovelProject(named: "Verbs", in: root)
        let store = try await ProjectStore.load(from: url)
        let state = BinderTreeSectionsState()
        return (BinderTreeVerbs(store: store, state: state, subject: .constant(.book)), state, store)
    }

    func test_readAgainDoesNotReplaceWithoutTheSecondCall() async throws {
        let (verbs, state, store) = try await tree()
        let scribe = scribe()
        state.notebookReading.scribe = scribe

        await verbs.performNotebookReading(.readAgain(notebookId: "nb", pageId: "p2"))?.value

        let hash = TranscriptionSections.contentHash(ofText: "The writer's own words.")
        let ask = ReadAgainAsk(notebookId: "nb", pageId: "p2", pageTitle: "Page 2", consentedHash: hash, standing: .writersEdit)
        XCTAssertEqual(state.pendingAlert, .confirmReadAgain(ask), "asked, naming the page and the text")
        XCTAssertTrue(runners.isEmpty, "no session spent")
        XCTAssertTrue(landings.isEmpty, "nothing written")
        XCTAssertFalse(scribe.isRunning)

        await BinderTreeVerbs.confirmReadAgain(ask, store: store, state: state)?.value

        XCTAssertEqual(landings.map(\.page.id), ["p2"])
        XCTAssertEqual(landings.map(\.consentedHash), [hash], "consenting to replace exactly that text")
        XCTAssertEqual(runners.count, 2, "a read and a check")
    }

    /// **Replace asks read-through again** (review wave F7): read-through
    /// that began while the question was up refuses it, and nothing is
    /// read. Disable experiment: drop `confirmReadAgain`'s read-through ask
    /// and a read is spent.
    func test_replaceAsksReadThroughAgain() async throws {
        let (_, state, store) = try await tree()
        let group = try await store.addResearchGroup(parentId: nil, title: "Notebook", role: .notebook)
        let chapter = try XCTUnwrap(store.manifest.structure.first)
        try await store.linkResearch(researchId: group.id, toDocumentId: chapter.id)
        state.figureReadThrough = ReadThroughGate(
            pieces: [chapter.id], structure: store.manifest.structure, research: store.manifest.research,
            projectType: store.manifest.type, figures: [], figureLines: [])
        let scribe = scribe()
        state.notebookReading.scribe = scribe
        let ask = ReadAgainAsk(notebookId: group.id, pageId: "p2", pageTitle: "Page 2", consentedHash: "h",
                               standing: .writersEdit)

        XCTAssertNil(BinderTreeVerbs.confirmReadAgain(ask, store: store, state: state))

        XCTAssertNotNil(state.pendingError, "said")
        XCTAssertTrue(runners.isEmpty)
        XCTAssertTrue(landings.isEmpty)
    }

    func test_readAgainOnAPageScribeStillOwns_isNotAsked() async throws {
        let (verbs, state, _) = try await tree()
        let scribe = scribe()
        state.notebookReading.scribe = scribe

        await verbs.performNotebookReading(.readAgain(notebookId: "nb", pageId: "p1"))?.value

        XCTAssertNil(state.pendingAlert)
        XCTAssertEqual(landings.map(\.consentedHash), [nil])
    }

    func test_aRefusedVerbIsSaidInTheTreesAlert() async throws {
        let (verbs, state, _) = try await tree()
        XCTAssertNil(verbs.performNotebookReading(.transcribe(notebookId: "nb")))
        XCTAssertEqual(state.pendingError, NotebookReading.notWired, "no Scribe yet")

        // `NotebookReading.scribe` is weak: the roster holds Scribe.
        state.pendingAlert = nil
        let off = scribe(enabled: false)
        state.notebookReading.scribe = off
        await verbs.performNotebookReading(.transcribe(notebookId: "nb"))?.value
        XCTAssertEqual(state.pendingError, Self.off)
        XCTAssertTrue(runners.isEmpty)

        state.pendingAlert = nil
        let on = scribe()
        state.notebookReading.scribe = on
        await verbs.performNotebookReading(.transcribe(notebookId: "nb"))?.value
        XCTAssertEqual(state.pendingError, "Every page of this notebook has been read.")
    }

    func test_theInboxsFilingShowsTheNotebookThenReadsIt() async throws {
        let (_, state, store) = try await tree()
        let scans = try await store.addResearchGroup(parentId: nil, title: "Notebook", role: .notebook)
        var subject = WindowSubject.book
        let binding = Binding(get: { subject }, set: { subject = $0 })
        let verbs = BinderTreeVerbs(store: store, state: state, subject: binding)
        let scribe = scribe()
        state.notebookReading.scribe = scribe

        await verbs.transcribeFiled(scans)?.value

        XCTAssertEqual(subject.lastClicked, .research(scans.id), "the notebook is selected, as a click would")
        XCTAssertEqual(state.pendingError, NotebookReading.sentence(for: .notANotebook),
                       "and Scribe was asked to read it")
    }

    func test_stopReadingCancelsTheRun() async throws {
        let (verbs, state, _) = try await tree()
        let scribe = ScribeOrchestrator()
        state.notebookReading.scribe = scribe
        XCTAssertNil(verbs.performNotebookReading(.stopReading), "nothing to await, nothing refused")
        XCTAssertNil(state.pendingAlert)
    }

    // MARK: - The cross-out setting's words

    func test_theCrossOutSettingIsLabelledInTheWritersWords() {
        XCTAssertEqual(ProjectSettingsSheet.crossedOutLabel, "Crossed-out writing")
        XCTAssertEqual(CrossedOutWriting.allCases.map(ProjectSettingsSheet.crossedOutTitle),
                       ["Leave out", "Keep struck through"])
    }
}
