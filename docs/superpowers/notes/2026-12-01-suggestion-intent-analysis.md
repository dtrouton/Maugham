# Why suggestions keep producing edge cases, and what to do about it

Independent analysis for Denver, 2026-12-01. Read-only: nothing was built, run or changed. The first page is the whole answer. Evidence and traces follow it.

## The short answer

**Yes, there is a clash underneath, and it is one clash, not many.** The word "accepted" is doing two jobs:

1. **A record of what you said.** "I said yes to this on Tuesday." This is how it behaves when you type over the accepted words afterwards: the note stays accepted and nothing chases it.
2. **A promise about the text right now.** "These words are in the manuscript, and Revert will take them out." This is how it behaves when you rewind, restore a checkpoint or sync: Maugham works to keep the note and the text in step.

("Open" has the same double meaning: "waiting for your answer" and "the change is not in the text".)

Maugham stores the two things separately. Your answer to a note is one record and the paragraph's words are another, and each syncs on its own. Only Accept and Revert write both at once. Every other act moves one and not the other: reject, archive, stet and reopen move the answer; typing, rewind, a checkpoint restore and another device's edit move the words. Each time that happens, job 2 is broken and something has to mend it. So far the mending has been done three ways: Maugham writes note lines on your behalf (about fourteen places do this), Maugham works out from a note's history whether its words are probably in the text, and, in one case only, Maugham changes the manuscript to match the note. That last one is the released bug.

Most of the edge cases in this area are one of those menders meeting another, or meeting your typing. Of the 31 I listed, about 25 trace to this. The rest are ordinary bugs that happen to live nearby.

Two facts sharpen it:

- **Neither app ever offers Reject, Stet or Archive on a suggestion it shows as accepted.** It offers Revert only. So a reject that lands on top of an accept was always pressed by someone who could not see the accept. "The text decides" is already what the buttons mean.
- **The rule "the note and the text may not disagree" was only ever enforced for reject.** Archive and stet over an accept have disagreed with the text in every released build, and so has typing over accepted words. The rule that caused the bug was never the rule the rest of the app followed.

How much it matters in practice: for one writer with several devices, the collisions need you to act on the same note twice, on two devices, before they sync. Your own count found none in 181 accepts. The rewind cases are easier to reach but are already handled and tested. The released bug is the only item here that can take words out of a manuscript without you pressing anything, and it should go now whatever else is decided.

## The options

The same four situations are walked through for each option further down. In brief:

| | **1. Take the repair out, nothing else** | **2. Take it out, and ask on the note** (recommended) | **3. The draft: accepted sticks** | **4. Rebuild: work it out from the text's history** |
|---|---|---|---|---|
| In one line | Sync stops changing your words. Reject behaves as archive and stet already do. | As 1, and a note whose change is in the text says so, with **Keep it** and **Take it out**. | As 1, and the note's status itself changes: once accepted, a later reject, archive or stet elsewhere is passed over. | Maugham stops writing note lines during rewind and sync, and reads "is it in the text" from the text's own history. |
| Mac accepts, phone rejects | Note says Rejected. Words stay. Nothing tells you they are in. | "Rejected: too much. This change is in the text. [Keep it] [Take it out]" | "Accepted. Also rejected on another device: too much. [Revert]" | Either wording. |
| What a verb means | What you pressed. | What you pressed. | Your reject, archive or stet can be set aside for good. | What you pressed. |
| Older builds and the phone | Agree on every status. | Agree on every status; they just lack the extra line. | Show a different status until updated. Phone release needed. | New kind of log line; paired release. |
| Rewind, checkpoints, figures | Untouched. | Untouched. | Four places that read a note's status must learn the new rule, plus a guard test. | All rebuilt. |
| Edge cases | Removes about 6. Adds none. Leaves a wrong-looking label. | Removes the same 6 and labels the leftover state. Adds 1 or 2 small ones. | Removes the same 6 and stops most of the leftover state forming. Adds about 6 (the draft lists five as "known limits"). | Could remove about 15. Unknown new ones. |
| Size | About a day. Mac only. | A few days. Mac, then phone. | A plan of 8 to 10 tasks. Mac and phone together. | A milestone. |
| Can it be undone | Yes. | Yes: delete a line and two buttons. | Not cleanly: notes will have been acted on under the new meaning. | No. |

## Recommendation

**Do option 1 now, on its own. Then do option 2.** Keep option 4 in mind for the collaboration milestone, which is when RULING-33 itself said to look again. I would not build option 3 as drafted.

