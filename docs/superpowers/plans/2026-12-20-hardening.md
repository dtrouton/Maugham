# Hardening 2026-12-20 Implementation Plan

> **For agentic workers:** implement task-by-task, one commit per task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Close what is real in #173, #174, the open part of #171 (F2–F6) and the reopened part of #155 (E1b, L2b). Single-device findings first.

**Spec:** the issues are the spec (`gh issue view 173`, `174`, `171 --comments`, `155 --comments`), read through the 2026-12-20 verification reports, which **supersede the issues where they disagree**:

- `/private/tmp/claude-501/s/524737452412/scratchpad/h1220/verify-173.md`
- `/private/tmp/claude-501/s/524737452412/scratchpad/h1220/verify-174.md`
- `/private/tmp/claude-501/s/524737452412/scratchpad/h1220/verify-171-155.md`

Each report gives, per finding: the traced path, current signatures, existing tests and seams, register claims, and the censuses a fix can trip. Read your task's section before any code.

**Rulings that bind:** RULING-69 (a writer's words leave only with notice and a one-step way back), RULING-79 (single writer plus iCloud lag: no rules for simultaneous-editing niceties), tripwire 19 (Mac and phone share one Core implementation).

## Triage (verified 2026-12-20 on 794bb5d7)

| Finding | Verdict | Task |
|---|---|---|
| #173 V1 live vouch reads non-manuscript lines | real | 1 |
| #173 V6 `markedStepTwo` merges `arrangedFrom` | real, latent | 1 |
| #173 R3 revert of a joined accept, Mac vs phone | real, both apps | 2 |
| #174 R6 `restoreToOpUndoable` takes its tip before its flush | real, and worse than filed: the ⌘Z removes a peer's merged words for every device | 3 |
| #174 R7 safety-net Restore's redo skips the standing check | real, narrow | 3 |
| #174 R1, R2 | **not reachable**: the append path never suspends (`OpLogStore` and `JSONLAppendStore` are `@MainActor`, `appendBatch` has no real `await`). Dropped; Task 3 pins the fact they rest on and corrects the three places that say otherwise | 3 (pin only) |
| #171 F2 travel return picks the wrong accept | real | 4 |
| #171 F6 #164's stale-basis arm has no pin | test gap | 4 |
| #171 F3 a closing session's Briefs miss the quit | real, can lose text | 5 |
| #155 E1b mid-mint close or quit files a partial run | **not reachable** (found in Task 6): the mint loop never yields the main actor between two notes, on either path. Dropped; pinned by `CompilerClosedPieceTests.test_theOpenPiecesMintRunsInOneMainActorTurn` | 6 (pin only) |
| #155 L2b Confirm names the cast before asking posture | real, two sites | 6 |
| #174 R8 undo-group observer `assumeIsolated` before identity | real | 6 |

**Dropped on merit** (record on the issues at merge):
- #174 R1, R2: unreachable (above). #174 R5: reachable only past the 5 s `mergeWaitBound`. #174 R4: collaborator event in a narrow window (RULING-79).
- #173 V2: the walk runs per line written, not per keystroke. V3: no writer-facing scenario. V4: no measured cost, and the named fix leaves it O(k·n). V5: only a malformed or foreign line trips it, and gating changes the fold on every device.
- #155 E1b: unreachable (above); D5 was not built.
- #171 F4: the dead state lasts only from `FigureWindowGrid.finish()` until its writes drain. F5: not as described; the controller is held until its writes land.

## Decisions (made on Denver's behalf; approval of the one new sentence is owed)

- **D1 (R3): Revert of an accept whose paragraph was since joined or reshaped is refused and told, on both apps.** A revert sets a paragraph back to the accept's prior, and a joined survivor holds another paragraph's words too, so no revert there is safe. One Core function answers the revert's target (home-resolved, `.reshaped` refused, as Accept's `acceptTarget` does); both apps ask it, and both ask it for the drift confirm too. A **deleted** paragraph keeps today's silent no-op (claim M5-AN-030, RULING-35: its row is disabled). The refusal reuses the sentence Accept already speaks for `.reshaped` if one exists with the verb swappable; otherwise the new sentence is: **"This change can't be reverted because its paragraph has been joined with another since."** The Mac pane's `performRevert` must stop swallowing it (`catch {}`).
- **D2 (R7): a redo of the safety net's Restore where the words already stand does nothing and says nothing.** The words are on the page; there is nothing to tell. Pass `unlessStanding` on redo; no new `UndoDecline` case.
- **D3 (R1/R2): the guarantee is pinned, not the window.** A source census holds the op-log append path free of suspension points, with a planted offender and a control (memory: a census beats a warning).
- **D4 (V1): the public `standInWitness` loses its default, and no op-classifier parameter in MaughamCore may have one** (census, planted offender, control). The Mac passes `Deriver.appliesToManuscript`.
- **D5 (E1b): a mint cut short by a close or a quit files nothing and does not advance the check marker**, on the open and the closed path alike; the run ends `.failed(.pieceClosed)` (or the quit's existing equivalent). Notes already minted stay; the next check over the same prose raises the rest.
- **D6 (L2b): the settled posture is asked before the cast is named**, at both Confirm sites; a refused run names nobody. Where a book run refuses only some pieces, the cast is named if any piece may run.

## Global Constraints

- Worktree `/Users/denver/src/Maugham-h1220`, branch `claude/hardening-2026-12-20`. Commit per task. Never push, merge or tag.
- Before editing a path, read its area guide (CLAUDE.md "Per-area pointers"). Before changing behaviour in a module with a claims file, read its claims and filings under `register/reconciliation/`.
- Failing test first; see it fail for the stated reason; then fix. **Every negative assertion gets the disable experiment:** remove the guard, watch the test fail, restore it, quote the output.
- **Gates run in the FOREGROUND as ONE command with a 600000 ms timeout, and you wait.** `./scripts/test.sh only <Class> …` while iterating; `./scripts/test.sh` before you report. Never a bare `swift test` or `xcodebuild`, never `run_in_background`, never end your turn with a gate running.
- `./gen.sh` after adding any source or test file. A `Packages/MaughamCore` change also needs `./scripts/test.sh core`; a Core or phone-visible change also needs `./scripts/test.sh phone`.
- `AREA.md` and CLAUDE.md have word ceilings (`DocBudgetTests`): an edit must not raise the count.
- A claim edit that changes counts needs `python3 register/scripts/flip-claim.py recompute --module <Module>` and `register/scripts/27-generate-state.py`.
- No test presses a mounted control and waits (tripwire 33). Drive the model or host and await the task the call returns.
- Find code by symbol; line numbers in the issues are stale.
- A census you trip is edited with its reason, never loosened.

## Review Focus (whole-branch)

1. Every new reader of ops asks `Deriver.appliesToManuscript`; no state is captured before an `await` and used after it.
2. Mac and phone give the same answer for a joined accept's Revert and its drift confirm, from one Core function.
3. `restoreToOpUndoable`'s ⌘Z after a merge in flight keeps the merged lines, cold read included (M4-RW-011).
4. A Brief typed, last window closed, ⌘Q: the text is on disk at relaunch.
5. A check cut short mid-mint leaves the marker where it was, on both paths, and a quit never files a partial run.

---

### Task 1: The live vouch asks the manuscript classifier (V1, V6; #173) — opus

**Files:** `Packages/MaughamCore/Sources/MaughamCore/VouchedWords.swift`, `Op.swift`; `Maugham/OpLog/Document.swift` (`noteVouchedOrder`); `MaughamTests/TripwireGrepTests.swift` (`manuscriptClassifierCallers`); tests beside `VouchedOrderTests`.

Contract:
- `standInWitness(…applies:…)` has no default; `noteVouchedOrder` passes `Deriver.appliesToManuscript`. Comment, query and suggestion-creation lines are never a stand-in witness.
- Pin: over a log of typing → comment on P → deletion of P, the live `orderVouch` equals the cold `DerivedState.orderVouch`. Control: without the comment they were already equal.
- Census (Core): no parameter named `applies` (or any `(Op) -> Bool` classifier) in MaughamCore has a default value; planted offender fires; the two borderline defaults the report names (`Deriver.newestText`'s `accept:`, `AnnotationAmendments.init`'s `disposing:`) are judged and either fixed or allow-listed with a reason.
- V6: `Op.markedStepTwo` replaces `arrangedFrom` rather than merging it. No precondition (the report shows a line is legitimately marked twice on the restore path). Pin: marking twice with an `arrangedFrom` yields no repeated id.

- [ ] Red tests · [ ] Fix · [ ] Disable experiments · [ ] `test.sh core`, `test.sh`, `test.sh phone` · [ ] Commit

### Task 2: One Core revert target (R3; #173) — opus

**Files:** Core beside `SuggestionSplice` (`acceptTarget`, `planAccept`, `newestAppliedAccept`); `Maugham/OpLog/Document+Annotations.swift` (`revertAcceptedAnnotation`, `acceptedTextDrifted`); `Maugham/Views/Resolve/ResolveNoteVerbs.swift` (`performRevert`); `MaughamPhone/Annotations/AnnotationWriter.swift`; register `Annotations.claims.json` / `.filings.json`.

Contract: D1. Additionally:
- The phone never writes a revert against an absorbed id, and never with a `prior` that is not the named paragraph's text; its writer guards a gone paragraph itself rather than relying on the view.
- The Mac's ⌘Z and redo paths tell the same refusal (`refusingLoudly` today tells only `PostureRefusal`).
- Where the surface can know, the Revert row is not offered for a joined accept.
- M5-AN-030's characterization test stays green unchanged. Add a claim for the joined case and file it.
- Pins: a Core test for the target (plain, joined, reshaped, deleted); a Mac and a phone test that a joined accept's Revert writes nothing and is told; a twin test that both apps' drift confirm agree.

- [ ] Red tests · [ ] Fix · [ ] Disable experiments · [ ] Register · [ ] `test.sh core`, `test.sh`, `test.sh phone` · [ ] Commit

### Task 3: The restore's undo takes its tip after its flush; the append never suspends (R6, R7, D3; #174) — opus

**Files:** `Maugham/OpLog/Document+RewindUndo.swift`, `Document+SafetyNet.swift`, `Document.swift` (comment at the #152 H1 site only); `BurstFlushConcurrentEditTests` header; register `OpLog.claims.json` (M9-OL-027's wording), `Rewind.claims.json`.

Contract:
- R6: in `restoreToOpUndoable`, `preTip`, `preParagraphs` and `acceptResponses` are taken after the last flush that precedes the restore, with no suspension between the capture and the restore's own first synchronous section. Check `revertToCheckpointUndoable` for the same order and leave it if already right. Pin: a merge that lands during the first flush is still on the page, and in a cold derive, after the ⌘Z (M4-RW-011). Mind the report's testing trap: awaiting a restore inside a merge seam stalls on `mergeWaitBound`.
- R7: D2. Pin: undo, a merge returns the words, redo → the words stand once.
- D3: a Core census that the op-log append path (`OpLogStore.append` → `JSONLAppendStore.appendBatch` → `chainedAppend`/`plainAppend`, and `appendSeal`) contains no suspension that can yield the main actor; planted offender; control. Then correct the three statements that say the main actor is free during the append (the `Document.swift` H1 comment, the test file header, claim M9-OL-027's text) to say what is true: the H1 hook makes the window synchronously, and the guard it pins is defence against a suspension being added.
- Do not add dedupe to `appendToMirror` and do not treat "this device and session" as own (the report shows both are unsafe).

- [ ] Red tests · [ ] Fix · [ ] Disable experiments · [ ] Register · [ ] `test.sh core`, `test.sh` · [ ] Commit

### Task 4: The travel return judges by the accept the cut held; #164's second arm is pinned (F2, F6; #171) — sonnet

**Files:** `Packages/MaughamCore/Sources/MaughamCore/TravelNoteRule.swift`; `RewindReturningAcceptTests`, `FigureRestoreNotePlanTests`; `MaughamTests/OpLog/AcceptNotReemittedTests.swift`.

Contract:
- F2: `verdict` returns `.returning(by:)` only when `carryingAtCut` is `latestAtCut`; otherwise `.returningByAnchor(accept: latestAtCut)`. Pin the sequence from the issue (accept A1, Revert, hand-type, status-only accept G, checkpoint, Revert, return) on the manuscript walk and the figure walk. M4-RW-040, M4-RW-042 and M4-RW-035's controls still hold.
- F6: type a new paragraph, accept in it, autosave, merge a peer line, crash (drop the instance without `close()`), reload: the paragraph is in place and the accept is not re-emitted. If it fails, that is a finding: stop and report it rather than fixing blind.

- [ ] Red tests · [ ] Fix · [ ] Disable experiment (F2) · [ ] `test.sh core`, `test.sh`, `test.sh phone` · [ ] Commit

### Task 5: A closing session's Briefs are part of the quit (F3; #171) — opus

**Files:** `Maugham/Stores/ProjectSession.swift`, `ProjectSessionRegistry.swift`, `ProjectStore+Statements.swift`, `QuitCoordinator`; `QuitCloseTests`; `TripwireGrepTests` (`statementOpenGateTakers` if a gate-taker is added).

Contract:
- `ProjectSession.close()` does not return until every statement Document of that session, registered or in `closingStatementDocuments`, has flushed and closed (or joined the close already running), before `documentStore.close`. So `quitClosers()`'s await of a closing session covers its Briefs.
- No close that runs during a quit rotates segments (batch A's rule still holds).
- Pin with the existing seams (`closeBodyWillRun`, `onStatementGateEvent`, the registry's `isQuitting`): open a Brief, type, release the last window, begin the quit inside the close; after the quit's closers return, a fresh load of the Brief has the text. Disable experiment: remove the join and watch the text go missing.

- [ ] Red test · [ ] Fix · [ ] Disable experiment · [ ] `test.sh` · [ ] Commit

### Task 6: A mint cut short files nothing; posture before the cast; the undo observer (E1b, L2b, R8) — opus

**Files:** `Maugham/Compiler/CompilerEnvironment+Project.swift` (`mintAnnotations`, `mintCompilerNotes`, `landOnClosedPiece`), `CompilerOrchestrator.swift` (`finish`); `Maugham/Views/Resolve/ResolvePieceInLanguage.swift` and `ResolveEditionItems.swift` (`confirmCast`); `Maugham/Editor/EditorCoordinator.swift` (`observeUndoGroupsIfWired`); `CompilerClosedPieceTests`, `PostureSurfaceTests`.

Contract:
- E1b: D5. The open path passes a real `stillCurrent` (the document not closed, the app not quitting); the mint's outcome can say it was cut short; `finish` reads that and neither replaces the standing report nor advances the marker. The closed path gets the same treatment where `current()` flips mid-mint. Move `@MainActor` so the `stillCurrent` doc comment attaches, and make the comment true. Pins: close between two notes on the open path; quit between two notes on each path; each asserts the marker did not move and the next run raises the remainder. Reuse the ask-counting `isQuitting` harness.
- L2b: D6, both sites. Pin: a refused run leaves the translator unnamed (extend the two `PostureSurfaceTests` cases).
- R8: the observer checks thread and undo-manager identity before `MainActor.assumeIsolated`; it does not pin `object:` at registration (the manager changes with the window). Pin: a group opened on a foreign `UndoManager` off the main thread does not trap and does not reach the coordinator.

- [ ] Red tests · [ ] Fix · [ ] Disable experiments · [ ] `test.sh` · [ ] Commit

### Task 7: Whole-branch review, then close the loop — coordinator

- [ ] One review of the full branch diff against Review Focus.
- [ ] `./scripts/test.sh full`, `./scripts/test.sh phone`, `swift test --package-path register/ExperimentTests`.
- [ ] Register state regenerated; release-note stubs for the next Mac and phone versions.
- [ ] Issue comments: fixes with commits, merit-drops with reasons (after Denver's go-ahead).

## Outcome (2026-12-20)

Tasks 1–6 built as `745f1f6ee`, `60711331e`, `8762b6f55`, `a0d128753`, `197808eb1`, `145fae9cd`. The whole-branch review found no Critical and two Importants, both in Task 2; the fix wave is `60ae0d5f4` and `6c7ef776b`:

- A Revert is also refused where its paragraph has absorbed another since the accept (the reverse join: "Revert anyway" took the absorbed words off the page with no way back).
- A split that no longer stands (restored whole, or its half deleted) no longer refuses a Revert.
- The session's close flushes the pieces before it closes the Briefs, so the manuscript's typing never queues behind a Brief's merge wait at quit.
- The classifier census also catches optional classifiers and continuation-line defaults, and counts each allowance.

Reported, not built: Accept shares the false "split" refusal; the classifier census does not see a non-closure classifier (`Set<OpKind>`).

Strings awaiting Denver's approval, all in `SuggestionSplice.revertRefusedSentence` bar the last: the joined, split and guessed refusals and their plurals; the phone alert title "Couldn't revert".
