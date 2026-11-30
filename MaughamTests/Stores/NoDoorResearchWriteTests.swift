import XCTest
@testable import Maugham
@testable import MaughamCore

/// **The one no-door writer** (`ProjectStore.writeResearchTextWithoutDoor`,
/// #156 N4): its gate applies to a note's text only; it asks the Core
/// research-root rule and `SafeRelativePath` before every write.
@MainActor
final class NoDoorResearchWriteTests: XCTestCase {

    private var projectURL: URL!

    override func setUp() async throws {
        projectURL = TestTemp.root.appendingPathComponent("nodoor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: projectURL.appendingPathComponent("manuscript"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: projectURL.appendingPathComponent("research"), withIntermediateDirectories: true)
        try "Words.\n".write(to: file("manuscript/a.md"), atomically: true, encoding: .utf8)
        try "old".write(to: file("research/n.md"), atomically: true, encoding: .utf8)
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [StructureItem(id: "doc-a", title: "Alpha", type: .document, path: "manuscript/a.md")],
            research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: file(ProjectManifest.fileName))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: projectURL)
    }

    private func file(_ relative: String) -> URL { projectURL.appendingPathComponent(relative) }
    private func read(_ relative: String) throws -> String { try String(contentsOf: file(relative), encoding: .utf8) }

    private func neverGivenAStore() async throws -> ProjectStore {
        try await ProjectStore.load(from: projectURL)
    }

    /// A store that had a `DocumentStore` and lost it, as the window's teardown leaves it.
    private func lostItsStore() async throws -> ProjectStore {
        let projectStore = try await ProjectStore.load(from: projectURL)
        let store = try await DocumentStore.open(url: projectURL)
        projectStore.documentStore = store
        projectStore.documentStore = nil
        await store.close()
        XCTAssertTrue(projectStore.hadADocumentStore)
        return projectStore
    }

    func test_aNoteTextWritesWhereTheStoreWasNeverGivenADocumentStore() async throws {
        let store = try await neverGivenAStore()
        try store.writeResearchTextWithoutDoor("new", toPath: "research/n.md", kind: .noteText)
        XCTAssertEqual(try read("research/n.md"), "new")
    }

    func test_aNoteTextRefusesWhereTheStoreHadADocumentStore() async throws {
        let store = try await lostItsStore()
        XCTAssertThrowsError(
            try store.writeResearchTextWithoutDoor("new", toPath: "research/n.md", kind: .noteText)
        ) { XCTAssertEqual($0 as? ProjectStoreError, .noteWriteRefusedAsTheProjectCloses) }
        XCTAssertEqual(try read("research/n.md"), "old")
    }

    func test_anUnnamedFileWritesEvenWhereTheStoreHadADocumentStore() async throws {
        let store = try await lostItsStore()
        try store.writeResearchTextWithoutDoor("new", toPath: "research/n.md", kind: .unnamedFile)
        XCTAssertEqual(try read("research/n.md"), "new", "Replace in a file no item names has no door by nature")
    }

    func test_aPathOutsideEveryResearchRootRefuses() async throws {
        let store = try await neverGivenAStore()
        for kind in [ProjectStore.NoDoorWrite.noteText, .unnamedFile] {
            XCTAssertThrowsError(
                try store.writeResearchTextWithoutDoor("pwned", toPath: "manuscript/a.md", kind: kind)
            ) { error in
                guard case .fileSystemError(let message)? = error as? ProjectStoreError else {
                    return XCTFail("\(error)")
                }
                XCTAssertTrue(message.contains("manuscript/a.md"), message)
            }
        }
        XCTAssertEqual(try read("manuscript/a.md"), "Words.\n")
    }

    func test_aPathThroughASymlinkedFolderOutRefuses() async throws {
        let outside = TestTemp.root.appendingPathComponent("nodoor-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try "kept".write(to: outside.appendingPathComponent("x.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: file("research/out"), withDestinationURL: outside)
        let store = try await neverGivenAStore()
        XCTAssertThrowsError(
            try store.writeResearchTextWithoutDoor("pwned", toPath: "research/out/x.md", kind: .noteText))
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("x.md"), encoding: .utf8), "kept")
    }
}
