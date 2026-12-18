# Plan 2 survey: verified facts, carries, design problems, decisions

Read at `claude/recorded-not-guessed` dd307d04 (clean). Every name below was opened; line numbers are at that commit.

## Verified facts relied on

### The op line and the schema
- `Op` fields → `Packages/MaughamCore/Sources/MaughamCore/Op.swift:5-33`: `removed`, `orderRule`, `created`, `restored` are the step-2 fields; each is nil-and-absent on lines that do not carry it.
- `Op.Removal` → `Op.swift:55-82`: `paragraphId`, `witness`, `exact` (written only when true). The natural home for a join's and a guess's flag.
- `Op.currentOrderRule = 4`, `wordsOnlyReMintRule = 4`, `toldOrderRule = 3` → `Op.swift:40,47,53`. Rules are compared with `>=`.
- `Op.copy(...)` → `Op.swift:338-349`, "the one field-by-field copy"; `markedStepTwo(removed:created:restored:)` → `Op.swift:361-374`, the one place a Mac writer marks a line; returns a non-manuscript line unchanged.
- Old decoders ignore unknown keys (synthesized `Codable`, `CodingKeys` at `Op.swift:296-302`); an unknown kind reads `.unknown` and is inert (`Deriver.appliesToManuscript`, `Deriver.swift:380-424`). So an old build folds a schema-13 line as if its new fields were absent: only the schema gate keeps it out.
- `ProjectManifest.currentSchemaVersion = 12`, doc comment for 11 and 12 → `ProjectManifest.swift:205-221`; `toldSchemaVersion = 11` → `:226`; `holdsTheToldRule` → `:230`.
- The raise at open: `DocumentStore.raiseToThisBuildsNumber()` → `Maugham/Stores/DocumentStore.swift:1560`, keyed on `currentSchemaVersion`; awaited before the first load (`:765`); `keepTheLiveStoreAtThisBuildsNumber` → `:1609`; adoption keeps the number → `Maugham/Stores/ProjectStore+ManifestAdoption.swift:77-92`.
- Old phone: `ProjectsBrowser` decodes with `decodeGuardingSchema` and drops a too-new book from its list → `MaughamPhone/Storage/ProjectsBrowser.swift:99-110`. The phone's told-rule probe → `MaughamPhone/Annotations/AnnotationWriter.swift:607-611` (asks `toldSchemaVersion`, unchanged by a bump).
- The gate's known limit (inherited): "It binds at an old build's next open, not at once. An old Mac that already has the book open keeps writing until it is relaunched" → `docs/superpowers/specs/2026-12-04-told-not-silent-design.md:229`.

### The door and what it already knows
- `ParagraphEditIdentity.Join {from, into}`, `Split {from, newIndex}`, `Outcome {slots, absorbed, split}` → `Packages/MaughamCore/Sources/MaughamCore/ParagraphEditIdentity.swift:70-102`. `choose(...)` → `:616`. `Memory` → `:137`; `burstRangeLimit = 4096` → `:150`; `isWritten` (whole-branch M3) → `:692` (the review cited :597; it moved).
- `IdentityFallback.Reason` → `ParagraphEditIdentity.swift:36-50`.
- `Document.chooseIdentities(...)` → `Maugham/OpLog/Document+EditIdentity.swift:171-263`; it stores the outcome in `lastIdentityOutcome` (`:261`; declared `Maugham/OpLog/Document.swift:997`). **No production code reads `absorbed` or `split`**: the only readers of `lastIdentityOutcome` are `recordTheDeliverysReturns` (`Document+EditIdentity.swift:270`) and `setFullText`'s returned set (`Document.swift:2134`).
- `fallBack(_:...)` → `Document+EditIdentity.swift:347-362`: counts the reason, calls `RenderFilter.restorePairs` (`Maugham/Editor/RenderFilter.swift:213`), which returns `[(id, text)]` only; it does not say which ids it matched exactly, by likeness, or minted.
- `setFullText(_:preEditCursor:postEditCursor:reporting:)` → `Document.swift:2047`: builds changes; `removedIds = old sequence − new sequence` (`:2163`); flags the sweep with `SweepReason.userTyped` (`:2164-2167`); prunes removed ids from `paragraphs` (`:2179`).
- What a join writes today: a change to the survivor plus, at the burst, a witnessed removal of the absorbed id built by `Document.removals(leavingOut:changes:opId:)` (`Document.swift:578`, the one removal door, census `TripwireGrepTests.test_manuscriptRemovalsAreBuiltThroughOneDoor`, `MaughamTests/TripwireGrepTests.swift:15322`). The absorbed paragraph's notes are archived by the sweep (RULING-75 status, `register/RULINGS.md:846`).
- The burst: `emitBurstOnce()` → `Document.swift:2555`; the line is built at `:2651-2666` (`sequence: emitSequence ? sequence : nil`, then `markedStepTwo(removed: removals(...), created: mints(in:), restored:)`).
- `orderTakenIn` → `Document.swift:490`: "the paragraphs the log holds, as this Document last took the log in or wrote an order". Set by `noteWritten` (`:538`) and `takeIn` (`:545`). This is exactly "the arrangement an order change started from".
- `PendingBuffer` disk shape `{ basis?, changes, returned?, seen?, sequence, taken?, witnesses?, writtenAt? }` → `Maugham/OpLog/PendingBuffer.swift:25`; `markReturned` → `:330`; `DiskState` → `:355`. Old files without a field load as none (the plan 1 precedent).
- `Document.removedForTheSweep` → `Document.swift:753`; `sweepOrphanedAnnotations(reason:)` → `Maugham/OpLog/Document+Annotations.swift:1911`, which archives open notes whose **derived** `paragraphId` is in the removed set (`:1916-1920`). So notes the derive re-homes onto a survivor are spared without touching the sweep.
- `IdentityFallbackCounter` → `Maugham/Stores/IdentityFallbackCounter.swift`; shown in Project Settings ▸ Advanced (design "Built (plan 1)").

