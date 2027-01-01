# Import — area guide

Outside files: read, planned in rows on a sheet, written as Markdown or Fountain. Mac only, never MaughamCore. Reasons: `docs/superpowers/specs/2026-12-21-import-design.md`.

## Map

- `ImportSource.swift` — files, folders and zips as a flat list in memory; what was passed over, and why.
- `ImportedDocument.swift` — the value between readers and writers; losses and their sentences; `settlingBlanks`, the rule for possible scene breaks.
- `ImportXML.swift` — an XML part as values.
- `WordReader.swift` — a Word file.
- `WordPackage.swift` — the zip's parts, by name only.
- `WordStyles.swift` — what styles and numbering say.
- `WordWalk.swift` — walks the body.
- `FinalDraftXML.swift` — an `.fdx`.
- `ImportReaders.swift` — matches a file to its reader; limits one paragraph.
- `AttributedReader.swift` — RTF and `.doc`.
- `RTFSource.swift` — closes a cut-off RTF; strikes inserted and hidden text.
- `PhraseMatcher.swift` — many phrases, one pass.
- `CompoundFile.swift` — old Office's container; a `.doc`'s marks and asides.
- `FinalDraftBinary.swift` — an old `.fdr`; refuses what does not add up.
- `FinalDraftTitlePage.swift` — sorts either's title page.
- `PlainTextReader.swift` — encodings and wrapped lines.
- `WrittenText.swift` — what a writer answers; `TextPlacer` places comments and changes.
- `MarkdownWriter.swift` — a range of paragraphs as Markdown.
- `MarkdownInline.swift` — one block's marks, and guards on typed text.
- `ScriptTextWriter.swift` — the same as a Fountain script.
- `ScriptLineGuard.swift` — the mark a line of a known type needs, by reading it back.
- `ImportParts.swift` — where an unmarked file splits; chapter labels; titles.
- `ScriptShape.swift` — whether text looks like a script.
- `ImportedFile.swift` — a file read, cut and written.
- `ImportTarget.swift` — an open project as the plan sees it; what a kind holds.
- `ImportPlan.swift` — the value the sheet edits: rows, target, every choice.
- `ImportText.swift` — a written text as words.
- `ImportNotes.swift` — the notes comments and changes become; its limits.
- `ImportNames.swift` — what a person a file names is called.
- `ImportPieces.swift` — a project's pieces and all their notes.
- `ImportDuplicates.swift` — copies and drafts, and the rule.
- `ImportLanding.swift` — makes pieces, notes, pictures and originals; what a failure costs. A new project is reserved (`ProjectSessionRegistry.reserve`) until it is whole or in the Trash.
- `ImportRecord.swift` — what is still to do, on disk.
- `ImportDesk.swift` — the app's one sheet, its window and doors; which dropped files are texts.
- `ImportSheetModel.swift` — all the sheet does.
- `ImportShown.swift` — the list and headline as finished words.
- `ImportWords.swift` — sentences from numbers.
- `ImportSheet.swift` — draws it.
- `ImportPreview.swift` — the text to be written; Compare.
- `ImportSummary.swift` — progress and result.
- `ImportSheetModifier.swift` — the sheet on each window.

## Rules

- **Nothing is written to disk before the writer presses Import**, and a name from a file never becomes a path.
- **No word is lost untold.** Whatever does not come across as it was is an `ImportLoss`.
- **What a file costs to read is bounded**: its size, asked before it is read (`ImportSource.mostBytes`), then `ImportXML.Budget`; spend on whatever it can repeat by reference.
- **A reader records; it does not decide.** Scene breaks, part starts and titles stay as facts, so splitting loses nothing. A script's line types are roles (`ScriptLine`); only the writer adds Fountain's marks.
- **What text would read as is asked of Maugham's own parsers, never spelled again here.** `MarkdownInline` writes, reads back, and guards what nobody marked. New grammar goes in the awkward list in `ImportMarkdownWriterTests`.
- **The plan keeps a choice apart from a default** (`chosenForm`, `form`). Only defaults are worked out again (`settle`).
- **An edit writes again only the texts it changes** (`textVersion`). The sheet makes edits one at a time off the main actor; the plan has typing when it rests (`ImportSheetModel`).
- **One sheet for the whole app.** A new door asks `ImportDesk`. A row draws only what `ImportShown` worked out.
- **No invisible character is ever added to a manuscript.** It can stop a PDF compile.
- **A written paragraph is a manuscript paragraph**, exactly as `ParagraphParser` cuts the text. Notes anchor inside one.
- **A suggestion never adds, takes out, joins or splits a paragraph**: Revert can't undo it. Such a change is a comment with its words.
- **A name in a file is only typing.** Every note is signed through `ImportNames`.

## Recipes

- **A new loss:** a case in `ImportLoss.Kind`, its weight and sentence, added where it happens with the words it cost.

## Pointers

- What a manuscript supports: `Maugham/Resources/markdown-syntax.md`, ADR 0022 and ADR 0033.
