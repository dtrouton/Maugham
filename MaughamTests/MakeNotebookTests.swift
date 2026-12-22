import XCTest
import MaughamCore
@testable import Maugham

/// **Notebooks in the binder** (handwritten pages plan 1, Task 7): Make
/// Notebook's two shapes (D8) as a pure answer the menu offers from, the store
/// verbs that act on it, the role verb's refusals, the retitle rule, and a
/// notebook moving like any group while the Palette keeps its fixed home.
@MainActor
final class MakeNotebookTests: XCTestCase {
    var temp: TempDirectory!
    private var keepAlive: [DocumentStore] = []

    override func setUp() async throws {
        try await super.setUp()
        temp = try TempDirectory()
    }

    override func tearDown() async throws {
        for ds in keepAlive { await ds.close() }
        keepAlive = []
        temp = nil
        try await super.tearDown()
    }

    // MARK: - Fixture

    private func openCollection() async throws -> (URL, ProjectStore, StructureItem) {
        let url = try await ProjectFactory.createCollectionProject(named: "Notebooks", in: temp.url)
        let store = try await ProjectStore.load(from: url)
        let ds = try await DocumentStore.open(url: url)
        store.documentStore = ds
        ds.projectStore = store
        keepAlive.append(ds)
        let piece = try await store.addLoosePiece(title: "Story A", format: .markdown)
        return (url, store, piece)
    }

