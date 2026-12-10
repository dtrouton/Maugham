# Told-not-silent: the update gate and the paired release — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a build that does not know the told rule cannot write to a book that holds told-rule lines; the phone writes under the rule only in such a book; a revert that replaces words its writer never saw raises a note; and the branch is ready for a paired Mac + phone release.

**Architecture:** the project schema number rises 10 → 11. A new Mac raises an existing book to 11 when it opens it, before any chapter loads, and keeps its in-memory number at 11 or above so every later save carries it. Older builds already refuse a manifest above their own number (`ProjectManifest.decodeGuardingSchema`), so nothing new is needed on their side. The phone asks the book's number at each press. The revert note is a change to the one fold in Core, so both apps and every device derive it alike.

**Tech Stack:** Swift, MaughamCore (SPM), the Mac app's `DocumentStore`, MaughamPhone's `AnnotationWriter`.

**Spec:** `docs/superpowers/specs/2026-12-04-told-not-silent-design.md` — "Decided by Denver, 2026-12-04" item 1 (the gate, its three stated limits) and "Decided by Denver, 2026-12-09" (the phone and schema 11; the revert note).

## Global Constraints

- The number is 11. Old *logs* still derive as before; only old *builds writing* are refused. No migration.
- The gate binds at an old build's next open, not at once: an old Mac with the book already open keeps writing, and its next structural save can put a lower number on disk. The handling of old order lines arriving after new-style lines stays; nothing is deleted on the strength of the gate.
- Raise only: nothing in this plan lowers a number, on disk or in memory. A manifest above this build's own number is still refused and archived, as today.
- The raise never costs the writer an edit or an open: if the manifest cannot be written the book still opens, the failure is logged, and the next open tries again.
- The narrowing gate stays at `narrowingSchemaVersion` (9) and is not touched.
- Anything both apps decide is decided once, in Core (tripwire 19).
- Manifest bytes reach disk only through `ProjectManifest.encodeForDisk` and the store's coordinated door (`writeManifest`).
- Property suite (`ToldNotSilentPropertyTests`) stays green and inside its 24 s budget; its acceptance counts may only change in the direction of fewer untold losses, and any change is reported with the before and after numbers.
- Gates: `./scripts/test.sh core` after any Core change; `./scripts/test.sh full` (skip ceiling 16) and `./scripts/test.sh phone` before a task is reported done. `./gen.sh` after adding a file. Never background a gate.
- Commit trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Review Focus

1. **An old Mac lowers the number mid-session.** A new Mac that adopts a manifest at 10 from an old Mac's save must still write 11 on its own next save, and must not loop with the old Mac (each adoption causes at most one write, and only when this Mac next saves). Task 2.
2. **The book cannot be raised** (read-only folder, coordinated write fails). It opens, typing works, the failure is logged, nothing throws to the writer. Task 2.
3. **A book at 11 that an old Mac's save lowered to 10, with told-rule lines in it, opened on the phone.** The phone writes plain lines (the number is what it asks, not the log) and still shows the notes that are there. Task 3.
4. **A revert whose words the writer did see.** The ordinary Reopen & Revert (the reverting device had the accepted text on screen) raises no note and still ends a note where it did before (R9). Task 4.
5. **A manifest with no readable number** (torn write, mid-sync). The phone treats it as not yet at 11 and writes plain; the Mac's raise does nothing and logs. Tasks 2, 3.

---

### Task 1: Schema 11 in Core

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/ProjectManifest.swift` (`currentSchemaVersion`, its doc comment)
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/` (the existing manifest schema tests; find them by `currentSchemaVersion`)

**Interfaces:**
- Produces:
  - `ProjectManifest.currentSchemaVersion == 11`
  - `public static let toldSchemaVersion = 11` — the number the told rule requires; deliberately its own constant, as `narrowingSchemaVersion` is, so a later bump for unrelated content does not move it.
  - `public static func holdsTheToldRule(schemaVersion: Int?) -> Bool` — true iff the number is non-nil and `>= toldSchemaVersion`. The one spelling of the question; Tasks 2 and 3 ask it.

