# Maintainability Review — 2026-11-29 (monthly full audit)

This is the monthly full audit defined in `.claude/skills/maintenance-audit/SKILL.md`. It follows the canonical spec `docs/superpowers/specs/2026-07-11-maintainability-review-design.md` and plan `docs/superpowers/plans/2026-07-11-maintainability-review.md`.

**Mode: full.**
- The newest maintainability full audit is `2026-10-25-maintainability-review.md`, 35 days ago, so a full audit is due.
- The 2026-11-22 sweep said so.
- `2026-11-16-shell-surface-audit.md` matches the `-audit.md` name rule, but it is a UX design working note (an inventory for the persona-free shell, superseded the same day by its spec). It is not a maintenance audit, and the 11-22 sweep did not treat it as one either.

**Window:** rev-range `e68d7d4b0fff5bf91544c3b36b85fb9ddabb5b55..40cc4d86ebdaf60cd7e12ee07ec2420717cdfdae`. The base is the commit that landed the 10-25 note; the end is `origin/main` at run time.
- **577 non-merge commits**, 1,271 files, +189,676/−49,660.
- **210 non-merge commits since the 11-22 sweep's HEAD** `94eb4bdadce1f865110499d4b25628bbd3d250bf`.
- The cloud clone was shallow. At first it counted 410 commits in this window and 63 in the sweep window. The counts above come from a history deepened with `git fetch --shallow-since=2026-10-15`. See §7.

**What shipped in the window:**
- **The shell without personas**: ADRs 0035–0040; the subject, To resolve, Brief and the pulled-up thing, status/editions/translation, read-through, the words and the menus. Released as v0.49.0 and v0.49.1.
- **Report plans 7c–9e**: figure grid in place, cell anchors, research tables, cell translations, `PhoneFigureBook`.
- **ADR 0034**: the assistant may rewrite a research note (`ResearchNoteDoor`, the in-flight move span).
- **Research in the tree per chapter**.
- **The hardening arc v0.44–v0.48**, including `QuitCoordinator` and the compiled `maugham-swap`.

**Method:**
1. Phase 0 git pre-pass (hotspots, coupling, metrics) and a census of all issues, open and closed (85 issues).
2. **Nine parallel read-only map+find agents**, each with the output contract appended verbatim:
   - A1 architecture (opus)
   - A2 tests (sonnet)
   - A3 docs (sonnet)
   - A4 tripwire ladder (sonnet)
   - A5 security (opus)
   - A6 bug hunt (opus)
   - T-A tracer: subject → To resolve → run → results (opus)
   - T-B tracer: the assistant's research-note rewrite (opus)
   - T-C tracer: a figure cell's lifecycle (opus)
3. Coordinator synthesis over the nine maps.
4. Coordinator source verification of the High and of every shipping Medium bug.
5. Binary triage, then issues.

Maps are mirrored in the session scratchpad (`maps/`).

