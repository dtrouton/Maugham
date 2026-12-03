# Hardening 2026-11-30 batch 3 (issues #153, #157) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close every finding of #153 (S1–S4: the accept guard, the two travel walks, a figure restore stopped partway, the phone's stale paragraph) and #157 (G1–G9: figures and tables) so Maugham 0.49.3, and the phone's next build, can ship them.

**Architecture:** Fixes at existing seams, plus five named additions: one shared travel rule in Core that both walks call (Task 2), a `SuggestionSplice.stands` predicate (Task 2), the figure's "source seen" fact as an additive payload field (Task 5), a Core slice-at-delete helper (Task 6), and one Core answer for an image figure's picture file (Task 8). No task uses an API a later task defines.

**Tech Stack:** Swift, SwiftUI/AppKit, XCTest; `./scripts/test.sh`.

**Source of the findings:** `gh issue view 153` (S1–S4) and `gh issue view 157` (G1–G9). The audit notes are `docs/superpowers/notes/2026-11-22-sweep.md` §3 ("Suggestions and figure notes") and `docs/superpowers/notes/2026-11-29-maintainability-review.md` §3.3. **The line numbers in the issues have drifted.** Find each site by its symbol, not by the line. Every finding below was checked against the code on this branch; none is dropped.

## Decisions

