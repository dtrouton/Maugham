# Hardening 2026-11-29 (issues #152, #155) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close every finding of #152 (the typing loop, the ⌘Q close and Restart & Update) and #155 (async work outliving its piece) so Maugham 0.49.2 can ship them.

**Architecture:** Ten fixes at existing seams. No new types beyond what a task names, and no task uses another task's API.

**Tech Stack:** Swift, SwiftUI/AppKit, XCTest; `./scripts/test.sh`.

**Source of the findings:** `gh issue view 152` (ids H1, Q4–Q7, U5, U6) and `gh issue view 155` (ids E1, L1–L6). Each finding there names the mechanism, the file and line, and a fix shape. **The line numbers in the issues have drifted.** Find each site by its symbol, not by the line.

## Decisions made on Denver's behalf (to confirm at smoke)

- **D1 (E1): when the writer moves to another piece mid-run, the run still lands its notes on the piece it ran over.** It does not throw them away, and it does not quietly pretend nothing was found. ADR 0035 encourages clicking around the tree, so a check that dies on a click punishes the intended habit. The notes go to the piece's annotation layer the way an MCP note does for a piece that isn't open. Any staleness of the anchors is handled by the same ingest that handles an open piece.
- **D2 (E1): a run that cannot land is not filed.** Examples: the piece was trashed or moved away, or posture refuses. In that case the standing report, the check marker and the round number stay as they were, and the writer sees a failure naming the piece. Writer-facing text: `“<title>” closed before the check came back, and its notes couldn't be added. Run it again from the piece.`
- **D3 (Q4): the quit close does no segment rotation.** The open sweep already rotates, so skipping it at quit loses nothing and takes the one unbounded synchronous file coordination off ⌘Q's path.
- **D4 (Q7): once a quit has begun, a new document lease or MCP tool call is refused.** MCP text: `Maugham is quitting; try again after it relaunches.`

## Global Constraints

- Branch `claude/hardening-2026-11-29`. Commit per task. Never push, never merge, never tag.
- Before editing a path, read its area guide (CLAUDE.md "Per-area pointers"). Before changing behaviour in a module with a claims file, read its claims and filings under `register/reconciliation/` (OpLog and Annotations are the likely ones).
- Test first: write the failing test, run it, and see it fail for the stated reason. Then fix. **Every negative assertion gets the disable experiment:** remove the guard, watch the test fail, restore the guard, and quote the output in your report.
- **Gates run in the FOREGROUND as ONE command, with a 600000 ms timeout, and you wait for the result.** Use `./scripts/test.sh only <Class> …` while iterating and `./scripts/test.sh` (fast) before you report. Never use a bare `swift test` or `xcodebuild`, `run_in_background`, or a Monitor wait. Never end your turn while a gate is running. Commit before you report.
- Run `./gen.sh` after adding any source or test file.
- A `Packages/MaughamCore` change also needs `./scripts/test.sh core`, and you quote its result separately (`test.sh` fast stops at core on a failure).
- Docs have word ceilings (`DocBudgetTests`): an `AREA.md` or CLAUDE.md edit must not raise the count.
- A claim edit that changes a module's counts needs `python3 register/scripts/flip-claim.py recompute --module <Module>` plus the matching row and totals in `register/START-HERE.md`. Check them with `swift test --package-path register/ExperimentTests`, and run that only when `pgrep -x xcodebuild` prints nothing.
- Exact writer-facing text in this plan is a verbatim requirement. Writer-facing sentences are plain English, with curly quotes around titles.
- Only one implementer works in the tree at a time.

## Review Focus

1. **H1:** a keystroke, a Return, and a paragraph delete each made while the burst append is suspended must all survive a reload. A burst with no concurrent change must still clear exactly as before. Don't let a stale buffer re-emit forever.
2. **Q5:** at quit, every open Document's burst and pending mirror reach disk before ANY document seals.
3. **E1:** a closed piece's run must not reopen the piece in the editor, must not leave a transient Document registered, and must not mint duplicates against notes already open (the dedupe backstop runs on the landing path too).
4. **L2:** a result from piece A's head must never land on piece B's head, and a Confirm on a cast sheet must ask posture again.

---

### Task 1: The burst flush clears only what it emitted (H1; #152) — opus

**Files:**
- Modify: `Maugham/OpLog/Document.swift` (`flushBurstNow`, plus `recordChange` and the ordering mutators that set `_orderingDirty` / `_orderingChangedSinceLoad`)
- Modify: `Maugham/OpLog/PendingBuffer.swift` (`clearIfUnchanged`, `clearInMemoryOnly`, and how the buffer is keyed)
- Test: beside the existing burst tests (`grep -rln "beforeChainedAppendForTesting\|flushBurstNow" MaughamTests`)

