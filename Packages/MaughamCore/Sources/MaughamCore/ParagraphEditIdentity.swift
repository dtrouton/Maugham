import Foundation

/// One edit the editor committed, as its delegate let it through.
public struct CommittedEdit: Equatable, Sendable {
    /// UTF-16 offsets into the text before THIS edit (after the edits before
    /// it in the same delivery).
    public var range: Range<Int>
    public var replacement: String
    public var act: Act

    public enum Act: Equatable, Sendable {
        case typing
        case undo
        case redo
        case paste(token: String?)
        case cut(token: String)
        /// A rewrite that keeps every paragraph where it was. With an equal
        /// paragraph count before and after, identity is positional.
        case inPlace
    }

    public init(range: Range<Int>, replacement: String, act: Act) {
        self.range = range
        self.replacement = replacement
        self.act = act
    }
}

/// Why a delivery's identity was not chosen from its edits. A fallback runs
/// only through one of these, and is counted by it (counts only, never words).
public enum IdentityFallback {
    public enum Reason: String, CaseIterable, Sendable, Error {
        /// The text changed and no edit was reported.
        case noReport
        /// The edits, applied in order to the text before, do not reproduce
        /// the text after (or a range lies outside the text it applies to).
        case inconsistent
        /// The paragraphs before do not describe the text before.
        case staleBaseline
        /// The re-split of the edited window disagrees with `ParagraphParser`.
        case parserDisagrees
        /// An act this build cannot choose identity for.
        case unsupportedAct
    }
}

public enum ParagraphEditIdentity {
    public struct Paragraph: Equatable, Sendable {
        public var id: String
        public var text: String
        public init(id: String, text: String) {
            self.id = id
            self.text = text
        }
    }

    public enum Slot: Equatable, Sendable {
        case kept(String)
        case returned(String)
        case new
    }

    /// A paragraph that is gone whose words now stand inside `into`.
    public struct Join: Equatable, Sendable {
        public var from: String
        public var into: String
        public init(from: String, into: String) {
            self.from = from
            self.into = into
        }
    }

    /// The new paragraph at `slots[newIndex]` carries words that were
    /// `from`'s (which kept its identity in an earlier paragraph).
    public struct Split: Equatable, Sendable {
        public var from: String
        public var newIndex: Int
        public init(from: String, newIndex: Int) {
            self.from = from
            self.newIndex = newIndex
        }
    }

    public struct Outcome: Equatable, Sendable {
        /// One per paragraph of the text after, in order.
        public var slots: [Slot]
        /// In the order of the paragraphs before.
        public var absorbed: [Join]
        /// In the order of `newIndex`.
        public var split: [Split]
        public init(slots: [Slot], absorbed: [Join], split: [Split]) {
            self.slots = slots
            self.absorbed = absorbed
            self.split = split
        }
    }

    /// What earlier deliveries left for later ones (undo/redo, cut markers,
    /// held lines). Empty in this build.
    public struct Memory: Sendable {
        public init() {}
    }

    /// The one function that chooses paragraph identity from the edits the
    /// writer made; it never compares words.
    ///
    /// `before` must be the paragraphs of `beforeText`, in order; `edits`,
    /// applied in order to `beforeText`, must give `afterText` exactly, or
    /// the delivery falls back by a named reason. Identity is read from which
    /// paragraph each surviving unit came from (`EditIdentityModel`'s header
    /// states the conventions; the generated suite holds this to them):
    /// only a window one paragraph either side of the edits is re-split; a
    /// paragraph there takes the first paragraph-before among its units that
    /// no earlier one took, so the first half of a split keeps the id and the
    /// upper paragraph of a join survives (the lower is `absorbed`); typing
    /// over a range carries the first paragraph it replaced, a pure insertion
    /// carries none; a paragraph with nothing left to take is `.new`, and a
    /// new one holding another's words is a `split` from it. When every edit
    /// is `.inPlace` and the count is unchanged, identity is positional.
    /// Several edits in one delivery compose in order, and the text is
    /// re-split once. Cost: one pass over each text to find paragraph
    /// boundaries and check the edits; all identity work scales with the
    /// edited window.
    public static func choose(before: [Paragraph], beforeText: String, edits: [CommittedEdit],
                              afterText: String, preservesHeldBlankLines: Bool,
                              memory: inout Memory) -> Result<Outcome, IdentityFallback.Reason> {
        choose(before: before, beforeText: beforeText, edits: edits, afterText: afterText,
               preservesHeldBlankLines: preservesHeldBlankLines, memory: &memory,
               windowSplitter: { ParagraphSpans.spans($0, in: $1, preservesHeldBlankLines: $2) })
    }

