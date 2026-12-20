import XCTest
@testable import Maugham
@testable import MaughamCore

/// **Rewriting a chapter's research asks the chapter's posture** (Denver's
/// ruling RULING-65; #156 N3): on every route — `update_note`, a promotion
/// Rewrite, a direct door write, the editor's timer and flush — a note whose
/// home this Mac may not change is not written, and the refusal is said once.
/// Asked under the Mac's own key (D2), of every home (D3); a whole-book note
/// and a palette card ask nothing.
///
/// The book: another Mac is its root; this Mac is an author of "Chapter Q"
/// alone, so "Chapter P" is somebody else's. Q comes first in the tree, so a
/// note homed in both is refused by its SECOND home (the all-of rule).
@MainActor
final class ResearchPostureTests: XCTestCase {

    private var projectURL: URL!
    private var identities: LocalIdentities!
    private var stores: [DocumentStore] = []
    private var noticeObservers: [NSObjectProtocol] = []

    private static let p = "doc-p", q = "doc-q"

    override func setUp() async throws {
        projectURL = TestTemp.root.appendingPathComponent("researchposture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: projectURL.appendingPathComponent("manuscript"), withIntermediateDirectories: true)
        identities = LocalIdentities.softwareForTesting()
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

    /// Another Mac roots the book and admits this one, then narrows it to an
    /// author of Chapter Q — all before the window opens.
    private func beAnAuthorOfQAlone() throws {
        let root = DeviceIdentity.softwareForTesting()
        try RegistryWriter.write(
            DeviceRecord(device: root.fingerprint, name: "The other Mac", kind: .mac,
                         actors: [DeviceActor.author.rawValue: root.fingerprint],
                         madeAt: Date(timeIntervalSince1970: 1_000)),
            signedBy: root, in: projectURL)
        try RegistryWriter.write(
            PersonRecord(person: root.fingerprint, label: "Sam", ownName: "The other Mac",
                         role: Permit.authorRole, admittedAt: Date(timeIntervalSince1970: 1_000),
                         admittedBy: root.fingerprint),
            signedBy: root, in: projectURL)
        try RegistryWriter.write(
            DeviceRecord(device: identities.author.fingerprint, name: "This Mac", kind: .mac,
                         actors: Dictionary(uniqueKeysWithValues: DeviceActor.allCases.map {
                             ($0.rawValue, identities[$0].fingerprint)
                         }),
                         madeAt: Date(timeIntervalSince1970: 2_000)),
            signedBy: identities.author, in: projectURL)
        try RegistryWriter.write(
            PersonRecord(person: identities.author.fingerprint, label: "Denver", ownName: "This Mac",
                         role: Permit.authorRole, admittedAt: Date(timeIntervalSince1970: 2_000),
                         admittedBy: root.fingerprint),
            signedBy: root, in: projectURL)
        let narrowed = Permit.author(.pieces([Self.q]))
        _ = try RegistryAdmission.changePermit(
            person: identities.author.fingerprint,
            role: narrowed.wireRole, scope: narrowed.wireScope, pieces: narrowed.wirePieces,
            mark: .nothingApplied, unsigned: .nothingApplied,
            in: projectURL, by: root,
            cache: RegistryCache(fileURL: projectURL.appendingPathComponent("root-cache.json"),
                                 identity: root.fingerprint))
    }

    private func openBook(narrowed: Bool = true) async throws -> Book {
        for name in ["q", "p"] {
            try "Opening.\n".write(to: file("manuscript/\(name).md"), atomically: true, encoding: .utf8)
        }
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [
                StructureItem(id: Self.q, title: "Chapter Q", type: .document, path: "manuscript/q.md"),
                StructureItem(id: Self.p, title: "Chapter P", type: .document, path: "manuscript/p.md"),
            ],
            research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: file(ProjectManifest.fileName))
        if narrowed { try beAnAuthorOfQAlone() }
        let ds = try await DocumentStore.open(url: projectURL)
        stores.append(ds)
        let store = try await ProjectStore.load(from: projectURL)
        store.documentStore = ds
        ds.projectStore = store
        let registry = ProjectRegistry()
        registry.register(url: projectURL, store: store)
        if narrowed {
            // Premise: the book really is narrowed the way the test says.
            let posture = await ds.settledPosture(forDocId: Self.p)
            XCTAssertEqual(posture.reason, .notYourPiece, "premise: Chapter P is somebody else's")
            let own = await ds.settledPosture(forDocId: Self.q)
            XCTAssertTrue(own.allows(.writeText), "premise: Chapter Q is this Mac's")
        }
        return Book(ds: ds, store: store, registry: registry, id: ProjectIdentifier.id(for: projectURL))
    }

    /// A Research note holding `text`, linked to each of `pieces`.
    private func note(_ book: Book, _ text: String, title: String = "Notes",
                      linkedTo pieces: [String]) async throws -> ResearchItem {
        let item = try await book.store.addResearchTextNote(parentId: nil, title: title)
        try Data(text.utf8).write(to: file(try XCTUnwrap(item.path)))
        for piece in pieces { try await book.store.linkResearch(researchId: item.id, toDocumentId: piece) }
        return item
    }

    private func text(of item: ResearchItem) throws -> String {
        try String(contentsOf: file(try XCTUnwrap(item.path)), encoding: .utf8)
    }

    private final class Heard: @unchecked Sendable { var notices: [String] = [] }   // touched on the main actor only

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

    private func update(_ book: Book, _ researchId: String, _ body: String) async throws {
        let params = try JSONSerialization.data(withJSONObject: [
            "project_id": book.id, "research_id": researchId, "body": body])
        _ = try await UpdateNoteTool.handle(paramsJSON: params, registry: book.registry)
    }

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

    private static let refusedP = "this Mac may not change \u{201C}Chapter P\u{201D}\u{2019}s research"

    // MARK: - Somebody else's chapter: refused on every route

    func test_updateNoteOnAnotherChaptersNoteIsRefused_andTheFileIsUnchanged() async throws {
        let book = try await openBook()
        let item = try await note(book, "Sam's research.\n", linkedTo: [Self.p])
        let heard = listen()

        let message = await refusal { try await self.update(book, item.id, "The assistant's rewrite.\n") }

        XCTAssertEqual(message, "'Notes' (\(item.id)) wasn\u{2019}t changed: \(Self.refusedP).")
        XCTAssertEqual(try text(of: item), "Sam's research.\n")
        XCTAssertEqual(heard.notices, [], "the error is the one thing said: the door was never reached")
    }

    func test_aDirectSaveOfAnotherChaptersNoteIsNotSaved_andSaysSoOnce() async throws {
        let book = try await openBook()
        let item = try await note(book, "Sam's research.\n", linkedTo: [Self.p])
        let heard = listen()

        let outcome = await book.ds.saveResearchNote(itemId: item.id, text: "Overwritten.\n")

        XCTAssertEqual(outcome, .notSaved)
        XCTAssertEqual(try text(of: item), "Sam's research.\n")
        XCTAssertEqual(heard.notices, ["Couldn\u{2019}t save \u{201C}Notes\u{201D}: \(Self.refusedP)."])
    }

    func test_aRestoreIntoAnotherChaptersNoteIsRefusedAsADirectSave() async throws {
        let book = try await openBook()
        let item = try await note(book, "Sam's research.\n", linkedTo: [Self.p])
        let heard = listen()

        let outcome = await book.ds.saveResearchNote(itemId: item.id, text: "Older.\n", restoring: "v1")

        XCTAssertEqual(outcome, .notSaved)
        XCTAssertEqual(try text(of: item), "Sam's research.\n")
        XCTAssertEqual(heard.notices, ["Couldn\u{2019}t save \u{201C}Notes\u{201D}: \(Self.refusedP)."])
    }

    func test_theEditorsTimerSaveKeepsTheTextPending_andSaysSoOnce() async throws {
        let book = try await openBook()
        let item = try await note(book, "Sam's research.\n", linkedTo: [Self.p])
        let heard = listen()

        book.ds.researchNoteDoor.saveDelay = .zero
        for typed in ["Typ", "Typed."] {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                book.ds.researchNoteDoor.timerSaveFinishedForTesting = { _ in done.resume() }
                book.ds.scheduleNoteSave(itemId: item.id, text: typed)
            }
        }
        book.ds.researchNoteDoor.timerSaveFinishedForTesting = nil

        XCTAssertEqual(try text(of: item), "Sam's research.\n")
        XCTAssertTrue(book.ds.researchNoteHasPendingSave(itemId: item.id), "the edit stays in the editor")
        XCTAssertEqual(heard.notices, [
            "Couldn\u{2019}t save \u{201C}Notes\u{201D}: \(Self.refusedP). Your edits stay in the editor."
        ], "said once, not once per typing pause")
    }

