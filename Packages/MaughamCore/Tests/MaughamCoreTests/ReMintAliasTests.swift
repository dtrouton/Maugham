import XCTest
@testable import MaughamCore

/// Step 2 of issue #162, the re-mint alias fold (plan Task 3; spec "The rule"
/// and "Calls made after the builder check", call 3). A re-mint is a later
/// `.bootstrap`: a Mac opened the chapter from a copy of the `.md` before the
/// history arrived and minted fresh ids for text that already exists under
/// the original ids. Once the log holds a step-2 line, each re-minted
/// paragraph whose visible text equals any visible text an original id ever
/// had is an alias of that id: its bootstrap text is not applied, and later
/// changes, removals and order names under it mean the original. A paragraph
/// the original never had stays a member under its own id. No chapter twice.
final class ReMintAliasTests: XCTestCase {

    // MARK: - Builders

    private func u(_ n: Int) -> String { "01JD" + String(format: "%022d", n) }

    private func line(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String)] = [], seq: [String]? = nil,
        removed: [(String, Int)]? = nil, created: [String]? = nil,
        restored: [String]? = nil, step2: Bool = true, rule: Int = ReMintAliasTests.positionRule
    ) -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: kind,
           changes: changes.map { Op.ParagraphChange(paragraphId: $0.0, prior: nil, next: $0.1) },
           sequence: seq,
           removed: removed.map { $0.map { Op.Removal(paragraphId: $0.0, witness: u($0.1)) } },
           orderRule: step2 ? rule : nil,
           created: created, restored: restored)
    }

    /// The rule every fixture above the "Words only" mark was written under:
    /// the last before `Op.wordsOnlyReMintRule`, whose re-mints align by
    /// words AND position (`ReMintPlan.align`). Those fixtures pin how an
    /// existing log derives, which RULING-72 does not change (plan 5, R-B).
    static let positionRule = Op.wordsOnlyReMintRule - 1

    private func old(
        _ n: Int, _ kind: OpKind = .typingBurst, device: String = "mac-a",
        changes: [(String, String)] = [], seq: [String]? = nil
    ) -> Op {
        line(n, kind, device: device, changes: changes, seq: seq, step2: false)
    }

    /// A's step-2 bootstrap: Alpha | Bravo | Charlie under aaaa, bbbb, cccc.
    private func original(_ n: Int = 1) -> Op {
        line(n, .bootstrap, changes: [("aaaa", "Alpha."), ("bbbb", "Bravo."), ("cccc", "Charlie.")],
             seq: ["aaaa", "bbbb", "cccc"], created: ["aaaa", "bbbb", "cccc"])
    }

    /// B's step-2 re-mint of `texts` under fresh ids.
    private func reMint(_ n: Int, _ pairs: [(String, String)], rule: Int = ReMintAliasTests.positionRule) -> Op {
        line(n, .bootstrap, device: "mac-b", changes: pairs, seq: pairs.map(\.0),
             created: pairs.map(\.0), rule: rule)
    }

    private func render(_ s: Deriver.DerivedState) -> [String] {
        s.sequence.map { s.paragraphs[$0] ?? "<missing \($0)>" }
    }

    private let both: [([Op]) -> Deriver.DerivedState] = [Deriver.derive, Deriver.deriveWithSequenceFallback]

    // MARK: - No chapter twice

    /// B's re-mint copies A's three paragraphs; a step-2 line from B moves
    /// Charlie up, naming B's ids. Three paragraphs, in B's arrangement, under
    /// the original ids.
    func test_aQuietReMintShowsNothingTwice() {
        let ops = [original(),
                   reMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")]),
                   line(3, device: "mac-b", seq: ["wwww", "yyyy", "xxxx"])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "cccc", "bbbb"])
            XCTAssertEqual(render(s), ["Alpha.", "Charlie.", "Bravo."])
            XCTAssertEqual(s.paragraphs.count, 3, "\(s.paragraphs)")
            XCTAssertEqual(Set(s.latestChange.keys), ["aaaa", "bbbb", "cccc"])
        }
        // Without the order line too: nothing twice, the original's order.
        for derive in both {
            let s = derive(Array(ops.prefix(2)))
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc"])
            XCTAssertEqual(s.paragraphs.count, 3)
        }
    }

    // MARK: - Writing under an alias

    func test_typingUnderAnAliasLandsOnTheOriginal() {
        let ops = [original(),
                   reMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")]),
                   line(3, device: "mac-b", changes: [("xxxx", "Bravo, typed on B.")]),
                   // A, meanwhile, presses Return after Charlie (T-1).
                   line(4, changes: [("dddd", "A new para.")], seq: ["aaaa", "bbbb", "cccc", "dddd"],
                        created: ["dddd"])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc", "dddd"])
            XCTAssertEqual(render(s), ["Alpha.", "Bravo, typed on B.", "Charlie.", "A new para."])
            XCTAssertNil(s.paragraphs["xxxx"])
            XCTAssertEqual(s.latestChange["bbbb"], u(3))
        }
    }

    /// A removal B writes under its alias, witnessing the re-mint's text,
    /// removes the original; typing A did that B never saw keeps it (T-2).
    func test_aRemovalUnderAnAliasMeansTheOriginal() {
        let base = [original(),
                    reMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")]),
                    line(4, device: "mac-b", seq: ["wwww", "yyyy"], removed: [("xxxx", 2)])]
        for derive in both {
            let s = derive(base)
            XCTAssertEqual(s.sequence, ["aaaa", "cccc"])
            XCTAssertNil(s.paragraphs["bbbb"])
        }
        let unseen = base + [line(3, changes: [("bbbb", "Bravo, typed on A.")])]
        for derive in both {
            let s = derive(unseen)
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc"])
            XCTAssertEqual(s.paragraphs["bbbb"], "Bravo, typed on A.")
        }
    }

    // MARK: - Alignment

    /// B's copy was taken before A revised Bravo: the copy's Bravo is text
    /// bbbb once had, so it still aligns, and A's revision stands.
    func test_aCopyOfAnOlderVersionStillAligns() {
        for revisedAt in [2, 4] {   // A's revision before and after the re-mint's opId
            let ops = [original(),
                       line(revisedAt, changes: [("bbbb", "Bravo, revised.")]),
                       reMint(3, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")]),
                       line(5, device: "mac-b", changes: [("wwww", "Alpha, typed on B.")])]
            for derive in both {
                let s = derive(ops)
                XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc"], "revised at \(revisedAt)")
                XCTAssertEqual(render(s), ["Alpha, typed on B.", "Bravo, revised.", "Charlie."],
                               "revised at \(revisedAt)")
            }
        }
    }

    /// Clock skew: the copy holds words the original first had on a line
    /// whose opId sorts AFTER the re-mint. "Ever had" is the whole log's, so
    /// it still aligns (the fold catches this and reads the log once more).
    func test_aCopyOfWordsWrittenLaterByOpIdStillAligns() {
        let ops = [original(),
                   reMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo, revised."), ("yyyy", "Charlie.")]),
                   line(3, changes: [("bbbb", "Bravo, revised.")]),
                   line(4, device: "mac-b", changes: [("xxxx", "Bravo, revised on B.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc"])
            XCTAssertEqual(render(s), ["Alpha.", "Bravo, revised on B.", "Charlie."])
        }
    }

    /// Clock skew on an id: C, whose clock is behind B's, takes in B's
    /// re-mint and types in Bravo under B's id; C's line sorts BEFORE the
    /// re-mint. It still aliases: one Bravo, carrying C's words.
    func test_aLineUnderAnAliasThatSortsBeforeItsReMintStillAliases() {
        let ops = [original(),
                   line(2, device: "mac-c", changes: [("xxxx", "Bravo, typed on C.")]),
                   reMint(3, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc"])
            XCTAssertEqual(render(s), ["Alpha.", "Bravo, typed on C.", "Charlie."])
            XCTAssertNil(s.paragraphs["xxxx"])
        }
        XCTAssertEqual(Deriver.deriveWithSequenceFallbackCounting(ops: ops).1.passes, 1,
                       "aligned before the fold: one fold, no refold")
    }

    /// The same skew for a removal: C deletes Bravo under B's id, witnessing
    /// the re-mint, on a line that sorts before it. Bravo leaves.
    func test_aRemovalUnderAnAliasThatSortsBeforeItsReMintRemovesTheOriginal() {
        let ops = [original(),
                   line(2, device: "mac-c", seq: ["wwww", "yyyy"], removed: [("xxxx", 3)]),
                   reMint(3, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "cccc"])
            XCTAssertNil(s.paragraphs["bbbb"])
        }
    }

    /// And for a restore: A deleted Bravo; C, skewed, restores it under B's
    /// id after the deletion but before the re-mint. Bravo is back.
    func test_aRestoreUnderAnAliasThatSortsBeforeItsReMintRestoresTheOriginal() {
        let ops = [original(),
                   line(2, seq: ["aaaa", "cccc"], removed: [("bbbb", 1)]),
                   line(3, device: "mac-c", changes: [("xxxx", "Bravo.")], seq: ["wwww", "xxxx", "yyyy"],
                        restored: ["xxxx"]),
                   reMint(4, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc"])
            XCTAssertEqual(s.paragraphs.count, 3)
            XCTAssertEqual(s.paragraphs["bbbb"], "Bravo.")
        }
    }

    // MARK: - Fix round 2: aligned once, by position

    /// N1: a 20-scene screenplay; B copies it; A deletes scene 2; B
    /// re-mints. Every `CUT TO:` aliases, and scene 2 stays deleted.
    func test_aDeletionAfterTheCopyLeavesEveryRepeatAliased() {
        var pairs: [(String, String)] = []
        for k in 0..<20 {
            pairs.append((pid(3 * k), "INT. ROOM \(k) - DAY"))
            pairs.append((pid(3 * k + 1), "Action \(k)."))
            pairs.append((pid(3 * k + 2), "CUT TO:"))
        }
        let order = pairs.map(\.0)
        let scene2 = Array(order[6..<9])
        let kept = order.filter { !scene2.contains($0) }
        let copy = pairs.enumerated().map { (pid(1000 + $0.offset), $0.element.1) }
        let ops = [line(1, .bootstrap, changes: pairs, seq: order, created: order),
                   line(2, seq: kept, removed: scene2.map { ($0, 1) }),
                   reMint(3, copy)]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, kept)
            XCTAssertEqual(s.paragraphs.count, kept.count)
        }
        // And with ten scenes added at the front before the copy was taken.
        var front: [(String, String)] = []
        for k in 0..<10 {
            front.append((pid(500 + 2 * k), "Prologue \(k)."))
            front.append((pid(501 + 2 * k), "CUT TO:"))
        }
        let longer = front.map(\.0) + kept
        let copy2 = (front + pairs.filter { !scene2.contains($0.0) }).enumerated()
            .map { (pid(2000 + $0.offset), $0.element.1) }
        let ops2 = [line(1, .bootstrap, changes: pairs, seq: order, created: order),
                    line(2, seq: kept, removed: scene2.map { ($0, 1) }),
                    line(3, changes: front, seq: longer, created: front.map(\.0)),
                    reMint(4, copy2)]
        for derive in both {
            let s = derive(ops2)
            XCTAssertEqual(s.sequence, longer)
            XCTAssertEqual(s.paragraphs.count, longer.count)
        }
    }

    // MARK: - Fix round 3: a matched pair carries its neighbours

    private func screenplay(_ scenes: Int) -> [(String, String)] {
        (0..<scenes).flatMap { k in
            [(pid(3 * k), "INT. ROOM \(k) - DAY"), (pid(3 * k + 1), "Action \(k)."), (pid(3 * k + 2), "CUT TO:")]
        }
    }

    private func scene(_ k: Int) -> [String] { [pid(3 * k), pid(3 * k + 1), pid(3 * k + 2)] }

    /// B's copy of `paragraphs` (by id), re-minted at `n` under fresh ids.
    private func copyOf(_ ids: [String], _ text: [String: String], at n: Int) -> Op {
        reMint(n, ids.enumerated().map { (pid(1000 + $0.offset), text[$0.element]!) })
    }

    /// R1: a scene cut long ago (its `CUT TO:` an untaken holder), then one
    /// cut after the copy. The later cut scene's `CUT TO:` follows its
    /// slugline and action to their removed roots: no stray, still deleted.
    func test_anEarlierCutSceneDoesNotLeaveAStrayCutTo() {
        let pairs = screenplay(20)
        let text = Dictionary(uniqueKeysWithValues: pairs)
        let all = pairs.map(\.0)
        let afterOld = all.filter { !scene(19).contains($0) }
        let afterNew = afterOld.filter { !scene(2).contains($0) }
        let ops = [line(1, .bootstrap, changes: pairs, seq: all, created: all),
                   line(2, seq: afterOld, removed: scene(19).map { ($0, 1) }),
                   line(3, seq: afterNew, removed: scene(2).map { ($0, 1) }),
                   copyOf(afterOld, text, at: 4)]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, afterNew)
            XCTAssertEqual(s.paragraphs.count, afterNew.count)
        }
    }

    /// R1: two adjacent scenes cut after the copy.
    func test_twoAdjacentScenesCutAfterTheCopyLeaveNoStray() {
        let pairs = screenplay(20)
        let text = Dictionary(uniqueKeysWithValues: pairs)
        let all = pairs.map(\.0)
        let cut = scene(2) + scene(3)
        let kept = all.filter { !cut.contains($0) }
        let ops = [line(1, .bootstrap, changes: pairs, seq: all, created: all),
                   line(2, seq: kept, removed: cut.map { ($0, 1) }),
                   copyOf(all, text, at: 3)]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, kept)
            XCTAssertEqual(s.paragraphs.count, kept.count)
        }
    }

    /// R1: two scenes moved to the end after the copy.
    func test_twoScenesMovedAfterTheCopyLeaveNoStray() {
        let pairs = screenplay(20)
        let text = Dictionary(uniqueKeysWithValues: pairs)
        let all = pairs.map(\.0)
        let moved = scene(2) + scene(5)
        let arranged = all.filter { !moved.contains($0) } + moved
        let ops = [line(1, .bootstrap, changes: pairs, seq: all, created: all),
                   line(2, seq: arranged),
                   copyOf(all, text, at: 3)]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, arranged)
            XCTAssertEqual(s.paragraphs.count, arranged.count)
        }
    }

    /// A rearranged the paragraphs after B's copy was taken: every copy
    /// paragraph still aliases (none shows twice), in A's arrangement.
    func test_aParagraphRearrangedAfterTheCopyStillAliases() {
        let ops = [original(),
                   line(2, seq: ["cccc", "bbbb", "aaaa"]),
                   reMint(3, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["cccc", "bbbb", "aaaa"])
            XCTAssertEqual(s.paragraphs.count, 3)
        }
    }

    /// N2's ordinary case: a stale re-mint leaves two repeated paragraphs
    /// shown twice (they moved past a unique anchor). Both writers type, A
    /// in its own, B in its copy; then B deletes its other copy and undoes.
    /// Nothing merges and nothing leaves, before or after the undo. Its
    /// expected state INCLUDES a duplicate: bbbb and rrrr both show "Same."
    /// (the copy's repeats are unaliased, an accepted shown-twice).
    func test_aDeleteAndUndoAfterAStaleReMintReAlignsNothing() {
        let start = line(1, .bootstrap, changes: [("xxxx", "Unique."), ("aaaa", "Same."), ("bbbb", "Same.")],
                         seq: ["xxxx", "aaaa", "bbbb"], created: ["xxxx", "aaaa", "bbbb"])
        let copy = reMint(2, [("qqqq", "Same."), ("rrrr", "Same."), ("pppp", "Unique.")])
        let typed = [line(3, changes: [("aaaa", "Same, typed by A.")]),
                     line(4, device: "mac-b", changes: [("qqqq", "Same, typed by B.")])]
        let deleteUndo = [line(5, device: "mac-b", seq: ["xxxx", "aaaa", "bbbb", "qqqq"], removed: [("rrrr", 2)]),
                          line(6, device: "mac-b", changes: [("rrrr", "Same.")],
                               seq: ["xxxx", "aaaa", "bbbb", "qqqq", "rrrr"], restored: ["rrrr"])]
        let before = [start, copy] + typed
        let after = before + deleteUndo
        for derive in both {
            for ops in [before, after] {
                let s = derive(ops)
                let shown = Set(s.paragraphs.values)
                XCTAssertTrue(shown.contains("Same, typed by A."), "\(s.paragraphs)")
                XCTAssertTrue(shown.contains("Same, typed by B."), "\(s.paragraphs)")
                XCTAssertEqual(s.paragraphs.count, s.sequence.count)
                XCTAssertEqual(s.paragraphs["aaaa"], "Same, typed by A.")
                // Premise: the copy's two "Same." paragraphs are unaliased.
                XCTAssertTrue(s.sequence.contains("qqqq") && s.sequence.contains("rrrr"), "\(s.sequence)")
            }
            let a = derive(before), b = derive(after)
            XCTAssertEqual(a.paragraphs, b.paragraphs, "the undo changes nothing shown")
        }
    }

    /// I-1's shape: B's copy holds a paragraph no original id ever had
    /// (Interlude) and lacks one the original has (Bravo). Interlude stays a
    /// member under its own id, between its aliased neighbours; Bravo stays.
    /// Quiet, no counted line names Interlude: it goes after its predecessor
    /// in its re-mint's order (Alpha). Once B's order names it, that order
    /// arranges and Bravo goes after Alpha, its predecessor in A's.
    ///
    /// Final review F2(c): the copy keeps Bravo too, so Interlude's gap faces
    /// no candidate. (A copy that holds Interlude IN PLACE of Bravo is the
    /// unflushed shape, and aliases: `test_unflushedText…`.)
    func test_aCopyParagraphTheOriginalNeverHadStays() {
        let copy = reMint(2, [("wwww", "Alpha."), ("xxxx", "Interlude."), ("zzzz", "Bravo."),
                              ("yyyy", "Charlie.")])
        let typed = line(3, device: "mac-b", changes: [("xxxx", "Interlude, typed on B for an hour.")])
        let cases: [(String, [Op], [String])] = [
            ("quiet", [original(), copy], ["aaaa", "xxxx", "bbbb", "cccc"]),
            ("typed in", [original(), copy, typed], ["aaaa", "xxxx", "bbbb", "cccc"]),
            ("typed and ordered", [original(), copy, typed,
                                   line(4, device: "mac-b", seq: ["wwww", "zzzz", "xxxx", "yyyy"])],
             ["aaaa", "bbbb", "xxxx", "cccc"]),
        ]
        for (name, ops, want) in cases {
            for derive in both {
                let s = derive(ops)
                XCTAssertEqual(s.sequence, want, name)
                XCTAssertEqual(s.paragraphs.count, 4, name)
                XCTAssertEqual(s.paragraphs["bbbb"], "Bravo.", name)
            }
        }
        XCTAssertEqual(Deriver.derive(ops: cases[1].1).paragraphs["xxxx"],
                       "Interlude, typed on B for an hour.")
    }

    // MARK: - Reused anchors and unflushed text (final review F2(a), (c))

    /// A step-2 re-mint marks a reused anchor `created` (Bootstrap). The id
    /// was the first bootstrap's, so it is the original's own, not a copy:
    /// it never aliases onto the other `* * *`, and the two scene breaks
    /// stay two paragraphs.
    func test_aReusedSceneBreakBesideAnotherStaysTwoParagraphs() {
        let a = line(1, .bootstrap,
                     changes: [("aaaa", "Alpha."), ("bbbb", "* * *"), ("cccc", "Beta."), ("dddd", "* * *")],
                     seq: ["aaaa", "bbbb", "cccc", "dddd"], created: ["aaaa", "bbbb", "cccc", "dddd"])
        let b = line(2, .bootstrap, device: "mac-b",
                     changes: [("wwww", "Alpha."), ("bbbb", "* * *"), ("xxxx", "Beta.")],
                     seq: ["wwww", "bbbb", "xxxx"], created: ["wwww", "bbbb", "xxxx"])
        for derive in both {
            let s = derive([a, b])
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc", "dddd"])
            XCTAssertNil(s.aliases["bbbb"], "a reused anchor is never a copy")
            XCTAssertEqual(s.aliases["wwww"], "aaaa")
            XCTAssertEqual(s.aliases["xxxx"], "cccc")
        }
    }

    /// A reused anchor whose words the original never had (item 12): the
    /// snapshot's text is never applied over the original's newer words.
    func test_aReusedAnchorNeverAppliesTheSnapshotsWords() {
        let ops = [original(),
                   line(2, changes: [("bbbb", "Bravo, newer.")]),
                   line(3, .bootstrap, device: "mac-b",
                        changes: [("aaaa", "Alpha."), ("bbbb", "Bravo, other."), ("yyyy", "Charlie.")],
                        seq: ["aaaa", "bbbb", "yyyy"], created: ["aaaa", "bbbb", "yyyy"])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(render(s), ["Alpha.", "Bravo, newer.", "Charlie."])
            XCTAssertEqual(s.latestChange["bbbb"], u(2))
        }
    }

    /// Whole-branch review I1 (recorded, not guessed, plan 1): a reused
    /// anchor whose newer words the original's history does not yet hold
    /// (the line that wrote "Alpha, more." has not arrived) is still the
    /// original's own, its words not applied. This is the fold's rule as
    /// released, kept: Edit Anyway reuses a render companion's ids only with
    /// a vouch (plan 2a Task 5, the "Vouched ids" pins below), so a re-mint
    /// tells them from a released reused anchor (the test above: applying an
    /// unvouched anchor's words would put a stale snapshot over newer words).
    func test_aReusedAnchorAheadOfTheArrivedHistoryIsNotApplied() {
        let ops = [original(),
                   line(2, .bootstrap, device: "mac-b",
                        changes: [("aaaa", "Alpha, more."), ("bbbb", "Bravo."), ("cccc", "Charlie.")],
                        seq: ["aaaa", "bbbb", "cccc"], created: ["aaaa", "bbbb", "cccc"],
                        rule: Op.wordsOnlyReMintRule)]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(render(s), ["Alpha.", "Bravo.", "Charlie."])
            XCTAssertEqual(s.unmatchedCopies, [], "a reused anchor is the original's own: nothing said")
        }
    }

    /// The `.md` B copied was rendered ahead of A's log: one paragraph holds
    /// words no line holds yet. A 1:1 interior gap aliases by position, and
    /// so does the paragraph being typed at the end; A's later flush under
    /// the original lands where it belongs.
    func test_unflushedTextInA1To1GapOrAtTheEndAliases() {
        let interior = reMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo, being typ"), ("yyyy", "Charlie.")])
        let end = reMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie, being typ")])
        for (name, copy, flushed) in [("interior", interior, ("bbbb", "Bravo, being typed on.")),
                                      ("end", end, ("cccc", "Charlie, being typed on."))] {
            for derive in both {
                let s = derive([original(), copy, line(3, changes: [flushed])])
                XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc"], name)
                XCTAssertEqual(s.paragraphs.count, 3, "\(name): nothing shown twice")
                XCTAssertEqual(s.paragraphs[flushed.0], flushed.1, name)
            }
        }
    }

    /// Two unmatched copy paragraphs facing one candidate: position is
    /// ambiguous, so nothing aliases (shown near-twice, nothing lost).
    func test_unflushedTextInA2To1GapDoesNotAlias() {
        let copy = reMint(2, [("wwww", "Alpha."), ("xxxx", "New one."), ("zzzz", "New two."),
                              ("yyyy", "Charlie.")])
        for derive in both {
            let s = derive([original(), copy])
            XCTAssertNil(s.aliases["xxxx"])
            XCTAssertNil(s.aliases["zzzz"])
            XCTAssertEqual(s.paragraphs["bbbb"], "Bravo.")
            XCTAssertTrue(s.sequence.contains("bbbb"))
        }
    }

    /// The copy reuses an original id (its anchor survived) and holds that
    /// id's older words: they never overwrite the newer ones.
    func test_aReMintsBootstrapTextNeverOverwritesNewerWords() {
        let ops = [original(),
                   line(2, changes: [("bbbb", "Bravo, newer.")]),
                   line(3, .bootstrap, device: "mac-b",
                        changes: [("aaaa", "Alpha."), ("bbbb", "Bravo."), ("yyyy", "Charlie.")],
                        seq: ["aaaa", "bbbb", "yyyy"], created: ["yyyy"])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc"])
            XCTAssertEqual(render(s), ["Alpha.", "Bravo, newer.", "Charlie."])
            XCTAssertEqual(s.latestChange["bbbb"], u(2))
        }
        // Fresh ids for the same older words: also never applied.
        let fresh = [original(), line(2, changes: [("bbbb", "Bravo, newer.")]),
                     reMint(3, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")])]
        XCTAssertEqual(render(Deriver.derive(ops: fresh)), ["Alpha.", "Bravo, newer.", "Charlie."])
    }

    /// Two original paragraphs with the same words: the copy's two align to
    /// them in order (ties break by position).
    func test_duplicateTextAlignsByPosition() {
        let ops = [line(1, .bootstrap, changes: [("aaaa", "Same."), ("bbbb", "Same."), ("cccc", "End.")],
                        seq: ["aaaa", "bbbb", "cccc"], created: ["aaaa", "bbbb", "cccc"]),
                   reMint(2, [("wwww", "Same."), ("xxxx", "Same."), ("yyyy", "End.")]),
                   line(3, device: "mac-b", changes: [("xxxx", "Second, typed.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.sequence, ["aaaa", "bbbb", "cccc"])
            XCTAssertEqual(render(s), ["Same.", "Second, typed.", "End."])
        }
    }

    /// The alias holds through the shuffles derive must be immune to.
    func test_theAliasFoldIsIndependentOfInputOrder() {
        let cases: [[Op]] = [
            [original(), reMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")]),
             line(3, device: "mac-b", changes: [("xxxx", "Bravo, typed on B.")], seq: ["yyyy", "xxxx", "wwww"])],
            [original(), reMint(2, [("wwww", "Alpha."), ("xxxx", "Interlude."), ("yyyy", "Charlie.")]),
             line(3, device: "mac-b", changes: [("xxxx", "Interlude, typed.")])],
            [original(), line(2, changes: [("bbbb", "Bravo, newer.")]),
             line(3, .bootstrap, device: "mac-b", changes: [("aaaa", "Alpha."), ("bbbb", "Bravo.")],
                  seq: ["aaaa", "bbbb"])],
            [original(), reMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo.")]),
             reMint(3, [("pppp", "Alpha."), ("qqqq", "Bravo."), ("rrrr", "Charlie.")]),
             line(4, device: "mac-b", seq: ["wwww"], removed: [("xxxx", 2)])],
        ]
        var rng = MembershipRNG(seed: 0x0162_0003)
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

    // MARK: - Words only (RULING-72; order rule `Op.wordsOnlyReMintRule`)

    /// A re-mint this build writes: matched by its words alone.
    private func wordsReMint(_ n: Int, _ pairs: [(String, String)], device: String = "mac-b") -> Op {
        line(n, .bootstrap, device: device, changes: pairs, seq: pairs.map(\.0),
             created: pairs.map(\.0), rule: Op.wordsOnlyReMintRule)
    }

    func test_wordsOnly_theRuleIsTheOneThisBuildWrites() {
        XCTAssertEqual(Op.wordsOnlyReMintRule, 4)
        XCTAssertGreaterThanOrEqual(Op.currentOrderRule, Op.wordsOnlyReMintRule)
        XCTAssertEqual(Op.toldOrderRule, 3, "the told rule is still asked as >= 3")
    }

    /// Texts unique on both sides alias wherever they sit, the copy's order
    /// reversed included: no longest-run is asked of them.
    func test_wordsOnly_uniqueTextsAliasRegardlessOfOrder() {
        let ops = [original(),
                   wordsReMint(2, [("yyyy", "Charlie."), ("wwww", "Alpha."), ("xxxx", "Bravo.")]),
                   line(3, device: "mac-b", changes: [("xxxx", "Bravo, typed on B.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.aliases, ["wwww": "aaaa", "xxxx": "bbbb", "yyyy": "cccc"])
            XCTAssertEqual(s.paragraphs.count, 3, "nothing shown twice")
            XCTAssertEqual(s.paragraphs["bbbb"], "Bravo, typed on B.")
        }
    }

    /// "The same words" is any visible text the original ever had (R-C): a
    /// copy of an older version still aliases, and the newer words stand.
    func test_wordsOnly_aCopyOfAnOlderVersionAliases() {
        let ops = [original(),
                   line(2, changes: [("bbbb", "Bravo, revised.")]),
                   wordsReMint(3, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.aliases["xxxx"], "bbbb")
            XCTAssertEqual(render(s), ["Alpha.", "Bravo, revised.", "Charlie."])
        }
    }

    /// Twins in equal number on both sides pair in order: the first copy
    /// `CUT TO:` with the first original, the second with the second.
    func test_wordsOnly_equalTwinsPairInOrder() {
        let start = line(1, .bootstrap,
                         changes: [("aaaa", "CUT TO:"), ("bbbb", "Alpha."), ("cccc", "CUT TO:")],
                         seq: ["aaaa", "bbbb", "cccc"], created: ["aaaa", "bbbb", "cccc"])
        let ops = [start,
                   wordsReMint(2, [("wwww", "CUT TO:"), ("xxxx", "Alpha."), ("yyyy", "CUT TO:")]),
                   line(3, device: "mac-b", changes: [("yyyy", "SMASH CUT TO:")])]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.aliases, ["wwww": "aaaa", "xxxx": "bbbb", "yyyy": "cccc"])
            XCTAssertEqual(render(s), ["CUT TO:", "Alpha.", "SMASH CUT TO:"])
        }
    }

    /// Twins in unequal number over the whole chapter are counted per
    /// stretch between anchors (ruling R-H): the copy lacks the last scene's
    /// `CUT TO:`, so only the stretch after Charlie differs (0 against 1);
    /// the two stretches that agree pair, and the extra original stays.
    func test_wordsOnly_unequalTwinsPairOnlyWhereTheirStretchAgrees() {
        let ids = ["aaaa", "bbbb", "cccc", "dddd", "eeee", "ffff"]
        let texts = ["Alpha.", "CUT TO:", "Bravo.", "CUT TO:", "Charlie.", "CUT TO:"]
        let start = line(1, .bootstrap, changes: Array(zip(ids, texts)), seq: ids, created: ids)
        let copy = [("pppp", "Alpha."), ("qqqq", "CUT TO:"), ("rrrr", "Bravo."), ("ssss", "CUT TO:"),
                    ("tttt", "Charlie.")]
        for derive in both {
            let s = derive([start, wordsReMint(2, copy)])
            XCTAssertEqual(s.aliases, ["pppp": "aaaa", "qqqq": "bbbb", "rrrr": "cccc", "ssss": "dddd",
                                       "tttt": "eeee"])
            XCTAssertEqual(s.sequence, ids)
        }
        // The copy holds more: after Bravo it has [CUT, Charlie, CUT] (two)
        // where the original has one, and Charlie, never the original's, is
        // no anchor. That stretch stays unmatched; the leftovers (copy 2,
        // original 1) are unequal too.
        let fewer = line(1, .bootstrap, changes: Array(zip(ids.prefix(4), texts.prefix(4))),
                         seq: Array(ids.prefix(4)), created: Array(ids.prefix(4)))
        let more = [("pppp", "Alpha."), ("qqqq", "CUT TO:"), ("rrrr", "Bravo."), ("ssss", "CUT TO:"),
                    ("tttt", "Charlie."), ("uuuu", "CUT TO:")]
        for derive in both {
            let s = derive([fewer, wordsReMint(2, more)])
            XCTAssertEqual(s.aliases, ["pppp": "aaaa", "qqqq": "bbbb", "rrrr": "cccc"])
            XCTAssertEqual(s.paragraphs.count, 7, "ssss, tttt and uuuu stand under their own ids")
        }
    }

    /// A screenplay: sixty scenes, each a unique slugline then `CUT TO:`.
    private func cutToScreenplay(_ scenes: [Int]) -> [(String, String)] {
        scenes.flatMap { k in [(pid(2 * k), "INT. ROOM \(k) - DAY"), (pid(2 * k + 1), "CUT TO:")] }
    }

    private func copyIds(_ pairs: [(String, String)]) -> [(String, String)] {
        pairs.enumerated().map { (pid(5000 + $0.offset), $0.element.1) }
    }

    /// R-H: A added one scene (its slugline and `CUT TO:`) after the copy was
    /// taken. Over the whole chapter the `CUT TO:` counts differ (60 against
    /// 61), but only the stretch holding the added scene does (after ROOM
    /// 29: one `CUT TO:` in the copy, two in the original, since the added
    /// slugline has no copy and is no anchor). That one copy `CUT TO:` stays
    /// unmatched; the other 59 and every slugline alias.
    func test_wordsOnly_aSceneAddedLeavesOnlyItsOwnStretchUnmatched() {
        let copied = cutToScreenplay(Array(0..<60))
        let withAdded = cutToScreenplay(Array(0..<30) + [99] + Array(30..<60))
        let ids = withAdded.map(\.0)
        let copy = copyIds(copied)
        let ops = [line(1, .bootstrap, changes: withAdded, seq: ids, created: ids),
                   wordsReMint(2, copy)]
        for derive in both {
            let s = derive(ops)
            let unmatched = copy.map(\.0).filter { s.aliases[$0] == nil }
            XCTAssertEqual(unmatched, [copy[59].0], "only the copy's CUT TO after ROOM 29")
            XCTAssertEqual(s.sequence.filter { $0 != copy[59].0 }, ids, "the rest of the chapter once")
        }
        // The scene added just before the copy was re-minted, inside the copy
        // instead (B's copy holds a scene A's history never had): only that
        // stretch's two `CUT TO:` (copy) against one (original) stay unmatched.
        let copyWithExtra = copyIds(withAdded)
        let original = copied.map(\.0)
        let ops2 = [line(1, .bootstrap, changes: copied, seq: original, created: original),
                    wordsReMint(2, copyWithExtra)]
        for derive in both {
            let s = derive(ops2)
            let unmatched = copyWithExtra.map(\.0).filter { s.aliases[$0] == nil }
            let texts = unmatched.map { s.paragraphs[$0] ?? "?" }
            XCTAssertEqual(texts, ["CUT TO:", "INT. ROOM 99 - DAY", "CUT TO:"],
                           "only the added scene's stretch: \(unmatched)")
            XCTAssertEqual(s.paragraphs.count, original.count + 3)
        }
    }

    /// R-H with R-I: a scene A removed after the copy was taken (before the
    /// re-mint). Its slugline's words are unique, so it still aliases onto
    /// the removed root and stays removed; its `CUT TO:` is a repeated line,
    /// which pairs only with a standing original, so it stands unmatched
    /// (it carries the "may appear twice" note): the deleted scene's
    /// repeated line may come back once, never a live line vanish.
    func test_wordsOnly_aSceneRemovedAfterTheCopyKeepsItsSluglineRemovedAndItsCutToStands() {
        let all = cutToScreenplay(Array(0..<60))
        let ids = all.map(\.0)
        let gone = [pid(40), pid(41)]
        let kept = ids.filter { !gone.contains($0) }
        let copy = copyIds(all)
        let ops = [line(1, .bootstrap, changes: all, seq: ids, created: ids),
                   line(2, seq: kept, removed: gone.map { ($0, 1) }),
                   wordsReMint(3, copy)]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(s.aliases[copy[40].0], pid(40), "the slugline aliases onto its removed root")
            XCTAssertNil(s.paragraphs[pid(40)], "and stays removed")
            XCTAssertEqual(copy.map(\.0).filter { s.aliases[$0] == nil }, [copy[41].0],
                           "only the removed scene's CUT TO stands unmatched")
            XCTAssertEqual(s.sequence.filter { $0 != copy[41].0 }, kept)
            XCTAssertEqual(s.paragraphs[copy[41].0], "CUT TO:")
        }
    }

    /// Review I1 (R-I): the original's stretch after ONE holds a live
    /// `CUT TO:` and a `CUT TO:` of a scene deleted before the copy; the copy
    /// holds one `CUT TO:` there, and after TWO a scene no original ever had
    /// with its own `CUT TO:`. Stretch after ONE: one standing against one,
    /// paired. Stretch after TWO: two against one, none. Leftovers: two
    /// against one standing, none. Nothing aliases onto the deleted root.
    func test_wordsOnly_aRepeatedLineNeverAliasesOntoARemovedRoot() {
        let ids = ["aaaa", "bbbb", "cccc", "dddd", "eeee", "ffff", "gggg"]
        let texts = ["INT. ONE", "CUT TO:", "INT. GONE", "CUT TO:", "INT. TWO", "CUT TO:", "INT. THREE"]
        let start = line(1, .bootstrap, changes: Array(zip(ids, texts)), seq: ids, created: ids)
        let cut = line(2, seq: ["aaaa", "bbbb", "eeee", "ffff", "gggg"], removed: [("cccc", 1), ("dddd", 1)])
        let copy = [("pppp", "INT. ONE"), ("qqqq", "CUT TO:"), ("rrrr", "INT. TWO"), ("ssss", "CUT TO:"),
                    ("tttt", "INT. NEW"), ("uuuu", "CUT TO:"), ("vvvv", "INT. THREE")]
        for derive in both {
            let s = derive([start, cut, wordsReMint(3, copy)])
            XCTAssertEqual(s.aliases, ["pppp": "aaaa", "qqqq": "bbbb", "rrrr": "eeee", "vvvv": "gggg"])
            XCTAssertFalse(s.aliases.values.contains("dddd"), "nothing onto the deleted root")
            XCTAssertNil(s.paragraphs["dddd"])
            for id in ["ssss", "tttt", "uuuu"] { XCTAssertTrue(s.sequence.contains(id), id) }
            XCTAssertTrue(s.sequence.contains("ffff"), "the live original stays")
        }
    }

    /// Review I2 (R-I): scenes deleted BEFORE the copy was taken do not
    /// inflate their stretch's count: their `CUT TO:` is not standing, so no
    /// copy `CUT TO:` is left unmatched on their account.
    func test_wordsOnly_scenesDeletedBeforeTheCopyLeaveNothingUnmatched() {
        let all = cutToScreenplay(Array(0..<60))
        let ids = all.map(\.0)
        let gone = [10, 11, 30, 45].flatMap { [pid(2 * $0), pid(2 * $0 + 1)] }
        let kept = ids.filter { !gone.contains($0) }
        let text = Dictionary(uniqueKeysWithValues: all)
        let copy = copyIds(kept.map { ($0, text[$0]!) })
        let ops = [line(1, .bootstrap, changes: all, seq: ids, created: ids),
                   line(2, seq: kept, removed: gone.map { ($0, 1) }),
                   wordsReMint(3, copy)]
        for derive in both {
            let s = derive(ops)
            XCTAssertEqual(copy.map(\.0).filter { s.aliases[$0] == nil }, [], "every copy paragraph aliased")
            XCTAssertEqual(s.sequence, kept)
        }
    }

    /// Review m1: two words-only re-mints of one chapter. The copy holds a
    /// `CUT TO:` after ONE that the original never had there; the first
    /// re-mint leaves it unmatched (one against none in that stretch). The
    /// second re-mint's same `CUT TO:` pairs with the first's, which stands
    /// where the first re-mint put it (after ONE), so the line shows twice
    /// at most, never three times.
    func test_wordsOnly_twoReMintsOfOneChapterDoNotCompound() {
        let ids = ["aaaa", "bbbb", "cccc", "dddd"]
        let start = line(1, .bootstrap, changes: Array(zip(ids, ["INT. ONE", "INT. TWO", "CUT TO:", "INT. THREE"])),
                         seq: ids, created: ids)
        let shape = ["INT. ONE", "CUT TO:", "INT. TWO", "CUT TO:", "INT. THREE"]
        let first = Array(zip(["p0p0", "p1p1", "p2p2", "p3p3", "p4p4"], shape))
        let second = Array(zip(["q0q0", "q1q1", "q2q2", "q3q3", "q4q4"], shape))
        for derive in both {
            let one = derive([start, wordsReMint(2, first)])
            XCTAssertNil(one.aliases["p1p1"], "premise: the first re-mint leaves it unmatched")
            let two = derive([start, wordsReMint(2, first), wordsReMint(3, second, device: "mac-c")])
            XCTAssertEqual(two.aliases["q1q1"], "p1p1", "the second pairs with the first's")
            XCTAssertEqual(two.paragraphs.count, one.paragraphs.count, "the second re-mint adds nothing")
        }
    }

    /// Review m1's limit, pinned: where the first re-mint left a repeated
    /// line standing beside the original's in one stretch (a scene no
    /// original had, INT. NEW, between ONE and TWO), the second re-mint's
    /// stretch faces three `CUT TO:` (the original's and the first's two)
    /// against its two. The stretch that NEW (now an anchor) cuts off pairs;
    /// the other does not, so one more `CUT TO:` shows, with its note.
    func test_wordsOnly_aSecondReMintBesideAnUnmatchedTwinAddsAtMostOne() {
        let ids = ["aaaa", "bbbb", "cccc", "dddd", "eeee"]
        let texts = ["INT. ONE", "CUT TO:", "INT. TWO", "CUT TO:", "INT. THREE"]
        let start = line(1, .bootstrap, changes: Array(zip(ids, texts)), seq: ids, created: ids)
        let shape = ["INT. ONE", "CUT TO:", "INT. NEW", "CUT TO:", "INT. TWO", "CUT TO:", "INT. THREE"]
        let first = Array(zip(["p0p0", "p1p1", "p2p2", "p3p3", "p4p4", "p5p5", "p6p6"], shape))
        let second = Array(zip(["q0q0", "q1q1", "q2q2", "q3q3", "q4q4", "q5q5", "q6q6"], shape))
        for derive in both {
            let one = derive([start, wordsReMint(2, first)])
            let two = derive([start, wordsReMint(2, first), wordsReMint(3, second, device: "mac-c")])
            XCTAssertEqual(two.aliases["q2q2"], "p2p2", "INT. NEW pairs with the first's")
            XCTAssertEqual(second.map(\.0).filter { two.aliases[$0] == nil }.count, 1, "\(two.aliases)")
            XCTAssertEqual(two.paragraphs.count, one.paragraphs.count + 1)
        }
    }

    /// R-H: a repeated line that moved to another stretch is never paired
    /// across an anchor by the stretch rule. The original has `* * *` after
    /// One and after Two; the copy has both after Two. Stretch by stretch:
    /// 0 against 1, then 2 against 1, so none pairs there. The leftover rule
    /// then pairs them in order only where the chapter's leftovers are equal
    /// (here 2 against 2); with a third `* * *` on the original side (3
    /// against 2) none pairs.
    func test_wordsOnly_aTwinThatMovedStretchPairsOnlyByTheLeftoverRule() {
        func book(_ t: [String]) -> Op {
            let ids = t.indices.map { pid(100 + $0) }
            return line(1, .bootstrap, changes: Array(zip(ids, t)), seq: ids, created: ids)
        }
        let copy = copyIds([("", "One."), ("", "Two."), ("", "* * *"), ("", "* * *"), ("", "Three.")])
        let equal = book(["One.", "* * *", "Two.", "* * *", "Three."])
        for derive in both {
            let s = derive([equal, wordsReMint(2, copy)])
            XCTAssertEqual(s.aliases[copy[2].0], pid(101), "leftovers equal: paired in order")
            XCTAssertEqual(s.aliases[copy[3].0], pid(103))
        }
        let unequal = book(["One.", "* * *", "* * *", "Two.", "* * *", "Three."])
        for derive in both {
            let s = derive([unequal, wordsReMint(2, copy)])
            XCTAssertNil(s.aliases[copy[2].0], "leftovers 2 against 3: none pairs")
            XCTAssertNil(s.aliases[copy[3].0])
            XCTAssertEqual(s.aliases[copy[1].0], pid(103), "the anchors still alias")
        }
    }

    /// A chapter of nothing but repeated lines, equal in number: no anchor,
    /// one stretch, paired in order.
    func test_wordsOnly_aChapterOfOnlyRepeatedLinesPairsInOrder() {
        let t = ["* * *", "CUT TO:", "* * *", "CUT TO:"]
        let ids = ["aaaa", "bbbb", "cccc", "dddd"]
        let ops = [line(1, .bootstrap, changes: Array(zip(ids, t)), seq: ids, created: ids),
                   wordsReMint(2, Array(zip(["wwww", "xxxx", "yyyy", "zzzz"], t)))]
        for derive in both {
            XCTAssertEqual(derive(ops).aliases, ["wwww": "aaaa", "xxxx": "bbbb", "yyyy": "cccc", "zzzz": "dddd"])
        }
    }

    /// A copy paragraph whose words no original ever had stays unmatched,
    /// wherever it sits: the unflushed text of a 1:1 interior hole or of the
    /// paragraph at the end is no longer paired by position (N1 withdrawn).
    /// Both versions show; nothing is lost.
    func test_wordsOnly_unflushedTextIsNeverAliasedByPosition() {
        let interior = wordsReMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo, being typ"), ("yyyy", "Charlie.")])
        let end = wordsReMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie, being typ")])
        for (name, copy, unflushed, root, flushed) in [
            ("interior", interior, "xxxx", "bbbb", "Bravo, being typed on."),
            ("end", end, "yyyy", "cccc", "Charlie, being typed on."),
        ] {
            for derive in both {
                let s = derive([original(), copy, line(3, changes: [(root, flushed)])])
                XCTAssertNil(s.aliases[unflushed], name)
                XCTAssertEqual(s.paragraphs[root], flushed, name)
                XCTAssertEqual(s.paragraphs[unflushed], copy.changes.first { $0.paragraphId == unflushed }!.next, name)
                XCTAssertTrue(s.sequence.contains(unflushed) && s.sequence.contains(root), "\(name): \(s.sequence)")
                XCTAssertEqual(s.paragraphs.count, 4, name)
            }
        }
    }

    /// One log holding both kinds: a re-mint under the position rule keeps
    /// exactly the alignment it was derived with (its unflushed paragraph
    /// aliased by position), and a later words-only re-mint beside it pairs
    /// only what its words say.
    func test_wordsOnly_anOldRuleReMintInTheSameLogDerivesAsBefore() {
        let oldCopy = reMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo, being typ"), ("yyyy", "Charlie.")])
        let flushed = line(3, changes: [("bbbb", "Bravo, being typed on.")])
        let newCopy = wordsReMint(4, [("pppp", "Alpha."), ("qqqq", "Bravo, being typed o"), ("rrrr", "Charlie.")],
                                  device: "mac-c")
        let before = [original(), oldCopy, flushed]
        for derive in both {
            let was = derive(before)
            XCTAssertEqual(was.aliases["xxxx"], "bbbb", "premise: the old rule aliases by position")
            let s = derive(before + [newCopy])
            for id in ["wwww", "xxxx", "yyyy"] { XCTAssertEqual(s.aliases[id], was.aliases[id], id) }
            XCTAssertEqual(s.aliases["pppp"], "aaaa")
            XCTAssertEqual(s.aliases["rrrr"], "cccc")
            XCTAssertNil(s.aliases["qqqq"], "words-only: no position pairing")
            XCTAssertEqual(s.paragraphs["bbbb"], "Bravo, being typed on.")
        }
    }

    /// Words-only answers are a function of the sorted log alone.
    func test_wordsOnly_isIndependentOfInputOrder() {
        let twins = line(1, .bootstrap,
                         changes: [("aaaa", "CUT TO:"), ("bbbb", "Alpha."), ("cccc", "CUT TO:")],
                         seq: ["aaaa", "bbbb", "cccc"], created: ["aaaa", "bbbb", "cccc"])
        let cases: [[Op]] = [
            [twins, wordsReMint(2, [("wwww", "CUT TO:"), ("xxxx", "Alpha."), ("yyyy", "CUT TO:")]),
             line(3, device: "mac-b", changes: [("yyyy", "Typed.")])],
            [twins, wordsReMint(2, [("wwww", "CUT TO:"), ("xxxx", "Alpha.")]),
             line(3, device: "mac-b", changes: [("wwww", "Typed.")], seq: ["xxxx", "wwww"])],
            [original(), wordsReMint(2, [("wwww", "Alpha."), ("xxxx", "Bravo, typ"), ("yyyy", "Charlie.")]),
             reMint(3, [("pppp", "Alpha."), ("qqqq", "Bravo, ty"), ("rrrr", "Charlie.")])],
        ]
        var rng = MembershipRNG(seed: 0x0172_0004)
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

    // MARK: - A log with no step-2 line

    func test_anAllOldLogWithAQuietReMintDerivesAsToday() {
        let start = old(1, .bootstrap, changes: [("aaaa", "Alpha."), ("bbbb", "Bravo."), ("cccc", "Charlie.")],
                        seq: ["aaaa", "bbbb", "cccc"])
        let copy = old(2, .bootstrap, device: "mac-b",
                       changes: [("wwww", "Alpha."), ("xxxx", "Bravo."), ("yyyy", "Charlie.")],
                       seq: ["wwww", "xxxx", "yyyy"])
        let reused = old(3, .bootstrap, device: "mac-b",
                         changes: [("aaaa", "Alpha."), ("bbbb", "Bravo."), ("yyyy", "Interlude.")],
                         seq: ["aaaa", "bbbb", "yyyy"])
        let logs: [[Op]] = [
            [start, copy],
            [start, copy, old(3, device: "mac-b", changes: [("xxxx", "Bravo, typed on B.")],
                              seq: ["wwww", "xxxx", "yyyy"])],
            [start, old(2, changes: [("bbbb", "Bravo, newer.")]), reused],
            [start, old(2, changes: [("bbbb", "Bravo, newer.")]), reused,
             old(4, device: "mac-b", changes: [("yyyy", "Interlude, typed.")], seq: ["aaaa", "yyyy", "bbbb"])],
            [start, copy, old(3, device: "mac-b", seq: [])],
            [old(1, .bootstrap, seq: []), copy],
        ]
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

    /// The cost test rests on `visibleText`'s shortcut; it must answer what
    /// `stripAnchors` answers, for every text.
    func test_visibleTextsFastPathAgreesWithStripAnchors() {
        let pieces = ["Alpha", " ", "\t", "\n", "\r\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}",
                      "\u{2029}", "\u{A0}", "\u{3000}", "\u{2003}", "’", "—", "é", "e\u{301}", "\u{301}",
                      "<!--t-abcdef-->", "<!-- ¶abcd -->", "<", "<b>", "\n\n", "🙂", "Ω", ""]
        var rng = MembershipRNG(seed: 0x0162_f457)
        var texts = pieces
        for _ in 0..<3000 {
            texts.append((0..<Int.random(in: 1...6, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined())
        }
        var fast = 0
        for t in texts {
            XCTAssertEqual(Deriver.visibleText(t), MarkdownDisplayFilter.stripAnchors(t), "\(t.unicodeScalars.map { $0.value })")
            if Deriver.plainVisibleText(t) != nil { fast += 1 }
        }
        XCTAssertGreaterThan(fast, 300, "premise: the shortcut is taken")
    }

    // MARK: - Cost (plan Review Focus 5)

    /// Derive is on the load path. The primary measure is machine-free: the
    /// fold's steps (`DeriveCost`) stay linear in the log (one pass; at most
    /// one index probe per change) and an alignment's pairs stay linear in
    /// the copy, with O(log) Fenwick steps per pair. Logs: an all-old 20,000
    /// lines (every burst carrying the whole order, as old builds wrote it),
    /// a step-2 20,000 lines with a 50-paragraph re-mint and 500 removals,
    /// and a screenplay re-minted whole with 300 `CUT TO:` and 30 `* * *`.
    /// A wall-clock backstop compares the two long logs with today's deriver
    /// (`LegacyDeriver`): the minimum of 11 interleaved runs (the estimator
    /// least moved by neighbours' load), at most 4×. Measured near 1.1× and
    /// 1.5× in a debug build here; CI's runners measure step-2 near 3.0–3.2×.
    func test_aLongLogDerivesInBoundedSteps() {
        let step2 = longStep2Log()
        let screenplay = repeatedTextLog()
        let chapter = thirtySixRepeatsLog()
        let byWords = repeatedTextLog(rule: Op.wordsOnlyReMintRule)
        let arranged = longStep2Log(arranged: true)
        let colliding = collidingLog()
        let logs: [(String, [Op])] = [("all-old", longOldLog()), ("step-2", step2.ops),
                                      ("repeated", screenplay.ops), ("repeat-36", chapter.ops),
                                      ("repeated, words only", byWords.ops), ("step-2, arranged", arranged.ops),
                                      ("two devices apart", colliding.ops)]
        for (name, log) in logs {
            let (got, cost) = Deriver.deriveWithSequenceFallbackCounting(ops: log)
            let changes = log.reduce(0) { $0 + $1.changes.count }
            switch name {
            case "all-old":
                XCTAssertEqual(log.count, 20_000)
                XCTAssertEqual(got, LegacyDeriver.deriveWithSequenceFallback(ops: log).withLatestChange(got.latestChange))
            case "step-2":
                XCTAssertEqual(log.count, 20_000)
                // Premise: what both synced Macs show, the re-mint once.
                XCTAssertEqual(got.sequence, step2.order)
                XCTAssertEqual(got.paragraphs, step2.text.filter { Set(step2.order).contains($0.key) })
            case "step-2, arranged":
                // Every order line records the order it started from (plan
                // 2a Task 4): additions and removals place, moves arrange.
                XCTAssertEqual(log.count, 20_000)
                XCTAssertEqual(got.sequence, arranged.order)
                XCTAssertEqual(got.paragraphs, arranged.text.filter { Set(arranged.order).contains($0.key) })
                XCTAssertEqual(got.orderCollisions, [])
                XCTAssertGreaterThan(cost.orderSteps, 0, "premise: the orders were compared")
            case "two devices apart":
                // Two Macs moving and adding apart between syncs (fix round
                // 2, N3): the colliding path, its look-back and each open
                // note's comparisons run under the bound below.
                XCTAssertEqual(log.count, 10_000)
                XCTAssertEqual(Set(got.sequence), colliding.ids, "nothing lost")
                XCTAssertEqual(got.sequence.count, colliding.ids.count, "nothing twice")
                XCTAssertGreaterThan(colliding.collided, 0, "premise: the devices collided")
                XCTAssertFalse(got.orderCollisions.isEmpty, "premise: a note is open at the end")
                XCTAssertLessThanOrEqual(got.orderCollisions.count, 2)
            case "repeat-36":
                // A real chapter's worst repeat (the census's 36): the copy,
                // taken after moves and with its last paragraph unflushed,
                // shows the chapter once, in A's words.
                XCTAssertEqual(render(got), chapter.texts)
                XCTAssertEqual(got.paragraphs.count, chapter.texts.count)
            default:
                // Every repeated paragraph aliased: the screenplay once, in
                // order (words only: every twin's numbers are equal, so each
                // pairs in order).
                XCTAssertEqual(got.sequence, screenplay.order)
                XCTAssertEqual(got.paragraphs.count, screenplay.order.count)
            }
            XCTAssertEqual(cost.passes, 1, name)
            XCTAssertLessThanOrEqual(cost.changes, changes, name)
            XCTAssertLessThanOrEqual(cost.indexProbes, changes, name)
            // Every alignment step and its setup, per re-mint, is bounded by
            // the size it works on (copy + ids considered), up to the gap
            // LCS's 64 cells per paragraph and a log factor.
            let logSize = Int(log2(Double(max(cost.alignSize, 2)))) + 2
            XCTAssertLessThanOrEqual(cost.alignSetup, 3 * cost.alignSize, name)
            XCTAssertLessThanOrEqual(cost.alignSteps, (64 + 4 * logSize) * cost.alignSize, name)
            if !["all-old", "two devices apart"].contains(name) {
                XCTAssertGreaterThan(cost.alignSize, 0, "premise: \(name) aligned")
            }
            // Reading orders with an `arrangedFrom` (plan 2a Task 4): each
            // order line, its base and the arrangement standing once, each
            // id a placing line places once. The factor assumes the standing
            // arrangement and each open collision's two orders are about a
            // line's length (a chapter) and that open collisions stay few
            // (`ArrangementFoldTests.test_openCollisionsStayAtMostOnePerDevice`);
            // this log collides nowhere, so a colliding line's look-back
            // (`accountsFor`, at most 64 comparisons) is not in it.
            let orderEntries = log.reduce(0) { $0 + ($1.sequence?.count ?? 0) + ($1.arrangedFrom?.count ?? 0) }
            XCTAssertLessThanOrEqual(cost.orderSteps, 4 * orderEntries, name)
        }
        XCTAssertEqual(Deriver.deriveWithSequenceFallbackCounting(ops: screenplay.ops).1.copyParagraphs,
                       screenplay.order.count, "premise: the screenplay was re-minted whole")

        // The backstop.
        let clock = ContinuousClock()
        func seconds(_ d: Duration) -> Double {
            Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
        }
        for (name, log) in logs.prefix(2) {
            var legacy = Double.infinity, current = Double.infinity
            for _ in 0..<11 {
                legacy = min(legacy, seconds(clock.measure { _ = LegacyDeriver.deriveWithSequenceFallback(ops: log) }))
                current = min(current, seconds(clock.measure { _ = Deriver.deriveWithSequenceFallback(ops: log) }))
            }
            XCTAssertLessThanOrEqual(current / legacy, 4.0,
                "\(name): derive took \(current) s against today's \(legacy) s (best of 11)")
        }
        // Plan 2a Task 6: the arranged log (every order line carrying its
        // base) and two devices apart (the colliding path), each against
        // today's deriver over the same lines (which reads no base), with
        // its own ceiling. Measured 2026-12-14 near 4.6× and 11.8× in a
        // debug build (3.4× and 7.0× in release: 21 ms each); CI's runners
        // read about twice the dev machine's ratios (0071d65b), so each
        // ceiling is a little over twice its debug measure. Fix round 1, E:
        // the base is expanded from its difference inside the derive (the
        // decode it saves is larger), so the arranged log now measures near
        // 6.3× in debug and its ceiling is 14× (was 10×). Re-review M-N1:
        // a line that keeps its base is now placed from its record without
        // expanding it, which spares placing lines only; this log's order
        // lines arrange (moves, removals), so it re-measured 6.5–7.4× in
        // debug and the ceiling stays 14×.
        // These ceilings are loose on purpose: a wall clock on shared runners
        // is a backstop. The bound is `DeriveCost`'s step counts above,
        // exact and machine-independent (review M4).
        for (name, log, ceiling) in [("step-2, arranged", arranged.ops, 14.0), ("two devices apart", colliding.ops, 25.0)] {
            var legacy = Double.infinity, current = Double.infinity
            for _ in 0..<11 {
                legacy = min(legacy, seconds(clock.measure { _ = LegacyDeriver.deriveWithSequenceFallback(ops: log) }))
                current = min(current, seconds(clock.measure { _ = Deriver.deriveWithSequenceFallback(ops: log) }))
            }
            XCTAssertLessThanOrEqual(current / legacy, ceiling,
                "\(name): derive took \(current) s against today's \(legacy) s (best of 11)")
        }
    }

    /// A screenplay of 330 scenes: a slugline, action, `CUT TO:` on all but
    /// the last 30, a `* * *` every eleventh; then a whole re-mint of it.
    private func repeatedTextLog(rule: Int = ReMintAliasTests.positionRule) -> (ops: [Op], order: [String]) {
        var pairs: [(String, String)] = []
        var n = 0
        func add(_ text: String) { pairs.append((pid(n), text)); n += 1 }
        for scene in 0..<330 {
            add("INT. KITCHEN - DAY")
            add("Scene \(scene) happens.")
            if scene < 300 { add("CUT TO:") }
            if scene % 11 == 10 { add("* * *") }
        }
        let order = pairs.map(\.0)
        let copy = pairs.enumerated().map { (pid(20_000 + $0.offset), $0.element.1) }
        return ([line(1, .bootstrap, changes: pairs, seq: order, created: order),
                 reMint(2, copy, rule: rule),
                 line(3, device: "mac-b", seq: copy.map(\.0))], order)
    }

    /// A 400-paragraph chapter whose `* * *` repeats 36 times, 2,000 step-2
    /// lines of typing, moves and removals, then B's whole re-mint of it
    /// sorted after A moved two scenes, its last paragraph unflushed, and
    /// A's flush of that paragraph.
    private func thirtySixRepeatsLog() -> (ops: [Op], texts: [String]) {
        var rng = MembershipRNG(seed: 0x0162_0036)
        var order = (0..<400).map(pid)
        var text: [String: String] = [:]
        var latest: [String: Int] = [:]
        for (k, id) in order.enumerated() {
            text[id] = k % 11 == 10 && k / 11 < 36 ? "* * *" : prose(&rng)
            latest[id] = 1
        }
        var ops = [line(1, .bootstrap, changes: order.map { ($0, text[$0]!) }, seq: order, created: order)]
        var n = 1
        for _ in 0..<2_000 {
            n += 1
            switch Int.random(in: 0..<20, using: &rng) {
            case 0:
                let from = Int.random(in: 0..<(order.count - 8), using: &rng)
                let block = Array(order[from..<(from + 8)])
                order.removeSubrange(from..<(from + 8))
                order.insert(contentsOf: block, at: Int.random(in: 0...order.count, using: &rng))
                ops.append(line(n, seq: order))
            case 1 where order.count > 300:
                let at = Int.random(in: 0..<order.count, using: &rng)
                guard text[order[at]] != "* * *" else { continue }
                let id = order.remove(at: at)
                ops.append(line(n, seq: order, removed: [(id, latest[id]!)]))
            default:
                let id = order.randomElement(using: &rng)!
                guard text[id] != "* * *" else { continue }
                text[id] = typed(text[id]!, n, &rng); latest[id] = n
                ops.append(line(n, changes: [(id, text[id]!)]))
            }
        }
        // B copies the `.md` now; A types on in its last paragraph, unflushed.
        let last = order.last!
        var copyText = text
        copyText[last] = String(text[last]!.dropLast()) + " and on"
        let copy = order.enumerated().map { (pid(30_000 + $0.offset), copyText[$0.element]!) }
        // A moves two scenes before B opens the copy.
        for _ in 0..<2 {
            n += 1
            let from = Int.random(in: 0..<(order.count - 12), using: &rng)
            let block = Array(order[from..<(from + 12)])
            order.removeSubrange(from..<(from + 12))
            order.insert(contentsOf: block, at: Int.random(in: 0...order.count, using: &rng))
            ops.append(line(n, seq: order))
        }
        n += 1
        ops.append(reMint(n, copy))
        n += 1
        text[last] = String(text[last]!.dropLast()) + " and on, flushed."
        ops.append(line(n, changes: [(last, text[last]!)]))
        precondition(order.filter { text[$0] == "* * *" }.count == 36)
        return (ops, order.map { text[$0]! })
    }

    private static let alphabet = Array("0123456789abcdefghjkmnpqrstvwxyz")
    private func pid(_ n: Int) -> String {
        var v = n, out: [Character] = []
        for _ in 0..<4 { out.append(Self.alphabet[v & 31]); v >>= 5 }
        return String(out)
    }

    private static let words = ["the", "rain", "kept", "on", "falling", "as", "she", "walked", "home",
                                "through", "quiet", "streets", "and", "thought", "about", "what", "he", "said"]

    /// A paragraph of 8 to 120 words: the lengths real prose has.
    private func prose(_ rng: inout MembershipRNG) -> String {
        (0..<Int.random(in: 8...120, using: &rng)).map { _ in Self.words.randomElement(using: &rng)! }
            .joined(separator: " ") + "."
    }

    /// The paragraph with a word typed at its end.
    private func typed(_ text: String, _ n: Int, _ rng: inout MembershipRNG) -> String {
        String(text.dropLast()) + " " + Self.words.randomElement(using: &rng)! + " \(n)."
    }

    /// 20,000 old lines: a 500-paragraph bootstrap, typing bursts that each
    /// carry the whole order, Returns, deletions, and a quiet re-mint.
    private func longOldLog() -> [Op] {
        var rng = MembershipRNG(seed: 0x0162_c057)
        var order = (0..<500).map(pid)
        var next = 500
        var text: [String: String] = [:]
        for id in order { text[id] = prose(&rng) }
        var ops = [old(1, .bootstrap, changes: order.map { ($0, text[$0]!) }, seq: order)]
        for n in 2...20_000 {
            if n == 10_000 {
                let copy = order.prefix(50).enumerated().map { (pid(5000 + $0.offset), text[$0.element]!) }
                ops.append(old(n, .bootstrap, device: "mac-b", changes: copy, seq: copy.map(\.0)))
                continue
            }
            switch Int.random(in: 0..<20, using: &rng) {
            case 0:
                let id = pid(next); next += 1
                order.insert(id, at: Int.random(in: 0...order.count, using: &rng))
                text[id] = prose(&rng)
                ops.append(old(n, changes: [(id, text[id]!)], seq: order))
            case 1 where order.count > 100:
                order.remove(at: Int.random(in: 0..<order.count, using: &rng))
                ops.append(old(n, seq: order))
            default:
                let id = order.randomElement(using: &rng)!
                text[id] = typed(text[id]!, n, &rng)
                ops.append(old(n, changes: [(id, text[id]!)], seq: order))
            }
        }
        return ops
    }

    /// 20,000 step-2 lines: a 500-paragraph bootstrap, text-only typing,
    /// Returns that write an order, 500 witnessed removals, a 50-paragraph
    /// re-mint (45 copied, 5 new) and typing under its aliases.
    /// `op` at rule 5, recording that its order was arranged from `base`.
    /// **The order vouch costs no walk per deletion** (measurements item 3):
    /// a derive's `orderVouch` stands each deletion its own line witnesses in
    /// with the line that wrote the words it emptied, and once walked the
    /// whole log per such deletion (16.9 s at 100k lines in Release). A
    /// 20,000-line arranged log with about 1,000 such deletions derives
    /// within 3× of the same log with plain deletions witnessed by the line
    /// that wrote the words (no stand-in to find), best of 5 interleaved;
    /// and every stand-in
    /// is the one the walk finds.
    func test_ownWitnessedDeletionsCostNoWalkPerDeletion() {
        let own = ownDeletionLog(ownWitnessed: true), earlier = ownDeletionLog(ownWitnessed: false)
        let got = Deriver.deriveWithSequenceFallback(ops: own)
        XCTAssertEqual(got.sequence, Deriver.deriveWithSequenceFallback(ops: earlier).sequence, "premise: one page")
        let removed = got.orderVouch?.removed ?? []
        let stoodIn = removed.filter { $0.witness != $0.line }
        XCTAssertGreaterThan(stoodIn.count, 900, "premise: ~1,000 deletions stood in by an earlier line")
        let byId = Dictionary(own.map { ($0.opId, $0) }, uniquingKeysWith: { a, _ in a })
        for r in removed.enumerated().filter({ $0.offset % 25 == 0 }).map(\.element) {
            let line = byId[r.line]!
            XCTAssertEqual(r.witness, Op.VouchedRemoval.standInWitness(line.opId, line: line, paragraph: r.paragraphId,
                                                                      ops: own, root: { $0 }),
                           "the walk's stand-in, \(r.paragraphId)")
        }
        let clock = ContinuousClock()
        func seconds(_ d: Duration) -> Double {
            Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
        }
        var base = Double.infinity, current = Double.infinity
        for _ in 0..<5 {
            base = min(base, seconds(clock.measure { _ = Deriver.deriveWithSequenceFallback(ops: earlier) }))
            current = min(current, seconds(clock.measure { _ = Deriver.deriveWithSequenceFallback(ops: own) }))
        }
        XCTAssertLessThanOrEqual(current / base, 3.0,
            "own-witnessed deletions: derive took \(current) s against \(base) s without stand-ins (best of 5)")
    }

    /// 20,000 arranged lines over a 500-paragraph chapter: typing, an
    /// addition every 16th line and a deletion every 19th (about 1,050), each
    /// deletion emptying the paragraph over the words standing (its change's
    /// `prior`) and witnessed by its own line or, for the baseline, a plain
    /// deletion witnessed by the line that wrote those words.
    private func ownDeletionLog(ownWitnessed: Bool) -> [Op] {
        var rng = MembershipRNG(seed: 0x00d0_0001)
        var order = (0..<500).map(pid)
        var latest: [String: Int] = [:]
        var text: [String: String] = [:]
        for id in order { latest[id] = 1; text[id] = prose(&rng) }
        var next = 500
        var ops = [recording(line(1, .bootstrap, changes: order.map { ($0, text[$0]!) }, seq: order, created: order),
                             from: [])]
        for n in 2...20_000 {
            if n % 19 == 0, order.count > 50 {
                let before = order
                let id = order.remove(at: Int.random(in: 0..<order.count, using: &rng))
                ops.append(Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
                              device: "mac-a", session: "s", kind: .typingBurst,
                              changes: ownWitnessed ? [Op.ParagraphChange(paragraphId: id, prior: text[id]!, next: "")] : [],
                              sequence: order,
                              removed: [Op.Removal(paragraphId: id, witness: ownWitnessed ? u(n) : u(latest[id]!))],
                              orderRule: Op.currentOrderRule, arrangedFrom: before))
                latest[id] = nil
            } else if n % 16 == 0 {
                let before = order
                let id = pid(next); next += 1
                order.insert(id, at: Int.random(in: 0...order.count, using: &rng))
                text[id] = prose(&rng); latest[id] = n
                ops.append(recording(line(n, changes: [(id, text[id]!)], seq: order, created: [id]), from: before))
            } else {
                let id = order.randomElement(using: &rng)!
                text[id] = typed(text[id]!, n, &rng); latest[id] = n
                ops.append(line(n, changes: [(id, text[id]!)]))
            }
        }
        return ops
    }

    private func recording(_ op: Op, from base: [String]) -> Op {
        Op(opId: op.opId, docId: op.docId, at: op.at, device: op.device, session: op.session, kind: op.kind,
           changes: op.changes, sequence: op.sequence, removed: op.removed, orderRule: Op.currentOrderRule,
           created: op.created, restored: op.restored, arrangedFrom: base)
    }

    /// Two Macs, each moving and adding from its own view of a 500-paragraph
    /// chapter, every order line recording its base; every 2,500 lines
    /// both take in the whole log. `collided` counts the stretches in which
    /// a sync found both devices had moved.
    private func collidingLog() -> (ops: [Op], ids: Set<String>, collided: Int) {
        var rng = MembershipRNG(seed: 0x0004_c011)
        let start = (0..<500).map(pid)
        var text: [String: String] = [:]
        for id in start { text[id] = prose(&rng) }
        var ops = [line(1, .bootstrap, changes: start.map { ($0, text[$0]!) }, seq: start, created: start)]
        var view = ["mac-a": start, "mac-b": start]
        var moved: Set<String> = []
        var collided = 0
        var next = 500
        for n in 2...10_000 {
            if n % 2500 == 0 {
                if moved.count == 2 { collided += 1 }
                moved = []
                let page = Deriver.derive(ops: ops).sequence
                view = ["mac-a": page, "mac-b": page]
            }
            let device = Bool.random(using: &rng) ? "mac-a" : "mac-b"
            let before = view[device]!
            var order = before
            switch Int.random(in: 0..<40, using: &rng) {
            case 1:
                let id = pid(next); next += 1
                order.insert(id, at: Int.random(in: 0...order.count, using: &rng))
                text[id] = prose(&rng)
                ops.append(recording(line(n, device: device, changes: [(id, text[id]!)], seq: order, created: [id]),
                                     from: before))
            case 3:
                let id = order.remove(at: Int.random(in: 0..<order.count, using: &rng))
                order.insert(id, at: Int.random(in: 0...order.count, using: &rng))
                ops.append(recording(line(n, device: device, seq: order), from: before))
                moved.insert(device)
            default:
                let id = order.randomElement(using: &rng)!
                text[id] = typed(text[id]!, n, &rng)
                ops.append(line(n, device: device, changes: [(id, text[id]!)]))
            }
            view[device] = order
        }
        return (ops, Set((0..<next).map(pid)), collided)
    }

    /// `arranged`: every order line records the order it started from
    /// (rule 5, plan 2a Task 4), and one line in forty moves a paragraph.
    private func longStep2Log(arranged: Bool = false) -> (ops: [Op], order: [String], text: [String: String]) {
        var rng = MembershipRNG(seed: 0x0162_57e2)
        var order = (0..<500).map(pid)
        var latest: [String: Int] = [:]
        var text: [String: String] = [:]
        for id in order { latest[id] = 1; text[id] = prose(&rng) }
        var next = 500
        var ops = [line(1, .bootstrap, changes: order.map { ($0, text[$0]!) }, seq: order, created: order)]
        var removals = 0
        var aliases: [(alias: String, original: String)] = []
        for n in 2...20_000 {
            if n == 10_000 {
                var copy = order.prefix(45).enumerated().map { (pid(5000 + $0.offset), text[$0.element]!) }
                aliases = zip(copy.map(\.0), order.prefix(45)).map { ($0, $1) }
                let copyOnly = (0..<5).map { pid(5100 + $0) }
                for id in copyOnly {
                    text[id] = "Copy only. " + prose(&rng); latest[id] = n
                    copy.append((id, text[id]!))
                }
                ops.append(reMint(n, copy))
                // Both Macs, synced, now show the copy's own paragraphs after
                // Alpha's aliased neighbours; later orders name them.
                order.insert(contentsOf: copyOnly, at: 45)
                continue
            }
            let roll = Int.random(in: 0..<40, using: &rng)
            if n % 39 == 0 && removals < 500 {
                let before = order
                let id = order.remove(at: Int.random(in: 0..<order.count, using: &rng))
                let removal = line(n, seq: order, removed: [(id, latest[id]!)])
                ops.append(arranged ? recording(removal, from: before) : removal)
                latest[id] = nil
                removals += 1
            } else if roll == 1 {
                let before = order
                let id = pid(next); next += 1
                order.insert(id, at: Int.random(in: 0...order.count, using: &rng))
                text[id] = prose(&rng); latest[id] = n
                let addition = line(n, changes: [(id, text[id]!)], seq: order, created: [id])
                ops.append(arranged ? recording(addition, from: before) : addition)
            } else if arranged, roll == 3 {
                let before = order
                let id = order.remove(at: Int.random(in: 0..<order.count, using: &rng))
                order.insert(id, at: Int.random(in: 0...order.count, using: &rng))
                ops.append(recording(line(n, seq: order), from: before))
            } else if n > 10_000, roll == 2, let a = aliases.randomElement(using: &rng), latest[a.original] != nil {
                text[a.original] = typed(text[a.original]!, n, &rng); latest[a.original] = n
                ops.append(line(n, device: "mac-b", changes: [(a.alias, text[a.original]!)]))
            } else {
                let id = order.randomElement(using: &rng)!
                text[id] = typed(text[id]!, n, &rng); latest[id] = n
                ops.append(line(n, changes: [(id, text[id]!)]))
            }
        }
        precondition(removals == 500)
        return (ops, order, text)
    }
}

private extension Deriver.DerivedState {
    func withLatestChange(_ l: [String: String]) -> Deriver.DerivedState {
        Deriver.DerivedState(paragraphs: paragraphs, sequence: sequence, latestChange: l)
    }
}

// MARK: - Vouched ids (recorded, not guessed, plan 2a Task 5)

/// Edit Anyway's re-mint reuses a render companion's ids and VOUCHES for
/// each (`Op.vouched`): the id is the original's own, and its words are the
/// words the witness line (the renderer's `latestChange`) gave it. The fold
/// reads a vouched id's words as if its witness line had arrived, at the
/// witness's place in the sorted log: so a partial delivery shows the words
/// the writer was looking at, never older ones; the whole history arriving
/// changes nothing visible; a newer line arriving out of order wins. A
/// reused anchor with no vouch (every released build's) keeps today's rule
/// (`test_aReusedAnchorNeverAppliesTheSnapshotsWords`,
/// `test_aReusedAnchorAheadOfTheArrivedHistoryIsNotApplied`, untouched).
extension ReMintAliasTests {

    /// A's step-2 bootstrap at `u(1)`: aaaa "Alpha." bbbb "Bravo." cccc "Charlie.".
    private func aBootstrap() -> Op { original() }

    /// A told typing line on `aaaa` from `prior` to `next`.
    private func aTypes(_ n: Int, _ prior: String, _ next: String, device: String = "mac-a",
                        id: String = "aaaa") -> Op {
        Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
           device: device, session: "s", kind: .typingBurst,
           changes: [Op.ParagraphChange(paragraphId: id, prior: prior, next: next)],
           orderRule: Op.currentOrderRule)
    }

    /// E's Edit Anyway: a rule-5 bootstrap over `texts` (aaaa, bbbb, cccc),
    /// every id reused from the companion and vouched for with `witnesses`
    /// (nil: the line carries no vouch for it, as every released build's).
    private func editAnyway(_ n: Int, _ texts: [String], witnesses: [Int?], device: String = "mac-e",
                            ids: [String] = ["aaaa", "bbbb", "cccc"], priors: [Op.Vouch.Prior?]? = nil) -> Op {
        let priors = priors ?? Array(repeating: nil, count: ids.count)
        let vouched = ids.indices.compactMap { i in
            witnesses[i].map { Op.Vouch(paragraphId: ids[i], witness: u($0), prior: priors[i]) }
        }
        return Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)),
                  device: device, session: "s", kind: .bootstrap,
                  changes: zip(ids, texts).map { Op.ParagraphChange(paragraphId: $0, prior: nil, next: $1) },
                  sequence: ids, orderRule: Op.currentOrderRule, created: ids,
                  vouched: vouched.isEmpty ? nil : vouched)
    }

    /// Every order of `ops` (the derive sorts; the fold must not care).
    private func everyOrder(_ ops: [Op]) -> [[Op]] {
        guard ops.count > 1 else { return [ops] }
        return ops.indices.flatMap { i -> [[Op]] in
            var rest = ops
            let first = rest.remove(at: i)
            return everyOrder(rest).map { [first] + $0 }
        }
    }

    private func assertPage(_ ops: [Op], _ page: [String], replaced: [String] = [], _ what: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        // One failure per call is enough to read: the derive sorts, so every
        // order answers alike or the first that differs says so.
        for order in everyOrder(ops) {
            for derive in both {
                let s = derive(order)
                let got = (render(s), s.unmatchedCopies.map(\.paragraphId), s.replaced.map(\.replacedText))
                guard got.0 != page || !got.1.isEmpty || got.2 != replaced else { continue }
                XCTAssertEqual(got.0, page, "\(what) (order \(order.map { $0.opId.suffix(2) }))", file: file, line: line)
                XCTAssertEqual(got.1, [], "\(what): a vouched id is the original's own, never a copy",
                               file: file, line: line)
                XCTAssertEqual(got.2, replaced, "\(what): the replaced versions", file: file, line: line)
                return
            }
        }
    }

    /// The whole-branch review's I1 sketch: A's history reaches E without the
    /// line that wrote "Alpha, more." (the companion's witness). E's page
    /// keeps the words it showed.
    func test_aVouchedIdShowsItsWordsWhileItsWitnessIsMissing() {
        let e = editAnyway(3, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [2, 1, 1])
        assertPage([aBootstrap(), e], ["Alpha, more.", "Bravo.", "Charlie."], "the witness missing")
        XCTAssertEqual(Deriver.derive(ops: [aBootstrap(), e]).latestChange["aaaa"], u(3),
                       "the line holding the words on this device is the re-mint")
        assertPage([e], ["Alpha, more.", "Bravo.", "Charlie."], "nothing of A's history handed")
    }

    /// The witness arrives: the vouch steps aside and the root's own history
    /// decides, which shows the same words.
    func test_aVouchedIdDefersToItsWitnessOnceHanded() {
        let w = aTypes(2, "Alpha.", "Alpha, more.")
        let e = editAnyway(3, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [2, 1, 1])
        assertPage([aBootstrap(), w, e], ["Alpha, more.", "Bravo.", "Charlie."], "the whole history")
        XCTAssertEqual(Deriver.derive(ops: [aBootstrap(), w, e]).latestChange["aaaa"], u(2))
        assertPage([w, e], ["Alpha, more.", "Bravo.", "Charlie."], "the witness without the root's creation")
    }

    /// A's segment holding the witness has not arrived; A's NEWER segment
    /// has. The newer words win, whether the newer line sorts before or
    /// after E's re-mint, and no version is said replaced (its writer had
    /// the vouched words in front of it).
    func test_aVouchedIdNeverStandsOverANewerLine() {
        let e = editAnyway(5, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [2, 1, 1])
        for (what, newer) in [("before the re-mint", aTypes(3, "Alpha, more.", "Alpha, newest.")),
                              ("after the re-mint", aTypes(7, "Alpha, more.", "Alpha, newest."))] {
            assertPage([aBootstrap(), newer, e], ["Alpha, newest.", "Bravo.", "Charlie."], "newer line \(what)")
            assertPage([aBootstrap(), aTypes(2, "Alpha.", "Alpha, more."), newer, e],
                       ["Alpha, newest.", "Bravo.", "Charlie."], "newer line \(what), whole")
        }
    }

    /// The released rule, beside it: a rule-5 bootstrap that reuses an id
    /// without a vouch (Bootstrap's seed path; the phone and Bootstrap stamp
    /// rule 5 with no record) never applies its words.
    func test_anUnvouchedReusedAnchorIsUnchanged() {
        let e = editAnyway(3, ["Alpha, more.", "Bravo, other.", "Charlie."], witnesses: [nil, nil, nil])
        XCTAssertNil(e.vouched, "premise: no record")
        assertPage([aBootstrap(), e], ["Alpha.", "Bravo.", "Charlie."], "no vouch: the original's words")
        assertPage([aBootstrap(), aTypes(2, "Bravo.", "Bravo, newer.", id: "bbbb"), e],
                   ["Alpha.", "Bravo, newer.", "Charlie."], "no vouch: never over newer words")
    }

    /// E types in a vouched paragraph before A's history arrives (its prior
    /// is the vouched words). It stands, unnoted, while the witness is
    /// missing and once it lands; a newer line of A's that E never saw is
    /// said replaced by E's typing, in either place.
    func test_typingInAVouchedParagraphBeforeTheHistory() {
        let e = editAnyway(5, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [2, 1, 1])
        let t = aTypes(6, "Alpha, more.", "Alpha, more, typed on E.", device: "mac-e")
        let w = aTypes(2, "Alpha.", "Alpha, more.")
        let typed = ["Alpha, more, typed on E.", "Bravo.", "Charlie."]
        assertPage([aBootstrap(), e, t], typed, "the witness missing")
        assertPage([aBootstrap(), w, e, t], typed, "the witness handed")
        assertPage([e, t], typed, "nothing of A's")
        let newer = aTypes(3, "Alpha, more.", "Alpha, newest.")
        assertPage([aBootstrap(), newer, e, t], typed, replaced: ["Alpha, newest."], "A's unseen newer line, witness missing")
        assertPage([aBootstrap(), w, newer, e, t], typed, replaced: ["Alpha, newest."], "A's unseen newer line, whole")
        let later = aTypes(7, "Alpha, more.", "Alpha, later.")
        assertPage([aBootstrap(), e, t, later], ["Alpha, later.", "Bravo.", "Charlie."],
                   replaced: ["Alpha, more, typed on E."], "A's later line, unseen by E's typing, witness missing")
        assertPage([aBootstrap(), w, e, t, later], ["Alpha, later.", "Bravo.", "Charlie."],
                   replaced: ["Alpha, more, typed on E."], "the same, whole")
    }

    /// A paragraph A added after its bootstrap (its creating line, the
    /// witness, has not arrived) and that repeats another's words (`CUT
    /// TO:`): E's vouch keeps it the original's own, never a copy aligned
    /// onto the look-alike (one `CUT TO:` would leave the page) nor said
    /// "may appear twice"; when the line arrives nothing changes.
    func test_aVouchedIdWhoseCreationHasNotArrived() {
        let a = line(1, .bootstrap, changes: [("aaaa", "Alpha."), ("cccc", "CUT TO:")],
                     seq: ["aaaa", "cccc"], created: ["aaaa", "cccc"], rule: Op.currentOrderRule)
        let added = Op(opId: u(2), docId: "d_test", at: Date(timeIntervalSince1970: 2), device: "mac-a",
                       session: "s", kind: .typingBurst,
                       changes: [Op.ParagraphChange(paragraphId: "dddd", prior: nil, next: "CUT TO:")],
                       sequence: ["aaaa", "dddd", "cccc"], orderRule: Op.currentOrderRule, created: ["dddd"])
        let e = editAnyway(3, ["Alpha.", "CUT TO:", "CUT TO:"], witnesses: [1, 2, 1],
                           ids: ["aaaa", "dddd", "cccc"])
        assertPage([a, e], ["Alpha.", "CUT TO:", "CUT TO:"], "the creating line missing")
        assertPage([a, added, e], ["Alpha.", "CUT TO:", "CUT TO:"], "whole")
        for history in [[a, e], [a, added, e]] {
            XCTAssertEqual(Deriver.derive(ops: history).sequence, ["aaaa", "dddd", "cccc"], "in the copy's place")
        }
    }

    /// **The stand-in is judged as its witness will be** (the lead's ruling 2,
    /// hole 2). Phone P typed "Alpha, P." over "Alpha." before A's witness W
    /// ("Alpha, more.", prior "Alpha.": A never saw P's words) and E has P's
    /// line but not W: E's page shows the vouched words AND tells P's, at
    /// once, as the whole history will; the record is keyed on W's opId, so
    /// its note keeps its id (and an answer) when W arrives (ruling 5).
    func test_unseenWordsBeforeTheWitnessAreToldWhileItIsMissing() {
        let x = aTypes(2, "Alpha.", "Alpha, P.", device: "phone-p")
        let w = aTypes(3, "Alpha.", "Alpha, more.")
        let e = editAnyway(5, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [3, 1, 1],
                           priors: [.init(text: "Alpha."), nil, nil])
        let page = ["Alpha, more.", "Bravo.", "Charlie."]
        assertPage([aBootstrap(), x, e], page, replaced: ["Alpha, P."], "the witness missing")
        assertPage([aBootstrap(), x, w, e], page, replaced: ["Alpha, P."], "whole")
        for history in [[aBootstrap(), x, e], [aBootstrap(), x, w, e]] {
            let r = Deriver.derive(ops: history).replaced
            XCTAssertEqual(r.map(\.replaced), [u(2)], "P's line wrote the replaced words")
            XCTAssertEqual(r.map(\.replacedBy), [u(3)], "W replaced them, in either state: the note's id holds")
        }
        // A line after W that never saw it (P again, over "Alpha."): it
        // replaces the vouched words, keyed on W as it will be.
        let z = aTypes(6, "Alpha.", "Alpha, Z.", device: "phone-p")
        assertPage([aBootstrap(), z, e], ["Alpha, Z.", "Bravo.", "Charlie."], replaced: ["Alpha, more."],
                   "a later unseen line, the witness missing")
        for history in [[aBootstrap(), z, e], [aBootstrap(), w, z, e]] {
            XCTAssertEqual(Deriver.derive(ops: history).replaced.map(\.replaced), [u(3)],
                           "the vouched words are W's, in either state")
        }
        XCTAssertEqual(Deriver.derive(ops: [aBootstrap(), z, e]).latestChange["aaaa"], u(6))
        XCTAssertEqual(Deriver.derive(ops: [aBootstrap(), x, e]).latestChange["aaaa"], u(5),
                       "the Mac's look-ups get the handed line standing in for W")
    }

    /// **The stand-in shows what the whole history shows** (the lead's ruling
    /// 1's stop condition; fix round 1: review I1 and M6). For every subset
    /// of up to four of the other lines, and all of them, in three input
    /// orders, under both derives, the history without W gives the page, the
    /// copies and the replaced versions (by text and by id) that the same
    /// history plus W gives. W is each of: a told typing change, a told
    /// revert, a return carrying `restored`, and a checkpoint revert that
    /// brought the paragraph back; every W also carries the order as it
    /// stood (as every burst does), and E vouches it as the render's order
    /// (Task 5b; the move, removal, join and split axes are
    /// `VouchedOrderTests.test_theOrderStandInShowsWhatTheWholeHistoryShows`).
    /// E's vouches are made by `Op.Vouch.rendered`, the Mac's own function.
    func test_theStandInShowsWhatTheWholeHistoryShows() {
        let order = ["aaaa", "bbbb", "cccc"]
        let kinds: [(String, OpKind, [String]?)] = [
            ("told change", .typingBurst, nil), ("told revert", .checkpointRestore, nil),
            ("return", .typingBurst, ["aaaa"]), ("restoring revert", .checkpointRestore, ["aaaa"])]
        for (name, kind, restored) in kinds {
            let w = Op(opId: u(4), docId: "d_test", at: Date(timeIntervalSince1970: 4), device: "mac-a",
                       session: "s", kind: kind,
                       changes: [Op.ParagraphChange(paragraphId: "aaaa", prior: "Alpha.", next: "Alpha, more.")],
                       sequence: order, orderRule: Op.currentOrderRule, restored: restored)
            func vouches(_ witnessOfA: Op) -> [Op.Vouch] {
                [Op.Vouch.rendered("aaaa", root: "aaaa", latest: witnessOfA, aliases: [:]),
                 Op.Vouch.rendered("bbbb", root: "bbbb", latest: aBootstrap(), aliases: [:]),
                 Op.Vouch.rendered("cccc", root: "cccc", latest: aBootstrap(), aliases: [:])]
            }
            func bootstrap(_ n: Int, _ device: String) -> Op {
                Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)), device: device,
                   session: "s", kind: .bootstrap,
                   changes: zip(order, ["Alpha, more.", "Bravo.", "Charlie."]).map {
                       Op.ParagraphChange(paragraphId: $0, prior: nil, next: $1) },
                   sequence: order, orderRule: Op.currentOrderRule, created: order, vouched: vouches(w),
                   vouchedOrder: Op.VouchedOrder(witness: w.opId, device: w.device))
            }
            let e = bootstrap(20, "mac-e")
            XCTAssertEqual(e.vouched?.first?.isRestoring, restored != nil, "premise (\(name)): the vouch says W restores")
            func removal(_ n: Int, _ device: String, witness: Int, into: String? = nil, guess: Bool = false,
                         changes: [Op.ParagraphChange] = [], seq: [String] = ["bbbb", "cccc"]) -> Op {
                Op(opId: u(n), docId: "d_test", at: Date(timeIntervalSince1970: TimeInterval(n)), device: device,
                   session: "s", kind: .typingBurst, changes: changes, sequence: seq,
                   removed: [Op.Removal(paragraphId: "aaaa", witness: u(witness), into: into, guess: guess)],
                   orderRule: Op.currentOrderRule)
            }
            let split = Op(opId: u(13), docId: "d_test", at: Date(timeIntervalSince1970: 13), device: "mac-a",
                           session: "s", kind: .typingBurst,
                           changes: [Op.ParagraphChange(paragraphId: "aaaa", prior: "Alpha, more.", next: "Alpha,"),
                                     Op.ParagraphChange(paragraphId: "dddd", prior: nil, next: "more.")],
                           sequence: ["aaaa", "dddd", "bbbb", "cccc"], orderRule: Op.currentOrderRule,
                           created: ["dddd"], splits: [Op.SplitRecord(from: "aaaa", into: "dddd")])
            let others: [Op] = [
                aBootstrap(),
                aTypes(2, "Alpha.", "Alpha, P.", device: "phone-p"),        // P, unseen by W, before it
                removal(3, "mac-a", witness: 1),                              // A's removal before W
                aTypes(6, "Alpha, more.", "Alpha, most."),                    // A after W
                aTypes(7, "Alpha.", "Alpha, Z.", device: "phone-p"),          // P, unseen, after W
                removal(8, "mac-a", witness: 4),                              // A's removal witnessed by W
                aTypes(10, "Alpha, P.", "Alpha.", device: "phone-p"),         // P takes its words back
                removal(11, "phone-p", witness: 4, guess: true),              // a guessed removal naming W
                removal(12, "mac-a", witness: 4, into: "bbbb",                // a join witnessed by W
                        changes: [Op.ParagraphChange(paragraphId: "bbbb", prior: "Bravo.", next: "Alpha, more. Bravo.")],
                        seq: ["bbbb", "cccc"]),
                split,                                                        // a split of W's words
                aTypes(21, "Alpha, more.", "Alpha, typed on E.", device: "mac-e"), // E's own typing
                bootstrap(23, "mac-f")]                                       // a second Edit Anyway
            func seen(_ ops: [Op], _ derive: ([Op]) -> Deriver.DerivedState) -> String {
                let s = derive(ops)
                return "\(render(s)) copies \(s.unmatchedCopies.map(\.paragraphId)) replaced "
                    + "\(s.replaced.map { [$0.paragraphId, $0.replacedText, $0.replaced, $0.replacedBy] })"
            }
            var failures = 0
            for mask in 0..<(1 << others.count) where mask.nonzeroBitCount <= 4 || mask == (1 << others.count) - 1 {
                let handed = others.indices.filter { mask & (1 << $0) != 0 }.map { others[$0] } + [e]
                for o in [handed, Array(handed.reversed()), Array(handed.dropFirst() + handed.prefix(1))] {
                    for derive in both where failures < 3 {
                        let partial = seen(o, derive), whole = seen(o + [w], derive)
                        if partial != whole {
                            failures += 1
                            XCTFail("\(name), handed \(handed.map { $0.opId.suffix(2) }):\n without W \(partial)\n with W    \(whole)")
                        }
                    }
                }
            }
        }
    }

    /// Review I1: A deleted the paragraph, then brought it back (W, a return
    /// carrying `restored`); E has the deletion but not W. E's page keeps the
    /// paragraph, as the `.md` the writer saw did, and W's arrival moves nothing.
    func test_aWitnessThatBroughtTheParagraphBackKeepsItOnThePage() {
        let deletion = Op(opId: u(2), docId: "d_test", at: Date(timeIntervalSince1970: 2), device: "mac-a",
                          session: "s", kind: .typingBurst, changes: [], sequence: ["bbbb", "cccc"],
                          removed: [Op.Removal(paragraphId: "aaaa", witness: u(1))], orderRule: Op.currentOrderRule)
        for kind in [OpKind.typingBurst, .checkpointRestore] {
            let w = Op(opId: u(3), docId: "d_test", at: Date(timeIntervalSince1970: 3), device: "mac-a",
                       session: "s", kind: kind,
                       changes: [Op.ParagraphChange(paragraphId: "aaaa", prior: "Alpha.", next: "Alpha.")],
                       sequence: ["aaaa", "bbbb", "cccc"], orderRule: Op.currentOrderRule, restored: ["aaaa"])
            let e = editAnyway(5, ["Alpha.", "Bravo.", "Charlie."], witnesses: [3, 1, 1])
            let vouched = Op(opId: e.opId, docId: e.docId, at: e.at, device: e.device, session: e.session,
                             kind: e.kind, changes: e.changes, sequence: e.sequence, orderRule: e.orderRule,
                             created: e.created,
                             vouched: [Op.Vouch.rendered("aaaa", root: "aaaa", latest: w, aliases: [:])]
                                + (e.vouched ?? []).dropFirst())
            assertPage([aBootstrap(), deletion, vouched], ["Alpha.", "Bravo.", "Charlie."], "\(kind): the witness missing")
            assertPage([aBootstrap(), deletion, w, vouched], ["Alpha.", "Bravo.", "Charlie."], "\(kind): whole")
        }
    }

    /// Review M1: E vouches `aaaa` under W and F vouches `bbbb` under the same
    /// W, leaving `aaaa` unnamed (its words were pending on F's renderer):
    /// each paragraph's `latestChange` is the bootstrap that vouched for IT.
    func test_twoEditAnywaysVouchingOneWitnessForDifferentParagraphs() {
        let w = Op(opId: u(3), docId: "d_test", at: Date(timeIntervalSince1970: 3), device: "mac-a",
                   session: "s", kind: .typingBurst,
                   changes: [Op.ParagraphChange(paragraphId: "aaaa", prior: "Alpha.", next: "Alpha, more."),
                             Op.ParagraphChange(paragraphId: "bbbb", prior: "Bravo.", next: "Bravo, more.")],
                   orderRule: Op.currentOrderRule)
        let e = editAnyway(5, ["Alpha, more.", "Bravo, more.", "Charlie."], witnesses: [3, nil, 1])
        let f = editAnyway(6, ["Alpha, more.", "Bravo, more.", "Charlie."], witnesses: [nil, 3, 1], device: "mac-f")
        let s = Deriver.derive(ops: [aBootstrap(), e, f])
        XCTAssertEqual(s.latestChange["aaaa"], u(5), "E stands in for W as aaaa's line, not F")
        XCTAssertEqual(s.latestChange["bbbb"], u(6), "F stands in for W as bbbb's line")
        XCTAssertEqual(Deriver.derive(ops: [aBootstrap(), w, e, f]).latestChange["aaaa"], u(3), "W handed: W")
    }

    /// **Absences are vouched** (review I3, the project owner's ruling of
    /// 2026-12-14; Task 5b). A joined `bbbb` into `aaaa` (W); E has A's
    /// bootstrap but not W: E's re-mint vouches the render's order and W's
    /// join, so E's page is the `.md`'s, and W's arrival changes nothing.
    /// The shapes, third devices, the writer's typing and skew are
    /// `VouchedOrderTests`.
    func test_anAbsenceIsVouched_aJoinedParagraphIsOffThePageBeforeItsLineArrives() {
        let w = Op(opId: u(3), docId: "d_test", at: Date(timeIntervalSince1970: 3), device: "mac-a",
                   session: "s", kind: .typingBurst,
                   changes: [Op.ParagraphChange(paragraphId: "aaaa", prior: "Alpha.", next: "Alpha. Bravo.")],
                   sequence: ["aaaa", "cccc"],
                   removed: [Op.Removal(paragraphId: "bbbb", witness: u(1), into: "aaaa")],
                   orderRule: Op.currentOrderRule)
        let unvouched = editAnyway(5, ["Alpha. Bravo.", "Charlie."], witnesses: [3, 1], ids: ["aaaa", "cccc"],
                                   priors: [.init(text: "Alpha."), nil])
        let e = Op(opId: unvouched.opId, docId: unvouched.docId, at: unvouched.at, device: unvouched.device,
                   session: unvouched.session, kind: unvouched.kind, changes: unvouched.changes,
                   sequence: unvouched.sequence, orderRule: unvouched.orderRule, created: unvouched.created,
                   vouched: unvouched.vouched,
                   vouchedOrder: Op.VouchedOrder(witness: u(3), device: "mac-a", removed: [
                       Op.VouchedRemoval(paragraph: "bbbb", line: u(3), witness: u(1), into: "aaaa")]))
        assertPage([aBootstrap(), e], ["Alpha. Bravo.", "Charlie."], "W missing")
        assertPage([aBootstrap(), w, e], ["Alpha. Bravo.", "Charlie."], "W arrived")
        assertPage([aBootstrap(), unvouched], ["Alpha. Bravo.", "Bravo.", "Charlie."],
                   "a re-mint with no record: as before, bbbb shows until W arrives")
    }

    /// **A skewed creation after the writer's typing is held off** (review
    /// I2; the lead's I2' rule, a lineage rule that never reads the vouch).
    /// A's clock is ahead: A creates `dddd` "CUT TO:" at u10; E opened at u5
    /// (vouching it under u10) and typed "CUT TO: x" over those words at u6.
    /// The creation folds onto a slot whose standing words were typed on top
    /// of exactly its words, so it is held off, unsaid, on every device: with
    /// E's bootstrap or without it, with W or without it, in every order.
    func test_aSkewedCreationAfterTheWritersTypingIsHeldOff() {
        let order = ["aaaa", "bbbb", "cccc", "dddd"]
        let create = Op(opId: u(10), docId: "d_test", at: Date(timeIntervalSince1970: 10), device: "mac-a",
                        session: "s", kind: .typingBurst,
                        changes: [Op.ParagraphChange(paragraphId: "dddd", prior: nil, next: "CUT TO:")],
                        sequence: order, orderRule: Op.currentOrderRule, created: ["dddd"])
        let e = editAnyway(5, ["Alpha.", "Bravo.", "Charlie.", "CUT TO:"], witnesses: [1, 1, 1, 10], ids: order)
        let typed = aTypes(6, "CUT TO:", "CUT TO: x", device: "mac-e", id: "dddd")
        let page = ["Alpha.", "Bravo.", "Charlie.", "CUT TO: x"]
        assertPage([aBootstrap(), e, typed], page, "W missing")
        assertPage([aBootstrap(), e, typed, create], page, "W arrived, E's bootstrap held")
        assertPage([aBootstrap(), typed, create], page, "W arrived, E's bootstrap not held")
        // Skew with no Edit Anyway at all: the typing was on words a line it
        // had (another way) and the creation arrives after it.
        let ownCreation = Op(opId: u(3), docId: "d_test", at: Date(timeIntervalSince1970: 3), device: "mac-e",
                             session: "s", kind: .typingBurst,
                             changes: [Op.ParagraphChange(paragraphId: "dddd", prior: nil, next: "CUT TO:")],
                             sequence: order, orderRule: Op.currentOrderRule, created: ["dddd"])
        assertPage([aBootstrap(), ownCreation, typed, create], page, "vouch-free: E's own creation, then A's skewed one")

        // The control: standing words NOT typed on top of the creation's (a
        // different prior): the creation folds as today, over them, unsaid.
        let elsewhere = aTypes(6, "SMASH CUT:", "SMASH CUT: x", device: "mac-e", id: "dddd")
        assertPage([aBootstrap(), elsewhere, create], ["Alpha.", "Bravo.", "Charlie.", "CUT TO:"],
                   "control: another prior, the creation folds as before")

        // The invariant for this case: P's later line on dddd (it saw "CUT
        // TO:"), with or without E's bootstrap, with or without W: the page
        // never depends on holding E's bootstrap once W is held, nor on W
        // once E's bootstrap is held.
        let p = aTypes(12, "CUT TO:", "CUT TO: P.", device: "phone-p", id: "dddd")
        let others = [typed, p]
        for mask in 0..<(1 << others.count) {
            let lines = [aBootstrap()] + others.indices.filter { mask & (1 << $0) != 0 }.map { others[$0] }
            for derive in both {
                let withBoth = render(derive(lines + [e, create]))
                XCTAssertEqual(render(derive(lines + [create])), withBoth,
                               "W held: E's bootstrap does not matter (\(lines.map { $0.opId.suffix(2) }))")
                if mask & 1 != 0 {
                    XCTAssertEqual(render(derive(lines + [e])), withBoth,
                                   "E's bootstrap held: W does not matter (\(lines.map { $0.opId.suffix(2) }))")
                }
            }
        }
    }

    /// The rule's edge: a told witness (P2) is unchanged by it. A's W at u10
    /// typed "Alpha, back." over "Alpha."; phone P typed "Alpha, P." over
    /// "Alpha." at u7: once W is held, W wins and P's words are told, with
    /// E's bootstrap or without it. (While W is missing the skewed stand-in
    /// sits at E's bootstrap, so P's later told line shows over it, told:
    /// the existing skew rule, which I2' does not touch.)
    func test_aSkewedToldWitnessStillTellsTheTypingItFoldsOver() {
        let w = aTypes(10, "Alpha.", "Alpha, back.")
        let e = editAnyway(5, ["Alpha, back.", "Bravo.", "Charlie."], witnesses: [10, 1, 1],
                           priors: [Op.Vouch.Prior(text: "Alpha."), nil, nil])
        let p = aTypes(7, "Alpha.", "Alpha, P.", device: "phone-p")
        let page = ["Alpha, back.", "Bravo.", "Charlie."]
        assertPage([aBootstrap(), e, p, w], page, replaced: ["Alpha, P."], "W arrived, E's bootstrap held")
        assertPage([aBootstrap(), p, w], page, replaced: ["Alpha, P."], "W arrived, E's bootstrap not held")
    }

    /// The same for a split's new half: A splits "Alpha. more." at u10 into
    /// "Alpha," and `dddd` "more."; E typed "more. x" at u6.
    func test_aSkewedSplitHalfAfterTheWritersTypingIsHeldOff() {
        let aMore = aTypes(2, "Alpha.", "Alpha. more.")
        let split = Op(opId: u(10), docId: "d_test", at: Date(timeIntervalSince1970: 10), device: "mac-a",
                       session: "s", kind: .typingBurst,
                       changes: [Op.ParagraphChange(paragraphId: "aaaa", prior: "Alpha. more.", next: "Alpha,"),
                                 Op.ParagraphChange(paragraphId: "dddd", prior: nil, next: "more.")],
                       sequence: ["aaaa", "dddd", "bbbb", "cccc"], orderRule: Op.currentOrderRule,
                       created: ["dddd"], splits: [Op.SplitRecord(from: "aaaa", into: "dddd")])
        let e = Op(opId: u(5), docId: "d_test", at: Date(timeIntervalSince1970: 5), device: "mac-e", session: "s",
                   kind: .bootstrap,
                   changes: zip(["aaaa", "dddd", "bbbb", "cccc"], ["Alpha,", "more.", "Bravo.", "Charlie."]).map {
                       Op.ParagraphChange(paragraphId: $0, prior: nil, next: $1) },
                   sequence: ["aaaa", "dddd", "bbbb", "cccc"], orderRule: Op.currentOrderRule,
                   created: ["aaaa", "dddd", "bbbb", "cccc"],
                   vouched: split.changes.map { Op.Vouch.rendered($0.paragraphId, root: $0.paragraphId, latest: split, aliases: [:]) }
                       + [Op.Vouch(paragraphId: "bbbb", witness: u(1)), Op.Vouch(paragraphId: "cccc", witness: u(1))])
        let typed = aTypes(6, "more.", "more. x", device: "mac-e", id: "dddd")
        let page = ["Alpha,", "more. x", "Bravo.", "Charlie."]
        assertPage([aBootstrap(), aMore, e, typed], page, "W missing")
        assertPage([aBootstrap(), aMore, e, typed, split], page, "W arrived, E's bootstrap held")
        assertPage([aBootstrap(), aMore, typed, split], page, "W arrived, E's bootstrap not held")
    }

    /// The witness is itself a re-mint: F used E's companion, whose witness
    /// for aaaa is E's re-mint (the line holding the words on E).
    func test_aWitnessThatIsItselfAReMint() {
        let e = editAnyway(3, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [2, 1, 1])
        let f = editAnyway(4, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [3, 1, 1], device: "mac-f")
        let page = ["Alpha, more.", "Bravo.", "Charlie."]
        assertPage([aBootstrap(), f], page, "E's re-mint not handed")
        assertPage([aBootstrap(), e, f], page, "E's re-mint handed, A's witness not")
        assertPage([aBootstrap(), aTypes(2, "Alpha.", "Alpha, more."), e, f], page, "whole")
    }

    /// Two Macs' Edit Anyways vouch one id from two renders: the newer
    /// witness's words stand, whichever re-mint sorts first.
    func test_oneIdVouchedByTwoEditAnyways() {
        let w1 = aTypes(2, "Alpha.", "Alpha, more.")
        let w2 = aTypes(3, "Alpha, more.", "Alpha, most.")
        let e = editAnyway(6, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [2, 1, 1])
        let f = editAnyway(5, ["Alpha, most.", "Bravo.", "Charlie."], witnesses: [3, 1, 1], device: "mac-f")
        let page = ["Alpha, most.", "Bravo.", "Charlie."]
        for history in [[aBootstrap(), e, f], [aBootstrap(), w1, e, f], [aBootstrap(), w2, e, f],
                        [aBootstrap(), w1, w2, e, f], [e, f]] {
            assertPage(history, page, "witnesses handed: \(history.map(\.opId))")
        }
    }

    /// The arrived history removed, joined or split the vouched paragraph
    /// after the witness: the partial delivery shows what the whole does.
    func test_aVouchedIdsRootRemovedJoinedOrSplitAfterItsWitness() {
        let w = aTypes(2, "Alpha.", "Alpha, more.")
        let e = editAnyway(5, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [2, 1, 1])
        let removal = Op(opId: u(3), docId: "d_test", at: Date(timeIntervalSince1970: 3), device: "mac-a",
                         session: "s", kind: .typingBurst, changes: [], sequence: ["bbbb", "cccc"],
                         removed: [Op.Removal(paragraphId: "aaaa", witness: u(2))], orderRule: Op.currentOrderRule)
        assertPage([aBootstrap(), removal, e], ["Bravo.", "Charlie."], "removed, witness missing")
        assertPage([aBootstrap(), w, removal, e], ["Bravo.", "Charlie."], "removed, whole")
        let join = Op(opId: u(3), docId: "d_test", at: Date(timeIntervalSince1970: 3), device: "mac-a",
                      session: "s", kind: .typingBurst,
                      changes: [Op.ParagraphChange(paragraphId: "bbbb", prior: "Bravo.", next: "Alpha, more. Bravo.")],
                      sequence: ["bbbb", "cccc"],
                      removed: [Op.Removal(paragraphId: "aaaa", witness: u(2), into: "bbbb")],
                      orderRule: Op.currentOrderRule)
        assertPage([aBootstrap(), join, e], ["Alpha, more. Bravo.", "Charlie."], "joined, witness missing")
        assertPage([aBootstrap(), w, join, e], ["Alpha, more. Bravo.", "Charlie."], "joined, whole")
        let split = Op(opId: u(3), docId: "d_test", at: Date(timeIntervalSince1970: 3), device: "mac-a",
                       session: "s", kind: .typingBurst,
                       changes: [Op.ParagraphChange(paragraphId: "aaaa", prior: "Alpha, more.", next: "Alpha,"),
                                 Op.ParagraphChange(paragraphId: "dddd", prior: nil, next: "more.")],
                       sequence: ["aaaa", "dddd", "bbbb", "cccc"], orderRule: Op.currentOrderRule,
                       created: ["dddd"], splits: [Op.SplitRecord(from: "aaaa", into: "dddd")])
        assertPage([aBootstrap(), split, e], ["Alpha,", "more.", "Bravo.", "Charlie."], "split, witness missing")
        assertPage([aBootstrap(), w, split, e], ["Alpha,", "more.", "Bravo.", "Charlie."], "split, whole")
    }

    /// A revert or restore of the root sorting after the witness: its words
    /// stand, partial or whole.
    func test_aRestoreOfTheRootAfterTheWitness() {
        let w = aTypes(2, "Alpha.", "Alpha, more.")
        let e = editAnyway(5, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [2, 1, 1])
        let revert = Op(opId: u(3), docId: "d_test", at: Date(timeIntervalSince1970: 3), device: "mac-a",
                        session: "s", kind: .checkpointRestore,
                        changes: [Op.ParagraphChange(paragraphId: "aaaa", prior: "Alpha, more.", next: "Alpha.")],
                        sequence: ["aaaa", "bbbb", "cccc"], orderRule: Op.currentOrderRule, restored: ["aaaa"])
        assertPage([aBootstrap(), revert, e], ["Alpha.", "Bravo.", "Charlie."], "reverted, witness missing")
        assertPage([aBootstrap(), w, revert, e], ["Alpha.", "Bravo.", "Charlie."], "reverted, whole")
    }

    /// Clock skew: the witness sorts AFTER E's re-mint. The vouch then reads
    /// at the re-mint's own place; an older line of A's sorting between them
    /// cannot put its words over the vouched ones unsaid.
    func test_aWitnessSortingAfterTheReMint() {
        // W's vouch carries its told prior, as the Mac's always does now.
        let e = editAnyway(3, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [6, 1, 1],
                           priors: [.init(text: "Alpha, less."), nil, nil])
        let w = aTypes(6, "Alpha, less.", "Alpha, more.")
        let older = aTypes(4, "Alpha.", "Alpha, less.")
        let page = ["Alpha, more.", "Bravo.", "Charlie."]
        assertPage([aBootstrap(), e], page, replaced: ["Alpha."],
                   "witness and A's older line missing: told as W itself would be in [bootstrap, W]")
        assertPage([aBootstrap(), w, e], page, replaced: ["Alpha."], "W without A's older line: the same")
        assertPage([aBootstrap(), older, w, e], page, "whole")
        assertPage([aBootstrap(), older, e], page,
                   "A's older line between them: W was typed on top of it, so it is held off, unsaid")
    }

    /// The same with a vouch carrying no prior (an untold witness, an old
    /// build's line): the expectations plan 2a Task 5 first pinned, kept. Its
    /// stand-in is unjudged, so A's older line between the re-mint and W is
    /// told over it while W is missing; once W arrives it decides.
    func test_aSkewedUntoldWitnessWithAnOlderLineBetween() {
        let e = editAnyway(3, ["Alpha, more.", "Bravo.", "Charlie."], witnesses: [6, 1, 1])
        let w = aTypes(6, "Alpha, less.", "Alpha, more.")
        let older = aTypes(4, "Alpha.", "Alpha, less.")
        assertPage([aBootstrap(), e], ["Alpha, more.", "Bravo.", "Charlie."], "witness missing")
        assertPage([aBootstrap(), older, w, e], ["Alpha, more.", "Bravo.", "Charlie."], "whole")
        assertPage([aBootstrap(), older, e], ["Alpha, less.", "Bravo.", "Charlie."], replaced: ["Alpha, more."],
                   "an older line between them: shown, the vouched words held beside it")
    }

}
