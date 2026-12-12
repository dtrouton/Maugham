import Foundation
import XCTest
@testable import MaughamCore

/// The spike's scenarios (docs/superpowers/notes/2026-12-11-edit-range-ids-spike.md)
/// with their right answers, as `ParagraphEditIdentity.choose` must give
/// them. Labels: "1"… is a paragraph's position before the first edit,
/// "new" a fresh id.
final class ParagraphEditIdentityTests: XCTestCase {

    static let prose = ["Alpha one two three four.", "Bravo five six seven eight.",
                        "Charlie nine ten eleven twelve.", "Delta thirteen fourteen.", "Echo fifteen sixteen."]
    static let sixCuts = Array(repeating: "CUT TO:", count: 6)
    static let screenplay = ["INT. KITCHEN - NIGHT", "Mara stands at the sink.", "MARA\nWhere is the key?",
                             "CUT TO:", "EXT. GARDEN - NIGHT", "MARA\nHere it is."]
    static let replaceText = ["The cat sat.", "The dog ran.", "A bird flew.", "The end."]
    static let ids = ["a001", "a002", "a003", "a004", "a005", "a006", "a007"]

    /// A document under edit: each delivery goes through `choose`; new
    /// paragraphs get fresh ids.
    struct Run {
        let held: Bool
        var text: String
        var paragraphs: [ParagraphEditIdentity.Paragraph]
        var outcomes: [ParagraphEditIdentity.Outcome] = []
        var minted = 0
        let original: [String]

        init(_ paragraphs: [String], held: Bool = false) {
            self.held = held
            text = paragraphs.joined(separator: "\n\n")
            self.paragraphs = zip(ParagraphEditIdentityTests.ids, paragraphs).map { .init(id: $0, text: $1) }
            original = self.paragraphs.map(\.id)
        }

        func offset(of needle: String, occurrence: Int = 1, end: Bool = false) -> Int {
            let ns = text as NSString
            var from = 0
            var r = NSRange(location: NSNotFound, length: 0)
            for _ in 0..<occurrence {
                r = ns.range(of: needle, range: NSRange(location: from, length: ns.length - from))
                from = NSMaxRange(r)
            }
            precondition(r.location != NSNotFound, "no \(needle)")
            return end ? NSMaxRange(r) : r.location
        }

        mutating func deliver(_ edits: [CommittedEdit], file: StaticString = #filePath, line: UInt = #line) {
            var units = Array(text.utf16)
            for e in edits { units.replaceSubrange(e.range, with: Array(e.replacement.utf16)) }
            let after = String(decoding: units, as: UTF16.self)
            var memory = ParagraphEditIdentity.Memory()
            let result = ParagraphEditIdentity.choose(before: paragraphs, beforeText: text, edits: edits,
                                                      afterText: after, preservesHeldBlankLines: held,
                                                      memory: &memory)
            guard case .success(let outcome) = result else {
                XCTFail("fell back: \(result)", file: file, line: line); return
            }
            outcomes.append(outcome)
            let parsed = ParagraphParser.parse(after, preservesHeldBlankLines: held)
            XCTAssertEqual(parsed.count, outcome.slots.count, file: file, line: line)
            paragraphs = zip(parsed, outcome.slots).map { p, slot in
                switch slot {
                case .kept(let id), .returned(let id): return .init(id: id, text: p.text)
                case .new: minted += 1; return .init(id: "n\(String(format: "%03d", minted))", text: p.text)
                }
            }
            text = after
        }
        mutating func insert(_ s: String, at offset: Int) {
            deliver([CommittedEdit(range: offset..<offset, replacement: s, act: .typing)])
        }
        mutating func type(_ s: String, at offset: Int) {
            var at = offset
            for c in s { insert(String(c), at: at); at += String(c).utf16.count }
        }
        mutating func replace(_ range: Range<Int>, with s: String, act: CommittedEdit.Act = .typing) {
            deliver([CommittedEdit(range: range, replacement: s, act: act)])
        }
        var labels: [String] {
            paragraphs.map { p in original.firstIndex(of: p.id).map { String($0 + 1) } ?? "new" }
        }
    }