### The fold
- `ParagraphMembership` header (rules 2, 2a, 3, 4, re-mints, the told rule) → `Packages/MaughamCore/Sources/MaughamCore/ParagraphMembership.swift:22-106`.
- Coverage (rule 3): a removal covers only if its witness line is handed and its visible text equals the paragraph's latest visible text, and it is newer than the latest `restored` → `ParagraphMembership.swift:701-713`. A missing witness covers nothing.
- A step-2 text change puts its paragraph back in play (RULING-68) → header `:36-38`, `step2TextAt` at `:352-353`.
- Order: `resolveOrder(of:)` → `:766-845`. **The newest order line arranges every member it names** (`:769-771`); members it leaves out hang after their predecessor. Order lines are kept as written in `arrangements` (`:276`, appended at `:377`). Re-mint `placements` (`:282`, `:634`) place only a line's new ids, without arranging: a ready mechanism for a line that should place without arranging.
- The told rule: `noteReplaced(by:prior:in:visible:isRevert:)` → `:430-456`; `toldRevert` includes `.checkpointRestore` → `:314-315`; records for non-members are dropped at the end (`result`, `:668-670`), so **a join today drops any open "changed on two devices" record of the absorbed paragraph**.
- `Deriver.DerivedState` (`paragraphs`, `sequence`, `latestChange`, `aliases`, `replaced`, `paragraphsHoldingReplacedVersions`, `unmatchedCopies`) → `Packages/MaughamCore/Sources/MaughamCore/Deriver.swift:73-120`. `Deriver.departed(ops:)` (whole-branch M4, no production caller) → `:294`.
- Re-mints: `ReMintPlan` marks a step-2 re-mint's `created` id "reused" when named before, and never applies its words → `Packages/MaughamCore/Sources/MaughamCore/ReMintPlan.swift:79-113, 208-212`; `foldReMint` → `ParagraphMembership.swift:604-644`.
- `Bootstrap.run(projectURL:docId:mdURL:device:session:opStore:suppliedIds:)` → `Packages/MaughamCore/Sources/MaughamCore/Bootstrap.swift:32-37`.
- `RenderIds` fields `version`, `ids: [String?]`, `fingerprint`; `make`, `fileURL`, `write`, `remove`, `matching` → `Packages/MaughamCore/Sources/MaughamCore/RenderIds.swift:50-184`. **It holds no witness opId per entry.**
- `Document.editAnywayUsesTheCompanion = false` → `Maugham/OpLog/Document+Load.swift:52`; the one use → `:631`. Companion write every autosave, ungated → `Document.swift:1758` (`writeRenderIds`, `:1773`); census `TripwireGrepTests.test_everyCleanRenderWrittenToDiskWritesItsCompanion` (`:17351`).
- The live order rebase (pure, Mac-only) `Document.rebasedOrder(base:live:merged:edited:)` → `Maugham/OpLog/Document+ExternalChange.swift:541-561`.

