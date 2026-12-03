# A Paragraph Leaves Only When Someone Deletes It: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** paragraph membership comes from text and explicit, witnessed deletions. The order line only arranges paragraphs, so no device's stale order takes a paragraph out of the text. This closes #162.

**Architecture:**
- Two new optional fields on `Op`: a step-2 marker, and `removed` entries, each naming a paragraph and the change it deleted.
- `Deriver` (MaughamCore) resolves membership, order and re-mint aliases. It returns a `sequence` that already lists exactly the members in order, so roughly 35 calling files are unchanged.
- The Mac's order writers record removals and mark their lines.
- The phone writes no order and needs no code change.

**Tech Stack:** Swift, MaughamCore (SPM, Apple frameworks only), XCTest. Gates: `./scripts/test.sh core|fast|full|phone|only`, plus the register's ExperimentTests.

**Spec:** `docs/superpowers/specs/2026-12-03-paragraph-order-step2-design.md` (APPROVED 2026-12-03). It is the contract. Where code disagrees with it, stop and report; don't bend the rule. Step 1's spec, `docs/superpowers/specs/2026-12-02-paragraph-order-step1-design.md`, and its built code on this branch are the starting point.

Branch `claude/hardening-2026-11-30c`. This runs as batch 3's Task 1e, before Task 2 of `docs/superpowers/plans/2026-11-30-hardening-issues-153-157.md`. SDD workspace: `.superpowers/sdd/2026-11-30-hardening-issues-153-157/` (reports `task-1e-N-report.md`).

## Global Constraints

- **The membership rule.** A paragraph is a member when all three hold:
  - it has text from a manuscript-applying line (`Deriver.appliesToManuscript`, tripwire 44: the one classifier, its callers named);
  - the line that first gave it text (`prior == nil`) is among the trusted lines `derive` is handed (rule 2a, RULING-67). **Superseded after the Task 2 check:** creation is explicit, `created` and `restored` on step-2 lines; spec rules 2a and 3 govern;
  - no removal covers it. A removal covers a paragraph when the paragraph's latest *visible* text equals the visible text of the witness change. "Visible" means the text as `Materializer` renders it to the `.md`: anchors stripped, ADR 0019. Use that same transform; don't write a second one.
- **Naming a paragraph in an order never brings it back.** Only a new text change does.
- **A log with no step-2 line derives byte-identically to today.** That includes T-2 between old builds and quiet re-mints in old logs.
- **The rule lives once, in Core** (tripwire 19). No schema bump that refuses old readers. Every load still goes through `Document.load`.
- **Determinism.** The result is independent of the order lines are handed to `derive`. Keep the existing `opOrder` sort.
- **RULING numbers.** RULING-68 is T-2 "keep" (Denver, 2026-12-03); it applies RULING-20. RULING-66 stays reserved for batch 3's Task 5. RULING-67 stands unchanged.
- **Test ids.** Tests crossing the `.md` ↔ op-log boundary use 4-character paragraph ids from the valid alphabet (tripwire 8).
- **Running gates.** Run every gate in the foreground, one at a time; never in the background, never batched. Run `./gen.sh` after adding a file. Check `pgrep -x xcodebuild` before a gate.

## Review Focus

1. **Delete, then undo on the same Mac before any sync.** The paragraph comes back on both Macs, because the undo writes its text as a new change. Pinned in Task 4.
2. **Join two paragraphs while the peer, unaware, types in the one joined away.** It comes back with the peer's words (RULING-68). The joined text keeps the first half too: duplication, never loss. Pinned in Task 4.
3. **Rewind or checkpoint revert across a period in which the peer added a paragraph and later typed in it.** The rewind removes it, witnessing what it saw. Typing the peer adds later, unseen, brings it back. Pinned in Task 4.
4. **Delete every paragraph.** The text is empty on both Macs, and the old empty-bootstrap junk guard still holds. Pinned in Task 2.
5. **A long log.** Derive over a synthetic 20,000-line log with 50 re-mint paragraphs and 500 removals takes no more than 2× today's `derive` on the same log, as a `measure` comparison. Pinned in Task 3 (as built: a step-count bound with a 3× wall-clock backstop; see Task 3).

