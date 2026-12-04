# Told, not silent: sync that never quietly takes words off the page

Status: DRAFT for Denver, 2026-12-04. Nothing here is built. It implements RULING-69 to RULING-73 (ruled 2026-12-04) and replaces the re-mint reconciling on `claude/hardening-2026-11-30c`. Background: `docs/superpowers/notes/2026-12-04-batch3-paragraph-order-handoff.md`.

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
- **Only the answer is written.** The writer's answer is a line naming that id. A note with an answer is settled on every device.
- **Its own answers.** Never the suggestion Accept. The answers are listed per note kind below.
- **Its own group.** To resolve shows Maugham's notes apart from editorial ones, with a count.
- **Claude can read them** through the existing annotation list. MCP still never writes manuscript text.

### Part 2. Two edits to one paragraph (RULING-70)

- **Detection.** In the fold, a change to a paragraph whose recorded `prior` is not the paragraph's visible text at that point was made without seeing the change before it. Compare visible text, as step 2's coverage does, so an anchor splice or a re-statement of the same words is not a conflict.
- **Result.** The later change stands (as today). A note is worked out: "A later edit replaced this version", showing the replaced text.
- **Answers.** Keep This (settles the note). Use The Other (writes the replaced text as an ordinary new change, then settles).
- **One fix this needs.** `PendingBuffer` rewrites a pending change's `prior` to the merged text when a sync lands under the writer's typing (`PendingBuffer.swift:107-113`). That erases the evidence. A pending change in a paragraph the sync changed keeps the `prior` the writer actually typed over.
- **Lines with no `prior`.** Restores, reverts and rebases write `prior` nil (step 2's Task 2 check). They are the writer's explicit acts or housekeeping and raise no note.

### Part 3. A chapter whose history hasn't arrived (RULING-71)

- **When.** The load finds no history for a chapter, the `.md` is not empty, and the chapter records a starter that is another device (`StructureItem.startedBy`, written at every creation site today). This is the existing `mayMintOpening` question, no longer limited to a narrowed book.
- **What the writer sees.** The chapter's text, locked, with "This chapter's history hasn't arrived from your other Mac yet" and Edit Anyway. It unlocks by itself when the history lands (the load already retries when the chapter's ops change).
- **How.** A new read-only outcome of `Document.load`: it parses the `.md` for display, mints nothing and writes nothing. This is a preview, not truth; it needs its own sanctioned read beside the three in `Document+Load.swift` (tripwire 20).
- **Edit Anyway.** Mints, as today. If the history arrives later, Part 4 applies.
- **Still opens as today:** a chapter this Mac started (imports through Maugham included), a chapter with no starter recorded, a book with no register, and a starter the register shows revoked or retired.

### Part 4. A chapter that exists twice underneath (RULING-72)

- **Matching.** A copy's paragraph is the same as an original only when their visible words are identical. Twins (identical words on both sides) pair in order only when both sides hold the same number; otherwise they are left unmatched.
- **Never by position alone.** The unflushed-text phase goes (N1), and so do the neighbour-extension and gap phases.
- **Unmatched copies stay on the page** under their own id, placed by the copy's own order, and each gets a worked-out note: "This paragraph may appear twice." Answers: Keep Both, Remove This One (an ordinary witnessed removal).
- **Notes on a copy or an original** follow RULING-13: they move with the text and are marked stale where the match is uncertain.

### Part 5. The safety net (RULING-69)

Parts 2 to 4 cover the known shapes. The net is for the ones nobody has found.

- **At every merge and load that changes an open chapter**, compare the page before and after. A paragraph whose words left the page with no witnessed removal, no trust departure (RULING-67) and no worked-out note is recorded.
- **It is local to the Mac that saw it.** It cannot be worked out from the history, because it exists to catch faults in that working-out. It is kept under `.maugham/` on that Mac and shown in the same To resolve group, with Show and Restore.
- **It should never fire.** Each firing is a defect report as well as a rescue; it logs what it caught.

### Part 6. The test that comes first

Before any of Parts 1 to 5, a property test in Core over generated multi-device histories:

- **Acts generated:** typing, delete, join, split, reorder, rewind, restore, accept and revert, a sync landing mid-typing, a crash and recovery, Edit Anyway with late history, clock skew.
- **The invariant (RULING-69 in one line):** every visible text a device wrote is on the page, or was removed by a removal that witnessed it, or left for trust, or is shown by a worked-out note.
- **Second invariant:** every device with the same lines derives the same page and the same notes.

It is expected to fail on today's `main` (two edits to one paragraph). That failure is the first pin.

## Older builds and the phone

- An older build ignores worked-out notes: it shows the same page with no note. Nothing it writes is wrong.
- **Unverified:** whether the writer's answer can be an existing line kind an older build ignores, or needs a new kind (a schema bump and a paired phone release). The plan's first task settles this by reading `AnnotationDeriver` and the phone's reader.
- The phone derives through Core, so it shows the notes once on this build. Whether it offers the answers or only shows them is a call for the plan.

## Decided by Denver, 2026-12-04

1. **Old builds: require the update.** A Mac must be on a build that knows the new-style lines before it can write to a book that holds them. Step 2 as built accepted an un-updated Mac's stale order bringing a deleted paragraph back; that acceptance goes. How the requirement is enforced (the manifest's schema gate is the existing instrument) and what it means for the phone's release are for the plan. Old *logs* still derive as before; only old *builds writing* are refused.
2. **What ships first.** Task 1b alone as 0.49.3, since it is the only released bug that removes words without a press. It is paired with a phone release: the cut (`a3d333c0`) carries the phone's Accept working from a fresh read (#153 S4). Then this design. Step 2's membership merges with Part 4, not before, so `ReMintPlan` never ships in its current form.
3. **Twins in Part 4:** the same-count rule above is confirmed.
4. **The phone** shows every note from Maugham and offers the answers that change no text (Keep This, Keep Both). A text-changing answer says to open it on a Mac. Use The Other may follow in a later phone release, behind the same fresh-read guard as Accept. Remove This One stays on the Mac.

## Unverified, to settle before the plan

- That a book with no register (or a Mac with no key) can name a starter at all; if not, those books keep today's rule.
- How much of the existing read-only recovery door (`Document.load(recovery: .readOnlyPartial)`) the locked view can reuse. That door derives from a log; this one has none.
- How an answer line naming an id with no creation line is treated everywhere. Read so far: `AnnotationDeriver.derive` indexes answers by the id they name and then walks creation lines only, so an older build never looks such an answer up. That points to reusing an existing line kind with no schema bump. Not yet read: the permit partition's judging of an amendment whose target it can't find (`AmendmentPermits`), the orphan sweep, `RewindImpact`, and the phone's list.
- Whether every non-nil `prior` on a typing line is the text the writer saw. Step 2's Task 2 check found bursts that fold several keystrokes; the detection in Part 2 depends on this.
- The cost of Part 2's check on a long log. It is one comparison per change, in a fold that already compares visible text.

## Order of work

One plan per part, each built before the next is written (workflow rule 11): Part 6, then 1 with 2, then 3, then 4, then 5.

## Register

RULING-69 to RULING-73 are filed, marked not built. Claims M9-OL-029 and M9-OL-031 change with Part 4. The area rule "nothing here refuses to open a manuscript" is amended by RULING-71. ADR 0019's re-mint addendum #3 is superseded by Part 4.