Why 2 over 3. Both honour what you agreed: sync never removes words, the note tells the truth, and you take the words out yourself. The difference is where the fix sits. Option 3 mends job 2 once more, with a new rule about which of your presses count, and its own review round already found a hole in that rule. Option 2 stops asking one word to do two jobs: the note keeps saying what you last said, and a second line says what is in the text. Nothing about stored history changes meaning, so older builds, the phone, rewind and figures need no new rule, and the two questions you were asked (figures, amending RULING-57) do not arise.

Confidence: high (about 9 in 10) that the repair should come out now and can ship alone. Moderate (about 7 in 10) that 2 is better than 3.

What would change my mind:

- A count of archive or stet landing over an accept in your real projects. It was not counted. If it is common, option 3's "right without a click" is worth more.
- If you want the headline to read "Accepted" whatever was pressed last. That is a fair preference, and it is option 3. I would then ask for its rule to reuse the check the Accept button already relies on, not a second one.
- Real collaborator use. Two people disagreeing is a different problem from one person on two devices, and asking on the note suits it better than a silent rule.

**A decision to reopen: yes, one.** Keep "the text decides" as the direction, and keep it covering reject, archive and stet. Reopen the choice of *approach*. It was put to you as three options, and the cheapest was described as leaving "the status wrong and the archive and stet trap". The damaging half of that trap is already closed on this branch, and the option I recommend was not among the three.

**Leave alone, with reasons:** the rewind and checkpoint rules (they work, were smoke-tested, and their fix rounds have closed); a Revert from a device whose clock is behind; another device's later edit displacing accepted words. All three are rare for one writer and lose nothing History cannot return.

---

# Evidence

Marks: **[S]** read in source; **[T]** traced by hand from source, not run; **[I]** inferred; **[L]** the ledger's or draft's claim, not re-verified.

## 1. What a writer does with a suggestion

| Act | What they believe it means | How often |
|---|---|---|
| Accept | "Make this edit." Afterwards the words are theirs. | Common (181 in the count) |
| Reject, with or without a reason | "No." | Common (15) |
| Archive | "Out of my list." Housekeeping more than an answer. | Plausible |
| Stet | "Considered; the words stand." Mac only. | Plausible |
| Revert, or ⌘Z after Accept | "Undo that edit." | Plausible |
| Reopen a settled note | "Let me look at that again." | Plausible |
| Rewind or restore a checkpoint | "Put the manuscript back to then." Few would predict what happens to notes. | Plausible |
| The same note acted on twice, on two devices, before sync | Not a choice; a slip or a stale list. | Rare (0 found); the phone's lag makes it possible |
| Accept on one device, then deliberately reject on another | Cannot be done knowingly: the second device would show Revert. | Only constructible |

## 2. The storage fact under the clash

- A note's status is its single newest lifecycle line. **[S]** `AnnotationDeriver.swift:37-45, 437-456`.
- A paragraph's text is the newest line of any text-writing kind for that paragraph, whole paragraph. **[S]** `Deriver.swift:97-101, 191-204`.
- The two never consult each other. The model says so in its own header. **[S]** `formal/AnnotationRace.tla:9-17`.
- Accept writes both in one line; reject, archive, stet and reopen carry no text. **[S]** `Document+Annotations.swift:604-618, 974-986, 1040-1083`.
- So "is this note's change in the text?" is recorded nowhere. It is inferred, in at least five places, each with its own rule: `SuggestionSplice.planAccept` (four steps), `spliceLive`, `textCanAnswer`, `isAppliedInPlace` **[S]** `SuggestionSplice.swift:165-199, 243-253, 277-290, 319-340`; `RewindImpact.travelStatusChanges` and `momentEnd` **[S]** `RewindImpact.swift:216-272, 295-336`; and the repair's own test, `live == accept.next` **[S]** `Document+Annotations.swift:1958`.
- Maugham writes lifecycle lines nobody pressed in: rewind steps 8, 8b and 9 (four sites) **[S]** `Document+Rewind.swift:209-221, 253-258, 324-351`; the rewind's undo (four) **[S]** `Document+RewindUndo.swift:216-268`; a checkpoint revert **[S]** `Restore.swift:62-81`; the figure restore (three) **[S]** `FigureRestoreNotePlan.swift`; the deleted-paragraph sweep and the repair **[S]** `Document+Annotations.swift:1817, 1927`.

The two jobs, shown by how the code treats each divergence:

