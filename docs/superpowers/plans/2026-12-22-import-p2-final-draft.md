# Import plan 2: Final Draft

> **For agentic workers:** implement task-by-task, one commit per task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** old Final Draft (`.fdr`) and current Final Draft (`.fdx`) scripts go through the import window that plan 1 built, and arrive as Fountain with every line the type it was.

**Spec:** `docs/superpowers/specs/2026-12-21-import-design.md`: "Final Draft → Fountain", "Reading old `.fdr` files", "Tests", "Decided". Read it whole. The `.fdr` block format is recorded only there; this plan does not repeat it.

**Constraints:** plan 1's "Global constraints" and "Review focus" (`2026-12-21-import-p1-the-sheet.md`) hold, except that the branch is `claude/import-p2`.

## Facts verified on 2026-12-22 (`30a59fc73`)

- `ImportReaders.document` refuses `.fdr`, `.fdx` and unnamed Final Draft XML with `ImportRefusal.finalDraft`. That is the one place a file meets a reader.
- `ImportedParagraph.Role` has no script line types. `ScriptTextWriter` writes `.body` as typed and lets Fountain read it; its only forcing mark is `!`, for a line Fountain would leave out of print. Paragraphs written with no blank between them are one group (`followsOn`), which is what makes a speech.
- `ScriptShape.suggests` judges by shape. `ImportedDocument.manuscriptFormat` being a screenplay means `.verbatim` paragraphs, passed through; a Final Draft file is not that.
- `ImportXML.parse(_:prefixes:budget:)` refuses a DTD, deep nesting and a spent budget. `.fdx` has no namespaces of its own.
- `RTFSource`/`PlainTextReader` hold the Mac Roman decoding; `CompoundFile` is the pattern for a bounded binary walk.
- What a line reads as is `FountainTokenizer().parse(_:).lines`, each with `element` and `isForced`.
- Nine `.fdr` files are to hand as private copies, and no `.fdx`. Task 3 found 64 `.fdx` files that others have made public, and checked its reader on them.

## Decisions

- **D1: script line types are roles.** `Role` gains one case, `.script(ScriptLine)`, with `sceneHeading(number:)`, `action`, `character(isDual:)`, `parenthetical`, `dialogue`, `transition`, `shot`, `lyric`, `centred`. General is action. Every exhaustive `switch` over `Role` is answered, none with `default:`.
- **D2: the guard is the writer's, not the reader's.** `ScriptTextWriter` alone knows what a role should read as. A reader never adds a Fountain mark.
- **D3: a typed Final Draft line is text, not Fountain.** In a `.script` paragraph a leading `.`, `@`, `!`, `>`, `~`, `=`, `#`, a `[[` or a `*` the writer typed is guarded, so it prints as typed. That differs from a script typed in a word processor, where such a mark may be meant.
- **D4: a Final Draft file always suggests Script.** In a project that can hold none it falls to prose by the plan's existing rule: each line a paragraph, a speaker's name in capitals over the speech.
- **D5: refuse, never guess.** An `.fdr` that fails any of the spec's three checks is refused whole, with the way out: open it in Final Draft and save as `.fdx`.
- **D6: a script is one piece.** Final Draft files are never split by default, whatever their headings say; the writer can split.

## Review focus

Plan 1's, and: every line the type it was, or told; nothing typed becomes a Fountain mark; a hostile `.fdr` or `.fdx` can't hang, crash or eat memory.

---

### Task 1: Script lines, and the guard — opus

**Files:** `ImportedDocument.swift`, `ScriptTextWriter.swift`, `MarkdownWriter.swift`, `ImportText.swift`, `ScriptShape.swift`, `ImportParts.swift`; tests `ImportScriptLineTests`.

