import XCTest
@testable import Maugham
@testable import MaughamCore

/// **Regenerates the Mac-written bytes `MaughamPhoneTests`'
/// `MacFigureRoundTripTests` reads on the phone** (#157 G3; the reverse of
/// `PhoneClaimFixtureDump`). OPT-IN: skipped unless
/// `MAUGHAM_MAC_FIGURE_FIXTURE_DIR` names a directory, because a gate must not
/// write outside `TestTemp`. Run it with
///
///     TEST_RUNNER_MAUGHAM_MAC_FIGURE_FIXTURE_DIR=/some/dir \
///       xcodebuild -project Maugham.xcodeproj -scheme Maugham test \
///       CODE_SIGNING_ALLOWED=NO -only-testing:MaughamTests/MacFigureFixtureDump
///
/// and paste `mac-figure-files.json` into `MacFigureRoundTripTests.files`'
/// literal. It builds a book in a `TestTemp` project through the real Mac
/// writers (`ProjectStore.createFigure` / `createImageFigure`, the figure
/// document's cell and annotation ops, `TranslationWritePipeline.performCells`),
/// then writes every file the phone reads into one JSON object of
/// project-relative path → contents (base64 for the picture, UTF-8 text for the
/// rest), with sorted keys. The keys are throwaway software keys.
@MainActor
final class MacFigureFixtureDump: XCTestCase {

    static let environmentKey = "MAUGHAM_MAC_FIGURE_FIXTURE_DIR"

    private var projectURL: URL!
    private var scratch: URL!

