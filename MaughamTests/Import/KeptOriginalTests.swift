import QuickLookUI
import SwiftUI
import XCTest
@testable import MaughamCore
@testable import Maugham

/// An import's kept original is a file in Research and nothing else: no note,
/// no card and no intent, and nothing in Maugham writes it.
@MainActor
final class KeptOriginalTests: XCTestCase {

    private var root: URL!
    private var ds: DocumentStore!
    private var store: ProjectStore!
    private var registry: ProjectRegistry!

    override func setUp() async throws {
        root = TestTemp.root.appendingPathComponent("original-\(UUID().uuidString)")
        let parent = root!
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        Document.localIdentitiesForTesting = LocalIdentities.softwareForTesting()
        Document.deviceStateForTesting = OpLogDeviceState(fileURL: parent.appendingPathComponent("op-log-state.json"))
        root = try await NewProjectChoice.kind(.novel).create(named: "Harbour", in: parent, shape: .sections)
        try await open()
    }

    private func open() async throws {
        await ds?.close()
        ds = try await DocumentStore.open(url: root)
        store = try await ProjectStore.load(from: root)
        store.documentStore = ds
        ds.projectStore = store
        registry = ProjectRegistry()
        registry.register(url: root, store: store)
    }

    override func tearDown() async throws {
        await ds?.close()
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func keep(_ name: String, _ bytes: Data, title: String? = nil) async throws -> ResearchItem {
        let file = root.deletingLastPathComponent().appendingPathComponent(name)
        try bytes.write(to: file)
        return try await store.addResearchAsset(parentId: nil, fromURL: file, title: title, isOriginal: true)
    }

    private func keep(_ name: String, _ text: String) async throws -> ResearchItem { try await keep(name, Data(text.utf8)) }

    private func note(_ title: String, _ text: String) async throws -> ResearchItem {
        let item = try await store.addResearchTextNote(parentId: nil, title: title)
        try Data(text.utf8).write(to: url(item))
        return item
    }

    private func url(_ item: ResearchItem) throws -> URL { root.appendingPathComponent(try XCTUnwrap(item.path)) }
    private func bytes(_ item: ResearchItem) throws -> Data { try Data(contentsOf: url(item)) }

    private func call(_ tool: any MCPTool.Type, _ params: [String: Any]) async throws -> [String: Any] {
        var params = params
        params["project_id"] = ProjectIdentifier.id(for: root)
        let data = try await tool.handle(paramsJSON: try JSONSerialization.data(withJSONObject: params), registry: registry)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func refusal(_ tool: any MCPTool.Type, _ params: [String: Any]) async -> String {
        do { return "answered: \(try await call(tool, params))" } catch MCPError.invalidArgument(let message) { return message } catch { return "\(error)" }
    }

    private static let word = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0xFF, 0xFE, 0x9D, 0x81])

    // MARK: - What it is

    func test_itIsMarkedInTheManifestFromTheStart() async throws {
        let item = try await keep("Tide.docx", Self.word)
        XCTAssertEqual(item.role, .keptOriginal)
        XCTAssertEqual(item.kind, .document)
        try await open()
        XCTAssertEqual(store.findResearchItem(id: item.id, in: store.manifest.research)?.role, .keptOriginal)
        XCTAssertLessThanOrEqual(store.manifest.contentSchemaFloor, store.manifest.schemaVersion)
    }

    func test_aFileWithNoExtensionGetsNoDot() async throws {
        let item = try await keep("Old Story", "Rain.")
        XCTAssertEqual(item.path, "research/old-story")
        let second = try await keep("Old Story", "Snow.")
        XCTAssertEqual(second.path, "research/old-story-2")
        XCTAssertEqual(try bytes(item), Data("Rain.".utf8))
    }

    func test_itIsShownAndNotEdited() async throws {
        for (name, isText) in [("Tide.docx", false), ("Bell.md", true), ("Pier.txt", true)] {
            let item = try await keep(name, "Rain.")
            guard case .preview(let shown) = ProjectWindow.researchCentreRoute(id: item.id, in: store.manifest) else { return XCTFail(name) }
            XCTAssertEqual(shown.id, item.id)
            XCTAssertNil(ResearchTextRole.of(item, structure: store.manifest.structure, research: store.manifest.research), name)
            var lost = item
            lost.role = nil
            // A build that lost the mark: the Word file is safe, and a text one reads as a note.
            XCTAssertEqual(ResearchTextRole.of(lost, structure: [], research: []) != nil, isText, name)
        }
    }

