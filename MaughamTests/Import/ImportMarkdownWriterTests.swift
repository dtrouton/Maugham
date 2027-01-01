import XCTest
import MaughamCore
@testable import Maugham

/// What the writer writes, read back by the readers Publish and the editor use.
final class ImportMarkdownWriterTests: XCTestCase {

    // MARK: - Building

    private func run(_ text: String, _ traits: EmphasisTraits = [], link: String? = nil,
                     comments: [String] = [], _ revision: ImportedRun.Revision? = nil) -> ImportedRun {
        ImportedRun(text: text, traits: traits, link: link, comments: comments, revision: revision)
    }

    private func note(_ id: String) -> ImportedRun { ImportedRun(text: "", footnote: id) }

    private func para(_ role: ImportedParagraph.Role = .body, _ runs: ImportedRun...) -> ImportedParagraph {
        ImportedParagraph(role: role, runs: runs)
    }

    private func write(_ paragraphs: ImportedParagraph...) -> WrittenText {
        MarkdownWriter.write(ImportedDocument(paragraphs: paragraphs))
    }

    private func write(_ text: String) -> WrittenText { write(para(.body, run(text))) }

    // MARK: - Reading back

    private struct Read: Equatable, CustomStringConvertible {
        var kind: String
        var scalars: [Unicode.Scalar] = []
        var traits: [EmphasisTraits] = []
        var string: String { var s = ""; s.unicodeScalars.append(contentsOf: scalars); return s }
        var description: String { "\(kind): \(string.debugDescription) \(traits.map(\.rawValue))" }

        mutating func add(_ text: String, _ look: EmphasisTraits) {
            for scalar in text.unicodeScalars { scalars.append(scalar); traits.append(look) }
        }

        mutating func add(_ nodes: [ProjectAST.Inline], _ look: EmphasisTraits = []) {
            for node in nodes {
                switch node {
                case .text(let text): add(text, look)
                case .emphasis(let inner): add(inner, look.union(.italic))
                case .strong(let inner): add(inner, look.union(.bold))
                case .strikethrough(let inner): add(inner, look.union(.strikethrough))
                case .lineBreak: add("\n", look)
                case .footnoteRef(let label): add("‡\(label)", look)
                // One the document has, as it is written. Any other was typed.
                case .link(let inner, let address) where address.url.contains(ImportMarkdownWriterTests.address):
                    add("[", look); add(inner, look); add("](\(address.url))", look)
                case .code, .wikiLink, .link, .citation, .crossRef, .underline: add("<\(node)>", look)
                }
            }
        }
    }

    /// Publish's own reading of a manuscript, flattened.
    private func publishReads(_ written: WrittenText) -> [Read] {
        let ast = ProjectASTBuilder.build(pieces: [.init(
            pieceID: "a", title: "A", mode: .prose, displayText: written.text)])
        func reads(_ node: ProjectAST.ProseNode) -> [Read] {
            var read = Read(kind: "body")
            switch node {
            case .paragraph(let inline): read.add(inline)
            case .heading(let level, let inline, let label):
                read.kind = "h\(level)" + (label == nil ? "" : " labelled"); read.add(inline)
            case .blockquote(let inner):
                return inner.flatMap(reads).map { var q = $0; q.kind = "quote " + q.kind; return q }
            case .sceneBreak: read.kind = "break"
            case .list(_, let items):
                return items.map { var r = Read(kind: "item"); r.add($0); return r }
            case .table(let header, _, let rows, let caption, _):
                read.kind = caption == nil ? "table" : "captioned table"
                for row in [header] + rows { for cell in row { read.add(cell); read.add("|", []) } }
            case .figure(let caption, let path, _): read.kind = "figure \(path)"; read.add(caption)
            case .verbatim(let lines): read.kind = "code"; read.add(lines.joined(separator: "\n"), [])
            }
            return [read]
        }
        return ast.sections[0].nodes.flatMap { node -> [Read] in
            if case .prose(let prose) = node { return reads(prose) }
            XCTFail("not prose"); return []
        }
    }

    /// Read back as `texts`, all plain body paragraphs with no emphasis.
    private func assertReads(_ written: WrittenText, _ texts: [String],
                             file: StaticString = #filePath, line: UInt = #line) {
        let read = publishReads(written)
        XCTAssertEqual(read.map(\.kind), texts.map { _ in "body" }, written.text, file: file, line: line)
        XCTAssertEqual(read.map(\.string), texts, file: file, line: line)
        XCTAssertTrue(read.allSatisfy { $0.traits.allSatisfy(\.isEmpty) }, written.text, file: file, line: line)
    }

    // MARK: - Blocks

    func test_eachRoleIsWrittenInTheManuscriptsOwnForm() {
        let written = write(
            para(.title, run("The Tin Harbour")), para(.heading(level: 2), run("One")),
            para(.body, run("Rain fell.")), para(.quote, run("Go home,\nit said.")), para(.sceneBreak),
            para(.listItem(level: 0, number: nil), run("rope")), para(.listItem(level: 1, number: nil), run("knots")),
            para(.listItem(level: 0, number: nil), run("lamp")),
            para(.listItem(level: 0, number: 1), run("first")), para(.listItem(level: 0, number: 2), run("second")),
            para(.listItem(level: 0, number: 1), run("again")), para(.verbatim, run("already *Markdown*")))
        XCTAssertEqual(written.paragraphs, [
            "# The Tin Harbour", "## One", "Rain fell.", "> Go home,  \n> it said.", "---",
            "- rope\n    - knots\n- lamp", "1. first\n2. second", "1. again", "already *Markdown*",
        ])
        XCTAssertEqual(written.losses.all, [ImportLoss(kind: .nestedLists, count: 1)])
        XCTAssertEqual(publishReads(written).map(\.kind),
                       ["h1", "h2", "body", "quote body", "break", "item", "item", "item", "item", "item", "item", "body"])
    }

