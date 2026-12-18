import Foundation

/// The paragraphs of a text with their UTF-16 ranges, by exactly the rule
/// `ParagraphParser.parse` splits by: blank-line blocks; a Fountain
/// whitespace-only "held blank" inside a block stays in it
/// (`preservesHeldBlankLines`); `<!-- ¶id -->` anchor lines end a block and are
/// dropped; every line terminator `Character.isNewline` knows (`\n`, `\r`,
/// `\r\n` as one, U+0085, U+2028, U+2029) ends a line; a block's text is its
/// lines joined with `\n` and trimmed of `.newlines`, and a block whose text
/// is empty is dropped.
///
/// `text` equals `ParagraphParser.parse(…)[i].text` for every input (pinned by
/// `EditIdentityGeneratedTests.test_paragraphSpansAgreeWithTheParser`).
/// `range` is the UTF-16 span of the block in the input after the trim; where
/// the block holds only `\n` terminators, `text` is exactly the input at
/// `range`. `ParagraphEditIdentity.choose` uses it to re-split only the window
/// an edit reached, and checks that window against `ParagraphParser` itself.
public enum ParagraphSpans {
    public static func parse(_ text: String, preservesHeldBlankLines: Bool) -> [(range: Range<Int>, text: String)] {
        let units = Array(text.utf16)
        return spans(units, in: 0..<units.count, preservesHeldBlankLines: preservesHeldBlankLines)
            .map { ($0.range, $0.text) }
    }

    struct Span: Equatable {
        var range: Range<Int>
        var text: String
    }

    /// The spans of `units[bounds]`, ranges in `units`' own offsets. The
    /// bounds are read as if they were the whole text.
    /// `makingText: false` leaves every `text` empty (ranges only).
    static func spans(_ units: [UInt16], in bounds: Range<Int>, preservesHeldBlankLines held: Bool,
                      makingText: Bool = true) -> [Span] {
        var result: [Span] = []
        let n = bounds.upperBound
        var i = bounds.lowerBound
        guard i < n else { return result }
        var blockStart = -1, blockEnd = -1

        func flush() {
            defer { blockStart = -1; blockEnd = -1 }
            guard blockStart >= 0 else { return }
            var s = blockStart, e = blockEnd
            while s < e, isNewlineSetMember(units[s]) { s += 1 }
            while e > s, isNewlineSetMember(units[e - 1]) { e -= 1 }
            guard s < e else { return }
            result.append(Span(range: s..<e, text: makingText ? joinedText(units, s..<e) : ""))
        }

        while true {
            let lineStart = i
            while i < n, !isTerminator(units[i]) { i += 1 }
            let lineEnd = i
            if isBlankLine(units, lineStart, lineEnd) {
                if held && lineEnd > lineStart && blockStart >= 0 {
                    blockEnd = lineEnd
                } else {
                    flush()
                }
            } else if mightBeAnchor(units, lineStart, lineEnd),
                      ParagraphID.parseComment(String(decoding: units[lineStart..<lineEnd], as: UTF16.self)) != nil {
                flush()
            } else {
                if blockStart < 0 { blockStart = lineStart }
                blockEnd = lineEnd
            }
            if i >= n { break }
            if units[i] == 0x0D, i + 1 < n, units[i + 1] == 0x0A { i += 2 } else { i += 1 }
        }
        flush()
        return result
    }

    @inline(__always)
    static func isTerminator(_ u: UInt16) -> Bool {
        u == 0x0A || u == 0x0D || u == 0x85 || u == 0x2028 || u == 0x2029
    }

    /// `CharacterSet.newlines`: U+000A–U+000D, U+0085, U+2028, U+2029.
    @inline(__always)
    static func isNewlineSetMember(_ u: UInt16) -> Bool {
        (u >= 0x0A && u <= 0x0D) || u == 0x85 || u == 0x2028 || u == 0x2029
    }

    /// Empty after trimming `CharacterSet.whitespaces` (Zs and tab), as the
    /// parser's `isBlankSpan`. A surrogate is never whitespace.
    static func isBlankLine(_ units: [UInt16], _ lo: Int, _ hi: Int) -> Bool {
        var k = lo
        while k < hi {
            let u = units[k]
            if u == 0x20 || u == 0x09 { k += 1; continue }
            if u < 0x80 || (u >= 0xD800 && u <= 0xDFFF) { return false }
            guard let scalar = Unicode.Scalar(u), CharacterSet.whitespaces.contains(scalar) else { return false }
            k += 1
        }
        return true
    }

    /// The parser's `mightBeAnchorSpan`: after leading spaces and tabs, a `<`
    /// or any non-ASCII unit.
    static func mightBeAnchor(_ units: [UInt16], _ lo: Int, _ hi: Int) -> Bool {
        var k = lo
        while k < hi {
            let u = units[k]
            if u == 0x20 || u == 0x09 { k += 1; continue }
            return u >= 0x80 || u == 0x3C
        }
        return false
    }

    /// The block's lines joined with `\n`: every terminator (`\r\n` as one)
    /// becomes `\n`.
    /// Whether `units[r]`, read as a paragraph's text (every terminator,
    /// CRLF as one, read as `\n`), is exactly `text`; unit by unit, with no
    /// allocation.
    static func spanText(_ units: [UInt16], _ r: Range<Int>, equals text: String) -> Bool {
        var k = r.lowerBound
        for t in text.utf16 {
            guard k < r.upperBound else { return false }
            let u = units[k]
            if u == 0x0D, k + 1 < r.upperBound, units[k + 1] == 0x0A {
                guard t == 0x0A else { return false }
                k += 2
            } else {
                guard t == (isTerminator(u) ? 0x0A : u) else { return false }
                k += 1
            }
        }
        return k == r.upperBound
    }

    static func joinedText(_ units: [UInt16], _ r: Range<Int>) -> String {
        var k = r.lowerBound
        var plain = true
        while k < r.upperBound {
            let u = units[k]
            if u != 0x0A && isTerminator(u) { plain = false; break }
            k += 1
        }
        if plain { return String(decoding: units[r], as: UTF16.self) }
        var out: [UInt16] = []
        out.reserveCapacity(r.count)
        k = r.lowerBound
        while k < r.upperBound {
            let u = units[k]
            if u == 0x0D, k + 1 < r.upperBound, units[k + 1] == 0x0A {
                out.append(0x0A); k += 2; continue
            }
            out.append(isTerminator(u) ? 0x0A : u)
            k += 1
        }
        return String(decoding: out, as: UTF16.self)
    }
}
