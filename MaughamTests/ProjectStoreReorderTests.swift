import XCTest
import MaughamCore
@testable import Maugham

@MainActor
final class ProjectStoreReorderTests: XCTestCase {
    var temp: TempDirectory!

    override func setUp() async throws {
        try await super.setUp()
        temp = try TempDirectory()
    }

    override func tearDown() async throws {
        temp = nil
        try await super.tearDown()
    }

    /// Helper: create a Novel with N chapters at root. Novel comes with
    /// Chapter 1; additional chapters appended via addStructureItem.
    private func makeNovel(chapters: Int) async throws
        -> (URL, ProjectStore, DocumentStore)
    {
        let url = try await ProjectFactory.createNovelProject(
            named: "Reorder", in: temp.url)
        let store = try await ProjectStore.load(from: url)
        let ds = try await DocumentStore.open(url: url)
        store.documentStore = ds
        if chapters >= 2 {
            for i in 2...chapters {
                _ = try await store.addStructureItem(
                    parentId: nil,
                    title: "Chapter \(i)",
                    kind: .document(.markdown))
            }
        }
        return (url, store, ds)
    }

    func test_moveSiblings_swapAdjacent() async throws {
        let (url, store, ds) = try await makeNovel(chapters: 3)
        let chapterIds = store.manifest.structure.map(\.id)

        // Move chapter 1 to position 1 (between chapter 1 and 2 -> swap with 2)
        try await store.moveStructureItem(
            id: chapterIds[0], toParentId: nil, atIndex: 1)

        let newOrder = store.manifest.structure.map(\.id)
        XCTAssertEqual(newOrder, [chapterIds[1], chapterIds[0], chapterIds[2]])

        XCTAssertTrue(store.manifest.structure[0].path?.contains("/01-") ?? false)
        XCTAssertTrue(store.manifest.structure[1].path?.contains("/02-") ?? false)
        XCTAssertTrue(store.manifest.structure[2].path?.contains("/03-") ?? false)

        for item in store.manifest.structure {
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: url.appendingPathComponent(item.path!).path))
        }
        await ds.close()
    }

    func test_moveDocument_intoGroup() async throws {
        let (url, store, ds) = try await makeNovel(chapters: 2)
        let group = try await store.addStructureItem(
            parentId: nil, title: "Act One", kind: .group)
        let chapter1Id = store.manifest.structure[0].id

        try await store.moveStructureItem(
            id: chapter1Id, toParentId: group.id, atIndex: 0)

        XCTAssertFalse(store.manifest.structure
            .contains { $0.id == chapter1Id })
        let updatedGroup = store.manifest.structure
            .first(where: { $0.id == group.id })!
        XCTAssertEqual(updatedGroup.children?.first?.id, chapter1Id)
        let movedItem = updatedGroup.children!.first!
        XCTAssertTrue(movedItem.path!.contains("act-one/"))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(movedItem.path!).path))
        await ds.close()
    }

    func test_moveGroup_intoAnotherGroup() async throws {
        let (url, store, ds) = try await makeNovel(chapters: 1)
        let act1 = try await store.addStructureItem(
            parentId: nil, title: "Act One", kind: .group)
        let act2 = try await store.addStructureItem(
            parentId: nil, title: "Act Two", kind: .group)
        let chapInAct2 = try await store.addStructureItem(
            parentId: act2.id, title: "Inner",
            kind: .document(.markdown))

        try await store.moveStructureItem(
            id: act2.id, toParentId: act1.id, atIndex: 0)

        let updatedAct1 = store.manifest.structure
            .first(where: { $0.id == act1.id })!
        let movedAct2 = updatedAct1.children?.first(where: { $0.id == act2.id })
        XCTAssertNotNil(movedAct2)
        XCTAssertTrue(movedAct2!.path!.contains("act-one"))
        let updatedChap = movedAct2!.children!
            .first(where: { $0.id == chapInAct2.id })!
        XCTAssertTrue(updatedChap.path!.contains("act-one"))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(updatedChap.path!).path))
        await ds.close()
    }

    func test_moveItemIntoOwnDescendant_throws() async throws {
        let (url, store, ds) = try await makeNovel(chapters: 1)
        _ = url
        let outerGroup = try await store.addStructureItem(
            parentId: nil, title: "Outer", kind: .group)
        let innerGroup = try await store.addStructureItem(
            parentId: outerGroup.id, title: "Inner", kind: .group)

        do {
            try await store.moveStructureItem(
                id: outerGroup.id, toParentId: innerGroup.id, atIndex: 0)
            XCTFail("expected throw")
        } catch ProjectStoreError.cycle {
            // ok
        }
        await ds.close()
    }

    func test_moveSameParent_atSameIndex_isNoOp() async throws {
        let (url, store, ds) = try await makeNovel(chapters: 3)
        _ = url
        let manifestBefore = store.manifest

        try await store.moveStructureItem(
            id: store.manifest.structure[0].id,
            toParentId: nil, atIndex: 0)

        XCTAssertEqual(
            store.manifest.structure.map(\.id),
            manifestBefore.structure.map(\.id))
        await ds.close()
    }

    // MARK: - What changed while the files were moving

    /// A reorder waits while its files move, and the structure can change in
    /// that wait: an import adds a chapter, a chapter is given research or
    /// trashed. The reorder puts the rows that are there NOW in its order.
    /// Disable experiment: write back the rows read before the wait, and the
    /// added chapter is gone from the book with its file still on disk.
    func test_aChapterAddedWhileAReorderWaitsStays() async throws {
        let (url, store, ds) = try await makeNovel(chapters: 3)
        let ids = store.manifest.structure.map(\.id)
        var added: StructureItem?
        ds.relocateWillMove = { [weak store] in
            added = try? await store?.addStructureItem(
                parentId: nil, title: "Meanwhile", kind: .document(.markdown))
        }

        try await store.moveStructureItem(id: ids[2], toParentId: nil, atIndex: 0)
        ds.relocateWillMove = nil

        let meanwhile = try XCTUnwrap(added, "premise: a chapter was added in the wait")
        XCTAssertEqual(store.manifest.structure.map(\.id), [ids[2], ids[0], ids[1], meanwhile.id])
        try await assertSavedAndOnDisk(store, url)
        await ds.close()
    }

    /// The same for a chapter added to the group another is being moved into,
    /// and for what changed on the moved chapter itself.
    func test_aMoveIntoAGroupKeepsWhatWasAddedThereMeanwhile() async throws {
        let (url, store, ds) = try await makeNovel(chapters: 2)
        let group = try await store.addStructureItem(parentId: nil, title: "Act One", kind: .group)
        let resident = try await store.addStructureItem(
            parentId: group.id, title: "Resident", kind: .document(.markdown))
        let moving = store.manifest.structure[0].id
        var added: StructureItem?
        ds.relocateWillMove = { [weak store] in
            added = try? await store?.addStructureItem(
                parentId: group.id, title: "Meanwhile", kind: .document(.markdown))
            try? await store?.linkResearch(researchId: "r-1", toDocumentId: moving)
        }

        try await store.moveStructureItem(id: moving, toParentId: group.id, atIndex: 0)
        ds.relocateWillMove = nil

        let meanwhile = try XCTUnwrap(added, "premise: a chapter was added in the wait")
        let rows = store.childrenOf(parentId: group.id)
        XCTAssertEqual(rows.map(\.id), [moving, resident.id, meanwhile.id])
        XCTAssertEqual(rows.first?.linkedResearchIds, ["r-1"], "a link made meanwhile stays")
        XCTAssertEqual(store.manifest.structure.filter { $0.id == moving }.count, 0, "and it is in one place")
        try await assertSavedAndOnDisk(store, url)
        await ds.close()
    }

    /// A chapter added inside a group whose folder is being renumbered: its
    /// file moves with the folder, and its row follows.
    func test_aChapterAddedInsideAMovingGroupStays() async throws {
        let (url, store, ds) = try await makeNovel(chapters: 2)
        let group = try await store.addStructureItem(parentId: nil, title: "Act One", kind: .group)
        var added: StructureItem?
        ds.relocateWillMove = { [weak store] in
            added = try? await store?.addStructureItem(
                parentId: group.id, title: "Meanwhile", kind: .document(.markdown))
        }

        try await store.moveStructureItem(id: group.id, toParentId: nil, atIndex: 0)
        ds.relocateWillMove = nil

        let meanwhile = try XCTUnwrap(added, "premise: a chapter was added in the wait")
        XCTAssertEqual(store.manifest.structure.first?.children?.map(\.id), [meanwhile.id])
        try await assertSavedAndOnDisk(store, url)
        await ds.close()
    }

    /// A group the reorder leaves alone is renamed in the wait and given a
    /// chapter: both keep the paths the rename gave them. Disable experiment:
    /// give every row in the list a path, not only the ones whose files move,
    /// and the group and its chapter name a folder that is gone.
    func test_aGroupRenamedWhileAReorderWaitsKeepsItsNewPath() async throws {
        let (url, store, ds) = try await makeNovel(chapters: 3)
        let group = try await store.addStructureItem(parentId: nil, title: "Act One", kind: .group)
        let ids = store.manifest.structure.map(\.id)
        var added: StructureItem?
        ds.relocateWillMove = { [weak ds, weak store] in
            ds?.relocateWillMove = nil   // the rename goes through the mover too
            _ = try? await store?.renameStructureItem(id: group.id, newTitle: "Finale")
            added = try? await store?.addStructureItem(
                parentId: group.id, title: "Meanwhile", kind: .document(.markdown))
        }

        try await store.moveStructureItem(id: ids[2], toParentId: nil, atIndex: 1)

        let meanwhile = try XCTUnwrap(added, "premise: the group was renamed and given a chapter in the wait")
        XCTAssertEqual(store.manifest.structure.map(\.id), [ids[0], ids[2], ids[1], group.id])
        let row = try XCTUnwrap(store.manifest.structure.last)
        XCTAssertEqual(row.title, "Finale")
        XCTAssertEqual(row.path, "manuscript/04-finale")
        XCTAssertEqual(row.children?.map(\.id), [meanwhile.id])
        XCTAssertEqual(row.children?.first?.path, meanwhile.path)
        try await assertSavedAndOnDisk(store, url)
        await ds.close()
    }

    /// A chapter trashed in the wait, one whose own file the reorder leaves
    /// alone, is not put back in the list.
    func test_aChapterTrashedWhileAReorderWaitsStaysOut() async throws {
        let (url, store, ds) = try await makeNovel(chapters: 4)
        let ids = store.manifest.structure.map(\.id)
        ds.relocateWillMove = { [weak store] in
            try? await store?.deleteStructureItem(id: ids[3])
        }

        try await store.moveStructureItem(id: ids[2], toParentId: nil, atIndex: 1)
        ds.relocateWillMove = nil

        XCTAssertEqual(store.manifest.structure.map(\.id), [ids[0], ids[2], ids[1]])
        try await assertSavedAndOnDisk(store, url)
        await ds.close()
    }

    /// Every row names a file or folder that is there, and the manifest on disk
    /// holds the window's rows: their paths and what is in each, not only ids.
    private func assertSavedAndOnDisk(
        _ store: ProjectStore, _ url: URL, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for id in TreeWalk.collectIds(in: store.manifest.structure) {
            let path = try XCTUnwrap(
                TreeWalk.find(id: id, in: store.manifest.structure)?.path, file: file, line: line)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path),
                          "no file at \(path)", file: file, line: line)
        }
        let saved = try await ProjectStore.load(from: url)
        XCTAssertEqual(saved.manifest.structure, store.manifest.structure, file: file, line: line)
    }
}