- [ ] **Step 1:** failing tests: `currentSchemaVersion == 11`; `holdsTheToldRule` is false for nil, 9, 10 and true for 11, 12; `decodeGuardingSchema(_, ceiling: 10)` refuses a manifest encoded at 11 with `SchemaTooNewError(found: 11, supported: 10)` (this is the old build's side of the gate, stood in for by the ceiling); a manifest constructed with the default init encodes at 11.
- [ ] **Step 2:** run `./scripts/test.sh core`; the new tests fail.
- [ ] **Step 3:** make the change. Extend the constant's doc comment with a `10 → 11` paragraph in the style of the others: what 11 means (a build that knows order rule 3 has opened the book), that an existing book is raised at open by the Mac and not by content (`contentSchemaFloor` is unchanged), and that it is a paired Mac + phone release.
- [ ] **Step 4:** fix every test and fixture across the three targets that names 10 as the current number. Use the constant where the test means "current"; keep a literal where the test means "a schema-10 book". Run all three gates.
- [ ] **Step 5:** commit.

### Task 2: The Mac raises a book at open and keeps it raised

**Files:**
- Modify: `Maugham/Stores/DocumentStore+Registry.swift` (beside `healTheSchemaGateIfNarrowed`), `Maugham/Stores/DocumentStore.swift` (the open, and `handleManifestChanged`'s adoption)
- Test: `MaughamTests/Stores/` (new file `ToldSchemaGateTests.swift`; `./gen.sh` after adding it)

**Interfaces:**
- Consumes: `ProjectManifest.toldSchemaVersion`, `holdsTheToldRule(schemaVersion:)`, `ProjectManifest.raising(_:toAtLeast:)`, `readManifest()`, `writeManifest(_:)`.
- Produces: `func raiseTheToldGate() async` on `DocumentStore`. Never throws.

Read first: `healTheSchemaGateIfNarrowed` and `gateOldBuildsOut` in `DocumentStore+Registry.swift`, and their doc comments. The new function is the same shape as the heal with no register question: if the number on disk is readable and below `toldSchemaVersion`, write the manifest back through `raising(..., toAtLeast: toldSchemaVersion)`; then, on both paths, set the live `ProjectStore`'s in-memory number to at least `toldSchemaVersion` (never downwards), as `gateOldBuildsOut` does for 9.

Two differences from the heal, both required:
- **It is awaited in the open, before the open returns**, not detached. A told-rule line must not reach disk in a book whose gate is not yet written. The cost when the book is already at 11 is one minimal read of the number.
- **Adoption keeps the number.** Where `handleManifestChanged` adopts an incoming manifest below `toldSchemaVersion`, the adopted in-memory copy's number is `toldSchemaVersion`. No write happens at adoption; the next ordinary save carries it.

Before writing code, list every production path that opens a book for writing and confirm each passes `DocumentStore.open` (the MCP server's, a Collection piece promoted to its own project, `ProjectFactory`). Report the list. A path that does not is a finding to report, not to fix silently.

- [ ] **Step 1:** failing tests, each on a real project folder under `TestTemp.root`:
  - `test_openingABookAtTenRaisesItToEleven`: write a manifest at 10, open, assert the number on disk is 11 and the rest of the manifest is unchanged (decode both, compare with the number set equal).
  - `test_aBookAlreadyAtElevenIsNotRewritten`: bytes on disk are identical before and after the open.
  - `test_aStructuralSaveAfterAdoptingAnOlderManifestWritesEleven` (Review Focus 1): open; put a manifest at 10 with one renamed chapter on disk as another device would; let the store adopt it; assert disk still says 10 (no write at adoption); perform one structural save; assert disk says 11 and carries the rename.
  - `test_aBookThatCannotBeRaisedStillOpens` (Review Focus 2): make the manifest unwritable; the open succeeds and a document loads.
  - `test_aManifestWithNoReadableNumberIsLeftAlone` (Review Focus 5).
  - `test_anOlderBuildRefusesTheRaisedBook`: after the open, `decodeGuardingSchema(bytes, ceiling: 10)` throws `SchemaTooNewError`.
  - `test_aNarrowedBookAtNineIsRaisedToEleven`: the narrowing gate and this one do not fight; the result is 11.
- [ ] **Step 2:** run them; they fail.
- [ ] **Step 3:** implement.
- [ ] **Step 4:** the disable experiment: comment out the call in the open, confirm the first test fails, restore it. Say so in the report.
- [ ] **Step 5:** existing tests that pin "an un-narrowed book's save is byte-for-byte unchanged" or a book staying at its old number after an open will now be wrong where they go through the open. For each, decide from its doc comment whether the pin is about the save door (keep it, drive it without the open or at 11) or about the open (update it). List each in the report with which it was.
- [ ] **Step 6:** all three gates; commit.

### Task 3: The phone writes under the told rule only in a book at 11

**Files:**
- Modify: `MaughamPhone/Annotations/AnnotationWriter.swift` (`underTheToldRule` and its three callers)
- Test: `MaughamPhoneTests/PhoneToldAcceptTests.swift`

**Interfaces:**
- Consumes: `ProjectManifest.holdsTheToldRule(schemaVersion:)`, `ProjectManifest.schemaVersion(of:)`.
- Produces: `underTheToldRule(_ op: Op, bookHoldsTheRule: Bool) -> Op` — marks only when the op carries changes and the book holds the rule.

The number is read at the press, from the manifest on disk, through the phone's own coordinated read (the one `PhoneFigureBook` and `ProjectsBrowser` use), with the minimal `schemaVersion(of:)` probe and never a full decode. An unreadable manifest or number is "does not hold the rule". The phone writes no manifest and raises nothing (tripwire 41's neighbourhood: the phone is not a registry or manifest writer).

- [ ] **Step 1:** failing tests:
  - in a book at 10, an Accept that carries words writes a line with `orderRule == nil`, and a Mac deriving that log sees no note from it;
  - in a book at 11 the existing told-accept tests still pass unchanged (they must now build their fixture at 11; if a fixture has no manifest, give it one);
  - Review Focus 3: a book at 10 whose log already holds a told-rule Mac line and an open note — the phone still lists the note, and its own Accept is plain;
  - Review Focus 5: no readable number ⇒ plain.
- [ ] **Step 2:** run; fail. **Step 3:** implement. **Step 4:** update the function's doc comment and `MaughamPhone/AREA.md` (within its word budget; `DocBudgetTests`). **Step 5:** phone and full gates; commit.

### Task 4: A revert over words its writer never saw raises a note

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/ParagraphMembership.swift` (the fold's `told` kinds and `EndsRecords` choice, lines ~247–277)
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/` (beside the existing replaced-version fold tests), `MaughamTests/OpLog/PhoneToldAcceptSyncTests.swift`

**Interfaces:**
- Consumes: the fold's existing `noteReplaced(by:prior:in:visible:)` and `EndsRecords`.
- Produces: no new API. A `claudeAcceptRevert` line under the told rule that carries a change is judged as a typing or accept line is: where its `prior` is not the words that stand, the standing words are recorded as replaced.

Read first: the whole of `fold` and `noteReplaced`, the C1 fix's commit (`222cfe28`) and its tests, and the design's R9 text. Today a revert is not a told kind: it raises nothing and ends a record only where its `prior` is the standing words (`.ifPriorStands`). The contract after this task:

| The reverting device | Today | After |
|---|---|---|
| had the standing words on screen (`prior` == standing) | no note; ends a record whose chosen words these are | unchanged |
| had other words (`prior` != standing) | no note; the standing words vanish from the page untold | a note holding the standing words; the revert's text stands |
| reverts to words the standing version was typed on top of | applied | decide from `noteReplaced`'s typed-on-top rule and RULING-70 as amended; state the choice and why in the report |

This applies to a Mac's revert as well as the phone's, because the fold is one. That is intended (RULING-69). A checkpoint restore and a rewind are not in scope and keep `.ifPriorStands`.

- [ ] **Step 1:** failing tests:
  - Core: Mac A types "Two A." over "Two B." which the phone accepted from "Two."; the phone, not having seen "Two A.", writes a marked revert with `prior` "Two B." and `next` "Two."; derived page is "Two." and `replaced` holds one open record whose words are "Two A.".
  - Core, Review Focus 4: the same with the revert's `prior` "Two A." (seen): no record.
  - Core: the C1 scenario (`222cfe28`'s test) still passes unchanged.
  - Sync test: both arrival orders and a cold reopen derive the same page and the same note on the Mac and from the phone's judged read.
- [ ] **Step 2:** run; the first and last fail. **Step 3:** implement, smallest change that satisfies the table. **Step 4:** run `./scripts/test.sh only ToldNotSilentPropertyTests` and report counts and time against the previous run (untold losses, notes, time). **Step 5:** update the fold's doc comments, the Core AREA.md paragraph on the told rule, claim M9-OL-035 and RULING-73's "built" line in the register. **Step 6:** all three gates; commit.

### Task 5: What an old build shows, and the release's words

**Files:**
- Read: `Maugham/Stores/ProjectStore.swift:791`, `Maugham/Stores/ProjectStore+CollectionPieces.swift:228` (what the Mac says for `SchemaTooNewError`), `MaughamPhone/Storage/ProjectsBrowser.swift:99` (the phone drops the book from its list)
- Create: `docs/release-notes/v0.50.0.md`; the phone's notes where `docs/RELEASING.md` says phone notes live
- Modify: `register/RULINGS.md`, the design (`Built 2026-12-10 (plan 4)`), `Maugham/Stores/AREA.md`, `docs/guide/people-and-devices.md` or the guide page that already explains "update Maugham on your other devices" (find it; do not add a new page)

Nothing in this task changes what an old build does: it cannot be changed. The task is to say truthfully what the writer will see and to file the decisions.

- [ ] **Step 1:** report, from the code, the exact sentence a released Mac (0.49.x) shows for a book at 11, and confirm the released phone lists nothing for it. Quote the sentence in the release notes.
- [ ] **Step 2:** release notes, from `docs/superpowers/notes/2026-12-05-told-not-silent-release-notes-draft.md` and the design's "Built" sections. They must say: update every Mac and the iPhone together; once the new Mac opens a book, an older Mac refuses it with that sentence and an older iPhone stops listing it until updated; what the writer gains (notes from Maugham on Mac and phone, Keep This / Use The Other, the quiet line, Claude can read the notes); the suggestion Accept fix (#169). Help and notes describe what ships, not Parts 3–5.
- [ ] **Step 3:** `register/RULINGS.md`: file Denver's decisions of 2026-12-06, 2026-12-08 and 2026-12-09 as amendments under RULING-70 and RULING-73 in his words as the design records them, each with its pin. Do not invent a ruling he did not make; where the design says a call was the controller's, file it as such.
- [ ] **Step 4:** sweep sibling docs for now-false claims: anything saying the gate is "not built", schema "10" as current, the phone "always" marks. `DocBudgetTests` green.
- [ ] **Step 5:** full gate; commit.

---

## After the plan (not tasks; Denver's)

1. Whole-branch review of the hardening branch's told-not-silent work since `main`, with the ledger.
2. Hand smoke: two Macs and the phone on the new build (collision, note on all three, answer on one, settles on the others; phone Accept over an unseen Mac edit; phone revert over one); then one Mac left on 0.49.5 to see the refusal sentence.
3. Local Release build (`ProjectWindow.body` was touched by the quiet line).
4. With his word: merge to `main`, push, green CI, `./scripts/cut-release.sh 0.50.0`, `git push origin v0.50.0`, and the phone's tag by name. Never `--tags`.
