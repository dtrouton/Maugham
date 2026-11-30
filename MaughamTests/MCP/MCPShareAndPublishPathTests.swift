import XCTest
import PDFKit
import MaughamCore
@testable import Maugham

/// #156 N6 (one view-only-share refusal for every Research write) and #158
/// P1/P2 (a synced publication path and the publish folder's files stay inside
/// the project).
@MainActor
final class MCPShareAndPublishPathTests: XCTestCase {

    private var tmp: URL!
    private var projectURL: URL!
    private var registry: ProjectRegistry!
    private var pid: String!

    private struct FakeShare: ShareMetadataReading {
        let canWrite: Bool?
        func read(for url: URL) -> ShareMetadata? {
            ShareMetadata(isShared: true, isOwner: false, canWrite: canWrite, ownerName: "Sam", currentUserName: "Ana")
        }
    }

    override func setUp() async throws {
        tmp = TestTemp.root.appendingPathComponent("MCPShareAndPublishPathTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        projectURL = try await ProjectFactory.createNovelProject(named: "T", in: tmp)
        let store = try await ProjectStore.load(from: projectURL)
        registry = ProjectRegistry()
        registry.register(url: projectURL, store: store)
        pid = ProjectIdentifier.id(for: projectURL)
        PublishingStores._resetForTesting()
    }

    override func tearDown() async throws {
        MCPShareLock.readerForTesting = nil
        PublishingStores._resetForTesting()
        try? FileManager.default.removeItem(at: tmp)
    }

    // MARK: - N6

    private func call(_ name: String, router: MCPRouter, _ args: String = "") async throws -> (isError: Bool, text: String) {
        let body = #"{"name":"\#(name)","arguments":{"project_id":"\#(pid!)"\#(args)}}"#
        let data = try await MCPToolsCallHandler.handle(paramsJSON: Data(body.utf8), router: router)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let text = ((obj["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return (obj["isError"] as? Bool ?? false, text)
    }

    private func catalogRouter() -> MCPRouter {
        let router = MCPRouter()
        MCPToolCatalog.register(router: router, registry: registry)
        return router
    }

    func test_aViewOnlyShareRefusesEveryResearchWriteToolOnceThroughTheHandler() async throws {
        let router = catalogRouter()
        MCPShareLock.readerForTesting = FakeShare(canWrite: false)
        for name in MCPShareLock.researchWriteTools.sorted() {
            let result = try await call(name, router: router)
            XCTAssertTrue(result.isError, "\(name): \(result.text)")
            XCTAssertTrue(result.text.contains(MCPShareLock.viewOnlySentence), "\(name): \(result.text)")
        }
    }

    func test_aReadToolAndAWritableShareStillAnswer() async throws {
        let router = catalogRouter()
        MCPShareLock.readerForTesting = FakeShare(canWrite: false)
        var result = try await call("list_research", router: router)
        XCTAssertFalse(result.isError, result.text)
        MCPShareLock.readerForTesting = FakeShare(canWrite: true)
        result = try await call("add_note", router: router)
        XCTAssertFalse(result.text.contains(MCPShareLock.viewOnlySentence), result.text)
    }

    func test_aQuitAndAViewOnlyShareAnswerWithTheQuitMessageAlone() async throws {
        let router = catalogRouter()
        router.isQuitting = { true }
        MCPShareLock.readerForTesting = FakeShare(canWrite: false)
        let result = try await call("add_note", router: router)
        XCTAssertTrue(result.text.contains(MCPRouter.quittingMessage), result.text)
        XCTAssertFalse(result.text.contains("view-only"), result.text)
    }

    private static let mutators = [
        "saveResearchNote(", "moveResearchItems(", "linkResearch", "unlinkResearch",
        "updateResearchCitation", "updateCitation(", "writeResearchCells", "createResearchTable",
        "addResearch", "assistantEdit(", "writeResearchTextWithoutDoor(", "promoteToResearch(", "promoteToPaletteCard(",
    ]

    /// The tools of one source file's text, each with its non-comment code.
    static func toolChunks(of source: String) -> [(method: String, code: String)] {
        // One chunk per tool: from its `enum X: MCPTool` header to the enum's
        // closing brace at column 0, so a nested `enum CodingKeys` cuts nothing.
        let regex = try! NSRegularExpression(pattern: #"enum \w+: MCPTool"#)
        let whole = NSRange(source.startIndex..., in: source)
        let headers = regex.matches(in: source, range: whole).compactMap { match -> String? in
            guard let start = Range(match.range, in: source) else { return nil }
            return String(source[start.lowerBound...])
        }
        return headers.compactMap { chunk in
            let body = chunk.range(of: "\n}").map { String(chunk[..<$0.lowerBound]) } ?? chunk
            guard let range = body.range(of: #"public static let method = "([a-z_]+)""#, options: .regularExpression)
            else { return nil }
            let method = String(body[range]).components(separatedBy: "\"")[1]
            let code = body.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            return (method, code)
        }
    }

    /// Tools in `sources` that call a Research mutator but are not in `set`,
    /// and tools that ask the lock themselves.
    static func offenders(in sources: [String], set: Set<String>) -> (missing: [String], asking: [String]) {
        var missing: [String] = [], asking: [String] = []
        for source in sources {
            for (method, code) in toolChunks(of: source) {
                if mutators.contains(where: { code.contains($0) }), !set.contains(method) { missing.append(method) }
                if code.contains("refuseUnderAViewOnlyShare") { asking.append(method) }
            }
        }
        return (missing.sorted(), asking.sorted())
    }

    private func toolSources() throws -> [String] {
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Maugham/MCP/Tools", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 20)
        return try files.map { try String(contentsOf: $0, encoding: .utf8) }
    }

    func test_everyCatalogToolThatCallsAResearchMutatorIsInTheSet_andNoToolAsksTheLock() throws {
        let result = Self.offenders(in: try toolSources(), set: MCPShareLock.researchWriteTools)
        XCTAssertEqual(result.missing, [], "a Research writer outside MCPShareLock.researchWriteTools")
        XCTAssertEqual(result.asking, [], "a tool asks the share lock itself; the router does")
        let catalog = Set(MCPToolCatalog.all.map { $0.method })
        XCTAssertTrue(MCPShareLock.researchWriteTools.isSubset(of: catalog))
    }

    func test_theCensusSeesAMutatorAfterANestedEnum() {
        let planted = """
        public enum NestedTool: MCPTool {
            public static let method = "nested_tool"
            struct Params: Codable { enum CodingKeys: String, CodingKey { case a } }
            static func go() { try await store.updateCitation(x) }
        }
        """
        XCTAssertEqual(Self.offenders(in: [planted], set: []).missing, ["nested_tool"])
        XCTAssertEqual(Self.offenders(in: [planted], set: ["nested_tool"]).missing, [])
    }

    func test_anUnknownProjectIdIsRefusedForAShareSetMemberAndPassesForARead() async throws {
        let router = catalogRouter()
        for (name, refused) in [("add_note", true), ("list_research", false)] {
            let body = #"{"name":"\#(name)","arguments":{"project_id":"nope"}}"#
            let data = try await MCPToolsCallHandler.handle(paramsJSON: Data(body.utf8), router: router)
            let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            XCTAssertEqual(obj["isError"] as? Bool, true)
            let text = ((obj["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            XCTAssertTrue(text.contains("unknown_project_id") || text.contains("nope"), "\(name): \(text)")
            _ = refused
        }
        // The router itself refuses the set member before dispatch.
        do {
            try MCPShareLock.refuseResearchWrite(method: "add_note",
                paramsJSON: Data(#"{"project_id":"nope"}"#.utf8), projectURL: { _ in nil })
            XCTFail("an unknown project id passed")
        } catch {
            XCTAssertEqual((error as? MCPError)?.message, MCPError.unknownProjectID("nope").message)
        }
        try MCPShareLock.refuseResearchWrite(method: "list_research",
            paramsJSON: Data(#"{"project_id":"nope"}"#.utf8), projectURL: { _ in nil })
    }

    func test_theCensusSeesAPlantedOffenderAndNotAControl() {
        let planted = """
        public enum PlantedTool: MCPTool {
            public static let method = "planted_tool"
            static func go() { try await store.linkResearch(x) ; try MCPShareLock.refuseUnderAViewOnlyShare(u, sentence: "") }
        }
        """
        let control = """
        public enum ControlTool: MCPTool {
            public static let method = "control_tool"
            // store.linkResearch( in a comment only
            static func go() { read() }
        }
        """
        let hit = Self.offenders(in: [planted], set: [])
        XCTAssertEqual(hit.missing, ["planted_tool"])
        XCTAssertEqual(hit.asking, ["planted_tool"])
        let none = Self.offenders(in: [control], set: [])
        XCTAssertEqual(none.missing, [])
        XCTAssertEqual(none.asking, [])
    }

    // MARK: - P1

    private func writePDF(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let doc = PDFDocument()
        doc.insert(PDFPage(), at: 0)
        XCTAssertTrue(doc.write(to: url))
    }

    private func publication(_ path: String, id: String = "pub-1") -> Publication {
        Publication(
            publicationID: id, version: "1.0", label: nil, format: .pdf, outputPath: path,
            snapshotID: "s", checkpointID: "c", republishedFrom: nil, compiledAt: Date(),
            maughamVersion: "0", tectonicVersion: "0")
    }

    func test_aRecordsAbsolutePathOutsideTheProjectIsRefused_byTheDoorAndThePreview() throws {
        let outside = tmp.appendingPathComponent("elsewhere/outside.pdf")
        try writePDF(at: outside)
        let pub = publication(outside.path)
        XCTAssertNil(pub.resolvedFile(under: projectURL))
        XCTAssertNil(PublishPreviewResolver.fileURL(of: pub, in: projectURL))
        XCTAssertTrue(PublishPreviewResolver.drawable([pub], in: projectURL).isEmpty)
    }

    func test_aLegacyAbsolutePathInsideTheProjectStillOpens() throws {
        let inside = projectURL.appendingPathComponent("Exports/in.pdf")
        try writePDF(at: inside)
        let pub = publication(inside.path)
        XCTAssertNotNil(pub.resolvedFile(under: projectURL))
        XCTAssertNotNil(PublishPreviewResolver.fileURL(of: pub, in: projectURL))
        XCTAssertEqual(PublishPreviewResolver.drawable([pub], in: projectURL).count, 1)
    }

    func test_aLinkInsideTheProjectIsOneRuleForBothSpellings() throws {
        let outsideDir = tmp.appendingPathComponent("elsewhere")
        try writePDF(at: outsideDir.appendingPathComponent("o.pdf"))
        let link = projectURL.appendingPathComponent("Exports/out")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideDir)
        let relative = publication("Exports/out/o.pdf").resolvedFile(under: projectURL)
        let absolute = publication(link.appendingPathComponent("o.pdf").path).resolvedFile(under: projectURL)
        XCTAssertNotNil(relative)
        XCTAssertEqual(absolute, relative, "the writer's own link opens either way")
    }

    func test_aRelativePathThatClimbsOutIsRefused() throws {
        let pub = publication("../elsewhere/outside.pdf")
        XCTAssertNil(pub.resolvedFile(under: projectURL))
        XCTAssertNil(PublishPreviewResolver.fileURL(of: pub, in: projectURL))
    }

    func test_readPublicationPageRefusesAnOutsideAbsolutePath_andNamesThePublication() async throws {
        let outside = tmp.appendingPathComponent("elsewhere/outside.pdf")
        try writePDF(at: outside)
        let stores = PublishingStores.sharedFor(projectID: pid, projectURL: projectURL)
        try await stores.publicationStore.append(publication(outside.path))
        do {
            _ = try await ReadPublicationPageTool.handle(
                paramsJSON: Data(#"{"project_id":"\#(pid!)","publication_id":"pub-1","page_number":1}"#.utf8),
                registry: registry)
            XCTFail("an absolute path outside the project was opened")
        } catch MCPError.invalidArgument(let message) {
            XCTAssertEqual(message, "publication pub-1's file isn't inside this project")
        }
    }

    // MARK: - P2

    private var publishRoot: URL { PublishPath.root(in: projectURL) }
    private var outsideDir: URL { tmp.appendingPathComponent("outside-dir") }

    private func linkedFolder() throws {
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try "secret".write(to: outsideDir.appendingPathComponent("x.tex"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: publishRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: publishRoot.appendingPathComponent("linked"), withDestinationURL: outsideDir)
    }

    private func run(_ tool: any MCPTool.Type, _ args: String) async -> String? {
        do {
            _ = try await tool.handle(
                paramsJSON: Data(#"{"project_id":"\#(pid!)",\#(args)}"#.utf8), registry: registry)
            return nil
        } catch MCPError.invalidArgument(let m) { return m } catch { return "\(error)" }
    }

    func test_aFolderLinkedOutOfThePublishFolder_refusesReadWriteAndDelete_andChangesNothing() async throws {
        try linkedFolder()
        let escapes = "path escapes publish dir"
        let read = await run(ReadPublishFileTool.self, #""path":"linked/x.tex""#)
        XCTAssertEqual(read, escapes)
        let write = await run(WritePublishFileTool.self, #""path":"linked/x.tex","content":"pwned""#)
        XCTAssertEqual(write, escapes)
        let delete = await run(DeletePublishFileTool.self, #""path":"linked/x.tex","force":true"#)
        XCTAssertEqual(delete, escapes)
        XCTAssertEqual(try String(contentsOf: outsideDir.appendingPathComponent("x.tex"), encoding: .utf8), "secret")
    }

    func test_aLeafSymlinkToAnOutsideFile_refusesRead_andDeleteRemovesTheLinkNotTheTarget() async throws {
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let target = outsideDir.appendingPathComponent("t.txt")
        try "secret".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: publishRoot, withIntermediateDirectories: true)
        let leaf = publishRoot.appendingPathComponent("leaf.txt")
        try FileManager.default.createSymbolicLink(at: leaf, withDestinationURL: target)

        let read = await run(ReadPublishFileTool.self, #""path":"leaf.txt""#)
        XCTAssertEqual(read, "path escapes publish dir")

        let delete = await run(DeletePublishFileTool.self, #""path":"leaf.txt""#)
        XCTAssertNil(delete)
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: leaf.path), "the link is gone")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "secret", "the target is untouched")
    }

    func test_aWriteOverALeafLinkReplacesTheLinkAndLeavesTheTarget() async throws {
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let target = outsideDir.appendingPathComponent("t.txt")
        try "secret".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: publishRoot, withIntermediateDirectories: true)
        let leaf = publishRoot.appendingPathComponent("leaf.txt")
        try FileManager.default.createSymbolicLink(at: leaf, withDestinationURL: target)
        let write = await run(WritePublishFileTool.self, #""path":"leaf.txt","content":"mine""#)
        XCTAssertNil(write)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "secret")
        XCTAssertEqual(try String(contentsOf: leaf, encoding: .utf8), "mine")
    }

    func test_aDotSlashSpellingOfAProtectedFileIsStillProtected() async throws {
        try FileManager.default.createDirectory(at: publishRoot, withIntermediateDirectories: true)
        let t = publishRoot.appendingPathComponent("template.tex")
        try "x".write(to: t, atomically: true, encoding: .utf8)
        let refused = await run(DeletePublishFileTool.self, #""path":"./template.tex""#)
        XCTAssertNotNil(refused)
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.path))
    }

    func test_aTrailingOrDoubledSlashSaysItIsNotAFilePath() async throws {
        let a = await run(ReadPublishFileTool.self, #""path":"sub/""#)
        XCTAssertEqual(a, "“sub/” isn’t a file path.")
        let b = await run(ReadPublishFileTool.self, #""path":"a//b""#)
        XCTAssertEqual(b, "“a//b” isn’t a file path.")
    }

    func test_anOrdinaryPublishFileStillReadsWritesAndDeletes() async throws {
        let w = await run(WritePublishFileTool.self, #""path":"sub/a.tex","content":"hi""#)
        XCTAssertNil(w)
        let r = await run(ReadPublishFileTool.self, #""path":"sub/a.tex""#)
        XCTAssertNil(r)
        let d = await run(DeletePublishFileTool.self, #""path":"sub/a.tex""#)
        XCTAssertNil(d)
    }
}
