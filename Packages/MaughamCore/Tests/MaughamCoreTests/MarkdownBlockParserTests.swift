import XCTest
@testable import MaughamCore

final class MarkdownBlockParserTests: XCTestCase {
    func test_paragraph_keepsRawLines() {
        XCTAssertEqual(MarkdownBlockParser.parse("line one\nline two\n\npara two"),
            [.paragraph(lines: ["line one", "line two"]),
             .paragraph(lines: ["para two"])])
    }
    func test_heading_requiresSpace() {
        XCTAssertEqual(MarkdownBlockParser.parse("# Title"),
                       [.heading(level: 1, text: "Title")])
        XCTAssertEqual(MarkdownBlockParser.parse("#notaheading"),
                       [.paragraph(lines: ["#notaheading"])])
    }
    func test_heading_capsAtSix() {
        XCTAssertEqual(MarkdownBlockParser.parse("###### six"),
                       [.heading(level: 6, text: "six")])
        XCTAssertEqual(MarkdownBlockParser.parse("####### seven"),
                       [.paragraph(lines: ["####### seven"])])
    }
    func test_headingSplitsParagraphWithoutBlank() {
        XCTAssertEqual(MarkdownBlockParser.parse("prose\n# H\nmore"),
            [.paragraph(lines: ["prose"]), .heading(level: 1, text: "H"),
             .paragraph(lines: ["more"])])
    }
    func test_thematicBreak_forms() {
        XCTAssertEqual(MarkdownBlockParser.parse("---"), [.thematicBreak])
        XCTAssertEqual(MarkdownBlockParser.parse("----"), [.thematicBreak])
        XCTAssertEqual(MarkdownBlockParser.parse("***"), [.thematicBreak])
        XCTAssertEqual(MarkdownBlockParser.parse("###"), [.thematicBreak])
        XCTAssertEqual(MarkdownBlockParser.parse("****"),
                       [.paragraph(lines: ["****"])])
        XCTAssertEqual(MarkdownBlockParser.parse("####"),
                       [.paragraph(lines: ["####"])])
    }
    func test_breakBeforeHeadingPrecedence() {
        // bare ### is an ornament, not an H3 (publish + editor rule)
        XCTAssertEqual(MarkdownBlockParser.parse("text\n\n###\n\ntext2"),
            [.paragraph(lines: ["text"]), .thematicBreak,
             .paragraph(lines: ["text2"])])
    }

    func test_unorderedList_flat() {
        XCTAssertEqual(MarkdownBlockParser.parse("- one\n- two"),
            [.list(ordered: false, items: [["one"], ["two"]])])
    }
    func test_orderedList_bothDelimiters_firstMarkerWins() {
        XCTAssertEqual(MarkdownBlockParser.parse("1. a\n2) b"),
            [.list(ordered: true, items: [["a"], ["b"]])])
        XCTAssertEqual(MarkdownBlockParser.parse("- a\n2. b"),
            [.list(ordered: false, items: [["a"], ["b"]])])
    }
    func test_list_indentedContinuation_staysInItem() {
        XCTAssertEqual(MarkdownBlockParser.parse("- item\n  continued"),
            [.list(ordered: false, items: [["item", "  continued"]])])
    }
    func test_list_unindentedLine_endsList_reprocessed() {
        XCTAssertEqual(MarkdownBlockParser.parse("- item\n***"),
            [.list(ordered: false, items: [["item"]]), .thematicBreak])
        XCTAssertEqual(MarkdownBlockParser.parse("- item\n# H"),
            [.list(ordered: false, items: [["item"]]), .heading(level: 1, text: "H")])
    }
    func test_starListMarker_vsThematicBreak() {
        XCTAssertEqual(MarkdownBlockParser.parse("* item"),
            [.list(ordered: false, items: [["item"]])])
        XCTAssertEqual(MarkdownBlockParser.parse("***"), [.thematicBreak])
    }
    func test_fence_verbatim_infoString_unclosed() {
        XCTAssertEqual(MarkdownBlockParser.parse("```swift\nlet *x* = 1\n```"),
            [.fence(lines: ["let *x* = 1"], info: "swift")])
        XCTAssertEqual(MarkdownBlockParser.parse("```\n  raw indent kept"),
            [.fence(lines: ["  raw indent kept"], info: nil)])
    }

