import XCTest
@testable import MaughamCore
@testable import Maugham

/// Generated histories (RULING-69): a seeded generator drives the sync rig
/// through shapes of writing sessions and the page oracle names every typed
/// version, and every opening paragraph, that silently left the page.
///
/// Each history: a book of 6 paragraphs ("Paragraph k of seed s."), 2 Macs
/// (3 for every fifth seed), 6 to 12 writer acts, then `settle()` and `check`.
/// Every typed version carries a unique token "[s.act]".
///
/// Recorded 2026-12-04 (histories per shape / violations / shown-twice); the
/// suite passed five runs in a row at 20, and at 40 the counts were identical
/// over five runs (sameParagraph 192, typingUnderASync 147, structure 1):
///   apart             20 /   0 / 0
///   sameParagraph     20 /  97 / 0   (all leftThePage; RULING-70; plan 2: 0, below)
///   typingUnderASync  20 /  77 / 0   (all leftThePage; PendingBuffer.rebase; plan 2: 0, below)
///   structure         20 /   0 / 0
///   crash             20 /   0 / 0
/// Suite time: 8.4 s alone on an idle machine. 20, not the plan's 40: at 40
/// the suite took about 30 s inside a loaded fast loop (16.8 s alone). At
/// 40, structure found one loss (seed 3034: 40 / 1 / 0), a paste of a lookalike paragraph taking the original's id; that finding is
/// reduced in `test_structure_aPastedLookalikeLeavesTheOriginalItsId` (fixed
/// by the matcher's option 1, 2026-12-08: the original keeps its id).
///
/// Task 4's shapes, recorded 2026-12-04 the same way (`editAnyway` is always
/// 2 Macs and plays its own script rather than 6 to 12 acts):
///   editAnyway        20 /   0 / 0   (A's ids adopted at the merge in all 20;
///                                     B's typing flushed or pending at random)
///   rewind            20 /   0 / 0   (26 rewinds over the 20)
///   accept            20 /   0 / 0   (63 accepts over the 20)
/// Suite time with them: 13.1 s and 14.3 s alone (two runs), inside the
/// suite's 24 s budget.
///
/// Coverage (`Situation`, asserted > 0 per shape; no history ended early),
/// counted over the 20 at the same date: structure added 24, deleted 25,
/// moved 16, split 17, joined 22; crash crashWithTypingPending 27;
/// sameParagraph exchanged 97; typingUnderASync mergeWithTypingUnflushed 93;
/// rewind rewindChangedText 26; accept acceptApplied 63; editAnyway
/// historyAfterTyping 20, historyAfterPendingTyping 12.
///
/// `editAnywayAhead` (N1's harder form, 12 histories, two variants by seed
/// parity). Effects counted: mdAheadAtCopy 12 (asserted in each history),
/// orderAheadAtCopy 6 (the copy's order differed from A's logged order),
/// lateReMint 6 (B's re-mint line newer than A's later lines), A's
/// structural changes 20, B's delete-or-move 6, aheadTypedByB 7.
///   B did not type in an ahead paragraph (5): 0 lost, 0 shown twice, but
///     2 stale versions with no note, one in seed 8002 (A moved the ahead
///     paragraph) and one in seed 8010 (A added a paragraph after it); the
///     seeds are asserted (pinned RULING-69, design Parts 1 and 4: both
///     versions may stand, only with a note; 8002 reduced in
///     `test_editAnywayAhead_aMovedAheadParagraphStandsTwice`).
///   B typed in an ahead paragraph (7, RULING-70's two edits, kept apart):
///     2 lost (A's versions), 0 shown twice, staleShown 1; asserted exactly,
///     outside any expected failure. Plan 2: 0 lost, 2 notes (below).
/// The reviewer's two wrong-pairing cases, scripted, found no wrong pairing:
/// every copy id aliased to its own original. Their findings, pinned by true
/// cause: typing still unsaved at the merge lands at the top of the chapter
/// (UNEXPECTED, the merge's `rebasedOrder`, both cases); with B's burst
/// stamped before A's, B's version, typed on top of A's, stands (RULING-70
/// amended, design Part 2; the control with A first keeps it too); late open
/// with B flushed is right. Suite time with all of it: 16.1 s alone (per-test sum), inside the
/// 24 s budget.
///
/// Final fix wave, 2026-12-04: the oracle now also reports an opening
/// paragraph (one nobody typed in) that left the page unseen. Every shape
/// re-run at the counts above: no opening paragraph left the page in any
/// history, and every count above is unchanged. (The earlier "both in seed
/// 8002" was a misreading; the per-seed run shows 8002 and 8010.)
/// Suite time: 16.0 s alone (per-test sum), inside the 24 s budget.
///
/// Plan 2, 2026-12-04: the oracle reads Maugham's notes (`notedTexts`: the
/// `replacedText` of every note, open or settled). Measured at the counts
/// above (histories / lost / notes / shown twice / stale shown):
///   sameParagraph     20 / 0 / 97 / 0 / 0   (each of plan 1's 97 losses is
///                                            now shown by one note)
///   typingUnderASync  20 / 0 / 77 / 0 / 0   (likewise, its 77)
///   editAnywayAhead   12 / 0 /  2 / 0 / 3   (the 2 losses where B typed in
///                                            an ahead paragraph: one note
///                                            each; the stale 2 + 1 unchanged)
///   apart, structure, crash, rewind, accept, editAnyway: 0 / 0 notes.
/// Every Mac worked out the same notes in every history. No opening
/// paragraph left the page in any shape. The lookalike paste's lost words
/// are shown by a note; the swap with B flushed first stands with no note
/// (built on, RULING-70 amended). The stands-twice and unsaved-at-the-top
/// pins (design Part 4) are unchanged.
/// Suite time: 15.1 s to 16.3 s alone (per-test sum) over five runs in a
/// row, all green, inside the 24 s budget. The budget is 24 s and the
/// histories 20 per shape: Denver confirmed both on 2026-12-06 (measured
/// 19.5 s alone on an idle machine).
///
/// Plan 4, Task 4 fix round 1, 2026-12-10: `accept` also reverts
/// (`revertAnAccept`: a Mac's Reopen & Revert of a suggestion it sees
/// accepted, in a paragraph it holds, half the time over unsaved typing).
/// Over the 20: 59 accepts, 17 reverts, 11 of them over unsaved typing;
/// 0 lost, 0 notes. Disable experiment: without Revert's save of the
/// unsaved typing, the same histories raised 11 notes (red). Suite time
/// 22.0 s (per-test sum), inside the 24 s budget.
///
/// Plan 5 Task 4, 2026-12-11: "This paragraph may appear twice" (RULING-72).
/// The oracle's `notedTexts` reads both kinds; `notes` counts replaced
/// versions only ("two edits met"), and `duplicates` the new kind. In
/// `editAnywayAhead` each of the 7 stale copies (seeds 8002, 8003, 8005,
/// 8009, 8010) carries one, so its stands-twice pin and the reduced 8002
/// pin, expected failures until now, pass; where B typed in an ahead
/// paragraph, 9. `editAnyway`: 0. Every Mac worked out the same notes. The
/// reduced pin used to read the notes after the documents closed, so its
/// expected failure held vacuously; it reads them before now. Suite time
/// 22.0 s (per-test sum), inside the 24 s budget.
///
/// Plan 5 Task 5, 2026-12-11: the merge reads a re-minted copy as the
/// original it now aliases onto, so typing still unsaved when the history
/// arrives keeps its place: the two unsaved-at-the-top pins pass. The
/// edit-anyway books hold twins (paragraphs 2 and 5 are one repeated line,
/// `History.twin`), every re-mint is checked to be written under rule 4,
/// and in `editAnywayAhead` A deletes one twin after the copy about half
/// the time. The oracle counts a twin by instance (`instancesReplaced`).
/// Hits: `editAnyway` twinsAtCopy 6, twinsEqualAtMerge 6; `editAnywayAhead`
/// twinsAtCopy 8, twinsEqualAtMerge 2, twinsUnequalAtMerge 6. Recorded
/// (`editAnywayAhead`, histories moved by the new acts): stale in seeds
/// 8002, 8004, 8008, 8009, 8010 and 8011 (9), duplicates 9, unnoted 0;
/// where B typed ahead (6): shown-twice 1, stale 4 (all the twin, in seeds
/// 8001, 8003 and 8005), unnoted 0 with the twin left out, duplicates 13. `editAnyway`: 0 lost, 0 stale, 0 notes. Suite time 22.1 s (per-test
/// sum), inside the 24 s budget.
///
/// Plan 5 fix wave, 2026-12-11 (C1): in `editAnywayAhead`, about half the
/// time (its own generator, so the other acts' draws are unchanged), A types
/// on in a paragraph B's copy holds as it was logged, and B deletes that copy
/// (`bDeletedACopyAChanged`, 8 of the 12; saved before the merge in some,
/// unsaved in others). Against the merge before the fix, seeds 8002, 8008
/// and 8010 lost A's newer words silently (leftThePage, and the safety net
/// recorded nothing); with it, none. The new act moved the histories (it
/// takes a paragraph from the ones B acts on), re-recorded: stale in seeds
/// 8002, 8003, 8004, 8006, 8008, 8009, 8010 and 8011 (12, every one noted),
/// duplicates 12; where B typed ahead (4): stale 2, duplicates 10;
/// twinsReplacedApart 1 (B's own reshaping now meets a twin). The safety net
/// recorded nothing over any history.
///
/// Recorded, not guessed, plan 1 Task 10, 2026-12-13: **10 histories per
/// shape, not 20** (the lead's ruling over Denver's confirmed 20, to be
/// confirmed). `doorActs` joined, and the suite's budget became an assertion
/// (`test_zz_theSuiteFitsItsTimeBudget`); at 20 the suite measured 16.1 s of
/// CPU and 22.8 s alone, and again 15.83 s of CPU and 22.53 s run alone after
/// the fix round's last change, against 15.6 s of CPU (at 10: 8.46 s, 13.10 s
/// wall alone). The exact counts
/// were re-recorded at 10, each beside its 20-history figure: sameParagraph
/// 53 notes, 32 offering (97, 66); typingUnderASync 29, 29 (77, 71);
/// editAnyway twinsReplacedApart 3 (5). Fix round 1 widened `doorActs` (a
/// third of its histories share the book's paragraphs 3 and 4, with two
/// Macs' identical edits crossing; a third keep their checkpoints across
/// merges; a revert's ⌘Z) and added checks: the page after every reopen,
/// Restore's place, the cold read of a revert's and a rewind's words, and
/// the forgotten notes.
@MainActor
final class ToldNotSilentPropertyTests: XCTestCase {

    /// The notes memo kept across an append must equal the log worked out
    /// cold (Task 7 follow-up): a wrong keep is a silently missing note.
    /// Every test here runs with the DEBUG check on; none may record a
    /// mismatch, and each generated shape must keep the memo at least once.
    ///
    /// Synchronous, not `async` (plan 1 Task 10): each async setUp or
    /// tearDown cost about 0.1 s of XCTest's own hand-over per test, 4 s of
    /// the suite's budget over its tests (measured 2026-12-13).
    override func setUp() {
        startedAt = (CFAbsoluteTimeGetCurrent(), Self.processCPUSeconds())
        Document.checksKeptNoteMemoForTesting = true
        Document.keptNoteMemoChecksForTesting = 0
        Document.keptNoteMemoChecksHoldingRecordsForTesting = 0
        Document.keptNoteMemoMismatchesForTesting = []
    }

    override func tearDown() {
        XCTAssertEqual(Document.keptNoteMemoMismatchesForTesting, [],
                       "a kept notes memo disagreed with a cold derive")
        Document.checksKeptNoteMemoForTesting = false
        Self.timeTaken[name] = (CFAbsoluteTimeGetCurrent() - startedAt.wall,
                                Self.processCPUSeconds() - startedAt.cpu)
    }

    // MARK: - The budget

    /// When this test started (`setUp`), and each test's time, setUp to
    /// tearDown, in this process: wall clock and this process's CPU time.
    /// Lifecycle: `startedAt` lives for one test; `timeTaken` for the
    /// process, written by each tearDown and read once by the budget test.
    private var startedAt = (wall: 0.0, cpu: 0.0)
    private static var timeTaken: [String: (wall: Double, cpu: Double)] = [:]

