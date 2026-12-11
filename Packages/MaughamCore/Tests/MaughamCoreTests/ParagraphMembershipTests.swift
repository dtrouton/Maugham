import XCTest
@testable import MaughamCore

/// Step 2 of issue #162: a paragraph leaves only when someone deletes it.
/// Spec docs/superpowers/specs/2026-12-03-paragraph-order-step2-design.md,
/// "The rule" (rules 2, 2a, 4) and "Old lines". `LegacyDeriver` is the frozen
/// pre-step-2 deriver, the oracle for logs that hold no step-2 line.
final class ParagraphMembershipTests: XCTestCase {

    // MARK: - Builders

    /// A ULID-shaped op id; `n` fixes the fold order.
    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String)] = [], seq: [String]? = nil,
        removed: [(String, Int)]? = nil, created: [String]? = nil,
        restored: [String]? = nil, step2: Bool = true
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: nil, next: $0.1) },
           sequence: seq,
           removed: removed.map { $0.map { Op.Removal(paragraphId: $0.0, witness: u($0.1)) } },
           orderRule: step2 ? Op.currentOrderRule : nil,
           created: created, restored: restored)
    }

    private func old(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String)] = [], seq: [String]? = nil
    ) -> Op {
        line(n, kind, device: device, changes: changes, seq: seq, step2: false)
    }

    /// A step-2 bootstrap minting `aaaa` and `bbbb`.
    private func step2Bootstrap() -> Op {
        line(1, .bootstrap, changes: [("aaaa", "Alpha."), ("bbbb", "Bravo.")],
             seq: ["aaaa", "bbbb"], created: ["aaaa", "bbbb"])
    }

    private func render(_ s: Deriver.DerivedState) -> [String] {
        s.sequence.map { s.paragraphs[$0] ?? "<missing \($0)>" }
    }

    // MARK: - A log with no step-2 line derives exactly as today

    func test_anAllOldLogDerivesExactlyAsToday() {
        var logs: [[Op]] = []

        // The shapes Core's existing deriver tests build.
        let bootstrap = old(1, .bootstrap, changes: [("aaaa", "Alpha."), ("bbbb", "Bravo.")],
                            seq: ["aaaa", "bbbb"])
        let typing = old(2, changes: [("aaaa", "Alpha edited."), ("cccc", "Charlie.")],
                         seq: ["aaaa", "bbbb", "cccc"])
        let reMint = old(3, .bootstrap, changes: [("wwww", "Alpha edited."), ("xxxx", "Bravo."),
                                                  ("yyyy", "Charlie.")], seq: ["wwww", "xxxx", "yyyy"])
        logs.append([bootstrap])
        logs.append([bootstrap, typing])
        logs.append([bootstrap, typing, reMint])
        logs.append([bootstrap, old(2, .bootstrap, changes: [("wwww", "Alpha."), ("xxxx", "Bravo.")],
                                    seq: ["wwww", "xxxx"]),
                     old(3, changes: [("wwww", "Alpha, revised on B.")], seq: ["wwww", "xxxx"])])
        // Junk empty bootstrap, then sequence-less bursts (synthesis).
        logs.append([old(1, .bootstrap, seq: []), old(2, changes: [("aaaa", "Alpha.")]),
                     old(3, changes: [("bbbb", "Beta.")]), old(4, changes: [("cccc", "Gamma.")])])
        logs.append([old(1, changes: [("aaaa", "Alpha.")]), old(2, changes: [("bbbb", "Beta.")])])
        logs.append([])
        // Annotation lines carry a change that must not touch the text.
        logs.append([bootstrap, old(2, .claudeComment, changes: [("aaaa", "")]),
                     old(3, .claudeSuggestion, changes: [("bbbb", "Proposed.")]),
                     old(4, .claudeAccept, changes: [("bbbb", "Accepted.")])])

        // Step-1 shapes (task-1c-review.md, JOB 1), written as old lines.
        // Start Alpha | Beta | Gamma b; B adds PEER NEW; A types Alpha typed.
        let start = old(1, .bootstrap, changes: [("aaaa", "Alpha"), ("bbbb", "Beta"), ("cccc", "Gamma b")],
                        seq: ["aaaa", "bbbb", "cccc"])
        let peerNew = old(2, device: "mac-b", changes: [("dddd", "PEER NEW")],
                          seq: ["aaaa", "bbbb", "cccc", "dddd"])
        let aFirstAfter = old(3, changes: [("aaaa", "Alpha typed")], seq: ["aaaa", "bbbb", "cccc"])
        let aFirstBefore = old(2, changes: [("aaaa", "Alpha typed")], seq: ["aaaa", "bbbb", "cccc"])
        let peerNewLater = old(3, device: "mac-b", changes: [("dddd", "PEER NEW")],
                               seq: ["aaaa", "bbbb", "cccc", "dddd"])
        let aTextOnly = old(4, changes: [("aaaa", "Alpha typed more")])
        logs.append([start, peerNew, aFirstAfter])                  // first burst after: lost
        logs.append([start, aFirstBefore, peerNewLater])            // first burst before: kept
        logs.append([start, peerNew, aTextOnly])                    // later text-only: kept
        logs.append([start, peerNew, old(5, changes: [("aaaa", "A"), ("eeee", "Return")],
                                         seq: ["aaaa", "eeee", "bbbb", "cccc"])])
        // Peer deletion + A's first burst brings it back.
        logs.append([start, old(2, device: "mac-b", changes: [("bbbb", "")], seq: ["aaaa", "cccc"]),
                     aFirstAfter])
        // Peer split + A's first burst loses the split's tail.
        logs.append([start, old(2, device: "mac-b", changes: [("cccc", "Gamma"), ("ffff", "b")],
                                seq: ["aaaa", "bbbb", "cccc", "ffff"]), aFirstAfter])
        // Peer reorder + first burst: undone.
        logs.append([start, old(2, device: "mac-b", seq: ["cccc", "bbbb", "aaaa"]), aFirstAfter])
        // A duplicated opId with divergent content (canonical tie-break).
        logs.append([start, old(2, changes: [("aaaa", "X")], seq: ["aaaa"]),
                     old(2, changes: [("aaaa", "Y")], seq: ["bbbb", "aaaa"])])
        // Task anchors in text.
        logs.append([start, old(2, changes: [("aaaa", "Alpha <!--t-abcdef-->")])])

        // A seeded random mix of 200 old-line logs.
        var rng = MembershipRNG(seed: 0x5eed_0162)
        for _ in 0..<200 { logs.append(randomOldLog(&rng)) }

        for (i, log) in logs.enumerated() {
            let want = LegacyDeriver.derive(ops: log)
            let got = Deriver.derive(ops: log)
            XCTAssertEqual(got.paragraphs, want.paragraphs, "derive paragraphs, log \(i)")
            XCTAssertEqual(got.sequence, want.sequence, "derive sequence, log \(i)")
            let wantF = LegacyDeriver.deriveWithSequenceFallback(ops: log)
            let gotF = Deriver.deriveWithSequenceFallback(ops: log)
            XCTAssertEqual(gotF.paragraphs, wantF.paragraphs, "fallback paragraphs, log \(i)")
            XCTAssertEqual(gotF.sequence, wantF.sequence, "fallback sequence, log \(i)")
        }
    }

    private func randomOldLog(_ rng: inout MembershipRNG) -> [Op] {
        let ids = ["aaaa", "bbbb", "cccc", "dddd", "eeee", "ffff", "gggg", "hhhh"]
        let kinds: [OpKind] = [.typingBurst, .typingBurst, .typingBurst, .bootstrap, .externalEdit,
                               .checkpointRestore, .claudeAccept, .claudeComment, .checkpoint,
                               .claudeAcceptRevert, .claudeReject]
        let texts = ["Alpha.", "Bravo.", "", "Charlie <!--t-abcdef-->", "  Delta  ", "Echo.\nFoxtrot."]
        let count = Int.random(in: 0...12, using: &rng)
        return (0..<count).map { _ in
            let n = Int.random(in: 1...15, using: &rng)   // collisions on purpose
            let kind = kinds.randomElement(using: &rng)!
            let changes = (0..<Int.random(in: 0...3, using: &rng)).map { _ in
                (ids.randomElement(using: &rng)!, texts.randomElement(using: &rng)!)
            }
            let seq: [String]?
            switch Int.random(in: 0...3, using: &rng) {
            case 0: seq = nil
            case 1: seq = []
            default: seq = Array(ids.shuffled(using: &rng).prefix(Int.random(in: 1...6, using: &rng)))
            }
            return old(n, kind, device: Bool.random(using: &rng) ? "mac-a" : "mac-b",
                       changes: changes, seq: seq)
        }
    }

    // MARK: - Step-2 order

    func test_aStep2OrderThatOmitsAPeersParagraphKeepsIt() {
        // B inserts dddd after aaaa; A, unaware, types in bbbb with an older order.
        let ops = [step2Bootstrap(),
                   line(2, device: "mac-b", changes: [("dddd", "Delta.")],
                        seq: ["aaaa", "dddd", "bbbb"], created: ["dddd"]),
                   line(3, changes: [("bbbb", "Bravo, typed on A.")], seq: ["aaaa", "bbbb"])]
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "dddd", "bbbb"])
            XCTAssertEqual(render(s), ["Alpha.", "Delta.", "Bravo, typed on A."])
        }
    }

    // MARK: - Rule 4 placement

    /// "Applied repeatedly": y's predecessor in the newest line naming it is
    /// x, and x's is aaaa; neither is named by the newest line. y appears
    /// first, so placing it places x first.
    func test_placementIsAppliedRepeatedlyThroughOlderLines() {
        let ops = [step2Bootstrap(),
                   line(2, device: "mac-b", changes: [("yyyy", "Yankee.")], seq: ["aaaa", "yyyy", "bbbb"],
                        created: ["yyyy"]),
                   line(3, device: "mac-b", changes: [("xxxx", "X-ray.")], seq: ["aaaa", "xxxx", "yyyy", "bbbb"],
                        created: ["xxxx"]),
                   line(4, seq: ["bbbb", "aaaa"])]
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            XCTAssertEqual(derive(ops).sequence, ["bbbb", "aaaa", "xxxx", "yyyy"])
        }
    }

    /// The safety net's question (`departedOrOutOfPlay`, plan 5 Task 7): a
    /// paragraph whose creation is not among the handed lines departed
    /// (rule 2a); a removed one and a member are not named; an all-old log
    /// answers nothing.
    func test_departedOrOutOfPlayNamesNeitherARemovalNorAMember() {
        let removed = [step2Bootstrap(), line(2, seq: ["aaaa"], removed: [("bbbb", 1)])]
        XCTAssertEqual(Deriver.departedOrOutOfPlay(ops: removed), [])
        let departed = [step2Bootstrap(),
                        line(3, device: "mac-b", changes: [("xxxx", "X-ray.")], seq: ["aaaa", "xxxx", "bbbb"])]
        XCTAssertEqual(Deriver.departedOrOutOfPlay(ops: departed), ["xxxx"])
        XCTAssertEqual(Deriver.departedOrOutOfPlay(ops: [
            old(1, .bootstrap, changes: [("aaaa", "Alpha."), ("bbbb", "Bravo.")], seq: ["aaaa", "bbbb"]),
            old(2, seq: ["aaaa"])]), [])
    }

    /// x's predecessor in the line naming it (bbbb) was removed since: it is
    /// skipped, and x goes after the member before it.
    func test_aPredecessorThatIsNotAMemberIsSkipped() {
        let ops = [line(1, .bootstrap, changes: [("aaaa", "Alpha."), ("bbbb", "Bravo."), ("cccc", "Charlie.")],
                        seq: ["aaaa", "bbbb", "cccc"], created: ["aaaa", "bbbb", "cccc"]),
                   line(2, device: "mac-b", changes: [("xxxx", "X-ray.")], seq: ["aaaa", "bbbb", "xxxx", "cccc"],
                        created: ["xxxx"]),
                   line(3, seq: ["cccc", "aaaa"], removed: [("bbbb", 1)])]
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            XCTAssertEqual(derive(ops).sequence, ["cccc", "aaaa", "xxxx"])
        }
    }

    func test_aMemberWithNoPredecessorGoesFirst() {
        let ops = [step2Bootstrap(),
                   line(2, device: "mac-b", changes: [("xxxx", "X-ray.")], seq: ["xxxx", "aaaa", "bbbb"],
                        created: ["xxxx"]),
                   line(3, seq: ["bbbb", "aaaa"])]
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            XCTAssertEqual(derive(ops).sequence, ["xxxx", "bbbb", "aaaa"])
        }
    }

    /// No predecessor cycle can form: a predecessor is either named by the
    /// same line further left or only by a strictly newer line, so the walk
    /// ends. The nearest shape, older lines that disagree about x and y and
    /// name them twice over, still places each once, deterministically.
    func test_disagreeingOlderLinesPlaceEachMemberOnce() {
        let ops = [step2Bootstrap(),
                   line(2, device: "mac-b", changes: [("xxxx", "X-ray."), ("yyyy", "Yankee.")],
                        seq: ["aaaa", "xxxx", "yyyy", "xxxx", "bbbb"], created: ["xxxx", "yyyy"]),
                   line(3, device: "mac-c", seq: ["aaaa", "yyyy", "xxxx", "yyyy", "bbbb"]),
                   line(4, seq: ["bbbb", "aaaa"])]
        var rng = MembershipRNG(seed: 0x0162_0004)
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["bbbb", "aaaa", "yyyy", "xxxx"])
            for _ in 0..<10 { XCTAssertEqual(derive(ops.shuffled(using: &rng)), s) }
        }
    }

    /// Two members the newest line omits, each anchored after aaaa by a
    /// different line: the one placed later sits nearer aaaa, whatever order
    /// the lines are handed in.
    func test_twoMembersAnchoredToOnePredecessorAreDeterministic() {
        let ops = [step2Bootstrap(),
                   line(2, device: "mac-b", changes: [("xxxx", "X-ray.")], seq: ["aaaa", "xxxx", "bbbb"],
                        created: ["xxxx"]),
                   line(3, device: "mac-c", changes: [("yyyy", "Yankee.")], seq: ["aaaa", "yyyy", "bbbb"],
                        created: ["yyyy"]),
                   line(4, seq: ["bbbb", "aaaa"])]
        var rng = MembershipRNG(seed: 0x0162_0005)
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["bbbb", "aaaa", "yyyy", "xxxx"])
            for _ in 0..<20 { XCTAssertEqual(derive(ops.shuffled(using: &rng)).sequence, s.sequence) }
        }
    }

    // MARK: - latestChange on an all-old log

    /// Each shown id's latestChange is the newest manuscript change that
    /// altered its visible text (the first change counts).
    func test_latestChangeOnAnAllOldLogIsTheNewestVisibleChange() {
        var rng = MembershipRNG(seed: 0x0162_1a7e)
        var logs = (0..<200).map { _ in randomOldLog(&rng) }
        logs.append([old(1, .bootstrap, changes: [("aaaa", "Alpha.")], seq: ["aaaa"]),
                     old(2, changes: [("aaaa", "Alpha. <!--t-abcdef-->")]),
                     old(3, changes: [("aaaa", "  Alpha.  ")]),
                     old(4, .claudeComment, changes: [("aaaa", "")])])
        for (i, log) in logs.enumerated() {
            var want: [String: String] = [:], seen: [String: String] = [:]
            for op in log.sorted(by: LegacyDeriver.opOrder) where Deriver.appliesToManuscript(op.kind) {
                for c in op.changes {
                    let v = Deriver.visibleText(c.next)
                    if want[c.paragraphId] == nil || seen[c.paragraphId] != v {
                        want[c.paragraphId] = op.opId
                        seen[c.paragraphId] = v
                    }
                }
            }
            for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
                let s = derive(log)
                let shown = Set(s.sequence)
                XCTAssertEqual(s.latestChange, want.filter { shown.contains($0.key) }, "log \(i)")
            }
        }
        XCTAssertEqual(Deriver.derive(ops: logs.last!).latestChange, ["aaaa": u(1)])
    }

    // MARK: - Removals

    func test_aWitnessedRemovalTakesTheParagraph() {
        let ops = [step2Bootstrap(),
                   line(2, seq: ["aaaa"], removed: [("bbbb", 1)])]
        let s = Deriver.derive(ops: ops)
        XCTAssertEqual(s.sequence, ["aaaa"])
        XCTAssertNil(s.paragraphs["bbbb"])
        XCTAssertNil(s.latestChange["bbbb"])
    }

    /// RULING-68: the deleter's witness is W; a later change adds words it never saw.
    func test_typingTheDeleterNeverSawBringsItBack() {
        let ops = [step2Bootstrap(),
                   line(2, device: "mac-b", changes: [("bbbb", "Bravo, and more.")]),
                   line(3, seq: ["aaaa"], removed: [("bbbb", 1)])]
        let s = Deriver.derive(ops: ops)
        XCTAssertEqual(s.sequence, ["aaaa", "bbbb"])
        XCTAssertEqual(s.paragraphs["bbbb"], "Bravo, and more.")
        XCTAssertEqual(s.latestChange["bbbb"], u(2))
        XCTAssertEqual(s.latestChange["aaaa"], u(1))
    }

    func test_aWriteThatAddsNoVisibleTextDoesNotBringItBack() {
        // u(3) differs from the witness only by a task anchor (and whitespace).
        let ops = [step2Bootstrap(),
                   line(2, seq: ["aaaa"], removed: [("bbbb", 1)]),
                   line(3, device: "mac-b", changes: [("bbbb", "Bravo. <!--t-abcdef-->\n")])]
        let s = Deriver.derive(ops: ops)
        XCTAssertEqual(s.sequence, ["aaaa"])
        XCTAssertNil(s.paragraphs["bbbb"])

        // On a member, a change with no visible text doesn't advance latestChange.
        let kept = Deriver.derive(ops: [step2Bootstrap(),
                                        line(2, changes: [("aaaa", "Alpha. <!--t-abcdef-->")])])
        XCTAssertEqual(kept.paragraphs["aaaa"], "Alpha. <!--t-abcdef-->")
        XCTAssertEqual(kept.latestChange["aaaa"], u(1))
        XCTAssertEqual(Deriver.visibleText("Alpha. <!--t-abcdef-->"), "Alpha.")
    }

    func test_aStaleStep2OrderNamingARemovedParagraphDoesNotBringItBack() {
        let ops = [step2Bootstrap(),
                   line(2, seq: ["aaaa"], removed: [("bbbb", 1)]),
                   line(3, device: "mac-b", changes: [("aaaa", "Alpha, on B.")], seq: ["aaaa", "bbbb"])]
        let s = Deriver.derive(ops: ops)
        XCTAssertEqual(s.sequence, ["aaaa"])
        XCTAssertNil(s.paragraphs["bbbb"])
    }

    // MARK: - Rule 3: restoring is explicit

    /// Undo of a delete writes the same words back, marked `restored`, on a
    /// line newer than the removal: the paragraph is a member again.
    func test_undoOfADeleteWithIdenticalTextBringsItBack() {
        let ops = [step2Bootstrap(),
                   line(2, seq: ["aaaa"], removed: [("bbbb", 1)]),
                   line(3, changes: [("bbbb", "Bravo.")], seq: ["aaaa", "bbbb"], restored: ["bbbb"])]
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb"])
            XCTAssertEqual(s.paragraphs["bbbb"], "Bravo.")
        }
    }

    /// The same change without `restored` (a merge's rebase re-stating text it
    /// already held) does not bring it back.
    func test_aRebaseRestatingTheSameTextDoesNotBringItBack() {
        let ops = [step2Bootstrap(),
                   line(2, seq: ["aaaa"], removed: [("bbbb", 1)]),
                   line(3, changes: [("bbbb", "Bravo.")], seq: ["aaaa", "bbbb"])]
        let s = Deriver.derive(ops: ops)
        XCTAssertEqual(s.sequence, ["aaaa"])
        XCTAssertNil(s.paragraphs["bbbb"])
    }

    func test_aRemovalNewerThanARestoreCoversAgain() {
        let ops = [step2Bootstrap(),
                   line(2, seq: ["aaaa"], removed: [("bbbb", 1)]),
                   line(3, changes: [("bbbb", "Bravo.")], seq: ["aaaa", "bbbb"], restored: ["bbbb"]),
                   line(4, seq: ["aaaa"], removed: [("bbbb", 3)])]
        let s = Deriver.derive(ops: ops)
        XCTAssertEqual(s.sequence, ["aaaa"])
        XCTAssertNil(s.paragraphs["bbbb"])
        // Restore again, newer still: back.
        let again = Deriver.derive(ops: ops + [line(5, changes: [("bbbb", "Bravo.")], restored: ["bbbb"])])
        XCTAssertEqual(again.sequence, ["aaaa", "bbbb"])
    }

    // MARK: - Rule 2a: creation must be trusted

    /// The marked creating line is not handed to derive (its signer departed);
    /// a trusted step-2 typing line for that id is.
    func test_aMarkedCreationNotHandedLeavesThoughTypedIn() {
        let creating = line(2, device: "mac-b", changes: [("cccc", "Charlie.")],
                            seq: ["aaaa", "bbbb", "cccc"], created: ["cccc"])
        let typed = line(3, changes: [("cccc", "Charlie, typed on A.")])
        XCTAssertEqual(Deriver.derive(ops: [step2Bootstrap(), creating, typed]).sequence,
                       ["aaaa", "bbbb", "cccc"], "premise: handed, it is a member")
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            let s = derive([step2Bootstrap(), typed])
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb"])
            XCTAssertNil(s.paragraphs["cccc"])
        }
    }

    /// The old line that first gave the id text is not handed; a trusted
    /// step-2 typing line for it is.
    func test_anOldCreationNotHandedLeavesThoughTypedIn() {
        let start = old(1, .bootstrap, changes: [("aaaa", "Alpha.")], seq: ["aaaa"])
        let creating = old(2, device: "mac-b", changes: [("cccc", "Charlie.")], seq: ["aaaa", "cccc"])
        let typed = line(3, changes: [("cccc", "Charlie, typed on A.")])
        XCTAssertEqual(Deriver.derive(ops: [start, creating, typed]).sequence,
                       ["aaaa", "cccc"], "premise: handed, it is a member")
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            let s = derive([start, typed])
            XCTAssertEqual(s.sequence, ["aaaa"])
            XCTAssertNil(s.paragraphs["cccc"])
        }
    }

    /// Documents the vanish risk Task 4's census guards: a writer that mints
    /// on a step-2 line without marking it makes the paragraph vanish.
    func test_anIdOnlyEverTypedOnStep2LinesAndNeverMarkedIsNotAMember() {
        let ops = [step2Bootstrap(),
                   line(2, changes: [("cccc", "Charlie.")], seq: ["aaaa", "bbbb", "cccc"]),
                   line(3, changes: [("cccc", "Charlie, more.")])]
        let s = Deriver.derive(ops: ops)
        XCTAssertEqual(s.sequence, ["aaaa", "bbbb"])
        XCTAssertNil(s.paragraphs["cccc"])
    }

    // MARK: - Deleting everything

    func test_deletingEveryParagraphLeavesNothing() {
        let ops = [step2Bootstrap(),
                   line(2, seq: [], removed: [("aaaa", 1), ("bbbb", 1)])]
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, [])
            XCTAssertEqual(s.paragraphs, [:])
            XCTAssertEqual(Materializer.materialize(paragraphs: s.paragraphs, sequence: s.sequence), "")
        }
    }

    /// Review Focus 4: the old empty-bootstrap junk guard still holds in a
    /// step-2 log. A junk `sequence: []` bootstrap must not reset membership
    /// as an old order line would.
    func test_theEmptyBootstrapJunkGuardHoldsInAStep2Log() {
        let ops = [old(1, changes: [("aaaa", "Alpha.")]),
                   old(2, .bootstrap, seq: []),
                   line(3, changes: [("bbbb", "Bravo.")], seq: ["bbbb"], created: ["bbbb"])]
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["bbbb", "aaaa"])
            XCTAssertEqual(render(s), ["Bravo.", "Alpha."])
        }
    }

    // MARK: - Mixed logs

    /// T-2: an old order omitted bbbb; a later step-2 text change to it is kept.
    func test_aStep2TextChangeAfterAnOldOrderThatOmittedItIsKept() {
        let ops = [old(1, .bootstrap, changes: [("aaaa", "Alpha."), ("bbbb", "Bravo.")],
                       seq: ["aaaa", "bbbb"]),
                   old(2, device: "mac-old", changes: [("aaaa", "Alpha, old Mac.")], seq: ["aaaa"]),
                   line(3, device: "mac-b", changes: [("bbbb", "Bravo, typed on B.")])]
        for derive in [Deriver.derive, Deriver.deriveWithSequenceFallback] {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb"])
            XCTAssertEqual(render(s), ["Alpha, old Mac.", "Bravo, typed on B."])
        }
        // Without the step-2 change, the old order's omission stands.
        XCTAssertEqual(Deriver.derive(ops: Array(ops.prefix(2)) + [line(3, changes: [("aaaa", "A.")])]).sequence,
                       ["aaaa"])
    }

    // MARK: - Determinism

    func test_theResultIsIndependentOfInputOrder() {
        let cases: [[Op]] = [
            [step2Bootstrap(),
             line(2, device: "mac-b", changes: [("dddd", "Delta.")], seq: ["aaaa", "dddd", "bbbb"], created: ["dddd"]),
             line(3, changes: [("bbbb", "Bravo, typed on A.")], seq: ["aaaa", "bbbb"])],
            [step2Bootstrap(), line(2, seq: ["aaaa"], removed: [("bbbb", 1)])],
            [step2Bootstrap(), line(2, device: "mac-b", changes: [("bbbb", "Bravo, and more.")]),
             line(3, seq: ["aaaa"], removed: [("bbbb", 1)])],
            [step2Bootstrap(), line(2, seq: ["aaaa"], removed: [("bbbb", 1)]),
             line(3, device: "mac-b", changes: [("bbbb", "Bravo. <!--t-abcdef-->\n")])],
            [step2Bootstrap(), line(2, seq: ["aaaa"], removed: [("bbbb", 1)]),
             line(3, device: "mac-b", changes: [("aaaa", "Alpha, on B.")], seq: ["aaaa", "bbbb"])],
            [step2Bootstrap(), line(3, changes: [("cccc", "Charlie, typed on A.")])],
            [step2Bootstrap(), line(2, seq: [], removed: [("aaaa", 1), ("bbbb", 1)])],
            [old(1, changes: [("aaaa", "Alpha.")]), old(2, .bootstrap, seq: []),
             line(3, changes: [("bbbb", "Bravo.")], seq: ["bbbb"], created: ["bbbb"])],
            [old(1, .bootstrap, changes: [("aaaa", "Alpha."), ("bbbb", "Bravo.")], seq: ["aaaa", "bbbb"]),
             old(2, device: "mac-old", changes: [("aaaa", "Alpha, old Mac.")], seq: ["aaaa"]),
             line(3, device: "mac-b", changes: [("bbbb", "Bravo, typed on B.")])],
            [step2Bootstrap(), line(2, seq: ["aaaa"], removed: [("bbbb", 1)]),
             line(3, changes: [("bbbb", "Bravo.")], seq: ["aaaa", "bbbb"], restored: ["bbbb"]),
             line(4, seq: ["aaaa"], removed: [("bbbb", 3)])],
            // Two step-2 lines sharing one opId with divergent content.
            [step2Bootstrap(),
             line(2, changes: [("cccc", "X.")], seq: ["cccc", "aaaa", "bbbb"], created: ["cccc"]),
             line(2, device: "mac-b", changes: [("dddd", "Y.")], seq: ["aaaa", "dddd"], created: ["dddd"])],
        ]
        var rng = MembershipRNG(seed: 0x0162_0002)
        for (i, ops) in cases.enumerated() {
            let want = Deriver.derive(ops: ops)
            let wantF = Deriver.deriveWithSequenceFallback(ops: ops)
            for _ in 0..<20 {
                let shuffled = ops.shuffled(using: &rng)
                XCTAssertEqual(Deriver.derive(ops: shuffled), want, "case \(i)")
                XCTAssertEqual(Deriver.deriveWithSequenceFallback(ops: shuffled), wantF, "case \(i)")
            }
        }
    }
}

/// SplitMix64: a seeded generator so the random cases replay exactly.
struct MembershipRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
