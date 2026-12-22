import Foundation
import MaughamCore

/// Turns a stretch of an `ImportedDocument` into a Fountain script. Pure, and
/// `MarkdownWriter`'s twin: the same answer, limits and options.
///
/// Lines are written as typed, with the blank lines the source had, and
/// Fountain's own rules read them. Emphasis is Fountain's. A line Fountain would
/// leave out of print is made plain action with its `!`, and told; a mark the
/// writer may have typed for Fountain (`.`, `@`, `>`, `~`) is left. What a line
/// reads as is asked of `FountainTokenizer`.
///
/// Where the file says what each line is (`ScriptLine`), it is written as that,
/// with the mark Fountain needs and nothing typed in it a mark (`ScriptLineGuard`).
/// A line Fountain has no way to say is action, and is told.
///
/// A Fountain file is written untouched. A Markdown file keeps its marks, since
/// its emphasis is Fountain's too, but nothing in it is hidden either.
enum ScriptTextWriter {

    /// The most written as one manuscript paragraph, in UTF-16, however many
    /// lines follow on without a blank: every change in a paragraph costs the
    /// whole of it. No speech is a tenth as long.
    static let longestBlock = 20_000

    static func write(
        _ document: ImportedDocument, paragraphs range: Range<Int>? = nil, options: MarkdownWriter.Options = .init(),
        tally: ScriptLineGuard.Tally? = nil
    ) -> WrittenText {
        let range = range ?? document.paragraphs.indices
        let notes = document.footnotes(shownIn: range)
        let job = Job(document: document, labels: Dictionary(uniqueKeysWithValues: notes.enumerated().map { ($1, $0 + 1) }),
                      lineGuard: ScriptLineGuard(tally: tally))
        var placer = TextPlacer(document, range, options, changeWork: changeWork)
        for group in groups(document.paragraphs, range) {
            let isFirst = placer.out.paragraphs.isEmpty
            placer.place(group.flatMap { document.paragraphs[$0].allRuns }) { accepting, losses in
                job.blocks(group, opensText: isFirst, accepting: accepting, losses: &losses)
            }
        }
        if document.paragraphs[range].contains(where: { $0.scriptLine != nil }) {
            placer.out.losses.add(.lineTypes, count: job.lineGuard.misread(placer.out, of: document))
        }
        for note in notes {
            placer.place(document.footnotes[note] ?? []) { accepting, losses in
                job.note(note, accepting: accepting, losses: &losses)
            }
        }
        return placer.finished()
    }

    static func changeWork(
        _ document: ImportedDocument, paragraphs range: Range<Int>? = nil, options: MarkdownWriter.Options = .init()
    ) -> Int {
        TextPlacer.changeWork(groups(document.paragraphs, range ?? document.paragraphs.indices), of: document, options: options)
    }

    /// The paragraphs written together: lines with no blank between them, or a
    /// speech and the name over it, with whatever is blank in it.
    private static func groups(_ paragraphs: [ImportedParagraph], _ range: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var length = 0
        func follows(_ i: Int, _ group: Range<Int>) -> Bool {
            let own = paragraphs[i], above = paragraphs[i - 1]
            switch (own.scriptLine, paragraphs[group.lowerBound].scriptLine) {
            case (let line?, let first?): return own.isBlank || (line.isUnderAName && (first.speaks || first.isUnderAName))
            case (nil, nil): return own.followsOn && !own.role.standsApart && !above.role.standsApart
            case (_?, nil), (nil, _?): return false
            }
        }
        for i in range {
            let own = TextPlacer.length(of: paragraphs[i].runs)
            if let last = out.last, follows(i, last), length + own <= longestBlock {
                out[out.count - 1] = last.lowerBound..<(i + 1)
                length += own
            } else {
                out.append(i..<(i + 1))
                length = own
            }
        }
        return out
    }

    // MARK: - Lines

    private struct Line {
        var text: String
        var comments: [String: Range<Int>] = [:]
        /// The source paragraph it is the first line of.
        var source: Int?

        mutating func write(as form: ScriptLineGuard.Form) {
            text = form.written(text)
            let moved = (form.mark + form.front).utf16.count
            comments = comments.mapValues { ($0.lowerBound + moved)..<($0.upperBound + moved) }
        }

        /// Makes it plain action.
        mutating func force() { write(as: .init(mark: "!")) }
    }

    private struct Job {
        let document: ImportedDocument
        let labels: [String: Int]
        let lineGuard: ScriptLineGuard

