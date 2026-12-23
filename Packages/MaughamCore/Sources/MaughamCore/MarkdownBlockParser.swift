import Foundation

/// A single block-level Markdown element. `table`/`soloImage` carry their
/// raw source lines so a consumer that doesn't render them (e.g. publish)
/// can degrade them to literal paragraph text byte-identically.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(lines: [String])              // raw untrimmed lines
    case list(ordered: Bool, items: [[String]])  // raw lines per item (first line = marker-stripped content)
    case fence(lines: [String], info: String?)   // raw verbatim lines; fence lines dropped
    case table(header: [String], rows: [[String]], rawLines: [String]) // rawLines = original source incl. delimiter row
    indirect case blockquote(blocks: [MarkdownBlock])
    case thematicBreak
    case soloImage(altText: String, path: String, rawLine: String)     // ./-relative whole-line image
}

/// Shared block-level Markdown parser: one line-oriented state machine
/// replacing the hand-rolled splitters previously duplicated across
/// publish/editor/phone surfaces. Block precedence, checked top of loop:
/// fence → blank → thematic break → heading → blockquote → table → list →
/// solo image → paragraph.
public enum MarkdownBlockParser {
    /// How deep quotes nest. A `>` past it is text: each level is a call on the
    /// stack, here and in every reader of the blocks, and one pasted line can
    /// hold thousands.
    static let deepestQuote = 32

    public static func parse(_ text: String) -> [MarkdownBlock] {
        parseWithLineRanges(text).map(\.block)
    }

    /// `parse` plus each block's half-open span of SOURCE LINE indices — the
    /// lines the block consumed, counting from 0 in `text.components(separatedBy:
    /// "\n")`. Blank lines between blocks belong to no block, so the ranges are
    /// ordered and non-overlapping but do not cover every line (pinned by
    /// `MarkdownBlockParserTests.test_lineRangesTileEveryFixture`).
    ///
    /// Additive by construction: `parse` IS this function's `.block` projection,
    /// so no `MarkdownBlock` case is widened — seven pattern-match sites across
    /// publish, the editor and the phone would break if one were.
    ///
    /// The publish AST builder needs the spans to hang each paragraph's `¶id`
    /// on the first node that paragraph produced.
    public static func parseWithLineRanges(
        _ text: String
    ) -> [(block: MarkdownBlock, lines: Range<Int>)] {
        parse(text, insideQuotes: 0)
    }

    private static func parse(
        _ text: String, insideQuotes depth: Int
    ) -> [(block: MarkdownBlock, lines: Range<Int>)] {
        // CRLF → LF once, here. `\r\n` is one line break either way, so the
        // returned line indices still index the caller's original string split
        // on "\n" (a `\r` rides at the end of each original line).
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [(block: MarkdownBlock, lines: Range<Int>)] = []
        var i = 0
        while i < lines.count {
            let blockStart = i
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)

            // Fence FIRST of all — its interior suppresses every other rule,
            // including blank-line paragraph breaks.
            if trimmed.hasPrefix("```") {
                let info = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var rawLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    rawLines.append(lines[i])
                    i += 1
                }
                blocks.append((.fence(lines: rawLines, info: info.isEmpty ? nil : info),
                               blockStart..<i))
                continue
            }

            if trimmed.isEmpty { i += 1; continue }

            // Thematic break BEFORE heading check — a bare `###` is an
            // ornament, not an H3.
            if isThematicBreakLine(trimmed) {
                i += 1
                blocks.append((.thematicBreak, blockStart..<i)); continue
            }

            // ATX heading: `#`..`######` then required whitespace then
            // non-empty content. 7+ `#` falls through to paragraph.
            if let (level, content) = parseHeading(trimmed) {
                i += 1
                blocks.append((.heading(level: level, text: content), blockStart..<i))
                continue
            }

