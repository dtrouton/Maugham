import Foundation
import MaughamCore

/// What a writer wrote: `MarkdownWriter`, or `ScriptTextWriter`.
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
    /// Others it makes at once. Two whose words overlap can't be offered apart:
    /// either would take away the words the other is found by. A deletion and
    /// the insertion beside it, which is how Word replaces a word, always do.
    var joined: [String] = []
    let paragraph: Int?
    let effect: Effect

    /// Whether it adds, takes out, joins or splits paragraphs. `text` is the
    /// written paragraph it is on.
    func changesParagraphs(_ text: String?) -> Bool {
        guard case .replace(let range, let with, _) = effect, let text else { return true }
        guard with.contains("\n") || with.allSatisfy(\.isWhitespace) else { return false }
        let new = text.prefix(range.lowerBound) + with + text.dropFirst(range.upperBound)
        return new.contains("\n\n") || new.allSatisfy(\.isWhitespace)
    }
    fileprivate var start: Int { if case .replace(let range, _, _) = effect { range.lowerBound } else { 0 } }
    fileprivate var end: Int { if case .replace(let range, _, _) = effect { range.upperBound } else { 0 } }

    func overlaps(_ other: WrittenChange) -> Bool {
        guard paragraph == other.paragraph, case .replace(let mine, _, _) = effect, case .replace(let its, _, _) = other.effect else { return false }
        return mine.lowerBound <= its.upperBound && its.lowerBound <= mine.upperBound
    }
}

/// Puts written paragraphs together, and says where each comment and change of
/// the source falls in them. Both writers use it: they differ in what they make
/// of a paragraph and in nothing here.
struct TextPlacer {
    /// One written paragraph and where each comment's words are in it, in UTF-16.
    struct Block {
        var text: String
        var comments: [String: Range<Int>] = [:]
        /// Where each source paragraph in it starts, in UTF-16.
        var starts: [(offset: Int, source: Int)] = []
    }

    var out = WrittenText()
    private var offset = 0
    private var changesLeft: Int
    private let options: MarkdownWriter.Options

    /// `changeWork` is the writer's own, for its share of the document's limit.
    init(
        _ document: ImportedDocument, _ range: Range<Int>, _ options: MarkdownWriter.Options,
        changeWork: (ImportedDocument, Range<Int>?, MarkdownWriter.Options) -> Int
    ) {
        self.options = options
        changesLeft = options.documentChangeCharacters
        if range != document.paragraphs.indices {
            let own = changeWork(document, range, options)
            let all = max(options.documentChangeWork ?? changeWork(document, nil, options), own, 1)
            changesLeft = Int(Double(changesLeft) * Double(own) / Double(all))
        }
    }

    /// What placing the changes of `groups` takes at the least, in characters
    /// gone through; none for one with too many to place.
    static func changeWork(_ groups: [Range<Int>], of document: ImportedDocument, options: MarkdownWriter.Options) -> Int {
        let texts = groups.map { $0.flatMap { document.paragraphs[$0].allRuns } }
        return (texts + document.footnotes.values).reduce(0) { sum, runs in
            let changes = changes(in: runs).count
            let work = changes == 0 ? 0 : length(of: runs) * changes
            return changes > options.changesTogether || work > options.changeCharacters ? sum : sum + work
        }
    }

    static func length(of runs: [ImportedRun]) -> Int {
        runs.reduce(0) { $0 + $1.text.utf16.count + ($1.link?.utf16.count ?? 0) + 1 }
    }

    /// The changes in `runs`, each once, in reading order.
    static func changes(in runs: [ImportedRun]) -> [String] {
        var seen: Set<String> = []
        return runs.compactMap { run in
            switch run.revision {
            case .inserted(let id), .deleted(let id): return seen.insert(id).inserted ? id : nil
            case nil: return nil
            }
        }
    }

    /// The words of the text `runs` insert.
    static func insertedWords(in runs: [ImportedRun]) -> Int {
        var inserted: [String: String] = [:]
        for run in runs { if case .inserted(let id) = run.revision { inserted[id, default: ""] += run.text } }
        return inserted.values.reduce(0) { $0 + WordText.words($1) }
    }

    /// The lines of a file that is a manuscript already, as they stand.
    static func passedThrough(_ group: Range<Int>, of document: ImportedDocument) -> [Block] {
        var block = Block(text: "")
        var length = 0
        for source in group {
            let text = document.paragraphs[source].runs.map(\.text).joined().trimmingCharacters(in: .newlines)
            if text.isEmpty { continue }
            if length > 0 { block.text += "\n"; length += 1 }
            block.starts.append((length, source))
            block.text += text
            length += text.utf16.count
        }
        return length == 0 ? [] : [block]
    }

