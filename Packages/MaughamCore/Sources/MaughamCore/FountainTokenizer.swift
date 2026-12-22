import Foundation

/// Parses Fountain source text into a typed `FountainScript`. Pure logic;
/// no AppKit dependencies. Uses a line-based state machine because Fountain
/// element classification is fundamentally context-sensitive.
public struct FountainTokenizer: Sendable {
    public init() {}

    private enum BlockState {
        case normal
        case boneyard
        case noteBlock
    }

    /// One physical line of the source, located by a single buffer pass.
    ///
    /// INTENT (spec §5.1): this is the seam a future INCREMENTAL tokenizer
    /// re-derives from — it is a real, documented type, not an inlined
    /// implementation detail. An incremental pass would re-scan only the
    /// dirty `LineRecord`s and splice them back into the line array, re-running
    /// classification on the affected window. Keep the classification inputs
    /// explicit (range, content range, blank/ASCII flags, first code unit) so
    /// that future seam needs no re-derivation from the raw buffer.
    ///
    /// Ranges are UTF-16 (the token coordinate space, matching `NSRange` over
    /// `textView.string`). `range` includes the line's trailing terminator (so
    /// consecutive records are contiguous, exactly as `.byLines`'
    /// `enclosingRange` is); `contentRange` excludes it.
    struct LineRecord {
        /// UTF-16 range including the trailing terminator (\n, \r, \r\n as one,
        /// U+0085, U+2028, U+2029). Matches `.byLines` enclosingRange.
        let range: NSRange
        /// UTF-16 range excluding the terminator. Matches `.byLines` substring
        /// range. Length 0 for a blank line that is just a terminator.
        let contentRange: NSRange
        /// `contentRange` with leading/trailing ASCII space/tab removed — the
        /// classification input, equal to `fastTrimWhitespaces` over an ASCII
        /// line. For a NON-ASCII line this is left equal to `contentRange`
        /// (the line materializes-and-Foundation-trims in the fallback path).
        let trimmedRange: NSRange
        /// True when the content (terminator excluded) is entirely ASCII
        /// whitespace (space/tab) or empty — i.e. `fastTrimWhitespaces` would
        /// yield "". Pure-ASCII fast path; non-ASCII content is never flagged
        /// blank here (it defers to Foundation).
        let isBlank: Bool
        /// True when every content code unit is < 0x80 — enables the ASCII
        /// classification fast paths; false routes the line through the
        /// materialize-and-use-existing-logic Foundation fallback.
        let isASCII: Bool
        /// First non-whitespace ASCII code unit of the content, or 0 when the
        /// line is blank / non-ASCII. Cheap forced-marker dispatch input.
        let firstUnit: UInt16
        /// True when the content contains any `*`, `_`, `[` or `\` — the only
        /// chars that can open an inline span, or hold a mark as text. When false
        /// the inline-span scan is provably empty and is skipped. Computed in the
        /// single scan pass.
        let hasMarkup: Bool
    }

    /// Materialize a String from a UTF-16 buffer slice known to be pure ASCII
    /// (every code unit < 0x80, so each is its own Unicode scalar). Faster than
    /// the NSString substring bridge on the per-line hot path; identical result
    /// to `(nsText as String).substring(with: range)` for ASCII ranges.
    /// (Measured 2026-06-10: `String(utf16CodeUnits:)` beats a hand-rolled
    /// `String(unsafeUninitializedCapacity:)` UTF-8 fill in Debug, where the
    /// per-byte bounds-checked loop dominates.)
    @inline(__always)
    static func asciiString(_ buffer: [UInt16], _ range: NSRange) -> String {
        if range.length == 0 { return "" }
        return buffer[range.location ..< (range.location + range.length)]
            .withUnsafeBufferPointer { String(utf16CodeUnits: $0.baseAddress!, count: $0.count) }
    }

    /// Single pass over the UTF-16 buffer producing `LineRecord`s. Terminators
    /// are recognized EXACTLY as `NSString.enumerateSubstrings(.byLines)` does:
    /// `\n` (LF), `\r` (CR), `\r\n` (CRLF — ONE terminator, only when adjacent),
    /// U+0085 (NEL), U+2028 (LS), U+2029 (PS).
    ///
    /// Matches `.byLines` enclosingRange semantics verified empirically
    /// (2026-06-10): a trailing terminator does NOT yield a final empty record
    /// (the caller appends the trailing zero-length line for a trailing `\n`,
    /// preserving the production contract); an interior blank line yields a
    /// zero-content record covering its terminator.
    static func scanLines(_ buffer: [UInt16]) -> [LineRecord] {
        var records: [LineRecord] = []
        let n = buffer.count
        // Pre-reserve: line density floor of ~1 record per 16 units avoids most
        // growth reallocations on real screenplay text.
        records.reserveCapacity(n / 16 + 1)
        // Hot loop over an unsafe pointer — strips Array bounds checks (a
        // measurable Debug win on a buffer this size).
        buffer.withUnsafeBufferPointer { buf in
            var i = 0
            let CR: UInt16 = 0x0D
            let LF: UInt16 = 0x0A
            let NEL: UInt16 = 0x0085
            let LS: UInt16 = 0x2028
            let PS: UInt16 = 0x2029
            let SPACE: UInt16 = 0x20
            let TAB: UInt16 = 0x09

            while i < n {
                let lineStart = i
                // Walk to the next terminator.
                while i < n {
                    let u = buf[i]
                    if u == LF || u == CR || u == NEL || u == LS || u == PS { break }
                    i += 1
                }
                let contentEnd = i   // exclusive; excludes terminator
                // Determine terminator length (CRLF merges only when adjacent).
                var termLen = 0
                if i < n {
                    if buf[i] == CR && i + 1 < n && buf[i + 1] == LF {
                        termLen = 2
                    } else {
                        termLen = 1
                    }
                }
                let lineEnd = i + termLen   // exclusive; includes terminator

                // Characterize the content [lineStart, contentEnd) in ONE walk:
                // ASCII-purity AND inline-markup presence (`*` 0x2A, `_` 0x5F,
                // `[` 0x5B and `\` 0x5C, which one comparison finds). Folding
                // markup detection here removes the separate per-line buffer walk
                // `lineMayHaveInlineMarkup` did.
                var isASCII = true
                var hasMarkup = false
                var j = lineStart
                while j < contentEnd {
                    let u = buf[j]
                    if u >= 0x80 { isASCII = false }
                    else if u == 0x2A || u == 0x5F || u &- 0x5B <= 1 { hasMarkup = true }
                    j += 1
                }

                var trimLo = lineStart
                var trimHi = contentEnd   // exclusive
                var firstUnit: UInt16 = 0
                if isASCII {
                    // ASCII fast trim — leading/trailing space (0x20) / tab
                    // (0x09), identical to fastTrimWhitespaces over ASCII.
                    while trimLo < trimHi {
                        let u = buf[trimLo]
                        if u == SPACE || u == TAB { trimLo += 1 } else { break }
                    }
                    while trimHi > trimLo {
                        let u = buf[trimHi - 1]
                        if u == SPACE || u == TAB { trimHi -= 1 } else { break }
                    }
                    if trimLo < trimHi { firstUnit = buf[trimLo] }
                } else {
                    // Non-ASCII: leave trimmedRange == contentRange; the line is
                    // materialized and Foundation-trimmed in the fallback path.
                    trimLo = lineStart
                    trimHi = contentEnd
                }
                // isBlank: pure-ASCII fast path only (matches fastTrim, which
                // defers non-ASCII to Foundation; a non-ASCII line is never
                // treated as blank and routes through materialization).
                let isBlank = isASCII && (trimLo == trimHi)

                records.append(LineRecord(
                    range: NSRange(location: lineStart, length: lineEnd - lineStart),
                    contentRange: NSRange(location: lineStart, length: contentEnd - lineStart),
                    trimmedRange: NSRange(location: trimLo, length: trimHi - trimLo),
                    isBlank: isBlank,
                    isASCII: isASCII,
                    firstUnit: isASCII ? firstUnit : 0,
                    hasMarkup: hasMarkup))

                i = lineEnd
                if termLen == 0 { break }
            }
        }
        return records
    }

