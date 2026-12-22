import XCTest
import MaughamCore
@testable import Maugham

/// `[words](https://address)` in a manuscript is a working link in every
/// published format: the words, styled as the text around them, and never the
/// address. Anything that shape holds which is not a web or mail address
/// prints exactly as it was typed.
final class PublishedWebLinkTests: XCTestCase {

    // MARK: - one piece, each format

    private struct Piece: ProjectASTBuilder.Source {
        let text: String
        var mode: ProjectAST.Mode = .prose
        func orderedPieces() -> [ProjectASTBuilder.PieceRef] {
            [.init(pieceID: "p1", title: "Title", mode: mode, displayText: text)]
        }
        func publishContext() -> PublishContext { .empty }
    }

    private func built(_ text: String, _ mode: ProjectAST.Mode = .prose)
        throws -> (ast: ProjectAST, resolution: PublishResolution) {
        let ast = try ProjectASTBuilder.build(from: Piece(text: text, mode: mode))
        return (ast, PublishResolution.resolve(ast, context: .empty, bodyTag: nil, imageAllowed: ["png"]))
    }

    private func latex(_ text: String, _ mode: ProjectAST.Mode = .prose) throws -> String {
        let book = try built(text, mode)
        return LaTeXBodyEmitter.emit(book.ast, resolution: book.resolution)
    }

    private func xhtml(_ text: String, _ mode: ProjectAST.Mode = .prose) throws -> String {
        let book = try built(text, mode)
        return XHTMLBodyEmitter.emit(book.ast, resolution: book.resolution)
    }

    private func docx(_ text: String) throws -> DOCXBody {
        let book = try built(text)
        return DOCXBodyEmitter.emit(
            bodies: [.init(ast: book.ast, resolution: book.resolution, bodyTag: nil, figureFiles: [:])],
            config: PublishConfig(), page: .letter)
    }

    /// `text`'s one paragraph as the emitter would print it with no link in
    /// it: the plain escape of what was typed.
    private func assertPrintsAsTyped(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        assertHolds(try latex(text), "\n" + LaTeXEscape.escape(text) + "\n", file: file, line: line)
        XCTAssertFalse(try latex(text).contains("MaughamWebLink"), file: file, line: line)
        assertHolds(try xhtml(text), "<p>" + XHTMLEscape.escape(text) + "</p>", file: file, line: line)
        XCTAssertFalse(try docx(text).bodyContent.contains("HYPERLINK"), file: file, line: line)
    }

    private func assertHolds(_ whole: String, _ part: String, _ note: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(whole.contains(part), "\(note)\nno \(part)\nin \(whole)", file: file, line: line)
    }

    // MARK: - the link, format by format

    func test_aLink_isItsWordsInEveryFormat() throws {
        let text = "See [the site](https://example.com/a) today."
        assertHolds(try latex(text), "See \\MaughamWebLink{https://example.com/a}{the site} today.")
        assertHolds(try xhtml(text),
                    "<p>See <a class=\"web-link\" href=\"https://example.com/a\">the site</a> today.</p>")
        let word = try docx(text).bodyContent
        XCTAssertTrue(word.contains(" HYPERLINK &quot;https://example.com/a&quot; "), word)
        let printed = try XMLDocument(xmlString: docx(text).documentXML)
        let shown = try printed.nodes(forXPath: "//*[name()='w:t']").compactMap(\.stringValue).joined()
        XCTAssertEqual(shown, "TitleSee the site today.")
    }

    func test_aLinkTakesTheStyleAroundIt_andItsOwn() throws {
        let text = "**see [the *old* site](https://example.com) now**"
        assertHolds(try latex(text),
                    "\\textbf{see }\\MaughamWebLink{https://example.com}{\\textbf{the }\\textbf{\\emph{old}}\\textbf{ site}}"
                    + "\\textbf{ now}")
        XCTAssertTrue(try xhtml("~~[gone](https://example.com)~~").contains(
            "<a class=\"web-link\" href=\"https://example.com\"><s>gone</s></a>"))
        XCTAssertTrue(try docx("*[old](https://example.com)*").bodyContent.contains(
            "<w:r><w:rPr><w:i/></w:rPr><w:t xml:space=\"preserve\">old</w:t></w:r>"))
    }

