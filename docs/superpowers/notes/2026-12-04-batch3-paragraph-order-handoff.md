# Handoff: batch 3 and the paragraph-order detour (2026-11-30 to 2026-12-04)

Written for Denver to step back and review before anything else is merged or built. Branch `claude/hardening-2026-11-30c`, 50 commits on top of `main`. Nothing is merged, pushed, tagged or released. 0.49.3 is held.

The sources behind this note: the two progress ledgers (`.superpowers/sdd/2026-11-30-hardening-issues-153-157/progress.md` and `.superpowers/sdd/2026-12-03-paragraph-order-step2/progress.md`), the reviews beside them (`final-review.md`, `final-re-review.md`), and the design documents named below.

---

## 1. The short version

- **We set out to fix two issues.** #153 covered suggestions (accept, travel through rewind, figure restore, the phone's stale paragraph). #157 covered figures and tables. That is batch 3, nine tasks, aimed at 0.49.3.
- **We have done one of the nine tasks.** Task 1 was the accept guard. Its work turned up a released bug that removes typed words, and following that bug led to a deeper fault in how two Macs agree on which paragraphs a chapter has. Five inserted tasks (1b to 1e) have taken four days. Tasks 2 to 9, which are most of #153 and all of #157, have not started.
- **The deeper fault is now fixed in design, and mostly in code.** A paragraph used to leave the text whenever the newest "here is the order of paragraphs" line didn't mention it. Now it leaves only when someone deleted it having seen its latest words.
- **One risk remains open (N1).** It sits in the part that recognises a chapter that was "copied" because iCloud delivered the `.md` file before its history, and it can make one paragraph's typing replace another paragraph's words. Removing one rule closes it.
- **The pattern to notice:** nearly every review round found a way to lose words, and several of those were made by the previous round's fix. Section 5 is about why.

---

## 2. What we did, in order, and why

### Task 1: the accept guard (#153 S1, S4). Done.
Accepting a suggestion must never splice into the wrong place, and the phone must splice from a fresh read, not a stale one. That is built and reviewed (`e972c1d5`, `c5d202fd`, `be68747d`, `b209bce3`).

**What it uncovered.** RULING-33 (2026-08) said that when one device accepts a note and another rejects it, the sync puts the old text back. The code doing this (`repairRejectedButSplicedAnnotations`) decided by comparing the paragraph with the accept's text. So if you typed the suggested change by hand and then rejected the note, the next sync **removed your typing**. That bug is in released builds.

### The stand-down attempt. Reverted.
You ruled that the repair should stand down once anyone else had written the paragraph. That was built (`8975281f`), and review then found two ways it still replaced typed words. It was reverted (`57b53516`).

### "The text decides" and the intent analysis.
We drafted a fuller rewrite (`docs/superpowers/notes/2026-11-30-text-decides-status.md`). An independent analysis (`docs/superpowers/notes/2026-12-01-suggestion-intent-analysis.md`) then found the root of most suggestion edge cases: the word "accepted" does two jobs. It is a record of what you said, and it is also a promise about what is in the text right now. Those are stored separately and sync separately.

You chose option 1: take the repair out and change nothing else. Option 2, which adds "this change is in the text: Keep it / Take it out" on the note, became an issue for later. RULING-33 was withdrawn.

### Task 1b: remove the repair. Done.
No sync changes the manuscript to settle a note any more (`3c56ae42`, `a3d333c0`).

### Task 1c: two suspected word-loss paths in a sync. Done.
- A sync now keeps what you type while it is running (`bd16b5dd`).
- An accept's or a revert's text is written once, by its own line (`a036683b`).

### Task 1d: step 1 of the paragraph-order fix (#162). Done, with known limits.
Review of 1c found the deeper fault. Every few edits, and on the first edit after opening a chapter, a Mac wrote out the whole paragraph order even when you hadn't rearranged anything. The newest such line won, and any paragraph it didn't list left the text. So typing on Mac A could remove a paragraph Mac B had just added and A hadn't heard of yet.

Step 1 stopped Macs writing an order they didn't change. It took three review rounds. Each round found a new way to lose words around **re-mints** (see the box below):
- Round 1 found a regression in which B's typing was lost.
- Round 2 found that a peer's new paragraph was lost on all Macs.
- Round 3 found the residual limits.

On 2026-12-03 you chose option B: stop patching, record the three remaining limits (I-1, T-1, T-2) as known, and remove their shared cause in step 2.

