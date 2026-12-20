# Handwritten pages, plan 1: the set — Implementation Plan

> **For agentic workers:** implement task-by-task, one commit per task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** A sitting's pages are one thing from the phone's camera to a notebook in research. No reader yet (plan 2) and no desk (plan 3): after this plan the existing conversation (`transcribing-notebooks`) works on a notebook.

**Spec:** `docs/superpowers/specs/2026-12-20-handwritten-pages-design.md`. Read "What the writer sees" (phone, inbox, research) and "How it is built" (the wire, the notebook) before any code.

**Rulings and claims that bind:** RULING-7 (every fallible write before the throwing flip, retirement after: M8-IN-001/002), RULING-8 (a retried promote converges: M8-IN-003/004), RULING-53 (no new enum value on the inbox wire), RULING-65 (research this Mac may not change is refused before anything exists), M8-IN-007 (asset before row), tripwires 17, 19, 24, 58. Read `register/reconciliation/Inbox.claims.json` and `.filings.json` first.

## Decisions

- **D1. A set is N image entries, not one entry.** `InboxEntry` gains three optional fields, `batchId: String?` (`batch_id`, a ULID), `pageIndex: Int?` (`page_index`, 0-based), `pageCount: Int?` (`page_count`). No new `Kind`, `Status` or `TranscriptionState`. An older Mac sees N photographs and loses nothing.
- **D2. Grouping is one pure Core function.** `InboxPageSet` (MaughamCore/Inbox): given entries, it answers the rows to draw, each either a single entry or a set with its pages in `pageIndex` order, `expected` (`pageCount`), and the missing indices. A set is **complete** when every index `0..<pageCount` has a `.new` entry; whether each page's *file* has arrived is the Mac's second question (the asset exists on disk), asked by `InboxStore`. Entries with a `batchId` but a nil or out-of-range `pageIndex` are drawn as singles. Duplicated indices: the newest `writtenAt` wins, the other is a single.
- **D3. The phone writes every asset, then every row, then one seal.** If a row append fails mid-set the rows already written stay (the Mac says "3 of 6 arrived"); the sheet reports the failure and does not claim success.
- **D4. A notebook is a research group with `ResearchRole.notebook`** (raw `"notebook"`). No manifest schema bump: `ResearchRole.unknown(raw)` round-trips losslessly on an older build (see the type's doc), and the inbox is outside the manifest's gate. Verify by test, not by this sentence (Task 2).
- **D5. Filing a set** (`InboxStore.fileAsNotebook`): refusal check, then the group, then each page copied into it titled `Page N`, then every page's throwing flip, then the originals retired. A retry converges: a page whose bytes are already in the group is not copied again, and a group already made for this `batchId` is reused. The `batchId` is remembered on the group only through the convergence check; do not add a manifest field for it. If the implementer finds convergence needs a recorded id, stop and report: that is a schema question.
- **D6. Notebook titles.** `Notebook, 20 December 2026` from the first page's `createdAt`, in the writer's locale's long date; a second the same day is de-duplicated by the store as any group is.
- **D7. "Keep as photographs"** promotes every page with today's `promoteToResearch`, into a plain group with the same title rule, pages titled `Page N`. It shares the copying half of D5; the only difference is the role.
- **D8. Make Notebook** on research: a multi-selection of image items that share a parent becomes a new notebook group at that parent holding them in binder order; a group whose children are all images gains the role in place. Anything else is not offered. Pages are retitled `Page N` only when their title is still the file's stem (never rename a page the writer named).
- **D9. A single photo row gains nothing in this plan.** Its Transcribe… arrives with the reader (plan 2).

## Global Constraints

- Branch `claude/handwritten-pages`, working directory `/Users/denver/src/Maugham`. Commit per task. Never push, merge or tag.
- Before editing a path, read its area guide (CLAUDE.md "Per-area pointers").
- Failing test first; see it fail for the stated reason; then fix. **Every negative assertion gets the disable experiment:** remove the guard, watch the test fail, restore it, quote the output in your report.
- **Gates run in the FOREGROUND as ONE command with a 600000 ms timeout, and you wait.** `./scripts/test.sh only <Class> …` while iterating; `./scripts/test.sh` before you report. Never a bare `swift test` or `xcodebuild`, never `run_in_background`, never end your turn with a gate running.
- `./gen.sh` after adding any source or test file. A `Packages/MaughamCore` change also needs `./scripts/test.sh core`; a Core or phone-visible change also needs `./scripts/test.sh phone`.
- `AREA.md` and CLAUDE.md have word ceilings (`DocBudgetTests`): an edit must not raise the count.
- No test presses a mounted control and waits (tripwire 33). Drive the model or the store and await the task the call returns.
- A census you trip is edited with its reason, never loosened.
- Signatures below were read on 7ff80aecf. Find code by symbol; if a signature differs, the code wins and you say so in your report.

## Verified seams

- `InboxEntry` — `Packages/MaughamCore/Sources/MaughamCore/Inbox/InboxEntry.swift`. Memberwise init with defaults after `kind`; hand-written `CodingKeys` (snake_case).
- `InboxConvention.assetURL(kind:filename:inboxDir:) -> URL?` — the one (kind, filename) → URL mapping (tripwire 58).
- Phone: `InboxCaptureWriter.buildEntry(kind:sourceFilename:inlineText:transcript:transcriptionState:title:)`, `writeImage(_:ext:title:) async throws -> InboxEntry`, private `appendManifest(_:)` → `@MainActor static appendChained(_:to:identity:projectRoot:)` (one row, one seal).
- Phone UI: `CaptureView.actionButton(_:title:systemImage:)` and its `CaptureKind` sheet switch; `PhotoCaptureSheet(writer:onCommit:)`.
- Mac: `InboxStore.promoteToResearch(_:projectStore:scope:by:) async throws -> ResearchItem`; `updateStatusThrowing(id:to:resolvedAt:)`; private `trashPromotedAsset(_:entry:projectStore:)`; `assetURL(for:)`; `thumbnailSource(for:inboxDir:)`.
- Mac UI: `InboxPane.row(_:)` and its context menu; `promote(_:scope:)`; `promotePicking` (the Promote to Research for… sheet).
- Research: `ProjectStore.addResearchItem(parentId:title:kind:) async throws -> ResearchItem` (`kind: nil` makes a group); `createResearchAsset(scope:fromURL:)`; `addResearchAsset(parentId:fromURL:)`; `moveResearchItem(`; `ResearchRole` in `ResearchItem.swift`; `settledResearchTextRefusal(forANewNoteIn:in:)`.
- Sync classifier: `InboxFileKind`, `MaughamSidecarPath` — unchanged by this plan (no new subdirectory).

## Tasks

### Task 1 — The wire and the grouping (MaughamCore) · sonnet

- [ ] Add D1's three fields to `InboxEntry` (init defaults nil, `CodingKeys`). Round-trip test; a row without the keys decodes with all three nil; a row with them survives encode → decode.
- [ ] `InboxPageSet` per D2, pure, with tests for: a complete set in shuffled arrival order; a set missing its middle page; a nil `pageIndex`; an out-of-range index; a duplicated index; two sets interleaved with singles; a set one of whose pages is trashed or promoted (it is no longer complete, and says which page).
- [ ] Row ordering: a set sorts where its newest page would.
- [ ] Add the contract row to `docs/superpowers/notes/cross-surface-contracts.md`.
- [ ] Gates: `core`, default, `phone`.

### Task 2 — The notebook role (MaughamCore) · haiku

- [ ] `ResearchRole.notebook`, raw `"notebook"`. Tests: round-trip; a manifest carrying `"notebook"` decoded by a decoder that does not know the case (simulate with a different unknown raw) re-encodes the same string.
- [ ] Find every `switch` over `ResearchRole` (the compiler will name them) and every equality on `.paletteGroup`; a notebook is an ordinary group everywhere the Palette is special. Do not let a notebook be mistaken for the Palette: add a test that `ensurePaletteGroup`'s lookup ignores it.
- [ ] `ResearchItem.isNotebook` (group with the role). Gates: `core`, default, `phone`.

### Task 3 — The phone writes a set · sonnet

- [ ] `InboxCaptureWriter.writeImageSet(_ pages: [(data: Data, ext: String)], title: String? = nil) async throws -> [InboxEntry]` per D3: one `batchId`, indices in order, `pageCount` on every row, all assets before any row, all rows inside one main-actor hop, one seal after the last. A set of one writes an ordinary image entry with no batch fields.
- [ ] Each row's `writtenAt` is strictly later than the one before (tripwire 17's monotonic rule within the set).
- [ ] Tests through the injected `io` and `now`: bytes and rows land as stated; a failing asset write appends no row; a failing row append leaves the earlier rows and throws. Disable experiment on "no row before every asset".
- [ ] `TripwirePhoneGrepTest` still passes untouched (no palette aim, no raw subdir literal, write-only census). Gate: `phone`.

