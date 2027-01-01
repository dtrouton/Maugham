import XCTest
import MaughamCore
@testable import Maugham

/// **Nothing is added to a Research group, or to a piece's research folder,
/// that a move or rename holds** (#150): the create is refused and told,
/// through `ProjectStore.refuseAddingToAHeldFolder`, before any file is made.
/// And, whatever gets past it, a move's or rename's manifest rewrite never
/// drops a row added to the live manifest while it waited.
///
/// Each test holds the verb open at `DocumentStore.relocateWillMove`, where
/// production waits (the mover's close and flush, before any file moves), and
/// acts from outside the verb's task.
@MainActor
final class ResearchCreateMidMoveTests: XCTestCase {
    private var url: URL!
    private var store: ProjectStore!
    private var documents: DocumentStore!
    private var source: URL!

    override func tearDown() async throws {
        documents?.relocateWillMove = nil
        await documents?.close()
        documents = nil
        store = nil
        try await super.tearDown()
    }

    private func open(collection: Bool) async throws {
        let parent = TestTemp.root.appendingPathComponent("mid-move-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        url = collection
            ? try await ProjectFactory.createCollectionProject(named: "Mid", in: parent)
            : try await ProjectFactory.createNovelProject(named: "Mid", in: parent)
        store = try await ProjectStore.load(from: url)
        documents = try await DocumentStore.open(url: url)
        store.documentStore = documents
        documents.projectStore = store
        source = parent.appendingPathComponent("Clipping.md")
        try Data("Clipped.".utf8).write(to: source)
    }

    @MainActor private final class HeldVerb {
        var gate: CheckedContinuation<Void, Never>?
        var task: Task<Void, Never>?
        var error: Error?
        func release() async {
            gate?.resume()
            gate = nil
            await task?.value
        }
    }

    /// `verb` started in its own task and held before its first file moves.
    private func hold(_ verb: @escaping @MainActor () async throws -> Void) async -> HeldVerb {
        let held = HeldVerb()
        await withCheckedContinuation { (atTheMove: CheckedContinuation<Void, Never>) in
            documents.relocateWillMove = { [weak documents] in
                documents?.relocateWillMove = nil
                await withCheckedContinuation { (gate: CheckedContinuation<Void, Never>) in
                    held.gate = gate
                    atTheMove.resume()
                }
            }
            held.task = Task { @MainActor in
                do { try await verb() } catch { held.error = error }
            }
        }
        return held
    }

    private static func refusal(_ title: String) -> String {
        "Couldn’t add to “\(title)”: it was being moved just then. Try again in a moment."
    }

    private func row(_ id: String) -> ResearchItem? { store.findResearchItem(id: id, in: store.manifest.research) }
    private var ids: [String] { TreeWalk.collectIds(in: store.manifest.research) }

    /// Every file and folder of the project's Research, shared and pieces'.
    private func disk() -> [String] {
        ["research", "pieces"].flatMap { root -> [String] in
            let folder = url.appendingPathComponent(root)
            return (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? [])
                .map { "\(root)/\($0)" }
        }.sorted()
    }

    private func assertRefused(_ name: String, naming title: String, file: StaticString = #filePath,
                               line: UInt = #line, _ create: () async throws -> Void) async {
        let rows = ids, files = disk()
        do {
            try await create()
            XCTFail("\(name) was not refused", file: file, line: line)
        } catch {
            XCTAssertEqual(error.localizedDescription, Self.refusal(title), name, file: file, line: line)
        }
        XCTAssertEqual(ids, rows, "\(name): no row", file: file, line: line)
        XCTAssertEqual(disk(), files, "\(name): no file", file: file, line: line)
    }

    /// Every row with a file is readable where the manifest says.
    private func assertEveryRowHasItsFile(file: StaticString = #filePath, line: UInt = #line) {
        for item in TreeWalk.collect(in: store.manifest.research, where: { $0.kind != .link }) {
            guard let path = item.path else { continue }
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path),
                          "“\(item.title)” is not at \(path)", file: file, line: line)
        }
    }

    // MARK: - Shared groups

    private struct Shared { let world, places, archive, maps, harbour, loose, trashed: ResearchItem }

    /// World ▸ (Maps, Places ▸ Harbour), Archive, a loose note, and a note
    /// deleted from Places.
    private func shared() async throws -> Shared {
        try await open(collection: false)
        let world = try await store.addResearchItem(parentId: nil, title: "World", kind: nil)
        let maps = try await store.addResearchTextNote(parentId: world.id, title: "Maps")
        let places = try await store.addResearchItem(parentId: world.id, title: "Places", kind: nil)
        let harbour = try await store.addResearchTextNote(parentId: places.id, title: "Harbour")
        let trashed = try await store.addResearchTextNote(parentId: places.id, title: "Quay")
        try await store.deleteResearchItem(id: trashed.id)
        let archive = try await store.addResearchItem(parentId: nil, title: "Archive", kind: nil)
        let loose = try await store.addResearchTextNote(parentId: nil, title: "Loose")
        return Shared(world: world, places: places, archive: archive, maps: maps, harbour: harbour,
                      loose: loose, trashed: trashed)
    }

    private func assertEveryCreatorIsRefused(in group: ResearchItem, child: ResearchItem, _ s: Shared) async throws {
        let store = store!, source = source!
        let title = group.title, id = group.id
        await assertRefused("New Note, add_note", naming: title) { _ = try await store.addResearchTextNote(parentId: id) }
        await assertRefused("New Table", naming: title) { _ = try await store.addResearchTable(parentId: id) }
        await assertRefused("Add File", naming: title) { _ = try await store.importResearchFiles([source], toParentId: id) }
        await assertRefused("a file", naming: title) { _ = try await store.addResearchAsset(parentId: id, fromURL: source) }
        await assertRefused("Add Link", naming: title) {
            _ = try await store.addResearchLink(parentId: id, title: "Tides", url: "https://example.com")
        }
        await assertRefused("New Group", naming: title) {
            _ = try await store.addResearchItem(parentId: id, title: "New", kind: nil)
        }
        await assertRefused("a notebook", naming: title) {
            _ = try await store.addResearchGroup(parentId: id, title: "Pages", role: .notebook)
        }
        await assertRefused("Duplicate", naming: title) { _ = try await store.duplicateResearchItem(id: child.id) }
        await assertRefused("a move in", naming: title) {
            _ = try await store.moveResearchItems(ids: [s.loose.id], to: .group(id))
        }
    }

    func test_aGroupBeingMoved_takesNothingNew_norDoesAGroupInsideIt() async throws {
        let s = try await shared()
        let held = await hold { [store] in
            _ = try await store!.moveResearchItems(ids: [s.world.id], to: .group(s.archive.id))
        }
        try await assertEveryCreatorIsRefused(in: s.world, child: s.maps, s)
        try await assertEveryCreatorIsRefused(in: s.places, child: s.harbour, s)
        // A restore goes back to the group it was deleted from.
        let entry = try XCTUnwrap(store.trashEntries.first { $0.displayTitle == "Quay" })
        await assertRefused("a restore", naming: "Places") { [store] in _ = try await store!.restoreTrashEntry(id: entry.id) }
        XCTAssertTrue(store.trashEntries.contains { $0.id == entry.id }, "the entry is still whole")

        // A kept earlier version goes back beside its note, whose folder is all
        // that says where: the folder is asked too.
        XCTAssertThrowsError(try store.refuseAddingToAHeldFolder(parentId: nil, folder: "research/world/places")) {
            XCTAssertEqual($0.localizedDescription, Self.refusal("World"))
        }
        XCTAssertNoThrow(try store.refuseAddingToAHeldFolder(parentId: nil, folder: "research/archive"))

        // Where nothing is held, a note is made as ever, and stays.
        let elsewhere = try await store.addResearchTextNote(parentId: s.archive.id, title: "Elsewhere")
        let top = try await store.addResearchTextNote(parentId: nil, title: "Top")

        await held.release()
        XCTAssertNil(held.error)
        XCTAssertNotNil(row(elsewhere.id))
        XCTAssertNotNil(row(top.id))
        XCTAssertEqual(row(s.harbour.id)?.path, "research/archive/world/places/harbour.md")
        assertEveryRowHasItsFile()

        let after = try await store.addResearchTextNote(parentId: s.places.id, title: "After")
        XCTAssertEqual(row(after.id)?.path, "research/archive/world/places/after.md")
        try await store.restoreTrashEntry(id: entry.id)
        XCTAssertNotNil(row(s.trashed.id))
        assertEveryRowHasItsFile()
    }

    func test_aGroupBeingRenamed_takesNothingNew_norDoesAGroupInsideIt() async throws {
        let s = try await shared()
        let held = await hold { [store] in _ = try await store!.updateResearchItem(id: s.world.id, title: "Realm") }
        try await assertEveryCreatorIsRefused(in: s.world, child: s.maps, s)
        try await assertEveryCreatorIsRefused(in: s.places, child: s.harbour, s)
        await held.release()
        XCTAssertNil(held.error)
        XCTAssertEqual(row(s.harbour.id)?.path, "research/realm/places/harbour.md")
        XCTAssertFalse(disk().contains("research/world"), "the old folder is not made again")
        assertEveryRowHasItsFile()
    }

    /// The rewrite's own half: a row that reached the live manifest mid-move,
    /// by whatever route, is kept and goes where its folder went; a change
    /// made to a moving row meanwhile is kept too.
    func test_aRowAddedToTheLiveManifestMidMove_isKept_whereItsFolderWent() async throws {
        for renames in [false, true] {
            let s = try await shared()
            let held = await hold { [store] in
                if renames { _ = try await store!.updateResearchItem(id: s.world.id, title: "Realm") }
                else { _ = try await store!.moveResearchItems(ids: [s.world.id], to: .group(s.archive.id)) }
            }
            let late = ResearchItem(id: "res-late", title: "Late", type: .asset, kind: .document,
                                    path: "research/world/places/late.md", addedAt: Date())
            try Data("Late.".utf8).write(to: url.appendingPathComponent(late.path!))
            store.appendResearchItem(late, to: s.places.id)
            store.mutateResearchItem(id: s.maps.id) { $0.caption = "Mid-move" }

            await held.release()
            XCTAssertNil(held.error)
            XCTAssertEqual(row(late.id)?.path, (renames ? "research/realm" : "research/archive/world") + "/places/late.md")
            XCTAssertEqual(row(s.maps.id)?.caption, "Mid-move")
            assertEveryRowHasItsFile()
            XCTAssertEqual(Set(ids).count, ids.count, "no row twice")
            await documents.close()
        }
    }

    // MARK: - A piece's research folder

    private func pieces() async throws -> (alpha: StructureItem, beta: StructureItem, gamma: StructureItem) {
        try await open(collection: true)
        return (try await store.addLoosePiece(title: "Alpha", format: .markdown),
                try await store.addLoosePiece(title: "Beta", format: .markdown),
                try await store.addLoosePiece(title: "Gamma", format: .markdown))
    }

    private func assertEveryPieceCreatorIsRefused(_ piece: StructureItem, loose: ResearchItem) async {
        let store = store!, source = source!
        let title = piece.title, id = piece.id
        await assertRefused("the first note", naming: title) {
            _ = try await store.createResearchNote(scope: .document(id), title: "First")
        }
        await assertRefused("a table", naming: title) { _ = try await store.createResearchTable(scope: .document(id)) }
        await assertRefused("a file", naming: title) {
            _ = try await store.createResearchAsset(scope: .document(id), fromURL: source)
        }
        await assertRefused("dropped files", naming: title) {
            _ = try await store.importPieceResearchFiles(pieceId: id, urls: [source])
        }
        await assertRefused("a link", naming: title) {
            _ = try await store.createResearchLink(scope: .document(id), title: "Tides", url: "https://example.com")
        }
        await assertRefused("a notebook", naming: title) {
            _ = try await store.findOrCreateResearchGroup(
                scope: .document(id), title: "Pages", role: .notebook, reusing: { _ in false })
        }
        await assertRefused("a move in", naming: title) {
            _ = try await store.moveResearchItems(ids: [loose.id], to: .piece(id))
        }
    }

    /// The piece has no Research yet, so no item of it is held: its folder is.
    func test_thePiecesFirstNote_whileThePieceIsRenamed_isRefused_andMakesNoOldFolder() async throws {
        let (alpha, beta, _) = try await pieces()
        let loose = try await store.addResearchTextNote(parentId: nil, title: "Loose")
        let held = await hold { [store] in try await store!.renamePiece(pieceId: alpha.id, newTitle: "Omega") }
        await assertEveryPieceCreatorIsRefused(alpha, loose: loose)
        let other = try await store.createResearchNote(scope: .document(beta.id), title: "Beside")

        await held.release()
        XCTAssertNil(held.error)
        XCTAssertFalse(disk().contains("pieces/01-alpha"), "the old folder is not made again")
        let first = try await store.createResearchNote(scope: .document(alpha.id), title: "First")
        XCTAssertEqual(row(first.id)?.path, "pieces/01-omega/research/first.md")
        XCTAssertNotNil(row(other.id))
        assertEveryRowHasItsFile()
    }

    /// A reorder holds every piece it renumbers, and Tidy does as a reorder.
    func test_thePiecesFirstNote_whileThePiecesAreRenumbered_isRefused() async throws {
        for tidies in [false, true] {
            let (alpha, beta, gamma) = try await pieces()
            let loose = try await store.addResearchTextNote(parentId: nil, title: "Loose")
            if tidies { try await store.deleteStructureItem(id: alpha.id) }
            let held = await hold { [store] in
                if tidies { try await store!.tidyAllFilenames() }
                else { try await store!.movePiece(pieceId: gamma.id, toIndex: 0) }
            }
            await assertEveryPieceCreatorIsRefused(beta, loose: loose)
            await held.release()
            XCTAssertNil(held.error)
            let first = try await store.createResearchNote(scope: .document(beta.id), title: "First")
            XCTAssertEqual(row(first.id)?.path, (tidies ? "pieces/01-beta" : "pieces/03-beta") + "/research/first.md")
            assertEveryRowHasItsFile()
            await documents.close()
        }
    }

    /// A group inside the piece's research, and a piece being promoted.
    func test_aGroupInAHeldPiece_andAPieceBeingPromoted_takeNothingNew() async throws {
        let (alpha, _, _) = try await pieces()
        let group = try await store.addPieceResearchGroup(pieceId: alpha.id, title: "Sources", role: nil)
        let loose = try await store.addResearchTextNote(parentId: nil, title: "Loose")
        let held = await hold { [store] in try await store!.renamePiece(pieceId: alpha.id, newTitle: "Omega") }
        await assertRefused("a note in the group", naming: "Sources") { [store] in
            _ = try await store!.addResearchTextNote(parentId: group.id)
        }
        await held.release()

        store.promotionInFlight = alpha.id
        let omega = try XCTUnwrap(store.manifest.structure.first { $0.id == alpha.id })
        await assertEveryPieceCreatorIsRefused(omega, loose: loose)
        await assertRefused("a note in the group", naming: "Sources") { [store] in
            _ = try await store!.addResearchTextNote(parentId: group.id)
        }
        store.promotionInFlight = nil
        _ = try await store.addResearchTextNote(parentId: group.id)
        assertEveryRowHasItsFile()
    }

    /// The inbox's promotion into that piece: refused, the capture still in
    /// the inbox, and trying again makes one note.
    func test_anInboxPromotionIntoAPieceBeingRenamed_isRefused_andTheCaptureStays() async throws {
        let (alpha, _, _) = try await pieces()
        let seed = JSONLAppendStore<InboxEntry>(fileURL: url.appendingPathComponent(".maugham/inbox/inbox.seed.jsonl"))
        try await seed.append(InboxEntry(id: "t1", createdAt: Date(timeIntervalSince1970: 100),
                                         deviceId: "phone", kind: .text, inlineText: "Kept."))
        let inbox = InboxStore(projectURL: url, deviceId: "mac")
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "t1" })

        let held = await hold { [store] in try await store!.renamePiece(pieceId: alpha.id, newTitle: "Omega") }
        await assertRefused("Promote", naming: "Alpha") { [store] in
            _ = try await inbox.promoteToResearch(entry, projectStore: store!, scope: .document(alpha.id))
        }
        XCTAssertTrue(inbox.entries.contains { $0.id == "t1" }, "the capture is still in the inbox")
        await held.release()

        let note = try await inbox.promoteToResearch(entry, projectStore: store, scope: .document(alpha.id))
        XCTAssertEqual(try String(contentsOf: url.appendingPathComponent(try XCTUnwrap(row(note.id)?.path)), encoding: .utf8), "Kept.")
        XCTAssertEqual(ids.count, 1)
    }

    // MARK: - The manuscript's rows

    /// A piece added or deleted while another is renumbered or renamed: the
    /// rewrite is of the live rows, by id, never a copy or an index from
    /// before the wait.
    func test_aPieceAddedOrDeletedMidMove_isNotUndone() async throws {
        let (alpha, beta, gamma) = try await pieces()
        var held = await hold { [store] in try await store!.movePiece(pieceId: gamma.id, toIndex: 0) }
        let delta = try await store.addLoosePiece(title: "Delta", format: .markdown)
        await held.release()
        XCTAssertNil(held.error)
        XCTAssertEqual(store.manifest.structure.map(\.id), [gamma.id, alpha.id, beta.id, delta.id])

        held = await hold { [store] in try await store!.renamePiece(pieceId: beta.id, newTitle: "Omega") }
        try await store.deleteStructureItem(id: gamma.id)
        await held.release()
        XCTAssertNil(held.error)
        XCTAssertEqual(store.manifest.structure.map(\.title), ["Alpha", "Omega", "Delta"])
        for path in store.manifest.structure.compactMap(\.path) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path), path)
        }
    }

    func test_aChapterAddedWhileTheFilesAreTidied_isKept() async throws {
        try await open(collection: false)
        let two = try await store.addStructureItem(parentId: nil, title: "Two", kind: .document(.markdown))
        let three = try await store.addStructureItem(parentId: nil, title: "Three", kind: .document(.markdown))
        try await store.deleteStructureItem(id: two.id)
        let held = await hold { [store] in try await store!.tidyAllFilenames() }
        let four = try await store.addStructureItem(parentId: nil, title: "Four", kind: .document(.markdown))
        await held.release()
        XCTAssertNil(held.error)
        XCTAssertEqual(store.findItem(id: three.id, in: store.manifest.structure)?.path, "manuscript/02-three.md")
        let kept = try XCTUnwrap(store.findItem(id: four.id, in: store.manifest.structure)?.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent(kept).path), kept)
    }
}
