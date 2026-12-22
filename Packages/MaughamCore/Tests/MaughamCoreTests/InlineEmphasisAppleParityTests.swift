import XCTest
@testable import MaughamCore

/// CONTRACT: the shared `InlineEmphasisScanner` must agree with Apple's
/// CommonMark parser (which the phone markdown reader uses) on the canonical
/// cases. If a future macOS changes Apple's parser, this fails — telling us the
/// phone reader has drifted from the contract.
final class InlineEmphasisAppleParityTests: XCTestCase {

    /// Traits Apple assigns to each character of `s`, by inline presentation
    /// intent, with marker characters removed (Apple strips them).
    private func appleTraitsPerVisibleChar(_ s: String) -> [EmphasisTraits] {
        let attr = try! AttributedString(
            markdown: s,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        var out: [EmphasisTraits] = []
        for run in attr.runs {
            let intent = run.inlinePresentationIntent ?? []
            var t: EmphasisTraits = []
            if intent.contains(.emphasized) { t.insert(.italic) }
            if intent.contains(.stronglyEmphasized) { t.insert(.bold) }
            let count = attr[run.range].characters.count
            out.append(contentsOf: Array(repeating: t, count: count))
        }
        return out
    }

    /// Traits our scanner assigns to each non-marker character of `s`.
    private func scannerTraitsPerVisibleChar(_ s: String) -> [EmphasisTraits] {
        let ns = s as NSString
        let scan = InlineEmphasisScanner.scan(ns)
        var perIndex = [EmphasisTraits?](repeating: EmphasisTraits(), count: ns.length)
        var markerSet = Set<Int>()
        for m in scan.markers {
            for i in m.location ..< (m.location + m.length) { markerSet.insert(i); perIndex[i] = nil }
        }
        for r in scan.runs {
            for i in r.range.location ..< (r.range.location + r.range.length) {
                if perIndex[i] != nil { perIndex[i] = r.traits }
            }
        }
        return perIndex.compactMap { $0 }
    }

    func testParityOnCanonicalCases() {
        for s in ["*x*", "**x**", "***x***", "*a **b** a*", "**a *b* a**", "plain words"] {
            XCTAssertEqual(scannerTraitsPerVisibleChar(s), appleTraitsPerVisibleChar(s),
                           "scanner and Apple disagree on \(s)")
        }
    }

    /// A run that closes one stretch and opens the next takes its closing marks
    /// from its left and its opening ones from what is left, so no star is shown.
    func testParityWhereOneRunClosesAndOpens() {
        for s in ["*a***b**", "**a***b*", "*a****b***", "***a****b*", "x *one two***three** y"] {
            XCTAssertEqual(scannerTraitsPerVisibleChar(s), appleTraitsPerVisibleChar(s),
                           "scanner and Apple disagree on \(s)")
        }
    }

    /// Stars inside emphasis that pair with neither side are text, and shown.
    func testParityWhereStarsInsideEmphasisAreText() {
        for s in ["*what the f**k was that*", "*a**a*", "**a****b**", "x *f**k* y *one***two**"] {
            XCTAssertEqual(scannerShown(s), appleShown(s), s)
        }
    }

    /// Every string of stars, letters and spaces up to seven long. Our grammar
    /// pairs some stars CommonMark would not; but where the words look the same
    /// in both, no star CommonMark shows may be hidden, nor one it hides shown.
    func testNoStarIsHiddenThatCommonMarkShows() {
        var strings = [""], compared = 0
        for _ in 1...7 {
            strings = strings.flatMap { s in ["*", "a", " "].map { s + $0 } }
            for s in strings where s.contains("*") {
                let ours = scannerShown(s), apples = appleShown(s)
                guard ours.filter({ $0.character != "*" }) == apples.filter({ $0.character != "*" }) else { continue }
                compared += 1
                XCTAssertEqual(ours.map(\.character), apples.map(\.character), s)
            }
        }
        XCTAssertGreaterThan(compared, 2_000)
    }

    private struct Shown: Equatable { let character: Character; let traits: EmphasisTraits }

    private func appleShown(_ s: String) -> [Shown] {
        let text = try! AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return zip(text.characters, appleTraitsPerVisibleChar(s)).map(Shown.init)
    }

    /// For text of one UTF-16 unit a character.
    private func scannerShown(_ s: String) -> [Shown] {
        let hidden = InlineEmphasisScanner.scan(s as NSString).markers
        let shown = s.enumerated().filter { at, _ in !hidden.contains { NSLocationInRange(at, $0) } }.map(\.element)
        return zip(shown, scannerTraitsPerVisibleChar(s)).map(Shown.init)
    }
}