    func test_blockquote_recursive_optionalSpace() {
        XCTAssertEqual(MarkdownBlockParser.parse("> quoted *em*\n>second"),
            [.blockquote(blocks: [.paragraph(lines: ["quoted *em*", "second"])])])
    }
    func test_blockquote_endsAtPlainLine() {
        XCTAssertEqual(MarkdownBlockParser.parse("> q\nplain"),
            [.blockquote(blocks: [.paragraph(lines: ["q"])]),
             .paragraph(lines: ["plain"])])
    }
    func test_table_gated_onDelimiterRow() {
        let src = "| a | b |\n|---|:--:|\n| 1 | 2 |"
        let blocks = MarkdownBlockParser.parse(src)
        guard case .table(let h, let r, let raw) = blocks.first else { return XCTFail() }
        XCTAssertEqual(h, ["a", "b"]); XCTAssertEqual(r, [["1", "2"]])
        XCTAssertEqual(raw, ["| a | b |", "|---|:--:|", "| 1 | 2 |"])
    }
    func test_pipeWithoutDelimiter_staysParagraph() {
        XCTAssertEqual(MarkdownBlockParser.parse("costs 3 | 4 either way"),
            [.paragraph(lines: ["costs 3 | 4 either way"])])
    }
    func test_escapedPipe_inCell() {
        let blocks = MarkdownBlockParser.parse("| a \\| b | c |\n|---|---|")
        guard case .table(let h, _, _) = blocks.first else { return XCTFail() }
        XCTAssertEqual(h, ["a | b", "c"])
    }
    func test_soloImage_relativeOnly() {
        XCTAssertEqual(MarkdownBlockParser.parse("![cover](./art/cover.png)"),
            [.soloImage(altText: "cover", path: "./art/cover.png",
                        rawLine: "![cover](./art/cover.png)")])
        XCTAssertEqual(MarkdownBlockParser.parse("![x](https://a/b.png)"),
            [.paragraph(lines: ["![x](https://a/b.png)"])])
    }
    /// The lines a note shows as pictures, each with its own range: a line on
    /// its own, one straight under a sentence, an indented one, an empty alt.
    /// Not one in a fence (blank lines and all), a list, a quote or a table,
    /// not one with words beside it, and not a web address.
    func test_soloImageLines_areTheLinesANoteDrawsAsPictures() {
        let text = """
        ![One](./a/one.png)

        Straight under a sentence.
        ![](./a/two.png)
          ![Three é](./a/three.png)

        ```
        ![Fenced](./a/fenced.png)

        ![Fenced again](./a/fenced.png)
        ```

        - An item
          ![Listed](./a/listed.png)

        > ![Quoted](./a/quoted.png)

        See ![Beside words](./a/beside.png) here.

        ![Web](https://example.com/x.png)

        ![Last](./a/last.png)
        """
        for (name, written) in [("LF", text), ("CRLF", text.replacingOccurrences(of: "\n", with: "\r\n"))] {
            let lines = MarkdownBlockParser.soloImageLines(in: written)
            XCTAssertEqual(lines.map(\.path),
                           ["./a/one.png", "./a/two.png", "./a/three.png", "./a/last.png"], name)
            XCTAssertEqual(lines.map(\.altText), ["One", "", "Three é", "Last"], name)
            XCTAssertEqual(lines.map { (written as NSString).substring(with: $0.range) },
                           ["![One](./a/one.png)", "![](./a/two.png)",
                            "  ![Three é](./a/three.png)", "![Last](./a/last.png)"], name)
        }
        XCTAssertEqual(MarkdownBlockParser.soloImageLines(in: ""), [])
        XCTAssertEqual(MarkdownBlockParser.soloImageLines(in: "```\n![x](./x.png)"), [], "an open fence")
    }