    func test_theEditorsFlushKeepsTheTextAsAConflictBackup_andSaysSo() async throws {
        let book = try await openBook()
        let item = try await note(book, "Sam's research.\n", linkedTo: [Self.p])
        let heard = listen()

        book.ds.researchNoteDoor.saveDelay = .seconds(3600)
        book.ds.scheduleNoteSave(itemId: item.id, text: "Typed.")
        try await book.ds.flushPendingSave()

        XCTAssertEqual(try text(of: item), "Sam's research.\n")
        XCTAssertEqual(heard.notices.count, 1, "\(heard.notices)")
        let said = try XCTUnwrap(heard.notices.first)
        XCTAssertTrue(said.hasPrefix(
            "Couldn\u{2019}t save \u{201C}Notes\u{201D}: \(Self.refusedP). Your edits were kept in the project\u{2019}s .maugham/conflicts folder as \u{201C}"),
            said)
        let conflicts = try FileManager.default.contentsOfDirectory(
            at: file(".maugham/conflicts"), includingPropertiesForKeys: nil)
        XCTAssertTrue(try conflicts.contains { try String(contentsOf: $0, encoding: .utf8) == "Typed." },
                      "the writer's text is in the backup")
    }

    func test_aPromotionRewriteIntoAnotherChaptersNoteIsRefused_andSaidOnce() async throws {
        let book = try await openBook()
        let model = CanvasModel()
        model.attach(projectRoot: projectURL)
        let scrap = CanvasNodeID("a")
        model.withScene { s in
            s.insert(CanvasNode(id: scrap, kind: .scrap, origin: .zero, width: 240, cachedHeight: 80))
        }
        model.setScrapText("The falls at night\n\nFirst.", for: scrap)
        func plan(_ mode: PromotionMode) -> PromotionPlan {
            Promotion.plan(
                PromotionRequest(source: .scrap(scrap), target: .researchNote, mode: mode,
                                 scraps: model.scraps, paletteKind: .other,
                                 artifacts: ArtifactIndex.over(research: book.store.manifest.research,
                                                               statements: book.store.manifest.statements,
                                                               structure: book.store.manifest.structure)),
                in: model.scene)!
        }
        let performer = PromotionPerformer(store: book.store, model: model)
        let first = try await performer.perform(plan(.new))
        let id = try XCTUnwrap(first.createdItemID)
        try await book.store.linkResearch(researchId: id, toDocumentId: Self.p)
        let item = try XCTUnwrap(TreeWalk.find(id: id, in: book.store.manifest.research))
        let before = try text(of: item)
        let heard = listen()

        model.setScrapText("The falls at night\n\nRewritten.", for: scrap)
        let existing = try XCTUnwrap(Promotion.existingArtifact(
            for: .scrap(scrap), target: .researchNote, in: model.scene,
            artifacts: ArtifactIndex.over(research: book.store.manifest.research,
                                          statements: book.store.manifest.statements,
                                          structure: book.store.manifest.structure)))
        do {
            _ = try await performer.perform(plan(existing))
            XCTFail("the Rewrite must refuse")
        } catch {
            XCTAssertTrue(ResearchTextRefusedAndSaid.wasSaid(error), "the door said it: \(error)")
        }
        XCTAssertEqual(try text(of: item), before)
        XCTAssertEqual(heard.notices, [
            "Couldn\u{2019}t save \u{201C}\(item.title)\u{201D}: \(Self.refusedP)."])
    }

