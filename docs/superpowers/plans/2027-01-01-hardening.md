# Hardening 2027-01-01 Implementation Plan

> **For agentic workers:** four groups, built in parallel, each in its own worktree. One commit per finding or per small cluster of findings in one file.

**Goal:** close #175, #176, #177 and two items of #150 (Tidy All Filenames in a collection; a note added to a group whose folder is mid-move). Approved by Denver in comms message 4481. Nothing is merged without his go-ahead.

**Spec:** the issues (`gh issue view 175`, `176`, `177`, `150 --comments`), read through the decisions below, which win where they disagree. The issues' line numbers are of `740c55539`.

**Every finding was found by reading code, none was reproduced.** Verify the path first. A finding that turns out unreachable is dropped with the reason and, where cheap, a pin on the fact that makes it so; it is never "fixed" on faith. In particular the op-log append path never suspends (`OpLogAppendNeverSuspendsTests`).

**Threat model (RULING-79):** one writer moving between devices with iCloud lag, collaborators rare. Words are never lost silently. No rules for simultaneous-editing niceties, three-device orderings or clock skew.

## Groups

| Group | Findings | Main files |
|---|---|---|
| A | #177 U1–U6 | `OpLog/`, Core `SuggestionSplice+Revert`, `MaughamPhone/Annotations` |
| B | #175 I1–I8 | `Import/`, `ProjectStore+Structure` (landing), `DocumentStore` (load door), `Publish/WebLink` |
| C | #176 S1–S8 | `Compiler/Scribe*`, `InboxStore`, `NotebookPlacing`, `NotePictures` |
| D | #150, the two items | `ProjectStore+Structure` (tidy), `ProjectStore+Research*`, `ProjectWindow` (the alert) |

## Decisions

- **U1:** settle first, then ask the guard: nothing suspends between the guard and the derive. Both the History restore's and the checkpoint revert's ⌘Z. A decline keeps the sentence it has today. If the flush itself throws, the undo declines and the writer is told.
- **U2, U3:** one Core answer, typed, mapped to the one sentence on both apps. The phone uses the Mac's existing wording; no new sentence if one exists.
- **U5:** deterministic in Core. Both apps must agree for the same log.
- **U6:** no behaviour change. Prove equivalence on the existing tests, and measure before and after with the same many-paragraph return; if the gain is not measurable, drop it and say so.
- **I1:** only figures whose `piece` is the failed item's id go. `piece == nil` never qualifies.
- **I2:** the size is asked before the read, never after. Caps line up with those the other readers have. A file passed over is told in the sheet, like every other passed-over file. The total held for one import is bounded too, if the existing zip cap gives a natural figure; otherwise say what stays unbounded.
- **I3:** the piece is withdrawn from every load door until its landing returns, on success and on every failure path, by the one load door (tripwire 59), not by a check in a view. A row clicked meanwhile behaves as a piece withdrawn for promotion does, and opens by itself afterwards if it is still selected.
- **I5:** the typed character is kept, if a manuscript paragraph holding it round-trips through load, render and publish. Otherwise the change is told as a loss.
- **I7:** the door is asked again before each manuscript row. A refusal stops the rest with one sentence, and says what landed.
- **S1:** page identity is the page id. The notebook is asked again before each page, and again at the landing, for the page's present title, number and order. A renamed page lands under its present title. A page that has gone is skipped, nothing is written for it, and the summary does not count it as read. Nothing is refused to the writer because a run is going.
- **S2:** a retry never copies a page twice, and a page promoted meanwhile does not fail the others.
- **#150 tidy:** in a project that holds pieces the verb renumbers the pieces' own folders through the mover that reordering already uses, or, if that is not a small change, is disabled there. Either way, in every kind of project, an error is shown to the writer.
- **#150 mid-move:** nothing is created in a research group, or a piece's research folder, that a move or rename holds (or whose ancestor it holds): the create is refused and told, by one shared helper that covers every creator (New Note, `add_note`, tables, files, inbox promotion, notebooks, import). Reuse the sentence an item held by a move already gets. Independently, a move's or rename's manifest rewrite must not drop a row added to the live manifest while it awaited.

**New writer-facing sentences** are kept few, in the writer's words, and listed in the report. Denver approves them before merge.

## Rules for every group

- Before editing a path, read its area guide (CLAUDE.md, "Per-area pointers"). Before changing behaviour in a module with a claims file under `register/reconciliation/`, read its claims and filings, and close the loop in the same branch.
- Failing test first, seen failing for the stated reason. Every negative assertion gets the disable experiment: remove the guard, watch the test fail, restore it, quote the output.
- Gates run in the FOREGROUND, one command, 600000 ms timeout: `./scripts/test.sh only <Class> …` while iterating, `./scripts/test.sh` before reporting. Never a bare `swift test` or `xcodebuild`, never `run_in_background`, never end a turn with a gate running. The gate lock is machine-wide and four groups share it: keep runs narrow.
- `./gen.sh` in a fresh worktree and after adding a file. A Core change also needs `./scripts/test.sh core`; a phone-visible change also needs `./scripts/test.sh phone`.
- A census you trip is edited with its reason, never loosened. `AREA.md` and CLAUDE.md have word ceilings (`DocBudgetTests`).
- No test presses a mounted control and waits (tripwire 33), and none depends on wall-clock time.
- Commit on your own branch. Never push, merge, tag, or touch another worktree.

## Afterwards

Merge the groups onto this branch, run the full, core and phone gates, one whole-branch review, one fix wave, then report to Denver. The review looks first at the seams: B's withdrawal against D's tidy (both in `ProjectStore+Structure`), D's create refusal against C's inbox filing and B's import landing, and B's landing against a quit.