    /// Trim leading/trailing `CharacterSet.whitespaces` (space, tab, Unicode
    /// `Zs`). Hot path: this tokenizer trims every line once per keystroke on
    /// the whole document. A pure-ASCII line is trimmed by a manual byte scan
    /// that allocates a single `String` from the trimmed `Substring`; the
    /// moment any non-ASCII byte appears we defer to Foundation so Unicode
    /// whitespace (U+00A0 etc.) keeps EXACT semantics. The result is identical
    /// to `String(raw).trimmingCharacters(in: .whitespaces)`.
    @inline(__always)
    static func fastTrimWhitespaces(_ raw: String) -> String {
        let utf8 = raw.utf8
        // Reject (defer) on any non-ASCII byte: a multibyte scalar could be a
        // `Zs` separator that Foundation would trim and we must not mis-handle.
        for byte in utf8 where byte >= 0x80 {
            return raw.trimmingCharacters(in: .whitespaces)
        }
        // Pure ASCII: trim space (0x20) / tab (0x09) from both ends over the
        // String's own indices (1 scalar == 1 UTF-8 byte == 1 Character here).
        var lo = raw.startIndex
        let hi0 = raw.endIndex
        var hi = hi0
        while lo < hi {
            let c = raw[lo]
            if c == " " || c == "\t" { lo = raw.index(after: lo) } else { break }
        }
        while hi > lo {
            let before = raw.index(before: hi)
            let c = raw[before]
            if c == " " || c == "\t" { hi = before } else { break }
        }
        if lo == raw.startIndex && hi == hi0 { return raw }
        return String(raw[lo..<hi])
    }

