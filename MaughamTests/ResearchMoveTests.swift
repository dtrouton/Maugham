import XCTest
import MaughamCore
@testable import Maugham

@MainActor
final class ResearchMoveTests: XCTestCase {
    var temp: TempDirectory!

    override func setUp() async throws {
        try await super.setUp()
        temp = try TempDirectory()
    }

    override func tearDown() async throws {
        temp = nil
        try await super.tearDown()
    }

    /// Collection with one loose piece and a wired DocumentStore
    /// (ResearchScopeTests + RenameResearchItemTests patterns combined).
    private func makeCollection() async throws
        -> (URL, ProjectStore, DocumentStore, StructureItem) {
        let url = try await ProjectFactory.createCollectionProject(
            named: "MoveTest", in: temp.url)
        let store = try await ProjectStore.load(from: url)
        let ds = try await DocumentStore.open(url: url)
        store.documentStore = ds
        ds.projectStore = store   // both ways, as ProjectSession.open: the note door finds notes through it
        let piece = try await store.addLoosePiece(title: "Story A", format: .markdown)
        return (url, store, ds, piece)
    }

    private func item(_ store: ProjectStore, _ id: String) -> ResearchItem? {
        TreeWalk.find(id: id, in: store.manifest.research)
    }

    // MARK: shared → piece

    func test_sharedNote_toPiece_movesFileAndRewritesPath() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")

        try await store.moveResearchItems(ids: [note.id], to: .piece(piece.id))

