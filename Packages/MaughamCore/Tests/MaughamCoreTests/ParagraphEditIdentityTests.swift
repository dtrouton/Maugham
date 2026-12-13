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

// MARK: - Memory (Task 2): the facts a range alone does not carry

extension ParagraphEditIdentityTests {

    /// A document under edit with one `Memory` across deliveries, as the
    /// editor keeps one. Each delivery returns the result; new paragraphs
    /// get fresh ids.
    struct MemoryRun {
        var run: Run
        var memory = ParagraphEditIdentity.Memory()
        var results: [Result<ParagraphEditIdentity.Outcome, IdentityFallback.Reason>] = []
        /// While set, deliveries join the open undo group (a coalesced
        /// typing run); otherwise each ordinary delivery starts its own, as
        /// the editor's undo manager would tell the door.
        var coalescing = false

        init(_ paragraphs: [String], held: Bool = false) {
            run = Run(paragraphs, held: held)
        }
        var text: String { run.text }
        var labels: [String] { run.labels }
        var last: ParagraphEditIdentity.Outcome? { try? results.last?.get() }

        @discardableResult
        mutating func deliver(_ edits: [CommittedEdit]) -> Result<ParagraphEditIdentity.Outcome, IdentityFallback.Reason> {
            var units = Array(run.text.utf16)
            for e in edits { units.replaceSubrange(e.range, with: Array(e.replacement.utf16)) }
            let after = String(decoding: units, as: UTF16.self)
            if !coalescing, !edits.contains(where: { $0.act == .undo || $0.act == .redo }) {
                memory.noteUndoGroupBoundary()
            }
            let result = ParagraphEditIdentity.choose(before: run.paragraphs, beforeText: run.text, edits: edits,
                                                      afterText: after, preservesHeldBlankLines: run.held,
                                                      memory: &memory)
            results.append(result)
            let parsed = ParagraphParser.parse(after, preservesHeldBlankLines: run.held)
            switch result {
            case .success(let outcome):
                run.outcomes.append(outcome)
                run.paragraphs = zip(parsed, outcome.slots).map { p, slot in
                    switch slot {
                    case .kept(let id), .returned(let id): return .init(id: id, text: p.text)
                    case .new: run.minted += 1; return .init(id: "n\(String(format: "%03d", run.minted))", text: p.text)
                    }
                }
            case .failure:
                run.paragraphs = parsed.map { p in
                    run.minted += 1
                    return .init(id: "f\(String(format: "%03d", run.minted))", text: p.text)
                }
                memory.reseed(run.paragraphs)
            }
            run.text = after
            return result
        }
        @discardableResult
        mutating func edit(_ range: Range<Int>, _ s: String, _ act: CommittedEdit.Act = .typing)
            -> Result<ParagraphEditIdentity.Outcome, IdentityFallback.Reason> {
            deliver([CommittedEdit(range: range, replacement: s, act: act)])
        }
        mutating func type(_ s: String, at offset: Int) {
            var at = offset
            for c in s { edit(at..<at, String(c)); at += String(c).utf16.count }
        }
        /// The editor's ⌘Z/⇧⌘Z: one proposal taking the text to `target`.
        @discardableResult
        mutating func undo(to target: String, act: CommittedEdit.Act = .undo)
            -> Result<ParagraphEditIdentity.Outcome, IdentityFallback.Reason> {
            deliver([EditIdentityGeneratedTests.diffEdit(from: run.text, to: target, act: act)!])
        }
        func offset(of needle: String, occurrence: Int = 1, end: Bool = false) -> Int {
            run.offset(of: needle, occurrence: occurrence, end: end)
        }
        func returned(_ id: String) -> Bool { last?.slots.contains(.returned(id)) ?? false }
    }

    // f1/f2/f2b: delete a paragraph, ⌘Z, ⇧⌘Z, ⌘Z.
    func test_f1_f2_f2b_undoAndRedoOfADeletedParagraph() {
        var r = MemoryRun(Self.prose)
        let start = r.text
        let from = r.offset(of: "Charlie"), to = r.offset(of: "Delta")
        r.edit(from..<to, "")
        let deleted = r.text
        XCTAssertEqual(r.labels, ["1", "2", "4", "5"])
        r.undo(to: start)
        XCTAssertEqual(r.labels, ["1", "2", "3", "4", "5"], "f1")
        XCTAssertTrue(r.returned("a003"))
        r.undo(to: deleted, act: .redo)
        XCTAssertEqual(r.labels, ["1", "2", "4", "5"], "f2")
        r.undo(to: start)
        XCTAssertEqual(r.labels, ["1", "2", "3", "4", "5"], "f2b")
        XCTAssertTrue(r.returned("a003"))
    }

    // f3: split a paragraph with Return ×2, then ⌘Z until the text is back.
    func test_f3_undoOfASplit() {
        var r = MemoryRun(Self.prose)
        let start = r.text
        let at = r.offset(of: "Bravo five", end: true)
        r.edit(at..<at, "\n")
        let afterOne = r.text
        r.edit((at + 1)..<(at + 1), "\n")
        XCTAssertEqual(r.labels, ["1", "2", "new", "3", "4", "5"])
        r.undo(to: afterOne)
        r.undo(to: start)
        XCTAssertEqual(r.labels, ["1", "2", "3", "4", "5"])
    }

