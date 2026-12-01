# The text decides the status

Status: SHELVED 2026-12-01, not built. Denver chose `2026-12-01-remove-reject-repair-design.md` instead. Kept as a record. Starting note: `docs/superpowers/notes/2026-11-30-text-decides-status.md`.

Marks: **[D]** Denver decided it. **[C]** the author's call, open to correction. **[B]** left to the builder.

## Intent

Words that reached the text through an accepted suggestion leave only by the writer's hand. Syncing never removes them, and the note says what is true of the text. **[D]**

Why: RULING-33 was ruled from a model with no typing in it. Its repair (`Document.repairRejectedButSplicedAnnotations`) runs on a merge and cannot tell the writer's typing from an accept's own text, so it can remove hand-typed words. Released builds have this. A narrower repair was built, failed review and was reverted. Denver's real projects, counted read-only on 2026-11-30: 181 notes whose accept wrote text, 15 rejects, none with both, no repair lines. Limits: recents on one Mac, lines that reached it. Archive and stet over an accept were not counted.

## Goals

1. One rule for what a suggestion's history means, used by every reader on both apps.
2. No text is changed by a merge in order to settle a note, and a reject that beats an accept makes the merge write nothing. (The orphan sweep still archives open notes on a paragraph a merge dropped.)
3. The accept → archive elsewhere → Reopen trap (#153 S1) no longer forms between updated devices.

Non-goals: conflict UI; migrating or rewriting logs; protecting a device that has not updated; comments, queries and craft notes (no text, latest line still wins).

Anti-goals: any guess about what a device knew; any comparison of live text to decide a status; a second copy of the rule.

## Approaches

- **A. Change how the status is read. Picked [D].** A shared fold; no automatic write; order of arrival does not matter. Cost: an older build shows a different status, and the phone needs this build.
- **B. Append a status-only re-accept after a merge.** Older builds show the right status, but it is still an automatic write during sync, racing as the repair did, and needs a Mac permitted to write it.
- **C. Only delete the repair.** Smallest. The status stays wrong and the archive and stet trap stays.

## The rule

For a `suggestedChange` only (manuscript or figure), walk its honoured lifecycle lines (`AnnotationDeriver.isHonouredLifecycleOp`, under the reader's amendments) in opId order. Once **accepted**, the note stays accepted over a line unless the line is one of these:

| Line | Effect on an accepted suggestion |
|---|---|
| `claudeAccept` | stays accepted; the newest accept supplies the reply and time |
| `claudeAcceptRevert`, any | open |
| `claudeReject` carrying changes (an old repair's line) | rejected; the text really was removed |
| `claudeArchive` or `annotationReopen` written by Maugham itself | archived, or open. Maugham's own: full rewind and its undo (stamped lines only), a checkpoint return, a figure restore, the sweep of a deleted paragraph |
| every other reject, archive, stet, reopen | **no effect on the status: passed over** |

From any other status, latest line wins, exactly as today. Withdrawal is its own fold and does not change: a deleted accepted note is still absent, and a restored one is accepted again (the reopen is passed over).

**The walk keeps no record of whether the text is in [C].** An earlier draft let a writer's reopen through after a status-only accept. The builder check showed that travel's re-accepts are status-only too, so an ordinary rewind, ⌘Z, Delete, Restore reopened a note over its own words. The cost of the simpler rule: an older build's ⌘Z of a status-only accept (a bare reopen) reads as still accepted. Nothing is lost; Revert opens it.

**A line that is passed over is gone for good [C].** After a Revert the note is open; a reject passed over earlier does not come back, and its reason does not feed `previousRejectionReason` (the deriver's separate `latestReject` walk).

**Order [C].** A reject, archive or stet whose opId is *before* the accept already loses to it today. So the result is accepted whichever device's clock is ahead.

**Telling Maugham's own lines apart.** By what they carry, as `SuggestionSplice.isTravelStatusLine` does for travel and `synthesisSource` does for the sweep. Never by time or device. The unstamped reopen a rewind's ⌘Z writes (`Document+RewindUndo`, for a note the sweep archived) is NOT one of them and must not be stamped: over an archived note latest-wins already opens it, and over another device's accept it must be passed over.

**Known limits, accepted [C]:**

- A device that had not heard of the accept deletes the paragraph (its sweep archives the note) and then undoes the deletion. The undo's reopen leaves the note open as today, possibly over its own change. `planAccept`'s guards stay for this.
- Two devices each accept (one had typed the change by hand, so its accept is status-only); that one presses ⌘Z or Revert before hearing of the other. The note opens with the words in. They are the words that writer typed.
- Paragraph text is latest-wins, whole paragraph, by design. Another device's later edit or rewind of the same paragraph can displace accepted words, and the note still says accepted. This ruling stops removals made to settle a note; it does not change how text merges.
- A Revert from a device whose clock is well behind the accept's sorts before it and loses, as today.
- The merge's sweep still archives OPEN notes whose paragraph is gone. It settles no disagreement and changes no text, so Goal 2 exempts it.

## Where it lives

One function in MaughamCore returns, for a note's lines, the status-deciding line and the passed-over lines. It is asked at a point as well as now, because rewind asks "what was the status at the target?". **[B]** for its shape. Readers that work this out for themselves today and must ask it:

- `AnnotationDeriver.derive` (so `AnnotationAggregation`, both apps and MCP);
- `RewindImpact.preview` and `RewindImpact.travelStatusChanges`, including `beforeArchive`, the line before a rewind's archive;
- `Document+Rewind` step 9 (same `beforeArchive`);
- `FigureRestoreNotePlan`.

A passed-over line must not be the "latest line" in any of them: otherwise rewinding past the accept, or returning, loses the note. Add a census (tripwire style, with a planted offender) that no other production code walks raw lifecycle lines to decide a status. `SuggestionSplice.spliceLive` answers a different question and stays separate; it may share code if that is natural. **[B]**

## What goes, what stays

- **Delete** the repair and its call in `Document+ExternalChange`. No build writes `rejectConvergence` again. Keep decoding it, its place in the text fold (`Deriver`), and its History wording: old logs may hold one.
- **No schema bump [C].** No new op kind or field that an older build must understand. An older Mac still runs the repair and its line syncs; release notes say to update every Mac. The phone never had the repair.
- `SuggestionSplice.planAccept` and its refusals stay. The `.changedSinceApplied` sentence stays as written (batch 3 Task 1).
- **Old logs [C].** Derived anew, with nothing rewritten. A note archived or stetted over its accept by an older build will show accepted again, and one reopened over its own splice will show accepted, with Revert.

## Doors

- `Document.rejectAnnotation`, `stetAnnotation`, `archiveAnnotation` refuse on an accepted suggestion. **FIGURES: OPEN, see the question.** Nothing is appended and no ⌘Z is registered. The phone's `makeReject` and `makeArchive` refuse on the status in the fresh judged read. One Core answer (tripwire 19).
- The refusal is visible, in the place each surface shows other note refusals: **"This suggestion has been accepted. Revert it to take the change out."** Where its paragraph was deleted since, Revert is off, so it says only **"This suggestion has been accepted."** **[C]** A bulk action counts it among what it could not do.
- Every caller that can reach those doors is swept, including ⌘Z, ⇧⌘Z and put-back paths, the letter and ledger routes and figures. An undo that finds the note has become accepted declines aloud, as drifted undos do now, and registers nothing.
- ⌘Z of a status-only accept of a suggestion writes a status-only `claudeAcceptRevert` (today: a bare reopen), so the note opens (a bare reopen would be passed over). The refusal where the newest accept carries text stays.

## What the writer sees

```
Accepted · “dark” → “very dark”
Also rejected on another device: “too much”
[Revert]
```

- The line appears on an accepted suggestion where a reject, archive or stet was passed over, or sits before the accept with no reopen between **[D for the line; C for the second case]**. Verbs: "rejected", "archived", "let stand". With several, show the newest. A reason shows where the line carries one.
- "on another device" only if the line's device differs from the accept's; otherwise "Also archived" and so on. **[C]** (An older build could archive over an accept on one device.)
- It goes when the note leaves accepted, and does not return with a later accept. Maugham's own lines never produce it.
- Mac row, figure note row, phone detail. Not in the editor's marks, not counted anywhere. MCP: `list_annotations` and `get_annotation` carry it as an optional field. **[C]**
- History shows every line as today; nothing is hidden there.

## Also in this plan: the merge overwriting typing

Two separate mechanisms with the same harm. For each, first write a test that fails on today's code. If it cannot be made to fail, report why and change nothing. Mechanism **[B]**.

1. **Typing during the load.** `Document.handleExternalLogChange` flushes what is pending, awaits the load, then assigns `paragraphs` and `sequence` from what was read. Text typed during that flush's append, the load or `externalLogChangeWillBegin` stays pending but is overwritten live. Contract: it is still in the live text and reaches the log. Two devices' edits to one paragraph stay latest-wins.
2. **An accept re-written by a later burst.** `acceptAnnotation` (and Revert) also record their paragraph in the pending buffer. If the phone Reverts before this Mac's burst flushes, the merge flushes first, with a newer opId, and the accepted words return after the writer's Revert. Contract: an accept's or revert's own text is never emitted a second time; typing that follows it in that paragraph still is, with a right `prior`.

## Register, model, docs

- A new ruling, RULING-67, verbatim from Denver's words ("yes to both" to "the text decides the status"; "yes" to all three verbs; "a"). RULING-33 stays with a "superseded by" line; RULING-66 is batch 3's. Refile every RULING-33 claim and filing that the change makes false; check that each of RULING-5, 22, 26, 28, 29, 31, 57 and 58 still holds, and say so in the plan.
- `formal/AnnotationRace.tla`: the new status rule, a **type** action, stet, and Maugham's own lines. Invariants: (I1) in the settled log, walked in id order, no writer's reject, archive, stet or reopen moves the status off accepted; (I2) Deliver writes no line except the sweep's archive of an open note, and after it the text is exactly the fold of the lines received; (I3) the text's newest writer is never a line Maugham wrote to settle a status. The old repair is kept as a config that **violates** I2 and I3. The known limits above are not invariants and get no config that claims otherwise. Keep `PREDICTIONS-annotation.md` unedited.
- Tests that pin RULING-33 are rewritten to pin the new rule, not deleted. Each new test is shown to fail with its rule disabled.
- `Maugham/OpLog/AREA.md`, Core `AREA.md`, the writer guide if it mentions any of this, `docs/release-notes/v0.49.3.md`, and phone notes.

## Cases to test

Both arrival orders for each, and both clock orders except where the known limits exclude them (cases 3 and 5); Mac and phone readers. No test uses a figure unless the rule covers figures.

1. Accept on A; reject, archive, stet on B → accepted on both, text in, line shown.
2. Hand-type the change, reject, merge → typed words stay, note rejected. (The released bug.)
3. Case 1, then Revert → text out, open, no line. Then reject → rejected.
4. Case 1, B also reopens before it syncs → accepted.
5. Accept, Revert, accept; a reject anywhere between → follows the rule.
6. Case 1, rewind before the accept and back, including with the paragraph removed at the target, and each ⌘Z. Same for a checkpoint return and for a figure.
7. Unaware device deletes the paragraph → archived.
8. Status-only accept (writer typed it) with each verb elsewhere; its ⌘Z. Accept, rewind before it, ⌘Z, delete the note, Restore → accepted.
9. Old logs: repair line; archive over accept; reopen over a live splice.
10. Withdrawn note; amendments that a narrowed book does not honour.
11. A row drawn before the merge: each verb, bulk, ⌘Z and ⇧⌘Z.
12. A comment accepted on A and rejected on B → latest wins, as today.

## Order

Its own plan, on `claude/hardening-2026-11-30c`, before batch 3's Task 2. **[C]** Mac and phone release together or close together; not gated by schema.
