# Import plan 1: the sheet, and everything but Final Draft

> **For agentic workers:** implement task-by-task, one commit per task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** File ▸ Import… takes Word, RTF, `.doc`, text, Markdown and Fountain files, folders and zips; shows what was found, with duplicates grouped; and lands each piece where the writer says.

**Spec:** `docs/superpowers/specs/2026-12-21-import-design.md`. Read it whole before any task. This plan gives contracts and does not restate the spec's tables: a conversion rule lives there.

**Next:** plan 2 (Final Draft) is written against this plan's built code, not before.

## Facts verified on 2026-12-21 (main `3a6f428dc`)

- `ZipArchive.decode(_:)` returns `[String: Data]`: no dates, no order, and **one bad entry throws the whole archive away**. It refuses unsafe names, duplicates, ZIP64, encryption, and entries over 512 MB. It has no limit on the total.
- `ProjectStore.addPieceHolding(_:title:linkedTo:)` always makes Markdown. `addLoosePiece` and `addStructureItem` beneath it already take a format and `holding:`.
- `TripwireGrepTests.addPieceHoldingCallers` names one caller and says a second, "an import" by name, is a decision to be made there with its reason. This plan makes it (D1).
- `test_filingAResearchNoteHasAKnownSetOfCallers` lists the callers of `createResearchNote(`.
- `ProjectFactory` starts a Novel with an empty "Chapter 1", a Screenplay with an empty "Scene 1", a Short Story with an empty `story.md`. A Collection starts empty.
- `ProjectSessionRegistry.acquire(_:as:open:)` with `.reader` opens or joins a project's session with no window; each lease is owed one `release`.
- `Document.addReviewerAnnotation(kind:paragraphId:span:body:suggestedText:authorName:…)` stamps a human display name and no collaborator id. To resolve files such a note under **Others**, or **Mine** when the name equals `UserPreferences.collaboratorDisplayName` (`AnnotationOwnership.isOwn`). So an imported comment reads as its commenter's, never as an admitted person's.
- `addAnnotation(announcing:)`: a caller adding many notes passes `false` and announces once.
- An image reaches a manuscript through `FigureIngest.importImage`, which makes a figure and answers the path its line writes; a research note's image goes through `ImagePasteHandler.saveAndReferenceData`.
- `NSAttributedString`/`textutil` given a damaged `.doc` with no type named returns the raw bytes as text, with no error. With the type named it refuses.
- A cut-off RTF is refused until its open groups are closed; closing them reads everything up to the cut.

## Decisions

- **D1: import may call `addPieceHolding`.** The words come from the writer's own file by a mechanical conversion, and the writer chose that piece in the sheet. The census gains `ImportLanding.swift`, with this reason. MCP gets no route to it.
- **D2: "Same text" means equal**, after evening out only spacing and the style of quotes. A difference in one word, in case or in punctuation is a **draft**, and a draft is never unticked by default.
- **D3: a new project is made with its first piece in it**, so no empty "Chapter 1" is left behind. The factory takes the first document's title and bytes; with neither, its output is byte-for-byte today's.
- **D4: nothing is written before Import is pressed.** Reading, splitting and comparing are all in memory.
- **D5: reading runs off the main actor**, and the sheet fills as files are read. Closing the sheet cancels it.
- **D6: total unpacked size is capped at 2 GB per zip.** Past it the zip is refused with the reason.

## Global constraints

