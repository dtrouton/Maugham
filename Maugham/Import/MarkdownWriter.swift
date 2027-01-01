import Foundation
import MaughamCore

/// Turns a stretch of an `ImportedDocument` into the Markdown a manuscript or a
/// note holds. Pure. The rules are the import spec's table; `MarkdownInline`
/// does the text inside a block, this the blocks.
enum MarkdownWriter {

    struct Options: Sendable {
        /// Whether a possible scene break is written as `---`.
        var writesPossibleSceneBreaks = false
        /// The path an image's line names, by the image's id, relative to the
        /// text and with no space or `)` in it. Nil leaves the image out, and
        /// says so.
        var imagePath: @Sendable (String) -> String? = { _ in nil }
        /// What all the tables of one text may come to, by `size(ofTable:)`. One
        /// that would go past it is written as paragraphs.
        var tableCharacters = 8_000_000
        /// What placing the changes of one paragraph, list or table may take, in
        /// characters gone through: all of its own for each change in it, and
        /// more for one whose words are there many times over, or two side by
        /// side that marks or repeated words might make depend on each other
        /// (three times its own, and once more to join them). Past it the
        /// original is written and the changes are told. Measured 2026-12-22,
        /// release build: this much takes about a second. Sixty changes in
        /// plain words reach it in a paragraph of 100,000 characters.
        var changeCharacters = 6_000_000
        /// The most changes of one paragraph, list or table that are placed at
        /// all: the work of placing them grows faster than the measure above
        /// where they are many, so it is decided before any is done.
        var changesTogether = 80
        /// The same for all the changes of the document: under ten seconds, on
        /// the same day. A thousand paragraphs of twenty changes take 25 million.
        /// A call that writes only some of its paragraphs has the share of this
        /// that their own changes are of all of them, so writing a file in parts
        /// takes no more than writing it whole, and a part comes out the same
        /// whenever it is written.
        var documentChangeCharacters = 40_000_000
        /// `changeWork` of the whole document, for a caller that writes many
        /// parts of one; nil works it out for each.
        var documentChangeWork: Int?
    }

    /// About how long a table is once written, where each cell is as wide as
    /// the widest of its column and each row as long as the longest: one wide
    /// row or one long cell is paid for by every row.
    static func size(ofTable rows: [[[ImportedRun]]]) -> Int {
        var widths: [Int] = []
        for row in rows {
            for (c, cell) in row.enumerated() {
                if c == widths.count { widths.append(3) }
                widths[c] = max(widths[c], cell.reduce(0) { $0 + $1.text.utf16.count + ($1.link?.utf16.count ?? 0) })
            }
        }
        return widths.reduce(0) { $0 + $1 + 3 } * rows.count
    }

    /// A list's number as Markdown can write it, which is up to nine digits.
    private static func number(_ number: Int) -> Int { min(max(number, 0), 999_999_999) }

    /// `range` of the document's paragraphs, or all of them. Footnotes are
    /// numbered from 1 in the order their marks come, with their notes at the end.
    static func write(
        _ document: ImportedDocument, paragraphs range: Range<Int>? = nil, options: Options = Options()
    ) -> WrittenText {
        var job = Job(document: document, range: range ?? document.paragraphs.indices, options: options)
        return job.run()
    }

    /// The paragraphs written together: a list's items, a passed-through file's
    /// lines that were cut apart to find its parts, and otherwise one. Two lists
    /// stay two when the kind changes or the numbers start again.
    private static func groups(_ paragraphs: [ImportedParagraph], _ range: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var top: (isNumbered: Bool, last: Int)?
        for i in range {
            guard case .listItem(let level, let own) = paragraphs[i].role else {
                top = nil
                let together = i > range.lowerBound && paragraphs[i].followsOn
                    && paragraphs[i].role == .verbatim && paragraphs[i - 1].role == .verbatim
                let start = together ? out.popLast()?.lowerBound ?? i : i
                out.append(start..<(i + 1))
                continue
            }
            let number = own.map(Self.number)
            let joins: Bool
            if let top {
                joins = level > 0 || (top.isNumbered == (number != nil) && (number ?? 0) == (number == nil ? 0 : top.last &+ 1))
            } else {
                joins = false
            }
            if joins, let last = out.last {
                out[out.count - 1] = last.lowerBound..<(i + 1)
                if level == 0 { top?.last = number ?? 0 }
            } else {
                out.append(i..<(i + 1))
                top = (number != nil, number ?? 0)
            }
        }
        return out
    }

