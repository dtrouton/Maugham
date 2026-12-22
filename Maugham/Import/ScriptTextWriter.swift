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
/// A Fountain file is written untouched. A Markdown file keeps its marks, since
/// its emphasis is Fountain's too, but nothing in it is hidden either.
enum ScriptTextWriter {

    /// The most written as one manuscript paragraph, in UTF-16, however many
    /// lines follow on without a blank: every change in a paragraph costs the
    /// whole of it. No speech is a tenth as long.
    static let longestBlock = 20_000

    static func write(
        _ document: ImportedDocument, paragraphs range: Range<Int>? = nil, options: MarkdownWriter.Options = .init()
    ) -> WrittenText {
        let range = range ?? document.paragraphs.indices
        let notes = document.footnotes(shownIn: range)
        let job = Job(document: document, labels: Dictionary(uniqueKeysWithValues: notes.enumerated().map { ($1, $0 + 1) }))
        var placer = TextPlacer(document, range, options, changeWork: changeWork)
        for group in groups(document.paragraphs, range) {
            let isFirst = placer.out.paragraphs.isEmpty
            placer.place(group.flatMap { document.paragraphs[$0].allRuns }) { accepting, losses in
                job.blocks(group, opensText: isFirst, accepting: accepting, losses: &losses)
            }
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

    /// The paragraphs written together: lines with no blank between them.
    private static func groups(_ paragraphs: [ImportedParagraph], _ range: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var length = 0
        for i in range {
            let own = TextPlacer.length(of: paragraphs[i].runs)
            if paragraphs[i].followsOn, !paragraphs[i].role.standsApart, let last = out.last,
               !paragraphs[i - 1].role.standsApart, length + own <= longestBlock {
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

        /// Makes it plain action.
        mutating func force() {
            text = "!" + text
            comments = comments.mapValues { ($0.lowerBound + 1)..<($0.upperBound + 1) }
        }
    }

    private struct Job {
        let document: ImportedDocument
        let labels: [String: Int]

        func blocks(
            _ group: Range<Int>, opensText: Bool, accepting: Set<String>, losses: inout ImportLosses
        ) -> [TextPlacer.Block] {
            if document.manuscriptFormat?.isScreenplay == true { return TextPlacer.passedThrough(group, of: document) }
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
                case .body, .verbatim:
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
            var out = ScriptLine(line, marker: marker, marked: false)
            let plain = Self.reading(out.text, opensBlock: opensBlock)
            // `.38` and `~50` are typed numbers, not marks.
            var isForced = plain?.isForced == true && out.text.unicodeScalars.dropFirst().first?.properties.numericType != nil
            if !isForced, unmarked || document.manuscriptFormat != nil || plain.map(Self.printsItsMarks) == true {
                if line.units.contains(where: { !$0.isSpace && !$0.traits.isEmpty }) { losses.add(.formatting) }
                isForced = plain.map(Self.isHidden) == true
            } else {
                line.settleEmphasis(&losses)
                out = ScriptLine(line, marker: marker, marked: true)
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

/// One line's units as Fountain, and where each was written.
private struct ScriptLine {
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

    /// `marked` writes emphasis and escapes what would read as it.
    init(_ line: MarkdownInline, marker: String, marked: Bool) {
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