    func test_aBlankLineInAParagraphMakesTwoAndASingleBreakIsHard() {
        let written = write("One line\nand another\n \t\nthen more\n")
        XCTAssertEqual(written.paragraphs, ["One line  \nand another", "then more"])
        assertReads(written, ["One line\nand another", "then more"])
    }

    func test_everyKindOfLineBreakIsOne() {
        for mark in ["\n", "\r", "\r\n", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"] {
            XCTAssertEqual(write("a\(mark)b").paragraphs, ["a  \nb"], mark.debugDescription)
        }
    }

    func test_blankParagraphsAreDroppedAndSpacesInsideAreKept() {
        let written = write(para(), para(.body, run(" \t\u{A0}")), para(.body, run("  He left.  She\u{A0}stayed.  ")))
        XCTAssertEqual(written.text, "He left.  She\u{A0}stayed.")
        XCTAssertEqual(written.losses.all, [])
    }

    /// French sets one inside its quotes and before `!`. The narrow kind is not
    /// in the font a book is set in by default, so the page would have no space.
    func test_aNonBreakingSpaceIsKeptAndANarrowOneIsMadeTheUsualWidth() {
        let plain = write("\u{AB}\u{A0}Oui\u{A0}\u{BB}, dit-elle\u{A0}!")
        XCTAssertEqual(plain.text, "\u{AB}\u{A0}Oui\u{A0}\u{BB}, dit-elle\u{A0}!")
        assertReads(plain, [plain.text])
        XCTAssertEqual(ParagraphParser.parse(plain.text).map(\.text), [plain.text])
        let narrow = write("\u{AB}\u{202F}Oui\u{202F}\u{BB}, dit-elle\u{A0}!")
        XCTAssertEqual(narrow.text, plain.text)
        XCTAssertEqual(narrow.losses.all, [ImportLoss(kind: .heldSpaces, count: 2)])
        // A script's headings are known by an ordinary one.
        let script = ScriptTextWriter.write(ImportedDocument(paragraphs: [para(.body, run("INT.\u{A0}PIER -\u{202F}DAY"))]))
        XCTAssertEqual(script.text, "INT. PIER - DAY")
        XCTAssertEqual(script.losses.all, [ImportLoss(kind: .heldSpaces, count: 2)])
        // Held already, a typed marker needs no guard.
        XCTAssertEqual(write("1.\u{A0}one").text, "1.\u{A0}one")
        XCTAssertEqual(write("-\u{202F}one").text, "-\u{A0}one")
    }

    func test_aLineOfDashesAsterisksOrHashesIsASceneBreak() {
        for marks in ["-", "---", "* * *", "*****", "#", "####", "\u{2014}\u{2014}", "- * #"] {
            XCTAssertEqual(write(marks).paragraphs, ["---"], marks)
        }
        XCTAssertEqual(write("before\n***\nafter").paragraphs, ["before", "---", "after"])
        XCTAssertEqual(write("-- x").paragraphs, ["-- x"])
    }

    func test_aPossibleSceneBreakIsWrittenOnlyWhenAskedFor() {
        let document = ImportedDocument(paragraphs: [
            para(.possibleSceneBreak), para(.body, run("Dusk.")), para(.possibleSceneBreak),
            para(.body, run("Dawn.")), para(.possibleSceneBreak),
        ])
        let quiet = MarkdownWriter.write(document)
        XCTAssertEqual(quiet.paragraphs, ["Dusk.", "Dawn."])
        XCTAssertEqual(quiet.possibleSceneBreaks, [1])
        let asked = MarkdownWriter.write(document, options: .init(writesPossibleSceneBreaks: true))
        XCTAssertEqual(asked.paragraphs, ["Dusk.", "---", "Dawn."])
        XCTAssertEqual(asked.possibleSceneBreaks, [1])
    }

    func test_aTableIsAPipeTableWhateverItsCellsHold() {
        let written = write(para(.table(rows: [
            [[run("Ship | boat")], [run("Crew", .bold)]],
            [[run("a\\")], [run("two\nlines"), run("[[x]]")], [run("\\|")]],
            [],
        ])))
        XCTAssertEqual(written.paragraphs.count, 1)
        XCTAssertEqual(publishReads(written).map(\.kind), ["table"])
        XCTAssertEqual(publishReads(written)[0].string, "Ship | boat|Crew||a\\|two lines[\\[x]]|\\|||||", written.text)
        XCTAssertEqual(written.losses.count(.lineBreaks), 1)
        XCTAssertEqual(written.losses.count(.typedMarks), 1)
    }

    /// One wide row, or one long cell, would be paid for by every row.
    func test_aTableThatWouldMultiplyIsWrittenAsParagraphs() {
        func table(_ rows: [[[ImportedRun]]]) -> ImportedParagraph { para(.table(rows: rows)) }
        let wide = table([(0..<100).map { [run("w\($0)")] }] + (0..<100).map { [[run("n\($0)", comments: $0 == 7 ? ["c"] : [])]] })
        let long = table([[[run(String(repeating: "l", count: 600))], [run("a|b", .bold)]]] + (0..<100).map { [[run("n\($0)")], []] })
        let small = table([[[run("a")], [run("b")]]])
        for paragraph in [wide, long] {
            let document = ImportedDocument(paragraphs: [para(.body, run("Before.")), paragraph, small])
            let written = MarkdownWriter.write(document, options: .init(tableCharacters: 10_000))
            guard case .table(let rows) = paragraph.role else { return XCTFail() }
            let cells = rows.joined().filter { !$0.isEmpty }.map { $0.map(\.text).joined() }
            XCTAssertEqual(publishReads(written).dropLast().map(\.string), ["Before."] + cells)
            XCTAssertEqual(publishReads(written).last?.kind, "table", "one that fits is still a table")
            XCTAssertEqual(written.losses.count(.tables), 1)
            XCTAssertEqual(written.starts.map(\.paragraph), [0] + cells.map { _ in 1 } + [2])
            let whole = MarkdownWriter.write(document)
            XCTAssertEqual(publishReads(whole).map(\.kind), ["body", "table", "table"])
            XCTAssertEqual(whole.losses.count(.tables), 0)
        }
        let written = MarkdownWriter.write(ImportedDocument(paragraphs: [wide]), options: .init(tableCharacters: 10_000))
        XCTAssertEqual(written.comments, [WrittenComment(comment: "c", paragraph: 107, range: 0..<2)])
    }

