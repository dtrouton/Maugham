import XCTest
@testable import MaughamCore
@testable import Maugham

/// **`update_note`** (note versions plan 2, Task 6; ADR 0034): the assistant
/// replaces an existing Research note's body through the note door
/// (`DocumentStore.saveResearchNote(by: .assistant)`), so what it replaces is
/// kept as a version marked as the assistant's and the writer can restore it.
/// Nothing but a Research note is ever written: never the manuscript.
@MainActor
final class UpdateNoteToolTests: XCTestCase {

    private var projectURL: URL!
    private var stores: [DocumentStore] = []

    override func setUp() async throws {
        projectURL = TestTemp.root.appendingPathComponent("updatenote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: projectURL.appendingPathComponent("manuscript"), withIntermediateDirectories: true)
        let identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: projectURL.appendingPathComponent("op-log-state.json"))
        Document.registryCacheForTesting = RegistryCache(
            fileURL: projectURL.appendingPathComponent("registry-cache.json"),
            identity: identities.author.fingerprint)
        Document.admissionMemoryForTesting = AdmissionMemory(
            fileURL: projectURL.appendingPathComponent("admission-memory.json"),
            identity: identities.author.fingerprint)
    }

    override func tearDown() async throws {
        MCPShareLock.readerForTesting = nil
        for observer in noticeObservers { NotificationCenter.default.removeObserver(observer) }
        noticeObservers = []
        for store in stores { await store.close() }
        stores = []
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
        try? FileManager.default.removeItem(at: projectURL)
    }

    // MARK: - Fixture

    private struct Book {
        let ds: DocumentStore
        let store: ProjectStore
        let registry: ProjectRegistry
        let id: String
    }

    private func file(_ relative: String) -> URL { projectURL.appendingPathComponent(relative) }

