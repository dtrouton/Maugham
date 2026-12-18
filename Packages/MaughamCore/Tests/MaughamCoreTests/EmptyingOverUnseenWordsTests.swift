import XCTest
@testable import MaughamCore

/// **A deletion's emptying change takes only the words it saw** (RULING-68;
/// the lead's ruling (a) of 2026-12-17, found in plan 2a Task 5b). The door
/// writes a deletion as ONE line that empties the paragraph (`prior` → "")
/// and removes it, witnessed by itself. That removal witnessed the words
/// the change's `prior` names: where other words stand when the line folds
/// (a change its writer never saw sorts before it), the emptying is held
/// off and the removal does not cover, and stays spent. Before, the
/// emptying overwrote the unseen words unrecorded and the removal covered
/// ("" == ""): the words were lost. Every assertion derives every input
/// order with both derives.
final class EmptyingOverUnseenWordsTests: XCTestCase {

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func op(_ n: Int, device: String = "mac-r", changes: [Op.ParagraphChange] = [],
                    seq: [String]? = nil, removed: [Op.Removal]? = nil, created: [String]? = nil,
                    arrangedFrom: [String]? = nil, kind: OpKind = .typingBurst) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)), device: device,
           session: "s", kind: kind, changes: changes, sequence: seq, removed: removed,
           orderRule: Op.currentOrderRule, created: created, arrangedFrom: arrangedFrom)
    }

    private func change(_ id: String, _ prior: String?, _ next: String) -> Op.ParagraphChange {
        Op.ParagraphChange(paragraphId: id, prior: prior, next: next)
    }

    private let abc = ["aaaa", "bbbb", "cccc"]

    private func a1() -> Op {
        op(1, device: "mac-a", changes: [change("aaaa", nil, "Alpha."), change("bbbb", nil, "Bravo."),
                                         change("cccc", nil, "Charlie.")],
           seq: abc, created: abc, kind: .bootstrap)
    }

    /// R's deletion through the door: the emptying change and the removal
    /// it witnesses, on one line.
    private func deletion(_ n: Int, prior: String = "Bravo.") -> Op {
        op(n, changes: [change("bbbb", prior, "")], seq: ["aaaa", "cccc"],
           removed: [Op.Removal(paragraphId: "bbbb", witness: u(n))], arrangedFrom: abc)
    }

    private func t(_ n: Int, _ prior: String = "Bravo.", _ next: String = "Bravo, T.") -> Op {
        op(n, device: "phone-t", changes: [change("bbbb", prior, next)])
    }

    private let both: [([Op]) -> Deriver.DerivedState] = [Deriver.derive, Deriver.deriveWithSequenceFallback]

    private func everyOrder(_ ops: [Op]) -> [[Op]] {
        guard ops.count > 1 else { return [ops] }
        return ops.indices.flatMap { i -> [[Op]] in
            var rest = ops
            let first = rest.remove(at: i)
            return everyOrder(rest).map { [first] + $0 }
        }
    }

    private func states(_ ops: [Op]) -> [(String, Deriver.DerivedState)] {
        everyOrder(ops).flatMap { order in
            both.map { ("order \(order.map { $0.opId.suffix(2) })", $0(order)) }
        }
    }

    private func page(_ s: Deriver.DerivedState) -> [String] {
        s.sequence.map { s.paragraphs[$0] ?? "<missing \($0)>" }
    }

    /// The four-line history: T's edit sorts before R's deletion (u2 < u3),
    /// then after it (u5). T's words stand on every device, nothing lost, and
    /// no record of an empty version is made.
    func test_aDeletionDoesNotTakeWordsItsWriterNeverSaw() {
        for (what, s) in states([a1(), t(2), deletion(3)]) {
            XCTAssertEqual(page(s), ["Alpha.", "Bravo, T.", "Charlie."], "T before: \(what)")
            XCTAssertEqual(s.replaced.map(\.replacedText), [], "nothing was replaced: \(what)")
        }
        for (what, s) in states([a1(), deletion(3), t(5)]) {
            XCTAssertEqual(page(s), ["Alpha.", "Bravo, T.", "Charlie."], "T after: \(what)")
            XCTAssertEqual(s.replaced.map(\.replacedText), [], "no record of an empty version: \(what)")
        }
    }

    /// R typed in the paragraph and deleted it in one burst: the line's
    /// change gives it R's words, not "". It is judged as the same typing
    /// and deletion written as two lines: R's typing replaced T's unseen
    /// words, and R's deletion saw R's own. Both take the paragraph, and
    /// T's words stay told: the replaced version outlives the deletion (the
    /// owner's ruling, 2026-12-17; close-out piece B). Pinned so the two
    /// forms stay one.
    func test_typedThenDeletedInOneLineIsJudgedAsTwoLines() {
        let typedAndDeleted = op(3, changes: [change("bbbb", "Bravo.", "Bravo, R.")], seq: ["aaaa", "cccc"],
                                 removed: [Op.Removal(paragraphId: "bbbb", witness: u(3))], arrangedFrom: abc)
        let typed = op(3, changes: [change("bbbb", "Bravo.", "Bravo, R.")])
        let deleted = op(4, seq: ["aaaa", "cccc"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(3))],
                         arrangedFrom: abc)
        for tAt in [2, 6] {
            let one = states([a1(), t(tAt), typedAndDeleted]), two = states([a1(), t(tAt), typed, deleted])
            // T sorting after R's lines changed words R never saw: it stays.
            let want = tAt == 2 ? ["Alpha.", "Charlie."] : ["Alpha.", "Bravo, T.", "Charlie."]
            for (what, s) in one {
                XCTAssertEqual(page(s), want, "one line, T at \(tAt): \(what)")
            }
            for (what, s) in two {
                XCTAssertEqual(page(s), want, "two lines, T at \(tAt): \(what)")
            }
            let records = { (s: Deriver.DerivedState) in
                "\(s.replaced.map(\.replacedText)) \(s.absorbedVersions.map(\.otherText)) \(s.unmatchedCopies.map(\.paragraphId))"
            }
            XCTAssertEqual(Set(one.map { records($0.1) }), Set(two.map { records($0.1) }),
                           "one line and two lines keep the same records, T at \(tAt)")
            if tAt == 2 {
                for (what, s) in one + two {
                    XCTAssertEqual(s.replaced.map(\.replacedText), ["Bravo, T."], "T's words told: \(what)")
                }
            }
        }
    }

    /// Control: no unseen change, the deletion takes it; and R's deletion of
    /// words R typed itself (seen whole) takes them.
    func test_aDeletionOfWordsItsWriterSawTakesTheParagraph() {
        for (what, s) in states([a1(), deletion(3)]) {
            XCTAssertEqual(page(s), ["Alpha.", "Charlie."], "control: \(what)")
        }
        let typed = op(2, changes: [change("bbbb", "Bravo.", "Bravo, R.")])
        for (what, s) in states([a1(), typed, deletion(3, prior: "Bravo, R.")]) {
            XCTAssertEqual(page(s), ["Alpha.", "Charlie."], "R's own words: \(what)")
        }
        // T saw the words R then deleted (T before, R had T's line).
        for (what, s) in states([a1(), t(2), deletion(3, prior: "Bravo, T.")]) {
            XCTAssertEqual(page(s), ["Alpha.", "Charlie."], "R had seen T's words: \(what)")
        }
    }

    /// The held-off removal stays spent: T's words later changed back to
    /// exactly what R saw do not let it take the paragraph.
    func test_theHeldOffRemovalStaysSpent() {
        for (what, s) in states([a1(), t(2), deletion(3), t(10, "Bravo, T.", "Bravo.")]) {
            XCTAssertEqual(page(s), ["Alpha.", "Bravo.", "Charlie."], "spent: \(what)")
        }
    }

    /// RULING-75: a join line that also empties the absorbed paragraph.
    /// Over T's unseen words (either sort order) the emptying is held off:
    /// the join wins and T's words are held on the survivor as an absorbed
    /// version. Before, the emptying landed first and they were lost.
    /// Control: no unseen change, the join takes it and holds nothing.
    func test_aJoinOverUnseenWordsHoldsThemOnTheSurvivor() {
        let join = op(3, changes: [change("aaaa", "Alpha.", "Alpha. Bravo."), change("bbbb", "Bravo.", "")],
                      seq: ["aaaa", "cccc"],
                      removed: [Op.Removal(paragraphId: "bbbb", witness: u(3), into: "aaaa")], arrangedFrom: abc)
        for (what, s) in states([a1(), t(2), join]) {
            XCTAssertEqual(page(s), ["Alpha. Bravo.", "Charlie."], "the join wins: \(what)")
            XCTAssertEqual(s.absorbedVersions.map(\.otherText), ["Bravo, T."], "T's words held: \(what)")
        }
        for (what, s) in states([a1(), join, t(5)]) {
            XCTAssertEqual(page(s), ["Alpha. Bravo.", "Charlie."], "T after, the join wins: \(what)")
            XCTAssertEqual(s.absorbedVersions.map(\.otherText), ["Bravo, T."], "T after, held: \(what)")
        }
        for (what, s) in states([a1(), join]) {
            XCTAssertEqual(page(s), ["Alpha. Bravo.", "Charlie."], "control: \(what)")
            XCTAssertEqual(s.absorbedVersions, [], "control, nothing held: \(what)")
        }
    }
}
