import Foundation

/// Flattened result of scanning asterisk emphasis in one string.
/// `runs` are non-overlapping content ranges (markers excluded), each carrying
/// the CUMULATIVE traits active there. `markers` are the asterisk ranges to
/// fade/hide. Doing the flattening here — once, centrally — means no renderer
/// needs composition logic or marker-length arithmetic.
public struct EmphasisScan: Sendable, Equatable {
    public struct Run: Sendable, Equatable {
        public let range: NSRange
        public let traits: EmphasisTraits
        public init(range: NSRange, traits: EmphasisTraits) {
            self.range = range; self.traits = traits
        }
    }
    public let runs: [Run]
    public let markers: [NSRange]
    /// Each entry is the 1-char range of a backslash that escaped a following
    /// delimiter (`*`, `~`, `_`, `` ` ``, or `\`). The escaped char renders
    /// literal; callers strip/fade the backslash uniformly. Defaulted so
    /// existing constructions keep compiling.
    public let escapes: [NSRange]
    public init(runs: [Run], markers: [NSRange], escapes: [NSRange] = []) {
        self.runs = runs; self.markers = markers; self.escapes = escapes
    }
}

/// The single source of truth for what asterisk emphasis means
/// (`*italic*`, `**bold**`, `***both***`, plus nesting). Asterisk-only by
/// design: underscore is emphasis in Markdown but underline in Fountain, so it
/// is each grammar's own concern. Unbalanced/pathological runs render literal.
///
/// Opt-in `~~strikethrough~~` (GFM) is enabled per call via `Options` — prose
/// surfaces pass it; Fountain does NOT (`~` is a lyric marker there). Backslash
/// escapes (`\*`, `\~`, …) are always honored: an escaped delimiter is literal.
public enum InlineEmphasisScanner {

