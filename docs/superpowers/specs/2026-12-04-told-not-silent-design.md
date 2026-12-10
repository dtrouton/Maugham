# Told, not silent: sync that never quietly takes words off the page

Status: every decision in it is Denver's, taken one at a time on 2026-12-04; the document as a whole awaits his read. Part 6 (the test) is built, and Parts 1 and 2 are built on the Mac (2026-12-05, branch `claude/told-not-silent-p2`; see "Built 2026-12-05 (plan 2)" below). *As built 2026-12-09:* the phone's list and Keep This, the phone's Accept under the told rule, and Claude reading the notes are built too (see "Built 2026-12-09 (plan 3)" below). *As built 2026-12-10:* the update gate and the phone under it are built too (see "Built 2026-12-10 (plan 4)" below). Parts 3, 4 and 5 are not. Nothing has shipped. It implements RULING-69 to RULING-73 (ruled 2026-12-04) and replaces the re-mint reconciling on `claude/hardening-2026-11-30c`. Background: `docs/superpowers/notes/2026-12-04-batch3-paragraph-order-handoff.md`.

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

- **Worked out, not written.** A Core type of their own, `MaughamNotes` (Core, so the phone can get them: tripwire 19), works these notes out from the history each time the page is worked out. No sync, merge or load writes one.
  - *As built (plan 2):* not `AnnotationDeriver`, and a Maugham note is not an ordinary note (`Annotation`). As an ordinary note it would have been archived by the tidy-up that runs when a paragraph leaves (a sync can trigger that, so a sync would have written a line); the suggestion's Accept would have silently done nothing on it; and every place that lists the kinds of note (13 of them, which the compiler makes complete) would have needed a new case. So the notes sit beside the ordinary notes, never among them.
- **A stable id.** Each note's id is computed from the lines that cause it (for a replaced edit: the document, the paragraph, the replaced change and the replacing change). Every device computes the same id.
- **Only the answer is written.** The writer's answer is an existing line kind, `annotationStet` ("read, considered, the words stand"), naming that id, signed by the author key. A note with an answer is settled on every device. No new line kind, so the answer alone forces no schema change.
  - Verified by reading every reader on Mac and phone (2026-12-04): each reaches such a line through a note it already holds, or ignores it. Nothing traps.
  - On a build that doesn't know these notes, the answer shows in History as "Note stetted" with no paragraph. The line carries a short sentence in `userResponse` so that row reads sensibly.
  - Never `claudeAccept`, `claudeAcceptRevert` or `claudeReject` for an answer: a rewind reads the first two by raw id and could write lines for a note that isn't there, and the third counts as manuscript text.
  - An answer the assistant's key signs is set aside in every rooted book, so Claude can read these notes and cannot answer them. That matches "the writer's answer".
  - Undo of an answer is the ordinary `annotationReopen` on the same id.
- **The new reader.** No existing code looks an answer up by a worked-out id. `MaughamNotes` does: the latest answer naming a note decides whether it is settled.
- **Its own answers.** Never the suggestion Accept. The answers are listed per note kind below.
- **Its own group.** To resolve shows Maugham's notes apart from editorial ones, with a count.
- **Claude can read them** through the existing annotation list. MCP still never writes manuscript text. *Not built:* Claude cannot see these notes yet, and since they are not ordinary notes, the annotation list will not carry them; reading them is a later plan.
  - *As built 2026-12-09:* Claude reads them through that list, which keeps its bare array and ends with one element per note, in the note's own shape (`source: "maugham"`); `get_annotation` takes an `mn-` id and returns the note with its answer history. No tool was added, and no write tool acts on an `mn-` id. See "Built 2026-12-09 (plan 3)".

### Part 2. Two edits to one paragraph (RULING-70)

- **Detection.** In the fold, a change to a paragraph whose recorded `prior` is not the paragraph's visible text at that point was made without seeing the change before it. Compare visible text, as step 2's coverage does, so an anchor splice or a re-statement of the same words is not a conflict.
- **Result.** The later change stands (as today). A note is worked out: "A later edit replaced this version", showing the replaced text.
- **Answers.** Keep This (settles the note). Use The Other (writes the replaced text as an ordinary new change, then settles).
  - *As built:* Use The Other writes the replaced text as an ordinary change and writes no answer. The note simply goes, because its words are back on the page and there is nothing left to decide; it does not appear under Settled. ⌘Z puts the other version back and the note returns, open. The answer's planned sentence, "Used the other version.", is never written.