    public func parse(_ text: String) -> FountainScript {
        guard !text.isEmpty else { return .empty }
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        // Pre-pass: detect and parse title page block at document head.
        let (titlePage, titlePageEndOffset) = Self.parseTitlePage(
            nsText: nsText, fullRange: fullRange)

        // Single UTF-16 buffer pass: split the document into LineRecords once,
        // then drive the existing per-line state machine off them. Each line's
        // `raw` String is materialized exactly once from the record's content
        // range (replacing enumerateSubstrings' per-line String + thunk).
        let buffer = Array(text.utf16)
        let records = Self.scanLines(buffer)

        var lines: [FountainLine] = []
        lines.reserveCapacity(records.count + 1)
        var prevBlank = true
        var prevElement: ScreenplayElement = .action
        var prevWasDualSecond = false
        var blockState: BlockState = .normal

        for record in records {
            let enclosingRange = record.range

            // FACET: derive `trimmed` from the record's code-unit trimmed range
            // for ASCII lines (the common case) — one String materialization,
            // no `raw` substring + separate `fastTrimWhitespaces` pass. Non-
            // ASCII lines materialize the raw content and Foundation-trim it,
            // identical to the pre-rewrite path. `raw` (full content, untrimmed)
            // is materialized LAZILY below only when the inline-span scan needs
            // it (markup present).
            let trimmed: String
            if record.isASCII {
                // Materialize directly from the UTF-16 buffer slice (the line is
                // pure ASCII so every unit is a self-contained scalar) — avoids
                // the NSString substring bridge on the per-line hot path.
                trimmed = Self.asciiString(buffer, record.trimmedRange)
            } else {
                trimmed = nsText.substring(with: record.contentRange)
                    .trimmingCharacters(in: .whitespaces)
            }

            // If this line is inside the title page block, classify as .titlePage.
            // Don't update prevBlank/prevElement so body classification starts
            // from the same initial state regardless of title page close mode.
            if enclosingRange.location < titlePageEndOffset {
                lines.append(FountainLine(
                    range: enclosingRange,
                    element: .titlePage,
                    content: trimmed,
                    isForced: false,
                    sourceCase: Self.sourceCase(of: trimmed),
                    inlineSpans: []))
                continue
            }

            // While inside a multi-line block, classify the line as that
            // block kind. Exit on the closing marker.
            switch blockState {
            case .boneyard:
                lines.append(FountainLine(
                    range: enclosingRange,
                    element: .boneyard,
                    content: trimmed,
                    isForced: false,
                    sourceCase: Self.sourceCase(of: trimmed)))
                if trimmed.contains("*/") { blockState = .normal }
                prevBlank = false
                prevElement = .boneyard
                prevWasDualSecond = false
                continue
            case .noteBlock:
                lines.append(FountainLine(
                    range: enclosingRange,
                    element: .note,
                    content: trimmed,
                    isForced: false,
                    sourceCase: Self.sourceCase(of: trimmed)))
                if trimmed.contains("]]") { blockState = .normal }
                prevBlank = false
                prevElement = .note
                prevWasDualSecond = false
                continue
            case .normal:
                break
            }

            if trimmed.isEmpty {
                // Fountain "held" line: whitespace-only content of length >= 1
                // (canonically two spaces) inside an active dialogue block is
                // a `.dialogue` line with empty content — it pauses the block
                // rather than ending it. A truly empty line (length 0) always
                // ends the block, exactly as before.
                let dialogueBlockActive = prevElement == .character
                    || prevElement == .dialogue || prevElement == .parenthetical
                if record.contentRange.length > 0 && dialogueBlockActive {
                    lines.append(FountainLine(
                        range: enclosingRange,
                        element: .dialogue,
                        content: "",
                        isForced: false,
                        sourceCase: .neutral,
                        isDualSecond: prevWasDualSecond,
                        isHeldBlank: true))
                    // prevBlank stays false: the block is still open, so a
                    // following line must not re-trigger the blank-line-gated
                    // scene-heading/transition/cue checks mid-block.
                    prevBlank = false
                    prevElement = .dialogue
                    continue
                }
                lines.append(FountainLine(
                    range: enclosingRange,
                    element: .action,
                    content: "",
                    isForced: false,
                    sourceCase: .neutral,
                    isHeldBlank: record.contentRange.length > 0))
                prevBlank = true
                prevElement = .action
                prevWasDualSecond = false
                continue
            }

            // Boneyard open on this line — single-line if "*/" appears,
            // otherwise enter .boneyard state. firstUnit gate: `/` (0x2F) or
            // non-ASCII (0 → must check).
            if (record.firstUnit == 0x2F || record.firstUnit == 0),
               trimmed.hasPrefix("/*") {
                let closesOnLine = trimmed.dropFirst(2).contains("*/")
                if !closesOnLine { blockState = .boneyard }
                lines.append(FountainLine(
                    range: enclosingRange,
                    element: .boneyard,
                    content: trimmed,
                    isForced: false,
                    sourceCase: Self.sourceCase(of: trimmed)))
                prevBlank = false
                prevElement = .boneyard
                prevWasDualSecond = false
                continue
            }

            // Block note open: line starts with [[ and either lacks ]] (multi-
            // line) or is entirely [[...]] (single-line block note). firstUnit
            // gate: `[` (0x5B) or non-ASCII (0 → must check).
            if (record.firstUnit == 0x5B || record.firstUnit == 0),
               trimmed.hasPrefix("[[") {
                let closesOnLine = trimmed.contains("]]")
                if !closesOnLine { blockState = .noteBlock }
                lines.append(FountainLine(
                    range: enclosingRange,
                    element: .note,
                    content: trimmed,
                    isForced: false,
                    sourceCase: Self.sourceCase(of: trimmed)))
                prevBlank = false
                prevElement = .note
                prevWasDualSecond = false
                continue
            }

            let classified = Self.classify(
                line: trimmed,
                prevBlank: prevBlank,
                prevElement: prevElement,
                firstUnit: record.firstUnit)

            // Inline span pass: locate notes, bold, italic, and underline spans
            // within the line, recorded relative to the enclosing line range.
            // FACET: gate on code units — only lines containing `*`, `_`, `[` or
            // `\` can carry inline markup (emphasis, underline, [[note]], escape).
            // The overwhelming majority of lines have none, so this skips the
            // NSString materialization + InlineEmphasisScanner + scanNotes +
            // regex entirely. Identical output to always-call by construction
            // (the scanners emit nothing when their trigger chars are absent),
            // pinned by the differential corpus' emphasis/note cases.
            var inlineSpans: [FountainInlineSpan]
            // Before the content, in UTF-16: the space it is set in by, then its
            // mark. Counted only where a span may need it.
            var contentOffset = 0
            var holdsStart = false
            if record.hasMarkup {
                holdsStart = Self.holdsItsStart(trimmed)
                // Materialize the raw (untrimmed) line only here — the scanners
                // need positions relative to the full content range.
                let raw = nsText.substring(with: record.contentRange)
                let setIn = record.isASCII
                    ? record.trimmedRange.location - enclosingRange.location : Self.leadingSpace(raw)
                contentOffset = setIn + classified.start + (holdsStart ? 1 : 0)
                inlineSpans = Self.inlineSpans(
                    in: classified.element,
                    lineRange: enclosingRange,
                    rawLine: raw,
                    heldStart: holdsStart ? setIn : nil)
            } else {
                inlineSpans = []
            }

            // Compute isDualSecond for this line.
            var lineIsDualSecond = false
            var emittedContent = classified.content
            if holdsStart { emittedContent.removeFirst() }

            if classified.element == .character {
                // Detect trailing ^ on the cue, strip it from content.
                let (strippedCue, isDual) = Self.extractDualMarker(from: emittedContent)
                if isDual {
                    lineIsDualSecond = true
                    if record.hasMarkup { contentOffset += Self.leadingSpace(emittedContent) }
                    emittedContent = strippedCue
                }
            } else if classified.element == .dialogue || classified.element == .parenthetical {
                // Inherit from the preceding line's dual-second state.
                lineIsDualSecond = prevWasDualSecond
            }

            // Scene number: a scene heading may end with a `#<id>#` bracket.
            // Lift the id into `sceneNumber`, strip it (and preceding spaces)
            // from the content, and emit a `.sceneNumber` span over the marker
            // (document-relative) so both surfaces fade it in place.
            var sceneNumber: String? = nil
            var sceneNumberSpan: FountainInlineSpan? = nil
            if classified.element == .sceneHeading,
               let extracted = Self.extractSceneNumber(from: emittedContent) {
                emittedContent = extracted.content
                sceneNumber = extracted.number
                let rawContent = nsText.substring(with: record.contentRange) as NSString
                let markerRange = rawContent.range(of: extracted.marker, options: .backwards)
                if markerRange.location != NSNotFound {
                    sceneNumberSpan = FountainInlineSpan(
                        range: NSRange(
                            location: record.contentRange.location + markerRange.location,
                            length: markerRange.length),
                        kind: .sceneNumber)
                }
            }

            if record.hasMarkup, Self.holdsItsEnd(emittedContent, of: classified) {
                emittedContent.removeLast()
                inlineSpans.append(FountainInlineSpan(
                    range: NSRange(location: enclosingRange.location + contentOffset + emittedContent.utf16.count, length: 1),
                    kind: .escape))
            }

            lines.append(FountainLine(
                range: enclosingRange,
                element: classified.element,
                content: emittedContent,
                isForced: classified.isForced,
                sourceCase: Self.sourceCase(of: emittedContent),
                isDualSecond: lineIsDualSecond,
                inlineSpans: sceneNumberSpan.map { inlineSpans + [$0] } ?? inlineSpans,
                contentOffset: inlineSpans.isEmpty ? 0 : contentOffset,
                sceneNumber: sceneNumber))
            prevBlank = false
            prevElement = classified.element
            prevWasDualSecond = lineIsDualSecond
        }

        // Trailing empty line: if the source text ends with "\n", emit a
        // zero-length FountainLine at the end so that a cursor at the very
        // end of the document lands on its own line rather than on the
        // previous line's range.
        if nsText.length > 0 && nsText.character(at: nsText.length - 1) == UInt16(("\n" as UnicodeScalar).value) {
            lines.append(FountainLine(
                range: NSRange(location: nsText.length, length: 0),
                element: .action,
                content: "",
                isForced: false,
                sourceCase: .neutral,
                inlineSpans: []))
        }

        return FountainScript(lines: lines, titlePage: titlePage)
    }

