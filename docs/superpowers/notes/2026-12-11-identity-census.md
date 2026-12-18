# Census: where Maugham guesses a paragraph's identity, membership or order

Read-only audit of `/Users/denver/src/Maugham` at `main` 8ea57f3e (= tag v0.51.0; 0 commits ahead of origin). Nothing was built, run or edited.

Legend: **[R]** verified by reading the code or a pinning test; **[I]** inferred from the code path, no test found that pins it; **[S]** stated by the spike / an issue, not re-verified here.

---

## 0. The shape of the system today (what is recorded, what is not)

- An op line (`Packages/MaughamCore/Sources/MaughamCore/Op.swift:5`) records, per paragraph, `{paragraph_id, prior, next}` plus optionally a **whole** `sequence` list. Since step 2 of #162 (`order_rule` ≥ 2, current 4) it also records `created`, `removed: [{paragraph_id, witness, exact?}]` and `restored` (`Op.swift:19-33`). **[R]**
- Membership is therefore now *recorded* (a paragraph leaves only by a witnessed removal, RULING-68; enters only by a trusted `created`). Order is still a *whole list*, newest wins for the ids it names, others hang after their predecessor (`ParagraphMembership.resolveOrder`, `ParagraphMembership.swift:702`). **[R]**
- What is **never recorded** is *which paragraph the writer's edit touched*. The editor hands `Document.setFullText(_ text:)` (`Maugham/OpLog/Document.swift:1817`) the whole display string; ids are re-attached by `RenderFilter.restorePairs` (`Maugham/Editor/RenderFilter.swift:267`), a text-likeness matcher, on every keystroke. Every recorded fact downstream (`prior`, `created`, `removed`, the sweep's archive set, translation alignment, annotation anchoring) inherits that guess. **[R]**
- The editor *does* have the exact edit facts in hand: it implements `shouldChangeTextIn` (`Maugham/Editor/EditorCoordinator+Completion.swift:16,238`), already consumes `NSTextStorage.editedRange` for figure tables (`EditorCoordinator+Figure.swift:235-241`), and already passes pre/post caret offsets to `setFullText` — but only the task-anchor aligner reads them (`Document.swift:1881-1890`); the paragraph matcher does not. **[R]**

---

## 1. Site-by-site