    /// This process's CPU time so far, in seconds.
    private static func processCPUSeconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9
    }

    /// **The suite's time budget, asserted** (Denver, 2026-12-06: 24 s alone;
    /// plan 1 Task 10 made it an assertion). The sum of every other test's
    /// time in this class, asserted only where all of them ran in this
    /// process (a single test run alone asserts nothing). XCTest runs a
    /// class's tests in name order, so this one, `zz`, runs last.
    ///
    /// **Two figures, asserted only alone** (the lead's ruling, plan 1
    /// wrap-up, for Denver to confirm): `cpuBudget`, 15.6 s of this
    /// process's CPU, and `budget`, 24 s of wall clock, both asserted only
    /// when the class runs by itself, through `./scripts/test.sh only`,
    /// which sets `TEST_RUNNER_MAUGHAM_ONLY_RUN=1` (the test reads
    /// `MAUGHAM_ONLY_RUN`). `./scripts/test.sh full` ends with that run, so
    /// both are enforced before every merge and tag.
    /// - **Inside the parallel gates** (fast, full's scheme run, CI) the test
    ///   prints its measurements and asserts nothing. The process's CPU time
    ///   is every thread's in the worker, so the classes before this one in
    ///   the same worker bill to it, and contention inflates it: the fast
    ///   gate measured 16.51 s of CPU (43 s wall) for a class that takes
    ///   8.67 s alone, then passed on a re-run. A budget that flips under
    ///   load is a flaky test.
    /// - **Why both figures alone**: CPU time cannot see idle growth (an
    ///   await, a sleep or XCTest's own hand-over: an async setUp cost 4 s
    ///   of it costs the wall clock and almost no CPU); the wall clock is
    ///   Denver's measure.
    func test_zz_theSuiteFitsItsTimeBudget() throws {
        let others = Self.defaultTestSuite.testCaseCount - 1
        let ran = Self.timeTaken.filter { !$0.key.contains("test_zz_") }
        guard ran.count == others else {
            throw XCTSkip("\(ran.count) of the class's \(others) other tests ran here: the budget is asserted on a whole run")
        }
        let cpu = ran.values.map(\.cpu).reduce(0, +)
        let wall = ran.values.map(\.wall).reduce(0, +)
        let measured = "the generated histories take \(String(format: "%.2f", cpu)) s of CPU "
            + "(\(String(format: "%.2f", wall)) s wall): "
            + ran.sorted { $0.value.cpu > $1.value.cpu }.prefix(6)
            .map { "\($0.key) \(String(format: "%.2f", $0.value.cpu)) CPU / \(String(format: "%.2f", $0.value.wall)) wall" }
            .joined(separator: ", ")
        let alone = ProcessInfo.processInfo.environment["MAUGHAM_ONLY_RUN"] == "1"
        print("ToldNotSilentPropertyTests budget (\(alone ? "alone: asserted" : "in a parallel gate: printed only")): \(measured)")
        guard alone else { return }
        XCTAssertLessThanOrEqual(cpu, Self.cpuBudget, "\(measured); against \(Self.cpuBudget) s of CPU alone")
        XCTAssertLessThanOrEqual(wall, Self.budget, "\(measured); against \(Self.budget) s alone")
    }

    /// Denver's budget: the suite in 24 s, run alone, by the wall clock.
    static let budget = 24.0
    /// The same budget in CPU seconds: alone, the suite measured 9.3 s of
    /// CPU over 14.3 s of wall clock (2026-12-13), a ratio of 0.65, so 24 s
    /// alone is 15.6 s of CPU. Never raised to make room: lower the
    /// histories per shape, or make the rig cheaper.
    static let cpuBudget = 15.6

    // MARK: - The shapes

    func test_apart_nothingLeavesThePage() async throws {
        let r = try await run(.apart, histories: Self.histories)
        assertCovered(r, [.typed])
        XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.notes, 0, "no two edits met, so no note")
    }

    func test_structure_nothingLeavesThePage() async throws {
        let r = try await run(.structure, histories: Self.histories)
        assertCovered(r, [.typed, .added, .deleted, .moved, .split, .joined])
        XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.notes, 0, "no two edits met, so no note")
    }

    func test_crash_nothingLeavesThePage() async throws {
        let r = try await run(.crash, histories: Self.histories)
        assertCovered(r, [.typed, .crashWithTypingPending])
        XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.notes, 0, "no two edits met, so no note")
    }

    func test_rewind_nothingLeavesThePage() async throws {
        let r = try await run(.rewind, histories: Self.histories)
        assertCovered(r, [.rewindChangedText])
        XCTAssertEqual(r.rewindMismatches, [], "rewinds whose own line, read cold, is not the page")
        XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.notes, 0, "no two edits met, so no note")
    }

    func test_accept_nothingLeavesThePage() async throws {
        let r = try await run(.accept, histories: Self.histories)
        assertCovered(r, [.acceptApplied, .revertApplied, .revertOverUnsavedTyping])
        XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.notes, 0, "no two edits met, so no note")
    }

    /// Edit Anyway with late history: final re-review N1 (design Part 4),
    /// measured. 10 histories (20 before 2026-12-13), every one's merge adopting A's ids, B's typing
    /// flushed or pending at random: no loss today, so a loss is a finding.
    func test_editAnyway_nothingLeavesThePage() async throws {
        let r = try await run(.editAnyway, histories: Self.histories)
        assertCovered(r, [.historyAfterTyping, .historyAfterPendingTyping, .twinsAtCopy, .twinsEqualAtMerge])
        XCTAssertEqual(
            r.violations.filter { $0.kind != .leftThePage }, [],
            "the Macs agree with each other\n\(firstFailure)")
        XCTAssertEqual(
            r.violations.filter { $0.kind == .leftThePage }, [],
            "N1 (design Part 4): first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.shownTwice, 0, "a paragraph shown twice after the merge")
        XCTAssertEqual(r.staleShown, 0, "a replaced version back on the settled page\n\(r.firstStale)")
        XCTAssertEqual(r.notes, 0, "no two edits met, so no note")
        XCTAssertEqual(r.duplicates, 0, "every copy matched by its words: no \"may appear twice\" note")
        XCTAssertEqual(r.undecidedTwins, 0, "no twin the oracle cannot decide")
        XCTAssertEqual(r.twinIdentityLost, 0, "histories that lost the twins' identity")
        // A and B each replaced a different twin, counted as two by the
        // writers' acts, never excused by a bound (fix round 2).
        XCTAssertEqual(r.twinsReplacedApart, 3, "histories where the devices replaced different twins (10 histories)")
    }

    /// `editAnyway` with A's render companion beside the copy (recorded, not
    /// guessed, plan 1 Task 9; used since plan 2a Task 5): B mints the
    /// opening under A's ids, each vouched for, and A's history reaches B
    /// first as an older version of A's log file, without the line that
    /// wrote the words A's companion names, then whole. Nothing leaves B's
    /// page at the partial arrival and nothing is said "may appear twice";
    /// the settled histories join every paragraph by id.
    func test_editAnywayWithCompanion_nothingLeavesThePage() async throws {
        let r = try await run(.editAnywayWithCompanion, histories: Self.histories)
        assertCovered(r, [.historyAfterTyping, .historyAfterPendingTyping, .twinsAtCopy, .twinsEqualAtMerge])
        XCTAssertEqual(r.coverage[.companionUsed, default: 0], Self.histories,
                       "every history had a companion naming the copy, and minted under it")
        XCTAssertEqual(r.coverage[.historyArrivedWithoutItsNewestLine, default: 0], Self.histories,
                       "every history's first arrival lacked A's newest line")
        XCTAssertGreaterThan(r.coverage[.orderArrivedWithoutItsLine, default: 0], 0,
                             "some first arrival lacked A's deletion, move or join (Task 5b)")
        XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.shownTwice, 0, "a paragraph shown twice after the merge")
        XCTAssertEqual(r.staleShown, 0, "a replaced version back on the settled page\n\(r.firstStale)")
        XCTAssertEqual(r.notes, 0, "no two edits met, so no note")
        XCTAssertEqual(r.duplicates, 0, "every copy joined by id: no \"may appear twice\" note")
        XCTAssertEqual(r.undecidedTwins, 0, "no twin the oracle cannot decide")
        XCTAssertEqual(r.twinIdentityLost, 0, "histories that lost the twins' identity")
    }

    /// N1 (design Part 4), the harder form: A's `.md` is AHEAD of its log
    /// when B copies the folder (A typed and autosaved without flushing), and
    /// structure changes on both sides before the history lands.
    func test_editAnywayAhead_nothingLeavesThePage() async throws {
        let r = try await run(.editAnywayAhead, histories: 12)
        assertCovered(
            r, [.mdAheadAtCopy, .aheadStructureChanged, .bReshaped, .orderAheadAtCopy, .lateReMint, .aheadTypedByB,
                .twinsAtCopy, .twinsEqualAtMerge, .twinsUnequalAtMerge, .bDeletedACopyAChanged])
        XCTAssertEqual(
            r.violations.filter { $0.kind != .leftThePage }, [],
            "the Macs agree with each other, in every history\n\(firstFailure)")
        // Where B did not type in an ahead paragraph:
        XCTAssertEqual(
            r.violations.filter { $0.kind == .leftThePage }, [],
            "N1 (design Part 4): first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.shownTwice, 0, "a paragraph shown twice after the merge")
        // Stale versions stand in these seeds and nowhere else, each told by
        // a "may appear twice" note (`unnotedStale` below). Plan 5 Task 3
        // (RULING-72): an ahead paragraph's copy is no longer paired by
        // position, so each one A typed on unflushed before the copy stands
        // beside A's version. Plan 5 Task 5 gave the book twins and A a twin
        // deletion after the copy, which moved the histories (re-recorded):
        // where the copy holds more of the repeated line than A's history,
        // the extra copies stand unmatched beside it, noted (Part 4). The
        // fix wave's C1 act moved them again (re-recorded; see the header).
        XCTAssertEqual(r.staleSeeds, [8002, 8003, 8004, 8006, 8008, 8009, 8010, 8011],
                       "the seeds whose settled page shows a replaced version\n\(r.firstStale)")
        XCTAssertEqual(r.staleShown, 12, "the stale versions over them\n\(r.firstStale)")
        XCTAssertEqual(r.notes, 0, "where B did not type in an ahead paragraph, no two edits met: no note")
        XCTAssertEqual(r.notesDisagree, [], "seeds whose Macs, holding the same lines, work out different notes")
        // Where B typed in an ahead paragraph (RULING-70's two edits, kept
        // apart): the counts, recorded exactly so a change is noticed. The
        // two losses plan 1 recorded here were each shown by a note in plan
        // 2; since plan 5 Task 3 (RULING-72) B's copy of an ahead paragraph
        // is not the original by its words, so B's typing stays on its own
        // paragraph beside A's version: nothing lost, nothing collides, no
        // note (the "may appear twice" note, Task 4, is the one owed).
        XCTAssertEqual(r.aheadTypedByB.histories, 4, "histories where B typed in an ahead paragraph")
        XCTAssertEqual(r.aheadTypedByB.lost.count, 0, "their losses: \(r.aheadTypedByB.lost)")
        XCTAssertEqual(r.aheadTypedByB.lost.filter { $0.mac == "opening" }, [], "none is an opening paragraph")
        XCTAssertEqual(r.aheadTypedByB.notes, 0, "the replaced versions Maugham's notes show")
        XCTAssertEqual(r.notedOnPage, 0, "a noted text that is also on the settled page, in any history")
        // Their shown-twice and stale versions are all the repeated line
        // (seeds 8001, 8003, 8005): A deleted one twin after the copy, so the
        // copy holds more of it than A's history, and the copies left
        // unmatched stand again beside it with "may appear twice" notes
        // (RULING-72; R-I's deleted-back cost). Which twin each writer acted
        // on is followed by the acts (`History.twinLabels`), so the oracle
        // counts the line's replaced instances exactly and every stale
        // version needs a note showing it; fix round 2 took the count from 4
        // to 3: seed 8005's plain twin, where A deleted and B typed in the
        // same (first) twin, stands rightly and is no longer called stale.
        // The bounds (`PageOracle.Report.undecidedTwins`) are left for a
        // history that loses the identity, and none does. Before the twins, plan 5
        // Task 5's merge fix alone took the stale count here from 1 to 0:
        // B's own unsaved deletion of a copy paragraph is now honoured at the
        // merge (seed 8004), where it used to come back.
        XCTAssertEqual(r.aheadTypedByB.shownTwice, 1, "their shown-twice")
        XCTAssertEqual(r.aheadTypedByB.staleShown, 2, "their stale versions")
        XCTAssertEqual(r.aheadTypedByB.unnotedStale, 0, "their stale versions no note shows")
        XCTAssertEqual(r.untoldTwins, 0, "an undecided twin with no \"may appear twice\" note on its line")
        XCTAssertEqual(r.undecidedTwins, 0, "the oracle's undecided twin instances")
        XCTAssertEqual(r.twinIdentityLost, 0, "histories that lost the twins' identity")
        XCTAssertEqual(r.twinsReplacedApart, 1, "histories where the devices replaced different twins")
        // Plan 5 Task 4: each of those copies carries a "may appear twice"
        // note (an expected failure until it landed), one per copy.
        XCTAssertEqual(r.unnotedStale, 0, "a replaced version back on the settled page, unnoted\n\(r.firstStale)")
        XCTAssertEqual(r.duplicates, 12, "the copies Maugham's \"may appear twice\" notes show")
        XCTAssertEqual(r.aheadTypedByB.duplicates, 10,
                       "where B typed in an ahead paragraph: its copies' notes")
    }

    /// Task 9 review I1: `editAnywayAhead`'s histories (its own seeds), with
    /// B pressing Edit Anyway over the copy and its companion, which leaves
    /// each ahead paragraph unnamed (its words were pending on A). Edit
    /// Anyway mints the named paragraphs under A's ids, vouched for, and the
    /// unnamed ones fresh (plan 2a Task 5); no ahead word is lost, even where
    /// B typed in an ahead paragraph.
    func test_editAnywayAheadWithCompanion_nothingLeavesThePage() async throws {
        let r = try await run(.editAnywayAheadWithCompanion, histories: 12)
        assertCovered(
            r, [.mdAheadAtCopy, .aheadStructureChanged, .bReshaped, .orderAheadAtCopy, .lateReMint, .aheadTypedByB,
                .twinsAtCopy, .twinsEqualAtMerge, .twinsUnequalAtMerge, .bDeletedACopyAChanged])
        XCTAssertEqual(r.coverage[.companionUsedInPart, default: 0], 12,
                       "every history had a companion leaving a paragraph unnamed, and minted under the rest")
        XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.aheadTypedByB.lost, [], "no ahead word lost where B typed in an ahead paragraph")
        XCTAssertEqual(r.shownTwice, 0, "a paragraph shown twice after the merge")
        XCTAssertEqual(r.notes, 0, "where B did not type in an ahead paragraph, no two edits met: no note")
        XCTAssertEqual(r.aheadTypedByB.notes, 0, "the ahead copies stay apart: no two edits met")
        XCTAssertEqual(r.notesDisagree, [], "seeds whose Macs, holding the same lines, work out different notes")
        XCTAssertEqual(r.notedOnPage, 0, "a noted text that is also on the settled page, in any history")
        XCTAssertEqual(r.unnotedStale, 0, "a replaced version back on the settled page, unnoted\n\(r.firstStale)")
        XCTAssertEqual(r.aheadTypedByB.unnotedStale, 0, "their stale versions no note shows")
        XCTAssertEqual(r.untoldTwins, 0, "an undecided twin with no \"may appear twice\" note on its line")
        XCTAssertEqual(r.undecidedTwins, 0, "the oracle's undecided twin instances")
        XCTAssertEqual(r.twinIdentityLost, 0, "histories that lost the twins' identity")
        // `editAnywayAhead`'s own histories with the companion used (plan 2a
        // Task 5; re-recorded from 12/12 and 1/2/10, the figures plan 1's
        // whole-branch review I1 measured with the companion on): a named
        // paragraph is A's own by id, so the copies of the repeated line the
        // companion names no longer stand beside A's (three fewer stale
        // versions and notes; where B typed ahead, no shown-twice and no
        // stale version left). What remains is each ahead paragraph the
        // companion could not name, minted fresh and told "may appear twice".
        XCTAssertEqual(r.staleSeeds, [8002, 8003, 8004, 8006, 8008, 8009, 8010, 8011], "the seeds whose settled page shows a replaced version\n\(r.firstStale)")
        XCTAssertEqual(r.staleShown, 9, "the stale versions over them\n\(r.firstStale)")
        XCTAssertEqual(r.duplicates, 9, "the copies Maugham's \"may appear twice\" notes show")
        XCTAssertEqual(r.aheadTypedByB.histories, 4, "histories where B typed in an ahead paragraph")
        XCTAssertEqual(r.aheadTypedByB.shownTwice, 0, "their shown-twice")
        XCTAssertEqual(r.aheadTypedByB.staleShown, 0, "their stale versions")
        XCTAssertEqual(r.aheadTypedByB.duplicates, 7, "their copies' notes")
        XCTAssertEqual(r.twinsReplacedApart, 1, "histories where the devices replaced different twins")
    }

    /// **The door's acts** (recorded, not guessed, plan 1 Task 10). Each Mac
    /// acts on its own paragraphs through `SyncMac.edit`, the path the
    /// editor's report takes into the door; notes sit on the paragraphs. Each
    /// split, join, cut-and-paste move, ⌘Z of a deletion, checkpoint revert
    /// and Restore is followed by a moment: left unsaved, another Mac's lines
    /// merged under it, or a crash. Afterwards, on every Mac and again cold,
    /// every note is open on the paragraph the writer put it on (the oracle
    /// follows it by the paragraph's name, never by an id), no word left a
    /// page, the door chose every identity (no fallback), a revert's page is
    /// the checkpoint's to the id, and a Restore brings back the paragraph's
    /// own id at its recorded place. Every reopen (a crash's, the end's)
    /// gives the page it closed on; a revert's line and its ⌘Z's, read cold,
    /// give the page's words and order; a note whose paragraph the writer
    /// took off is open on no paragraph.
    ///
    /// **Two Macs on one paragraph** (fix round 1, I1): in about a third of
    /// the histories (`History.sideRng`, so the rest draw as before) both
    /// Macs own the book's paragraphs 3 and 4 and make door edits to them,
    /// including two identical edits crossing (the fallback's silent
    /// duplicate, `CrossingIdenticalEditsTests`); in about a third, a
    /// checkpoint outlives a merge, so a revert meets the other Mac's lines.
    /// There, replaced-version notes are allowed (`crossedNotes`); a note on
    /// a paragraph both Macs edited is not followed; still no loss, no
    /// paragraph shown twice and no "may appear twice" note.
    ///
    /// **Granularity** (m1): a split and a join are single deliveries, so no
    /// sync or crash falls between Return and Return, or Backspace and
    /// Backspace; and no typing-run or caret note is sent, so the door's
    /// burst memory (and the broken typing run, I2: `brokenRunThenSplit`) is
    /// Core's session generator's to cover, not this shape's.
    func test_doorActs_keepEveryNoteOnItsParagraph() async throws {
        let r = try await run(.doorActs, histories: Self.doorHistories)
        assertCovered(r, [.doorTyped, .doorAdded, .doorDeleted, .undoneDeletion, .undoneDeletionAcrossAFlush,
                          .cutPasteMove, .cutPasteMoveAcrossAFlush, .doorSplit, .doorJoin,
                          .checkpointReverted, .revertBroughtBack, .revertRemoved, .restored,
                          .sharedHistory, .editedByBoth, .identicalCrossing, .revertAfterAMerge, .revertUndone,
                          .staleMirrorReopen, .staleMirrorKeptAMove, .staleMirrorKeptADeletion,
                          .staleMirrorAfterARestore, .staleMirrorAfterAReturn, .revertOverUnseenWords,
                          .revertUndoneOnBothMacs])
        for act in Self.doorActNames {
            for moment in Self.doorMoments {
                XCTAssertGreaterThan(r.doorCoverage["\(act)/\(moment)", default: 0], 0,
                                     "\(act) then \(moment) never happened: \(r.doorCoverage)")
            }
        }
        XCTAssertEqual(r.fellBack, [], "door acts whose identity the words decided")
        XCTAssertEqual(r.revertMismatches, [], "reverts that did not put back the checkpoint's page")
        XCTAssertEqual(r.restoreMismatches, [], "Restores that did not bring back the paragraph's own id, at its recorded place")
        XCTAssertEqual(r.reopenMismatches, [], "reopens whose page was not the page before\n\(r.firstReopenFailure)")
        XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.shownTwice, 0, "a paragraph shown twice")
        XCTAssertEqual(r.staleShown, 0, "a replaced version back on the settled page\n\(r.firstStale)")
        XCTAssertEqual(r.notes, 0, "one writer per paragraph, no checkpoint across a merge: no two edits met, so no note")
        XCTAssertEqual(r.duplicates, 0, "every paragraph joined by id, identical crossing edits included: no \"may appear twice\" note")
        print("doorActs: revertOverUnseenWords \(r.coverage[.revertOverUnseenWords, default: 0]), "
              + "crossedNotes \(r.crossedNotes), excusedByARemovedNote \(r.excusedByARemovedNote)")
    }

    /// **"May appear twice" notes, counted** (task 10 re-review 2, R1): the
    /// distinct note ids over the Macs less the distinct replaced-version
    /// ids. A replaced-version note the oracle excuses as crossed (both
    /// Macs edited its paragraph) is still a replaced version, never a
    /// duplicate; 5cd48c79 subtracted the notes after taking the crossed
    /// ones out, so each crossed note was counted here too.
    nonisolated static func duplicateCount(noteIds: [Set<String>], replacedIds: [Set<String>]) -> Int {
        noteIds.reduce(into: Set<String>()) { $0.formUnion($1) }.count
            - replacedIds.reduce(into: Set<String>()) { $0.formUnion($1) }.count
    }

    /// R1's check: one crossed replaced-version note shown on both Macs and
    /// one possible duplicate. The count before the fix (all ids less the
    /// notes left after the crossed one is excused) said 2; the duplicates
    /// are 1.
    func test_aCrossedNoteIsNotCountedAsADuplicate() {
        let noteIds: [Set<String>] = [["mn-crossed", "mn-twice"], ["mn-crossed", "mn-twice"]]
        let replacedIds: [Set<String>] = [["mn-crossed"], ["mn-crossed"]]
        let crossed = 1
        let notesLeft = replacedIds.reduce(into: Set<String>()) { $0.formUnion($1) }.count - crossed
        XCTAssertEqual(noteIds.reduce(into: Set<String>()) { $0.formUnion($1) }.count - notesLeft, 2,
                       "premise: the old count took the crossed note for a duplicate")
        XCTAssertEqual(Self.duplicateCount(noteIds: noteIds, replacedIds: replacedIds), 1)
        XCTAssertEqual(Self.duplicateCount(noteIds: [["mn-crossed"]], replacedIds: [["mn-crossed"]]), 0,
                       "a crossed note alone is no duplicate")
    }

    /// The name the words at `text`'s start stand for: the longest key of
    /// `renamed` it starts with (ties to the smaller key), so the answer
    /// never hangs on the dictionary's order (review M5).
    nonisolated static func renamedName(_ text: String, _ renamed: [String: String]) -> String? {
        renamed.filter { text.hasPrefix($0.key) }
            .max { ($0.key.count, $1.key) < ($1.key.count, $0.key) }?.value
    }

    /// Review M5: where two typed-in words both start a text, the longer one
    /// names it, whatever order the dictionary iterates in.
    func test_aRenamedTextIsNamedByItsLongestMatchInAnyOrder() {
        let renamed = ["Beta": "{P3}", "Beta, again": "{P9}", "Gamma": "{P4}"]
        for _ in 0..<20 {
            let shuffled = Dictionary(uniqueKeysWithValues: renamed.shuffled().map { ($0.key, $0.value) })
            XCTAssertEqual(Self.renamedName("Beta, again.", shuffled), "{P9}")
            XCTAssertEqual(Self.renamedName("Beta.", shuffled), "{P3}")
            XCTAssertEqual(Self.renamedName("Gamma, again.", shuffled), "{P4}")
            XCTAssertNil(Self.renamedName("Delta.", shuffled))
        }
    }

    /// The texts the notes on `mac` show (the oracle's `shownByNote`), open
    /// or settled: Part 2's "a later edit replaced this version" note, its
    /// `replacedText`; Part 4's "may appear twice" note (plan 5 Task 4), the
    /// copy's words, which stand on the page beside the version it may repeat.
    nonisolated static func notedTexts(_ mac: SyncMac) -> [String] {
        MainActor.assumeIsolated { shownTexts(mac.doc?.maughamNotes() ?? []) }
    }

    /// The words `mac`'s replaced-version notes show, by the paragraph each
    /// is on (read through the re-mint aliases): the oracle's `notedOn`.
    nonisolated static func notedOn(_ mac: SyncMac) -> [String: [String]] {
        MainActor.assumeIsolated {
            guard let doc = mac.doc else { return [:] }
            var out: [String: [String]] = [:]
            for note in replacedOnly(doc.maughamNotes()) {
                out[doc.aliases[note.paragraphId] ?? note.paragraphId, default: []].append(note.replacedText)
            }
            return out
        }
    }

    /// The texts `notes` show, by kind (`notedTexts`).
    nonisolated static func shownTexts(_ notes: [MaughamNote]) -> [String] {
        notes.map { note in
            switch note.kind {
            case .replacedVersion(let facts): return facts.replacedText
            case .possibleDuplicate(let facts): return facts.text
            }
        }
    }

    /// The texts only replaced-version notes show: what LEFT the page. A
    /// possible duplicate's words are on it by definition.
    nonisolated static func replacedTexts(_ mac: SyncMac) -> [String] {
        MainActor.assumeIsolated { replacedOnly(mac.doc?.maughamNotes() ?? []).map(\.replacedText) }
    }

    /// Maugham's notes of the replaced-version kind ("two edits met").
    nonisolated static func replacedOnly(_ notes: [MaughamNote]) -> [MaughamNote] {
        notes.filter { note in
            switch note.kind {
            case .replacedVersion: return true
            case .possibleDuplicate: return false
            }
        }
    }

    /// The generated shape's stale finding (seed 8002), reduced: A types in
    /// Three and moves it to the top, both unflushed; B re-mints the copy
    /// [Three*, One, Two]; A types on in Three and flushes; A's history
    /// arrives. B types nothing. "Three. [a1]" was never in A's log, so it
    /// stays unmatched, and Part 4 keeps it in the copy's order with a "may
    /// appear twice" note. Both versions may stand; what is missing today is
    /// the note.
    func test_editAnywayAhead_aMovedAheadParagraphStandsTwice() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", prefix: "ToldNotSilentN1Twice")
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle(shownByNote: Self.notedTexts, notedOn: Self.notedOn)
        oracle.begin(rig)
        await b.doc.close()
        oracle.type(on: a, "Three.", "Three. [a1]")
        let s = a.doc.sequence
        oracle.writerAct(on: a) { a.doc.reorder(sequence: [s[2], s[0], s[1]]) }
        try await a.doc.performAutosave()
        try replaceFolder(of: b, withReMintOf: a, in: rig)
        try await b.open()
        XCTAssertEqual(b.page().map(\.text), ["Three. [a1]", "One.", "Two."], "premise: B's copy")
        oracle.type(on: a, "Three. [a1]", "Three. [a1] [a2]")
        try await a.flush()
        let aLines = try await a.doc.opLog().flatMap(\.changes).map { Deriver.visibleText($0.next) }
        XCTAssertFalse(aLines.contains("Three. [a1]"), "premise: A's log never held the copied version")
        try a.send(to: b)
        try await b.merge()
        let (report, pages) = try await settleAndCheck(rig, oracle)
        XCTAssertEqual(report.violations, [], "the Macs agree, and no typed words left the page")
        XCTAssertEqual(report.staleTexts, ["Three. [a1]"], "the copied version is the one that stands again")
        for (_, page) in pages {
            XCTAssertEqual(page.filter { $0 != "Three. [a1]" }, ["Three. [a1] [a2]", "One.", "Two."])
        }
        // Plan 5 Task 4: the older copy stands beside the newer version, told
        // by a "may appear twice" note on every Mac (it was an expected
        // failure until the note landed). Read off the notes taken before
        // `settleAndCheck` closed the documents: read after, every Mac's
        // notes were empty, so the expected failure held vacuously.
        let noted = Set(settledNotes.values.flatMap(Self.shownTexts))
        XCTAssertTrue(Set(report.staleTexts).isSubset(of: noted), "unnoted: \(report.staleTexts)")
        XCTAssertEqual(settledNotes.mapValues { $0.map(\.kind.name) },
                       pages.mapValues { _ in [MaughamNote.Kind.possibleDuplicateName] },
                       "one note on each Mac, a possible duplicate")
    }

    /// The reviewer's case 1, as scripted: two adjacent ahead paragraphs,
    /// and A moves the first just after the second, unflushed, so the copy
    /// reads [X, H2*, H1*, Y] where A's log stands at [X, H1, H2, Y]. B types
    /// in H1* after the re-mint and its typing is still unsaved when A's
    /// history arrives. The copy is paired correctly (every copy id aliases
    /// to its own original). Until plan 5 Task 5 the merge read the screen
    /// raw, found no live predecessor for the pending copy id in the merged
    /// order and put it first (a strict expected failure here); it now reads
    /// the copy as its original, so the paragraph keeps H1's place.
    func test_editAnywayAhead_anAdjacentSwapOfTwoAheadParagraphs() async throws {
        let (report, pages) = try await adjacentSwap(.bPending)
        let expected = ["Ex.", "Aitch two. [a2]", "Aitch one. [a1] [b1]", "Why."]
        assertOnlyMisplaced("Aitch one. [a1] [b1]", report, pages, expected)
        for (_, page) in pages { XCTAssertEqual(page, expected) }
    }

    /// Case 1 with B's typing flushed BEFORE A's: B's line goes to the right
    /// paragraph (its copy id aliases to H1), and A's burst is stamped after
    /// it. B typed on top of A's version, so by RULING-70 as amended B's
    /// version stands with no note, though A's line sorts later (design Part 2).
    func test_editAnywayAhead_anAdjacentSwapOfTwoAheadParagraphs_bFlushed() async throws {
        let (report, pages) = try await adjacentSwap(.bFlushedFirst)
        XCTAssertEqual(report.violations, [], "RULING-70 amended: B's version, typed on top of A's, stands")
        for (_, page) in pages {
            XCTAssertEqual(page, ["Ex.", "Aitch two. [a2]", "Aitch one. [a1] [b1]", "Why."])
            XCTAssertEqual(page.filter { $0 == "Aitch one. [a1] [b1]" }.count, 1, "B's version stands exactly once")
        }
        XCTAssertEqual(settledNotes.mapValues(\.count), pages.mapValues { _ in 0 },
                       "built on, not replaced: no note on any Mac \(settledNotes)")
    }

    /// Case 1 with B's typing flushed in TWO bursts before A's: B typed on top
    /// of A's version and then on top of its own first burst; B's latest
    /// stands with no note (ruling R7: typed on top through the whole chain,
    /// final review I1).
    func test_editAnywayAhead_anAdjacentSwapOfTwoAheadParagraphs_bFlushedTwice() async throws {
        let (report, pages) = try await adjacentSwap(.bFlushedTwiceFirst)
        XCTAssertEqual(report.violations, [], "ruling R7: B's two bursts, typed on top of A's version, stand")
        for (_, page) in pages {
            XCTAssertEqual(page, ["Ex.", "Aitch two. [a2]", "Aitch one. [a1] [b1] [b2]", "Why."])
        }
        XCTAssertEqual(settledNotes.mapValues(\.count), pages.mapValues { _ in 0 },
                       "built on, not replaced: no note on any Mac \(settledNotes)")
    }

    /// Control: the same script with A's burst stamped first. B's version,
    /// written last over A's, stands.
    func test_editAnywayAhead_anAdjacentSwapOfTwoAheadParagraphs_aFlushedFirst() async throws {
        let (report, pages) = try await adjacentSwap(.aFlushedFirst)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.staleShown, 0, "\(report.staleTexts)")
        for (_, page) in pages { XCTAssertEqual(page, ["Ex.", "Aitch two. [a2]", "Aitch one. [a1] [b1]", "Why."]) }
    }

    /// The reviewer's case 2, as scripted: a late open. A types in H
    /// (unflushed), the folder is copied, then A moves Y in front of H and
    /// adds New between X and Y ([X, New, Y, H]) and flushes; only then does
    /// B open the copy [X, H*, Y] and type in H*, still unsaved at the merge.
    /// Since plan 5 Task 5, H* takes H's place, last, as A's order has it.
    func test_editAnywayAhead_aLateOpenWithAMoveAndAnAdd() async throws {
        let (report, pages) = try await lateOpen(bFlushes: false)
        let expected = ["Ex.", "New [a2].", "Why.", "Aitch. [a1] [b1]"]
        assertOnlyMisplaced("Aitch. [a1] [b1]", report, pages, expected)
        for (_, page) in pages { XCTAssertEqual(page, expected) }
    }

    /// Case 2 with B's typing flushed before A's history arrives: the page
    /// is right.
    func test_editAnywayAhead_aLateOpenWithAMoveAndAnAdd_bFlushed() async throws {
        let (report, pages) = try await lateOpen(bFlushes: true)
        XCTAssertEqual(report.violations, [])
        XCTAssertEqual(report.staleShown, 0, "\(report.staleTexts)")
        for (_, page) in pages { XCTAssertEqual(page, ["Ex.", "New [a2].", "Why.", "Aitch. [a1] [b1]"]) }
    }

    /// The Macs agree, nothing is lost or stale, the page holds exactly the
    /// expected texts, and every paragraph but `moved` stands in the expected
    /// order. Until plan 5 Task 5 this also pinned `moved` first (the
    /// unsaved paragraph jumped to the top of the chapter); the line went
    /// with the pin, and each caller now asserts the whole expected page.
    private func assertOnlyMisplaced(
        _ moved: String, _ report: PageOracle.Report, _ pages: [String: [String]], _ expected: [String],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(report.violations, [], "the Macs agree, and no typed words left the page", file: file, line: line)
        XCTAssertEqual(report.staleShown, 0, "\(report.staleTexts)", file: file, line: line)
        for (_, page) in pages {
            XCTAssertEqual(page.sorted(), expected.sorted(), file: file, line: line)
            XCTAssertEqual(page.filter { $0 != moved }, expected.filter { $0 != moved }, file: file, line: line)
        }
    }

    private enum SwapTiming { case bPending, bFlushedFirst, bFlushedTwiceFirst, aFlushedFirst }

    private func adjacentSwap(_ timing: SwapTiming) async throws -> (PageOracle.Report, [String: [String]]) {
        let rig = try await SyncRig.book("Ex.\n\nAitch one.\n\nAitch two.\n\nWhy.", prefix: "ToldNotSilentN1Swap")
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle(shownByNote: Self.notedTexts, notedOn: Self.notedOn)
        oracle.begin(rig)
        await b.doc.close()
        oracle.type(on: a, "Aitch one.", "Aitch one. [a1]")
        oracle.type(on: a, "Aitch two.", "Aitch two. [a2]")
        let s = a.doc.sequence
        oracle.writerAct(on: a) { a.doc.reorder(sequence: [s[0], s[2], s[1], s[3]]) }
        try await a.doc.performAutosave()
        let md = try String(contentsOf: a.url, encoding: .utf8)
        XCTAssertTrue(md.contains("Ex.\n\nAitch two. [a2]\n\nAitch one. [a1]\n\nWhy."), "premise: the .md carries the swap: \(md)")
        let logged = try await a.logged()
        XCTAssertEqual(logged, "Ex.\n\nAitch one.\n\nAitch two.\n\nWhy.", "premise: A's log holds neither")
        try replaceFolder(of: b, withReMintOf: a, in: rig)
        try await b.open()
        XCTAssertEqual(b.page().map(\.text), ["Ex.", "Aitch two. [a2]", "Aitch one. [a1]", "Why."], "premise: B's copy")
        let copyId = b.page()[2].id
        let h1 = s[1]
        oracle.type(on: b, "Aitch one. [a1]", "Aitch one. [a1] [b1]")
        switch timing {
        case .bPending:
            try await a.flush()
        case .bFlushedFirst:
            try await b.flush()
            try await a.flush()
        case .bFlushedTwiceFirst:
            try await b.flush()
            oracle.type(on: b, "Aitch one. [a1] [b1]", "Aitch one. [a1] [b1] [b2]")
            try await b.flush()
            try await a.flush()
        case .aFlushedFirst:
            try await a.flush()
            try await b.flush()
        }
        try a.send(to: b)
        if timing == .bPending {
            XCTAssertEqual(b.doc.pending.snapshot().map(\.paragraphId), [copyId],
                           "premise: B's typing is still unsaved, under its copy id")
        } else {
            let ops = try await OpLogStore(projectURL: b.dir).load(docId: b.doc.docId)
            let bLine = ops.last { $0.device == b.device && $0.kind == .typingBurst }
            let aLine = ops.last { $0.device == a.device && $0.kind == .typingBurst }
            XCTAssertEqual(bLine?.changes.map(\.paragraphId), [copyId], "premise: B's line is under its copy id")
            XCTAssertEqual((bLine?.opId ?? "") < (aLine?.opId ?? ""), timing != .aFlushedFirst,
                           "premise: which burst is stamped first")
        }
        try await b.merge()
        XCTAssertEqual(b.doc.aliases[copyId], h1, "premise: the copy id aliases to H1's own id")
        return try await settleAndCheck(rig, oracle)
    }

    private func lateOpen(bFlushes: Bool) async throws -> (PageOracle.Report, [String: [String]]) {
        let rig = try await SyncRig.book("Ex.\n\nAitch.\n\nWhy.", prefix: "ToldNotSilentN1Late")
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle(shownByNote: Self.notedTexts, notedOn: Self.notedOn)
        oracle.begin(rig)
        await b.doc.close()
        oracle.type(on: a, "Aitch.", "Aitch. [a1]")
        try await a.doc.performAutosave()
        let logged = try await a.logged()
        XCTAssertEqual(logged, "Ex.\n\nAitch.\n\nWhy.", "premise: A's log does not hold [a1]")
        try replaceFolder(of: b, withReMintOf: a, in: rig)
        let s = a.doc.sequence
        let h = s[1]
        oracle.writerAct(on: a) { a.doc.reorder(sequence: [s[0], s[2], s[1]]) }
        oracle.type(on: a, "Ex.", "Ex.\n\nNew [a2].")
        XCTAssertEqual(a.page().map(\.text), ["Ex.", "New [a2].", "Why.", "Aitch. [a1]"], "premise: A's page")
        try await a.flush()
        try await b.open()
        XCTAssertEqual(b.page().map(\.text), ["Ex.", "Aitch. [a1]", "Why."], "premise: B's copy")
        let copyId = b.page()[1].id
        oracle.type(on: b, "Aitch. [a1]", "Aitch. [a1] [b1]")
        if bFlushes { try await b.flush() }
        try a.send(to: b)
        if !bFlushes {
            XCTAssertEqual(b.doc.pending.snapshot().map(\.paragraphId), [copyId],
                           "premise: B's typing is still unsaved, under its copy id")
        }
        try await b.merge()
        XCTAssertEqual(b.doc.aliases[copyId], h, "premise: the copy id aliases to H's own id")
        return try await settleAndCheck(rig, oracle)
    }

    private func replaceFolder(of b: SyncMac, withReMintOf a: SyncMac, in rig: SyncRig) throws {
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
    }

    /// Each Mac's notes at the last `settleAndCheck`, read before the close.
    private var settledNotes: [String: [MaughamNote]] = [:]

    private func settleAndCheck(_ rig: SyncRig, _ oracle: PageOracle) async throws
        -> (PageOracle.Report, [String: [String]])
    {
        do {
            try await rig.settle()
            try checkTheFoldReadsDifferencesAsWholeBases(rig)
            let report = try await oracle.check(rig)
            var pages: [String: [String]] = [:]
            for mac in rig.macs { pages[mac.device] = mac.page().map(\.text) }
            settledNotes = [:]
            for mac in rig.macs { settledNotes[mac.device] = mac.doc.maughamNotes() }
            await rig.closeAll()
            return (report, pages)
        } catch {
            await rig.closeAll()
            throw error
        }
    }

    /// Fix round 1, E: each Mac's log as written (each `arranged_from` a
    /// difference from its line's order) derives as the same log carrying
    /// whole bases, and no line the door wrote needed the whole base.
    private func checkTheFoldReadsDifferencesAsWholeBases(_ rig: SyncRig) throws {
        let enc = JSONEncoder(), dec = JSONDecoder()
        enc.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        dec.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
        for mac in rig.macs {
            let ops = mac.doc.opLogSnapshot
            XCTAssertFalse(ops.contains { $0.arrangedRecord?.isFull == true }, "\(mac.device): a whole base was written")
            guard ops.contains(where: { $0.arrangedRecord != nil }) else { continue }
            let whole = try ops.map { op -> Op in
                guard let base = op.arrangedFrom else { return op }
                var object = try XCTUnwrap(JSONSerialization.jsonObject(with: enc.encode(op)) as? [String: Any])
                object["arranged_from"] = ["full": base]
                return try dec.decode(Op.self, from: JSONSerialization.data(withJSONObject: object))
            }
            XCTAssertEqual(Deriver.deriveWithSequenceFallback(ops: ops), Deriver.deriveWithSequenceFallback(ops: whole),
                           "\(mac.device): differences and whole bases fold alike")
        }
    }

    /// RULING-70: of two edits to one paragraph one stands, and a note
    /// shows the replaced version (design Part 2).
    func test_sameParagraph_isTold() async throws {
        let r = try await run(.sameParagraph, histories: Self.histories)
        assertCovered(r, [.sameParagraphExchanged])
        XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.notes, 53, "the replaced versions Maugham's notes show (at 20 histories: plan 1's 97 losses)")
        XCTAssertEqual(r.offered, 32, "notes offering Use The Other at the settle")
        XCTAssertEqual(r.offeredAfterTypingOn, r.offered,
                       "every offered note still offers it once its writer types on (Denver, 2026-12-06)")
        XCTAssertEqual(r.typingOnMovedANote, [], "seeds where typing on moved a note's id or split the Macs")
        XCTAssertGreaterThan(r.keptMemoChecksHoldingRecords, 0,
                             "ruling R8: the memo kept in a log holding records was never checked")
        XCTAssertEqual(r.notedOnPage, 0, "a noted text that is also on the settled page")
        XCTAssertEqual(r.notesDisagree, [], "seeds whose Macs, holding the same lines, work out different notes")
    }

    /// RULING-70 through unsaved typing: typing still pending when a merge
    /// of the same paragraph lands keeps the prior it was typed over, and
    /// the version it replaced is shown by a note (design Part 2).
    func test_typingUnderASync_isTold() async throws {
        let r = try await run(.typingUnderASync, histories: Self.histories)
        assertCovered(r, [.mergeWithTypingUnflushed])
        XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))\n\(firstFailure)")
        XCTAssertEqual(r.notes, 29, "the replaced versions Maugham's notes show (at 20 histories: plan 1's 77 losses)")
        XCTAssertEqual(r.offered, 29, "notes offering Use The Other at the settle")
        XCTAssertEqual(r.offeredAfterTypingOn, r.offered,
                       "every offered note still offers it once its writer types on (Denver, 2026-12-06)")
        XCTAssertEqual(r.typingOnMovedANote, [], "seeds where typing on moved a note's id or split the Macs")
        XCTAssertGreaterThan(r.keptMemoChecksHoldingRecords, 0,
                             "ruling R8: the memo kept in a log holding records was never checked")
        XCTAssertEqual(r.notedOnPage, 0, "a noted text that is also on the settled page")
        XCTAssertEqual(r.notesDisagree, [], "seeds whose Macs, holding the same lines, work out different notes")
    }

    /// Structure's one finding, reduced (seed 3034, act 8), now fixed. A
    /// paste of a paragraph that looks like one below it used to take that
    /// paragraph's id, and the original moved to a new one: `RenderFilter
    /// .restorePairs` walked the page top to bottom, exact then likeness per
    /// paragraph, so the paste, met first, won the original's id by character
    /// bigrams (plan 2, Task 6). A likeness claim that leaves an identical
    /// paragraph short is now cancelled (Denver's option 1, 2026-12-06): the
    /// untouched original keeps its id and the paste is a new paragraph. A
    /// peer's unsynced edit to the original then lands on the original's id
    /// on every Mac, the paste stays on the page under one id everywhere, and
    /// with no two edits to one paragraph there is no note.
    func test_structure_aPastedLookalikeLeavesTheOriginalItsId() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nAdded [2].\n\nThree.", prefix: "ToldNotSilentReduced")
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle(shownByNote: Self.notedTexts, notedOn: Self.notedOn)
        let original = try XCTUnwrap(a.page().first { $0.text == "Added [2]." }?.id)
        oracle.begin(rig)
        oracle.type(on: a, "One.", "One.\n\nAdded [8].")
        let originalAfterPaste = try XCTUnwrap(
            a.page().first { $0.text == "Added [2]." }?.id, "premise: the original is still on A's page")
        let paste = try XCTUnwrap(a.page().first { $0.text == "Added [8]." }?.id)
        XCTAssertEqual(originalAfterPaste, original, "the untouched paragraph keeps its id")
        XCTAssertNotEqual(paste, original, "the paste is a new paragraph")
        oracle.type(on: b, "Added [2].", "Added [2]. [5]")
        let report: PageOracle.Report
        var settled: [String: [(id: String, text: String)]] = [:]
        var notes: [String: Int] = [:]
        do {
            try await rig.settle()
            report = try await oracle.check(rig)
            for mac in rig.macs {
                settled[mac.device] = mac.page().map { ($0.id, $0.text) }
                notes[mac.device] = mac.doc.maughamNotes().count
            }
        } catch {
            await rig.closeAll()
            throw error
        }
        await rig.closeAll()
        XCTAssertEqual(report.violations, [], "the Macs agree, and nothing leaves the page")
        XCTAssertEqual(settled.count, rig.macs.count)
        for (device, page) in settled {
            XCTAssertEqual(page.map(\.text), ["One.", "Added [8].", "Two.", "Added [2]. [5]", "Three."],
                           "B's edit lands on the original and the paste stays: \(device)")
            XCTAssertEqual(page.first { $0.text == "Added [2]. [5]" }?.id, original,
                           "B's edit carries the original's id: \(device)")
            XCTAssertEqual(page.first { $0.text == "Added [8]." }?.id, paste,
                           "the paste has A's id for it: \(device)")
        }
        XCTAssertEqual(notes, settled.mapValues { _ in 0 }, "no two edits met one paragraph, so no note on any Mac")
    }

    /// Final review I4, reduced: two Macs edit "Alpha." apart, A's line
    /// stamped first; B, which never saw A's version, then deletes the
    /// paragraph (its removal witnesses B's own version, the latest text it
    /// knew). When A's line arrives the fold records A's version as replaced
    /// by B's, and drops the record because its paragraph left the page
    /// (`ReplacedVersionTests.test_aRecordForAParagraphThatLeftIsDropped`).
    /// A's words are on no page and in no note on either Mac.
    func test_sameParagraph_aReplacedVersionWhoseParagraphTheOtherMacRemoves() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", prefix: "ToldNotSilentI4")
        let (a, b) = (rig.macs[0], rig.macs[1])
        var oracle = PageOracle(shownByNote: Self.notedTexts, notedOn: Self.notedOn)
        let alpha = try XCTUnwrap(a.page().first { $0.text == "Alpha." }?.id)
        oracle.begin(rig)
        oracle.type(on: a, "Alpha.", "Alpha. [a1]")
        try await a.flush()
        oracle.type(on: b, "Alpha.", "Alpha. [b1]")
        try await b.flush()
        oracle.writerAct(on: b) { b.doc.setFullText("Beta.\n\nGamma.") }
        try await b.flush()
        let bOps = try await OpLogStore(projectURL: b.dir).load(docId: b.doc.docId)
        let bEdit = try XCTUnwrap(bOps.last { $0.changes.contains { $0.paragraphId == alpha && $0.next == "Alpha. [b1]" } })
        let removal = try XCTUnwrap(bOps.last { $0.removed?.contains { $0.paragraphId == alpha } ?? false })
        XCTAssertEqual(removal.removed?.first { $0.paragraphId == alpha }?.witness, bEdit.opId,
                       "premise: B's deletion saw B's version only")
        let aOps = try await OpLogStore(projectURL: a.dir).load(docId: a.doc.docId)
        let aEdit = try XCTUnwrap(aOps.last { $0.changes.contains { $0.paragraphId == alpha && $0.next == "Alpha. [a1]" } })
        XCTAssertLessThan(aEdit.opId, bEdit.opId, "premise: A's version is stamped first")
        let (report, pages) = try await settleAndCheck(rig, oracle)
        for (device, page) in pages { XCTAssertEqual(page, ["Beta.", "Gamma."], "premise: the Macs agree: \(device)") }
        XCTAssertEqual(report.violations.filter { $0.kind != .leftThePage }, [], "premise: the Macs agree")
        XCTAssertEqual(settledNotes.mapValues(\.count), pages.mapValues { _ in 0 }, "premise: no note on either Mac")
        // The safety net (plan 5 Task 7, RULING-69) catches it on A, the Mac
        // whose page showed those words: B removed the paragraph having seen
        // only its own version, so the removal does not explain A's.
        XCTAssertEqual(a.losses.map(\.text), ["Alpha. [a1]"], "the net records A's words, on A")
        XCTAssertEqual(a.losses.map(\.paragraphId), [alpha])
        XCTAssertEqual(b.losses, [], "B's page lost nothing B had not removed")
        XCTExpectFailure("RULING-69: a replaced version whose paragraph the other Mac then removes is on no page "
            + "and in no note (the record is dropped when its paragraph leaves the page; plan 2 final review "
            + "I4). Passes when a note can stand without its paragraph.", strict: true)
        XCTAssertEqual(report.violations.map(\.text), [], "today: A's \"Alpha. [a1]\" left the page unnoted")
    }

    // MARK: - The generator

    /// Histories per shape. 20 until 2026-12-13, lowered to 10 to fit the
    /// suite under its budget (`test_zz_theSuiteFitsItsTimeBudget`) once
    /// `doorActs` joined: the lead's ruling over Denver's confirmed 20, to be
    /// confirmed (at 20: 16.1 s of CPU against 15.6). Every Situation counter
    /// still proves its shape ran, and the exact counts the told tests pin
    /// were re-recorded at 10 (each names its 20-history figure beside it).
    static let histories = 10
    /// `doorActs`' histories: the fewest at which every act ran at every
    /// moment (`test_doorActs_keepEveryNoteOnItsParagraph`'s 18 pairs) and
    /// every fix round 1 situation happened.
    static let doorHistories = 12

    /// The shapes where B opens A's `.md` without its history.
    static let editAnywayShapes: Set<Shape> = [
        .editAnyway, .editAnywayAhead, .editAnywayWithCompanion, .editAnywayAheadWithCompanion]

    /// The first failing history's acts and pages, for the assertion message.
    private var firstFailure = ""

    enum Shape: CaseIterable {
        case apart, sameParagraph, typingUnderASync, structure, crash, editAnyway, rewind, accept, editAnywayAhead
        /// `editAnyway` where B presses Edit Anyway over the copy, which
        /// carries A's render companion (`RenderIds`, recorded, not guessed,
        /// plan 1 Task 9). Last, so no other shape's seeds move.
        case editAnywayWithCompanion
        /// `editAnywayAhead`'s script, with B pressing Edit Anyway over a copy
        /// whose companion leaves A's ahead paragraphs unnamed (Task 9 review
        /// I1). It plays `editAnywayAhead`'s own seeds, so the two shapes'
        /// counts compare history for history.
        case editAnywayAheadWithCompanion
        /// **The door's acts** (recorded, not guessed, plan 1 Task 10): each
        /// Mac acts through `SyncMac.edit`, the editor's own path, on the
        /// paragraphs it owns, with notes on them: typing, adding, deleting
        /// and ⌘Z of a deletion, a cut and its paste, a split, a join, a
        /// checkpoint revert and Recovered History's Restore, each of the
        /// last six followed by an awkward moment (left unsaved, another
        /// Mac's lines merged under it, a crash). Last, so no other shape's
        /// seeds move.
        case doorActs
    }

    /// What a shape is meant to produce, counted as it happens, so no shape
    /// can pass without having produced it (`assertCovered`).
    enum Situation: CaseIterable {
        case typed, added, deleted, moved, split, joined
        case crashWithTypingPending, sameParagraphExchanged, mergeWithTypingUnflushed
        case rewindChangedText, acceptApplied, revertApplied, revertOverUnsavedTyping
        case historyAfterTyping, historyAfterPendingTyping
        case mdAheadAtCopy, aheadStructureChanged, bReshaped, orderAheadAtCopy, lateReMint, aheadTypedByB
        /// Plan 5 Task 5: the edit-anyway books hold twins (a repeated line,
        /// `History.twin`). The copy B re-mints holds them; at the merge the
        /// copy and A's history hold the same number of them, or not.
        case twinsAtCopy, twinsEqualAtMerge, twinsUnequalAtMerge
        /// Fix wave C1: B deleted its copy of a paragraph A typed on after
        /// the copy, so B never saw A's newer words.
        case bDeletedACopyAChanged
        /// Plan 1 Task 9, on since plan 2a Task 5: A's companion named B's
        /// copy, every paragraph, and B's Edit Anyway minted every id under
        /// it, each vouched for (`Op.vouched`).
        case companionUsed
        /// The same where the companion left some paragraph unnamed (A's page
        /// was ahead of its log, Task 9 review I1): the named ids taken, the
        /// unnamed minted fresh.
        case companionUsedInPart
        /// Whole-branch review I1's delivery: A's history reached B first as
        /// an older version of A's log file, without the line that wrote the
        /// words of a paragraph A's companion names, and B merged it before
        /// the rest arrived.
        case historyArrivedWithoutItsNewestLine
        /// Plan 2a Task 5b: that older version also lacked A's deletion,
        /// move or join, which A's companion vouched (`Op.vouchedOrder`).
        case orderArrivedWithoutItsLine
        /// Plan 1 Task 10 (`doorActs`): the door's acts, as counted. A
        /// deletion's ⌘Z and a cut's paste also count where a flush came
        /// between the two halves; a revert where it brought a paragraph
        /// back, and where it removed one written since.
        case doorTyped, doorAdded, doorDeleted, undoneDeletion, undoneDeletionAcrossAFlush
        case cutPasteMove, cutPasteMoveAcrossAFlush, doorSplit, doorJoin
        case checkpointReverted, revertBroughtBack, revertRemoved, restored
        /// Fix round 1 (I1, I2): a history with shared ownership (both Macs
        /// act on the book's middle paragraphs), one where a name was edited
        /// by two Macs' door acts, two Macs' identical edits crossing (each
        /// flushed one and left the other unsaved, the words alike on both),
        /// a revert whose checkpoint outlived a merge, and a revert's ⌘Z.
        case sharedHistory, editedByBoth, identicalCrossing, revertAfterAMerge, revertUndone
        /// Fix round 1, the pending file's one question: a Mac's autosave
        /// mirror, then another Mac's line minted EARLIER and merged later,
        /// then a reopen with no autosave between (`staleMirrorAfterAPeersEarlierLine`).
        case staleMirrorReopen
        /// Fix round 2 (M2): the same act with the writer's unsaved move, or
        /// unsaved deletion, in the stale file; the peer's line reaches the
        /// folder while the Mac is down, so the reopen rebases the file.
        case staleMirrorKeptAMove, staleMirrorKeptADeletion
        /// Fix round 2 (N4): the same after a return: a written deletion
        /// brought back by Recovered History's Restore (written at once), or
        /// by ⌘Z after the flush (its mark unwritten, `PendingBuffer.returned`).
        case staleMirrorAfterARestore, staleMirrorAfterAReturn
        /// Round 2 (the lead's ruling on review I2): a revert over words its
        /// Mac had not seen, both Macs then showing the note that holds them
        /// (`revertOverUnseenWords`).
        case revertOverUnseenWords
        /// Its ⌘Z, exchanged: both Macs show the words the reverting Mac
        /// saw and keep the unseen ones in the note (fix round N3).
        case revertUndoneOnBothMacs
    }

    /// `doorActs`' six acts and three moments: each pair is asserted to have
    /// happened (`RunResult.doorCoverage`).
    static let doorActNames = ["split", "join", "cutPaste", "undoDeletion", "revert", "restore"]
    static let doorMoments = ["unsaved", "underASync", "crash"]

    struct RunResult {
        var violations: [PageOracle.Violation] = []
        var shownTwice = 0
        var firstFailingSeed: UInt64?
        var coverage: [Situation: Int] = [:]
        /// Seeds whose history the 200-step guard ended before its target.
        var endedEarly: [UInt64] = []
        /// Settled-page paragraphs showing a replaced version (the oracle's
        /// `staleShown`), over the histories `violations` covers.
        var staleShown = 0
        /// Of those, the ones no note shows (`notedTexts`).
        var unnotedStale = 0
        /// The oracle's undecided twin instances, over every history
        /// (`History.undecidedTwins`), and the lines of them no "may appear
        /// twice" note tells (`History.untoldTwins`).
        var undecidedTwins = 0
        var untoldTwins = 0
        /// Histories that lost the twins' identity (`History.twinIdentityLost`).
        var twinIdentityLost = 0
        /// Histories where the devices each replaced a twin the other did not
        /// (`History.twinsReplacedApart`): the shape round 1's bound excused.
        var twinsReplacedApart = 0
        /// Appends the notes memo was kept across, each checked against a
        /// cold derive (`Document.checkKeptNoteMemo`).
        var keptMemoChecks = 0
        /// Of those, the ones in a log holding a replaced version (ruling R8).
        var keptMemoChecksHoldingRecords = 0
        /// The first such history's acts, pages and stale texts.
        var firstStale = ""
        /// `editAnywayAhead` histories where B typed in a paragraph that was
        /// ahead: A and B each hold a version the other never saw, so keeping
        /// one is RULING-70's two-edits loss, not N1. Their losses, shown-twice
        /// and stale counts are kept here, apart; their disagreements still go
        /// to `violations`.
        var aheadTypedByB = (
            histories: 0, lost: [PageOracle.Violation](), shownTwice: 0, staleShown: 0, notes: 0,
            duplicates: 0, unnotedStale: 0)
        /// Seeds (outside `aheadTypedByB`) whose settled page shows a stale version.
        var staleSeeds: [UInt64] = []
        /// Maugham's replaced-version notes on the settled page, distinct by
        /// id over the Macs, summed over the histories (`aheadTypedByB`'s
        /// counted apart).
        var notes = 0
        /// Its "may appear twice" notes, counted the same way (plan 5 Task 4).
        var duplicates = 0
        /// Of those, the ones offering Use The Other on Mac 0 at the settle:
        /// the page shows the version that replaced them, as typed on since
        /// by writers who saw it (Denver, 2026-12-06; final review I2).
        var offered = 0
        /// The same after Mac 0 types on each offered note's paragraph
        /// (`History.typeOnTheOfferedNotes`): equal to `offered` when every
        /// note followed; 0 before the note followed its version.
        var offeredAfterTypingOn = 0
        /// Seeds where that typing moved a note's id or split the Macs.
        var typingOnMovedANote: [UInt64] = []
        /// Histories whose Macs, holding the same lines, work out different notes.
        var notesDisagree: [UInt64] = []
        /// Noted texts that are also on the settled page, over every history
        /// (`aheadTypedByB`'s included): a note should show what LEFT it.
        var notedOnPage = 0
        /// The safety net's records over every history (plan 5 Task 7), by
        /// seed, device-blind: it should never fire.
        var unexplained: [String] = []
        /// `doorActs`: each door act's (act, moment) pair, counted.
        var doorCoverage: [String: Int] = [:]
        /// `doorActs`: door acts whose identity was not chosen (the door fell
        /// back to the words), by seed: none should.
        var fellBack: [String] = []
        /// `doorActs`: reverts whose page was not the checkpoint's (ids,
        /// words and order), and Restores that did not bring the paragraph
        /// back under its own id, by seed.
        var revertMismatches: [String] = []
        var restoreMismatches: [String] = []
        /// `doorActs`: reopens (a crash moment's, the end's) whose page was
        /// not the page before (ids, words, order), by seed.
        var reopenMismatches: [String] = []
        var firstReopenFailure = ""
        /// `rewind`: rewinds whose own line, read cold, did not give the
        /// page (words and order), by seed.
        var rewindMismatches: [String] = []
        /// `doorActs`: replaced-version notes in the histories where two
        /// Macs' acts may meet on one paragraph (shared ownership, or a
        /// checkpoint kept across a merge): the told rule's, allowed there.
        var crossedNotes = 0
        /// Lost-looking words the oracle excused as seen in a note on a
        /// paragraph a writer took off (`PageOracle.Report.excusedByARemovedNote`).
        var excusedByARemovedNote = 0
    }

    /// Every history reached its target, and each of `situations` happened.
    private func assertCovered(
        _ r: RunResult, _ situations: [Situation], file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(r.endedEarly, [], "histories the 200-step guard ended early", file: file, line: line)
        XCTAssertGreaterThan(r.keptMemoChecks, 0, "the kept-memo check never ran: it would pass vacuously",
                             file: file, line: line)
        for s in situations {
            XCTAssertGreaterThan(
                r.coverage[s, default: 0], 0, "\(s) never happened: \(r.coverage)", file: file, line: line)
        }
    }

    /// Shapes whose acts across devices only append typing: no words leave a
    /// page for the net to explain beyond the words check (`run`).
    static let shapesThatOnlyTypeOn: Set<Shape> = [.apart, .crash, .editAnyway, .editAnywayWithCompanion]

    func run(_ shape: Shape, histories: Int) async throws -> RunResult {
        let seeds = shape == .editAnywayAheadWithCompanion ? .editAnywayAhead : shape
        let base = UInt64(Shape.allCases.firstIndex(of: seeds)!) * 1000
        var r = RunResult()
        let checksBefore = Document.keptNoteMemoChecksForTesting
        let watchesBefore = Document.netWatchesForTesting
        let explainedBefore = Document.netExplainedForTesting
        let holdingBefore = Document.keptNoteMemoChecksHoldingRecordsForTesting
        for i in 0..<histories {
            let seed = base + UInt64(i) + 1
            let macs = Self.editAnywayShapes.contains(shape) ? 2 : i % 5 == 4 ? 3 : 2
            var history = try await History(seed: seed, macs: macs, shape: shape)
            history.metBefore = r.doorCoverage
            let report = try await history.play()
            r.undecidedTwins += history.undecidedTwins
            r.untoldTwins += history.untoldTwins
            r.twinIdentityLost += history.identityLost
            r.twinsReplacedApart += history.twinsReplacedApart
            var counted = report.violations
            if history.bTypedAhead {
                counted = report.violations.filter { $0.kind != .leftThePage }
                r.aheadTypedByB.histories += 1
                r.aheadTypedByB.lost += report.violations.filter { $0.kind == .leftThePage }
                r.aheadTypedByB.shownTwice += report.shownTwice
                r.aheadTypedByB.staleShown += report.staleShown
                r.aheadTypedByB.notes += history.notes
                r.aheadTypedByB.duplicates += history.duplicates
                r.aheadTypedByB.unnotedStale += history.unnotedStale
            } else {
                r.notes += history.notes
                r.crossedNotes += history.crossedNotes
                r.excusedByARemovedNote += report.excusedByARemovedNote
                r.duplicates += history.duplicates
                r.offered += history.offered
                r.offeredAfterTypingOn += history.offeredAfterTypingOn
                if history.typingOnMovedANote { r.typingOnMovedANote.append(seed) }
                r.shownTwice += report.shownTwice
                r.staleShown += report.staleShown
                r.unnotedStale += history.unnotedStale
                if report.staleShown > 0 { r.staleSeeds.append(seed) }
                if report.staleShown > 0, r.firstStale.isEmpty {
                    r.firstStale = history.describe(report) + "\n  stale: \(report.staleTexts)"
                }
            }
            if !counted.isEmpty, r.firstFailingSeed == nil {
                r.firstFailingSeed = seed
                firstFailure = history.describe(report)
            }
            r.violations += counted
            r.coverage.merge(history.coverage, uniquingKeysWith: +)
            if history.endedEarly { r.endedEarly.append(seed) }
            if !history.notesAgree { r.notesDisagree.append(seed) }
            r.notedOnPage += history.notedOnPage
            r.unexplained += history.unexplained.map { "seed \(seed): \($0.paragraphId) \($0.text)" }
            r.doorCoverage.merge(history.doorCoverage, uniquingKeysWith: +)
            r.fellBack += history.fellBack.map { "seed \(seed): \($0)" }
            r.revertMismatches += history.revertMismatches.map { "seed \(seed): \($0)" }
            r.restoreMismatches += history.restoreMismatches.map { "seed \(seed): \($0)" }
            r.reopenMismatches += history.reopenMismatches.map { "seed \(seed): \($0)" }
            if !history.reopenMismatches.isEmpty, r.firstReopenFailure.isEmpty {
                r.firstReopenFailure = history.describe(report)
            }
            r.rewindMismatches += history.rewindMismatches.map { "seed \(seed): \($0)" }
        }
        XCTAssertEqual(r.unexplained, [], "the safety net recorded words leaving the page (RULING-69)")
        XCTAssertGreaterThan(Document.netWatchesForTesting - watchesBefore, 0,
                             "the safety net judged no merge: its silence would be vacuous")
        // Where words leave a page by another device's act (a deletion, a
        // replacing edit, a rewind, an accept), the net must have explained
        // some by a line, a note or Core. The shapes named here only type on
        // (append) across devices, which the words check itself explains.
        if !Self.shapesThatOnlyTypeOn.contains(shape) {
            XCTAssertGreaterThan(Document.netExplainedForTesting - explainedBefore, 0,
                                 "no paragraph left the page by a line, a note or Core: the net's silence was never tested")
        }
        r.keptMemoChecks = Document.keptNoteMemoChecksForTesting - checksBefore
        r.keptMemoChecksHoldingRecords = Document.keptNoteMemoChecksHoldingRecordsForTesting - holdingBefore
        return r
    }
}