    /// Headings, lists, quotes, tables, footnotes and captions.
    func test_aLinkWorksWhereverProseDoes() throws {
        let link = "[w](https://e.com/x)"
        let places = [
            "# Head \(link)", "- item \(link)", "> quote \(link)",
            "| \(link) | b |\n|---|---|\n| c | \(link) |\nTable: cap \(link)",
            "Note[^1].\n\n[^1]: Said \(link).",
        ]
        for text in places {
            let expected = text.components(separatedBy: link).count - 1
            let (tex, html) = (try latex(text), try xhtml(text))
            // An argument holds a number; its address is on a line before it.
            let inArgument = !text.hasPrefix("-") && !text.hasPrefix(">")
            for n in 1...expected {
                assertHolds(tex, inArgument ? "{\\MaughamStoredWebLink{\(n)}{w}}" : "\\MaughamWebLink{https://e.com/x}{w}", text)
            }
            let stored = tex.components(separatedBy: "\n").filter { $0.hasPrefix("\\MaughamWebAddress{") }
            XCTAssertEqual(stored, inArgument ? (1...expected).map { "\\MaughamWebAddress{\($0)}{https://e.com/x}%" } : [], tex)
            XCTAssertEqual(html.components(separatedBy: "<a class=\"web-link\" href=\"https://e.com/x\">w</a>").count - 1,
                           expected, "\(text)\n\(html)")
            let word = try docx(text)
            XCTAssertEqual((word.bodyContent + word.footnoteElements).components(separatedBy: "HYPERLINK").count - 1,
                           expected, text)
        }
        // A figure's caption: the image is not on disk, so the line prints
        // literally, but its caption is still parsed.
        let figure = "![Cap \(link) end](../research/a.png)"
        let ast = try built(figure).ast
        XCTAssertEqual(ast.sections[0].nodes.count, 1)
        guard case .prose(.figure(let caption, let path, _)) = ast.sections[0].nodes[0] else {
            return XCTFail("the line is no figure: \(ast.sections[0].nodes)")
        }
        XCTAssertEqual(path, "../research/a.png")
        XCTAssertEqual(PlainText.of(caption), "Cap w end")
    }

    /// The contents, the lists of figures and tables, and a reference by a
    /// heading's words read the words alone.
    func test_theContentsEntryIsTheWordsAlone() throws {
        let tex = try latex("## On [the *site*](https://example.com/a%20b) {#sec:on}\n\nSee @sec:on.")
        XCTAssertTrue(tex.contains("\\addcontentsline{toc}{subsection}{On the site}"), tex)
        XCTAssertTrue(tex.contains("{On the site}.") || tex.contains("{Section"), tex)
        XCTAssertTrue(tex.contains(
            "\\MaughamWebAddress{1}{https://example.com/a\\%20b}%\n\\hypertarget{lbl-sec-on}{}\n"
            + "\\subsection*{On {\\MaughamStoredWebLink{1}{the \\emph{site}}}}"), tex)
    }

    // MARK: - addresses