- **D1 (#157 G1), Denver's ruling, 2026-11-30: a snapshot figure marked "source changed" offers two verbs** on its To resolve item and in the inspector:
  - **Refresh from Source** re-copies the Research table into the figure. It is op-logged and undoable.
  - **Keep This Copy** records that the writer has seen this source change: an op-logged "source seen" fact folded into the figure's source state. The mark clears until the source changes again.
  - Both ask posture through the one door (tripwire 51), like the figure's other writer verbs.
  - Task 5 files it as RULING-66.
- **D2 (G1's shape), made on Denver's behalf: "source seen" is an additive payload field, so there is no schema bump and no paired release.** The fact rides as a new optional `source_seen` field on a `figureSettings` op whose `settings` is absent. Three shapes were weighed:
  - **A new `FigureSettingsChange` word.** An older build's `FigureSettingsChange.init(from:)` throws on the unknown word, so the whole op line fails to decode and is quarantined (`OpLogQuarantine`). Rejected.
  - **A new `OpKind`.** OpKind's SCHEMA CONTRACT note requires bumping `ProjectManifest.currentSchemaVersion` to 11. `ProjectManifest.init` stamps new manifests with `currentSchemaVersion`, so every book made after the bump would shut out 0.49.2 Macs and every shipped phone. That is a paired Mac + phone release for a mark. Rejected.
  - **The chosen shape.** An older build decodes the payload, since unknown keys are ignored. Its `FigureOpPayload.validate` refuses a `figureSettings` with no `settings`, so its `FigureDeriver.fold` drops the op with a diagnostic and the line stays in the log. The older build goes on showing the old "changed" mark: the mark is stale, no words are lost, and nothing is re-saved.
  - A Core test pins the older build's reading (Task 5).
- **D3 (G1), made on Denver's behalf: Refresh's reach.**
  - A table figure made from a Research table re-copies the table.
  - An image figure made from a Research picture or PDF re-copies the picture, through `FigureDocument.setImage(fromURL:undoManager:)`'s path.
  - A source that is gone offers **Keep This Copy** only.
- **D4 (#153 S1), made on Denver's behalf: when the note's own history says its splice is live and the splice is not in place, Accept is status-only.** It never re-resolves the span. The issue's other shape (requiring the resolved occurrence's prefix and suffix to match) still splices when the writer has edited near the anchor, which is the same failure. A writer who removed the applied text by hand and then accepts gets an accepted mark over their own text, and can see it. That beats a second word silently rewritten.
- **D5 (#153 S2): the two travel walks call one Core rule.** The figure walk's F2 semantics win:
  - **Accepted at the cut:** the latest honoured line at the cut is any accept, whether it carried text or not.
  - **No carrying accept on the far side:** the note is judged by its anchor. The manuscript judges with `SuggestionSplice.stands` against the target text and the current text; the figure judges by its anchor cell and suggested content.
  - **The cut is the caller's:** the manuscript passes `RewindImpact.momentEnd`, and the figure passes its raw pointer.
  - **"Took the change out":** a `claudeAcceptRevert`, or a `.rewind`-stamped `annotationReopen`, for both walks. A figure stream never holds the second, so the figure loses nothing.
  - **Withdrawn notes stay each caller's business.** The manuscript acts on them without reporting them. The figure leaves them out, because it plans from the notes it shows.
- **D6 (#153 S3): a re-run of a figure restore counts a cell an earlier run of the SAME checkpoint already wrote as written by this one.** The evidence is a line past the pointer stamped `sourceCheckpoint == checkpointId` that set the cell (or revived its row or column), with the cell still holding that value. A value alone cannot tell "an earlier run wrote this" from "the writer typed the checkpoint's value back", and R-A says the second is left alone.
- **D7 (#157 G5), made on Denver's behalf: ⌘Z of a row or column delete puts back what the merged stream says the row held at the delete.** It does not put back the deleting Mac's slice, so another device's cell write that sorts before the delete comes back too. A write that sorts after the delete stays dropped ("delete beats edit", spec §11.5).
- **D8 (#157 G6): an accept the figure fold dropped, or still holds, did not land.** Its note derives open, never accepted: over a deleted cell it reads "cells deleted", and over a cell still in transit it reads as waiting (D9).
- **D9 (#157 G9): "waiting" is decided by the anchor's ids having no slot in the table**, meaning no insert for that id has folded. Held ops carry ops, not ids; the anchor's own question is whether its row and column exist yet, and a tombstoned id has a slot. So a tombstoned id reads "cells deleted", and an id never inserted reads as waiting.

## Global Constraints

- Branch `claude/hardening-2026-11-30c`. Commit per task. Never push, never merge, never tag.
- Before editing a path, read its area guide (CLAUDE.md "Per-area pointers"). Before changing behaviour in a module with a claims file, read its claims and filings under `register/reconciliation/` (Rewind, Annotations and OpLog are the likely ones).
- Test first: write the failing test, run it, and see it fail for the stated reason. Then fix. **Every negative assertion gets the disable experiment:** remove the guard, watch the test fail, restore the guard, and quote the output in your report.
- **Gates run in the FOREGROUND as ONE command, with a 600000 ms timeout, and you wait for the result.** Use `./scripts/test.sh only <Class> …` while iterating and `./scripts/test.sh` (fast) before you report. Never use a bare `swift test` or `xcodebuild`, `run_in_background`, or a Monitor wait. Never end your turn while a gate is running. Commit before you report.
- Run `./gen.sh` after adding any source or test file.
- A `Packages/MaughamCore` change also needs `./scripts/test.sh core`, and you quote its result separately (`test.sh` fast stops at core on a failure).
- Docs have word ceilings (`DocBudgetTests`): an `AREA.md` or CLAUDE.md edit must not raise the count.
- A claim edit that changes a module's counts needs `python3 register/scripts/flip-claim.py recompute --module <Module>` plus the matching row and totals in `register/START-HERE.md`. Check them with `swift test --package-path register/ExperimentTests`, and run that only when `pgrep -x xcodebuild` prints nothing.
- Exact writer-facing text in this plan is a verbatim requirement. Writer-facing sentences are plain English, with curly quotes around titles.
- Only one implementer works in the tree at a time.
- No test presses a mounted control and then waits for its effect (tripwire 33). Drive the model or the host, and await the task the call returns (`FigureGridController.enqueue`'s `writes`, `FigureActions.refreshPins`' answer), never a poll.

## Review Focus

1. **The shared travel rule (Task 2) against both of its callers.**
   - The manuscript's "accepted at the target" now counts a status-only accept (D5). M4-RW-040's and M4-RW-042's controls must still hold.
   - The preview, `restoreToOp` and `PartialRestorePicker.revertPlan` read one walk, so promise and act cannot disagree.
   - The figure plan's classes are unchanged for every existing `FigureRestoreNotePlanTests` case.
   - The census must fail on a restated rule, and its planted offender must fire.
2. **The accept guard (Task 1).**
   - Status-only applies only when `spliceLive` holds and the splice is not in place.
   - A first accept, the coincidence shape ("It was dark, very dark."), and an accept after a text-carrying Revert all still splice as before.
   - Mac and phone return the same plan, and the phone's plan is built from the fresh read's paragraph.
3. **What the figure annotation walk counts as accepted (Tasks 3 and 4).**
   - After Task 4 an accept the fold dropped or holds is not accepted anywhere: the inspector, To resolve, the phone, `FigureRestoreNotePlan`, and the restore's re-run.
   - The re-run's "already written" set (D6) reads stamped lines, never values alone, so R-A still leaves a cell the writer typed back.
4. **The "source seen" fact (Task 5).**
   - An older build reads it as an inert, diagnosed op (D2).
   - Refresh from Source is one ⌘Z for the cells and the mark, and Keep This Copy is one ⌘Z.
   - The drift guards decline when another device moved the mark.
   - `FigureRestoreDiff` puts the mark back on a restore.
   - Both verbs ask the figure's door (`FigureActions.mayEdit` in the view, `requireWritable` in the host). Tripwire 52's figure mutator population counts the new verbs.
5. **The merged slice (Task 6).**
   - The undo revives what every device's merged stream says the row held at the delete.
   - The redo declines unless the row holds exactly what that undo put back.
   - A cell write that sorts after the delete stays dropped.
6. **Grid typing is never lost (Task 7).**
   - Every way the queued `setCell` can throw leaves the typed text either open in the cell or in exactly one notice that carries it.
   - A door refusal still reloads the grid and asks the gate again.

---

### Task 1: The accept guard never re-resolves a live splice; the phone splices from the fresh read (S1, S4; #153) — opus

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/SuggestionSplice.swift` (`planAccept`; the doc comments on `planAccept` and `spanAlreadyApplied`)
- Modify: `MaughamPhone/Annotations/AnnotationWriter.swift` (`makeAccept(for:currentParagraph:verifyingAgainst:)`, `accept(_:currentParagraph:verifyingAgainst:)`)
- Modify: `MaughamPhone/Annotations/AnnotationDetailView.swift` (`performAccept`)
- Modify: `register/reconciliation/Annotations.claims.json` (M5-AN-076)
- Read first: `Packages/MaughamCore/Sources/MaughamCore/AREA.md`; `MaughamPhone/AREA.md` (the `claudeAccept` rule); `Maugham/OpLog/AREA.md` ("A suggestion already in the text is accepted status-only"); M5-AN-076 and its filing
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/SuggestionSpliceTests.swift`, `MaughamPhoneTests/AnnotationWriterTests.swift`, and beside `MaughamTests/Integration/AcceptOverAppliedTextTests.swift`

Contract:
- **S1:** in `SuggestionSplice.planAccept(annotationId:paragraphId:suggestion:span:paragraph:ops:amendments:)` the order of tests is:
  1. `isAppliedInPlace` → `.statusOnly`, as today.
  2. The `spanAlreadyApplied` arm (`textCanAnswer` || `spliceLive`) → `.statusOnly`, as today.
  3. **New:** a span suggestion (`span` non-nil with a non-empty quote) whose `spliceLive(annotationId:ops:amendments:)` is true → `.statusOnly` (D4). `attempt` is never asked for it.
  4. Otherwise `attempt`, as today.
  - A paragraph-level suggestion (no span) is unchanged: its bare text is the whole paragraph, so `attempt` cannot land elsewhere.
- Correct the false doc sentence on `spanAlreadyApplied` ("one that does not is caught by `isAppliedInPlace`, or its anchor is lost") to say what catches it now. `planAccept`'s numbered comment gains the new step.
- **S4:** in `makeAccept`, when `verifyingAgainst` is given, the live paragraph is the fresh judged read's own: `Deriver.derive(ops: loaded.ops).paragraphs[pid]`, falling back to `annotation.priorText ?? ""` (the Mac's fallback in `Document.acceptAnnotation`). The caller's `currentParagraph` is used only when no judged read is given.
  - `AnnotationDetailView.performAccept` stops passing `currentParagraph`. It passes the same `fresh` read it verifies against, which is already `loadJudged`, else `loaded`.
- Mac and phone keep calling the one Core plan (tripwire 19).

Steps:
- [ ] Red tests:
  1. **Core, other occurrence (the issue's repro):** "The dark night; the dark sea." with a span on the first "dark" → "black". Accept (text-carrying) → a peer's archive → the pane's reopen → the writer edits "sea" to "ocean". `planAccept` answers `.statusOnly`, never `.splice` of the second "dark".
  2. **Core, fuzzy:** the same history, where the live paragraph has no "dark" left but a 0.6-bigram near-match exists elsewhere. The answer is `.statusOnly`.
  3. **Core controls:**
     - a first accept still splices;
     - after a text-carrying Revert (`spliceLive` false) the accept splices again;
     - the coincidence shape ("It was dark, very dark." on the second "dark", never accepted) splices.
  4. **Phone S4:** `makeAccept` given a judged read whose ops hold a newer paragraph than the `currentParagraph` argument. The accept's `prior` is the judged read's paragraph.
  5. **Mac:** the repro through `Document.acceptAnnotation` leaves the paragraph "The black night; the black sea." with a status-only accept line.
  Run the disable experiments on 1 (remove step 3) and on 4 (restore the caller's paragraph).
- [ ] Implement.
- [ ] Amend M5-AN-076 with case (3), recompute Annotations, and update START-HERE.
- [ ] `./scripts/test.sh core`, `./scripts/test.sh phone`, then the fast gate. Quote all three. Commit.

### Task 1b: Remove RULING-33's repair (Denver, 2026-12-01) — opus

Design: `docs/superpowers/specs/2026-12-01-remove-reject-repair-design.md`.

- [ ] Tests first, red for the stated reason on today's code, each then green by the removal: (a) **the typed-words bug, one Mac sets it up:** accept, rewind to before it, retype the change by hand, flush, reject, then a peer's unrelated line merges: the typed paragraph stands in `paragraphs`, in the log's derive and in `displayText`, the note is rejected, and the merge appended no line for the note; (b) the plain race (accept here, a newer peer reject merges): rejected, accepted words stay, no line appended; (c) the typed-by-hand shape without a rewind, if one of the earlier probes is distinct from (a).
- [ ] Also pin the way out: (b), then Reopen, then Accept (status-only, no line records prior == next), then Revert puts the pre-accept text back. Both Mac and, through Core's plan and `makeRevert`, the phone.
- [ ] An OLD repair line in a log still folds (text out, rejected) and History still words it apart. Keep those tests; build the line as a fixture.
- [ ] Delete the function, its call and comment in `handleExternalLogChange` and anything left with no reader. `appendLifecycleOp`'s `changes:` parameter goes only if nothing else passes it.
- [ ] Every test that calls the repair: rewrite to pin the new behaviour, or delete where its whole subject was the repair (say which, and why, per test). `AcceptChangedSinceAppliedTests:146` was vacuous (called on an archived note). `test_acceptingAWithdrawnSuggestion…` and `test_reopeningAWithdrawn…` are unrelated to the repair and stay.
- [ ] A census (planted offender and control): no production code in `Maugham/` writes `.rejectConvergence`.
- [ ] Register: RULING-33 marked withdrawn 2026-12-01, text kept, with Denver's words: "this feels like we are maybe getting into an area where something is maybe clashing in intent", then "yes" to removing the repair (a ratified option: the weaker basis). Refile M5-AN-057, M5-AN-034's "A peer REJECT was always safe" sentence, and M5-AN-028 / M5-AN-058, which cite RULING-33 for the withdrawn-note guard (that guard stays; RULING-22 reaches it). Sweep the ledger, hashes, counts, RULING-33's row in the pin list, every other citation. Do not invent a new ruling number.
- [ ] `formal/`: the repair's `Fixed_` pair no longer describes the app. README says so, `NoRejectedButSpliced`'s violated config is once more the shipped behaviour and not a bug; say why (the model has no typing). Do not edit `PREDICTIONS-annotation.md`. Run TLC only if `formal/check.sh` already works here; otherwise say it was not run.
- [ ] `Maugham/OpLog/AREA.md` (both bullets; word ceiling), source comments naming the repair (`SuggestionSplice`, `Deriver`, `SynthesisSource`, `ProjectManifest`, `HistoryRow`, phone), `docs/release-notes/v0.49.3.md` (fixed, and: update every Mac). Grep for `RULING-33`, `repairRejected` and `onvergence` at the end and account for every hit left.

### Task 1c: Two suspected word-loss paths in a merge — opus

Each: a failing test first, through the real entry point. If it cannot be made to fail, report how it was tried and change nothing.

- [ ] **Typing during the load.** `handleExternalLogChange` flushes, awaits the load, then assigns `paragraphs` and `sequence`. Type (through `setFullText`, as the editor does) while suspended in the flush's append, in the load, and in any later await before the display recompute. Contract: the words are in the live text and display, and reach the log. Two devices' edits to one paragraph stay latest-wins.
- [ ] **An accept re-emitted.** `acceptAnnotation` and `revertAcceptedAnnotation` record their paragraph in `pending`. A peer Revert that arrives before this Mac's burst flushes is overridden by the flush. Contract: an accept's or revert's own text is not emitted a second time; typing after it in that paragraph still is, with a right `prior`; crash safety and autosave are no worse.

### Task 1d: Typing no longer drops another Mac's paragraphs (step 1) — opus

Design: `docs/superpowers/specs/2026-12-02-paragraph-order-step1-design.md`. Ruling RULING-67 (RULING-66 is reserved for Task 5).

- [ ] Tests first, through real entry points with two Documents on two device streams and lines copied across (the reviewer's probe shape). Red on a036683b for: first burst after load drops a peer's new paragraphs (pending, and already flushed with a newer opId); a peer's deletion comes back; a peer's reorder is undone; the 50-burst floor drops them; a flush during a merge (timer, ⌘S, a second `handleExternalLogChange`) drops them; typing during a merge resurrects a DEPARTED paragraph (RULING-67). Controls that must stay green: a writer's own Return/delete/move/split/paste still reaches every Mac; rewind, crash recovery, a legacy sequence-less log and a fresh log derive as before; growth spec T1–T6.
- [ ] State as a test what is NOT fixed (both Macs changed order while apart) so step 2 starts from a red test.
- [ ] Fix per the design. If dropping the first-burst anchor or the floor breaks something the design did not foresee, stop and report.
- [ ] Two Documents to quiescence, random edits on both sides (the reviewer's 40-seed loop): no lost paragraph that neither side deleted, no resurrection, no ping-pong.
- [ ] RULING-67 into RULINGS.md (Denver's words: question put, answer "It leaves"), its pin and claim; fix M9-OL-028 and v0.49.3 (what is fixed, and a Known issue: two Macs that both add or remove paragraphs while apart, until step 2); AREA.md (ADR 0016 / keyframing statement now false) and the growth spec's status note.
- [ ] Review minors m1, m3, m6 from the Task 1c review.

### Task 1e: A paragraph leaves only when someone deletes it (step 2) — opus

Its own plan: `docs/superpowers/plans/2026-12-03-paragraph-order-step2.md` (spec `docs/superpowers/specs/2026-12-03-paragraph-order-step2-design.md`, approved 2026-12-03). Seven tasks; Task 2 below starts after its whole-branch review.

### Task 2: One travel rule for the manuscript and the figure (S2; #153) — opus

**Files:**
- Create: `Packages/MaughamCore/Sources/MaughamCore/TravelNoteRule.swift`
- Modify: `Packages/MaughamCore/Sources/MaughamCore/SuggestionSplice.swift` (add `stands`)
- Modify: `Maugham/OpLog/RewindImpact.swift` (`travelStatusChanges`, `preview`), `Maugham/OpLog/Document+Rewind.swift` (`restoreToOp`'s steps 8 and 8b call), `Maugham/Views/PartialRestorePicker.swift` (`revertPlan`)
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureRestoreNotePlan.swift` (`plan`; its type doc's "kept in step by tests … not by shared code")
- Modify: `MaughamTests/TripwireGrepTests.swift` (a new census), `Packages/MaughamCore/Sources/MaughamCore/AREA.md` (one line for the new file; keep the word count)
- Modify: `register/reconciliation/Rewind.claims.json` (M4-RW-040, M4-RW-042), `register/reconciliation/Annotations.claims.json` (M5-AN-073)
- Read first: `Maugham/OpLog/AREA.md`; the Rewind claims and filings; RULING-26, RULING-28, RULING-57 in `register/RULINGS.md`
- Test: a new Core `TravelNoteRuleTests`; `MaughamTests/Integration/RewindReturningAcceptTests.swift`, `MaughamTests/Views/PartialRestoreStrandedAcceptTests.swift`, `Packages/MaughamCore/Tests/MaughamCoreTests/FigureRestoreNotePlanTests.swift`

Contract:
- **The rule, once (D5).** `TravelNoteRule` in Core, with a shape like this (names may move; the split may not):
  ```swift
  public enum TravelNoteRule {
      public struct Lines: Equatable, Sendable {       // per note
          public var latest: Op; public var latestAtCut: Op?
          public var carrying: Op?; public var carryingAtCut: Op?
      }
      public enum Verdict: Equatable, Sendable {
          case stranded(by: Op)            // its newest carrying accept is past the cut
          case strandedByAnchor            // accepted now, none past the cut: the caller judges by anchor
          case returning(by: Op)           // the carrying accept the cut held
          case returningByAnchor(accept: Op) // accepted at the cut without carrying (a guarded accept)
      }
      public static func lines(in ops: [Op], cut: String, amendments: AnnotationAmendments,
                               carries: (Op) -> Bool, considering: (String) -> Bool) -> [String: Lines]
      public static func verdict(_ lines: Lines, cut: String) -> Verdict?
  }
  ```
  - `lines` folds honoured lifecycle lines (`AnnotationDeriver.isHonouredLifecycleOp`) for `latest`/`latestAtCut`, and the newest `claudeAccept` for which `carries` is true for `carrying`/`carryingAtCut`. ULID order; `atCut` is `opId <= cut`.
  - `verdict`:
    - **acceptedAtCut** = `latestAtCut?.kind == .claudeAccept`.
    - **Stranded:** `latest` is a `claudeAccept` and not acceptedAtCut. Then `carrying` past the cut gives `.stranded(by:)`, and otherwise `.strandedByAnchor`.
    - **Returning:** `latest` took the change out (a `claudeAcceptRevert`, or an `annotationReopen` stamped `.rewind`), it is past the cut, and the note was acceptedAtCut. Then `carryingAtCut` gives `.returning(by:)`, and otherwise `.returningByAnchor(accept: latestAtCut)`.
    - Anything else is nil.
- **`SuggestionSplice.stands(suggestion:span:in:) -> Bool`**, the text reading of "the suggestion is in this paragraph":
  - With no span (or an empty quote), the paragraph equals the bare text.
  - With a span, either `spanAlreadyApplied` holds, or the anchor's context with the replacement in place (`span.prefix + bare + span.suffix`, where prefix and suffix are not both empty) occurs in the paragraph.
  - Pure; asked by the manuscript walk only.
- **The manuscript walk.** `RewindImpact.travelStatusChanges` gains the two texts it judges anchors against:
  ```swift
  static func travelStatusChanges(in ops: [Op], target targetOpId: String, amendments: AnnotationAmendments,
                                  current: [String: String], atTarget: [String: String]) -> [TravelStatusChange]
  ```
  - The cut stays `momentEnd(of:in:)`, and `carries` is `!op.changes.isEmpty`.
  - `.stranded(by:)` and `.returning(by:)` map as today, with the paragraph from the accept's change.
  - The anchor verdicts read the note's creation op, the op whose `opId` is the note's id, as `Document.acceptAnnotation` reads it: `changes.first.next` is the bare suggestion, `changes.first.paragraphId` its paragraph, and `SuggestionSplice.spanAnchor(from:)` its span. Only `.suggestedChange` notes qualify.
  - **`.strandedByAnchor`** is stranded when the suggestion stands in `current[pid]` and either `atTarget[pid]` is nil (the paragraph is removed, so step 8 archives) or the suggestion does not stand in it.
  - **`.returningByAnchor`** is returning when the suggestion stands in `atTarget[pid]`. It carries the accept's `userResponse`, and the paragraph is `pid`.
  - `strandedAccepts(_:revertedBy:)` and `returningAccepts(_:writing:)` keep filtering by the paragraphs the return writes, unchanged.
  - **Callers:**
    - `preview` passes `now.paragraphs` / `target.paragraphs`;
    - `restoreToOp` passes `currentState` / `targetState`'s;
    - `PartialRestorePicker.revertPlan` passes the current paragraphs and those paragraphs with the restore op's changes applied.
- **The figure walk.** `FigureRestoreNotePlan.plan` builds its per-note lines and verdicts through `TravelNoteRule` with the raw pointer as the cut and `carries` = `op.figure?.cell != nil`. Its anchor judgement (anchor cell and suggested content, `writtenValue`) is unchanged, and so is every class it yields. Its type doc says the rule is shared and names the census.
- **The census** (in `TripwireGrepTests`):
  - the bodies of `travelStatusChanges` and `FigureRestoreNotePlan.plan` each call `TravelNoteRule.verdict(`;
  - neither restates the rule: none of the per-walk spellings `latestAtTarget[`, `latestAtPointer[`, `textAcceptAtTarget`, `cellAcceptAtPointer`, `acceptedAtTarget`, `acceptedAtPointer`;
  - a planted offender fires (follow `test_theManuscriptWriterCensusFiresOnPlantedOffenders`).
- **Twin tests:** one named list of lifecycle histories in `TravelNoteRuleTests`, each giving its verdict. The manuscript twin and the figure twin each run the histories that apply to them and name the other test in a comment.

Steps:
- [ ] Red tests:
  1. **Manuscript (a):** accept A1 → Revert → checkpoint → hand-type the suggestion and accept it (a status-only G) → rewind to the checkpoint. The note is reopened (step 8), and the preview counts it.
  2. **Manuscript (b):** hand-type the suggestion and accept G → checkpoint → Revert, status only, then edit the paragraph so the text no longer holds it → rewind to the checkpoint. The note returns to accepted (step 8b), and the preview counts it.
  3. **Checkpoint revert:** cases (a) and (b) through `PartialRestorePicker.revertPlan`, with its sheet counts.
  4. **Controls:**
     - M4-RW-042's accept → checkpoint → Revert → accept again → restore: nothing stranded;
     - M4-RW-040's Revert-before-target: stays open;
     - a writer's Stet after the target stands;
     - every existing `FigureRestoreNotePlanTests` case keeps its classes.
  5. **Core:** `TravelNoteRuleTests` over the named histories, and `SuggestionSplice.stands` over: the containing replacement; a non-containing one with context; a bare-only paragraph-level suggestion; and the absent case.
  6. The census and its planted control.
  Run the disable experiments on 1 and 2 (restore the manuscript's `textAcceptAtTarget != nil` arm) and on the census.
- [ ] Implement.
- [ ] Amend M4-RW-040, M4-RW-042 and M5-AN-073 to state the shared rule and the anchor arms. Recompute Rewind and Annotations, and update START-HERE.
- [ ] `./scripts/test.sh core`, `./scripts/test.sh phone`, then the fast gate. Quote all three. Commit.

### Task 3: A figure restore stopped partway finishes its notes when run again (S3; #153) — opus

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureRestoreNotePlan.swift` (`plan`, plus one helper)
- Modify: `Maugham/OpLog/FigureCheckpointRestore.swift` (`prepare`, which passes the checkpoint id; `run`'s doc: "Restoring again is safe")
- Modify: `register/reconciliation/Annotations.claims.json` (M5-AN-073)
- Read first: `Maugham/OpLog/AREA.md` → Figures ("A figure restore is ordinary figure ops"); Task 2's `TravelNoteRule`
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/FigureRestoreNotePlanTests.swift`; beside `MaughamTests/OpLog/FigureAnnotationDispositionTests.swift` and `MaughamTests/OpLog/FigureReturningAcceptTests.swift`

Contract:
- `FigureRestoreNotePlan.plan` gains `checkpointId: String`. It also counts as written (D6) a cell that **an earlier run of this checkpoint** wrote: a `figureCellSet`, or a note-carrying `claudeAccept`/`claudeAcceptRevert` with a cell, past `pointer`, whose `provenance.sourceCheckpoint == checkpointId`, where the cell still holds that op's `next` content. A row or column such a stamped revive brought back counts too. That value joins `writtenValue` exactly as a cell set's does. So:
  - a stranded note there gets its status-only revert;
  - a returning note gets its status-only accept;
  - a stranded note whose cell now holds its own accepted content gets no line (Goal 1).
- Spell the helper once, in Core: `static func writtenByAnEarlierRun(of checkpointId: String, ops: [Op], table: FigureTable, after pointer: String) -> [CellKey: CellContent?]`.
- R-A is unchanged: a cell the writer set back to the checkpoint's value **by hand** carries no stamp, so it is not counted, and a note on it keeps its status.
- `run`'s "Restoring again is safe" becomes true for notes. Its doc says what makes it so.

Steps:
- [ ] Red tests:
  1. **Mac:** a figure with a stranded note (accepted past the pointer) on a cell the restore writes for another note, and a returning guarded note on a revived row. Stop the restore with `FigureCheckpointRestore.betweenOpsForTesting` after the last cell change and before the first status line (bump `reloadGeneration` from the hook). Run the restore again: the stranded note is reopened, the returning note is accepted, and the second run appends no cell change.
  2. **Mac control:** the writer types the checkpoint's value back into a stranded note's cell by hand, then restores. The note keeps its status (R-A).
  3. **Core:** the plan with stamped and unstamped histories gives the classes above.
  Run the disable experiments on 1 (drop the earlier-run set) and 2 (count unstamped cells too).
- [ ] Implement.
- [ ] Amend M5-AN-073 (a re-run finishes its notes), recompute, and update START-HERE.
- [ ] `./scripts/test.sh core`, `./scripts/test.sh phone`, then the fast gate. Quote all three. Commit.

### Task 4: An accept the fold dropped is not accepted; a waiting anchor says so; widths have a ceiling (G6, G9, G8; #157) — opus

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureDeriver.swift` (`FigureState`: the op ids it did not apply; `fold`'s `drop`; `derive`'s still-held tail; `.columnWidth` and the column revive's width)
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureTable.swift` (`static let maxColumnWidth: Double = 4096`)
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureCellAnchor.swift` (`Resolution`, `resolve(in:)`)
- Modify: `Packages/MaughamCore/Sources/MaughamCore/AnnotationDeriver.swift` (`derive(ops:paragraphs:amendments:figureTable:)`), `Packages/MaughamCore/Sources/MaughamCore/AnnotationAggregation.swift` (`allAnnotations`, `figureTable(in:)`), `Packages/MaughamCore/Sources/MaughamCore/Annotation.swift` (`figureWaiting`), `Packages/MaughamCore/Sources/MaughamCore/SuggestionDisplay.swift` (`figureAnchorLine`)
- Modify every caller the compiler names: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureCellNotes.swift`, `FigureRestoreNotePlan.swift`, `MaughamPhone/Annotations/AnnotationLoading.swift`, and the Mac's `FigureDocument` notes read
- Modify: `Maugham/OpLog/FigureDocument+Annotations.swift` (`FigureNoteError`: `anchorWaiting`; `acceptSuggestion` and the other note answers that refuse `anchorOrphaned`), `Maugham/Views/FigureInspector.swift` (the note address line)
- Read first: `Packages/MaughamCore/Sources/MaughamCore/AREA.md`; `MaughamPhone/AREA.md`; `Maugham/OpLog/AREA.md` → Figures; M5-AN-073
- Test: Core `FigureDeriverTests`, `FigureCellAnchor` tests, `AnnotationDeriver` figure tests; phone `FigureAnnotationDetailTests`; the Mac's figure accept tests

Contract:
- **G6 (D8):** `FigureState` records the op ids the fold did not apply. These are each op `fold`'s `drop` names, plus each op still held when `derive` ends (`public internal(set) var unapplied: Set<String>`).
  - The figure annotation walk takes the figure's `FigureState`, not its table: `figure: FigureState?` replaces `figureTable: FigureTable?` on `AnnotationDeriver.derive` and `AnnotationAggregation.allAnnotations`, and `figureTable(in:)` becomes `figureState(in:)`.
  - An honoured `claudeAccept` (or `claudeAcceptRevert`) carrying a cell whose op id is in `unapplied` does not count as that note's lifecycle line. The note derives as if the line had not landed: open, and orphaned or waiting by its anchor.
  - `FigureRestoreNotePlan`'s `carries` and its latest-line fold leave those ops out too, so the restore and the inspector agree.
- **G9 (D9):** `FigureCellAnchor.Resolution` gains `.waiting`. `resolve(in:)` answers it when a named row or column has no slot (`FigureTable.rowSlotIndex(of:)` / `columnSlotIndex(of:)` is nil), and `.orphaned` only for a tombstoned id.
  - `Annotation.figureWaiting` is true for it, and `figureOrphaned`/`isStale` are false.
  - `SuggestionDisplay.figureAnchorLine` reads `waiting for its cells · <figure title>` (a new `SuggestionDisplay.cellsWaiting = "waiting for its cells"`). The Mac inspector's address line shows the same words.
  - `acceptSuggestion` (and every note answer that refuses an orphaned anchor) refuses a waiting one with `FigureNoteError.anchorWaiting`, which reads `This note’s row or column hasn’t arrived from another device yet. Try again when it has.`
- **G8:** at fold time, a `.columnWidth` width, and a column revive's `removed.width`, are clamped to `FigureTable.maxColumnWidth`. A non-finite width folds as nil (the automatic width) and is diagnosed. `FigureGridLayout.widths(for:)` keeps its floor.

Steps:
- [ ] Red tests:
  1. **G6 (Core):** a stream with an accept carrying cell (r1, c1) and another device's `deleteRow(r1)` sorting before it. The note derives open and orphaned, not accepted. **Control:** the same accept with no delete derives accepted.
  2. **G6 (Mac):** the merged stream through `FigureDocument`. The inspector's note reads "cells deleted" and offers no Revert.
  3. **G9 (Core):** a note anchored to a row whose insert has not folded reads waiting with the verbatim anchor line. A tombstoned row still reads "cells deleted". Accept refuses with the verbatim sentence.
  4. **G9 (phone):** the detail view's anchor line for the waiting note.
  5. **G8 (Core):** a `columnWidth` of 1e300 folds to 4096, a NaN folds to nil with a diagnostic, and 120 is unchanged.
  Run the disable experiments on 1 (count the unapplied accept), 3 (answer `.orphaned` for no slot) and 5 (drop the clamp).
- [ ] Implement.
- [ ] Amend M5-AN-073's accepted-set sentence, recompute, and update START-HERE.
- [ ] `./scripts/test.sh core`, `./scripts/test.sh phone`, then the fast gate. Quote all three. Commit.

### Task 5: A changed snapshot can be refreshed or kept (G1; #157; Denver's ruling D1) — opus

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureOp.swift` (`FigureOpPayload.sourceSeen`, its `CodingKeys`, `validate`; a new `FigureSourceSeen` value beside `FigureSource`)
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureDeriver.swift` (`FigureState.sourceSeen`; `fold`'s `.figureSettings` arm)
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureInverse.swift` (`inverse(of:kind:)`'s `.figureSettings` arm), `FigureReturnDiff.swift` (`applied`'s simulation), `FigureRestoreDiff.swift` (`changes(from:to:parks:)`)
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureCardModel.swift` (`FigureSource.hasChanged(currentHash:)` → `hasChanged(currentHash:seen:)`)
- Modify: `Maugham/Stores/DocumentStore+Figures.swift` (`snapshotSourcesChanged`)
- Modify: `Maugham/OpLog/FigureDocument.swift` (two new verbs, beside `refreshPins`)
- Modify: `Maugham/Stores/ProjectStore+FigureResearch.swift` (the source read `useInDocument` does, factored so Refresh reads the same way)
- Modify: `Maugham/Editor/FigureGridController.swift` (two verbs beside `refreshPinsFromResearch`), `Maugham/Views/FigureActions.swift` (beside `refreshPins(_:)`)
- Modify: `Maugham/Views/Resolve/ResolveFigureSource.swift` (`ResolveFigureChange`, `ResolveFigureSourceOffers.of`, `ResolveFigureSourceRow`; the "Durable" doc), `Maugham/Views/FigureInspector.swift` (the changed-source section)
- Modify: `MaughamTests/TripwireGrepTests.swift` (tripwire 52's `figureMutatorSpellings`)
- Modify: `register/01-claims-ledger.json` (`_meta.rulings`), regenerated `register/RULINGS.md`, `docs/superpowers/specs/2026-10-24-figures-and-tables-design.md` (F3: one sentence linking the ruling)
- Read first: `Packages/MaughamCore/Sources/MaughamCore/AREA.md`; `Maugham/OpLog/AREA.md` → Figures; `Maugham/Views/AREA.md` (tripwires 47, 51); `register/START-HERE.md` and `register/RECONCILE.md` for how a ruling is filed
- Test: Core `FigureOpTests`, `FigureDeriverTests`, `FigureInverseTests`, `FigureRestoreDiff` tests; a new `FigureSourceRefreshTests` (Mac); the `ResolveFigureSourceOffers` truth-table tests; the tripwire census

Contract:
- **Core (D2):**
  - `FigureSourceSeen` is `{ contentHash: String?, priorContentHash: String? }` on the wire as `{"content_hash": …, "prior_content_hash": …}`. Nil means the source was gone when seen, or before.
  - `FigureOpPayload.sourceSeen: FigureSourceSeen?` uses the key `source_seen`.
  - `validate(.figureSettings)` accepts `settings != nil || sourceSeen != nil`.
  - `fold` sets `FigureState.sourceSeen` (a `FigureSourceSeen?`) when `state.source` is non-nil, and drops it with a diagnostic otherwise. A seen line is content: parked folds nothing, as for every settings op.
  - `FigureInverse` swaps `contentHash` and `priorContentHash`.
  - `FigureReturnDiff.applied` simulates it.
  - `FigureRestoreDiff.changes` emits a seen line when the target's `sourceSeen` differs from the current one, so a restore puts the mark back as it was.
- **The one changed rule** (tripwire 19): `FigureSource.hasChanged(currentHash: String?, seen: FigureSourceSeen?) -> Bool`. The hash the copy answers to is `seen.map(\.contentHash) ?? contentHash`, where a seen nil means "gone". Changed iff the current hash differs from it. The old one-argument spelling is removed, so the compiler finds every caller: `snapshotSourcesChanged`, and the phone's `FigureCardBook` inputs if any.
- **The host verbs**, both behind `requireWritable` (`.editFigure`) asked before and after every await, refused while parked, one ⌘Z each through `registerFigureUndo`, and both new names join tripwire 52's `figureMutatorSpellings`:
  - `FigureDocument.keepThisCopy(currentHash: String?, undoManager:)` appends one seen line. Its drift guard is `state.sourceSeen` as written. Undo action name `Keep This Copy`.
  - `FigureDocument.refreshFromSource(_ read: FigureSourceRead, undoManager:)`:
    - **A table:** the changes that make the figure's table the source table read now, through `applyChanges(_:expecting:actionName:undoManager:)`'s one visit, with the seen line in the same visit. Rows and columns that match keep their ids, so cell notes and translations stay anchored; use `FigureReturnDiff.changes(from:onto:to:sidecar:sidecarPositions:…)` with the figure as both base and current. The result's cells equal by content the table *Use in Document* would make from the source now.
    - **A picture (D3):** the picture set and the seen line as one ⌘Z, the seen line riding `registerFigureUndo`'s `alongside:`.
    - Undo action name `Refresh from Source`.
- **The read** is factored out of `ProjectStore.useInDocument`: settle the open Research grid, read the table or the picture's bytes, take the hash, and apply the sidecar when its hash matches. Refresh and *Use in Document* share it, and its refusals are `UseInDocumentRefused`'s own sentences (too large, unsaved edits).
  - A source gone by the time Refresh runs refuses with `Couldn’t refresh “<figure title>”: its source is no longer in Research.`
- **Surfaces:**
  - `ResolveFigureChange` gains `sourceChanged` (from `FigureCardModel.sourceChanged`) and whether the source is still in Research.
  - `ResolveFigureSourceOffers` gains `refresh` (the source is in Research, the figure is not parked, `FigureActions.mayEdit`) and `keep` (`mayEdit`). It is pure, and tripwire 4 holds: computed with the item, never in a row body.
  - The row draws `Refresh from Source` and `Keep This Copy` beside `Compare…` and `Open`.
  - The inspector offers the same two under its changed-source line, with refusals from `FigureInspector.refusal(mayEdit:reach:readThrough:)`.
  - A table figure's verbs act through the grid's controller, so its undo stack takes them, as `FigureActions.refreshPins` does. An image figure's act through the figure's open host, else a windowless `FigureDocument.load` (as `ProjectStore.imageFilename(ofFigure:)` loads one), with the window's undo manager.
  - The "Durable" doc on `ResolveFigureChange` names Keep This Copy as the writer's way to clear it.
- **The ruling:** file RULING-66 in `_meta.rulings`, in RULING-65's shape:
  - verdict `RULED`;
  - D1's two verbs as the statement;
  - basis "Denver, 2026-11-30, in conversation";
  - D2 and D3 as the agent's recorded applications awaiting his confirmation.
  Regenerate `RULINGS.md` with `register/scripts/23-generate-rulings.py`.

Steps:
- [ ] Red tests:
  1. **Core, the older build (D2):** an encoded seen op has no `settings` key, and decodes with a payload decoder that ignores unknown keys. Under the pre-change rule (`settings != nil`) it is invalid, so an older fold drops it. Pin this with a test-local copy of the old predicate, with a comment naming D2.
  2. **Core:** a seen line clears `hasChanged` for that hash; the source changing again sets it; a seen-gone clears a deleted source until the item comes back; the inverse restores the prior; a restore to before the seen line shows the mark again.
  3. **Mac:** edit a snapshot's Research table → the card says changed → Keep This Copy → not changed, with one To resolve item fewer. ⌘Z brings the mark back. Editing the source again brings the item back.
  4. **Mac:** Refresh from Source re-copies the edited table, keeps a cell note on an unchanged row live, and clears the mark. One ⌘Z restores both the cells and the mark.
  5. **Mac, the door:** with `.editFigure` refused (a narrowed book where this Mac reviews the figure's piece), both verbs throw at the host. The offers are not drawn, and the inspector says the refusal.
  6. **Pure:** the offers truth table: gone → Keep only; parked → neither; pins-only change → Compare only.
  7. The census sees both new mutators.
  Run the disable experiments on 2 (drop the fold), 5 (drop the host's `requireWritable`) and 6 (draw Refresh for a gone source).
- [ ] Implement; file the ruling; add the spec sentence.
- [ ] `./scripts/test.sh core`, `./scripts/test.sh phone`, then the fast gate. Quote all three. Commit.

### Task 6: Undoing a row or column delete puts back the merged stream's slice (G5; #157) — opus

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureDeriver.swift` (an extension beside `removedSlice(row:)`)
- Modify: `Maugham/OpLog/FigureDocument.swift` (`deleteRow`, `deleteColumn`, `registerFigureUndo` if its inverses must be computed at undo time)
- Read first: `Maugham/OpLog/AREA.md` → Figures ("Figure undo is compensating ops"); `FigureInverse.inverse(of:kind:)`'s delete arms
- Test: Core `FigureDeriverTests`; beside the existing figure row-delete undo tests (`grep -rln "Delete Row\|reviveRow" MaughamTests`)

Contract:
- In Core, `FigureState.sliceAtDelete(_ deleteOpId: String, in ops: [Op]) -> FigureRemovedSlice?`. It folds the figure-folding ops (`FigureOpPayload.folds`) that precede `deleteOpId` in `ops`' merged order, and answers `removedSlice(row:)` or `removedSlice(column:)` for the op's row or column. It is nil when the op is not in `ops` or is not a row or column delete.
- ⌘Z of `deleteRow` / `deleteColumn` revives with `sliceAtDelete` over the host's merged stream at undo time (D7), not with the forward op's payload slice. The revive op's `removed` carries that merged slice, so its own inverse and `FigureRestoreNotePlan`'s revived cells read what was really put back.
  - When the merged slice cannot be computed, the undo declines `.drifted`, as today.
  - The undo's existing guard (`rowIsDeleted` / `columnIsDeleted`) is kept.
- The redo declines unless the row or column holds exactly the slice the undo put back.
- No writer-facing text changes.

Steps:
- [ ] Red tests:
  1. **Mac:** this Mac deletes row r1. Another device's cell set on (r1, c2), sorting before the delete, merges in (append it to the other device's stream, then `reload`). ⌘Z revives r1 holding the other device's value, not this Mac's older one.
  2. **Mac control:** the other device's write sorts after the delete. ⌘Z revives this Mac's slice, and that write stays dropped.
  3. **Mac:** redo after test 1 deletes r1 again. After a further cell edit in r1, the redo declines.
  4. **Core:** `sliceAtDelete` for a row, a column (with its width), an unknown op id and a non-delete op.
  5. The column twin of test 1.
  Run the disable experiment on 1 (revive the payload slice).
- [ ] Implement.
- [ ] `./scripts/test.sh core`, then the fast gate. Quote both. Commit.

### Task 7: Grid typing survives a thrown write; the orphan purge re-derives (G2, G7; #157) — sonnet

**Files:**
- Modify: `Maugham/Editor/FigureGridController.swift` (`commit(_:to:)`'s enqueued closure, `reopenDrifted`, `sayUnwritten`, `refused`)
- Modify: `Maugham/Views/TranslationCellsSection.swift` (`TranslationCellRows.purge`, `TranslationCellsSection.purge`)
- Read first: `Maugham/Editor/AREA.md`; `Maugham/Views/AREA.md`; `Maugham/MCP/Tools/TranslationWritePipeline.swift` (`performCells`, and step 3's delete exemption in `write`)
- Test: beside the existing drifted-commit tests (`grep -rln "R7c-8\|reopenDrifted\|writeTurnForTesting" MaughamTests`) and the cell-translation purge tests (`grep -rln "TranslationCellRows.purge\|orphanRows" MaughamTests`)

Contract:
- **G2:** the enqueued closure in `commit(_:to:)` catches a throw from `host.setCell` itself. The typing is never dropped:
  - When the grid is idle, not folded and not read-only, and the cell is live, the edit reopens on the cell holding the text, with the error's sentence shown (as `reopenDrifted` does).
  - Otherwise one notice through `sayUnwritten(text, at: cell, in:)`, with the address read in the table the cell was in. The why is the error's own sentence, its trailing full stop dropped.
  - A door refusal (`FigureEditRefused`, `FigureParkedRefused`, `DocumentNotWritableError`) still reloads the grid and calls `onAccessMayHaveChanged`, but is said only once: the unwritten notice replaces `say(_:)`'s.
  - `refused(_:)` keeps serving every other enqueued write unchanged.
- **G7:** `TranslationCellRows.purge` takes the window's `DocumentStore` in place of a table, and derives again inside:
  - `documentStore.figureCellTranslations(figureId:languages:)` for the language;
  - its `orphanRows(_:table:)`;
  - then deletes only the requested keys that are still orphans, against the fresh table.
  - A row revived since the pane loaded keeps its translation, and nothing is said for it: the pane reloads and shows it live.
  - Nothing left to delete writes nothing.
  - A read that fails is said once, with its own sentence.

Steps:
- [ ] Red tests:
  1. **G2:** set `FigureDocument.beforeCommitAppendForTesting` to throw. Commit "12" to B3 and await the controller's write task. The edit is open on B3 holding "12" (idle grid). With the grid already editing another cell, exactly one notice carries "12" and "B3".
  2. **G2 door:** the host's `requireWritable` refuses after the await (flip the posture from `FigureGridController.writeTurnForTesting`). One notice, carrying the text, and `onAccessMayHaveChanged` fires.
  3. **G7:** load the pane's orphan rows, revive the row (another device's `reviveRow` merged in), then purge. The revived cell's translation is still in the file, and a still-orphaned one is gone.
  Run the disable experiments on 1 (remove the catch) and 3 (purge the stale list).
- [ ] Implement.
- [ ] Gates. Commit.

### Task 8: One answer for an image figure's picture; a Mac-written figure read on the phone (G4, G3; #157) — sonnet

**Files:**
- Create: `Packages/MaughamCore/Sources/MaughamCore/Table/FigureImageFile.swift`
- Modify: `Maugham/MCP/Tools/FigureTools.swift` (`imageEnvelope(record:state:params:projectURL:)`), `MaughamPhone/Read/PhoneFigureBook.swift` (`imageURL(forLinePath:documentPath:)`, keeping each loaded image figure's state), `Maugham/Views/FigureSubjectColumns.swift` (`FigureSubjectSurface.shows`, `FigureImageSubject.fileURL(of:in:)`, `FigureImageURLCache`), `Maugham/Stores/ProjectStore+FigureResearch.swift` (the `.image` arm of the send-to-Research path that resolves `image.filename`)
- Modify: `Maugham/Stores/DocumentStore+Figures.swift` (one `figureImageFile(_:)` read: an open host's state, else `figureCache`, as `figureParkedItemId` reads)
- Create: `MaughamTests/Fixtures/MacFigureFixtureDump.swift` (opt-in, Mac side)
- Create: `MaughamPhoneTests/MacFigureRoundTripTests.swift` (the committed bytes and the phone's read)
- Modify: `MaughamTests/TripwireGrepTests.swift` and `MaughamPhoneTests/TripwirePhoneGrepTest.swift` (the census), `Packages/MaughamCore/Sources/MaughamCore/AREA.md` and `MaughamPhone/AREA.md` (one line each; keep the word counts)
- Read first: `MaughamPhone/AREA.md`; `MaughamPhoneTests/PhoneClaimFixtureDump.swift` and `Packages/MaughamCore/Tests/MaughamCoreTests/PhoneClaimRoundTripTests.swift` (the pattern, reversed here)
- Test: Core `FigureImageFile` tests, the phone tests above, `FigureCentreGridTests`' image-URL cache test

Contract:
- **G4:** `public enum FigureImageFile { public static func url(of state: FigureState, under projectURL: URL) -> URL? }`.
  - It is the picture the op log names: `SafeRelativePath.resolveFile(named: state.image.filename, in: FigurePathRule.figuresFolder, under:)`.
  - It is nil for no image or a name that is not a plain file (tripwire 58).
  - It never reads `FigureRecord.path`.
- Every reader of an image figure's picture calls it (tripwire 19): `read_figure` (its "no picture file on this Mac yet" refusals unchanged), the phone's `imageURL`, the Mac's image subject, and the send-to-Research arm.
  - The Mac's subject resolves the URL once per figure id and image hash in a `.task`, never in `body` (tripwire 4). `FigureSubjectSurface.shows` stays pure over a resolved URL.
  - A Research picture a line names directly (not a registered figure) keeps its existing lexical path on the phone.
- **The census:** the production callers of `FigureImageFile.url(` are a named dictionary with a count per file. No Mac or phone file resolves a figure record's `path` as a picture (`SafeRelativePath.resolve(record.path` in an image context). Each has a planted control.
- **G3:** `MacFigureFixtureDump` is opt-in on `MAUGHAM_MAC_FIGURE_FIXTURE_DIR` (`TEST_RUNNER_` prefix through `xcodebuild`), skipped otherwise. Its header says how to run it, as `PhoneClaimFixtureDump`'s does. In a `TestTemp` project, through the real Mac writers (`ProjectStore`/`DocumentStore+Figures`, `FigureDocument`, `FigureDocument+Annotations`, `TranslationWritePipeline.performCells`), it makes:
  - a table figure with values and a formula;
  - a cell note (a suggestion on a text cell);
  - a cell translation;
  - an image figure.
  It then writes every file the phone reads (the manifest, each op-log segment, the registry records, the translation file, the picture) into one JSON object of relative path → contents (base64 for the picture).
- `MacFigureRoundTripTests` holds that JSON as a literal, regenerated by the dump and never hand-edited. It lays the files into `TestTemp.root` and reads them through:
  - `PhoneFigureBook.load` (the cards' values, the formula computed, the note's dot);
  - `AnnotationLoading.loadJudged` with `AnnotationLoading.allAnnotations` (the note open, anchored live);
  - Core's `FigureUse.coverage` (the translation fresh);
  - `PhoneFigureBook.imageURL` (the picture in `figures/`, by G4's rule).
  Its doc comment says the bytes were written by the Mac, as `PhoneClaimRoundTripTests` says the reverse.

Steps:
- [ ] Red tests:
  1. **G4 (Core):** `FigureImageFile.url` for a plain name, a climbing name and no image.
  2. **G4 (phone):** an image figure whose registry `path` names `research/elsewhere.png` while its op log names `map.png`. `imageURL` answers `figures/map.png`.
  3. **G4 (Mac):** the same figure's subject shows `figures/map.png`.
  4. The census and its planted controls.
  5. **G3:** run the dump once, commit the literal, then run `MacFigureRoundTripTests`. Show it red against a deliberately wrong expectation before it goes green.
  Run the disable experiments on 2 (restore the record path) and 4.
- [ ] Implement.
- [ ] `./scripts/test.sh core`, `./scripts/test.sh phone`, then the fast gate. Quote all three. Commit.

### Task 9: Release notes, docs sweep, issue ledger, full gate — sonnet

**Files:**
- Modify: `docs/release-notes/v0.49.3.md` (unreleased; these fixes ship in it)
- Create: `docs/release-notes/phone/v0.17.1.md` (from `docs/release-notes/phone/_template.md`; the voice of `v0.17.0.md`)
- Modify: any guide page or AREA.md that describes the behaviours above (`grep -rn "source data changed\|Compare\|cells deleted\|Refresh" Maugham/Resources/Guide* Maugham/*/AREA.md | head`, and the guide's figures pages)

- [ ] **0.49.3 notes, one plain line per fix a writer can notice:**
  - S1: a suggestion accepted again after a sync never changes a second word;
  - S2 and S3 as one line about suggestions after a rewind or a figure restore;
  - G1: "A table whose Research source changed can be refreshed from it, or you can keep the copy you have";
  - G2: typing in a table is never lost when it can't be saved;
  - G5: undoing a deleted row brings back what your other devices typed into it;
  - G6 and G9 as one line about a table suggestion's status and where it points;
  - G7.
  - G3, G4 and G8 are not writer-visible and get no line.
- [ ] **The phone release owes these lines** (S1, S4, G4, G6, G9 change the phone: the shared accept guard, the fresh paragraph, an image figure's picture, a table suggestion's status and anchor). Write them in `docs/release-notes/phone/v0.17.1.md`, unreleased.
  - Also carry step 2's phone line (Task 1e; the phone has no code change, but it derives through Core): a phone on this build follows the new rule, that a paragraph leaves only when someone deletes it having seen its words. An older phone ignores the deletion records and, in the rare cases step 2 fixes (two Macs that both changed paragraphs while apart, typing in a paragraph the other Mac deleted, a chapter opened from a copy before its history arrived), shows the previous result until it is updated. Nothing it writes is wrong.
  - Replace 0.49.3's `_Mac only: the phone app is unchanged._` with a line saying the phone has its own fixes in MaughamPhone 0.17.1 and the two need not be updated together. No schema changes (D2).
- [ ] Sweep sibling docs for now-false claims (CLAUDE.md default workflow item 10), including `Maugham/OpLog/AREA.md`'s Figures bullets and the spec's F3 line (word ceiling).
- [ ] `./scripts/test.sh full`, `./scripts/test.sh core` and `./scripts/test.sh phone`; quote all three summaries. Commit.