    /// Splits `units[bounds]` into paragraphs; a test seam for the
    /// `.parserDisagrees` check (production passes `ParagraphSpans.spans`).
    typealias WindowSplitter = ([UInt16], Range<Int>, Bool) -> [ParagraphSpans.Span]

    static func choose(before: [Paragraph], beforeText: String, edits: [CommittedEdit],
                       afterText: String, preservesHeldBlankLines held: Bool,
                       memory: inout Memory, windowSplitter: WindowSplitter) -> Result<Outcome, IdentityFallback.Reason> {
        let old = Array(beforeText.utf16)
        let new = Array(afterText.utf16)
        let spans = ParagraphSpans.spans(old, in: 0..<old.count, preservesHeldBlankLines: held, makingText: false)
        guard spans.count == before.count else { return .failure(.staleBaseline) }
        let keptAll = Outcome(slots: before.map { .kept($0.id) }, absorbed: [], split: [])
        guard !edits.isEmpty else { return old == new ? .success(keptAll) : .failure(.noReport) }

        // Rule 0: compose the edits in order inside one dirty region, never
        // copying the text outside it. The region is `old[bLo..<bHi]`
        // replaced by `region`; `regionTags` carries, per unit, the index of
        // the paragraph before that owned it (-1: none; inserted units carry
        // none, a replacement carries the first tag it replaced).
        let owner = TagReader(spans: spans)
        var bLo = 0, bHi = 0, started = false
        var region: [UInt16] = [], regionTags: [Int32] = []
        for edit in edits {
            let currentLength = old.count - (bHi - bLo) + region.count
            let l = edit.range.lowerBound, e = edit.range.upperBound
            guard l >= 0, l <= e, e <= currentLength else { return .failure(.inconsistent) }
            if !started { bLo = l; bHi = l; started = true }
            if l < bLo {
                region.insert(contentsOf: old[l..<bLo], at: 0)
                regionTags.insert(contentsOf: owner.tags(l..<bLo), at: 0)
                bLo = l
            }
            let regionEnd = bLo + region.count
            if e > regionEnd {
                let grow = e - regionEnd
                region.append(contentsOf: old[bHi..<(bHi + grow)])
                regionTags.append(contentsOf: owner.tags(bHi..<(bHi + grow)))
                bHi += grow
            }
            let a = l - bLo, b = e - bLo
            let inherited = regionTags[a..<b].first { $0 >= 0 } ?? -1
            let inserted = Array(edit.replacement.utf16)
            region.replaceSubrange(a..<b, with: inserted)
            regionTags.replaceSubrange(a..<b, with: repeatElement(inherited, count: inserted.count))
        }
        guard new.count == old.count - (bHi - bLo) + region.count,
              sameUnits(new, 0, old, 0, bLo),
              sameUnits(new, bLo, region, 0, region.count),
              sameUnits(new, bLo + region.count, old, bHi, old.count - bHi)
        else { return .failure(.inconsistent) }

        // Rule 1: re-split only a window of one paragraph either side of
        // the paragraphs the edits reached; outside it every paragraph is
        // where it was and keeps its id.
        let count = spans.count
        var lowIdx = 0, highIdx = count - 1
        if count > 0 {
            let i0 = owner.firstEnding(atOrAfter: bLo) ?? count - 1
            let i1 = owner.lastStarting(atOrBefore: bHi) ?? 0
            lowIdx = max(0, i0 - 1)
            highIdx = min(count - 1, max(i0, i1) + 1)
        }
        let lo = (count == 0 || lowIdx == 0) ? 0 : spans[lowIdx].range.lowerBound
        let hi = (count == 0 || highIdx == count - 1) ? old.count : spans[highIdx].range.upperBound
        // The window holds the region by construction; were it ever not to,
        // the split cannot be trusted, so it falls back rather than trap.
        guard lo <= bLo, bHi <= hi else { return .failure(.parserDisagrees) }
        if count > 0 {
            for i in lowIdx...highIdx
            where !ParagraphSpans.joinedText(old, spans[i].range).utf16.elementsEqual(before[i].text.utf16) {
                return .failure(.staleBaseline)
            }
        }
        let window = Array(old[lo..<bLo]) + region + Array(old[bHi..<hi])
        let windowTags = owner.tags(lo..<bLo) + regionTags + owner.tags(bHi..<hi)
        let pieces = windowSplitter(window, 0..<window.count, held)
        let reference = ParagraphParser.parse(String(decoding: window, as: UTF16.self),
                                              preservesHeldBlankLines: held)
        guard reference.map(\.text) == pieces.map(\.text) else { return .failure(.parserDisagrees) }

        let prefix = lowIdx
        let suffix = count == 0 ? 0 : count - 1 - highIdx
        if edits.allSatisfy({ $0.act == .inPlace }), prefix + pieces.count + suffix == count {
            return .success(keptAll)
        }

        // Rules 2 and 5: each paragraph in the window takes the first
        // paragraph-before among its units that no earlier one took (the
        // first half of a split, the upper paragraph of a join); one with
        // none left is new.
        var taken = Set<Int32>()
        var claims: [Int32?] = []
        var firstTags: [Int32?] = []
        var holds: [Set<Int32>] = []
        for piece in pieces {
            var seen = Set<Int32>()
            var ordered: [Int32] = []
            for t in windowTags[piece.range] where t >= 0 && !seen.contains(t) {
                seen.insert(t)
                ordered.append(t)
            }
            let claim = ordered.first { !taken.contains($0) }
            if let claim { taken.insert(claim) }
            claims.append(claim)
            firstTags.append(ordered.first)
            holds.append(seen)
        }
        var slots: [Slot] = before[0..<prefix].map { .kept($0.id) }
        slots += claims.map { $0.map { .kept(before[Int($0)].id) } ?? .new }
        if suffix > 0 { slots += before[(highIdx + 1)...].map { .kept($0.id) } }

        var absorbed: [Join] = []
        if count > 0 {
            for k in Int32(lowIdx)...Int32(highIdx) where !taken.contains(k) {
                // A paragraph holding an untaken one's units always took a
                // paragraph itself (it could have taken this one).
                guard let j = holds.firstIndex(where: { $0.contains(k) }), let into = claims[j] else { continue }
                absorbed.append(Join(from: before[Int(k)].id, into: before[Int(into)].id))
            }
        }
        var split: [Split] = []
        for (j, claim) in claims.enumerated() where claim == nil {
            if let t = firstTags[j] { split.append(Split(from: before[Int(t)].id, newIndex: prefix + j)) }
        }
        return .success(Outcome(slots: slots, absorbed: absorbed, split: split))
    }