/// SplitMix64, the body of Core's `MembershipRNG` (not visible here; the name
/// `SplitMix` is taken in this target by `ResearchHomesTests`, which is no RNG).
private struct HistoryRNG: RandomNumberGenerator {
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

/// One generated history.
@MainActor
private struct History {
    let seed: UInt64
    let shape: ToldNotSilentPropertyTests.Shape
    let rig: SyncRig
    var rng: HistoryRNG
    var oracle = PageOracle(shownByNote: ToldNotSilentPropertyTests.notedTexts, notedOn: ToldNotSilentPropertyTests.notedOn)
    var acts = 0
    /// Per paragraph id, its latest version's writer and the act that wrote
    /// it (absent: the book's own text, which every Mac holds).
    var lastWrite: [String: (mac: Int, act: Int)] = [:]
    /// `heard[m][w]`: the act counter at the last exchange between `m` and
    /// `w`. A Mac's sends carry only its OWN lines (`SyncMac.send`), so a
    /// version reaches `m` only by an exchange with its writer, never relayed
    /// through a third Mac.
    var heard: [[Int]]
    /// The acts in order, for a failing seed's report.
    var script: [String] = []
    /// Each screen at the end, for a failing seed's report.
    var pages: [String] = []
    /// The situations this history produced (`RunResult.coverage`).
    var coverage: [ToldNotSilentPropertyTests.Situation: Int] = [:]
    /// The 200-step guard ended this history before its target.
    var endedEarly = false
    /// `editAnywayAhead`: B typed in a paragraph that was ahead (see
    /// `RunResult.aheadTypedByB`).
    var bTypedAhead = false
    /// The settled page's stale texts no note shows, the oracle's undecided
    /// twins (`PageOracle.Report.undecidedTwins`) left to `untoldTwins`.
    var unnotedStale = 0
    /// The oracle's undecided twin instances on the settled page.
    var undecidedTwins = 0
    /// **Which twin a writer acted on** (fix round 2). Two instances of the
    /// repeated line are one text to the oracle and to the editor's diff
    /// (which may keep either id for the survivor), but not to the writer:
    /// an act names a position. Each device's twins carry a label in page
    /// order (`twinLabels`, nil once unknown), checked against the ids they
    /// had after the device's last tracked act (`twinIds`): a merge that
    /// reshaped them makes them unknown. B's labels are A's at the copy.
    /// The labels an act types in or takes out are replaced, over every
    /// device (`replacedTwinLabels`); an act on a twin whose labels are
    /// unknown loses the identity for the history (`twinIdentityLost`), and
    /// only then does the oracle fall back to its bounds.
    var twinLabels: [[Int]?] = []
    var twinIds: [[String]] = []
    var copiedTwinLabels: [Int]?
    var replacedTwinLabels: Set<Int> = []
    /// The labels each device replaced, to see the shape where they each
    /// replaced a different twin (`twinsReplacedApart`).
    var replacedTwinLabelsBy: [Int: Set<Int>] = [:]
    /// 1 where the devices each replaced a twin the other did not.
    var twinsReplacedApart = 0
    var twinIdentityLost = false
    /// 1 where this history lost the twins' identity (`twinIdentityLost`).
    var identityLost = 0
    /// Undecided twin lines with no "may appear twice" note on any of their
    /// instances.
    var untoldTwins = 0
    /// Maugham's replaced-version notes after the settle, distinct by id
    /// over the Macs, less `crossedNotes`.
    var notes = 0
    /// Of the replaced-version notes, those on a paragraph both Macs edited
    /// (`editedBy`), allowed (fix round 2, N3).
    var crossedNotes = 0
    /// Its "may appear twice" notes, the same way (plan 5 Task 4).
    var duplicates = 0
    /// Of Mac 0's notes, those offering Use The Other (`canUseTheOther`).
    var offered = 0
    /// After Mac 0 types on every paragraph whose note offered it, and the
    /// Macs settle: the notes still offering it on every Mac (Denver,
    /// 2026-12-06: the note follows typing that saw its version).
    var offeredAfterTypingOn = 0
    /// That typing changed some note's id, or the Macs' notes disagreed.
    var typingOnMovedANote = false
    /// Every Mac worked out the same notes.
    var notesAgree = true
    /// Distinct noted texts that are also on Mac 0's settled page.
    var notedOnPage = 0
    /// What the safety net recorded on any Mac over the whole history
    /// (RULING-69, plan 5 Task 7): it should never fire.
    var unexplained: [UnexplainedLoss.Lost] = []
    /// The suggestions accepted so far and their paragraphs, for `revertAnAccept`.
    var accepted: [(note: String, pid: String)] = []
    /// `doorActs` (plan 1 Task 10). Which Mac may act on a paragraph, by id:
    /// a book paragraph's owner is fixed by its place, a new one's is the
    /// Mac that made it. Only the owner acts on a paragraph, so every note
    /// the oracle follows has one writer's acts to follow, except where
    /// ownership is shared (`Self.everyMac`, fix round 1 I1): there both
    /// Macs act, and a note whose paragraph both edited is not followed.
    var owner: [String: Int] = [:]
    /// The owner of a paragraph every Mac may act on.
    static let everyMac = -1
    /// `doorActs`' own stream (fix round 1): which histories share
    /// ownership or keep their checkpoints across merges, and where the
    /// crossing edits come, are drawn here, so a history it does not select
    /// draws from `rng` exactly as before. Lifecycle: one history.
    var sideRng: HistoryRNG
    /// This history's book paragraphs 3 and 4 are every Mac's (I1).
    var sharedOwnership = false
    /// This history's checkpoints outlive a merge, so a revert meets
    /// another Mac's lines (I1).
    var checkpointsSurviveMerges = false
    /// The act count at which the crossing identical edits come (shared
    /// histories only); nil once they came.
    var crossAt: Int?
    /// The act count at which a stale autosave mirror meets a peer's
    /// earlier-minted line (about a third of door histories, drawn on
    /// `sideRng`); nil once it came. Lifecycle: one history.
    var staleMirrorAt: Int?
    /// The act count at which a revert meets words its Mac had not seen
    /// (every door history, once), and the stream that draws it and its
    /// choices, so no other stream draws differently. Lifecycle: one
    /// history; nil once it came.
    var unseenRevertAt: Int?
    var unseenRng: HistoryRNG
    /// Each paragraph name's editors, by their door acts, reverts and
    /// Restores: a name two Macs edited is excused from the identity check.
    var editedBy: [String: Set<Int>] = [:]
    /// The words that took a book paragraph's name off its text, and that
    /// name (`crossIdenticalEdits`: "Beta" is {P3}, "Gamma" {P4}), so a
    /// note on such a paragraph is still judged by the name `editedBy`
    /// keeps (`nameOf`). Lifecycle: one history; set where the words are
    /// typed, never cleared.
    var renamed: [String: String] = [:]
    /// The Macs whose checkpoint a merge came after (`checkpointsSurviveMerges`).
    var checkpointMerged: Set<Int> = []
    var reopenMismatches: [String] = []
    var rewindMismatches: [String] = []
    /// The (act, moment) pairs earlier histories of this run met: an act
    /// whose pair with some moment no history has met yet takes that moment
    /// (the draw is still made), so a rare act meets all three over the run
    /// (fix round 1: Restore's three moments). Set by `run`; one history.
    var metBefore: [String: Int] = [:]
    /// The notes placed on each named paragraph, by name.
    var notesByName: [String: [String]] = [:]
    /// Each paragraph the door joined into the one above (plan 2a Task 6):
    /// its name → the upper paragraph's. Its notes follow it there, open
    /// (RULING-13), and the joined text still holds its name, so they are
    /// expected on it by that name; an act that takes the upper paragraph
    /// away takes them too, and an act that brings it back alone ends the
    /// entry.
    var joinedInto: [String: String] = [:]
    /// Per Mac, its checkpoint: the newest op its log held after a flush,
    /// and its page then. Ended by any merge on that Mac (another Mac's lines
    /// would then sort among its own, and the revert's target is no longer
    /// the page it saw); a crash keeps it.
    var checkpoints: [Int: (pointer: String, page: [(id: String, text: String)])] = [:]
    /// Per Mac, paragraphs its deletions took off the page and nothing has
    /// brought back: Restore's candidates.
    var departed: [Int: [(id: String, text: String)]] = [:]
    /// What `doorActs` counts (`RunResult` names each).
    var doorCoverage: [String: Int] = [:]
    var fellBack: [String] = []
    var revertMismatches: [String] = []
    var restoreMismatches: [String] = []