### S1. The typing-burst paragraph matcher (every keystroke)
- **Where:** `RenderFilter.restorePairs` `Maugham/Editor/RenderFilter.swift:267-523`, called from `Document.setFullText` `Document.swift:1866`.
- **Inferred:** each display paragraph's id, from text: exact (FIFO by stored order) → k=4 word-shingle overlap ≥ 0.6 → char-bigram ≥ 0.6 with 0.1 margin → mint. Plus the 12-06 "counting rule" (S3). **[R]**
- **Fact that existed:** the committed edit range and replacement (AppKit `shouldChangeTextIn` / `editedRange`), so "paragraphs wholly outside the range keep their ids by position; the one(s) the range touches are the edited ones". Dropped at the `setFullText(text)` boundary.
- **Wrong outcome (pinned):** six `CUT TO:`; rewrite the 4th as `FADE OUT:`. Ids become `1,2,3,new,4,5` (`MaughamTests/Editor/RestorePairsEquivalenceTests.swift:333-361`). **[R]** Consequences **[I]** from the code: (a) id 6 is now absent → `setFullText` flags it for the sweep (`Document.swift:1921-1925`) → its open notes are archived at the pause ("While you edited: N notes archived", RULING-32) although the writer deleted nothing; (b) the step-2 burst writes `removed: [6]` with a witness (`Document.swift:2265-2268`) — the guess becomes a *signed recorded fact* every device obeys; (c) notes on the 5th move to the 6th and the 4th's notes sit on an untouched `CUT TO:` and look current (not stale: the words match); (d) a translation keyed to id 4 now translates the wrong `CUT TO:` (fresh hash, so it reads "fresh"), id 6's translation becomes an orphan.
- **Silent or told:** the identity swap is silent; the archive is told only as a count with the wrong reason ("archived" after a deletion the writer didn't make).
- **Frequency:** runs on every keystroke; misfires on repeated short lines (screenplay transitions, character cues, "Yes."), short paragraphs (< 4 words fall to the bigram tier; RULING-18's `"Go."`→`“Go.”` mints fresh), and near-duplicate prose. Common in screenplays, rare in prose.
- **Covered by:** #169 (open), RULING-13, RULING-18 consequence, RULING-70 "decided 12-06 (1)" and "12-08 (1)".

### S2. Split (Return inside a paragraph) — which half keeps the id
- **Where:** same matcher; there is no split concept. **[R]**
- **Inferred:** the top-down walk gives the old id to whichever half first clears a likeness tier; a short first half (< 4 words) goes to the bigram tier and usually mints, so the *second* half can inherit the id. **[I]**
- **Fact:** the caret position and the inserted `\n` — "this paragraph was split at offset k".
- **Wrong outcome:** a span note on the half that lost the id stays on the other half, unresolvable → stale (or the fuzzy display tier draws it on a near-match). A paragraph-level note goes to whichever half won. RULING-13 says "a split is not a rename — annotations follow the text, marked stale"; no claim or test pins split behaviour for notes. **[I]**
- **Silent/told:** stale mark at best; silent misplacement otherwise. **Frequency:** every split of an annotated paragraph.

### S3. Join (Delete at a paragraph boundary)
- **Where:** same matcher; then `setFullText`'s `removedIds` → `flagSweep` (`Document.swift:1921`) → `sweepOrphanedAnnotations` archives every open note on the joined-away id (`Maugham/OpLog/Document+Annotations.swift:1899-1953`). **[R]**
- **Inferred:** which of the two ids survives (whichever the shingle tier ranks higher). **[I]**
- **Fact:** the keystroke was a backward delete of the boundary between paragraphs P and Q.
- **Wrong outcome:** the joined-away paragraph's notes are **archived**, not moved and marked stale. RULING-13 "settles: whose notes survive when two paragraphs are joined — all of them, marked stale". No test or claim found that pins the join case (`grep` over `MaughamTests` and the claims files). This looks like a filed-ruling violation with no filing. **[I]**
- **Told:** count at the pause; Reopen exists for archived notes. **Frequency:** every join of an annotated paragraph.

### S4. Look-alike paste counting rule
- **Where:** `restorePairs` rules 2–4, `RenderFilter.swift:196-253, 411-521`. **[R]**
- **Inferred:** which identical paragraph is the original, by counting spare copies and FIFO stored order.
- **Fact:** the paste itself (inserted range, pasteboard origin; a cut token for a move).
- **Wrong outcome (accepted by Denver 2026-12-08):** "an identical copy pasted above the original holds the original's identity" — the original's notes, translation and history jump to the copy; "a lookalike pasted while a different near-duplicate paragraph is edited in the same change lands that paragraph's notes on the lookalike". **[R]** (RULINGS.md, RULING-70 decided-by-denver blocks).
- **Silent.** **Frequency:** paste of a duplicate paragraph; uncommon in prose, common in screenplays (repeated sluglines/transitions).

### S5. Cut/paste and drag-move inside the editor
- **Where:** same matcher. The matcher's pool is the *current* `sequence` (`Document.swift:1844`), so once a cut keystroke removes a paragraph its id is out of the pool; the later paste cannot reclaim it and mints fresh (and `neverMinting: idsGivenText` forbids reusing it). **[I]**
- **Fact:** a cut/paste pair (the spike's one-use cut token on the pasteboard), or NSTextView's drag-move.
- **Wrong outcome:** moving a paragraph by cut and paste = delete + new paragraph: notes archived at the pause, translation orphaned, History shows a deletion and a new paragraph, a peer's concurrent edit to the original now "brings it back" (RULING-68) so the paragraph can appear twice after a merge. Spike: "AppKit's storage callbacks alone lost the moved note" and "Replaying ordered text ranges alone lost the original at the cut in all three" **[S]**.
- **Told:** archive count only. **Frequency:** every cut-and-paste reorder of whole paragraphs. (Within a single `setFullText` — e.g. a drag that lands as one storage edit — the exact tier would keep the id; whether AppKit delivers a drag-move as one or two `textDidChange` calls is unverified.) **[I]**

### S6. Native ⌘Z / ⇧⌘Z of structural edits in the editor
- **Where:** NSTextView's undo re-enters `setFullText` with restored text; nothing tells the matcher it is an undo. **[I]**
- **Wrong outcome:** undo of a paragraph deletion re-inserts the words under a **fresh id** (the old id is out of the pool and in `idsGivenText`), and the sweep already flagged the old id → its notes are archived anyway. Op-level undos (accept/revert/notes through `OpUndoRegistrar`) are by id and exact; this is only native text undo. No test pins either way (searched `test*Undo*Delet*`). **[I]**
- **Fact:** the undo manager's direction and the group it is undoing (spike: "On native undo and redo, the adapter verified the recorded group against its callbacks and restored the corresponding occurrence" **[S]**). The format already has `restored: [id]` for exactly this (`Op.swift:28-33`, step-2 rule 3).
- **Frequency:** every ⌘Z of a deleted annotated paragraph. Silent apart from the archive count.

### S7. Re-mint after Edit Anyway / partial sync (`ReMintPlan`)
- **Where:** `Packages/MaughamCore/Sources/MaughamCore/ReMintPlan.swift` — `alignByWords` (:372, rule ≥ 4) and the older `align` (:498, position/neighbour/gap, kept for re-mints written under rule ≤ 3); `Deriver.prepare` marks later bootstraps (`Deriver.swift:318-326`); `DerivedState.unmatchedCopies` (`Deriver.swift:101-104`). **[R]**
- **Inferred:** which copy paragraph is which original, by identical visible words; repeated lines pair per stretch only on equal counts (R-H, R-I).
- **Fact dropped:** the original ids. ADR 0019 renders a clean `.md` with no `¶id` anchors, so a Mac that opens the chapter before its history arrives mints fresh ids from the text (`Bootstrap.swift:136`). The ids exist on the other device; the rendered file is where they were dropped.
- **Wrong outcome:** an unmatched copy shows twice with "This paragraph may appear twice." (told, Keep Both / Remove This One; RULING-72, M9-OL-031/-038). Rule ≤ 3 re-mints in existing books still align by position, silently (R-B). **[R]**
- **Frequency:** now rare — RULING-71 locks a chapter whose history hasn't arrived; only Edit Anyway, a book with no register, or old re-mints. Measured 3.5–8 % of copy paragraphs left unmatched in generated screenplay re-mints (OpLog claims, Remove This One claim). **[R]**

### S8. Span/annotation anchoring (`SpanAnchorResolver`)
- **Where:** `Packages/MaughamCore/Sources/MaughamCore/SpanAnchorResolver.swift`: `resolve` (exact → fuzzy bigram window, display) and `resolveExact` (:35, writes). Called each derive by `AnnotationDeriver.swift:159`; writes by `SuggestionSplice.swift:50,412`; MCP by `AnnotationToolHelpers.swift:179`. **[R]**
- **Inferred:** *which occurrence* a note means, re-found from `quote` + 24-char prefix/suffix + `posHint` on every derive (`disambiguate`, :193); a paragraph-level note is keyed by paragraph id + `prior` snapshot. So a note's identity = (S1's guessed paragraph id) × (context re-search).
- **Fixed since #169:** the `key`→`keeps` splice: writes now use `resolveExact`, never the fuzzy window (`SpanAnchorResolver.swift:28-34`). **[R]**
- **Still open [S, consistent with code]:** in `aa.` with the 2nd `a` marked, deleting the *marked* letter leaves one `a`; `resolveExact` finds it, the note is stale, and the confirmed Accept writes at the surviving (wrong) letter. Moving a marked word and pasting a copy back: shipping Accept changed the copy in 2 of 3 histories (spike table). Fuzzy display still draws a stale note on a near-match.
- **Fact:** the selection's range at the act, and the edits since (spike: a compact signed record of the marked fragments and the outstanding cut recovered the original across restarts).
- **Told:** stale mark + confirmation; the confirmation does not show which occurrence it will write (not verified in UI). **Frequency:** span notes on repeated words / moved passages; moderate for a heavy reviewer.

### S9. MCP annotation targets
- **Where:** `resolveSpanAnchor` `Maugham/MCP/Tools/AnnotationToolHelpers.swift:171-186`. **[R]**
- **Inferred:** a quote that occurs twice in the paragraph anchors on one occurrence by tie-break (empty prefix/suffix, posHint 0 → the context score ties; presumably the first). Claude cannot say which. **[I]**
- **Consequence of S1:** Claude reads paragraph ids via `read_document`; if the writer edits between Claude's read and its `add_*` call and S1 reshuffles ids among look-alikes, the note lands on a different paragraph with the same words, silently. **[I]**
- **Frequency:** rare. Cheap fix: an optional occurrence or prefix/suffix parameter.

### S10. Paragraph order lines (#162 and what remains)
- **Where:** bursts carry `sequence` only after an ordering change (`Document.swift:2207-2268`, gated on `_orderingChangedSinceLoad`); the fold: `ParagraphMembership.resolveOrder` `ParagraphMembership.swift:702-781`; the merge rebase: `Document.rebasedOrder` `Maugham/OpLog/Document+ExternalChange.swift:535-555`, used at :312 and by crash recovery (`Document+Load.swift:152`). **[R]**
- **Membership:** no longer inferred — explicit `created`/`removed`/`restored` (step 2, RULING-67/68). #162's word loss is retired for step-2 logs. #162 is still open on GitHub. **[R]**
- **Order still inferred:** (a) the newest whole list wins for every id it names, so two devices that rearrange while apart: one side's moves are silently undone (spec "Con" of approach A; approach B rejected, `docs/superpowers/specs/2026-12-03-paragraph-order-step2-design.md` §Approaches); (b) a member the newest list omits is placed "after its nearest member predecessor in the newest line naming it" — a reconstruction; (c) `rebasedOrder` decides "did the writer reorder?" by comparing filtered lists (`reordered = base∩live != live∩base`), then either the writer's or the peer's frame wins wholesale. **[R]**
- **Fact:** each move's intent ("put X after Y") at the act — the editor knows a paste/drag location; an order line could carry the order it started from (approach C) or relative moves (B).
- **Told:** never. **Frequency:** concurrent rearrangement on two devices while apart: rare; single-device: none.

### S11. Checkpoint revert (#163)
- **Where:** `Restore.buildRestoreOp` `Maugham/OpLog/Restore.swift:22-69` (`sequence: nil`, `restored:` marks), via `PartialRestorePicker.revertPlan` `Maugham/Views/PartialRestorePicker.swift:339-348`. **[R]**
- **Membership:** now restored (`restored` marks bring back paragraphs the target holds). **Order omitted:** the target's `sequence` is in hand (`target.sequence`) but not written; a restored paragraph is placed by rule 4 (after its predecessor in the newest old line naming it), and moves made since the checkpoint are not undone. **[R]**
- **Told:** no — the preview doesn't say the order isn't restored. **Frequency:** every revert after a reorder. Issue #163 open.

### S12. History rewind (`Document+Rewind.swift`)
- **Where:** `restoreToOp` :34; stamps `withSequence(target.sequence)` and `removals(...)` through the one door (:516-521). **[R]**
- **Verdict:** exact — records the target's whole order, removals and restores. Fine as is (subject to S10(a) under concurrency).

### S13. Crash recovery of pending typing and order (#164, #167)
- **Where:** `Document+Load.swift:700-828` (`basisStale`, by-text-then-time skip :748-772, `recoveredOrder` :134-157). **[R]**
- **Inferred:** whether a pending change is newer than this device's own written op (by text equality, then file `writtenAt` vs ULID mint time); which pending paragraphs the writer *made* (`prior == nil || !givenText`), then their place by `rebasedOrder`.
- **Fact:** the pending buffer could record, per change, the op it was emitted in and explicit created/removed marks at the keystroke; today it records `{basis, changes, sequence}` (`PendingBuffer.swift`).
- **Status:** #164's accept-in-a-new-paragraph is likely closed by step 2 (the accept line marks `created: mints(in:)`, `Document+Annotations.swift:926`) and the stale arm now rebases (#167 T2's fix shape) — **[I]**, both issues still open; #167 T3–T7 untouched by this audit. **Frequency:** rare (crash windows).

### S14. Restoring lost words under a NEW identity (fact in hand, not used)
- **Safety-net Restore:** `Document.restoreLostWords` `Maugham/OpLog/Document+SafetyNet.swift:82-110` inserts the words through `insertParagraph` → a **fresh id**, though `UnexplainedLoss` holds the lost `paragraphId` and its recorded place. **[R]** Notes archived with the old id, its translation and History stay on the old id.
- **Recovered-history append:** `RecoveredHistorySheet.append` `Maugham/Views/RecoveredHistorySheet.swift:66-72` — fresh id, placed at the **end** of the document, though the log knows where it stood. **[R]**
- **Fact:** the original id and predecessor; the format already supports `restored: [id]` with text (step-2 rule 3).
- **Told:** the act is the writer's; the identity loss is silent. **Frequency:** rare.

### S15. Task (`t-`) anchors
- **Where:** `TaskAnchorAlignment.align` `Maugham/OpLog/TaskAnchorAlignment.swift:65`; body-match then LCS per paragraph, cross-paragraph correlation with **cursor bias** (`Document.swift:1881-1890`). **[R]**
- **Inferred:** which task line is which, from text + caret. Unpaired anchors emit `.taskArchive` "user-deleted" (`Document.swift:1972-1991`). Inherits S1 (paragraph ids). The only consumer of edit facts today. **Frequency:** editing task lines; low stakes, told in History.

### S16. Translations aligned by paragraph id
- **Where:** `TranslationDeriver.derive` `Packages/MaughamCore/Sources/MaughamCore/TranslationDeriver.swift:47`: keyed by id, freshness by source hash. **[R]**
- **Verdict:** exact by itself; a pure *consumer* of S1–S6. Wrong id → wrong-but-"fresh" translation (S1) or orphan + "missing" (surfaced: `EditorHost.swift:1329`, `TranslationCellsSection.swift:44`). Fix S1, not this.

### S17. Fountain scene rows
- **Where:** `ReferenceTools` `list_scenes` id = (documentId, line location) (`Maugham/MCP/Tools/ReferenceTools.swift:31-33`); `FountainScript.sceneSummaries` (`FountainScript.swift:200`). **[R]**
- **Verdict:** positional, derived each read, nothing persistent keys on it found. Fine — a slugline *is* its position. (An MCP caller holding a scene id across an edit gets a dangling id; low stakes.)

### S18. The phone's writes
- **Where:** `MaughamPhone/Annotations/AnnotationWriter.swift:568-582`. Writes accept/revert/disposition lines by paragraph id; never an order, never a mint; marks step-2 only in a book at schema ≥ 11. Reads through Core's `Deriver`. **[R]**
- **Verdict:** exact; inherits S1 and S8 through Core.

### S19. Document identity (rename, move)
- **Where:** docId minted once (`DocIdShape`, `ProjectStore.newId`), stored in the manifest; op-log files named by docId; rename/move keep it; Duplicate re-stamps (pinned). **[R]** Fine as is. (Tripwire 18 guards the phone's `d_` prefix — a past guess site, now a contract.)

### S20. Two edits to one paragraph (RULING-70) and the safety net (RULING-69)
- **Verdict:** these are the *model* for the principle. "Later" is chosen by opId (save order) — an inference — but the replaced version is held as a Maugham note with Use The Other; "typed on top" is decided exactly by `prior == next` lineage (`ParagraphMembership.swift:61-86`). The net (`UnexplainedLoss`) is an explicitly named fallback that tells. Their accuracy still depends on S1: `prior` is recorded against the matcher's id (RULING-70 mechanism note: "`prior` nil on some non-mints and non-nil on some mints"). **[R]**

---

## 2. Synthesis

### (a) Root causes — how many missing facts there really are

| # | Missing fact | Where it is dropped | Sites |
|---|---|---|---|
| **A** | *Which paragraph(s) an edit touched, and which structural act it was* (type in / Return-split / join / paste vs. type / cut→paste move / undo of X) | `EditorCoordinator` → `Document.setFullText(text)`: the range, the act and the undo direction are known and the whole string is passed instead | S1, S2, S3, S4, S5, S6; and by inheritance S8's paragraph half, S9, S13's "made" guess, S15, S16, S20's `prior` |
| **B** | *The ids behind the rendered file* | ADR 0019's clean render; a device that opens before the history arrives re-mints | S7 |
| **C** | *Order as the writer's arrangement act* (not a whole list) | Order lines carry the full `sequence`; merge picks newest / rebases by list comparison | S10, part of S13 |
| **D** | *Nothing missing — the fact is in hand and not written* | Revert writes no order; Restore/append mint fresh ids | S11, S14 |
| **E** | *Which occurrence of words a note means* | A note stores quote+context, re-searched every derive | S8, S9 |

So: **one dominant fact (A)**, one structural fact (C), one occurrence fact (E, which is A at sub-paragraph grain), one render-boundary fact (B, now mostly fenced by RULING-71), and a handful of plain omissions (D).

### (b) Which single recorded facts retire the most sites

1. **The edit range + act at the keystroke (A).** Feed `setFullText` the committed `NSRange` and replacement (and a "split / join / paste / cut-token / undo" tag). Paragraphs outside the range keep their ids by position; the touched one keeps its id; Return keeps the id on the caret's leading half (a stated convention); a join names the absorbed id; a paste with a matching one-use cut token carries the cut id; a native undo of a deletion restores the old id (`restored:`). Retires S1–S6 outright and removes the error that S13, S15, S16 and S20 inherit. **No op-format or schema change is needed for the id part**: ops already carry ids per change; the change is only *how the Mac chooses them*. Mac-only, no paired release. The matcher stays as the named fallback for text that arrives without a range (Replace All, programmatic `applyExternalText`, MCP-less imports).
2. **Join/split as recorded facts for notes** (A, second half): e.g. an optional `joined: [{from, into}]` / `split: [{from, into, at}]` on the burst, so notes move (RULING-13) instead of being archived. Additive field, but an older reader that ignores it would still archive or hide — so it needs a schema raise (the 11/12 pattern) and a **paired** Mac+phone release.
3. **Write the target order on checkpoint revert (D, S11 / #163)** and **restore by id (`restored:`) in Restore/append (D, S14)**. Both use fields that already exist; no schema bump.
4. **Occurrence identity for span notes (E)**: the spike's compact signed mark record. New persisted shape (provenance field or companion record) → schema raise + paired release; biggest cost.
5. **Order intent (C)**: either an order line's *basis* (the order it started from) so a merge can detect two concurrent rearrangements and tell, or relative moves (approach B). Either is a new field whose meaning old readers can't honour → schema raise + paired release. A cheaper Mac-only step: detect at merge time (where `rebasedOrder` already computes "both reordered") and raise a Maugham note "the order here was changed on two devices" (RULING-73's mechanism; worked out, never written — but detection must then live in Core to be "on every device", which pushes it back to C).

### (c) Fine as they are

- **Membership (step 2):** explicit `created` / `removed` / `restored` with witnesses — already recorded at the act (S10 membership half).
- **Rewind** (S12): writes the target's whole order and removals.
- **RULING-72's words-only re-mint (S7)** when history truly hasn't arrived: the ids are not on this device; the guess is named, conservative (identical words only) and told ("may appear twice"). Improving it means B, not a better matcher.
- **RULING-70 / the safety net (S20):** the right shape of a fallback — a guess that tells, with a way back.
- **Bootstrap of an imported `.md`:** no ids exist; minting is correct.
- **Fuzzy display resolve** (`SpanAnchorResolver.resolve`) for *drawing* a stale note near where it was: acceptable as display; writes already use `resolveExact`.
- **Scene rows (S17), docId (S19), translation keying (S16), phone writes (S18):** exact or purely positional by nature; they only inherit S1.

### (d) What "identity and order are recorded at the act, never guessed from words; a guess is a named fallback that tells the writer" would require, by value to a writer

1. **Editor passes the edit range/act; ids chosen by range, not likeness (S1–S6).** Highest value: notes, translations and History stop jumping between look-alike lines, and stop being archived on split/join/cut-paste/undo — the everyday screenplay case. Cost: Mac editor + `Document.setFullText` + tests (the `RestorePairsEquivalenceTests` "1,2,3,new,4,5" pin flips; the spike's `PassageSessionCaptureTests`/observer is a ready harness; typing cost measured ≈ 0 for the observer). **No schema change, no paired release.** Must handle AppKit's quirks the spike found: the broad `editedRange` (use the proposed replacement), grouped undo callbacks, marked-text composition.
2. **Named fallback that tells.** Where the matcher still runs (no range available), a likeness reassignment among look-alikes should either mint fresh *and keep notes stale-on-text* (RULING-13) or raise a Maugham note; today it is silent. Mac-only if computed at the act; "on every device" needs Core + schema.
3. **Restore by id and in place (S11, S14).** Revert writes target order (#163); safety-net Restore and Recovered History write `restored: [oldId]` at the recorded place. Existing fields, no schema change. Writer sees the same paragraph — with its notes and translation — come back where it was.
4. **Join/split recorded so notes follow (RULING-13).** Additive op field; schema raise + **paired release** (phone must read it, or older phones show the note archived/orphaned).
5. **Ids behind the render (B).** A derived `.maugham/` id map beside each render (ids + visible-text hashes + the `.md`'s hash) would let Edit Anyway reuse the original ids exactly when the map matches the file; Core's re-mint already treats "a reused anchor is the original's own" (step-2 spec §Re-mints, F2). No op schema change (a new derived file). Low value now that RULING-71 locks such chapters.
6. **Occurrence identity for span notes (E).** The spike's compact mark record; schema raise + paired release; also needs the editor capture from item 1. Medium value (reviewers' notes on repeated words, moved passages).
7. **Order intent across devices (C).** Order-line basis or relative moves, plus a told note when two rearrangements collide. Schema raise + paired release; lowest frequency.

Spike (`origin/spike/passage-identity-169`, `experiments/passage-identity/README.md`) already proved, relevant to the above: the editor *can* supply committed ranges, undo groups and a cut token with ≈ 0 ms typing cost for a sparse observer (4,096 marks in order: 1.74 → 1.75 ms median); AppKit storage callbacks alone are insufficient (a move vs. copy needs the cut token; order of edits matters: `aa.` insert/delete in two orders → same text, different survivor); a signed per-burst record of marked fragments survives two restarts and two offline devices (24/24 placement decisions; withheld record → "placement unknown", zero writes); the `key`/`keeps` stale-accept bug (now fixed by `resolveExact`); and that paragraph id + byte-identical text cannot distinguish original, copy and gone. It did not prototype range-based *paragraph* id assignment in the shipping matcher — that remains untested.

### Open items this audit could not settle
- Whether a drag-move in NSTextView reaches `setFullText` as one call (S5 keeps its id) or two (it doesn't).
- Whether the stale-suggestion confirmation shows the writer which occurrence it will change (S8).
- Whether #164 and #167 T2 are actually closed by step 2 (code reads that way; issues still open, no closing test found by name).