Contract:
- `flushBurstNow` records, before its await, exactly what it is emitting: each buffered paragraph's `next` and an ordering generation.
- After the await it removes a buffer entry only when the entry still equals what was emitted.
- It resets the two ordering flags only when the ordering generation is unchanged.
- A new `orderingGeneration` counter (private) is bumped at every site that sets `_orderingDirty = true`.
- The same snapshot-relative rule applies to the pending mirror's file clear: `clearIfUnchanged` already compares bytes, so check that the in-memory side matches.

Steps:
- [ ] Red tests, each using `beforeChainedAppendForTesting` (or the nearest existing in-append hook) to act while the append is suspended, then reload from disk:
  1. Type into paragraph P during the append; P's new text survives.
  2. Press Return (split) during the append of a sequence-bearing burst, type into the new paragraph, then close with no further ordering change. The new paragraph survives the reload and appears in `sequence`. This is the finding's own failure.
  3. Delete a paragraph during the append; it stays deleted.
  4. Control: a flush with no concurrent change leaves the buffer empty and the flags false, and the next flush emits nothing.
- [ ] Implement. Then run the disable experiment on test 2: restore the unconditional flag reset, and test 2 goes red.
- [ ] Update or add the OpLog claim for "a burst flush never discards a change made during its own append", recompute, and update START-HERE.
- [ ] Gates. Commit.

### Task 2: ⌘Q flushes everything first, then seals; no rotation at quit (Q5, Q4; #152) — opus