    mutating func append(_ blocks: [Block]) {
        for block in blocks {
            if !out.paragraphs.isEmpty { offset += 2 }
            for start in block.starts { out.starts.append(.init(offset: offset + start.offset, paragraph: start.source)) }
            out.paragraphs.append(block.text)
            offset += block.text.utf16.count
        }
    }

    /// All that was written, without the white space it opens or ends with: a
    /// document keeps none (`MarkdownDisplayFilter`). Only a text passed through
    /// has any, and nothing is placed in one but `starts`.
    func finished() -> WrittenText {
        var out = out
        guard let first = out.paragraphs.first else { return out }
        let edges = CharacterSet.whitespacesAndNewlines
        let opening = String(first.unicodeScalars.drop(while: edges.contains))
        let gone = first.utf16.count - opening.utf16.count
        if gone > 0 {
            out.paragraphs[0] = opening
            out.starts = out.starts.map { .init(offset: max($0.offset - gone, 0), paragraph: $0.paragraph) }
        }
        var last = out.paragraphs[out.paragraphs.count - 1].unicodeScalars
        while let scalar = last.last, edges.contains(scalar) { last.removeLast() }
        out.paragraphs[out.paragraphs.count - 1] = String(last)
        return out
    }

    /// Writes what `make` gives for the original, then says where each of
    /// `runs`' comments fell, and what each change would do to it, by
    /// writing it again with that change accepted.
    mutating func place(_ runs: [ImportedRun], _ make: (Set<String>, inout ImportLosses) -> [Block]) {
        let blocks = make([], &out.losses)
        let base = out.paragraphs.count
        append(blocks)

        var comments: [String: [(block: Int, words: Range<Int>)]] = [:]
        for (n, block) in blocks.enumerated() where !block.comments.isEmpty {
            let starts = Self.characterStarts(block.text)
            for (comment, words) in block.comments { comments[comment, default: []].append((n, Self.characters(words, starts))) }
        }
        var seen: Set<String> = []
        for (n, run) in runs.enumerated() where n == 0 || run.comments != runs[n - 1].comments {
            for comment in run.comments where seen.insert(comment).inserted {
                let near = blocks.isEmpty ? base - 1 : base
                out.comments += comments[comment]?.map { WrittenComment(comment: comment, paragraph: base + $0.block, range: $0.words) }
                    ?? [WrittenComment(comment: comment, paragraph: near < 0 ? nil : near, range: nil)]
            }
        }

        let changes = Self.changes(in: runs)
        guard !changes.isEmpty else { return }
        let length = max(blocks.reduce(0) { $0 + $1.text.utf16.count }, Self.length(of: runs))
        let allowed = min(options.changeCharacters, changesLeft) - length * changes.count
        var effects = ChangeEffects(old: blocks.map(\.text), work: allowed)
        var placed: [[WrittenChange]] = []
        /// What `changes` do together, or nil where there is no work left.
        func effect(of changes: [String]) -> [WrittenChange]? {
            var ignored = ImportLosses()
            return effects.to(make(Set(changes), &ignored).map(\.text))?.map {
                WrittenChange(change: changes[0], joined: Array(changes.dropFirst()),
                              paragraph: base + $0.paragraph < 0 ? nil : base + $0.paragraph, effect: $0.effect)
            }
        }
        let isTried = changes.count <= options.changesTogether && allowed >= 0
        var isPlaced = isTried
        for change in changes where isPlaced {
            if let found = effect(of: [change]) { placed.append(found) } else { isPlaced = false }
        }
        let old = blocks.map(\.text)
        /// Whether two next to each other come out right in either order: a mark
        /// or a space between them may be written otherwise with both made.
        var sound: Set<[String]> = []
        func standApart(_ a: [WrittenChange], _ b: [WrittenChange]) -> Bool? {
            let all = (a + b).map { [$0.change] + $0.joined }
            let ids = [all[0], all[a.count]]
            guard !sound.contains(ids[0] + [""] + ids[1]) else { return true }
            if a.count == 1, b.count == 1, effects.standApart(a[0], b[0], in: (a[0].paragraph ?? -1) - base) {
                return effects.spend(length / 8) ? true : nil
            }
            guard effects.spend(3 * length) else { return nil }
            var ignored = ImportLosses()
            let both = make(Set(ids.joined()), &ignored).map(\.text)
            guard Self.made(b, after: Self.made(a, after: old, base, of: old), base, of: old) == both,
                  Self.made(a, after: Self.made(b, after: old, base, of: old), base, of: old) == both else { return false }
            sound.insert(ids[0] + [""] + ids[1])
            return true
        }
        /// By its first change. One such is no suggestion, so none is joined to it.
        var alone: [String: Bool] = [:]
        func isAlone(_ group: [WrittenChange]) -> Bool {
            guard let first = group.first else { return true }
            let key = ([first.change] + first.joined).joined(separator: " ")
            if let known = alone[key] { return known }
            let answer = group.contains { change in
                change.changesParagraphs(change.paragraph.flatMap { old.indices.contains($0 - base) ? old[$0 - base] : nil })
            }
            alone[key] = answer
            return answer
        }
        /// Those that undo each other, as where a word is taken out beside itself.
        var undone = 0
        while isPlaced, let together = Self.together(placed, except: isAlone, unless: standApart, or: &isPlaced) {
            var next: [[WrittenChange]] = []
            for group in together where isPlaced {
                guard group.count > 1 else { next.append(placed[group[0]]); continue }
                let all = group.flatMap { [placed[$0][0].change] + placed[$0][0].joined }
                guard effects.spend(length), let found = effect(of: all) else { isPlaced = false; break }
                if found.isEmpty { undone += all.count } else { next.append(found) }
            }
            placed = next
        }
        /// Changes that stand apart in pairs may still not all together: each
        /// paragraph's are made one after another, forwards and backwards, and
        /// where that is not the text that accepts them all, they are one.
        func joinedWhereTheyDiffer() {
            let offered = placed.filter { !isAlone($0) }.flatMap { $0 }
            let ids = offered.flatMap { [$0.change] + $0.joined }
            let paragraphs = Dictionary(grouping: offered, by: \.paragraph).filter { $0.value.count > 1 }
            guard !paragraphs.isEmpty else { return }
            // Not charged: one writing and a splice or two for each change, which
            // is within what placing them was already measured at.
            var ignored = ImportLosses()
            let all = make(Set(ids), &ignored).map(\.text)
            for (paragraph, mine) in paragraphs.sorted(by: { ($0.key ?? -1) < ($1.key ?? -1) }) {
                guard let n = paragraph.map({ $0 - base }), all.indices.contains(n) else { continue }
                let inOrder = mine.sorted { $0.start < $1.start }
                if Self.made(inOrder, after: old, base, of: old)?[n] == all[n],
                   Self.made(inOrder.reversed(), after: old, base, of: old)?[n] == all[n] { continue }
                let together = mine.flatMap { [$0.change] + $0.joined }
                guard effects.spend(length), let found = effect(of: together) else { isPlaced = false; return }
                func isJoined(_ group: [WrittenChange]) -> Bool { !isAlone(group) && group.contains { $0.paragraph == paragraph } }
                let at = placed.firstIndex(where: isJoined) ?? placed.endIndex
                placed.removeAll(where: isJoined)
                if found.isEmpty { undone += together.count } else { placed.insert(found, at: at) }
            }
        }
        if isPlaced { joinedWhereTheyDiffer() }
        if isPlaced {
            out.changes += placed.joined()
            if undone > 0 { out.losses.add(.changes, count: undone) }
        } else {
            // What was inserted is written nowhere; what was deleted still is.
            out.losses.add(.changes, count: changes.count, words: Self.insertedWords(in: runs))
        }
        // Told at once, they took nothing.
        if isTried { changesLeft -= length * changes.count + allowed - max(effects.left, 0) }
    }

