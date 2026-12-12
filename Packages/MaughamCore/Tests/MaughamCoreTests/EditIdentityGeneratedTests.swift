import Foundation
import XCTest
@testable import MaughamCore

/// Generated edit sequences over documents built from look-alike lines
/// (`CUT TO:` many times, repeated cues, `Yes.`), Markdown and Fountain:
/// `ParagraphEditIdentity.choose` must equal `EditIdentityModel` at every
/// step. Counters prove every act ran at every position.
final class EditIdentityGeneratedTests: XCTestCase {

    // MARK: - ParagraphSpans agrees with ParagraphParser

    func test_paragraphSpansAgreeWithTheParser() {
        let pieces = ["a", "b", "Yes.", " ", "  ", "\t", "\n", "\n", "\n\n", "\r", "\r\n", "\u{85}", "\u{2028}",
                      "\u{2029}", "\u{0B}", "\u{0C}", "\u{A0}", "\u{3000}", "é", "😀", "<", "<!-- ¶ab3d -->",
                      "<!-- x -->", "  <!--¶zz99-->", "<!-- ¶abc -->", "MARA"]
        var rng = SplitMix64(seed: 0x5A3A_11CE)
        var checked = 0
        for _ in 0..<6000 {
            var text = ""
            for _ in 0..<Int(rng.next() % 14) { text += pieces[Int(rng.next() % UInt64(pieces.count))] }
            for held in [false, true] {
                let spans = ParagraphSpans.parse(text, preservesHeldBlankLines: held)
                let parsed = ParagraphParser.parse(text, preservesHeldBlankLines: held).map(\.text)
                XCTAssertEqual(spans.map(\.text), parsed, "held=\(held) text=\(text.debugDescription)")
                let units = Array(text.utf16)
                var last = 0
                for s in spans {
                    XCTAssertGreaterThanOrEqual(s.range.lowerBound, last)
                    XCTAssertLessThanOrEqual(s.range.upperBound, units.count)
                    last = s.range.upperBound
                    if !s.text.unicodeScalars.contains(where: { "\r\u{85}\u{2028}\u{2029}".unicodeScalars.contains($0) }),
                       !String(decoding: units[s.range], as: UTF16.self).unicodeScalars
                           .contains(where: { "\r\u{85}\u{2028}\u{2029}".unicodeScalars.contains($0) }) {
                        XCTAssertEqual(String(decoding: units[s.range], as: UTF16.self), s.text)
                    }
                }
                checked += 1
            }
        }
        XCTAssertEqual(checked, 12000)
    }

    // MARK: - choose equals the model

    enum Act: String, CaseIterable {
        case type, deleteBack, forwardDelete, selectType1, selectType2, selectType3,
             return1, return2, pasteCopy, multiRange, inPlace
    }
    enum Position: String, CaseIterable { case start, middle, end }

    static let mdLines = ["CUT TO:", "CUT TO:", "CUT TO:", "Yes.", "MARA\nYes.", "MARA", "Yes.\nYes.",
                          "INT. HOUSE - DAY", "  CUT TO:"]
    static let fountainLines = ["CUT TO:", "CUT TO:", "CUT TO:", "Yes.", "MARA\nYes.", "MARA", "MARA\nYes.\n  \nNo.",
                                "INT. HOUSE - DAY", "MARA\nYes.\n  "]
    static let inserts = ["x", "Y", " ", "é", "😀", "CUT TO:", ".", "\t"]