    // a2: select the 4th CUT TO: and type FADE OUT: over it.
    func test_a2_selectAndTypeOverALookAlike_keepsItsId() {
        for held in [false, true] {
            var run = Run(Self.sixCuts, held: held)
            let at = run.offset(of: "CUT TO:", occurrence: 4)
            run.replace(at..<(at + 7), with: "F")
            run.type("ADE OUT:", at: at + 1)
            XCTAssertEqual(run.labels, ["1", "2", "3", "4", "5", "6"], "held=\(held)")
            XCTAssertEqual(run.paragraphs[3].text, "FADE OUT:")
        }
    }

    func test_b0_oneReturnIsALineBreak() {
        var run = Run(Self.prose)
        run.insert("\n", at: run.offset(of: "Bravo five", end: true))
        XCTAssertEqual(run.labels, ["1", "2", "3", "4", "5"])
    }

    func test_b1_twoReturnsSplit_theLeadingHalfKeeps() {
        var run = Run(Self.prose)
        let at = run.offset(of: "Bravo five", end: true)
        run.insert("\n", at: at)
        run.insert("\n", at: at + 1)
        XCTAssertEqual(run.labels, ["1", "2", "new", "3", "4", "5"])
        XCTAssertEqual(run.outcomes.last?.split, [.init(from: "a002", newIndex: 2)])
        XCTAssertEqual(run.outcomes.last?.absorbed, [])
    }

    func test_b1f_returnAfterACue_splitsAndTheCueKeeps() {
        var run = Run(Self.screenplay, held: true)
        let at = run.offset(of: "MARA", end: true)
        run.insert("\n", at: at)
        XCTAssertEqual(run.labels, ["1", "2", "3", "new", "4", "5", "6"])
        run.insert("\n", at: at + 1)
        XCTAssertEqual(run.labels, ["1", "2", "3", "new", "4", "5", "6"])
    }

    func test_b2_returnsAtAParagraphsStart_changeNothing() {
        var run = Run(Self.prose)
        let at = run.offset(of: "Charlie")
        run.insert("\n", at: at)
        run.insert("\n", at: at + 1)
        XCTAssertEqual(run.labels, ["1", "2", "3", "4", "5"])
    }

    func test_b3_returnsAtTheEndThenNewWords_makeANewParagraph() {
        var run = Run(Self.prose)
        let at = run.offset(of: "eight.", end: true)
        run.insert("\n", at: at)
        run.insert("\n", at: at + 1)
        run.type("New words.", at: at + 2)
        XCTAssertEqual(run.labels, ["1", "2", "new", "3", "4", "5"])
        XCTAssertEqual(run.paragraphs[2].text, "New words.")
    }