    // f4: Backspace joins 3 into 2; ⌘Z brings 3 back as itself.
    func test_f4_undoOfAJoin() {
        var r = MemoryRun(Self.prose)
        let start = r.text
        let at = r.offset(of: "Charlie")
        r.edit((at - 1)..<at, "")
        XCTAssertEqual(r.labels, ["1", "2", "4", "5"])
        r.undo(to: start)
        XCTAssertEqual(r.labels, ["1", "2", "3", "4", "5"])
        XCTAssertTrue(r.returned("a003"))
    }

    // f5: typing in 1 and 4, deleting 2, then ⌘Z step by step to the start.
    func test_f5_severalUndosAcrossDeliveries() {
        var r = MemoryRun(Self.prose)
        var states = [r.text]
        var at = r.offset(of: "four", end: true)
        for c in " abc" { r.edit(at..<at, String(c)); at += 1; states.append(r.text) }
        at = r.offset(of: "fourteen", end: true)
        for c in " def" { r.edit(at..<at, String(c)); at += 1; states.append(r.text) }
        let from = r.offset(of: "Bravo"), to = r.offset(of: "Charlie")
        r.edit(from..<to, "")
        XCTAssertEqual(r.labels, ["1", "3", "4", "5"])
        for state in states.reversed() { r.undo(to: state) }
        XCTAssertEqual(r.text, states[0])
        XCTAssertEqual(r.labels, ["1", "2", "3", "4", "5"])
        XCTAssertEqual(r.results.filter { (try? $0.get()) == nil }.count, 0)
    }

    // f6: a typing run with a split in it, undone as ONE proposal.
    func test_f6_aCoalescedRunUndoneAsOneProposal() {
        var r = MemoryRun(Self.prose)
        let start = r.text
        var at = r.offset(of: "eight.", end: true)
        r.memory.noteUndoGroupBoundary()
        r.coalescing = true
        for c in " and more\n\nTail." { r.edit(at..<at, String(c)); at += String(c).utf16.count }
        XCTAssertEqual(r.labels, ["1", "2", "new", "3", "4", "5"])
        let edit = EditIdentityGeneratedTests.diffEdit(from: r.text, to: start, act: .undo)!
        XCTAssertEqual(edit.range.count, 16)
        r.deliver([edit])
        XCTAssertEqual(r.labels, ["1", "2", "3", "4", "5"])
        // The run's paragraph is gone with its words: removed, not absorbed.
        XCTAssertEqual(r.last?.absorbed, [])
        XCTAssertEqual(r.last?.slots, r.run.original.map { .kept($0) })
    }

    // a1: six CUT TO:, Backspace ×7 on the 4th, type FADE OUT: — the
    // emptied line is held and comes back as itself.
    func test_a1_anEmptiedLineRetypedReturns() {
        for held in [false, true] {
            var r = MemoryRun(Self.sixCuts, held: held)
            var at = r.offset(of: "CUT TO:", occurrence: 4, end: true)
            for _ in 0..<7 { r.edit((at - 1)..<at, ""); at -= 1 }
            XCTAssertEqual(r.labels, ["1", "2", "3", "5", "6"], "held=\(held)")
            r.type("FADE OUT:", at: at)
            XCTAssertEqual(r.labels, ["1", "2", "3", "4", "5", "6"], "held=\(held)")
            XCTAssertEqual(r.run.outcomes[7].slots[3], .returned("a004"), "the first letter brings it back")
        }
    }

    func test_aHeldLineIsDroppedByAnyOtherDeliveryAndByRelease() {
        var r = MemoryRun(Self.sixCuts)
        var at = r.offset(of: "CUT TO:", occurrence: 4, end: true)
        for _ in 0..<7 { r.edit((at - 1)..<at, ""); at -= 1 }
        let end = r.text.utf16.count
        r.edit(end..<end, "!")            // typing elsewhere: the caret left
        r.type("FADE OUT:", at: at)
        XCTAssertEqual(r.labels, ["1", "2", "3", "new", "5", "6"])

        var released = MemoryRun(Self.sixCuts)
        at = released.offset(of: "CUT TO:", occurrence: 4, end: true)
        for _ in 0..<7 { released.edit((at - 1)..<at, ""); at -= 1 }
        released.memory.release(reason: .caretLeft)
        released.type("F", at: at)
        XCTAssertEqual(released.labels, ["1", "2", "3", "new", "5", "6"])
    }

    // b4: in a burst, words typed at a paragraph's start and then split off
    // are the new paragraph; the earlier words keep the id.
    func test_b4_wordsTypedAtTheStartThenSplitOff() {
        var r = MemoryRun(Self.prose)
        r.memory.noteBurstStart(text: r.text)
        let at = r.offset(of: "Charlie")
        r.type("Inserted.", at: at)
        let split = at + 9
        r.edit(split..<split, "\n")
        r.edit((split + 1)..<(split + 1), "\n")
        XCTAssertEqual(r.labels, ["1", "2", "new", "3", "4", "5"])
        XCTAssertEqual(r.run.paragraphs[2].text, "Inserted.")
        XCTAssertEqual(r.last?.split, [.init(from: "a003", newIndex: 2)])
        // Without the burst record the convention gives the first half the id.
        var plain = MemoryRun(Self.prose)
        plain.type("Inserted.", at: at)
        plain.edit(split..<split, "\n")
        plain.edit((split + 1)..<(split + 1), "\n")
        XCTAssertEqual(plain.labels, ["1", "2", "3", "new", "4", "5"])
    }

