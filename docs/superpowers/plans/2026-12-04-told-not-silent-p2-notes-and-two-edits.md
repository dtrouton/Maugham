# Told, not silent — plan 2: Maugham's notes and two edits to one paragraph (Mac)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When two edits to one paragraph collide, the page shows the right one, and the version that was replaced waits for the writer in To resolve as a note from Maugham, with Keep This and Use The Other (RULING-70 as amended, RULING-73), on the Mac.

**Architecture:** The fold (`ParagraphMembership`, Core) starts reading `prior`: a new-style change that did not start from the text on the page records the version it replaced, and a change that the standing version was typed on top of is not applied. A new Core type, `MaughamNotes`, turns those records into notes with ids computed from the causing lines; nothing is ever written for a note except the writer's answer, an `annotationStet` naming that id. `PendingBuffer` stops rewriting `prior`. The Mac gets `Document` verbs for the two answers and a "From Maugham" group in To resolve.

**Tech Stack:** Swift; MaughamCore (SPM, CryptoKit for the id); the Mac app target; XCTest. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-04-told-not-silent-design.md`, Parts 1 and 2 and "Decided by Denver". Rulings: RULING-68, 69, 70 (amended 2026-12-04), 73 in `register/RULINGS.md`. Verified facts with file:line: `docs/superpowers/notes/2026-12-04-told-not-silent-p2-facts.md` (read the section your task names; line numbers are as of commit `52289143`).

**Not in this plan (each is a later plan, written after this one is built):** the phone's list and Keep This; MCP reading of these notes; an inline marker in the editor; the schema gate to 11 and the paired release (design decision 1). Nothing on this branch ships before that gate.

## Global Constraints

- Branch `claude/told-not-silent-p2`, cut from `claude/hardening-2026-11-30c`.
- Read the area guide before editing a path: `Packages/MaughamCore/Sources/MaughamCore/AREA.md`, `Maugham/OpLog/AREA.md`, `Maugham/Stores/AREA.md`, `Maugham/Views/AREA.md`.
- **A note is worked out, never written.** No sync, merge, load or derive appends a line for a note. The only line this plan adds to a log is the writer's answer (`annotationStet`, or `annotationReopen` to undo it) and, for Use The Other, an ordinary text change.
- **No new `OpKind` case, no new `AnnotationKind` case, no new `AnnotationAuthor.SourceKind` case, no schema bump.** A Maugham note is its own Core type, not an `Annotation`. (Ruling at plan time: an `Annotation` would be archived by the orphan sweep on a sync, silently ignored by Accept, and force 13 exhaustive switches; facts §C, §G, contradictions 5 to 8.)
- **Old logs derive byte-identically.** A log with no line carrying `order_rule` ≥ 3 yields `replaced == []` and the same `paragraphs`, `sequence`, `latestChange`, `aliases` as before this plan. `ParagraphMembershipTests`, `ReMintFuzzTests`, `ParagraphOrderTests` stay green unchanged.
- **The derive stays a function of the set of lines**: the same lines in any input order give the same state, `replaced` included.
- Compare **visible** text (`Deriver.visibleText`) wherever this plan compares paragraph text, so an anchor splice or a restatement is never a collision.
- Tripwires that bind here: 19 (shared code in Core), 20 (derive from the log, not the `.md`), 47 and 51 (ask `Posture`; never compare a permit rung), 52 (every manuscript writer outside the editor is a named, counted site that asks its posture), 33 (no test presses a control then waits), 9 (`Button(.plain)` in sidebar lists), 4 (no uncached per-row computation).
- Copy, exact: group title **From Maugham**; note body **A later edit replaced this version.**; answers **Keep This** and **Use The Other**; undo names **Keep This** and **Use The Other**; `userResponse` on the answer line **Kept the version on the page.** / **Used the other version.**
- Run `./gen.sh` after adding any file. Gates: `./scripts/test.sh core` after touching Core; `./scripts/test.sh` while iterating; `./scripts/test.sh full` and `./scripts/test.sh phone` before the last commit of Tasks 2, 5 and 9. Foreground only; never background a gate and wait on it.
- The page oracle is the acceptance test. A shape that was clean and turns red is a finding: stop and report the seed; do not adjust the oracle or the generator.
- Register rule: a behaviour change in a module with a claims file updates the claim in the same branch (Task 9 collects them; a task that changes pinned behaviour names the claim in its report).

## Review Focus

1. **A sync that writes.** Opening, merging or deriving a book with collisions must leave every device's own log exactly as it was. (Task 3 and Task 4 each pin it.)
2. **A note that follows the wrong paragraph.** After a re-mint, a copy's change lands on its original's slot; the note must name the id that is on the page. (Task 1.)
3. **The answer that reopens the collision.** Use The Other writes text; that line must not itself raise a note, and a second Mac must settle on the same page and the same settled note. (Task 4, Task 5.)
4. **A paragraph that has since changed or gone.** Use The Other on a note whose paragraph moved on must refuse and say so, never overwrite newer words. A note whose paragraph left the page is not shown. (Task 1, Task 4.)
5. **A reader who may not write.** In a book where this Mac may read but not author, the note shows and both answers are not offered. (Task 4, Task 7.)

---

### Task 1: The fold records the version a change replaced

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Op.swift` (`currentOrderRule`, a named constant for the told rule)
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Deriver.swift` (`DerivedState`)
- Modify: `Packages/MaughamCore/Sources/MaughamCore/ParagraphMembership.swift` (`fold`, `foldText`, `result`)
- Modify: `Packages/MaughamCore/Tests/MaughamCoreTests/OpOrderFieldsTests.swift` (the value is 3)
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/ReplacedVersionTests.swift` (new)