---

### Task 1: The line format (Core)

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Op.swift`
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/OpOrderFieldsTests.swift` (create; run `./gen.sh`)

**Interfaces:**
- Produces:
  - `Op.Removal: Codable, Equatable, Sendable` with `paragraphId: String` (key `paragraph_id`) and `witness: String` (an opId; key `witness`).
  - `Op.removed: [Removal]?` (key `removed`).
  - `Op.orderRule: Int?` (key `order_rule`; value `2` marks a step-2 line).
  - `Op.init` gains `removed: [Removal]? = nil, orderRule: Int? = nil`, placed last, so every existing call compiles unchanged.
  - `public static let currentOrderRule = 2` on `Op`.

- [ ] **Step 1: Write the failing tests.**
  - `test_aLineWithoutTheNewFieldsEncodesByteForByteAsBefore`: encode an `Op` built without the new fields, with the store's encoder (`JSONLAppendStore<Op>` date strategy, `.sortedKeys`). Assert the bytes equal a committed literal line taken from an existing fixture.
  - `test_aStep2LineRoundTrips`: `removed: [Removal(paragraphId: "abcd", witness: <ulid>)]`, `orderRule: 2`. Decode equals encode.
  - `test_anOldReaderIgnoresTheNewFields`: decode a step-2 line's JSON into a local `Codable` struct that mirrors today's `Op` keys only. It must succeed. This proves an older phone tolerates the line.
- [ ] **Step 2:** `./scripts/test.sh core`. Expected: the tests fail to compile (`removed` is not a member).
- [ ] **Step 3:** Add the fields and `CodingKeys` entries. Synthesized `Codable` omits a nil optional, which keeps step 1's bytes.
- [ ] **Step 4:** `./scripts/test.sh core`. Expected: all pass.
- [ ] **Step 5:** Commit: "Op: removed and order_rule fields (step 2 line format)".

### Task 2: Membership and order in `Deriver` (Core)

**Files:**
- Create: `Packages/MaughamCore/Sources/MaughamCore/ParagraphMembership.swift`. This holds the fold: the old-line reset, rules 2, 2a and 4, and coverage.
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Deriver.swift`. Both `derive(ops:)` and `deriveWithSequenceFallback(ops:)` route through it.
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/ParagraphMembershipTests.swift` (create).

**Interfaces:**
- Consumes: Task 1's fields.
- Produces:
  - `DerivedState` is unchanged in shape. Its `sequence` now lists exactly the members in resolved order, and `paragraphs` holds the members only. An all-old log returns exactly today's value.
  - `DerivedState.latestChange: [String: String]` maps each member to the opId of its latest visible-text change. Task 4 reads it to pick a witness. Changes that alter no visible text don't advance it.
  - `Deriver.visibleText(_ raw: String) -> String`: the one visible transform, delegating to what `Materializer` uses.

Fold, in `opOrder`:
- An **old order line** (`sequence != nil`, `orderRule == nil`) resets membership to the ids it names that have text. Old text lines apply exactly as today.
- On a **step-2 line**, text changes apply. A change with `prior == nil` records that id's creating line. `removed` entries are collected. Its `sequence`, when present, becomes the newest arrangement.
- **At the end:**
  - members are the ids with text whose creating line is present and that no removal covers;
  - the order is the newest arrangement's members, with every other member inserted after its predecessor in the newest line that names it, applied repeatedly;
  - members with no such line go last, in first-appearance order.
- **Confirm first:** every line that mints a paragraph writes it with `prior == nil`, and no other change does. Use grep and the code. If false, stop and report (spec rule 2a).