    func test_chooseEqualsTheModelOverGeneratedEdits() {
        let started = Date()
        var counts: [String: Int] = [:]
        var steps = 0
        for held in [false, true] {
            for seed in 0..<60 {
                var rng = SplitMix64(seed: 0xED17_0000 &+ UInt64(seed) &* 7919 &+ (held ? 1 : 0))
                var doc = Self.freshDocument(&rng, held: held)
                for _ in 0..<70 {
                    if doc.paragraphs.count < 2 || doc.paragraphs.count > 14 { doc = Self.freshDocument(&rng, held: held) }
                    let act = Act.allCases[Int(rng.next() % UInt64(Act.allCases.count))]
                    let position = Position.allCases[Int(rng.next() % 3)]
                    let deliveries = Self.deliveries(act: act, position: position, doc: doc, rng: &rng)
                    guard !deliveries.isEmpty else { continue }
                    counts["\(act.rawValue)@\(position.rawValue)", default: 0] += 1
                    for edits in deliveries {
                        let beforeText = doc.text
                        var after = Array(beforeText.utf16)
                        for e in edits { after.replaceSubrange(e.range, with: Array(e.replacement.utf16)) }
                        let afterText = String(decoding: after, as: UTF16.self)
                        let context = "seed=\(seed) held=\(held) act=\(act) pos=\(position) before=\(beforeText.debugDescription) edits=\(edits)"
                        guard let expected = EditIdentityModel.expected(
                            before: doc.paragraphs, beforeText: beforeText, edits: edits,
                            afterText: afterText, held: held) else {
                            XCTFail("the model could not read a generated step: \(context)"); return
                        }
                        var memory = ParagraphEditIdentity.Memory()
                        let got = ParagraphEditIdentity.choose(
                            before: doc.paragraphs, beforeText: beforeText, edits: edits, afterText: afterText,
                            preservesHeldBlankLines: held, memory: &memory)
                        switch got {
                        case .success(let outcome):
                            if outcome != expected {
                                XCTFail("choose ≠ model: \(context)\n got \(outcome)\n want \(expected)"); return
                            }
                        case .failure(let reason):
                            XCTFail("choose fell back (\(reason)) on a consistent step: \(context)"); return
                        }
                        doc = doc.advanced(to: afterText, by: expected, held: held)
                        steps += 1
                    }
                }
            }
        }
        for act in Act.allCases {
            for position in Position.allCases {
                XCTAssertGreaterThan(counts["\(act.rawValue)@\(position.rawValue)", default: 0], 0,
                                     "\(act)@\(position) never ran")
            }
        }
        let summary = Act.allCases.map { a in
            "\(a.rawValue): " + Position.allCases.map { "\($0.rawValue)=\(counts["\(a.rawValue)@\($0.rawValue)", default: 0])" }
                .joined(separator: " ")
        }.joined(separator: "; ")
        print("EditIdentityGenerated: \(steps) deliveries in \(String(format: "%.2f", Date().timeIntervalSince(started))) s; \(summary)")
        XCTAssertGreaterThan(steps, 5000)
    }

    // MARK: - the document under edit

    struct Doc {
        var text: String
        var paragraphs: [ParagraphEditIdentity.Paragraph]
        var mintCounter: Int

        func advanced(to text: String, by outcome: ParagraphEditIdentity.Outcome, held: Bool) -> Doc {
            var next = self
            next.text = text
            let parsed = ParagraphParser.parse(text, preservesHeldBlankLines: held)
            next.paragraphs = zip(parsed, outcome.slots).map { p, slot in
                switch slot {
                case .kept(let id), .returned(let id): return .init(id: id, text: p.text)
                case .new:
                    next.mintCounter += 1
                    return .init(id: Doc.id(next.mintCounter), text: p.text)
                }
            }
            return next
        }

        /// A valid 4-character id (tripwire 8's alphabet), unique per counter.
        static func id(_ n: Int) -> String {
            let alphabet = Array("0123456789abcdefghjkmnpqrstvwxyz")
            var v = n, chars: [Character] = []
            for _ in 0..<4 { chars.append(alphabet[v % 32]); v /= 32 }
            return String(chars.reversed())
        }
    }

    static func freshDocument(_ rng: inout SplitMix64, held: Bool) -> Doc {
        let lines = held ? fountainLines : mdLines
        let count = 3 + Int(rng.next() % 6)
        var text = ""
        for k in 0..<count {
            if k > 0 {
                switch rng.next() % 6 {
                case 0: text += "\n\n\n"
                case 1: text += held ? "\n\n" : "\n  \n"
                default: text += "\n\n"
                }
            }
            text += lines[Int(rng.next() % UInt64(lines.count))]
        }
        if rng.next() % 5 == 0 { text = "\n" + text }
        if rng.next() % 4 == 0 { text += "\n" }
        let parsed = ParagraphParser.parse(text, preservesHeldBlankLines: held)
        var doc = Doc(text: text, paragraphs: [], mintCounter: 1000 + Int(rng.next() % 1000) * 100)
        doc.paragraphs = parsed.map { p in
            doc.mintCounter += 1
            return .init(id: Doc.id(doc.mintCounter), text: p.text)
        }
        return doc
    }

    // MARK: - generating one act