    /// Many tables, each of which would fit.
    func test_allTheTablesOfATextAreCountedTogether() {
        let tables = (0..<5).map { n in para(.table(rows: [[[run("a\(n)")], [run("b\(n)")]]])) }
        let written = MarkdownWriter.write(ImportedDocument(paragraphs: tables), options: .init(tableCharacters: 36))
        XCTAssertEqual(written.losses.count(.tables), 2)
        XCTAssertEqual(written.paragraphs.suffix(4), ["a3", "b3", "a4", "b4"])
    }

    func test_aNumberPastAnyListsIsBroughtWithinReach() {
        func item(_ number: Int, _ level: Int = 0) -> ImportedParagraph { para(.listItem(level: level, number: number), run("oar")) }
        let written = write(item(.max), item(.max), item(.min), item(-7), item(1), item(.max, 1), item(.max, 1))
        XCTAssertEqual(written.paragraphs, [
            "999999999. oar", "999999999. oar", "0. oar",
            "0. oar\n1. oar\n    999999999. oar\n    999999999. oar",
        ])
    }

    func test_anImageTakesItsPathFromTheCaller() {
        let document = ImportedDocument(paragraphs: [
            para(.body, run("Before.")), para(.image(id: "i1"), run("A [tin](boat) *map*")),
        ])
        let written = MarkdownWriter.write(document, options: .init(imagePath: { "../research/\($0).png" }))
        XCTAssertEqual(publishReads(written).map(\.kind), ["body", "figure ../research/i1.png"], written.text)
        XCTAssertEqual(written.losses.count(.images), 0)
        let without = MarkdownWriter.write(document)
        XCTAssertEqual(without.losses.count(.images), 1)
        XCTAssertEqual(publishReads(without).map(\.kind), ["body", "body"], "the caption is still the writer's words")
    }

    func test_footnotesAreNumberedInTheOrderOfTheirMarks() {
        let document = ImportedDocument(
            paragraphs: [para(.body, run("Out of range"), note("z")),
                         para(.body, run("Sea"), note("n9"), run(" and sky!"), note("n2")),
                         para(.body, note("n9"), run(": again"), note("gone"))],
            footnotes: ["n2": [run("Blue.\n# Mostly")], "n9": [run("Salt.", .italic)], "z": [run("no")]])
        let written = MarkdownWriter.write(document, paragraphs: 1..<3)
        XCTAssertEqual(written.paragraphs, [
            "Sea[^1] and sky![^2]", "[^1]\\: again", "[^1]: *Salt.*", "[^2]: Blue.  \n    \\# Mostly",
        ])
        XCTAssertEqual(written.losses.count(.footnotes), 1)
        let ast = ProjectASTBuilder.build(pieces: [.init(pieceID: "a", title: "", mode: .prose, displayText: written.text)])
        XCTAssertEqual(Set(ast.sections[0].footnotes.keys), ["1", "2"])
    }

    func test_aLinkIsTheEditorsLink() {
        func links(_ text: String) -> [String] {
            MarkdownTokenizer().tokenize(text).compactMap {
                if case .link(let href) = $0.kind { return (text as NSString).substring(with: $0.range) + "→" + href }
                return nil
            }
        }
        let written = write(para(.body, run("See"), run(" the map ", link: "https://example.com/a (b)"), run("now")))
        XCTAssertEqual(written.text, "See [the map](https://example.com/a%20%28b%29) now")
        XCTAssertEqual(links(written.text), ["the map→https://example.com/a%20%28b%29"])
        XCTAssertEqual(write(para(.body, run("https://example.com", link: "https://example.com"))).text, "https://example.com")
        let bracketed = write(para(.body, run("a [b]", link: "https://example.com")))
        XCTAssertEqual(bracketed.text, "a [b]")
        XCTAssertEqual(bracketed.losses.count(.links), 1)
        // An opening bracket alone would take the address for itself.
        let half = write(para(.body, run("to [", .strikethrough, link: "https://example.com"), run(" pier")))
        XCTAssertEqual(half.text, "[~~to \\[~~](https://example.com) pier")
        XCTAssertEqual(publishReads(half).map(\.string), ["<link([Maugham.ProjectAST.Inline.strikethrough([Maugham.ProjectAST.Inline.text(\"to [\")])], address: Maugham.WebAddress(url: \"https://example.com\"))> pier"])
        XCTAssertEqual(half.losses.count(.typedMarks), 1)
        let inTable = write(para(.table(rows: [[[run("map", link: "https://example.com")]]])))
        XCTAssertEqual(links(inTable.text), ["map→https://example.com"])
    }

    // MARK: - Emphasis