    /// `changes` made one after another in `texts`, as the app makes them.
    private static func made(_ changes: [WrittenChange], after texts: [String]?, _ base: Int, of old: [String]) -> [String]? {
        guard var texts else { return nil }
        for change in changes {
            guard case .replace(let range, let with, let isWhole) = change.effect, let n = change.paragraph.map({ $0 - base }),
                  case .applied(let next) = SuggestionSplice.attempt(
                      suggestion: with, span: isWhole ? nil : SpanAnchorResolver.capture(in: old[n], range: range), to: texts[n])
            else { return nil }
            texts[n] = next
        }
        return texts
    }

    /// Which of `placed` go together because two of them overlap or do not
    /// `standApart`, in order; nil when none do.
    private static func together(
        _ placed: [[WrittenChange]], except isAlone: ([WrittenChange]) -> Bool,
        unless standApart: ([WrittenChange], [WrittenChange]) -> Bool?, or isPlaced: inout Bool
    ) -> [[Int]]? {
        var head = Array(placed.indices)
        func find(_ n: Int) -> Int {
            var n = n
            while head[n] != n { head[n] = head[head[n]]; n = head[n] }
            return n
        }
        var each: [(group: Int, change: WrittenChange, start: Int)] = []
        for (n, changes) in placed.enumerated() where !isAlone(changes) {
            for change in changes {
                if case .replace(let range, _, _) = change.effect { each.append((n, change, range.lowerBound)) }
            }
        }
        each.sort { ($0.change.paragraph ?? -1, $0.start, $0.group) < ($1.change.paragraph ?? -1, $1.start, $1.group) }
        // The one reaching furthest so far is the one the next can overlap.
        var furthest: (group: Int, change: WrittenChange)?
        var any = false
        for (group, change, _) in each {
            if let last = furthest, last.change.paragraph == change.paragraph, find(last.group) != find(group) {
                var goes = last.change.overlaps(change)
                if !goes {
                    guard let apart = standApart(placed[last.group], placed[group]) else { isPlaced = false; return nil }
                    goes = !apart
                }
                if goes {
                    any = true
                    let a = find(last.group), b = find(group)
                    head[max(a, b)] = min(a, b)
                }
            }
            if let last = furthest, last.change.paragraph == change.paragraph, change.end <= last.change.end { continue }
            furthest = (group, change)
        }
        guard any else { return nil }
        return Dictionary(grouping: placed.indices, by: find).values.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }

    /// Where each character of a text starts, in UTF-16.
    private static func characterStarts(_ text: String) -> [Int] {
        var at = 0
        return text.map { character in
            defer { at += character.utf16.count }
            return at
        }
    }

    /// A UTF-16 range as the whole characters it touches, counted.
    private static func characters(_ range: Range<Int>, _ starts: [Int]) -> Range<Int> {
        /// How many start before `offset`.
        func count(before offset: Int) -> Int {
            var lo = 0, hi = starts.count
            while lo < hi {
                let middle = (lo + hi) / 2
                if starts[middle] < offset { lo = middle + 1 } else { hi = middle }
            }
            return lo
        }
        return max(count(before: range.lowerBound + 1) - 1, 0)..<count(before: range.upperBound)
    }
}

/// What takes one list of written paragraphs to another.
private struct ChangeEffects {
    let old: [String]
    /// In characters gone through. Nothing more is worked out once it is spent.
    private(set) var left: Int
    private var originals: [Int: Original] = [:]

    init(old: [String], work: Int) {
        self.old = old
        left = work
    }

    mutating func spend(_ characters: Int) -> Bool {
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

    /// Whether two changes of paragraph `n` plainly have nothing to do with each
    /// other, which spares writing it with both: no marks or line ends in it or
    /// them, some small letter between them, and each one's words nowhere else,
    /// the other made or not. False says nothing.
    func standApart(_ one: WrittenChange, _ other: WrittenChange, in n: Int) -> Bool {
        guard let original = originals[n], original.isPlain, !original.hasMarks,
              case .replace(let r1, let w1, false) = one.effect, case .replace(let r2, let w2, false) = other.effect else { return false }
        let (a, b) = r1.lowerBound < r2.lowerBound ? ((range: r1, with: w1), (range: r2, with: w2)) : ((range: r2, with: w2), (range: r1, with: w1))
        let text = original.characters
        guard a.range.upperBound <= b.range.lowerBound,
              text[a.range.upperBound..<b.range.lowerBound].contains(where: \.isLowercase),
              !Original.hasMarks(a.with), !Original.hasMarks(b.with),
              original.places(of: a.range) == 1, original.places(of: b.range) == 1 else { return false }
        /// Whether making `made` gives the words of `range` a second place.
        func repeats(_ range: Range<Int>, with made: (range: Range<Int>, with: String)) -> Bool {
            let near = String(text[max(made.range.lowerBound - range.count - 1, 0)..<made.range.lowerBound]) + made.with
                + String(text[made.range.upperBound..<min(made.range.upperBound + range.count + 1, text.count)])
            return SpanText.normalize(near).contains(SpanText.normalize(String(text[range])))
        }
        guard !repeats(a.range, with: b), !repeats(b.range, with: a) else { return false }
        // Nor may either be long enough to be taken for the whole paragraph.
        let sides = [a.range.lowerBound, text.count - b.range.upperBound].filter { $0 > 0 }
            + [b.range.lowerBound - a.range.lowerBound, b.range.upperBound - a.range.upperBound].map { $0 - max(a.range.count, b.range.count) }
        return max(a.with.count, b.with.count) + 2 < sides.min() ?? 0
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
        /// Anything a writer may write otherwise for what stands beside it.
        let hasMarks: Bool
        /// The text as quotes are matched, a number for each different character.
        private let matched: [Int32]
        /// Where in `matched` each character starts, and the end.
        private let starts: [Int]
        private let firstWord: Int, lastWord: Int

        init(_ text: String) {
            self.text = text
            characters = Array(text)
            hasMarks = Self.hasMarks(text)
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

        static func hasMarks(_ text: String) -> Bool {
            var wasSpace = false
            for scalar in text.unicodeScalars {
                let isSpace = scalar.properties.isWhitespace
                if isSpace, wasSpace || scalar != " " { return true }
                if "*_`~[]\\<>#@=|".unicodeScalars.contains(scalar) { return true }
                wasSpace = isSpace
            }
            return false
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
