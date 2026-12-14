import XCTest
@testable import MaughamCore

/// Recorded, not guessed, plan 2a Task 4: the fold reads `Op.arrangedFrom`,
/// the order a device started from when it wrote an order (design part 6;
/// D2, D5; survey design problem 1). A rule-5 line that kept its base's
/// relative order (it added, deleted, split or joined, but moved nothing)
/// places only its new paragraphs and arranges nothing, so an addition never
/// undoes another device's move. A line that rearranged its base arranges;
/// where the arrangement standing had rearranged that base too, the newer
/// stands and the fold records an `OrderCollision`. A line with no
/// `arrangedFrom` (an older rule, the phone's and Bootstrap's rule-5 lines,
/// every revert, rewind and their ⌘Z, RULING-74) arranges as today and never
/// collides. Nothing writes `arrangedFrom` yet (Task 6), so the lines are
/// built by hand. Every rule is a function of the sorted lines: each test
/// derives every input order, and "in both orders" swaps which device's
/// line sorts first.
final class ArrangementFoldTests: XCTestCase {

    // MARK: - Builders (toy text)

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String?, String)] = [], seq: [String]? = nil, from: [String]? = nil,
        removed: [Op.Removal]? = nil, created: [String]? = nil, restored: [String]? = nil,
        splits: [Op.SplitRecord]? = nil, rule: Int? = Op.currentOrderRule
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
           sequence: seq, removed: removed, orderRule: rule,
           created: created, restored: restored, splits: splits, arrangedFrom: from)
    }

    /// `op` with its rule and its `arrangedFrom` replaced.
    private func with(_ op: Op, rule: Int?, from: [String]?) -> Op {
        Op(opId: op.opId, docId: op.docId, at: op.at, device: op.device, session: op.session, kind: op.kind,
           changes: op.changes, sequence: op.sequence, provenance: op.provenance, figure: op.figure,
           removed: op.removed, orderRule: rule, created: op.created, restored: op.restored,
           splits: op.splits, guessed: op.guessed, arrangedFrom: from, vouched: op.vouched)
    }

    private let abc = ["aaaa", "bbbb", "cccc"]

    /// "One." | "Two." | "Three.", minted at line 1.
    private func mint() -> Op {
        line(1, .bootstrap, changes: [("aaaa", nil, "One."), ("bbbb", nil, "Two."), ("cccc", nil, "Three.")],
             seq: abc, created: abc)
    }

    /// An order line at `n` that moves nothing but the order.
    private func order(_ n: Int, _ seq: [String], from: [String]?, device: String = "mac-a",
                       _ kind: OpKind = .typingBurst, rule: Int? = Op.currentOrderRule) -> Op {
        line(n, kind, device: device, seq: seq, from: from, rule: rule)
    }

    /// "Four." added at `n` by `device` into `seq`, arranged from `from`.
    private func addFour(_ n: Int, _ seq: [String], from: [String]?, device: String = "mac-b") -> Op {
        line(n, device: device, changes: [("dddd", nil, "Four.")], seq: seq, from: from, created: ["dddd"])
    }

    private func removal(_ pid: String, witness: Int = 1) -> Op.Removal {
        Op.Removal(paragraphId: pid, witness: u(witness))
    }

    private let both: [([Op]) -> Deriver.DerivedState] = [Deriver.derive, Deriver.deriveWithSequenceFallback]

    /// Derives `ops` in every input order by both derives, asserts one state
    /// per derive, and answers `derive(ops:)`'s.
    @discardableResult
    private func everyOrder(_ ops: [Op], file: StaticString = #filePath, line: UInt = #line) -> Deriver.DerivedState {
        for derive in both {
            let want = derive(ops)
            for order in JoinSplitFoldTests.orders(ops) {
                XCTAssertEqual(derive(order), want, "input order \(order.map { $0.opId.suffix(2) })",
                               file: file, line: line)
            }
        }
        return Deriver.derive(ops: ops)
    }

    private func render(_ s: Deriver.DerivedState) -> [String] {
        s.sequence.map { s.paragraphs[$0] ?? "<missing \($0)>" }
    }

    /// The collision whose order `other`, written at line `replaced` by
    /// `device`, line `by` replaced.
    private func collision(_ other: [String], _ replaced: Int, _ by: Int, _ device: String) -> OrderCollision {
        OrderCollision(otherOrder: other, replaced: u(replaced), replacedDevice: device, replacedBy: u(by))
    }

    // MARK: - An addition or a deletion never undoes a move (D2)

    func test_anAdditionAgainstAMoveKeepsBoth_inBothOrders() {
        for (moveAt, addAt) in [(2, 3), (3, 2)] {
            // The desktop moves "Three." above "One."; the laptop, not having
            // seen it, adds "Four." at the end.
            let move = order(moveAt, ["cccc", "aaaa", "bbbb"], from: abc, device: "desk")
            let atEnd = everyOrder([mint(), move, addFour(addAt, abc + ["dddd"], from: abc)])
            XCTAssertEqual(render(atEnd), ["Three.", "Four.", "One.", "Two."],
                           "the move stands and Four. follows the paragraph it was written after")
            XCTAssertEqual(atEnd.orderCollisions, [])
            // In the middle.
            let mid = everyOrder([mint(), move, addFour(addAt, ["aaaa", "dddd", "bbbb", "cccc"], from: abc)])
            XCTAssertEqual(render(mid), ["Three.", "One.", "Four.", "Two."])
            XCTAssertEqual(mid.orderCollisions, [])
        }
        // Premise: without the record, the addition saved later undoes the move.
        let unrecorded = everyOrder([mint(), order(2, ["cccc", "aaaa", "bbbb"], from: nil),
                                     addFour(3, abc + ["dddd"], from: nil)])
        XCTAssertEqual(render(unrecorded), ["One.", "Two.", "Three.", "Four."])
    }

    func test_aDeletionAgainstAMoveKeepsTheMove() {
        for (moveAt, deleteAt) in [(2, 3), (3, 2)] {
            let move = order(moveAt, ["cccc", "aaaa", "bbbb"], from: abc, device: "desk")
            let delete = line(deleteAt, device: "lap", seq: ["aaaa", "cccc"], from: abc, removed: [removal("bbbb")])
            let s = everyOrder([mint(), move, delete])
            XCTAssertEqual(render(s), ["Three.", "One."])
            XCTAssertEqual(s.orderCollisions, [])
        }
        let unrecorded = everyOrder([mint(), order(2, ["cccc", "aaaa", "bbbb"], from: nil),
                                     line(3, seq: ["aaaa", "cccc"], removed: [removal("bbbb")])])
        XCTAssertEqual(render(unrecorded), ["One.", "Three."], "premise: today the later deletion undoes the move")
    }

    // MARK: - A returning line is compared against its base with the return in it (Task 6 review I1)

    /// The laptop deletes "Two." and saves (a placement), then ⌘Z brings it
    /// back where it was and saves; the desktop, not having seen either,
    /// moves "Three." to the top. Both stand, no note, in both sort orders:
    /// the return went back to its old place (its base with "Two." after
    /// "One.", the paragraph it followed in the standing arrangement).
    func test_aReturnToItsOldPlaceAgainstAPeersMoveIsAPlacement_inBothOrders() {
        for (moveAt, returnAt) in [(3, 4), (4, 3)] {
            let delete = line(2, device: "lap", seq: ["aaaa", "cccc"], from: abc, removed: [removal("bbbb")])
            let move = order(moveAt, ["cccc", "aaaa", "bbbb"], from: abc, device: "desk")
            let back = line(returnAt, device: "lap", changes: [("bbbb", nil, "Two.")], seq: abc,
                            from: ["aaaa", "cccc"], restored: ["bbbb"])
            let s = everyOrder([mint(), delete, move, back])
            XCTAssertEqual(render(s), ["Three.", "One.", "Two."], "move \(moveAt), return \(returnAt): both stand")
            XCTAssertEqual(s.orderCollisions, [], "move \(moveAt), return \(returnAt)")
        }
    }

    /// Re-review N1: the laptop deletes "Two." and saves; the desktop,
    /// unseen, moves "Two." itself to the top; the laptop's ⌘Z brings "Two."
    /// back after "One." and saves. The return goes back where the laptop
    /// last saw it (its removal line's base), so it is a placement in both
    /// sort orders: the desktop's move stands, no note, never lost silently.
    func test_aReturnOfTheParagraphAPeerMovedKeepsThePeersMove_inBothOrders() {
        for (moveAt, returnAt) in [(3, 4), (4, 3)] {
            let delete = line(2, device: "lap", seq: ["aaaa", "cccc"], from: abc, removed: [removal("bbbb")])
            let move = order(moveAt, ["bbbb", "aaaa", "cccc"], from: abc, device: "desk")
            let back = line(returnAt, device: "lap", changes: [("bbbb", nil, "Two.")], seq: abc,
                            from: ["aaaa", "cccc"], restored: ["bbbb"])
            let s = everyOrder([mint(), delete, move, back])
            XCTAssertEqual(render(s), ["Two.", "One.", "Three."], "move \(moveAt), return \(returnAt): the move stands")
            XCTAssertEqual(s.orderCollisions, [], "move \(moveAt), return \(returnAt)")
        }
    }

    /// The laptop cuts "Two." and saves, then pastes it after "Three." and
    /// saves: a move. The desktop, not having seen it, moves "Three." to the
    /// top. The newer stands and the other is told, in both sort orders.
    func test_aPasteElsewhereAgainstAPeersMoveIsAMove_theNewerStandsAndIsTold() {
        let cut = line(2, device: "lap", seq: ["aaaa", "cccc"], from: abc, removed: [removal("bbbb")])
        let deskOrder = ["cccc", "aaaa", "bbbb"], lapOrder = ["aaaa", "cccc", "bbbb"]
        // The paste saved last.
        var s = everyOrder([mint(), cut, order(3, deskOrder, from: abc, device: "desk"),
                            line(4, device: "lap", changes: [("bbbb", nil, "Two.")], seq: lapOrder,
                                 from: ["aaaa", "cccc"], restored: ["bbbb"])])
        XCTAssertEqual(render(s), ["One.", "Three.", "Two."], "the paste, newer, stands")
        XCTAssertEqual(s.orderCollisions, [collision(deskOrder, 3, 4, "desk")], "the desktop's move is told")
        // The desktop's move saved last.
        s = everyOrder([mint(), cut, line(3, device: "lap", changes: [("bbbb", nil, "Two.")], seq: lapOrder,
                                          from: ["aaaa", "cccc"], restored: ["bbbb"]),
                        order(4, deskOrder, from: abc, device: "desk")])
        XCTAssertEqual(render(s), ["Three.", "One.", "Two."], "the move, newer, stands")
        XCTAssertEqual(s.orderCollisions, [collision(lapOrder, 3, 4, "lap")], "the paste is told")
    }

    func test_aPlacingLineThatAlsoDeletes() {
        for (moveAt, editAt) in [(2, 3), (3, 2)] {
            let move = order(moveAt, ["cccc", "aaaa", "bbbb"], from: abc, device: "desk")
            // The laptop deletes "Two." and adds "Four." at the end, in one line.
            let edit = line(editAt, device: "lap", changes: [("dddd", nil, "Four.")], seq: ["aaaa", "cccc", "dddd"],
                            from: abc, removed: [removal("bbbb")], created: ["dddd"])
            let s = everyOrder([mint(), move, edit])
            XCTAssertEqual(render(s), ["Three.", "Four.", "One."])
            XCTAssertEqual(s.orderCollisions, [])
        }
    }

    func test_aPlacedParagraphWhosePredecessorLeftGoesAfterTheNearestThatStands() {
        for (addAt, deleteAt) in [(2, 3), (3, 2)] {
            // The laptop adds "Four." after "Two."; the desktop, not having
            // seen it, deletes "Two.".
            let add = addFour(addAt, ["aaaa", "bbbb", "dddd", "cccc"], from: abc, device: "lap")
            let delete = line(deleteAt, device: "desk", seq: ["aaaa", "cccc"], from: abc, removed: [removal("bbbb")])
            let s = everyOrder([mint(), add, delete])
            XCTAssertEqual(render(s), ["One.", "Four.", "Three."])
            // With a move of "Three." to the top as well.
            let move = order(4, ["cccc", "aaaa", "bbbb"], from: abc, device: "desk2")
            XCTAssertEqual(render(everyOrder([mint(), add, delete, move])), ["Three.", "One.", "Four."])
        }
    }

    func test_twoAdditionsAtOneSpotBothStandTheLaterSavedNearer() {
        for (aAt, bAt) in [(2, 3), (3, 2)] {
            let a = addFour(aAt, ["aaaa", "dddd", "bbbb", "cccc"], from: abc, device: "lap")
            let b = line(bAt, device: "desk", changes: [("eeee", nil, "Five.")], seq: ["aaaa", "eeee", "bbbb", "cccc"],
                         from: abc, created: ["eeee"])
            let s = everyOrder([mint(), a, b])
            let later = aAt > bAt ? "Four." : "Five.", earlier = aAt > bAt ? "Five." : "Four."
            XCTAssertEqual(render(s), ["One.", later, earlier, "Two.", "Three."])
            XCTAssertEqual(s.orderCollisions, [])
        }
    }

    // MARK: - Two rearrangements: the newer stands, and it is told (D5)

    func test_twoRearrangementsTheNewerStandsAndCollide_inBothOrders() {
        let threeUp = ["cccc", "aaaa", "bbbb"], twoUp = ["bbbb", "aaaa", "cccc"]
        // The desktop's move saved first, then the laptop's.
        let laptopLater = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                                      order(3, twoUp, from: abc, device: "lap")])
        XCTAssertEqual(render(laptopLater), ["Two.", "One.", "Three."])
        XCTAssertEqual(laptopLater.orderCollisions, [collision(threeUp, 2, 3, "desk")])
        // The laptop's saved first.
        let desktopLater = everyOrder([mint(), order(2, twoUp, from: abc, device: "lap"),
                                       order(3, threeUp, from: abc, device: "desk")])
        XCTAssertEqual(render(desktopLater), ["Three.", "One.", "Two."])
        XCTAssertEqual(desktopLater.orderCollisions, [collision(twoUp, 2, 3, "lap")])
    }

    func test_theSameMoveOnBothDevicesIsNoCollision() {
        let threeUp = ["cccc", "aaaa", "bbbb"]
        let s = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                            order(3, threeUp, from: abc, device: "lap")])
        XCTAssertEqual(render(s), ["Three.", "One.", "Two."])
        XCTAssertEqual(s.orderCollisions, [])
        // The same move, one of them adding a paragraph as well.
        let t = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                            addFour(3, ["cccc", "aaaa", "dddd", "bbbb"], from: abc, device: "lap")])
        XCTAssertEqual(render(t), ["Three.", "One.", "Four.", "Two."])
        XCTAssertEqual(t.orderCollisions, [])
    }

    func test_aCollidingLineThatAlsoAddedHoldsItsAdditionAsWritten() {
        // The desktop moves "Three." up and adds "Four." at the end; the
        // laptop, not having seen it, moves "Two." up.
        let deskMove = line(2, device: "desk", changes: [("dddd", nil, "Four.")],
                            seq: ["cccc", "aaaa", "bbbb", "dddd"], from: abc, created: ["dddd"])
        let s = everyOrder([mint(), deskMove, order(3, ["bbbb", "aaaa", "cccc"], from: abc, device: "lap")])
        XCTAssertEqual(render(s), ["Two.", "Four.", "One.", "Three."],
                       "the laptop's order stands; Four. follows the paragraph it was written after")
        XCTAssertEqual(s.orderCollisions, [collision(["cccc", "aaaa", "bbbb", "dddd"], 2, 3, "desk")])
    }

    func test_aRearrangementEndsTheNoteOnlyWhereItsWriterSawBothOrders() {
        let threeUp = ["cccc", "aaaa", "bbbb"], twoUp = ["bbbb", "aaaa", "cccc"]
        // The laptop rearranges the desktop's order, having seen it.
        let seen = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                               order(3, ["cccc", "bbbb", "aaaa"], from: threeUp, device: "lap")])
        XCTAssertEqual(render(seen), ["Three.", "Two.", "One."])
        XCTAssertEqual(seen.orderCollisions, [])

        // A collision ends when the device whose order was replaced
        // arranges from the order that stood after it: it knew its own order
        // and has now seen the other.
        let collided = [mint(), order(2, threeUp, from: abc, device: "desk"), order(3, twoUp, from: abc, device: "lap")]
        let ended = everyOrder(collided + [order(4, ["bbbb", "cccc", "aaaa"], from: twoUp, device: "desk")])
        XCTAssertEqual(render(ended), ["Two.", "Three.", "One."])
        XCTAssertEqual(ended.orderCollisions, [])
        // The same line from the laptop (it never saw the desktop's order;
        // its base is its own) leaves the note: the fold cannot tell it saw.
        let continued = everyOrder(collided + [order(4, ["bbbb", "cccc", "aaaa"], from: twoUp, device: "lap")])
        XCTAssertEqual(render(continued), ["Two.", "Three.", "One."])
        XCTAssertEqual(continued.orderCollisions, [collision(threeUp, 2, 3, "desk")])
        // A third device's, having seen the laptop's order only: it stays too.
        let third = everyOrder(collided + [order(4, ["bbbb", "cccc", "aaaa"], from: twoUp, device: "phone")])
        XCTAssertEqual(third.orderCollisions, [collision(threeUp, 2, 3, "desk")])

        // An addition that saw it places and ends nothing.
        let added = everyOrder(collided + [addFour(4, twoUp + ["dddd"], from: twoUp, device: "desk")])
        XCTAssertEqual(render(added), ["Two.", "One.", "Three.", "Four."])
        XCTAssertEqual(added.orderCollisions, [collision(threeUp, 2, 3, "desk")])

        // The desktop, still not having seen the laptop's order, rearranges
        // its own again: the first collision ends (its writer moved on from
        // that order) and the new line collides with the laptop's.
        let again = everyOrder(collided + [order(4, ["aaaa", "cccc", "bbbb"], from: threeUp, device: "desk")])
        XCTAssertEqual(render(again), ["One.", "Three.", "Two."])
        XCTAssertEqual(again.orderCollisions, [collision(twoUp, 3, 4, "lap")])
    }

    /// C1 (fix round 1): a reorganisation is several drags. A device that
    /// keeps rearranging its own order, never having seen the other
    /// device's, leaves the note, whichever device's lines sort later.
    func test_aDeviceContinuingItsOwnReorganisationKeepsTheNote_inBothOrders() {
        let threeUp = ["cccc", "aaaa", "bbbb"], twoUp = ["bbbb", "aaaa", "cccc"]
        let laptopLater = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                                      order(3, twoUp, from: abc, device: "lap"),
                                      order(4, ["bbbb", "cccc", "aaaa"], from: twoUp, device: "lap")])
        XCTAssertEqual(render(laptopLater), ["Two.", "Three.", "One."])
        XCTAssertEqual(laptopLater.orderCollisions, [collision(threeUp, 2, 3, "desk")])
        let desktopLater = everyOrder([mint(), order(2, twoUp, from: abc, device: "lap"),
                                       order(3, threeUp, from: abc, device: "desk"),
                                       order(4, ["cccc", "bbbb", "aaaa"], from: threeUp, device: "desk")])
        XCTAssertEqual(render(desktopLater), ["Three.", "Two.", "One."])
        XCTAssertEqual(desktopLater.orderCollisions, [collision(twoUp, 2, 3, "lap")])
    }

    /// N2 (fix round 2): any arranging line its replaced device writes ends
    /// that device's notes, whatever its base. Here the desktop's base is
    /// the mint (it rearranges from neither order of the note, nor from S):
    /// the note offering its first order ends, and its line records the
    /// laptop's order replaced in turn.
    func test_anArrangingLineByTheReplacedDeviceEndsItsNotes_inEveryOrder() {
        let threeUp = ["cccc", "aaaa", "bbbb"], twoUp = ["bbbb", "aaaa", "cccc"]
        let s = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                            order(3, twoUp, from: abc, device: "lap"),
                            order(4, ["aaaa", "cccc", "bbbb"], from: abc, device: "desk")])
        XCTAssertEqual(render(s), ["One.", "Three.", "Two."])
        XCTAssertEqual(s.orderCollisions, [collision(twoUp, 3, 4, "lap")])
        // A placing line by the desktop arranges nothing and ends nothing.
        let placed = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                                 order(3, twoUp, from: abc, device: "lap"),
                                 addFour(4, abc + ["dddd"], from: abc, device: "desk")])
        XCTAssertEqual(placed.orderCollisions, [collision(threeUp, 2, 3, "desk")])
    }

    /// The pile-up the first round reported, bounded (N2): the desktop
    /// restores checkpoints, the laptop keeps moving paragraphs without
    /// seeing them. Each restore ends the note offering the desktop's older
    /// order; one note is open at the end, the last.
    func test_restoresOnTheReplacedDeviceDoNotPileUp() {
        let m = ["aaaa", "bbbb", "cccc", "dddd"]
        let mint4 = line(1, .bootstrap, changes: m.map { ($0, nil, $0) }, seq: m, created: m)
        let ops = [mint4,
                   order(2, ["dddd", "aaaa", "bbbb", "cccc"], from: m, device: "d"),
                   order(3, ["bbbb", "aaaa", "cccc", "dddd"], from: m, device: "e"),
                   order(4, ["aaaa", "bbbb", "dddd", "cccc"], from: nil, device: "d", .checkpointRestore),
                   order(5, ["bbbb", "cccc", "aaaa", "dddd"], from: ["bbbb", "aaaa", "cccc", "dddd"], device: "e"),
                   order(6, ["aaaa", "cccc", "bbbb", "dddd"], from: nil, device: "d", .checkpointRestore),
                   order(7, ["cccc", "bbbb", "aaaa", "dddd"], from: ["bbbb", "cccc", "aaaa", "dddd"], device: "e")]
        let s = everyOrder(ops)
        XCTAssertEqual(s.sequence, ["cccc", "bbbb", "aaaa", "dddd"])
        XCTAssertEqual(s.orderCollisions, [collision(["aaaa", "cccc", "bbbb", "dddd"], 6, 7, "d")])
    }

    // MARK: - Whether a base is an order this device can account for (N1)

    /// A chapter born in Maugham is small: its first counted arrangement
    /// names one paragraph, and every addition after it places. The laptop
    /// moves "Three." up; everyone takes it in; the desktop moves "One." up,
    /// then "Two." up. Handed the second move without the first, a device
    /// tells nothing (the one-paragraph arrangement keeps every base
    /// vacuously, and accounts for none); once the first lands, nothing.
    func test_aBornSmallChapterHandedTheDesksSecondMoveAloneTellsNothing() {
        let born = line(1, changes: [("aaaa", nil, "One.")], seq: ["aaaa"], created: ["aaaa"])
        let two = line(2, changes: [("bbbb", nil, "Two.")], seq: ["aaaa", "bbbb"], from: ["aaaa"], created: ["bbbb"])
        let three = line(3, changes: [("cccc", nil, "Three.")], seq: abc, from: ["aaaa", "bbbb"], created: ["cccc"])
        let e1 = order(4, ["cccc", "aaaa", "bbbb"], from: abc, device: "lap")
        let la = order(5, ["aaaa", "cccc", "bbbb"], from: ["cccc", "aaaa", "bbbb"], device: "desk")
        let la2 = order(6, ["bbbb", "aaaa", "cccc"], from: ["aaaa", "cccc", "bbbb"], device: "desk")
        let held = everyOrder([born, two, three, e1, la2])
        XCTAssertEqual(render(held), ["Two.", "One.", "Three."])
        XCTAssertEqual(held.orderCollisions, [])
        let landed = everyOrder([born, two, three, e1, la, la2])
        XCTAssertEqual(render(landed), ["Two.", "One.", "Three."])
        XCTAssertEqual(landed.orderCollisions, [])
    }

    /// An older build wrote the whole order on every burst: a hundred equal
    /// counted arrangements. The desktop's move held, its second handed:
    /// the repeats count once toward the look-back, which reaches the mint,
    /// accounts for nothing, and tells nothing.
    func test_aLegacyRunOfEqualOrdersThenAHeldOwnMoveTellsNothing() {
        let legacy = (2...101).map { order($0, abc, from: nil, device: "old", rule: Op.wordsOnlyReMintRule) }
        let la = order(102, ["cccc", "aaaa", "bbbb"], from: abc, device: "desk")
        let la2 = order(103, ["cccc", "bbbb", "aaaa"], from: ["cccc", "aaaa", "bbbb"], device: "desk")
        let held = everyOrder([mint()] + legacy + [la2])
        XCTAssertEqual(render(held), ["Three.", "Two.", "One."])
        XCTAssertEqual(held.orderCollisions, [])
        let landed = everyOrder([mint()] + legacy + [la, la2])
        XCTAssertEqual(landed.orderCollisions, [])
    }

    /// The look-back reads at most 64 distinct arrangements before the one
    /// standing; past that it answers yes (err toward telling). Two orders,
    /// neither keeping the held base, alternate; the base keeps none of them
    /// nor the mint.
    func test_theLookBackStopsAfterSixtyFourDistinctArrangementsAndTells() {
        let m = ["aaaa", "bbbb", "cccc", "dddd"]
        let mint4 = line(1, .bootstrap, changes: m.map { ($0, nil, $0) }, seq: m, created: m)
        let x = ["bbbb", "aaaa", "cccc", "dddd"], y = ["aaaa", "bbbb", "dddd", "cccc"]
        let base = ["dddd", "cccc", "bbbb", "aaaa"], moved = ["cccc", "dddd", "bbbb", "aaaa"]
        for (count, tells) in [(64, false), (65, true)] {
            let between = (0..<count).map { order(2 + $0, $0 % 2 == 0 ? x : y, from: nil, device: "lap", rule: 4) }
            let s = everyOrder([mint4] + between + [order(2 + count, moved, from: base, device: "desk")])
            XCTAssertEqual(s.sequence, moved)
            let standing = count % 2 == 0 ? y : x
            XCTAssertEqual(s.orderCollisions, tells ? [collision(standing, 1 + count, 2 + count, "lap")] : [],
                           "\(count) distinct arrangements before the one standing")
        }
    }

    /// Fix round 3: the residual's tempting fix ("every base id an earlier
    /// arrangement lacks was placed after it") would hide this true note for
    /// good. The laptop places "Four." after "One."; the desktop, not having
    /// seen it, moves "Three." up; from the page the phone moves, and the
    /// laptop, not having seen the phone's move, moves too. The phone's move
    /// is told, in every input order.
    func test_aMoveFromAPageHoldingAParagraphTheStandingArrangementLacksIsTold() {
        let four = line(2, device: "lap", changes: [("dddd", nil, "Four.")], seq: ["aaaa", "dddd", "bbbb", "cccc"],
                        from: abc, created: ["dddd"])
        let deskMove = order(3, ["cccc", "aaaa", "bbbb"], from: abc, device: "desk")
        let page = ["cccc", "aaaa", "dddd", "bbbb"]
        let phoneMove = order(4, ["aaaa", "cccc", "dddd", "bbbb"], from: page, device: "phone")
        let lapMove = order(5, ["cccc", "bbbb", "aaaa", "dddd"], from: page, device: "lap")
        let s = everyOrder([mint(), four, deskMove, phoneMove, lapMove])
        XCTAssertEqual(render(s), ["Three.", "Two.", "One.", "Four."])
        XCTAssertEqual(s.orderCollisions, [collision(["aaaa", "cccc", "dddd", "bbbb"], 4, 5, "phone")])
    }

    /// Fix round 3: a device cannot disagree with itself. Under a clock
    /// that stepped back, the desktop's second move (written from its first)
    /// sorts before the first; the order that sorts later stands, and no note
    /// names the desktop against itself.
    func test_aDeviceNeverCollidesWithItself_underABackwardClock() {
        let first = order(3, ["cccc", "aaaa", "bbbb"], from: abc, device: "desk")
        let second = order(2, ["cccc", "bbbb", "aaaa"], from: ["cccc", "aaaa", "bbbb"], device: "desk")
        let s = everyOrder([mint(), first, second])
        XCTAssertEqual(render(s), ["Three.", "One.", "Two."])
        XCTAssertEqual(s.orderCollisions, [])
        // The same lines from two devices: told.
        let apart = everyOrder([mint(), first, order(2, ["cccc", "bbbb", "aaaa"], from: ["cccc", "aaaa", "bbbb"],
                                                     device: "lap")])
        XCTAssertEqual(apart.orderCollisions, [collision(["cccc", "bbbb", "aaaa"], 2, 3, "lap")])
    }

    func test_aMixedAdditionAfterAnUnseenMoveAndTheWritersOwnEarlierMove() {
        let threeUp = ["cccc", "aaaa", "bbbb"], twoUp = ["bbbb", "aaaa", "cccc"]
        // The desktop moved "Three." up (its own); the laptop, unseen, moved
        // "Two." up; the desktop, not having seen the laptop's, then adds
        // "Four." at the end of its own order.
        let deskAdd = addFour(4, threeUp + ["dddd"], from: threeUp, device: "desk")
        let laptopSecond = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                                       order(3, twoUp, from: abc, device: "lap"), deskAdd])
        XCTAssertEqual(render(laptopSecond), ["Two.", "Four.", "One.", "Three."])
        XCTAssertEqual(laptopSecond.orderCollisions, [collision(threeUp, 2, 3, "desk")], "the addition ends nothing")
        let laptopFirst = everyOrder([mint(), order(2, twoUp, from: abc, device: "lap"),
                                      order(3, threeUp, from: abc, device: "desk"), deskAdd])
        XCTAssertEqual(render(laptopFirst), ["Three.", "One.", "Two.", "Four."])
        XCTAssertEqual(laptopFirst.orderCollisions, [collision(twoUp, 2, 3, "lap")])
    }

    func test_threeDevicesRearrangingApart() {
        let orders = [["cccc", "aaaa", "bbbb"], ["bbbb", "aaaa", "cccc"], ["aaaa", "cccc", "bbbb"]]
        for perm in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            let lines = perm.enumerated().map { at, k in order(at + 2, orders[k], from: abc, device: "mac-\(k)") }
            let s = everyOrder([mint()] + lines)
            XCTAssertEqual(s.sequence, orders[perm[2]], "the newest stands")
            let first = collision(orders[perm[0]], 2, 3, "mac-\(perm[0])")
            let second = collision(orders[perm[1]], 3, 4, "mac-\(perm[1])")
            XCTAssertEqual(s.orderCollisions, [first, second])
            // The newest's own writer rearranging on: it saw neither
            // replaced order, so both stay (C1).
            let newest = orders[perm[2]], onward = ["cccc", "bbbb", "aaaa"]  // none of the three
            let own = everyOrder([mint()] + lines + [order(5, onward, from: newest, device: "mac-\(perm[2])")])
            XCTAssertEqual(own.orderCollisions, [first, second])
            XCTAssertEqual(own.sequence, onward)
            // The second order's device, having seen the page: its note ends,
            // the first stays (it never saw the first order).
            let second5 = order(5, onward, from: newest, device: "mac-\(perm[1])")
            let seenBySecond = everyOrder([mint()] + lines + [second5])
            XCTAssertEqual(seenBySecond.orderCollisions, [first])
            // Then the first order's device, having seen the page: both gone.
            let first6 = order(6, newest, from: onward, device: "mac-\(perm[0])")
            XCTAssertEqual(everyOrder([mint()] + lines + [second5, first6]).orderCollisions, [])
        }
    }

    // MARK: - Lines with no record arrange as today

    func test_aRevertLineArrangesAbsolutelyAndNeverCollides() {
        let threeUp = ["cccc", "aaaa", "bbbb"], twoUp = ["bbbb", "aaaa", "cccc"]
        for kind in [OpKind.checkpointRestore, .claudeAcceptRevert, .typingBurst] {
            // A revert (or the phone's or Bootstrap's rule-5 shape, a line
            // with `sequence` and no `arrangedFrom`) saved after the move.
            let after = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                                    order(3, abc, from: nil, device: "lap", kind)])
            XCTAssertEqual(render(after), ["One.", "Two.", "Three."], "\(kind)")
            XCTAssertEqual(after.orderCollisions, [])
            // Saved before it: the move saw what stood.
            let before = everyOrder([mint(), order(2, abc, from: nil, device: "lap", kind),
                                     order(3, threeUp, from: abc, device: "desk")])
            XCTAssertEqual(render(before), ["Three.", "One.", "Two."], "\(kind)")
            XCTAssertEqual(before.orderCollisions, [])
            // Across a collision, a revert to neither order neither collides
            // nor ends it.
            let across = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                                     order(3, twoUp, from: abc, device: "lap"), order(4, abc, from: nil, kind)])
            XCTAssertEqual(render(across), ["One.", "Two.", "Three."])
            XCTAssertEqual(across.orderCollisions, [collision(threeUp, 2, 3, "desk")])
            // The replaced order's device writes it (N2, fix round 2): a
            // revert or a rewind (`checkpointRestore`) is its writer choosing
            // another order there, so the note offering its older order ends;
            // a plain line with no record (the phone's, Bootstrap's, an
            // older build's) is no act and leaves it.
            let byDesk = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                                     order(3, twoUp, from: abc, device: "lap"),
                                     order(4, abc, from: nil, device: "desk", kind)])
            XCTAssertEqual(render(byDesk), ["One.", "Two.", "Three."])
            XCTAssertEqual(byDesk.orderCollisions,
                           kind == .checkpointRestore ? [] : [collision(threeUp, 2, 3, "desk")], "\(kind)")
            // By the laptop, whose order stood: the note stays.
            let byLap = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                                    order(3, twoUp, from: abc, device: "lap"),
                                    order(4, abc, from: nil, device: "lap", kind)])
            XCTAssertEqual(byLap.orderCollisions, [collision(threeUp, 2, 3, "desk")], "\(kind)")
        }
        // An `arrangedFrom` on a line below rule 5 is not read.
        for rule in [nil, Op.toldOrderRule, Op.wordsOnlyReMintRule] {
            let s = everyOrder([mint(), order(2, threeUp, from: abc, device: "desk"),
                                with(addFour(3, abc + ["dddd"], from: abc), rule: rule, from: abc)])
            XCTAssertEqual(render(s), ["One.", "Two.", "Three.", "Four."], "rule \(String(describing: rule))")
            XCTAssertEqual(s.orderCollisions, [])
        }
    }

    func test_aCollisionEndsWhenTheOtherOrderStandsAgain() {
        let threeUp = ["cccc", "aaaa", "bbbb"], twoUp = ["bbbb", "aaaa", "cccc"]
        let collided = [mint(), order(2, threeUp, from: abc, device: "desk"), order(3, twoUp, from: abc, device: "lap")]
        XCTAssertEqual(everyOrder(collided).orderCollisions, [collision(threeUp, 2, 3, "desk")], "premise")
        let ends: [(String, Op)] = [
            ("Use The Other Order, with the record", order(4, threeUp, from: twoUp)),
            ("an absolute order", order(4, threeUp, from: nil)),
            ("a revert to it", order(4, threeUp, from: nil, .checkpointRestore)),
            ("the other order with a paragraph added", line(4, changes: [("dddd", nil, "Four.")],
                                                            seq: ["cccc", "aaaa", "dddd", "bbbb"], created: ["dddd"])),
        ]
        for (name, end) in ends {
            let s = everyOrder(collided + [end])
            XCTAssertEqual(s.orderCollisions, [], name)
            XCTAssertEqual(Array(render(s).prefix(2)), ["Three.", "One."], name)
        }
        // Ended for good: a later order elsewhere does not bring it back.
        let later = everyOrder(collided + [order(4, threeUp, from: nil), order(5, abc, from: nil)])
        XCTAssertEqual(later.orderCollisions, [])
        // A collision that ended, then a third rearrangement from the order
        // that stood before the line that ended it: a new collision.
        let third = everyOrder(collided + [order(4, ["bbbb", "cccc", "aaaa"], from: twoUp, device: "desk"),
                                           order(5, ["aaaa", "bbbb", "cccc"].reversed(), from: twoUp, device: "lap")])
        XCTAssertEqual(third.orderCollisions, [collision(["bbbb", "cccc", "aaaa"], 4, 5, "desk")])
        XCTAssertEqual(render(third), ["Three.", "Two.", "One."])
    }

    // MARK: - Held lines, aliases, joins and splits

    func test_aHeldMiddleLineIsHarmlessAndHeals() {
        let threeUp = ["cccc", "aaaa", "bbbb"], twoUp = ["bbbb", "aaaa", "cccc"]
        let deskMove = order(2, threeUp, from: abc, device: "desk")
        let lapMove = order(3, twoUp, from: abc, device: "lap")
        let deskAgain = order(4, ["cccc", "bbbb", "aaaa"], from: threeUp, device: "desk")
        let whole = everyOrder([mint(), deskMove, lapMove, deskAgain])
        XCTAssertEqual(render(whole), ["Three.", "Two.", "One."])
        XCTAssertEqual(whole.orderCollisions, [collision(twoUp, 3, 4, "lap")])
        // Without the desktop's first move: the same page; no note yet, for
        // the desktop's base is an order this device cannot account for
        // (I1, fix round 1); the note appears when the first move lands.
        let noFirst = everyOrder([mint(), lapMove, deskAgain])
        XCTAssertEqual(render(noFirst), render(whole))
        XCTAssertEqual(noFirst.orderCollisions, [])
        // The desktop's second move alone: one device rearranged, no note;
        // the first move landing leaves the second's page.
        let alone = everyOrder([mint(), deskAgain])
        XCTAssertEqual(render(alone), ["Three.", "Two.", "One."])
        XCTAssertEqual(alone.orderCollisions, [])
        let landed = everyOrder([mint(), deskMove, deskAgain])
        XCTAssertEqual(render(landed), ["Three.", "Two.", "One."])
        XCTAssertEqual(landed.orderCollisions, [])
        // Without the laptop's: the desktop's alone, nothing to tell.
        let noLaptop = everyOrder([mint(), deskMove, deskAgain])
        XCTAssertEqual(render(noLaptop), ["Three.", "Two.", "One."])
        XCTAssertEqual(noLaptop.orderCollisions, [])
        // Without the desktop's second: the laptop's stands, told.
        let noSecond = everyOrder([mint(), deskMove, lapMove])
        XCTAssertEqual(render(noSecond), ["Two.", "One.", "Three."])
        XCTAssertEqual(noSecond.orderCollisions, [collision(threeUp, 2, 3, "desk")])

        // Additions: the laptop adds "Four." after "Three." and then "Five."
        // after "Four."; the desktop, unseen, moves "Three." up.
        let four = addFour(2, abc + ["dddd"], from: abc, device: "lap")
        let five = line(3, device: "lap", changes: [("eeee", nil, "Five.")], seq: abc + ["dddd", "eeee"],
                        from: abc + ["dddd"], created: ["eeee"])
        let move = order(4, threeUp, from: abc, device: "desk")
        XCTAssertEqual(render(everyOrder([mint(), four, five, move])), ["Three.", "Four.", "Five.", "One.", "Two."])
        // Without "Four."'s line: Five. after the nearest paragraph that
        // stands; nothing lost, nothing twice.
        XCTAssertEqual(render(everyOrder([mint(), five, move])), ["Three.", "Five.", "One.", "Two."])
    }

    /// The base is the order the writer saw, which the fold trusts stood:
    /// a line that kept it places only. So the base must be an order the
    /// device took in from the log or wrote in a line (Task 6's contract):
    /// a move held only in the base, never written, is not on the page.
    /// Held lines: the desktop's move, then its addition written after it;
    /// a device handed only the addition shows it in the order that stands
    /// there until the move arrives.
    func test_aBaseIsTrustedAsAnOrderThatStood() {
        let threeUp = ["cccc", "aaaa", "bbbb"]
        let move = order(2, threeUp, from: abc, device: "desk")
        let add = addFour(3, threeUp + ["dddd"], from: threeUp, device: "desk")
        XCTAssertEqual(render(everyOrder([mint(), move, add])), ["Three.", "One.", "Two.", "Four."])
        // Handed the addition alone: placed after Two. in the order standing
        // there; nothing lost, nothing twice; heals when the move arrives.
        let alone = everyOrder([mint(), add])
        XCTAssertEqual(render(alone), ["One.", "Two.", "Four.", "Three."])
        XCTAssertEqual(alone.orderCollisions, [])
    }

    func test_aLineWithNoArrangementStandingArranges() {
        // Paragraphs created by a line with no order, then one added from
        // them: with nothing standing to keep, the line arranges.
        let created = line(1, changes: [("aaaa", nil, "One."), ("bbbb", nil, "Two."), ("cccc", nil, "Three.")],
                           created: abc)
        let s = everyOrder([created, addFour(2, ["aaaa", "bbbb", "dddd", "cccc"], from: abc)])
        XCTAssertEqual(render(s), ["One.", "Two.", "Four.", "Three."])
        XCTAssertEqual(s.orderCollisions, [])
    }

    func test_arrangedFromIsReadThroughJoinsSplitsAndAliases() {
        let threeUp = ["cccc", "aaaa", "bbbb"]
        for (moveAt, editAt) in [(2, 3), (3, 2)] {
            let move = order(moveAt, threeUp, from: abc, device: "desk")
            // The laptop joins "Two." into "One.".
            let join = line(editAt, device: "lap", changes: [("aaaa", "One.", "One. Two.")], seq: ["aaaa", "cccc"],
                            from: abc, removed: [Op.Removal(paragraphId: "bbbb", witness: u(1), into: "aaaa")])
            XCTAssertEqual(render(everyOrder([mint(), move, join])), ["Three.", "One. Two."])
            // The laptop splits "Two." off "One. Two." (a chapter minted so).
            let joined = line(1, .bootstrap, changes: [("aaaa", nil, "One. Two."), ("cccc", nil, "Three.")],
                              seq: ["aaaa", "cccc"], created: ["aaaa", "cccc"])
            let split = line(editAt, device: "lap", changes: [("aaaa", "One. Two.", "One."), ("bbbb", nil, "Two.")],
                             seq: abc, from: ["aaaa", "cccc"], created: ["bbbb"],
                             splits: [Op.SplitRecord(from: "aaaa", into: "bbbb")])
            let moveC = order(moveAt, ["cccc", "aaaa"], from: ["aaaa", "cccc"], device: "desk")
            XCTAssertEqual(render(everyOrder([joined, moveC, split])), ["Three.", "One.", "Two."])
            // A base naming a paragraph removed since.
            let deleted = line(editAt, device: "lap", seq: ["aaaa", "cccc"], from: abc, removed: [removal("bbbb")])
            let s = everyOrder([mint(), move, deleted])
            XCTAssertEqual(render(s), ["Three.", "One."])
        }

        // A re-mint's copy ids (aliases of One., Two., Three.): the desktop's
        // move, written from the copy's ids, against the laptop's addition.
        let copy = ["vvvv", "wwww", "xxxx"]
        let reMint = line(2, .bootstrap, device: "desk",
                          changes: [("vvvv", nil, "One."), ("wwww", nil, "Two."), ("xxxx", nil, "Three.")],
                          seq: copy, created: copy)
        for (moveAt, addAt) in [(3, 4), (4, 3)] {
            let move = order(moveAt, ["xxxx", "vvvv", "wwww"], from: copy, device: "desk")
            let s = everyOrder([mint(), reMint, move, addFour(addAt, abc + ["dddd"], from: abc, device: "lap")])
            XCTAssertEqual(s.aliases["xxxx"], "cccc", "premise: the copy aliases")
            XCTAssertEqual(render(s), ["Three.", "Four.", "One.", "Two."])
            XCTAssertEqual(s.orderCollisions, [])
            // Two rearrangements, one through the copy: the other order is
            // read through the aliases.
            let lap = order(addAt, ["bbbb", "aaaa", "cccc"], from: abc, device: "lap")
            let t = everyOrder([mint(), reMint, move, lap])
            let other = moveAt < addAt ? threeUp : ["bbbb", "aaaa", "cccc"]
            XCTAssertEqual(t.orderCollisions, [collision(other, min(moveAt, addAt), max(moveAt, addAt),
                                                         moveAt < addAt ? "desk" : "lap")])
        }
    }

    /// M4 (fix round 1): open collisions stay at most one per device, so
    /// the per-line cost of comparing them is bounded by the devices. Seeded
    /// histories of three devices that move, add and restore checkpoints
    /// from their own view of the chapter and now and then take in the whole
    /// log, every move and addition recording its base; the stamps carry
    /// clock skew between devices.
    func test_openCollisionsStayAtMostOnePerDevice() {
        var rng = MembershipRNG(seed: 0x0004_0c01)
        let devices = ["mac-a", "mac-b", "mac-c"]
        var most = 0
        for history in 0..<300 {
            var ops = [mint()]
            var view = Dictionary(uniqueKeysWithValues: devices.map { ($0, abc) })
            var used: Set<Int> = [1]
            var last = Dictionary(uniqueKeysWithValues: devices.map { ($0, 1) })
            var fresh = 0
            for step in 0..<Int.random(in: 4...24, using: &rng) {
                let device = devices.randomElement(using: &rng)!
                // Skewed across devices, rising on each (a device's opIds
                // rise in the order it writes them).
                var n = max(10 + step * 10 + Int.random(in: -15...15, using: &rng), last[device]! + 1)
                while !used.insert(n).inserted { n += 1 }
                last[device] = n
                let base = view[device]!
                var next = base
                switch Int.random(in: 0..<10, using: &rng) {
                case 0..<5:
                    guard next.count > 1 else { continue }
                    let id = next.remove(at: Int.random(in: 0..<next.count, using: &rng))
                    next.insert(id, at: Int.random(in: 0...next.count, using: &rng))
                    ops.append(order(n, next, from: base, device: device))
                case 5..<7:
                    fresh += 1
                    let id = String(format: "n%03d", fresh)
                    next.insert(id, at: Int.random(in: 0...next.count, using: &rng))
                    ops.append(line(n, device: device, changes: [(id, nil, "New \(fresh).")], seq: next,
                                    from: base, created: [id]))
                case 7:
                    // A checkpoint restore or a rewind: an order of its own,
                    // absolute, no record (N2, fix round 2).
                    next.shuffle(using: &rng)
                    ops.append(order(n, next, from: nil, device: device, .checkpointRestore))
                default:
                    next = Deriver.derive(ops: ops).sequence
                }
                view[device] = next
            }
            let notes = Deriver.derive(ops: ops).orderCollisions
            most = max(most, notes.count)
            XCTAssertLessThanOrEqual(notes.count, devices.count, "history \(history)")
            XCTAssertEqual(Set(notes.map(\.replacedDevice)).count, notes.count,
                           "history \(history): one open note per replaced device")
        }
        XCTAssertGreaterThan(most, 0, "premise: some histories collide")
    }

    // MARK: - The comparison

    /// The fold's order comparison (its shortcuts: the common prefix and
    /// suffix, scattered additions and deletions, a moved block) against the
    /// plain reading: both orders read through the aliases (a repeated
    /// reading keeps its first place), compared over the ids both hold.
    func test_theOrderComparisonAgreesWithThePlainReading() {
        // A block of aliases moved ahead of their roots reads as no move.
        let block = ParagraphMembership.compareOrders(["aaaa", "bbbb", "cccc", "xxxx", "yyyy"],
                                                      ["xxxx", "yyyy", "aaaa", "bbbb", "cccc"],
                                                      aliases: ["xxxx": "aaaa", "yyyy": "bbbb"])
        XCTAssertTrue(block.keeps)
        XCTAssertFalse(ParagraphMembership.compareOrders(["aaaa", "bbbb", "cccc", "xxxx", "yyyy"],
                                                         ["xxxx", "yyyy", "aaaa", "bbbb", "cccc"], aliases: [:]).keeps)
        var rng = MembershipRNG(seed: 0x0004_c0de)
        let pool = (0..<40).map { String(format: "p%03d", $0) }
        for trial in 0..<20_000 {
            let aliases: [String: String] = trial % 3 == 0
                ? ["p030": "p001", "p031": "p002", "p032": "p002"] : [:]
            var b = Array(pool.shuffled(using: &rng).prefix(Int.random(in: 0...20, using: &rng)))
            if Bool.random(using: &rng) { b.sort() }
            var a = b
            for _ in 0..<Int.random(in: 0...3, using: &rng) {
                switch Int.random(in: 0..<6, using: &rng) {
                case 0:
                    if let id = pool.filter({ !a.contains($0) }).randomElement(using: &rng) {
                        a.insert(id, at: Int.random(in: 0...a.count, using: &rng))
                    }
                case 1: if !a.isEmpty { a.remove(at: Int.random(in: 0..<a.count, using: &rng)) }
                case 2:
                    guard a.count > 1 else { continue }
                    let from = Int.random(in: 0..<a.count, using: &rng)
                    let length = Int.random(in: 1...(a.count - from), using: &rng)
                    let block = Array(a[from..<(from + length)])
                    a.removeSubrange(from..<(from + length))
                    a.insert(contentsOf: block, at: Int.random(in: 0...a.count, using: &rng))
                case 3:
                    if !a.isEmpty, let id = pool.filter({ !a.contains($0) }).randomElement(using: &rng) {
                        a[Int.random(in: 0..<a.count, using: &rng)] = id
                    }
                case 4: a.shuffle(using: &rng)
                default:
                    if let k = a.indices.randomElement(using: &rng), let other = pool.randomElement(using: &rng),
                       !a.contains(other) { a.insert(other, at: k) }
                }
            }
            func read(_ order: [String]) -> [String] {
                var seen: Set<String> = []
                return order.compactMap { let o = aliases[$0] ?? $0; return seen.insert(o).inserted ? o : nil }
            }
            let ra = read(a), rb = read(b)
            let shared = Set(ra).intersection(rb)
            let keeps = ra.filter(shared.contains) == rb.filter(shared.contains)
            let got = ParagraphMembership.compareOrders(a, b, aliases: aliases)
            XCTAssertEqual(got.keeps, keeps, "trial \(trial): \(a) against \(b)")
            if keeps {
                var seen: Set<String> = []
                let want = a.enumerated().compactMap { i, id -> String? in
                    let o = aliases[id] ?? id
                    guard seen.insert(o).inserted, !rb.contains(o) else { return nil }
                    return "\(i):\(o)"
                }
                XCTAssertEqual(got.places.map { "\($0.position):\($0.id)" }, want, "trial \(trial): \(a) against \(b)")
            }
        }
    }

    // MARK: - Old logs

    /// Seeded logs whose rule-5 lines carry no `arrangedFrom` (the phone's
    /// and Bootstrap's shape) and whose lines below rule 5 may carry one:
    /// each derives exactly as the same log with every `arrangedFrom`
    /// stripped, and as the same log with its rule-5 lines at rule 4.
    func test_aLogWithNoArrangedFromDerivesAsBefore() {
        var rng = MembershipRNG(seed: 0x0004_a44a)
        let pool = ["aaaa", "bbbb", "cccc", "dddd", "eeee", "ffff", "gggg", "hhhh"]
        for history in 0..<300 {
            var ops = [mint()]
            var order = abc
            var latest: [String: Int] = ["aaaa": 1, "bbbb": 1, "cccc": 1]
            var text: [String: String] = ["aaaa": "One.", "bbbb": "Two.", "cccc": "Three."]
            for n in 2..<(2 + Int.random(in: 2...10, using: &rng)) {
                let rule: Int? = [nil, Op.toldOrderRule, Op.wordsOnlyReMintRule, Op.currentOrderRule,
                                  Op.currentOrderRule].randomElement(using: &rng)!
                let device = "mac-\(Int.random(in: 0..<3, using: &rng))"
                let base = order
                let from: [String]? = rule == Op.currentOrderRule || Bool.random(using: &rng) ? nil : base
                switch Int.random(in: 0..<5, using: &rng) {
                case 0:
                    order.shuffle(using: &rng)
                    ops.append(line(n, device: device, seq: order, from: from, rule: rule))
                case 1:
                    guard let id = pool.first(where: { text[$0] == nil }) else { continue }
                    order.insert(id, at: Int.random(in: 0...order.count, using: &rng))
                    text[id] = "New \(n)."; latest[id] = n
                    ops.append(line(n, device: device, changes: [(id, nil, text[id]!)], seq: order, from: from,
                                    created: [id], rule: rule))
                case 2:
                    guard order.count > 1 else { continue }
                    let id = order.remove(at: Int.random(in: 0..<order.count, using: &rng))
                    ops.append(line(n, device: device, seq: order, from: from,
                                    removed: [removal(id, witness: latest[id]!)], rule: rule))
                case 3:
                    let id = order.randomElement(using: &rng)!
                    let prior = text[id]!
                    text[id] = prior + " More."; latest[id] = n
                    ops.append(line(n, device: device, changes: [(id, prior, text[id]!)], rule: rule))
                default:
                    order = Array(order.reversed())
                    ops.append(line(n, .checkpointRestore, device: device, seq: order, from: from, rule: rule))
                }
            }
            // Lines may sort in any order: shuffle their stamps' order.
            let shuffled = ops.shuffled(using: &rng)
            let stripped = shuffled.map { with($0, rule: $0.orderRule, from: nil) }
            let atFour = stripped.map {
                $0.orderRule == Op.currentOrderRule ? with($0, rule: Op.wordsOnlyReMintRule, from: nil) : $0
            }
            for derive in both {
                let got = derive(shuffled)
                XCTAssertEqual(got, derive(stripped), "history \(history)")
                XCTAssertEqual(got, derive(atFour), "history \(history)")
                XCTAssertEqual(got.orderCollisions, [], "history \(history)")
            }
        }
    }
}
