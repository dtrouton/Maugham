import XCTest
import MaughamCore
@testable import Maugham

/// The reader of `[words](address)`: what is a link, and the runs it becomes.
final class WebLinkScannerTests: XCTestCase {

    private func parse(_ s: String) -> [ProjectAST.Inline] { InlineParser.parse(s) }

    private func link(_ words: [ProjectAST.Inline], _ url: String) throws -> ProjectAST.Inline {
        .link(words, address: try XCTUnwrap(WebAddress(url)))
    }

    func test_twoLinksInOneLine() throws {
        XCTAssertEqual(parse("[a](https://a.com), [b](https://b.com)."),
                       [try link([.text("a")], "https://a.com"), .text(", "),
                        try link([.text("b")], "https://b.com"), .text(".")])
    }

    func test_balancedBracketsInTheAddressAndTheWords() throws {
        XCTAssertEqual(parse("[Heat [1995]](https://en.wikipedia.org/wiki/Heat_(film)) (film)"),
                       [try link([.text("Heat [1995]")], "https://en.wikipedia.org/wiki/Heat_(film)"),
                        .text(" (film)")])
    }

    func test_anEscapedBracketIsTheBracketAlone() throws {
        XCTAssertEqual(parse(#"[a \] b](https://a.com/\(x)"#), [try link([.text("a ] b")], "https://a.com/(x")])
        // Outside a link the backslash prints, as it always has.
        XCTAssertEqual(parse(#"a \] b"#), [.text(#"a \] b"#)])
    }

    /// Straight quotes, and the curly ones the editor makes of them.
    func test_aTitleIsReadAndDropped() throws {
        for title in ["\"c d\"", "'c d'", "(c d)", "\u{201C}c d\u{201D}", "\u{2018}c d\u{2019}"] {
            XCTAssertEqual(parse("[a](https://b.com \(title))."),
                           [try link([.text("a")], "https://b.com"), .text(".")], title)
        }
    }

    /// A paragraph of titles nobody closed was gone through to its end from each
    /// of them, in every preview (#175 I8).
    func test_titlesNobodyClosedAreLookedForOnce() throws {
        for (piece, end) in [("[x](a (", ""), ("[x](a (", ") y"), ("[x](a \"", ""), ("[x](a \u{201C}", "\u{201D}"), ("[x](a (\\", "")] {
            let text = String(repeating: piece, count: 2_000) + end
            var steps = 0
            XCTAssertEqual(WebLinkScanner.scan(text as NSString, solid: [], markers: [], titleSteps: &steps), [], piece)
            XCTAssertLessThan(steps, 2 * text.utf16.count, piece)
        }
        // What was found once is not taken for the end of a later title, and an
        // escaped mark ends none.
        XCTAssertEqual(parse(#"[a](https://a.com (b) [c](https://c.com (d)) [e](https://e.com "f") [g](https://g.com (\)))"#),
                       [.text("[a](https://a.com (b) "), try link([.text("c")], "https://c.com"), .text(" "),
                        try link([.text("e")], "https://e.com"), .text(" "), try link([.text("g")], "https://g.com")])
    }

    /// Emphasis marks in an address are the address's.
    func test_anAddressTakesNoPartInEmphasis() throws {
        XCTAssertEqual(parse("*a [b](https://b.com/x*y) c*"),
                       [.emphasis([.text("a ")]), try link([.emphasis([.text("b")])], "https://b.com/x*y"),
                        .emphasis([.text(" c")])])
        XCTAssertEqual(parse("[a](https://b.com/@fig:x) @fig:y"),
                       [try link([.text("a")], "https://b.com/@fig:x"), .text(" "),
                        .crossRef(try XCTUnwrap(ManuscriptLabel(reference: "fig:y")))])
    }

    func test_codeAndCitationsStayInTheWords() throws {
        XCTAssertEqual(parse("[see `x]` [@smith]](https://b.com)"),
                       [try link([.text("see "), .code("x]"), .text(" "),
                                  .citation([.init(key: "smith", locator: nil)])], "https://b.com")])
    }

    func test_aCrossReferenceBreaksTheLink() throws {
        XCTAssertEqual(parse("[see @fig:map here](https://b.com)"),
                       [try link([.text("see ")], "https://b.com"),
                        .crossRef(try XCTUnwrap(ManuscriptLabel(reference: "fig:map"))),
                        try link([.text(" here")], "https://b.com")])
    }

    /// Read as a browser would read it, this host is not the one it shows.
    func test_anAddressWhoseHostIsNotPlain_isRefused() {
        for typed in ["https://good.com\\@bad.com", "https://a b.com", "https://a%2Fb.com", "https://e.com:80a",
                      " https://e.com", "https://e.com/\n", "xhttps://e.com"] {
            XCTAssertNil(WebAddress(typed), typed)
        }
        XCTAssertEqual(WebAddress("https://[::1]:80/a")?.url, "https://[::1]:80/a")
        XCTAssertEqual(WebAddress("http://e.com?a#b#c")?.url, "http://e.com?a#b%23c")
    }

    /// The census names the kind, so a designer is told to account for it.
    func test_theCensusNamesALink_andWhatItsWordsHold() throws {
        let ast = ProjectAST(sections: [.init(pieceID: "p1", title: "T", mode: .prose, nodes: [
            .paragraph([try link([.strong([.text("a")])], "https://b.com")]),
        ])])
        XCTAssertEqual(ElementCensus.take(from: ast).kinds, [.paragraph, .link, .strong])
        XCTAssertEqual(ElementCensus.label(for: .link), "web link")
    }

    /// A caption moved into a figure line keeps its web links; any other
    /// `](` is still opened, so the line stays one figure.
    func test_aKeptCaptionKeepsItsLinks() {
        let linked = "Sales, from [the bank](https://b.com/x_(1))"
        XCTAssertEqual(FigureIngest.keptCaption(linked), linked)
        XCTAssertEqual(FigureIngest.keptCaption("a [b](c.md) d"), "a [b] (c.md) d")
    }
}