    /// What placing the changes of `range` takes at the least, in characters
    /// gone through; none for a paragraph with too many to place.
    static func changeWork(
        _ document: ImportedDocument, paragraphs range: Range<Int>? = nil, options: Options = Options()
    ) -> Int {
        TextPlacer.changeWork(groups(document.paragraphs, range ?? document.paragraphs.indices), of: document, options: options)
    }

    private typealias Block = TextPlacer.Block

    private struct Job {
        let document: ImportedDocument
        let range: Range<Int>
        let options: Options
        var labels: [String: Int] = [:]
        /// The tables too large to write as tables, by paragraph.
        var tooLarge: Set<Int> = []

        mutating func run() -> WrittenText {
            let notes = document.footnotes(shownIn: range)
            for (n, note) in notes.enumerated() { labels[note] = n + 1 }
            var left = options.tableCharacters
            for i in range {
                guard case .table(let rows) = document.paragraphs[i].role else { continue }
                let size = MarkdownWriter.size(ofTable: rows)
                if size > left { tooLarge.insert(i) } else { left -= size }
            }
            var placer = TextPlacer(document, range, options, changeWork: MarkdownWriter.changeWork)
            for group in MarkdownWriter.groups(document.paragraphs, range) {
                if case .possibleSceneBreak = document.paragraphs[group.lowerBound].role {
                    let isInside = !placer.out.paragraphs.isEmpty && group.upperBound < range.upperBound
                    guard isInside else { continue }
                    placer.out.possibleSceneBreaks.append(placer.out.paragraphs.count)
                    if options.writesPossibleSceneBreaks {
                        placer.append([Block(text: "---", starts: [(0, group.lowerBound)])])
                    }
                    continue
                }
                let runs = group.flatMap { document.paragraphs[$0].allRuns }
                placer.place(runs) { accepting, losses in blocks(group, accepting: accepting, losses: &losses) }
            }
            for note in notes {
                placer.place(document.footnotes[note] ?? []) { accepting, losses in
                    [self.note(note, accepting: accepting, losses: &losses)]
                }
            }
            let isScript = document.manuscriptFormat?.isScreenplay == true
            if document.paragraphs[range].contains(where: { $0.scriptLine != nil || (isScript && !$0.isBlank) }) {
                placer.out.losses.add(.scriptAsProse)
            }
            return placer.finished()
        }

        // MARK: Blocks

        private func inline(_ runs: [ImportedRun], _ accepting: Set<String>, _ losses: inout ImportLosses) -> MarkdownInline {
            MarkdownInline(runs, accepting: accepting, labels: labels, losses: &losses)
        }

        private func blocks(_ group: Range<Int>, accepting: Set<String>, losses: inout ImportLosses) -> [Block] {
            let source = group.lowerBound
            let paragraph = document.paragraphs[source]
            func block(_ text: MarkdownInline.Rendered) -> [Block] {
                text.text.isEmpty ? [] : [Block(text: text.text, comments: text.comments, starts: [(0, source)])]
            }
            switch paragraph.role {
            case .body, .quote:
                return prose(paragraph.runs, as: paragraph.role == .quote ? .quote : .paragraph,
                             source: source, accepting: accepting, losses: &losses)
            case .title:
                return block(inline(paragraph.runs, accepting, &losses).written(as: .heading(level: 1), losses: &losses))
            case .heading(let level):
                return block(inline(paragraph.runs, accepting, &losses)
                    .written(as: .heading(level: min(max(level, 1), 6)), losses: &losses))
            case .listItem:
                return list(group, accepting: accepting, losses: &losses)
            case .sceneBreak:
                return [Block(text: "---", starts: [(0, source)])]
            case .possibleSceneBreak:
                return []
            case .table(let rows):
                guard tooLarge.contains(source) else {
                    return table(rows, source: source, accepting: accepting, losses: &losses)
                }
                losses.add(.tables)
                return rows.joined().flatMap {
                    prose($0, as: .paragraph, source: source, accepting: accepting, losses: &losses)
                }
            case .image(let id):
                return image(id, caption: paragraph.runs, source: source, accepting: accepting, losses: &losses)
            case .verbatim:
                return document.manuscriptFormat?.isScreenplay == true
                    ? group.flatMap { script($0, accepting: accepting, losses: &losses) } : TextPlacer.passedThrough(group, of: document)
            case .script(let line):
                var runs = paragraph.runs
                switch line {
                case .character:
                    // As a script prints it.
                    for r in runs.indices { runs[r].text = runs[r].text.uppercased() }
                case .sceneHeading(let number):
                    if number != nil { losses.add(.sceneNumbers) }
                case .action, .parenthetical, .dialogue, .transition, .shot, .lyric, .centred:
                    break
                }
                return prose(runs, as: .paragraph, source: source, accepting: accepting, losses: &losses)
            }
        }