    private mutating func happened(_ s: ToldNotSilentPropertyTests.Situation) { coverage[s, default: 0] += 1 }

    /// The repeated line of an edit-anyway book (plan 5 Task 5).
    static func twin(_ seed: UInt64) -> String { "He waited, seed \(seed)." }

    /// B's re-mint is written under order rule 4 or later (words only, RULING-72),
    /// and the copy holds the book's twins as the copied page had them.
    private mutating func checkReMint(_ b: SyncMac, copied: [String]) async throws {
        let ops = try await b.doc.opLog()
        let reMint = ops.last { $0.device == b.device && $0.kind == .bootstrap }
        XCTAssertGreaterThanOrEqual(reMint?.orderRule ?? 0, Op.wordsOnlyReMintRule,
                                    "premise: B re-mints under the words-only rule or a later one (seed \(seed))")
        if copied.filter({ $0 == Self.twin(seed) }).count > 1 { happened(.twinsAtCopy) }
    }

    /// At the merge: the copy's twins against A's history's.
    private mutating func countTwins(copied: [String], history: [String]) {
        let twin = Self.twin(seed)
        let (inCopy, inHistory) = (copied.filter { $0 == twin }.count, history.filter { $0 == twin }.count)
        if inCopy != inHistory {
            happened(.twinsUnequalAtMerge)
        } else if inCopy > 1 {
            happened(.twinsEqualAtMerge)
        }
        script.append("twins at the merge: \(inCopy) in the copy, \(inHistory) in A's history")
    }

