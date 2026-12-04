# A paragraph leaves only when someone deletes it (step 2)

Status: APPROVED by Denver, 2026-12-03 (approach A; T-2 "keep"; the five calls; read-only ids-only census OK). Issue #162; step 1 is `2026-12-02-paragraph-order-step1-design.md` (built on `claude/hardening-2026-11-30c`, unreleased).

## Why

A line carrying `sequence` replaces the whole paragraph order, and `Document.reconcile` drops every paragraph the winning order does not name. So the order is read as "these are all the paragraphs" when the writer only meant "this is how I arranged mine". It cannot tell **deleted** from **never seen**. Step 1 stopped a Mac writing an order it did not change; the cause remains, and three known limits pinned in `ParagraphOrderTests` follow from it:

- **I-1:** a partly reused re-mint. Typing in its newly minted paragraphs leaves the text.
- **T-1:** a re-mint where both Macs then write. One writer's words leave the text.
- **T-2:** typing in a paragraph the other Mac deleted. Written typing leaves; pending typing is kept.

The same cause also hits two Macs that both change the order while apart (`test_notFixed_bothMacsAddAParagraphWhileApart`).

## Goal

A paragraph is in the text unless someone deleted it **having seen its latest words**. Nothing a writer typed leaves the text because another device had not yet heard of it. Words already in History stay there either way.

## Rulings this rests on

- **T-2 (Denver, 2026-12-03, "keep"):** you typed in a paragraph on one Mac while, unseen, the other Mac deleted it. When they sync, the paragraph comes back with your words, where it was. You can delete it again. Filed as RULING-68; it applies RULING-20 (default safe where intent is unclear).
- **RULING-67 stands:** a paragraph whose lines are no longer trusted (revocation, retirement, registry Restore: lines that *depart* a merge) leaves. That is trust, not deletion, and this design does not change it.

## Approaches

- **A, chosen. Deletions recorded on the order line.** Lines carry an order only when the writer changed it, as step 1 already does. A new optional field lists the paragraphs the writer deleted, each with the change it deleted (its witness). Membership comes from text plus explicit deletions; the order line only arranges.
  - Pros: smallest change. Old phones ignore the field: synthesized `Codable` drops unknown keys, and the seal and chain hash the line's bytes. No paired release is forced.
  - Con: if both Macs rearrange while apart, the newer arrangement wins, though nothing leaves the text.
- **B. Every add and move records its own position.** Both Macs' moves would merge, but it means rewriting order handling everywhere (rewind, checkpoints, split, paste), and a new line kind old phones can't read forces a paired release. Rejected: it gains only the merging of rearrangements, which loses no words under A.
- **C. Each order line records the order it started from.** With several devices there is no single starting point; it needs a seen-set per device. Rejected as fragile and hard to reason about.

## The rule (approach A)

**1. Deletion is explicit.**
- A line may carry `removed: [{paragraph_id, witness}]`.
- `witness` is the opId of the text change that this device's derived state held as the paragraph's latest when the writer deleted it.
- Every act that takes a paragraph out of the text writes one entry:
  - typing or cutting it away
  - a join (the joined-away paragraph)
  - Delete
  - rewind (each paragraph the target lacks)
  - recovery that drops a paragraph
  - suggestion revert where it removes one (an accept never removes: it writes into the paragraph in the text its note means, through the re-mint aliases, and is refused where that paragraph has left, final review F1)
- Checkpoint revert (the History sheet's partial restore) is not among them: it brings back each paragraph the target holds and the present lacks (`restored`, rule 3) and takes nothing out. Restoring the order is #163.
- The builder enumerates these from the code, not from this list. Every writer of `sequence` today is in the grep the plan must start from: `sequence:` in `Maugham/OpLog`.

**2. Membership.** A paragraph is a member when it has text from a manuscript-applying line (`Deriver.appliesToManuscript`), its creation is trusted (rule 2a), and no removal covers it. A removal **covers** a paragraph when the paragraph's latest *visible* text equals the visible text at its witness change, where visible means as rendered to the `.md` (ADR 0019: anchors stripped; `MarkdownDisplayFilter.stripAnchors`, whose per-paragraph trim of leading and trailing whitespace is accepted: an indentation-only edit doesn't reopen a deletion). Compare text, not opIds: a write that adds no visible words (the load's anchor splice, a merge's rebase of text already held, a recovery burst re-stating text) must not bring a deleted paragraph back, and any write that adds words the deleter never saw does, as T-2 requires. *(Builder check Q4; my call.)*