        func blocks(
            _ group: Range<Int>, opensText: Bool, accepting: Set<String>, losses: inout ImportLosses
        ) -> [TextPlacer.Block] {
            if document.manuscriptFormat?.isScreenplay == true { return TextPlacer.passedThrough(group, of: document) }
            if document.paragraphs[group.lowerBound].scriptLine != nil {
                return typedLines(group, opensText: opensText, accepting, &losses).map(joined)
            }
            var page = 0
            if opensText {
                var ignored = ImportLosses()
                page = Self.titlePage(lines(group, unmarked: .max, accepting, &ignored).first ?? []).lines
            }
            var blocks = lines(group, unmarked: page, accepting, &losses)
            if opensText, page == 0, Self.titlePage(blocks.first ?? []).isMisread {
                blocks[0][0].force()
                losses.add(.typedMarks)
            }
            return blocks.map(joined)
        }

        /// The lines of each block. The first `unmarked` of all are written
        /// without marks of emphasis.
        private func lines(_ group: Range<Int>, unmarked: Int, _ accepting: Set<String>, _ losses: inout ImportLosses) -> [[Line]] {
            var blocks: [[Line]] = [[]]
            for source in group {
                let paragraph = document.paragraphs[source]
                func add(_ runs: [ImportedRun], marker: String = "", losses: inout ImportLosses) -> Bool {
                    self.add(runs, marker: marker, from: source, unmarked: unmarked, accepting, to: &blocks, &losses)
                }
                switch paragraph.role {
                // Those with a type never get here (`typedLines`).
                case .body, .verbatim, .script:
                    _ = add(paragraph.runs, losses: &losses)
                case .title, .heading, .quote:
                    if add(paragraph.runs, losses: &losses) { losses.add(.formatting) }
                case .listItem(let level, let number):
                    if add(paragraph.runs, marker: number.map { "\($0). " } ?? "- ", losses: &losses), level > 0 {
                        losses.add(.nestedLists)
                    }
                case .sceneBreak:
                    blocks[blocks.count - 1].append(Line(text: "---", source: source))
                case .possibleSceneBreak:
                    break // a blank line, which is there already
                case .table(let rows):
                    losses.add(.tables)
                    for cell in rows.joined() {
                        _ = add(cell, losses: &losses)
                        blocks.append([])
                    }
                case .image:
                    losses.add(.images)
                    _ = add(paragraph.runs, losses: &losses)
                }
            }
            blocks.removeAll(where: \.isEmpty)
            return blocks
        }

        // MARK: Lines whose type is known

        /// The lines of each block. A name and the speech under it are one; any
        /// other paragraph is on its own.
        private func typedLines(
            _ group: Range<Int>, opensText: Bool, _ accepting: Set<String>, _ losses: inout ImportLosses
        ) -> [[Line]] {
            var blocks: [[Line]] = []
            /// What was written last, and whether a blank came after it.
            var last: ScriptLine?
            var isHeld = false
            for source in group {
                guard let own = document.paragraphs[source].scriptLine else { continue }
                var text = MarkdownInline(document.paragraphs[source].runs, accepting: accepting, labels: labels, forScript: true, losses: &losses)
                guard !text.units.allSatisfy(\.isSpace) else { isHeld = true; continue }
                text.settleLinks(.caption, &losses)
                let kind = written(own, length: text.units.count, inSpeech: last?.speaks == true, &losses)
                if kind == .shot { losses.add(.shots) }
                if kind.isOneLine {
                    text.units = MarkdownInline.trimmed(text.units)
                    text.settleBreaks(.caption, &losses)
                }
                var isFirst = true
                for units in text.units.split(omittingEmptySubsequences: false, whereSeparator: { $0.scalar == "\n" }) {
                    let line = MarkdownInline(units: MarkdownInline.trimmed(Array(units)), addresses: [])
                    guard !line.units.isEmpty else { isHeld = true; continue }
                    let inSpeech = kind.isUnderAName && last?.speaks == true
                    if inSpeech {
                        // Two spaces keep the speech open.
                        if isHeld { blocks[blocks.count - 1].append(Line(text: "  ")) }
                    } else if isHeld || (isFirst && !(kind == .lyric && last == .lyric)) || blocks.isEmpty {
                        blocks.append([])
                    }
                    let isTop = blocks[blocks.count - 1].isEmpty
                    var out = write(line, as: kind, under: inSpeech ? .speech : !isTop ? .line : opensText && blocks.count == 1 ? .nothing : .blank,
                                    &losses)
                    if isFirst { out.source = source }
                    blocks[blocks.count - 1].append(out)
                    last = kind
                    isHeld = false
                    isFirst = false
                }
            }
            return blocks
        }

