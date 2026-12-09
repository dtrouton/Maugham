import Foundation

/// Stateless re-find of a SpanAnchor within a paragraph's *display* text.
/// Recomputed on every derive/render; never persisted-and-mutated.
public enum SpanAnchorResolver {
    /// Returns a grapheme-offset range into `text`, or nil if the span is lost (stale).
    public static func resolve(anchor: SpanAnchor, in text: String) -> Range<Int>? {
        guard !anchor.quote.isEmpty else { return nil } // empty == paragraph-level

        let rawCount = text.count
        let (nChars, rawIndexForNormalized) = SpanText.normalizeWithMap(text)
        let nQuote = Array(SpanText.normalize(anchor.quote))
        guard !nQuote.isEmpty else { return nil }

        // Tier 1: exact (normalized) occurrences.
        let occ = occurrences(of: nQuote, in: nChars)
        if !occ.isEmpty {
            let best = disambiguate(occ, anchor: anchor, normalized: nChars)
            return mapNormalizedRangeToRaw(best, map: rawIndexForNormalized, rawCount: rawCount)
        }
        // Tier 2: fuzzy window (lenient). Reuse ShingleMatcher bigram overlap.
        if let fuzzy = fuzzyWindow(quote: nQuote, in: nChars, anchor: anchor) {
            return mapNormalizedRangeToRaw(fuzzy, map: rawIndexForNormalized, rawCount: rawCount)
        }
        return nil
    }

    /// **Where the quoted words themselves stand**, or nil: `resolve`'s first
    /// tier alone (normalized, so a respaced or re-quoted copy counts), never
    /// its fuzzy window. Anything that WRITES at the range asks this
    /// (RULING-5: Maugham never guesses where an AI-authored change belongs);
    /// `resolve` is for showing a note near where it was. The fuzzy window
    /// scores a window shorter than the quote by the window's own bigrams,
    /// so "ke" in "keeps" is a full match for "key" (#169).
    public static func resolveExact(anchor: SpanAnchor, in text: String) -> Range<Int>? {
        guard !anchor.quote.isEmpty else { return nil }
        let (nChars, rawIndexForNormalized) = SpanText.normalizeWithMap(text)
        let nQuote = Array(SpanText.normalize(anchor.quote))
        guard !nQuote.isEmpty else { return nil }
        let occ = occurrences(of: nQuote, in: nChars)
        guard !occ.isEmpty else { return nil }
        return mapNormalizedRangeToRaw(
            disambiguate(occ, anchor: anchor, normalized: nChars),
            map: rawIndexForNormalized, rawCount: text.count)
    }

    /// Build an anchor for a selected grapheme range in `text`.
    public static func capture(in text: String, range: Range<Int>, contextLength: Int = 24) -> SpanAnchor {
        let chars = Array(text)
        let lo = max(0, min(range.lowerBound, chars.count))
        let hi = max(lo, min(range.upperBound, chars.count))
        let quote = String(chars[lo..<hi])
        let preLo = max(0, lo - contextLength)
        let sufHi = min(chars.count, hi + contextLength)
        let prefix = String(chars[preLo..<lo])
        let suffix = String(chars[hi..<sufHi])
        return SpanAnchor(quote: quote, prefix: prefix, suffix: suffix, posHint: lo)
    }

    static let fuzzyThreshold = 0.6
    static let fuzzyMargin = 0.1

