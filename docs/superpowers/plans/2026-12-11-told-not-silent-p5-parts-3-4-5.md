# Told, not silent — Parts 3, 4 and 5 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Finish the milestone: a chapter whose history hasn't arrived opens locked instead of quietly minting a second copy (Part 3, RULING-71); a chapter that does exist twice is matched by its words only and says so where it cannot match (Part 4, RULING-72); and a per-Mac net records any paragraph that leaves an open page unexplained (Part 5, RULING-69).

**Architecture:** One plan, one branch (`claude/told-not-silent-p5`, from `d1a29e42`), one whole-branch review, one paired release (Mac 0.51.0, phone 0.19.0, schema 12). Core decides (permit, re-mint matching, notes); the Mac draws and answers; the phone shows and answers what changes no text. Denver asked for this as one unit (2026-12-11): do not split it.

**Tech Stack:** Swift, SwiftUI/AppKit, `Packages/MaughamCore`, XCTest. Gates: `./scripts/test.sh core | (fast) | full | phone`.

**Spec:** `docs/superpowers/specs/2026-12-04-told-not-silent-design.md` (Parts 3, 4, 5; "Decided by Denver" sections). Rulings: `register/` RULING-69, -71, -72, -13, -67, -68.

## Global Constraints

- Hard invariants and tripwires in `CLAUDE.md` bind every task. Read the area guide for each path before editing it.
- Writer-facing words are plain, and exact where this plan quotes them. Never write "two Macs"; say "devices" (decided 2026-12-09).
- No prose counts in comments or docs. No `git add -A`. Commits end with `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.
- **Gates run in the foreground, never backgrounded**, and are watched to the end. After adding a file: `./gen.sh`.
- A MaughamCore change is tested by `core`, the Mac scheme and `phone`.
- Every new behaviour test states its disable experiment in the report (it failed against the unfixed code, with the message).
- The property suite (`ToldNotSilentPropertyTests`) stays within 24 s; report its measured time whenever a task touches it.
- A census that goes red is updated honestly, with the reason; never weakened.
- Nothing here changes how an existing log derives, except where a task says so by rule number (Task 3).

## Rulings made for this plan (the controller's, for Denver to confirm at the end)

- **R-A. Schema 12, paired release.** Task 3 changes which paragraphs a new re-mint aliases. A build without it would alias a copy that this build leaves standing, and this build's "Remove This One" would then remove the *original* there. So older builds must be kept out: `currentSchemaVersion` 12, raised at open as 11 was. Cost if wrong: one more forced update of every device.
- **R-B. The new matching applies only to re-mints written under order rule 4.** A re-mint already in a log keeps the matching it was derived with, so no existing book's page changes on upgrade. Cost if wrong: old leftover duplicates stay un-noted.
- **R-C. "The same words" means any visible text the original ever had**, as today, not only its current text. Cost if wrong: a stale copy of an edited paragraph is aliased (shown once, the newer words) rather than noted.
- **R-D. Edit Anyway is offered only where the starter is the one thing in the way** (the permit allows the opening and no one in the book is narrowed). A narrowed book keeps today's waiting state with no button (Option A, P3c). Cost if wrong: a narrowed writer has no way out but selecting again after the history lands, as today.
- **R-E. No polling for a missed arrival.** The waiting chapter retries on any history file change for it (as today) and when selected again. Cost if wrong: a rare stuck lock until re-selection.
- **R-F. The net watches merges into an open chapter, not loads.** At load the only "before" is the `.md`, which other devices also write, so it cannot say what this Mac last showed. Cost if wrong: a fault at load goes uncaught by the net.
- **R-G. A "may appear twice" note is raised only for a paragraph the re-mint itself copied from the `.md`** and could not match; a paragraph typed afterwards is new writing and gets none.

## Review Focus

1. A chapter started on this writer's other Mac whose history is slow: locked with its text, unlocks alone when the history lands, and nothing was minted meanwhile (also over MCP and the rename sweep).
2. Edit Anyway, then the history arrives while typing is unsaved: every typed word is on the page, in place, and unmatched copies carry a note.
3. Twins (identical paragraphs) on both sides, in equal and unequal numbers.
4. Remove This One never removes the original, on any device at schema 12.
5. The net never fires in the generated histories, and does fire on a planted fault.

---

### Task 1: The starter is asked in every book that has a register (Core)

**Files:** `Packages/MaughamCore/Sources/MaughamCore/LocalWritePermitBuilder.swift` (the early return ~77-84), `LocalWritePermit.swift` (`startedHere`, `mayMintOpening` ~180), `OpLogStore.swift` (`localWritePermit` doors ~208, ~238); tests `LocalWritePermitTests.swift`, `PermitLoadTests.swift`.

**Interfaces — Produces:**
- `LocalWritePermit.startedHere: Bool?` is now decided whenever `table != nil` (a register exists), narrowed or not, by the same classification the narrowed branch uses (`TrustTable.starterStanding`, `starter(ofPieceStartedBy:)`): this device → `true`; another device, somebody else, or unplaceable → `false`; no starter recorded, or starter revoked/retired → `nil`. `table == nil` → `nil` (today's rule).
- `LocalWritePermit.waitsOnlyForItsStarter: Bool` — true when `startedHere == false`, `allows(.op(.bootstrap)) == .yes`, and nobody in the book is narrowed (R-D). The Mac offers Edit Anyway on this alone.
- `LocalWritePermit.mintingAnyway() -> LocalWritePermit` — the same permit with the starter question dropped (`startedHere` nil). Only valid, and only called, where `waitsOnlyForItsStarter`.
- `PieceStarter` reaches the Mac for the sentence: expose what Task 2 needs to tell "your other device" from "somebody else" from "can't be placed" (extend the existing `Document.starterLabel…` inputs or add a small public enum on the permit; one answer, no second classifier).

- [ ] Failing tests first: un-narrowed book with a register — starter this device mints; starter this writer's other admitted device waits; unknown id waits; revoked and retired mint; no starter mints; no register mints. `waitsOnlyForItsStarter` true in the un-narrowed waits and false in a narrowed one. `mintingAnyway()` mints.
- [ ] Re-decide `PermitLoadTests.test_anUnNarrowedBookReadsNoExtraManifest`: the contract is now "a chapter that already has a history costs no extra manifest read in an un-narrowed book". The starter is read only when the opening is in question. Keep the typing path's cost unchanged and say how in the report.
- [ ] Implement; fix the stale doc comment on `startedHere`.
- [ ] `./scripts/test.sh core`, then fast loop, then `phone`. Commit.

### Task 2: A waiting chapter shows its text, locked, with Edit Anyway (Mac)

**Files:** `Maugham/OpLog/Document+Waiting.swift`, `Document+Load.swift` (~429 stored bytes, ~505 throw), `Maugham/Views/EditorHost.swift` (`LoadOutcome` ~147, catch ~1766, `recoveryOrPlaceholder` ~553, retry ~500), `Maugham/Stores/DocumentStore+Posture.swift` or a neighbour (the override set), `TripwireGrepTests+EditorHost.swift:25`; tests `MaughamTests/OpLog/DocumentWaitingTests.swift`, `AdmissionPermitTests.swift`, a new pure test for the view's decisions.

**Interfaces — Consumes** Task 1. **Produces:**
- `DocumentLoadError.waitingForPiece` carries what the pane needs: the preview text (the `.md` bytes already read at the load's one sanctioned site, rendered to plain paragraphs — no second read, the `adr-0018-ok` comment extended to say "and the waiting preview"), who it waits for, and `mayEditAnyway: Bool`.
- `EditorHost.LoadOutcome.waitingForPiece` gains the preview and the flag. Still the one load-outcome slot (tripwire 6); update the census reason string. The preview is drawn read-only and non-editable under the sentence; nothing in it can be selected into an annotation or sent to Claude.
- Sentences (exact): starter is this writer's other device → **"This chapter's history hasn't arrived from your other device yet."**; somebody else, with label X → **"This chapter's history hasn't arrived from X yet."**; can't be placed → **"This chapter's history hasn't arrived yet."** ("chapter" is the project's piece noun, via `PieceNoun`). A narrowed book keeps its existing sentences.
- Button **"Edit Anyway"**, shown only when `mayEditAnyway`. It records the docId in a per-window, per-session set on the store (the shape of `PostureBook.overridden`), and reloads; the load passes `mintingAnyway()`. Once minted the log exists and the set is never asked again.
- `DocumentStore.loadManuscript` gains the override as a parameter with a default of none; no caller but the editor passes it.

- [ ] Failing tests first: the load of an un-narrowed registered book's chapter started on another device throws waiting with the text and `mayEditAnyway == true`, and writes nothing (no op-log file, `.md` untouched); with the override it mints; when the history file appears the editor's retry loads it and no bootstrap of this device exists in the log. The narrowed cases in `DocumentWaitingTests` are unchanged (same sentences, `mayEditAnyway == false`).
- [ ] Pin the bystanders in an un-narrowed registered book: MCP annotation tools answer `waiting_for_piece` (re-decide `DocumentWaitingTests.test_anAssistantLoadBootstrapsIntoTheAuthorsFile` for a foreign starter; keep it for no starter); the rename sweep lists the chapter in `linksLeftIn` and mints nothing; Replace refuses. `renderRestoredPiece` and `mintOpenings` are unaffected — assert one each.
- [ ] Implement. `ProjectWindow.body` is not touched; if it is, run a local Release build.
- [ ] Fast loop, `full`. Commit.

### Task 3: A re-mint under rule 4 is matched by its words alone; schema 12 (Core + the gate)

**Files:** `Packages/MaughamCore/Sources/MaughamCore/ReMintPlan.swift`, `ParagraphMembership.swift`, `Op.swift` (`currentOrderRule`), `ProjectManifest.swift` (`currentSchemaVersion`, the told/gate numbers), `Maugham/Stores/DocumentStore.swift` (`raiseTheToldGate`), `MaughamPhone` gate reads; tests `ReMintAliasTests.swift`, `ReMintFuzzTests.swift`, `ToldSchemaGateTests.swift`, `PhoneToldAcceptTests`.

**Interfaces — Produces:**
- `Op.currentOrderRule = 4`; a named constant for the rule that brings words-only matching (e.g. `Op.wordsOnlyReMintRule = 4`). Everything that asked "is this a told-rule line" keeps asking `>= toldOrderRule` (3).
- `ReMintPlan`: a re-mint whose bootstrap carries rule ≥ 4 is aligned by `alignByWords`: a copy paragraph pairs with an original only when the copy's text is one of the texts that original ever showed (R-C); for a text held by several, they pair in order only when the copy side and the original side hold the same number, otherwise all of them stay unmatched. No pairing by position, neighbourhood or gap. A re-mint under an older rule runs today's `align` untouched (R-B).
- `ProjectManifest.currentSchemaVersion = 12`; the open raises to the current number (generalise `raiseTheToldGate` / `keepTheLiveStoreAtTheToldNumber` to it; `toldSchemaVersion` stays 11 as the number the told rule needs). The phone keeps writing under the told rule in a book at ≥ 11 and lists a book at ≤ 12.

- [ ] Failing tests first (Core): unique texts alias regardless of order; equal twins pair in order; unequal twins all stay unmatched; a copy whose words no original ever had stays unmatched; a paragraph with unflushed text is never aliased by position; an old-rule re-mint in the same log still derives exactly as before (pin with an existing `ReMintAliasTests` fixture, unchanged).
- [ ] Add twins to `ReMintFuzzTests` generation; both invariants hold.
- [ ] Gate tests: a book at 11 is raised to 12 at open; a build at 11 would refuse 12 (the existing `decodeGuardingSchema` test with the new number); the M1 compare-and-swap tests still pass.
- [ ] Update `TripwireGrepTests.countedLists` / schema call-site censuses honestly.
- [ ] `core`, fast loop, `full`, `phone`. Commit.

### Task 4: "This paragraph may appear twice" — the note (Core, Mac, MCP)

**Files:** Core `MaughamNotes.swift`, `Deriver.swift` (`DerivedState`), `ParagraphMembership.swift` (`foldReMint` ~521, `result` ~558); Mac `Maugham/OpLog/Document+MaughamNotes.swift`, `Document.swift` (`UndoDecline`), `Maugham/Views/Resolve/MaughamNoteRow.swift`, `ResolveNoteVerbs.swift`, `ResolvePane.swift`, `Maugham/Views/MaughamNoteLine.swift`, `HistoryRow.swift`, `Maugham/MCP/Tools/AnnotationReadTools.swift`; tests beside each.

**Interfaces — Produces:**
- `DerivedState.unmatchedCopies: [UnmatchedCopy]` (`paragraphId`, `reMintOpId`), for rule-4 re-mints only, only for paragraphs the re-mint's own bootstrap carried (R-G), only while the paragraph is still a member.
- `MaughamNote.Kind.possibleDuplicate`. Its id: `MaughamNotes.id` over docId, the copy's paragraph id and the re-mint's opId (a second static, same `mn-` prefix). Its text is the copy paragraph's standing words. It leaves the list when the paragraph leaves the page. `MaughamNotes.derive` no longer returns early on an empty `replaced`. Make the kind explicit at every reader: replace direct field reads with a `switch note.kind` (or kind-specific payload enum) so a third kind cannot be missed by the compiler.
- Row (exact): body **"This paragraph may appear twice."** with the paragraph's words; buttons **"Keep Both"** and **"Remove This One"**; settled row offers **"Reopen"**.
  - Keep Both: `.annotationStet` naming the note, response **"Kept both."**
  - Remove This One: the ordinary delete (`Document.deleteParagraph` then flush → a witnessed removal through `Document.removals`, the one door). Asks posture first (tripwire 52). ⌘Z restores the paragraph. Refused, in the row's existing refusal style, if the paragraph changed during the press (reuse `paragraphChangedDuringThePress`).
- Undo/redo sentences and `MaughamNoteRedo` / `UndoDecline` / `redoDecline` / `maughamNoteRefusal` cases for the two verbs, in the existing wording family.
- History labels: **"Kept both paragraphs"**; the removal is an ordinary delete line.
- Quiet line: only duplicates → **"A paragraph here may appear twice."** / **"Paragraphs here may appear twice."**; only replaced versions → today's sentences; both kinds → **"Maugham has notes on this chapter."** Each with **Show**.
- MCP: `MaughamNoteWire` gains `kind: "possible_duplicate"` with `text` and `paragraph_id`; description and schema enum updated; write tools still refuse an `mn-` id.

- [ ] Failing tests first: Core derives the note for an unmatched copied paragraph and none for a paragraph typed after the re-mint, none for an old-rule re-mint; Keep Both settles it on every device from the line alone; Remove This One removes that paragraph and never its twin original (two-device rig, both sides at the new rule); the note is gone after removal; ⌘Z brings paragraph and note back; quiet-line sentence by kind mix; MCP shape.
- [ ] Implement. Run the `MaughamNoteMemo` shortcut tests: a re-mint log still re-derives when it must.
- [ ] `core`, fast loop, `full`, `phone`. Commit.

### Task 5: Unsaved typing keeps its place; notes follow their paragraph (Mac merge)

**Files:** `Maugham/OpLog/Document+ExternalChange.swift` (`handleExternalLogChange` ~221-298, `rebasedOrder` ~451), `Document.swift` (`adoptTheLogIfSettled` ~603), `Document+Annotations.swift` (`sweepOrphanedAnnotations`), `Packages/MaughamCore` annotation derivation if the alias read belongs there; tests `ToldNotSilentPropertyTests.swift`, `ParagraphOrderTests.swift`, an annotations test.

**Contract:**
- When history arrives over a re-mint with typing still unsaved, the unsaved paragraph is read through the *newly derived* aliases before the order is rebased: matched to an original, it takes that original's place and its unsaved words go there; matched to nothing, it stays where the copy had it. Never the top of the chapter by default.
- An open note anchored on a copy id that now aliases to an original is not archived by the merge's sweep: it is read on the original (RULING-13), and marked stale by the existing rule where the words under it differ. A note on a copy that stays unmatched stays on it.

- [ ] Flip the pins: `test_editAnywayAhead_nothingLeavesThePage`, `…_aMovedAheadParagraphStandsTwice`, `…_anAdjacentSwapOfTwoAheadParagraphs`, `…_aLateOpenWithAMoveAndAnAdd` stop being expected failures and pass; delete `assertOnlyMisplaced`'s `page.first == moved` line with them; `notedTexts` reads the new note kind. The I4 pin (`…_aReplacedVersionWhoseParagraphTheOtherMacRemoves`) stays expected.
- [ ] The generator's edit-anyway shapes mint under rule 4 and include twins; report hit counts and the suite's time.
- [ ] Failing test first for the notes: a comment on a re-minted paragraph survives the history's arrival on the original; one on an unmatched copy stays.
- [ ] Fast loop, `full`. Commit.

### Task 6: The phone shows the new note

**Files:** `MaughamPhone/Annotations/MaughamNotePresentation.swift`, `MaughamNoteDetailView.swift`, `ChapterAnnotationsView.swift`, `AnnotationWriter.swift`; tests `PhoneMaughamNotesTests`.

**Contract:** a `possibleDuplicate` note lists in **From Maugham** as **"May appear twice"**, its screen shows the paragraph's words, **Keep Both** writes the same stet the Mac does, a settled one offers **Reopen**, and an open one says **"To remove this one, open this on a Mac."** (decision 4). Counts include it. The presentation switches on the kind.

- [ ] Failing tests first, implement, `./scripts/test.sh phone`. Commit.

### Task 7: The safety net (Core surface, Mac detector and store)

**Files:** Core `Deriver.swift` (`absences` made a public, narrow surface), new `Maugham/Stores/UnexplainedLossStore.swift` (the `ReadThroughStore` pattern: `.maugham/unexplained.<deviceSlug>.json`, `// local-path:` comment, `DeviceSlug` in the filename only, atomic writes, unreadable reads as empty and is logged), `Maugham/Stores/DocumentStore.swift` (`reReadAfterExternalChange` ~1827), `Document.swift` (`adoptTheLogIfSettled`), `ProjectSession.swift`; new pure `UnexplainedLoss` judge + tests.

