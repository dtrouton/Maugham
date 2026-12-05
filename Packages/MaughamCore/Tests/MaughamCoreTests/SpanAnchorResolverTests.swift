import XCTest
@testable import MaughamCore

final class SpanAnchorResolverTests: XCTestCase {
    private func matched(_ anchor: SpanAnchor, in text: String) -> String? {
        guard let r = SpanAnchorResolver.resolve(anchor: anchor, in: text) else { return nil }
        let chars = Array(text)
        return String(chars[r])
    }

    func test_exactSingleOccurrence_matches() {
        let text = "She told herself it was for the exercise, half true."
        let anchor = SpanAnchor(quote: "for the exercise", prefix: "it was ", suffix: ", half", posHint: 24)
        XCTAssertEqual(matched(anchor, in: text), "for the exercise")
    }

    func test_repeatedSpan_otherOccurrenceDeleted_usesContext() {
        let text = "he said. she said again."
        let anchor = SpanAnchor(quote: "said", prefix: "she ", suffix: " again", posHint: 11)
        let r = SpanAnchorResolver.resolve(anchor: anchor, in: text)!
        XCTAssertEqual(r.lowerBound, 13) // the 2nd "said"
    }

    func test_quoteAbsent_returnsNilStale() {
        let text = "completely different sentence."
        let anchor = SpanAnchor(quote: "for the exercise", prefix: "", suffix: "", posHint: 0)
        XCTAssertNil(SpanAnchorResolver.resolve(anchor: anchor, in: text))
    }

    func test_emptyQuote_isParagraphLevel_returnsNil() {
        let anchor = SpanAnchor(quote: "", prefix: "", suffix: "", posHint: 0)
        XCTAssertNil(SpanAnchorResolver.resolve(anchor: anchor, in: "anything"))
    }
}

extension SpanAnchorResolverTests {
    func test_minorEditInsideSpan_stillAnchors() {
        let text = "it was for the excercise, half true."   // misspelling in current text
        let anchor = SpanAnchor(quote: "for the exercise", prefix: "was ", suffix: ", half", posHint: 7)
        XCTAssertNotNil(SpanAnchorResolver.resolve(anchor: anchor, in: text))
    }
    func test_spanFullyRewritten_goesStale() {
        let text = "it was a kind of penance, half true."
        let anchor = SpanAnchor(quote: "for the exercise", prefix: "was ", suffix: ", half", posHint: 7)
        XCTAssertNil(SpanAnchorResolver.resolve(anchor: anchor, in: text))
    }
}

extension SpanAnchorResolverTests {
    func test_capture_thenResolve_roundTrips() {
        let text = "She told herself it was for the exercise, half true."
        let chars = Array(text)
        let lo = text.distance(from: text.startIndex, to: text.range(of: "for the exercise")!.lowerBound)
        let anchor = SpanAnchorResolver.capture(in: text, range: lo..<(lo+16), contextLength: 8)
        XCTAssertEqual(anchor.quote, "for the exercise")
        XCTAssertEqual(anchor.posHint, lo)
        XCTAssertFalse(anchor.prefix.isEmpty)
        let r = SpanAnchorResolver.resolve(anchor: anchor, in: text)!
        XCTAssertEqual(String(chars[r]), "for the exercise")
    }
}

extension SpanAnchorResolverTests {
    func test_repeatedSpan_contextDecides_whenPositionIsEquidistant() {
        // "the cat sat. the cat ran." — quote "cat" twice, at lower bounds 4 and 17.
        // posHint placed exactly between them so position can't break the tie;
        // suffix " ran" must select the 2nd occurrence (index 17).
        let text = "the cat sat. the cat ran."
        let anchor = SpanAnchor(quote: "cat", prefix: "the ", suffix: " ran", posHint: 10)
        let r = SpanAnchorResolver.resolve(anchor: anchor, in: text)!
        XCTAssertEqual(r.lowerBound, 17)
    }

    func test_lengthChangingNormalization_stillMapsToRawRange() {
        // stored quote uses straight quotes + literal "..."; current text uses curly quotes + a real ellipsis char.
        let text = "She paused\u{2026} \u{201C}well\u{201D} then."   // "…" and curly quotes
        let anchor = SpanAnchor(quote: "paused... \"well\"", prefix: "She ", suffix: " then", posHint: 4)
        let r = SpanAnchorResolver.resolve(anchor: anchor, in: text)!
        // the matched RAW substring should be the curly/ellipsis form actually present
        XCTAssertEqual(String(Array(text)[r]), "paused\u{2026} \u{201C}well\u{201D}")
    }
}

