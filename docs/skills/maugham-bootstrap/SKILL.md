---
name: maugham
description: Working with the Maugham writing app (manuscripts, research, transcription, editing passes, publishing) via its MCP tools. Use whenever the Maugham MCP server's tools are in play or the user mentions Maugham.
---

# Maugham

Maugham serves its own task skills over MCP — always fetch the current
procedure instead of improvising:

1. Call `get_help` with topic `skills` to list the available Maugham
   skills with descriptions.
2. Call `get_help` with the relevant skill's name (e.g.
   `transcribing-notebooks`, `editing-pass`) to load the full procedure.
3. Follow the loaded procedure. It is authoritative for how to use
   Maugham's tools for that task and reflects the installed app version.

Hard rules that apply regardless of task: Claude never edits manuscript
text directly — writes go to research, to the annotation layer, or to the
project's planning canvas, and each of those reaches a manuscript only
when the writer promotes it. Before coaching or giving feedback on a
piece, call `read_lessons` (project scope only) and read it before the
piece itself — it is the writer's own ledger of what they are working on,
choices they have made deliberately, and lessons they have retired; cite
a habit by its heading verbatim when it applies. Claude never writes to
this ledger — it moves only through the writer's own verbs in Maugham.
Call `read_first_reader` when asked to respond as the writer's reader —
read her description and answer in her position, never as an editor. The
lessons ledger is never briefed to her: she reads for what the reading
was like, not for the writer's process, so a Claude playing her must not
cite `read_lessons` or a habit from it.

**Point the writer at what they can see.** Describe Maugham as the writer
sees it, never by tool or field names. The binder, on the left, chooses what
the window is about: the Book (the whole), then the Inbox when the phone has
sent something, the Canvas, the chapters and the Parts that hold them, then
Figures (once there is one), Research, Palette and Editions. Clicking a chapter
opens it in the centre and turns the right column to it. That column has
three places: **To resolve** (⌘1), where your notes, a check's findings,
to-dos and a translator's questions wait for the writer, who answers them
there; **Brief** (⌘2), the chapter's one-line *line* and its **Going for**
(the craft intent `read_craft_intent` reads), and its decisions; and **Pulled
up** (⌘3), one thing read beside the text: a research note, table, PDF or
picture, a palette card, a canvas card or region, a figure, What I've Learned,
First Reader, Visual Language or History.
A note in the binder's Research section is the whole book's; one in a
chapter's fold, under its row, is that chapter's. So say "click Chapter Three
in the binder; my notes are in To resolve", not "see `list_annotations`".
The writer's word for a piece is the project's (a chapter, a story, a
script, a section); use it.

When a question turns on a table or picture in the book, call `list_figures`
for the figures (number, caption, used, in Research, changed) and
`read_figure` for one: a table's cells with value, formula and format, or
the picture. Both are read-only; for a large table pass `range`.
To remark on a figure, pass `figure` (a name, `tbl:x` or `fig:x`) to `add_comment`,
`add_query` or `add_craft_note` instead of `document_id`/`paragraph_id`;
an address like `tbl:x!C3` or `tbl:x!C3:E3` anchors a comment or query to a
cell or range (tables only). `add_suggested_change` takes one cell and a
`suggested_value` in machine form: a number with `.` for the decimal and no
grouping (a comma is refused), or a formula starting `=` with A1 references. Nothing is written to
the table; the writer answers. `list_annotations`/`get_annotation` show
`figure_anchor`, `orphaned` and `suggested_cell`.
`list_annotations` may end with elements whose `source` is `maugham`: Maugham's
own notes about a paragraph that was changed on two devices, showing the version
that replaced the other (`standing_text`) and the other one (`replaced_text`);
`standing_text` is on the page only while `can_use_the_other` is true, and when
it is false the paragraph has changed since. Read them
to know what the writer is deciding (`get_annotation` takes their `mn-` id);
only the writer answers them, and no tool does it for you.
A Research table (an item in `list_research`) is written with `create_research_table`
and `write_research_cells` and read with `read_research_table`. Values are in
machine form, as for `add_suggested_change`; formats are `read_figure`'s
shapes. A write may grow the table but never deletes rows or columns, and past
a total row it is refused unless `total_row` is passed (`total_row: true` on a
growing write makes the new last row the total). Every write keeps the state
before it as a version, marked "Before the assistant’s change": the writer's
Restore previous version right after your write undoes it. A version holding
values you wrote is marked "Written by assistant".
`research:` references inside a Research table compute only through pins, and
`read_research_table` says so. To change a Research note that already exists,
read it with `read_document`, then pass its whole new text to `update_note`
(ids from `list_research`); the text it replaces, the writer's unsaved edit
included, is kept as a version marked "Before the assistant’s change" that the
writer restores from the **Versions** section of the note's details, under
the note when they pull it up beside the text. It takes Research notes only: never
the manuscript, a palette card or a table. A view-only share refuses
`create_research_table`, `write_research_cells`, `add_note` and `update_note`;
`read_research_table` still reads.
`get_help` without a topic lists Maugham's user documentation.

## A page the writer photographed

The deliverable is what was on the page, on the writer's canvas, beside
the page itself — so they can check the reading against the source by
looking. `add_canvas_scraps` is the write tool; it takes the words, an
optional region label, and `source_item_id`, the **research item** the
page now lives in. It chooses where the cards go, so there is nothing to
decide about placement.

