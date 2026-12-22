import XCTest
import SwiftUI
import MaughamCore
@testable import MaughamPhone

/// Tests for `FountainInlineEmphasisRenderer.attributedContent(for:style:)` — the
/// pure function that applies the SHARED tokenizer's `FountainInlineSpan` values
/// (italic / bold / underline / note) to the phone reader's `AttributedString`.
///
/// CONTRACT (mirrors `ScreenplayMode.applyInlineSpan` on Mac):
///   .emphasis(traits) → bold and/or italic font on the content span (markers
///                       already excluded by the tokenizer); traits compose so
///                       [.bold, .italic] yields bold-italic.
///   .emphasisMarker   → asterisk markers at 30 % opacity (no font change)
///   .underline        → underline decoration on inner; _ markers at 30 % opacity
///   .note      → italic font + 40 % opacity over full [[...]] span (markers incl.)
///   .note element lines → plain (skip span pass; element-level style handles it)
///
/// Every test parses REAL Fountain source through `DocumentReaderView.parseFountain`
/// — the exact production parse path — so the parser-produced `inlineSpans` are
/// exercised, not hand-built spans. A hand-built-span test could pass while the
/// real parser→renderer wiring is broken; parsing real text closes that gap.
final class FountainInlineEmphasisTests: XCTestCase {

    // MARK: - Helpers

    /// Parse real Fountain through the production path and return the first line
    /// matching `element` (default: the first body line with non-empty content).
    private func parsedLine(
        from source: String,
        element: ScreenplayElement? = nil
    ) -> FountainLine {
        let script = DocumentReaderView.parseFountain(source)
        if let element {
            return script.lines.first { $0.element == element }!
        }
        return script.lines.first { !$0.content.isEmpty }!
    }

    private func attributedContent(_ line: FountainLine, style: FountainLineStyle? = nil) -> AttributedString {
        let s = style ?? FountainStyler.style(for: line)
        return FountainInlineEmphasisRenderer.attributedContent(for: line, style: s)
    }

    /// Advance an `AttributedString.Index` by `n` characters.
    private func attrIndex(_ n: Int, in attr: AttributedString) -> AttributedString.Index {
        var idx = attr.startIndex
        for _ in 0 ..< n { idx = attr.index(afterCharacter: idx) }
        return idx
    }

    private func fontAt(_ index: Int, in attr: AttributedString) -> Font? {
        let i = attrIndex(index, in: attr)
        let next = attr.index(afterCharacter: i)
        return attr[i ..< next].font
    }

    private func foregroundColorAt(_ index: Int, in attr: AttributedString) -> Color? {
        let i = attrIndex(index, in: attr)
        let next = attr.index(afterCharacter: i)
        return attr[i ..< next].foregroundColor
    }

    private func underlineAt(_ index: Int, in attr: AttributedString) -> Text.LineStyle? {
        let i = attrIndex(index, in: attr)
        let next = attr.index(afterCharacter: i)
        return attr[i ..< next].underlineStyle
    }

    /// Character offset of `substring`'s first occurrence in the AttributedString.
    private func offset(of substring: String, in attr: AttributedString) -> Int? {
        let content = String(attr.characters)
        guard let range = content.range(of: substring) else { return nil }
        return content.distance(from: content.startIndex, to: range.lowerBound)
    }

    // MARK: - Fast path: no spans

    func test_noSpans_returnsPlainAttributedString() {
        let line = parsedLine(from: "He walks in.\n")
        XCTAssertTrue(line.inlineSpans.isEmpty, "precondition: parser produced no spans")
        let attr = attributedContent(line)
        XCTAssertEqual(String(attr.characters), "He walks in.")
        XCTAssertNil(fontAt(0, in: attr))
    }

    // MARK: - .note element lines skip the span pass

    func test_noteElementLine_returnsPlain() {
        let line = parsedLine(from: "[[This is a note]]\n", element: .note)
        XCTAssertEqual(line.element, .note)
        let attr = attributedContent(line)
        XCTAssertEqual(String(attr.characters), "[[This is a note]]")
        XCTAssertNil(fontAt(0, in: attr), "no per-run font on .note element lines")
    }

    // MARK: - Italic

