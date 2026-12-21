# Handwritten pages, plan 3: the desk and placing

Spec: `docs/superpowers/specs/2026-12-20-handwritten-pages-design.md` (§ The desk, § Placing it). Built on plan 1 (the set) and plan 2 (Scribe), both on `claude/handwritten-pages`. This plan does not restate their API: read plan 2's two "Found while building" sections and its "Review wave" for the names.

**Goal.** The writer checks each page's text against its photograph, side by side, confirms it, and then places the confirmed text: a new chapter or story, or at the cursor. Nothing unconfirmed reaches the manuscript (constitution, reproduction corollary, `docs/constitution.md:90-98`).

## Decisions

- **D1. Where the desk lives.** The desk is the centre surface when a notebook is the centre's subject. `ClickRule` is not changed: a click on a notebook still pulls it up beside, like any research row. Beside, a notebook shows the **page view** (D8), which has an **Open Desk** button. The inbox's Transcribe… and the end-of-run banner's Show open the desk in the centre (today they put the notebook beside).
- **D2. One text, one save path.** The desk's text is the notebook's `Transcription` note, edited through the note's existing editor and its existing debounce and door. The desk adds no second writer of that note. Task 3 decides between (A) the whole note in `ResearchNoteEditor` with the photograph following the caret's section, and (B) an editor on one section whose saves go through `saveTypedResearchText` with `replacingSection` and an expectation; it records which and why. (A) is preferred if the editor can report the caret's section, scroll to a marker line, and draw decorations without touching tripwires 2, 3, 6, 7.
- **D3. Confirmed is a hash.** `NotebookRecord.Page` gains `confirmedHash` and `confirmedAt`. A page is **Unchecked** (no hash), **Checked** (the section's hash equals it), or **Changed since checked** (it differs). A typed edit on the desk to a checked page keeps it checked (the page is beside the text as it is typed); any other change to the section (the note opened elsewhere, Claude, another Mac) makes it Changed since checked. The record stays derived state: deleting it costs the checkmarks, never a word.
- **D4. Scribe respects a check.** `ScribeOrchestrator.standing` is the one place taught: Read Again on a checked page asks first, whatever wrote it, and replacing clears the check. Transcribe never touches a checked page.
- **D5. Doubts.** Drawn from the record against the section's text by quote. A doubt whose quote is gone is settled. A doubt can also be settled as it stands (`Doubt` gains an optional settled flag). Confirm Page with open doubts asks first.
- **D6. Page order is the notebook's.** The thumbnail strip is not a reorder surface; pages are reordered in the binder as now. Placed text is composed in the notebook's page order whatever order the note's sections are in. (The spec's draggable thumbnails are dropped: the binder already does it, and the note's own order never reaches the manuscript.)
- **D7. Placing.** Place… offers, for the checked pages only:
  - **New chapter** (novel) / **New story** (collection): a piece created holding the text, by Duplicate's route (bytes first, `startedBy` this Mac, `mintOpenings`), so the words enter the op log as the author's through `Document.load` and no manuscript writer joins tripwire 52's census. Asks the settled `.startAPiece` posture first and tells a refusal. The piece is linked to the notebook and opened. Not offered where the project has one document.
  - **At the cursor**: see D8.
  - **Copy Text**: the same composed text on the pasteboard.
  - Marker lines are stripped; pages are joined by one blank line, or by nothing where the record says the page continues the previous one mid-paragraph. Place… names the pages still unchecked and places the rest only if the writer agrees. Changed-since-checked counts as unchecked.
- **D8. The page view, beside.** A notebook pulled up beside (⌘3) shows the photograph (zoomable), the thumbnail strip, each page's state, **Open Desk**, and **Insert Checked Pages at Cursor**. The insert is a new Insert command the manuscript editor observes (`insertCommandContext()`, one `applyCommandEdit`, one undo step), so it is offered exactly where Insert is. From the desk, Place… → At the cursor is offered when a piece is open: it returns the centre to that piece with the notebook beside, where the button is. It never inserts on its own after a navigation (tripwire 33's shape).
- **D9. Show Pages.** A piece linked to a notebook offers **Show Pages** in its row menu, which pulls the notebook up beside.
- **D10. The mark.** The `Transcription` note's row and its centre read **Unchecked transcription · 2 of 4 pages checked** until every page is checked; the notebook's row line gains the checked count.
- **D11.** Every new surface asks read-through (`ReadThroughGate`, census) and the research posture (`researchTextRefusal` drawn, `settled…` acting); every verb that changes is hidden or refused with its reason, never silently inert.