- Worktree `/Users/denver/src/Maugham-import`, branch `claude/import-p1`. Commit per task. Never push, merge or tag.
- **The repository is public.** No title, name or sentence from Denver's files in code, tests, fixtures, comments, commit messages or reports. Fixtures are built by the tests from invented text. Reports on the real files give counts only.
- Before editing a path, read its area guide (CLAUDE.md, "Per-area pointers").
- Failing test first; see it fail for the stated reason; then fix. **Every negative assertion gets the disable experiment**: remove the guard, watch the test fail, restore it, quote the output.
- **Gates run in the FOREGROUND as one command with a 600000 ms timeout, and you wait.** `./scripts/test.sh only <Class> …` while iterating, `./scripts/test.sh` before you report. Never a bare `xcodebuild` or `swift test`, never `run_in_background`.
- `./gen.sh` after adding any source or test file.
- `AREA.md` files and CLAUDE.md have word ceilings (`DocBudgetTests`).
- No test presses a mounted control and waits (tripwire 33), opens a real panel, or touches the general pasteboard (tripwire 60). Temp files go through `TestTemp`.
- A census you trip is edited with its reason, never loosened.
- New files go in `Maugham/Import/` and `MaughamTests/Import/`. Nothing goes in MaughamCore.

## Review focus (whole branch)

1. **No word is lost untold.** Every word in a source is in the output or counted in its losses, for every reader.
2. Nothing in an existing piece or note changes, whatever fails and whenever.
3. A name from a zip, a file or an XML part never becomes a path. Every name is minted from a title.
4. The same import twice makes no second copy unasked: the sheet notices the first.
5. An import into a project the writer may not start pieces in is refused before anything is written.
6. A session lease is released on every path, the thrown ones included.

---

### Task 1: What was dropped, as a list of files — sonnet

**Files:** `Maugham/Publish/ZipArchive.swift`; create `Maugham/Import/ImportSource.swift`; tests `ZipArchiveListingTests`, `ImportSourceTests`.

Contract:
- `ZipArchive` gains a listing read: entries in archive order, each with name, modified date (from the DOS fields; nil when unset) and either its data or its own `ReadError`. One bad entry no longer costs the others. `decode` keeps its behaviour and its tests. The total cap (D6) is checked from the directory's sizes before inflating.
- `ImportSource.expand(_ urls: [URL])` answers `[ImportFile]` (display name, date, bytes, the top-level item it came from) and a list of what was passed over, with reasons.
- Folders are walked with the hidden-file rule the repo already uses (`DotfileScan`). `__MACOSX`, `.DS_Store`, `~$…` lock files and symlinks are skipped without a word; an unknown type is listed as one Maugham can't read. A zip in a zip is listed, not opened. A `.gdoc` says it is only a link, and to download the doc as Word.
- A Maugham project folder is refused with "Open it instead".
- Two files of one name stay two files.

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (cap, unsafe name, per-entry failure) · [ ] `test.sh` · [ ] Commit

### Task 2: The document in the middle, and Markdown out — opus

**Files:** create `Maugham/Import/ImportedDocument.swift`, `MarkdownWriter.swift`, `Maugham/Import/AREA.md`; tests `ImportMarkdownWriterTests`.

Contract:
- `ImportedDocument`, a `Sendable` value: parts (title, how it was marked); paragraphs with a role (body, heading level, list item, quote, scene break, table, image) and styled runs; comments and tracked changes anchored to runs; images by id; and `losses`, each a kind and a count. Plan 2 adds line types for scripts: leave the role an enum it can extend, and build nothing for it now.
- `MarkdownWriter` turns one part into text plus a map from each comment and change to its place in that text. Pure. The rules are the spec's "Word, RTF and text → Markdown" table, all of them.
- **Round trip:** the written text, read back by `MarkdownBlockParser` and the inline scanner, gives the same paragraphs, emphasis and characters. Cover: emphasis that starts or ends on a space; adjacent runs of different emphasis; emphasis across a line break; a typed `*`, `_`, `#`, `>`, `-`, `1.`, `[[`, a figure-like or citation-like line, and a backslash; a paragraph that is only punctuation.
- A paragraph never merges with the next, and never splits, except at a break in the source.

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (escaping, space-hoisting) · [ ] `test.sh` · [ ] Commit

### Task 3: Read Word files — opus

**Files:** create `Maugham/Import/WordReader.swift` and the files beside it, `ImportXML.swift`; tests `WordReaderTests`, with a fixture builder over `ZipArchive.encode`.

