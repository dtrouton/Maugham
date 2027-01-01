import Foundation
import MaughamCore

/// The runs of one written block as Markdown, escaped so that Maugham's own
/// readers give back what was typed. `ScriptTextWriter` takes its units and
/// writes them its own way.
///
/// What a line would read as is asked of those readers, never spelled again
/// here: the block is written, read back, and given a guard wherever something
/// was found that nobody marked. The grammar's silent escapes are only `\*`,
/// `` \` ``, `\~`, `\_` and `\\`. Elsewhere a guard is the Markdown
/// backslash, which Maugham shows, or, for a typed list marker, a non-breaking
/// space after it, which nobody sees. Invisible characters are not used: a
/// font without them can stop a PDF compile.
struct MarkdownInline {

    /// What the text is written into.
    enum Shape: Equatable {
        case paragraph, quote
        case heading(level: Int)
        case item(indent: Int, marker: String)
        case note(label: Int)
        /// One line inside a table or an image's brackets.
        case cell, caption

        var first: String {
            switch self {
            case .paragraph, .cell, .caption: return ""
            case .quote: return "> "
            case .heading(let level): return String(repeating: "#", count: level) + " "
            case .item(let indent, let marker): return String(repeating: " ", count: indent) + marker + " "
            case .note(let label): return "[^\(label)]: "
            }
        }

        /// What each line after the first begins with.
        var rest: String {
            switch self {
            case .paragraph, .cell, .caption, .heading: return ""
            case .quote: return "> "
            case .item(let indent, let marker): return String(repeating: " ", count: indent + marker.count + 1)
            case .note: return "    "
            }
        }

        var holdsBreaks: Bool {
            switch self {
            case .paragraph, .quote, .item, .note: return true
            case .heading, .cell, .caption: return false
            }
        }

        var holdsLinks: Bool { self != .caption }
    }

    struct Unit {
        /// Nil for a footnote's mark.
        var scalar: Unicode.Scalar?
        var label = 0
        var traits: EmphasisTraits = []
        /// Into `addresses`.
        var link: Int?
        var comments: [String] = []

        var isSpace: Bool { scalar.map(MarkdownInline.isSpace) ?? false }
    }

    struct Rendered {
        var text = ""
        /// Where each comment's words are, in UTF-16, spaces at the ends left out.
        var comments: [String: Range<Int>] = [:]
    }

    var units: [Unit]
    var addresses: [String] = []

    /// `CharacterSet.whitespaces` is what both parsers trim and call blank.
    static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    static func isBreak(_ scalar: Unicode.Scalar) -> Bool { CharacterSet.newlines.contains(scalar) }

    // MARK: - Runs to units

    /// The scalars shown once `accepting` is accepted, with every line break
    /// made `\n`, and the one look the format
    /// has no mark for given up: underline made italic, or, for a script,
    /// strikethrough made plain.
    ///
    /// A non-breaking space stays one. A narrow one (U+202F) is made the usual
    /// width, for the font a book is set in by default has none, and the space
    /// would be gone from the page. In a script both are ordinary: Fountain reads
    /// `INT.` as a heading only before such a space.
    init(
        _ runs: [ImportedRun], accepting: Set<String>, labels: [String: Int], forScript: Bool = false, losses: inout ImportLosses
    ) {
        units = []
        // A comment is on the original's words; what a change makes needs none.
        let isOriginal = accepting.isEmpty
        var givingUp = false
        for run in runs {
            guard run.isShown(accepting: accepting) else {
                if run.footnote != nil { losses.add(.footnotes) }
                continue
            }
            if !run.text.isEmpty {
                let givesUp = forScript ? run.traits.contains(.strikethrough) : run.underlined
                if givesUp, !givingUp { losses.add(forScript ? .formatting : .underline) }
                givingUp = givesUp
            }
            if let note = run.footnote {
                guard let label = labels[note] else { losses.add(.footnotes); continue }
                units.append(Unit(scalar: nil, label: label, comments: isOriginal ? run.comments : []))
            }
            var link: Int?
            if let address = run.link.map(Self.encoded), !address.isEmpty {
                if let last = addresses.last, last == address, units.last?.link == addresses.count - 1 {
                    link = addresses.count - 1
                } else {
                    addresses.append(address)
                    link = addresses.count - 1
                }
            }
            var traits = run.traits
            if forScript { traits.remove(.strikethrough) }
            if run.underlined { traits.insert(forScript ? .underline : .italic) }
            var afterReturn = false
            for scalar in run.text.unicodeScalars {
                defer { afterReturn = scalar == "\r" }
                if scalar == "\n", afterReturn { continue }
                var kept: Unicode.Scalar = Self.isBreak(scalar) ? "\n" : scalar
                if scalar == "\u{202F}" || (forScript && scalar == "\u{A0}") {
                    kept = forScript ? " " : "\u{A0}"
                    losses.add(.heldSpaces)
                }
                units.append(Unit(scalar: kept, traits: traits, link: link, comments: isOriginal ? run.comments : []))
            }
        }
    }