**Interfaces — Produces:**
- `UnexplainedLoss.judge(before:after:arrived:notes:absences:) -> [Lost]` — pure. `before`/`after` are the open page (ordered id + text). A before-paragraph with non-empty words is **explained** when any holds: its words stand on the after-page under any id; a Maugham note of either kind holds those words; an arrived line removes that paragraph with a witness (through aliases); an arrived line changes that paragraph with `prior` equal to those words (the other writer had them on screen); Core reports it departed (RULING-67) or out of play. Otherwise it is `Lost(docId, paragraphId, text, afterParagraphId?, at)`.
- The detector runs at each merge into an open document (the store's re-read wrapper, and the adoption that follows a merge's burst), records each `Lost` in the store, and logs a fault naming ids only, never words.
- `UnexplainedLossStore`: `entries(for docId:)`, `record(_:)`, `remove(id:)`; held on `ProjectSession`.

- [ ] Failing tests first: the judge, one test per explanation and one for none; a planted fault through a real `Document` (a test seam that drops a paragraph from the merged state) is recorded; the whole property suite records nothing (assert the store is empty at the end of every generated history).
- [ ] Implement; fast loop, `core`, `full`. Commit.

### Task 8: The net's row — Show, Restore, Dismiss

**Files:** `Maugham/Views/Resolve/` (`ResolveItem.swift`, `ResolveGrouping.swift`, `ResolveListDecisions.swift`, a new row file), `ResolveNoteVerbs.swift`, the binder dot / presence where From Maugham counts; tests beside each.