Facts: §A, §B.

**Interfaces:**
- Produces:
  - `Op.currentOrderRule == 3`; `public static let toldOrderRule = 3` (the first value whose lines may raise a note). Every existing `orderRule != nil` read is unchanged.
  - `public struct ReplacedVersion: Equatable, Sendable { public let paragraphId: String; public let replacedText: String; public let replaced: String; public let replacedBy: String }` — the id on the page (the root's, never a copy's), the raw text that stood, the opId of the change that wrote it, the opId of the change that replaced it.
  - `DerivedState.replaced: [ReplacedVersion]` (default `[]` in `init`), sorted by `replacedBy` then `paragraphId`.

**The rule** (decided here; the tests below pin each line):
A change C in op O records a `ReplacedVersion` when all hold:
1. O is a step-2 line with `orderRule >= Op.toldOrderRule`, applies to the manuscript, and its kind is `.typingBurst` or `.claudeAccept`. (Restores, reverts, rejects, bootstraps and external edits are the writer's explicit acts or housekeeping: no note. Design line 58 is wrong that they write `prior` nil; they are excluded by kind.)
2. The paragraph's slot already exists (a first change replaces nothing).
3. `C.prior` is non-nil and `visibleText(C.prior)` differs from the slot's visible text.
4. `visibleText(C.next)` is not empty (a removing change raises no note; RULING-68 governs it) and differs from the slot's visible text.
Then the standing text is recorded as replaced by O, and C is applied as today.
- **Lapse:** when C satisfies 1 to 3 and `visibleText(C.prior)` equals the `replacedText` of an open record on that slot, that record is dropped (its writer had it in front of them); the standing text is still recorded as replaced by O.
- **At the end:** records whose paragraph is not a member of the page are dropped.

- [ ] **Step 1: Write the failing tests** in `ReplacedVersionTests`, building ops by hand as `ParagraphMembershipTests` does (copy its `line` helper's style; ids from the valid alphabet). One test per row:

| Test | Lines, in opId order | Expected `replaced` |
|---|---|---|
| `test_anOldLogRecordsNothing` | no `order_rule` anywhere; B's change has a stale `prior` | `[]`, and `paragraphs`/`sequence` equal a derive of the same log before this plan (assert against literals) |
| `test_aStepTwoLogBelowTheToldRuleRecordsNothing` | same collision, all lines `order_rule: 2` | `[]` |
| `test_twoEditsFromOneStartRecordTheEarlier` | mint p "One."; A: p "One." → "One A." ; B (rule 3): p prior "One." → "One B." | one record: `replacedText` "One A.", `replaced` = A's opId, `replacedBy` = B's; page shows "One B." |
| `test_typingOnWhatStandsRecordsNothing` | A then B with `prior` "One A." | `[]` |
| `test_aRestatementOfTheSameWordsRecordsNothing` | B's `next` has the same visible text as the slot (anchor differs) | `[]` |
| `test_aRemovingChangeRecordsNothing` | B: prior "One." → "" with a witnessed removal | `[]` |
| `test_aRestoreOrRevertRecordsNothing` | B's line is `.checkpointRestore`, then `.claudeAcceptRevert`, each with a stale `prior` | `[]` |
| `test_aChangeWithNoPriorRecordsNothing` | B's `prior` nil | `[]` |
| `test_aFirstChangeWithAPriorRecordsNothing` | a mint whose change carries a non-nil `prior` | `[]` |
| `test_buildingOnTheReplacedVersionLapsesItsRecord` | A "One A."; B (stale) "One B." ; A again prior "One A." → "One A2." | one record only: "One B." replaced by A's second line |
| `test_aCopysChangeIsRecordedUnderTheOriginalsId` | a re-mint log where copy c aliases to p; B's stale change names c | the record's `paragraphId` is p |
| `test_aRecordForAParagraphThatLeftIsDropped` | the collision, then a witnessed removal of p | `[]` |
| `test_theRecordsAreIndependentOfInputOrder` | the three-line collision in all 6 input orders | identical `DerivedState` each time |

- [ ] **Step 2: Run** `./scripts/test.sh core` — expected: compile failure (`replaced`, `toldOrderRule` undefined).
- [ ] **Step 3: Implement.** Pass the change's `prior` and the op's kind and rule into `foldText` (or decide at its call site in `fold`, where `k` and the slot's visible text are in hand); keep per-slot open records beside `latest`. `foldOld` and `foldReMint` never record.
- [ ] **Step 4: Run** `./scripts/test.sh core` — expected: the new suite passes; `OpOrderFieldsTests` passes with 3; every other Core suite passes unchanged. Report the wall time of `DeriveCostTests` (or the suite that uses `deriveWithSequenceFallbackCounting`) before and after: this is the design's one unverified item, the cost of the check on a long log.
- [ ] **Step 5: Commit** — "The fold records the version a change replaced (order rule 3)".

### Task 2: A version typed on top of the other stands

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/ParagraphMembership.swift`
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/ReplacedVersionTests.swift`

**Interfaces:**
- Consumes: Task 1's per-slot state. Adds, per slot, the visible `prior` of the change that wrote the standing text (nil when that change had none or was not a told-rule typing/accept line).
- Produces: no new API. Behaviour: RULING-70 as amended.

**The rule:** when C satisfies Task 1's conditions 1 to 4, and the standing text was written by a told-rule `.typingBurst`/`.claudeAccept` change whose visible `prior` equals `visibleText(C.next)`, the standing version was typed on top of C's. C is **not applied**: the slot's text, visible text and `latest` are untouched, no record is made, and C's op still counts for everything else it carries (order, `created`, `removed`).

- [ ] **Step 1: Write the failing tests:**

| Test | Lines, in opId order | Expected |
|---|---|---|
| `test_theVersionTypedOnTopStandsThoughSavedFirst` | mint p "Aitch one."; B (rule 3, earlier opId): prior "Aitch one. [a1]" → "Aitch one. [a1] [b1]"; A (rule 3, later opId): prior "Aitch one." → "Aitch one. [a1]" | page shows "Aitch one. [a1] [b1]"; `replaced == []`; `latestChange[p]` is B's opId |
| `test_typedOnBeforeSavingIsARealCollision` | as above but A's `next` is "Aitch one. [a1] [a2]" | A's stands; one record for B's version |
| `test_theExceptionNeedsAToldRuleLineUnderneath` | B's line has `order_rule: 2` | A's stands (B's `prior` is not trusted); one record |
| `test_theExceptionIsIndependentOfInputOrder` | first row in all input orders | identical state |
| `test_anOldLogStillTakesTheLatest` | first row with no `order_rule` | A's stands, `replaced == []` |

- [ ] **Step 2: Run** `./scripts/test.sh core` — expected: the first test fails (A's stands).
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `./scripts/test.sh core`, then `./scripts/test.sh full` and `./scripts/test.sh phone` (the fold is shared). Expected: green; in `ToldNotSilentPropertyTests` the pins may already move: if a strict pin now passes or a "today" assertion fails, do not edit that file here; list them in the report for Task 5.
- [ ] **Step 5: Commit** — "A version typed on top of the other stands, whichever was saved later (RULING-70 amended)".

### Task 3: Unsaved typing keeps the `prior` the writer typed over

**Files:**
- Modify: `Maugham/OpLog/PendingBuffer.swift` (`rebase(onto:)`, facts §E, verbatim there)
- Modify: `MaughamTests/OpLog/MergeTypingTests.swift` (`test_load_typingInAParagraphTheMergeChanged`, lines 111-120, pins the rewrite)
- Test: `MaughamTests/OpLog/MergeTypingTests.swift`

**Interfaces:**
- Produces: `rebase(onto:)` keeps each entry's `prior`; it still forgets an entry the merged log already says (`merged[id] == change.next`). Callers unchanged (`Document+ExternalChange.swift:290`).

- [ ] **Step 1: Rewrite the pinned test and add two:**
  - `test_load_typingInAParagraphTheMergeChanged`: after the merge and the flush, the line is `[.init(paragraphId: beta, prior: <the text Beta held when the writer began typing>, next: "Beta typed.")]`, and `Deriver.deriveWithSequenceFallback` of the folder gives one `replaced` record whose `replacedText` is "Beta PEER.".
  - `test_aMergeUnderTypingWritesNothing`: count this device's own log lines before and after `handleExternalLogChange` with typing pending: equal (Review Focus 1).
  - `test_typingTheMergeAlreadySaysIsForgotten`: unchanged behaviour, pinned.
- [ ] **Step 2: Run** `./scripts/test.sh only MergeTypingTests` — expected: the rewritten test fails on `prior: "Beta PEER."`.
- [ ] **Step 3: Implement.** Read every other reader of a pending entry's `prior` first (`forgetEmitted`, recovery in `Document+Load.swift:124-146`, the removed-paragraph case where today's rebase yields nil): say in the report what each does with the kept `prior`, and keep RULING-68's case (the peer removed the paragraph; the typing brings it back) passing in `ParagraphOrderTests`.
- [ ] **Step 4: Run** `./scripts/test.sh` — expected: green. Name claim M9-OL-028 in the report as changed.
- [ ] **Step 5: Commit** — "Unsaved typing keeps the prior it was typed over".

### Task 4: Maugham's notes, worked out, and the reader of their answers

**Files:**
- Create: `Packages/MaughamCore/Sources/MaughamCore/MaughamNotes.swift`
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/MaughamNotesTests.swift`
- Modify: `Maugham/OpLog/Document+Annotations.swift` or a new `Maugham/OpLog/Document+MaughamNotes.swift` (prefer the new file)
- Modify: `MaughamTests/TripwireGrepTests.swift` (`guardedDocumentMutators`, `manuscriptWriterCallSites`; facts §F)
- Test: `MaughamTests/OpLog/MaughamNoteAnswerTests.swift`

Facts: §C, §D, §F.

**Interfaces:**
- Consumes: `DerivedState.replaced` (Task 1); `AnnotationDeriver.isHonouredLifecycleOp(_:amendments:)`; `Document.appendLifecycleOp(kind:sourceAnnotationId:userResponse:…)`; `Document.setParagraph(id:text:)`; `flushBurstNow()`.
- Produces, Core:

```swift
public struct MaughamNote: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case replacedVersion }
    public enum Status: String, Sendable { case open, settled }
    public let id: String            // "mn-" + 26 lowercase hex
    public let kind: Kind
    public let paragraphId: String
    public let replacedText: String  // visible text of the version that was replaced
    public let standingText: String  // visible text on the page now
    public let replacedBy: String    // opId
    public let createdAt: Date       // the replacing op's `at`
    public let status: Status
    public let answeredAt: Date?
}
public enum MaughamNotes {
    /// "mn-" + the first 26 hex digits of SHA-256 over docId, paragraphId, replaced, replacedBy joined by "\n".
    public static func id(docId: String, paragraphId: String, replaced: String, replacedBy: String) -> String
    public static func derive(ops: [Op], state: Deriver.DerivedState, docId: String,
                              amendments: AnnotationAmendments = .honourEverything) -> [MaughamNote]
}
```
  A note is `settled` when the latest honoured lifecycle line naming its id (`provenance.sourceAnnotationId`) is `.annotationStet`, `open` when there is none or the latest is `.annotationReopen`. Sorted newest first by `createdAt`, then `id`.
- Produces, Mac (`@MainActor`, on `Document`):
  - `func maughamNotes() -> [MaughamNote]` — from the log (`_opLogMirror`), never from unsaved text; cached and invalidated where the annotations cache is.
  - `func keepThis(noteId: String, undoManager: UndoManager?) async throws` — writes `.annotationStet` with `userResponse` "Kept the version on the page."; ⌘Z writes `.annotationReopen` naming the id.
  - `func useTheOther(noteId: String, undoManager: UndoManager?) async throws` — refuses with `MaughamNoteError.pageMovedOn` unless the note is open and the paragraph's visible text equals `standingText`; then writes the replaced text as an ordinary change (`setParagraph`, flushed), then the stet with "Used the other version."; one ⌘Z puts the standing text back and reopens the note.
  - `enum MaughamNoteError: Error { case unknownNote, alreadySettled, pageMovedOn }`.
  Both verbs pass the same doors a Stet passes (`requireDispositionPermitted`, read-only recovery); `useTheOther` also passes the text door (`rejectTextWriteIfNotPermitted` inside `setParagraph`). Both names go in `guardedDocumentMutators`; the `setParagraph(` call goes in `manuscriptWriterCallSites` with its reason.

- [ ] **Step 1: Write the failing Core tests** (`MaughamNotesTests`, ops by hand):
  - `test_aReplacedVersionBecomesOneOpenNote` — the Task 1 collision: one note, `replacedText` "One A.", `standingText` "One B.", `createdAt` B's `at`.
  - `test_theIdIsTheSameOnEveryDevice` — same lines, shuffled input, a different `device` on an unrelated line: same id; and `id(...)` matches `^mn-[0-9a-f]{26}$`.
  - `test_aStetNamingTheIdSettlesIt`, `test_aReopenAfterTheStetOpensItAgain`, `test_aStetNamingAnotherIdDoesNothing`.
  - `test_aLogWithNoCollisionHasNoNotes`.
  - `test_derivingWritesNothing` — `derive` is given a `let` array and returns; assert the function has no `opStore`/`append` in its file (a grep in the test, in the style of `TripwirePhoneGrepTest`).
- [ ] **Step 2: Write the failing Mac tests** (`MaughamNoteAnswerTests`, on `SyncRig` from `MaughamTests/OpLog/Support/SyncRig.swift`; build the collision as `PageOracleTests.test_twoEditsToOneParagraphAreReported` does):
  - `test_bothMacsShowTheSameNote` — after `settle()`, `maughamNotes()` on each Mac is equal and has one open note.
  - `test_aSyncWritesNoLineForANote` — each Mac's own log file sizes are equal before and after a further `settle()` (Review Focus 1).
  - `test_keepThisSettlesItEverywhere` — A keeps; settle; both show it settled; the page is unchanged.
  - `test_useTheOtherPutsTheReplacedVersionOnThePageEverywhere` — A uses the other; settle; both pages show the replaced text; the note is settled on both; **no new note exists** (Review Focus 3).
  - `test_useTheOtherRefusesWhenThePageMovedOn` — B types in the paragraph and it syncs; A's `useTheOther` on the old note id throws `.pageMovedOn` or `.unknownNote` and the page is untouched (Review Focus 4).
  - `test_undoOfKeepThisReopensIt`, `test_undoOfUseTheOtherRestoresThePageAndTheNote` — drive the `UndoManager` directly.
  - `test_aReaderWhoMayNotAuthorIsRefused` — in a narrowed book where this Mac holds no author permit, both verbs throw the posture refusal and write nothing (find the rig for a narrowed book in `ManuscriptWriterPostureTests`; Review Focus 5).
- [ ] **Step 3: Run** `./gen.sh && ./scripts/test.sh core && ./scripts/test.sh` — expected: compile failures.
- [ ] **Step 4: Implement.** Undo follows ADR 0023 (compensating ops, never a log rewrite). `reopenAnnotation(id:)` and `registerResolutionUndo` read the annotation projection and cannot be used for a worked-out id (facts, contradiction 7): build the reopen op with `AnnotationInverse.reopenOp` if its signature allows a `.stetted` status without a projection entry, otherwise through `appendLifecycleOp(kind: .annotationReopen, …)`; say which.
- [ ] **Step 5: Run** `./scripts/test.sh core`, `./scripts/test.sh` — expected: green, including the tripwire 52 censuses.
- [ ] **Step 6: Commit** — "Maugham's notes: worked out from the history, answered by Keep This and Use The Other".

### Task 5: The page oracle reads the notes; the Part 2 pins flip

**Files:**
- Modify: `MaughamTests/OpLog/ToldNotSilentPropertyTests.swift` (facts §I lists every pin, its line and its "today" assertions)
- Modify: `MaughamTests/OpLog/Support/PageOracle.swift` (the three parked minors only)

**Interfaces:**
- Consumes: `Document.maughamNotes()` (Task 4).

- [ ] **Step 1: Wire the hook.** `notedTexts(_ mac:)` returns the `replacedText` of every note, open or settled, on `mac.doc`.
- [ ] **Step 2: Run** `./scripts/test.sh only ToldNotSilentPropertyTests` and record, per test, what changed. Expected: the four Part 2 pins now pass unexpectedly (`test_sameParagraph_isSilentToday`, `test_typingUnderASync_isSilentToday`, `…AdjacentSwapOfTwoAheadParagraphs_bFlushed`, and the lookalike paste's lost-words pin), and the "today" assertions beside them fail.
- [ ] **Step 3: Flip them.** For each: delete the pin; assert `violations == []`; rename `…_isSilentToday` to `…_isTold`; add an assertion that the notes exist (`unnoted == []` is not enough: assert the count of notes is > 0 in `sameParagraph` and `typingUnderASync`). `_bFlushed`: the page is `["Ex.", "Aitch two. [a2]", "Aitch one. [a1] [b1]", "Why."]` with **no** note (the built-on exception). `nothingLeavesThePage` for `editAnywayAhead`: update the ahead-typed counts to what is measured and say in the header what became of the 2 losses. Part 4's pins (`unsavedAtTheTop`, stands-twice) stay as they are.
- [ ] **Step 4: Parked minors** from plan 1's ledger: assert no `"opening"` loss outside the two flipped tests; in `PageOracle.swift:228-229` add the comment that a duplicated opening text can hide one copy vanishing when a writer watched the other change; remove the hand-recorded "seeds 8007 and 8011" from the header unless a test asserts them.
- [ ] **Step 5: The stop rule.** If any shape that was clean reports a violation, or a flipped shape still reports a loss the notes do not show, stop: report the seed, the acts, the page, the notes. That is a defect in Tasks 1 to 4.
- [ ] **Step 6: Run** the suite five times from a script file; then `./scripts/test.sh full` and `./scripts/test.sh phone`. Record the suite's time in the header.
- [ ] **Step 7: Commit** — "Two edits to one paragraph are told: the page oracle's Part 2 pins flip".

### Task 6: Why a pasted lookalike takes the original's id

**Files:**
- Read: `Maugham/OpLog/Document.swift` (`setFullText` and the id-matching tiers it calls), `MaughamTests/OpLog/ToldNotSilentPropertyTests.swift` (`test_structure_aPastedLookalikeTakesTheOriginalsId`)
- Modify: only if the fix below applies.

This task is an investigation with a bounded fix. `Maugham/Editor/AREA.md` and tripwires 2, 3, 6, 7 bind anything near the editor binding.

- [ ] **Step 1: Establish the cause by evidence.** For the reduced test's paste, record which matching tier gives the pasted paragraph the original's id, and why the untouched original (an exact match for its own old text) does not keep it. Write the answer in the report in three sentences a non-programmer could follow.
- [ ] **Step 2: Decide.** If the cause is that an exact, unchanged paragraph loses its id to a similar new one, and the fix is confined to the matcher's ordering (exact matches claim their ids before any similarity match), write the failing test first (`the untouched original keeps its id; the paste is a new paragraph`), make it pass, and run `ParagraphOrderTests`, `EditorIntegrationHarnessTests` and the fast loop. If the fix is anything larger, or any existing test changes meaning, **do not fix**: report the cause, the options and their costs.
- [ ] **Step 3: The pin.** If fixed: delete the id pin and assert the id is kept; the lost-words half was flipped in Task 5 and stays. If not fixed: leave the id pin, with its reason updated to the cause found.
- [ ] **Step 4: Commit** — "The lookalike paste: <fixed: an unchanged paragraph keeps its id | cause recorded>".

### Task 7: To resolve shows them: the "From Maugham" group

**Files:**
- Modify: `Maugham/Stores/ProjectStore+Annotations.swift` (`ProjectAnnotationsSnapshot`, `rebuildAnnotationsCache`, `readClosedDocument`)
- Modify: `Maugham/Views/Resolve/ResolveItem.swift`, `ResolveGrouping.swift`, `ResolveFilter.swift`, `ResolveReader.swift`
- Create: `Maugham/Views/Resolve/MaughamNoteRow.swift`
- Modify: `Maugham/Views/Resolve/ResolveNoteVerbs.swift` (or the wiring file beside it)
- Test: `MaughamTests/Views/ResolveMaughamNotesTests.swift`, and additions to the existing `ResolveGroupingTests`

Facts: §G. Read `Maugham/Views/AREA.md` on `ResolveItem`, `ResolveGrouping` and the row verbs first.

**Interfaces:**
- Consumes: `Document.maughamNotes()`, `keepThis`, `useTheOther` (Task 4); `MaughamNotes.derive` for a closed document (from `Deriver.deriveWithSequenceFallback(ops:)`, as `readClosedDocument` already derives).
- Produces:
  - `ProjectAnnotationsSnapshot.maughamNotes: [ProjectMaughamNote]`, where `struct ProjectMaughamNote { let docId: String; let note: MaughamNote }`, for open and closed documents alike.
  - `ResolveItem.maughamNote(ProjectMaughamNote)`, id `"maugham:\(docId)/\(note.id)"`.
  - `ResolveGroup.Key.fromMaugham`: one group, titled **From Maugham**, placed first, holding every open Maugham note in scope, newest first. Settled ones appear where settled notes appear today.
  - `ResolveSource.maugham` in `ResolveFilter.source(of:localName:)`.
  - `MaughamNoteRow`: the body line **A later edit replaced this version.**, the replaced text (up to four lines, the rest behind the row's existing disclosure pattern), and two buttons, **Keep This** and **Use The Other**. Clicking the row travels to the paragraph as a note row does. The buttons are offered only when `Posture` says this Mac may dispose (Keep This) and may write text (Use The Other): ask the one door (tripwire 51). A settled note shows what was chosen and offers the existing Reopen affordance, wired to undo the answer.
  - A refusal from `useTheOther` (`.pageMovedOn`) is shown where the row's other refusals are shown, in the words **This paragraph has changed since. The note has been updated.**

- [ ] **Step 1: Write the failing tests** (pure functions and value structs; no mounted presses, tripwire 33):
  - grouping: a snapshot with two paragraph notes and one Maugham note gives a first group keyed `.fromMaugham` titled "From Maugham" with one item; with none, no such group.
  - source: a Maugham note is `.maugham`.
  - the snapshot: a project with a closed document holding a collision carries one `ProjectMaughamNote`; an open one carries the same after `settle()`.
  - the row's offered verbs as a plain value: an authoring posture offers both; a read-only posture offers neither.
  - every exhaustive `switch` over `ResolveItem` and `ResolveGroup.Key` compiles (the compiler is the test; list the sites you touched in the report).
- [ ] **Step 2: Run** `./gen.sh && ./scripts/test.sh` — expected: compile failures.
- [ ] **Step 3: Implement.** No per-row derive (tripwire 4): the row reads the snapshot. The count beside the group title is the items' count.
- [ ] **Step 4: Run** `./scripts/test.sh`, then a Release build (`xcodebuild -project Maugham.xcodeproj -scheme Maugham -configuration Release build CODE_SIGNING_ALLOWED=NO`) if `ProjectWindow.body` or anything it type-checks changed.
- [ ] **Step 5: Commit** — "To resolve: notes from Maugham, with Keep This and Use The Other".

### Task 8: Help says what ships

**Files:**
- Modify: the one docs source the in-app help and `get_help` read (find it: `docs/INDEX.md` names it)
- Test: whatever suite pins that source (run it)

- [ ] **Step 1:** Add, where To resolve is described, one short section in the help's own voice: what a note from Maugham is (two edits to one paragraph on different devices; the page shows one, the other waits here), the two answers, that nothing is lost, and that ⌘Z undoes an answer. Describe only what this plan ships: the Mac. Do not mention the phone or Claude reading them.
- [ ] **Step 2: Run** the help/docs suites and `./scripts/test.sh`.
- [ ] **Step 3: Commit** — "Help: notes from Maugham".

### Task 9: The register and the area guides

**Files:**
- Modify: `register/01-claims-ledger.json` (`_meta.enforcement` for RULING-70 and RULING-73; their `status`), then `python3 register/scripts/23-generate-rulings.py --amend RULING-70,RULING-73`
- Modify: `register/reconciliation/OpLog.claims.json` and `OpLog.filings.json` (M9-OL-028: the merge no longer rewrites `prior`; two devices' edits are no longer plain latest-wins), `M9-OL-031` (names order rule 2)
- Modify: `Maugham/OpLog/AREA.md`, `Packages/MaughamCore/Sources/MaughamCore/AREA.md`, `Maugham/Views/AREA.md`, `docs/tripwires.md` only if a census changed
- Modify: `docs/superpowers/specs/2026-12-04-told-not-silent-design.md` (status; Part 1's "AnnotationDeriver produces these notes" becomes `MaughamNotes`; line 58 corrected; what Parts 1 and 2 built; what is left for the phone and MCP)

- [ ] **Step 1:** Read `register/START-HERE.md`. Keep the ledger's format (indent 2, `ensure_ascii` False): check `git diff --stat` shows a few lines, not thousands.
- [ ] **Step 2:** Update the claims and filings to what the code now does, each naming its pinned production test from Tasks 1 to 5. RULING-70 and RULING-73 enforcement: name the tests; status "Built on the Mac as of <date>; the phone and MCP are not."
- [ ] **Step 3:** Area guides: one or two lines each, within their word ceilings (`DocBudgetTests`); say which line you shortened if you had to.
- [ ] **Step 4: Run** `./scripts/test.sh core` (the register and doc-budget suites live there), then `./scripts/test.sh full` and `./scripts/test.sh phone`. Quote the summaries and the skip count (ceiling 16).
- [ ] **Step 5: Commit** — "Register and guides: two edits are told (RULING-70, RULING-73 on the Mac)".

---

## After this plan

A hand smoke on two Macs (or the four-Mac rig): make the collision, see the note on both, answer it on one, see it settle on the other. Then plan 3 is written against what was built: the phone's list and Keep This, and MCP reading.
