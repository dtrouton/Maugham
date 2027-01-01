import XCTest
import SwiftUI
@testable import Maugham
@testable import MaughamCore

/// Handwritten pages plan 3, Task 6 (D7, D8): a notebook's checked pages
/// placed as a new piece, by Duplicate's route. Store-level: nothing here
/// presses a mounted control (tripwire 33).
@MainActor
final class NotebookPlacingTests: XCTestCase {

    private var identities: LocalIdentities!
    private var root: URL!
    private var keepAlive: [DocumentStore] = []

    override func setUp() async throws {
        root = TestTemp.root.appendingPathComponent("placing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: root.appendingPathComponent("op-log-state.json"))
    }

    override func tearDown() async throws {
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        keepAlive = []
    }

    private struct Book {
        let url: URL
        let store: ProjectStore
        let ds: DocumentStore
        let notebook: ResearchItem
    }

    private static func words(_ n: Int) -> String { "The words of page \(n)." }

    /// A project of `kind` with a three-page notebook titled `title`, every
    /// page transcribed, pages 1 and 3 checked and page 2 not.
    private func book(_ kind: ProjectType, notebookTitle title: String? = "Lisbon") async throws -> Book {
        let url: URL
        switch kind {
        case .novel: url = try await ProjectFactory.createNovelProject(named: "Book", in: root)
        case .collection: url = try await ProjectFactory.createCollectionProject(named: "Book", in: root)
        case .screenplay: url = try await ProjectFactory.createScreenplayProject(named: "Book", in: root)
        case .shortStory, .unknown: url = try await ProjectFactory.createShortStoryProject(named: "Book", in: root)
        }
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
        var notebook = try await store.makeNotebook(ids: [scans.id])
        if let title {
            _ = try await store.updateResearchItem(id: notebook.id, title: title)
        }
        let pages = try XCTUnwrap(notebook.children)
        let note = try await store.addResearchTextNote(parentId: notebook.id, title: ScribeIngest.noteTitle)
        let body = (1...3).map { "[[\(pages[$0 - 1].title)]]\n\n\(Self.words($0))\n" }.joined(separator: "\n")
        guard case .saved = await ds.saveResearchNote(itemId: note.id, text: body, by: .assistant,
                                                      mustLand: true, from: store) else {
            throw XCTSkip("premise: the note was written")
        }
        var record = NotebookRecord()
        for n in 1...3 {
            let hash = TranscriptionSections.contentHash(ofText: Self.words(n))
            record.pages[pages[n - 1].id] = NotebookRecord.Page(
                state: .read, scribeHash: hash, confirmedHash: n == 2 ? nil : hash)
        }
        try NotebookRecord.write(record, forNotebook: notebook.id, in: url)
        notebook = try XCTUnwrap(TreeWalk.find(id: notebook.id, in: store.manifest.research))
        return Book(url: url, store: store, ds: ds, notebook: notebook)
    }

    private func newPieces(_ book: Book, before: [StructureItem]) -> [StructureItem] {
        let old = Set(TreeWalk.collectIds(in: before))
        return TreeWalk.leaves(in: book.store.manifest.structure).filter { !old.contains($0.id) }
    }

    /// **The words are in the op log, as the author's, and survive a
    /// relaunch**: the piece's `.md` is overwritten behind Maugham, a fresh
    /// store opens the project, and the piece loads through the promotion
    /// door with the placed words, because the op log, not the `.md`, holds
    /// them (ADR 0012). Disable experiment: drop `await mintOpenings(of:
    /// item)` from `addPieceHolding` and no opening is minted at creation:
    /// `XCTAssertTrue failed - the author's own op log holds the opening`, and
    /// `XCTAssertEqual failed: ("Written behind Maugham.") is not equal to
    /// ("The words of page 1.\n\nThe words of page 3.")`.
    func test_aNewChapterHoldsTheCheckedPagesInTheOpLogAsTheAuthors() async throws {
        let book = try await book(.novel)
        let before = book.store.manifest.structure
        let outcome = await NotebookPlacing.placeAsNewPiece(
            notebookId: book.notebook.id, store: book.store, admits: { _ in true })
        guard case .placed(let piece, _) = outcome else { return XCTFail("placed: \(outcome)") }
        XCTAssertEqual(newPieces(book, before: before).map(\.id), [piece.id])
        XCTAssertEqual(piece.title, "Lisbon", "the notebook's own title")
        XCTAssertEqual(piece.startedBy, identities.author.deviceId, "started by this Mac")
        let stored = try XCTUnwrap(TreeWalk.find(id: piece.id, in: book.store.manifest.structure))
        XCTAssertEqual(stored.linkedResearchIds, [book.notebook.id], "linked to its notebook")

        let author = try OpLogStore.opLogFileURL(forDocId: piece.id, deviceSlug: identities.author.slug,
                                                 in: book.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: author.path),
                      "the author's own op log holds the opening")
        XCTAssertEqual(OpLogStore.opLogFileURLs(forDocId: piece.id, in: book.url).map(\.lastPathComponent),
                       [author.lastPathComponent], "no other actor's file")

        let path = try XCTUnwrap(piece.path)
        try Data("Written behind Maugham.\n".utf8).write(to: book.url.appendingPathComponent(path))
        let relaunched = try await ProjectStore.load(from: book.url)
        let ds = try await DocumentStore.open(url: book.url)
        relaunched.documentStore = ds
        ds.projectStore = relaunched
        keepAlive.append(ds)
        let doc = try await DocumentStore.loadManuscript(
            path: path, url: book.url.appendingPathComponent(path), actor: .author, session: "relaunch", presenter: nil, through: ds)
        XCTAssertEqual(doc.displayText.trimmingCharacters(in: .whitespacesAndNewlines),
                       "\(Self.words(1))\n\n\(Self.words(3))",
                       "the checked pages, in page order; page 2 is not checked")
        await doc.close()
    }

