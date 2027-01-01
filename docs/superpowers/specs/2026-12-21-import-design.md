# Import: bringing existing work into Maugham — design

Date: 2026-12-21. Status: approved by Denver 2026-12-21 (§ Decided).
Evidence: a survey of real files on 2026-12-21: 51 Word files exported from Google Docs, eight distinct old Final Draft scripts, and a folder of old Word, RTF and text files.

**This repository is public.** No title, name or sentence from the surveyed files appears here, and none may appear in a test, a fixture or a commit message. Fixtures are synthetic. The real files are checked locally only.

## Why

A writer arriving at Maugham has years of work elsewhere: a Drive folder of stories, scripts in a dead format, several copies of the same draft. Today the only route is copy and paste, one document at a time. Nothing reads a Word file or a Final Draft file, and **Add Research File…** only attaches one.

## What the survey found

| Finding | What it means for the design |
|---|---|
| A Drive folder downloads as one zip of `.docx`, one per Google Doc, with each doc's last-modified date kept in the zip | Take the zip as it comes. No Google sign-in |
| Nearly all of them use no heading styles; the title, if any, is an ordinary first line | Splitting cannot rely on headings. The usual case is one file, one piece |
| About half of all paragraphs are blank spacers | Blank paragraphs are layout, not text |
| One doc is four titled parts, each after a section break, mixing notes, chapter plans, images and sample scenes | One file can hold several things with different destinations |
| Several prose files are scripts typed in a word processor, with no styles | "Prose or script?" is a question about the text, not the file type |
| Most of the old Mac files are also in Drive, exactly or as an earlier or later draft; some of one script's text exists in six files | Finding duplicates is a main feature, not a nicety |
| Drive changes characters in file names (`:` and `’` become `_`) and adds `(1)` | Prefer the title in the text where it matches the file name but for those characters |
| One old `.doc` is refused by macOS when read as Word, but read without naming the format comes back as thousands of words of binary noise, with no error | Never let the system guess a format |
| One `.rtf` was cut off mid-sentence and padded with filler bytes; closing its open groups recovers 3,375 words | Recover what is there, and say it was cut off |

## The principle

**Import shows the writer everything it found, asks where each thing goes, and says what it could not carry. It never guesses silently, and never changes anything already in a book.**

## Goals

1. Bring in many files at once: files, folders and zips, mixed.
2. Decide per piece: which project, manuscript or research, prose or script, or leave it out.
3. See duplicates and drafts of the same thing before importing them.
4. Old Final Draft (`.fdr`) and current Final Draft (`.fdx`) scripts arrive as Fountain with their line types intact.
5. Everything lost in conversion is told before Import is pressed.
6. The original file can always be found afterwards.

## Non-goals

- No sync with Google Docs and no re-import that updates a piece. This is a one-time move (Denver, 2026-12-21).
- No Google sign-in or Drive API.
- No Scrivener import (§ Decided).
- No Pages reader. The sheet says to export to Word.
- No Final Draft export. It is a separate job in the problem map; the mapping table here is what it would reverse.
- No phone work, no new MCP tool, no AI anywhere in the conversion.
- No fonts, colours, sizes or page layout.

## The constitution

Must-not #1's corollary covers *AI-reproduced* text, but one of its "violated if" lines reads "transcribed, OCR'd, **or imported** text flows into the manuscript without a per-instance writer confirmation". A file conversion is mechanical and reproduces nothing by inference. The sheet still meets the letter of the rule: the writer sees each piece and chooses it before anything is written. Plan 1 clarifies the line to "text reproduced by a model", in the same commit as the feature.

## What the writer sees

### Getting in

- **File ▸ Import…**, always enabled, and **Import…** on the welcome window. An open panel takes files, folders and zips, several at a time.
- Dropping importable files on the binder's manuscript section opens the same sheet with that project chosen. A drop on Research keeps today's meaning: attach the file.

### The sheet

A list on the left, a preview on the right.

Each row is one **piece**: its title (editable), word count, the file's date, and a destination:

| Destination | What it makes |
|---|---|
| **Manuscript** | A chapter, story or script in the chosen project |
| **Research** | A research note, with its images |
| **Leave out** | Nothing |