**2a. RULING-67 without a synced deletion.** A departure is trust, not deletion, so the merge writes no removal for it. Instead, creation is explicit and must be trusted:
- A step-2 line that mints paragraphs lists them in `created: [paragraph_id]`. (Not inferred from `prior == nil`: the Task 2 check found mints written with a non-nil `prior`, when several keystrokes fold into one burst, and non-mints written with `prior == nil`, in restore, revert and rebase.)
- Computable form: a paragraph's creation is trusted when a handed step-2 line marks it `created`, or a handed old line (no `order_rule`) gives it text. Untrusted lines are never handed, so their marks are invisible. The one case this admits beyond the intent (an untrusted step-2 creation that a trusted old-build Mac then typed in) is a rare mixed-build edge; accepted.
- So a writer's step-2 typing in a paragraph whose creating line departed edits a paragraph that no longer exists for this Mac. It stays in the log and History, but it is not a member. This keeps `test_aRevokedParagraphTypedInJustBeforeTheRevocationLeaves` and `…DuringTheRevocationsReReadLeaves` passing and M9-OL-030 true.
- Restoring a removed paragraph (undo, rewind, revert) does not mark it created; its original creation still stands.
- *(Builder check Q1, amended after the Task 2 check; my call, and the reading of RULING-67 that changes nothing Denver ruled.)*
- A writer that mints without marking would make a paragraph vanish. Task 4's census pins that every mint is marked.

**3. Restoring is explicit.**
- Undo of a delete, rewind, restore and checkpoint revert bring a paragraph back on a step-2 line. The line lists it in `restored: [paragraph_id]` and writes its text as a change.
- A removal covers a paragraph only if the removal is newer, by opId, than that paragraph's latest `restored` mark. Text comparison alone can't tell a restore from a rebase re-stating the same words.
- A writer's removal resolves through the re-mint alias map (Re-mints, below) and names the original. Deleting a duplicate copy while its original is still in the order writes no removal: the writer took out a duplicate, not the paragraph.
- Naming a paragraph in an order never brings it back. Otherwise a stale order from a device that missed the deletion would resurrect it: the same bug, the other way round.
- A removal whose witness line is not among the handed (trusted) lines covers nothing, so the paragraph is kept: keep, never lose.
- *(Task 2 review; my call.)*

**4. Order.**
- The newest order line arranges the members it names.
- A member it does not name goes immediately after the paragraph that preceded it in the newest order line that does name it, applied repeatedly. With no such line, it goes in first-appearance order at the end.
- Names of non-members are skipped.
- This must be deterministic, and independent of the order lines arrive in, as `derive` is today.

**5. One place.**
- `Deriver.derive` (MaughamCore) returns `sequence` already resolved to the members in order. Every caller walks `sequence` today and gets the new behaviour without change: about 35 call files across Mac, phone and Core.
- In a log holding a step-2 line `Document.reconcile` has nothing to trim. It stays, because a log with no step-2 line still keeps every id ever given text in `paragraphs` and needs the trim. As built (Task 5) nothing was retired: `reconcile`, `aReMintWentQuiet`, the first-burst anchor, `derivedOrder`, `recoveredOrder` and `leftWithTheirLines` all stay, each still needed by a log with no step-2 line, or by step-2 logs too (`recoveredOrder`, `leftWithTheirLines`).
- `deriveWithSequenceFallback`, `logHoldsAnOrder`, `derivedOrder`, `recoveredOrder` and `RecoveredHistory`'s orphan accounting must be re-argued against the new rule, not assumed.

## Old lines

- **Every manuscript-applying line a step-2 build writes carries the marker**, text-only bursts included, so the fold can tell old typing from new. *(Builder check Q3; my call.)*
- **A log with no step-2 line derives exactly as today, byte for byte**, including T-2 between two old builds and quiet re-mints in old logs.
- **Mixed logs.** Fold in opId order: an old order line resets membership to the ids it names (today's meaning) and old text lines apply as today; step-2 lines apply rules 1–4. A step-2 text change to an id the last old order omitted is kept (T-2).
- **A Mac still on an old build** keeps writing whole orders, and its stale order can bring back a paragraph a step-2 line removed. Accepted: refusing old lines would lock that Mac out until updated, which is worse. The updater moves Macs forward and the release notes say to update every Mac. Acceptance 4 applies to step-2 lines.

## Re-mints

A re-mint is a later bootstrap: a Mac opened the chapter from a copy of the `.md` before the history arrived and minted fresh ids for text that already exists. Under rule 2 the copy would show the chapter twice. Once the log holds a step-2 line, `Deriver` folds each copy onto the original ids (`ReMintPlan`, MaughamCore), as built in Task 3:
- **One alignment per re-mint, decided before the fold**, in opId order, against the whole log's text sets of the candidate roots (every text of every id that resolves to that root through the aliases decided so far). Arrival order, a later delete and undo, or a rebase cannot re-align anything.
- **Removed originals count as candidates**, placed where they stood in first-appearance order, so a stale copy of a deleted paragraph aliases onto it and stays deleted.
- **A reused anchor is the original's own** (final review F2): an id the re-mint marks `created` that was named before it (the first bootstrap, an earlier step-2 `created`, an earlier old order, an earlier re-mint's copy) never aliases and never applies the snapshot's text.
- **The alignment**, in order: anchors on texts unique on both sides; unique leftovers wherever they sit; the extension of a matched pair to neighbours whose texts agree; the gaps between matched neighbours; leftovers and the extension again.
- **Unflushed text** (last): a copy paragraph whose words no line holds aliases by position where that is unambiguous (a hole of at most 3 between matched neighbours, or a gap of k ≤ 3 facing exactly k paragraphs of the order standing at the re-mint, interior or at either end). Its own Mac flushes the words under the original's id. Residual: an unflushed new paragraph whose text changes again before its first flush stays near-twice; nothing is lost.
- **An alias's bootstrap text is never applied**, so a stale copy never overwrites newer words.
- **Lines under a copy id resolve through the final alias map**: typing, removals, restores and order names mean the original.
- **A copy paragraph that matches nothing stays a member** under its own id, placed after its aliased neighbour by the re-mint's own order: words may show twice, never go missing.