    func test_b3_aNewParagraphTypedInABurstKeepsItsIdAcrossKeystrokes() {
        var r = MemoryRun(Self.prose)
        r.memory.noteBurstStart(text: r.text)
        let at = r.offset(of: "eight.", end: true)
        r.edit(at..<at, "\n")
        r.edit((at + 1)..<(at + 1), "\n")
        r.type("New words.", at: at + 2)
        XCTAssertEqual(r.labels, ["1", "2", "new", "3", "4", "5"])
        XCTAssertEqual(r.run.paragraphs[2].id, "n001")
    }

    // e1: cut paragraph 2 with a one-use token, paste it before 5.
    func test_e1_aCutAndPasteMovesTheParagraph() {
        var r = MemoryRun(Self.prose)
        let from = r.offset(of: "Bravo"), to = r.offset(of: "Charlie")
        let clip = (r.text as NSString).substring(with: NSRange(location: from, length: to - from))
        r.edit(from..<to, "", .cut(token: "cut-1"))
        let at = r.offset(of: "Echo")
        r.edit(at..<at, clip, .paste(token: "cut-1"))
        XCTAssertEqual(r.labels, ["1", "3", "4", "2", "5"])
        XCTAssertTrue(r.returned("a002"))
    }

    // e2: cut, type elsewhere, then paste.
    func test_e2_aCutThenTypingElsewhereThenPaste() {
        var r = MemoryRun(Self.prose)
        let from = r.offset(of: "Bravo"), to = r.offset(of: "Charlie")
        let clip = (r.text as NSString).substring(with: NSRange(location: from, length: to - from))
        r.edit(from..<to, "", .cut(token: "cut-1"))
        r.type(" more", at: r.offset(of: "four", end: true))
        let at = r.offset(of: "Echo")
        r.edit(at..<at, clip, .paste(token: "cut-1"))
        XCTAssertEqual(r.labels, ["1", "3", "4", "2", "5"])
    }

    // e3: the same clipboard pasted twice: the first is the move, the
    // second a copy.
    func test_e3_pasteTwice() {
        var r = MemoryRun(Self.prose)
        let from = r.offset(of: "Bravo"), to = r.offset(of: "Charlie")
        let clip = (r.text as NSString).substring(with: NSRange(location: from, length: to - from))
        r.edit(from..<to, "", .cut(token: "cut-1"))
        let at = r.offset(of: "Echo")
        r.edit(at..<at, clip, .paste(token: "cut-1"))
        r.edit(0..<0, clip, .paste(token: "cut-1"))
        XCTAssertEqual(r.labels, ["new", "1", "3", "4", "2", "5"])
    }

    func test_aSecondPasteOfACutIsACopy() {
        var r = MemoryRun(Self.sixCuts)
        let from = r.offset(of: "CUT TO:", occurrence: 2), to = r.offset(of: "CUT TO:", occurrence: 3)
        r.edit(from..<to, "", .cut(token: "t"))
        let end = r.text.utf16.count
        r.edit(end..<end, "\n\nCUT TO:", .paste(token: "t"))
        XCTAssertEqual(r.labels, ["1", "3", "4", "5", "6", "2"])
        r.edit(0..<0, "CUT TO:\n\n", .paste(token: "t"))
        XCTAssertEqual(r.labels, ["new", "1", "3", "4", "5", "6", "2"])
        XCTAssertEqual(r.last?.split, [])
        // A paste with no token, or another token, is a copy too.
        r.edit(0..<0, "CUT TO:\n\n", .paste(token: nil))
        XCTAssertEqual(r.labels.first, "new")
    }

    func test_reseedForgetsEverything() {
        var r = MemoryRun(Self.sixCuts)
        // An undo record, a cut marker, a held line and a burst, all live.
        let start = r.text
        let from = r.offset(of: "CUT TO:", occurrence: 2), to = r.offset(of: "CUT TO:", occurrence: 3)
        r.edit(from..<to, "", .cut(token: "t"))
        var at = r.offset(of: "CUT TO:", occurrence: 3, end: true)
        for _ in 0..<7 { r.edit((at - 1)..<at, ""); at -= 1 }
        r.memory.noteBurstStart(text: r.text)
        r.memory.reseed(r.run.paragraphs)
        // The held line: retyping is new.
        r.type("F", at: at)
        XCTAssertEqual(r.run.outcomes.last?.slots.filter { $0 == .new }.count, 1)
        // The cut: its paste is a copy.
        r.edit(0..<0, "CUT TO:\n\n", .paste(token: "t"))
        XCTAssertEqual(r.labels.first, "new")
        // The burst: typing at a start then splitting gives the convention.
        let c = r.offset(of: "F")
        let fId = r.run.paragraphs.first { $0.text == "F" }!.id
        r.memory.noteBurstStart(text: r.text)
        r.memory.reseed(r.run.paragraphs)
        r.type("X", at: c)
        r.edit((c + 1)..<(c + 1), "\n\n")
        XCTAssertEqual(r.run.paragraphs.first { $0.text == "X" }?.id, fId, "the first half keeps the id")
        // The undo memory: nothing to go back to.
        r.memory.reseed(r.run.paragraphs)
        XCTAssertEqual(r.undo(to: start), .failure(.staleBaseline))
    }