**Files:**
- Modify: `Maugham/Stores/DocumentStore.swift` (`close()`), `Maugham/OpLog/Document.swift` (`close()` / `performClose()`, around the `sealTailIfNeeded` call)
- Modify: `Maugham/QuitCoordinator.swift` (the header comment's "so a quit never hangs")
- Test: beside the existing quit/close tests (`grep -rln "QuitCoordinator\|closeWillFinishForTesting" MaughamTests`)

Contract:
- `DocumentStore.close()` runs two passes: (1) every open Document's burst flush and pending mirror, then (2) each Document's seal and the rest of its close.
- Split `Document`'s close into a public `flushForQuit()` and the existing close. Don't duplicate the flush logic: `performClose` calls the same flush.
- The quit path passes a flag (or calls a variant) so `sealTailIfNeeded`'s rotation is skipped (D3). A non-quit close (a piece switch, a project close) still rotates as today.
- The QuitCoordinator comment says what is true: the bound limits how long the quit waits on async closers, and it cannot pre-empt synchronous main-thread work. Say which work is left (a coordinated seal of the tail).

Steps:
- [ ] Red test: two open Documents, A and B, both with unflushed typing. Hold A's seal (use or add a test hook at the seal). Assert B's typing is already in its op log or pending mirror while A is held.
- [ ] Red test: a quit close does not call rotation (count calls through the existing seam, or add a `ForTesting` counter beside it). A non-quit close still rotates.
- [ ] Implement; fix the comment.
- [ ] Gates. Commit.

### Task 3: A stale pending fold never overwrites a newer op (Q6; #152) — sonnet

**Files:**
- Modify: `Maugham/OpLog/Document+Load.swift` (the stale-basis arm of the pending recovery, which "always recovers")
- Test: beside the existing pending-recovery tests (`grep -rln "pendingRecovery" MaughamTests`)

Contract: in the stale arm, skip a recovered change whose paragraph has an op from THIS device later than the pending file's `basis`. Recover every other change as before.

- [ ] Red test: append a burst for P (text "new"), leave a pending file whose basis predates that burst and holds P = "old" (the crash window between the append and the clear), then load. P reads "new" and no `.pendingRecovery` op for P is appended. Control: a paragraph with no newer op still recovers. Disable experiment on the skip.
- [ ] Implement; update the OpLog claim that describes the stale arm.
- [ ] Gates. Commit.

### Task 4: A quit in progress refuses new leases and MCP calls (Q7; #152) — sonnet

**Files:**
- Modify: `Maugham/ProjectSessionRegistry.swift` (`acquire`), the MCP router's dispatch entry (`grep -rn "func dispatch\|func handle(" Maugham/MCP | head`), `Maugham/QuitCoordinator.swift` (`hasBegun` gains real readers)
- Test: beside the existing registry and MCP router tests

Contract:
- Once `QuitCoordinator.hasBegun` is true, `acquire` refuses: look at its current failure style and use it.
- The MCP router answers every tool call with an error whose message is exactly `Maugham is quitting; try again after it relaunches.`
- Find out how the registry and the router reach the coordinator now. Inject the coordinator, or a `() -> Bool`, rather than adding a global.

- [ ] Red tests: after `begin`, `acquire` refuses and an MCP tool call gets the error. Before `begin`, both work. Disable experiment.
- [ ] Implement.
- [ ] Gates. Commit.

### Task 5: Restart & Update — no swap under a relaunched app; the Finder fallback resets the state (U5, U6; #152) — sonnet

**Files:**
- Modify: `Maugham/Updates/UpdateInstaller.swift` (the swap helper script near its wait on the old pid), `Maugham/MaughamApp.swift` (`performInstall`'s Finder fallback), `Maugham/Updates/UpdateChecker.swift` (a way to return to `.readyToInstall`)
- Read first: `Maugham/Updates/AREA.md` and `docs/superpowers/notes` entries on the updater hardening (`grep -rl "swap helper" docs/superpowers`)
- Test: the existing UpdateInstaller and UpdateChecker tests

Contract:
- **U5:** before the swap, the helper checks whether any process is running the installed bundle's executable (by path, for example `pgrep -f "<bundle>/Contents/MacOS/<exe>"` inside the helper script; the helper is a script, so this `pgrep -f` is not the CLAUDE.md case). If one is running, it records the failure the helper already records for a failed swap, with the reason `busy`, and does not swap.
- **U6:** when `launchSwapHelper` fails and the bundle is revealed in Finder, the checker returns to `.readyToInstall` with the same payload it had. The menu no longer reads "Installing…", and background checks resume.

- [ ] Red tests: U6, a failing launcher leaves the state `.readyToInstall`. U5, a generated helper script contains the busy check before the swap step (assert on the script text the existing tests already inspect), and, if the existing tests run the script against a fake bundle, a live process from the fake bundle makes it record `busy`.
- [ ] Implement.
- [ ] Gates. Commit.

### Task 6: A check or round whose piece closes mid-run still lands, or is not filed (E1, L1; #155) — opus

**Files:**
- Modify: `Maugham/Compiler/CompilerOrchestrator.swift` (`runRequested`'s second `reading(docId)` guard for L1; `finish`'s `.resultText` arm), `Maugham/Compiler/CompilerEnvironment+Project.swift` (`liveParagraphText`, `mintAnnotations`)
- Read first: `Maugham/Compiler/AREA.md`; the annotation claims; how an MCP note reaches a piece that isn't open (`grep -rn "transient" Maugham/Stores/DocumentStore.swift Maugham/MCP | head`). That is the landing door D1 reuses. Don't write a second one.
- Test: beside the existing orchestrator tests that drive a fake runner through `finish`

Contract (D1, D2):
- When the run's piece is not open at `finish`, the run parses its anchors against, and mints into, the piece's current op-log state through the existing door used for a piece that isn't open. It asks posture first, as that door does. The document is not registered as open, is not shown in the editor, and is closed (flushed) after the mint. The dedupe backstop in `mintAnnotations` runs exactly as it does for an open piece.
- If the piece cannot be loaded (trashed, renamed away, or refused by posture), `finish` does not call `diagnostics?.replace`, does not advance the marker, and does not spend the round number. Set `runState = .failed(docId:, kind:, failure: .pieceClosed, at:)`, with a new `CompilerFailure.pieceClosed` whose writer-facing text is D2's sentence.
- **L1:** the second `reading(docId)` guard in `runRequested` (after the burst flush and the posture wait) sets the same `.failed(.pieceClosed)` instead of returning silently.
- Fix the comment that promises "the next run over the same prose raises the same findings".

Steps:
- [ ] Red tests with a fake runner:
  1. Start a check, close the piece's Document between send and answer, then deliver a result with two anchored questions. Both notes exist on the piece (load it and list annotations), the report is filed with them, and nothing is left registered open.
  2. Same, but trash the piece before the answer. The previous report and marker are unchanged, `runState` is `.failed(… .pieceClosed …)`, and a round's number is not consumed (the next round gets the same number).
  3. **L1:** close the piece during the posture wait. `runState` is `.failed(.pieceClosed)`.
  4. Dedupe on the landing path: an already-open identical finding is not minted twice.
  Run the disable experiments on 2 and 4.
- [ ] Implement.
- [ ] Update the Annotations / compiler claims that describe minting, recompute, and update START-HERE.
- [ ] Gates. Commit.

### Task 7: The piece-in-language head keeps its results on its own piece (L2, L3; #155) — sonnet

**Files:**
- Modify: `Maugham/Views/Resolve/ResolveHead.swift` (where `PieceInLanguageHeadView(` is mounted), `Maugham/Views/Resolve/ResolvePieceInLanguage.swift` (`runThisPiece`, `clear(_:)`, `confirmCast`, `runNamed`, `PreflightKey`), `Maugham/Views/Resolve/ResolveEditionItems.swift` (its own `PreflightKey` and `confirmCast`, which carry the same shape)
- Read first: `Maugham/Views/AREA.md`; `Maugham/Views/Resolve/TranslationRunStart.swift`; how `HeadLetterArea` is mounted `.id(docId)` in `ResolveHead.swift`
- Test: the existing ResolvePieceInLanguage tests (pure functions; tripwire 33 forbids press-then-wait tests)

Contract:
- Mount the head with `.id` keyed on docId and language, so a piece switch makes a fresh head and a finishing Task writes into a view that is gone.
- Also capture docId at each press and drop a result whose docId no longer matches. Do it in a pure function that a test can call.
- `runNamed`, reached from a cast sheet's Confirm, asks the settled posture again through the existing `TranslationRunStart` door and refuses the run as that door refuses it.
- `PreflightKey` (both copies) gains `isOpen`, so opening the piece in place recomputes the cost.

- [ ] Red tests (no mounted press-and-wait):
  1. The pure drop rule drops a result for docId A when the head now shows B.
  2. Confirm with a posture that has turned refusing does not start a run and returns the refusal notice.
  3. Two `PreflightKey`s differing only in `isOpen` are unequal, and the head's preflight guard runs when `isOpen` flips.
  4. A source census in `TripwireGrepTests` that `PieceInLanguageHeadView(` is mounted with `.id(` (follow the file's existing style).
- [ ] Implement.
- [ ] Gates. Commit.

### Task 8: To resolve's edition rows: verbs follow posture, and the key reads no file (L4, L5; #155) — sonnet

**Files:**
- Modify: `Maugham/Views/Resolve/ResolvePane.swift` (`rebuildEditionVerbs`, its one caller in the regroup, `editionKey`), `Maugham/Views/Resolve/ResolveEditionItems.swift` (the stat behind `editionKey`)
- Read first: `Maugham/Views/AREA.md` (tripwire 51: ask `Posture` through its one door)
- Test: the existing ResolvePane / edition item tests

Contract:
- **L4:** the edition verbs are rebuilt whenever posture changes, not only on a regroup. Find the existing posture-change signal (a revision or a `MaughamEvent` the pane can observe) and key the rebuild on it. Don't add a second posture question.
- **L5:** `editionKey` performs no file system call in `body`. It is derived from state the pane already holds, updated by the `editionHeard` events the pane already observes.

- [ ] Red tests:
  1. A permit change (posture revision bump) without a regroup changes the offered verbs. Use the pure verb builder with two postures if the pane's rebuild is not testable directly, plus a census that the rebuild is called from the posture-change site.
  2. A census in `TripwireGrepTests` that `editionKey` and the functions it calls contain no `FileManager` / `attributesOfItem` / `fileExists`.
  Run the disable experiment on 2.
- [ ] Implement.
- [ ] Gates. Commit.

### Task 9: Resolve navigation selects the span on a piece that wasn't open (L6; #155) — sonnet

**Files:**
- Modify: `Maugham/Views/Resolve/ResolveNavigation.swift` (`post`), and the editor's receiver of `.maughamNavigateToAnnotation` (`grep -rn "maughamNavigateToAnnotation" Maugham`)
- Read first: `Maugham/Editor/AREA.md` (tripwire 21: every post declares its scope)
- Test: the existing ResolveNavigation tests

Contract: the annotation event carries `doc_id`, and its receiver ignores an event for another document. If the destination is not yet loaded, the selection applies once it loads. Find whether the paragraph event already has a "pending until load" path, and reuse it rather than reordering by timing.

- [ ] Red tests:
  1. The payload of a row on another piece carries that piece's `doc_id`.
  2. The receiver, given an event for a doc it is not showing, does nothing.
  3. Pending-then-load selects the span. Reuse the paragraph path's test shape.
  Run the disable experiment on 2.
- [ ] Implement.
- [ ] Gates. Commit.

### Task 10: Release notes, docs sweep, issue ledger, full gate — sonnet

**Files:**
- Create: `docs/release-notes/v0.49.2.md` (template `docs/release-notes/_template.md`; voice of `v0.49.1.md`)
- Modify: any guide page or AREA.md that describes the behaviours above (`grep -rn "nowhere to land\|never hangs\|Installing…" Maugham/Resources docs Maugham/*/AREA.md`)

- [ ] Release notes: one plain line per fix a writer can notice (H1, Q5/Q4 as one line, Q7, U5, U6, E1, L2, L6). Known issues carry over only what is still true.
- [ ] Sweep sibling docs for now-false claims (CLAUDE.md default workflow item 10).
- [ ] `./scripts/test.sh full` and `./scripts/test.sh core`; quote both summaries. Commit.
