import XCTest
@testable import MaughamCore

/// A backslash that holds a typed mark as text: at the start of a line, or after
/// a mark at the end of a heading, a name or a transition. It does not print,
/// and it changes no line's type.
final class FountainHeldMarkTests: XCTestCase {

    private func last(_ text: String) throws -> FountainLine { try XCTUnwrap(FountainTokenizer().parse(text).lines.last) }

    private func escapes(_ line: FountainLine) -> [NSRange] {
        line.inlineSpans.filter { $0.kind == .escape }.map(\.range)
    }

    func test_aBackslashBeforeAMarkThatWouldOpenTheLineIsNotContent() throws {
        for mark in [".38 calibre", "@home", "!", "!so", "> so", ">so<", "~50 gulls", "= a sum", "===", "# One", "###### Six", "[[b]] c", "[[b", "/* a"] {
            for (above, element) in [("x\n", ScreenplayElement.action), ("X\n", .dialogue)] {
                let line = try last(above + "\\" + mark)
                XCTAssertEqual(line.element, element, mark)
                XCTAssertEqual(line.content, mark)
                XCTAssertFalse(line.isForced)
                XCTAssertEqual(escapes(line), [NSRange(location: 2, length: 1)], mark)
                XCTAssertFalse(line.inlineSpans.contains { $0.kind == .note }, mark)
            }
        }
        // Whatever the line is.
        XCTAssertEqual(try last("x\n\n\\.BOB").content, ".BOB")
        XCTAssertEqual(try last("x\n\n\\.BOB").element, .character)
        XCTAssertEqual(try last("x\n\n\\.CUT TO:").content, ".CUT TO:")
        // Set in, and in no ASCII.
        XCTAssertEqual(try last("x\n  \\.38 ").content, ".38")
        XCTAssertEqual(escapes(try last("x\n  \\.38 ")).first, NSRange(location: 4, length: 1))
        XCTAssertEqual(try last("x\n\u{A0}\\.été").content, ".été")
        XCTAssertEqual(escapes(try last("x\n\u{A0}\\.été")).first, NSRange(location: 3, length: 1))
        // The first pair of brackets is held, and a note after it is one.
        let two = "x\n\\[[a]] and [[b]]"
        let note = try XCTUnwrap(try last(two).inlineSpans.first { $0.kind == .note })
        XCTAssertEqual((two as NSString).substring(with: note.range), "[[b]]")
    }

    func test_aBackslashAfterAMarkThatWouldEndTheLineIsNotContent() throws {
        let cases: [(String, String, ScreenplayElement)] = [
            ("INT. PIER #9#\\", "INT. PIER #9#", .sceneHeading), (".Page 1 #9#\\ ", "Page 1 #9#", .sceneHeading),
            ("MARA ^\\", "MARA ^", .character), ("@Mara^\\", "Mara^", .character), ("> a <\\", "a <", .transition), (">МАРА<\\", "МАРА<", .transition),
        ]
        for (text, content, element) in cases {
            let line = try last("x\n\n" + text)
            XCTAssertEqual(line.element, element, text)
            XCTAssertEqual(line.content, content)
            XCTAssertNil(line.sceneNumber)
            XCTAssertFalse(line.isDualSecond)
            let at = ("x\n\n" + text as NSString).range(of: "\\")
            XCTAssertEqual(escapes(line), [at], text)
        }
        let numbered = try last("INT. PIER #9#\\ #4A#")
        XCTAssertEqual(numbered.content, "INT. PIER #9#")
        XCTAssertEqual(numbered.sceneNumber, "4A")
        let second = try last("MARA ^\\ ^")
        XCTAssertEqual(second.content, "MARA ^")
        XCTAssertTrue(second.isDualSecond)
        let setIn = try last(" @  *Mara* ^")
        XCTAssertEqual(setIn.content, "*Mara*")
        XCTAssertEqual(setIn.contentOffset, 4)
        let both = try last("x\n\n\\.BOB ^\\")
        XCTAssertEqual(both.content, ".BOB ^")
        XCTAssertEqual(escapes(both).map(\.location), [3, 10])
    }

    func test_anyOtherBackslashIsContent() throws {
        for text in ["\\", "\\a", "\\..38", "\\#9", "\\#", "\\=so", "\\==", "\\####### x", "\\[b]", "\\/ a", "\\-", "\\ .38", "\\\\.38", "a \\.38", "\\é",
                     "a #9#\\", "a ^\\", "a <\\", "a \\[[b", "C:\\"] {
            XCTAssertEqual(try last("x\n" + text).content, text)
        }
        for text in ["INT. PIER\\", "INT. PIER #9\\", "INT. PIER ##\\", "INT. PIER #9# \\", "INT. PIER #9#\\\\", "MARA\\", "MARA <\\", "\\INT. PIER"] {
            XCTAssertEqual(try last("x\n\n" + text).content, text)
        }
        XCTAssertEqual(try last("x\n!\\.38").content, "\\.38", "it is not at the start of the line")
        XCTAssertEqual(try last("x\n\n> CUT ^\\").content, "CUT ^\\")
    }

