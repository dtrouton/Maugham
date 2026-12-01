# Sync never changes the manuscript to settle a note (RULING-33 withdrawn)

Status: approved by Denver, 2026-12-01 ("yes", to "Shall I go with 1 now and file 2?"). Short design.

**Why.** `Document.repairRejectedButSplicedAnnotations` rewrites a paragraph at a merge so that a rejected note's words are out. It decides by `live == accept.next`, so it cannot tell the writer's typing from the accept's own text, and released builds can put old words over hand-typed ones. The clash underneath ("accepted" is both what the writer said and a promise about the text) is in `docs/superpowers/notes/2026-12-01-suggestion-intent-analysis.md`.

**Goal.** No merge changes a paragraph to settle a note, and a reject that beats an accept makes the merge write nothing. (The orphan sweep still archives open notes on a paragraph a merge dropped.) A reject that beats an accept behaves as archive and stet over an accept already do: the note says what was pressed last, and the words stay until the writer takes them out (Reopen, Accept, Revert; or by hand where Accept refuses).

**Non-goals.** Any change to how a status is derived, to rewind, checkpoints, figures, the doors or the rows. No schema bump. No new UI (option 2 is filed as its own issue).

**Keep.** Decoding and folding of `claudeReject` lines that carry changes, `SynthesisSource.rejectConvergence`, and the History wording: old logs and older Macs hold and write them. An older Mac still runs the repair and its line syncs, so every Mac must be updated; release notes say so. The `.changedSinceApplied` sentence keeps "archive" for the same reason.

**Approaches considered.** (1) Remove the repair only: picked. (2) Also show "Also accepted on another device" with Revert: filed for later; a fact of history, not "this change is in the text", because `spliceLive` ignores typing. (3) Accepted sticks: `2026-12-01-text-decides-status-design.md`, shelved. (4) Derive note state from the text's own history: for the collaboration milestone.

**Separate, not dependent on this.** Two suspected word-loss paths, each test first and fixed only if the test fails: typing during a merge's load; an accept's text re-emitted by a later burst after a Revert elsewhere.