**Contract:** each recorded loss shows in **From Maugham**, above the worked-out notes: **"This paragraph left the page and Maugham can't say why."** with its words. **Show** goes to where it was (the recorded neighbour; the chapter's top if that is gone too). **Restore** puts the words back as a new paragraph after that neighbour (the end if it is gone), through the ordinary insert, posture asked first, ⌘Z-able, and removes the entry. **Dismiss** removes the entry. It is this Mac's only: not on the phone, not over MCP, and the guide says so. Every new data type has its surface (workflow rule 8): this row is it.

- [ ] Failing tests first (pure decisions + one model-level restore), implement, fast loop, `full`. Commit.

### Task 9: The words — register, design, guide, release notes

- [ ] Register: RULING-69, -71, -72 marked built with their tests; claims M9-OL-029 and M9-OL-031 rewritten for rule 4 (old-rule re-mints named as unchanged); new claims for the waiting preview, the duplicate note and the net; the area rule "nothing here refuses to open a manuscript" amended by RULING-71 in `Maugham/OpLog/AREA.md`; ADR 0019 addendum #3 marked superseded for rule-4 re-mints.
- [ ] Design doc: "Built 2026-12-11 (plan 5)" with what the writer sees, R-A…R-G as calls for Denver to confirm, and what is still left (Use The Other on the phone; the phone's message for a too-new book).
- [ ] Guide (`docs/guide/`): the locked chapter and Edit Anyway; "may appear twice"; the net's row. Describe only what ships.
- [ ] `docs/release-notes/v0.51.0.md` and `docs/release-notes/phone/v0.19.0.md`, leading with "Update every Mac and the iPhone together" (schema 12).
- [ ] `./scripts/test.sh full` (docs are censused). Commit.

## After the plan

Whole-branch review (most capable model, given the ledger and the seams: Task 1×2 permit/override, Task 3×4×5 alias/note/merge, Task 7's hooks) → one fix wave → gates (`core`, `full`, `phone`, property time) → local Release build → Denver's word to merge, push, tag `v0.51.0` and `phone-v0.19.0` by name.