    // Review focus 2: ⌘Z after a merge that kept the undo stack returns a
    // text no delivery produced.
    func test_undoAfterAChangeOutsideTheDoorFallsBackAsStale() {
        var r = MemoryRun(Self.prose)
        let start = r.text
        let from = r.offset(of: "Charlie"), to = r.offset(of: "Delta")
        r.edit(from..<to, "")
        // A merge changes paragraph 1 underneath; the door reseeds.
        r.run.text = r.text.replacingOccurrences(of: "Alpha", with: "Alpha!")
        r.run.paragraphs[0].text = "Alpha! one two three four."
        r.memory.reseed(r.run.paragraphs)
        // The editor's kept stack undoes the deletion on top of the merge.
        let inverse = EditIdentityGeneratedTests.diffEdit(from: start.replacingOccurrences(of: "Charlie nine ten eleven twelve.\n\n", with: ""),
                                                          to: start, act: .undo)!
        let shifted = CommittedEdit(range: (inverse.range.lowerBound + 1)..<(inverse.range.upperBound + 1),
                                    replacement: inverse.replacement, act: .undo)
        XCTAssertEqual(r.deliver([shifted]), .failure(.staleBaseline))
        // Even without the reseed, the length check notices the change.
        var s = MemoryRun(Self.prose)
        s.edit(from..<to, "")
        s.run.text = s.text.replacingOccurrences(of: "Alpha", with: "Alpha!")
        s.run.paragraphs[0].text = "Alpha! one two three four."
        XCTAssertEqual(s.deliver([shifted]), .failure(.staleBaseline))
    }

    func test_anUndoMixedWithTypingIsUnsupported() {
        var r = MemoryRun(Self.prose)
        r.edit(0..<0, "x")
        XCTAssertEqual(r.deliver([CommittedEdit(range: 0..<1, replacement: "", act: .undo),
                                  CommittedEdit(range: 0..<0, replacement: "y", act: .typing)]),
                       .failure(.unsupportedAct))
    }

    func test_aRedoWithNothingUndoneFallsBack() {
        var r = MemoryRun(Self.prose)
        r.edit(0..<0, "x")
        XCTAssertEqual(r.deliver([CommittedEdit(range: 0..<1, replacement: "", act: .redo)]), .failure(.staleBaseline))
    }

    // The undo bound: an undo reaching past the oldest record kept falls
    // back; one within it returns.
    func test_anUndoPastTheBoundFallsBackAndOneWithinItReturns() {
        // One keystroke per group, five more groups than the bound keeps:
        // each of the newest `limit` groups undoes; the one before falls back.
        let limit = ParagraphEditIdentity.Memory.undoRecordLimit
        var r = MemoryRun(Self.prose)
        var at = r.offset(of: "eight.", end: true)
        for _ in 0..<(limit + 5) { r.edit(at..<at, "z"); at += 1 }
        for _ in 0..<limit {
            XCTAssertNoThrow(try r.edit((at - 1)..<at, "", .undo).get())
            at -= 1
        }
        XCTAssertEqual(r.labels, ["1", "2", "3", "4", "5"])
        XCTAssertEqual(r.edit((at - 1)..<at, "", .undo), .failure(.staleBaseline))
    }

    func test_aBurstPastItsRangeLimitFallsBackUntilItEnds() {
        let limit = ParagraphEditIdentity.Memory.burstRangeLimit
        var r = MemoryRun([String(repeating: "ab", count: limit + 2)])
        r.memory.noteBurstStart(text: r.text)
        // One run fewer than the limit, then insertions that each land
        // between two pre-burst characters, so no two runs merge.
        r.memory.burst?.typed = (0..<(limit - 1)).map { (2 * $0 + 1)..<(2 * $0 + 2) }
        r.memory.burst?.ages = [Int](repeating: 1, count: limit - 1)
        XCTAssertNoThrow(try r.edit((2 * limit + 1)..<(2 * limit + 1), "x").get())
        XCTAssertNoThrow(try r.edit((2 * limit + 3)..<(2 * limit + 3), "x").get())
        XCTAssertEqual(r.memory.burst?.overflowed, true)
        XCTAssertEqual(r.edit(0..<0, "y"), .failure(.staleBaseline))
        r.memory.noteBurstStart(text: r.text)
        XCTAssertNoThrow(try r.edit(0..<0, "y").get())
    }

    // A returned id is never one already on the page.
    func test_aCutPastedAfterItsUndoIsACopy() {
        var r = MemoryRun(Self.prose)
        let start = r.text
        let from = r.offset(of: "Bravo"), to = r.offset(of: "Charlie")
        let clip = (r.text as NSString).substring(with: NSRange(location: from, length: to - from))
        r.edit(from..<to, "", .cut(token: "cut-1"))
        r.undo(to: start)
        XCTAssertEqual(r.labels, ["1", "2", "3", "4", "5"])
        let at = r.offset(of: "Echo")
        r.edit(at..<at, clip, .paste(token: "cut-1"))
        XCTAssertEqual(r.labels, ["1", "2", "3", "4", "new", "5"])
    }
}

// MARK: - Task 1 fix round 1

extension ParagraphEditIdentityTests {