    func test_spacesAreMovedOutsideTheMarks() {
        XCTAssertEqual(write(para(.body, run("He"), run(" ran ", .italic), run("home"))).text, "He *ran* home")
        XCTAssertEqual(write(para(.body, run("one ", .bold), run(" "), run("two", .bold))).text, "**one  two**")
        XCTAssertEqual(write(para(.body, run("a", .italic), run(" "), run("b", [.bold, .strikethrough]))).text, "*a* ~~**b**~~")
        XCTAssertEqual(write(para(.body, run("red\nblue", .italic))).text, "*red  \nblue*")
        XCTAssertEqual(write(para(.body, run("x"), run(" \n ", .bold), run("y"))).text, "x  \n y")
    }

    func test_underlineIsItalicAndTold() {
        var underlined = run("The Kelpie")
        underlined.underlined = true
        let written = write(para(.body, run("on "), underlined, run(" at noon")))
        XCTAssertEqual(written.text, "on *The Kelpie* at noon")
        XCTAssertEqual(written.losses.all, [ImportLoss(kind: .underline, count: 1)])
    }

    func test_touchingEmphasisIsMadeOneAndTold() {
        let written = write(para(.body, run("lantern", .bold), run("s", .italic)))
        XCTAssertEqual(written.text, "**lanterns**")
        XCTAssertEqual(written.losses.all, [ImportLoss(kind: .emphasis, count: 1)])
        XCTAssertEqual(write(para(.body, run("un"), run("believ", .bold), run("able"))).text, "un**believ**able")
    }

    // MARK: - Text that would read as Markdown

    func test_silentEscapesCostNothing() {
        for typed in ["5 * 3 *is* **15**", "* a starred line", "`code` and ```", "_under_ and snake_case", "~~gone~~ ~20",
                      "C:\\new \\* \\\\ end\\", "\\", "a\\\nb"] {
            let written = write(typed)
            assertReads(written, [typed])
            XCTAssertEqual(written.losses.all, [], typed)
        }
        XCTAssertEqual(write("_under_ and snake_case, `so`").text, "\\_under\\_ and snake_case, \\`so\\`")
    }

    func test_aTypedListMarkerStaysTextWithNothingAdded() {
        for typed in ["- a dash", "+ a plus", "1. one", "12) twelve", "- [ ] a box", "a\n- [x] b"] {
            let written = write(typed)
            XCTAssertEqual(publishReads(written).map { $0.string.replacingOccurrences(of: "\u{A0}", with: " ") }, [typed])
            XCTAssertEqual(publishReads(written).map(\.kind), ["body"], written.text)
            XCTAssertEqual(written.losses.all, [ImportLoss(kind: .typedLists, count: 1)], typed)
        }
    }

    /// Here the grammar has no silent escape: one backslash shows, and is told.
    func test_otherTypedMarksAreHeldByABackslashThatIsCounted() {
        let cases = [
            "# not a heading": "\\# not a heading", "> not a quote": "\\> not a quote",
            "see [[Harbour]]": "see [\\[Harbour]]", "[[todo: rope]]": "[\\[todo: rope]]",
            "said [^2] so": "said [\\^2] so", "[^1]: a note": "[\\^1]: a note",
            "by [@doe, p. 3]": "by [\\@doe, p. 3]", "in @fig:map": "in \\@fig:map",
            "![a](./b.png)": "![a]\\(./b.png)", "[a](b)": "[a]\\(b)",
            "x | y\n--- | ---": "x | y  \n--- \\| ---", "<!-- ¶ab12 -->": "<\\!-- ¶ab12 -->",
        ]
        for (typed, expected) in cases {
            let written = write(typed)
            XCTAssertEqual(written.text, expected)
            assertReads(written, [expected.replacingOccurrences(of: "  \n", with: "\n")])
            XCTAssertEqual(written.losses.all, [ImportLoss(kind: .typedMarks, count: 1)], typed)
        }
        let heading = write(para(.heading(level: 2), run("Two {#sec:two}")))
        XCTAssertEqual(publishReads(heading).map(\.kind), ["h2"], heading.text)
    }

    /// `MarkdownBlockParser` reads a `>` after any space it trims as a quote.
    func test_aTypedQuoteMarkAfterAWideSpaceIsHeld() {
        for space in ["\u{2003}", "\u{200B}", "\u{3000}"] {
            XCTAssertEqual(write("a\n\(space)> b").text, "a  \n\(space)\\> b")
        }
    }

    func test_ordinaryPunctuationIsLeftAlone() {
        for typed in ["“Well—”", "...", "!", "?!", "(a) [b] {c}", "#hashtag", "a > b < c", "me@example.com", "1.5", "-5", "a | b"] {
            let written = write(typed)
            XCTAssertEqual(written.text, typed)
            assertReads(written, [typed])
        }
    }

    // MARK: - Any text at all

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static let awkward = [
        "*", "**", "_", "~", "~~", "`", "```", "\\", "#", "## ", ">", "> ", "-", "- ", "---", "+ ", "1. ", "2) ", "[", "]", "[[", "]]",
        "(", ")", "](", "[^1]", "[^1]:", "[@doe]", "[@a; @fig:x]", "@fig:x", "@", "^", "|", "| ", "--- | ---", "![", "!", "{#sec:a}", "<!--",
        "<!-- ¶ab12 -->", "<!--t-ab12cd-->", "[[todo: x]]", "- [ ] ", "Table: ", ":", "—", "…", "é", "e\u{301}", "\u{301}", "👩‍🚀", "½", "&amp;", "<b>",
        "\u{200B}", "\u{2003}", "\u{A0}", "\t", " ", "  ", "\n", "\n", "lamp", "tide", "oar", "x", "9", " and ", "Rain. ",
    ]
    private static let looks: [EmphasisTraits] = [
        [], [], [], .italic, .bold, [.italic, .bold], .strikethrough, [.italic, .strikethrough], [.italic, .bold, .strikethrough],
    ]