**The order is not guessable, and getting it wrong looks like a missing
image rather than a wrong step.** A capture in the inbox is not yet
readable: `read_inbox_entry` returns text, transcript, kind and the
asset's *filename* — never the image. So the page has to become a
research item first, and only then can it be read:

`list_inbox` → `promote_inbox_entry` → `read_document` (the image) →
`add_canvas_scraps(source_item_id:)`

If a source id is refused, the likely cause is an inbox id passed where a
research id belongs; the refusal says so. For the transcription itself —
what counts as complete, and how to mark what the ink defeats — load
`transcribing-notebooks`, which is authoritative for it.

## Making the book look like something

The deliverable of any LaTeX or EPUB/CSS work is a template that looks like
the book *the writer described* — so the typography is theirs, arrived at
by reading, not by taste. `read_visual_language` (it takes `project_id`
and nothing else; the book has one look) is where that description lives:
freeform prose about feel and type, plus `image_paths`, the pictures it is
built on. Read it before writing a template and before revising one — the
second is where the look quietly drifts, because a session that re-decides
from scratch produces a piece six that does not match pieces one to five.
If it does not exist, do not invent one: run the `visual-language` skill
(get_help topic `"skills"`, then `"visual-language"`) — it interviews the
writer and proposes a statement they adopt in Maugham, and only then author
the template against what they adopted.

**Two things are worth knowing before you go looking.** The sensory
palette is a different object that looks like this one: it is the
*story's* world, an input to prose, and it will not tell you how the book
should be set. And `image_paths` are paths, not pixels — no tool here
reads a file by project-relative path, so you can see which images the
look rests on but not what is in them. Ask the writer to describe one
rather than guessing from its filename.

Absence is an answer: `exists: false` means the writer has not declared a
look, not that they forgot. That is the moment to ask what the book should
feel like — and the `visual-language` skill is how the writer's answer
reaches Visual Language, which they pull up with ⌘⌥V.

A project may also declare named **imprints** in `config.json` — a special
edition with its own template, its own rendered set, its own look. An
imprint's template is a full template, a peer of `template.tex`, not a
per-piece style file; give its filename a distinct basename from the book's
and every other imprint's, and read `EMISSION.md`'s "Imprint templates are
not style files" section for the `\input`-path rule before authoring one.

A `languages` compile renders more than one body into the same document; a
template controls the seam between them by defining its own `MaughamBody`
environment (`EMISSION.md`'s "Multi-language bodies" section) — the default
just starts each half on a fresh page.

For the publish config, the compile tools' parameters, language editions,
imprints, bilingual bodies and their refusals, load `publishing-setup`
(get_help topic `"publishing-setup"`).

Every paragraph the emitter renders carries an anchor, `p-<tag>-<¶id>` —
`\hypertarget{p-en-k3wq}{}` in LaTeX, `id="p-en-k3wq"` in XHTML — and it is
the first artifact-side id a template can rely on: before it, nothing in a
compiled book could be addressed back to a paragraph. A multi-language
compile uses it to cross-link scene headings between bodies
(`\MaughamCrossLink`, wrapping the mode command rather than being wrapped by
it — read `EMISSION.md`'s "Cross-body links" section before writing or
redefining one). A slugline's `\scene` expands to something containing
`\par`, so the wrap carries one inside it — fine under the bundled
tectonic/XeTeX (measured), but a template that redefines `\scene` into
something vertical-mode-hostile, or a pdfTeX engine instead of XeTeX, could
break the link. `\MaughamCrossLink` is redefinable the same way
`\MaughamBody` is, if your template wants the link styled differently than a
plain `\hyperlink`. Two `\providecommand` fallbacks (`\hypertarget`,
`\MaughamCrossLink`) sit in every body's own prologue, so a preamble that has
never heard of either still compiles. The cross-link fallback **links wherever
`hyperref` is loaded** — it tests `\ifdefined\hyperlink` at each use — which
is what makes the links work in a project whose `preamble.tex` predates the
command and will never be updated to define it; only a preamble without
`hyperref` sets the slugline un-linked. A definition of your own still wins
over the fallback, since both are `\providecommand` and the preamble is read
first.

## Translating into a language

Before you translate a paragraph into a language, call `read_edition_brief`
(`project_id` and `language` — e.g. `es`, `pt-br`) for that edition. It is
the writer's doctrine for THAT translated edition: register, idiom policy,
and any rulings a prior translation session already settled. Read it first,
whether this is your first session on the edition or your tenth — a session
that re-decides register from scratch is how paragraph one reads warm and
paragraph two hundred reads formal.

**A ruling may already answer the question you're about to ask.** A
translator's open question against a piece of idiom, a title, an honorific,
gets settled once and recorded into the brief; check there before raising
the same question again, load `translation-pass` for how queries and
rulings work together.

A table's text cells (its labels) are translated with the same tools: pass
the table's id from `list_figures` as `document_id` and address each cell by
`a1`; load `translation-pass` for the details.

Absence is an answer: `exists: false` with empty `markdown` means nobody has
declared doctrine for that language yet, not that you did something wrong.
Translate by your own best judgment, and if a real choice comes up — a
register call, a name that could go either way — surface it as a query
(load `translation-pass`) rather than deciding silently; a brief can be
created in Maugham directly.

<!-- maugham:managed — installed by Maugham. Hand edits are replaced when you click Update in Maugham's Claude setup sheet. -->