// MARK: - The fuzzy window's scores, one pass per length

extension SpanAnchorResolverTests {
    /// The fuzzy window as it was first written: every window's bigram set
    /// built from scratch. What the one-pass scoring has to agree with, range
    /// for range.
    private func referenceFuzzyWindow(quote: [Character], in hay: [Character], anchor: SpanAnchor) -> Range<Int>? {
        guard !quote.isEmpty, hay.count >= 2 else { return nil }
        let qBigrams = ShingleMatcher.bigrams(of: String(quote))
        let qLen = quote.count
        let lengths = Set([qLen, max(1, qLen - 1), qLen + 1, max(1, qLen - 2), qLen + 2]).sorted()
        var scored: [(range: Range<Int>, score: Double)] = []
        for len in lengths where len <= hay.count {
            for start in 0...(hay.count - len) {
                let window = String(hay[start..<start+len])
                let score = ShingleMatcher.bigramOverlap(ShingleMatcher.bigrams(of: window), qBigrams)
                scored.append((start..<start+len, score))
            }
        }
        let ranked = scored.sorted { $0.score > $1.score }
        guard let best = ranked.first, best.score >= SpanAnchorResolver.fuzzyThreshold else { return nil }
        if let runnerUp = ranked.dropFirst().first(where: { !$0.range.overlaps(best.range) }),
           best.score - runnerUp.score < SpanAnchorResolver.fuzzyMargin {
            let nearBest = ranked.filter { best.score - $0.score < SpanAnchorResolver.fuzzyMargin }
            return nearBest.min(by: { abs($0.range.lowerBound - anchor.posHint) < abs($1.range.lowerBound - anchor.posHint) })?.range
        }
        return best.range
    }

    /// A small deterministic generator, so a failure names a case that fails
    /// again.
    private struct Generator {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
    }

    func test_theOnePassScoresPickTheWindowTheLongWayPicks() {
        // Few letters, so bigrams repeat and ties are common; mixed case,
        // accents, an emoji, a capital sigma, a sharp s and a dotted capital
        // I, so the lowercase rules are all in play.
        let alphabets: [[Character]] = [
            Array("ab "), Array("abcde  "), Array("aAbB cC"), Array("thequickbrown fx."),
            Array("a\u{00E9}\u{00C9}b \u{1F600}c"), Array("a\u{03A3}b\u{03C3} c"), Array("a\u{00DF}b\u{0130} c"),
        ]
        var generator = Generator(state: 20261204)
        var compared = 0
        for alphabet in alphabets {
            for _ in 0..<400 {
                let hay = (0..<(2 + generator.next(60))).map { _ in alphabet[generator.next(alphabet.count)] }
                let quote = (0..<(1 + generator.next(14))).map { _ in alphabet[generator.next(alphabet.count)] }
                let anchor = SpanAnchor(quote: String(quote), prefix: "", suffix: "", posHint: generator.next(hay.count))
                XCTAssertEqual(
                    SpanAnchorResolver.fuzzyWindow(quote: quote, in: hay, anchor: anchor),
                    referenceFuzzyWindow(quote: quote, in: hay, anchor: anchor),
                    "quote \(String(quote).debugDescription) in \(String(hay).debugDescription)")
                compared += 1
            }
        }
        XCTAssertEqual(compared, 2800)
    }

    func test_theOnePassScoresAreTheBigramOverlapOfEachWindow() throws {
        let hay = Array("the cat sat on the mat, the Cat sat.")
        let quote = ShingleMatcher.bigrams(of: "the cat")
        let rolling = try XCTUnwrap(SpanAnchorResolver.RollingBigrams(hay: hay, quoteBigrams: quote))
        for length in 2...hay.count {
            var starts: [Int] = []
            rolling.eachScore(length: length) { start, score in
                starts.append(start)
                let window = String(hay[start..<start+length])
                XCTAssertEqual(score, ShingleMatcher.bigramOverlap(ShingleMatcher.bigrams(of: window), quote),
                               "length \(length) at \(start)")
            }
            XCTAssertEqual(starts, Array(0...(hay.count - length)))
        }
    }

    func test_aCapitalSigmaIsScoredTheLongWay() {
        XCTAssertNil(SpanAnchorResolver.RollingBigrams(hay: Array("\u{039F}\u{0394}\u{039F}\u{03A3} x"),
                                                       quoteBigrams: ["ab"]))
    }
}
