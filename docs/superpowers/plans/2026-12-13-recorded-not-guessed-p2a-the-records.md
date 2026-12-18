# Recorded, not guessed — plan 2a: the records (and plan 2b in outline)

> **Split: plan 2a (written in full below) and plan 2b (an outline, to be re-derived against the code 2a builds; workflow rule 11).** A–F do not fit ten right-sized tasks: the record shapes, their fold rules and the Mac writers are nine on their own. 2a is everything that writes or folds a schema-13 record, so the format is fixed once; 2b is every surface that answers or shows what 2a derives, Edit Anyway's solo extension, and the plan-1 carries. **2a does not merge to main alone**: between 2a and 2b the join-wins rule holds the other device's words in a derived record no surface draws yet (rule 8). 2a and 2b merge together.
>
> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal (2a):** Joins, splits, guesses, order changes and Edit Anyway's reused ids are recorded on the line at the act (schema 13, order rule 5), and every device's fold reads them: notes follow a join or a split on the Mac, the phone and MCP, the join wins over another device's unseen edit and holds that edit, two rearrangements are detected and an addition no longer undoes a move, the fallback's guesses are marked and its crossing duplicate says so, and Edit Anyway reuses the companion's ids without ever putting older words over newer ones.

**Architecture:** Every record is a field on the existing line (`Op`), nil-and-absent where unused, written through `markedStepTwo` and copied through `Op.copy`. The fold (`ParagraphMembership`, `ReMintPlan`) derives new facts into `Deriver.DerivedState`: where each paragraph's attachments live (`homes`, `splits`), versions a join held (`absorbedVersions`), order collisions, guessed copies and guessed removals. Attachments follow by derivation, never by a written move: `AnnotationDeriver` and `SuggestionSplice.acceptTarget` read the homes, so the Mac, the phone and MCP agree because they share the fold (tripwire 19). The Mac's door already computes joins and splits (`ParagraphEditIdentity.Outcome.absorbed`/`.split`, unread today); 2a carries them from `setFullText` through `PendingBuffer` to the burst.

**Spec:** `docs/superpowers/specs/2026-12-11-recorded-not-guessed-design.md` parts 2 (the guess mark), 4, 6, 7 and "Built (plan 1)"; RULING-13, -68, -70, -72, -75, -76; claims M9-OL-053, -056, -058, -060. Evidence: `docs/superpowers/notes/2026-12-13-recorded-not-guessed-p2-survey.md` (verified names, carries, design problems, decisions); plan 1's ledger and reviews in `.superpowers/sdd/2026-12-11-recorded-not-guessed-p1-the-door/`.

## Global Constraints

- **Schema 13, order rule 5, paired release.** `ProjectManifest.currentSchemaVersion` 12 → 13; `Op.currentOrderRule` 4 → 5. New `Op` fields only: `Removal.into: String?`, `Removal.guess: Bool?` (written only when true, as `exact`), `Op.splits: [Op.SplitRecord]?`, `Op.guessed: [String]?`, `Op.arrangedFrom: [String]?`, `Op.vouched: [Op.Vouch]?`. No new `OpKind`. Every field is written only by a rule-5 line and read only on one. Mac and phone ship together (v0.52.0 + phone-v0.20.0, Denver D10).
- **No migration.** Lines already in a log fold exactly as before; the existing suites stay green without edits to their expectations except the pins this plan names (each named in its task, with the reason).
- **The phone's own writes do not change.** It writes no new field; `markedStepTwo` stamps rule 5 on its marked lines, which older builds read as rule ≥ 4 (no new meaning without the new fields). `bookHoldsTheToldRule` keeps asking 11.
- **Derived, never written:** a note following a join or split, a stale reason, an absorbed version, an order collision, a guessed copy and a guessed removal are worked out from the log on every device. The only lines are the act's own record and, in 2b, the writer's answers.
- **One door per fact, each with a census (planted offender + control):** one function builds join/split records (the burst's), one builds `arrangedFrom` (the burst's and the crash recovery's), one marks guesses (`fallBack`), one writes `vouched` (`Bootstrap.run`), one derives homes (the fold). `restorePairs(` keeps one production caller.
- **The binding is untouched:** tripwires 2, 3, 6, 7; `editorBindingSetterCalls` unchanged; the door's memory still touched only in `Document+EditIdentity.swift`.
- **No in-between state without a lifecycle:** the pending join/split notes and pending guess marks (Task 6, 7) each say at their declaration who creates them, who ends them, and what a merge, a flush, a crash, a return and `applyExternalText` do to them.
- **MCP never writes manuscript text.** 2a changes no MCP tool; its reads change only by what Core derives.
- **The generator's oracle is never weakened.** It gains acts and expectations; any excuse is a named, counted predicate reported with its seed. The class budget (alone: 15.6 s CPU, 24 s wall) is not raised by this plan; if the new acts do not fit at 10 histories per older shape, stop and report (Denver's call), never cut silently.
- **Docs:** `OpLog`, `Editor`, `Stores`, `Views` AREA.md are at their word ceilings: every added sentence needs an equal cut in the same commit.
- Tests first, disable experiment reported for every rule; gates in the foreground (`./scripts/test.sh core`, `./scripts/test.sh`, `./scripts/test.sh full`, `./scripts/test.sh phone`); `./gen.sh` after adding files; no gate backgrounded (memory: subagent gate stalls).

