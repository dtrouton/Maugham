import XCTest
@testable import MaughamCore

/// Told-not-silent plan 2, Task 1: the fold records the version of a
/// paragraph that a change replaced. A change on a told-rule line
/// (`Op.toldOrderRule`) whose `prior` is not what stood replaced someone's
/// words without seeing them; the words that stood are recorded in
/// `DerivedState.replaced`, the change is applied as always.
final class ReplacedVersionTests: XCTestCase {

    // MARK: - Builders

    /// A ULID-shaped op id; `n` fixes the fold order.
    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    /// One line. `changes` are (paragraph, prior, next); `rule` nil is an old line.
    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String?, String)] = [], seq: [String]? = nil,
        removed: [(String, Int)]? = nil, created: [String]? = nil,
        restored: [String]? = nil, rule: Int? = Op.toldOrderRule
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: $0.1, next: $0.2) },
           sequence: seq,
           removed: removed.map { $0.map { Op.Removal(paragraphId: $0.0, witness: u($0.1)) } },
           orderRule: rule, created: created, restored: restored)
    }

    /// Mints `pppp` "One." at line 1.
    private func mint(rule: Int? = Op.toldOrderRule) -> Op {
        line(1, .bootstrap, changes: [("pppp", nil, "One.")], seq: ["pppp"],
             created: rule == nil ? nil : ["pppp"], rule: rule)
    }

    /// The collision: A and B both start from "One."; A's line sorts first.
    private func collision(rule: Int? = Op.toldOrderRule, bKind: OpKind = .typingBurst) -> [Op] {
        [mint(rule: rule),
         line(2, changes: [("pppp", "One.", "One A.")], rule: rule),
         line(3, bKind, device: "mac-b", changes: [("pppp", "One.", "One B.")], rule: rule)]
    }

    private let both: [([Op]) -> Deriver.DerivedState] = [Deriver.derive, Deriver.deriveWithSequenceFallback]

    // MARK: - The marker

    /// The told rule is 3 and every later rule keeps it (a line at 4, the
    /// words-only re-mint rule, is still a told-rule line: `>= toldOrderRule`).
    func test_theToldRuleHoldsUnderTheCurrentRule() {
        XCTAssertEqual(Op.toldOrderRule, 3)
        XCTAssertEqual(Op.currentOrderRule, 5)
        XCTAssertGreaterThanOrEqual(Op.currentOrderRule, Op.toldOrderRule)
    }

    // MARK: - Lines that record nothing

    func test_anOldLogRecordsNothing() {
        for derive in both {
            let s = derive(collision(rule: nil))
            XCTAssertEqual(s.replaced, [])
            XCTAssertEqual(s.paragraphs, ["pppp": "One B."])
            XCTAssertEqual(s.sequence, ["pppp"])
            XCTAssertEqual(s.latestChange, ["pppp": u(3)])
            XCTAssertEqual(s.aliases, [:])
        }
    }

    func test_aStepTwoLogBelowTheToldRuleRecordsNothing() {
        for derive in both {
            let s = derive(collision(rule: 2))
            XCTAssertEqual(s.replaced, [])
            XCTAssertEqual(s.paragraphs, ["pppp": "One B."])
            XCTAssertEqual(s.sequence, ["pppp"])
        }
    }

    func test_typingOnWhatStandsRecordsNothing() {
        let ops = [mint(),
                   line(2, changes: [("pppp", "One.", "One A.")]),
                   line(3, device: "mac-b", changes: [("pppp", "One A.", "One B.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.replaced, [])
            XCTAssertEqual(s.paragraphs, ["pppp": "One B."])
        }
    }

    func test_aRestatementOfTheSameWordsRecordsNothing() {
        // B's words are the slot's visible words; only an anchor differs.
        let ops = [mint(),
                   line(2, changes: [("pppp", "One.", "One A.")]),
                   line(3, device: "mac-b", changes: [("pppp", "One.", "One A. <!--t-abcdef-->")])]
        XCTAssertEqual(Deriver.visibleText("One A. <!--t-abcdef-->"), "One A.", "premise: an anchor is invisible")
        for derive in both {
            XCTAssertEqual(derive(ops).replaced, [])
        }
    }

    func test_aRemovingChangeRecordsNothing() {
        let ops = [mint(),
                   line(2, changes: [("pppp", "One.", "One A.")]),
                   line(3, device: "mac-b", changes: [("pppp", "One.", "")], removed: [("pppp", 1)])]
        for derive in both {
            XCTAssertEqual(derive(ops).replaced, [])
        }
    }

    /// A restore (a checkpoint revert, a rewind) over words its Mac had not
    /// seen records them as a revert does (the lead's ruling, 2026-12-13;
    /// until then a restore recorded nothing), and is applied as always.
    func test_aRestoreRecordsAsARevertDoes() {
        for derive in both {
            let s = derive(collision(bKind: .checkpointRestore))
            XCTAssertEqual(s.replaced, [collisionRecord])
            XCTAssertEqual(s.paragraphs, ["pppp": "One B."], "applied as always")
        }
    }

    func test_aChangeWithNoPriorRecordsNothing() {
        let ops = [mint(),
                   line(2, changes: [("pppp", "One.", "One A.")]),
                   line(3, device: "mac-b", changes: [("pppp", nil, "One B.")])]
        for derive in both {
            XCTAssertEqual(derive(ops).replaced, [])
        }
    }

    func test_aFirstChangeWithAPriorRecordsNothing() {
        let ops = [line(1, changes: [("pppp", "Something else.", "One.")], seq: ["pppp"], created: ["pppp"])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.replaced, [])
            XCTAssertEqual(s.paragraphs, ["pppp": "One."])
        }
    }

    // MARK: - Lines that record

    func test_twoEditsFromOneStartRecordTheEarlier() {
        for kind in [OpKind.typingBurst, .claudeAccept, .claudeAcceptRevert] {
            for derive in both {
                let s = derive(collision(bKind: kind))
                XCTAssertEqual(s.replaced, [
                    ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                                    replacedBy: u(3), replacingText: "One B.")
                ], "\(kind)")
                XCTAssertEqual(s.paragraphs, ["pppp": "One B."], "\(kind): the page shows B's")
                XCTAssertEqual(s.sequence, ["pppp"])
            }
        }
    }

    func test_buildingOnTheReplacedVersionLapsesItsRecord() {
        let ops = collision() + [line(4, changes: [("pppp", "One A.", "One A2.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.replaced, [
                ReplacedVersion(paragraphId: "pppp", replacedText: "One B.", replaced: u(3),
                                replacedBy: u(4), replacingText: "One A2.")
            ])
            XCTAssertEqual(s.paragraphs, ["pppp": "One A2."])
        }
    }

    func test_aCopysChangeIsRecordedUnderTheOriginalsId() {
        // A edits p; B re-mints the older "One." as wwww (an alias of p) and
        // types on it from "One.", never having seen A's words.
        let ops = [mint(),
                   line(2, changes: [("pppp", "One.", "One A.")]),
                   line(3, .bootstrap, device: "mac-b", changes: [("wwww", nil, "One.")], seq: ["wwww"],
                        created: ["wwww"]),
                   line(4, device: "mac-b", changes: [("wwww", "One.", "One B.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.aliases["wwww"], "pppp", "premise: the copy aliases the original")
            XCTAssertEqual(s.replaced, [
                ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                                replacedBy: u(4), replacingText: "One B.")
            ])
            XCTAssertEqual(s.paragraphs, ["pppp": "One B."])
        }
    }

    /// Controller ruling R1: a change whose start has not arrived. B typed on
    /// top of A's "Aitch one. [a1]", but A's line is not in this partial log,
    /// so B's `prior` never stood here; the record names the text this log
    /// had ("Aitch one."). A known limit of reading `prior` from a partial
    /// log (Task 2 handles the case where A's line is present).
    func test_aChangeWhoseStartHasNotArrivedRecordsTheTextItFound() {
        let ops = [line(1, .bootstrap, changes: [("pppp", nil, "Aitch one.")], seq: ["pppp"], created: ["pppp"]),
                   line(3, device: "mac-b", changes: [("pppp", "Aitch one. [a1]", "Aitch one. [a1] [b1]")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.replaced, [
                ReplacedVersion(paragraphId: "pppp", replacedText: "Aitch one.", replaced: u(1),
                                replacedBy: u(3), replacingText: "Aitch one. [a1] [b1]")
            ])
        }
    }

    /// The owner's ruling, 2026-12-17 (close-out piece B; was "…IsDropped",
    /// which pinned the silence): a record whose paragraph the writer's own
    /// removal took off is kept, so its note still tells the replaced words.
    func test_aRecordForAParagraphThatLeftIsKept() {
        let ops = collision() + [line(4, seq: [], removed: [("pppp", 3)])]
        for derive in both {
            let s = derive(ops)
            XCTAssertNil(s.paragraphs["pppp"], "premise: p left the page")
            XCTAssertEqual(s.replaced, [
                ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                                replacedBy: u(3), replacingText: "One B.")
            ])
        }
    }

    /// Ruling R5: a replaced version back on the page is owed no note. A
    /// checkpoint restore puts A's words back over B's.
    func test_aReplacedVersionPutBackOnThePageRecordsNothing() {
        let ops = collision() + [line(4, .checkpointRestore, changes: [("pppp", "One B.", "One A.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.paragraphs, ["pppp": "One A."], "premise: the restore put A's words back")
            XCTAssertEqual(s.replaced, [])
        }
    }

    /// A record made before its paragraph left returns when the paragraph
    /// is brought back with the standing words: the replaced words are again
    /// absent from a page that shows their paragraph.
    func test_aRecordReturnsWithItsParagraph() {
        let ops = collision() + [line(4, seq: [], removed: [("pppp", 3)]),
                                 line(5, .checkpointRestore, changes: [("pppp", "One B.", "One B.")],
                                      seq: ["pppp"], restored: ["pppp"])]
        for derive in both {
            XCTAssertEqual(derive(Array(ops.prefix(4))).replaced.map(\.replacedText), ["One A."],
                           "premise: kept while p is gone (close-out piece B)")
            let s = derive(ops)
            XCTAssertEqual(s.paragraphs, ["pppp": "One B."], "premise: p is back")
            XCTAssertEqual(s.replaced, [
                ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                                replacedBy: u(3), replacingText: "One B.")
            ])
        }
    }

    // MARK: - Ruling R6: replaced words put back and then changed

    /// The record the collision makes: A's words, replaced by B's.
    private var collisionRecord: ReplacedVersion {
        ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                        replacedBy: u(3), replacingText: "One B.")
    }

    private func assertEveryOrder(_ ops: [Op], _ want: [ReplacedVersion],
                                  file: StaticString = #filePath, line: UInt = #line) {
        for derive in both {
            XCTAssertEqual(derive(ops).replaced, want, file: file, line: line)
            for rotation in 1..<ops.count {
                let shuffled = Array(ops[rotation...] + ops[..<rotation]).reversed()
                XCTAssertEqual(derive(Array(shuffled)), derive(ops), "rotation \(rotation)", file: file, line: line)
            }
        }
    }

    /// Use The Other (a told change from B's words to A's), then an ordinary
    /// edit of A's words: they were on the page and a later act replaced
    /// them, so the collision is owed nothing.
    func test_R6_theOtherVersionChosenThenEditedLeavesNoRecord() {
        let ops = collision() + [line(4, changes: [("pppp", "One B.", "One A.")]),
                                 line(5, changes: [("pppp", "One A.", "One A, revised.")])]
        assertEveryOrder(ops, [])
        XCTAssertEqual(Deriver.derive(ops: ops).paragraphs, ["pppp": "One A, revised."])
    }

    /// The same, from another device that had seen A's words: the same.
    func test_R6_anEditFromAnotherDeviceThatSawTheChoiceLeavesNoRecord() {
        let ops = collision() + [line(4, changes: [("pppp", "One B.", "One A.")]),
                                 line(5, device: "mac-b", changes: [("pppp", "One A.", "One A, by B.")])]
        assertEveryOrder(ops, [])
    }

    /// ⌘Z of Use The Other puts B's words back: the collision stands as it
    /// was, and its record returns unchanged.
    func test_R6_puttingTheReplacingVersionBackKeepsTheRecord() {
        let ops = collision() + [line(4, changes: [("pppp", "One B.", "One A.")]),
                                 line(5, changes: [("pppp", "One A.", "One B.")])]
        assertEveryOrder(ops, [collisionRecord])
    }

    /// A checkpoint restore puts A's words back; a told edit of them then
    /// leaves no record.
    func test_R6_aRestoreOfTheReplacedWordsThenAnEditLeavesNoRecord() {
        let ops = collision() + [line(4, .checkpointRestore, changes: [("pppp", "One B.", "One A.")], rule: nil),
                                 line(5, changes: [("pppp", "One A.", "One A2.")])]
        assertEveryOrder(ops, [])
    }

    /// Ruling R9 (corrected 2026-12-09): R6 is a told-rule line's act; a
    /// restore ends the record only where its `prior` is the chosen words. A
    /// told restore that had seen them drops the record like a told edit.
    func test_R9_aToldRestoreOverTheChoiceLeavesNoRecord() {
        let ops = collision() + [line(4, changes: [("pppp", "One B.", "One A.")]),
                                 line(5, .checkpointRestore, changes: [("pppp", "One A.", "One A2.")])]
        assertEveryOrder(ops, [])
    }

    /// Ruling R9: an untold line (an old build, the phone) cannot say what
    /// it saw, so its change over the chosen words leaves the record, which
    /// shows again once the page differs from them.
    func test_R9_anUntoldAcceptOverTheChoiceLeavesTheRecordToShow() {
        let ops = collision() + [line(4, changes: [("pppp", "One B.", "One A.")]),
                                 line(5, .claudeAccept, device: "phone",
                                      changes: [("pppp", "One A.", "One A, accepted.")], rule: nil)]
        assertEveryOrder(Array(ops.prefix(4)), [])
        assertEveryOrder(ops, [collisionRecord])
        XCTAssertEqual(Deriver.derive(ops: ops).paragraphs, ["pppp": "One A, accepted."])
    }

    /// Ruling R9 as corrected (whole-branch review C1, 2026-12-09): a told-rule
    /// line of a kind that is never told (a revert, a restore) ends the record
    /// only when its writer had the chosen words in front of it (its visible
    /// `prior` is them). The phone accepted B over A unseen; the Mac pressed
    /// Use The Other; the phone, not having that line, reverts the accept from
    /// B's words. A's words are held, so they are not left in History
    /// alone. Since plan 4 Task 4 fix round 1 the revert makes its own record
    /// of them (it replaced them unseen), replacing the collision's: the
    /// record names Use The Other's line as the one that wrote them and the
    /// revert as the one that replaced them.
    func test_R9_aStaleRevertOverTheChoiceLeavesTheRecordToShow() {
        let ops = collision() + [line(4, changes: [("pppp", "One B.", "One A.")]),
                                 line(5, .claudeAcceptRevert, device: "phone",
                                      changes: [("pppp", "One B.", "One.")])]
        assertEveryOrder(ops, [
            ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(4),
                            replacedBy: u(5), replacingText: "One.")
        ])
        XCTAssertEqual(Deriver.derive(ops: ops).paragraphs, ["pppp": "One."])
    }

    /// The mirror on a Mac: a restore from a device that had not seen the
    /// choice (its `prior` is B's words) leaves A's words to show. Since the
    /// lead's ruling of 2026-12-13 it records them itself, as the revert
    /// above does: the record names Use The Other's line and the restore.
    func test_R9_aStaleRestoreOverTheChoiceLeavesTheRecordToShow() {
        let ops = collision() + [line(4, changes: [("pppp", "One B.", "One A.")]),
                                 line(5, .checkpointRestore, device: "mac-c",
                                      changes: [("pppp", "One B.", "One.")])]
        assertEveryOrder(ops, [
            ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(4),
                            replacedBy: u(5), replacingText: "One.")
        ])
        XCTAssertEqual(Deriver.derive(ops: ops).paragraphs, ["pppp": "One."])
    }

    /// A revert whose writer had seen the choice ends the record, as R6 says.
    func test_R9_aRevertThatSawTheChoiceLeavesNoRecord() {
        let ops = collision() + [line(4, changes: [("pppp", "One B.", "One A.")]),
                                 line(5, .claudeAcceptRevert, device: "phone",
                                      changes: [("pppp", "One A.", "One.")])]
        assertEveryOrder(ops, [])
    }

    // MARK: - A revert over words its writer never saw (plan 4, Task 4)

    /// The phone accepted "Two B." from "Two."; a Mac typed "Two A." on top
    /// of "Two B."; the phone, not having "Two A.", reverts its accept from
    /// "Two B." back to "Two.". The revert stands, and "Two A." is held by a
    /// note. "Two." is in the lineage of "Two A." (it was typed on what the
    /// accept was made from), but a revert is a new act putting words back,
    /// not an older edit the standing version was typed on top of: the
    /// typed-on-top exception (RULING-70 amended, R7) does not hold it off.
    private func acceptThenTypedOnByTheMac(revertPrior: String, device: String = "phone",
                                           rule: Int? = Op.toldOrderRule) -> [Op] {
        [line(1, .bootstrap, changes: [("pppp", nil, "Two.")], seq: ["pppp"], created: ["pppp"]),
         line(2, .claudeAccept, device: "phone", changes: [("pppp", "Two.", "Two B.")]),
         line(3, changes: [("pppp", "Two B.", "Two A.")]),
         line(4, .claudeAcceptRevert, device: device, changes: [("pppp", revertPrior, "Two.")], rule: rule)]
    }

    func test_aRevertOverWordsItsWriterNeverSawRecordsThem() {
        for device in ["phone", "mac-b"] {
            let ops = acceptThenTypedOnByTheMac(revertPrior: "Two B.", device: device)
            assertEveryOrder(ops, [
                ReplacedVersion(paragraphId: "pppp", replacedText: "Two A.", replaced: u(3),
                                replacedBy: u(4), replacingText: "Two.")
            ])
            for derive in both {
                XCTAssertEqual(derive(ops).paragraphs, ["pppp": "Two."], "\(device): the revert stands")
            }
        }
    }

    /// Review Focus 4: a revert whose writer had the standing words on screen
    /// raises nothing.
    func test_aRevertThatSawTheStandingWordsRecordsNothing() {
        let ops = acceptThenTypedOnByTheMac(revertPrior: "Two A.")
        assertEveryOrder(ops, [])
        XCTAssertEqual(Deriver.derive(ops: ops).paragraphs, ["pppp": "Two."])
    }

    /// A revert below the told rule (an older build's) cannot say what it
    /// saw: applied as always, nothing recorded.
    func test_aRevertBelowTheToldRuleRecordsNothing() {
        let ops = acceptThenTypedOnByTheMac(revertPrior: "Two B.", rule: 2)
        for derive in both {
            XCTAssertEqual(derive(ops).replaced, [])
            XCTAssertEqual(derive(ops).paragraphs, ["pppp": "Two."])
        }
    }

    /// A peer that never saw the choice types from B's words over A's: A's
    /// words are replaced unseen again, by C's — one record, about that.
    func test_R6_anUnseenChangeOverTheChoiceRecordsOnlyItself() {
        let ops = collision() + [line(4, changes: [("pppp", "One B.", "One A.")]),
                                 line(5, device: "mac-c", changes: [("pppp", "One B.", "One C.")])]
        assertEveryOrder(ops, [
            ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(4),
                            replacedBy: u(5), replacingText: "One C.")
        ])
    }

    func test_theRecordsAreIndependentOfInputOrder() {
        let ops = collision()
        let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        for derive in both {
            let want = derive(ops)
            XCTAssertEqual(want.replaced.count, 1, "premise: the collision records")
            for o in orders {
                XCTAssertEqual(derive(o.map { ops[$0] }), want, "\(o)")
            }
        }
    }

    // MARK: - A version typed on top of the other stands (RULING-70 amended)

    /// B typed on top of A's "Aitch one. [a1]" but B's line has the earlier
    /// opId. `bRule`/`aRule` nil is an old line.
    private func typedOnTop(aNext: String = "Aitch one. [a1]",
                            bRule: Int? = Op.toldOrderRule, aRule: Int? = Op.toldOrderRule,
                            mintRule: Int? = Op.toldOrderRule) -> [Op] {
        [line(1, .bootstrap, changes: [("pppp", nil, "Aitch one.")], seq: ["pppp"],
              created: mintRule == nil ? nil : ["pppp"], rule: mintRule),
         line(2, device: "mac-b", changes: [("pppp", "Aitch one. [a1]", "Aitch one. [a1] [b1]")], rule: bRule),
         line(3, changes: [("pppp", "Aitch one.", aNext)], rule: aRule)]
    }

    func test_theVersionTypedOnTopStandsThoughSavedFirst() {
        for derive in both {
            let s = derive(typedOnTop())
            XCTAssertEqual(s.paragraphs, ["pppp": "Aitch one. [a1] [b1]"])
            XCTAssertEqual(s.replaced, [])
            XCTAssertEqual(s.latestChange, ["pppp": u(2)])
            XCTAssertEqual(s.sequence, ["pppp"])
        }
    }

    func test_typedOnBeforeSavingIsARealCollision() {
        for derive in both {
            let s = derive(typedOnTop(aNext: "Aitch one. [a1] [a2]"))
            XCTAssertEqual(s.paragraphs, ["pppp": "Aitch one. [a1] [a2]"])
            XCTAssertEqual(s.replaced, [
                ReplacedVersion(paragraphId: "pppp", replacedText: "Aitch one. [a1] [b1]", replaced: u(2),
                                replacedBy: u(3), replacingText: "Aitch one. [a1] [a2]")
            ])
        }
    }

    func test_theExceptionNeedsAToldRuleLineUnderneath() {
        for derive in both {
            let s = derive(typedOnTop(bRule: 2))
            XCTAssertEqual(s.paragraphs, ["pppp": "Aitch one. [a1]"], "B's prior is not trusted")
            XCTAssertEqual(s.replaced, [
                ReplacedVersion(paragraphId: "pppp", replacedText: "Aitch one. [a1] [b1]", replaced: u(2),
                                replacedBy: u(3), replacingText: "Aitch one. [a1]")
            ])
        }
    }

    func test_theExceptionIsIndependentOfInputOrder() {
        let ops = typedOnTop()
        let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        for derive in both {
            let want = derive(ops)
            XCTAssertEqual(want.paragraphs, ["pppp": "Aitch one. [a1] [b1]"], "premise")
            for o in orders {
                XCTAssertEqual(derive(o.map { ops[$0] }), want, "\(o)")
            }
        }
    }

    func test_anOldLogStillTakesTheLatest() {
        for derive in both {
            let s = derive(typedOnTop(bRule: nil, aRule: nil, mintRule: nil))
            XCTAssertEqual(s.paragraphs, ["pppp": "Aitch one. [a1]"])
            XCTAssertEqual(s.replaced, [])
        }
    }

    /// The chain: B typed on A1's words and A1 is skipped; A2, typed on A1
    /// without B's words, is a real collision and records B's version.
    func test_aLaterEditOnTheSkippedVersionIsARealCollision() {
        let ops = [mint(),
                   line(2, device: "mac-b", changes: [("pppp", "One A1.", "One A1 B.")]),
                   line(3, changes: [("pppp", "One.", "One A1.")]),
                   line(4, changes: [("pppp", "One A1.", "One A1 A2.")])]
        for derive in both {
            XCTAssertEqual(derive(Array(ops.prefix(3))).paragraphs, ["pppp": "One A1 B."], "premise: A1 skipped")
            let s = derive(ops)
            XCTAssertEqual(s.paragraphs, ["pppp": "One A1 A2."])
            XCTAssertEqual(s.replaced, [
                ReplacedVersion(paragraphId: "pppp", replacedText: "One A1 B.", replaced: u(2),
                                replacedBy: u(4), replacingText: "One A1 A2.")
            ])
        }
    }

    // MARK: - Ruling R7: typed on top through the whole lineage (final review I1)

    /// RULING-70's example with pauses: the desktop (Edit Anyway, it saw the
    /// laptop's "XA") saves `bursts` bursts on top of "XA", each starting
    /// from the one before; the laptop's line ("X" → "XA") saves after them.
    private func burstsOnTop(_ bursts: Int) -> [Op] {
        var ops = [line(1, .bootstrap, changes: [("pppp", nil, "X")], seq: ["pppp"], created: ["pppp"])]
        var standing = "XA"
        for b in 0..<bursts {
            let next = standing + "B"
            ops.append(line(2 + b, device: "mac-b", changes: [("pppp", standing, next)]))
            standing = next
        }
        ops.append(line(2 + bursts, changes: [("pppp", "X", "XA")]))
        return ops
    }

    private func assertEveryOrderDerives(_ ops: [Op], file: StaticString = #filePath, line: UInt = #line) {
        for derive in both {
            let want = derive(ops)
            for rotation in 1..<ops.count {
                let shuffled = Array(Array(ops[rotation...] + ops[..<rotation]).reversed())
                XCTAssertEqual(derive(shuffled), want, "rotation \(rotation)", file: file, line: line)
                XCTAssertEqual(derive(Array(ops[rotation...] + ops[..<rotation])), want,
                               "rotation \(rotation), forward", file: file, line: line)
            }
        }
    }

    func test_R7_twoBurstsOnTopStandThoughTheOtherSavedLater() {
        let ops = burstsOnTop(2)
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.paragraphs, ["pppp": "XABB"])
            XCTAssertEqual(s.replaced, [])
            XCTAssertEqual(s.latestChange, ["pppp": u(3)], "the laptop's line changed nothing")
        }
        assertEveryOrderDerives(ops)
    }

    func test_R7_threeBurstsOnTopStandThoughTheOtherSavedLater() {
        let ops = burstsOnTop(3)
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.paragraphs, ["pppp": "XABBB"])
            XCTAssertEqual(s.replaced, [])
            XCTAssertEqual(s.latestChange, ["pppp": u(4)])
        }
        assertEveryOrderDerives(ops)
    }

    /// The laptop's line sorts between the two bursts: skipped, then the
    /// second burst builds on the first as always.
    func test_R7_theOtherSavedBetweenTheBurstsIsSkippedToo() {
        let ops = [line(1, .bootstrap, changes: [("pppp", nil, "X")], seq: ["pppp"], created: ["pppp"]),
                   line(2, device: "mac-b", changes: [("pppp", "XA", "XAB")]),
                   line(3, changes: [("pppp", "X", "XA")]),
                   line(4, device: "mac-b", changes: [("pppp", "XAB", "XABB")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.paragraphs, ["pppp": "XABB"])
            XCTAssertEqual(s.replaced, [])
        }
        assertEveryOrderDerives(ops)
    }

    /// A restore in the middle breaks the chain: what stands after it was not
    /// typed on top of "XA", so the laptop's line is a real collision.
    func test_R7_aRestoreBreaksTheChain() {
        let ops = [line(1, .bootstrap, changes: [("pppp", nil, "X")], seq: ["pppp"], created: ["pppp"]),
                   line(2, device: "mac-b", changes: [("pppp", "XA", "XAB")]),
                   line(3, .checkpointRestore, device: "mac-b", changes: [("pppp", "XAB", "Y")]),
                   line(4, device: "mac-b", changes: [("pppp", "Y", "YB")]),
                   line(5, changes: [("pppp", "X", "XA")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.paragraphs, ["pppp": "XA"])
            XCTAssertEqual(s.replaced, [
                ReplacedVersion(paragraphId: "pppp", replacedText: "YB", replaced: u(4),
                                replacedBy: u(5), replacingText: "XA")
            ])
        }
        assertEveryOrderDerives(ops)
    }

    /// An untold line in the middle breaks it the same way.
    func test_R7_anUntoldLineBreaksTheChain() {
        let ops = [line(1, .bootstrap, changes: [("pppp", nil, "X")], seq: ["pppp"], created: ["pppp"]),
                   line(2, device: "mac-b", changes: [("pppp", "XA", "XAB")]),
                   line(3, device: "phone", changes: [("pppp", "XAB", "XABP")], rule: 2),
                   line(4, device: "mac-b", changes: [("pppp", "XABP", "XABPB")]),
                   line(5, changes: [("pppp", "X", "XA")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.paragraphs, ["pppp": "XA"])
            XCTAssertEqual(s.replaced.map(\.replacedText), ["XABPB"])
        }
        assertEveryOrderDerives(ops)
    }

    /// A removal that saw the version typed on top covers the paragraph,
    /// the skipped change notwithstanding; one witnessing the skipped
    /// change's words covers nothing (keep, never lose).
    func test_aRemovalThatSawTheVersionTypedOnTopCovers() {
        let sawB = typedOnTop() + [line(4, seq: [], removed: [("pppp", 2)])]
        let sawA = typedOnTop() + [line(4, seq: [], removed: [("pppp", 3)])]
        for derive in both {
            let s = derive(sawB)
            XCTAssertNil(s.paragraphs["pppp"])
            XCTAssertEqual(s.replaced, [])
            XCTAssertEqual(derive(sawA).paragraphs, ["pppp": "Aitch one. [a1] [b1]"])
        }
    }

    /// The change not applied still counts for what else its line carries.
    func test_aChangeNotAppliedStillCarriesItsLinesOrderAndCreation() {
        var ops = typedOnTop()
        ops[2] = line(3, changes: [("pppp", "Aitch one.", "Aitch one. [a1]"), ("qqqq", nil, "New.")],
                      seq: ["qqqq", "pppp"], created: ["qqqq"])
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["qqqq", "pppp"])
            XCTAssertEqual(s.paragraphs, ["pppp": "Aitch one. [a1] [b1]", "qqqq": "New."])
            XCTAssertEqual(s.replaced, [])
        }
    }

    // MARK: - The record follows its replacing version (Denver, 2026-12-06; final review I2)

    /// Typing under a sync: B's line is replaced by A's merge burst (u3), then
    /// A's next burst (u4) types on from A's own words. The record's replacing
    /// text is A's latest; its replacedBy stays the collision's line.
    func test_followsTheReplacingVersionThroughTheWritersNextBurst() {
        let ops = collision() + [line(4, device: "mac-b", changes: [("pppp", "One B.", "One B, typed on.")])]
        assertEveryOrder(ops, [
            ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                            replacedBy: u(3), replacingText: "One B, typed on.")
        ])
        XCTAssertEqual(Deriver.derive(ops: ops).paragraphs, ["pppp": "One B, typed on."], "the page as always")
    }

    /// Two offline sessions: B1 saved first, then A1, A2, A3, each typed on
    /// the one before. The record names B1 replaced by A1, and its replacing
    /// text is A3.
    func test_followsTheReplacingVersionThroughASessionOfBursts() {
        let ops = [mint(),
                   line(2, device: "mac-b", changes: [("pppp", "One.", "One B1.")]),
                   line(3, changes: [("pppp", "One.", "One A1.")]),
                   line(4, changes: [("pppp", "One A1.", "One A2.")]),
                   line(5, changes: [("pppp", "One A2.", "One A3.")])]
        assertEveryOrder(ops, [
            ReplacedVersion(paragraphId: "pppp", replacedText: "One B1.", replaced: u(2),
                            replacedBy: u(3), replacingText: "One A3.")
        ])
        XCTAssertEqual(Deriver.derive(ops: ops).paragraphs, ["pppp": "One A3."])
    }

    /// An accept typed on the replacing version advances the record too.
    func test_aToldAcceptOnTheReplacingVersionAdvancesTheRecord() {
        let ops = collision() + [line(4, .claudeAccept, device: "mac-b", changes: [("pppp", "One B.", "One B, accepted.")])]
        assertEveryOrder(ops, [
            ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                            replacedBy: u(3), replacingText: "One B, accepted.")
        ])
    }

    /// A change the writer had not seen comes between: the record stays on
    /// the version it last followed, and the later typing does not move it.
    func test_anUnseenChangeInBetweenStopsTheAdvance() {
        let ops = collision() + [line(4, device: "mac-b", changes: [("pppp", "One B.", "One B2.")]),
                                 line(5, device: "mac-c", changes: [("pppp", "One B.", "One C.")]),
                                 line(6, device: "mac-c", changes: [("pppp", "One C.", "One C2.")])]
        let s = Deriver.derive(ops: ops)
        XCTAssertEqual(s.paragraphs, ["pppp": "One C2."])
        XCTAssertEqual(s.replaced, [
            ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                            replacedBy: u(3), replacingText: "One B2."),
            ReplacedVersion(paragraphId: "pppp", replacedText: "One B2.", replaced: u(4),
                            replacedBy: u(5), replacingText: "One C2.")
        ])
        assertEveryOrder(ops, s.replaced)
    }

    /// Lines that cannot say what they saw, and the writer's explicit acts,
    /// do not advance it: an untold edit, a restore, a revert.
    func test_untoldAndRestoreAndRevertLinesDoNotAdvance() {
        let cases: [Op] = [
            line(4, device: "phone", changes: [("pppp", "One B.", "One B, phone.")], rule: nil),
            line(4, .checkpointRestore, changes: [("pppp", "One B.", "One B, restored.")]),
            line(4, .claudeAcceptRevert, changes: [("pppp", "One B.", "One B, reverted.")]),
        ]
        for c in cases {
            assertEveryOrder(collision() + [c], [collisionRecord])
        }
    }

    /// Use The Other over an advanced record, and its ⌘Z: the record does not
    /// follow the replaced words back (they are its own), and returns with the
    /// version it last followed.
    func test_useTheOtherAndItsUndoOverAnAdvancedRecord() {
        let advanced = collision() + [line(4, device: "mac-b", changes: [("pppp", "One B.", "One B2.")])]
        let record = ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                                     replacedBy: u(3), replacingText: "One B2.")
        let used = advanced + [line(5, changes: [("pppp", "One B2.", "One A.")])]
        assertEveryOrder(used, [])
        assertEveryOrder(used + [line(6, changes: [("pppp", "One A.", "One B2.")])], [record])
        // R6 still: the chosen words edited on leave nothing.
        assertEveryOrder(used + [line(6, changes: [("pppp", "One A.", "One A, revised.")])], [])
    }

    /// Task A fix round 1 (M2): R6's exception compares with the version the
    /// record last followed. After B typed on to "One B2.", the replaced words
    /// typed back by hand and then the collision's own "One B." typed over
    /// them is an ordinary later edit: the record goes. "One B2." (what Use
    /// The Other's ⌘Z writes) keeps it.
    func test_R6_theExceptionComparesWithTheVersionLastFollowed() {
        let advanced = collision() + [line(4, device: "mac-b", changes: [("pppp", "One B.", "One B2.")]),
                                      line(5, changes: [("pppp", "One B2.", "One A.")])]
        assertEveryOrder(advanced + [line(6, changes: [("pppp", "One A.", "One B.")])], [])
        assertEveryOrder(advanced + [line(6, changes: [("pppp", "One A.", "One B2.")])], [
            ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                            replacedBy: u(3), replacingText: "One B2.")
        ])
    }

    func test_recordsSortByReplacingOpThenParagraph() {
        let ops = [line(1, .bootstrap, changes: [("pppp", nil, "One."), ("qqqq", nil, "Two.")],
                        seq: ["pppp", "qqqq"], created: ["pppp", "qqqq"]),
                   line(2, changes: [("qqqq", "Two.", "Two A."), ("pppp", "One.", "One A.")]),
                   line(3, device: "mac-b", changes: [("qqqq", "Two.", "Two B."), ("pppp", "One.", "One B.")])]
        for derive in both {
            XCTAssertEqual(derive(ops).replaced.map(\.paragraphId), ["pppp", "qqqq"])
        }
    }

    // MARK: - A restatement changes no words (recorded, not guessed, plan 1)

    /// The revert across a merge (test_doorActs seeds 11002, 11007): B typed
    /// "Two. [b]"; A merged it and reverted to "Two." (a restore line); B,
    /// not having the revert, moved or returned the paragraph, so its line
    /// restates the words it last saw ("Two. [b]" to "Two. [b]") beside a
    /// `restored` mark. A restatement changes no words: over words its writer
    /// had not seen it is not applied and records nothing, as the typed case
    /// already comes out (R7). The mark still brings the paragraph back.
    private func revertThenRestated(_ kind: OpKind = .checkpointRestore, throughARemoval: Bool = false,
                                    restRule: Int? = Op.toldOrderRule) -> [Op] {
        var ops = [line(1, .bootstrap, changes: [("pppp", nil, "Two.")], seq: ["pppp"], created: ["pppp"]),
                   line(2, device: "mac-b", changes: [("pppp", "Two.", "Two. [b]")]),
                   line(3, kind, changes: [("pppp", "Two. [b]", "Two.")], seq: ["pppp"])]
        if throughARemoval { ops.append(line(4, device: "mac-b", seq: [], removed: [("pppp", 2)])) }
        ops.append(line(5, device: "mac-b", changes: [("pppp", "Two. [b]", "Two. [b]")], seq: ["pppp"],
                        restored: ["pppp"], rule: restRule))
        return ops
    }

    func test_aRestatementOverAnUnseenRestoreLeavesTheRestoresWords() {
        for removal in [false, true] {
            let ops = revertThenRestated(throughARemoval: removal)
            assertEveryOrder(ops, [])
            for derive in both {
                let s = derive(ops)
                XCTAssertEqual(s.paragraphs, ["pppp": "Two."], "removal \(removal): the restore's words stand")
                XCTAssertEqual(s.sequence, ["pppp"], "removal \(removal): the paragraph is back")
                XCTAssertEqual(s.latestChange, ["pppp": u(3)], "removal \(removal): the restatement changed nothing")
            }
        }
    }

    /// Words an older build wrote (an untold line) or an Accept's revert
    /// put there are no less unseen: the restatement leaves them too.
    func test_aRestatementOverAnyUnseenWordsLeavesThem() {
        for kind in [OpKind.claudeAcceptRevert, .typingBurst] {
            var ops = revertThenRestated(kind)
            if kind == .typingBurst {
                ops[2] = line(3, changes: [("pppp", "Two. [b]", "Two.")], seq: ["pppp"], rule: 2)
            }
            assertEveryOrder(ops, [])
            for derive in both { XCTAssertEqual(derive(ops).paragraphs, ["pppp": "Two."], "\(kind)") }
        }
    }

    /// A move by the Mac whose version a collision replaced, made before it
    /// heard of the collision, leaves the collision as it stood: the later
    /// edit on the page, the other version in its note.
    func test_aRestatementDoesNotTurnACollisionOver() {
        let ops = collision() + [line(4, changes: [("pppp", "One A.", "One A.")], seq: ["pppp"],
                                      restored: ["pppp"])]
        assertEveryOrder(ops, [
            ReplacedVersion(paragraphId: "pppp", replacedText: "One A.", replaced: u(2),
                            replacedBy: u(3), replacingText: "One B.")
        ])
        for derive in both { XCTAssertEqual(derive(ops).paragraphs, ["pppp": "One B."]) }
    }

    /// Controls: a restatement whose writer had the standing words changes
    /// nothing either way; one on an old line is not judged and is applied
    /// as always.
    func test_aRestatementThatSawTheWordsOrAnOldOneIsAsBefore() {
        let saw = [line(1, .bootstrap, changes: [("pppp", nil, "Two.")], seq: ["pppp"], created: ["pppp"]),
                   line(2, device: "mac-b", changes: [("pppp", "Two.", "Two.")], seq: ["pppp"], restored: ["pppp"])]
        assertEveryOrder(saw, [])
        let old = revertThenRestated(restRule: 2)
        for derive in both {
            XCTAssertEqual(derive(saw).paragraphs, ["pppp": "Two."])
            XCTAssertEqual(derive(old).paragraphs, ["pppp": "Two. [b]"], "an untold line cannot say what it saw")
            XCTAssertEqual(derive(old).replaced, [])
        }
    }

    // MARK: - A restatement: the reviewer's missing cases (M3, M4)

    /// M3: the standing text another device emptied unseen (an Accept's
    /// revert, or an older build's line). Held off, the paragraph keeps
    /// what that line left, the emptied text, and nothing is recorded: the
    /// move or return does not bring the old words back. (The emptying line
    /// writes no removal, so the paragraph stays in the order with no words,
    /// as it stood on the emptying Mac before the move.)
    func test_aRestatementOverAnEmptiedParagraphLeavesItEmptied() {
        for (kind, rule) in [(OpKind.claudeAcceptRevert, Op.toldOrderRule), (.typingBurst, 2)] {
            let emptied = [line(1, .bootstrap, changes: [("pppp", nil, "Two.")], seq: ["pppp"], created: ["pppp"]),
                           line(2, device: "mac-b", changes: [("pppp", "Two.", "Two. [b]")]),
                           line(3, kind, changes: [("pppp", "Two. [b]", "")], seq: ["pppp"], rule: rule)]
            let ops = emptied + [line(5, device: "mac-b", changes: [("pppp", "Two. [b]", "Two. [b]")],
                                      seq: ["pppp"], restored: ["pppp"])]
            assertEveryOrder(ops, [])
            for derive in both {
                XCTAssertEqual(derive(ops).paragraphs, ["pppp": ""], "\(kind): the old words are not brought back")
                XCTAssertEqual(derive(ops).paragraphs, derive(emptied).paragraphs, "\(kind): as the emptying left it")
                XCTAssertEqual(derive(ops).sequence, derive(emptied).sequence, "\(kind)")
            }
        }
    }

    /// M1: an anchor-only splice (its visible words unchanged) over words
    /// its writer had not seen is held off: the anchor does not land, and no
    /// word moves.
    func test_anAnchorOnlySpliceOverUnseenWordsIsHeldOff() {
        var ops = revertThenRestated()
        ops[3] = line(5, device: "mac-b", changes: [("pppp", "Two. [b]", "Two. [b]<!--t-abcdef-->")])
        XCTAssertEqual(Deriver.visibleText("Two. [b]<!--t-abcdef-->"), "Two. [b]", "premise: a visible-only change")
        assertEveryOrder(ops, [])
        for derive in both { XCTAssertEqual(derive(ops).paragraphs, ["pppp": "Two."]) }
    }

    /// M4: a device holding A's restore and B's restatement but not yet B's
    /// typing reads "Two.", as every device holding all of it does.
    func test_aDeviceHoldingPartOfTheHistoryReadsTheSamePage() {
        let all = revertThenRestated()
        let part = all.filter { $0.opId != u(2) }
        for derive in both {
            XCTAssertEqual(derive(part).paragraphs, ["pppp": "Two."], "without B's typing")
            XCTAssertEqual(derive(part).replaced, [])
            XCTAssertEqual(derive(all).paragraphs, derive(part).paragraphs, "the rest arrives")
        }
    }

    // MARK: - A restore over words its writer had not seen tells (the lead's ruling, I2)

    /// B typed "Two. [b]"; A merged it; B typed " [c]", which A has not got;
    /// A reverts Two to the checkpoint's "Two." (a restore line, its `prior`
    /// what A saw). The revert stands (RULING-74), and " [c]" waits in a
    /// replaced-version note (RULING-69, -70), as under a Reopen & Revert.
    private func restoreOverUnseenTyping(_ restorePrior: String = "Two. [b]", rule: Int? = Op.toldOrderRule) -> [Op] {
        [line(1, .bootstrap, changes: [("pppp", nil, "Two.")], seq: ["pppp"], created: ["pppp"]),
         line(2, device: "mac-b", changes: [("pppp", "Two.", "Two. [b]")]),
         line(3, device: "mac-b", changes: [("pppp", "Two. [b]", "Two. [b] [c]")]),
         line(4, .checkpointRestore, changes: [("pppp", restorePrior, "Two.")], seq: ["pppp"], rule: rule)]
    }

    func test_aRestoreOverUnseenTypingStandsAndRecordsIt() {
        let ops = restoreOverUnseenTyping()
        assertEveryOrder(ops, [
            ReplacedVersion(paragraphId: "pppp", replacedText: "Two. [b] [c]", replaced: u(3),
                            replacedBy: u(4), replacingText: "Two.")
        ])
        for derive in both { XCTAssertEqual(derive(ops).paragraphs, ["pppp": "Two."], "the revert stands") }
    }

    /// The control: a revert over the words its Mac saw tells nothing.
    func test_aRestoreOverSeenWordsRecordsNothing() {
        let ops = restoreOverUnseenTyping("Two. [b] [c]")
        assertEveryOrder(ops, [])
        for derive in both { XCTAssertEqual(derive(ops).paragraphs, ["pppp": "Two."]) }
    }

    /// An older build's restore line cannot say what it saw: as before.
    func test_aRestoreBelowTheToldRuleRecordsNothing() {
        let ops = restoreOverUnseenTyping(rule: 2)
        for derive in both {
            XCTAssertEqual(derive(ops).replaced, [])
            XCTAssertEqual(derive(ops).paragraphs, ["pppp": "Two."])
        }
    }

    /// Use The Other on that note types " [c]"'s version back over the
    /// revert, having seen it: the note goes (R5) and nothing loops.
    func test_useTheOtherOverARestoresNoteEndsIt() {
        let ops = restoreOverUnseenTyping() + [line(6, changes: [("pppp", "Two.", "Two. [b] [c]")])]
        assertEveryOrder(ops, [])
        for derive in both { XCTAssertEqual(derive(ops).paragraphs, ["pppp": "Two. [b] [c]"]) }
    }

    /// The restore brings back a paragraph A had deleted, which B typed in
    /// unseen (RULING-68 kept it, with B's words). The line's `prior` is
    /// the words A last saw (its deletion's witness): the revert stands and
    /// B's words wait in a note.
    func test_aRestoreBringingBackAParagraphTypedInUnseenRecordsIt() {
        let ops = [line(1, .bootstrap, changes: [("pppp", nil, "Two.")], seq: ["pppp"], created: ["pppp"]),
                   line(2, seq: [], removed: [("pppp", 1)]),
                   line(3, device: "mac-b", changes: [("pppp", "Two.", "Two. [c]")]),
                   line(4, .checkpointRestore, changes: [("pppp", "Two.", "Two.")], seq: ["pppp"],
                        restored: ["pppp"])]
        assertEveryOrder(ops, [
            ReplacedVersion(paragraphId: "pppp", replacedText: "Two. [c]", replaced: u(3),
                            replacedBy: u(4), replacingText: "Two.")
        ])
        for derive in both {
            XCTAssertEqual(derive(ops).paragraphs, ["pppp": "Two."])
            XCTAssertEqual(derive(ops).sequence, ["pppp"])
        }
    }

    /// The unseen change is B's deletion: of a paragraph the revert
    /// rewrites (the removal saw other words, so Two comes back with the
    /// revert's), or of one it brings back (the mark is newer than both
    /// removals). No words were replaced unseen: nothing is recorded.
    func test_aRestoreOverAnUnseenDeletionRecordsNothing() {
        let rewrites = [line(1, .bootstrap, changes: [("pppp", nil, "Two.")], seq: ["pppp"], created: ["pppp"]),
                        line(2, device: "mac-b", changes: [("pppp", "Two.", "Two. [b]")]),
                        line(3, device: "mac-b", seq: [], removed: [("pppp", 2)]),
                        line(4, .checkpointRestore, changes: [("pppp", "Two. [b]", "Two.")], seq: ["pppp"])]
        let bringsBack = [line(1, .bootstrap, changes: [("pppp", nil, "Two.")], seq: ["pppp"], created: ["pppp"]),
                          line(2, seq: [], removed: [("pppp", 1)]),
                          line(3, device: "mac-b", seq: [], removed: [("pppp", 1)]),
                          line(4, .checkpointRestore, changes: [("pppp", "Two.", "Two.")], seq: ["pppp"],
                               restored: ["pppp"])]
        for ops in [rewrites, bringsBack] {
            assertEveryOrder(ops, [])
            for derive in both {
                XCTAssertEqual(derive(ops).paragraphs, ["pppp": "Two."])
                XCTAssertEqual(derive(ops).sequence, ["pppp"])
            }
        }
    }
}
