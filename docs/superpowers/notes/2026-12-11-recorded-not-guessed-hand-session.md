# Recorded, not guessed: the hand session (plan 1)

For Denver, on a dev build of branch `claude/recorded-not-guessed`. About 45 minutes. Each step has one thing to check. Words in *italics* are exactly what Maugham shows. Write down any step whose check fails, with its number.

**Why so many steps say ⌘S.** Maugham writes a chapter's history after 30 seconds without typing, or at once when you press ⌘S. A step that needs an edit already in the history says ⌘S, not "wait".

**What this tests.** Maugham now follows each paragraph by what you do to it, not by what its words look like. When it can't follow an edit, it falls back to matching words, as before, and counts that. Most steps check two things: a note stays on its paragraph, and the count goes up only where this script says it will.

## Before you start

1. Launch the dev build. Choose **New project ▸ Novel**, and name it *Hand Session*.
2. Choose **File ▸ Project Settings…** (⌘⇧,). Find the **Advanced** section. **Check:** it says *Identity fallbacks: 0*. Close the sheet. (If the number isn't 0, write it down. Each later step says how much it should go up from there.)
3. In the first chapter, type these eight lines (a heading, six `CUT TO:` and a last line) with the physical keyboard, pressing Return twice after each one:

   `INT. KITCHEN - NIGHT`
   `CUT TO:`
   `CUT TO:`
   `CUT TO:`
   `CUT TO:`
   `CUT TO:`
   `CUT TO:`
   `The kettle sings.`

   **Check:** you have eight paragraphs.

**How to put a note on a paragraph** (used throughout): select a word in it, choose **Edit ▸ Comment…** (⌘⇧K), type the note, and press Return. **How to see where a note is:** open **To resolve** (⌘1). Each note is listed under its paragraph's words. Clicking a note takes you to its paragraph.

**How to read the counter** (used throughout): **File ▸ Project Settings…** ▸ **Advanced**. The first line is *Identity fallbacks: N*. Under it there is one line per reason, for example *unsupportedAct: 2*.

## A. Typing

4. Put a note on each `CUT TO:` line, typing *one*, *two*, *three*, *four*, *five* and *six* as the notes, top to bottom. **Check:** To resolve lists six notes, each under a `CUT TO:`.
5. Click at the end of the **fourth** `CUT TO:` and type ` (SLOW)`. **Check:** in To resolve, note *four* sits under `CUT TO: (SLOW)`, and *five* and *six* are still under the two `CUT TO:` below it.
5a. Click at the end of the **fifth** `CUT TO:`, type ` (FAST)` and press ⌘S. **Check:** note *five* sits under `CUT TO: (FAST)`, and *six* under the last `CUT TO:` (before this build, *five* could move to the sixth). Press ⌘Z until ` (FAST)` is gone; *five* is under the fifth `CUT TO:` again.
6. Read the counter. **Check:** it has not gone up.
7. Type a whole sentence at the end of `The kettle sings.` with the keyboard, then press ⌘Z once. **Check:** the sentence you typed goes in one step (or in the steps macOS usually takes for typing). Notes *five* and *six* are still on the fifth and sixth `CUT TO:`.
8. Read the counter. **Check:** it has not gone up. (This is ⌘Z of typing in the real app, which the tests could not reproduce exactly.)

## B. A real input method, autocorrect, spelling, smart insert

9. Add an input method if you don't have one (System Settings ▸ Keyboard ▸ Text Input; for example Japanese Romaji, or hold a vowel key down for accents). In the paragraph `The kettle sings.`, type a word through it, choosing a candidate, for example `café` by holding `e`. Put a note on that paragraph first. **Check:** the note is still on that paragraph.
10. Turn on **Edit ▸ Spelling and Grammar ▸ Correct Spelling Automatically** (in the editor's menu). Type `teh ` at the end of a paragraph that has a note. **Check:** macOS corrects it to `the`, and the note stays on that paragraph.
11. Right-click a misspelt word (type `kitchn`) and choose the suggested spelling. **Check:** the note on that paragraph stays.
12. Double-click a word in the middle of a noted paragraph, press ⌘X, click between two other words of the same paragraph and press ⌘V. **Check:** macOS puts the spaces right (smart insert), and the note stays.
13. Read the counter. **Check:** it has not gone up since step 6.

## C. Split and join

14. Put the cursor in the middle of `The kettle sings.` (between `kettle` and `sings`) and press Return twice. **Check:** the note you put on that paragraph in step 9 is on the **first** half (`The kettle`); the second half has no note.
15. Click at the start of the second half (`sings.…`) and press Delete (Backspace) twice to join it back. **Check:** the paragraph is whole again and its note is on it.
16. The second and third `CUT TO:` carry notes *two* and *three*. Click at the start of the third `CUT TO:` and press Delete twice to join it onto the second, then press ⌘S (so the history is written before you look). **Check:** the joined paragraph keeps note *two*. Note *three* is no longer listed as open (it is in **Settled** at the foot of To resolve, archived). Plan 2 will move it onto the joined paragraph instead; for now archiving is expected.
17. Press ⌘Z. **Check:** the two paragraphs are back, and note *three* is open again under the third `CUT TO:`.
18. Read the counter. **Check:** it has not gone up.

## D. Undo of a deleted paragraph

19. Select the whole of the fifth `CUT TO:` paragraph (the one with note *five*) including the blank line after it, and press Delete, then ⌘S. **Check:** note *five* leaves the open list.
20. Press ⌘Z. **Check:** the paragraph is back in its place, and note *five* is open under it again.
21. Delete the same paragraph again, press ⌘S (so the deletion is in the history), and press ⌘Z. **Check:** the paragraph and note *five* come back again, even though the deletion had been written.
22. Read the counter. **Check:** it has not gone up.

## E. Cut, undo, paste

23. Select the whole fourth paragraph (`CUT TO: (SLOW)`, note *four*) with its blank line, and press ⌘X. Then press ⌘Z. **Check:** the paragraph is back, with note *four*.
24. Click at the end of the chapter, press Return twice and press ⌘V. **Check:** a second `CUT TO: (SLOW)` appears at the end with **no** note; note *four* stays on the original. (After an undo, a paste is a copy.)
25. Delete the copy you just pasted. Read the counter. **Check:** it has not gone up.

## F. Moving a paragraph

26. Cut and paste: select the first `CUT TO:` paragraph (note *one*) with its blank line, press ⌘X, click at the start of `The kettle sings.` and press ⌘V. **Check:** the paragraph is in its new place with note *one* on it, and the counter has not gone up.
27. Drag: select the whole paragraph `INT. KITCHEN - NIGHT` (put a note on it first, *heading*), and drag the selection below `The kettle sings.`. **Check:** the words land once, in the new place.
28. Read the counter. **Check:** it went up by **2**, with the line *unsupportedAct: 2* (or 2 more than before). Note *heading* is still open (not archived) and, because Maugham matched the words, sits on the dragged paragraph. (Dragging a `CUT TO:` instead may move its note to another `CUT TO:`: a drag is still matched by words, and look-alikes are what words get wrong.)
29. Two windows on one chapter: **expected to be unreachable.** A project has one window (opening it again from **File ▸ Open Recent** brings that window forward) and one chapter editor. Try it; if you do get the same chapter in two editors, drag a noted paragraph from one into the other and check the words land once, the note stays open, and the counter goes up by 2. Otherwise write "unreachable".

## G. The six `CUT TO:` case, again, by selecting and replacing

30. Double-click the word `CUT` in the third `CUT TO:` and type `SMASH`. **Check:** every note is still under the line it was on before (the `SMASH TO:` line keeps its own note), and the counter has not gone up.

## H. A to-do brought back

31. At the end of the chapter type `- [ ] Call the printer` as its own paragraph. **Check:** To resolve lists the to-do under **Mine** (⌘⌥T).
32. Delete that whole paragraph. **Check:** the to-do leaves the open list.
33. Press ⌘Z. **Check:** the paragraph is back and its to-do is **open** again in To resolve (not under Settled).

## I. Checkpoints

34. Press ⌘S (a checkpoint). Then move two paragraphs by cut and paste, add a new paragraph `A new line.`, and delete one paragraph that has a note.
35. Open the chapter's History (**View ▸ Pull Up History**, ⌃⌘H), find the checkpoint you just made, and press **Revert here…**. A sheet opens titled *Revert to “<the checkpoint's name>”*. Under **Scope**, choose **Document: <the chapter's title>**. **Check:** before you press anything, the sheet says what it will do, in this form: *Reverting will change N paragraphs, move M back, bring back 1, and remove 1 written since.* (only the parts that apply appear).
36. Press **Revert**. **Check:** the chapter is exactly as it was at the checkpoint: the two moved paragraphs are back in their places, `A new line.` is gone, and the deleted paragraph is back with its note open. A notice says *Reverted: N changed, M moved, 1 brought back, 1 removed.*
37. Open the **Edit** menu first. **Check:** its first item reads *Undo Revert to Checkpoint*. Press ⌘Z. **Check:** the chapter goes back to how it was just before the revert.
38. Whole project: press ⌘S again, change something, then **Revert here…** on that checkpoint with **Whole project** chosen, and press **Revert**. **Check:** the chapter goes back, and **Edit ▸ Undo** does **not** offer *Undo Revert to Checkpoint* (a whole-project revert can't be undone with ⌘Z). Note: the app does not say this on screen; only the guide does. Tell me if you think it should.
39. An empty checkpoint: make a new chapter, press ⌘S while it is still empty, type a paragraph in it, then **Revert here…** on that checkpoint with **Document: <that chapter>**. **Check:** instead of a promise, the sheet says *Can't revert <the chapter's title>: the checkpoint holds none of its text.*, and pressing Revert changes nothing. (Whether a revert to a truly empty chapter should be allowed is your call; this is what ships now.)

## J. Restore after a lost paragraph (two Macs)

This needs two Macs on the project, A and B, syncing through iCloud.

40. On Mac A, in the *Hand Session* chapter, add a paragraph `Alpha.`. Put a note on it. Ask Claude in Claude Desktop to translate that paragraph into Spanish (*"translate the paragraph that starts Alpha in Hand Session into Spanish"*). Wait until Mac B shows `Alpha.` with its note. **Check:** on Mac A, **View ▸ Read In ▸ Spanish** (⌃⌘L) shows a Spanish version of `Alpha.`; switch back to the source language.
41. Turn off Wi-Fi on Mac B. On Mac A, type ` one` at the end of `Alpha.` and press ⌘S. On Mac B, type ` two` at the end of `Alpha.` and press ⌘S, then delete the whole `Alpha. two` paragraph and press ⌘S again. (Each ⌘S puts that edit in the history before the next, which is what this case needs.)
42. Turn Wi-Fi back on on Mac B and wait for both Macs to settle (about a minute). **Check:** on Mac A, To resolve shows under **From Maugham** *This paragraph left the page and Maugham can't say why.* with the words `Alpha. one`, and the line at the top of the chapter says *A paragraph here left the page and Maugham can't say why.* (If instead the paragraph is still on both pages, or a *Changed on two devices* note appears, write down which; the timing did not give this case.) **Known gap, not new:** if instead `Alpha. one` is on neither page and in no note at all, that is a gap the tests already record as expected (a replaced version whose paragraph the other Mac removed); write it down, but it is on the list.
43. On Mac A, press **Restore** on that row, twice quickly. **Check:** `Alpha. one` comes back **once**, in the place it was, with its note open and its Spanish translation attached (⌃⌘L shows it).
44. Press **Restore** again if the row is still there. **Check:** it says *These words are on the page again.* and nothing is added.
45. Press ⌘Z. **Check:** the restored paragraph is taken out again.

**Recovered History** (History's *Recovered history* sheet, with **Restore** and **Restore All**) appears only after a damaged history file has been set aside and later reads again. There is no simple way to make one by hand. If you ever see it, check that **Restore** puts the paragraph back once, in its place, with its notes, and that ⌘Z takes it out.

## K. Edit Anyway with a companion (two Macs)

**This needs a book that records who started each chapter.** Every chapter made by this build or any build since late September records it, in a book whose **Project Settings ▸ People & Devices** lists you with both Macs. A chapter made before then, or a book whose People & Devices list is empty, does not: there Mac B never locks, and opens the chapter by matching words (step 47's second case).

46. On Mac A, make a **new** chapter and paste in about twenty lines of a screenplay that repeats `CUT TO:` several times. Press ⌘S (so the history holds the words; the file Edit Anyway reads names paragraphs only once they are in the history), then wait until the chapter appears on Mac B.
47. On Mac B, open that chapter as soon as it appears. If it opens locked, it says *This chapter's history hasn't arrived from your other device yet.* with **Edit Anyway** beside it. Press **Edit Anyway** and type a word in the last line. If it opens normally, either its history arrived first, or the book does not record starters (see above); say which you think, and carry on: in that case some *This paragraph may appear twice.* rows at step 48 are expected today (your ruling that this is acceptable for now in a screenplay).
48. Wait for the history to arrive on Mac B (it unlocks and syncs). **Check:** after Edit Anyway, To resolve shows **no** *This paragraph may appear twice.* rows for that chapter, and your typed word is still there.

## K2. The same edits crossing (two Macs)

48a. On Mac A, add two short paragraphs `Beta.` and `Gamma.` to the *Hand Session* chapter and wait for them on Mac B. Turn off Wi-Fi on Mac B.
48b. On Mac A: type `, again` before the full stop of `Beta.` and press ⌘S; then the same in `Gamma.` (no ⌘S). On Mac B: the same in `Gamma.` and press ⌘S; then the same in `Beta.` (no ⌘S). Wait 30 seconds on both.
48c. Turn Wi-Fi on on Mac B and wait for both to settle. **Check:** on both Macs, `Beta, again.` and `Gamma, again.` each appear **once**. (On main before this build, one of them appeared twice, with no note: confirmed by a test, 2026-12-13.)

## L. The counter, at the end

49. On each Mac, read **File ▸ Project Settings… ▸ Advanced**. Write down the total and every reason line.

**What the reasons mean:**
- *unsupportedAct* — a drag that moved text inside one chapter (2 per drag). Expected from step 28.
- *staleBaseline* — ⌘Z after another device's changes arrived, or after Maugham replaced the text itself. A few are normal on two Macs.
- *noReport* — text changed with no record of the edit. Should be 0 after this session.
- *inconsistent* — Maugham's record of an edit didn't add up. Should be 0.
- *parserDisagrees* — should be 0.

A number other than these expected ones means Maugham guessed where it should have known. Send me the numbers and the step where the counter went up unexpectedly.