    static func fuzzyWindow(quote: [Character], in hay: [Character], anchor: SpanAnchor) -> Range<Int>? {
        guard !quote.isEmpty, hay.count >= 2 else { return nil }
        let qBigrams = ShingleMatcher.bigrams(of: String(quote))
        let qLen = quote.count
        let lengths = Set([qLen, max(1, qLen - 1), qLen + 1, max(1, qLen - 2), qLen + 2]).sorted()
        // Every window of every length is scored, in this order. The scores
        // come from one pass per length (`RollingBigrams`) where the text
        // allows it: building each window's bigram set from scratch made a
        // note whose quote had been edited away cost the paragraph's length
        // times the quote's, on every derive of the document.
        let rolling = RollingBigrams(hay: hay, quoteBigrams: qBigrams)
        var scored: [(range: Range<Int>, score: Double)] = []
        for len in lengths where len <= hay.count {
            if let rolling, len >= 2 {
                rolling.eachScore(length: len) { start, score in
                    scored.append((start..<start+len, score))
                }
                continue
            }
            for start in 0...(hay.count - len) {
                let window = String(hay[start..<start+len])
                let score = ShingleMatcher.bigramOverlap(ShingleMatcher.bigrams(of: window), qBigrams)
                scored.append((start..<start+len, score))
            }
        }
        let ranked = scored.sorted { $0.score > $1.score }
        guard let best = ranked.first, best.score >= fuzzyThreshold else { return nil }
        if let runnerUp = ranked.dropFirst().first(where: { !$0.range.overlaps(best.range) }),
           best.score - runnerUp.score < fuzzyMargin {
            let nearBest = ranked.filter { best.score - $0.score < fuzzyMargin }
            return nearBest.min(by: { abs($0.range.lowerBound - anchor.posHint) < abs($1.range.lowerBound - anchor.posHint) })?.range
        }
        return best.range
    }

    /// **Every window's bigram overlap with the quote, in one pass per window
    /// length.** The same number `ShingleMatcher.bigramOverlap(bigrams(of:
    /// window), quoteBigrams)` answers for each window, computed by sliding:
    /// the window's bigrams are counted as one enters and one leaves.
    ///
    /// Nil where a window's lowercased text is not simply its characters
    /// lowercased one by one (a character whose lowercase is not one
    /// character, or a capital sigma, whose lowercase can depend on what
    /// follows it): the caller scores those windows the long way.
    struct RollingBigrams {
        /// The bigram starting at each position of the text, as an index into
        /// the text's distinct bigrams.
        private let ids: [Int]
        private let inQuote: [Bool]
        private let quoteCount: Int

        init?(hay: [Character], quoteBigrams: Set<String>) {
            var lowered: [Character] = []
            lowered.reserveCapacity(hay.count)
            for character in hay {
                if character.unicodeScalars.contains(where: { $0.value == 0x03A3 }) { return nil }
                let lower = String(character).lowercased()
                guard lower.count == 1, let only = lower.first else { return nil }
                lowered.append(only)
            }
            guard lowered.count >= 2, Array(String(hay).lowercased()) == lowered else { return nil }
            var index: [String: Int] = [:]
            var ids: [Int] = []
            var inQuote: [Bool] = []
            ids.reserveCapacity(lowered.count - 1)
            for i in 0..<(lowered.count - 1) {
                let bigram = String(lowered[i...i+1])
                if let known = index[bigram] {
                    ids.append(known)
                } else {
                    index[bigram] = inQuote.count
                    ids.append(inQuote.count)
                    inQuote.append(quoteBigrams.contains(bigram))
                }
            }
            self.ids = ids
            self.inQuote = inQuote
            self.quoteCount = quoteBigrams.count
        }

        /// `body(start, score)` for each window of `length` characters, by
        /// ascending start. `length` is at least 2 and at most the text's.
        func eachScore(length: Int, _ body: (Int, Double) -> Void) {
            let width = length - 1          // bigrams in a window
            guard width >= 1, width <= ids.count else { return }
            var counts = [Int](repeating: 0, count: inQuote.count)
            var distinct = 0, shared = 0
            for i in 0..<width {
                let id = ids[i]
                if counts[id] == 0 { distinct += 1; if inQuote[id] { shared += 1 } }
                counts[id] += 1
            }
            // `bigramOverlap`'s arithmetic; a window is never empty.
            body(0, quoteCount == 0 ? 0.0 : Double(shared) / Double(min(distinct, quoteCount)))
            var start = 1
            while start + width <= ids.count {
                let leaving = ids[start - 1]
                counts[leaving] -= 1
                if counts[leaving] == 0 { distinct -= 1; if inQuote[leaving] { shared -= 1 } }
                let entering = ids[start + width - 1]
                if counts[entering] == 0 { distinct += 1; if inQuote[entering] { shared += 1 } }
                counts[entering] += 1
                body(start, quoteCount == 0 ? 0.0 : Double(shared) / Double(min(distinct, quoteCount)))
                start += 1
            }
        }
    }