    /// `craft-intent.md` is how a legacy intent note is found at the open, which
    /// takes its text for the book's and sends the file to the Trash.
    func test_anOriginalNamedCraftIntentIsNotTakenForTheBooksIntent() async throws {
        let item = try await keep("Craft Intent.md", "Not an intent.")
        XCTAssertEqual(item.path, "research/craft-intent.md")
        try await open()
        XCTAssertEqual(store.findResearchItem(id: item.id, in: store.manifest.research)?.role, .keptOriginal)
        XCTAssertEqual(try bytes(item), Data("Not an intent.".utf8))
        XCTAssertEqual(store.manifest.statements, [])
        XCTAssertEqual(ArtifactIndex.over(research: store.manifest.research, statements: [], structure: []).kind(of: item.id), .researchAsset)
    }

    // MARK: - Nothing writes it

    func test_noWriterReachesIt() async throws {
        let piece = try XCTUnwrap(TreeWalk.leaves(in: store.manifest.structure).first)
        let text = "He read [[\(piece.title)]] on the pier."
        let original = try await keep("Tide.md", text)
        let live = try await note("Notes", text)

        let results = await ProjectSearchEngine().search(query: "pier", options: SearchOptions(caseSensitive: false, wholeWord: false), in: store)
        XCTAssertEqual(Set(results.matches.map(\.documentPath)), [try XCTUnwrap(live.path)])
        _ = try await store.replaceAll(in: results, with: "quay")
        _ = try await store.renameStructureItem(id: piece.id, newTitle: "The Bell")
        let saved = await ds.saveResearchNote(itemId: original.id, text: "Gone.", by: .writer)
        XCTAssertEqual(saved, .notSavedSilently)

        XCTAssertEqual(try bytes(original), Data(text.utf8))
        XCTAssertEqual(try bytes(live), Data("He read [[The Bell]] on the quay.".utf8), "control: a note is reached by both")
    }

    func test_updateNoteRefusesInWords() async throws {
        for name in ["Tide.docx", "Tide.md"] {
            let item = try await keep(name, Self.word)
            let said = await refusal(UpdateNoteTool.self, ["research_id": item.id, "body": "Gone."])
            XCTAssertTrue(said.contains("is the original of an imported file, not a note"), said)
            XCTAssertEqual(try bytes(item), Self.word)
        }
        let item = try await keep("Pier.docx", Self.word)
        store.mutateResearchItem(id: item.id) { $0.role = nil }
        let said = await refusal(UpdateNoteTool.self, ["research_id": item.id, "body": "Gone."])
        XCTAssertTrue(said.contains("is a file Maugham can’t change as text"), said)
        XCTAssertEqual(try bytes(item), Self.word)
    }

    // MARK: - What reads it

    func test_readDocumentGivesAnOriginalsWordsOrSaysWhyNot() async throws {
        let text = try await call(ReadDocumentTool.self, ["document_id": try await keep("Tide.txt", "The tide.").id])
        XCTAssertEqual(text["text"] as? String, "The tide.")
        XCTAssertTrue((text["note"] as? String ?? "").contains("kept as it was"))
        let old = try await call(ReadDocumentTool.self, ["document_id": try await keep("Bell.txt", Data([0x63, 0x61, 0x66, 0xE9, 0x20, 0x62, 0x65, 0x6C, 0x6C])).id])
        XCTAssertEqual(old["text"] as? String, "café bell", "an encoding from before UTF-8, as the import read it")
        let word = try await keep("Pier.docx", Self.word)
        let said = await refusal(ReadDocumentTool.self, ["document_id": word.id])
        XCTAssertTrue(said.contains("(pier.docx) is the original of an imported file") && said.contains("Read the piece"), said)
        store.mutateResearchItem(id: word.id) { $0.role = nil }
        let unmarked = await refusal(ReadDocumentTool.self, ["document_id": word.id])
        XCTAssertTrue(unmarked.contains("is not a file this tool can read as text"), unmarked)
        let live = try await call(ReadDocumentTool.self, ["document_id": try await note("Notes", "Rain.").id])
        XCTAssertNil(live["note"], "control")
    }