        /// A Fountain file written as prose: each line a paragraph of its own,
        /// with its emphasis. A section is a heading, and a name that Fountain
        /// was told is one is in capitals, as it prints, without its `@`. Any
        /// other mark is typing, so none is read as Markdown's.
        private func script(_ source: Int, accepting: Set<String>, losses: inout ImportLosses) -> [Block] {
            let text = document.paragraphs[source].plainText
            let known = Dictionary(FountainTokenizer().parse(text).lines.map { ($0.range.location, $0) }, uniquingKeysWith: { first, _ in first })
            var out: [Block] = []
            var at = 0
            for line in text.components(separatedBy: "\n") {
                defer { at += line.utf16.count + 1 }
                var typed = line.trimmingCharacters(in: .whitespaces)
                if typed.isEmpty { continue }
                var shape = MarkdownInline.Shape.paragraph
                if let read = known[at], !read.content.isEmpty {
                    switch read.element {
                    case .section(let level): (typed, shape) = (read.content, .heading(level: level))
                    case .character where read.isForced: typed = read.content.uppercased()
                    default: break
                    }
                }
                out += prose(Self.emphasis(typed), as: shape, source: source, accepting: accepting, losses: &losses)
            }
            return out
        }

        /// A line of Fountain as runs. One too long to be a line of a script is
        /// all typing: what stars cost to read grows with their square.
        private static func emphasis(_ line: String) -> [ImportedRun] {
            guard line.utf16.count <= ScriptTextWriter.longestBlock else { return [ImportedRun(text: line)] }
            var out: [ImportedRun] = []
            func add(_ nodes: [ProjectAST.Inline], _ run: ImportedRun) -> Bool {
                nodes.allSatisfy { node in
                    var run = run
                    switch node {
                    case .text(let text): run.text = text; out.append(run); return true
                    case .emphasis(let inner): run.traits.insert(.italic); return add(inner, run)
                    case .strong(let inner): run.traits.insert(.bold); return add(inner, run)
                    case .underline(let inner): run.underlined = true; return add(inner, run)
                    // None of these is Fountain's.
                    case .strikethrough, .code, .wikiLink, .link, .lineBreak, .footnoteRef, .citation, .crossRef: return false
                    }
                }
            }
            return add(FountainInline.parse(line), ImportedRun(text: "")) ? out : [ImportedRun(text: line)]
        }

        private func prose(
            _ runs: [ImportedRun], as shape: MarkdownInline.Shape, source: Int, accepting: Set<String>, losses: inout ImportLosses
        ) -> [Block] {
            inline(runs, accepting, &losses).pieces().flatMap { piece -> [Block] in
                switch piece {
                case .text(let text):
                    let written = text.written(as: shape, losses: &losses)
                    return written.text.isEmpty
                        ? [] : [Block(text: written.text, comments: written.comments, starts: [(0, source)])]
                case .sceneBreak(let marks):
                    let line = shape.first + "---"
                    let all = 0..<line.utf16.count
                    return [Block(text: line,
                                  comments: Dictionary(marks.units.flatMap(\.comments).map { ($0, all) }) { a, _ in a },
                                  starts: [(0, source)])]
                }
            }
        }