    /// A photograph imported from a file named `name` (its title the stem).
    private func photo(_ store: ProjectStore, _ name: String, in parentId: String? = nil) async throws -> ResearchItem {
        let source = temp.url.appendingPathComponent("src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let file = source.appendingPathComponent(name)
        try Data("bytes of \(name)".utf8).write(to: file)
        return try await store.addResearchAsset(parentId: parentId, fromURL: file)
    }

    private func item(_ store: ProjectStore, _ id: String) -> ResearchItem? {
        TreeWalk.find(id: id, in: store.manifest.research)
    }

    private static func node(_ id: String, _ type: ResearchItem.ItemType = .asset,
                             kind: ResearchItem.AssetKind? = .image, path: String? = nil,
                             children: [ResearchItem]? = nil, role: ResearchRole? = nil) -> ResearchItem {
        ResearchItem(id: id, title: id, type: type, kind: type == .group ? nil : kind,
                     path: path ?? "research/\(id)" + (kind == .document ? ".md" : ""), addedAt: Date(), children: children, role: role)
    }

    // MARK: - The offer (pure)

    func test_photographsSharingAParent_areOfferedInBinderOrder() {
        let g = Self.node("g", .group, children: [Self.node("a"), Self.node("b"), Self.node("c")])
        XCTAssertEqual(NotebookShape.of(["c", "a"], in: [g], structure: []),
                       .pages(parent: .group("g"), ids: ["a", "c"]))
        XCTAssertEqual(NotebookShape.of(["y", "x"], in: [Self.node("x"), Self.node("y")], structure: []),
                       .pages(parent: .root(piece: nil), ids: ["x", "y"]))
    }

    /// **D13 (plan 2)**: a group's own notes do not stop it being a
    /// notebook's shape — a notebook made Not a Notebook while it holds its
    /// `Transcription` is offered Make Notebook again. A note alone, or a PDF
    /// beside the photographs, is still not a notebook's shape.
    func test_aGroupOfPhotographsAndItsTranscription_isStillANotebooksShape() {
        let g = Self.node("g", .group, children: [
            Self.node("a"), Self.node("t", kind: .document), Self.node("b")])
        XCTAssertEqual(NotebookShape.of(["g"], in: [g], structure: []), .group("g"))
        let notesOnly = Self.node("n", .group, children: [Self.node("t", kind: .document)])
        XCTAssertNil(NotebookShape.of(["n"], in: [notesOnly], structure: []))
        let withAPDF = Self.node("p", .group, children: [Self.node("a"), Self.node("x", kind: .pdf)])
        XCTAssertNil(NotebookShape.of(["p"], in: [withAPDF], structure: []))
    }

    func test_aMixedSelection_isNotOffered() {
        let research = [Self.node("a"), Self.node("n", kind: .document), Self.node("p", kind: .pdf)]
        XCTAssertNil(NotebookShape.of(["a", "n"], in: research, structure: []))
        XCTAssertNil(NotebookShape.of(["a", "p"], in: research, structure: []))
    }

    func test_photographsUnderDifferentParents_areNotOffered() {
        let g = Self.node("g", .group, children: [Self.node("a")])
        XCTAssertNil(NotebookShape.of(["a", "b"], in: [g, Self.node("b")], structure: []))
    }

    func test_onePhotograph_isNotOffered() {
        XCTAssertNil(NotebookShape.of(["a"], in: [Self.node("a")], structure: []))
    }

    func test_aGroupOfPhotographs_isOfferedInPlace_andNothingElseIs() {
        let photos = Self.node("g", .group, children: [Self.node("a"), Self.node("b")])
        XCTAssertEqual(NotebookShape.of(["g"], in: [photos], structure: []), .group("g"))
        // A note beside the photographs is a notebook's own (D13, plan 2);
        // anything else is not.
        let mixed = Self.node("m", .group, children: [Self.node("a"), Self.node("n", kind: .link)])
        XCTAssertNil(NotebookShape.of(["m"], in: [mixed], structure: []), "a group with a non-image child")
        XCTAssertNil(NotebookShape.of(["e"], in: [Self.node("e", .group, children: [])], structure: []), "an empty group")
        let already = Self.node("k", .group, children: [Self.node("a")], role: .notebook)
        XCTAssertNil(NotebookShape.of(["k"], in: [already], structure: []), "already a notebook")
        let palette = Self.node("pal", .group, children: [Self.node("a")], role: .paletteGroup)
        XCTAssertNil(NotebookShape.of(["pal"], in: [palette], structure: []), "the Palette")
        XCTAssertNil(NotebookShape.of(["a", "b"], in: [Self.node("pal", .group,
            children: [Self.node("a"), Self.node("b")], role: .paletteGroup)], structure: []),
                     "photographs inside the Palette")
    }

    func test_aPageTheWriterNamed_isNotAFileName() {
        func titled(_ title: String, _ path: String) -> ResearchItem {
            var i = Self.node("x", path: path); i.title = title; return i
        }
        XCTAssertTrue(NotebookShape.titleIsAFileName(titled("IMG_0412", "research/img0412.jpg")))
        XCTAssertTrue(NotebookShape.titleIsAFileName(titled("01JF8ZQ4", "research/01jf8zq4-2.jpg")))
        XCTAssertFalse(NotebookShape.titleIsAFileName(titled("Harbour", "research/harbour.jpg")))
        XCTAssertFalse(NotebookShape.titleIsAFileName(titled("Page 2", "research/page-2.jpg")))
    }

    func test_theMenuOffersMakeOrNotANotebook_fromTheSelectionAlone() {
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(), structure: [],
            research: [Self.node("g", .group, children: [Self.node("a"), Self.node("b")]),
                       Self.node("k", .group, children: [Self.node("c")], role: .notebook),
                       Self.node("n", kind: .document)])
        XCTAssertEqual(ResearchNotebookVerb.of(["b", "a"], in: manifest), .make(["b", "a"]))
        XCTAssertEqual(ResearchNotebookVerb.of(["g"], in: manifest), .make(["g"]))
        XCTAssertEqual(ResearchNotebookVerb.of(["k"], in: manifest), .unmake("k"))
        XCTAssertEqual(ResearchNotebookVerb.of(["k"], in: manifest)?.title, "Not a Notebook")
        XCTAssertNil(ResearchNotebookVerb.of(["a", "n"], in: manifest))
        XCTAssertNil(ResearchNotebookVerb.of(["n"], in: manifest))
    }

    // MARK: - The glyph

    func test_aNotebookDrawsItsOwnGlyphAndReadsNotebook() {
        let notebook = Self.node("k", .group, children: [], role: .notebook)
        XCTAssertEqual(ResearchRow.glyphName(of: notebook), "book.pages")
        XCTAssertEqual(ResearchRow.kindAccessibilityLabel(of: notebook), "Notebook")
        let plain = Self.node("g", .group, children: [])
        XCTAssertEqual(ResearchRow.glyphName(of: plain), "folder")
        XCTAssertNil(ResearchRow.kindAccessibilityLabel(of: plain))
    }

