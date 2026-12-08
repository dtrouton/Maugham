# Following one occurrence through edits

Executable experiment for [Maugham #169](https://github.com/dtrouton/Maugham/issues/169), run December 8, 2026. It compares two ways of keeping an annotation attached to the passage its reader saw. The standalone Swift package uses synthetic text and has no dependency on either shipping app.

**Finding.** Both models solved the wrong-occurrence examples when given the committed edit and the writer’s move or undo command. Immutable slices additionally recognized an original passage after an intervening edit temporarily broke it apart. The single-range model was cheaper to query. The first production investment I would make is recording the editor commands and committed ranges. That work pays off with either representation. The results support retaining source fragments for marks that need an exact-word check. Replacing the entire manuscript store would require more evidence.

## What was compared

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

This exercises real AppKit editing APIs and undo registration on macOS 27.2.1. The fixture supplies the command identities and group boundaries. It uses a private selection export followed by deletion, private selection import, and programmatic input-method calls. Keyboard routing, a physical input method, an intervening edit between cut and paste, a mark created while the passage is cut, cross-piece transfers, and macOS 14 behavior remain open. The command adapter retains snapshots for this small proof. [Native input capture](Sources/AppKitProbe/main.swift) · [Storage replay](Sources/PassageProbe/NativeReplay.swift) · [Command replay](Sources/PassageProbe/CommandReplay.swift)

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

## Decision before product work

The useful next comparison is **single ranges plus fragment history for annotated passages** versus a slice-backed document. Feed both longer sessions with many notes, interrupted moves, real undo groups, and checkpoints. Observe the editor’s events alongside its existing binding and verify text and mark placement before letting a new model supply the draft. A persisted change also needs durable run IDs across devices and replay through the project’s existing trust, schema and restore rules. The synthetic journal uses integer revision IDs inside one fixture and exercises neither a migration nor signed history.