    /// After the settle and the oracle: Mac 0's writer, holding every line,
    /// types on each paragraph whose note offers Use The Other; the Macs
    /// settle again. Each note follows that typing, keeps its id, and still
    /// offers Use The Other, on every Mac.
    private mutating func typeOnTheOfferedNotes() async throws {
        let mac = rig.macs[0]
        let before = mac.doc.maughamNotes()
        let paragraphs = Set(ToldNotSilentPropertyTests.replacedOnly(before).filter(\.canUseTheOther).map(\.paragraphId))
        guard !paragraphs.isEmpty else { return }
        var paras = mac.doc.displayText.components(separatedBy: "\n\n")
        let page = mac.page()
        XCTAssertEqual(paras, page.map(\.text), "premise: the screen is its paragraphs")
        for i in page.indices where paragraphs.contains(page[i].id) { paras[i] += " Typed on." }
        mac.doc.setFullText(paras.joined(separator: "\n\n"))
        try await mac.flush()
        try await rig.settle()
        let after = rig.macs.map { $0.doc.maughamNotes() }
        typingOnMovedANote = Set(after.map { Set($0.map(\.id)) }).count > 1
            || Set(after[0].map(\.id)) != Set(before.map(\.id))
        let offeredOn = after.map { ToldNotSilentPropertyTests.replacedOnly($0).filter(\.canUseTheOther) }
        offeredAfterTypingOn = Set(offeredOn.map { Set($0.map(\.id)) }).count == 1 ? offeredOn[0].count : -1
    }

    func describe(_ report: PageOracle.Report) -> String {
        "seed \(seed) \(shape): \(report.violations)\n  acts:\n    "
            + script.joined(separator: "\n    ") + "\n  pages:\n    " + pages.joined(separator: "\n    ")
    }

    init(seed: UInt64, macs: Int, shape: ToldNotSilentPropertyTests.Shape) async throws {
        self.seed = seed
        self.shape = shape
        rng = HistoryRNG(seed: seed)
        sideRng = HistoryRNG(seed: seed ^ 0x5348_4152_4544_0001)
        unseenRng = HistoryRNG(seed: seed ^ 0x554E_5345_454E_0002)
        if shape == .doorActs {
            sharedOwnership = Int.random(in: 0..<3, using: &sideRng) == 0
            checkpointsSurviveMerges = Int.random(in: 0..<3, using: &sideRng) == 0
            if sharedOwnership { crossAt = Int.random(in: 0..<10, using: &sideRng) }
            // Every door history meets a stale mirror once (fix round 2: its
            // variants, M2 and N4, each need the histories to cover them).
            staleMirrorAt = Int.random(in: 0..<10, using: &sideRng)
            unseenRevertAt = Int.random(in: 0..<10, using: &unseenRng)
        }
        // The edit-anyway books hold twins (plan 5 Task 5): paragraphs 2 and
        // 5 are the same line, so words-only matching meets identical words
        // on both sides, in equal numbers or not.
        let twins = ToldNotSilentPropertyTests.editAnywayShapes.contains(shape)
        let md = (1...6).map { k -> String in
            if shape == .doorActs { return "{P\(k)} opens paragraph \(k) of seed \(seed)." }
            return twins && (k == 2 || k == 5) ? Self.twin(seed) : "Paragraph \(k) of seed \(seed)."
        }.joined(separator: "\n\n")
        rig = try await SyncRig.book(md, macs: macs, prefix: "ToldNotSilent")
        heard = Array(repeating: Array(repeating: -1, count: macs), count: macs)
        if twins {
            twinLabels = Array(repeating: [0, 1], count: macs)
            twinIds = (0..<macs).map { m in rig.macs[m].page().filter { $0.text == Self.twin(seed) }.map(\.id) }
        }
        oracle.begin(rig)
    }

    mutating func play() async throws -> PageOracle.Report {
        var report: PageOracle.Report
        do {
            if shape == .editAnyway || shape == .editAnywayWithCompanion {
                try await editAnyway()
            } else if shape == .editAnywayAhead || shape == .editAnywayAheadWithCompanion {
                try await editAnywayAhead()
            } else {
                if shape == .doorActs { try await placeTheBooksNotes() }
                let target = shape == .doorActs ? Int.random(in: 10...16, using: &rng) : Int.random(in: 6...12, using: &rng)
                var guardSteps = 0
                while acts < target, guardSteps < 200 {
                    guardSteps += 1
                    try await step()
                }
                endedEarly = acts < target
            }
            try await rig.settle()
            report = try await oracle.check(
                rig, twinsReplaced: twinLabels.isEmpty || twinIdentityLost
                    ? [:] : [Self.twin(seed): replacedTwinLabels.count])
            let noted = Set(rig.macs.flatMap(ToldNotSilentPropertyTests.notedTexts))
            // The repeated line's instances are counted by the writers' acts
            // (`replacedTwinLabels`), so a stale twin is stale like any text
            // and needs a note showing it. Seed 8005, which round 1 excused:
            // A deleted the first twin and B typed in the first twin of its
            // copy, one instance, and the untouched twin standing is right.
            // Only where the identity was lost (`twinIdentityLost`) does the
            // oracle fall back to its bounds (`undecidedTwins`); such an
            // instance must be told on each device showing it, by a "may
            // appear twice" note on one of that line's own paragraphs there
            // (`untoldTwins`), and is not counted unnoted.
            var undecided = report.undecidedTwins
            unnotedStale = report.staleTexts.filter { text in
                if let i = undecided.firstIndex(of: text) { undecided.remove(at: i); return false }
                return !noted.contains(text)
            }.count
            untoldTwins = Set(report.undecidedTwins).filter { twin in
                rig.macs.contains { mac in
                    guard mac.page().contains(where: { $0.text == twin }) else { return false }
                    let line = Set(mac.page().filter { $0.text.hasPrefix(twin) }.map(\.id))
                    return !mac.doc.maughamNotes().contains { note in
                        if case .possibleDuplicate = note.kind, note.status == .open {
                            return line.contains(note.paragraphId)
                        }
                        return false
                    }
                }
            }.count
            undecidedTwins = report.undecidedTwins.count
            if shape == .doorActs {
                // Identity, live on every Mac, then cold: each Mac's folder
                // opened afresh, as a third Mac's first open reads it.
                // A paragraph joined into one both Macs edited goes with it.
                let both = Set(editedBy.filter { $0.value.count > 1 }.keys)
                let excused = both.union(both.flatMap { namesJoined(into: $0) })
                if !excused.isEmpty { happened(.editedByBoth) }
                report.violations += oracle.identityViolations(rig, read: "live", excusing: excused)
                for mac in rig.macs {
                    let before = mac.page()
                    try await mac.crash()
                    reopened(mac, before: before, at: "the end")
                }
                report.violations += oracle.identityViolations(rig, read: "cold", excusing: excused)
            }
            if twinIdentityLost { identityLost = 1 }
            let by = Array(replacedTwinLabelsBy.values)
            if by.count > 1, by.contains(where: { mine in by.contains { !$0.isSuperset(of: mine) } }) {
                twinsReplacedApart = 1
            }
            let noteIds = rig.macs.map { Set($0.doc.maughamNotes().map(\.id)) }
            let replacedIds = rig.macs.map {
                Set(ToldNotSilentPropertyTests.replacedOnly($0.doc.maughamNotes()).map(\.id))
            }
            notes = replacedIds.reduce(into: Set<String>()) { $0.formUnion($1) }.count
            // **Per paragraph, not per history** (fix round 2, N3): a note on
            // a paragraph both Macs edited is the told rule's (`crossedNotes`);
            // every other note still counts, in a shared history too.
            var crossed: Set<String> = []
            for mac in rig.macs {
                for note in ToldNotSilentPropertyTests.replacedOnly(mac.doc.maughamNotes()) {
                    guard case .replacedVersion(let replaced) = note.kind,
                          let name = nameOf(replaced.replacedText) ?? nameOf(replaced.standingText),
                          (editedBy[name]?.count ?? 0) > 1 else { continue }
                    crossed.insert(note.id)
                }
            }
            crossedNotes = crossed.count
            notes -= crossedNotes
            duplicates = ToldNotSilentPropertyTests.duplicateCount(noteIds: noteIds, replacedIds: replacedIds)
            notesAgree = Set(noteIds).count <= 1
            offered = ToldNotSilentPropertyTests.replacedOnly(rig.macs[0].doc.maughamNotes())
                .filter(\.canUseTheOther).count
            // Judged on the settled page, before the typing-on step below
            // changes it (Task A review I1). Replaced versions only: a
            // possible duplicate's words are on the page by definition.
            let replacedNoted = Set(rig.macs.flatMap(ToldNotSilentPropertyTests.replacedTexts))
            notedOnPage = replacedNoted.intersection(rig.macs[0].page().map(\.text)).count
            pages = rig.macs.map { "\($0.device): \($0.page().map(\.text))" }
            try await typeOnTheOfferedNotes()
            unexplained = rig.macs.flatMap(\.losses)
        } catch {
            await rig.closeAll()
            throw error
        }
        await rig.closeAll()
        return report
    }

    // MARK: Acts

    private var token: String { "[\(seed).\(acts)]" }

    private mutating func step() async throws {
        let m = Int.random(in: rig.macs.indices, using: &rng)
        switch shape {
        case .apart:
            if Int.random(in: 0..<3, using: &rng) == 0 { try await exchange() } else { typeApart(m) }
        case .structure:
            switch Int.random(in: 0..<8, using: &rng) {
            case 0: try await exchange()
            case 1: add(m)
            case 2: delete(m)
            case 3: move(m)
            case 4: split(m)
            case 5: join(m)
            default: typeApart(m)
            }
        case .crash:
            switch Int.random(in: 0..<4, using: &rng) {
            case 0: try await exchange()
            case 1: try await crash(m)
            default: typeApart(m)
            }
        case .sameParagraph:
            try await sameParagraph()
        case .typingUnderASync:
            try await typingUnderASync()
        case .rewind:
            switch Int.random(in: 0..<4, using: &rng) {
            case 0: try await exchange()
            case 1: try await rewind(m)
            default: typeApart(m)
            }
        case .accept:
            switch Int.random(in: 0..<5, using: &rng) {
            case 0: try await exchange()
            case 1: try await suggestAndAccept()
            case 2: try await revertAnAccept(m)
            default: typeApart(m)
            }
        case .doorActs:
            try await doorStep(m)
        case .editAnyway, .editAnywayAhead, .editAnywayWithCompanion, .editAnywayAheadWithCompanion:
            preconditionFailure("\(shape) plays its own script")
        }
    }

    /// One writer act on `mac`: the screen's paragraphs rewritten by `edit`,
    /// sent as the editor sends it (one whole-text replacement).
    private mutating func act(_ m: Int, _ what: String, _ edit: (inout [String]) -> Void) {
        let mac = rig.macs[m]
        let before = mac.page()
        var paras = mac.doc.displayText.components(separatedBy: "\n\n")
        XCTAssertEqual(paras, before.map(\.text), "premise: the screen is its paragraphs")
        trackTwins(m, before: before, edit: edit)
        edit(&paras)
        oracle.writerAct(on: mac) { mac.doc.setFullText(paras.joined(separator: "\n\n")) }
        if !twinLabels.isEmpty, twinLabels[m] != nil { twinIds[m] = twinIdsOn(m) }
        claim(m, before: before)
        script.append("\(mac.device) \(what)")
        acts += 1
    }

    /// The ids of the repeated line's paragraphs on `m`'s screen, in order.
    private func twinIdsOn(_ m: Int) -> [String] {
        rig.macs[m].page().filter { $0.text == Self.twin(seed) }.map(\.id)
    }

    /// `m`'s twin labels, or nil where a merge reshaped them since its last
    /// tracked act. A merge that only read the copy's ids as the originals'
    /// (`Document.aliases`) keeps them: a copy and the original it aliases
    /// onto are one instance.
    private mutating func knownTwinLabels(_ m: Int) -> [Int]? {
        guard !twinLabels.isEmpty, let labels = twinLabels[m] else { return nil }
        let now = twinIdsOn(m)
        if twinIds[m] == now { return labels }
        let aliases = rig.macs[m].doc.aliases
        guard twinIds[m].map({ aliases[$0] ?? $0 }) == now else { return nil }
        twinIds[m] = now
        return labels
    }

    /// Runs `edit` on stand-in tokens, one per paragraph, to see which twin
    /// positions it types in or takes out and where the rest end up.
    private mutating func trackTwins(
        _ m: Int, before: [(id: String, text: String)], edit: (inout [String]) -> Void
    ) {
        guard !twinLabels.isEmpty else { return }
        let positions = before.indices.filter { before[$0].text == Self.twin(seed) }
        var tokens = before.indices.map { "\u{1}\($0)\u{1}" }
        edit(&tokens)
        let surviving = tokens.compactMap { token -> Int? in
            guard token.hasPrefix("\u{1}"), token.hasSuffix("\u{1}"), token.count > 2,
                  let i = Int(token.dropFirst().dropLast()), positions.contains(i) else { return nil }
            return i
        }
        let touched = positions.filter { !surviving.contains($0) }
        guard let labels = knownTwinLabels(m) else {
            if !touched.isEmpty { twinIdentityLost = true }
            twinLabels[m] = nil
            return
        }
        let label = Dictionary(uniqueKeysWithValues: zip(positions, labels))
        for p in touched {
            replacedTwinLabels.insert(label[p]!)
            replacedTwinLabelsBy[m, default: []].insert(label[p]!)
        }
        twinLabels[m] = surviving.map { label[$0]! }
    }

    /// A move on `m`, its twins' labels following their ids.
    private mutating func reorderTracked(_ m: Int, _ order: [String]) {
        let mac = rig.macs[m]
        let labelsBefore = knownTwinLabels(m)
        oracle.writerAct(on: mac) { mac.doc.reorder(sequence: order) }
        guard !twinLabels.isEmpty else { return }
        if let labelsBefore {
            let label = Dictionary(uniqueKeysWithValues: zip(twinIds[m], labelsBefore))
            twinLabels[m] = twinIdsOn(m).map { label[$0]! }
            twinIds[m] = twinIdsOn(m)
        } else {
            twinLabels[m] = nil
        }
    }

    /// B's re-minted copy holds A's twins as A's page had them at the copy.
    private mutating func noteTwinsAtTheCopy() {
        guard !twinLabels.isEmpty else { return }
        copiedTwinLabels = knownTwinLabels(0)
    }

    private mutating func adoptCopiedTwins(_ m: Int) {
        guard !twinLabels.isEmpty else { return }
        let ids = twinIdsOn(m)
        twinLabels[m] = copiedTwinLabels.flatMap { $0.count == ids.count ? $0 : nil }
        twinIds[m] = ids
    }

    /// After an act on `m`: every paragraph it changed or made is held by `m` alone.
    private mutating func claim(_ m: Int, before: [(id: String, text: String)]) {
        var old: [String: String] = [:]
        for p in before { old[p.id] = p.text }
        for p in rig.macs[m].page() where old[p.id] != p.text { lastWrite[p.id] = (m, acts) }
    }

    /// The screen indices of paragraphs `m` holds the latest version of: no
    /// other Mac has written one `m` has not received. `apart` types only there.
    private func held(_ m: Int) -> [Int] {
        let page = rig.macs[m].page()
        return page.indices.filter { i in
            guard let w = lastWrite[page[i].id] else { return true }
            return w.mac == m || heard[m][w.mac] > w.act
        }
    }

    private mutating func typeApart(_ m: Int) {
        guard let i = held(m).randomElement(using: &rng) else { return }
        let t = token
        act(m, "types in paragraph \(i) \(t)") { $0[i] += " \(t)" }
        happened(.typed)
    }

    private mutating func add(_ m: Int) {
        let n = rig.macs[m].page().count
        let i = Int.random(in: 0..<n, using: &rng)
        let t = token
        act(m, "adds a paragraph after \(i) \(t)") { $0.insert("Added \(t).", at: i + 1) }
        happened(.added)
    }

    private mutating func delete(_ m: Int) {
        let n = rig.macs[m].page().count
        guard n > 2 else { return }
        let i = Int.random(in: 0..<n, using: &rng)
        act(m, "deletes paragraph \(i)") { $0.remove(at: i) }
        happened(.deleted)
    }

    private mutating func move(_ m: Int) {
        let mac = rig.macs[m]
        let before = mac.page()
        var s = mac.doc.sequence
        guard s.count > 1 else { return }
        let from = Int.random(in: s.indices, using: &rng)
        let id = s.remove(at: from)
        let to = Int.random(in: 0...s.count, using: &rng)
        s.insert(id, at: to)
        reorderTracked(m, s)
        claim(m, before: before)
        script.append("\(mac.device) moves paragraph \(from) to \(to)")
        acts += 1
        if from != to { happened(.moved) }
    }

    private mutating func split(_ m: Int) {
        let page = rig.macs[m].page()
        let splittable = held(m).filter { page[$0].text.split(separator: " ").count >= 2 }
        guard let i = splittable.randomElement(using: &rng) else { return }
        let words = page[i].text.split(separator: " ")
        let k = Int.random(in: 1..<words.count, using: &rng)
        let t = token
        act(m, "splits paragraph \(i) at word \(k) \(t)") {
            $0[i] = words[..<k].joined(separator: " ") + " \(t)"
            $0.insert(words[k...].joined(separator: " ") + " \(t)b", at: i + 1)
        }
        happened(.split)
    }

    private mutating func join(_ m: Int) {
        let mine = Set(held(m))
        let pairs = mine.filter { mine.contains($0 + 1) }.sorted()
        guard let i = pairs.randomElement(using: &rng) else { return }
        let t = token
        act(m, "joins paragraphs \(i) and \(i + 1) \(t)") {
            $0[i] = $0[i] + " " + $0[i + 1] + " \(t)"
            $0.remove(at: i + 1)
        }
        happened(.joined)
    }

    private mutating func crash(_ m: Int) async throws {
        let mac = rig.macs[m]
        try await mac.doc.performAutosave()
        if !mac.doc.pending.isEmpty() { happened(.crashWithTypingPending) }
        try await mac.crash()
        script.append("\(mac.device) autosaves and crashes")
    }

    /// Two Macs, each flushed, then `rig.exchange`. Both are flushed first so
    /// the exchange merges no pending typing (that is `typingUnderASync`).
    private mutating func exchange() async throws {
        let (a, b) = pair()
        try await rig.macs[a].flush()
        try await rig.macs[b].flush()
        try await rig.exchange(rig.macs[a], rig.macs[b])
        heard[a][b] = acts
        heard[b][a] = acts
        script.append("exchange \(rig.macs[a].device) <-> \(rig.macs[b].device)")
    }

    private mutating func pair() -> (Int, Int) {
        var idx = Array(rig.macs.indices)
        idx.shuffle(using: &rng)
        return (idx[0], idx[1])
    }

    /// A paragraph id both Macs' screens show, by index on each.
    private mutating func shared(_ a: Int, _ b: Int) -> (Int, Int)? {
        let pa = rig.macs[a].page(), pb = rig.macs[b].page()
        let common = pa.indices.filter { i in pb.contains { $0.id == pa[i].id } }
        guard let i = common.randomElement(using: &rng),
              let j = pb.firstIndex(where: { $0.id == pa[i].id }) else { return nil }
        return (i, j)
    }

    /// Both Macs type in one paragraph, flush, then exchange.
    private mutating func sameParagraph() async throws {
        let (a, b) = pair()
        guard let (i, j) = shared(a, b) else { return }
        let ta = token
        act(a, "types in paragraph \(i) \(ta)") { $0[i] += " \(ta)" }
        let tb = token
        act(b, "types in paragraph \(j) \(tb)") { $0[j] += " \(tb)" }
        try await exchange(a, b)
        happened(.sameParagraphExchanged)
    }

    private mutating func exchange(_ a: Int, _ b: Int) async throws {
        try await rig.macs[a].flush()
        try await rig.macs[b].flush()
        try await rig.exchange(rig.macs[a], rig.macs[b])
        script.append("exchange \(rig.macs[a].device) <-> \(rig.macs[b].device)")
    }

    /// A types and flushes; B types in the same paragraph and does NOT flush;
    /// A's lines are sent and B merges with its typing pending.
    private mutating func typingUnderASync() async throws {
        let (a, b) = pair()
        guard let (i, j) = shared(a, b) else { return }
        let ta = token
        act(a, "types in paragraph \(i) \(ta)") { $0[i] += " \(ta)" }
        try await rig.macs[a].flush()
        let tb = token
        act(b, "types in paragraph \(j) \(tb), unflushed") { $0[j] += " \(tb)" }
        try rig.macs[a].send(to: rig.macs[b])
        if !rig.macs[b].doc.pending.isEmpty() { happened(.mergeWithTypingUnflushed) }
        try await rig.macs[b].merge()
        script.append("\(rig.macs[a].device) sends; \(rig.macs[b].device) merges with typing pending")
    }

    /// `m` rewinds to an earlier op of its own, then types. A rewind is drawn
    /// only where the paragraph order is unchanged (target sequence = today's),
    /// where it changes some text, and where it changes only paragraphs `m`
    /// holds the latest version of (as `apart` types), so no other Mac's unseen version of a
    /// paragraph meets it: that would be `sameParagraph`'s loss, not this one.
    private mutating func rewind(_ m: Int) async throws {
        let mac = rig.macs[m]
        try await mac.flush()
        let log = try await mac.doc.opLog()
        let page = mac.page()
        let mine = Set(held(m))
        let candidates = log.dropLast().filter { $0.device == mac.device }.filter { op in
            let target = Deriver.derive(ops: log, upTo: .atOp(opId: op.opId, at: Date()))
            let changed = page.indices.filter {
                Deriver.visibleText(target.paragraphs[page[$0].id] ?? "") != page[$0].text
            }
            return target.sequence == mac.doc.sequence && !changed.isEmpty
                && changed.allSatisfy { mine.contains($0) }
        }
        guard let op = candidates.randomElement(using: &rng) else { return }
        let before = mac.page()
        try await oracle.asyncWriterAct(on: mac, restoring: true) {
            _ = try await mac.doc.restoreToOp(opId: op.opId)
        }
        if mac.page().map(\.text) != before.map(\.text) { happened(.rewindChangedText) }
        coldRead(mac, "rewind to \(op.opId)", into: &rewindMismatches)
        claim(m, before: before)
        script.append("\(mac.device) rewinds to its op \(op.opId)")
        acts += 1
        typeApart(m)
    }