- [ ] **Step 1: Write the failing tests.** Build ops by hand: two device strings, ULIDs in a fixed order.
  - `test_anAllOldLogDerivesExactlyAsToday`: fold the op logs Core's existing deriver tests build (find them with `grep -l "Deriver.derive" Packages/MaughamCore/Tests`), plus the step-1 shapes from `task-1c-review.md`'s table, written as all-old lines, plus a seeded random mix of 200 old-line logs. Compare with a frozen copy of today's `derive`, kept test-side as `LegacyDeriver` (copied verbatim, test target only). Assert equal for both `derive` and `deriveWithSequenceFallback`.
  - `test_aStep2OrderThatOmitsAPeersParagraphKeepsIt`: the paragraph is present, after its predecessor.
  - `test_aWitnessedRemovalTakesTheParagraph`
  - `test_typingTheDeleterNeverSawBringsItBack`: RULING-68. The removal's witness is change W, and a later change adds a word.
  - `test_aWriteThatAddsNoVisibleTextDoesNotBringItBack`: a later change differs from W only in an anchor.
  - `test_aStaleStep2OrderNamingARemovedParagraphDoesNotBringItBack`
  - `test_anUntrustedCreationLeavesThoughTypedIn`: the creating line is not handed to `derive`, but a trusted typing line for that id is.
  - `test_deletingEveryParagraphLeavesNothing`, plus the empty-bootstrap junk guard (Review Focus 4).
  - `test_theResultIsIndependentOfInputOrder`: shuffle each case 20× with a seeded generator.
  - `test_aStep2TextChangeAfterAnOldOrderThatOmittedItIsKept`: a mixed log.
- [ ] **Step 2:** `./scripts/test.sh core`. Expected: the step-2 cases fail and `test_anAllOldLogDerivesExactlyAsToday` passes, since today's code equals `LegacyDeriver`.
- [ ] **Step 3:** Implement `ParagraphMembership` and route both derive functions through it.
- [ ] **Step 4:** `./scripts/test.sh core`. All pass. Then `./scripts/test.sh fast`. Expected: green. The Mac writes no step-2 lines yet, so nothing on the Mac changes.
- [ ] **Step 5:** Commit: "Deriver: a paragraph leaves only by a witnessed removal (step 2 fold)".

### Task 3: The re-mint alias fold (Core)

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/ParagraphMembership.swift`
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/ReMintAliasTests.swift` (create)

**Interfaces:**
- Consumes: Task 2's fold.
- Produces: no new API. Aliases are internal to the fold, and `sequence` and `paragraphs` use original ids only.

The rule is in spec § Re-mints. It applies only once the log holds a step-2 line.
- **As built:** the alignment is anchors-first, not a strict LCS, and decided once per re-mint before the fold. The spec's Re-mints section describes it. The original wording follows.
- Align each later bootstrap's paragraphs against the original ids with a longest-common-subsequence alignment. A paragraph matches an id when its visible text equals any visible text that id ever had in the trusted log. Ties break by position, then id.
- A matched id is an alias. Its bootstrap text is not applied.
- Later changes, removals and order names under the alias mean the original.
- Unmatched ids stay members under their own ids.
- Step 1's "a re-mint's order is skipped" (first-bootstrap-wins) stays.

