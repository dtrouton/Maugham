# Maugham 0.X.Y

_Not released. Version and date to be decided._

## What's new: import the work you already have

- **File ▸ Import…**, **Import…** on the Welcome window, or documents dropped on the binder's manuscript. It takes Word (`.docx`, `.doc`), RTF, Final Draft (`.fdx`, `.fdr`), plain text, Markdown and Fountain files, folders and zips, including a folder downloaded from Google Drive.
- **Final Draft scripts arrive as scripts.** Every scene heading, name, speech and transition stays what it was, in both the current `.fdx` and the old `.fdr`.
- **You see everything before anything is written.** Choose a new project or an open one; send each text to the manuscript or Research, or leave it out; write it as prose or script; split and join.
- **Copies and drafts are grouped.** Exact copies start unticked; drafts all stay ticked, with **Compare** and **Keep Newest**.
- **What won't come across is said first**, with the number of words where words are lost.
- **Comments become notes and tracked changes become suggestions.**
- **The originals are kept** in Research, each piece linked to its own.

## Changed: published scripts keep your lines

- **A new line inside a speech or inside action, or a blank one held with two spaces, now publishes as you typed it**, in PDF, EPUB and Word. Before, the lines were run together. This changes scripts you already have, and their page counts may grow slightly.

## Fixes

- Maugham no longer crashes on a paragraph that begins with an unusual space (such as a non-breaking space) before `>`, or on a line of thousands of `>`.
- A run of stars that both closes and opens emphasis, as in `*a***b**`, no longer shows a stray star.
- In a script, a line that already starts with a backslash and a mark, such as `\.38 calibre`, now prints without the backslash, and a line typed `\[[words]]` now prints its words.

## Known issues

- Reading `.fdx` files is new. It was checked on scripts other people have made public, not on any of yours, so look through the first ones you import. A file that fails, or comes in wrong, is worth reporting.
- Old `.fdr` files made on Windows are not read, and Final Draft's own lists of names and places are not brought from any file.
- Scrivener projects are not read.