### Attachments
- `AnnotationDeriver.derive(ops:paragraphs:amendments:figure:aliases:)` → `Packages/MaughamCore/Sources/MaughamCore/AnnotationDeriver.swift:26-32`. A note's `paragraphId` is its creation line's change id read through `aliases` (`:129-130`); `isStale = paragraphStale || spanIsStale || figureIsStale` (`:149-186`), a Bool; **no stale reason exists anywhere**.
- `aliases:` has no default and four callers: `Document+Annotations.swift:75` (Mac cache, passes the live `paragraphs` and taken-in `aliases`), `Maugham/OpLog/RewindImpact.swift:69`, `Maugham/Views/PartialRestorePicker.swift:456`, `Packages/MaughamCore/Sources/MaughamCore/AnnotationAggregation.swift:56` (the phone's and the project walk's door).
- `SuggestionSplice.acceptTarget(paragraphId:sequence:paragraphs:aliases:)` and the `in state:` overload → `Packages/MaughamCore/Sources/MaughamCore/SuggestionSplice.swift:147-165`; callers `Document+Annotations.swift:603`, `RewindImpact.swift:244`, phone `AnnotationWriter.swift:227`. The phone's revert reads `paragraphs[change.paragraphId]` raw → `AnnotationWriter.swift:557-562`.
- Stale shown: Mac `Maugham/Views/AnnotationRow.swift:289` ("Stale" capsule), `Maugham/Views/Resolve/ResolveNoteVerbs.swift:119`; phone `MaughamPhone/Annotations/AnnotationDetailView.swift:189`, `ChapterAnnotationsView.swift:123` ("stale"); MCP `is_stale` → `Maugham/MCP/Tools/AnnotationReadTools.swift:487,505`.
- Maugham's notes: `MaughamNote.Kind {replacedVersion, possibleDuplicate}` (exhaustive; "a third kind is a compile error at every reader") → `Packages/MaughamCore/Sources/MaughamCore/MaughamNotes.swift:20-36`; `paragraphId: String` non-optional → `:81`; `MaughamNotes.derive` turns `state.replaced` and `state.unmatchedCopies` into notes → `:155-207`. Mac verbs `keepThis`, `useTheOther` (replaces the **whole** paragraph text with the replaced version, `setParagraph`), `keepBoth`, `removeThisOne`, `reopenMaughamNote` → `Maugham/OpLog/Document+MaughamNotes.swift:166-451`. MCP wire `MaughamNoteWire` (`paragraph_id: String`, `kindNames`) → `AnnotationReadTools.swift:410-440`. Phone: `MaughamPhone/Annotations/MaughamNotePresentation.swift`, `MaughamNoteDetailView.swift`, `ChapterAnnotationsView.swift:142`; the phone derives through `AnnotationLoading.read` → `MaughamPhone/Annotations/AnnotationLoading.swift:162-170`.
- Translations: `TranslationRecord {opId (ULID), paragraphId, language, text, sourceHash, verbatim, at}` → `Packages/MaughamCore/Sources/MaughamCore/TranslationRecord.swift:5-18`; `TranslationDeriver.derive(records:sequence:paragraphs:language:)` keyed by paragraph id, latest wins, an absorbed paragraph's record becomes an orphan → `TranslationDeriver.swift:48-85`. Ten production callers (Mac + MCP + Publish + Compiler); **the phone has no translations**.
- Tasks: Mac-only (`Maugham/OpLog/TaskDeriver.swift`); inline to-dos ride in the text (`t-` anchors, `TaskAnchorAlignment`); pane tasks carry `anchorParagraphId` from the creation line's change (`TaskDeriver.swift:145`).
- Revert ⌘Z guard compares words only: `guard doc.paragraphs == postParagraphs` → `Maugham/OpLog/Document+RewindUndo.swift:248` (whole-branch M1).
- Revert preview reads disk: `PartialRestorePicker.swift:418` (`opStore.load`); the revert flushes first: `Document+Rewind.swift:102` (whole-branch M2).