Contract:
- Reads `document.xml`, `styles.xml`, `numbering.xml`, `footnotes.xml`, `comments.xml` and `commentsExtended.xml`, and relationships, through `ImportXML` (`XMLParser`, depth capped, any DTD refused, external entities never loaded), because `XMLDocument` loses a run that is only a space and crashes on deep nesting. A missing optional part is not an error.
- Headings and Title are found by style **id and name and outline level**, since names are localised. Emphasis inherits through a paragraph's and a run's style, and `w:val="0"` turns it off.
- Lists follow `numPr` to bullet or number. Tables become the pipe form where they can and are told where they can't (merged cells, tables in tables).
- Tracked changes: the text is the **original** (deletions in, insertions out), with each change recorded. Moves count as both.
- Comments: author, date, text, replies, resolved.
- Text in text boxes, headers, footers and drawings is counted as a loss, never dropped without a word. Field codes give their shown text only.
- Google Docs' own habits are fixtures: a blank paragraph between every two; a section break then a Title for each tab; no styles at all.
- Parts start at a Title after a page or section break; in a file with none, at each heading of the shallowest level that comes at least twice, so a level that comes once never splits a file. Any other page or section break is a possible scene break. Text before the first part is a part of its own.
- A `.docx` that is a zip but no Word file, or whose XML won't parse, is a refusal with a reason.

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (`val="0"`, insertion left out) · [ ] `test.sh` · [ ] Commit

### Task 4: Read RTF, old Word, text, Markdown and Fountain — sonnet

**Files:** create `Maugham/Import/AttributedReader.swift`, `PlainTextReader.swift`, `ImportReaders.swift` (the one place a file is matched to a reader); tests beside.

Contract:
- `ImportReaders.read(_ file: ImportFile)` answers a document or a refusal. It goes by content first (zip, OLE and RTF signatures), then by extension; a `.doc` that is really RTF reads as RTF.
- `.doc` and `.rtf` go through `NSAttributedString` **with the document type always named**. Census: no call in `Maugham/Import/` reads one without it; planted offender; control.
- A cut-off RTF (open groups at the end, filler bytes) has its groups closed and is read, with the loss "This file was cut off". An RTF that still won't read is a refusal.
- Text encodings: UTF-8 and UTF-16 by mark or validity, else Mac Roman when line ends are CR alone, else Windows-1252. Pin curly quotes and a dash in each. CR, LF and CRLF all end lines. A text file hard-wrapped at a steady width has its lines joined, and says so; verse and scripts do not look like that, and a test shows it.
- Markdown and Fountain pass through untouched but for line ends.
- A `.verbatim` paragraph holds no blank line, so a passed-through file is cut at its blank lines; Fountain's held blanks (two spaces) stay inside a paragraph. Joining the paragraphs gives the file back.
- A file with no extension that no signature or encoding explains is a refusal, not noise. A `.pages` folder arrives with no bytes and is answered from its name.
- `.pages` names Export to Word. `.fdr` and `.fdx` say Final Draft files are not read **yet** (plan 2 removes this).

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (type named, wrap detector) · [ ] `test.sh` · [ ] Commit

### Task 5: The plan the sheet edits — opus

**Files:** create `Maugham/Import/ImportPlan.swift`; tests `ImportPlanTests`.