    /// The deliveries an act makes (most make one; Return ×2 sometimes makes
    /// two, as two keystrokes do).
    static func deliveries(act: Act, position: Position, doc: Doc,
                           rng: inout SplitMix64) -> [[CommittedEdit]] {
        let units = Array(doc.text.utf16)
        guard let ranges = EditIdentityModel.locate(doc.paragraphs.map(\.text), in: units), !ranges.isEmpty else {
            return []
        }
        func pick() -> Int { Int(rng.next() % UInt64(ranges.count)) }
        func at(_ r: Range<Int>, _ position: Position) -> Int {
            switch position {
            case .start: return r.lowerBound
            case .end: return r.upperBound
            case .middle: return characterBoundary(in: doc.text, near: r.lowerBound + r.count / 2)
            }
        }
        func one(_ range: Range<Int>, _ replacement: String, _ act: CommittedEdit.Act = .typing) -> CommittedEdit {
            CommittedEdit(range: range, replacement: replacement, act: act)
        }
        let p = pick()
        let caret = at(ranges[p], position)
        switch act {
        case .type:
            return [[one(caret..<caret, inserts[Int(rng.next() % UInt64(inserts.count))])]]
        case .deleteBack:
            guard caret > 0 else { return [] }
            return [[one(previousCharacter(in: doc.text, before: caret)..<caret, "")]]
        case .forwardDelete:
            guard caret < units.count else { return [] }
            return [[one(caret..<nextCharacter(in: doc.text, after: caret), "")]]
        case .selectType1, .selectType2, .selectType3:
            let span = act == .selectType1 ? 0 : (act == .selectType2 ? 1 : 2)
            guard p + span < ranges.count else { return [] }
            let endPosition = Position.allCases[Int(rng.next() % 3)]
            var lo = caret, hi = at(ranges[p + span], endPosition)
            if hi < lo { swap(&lo, &hi) }
            if rng.next() % 4 == 0 { lo = ranges[p].lowerBound; hi = ranges[p + span].upperBound }  // whole paragraphs
            let typed = ["", "F", "FADE OUT:", "x\n\ny", "\n"][Int(rng.next() % 5)]
            return [[one(lo..<hi, typed)]]
        case .return1:
            return [[one(caret..<caret, "\n")]]
        case .return2:
            if rng.next() % 2 == 0 {
                return [[one(caret..<caret, "\n")], [one((caret + 1)..<(caret + 1), "\n")]]
            }
            return [[one(caret..<caret, "\n"), one((caret + 1)..<(caret + 1), "\n")]]
        case .pasteCopy:
            let source = doc.paragraphs[pick()].text
            let pasted: String
            switch position {
            case .start: pasted = source + "\n\n"
            case .end: pasted = "\n\n" + source
            case .middle: pasted = rng.next() % 2 == 0 ? source : "\n\n" + source + "\n\n"
            }
            return [[one(caret..<caret, pasted, .paste(token: nil))]]
        case .multiRange:
            // Two or three replacements in ascending order, each in the
            // coordinates the edits before it left.
            let k = 2 + Int(rng.next() % 2)
            var targets = Set<Int>([p])
            while targets.count < min(k, ranges.count) { targets.insert(pick()) }
            var shift = 0
            var edits: [CommittedEdit] = []
            for t in targets.sorted() {
                let r = ranges[t]
                let a = t == p ? caret : at(r, Position.allCases[Int(rng.next() % 3)])
                let b = min(r.upperBound, nextCharacter(in: doc.text, after: min(a, units.count - 1)))
                let lo = min(a, b), hi = max(a, b)
                let replacement = ["A", "", "The", "\n\nNew"][Int(rng.next() % 4)]
                edits.append(one((lo + shift)..<(hi + shift), replacement))
                shift += replacement.utf16.count - (hi - lo)
            }
            return [edits]
        case .inPlace:
            // A rewrite inside one paragraph; sometimes it adds a blank line,
            // so the count changes and the range rule applies.
            let r = ranges[p]
            let hi = min(r.upperBound, nextCharacter(in: doc.text, after: min(caret, units.count - 1)))
            let lo = min(caret, hi)
            let replacement = rng.next() % 5 == 0 ? "\n\nZ" : "@"
            return [[one(lo..<hi, replacement, .inPlace)]]
        }
    }

    static func characterBoundary(in text: String, near offset: Int) -> Int {
        let units = Array(text.utf16)
        guard offset > 0, offset < units.count else { return offset }
        return (0xDC00...0xDFFF).contains(units[offset]) ? offset - 1 : offset
    }
    static func previousCharacter(in text: String, before offset: Int) -> Int {
        let units = Array(text.utf16)
        var k = offset - 1
        if k > 0, (0xDC00...0xDFFF).contains(units[k]) { k -= 1 }
        return k
    }
    static func nextCharacter(in text: String, after offset: Int) -> Int {
        let units = Array(text.utf16)
        guard offset < units.count else { return offset }
        return (0xD800...0xDBFF).contains(units[offset]) ? offset + 2 : offset + 1
    }
}