    override func setUp() async throws {
        projectURL = TestTemp.root.appendingPathComponent("mac-figure-dump-\(UUID().uuidString)")
        scratch = TestTemp.root.appendingPathComponent("mac-figure-dump-state-\(UUID().uuidString)")
        for dir: URL in [projectURL.appendingPathComponent("manuscript"), scratch] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // Fixed names: the registry records carry them, and a fixture never
        // holds the machine's or the writer's real ones.
        DocumentStore.thisMacsNameForTesting = "Test Mac"
        DocumentStore.thisWritersNameForTesting = "Test Writer"
        let identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: scratch.appendingPathComponent("op-log-state.json"))
        Document.registryCacheForTesting = RegistryCache(
            fileURL: scratch.appendingPathComponent("registry-cache.json"),
            identity: identities.author.fingerprint)
        Document.admissionMemoryForTesting = AdmissionMemory(
            fileURL: scratch.appendingPathComponent("admission-memory.json"),
            identity: identities.author.fingerprint)
    }

    override func tearDown() async throws {
        DocumentStore.thisMacsNameForTesting = nil
        DocumentStore.thisWritersNameForTesting = nil
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
        try? FileManager.default.removeItem(at: projectURL)
        try? FileManager.default.removeItem(at: scratch)
    }

    func test_dumpAMacWrittenBookOfFigures() async throws {
        guard let dir = ProcessInfo.processInfo.environment[Self.environmentKey], !dir.isEmpty
        else { throw XCTSkip("opt-in: set \(Self.environmentKey) to regenerate the fixture") }

        try "Opening.\n\n![Cash flows](../figures/cash.csv){#tbl:cash}\n"
            .write(to: projectURL.appendingPathComponent("manuscript/a.md"), atomically: true, encoding: .utf8)
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [StructureItem(id: "doc-a", title: "Chapter A", type: .document,
                                      path: "manuscript/a.md")],
            research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: projectURL.appendingPathComponent(ProjectManifest.fileName))
        let ds = try await DocumentStore.open(url: projectURL)
        let boot = try await Document.load(
            url: projectURL.appendingPathComponent("manuscript/a.md"),
            actor: .author, session: "boot", presenter: nil)
        await boot.close()
        let store = try await ProjectStore.load(from: projectURL)
        store.documentStore = ds
        ds.projectStore = store

        // A table: A1 "Total", B1 =SUM(B2:B3), B2 12000, B3 345.6.
        var table = FigureTable(rows: 3, columns: 2)
        func key(_ r: Int, _ c: Int) -> CellKey { CellKey(row: table.rows[r], column: table.columns[c]) }
        guard case .success(let sum) = FormulaParser.parse("SUM(B2:B3)", in: table) else {
            return XCTFail("SUM(B2:B3) did not parse")
        }
        table.setCell(Cell(content: .value(.text("Total"))), at: key(0, 0))
        table.setCell(Cell(content: .formula(sum)), at: key(0, 1))
        table.setCell(Cell(content: .value(.number(12_000))), at: key(1, 1))
        table.setCell(Cell(content: .value(.number(345.6))), at: key(2, 1))
        let cash = try await store.createFigure(kind: .table, name: "cash", piece: nil, table: table)
        await ds.awaitOpenFigureRenderForTesting()
        let folded = try await ds.withFigureHost(cash.id) { $0.state.table }

        // A suggestion on the text cell A1, from the assistant.
        let a1 = CellKey(row: folded.rows[0], column: folded.columns[0])
        let note = try FigureAnnotationOps.creation(
            kind: .suggestedChange, anchor: FigureCellAnchor(row: a1.row, column: a1.column),
            body: "Say Totals", suggestedCell: Cell(content: .value(.text("Totals"))), prior: folded[a1],
            author: AnnotationAuthor(sourceKind: .claude, displayName: "Claude"),
            stamp: .init(figureId: cash.id, device: Document.loadIdentities[.assistant].deviceId))
        try await ds.addFigureAnnotation(note)

        // A Spanish translation of A1, through the one write door.
        _ = try await TranslationWritePipeline.performCells(
            entries: [TranslationWritePipeline.CellEntry(key: a1, text: "Total")],
            language: "es", figureId: cash.id, table: folded, projectURL: projectURL,
            actor: .translator,
            identities: try XCTUnwrap(Document.localIdentitiesForTesting),
            deviceState: try XCTUnwrap(Document.deviceStateForTesting))

        // An image figure: a 4x4 red PNG.
        let png = scratch.appendingPathComponent("photo.png")
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus(); NSColor.red.setFill(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); image.unlockFocus()
        try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?
            .representation(using: .png, properties: [:])).write(to: png)
        let map = try await store.createImageFigure(fromURL: png, name: "map", piece: nil)
        await ds.awaitOpenFigureRenderForTesting()
        await ds.close()

        var files: [String: String] = [:]
        for relative in try FileManager.default.subpathsOfDirectory(atPath: projectURL.path)
        where Self.phoneReads(relative) {
            let bytes = try Data(contentsOf: projectURL.appendingPathComponent(relative))
            files[relative] = relative.hasPrefix("figures/")
                ? bytes.base64EncodedString() : String(decoding: bytes, as: UTF8.self)
        }
        let everything = files.values.joined()
        for name in [Host.current().localizedName, NSFullUserName()].compactMap({ $0 }) where !name.isEmpty {
            XCTAssertFalse(everything.contains(name), "the fixture holds the host's own name: \(name)")
        }
        XCTAssertNotNil(files[ProjectManifest.fileName])
        XCTAssertNotNil(files["figures/map.png"], "the picture")
        _ = map
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let json = try JSONSerialization.data(
            withJSONObject: files, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        try json.write(to: out.appendingPathComponent("mac-figure-files.json"))
    }

    /// The files a phone reads: the manifest, op-log segments, registry
    /// records, translation files and the picture; never the derived CSV
    /// renders, the manuscript or per-device state.
    private static func phoneReads(_ relative: String) -> Bool {
        if relative == ProjectManifest.fileName { return true }
        if relative.hasPrefix("figures/") { return !relative.hasSuffix(".csv") }
        if relative.hasPrefix(".maugham/ops/fig-") { return relative.hasSuffix(".jsonl") }
        for folder in [".maugham/people/", ".maugham/devices/", ".maugham/translations/"]
        where relative.hasPrefix(folder) { return true }
        return false
    }
}
