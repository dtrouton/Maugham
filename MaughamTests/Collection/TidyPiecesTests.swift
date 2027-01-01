import XCTest
import MaughamCore
@testable import Maugham

/// **Tidy All Filenames in a Collection renumbers the pieces' own folders**
/// (#150). It used to plan every piece's file into `manuscript/`, a folder a
/// Collection has no use for, away from the piece's `research/`. It now takes
/// the route a reorder takes (`renumberPieceFolders`), and a failure puts the
/// folders back and is said.
@MainActor
final class TidyPiecesTests: XCTestCase {
    private var url: URL!
    private var stores: [DocumentStore] = []
    private var locked: [String] = []

    override func tearDown() async throws {
        for path in locked { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path) }
        locked = []
        for store in stores { await store.close() }
        stores = []
        try await super.tearDown()
    }

    /// Alpha, Beta, Gamma, each with a note; then Alpha deleted, so Beta is
    /// `02-` and Gamma `03-` with nothing before them.
    private func collectionWithAGap() async throws -> (ProjectStore, beta: StructureItem, gamma: StructureItem,
                                                       betaNote: ResearchItem) {
        let parent = TestTemp.root.appendingPathComponent("tidy-pieces-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        url = try await ProjectFactory.createCollectionProject(named: "Tidy", in: parent)
        let store = try await ProjectStore.load(from: url)
        let documents = try await DocumentStore.open(url: url)
        stores.append(documents)
        store.documentStore = documents
        documents.projectStore = store
        let alpha = try await store.addLoosePiece(title: "Alpha", format: .markdown)
        let beta = try await store.addLoosePiece(title: "Beta", format: .markdown)
        let gamma = try await store.addLoosePiece(title: "Gamma", format: .fountain)
        let note = try await store.addPieceResearchNote(pieceId: beta.id, title: "Notes")
        try Data("Kept.".utf8).write(to: url.appendingPathComponent(try XCTUnwrap(note.path)))
        try await store.deleteStructureItem(id: alpha.id)
        return (store, beta, gamma, note)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path)
    }
    private func paths(_ store: ProjectStore) -> [String] { store.manifest.structure.compactMap(\.path) }

    func test_tidyAll_renumbersThePiecesFolders_andTheirResearchGoesWithThem() async throws {
        let (store, _, _, note) = try await collectionWithAGap()
        XCTAssertEqual(paths(store), ["pieces/02-beta/beta.md", "pieces/03-gamma/gamma.fountain"], "premise: a gap")

        try await store.tidyAllFilenames()

        XCTAssertEqual(paths(store), ["pieces/01-beta/beta.md", "pieces/02-gamma/gamma.fountain"])
        for path in paths(store) { XCTAssertTrue(exists(path), path) }
        XCTAssertFalse(exists("pieces/03-gamma"))
        XCTAssertFalse(exists("manuscript/01-beta.md"), "no piece is moved into manuscript/")
        let notePath = try XCTUnwrap(store.findResearchItem(id: note.id, in: store.manifest.research)?.path)
        XCTAssertEqual(notePath, "pieces/01-beta/research/notes.md")
        XCTAssertEqual(try String(contentsOf: url.appendingPathComponent(notePath), encoding: .utf8), "Kept.")
        let onDisk = try await ProjectStore.load(from: url)
        XCTAssertEqual(paths(onDisk), paths(store), "the manifest was saved")

        try await store.tidyAllFilenames()
        XCTAssertEqual(paths(store), ["pieces/01-beta/beta.md", "pieces/02-gamma/gamma.fountain"], "and again is a no-op")
    }

    /// A folder that will not move: the error reaches the alert, every folder
    /// is where the manifest says, and none is left at a temporary name.
    func test_aFolderThatWillNotMove_putsTheOthersBack_andIsSaid() async throws {
        let (store, _, _, _) = try await collectionWithAGap()
        let before = paths(store)
        let gamma = url.appendingPathComponent("pieces/03-gamma").path
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: gamma)
        locked.append(gamma)

        let said = await ProjectWindow.tidyAllFilenames(in: store)

        XCTAssertFalse(try XCTUnwrap(said, "the failure is said").isEmpty)
        XCTAssertEqual(paths(store), before)
        for path in before { XCTAssertTrue(exists(path), path) }
        let folders = try FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("pieces").path)
        XCTAssertEqual(folders.filter { $0.contains("-mv-") }, [])
    }

    /// Any kind of project: a failure is said, a success says nothing.
    func test_inANovel_aFailureIsSaid_andASuccessIsNot() async throws {
        let parent = TestTemp.root.appendingPathComponent("tidy-novel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        url = try await ProjectFactory.createNovelProject(named: "Tidy", in: parent)
        let store = try await ProjectStore.load(from: url)
        let documents = try await DocumentStore.open(url: url)
        stores.append(documents)
        store.documentStore = documents
        let second = try await store.addStructureItem(parentId: nil, title: "Two", kind: .document(.markdown))
        let third = try await store.addStructureItem(parentId: nil, title: "Three", kind: .document(.markdown))
        try await store.deleteStructureItem(id: second.id)
        let file = url.appendingPathComponent(try XCTUnwrap(third.path)).path
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file)
        locked.append(file)

        let refused = await ProjectWindow.tidyAllFilenames(in: store)
        XCTAssertNotNil(refused)
        XCTAssertEqual(store.findItem(id: third.id, in: store.manifest.structure)?.path, third.path)

        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file)
        let done = await ProjectWindow.tidyAllFilenames(in: store)
        XCTAssertNil(done)
        XCTAssertEqual(store.findItem(id: third.id, in: store.manifest.structure)?.path, "manuscript/02-three.md")
    }
}