    /// **The start-a-piece door refuses: nothing is made** — no row, no
    /// file, no op log. Disable experiment: drop the `guard await
    /// admits(store)` line from `placeAsNewPiece` and the piece is made:
    /// `XCTAssertEqual failed: ("placed(MaughamCore.StructureItem(id: "doc-1fb73acd",
    /// title: "Lisbon", …))") is not equal to ("refusedAndTold")`, and
    /// `("["01-chapter-1.md", "02-lisbon.md"]") is not equal to ("["01-chapter-1.md"]")`.
    func test_aRefusedDoorMakesNothing() async throws {
        let book = try await book(.novel)
        let before = book.store.manifest.structure
        let files = try FileManager.default.contentsOfDirectory(
            atPath: book.url.appendingPathComponent("manuscript").path).sorted()
        let outcome = await NotebookPlacing.placeAsNewPiece(
            notebookId: book.notebook.id, store: book.store, admits: { _ in false })
        XCTAssertEqual(outcome, .refusedAndTold)
        XCTAssertEqual(book.store.manifest.structure, before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(
            atPath: book.url.appendingPathComponent("manuscript").path).sorted(), files)

        // The production door, over a store with no door behind it, fails closed.
        let doorless = try await ProjectStore.load(from: book.url)
        let refused = await NotebookPlacing.placeAsNewPiece(notebookId: book.notebook.id, store: doorless)
        XCTAssertEqual(refused, .refusedAndTold)
        XCTAssertEqual(doorless.manifest.structure, before)
    }

    /// A Collection's is a new prose piece; a filed notebook's own title
    /// gives the project's name for a new piece.
    func test_aCollectionsPieceAndTheFilingsTitle() async throws {
        let book = try await book(.collection, notebookTitle: "Notebook, 20 December 2026")
        let outcome = await NotebookPlacing.placeAsNewPiece(
            notebookId: book.notebook.id, store: book.store, admits: { _ in true })
        guard case .placed(let piece, _) = outcome else { return XCTFail("placed: \(outcome)") }
        XCTAssertEqual(piece.title, NotebookPlacing.untitledPiece)
        XCTAssertEqual(piece.pieceKind, .loose)
        XCTAssertEqual(piece.linkedResearchIds, [book.notebook.id])
        XCTAssertFalse(OpLogStore.opLogFileURLs(forDocId: piece.id, in: book.url).isEmpty)
    }