    private func randomRuns(_ random: inout Seeded) -> [ImportedRun] {
        (0..<Int.random(in: 1...5, using: &random)).map { _ in
            run((0..<Int.random(in: 1...4, using: &random)).map { _ in Self.awkward.randomElement(using: &random)! }.joined(),
                Self.looks.randomElement(using: &random)!,
                link: Int.random(in: 0..<10, using: &random) == 0 ? Self.address : nil)
        }
    }

    private static let address = "https://example.com/7"

    private static let roles: [ImportedParagraph.Role] = [
        .body, .body, .body, .quote, .title, .heading(level: 3), .listItem(level: 0, number: nil), .listItem(level: 1, number: 1),
    ]

    private static func isSpace(_ s: Unicode.Scalar) -> Bool { CharacterSet.whitespacesAndNewlines.contains(s) }

    /// What a paragraph should read back as, from the spec and not the writer.
    private func expected(_ paragraph: ImportedParagraph) -> [Read] {
        var lines: [Read] = [Read(kind: "")]
        for run in paragraph.runs {
            for scalar in run.text.unicodeScalars {
                if scalar == "\n" { lines.append(Read(kind: "")) } else {
                    lines[lines.count - 1].scalars.append(scalar)
                    lines[lines.count - 1].traits.append(run.traits)
                }
            }
        }
        lines = lines.map { line in
            var line = line
            while let last = line.scalars.last, Self.isSpace(last) { line.scalars.removeLast(); line.traits.removeLast() }
            while let first = line.scalars.first, Self.isSpace(first) { line.scalars.removeFirst(); line.traits.removeFirst() }
            return line
        }
        func joined(_ lines: [Read], _ kind: String, _ separator: String) -> [Read] {
            var out = Read(kind: kind)
            for line in lines where !line.scalars.isEmpty {
                if !out.scalars.isEmpty { out.add(separator, []) }
                out.scalars += line.scalars; out.traits += line.traits
            }
            return out.scalars.isEmpty ? [] : [out]
        }
        let prefix: String
        switch paragraph.role {
        case .title: return joined(lines, "h1", " ")
        case .heading(let level): return joined(lines, "h\(level)", " ")
        case .listItem: return joined(lines, "item", " ")
        case .quote: prefix = "quote "
        default: prefix = ""
        }
        var out: [Read] = [], open: [Read] = []
        for line in lines {
            let marks = line.scalars.filter { !Self.isSpace($0) }
            if !marks.isEmpty, !marks.allSatisfy({ "-*#—".unicodeScalars.contains($0) }) { open.append(line); continue }
            out += joined(open, prefix + "body", "\n"); open = []
            if !marks.isEmpty { out.append(Read(kind: prefix + "break")) }
        }
        return out + joined(open, prefix + "body", "\n")
    }

    /// `read` is `want` with some backslashes and spaces added; answers how many,
    /// and how many spaces became non-breaking. Nil when anything else differs.
    /// Publish shows a link's own marks as text, so each adds its brackets.
    private func additions(in read: Read, over want: Read, looks: Bool) -> (shown: Int, silent: Int)? {
        guard read.kind == want.kind else { return nil }
        var read = read, links = 0
        let tail = Array("](\(Self.address))".unicodeScalars)
        var from = 0
        while from + tail.count <= read.scalars.count {
            if Array(read.scalars[from..<(from + tail.count)]) == tail {
                read.scalars.removeSubrange(from..<(from + tail.count))
                read.traits.removeSubrange(from..<(from + tail.count))
                links += 1
            } else { from += 1 }
        }
        // Publish joins an item's lines; how many spaces stand where its break
        // was is not text.
        let oneLine = read.kind == "item"
        var i = 0, shown = 0, silent = 0, k = 0
        while i < read.scalars.count {
            let r = read.scalars[i]
            let w = k < want.scalars.count ? want.scalars[k] : nil
            if let w, r == w || (r == "\u{A0}" && (w == " " || w == "\t")) {
                if r != w { silent += 1 }
                if looks, !Self.isSpace(w), read.traits[i] != want.traits[k] { return nil }
                k += 1
            } else if r == "\\" {
                shown += 1
            } else if r == "[", links > 0 {
                links -= 1
            } else if oneLine, k > 0, want.scalars[k - 1] == " ", Self.isSpace(r) {
                // the join
            } else if r == " " {
                shown += 1
            } else {
                return nil
            }
            i += 1
        }
        return k == want.scalars.count && links == 0 ? (shown, silent) : nil
    }

    func test_anyTextReadsBackAsItWasTyped() {
        var random = Seeded(state: 20_261_221)
        var looksCompared = 0
        for round in 0..<3_000 {
            let paragraphs = (0..<Int.random(in: 1...3, using: &random)).map { _ in
                ImportedParagraph(role: Self.roles.randomElement(using: &random)!, runs: randomRuns(&random))
            }
            let written = MarkdownWriter.write(ImportedDocument(paragraphs: paragraphs))
            let context = "round \(round)\n\(paragraphs.map { "\($0.role) \($0.runs.map { "\($0.text.debugDescription)/\($0.traits.rawValue)" })" })\n\(written.text)"

            XCTAssertEqual(ParagraphParser.parse(written.text), written.paragraphs.map { ParsedParagraph(id: nil, text: $0) }, context)
            XCTAssertEqual(MarkdownDisplayFilter.stripAnchors(written.text), written.text, context)
            let want = paragraphs.flatMap(expected), read = publishReads(written)
            guard want.count == read.count else { return XCTFail("\(want)\n\(read)\n\(context)") }
            // Emphasis is compared wherever none was given up, and where no
            // link's own bracket can be taken for a typed one.
            let looks = written.losses.count(.emphasis) == 0 && !written.text.contains(Self.address)
            if looks { looksCompared += 1 }
            var shown = 0, silent = 0
            for (w, r) in zip(want, read) {
                guard let added = additions(in: r, over: w, looks: looks) else { return XCTFail("want \(w)\nread \(r)\n\(context)") }
                shown += added.shown; silent += added.silent
            }
            // Publish hides the backslash before a bracket in a link's words;
            // the editor shows it, so it is counted.
            if written.text.contains(Self.address) {
                XCTAssertLessThanOrEqual(shown, written.losses.count(.typedMarks), context)
            } else {
                XCTAssertEqual(shown, written.losses.count(.typedMarks), context)
            }
            XCTAssertEqual(silent, written.losses.count(.typedLists), context)
            if testRun?.failureCount ?? 0 > 0 { return }
        }
        XCTAssertGreaterThan(looksCompared, 1_000)
    }

