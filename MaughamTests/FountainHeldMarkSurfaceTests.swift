import XCTest
import MaughamCore
@testable import Maugham

/// The backslash that holds a typed mark as text, wherever a script is read.
/// The tokenizer's own part is `FountainHeldMarkTests`, in MaughamCore.
final class FountainHeldMarkSurfaceTests: XCTestCase {

    private func nodes(_ text: String) -> [ProjectAST.FountainNode] { FountainNodeMapper.map(FountainTokenizer().parse(text)) }

    private let script = """
        INT. PIER #9#\\

        \\.38 calibre.
        \\@home

        MARA ^\\
        \\.38 calibre?
        \\[[so]] she [[a note]] said
        \\*No\\*

        > a <\\
        """

    func test_publishPrintsTheMarkAndNotTheBackslash() {
        let want: [ProjectAST.FountainNode] = [
            .sceneHeading("INT. PIER #9#", sceneNumber: nil), .action([.text(".38 calibre."), .lineBreak, .text("@home")]),
            .character("MARA ^"),
            .dialogue([.text(".38 calibre?"), .lineBreak, .text("[[so]] she said"), .lineBreak, .text("*No*")]), .transition("a <"),
        ]
        XCTAssertEqual(nodes(script), want)
        // Speech with no name over it, and the start of a line that is not one.
        XCTAssertEqual(nodes("Rain.\n\\~50 gulls"), [.action([.text("Rain."), .lineBreak, .text("~50 gulls")])])
        XCTAssertEqual(nodes("!\\.38 a \\.38"), [.action([.text("\\.38 a \\.38")])])
        XCTAssertEqual(nodes("![[a note]] So."), [.action([.text("So.")])])
    }

    func test_neitherPDFNorEPUBShowsIt() {
        let section = ProjectAST.Section(pieceID: "p1", title: "T", mode: .fountain, nodes: nodes(script).map { .fountain($0) })
        let ast = ProjectAST(sections: [section])
        let tex = LaTeXBodyEmitter.emit(ast)
        XCTAssertFalse(tex.contains("textbackslash"), tex)
        XCTAssertTrue(tex.contains("\\action{.38 calibre.\\newline @home}"), tex)
        let page = XHTMLBodyEmitter.emit(ast)
        XCTAssertFalse(page.contains("\\"), page)
        XCTAssertTrue(page.contains("<p class=\"scene-heading\">INT. PIER #9#</p>"), page)
        XCTAssertTrue(page.contains("<p class=\"character\">MARA ^</p>"), page)
    }

    func test_theListsOfScenesAndNamesAreWithoutIt() {
        let scenes = PieceFoldIndex.sceneEntries(docId: "pc-1", sequence: ["p1"], paragraphs: ["p1": "INT. PIER #9#\\"])
        XCTAssertEqual(scenes, [.scene(docId: "pc-1", paragraphId: "p1", heading: "INT. PIER #9#")])
        XCTAssertEqual(FountainTokenizer().parse(script).characterNames, ["MARA ^"])
        XCTAssertEqual(FountainTokenizer().parse(script).sceneSummaries().map(\.line.content), ["INT. PIER #9#"])
    }

    /// A translated line that takes a mark for its type needs no other.
    func test_aTranslationsHeldMarkIsHeldByTheMarkItIsGiven() {
        func printed(_ source: String, _ translated: String) -> [ProjectAST.FountainNode] {
            nodes(TranslatedFountainStructure.preserving(source: source, translated: translated))
        }
        XCTAssertEqual(printed("\\.38 calibre", "\\.38 КАЛИБАР"), [.action([.text(".38 КАЛИБАР")])])
        XCTAssertEqual(printed("\\.38 calibre", "\\.38 kalibar"), [.action([.text(".38 kalibar")])])
        XCTAssertEqual(printed("Rain.", "\\КИША"), [.action([.text("\\КИША")])])
    }
}