## Global constraints

CLAUDE.md throughout. In particular: tripwire 4 (the row lines stay cached in `NotebookReading`; reload it after the desk's saves, since a note save posts no event and does not move the manifest), 9, 14, 19, 21, 25 (read its row before building the photograph view), 33, 52, 58. Image decode never in `body` (`ImagePreview` does; do not copy it) and never at full camera resolution per redraw. AREA word ceilings only go down. Each negative assertion gets its disable experiment, quoted. User-facing strings are listed in the hand-back.

## Verified seams (2026-12-20, at `43f0ced57`)

- Centre route: `ProjectWindow.researchCentreRoute(id:in:)` `ResearchSubjectColumns.swift:246`; a group falls to `.preview` and draws "Select an item to preview". `ResearchSubjectCentre` `:270`; `CentreColumn.swift:161-169, 202`.
- Note editor: `ResearchNoteEditor.swift:20`; saves `DocumentStore.scheduleNoteSave(itemId:text:)`; door `saveResearchNote(...)`, `saveTypedResearchText(itemId:text:expecting:from:)`, `settleResearchNoteEdits(itemId:)`, `researchNoteReloadCount(itemId:)` in `ResearchNoteDoor.swift:1108+`. Refusals `DocumentStore+ResearchPosture.swift:46, 58`.
- No zoomable image view exists outside the canvas. `ImagePreview` (`Views/research/ImagePreview.swift`).
- Subject: `ClickRule.resolve` (click on research → beside), `TreeTravel.openInCentre` `TreeTravel.swift:107`, `ProjectWindow.pullUp(_:subject:showInspector:position:memory:)` `ProjectWindow.swift:3112`; `PullUpRequest` has no research case; `Binding<WindowSubject>.navigate(to:in:)` puts research beside.
- `NotebookReading` (`Views/NotebookReading.swift`): `records`, `lines`, `notebookOfPage`, `reload(research:projectURL:transcription:)`, `asShown`, `statusLine`, `offer`. Reload triggers `NotebookReadingModifier.swift:27-43`.
- Scribe: `standing(section:scribeHash:consentedHash:)` `ScribeOrchestrator.swift:255`; `readAgain(notebookId:pageId:consentedHash:)`; `ScribeIngest.transcriptionNote(in:store:)`, `.body(of:store:)`, `.updatePage`.
- Core: `NotebookRecord` (`Table/NotebookRecord.swift`), `TranscriptionSections`.
- New piece: `duplicateStructureItem(id:)` `ProjectStore+Structure.swift:959` and `mintOpenings(of:)` `:1036`; `addStructureItem(parentId:title:kind:)` `:11`; `addLoosePiece(title:format:)` `ProjectStore+CollectionPieces.swift:131`; `StartAPieceDoor.admits(store:)` `CollectionPiecesPane.swift:455`. No creation function takes text.
- At the cursor: `applyCommandEdit(replacing:with:selecting:actionName:…)` `EditorCoordinator+Insert.swift:72`; observers `EditorCoordinator.swift:1104-1143`; `insertCommandContext()` `:233`; census `EditorWriteCommandCensusTests`.
- Censuses a new site joins: `ReadThroughResearchSurfaceTests.refusalSites`; `TripwireGrepTests.researchTextRefusalCallers`, `researchNoteDoorCallers`, `manuscriptWriterCallSites` (expected unchanged: say so if not).
- Links: `linkResearch` (piece ↔ research item).

## Tasks

### Task 1: the record and the pure rules (Core)
- [x] `NotebookRecord.Page`: `confirmedHash`, `confirmedAt`; `Doubt`: settled flag. An older record decodes; an older build rewriting the record may drop them (costs checkmarks only).
- [x] One pure function for a page's review state (unchecked / checked / changedSinceChecked) from the section and the record, and one for a doubt's standing (open / settled, by quote presence or flag).
- [x] One pure composer for placed text (D7): notebook page order, checked pages only, markers stripped, joins per `continuesFromPrevious`; returns the text and the titles left out.
- [x] `standing` learns the check (D4); replacing clears it; `ReadAgainAsk`'s question for a checked page.
- Tests: each state; a reordered note composes in page order; a marker inside a page's own text is not stripped; Transcribe leaves a checked page; Read Again on a checked page asks.

### Task 2: the photograph view
- [x] Zoom and pan (pinch, scroll, double-click to fit), `zoom(to: Region)`, region outlines; decoded once off the main thread, downsampled to the view, cached by path and size.
- Tests: fit and region-to-rect maths as pure values; no decode in `body`.

### Task 3: the desk
- [x] Route a notebook to the desk; photograph left, text right, thumbnails beneath with each page's state; selecting a thumbnail shows that page and its text. Decide D2 and record it.
- [x] Empty and partial states: no transcription yet (the reading strip's Transcribe is the call to action), a page unread or failed (its reason, Read Again).
- [x] `NotebookReading` reloads after the desk's saves. Inbox Transcribe… and the banner's Show open the desk (D1). D11.

### Task 4: doubts and what was left out
- [x] Doubts underlined in the text; **Next Doubt** (⌘') steps through the page's open doubts and zooms the photograph to the region; editing the words settles it; a settle-as-is action.
- [x] The header line for cross-outs left out ("3 crossed-out passages left out"), stepping through their regions.

### Task 5: confirm
- [x] **Confirm Page** (⌘↩): stamps the hash, moves to the next unchecked page; asks first with open doubts; **Unconfirm** on a checked page.
- [x] A typed edit on the desk to a checked page keeps it checked (D3); any other change shows Changed since checked.
- [x] D10's lines, cached.

### Task 6: placing as a new piece
- [x] A store function that makes a piece holding given text by Duplicate's route (D7), for a novel chapter and a collection story; refusal told; linked to the notebook; opened.
- [x] The Place… sheet: destinations by project kind, the unchecked pages named, Copy Text.
- Tests: the text is in the op log as the author's after the load; nothing is created on a refusal; an unchecked page's words are absent; `manuscriptWriterCallSites` unchanged.

### Task 7: beside, and at the cursor
- [x] The page view beside (D8), **Open Desk**.
- [x] The insert command: event, the editor's observer, census entry, one undo step; offered only where Insert is; the desk's At the cursor route.
- [x] **Show Pages** on a linked piece (D9).

### Task 8: what ships, said
- [x] `docs/guide/research.md` (the desk, checking, placing), the skill's pointer to the desk, AREA guides (Views, Stores, Compiler, Editor where touched).
- [x] `docs/problem-map.md`: write "Know the transcription says what the page says" (the constitution links to it) and flip line 20; `docs/roadmap.md:249` flips; sweep siblings for now-false claims; correct the spec where this plan departs from it (D1, D6, D8).

## Found while building (Tasks 1–3)

**D2 is (B), saved through the note door's own debounce.** `ResearchNoteEditor` is an `EditorSurface` over the whole note; it has no way to scroll to a range or draw a doubt's underline without editing the Editor area (tripwires 2, 3, 6, 7), and (A) would hand the writer the marker lines. So the desk has its own plain `NSTextView` holding one page's section (`DeskTextView`). Departure from (B)'s wording: it does not call `saveTypedResearchText` on a debounce of its own. Each keystroke composes the whole body (`TranscriptionSections.replacingSection`) and hands it to `DocumentStore.scheduleNoteSave`, the note editor's save. The door then holds the desk's pending text, so Scribe's `land` (which settles the door first), a marker rename and `update_note` all flush the typing before they write, as they do for the note editor. No new census entry: `scheduleNoteSave` is uncounted, and `saveTypedResearchText`'s census is untouched.

Signatures Tasks 4–8 call:
- Core `NotebookReview`: `state(confirmedHash:section:)`, `state(of:sections:record:) -> PageState` (`.unchecked`, `.checked`, `.changedSinceChecked`); `standing(of: Doubt, inText:) -> DoubtStanding` (`.open`, `.settled`); `openDoubts(of:sections:record:)`; `compose(pages:sections:record:) -> Composition { text, placed, leftOut }`. `NotebookRecord.Page.confirmedHash/confirmedAt`, `Doubt.settled`.
- `ScribeOrchestrator.standing(section:page:consentedHash:)` → `.checked` first after consent; `Refusal.asksBeforeReplacing(pageTitle:sectionHash:standing:)`; `PageOutcome.keptCheckedText`.
- `PhotographView(source: RowThumbnails.Source?, regions: [PhotographRegion], focus: PhotographFocus?, label:)`. Task 4 zooms with a new `PhotographFocus(ticket:region:)` (nil region = fit); outlines are `PhotographRegion(region:style: .plain/.current)`. The maths is `PhotographCamera` (pure).
- `PageImages.shared.image(for:pixels:) async`; `PageThumbnailStrip(pages:selected:select:)` and `PageThumbnailImage(source:side:)` for Task 7's page view.
- `NotebookDeskModel`: `show(notebook:noteId:record:root:)`, `select(_:)`, `typed(_:)`, `reload()`; read `pages`, `selectedPage`, `sections`, `record`, `states`, `thumbnails`, `editor`. Task 5's D3 (a desk edit to a checked page keeps the check) goes in `typed`: today a desk edit to a checked page reads Changed since checked.
- `DeskTextView(text:font:editable:underlines: [DeskTextUnderline], reveal: DeskTextReveal?, onEdit:)`: Task 4 passes underlines (range, note) and a `reveal` with a new ticket for Next Doubt. Both are drawn and acted on already; nothing passes them yet.
- `NotebookDeskVerbs` (from `CentreColumn.notebookReading(for:store:)`): `offer(page) -> NotebookReadingOffer?` and `perform`, the tree's own verb and gates. A new desk verb asks the same `mayChange`.
- `Binding<WindowSubject>.openInCentre(_:in:)` (BinderTreeSections), the double-click's rule; Task 7's Open Desk uses it.
- `NotebookReading.transcriptionChanged(notebookId:sections:)`: the desk tells the tree's cache, since a note save posts no event.
- `PulledUpView.Centre.deskNote`: the `Transcription` note beside a desk reads.
- `ResearchCentreRoute.notebook(ResearchItem)`; the inspector arm shows the preview until Task 7.

Decisions forced:
- A confirmed page whose section has gone is Changed since checked, not Unchecked: the writer is told the check no longer stands.
- `compose` joins a continuing page with one space, and a checked blank page is placed with no text and breaks the run of joins.
- The desk's lock is its `Transcription` note's research posture (`NotebookDesk.postureItem`), asked by the mount's existing `researchTextRefusal` call; read-through is the mount's existing `refusal(.research(id))`. `refusalSites` and `researchTextRefusalCallers` counts are unchanged.
- The photograph view joins tripwire 25's census by name (`PhotographView.swift`).
- Typed text over unreadable note bytes writes nothing (RULING-7); a duplicate page title locks the text with the reading strip's sentence.
- The Compiler AREA said `mayReplace`; it now says `standing`.

## Found while building (Tasks 4–8)

**Doubts are matched by quote, and placed only when the words stand once** (Task 4). `NotebookDeskModel.doubts(of:inText:)` counts the quote's occurrences in the page's text (UTF-16, overlapping); one gives the underline and Next Doubt's selection, more than one underlines nothing and the line says how many times the words appear, zero is settled (`NotebookReview.standing`). Settling with the words unchanged is **Keep as Written**, a button, not Return on the word: Return in a text view is a newline. It writes `Doubt.settled` through `ScribeIngest.updatePage` (the record's one writer), never the note. ⌘' was free everywhere; it is listed by hand in `KeyboardShortcuts` under a new non-menu category, *Notebook desk*, beside ⌘↩.

**Confirm settles first and stamps what was saved** (Task 5). `NotebookDeskModel.settle()` lands the door (`settleResearchNoteEdits`), re-reads the note, and `confirm()` stamps the saved section's hash only when it equals the text on the desk; anything else refuses with a sentence. D3: `typed` remembers a checked page's typed text (`keptChecked`); the page reads Checked while its section is exactly that text, and `settle()` (1.5 s after the last keystroke, before every verb that reads the saved text, and when the desk goes away) stamps it again against the saved section, or lets it go to Changed since checked. Unconfirm while a restamp waits wins. The tree's cache counts a kept page as checked (`transcriptionChanged(…keptChecked:)`). D10's note mark is `NotebookReading.noteLines`, read through `line(for:)` by the tree row and the centre strip; the cache is read again when the writer leaves the `Transcription` note's own editor, since a note save posts nothing.

**A new piece goes through the existing creation functions** (Task 6). `addStructureItem` and `addLoosePiece` take the first bytes and the linked research id (defaults: empty, none), so there is still one construction site per kind and the starter census is unchanged; `ProjectStore.addPieceHolding` picks by capability (`holdsPieces`, `primaryFormat.isScreenplay`; tripwire 55) and calls `mintOpenings`. The link rides the creation's one manifest save rather than a second `linkResearch` save. A short story is a binder whose File ▸ New offers New Story, so Place… offers it too (the spec said a short story had one document; `NewPieceOffer` is the answer the window already gives). Lines beginning `#`, `>` or `-` pass through unchanged: the writer checked those characters, and the note already reads them as Markdown. `manuscriptWriterCallSites` is unchanged. If `mintOpenings` cannot load the new piece, the words are in its `.md`, the row names this Mac as starter, and the piece's first open on this Mac mints them as the author's, exactly as a Duplicate's would; nothing is said, as for a Duplicate.

**The page view beside reuses the desk's model read-only** (Task 7). `NotebookPagesBeside` drives a `NotebookDeskModel` with no tree cache (`reading: nil`) for the pages, states and strip, reloaded on appear, on the notebook changing and on `.maughamNotebookRecordChanged`. There is no separate Open Desk button: the beside header's Open in Centre already opens it. The insert's refusal is `InsertMenuGate.refusal`, a sibling of `isEnabled` (whose census requires it to ask `manuscriptIsVisible` itself), pinned to agree over every input, mirrored into `EditorControl.insertRefusal` by `EditorControlMirrorModifier` (the coordinator never reads it). At the Cursor from the desk is `NotebookPlacing.atTheCursor`: `ClickRule.navigate` to the last piece open in this centre (`CentreColumn.lastPiece`), then the one pull-up act. Show Pages posts `.maughamPullUp` with a research id (`pullUpResearchKey`), handled first in the window's receiver; the notebooks offered are those `ResearchHomes` says are the piece's research (linked or contained), read from the tree's caches, never `linkedResearchIds` directly (`ResearchHomesTests`' census caught the first version). `ProjectWindow.body` changed; the local Release build succeeded.

**Nothing the writer reads says "desk"** (Task 8). It is a retired word in bundled help and in app strings (`HelpWordsCensusTests`, the old Department desk), so the guide and the key list say "a notebook in the centre"; "this piece" is a retired phrase too, so the Insert refusals say "the open text". The AREA guides' map census needs every file named whole: a shortened list was restored, and the ceilings ratcheted to the new counts.

## Review focus (whole-branch)

1. No path puts an unchecked or changed-since-checked page's words in the manuscript.
2. Placed words enter the op log only through `Document.load`'s bootstrap or `applyCommandEdit`.
3. The desk never loses a typed word: its saves, Scribe's landing and a marker rename cannot overwrite one another silently.
4. A check never survives a change it did not see.
5. Every verb is refused with its reason in read-through and where the posture refuses.

## Smoke (Denver)

Transcribe a four-page notebook → open the desk → Next Doubt zooms the photograph → fix a word → Confirm Page ×3 → Place… → New chapter: says one page is unchecked, places three, the chapter opens with the text and no `[[Page N]]` lines → ⌘Q, relaunch, text intact. Then pull the notebook up beside a chapter → Insert Checked Pages at Cursor → ⌘Z removes it in one step.

## Review wave (2026-12-21)

The whole-branch review's findings, each verified against the code first, fixed with a test that fails without the fix (disable experiments quoted in each test's doc comment).

**F1 — a marker-shaped line could split a page.** Typing `[[X]]` on its own line, or pasting `[[Page 2]]` on page 1, made the note read a new section; every later keystroke added another. The fix is a round trip in Core: `TranscriptionSections.replacingSection` writes a line of a page's own text that would parse as a marker with the Markdown escape (`\[[Page 2]]`, after any leading spaces), and `Section.text` takes one backslash off such a line, so the text reads back byte for byte and the escape is ordinary Markdown on disk. A line that already starts with `\` before a marker shape gains one more, so the escape is lossless. The desk also refuses to schedule a body that does not read back as typed (`NotebookDeskModel.readsBack`: the same section count, this page's text exact) and says so in the strip. A page title that cannot be a marker (`TranscriptionSections.canBeMarker`: `[[`, `]]` or a line break) is refused like a duplicate: Scribe's `admit` (`Refusal.unmarkablePageTitle`), the tree's verbs (`NotebookReading.titleRefusal`), the desk's text, Place… and the beside insert, each with "Rename it".

**F2 — Insert Checked Pages could be silently inert.** The editor observed it with `insertCommandContext()`, whose "no other field has the focus" rule belongs to a menu key; a button beside the manuscript pressed while ⌘F's field held the keys did nothing. It now asks `manuscriptCommandContext()` (`EditorWriteCommandCensusTests.buttonWriters`, with a planted offender), and the post carries a receipt (`MaughamEvent.InsertReceipt`; the observer runs synchronously on the main queue) that the beside view turns into "Nothing was inserted: …".

**F3 — the pages beside went stale.** `NotebookPagesBeside` now re-reads on the note's reload count, on the tree's cached record and line for the notebook (`reading`, the in-process path the desk's writes take), on `.maughamNotebookRecordChanged`, and before composing an insert; after an insert it names the pages left out in Place…'s sentence.

**F4.**
- The kept check's restamp joins the door's flush: `DocumentStore.followNoteFlush(_:_:)` runs registered work after `researchNoteDoor.settle` in `flushPendingSave`, which close, quit and every structural verb already run; the desk's timer stays for the ordinary case.
- A restamp that cannot write says "…’s text was saved, but its check couldn’t be kept, so it reads Changed since checked. Confirm it again."
- Confirm's saved-text refusal re-reads the note when nothing is pending, so the writer sees what they are confirming.
- The beside view's environment is `Environment.readOnly()`: no schedule, no `wasRead`, no record write, no flush follower.
- A re-read that finds the page being typed on changed outside no longer marks the bytes read (`knownPageText`), so the door's save keeps the other text in Versions and says so once. A version was kept already (every `.direct` write ends the writer's run); only the notice was lost. A change to another page merges silently, as before.
- Place… names the pages a press left out because their check went between opening and pressing (`leftOutSincePlaceOpened`).
- Copy Text is disabled with no words (`offersCopy`).
- At the Cursor and Show Pages are one act, `NotebookPlacing.openBeside` (open the piece, then pull the notebook up), so Show Pages opens its piece in the centre first.
- At the Cursor is not offered when the last piece is a screenplay (`InsertMenuGate.takesInsertedProse`, by capability).
- `addPieceHolding` has one named caller (`TripwireGrepTests.addPieceHoldingCallers`, with a planted offender).
- `NotebookReview.occurrences` is the one matcher for a doubt's words, used by `standing` and the desk's underline (whole Characters, so canonical equivalents agree).
- `PhotographNSView.take` holds a region asked for before the decode and zooms on arrival against the picture's shape.

**Two windows on one project: verified, not built.** Every open is `openWindow(id: "project", value: url)`, which SwiftUI dedupes by URL value, but `ProjectSessionRegistry` keys by standardized path and is written to hand "a second window on a project" the same session (`Book` and `Book/` are one project to it, two to URL equality), and `ProjectWindow` documents "Two windows on ONE project both move". So two windows share one `DocumentStore` and one note-door pending slot, and two desks on one notebook could each compose from their own read. Smallest fix, if it is ever reached: before composing in `typed()`, compare the door's pending text for the note with the desk's last scheduled body and merge (re-read) first when they differ; that needs a door accessor for the pending text.

**Dropped on merit:** merging records across Macs (single-writer threat model).