    public struct Options: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        /// Recognize `~~x~~` as `.strikethrough`. Prose surfaces pass this;
        /// Fountain surfaces do NOT (tildes stay literal there — `~` is lyric).
        public static let strikethrough = Options(rawValue: 1 << 0)
    }

    public static func scan(_ text: NSString, options: Options = []) -> EmphasisScan {
        let n = text.length
        let star: UInt16 = 42     // '*'
        let tilde: UInt16 = 126   // '~'
        let backslash: UInt16 = 92
        // Chars a backslash can escape for this grammar. `*`/`~` matter to the
        // scanner directly; `_`/`` ` ``/`\` are reported so callers strip
        // escapes uniformly even though the scanner ignores those delimiters.
        let escapable: Set<UInt16> = [42, 126, 95, 96, 92] // * ~ _ ` \

        // 0. Escape pre-pass. A `\` immediately before an escapable char
        //    neutralizes that char (records the backslash, marks the following
        //    index as consumed, skips both). `\` before anything else is plain.
        var escapes: [NSRange] = []
        var escaped = Set<Int>()
        var e = 0
        while e < n {
            if text.character(at: e) == backslash,
               e + 1 < n, escapable.contains(text.character(at: e + 1)) {
                escapes.append(NSRange(location: e, length: 1))
                escaped.insert(e + 1)
                e += 2
            } else {
                e += 1
            }
        }

        // 1. Collect delimiter runs (contiguous same-char, escaped chars excluded
        //    so an escaped delimiter breaks the run). Tildes only when enabled,
        //    and only runs of length >= 2 participate (GFM `~~`).
        struct DelimRun { let location: Int; let length: Int; let kind: UInt16 }
        var delimRuns: [DelimRun] = []
        func collect(_ ch: UInt16, minLength: Int) {
            var i = 0
            while i < n {
                if text.character(at: i) == ch && !escaped.contains(i) {
                    let start = i
                    while i < n && text.character(at: i) == ch && !escaped.contains(i) { i += 1 }
                    if i - start >= minLength {
                        delimRuns.append(DelimRun(location: start, length: i - start, kind: ch))
                    }
                } else {
                    i += 1
                }
            }
        }
        collect(star, minLength: 1)
        if options.contains(.strikethrough) { collect(tilde, minLength: 2) }
        if delimRuns.isEmpty {
            return EmphasisScan(runs: [], markers: [], escapes: escapes)
        }
        delimRuns.sort { $0.location < $1.location }

        // 2. Flanking (whitespace-based; punctuation-adjacent emphasis is
        //    out of scope). A string edge counts as whitespace.
        func isSpace(_ idx: Int) -> Bool {
            guard idx >= 0 && idx < n else { return true }
            let c = text.character(at: idx)
            return c == 32 || c == 9 || c == 10 || c == 13
        }
        struct Delim {
            let location: Int
            let original: Int
            let canOpen: Bool
            let canClose: Bool
            let kind: UInt16
        }
        let delims: [Delim] = delimRuns.map { r in
            let leftFlanking = !isSpace(r.location + r.length) // non-space after
            let rightFlanking = !isSpace(r.location - 1)       // non-space before
            return Delim(location: r.location, original: r.length,
                         canOpen: leftFlanking, canClose: rightFlanking,
                         kind: r.kind)
        }

        // 3. Delimiter-stack matching. Closers only match openers of the SAME
        //    kind. Asterisk pairing consumes 1 or 2 (italic/bold); tilde pairing
        //    always consumes exactly 2 and requires >= 2 on both sides
        //    (strikethrough).
        struct Pair { let opener: Int; let closer: Int; let use: Int }

        /// CommonMark's rule of three: `**` inside `*a**b*` pairs with neither
        /// side, so it is text.
        func isBarred(_ opener: Delim, _ closer: Delim) -> Bool {
            (opener.canClose || closer.canOpen)
                && (opener.original + closer.original) % 3 == 0 && opener.original % 3 != 0
        }

        /// The stars and tildes that pair, each closer's innermost pair first.
        /// `asCommonMark` pairs the stars alone, by its rules.
        func pairs(asCommonMark: Bool) -> [Pair] {
            var out: [Pair] = []
            var remaining = delims.map(\.original)
            var canOpen = delims.map(\.canOpen)
            for closer in delims.indices where delims[closer].canClose {
                let kind = delims[closer].kind
                if asCommonMark, kind != star { continue }
                var opener = closer - 1
                while opener >= 0, remaining[closer] > 0 {
                    let least = min(remaining[opener], remaining[closer])
                    guard delims[opener].kind == kind, canOpen[opener], least >= (kind == tilde ? 2 : 1),
                          !asCommonMark || !isBarred(delims[opener], delims[closer]) else {
                        opener -= 1; continue
                    }
                    let use = min(least, 2)
                    out.append(Pair(opener: opener, closer: closer, use: use))
                    remaining[opener] -= use
                    remaining[closer] -= use
                    if asCommonMark {
                        for between in (opener + 1)..<closer where delims[between].kind == star { canOpen[between] = false }
                    }
                }
            }
            return out
        }

        /// Bold and italic between each run and the next.
        func looks(_ pairs: [Pair]) -> [EmphasisTraits] {
            var bold = [Int](repeating: 0, count: delims.count), italic = bold
            for pair in pairs where delims[pair.opener].kind == star {
                if pair.use == 2 { bold[pair.opener] += 1; bold[pair.closer] -= 1 }
                else { italic[pair.opener] += 1; italic[pair.closer] -= 1 }
            }
            var (bolds, italics) = (0, 0)
            return delims.indices.map { run in
                bolds += bold[run]
                italics += italic[run]
                var look: EmphasisTraits = []
                if bolds > 0 { look.insert(.bold) }
                if italics > 0 { look.insert(.italic) }
                return look
            }
        }

        // The pairing above has no rule of three, and manuscripts are read by
        // it. Where one run of stars both closes and opens, which stars are
        // marks is CommonMark's to say: `*a***b**` hides every one, `*a**b*`
        // keeps its two. But only over a stretch whose words look the same
        // either way; any other is left just as it was.
        var paired = pairs(asCommonMark: false)
        /// Runs whose opening marks are placed as if they had closed nothing:
        /// each mark hidden twice leaves another in sight.
        var overlapping = Set(delims.indices.filter { delims[$0].kind == tilde })
        let starPairs = paired.filter { delims[$0.opener].kind == star }
        let joining = Set(starPairs.map(\.opener)).intersection(starPairs.map(\.closer))
        if !joining.isEmpty {
            // The first and last run of each stretch that pairs hold together.
            var stretches: [ClosedRange<Int>] = []
            for pair in starPairs.sorted(by: { $0.opener < $1.opener }) {
                if let last = stretches.last, pair.opener <= last.upperBound {
                    stretches[stretches.count - 1] = last.lowerBound...max(last.upperBound, pair.closer)
                } else {
                    stretches.append(pair.opener...pair.closer)
                }
            }
            var stretch = [Int?](repeating: nil, count: delims.count)
            for (n, runs) in stretches.enumerated() { for run in runs { stretch[run] = n } }

            let asCommonMark = pairs(asCommonMark: true)
            var reread = Set(joining.compactMap { stretch[$0] })
            for pair in asCommonMark where stretch[pair.opener] != stretch[pair.closer] {
                for run in [pair.opener, pair.closer] { if let n = stretch[run] { reread.remove(n) } }
            }
            let (ours, theirs) = (looks(paired), looks(asCommonMark))
            for n in reread where stretches[n].dropLast().contains(where: { ours[$0] != theirs[$0] }) { reread.remove(n) }

            func isReread(_ run: Int) -> Bool { stretch[run].map(reread.contains) ?? false }
            paired.removeAll { delims[$0.opener].kind == star && isReread($0.opener) }
            paired += asCommonMark.filter { isReread($0.opener) }
            overlapping.formUnion(joining.filter { !isReread($0) })
        }

        // Emit nested spans (content may cover inner markers — excluded at
        // flatten time) and collect every consumed delimiter.
        struct Emph { let range: NSRange; let trait: EmphasisTraits }
        var emphases: [Emph] = []
        var markerRanges: [NSRange] = []
        var closed = [Int](repeating: 0, count: delims.count)
        var opened = closed
        for pair in paired {
            let opener = delims[pair.opener], closer = delims[pair.closer]
            // A run closes with its LEFTMOST marks and opens with its RIGHTMOST.
            let openerEnd = opener.location + opener.original
            let taken = opened[pair.opener] + (overlapping.contains(pair.opener) ? closed[pair.opener] : 0)
            markerRanges.append(NSRange(location: openerEnd - taken - pair.use, length: pair.use))
            markerRanges.append(NSRange(location: closer.location + closed[pair.closer], length: pair.use))
            opened[pair.opener] += pair.use
            closed[pair.closer] += pair.use

            // Content spans from the opener run's far-right edge to the closer
            // run's far-left edge (full-run edges — inner markers get excluded
            // when we flatten).
            if closer.location > openerEnd {
                emphases.append(Emph(
                    range: NSRange(location: openerEnd, length: closer.location - openerEnd),
                    trait: opener.kind == tilde ? .strikethrough : pair.use == 2 ? .bold : .italic))
            }
        }

        // 4. Flatten: accumulate cumulative traits per index, drop marker
        //    indices, coalesce into runs.
        var perIndex = [EmphasisTraits](repeating: [], count: n)
        for em in emphases {
            for idx in em.range.location ..< (em.range.location + em.range.length) {
                perIndex[idx].insert(em.trait)
            }
        }
        var markerSet = Set<Int>()
        for m in markerRanges {
            for idx in m.location ..< (m.location + m.length) { markerSet.insert(idx) }
        }

        var runs: [EmphasisScan.Run] = []
        var idx = 0
        while idx < n {
            if markerSet.contains(idx) || perIndex[idx].isEmpty { idx += 1; continue }
            let start = idx
            let traits = perIndex[idx]
            while idx < n, !markerSet.contains(idx), perIndex[idx] == traits { idx += 1 }
            runs.append(EmphasisScan.Run(
                range: NSRange(location: start, length: idx - start), traits: traits))
        }

        // Coalesce adjacent marker indices into clean ranges (e.g. *** -> one span).
        let sortedMarkers = markerSet.sorted()
        var markers: [NSRange] = []
        var m = 0
        while m < sortedMarkers.count {
            let start = sortedMarkers[m]
            var end = start
            while m + 1 < sortedMarkers.count, sortedMarkers[m + 1] == end + 1 {
                end = sortedMarkers[m + 1]; m += 1
            }
            markers.append(NSRange(location: start, length: end - start + 1))
            m += 1
        }

        return EmphasisScan(runs: runs, markers: markers, escapes: escapes)
    }
}
