import XCTest
import MaughamCore
@testable import MaughamPhone

/// Unit coverage for the pure Read-tab icon/eligibility mapping (E.3). The views
/// are build-verified; this pins the branching logic the rows depend on.
final class ReadIconsTests: XCTestCase {

    func test_projectTypeSymbol_perType() {
        XCTAssertEqual(ProjectType.shortStory.symbolName, "doc.text")
        XCTAssertEqual(ProjectType.novel.symbolName, "book.closed")
        XCTAssertEqual(ProjectType.screenplay.symbolName, "film")
        XCTAssertEqual(ProjectType.collection.symbolName, "books.vertical")
        XCTAssertEqual(ProjectType.unknown.symbolName, "questionmark.folder")
    }

    func test_structureSymbol_group_isFolder() {
        let group = StructureItem(id: "g_1", title: "Act I", type: .group)
        XCTAssertEqual(ReadIcons.structureSymbol(group), "folder")
    }

    func test_structureSymbol_documentByExtension() {
        let md = StructureItem(id: "d_1", title: "Ch1", type: .document, path: "manuscript/ch1.md")
        let fountain = StructureItem(id: "d_2", title: "Scene", type: .document, path: "script.fountain")
        XCTAssertEqual(ReadIcons.structureSymbol(md), "doc.text")
        XCTAssertEqual(ReadIcons.structureSymbol(fountain), "film")
        let upper = StructureItem(id: "d_4", title: "Scene", type: .document, path: "script.FOUNTAIN")
        let txt = StructureItem(id: "d_5", title: "Raw", type: .document, path: "notes.txt")
        XCTAssertEqual(ReadIcons.structureSymbol(upper), "film")
        XCTAssertEqual(ReadIcons.structureSymbol(txt), "doc")
    }

    func test_structureSymbol_pathlessDocument_fallsBackToGenericPage() {
        let doc = StructureItem(id: "d_3", title: "Stub", type: .document, path: nil)
        XCTAssertEqual(ReadIcons.structureSymbol(doc), "doc")
    }

    func test_researchSymbol_perKind() {
        XCTAssertEqual(ReadIcons.researchSymbol(.image), "photo")
        XCTAssertEqual(ReadIcons.researchSymbol(.document), "doc.text")
        XCTAssertEqual(ReadIcons.researchSymbol(.pdf), "doc.richtext")
        XCTAssertEqual(ReadIcons.researchSymbol(.audio), "waveform")
        XCTAssertEqual(ReadIcons.researchSymbol(.link), "link")
        XCTAssertEqual(ReadIcons.researchSymbol(nil), "doc")
    }

    func test_isReadableResearch_onlyTextDocumentsWithPath() {
        let doc = ResearchItem(id: "r_1", title: "Notes", type: .asset, kind: .document, path: "research/notes.md")
        XCTAssertTrue(ReadIcons.isReadableResearch(doc, structure: []))

        // nil kind with a path is treated as openable text.
        let untyped = ResearchItem(id: "r_2", title: "Loose", type: .asset, kind: nil, path: "research/x.md")
        XCTAssertTrue(ReadIcons.isReadableResearch(untyped, structure: []))

        // Media/link kinds are listed but not openable in the text reader.
        let image = ResearchItem(id: "r_3", title: "Map", type: .asset, kind: .image, path: "research/map.png")
        XCTAssertFalse(ReadIcons.isReadableResearch(image, structure: []))

        // A group is not an asset.
        let group = ResearchItem(id: "r_4", title: "Refs", type: .group)
        XCTAssertFalse(ReadIcons.isReadableResearch(group, structure: []))

        // A path-less document can't be opened.
        let pathless = ResearchItem(id: "r_5", title: "Stub", type: .asset, kind: .document, path: nil)
        XCTAssertFalse(ReadIcons.isReadableResearch(pathless, structure: []))
    }

    /// An import's kept original is not listed, and nor is a Word file whose
    /// mark another build has lost: the reader would show its bytes as text.
    func test_isReadableResearch_notAnImportsOriginal() {
        func readable(_ path: String, _ role: ResearchRole?) -> Bool {
            ReadIcons.isReadableResearch(
                ResearchItem(id: "r_o", title: "Tide", type: .asset, kind: .document, path: path, role: role), structure: [])
        }
        XCTAssertFalse(readable("research/tide.docx", .keptOriginal))
        XCTAssertFalse(readable("research/tide.docx", nil))
        XCTAssertFalse(readable("research/tide.md", .keptOriginal))
        XCTAssertTrue(readable("research/tide.md", nil), "control")
    }

    /// A synced manifest's `.document` naming a manuscript or an op-log path is
    /// not research (#156 N9); a piece's own research folder is.
    func test_isReadableResearch_onlyInsideAResearchRoot() {
        let piece = StructureItem(id: "p_1", title: "One", type: .document, path: "pieces/01-one/one.md", pieceKind: .loose)
        let structure = [piece]
        let manuscript = ResearchItem(id: "r_6", title: "Chapter", type: .asset, kind: .document, path: "manuscript/ch1.md")
        XCTAssertFalse(ReadIcons.isReadableResearch(manuscript, structure: structure))
        let opLog = ResearchItem(id: "r_7", title: "Log", type: .asset, kind: .document, path: ".maugham/ops/x.jsonl")
        XCTAssertFalse(ReadIcons.isReadableResearch(opLog, structure: structure))
        let shared = ResearchItem(id: "r_8", title: "Shared", type: .asset, kind: .document, path: "research/n.md")
        XCTAssertTrue(ReadIcons.isReadableResearch(shared, structure: structure))
        let own = ResearchItem(id: "r_9", title: "Own", type: .asset, kind: .document, path: "pieces/01-one/research/n.md")
        XCTAssertTrue(ReadIcons.isReadableResearch(own, structure: structure))
    }
}
