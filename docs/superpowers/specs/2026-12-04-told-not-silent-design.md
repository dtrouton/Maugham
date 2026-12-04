# Told, not silent: sync that never quietly takes words off the page

Status: every decision in it is Denver's, taken one at a time on 2026-12-04; the document as a whole awaits his read. Only Part 6 (the test) is built. It implements RULING-69 to RULING-73 (ruled 2026-12-04) and replaces the re-mint reconciling on `claude/hardening-2026-11-30c`. Background: `docs/superpowers/notes/2026-12-04-batch3-paragraph-order-handoff.md`.

## Why

Batch 3 went in circles for two reasons underneath the bugs.

- **The history records what a device wrote, not what it had seen.** So each fix had to infer intent, mostly by comparing text. Step 2's witnessed deletion was the first place the log said "this is what I saw", and it is the part that held.
- **Paragraph ids live only in the history, which syncs apart from the `.md`.** A Mac that has the `.md` and not the history mints fresh ids (a re-mint). Putting the two id sets back together needs text matching, which can't be decided for identical paragraphs. `ReMintPlan` grew six phases and still has an open word-loss risk (N1).

There was also no agreed bar for "loss". Every constructible way for words to leave the page was treated as top severity, whatever its reach.

## Goal

- Nothing the writer wrote leaves the page through sync, merge, load or recovery without a note that shows it and a one-step way back (RULING-69).
- Maugham stops guessing which paragraph is which, except where the words are identical (RULING-72).
- The copied-chapter state is prevented in the ordinary case, not repaired (RULING-71).

## Non-goals