First-bootstrap-wins still decides whose bootstrap order counts. A log with no step-2 line keeps step 1's handling (`Document.aReMintWentQuiet`).

## The phone

- The phone writes text changes and annotations, never an order, and mints no paragraphs. It reads through Core's `Deriver`, so a phone on this build gets the new rule with no phone code change. Verify with `./scripts/test.sh phone`.
- An older phone ignores `removed` and derives with today's rule. In the rare cases above it shows today's result until updated; nothing it writes is wrong. So the Mac release is not paired by force. Pairing it is Denver's call at release time, and the phone notes must say what an older phone shows.

## Non-goals

- Merging two Macs' rearrangements (approach B).
- Checkpoint revert restoring order (#163) and the accept-crash hole (#164). Separate issues; but rewind must write removals and restoring changes under this rule, and revert restoring changes, since they are writers of order.
- Compaction or log growth. `removed` entries are small and only on lines that delete.

## Anti-goals

- Any word the writer typed leaving the text without a deletion that saw it.
- A chapter shown twice.
- An existing project's text changing on upgrade, except the T-2-shaped cases, which the census counts.

## Constraints

- No schema bump that refuses old readers.
- Every load still goes through `Document.load` (CLAUDE.md).
- Tripwire 44: `Deriver.appliesToManuscript` stays the one classifier; any new caller is named in its list.
- Tripwire 19: the rule lives once, in Core.
- Register: read `register/reconciliation/OpLog.claims.json` first.
  - M9-OL-029 and M9-OL-030 and RULING-67's filings change.
  - The new T-2 ruling gets a number (RULING-68).
  - `test_notFixed_bothMacsAddAParagraphWhileApart` is expected to flip to passing: both Macs' additions are members. Their relative order follows rule 4.
- ADRs 0016 and 0019 are amended where they define order or the re-mint.

## Acceptance

1. Every case in step 1's review table and in #162's "cases reproduced" keeps all words: 8 of 8 paragraphs, 24 of 24, the split's tail.
2. `test_knownLimit_I1_…`, `test_knownLimit_T1_…` and `test_notFixed_bothMacsAddAParagraphWhileApart` pass without `XCTExpectFailure`. `test_open_T2_…` is rewritten to the "keep" ruling.
3. A delete on one Mac seen by the other: the paragraph leaves on both. An undo brings it back on both.
4. A stale order that names a deleted paragraph does not bring it back.
5. A log with no step-2 line derives byte-identically to today, pinned over the existing fixtures and the step-1 suites. RULING-67's two pins still pass.
6. **Census (needs Denver's OK; read-only, ids only, no text, no iCloud downloads, as on 2026-12-02).** Over the real projects, compare old and new membership per document and count differences by shape. Expected: zero, or only T-2-shaped. Any other difference stops the merge.
7. Gates: core, fast, full, phone, register; a whole-branch review before merge.

## Left to the builder

- The field's exact name and encoding.
- The cheapest way to carry each paragraph's latest change opId in a Document. It probably sits beside `paragraphs` in `DerivedState`.
- How `PendingBuffer` computes removals: ids in the order it last took in, minus ids in the order it emits.
- Whether `reconcile` survives.
- How the plan is split, under 10 tasks per plan.
- Keeping the alias map and the "texts ever held" index cheap on a long log; derive is on the load path.
- The rule above is the contract. Where code disagrees with it, stop and report; don't bend the rule.

## Calls made after the builder check (for Denver to check)

1. Deletion coverage compares visible text, not opIds, so housekeeping writes never bring a deleted paragraph back.
2. RULING-67 is kept through trusted creation: a departed paragraph leaves without a synced deletion.
3. The re-mint fold is deterministic in `Deriver` (alias by any past text), not a write by the re-minting Mac. The alignment is anchors-first (see Re-mints), not a strict longest common subsequence.
4. Every step-2 manuscript line is marked; a log with no step-2 line derives exactly as today.
5. An old-build Mac's stale order can still bring a deleted paragraph back until that Mac updates.