            // Blockquote: consecutive `>`-prefixed lines, marker-stripped and
            // recursively parsed. No lazy continuation — a non-`>` line ends
            // the quote and is left for the outer loop to reprocess.
            var quoteLines: [String] = []
            while i < lines.count, let inner = quoted(lines[i], insideQuotes: depth) {
                quoteLines.append(inner)
                i += 1
            }
            if !quoteLines.isEmpty {
                let inner = parse(quoteLines.joined(separator: "\n"), insideQuotes: depth + 1)
                blocks.append((.blockquote(blocks: inner.map(\.block)), blockStart..<i))
                continue
            }

            // Table: a `|`-containing line followed by a GFM delimiter row.
            // Checked BEFORE list so `| a | b |` never falls into list/paragraph.
            if trimmed.contains("|"), i + 1 < lines.count,
               isTableDelimiterRow(lines[i + 1]) {
                let header = splitTableRow(trimmed)
                var rawLines = [lines[i], lines[i + 1]]
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.contains("|"), !t.isEmpty else { break }
                    rows.append(splitTableRow(t))
                    rawLines.append(lines[i])
                    i += 1
                }
                blocks.append((.table(header: header, rows: rows, rawLines: rawLines),
                               blockStart..<i))
                continue
            }

            // List: consecutive marker lines collect items. An INDENTED
            // non-marker, non-blank line stays inside the current item's
            // text. A blank line ends the block; so does an UNINDENTED
            // non-marker line — that line is left for the outer loop to
            // reprocess as a normal block.
            if let (ordered, firstContent) = parseListMarker(lines[i]) {
                var items: [[String]] = [[firstContent]]
                i += 1
                listLoop: while i < lines.count {
                    if let (_, content) = parseListMarker(lines[i]) {
                        items.append([content])
                        i += 1
                        continue
                    }
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.isEmpty { break listLoop }
                    guard lines[i].hasPrefix(" ") || lines[i].hasPrefix("\t") else {
                        break listLoop   // unindented — end list, reprocess line
                    }
                    items[items.count - 1].append(lines[i])
                    i += 1
                }
                blocks.append((.list(ordered: ordered, items: items), blockStart..<i))
                continue
            }

            // Solo image: whole trimmed line is a `![alt](./relative/path)`
            // reference — never a remote URL. Checked before paragraph
            // accumulation so it isn't swallowed as prose.
            if let (altText, path) = matchSoloImage(trimmed) {
                let image = MarkdownBlock.soloImage(
                    altText: altText, path: path, rawLine: lines[i])
                i += 1
                blocks.append((image, blockStart..<i)); continue
            }

            // Paragraph: gather consecutive raw lines until a blank line
            // or the start of another block kind. Quote is the ONLY new
            // block kind that interrupts accumulation without a blank line
            // — this is the sole rule. Table
            // and solo image do NOT interrupt accumulation: a table/image line
            // FOLLOWING prose (e.g. `text\n| a | b |`) stays in the one
            // paragraph, byte-for-byte with publish's old paragraph loop. A
            // LEADING table/image block followed by prose is different: it is
            // claimed as its own block at the top of the loop, so the trailing
            // prose becomes a SEPARATE paragraph. That split is an intentional,
            // ledger-sanctioned deviation from the old glue (Task 5 review,
            // option (a): uniform block grammar over re-gluing) — locked by the
            // split pins in ProjectASTBuilderTests.
            var paraLines: [String] = []
            while i < lines.count {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                if t.isEmpty || isThematicBreakLine(t) || parseHeading(t) != nil
                    || quoted(lines[i], insideQuotes: depth) != nil {
                    break
                }
                paraLines.append(lines[i])
                i += 1
            }
            blocks.append((.paragraph(lines: paraLines), blockStart..<i))
        }
        return blocks
    }

    /// A line of only `-` (count >= 3), or exactly `***`, or exactly `###`
    /// (spaces stripped first) — mirrors the editor's scene-break rule.
    private static func isThematicBreakLine(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        if stripped == "***" || stripped == "###" { return true }
        return stripped.count >= 3 && stripped.allSatisfy { $0 == "-" }
    }

    /// Parse an ATX-heading line. Returns nil unless there is whitespace
    /// after a run of 1–6 `#` and non-empty content after it.
    private static func parseHeading(_ trimmed: String) -> (level: Int, content: String)? {
        var level = 0
        for ch in trimmed {
            if ch == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level) else { return nil }
        let after = String(trimmed.dropFirst(level))
        guard after.hasPrefix(" ") || after.hasPrefix("\t") else { return nil }
        let content = after.trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return (level, content)
    }

    /// Match `^\s*([-*+]|\d{1,9}[.)])\s+` and return whether the marker is
    /// ordered plus the content that follows the marker's whitespace run.
    /// Called after the thematic-break check, so `* * *` never reaches here.
    private static func parseListMarker(_ line: String) -> (ordered: Bool, content: String)? {
        var idx = line.startIndex
        while idx < line.endIndex, line[idx] == " " || line[idx] == "\t" {
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return nil }

        let ordered: Bool
        if line[idx] == "-" || line[idx] == "*" || line[idx] == "+" {
            ordered = false
            idx = line.index(after: idx)
        } else if line[idx].isNumber {
            var digits = 0
            while idx < line.endIndex, line[idx].isNumber, digits < 9 {
                idx = line.index(after: idx)
                digits += 1
            }
            guard idx < line.endIndex, line[idx] == "." || line[idx] == ")" else { return nil }
            ordered = true
            idx = line.index(after: idx)
        } else {
            return nil
        }

        guard idx < line.endIndex, line[idx] == " " || line[idx] == "\t" else { return nil }
        while idx < line.endIndex, line[idx] == " " || line[idx] == "\t" {
            idx = line.index(after: idx)
        }
        return (ordered, String(line[idx...]))
    }

    /// A quote line without its leading whitespace, one `>` and one optional
    /// following space; nil when the line is no quote. The one answer to both
    /// questions, so a line read as a quote has always lost a marker and the
    /// recursion ends. Leading whitespace is what `trimmingCharacters` removes
    /// everywhere else here (a no-break or zero-width space too).
    private static func quoted(_ line: String, insideQuotes depth: Int) -> String? {
        guard depth < deepestQuote else { return nil }
        let start = line.unicodeScalars.drop(while: CharacterSet.whitespaces.contains)
        var rest = Substring(start)
        guard rest.hasPrefix(">") else { return nil }
        rest.removeFirst()
        if rest.hasPrefix(" ") { rest.removeFirst() }
        return String(rest)
    }

    /// A GFM-style delimiter row: pipe-separated cells each matching `:?-+:?`.
    private static func isTableDelimiterRow(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return false }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            var s = Substring(cell)
            if s.first == ":" { s.removeFirst() }
            if s.last == ":" { s.removeLast() }
            return !s.isEmpty && s.allSatisfy { $0 == "-" }
        }
    }

    /// Splits a table row on unescaped `|`, trims each cell, and drops a
    /// leading/trailing empty cell produced by enclosing pipes (`| a | b |`).
    static func splitTableRow(_ line: String) -> [String] {
        var cells: [String] = []
        var current = ""
        let chars = Array(line)
        var idx = 0
        while idx < chars.count {
            if chars[idx] == "\\", idx + 1 < chars.count, chars[idx + 1] == "|" {
                current.append("|")
                idx += 2
                continue
            }
            if chars[idx] == "|" {
                cells.append(current)
                current = ""
                idx += 1
                continue
            }
            current.append(chars[idx])
            idx += 1
        }
        cells.append(current)
        if let first = cells.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            cells.removeFirst()
        }
        if let last = cells.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            cells.removeLast()
        }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Matches a whole trimmed line as a `./`-relative solo image reference,
    /// returning its alt text and path. Public so consumers that need to
    /// detect an embedded (non-block-start) solo-image line — e.g.
    /// `ResearchNotePreviewPane` re-scanning a `.paragraph` block's raw lines
    /// for a same-run image reference — share this one regex instead of
    /// keeping a second copy.
    public static func matchSoloImage(_ trimmed: String) -> (altText: String, path: String)? {
        guard trimmed.hasPrefix("![") else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = soloImageRegex.firstMatch(in: trimmed, range: range),
              let altRange = Range(match.range(at: 1), in: trimmed),
              let pathRange = Range(match.range(at: 2), in: trimmed) else { return nil }
        return (String(trimmed[altRange]), String(trimmed[pathRange]))
    }

    /// Compiled once: the note editor asks on a keystroke.
    private static let soloImageRegex = try! NSRegularExpression(
        pattern: #"^!\[(.*?)\]\((\.[/][^)]+)\)$"#)

    /// One line of a note that is a picture and nothing else.
    public struct SoloImageLine: Equatable, Sendable {
        public let altText: String
        /// As written, `./` included.
        public let path: String
        /// The line in UTF-16 units of the text asked about, without its break.
        public let range: NSRange
    }

    /// **Every line of `text` a research note shows as a picture**, in order:
    /// each `.soloImage` block, and each line of a paragraph that
    /// `matchSoloImage` reads as one (a picture straight under a sentence).
    /// The lines `ResearchNotePreviewPane` draws, and the ones the note editor
    /// draws a picture under. A line in a code fence, a list, a quote or a
    /// table is not one.
    public static func soloImageLines(in text: String) -> [SoloImageLine] {
        // Nearly every note, and every keystroke in one: no picture, no parse.
        let ns = text as NSString
        guard ns.range(of: "](./", options: .literal).location != NSNotFound else { return [] }
        var found: [(line: Int, altText: String, path: String)] = []
        for (block, lines) in parseWithLineRanges(text) {
            switch block {
            case .soloImage(let altText, let path, _):
                found.append((lines.lowerBound, altText, path))
            case .paragraph(let raw):
                for (offset, line) in raw.enumerated() {
                    guard let image = matchSoloImage(line.trimmingCharacters(in: .whitespaces)) else { continue }
                    found.append((lines.lowerBound + offset, image.altText, image.path))
                }
            case .heading, .list, .fence, .table, .blockquote, .thematicBreak:
                break
            }
        }
        guard !found.isEmpty else { return [] }

        // Line numbers to ranges, in one walk of the text as it was given.
        var out: [SoloImageLine] = []
        var number = 0, start = 0
        for image in found {
            var end = lineEnd(from: start, in: ns)
            while number < image.line {
                start = min(end + 1, ns.length)
                end = lineEnd(from: start, in: ns)
                number += 1
            }
            if end > start, ns.character(at: end - 1) == 0x0D { end -= 1 }   // CRLF
            out.append(SoloImageLine(altText: image.altText, path: image.path,
                                     range: NSRange(location: start, length: end - start)))
        }
        return out
    }

    /// Where the line starting at `start` ends: its `\n`, or the text's end.
    private static func lineEnd(from start: Int, in text: NSString) -> Int {
        let found = text.range(of: "\n", options: .literal,
                               range: NSRange(location: start, length: text.length - start))
        return found.location == NSNotFound ? text.length : found.location
    }

    /// Every `![alt](path)` occurrence anywhere in `text`, in document order —
    /// an unanchored scan, unlike `matchSoloImage` above (whole-line, `./`-relative
    /// only). Shared home for consumers harvesting images embedded alongside other
    /// content in a run of text, e.g. `PaletteCard`'s `## Images` section (which may
    /// mix dash items, prose, and inline image references on the same or different
    /// lines) — one regex instead of a second hand-rolled copy per caller.
    public static func findInlineImages(in text: String) -> [(altText: String, path: String)] {
        guard let regex = try? NSRegularExpression(pattern: #"!\[(.*?)\]\(([^)]+)\)"#) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let altRange = Range(match.range(at: 1), in: text),
                  let pathRange = Range(match.range(at: 2), in: text) else { return nil }
            return (String(text[altRange]), String(text[pathRange]))
        }
    }
}