    // MARK: - Classification

    private struct Classified {
        let element: ScreenplayElement
        let content: String
        let isForced: Bool
        /// Where `content` starts in the line, in UTF-16.
        var start = 0
    }

    // MARK: - Marks held as text

    /// Whether `line` starts with a backslash before a mark that would otherwise
    /// say what the line is: `\.38 calibre`. The backslash holds the mark as
    /// text and does not print, as `\*`'s does not. It is asked only of a line
    /// already read, so no line is of another type for it.
    ///
    /// Before anything else a backslash is a character like any other.
    public static func holdsItsStart(_ line: String) -> Bool {
        guard line.first == "\\" else { return false }
        let rest = String(line.dropFirst())
        if rest.hasPrefix("[[") || rest.hasPrefix("/*") { return true }
        let alone = classify(line: rest, prevBlank: false, prevElement: .action, firstUnit: 0)
        return alone.isForced || alone.element == .pageBreak
    }

    /// Whether `content` ends with a backslash after what would otherwise be
    /// read as its end mark: a scene number, a second speaker's `^`, or the `<`
    /// of centred text.
    private static func holdsItsEnd(_ content: String, of line: Classified) -> Bool {
        guard content.last == "\\" else { return false }
        switch line.element {
        case .sceneHeading: return extractSceneNumber(from: String(content.dropLast())) != nil
        case .character: return content.dropLast().last == "^"
        case .transition: return line.isForced && content.dropLast().last == "<"
        case .action, .dialogue, .parenthetical, .centered, .lyric, .section, .synopsis, .pageBreak, .boneyard, .note, .titlePage:
            return false
        }
    }

    /// How much of `text` a trim takes from its start, in UTF-16.
    private static func leadingSpace(_ text: some StringProtocol) -> Int {
        text.unicodeScalars.prefix { CharacterSet.whitespaces.contains($0) }.reduce(0) { $0 + UTF16.width($1) }
    }

    /// Forced-marker first-character set, as ASCII code units:
    /// `=`(0x3D) page-break/synopsis, `#`(0x23) section, `.`(0x2E) forced
    /// scene, `!`(0x21) forced action, `>`(0x3E) centered/transition,
    /// `~`(0x7E) lyric, `@`(0x40) forced character. When the line's first
    /// non-whitespace code unit is ASCII and NOT in this set, the entire
    /// forced-marker dispatch is skipped — the line is action/scene/cue/
    /// dialogue, decided by the context-sensitive checks below.
    @inline(__always)
    private static func firstUnitMayBeForced(_ u: UInt16) -> Bool {
        // u == 0 means "non-ASCII / unknown" → must check everything.
        if u == 0 { return true }
        switch u {
        case 0x3D, 0x23, 0x2E, 0x21, 0x3E, 0x7E, 0x40: return true
        default: return false
        }
    }