    /// A screenplay has one document: no destination, and nothing made.
    func test_aScreenplayTakesNoNewPiece() async throws {
        let book = try await book(.screenplay)
        XCTAssertNil(NotebookPlacing.newPieceTitle(book.store.manifest))
        let before = book.store.manifest.structure
        let outcome = await NotebookPlacing.placeAsNewPiece(
            notebookId: book.notebook.id, store: book.store, admits: { _ in true })
        XCTAssertEqual(outcome, .failed(NotebookPlacing.oneDocument))
        XCTAssertEqual(book.store.manifest.structure, before)
    }

    /// Nothing checked: nothing placed, and said.
    func test_nothingCheckedPlacesNothing() async throws {
        let book = try await book(.novel)
        var record = NotebookRecord.load(forNotebook: book.notebook.id, in: book.url)
        for id in record.pages.keys { record.pages[id]?.confirmedHash = nil }
        try NotebookRecord.write(record, forNotebook: book.notebook.id, in: book.url)
        let before = book.store.manifest.structure
        let outcome = await NotebookPlacing.placeAsNewPiece(
            notebookId: book.notebook.id, store: book.store, admits: { _ in true })
        XCTAssertEqual(outcome, .failed(NotebookPlacing.nothingChecked))
        XCTAssertEqual(book.store.manifest.structure, before)
    }

    func test_theDestinationsTitlesAndTheSummary() async throws {
        let novel = try await book(.novel)
        XCTAssertEqual(NotebookPlacing.newPieceTitle(novel.store.manifest), "New Chapter")
        XCTAssertEqual(NotebookPlacing.pieceTitle(notebookTitle: "Notebook, 1 May 2026",
                                                  manifest: novel.store.manifest), "New Chapter")
        XCTAssertEqual(NotebookPlacing.pieceTitle(notebookTitle: "  ", manifest: novel.store.manifest),
                       "New Chapter")
        let composed = await NotebookPlacing.composition(of: novel.notebook.id, store: novel.store)
        let composition = try XCTUnwrap(composed)
        XCTAssertEqual(NotebookPlacing.summary(composition),
                       "Places Page 1 and Page 3. Page 2 isn\u{2019}t checked, so it is left out.")
    }

    /// At the Cursor goes back to the piece with the notebook beside it.
    func test_atTheCursorReturnsToThePieceWithTheNotebookBeside() async throws {
        let book = try await book(.novel)
        let piece = try XCTUnwrap(book.store.manifest.structure.first)
        let atTheDesk = WindowSubject(open: .research(book.notebook.id), faces: .research(book.notebook.id))
        let next = NotebookPlacing.atTheCursor(piece: piece.id, notebook: book.notebook.id, current: atTheDesk,
                                               structure: book.store.manifest.structure,
                                               projectType: book.store.manifest.type)
        XCTAssertEqual(next.open, .item(piece.id))
        XCTAssertEqual(next.beside, .research(book.notebook.id))
        XCTAssertEqual(NotebookPlacing.returnPiece(piece.id, in: book.store.manifest.structure)?.id, piece.id)
        XCTAssertNil(NotebookPlacing.returnPiece("gone", in: book.store.manifest.structure))
    }

    // MARK: - Beside the manuscript (Task 7)