### The generator
- `ToldNotSilentPropertyTests.Shape` (last case `doorActs`) and `Situation` (incl. `companionIgnored`, `companionIgnoredInPart`, `historyArrivedWithoutItsNewestLine`, `doorSplit`, `doorJoin`, `identicalCrossing`) → `MaughamTests/OpLog/ToldNotSilentPropertyTests.swift:997-1074`. Oracle `MaughamTests/OpLog/Support/PageOracle.swift` (`identityViolations`, `seenInARemovedNote`, `excusedByARemovedNote`); rig `MaughamTests/OpLog/Support/SyncRig.swift`. Core's `EditIdentityGeneratedTests` / `EditIdentityModel` in `Packages/MaughamCore/Tests/MaughamCoreTests/`.
- `CrossingIdenticalEditsTests` holds the `type` control as a strict expected failure (ledger, Task 10 fix round 1).
- The one door for identity: `TripwireGrepTests.test_paragraphIdentityIsChosenThroughOneDoor` (`:17039`); `test_everySetFullTextCallerNamesItsAct` (`:17206`); `manuscriptWriterCallSites` (`:13497`).

## Carries from plan 1 triaged "plan 2" (with source)

From `whole-branch-review.md`:
1. M1 revert's ⌘Z undoes another device's reorder untold (`Document+RewindUndo.swift:248`) → 2a Task 6.
2. M2 revert preview reads disk, revert flushes first → 2b carries.
3. M3 `isWritten` per-unit allocation (`ParagraphEditIdentity.swift:692`) → 2b carries.
4. M4 `Deriver.departed` unused → 2b carries (delete).
5. Task 5 reopen-gate cost (two mirror passes + `annotations()` per load/merge) → 2b, measured on a long log.
6. Task 5 standing-words prior pinned by shape only → 2b.
7. Task 5 no test of a held restored line → 2b.
8. Task 5 m1 `wordsLastSeen` drops `latestChange` on an exact witness for an unmatched copy that is its own root → 2b (pin).
9. Task 5 m2 newest witness not in the mirror → nil prior → 2b (pin; V1 is one way in).
10. Task 6 M-a `mutateStatementText`'s optional describer → required → 2b.
11. Task 6 M-b census catches only a literal `nil` → with 10.
12. Task 8 M2 Restore's ⌘Z logs an emptied change (redo prior "") → removal form → 2b.
13. Task 8 M7 re-mint order in `recordedPredecessors` → 2b.
14. Task 8 editor ⌘Z of a to-do paragraph mints a fresh `t-` anchor → 2b.
15. Task 8 m1 reviewer-permit test's merge leg is vacuous → 2b.
16. Recovery R1 an open that recovered something fails if the spend fails → log and continue → 2b.
17. Recovery R2 generator never makes unsaved typing in a paragraph the peer deletes → 2b (sixth stale-mirror variant).
18. Fold re-review: Core pin for an exactly removed re-mint copy brought back by a revert → 2b.
19. V1 a line appended during a merge's derive await drops from the mirror (`Document+ExternalChange.swift:202-339`) → 2b.
20. V2 own sealed lines held under a later permit change → every pending file stale → 2b (pin which arm runs).
21. V3 census: every production annotation append for an open docId goes through its Document → 2b.

From `whole-branch-rereview-1.md`:
22. n1 the companion is written and uploaded every autosave with no reader → closed by 2a Task 5 (it is read).
23. n2 an undo's put-back is aged as the current run → 2b.
24. n3 a fallback mid-line forgets the line typed so far → 2b, with 25.
25. l4 (`final-fix-report.md`): two windows on one document, one typing into the run the other broke → 2b.
26. n4 overflow doc sentence wrong (`ParagraphEditIdentity.swift:119-122`) → 2b (words).
27. n5 release-notes sentence: "the oldest words keep the paragraph" for any split in the session → 2b (release notes).