- Merging two edits inside one paragraph (RULING-70 keeps this for later).
- Merging two Macs' rearrangements (step 2's approach B, still rejected).
- Suggestions' "accepted means two things" (the 2026-12-01 analysis, option 2). It can use the same note mechanism later; it is not in this design.
- Batch 3 Tasks 2 to 9 (#153 S2/S3, #157).

## What is kept from the branch

- Task 1 (the accept guard), Task 1b (the repair removed), Task 1c.
- Step 1 (a Mac writes an order only when it changed it).
- Step 2's membership: explicit `removed` with witness, `created`, `restored`, the order line only arranging, and the one removal door with its census. RULING-67 and RULING-68 stand.

## What changes

### Part 1. Maugham's notes (RULING-73)

A note from Maugham on a paragraph, in To resolve, on every device.

- **Worked out, not written.** `AnnotationDeriver` (Core, so the phone gets it: tripwire 19) produces these notes from the history each time it derives. No sync, merge or load writes one.
- **A stable id.** Each note's id is computed from the lines that cause it (for a replaced edit: the document, the paragraph, the replaced change and the replacing change). Every device computes the same id.
- **Only the answer is written.** The writer's answer is an existing line kind, `annotationStet` ("read, considered, the words stand"), naming that id, signed by the author key. A note with an answer is settled on every device. No new line kind, so the answer alone forces no schema change.
  - Verified by reading every reader on Mac and phone (2026-12-04): each reaches such a line through a note it already holds, or ignores it. Nothing traps.
  - On a build that doesn't know these notes, the answer shows in History as "Note stetted" with no paragraph. The line carries a short sentence in `userResponse` so that row reads sensibly.
  - Never `claudeAccept`, `claudeAcceptRevert` or `claudeReject` for an answer: a rewind reads the first two by raw id and could write lines for a note that isn't there, and the third counts as manuscript text.
  - An answer the assistant's key signs is set aside in every rooted book, so Claude can read these notes and cannot answer them. That matches "the writer's answer".
  - Undo of an answer is the ordinary `annotationReopen` on the same id.
- **The new reader.** No existing code looks an answer up by a worked-out id. The deriver gains one pass that does.
- **Its own answers.** Never the suggestion Accept. The answers are listed per note kind below.
- **Its own group.** To resolve shows Maugham's notes apart from editorial ones, with a count.
- **Claude can read them** through the existing annotation list. MCP still never writes manuscript text.

### Part 2. Two edits to one paragraph (RULING-70)

- **Detection.** In the fold, a change to a paragraph whose recorded `prior` is not the paragraph's visible text at that point was made without seeing the change before it. Compare visible text, as step 2's coverage does, so an anchor splice or a re-statement of the same words is not a conflict.
- **Result.** The later change stands (as today). A note is worked out: "A later edit replaced this version", showing the replaced text.
- **Answers.** Keep This (settles the note). Use The Other (writes the replaced text as an ordinary new change, then settles).
- **One fix this needs.** `PendingBuffer` rewrites a pending change's `prior` to the merged text when a sync lands under the writer's typing (`PendingBuffer.swift:107-113`). That erases the evidence. A pending change in a paragraph the sync changed keeps the `prior` the writer actually typed over.
- **Lines with no `prior`.** Restores, reverts and rebases write `prior` nil (step 2's Task 2 check). They are the writer's explicit acts or housekeeping and raise no note.
- **`prior` is what the writing device held.** Read at every production writer (2026-12-04): typing, delete, restore and rewind, accept and its revert, the task splice and the phone's accept all record the paragraph's text on that device as `prior`. The two exceptions are the rewrite named below and a mint's first burst.
- **A change that takes the paragraph out raises no note.** A delete writes an empty text beside a witnessed removal; RULING-68 already says what happens when it had not seen the latest words (the paragraph comes back).
- **A paragraph's first change raises no note.** A mint can carry a non-nil `prior` (several keystrokes folded into one burst); with no earlier text for that id there is nothing to have replaced.
- **A note lapses when someone builds on the replaced version.** If a later change to the paragraph starts from the replaced text (its `prior` equals it), the writer of that change had the replaced version in front of them. Example: the laptop's version is replaced by the desktop's, then the laptop, still unsynced, keeps typing from its own. The first note would point at an ancestor of what is on the page.
- **A version typed on top of the other stands, and raises no note (RULING-70, amended).** "Later" is the order the edits were saved to history, not the order they were written. If one change starts from exactly the other's result (its `prior` equals the other's `next`), its writer had the other version in front of them. It stands whichever was saved later, and there is nothing to tell. Example: the laptop adds a sentence that has not reached its history; the page reaches the desktop first, the writer chooses Edit Anyway and adds to it, and the desktop saves before the laptop does. The desktop's version, with both additions, stands. The test is exact: if the laptop typed on before saving, neither version holds the other, and the later one stands with a note. This also covers a Mac whose clock runs ahead.
- **A paste that takes another paragraph's identity (found by the page oracle).** A pasted paragraph that looks like one further down can take that paragraph's id, and the untouched original gets a new one. Another Mac's unsynced edit to the original then lands on the paste. The detection above already sees this: that edit started from the original's words, not the paste's. So the edit stands where the paste was, the original is still on the page, and the paste waits in a note with Use The Other. That makes the loss told. Why the paste takes the id is a separate question for the plan to investigate; it stays pinned until answered.
- **No reaching back.** Notes are worked out only where the replacing change is a line written under this rule (a new `order_rule` value). Old collisions in a book's history raise nothing.
- **What this replaces today.** Unsaved typing currently always beats a synced edit, whatever the clocks say, and leaves no trace: that is the `PendingBuffer` rewrite below.

### Part 3. A chapter whose history hasn't arrived (RULING-71)

- **When.** The load finds no history for a chapter, the `.md` is not empty, and the chapter records a starter (`StructureItem.startedBy`) that is not this device.
  - Every creation site records the starter, in any book. But the code that reads it returns early unless somebody in the book is narrowed (`LocalWritePermitBuilder.swift:77-84`), so today an ordinary book never waits: it re-mints. The starter question has to be asked in every book that has a register.
  - A book with no register at all has nothing to classify a starter against and keeps today's rule.
  - A starter this Mac can't place (an unsigned Mac, or a record that hasn't synced) locks too. Edit Anyway is the way out.
  - No starter recorded (a chapter from before starters were recorded, or one restored from Trash or promoted from such a chapter) opens as today.