### Task 4 — Scan Pages on the phone · opus

- [ ] `ScanPagesSheet`: `VNDocumentCameraViewController` behind a `UIViewControllerRepresentable`; on finish, a review strip (drop a page, reorder by drag, add more) and Save, which calls `writeImageSet`. JPEG at the photo sheet's quality. The scanner is offered only where `VNDocumentCameraViewController.isSupported`.
- [ ] `PhotoCaptureSheet`'s library picker takes several photographs; more than one becomes a set ordered by each asset's creation date (falling back to pick order). One is today's single capture.
- [ ] `CaptureView` gains a **Scan Pages** action beside Photo (`doc.viewfinder`). The camera usage description already exists; confirm it reads right for scanning.
- [ ] The set-building logic (ordering, the one-is-a-single rule) is a pure function with tests; the VisionKit bridge is thin and untested. AppKit never (MaughamPhone/AREA.md).
- [ ] A failed save says what landed: "3 of 6 pages were saved" is the honest sentence if D3's partial case happens. Gate: `phone`.

### Task 5 — The inbox draws a set as one row · opus

- [ ] `InboxStore` exposes rows through `InboxPageSet` plus the arrived question (each page's asset exists). Recomputed on `refresh`, not per row draw (tripwire 4).
- [ ] `InboxPane`: a set row titled **Pages · N** with a strip of up to four thumbnails and the byline once; **K of N arrived** in the subtitle while incomplete. The single-entry row is unchanged.
- [ ] The set's context menu: **File as Notebook** and **File as Notebook for…** (Task 6), **Keep as Photographs** (D7), Send to Canvas (each page, in order), Promote to Palette Card… (each page), Trash (every page). File as Notebook is disabled, with the reason as its help, until the set is complete and arrived. No `.onTapGesture` (tripwire 9).
- [ ] The drag payload for a set row is its first page's, unchanged in shape; do not invent a new payload.
- [ ] Tests on the row model (a value the view draws from), not the mounted view. Gate: default.

### Task 6 — Filing a set as a notebook · opus

- [ ] `InboxStore.fileAsNotebook(_ set:, projectStore:, scope: ResearchScope = .shared, role: ResearchRole? = .notebook) async throws -> ResearchItem` per D5–D7 (Keep as Photographs passes `role: nil`). Scope routing is `createResearchAsset`'s: shared, a collection piece's folder, or shared plus a chapter link.
- [ ] Order under RULING-7: refusal check; group; every copy; every flip (throwing); retire originals. A throw at any point before the flips leaves every entry `.new`; a throw between flips leaves the rest `.new` and the retry finishes them.
- [ ] Convergence under RULING-8, tested by running the verb twice and by failing it once at each stage then retrying: one group, N pages, no duplicate files.
- [ ] Pages are titled `Page 1` … `Page N` in index order and sit in that order in the group.
- [ ] The role is set through one store verb (`ProjectStore.setResearchRole` or the narrowest thing that exists; if groups are only ever created with a role, add `addResearchGroup(parentId:title:role:)` beside `addResearchItem` and say so). Structural-verb census compliance (`StructuralVerbCensusTests`).
- [ ] Register: add claims for the new verb beside M8-IN-001–004 and file them `COMPLIES`, with `flip-claim.py recompute --module Inbox` and `27-generate-state.py`.
- [ ] Gate: default.

### Task 7 — Notebooks in the binder, and Make Notebook · opus

- [ ] A notebook group draws with its own glyph (`book.pages`) and reads "Notebook" to VoiceOver; otherwise it is a group.
- [ ] **Make Notebook** per D8 in the research tree's context menu, for the two shapes only; refused by the same posture question a research move asks (RULING-65), said once.
- [ ] **Not a Notebook** on a notebook removes the role and touches nothing else.
- [ ] `list_research` over MCP reports the role (`"role": "notebook"`) if it reports roles today; if it does not, add nothing.
- [ ] Tests: both shapes, the refusals, the retitle rule (a page the writer named keeps its name). Gate: default.

### Task 8 — The skill, the help, the docs · haiku

- [ ] `docs/skills/transcribing-notebooks/SKILL.md`: a notebook is where pages live; the transcription note goes in the notebook group (`parent_group_id`); crossed-out writing is left out and the count is stated at the head of the note. Keep the three priorities as they are.
- [ ] In-app help and the phone's capture help describe Scan Pages and File as Notebook as shipped; nothing about the reader or the desk.
- [ ] `Maugham/Stores/AREA.md`, `MaughamPhone/AREA.md`, `Maugham/Views/AREA.md`: the new verb, sheet and row, inside the word ceilings.
- [ ] Do not flip `docs/roadmap.md:249` or `docs/problem-map.md:20`; the milestone is not whole.

## Found while building (Tasks 1–2, 2026-12-20)

- **A role-bearing item has "a fixed home"**: `ProjectStore+ResearchMove.swift` refuses any item with `role != nil` a move to another scope, and `ResearchTree.moveTargets` reads `anyRoleBearing` the same way. The spec says a notebook moves like any group. Task 7 narrows both to the roles that have a fixed home (the Palette, a legacy craft intent), with a test that a notebook moves across scopes and the Palette still does not.
- `ProjectStore+Palette.swift`'s `stampRole(itemId:role:)` is the narrowest existing role writer (Task 6).
- `list_research` reports no role today: Task 7 adds none.
- `InboxPageSet.rows(from:) -> [Row]`, `Row` is `.single(InboxEntry)` / `.set(PageSet)`, `Row.id` is stable; `PageSet` has `batchId`, `pages`, `expected`, `missing`, `isComplete`. It draws `.new` entries only.

## Found while building (Tasks 3–4, 2026-12-20)

- **D3 is stronger than written**: the set's rows land in one `appendBatch`, whole or not at all, so a set never reaches the Mac with fewer rows than `pageCount`. "K of N arrived" on the Mac is therefore iCloud asset lag, or an older Mac having rewritten a row.
- A set's rows share `createdAt` to within milliseconds; `writtenAt` is at least 1 ms apart, in page order. Every page's `title` is nil.
- Scans are `jpg`; library picks are `png` or `jpg`.

## Found while building (Tasks 5–6, 2026-12-20)

- All of a set's flips land in one `appendBatch`: there is no half-flipped set.
- Convergence added no manifest field: a group is reused when it sits at the destination with the same role and every child is one of this set's pages by bytes, or when it is empty under the filing title.
- **Groups are only ever born with a role** (`addResearchGroup(parentId:title:role:)`, `addPieceResearchGroup(pieceId:title:role:)`). `stampRole` cannot clear one, so Task 7 adds the set/clear verb.
- Group title de-duplication did not exist; the new maker gives a second group "Title (2)" and its own folder.
- Keep as Photographs titles its group `Photographs, <date>`.
- A chapter-scoped notebook is shared research plus a link from the chapter to the GROUP.
- Census counts raised with reasons: `researchTextRefusalCallers` (`type:InboxStore`), `test_theStoresLinkVerbsHaveCountedCallers` (`ResearchScope.swift`).

## Review wave (2026-12-20)

The whole-branch review's findings, each fixed with a failing test first and its disable experiment:

- [x] **F1 — a set that loses a page was stranded.** A page taken out (trashed, promoted over MCP, filed alone, or rewritten by an older Mac) no longer blocks: every act works on the pages present, filed `Page 1…K` by place, and the row says "Page 2 was taken out of the set". A photograph not yet here still blocks. **Separate Pages** (`InboxStore.separatePages`) dissolves a set into single photo rows in one batched write. The set row is no longer draggable. `list_inbox` reports `batch_id`/`page_index`/`page_count`.
- [x] **F2 — two filings at once duplicated pages.** `InboxStore.filingBatchIds` + `whileFiling`: one act per set; a second is the quiet `alreadyFiling`; the row reads "Filing…" with its menu off.
- [x] **F3 — group adoption was not tied to the set.** Adopted only with the filing title (or `title (N)`), the same role, and every child `Page k` holding page k's bytes.
- [x] **F4 — a failed seal after landed rows was reported as a failed write.** Mac: `appendThrowing` logs it and proceeds. Phone: `writeImage` throws `SetSaveFailure(saved: 1, total: 1)`, so neither sheet saves the photograph twice.
- [x] **F5 — Make Notebook reported failure after making the notebook.** Placing and retitling are best-effort once the pages are in; only a failed move cleans up and throws.
- [x] **F6 — the scanner's encode loop held every page's bitmap.** Each page is encoded inside `autoreleasepool`.
- [x] **F7 — a test asserted less than its name.** Replaced by a real reuse test; the stale set's `entryNotFound` has its own test.

Dropped on merit:

- **M5, retrying after the writer moved a half-filed group.** The writer acted on the half-filed group; the retry making a fresh notebook is the honest outcome, and chasing the moved group would mean adopting by something other than place.
- **`titleIsAFileName` and names like `Draft2`.** A single-word title with a digit that slugs to the file's stem is, in practice, the file's name; a rule fine enough to tell `Draft2` from `IMG_0412` would guess, and a wrong guess only leaves a page's name as it was.

## Review Focus (whole-branch)

1. An older Mac reading a set loses nothing and shows nothing wrong; a newer Mac reading single photographs is unchanged.
2. `fileAsNotebook` under a failure at every stage: no entry reported filed that is not, no page copied twice, no original retired before its flip.
3. Nothing draws or acts on a set from anything but `InboxPageSet`'s answer (one home for grouping on the Mac; the phone never reads it).
4. A notebook is never mistaken for the Palette, and an older build's manifest save keeps the role.
5. Every synced filename in the set path reaches the disk through `InboxConvention.assetURL`.

## Smoke (Denver)

Phone: Capture → Scan Pages → four pages → Save. Mac: the inbox shows one row, "Pages · 4" → File as Notebook → research shows `Notebook, <today>` with Page 1–4 in order → the photographs open. Then select three older notebook photographs in research → Make Notebook.