    // MARK: - D3: every home must allow

    func test_aNoteHomedInThisMacsChapterAndAnothersIsRefused() async throws {
        let book = try await openBook()
        let item = try await note(book, "Shared research.\n", linkedTo: [Self.q, Self.p])
        XCTAssertEqual(ResearchHomes.derive(structure: book.store.manifest.structure,
                                            research: book.store.manifest.research,
                                            projectType: .novel).homes(of: item.id),
                       [Self.q, Self.p], "premise: Q, the Mac's own, is its first home")

        XCTAssertEqual(book.ds.researchTextRefusal(itemId: item.id, in: book.store)?.chapter, "Chapter P")
        let message = await refusal { try await self.update(book, item.id, "Rewritten.\n") }
        XCTAssertEqual(message, "'Notes' (\(item.id)) wasn\u{2019}t changed: \(Self.refusedP).")
        let direct = await book.ds.saveResearchNote(itemId: item.id, text: "Rewritten.\n")
        XCTAssertEqual(direct, .notSaved)
        XCTAssertEqual(try text(of: item), "Shared research.\n")
    }

    // MARK: - Controls: what asks nothing, and what is the Mac's own

    func test_aWholeBookNoteAndAPaletteCardAreWritten() async throws {
        let book = try await openBook()
        let wholeBook = try await note(book, "The book's.\n", title: "Book notes", linkedTo: [])
        let card = try await book.store.addPaletteCard(title: "Fog", kind: .other)

        XCTAssertNil(book.ds.researchTextRefusal(itemId: wholeBook.id, in: book.store))
        XCTAssertNil(book.ds.researchTextRefusal(itemId: card.id, in: book.store))
        try await update(book, wholeBook.id, "The assistant's.\n")
        XCTAssertEqual(try text(of: wholeBook), "The assistant's.\n")
        guard case .saved = await book.ds.saveResearchNote(itemId: card.id, text: "# Fog\n\nGrey.\n") else {
            return XCTFail("a palette card asks nothing")
        }
        XCTAssertEqual(try text(of: card), "# Fog\n\nGrey.\n")
    }

    /// D2: asked under the Mac's own key, so the assistant writes the Mac's
    /// own chapter's research (its own key would read the reviewer row).
    func test_theAssistantWritesThisMacsOwnChaptersNote() async throws {
        let book = try await openBook()
        let item = try await note(book, "Mine.\n", linkedTo: [Self.q])

        XCTAssertNil(book.ds.researchTextRefusal(itemId: item.id, in: book.store))
        try await update(book, item.id, "The assistant's.\n")
        XCTAssertEqual(try text(of: item), "The assistant's.\n")
    }

    /// An un-narrowed book refuses nothing: the assistant's `update_note` on
    /// a chapter's note lands.
    func test_anUnnarrowedBookRefusesNothing() async throws {
        let book = try await openBook(narrowed: false)
        let item = try await note(book, "Mine.\n", linkedTo: [Self.p])

        XCTAssertNil(book.ds.researchTextRefusal(itemId: item.id, in: book.store))
        try await update(book, item.id, "The assistant's.\n")
        XCTAssertEqual(try text(of: item), "The assistant's.\n")
    }

    // MARK: - The editor's mount

    func test_theCentreLocksAnotherChaptersNoteAndSaysWhy() async throws {
        let book = try await openBook()
        let item = try await note(book, "Sam's research.\n", linkedTo: [Self.p])
        let own = try await note(book, "Mine.\n", title: "Mine", linkedTo: [Self.q])

        let refused = try XCTUnwrap(book.ds.researchTextRefusal(itemId: item.id, in: book.store))
        XCTAssertEqual(refused.lockLine,
                       "This is \u{201C}Chapter P\u{201D}\u{2019}s research. This Mac may not change it.")
        let centre = ResearchCentreFixture.centre(store: book.store, documentStore: book.ds, itemID: item.id)
        XCTAssertEqual(centre.researchRefusal, refused, "the mount asks the one question")
        XCTAssertTrue(centre.locksTheNote, "the note is locked as read-through locks it")
        let ownCentre = ResearchCentreFixture.centre(store: book.store, documentStore: book.ds, itemID: own.id)
        XCTAssertFalse(ownCentre.locksTheNote, "the Mac's own chapter's note is editable")
    }
    // MARK: - Review round: rename, the link sweep, add_note, the pulled-up lock

