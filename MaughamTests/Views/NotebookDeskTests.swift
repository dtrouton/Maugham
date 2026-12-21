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
}