    private func choose(_ before: [(String, String)], _ text: String, _ edits: [CommittedEdit],
                        held: Bool = false) -> Result<ParagraphEditIdentity.Outcome, IdentityFallback.Reason> {
        var units = Array(text.utf16)
        for e in edits { units.replaceSubrange(e.range, with: Array(e.replacement.utf16)) }
        var memory = ParagraphEditIdentity.Memory()
        return ParagraphEditIdentity.choose(before: before.map { .init(id: $0.0, text: $0.1) }, beforeText: text,
                                            edits: edits, afterText: String(decoding: units, as: UTF16.self),
                                            preservesHeldBlankLines: held, memory: &memory)
    }

    // I1: a `before` that does not describe the text outside the window
    // falls back; it never succeeds with ids on the wrong words.
    func test_aStaleBeforeOutsideTheWindowFallsBack() {
        let before = [("a001", "One"), ("a002", "Two"), ("a003", "Three"), ("a004", "Four")]
        let r = choose(before, "Two\n\nOne\n\nThree\n\nFour",
                       [CommittedEdit(range: 21..<21, replacement: "x", act: .typing)])   // the end of "Four"
        XCTAssertEqual(r, .failure(.staleBaseline))
    }

    func test_aBeforeHoldingAnIdTwiceFallsBack() {
        let before = [("a001", "One"), ("a002", "Two"), ("a001", "Three")]
        let r = choose(before, "One\n\nTwo\n\nThree", [CommittedEdit(range: 0..<0, replacement: "x", act: .typing)])
        XCTAssertEqual(r, .failure(.staleBaseline))
    }

    func test_aBeforeMatchingACRLFTextSucceeds() {
        let before = [("a001", "MARA\nHi."), ("a002", "Two")]
        let r = choose(before, "MARA\r\nHi.\r\n\r\nTwo", [CommittedEdit(range: 0..<0, replacement: "x", act: .typing)])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001"), .kept("a002")], absorbed: [], split: [])))
    }

    // I2a: the replacement inherits the replaced paragraph only up to its
    // first paragraph break; what follows holds none of its words.
    func test_aReplacementInheritsOnlyUpToItsFirstParagraphBreak() {
        let r = choose([("a001", "CUT TO:"), ("a002", "Yes.")], "CUT TO:\n\nYes.",
                       [CommittedEdit(range: 9..<13, replacement: "x\n\ny", act: .typing)])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001"), .kept("a002"), .new], absorbed: [], split: [])))
    }

    func test_aSplitIsReportedOnlyForWordsThatWereThere() {
        // Typing over the middle of a paragraph with a break in the
        // replacement: the tail that was there before goes with the new
        // paragraph, so it is a split.
        let r = choose([("a001", "Alpha beta gamma")], "Alpha beta gamma",
                       [CommittedEdit(range: 6..<10, replacement: "x\n\ny", act: .typing)])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001"), .new], absorbed: [],
                                         split: [.init(from: "a001", newIndex: 1)])))
        // The same with nothing after the selection: no split.
        let s = choose([("a001", "Alpha beta")], "Alpha beta",
                       [CommittedEdit(range: 6..<10, replacement: "x\n\ny", act: .typing)])
        XCTAssertEqual(s, .success(.init(slots: [.kept("a001"), .new], absorbed: [], split: [])))
    }

    // I2b (ruled): replacing a selection keeps the first replaced
    // paragraph's identity whether the replacement is typed or pasted; a
    // paste with nothing selected is a copy, always new.
    func test_aPasteOverASelectionKeepsTheReplacedParagraph() {
        let before = [("a001", "One"), ("a002", "Two"), ("a003", "Three")]
        let r = choose(before, "One\n\nTwo\n\nThree",
                       [CommittedEdit(range: 5..<8, replacement: "Pasted words", act: .paste(token: nil))])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001"), .kept("a002"), .kept("a003")], absorbed: [], split: [])))
    }

    func test_aPasteWithNothingSelectedIsACopy() {
        let before = [("a001", "One"), ("a002", "Two")]
        let r = choose(before, "One\n\nTwo",
                       [CommittedEdit(range: 5..<5, replacement: "Two\n\n", act: .paste(token: nil))])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001"), .new, .kept("a002")], absorbed: [], split: [])))
    }

    // With a cut token, a paste over a selection: the cut paragraph returns
    // and the replaced one, whose words are gone, is removed.
    func test_aCutPastedOverASelectionReturnsTheCutAndRemovesTheReplaced() {
        var r = MemoryRun(Self.prose)
        let from = r.offset(of: "Bravo"), to = r.offset(of: "Charlie")
        r.edit(from..<to, "", .cut(token: "t"))
        let d = r.offset(of: "Delta"), e = r.offset(of: "fourteen.", end: true)
        r.edit(d..<e, "Bravo five six seven eight.", .paste(token: "t"))
        XCTAssertEqual(r.labels, ["1", "3", "2", "5"])
        XCTAssertEqual(r.last?.slots[2], .returned("a002"))
        XCTAssertEqual(r.last?.absorbed, [])
    }
}

// MARK: - Task 2 fix round 1

extension ParagraphEditIdentityTests {