- [ ] **Step 1: Write the failing tests.**
  - `test_aQuietReMintShowsNothingTwice`: original A has 3 paragraphs. B's re-mint copies them, and a step-2 line from B names B's ids in an order. Derive shows 3 paragraphs.
  - `test_typingUnderAnAliasLandsOnTheOriginal`
  - `test_aCopyOfAnOlderVersionStillAligns`: A edited paragraph 2 after B's copy was taken.
  - `test_aCopyParagraphTheOriginalNeverHadStays`: the I-1 shape, placed between its aliased neighbours.
  - `test_aReMintsBootstrapTextNeverOverwritesNewerWords`
  - `test_anAllOldLogWithAQuietReMintDerivesAsToday`
  - `test_aLongLogDerivesWithinTwiceTodaysTime`: Review Focus 5, using `measure` against `LegacyDeriver`.
  - **As built (deviation):** the test is `test_aLongLogDerivesInBoundedSteps`. A 2× wall-clock comparison was flake-prone on a shared machine (Task 3 review I2), so it bounds counted steps instead (one pass; changes and index probes at most the log's changes; alignment work linear in the copy, up to a log factor) over three logs (all-old, step-2, and a whole re-mint of a 330-scene screenplay), with a wall-clock backstop of at most 3× today's deriver, best of 11 interleaved runs.
- [ ] **Step 2:** `./scripts/test.sh core`. Expected: the alias cases fail.
- [ ] **Step 3:** Implement the alignment and alias map.
- [ ] **Step 4:** `./scripts/test.sh core`. All pass.
- [ ] **Step 5:** Commit: "Deriver: a re-mint aliases onto the original ids (no chapter twice)".

### Task 4: The Mac writes step-2 lines

**Files:**
- Modify: `Maugham/OpLog/Document.swift` (`emitBurst`, delete and join paths, `reorder`)
- Modify: `Maugham/OpLog/PendingBuffer.swift`
- Modify: every other writer of a non-nil `sequence` or manuscript text. Start from `grep -n "sequence:" Maugham/OpLog/*.swift`. The writers with a non-nil `sequence` are:
  - `Document+Annotations.swift:1622` (reopen)
  - `Document+Load.swift:686`, `:709` (recovery)
  - `Document+Rewind.swift:132`, `:514`
  - `TaskAnchorAlignment.swift:192`, `:200`
  - the checkpoint revert and partial restore paths (find them from `Restore.swift` and `PartialRestorePicker`)
  - accept and revert, where they take or restore a paragraph
- Test: `MaughamTests/OpLog/ParagraphOrderTests.swift` and `MaughamTests/OpLog/MergeTypingTests.swift`

**Interfaces:**
- Consumes:
  - `Op.removed`, `Op.orderRule`, `Op.currentOrderRule` (Task 1)
  - `DerivedState.latestChange` (Task 2)
- Produces: `Document` keeps `latestChange: [String: String]` beside `paragraphs`. It is updated on every append and merge. It is how a writer picks a witness.

Rules:
- Every manuscript-applying line this build writes carries `orderRule: Op.currentOrderRule`.
- A line that takes paragraphs out of the text carries one `Removal` per paragraph. The witness is that paragraph's `latestChange` at the moment the writer took it out.
- The paragraphs taken out are the ids in the order this Document last took in, minus the ids it emits now. Use `PendingBuffer`'s basis.
- A line that brings a paragraph back writes its text as a change. This covers undo, rewind, restore and revert.

- [ ] **Step 1: Write the failing tests.**
  - Flip `test_knownLimit_I1_…`, `test_knownLimit_T1_…` and `test_notFixed_bothMacsAddAParagraphWhileApart`: remove `XCTExpectFailure` and rename them to `test_…` without the prefixes.
  - Rewrite `test_open_T2_…` as `test_writtenTypingInAParagraphThePeerDeletedComesBack` (RULING-68).
  - Add:
    - `test_deleteThenUndoBeforeSyncComesBackOnBoth` (Review Focus 1)
    - `test_aJoinWhileThePeerTypesInTheJoinedAwayParagraphKeepsTheWords` (Review Focus 2)
    - `test_aRewindRemovesAPeersParagraphButLaterUnseenTypingBringsItBack` (Review Focus 3)
    - `test_everyLineThisBuildWritesIsMarked`: a census. Run a script of typing, Return, delete, join, paste, undo, rewind, revert and accept. Then assert that every manuscript-applying line in the log has `orderRule == 2`.
  - RULING-67's two pins stay unchanged and must pass.
- [ ] **Step 2:** `./scripts/test.sh only ParagraphOrderTests MergeTypingTests`. Expected: the flipped and new tests fail.
- [ ] **Step 3:** Implement the writers.
- [ ] **Step 4:**
  - Run the same `only` command. All pass.
  - Run `./scripts/test.sh fast`.
  - Run `./scripts/test.sh phone`. The phone has no code change; this proves Core's new fold there.
- [ ] **Step 5:** Commit: "The Mac records deletions with witnesses and marks step-2 lines".

### Task 5: Retire what the fold made redundant

**Files:**
- Modify: `Maugham/OpLog/Document+Load.swift` (`reconcile`, `logHoldsAnOrder`, `derivedOrder`, `recoveredOrder`) and `Maugham/OpLog/Document+ExternalChange.swift` (`aReMintWentQuiet`, `leftWithTheirLines`, the rebase)
- Modify: `Packages/MaughamCore/Sources/MaughamCore/RecoveredHistory.swift`, for its orphan accounting
- Modify: the Mac test seam `OpLogStore.trustResolutionWillRunForTesting`, only if it is now unused
- Test: the existing suites

**As built:** nothing was retired. Each item proved load-bearing for a log with no step-2 line, and `recoveredOrder` and `leftWithTheirLines` for step-2 logs too; `RecoveredHistory` changed. See the spec's rule 5.

For each item, write one line in the task report: deleted, kept as is, or changed, and why. Argue from the spec's rule, not from current behaviour.
- `reconcile` trims nothing now that `sequence` lists exactly the members. Delete it, or keep it as an assertion.
- `aReMintWentQuiet` and step 1's re-mint check are subsumed by Task 3. Delete them once Task 4's pins hold without them. Run the disable experiment: delete the check, run the re-mint tests, and confirm they still pass.
- Re-argue the first-burst anchor for logs with no order against ADR 0016 and the growth spec §4: T1–T6 must still hold.
- `RecoveredHistory` orphans: a paragraph that has text but isn't a member is either removed or departed. Make sure the recovered-history surface doesn't report a witnessed removal as lost words.

- [ ] **Step 1:** Run the disable experiment for each deletion. Record the result in the report.
- [ ] **Step 2:** Make the changes.
- [ ] **Step 3:** Run, in turn:
  - `./scripts/test.sh core`
  - `./scripts/test.sh fast`
  - `./scripts/test.sh phone`

  Expected: all green.
- [ ] **Step 4:** Commit: "Retire the order trim and the re-mint check the step 2 fold subsumes".

### Task 6: Register, ADRs, docs, notes

**Files:**
- `register/` rulings file: add RULING-68 (T-2 "keep", Denver 2026-12-03, applies RULING-20). Update `register/reconciliation/ruling-hashes.json` the way the register's tooling requires; read `register/START-HERE.md` first.
- `register/reconciliation/OpLog.claims.json` and `OpLog.filings.json`:
  - M9-OL-029: the three limits are resolved, so drop them from its known limits.
  - M9-OL-030: reworded to say departure takes a paragraph through trusted creation.
  - A new claim for the membership rule, cited to Task 2's and Task 4's pins.
- `docs/adr/0016-*.md` and `docs/adr/0019-clean-md-on-disk.md`: amend order (membership versus arrangement) and F3 (the re-mint alias).
- `Maugham/OpLog/AREA.md`: the merge and order bullets. Keep it at or under its current word count.
- `docs/superpowers/specs/2026-12-02-paragraph-order-step1-design.md`: in the non-goals' known limits, add "resolved by step 2".
- `docs/release-notes/v0.49.3.md`: replace the Known issue with what now holds. Add "Update every Mac: a Mac on an older version can still bring back a paragraph you deleted."
- The next phone release notes (or a line for Task 9 of batch 3 to carry): an older phone shows the previous result in the rare cases until updated.

Steps:
- [ ] **Step 1:** Run the register's ExperimentTests. Expected: 107 or more pass.
- [ ] **Step 2:** Commit: "Register and docs for step 2 (RULING-68)".

### Task 7: The census (run by the controller, not a subagent)

**Files:** scratchpad only. Nothing is committed.

Denver's OK (2026-12-03): read-only, no iCloud downloads (skip dataless files, as `order/main.swift` did), no text printed or stored.
- Build a small executable linking local MaughamCore.
- For each document, derive membership with `LegacyDeriver` (Task 2's test copy, duplicated into the tool) and with the new `Deriver`.
- Print only counts, per difference shape: "T-2 shaped" (a step-2 text change after an old order that omitted the id), "re-mint" and "other".
- Run it on the same two projects as 2026-12-02. Include a planted control: a copy of a fixture log with a known T-2 shape, which must be detected.

The real logs hold no step-2 lines, so every document should show zero differences, by the old-lines rule. Any non-zero count, or "other", stops the merge and goes to Denver.

### After Task 7

- Whole-branch review of batch 3 so far: Tasks 1b–1e. Name the seams for the reviewer:
  - fold × writers;
  - fold × trust (RULING-67);
  - alias × removals;
  - old-line reset × step-2 lines.
- Then `./scripts/test.sh full` and the phone gate on the final commit.
- Then resume batch 3 at Task 2.
