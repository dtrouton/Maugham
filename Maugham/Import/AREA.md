# Import — area guide

Bringing files from elsewhere into a project: what was dropped, read into one value, written as Markdown. Mac only; the phone never imports, so nothing here belongs in MaughamCore. The conversion rules and the reasons are the design, `docs/superpowers/specs/2026-12-21-import-design.md`.

## Map

Every file in `Maugham/Import/` appears once.

- `ImportSource.swift` — files, folders and zips as a flat list of files in memory, and what was passed over with its reason.
- `ImportedDocument.swift` — the value every reader fills in and every writer reads: paragraphs, runs, parts, footnotes, images, comments, changes, losses; `settlingBlanks`, the one rule for a possible scene break.
- `ImportXML.swift` — an XML part as a tree of values, safe on a small stack; for any format kept in XML.
- `WordReader.swift` — a Word file to a document; its words and its comments.
- `WordPackage.swift` — the zip's parts and what each refers to, by name only.
- `WordStyles.swift` — what styles and list numbering say.
- `WordWalk.swift` — the walk through the body.
- `MarkdownWriter.swift` — any contiguous range of a document's paragraphs as Markdown (`WrittenText`), with where each comment and each tracked change falls in it.
- `MarkdownInline.swift` — the runs of one block: breaks, links, emphasis, and the guards on typed text that would read as Markdown.

## Rules

- **Nothing is written to disk before the writer presses Import**, and a name from a file never becomes a path.
- **No word is lost untold.** Whatever does not come across as it was is an `ImportLoss`.
- **A reader records; it does not decide.** A possible scene break, a part's start and its title stay in the document as facts, so a row can be split or joined and lose nothing.
- **What text would read as is asked of Maugham's own parsers, never spelled again here.** `MarkdownInline` writes, reads back, and guards what nobody marked. A new construct in the grammar is covered by adding its characters to the awkward list in `ImportMarkdownWriterTests`.
- **No invisible character is ever added to a manuscript.** A font without one can stop a PDF compile.
- **A written paragraph is a manuscript paragraph**, exactly as `ParagraphParser` cuts the text. Notes anchor inside one.

## Recipes

- **A new loss:** a case in `ImportLoss.Kind`, added where it happens, with the words it cost when there are any.

## Pointers

- What a manuscript supports: `Maugham/Resources/markdown-syntax.md`, ADR 0022 and ADR 0033.
