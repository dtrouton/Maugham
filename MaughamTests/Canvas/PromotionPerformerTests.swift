import XCTest
import MaughamCore
@testable import Maugham

/// Promotion, performed against a real `ProjectStore` on a real temp project.
///
/// The house pattern (`MaughamTests/MCP/Tools/ListAllLinksToolTests.swift:7`):
/// a per-file helper, not a shared fixture. There is no `TestProjectFixture` in
/// this codebase.
@MainActor
final class PromotionPerformerTests: XCTestCase {

    private let a = CanvasNodeID("a")
    private let b = CanvasNodeID("b")
    private let r1 = CanvasRegionID("r1")
    private let r2 = CanvasRegionID("r2")
    private let l1 = CanvasLineID("l1")

    /// `ProjectStore.documentStore` is a WEAK var, so the test has to hold the
    /// stores it wires. Closed in `tearDown`.
    private var documentStores: [DocumentStore] = []

    /// `TempDirectory` removes its tree on teardown; a bare
    /// `temporaryDirectory.appendingPathComponent` leaves ~20 project trees per
    /// run under `/var/folders`.
    private var temp: TempDirectory!

    override func setUp() async throws { temp = TempDirectory() }

    override func tearDown() async throws {
        for observer in noticeObservers { NotificationCenter.default.removeObserver(observer) }
        noticeObservers = []
        for ds in documentStores { await ds.close() }
        documentStores = []
        temp = nil
    }

    /// A real `DocumentStore` is wired in, following the house pattern
    /// (`ProjectStorePaletteTests.makeNovel`): `addResearchItem` refuses to
    /// create a research GROUP without one, and the palette group is a group —
    /// so every palette promotion needs it. It also puts the body writes on the
    /// coordinated `performFileSave` path production takes, rather than on the
    /// no-`DocumentStore` fallback.
    private func makeProject() async throws -> (URL, ProjectStore) {
        let tmp = temp.url.appendingPathComponent("PP-\(UUID())")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        for sub in ["manuscript", "research"] {
            try FileManager.default.createDirectory(
                at: tmp.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A",
            created: Date(), modified: Date(), structure: [], research: [])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: tmp.appendingPathComponent("project.maugham.json"))
        let store = try await ProjectStore.load(from: tmp)
        let ds = try await DocumentStore.open(url: tmp)
        store.documentStore = ds
        // Both ways, as `ProjectSession.open` wires them: the note door
        // finds a note through the store's `projectStore`.
        ds.projectStore = store
        documentStores.append(ds)
        return (tmp, store)
    }

    private func makeModel(at root: URL) -> CanvasModel {
        let model = CanvasModel()
        model.attach(projectRoot: root)
        model.withScene { s in
            s.insert(CanvasNode(id: a, kind: .scrap, origin: .zero,
                                width: 240, cachedHeight: 80))
            s.insert(CanvasNode(id: b, kind: .scrap, origin: CGPoint(x: 0, y: 200),
                                width: 240, cachedHeight: 80))
            s.insertRegion(CanvasRegion(id: r1, label: "Act II fog",
                                        frame: CGRect(x: 0, y: 0, width: 600, height: 400),
                                        homeMembers: [a, b]))
            s.insertLine(CanvasLine(id: l1, from: a, to: b))
        }
        model.setScrapText("The falls at night\n\nSodium light on the spray.", for: a)
        model.setScrapText("October's doctor", for: b)
        return model
    }

    private func index(_ store: ProjectStore) -> ArtifactIndex {
        ArtifactIndex.over(research: store.manifest.research,
                           statements: store.manifest.statements,
                           structure: store.manifest.structure)
    }

    private func plan(_ source: PromotionSource, _ target: PromotionTarget,
                      store: ProjectStore, model: CanvasModel,
                      mode: PromotionMode = .new,
                      kind: PaletteCard.Kind = .other) -> PromotionPlan {
        Promotion.plan(
            PromotionRequest(source: source, target: target, mode: mode,
                             scraps: model.scraps, paletteKind: kind,
                             artifacts: index(store)),
            in: model.scene)!
    }

    private func body(of item: ResearchItem, in root: URL) throws -> String {
        try String(contentsOf: root.appendingPathComponent(item.path ?? ""), encoding: .utf8)
    }

    private func item(_ title: String, in store: ProjectStore) throws -> ResearchItem {
        try XCTUnwrap(TreeWalk.first(in: store.manifest.research, where: { $0.title == title }))
    }

    /// A novel with one real chapter — the shape a document-scoped intent needs,
    /// and the one `makeProject`'s empty structure cannot supply. Kept beside
    /// `makeProject` rather than shared with `PromotionPieceRoutingTests`: this
    /// file's pattern is a per-file helper (see the type doc).
    private func makeNovelWithAChapter() async throws -> (URL, ProjectStore) {
        let (root, store) = try await makeProject()
        try "Chapter 1\n".write(to: root.appendingPathComponent("manuscript/c1.md"),
                                atomically: true, encoding: .utf8)
        store.manifest.structure = [
            StructureItem(id: "ch-1", title: "Chapter 1", type: .document,
                          path: "manuscript/c1.md")]
        try await store.saveManifest()
        return (root, store)
    }

    // MARK: - A statement's text (M1A)

    /// What a statement SAYS, read off its op log.
    ///
    /// **Never off the `.md`** (tripwire 20): the file is derived, so a
    /// promotion that wrote straight to disk would read back identically here
    /// and leave no history at all — which is exactly what
    /// `test_thePromotedIntentArrivesAsOps` exists to catch.
    private func statementText(_ statement: Statement, in root: URL) -> String {
        let state = Deriver.deriveWithSequenceFallback(
            ops: (try? OpLogStore.loadSyncMerged(forDocId: statement.id, in: root)) ?? [])
        return state.sequence
            .compactMap { state.paragraphs[$0] }
            .joined(separator: "\n\n")
    }

    private func intent(_ scope: Statement.Scope,
                        in store: ProjectStore) throws -> Statement {
        try XCTUnwrap(store.statement(kind: .intent, scope: scope),
                      "no intent statement for \(scope.rawValue); the promotion "
                      + "either wrote somewhere else or created nothing")
    }



    // MARK: - A read-only canvas makes nothing (issue #44)