Contract:
- D1–D4 and D6, with documents built by hand in the tests; no reader yet.
- The spec's table for each line type, with scene numbers and dual dialogue.
- **The guard.** What is written is read back with `FountainTokenizer`, whole and in place, since a line's type depends on its neighbours. A line of another type gets its forcing mark; one that still differs is told (`ImportLoss`, with a count). Its cost is bounded: no line is tried more than a fixed number of times, and a feature of 3,000 lines is written in well under a second in Debug.
- A blank line inside a speech is held with two spaces, and an action after a speech never joins it.
- Comments, changes, emphasis and wide gaps in a `.script` paragraph work as in a `.body` one.
- **Property test:** random documents of random line types and awkward text (leading marks, capitals, "Page 1", "INT", a name with a full stop, brackets, one-letter lines, empty lines, non-Latin names, very long lines) read back with the types they had, or the difference is told; and no word is lost.

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (each forcing mark, D3's guards, the held blank) · [ ] `test.sh` · [ ] Commit

### Task 2: Old Final Draft — opus

**Files:** create `FinalDraftBinary.swift`; tests `FinalDraftBinaryTests` with a builder that writes the block format.

Contract:
- Bytes to `ImportedDocument`, by the spec's record of the format. The three refusals of D5, each provoked by a built file; a new refusal with its sentence.
- Style numbers mean nothing without the file's own table; a style based on another is followed to a built-in, with a loop refused.
- The title page becomes Fountain's title page fields, unfilled template text dropped. Whatever of the other streams is not used is told with its words.
- **Emphasis:** settle whether bold, italic and underline are recorded, in tag `0004`, `0006` or elsewhere, from the private copies and their RTF twins (counts only). If they are, carry them. If not, or if it can't be proved, say so to the writer once a file.
- LF inside a paragraph is a line break. Text is Mac Roman.
- Bounded: declared lengths are checked against the file before anything is allocated.

- [ ] Red tests · [ ] Implement · [ ] Disable experiments (each refusal, each bound) · [ ] `test.sh` · [ ] Commit

### Task 3: Final Draft XML — opus

**Files:** create `FinalDraftXML.swift`; tests `FinalDraftXMLTests`, over files the tests build.

Contract:
- `<Content>` paragraphs by `Type`, `<Text>` runs with `Style` (bold, italic, underline, strikeout; all-caps written as capitals, since that is how it prints), scene numbers, `<DualDialogue>`, `<ScriptNote>` as comments signed by their writer's name if there is one, `<TitlePage>`. A type of the writer's own is the built-in type its settings say it paginates as, in one step. Any other unknown `Type` is action, or centred if its settings centre it, and told; so are Final Draft's own New Act, End of Act and Cast List, whose settings speak of the page and not of what they are.
- Revision colours, page locks, cast lists, alternates and omitted scenes: left out and told, with words where words go.
- What is known of the format from public descriptions is cited in the reader's doc comment, and what is assumed is said there. It was checked locally on 64 public files: some written by Final Draft, some by other apps, some made by hand as samples. None is in the repository. No script of the writer's own proves it (spec, "Decided" 3).
- `ImportXML`'s limits hold.

- [ ] Red tests · [ ] Implement · [ ] Disable experiments · [ ] `test.sh` · [ ] Commit

### Task 4: Through the window, and the real files — opus

**Files:** `ImportReaders.swift`, `ImportedDocument.swift` (the refusal), `ImportSource.swift`, `FilePreview.swift`'s list; `ImportCorpusTests`; `docs/guide/importing.md`, `Maugham/Resources/fountain-syntax.md` (line 330), `docs/roadmap.md` (FDX is XML, FDR is the binary one; import and export split), `docs/problem-map.md`, `docs/INDEX.md`, the draft release note, `Maugham/Import/AREA.md`.

Contract:
- Both kinds land as Fountain from every door, found by their bytes when the name is wrong. One script makes a Screenplay. Duplicates see an `.fdr`, its `.fdx` and its RTF export as drafts of one text.
- The original is filed as any other is.
- `ImportCorpusTests` counts an `.fdr`'s words from its raw text blocks and compares every line's type with the file's own style runs. Run on the private copies; counts only. Any shortfall is a finding.
- One of the nine lands end to end, is opened in a Screenplay, and its scene list has the count of scene headings the file has.
- The help says which Final Draft files are read, what is left out, that `.fdx` support is new and that a file which fails is worth reporting.

- [ ] Wire · [ ] Corpus run and fixes · [ ] Docs · [ ] `./scripts/test.sh full`, Release build · [ ] Commit

---

## After the tasks

1. Whole-branch review against both plans' Review focus, by a reviewer given the diff and spec only.
2. Fix wave, then `./scripts/test.sh full` and `phone`.
3. Denver's hand test: import the old scripts, open three, check that names, speeches and scene headings look right, and find one original.