        let moved = try XCTUnwrap(item(store, note.id))
        let prefix = try XCTUnwrap(ProjectStore.pieceResearchPrefix(for: piece))
        XCTAssertTrue(moved.path!.hasPrefix(prefix), "got \(moved.path!)")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(moved.path!).path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: url.appendingPathComponent("research/sarah.md").path))
        // Now derived as the piece's research
        XCTAssertTrue(store.derivedResearchItems(forDocumentId: piece.id)
            .contains(where: { $0.id == note.id }))
        await ds.close()
    }

    // MARK: piece → shared

    func test_pieceNote_toSharedRoot_movesFileOut() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let note = try await store.createResearchNote(
            scope: .document(piece.id), title: "Clock Tower")

        try await store.moveResearchItems(ids: [note.id], to: .sharedRoot)

        let moved = try XCTUnwrap(item(store, note.id))
        XCTAssertEqual(moved.path, "research/clock-tower.md")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent("research/clock-tower.md").path))
        XCTAssertTrue(store.derivedResearchItems(forDocumentId: piece.id).isEmpty)
        await ds.close()
    }

    // MARK: into a group

    func test_move_intoGroup_landsAsChild() async throws {
        let (url, store, ds, _) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "World", kind: nil)
        let note = try await store.addResearchTextNote(parentId: nil, title: "Maps")

        try await store.moveResearchItems(ids: [note.id], to: .group(group.id))

        let g = try XCTUnwrap(item(store, group.id))
        XCTAssertTrue((g.children ?? []).contains(where: { $0.id == note.id }))
        let moved = try XCTUnwrap(item(store, note.id))
        XCTAssertEqual(moved.path, "\(g.path!)/maps.md")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(moved.path!).path))
        await ds.close()
    }

    // MARK: group with descendants across scope

    func test_group_toPiece_movesFolderAndRewritesDescendants() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "Setting", kind: nil)
        let child = try await store.addResearchTextNote(
            parentId: group.id, title: "Harbor")

        try await store.moveResearchItems(ids: [group.id], to: .piece(piece.id))

        let prefix = try XCTUnwrap(ProjectStore.pieceResearchPrefix(for: piece))
        let movedGroup = try XCTUnwrap(item(store, group.id))
        let movedChild = try XCTUnwrap(item(store, child.id))
        XCTAssertTrue(movedGroup.path!.hasPrefix(prefix))
        XCTAssertTrue(movedChild.path!.hasPrefix(movedGroup.path! + "/"))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(movedChild.path!).path))
        await ds.close()
    }

    // MARK: link items are manifest-only

    func test_linkItem_moves_manifestOnly() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let link = try await store.addResearchLink(
            parentId: nil, title: "Ref", url: "https://example.com")

        try await store.moveResearchItems(ids: [link.id], to: .piece(piece.id))

        let moved = try XCTUnwrap(item(store, link.id))
        let prefix = try XCTUnwrap(ProjectStore.pieceResearchPrefix(for: piece))
        XCTAssertTrue(moved.path!.hasPrefix(prefix))
        XCTAssertEqual(moved.url, "https://example.com")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(moved.path!).path),
            "synthetic .link path must not create a file")
        await ds.close()
    }

    // MARK: batch + collapsing + validation

    func test_batch_oneBadId_movesNothing() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Keep")

        await XCTAssertThrowsErrorAsync(
            try await store.moveResearchItems(
                ids: [note.id, "res-nope"], to: .piece(piece.id)))

        let kept = try XCTUnwrap(item(store, note.id))
        XCTAssertEqual(kept.path, "research/keep.md")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent("research/keep.md").path))
        await ds.close()
    }

    func test_selectedDescendant_collapsesIntoSelectedGroup() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "Cluster", kind: nil)
        let child = try await store.addResearchTextNote(
            parentId: group.id, title: "Inside")

        // Selecting both must not double-move (RenamePlan would reject the
        // ancestor overlap); the group's move carries the child.
        try await store.moveResearchItems(
            ids: [group.id, child.id], to: .piece(piece.id))

        let movedChild = try XCTUnwrap(item(store, child.id))
        XCTAssertTrue(movedChild.path!.hasPrefix("pieces/"))
        await ds.close()
    }

    func test_groupIntoOwnDescendant_throwsCycle() async throws {
        let (_, store, ds, _) = try await makeCollection()
        let outer = try await store.addResearchItem(parentId: nil, title: "Outer", kind: nil)
        let inner = try await store.addResearchItem(parentId: outer.id, title: "Inner", kind: nil)

        await XCTAssertThrowsErrorAsync(
            try await store.moveResearchItems(ids: [outer.id], to: .group(inner.id))) { error in
            XCTAssertEqual(error as? ProjectStoreError, .cycle)
        }
        await ds.close()
    }

    func test_targetNonGroup_throwsParentNotFound() async throws {
        let (_, store, ds, _) = try await makeCollection()
        let a = try await store.addResearchTextNote(parentId: nil, title: "A")
        let b = try await store.addResearchTextNote(parentId: nil, title: "B")

        await XCTAssertThrowsErrorAsync(
            try await store.moveResearchItems(ids: [a.id], to: .group(b.id)))
        await ds.close()
    }

    // MARK: role guard

    func test_roleItem_crossScope_refuses() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        // Create the palette group via the convention, then stamp its role
        // the way healRole does. `addResearchItemUnchecked` (not the guarded
        // public `addResearchItem`, which now refuses this exact title/path)
        // is how the palette convention is synthesized directly here.
        let group = try await store.addResearchItemUnchecked(
            parentId: nil, title: PaletteConvention.groupTitle, kind: nil)
        store.mutateResearchItem(id: group.id) { $0.role = .paletteGroup }

        await XCTAssertThrowsErrorAsync(
            try await store.moveResearchItems(ids: [group.id], to: .piece(piece.id)))
        let kept = try XCTUnwrap(item(store, group.id))
        XCTAssertFalse(kept.path!.hasPrefix("pieces/"))
        await ds.close()
    }

    // MARK: role guard — palette-group nesting (final-review C1)

    /// A same-scope `.middle`-drop of the role-stamped palette group onto
    /// another shared group would route through `.group(...)` (scope nil==nil,
    /// so the cross-scope guard passes) and NEST it. But `PaletteLookup`
    /// scans only the TOP level of `research`, so a nested palette group goes
    /// invisible and the next `ensurePaletteGroup` mints a duplicate. The
    /// nesting refusal moves nothing.
    func test_paletteGroup_nestIntoSharedGroup_refusesAndMovesNothing() async throws {
        let (_, store, ds, _) = try await makeCollection()
        let host = try await store.addResearchItem(
            parentId: nil, title: "Shared Group", kind: nil)
        // `addResearchItemUnchecked` (not the guarded public `addResearchItem`,
        // which now refuses this exact title/path) is how the palette
        // convention is synthesized directly for this role-guard test.
        let palette = try await store.addResearchItemUnchecked(
            parentId: nil, title: PaletteConvention.groupTitle, kind: nil)
        store.mutateResearchItem(id: palette.id) { $0.role = .paletteGroup }

        await XCTAssertThrowsErrorAsync(
            try await store.moveResearchItems(ids: [palette.id], to: .group(host.id)))

        // Moved nothing: palette stays top-level, host gained no child.
        XCTAssertTrue(store.manifest.research.contains { $0.id == palette.id },
            "palette group stays at top level")
        XCTAssertFalse((item(store, host.id)?.children ?? []).contains { $0.id == palette.id })
        // Top-level lookup still resolves it.
        XCTAssertEqual(
            PaletteLookup.paletteGroup(in: store.manifest.research)?.id, palette.id)
        await ds.close()
    }

    /// The nesting refusal must not block a legitimate same-scope TOP-LEVEL
    /// reorder of the palette group (destination is `.sharedRoot`, parentId nil).
    func test_paletteGroup_topLevelReorder_stillWorks() async throws {
        let (_, store, ds, _) = try await makeCollection()
        _ = try await store.addResearchTextNote(parentId: nil, title: "First")
        // `addResearchItemUnchecked` (not the guarded public `addResearchItem`,
        // which now refuses this exact title/path) is how the palette
        // convention is synthesized directly for this role-guard test.
        let palette = try await store.addResearchItemUnchecked(
            parentId: nil, title: PaletteConvention.groupTitle, kind: nil)
        store.mutateResearchItem(id: palette.id) { $0.role = .paletteGroup }

        try await store.moveResearchItems(ids: [palette.id], to: .sharedRoot, atIndex: 0)

        XCTAssertEqual(store.manifest.research.first?.id, palette.id,
            "palette group reordered to the top of shared research")
        await ds.close()
    }

    // MARK: link cleanup — pathless nested link, containment-only, severs on move-out

    /// A link minted by `addResearchLink` carries `path: nil`. Minted directly
    /// inside a piece-scoped group it is a containment-only association (no
    /// manual link record on the piece). Moving it out alone must NOT create an
    /// auto-link — scope moves never touch `linkedResearchIds`, so a
    /// containment-only association simply severs on move-out.
    func test_pathlessLinkNestedInPieceGroup_movedToShared_noAutoLink() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "Cluster", kind: nil)
        try await store.moveResearchItems(ids: [group.id], to: .piece(piece.id))
        // Pathless link minted directly inside the now-piece-scoped group.
        let link = try await store.addResearchLink(
            parentId: group.id, title: "Ref", url: "https://example.com")
        XCTAssertNil(item(store, link.id)?.path, "sanity: nested link path is nil")

        try await store.moveResearchItems(ids: [link.id], to: .sharedRoot)

        XCTAssertFalse(store.linkedResearchIds(forDocumentId: piece.id).contains(link.id),
            "containment-only association severs on move-out — no auto-link")
        await ds.close()
    }

    // MARK: ProjectStoreError renders (final-review I1)

    func test_projectStoreError_localizedDescription_rendersPayload() {
        XCTAssertEqual(
            ProjectStoreError.fileSystemError("boom").localizedDescription, "boom")
        XCTAssertFalse(
            ProjectStoreError.parentNotFound("res-x").localizedDescription
                .contains("ProjectStoreError error"),
            "parentNotFound must render human text, not the Foundation fallback")
    }

    // MARK: single same-parent reorder index (final-review I2)

    /// `ResearchView`'s single-item same-parent drop feeds `moveResearchItem`
    /// a POST-removal index (via `postRemovalInsertionIndex`), matching the
    /// store's remove-then-insert. [A,B,C] drag A below B → [B,A,C], NOT the
    /// pre-removal-index [B,C,A]. Store-level pin of the composed math (the
    /// view logic itself isn't directly testable).
    func test_singleSameParentReorder_dragBelowNext_landsBetween() async throws {
        let (_, store, ds, _) = try await makeCollection()
        let a = try await store.addResearchTextNote(parentId: nil, title: "A")
        let b = try await store.addResearchTextNote(parentId: nil, title: "B")
        let c = try await store.addResearchTextNote(parentId: nil, title: "C")

        let atIndex = ResearchSelectionSync.postRemovalInsertionIndex(
            targetId: b.id, position: .bottom,
            movingIds: [a.id], siblings: store.manifest.research)
        try await store.moveResearchItem(
            id: a.id, toParentId: nil, atIndex: atIndex ?? 0)

        XCTAssertEqual(store.manifest.research.map(\.id), [b.id, a.id, c.id])
        await ds.close()
    }

    // MARK: arrival name collision

    func test_nameCollisionOnArrival_dedupes() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        _ = try await store.createResearchNote(
            scope: .document(piece.id), title: "Sarah")
        let sharedNote = try await store.addResearchTextNote(parentId: nil, title: "Sarah")

        try await store.moveResearchItems(ids: [sharedNote.id], to: .piece(piece.id))

        let moved = try XCTUnwrap(item(store, sharedNote.id))
        XCTAssertTrue(moved.path!.hasSuffix("sarah-2.md"), "got \(moved.path!)")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(moved.path!).path))
        await ds.close()
    }

    // MARK: existing single-item mover — _assets orphan regression

    /// Latent bug: the old cross-group branch built a one-step RenamePlan and
    /// left the note's sibling <slug>_assets/ folder behind. Pin the fix.
    func test_crossGroupMove_carriesAssetsFolder() async throws {
        let (url, store, ds, _) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "World", kind: nil)
        let note = try await store.addResearchTextNote(parentId: nil, title: "Harbor")
        // Simulate an image note: create the sibling assets folder on disk.
        let assetsURL = url.appendingPathComponent("research/harbor_assets")
        try FileManager.default.createDirectory(
            at: assetsURL, withIntermediateDirectories: true)
        try Data([0xFF]).write(to: assetsURL.appendingPathComponent("img.png"))

        try await store.moveResearchItem(
            id: note.id, toParentId: group.id, atIndex: 0)

        let groupPath = try XCTUnwrap(item(store, group.id)?.path)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent("\(groupPath)/harbor_assets/img.png").path),
            "assets folder must travel with the note")
        XCTAssertFalse(FileManager.default.fileExists(atPath: assetsURL.path),
            "old assets folder must be gone")
        await ds.close()
    }

    func test_sameParentReorder_stillManifestOnly() async throws {
        let (_, store, ds, _) = try await makeCollection()
        let a = try await store.addResearchTextNote(parentId: nil, title: "A")
        let b = try await store.addResearchTextNote(parentId: nil, title: "B")

        try await store.moveResearchItem(id: b.id, toParentId: nil, atIndex: 0)

        let topIds = store.manifest.research.map(\.id)
        XCTAssertEqual(topIds.firstIndex(of: b.id)! < topIds.firstIndex(of: a.id)!, true)
        XCTAssertEqual(item(store, a.id)?.path, "research/a.md")
        XCTAssertEqual(item(store, b.id)?.path, "research/b.md")
        await ds.close()
    }

    /// Regression (2026-07 multiselect drag): the batch mover removes all
    /// moving items BEFORE inserting at `destIndex`, so a drop index computed
    /// against the pre-removal sibling list drifts. [A,B,C,D,E], drag {A,B}
    /// below D: the view computes the index via
    /// `ResearchSelectionSync.postRemovalInsertionIndex` (post-removal list
    /// [C,D,E] → 2) and the result must be [C,D,A,B,E] — not the pre-fix
    /// [C,D,E,A,B].
    func test_moveBatch_earlierItemsPastLaterTarget_exactOrder() async throws {
        let (_, store, ds, _) = try await makeCollection()
        var ids: [String] = []
        for title in ["A", "B", "C", "D", "E"] {
            ids.append(try await store.addResearchTextNote(
                parentId: nil, title: title).id)
        }
        let (a, b, c, d, e) = (ids[0], ids[1], ids[2], ids[3], ids[4])

        let atIndex = ResearchSelectionSync.postRemovalInsertionIndex(
            targetId: d, position: .bottom,
            movingIds: [a, b], siblings: store.manifest.research)
        try await store.moveResearchItems(
            ids: [a, b], to: .sharedRoot, atIndex: atIndex)

        let order = store.manifest.research.map(\.id).filter { ids.contains($0) }
        XCTAssertEqual(order, [c, d, a, b, e])
        await ds.close()
    }

    // MARK: link semantics — scope moves never touch linkedResearchIds
    //
    // New contract (user feedback 2026-07-17): because we now auto-associate on
    // move-in (containment) and creation-in-a-piece, scope moves leave
    // `linkedResearchIds` entirely untouched. A manual link goes DORMANT while
    // contained (the data model tracks it regardless of whether a UI surfaces
    // the split — `linkableResearchItems` excludes contained items from the
    // picker) and RESURFACES on move-out. A containment-only association
    // severs on move-out — no auto-link is minted.

    func test_moveIntoPiece_keepsDormantManualLink() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")
        try await store.linkResearch(researchId: note.id, toDocumentId: piece.id)

        try await store.moveResearchItems(ids: [note.id], to: .piece(piece.id))

        XCTAssertTrue(store.linkedResearchIds(forDocumentId: piece.id).contains(note.id),
            "manual link is never deleted — it stays dormant while contained")
        // Now contained: the UI hides the dormant link because it's derived.
        XCTAssertTrue(store.derivedResearchItems(forDocumentId: piece.id)
            .contains(where: { $0.id == note.id }),
            "the note is derived (contained), so the Linked section hides it")
        await ds.close()
    }

    func test_moveOutOfPiece_containmentOnly_severs() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        let note = try await store.createResearchNote(
            scope: .document(piece.id), title: "Clock Tower")

        try await store.moveResearchItems(ids: [note.id], to: .sharedRoot)

        XCTAssertFalse(store.linkedResearchIds(forDocumentId: piece.id).contains(note.id),
            "containment-only association severs on move-out — no auto-link")
        await ds.close()
    }

    func test_manualLink_roundTrip_resurfaces() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        // Manual link created while the note lives in shared research.
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")
        try await store.linkResearch(researchId: note.id, toDocumentId: piece.id)

        try await store.moveResearchItems(ids: [note.id], to: .piece(piece.id))
        try await store.moveResearchItems(ids: [note.id], to: .sharedRoot)

        XCTAssertTrue(store.linkedResearchIds(forDocumentId: piece.id).contains(note.id),
            "the hand-added link survived the round trip and resurfaces on move-out")
        await ds.close()
    }

    func test_groupOutOfPiece_noAutoLinks() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "Cluster", kind: nil)
        let child = try await store.addResearchTextNote(parentId: group.id, title: "Inside")
        try await store.moveResearchItems(ids: [group.id], to: .piece(piece.id))

        try await store.moveResearchItems(ids: [group.id], to: .sharedRoot)

        let links = store.linkedResearchIds(forDocumentId: piece.id)
        XCTAssertFalse(links.contains(child.id),
            "containment-only descendant severs — no auto-link on move-out")
        XCTAssertFalse(links.contains(group.id), "groups are never linked")
        await ds.close()
    }

    func test_pieceToPiece_linksUntouched() async throws {
        let (_, store, ds, pieceA) = try await makeCollection()
        let pieceB = try await store.addLoosePiece(title: "Story B", format: .markdown)
        let note = try await store.createResearchNote(
            scope: .document(pieceA.id), title: "Shared Cast")
        // A hand-added manual link to the DESTINATION piece.
        try await store.linkResearch(researchId: note.id, toDocumentId: pieceB.id)

        let beforeA = store.linkedResearchIds(forDocumentId: pieceA.id)
        let beforeB = store.linkedResearchIds(forDocumentId: pieceB.id)

        try await store.moveResearchItems(ids: [note.id], to: .piece(pieceB.id))

        XCTAssertEqual(store.linkedResearchIds(forDocumentId: pieceA.id), beforeA,
            "piece→piece leaves A's linkedResearchIds exactly as they were")
        XCTAssertEqual(store.linkedResearchIds(forDocumentId: pieceB.id), beforeB,
            "piece→piece leaves B's linkedResearchIds exactly as they were")
        XCTAssertTrue(store.linkedResearchIds(forDocumentId: pieceB.id).contains(note.id),
            "B's manual link persists — dormant now that the note is contained")
        await ds.close()
    }

    // MARK: derived flattening — group moved into a piece (smoke round 2)

    /// A group moved into a piece must derive as its FLATTENED contained assets
    /// (matching the single-doc case), not as the single group node. Subtree
    /// membership is load-bearing: a pathless link (`addResearchLink` mints
    /// `path: nil`) nested inside the piece group must still count as contained,
    /// even though a path-prefix filter would miss it. The section-roots helper
    /// keeps the group node for the binder pane's tree rendering.
    func test_derived_groupMovedIntoPiece_flattensContainedAssets() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "Setting", kind: nil)
        let note = try await store.addResearchTextNote(
            parentId: group.id, title: "Harbor")
        let link = try await store.addResearchLink(
            parentId: group.id, title: "Ref", url: "https://example.com")
        XCTAssertNil(item(store, link.id)?.path, "sanity: nested link path is nil")

        try await store.moveResearchItems(ids: [group.id], to: .piece(piece.id))

        let derivedIds = Set(store.derivedResearchItems(forDocumentId: piece.id).map(\.id))
        XCTAssertTrue(derivedIds.contains(note.id), "nested note is contained")
        XCTAssertTrue(derivedIds.contains(link.id), "nested pathless link is contained")
        XCTAssertFalse(derivedIds.contains(group.id), "the group node itself is not an asset")

        let rootIds = store.pieceResearchSectionRoots(forDocumentId: piece.id).map(\.id)
        XCTAssertEqual(rootIds, [group.id],
            "the section-roots helper keeps the group root for tree rendering")
        await ds.close()
    }

    /// The link picker must exclude the nested contained assets (offering them
    /// would be redundant — they're already structurally associated).
    func test_linkable_excludesNestedAssetsOfPieceGroup() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "Setting", kind: nil)
        let note = try await store.addResearchTextNote(
            parentId: group.id, title: "Harbor")
        let link = try await store.addResearchLink(
            parentId: group.id, title: "Ref", url: "https://example.com")
        try await store.moveResearchItems(ids: [group.id], to: .piece(piece.id))

        let linkable = Set(store.linkableResearchItems(forDocumentId: piece.id).map(\.id))
        XCTAssertFalse(linkable.contains(note.id), "nested note is already contained")
        XCTAssertFalse(linkable.contains(link.id), "nested link is already contained")
        await ds.close()
    }

    // MARK: batch delete

    func test_deleteResearchItems_batchOneSave() async throws {
        let (url, store, ds, _) = try await makeCollection()
        let a = try await store.addResearchTextNote(parentId: nil, title: "A")
        let b = try await store.addResearchTextNote(parentId: nil, title: "B")
        let link = try await store.addResearchLink(
            parentId: nil, title: "L", url: "https://x.example")

        try await store.deleteResearchItems(ids: [a.id, b.id, link.id])

        XCTAssertNil(item(store, a.id))
        XCTAssertNil(item(store, b.id))
        XCTAssertNil(item(store, link.id))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: url.appendingPathComponent("research/a.md").path))
        // One gesture, one armed deletion — including the link, which now
        // leaves a manifest-only trash entry of its own (RULING-45).
        XCTAssertEqual(store.lastDeletion?.trashIds.count, 3)
        await ds.close()
    }

    func test_deleteResearchItems_descendantCollapses() async throws {
        let (_, store, ds, _) = try await makeCollection()
        let group = try await store.addResearchItem(parentId: nil, title: "G", kind: nil)
        let child = try await store.addResearchTextNote(parentId: group.id, title: "C")

        // Selecting both must not attempt to trash the child twice.
        try await store.deleteResearchItems(ids: [group.id, child.id])

        XCTAssertNil(item(store, group.id))
        XCTAssertNil(item(store, child.id))
        await ds.close()
    }

    /// Never-moved link: `addResearchLink` mints `path: nil`. Confirms the
    /// path-less branch still works after the refactor.
    func test_deleteResearchItems_neverMovedLink_pathLessDelete() async throws {
        let (_, store, ds, _) = try await makeCollection()
        let link = try await store.addResearchLink(
            parentId: nil, title: "Ref", url: "https://example.com")
        XCTAssertNil(item(store, link.id)?.path, "sanity: never-moved link has no path")

        try await store.deleteResearchItems(ids: [link.id])

        XCTAssertNil(item(store, link.id))
        await ds.close()
    }

    /// Moved link: after `moveResearchItems` a link carries a synthetic
    /// `.link` path with no file backing it (ADR-noted in moveResearchItem).
    /// Deleting it must NOT attempt to trash that path (no file exists there)
    /// — it must fall through to manifest-only removal like the path-less
    /// case, matching the fidelity-check finding that the old, unguarded
    /// `if let path = item.path, !path.isEmpty` branch would otherwise call
    /// into `trash(relativePath:)` against a nonexistent file and throw.
    func test_deleteResearchItems_movedLink_syntheticPathDelete() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        let link = try await store.addResearchLink(
            parentId: nil, title: "Ref", url: "https://example.com")
        try await store.moveResearchItems(ids: [link.id], to: .piece(piece.id))
        let moved = try XCTUnwrap(item(store, link.id))
        XCTAssertNotNil(moved.path, "sanity: moved link now carries a synthetic path")

        try await store.deleteResearchItems(ids: [link.id])

        XCTAssertNil(item(store, link.id))
        await ds.close()
    }

    // MARK: section classification (sectionScope core: researchRootPath + scope)
    //
    // `CollectionResearchPane.sectionScope(ofItemId:)` — the load-bearing
    // classifier that decides same-section reorder vs cross-section scope move —
    // is `ProjectStore.researchRootPath(ofItemId:in:)` mapped through
    // `researchScopePieceId(ofPath:)`. These pin that composed logic for the
    // three cases that broke naive path-on-the-item classification.

    func test_sectionScope_nestedInSharedGroup_resolvesShared() async throws {
        let (_, store, ds, _) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "Notes", kind: nil)
        let child = try await store.addResearchTextNote(
            parentId: group.id, title: "Inside")

        let rootPath = ProjectStore.researchRootPath(
            ofItemId: child.id, in: store.manifest.research)
        XCTAssertEqual(rootPath, item(store, group.id)?.path)
        XCTAssertNil(store.researchScopePieceId(ofPath: rootPath),
                     "shared group → shared section")
        await ds.close()
    }

    func test_sectionScope_nestedInPieceGroup_resolvesPiece() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "Notes", kind: nil)
        let child = try await store.addResearchTextNote(
            parentId: group.id, title: "Inside")
        // Relocate the whole group into the piece's research folder.
        try await store.moveResearchItems(ids: [group.id], to: .piece(piece.id))

        let rootPath = ProjectStore.researchRootPath(
            ofItemId: child.id, in: store.manifest.research)
        XCTAssertEqual(rootPath, item(store, group.id)?.path)
        XCTAssertEqual(store.researchScopePieceId(ofPath: rootPath), piece.id,
                       "group moved under the piece → piece section")
        await ds.close()
    }

    func test_sectionScope_pathlessLinkInSharedGroup_resolvesViaRoot() async throws {
        let (_, store, ds, _) = try await makeCollection()
        let group = try await store.addResearchItem(
            parentId: nil, title: "Notes", kind: nil)
        // A never-moved link mints `path: nil` — classifying by its own path
        // would misread it as shared by accident; classifying by root is what
        // makes it correct.
        let link = try await store.addResearchLink(
            parentId: group.id, title: "Ref", url: "https://example.com")
        XCTAssertNil(item(store, link.id)?.path, "sanity: link path is nil")

        let rootPath = ProjectStore.researchRootPath(
            ofItemId: link.id, in: store.manifest.research)
        XCTAssertEqual(rootPath, item(store, group.id)?.path)
        XCTAssertNil(store.researchScopePieceId(ofPath: rootPath),
                     "pathless link inside a shared group → shared section")
        await ds.close()
    }

    // MARK: - cross-section single-item move index (Task 9 side-fix)

    /// A cross-section single-item row-drop must compute its landing slot
    /// POST-removal. `manifest.research` is one flat array holding BOTH
    /// sections' top-level items; when the moved (piece) item precedes the
    /// (shared) target in that array, a pre-removal index drifts right by one
    /// and the item lands after the target instead of before it. Pins the
    /// `postRemovalInsertionIndex`-derived landing the view now uses.
    func test_crossSectionMove_moverPrecedesTarget_landsBeforeTarget() async throws {
        let (_, store, ds, piece) = try await makeCollection()
        // Flat order [P, S0, S1]: piece note first, then two shared notes.
        let p = try await store.createResearchNote(
            scope: .document(piece.id), title: "P")
        let s0 = try await store.addResearchTextNote(parentId: nil, title: "S0")
        let s1 = try await store.addResearchTextNote(parentId: nil, title: "S1")

        let order = store.manifest.research.map(\.id)
        let pIdx = try XCTUnwrap(order.firstIndex(of: p.id))
        let s1Idx = try XCTUnwrap(order.firstIndex(of: s1.id))
        XCTAssertLessThan(pIdx, s1Idx, "precondition: mover precedes target")

        // Drop P above S1. The correct post-removal index is 1 (filtered
        // siblings [S0,S1]); the naive pre-removal index would be s1Idx (2).
        let atIndex = ResearchSelectionSync.postRemovalInsertionIndex(
            targetId: s1.id, position: .top,
            movingIds: [p.id], siblings: store.manifest.research)
        XCTAssertEqual(atIndex, 1, "post-removal index, not pre-removal \(s1Idx)")

        try await store.moveResearchItems(
            ids: [p.id], to: .sharedRoot, atIndex: atIndex)

        XCTAssertEqual(store.manifest.research.map(\.id), [s0.id, p.id, s1.id],
                       "P lands before S1, not after it")
        await ds.close()
    }

    // MARK: 2026-07-19 sweep W1/W2 — failure-path durability

    /// W2: an orphaned `<stem>_assets/` at the destination (no matching note)
    /// used to collide mid-relocate — the note + assets pair must dedup jointly.
    func test_move_orphanAssetsAtDestination_dedupesNoteAndAssetsJointly() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")
        // The note owns an assets folder + a relative image ref.
        let assetsURL = url.appendingPathComponent("research/sarah_assets")
        try FileManager.default.createDirectory(
            at: assetsURL, withIntermediateDirectories: true)
        try Data([0xFF]).write(to: assetsURL.appendingPathComponent("img.png"))
        try await ds.coordinatedWrite(
            text: "![img](./sarah_assets/img.png)",
            to: url.appendingPathComponent("research/sarah.md"))
        // Destination piece research holds an ORPHANED sarah_assets (no sarah.md).
        let prefix = try XCTUnwrap(ProjectStore.pieceResearchPrefix(for: piece))
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(prefix).appendingPathComponent("sarah_assets"),
            withIntermediateDirectories: true)

        try await store.moveResearchItems(ids: [note.id], to: .piece(piece.id))

        let moved = try XCTUnwrap(item(store, note.id))
        XCTAssertTrue(moved.path!.hasSuffix("sarah-2.md"), "got \(moved.path!)")
        let destFolder = (moved.path! as NSString).deletingLastPathComponent
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent("\(destFolder)/sarah-2_assets/img.png").path),
            "assets folder must travel under the deduped stem")
        let content = try String(  // adr-0018-ok: research-note read, not manuscript
            contentsOf: url.appendingPathComponent(moved.path!), encoding: .utf8)
        XCTAssertTrue(content.contains("./sarah-2_assets/"), "refs rewritten: \(content)")
        await ds.close()
    }

    /// W2 unit: joint dedup must skip a stem whose `_assets` sibling is taken
    /// even when the note leaf itself is free.
    func test_researchDedupedNotePair_avoidsTakenAssetsSibling() {
        func pair(_ name: String, _ taken: Set<String>) -> String {
            ProjectStore.researchDedupedNotePair(name, isTaken: { taken.contains($0) })
        }
        XCTAssertEqual(pair("sarah.md", ["sarah_assets"]), "sarah-2.md")
        XCTAssertEqual(pair("sarah.md", []), "sarah.md")
        XCTAssertEqual(pair("sarah.md", ["sarah.md", "sarah-2_assets"]), "sarah-3.md")
    }

    /// W1: the post-relocate image-ref rewrite is cosmetic — a write failure
    /// must NOT throw (the FS move already committed; the manifest rewrite
    /// that follows must always run). The non-throwing signature is the pin.
    func test_rewriteAssetRefsBestEffort_swallowsWriteFailure() async throws {
        let noteURL = temp.url.appendingPathComponent("w1.md")
        try "![i](./old_assets/i.png)".write(
            to: noteURL, atomically: true, encoding: .utf8)
        struct Boom: Error {}
        let leftStale = await ProjectStore.rewriteAssetRefsBestEffort(
            oldStem: "old", newStem: "new", noteURL: noteURL,
            write: { _, _, _ in throw Boom() })
        XCTAssertTrue(leftStale, "the failure is returned, so the verb can say it (#148 D2)")
        // No throw reached here; file keeps old refs (stale ref, intact move).
        XCTAssertEqual(try String(contentsOf: noteURL, encoding: .utf8),
                       "![i](./old_assets/i.png)")
    }

    /// W1 happy path through the same helper.
    func test_rewriteAssetRefsBestEffort_rewritesViaWriter() async throws {
        let noteURL = temp.url.appendingPathComponent("w1b.md")
        try "![i](./old_assets/i.png)".write(
            to: noteURL, atomically: true, encoding: .utf8)
        var written: String?
        let leftStale = await ProjectStore.rewriteAssetRefsBestEffort(
            oldStem: "old", newStem: "new", noteURL: noteURL,
            write: { text, _, _ in written = text; return .written })
        XCTAssertFalse(leftStale)
        XCTAssertEqual(written, "![i](./new_assets/i.png)")
    }

    /// #142 T3: a move whose dedup renamed the stem rewrites the note's refs
    /// before the manifest save, so a failed save leaves them current.
    func test_move_dedupedStem_whoseManifestSaveFails_stillRewritesRefs() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")
        let assetsURL = url.appendingPathComponent("research/sarah_assets")
        try FileManager.default.createDirectory(at: assetsURL, withIntermediateDirectories: true)
        try Data([0xFF]).write(to: assetsURL.appendingPathComponent("img.png"))
        try await ds.coordinatedWrite(
            text: "![img](./sarah_assets/img.png)",
            to: url.appendingPathComponent("research/sarah.md"))
        let prefix = try XCTUnwrap(ProjectStore.pieceResearchPrefix(for: piece))
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(prefix).appendingPathComponent("sarah_assets"),
            withIntermediateDirectories: true)

        try await UnwritableFolder.with(url) {
            do {
                try await store.moveResearchItems(ids: [note.id], to: .piece(piece.id))
                XCTFail("the manifest save did not fail")
            } catch let error as ProjectStoreError {
                guard case .manifestUnwritable = error else { return XCTFail("\(error)") }
            }
        }
        let moved = try XCTUnwrap(item(store, note.id))
        XCTAssertTrue(moved.path!.hasSuffix("sarah-2.md"), "got \(moved.path!)")
        let content = try String(  // adr-0018-ok: research-note read, not manuscript
            contentsOf: url.appendingPathComponent(moved.path!), encoding: .utf8)
        XCTAssertTrue(content.contains("./sarah-2_assets/"), "refs rewritten: \(content)")
        XCTAssertFalse(content.contains("./sarah_assets/"), content)
        await ds.close()
    }

    // MARK: a picture-link rewrite that fails is said (#148 D2, F8)

    /// The note's folder made unwritable just before the door writes the
    /// rewritten refs (the keep runs first and lands elsewhere), so the move
    /// or rename has happened and only the refs' write fails.
    private func failTheRefRewrite(of noteId: String, _ store: ProjectStore, _ ds: DocumentStore,
                                   in url: URL, locked: @escaping (URL) -> Void) {
        ds.researchNoteDoor.keepWillRunForTesting = { [store] in
            guard let path = TreeWalk.find(id: noteId, in: store.manifest.research)?.path else { return }
            let folder = url.appendingPathComponent(path).deletingLastPathComponent()
            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            locked(folder)
        }
    }

    private func unlock(_ folder: URL?) {
        guard let folder else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    }

    func test_aRenameWhosePictureLinkRewriteFails_standsAndNamesTheNote() async throws {
        let (url, store, ds, _) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")
        let assetsURL = url.appendingPathComponent("research/sarah_assets")
        try FileManager.default.createDirectory(at: assetsURL, withIntermediateDirectories: true)
        try Data([0xFF]).write(to: assetsURL.appendingPathComponent("img.png"))
        try await ds.coordinatedWrite(
            text: "![img](./sarah_assets/img.png)",
            to: url.appendingPathComponent("research/sarah.md"))
        var locked: URL?
        failTheRefRewrite(of: note.id, store, ds, in: url) { locked = $0 }
        defer { unlock(locked) }

        let outcome = try await store.updateResearchItem(id: note.id, title: "Marta")

        XCTAssertNotNil(locked, "premise: the rewrite reached the door's write")
        unlock(locked)
        let renamed = try XCTUnwrap(item(store, note.id))
        XCTAssertEqual(renamed.title, "Marta", "the rename stands")
        XCTAssertEqual(renamed.path, "research/marta.md")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent("research/marta_assets/img.png").path))
        let content = try String(  // adr-0018-ok: research-note read, not manuscript
            contentsOf: url.appendingPathComponent("research/marta.md"), encoding: .utf8)
        XCTAssertTrue(content.contains("./sarah_assets/"), "premise: the refs stayed stale: \(content)")
        XCTAssertEqual(outcome.assetRefsLeftIn, ["Marta"])
        XCTAssertEqual(outcome.sentence,
                       "Renamed “Marta”, but the picture links in “Marta” could not be updated.")
        await ds.close()
    }

    func test_aMoveWhosePictureLinkRewriteFails_standsAndNamesTheNote() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")
        let assetsURL = url.appendingPathComponent("research/sarah_assets")
        try FileManager.default.createDirectory(at: assetsURL, withIntermediateDirectories: true)
        try Data([0xFF]).write(to: assetsURL.appendingPathComponent("img.png"))
        try await ds.coordinatedWrite(
            text: "![img](./sarah_assets/img.png)",
            to: url.appendingPathComponent("research/sarah.md"))
        // A taken `sarah_assets` at the destination dedups the stem, so the
        // refs need rewriting.
        let prefix = try XCTUnwrap(ProjectStore.pieceResearchPrefix(for: piece))
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(prefix).appendingPathComponent("sarah_assets"),
            withIntermediateDirectories: true)
        var locked: URL?
        failTheRefRewrite(of: note.id, store, ds, in: url) { locked = $0 }
        defer { unlock(locked) }

        let outcome = try await store.moveResearchItems(ids: [note.id], to: .piece(piece.id))

        XCTAssertNotNil(locked, "premise: the rewrite reached the door's write")
        unlock(locked)
        let moved = try XCTUnwrap(item(store, note.id))
        XCTAssertTrue(moved.path!.hasPrefix(prefix), "the move stands: \(moved.path!)")
        XCTAssertTrue(moved.path!.hasSuffix("sarah-2.md"), moved.path!)
        let content = try String(  // adr-0018-ok: research-note read, not manuscript
            contentsOf: url.appendingPathComponent(moved.path!), encoding: .utf8)
        XCTAssertTrue(content.contains("./sarah_assets/"), "premise: the refs stayed stale: \(content)")
        XCTAssertEqual(outcome.assetRefsLeftIn, ["Sarah"])
        XCTAssertEqual(outcome.sentence,
                       "Moved “Sarah”, but the picture links in “Sarah” could not be updated.")
        await ds.close()
    }

    /// A move or rename whose refs were rewritten says nothing.
    func test_aMoveWhosePictureLinksAreRewritten_saysNothing() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("research/sarah_assets"), withIntermediateDirectories: true)
        try await ds.coordinatedWrite(
            text: "![img](./sarah_assets/img.png)",
            to: url.appendingPathComponent("research/sarah.md"))
        let prefix = try XCTUnwrap(ProjectStore.pieceResearchPrefix(for: piece))
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(prefix).appendingPathComponent("sarah_assets"),
            withIntermediateDirectories: true)

        let outcome = try await store.moveResearchItems(ids: [note.id], to: .piece(piece.id))

        XCTAssertEqual(outcome.assetRefsLeftIn, [])
        XCTAssertNil(outcome.sentence)
        await ds.close()
    }

    /// Several notes left stale are counted, each named.
    func test_theSentenceForSeveralNotesCountsThem() {
        let two = ProjectStore.RenameOutcome(assetRefsLeftIn: ["Sarah", "Ines"], act: .moved)
        XCTAssertEqual(two.sentence,
                       "Moved “Sarah” and “Ines”, but the picture links in 2 notes could not be updated.")
        let three = ProjectStore.RenameOutcome(assetRefsLeftIn: ["Sarah", "Ines", "Tom"], act: .moved)
        XCTAssertEqual(three.sentence,
                       "Moved “Sarah”, “Ines” and “Tom”, but the picture links in 3 notes could not be updated.")
    }

    // MARK: …and when the manifest save then fails too (#148 D2 fix round 1)

    /// The thrown save failure carries the stale links too (RULING-52): the
    /// error replaces the outcome, so it must say both.
    private func assertSaveFailureAlsoNamesTheLinks(_ error: Error, _ refs: String,
                                                   file: StaticString = #filePath, line: UInt = #line) {
        guard case .manifestUnwritable(let detail)? = error as? ProjectStoreError else {
            return XCTFail("\(error)", file: file, line: line)
        }
        XCTAssertTrue(detail.hasSuffix(". " + refs), detail, file: file, line: line)
        XCTAssertGreaterThan(detail.count, refs.count + 2, "the save failure leads: \(detail)", file: file, line: line)
    }

    func test_aRenameWhoseRewriteAndManifestSaveBothFail_throwsNamingBoth() async throws {
        let (url, store, ds, _) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")
        let assetsURL = url.appendingPathComponent("research/sarah_assets")
        try FileManager.default.createDirectory(at: assetsURL, withIntermediateDirectories: true)
        try await ds.coordinatedWrite(
            text: "![img](./sarah_assets/img.png)",
            to: url.appendingPathComponent("research/sarah.md"))
        var locked: URL?
        failTheRefRewrite(of: note.id, store, ds, in: url) { locked = $0 }
        defer { unlock(locked) }

        try await UnwritableFolder.with(url) {
            do {
                try await store.updateResearchItem(id: note.id, title: "Marta")
                XCTFail("the manifest save did not fail")
            } catch {
                assertSaveFailureAlsoNamesTheLinks(
                    error, "The picture links in “Marta” could not be updated.")
            }
        }
        XCTAssertNotNil(locked, "premise: the rewrite reached the door's write")
        unlock(locked)
        let content = try String(  // adr-0018-ok: research-note read, not manuscript
            contentsOf: url.appendingPathComponent("research/marta.md"), encoding: .utf8)
        XCTAssertTrue(content.contains("./sarah_assets/"), "premise: the refs stayed stale: \(content)")
        await ds.close()
    }

    func test_aMoveWhoseRewriteAndManifestSaveBothFail_throwsNamingBoth() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("research/sarah_assets"), withIntermediateDirectories: true)
        try await ds.coordinatedWrite(
            text: "![img](./sarah_assets/img.png)",
            to: url.appendingPathComponent("research/sarah.md"))
        let prefix = try XCTUnwrap(ProjectStore.pieceResearchPrefix(for: piece))
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(prefix).appendingPathComponent("sarah_assets"),
            withIntermediateDirectories: true)
        var locked: URL?
        failTheRefRewrite(of: note.id, store, ds, in: url) { locked = $0 }
        defer { unlock(locked) }

        try await UnwritableFolder.with(url) {
            do {
                try await store.moveResearchItems(ids: [note.id], to: .piece(piece.id))
                XCTFail("the manifest save did not fail")
            } catch {
                assertSaveFailureAlsoNamesTheLinks(
                    error, "The picture links in “Sarah” could not be updated.")
            }
        }
        XCTAssertNotNil(locked, "premise: the rewrite reached the door's write")
        await ds.close()
    }

    /// A save that fails with nothing left stale throws as before.
    func test_aMoveWhoseManifestSaveFailsAlone_throwsTheSaveFailureUnchanged() async throws {
        let (url, store, ds, piece) = try await makeCollection()
        let note = try await store.addResearchTextNote(parentId: nil, title: "Sarah")
        try await UnwritableFolder.with(url) {
            do {
                try await store.moveResearchItems(ids: [note.id], to: .piece(piece.id))
                XCTFail("the manifest save did not fail")
            } catch let error as ProjectStoreError {
                guard case .manifestUnwritable(let detail) = error else { return XCTFail("\(error)") }
                XCTAssertFalse(detail.contains("picture links"), detail)
            }
        }
        await ds.close()
    }

    /// A save failure's detail joins the next sentence with one full stop,
    /// whether or not the system's text already ends in one (final review,
    /// finding 4) — the join both `saveManifest(saying:)` and
    /// `settleDeletedInPart` make.
    func test_aSaveFailureDetailJoinsTheNextSentenceWithOneFullStop() {
        XCTAssertEqual(ProjectStore.saveFailure("The disk is full.", thenSaying: "Next."),
                       "The disk is full. Next.")
        XCTAssertEqual(ProjectStore.saveFailure("The disk is full. \n", thenSaying: "Next."),
                       "The disk is full. Next.")
        XCTAssertEqual(ProjectStore.saveFailure("The disk is full", thenSaying: "Next."),
                       "The disk is full. Next.")
        XCTAssertEqual(ProjectStore.saveFailure("Wait...", thenSaying: "Next."),
                       "Wait... Next.", "only a single trailing full stop is taken")
    }

    /// The several-notes form of the save-failure sentence.
    func test_theSaveFailureSentenceForSeveralNotes() {
        let outcome = ProjectStore.RenameOutcome(assetRefsLeftIn: ["Sarah", "Ines"], act: .moved)
        XCTAssertEqual(outcome.assetRefsAfterAFailedSave,
                       "The picture links in 2 notes, “Sarah” and “Ines”, could not be updated.")
    }
}

func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ message: String = "", file: StaticString = #filePath, line: UInt = #line,
    _ errorHandler: (Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail("Expected error. \(message)", file: file, line: line)
    } catch {
        errorHandler(error)
    }
}