    private static func classify(
        line: String,
        prevBlank: Bool,
        prevElement: ScreenplayElement,
        firstUnit: UInt16
    ) -> Classified {
        // FACET: skip every forced-marker check when the first ASCII code unit
        // rules them all out (the common action/dialogue case). Non-ASCII lines
        // (firstUnit == 0) fall through to the full check set unchanged.
        guard Self.firstUnitMayBeForced(firstUnit) else {
            return Self.classifyContextual(
                line: line, prevBlank: prevBlank, prevElement: prevElement)
        }

        // Page break: three or more = with no other content.
        if Self.isPageBreak(line) {
            return Classified(
                element: .pageBreak,
                content: line,
                isForced: false)
        }

        // Sections: 1 to 6 leading '#' followed by space then content.
        if let section = Self.parseSection(line) {
            return Classified(
                element: .section(level: section.level),
                content: section.content,
                isForced: true,
                start: section.level + 1)
        }

        // Synopsis: leading '=' followed by space then content (and not a
        // page break — already handled above).
        if line.hasPrefix("= ") {
            return Classified(
                element: .synopsis,
                content: String(line.dropFirst(2)),
                isForced: true,
                start: 2)
        }

        // Forced scene heading: leading "." but not "..".
        if line.hasPrefix(".") && !line.hasPrefix("..") {
            let stripped = String(line.dropFirst())
            return Classified(
                element: .sceneHeading,
                content: stripped,
                isForced: true,
                start: 1)
        }

        // Forced action bang.
        if line.hasPrefix("!") {
            return Classified(
                element: .action,
                content: String(line.dropFirst()),
                isForced: true,
                start: 1)
        }

        // Centered: line wrapped in >...<. Recognize before forced-transition
        // (which is bare leading >) so >X< doesn't get classified as a
        // transition with content "X<".
        if line.hasPrefix(">") && line.hasSuffix("<") && line.count >= 2 {
            let inner = line.dropFirst().dropLast()
                .trimmingCharacters(in: .whitespaces)
            return Classified(
                element: .centered,
                content: inner,
                isForced: true,
                start: 1 + leadingSpace(line.dropFirst().dropLast()))
        }

        // Forced transition: leading >.
        if line.hasPrefix(">") {
            let stripped = String(line.dropFirst())
                .trimmingCharacters(in: .whitespaces)
            return Classified(
                element: .transition,
                content: stripped,
                isForced: true,
                start: 1 + leadingSpace(line.dropFirst()))
        }

        // Lyric: leading ~.
        if line.hasPrefix("~") {
            return Classified(
                element: .lyric,
                content: String(line.dropFirst()),
                isForced: true,
                start: 1)
        }

        // Forced character.
        if line.hasPrefix("@") {
            return Classified(
                element: .character,
                content: String(line.dropFirst()),
                isForced: true,
                start: 1)
        }

        return Self.classifyContextual(
            line: line, prevBlank: prevBlank, prevElement: prevElement)
    }

    /// The non-forced (context-sensitive) classification tail: scene heading /
    /// contextual transition / cue / dialogue / parenthetical / action. Reached
    /// either when no forced marker matched, OR directly (forced-marker block
    /// skipped) when the first code unit cannot be a forced marker.
    private static func classifyContextual(
        line: String,
        prevBlank: Bool,
        prevElement: ScreenplayElement
    ) -> Classified {
        // Context-sensitive scene heading: starts with a dot-less stem —
        // INT, EXT, EST, INT/EXT, EXT/INT, I/E, case-insensitive — followed by
        // `.` or a space, and has a blank line above. (See isSceneHeadingPrefix
        // for the exact delimiter rule.)
        if prevBlank && Self.isSceneHeadingPrefix(line) {
            return Classified(
                element: .sceneHeading,
                content: line,
                isForced: false)
        }

        // Context-sensitive transition: ALL-CAPS line ending in "TO:" with
        // a blank line above.
        if prevBlank && Self.isContextualTransition(line) {
            return Classified(
                element: .transition,
                content: line,
                isForced: false)
        }

        // Character: ALL-CAPS letters with a blank line above. Deliberately
        // NOT gated on what follows — a live-editing choice, so a cue
        // classifies as you type it rather than waiting on the next
        // (not-yet-typed) line. See test_allCapsLine_alone_classifiesAsCharacter.
        // Consequence: an isolated ALL-CAPS action beat right after a blank
        // line reads as a character cue too (documented in fountain-syntax.md).
        if prevBlank && Self.isAllCapsCueCandidate(line) {
            return Classified(
                element: .character,
                content: line,
                isForced: false)
        }

        // Inside a dialogue block: parenthetical or continued dialogue.
        if prevElement == .character || prevElement == .parenthetical || prevElement == .dialogue {
            if line.hasPrefix("(") && line.hasSuffix(")") {
                return Classified(
                    element: .parenthetical,
                    content: line,
                    isForced: false)
            }
            return Classified(
                element: .dialogue,
                content: line,
                isForced: false)
        }

        return Classified(
            element: .action,
            content: line,
            isForced: false)
    }

    /// Returns (cue, isDualSecond) — strips a single trailing `^` (and any
    /// spaces immediately before it) when present. The Fountain dual-dialogue
    /// marker is the LAST `^` on the cue line; double-caret `^^` is treated
    /// as one marker + a literal `^` left in the content.
    private static func extractDualMarker(from line: String) -> (cue: String, isDualSecond: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("^") else { return (line, false) }
        // Strip exactly one trailing ^ and any whitespace immediately before it.
        var stripped = String(trimmed.dropLast())
        while stripped.last == " " || stripped.last == "\t" {
            stripped = String(stripped.dropLast())
        }
        return (stripped, true)
    }

    private static func isAllCapsCueCandidate(_ line: String) -> Bool {
        var hasLetter = false
        for ch in line {
            if ch.isLetter {
                hasLetter = true
                if ch.isLowercase { return false }
            }
        }
        return hasLetter
    }

    /// True if every scalar in `line` is ASCII (< 0x80). A non-ASCII line can
    /// change LENGTH or fold unexpectedly under `uppercased()` (e.g. ß→SS,
    /// dotless ı→I), so the ASCII fast paths below MUST defer to the original
    /// `uppercased()` logic for it.
    @inline(__always)
    private static func isPureASCII(_ line: String) -> Bool {
        for b in line.utf8 where b >= 0x80 { return false }
        return true
    }

    private static func isContextualTransition(_ line: String) -> Bool {
        // FACET: case-insensitive "TO:" suffix check without allocating a full
        // uppercased copy — only the last 3 scalars matter — but ONLY for pure-
        // ASCII lines. Non-ASCII lines keep the exact `uppercased().hasSuffix`
        // path so locale-independent Unicode folding is preserved.
        if Self.isPureASCII(line) {
            guard Self.hasCaseInsensitiveASCIISuffix(line, "TO:") else { return false }
        } else {
            guard line.uppercased().hasSuffix("TO:") else { return false }
        }
        return Self.isAllCapsCueCandidate(line)
    }

    /// Dot-less scene-heading stems (Fountain spec). A slugline starts with one
    /// of these followed by `.` (as before) OR a space. `INT/EXT` and `EXT/INT`
    /// are listed as their own stems so the `/`-joined forms match directly.
    private static let sceneHeadingStems = [
        "INT/EXT", "EXT/INT", "INT", "EXT", "EST", "I/E"
    ]