        /// What a line is written as: action, where it cannot be what it is.
        private func written(_ own: ScriptLine, length: Int, inSpeech: Bool, _ losses: inout ImportLosses) -> ScriptLine {
            let isTooLong = length > ScriptLineGuard.longestName
            switch own {
            case .action, .lyric, .centred: return own
            case .dialogue, .parenthetical: return inSpeech ? own : .action
            case .shot, .character, .transition: return isTooLong ? .action : own
            case .sceneHeading(let number):
                guard let number = number?.trimmingCharacters(in: .whitespacesAndNewlines), !number.isEmpty else {
                    return isTooLong ? .action : .sceneHeading(number: nil)
                }
                if !isTooLong, lineGuard.holds(number: number) { return .sceneHeading(number: number) }
                losses.add(.sceneNumbers)
                return isTooLong ? .action : .sceneHeading(number: nil)
            }
        }

        private func write(
            _ line: MarkdownInline, as kind: ScriptLine, under above: ScriptLineGuard.Above, _ losses: inout ImportLosses
        ) -> Line {
            var line = line
            if kind.printsItsMarks {
                if line.units.contains(where: { !$0.isSpace && !$0.traits.isEmpty }) { losses.add(.formatting) }
            } else {
                let looks = zip(line.units, line.units.dropFirst()).reduce(0) { $0 + ($1.0.traits == $1.1.traits ? 0 : 1) }
                if looks > ScriptLineGuard.mostLooks {
                    for i in line.units.indices { line.units[i].traits = [] }
                    losses.add(.formatting)
                }
                if kind == .parenthetical {
                    // A mark outside the brackets would make speech of it.
                    let end = line.units.count - 1
                    if line.units[0].scalar == "(" { line.units[0].traits = [] }
                    if line.units[end].scalar == ")" { line.units[end].traits = [] }
                }
                line.settleEmphasis(&losses)
            }
            var text = LineText(line, marker: "", marked: !kind.printsItsMarks, start: .text)
            var form = lineGuard.form(of: text.text, as: kind, under: above)
            if line.units.count > 1, line.units[0].scalar == "[", line.units[1].scalar == "[" {
                // Held as any other mark at a line's start is, unless it is a
                // to-do, which is one wherever it stands.
                let brackets = LineText(line, marker: "", marked: !kind.printsItsMarks, start: .brackets)
                if FountainBoneyardScanner.matchTodoAllFull(brackets.text).isEmpty,
                   lineGuard.reads(ScriptLineGuard.held, brackets.text, as: kind, under: above) {
                    (text, form) = (brackets, ScriptLineGuard.held)
                }
            }
            losses.add(.typedMarks, count: text.shown + form.shown(in: text.text))
            var written = Line(text: text.text, comments: line.commented(text.ranges))
            written.write(as: form)
            return written
        }

        // MARK: -

        func note(_ id: String, accepting: Set<String>, losses: inout ImportLosses) -> [TextPlacer.Block] {
            losses.add(.footnotes)
            var blocks: [[Line]] = [[]]
            _ = add(document.footnotes[id] ?? [], marker: "[\(labels[id] ?? 0)] ", from: nil, unmarked: 0, accepting, to: &blocks, &losses)
            // A blank line in it makes no second note.
            return blocks.filter { !$0.isEmpty }.map(joined)
        }

        private func joined(_ lines: [Line]) -> TextPlacer.Block {
            var block = TextPlacer.Block(text: lines.map(\.text).joined(separator: "\n"))
            var at = 0
            for line in lines {
                if let source = line.source { block.starts.append((at, source)) }
                for (comment, words) in line.comments {
                    let from = block.comments[comment]?.lowerBound ?? at + words.lowerBound
                    block.comments[comment] = from..<(at + words.upperBound)
                }
                at += line.text.utf16.count + 1
            }
            return block
        }