**Cloud run:**
- Read-only source analysis only. No `xcodebuild`, simulator or smoke test was possible or needed; those steps were skipped. "Verified" means the coordinator opened the cited source, not that a test ran.
- The `~/.claude/…` memory corpus is absent from the cloud checkout. A4 covered the 61 in-repo tripwires only.
- `gh api` returned 403 for the action-pin SHA lookups, so the two pins bumped this window are unverified here. The standing `action-pins` CI job is the backstop.
- Phase 3 probe agents were not dispatched. Every collision the synthesis raised was either verified directly in source by the coordinator (E1, N1, G1, G2, the #154 promotion case) or agreed by three maps as safe today (§6).

**Headline:** one High, about a dozen Mediums, no Critical.
- **E1 (High, pre-existing; reach widened by ADR 0035).** A check or round whose piece the writer clicks away from mid-run loses every anchored finding. It then overwrites the standing report with a near-empty one and advances the warm marker past the unread prose (#155).
- **The month's dominant shape is "state captured before an await, used after it with nothing asked again".** It is the 11-22 H1 shape again, now in five new places:
  - the compiler run (E1);
  - the promotion link-append, which can replace a moved note's body with the link (#154, worse);
  - `update_note` vs typing in flight (#156 N1);
  - the figure grid's queued cell write (#157 G2);
  - To resolve's piece-in-language head (#155 L2).
- **Rule twins keep multiplying.** "Is a manuscript piece" is spelled inline 8 or more times. The no-door research fallback exists 8 times with different guards. "Missing file" means three different things across the research writers. Mac and phone disagree on an image figure's file and on what readable research is (tripwire 19) (#156, #157, #159).
- **Two figure Mediums.** A snapshot figure's "source changed" item can never be resolved (G1). Grid typing is dropped when the queued write throws (G2).
- **The carried backlog genuinely shipped:**
  - 10-25's E3 (`ManuscriptIndex`, deleted) and E4 (the seven MCP path clamps);
  - every enforcement-ladder item (F16, F22–F28; F29 in part);
  - the doc items F33–F37.
- **The roadmap lagged again (F32 → #115 reopened).** The shell is released but still marked `•` and "merge owed".

---

## 1. Trend metrics (longitudinal)

| Metric | 2026-10-25 (full) | 2026-11-01 (sweep) | 2026-11-08 (sweep) | 2026-11-15 (sweep) | 2026-11-22 (sweep) | **2026-11-29 (full)** |
|---|---|---|---|---|---|---|
| Source Swift files / LOC | 829 / 228,167 | 927 / 259,204 | 951 / 269,554 | 954 / 271,587 | 959 / 275,005 | **1,027 / 301,549** |
| Test Swift files / LOC | 1,022 / 354,948 | 1,126 / 396,215 | 1,176 / 411,475 | 1,190 / 417,003 | 1,202 / 428,820 | **1,302 / 462,432** |
| Source files >800 / >1,500 LOC | 57 / 15 | 67 / 17 | 72 / 16 | 74 / 16 | 75 / 16 | **79 / 17** |
| Numbered ADRs | 33 | 33 | 33 | 34 | 34 | **40** (0035–0040 the shell) |
| CLAUDE.md tripwires | 57 | 58 | 58 | 58 | 58 | **61** (59 promotion door, 60 pasteboard, 61 read-through; all 121 cited names resolve; `docs/tripwires.md` 61) |
| MCP tools (`MCPToolCatalog.all`) | 61 | 61 | 66 | 67 | 67 | **67** (AREA heading matches, DocSync-held) |
| Schema `currentSchemaVersion` | 10 | 10 | 10 | 10 | 10 | **10** |
| XCTSkip sites | ~100 | — | — | — | — | **100** (all conditional; skip baseline 20 named) |
| Commits since last note | 87 (commit-date) | ~195 non-merge | 135 non-merge | 37 non-merge | 104 non-merge | **210 non-merge since 11-22; 577 since the 10-25 full** (rev-range, deepened history) |
| Audit issues opened / commented / reopened this run | — | 4 / 0 / 0 | 4 / 1 / 0 | 4 / 3 / 0 | 3 / 2 / 0 | **6 / 3 / 1** (#155–#160 new; #154, #106, #150 commented; #115 reopened) |
| Audit issues closed since last note | — | — | 5 | 0 | 13 | **0** (#150–#154 and #106 still open) |

**Method (repeatable):**
- Source: `find Maugham MaughamPhone Packages/MaughamCore/Sources -name '*.swift'`.
- Tests: the same command over `MaughamTests MaughamPhoneTests Packages/MaughamCore/Tests`.
- MCP count: the `.self` entries in `MCPTool.swift`'s `static let all`.
- ADRs: `docs/adr/[0-9]*.md`.
- Tripwires: the `| N |` rows.
- Schema: `ProjectManifest.swift:203`.

**Hotspots** (churn × LOC since 10-25, source only, deepened history):

| File | Commits | LOC |
|---|---|---|
| `ProjectWindow.swift` | **84** | **3,386** |
| `BinderTreeSections.swift` | 57 | 2,943 |
| `DocumentStore.swift` | 33 | 3,056 |
| `Resolve/ResolvePane.swift` | 41 | 1,751 |
| `EditorCoordinator.swift` | 26 | 2,258 |
| `MaughamApp.swift` | 31 | 1,472 |
| `EditorHost.swift` | 24 | 1,793 |
| `ResearchTableHost.swift` | 26 | 1,317 |
| `ResearchNoteDoor.swift` | 27 | 1,142 |
| `Document.swift` | 14 | 2,198 |
| `FigureDocument.swift` | 13 | 2,235 |

**Temporal coupling (cross-area, ≥8, source pairs):**
- `MaughamApp ↔ ProjectWindow` (23), `MaughamNotifications ↔ ProjectWindow` (20), `MaughamEvent ↔ ProjectWindow` (18), `MaughamEvent ↔ RightColumn` (15). This is the menu seam: a `FocusedValueKey` declared in MaughamApp, its publisher in ProjectWindow, and the event in `MaughamEvent` (tripwire 21). It is declared, but nothing checks that each key has exactly one publisher (A1 surprise).
- `EditorCoordinator ↔ ProjectWindow / EditorHost` (15) is the editor seam (tripwires 2/3/6).
- The `PromotionPerformer ↔ ResearchNoteDoor / ResearchMove` pair flagged in Phase 0 was an artefact of the shallow clone's boundary commit (T-B). Its real, undeclared contract is written up in §2, Collision 1.

---

## 2. Synthesis over the maps (the audit's payoff)

**Collision 1: free navigation × long async work (two correct features interacting).**
- ADR 0035 makes clicking around the tree the main gesture, and a click closes the open piece (`EditorHost.swift:1541-1547`).
- The **T-A** map's "invariants assumed": *the run's piece stays registered from send to finish*, which is guaranteed nowhere. Nothing cancels the compiler on close, and the result path re-reads the live document by id. → **E1 (High).**
- The same invariant-without-a-guarantee appears in four other maps:
  - **T-B:** "the path is stable between `writableDestination` and `readBody`". PromotionPerformer reads a moved note as "" and appends the link over its body (on #154, worse).
  - **T-B:** "a skipped reload is never retried". `update_note` is undone by in-flight typing (N1).
  - **T-C:** the grid's `commit` ends the edit before the queued write that can throw (G2).
  - **A6:** a head's async notice and cast sheet land on whichever piece is now mounted (L2).
- These are five places with one rule nobody owns: **re-ask the subject (id, path, role, document) after every await before acting on it.** Next to these sit the 11-22 H1 (`flushBurstNow`) and #150 R2, the same shape already filed.

**Collision 2: "what does missing mean" (cross-surface contract drift inside one app).**
- T-B's duplication map lists five readers of a research note with three answers:
  - `PromotionPerformer.readBody`: missing → "";
  - the rename sweep: missing → skip;
  - the door: missing in the span → being moved, otherwise create.
- A1 found the raw no-door fallback written 8 times with three different guard sets (N4).
- The rename sweep's comment claims the performer "makes the same distinction", but the code does not.

**Collision 3: Mac vs phone twins (tripwire 19).**
- **A5** found the Mac's `read_figure` deliberately refuses the registry `record.path` that the phone's `imageURL` reads (G4).
- **T-B** found the phone's readable-research predicate has no research-root rule because the Mac's lives in the Mac target (N9).
- **T-C**'s map confirms cell identity agrees on both surfaces (stable `RowID`/`ColumnID`, one `FigureDeriver`). So the drift is at the file-path edges, not the data model. Separately, **A2** found no fixture in which the Mac writes figure files and the phone reads them (G3). That gap would let any future divergence ship green.

**Collision 4: the posture layer stops at the manuscript.**
- **T-B:** research note text asks no posture on any route.
- **A4:** tripwire 52's writer census counts only `Document`/`FigureDocument` mutators.
- **A1:** ADR 0037 asks posture for research *moves and link edits*.
- So a narrowed book refuses a reviewer moving another chapter's note, but lets them rewrite its body. This needs an owner ruling, filed as #156 N3.

**Collision 5: three agents, one latent seam (refuted as a bug; recorded in §6).** A1, A6 and T-B each found that `ProjectStore.readThroughGate()` builds its gate with `figureLines: []` while the window's gate includes figure lines.

---

## 3. Findings (file:line · fix-shape · effort)

### 3.1 Runs and To resolve: #155 (new)
- **E1 [High] A piece switch mid-run drops the run's anchored findings, overwrites the report and advances the marker. VERIFIED; pre-existing; reach widened by ADR 0035.**
  - The piece switch closes and unregisters the run's document (`EditorHost.swift:1541-1547`), and no cancel follows.
  - `liveParagraphText` reads the store's open document (`Maugham/Compiler/CompilerEnvironment+Project.swift:113-115`), so `DiagnosticIngest.resolve` drops every anchored item (`DiagnosticIngest.swift:30-41`).
  - The mint only logs (`:308-319`; its comment's promise is false).
  - `diagnostics?.replace(...)` then files an empty report with the advanced marker (`CompilerOrchestrator.swift:~1004`).
  - fix-shape: ingest falls back to the run's own `reading.paragraphs`; a run with nowhere to land does not advance the marker and is recorded as "piece closed"; add a test.
  - effort: **M**
- **L1 [Low]** A press is dropped silently if the piece closes during the flush or posture wait (`CompilerOrchestrator.swift:442, 456-458`). effort: **S**
- **L2 [Low]** The piece-in-language head is not mounted `.id(docId)`, so piece A's notice and cast sheet land on piece B. `runNamed` does not ask posture again (`ResolvePieceInLanguage.swift:1007-1012, 1085-1096, 340-346, 517-520`). effort: **S**
- **L3 [Low]** `PreflightKey` lacks `isOpen` (`ResolvePieceInLanguage.swift:612-618, 790`). effort: **S**
- **L4 [Low]** Edition-row verbs are a posture snapshot refreshed only on a regroup (`ResolvePane.swift:1512-1535, 1325`). effort: **M**
- **L5 [Low]** `editionKey` stats the round file inside `body` (`ResolvePane.swift:344-355`). effort: **S**
- **L6 [Low]** `ResolveNavigation` posts the annotation event before the paragraph event, so a row on an unopened piece never selects its span (`ResolveNavigation.swift:98-106`). effort: **S**

### 3.2 Research note writers: #156 (new), #154 (commented, worse), #150 (commented, still present)
- **#154 worse [Medium] The promotion link-append replaces a moved note's body with the link. VERIFIED.**
  - The path is captured, then two awaits run, then the read; a missing file reads as `""` (`PromotionPerformer.swift:757-774, 956-970, 1063`).
  - It contradicts the rename sweep's skip (`ProjectStore+Structure.swift:811-818`).
  - effort: **S**
- **#154 T4 still present.** Tripwire 14's cell overclaims that the door "never writes afresh at a path a verb is moving". Its only pin checks the callers.
- **N1 [Medium] `update_note` is silently undone by typing in flight. VERIFIED.**
  - `ResearchNoteEditor.swift:225` skips the reload while a save is pending and never retries.
  - `ResearchNoteDoor.swift:440-452, 616-619, 672, 844-848`.
  - effort: **S**
- **N2 [Medium]** 50 or more assistant rewrites prune every writer-authored version (`ResearchVersionStore.swift:95, 420-431`). Shape verified. effort: **S**
- **N3 [Medium, ruling]** Research text asks no posture on any route, though moves and links do (`Posture.swift:84-114`; `UpdateNoteTool.swift:40`; ADR 0037:87). effort: **M**
- **N4 [Medium]** The no-door fallback is written at 8 sites with 3 guard sets. Sites listed in #156. effort: **M**
- **N5 [Medium]** The two research doors duplicate their version keep/prune and wording (`ResearchNoteDoor.swift:923-954` vs `ResearchTableHost.swift:915-951, 673-679`). effort: **S**
- **N6–N11 [Low]:**
  - **N6** The share lock is opt-in per tool; the move/link/citation tools skip it.
  - **N7** The card role is not asked again after the awaits.
  - **N8** ADR 0039 M1 omits `update_note`.
  - **N9** The phone's research-root predicate is missing (tripwire 19).
  - **N10** `moveResearchItems` raw mkdir with `try?` (`ProjectStore+ResearchMove.swift:238-242`).
  - **N11** The census prose drifted from its dictionary.
  - All effort **S**. File:line for each is in #156.

### 3.3 Figures and tables: #157 (new)
- **G1 [Medium] A snapshot figure's "source changed" can never be resolved. VERIFIED.**
  - `contentHash` is set only at `figureCreate` (`FigureDeriver.swift:160`).
  - Compare is offered only for pins (`ResolveFigureSource.swift:157`), and Refresh rewrites pins only (`FigureDocument.swift:1444`).
  - The item is durable by design (`ResolveFigureSource.swift:12-15`).
  - effort: **M**
- **G2 [Medium] Grid typing is dropped when the queued `setCell` throws. VERIFIED.** The path is `FigureGridController.swift:1088-1104 → 1481-1491 → 1535-1538`. effort: **S**
- **G3 [Medium]** There is no Mac-write / phone-read figure fixture (`PhoneFigureBookTests.swift:64-120` is Core-only and unsealed). effort: **M**
- **G4–G9 [Low]:**
  - **G4** Mac and phone disagree on the image file (`PhoneFigureBook.swift:172-176` vs `FigureTools.swift:432-442`).
  - **G5** A row-delete revive restores only the deleting Mac's slice.
  - **G6** "Accepted" is shown over a cell fold that was dropped.
  - **G7** The translation-orphan purge runs against a stale snapshot.
  - **G8** Column width has no ceiling.
  - **G9** `held` diagnostics are discarded, so a waiting row reads "cells deleted".

### 3.4 Security: #158 (new); periphery otherwise clean
- **P1 [Low]** `read_publication_page` opens an absolute `outputPath` from a synced record (`PublicationTools.swift:200-203`). VERIFIED. effort: **S**
- **P2 [Low]** `PublishPath` checks strings only and follows symlinks (`PublishFileTools.swift:13-41`). effort: **S**
- **Resolved:** 10-25 E4 is fixed (`ProjectStore.resolvedProjectPath`, `ProjectStore.swift:664-695`).
- **Clean:**
  - no MCP path writes manuscript text;
  - tripwire 10 is stronger (`MCPServer.encodeLine`, `:327-346`);
  - the updater checks codesign, then spctl, then the version, then `renamex_np`;
  - the hostile-op-log fold is clamped (`headerRows`, formula depth).

### 3.5 Architecture and rule twins: #159 (new), #106 (commented, worse)
- **D1 [Medium]** The manuscript-piece predicate is written inline 8 or more times, inconsistently. effort: **M**
- **D2–D6 [Low]:**
  - **D2** "Which piece" has three precedences; the reference-depth and unknown-id twins also differ.
  - **D3** The Comment gate restates `AnnotationOffer`.
  - **D4** `ResolveFilter.canRequest` is test-only.
  - **D5** `figureReadThrough` is `@ObservationIgnored`.
  - **D6** Dead code: `NewResearchNoteSheet`, `PromotionPerformer.isRegion`.
- **#106 worse:**
  - `ProjectWindow` is 3,386 lines with 62 `@State`; `:2054-3386` is pure static routing, an **S** mechanical move.
  - `BinderTreeSections` is 2,943 lines with about 28 types (**S**).
  - `DocumentStore` is 3,056 lines with 72 stored properties (**M**).
  - `TripwireGrepTests` is 16,078 lines.
- **Persona removal is complete in production.** `NoPersonaCensusTests` holds it; 157 mentions in test files are harmless.

### 3.6 Tests and enforcement ladder: #160 (new; follows #114/#117)
- **C1 [Medium]** About 40 rule censuses are named by no tripwire row. effort: **M**
- **C2 [Medium]** To resolve's wiring is pinned by exact source text, whitespace included. effort: **M**
- **C3–C13 [Low]:**
  - **C3** TW16 is prose-only and its cell omits `FigureRow`.
  - **C4** TW61 misses the `pieceIds` spellings.
  - **C5** TW59 is keyed by basename and matches single-line calls only.
  - **C6** TW60 sees only some pasteboard shapes.
  - **C7** TW56's file list is hardcoded.
  - **C8** DocSync resolves bare class tokens loosely, and "+N" is unchecked.
  - **C9** TW5's scope is narrower than the AREA rule.
  - **C10** Some count-shaped prose is unpinned.
  - **C11** The QuitCoordinator wiring is pinned by text only.
  - **C12** The AX-skip guard is copied 6 times.
  - **C13** AREA.md listing completeness is unenforced.
- **Clean:**
  - TW58–61 tests exist with planted controls (TW61's control works at the counter level only);
  - the 100 XCTSkips are all conditional, and the skip baseline gates them;
  - the newest seams have behavioural tests (Resolve ~10k lines, the note door ~60 tests, the table host 105, the swap tool end-to-end).
- **Gap:** #152 H1, #153 and #154 have no regression pin.

### 3.7 Doc truth: #115 (reopened; regressed)
- **DT1 [Medium]** `docs/roadmap.md:55`: the shell is shown `•`, "merge and release owed", though v0.49.0/v0.49.1 are released. Coordinator-verified. effort: **S**
- **DT2 [Medium]** There are no roadmap entries for v0.44–v0.48, ADR 0034, research per chapter, or QuitCoordinator/swap. effort: **M**
- **DT3–DT7 [Low]:**
  - **DT3** `docs/INDEX.md:40` "PDF and EPUB" (F34's sibling). Coordinator-verified.
  - **DT4** `README.md:15` "Review persona".
  - **DT5** `product.md:25` ⌘⌥N meaning, and no 0.49 shell description.
  - **DT6** `MCP/AREA.md:204` overclaim.
  - **DT7** `Stores/AREA.md:144` casing slip.
- **Fixed:**
  - F33, F34 (AREA), F35, F36, F37;
  - every `.swift` file named in an AREA.md exists, and every file in the 7 checked directories is listed (including the 35 in `Views/Resolve/`);
  - the CLAUDE.md Models row types all exist;
  - 13 guide and release-note claims match source.

---

## 4. Tripwire enforcement ladder (A4; in-repo tripwires only, memory corpus absent)

Ladder: 1 prose → 2 checklist → 3 grep/CI test → 4 type constraint → 5 impossible by construction.

| Tripwires | Now | Achievable | Action |
|---|---|---|---|
| 1, 3, 5–10, 13, 15, 20, 21, 23, 25, 32–41, 43–55, 57–61 | 3, each with a planted-offender control verified by name | 3 (4 for 10, 14, 36–39, 46, 55, 58, 59, 61) | **keep**; widen 5, 59, 60, 61 (#160) |
| 12, 24 | 4 (typed enum / private init) | 4 | keep |
| 56 | 3 + type-level `@MainActor` | 4 | keep; derive its file list (#160 C7) |
| 14 | 3, but the cell overclaims the note/table door | 4 | **fix the cell** (#154) |
| 17, 26–31 | 3, behavioural | 3 (26: grep) | keep; 26 promote-to-test |
| 2, 4, 11, 22 | 1–2 | 3 narrow (4), 4 (22) | keep as checklist; 4 promote narrow |
| **16** | 1 | 3 | **promote** (#160 C3) |
| 18 | `d_` half 3; iOS half 2 | 3 / 2 | keep |
| Uncatalogued censuses (~40) | 3 but invisible from the index | 3 + DocSync | **catalogue** (#160 C1) |

Nothing is at rung 5. None qualifies for retirement (the Chesterton fence holds).

The 10-25 ladder backlog is **closed**: F16, F22, F23, F24, F25 (names), F26, F27 and F28 are fixed, and F29 is partly fixed. All drift found this pass is again in hand-maintained prose (roadmap, README, product, an INDEX one-liner, a tripwire cell), never in a census. That is the fifth audit running with this result.

---

## 5. Binary triage (no "defer until touching the area" bucket)

| Finding | Sev | Verdict | Issue (outcome) |
|---|---|---|---|
| E1 run drops findings on piece switch, marker advances | High | **Schedule** (M) | #155 (new) |
| L1–L6 Resolve head / run edges | Low | **Schedule** (S/M) | #155 (new) |
| Promotion link-append over a moved note | Medium | **Schedule** (S) | #154 (commented: worse) |
| TW14 cell overclaims / table door span | Low | **Schedule** (S) | #154 (commented: still present) |
| Note created mid-move (R2) | Medium | **Schedule** (M) | #150 (commented: still present) |
| N1 update_note undone by in-flight typing | Medium | **Schedule** (S) | #156 (new) |
| N2 assistant rewrites prune writer versions | Medium | **Schedule** (S) | #156 (new) |
| N3 research text asks no posture | Medium | **Schedule** (M) + ruling | #156 (new) |
| N4 no-door fallback ×8 | Medium | **Schedule** (M) | #156 (new) |
| N5 door version-keep duplication | Medium | **Schedule** (S) | #156 (new) |
| N6–N11 | Low | **Schedule** (S) | #156 (new) |
| G1 snapshot source-changed unresolvable | Medium | **Schedule** (M) | #157 (new) |
| G2 grid typing dropped on throw | Medium | **Schedule** (S) | #157 (new) |
| G3 no Mac→phone figure fixture | Medium | **Schedule** (M) | #157 (new) |
| G4–G9 | Low | **Schedule** (S/M) | #157 (new) |
| P1, P2 publish MCP paths | Low | **Schedule** (S) | #158 (new) |
| D1 manuscript-piece predicate ×8 | Medium | **Schedule** (M) | #159 (new) |
| D2–D6 twins and dead code | Low | **Schedule** (S) | #159 (new) |
| File size: ProjectWindow / BinderTreeSections / DocumentStore / TripwireGrepTests | Medium | **Schedule** (S/M) | #106 (commented: worse) |
| C1 uncatalogued censuses | Medium | **Schedule** (M) | #160 (new) |
| C2 source-substring wiring pins | Medium | **Schedule** (M) | #160 (new) |
| C3–C13 | Low | **Schedule** (S) | #160 (new) |
| DT1, DT2 roadmap | Medium | **Schedule** (S/M) | #115 (reopened: regressed) |
| DT3–DT7 | Low | **Schedule** (S) | #115 (reopened) |

**Merit-drops (recorded so the next audit doesn't re-litigate them):**
- **`ReadThroughGate.owner(ofResearchPath:)` lacks `researchScopePieceId`'s `hasPrefix("pieces/")` guard** (A1). Every folder prefix it matches against is itself a `pieces/…` prefix, so the guard is redundant. No behaviour difference.
- **The store-side read-through gate passes `figureLines: []`** (A1, A6, T-B). Its only figure-adjacent store caller asks `.piece` (`ProjectStore+FigureResearch.swift:738`). This is latent and has no failure today, so it goes in §6 rather than becoming a finding.
- **Every Mac with a figure open rewrites the derived `figures/<name>.csv`** on each remote pass, which risks iCloud conflict copies of a file the app never reads (T-C). This is the same accepted precedent as the derived `.md`.
- **`renderFigures` is awaited inside every figure `commit`**, which serialises the grid queue behind a render (T-C). It is a performance observation with no budget breached, and a fuzzy perf check is a merit-drop.
- **Research tables re-mint row and column ids on every read** (T-C). This is correct by construction: a Research table carries no id-keyed notes or translations.
- **Fine on a translation-round row writes the ledger with no posture check** (A6). It writes `.maugham/` ledger state, not text, and is offered on every row by design.
- **Two action pins bumped this window are unverified** (A5; `gh api` 403). The standing `action-pins` CI job verifies them on every run.
- **64 `*ForTesting` hooks live in production sources** (A1). This is a testability-style observation, not a defect.

---

## 6. Refuted and verified-clean suspicions (so the next audit doesn't re-chase them)

- **Mac and phone disagree on figure cell identity or table shape: REFUTED.** Both key cells by stable `RowID`/`ColumnID` (`TableIDs.swift:32-41`) and fold through one `FigureDeriver` (T-C). The drift is only at file-path edges (G4, N9).
- **Concurrent cross-device edits of one figure row are whole-table last-writer-wins, like the 10-25 E2 pipe table: REFUTED.** Figures merge per cell in ULID order (`FigureDeriver.swift:93-126`). Research tables (whole-file CSV) are still whole-file LWW plus a conflict backup, by design.
- **Cell translations break after a column delete: REFUTED.** Orphans are kept and come back on revive (`FigureCellTranslation.swift:62-91`). Freshness is derived from the hash and never stored (A6, T-C).
- **Read-through is on in one surface and off in the next: REFUTED.** There is one predicate (`ReadThrough.isOn`); tree drops check every batch id; Find & Replace asks per research item (A6, A1). The store gate's `figureLines: []` is latent only (§5).
- **Seven MCP tools skip `SafeRelativePath` (10-25 E4): RESOLVED** (A5).
- **`ManuscriptIndex` is dead (10-25 E3): RESOLVED.** It has been deleted (A1).
- **An MCP tool mutates manuscript text: REFUTED.** `update_note` reaches `.note` items only; figure tools write annotation ops only (A5).
- **A persona type survives the shell rework: REFUTED.** None remains in production, and `NoPersonaCensusTests` holds it (A1, A3).
- **ADR 0036 "show without loading" is violated: REFUTED.** There is no `Document.load` / `loadManuscript` under `Views/Resolve/` (A1).
- **A hostile figure op-log line crashes the fold: REFUTED** for `headerRows` (clamped by `didSet` and the decoder, `FigureTable.swift:16, 49`) and formula depth (`Formula.swift:76-79`). Column width is unbounded but does not crash (G8).
- **The PromotionPerformer co-change with the note door is hidden coupling: REFUTED as API coupling.** It was inflated by the shallow clone's boundary commit. The real contract is implicit: path stability, the meaning of "missing", and the owner. That contract is now filed (#154 comment, #156 N4).
- **Carried, not re-chased:** the 11-22 refutations (⌘Q text loss via the close path, Restart & Update races, the bound tearing a main-actor write); the trust, registry and permit core (no decision-logic change this window).

---

## 7. Review-process notes

- **Delivery:** all nine agents returned the two-part contract on the first attempt through the harness hand-back. No map was thin, so no re-dispatch was needed. The contract was appended inside each prompt string, which fixes the 11-22 slip.
- **The maps found the High again.** E1 came from T-A's "invariants assumed" entry ("the run's piece stays registered from send to finish — guaranteed nowhere"), not from any findings list. The coordinator confirmed it in source: no cancel on close, the live-only anchor lookup, and the report replaced regardless.
- **Verification (invariant 3):** the coordinator opened source for E1, #154-worse, N1, N2 (shape), G1, G2, P1, DT1 and DT3. D1, N4 and the Lows are as the agents reported them.
- **Shallow-clone trap (new; fix the next brief).** The cloud checkout was shallow, with multiple graft roots. `git rev-list A..HEAD` silently undercounted the window (410 vs 577; 63 vs 210 for the sweep window). A boundary commit that "adds" 3,194 files inflated co-change counts, which produced one false coupling suspicion. Diff stats were unaffected because they are tree-based. **Next run:** check `git rev-parse --is-shallow-repository` first, and deepen with `git fetch --shallow-since=<last note's date − 2 weeks> origin main` before Phase 0.
- **The recurring lesson, restated.** The 11-22 note said that when a fix changes one spelling of a rule, it must change the rule's twins. This month adds the async version of the same lesson: **every await is a place where the subject can change, and each of the five new sites re-checked nothing.** A plan task that adds an await between a lookup and its use should name what it asks again afterwards. The whole-branch review should grep for `await` between a captured id/path and its write.
- **Cloud constraints honoured:** no build or smoke run; the memory corpus was unreachable; action-pin lookups were refused (403).
- **Next full audit due:** 2026-12-27 or later. Its "newest areas" brief should cover whatever ships against #155–#160, plus the 0.49.x folding head.