        /// A list's items on lines of their own, one paragraph together.
        /// Numbers run on from the first item's, and the first item is never
        /// indented: Maugham trims a text's outer spaces.
        private func list(_ group: Range<Int>, accepting: Set<String>, losses: inout ImportLosses) -> [Block] {
            var block = Block(text: "")
            var next: [Int: Int] = [:]
            var outermost: Int?
            var length = 0
            for i in group {
                guard case .listItem(let itemLevel, let number) = document.paragraphs[i].role else { continue }
                let level = max(0, itemLevel - (outermost ?? itemLevel))
                let counted = next[level] ?? number.map(MarkdownWriter.number) ?? 0
                let item = inline(document.paragraphs[i].runs, accepting, &losses).written(
                    as: .item(indent: 4 * level, marker: number == nil ? "-" : "\(counted)."), losses: &losses)
                if item.text.isEmpty { continue }
                outermost = outermost ?? itemLevel
                if level > 0 { losses.add(.nestedLists) }
                if number != nil {
                    if level == 0, next[0] == nil, counted != 1 { losses.add(.listNumbers) }
                    next[level] = MarkdownWriter.number(counted &+ 1)
                }
                next = next.filter { $0.key <= level }
                if length > 0 { block.text += "\n"; length += 1 }
                let at = length
                block.starts.append((at, i))
                block.text += item.text
                length += item.text.utf16.count
                for (comment, words) in item.comments {
                    let from = block.comments[comment]?.lowerBound ?? at + words.lowerBound
                    block.comments[comment] = from..<(at + words.upperBound)
                }
            }
            return block.text.isEmpty ? [] : [block]
        }

        private func table(
            _ rows: [[[ImportedRun]]], source: Int, accepting: Set<String>, losses: inout ImportLosses
        ) -> [Block] {
            let columns = rows.map(\.count).max() ?? 0
            guard columns > 0 else { return [] }
            let cells = rows.map { row in
                (0..<columns).map { c -> MarkdownInline.Rendered in
                    c < row.count
                        ? inline(row[c], accepting, &losses).written(as: .cell, losses: &losses) : .init()
                }
            }
            guard cells.contains(where: { $0.contains { !$0.text.isEmpty } }) else { return [] }
            let texts = cells.map { $0.map(\.text) }
            var block = Block(text: TableText(
                header: texts[0], alignments: Array(repeating: .none, count: columns), rows: Array(texts.dropFirst())
            ).formatted(), starts: [(0, source)])
            guard cells.contains(where: { $0.contains { !$0.comments.isEmpty } }) else { return [block] }
            let starts = TableText.cellStarts(inFormatted: block.text)
            for (r, row) in cells.enumerated() {
                for (c, cell) in row.enumerated() where !cell.comments.isEmpty {
                    let at = starts[r][c]
                    // `formatted` writes each `|` in a cell as `\|`.
                    let moves = cell.text.utf16.reduce(into: [at]) { moves, unit in
                        moves.append(moves[moves.count - 1] + (unit == UInt16(UInt8(ascii: "|")) ? 2 : 1))
                    }
                    func moved(_ i: Int) -> Int { moves[i] }
                    for (comment, words) in cell.comments {
                        let from = block.comments[comment]?.lowerBound ?? moved(words.lowerBound)
                        block.comments[comment] = from..<moved(words.upperBound)
                    }
                }
            }
            return [block]
        }

        private func image(
            _ id: String, caption: [ImportedRun], source: Int, accepting: Set<String>, losses: inout ImportLosses
        ) -> [Block] {
            guard let path = options.imagePath(id), !path.isEmpty,
                  !path.contains(where: { $0 == ")" || $0.isWhitespace }) else {
                losses.add(.images)
                // The picture is left out; its caption is still the writer's words.
                let kept = inline(caption, accepting, &losses).written(as: .paragraph, losses: &losses)
                return kept.text.isEmpty ? [] : [Block(text: kept.text, comments: kept.comments, starts: [(0, source)])]
            }
            let words = inline(caption, accepting, &losses).written(as: .caption, losses: &losses)
            return [Block(text: "![\(words.text)](\(path))",
                          comments: words.comments.mapValues { ($0.lowerBound + 2)..<($0.upperBound + 2) },
                          starts: [(0, source)])]
        }

        private func note(_ id: String, accepting: Set<String>, losses: inout ImportLosses) -> Block {
            let shape = MarkdownInline.Shape.note(label: labels[id] ?? 0)
            let text = inline(document.footnotes[id] ?? [], accepting, &losses).written(as: shape, losses: &losses)
            return Block(text: text.text.isEmpty ? shape.first.trimmingCharacters(in: .whitespaces) : text.text,
                         comments: text.comments)
        }
    }
}