    private static func isSceneHeadingPrefix(_ line: String) -> Bool {
        // FACET: case-insensitive stem match without allocating `uppercased()`
        // of the whole line — but ONLY for pure-ASCII lines. Non-ASCII lines
        // fall back to an `uppercased()`-then-plain-prefix comparison.
        if Self.isPureASCII(line) {
            let scalars = line.unicodeScalars
            for stem in sceneHeadingStems {
                if let end = Self.caseInsensitiveASCIIPrefixEnd(line, stem),
                   Self.sceneStemDelimiterOK(scalars, after: end) {
                    return true
                }
            }
            return false
        }
        let upper = line.uppercased()
        let scalars = upper.unicodeScalars
        for stem in sceneHeadingStems {
            let su = stem.unicodeScalars
            guard scalars.starts(with: su) else { continue }
            let end = scalars.index(scalars.startIndex, offsetBy: su.count)
            if Self.sceneStemDelimiterOK(scalars, after: end) { return true }
        }
        return false
    }

    /// Given `scalars` and the index just past a matched scene-heading stem,
    /// decide whether the delimiter makes this a scene heading:
    /// - Nothing after the stem (bare `INT`) → not a heading.
    /// - `.` → heading, provided the dot is itself followed by a space or the
    ///   end of the line (preserves the historical `INT.`-heading /
    ///   `INT.HOUSE`-action behavior).
    /// - space → heading, provided at least one more non-whitespace character
    ///   follows somewhere on the line (`INT ` alone is not a heading).
    /// - anything else (a longer word like `INTERIOR`) → not a heading.
    private static func sceneStemDelimiterOK(
        _ scalars: String.UnicodeScalarView,
        after stemEnd: String.UnicodeScalarView.Index
    ) -> Bool {
        guard stemEnd != scalars.endIndex else { return false }
        let delim = scalars[stemEnd]
        if delim == "." {
            let afterDot = scalars.index(after: stemEnd)
            return afterDot == scalars.endIndex || scalars[afterDot] == " "
        }
        if delim == " " {
            var i = scalars.index(after: stemEnd)
            while i != scalars.endIndex {
                let c = scalars[i]
                if c != " " && c != "\t" { return true }
                i = scalars.index(after: i)
            }
            return false
        }
        return false
    }

    /// If `line` begins with `prefix` compared case-insensitively over ASCII,
    /// returns the scalar index just past the matched prefix; otherwise nil.
    /// `prefix` MUST be pure ASCII (the scene-heading stems are).
    private static func caseInsensitiveASCIIPrefixEnd(
        _ line: String, _ prefix: String
    ) -> String.UnicodeScalarView.Index? {
        let lu = line.unicodeScalars
        let pu = prefix.unicodeScalars
        var li = lu.startIndex
        var pi = pu.startIndex
        while pi != pu.endIndex {
            guard li != lu.endIndex else { return nil }
            let a = lu[li].value
            let b = pu[pi].value
            // ASCII-fold both to upper.
            let af = (a >= 0x61 && a <= 0x7A) ? a - 0x20 : a
            let bf = (b >= 0x61 && b <= 0x7A) ? b - 0x20 : b
            if af != bf { return nil }
            li = lu.index(after: li)
            pi = pu.index(after: pi)
        }
        return li
    }

    /// True if `line` ends with `suffix` compared case-insensitively over
    /// ASCII. `suffix` MUST be pure ASCII.
    private static func hasCaseInsensitiveASCIISuffix(
        _ line: String, _ suffix: String
    ) -> Bool {
        let lu = line.unicodeScalars
        let su = suffix.unicodeScalars
        var li = lu.endIndex
        var si = su.endIndex
        while si != su.startIndex {
            guard li != lu.startIndex else { return false }
            li = lu.index(before: li)
            si = su.index(before: si)
            let a = lu[li].value
            let b = su[si].value
            let af = (a >= 0x61 && a <= 0x7A) ? a - 0x20 : a
            let bf = (b >= 0x61 && b <= 0x7A) ? b - 0x20 : b
            if af != bf { return false }
        }
        return true
    }

    private static func isPageBreak(_ line: String) -> Bool {
        guard line.count >= 3 else { return false }
        return line.allSatisfy { $0 == "=" }
    }

    /// True for a scene-number id scalar: `[0-9A-Za-z.-]`.
    @inline(__always)
    private static func isSceneNumberIDChar(_ s: Unicode.Scalar) -> Bool {
        let v = s.value
        return (v >= 0x30 && v <= 0x39)   // 0-9
            || (v >= 0x41 && v <= 0x5A)   // A-Z
            || (v >= 0x61 && v <= 0x7A)   // a-z
            || v == 0x2E                  // .
            || v == 0x2D                  // -
    }

    /// If `content` ends with a Fountain scene-number bracket `#<id>#`
    /// (id = 1+ chars of `[0-9A-Za-z.-]`), return the id, the full marker
    /// substring (both `#` inclusive), and `content` with the marker and any
    /// spaces/tabs immediately preceding it removed. Returns nil otherwise.
    /// `content` is expected already trailing-trimmed (the classified content),
    /// so a trailing `#` is the closing bracket, not stray whitespace.
    static func extractSceneNumber(from content: String)
        -> (content: String, number: String, marker: String)? {
        let scalars = content.unicodeScalars
        guard scalars.last == "#" else { return nil }
        let closeIndex = scalars.index(before: scalars.endIndex)   // closing '#'
        var i = closeIndex
        var idCount = 0
        while i > scalars.startIndex {
            let prev = scalars.index(before: i)
            let s = scalars[prev]
            if s == "#" {
                guard idCount >= 1 else { return nil }   // "##" — empty bracket
                let openIndex = prev
                let number = String(scalars[scalars.index(after: openIndex)..<closeIndex])
                let marker = String(scalars[openIndex...closeIndex])
                // Strip the marker and any spaces/tabs immediately before it.
                var stripEnd = openIndex
                while stripEnd > scalars.startIndex {
                    let b = scalars.index(before: stripEnd)
                    if scalars[b] == " " || scalars[b] == "\t" { stripEnd = b } else { break }
                }
                let stripped = String(scalars[scalars.startIndex..<stripEnd])
                return (stripped, number, marker)
            }
            if Self.isSceneNumberIDChar(s) {
                idCount += 1
                i = prev
            } else {
                return nil   // non-id char (e.g. a space) breaks the bracket
            }
        }
        return nil
    }

