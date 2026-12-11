# Recorded, not guessed — design

Date: 2026-12-11. Status: draft for Denver's approval.
Evidence: `docs/superpowers/notes/2026-12-11-identity-census.md` (the audit), `docs/superpowers/notes/2026-12-11-edit-range-ids-spike.md` (the prototype; code on branch `spike/edit-range-ids`, commit db1e2104), issue #169 and its spike branch `spike/passage-identity-169`, issue #163.

## Why

Maugham decides which paragraph is which, and what order they are in, by comparing words after the fact. The editor knew exactly what the writer did and passed on only the chapter's whole text. With look-alike lines the comparison guesses wrong, the page still reads correctly, and the wrong guess is written into history as if the writer had done it.

What a writer sees today:

- Six `CUT TO:` lines; rewrite the fourth. The note on the fifth moves to the sixth, and the sixth is recorded as deleted on every device.
- Join two paragraphs: the absorbed paragraph's notes are archived. RULING-13 says they follow the text, marked stale. Which paragraph survives is a coin flip.
- ⌘Z after deleting a paragraph, or moving one by cut and paste: it returns as a new paragraph; notes archived, translation cut loose.
- A checkpoint revert restores words but not order, and leaves paragraphs written since (#163).
- After Edit Anyway in a screenplay, 3–8% of copied lines raise "may appear twice".

## The principle

**Identity and order are recorded at the moment of the act. A guess from words is a named fallback; it is marked as a guess in history, never recorded as the writer's act, and it tells the writer.**

## Goals

1. A paragraph keeps its identity through every edit the writer makes in the editor; notes, translations, tasks and history stay with the paragraph the writer meant.
2. Anything restored comes back as itself, in its place.
3. Notes follow the text through joins and splits on every device (RULING-13 in full).
4. Where Maugham must still guess, the writer is told and nothing is recorded as their act.
5. A suggestion changes only the occurrence it was written against.
6. Two devices rearranging one chapter while apart is told, not silently settled.
7. Edit Anyway reuses the real paragraph identities when it can.

## Non-goals

- No change to the manuscript files on disk (clean `.md` / `.fountain`, ADR 0019).
- No rebuild of the manuscript as immutable slices: the #169 spike showed small recorded facts decide the same cases.
- MCP still never writes manuscript text.
- Existing books do not change on upgrade: lines already in a log are read by the rule they were written under.

## Anti-goals

- A new rule that is right for the common case and silently wrong for a rare one. Rare cases fall back and tell.
- Typing that feels slower.
- A new in-between state with no written lifecycle (see "How this is kept safe").

## Approaches considered

1. **Record the edit at the editor's door (chosen).** The editor hands over each committed edit (where, what replaced what, and which act: typing, Return, join, paste, cut, undo, redo). Identity is chosen from that. The prototype reproduced the text from these reports in 206 of 206 edits and was right wherever the word-matcher is wrong, except five acts that each need one more fact the editor can supply.
2. **A better word-matcher.** Rejected: no comparison of words can tell two identical lines apart, and it would still record guesses as facts.
3. **Immutable slices for the whole manuscript (#169's first proposal).** Rejected: a new stored format and the largest compatibility cost, and the spike found a compact record matched it on every decision tested.

## What the writer gets

### 1. Identity follows the edit

- **Typing, deleting, select-and-type, Replace One, accents, smart quotes, menu insertions:** the paragraph touched keeps its identity; every other paragraph is untouched by position, never by words.
- **Split** (a blank line made inside a paragraph): the first half keeps the identity; the second half is new. *(My call; the prototype's convention.)*
- **Join:** the upper paragraph survives and absorbs the lower. *(My call.)*
- **Undo and redo:** the paragraphs come back as themselves.
- **A pasted copy:** always new, wherever it is pasted. This replaces the look-alike counting rule accepted on 2026-12-08.
- **Move by cut and paste:** Maugham puts a one-use marker on the clipboard with the cut; the first paste of it carries the paragraph's identity, a second paste is a copy.
- **Move by drag:** carries identity if the hand session shows the editor reports it reliably; otherwise it is a fallback that tells.
- **A line emptied and retyped in place:** keeps its identity while the caret stays on it.
- **Words typed at a paragraph's start and then split off:** the paragraph's earlier words keep the identity; the new words are the new paragraph.
- **Replace All in the find bar, project-wide Replace, link renames, figure relabels, statement edits:** each hands over the exact places it changed and goes through the same door.
- **Every edit is checked:** if what the editor reported does not reproduce the text exactly, that edit uses the fallback.

### 2. The fallback tells

The word-matcher stays for edits that arrive with no usable report. When it runs and its answer could have moved something attached (a note, a translation, a task) between look-alike paragraphs, that item is marked stale with the reason "Maugham had to guess where this belongs." *(Wording is Denver's to confirm.)* If the fallback's answer leaves a paragraph out, the paragraph has to leave (a history that kept it would show it twice on every other device), so the removal is written, marked as a guess, told the same way, and undoable. *(My call; found in the builder check. Until plan 2 adds the mark, plan 1 writes today's plain removal; nothing ships between the plans.)* Maugham keeps a count of fallback runs by reason (counts only, never words), readable after release.

### 3. Restored as itself, in its place

- **Checkpoint revert of a chapter** (Denver, 2026-12-11: "the whole point of a checkpoint restore is it restores the state and words as they were then"): words, order and which paragraphs are in the chapter all return to the checkpoint. Paragraphs written since leave the page; History can bring them back. The preview says what will happen, for example "3 paragraphs written since will be removed, 2 moved back, 5 changed". Notes on what leaves follow the existing travel rules (RULING-26/28/57). Closes #163.
- **Reverting one paragraph** changes only that paragraph; if it had left, it returns after the nearest paragraph that stood before it at the checkpoint.
- **The safety net's Restore and Recovered History** bring the paragraph back under its own identity where it stood, so its notes and translation are still attached.
- **Notes come back with the paragraph.** Today a pause archives the notes of a paragraph that has left, with a signed line. Whenever a paragraph returns as itself (undo, a move's paste, an emptied line retyped, Restore, a revert), the notes archived for that departure are reopened by the same act. *(My call; the reopen is Maugham's own, in RULING-25's shape. Its lifecycle is: created by the archive at a departure, ended by the return or left standing if the paragraph never returns.)*

### 4. Notes follow joins and splits everywhere

History gains a record of "this paragraph was joined into that one" and "this paragraph was split here". On every device, the phone and MCP:

- at a join, the absorbed paragraph's notes move to the survivor, marked stale;
- at a split, a note on words that went to the second half follows them, marked stale; a note on the whole paragraph stays with the first half.

**Translations** *(my call)*: no translated words are cut loose. At a join the absorbed paragraph's translation is appended to the survivor's, marked stale for the translator to rework. At a split the whole translation stays with the first half, marked stale; the second half starts with none, because Maugham cannot know where the translation divides.

**A split or join against another device's edit** *(my call, except the join case below)*: if another device edited a paragraph this device split, the existing "changed on two devices" note is raised and holds the other device's whole version (RULING-70 as it stands).

**A join against another device's edit (Denver, 2026-12-11: the join wins).** This device joins Q into P; another device, not having seen the join, types in Q. Q stays absorbed and does not come back as a paragraph. The other device's version of Q becomes a "changed on two devices" note on P, holding those words to use or discard. This is a stated exception to RULING-68's "an edit you had not seen brings a deleted paragraph back": a join is not a deletion, because Q's words are still on the page inside P. Nothing is lost: the newer typing is in the note.

### 5. A suggestion changes the right occurrence

Each note on a passage carries a small signed record of where its words went (the compact record from the #169 spike). Accept writes only at the verified occurrence. If the words were rewritten, or the record cannot place them, Accept does not write: it asks the writer to choose the target.

*(My calls, from the builder check.)* A suggestion written before this release has no record and keeps today's behaviour exactly (it changes only an exact match, and a stale one asks first). A suggestion Claude creates from a quote starts its record at the occurrence found when it was created. On the phone, Accept uses the record when there is one; choosing a target is Mac-only: "To choose where this goes, open this on a Mac."

### 6. Two rearrangements are told

An order change records the arrangement it started from. When two devices rearranged the same chapter while apart, the newer still stands, and Maugham raises a note: "The order of this chapter was changed on two devices." with Show and Use The Other Order. *(Wording and the two buttons are my proposal.)*

*(My calls, from the builder check.)* A rearrangement means the relative order of paragraphs both devices hold was changed on both sides. Adding, splitting, joining or deleting paragraphs is not one, and neither is a checkpoint revert or a rewind. The note belongs to the chapter, not to a paragraph, and shows in From Maugham and the quiet line. The phone shows it and says "To use the other order, open this on a Mac."

### 7. Edit Anyway reuses identities

Whenever a device writes a chapter's clean file it also writes, under `.maugham/`, a small per-device companion: the paragraph identities in order and a fingerprint of the file. Edit Anyway uses a companion whose fingerprint matches the file and gives every paragraph its real identity, so nothing needs matching. With no matching companion it falls back to today's word matching and "may appear twice".

## Constraints

- **Format change, paired release.** Parts 4, 5 and 6 and the "guess" mark add records older builds cannot honour: schema 13, raised at open as 11 and 12 were; Mac and iPhone ship together (expected v0.52.0 and phone-v0.20.0).
- **The phone** reads every new record. Its own editing stays as it is unless the plan finds it can use the same door cheaply.
- **Speed.** Choosing identity must cost no more per keystroke than the matcher does today on a 300 KB screenplay, measured in a Release build.
- **Privacy.** No manuscript words in logs or counters.
- The project's tripwires and area rules apply; the editor binding is fragile (tripwires 2, 3, 6, 7) and the new door must not add observable state to it.

## How this is kept safe

This area has produced a serious defect in almost every milestone, because a wrong answer looks right, guesses were recorded as facts, the tests shared the code's assumptions, one rule lived in several places, and short-lived in-between states interacted.

1. **The generator first.** Before each part is built, its acts (join, split, move, undo, restore, revert, rearrange, each at every awkward moment: unsaved, mid-sync, after a crash) are added to the generated-history suite, with counters proving each combination ran.
2. **An independent answer.** Each act now says what the writer did, so a small separate model computes what the page, the notes and the order should be; the app is compared with it. The model shares no code with the app's merge.
3. **One door per fact.** One function chooses identity, one builds removals, one builds order changes, one builds join and split records; a census fails the build if a second appears.
4. **No in-between state without a lifecycle.** For any state that exists only for a while (the held identity of an emptied line, an unconsumed cut marker, an owed adoption), the plan states who creates it, who ends it, and what every other feature does meanwhile. Prefer designs with none.
5. **Guesses are never facts.** A fallback's result is marked as a guess in history.
6. **Every fix in this area gets its own re-review; reviewers deliver a failing test.**
7. **Before tagging:** a scripted half-hour hand session on a dev build (physical keyboard, a real input method, system autocorrect, drag-move, the six `CUT TO:` case, a join and a split with notes, a two-device rearrangement), and a read of the fallback counter.

## Shape of the build

One milestone, landing on main as each plan finishes, nothing tagged until all three are done and hand-tested.

- **Plan 1 — the door (Mac, no format change):** parts 1 and 3, the companion file (7), the fallback counter.
- **Plan 2 — the records (schema 13, Mac and phone):** parts 2's guess mark, 4 and 6.
- **Plan 3 — occurrences:** part 5.

Plans 2 and 3 are written after plan 1 is built.

## Left to the builder

- How the editor's reports reach the document without adding state to the binding.
- The exact shape of the new records and of the companion file.
- How drag-move, system autocorrect and undo after a merge are handled once observed; until shown exact they fall back and tell.
- Where each count and census lives.

## Calls I made for Denver to confirm

1. First half keeps identity at a split; upper paragraph survives a join.
2. A pasted copy is always new (replaces the 2026-12-08 counting rule).
3. The stale reason "Maugham had to guess where this belongs."
4. The order note's wording and its two buttons.
5. Reverting one paragraph that had left returns it after its nearest earlier neighbour.
6. Schema 13; versions v0.52.0 and phone-v0.20.0.
7. A fallback's removal is written, marked as a guess, told and undoable.
8. Notes archived when a paragraph left are reopened when it returns as itself.
9. Translations: appended and stale at a join; kept whole with the first half at a split.
10. What counts as a rearrangement; the order note is the chapter's; the phone shows it without the button.
11. Suggestions with no record keep today's behaviour; choosing a target is Mac-only.

Decided by Denver, 2026-12-11: a checkpoint revert restores words, order and membership as they were; joins are recorded properly now (paired release); all of parts 5, 6 and 7 are in; a join wins over another device's unseen edit to the absorbed paragraph, which is held in a note; no week-long side-by-side run, a scripted hand session and the fallback counter instead.
