# A paragraph leaves only when someone deletes it (step 2)

Status: approach A chosen by Denver, 2026-12-03 ("a"); T-2 ruled "keep" the same day. Full design. Issue #162; step 1 is `2026-12-02-paragraph-order-step1-design.md` (built on `claude/hardening-2026-11-30c`, unreleased).

## Why

A line carrying `sequence` replaces the whole paragraph order, and `Document.reconcile` drops every paragraph the winning order does not name. So the order is read as "these are all the paragraphs" when the writer only meant "this is how I arranged mine". It cannot tell **deleted** from **never seen**. Step 1 stopped a Mac writing an order it did not change; the cause remains, and three known limits pinned in `ParagraphOrderTests` follow from it:

- **I-1:** a partly reused re-mint. Typing in its newly minted paragraphs leaves the text.
- **T-1:** a re-mint where both Macs then write. One writer's words leave the text.
- **T-2:** typing in a paragraph the other Mac deleted. Written typing leaves; pending typing is kept.

The same cause also hits two Macs that both change the order while apart (`test_notFixed_bothMacsAddAParagraphWhileApart`).

## Goal

A paragraph is in the text unless someone deleted it **having seen its latest words**. Nothing a writer typed leaves the text because another device had not yet heard of it. Words already in History stay there either way.

## Rulings this rests on

- **T-2 (Denver, 2026-12-03, "keep"):** you typed in a paragraph on one Mac while, unseen, the other Mac deleted it. When they sync, the paragraph comes back with your words, where it was. You can delete it again. RULING number to be allocated in the register; it applies RULING-20 (default safe where intent is unclear).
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
  - rewind, partial restore and checkpoint revert (each paragraph the target lacks)
  - recovery that drops a paragraph
  - suggestion accept or revert where it removes one
- The builder enumerates these from the code, not from this list. Every writer of `sequence` today is in the grep the plan must start from: `sequence:` in `Maugham/OpLog`.

**2. Membership.** A paragraph is a member when it has text from a manuscript-applying line (`Deriver.appliesToManuscript`) and no removal covers it. A removal **covers** a paragraph when its witness *equals* the opId of that paragraph's latest text change. Equality, not ≥: any other latest change means somebody wrote words the deleter never saw, and T-2 says keep them.

**3. Restoring is writing.**
- Undo of a delete, rewind, restore and checkpoint revert bring a paragraph back by writing its text as a new change. The new change is never the witness, so the paragraph is a member again.
- Naming a paragraph in an order never brings it back. Otherwise a stale order from a device that missed the deletion would resurrect it: the same bug, the other way round.

**4. Order.**
- The newest order line arranges the members it names.
- A member it does not name goes immediately after the paragraph that preceded it in the newest order line that does name it, applied repeatedly. With no such line, it goes in first-appearance order at the end.
- Names of non-members are skipped.
- This must be deterministic, and independent of the order lines arrive in, as `derive` is today.

**5. One place.**
- `Deriver.derive` (MaughamCore) returns `sequence` already resolved to the members in order. Every caller walks `sequence` today and gets the new behaviour without change: about 35 call files across Mac, phone and Core.
- `Document.reconcile` then has nothing to trim; keep it as an assertion or delete it.
- `deriveWithSequenceFallback`, `logHoldsAnOrder`, `derivedOrder`, `recoveredOrder` and `RecoveredHistory`'s orphan accounting must be re-argued against the new rule, not assumed.

## Old lines

- **Lines written before step 2** carry no `removed`. For them, keep today's meaning: a pre-step-2 order line sets membership to exactly the ids it names. The pins below prove that an all-old log derives exactly as today.
- **Mixed logs.** Fold in opId order: a pre-step-2 order line resets membership; step-2 lines then apply removals.
  - One deliberate difference: a text change *newer* than every order line, to a paragraph the newest old order omits, is kept. That is the T-2 case.
  - The builder must say whether any real log has that shape. See acceptance, the census.