    static func occurrences(of needle: [Character], in hay: [Character]) -> [Range<Int>] {
        guard needle.count <= hay.count, !needle.isEmpty else { return [] }
        var result: [Range<Int>] = []
        for start in 0...(hay.count - needle.count) {
            if hay[start..<start+needle.count].elementsEqual(needle) {
                result.append(start..<start+needle.count)
            }
        }
        return result
    }

    /// Pick the occurrence whose surrounding context best matches prefix/suffix,
    /// breaking ties by proximity to posHint.
    ///
    /// Context matching is whitespace-tolerant: both the text-side slice and the
    /// stored prefix/suffix are run through `SpanText.normalize` (the SAME
    /// function), so their internal spaces align and a boundary space that
    /// `normalize` trims from the prefix/suffix can no longer defeat the match.
    /// The prefix is scored by the longest common SUFFIX between the normalized
    /// text-before-occurrence and the normalized prefix; the suffix by the
    /// longest common PREFIX between the normalized text-after-occurrence and the
    /// normalized suffix.
    static func disambiguate(_ occ: [Range<Int>], anchor: SpanAnchor, normalized: [Character]) -> Range<Int> {
        if occ.count == 1 { return occ[0] }
        let nPrefix = Array(SpanText.normalize(anchor.prefix))
        let nSuffix = Array(SpanText.normalize(anchor.suffix))
        func longestCommonSuffix(_ a: [Character], _ b: [Character]) -> Int {
            var s = 0, i = a.count - 1, j = b.count - 1
            while i >= 0 && j >= 0 && a[i] == b[j] { s += 1; i -= 1; j -= 1 }
            return s
        }
        func longestCommonPrefix(_ a: [Character], _ b: [Character]) -> Int {
            var s = 0, i = 0, j = 0
            while i < a.count && j < b.count && a[i] == b[j] { s += 1; i += 1; j += 1 }
            return s
        }
        func contextScore(_ r: Range<Int>) -> Int {
            // Re-normalize the boundary slices so collapsed/trimmed whitespace on
            // the stored prefix/suffix aligns with the live text's whitespace.
            // Slice a window at least as long as the stored context (plus slack
            // for whitespace that normalize may collapse) so the full prefix/
            // suffix can match.
            let preWindow = max(nPrefix.count + 2, 1)
            let sufWindow = max(nSuffix.count + 2, 1)
            let beforeLo = max(0, r.lowerBound - preWindow)
            let before = Array(SpanText.normalize(String(normalized[beforeLo..<r.lowerBound])))
            let afterHi = min(normalized.count, r.upperBound + sufWindow)
            let after = Array(SpanText.normalize(String(normalized[r.upperBound..<afterHi])))
            return longestCommonSuffix(before, nPrefix) + longestCommonPrefix(after, nSuffix)
        }
        return occ.max(by: { a, b in
            let sa = contextScore(a), sb = contextScore(b)
            if sa != sb { return sa < sb }
            return abs(a.lowerBound - anchor.posHint) > abs(b.lowerBound - anchor.posHint)
        })!
    }

    /// Map a range found in normalized space back to exact raw grapheme offsets
    /// using the normalized→raw index correspondence from `normalizeWithMap`.
    ///
    /// `map[k]` is the raw index that normalized char `k` came from. The raw
    /// lower bound is `map[r.lowerBound]`. The raw upper bound is one past the
    /// raw source of the LAST included normalized char (`map[r.upperBound - 1]`);
    /// multi-char expansions (`…`→`...`) all share that single raw index, so
    /// `+1` correctly spans the whole source grapheme regardless of where inside
    /// the expansion the range happens to end. Robust to length-changing
    /// normalization — no re-search of the verbatim quote is performed.
    static func mapNormalizedRangeToRaw(_ r: Range<Int>, map: [Int], rawCount: Int) -> Range<Int>? {
        guard !r.isEmpty, r.lowerBound >= 0, r.upperBound <= map.count else { return nil }
        let rawLo = map[r.lowerBound]
        let rawHi = map[r.upperBound - 1] + 1
        guard rawLo >= 0, rawHi <= rawCount, rawLo < rawHi else { return nil }
        return rawLo..<rawHi
    }
}