    // MARK: - Comments and changes

    func test_aCommentsWordsAreFoundInTheWrittenText() {
        let written = write(
            para(.heading(level: 1), run("The "), run("Tin", comments: ["c1"])),
            para(.body, run("👩‍🚀 5*3 "), run(" the *old* ", .italic, comments: ["c2"]), run("pier")),
            para(.listItem(level: 0, number: nil), run("rope")),
            para(.listItem(level: 0, number: nil), run("la"), run("mp", comments: ["c3"])),
            para(.table(rows: [[[run("a|b")], [run("c|d", comments: ["c4"])]]])),
            para(.body, run("one", comments: ["c5"])), para(.body, run("two", comments: ["c5"])),
            para(.body, run("new", comments: ["c6"], .inserted(change: "x"))))
        let words = written.comments.map { place in
            place.range.map { written.anchor($0, in: place.paragraph!).quote }
        }
        XCTAssertEqual(written.comments.map(\.comment), ["c1", "c2", "c3", "c4", "c5", "c5", "c6"])
        XCTAssertEqual(words, ["Tin", "the \\*old\\*", "mp", "c\\|d", "one", "two", nil])
        XCTAssertEqual(written.comments.map(\.paragraph), [0, 1, 2, 3, 4, 5, 5])
        for place in written.comments {
            guard let range = place.range, let n = place.paragraph else { continue }
            XCTAssertEqual(SpanAnchorResolver.resolveExact(anchor: written.anchor(range, in: n), in: written.paragraphs[n]), range)
        }
    }

    func test_aTrackedChangeKeepsTheOriginalAndSaysWhatAcceptingDoes() {
        let written = write(
            para(.body, run("The "), run("old ", [], .deleted(change: "d")), run("man"), run(" of the sea", [], .inserted(change: "i"))),
            para(.body, run("All new.", [], .inserted(change: "p"))), para(.body, run("All gone.", [], .deleted(change: "g"))))
        XCTAssertEqual(written.paragraphs, ["The old man", "All gone."])
        XCTAssertEqual(written.changes, [
            // Apart, either would take away the "man" the other is found by.
            WrittenChange(change: "d", joined: ["i"], paragraph: 0, effect: .replace(range: 4..<11, with: "man of the sea", isWhole: false)),
            WrittenChange(change: "p", paragraph: 0, effect: .addAfter("All new.")),
            WrittenChange(change: "g", paragraph: 1, effect: .removeParagraph),
        ])
    }

    /// The splice takes a replacement that opens with the paragraph's own words
    /// for the whole paragraph, so one that would be is widened until it is not.
    func test_aChangeTheSpliceWouldMistakeIsWidened() {
        let written = write(para(.body, run("The long road. "), run("Go.", [], .deleted(change: "c")),
                                 run("The long road. Stop.", [], .inserted(change: "c"))))
        XCTAssertEqual(written.changes.map(\.effect), [
            .replace(range: 9..<18, with: "road. The long road. Stop.", isWhole: false),
        ])
        let short = write(para(.body, run("Go.", [], .deleted(change: "c")), run("Stop.", [], .inserted(change: "c"))))
        XCTAssertEqual(short.changes.map(\.effect), [.replace(range: 0..<3, with: "Stop.", isWhole: true)])
    }

    private func isWhole(_ change: WrittenChange) -> Bool {
        if case .replace(_, _, true) = change.effect { return true } else { return false }
    }

    /// Dozens of changes are an edited paragraph; it is thousands that are told.
    func test_aHeavilyEditedParagraphKeepsEverySuggestionAndPastTheLimitTheyAreTold() throws {
        func runs(_ shows: (Int) -> ImportedRun.Revision?) -> [ImportedRun] {
            (0..<80).flatMap { n in
                [run("The \(n)th wave came over the bow and "), run(n % 2 == 0 ? "the boat " : "new\(n) words ", [], shows(n))]
            }
        }
        let edited = runs { $0 % 2 == 0 ? .deleted(change: "\($0)") : .inserted(change: "\($0)") }
        let document = ImportedDocument(paragraphs: [
            ImportedParagraph(role: .body, runs: edited), para(.body, run("Then "), run("calm.", [], .deleted(change: "z"))),
        ])
        let written = MarkdownWriter.write(document)
        XCTAssertEqual(written.changes.map(\.change), (0..<80).map(String.init) + ["z"])
        XCTAssertEqual(written.losses.count(.changes), 0)
        for change in written.changes.dropLast() {
            guard case .replace(let range, let with, false) = change.effect else { XCTFail("\(change)"); continue }
            let accepted = edited.enumerated().filter { n, run in
                n % 2 == 0 || (String(n / 2) == change.change ? n / 2 % 2 == 1 : n / 2 % 2 == 0)
            }.map { ImportedRun(text: $1.text) }
            XCTAssertEqual(
                SuggestionSplice.attempt(suggestion: with, span: written.anchor(range, in: 0), to: written.paragraphs[0]),
                .applied(MarkdownWriter.write(ImportedDocument(paragraphs: [ImportedParagraph(role: .body, runs: accepted)])).text))
        }

        let told = MarkdownWriter.write(document, options: .init(changeCharacters: 200_000))
        XCTAssertEqual(told.paragraphs, written.paragraphs, "the original")
        XCTAssertEqual(told.changes.map(\.change), ["z"], "another paragraph's are its own")
        XCTAssertEqual(told.losses.all, [ImportLoss(kind: .changes, count: 80, words: 80)], "the inserted words are nowhere else")
    }