    /// A suggests a whole-paragraph change to a paragraph B holds the latest
    /// version of; after an exchange its note reaches B, and B accepts it.
    /// The accept is B's writer act, wrapped.
    private mutating func suggestAndAccept() async throws {
        let (a, b) = pair()
        let (macA, macB) = (rig.macs[a], rig.macs[b])
        try await macA.flush()
        try await macB.flush()
        try await rig.exchange(macA, macB)
        heard[a][b] = acts
        heard[b][a] = acts
        script.append("exchange \(macA.device) <-> \(macB.device)")
        let page = macB.page()
        let onA = Set(macA.page().map(\.id))
        guard let i = held(b).filter({ onA.contains(page[$0].id) }).randomElement(using: &rng) else { return }
        let t = token
        let suggestion = "\(page[i].text) \(t)"
        let note = try await macA.doc.addAnnotation(
            kind: .suggestedChange, paragraphId: page[i].id, body: "suggestion \(t)",
            suggestedText: suggestion)
        try await macA.flush()
        try macA.send(to: macB)
        try await macB.merge()
        let before = macB.page()
        try await oracle.asyncWriterAct(on: macB) { try await macB.doc.acceptAnnotation(id: note) }
        let applied = macB.page().first { $0.id == page[i].id }?.text == suggestion
        XCTAssertTrue(applied, "premise: the accept spliced the suggestion (seed \(seed))")
        if applied {
            happened(.acceptApplied)
            accepted.append((note, page[i].id))
        }
        claim(b, before: before)
        script.append("\(macA.device) suggests on paragraph \(i) \(t); \(macB.device) receives it and accepts")
        acts += 1
    }

    /// Reopen & Revert on `m` of a suggestion `m` sees accepted, in a
    /// paragraph `m` holds the latest version of (as `apart` types: no other
    /// Mac's unseen version meets it). Half the time the writer first types in
    /// that paragraph and does not save, so the revert meets unsaved typing
    /// (plan 4, Task 4 fix round 1). The revert puts the text before the
    /// accept back, so it is a restoring act; what it takes off the page (the
    /// accepted text, and any unsaved typing) its writer saw.
    private mutating func revertAnAccept(_ m: Int) async throws {
        let mac = rig.macs[m]
        let page = mac.page()
        let mine = Set(held(m).map { page[$0].id })
        let statuses = Dictionary(
            mac.doc.annotations(filter: AnnotationFilter(statuses: nil)).map { ($0.id, $0.status) },
            uniquingKeysWith: { a, _ in a })
        let candidates = accepted.filter { mine.contains($0.pid) && statuses[$0.note] == .accepted }
        guard let pick = candidates.randomElement(using: &rng),
              let i = page.firstIndex(where: { $0.id == pick.pid }) else { return }
        let unsaved = Bool.random(using: &rng)
        if unsaved {
            let t = token
            act(m, "types in paragraph \(i) \(t), unsaved") { $0[i] += " \(t)" }
            happened(.typed)
        }
        let before = mac.page()
        try await oracle.asyncWriterAct(on: mac, restoring: true) {
            try await mac.doc.revertAcceptedAnnotation(id: pick.note)
        }
        let reverted = mac.doc.annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == pick.note }?.status == .open
        XCTAssertTrue(reverted, "premise: the revert reopened the suggestion (seed \(seed))")
        if reverted {
            happened(.revertApplied)
            if unsaved { happened(.revertOverUnsavedTyping) }
        }
        claim(m, before: before)
        script.append("\(mac.device) reverts the accept in paragraph \(i)\(unsaved ? " over unsaved typing" : "")")
        acts += 1
    }

    /// Edit Anyway with late history (design Part 4; final re-review N1). A
    /// writes the book and closes. B has the `.md` without the history
    /// (`reMintedCopy`), opens it and types in 1 to 3 paragraphs, flushed or
    /// not. A's history arrives and B merges; B types in a paragraph it had
    /// not touched. A opens again, so `settle` and `check` see both Macs.
    private mutating func editAnyway() async throws {
        let (a, b) = (rig.macs[0], rig.macs[1])
        await b.doc.close()
        for _ in 0..<Int.random(in: 1...3, using: &rng) { typeApart(0) }
        let withCompanion = shape == .editAnywayWithCompanion
        // Task 5b: in the companion shape A also deletes, moves or joins in
        // the same unsaved stretch, so the older version lacks that line too
        // and A's companion vouches the render's order and membership.
        var structural = false
        if withCompanion {
            let before = a.page().map(\.id)
            switch Int.random(in: 0...3, using: &rng) {
            case 0: delete(0)
            case 1: move(0)
            case 2: join(0)
            default: break
            }
            structural = a.page().map(\.id) != before
        }
        // The companion shape keeps A's log files as they stand before this
        // flush: the older version iCloud may hand B first, without the line
        // that writes the words A's companion names (whole-branch review I1).
        let older = withCompanion ? try snapshotOps(of: a) : nil
        try await a.flush()
        let aPage = a.page().map(\.text)
        let aTexts = Set(aPage)
        noteTwinsAtTheCopy()
        let aIds = a.page().map(\.id)
        await a.doc.close()
        // B's folder becomes the re-minted copy of A's, at B's own path. It
        // holds A's render companion (A flushed, then its close rendered):
        // the companion shape opens it with Edit Anyway, which reads it.
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        try await b.open(editingAnyway: withCompanion)
        if withCompanion {
            let named = try copiedCompanion(b)?.ids
            XCTAssertEqual(named, aIds, "premise: A's companion names B's copy whole (seed \(seed))")
            XCTAssertEqual(b.page().map(\.id), aIds, "Edit Anyway mints under the companion's ids (seed \(seed))")
            if named == aIds, b.page().map(\.id) == aIds { happened(.companionUsed) }
        }
        adoptCopiedTwins(1)
        let copied = b.page().map(\.text)
        try await checkReMint(b, copied: copied)
        countTwins(copied: copied, history: aPage)
        script.append("\(a.device) closes; \(b.device) opens the .md without its history (re-mint)")

        let n = b.page().count
        let touched = (0..<n).shuffled(using: &rng).prefix(Int.random(in: 1...3, using: &rng))
        for i in touched {
            let t = token
            act(1, "types in paragraph \(i) \(t)") { $0[i] += " \(t)" }
        }
        if Bool.random(using: &rng) {
            try await b.flush()
            script.append("\(b.device) flushes")
        }
        // Counted at the first arrival, partial or whole: a merge writes the
        // pending typing it meets.
        let pendingAtArrival = !b.doc.pending.isEmpty()
        if let older {
            let shown = b.page().map(\.text)
            let shownIds = b.page().map(\.id)
            try deliver(older, of: a, to: b)
            try await b.merge()
            let kept = Set(b.page().map(\.text))
            XCTAssertEqual(shown.filter { !kept.contains($0) }, [],
                           "no words leave B's page when A's history arrives without its newest line (seed \(seed))")
            // Task 5b: no paragraph the render lacked shows, none it showed
            // leaves, and the order is the render's.
            XCTAssertEqual(b.page().map(\.id), shownIds,
                           "B's paragraphs and their order hold at the partial arrival (seed \(seed))")
            if structural { happened(.orderArrivedWithoutItsLine) }
            let duplicates = b.doc.maughamNotes().filter {
                if case .possibleDuplicate = $0.kind { return true } else { return false }
            }
            XCTAssertEqual(duplicates.map(\.paragraphId), [],
                           "no \"may appear twice\" at the partial arrival: every id is A's own (seed \(seed))")
            happened(.historyArrivedWithoutItsNewestLine)
            script.append("an older version of \(a.device)'s log arrives, without its newest line; \(b.device) merges")
        }
        try a.send(to: b)
        happened(.historyAfterTyping)
        if pendingAtArrival { happened(.historyAfterPendingTyping) }
        try await b.merge()
        script.append("\(a.device)'s history arrives; \(b.device) merges")

        let page = b.page()
        let untouched = page.indices.filter { aTexts.contains(page[$0].text) }
        guard let i = untouched.randomElement(using: &rng) else {
            XCTFail("premise: B still shows a paragraph it had not touched (seed \(seed)): \(page.map(\.text))")
            return
        }
        let t = token
        act(1, "types in untouched paragraph \(i) \(t)") { $0[i] += " \(t)" }

        try await a.open()
        script.append("\(a.device) opens again")
    }

    /// Edit Anyway with the page AHEAD of the history (N1, design Part 4).
    /// A types in 1 or 2 paragraphs and autosaves without flushing, so its
    /// `.md` holds text its log does not, and B's folder becomes the re-minted
    /// copy of A's at that moment. Two variants, by the seed's parity:
    /// - even, order ahead too: before the autosave A also deletes a
    ///   neighbour of, moves, or adds a paragraph beside an ahead paragraph,
    ///   unflushed, so the copy's ORDER differs from A's logged order around
    ///   text no line holds. B opens at once.
    /// - odd, a late open: B opens the copy only after A has gone on, so B's
    ///   re-mint line is newer than A's later lines while B's page is the
    ///   old copy's.
    /// Then A types on in the ahead paragraphs, flushes, and makes 1 to 3
    /// structural changes (delete, move, add), flushing each. B types in 1 to
    /// 3 paragraphs A does not touch after the copy, and sometimes deletes or
    /// moves one more. A's history reaches B; B merges.
    private mutating func editAnywayAhead() async throws {
        let (a, b) = (rig.macs[0], rig.macs[1])
        let lateOpen = seed % 2 == 1
        await b.doc.close()
        let start = a.page().map(\.text)
        let ahead = Array(start.indices.shuffled(using: &rng).prefix(Int.random(in: 1...2, using: &rng)))
        for i in ahead {
            let t = token
            act(0, "types in paragraph \(i) \(t)") { $0[i] += " \(t)" }
        }
        let aheadTexts = ahead.map { a.page()[$0].text }
        var touched = Set(aheadTexts)
        if !lateOpen {
            let page = a.page()
            let h = page.firstIndex { $0.text == aheadTexts[0] }!
            let neighbour = [h - 1, h + 1].first { page.indices.contains($0) && !touched.contains(page[$0].text) }
            switch Int.random(in: 0..<3, using: &rng) {
            case 0 where neighbour != nil:
                touched.insert(page[neighbour!].text)
                deleteText(0, page[neighbour!].text)
            case 1:
                moveText(0, aheadTexts[0])
            default:
                let t = token
                act(0, "adds a paragraph after \(h) \(t)") { $0.insert("Added \(t).", at: h + 1) }
                happened(.added)
            }
        }
        try await a.doc.performAutosave()
        let md = try String(contentsOf: a.url, encoding: .utf8)
        let logged = try await a.logged()
        let mdAhead = aheadTexts.allSatisfy { md.contains($0) && !logged.contains($0) }
        XCTAssertTrue(mdAhead, "premise: the .md is ahead of A's log at the copy (seed \(seed))")
        if mdAhead { happened(.mdAheadAtCopy) }
        if !lateOpen, try await loggedSequence(a) != a.doc.sequence { happened(.orderAheadAtCopy) }
        let atCopy = a.page().map(\.text)
        noteTwinsAtTheCopy()
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        script.append("\(a.device) autosaves unflushed; \(b.device)'s folder gets the copied .md")
        if !lateOpen { try await openReMinted(b, expecting: atCopy) }

        // A, unsynced: on in the ahead paragraphs, then structure.
        for text in aheadTexts {
            guard let i = a.page().firstIndex(where: { $0.text == text }) else { continue }
            let t = token
            act(0, "types on in paragraph \(i) \(t)") { $0[i] += " \(t)" }
        }
        try await a.flush()
        var free = atCopy.filter { !touched.contains($0) }.shuffled(using: &rng)
        for _ in 0..<Int.random(in: 1...3, using: &rng) {
            var changed = true
            switch Int.random(in: 0..<3, using: &rng) {
            case 0 where free.count > 2:
                changed = deleteText(0, free.removeLast())
            case 1 where free.count > 2:
                changed = moveText(0, free.removeLast())
            default:
                add(0)
            }
            try await a.flush()
            if changed { happened(.aheadStructureChanged) }
        }
        // About half: A deletes one of the twins after the copy, so the copy
        // holds more of the repeated line than A's history (plan 5 Task 5).
        let twin = Self.twin(seed)
        if Bool.random(using: &rng), a.page().filter({ $0.text == twin }).count > 1,
           let k = free.firstIndex(of: twin) {
            free.remove(at: k)
            if deleteText(0, twin) { happened(.aheadStructureChanged) }
            try await a.flush()
        }
        // About half (fix wave C1): A types on in a paragraph the copy holds
        // as it was logged, so B's copy of it matches the original, and B
        // later deletes that copy, never having seen A's newer words. Drawn
        // from its own generator so the other acts' draws are unchanged.
        var aside = HistoryRNG(seed: seed &* 31 &+ 0xC1)
        var changedThenDeleted: String?
        if Bool.random(using: &aside), let k = free.firstIndex(where: { $0 != twin }),
           let i = a.page().firstIndex(where: { $0.text == free[k] }) {
            changedThenDeleted = free.remove(at: k)
            let t = token
            act(0, "types on in copied paragraph \(i) \(t)") { $0[i] += " \(t)" }
            try await a.flush()
        }
        if lateOpen {
            try await openReMinted(b, expecting: atCopy)
            let aLast = try await a.doc.opLog().filter { $0.device == a.device }.map(\.at).max()
            let bLast = try await b.doc.opLog().filter { $0.device == b.device }.map(\.at).max()
            if let aLast, let bLast, bLast > aLast { happened(.lateReMint) }
        }

        // B, on paragraphs A does not touch after the copy.
        let typing = Array(free.prefix(Int.random(in: 1...3, using: &rng)))
        free.removeFirst(typing.count)
        for text in typing {
            guard let i = b.page().firstIndex(where: { $0.text == text }) else { continue }
            let t = token
            act(1, "types in paragraph \(i) \(t)") { $0[i] += " \(t)" }
        }
        if Bool.random(using: &rng), let text = free.first {
            let changed = Bool.random(using: &rng) ? deleteText(1, text) : moveText(1, text)
            if changed { happened(.bReshaped) }
        }
        if let text = changedThenDeleted, deleteText(1, text) { happened(.bDeletedACopyAChanged) }
        // About half: B also types in the ahead paragraph(s), as it shows them.
        if Bool.random(using: &rng) {
            for text in aheadTexts {
                guard let i = b.page().firstIndex(where: { $0.text == text }) else { continue }
                let t = token
                act(1, "types in ahead paragraph \(i) \(t)") { $0[i] += " \(t)" }
                bTypedAhead = true
            }
            if bTypedAhead { happened(.aheadTypedByB) }
        }
        if Bool.random(using: &rng) {
            try await b.flush()
            script.append("\(b.device) flushes")
        }
        countTwins(copied: atCopy, history: a.page().map(\.text))
        try a.send(to: b)
        try await b.merge()
        script.append("\(a.device)'s history arrives; \(b.device) merges")
    }

    private mutating func openReMinted(_ b: SyncMac, expecting atCopy: [String]) async throws {
        let withCompanion = shape == .editAnywayAheadWithCompanion
        try await b.open(editingAnyway: withCompanion)
        if withCompanion, let named = try copiedCompanion(b)?.ids, named.contains(nil) {
            // Named ids taken in place and vouched; the rest fresh, i.e. not
            // vouched (Bootstrap vouches every id it takes).
            let page = b.page().map(\.id)
            let vouched = Set(b.doc._opLogMirror.last { $0.device == b.device && $0.kind == .bootstrap }?
                .vouched?.map(\.paragraphId) ?? [])
            let used = page.count == named.count
                && zip(page, named).allSatisfy { id, name in name.map { $0 == id } ?? true }
                && vouched == Set(named.compactMap { $0 })
            XCTAssertTrue(used, "Edit Anyway mints under the named ids and fresh elsewhere (seed \(seed))")
            if used { happened(.companionUsedInPart) }
        }
        adoptCopiedTwins(1)
        XCTAssertEqual(b.page().map(\.text), atCopy, "premise: B's re-mint shows the copied page (seed \(seed))")
        try await checkReMint(b, copied: atCopy)
    }

    /// A copy of `mac`'s own op-log files as they stand now.
    private func snapshotOps(of mac: SyncMac) throws -> URL {
        let ops = mac.dir.appendingPathComponent(".maugham/ops")
        let into = TestTemp.root.appendingPathComponent("older-ops-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: ops, to: into)
        return into
    }

    /// iCloud hands `to` the older version of `mac`'s own op-log files kept
    /// by `snapshotOps`.
    private func deliver(_ older: URL, of mac: SyncMac, to other: SyncMac) throws {
        let slug = DeviceSlug.make(from: mac.device).raw
        let theirs = other.dir.appendingPathComponent(".maugham/ops")
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: older.path) where name.contains(".\(slug).") {
            try Data(contentsOf: older.appendingPathComponent(name))
                .write(to: theirs.appendingPathComponent(name), options: .atomic)
        }
    }

    /// A's companion as B's copied folder holds it (B's own autosaves write
    /// B's file, never A's).
    private func copiedCompanion(_ b: SyncMac) throws -> RenderIds? {
        let url = try RenderIds.fileURL(
            projectRoot: b.dir, docId: b.doc.docId, device: DeviceSlug.make(from: rig.macs[0].device))
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try JSONDecoder().decode(RenderIds.self, from: data)
    }

    /// The paragraph order A's log holds, read cold from its folder.
    private func loggedSequence(_ mac: SyncMac) async throws -> [String] {
        Document.reconcile(derived: Deriver.deriveWithSequenceFallback(
            ops: try await OpLogStore(projectURL: mac.dir).load(docId: mac.doc.docId))).sequence
    }

    /// Whether the page changed.
    @discardableResult
    private mutating func deleteText(_ m: Int, _ text: String) -> Bool {
        guard let i = rig.macs[m].page().firstIndex(where: { $0.text == text }) else { return false }
        let before = rig.macs[m].page().count
        act(m, "deletes paragraph \(i)") { $0.remove(at: i) }
        guard rig.macs[m].page().count < before else { return false }
        happened(.deleted)
        return true
    }

    /// Whether the order changed.
    @discardableResult
    private mutating func moveText(_ m: Int, _ text: String) -> Bool {
        let mac = rig.macs[m]
        guard let id = mac.page().first(where: { $0.text == text })?.id else { return false }
        let before = mac.page()
        var s = mac.doc.sequence
        let from = s.firstIndex(of: id)!
        s.remove(at: from)
        var to = Int.random(in: 0...s.count, using: &rng)
        if to == from { to = (to + 1) % (s.count + 1) }
        s.insert(id, at: to)
        reorderTracked(m, s)
        claim(m, before: before)
        script.append("\(mac.device) moves paragraph \(from) to \(to)")
        acts += 1
        guard mac.doc.sequence != before.map(\.id) else { return false }
        happened(.moved)
        return true
    }

    // MARK: The door's acts (recorded, not guessed, plan 1 Task 10)

    /// A paragraph's name: the `{…}` token at its start, which every door
    /// act keeps there (a split's second half and a join's lower half carry
    /// none of their own at the start).
    /// The book paragraph a text belongs to: its name, or the name the
    /// words that replaced it stand for (`renamed`).
    private func nameOf(_ text: String) -> String? {
        Self.name(text) ?? ToldNotSilentPropertyTests.renamedName(text, renamed)
    }


    private static func name(_ text: String) -> String? {
        guard text.hasPrefix("{"), let close = text.firstIndex(of: "}") else { return nil }
        return String(text[...close])
    }

    /// Each book paragraph's owner: the paragraphs in blocks, one block per
    /// Mac, so each Mac owns neighbours it can join. In a shared history the
    /// book's paragraphs 3 and 4 are every Mac's.
    private mutating func placeTheBooksNotes() async throws {
        let n = rig.macs.count
        if sharedOwnership { happened(.sharedHistory) }
        for (k, p) in rig.macs[0].page().enumerated() {
            let m = min(k * n / 6, n - 1)
            owner[p.id] = sharedOwnership && (k == 2 || k == 3) ? Self.everyMac : m
            guard let name = Self.name(p.text) else { continue }
            try await addNote(m, on: p.id, name: name)
        }
    }

    /// A note on `pid` (named `name`), placed by `m`'s writer, which the
    /// oracle then follows by the name.
    private mutating func addNote(_ m: Int, on pid: String, name: String) async throws {
        let note = try await rig.macs[m].doc.addAnnotation(kind: .comment, paragraphId: pid, body: "on \(name)")
        notesByName[name, default: []].append(note)
        oracle.expect(note: note, onParagraphNamed: name)
    }

    /// The notes on `name`'s paragraph leave it with the paragraph (`gone`),
    /// or are expected on it again (`back`).
    private mutating func notes(of name: String?, back: Bool) {
        guard let name else { return }
        // Brought back as its own paragraph: no longer joined.
        if back { joinedInto[name] = nil }
        for named in [name] + namesJoined(into: name) {
            for note in notesByName[named] ?? [] {
                if back { oracle.expect(note: note, onParagraphNamed: named) } else { oracle.forget(note: note) }
            }
        }
    }

    /// The names joined into `name`'s paragraph, through joins of joins.
    private func namesJoined(into name: String) -> [String] {
        func home(_ n: String) -> String {
            var at = n, seen: Set<String> = []
            while let up = joinedInto[at], seen.insert(at).inserted { at = up }
            return at
        }
        return joinedInto.keys.filter { home($0) == name }.sorted()
    }

    /// The screen indices of the paragraphs `m` owns.
    private func owned(_ m: Int) -> [Int] {
        let page = rig.macs[m].page()
        return page.indices.filter { owner[page[$0].id] == m || owner[page[$0].id] == Self.everyMac }
    }

