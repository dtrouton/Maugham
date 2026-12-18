# Recorded, not guessed: the hand session (plan 2a)

For Denver, on dev builds of branch `claude/recorded-not-guessed` on two Macs (A and B) and the iPhone, all on one book that syncs through iCloud. About 40 minutes. Each step has one thing to check. Words in *italics* are exactly what Maugham shows. Write down any step whose check fails, with its number.

**Why so many steps say ⌘S.** Maugham writes a chapter's history after 30 seconds without typing, or at once when you press ⌘S. A step that needs an edit already in the history says ⌘S, not "wait".

**"Apart" and "together".** *Apart* means: turn off Wi-Fi on Mac B (and leave the iPhone's book closed). *Together* means: turn Wi-Fi back on and wait about a minute, until both Macs show the same page.

**How to put a note on a paragraph:** select a word in it, choose **Edit ▸ Comment…** (⌘⇧K), type the note, press Return. **How to see Maugham's notes:** **To resolve** (⌘1), group **From Maugham**.

## Before you start

1. Update both Macs and the iPhone to this build. On Mac A, open the book. **Check:** Mac B and the iPhone still open it after they are updated. (An older build would refuse it: this build raises the book to schema 13.)
2. On Mac A, make a new chapter *Hand Two* and type four paragraphs, pressing Return twice after each: `One.`, `Two.`, `Three.`, `Four.`. Press ⌘S and wait until Mac B shows them.

## A. A join over an edit the other Mac hadn't seen

3. Put a note *on two* on `Two.` and wait until Mac B shows it. Go apart.
4. On Mac B, type ` From B.` at the end of `Two.` and press ⌘S.
5. On Mac A, click at the start of `Two.` and press Delete (Backspace) twice, joining it onto `One.`. Press ⌘S.
6. Go together. **Check, on both Macs:** the chapter shows `One.Two.` (the join stands) and `Two. From B.` does **not** come back as its own paragraph. To resolve ▸ From Maugham shows a *Changed on two devices* note on the joined paragraph holding `Two. From B.`, with **Keep This** only. Note *on two* sits on the joined paragraph, marked *Stale*.
7. On the iPhone, open the book's Annotations ▸ *Hand Two*. **Check:** the same note under From Maugham, *Changed on two devices*, holding `Two. From B.`.
8. In Claude Desktop, ask: *"List the notes on Hand Two."* **Check:** Claude lists a note from Maugham holding `Two. From B.`.
9. On Mac A, select `From B.` in the note and copy it (it can be used by hand), then press **Keep This**. **Check:** the note leaves the open list on both Macs and stays gone after you quit and reopen.
10. Press ⌘Z on Mac A until the join is undone. **Check:** `One.` and `Two.` are separate again.

## B. Typing over a paragraph, then deleting it

11. Go apart. On Mac B, type ` Bee.` at the end of `Three.` and press ⌘S.
12. On Mac A, type ` Ay.` at the end of `Three.` and press ⌘S. Then select the whole `Three. Ay.` paragraph with its blank line, press Delete and press ⌘S.
13. Go together. **Check, on both Macs:** the paragraph stays deleted. To resolve ▸ From Maugham shows a *Changed on two devices* note holding `Three. Bee.` and saying *This paragraph was deleted since.*, with **Keep This** only. The iPhone shows the same note with the same line.
14. Press **Keep This**. **Check:** the note goes, on both Macs and the iPhone.

## C. ⌘Z of a restore

15. On Mac A, press ⌘S (a checkpoint). Move `Four.` above `One.` by cut and paste, type a new paragraph `Five.` at the end, and delete `Two.`.
16. Open History (⌃⌘H), press **Revert here…** on that checkpoint with **Document: Hand Two**, then **Revert**. **Check:** the chapter is as it was at the checkpoint: `Four.` back at the end, `Five.` gone, `Two.` back with its note.
17. Press ⌘Z once. **Check:** the chapter goes back to how it was just before the revert (`Four.` at the top, `Five.` there, `Two.` gone), and on Mac B too once it syncs. Nothing appears twice.

## D. Accepting a suggestion after a split

18. Make a paragraph `The kettle sings and the dog barks.` Ask Claude: *"In Hand Two, suggest replacing 'the dog barks' with 'the cat sleeps'."* Then ask: *"In Hand Two, suggest rewriting the whole paragraph that starts 'The kettle' as 'Rain.'"* **Check:** two suggestions in To resolve.
19. Put the cursor after `sings` and press Return twice, splitting the paragraph. **Check:** the first suggestion moves with its words to the new paragraph `and the dog barks.`, marked *Stale*.
20. Accept the first suggestion. **Check:** the second half reads `and the cat sleeps.`, and the first half is untouched.
21. Accept the second (whole-paragraph) suggestion. **Check:** nothing changes, and it says *This paragraph was split since the suggestion was made, so it wasn’t applied. Make the change by hand, then archive the note.*

## E. Edit Anyway with part of the history

This needs a book that records who started each chapter (Project Settings ▸ People & Devices lists you with both Macs).

22. On Mac A, make a new chapter *Script* and paste about twenty lines of a screenplay that repeats `CUT TO:` several times. Put a note on one `CUT TO:`. Press ⌘S. Then move one line by cut and paste, delete another, and press ⌘S again.
23. On Mac B, open *Script* as soon as it appears. If it opens locked (*This chapter's history hasn't arrived from your other device yet.*), press **Edit Anyway** and type a word at the end of the last line. (If it opens unlocked, the history beat you: delete the chapter on both Macs and try again with Mac B's Wi-Fi turned on only after A's ⌘S.)
24. **Check, at once:** Mac B shows the page Mac A last showed: the moved line in its new place, the deleted line gone, nothing in the chapter twice.
25. Wait for the history to arrive (the chapter unlocks). **Check:** nothing on the page moves or comes back, your typed word is still there, the note is on its `CUT TO:`, and To resolve shows **no** *This paragraph may appear twice.* rows for *Script*.

## F. The screenplay fallback's guess

26. In *Script*, put a note on the third `CUT TO:`. Select that whole line and **drag** it below the last line. **Check:** the words land once. Project Settings ▸ Advanced: *Identity fallbacks* went up by 2 (*unsupportedAct*), because a drag is matched by its words.
27. **Check:** if To resolve shows *This paragraph may appear twice.*, it is on a `CUT TO:` line (the only lines Maugham could mistake), and the note it guessed for is marked *Stale*. **Keep Both** settles it.
28. Drag a line that appears only once (not a `CUT TO:`). **Check:** no *may appear twice* row appears for it.

## G. An addition follows its neighbour (Three./Four.)

29. Make a new chapter *Order* with `One.`, `Two.`, `Three.`, pressing ⌘S, and wait for it on Mac B. Go apart.
30. On Mac A, cut `Three.` and paste it above `One.`; press ⌘S. On Mac B, add `Four.` after `Three.`; press ⌘S.
31. Go together. **Check, on both Macs:** the order is `Three.`, `Four.`, `One.`, `Two.`. The move stands, and `Four.` follows `Three.`, the paragraph it was written after.
32. Do it again the other way round (Mac B moves, Mac A adds), after putting the chapter back. **Check:** the same: the move stands and the addition follows its neighbour.

**Known, not to report:** two rearrangements made apart on the same chapter: the later one stands and nothing says so. A revert over a move the other Mac hadn't synced puts the checkpoint's order back without a note. Neither loses words.