        /// Adds the lines of one paragraph to the last block, and a new block
        /// for each blank line in it. Answers whether there were any.
        private func add(
            _ runs: [ImportedRun], marker: String, from source: Int?, unmarked: Int, _ accepting: Set<String>,
            to blocks: inout [[Line]], _ losses: inout ImportLosses
        ) -> Bool {
            var text = MarkdownInline(runs, accepting: accepting, labels: labels, forScript: true, losses: &losses)
            guard !MarkdownInline.trimmed(text.units).isEmpty else { return false }
            text.settleLinks(.caption, &losses)
            var isFirst = true
            for units in text.units.split(omittingEmptySubsequences: false, whereSeparator: { $0.scalar == "\n" }) {
                let line = MarkdownInline(units: MarkdownInline.trimmed(Array(units)), addresses: [])
                if line.units.isEmpty {
                    if !blocks[blocks.count - 1].isEmpty { blocks.append([]) }
                    continue
                }
                let above = blocks[blocks.count - 1].count
                // The line under a title page reads as one after a blank.
                let isPage = blocks.count == 1 && above < unmarked, isUnderPage = blocks.count == 1 && above == unmarked
                var written = write(line, marker: isFirst ? marker : "", opensBlock: above == 0 || isUnderPage,
                                    unmarked: isPage, &losses)
                // On a title page the space before a line makes it more of the field over it.
                if isPage, above > 0, Self.isSetIn(units) { written.write(as: .init(mark: "    ")) }
                if isFirst { written.source = source }
                blocks[blocks.count - 1].append(written)
                isFirst = false
            }
            return true
        }

        private func write(
            _ line: MarkdownInline, marker: String, opensBlock: Bool, unmarked: Bool, _ losses: inout ImportLosses
        ) -> Line {
            var line = line
            var out = LineText(line, marker: marker, marked: false)
            let plain = Self.reading(out.text, opensBlock: opensBlock)
            // `.38` and `~50` are typed numbers, not marks.
            var isForced = plain?.isForced == true && out.text.unicodeScalars.dropFirst().first?.properties.numericType != nil
            if !isForced, unmarked || document.manuscriptFormat != nil || plain.map(Self.printsItsMarks) == true {
                if line.units.contains(where: { !$0.isSpace && !$0.traits.isEmpty }) { losses.add(.formatting) }
                isForced = plain.map(Self.isHidden) == true
            } else {
                line.settleEmphasis(&losses)
                out = LineText(line, marker: marker, marked: true)
                // Our own marks can make another line of it, as they do of `..`.
                if !isForced, let marked = Self.reading(out.text, opensBlock: opensBlock) {
                    isForced = Self.isHidden(marked) || Self.printsItsMarks(marked)
                }
            }
            var written = Line(text: out.text, comments: line.commented(out.ranges))
            losses.add(.typedMarks, count: out.shown + (isForced ? 1 : 0))
            if isForced { written.force() }
            return written
        }

        // MARK: Reading it back

        /// The line as Fountain reads it; nil where it is only what is around it
        /// that says, which is a speech or action.
        private static func reading(_ line: String, opensBlock: Bool) -> FountainLine? {
            guard let first = line.unicodeScalars.first, opensBlock || !first.properties.isAlphabetic else { return nil }
            return FountainTokenizer().parse((opensBlock ? "x\n\n" : "x\n") + line).lines.last
        }

        /// Publish leaves it out.
        private static func isHidden(_ line: FountainLine) -> Bool {
            switch line.element {
            case .section, .synopsis, .boneyard, .note: return true
            case .action, .sceneHeading, .character, .dialogue, .parenthetical, .transition, .centered, .lyric, .pageBreak,
                 .titlePage: return false
            }
        }

        /// Publish prints it letter for letter, emphasis marks and all.
        private static func printsItsMarks(_ line: FountainLine) -> Bool {
            switch line.element {
            case .sceneHeading, .character, .transition: return true
            case .action, .dialogue, .parenthetical, .centered, .lyric, .section, .synopsis, .pageBreak, .boneyard, .note,
                 .titlePage: return false
            }
        }

        /// Whether Fountain takes a line for the one over it going on.
        private static func isSetIn(_ units: ArraySlice<MarkdownInline.Unit>) -> Bool {
            let space = units.prefix { $0.scalar == " " || $0.scalar == "\t" }
            return space.count >= 3 || space.first?.scalar == "\t"
        }

        /// How many of a text's first lines are a title page, whose fields print
        /// letter for letter. It is misread when one of them is no field Fountain
        /// has: Publish prints a field without its name, and a name there is most
        /// likely who speaks.
        private static func titlePage(_ lines: [Line]) -> (lines: Int, isMisread: Bool) {
            let script = FountainTokenizer().parse(lines.map(\.text).joined(separator: "\n"))
            guard let fields = script.titlePage else { return (0, false) }
            let isMisread = fields.contains { FountainTokenizer().parse($0.key + ": x").titlePage == nil }
            return (isMisread ? 0 : script.lines.prefix { $0.element == .titlePage }.count, isMisread)
        }
    }
}