    /// `a[aFrom..<aFrom+n] == b[bFrom..<bFrom+n]`, unit for unit.
    private static func sameUnits(_ a: [UInt16], _ aFrom: Int, _ b: [UInt16], _ bFrom: Int, _ n: Int) -> Bool {
        guard n > 0 else { return true }
        guard aFrom + n <= a.count, bFrom + n <= b.count else { return false }
        return a.withUnsafeBufferPointer { pa in
            b.withUnsafeBufferPointer { pb in
                memcmp(pa.baseAddress! + aFrom, pb.baseAddress! + bFrom, n * MemoryLayout<UInt16>.stride) == 0
            }
        }
    }

    /// Which paragraph before owns a unit of the text before.
    private struct TagReader {
        let spans: [ParagraphSpans.Span]

        /// The first paragraph ending at or after `offset`.
        func firstEnding(atOrAfter offset: Int) -> Int? {
            var lo = 0, hi = spans.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if spans[mid].range.upperBound >= offset { hi = mid } else { lo = mid + 1 }
            }
            return lo < spans.count ? lo : nil
        }

        /// The last paragraph starting at or before `offset`.
        func lastStarting(atOrBefore offset: Int) -> Int? {
            var lo = 0, hi = spans.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if spans[mid].range.lowerBound <= offset { lo = mid + 1 } else { hi = mid }
            }
            return lo > 0 ? lo - 1 : nil
        }

        func tags(_ r: Range<Int>) -> [Int32] {
            var out = [Int32](repeating: -1, count: r.count)
            guard !r.isEmpty else { return out }
            var lo = 0, hi = spans.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if spans[mid].range.upperBound > r.lowerBound { hi = mid } else { lo = mid + 1 }
            }
            var i = lo
            while i < spans.count, spans[i].range.lowerBound < r.upperBound {
                let s = max(spans[i].range.lowerBound, r.lowerBound), e = min(spans[i].range.upperBound, r.upperBound)
                for p in s..<e { out[p - r.lowerBound] = Int32(i) }
                i += 1
            }
            return out
        }
    }
}