- **One fix this needs.** `PendingBuffer` rewrites a pending change's `prior` to the merged text when a sync lands under the writer's typing (`PendingBuffer.swift:107-113`). That erases the evidence. A pending change in a paragraph the sync changed keeps the `prior` the writer actually typed over. *Built:* the rewrite is gone.
- **Lines that raise no note.** Restores, reverts and rebases raise no note: they are the writer's explicit acts or housekeeping. *Corrected 2026-12-05:* this line used to say they write `prior` nil. They do not: a restore and a revert record the text the device held, and a rebase recorded the merged text. They are left out by their kind instead; only typing and an accept can raise a note.
- **`prior` is what the writing device held.** Read at every production writer (2026-12-04): typing, delete, restore and rewind, accept and its revert, the task splice and the phone's accept all record the paragraph's text on that device as `prior`. The two exceptions are the rewrite named below and a mint's first burst.
- **A change that takes the paragraph out raises no note.** A delete writes an empty text beside a witnessed removal; RULING-68 already says what happens when it had not seen the latest words (the paragraph comes back).
- **A paragraph's first change raises no note.** A mint can carry a non-nil `prior` (several keystrokes folded into one burst); with no earlier text for that id there is nothing to have replaced.
- **A note lapses when someone builds on the replaced version.** If a later change to the paragraph starts from the replaced text (its `prior` equals it), the writer of that change had the replaced version in front of them. Example: the laptop's version is replaced by the desktop's, then the laptop, still unsynced, keeps typing from its own. The first note would point at an ancestor of what is on the page.
- **A version typed on top of the other stands, and raises no note (RULING-70, amended).** "Later" is the order the edits were saved to history, not the order they were written. If one change starts from exactly the other's result (its `prior` equals the other's `next`), its writer had the other version in front of them. It stands whichever was saved later, and there is nothing to tell. Example: the laptop adds a sentence that has not reached its history; the page reaches the desktop first, the writer chooses Edit Anyway and adds to it, and the desktop saves before the laptop does. The desktop's version, with both additions, stands. The test is exact: if the laptop typed on before saving, neither version holds the other, and the later one stands with a note. This also covers a Mac whose clock runs ahead.
- **A paste that takes another paragraph's identity (found by the page oracle).** A pasted paragraph that looks like one further down can take that paragraph's id, and the untouched original gets a new one. Another Mac's unsynced edit to the original then lands on the paste. The detection above already sees this: that edit started from the original's words, not the paste's. So the edit stands where the paste was, the original is still on the page, and the paste waits in a note with Use The Other. That makes the loss told. Why the paste takes the id is a separate question for the plan to investigate; it stays pinned until answered.
  - *Built (until 2026-12-08):* the note showed the pasted words, on both Macs. Since option 1 was built the paste no longer takes the id, so there is nothing to tell (below).
  - *Why the paste takes the id (found 2026-12-05, not fixed).* To work out which paragraph is which after a paste, Maugham reads the chapter from top to bottom. For each paragraph it looks for an identical old one and, failing that, a similar one. The pasted paragraph comes first and is similar enough to the original lower down, so it takes the original's identity before the original is reached; the untouched original is then treated as new.
  - *The fix tried:* claim every identical match first, then the similar ones. It fixes this case but also changes which identity ordinary edited and new paragraphs get, and once let a brand-new paragraph take a deleted paragraph's identity. It was taken back out.
  - *Options for Denver:* (1) identical matches first, with "similar" still judged against the same candidates as today: its own small piece of work with a written rule for the matcher (the investigation recommends it); (2) identical matches first as tried, accepting that a new paragraph can take a deleted one's identity, which needs its own test run and a ruling; (3) leave the matcher and rely on the note: the writer is told, but the original's notes and history follow the paste, and putting things right is by hand.
  - *Decided 2026-12-06 (Denver):* option 1.
  - *Built 2026-12-08, final rule after the final review:* Maugham still reads the chapter top to bottom and judges "similar" exactly as before. Afterwards it counts. If a similar match took an identity that an identical paragraph on the page needed (there was no spare copy of that text), the similar match is cancelled and the identical paragraphs get their identities back in their old order. The cancelled paragraph may then take back an identity this freed: the one the identical paragraph had taken by similarity, if the usual similarity test over that paragraph's candidates picks it. Otherwise it gets a new identity. Every such take-back only swaps identities the old way of reading gave out; no identity the old way left unused is handed out. Results:
    - The pasted lookalike is now a new paragraph, and the original keeps its identity, notes and history. Another Mac's edit to the original lands on the original, so nothing is lost and no note is needed (`test_structure_aPastedLookalikeLeavesTheOriginalItsId`).
    - A paragraph that contains a line repeated below it (a refrain, an echo) keeps its identity while it is typed in, and so does a pasted copy as it is extended. A note from Maugham on such a paragraph survives the typing (`test_aNoteOnAParagraphAboveARefrainItContainsSurvivesTypingInIt`). Before the take-back, each keystroke there gave the paragraph a new identity and its note went silently (final review I1).
    - Editing one of several identical copies leaves a spare copy and changes nothing.
    - No new paragraph takes a deleted one's identity where the old way gave it a new one.
    - Typing can still cost a paragraph its identity in one case: the cancelled paragraph is not similar enough to the freed identity by that test. That is the same test any edited paragraph must pass to keep its identity.

    The rule is written in `RenderFilter.restorePairs`' doc comment.
- **No reaching back.** Notes are worked out only where the replacing change is a line written under this rule (a new `order_rule` value, 3). Old collisions in a book's history raise nothing.
- **What this replaces.** Before this was built, unsaved typing always beat a synced edit, whatever the clocks said, and left no trace: that was the `PendingBuffer` rewrite above.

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