    // I1: an undo whose range is not where the undone patch stands
    // describes no edit that was made: it falls back, and never joins.
    func test_anUndoAtASlidRangeFallsBack() {
        var r = MemoryRun(Self.sixCuts)
        r.edit(9..<9, "CUT TO:\n\n", .paste(token: nil))
        XCTAssertEqual(r.labels, ["1", "new", "2", "3", "4", "5", "6"])
        XCTAssertEqual(r.edit(52..<61, "", .undo), .failure(.staleBaseline))
        // The same undo at the range the paste made returns the six.
        var s = MemoryRun(Self.sixCuts)
        s.edit(9..<9, "CUT TO:\n\n", .paste(token: nil))
        XCTAssertEqual(s.edit(9..<18, "", .undo),
                       .success(.init(slots: Self.ids.prefix(6).map { .kept($0) }, absorbed: [], split: [])))
    }

    // I2: an undo restores the state its group began at, as the editor's
    // undo manager grouped it, never the newest state with the same words.
    func test_anUndoRestoresItsGroupsBaseEvenWhenAnotherStateHadTheSameWords() {
        var r = MemoryRun(["Alpha.", "CUT TO:"])
        let start = r.text
        r.memory.noteUndoGroupBoundary()
        r.coalescing = true
        var at = r.text.utf16.count
        for _ in 0..<9 { r.edit((at - 1)..<at, ""); at -= 1 }
        XCTAssertEqual(r.labels, ["1"])
        r.type("\n\nCUT TO:", at: at)
        XCTAssertEqual(r.labels, ["1", "new"])
        r.type(" now", at: r.text.utf16.count)
        // The editor undoes the run as one: the range it typed goes back to
        // the words it replaced.
        let end = r.text.utf16.count
        XCTAssertNoThrow(try r.edit(at..<end, "\n\nCUT TO:", .undo).get())
        XCTAssertEqual(r.text, start)
        XCTAssertEqual(r.labels, ["1", "2"])
        XCTAssertTrue(r.returned("a002"))
    }

    func test_anUndoWithinAGroupThatOutgrewTheBoundFallsBack() {
        var r = MemoryRun(Self.prose)
        r.memory.noteUndoGroupBoundary()
        r.coalescing = true
        let from = r.offset(of: "eight.", end: true)
        var at = from
        for _ in 0..<(ParagraphEditIdentity.Memory.undoRecordLimit + 3) { r.edit(at..<at, "z"); at += 1 }
        XCTAssertEqual(r.edit(from..<at, "", .undo), .failure(.staleBaseline))
    }

    // A forgotten reseed: a change outside the door that touches the last
    // delivery's window drops the memory (the undo then falls back); one of
    // equal length elsewhere is not seen, and the undo still restores the
    // ids of the group it undoes (paragraphs elsewhere keep theirs).
    func test_aForgottenReseedDropsTheMemoryWhenTheChangeTouchesTheLastWindow() {
        var r = MemoryRun(Self.prose)
        let at = r.offset(of: "Charlie")
        r.edit(at..<at, "x")
        r.run.text = (r.text as NSString).replacingCharacters(in: NSRange(location: at + 1, length: 1), with: "K")
        r.run.paragraphs[2].text = "xKharlie nine ten eleven twelve."
        XCTAssertEqual(r.edit(at..<(at + 1), "", .undo), .failure(.staleBaseline))
    }

    func test_aForgottenReseedOfAnEqualLengthChangeElsewhereIsNotSeen() {
        var r = MemoryRun(Self.prose)
        let at = r.offset(of: "Echo")
        r.edit(at..<at, "x")
        r.run.text = (r.text as NSString).replacingCharacters(in: NSRange(location: 0, length: 1), with: "K")
        r.run.paragraphs[0].text = "Klpha one two three four."
        XCTAssertEqual(r.edit(at..<(at + 1), "", .undo),
                       .success(.init(slots: Self.ids.prefix(5).map { .kept($0) }, absorbed: [], split: [])))
    }

    // "Ended by the very next delivery, whatever it is": an empty one too.
    func test_aDeliveryWithNoEditsEndsAHeldLine() {
        var r = MemoryRun(Self.sixCuts)
        let from = r.offset(of: "CUT TO:", occurrence: 4), to = from + 7
        r.edit(from..<to, "")
        XCTAssertEqual(r.labels, ["1", "2", "3", "5", "6"])
        r.deliver([])
        r.type("F", at: from)
        XCTAssertEqual(r.labels, ["1", "2", "3", "new", "5", "6"])
    }

    // Decided: an undo or redo that puts a cut paragraph back on the page
    // ends its marker, so deleting it again and pasting the clipboard makes
    // a copy.
    func test_aCutUndoneThenDeletedThenPastedIsACopy() {
        var r = MemoryRun(Self.prose)
        let start = r.text
        let from = r.offset(of: "Bravo"), to = r.offset(of: "Charlie")
        let clip = (r.text as NSString).substring(with: NSRange(location: from, length: to - from))
        r.edit(from..<to, "", .cut(token: "t"))
        r.edit(from..<from, clip, .undo)
        XCTAssertEqual(r.text, start)
        XCTAssertEqual(r.labels, ["1", "2", "3", "4", "5"])
        r.edit(from..<to, "")
        XCTAssertEqual(r.labels, ["1", "3", "4", "5"])
        let at = r.offset(of: "Echo")
        r.edit(at..<at, clip, .paste(token: "t"))
        XCTAssertEqual(r.labels, ["1", "3", "4", "new", "5"])
    }

