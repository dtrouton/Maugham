import XCTest
@testable import MaughamCore

/// **The spent removal** (the project owner's ruling, 2026-12-14; amends
/// RULING-68's wording). A removal that stood down because of an edit its
/// device never saw is spent: it never covers that paragraph again, whatever
/// the paragraph reads later. Only a newer removal can take it. "Never saw"
/// is read off the sorted lines alone: a change to the paragraph sorting
/// after the removal's witness, on another line, whose visible words differ
/// from the witness's (the removal's device would have witnessed any change
/// it held, so a later-sorting one is one it had not seen). Every test
/// derives every input order.
final class SpentRemovalFoldTests: XCTestCase {

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String?, String)] = [], seq: [String]? = nil,
        removed: [Op.Removal]? = nil, created: [String]? = nil, restored: [String]? = nil,
        guessed: [String]? = nil
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
           sequence: seq, removed: removed, orderRule: Op.currentOrderRule,
           created: created, restored: restored, guessed: guessed)
    }

    /// "Alpha." | "Beta." | "Gamma.", minted at line 1.
    private func book() -> Op {
        line(1, .bootstrap, changes: [("aaaa", nil, "Alpha."), ("bbbb", nil, "Beta."), ("gggg", nil, "Gamma.")],
             seq: ["aaaa", "bbbb", "gggg"], created: ["aaaa", "bbbb", "gggg"])
    }

    /// A deletes "Beta." at line `n`, having seen line `witness`'s words.
    private func deletion(_ n: Int, witness: Int = 1) -> Op {
        line(n, seq: ["aaaa", "gggg"], removed: [Op.Removal(paragraphId: "bbbb", witness: u(witness))])
    }

    private func bEdit(_ n: Int, _ prior: String, _ next: String) -> Op {
        line(n, device: "mac-b", changes: [("bbbb", prior, next)])
    }

    private let both: [([Op]) -> Deriver.DerivedState] = [Deriver.derive, Deriver.deriveWithSequenceFallback]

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

    /// B's unseen edit sorting before A's deletion (2, 3) or after it (3, 2).
    private let orders: [(edit: Int, deletion: Int)] = [(2, 3), (3, 2)]

    func test_aRemovalAnUnseenEditStoodDownNeverCoversAgain() {
        for (edit, del) in orders {
            let tag = "edit \(edit), deletion \(del)"
            let stood = [book(), bEdit(edit, "Beta.", "Beta, B."), deletion(del)]
            XCTAssertEqual(render(everyOrder(stood)), ["Alpha.", "Beta, B.", "Gamma."], "premise, \(tag)")
            // B types it back to exactly the words A's deletion saw (retyped
            // or ⌘Z): the deletion is spent; "Beta." stays.
            let back = stood + [bEdit(4, "Beta, B.", "Beta.")]
            XCTAssertEqual(render(everyOrder(back)), ["Alpha.", "Beta.", "Gamma."], tag)
            // A NEWER removal by a device that saw the words takes it.
            let newer = back + [line(5, device: "mac-c", seq: ["aaaa", "gggg"],
                                     removed: [Op.Removal(paragraphId: "bbbb", witness: u(4))])]
            XCTAssertEqual(render(everyOrder(newer)), ["Alpha.", "Gamma."], "a newer removal, \(tag)")
            // A newer removal that did not see the latest words stands down too.
            let stale = back + [line(5, device: "mac-c", seq: ["aaaa", "gggg"],
                                     removed: [Op.Removal(paragraphId: "bbbb", witness: u(edit))])]
            XCTAssertEqual(render(everyOrder(stale)), ["Alpha.", "Beta.", "Gamma."], "a stale newer removal, \(tag)")
        }
    }

    func test_aRemovalWithNoUnseenEditCoversAsToday() {
        // Control: the witnessed words stand and nothing sorts after the
        // witness with other words.
        XCTAssertEqual(render(everyOrder([book(), deletion(2)])), ["Alpha.", "Gamma."])
        // A change sorting after the witness that leaves the words as they
        // were (the same visible words) spends nothing.
        let same = [book(), bEdit(2, "Beta.", "Beta."), deletion(3, witness: 1)]
        XCTAssertEqual(render(everyOrder(same)), ["Alpha.", "Gamma."])
        // A change the deleting device saw (its witness) is no unseen edit.
        let seen = [book(), bEdit(2, "Beta.", "Beta, B."), deletion(3, witness: 2)]
        XCTAssertEqual(render(everyOrder(seen)), ["Alpha.", "Gamma."])
    }

    func test_aDeviceMissingTheUnseenEditDropsItUntilItArrives() {
        // Subset: a device holding A's deletion and B's retype back, but not
        // B's first edit, cannot tell the deletion stood down: it shows Beta
        // gone (the words A saw, retyped). When B's first edit arrives, Beta
        // comes back with "Beta.". The writer on B never sees it go: B holds
        // all its own lines.
        for (edit, del) in orders {
            let subset = [book(), deletion(del), bEdit(4, "Beta, B.", "Beta.")]
            XCTAssertEqual(render(everyOrder(subset)), ["Alpha.", "Gamma."], "subset, edit \(edit)")
            let whole = subset + [bEdit(edit, "Beta.", "Beta, B.")]
            XCTAssertEqual(render(everyOrder(whole)), ["Alpha.", "Beta.", "Gamma."], "healed, edit \(edit)")
        }
    }

    func test_aRestoreStillEndsTheRemovalAsBefore() {
        // The restored-after rule is unchanged: a restore newer than the
        // removal brings it back whatever its words.
        let ops = [book(), deletion(2),
                   line(3, changes: [("bbbb", "Beta.", "Beta.")], seq: ["aaaa", "bbbb", "gggg"], restored: ["bbbb"])]
        XCTAssertEqual(render(everyOrder(ops)), ["Alpha.", "Beta.", "Gamma."])
    }

    func test_aSpentGuessedRemovalKeepsItsCopyTold() {
        // The same ruling for a guessed removal: C's fallback took "Beta." out
        // (a guess, witnessed by line 1) and minted "bbb2" "Beta, again."; A
        // had changed Beta to "Beta, again." unseen, then took it back to
        // "Beta.". The guess is spent: both stand, and the copy is still told.
        for (edit, guessAt) in orders {
            let guess = line(guessAt, device: "mac-c", changes: [("bbb2", nil, "Beta, again.")],
                             seq: ["aaaa", "bbb2", "gggg"],
                             removed: [Op.Removal(paragraphId: "bbbb", witness: u(1), guess: true)],
                             created: ["bbb2"], guessed: ["bbb2"])
            let ops = [book(), bEdit(edit, "Beta.", "Beta, again."), guess, bEdit(4, "Beta, again.", "Beta.")]
            let state = everyOrder(ops)
            XCTAssertEqual(render(state), ["Alpha.", "Beta.", "Beta, again.", "Gamma."], "edit \(edit)")
            XCTAssertEqual(state.guessedCopies, [UnmatchedCopy(paragraphId: "bbb2", reMintOpId: u(guessAt))])
            XCTAssertEqual(state.guessedRemovals, [])
        }
    }

    func test_aJoinIsUntouched() {
        // RULING-75 (a join wins): a join of Beta into Alpha whose absorbed
        // words had an unseen edit, since taken back, holds as before.
        for (edit, joinAt) in orders {
            let join = line(joinAt, changes: [("aaaa", "Alpha.", "Alpha. Beta.")], seq: ["aaaa", "gggg"],
                            removed: [Op.Removal(paragraphId: "bbbb", witness: u(1), into: "aaaa")])
            let ops = [book(), bEdit(edit, "Beta.", "Beta, B."), join, bEdit(4, "Beta, B.", "Beta.")]
            let state = everyOrder(ops)
            XCTAssertEqual(render(state), ["Alpha. Beta.", "Gamma."], "edit \(edit)")
            XCTAssertEqual(state.homes.home(of: "bbbb"), "aaaa")
        }
    }
}