    // Pins the public entry point consumers use to detect a solo-image line
    // that ISN'T at a block boundary (e.g. `ResearchNotePreviewPane` re-scanning
    // a `.paragraph` block's embedded lines) — same regex `parse` uses above,
    // exposed directly so there's exactly one copy of the rule.
    func test_matchSoloImage_relativeCapturesAltAndPath_remoteIsNil() {
        let match = MarkdownBlockParser.matchSoloImage("![cover](./art/cover.png)")
        XCTAssertEqual(match?.altText, "cover")
        XCTAssertEqual(match?.path, "./art/cover.png")
        XCTAssertNil(MarkdownBlockParser.matchSoloImage("![x](https://a/b.png)"))
    }
    // Pins publish parity: table/image require a preceding blank line to
    // start a new block — unlike quote, they do NOT interrupt paragraph
    // accumulation. `text` directly followed by a table with no blank line
    // stays ONE paragraph, matching publish's existing (pre-Task-3) behavior.
    func test_tableWithoutBlankLine_staysInParagraph() {
        XCTAssertEqual(MarkdownBlockParser.parse("text\n| a | b |\n|---|---|"),
            [.paragraph(lines: ["text", "| a | b |", "|---|---|"])])
    }

    // MARK: - line ranges (P3 Task 1: the anchor seam)

    /// Every block kind, so the range assertions below are not pinned on prose
    /// alone. Kept in one place so a new block kind joins both tests at once.
    private static let rangeCorpus: [String] = [
        "line one\nline two\n\npara two",
        "# Title\n\nbody text\n\n## Sub\nmore",
        "---\n\nafter the break",
        "> quoted one\n> quoted two\n\nplain",
        "```swift\nlet x = 1\n\nlet y = 2\n```\n\ntrailing",
        "- one\n- two\n  continued\n\n1. first\n2. second",
        "| a | b |\n|---|---|\n| 1 | 2 |\n\nafter",
        "![cover](./art/cover.png)\n\nprose after",
        "\n\n   \nleading blanks then text\n\n\n",
        "no trailing newline at all",
        "```\nunterminated fence\nstill inside",
    ]

    /// `parse` must remain byte-equivalent to the new range-carrying entry
    /// point's blocks — it IS that entry point's `.map(\.block)`, and this is
    /// the pin that says so over every corpus fixture.
    func test_parseIsExactlyTheBlocksOfParseWithLineRanges() {
        for src in Self.rangeCorpus {
            XCTAssertEqual(
                MarkdownBlockParser.parse(src),
                MarkdownBlockParser.parseWithLineRanges(src).map(\.block),
                "parse must stay the .block projection of parseWithLineRanges for \(src.debugDescription)")
        }
    }

    /// The ranges tile the input: each is non-empty, they are strictly ordered
    /// and non-overlapping, they stay in bounds, and every line NOT covered by
    /// one is whitespace-only (the parser skips blank lines between blocks and
    /// nothing else). Without this the publish anchor map could place a ¶id on
    /// the wrong node and no other test would notice.
    func test_lineRangesTileEveryFixture() {
        for src in Self.rangeCorpus { assertRangesTile(src) }
    }

    private func assertRangesTile(_ src: String, file: StaticString = #filePath, line: UInt = #line) {
        let lines = src.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let ranges = MarkdownBlockParser.parseWithLineRanges(src).map(\.lines)
        var covered = Set<Int>()
        var previousEnd = 0
        for range in ranges {
            XCTAssertFalse(range.isEmpty,
                "empty block range in \(src.debugDescription)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(range.lowerBound, previousEnd,
                "overlapping/unordered ranges \(ranges) in \(src.debugDescription)", file: file, line: line)
            XCTAssertLessThanOrEqual(range.upperBound, lines.count,
                "range \(range) out of bounds (\(lines.count) lines) in \(src.debugDescription)", file: file, line: line)
            previousEnd = range.upperBound
            covered.formUnion(range)
        }
        for (i, text) in lines.enumerated() where !covered.contains(i) {
            XCTAssertTrue(
                text.trimmingCharacters(in: .whitespaces).isEmpty,
                "line \(i) (\(text.debugDescription)) is uncovered but not blank, in \(src.debugDescription)",
                file: file, line: line)
        }
    }

