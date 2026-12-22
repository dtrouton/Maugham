import SwiftUI
import XCTest
@testable import MaughamCore
@testable import Maugham

/// What the writer is told of a piece that Maugham was adding when it went.
@MainActor
final class ImportRecordTests: XCTestCase {

    private var root: URL!
    private var project: URL!
    private var sessions: ProjectSessionRegistry!

    override func setUp() async throws {
        root = TestTemp.root.appendingPathComponent("record-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        Document.localIdentitiesForTesting = LocalIdentities.softwareForTesting()
        Document.deviceStateForTesting = OpLogDeviceState(fileURL: root.appendingPathComponent("op-log-state.json"))
        sessions = ProjectSessionRegistry()
        project = try await NewProjectChoice.kind(.collection).create(named: "Harbour", in: root, shape: .sections)
    }

    override func tearDown() async throws {
        ProjectStore.beforeFigureAppendForTesting = nil
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func plain() throws -> ImportPlan {
        var plan = ImportPlan(into: target)
        plan.add(try ImportedFile(reading: ImportFile(name: "One.txt", modified: nil, data: Data("Words.".utf8), topLevel: URL(fileURLWithPath: "/x/One.txt"))))
        return plan
    }

    /// Some words and a picture.
    private func illustrated() throws -> ImportPlan {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:]))
        var document = ImportedDocument()
        document.paragraphs = [ImportedParagraph(runs: [ImportedRun(text: "Words.")]), ImportedParagraph(role: .image(id: "i"))]
        document.images = [ImportedImage(id: "i", data: png, fileExtension: "png")]
        var plan = ImportPlan(into: target)
        plan.add(ImportedFile(ImportFile(name: "One.docx", modified: nil, data: Data("x".utf8), topLevel: URL(fileURLWithPath: "/x/One.docx")), document))
        return plan
    }

    private var target: ImportProject {
        ImportProject(id: ProjectSessionRegistry.key(for: project), name: "Harbour", type: .collection, titles: [], refusal: nil)
    }

    private func land(_ plan: ImportPlan) async -> ImportLanding.Report {
        var doors = ImportLanding.Doors()
        doors.admits = { _ in true }
        doors.ownName = { "Mara Lind" }
        return await ImportLanding.land(plan, newProjectIn: root, sessions: sessions, doors: doors)
    }

    private var file: URL { ImportRecord.fileURL(in: project) }
    private func isThere() -> Bool { FileManager.default.fileExists(atPath: file.path) }

    // MARK: - While pieces are added

    /// The project as it is on disk while the pictures are added is what is
    /// there when Maugham dies then.
    func test_aPieceCutOffIsToldOnceAtTheNextOpen() async throws {
        let left = root.appendingPathComponent("Left")
        ProjectStore.beforeFigureAppendForTesting = { [project] _ in
            if !FileManager.default.fileExists(atPath: left.path) { try? FileManager.default.copyItem(at: project!, to: left) }
        }
        let report = await land(try illustrated())
        XCTAssertEqual(report.rows.map(\.isMade), [true], "\(report)")
        XCTAssertFalse(isThere(), "a whole piece leaves no record")

        let store = try await ProjectStore.load(from: left)
        XCTAssertNil(ImportRecord.takeUnfinished(in: store), "a piece still being made by this Maugham is not told of")
        XCTAssertEqual(ImportRecord.takeUnfinished(in: store, run: UUID()),
                       "“One” was being imported when Maugham quit. Its pictures, comments or suggestions may be missing. The original, “One.docx”, is not in Research.")
        XCTAssertNil(ImportRecord.takeUnfinished(in: store, run: UUID()), "once")
        let piece = try XCTUnwrap(store.manifest.structure.last?.path)
        XCTAssertEqual(try String(contentsOf: left.appendingPathComponent(piece), encoding: .utf8).contains("Words."), true, "its words are there")
    }

    /// Quitting leaves out what is still to be added, and the record says so.
    func test_whatQuittingLeavesOutIsToldAtTheNextOpen() async throws {
        var quitting = false
        sessions.isQuitting = { quitting }
        ProjectStore.beforeFigureAppendForTesting = { _ in quitting = true }
        let report = await land(try illustrated())
        XCTAssertEqual(report.rows.map(\.isMade), [true])
        let store = try await ProjectStore.load(from: project)
        XCTAssertEqual(ImportRecord.takeUnfinished(in: store, run: UUID())?.hasSuffix(" The original, “One.docx”, is not in Research."), true)
    }

    func test_aPieceThatFailedLeavesNoRecord() async throws {
        let ops = project.appendingPathComponent(".maugham/ops")
        try FileManager.default.createDirectory(at: ops, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: ops.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ops.path) }
        let report = await land(try plain())
        XCTAssertEqual(report.rows.map(\.isMade), [false])
        XCTAssertFalse(isThere(), "the summary has told of it")
    }

    // MARK: - What is said

    private let since = Date(timeIntervalSince1970: 1_797_811_200)

    private func record(_ id: String?, isNote: Bool = false, filed: String? = nil, keeps: Bool = true) -> ImportRecord {
        ImportRecord(run: UUID(), title: "Tide", isNote: isNote, id: id,
                     original: keeps ? .init(name: "The Tide (1).docx", since: since, filed: filed) : nil)
    }

    private func manifest(_ originals: [(id: String, added: TimeInterval)] = []) -> ProjectManifest {
        ProjectManifest(type: .novel, title: "T", author: "A", created: since, modified: since,
                        structure: [StructureItem(id: "p", title: "Tide 2", type: .document, path: "manuscript/a.md")],
                        research: [ResearchItem(id: "n", title: "Tide", type: .asset, kind: .document, path: "research/tide.md")] + originals.map {
                            ResearchItem(id: $0.id, title: "The Tide", type: .asset, kind: .document, path: "research/\($0.id).docx",
                                         addedAt: since.addingTimeInterval($0.added), role: .keptOriginal)
                        })
    }

    func test_whatIsSaid() {
        let piece = "“Tide 2” was being imported when Maugham quit. Its pictures, comments or suggestions may be missing."
        let gone = " The original, “The Tide (1).docx”, is not in Research."
        XCTAssertEqual(record("p", keeps: false).sentence(in: manifest()), piece, "by its title now")
        XCTAssertEqual(record("p").sentence(in: manifest()), piece + gone)
        XCTAssertEqual(record("p").sentence(in: manifest([("o", 5)])), piece, "filed since the import began")
        XCTAssertEqual(record("p").sentence(in: manifest([("o", -3_600)])), piece + gone, "an earlier import's is another")
        XCTAssertEqual(record("p", filed: "o").sentence(in: manifest([("o", -3_600)])), piece, "but not where this piece is linked to it")
        XCTAssertEqual(record("n", isNote: true, keeps: false).sentence(in: manifest()),
                       "“Tide” was being imported when Maugham quit. Its text, pictures or comments may be missing.")
        XCTAssertEqual(record(nil, keeps: false).sentence(in: manifest()), "“Tide” was being imported when Maugham quit. It may be missing or incomplete.")
        XCTAssertNil(record("x").sentence(in: manifest()), "taken out since")
    }

    // MARK: - Who is told

    func test_anotherMacsRecordIsNotThisOnes() async throws {
        let store = try await ProjectStore.load(from: project)
        record("p").write(in: project)
        let other = ImportRecord.fileURL(in: project, device: DeviceSlug.make(from: "another-mac"))
        try FileManager.default.moveItem(at: file, to: other)
        XCTAssertNil(ImportRecord.takeUnfinished(in: store))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "it is still there for that Mac")
    }

    func test_theProjectsWindowSaysIt() async throws {
        let store = try await ProjectStore.load(from: project)
        record(nil).write(in: project)
        let window = TestWindow.mount(Text("Harbour").modifier(UnfinishedImportModifier(store: store)), size: CGSize(width: 300, height: 200))
        defer { TestWindow.conceal(window) }
        for _ in 0..<1_000 where window.attachedSheet == nil { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(window.attachedSheet, "the alert is up")
        XCTAssertFalse(isThere(), "and will not come up again")
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        let source = try SourceTree.sourceOfType("ProjectWindow", under: ["Maugham"])
        XCTAssertTrue(source.contains(".modifier(UnfinishedImportModifier(store: store))"))
    }
}
