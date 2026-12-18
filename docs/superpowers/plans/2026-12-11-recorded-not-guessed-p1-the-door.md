# Recorded, not guessed — plan 1: the door

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On the Mac, a paragraph's identity is chosen from the edit the writer made, anything restored returns as itself in its place, and Edit Anyway reuses real identities when it can — with no change to the op-log format.

**Architecture:** A pure chooser in MaughamCore turns "the paragraphs before, the committed edits, the text after" into ids, checked against an independent model over generated edit sequences. The editor reports its committed edits to `Document` through a side channel (the `onPostEditCursor` precedent), never through the binding; `setFullText` asks the chooser first and falls back to `RenderFilter.restorePairs` under a named, counted reason. A returning paragraph uses the existing `Op.restored` mark plus a text change.

**Tech Stack:** Swift, AppKit/TextKit (Mac target), MaughamCore (SPM), XCTest.

**Spec:** `docs/superpowers/specs/2026-12-11-recorded-not-guessed-design.md` (parts 1, 3, 7, the fallback counter, "How this is kept safe"). Evidence: `docs/superpowers/notes/2026-12-11-edit-range-ids-spike.md` (the prototype and its 46 scenarios; code on branch `spike/edit-range-ids` @ db1e2104, read with `git show`), `docs/superpowers/notes/2026-12-11-identity-census.md`.

## Global Constraints