    /// Nothing in an address can open a command, an attribute or a field.
    func test_anAddressIsEscapedForEachFormat() throws {
        let cases: [(typed: String, address: String, latex: String)] = [
            ("https://e.com/a%20b", "https://e.com/a%20b", #"https://e.com/a\%20b"#),
            ("https://e.com/100%", "https://e.com/100%25", #"https://e.com/100\%25"#),
            ("https://e.com/p#frag", "https://e.com/p#frag", ##"https://e.com/p\#frag"##),
            ("https://e.com/a_b?x=1&y=2", "https://e.com/a_b?x=1&y=2", #"https://e.com/a\_b?x=1\&y=2"#),
            ("https://e.com/~me", "https://e.com/~me", #"https://e.com/\string~me"#),
            (#"https://e.com/a\input{x}"#, "https://e.com/a%5Cinput%7Bx%7D", #"https://e.com/a\%5Cinput\%7Bx\%7D"#),
            ("https://e.com/\"onclick='x'<b>", "https://e.com/%22onclick='x'%3Cb%3E",
             #"https://e.com/\%22onclick='x'\%3Cb\%3E"#),
            ("https://e.com/$^`|", "https://e.com/$%5E%60%7C", #"https://e.com/\string$\%5E\%60\%7C"#),
            ("https://e.com/a[1]", "https://e.com/a%5B1%5D", #"https://e.com/a\%5B1\%5D"#),
            ("<https://e.com/a b>", "https://e.com/a%20b", #"https://e.com/a\%20b"#),
            ("https://en.wikipedia.org/wiki/Heat_(film)", "https://en.wikipedia.org/wiki/Heat_(film)",
             #"https://en.wikipedia.org/wiki/Heat\_(film)"#),
            ("https://пример.рф/путь", "https://xn--e1afmkfd.xn--p1ai/%D0%BF%D1%83%D1%82%D1%8C",
             #"https://xn--e1afmkfd.xn--p1ai/\%D0\%BF\%D1\%83\%D1\%82\%D1\%8C"#),
            ("mailto:mary@example.com?subject=a%20b", "mailto:mary@example.com?subject=a%20b",
             #"mailto:mary@example.com?subject=a\%20b"#),
            ("HTTPS://E.com/A", "HTTPS://E.com/A", "HTTPS://E.com/A"),
        ]
        for c in cases {
            // A code span would be read first: the backtick goes in alone.
            let text = "An [x](\(c.typed)) end."
            assertHolds(try latex(text), "An \\MaughamWebLink{\(c.latex)}{x} end.", c.typed)
            let page = try XMLDocument(xmlString: "<r>" + xhtml(text) + "</r>")
            XCTAssertEqual(try page.nodes(forXPath: "//a/@href").map(\.stringValue), [c.address], c.typed)
            XCTAssertEqual(try page.nodes(forXPath: "//a").count, 1)
            XCTAssertEqual(try page.nodes(forXPath: "//a/@*").count, 2, "class and href alone: \(c.typed)")
            let word = try XMLDocument(xmlString: docx(text).documentXML)
            XCTAssertEqual(try word.nodes(forXPath: "//*[name()='w:instrText']").map(\.stringValue),
                           [" HYPERLINK \"\(c.address)\" "], c.typed)
        }
    }

    /// The allow-list: everything else keeps today's look.
    func test_onlyAWebOrMailAddressLinks() throws {
        for typed in ["[x](../a.md)", "[x](a.html)", "[x](#here)", "[x]()", "[x](<>)", "[x](//e.com/a)",
                      "[x](javascript:alert(1))", "[x](JavaScript://e.com/%0aalert(1))",
                      "[x](file:///etc/passwd)", "[x](data:text/html,hi)", "[x](ftp://e.com/a)",
                      "[x](https:)", "[x](https://)", "[x](https:///a)", "[x](https:e.com)",
                      "[x](mailto:)", "[x](mailto:nobody)",
                      "[x](https://e.com/a b)", "[x](https://e.com/a", "[x] (https://e.com)",
                      "[](https://e.com)", "[ ](https://e.com)", "[x](https://e.com \"t\" y)"] {
            try assertPrintsAsTyped(typed)
        }
    }

    func test_theBareForms_printAsTyped() throws {
        try assertPrintsAsTyped("At <https://example.com/a> or https://example.com/b_c or mary@example.com.")
    }

    // MARK: - what is already something else

    func test_otherBracketsStayWhatTheyAre() throws {
        // An inline image, an escaped bracket, a wiki link.
        try assertPrintsAsTyped("Here ![alt](https://e.com/a.png) inline")
        try assertPrintsAsTyped("Here [![alt](https://e.com/a.png)](https://e.com) inline")
        try assertPrintsAsTyped(#"Not \[a link](https://e.com)"#)
        XCTAssertTrue(try latex("[[Letters]](https://e.com)").contains(
            "\\wikilink{Letters}{Letters}(https://e.com)"))
        // A footnote mark and a citation, followed by brackets.
        XCTAssertTrue(try latex("A[^1](https://e.com)\n\n[^1]: Note.").contains("\\footnote[1]{Note.}(https://e.com)"))
        XCTAssertTrue(try latex("[@key](https://e.com)").contains("[@key](https://e.com)"))
        // Code keeps its brackets.
        XCTAssertTrue(try latex("`[x](https://e.com)`").contains("\\texttt{[x](https://e.com)}"))
        XCTAssertFalse(try latex("```\n[x](https://e.com)\n```").contains("MaughamWebLink"))
    }

    /// Fountain has no link; its notes stay out of the script.
    func test_aScreenplayPrintsWhatWasTyped() throws {
        let text = "INT. ROOM - DAY\n\nA sign: [x](https://e.com). [[ask her]] End."
        assertHolds(try latex(text, .fountain), "A sign: [x](https://e.com).")
        XCTAssertFalse(try latex(text, .fountain).contains("ask her"))
        XCTAssertFalse(try xhtml(text, .fountain).contains("<a "))
    }

    /// Footnote marks and cross-references are links of their own, and no
    /// format can hold one link inside another.
    func test_aLinkNeverHoldsAnother() throws {
        let html = try xhtml("Go [to the[^1] site](https://e.com).\n\n[^1]: Note.")
        XCTAssertTrue(html.contains("<a class=\"web-link\" href=\"https://e.com\">to the</a><sup><a epub:type"), html)
        XCTAssertTrue(html.contains("</a></sup><a class=\"web-link\" href=\"https://e.com\"> site</a>."), html)
        let nested = try xhtml("[a [b](https://e.com/b) c](https://e.com/c)")
        XCTAssertTrue(nested.contains("[a <a class=\"web-link\" href=\"https://e.com/b\">b</a> c](https://e.com/c)"), nested)
    }

    // MARK: - an old project

    /// The body brings the macro only when it has a link, so every other body
    /// keeps its bytes, and the fallback needs nothing from the template.
    func test_theFallbackIsInABodyWithALink_andInNoOther() throws {
        let fallback = "\\ifdefined\\MaughamWebLink\\else\\protected\\gdef\\MaughamWebLink#1#2"
        XCTAssertTrue(try latex("[x](https://e.com)").contains(fallback))
        XCTAssertTrue(try latex("A[^1].\n\n[^1]: [x](https://e.com)").contains(fallback))
        XCTAssertFalse(try latex("No link [here] (at all).").contains("MaughamWeb"))
        XCTAssertFalse(try latex("[x](../a.md)").contains("MaughamWeb"))
    }
}
