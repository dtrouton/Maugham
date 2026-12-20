# Scribe spike: can a bridged run read a page? (2026-12-20)

Plan 2 Task 0 (`docs/superpowers/plans/2026-12-20-handwritten-pages-p2-scribe.md`). No production code.

## Question

When an in-app bridged run (`--tools ""`, `--strict-mcp-config`, `--mcp-config` → Maugham's own bridge, `--allowedTools` = `CompilerAllowlist`) calls `read_document` on an image research item, does the image reach the model, and how well does it transcribe handwriting?

**Answer: yes, the image reaches the model.** Every `read_document` call on a page came back as a `tool_result` holding an `image/jpeg` block. The replies quote words and give regions that only a model that saw the page could produce. Transcription is good at every model tried.

## Setup

- Stable app running (pid 39853), socket `~/Library/Application Support/Maugham/mcp.sock`. CLI `~/.local/bin/claude` 2.1.353, which is what `locateCLI()` finds first.
- Pages: the Playlist project's `Hurt Notes` group, pages 1 and 2 (`res-5fa98023`, `res-a6994221`). These are iPhone photos, 4032×3024 with an EXIF rotation, about 2.7 MB each. Each shows a script page with crossed-out words, a boxed margin note, a circled page number and the edge of the facing page.
- MCP config, the shape `writeMCPConfig` writes:
  `{"mcpServers":{"maugham":{"command":"/Applications/Maugham.app/Contents/MacOS/maugham-mcp","env":{"MAUGHAM_MCP_SOCKET":"/Users/denver/Library/Application Support/Maugham/mcp.sock"}}}}`
- The command line, in `ClaudeCLISession.arguments` order, with cwd = the config's directory. The allow-list is the 35 names of `CompilerAllowlist.tools`, diffed against the source.
  ```
  claude -p --input-format stream-json --output-format stream-json --verbose \
    --model <sonnet|opus|fable> --effort high --setting-sources "" \
    --mcp-config <dir>/mcp-config.json --strict-mcp-config \
    --include-partial-messages --tools "" \
    --system-prompt "<Scribe preamble>" --allowedTools "mcp__maugham__list_projects,…,mcp__maugham__read_edition_brief"
  ```
  stdin carried one `userMessageLine`-shaped line per turn. The preamble said: you are Scribe; you see a page only through `read_document`; never rewrite, complete or guess. The read message gave the project and document ids and D9's rules (verbatim; `[illegible]`; crossed-out writing left out and recorded in `left_out`; margin inserts go where their mark points, else at the end with a doubt; ignore the facing page). It asked for D10's single JSON object.

## Measurements

Turn costs are the CLI's own `total_cost_usd`, an API-equivalent figure (the runs drew on the subscription). Tokens are cache-create / cache-read / output. The one-call runs show about 55k of cache-read: that is the system prompt and tool definitions, paid on every run.

| Run | Model, instruction | `read_document` calls | Wall | Turn cost | Tokens | JSON parsed | Doubts / left out |
|---|---|---|---|---|---|---|---|
| 1 | sonnet, free | 6 (first one asked 4096 and **errored**; then halves, then crops) | 46 s | $0.24 | 43.6k / 135k / 5.4k | yes | 6 / 3 |
| 2 | opus, free | 6 (whole page, then 5 strips) + `get_help` | 32 s | $0.43 | 42.9k / 60k / 3.5k | yes | 7 / 3 |
| 3 | sonnet, "once, defaults, no crop" | 1 (came back at 1536 px) | 28 s | $0.06 | 4.1k / 55k / 4.1k | yes | 7 / 3 |
| 4 | sonnet, 2048 q60 + "crop every doubt" | 16 | 65 s | $0.21 | 25.7k / 180k / 9.3k | yes | 8 / 3 |
| 5 | fable, free | 5 (whole page + 4 strips) | 77 s | $0.97 | 41.5k / 59k / 7.3k | yes | 17 / 3 |
| 7 | sonnet, page 2 fresh, once | 1 | 39 s | $0.07 | 4.2k / 55k / 5.2k | yes | 8 / 2 |
| 8 | sonnet, pages 1→2 in one session, second line sent after the first `result` | 1 + 1 | 30 s + 30 s | $0.06 + $0.08 | turn 2: 7.3k / 67k / 4.1k | yes, both | 4 / 3, 8 / 2 |
| 6 | sonnet, both page lines written to stdin up front | 2 | 55 s | $0.12 | — | **one `result` holding two JSON objects** | — |
| 9 | sonnet check, fresh session, page 2 with two planted errors | 7 (asked 4096; came back at 1727 px) | 25 s | $0.11 | 17.3k / 131k / 2.6k | yes | caught **both** plants + 1 extra |

Accuracy is judged against my own reading of the photos. Every model got roughly 97–99% of the words right on both pages. The misses sit where the writing itself is ambiguous: a run-together ending, the writer's own misspellings, the writer's compressed "and".

- **Crossed-out writing:** every run left out the right passages (3 regions on page 1, 2 on page 2), and none leaked into the text.
- **The facing page's edge:** every run ignored it.
- **The boxed margin note:** every run put it at the end and added a doubt, as the rules say.
- **Verbatim:** sonnet and fable sometimes silently normalised a misspelling to the dictionary word (sometimes flagging it as a doubt). Opus kept the spelling as written.
- **The circled page number:** written as `(1)`, `1` or `①`, at the top in some runs and at the end in others. The briefing does not say what to do with it yet.

## What each probe showed

- **(a) Did the image reach the model?** Yes; see the top of this note.
- **(c) Image size.** On a 12 MP photo the default (2048 px, q85) **always falls back to 1536 px**, with the builder's note. 2048 px at q60 fits whole (run 4). 1536 px was legible enough: run 3's single view read as well as the tiled runs.
  **`ImageResponseBuilder` defect:** with `max_dimension: 4096` the fallback ladder stops at 0.42× the request, which is 1728 px. Page 1 was still over budget there, so the call failed with "Could not fit image … even at 256px". The ladder never tried 256 px, so the message is false. Page 2 happened to fit at 1727 px. Models reach for 4096 on their own (runs 1 and 9).
- **(d) Region re-reads.** Left free, sonnet, opus and fable all tiled the page into strips without being asked. That cost 3–15× a single view and bought no accuracy on this page. Told to crop every doubt (run 4), sonnet made 16 calls at 3.5× the cost. The close crops made it *worse* in one way: it began writing the writer's compressed "and" as "ad" (3 times) and marked one word `[illegible]` that the single view had read. Two crops changed a reading for the better; most did not.
- **(e) JSON-only replies.** All 10 turns parsed. Each reply was exactly one object: no prose, no fences, nothing before or after it.
- **(f) A second page in the same session.** Reading quality was no better than a fresh session. The incremental cost was the same or higher ($0.08 against $0.07 fresh), and every earlier image stays in the context, so cache-read grows with each page. **Run 6 found a trap:** lines written to stdin before the previous `result` arrives are coalesced into one turn. That turn ended in one `result` carrying two JSON objects, and `lastObject` would silently keep only page 2.
- **(g) The check, in a fresh session.** Given the page and a transcription with one wrong word and one invented sentence planted in it, the check named both with correct regions. It also raised one plausible spelling note. The check needs the same "read once" instruction: left free, it asked for 4096 and tiled.

## Recommendations for the briefing (Task 2) and the orchestrator (Task 3)

1. **Image size.** Tell the model to make exactly one whole-page `read_document` call. Either pass `max_dimension: 2048, quality: 60` (a full 2048 px within budget) or name the defaults (an effective 1536 px). Both read equally well here. Never let it ask for 4096 until the builder's fallback is fixed. The fix is in an existing tool, so it adds nothing to MCP; whether to do it in plan 2 is a plan call.
2. **No region re-reads.** Say "read the page once; do not crop". The doubt list, together with plan 3's desk, is the right place for uncertainty: crops roughly tripled the cost and did not improve the read.
3. **One page per turn**, as D3 says. The orchestrator must never write the next line before the `result` arrives. D10's parser should treat a reply with two top-level report objects as a failure, not take the last one.
4. **A fresh session per page and per check.** Sharing a session gains nothing and grows the context. A fresh process per check satisfies D2 outright.
5. **Model.** Standard (sonnet) should be Scribe's default: about $0.06–0.08 and 30–40 s per page when told to read once. Deep (opus) is the most verbatim about misspellings. Exhaustive (fable) costs about 15× as much, takes about 77 s, and over-reports doubts (17 on a clean page).
6. **Rules the briefing needs that D9 does not yet state:**
   - "keep the writer's misspellings exactly; never correct to the dictionary word, and add a doubt instead";
   - what to do with a page number (drop it, or leave it out and count it);
   - that the briefing's rules are the whole rules (see below).
7. **JSON-only output is reliable** at this prompt, so all-or-nothing parsing is safe.

## Surprises

- **Opus called `get_help("transcribing-notebooks")` on its own** and read the Claude Desktop skill. The briefing should say its rules are complete, so a second rulebook does not compete.
- **The CLI saves every image it receives**, with the session transcript, under `~/.claude/projects/<cwd-slug>/<session>/tool-results/*.jpg`: about 70 MB for this spike, which I deleted afterwards. This is a copy of the writer's notebook outside the project. CLI 2.1.353 has `--no-session-persistence` (print mode only). Adding it to bridged arguments is a decision for plan 2: it would apply to every bridged service.
- The session's `init` event lists 67 tools: all of Maugham's MCP tools are visible to the model, and only the allow-listed ones are pre-approved. Nothing tried a write tool. This is existing behaviour, noted only.