## Review Focus

1. **The join wins only over what the joiner had not seen, and never loses words** (Task 2): a join whose witness line is not handed keeps the absorbed paragraph (shown twice); a `restored` mark newer than the join brings it back (⌘Z of the join); the other device's unseen words stand in an absorbed version on the survivor in both sort orders (`test_aJoinHoldsTheOtherDevicesUnseenEdit_inBothOrders`).
2. **Homes are read everywhere a note's paragraph is read** (Task 2): the four `AnnotationDeriver.derive` callers, `acceptTarget`'s three, the phone's revert (`AnnotationWriter.swift:557-562`), the sweep (by derived `paragraphId`), and the Mac's live derive before the flush (pending joins).
3. **An order line that did not rearrange never arranges** (Task 4), and a revert's or rewind's line still does (RULING-74).
4. **A vouched id never puts older words over newer** (Task 5): segments of one device arriving out of order (`test_aVouchedIdNeverStandsOverANewerLine`), and the released reused anchor unchanged (`ReMintAliasTests.test_aReusedAnchorNeverAppliesTheSnapshotsWords` untouched).
5. **A guess is marked only where the matcher guessed** (Task 7): a fallback delivery that only deletes writes no mark; the crossing duplicate (M9-OL-058) now carries "may appear twice".

---

### Task 1: Schema 13 and the record shapes (Core, Mac gate, phone check)