    /// Insert Checked Pages at Cursor says the Insert menu's reason first,
    /// then a notebook with nothing checked.
    func test_theBesideInsertsRefusal() {
        XCTAssertEqual(NotebookPagesBeside.insertRefusal(gate: InsertMenuGate.inReadThrough, checked: 2, titles: nil),
                       InsertMenuGate.inReadThrough)
        XCTAssertEqual(NotebookPagesBeside.insertRefusal(gate: nil, checked: 0, titles: nil),
                       NotebookPlacing.nothingChecked)
        XCTAssertEqual(NotebookPagesBeside.insertRefusal(gate: nil, checked: 2, titles: "Two pages."),
                       "Two pages.")
        XCTAssertNil(NotebookPagesBeside.insertRefusal(gate: nil, checked: 1, titles: nil))
        XCTAssertEqual(NotebookPagesBeside.checkedLine(checked: 2, of: 3), "2 of 3 pages checked")
    }

    /// **Show Pages finds the notebooks that are a piece's research** (the
    /// tree's one answer, `ResearchHomes`), never another piece's; the post names the
    /// notebook the window pulls up.
    func test_showPagesFindsThePiecesLinkedNotebooks() async throws {
        let book = try await book(.novel)
        _ = await NotebookPlacing.placeAsNewPiece(notebookId: book.notebook.id, store: book.store,
                                                  admits: { _ in true })
        let reading = NotebookReading()
        reading.reload(research: book.store.manifest.research, projectURL: book.url,
                       transcription: { ScribeIngest.body(of: $0, store: book.store)?.text })
        let placed = try XCTUnwrap(TreeWalk.leaves(in: book.store.manifest.structure)
            .first { $0.linkedResearchIds != nil })
        let manifest = book.store.manifest
        let homes = ResearchHomes.derive(structure: manifest.structure, research: manifest.research,
                                         projectType: manifest.type)
        XCTAssertEqual(reading.notebooks(of: placed, homes: homes).map(\.id), [book.notebook.id])
        let unlinked = try XCTUnwrap(TreeWalk.leaves(in: manifest.structure).first { $0.id != placed.id })
        XCTAssertEqual(reading.notebooks(of: unlinked, homes: homes), [], "a piece the notebook is not research of")

        XCTAssertEqual(ProjectWindow.pullUpResearch(in: [MaughamEvent.pullUpResearchKey: "nb"]), "nb")
        XCTAssertNil(ProjectWindow.pullUpResearch(in: [MaughamEvent.pullUpKey: "history"]))
    }

    // MARK: - Plan 3 review wave

    /// **The press places what is checked at the press, and says what the
    /// sheet named that it left out**: the sheet named pages 1 and 3; page
    /// 3's check is taken back before the press; the piece holds page 1 and
    /// the outcome names the pages, so the sheet says page 3 was left out.
    /// Disable experiment: make `leftOutSincePlaceOpened` answer nil and
    /// nothing is said: `("nil") is not equal to ("Optional("Page 3 is no
    /// longer checked, so it was left out.")")`.
    func test_aPressPlacingFewerPagesThanTheSheetNamedSaysWhich() async throws {
        let book = try await book(.novel)
        let composed = await NotebookPlacing.composition(of: book.notebook.id, store: book.store)
        let sheet = try XCTUnwrap(composed)
        XCTAssertEqual(sheet.placed, ["Page 1", "Page 3"], "premise")
        var record = NotebookRecord.load(forNotebook: book.notebook.id, in: book.url)
        let page3 = try XCTUnwrap(book.notebook.children?.first { $0.title == "Page 3" })
        record.pages[page3.id]?.confirmedHash = nil
        try NotebookRecord.write(record, forNotebook: book.notebook.id, in: book.url)
        let outcome = await NotebookPlacing.placeAsNewPiece(notebookId: book.notebook.id, store: book.store,
                                                            admits: { _ in true })
        guard case .placed(_, let pages) = outcome else { return XCTFail("placed: \(outcome)") }
        XCTAssertEqual(pages, ["Page 1"])
        XCTAssertEqual(NotebookPlacing.leftOutSincePlaceOpened(named: sheet.placed, placed: pages),
                       "Page 3 is no longer checked, so it was left out.")
        XCTAssertNil(NotebookPlacing.leftOutSincePlaceOpened(named: ["Page 1"], placed: ["Page 1"]))
        XCTAssertEqual(NotebookPlacing.leftOutSincePlaceOpened(named: ["A", "B", "C"], placed: ["B"]),
                       "A and C are no longer checked, so they were left out.")
    }