    func test_italic_innerTextIsItalic_markersFaded() {
        let line = parsedLine(from: "He said *hello* quietly.\n")
        XCTAssertTrue(line.inlineSpans.contains { $0.kind == .emphasis([.italic]) },
                      "precondition: parser produced an italic span")
        let attr = attributedContent(line)
        guard let star = offset(of: "*hello*", in: attr) else {
            XCTFail("marker not found"); return
        }
        // Inner 'h' (star + 1) should be italic; the * marker should be faded.
        XCTAssertEqual(fontAt(star + 1, in: attr), Font.body.italic(),
                       "inner italic text should have italic font")
        XCTAssertNotNil(foregroundColorAt(star, in: attr),
                        "leading * marker should be faded")
        // Closing * is at star + 6 ("*hello*" = 7 chars, last index 6).
        XCTAssertNotNil(foregroundColorAt(star + 6, in: attr),
                        "trailing * marker should be faded")
    }

    func test_italic_inDialogueContext() {
        let line = parsedLine(from: "\nALICE\nShe said *yes*.\n", element: .dialogue)
        let attr = attributedContent(line)
        guard let star = offset(of: "*yes*", in: attr) else {
            XCTFail("marker not found"); return
        }
        XCTAssertEqual(fontAt(star + 1, in: attr), Font.body.italic())
    }

    // MARK: - Bold

    func test_bold_innerTextIsBold_markersFaded() {
        let line = parsedLine(from: "She said **wow** loudly.\n")
        XCTAssertTrue(line.inlineSpans.contains { $0.kind == .emphasis([.bold]) },
                      "precondition: parser produced a bold span")
        let attr = attributedContent(line)
        guard let stars = offset(of: "**wow**", in: attr) else {
            XCTFail("marker not found"); return
        }
        // Inner 'w' (stars + 2, skipping **) should be bold.
        XCTAssertEqual(fontAt(stars + 2, in: attr), Font.body.bold(),
                       "inner bold text should have bold font")
        // Both leading ** chars faded.
        XCTAssertNotNil(foregroundColorAt(stars, in: attr))
        XCTAssertNotNil(foregroundColorAt(stars + 1, in: attr))
    }

    // MARK: - Underline

    func test_underline_innerHasUnderline_markersFaded() {
        let line = parsedLine(from: "A _key term_ here.\n")
        XCTAssertTrue(line.inlineSpans.contains { $0.kind == .underline },
                      "precondition: parser produced an underline span")
        let attr = attributedContent(line)
        guard let underscore = offset(of: "_key term_", in: attr) else {
            XCTFail("marker not found"); return
        }
        XCTAssertNotNil(underlineAt(underscore + 1, in: attr),
                        "inner underlined text should have underlineStyle set")
        XCTAssertNil(underlineAt(underscore, in: attr),
                     "leading _ marker should NOT be underlined")
        XCTAssertNotNil(foregroundColorAt(underscore, in: attr),
                        "leading _ marker should be faded")
    }

    // MARK: - Inline [[note]] within a non-note line

    func test_inlineNote_isItalicAndDimmed_overWholeSpan() {
        let line = parsedLine(from: "He walked in. [[fix this]] He sat.\n")
        XCTAssertTrue(line.inlineSpans.contains { $0.kind == .note },
                      "precondition: parser produced a note span")
        let attr = attributedContent(line)
        guard let note = offset(of: "[[fix this]]", in: attr) else {
            XCTFail("note span not found"); return
        }
        // Whole span (including brackets) is italic + dimmed — check the bracket
        // and an inner char.
        XCTAssertEqual(fontAt(note, in: attr), Font.body.italic(),
                       "[[ bracket should be italic (whole-span treatment)")
        XCTAssertNotNil(foregroundColorAt(note, in: attr),
                        "note span should be dimmed")
        XCTAssertEqual(fontAt(note + 2, in: attr), Font.body.italic(),
                       "inner note text should be italic")
    }

    // MARK: - Multiple spans in one line

    func test_multipleSpans_bothApplied() {
        let line = parsedLine(from: "This is *italic* and **bold** text.\n")
        XCTAssertTrue(line.inlineSpans.contains { $0.kind == .emphasis([.italic]) }
                      && line.inlineSpans.contains { $0.kind == .emphasis([.bold]) },
                      "precondition: parser produced both italic and bold spans")
        let attr = attributedContent(line)

        guard let i = offset(of: "*italic*", in: attr) else {
            XCTFail("*italic* not found"); return
        }
        XCTAssertEqual(fontAt(i + 1, in: attr), Font.body.italic(), "italic applied")

        guard let b = offset(of: "**bold**", in: attr) else {
            XCTFail("**bold** not found"); return
        }
        XCTAssertEqual(fontAt(b + 2, in: attr), Font.body.bold(), "bold applied")
    }