    /// A Word or RTF file's words are read as an import reads them, never its codes.
    func test_readDocumentGivesTheWordsOfAFormattedFile() async throws {
        let rtf = Data(#"{\rtf1\ansi The \b tide\b0 .\par Rain.}"#.utf8)
        let word = try WordFixture(WordFixture.p(WordFixture.r("The pier."))).data()
        for (name, bytes, words) in [("Tide.rtf", rtf, "The **tide**.\n\nRain."), ("Pier.docx", word, "The pier.")] {
            let item = try await keep(name, bytes)
            let kept = try await call(ReadDocumentTool.self, ["document_id": item.id])
            XCTAssertEqual(kept["text"] as? String, words)
            XCTAssertTrue((kept["note"] as? String ?? "").contains("kept as it was"), "\(kept)")
            store.mutateResearchItem(id: item.id) { $0.role = nil }
            let own = try await call(ReadDocumentTool.self, ["document_id": item.id])
            XCTAssertEqual(own["text"] as? String, words)
            XCTAssertEqual(own["note"] as? String, "The words of a file Maugham does not change, read as an import reads them.")
        }
        let deep = try await keep("Deep.rtf", Data((#"{\rtf1 "# + String(repeating: "{", count: 5_000) + "a").utf8))
        let said = await refusal(ReadDocumentTool.self, ["document_id": deep.id])
        XCTAssertTrue(said.contains("not text this tool can read"), "bounded as an import is: \(said)")
    }

    /// What it could not carry across is said beside the words it gives.
    func test_readDocumentSaysWhatAFormattedFileLost() async throws {
        let item = try await keep("Tide.rtf", Data(#"{\rtf1\ansi The tide.{\footnote A note of five words.}}"#.utf8))
        store.mutateResearchItem(id: item.id) { $0.role = nil }
        let read = try await call(ReadDocumentTool.self, ["document_id": item.id])
        XCTAssertTrue((read["note"] as? String ?? "").contains("left out"), "\(read)")
    }

    func test_aPinnedRTFGivesACheckItsWords() async throws {
        let item = try await keep("Tide.rtf", #"{\rtf1\ansi The tide.}"#)
        let pin = PinnedReference(id: item.id, kind: .research(itemId: item.id), title: item.title)
        func body() -> CompilerOrchestrator.Environment.PinnedBody? {
            CompilerOrchestrator.Environment.pinnedBody(for: pin, store: store, projectRoot: root)
        }
        XCTAssertEqual(body(), .keptOriginal)
        store.mutateResearchItem(id: item.id) { $0.role = nil }
        XCTAssertEqual(body(), .text("The tide."))
        try Data("no".utf8).write(to: url(item))
        XCTAssertEqual(body(), .unreadable)
    }

    /// `list_canvas` says "item" and the id, and `list_research` what that is.
    func test_theCanvasShowsItAsAFileAndNotANote() async throws {
        let original = try await keep("Tide.md", "The tide."), live = try await note("Notes", "Rain.")
        let index = CanvasItemIndex.over(research: store.manifest.research)
        XCTAssertNotEqual(index.entry(of: original.id)?.kind, .researchNote)
        XCTAssertEqual(index.entry(of: original.id)?.kind.glyph, "doc", "as its row in the binder")
        XCTAssertEqual(index.entry(of: live.id)?.kind, .researchNote)
    }

    func test_aCheckIsToldOfItAndNotGivenItsWords() async throws {
        let original = try await keep("Tide.md", "The old words.")
        let live = try await note("Notes", "The new words.")
        let lines = CompilerOrchestrator.Environment.pinnedListingLines(
            PinnedShelf(sections: [PinnedSection(title: nil, references: [original, live].map {
                PinnedReference(id: $0.id, kind: .research(itemId: $0.id), title: $0.title)
            })]),
            body: { CompilerOrchestrator.Environment.pinnedBody(for: $0, store: self.store, projectRoot: self.root) })
            .joined(separator: "\n")
        XCTAssertFalse(lines.contains("The old words."), lines)
        XCTAssertTrue(lines.contains("Tide (\(original.id)) — the original of an imported file, kept as it was"), lines)
        XCTAssertTrue(lines.contains("The new words."), "control: \(lines)")
    }

    func test_itIsListedAndItsLinksAreNobodys() async throws {
        let original = try await keep("Tide.md", "See [[Bell]].")
        let live = try await note("Notes", "See [[Bell]].")
        let listed = try await call(ListResearchTool.self, [:])
        let items = try XCTUnwrap(listed["items"] as? [[String: Any]])
        XCTAssertEqual(items.first { $0["id"] as? String == original.id }?["kept_original"] as? Bool, true)
        XCTAssertNil(items.first { $0["id"] as? String == live.id }?["kept_original"])
        let params = try JSONSerialization.data(withJSONObject: ["project_id": ProjectIdentifier.id(for: root)])
        let edges = try JSONDecoder().decode([ListAllLinksTool.Edge].self, from: try await ListAllLinksTool.handle(paramsJSON: params, registry: registry))
        XCTAssertEqual(edges.map(\.from_id), [live.id])
    }

    /// The centre and the column beside it show the file through Quick Look,
    /// with the way to it; nothing there can be typed in.
    func test_itsPreviewShowsTheFile() async throws {
        let item = try await keep("Tide.rtf", #"{\rtf1\ansi The tide.}"#)
        let window = TestWindow.mount(ResearchPreview(projectURL: root, item: item), size: CGSize(width: 500, height: 400))
        defer { TestWindow.conceal(window) }
        window.contentView?.layoutSubtreeIfNeeded()
        var views = [try XCTUnwrap(window.contentView)], shown: [URL] = []
        while let view = views.popLast() {
            if let quickLook = view as? QLPreviewView { shown.append(try XCTUnwrap(quickLook.previewItem?.previewItemURL ?? nil)) }
            XCTAssertFalse((view as? NSTextView)?.isEditable ?? false)
            views += view.subviews
        }
        XCTAssertEqual(shown, [try url(item)])
    }

    /// The path comes from a synced manifest: Open must not start a program.
    func test_onlyAPlainDocumentIsOpened() throws {
        func offers(_ name: String, _ type: FileAttributeType? = .typeRegular, _ permissions: Int? = 0o644) -> Bool {
            FilePreview.offersOpen(name: name, type: type, permissions: permissions)
        }
        for name in ["a.docx", "a.DOC", "a.rtf", "a.txt", "a.text", "a.md", "a.markdown", "a.fountain", "a.fdr", "a.fdx", "a.fdxt", "a.pdf"] { XCTAssertTrue(offers(name), name) }
        for name in ["a", "a.", "a.app", "a.command", "a.sh", "a.docx.command", "a.pages", "a.webloc", "a.html", "a.zip", "a.terminal", ".docx"] {
            XCTAssertFalse(offers(name), name)
        }
        for type in [FileAttributeType.typeDirectory, .typeSymbolicLink, .typeUnknown, nil] { XCTAssertFalse(offers("a.docx", type)) }
        for permissions in [0o755, 0o744, 0o654, 0o645, nil] { XCTAssertFalse(offers("a.docx", .typeRegular, permissions)) }

        let folder = root.appendingPathComponent("research"), plain = folder.appendingPathComponent("a.docx")
        try Self.word.write(to: plain)
        XCTAssertTrue(FilePreview.mayOpen(plain))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("b.docx"), withDestinationURL: plain)
        XCTAssertFalse(FilePreview.mayOpen(folder.appendingPathComponent("b.docx")), "a link")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("c.docx"), withIntermediateDirectories: true)
        XCTAssertFalse(FilePreview.mayOpen(folder.appendingPathComponent("c.docx")), "a folder")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: plain.path)
        XCTAssertFalse(FilePreview.mayOpen(plain), "something that can be run")
        XCTAssertFalse(FilePreview.mayOpen(folder.appendingPathComponent("gone.docx")))
    }

    // MARK: - Filing it

    private func setWritable(_ writable: Bool, _ file: String) throws {
        try FileManager.default.setAttributes([.immutable: !writable], ofItemAtPath: root.appendingPathComponent(file).path)
    }

    /// A row or a group whose manifest save threw is not there for the next save
    /// to keep, and its file is not left for nobody to find.
    func test_whatTheManifestCouldNotKeepIsTakenBack() async throws {
        let before = store.manifest.research
        let files = { try FileManager.default.contentsOfDirectory(atPath: self.root.appendingPathComponent("research").path).sorted() }
        let there = try files()
        try setWritable(false, ProjectManifest.fileName)
        defer { try? setWritable(true, ProjectManifest.fileName) }
        do {
            _ = try await store.addResearchGroup(parentId: nil, title: "Imported files", role: nil)
            return XCTFail("premise: the manifest can’t be saved")
        } catch {}
        do {
            _ = try await keep("Tide.docx", Self.word)
            return XCTFail("premise: the manifest can’t be saved")
        } catch {}
        XCTAssertEqual(store.manifest.research, before)
        XCTAssertEqual(try files(), there)
        try setWritable(true, ProjectManifest.fileName)
        let group = try await store.addResearchGroup(parentId: nil, title: "Imported files", role: nil)
        XCTAssertEqual(group.title, "Imported files")
        XCTAssertEqual(group.path, "research/imported-files")
    }
}