    /// `\*` and its like, where Publish leaves the backslash out.
    func test_theBackslashOfAnEscapedStarIsASpanWhereItDoesNotPrint() throws {
        let text = "x\nSo \\*a\\* and \\_b\\_, \\~ \\\\."
        let line = try last(text)
        XCTAssertEqual(line.content, String(text.dropFirst(2)))
        XCTAssertEqual(escapes(line).count, 6)
        XCTAssertEqual(line.inlineSpans.count, 6, "an escaped underscore underlines nothing")
        for range in escapes(line) { XCTAssertEqual((text as NSString).substring(with: range), "\\") }
        XCTAssertEqual(try last("x\n\\\\ alone").inlineSpans.map(\.kind), [.escape])
        // A heading, a name and a transition print letter for letter.
        for text in ["INT. \\*A\\*", "MARA \\*", "> a \\*"] {
            XCTAssertEqual(escapes(try last("x\n\n" + text)), [], text)
        }
    }

    // MARK: - Against the tokenizer before it

    private static let pieces = [
        "\\", "\\", "\\", "\\\\", "\\*", "\\_", ".", "..", "@", "!", ">", "<", "~", "=", "= ", "===", "#", "# ", "#9#", " #4A#", "[[", "]]", "[", "/*", "*/",
        "^", " ^", "*", "**", "_", "INT. ", "EXT ", "CUT TO:", "TO:", "MARA", "Mara", "PAGE 1", "(low)", "Title: ", " and ", "oar", "é", "МАРА", "\u{A0}",
        "\u{301}", " ", "  ", "\t",
    ]

    private func scripts() -> [String] {
        var random = SplitMix64(seed: 20_261_222)
        func below(_ n: Int) -> Int { Int(random.next() % UInt64(n)) }
        return (0..<4_000).map { _ in
            (0..<(1 + below(9))).map { _ in
                let line = (0..<below(6)).map { _ in Self.pieces[below(Self.pieces.count)] }.joined()
                return (below(4) == 0 ? "\\" : "") + line + (below(4) == 0 ? "\\" : "")
            }
                .joined(separator: ["\n", "\n", "\n\n", "\r\n"][below(4)])
        }
    }

    /// The type of every line, and all that hangs on it, is what it was.
    func test_noLineOfAnyScriptChangesItsType() {
        var held = 0, spans = 0
        for text in scripts() {
            let new = FountainTokenizer().parse(text), old = FountainTokenizerReference().parse(text)
            XCTAssertEqual(new.titlePage, old.titlePage)
            XCTAssertEqual(new.lines.count, old.lines.count)
            for (n, o) in zip(new.lines, old.lines) {
                XCTAssertEqual(n.range, o.range, text)
                XCTAssertEqual(n.element, o.element, text)
                XCTAssertEqual(n.isForced, o.isForced, text)
                XCTAssertEqual(n.isDualSecond, o.isDualSecond, text)
                XCTAssertEqual(n.sceneNumber, o.sceneNumber, text)
                XCTAssertEqual(n.sourceCase, o.sourceCase, text)
                if n.content != o.content {
                    held += 1
                    XCTAssertTrue(["\\" + n.content, n.content + "\\", "\\" + n.content + "\\"].contains(o.content), text)
                }
                // The content is where it is said to be, for the phone to place a span in it.
                if n.inlineSpans.contains(where: { $0.kind != .sceneNumber }) {
                    spans += 1
                    let line = (text as NSString).substring(with: n.range) as NSString
                    let length = n.content.utf16.count
                    XCTAssertLessThanOrEqual(n.contentOffset + length, line.length, text)
                    guard n.contentOffset + length <= line.length else { return }
                    XCTAssertEqual(line.substring(with: NSRange(location: n.contentOffset, length: length)), n.content, text)
                }
            }
            if testRun?.failureCount ?? 0 > 0 { return }
        }
        XCTAssertGreaterThan(held, 300)
        XCTAssertGreaterThan(spans, 2_000)
    }

    /// A script without one is read exactly as it was.
    func test_aScriptWithNoBackslashIsReadAsItWas() {
        for text in scripts().map({ $0.replacingOccurrences(of: "\\", with: "") }) {
            let new = FountainTokenizer().parse(text), old = FountainTokenizerReference().parse(text)
            for (n, o) in zip(new.lines, old.lines) {
                XCTAssertEqual(n.content, o.content, text)
                XCTAssertEqual(n.inlineSpans, o.inlineSpans, text)
            }
            if testRun?.failureCount ?? 0 > 0 { return }
        }
    }
}
