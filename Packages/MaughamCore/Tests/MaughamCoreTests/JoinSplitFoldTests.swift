import XCTest
@testable import MaughamCore

/// Recorded, not guessed, plan 2a Task 2: the fold reads a rule-5 line's join
/// (`Op.Removal.into`) and split (`Op.splits`) records. A join wins over
/// another device's unseen edit to the absorbed paragraph and holds those
/// words (`AbsorbedVersion`, RULING-75); a join whose witness has not arrived,
/// or whose survivor is not on the page, covers nothing (keep, never lose); a
/// `restored` mark newer than the join brings the absorbed paragraph back.
/// Every rule is a function of the sorted lines: each test derives every
/// input order and asserts one state.
final class JoinSplitFoldTests: XCTestCase {

    // MARK: - Builders (toy text)

    /// A ULID-shaped op id; `n` fixes the fold order.
    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    /// One line. `changes` are (paragraph, prior, next).
    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String?, String)] = [], seq: [String]? = nil,
        removed: [Op.Removal]? = nil, created: [String]? = nil, restored: [String]? = nil,
        splits: [Op.SplitRecord]? = nil, rule: Int? = Op.currentOrderRule
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
           sequence: seq, removed: removed, orderRule: rule,
           created: created, restored: restored, splits: splits)
    }

    private func join(_ absorbed: String, into survivor: String, witness: Int) -> Op.Removal {
        Op.Removal(paragraphId: absorbed, witness: u(witness), into: survivor)
    }

    /// "It was late." | "Rain." | "Morning came.", minted at line 1.
    private func mint() -> Op {
        line(1, .bootstrap,
             changes: [("pppp", nil, "It was late."), ("qqqq", nil, "Rain."), ("rrrr", nil, "Morning came.")],
             seq: ["pppp", "qqqq", "rrrr"], created: ["pppp", "qqqq", "rrrr"])
    }

    /// Mac A joins "Rain." into "It was late." at line `n`, having seen line `witness`'s words.
    private func joinRainIntoLate(_ n: Int, witness: Int = 1, rainSeen: String = "Rain.") -> Op {
        line(n, changes: [("pppp", "It was late.", "It was late. " + rainSeen)],
             seq: ["pppp", "rrrr"], removed: [join("qqqq", into: "pppp", witness: witness)])
    }

    /// Mac B, not having seen the join, types in "Rain.".
    private func unseenRainEdit(_ n: Int, to next: String = "Rain, again.") -> Op {
        line(n, device: "mac-b", changes: [("qqqq", "Rain.", next)])
    }

    private let both: [([Op]) -> Deriver.DerivedState] = [Deriver.derive, Deriver.deriveWithSequenceFallback]

    /// Derives `ops` in every input order (every permutation up to six lines;
    /// rotations both ways beyond) by both derives, asserts one state per
    /// derive, and answers `derive(ops:)`'s.
    @discardableResult
    private func everyOrder(_ ops: [Op], file: StaticString = #filePath, line: UInt = #line) -> Deriver.DerivedState {
        for derive in both {
            let want = derive(ops)
            for order in Self.orders(ops) {
                XCTAssertEqual(derive(order), want, "input order \(order.map { $0.opId.suffix(2) })",
                               file: file, line: line)
            }
        }
        return Deriver.derive(ops: ops)
    }

    static func orders(_ ops: [Op]) -> [[Op]] {
        guard ops.count <= 6 else {
            return (0..<ops.count).flatMap { r -> [[Op]] in
                let rotated = Array(ops[r...] + ops[..<r])
                return [rotated, rotated.reversed()]
            }
        }
        func permute(_ rest: [Op]) -> [[Op]] {
            guard rest.count > 1 else { return [rest] }
            return rest.indices.flatMap { i -> [[Op]] in
                var others = rest
                let head = others.remove(at: i)
                return permute(others).map { [head] + $0 }
            }
        }
        return permute(ops)
    }

    private func render(_ s: Deriver.DerivedState) -> [String] {
        s.sequence.map { s.paragraphs[$0] ?? "<missing \($0)>" }
    }

    // MARK: - The join wins (RULING-75) and holds the unseen words

    func test_aJoinTakesTheAbsorbedParagraphOffAndHomesItOnTheSurvivor() {
        let state = everyOrder([mint(), joinRainIntoLate(2)])
        XCTAssertEqual(render(state), ["It was late. Rain.", "Morning came."])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "pppp")
        XCTAssertEqual(state.homes.cause(of: "qqqq"), .joined)
        XCTAssertEqual(state.homes.home(of: "pppp"), "pppp")
        XCTAssertNil(state.homes.cause(of: "pppp"))
        XCTAssertEqual(state.absorbedVersions, [], "the joiner saw the words that stand")
    }

    func test_aJoinHoldsTheOtherDevicesUnseenEdit_inBothOrders() {
        // The edit's line before the join line (2, 3) and after it (3, 2).
        for (joinAt, editAt) in [(3, 2), (2, 3)] {
            let state = everyOrder([mint(), joinRainIntoLate(joinAt), unseenRainEdit(editAt)])
            XCTAssertEqual(render(state), ["It was late. Rain.", "Morning came."],
                           "the absorbed paragraph stays off the page (join \(joinAt), edit \(editAt))")
            XCTAssertEqual(state.absorbedVersions, [
                AbsorbedVersion(survivor: "pppp", absorbed: "qqqq", otherText: "Rain, again.",
                                joinedText: "Rain.", join: u(joinAt), other: u(editAt))
            ], "join \(joinAt), edit \(editAt)")
            XCTAssertEqual(state.replaced, [], "nothing collided on the survivor")
            XCTAssertEqual(state.homes.home(of: "qqqq"), "pppp")
        }
    }

    /// Fix round 2 (the lead's ruling, RULING-70): A's ⌘Z of the join,
    /// saved, is A's own told line, written without B's words. It stands
    /// ("Rain." back as itself) and B's unseen words, which the join held,
    /// become one replaced version on "Rain."; the survivor holds nothing.
    /// Both sort orders of B's edit against the join, every input order.
    func test_undoingAJoinOverAnUnseenEditTellsTheHeldWordsAsReplaced_inBothOrders() {
        for (joinAt, editAt) in [(3, 2), (2, 3)] {
            let undo = line(4, changes: [("qqqq", "Rain.", "Rain."), ("pppp", "It was late. Rain.", "It was late.")],
                            seq: ["pppp", "qqqq", "rrrr"], restored: ["qqqq"])
            let state = everyOrder([mint(), joinRainIntoLate(joinAt), unseenRainEdit(editAt), undo])
            XCTAssertEqual(render(state), ["It was late.", "Rain.", "Morning came."], "join \(joinAt), edit \(editAt)")
            XCTAssertEqual(state.absorbedVersions, [], "join \(joinAt), edit \(editAt): the survivor holds nothing")
            XCTAssertEqual(state.replaced, [
                ReplacedVersion(paragraphId: "qqqq", replacedText: "Rain, again.", replaced: u(editAt),
                                replacedBy: u(4), replacingText: "Rain.")
            ], "join \(joinAt), edit \(editAt): B's words, once, on Rain")
        }
        // The ⌘Z ended the join: a later return of "Rain." over B's later
        // unseen edit is an ordinary restatement, held off and untold.
        let undone = line(3, changes: [("qqqq", "Rain.", "Rain."), ("pppp", "It was late. Rain.", "It was late.")],
                          seq: ["pppp", "qqqq", "rrrr"], restored: ["qqqq"])
        let again = line(5, changes: [("qqqq", "Rain.", "Rain.")], seq: ["pppp", "qqqq", "rrrr"], restored: ["qqqq"])
        let later = everyOrder([mint(), joinRainIntoLate(2), undone, unseenRainEdit(4), again])
        XCTAssertEqual(render(later), ["It was late.", "Rain, again.", "Morning came."])
        XCTAssertEqual(later.replaced, [])
        // A saw B's words before joining (no held version): its ⌘Z returns
        // them; nothing to tell.
        let seenUndo = line(4, changes: [("qqqq", "Rain, again.", "Rain, again."),
                                         ("pppp", "It was late. Rain, again.", "It was late.")],
                            seq: ["pppp", "qqqq", "rrrr"], restored: ["qqqq"])
        let seen = everyOrder([mint(), unseenRainEdit(2), joinRainIntoLate(3, witness: 2, rainSeen: "Rain, again."), seenUndo])
        XCTAssertEqual(render(seen), ["It was late.", "Rain, again.", "Morning came."])
        XCTAssertEqual(seen.replaced, [])
        XCTAssertEqual(seen.absorbedVersions, [])
        // Premise: a ⌘Z of a plain deletion over the same unseen edit keeps
        // today's rule (the restatement is held off; B's words stand, untold).
        let delete = line(2, seq: ["pppp", "rrrr"], removed: [Op.Removal(paragraphId: "qqqq", witness: u(1))])
        let back = line(4, changes: [("qqqq", "Rain.", "Rain.")], seq: ["pppp", "qqqq", "rrrr"], restored: ["qqqq"])
        let plain = everyOrder([mint(), delete, unseenRainEdit(3), back])
        XCTAssertEqual(render(plain), ["It was late.", "Rain, again.", "Morning came."])
        XCTAssertEqual(plain.replaced, [])
    }

    func test_aJoinWhoseWitnessHasNotArrivedKeepsTheAbsorbedParagraph() {
        // B typed "Rain, again." at 2; A saw it and joined at 3; line 2 has
        // not arrived here. The join cannot say what its writer saw: the
        // absorbed paragraph stands and its words show twice (survey problem 5).
        let state = everyOrder([mint(), joinRainIntoLate(3, witness: 2, rainSeen: "Rain, again.")])
        XCTAssertEqual(render(state), ["It was late. Rain, again.", "Rain.", "Morning came."])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "qqqq")
        XCTAssertNil(state.homes.cause(of: "qqqq"))
        XCTAssertEqual(state.absorbedVersions, [])

        // The witness lands: the join holds.
        let arrived = everyOrder([mint(), unseenRainEdit(2), joinRainIntoLate(3, witness: 2, rainSeen: "Rain, again.")])
        XCTAssertEqual(render(arrived), ["It was late. Rain, again.", "Morning came."])
        XCTAssertEqual(arrived.absorbedVersions, [])
    }

    func test_aJoinWhoseSurvivorHasNotArrivedKeepsTheAbsorbedParagraph() {
        // Line 2 mints "Dusk." (A's); A joins "Rain." into it at 3. Line 2 has
        // not arrived: "Dusk." is not on the page here (rule 2a), so the join
        // holds nothing and "Rain." stands rather than leave with no home.
        let dusk = line(2, changes: [("ssss", nil, "Dusk.")], seq: ["ssss", "pppp", "qqqq", "rrrr"],
                        created: ["ssss"])
        let joinIntoDusk = line(3, changes: [("ssss", "Dusk.", "Dusk. Rain.")],
                                seq: ["ssss", "pppp", "rrrr"],
                                removed: [join("qqqq", into: "ssss", witness: 1)])
        let early = everyOrder([mint(), joinIntoDusk, unseenRainEdit(4)])
        XCTAssertEqual(render(early), ["It was late.", "Rain, again.", "Morning came."])
        XCTAssertEqual(early.homes.home(of: "qqqq"), "qqqq")
        XCTAssertEqual(early.absorbedVersions, [])

        let whole = everyOrder([mint(), dusk, joinIntoDusk, unseenRainEdit(4)])
        XCTAssertEqual(render(whole), ["Dusk. Rain.", "It was late.", "Morning came."])
        XCTAssertEqual(whole.homes.home(of: "qqqq"), "ssss")
        XCTAssertEqual(whole.absorbedVersions.map(\.otherText), ["Rain, again."])
    }

    func test_aRestoredMarkAfterTheJoinBringsTheAbsorbedParagraphBack() {
        // ⌘Z of the join: a newer line restores "Rain." as itself.
        let undo = line(3, changes: [("pppp", "It was late. Rain.", "It was late."), ("qqqq", "Rain.", "Rain.")],
                        seq: ["pppp", "qqqq", "rrrr"], restored: ["qqqq"])
        let state = everyOrder([mint(), joinRainIntoLate(2), undo])
        XCTAssertEqual(render(state), ["It was late.", "Rain.", "Morning came."])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "qqqq")
        XCTAssertNil(state.homes.cause(of: "qqqq"))

        // With B's unseen edit in either order, nothing leaves the page.
        // B's edit after the ⌘Z saw "Rain." standing: it stands. B's edit
        // between the join and the ⌘Z was held by the join; the ⌘Z, A's own
        // told line, stands and tells it (fix round 2, the lead's ruling;
        // this case read "Rain, again." untold before).
        for (undoAt, editAt) in [(3, 4), (4, 3)] {
            let u2 = line(undoAt, changes: [("pppp", "It was late. Rain.", "It was late."), ("qqqq", "Rain.", "Rain.")],
                          seq: ["pppp", "qqqq", "rrrr"], restored: ["qqqq"])
            let s = everyOrder([mint(), joinRainIntoLate(2), u2, unseenRainEdit(editAt)])
            XCTAssertEqual(render(s), ["It was late.", editAt > undoAt ? "Rain, again." : "Rain.", "Morning came."],
                           "undo \(undoAt), edit \(editAt)")
            XCTAssertEqual(s.absorbedVersions, [])
            XCTAssertEqual(s.replaced.map(\.replacedText), editAt > undoAt ? [] : ["Rain, again."],
                           "undo \(undoAt), edit \(editAt)")
        }

        // A `restored` mark on the join line itself (at the join): the removal
        // is not newer than the restore, so it covers nothing (rule 3's
        // `opId <= restore`, as for any removal).
        let atTheJoin = line(2, changes: [("pppp", "It was late.", "It was late. Rain.")],
                             seq: ["pppp", "rrrr"], removed: [join("qqqq", into: "pppp", witness: 1)],
                             restored: ["qqqq"])
        let s = everyOrder([mint(), atTheJoin])
        XCTAssertEqual(render(s), ["It was late. Rain.", "Rain.", "Morning came."])
        XCTAssertEqual(s.homes.home(of: "qqqq"), "qqqq")
    }

    func test_aJoinCarriesAnOpenReplacedVersionToTheSurvivor() {
        // A and B both edit "Rain." unseen: B's stands, A's waits in a record.
        let a = line(2, changes: [("qqqq", "Rain.", "Rain A.")])
        let b = line(3, device: "mac-b", changes: [("qqqq", "Rain.", "Rain B.")])
        let before = everyOrder([mint(), a, b])
        XCTAssertEqual(before.replaced.map(\.replacedText), ["Rain A."], "premise: the collision is recorded")

        // C, having seen "Rain B.", joins it into "It was late.".
        let c = joinRainIntoLate(4, witness: 3, rainSeen: "Rain B.")
        let state = everyOrder([mint(), a, b, c])
        XCTAssertEqual(render(state), ["It was late. Rain B.", "Morning came."])
        XCTAssertEqual(state.replaced, [], "the absorbed paragraph's record is no longer on it")
        XCTAssertEqual(state.absorbedVersions, [
            AbsorbedVersion(survivor: "pppp", absorbed: "qqqq", otherText: "Rain A.",
                            joinedText: "Rain B.", join: u(4), other: u(2))
        ], "the record moved to the survivor, never dropped")
    }

    func test_aRecordHoldingTheJoinedWordsIsNotHeldTwice() {
        // A typed "Rain A." and joined it, not having seen B's "Rain B.". The
        // record of "Rain A." (replaced by B) holds the words the join put on
        // the page: only B's unseen words are held (ruling R5's reading).
        let a = line(2, changes: [("qqqq", "Rain.", "Rain A.")])
        let b = line(3, device: "mac-b", changes: [("qqqq", "Rain.", "Rain B.")])
        let c = joinRainIntoLate(4, witness: 2, rainSeen: "Rain A.")
        let state = everyOrder([mint(), a, b, c])
        XCTAssertEqual(render(state), ["It was late. Rain A.", "Morning came."])
        XCTAssertEqual(state.absorbedVersions, [
            AbsorbedVersion(survivor: "pppp", absorbed: "qqqq", otherText: "Rain B.",
                            joinedText: "Rain A.", join: u(4), other: u(3))
        ])
    }

    func test_anUnseenEditToTheSurvivorIsToldOnTheSurvivor_inBothOrders() {
        // B, not having seen the join, rewrites "It was late.". The join's
        // words and B's collide on the survivor: one stands, the other waits
        // in the existing note (RULING-70). Nothing comes back as "Rain.".
        for (joinAt, editAt) in [(2, 3), (3, 2)] {
            let edit = line(editAt, device: "mac-b", changes: [("pppp", "It was late.", "It was late, she said.")])
            let state = everyOrder([mint(), joinRainIntoLate(joinAt), edit])
            let later = max(joinAt, editAt) == joinAt ? "It was late. Rain." : "It was late, she said."
            let earlier = later == "It was late. Rain." ? "It was late, she said." : "It was late. Rain."
            XCTAssertEqual(render(state), [later, "Morning came."], "join \(joinAt), edit \(editAt)")
            XCTAssertEqual(state.replaced.map(\.paragraphId), ["pppp"])
            XCTAssertEqual(state.replaced.map(\.replacedText), [earlier],
                           "the other version (with or without the joined words) waits on the survivor")
            XCTAssertEqual(state.homes.home(of: "qqqq"), "pppp")
            XCTAssertEqual(state.absorbedVersions, [])
        }
    }

    func test_anUnseenEditAThirdDeviceRemovedHavingSeenItIsNotHeld() {
        // B types "Rain, again." unseen by A's join (its line before or after
        // the join's); C saw B's words and deleted the paragraph. C's
        // deletion covers those words (rule 3): they left by a writer's own
        // act on words they had seen.
        for (joinAt, editAt) in [(2, 3), (3, 2)] {
            let c = line(4, device: "mac-c", seq: ["pppp", "rrrr"],
                         removed: [Op.Removal(paragraphId: "qqqq", witness: u(editAt))])
            let state = everyOrder([mint(), joinRainIntoLate(joinAt), unseenRainEdit(editAt), c])
            XCTAssertEqual(render(state), ["It was late. Rain.", "Morning came."], "join \(joinAt), edit \(editAt)")
            XCTAssertEqual(state.absorbedVersions, [], "join \(joinAt), edit \(editAt)")
            XCTAssertEqual(state.homes.home(of: "qqqq"), "pppp", "the joined words are on the survivor")
        }
    }

    // MARK: - A survivor removed later (the lead's ruling, 2026-12-13)

    /// A plain removal of "It was late. Rain." by `device` at line `n`,
    /// having seen the join's words for it (line `witness`).
    private func removeLate(_ n: Int, device: String = "mac-a", witness: Int) -> Op {
        line(n, device: device, seq: ["rrrr"], removed: [Op.Removal(paragraphId: "pppp", witness: u(witness))])
    }

    private func noteOnRain(_ n: Int) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)), device: "mac-b",
           session: "s", kind: .claudeComment,
           changes: [Op.ParagraphChange(paragraphId: "qqqq", prior: "Rain.", next: "")],
           provenance: Op.Provenance(annotationBody: "Wet?"))
    }

    func test_aSurvivorRemovedHavingNotSeenTheHeldWordsLetsTheAbsorbedParagraphStandAgain() {
        // A joins; B types in "Rain." unseen (before or after the join's
        // line); A, not having seen B's edit, deletes "It was late. Rain.".
        // A never saw "Rain, again.": it stands again as itself, its note
        // back on it.
        for (joinAt, editAt) in [(2, 3), (3, 2)] {
            let ops = [mint(), joinRainIntoLate(joinAt), unseenRainEdit(editAt), removeLate(4, witness: joinAt), noteOnRain(5)]
            let state = everyOrder(ops)
            XCTAssertEqual(render(state), ["Rain, again.", "Morning came."], "join \(joinAt), edit \(editAt)")
            XCTAssertEqual(state.homes.home(of: "qqqq"), "qqqq")
            XCTAssertNil(state.homes.cause(of: "qqqq"))
            XCTAssertEqual(state.absorbedVersions, [])
            let note = AnnotationDeriver.derive(ops: ops, paragraphs: state.paragraphs, homes: state.homes)
                .first { $0.id == u(5) }
            XCTAssertEqual(note?.paragraphId, "qqqq", "the note is back with its paragraph")
            XCTAssertEqual(note?.staleReason, .textChanged, "B's words changed under it")
        }
    }

    func test_aSurvivorRemovedWithNothingHeldTakesTheAbsorbedParagraph() {
        let state = everyOrder([mint(), joinRainIntoLate(2), removeLate(3, witness: 2), noteOnRain(4)])
        XCTAssertEqual(render(state), ["Morning came."])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "pppp", "its notes are the survivor's orphans, swept as today")
        XCTAssertEqual(state.absorbedVersions, [])
    }

    func test_aSurvivorRemovedByAThirdDeviceThatSawNeitherLetsTheHeldWordsStand() {
        // C saw the join's words for the survivor but neither B's edit nor
        // anything of "Rain." after the join.
        for (joinAt, editAt) in [(2, 3), (3, 2)] {
            let state = everyOrder([mint(), joinRainIntoLate(joinAt), unseenRainEdit(editAt),
                                    removeLate(4, device: "mac-c", witness: joinAt)])
            XCTAssertEqual(render(state), ["Rain, again.", "Morning came."], "join \(joinAt), edit \(editAt)")
            XCTAssertEqual(state.homes.home(of: "qqqq"), "qqqq")
        }
    }

    func test_aSurvivorRemovedByADeviceThatSawTheHeldVersionStillLetsItStand() {
        // C had B's edit (shown as a held version on the survivor) and
        // deleted the survivor. Its removal's witness is the survivor's
        // latest line, which says nothing of the held words: the log is the
        // same as when C had not seen them, so the fold keeps them (standing
        // again is the safe side).
        let state = everyOrder([mint(), joinRainIntoLate(2), unseenRainEdit(3),
                                removeLate(5, device: "mac-c", witness: 2)])
        XCTAssertEqual(render(state), ["Rain, again.", "Morning came."])
    }

    func test_aChainEndingAtARemovedSurvivorLetsTheHeldWordsStand() {
        // "Morning came." into "Rain." (2); "Rain. Morning came." into
        // "It was late." (3); B types in "Morning came." unseen (4); A deletes
        // "It was late. Rain. Morning came." (5) never having seen B's words.
        let first = line(2, changes: [("qqqq", "Rain.", "Rain. Morning came.")], seq: ["pppp", "qqqq"],
                         removed: [join("rrrr", into: "qqqq", witness: 1)])
        let second = line(3, changes: [("pppp", "It was late.", "It was late. Rain. Morning came.")],
                          seq: ["pppp"], removed: [join("qqqq", into: "pppp", witness: 2)])
        let edit = line(4, device: "mac-b", changes: [("rrrr", "Morning came.", "Morning came early.")])
        let gone = line(5, seq: [], removed: [Op.Removal(paragraphId: "pppp", witness: u(3))])
        let state = everyOrder([mint(), first, second, edit, gone])
        XCTAssertEqual(render(state), ["Morning came early."], "only the words no remover saw stand again")
        XCTAssertEqual(state.homes.home(of: "rrrr"), "rrrr")
        XCTAssertEqual(state.homes.home(of: "qqqq"), "pppp", "nothing held on it: taken with its survivor")
        XCTAssertEqual(state.absorbedVersions, [])

        // Nothing held anywhere: the removal takes the whole chain.
        let none = everyOrder([mint(), first, second, gone])
        XCTAssertEqual(render(none), [])
        XCTAssertEqual(none.homes.home(of: "rrrr"), "pppp")
    }

    func test_anUnseenEditAThirdDeviceRemovedUnseenIsHeld() {
        // C deleted "Rain." having seen only line 1: its removal covers
        // nothing (RULING-68), the join holds the paragraph off, and B's
        // words wait on the survivor.
        let c = line(4, device: "mac-c", seq: ["pppp", "rrrr"],
                     removed: [Op.Removal(paragraphId: "qqqq", witness: u(1))])
        let state = everyOrder([mint(), joinRainIntoLate(2), unseenRainEdit(3), c])
        XCTAssertEqual(render(state), ["It was late. Rain.", "Morning came."])
        XCTAssertEqual(state.absorbedVersions.map(\.otherText), ["Rain, again."])
    }

    func test_aWitnessOfAJoinWhoseSurvivorIsNotOnThePageIsNotOnThePage() {
        // B types "Rain." to "Rain, B." (2), mints "Snow." (3) and joins
        // "Rain, B." into it (4); A, unseen, joins "Rain." into "It was
        // late." (5, newer). Where B's "Snow." has arrived, "Rain, B." is on
        // the page in it. On a device whose fold lacks line 3 (rule 2a: the
        // survivor's creation untrusted), "Rain, B." is on no page: it waits
        // on "It was late. Rain." (I3).
        let edit = line(2, device: "mac-b", changes: [("qqqq", "Rain.", "Rain, B.")])
        let snow = line(3, device: "mac-b", changes: [("tttt", nil, "Snow.")], seq: ["pppp", "qqqq", "tttt", "rrrr"],
                        created: ["tttt"])
        let bJoin = line(4, device: "mac-b", changes: [("tttt", "Snow.", "Rain, B. Snow.")],
                         seq: ["pppp", "tttt", "rrrr"], removed: [join("qqqq", into: "tttt", witness: 2)])
        let full = everyOrder([mint(), edit, snow, bJoin, joinRainIntoLate(5)])
        XCTAssertEqual(full.paragraphs["tttt"], "Rain, B. Snow.")
        XCTAssertEqual(full.absorbedVersions, [], "B's words are on the page")

        let subset = everyOrder([mint(), edit, bJoin, joinRainIntoLate(5)])
        XCTAssertNil(subset.paragraphs["tttt"], "premise: the survivor's creation has not arrived")
        XCTAssertEqual(subset.absorbedVersions.map(\.otherText), ["Rain, B."], "on no page: it waits")

        // The ruling's arm reads the same set: A then deletes "It was late.
        // Rain." having seen only its own words. On the subset, "Rain, B."
        // was held, so it stands again; never taken with A's survivor.
        let gone = line(6, seq: ["rrrr"], removed: [Op.Removal(paragraphId: "pppp", witness: u(5))])
        let removed = everyOrder([mint(), edit, bJoin, joinRainIntoLate(5), gone])
        XCTAssertEqual(render(removed), ["Rain, B.", "Morning came."])
    }

    func test_aHeldParagraphIsAbsentAsJoinedNotRemoved() {
        // Its words wait on the survivor; nobody deleted it (review M2).
        let held = Deriver.absences(ops: [mint(), joinRainIntoLate(2), unseenRainEdit(3)])
        XCTAssertEqual(held.map(\.id), ["qqqq"])
        XCTAssertEqual(held.map(\.absence), [.joined])
        XCTAssertEqual(Deriver.departedOrOutOfPlay(ops: [mint(), joinRainIntoLate(2), unseenRainEdit(3)]), [],
                       "the safety net still judges it as a removal")
        let gone = Deriver.absences(ops: [mint(), line(2, seq: ["pppp", "rrrr"],
                                                       removed: [Op.Removal(paragraphId: "qqqq", witness: u(1))])])
        XCTAssertEqual(gone.map(\.absence), [.removed])
    }

    // MARK: - Chains, two joins, cycles, re-mints

    func test_aChainOfJoinsResolves() {
        // "Morning came." into "Rain." at 2; then "Rain. Morning came." into
        // "It was late." at 3; B's unseen edit of "Morning came." at 4.
        let first = line(2, changes: [("qqqq", "Rain.", "Rain. Morning came.")], seq: ["pppp", "qqqq"],
                         removed: [join("rrrr", into: "qqqq", witness: 1)])
        let second = line(3, changes: [("pppp", "It was late.", "It was late. Rain. Morning came.")],
                          seq: ["pppp"], removed: [join("qqqq", into: "pppp", witness: 2)])
        let edit = line(4, device: "mac-b", changes: [("rrrr", "Morning came.", "Morning came early.")])
        let state = everyOrder([mint(), first, second, edit])
        XCTAssertEqual(render(state), ["It was late. Rain. Morning came."])
        XCTAssertEqual(state.homes.home(of: "rrrr"), "pppp")
        XCTAssertEqual(state.homes.home(of: "qqqq"), "pppp")
        XCTAssertEqual(state.absorbedVersions, [
            AbsorbedVersion(survivor: "pppp", absorbed: "rrrr", otherText: "Morning came early.",
                            joinedText: "Morning came.", join: u(2), other: u(4))
        ], "held on the paragraph the chain ends at")
    }

    func test_twoJoinsOfOneParagraph_theNewestHoldsItsNotes() {
        // A joins "Rain." up into "It was late."; B, unseen, joins it down
        // into "Morning came.". Both keep the words; the newer join is home.
        for (upAt, downAt) in [(2, 3), (3, 2)] {
            let down = line(downAt, device: "mac-b", changes: [("rrrr", "Morning came.", "Rain. Morning came.")],
                            seq: ["pppp", "rrrr"], removed: [join("qqqq", into: "rrrr", witness: 1)])
            let state = everyOrder([mint(), joinRainIntoLate(upAt), down])
            XCTAssertEqual(render(state), ["It was late. Rain.", "Rain. Morning came."])
            XCTAssertEqual(state.homes.home(of: "qqqq"), upAt > downAt ? "pppp" : "rrrr")
            XCTAssertEqual(state.absorbedVersions, [])
        }
    }

    func test_twoJoinsIntoEachOther_theNewestHolds() {
        // A joins "Rain." into "It was late."; B (its order had them the
        // other way round) joins "It was late." into "Rain.". The older join
        // is cut (the lead's ruling, I2): the newest holds, and the other
        // Mac's joined paragraph waits on the standing one. Every sentence
        // once on the page; nothing lost.
        for (aAt, bAt) in [(2, 3), (3, 2)] {
            let a = joinRainIntoLate(aAt)
            let b = line(bAt, device: "mac-b", changes: [("qqqq", "Rain.", "Rain. It was late.")],
                         seq: ["qqqq", "rrrr"], removed: [join("pppp", into: "qqqq", witness: 1)])
            let state = everyOrder([mint(), a, b])
            if bAt > aAt {
                XCTAssertEqual(render(state), ["Rain. It was late.", "Morning came."], "each sentence once")
                XCTAssertEqual(state.absorbedVersions, [
                    AbsorbedVersion(survivor: "qqqq", absorbed: "pppp", otherText: "It was late. Rain.",
                                    joinedText: "It was late.", join: u(bAt), other: u(aAt))
                ], "A's joined paragraph waits on the one that stands")
                XCTAssertEqual(state.homes.home(of: "pppp"), "qqqq")
                XCTAssertEqual(state.homes.home(of: "qqqq"), "qqqq")
            } else {
                XCTAssertEqual(render(state), ["It was late. Rain.", "Morning came."], "each sentence once")
                XCTAssertEqual(state.absorbedVersions, [
                    AbsorbedVersion(survivor: "pppp", absorbed: "qqqq", otherText: "Rain. It was late.",
                                    joinedText: "Rain.", join: u(aAt), other: u(bAt))
                ])
                XCTAssertEqual(state.homes.home(of: "qqqq"), "pppp")
                XCTAssertEqual(state.homes.home(of: "pppp"), "pppp")
            }
            XCTAssertEqual(state.replaced, [])
        }
    }

    func test_threeJoinsInARing_theOldestIsCut() {
        // Three Macs, none seeing the others: "Rain." into "It was late.",
        // "Morning came." into "Rain.", "It was late." into "Morning came.".
        // Whichever join is oldest is cut; the paragraph it would have taken
        // stands, the other two wait on it, and no sentence shows twice.
        let joins: [(absorbed: String, survivor: String, next: String)] = [
            ("qqqq", "pppp", "It was late. Rain."),
            ("rrrr", "qqqq", "Rain. Morning came."),
            ("pppp", "rrrr", "Morning came. It was late.")
        ]
        let words = ["pppp": "It was late.", "qqqq": "Rain.", "rrrr": "Morning came."]
        for oldest in 0..<3 {
            var ops = [mint()]
            for k in 0..<3 {
                let j = joins[(oldest + k) % 3]
                ops.append(line(2 + k, device: "mac-\(j.survivor)", changes: [(j.survivor, words[j.survivor], j.next)],
                                seq: [j.survivor], removed: [join(j.absorbed, into: j.survivor, witness: 1)]))
            }
            let state = everyOrder(ops)
            let cut = joins[oldest]
            XCTAssertEqual(state.sequence, [cut.absorbed], "the oldest join's paragraph stands alone")
            XCTAssertEqual(state.paragraphs[cut.absorbed], joins.first { $0.survivor == cut.absorbed }!.next)
            XCTAssertEqual(state.absorbedVersions.count, 2, "the two held paragraphs wait on it")
            XCTAssertEqual(Set(state.absorbedVersions.map(\.survivor)), [cut.absorbed])
            for id in ["pppp", "qqqq", "rrrr"] { XCTAssertEqual(state.homes.home(of: id), cut.absorbed) }
            // Nothing lost: every sentence is on the page or waiting.
            let kept = render(state) + state.absorbedVersions.map(\.otherText)
            for w in words.values { XCTAssertTrue(kept.contains { $0.contains(w) }, "\(w) kept") }
            XCTAssertEqual(render(state).count, 1)
        }
    }

    func test_aJoinOfAReMintCopyMeansItsOriginal() {
        // Mac B re-minted the chapter before its history arrived (copies
        // p2/q2/r2 of the same words), then joined its "Rain." copy into its
        // "It was late." copy.
        let reMint = line(2, .bootstrap, device: "mac-b",
                          changes: [("pppw", nil, "It was late."), ("qqqw", nil, "Rain."), ("rrrw", nil, "Morning came.")],
                          seq: ["pppw", "qqqw", "rrrw"], created: ["pppw", "qqqw", "rrrw"])
        let bJoin = line(3, device: "mac-b", changes: [("pppw", "It was late.", "It was late. Rain.")],
                         seq: ["pppw", "rrrw"], removed: [join("qqqw", into: "pppw", witness: 2)])
        let state = everyOrder([mint(), reMint, bJoin])
        XCTAssertEqual(state.aliases["qqqw"], "qqqq", "premise: the copy aliases")
        XCTAssertEqual(render(state), ["It was late. Rain.", "Morning came."])
        XCTAssertEqual(state.homes.home(of: "qqqw"), "pppp")
        XCTAssertEqual(state.homes.home(of: "qqqq"), "pppp")
        XCTAssertEqual(state.homes.cause(of: "qqqw"), .joined)
        XCTAssertEqual(state.homes.home(of: "pppw"), "pppp")
        XCTAssertNil(state.homes.cause(of: "pppw"), "an alias alone is its own paragraph")
    }

    // MARK: - Older shapes beside the records

    func test_aRemovalBelowRule5NamingASurvivorIsAPlainRemoval() {
        // `into` is read only on a rule-5 line: on a rule-4 line it is a
        // plain removal, and B's unseen edit brings the paragraph back
        // (RULING-68).
        let old = line(2, changes: [("pppp", "It was late.", "It was late. Rain.")], seq: ["pppp", "rrrr"],
                       removed: [join("qqqq", into: "pppp", witness: 1)], rule: Op.wordsOnlyReMintRule)
        let state = everyOrder([mint(), old, unseenRainEdit(3)])
        XCTAssertEqual(render(state), ["It was late. Rain.", "Rain, again.", "Morning came."])
        XCTAssertEqual(state.homes, .none)
        XCTAssertEqual(state.absorbedVersions, [])
    }

    func test_aPlainRemovalBesideAJoinTakesItsOwnRuleAndTheJoinHolds() {
        // An older build (rule 4) deletes "Rain." having seen line 1 while B
        // edits it unseen and A joins it. The plain removal covers nothing;
        // the join holds; B's words wait.
        let older = line(4, device: "mac-c", seq: ["pppp", "rrrr"],
                         removed: [Op.Removal(paragraphId: "qqqq", witness: u(1))], rule: Op.wordsOnlyReMintRule)
        let state = everyOrder([mint(), joinRainIntoLate(2), unseenRainEdit(3), older])
        XCTAssertEqual(render(state), ["It was late. Rain.", "Morning came."])
        XCTAssertEqual(state.absorbedVersions.map(\.otherText), ["Rain, again."])
    }

    func test_aGuessedRemovalNamingASurvivorIsNoJoin() {
        // A removal marked a guess (Task 3) is not the writer's join: rule 3
        // judges it, and B's unseen words bring the paragraph back.
        let guess = line(2, changes: [("pppp", "It was late.", "It was late. Rain.")], seq: ["pppp", "rrrr"],
                         removed: [Op.Removal(paragraphId: "qqqq", witness: u(1), into: "pppp", guess: true)])
        let state = everyOrder([mint(), guess, unseenRainEdit(3)])
        XCTAssertEqual(render(state), ["It was late. Rain.", "Rain, again.", "Morning came."])
        XCTAssertEqual(state.homes.home(of: "qqqq"), "qqqq")
    }

    // MARK: - Splits

    func test_aSplitNamesItsHalvesInPageOrder() {
        let start = line(1, .bootstrap, changes: [("pppp", nil, "It was late. Rain fell. Snow fell.")],
                         seq: ["pppp"], created: ["pppp"])
        let split = line(2, changes: [("pppp", "It was late. Rain fell. Snow fell.", "It was late."),
                                      ("ssss", nil, "Rain fell."), ("tttt", nil, "Snow fell.")],
                         seq: ["pppp", "ssss", "tttt"], created: ["ssss", "tttt"],
                         splits: [Op.SplitRecord(from: "pppp", into: "tttt"), Op.SplitRecord(from: "pppp", into: "ssss")])
        let state = everyOrder([start, split])
        XCTAssertEqual(state.homes.splitHalves(of: "pppp"), ["ssss", "tttt"])
        XCTAssertEqual(state.homes.home(of: "ssss"), "ssss")

        // A half that leaves the page is no half; a split read below rule 5 is none.
        let gone = line(3, seq: ["pppp", "tttt"], removed: [Op.Removal(paragraphId: "ssss", witness: u(2))])
        XCTAssertEqual(everyOrder([start, split, gone]).homes.splitHalves(of: "pppp"), ["tttt"])
        let old = line(2, changes: [("pppp", "It was late. Rain fell. Snow fell.", "It was late."),
                                    ("ssss", nil, "Rain fell. Snow fell.")],
                       seq: ["pppp", "ssss"], created: ["ssss"],
                       splits: [Op.SplitRecord(from: "pppp", into: "ssss")], rule: Op.wordsOnlyReMintRule)
        XCTAssertEqual(everyOrder([start, old]).homes, .none)
    }

    func test_aSplitAgainstTheOtherDevicesEditRaisesTheExistingNote() {
        // RULING-70 as it stands: A splits "It was late. Rain fell."; B, not
        // having seen it, edits the whole paragraph. One replaced version on
        // the paragraph holds the other's whole text.
        let start = line(1, .bootstrap, changes: [("pppp", nil, "It was late. Rain fell.")],
                         seq: ["pppp"], created: ["pppp"])
        for (splitAt, editAt) in [(2, 3), (3, 2)] {
            let split = line(splitAt, changes: [("pppp", "It was late. Rain fell.", "It was late."),
                                                ("ssss", nil, "Rain fell.")],
                             seq: ["pppp", "ssss"], created: ["ssss"],
                             splits: [Op.SplitRecord(from: "pppp", into: "ssss")])
            let edit = line(editAt, device: "mac-b",
                            changes: [("pppp", "It was late. Rain fell.", "It was late. Rain fell hard.")])
            let state = everyOrder([start, split, edit])
            let splitLater = splitAt > editAt
            XCTAssertEqual(render(state), [splitLater ? "It was late." : "It was late. Rain fell hard.", "Rain fell."])
            XCTAssertEqual(state.replaced.map(\.paragraphId), ["pppp"])
            XCTAssertEqual(state.replaced.map(\.replacedText),
                           [splitLater ? "It was late. Rain fell hard." : "It was late."])
        }
    }

    // MARK: - Cost (I4)

    /// A 2,000-link join chain (paragraphs merged from the bottom with
    /// Backspace) and a 2,000-link split chain (a pasted block broken top
    /// down) derive in steps linear in the links (`DeriveCost.homeSteps`,
    /// beside the long-log bound in `ReMintAliasTests`), and a note at the
    /// top of the split chain finds its words at the bottom.
    func test_longJoinAndSplitChainsDeriveInLinearSteps() throws {
        let n = 2_000
        func id(_ k: Int) -> String { String(format: "c%03x", k) }
        let names = (0...n).map(id)
        var joins = [line(1, .bootstrap, changes: names.map { ($0, nil, "w \($0).") }, seq: names, created: names)]
        // Line 1 + i joins id(n - i + 1) into id(n - i); its witness is the
        // line that last gave the absorbed paragraph its words.
        for i in 1...n {
            let absorbed = n - i + 1, survivor = n - i
            joins.append(line(1 + i, changes: [(id(survivor), "w \(id(survivor)).", "w \(id(survivor)) +.")],
                              removed: [join(id(absorbed), into: id(survivor), witness: i == 1 ? 1 : i)]))
        }
        let (joined, joinCost) = Deriver.deriveWithSequenceFallbackCounting(ops: joins)
        XCTAssertEqual(joined.sequence, [id(0)], "premise: the chain holds")
        XCTAssertEqual(joined.homes.home(of: id(n)), id(0))
        XCTAssertEqual(joinCost.passes, 1)
        XCTAssertLessThanOrEqual(joinCost.homeSteps, 8 * n, "join chain")

        var splits = [line(1, .bootstrap, changes: [(id(0), nil, "w0.")], seq: [id(0)], created: [id(0)])]
        for k in 1...n {
            let words = k == n ? "Snow at the end." : "w\(k)."
            splits.append(line(1 + k, changes: [(id(k - 1), "w\(k - 1).", "w\(k - 1)"), (id(k), nil, words)],
                               created: [id(k)], splits: [Op.SplitRecord(from: id(k - 1), into: id(k))]))
        }
        let (split, splitCost) = Deriver.deriveWithSequenceFallbackCounting(ops: splits)
        XCTAssertEqual(split.sequence.count, n + 1, "premise: every half stands")
        XCTAssertEqual(splitCost.passes, 1)
        XCTAssertLessThanOrEqual(splitCost.homeSteps, 8 * n, "split chain")

        let span = SpanAnchor(quote: "Snow at the end", prefix: "", suffix: ".", posHint: 0)
        let onTop = Op(opId: u(n + 2), docId: "d_test", at: Date(timeIntervalSince1970: 0), device: "mac-a",
                       session: "s", kind: .claudeComment,
                       changes: [Op.ParagraphChange(paragraphId: id(0), prior: "w0.", next: "")],
                       provenance: Op.Provenance(annotationBody: "n", spanQuote: span.quote, spanPrefix: span.prefix,
                                                 spanSuffix: span.suffix, spanPosHint: span.posHint))
        let found = try XCTUnwrap(AnnotationAggregation.allAnnotations(ops: splits + [onTop]).first)
        XCTAssertEqual(found.paragraphId, id(n), "the note finds its words at the bottom of the chain")
    }

    // MARK: - No rule-5 record: exactly as before

    /// Every log with no record (no `into` or `splits` on a rule-5 line;
    /// rule-5 lines without them included, as the phone and Bootstrap write
    /// them since Task 1) derives exactly as it would with its lines at rule 4
    /// and every `into` and `splits` stripped: the same page, records and
    /// notes; homes are the aliases alone; nothing is absorbed.
    func test_aLogWithNoRecordDerivesAsBefore() {
        var rng = JoinFoldRNG(seed: 0x2a_7200)
        var logs: [[Op]] = []
        for _ in 0..<300 { logs.append(randomLog(&rng)) }
        // The shapes this file builds, at rule 4.
        logs.append([mint(), joinRainIntoLate(2), unseenRainEdit(3)].map(atRule4))
        logs.append([mint(), joinRainIntoLate(3, witness: 2), unseenRainEdit(2)].map(atRule4))

        for (i, log) in logs.enumerated() {
            let bare = log.map { atRule4(stripped($0)) }
            for derive in both {
                let got = derive(log)
                let want = derive(bare)
                XCTAssertEqual(got, want, "log \(i)")
                XCTAssertEqual(got.absorbedVersions, [], "log \(i)")
                XCTAssertEqual(got.homes, ParagraphHomes(aliases: got.aliases), "log \(i)")
                if got.aliases.isEmpty { XCTAssertEqual(got.homes, .none, "log \(i)") }
            }
            // Notes: on the alias's original, stale exactly as before, and
            // only ever for the words-changed reason.
            let state = Deriver.deriveWithSequenceFallback(ops: log)
            let notes = AnnotationDeriver.derive(ops: log, paragraphs: state.paragraphs, homes: state.homes)
            for note in notes {
                guard let creation = log.first(where: { $0.opId == note.id }),
                      let anchored = creation.changes.first?.paragraphId else { continue }
                let pid = state.aliases[anchored] ?? anchored
                XCTAssertEqual(note.paragraphId, pid, "log \(i)")
                let wasStale = creation.changes.first?.prior.map { state.paragraphs[pid] != $0 } ?? false
                XCTAssertEqual(note.isStale, wasStale, "log \(i)")
                XCTAssertEqual(note.staleReason, wasStale ? .textChanged : nil, "log \(i)")
            }
        }
    }

    private func atRule4(_ op: Op) -> Op {
        Op(opId: op.opId, docId: op.docId, at: op.at, device: op.device, session: op.session, kind: op.kind,
           changes: op.changes, sequence: op.sequence, removed: op.removed,
           orderRule: op.orderRule.map { min($0, Op.wordsOnlyReMintRule) },
           created: op.created, restored: op.restored, splits: op.splits)
    }

    private func stripped(_ op: Op) -> Op {
        Op(opId: op.opId, docId: op.docId, at: op.at, device: op.device, session: op.session, kind: op.kind,
           changes: op.changes, sequence: op.sequence,
           removed: op.removed?.map { Op.Removal(paragraphId: $0.paragraphId, witness: $0.witness, exact: $0.isExact) },
           orderRule: op.orderRule, created: op.created, restored: op.restored)
    }

    /// A seeded log over five paragraphs, its lines at rule 3, 4 or 5 (or
    /// old), with edits, removals, splits, restores, orders and notes; a
    /// removal names a survivor, and a line splits, only below rule 5 (where
    /// neither is a record).
    private func randomLog(_ rng: inout JoinFoldRNG) -> [Op] {
        let pool = ["aaaa", "bbbb", "cccc", "dddd", "eeee"]
        let words = ["One.", "Two.", "Three.", "Four, four.", "Five", ""]
        var ops = [line(1, .bootstrap, changes: pool.prefix(3).map { ($0, nil, words[rng.next(5)]) },
                        seq: Array(pool.prefix(3)), created: Array(pool.prefix(3)),
                        rule: rng.next(4) == 0 ? nil : Op.toldOrderRule + rng.next(3))]
        let count = 2 + rng.next(6)
        for n in 2...(count + 1) {
            let rule: Int? = rng.next(5) == 0 ? nil : Op.toldOrderRule + rng.next(3)
            let records = (rule ?? 0) >= Op.recordedOrderRule
            let device = ["mac-a", "mac-b", "mac-c"][rng.next(3)]
            switch rng.next(5) {
            case 0:
                let pid = pool[rng.next(5)]
                ops.append(line(n, .claudeComment, device: device,
                                changes: [(pid, rng.next(2) == 0 ? nil : words[rng.next(6)], "")], rule: nil))
            case 1:
                let pid = pool[rng.next(5)]
                let into = pool[rng.next(5)]
                ops.append(line(n, device: device, seq: rng.next(2) == 0 ? nil : pool.shuffled(using: &rng),
                                removed: [Op.Removal(paragraphId: pid, witness: u(1 + rng.next(n - 1)),
                                                     into: !records && rng.next(2) == 0 ? into : nil)],
                                restored: rng.next(4) == 0 ? [pool[rng.next(5)]] : nil, rule: rule))
            default:
                let a = pool[rng.next(5)], b = pool[rng.next(5)]
                ops.append(line(n, rng.next(6) == 0 ? .claudeAccept : .typingBurst, device: device,
                                changes: [(a, rng.next(2) == 0 ? nil : words[rng.next(6)], words[rng.next(6)]),
                                          (b, nil, words[rng.next(6)])],
                                seq: rng.next(3) == 0 ? pool.shuffled(using: &rng) : nil,
                                created: rng.next(2) == 0 ? [b] : nil,
                                splits: !records && rng.next(3) == 0 ? [Op.SplitRecord(from: a, into: b)] : nil,
                                rule: rule))
            }
        }
        return ops
    }
}

/// SplitMix64: a seeded generator, so a failing log reproduces.
struct JoinFoldRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func next(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
}
