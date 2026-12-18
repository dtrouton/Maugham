# Recorded, not guessed — design

Date: 2026-12-11. Status: approved by Denver 2026-12-11; plan 1 built (branch `claude/recorded-not-guessed`, unmerged).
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

*Not built: dropped on merit, 2026-12-17 (RULING-79); see "Not built, on merit" below.*

Each note on a passage carries a small signed record of where its words went (the compact record from the #169 spike). Accept writes only at the verified occurrence. If the words were rewritten, or the record cannot place them, Accept does not write: it asks the writer to choose the target.

*(My calls, from the builder check.)* A suggestion written before this release has no record and keeps today's behaviour exactly (it changes only an exact match, and a stale one asks first). A suggestion Claude creates from a quote starts its record at the occurrence found when it was created. On the phone, Accept uses the record when there is one; choosing a target is Mac-only: "To choose where this goes, open this on a Mac."

### 6. Two rearrangements are told

*Not built: dropped on merit, 2026-12-17 (RULING-79); see "Not built, on merit" below.*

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

- **Plan 1 — the door (Mac, no op-log format change, schema 12; the local pending file gained fields. Once, after the update: a pending file left by 0.51.1 (a crash under it, then this version opens the chapter) has none of them, so its unsaved typing is recovered but a paragraph deleted or moved just before that crash may be back as it was, with or without another Mac):** parts 1 and 3, the companion file (7), the fallback counter.
- **Plan 2 — the records (schema 13, Mac and phone):** parts 2's guess mark, 4 and 6.
- **Plan 3 — occurrences:** part 5. *Dropped on merit, 2026-12-17 (RULING-79).*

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

## Built (plan 1)

Plan 1, "the door", is built on the Mac on branch `claude/recorded-not-guessed` (unmerged, unreleased; no op-log format change, schema 12; the local pending file gained fields. Once, after the update: a pending file left by 0.51.1 (a crash under it, then this version opens the chapter) has none of them, so its unsaved typing is recovered but a paragraph deleted or moved just before that crash may be back as it was, with or without another Mac). The milestone ships whole after plans 2 and 3. **Two things the release must say** (the fold guard's review, N4): a checkpoint revert or rewind made on v0.51.x over words another device had not yet sent shows a "changed on two devices" note once this update reads it (the fold now judges such a line as it judges a Reopen & Revert; an older build shows none), and the release is paired, Mac and iPhone together, though the schema stays 12, because the phone folds through the same MaughamCore and an un-updated phone would show the revert's words with no note, the other words in History only. Rulings: RULING-74 (#163), RULING-75 (the join wins, not built), RULING-76 (this design), RULING-77 (screenplay "may appear twice"). Claims: M9-OL-042 to -061, M4-RW-044 to -047.

**Part 1, identity follows the edit, as designed, with these specifics:**
- The door is `Document.recordCommittedEdit(_:from:)` plus `noteEditIdentity(_:from:)`; the next `setFullText` asks `ParagraphEditIdentity.choose` (MaughamCore). The manuscript and statement editors report; a census fails a third surface. The door adds no observable state to the editor binding.
- Split keeps the first half; join keeps the upper paragraph. A join is recorded only when a character of the lower paragraph survives in the upper; a paragraph whose characters all go is removed, not absorbed (lead's ruling, M9-OL-043).
- A paste of copied text (not a cut's first paste) with nothing selected is new. Typing or pasting over a selection keeps the first replaced paragraph's identity, up to the replacement's first paragraph break, so typing "\n\nx" over a whole paragraph at its start keeps that paragraph's id (lead's ruling, M9-OL-044). The 2026-12-06 counting rule now runs only inside the fallback.
- Cut and paste is a move through a one-use token on the pasteboard (`CutMarker`); a second paste, or a paste from another app, is a copy. A cut in one view pasted in another view of the same document is a move.
- Undo and redo replace exactly their AppKit group's range and are chosen; an undo after a merge or any outside render falls back (`staleBaseline`).
- **Words typed at a paragraph's start, then split off, are the new paragraph, however the typing was broken** (whole-branch review I2; once a deviation parked for Denver, no longer one). What was typed stays typed until the page changes outside the editor: a typo fixed by arrowing back, a paste, a click away and back, undo or redo of part of the line, and a flush leave it so (the burst lives across them), and another device's merge mid-typing carries it into every paragraph the merge left word for word. Each typing run is older than the next, so a line typed above a paragraph typed earlier in the session splits off as new too: of two halves holding only typed words of one paragraph, the one typed first keeps it. The paragraph's id and notes stay on its old words. One case keeps today's choice, owed to plan 2: two windows on one document, one typing into the run the other broke (the upper half keeps the id, l4).
- **Deviation: drag-move falls back.** A drag within one view is reported as unsupported at both halves and counted (`unsupportedAct`, twice per drag); so is one between two views of one document, which the app cannot show today (one window per project, one manuscript editor in it). A copy-only drag is a paste. A move dropped in another document is exact.
- Non-editor writers (project Replace All, link renames, figure relabels, statement edits) report exact ranges or `.inPlace` (lead's ruling, M9-OL-046); an `.inPlace` report that changes the paragraph count or could move a boundary falls back.
- Speed, measured on a 300 KB screenplay: door 21.3 ms against the matcher's 23.2 ms per keystroke's `setFullText` in an optimised build (ratio 0.92). The build kept the test target's debug conditions, so the ratio is fair and the absolute figures are not a pure Release build's. The gate pins the ratio at or under 1.25.

**Part 2, the fallback, counts only (as planned).** Each fallback is counted by reason (`noReport`, `inconsistent`, `staleBaseline`, `parserDisagrees`, `unsupportedAct`) per device in `.maugham/identity-fallbacks.<device>.json`, shown in Project Settings ▸ Advanced as "Identity fallbacks: N" with one "<reason>: n" line each. No guess mark, no stale reason and no telling: plan 2. A fallback's removal is today's plain removal.

**Part 3, restored as itself:**
- ⌘Z of a deletion, a cut and its paste, and an emptied line retyped bring the paragraph back under its own id with a `restored` mark, before or after a flush, through a crash; the notes its deletion's sweep archived reopen on every Mac, each Mac answering its own sweep's archives. Another device's newer words to the paragraph, typed or put back by a revert or rewind, stand over a return or a move, and nobody is told (lead's ruling, M9-OL-048). The fold holds off any change of no visible words over words its writer had not seen (a restatement, or markup alone, such as an anchor): its markup does not land, it lapses nothing, and the `restored` mark is not read.
- **A checkpoint revert or a rewind (or the ⌘Z of either) over words its Mac had not seen stands, and those words wait in a "changed on two devices" note** (the lead's ruling, 2026-12-13, M9-OL-059): the fold judges a told-rule restore line as it judges a Reopen & Revert, and a paragraph the restore brings back carries the words its Mac last saw as its prior. Over words the Mac had seen nothing is told; Use The Other on the note puts the other words back and ends it. **For Denver:** where the reverting Mac's page already equals the checkpoint, the revert writes nothing, and the other Mac's unseen typing stands on both, untold (pinned as today's behaviour). A sweep archive written by a retired Mac, one that lost permission, or one on an older build stays archived everywhere: each Mac answers only its own sweep's archives (for Denver).
- Checkpoint revert (RULING-74, #163) goes through the chapter's `Document` (an open one, or a closed piece held for the revert) and writes one restore line carrying the checkpoint's order, witnessed removals and `restored` marks. **Deviation:** departed paragraphs return on that one line, not through `returnParagraph`. The sheet's sentences are the lead's wording (M4-RW-047): "Reverting will change N paragraphs, move M back, bring back K, and remove J written since." (plus "and archive N notes on them."), "Nothing to revert: the text is as it was then.", and after: "Reverted: N changed, M moved, K brought back, J removed." One ⌘Z ("Revert to Checkpoint") for an open chapter; none for a closed piece. **Deviation:** a whole-project revert registers no ⌘Z (lead's ruling, M4-RW-045). **Deviation:** a revert to a checkpoint holding none of the chapter's text is refused, "Can't revert <chapter>: the checkpoint holds none of its text." (M4-RW-046; the lead recommends allowing a truly empty chapter, Denver's call). RULING-58's clause "a manuscript revert never removes a paragraph" is overtaken in part (the lead's reading, for Denver to confirm).
- **Deviation: reverting one paragraph is not built.** No Mac surface offers `Restore.Scope.paragraph`; it stays as it was.
- The safety net's Restore and Recovered History's Restore return the paragraph as itself after the nearest recorded predecessor that still stands, with notes, translation and to-do. Each press is its own ⌘Z; overlapping presses set it down once. It returns as a new paragraph where the id still stands, was never this document's, or has no trusted creation line (lead's ruling, M9-OL-050). The placement rule (the nearest recorded predecessor that stands, read off the order lines alone; the chapter's end if none) and the sheet's words ("Restore", "Restore All", "Restored", "This Mac may not change this text, so nothing was restored.", "Open the document to restore") are the lead's, for Denver to confirm (M9-OL-049).
- A returned to-do reopens through a `.taskStatusChange` stamped `.paragraphDeleted`, which this build reads as clearing the status override; an older build reads it as a set of the markup's status (lead's ruling, M9-OL-041).

**Part 7, the companion: written, not yet used (owed to plan 2).** Every autosave writes `.maugham/render-ids/<docId>.<device>.json` beside the clean render: an id per paragraph whose words the log already holds (otherwise nil), with the render's SHA-256; `Bootstrap.run(suppliedIds:)` can mint under such ids, and several devices' companions combine entry by entry (lead's ruling, M9-OL-052). **Edit Anyway does not use it** (`Document.editAnywayUsesTheCompanion`, off; the whole-branch review's I1, M9-OL-060): the other Mac's log reaches this Mac file by file, in any version, and where it arrives missing the line that wrote a named paragraph's words, the re-mint fold reads the reused id as the original's own and does not apply the copy's words, so the page fell back to older words with only the safety net to say so. The fold cannot apply them instead: a released build's reused anchor (a v0.50 or later Mac opening an anchored `.md` with no log) whose words the original never showed would then put that stale snapshot over newer words, silently (pinned in Core). So Edit Anyway mints fresh ids as before plan 1 and the words-only matching says "may appear twice" until the history is whole. Plan 2 owes a way for a re-mint to tell a companion's ids from a released reused anchor, then the switch. A companion that matches nothing is not counted as a fallback.

**Found while building:**
- **Fixed in plan 1:** a checkpoint revert or rewind over words its Mac had not seen overwrote them silently (they were in History only). Found by the fold guard's review (I2); fixed in 43c4a603 (M9-OL-059).
- **Ruled by Denver, 2026-12-17, built in the close-out (piece B):** taking off a paragraph that holds a "changed on two devices" note keeps the note (it says "This paragraph was deleted since.", Keep This only), so the other words are told, not left in History only. A paragraph a guess or a join took off is not covered: a join's words are told on its survivor (piece A), and a guess is the fallback's, not the writer's.
- **Fixed in plan 1:** a crash while a paragraph that carries a note had never been flushed lost that paragraph, its words and its note, at recovery: the recovery burst's `created` marks read `givenText`, which counted the note's own line. Found by the generated door histories (seed 11011), confirmed on main 0071d65b (it predates the branch), fixed in plan 1 (commit 4a800411: `givenText` counts only the lines that move the prose), pinned by `NotedUnflushedParagraphTests`.
- **Removed for door typing, owed for the fallback:** two Macs making the same edits to two short paragraphs in crossed order show one paragraph twice, silently (the word matcher's bigram margin). Confirmed on main 0071d65b by running the repro, 2026-12-13. Through the door the same acts keep both ids (M9-OL-056; `CrossingIdenticalEditsTests`, the generator's crossing edits); a write that reaches the fallback (unreported, or a door write that falls back, such as a redo after another Mac's change) still shows it twice untold (M9-OL-058, owed to plan 2, "the fallback tells").
- **Fixed in plan 1:** a stale pending file read as current took another Mac's paragraph off the page at a reopen. Found by generator seed 11010, confirmed on main 0071d65b, fixed 92bfca19 (and widened in fix round 2: a stale file is rebased from the order it took in, keeping unsaved moves and deletions; and in the wrap-up: the rebase counts every paragraph the writer typed in as edited, as a live merge does, so another Mac's deletion that never saw the typing no longer takes the paragraph out with the words beside an unsaved move, deletion or new paragraph, the last of which predates the branch by the review's reading of main 0071d65b's same arm (not run there); and a deletion made during a burst's append survives a crash there), pinned by `PendingSawEveryLineTests`, `PendingReturnRecoveryTests`, `StaleRecoveryWrapUpTests` and the generator's stale-mirror act (M9-OL-057).

**The generator.** `ToldNotSilentPropertyTests` gains the `doorActs` shape: split, join, cut→paste move, ⌘Z of a deletion, checkpoint revert and its ⌘Z, and Restore, each unsaved, under a sync and after a crash, with counters proving all 18 pairs ran. In about a third of its histories both Macs own two paragraphs and make door edits to them, two identical edits crossing included; in about a third a checkpoint outlives a merge, so a revert meets the other Mac's lines. Its oracle checks identity: every note placed on a paragraph is open on that paragraph afterwards on every Mac, live and after every Mac reopens (a note on a paragraph both Macs edited is not followed, and only such a paragraph's replaced-version notes are allowed), and a note whose paragraph the writer took off is open on no paragraph. Once per door history a revert meets words its Mac had not seen, and both Macs must show the note holding them (half the time the reverting writer presses ⌘Z, and the note stays). Every reopen gives the page it closed on, and once per door history a stale autosave mirror meets another Mac's line, in five variants (typing, an unsaved move, an unsaved deletion, a Restore, a ⌘Z return), each counted; a revert's, its ⌘Z's and a rewind's line, read cold, give the page's words and order; Restore lands at its recorded place. The class's budget, 15.6 s of CPU and 24 s by the wall clock, is asserted only when the class runs alone (`test.sh only`, which `test.sh full` runs as its last step, so both are enforced before every merge and tag); inside the parallel gates, CI included, it prints its figures and asserts nothing (in a shared worker the process's CPU time bills other classes' leftovers and contention, and flipped red once at 16.51 s for a class that takes 8.67 s alone): the lead's ruling, for Denver to confirm. The older shapes run 10 histories each, not Denver's confirmed 20 (at 20 the class run alone measured 15.83 s of CPU and 22.5 s; at 10, 8.5 s and 13.1 s): the lead's ruling, for Denver to confirm. The door shape runs 12.

## Built (plan 2a and the close-out)

Plan 2a, "the records", and its close-out are built on the Mac and the phone on the same branch (unmerged, unreleased; schema 13, order rule 5; ships as v0.52.0 with phone-v0.20.0, a paired release). A join, a split, Edit Anyway's reused ids, the fallback's guesses and each order line's starting order are written on the line, so every device reads them instead of re-guessing. **A join wins** over another device's unseen edit to the absorbed paragraph, and that edit's words are told in a "changed on two devices" note on the survivor (Mac, phone, MCP; Keep This only) (RULING-75, M9-OL-064). **Notes follow a join or a split** to where the words went and read Stale, "joined", "split" or "guessed" (RULING-13, M9-OL-065). **An addition or a deletion no longer undoes another device's move** (M9-OL-066); a return to its old place is a placement, a paste elsewhere a move. **The fallback marks its guesses**, and "may appear twice" shows only where a delivery both left an id out and paired or minted one (M9-OL-058). **Edit Anyway reuses the companion's ids** and vouches for their words, order and membership, with three named differences while history arrives in part (M9-OL-053, M9-OL-060). A deletion that stood down is spent (RULING-78, M9-OL-062). A "changed on two devices" note outlives its paragraph's deletion and says "This paragraph was deleted since." (Denver, 2026-12-17; M9-OL-068). Schema 13 makes an older Mac or phone refuse the raised book (M9-OL-067). Accepted limits are listed in RULING-79.

## Not built, on merit (2026-12-17)

Denver reset the scope on 2026-12-17 (RULING-79): one writer moving between devices with iCloud lag, collaborators rare; the floor is that another person's words are never lost silently, and nothing is built above it. Dropped: the notes and buttons for two rearrangements colliding (part 6; the collision derivation was removed with them, and the later rearrangement stands, untold); the rest of plan 2b (a second verb on held notes, chapter-scoped notes, guessed-removal notes with Restore, translation and to-do follow-through); and plan 3, a suggestion's occurrences (part 5).