> **What a re-mint is.** Every paragraph has a hidden 4-letter id, and the history refers to paragraphs by id. The `.md` on disk has no ids in it. If iCloud delivers a chapter's `.md` to Mac B before its history folder, B can't know the ids. It treats the chapter as new and gives every paragraph a fresh id: a re-mint. When A's history arrives, B now holds two id sets for the same paragraphs. Done naively, that shows the chapter twice. Most of the hard problems on this branch live here.

### Task 1e: step 2 (#162). Built; one open risk.
The design (`docs/superpowers/specs/2026-12-03-paragraph-order-step2-design.md`, approved, approach A) has five main rules:
- **Deletion is explicit.** Every act that takes a paragraph out of the text records which paragraph, and which version of its words the writer saw (its "witness").
- **A paragraph stays unless a deletion covers it.** A deletion covers it only if the paragraph's words are still the ones the deleter saw. If you typed in it since, it stays. That is T-2's "keep", filed as RULING-68.
- **Creation and restoring are marked explicitly.** Text alone can't tell a restore from a rewrite of the same words.
- **The order line only arranges.** It can no longer remove a paragraph.
- **A re-mint is recognised.** Its copy ids are linked ("aliased") to the original ids by matching paragraph text and position, so the chapter shows once.

Old logs derive exactly as before. The phone needs no paired release.

It was built in six tasks, then a census of your real projects (read-only, counts only) found every document derives identically. Then came the whole-branch review, one fix wave and one re-review.

---

## 3. Where things stand now