| Shape | Words lost (before, 2026-12-04) | After plan 2 (2026-12-05): lost / shown by a note |
|---|---|---|
| typing apart | 0 | 0 / 0 |
| structure (add, delete, move, split, join) | 0 | 0 / 0 |
| crash with typing pending | 0 | 0 / 0 |
| rewind | 0 | 0 / 0 |
| accept (taking a suggestion) | 0 | 0 / 0 |
| Edit Anyway, the plain shape (the second Mac's typing saved or not) | 0, none shown twice | 0 / 0 |
| Edit Anyway with the page and the order ahead of the history (12 generated histories, plus scripted cases) | 2 where the second writer typed in an ahead paragraph, plus one scripted case; see the four findings below | 0 / 2; the scripted swap now stands with no note (typed on top); the two older copies shown with no note are unchanged (Part 4) |
| two edits to one paragraph | 97 | 0 / 97 |
| typing under a sync | 77 | 0 / 77 |

After plan 2 every Mac worked out the same notes in every history, and no note's words were also on the page. The lookalike paste below loses nothing either: a note shows the pasted words.

In every shape, no opening paragraph left the page. That was checked after the review found the checker could not see it; every count above stayed the same.

**What the clean rows do not cover.**
- A restore from history, and undoing an accepted suggestion (revert), are not generated. Rewind is. The accept row is accepts only; adding a revert was not done.
- Clock skew is not covered (see below).
- Nothing arrives at a Mac while it is crashed. The crash shape reopens the Mac before any other Mac's changes reach it.
- An accept happens only straight after a sync, on a paragraph the accepting writer has the latest version of. An accept over text that changed since the suggestion is never made.

- **The two failing shapes are pinned** as strict expected failures. They are the two cases RULING-70 names. They flip to passing when Part 2 lands and its note shows the replaced version. *Flipped 2026-12-05:* both pass, each lost version now shown by one note (97 and 77).
- **Edit Anyway with the page and order ahead of the history found four things, none of them proven to be N1.** N1 was the risk that pairing a copy's paragraphs with the original's by position alone goes wrong. The two scripted cases built to reach it each check the paragraph they are about, and there no copy was paired with the wrong original. So N1 itself is neither shown nor ruled out. The first three findings are pinned as strict expected failures; the fourth is generated, and its counts are asserted exactly, so any change is noticed.
  - **Words lost after a swap.** The first writer swapped two paragraphs without saving to history, and typed in one. The second writer, on a copy of the folder, typed in the same paragraph and saved. When the history arrives, the second writer's "Aitch one. [a1] [b1]" is replaced by the first writer's later-stamped "Aitch one. [a1]", with no note. This is the known two-edits loss, decided by which Mac saved later (RULING-70, Part 2), reached here through Edit Anyway. With the saves the other way round, the page is right. The test asserts today's page, and pins only the missing note.
    - **Decided by Denver, 2026-12-04.** Here the version that lost was typed on top of the version that won: the second writer saw "Aitch one. [a1]" and added "[b1]" to it. RULING-70 is amended: a version typed on top of the other stands, with no note. So when Part 2 lands this page shows "Aitch one. [a1] [b1]" and the test's expected page changes with its pin. *Built 2026-12-05:* it does, with no note on either Mac.
  - **Unsaved typing jumps to the top of the chapter.** The second writer's typing is still unsaved when the history arrives, and that paragraph moves above the chapter's first paragraph. No words are lost. The cause is in the merge, not the matcher: it finds nothing to place the unsaved paragraph after. By analysis this needs Edit Anyway. Part 4 now covers it. Two scripted cases show it (an adjacent swap, and a late open); a late open with the typing saved is right.
  - **An older copy stands beside the newer version, with no note.** The second writer typed nothing. The first writer typed in a paragraph and, still unsaved, changed its place: moved it (scripted: "Three.", moved to the top), or added a paragraph after it. Then it typed on. After the history arrives, the older and newer versions are both on the page; here the copy pairs with nothing. Part 4 intends both to stand when it is unsure, so the defect is the missing note (RULING-69, Parts 1 and 4). In the generated histories it happened in two seeds, one of each kind.
  - **Typing in a paragraph that was ahead.** This is the two-edits case (RULING-70). Of 12 histories, 7 had the second writer typing in such a paragraph: 2 of the first writer's versions were lost and 1 older copy came back. The other 5 lost nothing but showed 2 older copies with no note, one in each of two seeds (the finding above). *After plan 2:* the 2 lost versions are each shown by a note (0 lost); the older copies are unchanged, for Part 4.
- **In no shape did two Macs with the same lines disagree** about the page.
- **The checker also counts** older versions that come back onto the page without any writer putting them back.
- **Suite time** is 16.0 s alone. The plan allowed 10 s. Raising it to 17 s, and keeping structure at 20 histories, were the build controller's provisional calls, not Denver's. Denver should confirm both, or cut the counts. *After plan 2:* 15.1 to 16.3 s alone over five runs (2026-12-04); at the final gates on 2026-12-05 the machine was busy (load average about 119): 21.7 s alone and 34.5 s inside the full run. *Decided by Denver, 2026-12-06:* the budget is 21 s and structure stays at 20 histories; measured 19.5 s alone on an idle machine. *Decided by Denver, 2026-12-08:* the budget is 24 s (the suite grew to 20.9 s alone with the follow-up wave).

**A new finding.** A pasted paragraph that looks like one further down takes that paragraph's id, and the untouched original gets a new one. If another Mac has an unsynced edit to the original, that edit lands on the paste and the pasted words are gone with no note. It was pinned as `test_structure_aPastedLookalikeTakesTheOriginalsId`, now `test_structure_aPastedLookalikeLeavesTheOriginalItsId` (seed 3034 at 40 histories), with one pin for the id and one for the lost words. It is a "two edits to one paragraph" loss decided by which paragraph keeps the id, and Part 2 now covers the loss: the paste waits in a note. Why the paste takes the id is for Part 2's plan to investigate. *Investigated 2026-12-05:* the cause and three options are under Part 2, "A paste that takes another paragraph's identity"; the id pin stood until option 1 was built (2026-12-08); the original now keeps its id.

**Clock skew: no seam; not covered.** `ULID.generate()` reads the system clock directly and every writer calls it, so a test cannot set one Mac's clock. Adding a way to do so changes production code, which the plan forbade. Skew stays an open case.

## Built 2026-12-05 (plan 2)

Parts 1 and 2, on the Mac only. Plan: `docs/superpowers/plans/2026-12-04-told-not-silent-p2-notes-and-two-edits.md`.

**What the writer sees.** When one paragraph is changed on two devices before they sync, the page shows one version and the other waits at the top of To resolve, in a group called From Maugham, as "A later edit replaced this version." with the replaced words. Keep This leaves the page as it is and moves the note to Settled, where Reopen brings it back. Use The Other puts the replaced words on the page and the note goes. ⌘Z undoes either. If the paragraph has changed since, the note says "This paragraph has changed since." and offers only Keep This. A Mac that may read the book but not write it sees the note and no answers. History names an answer. The help page describes it (`docs/guide/right-column.md`, "Notes from Maugham").

**Calls made during the build, for Denver to confirm** (the build's controller made these; none is a ruling of his):
- **R1, a note that can be wrong for a moment.** If a change arrives before the change it was typed on, the note names the text this Mac had, which may be an older version. It corrects itself when the missing change arrives. If wrong: a false note shows briefly between two syncs.
- **R2, what the note compares.** A note remembers the version that replaced the writer's, so Use The Other can refuse when the page has moved on since, rather than overwrite newer words. *Narrowed by Denver, 2026-12-06 (below):* the page moving on by typing that saw that version no longer counts.
- **R3, Reopen writes no text.** Reopening a settled note only reopens it; it never puts words back.
- **R4, what a changed paragraph says.** "This paragraph has changed since." in place of Use The Other, and the same sentence if a press is refused.
- **R5, no note for words that are on the page.** If the replaced words are back on the page (restored, reverted, or typed again), there is no note. If wrong: a note is missing for words that are there anyway.
- **R6, a later edit ends the note.** If the replaced words were put back and then edited, the note does not return, unless the edit is the other version again: the version the note last followed (since 2026-12-06 a note follows typing on the version that replaced it, so "the other version" is that typing's latest, which is what Use The Other's ⌘Z puts back). This is what makes Use The Other final, and its ⌘Z bring the note back. If wrong: a note vanishes for words that were on the page and then edited. *Older builds (final review M1, 2026-12-08):* 0.49.5 and this build can work out different notes from the same lines after Use The Other and its ⌘Z on a note whose record had advanced through typing: this build follows the typing and the note is open again; 0.49.5 compares with the original replacing version and works out none. Notes only, never the page. The update gate and paired release (decision 1) cover it: nothing here ships until every Mac on a book runs this build.
- **Use The Other writes no answer.** The plan said it would also settle the note; as built, the note simply ceases, because nothing is left to decide. The sentence "Used the other version." is never written.
- **A note is its own kind of thing,** not an ordinary note (see Part 1): the board's open-notes column does not count it.
- **Typing that cannot raise a note skips the work.** After the writer's own typing, Maugham does not work the notes out again when that typing provably cannot make one; a test checks the shortcut against working them out from scratch after every save in the generated histories.
- **Clock skew can decide differently.** If the other Mac's clock runs ahead by more than the sync delay, its version stands and the writer's own typing becomes the note. A reviewer read this from the code as a change from before, when the writer's version stood with nothing said; it is not tested. *Fix wave:* Use The Other under such a clock used to look as if it worked while the history kept the other device's words; it now says "The other version couldn't be used just now — this Mac's clock is behind another device's." and leaves the note open (a peer line stamped ahead is built in the test; the clock itself still has no seam).
- **R7, typed on top at any depth** (final review I1). A version the writer built on over several saves still stands when the other Mac's older edit arrives later, with no note; before, a pause of 750 ms between two saves turned it into a collision. A restore, an older build's or the phone's edit in between breaks the chain. *As built 2026-12-09:* the phone's Accept is this build's edit and extends the chain like a Mac accept; only an older build's edit, or a restore, breaks it.
- **R8, typing beside a note costs nothing** (final review I3). Once a chapter holds a note (open, kept or hidden), typing in its other paragraphs no longer works the notes out again at each save; typing in the noted paragraph, or a chapter whose history holds a second start with paragraphs in it (Edit Anyway), still does. Measured cold, debug build, one note: 6 ms at 2,000 lines, 157 ms at 20,000 lines of one ever-growing paragraph pair.
- **R9, only this build's edits end a note** (final review). R6 holds for an edit this build wrote, of any kind; an older build's or the phone's edit of the chosen words, which cannot say what it saw, leaves the note to show again. *Amended 2026-12-09 (whole-branch review C1):* "of any kind" holds only for an edit whose kind can say it saw the chosen words. A typing or accept change ends the note, because had it not seen them it would have made its own note of them. A revert or a restore never makes a note, so it ends one only where the text it recorded as held (`prior`) is the chosen words; a revert or restore from a device that had not seen the choice leaves the note to show again. *As built 2026-12-09:* the phone's Accept and revert are this build's edits and follow that rule: the phone's Accept ends a note as a Mac's does, and its revert only where the phone had the chosen words; an older build's edit leaves it to show again. *As built 2026-12-10 (plan 4, Task 4):* a revert now makes a note where its `prior` is not the words that stand (the reverting device had not seen them), holding those words; a note already holding the same words is replaced by it (fix round 1, the controller's ruling: an answer to the old note does not settle the new one, whose id differs). The revert always stands: the typed-on-top exception is not asked of it (an open question for Denver). Usually the words it puts back predate the standing version, but under clock skew the standing version can have been typed on the revert (a Mac stamping behind types on the revert it received; its line sorts first), and the revert then takes that typing off the page into a note. A restore still never makes one.
- **New sentences Denver has not seen**, for ⌘Z and ⇧⌘Z refused: "Couldn't undo Keep This — the note changed on another device.", "Couldn't undo Use The Other — the paragraph has changed since.", "Couldn't undo Use The Other — this Mac can't change this text right now.", and their redo and plural forms.

**Decided by Denver, 2026-12-06:**
- The new sentences above, the undo name "Reopen Note" and the History labels are approved.
- **Use The Other stays offered while the page has only moved on by the writer's own later typing** (final review I2). A note follows the version that replaced it through later edits whose writer had that version in front of them, so the button is withdrawn only when a change the writer had not seen comes between. The replaced words can be selected and copied. *Built 2026-12-06:* the record's replacing text follows told typing and accepts that start from it (`ParagraphMembership.advanceRecords`); the note's id and `replacedBy` do not move, so a Keep This written earlier still settles it; Use The Other itself does not move it, so its ⌘Z brings the note back. This replaces R2's reading. In the generated histories 66 of 97 (same paragraph) and 71 of 77 (typing under a sync) notes offer Use The Other at the settle, and every one still does after its paragraph is typed on.
- **A replaced version whose paragraph the other Mac then deletes** (final review I4) is accepted as a known failure; its pin stays.
- **No mark beside the paragraph. A quiet line instead:** when a new note from Maugham appears on the chapter in the editor, one line at the top of the editor says so, with Show, which opens To resolve at the note. It goes when clicked or when the note is answered. A chapter that is not open has the binder's dot. *Built 2026-12-08* (`MaughamNoteLine`). *Decided by Denver, 2026-12-08:* the line shows in both cases — another Mac's version won, or this Mac's own flushed typing won and the other Mac's version waits — so its sentence must be true whichever version stands: "A paragraph here was changed on two devices. One version is waiting.", and for several, "Paragraphs here were changed on two devices. A version of each is waiting." (it was "Another Mac's edit replaced a version of a paragraph here.", false when this Mac's typing won). The button stays Show. The line has no close button (it goes on Show, an answer, or leaving the chapter); it shows under ⌘\ and over a translation; Show moves the binder's faces to the chapter, so To resolve's scope holds the note. *Read-through postpones the line (final review, 2026-12-08; the controller's ruling on the reviewer's recommendation, for Denver to confirm):* nothing shows while the chapter is in read-through; a note that arrived during it, and a line that was up when it began, show when it ends if their notes are still open and the line has not been shown and dismissed for them. Read-through is the writer asking not to be interrupted, not a decision about notes, and the binder's dot cannot say "new since you looked" on the open chapter.
- **The lookalike paste:** option 1 under Part 2. *Built 2026-12-08.*
  - *Two things it leaves, known and not fixed (final re-review):* (1) Paste an identical copy of a paragraph above the original and the upper copy holds the original's identity, as it always has (the first down the page wins). A note on the original then follows the copy, and Use The Other there replaces the draft in the copy; ⌘Z undoes it. Deciding which of two identical paragraphs is the original is its own piece of work. (2) Paste a lookalike and edit a different near-duplicate paragraph in the same change, and that other paragraph's notes land on the pasted lookalike. Rare; pinned by its own test. Both put to Denver 2026-12-08 and accepted by him that day.

**Left for later plans** *(as of plan 2; the phone's list and Keep This, the phone's Accept under the rule and Claude reading the notes were built 2026-12-09, below)*: the phone (its list and Keep This; until then a phone Accept over an unsynced Mac edit is still silent); Claude reading these notes; the update gate and paired release (decision 1), before which nothing here ships; Parts 3, 4 and 5. A hand test on two Macs comes first: make the collision, see the note on both, answer it on one, see it settle on the other.

## How often this happens in real books

A read-only census on 2026-12-04 (Denver's OK; counts only, no text read out, no downloads; planted control detected) over every project folder under `~/Documents`: 31 project folders, 230 history files, 137 documents, 12 of them written by more than one device.

- **Two devices changing one paragraph unseen: 0.**
- **A change made from an older version of the paragraph than the newest: 4 paragraphs**, all typing, all on one device across two sessions, each two lines after the text it replaced. Most likely one event. So the detection in Part 2 is about what a change had seen, not which device wrote it, and it would have raised four notes in the whole corpus.

Notes from Part 2 should therefore be rare, and a book's To resolve will not fill with them. The count says nothing about collisions that today leave no trace: unsaved typing over a synced edit (the `PendingBuffer` rewrite) cannot be counted from history.

## Older builds and the phone

- An older build ignores worked-out notes: it shows the same page with no note. Nothing it writes is wrong.
  - *Corrected 2026-12-05:* not always the same page. Where one version was typed on top of the other but saved first (the amended RULING-70), this build shows the version typed on top and an older build shows the one saved later. The update gate (decision 1, built 2026-12-10) is what closes this.
- The answer reuses an existing line kind (Part 1). The paired phone release comes from the update gate (decision 1), not from the notes.
- The phone derives through Core, so it shows the notes once on this build; what it may answer is decision 4.
  - *As built 2026-12-05:* the notes are worked out in Core, but the phone does not show them yet; its list and Keep This are a later plan. The phone's own edits carry no rule number, so a phone Accept that replaces an unsynced Mac edit is still silent until the phone writes under the new rule.
  - *As built 2026-12-09:* the phone shows the notes, answers them with Keep This and Reopen, and its Accept and reverts write under the rule, so that Accept raises a note. Until the update gate and paired release, a phone or Mac on an older build still ignores the notes, and an older phone's Accept is still silent.
  - *As built 2026-12-10 (plan 4):* the gate is built. Once a new Mac has opened a book it is at schema 11; an older Mac refuses it and an older phone no longer lists it. The phone writes under the rule only in a book at 11.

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
  - *Measured 2026-12-05:* about 5 ms more to work out a 20,000-change history (16 ms before, 21 ms after). Working out a chapter's notes from scratch took about 1 ms on a 241-change chapter (about 7 ms for a 3,000-paragraph screenplay); typing that cannot raise a note does not redo it.

## Order of work

One plan per part, each built before the next is written (workflow rule 11): Part 6, then 1 with 2, then 3, then 4, then 5.

## Register

RULING-69 to RULING-73 are filed, marked not built. *2026-12-05:* RULING-70 and RULING-73 are marked built on the Mac (the phone and MCP not), with their tests named (*2026-12-09:* and built on the phone and over MCP, with theirs: claims M9-OL-034 (the phone's notes), M9-OL-035 (the phone's Accept under the rule) and M9-OL-036 (MCP) are new, and M9-OL-032 and M9-OL-033 no longer say the phone and MCP are not built); claim M9-OL-028 now says the merge keeps what the writer typed over, M9-OL-031 names the rule number, and M9-OL-032 (two edits) and M9-OL-033 (Maugham's notes) are new. Claims M9-OL-029 and M9-OL-031 change with Part 4. The area rule "nothing here refuses to open a manuscript" is amended by RULING-71. ADR 0019's re-mint addendum #3 is superseded by Part 4.

## Decided by Denver, 2026-12-08

Each put to him with a recommendation; he answered "go" to all.

- The two known paste leftovers (Part 1) are accepted.
- The quiet line waits for read-through to end. Its plural is "Paragraphs here were changed on two devices. A version of each is waiting." Use The Other saves unsaved typing first.
- The property suite's budget is 24 s.
- **The phone (plan 3).** The group is "From Maugham"; a row reads "Changed on two devices"; the two versions are "On the page" and "The other version"; the button is "Keep This"; under it, "To use the other version, open this on a Mac." The phone may reopen a note it answered with Keep This. The phone's reading screen carries no signal; the Annotations tab's counts are the signal for this release.

## Decided by Denver, 2026-12-09

Four things put to him together after plan 3, each with a recommendation; he answered "go".

- Plan 3 is merged into the hardening branch (local).
- **The update gate and the phone.** The phone writes under the new rule only in a book already at schema 11, that is, one a new Mac has opened. In a book only old Macs have opened it writes as it did before, so it raises no note an old Mac cannot show. *Built 2026-12-10 (plan 4, Task 3).*
- **A phone Reopen & Revert over a Mac edit it had not seen raises a note** holding the Mac's words, as its Accept does. *Built 2026-12-10 (plan 4, Task 4).*
- **The quiet line says "devices", not "Macs"**, since one of the two can be the phone: "A paragraph here was changed on two devices. One version is waiting." and the plural to match. *Built 2026-12-09.*

## Built 2026-12-09 (plan 3)

The phone and Claude, on branch `claude/told-not-silent-p3`. Plan: `docs/superpowers/plans/2026-12-08-told-not-silent-p3-phone-and-claude.md`. The update gate, the paired release and Parts 3, 4 and 5 are not built.

**What the writer sees on the phone.** In the Annotations tab, a chapter that holds one of Maugham's notes shows a group called From Maugham above Open: a row reading "Changed on two devices", and a detail screen with the two versions, "On the page" and "The other version". Keep This leaves the page as it is and settles the note; a settled note offers Reopen. Use The Other is not offered: an open note says "To use the other version, open this on a Mac." A phone that may read the book but not write it sees the notes and no answers. The notes count in the chapter's and project's open and resolved counts, and a chapter holding only a note is listed. The reading screen carries no signal; the counts are the signal for this release. The phone's Keep This writes the same `annotationStet` line the Mac's does, naming the note's id, so a note answered on the phone is settled on every Mac with no reload, and a phone's Reopen opens it again.

**The phone's Accept is told.** An Accept and a revert that carry words go through `Op.markedStepTwo` (order rule 3, no marks), as the Mac's do, so a phone Accept that replaces a Mac edit the phone had not seen raises a note holding the Mac's words, on the phone and on every Mac (the gap the design named under "Older builds and the phone"). A phone revert raises no note; it ends one only where the phone had the chosen words (R9, corrected below). *(Superseded 2026-12-10, plan 4 Task 4: a revert over words the phone had not seen raises a note holding them; see R9.)* A phone line that carries no words is not marked (a Reject; since the correction below, also a status-only or comment accept and a reopen-only revert). Marking changes one thing about the touched paragraph, which is keep-never-lose: after an older Mac's unseen delete of the accepted paragraph, the paragraph now stays (a step-2 text change puts it in play, RULING-68). In a log with no other step-2 line it changes no other paragraph.

**What Claude sees.** `list_annotations` for a document keeps its bare array and ends it with one element per Maugham note (`source: "maugham"`, `kind: "replaced_version"`, `status` open or settled, `standing_text`, `replaced_text`, `can_use_the_other`, `answered_at`; `standing_text` is on the page only while `can_use_the_other` is true). `get_annotation` takes an `mn-` id and returns the note with the answer history. No tool was added; the write tools refuse an `mn-` id, so Claude reads these notes and cannot answer them. Over the response budget the list gives the existing `payload_too_large` error.

**What the plan got wrong, and how it was ruled** (both for Denver to confirm):
- **The assistant's answer is set aside by the permit partition, not by the amendments.** The plan said an assistant-signed stet in a rooted book is set aside by the amendments. In Core only a reopen is judged by the amendments; a stet is always honoured there. The rule holds, one step earlier: the permit partition drops the assistant's line before the notes are worked out. It is pinned on the phone (`PhoneMaughamNotesTests.test_anAssistantSignedStetLeavesTheNoteOpen`) from a rooted book with the assistant's key registered. No Core change.
- **The MCP list keeps its bare array.** The plan said the list would gain a new top-level array, `maugham_notes`, and that over the budget it would say it truncated. The list is a bare array, so that would have changed its shape for every client that decodes it, and it has no truncation vocabulary. The notes end the same array in their own shape, with `source` marking them, and the whole array goes through the one budget check: over it, the existing `payload_too_large` error answers.

**Calls made during the build, for Denver to confirm** (the build's controller made these; none is a ruling of his):
- **The Mac's quiet line still says "two Macs".** The phone can now be one of the two devices. Denver's approved sentence and its help quotation are unchanged and are being put to him; the guide's descriptions of the behaviour say "two devices".
- **A phone's marked line in an old log** makes the log a step-2 log, so an older build's re-mint copies are adopted onto the originals, as the first Mac line on this build does (pinned by `test_reMint_anUpgradedOldReMintAdoptsTheOriginalsAfterTheFirstStepTwoLine`). The page's words are the same; the ids can differ.
- **`link_research` takes any research id**, an `mn-` id included, and files a link row without checking it (it writes no op-log line). Out of scope here; noted.
- **Annotations tab counts include the notes**, so a chapter that holds only a note is no longer "No open notes".

**Corrected after the final review, 2026-12-09** (the build's controller's call, for Denver to confirm; R9 was the controller's too):
- **A revert or restore that had not seen the choice no longer ends a note.** The final review found the plan's headline flow could lose the writer's choice: the Mac types "Two A." unsynced; the phone accepts "Two B." and the note is raised; the writer presses Use The Other on the Mac, and "Two A." is back; the phone, not having that line, presses Reopen & Revert. Its revert sorted after Use The Other and, as R9 then read, ended the note, so every device showed "Two." with no note and "Two A." was only in History. A stale restore or revert on a Mac did the same. Now a revert or restore ends a note only where its `prior` is the chosen words (R9's amendment above). In that flow both devices show "Two.", one open note holding "Two A." (Use The Other withdrawn, as the page moved on from "Two B."), and the suggestion open again holding "Two B." *(Since 2026-12-10, plan 4 Task 4 fix round 1: the note is the revert's own, naming the revert, with Use The Other offered.)* (`PhoneToldAcceptTests.test_aStalePhoneRevertAfterUseTheOtherLeavesTheNoteOnBothDevices`). The phone shows that note as the Mac does (final re-review): only the other version, no "On the page" (the version that replaced it has left the page), and "This paragraph has changed since." in place of the pointer to the Mac, with Keep This; over MCP the note carries `can_use_the_other` false. The generated histories' counts are unchanged.
- **The phone's revert reads the paragraph at the press**, as its Accept does (#153 S4): its plan and `prior` come from a judged read taken when Reopen & Revert is pressed, and the drift confirm asks that read, not the detail screen's snapshot (`PhoneToldAcceptTests.test_theRevertsPriorIsWhatIsOnDiskAtPressTime`). Left for Denver: a revert raises no note by its kind, so a phone revert pressed before a Mac edit to the paragraph has arrived, the edit saved first, puts the pre-accept words over it with no note, the edit only in History (saved after the revert, the Mac's typing is told as usual); whether a revert whose `prior` is not the standing text should raise one is his question.
- **The phone marks a line only when it carries words.** As built, every phone Accept was marked, a status-only accept and a comment's Mark answered included, and so was the reopen-only revert, while a Reject was not; the reason given for the Reject (marking would turn an old log into a step-2 log) held for all of them. Now one rule (`AnnotationWriter.underTheToldRule`): a line with words is marked, a line with none is not (`PhoneToldAcceptTests.test_aLineIsMarkedOnlyWhenItCarriesWords`). The Mac marks its wordless lines; the phone, which runs ahead of its Macs, does not.

**Still left:** Use The Other on the phone (decision 4: a later phone release); Keep Both (Part 4); a signal on the phone's reading screen; the update gate and the paired release (decision 1; the gate is built 2026-12-10, the message a too-new project needs on the phone is not, see plan 4 below); Parts 3, 4 and 5.

## Built 2026-12-10 (plan 4)

The update gate, the phone under it, and the revert that tells. On branch `claude/told-not-silent-p4`, from the hardening branch. Plan: `docs/superpowers/plans/2026-12-10-told-not-silent-p4-the-update-gate.md`. Parts 3, 4 and 5 are not built.

**What it does.** The project's schema number is 11 (`ProjectManifest.currentSchemaVersion`, and `toldSchemaVersion` for the told rule). A new Mac raises a book to 11 when it opens it (`DocumentStore.raiseTheToldGate`), never throws if it cannot, and keeps its live copy of the number at 11 so a later structural save writes 11 even after adopting a manifest from an older Mac. Content does not raise it: only the open. The phone writes under the told rule only in a book whose manifest, read at the press, says 11 or above; a book at 10, a lowered one, or one whose number it cannot read gets the plain line it wrote before (it downloads the manifest first, so an evicted file does not read as "no number"). A phone Accept or Reopen & Revert that carries no words is not marked either way (as before). A Mac's Accept and Revert now save unsaved typing first, as Use The Other does, so History gains a typing line before them; without it the press recorded the writer's own accepted words as a replaced version (found in review; the Accept had the same flaw since plan 2). That save waits for a sync that is arriving, so if the sync changes the paragraph the press would write, the press is refused and writes nothing but the typing: the pane shows its "Paragraph has changed since this suggestion" (or "…was accepted") confirm over the new text, and pressing again acts on what the writer now sees (found in the whole-branch review; without it, another device's words that arrived during the wait left the page with no note).

**What a revert does now.** A revert (Reopen & Revert, Mac or phone) whose device had not seen the words that stand raises a note holding those words; one that had seen them raises none. It is one fold, so it applies to a Mac's revert as the phone's.

**What an older build shows** (read from the code of 0.49.5 and the released phone, 2026-12-10; nothing in this plan changes it, and it cannot be changed):
- *An older Mac,* opening a book at 11, shows in the project window: "This project was created by a newer version of Maugham. Update Maugham to open it." (the underlying error says "This project was created by a newer version of Maugham (format 11; this build supports 10). Update Maugham to open it.").
- *An older iPhone* does not list the book. Its list reads each manifest and a refused one goes to a per-project failure that no row shows, so the book is simply absent until the phone is updated. There is no message (the message a too-new project needs on the phone, named "still left" under plan 3, is not built).
- An older Mac that already has the book open keeps writing until it is relaunched, and its next structural save can lower the number until a new build opens the book again (decision 1's terms); the code that handles an old order line after new-style lines stays for that reason.

**Also fixed on this branch, in the release.** Accepting a suggestion writes only where the quoted words still stand exactly, never into a near-match (#169, RULING-5): after the writer changed "key" to "map", a suggestion "key" to "latch" used to produce "Mara latcheps the brass map."; and Claude's suggestion and comment tool refuses a quote that is not in the paragraph.

**Calls made during the build, for Denver to confirm** (the build's controller made these; none is a ruling of his):
- **A revert that replaces unseen standing words always raises a fresh open note**, even where an earlier, already-answered note held the same words. Its id differs from the old note's, so the earlier answer does not settle it. If wrong: a note he already answered Keep This on comes back once, as a new note, after such a revert. (A skip where an open note already held the words was tried first and hid words behind an answered note.)
- **A revert is always applied**, even where the standing version may have been typed after it by a device whose clock runs behind. No words are lost: a note holds them. A narrower rule exists if he wants RULING-70's letter (the typed-on-top exception asked of a revert); it costs one condition in the fold, and a revert to words the standing version was typed on top of would then stay off the page.
- **Task 4 applies to a Mac's revert as well as the phone's** (the fold is one, RULING-69). He approved it for the phone and was told about the Mac.
- **A phone revert whose read has no paragraph** writes an empty `prior`, so it raises a note holding the standing words. If the read only lacked the paragraph for a moment, that is one extra note.
- **A revert to empty text records nothing** (the existing rule that a change that removes words is RULING-68's), so unseen words can still leave in that one narrow case.
- **An Accept or Revert pressed over pending typing writes that typing as its own History line first**, even when the press is then refused.
- **Found in the whole-branch review, a consequence of decision 1 (not a call):** an older Mac that already has the book open never takes on the new Mac's binder changes (it refuses each manifest at 11), and its next binder change writes its own old binder at 10, which the new Mac takes on. A chapter added on the new Mac goes to Removed Elsewhere; renames and moves made there are undone. No words are lost. No code can change the older build; the release notes and the guide tell the writer to quit Maugham on the other Macs before opening a book on this version, and to update them before opening it there.