    /// Copy Text is offered only with text to copy.
    func test_copyTextIsOfferedOnlyWithText() {
        XCTAssertFalse(NotebookPlacing.offersCopy(.init(text: "", placed: ["Page 1"], leftOut: [])),
                       "a checked blank page: nothing to copy, so the clipboard is not cleared")
        XCTAssertTrue(NotebookPlacing.offersCopy(.init(text: "Words.", placed: ["Page 1"], leftOut: [])))
    }

    /// **At the Cursor and Show Pages: the piece in the centre, the notebook
    /// beside it, the column shown** — the one act the window's receiver and
    /// Place…'s closure both make (`openBeside`), from wherever the window was.
    func test_openBesideOpensThePieceThenPullsTheNotebookUp() async throws {
        let book = try await book(.novel)
        let piece = try XCTUnwrap(book.store.manifest.structure.first)
        var subject = WindowSubject.book
        var shown = false
        var position = RightColumnPosition.brief
        NotebookPlacing.openBeside(piece: piece.id, notebook: book.notebook.id,
                                   subject: Binding(get: { subject }, set: { subject = $0 }),
                                   showInspector: Binding(get: { shown }, set: { shown = $0 }),
                                   position: Binding(get: { position }, set: { position = $0 }),
                                   structure: book.store.manifest.structure,
                                   projectType: book.store.manifest.type, memory: nil)
        XCTAssertEqual(subject.open, .item(piece.id), "the piece the writer chose is in the centre")
        XCTAssertEqual(subject.beside, .research(book.notebook.id))
        XCTAssertTrue(shown)
        XCTAssertEqual(position, .pulledUp)
        XCTAssertEqual(ProjectWindow.pullUpPiece(in: [MaughamEvent.pullUpResearchKey: "nb",
                                                      MaughamEvent.pullUpPieceKey: piece.id]), piece.id,
                       "Show Pages' post names its piece")
    }

    /// **At the Cursor is not offered where the last piece takes no inserted
    /// prose** (a screenplay), asked by capability through the Insert menu's
    /// own rule. Disable experiment: drop the `takesInsertedProse` ask from
    /// `returnPiece` and the script is returned to: `XCTAssertNil failed:
    /// "StructureItem(id: …, title: "Scene 1", … path: Optional("manuscript/01-scene-1.fountain") …"`.
    func test_atTheCursorIsNotOfferedForAScreenplay() async throws {
        let script = try await book(.screenplay)
        let piece = try XCTUnwrap(TreeWalk.leaves(in: script.store.manifest.structure).first { $0.type == .document })
        XCTAssertNil(NotebookPlacing.returnPiece(piece.id, in: script.store.manifest.structure))
        XCTAssertFalse(NotebookPlacing.offersAtTheCursor(piece.id, in: script.store.manifest.structure))
        root = root.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let novel = try await book(.novel)
        let chapter = try XCTUnwrap(novel.store.manifest.structure.first)
        XCTAssertEqual(NotebookPlacing.returnPiece(chapter.id, in: novel.store.manifest.structure)?.id, chapter.id)
        XCTAssertTrue(NotebookPlacing.offersAtTheCursor(chapter.id, in: novel.store.manifest.structure))
        XCTAssertTrue(NotebookPlacing.offersAtTheCursor(nil, in: novel.store.manifest.structure),
                      "no piece open: offered, disabled with its reason")
    }