    func test_b5_aHeldBlankInsideDialogue_isNoSplit() {
        var run = Run(Self.screenplay, held: true)
        var at = run.offset(of: "Where is the key?", end: true)
        for s in ["\n", " ", " ", "\n"] { run.insert(s, at: at); at += 1 }
        run.type("Tell me.", at: at)
        XCTAssertEqual(run.labels, ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(run.paragraphs[2].text, "MARA\nWhere is the key?\n  \nTell me.")
    }

    func test_c1_backspaceAtAParagraphsStart_joinsIntoTheUpper() {
        var run = Run(Self.prose)
        let at = run.offset(of: "Charlie")
        run.replace((at - 1)..<at, with: "")
        XCTAssertEqual(run.labels, ["1", "2", "4", "5"])
        XCTAssertEqual(run.outcomes.last?.absorbed, [.init(from: "a003", into: "a002")])
    }

    func test_c1b_backspaceTwiceAtAParagraphsStart() {
        var run = Run(Self.prose)
        let at = run.offset(of: "Charlie")
        run.replace((at - 1)..<at, with: "")
        run.replace((at - 2)..<(at - 1), with: "")
        XCTAssertEqual(run.labels, ["1", "2", "4", "5"])
        XCTAssertEqual(run.paragraphs[1].text, "Bravo five six seven eight.Charlie nine ten eleven twelve.")
    }

    func test_c2_forwardDeleteAtAParagraphsEnd_joinsIntoTheUpper() {
        var run = Run(Self.prose)
        let at = run.offset(of: "eight.", end: true)
        run.replace(at..<(at + 1), with: "")
        XCTAssertEqual(run.labels, ["1", "2", "4", "5"])
        XCTAssertEqual(run.outcomes.last?.absorbed, [.init(from: "a003", into: "a002")])
    }

    func test_d1_selectAcrossThreeAndType() {
        var run = Run(Self.prose)
        let from = run.offset(of: "six"), to = run.offset(of: "thirteen", end: true)
        run.replace(from..<to, with: "X")
        XCTAssertEqual(run.labels, ["1", "2", "5"])
        // 3's words are all gone (removed); 4's tail stands inside 2.
        XCTAssertEqual(run.outcomes.last?.absorbed, [.init(from: "a004", into: "a002")])
    }

    func test_d2_selectAcrossTwoAndDelete() {
        var run = Run(Self.prose)
        let from = run.offset(of: "six"), to = run.offset(of: "ten", end: true)
        run.replace(from..<to, with: "")
        XCTAssertEqual(run.labels, ["1", "2", "4", "5"])
        XCTAssertEqual(run.outcomes.last?.absorbed, [.init(from: "a003", into: "a002")])
    }

    func test_e4_aPastedCopyAboveItsOriginal_isNew() {
        var run = Run(Self.prose)
        let from = run.offset(of: "Charlie"), to = run.offset(of: "Delta")
        let copy = (run.text as NSString).substring(with: NSRange(location: from, length: to - from))
        run.replace(from..<from, with: copy, act: .paste(token: nil))
        XCTAssertEqual(run.labels, ["1", "2", "new", "3", "4", "5"])
        XCTAssertEqual(run.outcomes.last?.split, [])
    }

    func test_h1m_replaceAllAsSeparateRanges_keepsEveryId() {
        var run = Run(Self.replaceText)
        run.deliver([42..<45, 14..<17, 0..<3].map { CommittedEdit(range: $0, replacement: "A", act: .typing) })
        XCTAssertEqual(run.text, "A cat sat.\n\nA dog ran.\n\nA bird flew.\n\nA end.")
        XCTAssertEqual(run.labels, ["1", "2", "3", "4"])
    }

    func test_h2_replaceOne() {
        var run = Run(Self.replaceText)
        let at = run.offset(of: "The", occurrence: 2)
        run.replace(at..<(at + 3), with: "A")
        XCTAssertEqual(run.labels, ["1", "2", "3", "4"])
    }

    func test_inPlaceWithAnEqualCount_isPositional() {
        var run = Run(Self.sixCuts)
        // One edit rewriting paragraphs 2–4 whole, same count: positional.
        let from = run.offset(of: "CUT TO:", occurrence: 2), to = run.offset(of: "CUT TO:", occurrence: 4, end: true)
        run.replace(from..<to, with: "A\n\nB\n\nC", act: .inPlace)
        XCTAssertEqual(run.labels, ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(run.outcomes.last, .init(slots: run.original.map { .kept($0) }, absorbed: [], split: []))
    }

    func test_noEditAndNoChange_keepsEverything_butAChangeWithNoReportFallsBack() {
        let before = Self.prose.enumerated().map { ParagraphEditIdentity.Paragraph(id: Self.ids[$0], text: $1) }
        let text = Self.prose.joined(separator: "\n\n")
        var memory = ParagraphEditIdentity.Memory()
        XCTAssertEqual(ParagraphEditIdentity.choose(before: before, beforeText: text, edits: [], afterText: text,
                                                    preservesHeldBlankLines: false, memory: &memory),
                       .success(.init(slots: before.map { .kept($0.id) }, absorbed: [], split: [])))
        XCTAssertEqual(ParagraphEditIdentity.choose(before: before, beforeText: text, edits: [], afterText: text + "x",
                                                    preservesHeldBlankLines: false, memory: &memory),
                       .failure(.noReport))
    }

    func test_inconsistentEditsFallBack() {
        let before = Self.prose.enumerated().map { ParagraphEditIdentity.Paragraph(id: Self.ids[$0], text: $1) }
        let text = Self.prose.joined(separator: "\n\n")
        var memory = ParagraphEditIdentity.Memory()
        // The edit says "x" at 0; the text after has "y" there.
        XCTAssertEqual(ParagraphEditIdentity.choose(
            before: before, beforeText: text, edits: [CommittedEdit(range: 0..<0, replacement: "x", act: .typing)],
            afterText: "y" + text, preservesHeldBlankLines: false, memory: &memory), .failure(.inconsistent))
        // A change elsewhere that no edit reported.
        XCTAssertEqual(ParagraphEditIdentity.choose(
            before: before, beforeText: text, edits: [CommittedEdit(range: 0..<0, replacement: "x", act: .typing)],
            afterText: "x" + text + "!", preservesHeldBlankLines: false, memory: &memory), .failure(.inconsistent))
        // A range outside the text.
        let n = text.utf16.count
        XCTAssertEqual(ParagraphEditIdentity.choose(
            before: before, beforeText: text, edits: [CommittedEdit(range: n..<(n + 1), replacement: "", act: .typing)],
            afterText: text, preservesHeldBlankLines: false, memory: &memory), .failure(.inconsistent))
        // The second edit's range lies outside the text the first left.
        XCTAssertEqual(ParagraphEditIdentity.choose(
            before: before, beforeText: text,
            edits: [CommittedEdit(range: 0..<n, replacement: "x", act: .typing),
                    CommittedEdit(range: 2..<2, replacement: "y", act: .typing)],
            afterText: "xy", preservesHeldBlankLines: false, memory: &memory), .failure(.inconsistent))
    }

    func test_paragraphsThatDoNotDescribeTheTextFallBackAsStale() {
        var before = Self.prose.enumerated().map { ParagraphEditIdentity.Paragraph(id: Self.ids[$0], text: $1) }
        let text = Self.prose.joined(separator: "\n\n")
        var memory = ParagraphEditIdentity.Memory()
        let edit = CommittedEdit(range: 0..<0, replacement: "x", act: .typing)
        XCTAssertEqual(ParagraphEditIdentity.choose(before: Array(before.dropLast()), beforeText: text, edits: [edit],
                                                    afterText: "x" + text, preservesHeldBlankLines: false,
                                                    memory: &memory), .failure(.staleBaseline))
        before[1].text = "Bravo changed elsewhere."
        XCTAssertEqual(ParagraphEditIdentity.choose(before: before, beforeText: text, edits: [edit],
                                                    afterText: "x" + text, preservesHeldBlankLines: false,
                                                    memory: &memory), .failure(.staleBaseline))
    }

    func test_parserDisagreementFallsBack() {
        let before = Self.prose.enumerated().map { ParagraphEditIdentity.Paragraph(id: Self.ids[$0], text: $1) }
        let text = Self.prose.joined(separator: "\n\n")
        let at = (text as NSString).range(of: "Charlie").location
        var memory = ParagraphEditIdentity.Memory()
        let edits = [CommittedEdit(range: at..<at, replacement: "x", act: .typing)]
        var after = text
        after.insert("x", at: String.Index(utf16Offset: at, in: text))
        // A splitter that disagrees with ParagraphParser in the edited window.
        let wrong: ParagraphEditIdentity.WindowSplitter = { units, bounds, held in
            ParagraphSpans.spans(units, in: bounds, preservesHeldBlankLines: held).map {
                ParagraphSpans.Span(range: $0.range, text: $0.text + "?")
            }
        }
        XCTAssertEqual(ParagraphEditIdentity.choose(before: before, beforeText: text, edits: edits, afterText: after,
                                                    preservesHeldBlankLines: false, memory: &memory,
                                                    windowSplitter: wrong), .failure(.parserDisagrees))
        // The control: the real splitter on the same step chooses.
        XCTAssertNoThrow(try ParagraphEditIdentity.choose(before: before, beforeText: text, edits: edits,
                                                          afterText: after, preservesHeldBlankLines: false,
                                                          memory: &memory).get())
    }
}