    // MARK: - Make Notebook (store)

    func test_makeNotebook_fromPhotographs_makesANotebookWhereTheFirstStood() async throws {
        let (_, store, _) = try await openCollection()
        let before = try await store.addResearchTextNote(parentId: nil, title: "Before")
        let a = try await photo(store, "IMG_0001.jpg")
        let named = try await photo(store, "IMG_0002.jpg")
        try await store.updateResearchItem(id: named.id, title: "Harbour")
        let c = try await photo(store, "IMG_0003.jpg")

        let made = try await store.makeNotebook(ids: [c.id, named.id, a.id])

        XCTAssertTrue(made.isNotebook)
        XCTAssertTrue(made.title.hasPrefix("Notebook, "), made.title)
        XCTAssertEqual(made.children?.map(\.id), [a.id, named.id, c.id], "binder order")
        XCTAssertEqual(made.children?.map(\.title), ["Page 1", "Harbour", "Page 3"],
                       "a page the writer named keeps its name")
        let top = store.manifest.research.map(\.id)
        XCTAssertEqual(Array(top.prefix(2)), [before.id, made.id], "the notebook stands where the first page stood")
    }

    /// F5: once the notebook exists and holds the pages, a failure placing it
    /// or retitling a page is not a failed Make Notebook: the notebook is
    /// returned, a page that refuses its new title keeps its name, the rest
    /// are retitled. Disable experiment: let the placing's throw escape and
    /// the verb reports failure for a notebook it made.
    func test_makeNotebook_aFailureAfterThePagesAreInIsNotAFailure() async throws {
        let (_, store, _) = try await openCollection()
        let a = try await photo(store, "IMG_0001.jpg")
        let b = try await photo(store, "IMG_0002.jpg")
        let c = try await photo(store, "IMG_0003.jpg")
        let bTitle = try XCTUnwrap(item(store, b.id)).title
        struct PlantedFinishingFailure: Error {}
        ProjectStore.notebookFinishingFailsForTesting = { step in
            if step == "place" || step == b.id { throw PlantedFinishingFailure() }
        }
        defer { ProjectStore.notebookFinishingFailsForTesting = nil }

        let made = try await store.makeNotebook(ids: [a.id, b.id, c.id])

        XCTAssertTrue(made.isNotebook)
        XCTAssertEqual(made.children?.map(\.id), [a.id, b.id, c.id], "the pages are in it")
        XCTAssertEqual(made.children?.map(\.title), ["Page 1", bTitle, "Page 3"],
                       "the page that refused keeps its name; the others are retitled")
    }

    func test_makeNotebook_onAGroupOfPhotographs_givesItTheRoleInPlace() async throws {
        let (_, store, _) = try await openCollection()
        let group = try await store.addResearchItem(parentId: nil, title: "Scans", kind: nil)
        let a = try await photo(store, "scan-001.jpg", in: group.id)
        let b = try await photo(store, "scan-002.jpg", in: group.id)

        let made = try await store.makeNotebook(ids: [group.id])

        XCTAssertEqual(made.id, group.id)
        XCTAssertEqual(made.role, .notebook)
        XCTAssertEqual(made.title, "Scans")
        XCTAssertEqual(made.children?.map(\.id), [a.id, b.id])
        XCTAssertEqual(made.children?.map(\.title), ["Page 1", "Page 2"])
    }

    /// D13: a group holding its `Transcription` regains the role, and its
    /// photographs are numbered among themselves, the note not a page.
    func test_makeNotebook_inPlace_numbersPhotographsAmongThemselves() async throws {
        let (_, store, _) = try await openCollection()
        let group = try await store.addResearchItem(parentId: nil, title: "Scans", kind: nil)
        _ = try await store.addResearchTextNote(parentId: group.id, title: "Transcription")
        _ = try await photo(store, "IMG_0001.jpg", in: group.id)
        _ = try await photo(store, "IMG_0002.jpg", in: group.id)

        let made = try await store.makeNotebook(ids: [group.id])

        XCTAssertEqual(made.role, .notebook)
        XCTAssertEqual(made.children?.map(\.title), ["Transcription", "Page 1", "Page 2"])
    }

