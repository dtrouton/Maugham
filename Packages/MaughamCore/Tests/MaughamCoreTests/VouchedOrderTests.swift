import XCTest
@testable import MaughamCore

/// **Edit Anyway vouches the render's order and membership** (recorded, not
/// guessed, plan 2a Task 5b; review I3, the project owner's ruling of
/// 2026-12-14: fix it now). The renderer R's companion names the line whose
/// order stood in its fold and the removal holding off each paragraph it
/// held off (`DerivedState.orderVouch`); E's re-mint records them
/// (`Op.vouchedOrder`), and while those lines are not handed the fold stands
/// in for them: the re-mint's order arranges at the witness's place, and
/// each removal is judged as the real one will be. Every assertion derives
/// every input order with both derives; "partial" is E's history without
/// R's lines, "whole" the same with them.
final class VouchedOrderTests: XCTestCase {

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func op(_ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
                    changes: [Op.ParagraphChange] = [], seq: [String]? = nil,
                    removed: [Op.Removal]? = nil, created: [String]? = nil, restored: [String]? = nil,
                    splits: [Op.SplitRecord]? = nil, arrangedFrom: [String]? = nil) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)), device: device,
           session: "s", kind: kind, changes: changes, sequence: seq, removed: removed,
           orderRule: Op.currentOrderRule, created: created, restored: restored, splits: splits,
           arrangedFrom: arrangedFrom)
    }

    private func change(_ id: String, _ prior: String?, _ next: String) -> Op.ParagraphChange {
        Op.ParagraphChange(paragraphId: id, prior: prior, next: next)
    }

    private let abc = ["aaaa", "bbbb", "cccc"]

    /// A's opening: "Alpha." / "Bravo." / "Charlie." at u1.
    private func a1() -> Op {
        op(1, .bootstrap, changes: [change("aaaa", nil, "Alpha."), change("bbbb", nil, "Bravo."),
                                    change("cccc", nil, "Charlie.")],
           seq: abc, created: abc)
    }

    /// **E's Edit Anyway over R's render** of `seeing` (R's whole log), as
    /// the Mac writes it: each paragraph on R's page reused and vouched for
    /// with its witness (`Op.Vouch.rendered`), and, unless `order` is false,
    /// the render's order and membership (`DerivedState.orderVouch`).
    private func editAnyway(_ n: Int, seeing: [Op], device: String = "mac-e", order: Bool = true) -> Op {
        let s = Deriver.derive(ops: seeing)
        var lineOf: [String: Op] = [:]
        for line in seeing { lineOf[line.opId] = line }
        let vouched = s.sequence.map { id -> Op.Vouch in
            let root = s.aliases[id] ?? id
            return Op.Vouch.rendered(id, root: root, latest: lineOf[s.latestChange[root]!]!, aliases: s.aliases)
        }
        return Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)), device: device,
                  session: "s", kind: .bootstrap,
                  changes: s.sequence.map { change($0, nil, Deriver.visibleText(s.paragraphs[$0]!)) },
                  sequence: s.sequence, provenance: nil)
            .markedStepTwo(created: s.sequence, vouched: vouched, vouchedOrder: order ? s.orderVouch : nil)
    }

    private func render(_ s: Deriver.DerivedState) -> [String] {
        s.sequence.map { s.paragraphs[$0] ?? "<missing \($0)>" }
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

    /// What a reader sees of a state: the page, the copies, the replaced
    /// and absorbed versions, and where `bbbb`'s notes live.
    private func seen(_ s: Deriver.DerivedState) -> String {
        "\(render(s)) copies \(s.unmatchedCopies.map(\.paragraphId)) replaced "
            + "\(s.replaced.map { [$0.paragraphId, $0.replacedText, $0.replaced, $0.replacedBy] }) absorbed "
            + "\(s.absorbedVersions.map { [$0.survivor, $0.absorbed, $0.otherText] }) bbbb at \(s.homes.home(of: "bbbb"))"
    }

    private func assertPage(_ ops: [Op], _ page: [String], _ what: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        for order in everyOrder(ops) {
            for derive in both {
                let got = render(derive(order))
                guard got != page else { continue }
                XCTAssertEqual(got, page, "\(what) (order \(order.map { $0.opId.suffix(2) }))", file: file, line: line)
                return
            }
        }
    }

    /// Partial and whole show the same in every input order, both derives.
    private func assertPartialIsWhole(_ partial: [Op], plus missing: [Op], _ what: String,
                                      file: StaticString = #filePath, line: UInt = #line) {
        for order in everyOrder(partial) {
            for derive in both {
                let p = seen(derive(order)), w = seen(derive(order + missing))
                guard p != w else { continue }
                XCTFail("\(what) (order \(order.map { $0.opId.suffix(2) })):\n partial \(p)\n whole   \(w)",
                        file: file, line: line)
                return
            }
        }
    }

    // MARK: - The three shapes

    /// R joined "Bravo." into "Alpha." (u3). E holds A's opening only: the
    /// partial page shows what the `.md` showed, and the same when R's line
    /// arrives; `bbbb`'s notes are on `aaaa` already.
    func test_aJoinTheRendererHeldIsOffThePageUntilItsLineArrives() {
        let join = op(3, changes: [change("aaaa", "Alpha.", "Alpha. Bravo.")], seq: ["aaaa", "cccc"],
                      removed: [Op.Removal(paragraphId: "bbbb", witness: u(1), into: "aaaa")],
                      arrangedFrom: abc)
        let e = editAnyway(20, seeing: [a1(), join])
        XCTAssertEqual(e.vouchedOrder?.removed, [Op.VouchedRemoval(paragraph: "bbbb", line: u(3), witness: u(1),
                                                                    into: "aaaa")], "premise: the join is vouched")
        assertPage([a1(), e], ["Alpha. Bravo.", "Charlie."], "the join's line missing")
        assertPage([a1(), join, e], ["Alpha. Bravo.", "Charlie."], "the join's line arrived")
        XCTAssertEqual(Deriver.derive(ops: [a1(), e]).homes.home(of: "bbbb"), "aaaa", "bbbb's notes follow it")
        assertPartialIsWhole([a1(), e], plus: [join], "join")
        // Without the record (a released build's re-mint), today's page.
        assertPage([a1(), editAnyway(20, seeing: [a1(), join], order: false)],
                   ["Alpha. Bravo.", "Bravo.", "Charlie."], "no record: as before")
    }

    /// R deleted "Bravo." (u3).
    func test_aDeletionTheRendererHeldIsOffThePageUntilItsLineArrives() {
        let deletion = op(3, seq: ["aaaa", "cccc"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(1))],
                          arrangedFrom: abc)
        let e = editAnyway(20, seeing: [a1(), deletion])
        assertPage([a1(), e], ["Alpha.", "Charlie."], "the deletion's line missing")
        assertPartialIsWhole([a1(), e], plus: [deletion], "deletion")
    }

    /// R moved "Charlie." to the top (u3).
    func test_aMoveTheRendererHeldShowsUntilItsLineArrives() {
        let move = op(3, seq: ["cccc", "aaaa", "bbbb"], arrangedFrom: abc)
        let e = editAnyway(20, seeing: [a1(), move])
        XCTAssertEqual(e.vouchedOrder?.witness, u(3), "premise: the move is the order's witness")
        assertPage([a1(), e], ["Charlie.", "Alpha.", "Bravo."], "the move's line missing")
        assertPartialIsWhole([a1(), e], plus: [move], "move")
        // E's own render passes the witness on (the stand-in is keyed on
        // it), so F's Edit Anyway from E's page stands in for the same line.
        let eSees = Deriver.derive(ops: [a1(), e]).orderVouch
        XCTAssertEqual(eSees?.witness, u(3))
        XCTAssertEqual(eSees?.device, "mac-a")
        let f = editAnyway(21, seeing: [a1(), e], device: "mac-f")
        assertPage([a1(), f], ["Charlie.", "Alpha.", "Bravo."], "F from E's page, the move missing")
        assertPartialIsWhole([a1(), f], plus: [move], "F's move")
        assertPartialIsWhole([a1(), e, f], plus: [move], "E's and F's")
    }

    // MARK: - A third device's unseen line before the witness

    /// T changed "Bravo." at u2, unseen by R. R's deletion witnessed A's
    /// words, so it does not cover T's (RULING-68): "Bravo, T." stays, on
    /// the partial page as on the whole. R's join holds T's words on the
    /// survivor (RULING-75), on both.
    func test_aThirdDevicesUnseenEditStaysOrIsHeld() {
        let t = op(2, device: "phone-t", changes: [change("bbbb", "Bravo.", "Bravo, T.")])
        let deletion = op(3, seq: ["aaaa", "cccc"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(1))],
                          arrangedFrom: abc)
        let e = editAnyway(20, seeing: [a1(), deletion])
        assertPage([a1(), t, e], ["Alpha.", "Bravo, T.", "Charlie."], "deletion: T's words stay")
        assertPartialIsWhole([a1(), t, e], plus: [deletion], "deletion, T unseen")

        let join = op(3, changes: [change("aaaa", "Alpha.", "Alpha. Bravo.")], seq: ["aaaa", "cccc"],
                      removed: [Op.Removal(paragraphId: "bbbb", witness: u(1), into: "aaaa")],
                      arrangedFrom: abc)
        let ej = editAnyway(20, seeing: [a1(), join])
        assertPage([a1(), t, ej], ["Alpha. Bravo.", "Charlie."], "join: the join wins")
        XCTAssertEqual(Deriver.derive(ops: [a1(), t, ej]).absorbedVersions.map(\.otherText), ["Bravo, T."],
                       "T's words wait on the survivor")
        assertPartialIsWhole([a1(), t, ej], plus: [join], "join, T unseen")
    }

    /// **The door's shape**: a deletion the Mac writes empties the paragraph
    /// in the same line and witnesses its removal with that line (`next:
    /// ""`). Its words are the line's alone, so the stand-in carries the
    /// line that wrote the words the change replaced (A's u1) where those
    /// are exactly its `prior`. With T's unseen edit before the line or
    /// after it (u2, u5), and R's own typing before it (u2 on R).
    func test_aDeletionItsOwnLineWitnessesIsOffThePageUntilItArrives() {
        let deletion = op(3, changes: [change("bbbb", "Bravo.", "")], seq: ["aaaa", "cccc"],
                          removed: [Op.Removal(paragraphId: "bbbb", witness: u(3))], arrangedFrom: abc)
        let e = editAnyway(20, seeing: [a1(), deletion])
        XCTAssertEqual(e.vouchedOrder?.removed?.first?.witness, u(1), "the stand-in's witness is A's opening")
        assertPage([a1(), e], ["Alpha.", "Charlie."], "the deletion's line missing")
        assertPartialIsWhole([a1(), e], plus: [deletion], "door deletion")
        // T's words R never saw are never hidden by the stand-in. (Before
        // R's line, the whole loses them: the emptying change overwrites
        // unseen words unrecorded. Reported to the lead, 5b; see the report.)
        let tBefore = op(2, device: "phone-t", changes: [change("bbbb", "Bravo.", "Bravo, T.")])
        assertPage([a1(), tBefore, e], ["Alpha.", "Bravo, T.", "Charlie."], "T unseen before: T's words show")
        // After R's line: the same page; the whole also records the emptied
        // version T replaced, which needs R's line (named difference).
        let tAfter = op(5, device: "phone-t", changes: [change("bbbb", "Bravo.", "Bravo, T.")])
        for order in everyOrder([a1(), tAfter, e]) {
            for derive in both {
                XCTAssertEqual(render(derive(order)), render(derive(order + [deletion])), "T unseen after")
            }
        }
        let typed = op(2, changes: [change("bbbb", "Bravo.", "Bravo, R.")])
        let deletion2 = op(3, changes: [change("bbbb", "Bravo, R.", "")], seq: ["aaaa", "cccc"],
                           removed: [Op.Removal(paragraphId: "bbbb", witness: u(3))], arrangedFrom: abc)
        let e2 = editAnyway(20, seeing: [a1(), typed, deletion2])
        XCTAssertEqual(e2.vouchedOrder?.removed?.first?.witness, u(2), "the stand-in's witness is R's typing")
        assertPartialIsWhole([a1(), typed, e2], plus: [deletion2], "door deletion over R's typing")
        assertPage([a1(), e2], ["Alpha.", "Bravo.", "Charlie."], "R's typing missing too: shown, never lost")

        let join = op(3, changes: [change("aaaa", "Alpha.", "Alpha. Bravo."), change("bbbb", "Bravo.", "")],
                      seq: ["aaaa", "cccc"],
                      removed: [Op.Removal(paragraphId: "bbbb", witness: u(3), into: "aaaa")], arrangedFrom: abc)
        let ej = editAnyway(20, seeing: [a1(), join])
        assertPartialIsWhole([a1(), ej], plus: [join], "door join")
    }

    /// T added "Delta." after "Charlie." at u2, unseen by R: R's render
    /// lacks it and names it nowhere, so it stays, placed after "Charlie."
    /// in every shape.
    func test_aThirdDevicesUnseenAdditionStays() {
        let t = op(2, device: "phone-t", changes: [change("dddd", nil, "Delta.")],
                   seq: abc + ["dddd"], created: ["dddd"], arrangedFrom: abc)
        let move = op(3, seq: ["cccc", "aaaa", "bbbb"], arrangedFrom: abc)
        assertPage([a1(), t, editAnyway(20, seeing: [a1(), move])], ["Charlie.", "Delta.", "Alpha.", "Bravo."],
                   "move: Delta. follows Charlie.")
        assertPartialIsWhole([a1(), t, editAnyway(20, seeing: [a1(), move])], plus: [move], "move, T unseen")
        let deletion = op(3, seq: ["aaaa", "cccc"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(1))],
                          arrangedFrom: abc)
        assertPage([a1(), t, editAnyway(20, seeing: [a1(), deletion])], ["Alpha.", "Charlie.", "Delta."],
                   "deletion: Delta. stays")
        assertPartialIsWhole([a1(), t, editAnyway(20, seeing: [a1(), deletion])], plus: [deletion],
                             "deletion, T unseen")
    }

    // MARK: - The writer typing after Edit Anyway

    /// E types in "Alpha." and adds "Echo." after it, from the page it saw.
    /// The partial page holds the typing, and nothing moves when R's lines
    /// arrive.
    func test_theWritersTypingAfterEditAnywayStandsAndNothingMovesOnArrival() {
        let move = op(3, seq: ["cccc", "aaaa", "bbbb"], arrangedFrom: abc)
        let deletion = op(4, seq: ["cccc", "aaaa"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(1))],
                          arrangedFrom: ["cccc", "aaaa", "bbbb"])
        let e = editAnyway(20, seeing: [a1(), move, deletion])
        let typed = op(21, device: "mac-e", changes: [change("aaaa", "Alpha.", "Alpha, E.")])
        let added = op(22, device: "mac-e", changes: [change("eeee", nil, "Echo.")],
                       seq: ["cccc", "aaaa", "eeee"], created: ["eeee"], arrangedFrom: ["cccc", "aaaa"])
        assertPage([a1(), e, typed, added], ["Charlie.", "Alpha, E.", "Echo."], "R's lines missing")
        assertPartialIsWhole([a1(), e, typed, added], plus: [move, deletion], "both missing")
        assertPartialIsWhole([a1(), move, e, typed, added], plus: [deletion], "the deletion missing")
        assertPartialIsWhole([a1(), deletion, e, typed, added], plus: [move], "the move missing")
    }

    // MARK: - Clock skew

    /// R's clock is ahead: its move sorts after E's re-mint (u30 > u20).
    /// The stand-in arranges where the move sorts, so the page E opened on
    /// shows, and the move's arrival changes nothing.
    func test_aSkewedWitnessStandsInWhereItSorts() {
        let move = op(30, seq: ["cccc", "aaaa", "bbbb"], arrangedFrom: abc)
        let deletion = op(31, seq: ["cccc", "aaaa"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(1))],
                          arrangedFrom: ["cccc", "aaaa", "bbbb"])
        let e = editAnyway(20, seeing: [a1(), move, deletion])
        assertPage([a1(), e], ["Charlie.", "Alpha."], "skewed lines missing")
        assertPartialIsWhole([a1(), e], plus: [move, deletion], "skew")
        let typed = op(21, device: "mac-e", changes: [change("aaaa", "Alpha.", "Alpha, E.")])
        assertPartialIsWhole([a1(), e, typed], plus: [move, deletion], "skew, E typing")
        // E moves "Alpha." up at u21, sorting before R's skewed move: the
        // whole history lets R's move (u30, whose base E's order keeps)
        // arrange over it, and so does the stand-in, where the move sorts.
        // Clamped to the re-mint's place it would show E's order until R's
        // move arrived, and then change.
        let eMoves = op(21, device: "mac-e", seq: ["aaaa", "cccc"], arrangedFrom: ["cccc", "aaaa"])
        assertPage([a1(), e, eMoves, move, deletion], ["Charlie.", "Alpha."], "whole: R's skewed move stands")
        assertPartialIsWhole([a1(), e, eMoves], plus: [move, deletion], "skew, E moving")
    }

    // MARK: - Not stood in for (stated)

    /// The removal's own witness is not handed either: R typed in "Bravo."
    /// (u2) and deleted it (u3); E holds A's opening only. A removal whose
    /// witness this device was not handed covers nothing (keep, never lose):
    /// "Bravo." shows on the partial page until R's lines arrive.
    func test_aRemovalWhoseWitnessIsNotHandedCoversNothingYet() {
        let typed = op(2, changes: [change("bbbb", "Bravo.", "Bravo, R.")])
        let deletion = op(3, seq: ["aaaa", "cccc"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(2))],
                          arrangedFrom: abc)
        let e = editAnyway(20, seeing: [a1(), typed, deletion])
        assertPage([a1(), e], ["Alpha.", "Bravo.", "Charlie."], "both missing: shown, never lost")
        assertPage([a1(), typed, e], ["Alpha.", "Charlie."], "the witness handed: the stand-in covers")
        assertPartialIsWhole([a1(), typed, e], plus: [deletion], "the witness handed")
    }

    // MARK: - The invariant

    /// **The stand-in shows what the whole history shows**, on the order and
    /// membership axes. W (R's line, u4) changes "Alpha." and carries each
    /// of: a move, a removal, a join, a split. For every subset of the other
    /// lines (T's unseen edit and addition before W, an order line sorting
    /// between W and the re-mint, E's own typing and addition after it), in
    /// three input orders and both derives (the derive sorts; the other
    /// tests read every order): the history without W shows what
    /// it shows with W, and once W is handed, a device holding E's re-mint
    /// shows what one without it shows. Also with W's clock ahead (u30).
    func test_theOrderStandInShowsWhatTheWholeHistoryShows() {
        for skewed in [false, true] {
            let n = skewed ? 30 : 4
            let alpha = change("aaaa", "Alpha.", "Alpha, W.")
            let ws: [(String, Op)] = [
                ("move", op(n, changes: [alpha], seq: ["cccc", "aaaa", "bbbb"], arrangedFrom: abc)),
                ("removal", op(n, changes: [alpha], seq: ["aaaa", "cccc"],
                               removed: [Op.Removal(paragraphId: "bbbb", witness: u(1))], arrangedFrom: abc)),
                ("join", op(n, changes: [change("aaaa", "Alpha.", "Alpha. Bravo.")], seq: ["aaaa", "cccc"],
                            removed: [Op.Removal(paragraphId: "bbbb", witness: u(1), into: "aaaa")],
                            arrangedFrom: abc)),
                ("split", op(n, changes: [change("aaaa", "Alpha.", "Al"), change("dddd", nil, "pha.")],
                             seq: ["aaaa", "dddd", "bbbb", "cccc"], created: ["dddd"],
                             splits: [Op.SplitRecord(from: "aaaa", into: "dddd")], arrangedFrom: abc))]
            for (name, w) in ws {
                let e = editAnyway(20, seeing: [a1(), w])
                let others: [Op] = [
                    op(2, device: "phone-t", changes: [change("bbbb", "Bravo.", "Bravo, T.")]),
                    op(3, device: "phone-t", changes: [change("ffff", nil, "Foxtrot.")],
                       seq: abc + ["ffff"], created: ["ffff"], arrangedFrom: abc),
                    op(10, device: "phone-t", seq: ["bbbb", "aaaa", "cccc"], arrangedFrom: abc),
                    op(21, device: "mac-e", changes: [change("cccc", "Charlie.", "Charlie, E.")]),
                    op(22, device: "mac-e", changes: [change("eeee", nil, "Echo.")],
                       seq: e.sequence! + ["eeee"], created: ["eeee"], arrangedFrom: e.sequence!)]
                var failures = 0
                for mask in 0..<(1 << others.count) {
                    let lines = [a1()] + others.indices.filter { mask & (1 << $0) != 0 }.map { others[$0] }
                    let handed = lines + [e]
                    for order in [handed, Array(handed.reversed()), Array(handed.dropFirst() + handed.prefix(1))]
                    where failures < 3 {
                        for derive in both where failures < 3 {
                            let partial = seen(derive(order)), whole = seen(derive(order + [w]))
                            if partial != whole {
                                failures += 1
                                XCTFail("\(name)\(skewed ? " skewed" : ""), \(lines.map { $0.opId.suffix(2) }):"
                                        + "\n without W \(partial)\n with W    \(whole)")
                            }
                            let without = render(derive(lines + [w]))
                            if render(derive(order + [w])) != without {
                                failures += 1
                                XCTFail("\(name)\(skewed ? " skewed" : ""), \(lines.map { $0.opId.suffix(2) }):"
                                        + " the re-mint changes the whole page \(render(derive(order + [w]))) vs \(without)")
                            }
                        }
                    }
                }
            }
        }
    }
}
