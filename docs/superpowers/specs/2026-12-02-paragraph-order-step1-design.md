# A Mac's typing no longer drops another Mac's paragraphs (step 1)

Status: approved by Denver, 2026-12-02 ("yes" to doing this before the rest of batch 3, in two steps; "It leaves" to the revocation question). Short design.

**The defect.** A line carrying `sequence` replaces the whole paragraph order, newest opId wins (`Deriver.derive`), and `Document.reconcile` drops paragraphs not in it. Lines carry an order even when the writer changed none: the first burst after every load, every 50th burst (`sequenceKeyframeInterval`), and the burst that `handleExternalLogChange` flushes on entry with the pre-merge order. So a Mac that opened a chapter before another Mac's new paragraphs arrived, and typed one word, takes them out of the text on every Mac; a deletion comes back. Words stay only in the log; nothing tells the writer. Released (v0.49.2). Reproduced in a review on 2026-12-01; the cases are in `.superpowers/sdd/2026-11-30-hardening-issues-153-157/task-1c-review.md` (copy the reviewer's table there if absent). Denver's real projects, read-only count 2026-12-02: no paragraph dropped by a device that had never named it.

**Concept.** An order line means "these are all the paragraphs" when it only meant "this is how I arranged mine". Step 2 (own design, both apps) makes a paragraph leave only by an explicit deletion. Step 1 stops writing order the writer did not change, and stops an open document writing a stale one.

**Goals.**
1. A line carries `sequence` only when this Mac's writer (or an act of theirs: rewind, restore, recovery, delete, split, move, paste) changed the order since the order this Document last took in. Not on the first burst after load and not at a keyframe floor, unless the log has no order at all (legacy/fresh: then the anchor stays as today).
2. An open Document takes in a merge's order before it emits its own: the entry flush and any flush during the merge (burst timer, ⌘S, a check, a second merge) emit an order rebased on the merged one, never the pre-merge one. Reuse `Document.rebasedOrder`.
3. RULING-67 (Denver, 2026-12-02, "It leaves"): a paragraph that leaves because its lines are no longer trusted (a revocation, retirement, a registry Restore: ops that DEPART a merge) leaves even if this writer typed in it during the merge. Their typing stays in the log. Typing in a paragraph that a peer merely deleted is kept (RULING-20, Task 1c). Leaving at a moment typed just before versus during must give the same answer for a departure.

**Non-goals.** Two Macs that both changed the order while apart (both lines are real order changes; step 2). Checkpoint revert not restoring order, and the accept-before-burst crash hole: separate issues, not here.

**Keep.** Old logs derive as today. Every line already written keeps its meaning; no schema change; the phone is untouched (it writes no order). Rewind, recovery and `deriveWithSequenceFallback` must still find an order wherever they need one: prove it, don't assume (ADR 0016 and `docs/superpowers/specs/2026-06-09-oplog-growth-design.md` §4 say why the first-burst anchor and the floor exist; the T1–T6 pins there must still hold or be re-argued).

**Also from the Task 1c review.** M9-OL-028's statement and v0.49.3's line overstate 1c (I-2, m7); m1 (a paragraph from another merge treated as the writer's), m3 (seal comment), m6 (AREA words lost).