    /// **The door refuses before ANY artifact is made.** Every promotion writes
    /// a mark into the layout file this build refused, and the note would be
    /// created before that mark came to nothing — so a plan that reaches the
    /// performer on a read-only canvas throws the canvas's own sentence and the
    /// project gains nothing: no research item, and both canvas files
    /// byte-identical. The control is the same plan on the same words over a
    /// readable file, which DOES make the note.
    func test_aReadOnlyCanvasMakesNoArtifact() async throws {
        for (seed, reason) in [(#"{"schemaVersion":999}"#,
                                CanvasStore.SidecarRefused.Reason.newerVersion),
                               ("not json", .damaged)] {
            let (root, store) = try await makeProject()
            let sidecar = root.appendingPathComponent(CanvasStore.sidecarRelativePath)
            let scraps = root.appendingPathComponent(CanvasStore.scrapsRelativePath)
            try FileManager.default.createDirectory(
                at: sidecar.deletingLastPathComponent(), withIntermediateDirectories: true)
            try seed.write(to: sidecar, atomically: true, encoding: .utf8)
            try "\(ScrapText.banner)\n\n## ghst\n\nThe falls at night\n\nSodium light.\n"
                .write(to: scraps, atomically: true, encoding: .utf8)
            let sidecarBefore = try Data(contentsOf: sidecar)
            let scrapsBefore = try Data(contentsOf: scraps)
            let researchBefore = store.manifest.research

            let model = CanvasModel()
            model.attach(projectRoot: root)
            XCTAssertTrue(model.isReadOnly, "precondition: \(reason) was refused")
            let ghost = CanvasNodeID("ghst")
            XCTAssertNotNil(model.scene.node(ghost), "precondition: the words are shown")

            do {
                _ = try await PromotionPerformer(store: store, model: model)
                    .perform(plan(.scrap(ghost), .researchNote, store: store, model: model))
                XCTFail("\(reason): a read-only canvas promoted")
            } catch let failure as PromotionFailure {
                XCTAssertEqual(failure, .canvasIsReadOnly(try XCTUnwrap(model.sidecarRefusal)))
                XCTAssertEqual(failure.errorDescription, reason.sentence,
                               "the canvas's own sentence, one per reason")
            }
            XCTAssertEqual(store.manifest.research, researchBefore,
                           "\(reason): no research item was made")
            model.detach()
            XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBefore, "\(reason)")
            XCTAssertEqual(try Data(contentsOf: scraps), scrapsBefore, "\(reason)")

            // The control: the same words over a readable layout promote.
            try FileManager.default.removeItem(at: sidecar)
            let writable = CanvasModel()
            writable.attach(projectRoot: root)
            XCTAssertFalse(writable.isReadOnly)
            _ = try await PromotionPerformer(store: store, model: writable)
                .perform(plan(.scrap(ghost), .researchNote, store: store, model: writable))
            XCTAssertNotNil(TreeWalk.first(in: store.manifest.research,
                                           where: { $0.title == "The falls at night" }),
                            "the control: the plan itself was promotable")
            writable.detach()
        }
    }

    // MARK: - Scrap → research note

    func test_promotingAScrapCreatesARealNoteWithItsBody() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let result = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.scrap(a), .researchNote, store: store, model: model))

        let created = try item("The falls at night", in: store)
        XCTAssertEqual(result.createdItemID, created.id)
        XCTAssertTrue(try body(of: created, in: root).contains("Sodium light on the spray."))
    }

    /// §1 and §6: promotion is a seam, not a move. The canvas is scratch and
    /// stays scratch — the card keeps its words and gains a mark.
    func test_promotingAScrapLeavesItOnTheCanvasAndMarksIt() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let result = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.scrap(a), .researchNote, store: store, model: model))

        XCTAssertNotNil(model.scene.node(a))
        XCTAssertEqual(model.scraps[a], "The falls at night\n\nSodium light on the spray.")
        XCTAssertEqual(model.scene.node(a)?.promotedItemID, result.createdItemID)
        XCTAssertNil(try XCTUnwrap(model.scene.node(b)).promotedItemID,
                     "and only the one promoted")
    }

    /// The mark is a scene change made from OUTSIDE `CanvasView`, so it has to
    /// arrive as its own undo step — see tripwire 32. An assertion on the scene
    /// alone cannot tell "its own step" from "folded into the open one"; the
    /// discriminator is the step's NAME, which is also what the writer reads in
    /// the Edit menu.
    func test_theMarkIsItsOwnUndoStepEvenWithAScrapGestureOpen() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        model.undoManager.groupsByEvent = false
        model.beginGesture("Edit Scrap")          // the writer is typing in a card
        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.scrap(a), .researchNote, store: store, model: model))

        XCTAssertTrue(model.undoManager.undoMenuItemTitle.contains("Promotion Mark"),
                      "found: \(model.undoManager.undoMenuItemTitle)")
        model.endGesture()
    }

    func test_undoTakesBackTheMarkAndLeavesTheNote() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        model.undoManager.groupsByEvent = false
        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.scrap(a), .researchNote, store: store, model: model))

        model.undo.undo()
        XCTAssertNil(try XCTUnwrap(model.scene.node(a)).promotedItemID)
        XCTAssertNotNil(TreeWalk.first(in: store.manifest.research,
                                       where: { $0.title == "The falls at night" }),
                        "the canvas's undo is scene-scoped; the note is a real file "
                        + "with its own lifecycle, and the guide says so")
    }

    // MARK: - Update or New

    func test_promotingAgainAsNewProducesASecondArtifact() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .researchNote, store: store, model: model))
        let second = try await performer.perform(
            plan(.scrap(a), .researchNote, store: store, model: model))

        XCTAssertNotEqual(first.createdItemID, second.createdItemID)
        XCTAssertEqual(TreeWalk.collect(in: store.manifest.research,
                                        where: { $0.type == .asset }).count, 2)
        XCTAssertEqual(model.scene.node(a)?.promotedItemID, second.createdItemID,
                       "the mark names the most recent")
    }

    func test_updatingRewritesTheSameNoteAndMintsNothing() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .researchNote, store: store, model: model))

        model.setScrapText("The falls at night\n\nAnd the ponchos.", for: a)
        let existing = Promotion.existingArtifact(for: .scrap(a), target: .researchNote,
                                                  in: model.scene, artifacts: index(store))
        XCTAssertEqual(existing, .update(itemID: first.createdItemID!,
                                         title: "The falls at night"))
        let second = try await performer.perform(
            plan(.scrap(a), .researchNote, store: store, model: model, mode: existing!))

        XCTAssertEqual(second.createdItemID, first.createdItemID)
        XCTAssertEqual(TreeWalk.collect(in: store.manifest.research,
                                        where: { $0.type == .asset }).count, 1)
        let note = try item("The falls at night", in: store)
        let text = try body(of: note, in: root)
        XCTAssertTrue(text.contains("And the ponchos."))
        XCTAssertFalse(text.contains("Sodium light on the spray."),
                       "an update REWRITES the body — that is what the preview says "
                       + "it will do")
    }

    // MARK: - The note door (note versions plan 2, Task 4)

    /// The newest version the note door kept for `item`.
    private func newestVersionText(of item: ResearchItem, in root: URL) throws -> String {
        let versions = ResearchVersionStore(projectURL: root)
        let newest = try XCTUnwrap(versions.versions(itemId: item.id).max(by: { $0.savedAt < $1.savedAt }),
                                   "no version was kept")
        return String(decoding: try versions.read(newest).0, as: UTF8.self)
    }

    private final class Heard: @unchecked Sendable { var notices: [String] = [] }   // touched on the main actor only
    private var noticeObservers: [NSObjectProtocol] = []

    /// The notices posted from here on.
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

    /// The writer's own words in the note, written behind the store's back
    /// (the research pane of another session, or by hand).
    private func writersOwnWords(_ text: String, into item: ResearchItem, in root: URL) throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(item.path ?? ""))
    }

    /// P1 (Denver, 2026-11-11): a Rewrite keeps what it replaced as a version,
    /// exactly, and leaves no Trash entry.
    func test_aRewriteKeepsTheNotesTextAsAVersion_andLeavesNoTrashEntry() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .researchNote, store: store, model: model))
        let note = try item("The falls at night", in: store)
        try writersOwnWords("An afternoon of my own prose.\n", into: note, in: root)

        model.setScrapText("The falls at night\n\nRewritten on the canvas.", for: a)
        let existing = try XCTUnwrap(Promotion.existingArtifact(
            for: .scrap(a), target: .researchNote, in: model.scene, artifacts: index(store)))
        _ = try await performer.perform(
            plan(.scrap(a), .researchNote, store: store, model: model, mode: existing))

        XCTAssertEqual(try body(of: note, in: root), "The falls at night\n\nRewritten on the canvas.")
        XCTAssertEqual(try newestVersionText(of: note, in: root), "An afternoon of my own prose.\n")
        let trashed = try await store.trashStore.list()
        XCTAssertTrue(trashed.isEmpty, "P1: a Rewrite leaves no Trash entry")
        XCTAssertEqual(first.createdItemID, note.id)
    }

    /// The card arm, the same: the card's file as it was is a version,
    /// exactly, and nothing goes to the Trash.
    func test_aCardRewriteKeepsTheCardsFileAsAVersion_andLeavesNoTrashEntry() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model, kind: .location))
        let card = try XCTUnwrap(TreeWalk.find(id: try XCTUnwrap(first.createdItemID), in: store.manifest.research))
        let before = try body(of: card, in: root)

        model.setScrapText("The falls at night\n\nRewritten on the canvas.", for: a)
        let existing = try XCTUnwrap(Promotion.existingArtifact(
            for: .scrap(a), target: .paletteCard, in: model.scene, artifacts: index(store)))
        _ = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model, mode: existing, kind: .location))

        XCTAssertTrue(try body(of: card, in: root).contains("Rewritten on the canvas."))
        XCTAssertEqual(try newestVersionText(of: card, in: root), before)
        let trashed = try await store.trashStore.list()
        XCTAssertTrue(trashed.isEmpty, "P1: a card Rewrite leaves no Trash entry")
    }

    /// A card Rewrite whose version cannot be kept is refused: the card is
    /// byte-identical, nothing goes to the Trash, and the writer is told.
    func test_aCardRewriteWhoseVersionCannotBeKeptIsRefused_andTheCardIsAsItWas() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model, kind: .location))
        let cardID = try XCTUnwrap(first.createdItemID)
        let card = try XCTUnwrap(TreeWalk.find(id: cardID, in: store.manifest.research))
        let url = root.appendingPathComponent(try XCTUnwrap(card.path))
        let bytes = try Data(contentsOf: url)
        let itemFolder = try ResearchVersionStore(projectURL: root).folderURL(forItem: cardID)
        try FileManager.default.createDirectory(at: itemFolder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: itemFolder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: itemFolder.path) }
        let heard = listen()

        model.setScrapText("The falls at night\n\nRewritten on the canvas.", for: a)
        let existing = try XCTUnwrap(Promotion.existingArtifact(
            for: .scrap(a), target: .paletteCard, in: model.scene, artifacts: index(store)))
        do {
            _ = try await performer.perform(
                plan(.scrap(a), .paletteCard, store: store, model: model, mode: existing, kind: .location))
            XCTFail("a card Rewrite the door refused must stop")
        } catch let refused as ResearchTextRefusedAndSaid {
            XCTAssertEqual(refused.title, "The falls at night")
        }
        XCTAssertEqual(try Data(contentsOf: url), bytes, "the card is byte-identical")
        let trashed = try await store.trashStore.list()
        XCTAssertTrue(trashed.isEmpty, "and nothing went to the Trash")
        XCTAssertTrue(heard.notices.contains { $0.contains("previous version couldn’t be kept") }, "\(heard.notices)")
    }

    /// **A card Rewrite never renames** (RULING-49), so nothing changes before
    /// its version is kept. The sheet's plan is a snapshot: a card renamed
    /// since it opened keeps its new name and path. With its keep failing,
    /// the refused Rewrite leaves file, title and path exactly as they were;
    /// with the keep working, it lands under the card's current name.
    func test_aCardRewriteWithAStaleTitleNeverRenames_andARefusedOneChangesNothing() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model, kind: .location))
        let cardID = try XCTUnwrap(first.createdItemID)
        model.setScrapText("The falls at night\n\nRewritten on the canvas.", for: a)
        let existing = try XCTUnwrap(Promotion.existingArtifact(
            for: .scrap(a), target: .paletteCard, in: model.scene, artifacts: index(store)))
        let stale = plan(.scrap(a), .paletteCard, store: store, model: model, mode: existing, kind: .location)
        try await store.updateResearchItem(id: cardID, title: "Renamed since")
        let renamed = try XCTUnwrap(TreeWalk.find(id: cardID, in: store.manifest.research))
        let path = try XCTUnwrap(renamed.path)
        let bytes = try Data(contentsOf: root.appendingPathComponent(path))
        let itemFolder = try ResearchVersionStore(projectURL: root).folderURL(forItem: cardID)
        try FileManager.default.createDirectory(at: itemFolder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: itemFolder.path)

        do {
            _ = try await performer.perform(stale)
            XCTFail("the keep fails, so the Rewrite must refuse")
        } catch is ResearchTextRefusedAndSaid {}
        XCTAssertEqual(TreeWalk.find(id: cardID, in: store.manifest.research)?.title, "Renamed since")
        XCTAssertEqual(TreeWalk.find(id: cardID, in: store.manifest.research)?.path, path)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(path)), bytes, "byte-identical")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: itemFolder.path)
        _ = try await performer.perform(stale)
        XCTAssertEqual(TreeWalk.find(id: cardID, in: store.manifest.research)?.title, "Renamed since",
                       "the Rewrite does not rename the card back to the sheet's snapshot")
        XCTAssertEqual(TreeWalk.find(id: cardID, in: store.manifest.research)?.path, path)
        let card = try XCTUnwrap(store.loadPaletteCards().first { $0.researchItemId == cardID })
        XCTAssertEqual(card.title, "Renamed since")
        XCTAssertTrue(card.body.contains("Rewritten on the canvas."))
        XCTAssertEqual(try newestVersionText(of: renamed, in: root), String(decoding: bytes, as: UTF8.self))
    }

    /// With no window store there is no door, so no version could be kept: a
    /// Rewrite of a note or a card is refused rather than written raw.
    func test_aRewriteWithNoDocumentStoreIsRefused_forANoteAndACard() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let madeNote = try await performer.perform(plan(.scrap(a), .researchNote, store: store, model: model))
        let madeCard = try await performer.perform(plan(.scrap(b), .paletteCard, store: store, model: model))
        let noteID = try XCTUnwrap(madeNote.createdItemID)
        let cardID = try XCTUnwrap(madeCard.createdItemID)
        let note = try XCTUnwrap(TreeWalk.find(id: noteID, in: store.manifest.research))
        let card = try XCTUnwrap(TreeWalk.find(id: cardID, in: store.manifest.research))
        let noteBytes = try Data(contentsOf: root.appendingPathComponent(try XCTUnwrap(note.path)))
        let cardBytes = try Data(contentsOf: root.appendingPathComponent(try XCTUnwrap(card.path)))
        let window = store.documentStore
        store.documentStore = nil
        defer { store.documentStore = window }

        model.setScrapText("The falls at night\n\nRewritten.", for: a)
        model.setScrapText("October's doctor, rewritten.", for: b)
        let noteMode = try XCTUnwrap(Promotion.existingArtifact(
            for: .scrap(a), target: .researchNote, in: model.scene, artifacts: index(store)))
        let cardMode = try XCTUnwrap(Promotion.existingArtifact(
            for: .scrap(b), target: .paletteCard, in: model.scene, artifacts: index(store)))
        for (source, target, mode) in [(PromotionSource.scrap(a), PromotionTarget.researchNote, noteMode),
                                       (PromotionSource.scrap(b), PromotionTarget.paletteCard, cardMode)] {
            do {
                _ = try await performer.perform(plan(source, target, store: store, model: model, mode: mode))
                XCTFail("\(target): a Rewrite with no door must refuse")
            } catch PromotionFailure.noteNotSaved {}
        }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(try XCTUnwrap(note.path))), noteBytes)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(try XCTUnwrap(card.path))), cardBytes)
        let trashed = try await store.trashStore.list()
        XCTAssertTrue(trashed.isEmpty)
    }

    /// **A Rewrite aimed at a text item outside a research root is refused
    /// before the Trash keeps anything** (wave 2 A): a synced manifest can
    /// move a promoted note's path onto the manuscript or a `.maugham/` file.
    /// The rewrite throws, the Trash has no new entry, and the file is as it was.
    func test_aRewriteOfATextItemOutsideAResearchRootIsRefusedBeforeTheTrashKeepsAnything() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(plan(.scrap(a), .researchNote, store: store, model: model))
        let note = try item("The falls at night", in: store)
        for path in ["manuscript/stray.md", ".maugham/stray.md"] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data("Not a note.\n".utf8).write(to: url)
            store.mutateResearchItem(id: note.id) { $0.path = path }
            let trashedBefore = try await store.trashStore.list().count

            model.setScrapText("The falls at night\n\nRewritten on the canvas.", for: a)
            let existing = try XCTUnwrap(Promotion.existingArtifact(
                for: .scrap(a), target: .researchNote, in: model.scene, artifacts: index(store)))
            do {
                _ = try await performer.perform(
                    plan(.scrap(a), .researchNote, store: store, model: model, mode: existing))
                XCTFail("\(path): expected a refusal")
            } catch PromotionFailure.artifactIsADifferentKind {}
            let trashedAfter = try await store.trashStore.list().count
            XCTAssertEqual(trashedAfter, trashedBefore, "\(path): no Trash entry")
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Not a note.\n", path)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), path)
        }
    }

    /// **A canvas promotion into a palette card outside a research root writes
    /// nothing** (wave 2 D): the card's Rewrite throws before the Trash keeps
    /// its prose, and the file is as it was.
    func test_aCardRewriteOutsideAResearchRootIsRefusedBeforeTheTrashKeepsAnything() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model, kind: .location))
        let cardID = try XCTUnwrap(first.createdItemID)
        for path in ["manuscript/stray.md", ".maugham/stray.md"] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data("Not a card.\n".utf8).write(to: url)
            store.mutateResearchItem(id: cardID) { $0.path = path }
            let trashedBefore = try await store.trashStore.list().count

            model.setScrapText("The falls at night\n\nRewritten on the canvas.", for: a)
            let existing = try XCTUnwrap(Promotion.existingArtifact(
                for: .scrap(a), target: .paletteCard, in: model.scene, artifacts: index(store)))
            do {
                _ = try await performer.perform(
                    plan(.scrap(a), .paletteCard, store: store, model: model, mode: existing, kind: .location))
                XCTFail("\(path): expected a refusal")
            } catch PromotionFailure.artifactIsADifferentKind {}
            let trashedAfter = try await store.trashStore.list().count
            XCTAssertEqual(trashedAfter, trashedBefore, "\(path): no Trash entry")
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Not a card.\n", path)
        }
    }

    /// `.notSaved` is not swallowed: the Rewrite throws, the note is
    /// byte-identical, nothing goes to the Trash, and the writer is told.
    func test_aRewriteWhoseVersionCannotBeKeptSaysTheNoteIsUnchanged() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(plan(.scrap(a), .researchNote, store: store, model: model))
        let note = try item("The falls at night", in: store)
        try writersOwnWords("An afternoon of my own prose.\n", into: note, in: root)
        let versionsDir = root.appendingPathComponent(".maugham/research-versions")
        try FileManager.default.createDirectory(at: versionsDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: versionsDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: versionsDir.path) }
        let heard = listen()

        model.setScrapText("The falls at night\n\nRewritten on the canvas.", for: a)
        let existing = try XCTUnwrap(Promotion.existingArtifact(
            for: .scrap(a), target: .researchNote, in: model.scene, artifacts: index(store)))
        do {
            _ = try await performer.perform(
                plan(.scrap(a), .researchNote, store: store, model: model, mode: existing))
            XCTFail("a Rewrite the door refused must stop")
        } catch {
            // The door's notice is the one thing said: the promotion's alert
            // (`CanvasPromotionModifier.commit`) shows nothing for this error.
            XCTAssertEqual(error as? ResearchTextRefusedAndSaid,
                           ResearchTextRefusedAndSaid(title: "The falls at night"))
            XCTAssertTrue(ResearchTextRefusedAndSaid.wasSaid(error), "no failure sentence of its own")
        }
        XCTAssertEqual(try body(of: note, in: root), "An afternoon of my own prose.\n")
        let trashed = try await store.trashStore.list()
        XCTAssertTrue(trashed.isEmpty, "no Trash entry either")
        XCTAssertEqual(heard.notices,
                       ["“The falls at night”’s previous version couldn’t be kept, so your edits weren’t saved over it."],
                       "the door's notice, alone")
    }

    func test_aLinePromotionKeepsTheNotesTextAsAVersion() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let note = try item("The falls at night", in: store)
        try writersOwnWords("My own words.\n", into: note, in: root)

        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.line(l1), .wikiLink, store: store, model: model))

        XCTAssertTrue(try body(of: note, in: root).contains("[[October's doctor]]"))
        XCTAssertEqual(try newestVersionText(of: note, in: root), "My own words.\n")
    }

    func test_anAcceptedOfferKeepsEachMembersNoteAsAVersion() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let note = try item("The falls at night", in: store)
        try writersOwnWords("My own words.\n", into: note, in: root)
        var p = plan(.region(r1), .paletteCard, store: store, model: model)
        p.linksAccepted = true

        _ = try await PromotionPerformer(store: store, model: model).perform(p)

        XCTAssertTrue(try body(of: note, in: root).contains("[[Act II fog]]"))
        XCTAssertEqual(try newestVersionText(of: note, in: root), "My own words.\n")
    }

    /// The editor's own save of `text`, flushed: the store knows the bytes
    /// and the writer's typing run is under way.
    private func typed(_ text: String, into item: ResearchItem, _ store: ProjectStore) async throws {
        let ds = try XCTUnwrap(store.documentStore)
        ds.researchNoteDoor.saveDelay = .seconds(3600)
        ds.scheduleNoteSave(itemId: item.id, text: text)
        try await ds.flushPendingSave()
    }

    private func versionTexts(of item: ResearchItem, in root: URL) throws -> [String] {
        let versions = ResearchVersionStore(projectURL: root)
        return try versions.versions(itemId: item.id).map {
            String(decoding: try versions.read($0).0, as: UTF8.self)
        }
    }

    /// Fix round 1: a direct write keeps what it replaces even inside the
    /// writer's typing run.
    func test_aRewriteInsideTheWritersTypingRunStillKeepsWhatItReplaces() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(plan(.scrap(a), .researchNote, store: store, model: model))
        let note = try item("The falls at night", in: store)
        try await typed("Typed in the research pane.\n", into: note, store)

        model.setScrapText("The falls at night\n\nRewritten on the canvas.", for: a)
        let existing = try XCTUnwrap(Promotion.existingArtifact(
            for: .scrap(a), target: .researchNote, in: model.scene, artifacts: index(store)))
        _ = try await performer.perform(
            plan(.scrap(a), .researchNote, store: store, model: model, mode: existing))

        XCTAssertTrue(try versionTexts(of: note, in: root).contains("Typed in the research pane.\n"))
    }

    func test_aLinePromotionInsideTheWritersTypingRunStillKeepsWhatItReplaces() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let note = try item("The falls at night", in: store)
        try await typed("Typed in the research pane.\n", into: note, store)

        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.line(l1), .wikiLink, store: store, model: model))

        XCTAssertTrue(try body(of: note, in: root).contains("[[October's doctor]]"))
        XCTAssertTrue(try versionTexts(of: note, in: root).contains("Typed in the research pane.\n"))
    }

    func test_updatingAnArtifactThatHasSinceBeenDeletedRefusesRatherThanCreating() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let stale = PromotionPlan(
            source: .scrap(a), producedKind: .researchNote, title: "T", body: "B",
            destinationDescription: "the existing “T”", discards: [], offeredLinks: [],
            wikiLinkWrite: nil,
            mode: .update(itemID: "res-gone", title: "T"), paletteKind: .other,
            contributors: [], linkAlreadyPresent: false, pictures: [])
        do {
            _ = try await PromotionPerformer(store: store, model: model).perform(stale)
            XCTFail("expected a refusal")
        } catch PromotionFailure.artifactMissing {
            XCTAssertTrue(store.manifest.research.isEmpty, "and nothing was created instead")
        }
        _ = root
    }

    // MARK: - Scrap → palette card

    func test_promotingAScrapToAPaletteCardPutsItOnTheWallWithItsKind() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.scrap(a), .paletteCard, store: store, model: model, kind: .location))

        let card = try XCTUnwrap(store.loadPaletteCards()
            .first { $0.title == "The falls at night" })
        XCTAssertEqual(card.kind, .location)
        XCTAssertTrue(card.body.contains("Sodium light on the spray."),
                      "a palette card whose prose was dropped is not the scrap promoted")
        _ = root
    }

    /// A card the writer has since given swatches and images must not lose them
    /// to an update that was only ever about the prose.
    func test_updatingAPaletteCardKeepsItsSwatchesAndImages() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model))

        let original = try XCTUnwrap(store.loadPaletteCards()
            .first { $0.researchItemId == first.createdItemID })
        try await store.updatePaletteCard(PaletteCard(
            researchItemId: original.researchItemId, title: original.title,
            kind: original.kind, swatches: ["#112233"],
            notes: [PaletteCard.SensoryNote(sense: .sound, text: "the roar")],
            imagePaths: original.imagePaths, body: original.body))

        model.setScrapText("The falls at night\n\nAnd the ponchos.", for: a)
        let existing = Promotion.existingArtifact(for: .scrap(a), target: .paletteCard,
                                                  in: model.scene, artifacts: index(store))
        _ = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model, mode: existing!))

        let updated = try XCTUnwrap(store.loadPaletteCards()
            .first { $0.researchItemId == first.createdItemID })
        XCTAssertEqual(updated.swatches, ["#112233"])
        XCTAssertEqual(updated.notes.first?.text, "the roar")
        XCTAssertTrue(updated.body.contains("And the ponchos."))
        _ = root
    }

    // MARK: - A second promotion to a DIFFERENT target may not eat the first

    /// **The whole destructive sequence, end to end.** Promote a card to a
    /// palette card, give the card swatches and a sensory note the way a writer
    /// would, then promote the same card as a **research note**.
    ///
    /// Before the kind term, the mark resolved for every updatable target: the
    /// sheet offered "Rewrite “The falls at night”", previewed "Goes to: the
    /// existing “The falls at night”" — both sentences literally true — and
    /// committing sent `performResearchNote`'s `.update` branch at the palette
    /// card, which renamed its backing file and wrote raw scrap text over it.
    /// The swatches, the kind, the sensory notes and the `<slug>_assets/` image
    /// references all went, and ⌘Z takes back only the mark, so there was no
    /// route back.
    ///
    /// Two halves, and both are needed: **the sheet never offers it** (the model
    /// half) and **the performer refuses it anyway** (the plan is a snapshot and
    /// the artifact can change under it). The control is the last block: the
    /// promotion the writer actually asked for still lands.
    func test_aResearchNotePromotionCannotOverwriteThePaletteCardTheCardMade() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model, kind: .location))
        let cardID = try XCTUnwrap(first.createdItemID)

        let original = try XCTUnwrap(store.loadPaletteCards()
            .first { $0.researchItemId == cardID })
        try await store.updatePaletteCard(PaletteCard(
            researchItemId: cardID, title: original.title, kind: original.kind,
            swatches: ["#112233"],
            notes: [PaletteCard.SensoryNote(sense: .sound, text: "the roar")],
            imagePaths: original.imagePaths, body: original.body))

        // 1. The sheet never offers the rewrite.
        XCTAssertNil(Promotion.existingArtifact(for: .scrap(a), target: .researchNote,
                                                in: model.scene, artifacts: index(store)),
                     "the mark names a palette card; a research-note promotion "
                     + "must not offer to rewrite it")

        // 2. And a plan that names it anyway — a stale snapshot, or a hand-built
        //    one — is refused rather than trusted.
        let overwrite = PromotionPlan(
            source: .scrap(a), producedKind: .researchNote,
            title: "The falls at night", body: "raw scrap text",
            destinationDescription: "the existing “The falls at night”",
            discards: [], offeredLinks: [], wikiLinkWrite: nil,
            mode: .update(itemID: cardID, title: "The falls at night"),
            paletteKind: .other, contributors: [], linkAlreadyPresent: false, pictures: [])
        do {
            _ = try await performer.perform(overwrite)
            XCTFail("expected a refusal")
        } catch PromotionFailure.artifactIsADifferentKind(let itemID, _) {
            XCTAssertEqual(itemID, cardID)
        }

        // 3. The writer's work is all still there.
        let after = try XCTUnwrap(store.loadPaletteCards()
            .first { $0.researchItemId == cardID })
        XCTAssertEqual(after.swatches, ["#112233"])
        XCTAssertEqual(after.notes.first?.text, "the roar")
        XCTAssertEqual(after.kind, .location)
        XCTAssertTrue(after.body.contains("Sodium light on the spray."))
        XCTAssertFalse(after.body.contains("raw scrap text"))
        XCTAssertEqual(after.title, "The falls at night")

        // 4. The control: the promotion this card CAN update still lands, so the
        //    guard narrowed the rule rather than breaking updates.
        model.setScrapText("The falls at night\n\nAnd the ponchos.", for: a)
        let legitimate = try XCTUnwrap(
            Promotion.existingArtifact(for: .scrap(a), target: .paletteCard,
                                       in: model.scene, artifacts: index(store)))
        _ = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model, mode: legitimate,
                 kind: .location))
        let updated = try XCTUnwrap(store.loadPaletteCards()
            .first { $0.researchItemId == cardID })
        XCTAssertTrue(updated.body.contains("And the ponchos."))
        XCTAssertEqual(updated.swatches, ["#112233"])
    }

    /// The sharper variant: the intent statement ACCUMULATES, so a research-note
    /// "update" over it replaces the writer's whole intent with one card — which
    /// is precisely what excluding `.intentStatement` from `updatableTargets`
    /// exists to prevent, arriving through the other door.
    func test_aResearchNotePromotionCannotOverwriteTheCraftIntent() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(
            plan(.scrap(a), .intentStatement, store: store, model: model))
        let statement = try intent(.project, in: store)
        let before = statementText(statement, in: root)
        XCTAssertFalse(before.isEmpty, "the control: there is prose to be lost")

        XCTAssertNil(Promotion.existingArtifact(for: .scrap(a), target: .researchNote,
                                                in: model.scene, artifacts: index(store)))
        let overwrite = PromotionPlan(
            source: .scrap(a), producedKind: .researchNote, title: "Craft Intent",
            body: "one card's worth of text",
            destinationDescription: "the existing “Craft Intent”", discards: [],
            offeredLinks: [], wikiLinkWrite: nil,
            mode: .update(itemID: statement.id, title: "Craft Intent"),
            paletteKind: .other, contributors: [], linkAlreadyPresent: false, pictures: [])
        do {
            _ = try await performer.perform(overwrite)
            XCTFail("expected a refusal")
        } catch PromotionFailure.artifactIsADifferentKind {}
        XCTAssertEqual(statementText(statement, in: root), before,
                       "the writer's accumulated intent statement is untouched")
    }

    /// The control for the guard itself: an update whose mark really does name a
    /// plain research note is not refused. Without this, throwing
    /// unconditionally would satisfy both refusal tests above.
    func test_theKindGuardDoesNotRefuseAnOrdinaryNoteUpdate() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .researchNote, store: store, model: model))
        model.setScrapText("The falls at night\n\nAnd the ponchos.", for: a)
        let existing = try XCTUnwrap(
            Promotion.existingArtifact(for: .scrap(a), target: .researchNote,
                                       in: model.scene, artifacts: index(store)))
        let second = try await performer.perform(
            plan(.scrap(a), .researchNote, store: store, model: model, mode: existing))
        XCTAssertEqual(second.createdItemID, first.createdItemID)
        XCTAssertTrue(try body(of: item("The falls at night", in: store), in: root)
                        .contains("And the ponchos."))
        _ = root
    }

    /// The palette path is the one that escaped the flush:
    /// `paletteCoordinatedWrite` does not flush either, so a 750 ms
    /// `scheduleFileSave` queued while the writer was editing the card in the
    /// research pane would land AFTER the promotion and restore the old prose.
    ///
    /// The queue is drained EXPLICITLY at the end rather than waited out: if the
    /// promotion did not flush first, the stale payload is still sitting in the
    /// scheduler and this flush is what puts it back — so the test fails on the
    /// defect rather than on the clock.
    func test_aQueuedResearchPaneSaveCannotUndoAPalettePromotion() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model))
        let itemID = try XCTUnwrap(first.createdItemID)
        let cardPath = try XCTUnwrap(
            TreeWalk.find(id: itemID, in: store.manifest.research)?.path)
        let ds = try XCTUnwrap(store.documentStore)

        ds.scheduleFileSave(for: cardPath,
                            text: "# The falls at night\n\nSodium light on the spray.\n")

        model.setScrapText("The falls at night\n\nAnd the ponchos.", for: a)
        let existing = Promotion.existingArtifact(for: .scrap(a), target: .paletteCard,
                                                  in: model.scene, artifacts: index(store))
        _ = try await performer.perform(
            plan(.scrap(a), .paletteCard, store: store, model: model, mode: existing!))

        try await ds.flushPendingSave()
        let text = try String(contentsOf: root.appendingPathComponent(cardPath),
                              encoding: .utf8)
        XCTAssertTrue(text.contains("And the ponchos."))
        XCTAssertFalse(text.contains("Sodium light on the spray."),
                       "a promotion that appears to succeed and then silently reverts "
                       + "is worse than one that refuses")
    }

    // MARK: - Scrap → the intent statement (M1A)

    /// **In order, not merely both present.** A test that asserted only
    /// "contains A and contains B" passes on an append that puts the second
    /// promotion in front of the first — which is a statement whose reading
    /// order is not the order the writer wrote it in.
    func test_promotingTwiceAppendsRatherThanReplacing() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(
            plan(.scrap(a), .intentStatement, store: store, model: model))
        _ = try await performer.perform(
            plan(.scrap(b), .intentStatement, store: store, model: model))

        let text = statementText(try intent(.project, in: store), in: root)
        let first = try XCTUnwrap(text.range(of: "Sodium light on the spray."),
                                  "the first promotion's words are gone — found: \(text)")
        let second = try XCTUnwrap(text.range(of: "October's doctor"),
                                   "an intent accumulates; the second promotion "
                                   + "must not replace the first — found: \(text)")
        XCTAssertTrue(first.lowerBound < second.lowerBound,
                      "the second promotion goes at the END of what is already "
                      + "there, which is what the sheet promised — found: \(text)")
        XCTAssertEqual(store.manifest.statements.count, 1,
                       "one statement per scope; a second is the writer's intent "
                       + "silently split in two")
    }

    /// Contract 3: the append goes through the OP LOG, not through a file write.
    ///
    /// A direct write to the `.md` looks identical on screen and in
    /// `statementText` — the `.md` is derived from these very ops — and leaves
    /// the writer's intent with no history, no undo and nothing to merge across
    /// devices. The op file is the only place the difference shows.
    func test_thePromotedIntentArrivesAsOps() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.scrap(a), .intentStatement, store: store, model: model))

        let statement = try intent(.project, in: store)
        let ops = try OpLogStore.loadSyncMerged(forDocId: statement.id, in: root)
        XCTAssertFalse(ops.isEmpty,
                       "nothing in .maugham/ops/\(statement.id)*.jsonl — the body "
                       + "was written straight to the file")
        XCTAssertTrue(
            ops.contains { op in
                op.changes.contains { ($0.next ?? "").contains("Sodium light on the spray.") }
            },
            "the promoted words are not in any op — found \(ops.count) op(s)")
    }

    /// Contract 6: the mark a promotion leaves must still RESOLVE once it names
    /// a statement rather than a research item.
    ///
    /// Two readers, because they fail differently and a fix for one need not fix
    /// the other: the inspector renders `.artifactMissing` ("what it produced is
    /// no longer in the project") over prose that is right there, and a line
    /// promotion between two such cards is refused as dangling — told to promote
    /// again something that worked.
    ///
    /// Falsified by leaving `ArtifactIndex` research-only.
    func test_aCardPromotedToIntentStillResolvesItsMark() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        for id in [a, b] {
            _ = try await performer.perform(
                plan(.scrap(id), .intentStatement, store: store, model: model))
        }

        let mark = try XCTUnwrap(model.scene.node(a)?.promotedItemID,
                                 "a promoted card must carry a mark: it is what "
                                 + "draws the stripe and what VoiceOver speaks")
        let artifacts = index(store)
        let provenance = PromotedArtifactSection.provenance(
            promotedItemID: mark, contributedToItemIDs: [],
            title: { artifacts.title(of: $0) })
        switch provenance.artifact {
        case .promoted: break
        default:
            XCTFail("the inspector says the writer's intent was deleted: "
                    + "\(provenance.artifact)")
        }

        let refusal = Promotion.blockedReason(
            for: .line(l1), in: model.scene, scraps: model.scraps, artifacts: artifacts)
        if let refusal, refusal.contains("no longer in the project") {
            XCTFail("a line between two cards promoted to intent is refused as "
                    + "dangling, and told to promote again what worked: \(refusal)")
        }
    }

    /// Contract 7: a promotion must not become the SECOND live `Document` on the
    /// statement's path while its pane is open.
    ///
    /// **The honest failure is lost words, not a crash.** Two `Document`s on one
    /// path each hold their own paragraph state; whichever writes last decides
    /// the sequence. So the writer types, promotes a card, types again — and the
    /// promoted paragraph is not in the pane's sequence, so the pane's next burst
    /// writes it out of the statement. The assertion is therefore on what the
    /// statement says AFTER the pane has flushed: all three, in order.
    ///
    /// Driven through the real pane in a real window (`StatementMountFixture`)
    /// rather than by hand, because it is the pane's own live `Document` that is
    /// the hazard.
    func test_promotingWhileTheIntentPaneIsOpenDoesNotOpenASecondDocument() async throws {
        let fixture = try await StatementMountFixture.novel(named: "promote-intent")
        addTeardownBlock { await fixture.closeAndTearDown() }
        let window = await fixture.host(kind: .intent, subject: nil)
        let textView = try fixture.textView(in: window)
        await fixture.type("Typed first.", into: textView)

        let model = makeModel(at: fixture.projectURL)
        _ = try await PromotionPerformer(store: fixture.store, model: model)
            .perform(plan(.scrap(a), .intentStatement,
                          store: fixture.store, model: model))

        // **The runloop turn every real keystroke has already had.** `type`
        // drives `shouldChangeText`/`didChangeText` synchronously from the test's
        // own main-actor code, so without this the "keystroke" reaches the text
        // view before SwiftUI has processed the update the promotion posted —
        // which is not a race a writer can win at a keyboard, where the key event
        // and the update are both delivered by this loop. Removing the pane's
        // refresh still fails this test, which is what keeps the wait honest.
        await fixture.waitOut(0.2)

        // The writer carries on typing in the pane — the act that makes a second
        // Document, or an unrefreshed one, cost them the promotion rather than
        // merely look odd.
        await fixture.type(" Typed last.", into: textView)
        let statement = try intent(.project, in: fixture.store)
        try await fixture.settle(window, expectingOpsFor: statement.id)

        let text = fixture.derivedText(forDocId: statement.id)
        XCTAssertTrue(text.contains("Typed first."), "found: \(text)")
        XCTAssertTrue(text.contains("Sodium light on the spray."),
                      "the promotion was written out of the statement by the "
                      + "pane's own Document — found: \(text)")
        XCTAssertTrue(text.contains("Typed last."), "found: \(text)")
    }

    /// The **other** configuration of contract 7, and the one with no timing
    /// window at all: the pane is mounted on a scope that has no statement yet.
    ///
    /// It resolves that scope with no `Document` bound (`reconcile`'s `if let
    /// statement` is skipped) and nothing re-runs `reconcile`, so the pane sits
    /// there believing the scope is empty. The promotion then CREATES the
    /// statement — Task 7 made the performer a second creator, where before it
    /// only the pane could — and the writer's first keystroke reaches
    /// `mintAndBind`, whose `createStatement` is idempotent and hands back the
    /// statement the promotion just filled. Bound `carryingDraft: true`, one
    /// character replaced the writer's promoted card.
    ///
    /// **Promote, go and make coffee, come back, type.** An empty intent pane is
    /// the state every new project starts in, so this is the likelier half.
    /// It is the failure `reconcile`'s own comment describes arriving through a
    /// different door.
    func test_promotingIntoAnUnboundPanesScopeSurvivesTheWritersFirstKeystroke() async throws {
        let fixture = try await StatementMountFixture.novel(named: "unbound-intent")
        addTeardownBlock { await fixture.closeAndTearDown() }
        // Mounted, resolved, and holding NO Document: nothing has been typed, so
        // no statement exists for this scope yet.
        let window = await fixture.host(kind: .intent, subject: nil)
        let textView = try fixture.textView(in: window)
        XCTAssertNil(fixture.store.statement(kind: .intent, scope: .project),
                     "the control: this pane really is sitting on an undeclared "
                     + "scope, which is the whole premise")

        let model = makeModel(at: fixture.projectURL)
        _ = try await PromotionPerformer(store: fixture.store, model: model)
            .perform(plan(.scrap(a), .intentStatement,
                          store: fixture.store, model: model))
        let statement = try intent(.project, in: fixture.store)

        await fixture.type("x", into: textView)
        try await fixture.settle(window, expectingOpsFor: statement.id)

        let text = fixture.derivedText(forDocId: statement.id)
        XCTAssertTrue(text.contains("Sodium light on the spray."),
                      "the writer's promoted card was replaced by the one "
                      + "character that bound the pane — found: \(text)")
        XCTAssertTrue(text.contains("x"),
                      "and the keystroke that bound it is not thrown away "
                      + "either — found: \(text)")
    }

    // MARK: - Region → palette card, and the offer (§6.1)

    private func promoteBothScraps(_ store: ProjectStore, _ model: CanvasModel) async throws {
        let performer = PromotionPerformer(store: store, model: model)
        for id in [a, b] {
            _ = try await performer.perform(
                plan(.scrap(id), .researchNote, store: store, model: model))
        }
    }

    func test_aDeclinedOfferWritesNoLinksAtAll() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let p = plan(.region(r1), .paletteCard, store: store, model: model)
        XCTAssertEqual(p.offeredLinks.count, 2)
        XCTAssertFalse(p.linksAccepted)

        let result = try await PromotionPerformer(store: store, model: model).perform(p)
        XCTAssertTrue(result.writtenLinks.isEmpty)
        for item in TreeWalk.collect(in: store.manifest.research, where: { $0.type == .asset })
        where item.path?.hasSuffix(".md") == true {
            XCTAssertFalse(try body(of: item, in: root).contains("[["),
                           "a declined offer must write nothing at all")
        }
    }

    func test_anAcceptedOfferWritesExactlyTheOfferedLinks() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        var p = plan(.region(r1), .paletteCard, store: store, model: model)
        p.linksAccepted = true

        let result = try await PromotionPerformer(store: store, model: model).perform(p)
        XCTAssertEqual(Set(result.writtenLinks), [a, b])
        XCTAssertTrue(try body(of: item("The falls at night", in: store), in: root)
                        .contains("[[Act II fog]]"),
                      "the member's own note points AT the artifact the region produced")
    }

    /// `writtenLinks` is what the sheet will show the writer, so it reports what
    /// was WRITTEN and not what was offered. A member whose note already holds
    /// the link is skipped — and must not be counted.
    func test_theResultReportsTheLinksWrittenAndNotTheOnesOffered() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        let urlA = root.appendingPathComponent(noteA.path ?? "")
        try (try String(contentsOf: urlA, encoding: .utf8) + "\n\n[[Act II fog]]\n")
            .write(to: urlA, atomically: true, encoding: .utf8)

        var p = plan(.region(r1), .paletteCard, store: store, model: model)
        p.linksAccepted = true
        XCTAssertEqual(p.offeredLinks.count, 2, "both were offered")

        let result = try await PromotionPerformer(store: store, model: model).perform(p)
        XCTAssertEqual(result.writtenLinks, [b],
                       "the skipped member must not be reported as linked")
        let text = try body(of: item("The falls at night", in: store), in: root)
        XCTAssertEqual(text.components(separatedBy: "[[Act II fog]]").count - 1, 1,
                       "and it is still linked exactly once")
    }

    /// F10 (2026-08-09 audit): the offer counted intent-marked members that the
    /// writer half then silently skipped — "Also link 2 cards" linking 1. Now it
    /// writes into the statement, so the counts agree by writing.
    func test_anOfferedLinkToAnIntentMarkedMemberLandsInTheStatement() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(
            plan(.scrap(a), .intentStatement, store: store, model: model))
        _ = try await performer.perform(
            plan(.scrap(b), .researchNote, store: store, model: model))

        var p = plan(.region(r1), .researchNote, store: store, model: model)
        p.linksAccepted = true
        let result = try await performer.perform(p)

        XCTAssertEqual(Set(result.writtenLinks), [a, b],
                       "both marked members must be written, the intent one included")
        let statement = try intent(.project, in: store)
        XCTAssertTrue(statementText(statement, in: root).contains("[[\(result.title)]]"),
                      "the intent member's own artifact must gain the region link")
    }

    /// The one branch that picks its undo name conditionally, so it is the one
    /// that needs the name asserted — the two hardcoded names are asserted
    /// above.
    func test_promotingARegionMarksTheRegionUnderTheRegionsOwnUndoName() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        model.undoManager.groupsByEvent = false
        let result = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.region(r1), .paletteCard, store: store, model: model))
        XCTAssertEqual(model.scene.region(r1)?.promotedItemID, result.createdItemID)
        XCTAssertTrue(model.undoManager.undoMenuItemTitle.contains("Promotion Mark"),
                      "found: \(model.undoManager.undoMenuItemTitle)")
        _ = root
    }

    // MARK: - Region → research note (spec §6's 2026-07-29 amendment)

    /// The end-to-end wiring for the region's new target: a real note, joining
    /// the residents' bodies in reading order — the same join
    /// `test_regionPromotionJoinsItsResidentsInReadingOrder` (`PromotionTests`)
    /// already pins as a pure plan; this is the performer actually writing it.
    func test_promotingARegionToAResearchNoteCreatesARealNoteJoiningItsMembers() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let result = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.region(r1), .researchNote, store: store, model: model))

        let created = try item("Act II fog", in: store)
        XCTAssertEqual(result.createdItemID, created.id)
        let text = try body(of: created, in: root)
        XCTAssertTrue(text.contains("The falls at night"))
        XCTAssertTrue(text.contains("October's doctor"))
    }

    /// **RED before this task's fix**: `performResearchNote`'s mark used a
    /// hardcoded `"Promote Scrap"`, which was correct only while a scrap was
    /// the sole source that could reach it. Now that a region can too, the
    /// undo name has to distinguish sources the same way
    /// `performPaletteCard` already does — this is the twin of
    /// `test_promotingARegionMarksTheRegionUnderTheRegionsOwnUndoName` for the
    /// new target.
    func test_promotingARegionToAResearchNoteMarksItUnderTheRegionsOwnUndoName() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        model.undoManager.groupsByEvent = false
        let result = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.region(r1), .researchNote, store: store, model: model))
        XCTAssertEqual(model.scene.region(r1)?.promotedItemID, result.createdItemID)
        XCTAssertTrue(model.undoManager.undoMenuItemTitle.contains("Promotion Mark"),
                      "a region's mark reads the honest scope, \"Promotion Mark\" — not \"Promote "
                      + "Scrap\", however it reaches performResearchNote. found: "
                      + model.undoManager.undoMenuItemTitle)
        _ = root
    }

    // MARK: - Line → wiki-link

    func test_promotingALineAppendsOneLinkToTheFromEndsNote() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        model.mutate("Label Line") {
            $0.updateLine(l1) { $0.label = "because of the ponchos" }
        }
        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.line(l1), .wikiLink, store: store, model: model))

        let textA = try body(of: item("The falls at night", in: store), in: root)
        XCTAssertTrue(textA.contains("[[October's doctor]] — because of the ponchos"))
        XCTAssertTrue(textA.contains("Sodium light on the spray."),
                      "appending must not replace the note")
        XCTAssertFalse(try body(of: item("October's doctor", in: store), in: root)
                        .contains("[["),
                       "a line writes ONE link, into the from end — not both ways")
    }

    /// The plan's `destinationBody` is a snapshot taken when the sheet opened.
    /// The performer checks the LIVE file, because the writer may have promoted
    /// the same line from another window in between.
    func test_aSecondPromotionOfTheSameLineIsRefusedAgainstTheLiveFile() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let performer = PromotionPerformer(store: store, model: model)
        let p = plan(.line(l1), .wikiLink, store: store, model: model)
        _ = try await performer.perform(p)
        do {
            _ = try await performer.perform(p)     // the same stale plan
            XCTFail("expected a refusal")
        } catch PromotionFailure.linkAlreadyPresent {
            let text = try body(of: item("The falls at night", in: store), in: root)
            XCTAssertEqual(text.components(separatedBy: "[[October's doctor]]").count - 1, 1)
        }
    }

    // MARK: - Contribution records are facts (RULING-51)

    /// RULING-51: a contribution record is a fact, and Maugham holds every one.
    /// A card sitting in two regions fed both their notes — deliberately, both
    /// placements the writer's own — and before the ruling the single-valued
    /// record forgot note A the moment note B was promoted.
    func test_aCardInTwoRegionsRecordsEveryArtifactItsFedWords() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.region(r1), .researchNote, store: store, model: model))
        let noteA = try XCTUnwrap(first.createdItemID)

        model.withScene {
            $0.insertRegion(CanvasRegion(id: r2, label: "Other",
                                         frame: CGRect(x: 0, y: 800, width: 300, height: 300),
                                         homeMembers: []))
            CanvasMembership.join(a, home: r2, in: &$0)
        }
        let second = try await performer.perform(
            plan(.region(r2), .researchNote, store: store, model: model))
        let noteB = try XCTUnwrap(second.createdItemID)

        XCTAssertEqual(model.scene.node(a)?.contributedToItemIDs, [noteA, noteB],
                       "both facts held, in the order they happened")
        _ = root
    }

    /// RULING-51's rewrite half: a rewrite of note A removes and re-records
    /// note A's fact ONLY — another artifact's record on the same card is not
    /// this promotion's to discard. Card `a` moved house to r2 (a node has ONE
    /// home), so rewriting r1's note writes it without a's words: noteA's fact
    /// honestly leaves card a, and noteB's fact must survive that removal.
    func test_aRewriteTouchesOnlyItsOwnArtifactsFact() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        let first = try await performer.perform(
            plan(.region(r1), .researchNote, store: store, model: model))
        let noteA = try XCTUnwrap(first.createdItemID)
        model.withScene {
            $0.insertRegion(CanvasRegion(id: r2, label: "Other",
                                         frame: CGRect(x: 0, y: 800, width: 300, height: 300),
                                         homeMembers: []))
            CanvasMembership.join(a, home: r2, in: &$0)
        }
        let second = try await performer.perform(
            plan(.region(r2), .researchNote, store: store, model: model))
        let noteB = try XCTUnwrap(second.createdItemID)
        XCTAssertEqual(model.scene.node(a)?.contributedToItemIDs, [noteA, noteB],
                       "precondition: both facts held before the rewrite")

        let existing = try XCTUnwrap(Promotion.existingArtifact(
            for: .region(r1), target: .researchNote, in: model.scene, artifacts: index(store)))
        _ = try await performer.perform(
            plan(.region(r1), .researchNote, store: store, model: model, mode: existing))

        XCTAssertEqual(model.scene.node(a)?.contributedToItemIDs, [noteB],
                       "noteA was rewritten without a's words, so that fact leaves "
                       + "— and ONLY that fact; the single-valued stamp would have "
                       + "taken noteB's record with it")
        XCTAssertEqual(model.scene.node(b)?.contributedToItemIDs, [noteA],
                       "b stayed home; its fact is re-recorded, not lost")
        _ = root
    }

    /// RULING-50's live-file half: the runtime guard compares link TARGETS, not
    /// raw text. A plain [[October's doctor]] is already in the note; labelling
    /// the line changes its linkText, and before the ruling that was enough to
    /// slip a second link to the same artifact past the substring check.
    func test_labellingTheLineDoesNotSlipASecondLinkPastTheLiveFileCheck() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(plan(.line(l1), .wikiLink, store: store, model: model))
        model.mutate("Label Line") {
            $0.updateLine(l1) { $0.label = "because of the ponchos" }
        }
        do {
            _ = try await performer.perform(plan(.line(l1), .wikiLink, store: store, model: model))
            XCTFail("expected a refusal — same target, same link (RULING-50)")
        } catch PromotionFailure.linkAlreadyPresent {
            let text = try body(of: item("The falls at night", in: store), in: root)
            XCTAssertEqual(text.components(separatedBy: "[[October's doctor]]").count - 1, 1,
                           "one artifact, one link, whatever the label")
        }
    }

    /// The scene assertions alone cannot see the likely bug: node `a`'s existing
    /// mark IS the wiki-link's `intoItemID`, so a regression that re-marked the
    /// from-node with it would leave them true. The discriminator is the undo
    /// stack — an unrelated step is put on top first, and a promotion that
    /// marked either card would push a "Promote" step over it.
    func test_aLinePromotionLeavesNoMarkAndRegistersNoStep() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        model.undoManager.groupsByEvent = false
        try await promoteBothScraps(store, model)
        let before = (model.scene.node(a)?.promotedItemID, model.scene.node(b)?.promotedItemID)
        model.mutate("Label Line") { $0.updateLine(l1) { $0.label = "the ponchos" } }

        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.line(l1), .wikiLink, store: store, model: model))

        XCTAssertEqual(model.scene.node(a)?.promotedItemID, before.0,
                       "a line's artifact is text inside somebody else's note; there "
                       + "is nothing on the line to mark")
        XCTAssertEqual(model.scene.node(b)?.promotedItemID, before.1)
        XCTAssertTrue(model.undoManager.undoMenuItemTitle.contains("Label Line"),
                      "a line promotion registers no step of its own; the top of the "
                      + "stack must still be the edit made before it. found: "
                      + model.undoManager.undoMenuItemTitle)
        _ = root
    }

    // MARK: - Line → the intent statement (F1)

    /// F1 (2026-08-09 audit, High): a line drawn FROM a craft-intent card passed
    /// preview and threw a false `artifactMissing` at commit, because
    /// `performWikiLink` looked the mark up in `manifest.research` only. The link
    /// must land in the statement, through its op log.
    func test_aLineFromAnIntentCardWritesItsLinkIntoTheStatement() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(
            plan(.scrap(a), .intentStatement, store: store, model: model))
        _ = try await performer.perform(
            plan(.scrap(b), .researchNote, store: store, model: model))

        let result = try await performer.perform(
            plan(.line(l1), .wikiLink, store: store, model: model))

        let statement = try intent(.project, in: store)
        XCTAssertEqual(result.createdItemID, statement.id)
        XCTAssertTrue(statementText(statement, in: root).contains("[[October's doctor]]"),
                      "the link must be in the statement's OP LOG, not lost or on disk only")
    }

    /// **The SHEET has to see a statement destination too** (whole-branch review,
    /// Important 1). `ProjectWindow`'s `readBody` resolved `manifest.research`
    /// alone, so for a line drawn from an intent-marked card the sheet's
    /// `destinationBody` was nil, `linkAlreadyPresent` stayed false, Commit stayed
    /// live — and the refusal below arrived a second later as an alert. That is
    /// F1's own defect class one error case over: the preview and the write
    /// disagreeing about a statement, on a surface whose whole promise is that you
    /// can see what a command will do.
    ///
    /// It drives the PRODUCTION reader (`ProjectWindow.promotionDestinationBody`)
    /// rather than a stub, because the stub is the thing that was right all along.
    func test_theSheetSeesAStatementDestinationSoARepeatedLinkIsRefusedBeforeCommit()
    async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(
            plan(.scrap(a), .intentStatement, store: store, model: model))
        _ = try await performer.perform(
            plan(.scrap(b), .researchNote, store: store, model: model))
        _ = try await performer.perform(plan(.line(l1), .wikiLink, store: store, model: model))

        let sheet = sheetModel(over: .line(l1), store: store, model: model)
        sheet.select(.wikiLink)
        XCTAssertEqual(sheet.resolvedPlan?.linkAlreadyPresent, true,
                       "the link is in the statement — the sheet read nil and "
                       + "believed the destination was empty")
        XCTAssertFalse(sheet.canCommit)
        XCTAssertNotNil(sheet.refusal, "and it says so, before Commit rather than after")
        _ = root
    }

    /// The control for that reader, on the arm that always worked: a repeated link
    /// into a research NOTE is refused before Commit too. The statement arm is an
    /// addition to `readBody`, not a replacement of it.
    func test_theSheetStillSeesAResearchNoteDestination() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.line(l1), .wikiLink, store: store, model: model))

        let sheet = sheetModel(over: .line(l1), store: store, model: model)
        sheet.select(.wikiLink)
        XCTAssertEqual(sheet.resolvedPlan?.linkAlreadyPresent, true)
        XCTAssertFalse(sheet.canCommit)
        _ = root
    }

    /// The sheet as `CanvasPromotionModifier.begin` builds it — production's own
    /// index and production's own destination reader, so a test about what the
    /// writer is shown is not testing a stub.
    private func sheetModel(over source: PromotionSource, store: ProjectStore,
                            model: CanvasModel) -> PromotionSheetModel {
        PromotionSheetModel(
            source: source, scene: model.scene, scraps: model.scraps,
            artifacts: index(store), items: ProjectWindow.canvasItemIndex(in: store),
            piece: .none,
            readBody: { ProjectWindow.promotionDestinationBody(of: $0, in: store) })
    }

    /// The statement arm's dedupe must match the file arm's: same link twice is
    /// `linkAlreadyPresent`, read off the freshest text (`statementText(of:)`).
    func test_aRepeatedLineIntoTheStatementRefusesAsAlreadyPresent() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(
            plan(.scrap(a), .intentStatement, store: store, model: model))
        _ = try await performer.perform(
            plan(.scrap(b), .researchNote, store: store, model: model))
        _ = try await performer.perform(plan(.line(l1), .wikiLink, store: store, model: model))
        do {
            _ = try await performer.perform(plan(.line(l1), .wikiLink, store: store, model: model))
            XCTFail("second identical link must refuse")
        } catch PromotionFailure.linkAlreadyPresent {
            // expected
        }
    }

    /// **The refusal names what the link is already IN** (whole-branch review,
    /// Important 2). It read "That link is already in the note." — the third
    /// surface to hardcode that noun, and false about a statement the moment
    /// `performWikiLink` learned to write into one. It reads the plan's own
    /// `destinationDescription`, which is where the other two surfaces get their
    /// noun (`PromotionPlan`'s line arm resolves it once, off the same index the
    /// write resolves against).
    ///
    /// Both arms in one test, because the assertion that matters is that they
    /// DIFFER: a fix that said "the craft intent" everywhere would pass the
    /// statement half alone.
    func test_theRepeatedLinkRefusalSaysWhatItIsAlreadyIn() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(
            plan(.scrap(a), .intentStatement, store: store, model: model))
        _ = try await performer.perform(
            plan(.scrap(b), .researchNote, store: store, model: model))
        _ = try await performer.perform(plan(.line(l1), .wikiLink, store: store, model: model))
        do {
            _ = try await performer.perform(plan(.line(l1), .wikiLink, store: store, model: model))
            XCTFail("expected a refusal")
        } catch let failure as PromotionFailure {
            let sentence = try XCTUnwrap(failure.errorDescription)
            XCTAssertTrue(sentence.contains("craft intent"),
                          "the destination is the writer's intent, not a note — "
                          + "found: \(sentence)")
            XCTAssertFalse(sentence.contains("the note"), "found: \(sentence)")
        }
        _ = root
    }

    /// The control: a line into a research NOTE still says "note". The fix moved
    /// the noun to the destination rather than swapping one hardcode for another.
    func test_theRepeatedLinkRefusalStillSaysNoteForANote() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let performer = PromotionPerformer(store: store, model: model)
        let p = plan(.line(l1), .wikiLink, store: store, model: model)
        _ = try await performer.perform(p)
        do {
            _ = try await performer.perform(p)
            XCTFail("expected a refusal")
        } catch let failure as PromotionFailure {
            let sentence = try XCTUnwrap(failure.errorDescription)
            XCTAssertTrue(sentence.contains("the note “The falls at night”"),
                          "found: \(sentence)")
        }
        _ = root
    }

    /// **The sheet and the performer say the ONE sentence.** They are two surfaces
    /// for one refusal — the sheet's before Commit, the performer's after — and
    /// two spellings is how the writer comes to read a different noun depending on
    /// which of them caught it.
    func test_theSheetsRefusalIsThePerformersOwnSentence() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let performer = PromotionPerformer(store: store, model: model)
        _ = try await performer.perform(
            plan(.scrap(a), .intentStatement, store: store, model: model))
        _ = try await performer.perform(
            plan(.scrap(b), .researchNote, store: store, model: model))
        _ = try await performer.perform(plan(.line(l1), .wikiLink, store: store, model: model))

        let sheet = sheetModel(over: .line(l1), store: store, model: model)
        sheet.select(.wikiLink)
        do {
            _ = try await performer.perform(plan(.line(l1), .wikiLink, store: store, model: model))
            XCTFail("expected a refusal")
        } catch let failure as PromotionFailure {
            XCTAssertEqual(sheet.refusal, failure.errorDescription)
        }
        _ = root
    }

    /// Contract 7 (spec §4.3) for the LINE verb —
    /// `test_promotingWhileTheIntentPaneIsOpenDoesNotOpenASecondDocument`'s
    /// sibling, same harness, different write.
    ///
    /// The intent arm reaches `appendToStatement` from `performCraftIntent`; the
    /// statement arm of `performWikiLink` is a SECOND caller, and a second caller
    /// that loaded its own `Document` rather than finding the pane's would cost
    /// the writer the link on their very next keystroke. So the assertion is on
    /// the LIVE document first — the link is in the text the pane is showing,
    /// which is only true if nothing opened a second one — and then on what the
    /// statement says after the pane has flushed.
    func test_aLinePromotionWhileTheIntentPaneIsOpenDoesNotOpenASecondDocument() async throws {
        let fixture = try await StatementMountFixture.novel(named: "promote-line")
        addTeardownBlock { await fixture.closeAndTearDown() }
        let window = await fixture.host(kind: .intent, subject: nil)
        let textView = try fixture.textView(in: window)
        await fixture.type("Typed first.", into: textView)

        let model = makeModel(at: fixture.projectURL)
        let performer = PromotionPerformer(store: fixture.store, model: model)
        // The two ends the line needs: `a`'s mark is the statement the pane has
        // open — the F1 shape — and `b`'s is an ordinary note.
        _ = try await performer.perform(
            plan(.scrap(a), .intentStatement, store: fixture.store, model: model))
        _ = try await performer.perform(
            plan(.scrap(b), .researchNote, store: fixture.store, model: model))

        _ = try await performer.perform(
            plan(.line(l1), .wikiLink, store: fixture.store, model: model))

        let statement = try intent(.project, in: fixture.store)
        let live = try XCTUnwrap(fixture.store.openStatementDocument(id: statement.id),
                                 "the pane's Document is the one the link had to "
                                 + "reach; without it this test proves nothing")
        XCTAssertTrue(live.displayText.contains("[[October's doctor]]"),
                      "the link went into a SECOND Document on this path — the "
                      + "pane cannot see it, so its next burst writes it out — "
                      + "found: \(live.displayText)")

        // See the sibling test for why the runloop turn is not a papered-over
        // race: a real keystroke has already had this turn.
        await fixture.waitOut(0.2)
        await fixture.type(" Typed last.", into: textView)
        try await fixture.settle(window, expectingOpsFor: statement.id)

        let text = fixture.derivedText(forDocId: statement.id)
        XCTAssertTrue(text.contains("Typed first."), "found: \(text)")
        XCTAssertTrue(text.contains("[[October's doctor]]"),
                      "the line's link was written out of the statement by the "
                      + "pane's own Document — found: \(text)")
        XCTAssertTrue(text.contains("Typed last."), "found: \(text)")
    }

    // MARK: - Failure leaves nothing behind

    /// Constitution must #1, on the append paths. "No file there" is legitimately
    /// empty — a just-created note is zero bytes — but a file that EXISTS and
    /// will not read must refuse, because every caller appends to what the read
    /// returned and writes the result back. Swallowed, the note becomes the link
    /// and nothing else.
    ///
    /// The failure is a real one and not a stub: invalid UTF-8 on disk, which is
    /// what a decoding failure or a half-materialised iCloud file looks like from
    /// the read's side. `FileManager.fileExists` says yes; `String(contentsOf:)`
    /// throws.
    func test_anUnreadableDestinationRefusesRatherThanOverwritingIt() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        let urlA = root.appendingPathComponent(noteA.path ?? "")
        let corrupt = Data([0x54, 0x68, 0x65, 0xFF, 0xFE, 0x0A])
        try corrupt.write(to: urlA)
        XCTAssertTrue(FileManager.default.fileExists(atPath: urlA.path),
                      "present, not absent — that is the whole distinction")

        do {
            _ = try await PromotionPerformer(store: store, model: model)
                .perform(plan(.line(l1), .wikiLink, store: store, model: model))
            XCTFail("expected a refusal")
        } catch PromotionFailure.unreadableFile {
            XCTAssertEqual(try Data(contentsOf: urlA), corrupt,
                           "the words are safe: a read we could not trust must not "
                           + "become a write")
        }
    }

    /// The control for the test above: an EMPTY destination is not a failure.
    /// `addResearchTextNote` writes a zero-byte file and a statement is created
    /// empty too, so a `readBody` that threw on absence would refuse the first
    /// promotion a writer ever makes.
    func test_anEmptyDestinationIsWrittenRatherThanRefused() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.scrap(a), .intentStatement, store: store, model: model))
        XCTAssertTrue(statementText(try intent(.project, in: store), in: root)
                        .contains("Sodium light on the spray."))
    }

    /// **A destination whose file is not where the manifest says is refused,
    /// never appended to as empty** (#154's comment). `readBody` answered `""`
    /// for no file, so the link alone was written there: the note's words, if
    /// they were anywhere, were not in what the link was appended to. Here the
    /// file is deleted out from under a live manifest entry (the drift a move
    /// caught mid-span looks like); the promotion says the one sentence and
    /// creates nothing. Its control, an empty file that IS there, is
    /// `test_anEmptyDestinationIsWrittenRatherThanRefused`.
    func test_aDestinationFileThatIsAbsentIsRefused_andNothingIsCreated() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        let urlA = root.appendingPathComponent(noteA.path ?? "")
        try FileManager.default.removeItem(at: urlA)

        do {
            _ = try await PromotionPerformer(store: store, model: model)
                .perform(plan(.line(l1), .wikiLink, store: store, model: model))
            XCTFail("a destination with no file must be refused")
        } catch let failure as PromotionFailure {
            XCTAssertEqual(failure.errorDescription,
                           "“The falls at night” moved while the link was being written, so it wasn’t changed. Try again.")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: urlA.path),
                       "no file holding the link alone was made")
    }

    // MARK: - The link-append reads the note where it is, and only what it read (#154 R5 and comment)

    /// A group to move a note into.
    private func group(_ title: String, in store: ProjectStore) async throws -> ResearchItem {
        try await store.addResearchItem(parentId: nil, title: title, kind: nil)
    }

    /// A line's link, with the destination note moved by a real verb after
    /// the performer's settle and before its read: the link lands on the
    /// note's words where the note now is, never on its own.
    func test_aLinePromotionWhoseNoteMovesAfterTheSettleAppendsToItsWords() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        try writersOwnWords("My own words.\n", into: noteA, in: root)
        let world = try await group("World", in: store)
        var performer = PromotionPerformer(store: store, model: model)
        var moved = false
        performer.destinationSettledForTesting = { id in
            guard id == noteA.id, !moved else { return }
            moved = true
            try? await store.moveResearchItems(ids: [noteA.id], to: .group(world.id))
        }

        _ = try await performer.perform(plan(.line(l1), .wikiLink, store: store, model: model))

        XCTAssertTrue(moved, "premise: the note moved between the settle and the read")
        let now = try item("The falls at night", in: store)
        XCTAssertNotEqual(now.path, noteA.path, "premise: it is somewhere else now")
        XCTAssertEqual(try body(of: now, in: root), "My own words.\n\n\n[[October's doctor]]\n",
                       "the writer's words, then the link — never the link alone")
    }

    /// The same for an accepted offer's links.
    func test_anOfferedLinkWhoseNoteMovesAfterTheSettleAppendsToItsWords() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        try writersOwnWords("My own words.\n", into: noteA, in: root)
        let world = try await group("World", in: store)
        var p = plan(.region(r1), .paletteCard, store: store, model: model)
        p.linksAccepted = true
        var performer = PromotionPerformer(store: store, model: model)
        var moved = false
        performer.destinationSettledForTesting = { id in
            guard id == noteA.id, !moved else { return }
            moved = true
            try? await store.moveResearchItems(ids: [noteA.id], to: .group(world.id))
        }

        let result = try await performer.perform(p)

        XCTAssertTrue(moved, "premise: the note moved between the settle and the read")
        let now = try item("The falls at night", in: store)
        XCTAssertNotEqual(now.path, noteA.path, "premise: it is somewhere else now")
        XCTAssertEqual(try body(of: now, in: root), "My own words.\n\n\n[[Act II fog]]\n",
                       "the writer's words, then the link — never the link alone")
        XCTAssertEqual(Set(result.writtenLinks), [a, b])
    }

    /// An accepted offer whose member's file is gone from where the manifest
    /// names it is refused with the one sentence, and writes no file there.
    func test_anOfferedLinkWhoseFileIsAbsentIsRefused_andNothingIsCreated() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        let urlA = root.appendingPathComponent(noteA.path ?? "")
        var p = plan(.region(r1), .paletteCard, store: store, model: model)
        p.linksAccepted = true
        var performer = PromotionPerformer(store: store, model: model)
        // After the precheck has read it: the file leaves as the pass reaches it.
        performer.destinationSettledForTesting = { id in
            guard id == noteA.id else { return }
            try? FileManager.default.removeItem(at: urlA)
        }

        do {
            _ = try await performer.perform(p)
            XCTFail("a member whose file is gone must be refused")
        } catch let failure as PromotionFailure {
            XCTAssertEqual(failure.errorDescription,
                           "“The falls at night” moved while the link was being written, so it wasn’t changed. Try again.")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: urlA.path),
                       "no file holding the link alone was made")
    }

    /// **A member whose file is already missing is refused by the precheck,
    /// before anything is made** (M6-PR-075): no new card, no mark, no
    /// contribution record — and the sentence does not say "moved… Try
    /// again", because a retry would meet the same.
    func test_anOfferedLinkWhoseFileIsAbsentBeforeThePromotionIsRefusedBeforeAnythingIsMade() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        try FileManager.default.removeItem(at: root.appendingPathComponent(noteA.path ?? ""))
        let idsBefore = TreeWalk.collectIds(in: store.manifest.research)
        var p = plan(.region(r1), .paletteCard, store: store, model: model)
        p.linksAccepted = true

        do {
            _ = try await PromotionPerformer(store: store, model: model).perform(p)
            XCTFail("a member with no file must be refused")
        } catch let failure as PromotionFailure {
            XCTAssertEqual(failure.errorDescription,
                           "“The falls at night” isn’t in the project’s files, so nothing was promoted.")
        }
        XCTAssertEqual(TreeWalk.collectIds(in: store.manifest.research), idsBefore, "no new artifact")
        XCTAssertNil(try XCTUnwrap(model.scene.region(r1)).promotedItemID, "the region is not marked")
        XCTAssertNil(store.paletteGroup(), "not even the palette group was made")
    }

    /// Lands `outside` on `item`'s file as the door is about to read it —
    /// after the performer's own read — `times` times.
    private func landOutside(_ outside: [String], on item: ResearchItem, root: URL,
                             _ store: ProjectStore) throws {
        let ds = try XCTUnwrap(store.documentStore)
        var left = outside
        ds.researchNoteDoor.willReadForTesting = { itemId in
            guard itemId == item.id, !left.isEmpty else { return }
            let text = left.removeFirst()
            let path = TreeWalk.find(id: item.id, in: store.manifest.research)?.path ?? item.path ?? ""
            try? Data(text.utf8).write(to: root.appendingPathComponent(path))
        }
    }

    /// The writer's words changed between the performer's read and the
    /// door's: the link is appended to what is there now, never to the bytes
    /// read before (which would version the change away).
    func test_aLinePromotionOverAChangeLandingAfterItsReadAppendsToTheChange() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        try writersOwnWords("My own words.\n", into: noteA, in: root)
        try landOutside(["My own words, and more from outside.\n"], on: noteA, root: root, store)

        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.line(l1), .wikiLink, store: store, model: model))

        XCTAssertEqual(try body(of: noteA, in: root),
                       "My own words, and more from outside.\n\n\n[[October's doctor]]\n")
    }

    /// Changed again after the second read: refused with the one sentence,
    /// and the second change is on disk untouched.
    func test_aLinePromotionWhoseNoteChangesTwiceIsRefused_andTheChangeStands() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        try writersOwnWords("My own words.\n", into: noteA, in: root)
        try landOutside(["Outside, once.\n", "Outside, twice.\n"], on: noteA, root: root, store)

        do {
            _ = try await PromotionPerformer(store: store, model: model)
                .perform(plan(.line(l1), .wikiLink, store: store, model: model))
            XCTFail("a note that changed twice must be refused")
        } catch let failure as PromotionFailure {
            XCTAssertEqual(failure.errorDescription,
                           "“The falls at night” moved while the link was being written, so it wasn’t changed. Try again.")
        }
        XCTAssertEqual(try body(of: noteA, in: root), "Outside, twice.\n")
    }

    /// The same for an accepted offer's link.
    func test_anOfferedLinkOverAChangeLandingAfterItsReadAppendsToTheChange() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        try writersOwnWords("My own words.\n", into: noteA, in: root)
        var p = plan(.region(r1), .paletteCard, store: store, model: model)
        p.linksAccepted = true
        try landOutside(["My own words, and more from outside.\n"], on: noteA, root: root, store)

        _ = try await PromotionPerformer(store: store, model: model).perform(p)

        XCTAssertEqual(try body(of: noteA, in: root),
                       "My own words, and more from outside.\n\n\n[[Act II fog]]\n")
    }

    /// Control: with nothing changing, the line's link is written once,
    /// exactly as before.
    func test_aLinePromotionWithNoChangeWritesOnce() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        try writersOwnWords("My own words.\n", into: noteA, in: root)
        let ds = try XCTUnwrap(store.documentStore)
        var writes: [String] = []
        ds.researchNoteDoor.wroteForTesting = { id, text in if id == noteA.id { writes.append(text) } }

        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.line(l1), .wikiLink, store: store, model: model))

        XCTAssertEqual(writes, ["My own words.\n\n\n[[October's doctor]]\n"])
        XCTAssertEqual(try body(of: noteA, in: root), "My own words.\n\n\n[[October's doctor]]\n")
    }

    // MARK: - The result reaches the writer

    /// **Every field of `PromotionResult` was built and discarded** at the only
    /// call site, while `writeOfferedLinks`'s doc comment said the count
    /// "reaches the writer". It reached nobody. This is the sentence that
    /// reaches them, driven off real results rather than hand-built ones.
    func test_theConfirmationNamesWhatWasProducedAndCountsTheLinksWritten() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        var p = plan(.region(r1), .paletteCard, store: store, model: model)
        p.linksAccepted = true
        let result = try await PromotionPerformer(store: store, model: model).perform(p)
        XCTAssertEqual(result.confirmation(for: p),
                       "Promoted to the palette card “Act II fog”. Linked 2 notes to it.")
        _ = root
    }

    /// The count is what was WRITTEN, not what was offered — the same rule
    /// `writtenLinks` already follows, now that a writer can read it.
    func test_theConfirmationCountsOnlyTheLinksThatWereActuallyWritten() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let noteA = try item("The falls at night", in: store)
        let urlA = root.appendingPathComponent(noteA.path ?? "")
        try (try String(contentsOf: urlA, encoding: .utf8) + "\n\n[[Act II fog]]\n")
            .write(to: urlA, atomically: true, encoding: .utf8)
        var p = plan(.region(r1), .paletteCard, store: store, model: model)
        p.linksAccepted = true
        XCTAssertEqual(p.offeredLinks.count, 2, "both were offered")

        let result = try await PromotionPerformer(store: store, model: model).perform(p)
        XCTAssertTrue(result.confirmation(for: p).hasSuffix("Linked 1 note to it."),
                      "found: \(result.confirmation(for: p))")
    }

    func test_aDeclinedOfferSaysNothingAboutLinks() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let p = plan(.region(r1), .paletteCard, store: store, model: model)
        let result = try await PromotionPerformer(store: store, model: model).perform(p)
        XCTAssertEqual(result.confirmation(for: p),
                       "Promoted to the palette card “Act II fog”.",
                       "\"linked 0 notes\" on a declined offer is noise")
        _ = root
    }

    /// **The line is the one that needed this most**: a wiki-link promotion sets
    /// no mark by design, so without a confirmation the sheet closed and nothing
    /// observable changed anywhere — no stripe, no navigation, and the link in a
    /// note the writer would have to go and find.
    func test_aLinePromotionConfirmsWhereTheLinkWent() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        try await promoteBothScraps(store, model)
        let p = plan(.line(l1), .wikiLink, store: store, model: model)
        let result = try await PromotionPerformer(store: store, model: model).perform(p)
        XCTAssertEqual(result.confirmation(for: p),
                       "Wrote the link into the note “The falls at night”.")
        _ = root
    }

    func test_anIntentPromotionConfirmsThatItWasAddedToTheIntent() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let p = plan(.scrap(a), .intentStatement, store: store, model: model)
        let result = try await PromotionPerformer(store: store, model: model).perform(p)
        XCTAssertEqual(result.confirmation(for: p),
                       "Added to the project's craft intent, at the end of what "
                       + "is already there.")
        _ = root
    }

    /// **The confirmation and the preview were two spellings, and this slice
    /// made them contradict.** `confirmation(for:)` said "Added to the project's
    /// craft intent." unconditionally — written while an intent was always the
    /// project's — and 1C-c2a taught `craftIntentDestination` to scope one to a
    /// Collection loose piece. So in a Collection the sheet said *"Story A"'s
    /// craft intent*, the writer committed, and the banner a second later named
    /// the project's, sending them to look in the wrong `research/`. The arm
    /// reads the plan's own resolved sentence now, so there is nothing left to
    /// drift.
    ///
    /// Driven off `Promotion`'s real destination rather than a hand-built
    /// string, or the test would pin the same two spellings it exists to
    /// collapse.
    func test_theIntentConfirmationIsThePlansOwnDestinationAndNotASecondSpelling() {
        for piece: PromotionPiece in [
            .none,
            .routed(id: "p", title: "Story A", route: .ownResearch),
            .routed(id: "c", title: "Chapter Three", route: .sharedPlusLink),
        ] {
            let destination = Promotion.craftIntentDestination(piece)
            let p = PromotionPlan(
                source: .scrap(a), producedKind: .intentStatement, title: "T",
                body: "Sodium light.", destinationDescription: destination,
                discards: [], offeredLinks: [], wikiLinkWrite: nil, mode: .new,
                paletteKind: .other, contributors: [], linkAlreadyPresent: false, pictures: [])
            let sentence = PromotionResult(createdItemID: "res-1", title: "Craft intent",
                                           writtenLinks: []).confirmation(for: p)
            XCTAssertEqual(sentence, "Added to \(destination).")
            XCTAssertTrue(sentence.contains(destination),
                          "the banner must not restate what the sheet resolved — "
                          + "found: \(sentence)")
        }
        XCTAssertTrue(
            Promotion.craftIntentDestination(
                .routed(id: "p", title: "Story A", route: .ownResearch))
                .contains("“Story A”"),
            "and the piece-scoped route really does name the piece, or the "
            + "contradiction this pins could not have happened")
    }

    // MARK: - Who is asked for a name

    /// `performCraftIntent` never reads `plan.title`, so `validate` must not
    /// demand one — the sheet stopped asking in the same edit, and a performer
    /// that still refused would make the sheet's Promote button write a failure
    /// alert instead of an intent.
    func test_anIntentPromotionWithNoTitleStillLands() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        var p = plan(.scrap(a), .intentStatement, store: store, model: model)
        p.title = ""
        _ = try await PromotionPerformer(store: store, model: model).perform(p)
        XCTAssertTrue(statementText(try intent(.project, in: store), in: root)
                        .contains("Sodium light on the spray."))
    }

    // MARK: - The scope is the source's own document (M1A, contract 2)

    /// **The defect's grave, on the promotion path.** `intentPiece` took the
    /// piece only where the routing was `.pieceFolder` — a collection loose
    /// piece — because the old lookup found an intent doc by the piece's
    /// research PATH PREFIX, which a novel chapter has none of. A statement is
    /// found by SCOPE, so a chapter's intent is the chapter's.
    ///
    /// Falsified by restoring that guard: the scope becomes `.project` and this
    /// dies on the unwrap.
    func test_aScrapPromotedOnANovelChapterLandsOnThatChaptersIntent() async throws {
        let (root, store) = try await makeNovelWithAChapter()
        let model = makeModel(at: root)
        model.withScene { $0.setBoundPiece("ch-1", for: a) }
        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.scrap(a), .intentStatement, store: store, model: model))

        let chapters = try intent(.document("ch-1"), in: store)
        XCTAssertTrue(statementText(chapters, in: root)
                        .contains("Sodium light on the spray."))
        XCTAssertNil(store.statement(kind: .intent, scope: .project),
                     "and the PROJECT's intent was not the one written to — that "
                     + "is the writer's chapter note in the book's statement")
        XCTAssertEqual(store.linkedResearchIds(forDocumentId: "ch-1"), [],
                       "the intent takes the SCOPE and never the link: linking a "
                       + "statement to a chapter misrepresents what it is")
    }

    /// The control that says the rule narrowed nothing away: a card with no
    /// piece association still lands on the project's intent, in the same
    /// project shape.
    func test_aScrapWithNoPieceStillLandsOnTheProjectsIntent() async throws {
        let (root, store) = try await makeNovelWithAChapter()
        let model = makeModel(at: root)
        _ = try await PromotionPerformer(store: store, model: model)
            .perform(plan(.scrap(a), .intentStatement, store: store, model: model))

        XCTAssertTrue(statementText(try intent(.project, in: store), in: root)
                        .contains("Sodium light on the spray."))
        XCTAssertNil(store.statement(kind: .intent, scope: .document("ch-1")))
    }

    /// The control: an EMPTY BODY is still refused for an intent, so dropping
    /// the title guard did not drop the whole arm.
    func test_anIntentPromotionWithNoBodyIsStillRefused() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let empty = PromotionPlan(
            source: .scrap(a), producedKind: .intentStatement, title: "T", body: "   ",
            destinationDescription: "the project's craft intent", discards: [],
            offeredLinks: [], wikiLinkWrite: nil, mode: .new,
            paletteKind: .other, contributors: [], linkAlreadyPresent: false, pictures: [])
        do {
            _ = try await PromotionPerformer(store: store, model: model).perform(empty)
            XCTFail("expected a refusal")
        } catch PromotionFailure.emptyBody(_) {
            XCTAssertTrue(store.manifest.research.isEmpty)
        }
        _ = root
    }

    func test_anEmptyTitleThrowsAndCreatesNothing() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let blank = PromotionPlan(
            source: .scrap(a), producedKind: .researchNote, title: "  ", body: "something",
            destinationDescription: "research/", discards: [], offeredLinks: [],
            wikiLinkWrite: nil, mode: .new, paletteKind: .other,
            contributors: [], linkAlreadyPresent: false, pictures: [])
        do {
            _ = try await PromotionPerformer(store: store, model: model).perform(blank)
            XCTFail("expected a refusal")
        } catch PromotionFailure.emptyTitle {
            XCTAssertTrue(store.manifest.research.isEmpty)
            XCTAssertNil(try XCTUnwrap(model.scene.node(a)).promotedItemID,
                     "and no mark either")
        }
        _ = root
    }

    func test_aPlanRefusedByTheSheetIsRefusedHereToo() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        let already = PromotionPlan(
            source: .line(l1), producedKind: .wikiLink, title: "T", body: "[[X]]",
            destinationDescription: "the note “T”", discards: [], offeredLinks: [],
            wikiLinkWrite: WikiLinkWrite(intoNode: a, intoItemID: "res-x",
                                         targetTitle: "X", linkText: "[[X]]"),
            mode: .new, paletteKind: .other, contributors: [], linkAlreadyPresent: true, pictures: [])
        do {
            _ = try await PromotionPerformer(store: store, model: model).perform(already)
            XCTFail("expected a refusal")
        } catch PromotionFailure.linkAlreadyPresent {}
        _ = root
    }

    /// **A line's link is never written outside a research root** (note
    /// versions plan 2, whole-branch C2): a synced manifest can list a
    /// `.document` Research item whose path is the manuscript or a `.maugham/`
    /// file, and `write(_:over:at:)`'s fallback used to raw-write anything
    /// the note door did not take. It now refuses, and the file is as it was.
    func test_aLinkIntoATextItemOutsideAResearchRootIsRefused_andNothingIsWritten() async throws {
        let (root, store) = try await makeProject()
        let model = makeModel(at: root)
        for (n, path) in ["manuscript/stray.md", ".maugham/stray.md"].enumerated() {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data("Not a note.\n".utf8).write(to: url)
            let stray = ResearchItem(id: "res-prom000\(n)", title: "Stray", type: .asset,
                                     kind: .document, path: path)
            store.manifest.research.append(stray)
            let linkPlan = PromotionPlan(
                source: .line(l1), producedKind: .wikiLink, title: "T", body: "[[X]]",
                destinationDescription: "the note “Stray”", discards: [], offeredLinks: [],
                wikiLinkWrite: WikiLinkWrite(intoNode: a, intoItemID: stray.id,
                                             targetTitle: "X", linkText: "[[X]]"),
                mode: .new, paletteKind: .other, contributors: [], linkAlreadyPresent: false, pictures: [])
            do {
                _ = try await PromotionPerformer(store: store, model: model).perform(linkPlan)
                XCTFail("\(path): expected a refusal")
            } catch PromotionFailure.artifactIsADifferentKind {}
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Not a note.\n", path)
        }
    }
}