    /// Each change writes the whole paragraph again, however easily it is placed,
    /// and so does each two side by side.
    func test_everyChangeCostsTheLengthOfItsParagraph() {
        let document = ImportedDocument(paragraphs: [ImportedParagraph(role: .body, runs: (100..<140).flatMap { n in
            [run("kept\(n) "), run("lost\(n) ", [], .deleted(change: "\(n)"))]
        })])
        let written = MarkdownWriter.write(document, options: .init(changeCharacters: 200_000))
        XCTAssertEqual(written.changes.map(\.joined.count), Array(repeating: 0, count: 38) + [1], "the last two have only the one word between them")
        let told = MarkdownWriter.write(document, options: .init(changeCharacters: 20_000))
        XCTAssertEqual(told.changes, [])
        XCTAssertEqual(told.paragraphs, written.paragraphs)
        XCTAssertEqual(told.losses.all, [ImportLoss(kind: .changes, count: 40, words: 0)], "every deleted word is still in the text")
    }

    /// Six lists, each starting at 1 again, with a change in each of their items.
    private var restartingLists: ImportedDocument {
        ImportedDocument(paragraphs: (300..<318).map { n in
            para(.listItem(level: 0, number: n % 3 + 1), run("kept\(n) "), run("lost\(n)", [], .deleted(change: "\(n)")))
        })
    }

    /// The lists are written apart, so what each takes is little; together it is not.
    func test_theChangesOfAWholeDocumentHaveALimitToo() {
        let written = MarkdownWriter.write(restartingLists)
        XCTAssertEqual(written.paragraphs.count, 6)
        XCTAssertEqual(written.changes.map(\.change), (300..<318).map(String.init))
        let told = MarkdownWriter.write(restartingLists, options: .init(documentChangeCharacters: 900))
        XCTAssertEqual(told.paragraphs, written.paragraphs, "the original")
        let placed = told.changes.count
        XCTAssertGreaterThan(placed, 0)
        XCTAssertEqual(told.changes, Array(written.changes.prefix(placed)), "the first are still placed")
        XCTAssertEqual(told.losses.count(.changes), 18 - placed)
        XCTAssertLessThan(placed, 18)
    }

    /// Or a file cut into many pieces would have the whole limit for each.
    func test_aPartOfADocumentHasItsShareOfTheLimit() {
        let document = restartingLists
        let halves = [0..<9, 9..<18]
        func placed(_ limit: Int, work: Int? = nil) -> [Int] {
            halves.map {
                MarkdownWriter.write(document, paragraphs: $0, options: .init(
                    documentChangeCharacters: limit, documentChangeWork: work)).changes.count
            }
        }
        XCTAssertEqual(placed(40_000_000), [9, 9])
        let whole = MarkdownWriter.write(document, options: .init(documentChangeCharacters: 1_600)).changes.count
        XCTAssertLessThan(whole, 18)
        XCTAssertLessThanOrEqual(placed(1_600).reduce(0, +), whole)
        XCTAssertFalse(placed(1_600).contains(0))
        XCTAssertEqual(placed(1_600, work: MarkdownWriter.changeWork(document)), placed(1_600))
        // A part that is all of the work has all of the limit.
        let one = ImportedDocument(paragraphs: document.paragraphs + [para(.body, run("Calm."))])
        XCTAssertEqual(MarkdownWriter.write(one, paragraphs: 0..<18, options: .init(documentChangeCharacters: 1_600)).changes.count, whole)
    }

    /// A zero-width space is a space to the splice's trimming and to nothing else.
    func test_aChangeAfterSpacesOnlyTheSpliceTrimsIsStillWhatItSays() {
        let opening = "It rained all day. " + String(repeating: "\u{200B}", count: 30) + " "
        let written = write(para(.body, run(opening), run("Go.", [], .deleted(change: "c")),
                                 run("It rained all day. No.", [], .inserted(change: "c"))))
        guard case .replace(let range, let with, let isWhole) = written.changes.first?.effect else { return XCTFail() }
        XCTAssertEqual(
            SuggestionSplice.attempt(suggestion: with, span: isWhole ? nil : written.anchor(range, in: 0), to: written.paragraphs[0]),
            .applied(write(opening + "It rained all day. No.").text))
    }

    /// Finding words that are there many times over is most of the work.
    func test_changesAmongWordsThatAreAllTheSameCostMore() {
        let document = ImportedDocument(paragraphs: [ImportedParagraph(role: .body, runs: (0..<10).flatMap { n in
            [run(String(repeating: "wave ", count: 30)), run("new ", [], .inserted(change: "\(n)"))]
        })])
        let written = MarkdownWriter.write(document)
        // One made would send the next to the wrong "wave", so they are made together.
        XCTAssertEqual(written.changes.map { [$0.change] + $0.joined }, [(0..<10).map(String.init)])
        XCTAssertEqual(written.changes.map(isWhole), [true])
        let told = MarkdownWriter.write(document, options: .init(changeCharacters: 200_000))
        XCTAssertEqual(told.changes, [])
        XCTAssertEqual(told.losses.all, [ImportLoss(kind: .changes, count: 10, words: 10)])
    }