- **Into:** at the top, for the whole import: a new project (its kind and name asked here) or the open one. A row can be sent to a different open project from its menu.
- Several unrelated files default to a new **Collection**, each file its own story. One file with several chapters defaults to a **Novel**. One script defaults to a **Screenplay**.
- **Prose / Script** per row. Final Draft files are scripts. For anything else the sheet suggests one from the shape of the text and the writer decides. Script is offered only where the project can hold one: a Collection, or a new Screenplay holding just that script.
- **Splitting.** A file with parts shows as a group of rows. Parts come from a page or section break followed by a Title, from top-level headings, or from lines that are only a chapter label ("Chapter 7", "Part Two"). **Join with Above** and **Split Here** (at the preview's cursor) correct it. A file with no such marks is one row.
- **The preview** shows the text as it will be written.
- Selecting several rows sets their destination together.

### Duplicates

Rows that hold the same text are grouped, exact copies and drafts alike:

- **Same text as "…"**: the newest is kept and the others start as Leave out. The writer can change any of them.
- **Another draft of "…"**: says how much is shared ("nearly all of this is in …"). **All drafts stay ticked**, because which draft is wanted is the writer's call and leaving one out unasked would lose words. **Keep Newest** and **Compare** are offered on the group. A project can hold both, or a draft can go to Research.
- The check also covers the manuscript pieces already in the chosen project, so importing twice is noticed.

### What won't come across

Each row that loses something has a line saying what, in counts: "2 text boxes, 1 drawing left out", "Colour and fonts not kept", "This file was cut off; the last line is incomplete". A file that cannot be read is listed with the reason and has no destination. It never blocks the others.

### Import

Import is one act. When it finishes, the project opens and a summary says what was made, what was left out and what could not be read. Imported pieces go at the end of the manuscript, in the sheet's order.

**The originals** go in a research group, **Imported files, 21 December 2026**, one per source file that made at least one piece. Each piece is linked to its original. A checkbox, on by default, turns this off for the import; the sheet shows the total size beside it, since image-heavy files are large.

## How text is converted

### Word, RTF and text → Markdown

| In the file | In Maugham |
|---|---|
| Blank paragraphs between paragraphs | Dropped; paragraphs are separated once |
| A run of blank paragraphs clearly longer than the file's usual spacing | Told in the preview as a possible scene break; written as `---` only if the writer accepts it for that piece |
| A line holding only dashes, asterisks or hashes, of any kind and length | A scene break |
| Heading 1–6 | `#`–`######`; a part's own Title or heading becomes the piece's title and is not repeated in the text |
| Bold, italic, strikethrough | `**`, `*`, `~~`, with spaces moved outside the marks |
| Underline | Italic, and told |
| Line break inside a paragraph | A hard break |
| Double spaces after a full stop, non-breaking spaces | Both are kept. A narrow non-breaking space is made the usual width, and told: the default book font has none, and the PDF would show no space at all. In a script both kinds become ordinary, and told, since Fountain knows a heading by one (amended 2027-01-01, #175) |
| Lists, tables, footnotes, links | The Markdown the manuscript already supports (ADR 0033); a table that would be far larger written than its words is written as paragraphs, and told |
| Images | In a research note, beside the text. In the manuscript, the existing whole-line image form |
| Page headers and footers, text boxes, drawings | Left out and told |
| Text that would read as Markdown (`*`, `_`, `#` at a line's start, `[[`) | Kept as text. `*`, `_`, `~`, `` ` `` and `\` are escaped, and the backslash is not shown. The app hides a backslash before those five only, so a `#` or `>` at a line's start, or a `[[`, takes a backslash that is shown (in a script it is not, at the start of a line). A typed list mark (`-`, `1.`) is held by a no-break space after it instead. The piece's report counts both |

Quotes and dashes are kept exactly as typed. Smart typography is for typing, not for rewriting old work.

### Comments and suggestions (Word and Google Docs)

- A comment on manuscript text becomes a note in To resolve, anchored to its words and under the commenter's name. Replies follow in the same note. Resolved comments are left out and counted.
- A comment on text going to Research is listed at the end of the note with the words it was about.
- A tracked change not yet accepted becomes a suggestion, with the original text in the manuscript. The writer accepts or rejects it as any other. Changes whose words overlap are one suggestion. One that adds, takes out, joins or splits paragraphs is a comment with its words, since Revert could not undo it as a suggestion, and the row says so. Where there are so many that placing them would take seconds, in one paragraph or in the file, the paragraphs past the limit keep their original text and the changes are told.

A note made this way is written by the writer's own Mac, so its author is a **name**, never an identity: it must not read as a person admitted to the book. Plan 1 verifies that a display name with no collaborator id is shown that way before relying on it.

### Final Draft → Fountain

| Final Draft | Fountain |
|---|---|
| Scene heading | As is if Fountain would read it as one; otherwise forced with `.` |
| Action | As is; forced with `!` where it would read as something else |
| Character | As is if it reads as one; otherwise forced with `@` |
| Dialogue, Parenthetical | As is. A blank line inside dialogue is held with two spaces |
| Transition | As is, or forced with `>` |
| Shot | A forced scene heading, and told |
| General | Action |
| Title page | Fountain title page fields. Unfilled template text is dropped. Its title is the piece's |
| Scene numbers, dual dialogue, notes (`.fdx`) | `#4A#`, `^`, and notes in To resolve |
| A type of the writer's own (`.fdx`) | The built-in type it paginates as; with none, action, and told |
| Revision colours, page locks, cast lists | Left out and told |

**The guard:** after writing the Fountain, the importer reads it back with `FountainTokenizer` and compares every line's type with the source. A line that differs gets a forcing mark; one that still differs is told. This matters because comic scripts use scene headings such as "Page 1", which Fountain does not recognise unforced.

Where a script is written as prose (the project holds none, it goes to Research, or the writer asks), each line is a paragraph of its own, names are in capitals, and the row says so.

A script typed in a word processor has no line types to carry. It is written as it stands and Fountain's own rules read it.

## Reading old `.fdr` files

What follows was worked out from the surveyed files. Plan 2 then found that the text is written by Paige, a text engine whose source is public (github.com/nmatavka/Hermes-Paige, LGPL; `PAIGE.H`, `PGWRITE.C`, `PGREAD.C`), and its keys, number packing and field order agree with every file. Checked on eight scripts, two of which have a Final Draft RTF export of a nearby draft: every paragraph the two versions share (401 and 647) had the same line type in both, with no exceptions.

The file is binary but mostly ASCII. A text in it is a series of blocks: a 4-digit hex tag, an 8-digit hex length, an 8-digit hex count, then that length of bytes, the last of them `03`. A text starts with tag `FFFF`, holding `01` `77AA` `03`, and ends with `FFFE`.

- **Two layouts.** One starts with a 4-byte offset, which is where the script starts, and `FDpG`. The other starts with `FD` four times; from byte 8 it is a chain of records, each eight bytes of `FF`, a 4-byte length and that many bytes: the program's name, the script with its headers, the title page.
- **Numbers** are `01` (short) or `02` (long) and hex digits. `81` and `82` mean the same number as before, and `C1` and `C2` the same as many times as the next byte says. So a run is not always `02`…`01`….
- **Tag `0000`** has the version and then the kind of computer; a Mac's has nought in the bits `0FFFFF00`. Any other is refused, since its text would not be Mac Roman.

- **Tag `0002`, the text.** Its two 8-digit fields are length and offset; then `00`, a hex length, a comma, and that many bytes of Mac Roman. Offset 0 starts a new stream. The first stream is the script. Later ones are headers and the title page. Paragraphs end with CR; LF is a line break inside one.
- **Tag `0005`, the paragraph runs.** Pairs of offset and style number. The last marks the end, two past the last character.
- **Tag `0007`, the paragraph styles**, in number order. The first nine (0–8) are the built-in types: 1 General, 2 Scene Heading, 3 Action, 4 Character, 5 Parenthetical, 6 Dialogue, 7 Transition, 8 Shot. A later style begins with a negative number naming the built-in it is based on (`-4` is Character). **Style numbers differ between files**, so the number alone means nothing without this table.
- **Tag `0004`, the character runs**, in the same pairs, over **tag `0006`, the character styles**: one number, then 77 for each style. The ninth is the line type, as in `0007`; the 40th to 71st are 32 looks, on when not 0: bold, italic, underline, then the 12th struck out, the 16th all capitals and the 30th Final Draft's spelling mark. In every surveyed file all capitals is on for the built-in Scene Heading, Character, Transition and Shot, as in the RTF exports, which fixes the place of the 32. **No surveyed file has bold, italic or underline**, so their order in the 32 rests on Paige's source.
- **Paragraph styles** are 37 numbers each, and four more for each tab stop. The first is how the line is set: 0 left, 1 centred, 2 right, 3 full. The third is the line type. On every title page at hand the form's lines are centred and its address is at the left.
- **Something set in the line** is a style whose 38th number is not 0, over two characters, `[]`. In headers it is the page number.
- **Seven of the nine copies are cut off** at a multiple of 4,096 bytes and filled with `FF`. Their scripts are whole; a title page or a header may be gone, and the row says so.

**Refuse, never guess.** A file is read only if all of these hold; otherwise the row says Maugham can't read this Final Draft file and suggests opening it in Final Draft and saving as `.fdx`:

1. The script's text blocks join with no gap or overlap, and each is as long as it says.
2. Each run table holds as many runs as its header says, in rising order, ending at the end of the text; and no line has two styles.
3. Every style number used is in the table and leads to a built-in type.

## How it is built

- **`Maugham/Import/`**, Mac only, with its own `AREA.md`. The phone never imports, so nothing goes in MaughamCore (tripwire 19 applies to what both touch).
- **Readers** turn bytes into one value type, `ImportedDocument`: parts, paragraphs with a role and styled runs, images, comments, tracked changes, and a list of losses. Pure, no stores. One per format: Word (`ZipArchive` + `ImportXML`), FDX (`ImportXML`), FDR, plain text and Markdown, Fountain, and one over `NSAttributedString` for `.doc` and `.rtf`.
- The `NSAttributedString` reader **always names the document type**. It never lets the system detect one.
- **Writers** turn an `ImportedDocument` into Markdown or Fountain. Pure.
- **`ImportPlan`**, pure: the rows, their destinations, splits, duplicates and defaults. The sheet edits this value and nothing else, so every rule above is testable without a window.
- **Landing** uses the routes that exist. Manuscript pieces go through the *piece holding text* route (`addPieceHolding`, widened to take a format), whose one door is `Document.load`, so the words enter the op log as the author's on this Mac and tripwire 52's writers are unchanged. It asks `.startAPiece` first, as New Piece does. Comments go through `Document.addAnnotation` once the piece is loaded. Research goes through `createResearchNote` and `createResearchAsset`; the note-filing census gains its caller deliberately.
- **Duplicates** use `ShingleMatcher` over the text with quotes, case and spacing evened out. Overlap alone cannot tell a copy from an excerpt, so a pair is judged on the share of each text found in the other.
- **Size.** A file's size is asked before it is read, against what the reader of its kind takes, and what one sheet holds together is bounded by what a zip may unpack to; whatever is passed over is listed with the reason (#175).
- **Untrusted input.** Zips are read through `ZipArchive`, which already refuses unsafe names and oversized entries. Entry names are never used as paths; every file name is minted from the title. XML is read by `ImportXML`, over `XMLParser`: `XMLDocument` drops a text node that is only spaces, which glues two words together, and ends the process on deep nesting. It refuses a file with a DTD or nested past its cap, follows no external reference, and spends a budget shared by the whole file: one that would cost more memory or time than any book is refused, not cut short. Nested zips are not opened.
- **Failure.** A new project is built whole or not at all: if landing fails part way, it goes to the Trash and the sheet stays open. In an existing project, pieces already made stay and the summary names what was not. Retrying offers only the rest.

## Tests

- Synthetic `.docx`, `.fdx` and `.fdr` fixtures built by the tests. The `.fdr` builder writes the block format above, so each refusal has a file that provokes it.
- A round trip for every line type through the Fountain guard, including headings Fountain does not recognise.
- A `.doc` that is not one must give an error and never text.
- A property test: every word in the source is in the output, or is counted in its losses.
- **A local check over the real files**, run from a path given by hand and never committed. It prints counts only.

## Release

Mac and phone together: the import is the Mac's, but a script's backslash before a typed mark is hidden on the phone only by a phone app that knows it. No schema change.

## Plans

1. **The sheet, and everything but Final Draft.** Word, RTF, text, Markdown and Fountain; zips and folders; duplicates; comments and suggestions; the originals; help; the constitution line.
2. **Final Draft.** `.fdr`, `.fdx`, the Fountain guard. Re-derived against plan 1's built code (workflow rule 11).

## Sweep

- `docs/roadmap.md` calls FDX "Final Draft binary format". FDX is XML; FDR is the binary one. Correct it in plan 2, splitting import from export.
- `docs/problem-map.md`: "Meet the industry's format when it's demanded" moves to partly served, and a new job is added: *bring the work I already have*.

## Decided (Denver, 2026-12-21)

1. **No Scrivener import** for now.
2. **Exact copies start as Leave out; different drafts all stay ticked.**
3. **`.fdx` is built without a script of the writer's own**, as none is to hand. Plan 2 says in the help that it is new, and asks for a file that fails. *(Corrected 2026-12-22: this said synthetic files alone. The tests' files are synthetic, but the reader was also checked locally on 64 public files: some written by Final Draft, some by other apps, some made by hand as samples.)*