    /// The names `m`'s act changed (texts it changed, took off or set down),
    /// recorded as `m`'s edits (`editedBy`).
    private mutating func noteEditors(
        _ m: Int, before: [(id: String, text: String)], after: [(id: String, text: String)]
    ) {
        let was = Dictionary(before.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        let now = Dictionary(after.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        for p in before where now[p.id] != p.text { if let n = Self.name(p.text) { editedBy[n, default: []].insert(m) } }
        for p in after where was[p.id] != p.text { if let n = Self.name(p.text) { editedBy[n, default: []].insert(m) } }
    }

    /// A reopen gave the page it closed on: ids, words and order (I2).
    private mutating func reopened(_ mac: SyncMac, before: [(id: String, text: String)], at moment: String) {
        let after = mac.page()
        guard after.map(\.id) != before.map(\.id) || after.map(\.text) != before.map(\.text) else { return }
        reopenMismatches.append("\(mac.device) at \(moment): \(after.map { "\($0.id) \($0.text)" }) ≠ before \(before.map { "\($0.id) \($0.text)" })")
    }

    /// A merge on `m` after its checkpoint: the checkpoint ends, or, where
    /// this history keeps checkpoints across merges, is marked as having
    /// met another Mac's lines.
    private mutating func mergeCameAfterTheCheckpoint(_ m: Int) {
        guard checkpoints[m] != nil else { return }
        if checkpointsSurviveMerges { checkpointMerged.insert(m) } else { checkpoints[m] = nil }
    }

    /// UTF-16 offset of each paragraph's start in the screen's text.
    private static func starts(_ paras: [String]) -> [Int] {
        var out: [Int] = []
        var at = 0
        for p in paras {
            out.append(at)
            at += p.utf16.count + 2
        }
        return out
    }

    /// One door act on `m`: `edits` against the screen's text, applied here
    /// to make the text the binding delivers, and handed over through
    /// `SyncMac.edit`. Returns whether the door chose the identities (a
    /// fallback is recorded in `fellBack`, a failure of this shape).
    @discardableResult
    private mutating func door(
        _ m: Int, _ what: String, restoring: Bool = false, repeating: Bool = false, moving: Bool = false,
        _ edits: [CommittedEdit]
    ) -> Bool {
        let mac = rig.macs[m]
        let before = mac.page()
        let text = NSMutableString(string: mac.doc.displayText)
        XCTAssertEqual(text.components(separatedBy: "\n\n"), before.map(\.text), "premise: the screen is its paragraphs")
        for e in edits {
            text.replaceCharacters(in: NSRange(location: e.range.lowerBound, length: e.range.count), with: e.replacement)
        }
        oracle.writerAct(on: mac, restoring: restoring || moving, repeating: repeating, moving: moving) {
            mac.edit(edits, to: text as String)
        }
        noteEditors(m, before: before, after: mac.page())
        let chosen = mac.doc.lastIdentityOutcome != nil
        if !chosen { fellBack.append("\(mac.device) \(what): \(before.map(\.text)) → \(mac.page().map(\.text))") }
        let known = Set(before.map(\.id))
        for p in mac.page() where !known.contains(p.id) && owner[p.id] == nil { owner[p.id] = m }
        script.append("\(mac.device) \(what)\(chosen ? "" : " (FELL BACK)")")
        acts += 1
        return chosen
    }

    private mutating func doorStep(_ m: Int) async throws {
        if let at = crossAt, acts >= at {
            crossAt = nil
            try await crossIdenticalEdits()
            return
        }
        if let at = staleMirrorAt, acts >= at {
            staleMirrorAt = nil
            try await staleMirrorAfterAPeersEarlierLine()
            return
        }
        if let at = unseenRevertAt, acts >= at {
            unseenRevertAt = nil
            try await revertOverUnseenWords()
            return
        }
        switch Int.random(in: 0..<14, using: &rng) {
        case 0: try await doorExchange()
        case 1: try await doorAdd(m)
        case 2, 3: try await doorDelete(m)
        case 4: try await cutAndPaste(m)
        case 5: try await doorSplit(m)
        case 6: try await doorJoin(m)
        case 7, 8, 9: try await checkpointOrRevert(m)
        case 10, 11, 12: try await restore(m)
        default: doorType(m)
        }
    }

    /// Two Macs flush and exchange: each one's checkpoint ends (or meets
    /// the other's lines).
    private mutating func doorExchange() async throws {
        let (a, b) = pair()
        try await exchange(a, b)
        mergeCameAfterTheCheckpoint(a)
        mergeCameAfterTheCheckpoint(b)
    }

    /// **A revert over words its Mac had not seen tells** (round 2, the
    /// lead's ruling on review I2). Two Macs agree; `a` takes a checkpoint;
    /// `b` types in a paragraph both show, and `a` merges it; `b` types
    /// again, unsent; `a` reverts to its checkpoint (a later opId than
    /// `b`'s second typing). The Macs exchange, and on each the paragraph
    /// shows the checkpoint's words and a replaced-version note on it holds
    /// `b`'s unseen words, offered beside them. A Mac without that note is
    /// a `revertMismatches` entry; counted (`revertOverUnseenWords`) only
    /// where both show it.
    ///
    /// The oracle needs no change for it: `b`'s second words were never on
    /// `a`'s page, so `a`'s revert is not their seen-and-replaced excuse,
    /// and they must stand or be shown by a note (`leftThePage`). The note
    /// is on a paragraph both Macs edited, so the history's note count
    /// excuses it (`crossedNotes`); the check here is what asks for it.
    private mutating func revertOverUnseenWords() async throws {
        var idx = Array(rig.macs.indices)
        idx.shuffle(using: &unseenRng)
        let (a, b) = (idx[0], idx[1])
        let (macA, macB) = (rig.macs[a], rig.macs[b])
        try await exchange(a, b)
        mergeCameAfterTheCheckpoint(a)
        mergeCameAfterTheCheckpoint(b)
        let onB = macB.page()
        let both = macA.page().filter { p in Self.name(p.text) != nil && onB.contains { $0 == p } }
        guard let target = both.randomElement(using: &unseenRng) else { return }
        try await macA.flush()
        guard let pointer = macA.doc.opLogSnapshot.map(\.opId).max() else { return }
        func typeOnB(_ words: String) {
            let paras = macB.page().map(\.text)
            guard let i = macB.page().firstIndex(where: { $0.id == target.id }) else { return }
            let end = Self.starts(paras)[i] + paras[i].utf16.count
            door(b, "types \(words) in \(target.id) (to be reverted unseen)",
                 [CommittedEdit(range: end..<end, replacement: " \(words)", act: .typing)])
        }
        typeOnB(token)
        try await macB.flush()
        try macB.send(to: macA)
        try await macA.merge()
        mergeCameAfterTheCheckpoint(a)
        typeOnB(token)
        try await macB.flush()
        guard let unseen = macB.page().first(where: { $0.id == target.id })?.text,
              macA.page().first(where: { $0.id == target.id })?.text != unseen else { return }
        let before = macA.page()
        let um = UndoManager()
        try await oracle.asyncWriterAct(on: macA, restoring: true) {
            _ = try await macA.doc.revertToCheckpointUndoable(
                pointer: pointer, checkpointId: "ckpt-unseen-\(seed)-\(acts)", undoManager: um)
        }
        noteEditors(a, before: before, after: macA.page())
        coldRead(macA, "revert over unseen words", into: &revertMismatches)
        script.append("\(macA.device) reverts \(target.id) to \(target.text.debugDescription) over \(unseen.debugDescription), unseen")
        acts += 1
        try await exchange(a, b)
        var told = 0
        for mac in [macA, macB] {
            let notes = ToldNotSilentPropertyTests.replacedOnly(mac.doc.maughamNotes())
            let holds = notes.contains { note in
                guard case .replacedVersion(let facts) = note.kind else { return false }
                return note.paragraphId == target.id && facts.replacedText == unseen
                    && facts.standingText == target.text && facts.canUseTheOther
            }
            let shows = mac.page().first { $0.id == target.id }?.text
            if holds && shows == target.text {
                told += 1
            } else {
                revertMismatches.append("unseen words not told on \(mac.device): \(target.id) shows \(shows.debugDescription), "
                    + "notes \(notes.map(\.replacedText)) (want \(unseen.debugDescription) beside \(target.text.debugDescription))")
            }
        }
        if told == 2 { happened(.revertOverUnseenWords) }
        // Half the time the reverting writer presses ⌘Z: the words it saw
        // come back, and `b`'s, still off the page, stay in the note.
        guard Bool.random(using: &unseenRng) else { return }
        let reverted = macA.page()
        try await oracle.asyncWriterAct(on: macA, restoring: true) {
            um.undo()
            await macA.doc.awaitPendingUndoWork()
        }
        noteEditors(a, before: reverted, after: macA.page())
        coldRead(macA, "⌘Z of a revert over unseen words", into: &revertMismatches)
        happened(.revertUndone)
        script.append("\(macA.device) presses ⌘Z")
        acts += 1
        // The ⌘Z reaches `b` too (fix round N3): after an exchange both
        // Macs show the words `a` saw, and both still hold `b`'s unseen
        // words in the note; `b`'s page and a cold read of it are checked
        // as `a`'s are.
        try await exchange(a, b)
        coldRead(macB, "⌘Z of a revert over unseen words, on the other Mac", into: &revertMismatches)
        let seen = before.first { $0.id == target.id }?.text
        var undoneOnBoth = 0
        for mac in [macA, macB] {
            let shows = mac.page().first { $0.id == target.id }?.text
            let stillNoted = ToldNotSilentPropertyTests.replacedOnly(mac.doc.maughamNotes()).contains {
                $0.paragraphId == target.id && $0.replacedText == unseen
            }
            if shows != seen || !stillNoted {
                revertMismatches.append("⌘Z of a revert over unseen words on \(mac.device): \(target.id) shows "
                    + "\(shows.debugDescription) (want \(seen.debugDescription)), \(unseen.debugDescription) noted: \(stillNoted)")
            } else {
                undoneOnBoth += 1
            }
        }
        if undoneOnBoth == 2 { happened(.revertUndoneOnBothMacs) }
    }

    /// **Two identical edits crossing** (fix round 1, I1; the silent
    /// duplicate the whole-text fallback can reach, confirmed on main
    /// 0071d65b): two Macs that agree type the same words into the shared
    /// paragraphs P3 and P4 in crossed order, each flushing its first edit
    /// and leaving its second unsaved. Through the door each paragraph keeps
    /// its id, so the settle shows each once, with no note.
    private mutating func crossIdenticalEdits() async throws {
        let (a, b) = pair()
        // The repro's shape, exactly: P3 and P4 become the short paragraphs
        // "Beta." and "Gamma." (names and all: their notes are then two
        // Macs' to settle, excused below), and the same short words are
        // typed into each. Each then looks as much like its neighbour as
        // like its old self, the whole-text fallback's ambiguous case (its
        // likeness margin), where it mints a fresh id and the paragraph
        // shows twice; the door keeps both ids.
        let shown = rig.macs[a].page().map(\.text)
        guard ["{P3}", "{P4}"].allSatisfy({ name in shown.contains { $0.hasPrefix(name) } }) else { return }
        for name in ["{P3}", "{P4}"] { editedBy[name, default: []].formUnion([a, b]) }
        renamed["Beta"] = "{P3}"
        renamed["Gamma"] = "{P4}"
        guard doorReplace(a, "{P3}", with: "Beta."), doorReplace(a, "{P4}", with: "Gamma.") else { return }
        try await exchange(a, b)
        mergeCameAfterTheCheckpoint(a)
        mergeCameAfterTheCheckpoint(b)
        guard doorAppend(a, ", again", to: "Beta") else { return }
        try await rig.macs[a].flush()
        guard doorAppend(a, ", again", to: "Gamma"), doorAppend(b, ", again", to: "Gamma") else { return }
        try await rig.macs[b].flush()
        guard doorAppend(b, ", again", to: "Beta") else { return }
        let macs = rig.macs
        let text = { (m: Int, start: String) in macs[m].page().first { $0.text.hasPrefix(start) }?.text }
        if text(a, "Beta") == text(b, "Beta"), text(a, "Gamma") == text(b, "Gamma") { happened(.identicalCrossing) }
        script.append("(crossing identical edits on Beta and Gamma)")
    }

    /// **A stale autosave mirror meets a peer's earlier-minted line** (fix
    /// round 1, found at seed 11010): `b` adds a paragraph and saves, so its
    /// line is minted first; `a` types and saves after it, and autosaves
    /// with nothing unwritten (the pending file's order mirror); `b`'s line
    /// reaches `a`; `a` dies before another autosave and opens again. The
    /// reopen must give the page it closed on (`reopened`): the file did not
    /// see `b`'s line, so its order is not folded over `b`'s paragraph.
    /// Counted only when the ULID order really is the defect's (`b`'s line
    /// sorts before `a`'s newest).
    ///
    /// **Fix round 2 (M2, M8, N4).** Every door history meets it once (at a
    /// step drawn on `sideRng`), in one of five variants by its seed: as
    /// above; or `a` also, before the autosave, moves a paragraph (cut and
    /// paste) unsaved, deletes one unsaved, or deletes one, flushes, and
    /// brings it back unsaved by Recovered History's Restore or by ⌘Z. In
    /// those four, `b`'s line reaches `a`'s folder with no merge, and `a`
    /// dies. The file is stale and holds the
    /// move, deletion or return: the reopen keeps it (the paragraphs both
    /// pages hold in the order they had, the deleted one gone, the returned
    /// one back, `b`'s paragraph on the page). Before the crash the pending
    /// file is read: its `seen` is `a`'s lines, which exclude `b`'s.
    private mutating func staleMirrorAfterAPeersEarlierLine() async throws {
        let (a, b) = pair()
        let (macA, macB) = (rig.macs[a], rig.macs[b])
        // By the history's seed, not a draw: five variants over twelve
        // histories, each met at least twice (a draw left one unmet).
        let variant = Int(seed % 5)
        let idsB = Set(macB.page().map(\.id))
        try await doorAdd(b)
        let peersParagraph = macB.page().first { !idsB.contains($0.id) }?.id
        guard peersParagraph != nil else { return }
        try await macB.flush()
        let peerLine = macB.doc.opLogSnapshot.last?.opId ?? ""
        doorType(a)
        try await macA.flush()
        var unsaved: Stage?
        if variant == 1 { unsaved = try await unsavedMove(a) }
        if variant == 2 { unsaved = try await unsavedDeletion(a) }
        if variant == 3 || variant == 4 { unsaved = try await unsavedReturn(a, viaRestore: variant == 3) }
        try await macA.doc.performAutosave()
        let ownNewest = macA.doc.opLogSnapshot.map(\.opId).max() ?? ""
        let excluded = seenExcludes(peerLine, in: macA)
        let stamped = Self.pendingSeen(macA)
        // M8: the file on disk at the crash is the one checked above, so it
        // really was stale there (its `seen` excludes the peer's line); a
        // reopen from any other file is not counted.
        let staleAtTheCrash = { excluded && stamped != nil && Self.pendingSeen(macA) == stamped }
        guard let unsaved else {
            try await exchange(a, b)
            mergeCameAfterTheCheckpoint(a)
            mergeCameAfterTheCheckpoint(b)
            let before = macA.page()
            // N4's premise: the merge put the peer's paragraph on the page.
            if let peersParagraph, !before.contains(where: { $0.id == peersParagraph }) {
                reopenMismatches.append("\(macA.device): premise: the peer's paragraph was not on the page before the crash")
            }
            let stale = staleAtTheCrash()
            try await macA.crash()
            script.append("\(macA.device) dies with only its autosave mirror and opens again")
            reopened(macA, before: before, at: "a stale mirror after a peer's earlier line")
            if stale && peerLine < ownNewest { happened(.staleMirrorReopen) }
            return
        }
        let before = macA.page()
        // R4: what `b`'s lines leave each paragraph saying, read from its log
        // (what it sends), so the words of a paragraph they did not change
        // are checked too.
        let peersWords = Deriver.deriveWithSequenceFallback(ops: macB.doc.opLogSnapshot).paragraphs
            .mapValues(Deriver.visibleText)
        // And the order `b` arranged, which `a`'s page never saw: a move of
        // `b`'s stands over `a`'s lines that only added, deleted or returned
        // (plan 2a Task 6, D5: they record the order they started from).
        let peersOrder = macB.page().map(\.id)
        try macB.send(to: macA)
        let stale = staleAtTheCrash()
        try await macA.crash()
        mergeCameAfterTheCheckpoint(a)
        script.append("\(macB.device)'s line reaches \(macA.device), which dies with its unsaved \(unsaved.what) in the mirror and opens again")
        // `b`'s other unsent lines arrive too (its joins, deletions, typing),
        // so the page is not `before` plus one paragraph. What the file
        // must keep: the paragraphs both pages hold stand in `before`'s
        // order, but for a pair `b` moved (a reverted move breaks it), the deleted one stays gone,
        // `b`'s new paragraph is on the page, and a paragraph whose words
        // `b`'s lines leave as `a` had them keeps those words (R4: an older
        // text restored under a kept id breaks it).
        let page = macA.page()
        let after = page.map(\.id)
        let common = Set(after).intersection(before.map(\.id))
        // Each pair both pages hold keeps `before`'s order, except where
        // `b`'s page put them the other way (`b` moved one, unseen here) and
        // neither is `a`'s own unsaved move or return: there `b`'s order
        // stands. A returned paragraph keeps `before`'s order with every
        // paragraph `b` did not move, unless `b` moved the paragraph it
        // followed on `a`'s page (then where it goes among `b`'s moved
        // paragraphs is the placement's choice). "Moved on `b`'s page": off
        // a longest common subsequence of the two pages' shared order.
        func rank(_ ids: [String]) -> [String: Int] {
            Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        }
        let (rb, rp, ra) = (rank(before.map(\.id)), rank(peersOrder), rank(after))
        let shared = before.map(\.id).filter(common.contains)
        let ownMove = Set([unsaved.moved].compactMap { $0 })
        let placed = unsaved.returned
        let peerShared = peersOrder.filter { rb[$0] != nil && $0 != placed }
        let peerMoved = Self.offALongestCommonRun(before.map(\.id).filter { peerShared.contains($0) }, peerShared)
        let placedPredecessor: String? = placed.flatMap { r in
            guard let i = before.firstIndex(where: { $0.id == r }), i > 0 else { return nil }
            return before[i - 1].id
        }
        let keptOrder = shared.indices.allSatisfy { i in
            shared[(i + 1)...].allSatisfy { y in
                let x = shared[i]
                if x == placed || y == placed {
                    let other = x == placed ? y : x
                    if peerMoved.contains(other) || placedPredecessor.map(peerMoved.contains) == true { return true }
                    return (ra[x]! < ra[y]!) == (rb[x]! < rb[y]!)
                }
                var want = rb[x]! < rb[y]!
                if let px = rp[x], let py = rp[y], (px < py) != want, !ownMove.contains(x), !ownMove.contains(y) {
                    want = px < py
                }
                return (ra[x]! < ra[y]!) == want
            }
        }
        let deletionKept = unsaved.gone.map { !after.contains($0) } ?? true
        let movedStands = (unsaved.moved ?? unsaved.returned).map(after.contains) ?? true
        let peersStands = peersParagraph.map(after.contains) ?? false
        let shown = Dictionary(page.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        let wordsChanged = before.filter { common.contains($0.id) && peersWords[$0.id] == $0.text && shown[$0.id] != $0.text }
        let wordsKept = wordsChanged.isEmpty
        if !stale {
            reopenMismatches.append("\(macA.device) at a stale mirror's \(unsaved.what): the file at the crash was not the stale one checked")
        } else if keptOrder && deletionKept && movedStands && peersStands && wordsKept {
            happened(unsaved.situation)
        } else {
            reopenMismatches.append("\(macA.device) at a stale mirror's \(unsaved.what) (order kept \(keptOrder), deletion kept \(deletionKept), moved stands \(movedStands), peer's stands \(peersStands), words kept \(wordsKept): \(wordsChanged.map(\.text))): \(page.map { "\($0.id) \($0.text)" }) ≠ before \(before.map { "\($0.id) \($0.text)" })")
        }
        try await exchange(a, b)
        mergeCameAfterTheCheckpoint(b)
    }

    /// The ids of `a` off one longest common subsequence of `a` and `b`
    /// (both orders of the same ids): the ones `b` moved, against `a`.
    static func offALongestCommonRun(_ a: [String], _ b: [String]) -> Set<String> {
        let n = a.count, m = b.count
        guard n > 0, m > 0 else { return Set(a) }
        var t = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                t[i][j] = a[i] == b[j] ? t[i + 1][j + 1] + 1 : max(t[i + 1][j], t[i][j + 1])
            }
        }
        var on: Set<String> = [], i = 0, j = 0
        while i < n && j < m {
            if a[i] == b[j] { on.insert(a[i]); i += 1; j += 1 } else if t[i + 1][j] >= t[i][j + 1] { i += 1 } else { j += 1 }
        }
        return Set(a).subtracting(on)
    }

    /// What the stale-mirror act left unsaved, and the situation it counts.
    private struct Stage {
        let what: String
        let situation: ToldNotSilentPropertyTests.Situation
        var moved: String? = nil
        var gone: String? = nil
        var returned: String? = nil
    }

    /// `m` deletes a paragraph it owns and flushes (the deletion written),
    /// then brings it back: Recovered History's Restore (written at the
    /// press), or ⌘Z (its mark unwritten).
    private mutating func unsavedReturn(_ m: Int, viaRestore: Bool) async throws -> Stage? {
        let mac = rig.macs[m]
        let page = mac.page()
        guard page.count > 2, let i = owned(m).randomElement(using: &rng) else { return nil }
        let whole = Self.wholeParagraph(i, of: page.map(\.text))
        let gone = page[i]
        let name = Self.name(gone.text)
        door(m, "deletes paragraph \(i)", [CommittedEdit(range: whole.range, replacement: "", act: .typing)])
        notes(of: name, back: false)
        try await mac.flush()
        script.append("\(mac.device) flushes")
        if viaRestore {
            let orphan = RecoveredHistoryReport.Orphan(
                paragraphId: gone.id, text: gone.text,
                recordedPredecessors: RecoveredHistory.recordedPredecessors(of: [gone.id], in: mac.doc.opLogSnapshot)[gone.id])
            let before = mac.page()
            try await oracle.asyncWriterAct(on: mac, restoring: true) {
                _ = try await RecoveredHistorySheet.append(orphan, to: mac.doc, postureNow: { nil })
            }
            noteEditors(m, before: before, after: mac.page())
            script.append("\(mac.device) restores \(gone.text.debugDescription) from Recovered History")
        } else {
            let at = whole.range.lowerBound
            door(m, "undoes the deletion after the flush, unsaved", moving: true,
                 [CommittedEdit(range: at..<at, replacement: whole.text, act: .undo)])
        }
        notes(of: name, back: true)
        // Recovered History's Restore writes its line at once (the sheet's
        // press), so its file holds no mark: the variant is a written return
        // meeting a stale mirror. ⌘Z leaves the mark unwritten.
        guard mac.page().contains(where: { $0.id == gone.id }),
              viaRestore || mac.doc.pending.returnedIds.contains(gone.id) else { return nil }
        return Stage(what: viaRestore ? "Restore" : "⌘Z return",
                     situation: viaRestore ? .staleMirrorAfterARestore : .staleMirrorAfterAReturn,
                     returned: gone.id)
    }

    /// `m` cuts a paragraph it owns and pastes it elsewhere, unsaved.
    private mutating func unsavedMove(_ m: Int) async throws -> Stage? {
        let page = rig.macs[m].page()
        guard page.count > 2, let i = owned(m).randomElement(using: &rng) else { return nil }
        let whole = Self.wholeParagraph(i, of: page.map(\.text))
        let marker = "cut-\(seed)-\(acts)-stale"
        door(m, "cuts paragraph \(i), to move it unsaved", [CommittedEdit(range: whole.range, replacement: "", act: .cut(token: marker))])
        let name = Self.name(page[i].text)
        notes(of: name, back: false)
        let paras = rig.macs[m].page().map(\.text)
        let j = (i == 0) ? paras.count : 0
        let at: Int, pasted: String
        if j < paras.count {
            (at, pasted) = (Self.starts(paras)[j], page[i].text + "\n\n")
        } else {
            (at, pasted) = (Self.starts(paras)[j - 1] + paras[j - 1].utf16.count, "\n\n" + page[i].text)
        }
        door(m, "pastes it at \(j)", moving: true,
             [CommittedEdit(range: at..<at, replacement: pasted, act: .paste(token: marker))])
        notes(of: name, back: true)
        return Stage(what: "move", situation: .staleMirrorKeptAMove, moved: page[i].id)
    }

    /// `m` deletes a paragraph it owns, unsaved.
    private mutating func unsavedDeletion(_ m: Int) async throws -> Stage? {
        let page = rig.macs[m].page()
        guard page.count > 2, let i = owned(m).randomElement(using: &rng) else { return nil }
        let whole = Self.wholeParagraph(i, of: page.map(\.text))
        door(m, "deletes paragraph \(i), unsaved", [CommittedEdit(range: whole.range, replacement: "", act: .typing)])
        notes(of: Self.name(page[i].text), back: false)
        departed[m, default: []].append((page[i].id, page[i].text))
        return Stage(what: "deletion", situation: .staleMirrorKeptADeletion, gone: page[i].id)
    }

    /// M8: the pending file `mac` just wrote says it saw `mac`'s lines, and
    /// those exclude the peer's `line` (so the reopen finds it stale).
    @discardableResult
    private mutating func seenExcludes(_ line: String, in mac: SyncMac) -> Bool {
        let own = mac.doc.opLogSnapshot.map(\.opId)
        guard let recorded = Self.pendingSeen(mac) else {
            reopenMismatches.append("\(mac.device): the autosave wrote no pending file with `seen`")
            return false
        }
        if own.contains(line) || recorded != PendingBuffer.SeenLines(opIds: own) {
            reopenMismatches.append("\(mac.device): the pending file's `seen` does not exclude the peer's line")
            return false
        }
        return true
    }

    /// The `seen` of the pending file on `mac`'s disk now, nil where there is
    /// no file or it records none.
    private static func pendingSeen(_ mac: SyncMac) -> PendingBuffer.SeenLines? {
        let file = mac.dir.appendingPathComponent(
            ".maugham/pending/\(mac.doc.docId).\(DeviceSlug.make(from: mac.device).raw).pending.jsonl")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let seen = json["seen"], let bytes = try? JSONSerialization.data(withJSONObject: seen) else { return nil }
        return try? JSONDecoder().decode(PendingBuffer.SeenLines.self, from: bytes)
    }

    /// `m` selects the paragraph named `name` and types `words` over it,
    /// through the door; false where `m`'s page does not show it.
    private mutating func doorReplace(_ m: Int, _ name: String, with words: String) -> Bool {
        let paras = rig.macs[m].page().map(\.text)
        guard let i = paras.firstIndex(where: { $0.hasPrefix(name) }) else { return false }
        let from = Self.starts(paras)[i]
        let end = Self.starts(paras)[i] + paras[i].utf16.count
        door(m, "types \(words.debugDescription) over \(name)'s words",
             [CommittedEdit(range: from..<end, replacement: words, act: .typing)])
        return true
    }

    /// `m` types `words` before the final full stop of the paragraph that
    /// starts `start`, through the door (the same words on purpose on a
    /// second Mac); false where `m`'s page does not show it.
    private mutating func doorAppend(_ m: Int, _ words: String, to start: String) -> Bool {
        let paras = rig.macs[m].page().map(\.text)
        guard let i = paras.firstIndex(where: { $0.hasPrefix(start) }), paras[i].hasSuffix(".") else { return false }
        let end = Self.starts(paras)[i] + paras[i].utf16.count - 1
        door(m, "types \(words.debugDescription) in \(start)", repeating: true,
             [CommittedEdit(range: end..<end, replacement: words, act: .typing)])
        return true
    }

    /// What follows one of the six acts on `m`, before anything flushes it:
    /// nothing (left unsaved), another Mac's lines merged under it, or an
    /// autosave and a crash (the pending file is what recovers it).
    private mutating func moment(_ m: Int, after act: String) async throws {
        let mac = rig.macs[m]
        let drawn = ToldNotSilentPropertyTests.doorMoments[Int.random(in: 0..<3, using: &rng)]
        let unmet = ToldNotSilentPropertyTests.doorMoments.first {
            metBefore["\(act)/\($0)", default: 0] + doorCoverage["\(act)/\($0)", default: 0] == 0
        }
        let moment = unmet ?? drawn
        switch moment {
        case "underASync":
            let o = rig.macs.indices.filter { $0 != m }.randomElement(using: &rng)!
            try await rig.macs[o].flush()
            try rig.macs[o].send(to: mac)
            try await mac.merge()
            mergeCameAfterTheCheckpoint(m)
            script.append("\(rig.macs[o].device) sends; \(mac.device) merges before flushing")
        case "crash":
            try await mac.doc.performAutosave()
            let before = mac.page()
            try await mac.crash()
            reopened(mac, before: before, at: "a crash after \(act)")
            script.append("\(mac.device) autosaves and crashes")
        default:
            break
        }
        doorCoverage["\(act)/\(moment)", default: 0] += 1
    }

    private mutating func doorType(_ m: Int) {
        guard let i = owned(m).randomElement(using: &rng) else { return }
        let paras = rig.macs[m].page().map(\.text)
        let end = Self.starts(paras)[i] + paras[i].utf16.count
        let t = token
        door(m, "types in paragraph \(i) \(t)", [CommittedEdit(range: end..<end, replacement: " \(t)", act: .typing)])
        happened(.doorTyped)
    }

    /// A new named paragraph after one `m` owns, with a note half the time.
    private mutating func doorAdd(_ m: Int) async throws {
        guard let i = owned(m).randomElement(using: &rng) else { return }
        let paras = rig.macs[m].page().map(\.text)
        let end = Self.starts(paras)[i] + paras[i].utf16.count
        let name = "{A\(seed).\(acts)}"
        door(m, "adds \(name) after paragraph \(i)",
             [CommittedEdit(range: end..<end, replacement: "\n\n\(name) added.", act: .typing)])
        happened(.doorAdded)
        if Bool.random(using: &rng), let p = rig.macs[m].page().first(where: { $0.text.hasPrefix(name) }) {
            try await addNote(m, on: p.id, name: name)
        }
    }

    /// The range that takes paragraph `i` off the screen with one blank
    /// line, and the text an undo or a paste puts back there.
    private static func wholeParagraph(_ i: Int, of paras: [String]) -> (range: Range<Int>, text: String) {
        let starts = Self.starts(paras)
        if i < paras.count - 1 { return (starts[i]..<starts[i + 1], paras[i] + "\n\n") }
        let end = starts[i] + paras[i].utf16.count
        return ((starts[i - 1] + paras[i - 1].utf16.count)..<end, "\n\n" + paras[i])
    }

    /// `m` deletes a paragraph it owns (select it with its blank line,
    /// Delete); half the time ⌘Z at once, or after a flush, and the
    /// paragraph is back as itself with its notes. Otherwise it waits for
    /// a Restore or a revert.
    private mutating func doorDelete(_ m: Int) async throws {
        let mac = rig.macs[m]
        let page = mac.page()
        guard page.count > 2, let i = owned(m).randomElement(using: &rng) else { return }
        let whole = Self.wholeParagraph(i, of: page.map(\.text))
        let name = Self.name(page[i].text)
        door(m, "deletes paragraph \(i)", [CommittedEdit(range: whole.range, replacement: "", act: .typing)])
        notes(of: name, back: false)
        happened(.doorDeleted)
        guard Bool.random(using: &rng) else {
            departed[m, default: []].append((page[i].id, page[i].text))
            return
        }
        let flushed = Bool.random(using: &rng)
        if flushed {
            try await mac.flush()
            script.append("\(mac.device) flushes")
        }
        let at = whole.range.lowerBound
        door(m, "undoes the deletion", moving: true,
             [CommittedEdit(range: at..<at, replacement: whole.text, act: .undo)])
        notes(of: name, back: true)
        happened(.undoneDeletion)
        if flushed { happened(.undoneDeletionAcrossAFlush) }
        try await moment(m, after: "undoDeletion")
    }

    /// `m` cuts a paragraph it owns (its one-use marker on the pasteboard)
    /// and pastes it before another paragraph or at the end, sometimes
    /// across a flush: the first paste of the marker carries the paragraph.
    private mutating func cutAndPaste(_ m: Int) async throws {
        let mac = rig.macs[m]
        let page = mac.page()
        guard page.count > 2, let i = owned(m).randomElement(using: &rng) else { return }
        let whole = Self.wholeParagraph(i, of: page.map(\.text))
        let name = Self.name(page[i].text)
        let marker = "cut-\(seed)-\(acts)"
        door(m, "cuts paragraph \(i)", [CommittedEdit(range: whole.range, replacement: "", act: .cut(token: marker))])
        notes(of: name, back: false)
        let flushed = Bool.random(using: &rng)
        if flushed {
            try await mac.flush()
            script.append("\(mac.device) flushes")
        }
        let paras = mac.page().map(\.text)
        let j = Int.random(in: 0...paras.count, using: &rng)
        let at: Int, pasted: String
        if j < paras.count {
            (at, pasted) = (Self.starts(paras)[j], page[i].text + "\n\n")
        } else {
            (at, pasted) = (Self.starts(paras)[j - 1] + paras[j - 1].utf16.count, "\n\n" + page[i].text)
        }
        door(m, "pastes it at \(j)", moving: true,
             [CommittedEdit(range: at..<at, replacement: pasted, act: .paste(token: marker))])
        notes(of: name, back: true)
        happened(.cutPasteMove)
        if flushed { happened(.cutPasteMoveAcrossAFlush) }
        try await moment(m, after: "cutPaste")
    }

    /// A blank line made inside a paragraph `m` owns, with a word typed on
    /// each side (so each half is a new text): the first half keeps the
    /// paragraph, its name and its notes.
    private mutating func doorSplit(_ m: Int) async throws {
        let page = rig.macs[m].page()
        let splittable = owned(m).filter { page[$0].text.split(separator: " ").count >= 2 }
        guard let i = splittable.randomElement(using: &rng) else { return }
        let words = page[i].text.split(separator: " ")
        let k = Int.random(in: 1..<words.count, using: &rng)
        let space = Self.starts(page.map(\.text))[i] + words[..<k].joined(separator: " ").utf16.count
        let t = token
        door(m, "splits paragraph \(i) at word \(k) \(t)",
             [CommittedEdit(range: space..<(space + 1), replacement: " \(t)\n\n\(t)b ", act: .typing)])
        // A name joined into this paragraph whose words went to the second
        // half: its notes are whole-paragraph notes, which stay on the first
        // half (plan 2a Task 2), so they are this paragraph's now.
        if let upper = Self.name(page[i].text) {
            let second = words[k...].joined(separator: " ")
            for lower in namesJoined(into: upper) where second.contains(lower) {
                for note in notesByName[lower] ?? [] { oracle.expect(note: note, onParagraphNamed: upper) }
                notesByName[upper, default: []] += notesByName[lower] ?? []
                notesByName[lower] = nil
                joinedInto[lower] = nil
            }
        }
        happened(.doorSplit)
        try await moment(m, after: "split")
    }

    /// Two neighbours `m` owns become one: the upper keeps its identity and
    /// notes; the lower's notes follow it into the upper, open (plan 2a
    /// Task 6), where the door chose the join; a delivery that fell back
    /// records none, and they leave with the lower paragraph.
    private mutating func doorJoin(_ m: Int) async throws {
        let page = rig.macs[m].page()
        let mine = Set(owned(m))
        guard let i = mine.filter({ mine.contains($0 + 1) }).sorted().randomElement(using: &rng) else { return }
        let paras = page.map(\.text)
        let starts = Self.starts(paras)
        let t = token
        door(m, "joins paragraphs \(i) and \(i + 1) \(t)",
             [CommittedEdit(range: (starts[i] + paras[i].utf16.count)..<starts[i + 1], replacement: " \(t) ", act: .typing)])
        // Premise (review M7): the door read this Backspace as a join. A
        // regression that chose no join would otherwise be forgiven below
        // (the paragraph's notes forgotten); it is a failure of the
        // `fellBack` shape.
        if let outcome = rig.macs[m].doc.lastIdentityOutcome, outcome.absorbed.isEmpty {
            fellBack.append("\(rig.macs[m].device) joins \(i) and \(i + 1): the door chose no join")
        }
        if let lower = Self.name(paras[i + 1]), let upper = Self.name(paras[i]),
           !(rig.macs[m].doc.lastIdentityOutcome?.absorbed.isEmpty ?? true) {
            joinedInto[lower] = upper
        } else {
            notes(of: Self.name(paras[i + 1]), back: false)
        }
        happened(.doorJoin)
        try await moment(m, after: "join")
    }

    /// With no checkpoint, `m` flushes and takes one (⌘S). With one and a
    /// page that has changed since, `m` reverts to it: the page must be
    /// the checkpoint's exactly (ids, words, order) where no merge came
    /// since, the notes of every paragraph it holds expected back, and those
    /// of every paragraph written since gone with it. Where a merge came
    /// since (`checkpointsSurviveMerges`), the revert meets another Mac's
    /// lines: which of them stand is the revert's rules' to say (RULING-57,
    /// RULING-68), so only the cold read and the told oracle judge it. Half
    /// the time ⌘Z follows at once: the page before the revert, exactly.
    private mutating func checkpointOrRevert(_ m: Int) async throws {
        let mac = rig.macs[m]
        guard let checkpoint = checkpoints[m], checkpoint.page.map(\.id) != mac.page().map(\.id)
                || checkpoint.page.map(\.text) != mac.page().map(\.text) else {
            try await mac.flush()
            guard let pointer = mac.doc.opLogSnapshot.map(\.opId).max() else { return }
            checkpoints[m] = (pointer, mac.page())
            checkpointMerged.remove(m)
            script.append("\(mac.device) takes a checkpoint")
            return
        }
        let merged = checkpointMerged.contains(m)
        let before = mac.page()
        let um = UndoManager()
        try await oracle.asyncWriterAct(on: mac, restoring: true) {
            _ = try await mac.doc.revertToCheckpointUndoable(
                pointer: checkpoint.pointer, checkpointId: "ckpt-\(seed)-\(acts)", undoManager: um)
        }
        let after = mac.page()
        noteEditors(m, before: before, after: after)
        if merged {
            happened(.revertAfterAMerge)
        } else if after.map(\.id) != checkpoint.page.map(\.id) || after.map(\.text) != checkpoint.page.map(\.text) {
            revertMismatches.append("\(mac.device): \(after.map(\.text)) ≠ the checkpoint's \(checkpoint.page.map(\.text))")
        }
        coldRead(mac, "revert", into: &revertMismatches)
        // Only what the revert changed on this page: a paragraph another Mac
        // took off since, unseen here, is not this revert's to bring back.
        let (namedBefore, namedAfter) = (Set(before.compactMap { Self.name($0.text) }),
                                         Set(after.compactMap { Self.name($0.text) }))
        for name in namedBefore.subtracting(namedAfter) { notes(of: name, back: false) }
        for name in namedAfter.subtracting(namedBefore) { notes(of: name, back: true) }
        let (was, now) = (Set(before.map(\.id)), Set(after.map(\.id)))
        if !now.subtracting(was).isEmpty { happened(.revertBroughtBack) }
        if !was.subtracting(now).isEmpty { happened(.revertRemoved) }
        departed[m] = departed[m]?.filter { !now.contains($0.id) }
        happened(.checkpointReverted)
        script.append("\(mac.device) reverts to its checkpoint\(merged ? " (a merge came since)" : "")")
        acts += 1
        if Bool.random(using: &rng) {
            try await oracle.asyncWriterAct(on: mac, restoring: true) {
                um.undo()
                await mac.doc.awaitPendingUndoWork()
            }
            let undone = mac.page()
            noteEditors(m, before: after, after: undone)
            if undone.map(\.id) != before.map(\.id) || undone.map(\.text) != before.map(\.text) {
                revertMismatches.append("\(mac.device) ⌘Z: \(undone.map(\.text)) ≠ before the revert \(before.map(\.text))")
            }
            coldRead(mac, "⌘Z of a revert", into: &revertMismatches)
            for name in namedAfter.subtracting(namedBefore) { notes(of: name, back: false) }
            for name in namedBefore.subtracting(namedAfter) { notes(of: name, back: true) }
            departed[m] = departed[m]?.filter { !Set(undone.map(\.id)).contains($0.id) }
            happened(.revertUndone)
            script.append("\(mac.device) presses ⌘Z")
            acts += 1
        }
        try await moment(m, after: "revert")
    }

    /// What a cold read of `mac`'s log says now, read without reopening (a
    /// reopen per act costs the budget): a line that writes its own order
    /// (a revert's, its ⌘Z's, a rewind's) must carry the order, membership
    /// and words itself, not leave them to the page. A later act's burst
    /// would restate the page's order and hide it.
    private func coldRead(_ mac: SyncMac, _ what: String, into mismatches: inout [String]) {
        let cold = Document.reconcile(derived: Deriver.deriveWithSequenceFallback(ops: mac.doc.opLogSnapshot))
        let coldPage = cold.sequence.map { (id: $0, text: Deriver.visibleText(cold.paragraphs[$0] ?? "")) }
        let page = mac.page()
        guard coldPage.map(\.id) != page.map(\.id) || coldPage.map(\.text) != page.map(\.text) else { return }
        mismatches.append("\(mac.device) \(what), cold: \(coldPage.map { "\($0.id) \($0.text)" }) ≠ the page \(page.map { "\($0.id) \($0.text)" })")
    }

    /// Recovered History's Restore of a paragraph `m` deleted: it comes back
    /// under its own id, after the paragraph it last followed, with its notes.
    private mutating func restore(_ drawn: Int) async throws {
        // The drawn Mac, or another with a deletion to restore (fix round 1:
        // a Restore drawn on a Mac with none was a lost act, and restore then
        // underASync went unmet).
        let m = departed[drawn]?.isEmpty == false ? drawn
            : departed.keys.sorted().first { departed[$0]?.isEmpty == false } ?? drawn
        let mac = rig.macs[m]
        let onPage = Set(mac.page().map(\.id))
        guard let gone = (departed[m] ?? []).filter({ !onPage.contains($0.id) }).randomElement(using: &rng) else {
            return
        }
        let ops = mac.doc.opLogSnapshot
        let orphan = RecoveredHistoryReport.Orphan(
            paragraphId: gone.id, text: gone.text,
            recordedPredecessors: RecoveredHistory.recordedPredecessors(of: [gone.id], in: ops)[gone.id])
        // Where it goes, read off the recorded order alone (I2): after the
        // nearest predecessor that stands now, first where it was first, the
        // chapter's end where none stands or no order held it.
        let page = mac.page()
        let expectedAfter: String??
        if let preds = orphan.recordedPredecessors {
            expectedAfter = preds.isEmpty ? .some(nil) : preds.first { p in page.contains { $0.id == p } }.map { .some($0) }
        } else {
            expectedAfter = nil
        }
        var returned: String?
        try await oracle.asyncWriterAct(on: mac, restoring: true) {
            returned = try await RecoveredHistorySheet.append(orphan, to: mac.doc, postureNow: { nil })
        }
        let now = mac.page()
        noteEditors(m, before: page, after: now)
        if returned != gone.id || !now.contains(where: { $0.id == gone.id }) {
            restoreMismatches.append("\(mac.device): \(gone.text.debugDescription) came back as \(returned ?? "nothing")")
        } else if let k = now.firstIndex(where: { $0.id == gone.id }) {
            let placed: Bool
            switch expectedAfter {
            case .some(.some(let p)): placed = k > 0 && now[k - 1].id == p
            case .some(.none): placed = k == 0
            case .none: placed = k == now.count - 1
            }
            if !placed {
                restoreMismatches.append("\(mac.device): \(gone.text.debugDescription) set down at \(k) of \(now.map(\.text)); recorded predecessors \(orphan.recordedPredecessors ?? [])")
            }
        }
        notes(of: Self.name(gone.text), back: true)
        departed[m]?.removeAll { $0.id == gone.id }
        happened(.restored)
        script.append("\(mac.device) restores \(gone.text.debugDescription) from Recovered History")
        acts += 1
        try await moment(m, after: "restore")
    }
}