- **What the writer sees.** The chapter's text, locked, with "This chapter's history hasn't arrived from your other Mac yet" and Edit Anyway. It unlocks by itself when the history lands (the load already retries when the chapter's ops change).
- **How.** No `Document` is built. The existing waiting outcome (`EditorHost.LoadOutcome.waitingForPiece`, the one load-outcome state, tripwire 6) gains the `.md`'s text to draw, read-only, under its sentence. So there are no throwaway paragraph ids, nothing to register, and none of the recovery door's machinery, which is built around unreadable files and refuses a chapter with no log.
  - This is the first place `.md` bytes are shown as text. It is a preview and never truth: one sanctioned read, named in the tripwire 20 census, and nothing may be selected into an annotation or sent to Claude from it.
  - Unlocking reuses the waiting state's retry, which already fires when history files for that chapter first appear. There is no polling fallback today; if the file presenter misses the arrival, the chapter unlocks when the writer next selects it. The plan decides whether to add one.
  - Find and Replace, the rename sweep and MCP already treat a waiting chapter as not loadable, and keep doing so.
- **Edit Anyway.** Mints, as today. If the history arrives later, Part 4 applies.
- **Still opens as today:** a chapter this Mac started (imports through Maugham included), a chapter with no starter recorded, a book with no register, and a starter the register shows revoked or retired.

### Part 4. A chapter that exists twice underneath (RULING-72)

- **Matching.** A copy's paragraph is the same as an original only when their visible words are identical. Twins (identical words on both sides) pair in order only when both sides hold the same number; otherwise they are left unmatched.
- **Never by position alone.** The unflushed-text phase goes (N1), and so do the neighbour-extension and gap phases.
- **Unmatched copies stay on the page** under their own id, placed by the copy's own order, and each gets a worked-out note: "This paragraph may appear twice." Answers: Keep Both, Remove This One (an ordinary witnessed removal).
- **Notes on a copy or an original** follow RULING-13: they move with the text and are marked stale where the match is uncertain.
- **Typing still unsaved when the history arrives keeps its place (found by the page oracle).** Today the merge looks for a paragraph to place the unsaved one after, finds none because the unsaved paragraph is still under its copy's id, and puts it at the top of the chapter. The unsaved paragraph takes the place of the original it was matched to; if it was matched to nothing, it stays where the copy had it.

### Part 5. The safety net (RULING-69)

Parts 2 to 4 cover the known shapes. The net is for the ones nobody has found.

- **At every merge and load that changes an open chapter**, compare the page before and after. A paragraph whose words left the page with no witnessed removal, no trust departure (RULING-67) and no worked-out note is recorded.
- **It is local to the Mac that saw it.** It cannot be worked out from the history, because it exists to catch faults in that working-out. It is kept under `.maugham/` on that Mac and shown in the same To resolve group, with Show and Restore.
- **It should never fire.** Each firing is a defect report as well as a rescue; it logs what it caught.

### Part 6. The test that comes first

Before any of Parts 1 to 5, a property test over generated multi-device histories. It drives real `Document`s on simulated Macs in the Mac test target, not a model of the writers in Core: the existing Core fuzz builds lines by hand, and a model can agree with itself while the real writers differ. Plan: `docs/superpowers/plans/2026-12-04-told-not-silent-p1-the-page-oracle.md`.

- **Acts generated:** typing, delete, join, split, reorder, rewind, restore, accept and revert, a sync landing mid-typing, a crash and recovery, Edit Anyway with late history, clock skew.
- **The invariant (RULING-69 in one line):** every version a writer typed is on the page, or was on the screen of the writer whose act replaced or removed it, or is shown by a worked-out note. It is judged from the screens, not from what the lines claim.
- **Second invariant:** every device with the same lines derives the same page and the same notes.

It is expected to fail on today's `main` (two edits to one paragraph). That failure is the first pin.

### What was built, and what it found (2026-12-04)

Built as test code only, in `MaughamTests/OpLog`: a rig of simulated Macs (`SyncRig`), the oracle that judges a settled page (`PageOracle`), and the generated histories (`ToldNotSilentPropertyTests`). The counts below are the header of that file, 20 histories per shape unless noted.

The rule the oracle judges: every version a writer typed is on the settled page, or was on the screen of the writer whose own act replaced or removed it, or is shown by a note. The book's opening paragraphs count as typed before the first act: one that leaves the page unseen is a loss too. A rewind that puts earlier words back takes that excuse away for those words.

