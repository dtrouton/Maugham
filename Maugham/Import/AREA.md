# Import — area guide

Outside files: dropped, read into one value, planned in rows, written as Markdown or Fountain. Mac only, so nothing here belongs in MaughamCore. Rules and reasons: `docs/superpowers/specs/2026-12-21-import-design.md`.

## Map

Every file in `Maugham/Import/` appears once.

- `ImportSource.swift` — files, folders and zips as a flat list of files in memory, and what was passed over with its reason.
- `ImportedDocument.swift` — the value every reader fills in and every writer reads: paragraphs, runs, losses and the rest; `settlingBlanks`, the one rule for a possible scene break.
- `ImportXML.swift` — an XML part as values, safe on a small stack.
- `WordReader.swift` — a Word file to a document; its words and its comments.
- `WordPackage.swift` — the zip's parts and what each refers to, by name only.
- `WordStyles.swift` — what styles and numbering say.
- `WordWalk.swift` — walks the body.
- `ImportReaders.swift` — matches a file to its reader; limits one paragraph.
- `AttributedReader.swift` — RTF and `.doc`, the document type always named.
- `RTFSource.swift` — a cut-off RTF closed; what the system drops, counted.
- `PhraseMatcher.swift` — many phrases, one pass.
- `CompoundFile.swift` — old Office's container; a `.doc`'s text outside its body.
- `PlainTextReader.swift` — encodings and wrapped lines; Markdown and Fountain passed through.
- `WrittenText.swift` — what a writer answers; `TextPlacer`, which places comments and tracked changes for both, and joins changes that can't be accepted apart.
- `MarkdownWriter.swift` — a range of paragraphs as Markdown.
- `MarkdownInline.swift` — one block's breaks, links, emphasis, and guards on typed text.
- `ScriptTextWriter.swift` — the same range as a Fountain script, line by line.
- `ImportParts.swift` — where a file splits when its reader marked nothing; chapter labels; titles.
- `ScriptShape.swift` — whether text is laid out as a script.
- `ImportedFile.swift` — a file read, cut and written, ready for the plan. The long work, off the main actor.
- `ImportTarget.swift` — an open project as the plan sees it; what a kind holds.
- `ImportPlan.swift` — the value the sheet edits: rows, target, every choice.
- `ImportText.swift` — a written text as words and what else it holds.
- `ImportNotes.swift` — the notes comments and changes become; the list at the end of a research note; its limits.
- `ImportNames.swift` — what a person a file names is called.
- `ImportPieces.swift` — a project's pieces and every note they were given, read from history.
- `ImportDuplicates.swift` — copies and drafts; the rule is its doc comment.
- `ImportLanding.swift` — makes the pieces, notes, pictures and originals; the only file here that writes. What fails first and what it costs: its doc comment.

## Rules

- **Nothing is written to disk before the writer presses Import**, and a name from a file never becomes a path.
- **No word is lost untold.** Whatever does not come across as it was is an `ImportLoss`.
- **What a file costs to read is bounded** (`ImportXML.Budget`); spend on whatever it can repeat by reference.
- **A reader records; it does not decide.** Scene breaks, part starts and titles stay as facts, so splitting loses nothing.
- **What text would read as is asked of Maugham's own parsers, never spelled again here.** `MarkdownInline` writes, reads back, and guards what nobody marked. New grammar goes in the awkward list in `ImportMarkdownWriterTests`.
- **The plan keeps a choice apart from a default** (`chosenForm`, `form`). Defaults are worked out again in `settle`; a choice is never overwritten.
- **An edit writes again only the texts it changes** (`textVersion`); typing a title writes none.
- **No invisible character is ever added to a manuscript.** It can stop a PDF compile.
- **A written paragraph is a manuscript paragraph**, exactly as `ParagraphParser` cuts the text. Notes anchor inside one.
- **A suggestion never adds, takes out, joins or splits a paragraph**: Revert can't undo it. Such a change is a comment with its words.
- **A name in a file is only typing.** Every note is signed through `ImportNames`.

## Recipes

- **A new loss:** a case in `ImportLoss.Kind`, added where it happens, with the words it cost when there are any.

## Pointers

- What a manuscript supports: `Maugham/Resources/markdown-syntax.md`, ADR 0022 and ADR 0033.
