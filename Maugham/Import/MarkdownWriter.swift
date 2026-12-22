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
        /// more for one whose words are there many times over. Past it the
        /// original is written and the changes are told. Measured 2026-12-22,
        /// release build: this much takes about a second. Sixty changes reach
        /// it in a paragraph of 100,000 characters.
        var changeCharacters = 6_000_000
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

    /// One written paragraph and where each comment's words are in it, in UTF-16.
    private struct Block {
        var text: String
        var comments: [String: Range<Int>] = [:]
        /// Where each source paragraph in it starts, in UTF-16.
        var starts: [(offset: Int, source: Int)] = []
    }

    private struct Job {
        let document: ImportedDocument
        let range: Range<Int>
        let options: Options
        var labels: [String: Int] = [:]
        /// The tables too large to write as tables, by paragraph.
        var tooLarge: Set<Int> = []
        var out = WrittenText()
        var offset = 0

        mutating func run() -> WrittenText {
            let shown = document.paragraphs[range].flatMap(\.allRuns).filter { $0.isShown(accepting: []) }
            var notes: [String] = []
            for note in shown.compactMap(\.footnote) where labels[note] == nil && document.footnotes[note] != nil {
                notes.append(note)
                labels[note] = notes.count
            }
            var left = options.tableCharacters
            for i in range {
                guard case .table(let rows) = document.paragraphs[i].role else { continue }
                let size = MarkdownWriter.size(ofTable: rows)
                if size > left { tooLarge.insert(i) } else { left -= size }
            }
            let frozen = self // the closures below read this while `self` is written to
            for group in groups() {
                if case .possibleSceneBreak = document.paragraphs[group.lowerBound].role {
                    let isInside = !out.paragraphs.isEmpty && group.upperBound < range.upperBound
                    guard isInside else { continue }
                    out.possibleSceneBreaks.append(out.paragraphs.count)
                    if options.writesPossibleSceneBreaks {
                        append([Block(text: "---", starts: [(0, group.lowerBound)])])
                    }
                    continue
                }
                let runs = group.flatMap { document.paragraphs[$0].allRuns }
                place(runs) { accepting, losses in frozen.blocks(group, accepting: accepting, losses: &losses) }
            }
            for note in notes {
                place(document.footnotes[note] ?? []) { accepting, losses in
                    [frozen.note(note, accepting: accepting, losses: &losses)]
                }
            }
            return out
        }

        /// The paragraphs written together: a list's items, and otherwise one.
        /// Two lists stay two when the kind changes or the numbers start again.
        private func groups() -> [Range<Int>] {
            var out: [Range<Int>] = []
            var top: (isNumbered: Bool, last: Int)?
            for i in range {
                guard case .listItem(let level, let own) = document.paragraphs[i].role else {
                    top = nil
                    out.append(i..<(i + 1))
                    continue
                }
                let number = own.map(MarkdownWriter.number)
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

        // MARK: Placing

        private mutating func append(_ blocks: [Block]) {
            for block in blocks {
                if !out.paragraphs.isEmpty { offset += 2 }
                for start in block.starts { out.starts.append(.init(offset: offset + start.offset, paragraph: start.source)) }
                out.paragraphs.append(block.text)
                offset += block.text.utf16.count
            }
        }

        /// Writes what `make` gives for the original, then says where each of
        /// `runs`' comments fell, and what each change would do to it, by
        /// writing it again with that change accepted.
        private mutating func place(_ runs: [ImportedRun], _ make: (Set<String>, inout ImportLosses) -> [Block]) {
            let blocks = make([], &out.losses)
            let base = out.paragraphs.count
            append(blocks)

            for comment in Self.unique(runs.flatMap(\.comments)) {
                var found = false
                for (n, block) in blocks.enumerated() {
                    guard let words = block.comments[comment] else { continue }
                    found = true
                    out.comments.append(WrittenComment(
                        comment: comment, paragraph: base + n, range: Self.characters(words, in: block.text)))
                }
                if !found {
                    let near = blocks.isEmpty ? base - 1 : base
                    out.comments.append(WrittenComment(comment: comment, paragraph: near < 0 ? nil : near, range: nil))
                }
            }

            let changes = Self.unique(runs.compactMap { run -> String? in
                switch run.revision {
                case .inserted(let id), .deleted(let id): return id
                case nil: return nil
                }
            })
            guard !changes.isEmpty else { return }
            let length = max(blocks.reduce(0) { $0 + $1.text.utf16.count }, runs.reduce(0) { $0 + $1.text.utf16.count + 1 })
            var effects = ChangeEffects(old: blocks.map(\.text), work: options.changeCharacters - length * changes.count)
            var placed: [WrittenChange] = []
            for change in changes {
                var ignored = ImportLosses()
                guard length * changes.count <= options.changeCharacters,
                      let found = effects.to(make([change], &ignored).map(\.text)) else {
                    // What was inserted is written nowhere; what was deleted still is.
                    var inserted: [String: String] = [:]
                    for run in runs { if case .inserted(let id) = run.revision { inserted[id, default: ""] += run.text } }
                    out.losses.add(.changes, count: changes.count, words: inserted.values.reduce(0) {
                        $0 + $1.split(whereSeparator: \.isWhitespace).count
                    })
                    return
                }
                placed += found.map {
                    WrittenChange(change: change, paragraph: base + $0.paragraph < 0 ? nil : base + $0.paragraph,
                                  effect: $0.effect)
                }
            }
            out.changes += placed
        }

        private static func unique(_ ids: [String]) -> [String] {
            var seen: Set<String> = []
            return ids.filter { seen.insert($0).inserted }
        }

        /// A UTF-16 range as the whole characters it touches, counted.
        private static func characters(_ range: Range<Int>, in text: String) -> Range<Int> {
            var at = 0, lower = 0, upper = 0
            for (n, character) in text.enumerated() {
                if at <= range.lowerBound { lower = n }
                if at < range.upperBound { upper = n + 1 }
                at += character.utf16.count
            }
            return lower..<upper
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
                let text = paragraph.runs.filter { $0.isShown(accepting: accepting) }.map(\.text).joined()
                    .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                    .trimmingCharacters(in: .newlines)
                return text.isEmpty ? [] : [Block(text: text, starts: [(0, source)])]
            }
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
                if !block.text.isEmpty { block.text += "\n" }
                let at = block.text.utf16.count
                block.starts.append((at, i))
                block.text += item.text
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
                    let units = Array(cell.text.utf16)
                    // `formatted` writes each `|` in a cell as `\|`.
                    func moved(_ i: Int) -> Int { at + i + units[..<i].filter { $0 == UInt16(UInt8(ascii: "|")) }.count }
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

/// What `MarkdownWriter` wrote.
struct WrittenText: Sendable, Equatable {
    struct Start: Sendable, Equatable {
        /// In UTF-16, into `text`.
        let offset: Int
        let paragraph: Int
    }

    /// One per manuscript paragraph, as `ParagraphParser` cuts `text`.
    var paragraphs: [String] = []
    /// In reading order; one entry for each written paragraph a comment is on.
    var comments: [WrittenComment] = []
    /// In reading order; one entry for each thing a change would do.
    var changes: [WrittenChange] = []
    /// Where possible scene breaks fall: each the index in `paragraphs` of what
    /// follows it, or of its own `---` when they were asked for.
    var possibleSceneBreaks: [Int] = []
    /// Where each source paragraph starts, in order.
    var starts: [Start] = []
    /// What writing cost. A reader's own losses are the document's.
    var losses = ImportLosses()

    var text: String { paragraphs.joined(separator: "\n\n") }

    /// The source paragraph written at a UTF-16 position of `text`, for a
    /// split at the preview's cursor.
    func sourceParagraph(at offset: Int) -> Int? {
        (starts.last { $0.offset <= offset } ?? starts.first)?.paragraph
    }

    /// The anchor a note takes for a range of one written paragraph.
    func anchor(_ range: Range<Int>, in paragraph: Int) -> SpanAnchor {
        SpanAnchorResolver.capture(in: paragraphs[paragraph], range: range)
    }
}

struct WrittenComment: Sendable, Equatable {
    let comment: String
    /// Into `WrittenText.paragraphs`; nil when nothing is written before it either.
    let paragraph: Int?
    /// In characters of that paragraph. Nil when its words are not in the text
    /// (inserted and not accepted): the note belongs to the paragraph as a whole.
    let range: Range<Int>?
}

struct WrittenChange: Sendable, Equatable {
    enum Effect: Sendable, Equatable {
        /// `with` in place of `range`, in characters. `SuggestionSplice`, given
        /// `anchor(range, in: paragraph)`, writes exactly the accepted text;
        /// where `isWhole`, only a suggestion with no span does. `with` may hold
        /// a blank line, which makes two paragraphs of one.
        case replace(range: Range<Int>, with: String, isWhole: Bool)
        case removeParagraph
        /// New paragraphs after this one, or at the start when it is nil.
        case addAfter(String)
    }
    let change: String
    let paragraph: Int?
    let effect: Effect
}

/// What takes one list of written paragraphs to another.
private struct ChangeEffects {
    let old: [String]
    /// In characters gone through. Nothing more is worked out once it is spent.
    private var left: Int
    private var originals: [Int: Original] = [:]

    init(old: [String], work: Int) {
        self.old = old
        left = work
    }

    private mutating func spend(_ characters: Int) -> Bool {
        left -= characters
        return left >= 0
    }

    /// Each effect and the paragraph it is on, counted in `old` (-1 before it).
    /// Nil when finding them would take more than the work there is left.
    mutating func to(_ new: [String]) -> [(paragraph: Int, effect: WrittenChange.Effect)]? {
        let shared = min(old.count, new.count)
        var head = 0
        while head < shared, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < shared - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let before = head..<(old.count - tail), after = new[head..<(new.count - tail)]
        if before.isEmpty {
            return after.isEmpty ? [] : [(head - 1, .addAfter(after.joined(separator: "\n\n")))]
        }
        if after.count == before.count {
            var out: [(Int, WrittenChange.Effect)] = []
            for n in before where old[n] != new[n] {
                guard let effect = replacing(n, by: new[n]) else { return nil }
                out.append((n, effect))
            }
            return out
        }
        if after.isEmpty { return before.map { ($0, .removeParagraph) } }
        guard let first = replacing(head, by: after.joined(separator: "\n\n")) else { return nil }
        return [(head, first)] + before.dropFirst().map { ($0, .removeParagraph) }
    }

    /// The smallest replacement of whole words, or more where they could not be
    /// found again, that the app's own splice turns into `new`.
    private mutating func replacing(_ n: Int, by new: String) -> WrittenChange.Effect? {
        let original = originals[n] ?? Original(old[n])
        originals[n] = original
        let a = original.characters, b = Array(new)
        var lo = 0
        while lo < min(a.count, b.count), a[lo] == b[lo] { lo += 1 }
        var fromEnd = 0
        while fromEnd < min(a.count, b.count) - lo, a[a.count - 1 - fromEnd] == b[b.count - 1 - fromEnd] { fromEnd += 1 }
        var hi = a.count - fromEnd
        if lo < hi { // a changed letter is offered as its word
            while lo > 0, !a[lo].isWhitespace, !a[lo - 1].isWhitespace { lo -= 1 }
            while hi < a.count, !a[hi].isWhitespace, !a[hi - 1].isWhitespace { hi += 1 }
        }

        /// Gives nil when there is no work left, and false when the splice would do otherwise.
        func isSpliced(_ range: Range<Int>, _ with: String, _ places: Int) -> Bool? {
            if places == 1, original.isPlain, !original.mayBeTakenForAll(with, in: range) { return true }
            guard spend(a.count + 200 * places) else { return nil }
            let anchor = SpanAnchorResolver.capture(in: original.text, range: range)
            return SuggestionSplice.attempt(suggestion: with, span: anchor, to: original.text) == .applied(new)
        }
        // Words that are everywhere take more in until they are not. Where that
        // never comes the first are tried, and then the whole paragraph.
        var common: (range: Range<Int>, with: String, places: Int)?
        var tries = 0
        while tries < 24, !(lo == 0 && hi == a.count) {
            tries += 1
            // A quote is matched without the spaces at its ends.
            if lo < hi, !a[lo].isWhitespace, !a[hi - 1].isWhitespace, let places = original.places(of: lo..<hi) {
                let with = String(b[lo..<(b.count - (a.count - hi))])
                if places > 50 {
                    common = common ?? (lo..<hi, with, places)
                } else {
                    guard let fits = isSpliced(lo..<hi, with, places) else { return nil }
                    if fits { return .replace(range: lo..<hi, with: with, isWhole: false) }
                }
            }
            // One word more: to the left first, unless only the right end is a space.
            if lo > 0, lo == hi || !a[hi - 1].isWhitespace {
                while lo > 0, a[lo - 1].isWhitespace { lo -= 1 }
                while lo > 0, !a[lo - 1].isWhitespace { lo -= 1 }
            } else if hi < a.count {
                while hi < a.count, a[hi].isWhitespace { hi += 1 }
                while hi < a.count, !a[hi].isWhitespace { hi += 1 }
            } else {
                while lo > 0, a[lo - 1].isWhitespace { lo -= 1 }
                while lo > 0, !a[lo - 1].isWhitespace { lo -= 1 }
            }
        }
        if let common {
            guard let fits = isSpliced(common.range, common.with, common.places) else { return nil }
            if fits { return .replace(range: common.range, with: common.with, isWhole: false) }
        }
        return .replace(range: 0..<a.count, with: new, isWhole: true)
    }

    /// A paragraph gone over once, for all the changes in it. `SuggestionSplice`
    /// goes over it several times for each: it is asked only where a quote is in
    /// the paragraph more than once, or it might take the words for all of it.
    private struct Original {
        let text: String
        let characters: [Character]
        /// Whether what is told from `matched` is what the splice would do.
        let isPlain: Bool
        /// The text as quotes are matched, a number for each different character.
        private let matched: [Int32]
        /// Where in `matched` each character starts, and the end.
        private let starts: [Int]
        private let firstWord: Int, lastWord: Int

        init(_ text: String) {
            self.text = text
            characters = Array(text)
            let (normal, sources) = SpanText.normalizeWithMap(text)
            isPlain = normal == Array(SpanText.normalize(text)) && !text.unicodeScalars.contains {
                CharacterSet.whitespacesAndNewlines.contains($0) != $0.properties.isWhitespace
            }
            var numbers: [Character: Int32] = [:]
            matched = normal.map { character in
                if let known = numbers[character] { return known }
                numbers[character] = Int32(numbers.count)
                return Int32(numbers.count - 1)
            }
            var starts: [Int] = []
            var at = 0
            for n in characters.indices {
                while at < sources.count, sources[at] < n { at += 1 }
                starts.append(at)
            }
            self.starts = starts + [sources.count]
            firstWord = characters.firstIndex { !$0.isWhitespace } ?? characters.count
            lastWord = characters.lastIndex { !$0.isWhitespace } ?? 0
        }

        /// How often the words of `range` are in the text; nil when so much of it
        /// is so nearly the same that counting would take too long.
        func places(of range: Range<Int>) -> Int? {
            let from = starts[range.lowerBound], count = starts[range.upperBound] - from
            guard count > 0 else { return nil }
            return matched.withUnsafeBufferPointer { matched -> Int? in
                var found = 0, steps = 0
                for start in 0...(matched.count - count) where matched[start] == matched[from] {
                    var same = 1
                    while same < count, matched[start + same] == matched[from + same] { same += 1 }
                    if start != from { steps += same }
                    if same == count { found += 1 }
                    if steps > 4 * matched.count { return nil }
                }
                return found
            }
        }

        /// Whether `with` is long enough to open or close with all that stands
        /// before or after `range`, which the splice takes for a new paragraph.
        func mayBeTakenForAll(_ with: String, in range: Range<Int>) -> Bool {
            var before = range.lowerBound, after = range.upperBound
            while before > firstWord, characters[before - 1].isWhitespace { before -= 1 }
            while after <= lastWord, characters[after].isWhitespace { after += 1 }
            let sides = [before - firstWord, lastWord + 1 - after].filter { $0 > 0 }
            return with.count >= sides.min() ?? .max
        }
    }
}