From the ledger and the other reports:
28. M9-OL-058 the fallback's crossing duplicate, untold → 2a Task 3 + Task 7.
29. Part 7 / M9-OL-060: Edit Anyway reads the companion once a mark exists → 2a Task 5.
30. Task 9 M5 solo writer, two Macs: use the companion on any bootstrap with no log → 2b, after Denver's word.
31. Fold re-review N1 retroactive notes on update (words + paired release) → 2b release notes (no code).
32. `seenInARemovedNote` (fold re-review item 4): should a replaced-version note on a removed paragraph stay in To resolve → becomes live for joins (2a Task 2 carries a joined paragraph's records to the survivor); the deletion case stays Denver's.
33. Recovery re-review 2 / Q4: tell what a crash recovery did not reapply → Denver (not scheduled).
34. Q3 (M5): revert target = every line minted to the pointer → Denver (no change proposed).
35. C1/C2 burst near the cap: cost and real run counts → 2b hand session + a Core timing test.
36. Clock-skew false "may appear twice" (Task 9 M2, ReMintPlan rule) → Denver (pinned today's outcome).
37. Tripwire rows 62–64 + the Build-flow line at merge → the lead, at plan 1's merge (not plan 2).

## Design problems found while planning

1. **A stale order line that only adds or deletes silently undoes another device's rearrangement.** `resolveOrder` lets the newest order line arrange every member it names (`ParagraphMembership.swift:769-771`). A burst carries the whole `sequence` whenever the order changed, an added paragraph included (`Document.swift:2599, 2630`). So: desktop moves "Three" above "One" and saves; the laptop, not having seen it, adds a paragraph and saves later; the laptop's line names the old order and the move is gone on both, untold. The design's definition ("adding, splitting, joining or deleting is not a rearrangement") means no note would be raised for it. Options: (a) a rule-5 line that did not rearrange relative to its `arrangedFrom` places only its new paragraphs (through the existing `placements` mechanism) and arranges nothing — the move stands and the addition lands after its predecessor; (b) raise the order note here too; (c) leave it. Recommend (a): it is the fold-level twin of the live merge's `rebasedOrder`, which already keeps both.
2. **Use The Other cannot answer a join's held version.** `useTheOther` replaces the paragraph's whole text with the replaced version (`Document+MaughamNotes.swift:244`). On a join, the survivor holds both paragraphs' words; replacing it with the other device's version of the absorbed paragraph deletes the survivor's own words. The held version needs its own record (`AbsorbedVersion`) and verb. Options in Decision D1.
3. **A join drops an open "changed on two devices" record of the absorbed paragraph** (records for non-members are dropped, `ParagraphMembership.swift:668-670`), so a note in front of the writer vanishes at a join although the words are still on the page. 2a Task 2 carries them to the survivor as absorbed versions.
4. **The old-build window.** The gate binds at an old build's next open (told-not-silent design :229). Until then an old Mac folds schema-13 lines without their new fields: it resurrects a joined paragraph on another device's unseen edit (RULING-68), lets a stale order line override, ignores guess marks, and skips vouched words as a reused anchor. Worse, its sweep archives the notes that followed a join (automation `claudeArchive`, cause paragraph-deleted), and those lines sync: on new builds the followed notes then read archived. Options: (a) accept and say so in the release notes (the plan 4 precedent); (b) also have the derive not honour an automation paragraph-deleted archive of a note whose home paragraph stands. Recommend (b) plus the note (Decision D6).
5. **A join whose witness line has not arrived** (iCloud delivers each file in any version): coverage needs the witness handed (`ParagraphMembership.swift:709-711`). The join-wins rule cannot tell then whether the joiner saw the absorbed paragraph's latest words, so the absorbed paragraph stays a member and its words show twice (inside the survivor and on their own) until the witness lands. Planned as "shows twice before dropping" (RULING-69); transient, untold.
6. **Option 1 for Edit Anyway is unsound without a witness per entry, even with a mark.** A mark alone lets the fold tell a companion id from a released reused anchor, but the rule "apply where the root never showed the words" still puts a snapshot over newer words when the other Mac's segment files arrive out of order (a sealed segment and its successor are separate files, `OpLogStoreSegmentTests` / tripwire 17): the newer segment's line is handed, the line that wrote the snapshot's words is not, so the root "never showed" them and they are applied over the newer ones. Planned rule: the companion records, per id, the opId of the line whose words it rendered (`latestChange`), and the bootstrap line vouches for each id with that witness; a vouched id's words apply only while its witness is not handed and no handed line for its root sorts after the witness. Residue (older than the branch): a released anchored `.md` reopened ahead of its history is unchanged (`test_aReusedAnchorAheadOfTheArrivedHistoryIsNotApplied`).
7. **The matcher cannot say "this could have moved a note between look-alikes".** `restorePairs` returns pairs only (`RenderFilter.swift:213-219`). The only honest signal it can give is which ids it decided by likeness or minted, and which it left out. Planned rule: a fallback delivery marks its guesses only when it both left an id out and minted or paired one by likeness (a delivery that only deletes is not a guess: the words are gone). Decision D4.
8. **Chapter-scoped notes do not fit `MaughamNote`.** `paragraphId` is non-optional (`MaughamNotes.swift:81`) and every reader assumes it (MCP `paragraph_id: String`, To resolve rows, the phone). Making it optional compiles at most readers silently (optional promotion). Planned for 2b: replace it with a `scope` enum so every reader breaks and is fixed.
9. **Two devices joining one paragraph into different survivors** (A joins Q into P, B unseen joins Q into R): Q's words stand in both P and R (shown twice, nothing lost) and Q's notes need one home. Planned: the newest join by opId is the home; Decision D8.
10. **Translations "appended" must be derived, and are ordered across devices by ULID.** Records are per paragraph, latest wins (`TranslationDeriver.swift:48-85`). Planned: the survivor's translation shows its own record then each absorbed paragraph's, while the survivor's latest record sorts before the join line; a translator's next record for the survivor ends the append. Under clock skew between the translator's device and the joiner's the append can end early or persist a little; no translated words are lost (the records stay).
11. **A split against another device's edit duplicates words on the page by design.** RULING-70 as it stands: if the other device's whole version of P stands, the page shows it and the split-off half R (P's old second half) — those words twice. The split record could tell; the design keeps RULING-70. Noted, not changed.

## Decisions for Denver

D1. **What the note does when a join wins over the other device's edit** (RULING-75). Example: the laptop joins "Rain." into "It was late." making "It was late. Rain."; the desktop, not having seen it, changed "Rain." to "Rain, again." The page keeps "It was late. Rain." and a note on it holds "Rain, again." Options: Keep This, plus (a) "Bring It Back": "Rain, again." returns as its own paragraph right below, under its old identity, so its earlier notes go with it; the joined words stay until you remove them; (b) "Use The Other" replacing the joined-in words inside the paragraph when they are still there word for word, refused otherwise; (c) Keep This only. Recommend (a): nothing guessed, nothing lost, one step.
D2. **A rearrangement against an addition** (problem 1). Example: the desktop moves "Three" above "One"; the laptop, not having seen it, adds "Four" at the end. Today whichever saved later wins the order, so the move can vanish untold. Recommend: both stand (the move, and "Four" after its neighbour); no note, since only one device rearranged.
D3. **Stale reasons' words.** Example: a note on "Rain." after the join reads "Stale: joined into another paragraph."; after a split, a note on the second half's words reads "Stale: this paragraph was split."; after a guess, "Maugham had to guess where this belongs." (design call 3). Recommend these three.
D4. **When the fallback counts as a guess, and the guessed removal.** Example: a delivery the editor could not describe changes "Beta." to "Beta, again." and Maugham's word matching cannot pair them, so it records "Beta." as gone and "Beta, again." as new. Recommend: that (a paragraph left out while one is minted or paired by likeness) is a guess and is marked; a plain deletion is not. Where the guessed-away paragraph comes back because the other device had changed it, the new one carries "This paragraph may appear twice." with Keep Both and Remove This One (RULING-72's note). Where it left with no likely successor, a chapter note says a paragraph was taken out by a guess, with Restore (as itself, in its place) and Keep This.
D5. **The order note** (design calls 4 and 10, confirm): "The order of this chapter was changed on two devices." with Show and Use The Other Order; the chapter's note, in From Maugham and the quiet line; the phone shows it with "To use the other order, open this on a Mac."
D6. **An older Mac archiving notes that followed a join** (problem 4). Example: the desktop on 0.51 still has the book open when the laptop on 0.52 joins two paragraphs; the desktop's tidy-up archives the absorbed paragraph's notes, and that syncs. Recommend: the new build does not honour Maugham's own "paragraph deleted" archive of a note whose paragraph's words still stand; the writer's own archives are untouched.
D7. **Solo writer, two Macs: use the saved ids on any first open with no history** (plan 1's M5). Example: the laptop opens a chapter whose file arrived before its history and no "history hasn't arrived" lock applies; today it matches by words and a screenplay may show "may appear twice". Recommend: use the companion there too, under the same witness rule.
D8. **Two joins of one paragraph** (problem 9). Example: the laptop joins "Rain." into the paragraph above; the desktop, unseen, joins it into the paragraph below. Both keep the words; recommend the later join holds its notes and the other join's paragraph gets no copy of them.
D9. **Translations at a join and a split** (design call 9, confirm): appended and stale at a join until the translator rewrites the survivor; kept whole with the first half at a split, the second half starting with none.
D10. **Schema 13 and versions** (design call 6, confirm): v0.52.0 + phone-v0.20.0 together; an older Mac or phone refuses the book after a 0.52 Mac opens it.
D11. **A replaced-version note on a joined paragraph moves to the survivor** (problem 3; plan 1's `seenInARemovedNote` question, for the join case only). Recommend yes; the plain-deletion case stays your open question from plan 1.
