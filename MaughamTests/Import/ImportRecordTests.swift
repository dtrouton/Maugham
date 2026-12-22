import SwiftUI
import XCTest
@testable import MaughamCore
@testable import Maugham

/// What the writer is told of an import that Maugham was making when it went.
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

    private func plain(_ names: String..., into project: ImportProject? = nil, after first: ImportPlan? = nil) throws -> ImportPlan {
        var plan = first ?? ImportPlan(into: project)
        for name in names {
            plan.add(try ImportedFile(reading: ImportFile(name: "\(name).txt", modified: nil, data: Data("Words of \(name).".utf8), topLevel: URL(fileURLWithPath: "/x/\(name).txt"))))
        }
        return plan
    }

    /// `project` as it is on disk now, which is what a Maugham that died now left.
    private func leave(_ url: URL, as name: String) {
        let left = root.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: left.path) { try? FileManager.default.copyItem(at: url, to: left) }
    }

    /// What the next Maugham says of the project left as `name`; "" for nothing.
    private func told(_ name: String) async throws -> String {
        try await told(root.appendingPathComponent(name))
    }

    private func told(_ url: URL) async throws -> String {
        let store = try await ProjectStore.load(from: url)
        let said = ImportRecord.takeUnfinished(in: store, run: UUID())
        XCTAssertNil(ImportRecord.takeUnfinished(in: store, run: UUID()), "once")
        return said ?? ""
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

    private func land(_ plan: ImportPlan, _ progress: @escaping @MainActor (ImportLanding.Progress) -> Void = { _ in }) async -> ImportLanding.Report {
        var doors = ImportLanding.Doors()
        doors.admits = { _ in true }
        doors.ownName = { "Mara Lind" }
        return await ImportLanding.land(plan, newProjectIn: root, sessions: sessions, doors: doors, progress: progress)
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
        XCTAssertEqual(ImportRecord.takeUnfinished(in: store, run: UUID()), "“One” was imported when Maugham quit, but the original, “One.docx”, is not in Research.")
    }

    func test_aPieceThatFailedLeavesNoRecord() async throws {
        let ops = project.appendingPathComponent(".maugham/ops")
        try FileManager.default.createDirectory(at: ops, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: ops.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ops.path) }
        let report = await land(try plain("One", into: target))
        XCTAssertEqual(report.rows.map(\.isMade), [false])
        XCTAssertFalse(isThere(), "the summary has told of it")
    }

    // MARK: - The rest of the import

    /// Between two pieces, and in the middle of one.
    func test_whatWasStillToComeIsToldToo() async throws {
        ProjectStore.beforeFigureAppendForTesting = { [unowned self, project] _ in leave(project!, as: "Inside") }
        let report = await land(try plain("Two", "Three", after: illustrated())) { [unowned self, project] step in
            if step.title == "One" { leave(project!, as: "Before") }
            if step.title == "Two" { leave(project!, as: "Between") }
        }
        XCTAssertEqual(report.rows.map(\.isMade), [true, true, true])
        XCTAssertFalse(isThere())
        let before = try await told("Before"), inside = try await told("Inside"), between = try await told("Between")
        XCTAssertEqual(before, "The import stopped when Maugham quit. “One”, “Two” and “Three” were not imported.")
        XCTAssertEqual(inside, "“One” was being imported when Maugham quit. Its pictures, comments or suggestions may be missing. "
            + "The original, “One.docx”, is not in Research. “Two” and “Three” were not imported.")
        XCTAssertEqual(between, "The import stopped when Maugham quit. “Two” and “Three” were not imported.")
    }

    /// Its summary is never seen, so what failed before is told with the rest.
    func test_quittingBetweenTwoPiecesIsTold() async throws {
        var quitting = false
        sessions.isQuitting = { quitting }
        let ops = project.appendingPathComponent(".maugham/ops")
        try FileManager.default.createDirectory(at: ops, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ops.path) }
        let report = await land(try plain("One", "Two", "Three", into: target)) { step in
            try? FileManager.default.setAttributes([.posixPermissions: step.title == "One" ? 0o555 : 0o755], ofItemAtPath: ops.path)
            if step.title == "Two" { quitting = true }
        }
        XCTAssertEqual(report.rows.map(\.isMade), [false, true, false])
        XCTAssertEqual(report.rows[2].outcome, .notMade)
        let said = try await told(project)
        XCTAssertEqual(said, "“Two” was imported when Maugham quit, but the original, “Two.txt”, is not in Research. “One” and “Three” were not imported.")
    }

    /// Quitting stopped its notes, and then it could be neither kept nor taken
    /// back: it is told of once, and not in two ways.
    func test_aPieceCutOffThatThenFailedIsToldAsNotImported() async throws {
        let ops = project.appendingPathComponent(".maugham/ops")
        try FileManager.default.createDirectory(at: ops, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ops.path) }
        try Data().write(to: project.appendingPathComponent(".trash"))
        var plan = try illustrated()
        var document = plan.files[0].document
        document.paragraphs[0].runs[0].comments = ["1"]
        document.comments = [ImportedComment(id: "1", author: "Mara", date: nil, text: "A bell?")]
        plan = ImportPlan(into: target)
        plan.add(ImportedFile(ImportFile(name: "One.docx", modified: nil, data: Data("x".utf8), topLevel: URL(fileURLWithPath: "/x/One.docx")), document))
        var quitting = false
        ProjectStore.beforeFigureAppendForTesting = { _ in quitting = true }
        sessions.isQuitting = {
            // Its history is begun, so this is the question before its note.
            let isOpen = (try? FileManager.default.contentsOfDirectory(atPath: ops.path))?.contains { $0.hasPrefix("doc-") } == true
            if quitting, isOpen { try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: ops.path) }
            return quitting
        }
        let report = await land(plan)
        XCTAssertEqual(report.rows.map(\.isStillThere), [true], "premise: \(report)")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ops.path)
        let said = try await told(project)
        XCTAssertEqual(said, "The import stopped when Maugham quit. “One” could not be imported whole. What there is of it is still in the project.",
                       "to import it again would make a second")
    }

    /// The second piece of a file whose original is filed already is linked to it.
    func test_aWholePieceIsNotToldAsCutOff() async throws {
        var plan = ImportPlan(into: target)
        plan.add(try ImportedFile(reading: ImportFile(name: "Both.txt", modified: nil, data: Data("Chapter 1\n\nOne.\n\nChapter 2\n\nTwo.".utf8),
                                                      topLevel: URL(fileURLWithPath: "/x/Both.txt"))))
        XCTAssertEqual(plan.rows.count, 2, "premise")
        var quitting = false
        sessions.isQuitting = { quitting }
        let second = plan.rows[1].title
        let report = await land(plan) { if $0.title == second { quitting = true } }
        XCTAssertEqual(report.rows.map(\.isMade), [true, true])
        let said = try await told(project)
        XCTAssertEqual(said, "")
        let store = try await ProjectStore.load(from: project)
        XCTAssertEqual(ProjectStore.collectDocuments(in: store.manifest.structure).suffix(2).map { $0.linkedResearchIds?.count }, [1, 1])
    }

    /// With nothing left out of the last piece, only the rest is told.
    func test_quittingAfterAWholePieceTellsOnlyTheRest() async throws {
        var quitting = false
        sessions.isQuitting = { quitting }
        var plan = try plain("One", "Two", into: target)
        plan.keepsOriginals = false
        _ = await land(plan) { _ in quitting = true }
        let said = try await told(project)
        XCTAssertEqual(said, "The import stopped when Maugham quit. “Two” was not imported.")
    }

    /// The writer who presses Stop reads the summary.
    func test_stoppingLeavesNoRecord() async throws {
        var work: Task<ImportLanding.Report, Never>?
        let plan = try plain("One", "Two", into: target)
        work = Task { await self.land(plan) { _ in work?.cancel() } }
        let report = await work!.value
        XCTAssertEqual(report.rows.map(\.isMade), [true, false])
        XCTAssertFalse(isThere())
    }

    func test_eachProjectAndANewOneTellTheirOwn() async throws {
        var plan = try plain("One", "Two", "Three")
        plan.setKind(.kind(.collection))
        plan.setName("Tides")
        plan.send(plan.rows[2].id, to: target)
        let report = await land(plan) { [unowned self, project] step in
            guard step.title == "Two" else { return }
            leave(project!, as: "Open")
            leave(root.appendingPathComponent("Tides"), as: "New")
        }
        XCTAssertEqual(report.rows.map(\.isMade), [true, true, true], "\(report)")
        let open = try await told("Open"), new = try await told("New")
        XCTAssertEqual(open, "The import stopped when Maugham quit. “Three” was not imported.")
        XCTAssertEqual(new, "The import stopped when Maugham quit. “Two” was not imported.")
        XCTAssertFalse(isThere())
        XCTAssertFalse(FileManager.default.fileExists(atPath: ImportRecord.fileURL(in: root.appendingPathComponent("Tides")).path))
    }

    /// The project need not have been open in a window since the last one.
    func test_aSecondImportTakesNoUntoldRecordsPlace() async throws {
        ImportRecord(run: UUID(), notImported: ["Bell"]).write(in: project)
        let report = await land(try plain("One", "Two", into: target)) { [unowned self, project] in if $0.title == "Two" { leave(project!, as: "Left") } }
        XCTAssertEqual(report.rows.map(\.isMade), [true, true])
        let both = try await told("Left"), first = try await told(project)
        XCTAssertEqual(both, "The import stopped when Maugham quit. “Bell” was not imported.\n\nThe import stopped when Maugham quit. “Two” was not imported.")
        XCTAssertEqual(first, "The import stopped when Maugham quit. “Bell” was not imported.")
    }

    /// A window that opens while pieces are added tells the old one alone.
    func test_tellingAnOldImportKeepsTheRecordOfOneGoingOn() async throws {
        ImportRecord(run: UUID(), notImported: ["Bell"]).write(in: project)
        ImportRecord(notImported: ["Two"]).write(in: project)
        let store = try await ProjectStore.load(from: project)
        XCTAssertEqual(ImportRecord.takeUnfinished(in: store), "The import stopped when Maugham quit. “Bell” was not imported.")
        XCTAssertNil(ImportRecord.takeUnfinished(in: store))
        let later = try await told(project)
        XCTAssertEqual(later, "The import stopped when Maugham quit. “Two” was not imported.")
    }

    // MARK: - What is said

    func test_manyTextsAreCounted() {
        func said(_ count: Int) -> String? {
            ImportRecord(notImported: ["One", "Two", "Three", "Four", "Five"].prefix(count).map { $0 }).sentence(in: manifest())
        }
        let lead = "The import stopped when Maugham quit. "
        XCTAssertNil(said(0))
        XCTAssertEqual(said(1), lead + "“One” was not imported.")
        XCTAssertEqual(said(3), lead + "“One”, “Two” and “Three” were not imported.")
        XCTAssertEqual(said(4), lead + "“One”, “Two” and 2 more were not imported.")
        XCTAssertEqual(said(5), lead + "“One”, “Two” and 3 more were not imported.")
        var both = record("x")
        both.notImported = ["One"]
        XCTAssertEqual(both.sentence(in: manifest()), lead + "“One” was not imported.", "the piece was taken out since")
    }

    private let since = Date(timeIntervalSince1970: 1_797_811_200)

    private func record(_ id: String?, isNote: Bool = false, filed: String? = nil, keeps: Bool = true) -> ImportRecord {
        ImportRecord(run: UUID(), making: .init(title: "Tide", isNote: isNote, id: id,
                                                original: keeps ? .init(name: "The Tide (1).docx", since: since, filed: filed) : nil))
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
        var whole = record("p")
        whole.making?.isWhole = true
        XCTAssertEqual(whole.sentence(in: manifest()), "“Tide 2” was imported when Maugham quit, but the original, “The Tide (1).docx”, is not in Research.")
        XCTAssertNil(whole.sentence(in: manifest([("o", 5)])), "nothing is missing")
        XCTAssertEqual(ImportRecord(notImported: ["Bell"], stillThere: ["Net", "Pier"]).sentence(in: manifest()),
                       "The import stopped when Maugham quit. “Bell” was not imported. “Net” and “Pier” could not be imported whole. "
                       + "What there is of them is still in the project.")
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

    private struct Host: View {
        let store: ProjectStore
        @State private var window: NSWindow?
        var body: some View {
            Text("Harbour").frame(width: 300, height: 200)
                .background(WindowAccessor(window: $window))
                .modifier(UnfinishedImportModifier(store: store, window: window))
        }
    }

    private func wait(_ what: String, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<1_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "never came: \(what)", line: line)
    }

    /// Something else is up when the project opens, and the alert is once taken
    /// away unread: what it says is not lost.
    func test_theProjectsWindowSaysItOnceTheWayIsClearAndUntilItIsAnswered() async throws {
        let store = try await ProjectStore.load(from: project)
        record(nil).write(in: project)
        let window = TestWindow.make(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200))
        let other = TestWindow.make(contentRect: CGRect(x: 0, y: 0, width: 100, height: 80), present: .unshown)
        window.beginSheet(other, completionHandler: { _ in })
        window.contentView = NSHostingView(rootView: Host(store: store))
        defer { TestWindow.conceal(window) }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(window.attachedSheet === other, "premise")
        XCTAssertTrue(isThere(), "nobody has seen it yet")
        window.endSheet(other)
        await wait("the alert") { window.attachedSheet.map { $0 !== other } ?? false }
        XCTAssertTrue(isThere(), "nor answered it")
        let first = window.attachedSheet
        if let first { window.endSheet(first) }
        await wait("the alert again") { window.attachedSheet.map { $0 !== first } ?? false }
        let second = window.attachedSheet
        try await Task.sleep(for: .milliseconds(2_500))
        XCTAssertTrue(window.attachedSheet === second, "it stays up to be read")
        ImportRecord.dismiss(try XCTUnwrap(ImportRecord.unfinished(in: store)).records, in: project)
        XCTAssertFalse(isThere())
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        let source = try SourceTree.sourceOfType("ProjectWindow", under: ["Maugham"])
        XCTAssertTrue(source.contains(".modifier(UnfinishedImportModifier(store: store, window: window))"))
    }

    /// A project whose folder can't be written is told of once each time it opens.
    func test_whatIsAnsweredIsNotAskedAgainWhereTheRecordCannotGo() async throws {
        let store = try await ProjectStore.load(from: project)
        record(nil).write(in: project)
        let folder = file.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        ImportRecord.dismiss(try XCTUnwrap(ImportRecord.unfinished(in: store)).records, in: project)
        XCTAssertTrue(isThere(), "premise")
        XCTAssertNil(ImportRecord.unfinished(in: store))
    }
}

private extension ImportRecord {
    /// Told, and answered.
    @MainActor
    static func takeUnfinished(in store: ProjectStore, run: UUID = thisRun) -> String? {
        guard let unfinished = unfinished(in: store, run: run) else { return nil }
        dismiss(unfinished.records, in: store.url)
        return unfinished.sentence
    }
}