    /// **Insert Checked Pages says what happened**: no editor took them
    /// (never silently inert), and after an insert, which pages were left
    /// out, in the Place… sheet's words. Disable experiment: ignore the
    /// post's answer in `insert` and the refused insert reads as done:
    /// `("inserted(leftOut: Optional("Page 2 isn’t checked, so it is left
    /// out."))") is not equal to ("failed("Nothing was inserted: …")")`.
    func test_theBesideInsertSaysWhatHappened() async throws {
        let book = try await book(.novel)
        var posted: [String] = []
        let refused = await NotebookPagesBeside.insert(notebookId: book.notebook.id, store: book.store,
                                                       post: { posted.append($0); return false })
        XCTAssertEqual(refused, .failed(NotebookPagesBeside.notInserted))
        let inserted = await NotebookPagesBeside.insert(notebookId: book.notebook.id, store: book.store,
                                                        post: { posted.append($0); return true })
        XCTAssertEqual(inserted, .inserted(leftOut: "Page 2 isn\u{2019}t checked, so it is left out."))
        XCTAssertEqual(posted, Array(repeating: "\(Self.words(1))\n\n\(Self.words(3))", count: 2))
    }

    /// **The door is asked last** (#176 S4): what the writer typed has landed
    /// by then, and a check taken back while the door answers is not placed.
    /// Disable experiments: drop `placeAsNewPiece`'s `settle` and the edit is
    /// still waiting when the door is asked; compose before the door and page
    /// 3 is placed.
    func test_theDoorIsAskedOnceNothingIsLeftToSettle() async throws {
        let book = try await book(.novel)
        let note = try XCTUnwrap(ScribeIngest.transcriptionNote(in: book.notebook.id, store: book.store))
        let body = try XCTUnwrap(ScribeIngest.body(of: note, store: book.store)).text
        book.ds.scheduleNoteSave(itemId: note.id, text: "Mine.\n\n" + body)
        let page3 = try XCTUnwrap(book.notebook.children?.first { $0.title == "Page 3" })
        var waiting: Bool?

        let outcome = await NotebookPlacing.placeAsNewPiece(notebookId: book.notebook.id, store: book.store) { store in
            waiting = book.ds.researchNoteHasPendingSave(itemId: note.id)
            ScribeIngest.updatePage(page3.id, of: book.notebook.id, in: store) { $0.confirmedHash = nil }
            return true
        }

        XCTAssertEqual(waiting, false, "the writer's typing landed first")
        guard case .placed(_, let pages) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(pages, ["Page 1"])
    }

    /// **Copy Text copies what is checked at the press** (#176 S5): a check
    /// taken back since the sheet opened is not copied, and said; with none
    /// left nothing is put, so the clipboard is as it was. Disable experiment:
    /// put the sheet's own composition and page 3's words are copied.
    func test_copyTextCopiesWhatIsCheckedAtThePress() async throws {
        let book = try await book(.novel)
        let composed = await NotebookPlacing.composition(of: book.notebook.id, store: book.store)
        let sheet = try XCTUnwrap(composed)
        let pages = try XCTUnwrap(book.notebook.children)
        var put: [String] = []
        func press() async -> NotebookPlacing.Copied {
            await NotebookPlacing.copy(notebookId: book.notebook.id, store: book.store, named: sheet.placed,
                                       put: { put.append($0) })
        }

        let whole = await press()
        XCTAssertEqual(whole, .copied(leftOut: nil))
        ScribeIngest.updatePage(pages[2].id, of: book.notebook.id, in: book.store) { $0.confirmedHash = nil }
        let fewer = await press()
        XCTAssertEqual(fewer, .copied(leftOut: "Page 3 is no longer checked, so it was left out."))
        XCTAssertEqual(put, ["\(Self.words(1))\n\n\(Self.words(3))", Self.words(1)])

        ScribeIngest.updatePage(pages[0].id, of: book.notebook.id, in: book.store) { $0.confirmedHash = nil }
        let none = await press()
        XCTAssertEqual(none, .failed(NotebookPlacing.nothingChecked))
        XCTAssertEqual(put.count, 2, "the clipboard is not cleared")
    }
}