extension ScriptLine {
    /// Whether a speech may go on under it.
    fileprivate var speaks: Bool {
        switch self {
        case .character, .parenthetical, .dialogue: return true
        case .sceneHeading, .action, .transition, .shot, .lyric, .centred: return false
        }
    }

    /// Whether it belongs to the name above it.
    fileprivate var isUnderAName: Bool {
        switch self {
        case .parenthetical, .dialogue, .lyric: return true
        case .sceneHeading, .action, .character, .transition, .shot, .centred: return false
        }
    }

    /// Publish prints it letter for letter, emphasis marks and all.
    fileprivate var printsItsMarks: Bool {
        switch self {
        case .sceneHeading, .shot, .character, .transition: return true
        case .action, .parenthetical, .dialogue, .lyric, .centred: return false
        }
    }

    /// Two lines of it would be two scenes, or two people.
    fileprivate var isOneLine: Bool { self == .parenthetical || printsItsMarks }
}

/// One line's units as Fountain, and where each was written.
private struct LineText {
    private(set) var text = ""
    /// In UTF-16, each with its own escape.
    private(set) var ranges: [Range<Int>] = []
    /// Characters added that a reader will see.
    private(set) var shown = 0

    private var length = 0
    private var last: Unicode.Scalar?
    /// What is there ends in a typed backslash, not yet escaped.
    private var endsInBackslash = false
    private let marked: Bool

    enum Start {
        /// A backslash typed there may be meant for Fountain, and is left.
        case asTyped
        /// It is text, and prints.
        case text
        /// So are the two brackets there, which something else holds.
        case brackets
    }

    /// `marked` writes emphasis and escapes what would read as it.
    init(_ line: MarkdownInline, marker: String, marked: Bool, start opening: Start = .asTyped) {
        self.marked = marked
        put(marker)
        last = nil
        let units = line.units
        func scalar(_ i: Int) -> Unicode.Scalar? { units.indices.contains(i) ? units[i].scalar : nil }
        var traits: EmphasisTraits = []
        var star = 0..<0
        for (i, unit) in units.enumerated() {
            if marked, unit.traits != traits {
                marks(traits, opening: false)
                marks(unit.traits, opening: true)
                traits = unit.traits
            }
            let start = length
            switch unit.scalar {
            case nil:
                if last == "[" { escape() }
                put("[\(unit.label)]")
                last = nil
            case "*" where marked:
                if !star.contains(i) {
                    var end = i
                    while scalar(end) == "*" { end += 1 }
                    star = i..<end
                }
                // Stars with an ordinary space or nothing on each side mark nothing.
                let isAlone = [star.lowerBound - 1, star.upperBound].allSatisfy {
                    !units.indices.contains($0) || units[$0].scalar == " " || units[$0].scalar == "\t"
                }
                put(isAlone && unit.traits.isEmpty ? "*" : "\\*")
            case "_" where marked:
                put("\\_")
            case "[" where opening == .brackets && i == 1:
                put("[")
            case "\\" where marked && opening != .asTyped && i == 0 && scalar(1).map(".@!>=#".unicodeScalars.contains) == true:
                put("\\\\")
            case "["? where last == "[",
                 "!"? where last == "<" && scalar(i + 1) == "-" && scalar(i + 2) == "-":
                escape()
                put(String(unit.scalar!))
            case let typed?:
                put(String(typed))
                endsInBackslash = marked && typed == "\\"
            }
            ranges.append(start..<length)
        }
        if marked { marks(traits, opening: false) }
    }

    private mutating func escape() {
        put("\\")
        shown += 1
    }

    private mutating func put(_ new: String) {
        guard let first = new.unicodeScalars.first else { return }
        if endsInBackslash, "*~_`\\".unicodeScalars.contains(first) {
            text += "\\"
            length += 1
        }
        endsInBackslash = false
        text += new
        length += new.utf16.count
        last = new.unicodeScalars.last ?? last
    }

    private mutating func marks(_ traits: EmphasisTraits, opening: Bool) {
        let stars = String(repeating: "*", count: (traits.contains(.italic) ? 1 : 0) + (traits.contains(.bold) ? 2 : 0))
        let line = traits.contains(.underline) ? "_" : ""
        put(opening ? line + stars : stars + line)
    }
}
