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
             return1, return2, pasteCopy, selectPaste, multiRange, inPlace, breakEdge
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
            for seed in 0..<260 {
                var rng = SplitMix64(seed: 0xED17_0000 &+ UInt64(seed) &* 7919 &+ (held ? 1 : 0))
                var doc = Self.freshDocument(&rng, held: held, counts: &counts)
                for _ in 0..<22 {
                    // Documents of 0 and 1 paragraphs are edited for a while
                    // before a fresh one replaces them.
                    if (doc.paragraphs.count < 2 && rng.next() % 4 == 0) || doc.paragraphs.count > 14 {
                        doc = Self.freshDocument(&rng, held: held, counts: &counts)
                    }
                    let act = Act.allCases[Int(rng.next() % UInt64(Act.allCases.count))]
                    let position = Position.allCases[Int(rng.next() % 3)]
                    let deliveries = Self.deliveries(act: act, position: position, doc: doc, rng: &rng, counts: &counts)
                    guard !deliveries.isEmpty else { continue }
                    counts["\(act.rawValue)@\(position.rawValue)", default: 0] += 1
                    if held, deliveries.joined().contains(where: { $0.replacement.hasSuffix("  \n  \n  \n  \n") }) {
                        counts["Fountain: four or more held blanks before the edit", default: 0] += 1
                    }
                    if doc.paragraphs.count < 2 { counts["edit on \(doc.paragraphs.count) paragraphs", default: 0] += 1 }
                    if doc.text.utf16.contains(where: { [0x0D, 0x85, 0x2028, 0x2029].contains($0) }) {
                        counts["edit on other terminators", default: 0] += 1
                    }
                    for edits in deliveries {
                        let beforeText = doc.text
                        var after = Array(beforeText.utf16)
                        for e in edits { after.replaceSubrange(e.range, with: Array(e.replacement.utf16)) }
                        let afterText = String(decoding: after, as: UTF16.self)
                        let context = "seed=\(seed) held=\(held) act=\(act) pos=\(position) before=\(beforeText.debugDescription) edits=\(edits)"
                        var model = EditIdentityModel()
                        guard let expected = try? model.deliver(
                            before: doc.paragraphs, beforeText: beforeText, edits: edits,
                            afterText: afterText, heldBlanks: held).get() else {
                            XCTFail("the model could not read a generated step: \(context)"); return
                        }
                        if let broken = model.joinWithoutWitness(expected) {
                            XCTFail("\(broken): \(context)"); return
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
        // Every act at every position, and every shape the review named,
        // at least `minimum` times.
        let minimum = 50
        for act in Act.allCases {
            for position in Position.allCases {
                XCTAssertGreaterThanOrEqual(counts["\(act.rawValue)@\(position.rawValue)", default: 0], minimum,
                                            "\(act)@\(position) ran too seldom")
            }
        }
        for key in Self.shapeCounters {
            XCTAssertGreaterThanOrEqual(counts[key, default: 0], minimum, "\(key) ran too seldom")
        }
        let summary = Act.allCases.map { a in
            "\(a.rawValue): " + Position.allCases.map { "\($0.rawValue)=\(counts["\(a.rawValue)@\($0.rawValue)", default: 0])" }
                .joined(separator: " ")
        }.joined(separator: "; ")
        let shapes = Self.shapeCounters.map { "\($0)=\(counts[$0, default: 0])" }.joined(separator: " ")
        print("EditIdentityGenerated: \(steps) deliveries in \(String(format: "%.2f", Date().timeIntervalSince(started))) s; \(summary); \(shapes)")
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

    /// The counters for the shapes beyond act × position.
    static let shapeCounters = [
        "document of 0 paragraphs", "document of 1 paragraph", "edit on 0 paragraphs", "edit on 1 paragraphs",
        "terminators CRLF", "terminators CR", "terminators NEL/LS/PS", "terminators mixed", "edit on other terminators",
        "multiRange ascending", "multiRange descending", "multiRange mixed order", "multiRange over an earlier insertion",
        "selectPaste over a selection", "replacement completing a break beside its range",
        "multiRange abutting an earlier line break", "Fountain: four or more held blanks before the edit",
    ]

    static func freshDocument(_ rng: inout SplitMix64, held: Bool) -> Doc {
        var ignored: [String: Int] = [:]
        return freshDocument(&rng, held: held, counts: &ignored)
    }

    static func freshDocument(_ rng: inout SplitMix64, held: Bool, counts: inout [String: Int]) -> Doc {
        let lines = held ? fountainLines : mdLines
        let count: Int
        switch rng.next() % 8 {
        case 0: count = 0
        case 1: count = 1
        default: count = 3 + Int(rng.next() % 6)
        }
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
        // One document in two ends its lines with something other than LF:
        // CRLF, CR, NEL/LS/PS, or a mix.
        switch rng.next() % 8 {
        case 0: text = text.replacingOccurrences(of: "\n", with: "\r\n"); counts["terminators CRLF", default: 0] += 1
        case 1: text = text.replacingOccurrences(of: "\n", with: "\r"); counts["terminators CR", default: 0] += 1
        case 2:
            let t = ["\u{85}", "\u{2028}", "\u{2029}"][Int(rng.next() % 3)]
            text = text.replacingOccurrences(of: "\n", with: t); counts["terminators NEL/LS/PS", default: 0] += 1
        case 3:
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let terminators = ["\n", "\r\n", "\r", "\u{85}", "\u{2028}", "\u{2029}"]
            text = lines[0]
            for line in lines.dropFirst() { text += terminators[Int(rng.next() % 6)] + line }
            counts["terminators mixed", default: 0] += 1
        default: break
        }
        counts[count == 0 ? "document of 0 paragraphs" : count == 1 ? "document of 1 paragraph" : "document of many", default: 0] += 1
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
        var ignored: [String: Int] = [:]
        return deliveries(act: act, position: position, doc: doc, rng: &rng, counts: &ignored)
    }

    static func deliveries(act: Act, position: Position, doc: Doc,
                           rng: inout SplitMix64, counts: inout [String: Int]) -> [[CommittedEdit]] {
        let units = Array(doc.text.utf16)
        guard let ranges = EditIdentityModel.locate(doc.paragraphs.map(\.text), in: units) else { return [] }
        if ranges.isEmpty {
            // A document with no paragraph: only an insertion can act, at
            // the start or the end of whatever blank text there is.
            let caret = position == .start ? 0 : units.count
            switch act {
            case .type: return [[CommittedEdit(range: caret..<caret, replacement: "CUT TO:", act: .typing)]]
            case .return1, .return2: return [[CommittedEdit(range: caret..<caret, replacement: "\n", act: .typing)]]
            case .breakEdge: return [[CommittedEdit(range: caret..<caret, replacement: "\nQ\n", act: .typing)]]
            case .pasteCopy, .selectPaste:
                return [[CommittedEdit(range: caret..<caret, replacement: "Yes.\n\nNo.", act: .paste(token: nil))]]
            default: return []
            }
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
        case .selectPaste:
            // A copy pasted over a selection inside one paragraph or across
            // two: the selection's first paragraph keeps its identity.
            guard caret < ranges[p].upperBound || p + 1 < ranges.count else { return [] }
            let lastP = min(p + Int(rng.next() % 2), ranges.count - 1)
            let hi = max(caret, at(ranges[lastP], .end))
            guard hi > caret else { return [] }
            let source = doc.paragraphs[pick()].text
            let pasted = [source, source + "\n\n" + source, "\n\n" + source][Int(rng.next() % 3)]
            counts["selectPaste over a selection", default: 0] += 1
            return [[one(caret..<hi, pasted, .paste(token: nil))]]
        case .multiRange:
            // Two or three replacements in ascending, descending or mixed
            // order, each in the coordinates the edits before it left; or
            // an insertion then an edit reaching into what it inserted.
            if rng.next() % 3 == 0 {
                // A line break typed, then an edit beginning right after it
                // (or right before it) whose replacement opens or closes
                // with one: the break it completes is with a character no
                // tag owns.
                // Or a written line then four to six held-blank lines (in
                // Fountain they stay inside its block).
                let blanks = "B\n" + String(repeating: "  \n", count: 4 + Int(rng.next() % 3))
                let br = rng.next() % 2 == 0 ? blanks : ["\n", "\r\n", "\n\n", "B\n"][Int(rng.next() % 4)]
                var mid = units
                mid.replaceSubrange(caret..<caret, with: Array(br.utf16))
                let midText = String(decoding: mid, as: UTF16.self)
                let after = rng.next() % 3 != 0
                var lo = after ? caret + br.utf16.count : caret, hi = lo
                if after {
                    let whole = rng.next() % 2 == 0
                    while hi < mid.count, !ParagraphSpans.isTerminator(mid[hi]), whole || rng.next() % 4 != 0 { hi += 1 }
                } else {
                    while lo > 0, !ParagraphSpans.isTerminator(mid[lo - 1]), rng.next() % 4 != 0 { lo -= 1 }
                }
                lo = characterBoundary(in: midText, near: lo); hi = characterBoundary(in: midText, near: hi)
                guard lo <= hi else { return [] }
                let rep = after ? ["\nQ", "\n", "Q\n"][Int(rng.next() % 3)] : ["Q\n", "\n", "\nQ"][Int(rng.next() % 3)]
                counts["multiRange abutting an earlier line break", default: 0] += 1
                return [[one(caret..<caret, br), one(lo..<hi, rep)]]
            }
            if rng.next() % 3 == 0 {
                let ins = ["The", "\n\nNew", "A\n\nB"][Int(rng.next() % 3)]
                let n = ins.utf16.count
                // Both ends on character boundaries of the text the
                // insertion left (never through a surrogate pair).
                var mid = units
                mid.replaceSubrange(caret..<caret, with: Array(ins.utf16))
                let midText = String(decoding: mid, as: UTF16.self)
                let start = characterBoundary(in: midText, near: caret + Int(rng.next() % UInt64(n)))
                let end = characterBoundary(in: midText, near: min(caret + n + Int(rng.next() % 3), units.count + n))
                counts["multiRange over an earlier insertion", default: 0] += 1
                return [[one(caret..<caret, ins), one(start..<max(start, end), ["", "x", "\n\n"][Int(rng.next() % 3)])]]
            }
            let k = 2 + Int(rng.next() % 2)
            var targets = Set<Int>([p])
            while targets.count < min(k, ranges.count) { targets.insert(pick()) }
            var order = targets.sorted()
            switch rng.next() % 3 {
            case 0: counts["multiRange ascending", default: 0] += 1
            case 1: order.reverse(); counts["multiRange descending", default: 0] += 1
            default:
                if order.count > 2 { order = [order[1], order[0], order[2]] } else { order.reverse() }
                counts["multiRange mixed order", default: 0] += 1
            }
            // Each edit's place in the text the earlier edits of the
            // delivery left: its own offsets shifted by every earlier edit
            // that lies before it (the targets are distinct paragraphs, so
            // edits never overlap).
            var applied: [(lo: Int, delta: Int)] = []
            var edits: [CommittedEdit] = []
            for t in order {
                let r = ranges[t]
                let a = t == p ? caret : at(r, Position.allCases[Int(rng.next() % 3)])
                let b = min(r.upperBound, nextCharacter(in: doc.text, after: min(a, units.count - 1)))
                let lo = min(a, b), hi = max(a, b)
                let replacement = ["A", "", "The", "\n\nNew"][Int(rng.next() % 4)]
                let shift = applied.filter { $0.lo < lo }.reduce(0) { $0 + $1.delta }
                edits.append(one((lo + shift)..<(hi + shift), replacement))
                applied.append((lo, replacement.utf16.count - (hi - lo)))
            }
            return [edits]
        case .breakEdge:
            // A replacement that begins with a line break right after an
            // existing one (start), ends with one right before an existing
            // one (end), or both (middle): a break the replacement completes
            // with the text beside its range.
            let terminators = units.indices.filter { ParagraphSpans.isTerminator(units[$0]) && $0 > 0 }
            guard let k = terminators.isEmpty ? nil : terminators[Int(rng.next() % UInt64(terminators.count))] else {
                return []
            }
            var lo: Int, hi: Int
            let replacement: String
            switch position {
            case .start:
                lo = k + 1; hi = lo
                while hi < units.count, !ParagraphSpans.isTerminator(units[hi]), rng.next() % 3 != 0 { hi += 1 }
                replacement = "\nQ"
            case .end:
                hi = k; lo = hi
                while lo > 0, !ParagraphSpans.isTerminator(units[lo - 1]), rng.next() % 3 != 0 { lo -= 1 }
                replacement = "Q\n"
            case .middle:
                lo = k + 1; hi = lo
                while hi < units.count, !ParagraphSpans.isTerminator(units[hi]) { hi += 1 }
                replacement = "\nQ\n"
            }
            lo = characterBoundary(in: doc.text, near: lo); hi = characterBoundary(in: doc.text, near: hi)
            guard lo <= hi else { return [] }
            counts["replacement completing a break beside its range", default: 0] += 1
            return [[one(lo..<hi, replacement, rng.next() % 2 == 0 ? .typing : .paste(token: nil))]]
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

// MARK: - Sessions with memory (Task 2)

/// Generated sessions in which one `Memory` lives across deliveries, as the
/// editor's does: undo/redo chains (several in a row, and coalesced typing
/// runs undone as one proposal), cut → other edits → paste, paste twice,
/// a line emptied and retyped, typing at a paragraph's start then splitting
/// it off in a burst, `reseed` at random points (sometimes with the
/// editor's undo stack kept, as `applyExternalText(preserveUndoStack:)`
/// does), `release` and burst starts and ends at random. `choose` must equal
/// the stateful `EditIdentityModel` at every delivery, success or failure,
/// and every success must keep ids unique with every `.returned` id absent
/// from `before`. Undo groups are the editor's: a group starts where the
/// door would be told (`noteUndoGroupBoundary`), and its undo replaces the
/// range the group touched. An undo or redo of a group the memory holds must
/// give exactly the ids the paragraphs had at the group's base (its end, for
/// a redo); only an undo or redo the memory cannot vouch for may fall back,
/// and only as `.staleBaseline`.
extension EditIdentityGeneratedTests {

    enum SessionAct: String, CaseIterable {
        case ordinary, undo, redo, cutPaste, pasteTwice, emptyRetype, typeAtStartThenSplit, reseed, brokenRunThenSplit
    }

    /// What breaks the typing of a new line at a paragraph's start
    /// (`brokenRunThenSplit`, the whole-branch review's I2).
    enum RunBreak: String, CaseIterable { case paste, undoAndRetype, merge, typingElsewhere }

    /// One undo group as the editor's undo manager keeps it: the text and
    /// ids it began from and left, and the range it touched (the union of
    /// its edits, in the coordinates of the text it left), which is what the
    /// text view's undo replaces.
    struct UndoGroup {
        var base: String
        var after: String
        var baseIds: [String]
        var afterIds: [String]
        var lo: Int
        var hi: Int
        var deliveries: Int
        var epoch: Int

        /// Grows the touched range by one edit applied to `after`.
        mutating func extend(by e: CommittedEdit) {
            let n = e.replacement.utf16.count
            let newHi = max(hi, e.range.upperBound) + n - e.range.count
            lo = min(lo, e.range.lowerBound)
            hi = newHi
        }
        var delta: Int { after.utf16.count - base.utf16.count }
        /// The editor's undo: the touched range back to the words it held.
        func undoEdit(in text: String) -> CommittedEdit? {
            let b = Array(base.utf16)
            guard hi <= text.utf16.count, hi - delta <= b.count, lo <= hi - delta else { return nil }
            return CommittedEdit(range: lo..<hi, replacement: String(decoding: b[lo..<(hi - delta)], as: UTF16.self),
                                 act: .undo)
        }
        /// The editor's redo of it.
        func redoEdit() -> CommittedEdit {
            let a = Array(after.utf16)
            return CommittedEdit(range: lo..<(hi - delta), replacement: String(decoding: a[lo..<hi], as: UTF16.self),
                                 act: .redo)
        }
    }

    /// The editor side of a session: the text, its ids, the editor's own
    /// undo and redo stacks, and the memory and model under test.
    struct Session {
        var doc: Doc
        let held: Bool
        var memory = ParagraphEditIdentity.Memory()
        var model = EditIdentityModel()
        var undoGroups: [UndoGroup] = []
        var redoGroups: [UndoGroup] = []
        /// Bumped whenever the memory is reseeded (a fallback, a change
        /// outside the door, a fresh document): a group made within the
        /// current epoch, undone or redone in order, must never fall back.
        var epoch = 0
        var recordsInEpoch = 0
        var lastWasTyping = false
        var counts: [String: Int] = [:]
        var deliveries = 0
        var failures: [IdentityFallback.Reason: Int] = [:]
        var returnedBy: [String: Int] = [:]
        var problem: String?

        mutating func count(_ key: String) { counts[key, default: 0] += 1 }

        /// One delivery through both `choose` and the model.
        @discardableResult
        mutating func deliver(_ edits: [CommittedEdit], label: String, group: Bool = true,
                              coalesce: Bool = false) -> Result<ParagraphEditIdentity.Outcome, IdentityFallback.Reason>? {
            guard problem == nil else { return nil }
            let startEpoch = epoch
            let beforeText = doc.text
            let beforeIds = doc.paragraphs.map(\.id)
            var units = Array(beforeText.utf16)
            for e in edits {
                guard e.range.lowerBound >= 0, e.range.upperBound <= units.count else { return nil }
                units.replaceSubrange(e.range, with: Array(e.replacement.utf16))
            }
            let afterText = String(decoding: units, as: UTF16.self)
            guard Array(afterText.utf16) == units else { return nil }   // never split a surrogate pair
            // The editor's undo manager: a delivery joins the open typing
            // group or starts a group, and the door is told when one starts.
            let joins = group && coalesce && lastWasTyping && undoGroups.last.map {
                $0.after == beforeText && $0.epoch == startEpoch
            } == true
            if group, !joins {
                memory.noteUndoGroupBoundary()
                model.noteUndoGroupBoundary()
            }
            let modelResult = model.deliver(before: doc.paragraphs, beforeText: beforeText, edits: edits,
                                            afterText: afterText, heldBlanks: held)
            let got = ParagraphEditIdentity.choose(before: doc.paragraphs, beforeText: beforeText, edits: edits,
                                                   afterText: afterText, preservesHeldBlankLines: held,
                                                   memory: &memory)
            deliveries += 1
            if got != modelResult {
                problem = "choose ≠ model at \(label): before=\(beforeText.debugDescription) ids=\(doc.paragraphs.map(\.id)) edits=\(edits)\n got \(got)\n want \(modelResult)"
                return got
            }
            switch got {
            case .success(let outcome):
                if let broken = model.joinWithoutWitness(outcome) { problem = "\(broken) at \(label)" }
                let beforeIds = Set(doc.paragraphs.map(\.id))
                var seen = Set<String>()
                for slot in outcome.slots {
                    switch slot {
                    case .kept(let id):
                        if !seen.insert(id).inserted { problem = "id twice at \(label)" }
                        if !beforeIds.contains(id) { problem = "kept id not in before at \(label)" }
                    case .returned(let id):
                        if !seen.insert(id).inserted { problem = "id twice at \(label)" }
                        if beforeIds.contains(id) { problem = "returned id \(id) is in before at \(label)" }
                        returnedBy[label, default: 0] += 1
                    case .new: break
                    }
                }
                doc = doc.advanced(to: afterText, by: outcome, held: held)
            case .failure(let reason):
                failures[reason, default: 0] += 1
                // Only an undo or redo the memory cannot vouch for may fall
                // back, and only as stale.
                if label != "undo" && label != "redo" {
                    problem = "a \(label) delivery fell back (\(reason)): before=\(beforeText.debugDescription) edits=\(edits)"
                } else if reason != .staleBaseline {
                    problem = "an \(label) fell back as \(reason)"
                }
                // The door's fallback: fresh ids, and the memory reseeded.
                let parsed = ParagraphParser.parse(afterText, preservesHeldBlankLines: held)
                doc.text = afterText
                doc.paragraphs = parsed.map { p in
                    doc.mintCounter += 1
                    return .init(id: Doc.id(doc.mintCounter), text: p.text)
                }
                memory.reseed(doc.paragraphs)
                model.reseed()
                epoch += 1
                recordsInEpoch = 0
                lastWasTyping = false
            }
            if group, case .success = got { recordsInEpoch += 1 }
            if group {
                redoGroups.removeAll()
                var g = joins ? undoGroups.removeLast()
                    : UndoGroup(base: beforeText, after: beforeText, baseIds: beforeIds, afterIds: beforeIds,
                                lo: edits[0].range.lowerBound, hi: edits[0].range.lowerBound,
                                deliveries: 0, epoch: startEpoch)
                for e in edits { g.extend(by: e) }
                g.after = afterText
                g.afterIds = doc.paragraphs.map(\.id)
                g.deliveries += 1
                undoGroups.append(g)
                lastWasTyping = coalesce
            }
            return got
        }

        mutating func type(_ s: String, at offset: Int, label: String, coalesce: Bool) {
            var at = offset
            for c in s {
                let piece = String(c)
                deliver([CommittedEdit(range: at..<at, replacement: piece, act: .typing)], label: label,
                        coalesce: coalesce)
                at += piece.utf16.count
            }
        }

        var ranges: [Range<Int>] {
            EditIdentityModel.locate(doc.paragraphs.map(\.text), in: Array(doc.text.utf16)) ?? []
        }
    }

    /// The one edit taking `from` to `to`: common prefix and suffix cut
    /// away, never splitting a surrogate pair.
    static func diffEdit(from: String, to: String, act: CommittedEdit.Act) -> CommittedEdit? {
        let a = Array(from.utf16), b = Array(to.utf16)
        guard a != b else { return nil }
        var p = 0
        while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
        var s = 0
        while s < a.count - p, s < b.count - p, a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }
        func isLow(_ u: UInt16) -> Bool { (0xDC00...0xDFFF).contains(u) }
        while p > 0, (p < a.count && isLow(a[p])) || (p < b.count && isLow(b[p])) { p -= 1 }
        while s > 0, (isLow(a[a.count - s])) || (isLow(b[b.count - s])) { s -= 1 }
        return CommittedEdit(range: p..<(a.count - s),
                             replacement: String(decoding: b[p..<(b.count - s)], as: UTF16.self), act: act)
    }

    func test_chooseWithMemoryEqualsTheModelOverGeneratedSessions() {
        let started = Date()
        var counts: [String: Int] = [:]
        var failures: [IdentityFallback.Reason: Int] = [:]
        var returnedBy: [String: Int] = [:]
        var deliveries = 0
        for held in [false, true] {
            for seed in 0..<50 {
                var rng = SplitMix64(seed: 0x7A5C_2000 &+ UInt64(seed) &* 104_729 &+ (held ? 1 : 0))
                var session = Session(doc: Self.freshDocument(&rng, held: held), held: held)
                for _ in 0..<60 {
                    if session.doc.paragraphs.count < 3 || session.doc.paragraphs.count > 14 {
                        session.doc = Self.freshDocument(&rng, held: held)
                        session.memory.reseed(session.doc.paragraphs)
                        session.model.reseed()
                        session.undoGroups = []; session.redoGroups = []
                        session.epoch += 1; session.recordsInEpoch = 0; session.lastWasTyping = false
                    }
                    Self.sessionStep(&session, &rng)
                    if let problem = session.problem {
                        XCTFail("seed=\(seed) held=\(held): \(problem)"); return
                    }
                }
                deliveries += session.deliveries
                counts.merge(session.counts, uniquingKeysWith: +)
                failures.merge(session.failures, uniquingKeysWith: +)
                returnedBy.merge(session.returnedBy, uniquingKeysWith: +)
            }
        }
        let required = [
            "undo×1", "undo×2", "undo×3", "redo×1", "redo×2", "undo of a coalesced run",
            "cutPaste@start", "cutPaste@middle", "cutPaste@end", "cutPaste after other edits",
            "pasteTwice", "emptyRetype@start", "emptyRetype@middle", "emptyRetype@end",
            "typeAtStartThenSplit@start", "typeAtStartThenSplit@middle", "typeAtStartThenSplit@end",
            "reseed keeping the undo stack", "reseed clearing the undo stack", "undo after reseed",
            "release", "burstStart", "burstEnd", "undo within the memory", "redo within the memory",
            "cut of one paragraph", "cut of two paragraphs", "partial cut",
            "cut undone and redone before its paste", "paste undone then pasted elsewhere",
        ] + RunBreak.allCases.map { "brokenRun@\($0.rawValue)" } + ["brokenRun kept the old words' id"] + Act.allCases.flatMap { a in Position.allCases.map { "\(a.rawValue)@\($0.rawValue)" } }
        // Each shape at least `minimum` times (the rarest, two redos in a
        // row, runs about 18).
        let minimum = 15
        for key in required { XCTAssertGreaterThanOrEqual(counts[key, default: 0], minimum, "\(key) ran too seldom") }
        for label in ["undo", "redo", "paste", "retype"] {
            XCTAssertGreaterThan(returnedBy[label, default: 0], 0, "no paragraph ever came back by \(label)")
        }
        XCTAssertGreaterThan(failures[.staleBaseline, default: 0], 0, "no undo ever fell back as stale")
        XCTAssertGreaterThan(deliveries, 5000)
        let summary = required.map { "\($0)=\(counts[$0, default: 0])" }.joined(separator: " ")
        print("EditIdentitySessions: \(deliveries) deliveries in \(String(format: "%.2f", Date().timeIntervalSince(started))) s; returned by \(returnedBy); fallbacks \(failures); \(summary)")
    }

    /// The editor's ⌘Z: pops its newest group and, where the range it
    /// touched is still in the text, delivers the undo. Checks the truth
    /// when the memory holds the group. Returns whether it delivered.
    @discardableResult
    static func undoOnce(_ s: inout Session) -> Bool {
        guard let group = s.undoGroups.popLast() else { return false }
        s.redoGroups.append(group)
        // The editor's stack may have outlived a change it never saw.
        guard let edit = group.undoEdit(in: s.doc.text) else { return false }
        if group.after != s.doc.text { s.count("undo after reseed") }
        if group.deliveries > 1 { s.count("undo of a coalesced run") }
        let mustReturn = group.epoch == s.epoch && group.after == s.doc.text && s.recordsInEpoch < 200
        let result = s.deliver([edit], label: "undo", group: false)
        if mustReturn {
            // The truth: the ids the paragraphs had when the group began.
            switch result {
            case .success(let outcome)?:
                if outcome.ids != group.baseIds {
                    s.problem = "an undo returned \(outcome.ids), but the group began from \(group.baseIds)"
                }
            case .failure(let reason)?: s.problem = "an undo within the memory fell back (\(reason))"
            case nil: break
            }
            s.count("undo within the memory")
        }
        s.lastWasTyping = false
        return true
    }

    /// The editor's ⇧⌘Z, likewise.
    @discardableResult
    static func redoOnce(_ s: inout Session) -> Bool {
        guard let group = s.redoGroups.popLast() else { return false }
        s.undoGroups.append(group)
        guard group.base == s.doc.text else { return false }
        let mustReturn = group.epoch == s.epoch && s.recordsInEpoch < 200
        let result = s.deliver([group.redoEdit()], label: "redo", group: false)
        if mustReturn {
            switch result {
            case .success(let outcome)?:
                if outcome.ids != group.afterIds {
                    s.problem = "a redo returned \(outcome.ids), but the group left \(group.afterIds)"
                }
            case .failure(let reason)?: s.problem = "a redo within the memory fell back (\(reason))"
            case nil: break
            }
            s.count("redo within the memory")
        }
        return true
    }

    static func sessionStep(_ s: inout Session, _ rng: inout SplitMix64) {
        func roll(_ n: UInt64) -> Int { Int(rng.next() % n) }
        // The burst and the held line come and go at random, as the
        // settle and the caret do.
        if roll(12) == 0 {
            if roll(2) == 0 {
                s.memory.noteBurstStart(text: s.doc.text); s.model.noteBurstStart(text: s.doc.text); s.count("burstStart")
            } else {
                s.memory.noteBurstEnd(); s.model.noteBurstEnd(); s.count("burstEnd")
            }
        }
        if roll(15) == 0 {
            s.memory.release(reason: .caretLeft); s.model.release(); s.count("release")
        }
        let act = SessionAct.allCases[[0, 0, 0, 0, 1, 1, 2, 2, 3, 4, 5, 6, 7, 8][roll(14)]]
        let position = Position.allCases[roll(3)]
        let ranges = s.ranges
        guard !ranges.isEmpty else { return }
        let p = roll(UInt64(ranges.count))
        switch act {
        case .ordinary:
            let ordinary = Act.allCases[roll(UInt64(Act.allCases.count))]
            let deliveries = deliveries(act: ordinary, position: position, doc: s.doc, rng: &rng)
            guard !deliveries.isEmpty else { return }
            s.count("\(ordinary.rawValue)@\(position.rawValue)")
            let typing = ordinary == .type || ordinary == .deleteBack || ordinary == .return1
            for edits in deliveries { s.deliver(edits, label: "ordinary", coalesce: typing && roll(2) == 0) }
        case .undo:
            var done = 0
            for _ in 0..<(1 + roll(3)) where undoOnce(&s) { done += 1 }
            if done > 0 { s.count("undo×\(done)") }
        case .redo:
            var done = 0
            for _ in 0..<(1 + roll(2)) where redoOnce(&s) { done += 1 }
            if done > 0 { s.count("redo×\(done)") }
        case .cutPaste, .pasteTwice:
            // Cut one whole paragraph with the blank line after it (or before
            // it, for the last), two whole paragraphs, or part of one or two;
            // maybe edit elsewhere; then paste it.
            let r = ranges[p]
            let units = Array(s.doc.text.utf16)
            let cutRange: Range<Int>
            switch roll(4) {
            case 0 where p + 2 < ranges.count:
                cutRange = r.lowerBound..<ranges[p + 2].lowerBound
                s.count("cut of two paragraphs")
            case 1 where p + 1 < ranges.count:
                let from = characterBoundary(in: s.doc.text, near: r.lowerBound + r.count / 2)
                let next = ranges[p + 1]
                let to = roll(2) == 0 ? r.upperBound : characterBoundary(in: s.doc.text, near: next.lowerBound + next.count / 2)
                guard from < to else { return }
                cutRange = from..<to
                s.count("partial cut")
            default:
                if p + 1 < ranges.count { cutRange = r.lowerBound..<ranges[p + 1].lowerBound }
                else if p > 0 { cutRange = ranges[p - 1].upperBound..<r.upperBound }
                else { return }
                s.count("cut of one paragraph")
            }
            let clip = String(decoding: units[cutRange], as: UTF16.self)
            let token = "cut-\(s.deliveries)"
            s.deliver([CommittedEdit(range: cutRange, replacement: "", act: .cut(token: token))], label: "cut")
            if roll(5) == 0, undoOnce(&s), redoOnce(&s) { s.count("cut undone and redone before its paste") }
            if act == .cutPaste, roll(2) == 0 {
                let other = Act.allCases[roll(4)]
                for edits in deliveries(act: other, position: Position.allCases[roll(3)], doc: s.doc, rng: &rng) {
                    s.deliver(edits, label: "ordinary")
                }
                s.count("cutPaste after other edits")
            }
            let times = act == .pasteTwice ? 2 : 1
            for _ in 0..<times {
                let now = s.ranges
                guard !now.isEmpty else { return }
                let target = now[roll(UInt64(now.count))]
                let at: Int
                switch position {
                case .start: at = target.lowerBound
                case .end: at = target.upperBound
                case .middle: at = characterBoundary(in: s.doc.text, near: target.lowerBound + target.count / 2)
                }
                let text = position == .end ? "\n\n" + clip.trimmingCharacters(in: .newlines) : clip
                s.deliver([CommittedEdit(range: at..<at, replacement: text, act: .paste(token: token))], label: "paste")
                if act == .cutPaste, roll(4) == 0, undoOnce(&s) {
                    // Pasted in the wrong place: undo, paste elsewhere.
                    let again = s.ranges
                    guard !again.isEmpty else { return }
                    let other = again[roll(UInt64(again.count))].lowerBound
                    s.deliver([CommittedEdit(range: other..<other, replacement: clip, act: .paste(token: token))],
                              label: "paste")
                    s.count("paste undone then pasted elsewhere")
                }
            }
            s.count(act == .pasteTwice ? "pasteTwice" : "cutPaste@\(position.rawValue)")
        case .emptyRetype:
            // Backspace from the paragraph's end until it is gone, then type
            // where it stood: at once (start), after a release (middle), or
            // after an edit elsewhere (end).
            var end = ranges[p].upperBound
            let begin = ranges[p].lowerBound
            while end > begin {
                let from = previousCharacter(in: s.doc.text, before: end)
                s.deliver([CommittedEdit(range: from..<end, replacement: "", act: .typing)], label: "empty", coalesce: true)
                end = from
            }
            switch position {
            case .start: break
            case .middle: s.memory.release(reason: .caretLeft); s.model.release()
            case .end:
                if let edits = deliveries(act: .type, position: .end, doc: s.doc, rng: &rng).first,
                   let e = edits.first, e.range.lowerBound > begin {
                    s.deliver(edits, label: "ordinary")
                }
            }
            s.type("FADE OUT:", at: begin, label: "retype", coalesce: true)
            s.count("emptyRetype@\(position.rawValue)")
        case .typeAtStartThenSplit:
            // b4 in a burst: words typed at a paragraph's start (or middle,
            // or end), then Return twice.
            let r = ranges[p]
            let at: Int
            switch position {
            case .start: at = r.lowerBound
            case .end: at = r.upperBound
            case .middle: at = characterBoundary(in: s.doc.text, near: r.lowerBound + r.count / 2)
            }
            s.memory.noteBurstStart(text: s.doc.text); s.model.noteBurstStart(text: s.doc.text)
            s.type("Inserted.", at: at, label: "burst", coalesce: true)
            let split = at + "Inserted.".utf16.count
            s.deliver([CommittedEdit(range: split..<split, replacement: "\n", act: .typing)], label: "burst", coalesce: true)
            s.deliver([CommittedEdit(range: (split + 1)..<(split + 1), replacement: "\n", act: .typing)],
                      label: "burst", coalesce: true)
            if roll(2) == 0 { s.memory.noteBurstEnd(); s.model.noteBurstEnd() }
            s.count("typeAtStartThenSplit@\(position.rawValue)")
        case .brokenRunThenSplit:
            brokenRunThenSplit(&s, p: p, &rng)
        case .reseed:
            // A change outside the door (a merge): one character replaced,
            // ids reminted by the fallback, the memory reseeded; the editor's
            // undo stack kept or cleared.
            var units = Array(s.doc.text.utf16)
            let i = roll(UInt64(max(units.count, 1)))
            if i < units.count, !(0xD800...0xDFFF).contains(units[i]) { units[i] = 0x2A }   // "*"
            let text = String(decoding: units, as: UTF16.self)
            s.doc.text = text
            s.doc.paragraphs = ParagraphParser.parse(text, preservesHeldBlankLines: s.held).map { p in
                s.doc.mintCounter += 1
                return .init(id: Doc.id(s.doc.mintCounter), text: p.text)
            }
            s.memory.reseed(s.doc.paragraphs)
            s.model.reseed()
            s.epoch += 1; s.recordsInEpoch = 0; s.lastWasTyping = false
            if roll(2) == 0 {
                s.count("reseed keeping the undo stack")
            } else {
                s.undoGroups = []; s.redoGroups = []
                s.count("reseed clearing the undo stack")
            }
        }
    }
}

extension EditIdentityGeneratedTests {
    /// I2 in a session: `Ins` typed at paragraph `p`'s start, the run
    /// broken (a paste elsewhere, an undo of the last key and the key
    /// retyped, another device's merge into another paragraph, typing in
    /// another paragraph), `erted.` typed on, Return twice. The door is told
    /// typing resumed after each break, as the editor tells it. `choose`
    /// equals the model at every delivery (`deliver`), and, where nothing
    /// fell back, the paragraph holding `p`'s old words keeps `p`'s id.
    static func brokenRunThenSplit(_ s: inout Session, p: Int, _ rng: inout SplitMix64) {
        func roll(_ n: UInt64) -> Int { Int(rng.next() % n) }
        let ranges = s.ranges
        guard ranges.count >= 2 else { return }
        let original = s.doc.paragraphs[p]
        guard original.text.utf16.contains(where: EditIdentityModel.isWritten) else { return }
        let others = ranges.indices.filter { $0 != p }
        let other = others[roll(UInt64(others.count))]
        let kind = RunBreak.allCases[roll(UInt64(RunBreak.allCases.count))]
        let startEpoch = s.epoch
        var caret = ranges[p].lowerBound
        s.memory.noteTypingResumed(text: s.doc.text); s.model.noteTypingResumed(text: s.doc.text)
        s.type("Ins", at: caret, label: "burst", coalesce: kind != .undoAndRetype)
        caret += 3
        var merged = false
        switch kind {
        case .paste, .typingElsewhere:
            let now = s.ranges
            guard other < now.count else { return }
            let at = now[other].upperBound
            if kind == .typingElsewhere {
                s.memory.noteTypingResumed(text: s.doc.text); s.model.noteTypingResumed(text: s.doc.text)
            }
            let piece = kind == .paste ? " Q" : " Z"
            let act: CommittedEdit.Act = kind == .paste ? .paste(token: "none-\(s.deliveries)") : .typing
            s.deliver([CommittedEdit(range: at..<at, replacement: piece, act: act)], label: "ordinary")
            if at <= caret { caret += piece.utf16.count }
        case .undoAndRetype:
            guard undoOnce(&s) else { return }
            caret -= 1
            s.memory.noteTypingResumed(text: s.doc.text); s.model.noteTypingResumed(text: s.doc.text)
            s.type("s", at: caret, label: "burst", coalesce: false)
            caret += 1
        case .merge:
            // Another device's edit to `other`: one written character
            // replaced, every id kept (the paragraph's words changed under
            // its own id), the memory reseeded carrying the burst.
            let now = s.ranges
            guard other < now.count else { return }
            var units = Array(s.doc.text.utf16)
            guard let i = now[other].first(where: { EditIdentityModel.isWritten(units[$0]) && !(0xD800...0xDFFF).contains(units[$0]) && units[$0] != 0x2A }) else { return }
            let oldText = s.doc.text, oldIds = s.doc.paragraphs.map(\.id)
            units[i] = 0x2A
            let text = String(decoding: units, as: UTF16.self)
            let parsed = ParagraphParser.parse(text, preservesHeldBlankLines: s.held)
            guard parsed.count == oldIds.count,
                  zip(parsed, s.doc.paragraphs).enumerated().allSatisfy({ k, pair in k == other || pair.0.text == pair.1.text })
            else { return }
            s.doc.text = text
            s.doc.paragraphs = zip(oldIds, parsed).map { .init(id: $0, text: $1.text) }
            s.memory.reseed(s.doc.paragraphs, carryingTypedRunsFrom: oldText, oldIds: oldIds, to: text, newIds: oldIds,
                            preservesHeldBlankLines: s.held)
            s.model.reseed(carryingFrom: oldText, oldIds: oldIds, to: text, newIds: oldIds, heldBlanks: s.held)
            s.epoch += 1; s.recordsInEpoch = 0; s.lastWasTyping = false
            s.undoGroups = []; s.redoGroups = []
            merged = true
        }
        s.memory.noteTypingResumed(text: s.doc.text); s.model.noteTypingResumed(text: s.doc.text)
        s.type("erted.", at: caret, label: "burst", coalesce: true)
        let split = caret + "erted.".utf16.count
        s.deliver([CommittedEdit(range: split..<split, replacement: "\n", act: .typing)], label: "burst", coalesce: true)
        s.deliver([CommittedEdit(range: (split + 1)..<(split + 1), replacement: "\n", act: .typing)],
                  label: "burst", coalesce: true)
        guard s.problem == nil else { return }
        s.count("brokenRun@\(kind.rawValue)")
        // Nothing fell back (the merge's own reseed aside): the old words
        // keep the id, the typed line is new.
        // Read by place: the paragraph count is unchanged by every break,
        // and a generated text may hold the same words twice.
        guard s.epoch == startEpoch + (merged ? 1 : 0), p + 1 < s.doc.paragraphs.count,
              s.doc.paragraphs[p].text == "Inserted.", s.doc.paragraphs[p + 1].text == original.text else { return }
        let k = p + 1
        if s.doc.paragraphs[k].id != original.id || s.doc.paragraphs[k - 1].id == original.id {
            s.problem = "brokenRun@\(kind.rawValue): the old words \(original.text.debugDescription) lost id \(original.id) to the typed line"
            return
        }
        s.count("brokenRun kept the old words' id")
    }
}

extension ParagraphEditIdentity.Outcome {
    /// The ids of the paragraphs that kept or got back an identity, in order.
    var ids: [String] {
        slots.compactMap { slot in
            switch slot { case .kept(let id), .returned(let id): return id; case .new: return nil }
        }
    }
}