    init(units: [Unit], addresses: [String]) {
        self.units = units
        self.addresses = addresses
    }

    /// `address` with nothing in it that would end the link or be read as a mark.
    private static func encoded(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var out = ""
        for scalar in trimmed.unicodeScalars {
            if isSpace(scalar) || "()[]<>*`\\|~".unicodeScalars.contains(scalar) {
                for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return ManuscriptInlineScanner.scan(out).isEmpty ? out : out.replacingOccurrences(of: "@", with: "%40")
    }

    // MARK: - Cutting a paragraph at its own breaks

    enum Piece { case text(MarkdownInline), sceneBreak(MarkdownInline) }

    /// The paragraphs this one is written as: cut at each blank line, and at
    /// each line holding only dashes, asterisks or hashes, which is a scene break.
    func pieces() -> [Piece] {
        var out: [Piece] = []
        var open: [Unit] = []
        func close() {
            let trimmed = Self.trimmed(open)
            if !trimmed.isEmpty { out.append(.text(MarkdownInline(units: trimmed, addresses: addresses))) }
            open = []
        }
        for line in units.split(separator: "\n", omittingEmptySubsequences: false, on: \.scalar) {
            let marks = line.filter { !$0.isSpace }
            if marks.isEmpty {
                close()
            } else if marks.allSatisfy({ $0.scalar.map(Self.sceneBreakMarks.contains) ?? false }) {
                close()
                out.append(.sceneBreak(MarkdownInline(units: marks, addresses: [])))
            } else {
                if !open.isEmpty { open.append(Unit(scalar: "\n")) }
                open.append(contentsOf: line)
            }
        }
        close()
        return out
    }

    /// Dashes of every kind, asterisks and hashes.
    private static let sceneBreakMarks: Set<Unicode.Scalar> = [
        "-", "*", "#", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}",
    ]

    /// Without the spaces at its ends and before each break: they are the
    /// indent of a page, or nothing at all, or a hard break nobody made.
    static func trimmed(_ units: [Unit]) -> [Unit] {
        var out: [Unit] = []
        for unit in units {
            if unit.scalar == "\n" { while out.last?.isSpace == true { out.removeLast() } }
            if out.isEmpty, unit.isSpace { continue }
            out.append(unit)
        }
        while out.last?.isSpace == true { out.removeLast() }
        return out
    }

    // MARK: - Writing

    /// The block as text. Empty when nothing but space is in it.
    func written(as shape: Shape, losses: inout ImportLosses) -> Rendered {
        var line = MarkdownInline(units: Self.trimmed(units), addresses: addresses)
        line.settleBreaks(shape, &losses)
        line.settleLinks(shape, &losses)
        line.settleEmphasis(&losses)
        guard !line.units.isEmpty else { return Rendered() }

        var guards: [Int: Guard] = [:]
        var out = line.emit(shape, guards)
        // Each pass adds a guard or stops; a guard can uncover another reading.
        while true {
            let found = line.unwantedReadings(in: out, shape).filter { guards[$0.key] == nil }
            if found.isEmpty { break }
            guards.merge(found) { old, _ in old }
            out = line.emit(shape, guards)
        }
        losses.add(.typedLists, count: guards.values.filter { $0 == .nonBreakingSpace }.count)
        losses.add(.typedMarks, count: out.shown)

        return Rendered(text: out.text, comments: line.commented(out.ranges))
    }

    /// Where each comment's words are, given where each unit was written.
    func commented(_ ranges: [Range<Int>]) -> [String: Range<Int>] {
        var found: [String: Range<Int>] = [:]
        // Letters under the same comments are one stretch, however many they are.
        var under: (comments: [String], range: Range<Int>)?
        func close() {
            guard let under else { return }
            for comment in under.comments {
                let old = found[comment] ?? under.range
                found[comment] = old.lowerBound..<under.range.upperBound
            }
        }
        for (i, unit) in units.enumerated() where !unit.isSpace {
            if let same = under, same.comments == unit.comments {
                under?.range = same.range.lowerBound..<ranges[i].upperBound
            } else {
                close()
                under = (unit.comments, ranges[i])
            }
        }
        close()
        return found
    }

    /// A break a shape cannot hold becomes one space, with any after it. In a list item or a note a
    /// blank line would end the block, so there two breaks are one.
    mutating func settleBreaks(_ shape: Shape, _ losses: inout ImportLosses) {
        var out: [Unit] = []
        var joining = false
        for unit in units {
            guard unit.scalar == "\n" else {
                if joining, unit.isSpace { continue }
                joining = false
                out.append(unit)
                continue
            }
            if shape.holdsBreaks {
                if out.last?.scalar != "\n" { out.append(unit) }
            } else if !joining {
                var space = unit
                space.scalar = " "
                out.append(space)
                joining = true
                losses.add(.lineBreaks)
            }
        }
        units = out
    }

    /// A link keeps the spaces at its ends outside it. One whose text cannot
    /// stand in the brackets is written as its text.
    mutating func settleLinks(_ shape: Shape, _ losses: inout ImportLosses) {
        var i = 0
        while i < units.count {
            guard let link = units[i].link else { i += 1; continue }
            var end = i
            while end < units.count, units[end].link == link { end += 1 }
            var lo = i, hi = end
            while lo < hi, units[lo].isSpace { units[lo].link = nil; lo += 1 }
            while hi > lo, units[hi - 1].isSpace { units[hi - 1].link = nil; hi -= 1 }
            i = end
            guard lo < hi else { continue }
            for k in lo..<hi where units[k].scalar == "\n" {
                units[k].scalar = " "
                losses.add(.lineBreaks)
            }
            var label = ""
            label.unicodeScalars.append(contentsOf: units[lo..<hi].compactMap(\.scalar))
            let isBare = Self.encoded(label) == addresses[link] || "mailto:" + label == addresses[link]
            let fits = shape.holdsLinks && !label.unicodeScalars.contains("]")
            if !isBare, !fits { losses.add(.links) }
            if isBare || !fits { for k in lo..<hi { units[k].link = nil } }
        }
    }

    /// Emphasis with no space at its edges: the space between two stretches of
    /// one look takes that look, any other has none. A footnote's mark follows
    /// the same rule. Where two looks touch, one run of stars would both close
    /// and open (`*a***b**`, and `*a**b***` is misread), so the shorter takes
    /// the longer's.
    mutating func settleEmphasis(_ losses: inout ImportLosses) {
        var i = 0
        while i < units.count {
            guard units[i].isSpace || units[i].scalar == nil else { i += 1; continue }
            var end = i
            while end < units.count, units[end].isSpace || units[end].scalar == nil { end += 1 }
            var traits: EmphasisTraits = []
            if i > 0, end < units.count, units[i - 1].traits == units[end].traits,
               units[(i - 1)...end].allSatisfy({ $0.link == units[end].link }) {
                traits = units[end].traits
            }
            for k in i..<end { units[k].traits = traits }
            i = end
        }

        var stretches: [Stretch] = []
        func add(_ next: Stretch) {
            var next = next
            while let last = stretches.last, last.clashes(with: next) {
                stretches.removeLast()
                if last.range.count >= next.range.count { next.traits = last.traits }
                next.range = last.range.lowerBound..<next.range.upperBound
                losses.add(.emphasis)
            }
            stretches.append(next)
        }
        var from = 0
        for k in units.indices where k + 1 == units.count
            || units[k + 1].traits != units[k].traits || units[k + 1].link != units[k].link {
            add(Stretch(range: from..<(k + 1), traits: units[k].traits, link: units[k].link))
            from = k + 1
        }
        for stretch in stretches { for k in stretch.range { units[k].traits = stretch.traits } }
    }

    private struct Stretch {
        var range: Range<Int>
        var traits: EmphasisTraits
        let link: Int?

        /// The marks of strikethrough, or a script's underline, are written
        /// outside the asterisks, so two marks of one kind meet only when both
        /// stretches have that look, or neither has.
        func clashes(with next: Stretch) -> Bool {
            let outer: EmphasisTraits = [.strikethrough, .underline]
            return link == next.link && !traits.isEmpty && !next.traits.isEmpty && traits != next.traits
                && traits.intersection(outer) == next.traits.intersection(outer)
        }
    }

    // MARK: - Emitting

    private enum Guard { case backslash, nonBreakingSpace }

    private struct Emitted {
        var text = ""
        /// Each unit's UTF-16 range, its own escape included.
        var ranges: [Range<Int>] = []
        /// The unit each UTF-16 position was written for; -1 for a mark.
        var origin: [Int] = []
        /// Characters added that a reader of the text will see.
        var shown = 0
    }

    private static let escapable: Set<Unicode.Scalar> = ["*", "~", "_", "`", "\\"]

    private func emit(_ shape: Shape, _ guards: [Int: Guard]) -> Emitted {
        var out = Emitted()
        out.ranges.reserveCapacity(units.count)
        var last: Unicode.Scalar?
        func put(_ s: String, _ unit: Int = -1) {
            out.text += s // in place; through `unicodeScalars` each one would copy the whole text
            out.origin.append(contentsOf: repeatElement(unit, count: s.utf16.count))
            last = s.unicodeScalars.last ?? last
        }
        func marks(_ traits: EmphasisTraits, opening: Bool) {
            let stars = String(repeating: "*", count: (traits.contains(.italic) ? 1 : 0) + (traits.contains(.bold) ? 2 : 0))
            let tildes = traits.contains(.strikethrough) ? "~~" : ""
            put(opening ? tildes + stars : stars + tildes)
        }
        // A `[` of ours straight after a typed `[` (or a link after `!`) would
        // read as one mark, and a backslash would undo ours.
        func keepApart(_ typed: Unicode.Scalar...) {
            if let last, typed.contains(last) { put(" "); out.shown += 1 }
        }
        let struck = units.contains { $0.traits.contains(.strikethrough) }

        put(shape.first)
        last = nil
        var traits: EmphasisTraits = []
        var link: Int?
        for (i, unit) in units.enumerated() {
            if unit.traits != traits || unit.link != link {
                marks(traits, opening: false)
                if unit.link != link {
                    if let link { put("](\(addresses[link]))") }
                    if unit.link != nil { keepApart("[", "!"); put("[") }
                }
                marks(unit.traits, opening: true)
                traits = unit.traits
                link = unit.link
            }
            guard let scalar = unit.scalar else {
                keepApart("[")
                let start = out.origin.count
                put("[^\(unit.label)]", i)
                out.ranges.append(start..<out.origin.count)
                last = nil
                continue
            }
            let start = out.origin.count
            func escape(shown: Bool) { put("\\", i); if shown { out.shown += 1 } }
            switch scalar {
            case "\n":
                put("  \n", i)
                put(shape.rest)
                last = "\n"
                out.ranges.append(start..<(start + 3))
                continue
            case " ", "\t":
                put(guards[i] == .nonBreakingSpace ? "\u{A0}" : String(scalar), i)
                out.ranges.append(start..<out.origin.count)
                continue
            case "*", "`":
                escape(shown: false)
            case "_":
                if !(isWordPart(i - 1) && isWordPart(i + 1)) { escape(shown: false) }
            case "~":
                if struck || literal(i - 1) == "~" || literal(i + 1) == "~" { escape(shown: false) }
            case "\\":
                if needsEscapingBackslash(i, guards) { escape(shown: false) }
            case "[" where last == "[" || unit.link != nil, // bare in a link's words it would open the link itself
                 "(" where last == "]",
                 "!" where last == "<" && literal(i + 1) == "-" && literal(i + 2) == "-":
                escape(shown: true)
            default:
                if guards[i] == .backslash { escape(shown: true) }
            }
            put(String(scalar), i)
            out.ranges.append(start..<out.origin.count)
        }
        marks(traits, opening: false)
        if let link { put("](\(addresses[link]))") }
        return out
    }

    private func literal(_ i: Int) -> Unicode.Scalar? { units.indices.contains(i) ? units[i].scalar : nil }

    private func isWordPart(_ i: Int) -> Bool {
        guard let scalar = literal(i) else { return false }
        return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
    }

    /// A backslash stays bare only where the next character is written as it
    /// is and could not be taken as escaped.
    private func needsEscapingBackslash(_ i: Int, _ guards: [Int: Guard]) -> Bool {
        guard let next = literal(i + 1), guards[i + 1] == nil,
              units[i + 1].traits == units[i].traits, units[i + 1].link == units[i].link else { return true }
        return Self.escapable.contains(next) || next == "\n"
    }

    // MARK: - Reading it back

    /// The units to guard, where Maugham's readers find a mark nobody made.
    private func unwantedReadings(in out: Emitted, _ shape: Shape) -> [Int: Guard] {
        var found: [Int: Guard] = [:]
        if out.text.contains("@") || out.text.contains("^") {
            // Publish reads an item's lines as one, so no line start excuses `[^1]:`.
            var text = out.text
            if case .item = shape { text = text.replacingOccurrences(of: "\n", with: " ") }
            for (_, range) in ManuscriptInlineScanner.scan(text) {
                let typed = out.origin[range.location..<NSMaxRange(range)].first {
                    $0 >= 0 && (literal($0) == "@" || literal($0) == "^")
                }
                if let typed { found[typed] = .backslash }
            }
        }
        guard shape != .cell, shape != .caption else { return found }

        let lines = out.text.components(separatedBy: "\n")
        var starts: [Int] = [], at = 0
        for line in lines { starts.append(at); at += line.utf16.count + 1 }
        var isClean = true
        for (n, line) in lines.enumerated() where !reads(line, first: n == 0, shape) {
            isClean = false
            let end = starts[n] + line.utf16.count
            let typed = out.origin[starts[n]..<end].filter { $0 >= 0 }
            if let (unit, mark) = lineGuard(line, Array(typed), first: n == 0, shape) { found[unit] = mark }
        }
        // Each line is plain alone, but a row of dashes under one makes a table.
        if isClean, lines.count > 1, out.text.contains("|"),
           MarkdownBlockParser.parse(contents(lines, shape)).contains(where: Self.isTable) {
            let row = out.origin[starts[1]..<(starts[1] + lines[1].utf16.count)]
            if let pipe = row.first(where: { $0 >= 0 && literal($0) == "|" }) { found[pipe] = .backslash }
        }
        return found
    }

    /// `lines` as the parser meets them: a quote's without its marks.
    private func contents(_ lines: [String], _ shape: Shape) -> String {
        guard shape == .quote else { return lines.joined(separator: "\n") }
        return lines.map { Self.dropping(shape.first, from: $0) }.joined(separator: "\n")
    }

    /// By scalars: a combining mark after the prefix is one `Character` with it.
    private static func dropping(_ prefix: String, from line: String) -> String {
        String(line.unicodeScalars.dropFirst(prefix.unicodeScalars.count))
    }

    private static func isTable(_ block: MarkdownBlock) -> Bool {
        if case .table = block { return true }
        return false
    }

    private static func isPlain(_ text: String, _ lineCount: Int) -> Bool {
        let blocks = ManuscriptBlocks.parse(text)
        guard blocks.count == 1, case .other(.paragraph(let lines)) = blocks[0].block else { return false }
        return lines.count == lineCount
    }

    /// Whether Maugham reads `line` as part of `shape` and nothing else.
    private func reads(_ line: String, first: Bool, _ shape: Shape) -> Bool {
        let content = Self.dropping(first ? shape.first : shape.rest, from: line)
        switch shape {
        case .cell, .caption:
            return true
        case .heading(let level):
            guard let block = ManuscriptBlocks.parse(line).first?.block,
                  case .heading(let l, let text, let label) = block else { return false }
            return l == level && text == content && label == nil
        case .item:
            guard MarkdownCheckboxScanner.match(line) == nil else { return false }
            // `- | --- |` under another item would read as a table's second row.
            if first, line.contains("|"), MarkdownBlockParser.parse("| x |\n" + line).contains(where: Self.isTable) { return false }
            let blocks = MarkdownBlockParser.parse(first ? line : "- x\n" + line)
            guard blocks.count == 1, case .list(_, let items) = blocks[0] else { return false }
            return items == (first ? [[content]] : [["x", line]])
        case .paragraph, .quote, .note:
            // Only a line that starts with one of these can read as a block.
            guard let start = content.unicodeScalars.first(where: { !Self.isSpace($0) }),
                  "#>-+[<!".unicodeScalars.contains(start) || Character(start).isNumber else { return true }
            // Always a quote, whatever space is before it.
            if start == ">" { return false }
            guard MarkdownCheckboxScanner.match(content) == nil else { return false }
            if case .note = shape {
                if first { return true }
                return ManuscriptBlocks.parse("[^1]: x\n" + line).count == 1
            }
            return Self.isPlain(first ? content : "x\n" + content, first ? 1 : 2)
        }
    }

    /// The guard that makes a line plain. `typed` are the units on it.
    private func lineGuard(_ line: String, _ typed: [Int], first: Bool, _ shape: Shape) -> (Int, Guard)? {
        guard let start = typed.first(where: { !units[$0].isSpace }) else { return nil }
        if case .heading = shape, ManuscriptAttributes.split(line).label != nil,
           let hash = typed.last(where: { literal($0) == "#" && literal($0 - 1) == "{" }) {
            return (hash, .backslash)
        }
        if units[start].scalar == nil { // our own footnote mark, then a typed colon
            return typed.first { $0 > start }.map { ($0, .backslash) }
        }
        let c = units[start].scalar!
        if c == "[", literal(start + 1) == "^" { return (start + 1, .backslash) }
        var isItsOwnMarker = true
        if case .item = shape, first { isItsOwnMarker = false }
        if isItsOwnMarker, c == "-" || c == "+" || Character(c).isNumber,
           let space = typed.first(where: { $0 > start && units[$0].isSpace && units[$0].scalar != "\n" }) {
            return (space, .nonBreakingSpace)
        }
        return (start, .backslash)
    }
}

extension EmphasisTraits {
    /// For writing a script only, where it is a mark of its own (`_x_`).
    static let underline = EmphasisTraits(rawValue: 1 << 7)
}

private extension Array {
    /// Split where `path` equals `separator`.
    func split<T: Equatable>(separator: T, omittingEmptySubsequences: Bool, on path: KeyPath<Element, T?>) -> [ArraySlice<Element>] {
        split(omittingEmptySubsequences: omittingEmptySubsequences) { $0[keyPath: path] == separator }
    }
}