**Files:** Modify `Packages/MaughamCore/Sources/MaughamCore/Op.swift` (fields `:5-33`, `Removal` `:55-82`, `CodingKeys` `:296-302`, `init` `:304`, `copy` `:338-349`, `markedStepTwo` `:361-374`, `currentOrderRule` `:40`), `ProjectManifest.swift` (`currentSchemaVersion` `:221` and its doc comment), `OpKind.swift` / `SynthesisSource.swift` doc references to the current number if they name it; tests `Packages/MaughamCore/Tests/MaughamCoreTests/OpRecordShapeTests.swift` (new), the existing manifest schema tests (find by `currentSchemaVersion`), `MaughamTests/Stores/` schema-gate tests (`ToldSchemaGateTests` and plan 5's), the phone's browser test.

**Interfaces — Produces:**
```swift
extension Op {
    public static let recordedOrderRule = 5            // the first rule whose lines may carry the records below
    public struct SplitRecord: Codable, Equatable, Sendable { public let from: String; public let into: String }   // "from", "into"
    public struct Vouch: Codable, Equatable, Sendable { public let paragraphId: String; public let witness: String } // "paragraph_id", "witness"
}
// Op.Removal gains `into: String?` ("into") and `guess: Bool?` ("guess"; written only when true; `isGuess`)
// Op gains `splits`, `guessed`, `arrangedFrom` ("arranged_from"), `vouched`
// markedStepTwo(removed:created:restored:splits:guessed:arrangedFrom:vouched:) — new parameters default empty/nil
```
**Contract:** each new field is absent from the bytes when nil (an existing line's bytes, chain and seal are unchanged: `Op.Removal`'s `exact` precedent). `Op.copy` is the one copy and carries every field. `markedStepTwo` sets `orderRule = currentOrderRule` (5) and attaches the new fields only when non-empty; it still returns a non-manuscript line unchanged. Schema 13's doc paragraph says: what a build at 12 would do with a rule-5 line (fold a join as a removal, let a stale order line arrange, ignore guess marks, skip vouched words), that the raise is at open by the Mac and not by content (`raiseToThisBuildsNumber` is keyed on the constant: no new code), the inherited limit (an old build with the book already open keeps writing until relaunched), and that it is a paired release. `toldSchemaVersion` and `narrowingSchemaVersion` do not move.

- [ ] **Failing tests:** each new field round-trips; a line with none of them encodes byte-identical to today's encoder output for the same value (fixture lines from a schema-12 log, compared as bytes); `Op.copy` keeps every stored property (a reflection test over `Mirror(reflecting:)` of a fully-populated line, so a field added later and missed by `copy` fails — the census); `markedStepTwo` with new parameters on a `.claudeComment` returns it unchanged; `currentSchemaVersion == 13`; `decodeGuardingSchema(_, ceiling: 12)` refuses a manifest at 13 (the old build's side, stood in for by the ceiling); a v12 decoder stand-in (a copy of the schema-12 `Op` `CodingKeys` in the test target) decodes a rule-5 line and silently drops the records (pinning WHY the gate exists); the Mac raise lifts a 12 book to 13 at open (`ToldSchemaGateTests`' shape, literal 13); the phone's browser drops a book at 14 (stand-in for "a newer build").
- [ ] Fix every fixture that names 12 as current (constant where it means current, literal where it means "a schema-12 book"). All four gates. Commit.

### Task 2: Joins and splits in the fold; attachments follow (Core)

**Files:** Modify `ParagraphMembership.swift` (coverage `:701-713`, `result` `:650-676`, a join's records `:668-670`), `Deriver.swift` (`DerivedState` `:73-120`), `AnnotationDeriver.swift` (`derive` `:26-32`, paragraph id `:129-130`, stale `:149-186`), `Annotation.swift` (new field), `AnnotationAggregation.swift` (`:52-60`), `SuggestionSplice.swift` (`acceptTarget` `:147-165`); callers `Maugham/OpLog/Document+Annotations.swift:75`, `Maugham/OpLog/RewindImpact.swift:69, :244`, `Maugham/Views/PartialRestorePicker.swift:456`, `MaughamPhone/Annotations/AnnotationLoading.swift:162-185`, `MaughamPhone/Annotations/AnnotationWriter.swift:227, :557-562`; tests `Packages/MaughamCore/Tests/MaughamCoreTests/JoinSplitFoldTests.swift` (new), `AttachmentHomesTests.swift` (new).

**Interfaces — Produces:**
```swift
public struct ParagraphHomes: Equatable, Sendable {      // the ONE answer to "which paragraph on the page holds this id's attachments"
    public static let none: ParagraphHomes
    public func home(of id: String) -> String            // re-mint alias, then join (transitively), else id
    public func splitHalves(of id: String) -> [String]   // halves split off id, in page order (members only)
    public func cause(of id: String) -> Cause?           // .joined, .guessed (Task 3); nil: its own paragraph
}
public struct AbsorbedVersion: Equatable, Sendable {      // a join held another device's unseen words (RULING-75)
    public let survivor: String; public let absorbed: String
    public let otherText: String                          // raw words the joiner had not seen
    public let joinedText: String                         // raw words the join absorbed (the witness's)
    public let join: String; public let other: String     // opIds: the join line, the unseen change
}
// Deriver.DerivedState gains `homes: ParagraphHomes`, `absorbedVersions: [AbsorbedVersion]` (members only, sorted by join then absorbed)
// Annotation gains `staleReason: Annotation.StaleReason?` — .textChanged, .joined, .split, .guessed (nil when not stale)
// AnnotationDeriver.derive(…, homes: ParagraphHomes) replaces `aliases:`; AnnotationAggregation.allAnnotations likewise
// SuggestionSplice.acceptTarget(paragraphId:sequence:paragraphs:homes:) replaces `aliases:`
```
**Contract (RULING-13, RULING-75, design part 4):**
- A rule-5 removal with `into` and no `guess` is a **join**. It covers the absorbed paragraph whatever its latest words (the join wins over RULING-68), provided its witness line is handed and no `restored` mark of the absorbed id is newer (⌘Z of the join, a Restore, a revert bring it back). A join whose witness is not handed covers nothing: the absorbed paragraph stands and its words show twice until the witness lands (survey problem 5).
- Where the absorbed paragraph's latest visible text is not the witness's (another device changed it unseen, in either sort order), the fold derives an `AbsorbedVersion` on the survivor holding those words. Every open replaced-version record of the absorbed paragraph moves to the survivor as an `AbsorbedVersion` too (survey problem 3, Denver D11), never dropped.
- `homes`: an absorbed id's home is its survivor's home (chains of joins resolve; a cycle is impossible without clock skew, and then the id is its own home); two joins of one id: the newest by opId (Denver D8). A survivor that leaves the page takes its absorbed ids with it (their notes are orphans, swept as today). A paragraph that returns as itself is its own home again.
- `splits`: a `SplitRecord{from: P, into: R}` names R as split from P. A note on P with a span that no longer resolves in P but resolves in exactly one of P's halves derives on that half; a note with no span, or a span that resolves in P or in none or several, stays on P.
- `AnnotationDeriver`: a note's `paragraphId` is `homes.home(of:)` of its line's id, then a split half by its span; `staleReason` is `.joined` when its home differs by a join, `.split` when it moved to a half, `.guessed` (Task 3), else `.textChanged` when the existing stale test says so. `isStale` is `staleReason != nil` (unchanged meaning for every existing note: no existing log carries a record).
- `acceptTarget` resolves through `homes.home(of:)`; the phone's revert reads the home's paragraph, not `paragraphs[change.paragraphId]` raw.
- Translations and pane tasks are 2b (B4).

- [ ] **Failing tests (Core):** `test_aJoinCarriesTheAbsorbedNotesToTheSurvivor_stale`; `test_aJoinHoldsTheOtherDevicesUnseenEdit_inBothOrders` (the edit's line before and after the join line: the absorbed paragraph stays off the page, an `AbsorbedVersion` holds its words); `test_aJoinWhoseWitnessHasNotArrivedKeepsTheAbsorbedParagraph`; `test_aRestoredMarkAfterTheJoinBringsTheAbsorbedParagraphBack_withItsNotes`; `test_aJoinCarriesAnOpenReplacedVersionToTheSurvivor`; `test_aChainOfJoinsResolves`; `test_twoJoinsOfOneParagraph_theNewestHoldsItsNotes`; `test_aSpanNoteFollowsItsWordsToTheSplitHalf`, `test_aWholeParagraphNoteStaysOnTheFirstHalf`, `test_aSpanResolvingInTwoHalvesStays`; `test_aSplitAgainstTheOtherDevicesEditRaisesTheExistingNote` (RULING-70 as it stands: one replaced version on P holding the other's whole text); `test_acceptTargetFollowsAJoin`; `test_aLogWithNoRule5LineDerivesAsBefore` (the existing suites' fixtures, homes `.none`, `staleReason` nil exactly where `isStale` was false). Disable experiments: coverage without the join branch (RULING-68 resurrects: the join-wins test fails); homes off (the follow tests fail).
- [ ] Compile-forced: change the four `derive` callers and the three `acceptTarget` callers; no default parameter (the census is the compiler). Phone: `AnnotationLoading.read` passes `state.homes`; `test_thePhoneReadsANoteOnTheSurvivor` in the phone suite.
- [ ] `core`, fast, `phone`. Commit.

### Task 3: The guess in the fold (Core)

**Files:** Modify `ParagraphMembership.swift`, `Deriver.swift` (`DerivedState`), `ParagraphHomes` (Task 2), `MaughamNotes.swift` (`derive` `:155-207`, one line: a guessed copy is a possible duplicate); tests `Packages/MaughamCore/Tests/MaughamCoreTests/GuessFoldTests.swift` (new).

**Interfaces — Produces:**
```swift
public struct GuessedRemoval: Equatable, Sendable {   // a paragraph a guess took out, with no likely successor standing
    public let paragraphId: String; public let text: String; public let cause: String   // cause: the guessing line's opId
}
// DerivedState gains `guessedCopies: [UnmatchedCopy]` (UnmatchedCopy.reMintOpId carries the guessing line's opId) and `guessedRemovals: [GuessedRemoval]`
```
**Contract (design part 2, RULING-72, M9-OL-058; Denver D4):**
- An id in a rule-5 line's `guessed` was given its identity by the word matcher on that line. A note on it created before that line derives with `staleReason = .guessed` until the note is answered.
- A removal with `guess` is covered by the witness rule as any removal (never join-wins). With `into` it names the matcher's likely successor: the removed paragraph's notes derive on the successor (`homes`, cause `.guessed`) while the removal covers it and the successor stands.
- **The crossing duplicate:** a guessed removal that does not cover (another device's unseen change brought the paragraph back, RULING-68) while a paragraph minted guessed on the same line stands with equal visible words → that minted paragraph is a `guessedCopy`. `MaughamNotes.derive` makes it a `possibleDuplicate` note exactly as an unmatched copy ("This paragraph may appear twice.", Keep Both, Remove This One; the phone's Keep Both): no new kind, no surface change.
- A guessed removal that covers and has no successor standing is a `GuessedRemoval` (2b draws it, with Restore).

- [ ] **Failing tests:** `test_aNoteOnAGuessedIdIsStaleWithTheGuessReason`; `test_aGuessedRemovalWithASuccessorCarriesItsNotes`; `test_theCrossingDuplicateThroughTheFallbackSaysMayAppearTwice` (the ops of `CrossingIdenticalEditsTests`' `type` control, hand-built with the marks); `test_aGuessedRemovalThatCoversWithNoSuccessorIsListed`; `test_unmarkedFallbackLinesFoldAsBefore`. Disable experiment: guessed copies off → the crossing test shows twice with no note.
- [ ] `core`. Commit.

### Task 4: Two arrangements in the fold (Core)

**Files:** Modify `ParagraphMembership.swift` (`fold` order branch `:369-381`, `arrangements` `:276`, `placements` `:282`, `resolveOrder` `:766-845`), `Deriver.swift` (`DerivedState`), `DeriveCost` (`:5-20`); tests `Packages/MaughamCore/Tests/MaughamCoreTests/ArrangementFoldTests.swift` (new), `ReMintAliasTests` (the step bound).

**Interfaces — Produces:**
```swift
public struct OrderCollision: Equatable, Sendable {    // two devices rearranged one chapter while apart
    public let otherOrder: [String]                     // the arrangement replaced (as written, read through aliases)
    public let replaced: String; public let replacedBy: String   // opIds: the arrangement replaced, the line that stands
}
// DerivedState gains `orderCollisions: [OrderCollision]` (sorted by replacedBy)
```
**Contract (design part 6; Denver D2, D5):** a rule-5 line with `sequence` and `arrangedFrom` (base B, line L) is compared, over the ids both hold (read through aliases), with the arrangement standing when it folds (S: the newest counted arrangement before it):
- L keeps B's relative order (the writer added, deleted, split or joined, but moved nothing): the line **places** only the ids not in B, after their predecessor in L (the `placements` mechanism), and arranges nothing. An addition never undoes another device's move (survey problem 1).
- L rearranges B and S equals B in relative order: L arranges (today's rule).
- L rearranges B and S rearranges B too: L arranges (the newer stands) and the fold records an `OrderCollision` holding S.
- A collision ends when a later line arranges from the arrangement that stood after it (its writer saw it), or when the standing arrangement is the other order again (Use The Other Order, 2b).
- A line with `sequence` and no `arrangedFrom` (any older rule; every revert, rewind and their ⌘Z, which restore an order absolutely, RULING-74; a re-mint) arranges as today and never collides.
- Cost: the comparison is linear in the line's length, once per rule-5 order line; `DeriveCost` counts it and `ReMintAliasTests`' long-log bound includes it.

- [ ] **Failing tests:** `test_anAdditionAgainstAMoveKeepsBoth_inBothOrders`; `test_aDeletionAgainstAMoveKeepsTheMove`; `test_twoRearrangementsTheNewerStandsAndCollide_inBothOrders`; `test_aRearrangementThatSawTheOtherDoesNotCollide`; `test_aRevertLineArrangesAbsolutelyAndNeverCollides`; `test_aCollisionEndsWhenTheOtherOrderStandsAgain`; `test_aLogWithNoArrangedFromDerivesAsBefore`. Disable experiments: the placement branch off (the addition test loses the move); the collision record off.
- [ ] `core`. Commit.

### Task 5: Edit Anyway's vouched ids (Core fold + companion + Mac switch on)

**Files:** Modify `ReMintPlan.swift` (reused rule `:79-113`, skip `:208-212`), `RenderIds.swift` (`version`, `ids`, `make` `:81`), `Bootstrap.swift` (`run` `:32-37`), `Maugham/OpLog/Document.swift` (`writeRenderIds` `:1758, :1773`: hand `latestChange`), `Maugham/OpLog/Document+Load.swift` (`editAnywayUsesTheCompanion` `:52`, `:631`); tests `ReMintAliasTests` (new pins beside the released ones), `RenderIdsTests`, `MaughamTests/OpLog/EditAnywayReusesIdsTests.swift`, `ToldNotSilentPropertyTests` (companion shapes).

**Interfaces — Produces:** `RenderIds` version 2 gains `witnesses: [String?]` (per entry, the opId of the line whose words the render shows for that id: the mirror's `latestChange`; nil where `ids` is nil); a version-1 companion is never used. `Bootstrap.run(…suppliedIds:)` writes `vouched` for every id it took from a companion, with its witness. `Document.editAnywayUsesTheCompanion` is deleted (no switch).

**Contract (survey problem 6; M9-OL-060's successor):** a vouched id of a re-mint is its root's own (as a reused anchor); its words apply only while (a) its witness line is not handed and (b) no handed manuscript line for its root sorts after the witness. Otherwise they are skipped and the root's own history decides. A reused anchor with no vouch (every released build's) keeps today's rule exactly. Result: partial delivery shows the companion's words, never older ones; the whole history arriving changes nothing visible; a newer line arriving out of order wins.

- [ ] **Failing tests (Core):** `test_aVouchedIdShowsItsWordsWhileItsWitnessIsMissing` (the whole-branch I1 sketch: page keeps "One. More."); `test_aVouchedIdDefersToItsWitnessOnceHanded`; `test_aVouchedIdNeverStandsOverANewerLine` (the newer segment handed, the witness's segment not); `test_anUnvouchedReusedAnchorIsUnchanged` (beside, and not editing, `test_aReusedAnchorNeverAppliesTheSnapshotsWords` and `test_aReusedAnchorAheadOfTheArrivedHistoryIsNotApplied`). Mac: re-point `EditAnywayReusesIdsTests` to the plan-1 brief's original assertions (twelve `CUT TO:`, A's log arrives, every paragraph joins by id, no "may appear twice", B's typing kept) plus the partial-delivery leg (no shown word leaves B's page). Generator: `companionIgnored`/`companionIgnoredInPart` become `companionUsed`/`companionUsedInPart`, `historyArrivedWithoutItsNewestLine` asserts no word leaves B's page and no duplicate note. Disable experiment: rule (b) off fails the newer-line pin; the vouch ignored fails the Mac test with "may appear twice".
- [ ] Census: `vouched:` is set only in `Bootstrap.run`; `writeRenderIds(` keeps its census and now passes witnesses.
- [ ] `core`, fast, `full`, `phone`. Commit.

### Task 6: The Mac writes joins, splits and arrangements; M1

**Files:** Modify `Maugham/OpLog/Document.swift` (`setFullText` `:2047-2195`, `emitBurstOnce` `:2555`, the line at `:2651-2666`, `removals` `:578`, `noteWritten` `:520-539`), `Maugham/OpLog/Document+EditIdentity.swift` (hand `lastIdentityOutcome.absorbed/.split` on), `Maugham/OpLog/PendingBuffer.swift` (disk shape `:25`, `DiskState` `:355`), `Maugham/OpLog/Document+Load.swift` (crash recovery's burst), `Maugham/OpLog/Document+ExternalChange.swift` (a merge over pending joins), `Maugham/OpLog/Document+RewindUndo.swift:248` (M1), `Document+Annotations.swift:75` (live homes); `TripwireGrepTests` (two censuses); tests `MaughamTests/OpLog/JoinSplitRecordTests.swift` (new), `MaughamTests/OpLog/ArrangementRecordTests.swift` (new), `CheckpointRevertOrderTests` (M1).

**Interfaces — Consumes:** Task 1's fields, `ParagraphEditIdentity.Outcome.absorbed/.split`, `Document.orderTakenIn`. **Produces:** `PendingBuffer` holds `joins: [String: String]` (absorbed → survivor) and `splits: [String: String]` (half → from), persisted (old files: none); the Document's live `homes` = taken-in homes plus pending joins.

**Contract:**
- A join the door chose (`absorbed`) is held pending until the burst that writes the absorbed id's removal; that removal is built in `Document.removals` (the one door) with `into` = the survivor. A split (`split`) writes `SplitRecord{from, into}` on the line that marks the half `created`. A join or split delivery that fell back writes neither (the guess is Task 7's).
- Lifecycle of a pending join: created by `setFullText` from a chosen outcome; ended by the burst that writes the removal; dropped when the absorbed id returns (`returnParagraph`, a `.returned` slot, a revert) or the survivor leaves before the flush; kept across a merge (rebased with the order) and across a crash (the pending file). Pending splits the same, ended by the line that creates the half.
- Every typing burst that carries `sequence` carries `arrangedFrom = orderTakenIn` as it stood before the line (the crash recovery's order burst the same, from the file's `taken`). Revert, rewind and their ⌘Z write no `arrangedFrom`.
- The live note list shows a joined paragraph's notes on the survivor at once (pending joins in the Document's homes), and the sweep (by derived `paragraphId`) archives none of them.
- **M1:** the revert's ⌘Z declines when `sequence` differs from the post-restore order as it does for words (the existing sentence), so it never undoes another device's move untold.
- Censuses: `test_joinAndSplitRecordsAreBuiltInOneFunction` (`into:` and `SplitRecord(` appear in production only where named); `test_arrangedFromIsWrittenInOneFunction`.

- [ ] **Failing tests (two Macs, through `SyncMac.edit`):** join "Rain." into the paragraph above with a note on "Rain." → after flush and settle the note is open on the survivor on both Macs and cold, stale, never archived; **RULING-75**: B edits "Rain." unseen, both sort orders → "Rain." stays absorbed on both Macs, an `AbsorbedVersion` holds B's words; ⌘Z of the join before and after the flush → "Rain." returns as itself with its note; a crash between the join and the flush → the recovered line carries `into`; split with a span note on the second half's words → the note follows to the half on both; split against B's unseen edit → the existing note; **arrangements**: A moves, B adds unseen (both orders) → both stand; A moves, B moves unseen → newer stands, an `OrderCollision` derived on both; M1: B's move merges after A's revert, A presses ⌘Z → declined, B's order stands. Disable experiments: pending joins dropped at the flush (the RULING-75 test resurrects "Rain."); `arrangedFrom` not written (the addition test loses the move).
- [ ] fast, `full`. Commit.

### Task 7: The fallback marks its guesses (Mac); M9-OL-058

**Files:** Modify `Maugham/Editor/RenderFilter.swift` (`restorePairs` `:213`: report what it decided), `Maugham/OpLog/Document+EditIdentity.swift` (`fallBack` `:347-362`), `Maugham/OpLog/Document.swift` (`setFullText` hands guess marks to pending; the burst writes them), `PendingBuffer.swift`; `TripwireGrepTests` (`test_paragraphIdentityIsChosenThroughOneDoor` unchanged in count; new `test_guessesAreMarkedInOneFunction`); tests `MaughamTests/OpLog/FallbackGuessTests.swift` (new), `CrossingIdenticalEditsTests` (flip), `RestorePairsEquivalenceTests` (pairs unchanged).

**Interfaces — Produces:** `RenderFilter.restorePairs` returns its pairs plus, per id, how it decided (`exact`, `likeness`, `minted`); its pairs are byte-identical to today's. Pending guess marks: `guessed: Set<String>` and guessed removals (id → likely successor or nil).

**Contract (Denver D4):** a fallback delivery marks guesses only when it both left an id out and minted or paired one by likeness: then every likeness-paired and minted id of that delivery is `guessed`, and every id it left out is a guessed removal, `into` the minted or likeness-paired id whose text is nearest by the matcher's own score (none when there is no such id). A delivery that only deletes, or pairs everything exactly, marks nothing. The marks ride the next burst (written by `markedStepTwo`), are dropped for an id that returns before the flush, and survive a crash in the pending file. The counter is unchanged (it counts reasons, never words).

- [ ] **Failing tests:** `CrossingIdenticalEditsTests`' `type` control flips from a strict expected failure to passing: both Macs show "Beta, again." twice **with** "This paragraph may appear twice." on the new one, Keep Both and Remove This One work, Remove This One leaves one; a fallback that only deletes writes no `guessed`; a note on a likeness-paired paragraph after a fallback reads stale "guessed" on both Macs; a guessed removal with a successor carries its note there; the six-`CUT TO:` fallback (no edits reported) marks the rewritten line's neighbours it re-paired. Disable experiment: marks not written → the crossing test shows twice untold again.
- [ ] Claim M9-OL-058 → COMPLIES (fix loop: pinned production test, filing flipped).
- [ ] fast, `full`. Commit.

### Task 8: The generator and the oracle

**Files:** `MaughamTests/OpLog/ToldNotSilentPropertyTests.swift` (new shape at the end of `Shape`, new `Situation` cases), `MaughamTests/OpLog/Support/PageOracle.swift`, `Support/SyncRig.swift`.

**Contract:** a new shape `recordActs` (last, so no other shape's seeds move) in which both Macs own paragraphs with notes and spans and make: a join against the other Mac's unseen edit to the absorbed paragraph (both orders), a join against an edit to the survivor, a split with a span note on each half, a split against an unseen edit, two rearrangements, a rearrangement against an addition and against a deletion, a fallback whose crossing makes a guessed copy, each at the awkward moments (unsaved, under a sync, after a crash), with `Situation` counters asserted. The oracle (shares no code with the fold) gains: **homes** — a note placed on a paragraph that a join absorbed is open on the paragraph holding the absorbed words, stale (this replaces, for joins only, plan 1's expectation "open on no paragraph": the design changes it; it is not weakened); a span note on a split half is on the half holding its span; **held words** — the unseen words of a joined paragraph are in a note on the survivor on both Macs and cold; **order** — an independent model of the order outcome by pairwise relative order (a move survives an unseen addition; two moves: the later line's order stands and a collision is derived on both). The door shape's join/split counters keep firing. Budget as in Global Constraints.

- [ ] Generator additions first; each must fail against a build with Task 2, 4 or 6 disabled (report the experiments). `core`, `full` (with its alone run), `phone`. Commit.

### Task 9: Register, guides, design

**Files:** `register/reconciliation/OpLog.claims.json` / `.filings.json` (through the generators), `register/01-claims-ledger.json` (`_meta.rulings` statuses for RULING-13, -71, -72, -75, -76, -77; never hand-edit `RULINGS.md`), `Maugham/OpLog/AREA.md`, `Packages/MaughamCore/Sources/MaughamCore/AREA.md`, `MaughamPhone/AREA.md`, the design's "Built" section (a "Built (plan 2a)" paragraph).

- [ ] Claims (new numbers after M9-OL-061): the join wins and holds the unseen edit; notes follow a join, stale; a span note follows a split; stale reasons; an addition does not undo a move; two rearrangements derive a collision; guessed marks and the guessed copy (M9-OL-058 flipped); vouched ids (M9-OL-053 and -060 rewritten; RULING-71/72/77 statuses); schema 13. RULING-75 status: built in the fold, its note drawn in 2b. Each claim's intent says whose ruling (Denver's, or the lead's to be confirmed).
- [ ] AREA lines within ceilings; `DocBudgetTests` green; generators clean. Commit.

## After 2a

Whole-branch review of 2a (seams: Task 2 × Task 6 live homes vs cold homes; Task 3 × Task 7 the marks' meaning on both sides; Task 4 × the merge's live `rebasedOrder`; Task 5 × iCloud delivery order) → one fix wave with its re-review → gates → **do not merge**: re-derive 2b against the built code.

---

## Plan 2b — outline (to be re-derived after 2a is built)

**Dropped on merit, 2026-12-17 (RULING-79): plan 2b is not built; nor is plan 3 (occurrences).**

Each line names its source; contracts and signatures are written after 2a, against what 2a built.

- **B1. Maugham's notes for the new records, and the Mac's answers.** `MaughamNote` replaces `paragraphId` with a `scope` (paragraph or chapter; survey problem 8) so every reader breaks and is fixed; kinds `absorbedVersion`, `orderCollision` (chapter), `guessedRemoval` (chapter). Mac verbs: Keep This for each; the absorbed version's second verb per Denver D1; Use The Other Order (an order line with `arrangedFrom` = the standing order); Restore for a guessed removal (`returnParagraph`, as itself, at its recorded place). To resolve rows, the quiet line, Show (a sheet listing both orders' first lines), the stale reason's words on `AnnotationRow`/Resolve (Denver D3). Design parts 2, 4, 6; RULING-73.
- **B2. The phone.** From Maugham rows for the three kinds, Keep This, "To use the other order, open this on a Mac." and the absorbed version's Mac-only line; the stale reason on rows and detail (`ChapterAnnotationsView.swift:123`, `AnnotationDetailView.swift:189`). RULING-73's phone split.
- **B3. MCP.** `MaughamNoteWire` gains the kinds, `scope` and their facts; `list_annotations`/`get_annotation` gain `stale_reason`; `translation_status`/`read_translation` read the join append (B4). Tool count unchanged; MCP writes nothing.
- **B4. Translations and pane to-dos follow.** `TranslationDeriver.derive` takes `homes`: a survivor shows its record then each absorbed paragraph's while its latest record sorts before the join, stale (Denver D9; survey problem 10); its ten callers compile-forced. `TaskDeriver` pane tasks anchor through homes. Mac and MCP (the phone has neither).
- **B5. Edit Anyway for a solo writer with two Macs** (plan 1 Task 9 M5, Denver D7): the companion on any bootstrap with no log, under Task 5's rule; generator shape.
- **B6. Carries I — the restore and return seam** (survey carries 2, 6–9, 12–16, 18, 19, 20): revert preview from the open document (M2); Restore's ⌘Z as a removal (Task 8 M2); re-mint order in `recordedPredecessors` (M7); the editor ⌘Z of a to-do paragraph keeps its `t-` anchor; the vacuous permit test; the open that recovered something logs and continues (R1); pins for `wordsLastSeen` m1/m2, the standing-words prior, a held restored line, an exactly removed re-mint copy brought back; V1 (a line appended during a merge's derive) and V2 (held own lines) with tests.
- **B7. Carries II — the door, guards and generator** (survey carries 3, 4, 5, 10, 11, 17, 21, 23–26, 35): `isWritten` scalar (M3); delete `Deriver.departed` (M4); measure the reopen gate on a long log; `mutateStatementText`'s describer required (M-a, M-b); the sixth stale-mirror variant (R2); the annotation-writer census (V3); an undo's put-back aged as pre-burst where the record says so (n2); a fallback mid-line keeps the typed run, and two windows on one document (n3, l4); the overflow sentence (n4); the burst-cap timing test (C1).
- **B8. The hand session, release notes, register.** Hand-session script additions (a join and a split with notes on two devices, a two-device rearrangement and an addition against a move, a fallback guess, Edit Anyway with a companion under partial delivery); release notes (n5's split sentence, retroactive revert notes, paired release, the old-build window); claims and rulings for 2b; design "Built (plan 2)".

## Design problems found while planning

See `docs/superpowers/notes/2026-12-13-recorded-not-guessed-p2-survey.md`, "Design problems found while planning", each with its evidence and options. In one line each:
1. A stale order line that only adds or deletes silently undoes another device's move (`ParagraphMembership.swift:769-771`) — the design's rearrangement definition would raise no note; Task 4 places such a line instead (Denver D2).
2. Use The Other replaces the whole paragraph, so it cannot answer a join's held version — new record and verb (Denver D1).
3. A join drops the absorbed paragraph's open "changed on two devices" record (`:668-670`) — Task 2 carries it to the survivor.
4. The old-build window: an old Mac with the book open folds rule-5 lines without their records, and its sweep archives followed notes — Denver D6.
5. A join whose witness has not arrived cannot win: the absorbed words show twice until it lands.
6. Edit Anyway's mark alone is not enough: segments arriving out of order would put a snapshot over newer words; the companion needs a witness per entry (Task 5).
7. The matcher cannot say a guess "could have moved a note"; the plan marks only deliveries that both left out and minted or likeness-paired (Denver D4).
8. Chapter-scoped notes do not fit `MaughamNote.paragraphId` (non-optional) — 2b B1 replaces it with a scope.
9. Two devices joining one paragraph into different survivors — newest join holds its notes (Denver D8).
10. Translation appends are ordered by ULID across devices; clock skew can end one early (no words lost).
11. A split against an unseen edit shows the split-off half's words twice by RULING-70 as it stands — kept.

## Decisions for Denver

**Until Denver answers, each recommendation below is built as the lead's ruling (recorded in the plan's ledger with its cost if wrong); none is settled.** Plan 1's open questions (its ledger's FOR DENVER lines; the whole-branch review's Q1–Q4) stay open beside these.

In the survey, each with a two-device example and a recommendation: D1 the join note's verb (recommend "Bring It Back"); D2 an addition against a move (recommend both stand); D3 the three stale reasons' words; D4 what counts as a guess, and the guessed removal's note with Restore; D5 the order note's words and buttons (confirm); D6 an older Mac's archive of followed notes (recommend not honoured where the words stand); D7 the companion for a solo writer's two Macs (recommend yes); D8 two joins of one paragraph (recommend the later holds the notes); D9 translations at a join and a split (confirm); D10 schema 13 and the paired versions (confirm); D11 a joined paragraph's replaced-version note moves to the survivor (recommend yes).