| | State |
|---|---|
| Every test suite | Green on `e2328f74`: core 3,120; fast 13,794; full 13,909 (16 skips); phone 410; register 107. All with 0 failures. |
| Whole-branch review | Found two critical word-loss paths: crash recovery on a re-minted chapter, and accepting a note on a re-minted paragraph. Also found a 3× slower sync. All fixed and confirmed by the re-review. |
| **Open: N1** | The fix wave added a rule that links an unsaved copied paragraph to an original **by position only, ignoring its words**. Where two identical scenes get mixed up, the copy can be linked to a paragraph with different words, and typing in the copy would then replace that paragraph's words with no deletion recorded. It is not yet measured. **My recommendation:** remove that rule. The cost is that the unsaved paragraph shows twice until you delete one. |
| Smaller items parked | N2 to N6 (listed in my last message; details in `final-re-review.md`). |
| Not started | Batch 3 Tasks 2 to 9 (#153 S2, S3; all of #157; release notes). |
| Owed from earlier | A smoke test, D1–D4 confirmations, the M5-AN-057 classification, the phone release note. |

---

## 4. The problems we kept running into

1. **Fixes that made new word-loss paths.** This was the dominant pattern. The stand-down still replaced typing. Step 1's first fix lost B's typing, and its second lost a peer's paragraph. Step 2's Task 3 needed three rounds, and my own ruling in round 2 created the mis-pairing that the next round had to undo. The fix wave's position-only rule created N1. Each fix was right about its own case and wrong about a neighbouring one that no test had in it.

2. **Guessing identity from text.** Both the old repair and the re-mint matching ask "is this the same paragraph, or the same words?" by comparing text. Text can't answer that:
   - Your typing can equal a suggestion's text.
   - Two scenes can be word-for-word identical (`CUT TO:`, `* * *`, a repeated slugline). One real document has a line repeated 36 times.
   - A copy can hold words that haven't been saved to history yet.

   Every rule built on text matching has had a residue we could only measure with randomised tests, never close. The tests show the matching is right in the large majority of shapes. Twins remain ambiguous by nature.

3. **Many doors to the same act.** At least six code paths took paragraphs out of the text: typing, delete, join, rewind, crash recovery, suggestion revert and accept. Each had to be found and taught the new rule, and the two critical findings were both paths that had been missed. That is now one door, with a test that fails if a new path bypasses it (though it misses code split over several lines: N4).

4. **Speed.** Each safety layer added a full recompute of the chapter, and a sync went from one to three. That is back to one, by reusing work already done.

5. **Process friction.** Simulator hangs (62 and 17 minutes), test runs backgrounded by the harness, a 4.5-hour session interruption that lost all agents, and a Mac sleeping mid-test. None of these caused a defect, but together they cost about a day.

6. **Real-world frequency versus the cases we built for.** You asked on 2026-12-02 whether these are realistic scenarios. The counts in your real projects:
   - 0 automatic repairs ever ran.
   - 0 suspected paragraph losses.
   - 0 re-mints.
   - 0 documents that derive differently under step 2.

   The bugs are real and reachable: the released repair bug needs only "type it by hand, then reject". But the re-mint cases need iCloud to deliver files in a particular order, often combined with a crash or two Macs writing at once. We have spent most of the effort on the rarest shapes.

---

## 5. What it took to get here

- **Stop patching symptoms and remove the cause.** Your option-B call on 2026-12-03 ended step 1's loop, and step 2 removed the shared cause of I-1, T-1 and T-2. That was the turning point.
- **Make the rules explicit instead of inferred.** Deletion, creation and restoring each became a recorded fact on the line rather than something guessed from "is it in the order?" or "is `prior` empty?". Each inference we removed closed a class of bugs.
- **One door, plus a census test.** The critical findings came from paths that bypassed the new rule. Putting every deletion through one function, with a test that fails on a new bypass, fixed both at once.
- **Decide the re-mint matching once, up front.** This replaced re-running the matching while folding the history, which gave different answers on different passes.
- **Randomised tests with counts.** 3,000 generated histories per shape, counting paragraphs shown twice, deleted ones brought back, wrong links and lost words. This found what single test cases couldn't.
- **The whole-branch review.** As in every recent milestone, it found Criticals that no single-task review could see.

---

## 6. Questions worth thinking about before going on

These are the things I'd want to step back on. None is decided.

1. **Should re-mints be prevented instead of reconciled?** Most of the complexity and all of the open risk are in matching a copied chapter back to its original by text. An alternative is to make a Mac wait for a chapter's history before minting ids, the way a narrowed book already refuses to load with "waiting for piece". The question is whether a writer can always tell when a chapter's history simply hasn't arrived yet. If a re-mint never happens, most of `ReMintPlan` could go, along with the twin-scene ambiguity. It needs its own design. Your real projects have had 0 re-mints.
2. **How much of step 2 to ship, and when.** Options:
   - (a) Remove the N1 rule, then merge step 2 with batch 3.
   - (b) Merge Tasks 1–1d (repair removed, step 1) now, and hold step 2 until the re-mint question is settled.
   - (c) Ship the released-bug fix (Task 1b) alone in 0.49.3 as soon as possible, since it is the only item that removes words without you pressing anything.
3. **Batch 3's remaining work.** Tasks 2 to 9 (#153 S2/S3, #157) are untouched and independent of all this. Should they continue on this branch, or on a fresh branch from `main` once this one lands?
4. **Option 2 for suggestions** ("this change is in the text: Keep it / Take it out"). It was filed for later. The analysis's point stands: most of the suggestion edge cases come from one word doing two jobs.
5. **How we work on this layer.** The loop of "fix, review finds a neighbouring loss, fix again" happened in the repair, in step 1 and in step 2's matching. On the sync layer, a design that removes a guess has paid off every time. A fix that adds a guess has not.

---

## 7. Where everything is

- **Designs:**
  - `docs/superpowers/specs/2026-12-01-remove-reject-repair-design.md`
  - `docs/superpowers/specs/2026-12-02-paragraph-order-step1-design.md`
  - `docs/superpowers/specs/2026-12-03-paragraph-order-step2-design.md`
- **Plans:**
  - `docs/superpowers/plans/2026-11-30-hardening-issues-153-157.md` (batch; Tasks 1b to 1e inserted)
  - `docs/superpowers/plans/2026-12-03-paragraph-order-step2.md`
- **Analysis:**
  - `docs/superpowers/notes/2026-12-01-suggestion-intent-analysis.md`
  - `docs/superpowers/notes/2026-11-30-text-decides-status.md` (superseded)
- **Rulings:**
  - RULING-33 (withdrawn)
  - RULING-67 (a paragraph whose lines are no longer trusted leaves)
  - RULING-68 (typing in a paragraph deleted unseen keeps it)
  - All under `register/`.
- **Issues:** #153, #157 (batch); #162 (order loss); #163 (checkpoint revert order); #164 (crash after accept in a new paragraph).
- **Reviews and the full decision log:** `.superpowers/sdd/2026-12-03-paragraph-order-step2/`. This folder is git-ignored; it will be deleted when the branch finishes, so anything worth keeping from it should move here first.
- **Main code:**
  - `Packages/MaughamCore/Sources/MaughamCore/ParagraphMembership.swift`
  - `Packages/MaughamCore/Sources/MaughamCore/ReMintPlan.swift` (the re-mint matching; N1 is at lines 488–506)
  - `Maugham/OpLog/Document.swift` (the removal door)
  - `Maugham/OpLog/Document+Load.swift` (recovery)
