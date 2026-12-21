# Handwritten pages — design

Date: 2026-12-20. Status: approved by Denver 2026-12-20 (§ Decided).
Evidence: `docs/problem-map.md:20` (the open improvement), `docs/roadmap.md:249` (the roadmap item), `docs/constitution.md:90-98` (the reproduction corollary), `docs/skills/transcribing-notebooks/SKILL.md` (the conversation this replaces).

## Why

Getting notebook pages into a book works today, and is a chore. What a writer does now:

- Photograph each page on the phone separately; each arrives in the inbox as its own row titled "Photo capture".
- Promote each one to research, where it is titled by a 26-character id.
- Open a conversation with Claude, ask for a transcription, and wait.
- Read the result in a research note with the photographs somewhere else, no way to zoom a photo, and nothing marking which words the reader was unsure of.
- Copy and paste the text into a new chapter by hand if it was a draft.

Nothing ties the pages to each other, to their order, or to the text made from them.

## The principle

**A sitting's pages are one thing from the camera to the page. The text made from them is a candidate until the writer has checked it against the photograph, and the photograph is always beside it.**

## Goals

1. Scan several pages on the phone in one go; they arrive on the Mac as one ordered set.
2. One act on the Mac turns the set into text, with no conversation.
3. The writer checks each page's text beside its photograph, with the doubtful words marked, and can zoom to them.
4. Checked text goes where the writer says: a research note, a new chapter or story, or the cursor in an open chapter.
5. Text that came from a page can always show its page.
6. Crossed-out writing is left out, and the writer is told how much.
7. The notebook photographs already sitting in research can use the same path.

## Non-goals