- **No op-log format change.** `ProjectManifest.currentSchemaVersion` stays 12, `Op.currentOrderRule` stays 4, no new `Op` field. `Op.restored` (existing) is the only mark newly used by a burst. Local files (`PendingBuffer`'s file, new files under `.maugham/`) may gain fields.
- **Mac only.** `MaughamPhone/` is not edited; MaughamCore changes must keep the phone scheme green.
- **The binding is untouched.** `editorBindingSetterCalls` stays `["mode", "recordEditorTextWrite", "setFullText"]`, `editorHostWrappedMembers` unchanged, `applyExternalText` keeps one production caller.
- **Conventions (design, Denver to confirm):** at a split the first half keeps the id; at a join the upper paragraph survives; a pasted copy is always new.
- **Every edit is checked:** the committed edits applied in order to the previous text must equal the text handed to `setFullText` exactly, else that delivery falls back.
- **A fallback is named and counted, never silent in the code:** it runs only through `IdentityFallback.Reason`. Counts only, never words, in any log, counter or file.
- **One door per fact:** one function chooses identity, the existing one builds removals (`removalBuildAllowed` stays the one door), one puts a paragraph back as itself, one writes the companion file. Each new door gets a census with a planted offender and a control.
- **No in-between state without a lifecycle:** every task that adds a short-lived state writes, in its report and in a code comment at the declaration, who creates it, who ends it, and what merges, flushes, crashes and `applyExternalText` do to it.
- **Speed:** choosing identity costs no more per keystroke than `restorePairs` does today on a 300 KB screenplay (Release build measurement in Task 4; a Debug test pins the ratio).
- **Docs:** `Maugham/Editor`, `OpLog`, `Stores`, `Views` AREA.md are at their word ceilings: every added sentence needs an equal cut in the same commit; never raise a ceiling.
- **Existing books do not change:** lines already in a log derive exactly as before (the existing suites stay green without edits to their expectations, except the pins this plan names).
- Tests: failing test first, disable experiment reported; gates in the foreground (`./scripts/test.sh core`, `./scripts/test.sh`, `./scripts/test.sh full`); `./gen.sh` after adding files. Commit trailer `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Review Focus

1. **Input-method composition and dictation** mid-paragraph and at a paragraph boundary: marked text reaches the delegate before it commits; the delivery must compose every proposal since the last `setFullText` (Task 4 test `test_compositionCommitComposesItsProposals`, spike i1–i3).
2. **⌘Z after a merge that kept the undo stack** (`applyExternalText(preserveUndoStack: true)`): the undo returns a text no delivery produced; must fall back with reason `.staleBaseline`, never choose (Task 4 `test_undoAfterAnExternalApplyFallsBack`).
3. **A crash between a paragraph's return and the flush:** the pending file must carry the return, so recovery brings it back as itself with its notes (Task 5 `test_aReturnSurvivesACrashBeforeTheFlush`).
4. **Reverting a chapter whose old log lines carry no order:** the target order must come from `deriveWithSequenceFallback`; the chapter must never empty (Task 7 `test_revertOfALogWithNoRecordedOrderKeepsEveryParagraph`).
5. **A companion that does not match the file** (another Mac's render under ping-pong damping, or arrived before its ops): Edit Anyway must ignore it and match by words as today (Task 9 `test_aCompanionWithAnotherFingerprintIsIgnored`).

---

### Task 1: The chooser, its model and the generated suite (Core)

**Files:** Create `Packages/MaughamCore/Sources/MaughamCore/ParagraphEditIdentity.swift`, `…/ParagraphSpans.swift`; tests `Packages/MaughamCore/Tests/MaughamCoreTests/ParagraphEditIdentityTests.swift`, `…/EditIdentityModel.swift` (test-only), `…/EditIdentityGeneratedTests.swift`.

**Interfaces — Produces:**
```swift
public struct CommittedEdit: Equatable, Sendable {      // UTF-16 offsets into the text before this edit
    public var range: Range<Int>; public var replacement: String
    public var act: Act                                  // .typing, .undo, .redo, .paste(token: String?), .cut(token: String), .inPlace
}
public enum IdentityFallback { public enum Reason: String, CaseIterable, Sendable {
    case noReport, inconsistent, staleBaseline, parserDisagrees, unsupportedAct } }
public enum ParagraphEditIdentity {
    public struct Paragraph: Equatable, Sendable { public var id: String; public var text: String }
    public enum Slot: Equatable, Sendable { case kept(String), returned(String), new }
    public struct Outcome: Equatable, Sendable {
        public var slots: [Slot]                         // one per paragraph of `after`, in order
        public var absorbed: [Join]                      // Join { from: String; into: String }
        public var split: [Split]                        // Split { from: String; newIndex: Int } (index into slots)
    }
    public static func choose(before: [Paragraph], beforeText: String, edits: [CommittedEdit],
                              afterText: String, preservesHeldBlankLines: Bool,
                              memory: inout Memory) -> Result<Outcome, IdentityFallback.Reason>
    public struct Memory: Sendable { public init() }     // filled by Task 2; empty here
}
```
`ParagraphSpans.parse(_:preservesHeldBlankLines:) -> [(range: Range<Int>, text: String)]` must agree with `ParagraphParser.parse` on every input; `choose` returns `.failure(.parserDisagrees)` when it does not.

**Contract:** rules 0–2 and 5 of the prototype (`…-spike.md`, "The prototype rule"): consistency; position (only a window around the edits is re-split, no words compared outside it); touched (first touched paragraph keeps the id; leading half of a split keeps; upper of a join survives and the lower is `absorbed`); mint the rest; no id twice. `.inPlace` with an equal paragraph count is positional. Several edits in one delivery compose in order.

- [ ] **Generator first.** `EditIdentityModel`: an independent model that never compares words — it holds each paragraph as a list of tagged characters (tag = owning identity) and applies an edit to the tags; identity of a resulting paragraph = the tag of its first surviving original character, per the conventions. `EditIdentityGeneratedTests` generates edit sequences (seeded) over documents **built from look-alike lines** (`CUT TO:` ×6, repeated cues, `Yes.`) for md and Fountain: type, delete, select-and-type across 1–3 paragraphs, Return ×1/×2 at start/middle/end, Backspace/forward-delete across a boundary, paste a copy, multi-range replace. Counters assert every act × position ran. Assert `choose` equals the model for every step. It must fail before `choose` exists.
- [ ] Unit tests with exact expectations for spike scenarios a2, b0–b3, b1f, b5, c1/c1b/c2, d1, d2, e4, h1m, h2, and `test_inconsistentEditsFallBack`, `test_parserDisagreementFallsBack`.
- [ ] Implement; `./scripts/test.sh core`. Commit.

### Task 2: The facts a range alone does not carry (Core)

**Files:** Modify `ParagraphEditIdentity.swift`; extend the three test files.

**Interfaces — Produces:** `ParagraphEditIdentity.Memory` holds, with a lifecycle comment on each:
- **undo memory:** ids by the text they stood in (delivery history, bounded) and the inverse-edit record → an `.undo`/`.redo` edit yields `.kept`/`.returned` for the ids that edit had touched (spike rule 3, f1–f6).
- **cut marker:** `noteCut(token:paragraphs:)`; a `.paste(token:)` whose text is a paragraph the cut wholly removed yields `.returned(id)` once; a second paste is `.new` (e1–e3).
- **held emptied line:** the id of a paragraph the writer emptied in place is held at that position until text is typed there (→ `.returned`) or `release(reason:)` is called (a1).
- **burst additions:** `noteBurstStart(text:)`; at a split, the half holding pre-burst characters keeps the id (b4).
- `mutating func reseed(_ paragraphs: [Paragraph])` drops everything (called after any text change that did not come through the door).

**Contract:** each state's lifecycle (creator, ender, effect of `reseed`) is in the declaration comment. The model in Task 1 is extended with the same four facts expressed on tags, not words; the generator gains undo/redo chains, cut→(other edits)→paste, paste twice, empty-then-retype, type-at-start-then-split, and `reseed` at random points.

- [ ] Failing generated + unit tests (a1, b4, e1, e2, e3, f1–f6, `test_reseedForgetsEverything`, `test_aSecondPasteOfACutIsACopy`), implement, `core`. Commit.

### Task 3: `setFullText` asks the door; the fallback is named and counted

**Files:** Modify `Maugham/OpLog/Document.swift` (`setFullText` :1817; new `Document+EditIdentity.swift`), `Maugham/Editor/RenderFilter.swift` (callers only); create `Maugham/Stores/IdentityFallbackCounter.swift`; tests `MaughamTests/OpLog/EditIdentityDoorTests.swift`, `TripwireGrepTests` (new census), update `MaughamTests/Editor/RestorePairsEquivalenceTests.swift`.

**Interfaces — Produces:**
```swift
extension Document {
    func recordCommittedEdit(_ edit: CommittedEdit)          // plain unobserved storage, consumed by the next setFullText
    func noteTextChangedOutsideTheDoor()                      // reseeds Memory; called by takeIn/merge/applyRestore paths
    internal func chooseIdentities(for text: String) -> [(id: String, text: String)]   // the ONE chooser call site
}
@MainActor final class IdentityFallbackCounter {             // .maugham/identity-fallbacks.<slug>.json, counts by Reason only
    init(projectRoot: URL, device: DeviceSlug); func note(_ reason: IdentityFallback.Reason); var counts: [String: Int] { get }
}
```
**Contract:** `setFullText` gets its `(id, text)` pairs from `chooseIdentities`, which calls `ParagraphEditIdentity.choose` when edits were recorded and falls back to `restorePairs` otherwise, noting the reason (`.noReport` for a caller that recorded none). `.returned(id)` slots are handed to Task 5's primitive; until Task 5 they are treated as `.new` behind a named TODO test that Task 5 flips. A join's `absorbed` and a split are available to later code as `lastOutcome`. Memory is reseeded on load, on every merge/`takeIn`, and by `noteTextChangedOutsideTheDoor`. Census `test_paragraphIdentityIsChosenThroughOneDoor`: `restorePairs(` and `ParagraphEditIdentity.choose(` each have exactly one production call site, planted offender + control. The counter file follows `UnexplainedLossStore` (`// local-path:`, `DeviceSlug` in the filename only, atomic, unreadable reads as empty); it is surfaced in the existing diagnostics/debug surface (find the one that shows `UnexplainedLossStore`-like state; if none, a row in Settings ▸ Advanced: "Identity fallbacks: N" with the per-reason counts) — workflow rule 8.

- [ ] Failing tests: with recorded edits, the six-`CUT TO:` select-and-replace keeps ids `1…6` through a real `Document` and writes **no** removal; with none recorded, behaviour is byte-identical to today and the counter reads `noReport: 1`; an inconsistent record falls back and counts `inconsistent`; a merge between edits reseeds.
- [ ] Flip `test_setFullText_manyIdenticalParagraphs_stableIds` into two tests: the fallback pin (unchanged answer, named as the fallback) and the door's answer.
- [ ] Implement; fast loop, `full`. Commit.

### Task 4: The editor reports its committed edits

**Files:** Modify `Maugham/Editor/EditorCoordinator.swift` (`shouldChangeTextIn` :1870, `textDidChange` :2017), `EditorSurface.swift` (`EditingCallbacks`, `MaughamTextView.paste`, new `cut(_:)`, `performDragOperation`), `Maugham/Views/EditorHost.swift` (`makeSurfaceConfiguration` :920 only); tests `MaughamTests/Editor/EditIdentityEditorTests.swift` (port the spike's `EditCaptureRig` scenarios as assertions), `EditIdentityTypingCostTests.swift`.

**Interfaces — Consumes:** `Document.recordCommittedEdit`, `CommittedEdit`. **Produces:** `EditingCallbacks.onCommittedEdit: ((CommittedEdit) -> Void)?`, wired in `makeSurfaceConfiguration` to `doc.recordCommittedEdit`.

**Contract:** the coordinator reports every proposal it **returned true for** and every edit it makes itself (smart-typography's nested `insertText`, `applyFigureSeparation`, `applyCommandEdit`), in order, each tagged from the undo manager (`isUndoing`/`isRedoing`) and from paste/cut. It implements `textView(_:shouldChangeTextInRanges:replacementStrings:)` so Replace All reports each range. Cut writes a one-use token as a private pasteboard type beside the text and reports `.cut(token:)`; paste reports `.paste(token:)` when the board carries one. Proposals made while nothing reaches `setFullText` (marked text, a cancelled composition) ride into the next delivery. `applyExternalText` reports nothing and the document reseeds. Drag-move: report the drop as a paste tied to the drag's source range if AppKit exposes it in `performDragOperation`; otherwise report nothing for that delivery (fallback `.unsupportedAct`) and say so in the report. Nothing here writes observable state or touches the binding.

- [ ] Failing tests through the real mounted editor over a real `Document` (`EditorIntegrationHarness.withRealDocument`): every spike scenario marked EXACT or EXACT-WITH-CONVENTION, plus a1, b4, e1–e3 with their facts, asserting ids after each delivery; the Review Focus tests 1 and 2; `test_theBindingCensusIsUnchanged` (runs the two existing binding censuses).
- [ ] Typing cost: Debug test pins door ≤ 1.25 × matcher on the 300 KB screenplay fixture; report Release medians from a `-configuration Release` run of the same test.
- [ ] Implement; fast loop, `full`. Commit.

### Task 5: A paragraph comes back as itself

**Files:** Modify `Document.swift` (`emitBurst` :2182, new primitive), `PendingBuffer.swift`, `Document+Load.swift` (crash recovery), `Document+Annotations.swift` (`flagSweep`/`sweepOrphanedAnnotations` :1899), `TripwireGrepTests` (writer census); tests `MaughamTests/OpLog/ParagraphReturnTests.swift`.

**Interfaces — Produces:**
```swift
extension Document {
    /// The one way a paragraph that left returns under its own id. Posture is the caller's.
    func returnParagraph(id: String, after: String?, text: String)
}
```
**Contract:** `returnParagraph` puts `id` back in `sequence` after `after` (or first), records a change for it (a `restored` mark alone does not bring it back into play — `ParagraphMembership` :34-38) and marks it returned; the next burst passes `restored: [id]` to `markedStepTwo`. `PendingBuffer` persists returned ids so crash recovery re-marks them (old pending files without the field load as none). A pending sweep drops ids that are back in `sequence` before archiving. When a paragraph returns, every archived note on it whose latest honoured lifecycle line is an automation `.claudeArchive` with cause `.paragraphDeleted` is reopened by an automation `.annotationReopen` (the `restoreToOp` step-9 shape, `Document+Rewind.swift:276-359`, cause `.paragraphDeleted`); the writer's own archives are untouched (RULING-23). `.returned` slots from the door call `returnParagraph`. Lifecycle of "returned, not yet flushed" documented. `returnParagraph(` joins `manuscriptWriterCallSites` with its real count.

- [ ] Failing tests: ⌘Z of a deleted annotated paragraph across a flush → same id, note open, History shows one paragraph; cut→paste move across a flush → same; an emptied line retyped; two devices: the return reaches the other device as the same paragraph with its note open; Review Focus 3; `test_aSweepNeverArchivesAParagraphThatIsBack`; `test_theWritersOwnArchiveStaysArchived`.
- [ ] Flip Task 3's TODO test. Implement; fast, `core`, `full`. Commit.

### Task 6: Writers outside the editor name what they did

**Files:** Modify `Maugham/Stores/ProjectStore+Search.swift` (:1081, :1101, :1381), `ProjectStore+Structure.swift` (:699, :774), `ProjectStore+Statements.swift` (:751), `Maugham/Views/StatementEditorHost.swift` (:189, :242), `Maugham/MCP/Test/Tools/TestEditTool.swift`; `TripwireGrepTests`; tests beside each.

**Contract:** project Replace / Replace All records one `CommittedEdit` per match (its ranges are in hand, :1368-1377). Rewriters that never change paragraph boundaries (wiki-link rename, figure relabel and its unwrite, statement transforms) record `.inPlace`; if the paragraph count differs the door falls back and counts. The statement editor offsets its edits into the larger document, or records nothing (fallback) if that cannot be made exact — report which. Census `test_everySetFullTextCallerNamesItsAct`: each production `setFullText(` caller is in a named list as `reports`, `inPlace` or `fallback(reason)`.

- [ ] Failing tests: Replace All over look-alike paragraphs keeps every id and note; a link rename across twelve paragraphs keeps ids and counts no fallback; a planted boundary-changing "in place" falls back. Implement; fast, `full`. Commit.

### Task 7: A checkpoint revert restores the chapter as it was (#163)

**Files:** Modify `Maugham/Views/PartialRestorePicker.swift` (`revertPlan` :339, `restore` :265, preview strings :532-552), `Maugham/OpLog/Document+Rewind.swift` (`applyRestore` :459; lift the sweep/reopen out of `restoreToOp` into a shared step), `Restore.swift`, `RewindImpact.swift`; tests `MaughamTests/OpLog/CheckpointRevertOrderTests.swift`, update `PartialRestorePicker` tests.

**Contract (Denver, 2026-12-11: "it restores the state and words as they were then"):** a document-scope revert goes through a `Document` (the open one, or one loaded through `DocumentStore.loadManuscript` for a closed piece) and `applyRestore`: target words, target order, removal of paragraphs made since (witnessed, through the one removal door), return of departed ones as themselves, then the travel rules for notes (RULING-26/28/57) exactly as rewind applies them. The target is derived with the sequence fallback; a target with an empty order where the current chapter is not empty is refused, never applied. The picker no longer appends to `OpLogStore` or renders the file itself. Preview sentence, built from a pure function, clauses present only when non-zero: **"Reverting will change N paragraphs, move M back, bring back K, and remove J written since."** followed by the existing note clauses; result line **"Reverted: N changed, M moved, K brought back, J removed."** `Restore.Scope.paragraph` keeps no production caller and is left as is (no Mac surface exists for it; not built here).

- [ ] Failing tests: move two paragraphs and add three after a checkpoint, revert → order and membership equal the checkpoint on both devices, the three are in History; a paragraph that had left returns with its note reopened; a closed piece reverts the same way; Review Focus 4; the preview and result sentences for each combination; the existing travel-status tests stay green.
- [ ] Implement; update `manuscriptWriterCallSites`. Fast, `full`. Commit.

### Task 8: Restore and Recovered History bring the paragraph back as itself

**Files:** Modify `Maugham/OpLog/Document+SafetyNet.swift` (`restoreLostWords` :79), `Maugham/Views/RecoveredHistorySheet.swift` (`append` :68), `Packages/MaughamCore/Sources/MaughamCore/RecoveredHistory.swift` (`Orphan` gains `afterParagraphId: String?`, derived from the log: its predecessor in the last order that held it); tests beside each.

**Contract:** Restore returns `Lost.paragraphId` through `returnParagraph` at its recorded place when that id is not standing and was this document's; if the id is standing (or cannot be this document's) it inserts a new paragraph as today. Recovered History returns the orphan's own id after its recorded predecessor (the chapter's end if that is gone). Both keep their ⌘Z (which now removes the returned paragraph through the removal door) and their posture checks; the notes and translation are attached again because the id is the same.

- [ ] Failing tests: a planted loss of an annotated, translated paragraph → Restore → same id, note open, translation attached, in place; Recovered History likewise; id already standing → new paragraph; ⌘Z of each. Implement; fast, `core`, `full`. Commit.

### Task 9: The companion file; Edit Anyway reuses identities

**Files:** Create `Packages/MaughamCore/Sources/MaughamCore/RenderIds.swift`; modify `Document.swift` (`runAutosave` :1486), `Maugham/Stores/DocumentStore.swift` (`performFileSave` :1242), `Bootstrap.swift` (:24, mint at :94-97), `Document+Load.swift` (:506-557), `Maugham/Stores/MaughamSidecarPath.swift` (classify the new kind); tests `RenderIdsTests` (core), `MaughamTests/OpLog/EditAnywayReusesIdsTests.swift`.

**Interfaces — Produces:**
```swift
public struct RenderIds: Codable, Equatable, Sendable {      // .maugham/render-ids/<docId>.<slug>.json
    public var ids: [String]; public var fingerprint: String  // SHA-256 of the clean file's bytes
    public static func write(_:projectRoot:docId:device:) throws
    public static func matching(fileBytes: Data, projectRoot: URL, docId: String) -> RenderIds?   // any device's file whose fingerprint matches and whose ids.count == paragraph count
}
// Bootstrap.run gains `suppliedIds: [String]? = nil`
```
**Contract:** one function writes the companion, called from every place that writes the clean file with the ids it rendered from (never from Bootstrap's anchored write). The path goes through `SafeRelativePath.requireDocId`, slug in the filename only. Edit Anyway (`editingAnyway && needsBootstrap`) looks for a match; with one, `Bootstrap.run(suppliedIds:)` mints with those ids, so the re-mint's `created` ids are "named before" and `ReMintPlan` treats each as the original's own (`ReMintPlan.swift:79-113, 208-212`) — no `unmatchedCopies`, no "may appear twice". With none, today's behaviour, unchanged. A companion is never trusted over the file: fingerprint and paragraph count must both match.

- [ ] Failing tests: two devices, B has A's file and companion but not A's log; Edit Anyway on B over a screenplay with twelve `CUT TO:`; A's log arrives → every paragraph joins by id, zero duplicate notes, B's typing kept; Review Focus 5; a companion with a matching fingerprint but a wrong count is ignored; the suite `ToldNotSilentPropertyTests` gains a companion variant of `editAnyway` and still records nothing.
- [ ] Implement; `core`, fast, `full`, `./scripts/test.sh phone`. Commit.

### Task 10: Two-device histories, register, guide, hand-session script

**Files:** `MaughamTests/OpLog/ToldNotSilentPropertyTests.swift`, `Support/SyncRig.swift`, `Support/PageOracle.swift`; `register/` (claims for each new behaviour; RULING entries for Denver's 2026-12-11 decisions; the 2026-12-06 counting rule marked superseded for edits that come through the door; #163 filing flipped; RULING-13's join/split status noted as plan 2's); `Maugham/Editor/AREA.md`, `OpLog/AREA.md`, `Stores/AREA.md`, `Views/AREA.md` (within ceilings); `docs/guide/`; `docs/superpowers/notes/2026-12-11-recorded-not-guessed-hand-session.md`; the design's "Built (plan 1)" section.

**Contract:** `SyncMac` gains `edit(_ edits: [CommittedEdit], to text: String)` so a generated two-device history can make door acts; shapes gain join, split, cut→paste move, undo of a deletion, checkpoint revert, Restore, each at the awkward moments (unsaved, typing under a sync, after a crash), with `Situation` counters proving each ran. The suite's time budget becomes an assertion (24 s alone). The oracle additions check **identity** (a note placed on a paragraph is on the same paragraph afterwards on every device), not only words. The hand-session script lists: physical keyboard typing, a real input method, system autocorrect, drag-move, the six `CUT TO:` case, a split and a join with notes, ⌘Z of a deleted annotated paragraph, a checkpoint revert after moves, Edit Anyway with a companion; and how to read the fallback counter. The guide says only what ships.

- [ ] Generator additions first (must fail against a build with Task 5 or 7 disabled — report the experiment), then docs. `core`, `full`, `phone`. Commit.

## After the plan

Whole-branch review (most capable model, given the ledger; seams: Task 3×4 the report/consume/reseed cycle, Task 5×7×8 returns and reopens, Task 2's lifecycles × merges and crashes, Task 9 × plan 5's re-mint matching) → one fix wave with its re-review → gates (`core`, `full`, `phone`, both generated suites' times) → Release build → merge to local main at Denver's word. **Nothing is pushed or tagged**: the milestone ships whole after plans 2 and 3. Then re-derive plan 2 against the built code.