| Shape | Words lost |
|---|---|
| typing apart | 0 |
| structure (add, delete, move, split, join) | 0 |
| crash with typing pending | 0 |
| rewind | 0 |
| accept (taking a suggestion) | 0 |
| Edit Anyway, the plain shape (the second Mac's typing saved or not) | 0, none shown twice |
| Edit Anyway with the page and the order ahead of the history (12 generated histories, plus scripted cases) | 2 where the second writer typed in an ahead paragraph, plus one scripted case; see the four findings below |
| two edits to one paragraph | 97 |
| typing under a sync | 77 |

In every shape, no opening paragraph left the page. That was checked after the review found the checker could not see it; every count above stayed the same.

**What the clean rows do not cover.**
- A restore from history, and undoing an accepted suggestion (revert), are not generated. Rewind is. The accept row is accepts only; adding a revert was not done.
- Clock skew is not covered (see below).
- Nothing arrives at a Mac while it is crashed. The crash shape reopens the Mac before any other Mac's changes reach it.
- An accept happens only straight after a sync, on a paragraph the accepting writer has the latest version of. An accept over text that changed since the suggestion is never made.

- **The two failing shapes are pinned** as strict expected failures. They are the two cases RULING-70 names. They flip to passing when Part 2 lands and its note shows the replaced version.
- **Edit Anyway with the page and order ahead of the history found four things, none of them proven to be N1.** N1 was the risk that pairing a copy's paragraphs with the original's by position alone goes wrong. The two scripted cases built to reach it each check the paragraph they are about, and there no copy was paired with the wrong original. So N1 itself is neither shown nor ruled out. The first three findings are pinned as strict expected failures; the fourth is generated, and its counts are asserted exactly, so any change is noticed.
  - **Words lost after a swap.** The first writer swapped two paragraphs without saving to history, and typed in one. The second writer, on a copy of the folder, typed in the same paragraph and saved. When the history arrives, the second writer's "Aitch one. [a1] [b1]" is replaced by the first writer's later-stamped "Aitch one. [a1]", with no note. This is the known two-edits loss, decided by which Mac saved later (RULING-70, Part 2), reached here through Edit Anyway. With the saves the other way round, the page is right. The test asserts today's page, and pins only the missing note.
    - **Decided by Denver, 2026-12-04.** Here the version that lost was typed on top of the version that won: the second writer saw "Aitch one. [a1]" and added "[b1]" to it. RULING-70 is amended: a version typed on top of the other stands, with no note. So when Part 2 lands this page shows "Aitch one. [a1] [b1]" and the test's expected page changes with its pin.
  - **Unsaved typing jumps to the top of the chapter.** The second writer's typing is still unsaved when the history arrives, and that paragraph moves above the chapter's first paragraph. No words are lost. The cause is in the merge, not the matcher: it finds nothing to place the unsaved paragraph after. By analysis this needs Edit Anyway. Part 4 now covers it. Two scripted cases show it (an adjacent swap, and a late open); a late open with the typing saved is right.
  - **An older copy stands beside the newer version, with no note.** The second writer typed nothing. The first writer typed in a paragraph and, still unsaved, changed its place: moved it (scripted: "Three.", moved to the top), or added a paragraph after it. Then it typed on. After the history arrives, the older and newer versions are both on the page; here the copy pairs with nothing. Part 4 intends both to stand when it is unsure, so the defect is the missing note (RULING-69, Parts 1 and 4). In the generated histories it happened in two seeds, one of each kind.
  - **Typing in a paragraph that was ahead.** This is the two-edits case (RULING-70). Of 12 histories, 7 had the second writer typing in such a paragraph: 2 of the first writer's versions were lost and 1 older copy came back. The other 5 lost nothing but showed 2 older copies with no note, one in each of two seeds (the finding above).
- **In no shape did two Macs with the same lines disagree** about the page.
- **The checker also counts** older versions that come back onto the page without any writer putting them back.
- **Suite time** is 16.0 s alone. The plan allowed 10 s. Raising it to 17 s, and keeping structure at 20 histories, were the build controller's provisional calls, not Denver's. Denver should confirm both, or cut the counts.

**A new finding.** A pasted paragraph that looks like one further down takes that paragraph's id, and the untouched original gets a new one. If another Mac has an unsynced edit to the original, that edit lands on the paste and the pasted words are gone with no note. It is pinned as `test_structure_aPastedLookalikeTakesTheOriginalsId` (seed 3034 at 40 histories), with one pin for the id and one for the lost words. It is a "two edits to one paragraph" loss decided by which paragraph keeps the id, and Part 2 now covers the loss: the paste waits in a note. Why the paste takes the id is for Part 2's plan to investigate.

**Clock skew: no seam; not covered.** `ULID.generate()` reads the system clock directly and every writer calls it, so a test cannot set one Mac's clock. Adding a way to do so changes production code, which the plan forbade. Skew stays an open case.

## How often this happens in real books

A read-only census on 2026-12-04 (Denver's OK; counts only, no text read out, no downloads; planted control detected) over every project folder under `~/Documents`: 31 project folders, 230 history files, 137 documents, 12 of them written by more than one device.

- **Two devices changing one paragraph unseen: 0.**
- **A change made from an older version of the paragraph than the newest: 4 paragraphs**, all typing, all on one device across two sessions, each two lines after the text it replaced. Most likely one event. So the detection in Part 2 is about what a change had seen, not which device wrote it, and it would have raised four notes in the whole corpus.

Notes from Part 2 should therefore be rare, and a book's To resolve will not fill with them. The count says nothing about collisions that today leave no trace: unsaved typing over a synced edit (the `PendingBuffer` rewrite) cannot be counted from history.

## Older builds and the phone

- An older build ignores worked-out notes: it shows the same page with no note. Nothing it writes is wrong.
- The answer reuses an existing line kind (Part 1). The paired phone release comes from the update gate (decision 1), not from the notes.
- The phone derives through Core, so it shows the notes once on this build; what it may answer is decision 4.

## Decided by Denver, 2026-12-04

1. **Old builds: require the update.** A Mac must be on a build that knows the new-style lines before it can write to a book that holds them. Old *logs* still derive as before; only old *builds writing* are refused. What reading the code (2026-12-04) says this can and cannot do, for Denver to confirm:
   - **How.** The project's schema number rises to 11 when a new build opens the book, re-raised at every open. Not at the first new-style line: every line a new build writes is new-style, so that would be the first keystroke, on a path whose pauses are a pinned contract.
   - **It binds at an old build's next open, not at once.** An old Mac that already has the book open keeps writing until it is relaunched, and its next structural save can lower the number until a new build opens the book again. So the handling of an old order line arriving after new-style lines, which step 2 already built and tested, stays. The gate makes that case rare; it does not let the code be deleted.
   - **The phone.** A new schema number forces a paired phone release. On an un-updated phone the book disappears from the list with no message until the phone updates.
   - Denver confirmed on these terms, 2026-12-04 ("yes").
2. **What ships first.** Task 1b alone as 0.49.3, since it is the only released bug that removes words without a press. It is paired with a phone release: the cut (`a3d333c0`) carries the phone's Accept working from a fresh read (#153 S4). Then this design. Step 2's membership merges with Part 4, not before, so `ReMintPlan` never ships in its current form.
3. **Twins in Part 4:** the same-count rule above is confirmed.
4. **The phone** shows every note from Maugham and offers the answers that change no text (Keep This, Keep Both). A text-changing answer says to open it on a Mac. Use The Other may follow in a later phone release, behind the same fresh-read guard as Accept. Remove This One stays on the Mac.
5. **A version typed on top of the other stands.** Offered "leave RULING-70 as it is" and this exception, with the Edit Anyway example, he answered "go" to the exception. RULING-70 carries the amendment.

## Unverified, to settle before the plan

- The cost of Part 2's check on a long log. It is one comparison per change, in a fold that already compares visible text.

## Order of work

One plan per part, each built before the next is written (workflow rule 11): Part 6, then 1 with 2, then 3, then 4, then 5.

## Register

RULING-69 to RULING-73 are filed, marked not built. Claims M9-OL-029 and M9-OL-031 change with Part 4. The area rule "nothing here refuses to open a manuscript" is amended by RULING-71. ADR 0019's re-mint addendum #3 is superseded by Part 4.