- No on-device handwriting recognition. Apple's reads cursive poorly, and a weak second reader adds noise, not safety.
- No scanner or PDF route. Capture is the phone camera; photographs dragged into research on the Mac reach the same path through goal 7.
- No per-line alignment between photograph and text. Alignment is per page; doubts carry an approximate region.
- MCP still never writes manuscript text, and gains no new tool.
- No new inbox entry kind and no new inbox status (RULING-53's reasoning: an older build reads an unknown value as a safe default and acts on it).

## Anti-goals

- Reproduced text never reaches the manuscript without the writer confirming that page (constitution must-not #1 and its corollary).
- The reader never fills a gap from context. A word it cannot read is marked, not guessed.
- Nothing left out is left out silently: a skipped cross-out, a page that did not arrive, a page that does not follow from the one before are each told.

## What the writer sees

### On the phone: Scan Pages

Capture gains **Scan Pages** beside Photo. It opens the system document scanner (`VNDocumentCameraViewController`): edges found, page straightened, shot after shot until Done. A review strip lets the writer drop or retake a page before saving. Choosing several photographs from the library makes the same kind of set, ordered by when each was taken.

Single Photo capture is unchanged.

### In the inbox: one row

A set shows as one row, **Pages · 6**, with a strip of thumbnails. Until every page's photograph has arrived over iCloud it says **4 of 6 arrived** and offers nothing that needs them all. Its actions:

- **Transcribe…** — choose whose research it is (the whole book, or one piece, as Promote to Research for… does now), then go.
- **Keep as photographs** — today's promote, for all pages at once, titled sensibly.
- Send to Canvas, Promote to Palette and Trash act on the whole set.

A single photo row gains **Transcribe…** too: a set of one.

### In research: a notebook

Transcribe… files the pages as a **notebook**: a research group titled by date (`Notebook, 20 December 2026`, renamable) holding the page photographs as `Page 1` … `Page 6` and one note, the transcription. A notebook is an ordinary group with a role, so it moves, renames, trashes and links like any other.

**Make Notebook** on a selection of image research items, or on a group of them, turns existing photographs into a notebook in place. Order is the binder's; drag to change it.

### The read

Scribe, the reader, works a page at a time. The notebook shows **Reading page 3 of 6**, and each page's text appears as it lands. Cancel stops after the current page and keeps what was read. A page that fails says why and offers Read Again; the others are unaffected.

Each page gets two passes:

1. **The read.** The photograph, the last lines of the previous page, and the rules below. Scribe is not given the book's names: the declared world holds clauses, not a list of names, so no list exists to give, and the spike read 97–99% of words right without one (plan 2).
2. **The check.** A second, separate call given the photograph and the text, asked only where they differ. It never rewrites; what it finds becomes doubts.

The rules, written into the briefing (the skill's rules, plus the cross-out rule):

- Verbatim: the writer's spelling, punctuation and paragraphing.
- Every line is transcribed or marked `[illegible]`. Nothing is reconstructed.
- Crossed-out writing is left out and counted. A book setting, **Crossed-out writing: leave out / keep struck through**, defaults to leave out.
- Margin inserts go where their caret or arrow points; one whose place is unclear is a doubt.
- A page that does not continue from the one before says so.

The model is the depth menu's.

### The desk

Opening a notebook in the centre (double-click, Open in Centre, the inbox's Transcribe…, the end-of-run banner's Show) puts the **desk** there: the page's photograph on the left, its text on the right, a strip of page thumbnails beneath. A single click pulls a notebook up beside, like any research row (plan 3, D1).

- The photograph zooms and pans (pinch, scroll, double-click to fit).
- The text is the page's section of the `Transcription` note, without its marker line, in the desk's own plain text view, saved through the note door (plan 3, D2). Doubts are underlined.
- **Next doubt** (⌘') steps through them. Landing on one zooms the photograph to its region. Editing the words settles it; **Keep as Written** settles one whose words are right. Words that appear more than once on the page are not underlined, and the line says so.
- The page's header tells what was left out: **3 crossed-out passages left out**. Clicking it zooms to each in turn.
- **Confirm page** (⌘↩) marks the page checked and moves to the next. A page with open doubts confirms only after asking.
- A page reads **Unchecked**, **Checked**, or **Changed since checked** if its text changed afterwards anywhere but at the desk: a desk edit keeps the check, stamped again against what was saved (plan 3, D3). **Unconfirm** takes a check back.
- The strip is not a reorder surface: pages are reordered in the binder, and placed text follows the notebook's page order (plan 3, D6).

The transcription note is readable anywhere a note is, and wears **Unchecked transcription** until every page is confirmed.

### Placing it

**Place…** on the desk, enabled for the confirmed pages:

| Where | What happens |
|---|---|
| Stay in research | Nothing moves. The note drops its unchecked mark when the last page is confirmed. |
| New chapter (novel) / new story (collection) | A new piece is created holding the confirmed text, opened in the editor. Refused, with the reason, where the writer may not start a piece. |
| At the cursor | The centre goes back to the open chapter with the notebook beside it (plan 3, D8), where **Insert Checked Pages at Cursor** inserts the text as one undo step at the manuscript's own selection, whatever field has the focus, and says so if no open text took it. Offered only where Insert is (a manuscript, not a screenplay, not in review); not offered at all when the chapter last open is a screenplay. |
| Copy Text | The checked pages on the clipboard; disabled when they hold no words. |

A screenplay has one document, so New piece is not offered there; At the cursor or copy is the route. A short story takes a new story, as File ▸ New offers one. Unconfirmed pages are never placed in the manuscript: Place… names how many pages are still unchecked and places only the rest if the writer agrees; a page whose check is taken back before the press is left out, and Place… says so.

The notebook stays in research as the record. A piece made from it is linked to it, and **Show Pages** on the piece's row opens that piece in the centre and pulls the notebook up beside it (⌘3); with several linked, a submenu names each. Beside, a notebook shows its pages: the photograph, the strip with each page's check, and Insert Checked Pages at Cursor (plan 3, D8). The beside header's Open in Centre opens the desk.

## How it is built

### The wire (MaughamCore, phone, inbox)

- `InboxEntry` gains three optional fields on an **image** entry: `batchId` (a ULID), `pageIndex`, `pageCount`. One entry per page, as now. No new `Kind`.
- An older Mac sees six ordinary photographs, which is today's behaviour and loses nothing. It drops the three fields from any row it rewrites, which dissolves the set on that Mac only once the writer has acted on it. The release is still paired (Mac + phone) so the scanner and the row arrive together.
- The phone writes all assets, then all rows. `pageCount` is what lets the Mac say **4 of 6 arrived** in the crash and iCloud-lag cases (claim M8-IN-007's window, told, not hidden).
- Grouping, ordering and completeness are one pure function in MaughamCore (tripwire 19); page filenames go through `InboxConvention.assetURL` (tripwire 58).

### The notebook (research)

- `ResearchRole` gains `notebook`. An older build keeps it losslessly as `.unknown`.
- Filing a set: every page copied to the group, then the throwing status flip, then the originals retired (RULING-7). A retry converges per page (RULING-8): a page already in the group by content is not copied twice.
- The transcription is a plain research note in the group, written through the note door as `.assistant`. Each page's text begins with a marker line, a wiki-link to its page item (`[[Page 3]]`), which is what keeps page and text aligned in plain text on disk and is the answer to "show the page" forever. #24's propagation covers manuscript documents only; renaming a page inside its notebook rewrites that page's marker line in that notebook's `Transcription` note (`ProjectStore.carryTranscriptionMarker`), when exactly one section names the old title and none the new. Where it cannot, the page's text reads as unrecorded and Read Again asks before replacing it. Two pages with one title, or a page whose title cannot be a marker (it holds `[[`, `]]` or a line break), stop Scribe on that notebook until one is renamed, and lock the desk's text. A line of a page's own text that would read as a marker is written with the Markdown escape (`\[[Page 2]]`) and read back without it (`TranscriptionSections`), so it stays that page's text.
- Review state (which pages are confirmed, against which content hash; open doubts with their regions; cross-out counts) is derived state under `.maugham/`, one record per notebook. Losing it costs the checkmarks, never the words.

### The reader (Compiler)

- **Scribe**: a new roster member beside the translator, copied from its shape: environment closure, pure briefing, all-or-nothing report parse, `shutdown`/`detach`, generations.
- Bridged, not sealed: it sees a page by calling `read_document` on the page's research item, which already returns the image and crops a `region` on demand. No new MCP tool and nothing new on the allowlist.
- One call per page for the read, one for the check. The report is JSON: `text`, `doubts[]` (`quote`, `reason`, `region?`), `left_out[]` (`region?`), `continues_from_previous`.
- The compiler reads and never writes: the app writes each page's text at ingest through the note door. A failed page writes nothing.
- The briefing is the one home of the transcription rules; `transcribing-notebooks/SKILL.md` is updated to say the same thing about cross-outs and to work on a notebook, so the conversation and the button cannot disagree.

### The desk (Views)

- A new centre surface for a notebook subject. The photograph view is new (`ImagePreview` neither zooms nor pans); the text side is the desk's own plain text view over one page's section, saved through `scheduleNoteSave` (plan 3, D2).
- Doubts are drawn from the review record against the note's text by quote; a doubt whose words are gone is settled.

### Placing (Stores)

- **New piece** follows Duplicate's precedent: the bytes are written first, the row records its starter, and `mintOpenings` lets `Document.load` bootstrap them, so the words enter the op log as the author's on this Mac and no new manuscript writer is added to tripwire 52's census. It asks `settledPosture` for `.startAPiece` first.
- **At the cursor** is `EditorCoordinator.applyCommandEdit`, the route Insert Footnote takes, reached by a new Insert command (`.maughamInsertCheckedPages`) the page view beside posts.
- The note-filing caller census (`test_filingAResearchNoteHasAKnownSetOfCallers`) gains its one new caller deliberately.
- Marker lines are stripped from text placed in the manuscript.

## Release

Paired: Mac + phone. No manifest schema bump is expected (an optional role value and optional inbox fields); the first plan verifies that against the manifest's decode before relying on it.

## Plans

Three, built in order, each re-derived against the code the one before it left (workflow rule 11):

1. **The set.** Scan Pages, the three fields, the inbox row, the notebook role, Make Notebook, filing. Useful alone: the existing conversation works on a notebook.
2. **The reader.** The roster member, the two passes, the briefing, ingest, progress, the skill's rewrite.
3. **The desk and placing.** The photograph view, doubts, confirm, the three destinations, Show Pages, help.

## Sweep

- `docs/constitution.md:92` links to a problem-map section, "Know the transcription says what the page says", that does not exist. Write it as part of plan 3, when it is true.
- `docs/roadmap.md:249` and `docs/problem-map.md:20` flip when the milestone ships.

## Decided (Denver, 2026-12-20)

1. **The reader is called Scribe**, for now.
2. **The check pass is always on.** It is the guard against the fabricated continuation the constitution records.
3. **Marker lines stay in the research note** (a visible `[[Page 3]]` line at the head of each page's text) and are stripped from anything placed in the manuscript.
4. **After placing as a new piece the transcription note stays in research** as the record of what the page said; the piece diverges from it as it is edited.
