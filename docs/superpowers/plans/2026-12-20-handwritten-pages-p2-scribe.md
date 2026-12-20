# Handwritten pages, plan 2: Scribe — Implementation Plan

> **For agentic workers:** implement task-by-task, one commit per task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** One act turns a notebook's pages into a transcription note in the notebook, a page at a time, with a separate check pass, no conversation. The desk (checking beside the photograph) and placing are plan 3; after this plan the note is readable and editable as any research note, and what Scribe doubted is recorded for plan 3 to draw.

**Spec:** `docs/superpowers/specs/2026-12-20-handwritten-pages-design.md`: "The read", "The reader (Compiler)", "The notebook (research)", § Decided. Plan 1 (`2026-12-20-handwritten-pages-p1-the-set.md`) is built; its "Found while building" and "Review wave" sections are facts about the code.

**What binds:** the constitution's reproduction corollary (`docs/constitution.md:90-98`); "the compiler reads and never writes; Maugham writes at ingest" (`Maugham/Compiler/AREA.md`); MCP never writes manuscript text and gains no tool; RULING-65 (the note door's refusal); RULING-7's shape (a failed step is never reported as done; M8-IN-010: a failed read is named, kept, never auto-retried, and **the writer's edit is never overwritten**).

## Decisions

- **D1. Scribe is a roster member copied from the translator's shape** (`TranslatorOrchestrator`): closure `Environment`, lazy runner, `runState`, generations checked after every suspension, `cancel`/`shutdown`/`detach`, weak captures in the production factory, `configure` in `ProjectSession.attachWindow`. It is **bridged**: it sees a page by calling `read_document` on the page's research item. Nothing new on `CompilerAllowlist`.
- **D2. Two contexts.** The read and the check never share a conversation: the check must not have seen the read's reasoning. How that is achieved (two sessions, or a fresh session per check) is the builder's choice after Task 0; the roster test must see every runner Scribe holds.
- **D3. One page per turn.** Read page k, ingest it, check page k, ingest the doubts, then page k+1. Progress is the page count, read off `runState`. Cancel stops after the turn in flight and keeps what landed.
- **D4. The note.** One research note in the notebook group, titled `Transcription`, made on the first page that lands (`addResearchTextNote(parentId: notebook.id)`, body through the note door `saveResearchNote(itemId:text:by: .assistant, mustLand: true, …)`, as `AddNoteTool` does). Each page's text is a **section**: a marker line `[[<page title>]]`, a blank line, the text. Sections sit in page order whatever order they landed in.
- **D5. Sections are a pure model.** `TranscriptionSections`: parse a note body into (preamble, sections keyed by marker), replace or insert one section, compose. A marker is resolved **within the notebook's own children by title**, never project-wide (two notebooks both hold a `Page 1`). Text before the first marker and any section whose marker matches no page are kept verbatim. Round-trip is byte-exact for a body it did not change.
- **D6. The record.** What is not the writer's words is derived state: `.maugham/notebooks/<notebook id>.json`, following `ResearchNoteRecord`'s precedent (`.maugham/research-notes/<id>.json`) for location, coordination and sync classification. Per page (keyed by the page item's id): `state` (`unread`, `read`, `failed`), `scribeHash` (the hash of the section text Scribe last wrote), `doubts[]` (`quote`, `reason`, `region?`), `leftOut[]` (`region?`), `continuesFromPrevious`, `failure?`, `readAt`. Plan 3 adds `confirmedHash`; leave room, add nothing for it now.
- **D7. Scribe never overwrites the writer.** A page's section is replaced only when its current text hashes to `scribeHash` (or the section is absent). Otherwise Read Again for that page is refused with `ScribeRefusal.writerEdited(page)` unless the caller passes the writer's explicit consent; the UI asks, naming the page.
- **D8. A failed page writes nothing** and is `failed` with its reason; the run goes on to the next page. No automatic retry. A run whose every page failed ends `.failed`.
- **D9. The briefing owns the rules.** `ScribeBriefing` (pure): verbatim; every line transcribed or `[illegible]`; nothing reconstructed; crossed-out writing per the book's setting, counted; margin inserts placed where their mark points, else a doubt; say when the page does not continue from the one before. Inputs: the page's document id, the previous page's last lines (from the note, not from the model's memory), the book's names where it has declared a world, the cross-out setting. The check's briefing: given the page and the text, list where they differ; never rewrite.
- **D10. The report is JSON**, parsed all-or-nothing through `ReportJSON`: read → `text`, `left_out[]`, `continues_from_previous`, `doubts[]`; check → `doubts[]` only. A check that finds nothing is an empty list, not a failure. A check that fails leaves the page `read` with `checkFailed` noted; it is told, and Read Again reruns both.
- **D11. Crossed-out writing** is a per-book setting, **Leave out** (default) or **Keep struck through** (`~~…~~`). It lives where `compilerModel` lives (the project's UI state), not in the manifest: no schema bump.
- **D12. The verbs.** On a notebook: **Transcribe** (reads every `unread` and `failed` page), **Read Again** on a page (D7). In the inbox: **Transcribe…** on a set row files it as a notebook (plan 1's verb, with its target picker) and starts the read; on a single photo row it does the same with a notebook of one page. While a run is live the notebook's row says `Reading page 3 of 6`, and **Stop Reading** replaces Transcribe.
- **D13. A notebook's own notes do not stop it being a notebook's shape**: `NotebookShape.of` counts images and ignores note children for the in-place arm.
- **D14. AI off means no Scribe**: the verbs are offered disabled with the app's existing sentence for that, as the compiler's are.

## After the spike (2026-12-20, `docs/superpowers/notes/2026-12-20-scribe-spike.md`)

The image reaches a bridged run. These replace or sharpen the decisions above; where they disagree, these win.

- **S1 (settles D2). A fresh session per turn**: one for each page's read, one for each page's check, each ended when its `result` arrives. A second page in the same session read no better and cost more. Scribe therefore holds at most one runner at a time; the roster census must still see it (its blind spot is a *collection* of runners: do not hold one).
- **S2. One user line per session, never a second before the `result`.** Two lines written up front were merged into one turn whose result held two JSON objects. `ScribeReport` **rejects a reply holding more than one top-level object**; it never takes the last.
- **S3. One whole-page `read_document` call, no crops, no second look.** Crops tripled the cost and made the read worse. The briefing says so for the read and for the check, and names the size to ask for (the default; never 4096).
- **S4. The briefing's rules are the whole rules.** It tells the model not to call `get_help` (opus fetched the conversation's skill unprompted and read by two rule sets).
- **S5. Two more rules in D9**: the writer's misspellings are kept exactly, with a doubt, never corrected; a page number written on the page is left out and is not counted as crossed-out.
- **S6. Fix `ImageResponseBuilder`'s fallback** (Task 1): at `max_dimension: 4096` on a 12 MP photograph it stops at 0.42× the request and fails with "even at 256px" though 256 was never tried. The ladder must reach its stated floor before it says so. An existing tool's defect; no new tool.
- **S7. Scribe's sessions keep no transcript.** The CLI saves every image it is shown, with the conversation, under `~/.claude/projects/`: a copy of the writer's notebook outside the book. Scribe's sessions pass `--no-session-persistence` (verify the flag against `claude --help` on the located CLI; if it is not there, stop and report). It is an option on the session that only Scribe sets; every other session's arguments are unchanged and `ClaudeCLISessionTests.test_spawnArgumentsMatchTheSpike` stays as it is, with a twin for Scribe's.
- **S8. The model is the depth menu's.** Standard read a page in about 30 s; the others were not more accurate.

## Global Constraints

- Branch `claude/handwritten-pages`, `/Users/denver/src/Maugham`. Commit per task. Never push, merge or tag.
- Before editing a path, read its area guide. `Maugham/Compiler/AREA.md` is long and every rule in it was paid for: read "Add a service" and the roster section whole.
- Failing test first; see it fail for the stated reason; then fix. **Every negative assertion gets the disable experiment**, quoted in the report.
- **Gates run in the FOREGROUND as ONE command with a 600000 ms timeout, and you wait.** `./scripts/test.sh only <Class> …` while iterating; `./scripts/test.sh` before you report; `core` and `phone` too if `Packages/MaughamCore` changed. Never a bare `swift test` or `xcodebuild`.
- **No test launches the real `claude` CLI.** Tests inject a runner (see how `TranslatorOrchestratorTests` do it) and replace `writeMCPConfig`.
- `./gen.sh` after adding any file. AREA word ceilings hold. A census you trip is edited with its reason, never loosened.
- No test presses a mounted control and waits (tripwire 33).
- Signatures here were read on 7ff80aecf or reported by plan 1's builders. The code wins; say where it differed.

## Verified seams

- `CompilerRunner.send(message: String, systemPreamble: String?) async -> CompilerRunEvent`; `CompilerRunEvent` is `.started | .resultText(String) | .failed(CompilerRunFailure)`; `runner.cancelCurrentRun()`.
- `ClaudeCLISession.init(model:effort:confinement:…)`, `Confinement.bridged(mcpConfigPath:)`; arguments carry `--tools ""`, so the model's only eyes are the allow-listed MCP reads.
- `ReportJSON.lastObject(in:shapedBy:)`, `parseList`, `nonEmptyString`, `enumValue`.
- `TranslatorOrchestrator`: `start`, `begin`, `ensureRunner`, `finish` (the one place ingest is reached), `end`, `cancel`, `RunState`, `Failure` (`.run(CompilerRunFailure) | .ingestRejected(String)`); `TranslatorEnvironment+Project.swift` `production(...)`.
- `AgentRoster`: a `let`, an optional init parameter, `shutdownAll()`, `detachAll()`, `updateModel(_:)`. Censuses: `TranslatorEnvironmentTests.test_everyWindowEndingPathShutsEverySessionDown` (and its `configure(` token list), `AgentRosterTests`, `test_everyProcessLaunchIsNamedAndEveryClaudeLaunchIsSealed`, `test_theOnlySealedSpawnerIsColdCall`, `CompilerAllowlistTests`.
- `ReadDocumentTool` returns an image research item as an MCP image block, with `max_dimension` and a normalised `region` (`ImageResponseBuilder`).
- `RoundNarrative.failureCopy(_:session:)` and `SessionWork`: the failure wording's one home; add `.transcription`.
- Notes: `ProjectStore.addResearchTextNote(parentId:title:)`, `DocumentStore.saveResearchNote(itemId:text:by:restoring:mustLand:expecting:notesOnly:from:) -> ResearchNoteSave`, `settledResearchTextRefusal(forANewNoteIn:in:)`, `takeBackUnsavedNewNote(_:refusal:)`.
- Notebook: `ResearchItem.isNotebook`; pages are the group's image `children` in order; `InboxStore.fileAsNotebook(_:projectStore:scope:role:)`; `NotebookShape.of`.

## Tasks

### Task 0 — The spike: can a bridged run read a page? · opus

Nothing in the app has ever had a bridged in-app run look at an image. Prove it before building on it.

- [ ] With the app running, launch the `claude` CLI by hand with exactly the arguments `ClaudeCLISession.arguments(model:effort:confinement:preamble:)` builds for a bridged session, and ask it to call `read_document` on an image research item (any notebook photograph in an open project) and transcribe it.
- [ ] Record in `docs/superpowers/notes/2026-12-20-scribe-spike.md`: whether the image reached the model; wall time and tokens per page at the depth menu's models; whether asking for a `region` crop of a doubtful line improved the read; whether a JSON-only reply is reliable at this prompt; whether a second page in the same session reads better or merely costs more; what `max_dimension` is legible for a phone scan.
- [ ] **If the image does not reach the model, stop and report.** Do not build an alternative.
- [ ] No production code. Commit the note.

### Task 1 — Sections and the record (pure) · sonnet

- [ ] `TranscriptionSections` per D5, with tests: empty body; preamble only; sections out of order composed into page order; replace one section leaving the rest byte-identical; a marker matching no page kept; a page title containing `]`; the writer deleting a marker line (that page's text joins the section above, and the page reads as having no section); CRLF.
- [ ] `NotebookRecord` per D6: Codable with unknown-tolerant decoding, read and written through the same coordination `ResearchNoteRecord` uses; the sync classifier knows the new directory (`MaughamSidecarPath`, in Core, with its tests); a missing or unreadable record is "nothing read yet", never an error screen.
- [ ] `scribeHash` uses the note record's existing content hash function; do not invent a second.
- [ ] The cross-out setting per D11, with its two values and its default.
- [ ] S6: `ImageResponseBuilder`'s ladder, failing test first (a large synthetic image at 4096), with the message true when it does fail.
- [ ] Gate: default (plus `core`, `phone` for the classifier).

### Task 2 — The briefing and the report (pure) · sonnet

- [ ] `ScribeBriefing.read(inputs:)` and `.check(inputs:)` per D9, and the session preamble. Use Task 0's findings for image size and reply shape.
- [ ] `ScribeReport.parseRead` / `.parseCheck` per D10. Tests: a clean report; prose around the JSON; a missing `text` is a failed parse; unknown keys ignored; a region outside 0–1 dropped, not fatal; `[illegible]` preserved.
- [ ] The rules are one Swift list the briefing prints. A test asserts `docs/skills/transcribing-notebooks/SKILL.md` states each rule's key sentence, so the button and the conversation cannot drift (a census, with a planted offender and a control).
- [ ] Gate: default.

### Task 3 — The orchestrator, the roster, ingest · opus

- [ ] `ScribeOrchestrator` per D1–D3, D7, D8, D10, with an injected runner in every test. `RunState`: `.idle`, `.reading(notebook:page:of:)`, `.checking(…)`, `.finished(summary)`, `.failed(…)`.
- [ ] Ingest is the environment's closure, reached from one place: it asks the note door's refusal first, makes the note on the first landed page, replaces the page's section under D7, writes the record, in that order; a refused or failed note write marks the page `failed` and records nothing as read.
- [ ] Roster membership and `ProjectSession.attachWindow` wiring; every census in "Verified seams" updated with its reason.
- [ ] Tests: a three-page run; a middle page failing; cancel mid-run keeps page 1; a second run reads only what is unread or failed; the writer edits page 2 then Read Again is refused without consent and replaces with it; the check never receives the read's conversation (assert on what the injected runners were sent); window close mid-run ingests nothing after detach; the model change reaches Scribe.
- [ ] Disable experiments at least for: D7's guard, "a failed page writes nothing", the generation check after suspension.
- [ ] Gate: default.

### Task 4 — The verbs and what the writer sees · opus

- [ ] D12 in the research tree's menu (through `ResearchTreeActions`, as Make Notebook is) and the inbox's set and single rows. Transcribe… in the inbox is one act to the writer: file, then read; a failure to file reads as today's, and nothing is read.
- [ ] The notebook's row shows the live line from `runState` and, at rest, `3 of 6 pages read` or `Page 4 couldn't be read` (from the record). Failure wording through `RoundNarrative.failureCopy(_:session: .transcription)`.
- [ ] Read Again's consent sheet for D7, naming the page.
- [ ] D13 and D14.
- [ ] The offers are pure functions of (notebook, record, runState, AI toggle) with tests; no mounted-view tests.
- [ ] Gate: default, then `full`.

### Task 5 — The skill, the help, the docs · haiku

- [ ] The skill: the marker-line form, one note titled `Transcription` in the notebook, so a conversation and Scribe write the same shape.
- [ ] The guide: Transcribe, Stop Reading, Read Again, the cross-out setting, what `[illegible]` means. Nothing about a desk or placing.
- [ ] `Maugham/Compiler/AREA.md` (the new member, its one ingest), Stores and Views lines, within ceilings.

## Found while building (Tasks 1–2, 2026-12-20)

Signatures Task 3 calls (all built, tested):

- `TranscriptionSections` (Core): `init(parsing:)`, `composed`, `preamble`, `sections: [Section]` (`title`, `raw`, `text`, `contentHash`), `section(forPage:)`, `replacingSection(forPage:with:pageOrder:) -> String` (the new body; only an INSERTED section is placed in page order; a body the writer reordered is never re-sorted), `static contentHash(ofText:)`, `static markerLine(forPage:)`. Titles match exactly; a stale marker keeps its own section.
- `NotebookRecord` (Core, `Table/`): `pages: [String: Page]` keyed by page item id; `page(_:)` (no entry reads as unread); `State` `.unread/.read/.failed`; `Page(state:scribeHash:doubts:leftOut:continuesFromPrevious:failure:checkFailure:readAt:)`; `Doubt(quote:reason:region:)`, `LeftOut(region:)`, `Region(validX:y:width:height:)`; `static load(forNotebook:in:)` (missing or unreadable is empty), `static write(_:forNotebook:in:) throws`, `remove(forItems:in:)`. One file per notebook at `.maugham/notebooks/`, written whole, last write wins (state, never words). Removed with its notebook at permanent delete.
- `scribeHash = TranscriptionSections.contentHash(ofText: read.text)`; D7 compares it with `section(forPage:)?.contentHash`.
- `UIState.crossedOutWriting: CrossedOutWriting` (`.leaveOut` default, `.keepStruckThrough`).
- `ScribeBriefing.sessionPreamble(projectId:)`, `.read(inputs: ReadInputs)` (`projectId`, `documentId`, `pageTitle`, `pageNumber`, `pageCount`, `previousPageEnding`, `names`, `crossedOut`), `.check(inputs: CheckInputs)` (`projectId`, `documentId`, `pageTitle`, `text`, `crossedOut`), `.ending(of:lines:)`.
- `ScribeReport.parseRead(_:) -> Read?` (`text`, `doubts`, `leftOut`, `continuesFromPrevious: Bool?`), `.parseCheck(_:) -> [NotebookRecord.Doubt]?` (empty is "found nothing", nil is unusable). `ReportJSON.onlyObject(in:shapedBy:)` refuses two objects. An empty `text` is a failed parse: **a blank page reads as failed**; Task 4's wording for that page must not blame the reader (see below).
- `MaughamSidecarPath` is in the Mac target; `.notebook(relativePath:)` is classified and ignored. Task 4 routes it to a re-read of the status line if another Mac's write should show.
- `ImageResponseBuilder` now refuses an image still over budget at its 256 px floor (it used to return it anyway).

Decisions these force:

- **A blank page.** The read's reply may say the page holds no writing: add `"blank": true` to the read report (text may then be empty), recorded as `read` with an empty section and told as "Page 3 is blank". Task 3 extends `ScribeReport`/`ScribeBriefing` for it.
- **Ignore `continuesFromPrevious` on the first page.**
- A Collection piece promoted to a project carries its notebook records as it carries its note records (Task 3, where promotion copies `research-notes/`).

## Found while building (Tasks 3–5, 2026-12-20)

Built (`210bcda21`, `4877fedea`, `72a9424c1`, `8457d4f54`); all four gates and a Release build green after Task 5.

- **Scribe is not given the book's names.** No plain list exists; what exists is Claude's own derivations, which must not steer a verbatim read. The spec's "The read" says so.
- **Stop Reading kills the turn in flight** and leaves that page untouched (departs from D3's "finish the page").
- **The note is found by its title, `Transcription`.** Renamed, the next landed page makes a new one.
- **A record write that fails after the note lands** leaves that section treated as the writer's (Read Again will ask).
- **A click on a research row pulls it up beside** (`ClickRule`); the centre strip (`NotebookReadingStrip`) shows only when the notebook is the centre's subject. The tree row's line and menu cover the rest.
- **The crossed-out count is said in the chat**, not at the head of the note: Scribe's note holds only marker sections.
- **A blank page is not recorded as blank**, only as read with an empty section; "Page N is blank" is told once at the end of the run.
- `NotebookReading` (Views) caches records, lines and the run; `statusLine` and `offer` are the pure seams plan 3 extends. `.notebook` sidecar changes post `MaughamEvent.postNotebookRecordChanged`.
- Tests were written after the code in Task 4; four disable experiments are quoted in the hand-back.

## Review Focus (whole-branch)

1. No path writes a page's text that did not come from a parsed report, and no path replaces text the writer changed without their consent.
2. The check is independent of the read.
3. Every window-ending path shuts Scribe down, and nothing ingests after detach.
4. A failure at any step (bridge, parse, note door, record write) is told and leaves note and record agreeing with each other.
5. The record can be deleted at any time without costing a word.

## Smoke (Denver)

File a four-page set as a notebook → Transcribe → watch `Reading page 2 of 4` → open `Transcription`: four `[[Page N]]` sections. Edit a word on page 2 → Read Again on page 2 → asked first. Turn the cross-out setting to Keep struck through → Read Again on a page with a cross-out.

## Review wave (2026-12-20)

The whole-branch review's findings, each fixed with a test that fails without it (disable experiments quoted in the hand-back).

- **F1, consent covers later edits.** Consent is a hash: `Refusal.asksBeforeReplacing(pageTitle:sectionHash:edited:)` names the section's `contentHash`, `ReadAgainAsk.consentedHash` carries it, Replace passes it to `readAgain(notebookId:pageId:consentedHash:)`, and `ScribeOrchestrator.standing` (which replaced `mayReplace`) accepts a section hashing to `scribeHash` or to `consentedHash` only. An edit made after Replace is kept (`test_anEditMadeAfterReplaceIsKept`).
- **F2, a section with no record.** Read Again is offered on every page of a notebook. `standing` tells `.writersEdit` (a recorded hash that differs) from `.notRecorded` (none); the run's outcomes are `.keptWritersText` ("Your edits to Page 2 were kept.") and `.keptUnrecordedText` ("Page 2 already has text in Transcription. Use Read Again to replace it."); the question for unrecorded text is "Page 2 already has text. Read it again and replace that text?".
- **F3, blank and unseen pages.** A new rule (briefing and skill, the census holds): the reader says when it cannot see the page image (`"unseen": true`), which fails the page with its own reason. A page read as blank is checked BEFORE it lands by a fresh session asked only whether the page holds writing (`ScribeBriefing.blankCheck`, `ScribeReport.parseBlankCheck`): writing found fails the page with nothing written; a check that could not run lands it read with `checkFailure`. `PageOutcome.blank` carries `checkFailure`.
- **F4, markers and titles.** (i) `updateResearchItem` calls `ProjectStore.carryTranscriptionMarker` for an image renamed inside a notebook: through the note door, that notebook's note only, only when exactly one section names the old title and none the new (`TranscriptionSections.renamingSection`, Core); a note this Mac may not change or that will not read is left, silently; whoever's the note was stays its writer. (ii) Confirmed: a research move keeps titles, so a `Page 1` moved in from another notebook sits beside this one's. `Refusal.duplicatePageTitle`, and both verbs drawn disabled: "Two pages are both called “Page 1”. Rename one, then transcribe." (iii) The spec's "survives a rename (#24's propagation)" is corrected.
- **F5, refusals before spending.** `Environment.refusal` (production `ScribeIngest.refusal`: the notebook gone, no longer a notebook, the note door's refusal, the note unreadable) is asked before each page's session; a refusal ends the run `.failed(.refused(sentence))`, no page marked, told once. `land` asks the same and answers `.refused`.
- **F6, record write fails after the note lands.** `Landed.landedNotRecorded` → `PageOutcome.writtenNotRecorded`, not `recordFailure`, no check spent: "Page 2’s text was written to Transcription, but Maugham couldn’t record reading it, so Read Again will ask before replacing it."
- **F7.** Not a Notebook mid-run: "It is no longer a notebook, so reading stopped." A bridge config that cannot be written ends the run `.run(bridgeConfigFailure)` with no page marked (a check's is a check failure). Replace asks read-through again (`confirmReadAgain(_:store:state:)`). A `read` page whose section is gone counts unread in the row's count and the Transcribe offer (`NotebookReading.asShown`, at reload) and Transcribe reads it again. The context menu's per-row `TreeWalk` is gone: `NotebookReading.notebookOfPage`, built at reload; only notebook rows read `lines`, and a row that is neither a notebook nor one of its pages reads no run state. `Environment.names` and the briefing's names branch are deleted. The sidecar comment, the skill's "default size", the dropped AREA rules ("Never collapse them into one closure taking the kind.", the canvas cover's "Other centres' details stand above, collapsed.", Brief's foot) and the guide's two sentences are done; ceilings went down.

Still open, for plan 3: the record cache re-reads on research change and on each run state, not when the writer edits the note's text, so deleting one section shows in the row only at the next research change or run. A page renamed WHILE a run reads it lands under its old title (the run holds titles from its start).
