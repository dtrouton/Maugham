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
            + " guessed \(s.guessedRemovals.map { [$0.paragraphId, $0.cause] })"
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
        // T's words R never saw stay, before R's line or after it: on the
        // partial page and the whole (the emptying is held off; no record of
        // the empty version: the lead's ruling (a), 2026-12-17).
        for t in [op(2, device: "phone-t", changes: [change("bbbb", "Bravo.", "Bravo, T.")]),
                  op(5, device: "phone-t", changes: [change("bbbb", "Bravo.", "Bravo, T.")])] {
            assertPage([a1(), t, e], ["Alpha.", "Bravo, T.", "Charlie."], "T unseen at \(t.opId.suffix(2))")
            assertPartialIsWhole([a1(), t, e], plus: [deletion], "door deletion, T unseen at \(t.opId.suffix(2))")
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

    /// **A note's line is never a stand-in witness** (#173 V1). A comment
    /// carries a change on its paragraph (`prior` the words, `next` ""), so
    /// a walk that counts every line takes it as the paragraph's latest
    /// change, finds "" is not the deletion's prior, and answers the
    /// deletion's own line, which covers nothing until it arrives. The fold
    /// counts manuscript lines only and answers R's typing; the walk the Mac
    /// asks (`standInWitness(…ops:applies:…)`, no default) agrees when it is
    /// handed the same classifier.
    func test_aCommentBetweenTheTypingAndTheDeletionIsNoStandIn() {
        let typed = op(2, changes: [change("bbbb", "Bravo.", "Bravo, R.")])
        let comment = Op(opId: u(3), docId: "d_test", at: Date(timeIntervalSince1970: 3), device: "mac-a",
                         session: "s", kind: .claudeComment,
                         changes: [change("bbbb", "Bravo, R.", "")])
        let deletion = op(4, changes: [change("bbbb", "Bravo, R.", "")], seq: ["aaaa", "cccc"],
                          removed: [Op.Removal(paragraphId: "bbbb", witness: u(4))], arrangedFrom: abc)
        let ops = [a1(), typed, comment, deletion]
        for derive in both {
            XCTAssertEqual(derive(ops).orderVouch?.removed?.first?.witness, u(2), "the fold: R's typing")
            XCTAssertEqual(derive([a1(), typed, deletion]).orderVouch?.removed?.first?.witness, u(2),
                           "control: without the comment, the same")
        }
        func walk(_ applies: (Int) -> Bool) -> String {
            Op.VouchedRemoval.standInWitness(u(4), line: deletion, paragraph: "bbbb", ops: ops,
                                             applies: applies, root: { $0 })
        }
        XCTAssertEqual(walk { Deriver.appliesToManuscript(ops[$0].kind) }, u(2), "the walk, asking the classifier")
        XCTAssertEqual(walk { _ in true }, u(4), "premise: counting every line answers the deletion's own")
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

    /// **The one named difference** (the lead's ruling, 5b): the removal's
    /// word witness is not handed either. R typed "Bravo, R." into "Bravo."
    /// (u2) and deleted it (u3, witnessed by u2); E holds A's opening only.
    /// The record carries ids, not words, so the stand-in covers nothing
    /// (keep, never lose): "Bravo." shows on the partial page until R's lines
    /// arrive, then leaves. The invariant asserts this and no other
    /// difference.
    func test_theNamedDifference_aRemovalWhoseWordWitnessIsNotHandedShowsUntilItArrives() {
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
    /// membership axes. W (R's lines, from u4) changes "Alpha." and carries
    /// each of: a move, a removal, a join, a split, a door deletion (its line
    /// empties "Bravo." and witnesses its removal), and the named difference
    /// (R types in "Bravo." on one line and deletes it on the next). For
    /// every subset of the other lines (T's unseen edit and addition before
    /// W, an order line sorting between W and the re-mint, T's restore of
    /// "Bravo." after it, E's own typing and addition after the re-mint), in
    /// three input orders and both derives: the history without W shows what
    /// it shows with W (the page, copies, replaced and absorbed versions,
    /// where "Bravo."'s notes live, the guessed
    /// removals: everything keyed on a line's opId), and once W is handed, a
    /// device holding E's re-mint shows what one without it shows. Also with
    /// W's clock ahead (u30). Allowed, and nothing else (the lead's rulings,
    /// 5b): the named difference ("Bravo."'s presence and words, where R's
    /// typing line witnessing its removal is not handed); D3, a return after a stand-in
    /// removal is placed by the standing arrangement until W arrives
    /// (placement only).
    func test_theOrderStandInShowsWhatTheWholeHistoryShows() {
        for skewed in [false, true] {
            let n = skewed ? 30 : 4
            let alpha = change("aaaa", "Alpha.", "Alpha, W.")
            let ws: [(String, [Op])] = [
                ("move", [op(n, changes: [alpha], seq: ["cccc", "aaaa", "bbbb"], arrangedFrom: abc)]),
                ("removal", [op(n, changes: [alpha], seq: ["aaaa", "cccc"],
                                removed: [Op.Removal(paragraphId: "bbbb", witness: u(1))], arrangedFrom: abc)]),
                ("join", [op(n, changes: [change("aaaa", "Alpha.", "Alpha. Bravo.")], seq: ["aaaa", "cccc"],
                             removed: [Op.Removal(paragraphId: "bbbb", witness: u(1), into: "aaaa")],
                             arrangedFrom: abc)]),
                ("split", [op(n, changes: [change("aaaa", "Alpha.", "Al"), change("dddd", nil, "pha.")],
                              seq: ["aaaa", "dddd", "bbbb", "cccc"], created: ["dddd"],
                              splits: [Op.SplitRecord(from: "aaaa", into: "dddd")], arrangedFrom: abc)]),
                ("door deletion", [op(n, changes: [alpha, change("bbbb", "Bravo.", "")], seq: ["aaaa", "cccc"],
                                      removed: [Op.Removal(paragraphId: "bbbb", witness: u(n))], arrangedFrom: abc)]),
                ("named difference", [op(n, changes: [change("bbbb", "Bravo.", "Bravo, R.")]),
                                      op(n + 1, changes: [alpha], seq: ["aaaa", "cccc"],
                                         removed: [Op.Removal(paragraphId: "bbbb", witness: u(n))],
                                         arrangedFrom: abc)])]
            for (name, w) in ws {
                let e = editAnyway(20, seeing: [a1()] + w)
                // T's restore of "Bravo." (u12, after W: T held W), as the
                // door writes it: the words T last saw, back where they were.
                let saw: [String: (String, String)] = ["removal": ("Bravo.", "Bravo."),
                                                       "door deletion": ("", "Bravo."),
                                                       "named difference": ("Bravo, R.", "Bravo, R.")]
                let wSeq = w.last!.sequence!
                let restore = saw[name].map { prior, next in
                    op(12, device: "phone-t", changes: [change("bbbb", prior, next)],
                       seq: [wSeq[0], "bbbb"] + wSeq.dropFirst(), restored: ["bbbb"], arrangedFrom: wSeq)
                }
                let others: [Op] = [
                    op(2, device: "phone-t", changes: [change("bbbb", "Bravo.", "Bravo, T.")]),
                    op(3, device: "phone-t", changes: [change("ffff", nil, "Foxtrot.")],
                       seq: abc + ["ffff"], created: ["ffff"], arrangedFrom: abc),
                    op(10, device: "phone-t", seq: ["bbbb", "aaaa", "cccc"], arrangedFrom: abc),
                    restore ?? op(12, device: "phone-t", changes: [change("cccc", "Charlie.", "Charlie, T.")]),
                    op(21, device: "mac-e", changes: [change("cccc", "Charlie.", "Charlie, E.")]),
                    op(22, device: "mac-e", changes: [change("eeee", nil, "Echo.")],
                       seq: e.sequence! + ["eeee"], created: ["eeee"], arrangedFrom: e.sequence!)]
                let named = name == "named difference"
                var failures = 0
                for mask in 0..<(1 << others.count) {
                    let lines = [a1()] + others.indices.filter { mask & (1 << $0) != 0 }.map { others[$0] }
                    let handed = lines + [e]
                    for order in [handed, Array(handed.reversed()), Array(handed.dropFirst() + handed.prefix(1))]
                    where failures < 3 {
                        for derive in both where failures < 3 {
                            let p = derive(order), wh = derive(order + w)
                            let tag = "\(name)\(skewed ? " skewed" : ""), \(lines.map { $0.opId.suffix(2) })"
                            // D3: a return after a stand-in removal is placed by
                            // the standing arrangement until the removal's line
                            // arrives: the order may differ, nothing else.
                            let d3 = lines.contains { $0.restored != nil } && w.contains { $0.removed != nil }
                            func plain(_ x: Deriver.DerivedState) -> String {
                                "\(d3 ? render(x).sorted() : render(x)) copies \(x.unmatchedCopies.map(\.paragraphId))"
                                    + " replaced \(x.replaced.map { [$0.paragraphId, $0.replacedText, $0.replaced, $0.replacedBy] })"
                                    + " absorbed \(x.absorbedVersions.map { [$0.survivor, $0.absorbed, $0.otherText] })"
                                    + " bbbb at \(x.homes.home(of: "bbbb"))"
                                    + " guessed \(x.guessedRemovals.map { [$0.paragraphId, $0.cause] })"
                            }
                            if named, p.sequence.contains("bbbb") {
                                // The named difference, widened: "Bravo."'s
                                // presence and words, nothing else.
                                let rest = p.sequence.filter { $0 != "bbbb" }
                                let whRest = wh.sequence.filter { $0 != "bbbb" }
                                if (d3 ? whRest.sorted() != rest.sorted() : whRest != rest)
                                    || rest.map({ p.paragraphs[$0] }) != rest.map({ wh.paragraphs[$0] }) {
                                    failures += 1
                                    XCTFail("\(tag): the named difference is not only Bravo:"
                                            + "\n without W \(seen(p))\n with W    \(seen(wh))")
                                }
                            } else if plain(p) != plain(wh) {
                                failures += 1
                                XCTFail("\(tag):\n without W \(seen(p))\n with W    \(seen(wh))")
                            }
                            let without = seen(derive(lines + w))
                            if seen(wh) != without {
                                failures += 1
                                XCTFail("\(tag): the re-mint changes the whole \(seen(wh)) vs \(without)")
                            }
                        }
                    }
                }
            }
        }
    }
}