    /// The concrete arithmetic the publish builder depends on, spelled out for
    /// one fixture so a regression names the block rather than the corpus.
    func test_lineRanges_areTheBlocksOwnSourceLines() {
        let ranges = MarkdownBlockParser.parseWithLineRanges(
            "# H\n\nprose one\nprose two\n\n```\nfenced\n```\n\n> quote")
            .map(\.lines)
        XCTAssertEqual(ranges, [0..<1, 2..<4, 5..<8, 9..<10])
    }

    // MARK: - a parse always comes back

    /// Every space the trim removes, the marker strip removes too: a `>` the
    /// two disagreed about was parsed again, unchanged, until the stack ran out.
    func test_aQuoteAfterAnySpaceTheTrimRemoves() {
        let spaces = (UInt32(0)...0xFFFF).compactMap(Unicode.Scalar.init)
            .filter(CharacterSet.whitespaces.contains)
        for named in ["\u{A0}", "\u{2003}", "\u{200B}", "\u{3000}"] as [Unicode.Scalar] {
            XCTAssertTrue(spaces.contains(named), "U+\(String(named.value, radix: 16)) is not trimmed")
        }
        for space in spaces {
            let blocks = MarkdownBlockParser.parseWithLineRanges("before\n\(space)> hello\n \(space)>> deeper\nafter")
            let name = "U+\(String(space.value, radix: 16))"
            XCTAssertEqual(blocks.map(\.block), [
                .paragraph(lines: ["before"]),
                .blockquote(blocks: [.paragraph(lines: ["hello"]),
                                     .blockquote(blocks: [.paragraph(lines: ["deeper"])])]),
                .paragraph(lines: ["after"]),
            ], name)
            XCTAssertEqual(blocks.map(\.lines), [0..<1, 1..<3, 3..<4], name)
        }
    }

    /// Quotes inside quotes stop at a depth; the marks past it are text, so a
    /// pasted line of ten thousand `>` is neither a crash nor a loss.
    func test_quotesPastTheDeepestAreText() {
        let limit = MarkdownBlockParser.deepestQuote
        for count in [1, limit, limit + 1, 10_000] {
            let src = String(repeating: ">", count: count) + " far down\n\nafter"
            let parsed = MarkdownBlockParser.parseWithLineRanges(src)
            XCTAssertEqual(parsed.map(\.lines), [0..<1, 2..<3])
            var inner = parsed.map(\.block)
            var depth = 0
            while case .blockquote(let blocks)? = inner.first { inner = blocks; depth += 1 }
            XCTAssertEqual(depth, min(count, limit))
            let left = String(repeating: ">", count: count - depth)
            XCTAssertEqual(inner.first, .paragraph(lines: [left.isEmpty ? "far down" : left + " far down"]))
        }
    }

    /// Markers and spaces in any order: the parse returns, and its ranges tile.
    func test_anyMarkersAndSpacesParse() {
        let pieces = [">", ">", ">", "#", "-", "*", "+", "1.", "|", "|---|", "```", "[^1]:", "![a](./b)", "x", "\u{301}",
                      " ", " ", "\t", "\u{A0}", "\u{2003}", "\u{200B}", "\u{3000}", "\u{2028}", "\r", "\r\n", "\n", "\n", "\n\n"]
        var rng = SplitMix(state: 20_261_221)
        for _ in 0..<20_000 {
            let src = (0..<Int.random(in: 1...14, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined()
            assertRangesTile(src)
            let ranges = ManuscriptBlocks.parse(src).map(\.lines)
            for (one, next) in zip(ranges, ranges.dropFirst()) {
                XCTAssertLessThanOrEqual(one.upperBound, next.lowerBound, src.debugDescription)
            }
        }
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