    /// Where no few words can be told from the rest the paragraph is replaced,
    /// and the search for them ends: by the words tried, or the letters compared.
    func test_aChangeThatCannotBeToldFromTheRestIsTheWholeParagraphs() {
        let spaced = String(repeating: "a  ", count: 60), close = String(repeating: "a ", count: 100)
        let first = write(para(.body, run(spaced), run("a ", [], .deleted(change: "c")), run(spaced)))
        XCTAssertEqual(first.changes.map(isWhole), [true])
        let second = write(para(.body, run(close), run(close, [], .deleted(change: "c")), run("b")))
        XCTAssertEqual(second.changes.map(isWhole), [true])
    }

    /// Each change alone, applied to the written text by the app's own splice,
    /// gives what the writer writes for the document with that change accepted.
    func test_anyChangeAcceptedGivesTheChangedText() {
        var random = Seeded(state: 7)
        var spliced = 0
        for round in 0..<2_000 {
            var paragraphs = (0..<2).map { _ in
                ImportedParagraph(role: Self.roles.randomElement(using: &random)!, runs: randomRuns(&random))
            }
            let p = Int.random(in: 0..<2, using: &random)
            for r in paragraphs[p].runs.indices where Bool.random(using: &random) {
                paragraphs[p].runs[r].revision = Bool.random(using: &random) ? .inserted(change: "c") : .deleted(change: "c")
            }
            let written = MarkdownWriter.write(ImportedDocument(paragraphs: paragraphs))
            var after = written.paragraphs.map { [$0] }
            var before: [String] = []
            for change in written.changes {
                switch change.effect {
                case .replace(let range, let with, let isWhole):
                    let n = change.paragraph!
                    let result = SuggestionSplice.attempt(
                        suggestion: with, span: isWhole ? nil : written.anchor(range, in: n), to: written.paragraphs[n])
                    guard case .applied(let text) = result else { return XCTFail("round \(round): anchor lost") }
                    after[n][0] = text
                    if !isWhole { spliced += 1 }
                case .removeParagraph: after[change.paragraph!][0] = ""
                case .addAfter(let text):
                    if let n = change.paragraph { after[n].append(text) } else { before.append(text) }
                }
            }
            for i in paragraphs.indices {
                paragraphs[i].runs = paragraphs[i].runs.filter { $0.isShown(accepting: ["c"]) }
                for r in paragraphs[i].runs.indices { paragraphs[i].runs[r].revision = nil }
            }
            let accepted = MarkdownWriter.write(ImportedDocument(paragraphs: paragraphs))
            let result = (before + after.flatMap { $0 }).filter { !$0.isEmpty }.joined(separator: "\n\n")
            guard result == accepted.text else {
                return XCTFail("round \(round)\n\(written.text)\n==\n\(result)\n==\n\(accepted.text)\n\(written.changes)")
            }
        }
        XCTAssertGreaterThan(spliced, 200)
    }

    // MARK: - The document

    func test_anyCutBetweenParagraphsWritesTheSameTextInTwo() {
        let paragraphs = [para(.title, run("T")), para(.body, run("one")), para(.listItem(level: 0, number: nil), run("a")),
                          para(.body, run("*two*")), para(.sceneBreak), para(.body, run("three"))]
        let document = ImportedDocument(paragraphs: paragraphs)
        let whole = MarkdownWriter.write(document)
        for cut in 1..<paragraphs.count {
            let above = MarkdownWriter.write(document, paragraphs: 0..<cut), below = MarkdownWriter.write(document, paragraphs: cut..<6)
            XCTAssertEqual(above.paragraphs + below.paragraphs, whole.paragraphs)
            XCTAssertEqual(whole.sourceParagraph(at: above.text.utf16.count + 2), cut)
        }
        XCTAssertEqual(whole.sourceParagraph(at: 0), 0)
    }

    func test_partsCoverTheDocumentAndKeepTheirTitles() {
        var second = para(.title, run("Two "))
        second.startsPart = .sectionBreak
        let document = ImportedDocument(paragraphs: [para(.body, run("a")), second, para(.body, run("b"))])
        XCTAssertEqual(document.parts, [
            ImportedPart(paragraphs: 0..<1, mark: nil, title: nil),
            ImportedPart(paragraphs: 1..<3, mark: .sectionBreak, title: "Two"),
        ])
    }

    func test_aRunOfBlanksLongerThanUsualIsAPossibleSceneBreak() {
        func roles(_ blanks: [Int], _ last: ImportedParagraph.Role = .body) -> [ImportedParagraph.Role] {
            var raw = [para(.body, run("x"))]
            for (n, count) in blanks.enumerated() {
                raw += Array(repeating: para(.body, run(" ")), count: count)
                raw.append(para(n == blanks.count - 1 ? last : .body, run("x")))
            }
            return ImportedDocument.settlingBlanks(raw).map(\.role)
        }
        XCTAssertEqual(roles([1, 1, 3, 1]), [.body, .body, .body, .possibleSceneBreak, .body, .body])
        XCTAssertEqual(roles([1, 1, 2, 1]), [.body, .body, .body, .body, .body])
        XCTAssertEqual(roles([0, 0, 1]), [.body, .body, .body, .possibleSceneBreak, .body])
        XCTAssertEqual(roles([0, 0, 1], .title), [.body, .body, .body, .title])
        var marked = para(.body)
        marked.startsPart = .pageBreak
        XCTAssertEqual(ImportedDocument.settlingBlanks([para(.body, run("x")), marked, para(.title, run("y"))]).map(\.startsPart),
                       [nil, .pageBreak])
    }
}