    func test_cutMarkersAreBoundedByUnits() {
        var memory = ParagraphEditIdentity.Memory()
        let big = String(repeating: "w", count: ParagraphEditIdentity.Memory.cutUnitLimit / 2 + 1)
        memory.noteCut(token: "a", paragraphs: [.init(id: "a001", text: big)])
        memory.noteCut(token: "b", paragraphs: [.init(id: "a002", text: big)])
        XCTAssertNil(memory.takeCut("a"), "the oldest gives way past the unit bound")
        XCTAssertNotNil(memory.takeCut("b"))
    }
}

// MARK: - Fix round 2

extension ParagraphEditIdentityTests {

    private func choose2(_ before: [(String, String)], _ text: String, _ edits: [CommittedEdit],
                         held: Bool = false) -> Result<ParagraphEditIdentity.Outcome, IdentityFallback.Reason> {
        var units = Array(text.utf16)
        for e in edits { units.replaceSubrange(e.range, with: Array(e.replacement.utf16)) }
        var memory = ParagraphEditIdentity.Memory()
        return ParagraphEditIdentity.choose(before: before.map { .init(id: $0.0, text: $0.1) }, beforeText: text,
                                            edits: edits, afterText: String(decoding: units, as: UTF16.self),
                                            preservesHeldBlankLines: held, memory: &memory)
    }

    // The break the replacement completes with the line break before its
    // range: "Q" holds none of P's words, so it is new and no split.
    func test_aBreakCompletedByTheLineBreakBeforeTheRangeIsNoSplit() {
        for act in [CommittedEdit.Act.typing, .paste(token: nil)] {
            let r = choose2([("a001", "A\nX")], "A\nX", [CommittedEdit(range: 2..<3, replacement: "\nQ", act: act)])
            XCTAssertEqual(r, .success(.init(slots: [.kept("a001"), .new], absorbed: [], split: [])), "\(act)")
        }
    }

    // The mirror: the replacement's own trailing line break completes a
    // break with the one after its range. "Q" is new; "B", which was P's,
    // is a true split.
    func test_aBreakCompletedByTheLineBreakAfterTheRangeSplitsOnlyTheWordsThatWereThere() {
        let r = choose2([("a001", "A\nX\nB")], "A\nX\nB", [CommittedEdit(range: 2..<3, replacement: "\nQ\n", act: .typing)])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001"), .new, .new], absorbed: [],
                                         split: [.init(from: "a001", newIndex: 2)])))
        // At a paragraph's start the first paragraph the replacement puts
        // there carries the identity; what its trailing break cuts off is a
        // true split.
        let s = choose2([("a001", "X\nB")], "X\nB", [CommittedEdit(range: 0..<1, replacement: "Q\n", act: .typing)])
        XCTAssertEqual(s, .success(.init(slots: [.kept("a001"), .new], absorbed: [],
                                         split: [.init(from: "a001", newIndex: 1)])))
    }

    // Fountain: a held blank inside dialogue, then a replacement that opens
    // a real break after it.
    func test_aBreakCompletedAfterAHeldBlankIsNoSplit() {
        let text = "MARA\nYes.\n  \nNo."
        let at = (text as NSString).range(of: "No.").location
        let r = choose2([("a001", text)], text,
                        [CommittedEdit(range: at..<(at + 3), replacement: "\nQ", act: .typing)], held: true)
        guard case .success(let outcome) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(outcome.slots.first, .kept("a001"))
        XCTAssertEqual(outcome.slots.last, .new)
        XCTAssertEqual(outcome.split, [])
    }

    // Minor 1: an undo must replace exactly the range its group touched.
    func test_anUndoInsideItsGroupsPatchButNarrowerFallsBack() {
        var r = MemoryRun(Self.prose)
        let at = r.offset(of: "Charlie")
        r.memory.noteUndoGroupBoundary()
        r.coalescing = true
        r.edit(at..<(at + 1), "C")          // a look-alike retyped: the group touches at..<at+1
        r.edit((at + 7)..<(at + 7), "z")    // and at+7: its patch is at..<at+8
        // An undo of only the "z" stands inside the patch and gives the
        // words, but is not the range the editor would undo.
        XCTAssertEqual(r.edit((at + 7)..<(at + 8), "", .undo), .failure(.staleBaseline))
    }

    // Minor 2: cut X, undo, redo, paste: the redo makes the cut the standing
    // act again, so the paste moves X.
    func test_aRedoneCutRearmsItsMarker() {
        var r = MemoryRun(Self.prose)
        let from = r.offset(of: "Bravo"), to = r.offset(of: "Charlie")
        let clip = (r.text as NSString).substring(with: NSRange(location: from, length: to - from))
        r.edit(from..<to, "", .cut(token: "t"))
        r.edit(from..<from, clip, .undo)
        r.edit(from..<(from + clip.utf16.count), "", .redo)
        XCTAssertEqual(r.labels, ["1", "3", "4", "5"])
        let at = r.offset(of: "Echo")
        r.edit(at..<at, clip, .paste(token: "t"))
        XCTAssertEqual(r.labels, ["1", "3", "4", "2", "5"])
    }

    // And a paste undone puts its marker back: cut, paste in the wrong
    // place, undo, paste elsewhere still moves.
    func test_anUndonePasteRearmsItsMarker() {
        var r = MemoryRun(Self.prose)
        let from = r.offset(of: "Bravo"), to = r.offset(of: "Charlie")
        let clip = (r.text as NSString).substring(with: NSRange(location: from, length: to - from))
        r.edit(from..<to, "", .cut(token: "t"))
        r.edit(0..<0, clip, .paste(token: "t"))
        XCTAssertEqual(r.labels, ["2", "1", "3", "4", "5"])
        r.edit(0..<clip.utf16.count, "", .undo)
        XCTAssertEqual(r.labels, ["1", "3", "4", "5"])
        let at = r.offset(of: "Echo")
        r.edit(at..<at, clip, .paste(token: "t"))
        XCTAssertEqual(r.labels, ["1", "3", "4", "2", "5"])
    }
}