    // MARK: - A backslash that does not print

    /// Left out, and every other mark still on its own characters.
    func test_aBackslashThatHoldsAMarkIsNotShown() {
        let cases = [
            ("x\n\\.38 calibre\n", ".38 calibre"), ("x\n\\*No\\* and \\_so\\_\n", "*No* and _so_"), ("x\n\\[[a]] b\n", "[[a]] b"),
            ("x\n\\\\ or \\a\n", "\\ or \\a"), ("x\n\nINT. PIER #9#\\\n", "INT. PIER #9#"), ("x\n\nMARA ^\\\n", "MARA ^"),
        ]
        for (source, want) in cases {
            let lines = DocumentReaderView.parseFountain(source).lines.filter { !$0.content.isEmpty }
            XCTAssertEqual(String(attributedContent(lines[1]).characters), want, source)
        }
    }

    func test_aSpanIsOnItsWordsWhateverIsLeftOutBeforeIt() throws {
        for source in ["\\.38 is \\*a\\* *b*", "!Is \\*a\\* *b*", "   Is \\*a\\* *b*", "~\\* *b*", "> \\* *b* <", "\u{A0}é \\* *b*"] {
            let attr = attributedContent(DocumentReaderView.parseFountain("x\n" + source + "\n").lines[1])
            let at = try XCTUnwrap(offset(of: "*b*", in: attr), source)
            XCTAssertEqual(fontAt(at + 1, in: attr), Font.body.italic(), source)
            XCTAssertNil(fontAt(at, in: attr), source)
            XCTAssertNotNil(foregroundColorAt(at, in: attr), source)
        }
    }

    // MARK: - Uppercased content

    func test_uppercase_spansMapCorrectlyAfterUppercasing() {
        // Parse a real line carrying an italic span, then force the uppercased
        // style flag. Markers are ASCII so uppercasing does not shift offsets;
        // the parser-produced span must still map to the right (uppercased) chars.
        let line = parsedLine(from: "She *whispers* the secret.\n")
        var style = FountainStyler.style(for: line)
        style.uppercased = true
        let attr = FountainInlineEmphasisRenderer.attributedContent(for: line, style: style)
        let content = String(attr.characters)
        XCTAssertEqual(content, "SHE *WHISPERS* THE SECRET.",
                       "content uppercased; ASCII markers preserved")
        guard let star = offset(of: "*WHISPERS*", in: attr) else {
            XCTFail("uppercased marker not found in: \(content)"); return
        }
        XCTAssertEqual(fontAt(star + 1, in: attr), Font.body.italic(),
                       "italic span still maps correctly after uppercasing")
    }

    // MARK: - Combinable + nested emphasis via the shared scanner

    /// Substring covered by a span, document-relative.
    private func sub(_ span: FountainInlineSpan, in source: String) -> String {
        (source as NSString).substring(with: span.range)
    }

    func test_tripleAsterisk_isBoldItalicContentSpan() {
        // `***word***` → exactly one bold+italic content span over `word`.
        let source = "He yelled ***word*** loudly.\n"
        let line = parsedLine(from: source)
        let both = line.inlineSpans.filter {
            if case .emphasis(let t) = $0.kind { return t == [.bold, .italic] }
            return false
        }
        XCTAssertEqual(both.count, 1)
        XCTAssertEqual(sub(both[0], in: source), "word")

        // Rendered: inner glyph is bold-italic.
        let attr = attributedContent(line)
        guard let stars = offset(of: "***word***", in: attr) else {
            XCTFail("marker not found"); return
        }
        XCTAssertEqual(fontAt(stars + 3, in: attr), Font.body.bold().italic(),
                       "inner content should render bold-italic")
    }

    func test_nestedBoldInsideItalic_innerSpanIsBoldItalic() {
        // `*a **b** a*`: the span covering `b` carries italic + bold.
        let source = "Say *a **b** a* now.\n"
        let line = parsedLine(from: source)
        let inner = line.inlineSpans.first { span in
            if case .emphasis = span.kind { return self.sub(span, in: source) == "b" }
            return false
        }
        XCTAssertNotNil(inner)
        if case .emphasis(let t)? = inner?.kind {
            XCTAssertEqual(t, [.italic, .bold])
        } else {
            XCTFail("expected an emphasis span over `b`")
        }
    }
}