    private static func parseSection(_ line: String) -> (level: Int, content: String)? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 } else { break }
            if level > 6 { return nil }   // 7+ # is action
        }
        guard level >= 1, level <= 6 else { return nil }
        let after = line.dropFirst(level)
        guard after.first == " " else { return nil }
        let content = String(after.dropFirst())
        return (level, content)
    }

    static func sourceCase(of text: String) -> SourceCase {
        // FACET: ASCII fast path on UTF-8 bytes. The moment any non-ASCII byte
        // appears we restart on the Character loop so Unicode letters/casing
        // keep EXACT Foundation semantics (e.g. "É" is an uppercase letter,
        // CJK/emoji are non-letters). Pure-ASCII lines — the overwhelming
        // majority of screenplay text — never touch grapheme iteration.
        var hasUpper = false
        var hasLower = false
        var hasLetter = false
        for byte in text.utf8 {
            if byte >= 0x80 {
                // Non-ASCII: defer the WHOLE line to the grapheme path.
                return sourceCaseUnicode(of: text)
            }
            if byte >= 0x41 && byte <= 0x5A {        // A–Z
                hasLetter = true; hasUpper = true
            } else if byte >= 0x61 && byte <= 0x7A { // a–z
                hasLetter = true; hasLower = true
            }
        }
        if !hasLetter { return .neutral }
        if hasUpper && hasLower { return .mixed }
        if hasUpper { return .upper }
        return .lower
    }

    /// Foundation-semantics casing classification for lines containing any
    /// non-ASCII scalar. Identical to the pre-rewrite `sourceCase` body.
    private static func sourceCaseUnicode(of text: String) -> SourceCase {
        var hasUpper = false
        var hasLower = false
        var hasLetter = false
        for ch in text {
            if ch.isLetter {
                hasLetter = true
                if ch.isUppercase { hasUpper = true }
                if ch.isLowercase { hasLower = true }
            }
        }
        if !hasLetter { return .neutral }
        if hasUpper && hasLower { return .mixed }
        if hasUpper { return .upper }
        return .lower
    }

    /// Returns inline spans (notes, asterisk emphasis (via
    /// InlineEmphasisScanner), underline, and escapes) detected within a single
    /// line. `heldStart` is where in it a backslash holds its first mark.
    private static func inlineSpans(
        in element: ScreenplayElement,
        lineRange: NSRange,
        rawLine: String,
        heldStart: Int?
    ) -> [FountainInlineSpan] {
        var result: [FountainInlineSpan] = []
        let raw = rawLine as NSString

        // 1. Inline notes, but not brackets that are held.
        var notesFrom = 0
        if let heldStart {
            result.append(FountainInlineSpan(
                range: NSRange(location: lineRange.location + heldStart, length: 1), kind: .escape))
            if raw.range(of: "[[", options: .anchored,
                         range: NSRange(location: heldStart + 1, length: raw.length - heldStart - 1)).length > 0 {
                notesFrom = heldStart + 3
            }
        }
        result.append(contentsOf: scanNotes(in: raw, from: notesFrom, lineRange: lineRange))

        // 2. Asterisk emphasis (*, **, ***, nesting) via the shared scanner.
        let scan = InlineEmphasisScanner.scan(raw)
        for run in scan.runs {
            result.append(FountainInlineSpan(
                range: NSRange(location: lineRange.location + run.range.location,
                               length: run.range.length),
                kind: .emphasis(run.traits)))
        }
        for marker in scan.markers {
            result.append(FountainInlineSpan(
                range: NSRange(location: lineRange.location + marker.location,
                               length: marker.length),
                kind: .emphasisMarker))
        }

        // 3. The backslashes that do not print. Publish prints a heading, a name
        // and a transition letter for letter, theirs with the rest.
        switch element {
        case .sceneHeading, .character, .transition: break
        case .action, .dialogue, .parenthetical, .centered, .lyric, .section, .synopsis, .pageBreak, .boneyard, .note, .titlePage:
            for escape in scan.escapes where escape.location != heldStart {
                result.append(FountainInlineSpan(
                    range: NSRange(location: lineRange.location + escape.location, length: 1), kind: .escape))
            }
        }

        // 4. Underline _text_, but not from or to an escaped underscore. A line
        // with fewer than two underscores cannot contain a `_…_` span —
        // skip the NSRegularExpression entirely (it runs per line otherwise). Cheap byte count over UTF-8 (`_` is ASCII 0x5F).
        var underscoreCount = 0
        for b in rawLine.utf8 where b == 0x5F {
            underscoreCount += 1
            if underscoreCount >= 2 { break }
        }
        if underscoreCount >= 2 {
            var open = raw
            if !scan.escapes.isEmpty {
                let masked = NSMutableString(string: raw)
                for escape in scan.escapes {
                    masked.replaceCharacters(in: NSRange(location: escape.location + 1, length: 1), with: "x")
                }
                open = masked
            }
            result.append(contentsOf: scanRegex(
                pattern: #"_([^_\n]+)_"#,
                in: open, lineRange: lineRange, kind: .underline))
        }

        return result
    }

    private static func scanNotes(
        in raw: NSString, from start: Int, lineRange: NSRange
    ) -> [FountainInlineSpan] {
        // We scan over the raw line (which retains leading whitespace and
        // any trailing whitespace before newline) so positions are correct
        // relative to lineRange.location.
        var result: [FountainInlineSpan] = []
        let rawLength = raw.length
        var search = NSRange(location: start, length: rawLength - start)

        while search.length > 0 {
            let openRange = raw.range(of: "[[", options: [], range: search)
            guard openRange.location != NSNotFound else { break }
            let afterOpen = NSRange(
                location: openRange.location + 2,
                length: rawLength - (openRange.location + 2))
            let closeRange = raw.range(of: "]]", options: [], range: afterOpen)
            guard closeRange.location != NSNotFound else { break }
            let spanStart = lineRange.location + openRange.location
            let spanLength = (closeRange.location + 2) - openRange.location
            result.append(FountainInlineSpan(
                range: NSRange(location: spanStart, length: spanLength),
                kind: .note))
            let nextStart = closeRange.location + 2
            search = NSRange(
                location: nextStart,
                length: rawLength - nextStart)
        }
        return result
    }

    private static func scanRegex(
        pattern: String,
        in raw: NSString,
        lineRange: NSRange,
        kind: FountainInlineSpan.Kind
    ) -> [FountainInlineSpan] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        var result: [FountainInlineSpan] = []
        let fullRange = NSRange(location: 0, length: raw.length)
        regex.enumerateMatches(in: raw as String, options: [],
                               range: fullRange) { match, _, _ in
            guard let match else { return }
            let outer = match.range
            let spanStart = lineRange.location + outer.location
            result.append(FountainInlineSpan(
                range: NSRange(location: spanStart, length: outer.length),
                kind: kind))
        }
        return result
    }

    // MARK: - Title Page Pre-pass

    private static let titlePageKeyMap: [String: String] = [
        "title": "Title",
        "credit": "Credit",
        "author": "Author",
        "authors": "Author",
        "source": "Source",
        "notes": "Notes",
        "draft date": "Draft date",
        "contact": "Contact",
        "copyright": "Copyright",
    ]

    private static func canonicalTitlePageKey(_ raw: String) -> String? {
        let lower = raw.lowercased()
        return titlePageKeyMap[lower]
    }

    /// Parse the title page block at the document head, if present.
    /// Returns (fields, endByteOffset). endByteOffset is the offset where
    /// the body begins (after the title page block + closing blank line).
    /// If no title page is present, returns (nil, 0).
    private static func parseTitlePage(
        nsText: NSString,
        fullRange: NSRange
    ) -> (fields: [TitlePageField]?, endOffset: Int) {
        // Find the first non-empty line; check if it matches Key: Value with
        // a recognized key. If not, no title page.
        var firstNonEmpty: NSRange?
        nsText.enumerateSubstrings(in: fullRange, options: .byLines) {
            sub, _, enclosing, stop in
            guard let s = sub else { return }
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                firstNonEmpty = enclosing
                stop.pointee = true
            }
        }
        guard let firstLineRange = firstNonEmpty else {
            return (nil, 0)
        }
        let firstLineText = nsText.substring(with: firstLineRange)
            .trimmingCharacters(in: .whitespaces)
        guard let firstKey = parseKey(firstLineText),
              canonicalTitlePageKey(firstKey) != nil else {
            // First line doesn't match recognized title page key.
            return (nil, 0)
        }

        // Walk lines from the start, accumulating title page fields until
        // the close condition.
        var fields: [TitlePageField] = []
        var currentKey: String?
        var currentValue: [String] = []
        var currentRange: NSRange = NSRange(location: 0, length: 0)
        var endOffset = 0

        nsText.enumerateSubstrings(in: fullRange, options: .byLines) {
            sub, _, enclosing, stop in
            guard let s = sub else { return }
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            let leadingWhitespaceCount = s.prefix { $0 == " " || $0 == "\t" }.count
            let isIndentedContinuation = leadingWhitespaceCount >= 3
                || (s.hasPrefix("\t"))

            // Close on blank line.
            if trimmed.isEmpty {
                Self.flushField(currentKey: &currentKey,
                                currentValue: &currentValue,
                                currentRange: &currentRange,
                                fields: &fields)
                endOffset = NSMaxRange(enclosing)
                stop.pointee = true
                return
            }

            // Try to match Key: Value (top-level key).
            if let parsedKey = parseKey(trimmed),
               !isIndentedContinuation {
                // New field. Flush current.
                Self.flushField(currentKey: &currentKey,
                                currentValue: &currentValue,
                                currentRange: &currentRange,
                                fields: &fields)
                let canonical = canonicalTitlePageKey(parsedKey) ?? parsedKey
                currentKey = canonical
                let valueStart = (trimmed as NSString).range(of: ":").location + 1
                let valueText = (trimmed as NSString).substring(from: valueStart)
                    .trimmingCharacters(in: .whitespaces)
                currentValue = valueText.isEmpty ? [] : [valueText]
                currentRange = enclosing
            } else if currentKey != nil && isIndentedContinuation {
                // Continuation of previous field.
                currentValue.append(trimmed)
                currentRange = NSRange(
                    location: currentRange.location,
                    length: NSMaxRange(enclosing) - currentRange.location)
            } else {
                // Non-key non-indented line — closes the title page.
                Self.flushField(currentKey: &currentKey,
                                currentValue: &currentValue,
                                currentRange: &currentRange,
                                fields: &fields)
                endOffset = enclosing.location
                stop.pointee = true
                return
            }
        }

        // If we reached end of document without an explicit close, flush.
        Self.flushField(currentKey: &currentKey,
                        currentValue: &currentValue,
                        currentRange: &currentRange,
                        fields: &fields)
        if endOffset == 0 {
            endOffset = fullRange.length
        }

        return (fields.isEmpty ? nil : fields, endOffset)
    }

    private static func flushField(
        currentKey: inout String?,
        currentValue: inout [String],
        currentRange: inout NSRange,
        fields: inout [TitlePageField]
    ) {
        guard let key = currentKey else { return }
        let value = currentValue.joined(separator: "\n")
        fields.append(TitlePageField(
            key: key, value: value, range: currentRange))
        currentKey = nil
        currentValue = []
        currentRange = NSRange(location: 0, length: 0)
    }

    /// Parse "Key: ..." into the key (without trimming surrounding whitespace).
    /// Returns nil if the line doesn't have a colon or has invalid key format.
    private static func parseKey(_ line: String) -> String? {
        guard let colonIndex = line.firstIndex(of: ":") else { return nil }
        let key = String(line[..<colonIndex])
            .trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty,
              !key.contains("\n") else { return nil }
        return key
    }
}