    /// A note of `piece`'s with a picture in its `_assets` folder, its ref
    /// naming the folder by the note's stem.
    private func noteWithAPicture(_ book: Book, title: String, linkedTo piece: String) async throws -> ResearchItem {
        let item = try await note(book, "", title: title, linkedTo: [piece])
        let stem = ((try XCTUnwrap(item.path)) as NSString).deletingPathExtension
        let folder = file("\(stem)_assets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appendingPathComponent("a.png"))
        let leaf = (stem as NSString).lastPathComponent
        try "![](./\(leaf)_assets/a.png)\n".write(to: file(try XCTUnwrap(item.path)), atomically: true, encoding: .utf8)
        return item
    }

    func test_renamingAnotherChaptersNoteIsRefusedBeforeAnythingMoves() async throws {
        let book = try await openBook()
        let item = try await noteWithAPicture(book, title: "Notes", linkedTo: Self.p)
        let path = try XCTUnwrap(item.path)
        let stem = (path as NSString).deletingPathExtension
        let before = try text(of: item)

        do {
            try await book.store.updateResearchItem(id: item.id, title: "Renamed")
            XCTFail("the rename must refuse")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                           "This is \u{201C}Chapter P\u{201D}\u{2019}s research. This Mac may not change it.")
        }
        let now = try XCTUnwrap(TreeWalk.find(id: item.id, in: book.store.manifest.research))
        XCTAssertEqual(now.title, "Notes")
        XCTAssertEqual(now.path, path, "the file did not move")
        XCTAssertEqual(try text(of: now), before, "its refs are as they were")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file("\(stem)_assets/a.png").path),
                      "the assets folder did not move")
    }

    func test_renamingThisMacsOwnChaptersNoteMovesItAndRewritesItsRefs() async throws {
        let book = try await openBook()
        let item = try await noteWithAPicture(book, title: "Notes", linkedTo: Self.q)

        try await book.store.updateResearchItem(id: item.id, title: "Renamed")

        let now = try XCTUnwrap(TreeWalk.find(id: item.id, in: book.store.manifest.research))
        let stem = ((try XCTUnwrap(now.path)) as NSString).deletingPathExtension
        XCTAssertNotEqual(now.path, item.path, "the file moved")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file("\(stem)_assets/a.png").path))
        XCTAssertEqual(try text(of: now), "![](./\((stem as NSString).lastPathComponent)_assets/a.png)\n")
    }

    /// The rename's link sweep says a refused chapter once, not per note, and
    /// still rewrites the Mac's own chapter's note.
    func test_theLinkSweepSaysARefusedChapterOnce() async throws {
        let book = try await openBook()
        let first = try await note(book, "See [[Alpha]].\n", title: "First", linkedTo: [Self.p])
        let second = try await note(book, "Also [[Alpha]].\n", title: "Second", linkedTo: [Self.p])
        let own = try await note(book, "Mine: [[Alpha]].\n", title: "Mine", linkedTo: [Self.q])
        let heard = listen()

        _ = await book.store.propagateWikiLinkRename(excludeId: "nobody", oldTitle: "Alpha", newTitle: "Omega")

        XCTAssertEqual(heard.notices, [
            "The links in \u{201C}Chapter P\u{201D}\u{2019}s research weren\u{2019}t updated: \(Self.refusedP)."
        ])
        XCTAssertEqual(try text(of: first), "See [[Alpha]].\n")
        XCTAssertEqual(try text(of: second), "Also [[Alpha]].\n")
        XCTAssertEqual(try text(of: own), "Mine: [[Omega]].\n", "the Mac's own chapter's note is rewritten")
    }

    func test_addNoteIntoAnotherChaptersGroupIsRefusedBeforeAnythingIsMade() async throws {
        let book = try await openBook()
        let group = try await book.store.addResearchItem(parentId: nil, title: "Sam's", kind: nil)
        try await book.store.linkResearch(researchId: group.id, toDocumentId: Self.p)
        let ownGroup = try await book.store.addResearchItem(parentId: nil, title: "Mine", kind: nil)
        try await book.store.linkResearch(researchId: ownGroup.id, toDocumentId: Self.q)
        let heard = listen()
        func add(_ parent: String) async throws {
            let params = try JSONSerialization.data(withJSONObject: [
                "project_id": book.id, "title": "Fresh", "body": "New.\n", "parent_group_id": parent])
            _ = try await AddNoteTool.handle(paramsJSON: params, registry: book.registry)
        }

        let message = await refusal { try await add(group.id) }

        XCTAssertEqual(message, "'Fresh' wasn\u{2019}t added: \(Self.refusedP).")
        let refusedGroup = try XCTUnwrap(TreeWalk.find(id: group.id, in: book.store.manifest.research))
        XCTAssertEqual(refusedGroup.children ?? [], [], "no note was made")
        XCTAssertEqual(heard.notices, [], "the error is the one thing said")

        try await add(ownGroup.id)
        let mine = try XCTUnwrap(TreeWalk.find(id: ownGroup.id, in: book.store.manifest.research))
        XCTAssertEqual(mine.children?.count, 1, "the Mac's own chapter's group takes a note")
    }

    /// The pulled-up note's second editor is locked as the centre's is
    /// (`PulledUpView.researchInspector`, the builder its body uses).
    func test_thePulledUpNoteIsLockedForAnotherChapter() async throws {
        let book = try await openBook()
        let item = try await note(book, "Sam's research.\n", linkedTo: [Self.p])
        let own = try await note(book, "Mine.\n", title: "Mine", linkedTo: [Self.q])
        func inspector(_ id: String) -> ResearchSubjectInspector {
            PulledUpView.researchInspector(
                id, showsPreview: false, readOnly: false, store: book.store, documentStore: book.ds,
                figureTree: nil, editorControl: EditorControl(), readThrough: .writing,
                window: nil, figureGridPresence: FigureGridPresence())
        }

        XCTAssertEqual(inspector(item.id).researchRefusal?.chapter, "Chapter P")
        XCTAssertTrue(inspector(item.id).locksTheNote)
        XCTAssertFalse(inspector(own.id).locksTheNote, "the Mac's own chapter's note is editable")
    }

    // MARK: - A file no item names (Replace's `.raw` target)

    /// A collection of two loose pieces, Q (this Mac's) and P (somebody
    /// else's), each with a file in its own research folder, plus one in shared
    /// Research — all saying "fog".
    private func openLooseBook() async throws -> Book {
        let files = ["pieces/01-q/q.md": "Opening.\n", "pieces/02-p/p.md": "Opening.\n",
                     "pieces/01-q/research/q.md": "The fog, Q.\n", "pieces/02-p/research/p.md": "The fog, P.\n",
                     "research/shared.md": "The fog, shared.\n"]
        for (path, text) in files {
            let url = file(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let manifest = ProjectManifest(
            type: .collection, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [
                StructureItem(id: Self.q, title: "Chapter Q", type: .document,
                              path: "pieces/01-q/q.md", pieceKind: .loose),
                StructureItem(id: Self.p, title: "Chapter P", type: .document,
                              path: "pieces/02-p/p.md", pieceKind: .loose),
            ],
            research: [
                ResearchItem(id: "r-q", title: "QNote", type: .asset, kind: .document, path: "pieces/01-q/research/q.md"),
                ResearchItem(id: "r-p", title: "PNote", type: .asset, kind: .document, path: "pieces/02-p/research/p.md"),
                ResearchItem(id: "r-s", title: "Shared", type: .asset, kind: .document, path: "research/shared.md"),
            ])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: file(ProjectManifest.fileName))
        try beAnAuthorOfQAlone()
        let ds = try await DocumentStore.open(url: projectURL)
        stores.append(ds)
        let store = try await ProjectStore.load(from: projectURL)
        store.documentStore = ds
        ds.projectStore = store
        let posture = await ds.settledPosture(forDocId: Self.p)
        XCTAssertEqual(posture.reason, .notYourPiece, "premise: Chapter P is somebody else's")
        await store.searchNow(query: "fog", options: SearchOptions())
        XCTAssertEqual(store.currentSearch?.matches.map(\.documentPath).sorted(),
                       ["pieces/01-q/research/q.md", "pieces/02-p/research/p.md", "research/shared.md"],
                       "premise: one match in each note")
        // A sync drops the three items after the search; the files stay on
        // disk, and Replace now finds no item naming them (`.raw`).
        store.manifest.research = []
        return Book(ds: ds, store: store, registry: ProjectRegistry(), id: ProjectIdentifier.id(for: projectURL))
    }

    private func readFile(_ path: String) throws -> String { try String(contentsOf: file(path), encoding: .utf8) }

    /// **Replace in a file no item names asks the owning chapter's posture**
    /// (RULING-65): P's is refused with the lock line and left as it was. Q's
    /// own and shared Research are rewritten by Replace All, below.
    func test_aSingleReplaceInAnUnnamedFileAsksTheOwningChaptersPosture() async throws {
        let book = try await openLooseBook()
        let matches = try XCTUnwrap(book.store.currentSearch?.matches)
        let p = try XCTUnwrap(matches.first { $0.documentPath == "pieces/02-p/research/p.md" })
        do {
            try await book.store.replaceMatch(p, with: "mist")
            XCTFail("Replace in another chapter's research must refuse")
        } catch ProjectStoreError.researchNotThisMacs(let line) {
            XCTAssertEqual(line, ResearchTextRefusal(chapter: "Chapter P").lockLine)
        }
        XCTAssertEqual(try readFile("pieces/02-p/research/p.md"), "The fog, P.\n")
    }

    func test_replaceAllLeavesAnUnnamedFileInAnotherChaptersResearchAndNamesIt() async throws {
        let book = try await openLooseBook()
        let results = try XCTUnwrap(book.store.currentSearch)
        let outcome = try await book.store.replaceAll(in: results, with: "mist")
        XCTAssertEqual(outcome.leftAlone, [], "the posture's refusal is its own sentence")
        XCTAssertEqual(outcome.researchNotThisMacs, [ResearchTextRefusal(chapter: "Chapter P")], "P's file is named by its chapter")
        XCTAssertEqual(try readFile("pieces/02-p/research/p.md"), "The fog, P.\n")
        XCTAssertTrue(try readFile("pieces/01-q/research/q.md").contains("mist"))
        XCTAssertTrue(try readFile("research/shared.md").contains("mist"))
    }
    // MARK: - Fix wave (final review): Restore, creation by scope, delete, move-out, Replace All

    private static let lockP = ResearchTextRefusal(chapter: "Chapter P").lockLine

    /// A note of P's with one kept version: written twice while it was the
    /// book's, then given to P.
    private func pNoteWithAVersion(_ book: Book) async throws -> (ResearchItem, ResearchVersion) {
        let item = try await note(book, "First.\n", linkedTo: [])
        _ = await book.ds.saveResearchNote(itemId: item.id, text: "Second.\n")
        try await book.store.linkResearch(researchId: item.id, toDocumentId: Self.p)
        let version = try XCTUnwrap(ResearchVersionStore(projectURL: projectURL).versions(itemId: item.id).first)
        return (item, version)
    }

    /// I1: Restore is not offered on another chapter's note, and says why.
    func test_restoreIsNotOfferedOnAnotherChaptersNote() async throws {
        let book = try await openBook()
        let (item, _) = try await pNoteWithAVersion(book)
        let refused = book.ds.researchTextRefusal(itemId: item.id, in: book.store)
        let reason = try XCTUnwrap(ResearchVersionsModel.restoreRefusal(
            shareIsReadOnly: false, readThrough: nil, research: refused))
        XCTAssertEqual(reason.sentence(noun: "note"), Self.lockP)
        XCTAssertNil(ResearchVersionsModel.restoreRefusal(shareIsReadOnly: false, readThrough: nil, research: nil))
    }

    /// I1: a restore the door refuses is said once — the door's notice — and
    /// the throw is one the Versions section says nothing more for.
    func test_aRefusedRestoreIsSaidOnce() async throws {
        let book = try await openBook()
        let (item, version) = try await pNoteWithAVersion(book)
        let heard = listen()
        do {
            try await book.ds.restoreResearchNote(itemId: item.id, to: version, shareIsReadOnly: false)
            XCTFail("the restore must refuse")
        } catch {
            XCTAssertTrue(ResearchTextRefusedAndSaid.wasSaid(error), "\(error)")
        }
        XCTAssertEqual(heard.notices, ["Couldn\u{2019}t save \u{201C}Notes\u{201D}: \(Self.refusedP)."])
        XCTAssertEqual(try text(of: item), "Second.\n")
    }

    /// I2: an inbox promotion into another chapter is refused before a note
    /// exists, once, with the lock line; into the Mac's own chapter it lands.
    func test_anInboxPromotionIntoAnotherChapterIsRefusedBeforeAnythingIsMade() async throws {
        let book = try await openBook()
        let inbox = InboxStore(projectURL: projectURL, deviceId: "mac")
        let seed = JSONLAppendStore<InboxEntry>(fileURL: file(".maugham/inbox/inbox.seed.jsonl"))
        try FileManager.default.createDirectory(at: file(".maugham/inbox"), withIntermediateDirectories: true)
        for id in ["t1", "t2"] {
            try await seed.append(InboxEntry(id: id, createdAt: Date(timeIntervalSince1970: 100),
                                             deviceId: "phone", kind: .text, inlineText: "An idea."))
        }
        await inbox.refresh()
        let before = book.store.manifest.research.count
        let heard = listen()

        do {
            _ = try await inbox.promoteToResearch(try XCTUnwrap(inbox.entries.first { $0.id == "t1" }),
                                                  projectStore: book.store, scope: .document(Self.p))
            XCTFail("the promotion must refuse")
        } catch {
            XCTAssertEqual(error.localizedDescription, Self.lockP)
        }
        XCTAssertEqual(book.store.manifest.research.count, before, "no note was made")
        XCTAssertEqual(heard.notices, [], "the error is the one thing said")

        let made = try await inbox.promoteToResearch(try XCTUnwrap(inbox.entries.first { $0.id == "t2" }),
                                                     projectStore: book.store, scope: .document(Self.q))
        XCTAssertEqual(try text(of: made), "An idea.")
    }

    /// RULING-65 on a set of pages: filing a notebook into another chapter is
    /// refused before a group exists, with the lock line, every page still in
    /// the inbox; into the Mac's own chapter it lands, linked to that chapter.
    /// Disable experiment: drop the ask in `fileAsNotebook` and a group is made.
    func test_filingANotebookIntoAnotherChapterIsRefusedBeforeAnythingIsMade() async throws {
        let book = try await openBook()
        let inbox = InboxStore(projectURL: projectURL, deviceId: "mac")
        try FileManager.default.createDirectory(at: file(".maugham/inbox/images"), withIntermediateDirectories: true)
        let seed = JSONLAppendStore<InboxEntry>(fileURL: file(".maugham/inbox/inbox.seed.jsonl"))
        for i in 0..<2 {
            try Data("page \(i)".utf8).write(to: file(".maugham/inbox/images/p\(i).jpg"))
            try await seed.append(InboxEntry(id: "p\(i)", createdAt: Date(timeIntervalSince1970: 100),
                                             deviceId: "phone", kind: .image, sourceFilename: "p\(i).jpg",
                                             batchId: "B", pageIndex: i, pageCount: 2))
        }
        await inbox.refresh()
        guard case .pages(let row)? = inbox.rows.first else { return XCTFail("premise: one set row") }
        let before = book.store.manifest.research
        let heard = listen()

        do {
            _ = try await inbox.fileAsNotebook(row.pageSet, projectStore: book.store, scope: .document(Self.p))
            XCTFail("the filing must refuse")
        } catch {
            XCTAssertEqual(error.localizedDescription, Self.lockP)
        }
        XCTAssertEqual(book.store.manifest.research, before, "no group was made")
        XCTAssertEqual(inbox.entries.count, 2, "every page is still in the inbox")
        XCTAssertEqual(heard.notices, [], "the error is the one thing said")

        let made = try await inbox.fileAsNotebook(row.pageSet, projectStore: book.store, scope: .document(Self.q))
        XCTAssertTrue(made.isNotebook)
        XCTAssertEqual(book.store.manifest.structure.first { $0.id == Self.q }?.linkedResearchIds, [made.id])
    }

    /// RULING-65 on Make Notebook and Not a Notebook (Task 7): photographs in
    /// a group Chapter P holds, or that group itself, are refused before
    /// anything changes, the lock line said once; in Chapter Q's group the
    /// same verbs land. Disable experiment: drop `refuseNotebookChange`'s ask
    /// and P's group becomes a notebook.
    func test_makingANotebookInAnotherChaptersResearchIsRefusedBeforeAnythingChanges() async throws {
        let book = try await openBook()
        func photos(linkedTo piece: String) async throws -> ResearchItem {
            let group = try await book.store.addResearchItem(parentId: nil, title: "Scans \(piece)", kind: nil)
            for i in 1...2 {
                let source = projectURL.appendingPathComponent("IMG_000\(i)-\(piece).jpg")
                try Data("page \(i)".utf8).write(to: source)
                _ = try await book.store.addResearchAsset(parentId: group.id, fromURL: source)
            }
            try await book.store.linkResearch(researchId: group.id, toDocumentId: piece)
            return try XCTUnwrap(TreeWalk.find(id: group.id, in: book.store.manifest.research))
        }
        let theirs = try await photos(linkedTo: Self.p)
        let ours = try await photos(linkedTo: Self.q)
        let before = book.store.manifest.research
        let heard = listen()

        for ids in [[theirs.id], theirs.children!.map(\.id)] {
            do {
                _ = try await book.store.makeNotebook(ids: ids)
                XCTFail("Make Notebook in P's research must refuse")
            } catch {
                XCTAssertEqual(error.localizedDescription, Self.lockP)
            }
        }
        XCTAssertEqual(book.store.manifest.research, before, "nothing changed")
        XCTAssertEqual(heard.notices, [], "the error is the one thing said")

        let made = try await book.store.makeNotebook(ids: [ours.id])
        XCTAssertTrue(made.isNotebook)
        try await book.store.setResearchGroupRole(id: ours.id, to: nil)
        XCTAssertNil(TreeWalk.find(id: ours.id, in: book.store.manifest.research)?.role)
    }

    /// **Scribe asks the note door first** (handwritten pages plan 2,
    /// Task 3): a notebook in Chapter P's research, on a Mac that may not
    /// change it, reads its page and lands nothing. The page is `failed`
    /// with the refusal's reason and no note is made. Disable experiment:
    /// drop `ScribeIngest.land`'s refusal question and a note IS made, the
    /// door refuses its body and it is taken back: the page fails with the
    /// door's sentence instead of the refusal's, and the reason assertion
    /// fails.
    func test_scribeInAnotherChaptersNotebookIsRefusedBeforeANoteIsMade() async throws {
        let book = try await openBook()
        let group = try await book.store.addResearchItem(parentId: nil, title: "Scans", kind: nil)
        for i in 1...2 {
            let source = projectURL.appendingPathComponent("IMG_000\(i).jpg")
            try Data("page \(i)".utf8).write(to: source)
            _ = try await book.store.addResearchAsset(parentId: group.id, fromURL: source)
        }
        let notebook = try await book.store.makeNotebook(ids: [group.id])
        try await book.store.linkResearch(researchId: notebook.id, toDocumentId: Self.p)
        let preferences = UserPreferences(defaults: UserDefaults(suiteName: "ScribePosture-\(UUID().uuidString)")!)
        preferences.mcpEnabled = true
        var environment = ScribeOrchestrator.Environment.production(
            store: book.store, documentStore: book.ds, projectURL: projectURL, preferences: preferences)
        let config = projectURL.appendingPathComponent("mcp.json")
        environment.writeMCPConfig = { try Data("{}".utf8).write(to: config); return config }
        environment.makeRunner = { _, _ in Self.AnsweringRunner() }
        let scribe = ScribeOrchestrator()
        scribe.configure(environment: environment)

        let outcome = await scribe.transcribe(notebookId: notebook.id)

        guard case .ended(.failed(_, .everyPageFailed(let summary))) = outcome else {
            return XCTFail("\(outcome)")
        }
        let record = NotebookRecord.load(forNotebook: notebook.id, in: projectURL)
        for page in summary.pages {
            XCTAssertEqual(page.outcome, .failed(ProjectStoreError.couldNotSave("Transcription") + ": \(Self.refusedP)."))
            XCTAssertEqual(record.page(page.pageId).state, .failed)
        }
        XCTAssertNil(ScribeIngest.transcriptionNote(in: notebook.id, store: book.store), "no note was made")
        XCTAssertEqual(TreeWalk.find(id: notebook.id, in: book.store.manifest.research)?.children?.count, 2)
    }

    /// A session that reads every page as one line of words.
    @MainActor
    private final class AnsweringRunner: CompilerRunner {
        var isRunning = false
        var sessionEpoch = 1
        func send(message: String, systemPreamble: String?) async -> CompilerRunEvent {
            .resultText(message.hasPrefix("Check") ? #"{"doubts": []}"# : #"{"text": "Words.", "doubts": []}"#)
        }
        func cancelCurrentRun() {}
        func shutdown() {}
    }

    /// I2: Keep this letter into another chapter is refused the same way.
    func test_keepingALetterInAnotherChapterIsRefusedBeforeAnythingIsMade() async throws {
        let book = try await openBook()
        let letter = Letter(about: "A house.", oneThing: "End early.", working: [], habits: [],
                            questions: [], scenes: nil, scenePosition: nil)
        let run = CompilerRun(id: "run-1", at: Date(timeIntervalSince1970: 1_788_000_000), model: "sonnet",
                              lastOpId: nil, deltaSummary: "d", intentSnapshot: nil, passId: nil, round: nil,
                              letter: letter)
        let before = book.store.manifest.research.count
        let heard = listen()
        do {
            _ = try await LetterKeep.keep(letter, run: run, docId: Self.p, editorName: "Le Guin", store: book.store)
            XCTFail("the keep must refuse")
        } catch {
            XCTAssertEqual(error.localizedDescription, Self.lockP)
        }
        XCTAssertEqual(book.store.manifest.research.count, before, "no note was made")
        XCTAssertEqual(heard.notices, [])
        let kept = try await LetterKeep.keep(letter, run: run, docId: Self.q, editorName: "Le Guin", store: book.store)
        XCTAssertTrue(book.store.linkedResearchIds(forDocumentId: Self.q).contains(kept.id))
    }

    /// I3 (RULING-65 as amended 2026-11-30): another chapter's note is not
    /// deleted, nor a group holding one; the row offers no Delete for either.
    func test_deletingAnotherChaptersNoteOrAGroupHoldingOneIsRefused() async throws {
        let book = try await openBook()
        let item = try await note(book, "Sam's research.\n", linkedTo: [Self.p])
        // A group P holds (linked to P), with a note in it: P's research.
        let group = try await book.store.addResearchItem(parentId: nil, title: "Box", kind: nil)
        _ = try await book.store.addResearchTextNote(parentId: group.id, title: "Held")
        try await book.store.linkResearch(researchId: group.id, toDocumentId: Self.p)
        let own = try await note(book, "Mine.\n", title: "Mine", linkedTo: [Self.q])

        for id in [item.id, group.id] {
            do {
                try await book.store.deleteResearchItems(ids: [id])
                XCTFail("the delete must refuse")
            } catch {
                XCTAssertEqual(error.localizedDescription, Self.lockP)
            }
            XCTAssertNotNil(TreeWalk.find(id: id, in: book.store.manifest.research), "still in Research")
            let row = try XCTUnwrap(TreeWalk.find(id: id, in: book.store.manifest.research))
            XCTAssertFalse(BinderTreeVerbs.offersChanging(row, readThroughRefuses: false, store: book.store),
                           "the row offers no Delete")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file(try XCTUnwrap(item.path)).path))
        let trashed = try await book.store.trashStore.list()
        XCTAssertTrue(trashed.isEmpty, "nothing reached the Trash")

        let ownRow = try XCTUnwrap(TreeWalk.find(id: own.id, in: book.store.manifest.research))
        XCTAssertTrue(BinderTreeVerbs.offersChanging(ownRow, readThroughRefuses: false, store: book.store))
        try await book.store.deleteResearchItems(ids: [own.id])
        XCTAssertNil(TreeWalk.find(id: own.id, in: book.store.manifest.research), "the Mac's own is deleted")
    }

    /// I3: the assistant's `move_research_item` asks the chapters a move
    /// takes a note from; the Mac's own moves.
    func test_moveResearchItemOutOfAnotherChapterIsRefused() async throws {
        let book = try await openBook()
        let item = try await note(book, "Sam's research.\n", linkedTo: [Self.p])
        let own = try await note(book, "Mine.\n", title: "Mine", linkedTo: [Self.q])
        func move(_ id: String) async throws {
            let params = try JSONSerialization.data(withJSONObject: [
                "project_id": book.id, "research_ids": [id], "target": "shared"])
            _ = try await MoveResearchItemTool.handle(paramsJSON: params, registry: book.registry)
        }

        let message = await refusal { try await move(item.id) }

        XCTAssertEqual(message, "'Notes' (\(item.id)) wasn\u{2019}t moved: \(Self.refusedP).")
        XCTAssertTrue(book.store.linkedResearchIds(forDocumentId: Self.p).contains(item.id), "still P's")
        try await move(own.id)
        XCTAssertFalse(book.store.linkedResearchIds(forDocumentId: Self.q).contains(own.id), "the Mac's own moved")
    }

    /// M1: Replace All over two of another chapter's notes says the chapter
    /// once, and no door notice.
    func test_replaceAllSaysARefusedChapterOnce() async throws {
        let book = try await openBook()
        let first = try await note(book, "The fog.\n", title: "First", linkedTo: [Self.p])
        let second = try await note(book, "More fog.\n", title: "Second", linkedTo: [Self.p])
        let own = try await note(book, "My fog.\n", title: "Mine", linkedTo: [Self.q])
        await book.store.searchNow(query: "fog", options: SearchOptions())
        let results = try XCTUnwrap(book.store.currentSearch)
        let heard = listen()

        let outcome = try await book.store.replaceAll(in: results, with: "mist")

        XCTAssertEqual(outcome.researchNotThisMacs, [ResearchTextRefusal(chapter: "Chapter P")])
        XCTAssertEqual(outcome.notice, "Left as it was \u{2014} \(Self.refusedP).")
        XCTAssertEqual(heard.notices, [], "the outcome is the one thing said")
        XCTAssertEqual(try text(of: first), "The fog.\n")
        XCTAssertEqual(try text(of: second), "More fog.\n")
        XCTAssertEqual(try text(of: own), "My mist.\n")
    }

    /// T2: an unexpected failure partway keeps the report of what was done.
    func test_replaceAllKeepsItsReportWhenAFileThrowsPartway() async throws {
        let book = try await openLooseBook()
        let results = try XCTUnwrap(book.store.currentSearch)
        let shared = file("research")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: shared.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shared.path) }

        let outcome = try await book.store.replaceAll(in: results, with: "mist")

        XCTAssertTrue(try readFile("pieces/01-q/research/q.md").contains("mist"), "what was done stands")
        XCTAssertEqual(outcome.couldNotBeSaved.count, 1, "the file that threw is named: \(outcome)")
        XCTAssertEqual(try readFile("research/shared.md"), "The fog, shared.\n")
    }
    /// The re-review's ruling: the writer's own whole-book group holding a
    /// note P links is theirs to delete — the held Delete lifts P's note out
    /// first, its homes kept, so P loses nothing and nothing is refused.
    func test_aWholeBookGroupHoldingANotePLinksIsDeletedAndTheNoteLiftedOut() async throws {
        let book = try await openBook()
        let group = try await book.store.addResearchItem(parentId: nil, title: "Mine", kind: nil)
        let held = try await book.store.addResearchTextNote(parentId: group.id, title: "Held")
        try Data("P's words.\n".utf8).write(to: file(try XCTUnwrap(held.path)))
        try await book.store.linkResearch(researchId: held.id, toDocumentId: Self.p)
        let row = try XCTUnwrap(TreeWalk.find(id: group.id, in: book.store.manifest.research))

        XCTAssertTrue(BinderTreeVerbs.offersChanging(row, readThroughRefuses: false, store: book.store),
                      "the group offers Delete and Move")
        let act = try XCTUnwrap(BinderTreeVerbs.deleteAct([group.id], store: book.store,
                                                          state: BinderTreeSectionsState()),
                                "the delete lifts P's note first")
        _ = try await BinderTreeVerbs.performHeld(act, store: book.store)

        XCTAssertNil(TreeWalk.find(id: group.id, in: book.store.manifest.research), "the group is gone")
        let lifted = try XCTUnwrap(TreeWalk.find(id: held.id, in: book.store.manifest.research), "P's note stays")
        XCTAssertEqual(try text(of: lifted), "P's words.\n")
        XCTAssertTrue(book.store.linkedResearchIds(forDocumentId: Self.p).contains(held.id), "still P's")
    }

    /// The re-review's (a): a refused chapter's note offers no Rename.
    func test_aRefusedChaptersNoteOffersNoRename() async throws {
        let book = try await openBook()
        let item = try await note(book, "Sam's research.\n", linkedTo: [Self.p])
        let own = try await note(book, "Mine.\n", title: "Mine", linkedTo: [Self.q])
        let homes = ResearchHomes.derive(structure: book.store.manifest.structure,
                                         research: book.store.manifest.research, projectType: .novel)
        XCTAssertFalse(BinderPieceFold.offersRename(item.id, inFold: Self.p, homes: homes,
                                                    readThroughRefuses: false, store: book.store))
        XCTAssertTrue(BinderPieceFold.offersRename(own.id, inFold: Self.q, homes: homes,
                                                   readThroughRefuses: false, store: book.store))
    }
}
