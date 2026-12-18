# Choosing paragraph ids from the edit itself: is what AppKit reports good enough?

Spike on `spike/edit-range-ids`, cut from `main` 8ea57f3e, run 2026-12-11 on macOS 27.2.1 / Xcode 27.2, Debug build. Nothing here ships. **No production code was changed**: the capture is a forwarding delegate placed in front of the real `EditorCoordinator` by the test, plus a storage-notification observer and a wrapped binding setter, all in the test target.

**Short answer.** Yes. In every captured edit the editor's delegate (`shouldChangeTextIn`) saw the exact committed range and replacement, and composing them reproduced the text handed to `setFullText`: 206 of 206 ordinary deliveries. The one miss was a planted stale-baseline control, which the consistency check caught. Ids chosen from that range were right in every typing, Return, join, selection, Replace One, composition, smart-typography, command-edit, Tab-cycle and native undo/redo case the matcher gets wrong. Three acts need a fact the range alone does not carry:
- **a move**: a cut token, or a drag's source;
- **an emptied line retyped**: the id held while the line is empty;
- **text typed at a paragraph's start and then split off**: which characters this burst typed.

Replace All needs the delegate to answer AppKit's multi-range question. Everything that changes the text from outside the editor needs its own door or the fallback.

## What was built

| File | What |
|---|---|
| `MaughamTests/Editor/EditRangeIds/EditCaptureRig.swift` | Mounts the real `EditorSurface` (the app's `MaughamTextView` + `EditorCoordinator`) in a `TestWindow` over a real `Document` (`Document.load`), with the production binding shape `set: { doc.setFullText($0) }`. For each `setFullText` it records every delegate proposal (range, replacement, the coordinator's verdict, nesting, `isUndoing`/`isRedoing`, undo grouping level, `hasMarkedText`), every `NSTextStorage` character edit (`editedRange`, `changeInLength`, mask, re-checked against the text before it), the text handed over, and `Document.sequence` after it (the shipping matcher's answer). `EditCaptureProxy` forwards every delegate call. `MultiRangeCaptureProxy` additionally answers `shouldChangeTextInRanges`; only scenario h1m uses it. Pastes use a private pasteboard (tripwire 60). |
| `…/EditRangeIdPrototype.swift` | The pure prototype (below), with `ParagraphSpans`, a UTF-16-ranged copy of `ParagraphParser`'s split. Every scenario run checks it against `ParagraphParser.parse` and falls back on disagreement. |
| `…/EditRangeIdScenarioTests.swift` | 45 captured scenarios plus one matcher-only trial (c9): real gestures in, results out to `results/<name>.json`. The right answers were written into each test before it ran. The tests assert only that the capture ran, never that the prototype is right. |
| `…/EditRangeIdTypingCostTests.swift` | Edit-to-binding latency on a 300 KB screenplay. |
| `results/` | One JSON file per scenario: per delivery, what the delegate and the storage reported, and the shipping and prototype ids. Also `c9-shipping-join-survivor.txt` and `typing-cost.txt` with its samples. |

Run: `./scripts/test.sh only EditRangeIdScenarioTests EditRangeIdTypingCostTests`. All green; the last full run of each was observed.

### The paragraph rule the ids hang on

A stored paragraph is a **blank-line block** (`ParagraphParser.parse`, both formats). A Fountain whitespace-only "held blank" stays inside its block, and nothing else differs. Return inserts one `\n`. So **one Return inside a paragraph is a line break, not a split**. A split takes a second Return. Fountain is the exception where a cue is followed by dialogue on the next line: the cue's existing `\n` plus one Return is already a split. Backspace at a paragraph's start removes one `\n` of the separator, which already **joins** the two as a line-broken paragraph.

### The prototype rule (`assignIds`)

Input: the paragraphs before the edit with their ids and ranges, the ordered committed proposals since the last `setFullText`, the handed text, and the act's tags (undo/redo from the undo manager, plus a fixture-supplied cut/paste token).

0. **Consistency.** Apply the proposals in order to the previous text. If the result is not exactly the handed text, return **fallback**, and the existing `restorePairs` runs on the prototype's own chain.
1. **Position.** Only a window of paragraphs around the edit is re-split: one paragraph before the first it reaches and one after the last. Every paragraph whose range and text are unchanged (shifted by the length change after the edit) keeps its id. No words are compared outside the window, and inside it only identical-at-the-same-place paragraphs count as untouched.
2. **Touched.** The first touched paragraph after the edit keeps the first touched paragraph's id. Every other touched paragraph after the edit is new. Every other touched paragraph before it is absorbed (a join) or removed. **Stated convention: the leading half of a split keeps the id, and the upper paragraph of a join survives.** Why: it is the paragraph the caret started in, it needs no word comparison, and it matches how a writer reads "I pressed Return in this paragraph". The convention is wrong when the writer typed new words at a paragraph's start and then split them off (b4).
3. **Undo/redo** (the delegate's proposal carries `isUndoing`/`isRedoing`). Native undo is last-in-first-out, so the text an undo produces is a text an earlier delivery produced. Its ids come back. Failing that, it looks for the exact inverse of a recorded edit and restores the ids that edit touched.
4. **Paste with an unconsumed cut token.** A pasted paragraph whose text is a paragraph the cut wholly removed takes that id back. The token is used once, so a second paste is a copy.
5. Mint whatever remains. No id appears twice.

## Verdicts

Labels: `1…n` are the paragraphs' original positions; `new` is a fresh id. "Observed" means a real gesture in the mounted editor; "read" means read from the code.

| # | Scenario | What AppKit reported (plain words) | Shipping | Prototype | Right | Verdict | |
|---|---|---|---|---|---|---|---|
| a1 | Six `CUT TO:`, Backspace ×7 on the 4th, type `FADE OUT:` (md and Fountain) | One exact 1-char proposal per key. The 7th Backspace empties the line, so it stops being a paragraph | 1,2,3,new,4,5 (wrong from the **first** Backspace) | 1,2,3,new,5,6 | 1–6 | **NEEDS EXTRA FACT**: keep an emptied paragraph's id at the caret until the writer types there or leaves | observed |
| a2 | Same, select the 4th and type over it (md and Fountain) | One proposal replacing the 7 chars with `F`, then 1-char inserts | 1,2,3,new,4,5 | 1–6 | 1–6 | **EXACT** | observed |
| b0 | One Return mid-paragraph | One `\n` proposal; a line break, no split | 1–5 | 1–5 | 1–5 | **EXACT** | observed |
| b1 | Return ×2 mid-paragraph | Two `\n` proposals; the second splits | 1,2,new,3,4,5 | same | same | **EXACT WITH A STATED CONVENTION** (leading half keeps) | observed |
| b1f | Fountain: Return after a `MARA` cue | One `\n` splits cue from dialogue | 1,2,new,3,… (gave the id to the dialogue) | 1,2,3,new,… | 1,2,3,new,… | **EXACT WITH A STATED CONVENTION** | observed |
| b2 | Return ×2 at a paragraph's start | Two `\n` proposals before it | 1–5 | 1–5 | 1–5 | **EXACT** | observed |
| b3 | Return ×2 at a paragraph's end, type new words | `\n`, `\n`, then 1-char inserts | 1,2,new,3,4,5 | same | same | **EXACT** | observed |
| b4 | Type `Inserted.` at a paragraph's start, then Return ×2 | 1-char inserts, then `\n` ×2 | 1,2,3,new,4,5 | 1,2,3,new,4,5 | 1,2,new,3,4,5 | **NEEDS EXTRA FACT**: which characters this typing burst added (the coordinator already snapshots `burstBaselineText`) | observed |
| b5 | Fountain held blank inside dialogue | 1-char proposals; no split | 1–6 | 1–6 | 1–6 | **EXACT** | observed |
| c1 / c1b / c2 | Backspace at a paragraph's start (once, twice); forward delete at a paragraph's end | One 1-char deletion of a separator `\n` each | **flips between runs** (2 kept in some, 3 in others) | 1,2,4,5 | 1,2,4,5 | **EXACT WITH A STATED CONVENTION** (upper survives, lower absorbed) | observed |
| c9 | The matcher alone on c1's join, 200 fresh id sets | — | upper kept 90 / 104, lower kept 110 / 96 (two runs) | — | — | The shipping join survivor is a coin flip | observed |
| d1 | Select across three paragraphs, type one char | One proposal replacing the whole selection | 1,2,5 | 1,2,5 | 1,2,5 | **EXACT** | observed |
| d2 | Select across two, Backspace | One deletion proposal | 1,new,4,5 | 1,2,4,5 | 1,2,4,5 | **EXACT** | observed |
| e1 | Cut paragraph 2, paste before 5, with a one-use token | Cut = one deletion; paste = one insertion (two deliveries) | 1,3,4,new,5 | 1,3,4,2,5 | 1,3,4,2,5 | **NEEDS EXTRA FACT**: the cut token. Production writes none today | observed |
| e1n | Same, no token | Same | 1,3,4,new,5 | 1,3,4,new,5 | 1,3,4,2,5 | **MUST FALL BACK** without the token (and the fallback is wrong too) | observed |
| e2 / e3 | Cut, type elsewhere, paste; paste the same board twice | As e1 | new for the move | right (the second paste is a copy) | | **NEEDS EXTRA FACT** (token); exact with it | observed |
| e4 | Copy a paragraph, paste it above the original | One insertion before the original | 1,2,3,new,4,5 (the **copy** got the original's id) | 1,2,new,3,4,5 | 1,2,new,3,4,5 | **EXACT**, no token needed | observed |
| f1–f2b | Delete a paragraph, ⌘Z, ⇧⌘Z, ⌘Z | Each undo/redo is one ordinary proposal through the delegate with `isUndoing` / `isRedoing` set, the exact inverse range | ⌘Z mints **new** | 1–5 / 1,2,4,5 | same | **EXACT** (undo returns the state's ids) | observed |
| f3 / f4 | ⌘Z after a split; after a join | Same shape | 1,new,3… / 1,(2 or 3),new… (varies by run) | 1–5 | 1–5 | **EXACT** | observed |
| f5 | Typing in two paragraphs, delete one, ⌘Z ×9 | One proposal per undo step | 1,new,3,4,5 | 1–5 | 1–5 | **EXACT** | observed |
| f6 | A 17-edit typing run (incl. a split) as one undo group, ⌘Z once | **One** proposal removing the whole 16-char run | 1–5 | 1–5 | 1–5 | **EXACT** | observed |
| g1 | Drag-move paragraph 2 to before 5 | Drop = one insertion proposal. **The source was not deleted**: no real drag session exists in a test, so AppKit's source-side deletion never ran | 1,2,3,4,new,5 | same | 1,3,4,2,5 | **NOT ESTABLISHED**: a drag-move is at least two edits (drop insert, then source delete at drag end); it needs the drag's source range, like a cut token | partly observed |
| g2 | Drag-copy (copy mask only) | One insertion proposal | 1,2,3,4,new,5 | same | same | **EXACT** | observed |
| h1 | Replace All `The`→`A` in three paragraphs (the `NSTextFinderClient` calls) | The coordinator gets **one** proposal covering from the first match to the last, with the composed text | 1–4 | 1,new,new,new | 1–4 | **NEEDS EXTRA FACT**: the separate ranges | observed |
| h1m | Same, delegate implements `shouldChangeTextInRanges` | Three separate ranges (one storage edit) | 1–4 | 1–4 | 1–4 | **EXACT** | observed |
| h2 | Replace one | One proposal | 1–4 | 1–4 | 1–4 | **EXACT** | observed |
| h3 | Project Find ▸ Replace / Replace All (⌘⌥F) | Never reaches the editor: `ProjectStore.applyReplacement` calls `doc.setFullText(newText)` directly | — | — | — | **MUST FALL BACK** (or a door of its own; it knows its match ranges) | read |
| i1 | Dead key ´ then e inside a paragraph | `´` (marked) and its replacement `é` are two proposals; **no `setFullText` until the commit**, then one delivery carrying both | 1–5 | 1–5 | 1–5 | **EXACT** (compose the list) | observed |
| i2 | Same, on an empty line between paragraphs | As i1; the new paragraph appears at the commit | 1,2,new,3,4,5 | same | same | **EXACT** | observed |
| i3 | Composition cancelled, then type `x` | The mark and its removal reach the delegate and storage, but no `setFullText`; they ride into the next keystroke's delivery (3 proposals), which still reproduces | 1–5 | 1–5 | 1–5 | **EXACT** (the capture must carry undelivered proposals forward) | observed |
| i4 | RULING-18: `"` before and after `Go.` (the editor's smart quotes) | The straight `"` proposal is **refused**; a nested proposal inserts `“` / `”` | 1,2,3 | 1,2,3 | 1,2,3 | **EXACT** (use committed proposals only) | observed |
| i5 | `"Go..." --` typed as a new paragraph | Refused outer, nested committed, for each substitution | 1,2,new,3,4,5 | same | same | **EXACT** | observed |
| i6 | OS autocorrect `teh`→`the` | `handleTextCheckingResults` with a correction result changed nothing in the test host | — | — | — | **NOT ESTABLISHED** (the app leaves OS spelling correction to the user's default) | not driven |
| j1 / j1b | `applyCommandEdit` (completion accept, Insert ▸, table tidy): mid-paragraph; a figure line as its own paragraph | One ordinary proposal | 1–5 / 1,2,new,… | same | same | **EXACT** | observed |
| j2 | Fountain Tab-cycle rewrites a line (`@` force) | One proposal replacing the line | 1–6 | 1–6 | 1–6 | **EXACT** | observed |
| j3 | `applyExternalText` (a merge, accept/revert, checkbox toggle, restore) | One storage edit, **no proposal, no `setFullText`** | — | — | — | Not the editor's to choose: the document already chose the ids. **But** the capture's baseline goes stale | observed |
| j3b | `applyExternalText`, then type `x` | — | 1–5 | fallback → 1–5 | 1–5 | The consistency check caught the stale baseline (**MUST FALL BACK** unless re-seeded from `Document.sequence` after every external apply) | observed |
| k1 | 15 keystrokes with no run-loop turn | 15 deliveries, one proposal each | 1–5 | 1–5 | 1–5 | **EXACT**. There is no coalescing between the editor and `setFullText` (coalescing is later, in the burst scheduler) | observed |

## AppKit quirks met, and how the prototype handled them

1. **Fountain storage edits are one character too broad.** In 27 of 209 storage edits, all Fountain typing, `editedRange` included the following newline (`edited(28,2) Δ1`), though the delegate's range was exact. All of them still reproduce. The prototype uses the delegate's proposal, never `editedRange`. This is the same quirk the earlier spike met.
2. **Refused proposals with a nested replacement.** Smart typography refuses the typed character and calls `insertText`, which makes a nested proposal (6 of 218 proposals refused, each replaced by one nested committed proposal). Only proposals the coordinator returned `true` for count.
3. **Marked text never reaches `setFullText`** until the composition commits. A cancelled composition leaves net-zero proposals that ride into the next delivery. The capture keeps an ordered list per delivery and composes it.
4. **A multi-range change is collapsed** into one covering proposal, because the coordinator implements only the single-range delegate method. Implementing `textView(_:shouldChangeTextInRanges:replacementStrings:)` gives each range (h1m).
5. **Undo and redo come through the delegate** like any edit, with the undo manager's `isUndoing`/`isRedoing` set during the proposal. A coalesced typing run undoes as one proposal (f6).
6. **The drop of a drag is one insertion.** The source's deletion is AppKit's drag-source work at drag end and could not be produced without a real drag session.
7. In the test host each gesture is wrapped in its own undo group, since there is no event loop. In this harness each keystroke therefore undoes alone (f5), while the app's event loop coalesces typing (emulated in f6). The rule worked under both.

## Text changes that never pass the editor's delegate

These need another door, or the fallback:
- **`applyExternalText`** (observed, j3): merges and every Document-made change the editor is shown (suggestion accept/revert, the checkbox toggle via `setParagraph`, Restore, rewind). The ids are the document's, so nothing needs choosing. The capture must re-seed its baseline after each one, or the next keystroke falls back (j3b).
- **Direct `Document.setFullText` callers with no range** (read):
  - project Replace and Replace All, `ProjectStore+Search.swift:1381`;
  - the multi-document figure relabel and its unwrite, `:1081`, `:1101`;
  - the wiki-link rename rewrite, `ProjectStore+Structure.swift:699`, `:774`;
  - statement transforms, `ProjectStore+Statements.swift:751`;
  - the statement editor's recompose, `StatementEditorHost.swift:189`, `:242` (a second editor whose text is spliced into a larger document, so its ranges would need offsetting);
  - the dev-only MCP test edit tool.

  Each knows its own ranges and could hand them over. Until then, they fall back.
- **OS automatic spelling correction**: not established (i6).
- **Drag-move's source deletion**: not observed (g1).

## Consistency-check hit rate

Applying the delegate's committed range and replacement to the previous text reproduced the handed text exactly in **206 of 206** ordinary deliveries, across 45 captured scenarios and 218 proposals. The one miss of 207 is j3b, the deliberate stale baseline, which the check caught. The storage callbacks also reproduced 206 of 206, including the too-broad Fountain edits.

## Typing cost

Debug build, Apple silicon, 300,097-byte Fountain screenplay (7,780 paragraphs). The clock runs from the `insertText`/`deleteBackward` call to the end of the binding setter (`setFullText` returned). There were 52 samples per mode, insertions and deletions alternated, in blocks off, capture, prototype, prototype, capture, off (`results/typing-cost.txt`).

| Mode | Median | p95 |
|---|---:|---:|
| Off | 47.1 ms | 58.3 ms |
| Capture on (proxy + storage observer, no snapshots) | 45.7 ms | 57.4 ms |
| Capture + prototype assigning ids | 54.3 ms | 63.9 ms |

Capturing costs nothing measurable. The prototype's own `apply` took a median of 8.3 ms. It is written naively: two whole-text copies and a whole-text comparison per keystroke, and whole id-array copies. The shipping `restorePairs`, which a range-chosen id would skip, took 6.2 ms on the same document, outside the clock, warm cache. Treat 8.3 ms as an upper bound for this prototype rather than a cost of the design. The 47 ms baseline is itself large: Debug, and dominated by work this spike did not touch.

## Recommendation

**It is sound enough to design around.** The delegate's committed proposals are exact and complete for everything the writer does in the editor. The consistency check is cheap, and it caught the one case where they were not.

**Safe on day one** (range alone, or the range plus the undo flag):
- typing and deleting inside a paragraph;
- select-and-type;
- Return at a start or end;
- split and join, under the stated convention;
- selections across paragraphs;
- paste of a copy;
- Replace One;
- composition (compose the list);
- smart typography (committed proposals only);
- `applyCommandEdit`;
- Tab-cycle;
- native ⌘Z and ⇧⌘Z. Undo is the biggest gain over today: every structural undo currently mints a fresh id and archives the paragraph's notes.

**Needs one more fact, which the editor can supply:**
- **cut → paste moves**: a one-use cut token on the pasteboard;
- **drag-moves**: the drag's source range, tied to the drop;
- **Replace All**: answer `shouldChangeTextInRanges`;
- **a line emptied and retyped** (a1): hold the emptied paragraph's id at the caret;
- **words typed at a paragraph's start and then split off** (b4): the burst baseline.

Without these, those acts get a fresh id, which is wrong but honest. That is better than today's look-alike swaps.

**Needs the fallback** (until each gets its own door):
- project Replace and Replace All;
- the wiki-link rewrite;
- figure relabel;
- statement transforms;
- the statement editor's recompose;
- any delivery that fails the consistency check.

The fallback could tell the writer when it ran: the fallback is only ever reached through a named reason, so a design can raise a quiet note when the matcher actually moved an id among look-alikes.

**Not established:**
- whether a real drag-move reaches `setFullText` as one delivery or two, and in which order;
- OS autocorrect's path;
- a physical keyboard and input method rather than the methods the input system calls (`insertText`, `doCommand(by:)`, `setMarkedText`);
- the app's event-loop undo grouping, beyond the emulation in f6;
- a Release-build cost;
- behaviour after `applyExternalText` with `preserveUndoStack: true`, where a later ⌘Z returns to a text no delivery ever produced. The prototype would then use the inverse-edit record, or fall back. This was not run.

**Also found:** the shipping matcher picks a join's survivor by a coin flip (c9: 90/110 and 104/96 of 200 fresh id sets). It is also wrong on the first Backspace in a run of look-alike lines (a1), and it gives a pasted copy the original's identity (e4, as ruled 12-08).