// MARK: - Fix round 3

extension ParagraphEditIdentityTests {

    // A later edit that abuts an earlier edit's line break: the "\n" before
    // "X" was typed by the first edit, but in the text the second edit
    // meets, "X" stands inside P, so the "\n" the replacement opens with
    // completes a break and "Q" holds none of P's words.
    func test_aBreakCompletedByAnEarlierEditsLineBreakIsNoSplit() {
        let r = choose2([("a001", "AX")], "AX", [CommittedEdit(range: 1..<1, replacement: "\n", act: .typing),
                                                 CommittedEdit(range: 2..<3, replacement: "\nQ", act: .typing)])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001"), .new], absorbed: [], split: [])))
    }

    // The same rule where it decides a claim, not only a split: "B\n"
    // typed before "X" makes "X" stand inside the paragraph "B\nX", so the
    // "\nQ" that replaces it opens a break and "Q" is past it: it inherits
    // nothing, and P (whose only word went) is gone. Read from tags, the
    // untagged "\n" would put the edit at a paragraph's start and "Q" would
    // take P.
    func test_anEditAfterAnEarlierEditsLineBreakBeganInsideTheParagraph() {
        let r = choose2([("a001", "X")], "X", [CommittedEdit(range: 0..<0, replacement: "B\n", act: .typing),
                                               CommittedEdit(range: 2..<3, replacement: "\nQ", act: .typing)])
        XCTAssertEqual(r, .success(.init(slots: [.new, .new], absorbed: [], split: [])))
    }

    // Ruling: a paragraph none of whose characters survive is removed, not
    // absorbed, whatever its neighbours do; its notes must not land on a
    // paragraph that holds none of its words.
    func test_aParagraphWhoseCharactersAllGoIsRemovedNotAbsorbed() {
        let r = choose2([("a001", "A"), ("b001", "B")], "A\n\nB",
                        [CommittedEdit(range: 1..<4, replacement: "Q", act: .typing)])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001")], absorbed: [], split: [])))
    }

    func test_aParagraphWhoseCharactersSurviveInAnotherIsAbsorbed() {
        let r = choose2([("a001", "A"), ("b001", "B")], "A\n\nB",
                        [CommittedEdit(range: 1..<3, replacement: "", act: .typing)])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001")], absorbed: [.init(from: "b001", into: "a001")],
                                         split: [])))
    }

    // The mirror: a new paragraph is a split only when characters that
    // were in the paragraph before the edit stand in it. Here "Q" inherits
    // P only because it replaced P's "X"; none of P's characters are in it.
    func test_aNewParagraphHoldingOnlyInheritedCharactersIsNoSplit() {
        let r = choose2([("a001", "AX")], "AX", [CommittedEdit(range: 1..<1, replacement: "\n\n", act: .typing),
                                                 CommittedEdit(range: 3..<4, replacement: "Q", act: .typing)])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001"), .new], absorbed: [], split: [])))
    }
}

// MARK: - Final round

extension ParagraphEditIdentityTests {

    // Whitespace is no witness: B's trailing space stands in "AQ ", but
    // none of B's words do, so B is removed, not absorbed.
    func test_aSurvivingSpaceDoesNotMakeAJoin() {
        let r = choose2([("a001", "A"), ("b001", "B ")], "A\n\nB ",
                        [CommittedEdit(range: 1..<4, replacement: "Q", act: .typing)])
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001")], absorbed: [], split: [])))
    }

    // Fountain: a held blank's spaces at the end of B's block survive.
    func test_aSurvivingHeldBlankDoesNotMakeAJoin() {
        let r = choose2([("a001", "A"), ("b001", "B\n  ")], "A\n\nB\n  ",
                        [CommittedEdit(range: 1..<5, replacement: "Q", act: .typing)], held: true)
        XCTAssertEqual(r, .success(.init(slots: [.kept("a001")], absorbed: [], split: [])))
    }

    // Four held blanks typed between "B" and "X": the line break before "X"
    // still stands inside B's block, so "\nQ" opens a break past it and
    // "Q" inherits nothing. Reading only three lines back would see the
    // blanks alone, call it a paragraph's start, and give Q P's id.
    func test_anEditAfterFourHeldBlanksBeganInsideTheBlock() {
        let typed = "B\n  \n  \n  \n  \n"
        let n = typed.utf16.count
        let r = choose2([("a001", "X")], "X", [CommittedEdit(range: 0..<0, replacement: typed, act: .typing),
                                               CommittedEdit(range: n..<(n + 1), replacement: "\nQ", act: .typing)],
                        held: true)
        XCTAssertEqual(r, .success(.init(slots: [.new, .new], absorbed: [], split: [])))
    }
}