Contract:
- `ImportPlan`: a value holding the rows, the target (a new project's kind and name, or an open project) and every edit: `setDestination`, `setForm` (prose or script), `rename`, `split(row:at:)`, `joinWithAbove`. The sheet changes nothing else. Joining what was split gives back the same text exactly.
- Splitting and titles follow the spec. A chapter label is a line that is **only** a label ("Chapter 7", "Part Two", a number word), and at least two must be found before a file splits on them. A first line is taken as the title only where it matches the file name (allowing for Drive's changed characters and `(1)`) or is styled as one; then it is not repeated in the text. Otherwise the title is the file name, tidied.
- Default target and destinations follow the spec. Rows with nothing in them start as Leave out.
- `suggestsScript`: judged on shape (scene headings; short capitalised lines followed by speech; "Page N"/"Panel N"). It only suggests. False on prose with dialogue, on verse, on an outline: pin each.
- **A row marked Script is written as plain script text**, not through `MarkdownWriter`, which would escape it: a second pure writer, `ScriptTextWriter`, gives each paragraph as typed, keeps blank lines as the source had them, writes emphasis as Fountain's, and answers the same `WrittenText`. Plan 2 replaces how lines are told apart, not this route.
- Parts come from `startsPart`. A title paragraph stays in its part's range, so a piece that takes it as a title starts one paragraph later.
- The kinds a script row may go to are asked by capability, never by comparing `ProjectType` (tripwire 55).

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (two-label rule, title not repeated) · [ ] `test.sh` · [ ] Commit

### Task 6: Copies and drafts — sonnet

**Files:** create `Maugham/Import/ImportDuplicates.swift`; tests `ImportDuplicatesTests`.

Contract:
- Groups rows by D2. The newest copy by date is kept; with no dates, the first in the list. Only copies start as Leave out.
- Drafts use `ShingleMatcher` sets, judged on the share of **each** side found in the other, so an excerpt reads as "nearly all of this is in …" on its own row and not as a copy. The threshold is a named constant with its reason. Texts too short to judge are never called drafts.
- Manuscript pieces already in the target project take part, read through the derived route (tripwire 20). Changing the target asks again.
- 200 files of 5,000 words are compared in under two seconds, off the main actor. Measure it and quote the time.
- Regrouping after a split, join or rename keeps the writer's own ticks.

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (one word's difference; one-way share) · [ ] `test.sh` · [ ] Commit

### Task 7: Landing the pieces — opus

**Files:** create `Maugham/Import/ImportLanding.swift`; `Maugham/Stores/ProjectStore+Structure.swift` (`addPieceHolding` takes a format, default Markdown), `ProjectFactory.swift` (D3); `TripwireGrepTests` (both censuses, D1); tests `ImportLandingTests`.

Contract:
- `ImportLanding.land(_ plan:…)` answers a report: made, left out, failed with reasons. The sheet and the tests call the same function.
- An open project: `StartAPieceDoor.admits` once, before anything is written; research rows ask what filing a note asks today. A new project: built through the factory, then its session borrowed as a `.reader` and released on every path. If a piece fails, the whole new project goes to the Trash and the error says so.
- In an existing project a failed piece leaves the others standing, and a retry offers only the failed ones.
- Pieces land in the sheet's order at the end of the manuscript. After landing, each piece's **derived** text (not only its `.md`) equals the writer's output, and its lines are sealed by the author key.
- `imagePath` must hold no space and no `)`, or the writer counts the image as lost: the landing gives it a path that has neither.
- Research rows become notes with their images beside them. Manuscript images become figures through the existing route; where the project's kind has none, the image goes to research and is told.
- Originals: one group per import, one file per source that made a piece, each piece linked to its own. A Drive zip gives the Word file inside it, not the zip. Off when the writer turned it off.
- Titles that collide are stepped by the existing creation verbs, not here.

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (posture door, Trash on failure, lease release) · [ ] `test.sh` · [ ] Commit

### Task 8: Comments and suggestions — opus

**Files:** `ImportLanding.swift`; create `Maugham/Import/ImportNotes.swift`; tests `ImportNotesTests`.

Contract:
- Runs once a piece is loaded. Each comment becomes `addReviewerAnnotation(kind: .comment)` with a `SpanAnchor` from the writer's map, the commenter's name, replies in the body. A comment over several paragraphs anchors to the first and quotes its start.
- A tracked change inside one paragraph becomes a suggested change on its span; accepting it gives the changed text, rejecting it leaves the original. Prove both by accepting and rejecting, not by reading the op.
- **First find out whether a suggestion can add or remove a whole paragraph** (`SuggestionSplice.isWholeParagraphGrain`, `planAccept`). If it can't, such a change becomes a comment quoting the text, and the row's losses say so. Report which.
- One comment or change can have several entries in `WrittenText`, one per written paragraph. Use `anchor(_:in:)` for `.replace`, and no span where `isWhole` is true. A replacement's text may hold a blank line, making two paragraphs of one.
- Notes are announced once per piece. A note that will not anchor is kept as a whole-piece note, never dropped.
- For a research row, comments are listed at the end of the note with the words they were about.
- Pin: a comment by a stranger's name is filed under Others, is not drawn as an admitted person, and the writer can resolve it.

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (anchor fallback) · [ ] `test.sh` · [ ] Commit

### Task 9: The sheet and its doors — opus

**Files:** create `Maugham/Import/ImportSheet.swift`, `ImportSheetModel.swift`; `MaughamApp.swift` (File menu after Open Recent, `WelcomeHost`), `Views/WelcomeView.swift`, `Models/MaughamNotifications.swift`, `Views/ProjectWindow.swift`, the binder's file-drop site; tests `ImportSheetModelTests`, and the drop's classification tests.

Contract:
- **File ▸ Import…** always enabled: the key project window presents the sheet with its project chosen; with none in front the welcome window does. Read `MaughamEvent`'s scope rules first; one press shows one sheet, never one per window.
- The open panel's configuration is a plain value struct with a test. `.fdr` and `.fdx` are choosable, so the writer is told why they aren't read yet.
- The sheet follows the spec: list, preview, destination, prose or script, group headers for copies and drafts, losses under each row, Into at the top, the originals' checkbox with its size. The preview shows the text that will be written, not a rendering of the source. **Compare** shows two rows' texts side by side and changes nothing.
- Every action reachable by keyboard; every row and state has an accessibility label. Rows inside a sidebar-style list use buttons, not tap gestures (tripwire 9).
- Import shows progress by piece and can't be pressed twice. Afterwards the project opens and is in Recents, and a summary lists made, left out and failed.
- A file dropped on the binder's **manuscript** section opens the sheet; a drop on Research is unchanged. A dropped image keeps today's meaning in both.
- After the `ProjectWindow.body` change, run a local Release build (CLAUDE.md).

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (double press; one sheet) · [ ] `test.sh`, Release build · [ ] Commit

### Task 10: The real files, the help, the sweep — sonnet

**Files:** create `MaughamTests/Import/ImportCorpusTests.swift`, `docs/guide/importing.md` with its `index.json` entry; `docs/constitution.md`, `docs/problem-map.md`, `docs/roadmap.md`, `docs/INDEX.md`, CLAUDE.md's area table; the draft release note.

Contract:
- `ImportCorpusTests` reads a folder named by an environment variable and **skips** when it is unset. For each file it prints a number, the format, words in, words out, words told as lost, rows, and the groups by size. It never prints a name or a line. It asserts words in = words out + told, no refusal without a reason, and no reader over two seconds.
- Run it on Denver's files. Any shortfall is a finding: fix it with an invented fixture that has the same shape, and report counts only.
- The help says how to get a folder out of Google Drive, what carries over and what does not, and where the originals go. It describes what ships: Final Draft is not in it until plan 2.
- The constitution line is clarified as the spec says, in this commit.

- [ ] Corpus test · [ ] Run and fix · [ ] Docs · [ ] `./scripts/test.sh full` · [ ] Commit

---

## After the tasks

1. Whole-branch review of the full diff against Review focus, by a reviewer given the diff and the spec only.
2. Fix wave, then `./scripts/test.sh full`.
3. Denver's hand test: import the Drive zips and the old Mac folder into a new Collection; check the groups of copies and drafts; open three pieces; quit and relaunch; find an original from its piece.
4. Write plan 2 against the built code.
