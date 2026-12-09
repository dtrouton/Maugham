# Following one occurrence through edits

Executable experiment for [Maugham #169](https://github.com/dtrouton/Maugham/issues/169), run December 8, 2026. It compares three ways of keeping an annotation attached to the passage its reader saw. The standalone Swift package replays synthetic drafts, including a session captured by the Mac app’s editor integration test.

**Finding.** A note can recover its original words after they move apart and reunite by keeping fragment history only for the marked passage. Whole-document slices also recover the occurrence. A single contiguous range loses it. After reopening, the shipping app can offer to apply a suggestion to a fresh copy of a word even when its original moved to another paragraph. Keeping a signed record of the marked fragments and the outstanding cut recovered the original across two restarts. [Editor session](#following-only-the-marked-words) · [Cold reopen](#reopening-a-mark-from-signed-history) · [Typing measurements](#an-observer-in-the-mac-editor) · [Move inside one burst](#moving-a-marked-word-inside-one-signed-typing-burst) · [Three-launch results](#cutting-and-pasting-across-three-launches)

The two-device trial found a shipping bug that also reproduces on a single device. Accepting a stale suggestion on `key` can replace the first two letters of `keeps`. Both experimental formats recognized the concurrent move and rewrite as a conflict. [Two-device results and single-device reproduction](#a-move-and-an-offline-rewrite-on-two-devices)

## First comparison with a single range

The **mapped-range model** records the original range, quotation and revision, then maps the range through intervening replacements and moves. It retains one contiguous live range. An edit through the range marks it changed. If the selection separates into two nonadjacent parts, the tracker loses its single placement.

The **slice model** stores each insertion as an immutable run identified by the edit that introduced it. The draft orders ranges from those runs. A move transfers the ranges, a copy creates a new run, and a replacement records what it displaced. A mark can retain multiple source ranges even while they have no single position on screen. The implementation uses flat arrays. Both models retain the original quotation and consume the same revision IDs and UTF-16 edit coordinates. [Mapped ranges](Sources/PassageProbe/MappedDocument.swift) · [Immutable slices](Sources/PassageProbe/SliceDocument.swift)

| Fixture | Observed result |
| --- | --- |
| Rewrite the fourth of six identical screenplay transitions | Both kept the fifth transition’s note on its own occurrence. Maugham’s existing baseline expects that occurrence to inherit the fourth ID. |
| Join two annotated paragraphs, then split them again | Both found both passages and marked the notes stale when the surrounding paragraph changed. |
| Move “She kept the key.” to the end, paste a copy back at the original position, then rewrite the moved sentence | Both kept the reader’s question on the replacement for review. A suggestion on “kept” refused the copy. Undo recovered eligibility at the original occurrence. |
| Delete an annotated sentence, then undo or retype identical words | Both restored the mark on undo. Retyping produced the same manuscript and a different occurrence. |
| Insert a character inside a marked word, then remove just the insertion with a forward delete | Slices recovered the original range as exact. The single-range tracker remained stale. Replacing one **original** character with identical text kept the suggestion ineligible in both models. |
| Move half of “abcd” away and later move those original letters back | Both withheld a single live range while the passage was split. Slices recovered the exact range on reunion. Returning newly copied letters instead kept the suggestion ineligible. |

The gesture checks serialize and decode both the journal and mark, replay the chosen revision, and verify the original quotation, live range, stale status and exact-word eligibility. The fixtures include a selection spanning multiple source runs, an emoji, a combining mark, and insertions at the boundaries of a selection. The comparison establishes an advantage over **this single-range tracker**. A tracker retaining several mapped ranges could also preserve the missing evidence. [Gesture checks](Sources/PassageProbe/GestureFixtures.swift) · [Shipping matcher baseline](../../MaughamTests/Editor/RestorePairsEquivalenceTests.swift#L328)

## What AppKit actually supplied

An unhosted AppKit text view emitted **28 storage edits in seven scenarios**. Both models reproduced each resulting draft. Three observations matter to a production adapter.

- Replacing the second `CUT TO:` produced a delegate range of seven UTF-16 units. The storage callback reported eight and included an untouched newline. Treating the broad callback as a replacement marked the newline changed. Checking the narrower proposed replacement against the entire committed string preserved the newline in both models.
- At the end of the document, undo and explicit re-entry could emit the identical insertion. The undo manager supplied a direction flag. One grouped undo also emitted two callbacks. Programmatic marked-text composition emitted provisional characters before the final committed text.
- In the key scene, a private pasteboard carried a cut token created by the fixture’s command handler. The first adjacent paste with that token and matching payload moved the original. The second paste created a copy. Removing the token made both models treat the first paste as fresh text. On native undo and redo, the adapter verified the recorded group against its callbacks and restored the corresponding occurrence. Replaying storage edits alone lost the moved note.

This exercises real AppKit editing APIs and undo registration on macOS 27.2.1. The fixture supplies the command identities and group boundaries. It uses a private selection export followed by deletion, private selection import, and programmatic input-method calls. The later editor session covers an intervening edit and marks created while the passage is cut. Keyboard routing, a physical input method, cross-piece transfers, and macOS 14 behavior remain open. The command adapter retains snapshots for this small proof. [Native input capture](Sources/AppKitProbe/main.swift) · [Storage replay](Sources/PassageProbe/NativeReplay.swift) · [Command replay](Sources/PassageProbe/CommandReplay.swift)

## Offline fork

A separate policy reconciled two edits made against one known base. Both models preserved independent insertions and disjoint sentence edits. Concurrent insertions into the same gap got a stable ID order. Overlapping rewrites and delete-versus-rewrite retained the common passage and both labeled readings for an author decision. A held or missing base returned a waiting result. All seven cases passed in both models under four delivery sequences, including reversed and duplicate delivery. This tests a two-sibling merge policy. Device admission, signatures, a multi-generation merge and recording the author’s resolution belong to a later experiment. [Offline fixtures](Sources/PassageProbe/OfflineProbe.swift)

## Costs on this Mac

Release build, Apple silicon, macOS 27.2.1. Median of five warm measurements after one warm-up. Each batch made 120 small edits at six locations in synthetic ASCII prose or Fountain. Each lookup figure is per unchanged mark. Old marks were captured before all 120 edits and recent ones eight edits before the end. The timed replay reconstructs the model from an in-memory journal and renders the final text.

| Corpus | Model | Edit batch | Batch rendering after every edit | Old / recent lookup | Replay + final render | 16 serialized anchors |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 30 KB prose | Mapped | 0.20 ms | 0.20 ms | 0.19 / 0.03 µs | 0.20 ms | 1,149 B |
| 30 KB prose | Slices | 0.14 ms | 0.77 ms | 5.56 / 1.47 µs | 0.16 ms | 1,581 B |
| 250 KB screenplay | Mapped | 1.45 ms | 1.46 ms | 0.22 / 0.04 µs | 1.42 ms | 1,195 B |
| 250 KB screenplay | Slices | 0.13 ms | 2.22 ms | 5.17 / 1.43 µs | 0.16 ms | 1,627 B |

Slices made applying edits and replaying the 250 KB draft cheaper. Producing a complete display string after every edit favored the mapped implementation, which already owns that string. The shared JSON journal including initial text was 40,359 and 289,106 bytes respectively. The anchor byte counts use the prototype’s JSON representations. Actual signed storage, sustained memory, a heavily fragmented book, queries on many rewritten marks, disk I/O, iCloud, and the full interactive typing path need separate measurements. [Benchmark](Sources/PassageProbe/Benchmark.swift)

## Reproduce

From the repository root, using Swift on macOS with a user session for the private pasteboard:

```sh
cd experiments/passage-identity
swift build -c release
.build/release/PassageProbe
trace_dir=$(mktemp -d)
.build/release/AppKitProbe --trace "$trace_dir/native.json"
.build/release/PassageProbe --native-trace "$trace_dir/native.json"
.build/release/PassageProbe --benchmark
```

The existing Mac gate also passed all 25 tests in `RestorePairsEquivalenceTests` and `EditorIntegrationHarnessTests`. Those verify the shipping baseline. The two executables above exercise the proposed alternatives.

## Following only the marked words

**The sparse tracker recovered the original occurrence.** It keeps a normal draft string and registers a mark’s original UTF-16 offsets only when someone selects a passage. Cutting half of a marked word parks its offsets in memory under a one-use clipboard token. An edit elsewhere can shift the remaining half while those letters are on the clipboard. When the original fragments meet in order, the mark becomes exact again. A second paste of identical letters has fresh identity. The slice model arrives at the same answer by retaining source coordinates throughout the document. [Sparse tracker](Sources/PassageProbe/FragmentDocument.swift) · [Session replay](Sources/PassageProbe/EditorSession.swift)

The Mac test drives a real Maugham text view and editor coordinator backed by a temporary project and its document binding. A passive observer records each native character edit, then reads the bound draft after the command. In the recorded session the writer marks `abcd`, cuts `cd`, types elsewhere, and adds a mark spanning the gap. The first paste moves the original letters to the end. A second paste recreates the spelling `abcd` in its old position. Both models correctly withhold the original word suggestion there. Returning the original `cd` restores eligibility. The mark spanning the gap now needs review because those letters landed inside it. The same session exercises a two-edit undo group. [Editor capture test](../../MaughamTests/Editor/PassageSessionCaptureTests.swift) · [Recorded session](Fixtures/editor-session.json)

The capture contained 25 actions and 13 native storage edits. Both models passed 35 placement checks across nine observation checkpoints, including a mark on a newly inserted letter. Undoing its edit made the mark unavailable and redoing the edit restored it. The fixture supplies command boundaries, private pasteboard tokens, and independent expected placements. The storage events, undo direction, and bound text come from AppKit and Maugham. The replay grants move identity only when one storage edit confirms the command’s range and payload. Separate negative controls cover two identical characters whose deletion yields the same draft, a command with an extra rewrite, and a cut token paired with the wrong clipboard text. The replay retains in-memory undo group snapshots.

### Cost over a longer session

4,096 scenes in a 303,104-byte draft all contain “brass key”. Both models received the same 1,015 edits, including 20 interrupted cuts, moves of whole scenes and parts of words, and replacements with identically spelled letters. A separate list of scene identities supplied the expected locations. At 256 marks the two models passed all 1,984 placement checks across nine draft checkpoints. Eleven marked occurrences with a retyped original letter remained ineligible. [Workload and oracle](Sources/PassageProbe/SessionCost.swift)

| Final marks | Model | Total edit time | Total checkpoint lookup time | Peak process RSS | Final live fragments |
| ---: | --- | ---: | ---: | ---: | ---: |
| 32 | Marked passages only | 41.86 ms | 0.03 ms | 9.75 MiB | 43 |
| 32 | Document slices | 7.65 ms | 12.41 ms | 11.56 MiB | 434 |
| 256 | Marked passages only | 96.35 ms | 0.18 ms | 9.75 MiB | 267 |
| 256 | Document slices | 7.68 ms | 91.94 ms | 11.69 MiB | 434 |

Release-build medians from five separate processes per configuration on this Mac after a warm-up. Edit time covers the model operations. Lookup time covers all checkpoint mark queries. Draft rendering, fixture setup, mark capture, and assertions are outside those timings. Peak RSS includes the runtime, oracle, and temporary renders. The cost trial exercises forward edits and holds no editor undo snapshots. The final count measures live fragments across registered marks in the sparse tracker and live pieces of the entire draft in the slice model. Historical runs, anchors, and temporarily detached pieces are outside those counts.

The sparse prototype updates every registered mark and maintains its own full draft string. That makes edits more expensive in this implementation and checking a mark cheap. The slice prototype defers much of the work until a query, when it walks history and finds the selected source pieces. These measurements describe where each prototype pays its costs. Editor keystroke latency and memory across a real undo history still need measuring.

### Replay the comparison

Run these commands from the repository root.

```sh
swift build --package-path experiments/passage-identity -c release
cd experiments/passage-identity
.build/release/PassageProbe --editor-session Fixtures/editor-session.json
.build/release/PassageProbe --session-cost fragments 256
.build/release/PassageProbe --session-cost slices 256
```

Use 32 as the final argument for the lower mark density. To recapture the editor session, run `./scripts/test.sh only PassageSessionCaptureTests` from the repository root. Export its attachment with `xcrun xcresulttool export attachments --path <result.xcresult> --output-path <empty-directory> --filter 'editor-session*'`. The export manifest identifies the JSON attachment to use as `Fixtures/editor-session.json`.

## Reopening a mark from signed history

The seed project contains a span suggestion on the **second** `a`, proposing `Z`. The writer copies the closed project twice. In one fork the real Mac editor deletes the first letter. In the other it deletes the second. A storage observer checks the selected deletion against AppKit’s committed range. The writer flushes each typing burst and closes each project. A second XCTest process with its own device state opens the copies through the manuscript loader and inspects the annotation. We ran the pair with `aa` and again with `aa.`. [Writer and cold reader](../../MaughamTests/OpLog/PassageSignedReopenTests.swift)

| Original paragraph | What the shipping reader found after either deletion |
| --- | --- |
| `aa` | The surviving `a` received a new paragraph ID. The old paragraph left the live sequence, and its suggestion was archived with no live placement. Its text and the original quotation survived in history. Even deleting the unmarked letter lost the live note. |
| `aa.` | The period supplied enough matching context to keep the paragraph ID. The suggestion stayed open, was flagged stale, and pointed at the surviving `a` in both copies. Invoking the operation used after stale-note confirmation produced `Z.` in both. When the writer had deleted the marked letter, Accept replaced the other one. |

The punctuated forks started with byte-identical sealed history. Their signed typing-burst JSON matched in every field except operation ID and timestamp, including the previous hash, paragraph ID, and before/after text. Every op read by the reopened document was covered by a verified seal. The test invoked the underlying Accept operation in a disposable copy. The Resolve UI asks for confirmation on a stale suggestion. [Confirmation path](../../Maugham/Views/Resolve/ResolveNoteVerbs.swift)

The positive control added one field to a copy of the real burst, the location and length of the deletion in the prior draft’s UTF-16 coordinates. The test writer sealed these bytes and kept them outside the project. The cold reader checked the signer against the project, the seal against the actual bytes, the burst against the operation the app loaded, and the deletion against the before and after text. When the paragraph ID changed, it recovered the prior draft from the verified bootstrap. In **both pairs** this evidence placed the mark at offset zero after deleting the first letter and returned no exact placement after deleting the second. This is a diagnostic of the surviving text. The shipping annotation lifecycle still archives the note in the bare case. [Signed range control](../../MaughamTests/OpLog/PassageRangeControlTests.swift)

Run the two-process test from the repository root with `./experiments/passage-identity/reopen.sh`. For the move-versus-copy control, replay the recorded editor session with `PassageProbe --editor-session Fixtures/editor-session.json` as above. It replays two native pastes a second time with the cut token removed. In both comparisons the ranges, inserted text and final draft are identical. A verified move restores the original mark, while an ordinary copy leaves it missing. This second control uses the recorded editor session and exercises no signed move format.

## An observer in the Mac editor

The observer is compiled into the Mac test target. For an ordinary edit it receives the committed UTF-16 range and replacement length. Its index stores the coordinates of marked fragments and can shift a whole group by adjusting a shared offset. A cut or paste uses the local payload and a one-use token. The index retains a digest and detached coordinates until the first paste. Undo keeps the individual fragment states affected by the edit. The timing fixture uses single-callback edits whose native ranges match their commands. Grouped callbacks, broader ranges, and marked-text composition still need an adapter that can preserve this cost in the live app. [Observer and native input tests](../../MaughamTests/Editor/PassageObserverTests.swift) · [Index](../../MaughamTests/Editor/PassageIndex.swift)

The order in which marks enter the index matters. With 4,096 marks, editing before every mark takes one index-node visit and changes zero individual marks. An edit through one mark in the middle visits 25 nodes when marks were registered in document order. Registering the same marks by alternating between the two ends makes that edit visit 8,191 nodes, even though it still updates just one mark. Loading the whole set in position order brings that count back to 25. A long session adding marks in scattered positions can still lose that advantage. [Registration-order test](../../MaughamTests/Editor/PassageIndexTests.swift)

The table gives median / 95th-percentile milliseconds from `insertText` to completion of the real document binding. Each cell has 52 samples split between insertion and deletion across two blocks. The observer ran in the middle two of four blocks (off, on, on, off). Warmups checked that the observer finished before the binding timestamp. The fixture uses a Debug build on Apple silicon, macOS 27.2.1, with 128 paragraphs and 18,320 UTF-16 units.

| Marks and registration order | Before all marks, off | Before all marks, on | Inside middle word, off | Inside middle word, on |
| --- | ---: | ---: | ---: | ---: |
| 0 | 1.71 / 1.75 | 1.70 / 1.82 | 1.77 / 1.83 | 1.75 / 1.80 |
| 32 in order | 1.67 / 1.70 | 1.67 / 1.74 | 1.75 / 1.79 | 1.75 / 1.77 |
| 256 in order | 1.69 / 1.74 | 1.68 / 1.75 | 1.76 / 1.79 | 1.77 / 1.84 |
| 4,096 in order | 1.68 / 1.74 | 1.67 / 1.69 | 1.74 / 1.76 | 1.75 / 1.80 |
| 4,096 alternating ends | 1.68 / 1.73 | 1.68 / 1.73 | 1.74 / 1.76 | 3.06 / 3.09 |

Every ordinary edit passed zero manuscript bytes into the observer. Clipboard payload verification reads the transferred text. The existing editor still owns its buffer and full-text binding, and tests read the draft and marks outside the clock. The clock excludes physical keyboard delivery, subsequent display work, and persistence. Small differences among the ordered cases varied between runs. The alternating-ends case added about 1.3 ms to the median in both runs.

Run `TEST_RUNNER_MAUGHAM_PERF_FIXTURE=1 ./scripts/test.sh only PassageObserverTests PassageIndexTests` from the repository root. The Xcode result contains `passage-observer-summary.txt` and the individual samples in `passage-observer-samples.csv`.

## Moving a marked word inside one signed typing burst

The suggestion asks the writer to change `key` to `latch` in “Mara keeps the brass key.” Each fork starts from the same sealed project. The writer cuts `key`, inserts `quietly ` into the second paragraph, inserts `key` there, and puts `key` back in the hole in the first. A fresh process opens all three projects, checks the suggestion, and invokes Accept on disposable copies before reading any experimental evidence. [Writer and cold reader](../../MaughamTests/OpLog/PassageBurstReopenTests.swift)

Both paragraph IDs survived in every fork. The four character replacements were identical, down to their order and UTF-16 ranges. The signed typing bursts also agreed in every field except operation ID and timestamp. The first paragraph’s recorded before and after text was identical. **The shipping reader kept the suggestion open and current in all three forks.** Accept changed the first paragraph to “Mara keeps the brass latch.” in each copy.

| How the two occurrences of `key` were inserted | Where the signed replay placed the original | What shipping Accept changed |
| --- | --- | --- |
| Paste the cut in paragraph two, then paste the same board again in paragraph one | Paragraph two, UTF-16 range `64..<67` in the draft | A copy in paragraph one |
| Type `key` in paragraph two, then paste the cut back in paragraph one | Paragraph one, `21..<24` | The original in paragraph one |
| Paste matching text from an independent board in both paragraphs | No surviving occurrence | A copy in paragraph one |

The test exports the native selection to a private pasteboard and calls `deleteBackward` to perform the cut. It supplies a one-use transfer ID on that board. The writer checks each command against the character change reported by AppKit and the text in the document binding. It records the removed and inserted text and the UTF-16 offset in the draft immediately before that change. The experimental record lives outside the project. The author signs it against the preceding log line and the exact stored typing burst. Replay starts with the original signed suggestion, verifies each removal, and checks that the final draft agrees with the ordinary log. The independent capture check matters because two valid command histories can produce the same text. [Signed record and replay](../../MaughamTests/OpLog/PassageBurstEvidence.swift)

Replaying just the ordered character replacements lost the marked word at the cut in all three cases. Order still mattered for ordinary edits. A separate control started with the second `a` marked in `aa.`. Inserting an `a` at offset 0 and deleting one at offset 1 preserved the mark. Reversing those operations deleted it. Both orders then appended `!` and ended in `aa.!`. The reader distinguished the two signed orders and rejected an altered order under the original signature. [Replay controls](../../MaughamTests/OpLog/PassageBurstEvidenceTests.swift)

In this run the shipping burst line was 495 bytes. The experimental JSON record added 557–651 bytes before its separate seal, or 945–1,039 bytes including the seal and line endings. These figures cover four short edits, one existing mark, and one author’s stream. The experiment exercises single-callback edits and a fixture-issued cut ID.

Run `./experiments/passage-identity/reopen.sh` from the repository root to repeat the single-deletion and multi-edit comparisons.

## Cutting and pasting across three launches

Run `./experiments/passage-identity/cross-burst.sh` from the repository root. It opens generated projects in three separate Mac test hosts. The first cuts the marked `key` from Mara’s paragraph and closes. The second pastes into Jon’s paragraph and closes. The third pastes from the original private board back into Mara’s paragraph. Only the named pasteboard and files survive between hosts. The board carries the word and the opaque cut ID. The suggestion, its quotation, and the history linking it to the first paste come from disk. [Three-launch fixture](../../MaughamTests/OpLog/PassageCrossBurstReopenTests.swift)

Each design writes one signed companion per typing burst, outside the project. The full record carries each ordered edit, including its text. The compact record carries the current fragments of the marked word when their state changes. While a cut is outstanding, it also carries the ID, payload length, digest, and fragment positions inside the cut. Each design continues after reopening from its own prior records. The reader enumerates bursts in the shipping log and checks the signer, the burst, and the preceding companion for each. This costs bytes even in a burst with no mark changes. [Record formats and replay](../../MaughamTests/OpLog/PassageCrossBurstEvidence.swift)

Today an existing suggestion records its original paragraph. To exercise the proposed one-click behavior, the test creates a disposable suggestion at the verified target and invokes the app’s actual Accept operation. It checks the resulting manuscript against the writer’s commands. It also checks that a changed, missing, or unverified target adds zero operations. Integrating the recovered placement with the original suggestion’s status, undo and revert would be separate product work. [Accept adapter](../../MaughamTests/OpLog/PassagePrototypeAccept.swift)

| Writer’s actions after the cut | Result for both designs | Full signed bytes | Compact signed bytes | Full / compact recovery (ms) |
| --- | --- | ---: | ---: | ---: |
| Paste into Jon’s paragraph, then paste again into Mara’s | Accept changed Jon’s `key` to `latch` at draft range `56..<59`. Mara’s copy remained `key`. | 2,435 | 2,406 | 4.225 / 4.261 |
| Paste identical text from an unrelated board into Jon’s paragraph, then paste the original board into Mara’s | Original gone under the one-use policy. Accept wrote nothing. | 2,389 | 2,311 | 4.014 / 4.009 |
| Paste into Jon’s paragraph and rewrite `key` as `map`, then paste a fresh copy of `key` into Mara’s | Jon’s changed word required review. Accept wrote nothing. | 2,505 | 2,383 | 4.072 / 3.994 |
| Repeat the first case with 32 extra insertion/deletion pairs after Jon’s word in the middle burst | Accept again changed only Jon’s word. | 7,941 | 2,403 | 4.156 / 4.035 |

In each fork the middle host first recovered the cut as pending. The final host recovered its placement again *before* the repeated paste. The fixture’s first paste consumes the pending transfer, including when it comes from a different clipboard. On each successful Accept a separately enrolled reader reopened the disposable project and found the edited text and accepted test suggestion. For either design, omitting the first, middle, or final companion produced **placement unknown** and zero writes. A separate control checks that an unrelated burst with no mark changes still needs its signed coverage record. [Coverage controls](../../MaughamTests/OpLog/PassageCrossBurstEvidenceTests.swift)

These are total companion bytes across three bursts, including seals, for one existing mark and one author. Signature encoding varies by a few bytes. In the load comparison both forks ended with identical text, and the compact records contained none of the extra prose. Each time is the median of five warm reads in a Debug Mac test host, including reading and verifying the shipping stream, deriving its drafts, and recovering the mark. App launch, opening the editor, and Accept are outside that clock. Both modes use the same fragment-tracking rules. The native commands and the resulting reopened manuscript supply the independent check. This trial measures growth within a burst. A long history with many bursts or many marks needs its own measurement.

## A move and an offline rewrite on two devices

Run `./experiments/passage-identity/two-device.sh` from the repository root. This trial starts both offline editors from the same sealed suggestion on Mara’s `key`. One cuts the word, pastes it into Jon’s paragraph, and pastes a copy back into Mara’s. The other rewrites Mara’s original word to `map`. A control edits a third paragraph before Jon’s, shifting the draft offset of his word. The test captures AppKit’s committed character changes and closes the resulting projects. A separate test host loads the signed streams through the ordinary manuscript loader. [Writer and reader](../../MaughamTests/OpLog/PassageForkReopenTests.swift)

Each device signs its experimental record against its own burst and the exact sealed seed it edited. The checks use the enrolled device identities. To decide placement, the reader verifies that the operations applied by the manuscript loader are precisely the shared opening, suggestion, and both signed bursts. It finds the mark in each branch, compares the paragraph IDs and positions within those paragraphs, then checks the proposed range against the merged draft. A later paragraph can shift in the draft when an unrelated earlier paragraph grows. [Branch evidence](../../MaughamTests/OpLog/PassageForkEvidence.swift) · [Placement rule](../../MaughamTests/OpLog/PassageForkPlacement.swift)

Both enrolled readers received the same saved streams in both orders for each of the three histories below. The first stream was loaded on its own, the second arrived while the document was open, and the project was then closed and reopened. All **24 decisions** agreed with the expected target or conflict across both readers, both delivery orders, and the full and compact record formats.

| Offline edits in operation-ID order | Merged text before Accept | Shipping Accept on the original suggestion | Prototype with either record |
| --- | --- | --- | --- |
| Move first, rewrite second | Mara has `map`, Jon has `key` | Flagged stale. After confirmation, replaced the `ke` in `keeps` with `latch`. | Conflict. No edit. |
| Rewrite first, move second | Mara and Jon both have `key` | Marked current. Changed Mara’s copy to `latch`. | Conflict. No edit. |
| Move and an unrelated edit to the middle paragraph | Both have `key`, and the middle paragraph grew | Marked current. Changed Mara’s copy to `latch`. | Changed only Jon’s original to `latch`. The target shifted from `84..<87` to `97..<100` in UTF-16. |

The shipping comparison invokes the operation behind Accept on a disposable copy. The Resolve UI asks for confirmation on a stale suggestion. **The fuzzy replacement also reproduced on one device without any merge.** Starting with the suggestion to change `key` to `latch`, the same author edited “Mara keeps the brass key.” to “Mara keeps the brass map.” The resolver selected `ke` inside `keeps`. Accept produced “Mara latcheps the brass map.” [Span resolution](../../Packages/MaughamCore/Sources/MaughamCore/SpanAnchorResolver.swift) · [Suggestion splice](../../Packages/MaughamCore/Sources/MaughamCore/SuggestionSplice.swift) · [Confirmation path](../../Maugham/Views/Resolve/ResolveNoteVerbs.swift)

With either device’s record withheld, all 48 attempts returned unknown placement and left the text and operation log alone. A placement proved against both bursts also refused a project containing only one, including the arrival order in which the newest operation ID was already present. Successful prototype edits survived reopening by a separately enrolled reader. [Revision-bound Accept](../../MaughamTests/OpLog/PassageForkAccept.swift) · [Reader controls](../../MaughamTests/OpLog/PassageForkPlacementTests.swift)

This is one mark, one common seed, and one burst from each of two enrolled software identities on a single Mac. The test transfers real signed streams into isolated project copies. The shipping loader decides the merged manuscript. Experimental evidence governs suggestion placement only. Its conservative rule sends competing writes to the source or destination paragraph for review, even when a closer comparison might establish that the edits commute. As in the three-launch test, the positive path exercises shipping Accept through a newly anchored test suggestion. The original note’s disposition, undo, and a writer’s durable resolution of a conflict remain product work.

## Decision before product work

Keep the reopen comparisons as acceptance tests for any storage design, including immutable slices. A suggestion needs to distinguish the original, a copy, and a passage that is gone. Paragraph identity and even byte-identical paragraph text can survive all three histories. A separate product decision remains about how to show a surviving span when its paragraph ID disappears.

Prioritize the shipping Accept bug. For a span suggestion whose quoted wording has changed, require the writer to select the intended text before replacement. The single-device `key`/`keeps` case is a regression fixture for that rule. An identical copy still satisfies a wording check, so continue testing the compact signed record as the basis for occurrence identity. The next integration trial should let the writer resolve a move-versus-rewrite conflict on the original suggestion, reopen the resolution on both devices, and verify Revert restores precisely the accepted occurrence.
