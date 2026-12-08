# Following one occurrence through edits

Executable experiment for [Maugham #169](https://github.com/dtrouton/Maugham/issues/169), run December 8, 2026. It compares three ways of keeping an annotation attached to the passage its reader saw. The standalone Swift package replays synthetic drafts, including a session captured by the Mac app’s editor integration test.

**Finding.** A note can recover its original words after they move apart and reunite by keeping fragment history only for the marked passage. Whole-document slices also recover the occurrence. A single contiguous range loses it. Both fragment models need credible evidence of which edit occurred, especially when a copy spells the same words as the original. The marks-only approach is worth trying alongside the existing editor and op log. [Editor session and cost comparison](#following-only-the-marked-words)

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

## Decision before product work

Prototype the marks-only observer against longer editing sessions before changing manuscript storage. It passed the occurrence test that motivated whole-document slices, including an interrupted move, a convincing copy, and a mark created while the letters were on the clipboard. The next design question is whether the sparse tracker can consume just the edited text and nearby mark fragments from the editor, avoid maintaining a second complete string, and recover its marks when the piece is reopened. Durable IDs, signed history and restore, edits across devices, and marks created while navigating older undo states still need explicit tests.