    func test_makeNotebook_refusesWhatTheMenuDoesNotOffer() async throws {
        let (_, store, _) = try await openCollection()
        let a = try await photo(store, "IMG_0001.jpg")
        let note = try await store.addResearchTextNote(parentId: nil, title: "A note")
        let before = store.manifest.research
        await XCTAssertThrowsErrorAsync(try await store.makeNotebook(ids: [a.id, note.id]))
        XCTAssertEqual(store.manifest.research, before)
    }

    func test_notANotebook_removesTheRoleAndNothingElse() async throws {
        let (_, store, _) = try await openCollection()
        let group = try await store.addResearchGroup(parentId: nil, title: "Notebook, 1 May", role: .notebook)
        _ = try await photo(store, "IMG_0001.jpg", in: group.id)
        let made = try XCTUnwrap(item(store, group.id))

        try await store.setResearchGroupRole(id: group.id, to: nil)

        var expected = made
        expected.role = nil
        XCTAssertEqual(item(store, group.id), expected)
    }

    func test_theRoleVerbRefusesThePaletteAndACraftIntent() async throws {
        let (_, store, _) = try await openCollection()
        let palette = try await store.addResearchItemUnchecked(
            parentId: nil, title: PaletteConvention.groupTitle, kind: nil)
        store.mutateResearchItem(id: palette.id) { $0.role = .paletteGroup }
        let intent = try await store.addResearchItem(parentId: nil, title: "Intent", kind: nil)
        store.mutateResearchItem(id: intent.id) { $0.role = .craftIntent }
        let plain = try await store.addResearchItem(parentId: nil, title: "Plain", kind: nil)

        await XCTAssertThrowsErrorAsync(try await store.setResearchGroupRole(id: palette.id, to: .notebook))
        await XCTAssertThrowsErrorAsync(try await store.setResearchGroupRole(id: palette.id, to: nil))
        await XCTAssertThrowsErrorAsync(try await store.setResearchGroupRole(id: intent.id, to: nil))
        await XCTAssertThrowsErrorAsync(try await store.setResearchGroupRole(id: plain.id, to: .paletteGroup))
        XCTAssertEqual(item(store, palette.id)?.role, .paletteGroup)
        XCTAssertEqual(item(store, intent.id)?.role, .craftIntent)
        XCTAssertNil(item(store, plain.id)?.role)
    }

    // MARK: - A notebook moves; the Palette does not

    func test_aNotebookMovesAcrossScopesWithItsPages() async throws {
        let (url, store, piece) = try await openCollection()
        let notebook = try await store.addResearchGroup(parentId: nil, title: "Notebook, 1 May", role: .notebook)
        let page = try await photo(store, "IMG_0001.jpg", in: notebook.id)

        XCTAssertFalse(ResearchSelectionSync.moveTargets(forIds: [notebook.id], manifest: store.manifest)
            .filter { $0.target == .piece(piece.id) }.isEmpty, "the menu offers the piece")
        try await store.moveResearchItems(ids: [notebook.id], to: .piece(piece.id))

        let moved = try XCTUnwrap(item(store, notebook.id))
        let prefix = try XCTUnwrap(ProjectStore.pieceResearchPrefix(for: piece))
        XCTAssertTrue(moved.path!.hasPrefix(prefix), moved.path!)
        XCTAssertEqual(moved.role, .notebook)
        let movedPage = try XCTUnwrap(moved.children?.first)
        XCTAssertEqual(movedPage.id, page.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathComponent(movedPage.path!).path))
    }

    func test_thePaletteStillCannotLeaveItsScope() async throws {
        let (_, store, piece) = try await openCollection()
        let palette = try await store.addResearchItemUnchecked(
            parentId: nil, title: PaletteConvention.groupTitle, kind: nil)
        store.mutateResearchItem(id: palette.id) { $0.role = .paletteGroup }

        XCTAssertTrue(ResearchSelectionSync.moveTargets(forIds: [palette.id], manifest: store.manifest).isEmpty)
        await XCTAssertThrowsErrorAsync(try await store.moveResearchItems(ids: [palette.id], to: .piece(piece.id)))
        XCTAssertFalse(try XCTUnwrap(item(store, palette.id)?.path).hasPrefix("pieces/"))
    }
}