- **The marker** is a step-2 line: one that carries `removed`, even empty, whenever it carries `sequence`. A step-2 build writes it on every order line. An absent field means an old line.
- **A Mac still on an old build** keeps writing whole orders and keeps today's loss. The release notes say to update every Mac.
  - The updater already moves Macs forward. No refusal of old lines; the cost of refusing (a Mac locked out until updated) is worse than the loss it prevents.

## Re-mints (I-1, T-1)

**The problem.** A re-mint is a second bootstrap: a Mac opened the chapter from a copy of the `.md` before the history arrived, and minted fresh ids for text that already exists under the original ids. Under the membership rule, those fresh ids have text and nobody deleted them, so the chapter would show **twice**. This must not ship.

**Required.** When a Document takes in a log in which its own bootstrap is a re-mint (`aReMintWentQuiet`'s neighbourhood, `Document+ExternalChange.swift`):
- It folds its re-minted paragraphs onto the original ids where the alignment is unambiguous: same position and same text before the writer's typing.
- It writes the writer's typing as changes to the original ids.
- It removes the re-minted ids, each with its own witness.
- Where alignment is ambiguous, the re-minted paragraph stays as a member: duplicated words, never lost words.

**Result.** Both I-1 and T-1 then keep both writers' words. `test_knownLimit_I1_…` and `test_knownLimit_T1_…` flip from expected failures to passing pins.

**A re-mint whose Mac never takes in the real log** (closed before sync) leaves its bootstrap's ids with text and no order line naming them.
- They must not appear as duplicates on the other Macs.
- Rule: a re-mint bootstrap's paragraphs are members only once a line from that device, after the bootstrap, names them in an order or changes their text. First-bootstrap-wins already skips its order; this extends it to membership.

## The phone

- The phone writes text changes and annotations, never an order, and mints no paragraphs. It reads through Core's `Deriver`, so a phone on this build gets the new rule with no phone code change. Verify with `./scripts/test.sh phone`.
- An older phone ignores `removed` and derives with today's rule. In the rare cases above it shows today's result until updated; nothing it writes is wrong. So the Mac release is not paired by force. Pairing it is Denver's call at release time, and the phone notes must say what an older phone shows.

## Non-goals

- Merging two Macs' rearrangements (approach B).
- Checkpoint revert restoring order (#163) and the accept-crash hole (#164). Separate issues; but revert and rewind must write removals and restoring changes under this rule, since they are writers of order.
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
  - The new T-2 ruling gets a number.
  - `test_notFixed_bothMacsAddAParagraphWhileApart` is expected to flip to passing: both Macs' additions are members. Their relative order follows rule 4.
- ADRs 0016 and 0019 are amended where they define order or the re-mint.

## Acceptance

1. Every case in step 1's review table and in #162's "cases reproduced" keeps all words: 8 of 8 paragraphs, 24 of 24, the split's tail.
2. `test_knownLimit_I1_…`, `test_knownLimit_T1_…` and `test_notFixed_bothMacsAddAParagraphWhileApart` pass without `XCTExpectFailure`. `test_open_T2_…` is rewritten to the "keep" ruling.
3. A delete on one Mac seen by the other: the paragraph leaves on both. An undo brings it back on both.
4. A stale order that names a deleted paragraph does not bring it back.
5. An all-old log derives byte-identically to today, pinned over the existing fixtures and the step-1 suites.
6. **Census (needs Denver's OK; read-only, ids only, no text, no iCloud downloads, as on 2026-12-02).** Over the real projects, compare old and new membership per document and count differences by shape. Expected: zero, or only T-2-shaped. Any other difference stops the merge.
7. Gates: core, fast, full, phone, register; a whole-branch review before merge.

## Left to the builder

- The field's exact name and encoding.
- The cheapest way to carry each paragraph's latest change opId in a Document. It probably sits beside `paragraphs` in `DerivedState`.
- How `PendingBuffer` computes removals: ids in the order it last took in, minus ids in the order it emits.
- Whether `reconcile` survives.
- How the plan is split, under 10 tasks per plan.
- The rule above is the contract. Where code disagrees with it, stop and report; don't bend the rule.