    private func openBook() async throws -> Book {
        try "Opening.\n".write(to: file("manuscript/a.md"), atomically: true, encoding: .utf8)
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [StructureItem(id: "doc-a", title: "Chapter A", type: .document,
                                      path: "manuscript/a.md")],
            research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: file(ProjectManifest.fileName))
        let ds = try await DocumentStore.open(url: projectURL)
        stores.append(ds)
        let doc = try await Document.load(
            url: file("manuscript/a.md"), actor: .author, session: "boot", presenter: nil)
        await doc.close()
        let store = try await ProjectStore.load(from: projectURL)
        store.documentStore = ds
        ds.projectStore = store
        let registry = ProjectRegistry()
        registry.register(url: projectURL, store: store)
        return Book(ds: ds, store: store, registry: registry, id: ProjectIdentifier.id(for: projectURL))
    }

    /// A Research note holding `text`.
    private func note(_ book: Book, _ text: String, title: String = "Notes") async throws -> ResearchItem {
        let item = try await book.store.addResearchTextNote(parentId: nil, title: title)
        try Data(text.utf8).write(to: file(try XCTUnwrap(item.path)))
        return item
    }

    /// An asset imported from a file named `name` holding `bytes`.
    private func asset(_ book: Book, named name: String, _ bytes: Data) async throws -> ResearchItem {
        let outside = TestTemp.root.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let source = outside.appendingPathComponent(name)
        try bytes.write(to: source)
        return try await book.store.addResearchAsset(parentId: nil, fromURL: source)
    }

    private func text(of item: ResearchItem) throws -> String {
        try String(contentsOf: file(try XCTUnwrap(item.path)), encoding: .utf8)
    }

    private func versions(of item: ResearchItem) -> [ResearchVersion] {
        ResearchVersionStore(projectURL: projectURL).versions(itemId: item.id)
    }

    private func keptText(_ version: ResearchVersion) throws -> String {
        String(decoding: try ResearchVersionStore(projectURL: projectURL).read(version).0, as: UTF8.self)
    }

    private func params(_ book: Book, _ researchId: String, _ body: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "project_id": book.id, "research_id": researchId, "body": body])
    }

    @discardableResult
    private func update(_ book: Book, _ researchId: String, _ body: String) async throws -> UpdateNoteTool.Result {
        let data = try await UpdateNoteTool.handle(paramsJSON: try params(book, researchId, body),
                                                   registry: book.registry)
        return try JSONDecoder().decode(UpdateNoteTool.Result.self, from: data)
    }

    /// The `invalidArgument` message a call threw, or a failure.
    private func refusal(_ call: () async throws -> Void) async -> String {
        do {
            try await call()
            XCTFail("expected a refusal")
            return ""
        } catch MCPError.invalidArgument(let message) {
            return message
        } catch {
            XCTFail("expected invalidArgument, got \(error)")
            return ""
        }
    }

    private struct FakeShare: ShareMetadataReading {
        let canWrite: Bool?
        func read(for url: URL) -> ShareMetadata? {
            ShareMetadata(isShared: true, isOwner: false, canWrite: canWrite, ownerName: "Sam", currentUserName: "Ana")
        }
    }

    // MARK: - The write

    func test_itReplacesTheBody_keepsTheWritersText_andMarksTheVersion() async throws {
        let book = try await openBook()
        let item = try await note(book, "The writer's notes.\n")

        let result = try await update(book, item.id, "The assistant's rewrite.\n")

        XCTAssertEqual(try text(of: item), "The assistant's rewrite.\n")
        XCTAssertEqual(result.id, item.id)
        XCTAssertEqual(result.title, item.title)
        XCTAssertEqual(result.path, item.path)
        XCTAssertTrue(result.kept_previous_version)
        let kept = try XCTUnwrap(versions(of: item).first)
        XCTAssertEqual(versions(of: item).count, 1)
        XCTAssertEqual(kept.payload, .note)
        XCTAssertEqual(try keptText(kept), "The writer's notes.\n")
        XCTAssertEqual(kept.replacedBy, .assistant, "listed as \u{201C}Before the assistant\u{2019}s change\u{201D}")
        let record = try XCTUnwrap(try ResearchNoteRecord.read(forItem: item.id, in: projectURL))
        XCTAssertEqual(record.writtenBy, .assistant, "the text now on disk is the assistant's")
    }

    /// Tripwire 10: the response names the note, never carries its body.
    func test_theResultCarriesNoBody() async throws {
        let book = try await openBook()
        let item = try await note(book, "Before.")
        let body = String(repeating: "A long rewrite. ", count: 2000)
        let data = try await UpdateNoteTool.handle(paramsJSON: try params(book, item.id, body),
                                                   registry: book.registry)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("A long rewrite."))
        XCTAssertLessThan(data.count, 1024)
    }

    func test_aNoteOpenWithAnUnflushedEditKeepsThatEditAsTheVersion() async throws {
        let book = try await openBook()
        let item = try await note(book, "Saved earlier.")
        book.ds.researchNoteDoor.saveDelay = .seconds(3600)
        book.ds.scheduleNoteSave(itemId: item.id, text: "Typed, not yet saved.")
        XCTAssertTrue(book.ds.researchNoteHasPendingSave(itemId: item.id))

        try await update(book, item.id, "The assistant's version.")

        XCTAssertEqual(try text(of: item), "The assistant's version.")
        XCTAssertFalse(book.ds.researchNoteHasPendingSave(itemId: item.id), "the edit was flushed, not dropped")
        let marked = versions(of: item).filter { $0.replacedBy == .assistant }
        XCTAssertEqual(try marked.map(keptText), ["Typed, not yet saved."],
                       "the writer's unsaved edit is the version the assistant replaced")
    }

    /// The door could not save (a file at the path that will not read is
    /// never written over): the call says the note was not changed.
    func test_aSaveTheDoorRefusesSaysTheNoteWasNotChanged() async throws {
        let book = try await openBook()
        let item = try await note(book, "Before.")
        let url = file(try XCTUnwrap(item.path))
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        let message = await refusal { try await self.update(book, item.id, "After.") }
        XCTAssertTrue(message.contains("wasn’t changed"), message)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue, "nothing was written over it")
        XCTAssertTrue(versions(of: item).isEmpty)
    }

    // MARK: - Refusals

    func test_itRefusesATable_APicture_APaletteCard_AGroup_sayingWhatEachIs() async throws {
        let book = try await openBook()
        let table = try await asset(book, named: "model.csv", Data("A,B\n1,2\n".utf8))
        let picture = try await asset(book, named: "harbour.png", Data([0x89, 0x50, 0x4E, 0x47]))
        let pdf = try await asset(book, named: "source.pdf", Data("%PDF-1.4\n".utf8))
        let card = try await book.store.addPaletteCard(title: "Fog", kind: .other)
        let cardText = try text(of: card)
        let group = try await book.store.addResearchItem(parentId: nil, title: "Sources", kind: nil)
        let link = try await book.store.addResearchLink(parentId: nil, title: "Archive",
                                                        url: "https://example.com")
        let tableBytes = try Data(contentsOf: file(try XCTUnwrap(table.path)))

        let cases: [(ResearchItem, String)] = [
            (table, "is a Research table, not a note; use write_research_cells."),
            (picture, "is a picture in Research, not a note"),
            (pdf, "is a PDF in Research, not a note"),
            (card, "is a palette card, not a note"),
            (group, "is a Research group, not a note"),
            (link, "is a web link in Research, not a note"),
        ]
        for (item, says) in cases {
            let message = await refusal { try await self.update(book, item.id, "Overwritten.") }
            XCTAssertTrue(message.hasPrefix("'\(item.title)' (\(item.id)) \(says)"), message)
        }
        XCTAssertEqual(try Data(contentsOf: file(try XCTUnwrap(table.path))), tableBytes)
        XCTAssertEqual(try text(of: card), cardText)
        for (item, _) in cases { XCTAssertTrue(versions(of: item).isEmpty) }
    }

    /// The hard invariant: MCP never writes manuscript text.
    func test_aManuscriptDocumentIsRefused_andNothingOnDiskChanges() async throws {
        let book = try await openBook()
        let before = try Data(contentsOf: file("manuscript/a.md"))
        let message = await refusal { try await self.update(book, "doc-a", "Rewritten chapter.") }
        XCTAssertTrue(message.hasPrefix("'Chapter A' (doc-a) is a manuscript document, not a Research note"), message)
        XCTAssertEqual(try Data(contentsOf: file("manuscript/a.md")), before)
        XCTAssertTrue(ResearchVersionStore(projectURL: projectURL).versions(itemId: "doc-a").isEmpty)
    }

    func test_aFigureIsRefusedSayingItIsAFigure() async throws {
        let book = try await openBook()
        let figure = try await book.store.createFigure(kind: .table, name: "summary", piece: nil)
        let message = await refusal { try await self.update(book, figure.id, "x") }
        XCTAssertTrue(message.hasPrefix("'summary' (\(figure.id)) is a figure, not a Research note"), message)
    }

    func test_itRefusesAViewOnlyShare_andWritesNothing() async throws {
        let book = try await openBook()
        let item = try await note(book, "Mine.")
        MCPShareLock.readerForTesting = FakeShare(canWrite: false)
        // The refusal is the router's, once, for the whole Research write set
        // (`MCPShareLock.researchWriteTools`), so it is asked through the handler.
        let router = MCPRouter()
        MCPToolCatalog.register(router: router, registry: book.registry)
        func viaHandler(_ id: String) async throws -> String {
            let body = #"{"name":"update_note","arguments":{"project_id":"\#(book.id)","research_id":"\#(id)","body":"Theirs."}}"#
            let data = try await MCPToolsCallHandler.handle(paramsJSON: Data(body.utf8), router: router)
            let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            XCTAssertEqual(obj["isError"] as? Bool, true)
            return ((obj["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        }

        var reply = try await viaHandler(item.id)
        XCTAssertTrue(reply.contains(MCPShareLock.viewOnlySentence), reply)
        reply = try await viaHandler("res-nope")
        XCTAssertTrue(reply.contains(MCPShareLock.viewOnlySentence), "refused before the id is looked up")
        XCTAssertEqual(try text(of: item), "Mine.")
        XCTAssertTrue(versions(of: item).isEmpty)

        MCPShareLock.readerForTesting = FakeShare(canWrite: true)
        try await update(book, item.id, "Theirs.")
        XCTAssertEqual(try text(of: item), "Theirs.")
    }

    func test_anUnknownIdSaysToUseListResearch() async throws {
        let book = try await openBook()
        let message = await refusal { try await self.update(book, "res-nope", "x") }
        XCTAssertEqual(message, "No Research item with id 'res-nope'. Use list_research for the ids.")
    }

    func test_aProjectWhoseWindowIsNotReadyIsRefused() async throws {
        let book = try await openBook()
        let item = try await note(book, "Before.")
        book.store.documentStore = nil
        let message = await refusal { try await self.update(book, item.id, "After.") }
        XCTAssertEqual(message, "The project's window is not ready for a Research note.")
        XCTAssertEqual(try text(of: item), "Before.")
    }

    // MARK: - Only a Research note inside a research root (whole-branch C2, I1)

    /// A synced manifest can list a `.document` Research item whose path is
    /// the manuscript or Maugham's own files (`.maugham/ops/…`): the tool
    /// refuses it as not a Research note Maugham can change, and nothing on
    /// disk moves — the hard invariant, MCP never writes manuscript text.
    func test_aResearchItemWhosePathIsOutsideAResearchRootIsRefused_andNothingOnDiskChanges() async throws {
        let book = try await openBook()
        try FileManager.default.createDirectory(at: file(".maugham/ops"), withIntermediateDirectories: true)
        try Data("{\"op\":1}\n".utf8).write(to: file(".maugham/ops/doc-a.jsonl"))
        for (n, path) in ["manuscript/a.md", ".maugham/ops/doc-a.jsonl"].enumerated() {
            let item = ResearchItem(id: "res-stray00\(n)", title: "Stray \(n)", type: .asset,
                                    kind: .document, path: path)
            book.store.manifest.research.append(item)
            let before = try Data(contentsOf: file(path))

            let message = await refusal { try await self.update(book, item.id, "assistant text") }
            XCTAssertTrue(message.hasPrefix("'Stray \(n)' (\(item.id)) is not a Research note Maugham can change"),
                          message)
            XCTAssertEqual(try Data(contentsOf: file(path)), before, "\(path) is untouched")
            XCTAssertTrue(versions(of: item).isEmpty)
        }
    }

    /// A piece's own Research (`pieces/<NN>-<slug>/research/…`) is a research
    /// root: its note is taken by the door and by `update_note`.
    func test_aPieceScopedNoteIsTakenByTheDoorAndByUpdateNote() async throws {
        let url = try await ProjectFactory.createCollectionProject(named: "Anthology", in: projectURL)
        let store = try await ProjectStore.load(from: url)
        let piece = try await store.addLoosePiece(title: "Story A", format: .markdown)
        let ds = try await DocumentStore.open(url: url)
        stores.append(ds)
        store.documentStore = ds
        ds.projectStore = store
        let registry = ProjectRegistry()
        registry.register(url: url, store: store)
        let book = Book(ds: ds, store: store, registry: registry, id: ProjectIdentifier.id(for: url))
        let item = try await store.createResearchNote(scope: .document(piece.id), title: "Harbour")
        let path = try XCTUnwrap(item.path)
        XCTAssertTrue(path.hasPrefix("pieces/") && path.contains("/research/"), "premise: \(path)")

        let saved = await ds.saveResearchNote(itemId: item.id, text: "The writer's.")
        XCTAssertEqual(saved, .saved(keptAVersion: false))
        let result = try await update(book, item.id, "The assistant's.")
        XCTAssertEqual(result.path, path)
        XCTAssertTrue(result.kept_previous_version)
        XCTAssertEqual(try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8),
                       "The assistant's.")
    }

    /// I1: the tool's refusal of a palette card does not rest on the door's
    /// `takes`, which takes cards since they keep versions (2026-11-11): it
    /// asks the role function for a note itself, so cards stay closed to the
    /// assistant (ADR 0034).
    func test_aPaletteCardIsRefusedWhateverP2Says() async throws {
        let book = try await openBook()
        let card = try await book.store.addPaletteCard(title: "Fog", kind: .other)
        XCTAssertEqual(ResearchTextRole.of(card, structure: book.store.manifest.structure,
                                           research: book.store.manifest.research), .paletteCard)
        XCTAssertThrowsError(try UpdateNoteTool.noteItem(card.id, in: book.store))
        let source = try CanvasSourceCensus.source(at: "Maugham/MCP/Tools/UpdateNoteTool.swift")
        XCTAssertFalse(source.contains("ResearchNoteDoor.takes"),
                       "the tool asks `ResearchTextRole.of` for `.note`, never the door's `takes`, which takes cards")
    }

    /// #141 N1 (RULING-61): a card is a card by its group's role, not by its
    /// folder. Renaming the Palette group to "Moods" moves its folder off
    /// `research/palette/`; the card under it is still the writer's, so
    /// `update_note` refuses it as a card and nothing on disk changes (ADR 0034).
    func test_aCardUnderARenamedPaletteGroupIsStillRefused() async throws {
        let book = try await openBook()
        let group = try await book.store.ensurePaletteGroup()
        let added = try await book.store.addPaletteCard(title: "Fog", kind: .other)
        try await book.store.updateResearchItem(id: group.id, title: "Moods")
        let card = try XCTUnwrap(book.store.findResearchItem(id: added.id, in: book.store.manifest.research))
        let path = try XCTUnwrap(card.path)
        XCTAssertFalse(path.hasPrefix(ProjectStore.paletteFolderPath + "/"),
                       "premise: the rename moved the card out of the palette folder — \(path)")
        XCTAssertEqual(ResearchTextRole.of(card, structure: book.store.manifest.structure,
                                           research: book.store.manifest.research), .paletteCard)
        let before = try Data(contentsOf: file(path))

        let message = await refusal { try await self.update(book, card.id, "Overwritten.") }
        XCTAssertTrue(message.hasPrefix("'\(card.title)' (\(card.id)) is a palette card, not a note"), message)
        XCTAssertEqual(try Data(contentsOf: file(path)), before, "the card's bytes are unchanged")
        XCTAssertTrue(versions(of: card).isEmpty)
    }

    // MARK: - Text written behind the editor (#156 N1, N7, N8)

    private final class Heard: @unchecked Sendable { var notices: [String] = [] }   // touched on the main actor only
    private var noticeObservers: [NSObjectProtocol] = []

    private func listen() -> Heard {
        let heard = Heard()
        noticeObservers.append(NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let message = note.userInfo?[MaughamEvent.noticeMessageKey] as? String {
                MainActor.assumeIsolated { heard.notices.append(message) }
            }
        })
        return heard
    }

    /// A debounce clock the test opens (`ResearchNoteDoor.debounceWait`).
    @MainActor private final class DebounceGate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiting.append($0) }
        }
        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    static func typedOver(_ title: String) -> String {
        "The assistant changed \u{201C}\(title)\u{201D} while you were typing. Your text was saved; the assistant\u{2019}s is in the note\u{2019}s Versions."
    }

    /// An editor open on `item` (the door's `opened`, its bytes read) with
    /// `pending` typed and not yet saved; the debounce held shut by `gate`.
    private func openEditor(_ book: Book, on item: ResearchItem, pending: String, gate: DebounceGate) throws {
        book.ds.researchNoteOpened(itemId: item.id)
        book.ds.researchNoteWasRead(itemId: item.id, bytes: Data(try text(of: item).utf8))
        book.ds.researchNoteDoor.debounceWait = { _ in await gate.wait() }
        book.ds.scheduleNoteSave(itemId: item.id, text: pending)
    }

    /// Opens `gate` and returns once the timer's save of `item` has finished.
    private func letTheTimerSaveLand(_ book: Book, _ item: ResearchItem, gate: DebounceGate) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            book.ds.researchNoteDoor.timerSaveFinishedForTesting = { _ in done.resume() }
            gate.open()
        }
        book.ds.researchNoteDoor.timerSaveFinishedForTesting = nil
    }

    /// **N1:** the writer typed while `update_note` wrote — after its flush
    /// of their edit, before its write — so the editor could not reload
    /// (an edit was pending) and their timer's save lands over the
    /// assistant's text. Their text is kept, the assistant's is a version,
    /// and they are told once (D4).
    func test_aKeystrokeDuringTheAssistantsWriteIsSaved_theAssistantsTextIsAVersion_andItIsSaidOnce() async throws {
        let book = try await openBook()
        let item = try await note(book, "Saved earlier.")
        let heard = listen()
        let gate = DebounceGate()
        try openEditor(book, on: item, pending: "Typed.", gate: gate)
        var enqueued = 0
        book.ds.researchNoteDoor.enqueuedForTesting = { [weak ds = book.ds] id in
            enqueued += 1
            // The second save queued is the assistant's: the flush has landed.
            if enqueued == 2 { ds?.scheduleNoteSave(itemId: id, text: "Typed. And more.") }
        }

        try await update(book, item.id, "The assistant's rewrite.")
        book.ds.researchNoteDoor.enqueuedForTesting = nil
        XCTAssertEqual(enqueued, 2, "premise: a flush, then the assistant's save")
        XCTAssertTrue(book.ds.researchNoteHasPendingSave(itemId: item.id), "premise: the keystroke is pending")
        XCTAssertEqual(heard.notices, [], "nothing is said before the writer's save lands")

        await letTheTimerSaveLand(book, item, gate: gate)

        XCTAssertEqual(try text(of: item), "Typed. And more.", "the writer's text is saved")
        XCTAssertTrue(try versions(of: item).map(keptText).contains("The assistant's rewrite."),
                      "the assistant's text is in the note's Versions")
        XCTAssertEqual(heard.notices, [Self.typedOver(item.title)])
    }

    /// The control: no keystroke during the write, so the editor reloads
    /// the assistant's text and nothing is said.
    func test_noKeystrokeDuringTheAssistantsWriteSaysNothing() async throws {
        let book = try await openBook()
        let item = try await note(book, "Saved earlier.")
        let heard = listen()
        let gate = DebounceGate()
        try openEditor(book, on: item, pending: "Typed.", gate: gate)

        try await update(book, item.id, "The assistant's rewrite.")
        gate.open()

        XCTAssertFalse(book.ds.researchNoteHasPendingSave(itemId: item.id))
        XCTAssertEqual(try text(of: item), "The assistant's rewrite.")
        XCTAssertEqual(heard.notices, [])
    }

    /// The editor reloaded the assistant's text before the writer typed
    /// (`wasRead`): their save is over text they saw, and nothing is said.
    func test_aKeystrokeAfterTheEditorReloadedSaysNothing() async throws {
        let book = try await openBook()
        let item = try await note(book, "Saved earlier.")
        let heard = listen()
        let gate = DebounceGate()
        try openEditor(book, on: item, pending: "Typed.", gate: gate)

        try await update(book, item.id, "The assistant's rewrite.")
        book.ds.researchNoteWasRead(itemId: item.id, bytes: Data(try text(of: item).utf8))
        book.ds.scheduleNoteSave(itemId: item.id, text: "The assistant's rewrite, edited.")
        await letTheTimerSaveLand(book, item, gate: gate)

        XCTAssertEqual(try text(of: item), "The assistant's rewrite, edited.")
        XCTAssertEqual(heard.notices, [])
    }

    /// **N7:** the note became a palette card while the assistant's save
    /// was in its keep: the door asks the role again after the keep, the
    /// card's file is not written, and the tool says it is a card.
    func test_aNoteThatBecomesAPaletteCardDuringTheWriteIsRefusedAsACard_andItsFileIsUnchanged() async throws {
        let book = try await openBook()
        let item = try await note(book, "The writer's card text.")
        let group = try await book.store.ensurePaletteGroup()
        let before = try Data(contentsOf: file(try XCTUnwrap(item.path)))
        book.ds.researchNoteDoor.keepWillRunForTesting = { [weak store = book.store] in
            guard let store, let moved = store.findResearchItem(id: item.id, in: store.manifest.research) else { return }
            store.manifest.research.removeAll { $0.id == item.id }
            guard let at = store.manifest.research.firstIndex(where: { $0.id == group.id }) else { return }
            store.manifest.research[at].children = (store.manifest.research[at].children ?? []) + [moved]
        }

        let message = await refusal { try await self.update(book, item.id, "The assistant's rewrite.") }
        book.ds.researchNoteDoor.keepWillRunForTesting = nil

        let now = try XCTUnwrap(book.store.findResearchItem(id: item.id, in: book.store.manifest.research))
        XCTAssertEqual(ResearchTextRole.of(now, structure: book.store.manifest.structure,
                                           research: book.store.manifest.research), .paletteCard,
                       "premise: it is a card now")
        XCTAssertTrue(message.hasPrefix("'\(item.title)' (\(item.id)) is a palette card, not a note"), message)
        XCTAssertEqual(try Data(contentsOf: file(try XCTUnwrap(now.path))), before, "the card's file is unchanged")
    }

    /// **N8 (ADR 0039 ruling M1):** read-through stops the writer's own
    /// edits, not the assistant's: `update_note` on a read-through piece's
    /// note succeeds, and the (locked) editor open on it reloads.
    func test_aReadThroughPiecesNoteStillTakesTheAssistantsRewrite_andItsEditorReloads() async throws {
        let url = try await ProjectFactory.createCollectionProject(named: "Anthology", in: projectURL)
        let store = try await ProjectStore.load(from: url)
        let piece = try await store.addLoosePiece(title: "Story A", format: .markdown)
        let ds = try await DocumentStore.open(url: url)
        stores.append(ds)
        store.documentStore = ds
        ds.projectStore = store
        store.readThroughPieceIds = { [piece.id] }
        let registry = ProjectRegistry()
        registry.register(url: url, store: store)
        let book = Book(ds: ds, store: store, registry: registry, id: ProjectIdentifier.id(for: url))
        let item = try await store.createResearchNote(scope: .document(piece.id), title: "Harbour")
        let path = try XCTUnwrap(item.path)
        XCTAssertNotNil(store.researchReadThroughRefusal(atPath: path, gate: store.readThroughGate()),
                        "premise: the writer's own edits are refused")
        ds.researchNoteOpened(itemId: item.id)
        let reloads = ds.researchNoteReloadCount(itemId: item.id)

        try await update(book, item.id, "The assistant's.")

        XCTAssertEqual(try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8), "The assistant's.")
        XCTAssertEqual(ds.researchNoteReloadCount(itemId: item.id), reloads + 1, "the locked editor reloads")
    }
}
