import XCTest
import SwiftUI
import MaughamCore
@testable import Maugham

/// **The desk against a real project** (handwritten pages plan 3, Task 3):
/// the model wired to the production note door and the tree's cache, no
/// window. What a desk mount does on its reload signal (`model.reload()`) is
/// called here directly; nothing is pressed (tripwire 33).
@MainActor
final class NotebookDeskTests: XCTestCase {

    private var keepAlive: [DocumentStore] = []

    override func tearDown() async throws {
        for ds in keepAlive { await ds.close() }
        keepAlive = []
        try await super.tearDown()
    }

    private struct Book {
        let url: URL
        let store: ProjectStore
        let ds: DocumentStore
        var notebook: ResearchItem
        let pages: [ResearchItem]
        let note: ResearchItem
        let reading: NotebookReading
        let model: NotebookDeskModel
    }

    static func words(_ n: Int) -> String { "The words of page \(n)." }

    private static func body(_ pages: [Int]) -> String {
        pages.map { "[[Page \($0)]]\n\n\(words($0))\n" }.joined(separator: "\n")
    }

    /// A notebook of three pages, Scribe's `Transcription` note holding
    /// `sections`, the record saying each of them was read.
    private func openBook(sections: [Int] = [1, 2, 3]) async throws -> Book {
        let root = TestTemp.root.appendingPathComponent("desk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = try await ProjectFactory.createCollectionProject(named: "Notebooks", in: root)
        let store = try await ProjectStore.load(from: url)
        let ds = try await DocumentStore.open(url: url)
        store.documentStore = ds
        ds.projectStore = store
        keepAlive.append(ds)
        let scans = try await store.addResearchItem(parentId: nil, title: "Scans", kind: nil)
        for i in 1...3 {
            let source = root.appendingPathComponent("IMG_000\(i).jpg")
            try Data("page \(i)".utf8).write(to: source)
            _ = try await store.addResearchAsset(parentId: scans.id, fromURL: source)
        }
        let notebook = try await store.makeNotebook(ids: [scans.id])
        let pages = try XCTUnwrap(notebook.children)
        let note = try await store.addResearchTextNote(parentId: notebook.id, title: ScribeIngest.noteTitle)
        guard case .saved = await ds.saveResearchNote(itemId: note.id, text: Self.body(sections), by: .assistant,
                                                      mustLand: true, from: store) else {
            throw XCTSkip("premise: the note was written")
        }
        var record = NotebookRecord()
        for n in sections {
            record.pages[pages[n - 1].id] = NotebookRecord.Page(
                state: .read, scribeHash: TranscriptionSections.contentHash(ofText: Self.words(n)))
        }
        try NotebookRecord.write(record, forNotebook: notebook.id, in: url)

        let reading = NotebookReading()
        reading.reload(research: store.manifest.research, projectURL: url,
                       transcription: { ScribeIngest.body(of: $0, store: store)?.text })
        let model = NotebookDeskModel()
        model.environment = .production(store: store, documentStore: ds, reading: reading)
        let current = try XCTUnwrap(TreeWalk.find(id: notebook.id, in: store.manifest.research))
        model.show(notebook: current, noteId: note.id, record: reading.records[notebook.id] ?? NotebookRecord(),
                   root: url)
        return Book(url: url, store: store, ds: ds, notebook: current, pages: pages, note: note,
                    reading: reading, model: model)
    }

    private func noteText(_ book: Book) throws -> String {
        try String(contentsOf: book.url.appendingPathComponent(try XCTUnwrap(book.note.path)), encoding: .utf8)
    }

    private func section(_ book: Book, _ title: String) throws -> String? {
        TranscriptionSections(parsing: try noteText(book)).section(forPage: title)?.text
    }

    // MARK: - The route

    /// A notebook opens the desk; its page and its note open as before.
    func test_aNotebookRoutesToTheDesk() async throws {
        let book = try await openBook()
        XCTAssertEqual(ProjectWindow.researchCentreRoute(id: book.notebook.id, in: book.store.manifest),
                       .notebook(book.notebook))
        guard case .preview = ProjectWindow.researchCentreRoute(id: book.pages[0].id, in: book.store.manifest) else {
            return XCTFail("a page previews")
        }
        guard case .note = ProjectWindow.researchCentreRoute(id: book.note.id, in: book.store.manifest) else {
            return XCTFail("the note opens in the note editor")
        }
        XCTAssertTrue(ResearchSubjectCentre.drawsTheRefusalLine(.notebook(book.notebook)),
                      "the posture's line stands over the desk's text")
        XCTAssertEqual(NotebookDesk.postureItem(for: book.notebook.id, in: book.store), book.note.id,
                       "the desk is locked by its note's posture")
    }

    /// **D1**: the inbox's Transcribe… and the banner's Show open the desk in
    /// the centre, where they put the notebook beside before. Disable
    /// experiment: `openInCentre` through `ClickRule.navigate` leaves `open`
    /// on the Book (`project` is not `research(…)`).
    func test_openInCentrePutsTheNotebookInTheCentre() async throws {
        let book = try await openBook()
        var subject = WindowSubject.book
        let binding = Binding(get: { subject }, set: { subject = $0 })
        binding.openInCentre(.research(book.notebook.id), in: book.store)
        XCTAssertEqual(subject.open, .research(book.notebook.id))
        XCTAssertNil(subject.beside)
    }

    /// The note beside a desk that edits it reads: never a second editor on
    /// one note. Disable experiment: drop the `deskNote` arm of `centreShows`
    /// and it answers false.
    func test_theNoteBesideTheDeskReads() async throws {
        let book = try await openBook()
        var subject = WindowSubject.book
        subject.open = .research(book.notebook.id)
        let deskNote = PulledUpView.deskNote(open: subject.open, store: book.store)
        XCTAssertEqual(deskNote, book.note.id)
        XCTAssertTrue(PulledUpView.centreShows(.research(book.note.id),
                                               centre: .init(subject: subject, deskNote: deskNote)))
        XCTAssertNil(PulledUpView.deskNote(open: .research(book.note.id), store: book.store),
                     "control: a note in the centre is not a desk")
    }

    // MARK: - Typing

    /// **One save path**: typing on page 2 hands the whole body to the note
    /// door; once it lands, page 2's section holds the words and every other
    /// byte is as it was.
    func test_typingOnAPageSavesThatSectionThroughTheDoor() async throws {
        let book = try await openBook()
        let before = try noteText(book)
        book.model.select(book.pages[1].id)
        XCTAssertEqual(book.model.editor.text, Self.words(2))
        book.model.typed("The writer's fix.")
        XCTAssertTrue(book.ds.researchNoteHasPendingSave(itemId: book.note.id), "the door's debounce holds it")
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        let after = try noteText(book)
        XCTAssertEqual(after, before.replacingOccurrences(of: Self.words(2), with: "The writer's fix."))
    }

    /// **A page switch loses nothing**: the typed text is the door's, not the
    /// view's. Switching back shows it.
    func test_aPageSwitchKeepsWhatWasTyped() async throws {
        let book = try await openBook()
        book.model.select(book.pages[1].id)
        book.model.typed("Typed on page two.")
        book.model.select(book.pages[0].id)
        XCTAssertEqual(book.model.editor.text, Self.words(1))
        book.model.select(book.pages[1].id)
        XCTAssertEqual(book.model.editor.text, "Typed on page two.")
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        XCTAssertEqual(try section(book, "Page 2"), "Typed on page two.")
    }

    /// **Scribe's landing while the desk is open shows up and keeps the
    /// typed text**: the writer's edit to page 2 is pending; a write behind
    /// the desk (Scribe replacing page 3 as `land` does: settle the door,
    /// read, write through the door) sees it; the desk re-reads and holds
    /// both, and the caret's text is not replaced.
    func test_aWriteBehindTheDeskKeepsTheTypedText() async throws {
        let book = try await openBook()
        book.model.select(book.pages[1].id)
        book.model.typed("Typed while Scribe read.")
        let generation = book.model.editor.generation
        // Scribe's `land`: settle the door, then read the note, then write.
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        let current = try noteText(book)
        let scribes = TranscriptionSections(parsing: current)
            .replacingSection(forPage: "Page 3", with: "Scribe's second reading.", pageOrder: ["Page 1", "Page 2", "Page 3"])
        guard case .saved = await book.ds.saveResearchNote(itemId: book.note.id, text: scribes, by: .assistant,
                                                           mustLand: true, from: book.store) else {
            return XCTFail("premise: the write behind landed")
        }
        book.model.reload()
        XCTAssertEqual(book.model.sections.section(forPage: "Page 3")?.text, "Scribe's second reading.")
        XCTAssertEqual(book.model.sections.section(forPage: "Page 2")?.text, "Typed while Scribe read.")
        XCTAssertEqual(book.model.editor.generation, generation, "the writer's own words are not put back under the caret")
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        XCTAssertEqual(try section(book, "Page 2"), "Typed while Scribe read.")
        XCTAssertEqual(try section(book, "Page 3"), "Scribe's second reading.")
    }

    /// **Typing that comes after the write behind is merged, not written
    /// over it**: the door holds an edit made from the old body when the
    /// reload comes; the desk puts this page's words over the file's other
    /// sections and saves that. Disable experiment: skip the merge and the
    /// pending body (composed from the old text) puts page 3's old text back:
    /// `("The words of page 3.") is not equal to ("Scribe's second reading.")`.
    func test_typingAfterAWriteBehindIsMergedIntoIt() async throws {
        let book = try await openBook()
        let current = try noteText(book)
        let scribes = TranscriptionSections(parsing: current)
            .replacingSection(forPage: "Page 3", with: "Scribe's second reading.", pageOrder: ["Page 1", "Page 2", "Page 3"])
        guard case .saved = await book.ds.saveResearchNote(itemId: book.note.id, text: scribes, by: .assistant,
                                                           mustLand: true, from: book.store) else {
            return XCTFail("premise: the write behind landed")
        }
        // The writer types before the desk has re-read the file.
        book.model.select(book.pages[1].id)
        book.model.typed("Typed before the re-read.")
        book.model.reload()
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        XCTAssertEqual(try section(book, "Page 2"), "Typed before the re-read.")
        XCTAssertEqual(try section(book, "Page 3"), "Scribe's second reading.")
    }

    /// **A marker rename while the desk is open**: page 2 renamed in the
    /// tree carries its marker; the desk shows the page under its new title,
    /// with the typed text.
    func test_aRenamedPageKeepsItsTextOnTheDesk() async throws {
        var book = try await openBook()
        book.model.select(book.pages[1].id)
        book.model.typed("Typed before the rename.")
        try await book.store.updateResearchItem(id: book.pages[1].id, title: "The river")
        book.notebook = try XCTUnwrap(TreeWalk.find(id: book.notebook.id, in: book.store.manifest.research))
        book.model.show(notebook: book.notebook, noteId: book.note.id,
                        record: book.reading.records[book.notebook.id] ?? NotebookRecord(), root: book.url)
        book.model.reload()
        XCTAssertEqual(book.model.selectedPage?.title, "The river")
        XCTAssertEqual(book.model.sections.section(forPage: "The river")?.text, "Typed before the rename.")
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        XCTAssertEqual(try section(book, "The river"), "Typed before the rename.")
    }

    /// A page with no section yet gains one in page order once it holds
    /// words; blank typing writes nothing.
    func test_typingOnAnUnreadPageAddsItsSectionInPageOrder() async throws {
        let book = try await openBook(sections: [1, 3])
        book.model.select(book.pages[1].id)
        XCTAssertEqual(book.model.editor.text, "")
        book.model.typed("   ")
        XCTAssertFalse(book.ds.researchNoteHasPendingSave(itemId: book.note.id), "blank typing writes nothing")
        book.model.typed("Typed by hand.")
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        XCTAssertEqual(TranscriptionSections(parsing: try noteText(book)).sections.map(\.title),
                       ["Page 1", "Page 2", "Page 3"])
    }

    /// **The tree's cache follows the desk's text** (a note save posts no
    /// event): page 2 is recorded read but its section was deleted, so its row
    /// counts it unread; the desk types it back and the row counts it read
    /// with no reload. Disable experiment: leave `bodyChanged` unwired and the
    /// state stays `.unread`.
    func test_theTreesCacheFollowsTheDesksTyping() async throws {
        let book = try await openBook()
        let body = try noteText(book)
        let without = body.replacingOccurrences(of: "[[Page 2]]\n\n\(Self.words(2))\n\n", with: "")
        guard case .saved = await book.ds.saveResearchNote(itemId: book.note.id, text: without, from: book.store) else {
            return XCTFail("premise")
        }
        book.reading.reload(research: book.store.manifest.research, projectURL: book.url,
                            transcription: { ScribeIngest.body(of: $0, store: book.store)?.text })
        XCTAssertEqual(book.reading.records[book.notebook.id]?.page(book.pages[1].id).state, .unread, "premise")
        book.model.reload()
        book.model.select(book.pages[1].id)
        book.model.typed("Typed back.")
        XCTAssertEqual(book.reading.records[book.notebook.id]?.page(book.pages[1].id).state, .read)
    }

    /// An unreadable note writes nothing, whatever is typed (RULING-7).
    func test_anUnreadableNoteTakesNoTyping() async throws {
        let book = try await openBook()
        try Data([0xFF, 0xFE, 0xFD]).write(to: book.url.appendingPathComponent(try XCTUnwrap(book.note.path)))
        book.model.reload()
        XCTAssertNotNil(book.model.loadFailure)
        book.model.typed("Over the unreadable bytes.")
        XCTAssertFalse(book.ds.researchNoteHasPendingSave(itemId: book.note.id))
    }

    // MARK: - What the writer is told

    func test_eachPagesCaption() {
        typealias M = NotebookDeskModel
        XCTAssertEqual(M.caption(hasSection: false, state: nil, read: .unread).text, "Not read yet")
        XCTAssertTrue(M.caption(hasSection: false, state: nil, read: .failed).warns)
        XCTAssertEqual(M.caption(hasSection: false, state: nil, read: .failed).text, "Couldn\u{2019}t be read")
        XCTAssertEqual(M.caption(hasSection: true, state: .unchecked, read: .read).text, "Unchecked")
        XCTAssertEqual(M.caption(hasSection: true, state: .checked, read: .read).text, "Checked")
        XCTAssertEqual(M.caption(hasSection: true, state: .changedSinceChecked, read: .read).text,
                       "Changed since checked")
        XCTAssertTrue(M.caption(hasSection: true, state: .changedSinceChecked, read: .read).warns)
        XCTAssertEqual(M.pageNotice(title: "Page 4", hasSection: false,
                                    page: NotebookRecord.Page(state: .failed, failure: "The bridge was not running.")),
                       "Page 4 couldn\u{2019}t be read \u{2014} The bridge was not running.")
        XCTAssertEqual(M.pageNotice(title: "Page 4", hasSection: false, page: NotebookRecord.Page()),
                       "Page 4 hasn\u{2019}t been read yet. Type its text here, or transcribe it.")
        XCTAssertNil(M.pageNotice(title: "Page 4", hasSection: true, page: NotebookRecord.Page()))
    }

    /// Every page shows Unchecked until Confirm (Task 5) stamps one; a
    /// confirmed page reads Checked from the same rule.
    func test_thumbnailsShowEachPagesState() async throws {
        let book = try await openBook(sections: [1, 2])
        XCTAssertEqual(book.model.thumbnails.map(\.caption), ["Unchecked", "Unchecked", "Not read yet"])
        var record = book.model.record
        record.pages[book.pages[0].id]?.confirmedHash = TranscriptionSections.contentHash(ofText: Self.words(1))
        book.model.show(notebook: book.notebook, noteId: book.note.id, record: record, root: book.url)
        XCTAssertEqual(book.model.thumbnails.map(\.caption), ["Checked", "Unchecked", "Not read yet"])
    }

    // MARK: - Doubts and what was left out (Task 4)

    private static let region = NotebookRecord.Region(x: 0.1, y: 0.2, width: 0.3, height: 0.1)

    /// Page `n`'s record gains `doubts` and `leftOut`, written, and the desk shown it.
    private func give(_ book: Book, page n: Int, doubts: [NotebookRecord.Doubt],
                      leftOut: [NotebookRecord.LeftOut] = []) throws {
        var record = NotebookRecord.load(forNotebook: book.notebook.id, in: book.url)
        record.pages[book.pages[n - 1].id]?.doubts = doubts
        record.pages[book.pages[n - 1].id]?.leftOut = leftOut
        try NotebookRecord.write(record, forNotebook: book.notebook.id, in: book.url)
        book.reading.reload(research: book.store.manifest.research, projectURL: book.url,
                            transcription: { ScribeIngest.body(of: $0, store: book.store)?.text })
        book.model.show(notebook: book.notebook, noteId: book.note.id,
                        record: book.reading.records[book.notebook.id] ?? NotebookRecord(), root: book.url)
    }

    /// **A quote is underlined only where it stands once.** Twice, it is not
    /// underlined at all (which one Scribe meant is not recorded); gone, or
    /// settled by the writer, it is not open. Disable experiment: underline
    /// the first place (`found.first`) and the twice-over doubt gets a range:
    /// `XCTAssertNil failed: "{4, 4}"`.
    func test_aDoubtIsUnderlinedOnlyWhereItsWordsStandOnce() {
        let text = "The fair fair maid of Perth."
        let page = NotebookRecord.Page(state: .read, doubts: [
            .init(quote: "maid", reason: "Could be \u{201C}main\u{201D}.", region: nil),
            .init(quote: "fair", reason: "Smudged.", region: nil),
            .init(quote: "Dundee", reason: "Gone from the text.", region: nil),
            .init(quote: "Perth", reason: "Settled by hand.", region: nil, settled: true),
        ])
        let doubts = NotebookDeskModel.doubts(of: page, inText: text)
        XCTAssertEqual(doubts.map(\.doubt.quote), ["maid", "fair"])
        XCTAssertEqual(doubts[0].range, NSRange(location: 14, length: 4))
        XCTAssertEqual(doubts[0].occurrences, 1)
        XCTAssertNil(doubts[1].range)
        XCTAssertEqual(doubts[1].occurrences, 2)
        XCTAssertEqual(NotebookReview.occurrences(of: "aa", in: "aaa").count, 2, "overlapping counts twice")
        XCTAssertEqual(NotebookDeskModel.doubtLine(doubts[1]),
                       "Scribe wasn\u{2019}t sure of \u{201C}fair\u{201D}: Smudged. "
                       + "These words are on this page 2 times, so none is underlined.")
        XCTAssertEqual(NotebookDeskModel.doubtLine(doubts[0]),
                       "Scribe wasn\u{2019}t sure of \u{201C}maid\u{201D}: Could be \u{201C}main\u{201D}.")
    }

    /// A doubt's range is in UTF-16, the text view's own units.
    func test_aDoubtsRangeCountsInTheTextViewsUnits() {
        let page = NotebookRecord.Page(doubts: [.init(quote: "caf\u{00E9}", reason: "r", region: nil)])
        let doubts = NotebookDeskModel.doubts(of: page, inText: "\u{1F4D6} caf\u{00E9}")
        XCTAssertEqual(doubts.first?.range, NSRange(location: 3, length: 4))
    }

    /// **Next Doubt steps through the page's open doubts**: each press
    /// selects the words (where they stand once) and zooms the photograph to
    /// the region, round to the first.
    func test_nextDoubtSelectsTheWordsAndZoomsToTheRegion() async throws {
        let book = try await openBook()
        try give(book, page: 2, doubts: [
            .init(quote: "words", reason: "Could be \u{201C}wards\u{201D}.", region: Self.region),
            .init(quote: "page", reason: "Faint.", region: nil),
        ])
        book.model.select(book.pages[1].id)
        XCTAssertEqual(book.model.doubts.count, 2)
        XCTAssertNil(book.model.currentDoubt, "nothing is selected before the first press")
        book.model.nextDoubt()
        XCTAssertEqual(book.model.currentDoubt?.doubt.quote, "words")
        XCTAssertEqual(book.model.reveal?.range, NSRange(location: 4, length: 5))
        XCTAssertEqual(book.model.focus?.region, Self.region)
        XCTAssertEqual(book.model.regions, [PhotographRegion(region: Self.region, style: .current)])
        let first = try XCTUnwrap(book.model.focus?.ticket)
        book.model.nextDoubt()
        XCTAssertEqual(book.model.currentDoubt?.doubt.quote, "page")
        XCTAssertNil(book.model.focus?.region, "no region fits the page")
        XCTAssertNotEqual(book.model.focus?.ticket, first, "each press is a new ticket")
        book.model.nextDoubt()
        XCTAssertEqual(book.model.currentDoubt?.doubt.quote, "words", "round to the first")
        book.model.select(book.pages[0].id)
        XCTAssertTrue(book.model.doubts.isEmpty, "page 1 has none")
        XCTAssertNil(book.model.currentDoubt)
    }

    /// **Editing the words settles a doubt**: once the quote is gone from
    /// the typed text, it is no longer open, and nothing is written to the
    /// record.
    func test_editingTheWordsSettlesTheDoubt() async throws {
        let book = try await openBook()
        try give(book, page: 2, doubts: [.init(quote: "words", reason: "r", region: nil)])
        book.model.select(book.pages[1].id)
        book.model.nextDoubt()
        book.model.typed("The wards of page 2.")
        XCTAssertTrue(book.model.doubts.isEmpty)
        XCTAssertNil(book.model.currentDoubt)
        XCTAssertEqual(NotebookRecord.load(forNotebook: book.notebook.id, in: book.url)
                        .page(book.pages[1].id).doubts.first?.settled, false, "the record is not touched")
    }

    /// **Keep as Written settles the doubt in the record, never the note**,
    /// and the tree's cache takes the record at once. Disable experiment:
    /// `updateRecord` returning without writing leaves it open:
    /// `XCTAssertEqual failed: ("[false, false]") is not equal to ("[true, false]")`.
    func test_keepAsWrittenSettlesTheDoubtInTheRecordOnly() async throws {
        let book = try await openBook()
        try give(book, page: 2, doubts: [.init(quote: "words", reason: "r", region: nil),
                                         .init(quote: "page", reason: "s", region: nil)])
        book.model.select(book.pages[1].id)
        let noteBefore = try noteText(book)
        book.model.nextDoubt()
        XCTAssertTrue(book.model.settleCurrentDoubt())
        let stored = NotebookRecord.load(forNotebook: book.notebook.id, in: book.url).page(book.pages[1].id)
        XCTAssertEqual(stored.doubts.map(\.settled), [true, false])
        XCTAssertEqual(try noteText(book), noteBefore, "not a byte of the note")
        XCTAssertFalse(book.ds.researchNoteHasPendingSave(itemId: book.note.id))
        XCTAssertEqual(book.model.doubts.map(\.doubt.quote), ["page"])
        XCTAssertEqual(book.reading.records[book.notebook.id]?.page(book.pages[1].id).doubts.map(\.settled),
                       [true, false], "the cache has it with no reload")
        XCTAssertNil(book.model.verbFailure)
    }

    /// The header says what was left out, and stepping visits only the
    /// passages with a place on the page.
    func test_theLeftOutLineStepsThroughThePlacedPassages() async throws {
        let book = try await openBook()
        let other = NotebookRecord.Region(x: 0.5, y: 0.5, width: 0.2, height: 0.2)
        try give(book, page: 1, doubts: [],
                 leftOut: [.init(region: Self.region), .init(region: nil), .init(region: other)])
        book.model.select(book.pages[0].id)
        XCTAssertEqual(NotebookDeskModel.leftOutLine(count: book.model.leftOut.count),
                       "3 crossed-out passages left out")
        XCTAssertEqual(NotebookDeskModel.leftOutLine(count: 1), "1 crossed-out passage left out")
        book.model.nextLeftOut()
        XCTAssertEqual(book.model.focus?.region, Self.region)
        book.model.nextLeftOut()
        XCTAssertEqual(book.model.focus?.region, other, "the passage with no place is skipped")
        book.model.nextLeftOut()
        XCTAssertEqual(book.model.focus?.region, Self.region)
    }

    // MARK: - Confirm (Task 5)

    private func stored(_ book: Book, _ n: Int) -> NotebookRecord.Page {
        NotebookRecord.load(forNotebook: book.notebook.id, in: book.url).page(book.pages[n - 1].id)
    }

    /// **Confirm Page stamps the text as SAVED**: the desk's pending typing
    /// lands first, the stamp is that saved section's hash, and the desk
    /// moves to the next page not checked. Disable experiment (run with the
    /// next test's): drop the `await settle()` from `confirm` and the stamp
    /// covers the old saved words, not the typed ones:
    /// `XCTAssertEqual failed: ("Optional("3048932443abc71d")") is not equal to ("Optional("a6dea95355ab3a83")")`.
    func test_confirmStampsTheSavedTextAfterTheDesksTypingLands() async throws {
        let book = try await openBook()
        book.model.select(book.pages[0].id)
        book.model.typed("Page one, corrected.")
        XCTAssertTrue(book.ds.researchNoteHasPendingSave(itemId: book.note.id), "premise: typing is pending")
        let confirmed = await book.model.confirm()
        XCTAssertTrue(confirmed)
        XCTAssertEqual(try section(book, "Page 1"), "Page one, corrected.")
        XCTAssertEqual(stored(book, 1).confirmedHash,
                       TranscriptionSections.contentHash(ofText: "Page one, corrected."))
        XCTAssertNotNil(stored(book, 1).confirmedAt)
        XCTAssertEqual(book.model.states[book.pages[0].id], .checked)
        XCTAssertEqual(book.model.selectedPage?.id, book.pages[1].id, "on to the next unchecked page")
        XCTAssertEqual(book.reading.records[book.notebook.id]?.page(book.pages[0].id).confirmedHash,
                       stored(book, 1).confirmedHash, "the tree's cache has it")
    }

    /// **A check never covers words the desk did not show**: the note
    /// changed behind the desk before it re-read; Confirm refuses and stamps
    /// nothing. Disable experiment: drop the saved-equals-shown guard and
    /// the record holds the hash of words the writer never saw:
    /// `XCTAssertNil failed: "07ce949a175e05c4"`.
    func test_confirmRefusesWhenTheSavedTextIsNotWhatTheDeskShows() async throws {
        let book = try await openBook()
        book.model.select(book.pages[0].id)
        let behind = TranscriptionSections(parsing: try noteText(book))
            .replacingSection(forPage: "Page 1", with: "Written behind the desk.", pageOrder: ["Page 1", "Page 2", "Page 3"])
        guard case .saved = await book.ds.saveResearchNote(itemId: book.note.id, text: behind, by: .assistant,
                                                           mustLand: true, from: book.store) else {
            return XCTFail("premise")
        }
        let confirmed = await book.model.confirm()
        XCTAssertFalse(confirmed)
        XCTAssertNil(stored(book, 1).confirmedHash)
        XCTAssertEqual(book.model.verbFailure, NotebookDeskModel.changedAsItWasSaved)

        // **"Look again" looks at the saved text** (plan 3 review): nothing
        // was pending, so the refusal re-read the note; the next Confirm
        // stamps what the writer now sees. Disable experiment: drop the
        // `reload()` from `confirm`'s refusal and the desk keeps the old words:
        // `("The words of page 1.") is not equal to ("Written behind the
        // desk.") - the saved text is shown`; `the next Confirm can succeed`.
        XCTAssertEqual(book.model.editor.text, "Written behind the desk.", "the saved text is shown")
        let again = await book.model.confirm()
        XCTAssertTrue(again, "the next Confirm can succeed")
        XCTAssertEqual(stored(book, 1).confirmedHash, TranscriptionSections.contentHash(ofText: "Written behind the desk."))
    }

    /// A page with no text has nothing to confirm; Unconfirm takes a check back.
    func test_unconfirmTakesTheCheckBackAndAnEmptyPageHasNothingToConfirm() async throws {
        let book = try await openBook(sections: [1, 2])
        book.model.select(book.pages[0].id)
        _ = await book.model.confirm()
        book.model.select(book.pages[0].id)
        XCTAssertTrue(book.model.unconfirm())
        XCTAssertNil(stored(book, 1).confirmedHash)
        XCTAssertEqual(book.model.states[book.pages[0].id], .unchecked)
        book.model.select(book.pages[2].id)
        let empty = await book.model.confirm()
        XCTAssertFalse(empty)
        XCTAssertEqual(book.model.verbFailure, NotebookDeskModel.nothingToConfirm("Page 3"))
    }

    /// **D3: typed at the desk, a checked page stays checked**, stamped again
    /// against the saved text; a change from anywhere else reads Changed
    /// since checked. Disable experiment: drop the `keptChecked` line in
    /// `typed` and the page reads changed the moment it is typed on:
    /// `XCTAssertEqual failed: ("Optional(MaughamCore.NotebookReview.PageState.changedSinceChecked)")
    /// is not equal to ("Optional(MaughamCore.NotebookReview.PageState.checked)") - kept while it is typed`.
    func test_aDeskEditKeepsTheCheckAndAnyOtherChangeDoesNot() async throws {
        let book = try await openBook()
        book.model.restampDelay = .seconds(3600)
        book.model.select(book.pages[0].id)
        _ = await book.model.confirm()
        book.model.select(book.pages[0].id)
        book.model.typed("Page one, fixed at the desk.")
        XCTAssertEqual(book.model.states[book.pages[0].id], .checked, "kept while it is typed")
        XCTAssertEqual(NotebookReading.checkedCount(
            notebook: book.notebook, sections: book.model.sections,
            record: book.reading.records[book.notebook.id] ?? NotebookRecord(),
            kept: [book.pages[0].id: TranscriptionSections.contentHash(ofText: "Page one, fixed at the desk.")]), 1)
        XCTAssertEqual(book.reading.lines[book.notebook.id], "3 of 3 pages read \u{00B7} 1 of 3 checked",
                       "the tree counts it checked too")
        await book.model.settle()
        XCTAssertEqual(stored(book, 1).confirmedHash,
                       TranscriptionSections.contentHash(ofText: "Page one, fixed at the desk."),
                       "stamped against what was saved")
        XCTAssertEqual(book.model.states[book.pages[0].id], .checked)

        // Anyone else's write.
        let behind = TranscriptionSections(parsing: try noteText(book))
            .replacingSection(forPage: "Page 1", with: "Claude's tidy.", pageOrder: ["Page 1", "Page 2", "Page 3"])
        guard case .saved = await book.ds.saveResearchNote(itemId: book.note.id, text: behind, by: .assistant,
                                                           mustLand: true, from: book.store) else {
            return XCTFail("premise")
        }
        book.model.reload()
        XCTAssertEqual(book.model.states[book.pages[0].id], .changedSinceChecked)
    }

    /// Typing on an unchecked page keeps it unchecked, and Unconfirm while a
    /// kept check is pending is not undone by the stamp.
    func test_typingNeverChecksAPageAndUnconfirmWins() async throws {
        let book = try await openBook()
        book.model.restampDelay = .seconds(3600)
        book.model.select(book.pages[1].id)
        book.model.typed("Typed on an unchecked page.")
        await book.model.settle()
        XCTAssertNil(stored(book, 2).confirmedHash)
        book.model.select(book.pages[0].id)
        _ = await book.model.confirm()
        book.model.select(book.pages[0].id)
        book.model.typed("Typed, then unconfirmed.")
        book.model.unconfirm()
        await book.model.settle()
        XCTAssertNil(stored(book, 1).confirmedHash)
        XCTAssertEqual(book.model.states[book.pages[0].id], .unchecked)
    }

    // MARK: - Plan 3 review wave

    /// **The restamp lands on the door's own flush** (⌘S, the window's
    /// close, ⌘Q all run `flushPendingSave`): a check typed on just before
    /// quitting is kept though the timer never fired. Disable experiment:
    /// drop the `followFlush` line from `scheduleRestamp` and the flush lands
    /// the text but not the check: `("Optional("3048932443abc71d")") is not
    /// equal to ("Optional("75192936c5c624b5")") - the check landed with it`.
    func test_theRestampLandsWithTheFlushThatSavesTheTyping() async throws {
        let book = try await openBook()
        book.model.restampDelay = .seconds(3600)
        book.model.select(book.pages[0].id)
        _ = await book.model.confirm()
        book.model.select(book.pages[0].id)
        book.model.typed("Corrected just before quitting.")
        try await book.ds.flushPendingSave(commitOpenEdits: true)
        XCTAssertEqual(try section(book, "Page 1"), "Corrected just before quitting.", "premise: the text landed")
        XCTAssertEqual(stored(book, 1).confirmedHash,
                       TranscriptionSections.contentHash(ofText: "Corrected just before quitting."),
                       "the check landed with it")
    }

    /// **A restamp that would not write says what is true**: the text WAS
    /// saved; only the check was not kept.
    func test_aRestampThatWouldNotWriteSaysTheTextWasSaved() async throws {
        let book = try await openBook()
        book.model.restampDelay = .seconds(3600)
        book.model.select(book.pages[0].id)
        _ = await book.model.confirm()
        book.model.select(book.pages[0].id)
        book.model.environment?.updateRecord = { _, _, _ in nil }
        book.model.typed("Typed while the record would not write.")
        await book.model.settle()
        XCTAssertEqual(try section(book, "Page 1"), "Typed while the record would not write.")
        XCTAssertEqual(book.model.verbFailure, NotebookDeskModel.checkNotKept("Page 1"))
        XCTAssertEqual(NotebookDeskModel.checkNotKept("Page 1"),
                       "Page 1\u{2019}s text was saved, but its check couldn\u{2019}t be kept, so it reads "
                       + "Changed since checked. Confirm it again.")
        XCTAssertEqual(book.model.states[book.pages[0].id], .changedSinceChecked)
    }

    /// **A marker-shaped line typed on the desk, keystroke by keystroke,
    /// is the page's own text** (F1): the saved note holds one section per
    /// page and reads back as typed; nothing is refused.
    func test_typingAMarkerShapedLineKeepsOneSectionPerPage() async throws {
        let book = try await openBook()
        book.model.select(book.pages[0].id)
        let typed = "foo\n[[X]]\nb"
        for end in typed.indices.dropFirst() + [typed.endIndex] {
            book.model.typed(String(typed[..<end]))
            XCTAssertNil(book.model.typingRefusal)
        }
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        let saved = TranscriptionSections(parsing: try noteText(book))
        XCTAssertEqual(saved.sections.map(\.title), ["Page 1", "Page 2", "Page 3"])
        XCTAssertEqual(saved.section(forPage: "Page 1")?.text, typed)
        XCTAssertEqual(saved.composed, try noteText(book))
        book.model.reload()
        XCTAssertEqual(book.model.sections.section(forPage: "Page 1")?.text, typed)
    }

    /// **Page 2's marker pasted on page 1 leaves page 2 untouched and found**.
    func test_pastingAnotherPagesMarkerLeavesThatPage() async throws {
        let book = try await openBook()
        book.model.select(book.pages[0].id)
        book.model.typed("\(Self.words(1))\n[[Page 2]]\nPasted from elsewhere.")
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        XCTAssertEqual(try section(book, "Page 2"), Self.words(2))
        XCTAssertEqual(TranscriptionSections(parsing: try noteText(book)).sections.map(\.title),
                       ["Page 1", "Page 2", "Page 3"])
    }

    /// **A page whose title cannot head its section saves nothing, and says
    /// so with Scribe's sentence**; the typed text stays in the view (the
    /// view owns it) and the note is not touched. Disable experiment: drop
    /// both the title guard and the read-back guard from `typed` and every
    /// keystroke adds another section to the note: `nothing reached the
    /// door`, the note reading `[[Left ]] right]]` / `A` / `[[Left ]] right]]`
    /// / `AB` between pages 2 and 3, and `("nil") is not equal to
    /// ("Optional("A page called “Left ]] right” can’t head its text…")")`.
    /// (The read-back guard alone is pinned by `test_theReadBackRule`; the
    /// Core escape leaves no keystroke that reaches it.)
    func test_aPageWhoseTitleCannotBeAMarkerSavesNothingAndSaysSo() async throws {
        var book = try await openBook()
        try await book.store.updateResearchItem(id: book.pages[1].id, title: "Left ]] right")
        book.notebook = try XCTUnwrap(TreeWalk.find(id: book.notebook.id, in: book.store.manifest.research))
        book.model.show(notebook: book.notebook, noteId: book.note.id,
                        record: book.reading.records[book.notebook.id] ?? NotebookRecord(), root: book.url)
        let before = try noteText(book)
        book.model.select(book.pages[1].id)
        book.model.typed("A")
        book.model.typed("AB")
        XCTAssertFalse(book.ds.researchNoteHasPendingSave(itemId: book.note.id), "nothing reached the door")
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        XCTAssertEqual(try noteText(book), before)
        XCTAssertEqual(book.model.typingRefusal, NotebookReading.unmarkableTitle("Left ]] right"))
        XCTAssertNotNil(NotebookReading.titleRefusal(book.notebook), "the desk locks its text with it")
    }

    /// The read-back rule itself: a body that would not read the page back
    /// as typed, or holds another count of sections, is refused.
    func test_theReadBackRule() {
        let body = "[[Page 1]]\n\nfoo\n"
        XCTAssertTrue(NotebookDeskModel.readsBack(body, page: "Page 1", text: "foo", sections: 1))
        XCTAssertFalse(NotebookDeskModel.readsBack(body, page: "Page 1", text: "bar", sections: 1))
        XCTAssertFalse(NotebookDeskModel.readsBack(body, page: "Page 1", text: "foo", sections: 2))
        XCTAssertFalse(NotebookDeskModel.readsBack(body, page: "A ]] B", text: "foo", sections: 1))
    }

    /// **An outside write that changed the page being typed on is kept and
    /// said** (plan 3 review): the desk does not mark it read, so the save
    /// that puts the writer's text over it keeps the assistant's as a
    /// version and the door says so once. A write to another page merges
    /// silently (`test_typingAfterAWriteBehindIsMergedIntoIt`). Disable
    /// experiment: call `wasRead` before the merge as before and the version
    /// is kept but nothing is said: `("[]") is not equal to ("["The assistant
    /// changed “Transcription” while you were typing. …"]") - said once`.
    func test_anOutsideChangeToThePageBeingTypedOnIsKeptAndSaid() async throws {
        let book = try await openBook()
        var notices: [String] = []
        let token = NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let message = note.userInfo?[MaughamEvent.noticeMessageKey] as? String { notices.append(message) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        book.model.select(book.pages[1].id)
        book.model.typed("Typed first.")
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        let theirs = TranscriptionSections(parsing: try noteText(book))
            .replacingSection(forPage: "Page 2", with: "The assistant's page two.", pageOrder: ["Page 1", "Page 2", "Page 3"])
        guard case .saved = await book.ds.saveResearchNote(itemId: book.note.id, text: theirs, by: .assistant,
                                                           mustLand: true, from: book.store) else {
            return XCTFail("premise: the write behind landed")
        }
        notices = []
        book.model.typed("Typed first, then more.")     // before the desk re-read
        book.model.reload()
        await book.ds.settleResearchNoteEdits(itemId: book.note.id)
        XCTAssertEqual(try section(book, "Page 2"), "Typed first, then more.", "the writer's text stands")
        let versions = ResearchVersionStore(projectURL: book.url).versions(itemId: book.note.id)
        let kept = try versions.map { String(decoding: try ResearchVersionStore(projectURL: book.url).read($0).0, as: UTF8.self) }
        XCTAssertTrue(kept.contains { $0.contains("The assistant's page two.") }, "the other text is a version")
        XCTAssertEqual(notices, [ResearchNoteDoor.typedOverTextWrittenBehind(ScribeIngest.noteTitle, by: .assistant)],
                       "said once")
    }

    /// **The page view beside cannot write** (`Environment.readOnly`): it
    /// never schedules the note, marks it read (which would silence the
    /// door's notice for an editor that typed over a write behind it),
    /// writes the record, or joins a flush, and a re-read shows the file.
    /// Disable experiment: return `self` from `readOnly()`: `("["wasRead",
    /// "schedule", "bodyChanged", "updateRecord", "followFlush"]") is not
    /// equal to ("[]")`, and `XCTAssertNil failed: "NotebookRecord(pages: [:])"`.
    func test_theBesidesEnvironmentCannotWrite() {
        var calls: [String] = []
        let spy = NotebookDeskModel.Environment(
            read: { _ in (.text("[[Page 1]]\n\nOne.\n"), nil) },
            wasRead: { _, _ in calls.append("wasRead") },
            schedule: { _, _ in calls.append("schedule") },
            hasPending: { _ in true },
            bodyChanged: { _, _, _ in calls.append("bodyChanged") },
            settle: { _ in },
            updateRecord: { _, _, _ in calls.append("updateRecord"); return NotebookRecord() },
            followFlush: { _, _ in calls.append("followFlush") })
        let readOnly = spy.readOnly()
        readOnly.wasRead("n", Data())
        readOnly.schedule("n", "body")
        readOnly.bodyChanged("nb", TranscriptionSections(parsing: ""), [:])
        XCTAssertNil(readOnly.updateRecord("nb", "p") { _ in })
        readOnly.followFlush(ObjectIdentifier(self)) {}
        XCTAssertFalse(readOnly.hasPending("n"))
        XCTAssertEqual(calls, [])
        // Control: the spy itself records.
        spy.schedule("n", "body")
        XCTAssertEqual(calls, ["schedule"])
    }

    func test_theNextUncheckedPageAndTheQuestion() {
        let order = ["a", "b", "c"]
        XCTAssertEqual(NotebookDeskModel.nextUnchecked(after: "a", in: order, states: ["b": .checked]), "c")
        XCTAssertEqual(NotebookDeskModel.nextUnchecked(after: "c", in: order, states: ["b": .checked]), "a")
        XCTAssertNil(NotebookDeskModel.nextUnchecked(after: "a", in: order, states: ["b": .checked, "c": .checked]))
        XCTAssertEqual(NotebookDeskModel.nextUnchecked(after: "a", in: order, states: ["b": .changedSinceChecked]), "b")
        XCTAssertEqual(NotebookDeskModel.confirmQuestion(title: "Page 2", openDoubts: 1),
                       "Page 2 has 1 open doubt. Confirm it anyway?")
        XCTAssertEqual(NotebookDeskModel.confirmQuestion(title: "Page 2", openDoubts: 3),
                       "Page 2 has 3 open doubts. Confirm it anyway?")
    }

    /// **D10's lines, cached**: the notebook's row gains the checked count;
    /// the `Transcription` note's row and centre read the mark until every
    /// page is checked; no other row reads either.
    func test_theLinesCountTheChecks() async throws {
        let book = try await openBook()
        XCTAssertEqual(book.reading.lines[book.notebook.id], "3 of 3 pages read")
        XCTAssertEqual(book.reading.line(for: book.note),
                       "Unchecked transcription \u{00B7} 0 of 3 pages checked")
        XCTAssertNil(book.reading.line(for: book.pages[0]))
        for n in [0, 1] {
            book.model.select(book.pages[n].id)
            _ = await book.model.confirm()
        }
        XCTAssertEqual(book.reading.lines[book.notebook.id], "3 of 3 pages read \u{00B7} 2 of 3 checked")
        XCTAssertEqual(book.reading.line(for: book.note),
                       "Unchecked transcription \u{00B7} 2 of 3 pages checked")
        book.model.select(book.pages[2].id)
        _ = await book.model.confirm()
        XCTAssertNil(book.reading.line(for: book.note), "every page checked: no mark")
        XCTAssertEqual(book.reading.lines[book.notebook.id], "3 of 3 pages read \u{00B7} 3 of 3 checked")
        XCTAssertTrue(book.reading.isTranscriptionNoteOfANotebook(book.note.id))
        XCTAssertNil(NotebookReading.transcriptionMark(checked: 1, of: 1))
        XCTAssertEqual(NotebookReading.transcriptionMark(checked: 0, of: 1),
                       "Unchecked transcription \u{00B7} 0 of 1 page checked")
    }
}