| What moved | Treated as | Where |
|---|---|---|
| Typing over accepted words | Record: status stays; Revert asks first | `acceptedTextDrifted`, `Document+Annotations.swift:779-787` **[S]** |
| Rewind or checkpoint | Promise: Maugham rewrites the status | RULING-26, 57, 58 |
| Reject from another device | Promise, enforced on the **text** | RULING-33, the repair |
| Archive or stet from another device | Neither: left disagreeing, then guarded at the next Accept | M5-AN-034's filing ("RULING-33 is reject-only"); RULING-59 **[S]** |

RULING-33 says the status decides the text. RULING-59 and the draft say the text decides what the status may do. Those point in opposite directions for the same race, split by which verb was pressed.

## 3. Inventory

Cause: **J** two jobs for one status; **W** a line Maugham writes on the writer's behalf; **S** one newest-wins slot holding answers, filing and Maugham's bookkeeping together; **O** ordinary, unrelated.

| # | Case | Cause | Can lose words | Plausibility |
|---|---|---|---|---|
| 1 | Reject beats accept; the merge removes the accepted words (as designed) | J W | Removes them unasked | Plausible |
| 2 | The same repair removes words typed by hand | J W | Yes | Plausible, uncommon |
| 3 | Repair against typing in flight (ledger C1, C2, I2) | W | Yes | Constructible **[L, partly S]** |
| 4 | Repair may not converge if the rejecting Mac repairs first (ledger I3) | W | No | **[L]** |
| 5 | Repair would claim an unclaimed piece (#84) | W | Holds another's words aside | Collaborators only |
| 6 | Repair on a Mac that may not write here | W | No | Collaborators only |
| 7 | Archive or stet beats accept; status wrong, no repair | J | No | Plausible |
| 8 | Reopen over the note's own words; a second Accept splices twice (RULING-59; five fix rounds) | J S | Yes | Guarded since 11-12 |
| 9 | Second Accept lands on another occurrence (#153 S1) | J | Yes | Fixed on this branch |
| 10 | The guard marks "accepted" over text that holds no such change | J | No | Fixed on this branch |
| 11 | "It was dark, very dark": the text cannot say whether it was applied | J | If wrong | Constructible |
| 12 | Rewind leaves a note accepted with its words gone (#128) | J W | No | Handled |
| 13 | Travel puts the words back; the note is open and offers Accept (RULING-57; four fixes) | J W | Double splice | Handled |
| 14 | A tick on a restore reads old statuses over new text (`momentEnd`; two fixes) | W S | No | Handled |
| 15 | Undoing a rewind must re-accept, re-archive, reopen (four arms) | W | No | Handled |
| 16 | Checkpoint revert repeats the rule, with no ⌘Z | W | No | Handled |
| 17 | Figures repeat it in a second walk that drifted (#153 S2, RULING-58) | J W | No | Batch 3 Task 2 |
| 18 | Paragraph deleted: open notes archived; an accepted one archived by the rewind; Revert dead | W | No | Handled |
| 19 | A device that had not heard of the accept deletes the paragraph and undoes it | W S | Guarded | Rare |
| 20 | One ⌘Z must undo one answer when answers stack (#41, #128) | S | No | Handled |
| 21 | Reopen is one line for two different undos (ruling P) | S | No | Handled |
| 22 | A reject's reason vanishes on reopen (RULING-31) | S | Hidden | Handled |
| 23 | A deleted note accepted from a stale view | S | Yes | Fixed |
| 24 | Revert after typing writes the old paragraph over the new | J | With a confirm | Plausible |
| 25 | Another device's edit displaces accepted words; the note still says accepted | storage | Displaced | Rare for one writer |
| 26 | A Revert from a device whose clock is behind loses | O | No | Rare |
| 27 | Lost anchor, mis-splice, grain salvage (RULING-5) | O | Historically | Fixed |
| 28 | Phone splices from a stale paragraph (#153 S4) | O | Yes | Fixed on this branch |
| 29 | A merge's load overwrites typing in flight | O | Possibly | Not shown by a test |
| 30 | An accept's text is written a second time by the next burst | accept writes text twice | Words return after a Revert | Constructible |
| 31 | The draft's own: an old build's bare reopen reads accepted; an unstamped undo-reopen must stay unstamped; a passed-over reason is gone | J S | No | New with option 3 |

J or W is in 21 of the 31, S alone in 4 more. Of the twelve that can lose words outright (leaving aside 11, 19 and 25, which are guarded or displaced), J or W accounts for seven (1, 2, 3, 8, 9, 13, 24), S for one (23), and four are ordinary (27, 28, 29, 30).

## 4. Trying to refute the diagnosis

- **It predicts** 1, 2, 7, 8, 12 and 13 directly: each is "the status claimed something about the text and the text moved alone, or the reverse". It predicts that archive and stet would be handled differently from reject (they are), and that every fix would be another inference about whether the words are in (the thirteen commits on `SuggestionSplice.swift` since 11-12 are exactly that **[S]** `git log`).
- **It does not explain** 26 to 30, which are clock, anchor and concurrency bugs that would exist with any status design. It only half explains 20 to 23, which come from the single slot, not from the two jobs.
- **Against it:** if the clash were the cause, removing job 2 entirely should make the cases vanish, yet typing drift (24) already runs under job 1 and still needs a confirm. So job 1 is not free either. And the cross-device half has never been observed in real use, so the diagnosis explains the *design effort*, not any harm done so far. The only harm available today is case 2.
- **Verdict:** the diagnosis holds as the main generator. It is not the whole story, and it is not an emergency.

## 5. The released bug, traced

`repairRejectedButSplicedAnnotations` looks for a note whose newest lifecycle line is a reject and whose newest *text-carrying lifecycle* line is an accept, and, if the live paragraph equals that accept's text, writes the pre-accept paragraph back. **[S]** `Document+Annotations.swift:1927-1989`. It runs after every merge that brought a new line. **[S]** `Document+ExternalChange.swift:257`. It does not look at typing or restore lines at all.

A route needing only one Mac to set up **[T]**:

1. Accept a suggestion. The accept carries the new paragraph.
2. Rewind to before it. The restore puts the old paragraph back and step 8 writes a status-only revert (`changes: []`, **[S]** `Document+Rewind.swift:209-221`). The note is open.
3. Type the change in by hand. The paragraph now equals the accept's text.
4. Reject the note ("did it myself").
5. Anything arrives for that chapter from the phone or another Mac. The repair sees a reject on top, the old accept as the newest text-carrying lifecycle line, and matching text. It writes the old paragraph back over the typed words.

The ledger's route (accept, archive elsewhere, Reopen, rewrite, retype, reject) also holds by the same reading. **[T]**

Even working as designed, the repair removes words from the manuscript at sync time, unannounced, and whether it does depends on which device's clock ran later.

## 6. The options in detail

Four situations: **(a)** Mac accepts, the phone, not yet synced, rejects with "too much"; **(b)** the same with archive; **(c)** accept, rewind to before it, then come back; **(d)** the route in section 5.

### Option 1. Take the repair out, nothing else

- **(a)** Rejected, reason shown, words stay. To take them out: Reopen, Accept (which writes nothing, by the existing guard), Revert. Or edit by hand. **(b)** As today. **(c)** As today. **(d)** Typed words stay.
- Removes cases 1 to 6. Case 7 now includes reject. Adds none.
- Rulings: RULING-33 withdrawn. RULING-59's guard already treats a peer's reject as neutral, so Reopen then Accept is safe. **[S]** `SuggestionSplice.swift:327-337`.
- Logs and old builds: keep reading old repair lines (the text fold must still honour them). An older Mac still runs the repair and its line still removes text everywhere, so every Mac must update. The phone never had the repair. **[S]** (one caller, in `Maugham/`). No schema change.
- Permissions, ⌘Z, rewind, figures: untouched.
- Cost: delete about 120 lines and one call; rewrite the tests that pin RULING-33; refile M5-AN-057 and the sentence in M5-AN-034's filing that says a peer reject "was always safe"; mark the model's fixed config historical; a release note.
- Fails if: a writer trusts "Rejected" and never notices the words. No such note exists in the counted projects.

### Option 2. Take it out, and ask on the note

- A settled or open suggestion whose change went into the text and was never taken out says so, on the Mac row and the phone detail, with **Keep it** (a status-only accept, a line every build already understands) and **Take it out** (the existing Revert, allowed from any status when the change is in).
- **(a)** "Rejected: too much. This change is in the text. [Keep it] [Take it out]". **(b)** "Archived. This change is in the text. …" **(c)** As today. **(d)** Typed words stay; the row reads plain "Rejected", because the rewind's own line already says the change went out. **[T]** from `spliceLive`.
- Removes 1 to 6; turns 7 from a silent state into a question; makes 8 and 19 visible before the writer presses Accept. Adds: the wording when the words have since been typed over (the existing Revert confirm covers the press), and what status "Take it out" leaves behind. For a rejected note it can write one reject line carrying the old text, the same line shape the repair wrote, so the note stays rejected with its reason.
- Status rule unchanged, so older builds, the phone, MCP, rewind and figures agree with no new rule. The "is it in" answer is `spliceLive`, which Accept already depends on.
- Permissions: both buttons are the writer's own presses and ask the same doors as Accept and Revert. Nothing is written at merge.
- Rulings: RULING-33 replaced. RULING-29 gains "and where its change is in the text, the note says so". RULING-57 and 58 untouched. Figures can follow later; figure reject already refuses on an accepted suggestion. **[S]** `FigureDocument+Annotations.swift:107-109`.
- Cost: option 1, one Core question, a line and two buttons on two surfaces, Revert's door widened, tests. Three to five tasks.
- Fails if: `spliceLive` is wrong in some travel case, so the line appears or hides wrongly. A wrong line costs a confusing sentence, not words.

### Option 3. The draft

- **(a)** "Accepted. Also rejected on another device: too much. [Revert]". **(b)** Accepted, "Also archived". **(c)** As today, once four readers use the new rule. **(d)** Typed words stay.
- Removes 1 to 6 and stops most of 7 and 8 forming. Adds 31, the refusals and their ⌘Z and bulk paths, and the draft's five known limits. The Accept guard stays, so no mechanism is retired except the repair.
- A writer's reject with a typed reason is passed over for good; after a Revert it does not come back and does not show as "previously rejected". That sits badly with RULING-31.
- Older builds and phones show another status until updated. The figures question and the RULING-57 question are open.
- Cost: the largest short of a rebuild. The rule tells Maugham's lines from the writer's by stamps, with one unstamped exception that "must not be stamped".
- Fails if: any reader of "newest line" is missed (the draft says so itself), or a stamp is wrong.

### Option 4. Rebuild (not in the repo)

- Stop writing note lines during rewind, restore and merge. One function replays the paragraph's text history, including restores, and answers "which notes' changes are in this text". Status becomes the writer's answers only.
- Would retire the fourteen writing sites, the stamps, `momentEnd`, and the permission questions about lines Maugham writes. Reopens RULING-25, 26, 57 and 58 in mechanism, not in what the writer sees.
- Old logs hold the old lines, so both readings must coexist; new line shapes mean a schema bump and a paired release. Weeks, with real risk to working rewind.
- Worth it only when collaborators make the automatic lines a daily permission problem.

### Considered and set aside

- **Archive as a shelf, not an answer** (a note can be accepted *and* filed, as deletion and triage are already kept separately). Sound, but it changes the status list on every surface and still leaves reject and stet to settle.
- **Accept is final; no Revert from the note.** Removes job 2, but after a rewind the writer could not accept again without the same "is it in" question returning.
- **Tighten the automatic repair.** Tried, reviewed, reverted (8975281f, 57b53516).

## 7. To do now, whatever is chosen

1. Delete the repair and its call (option 1). Ships alone, Mac only, no schema change. Say in the notes that every Mac should update.
2. Keep batch 3 Task 1 as built (the Accept guard). Its refusal sentence says "archive the note" only because of the repair; either verb is fine afterwards.
3. Case 29 (a merge's load assigning over typing) is a word-safety question that has nothing to do with suggestions. Write the failing test first, as the draft says. The assignment is unconditional after two awaits **[S]** `Document+ExternalChange.swift:66, 86, 117, 197`; whether keystrokes can land between is **[I]**.
4. Case 30 can wait: it needs a phone Revert inside one burst window.

## 8. Where this differs from what Denver has been told

1. **"Only delete the repair … the archive and stet trap stays."** The trap's damaging half (a second Accept writing twice, or in the wrong place) is closed by the Accept guard, released since 11-12 for the main shape and completed on this branch. What stays is a misleading label and a three-step route to remove the words.
2. **The draft's third goal** (the trap "no longer forms between updated devices") is undercut by its own known limits, two of which re-form it, which is why it keeps the guard.
3. **The repair's fault is wider than "cannot tell typing from an accept".** It ignores typing and restore lines altogether, and one Mac can set the bug up alone (section 5). A second device is needed only to trigger it.
4. **"Status and manuscript may not disagree" was never the app's rule** outside reject. See the table in section 2.
5. **Provenance.** RULING-25, 26, 28, 29, 31, 57, 58 and 59 are all options ratified with a yes. RULING-33 has Denver's own words, and those words were "the more correct version of what happens now but we may want to revisit". RULING-57's example described a press the app does not offer and was corrected afterwards. The model that "proved" RULING-33 has one true-or-false for the text, no typing and no rewind, and lets a device archive a note it sees as accepted, which the row does not offer for a suggestion. **[S]** `AnnotationRace.tla:122` against `AnnotationRow.swift:536-551`.
6. **Not verified here:** the ledger's I3, and the real-project counts, which I did not and should not read.
