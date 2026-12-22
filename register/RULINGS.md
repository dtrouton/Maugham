# Maugham — the ruling set

**GENERATED from `register/01-claims-ledger.json` (`_meta.rulings`). Do not hand-edit.**
Regenerate with `python3 register/scripts/23-generate-rulings.py` after any ruling change.

79 rulings, 4 principles.

Every ruling carries its **BASIS** — the reason it was made. The basis is load-bearing:
applying a ruling to a new case means re-checking the basis, not pattern-matching the
conclusion. Four rulings here were originally filed with a correct verdict and a wrong basis,
and two rested on a belief about the code that did not hold.

## Roots — general. A root cited beside a sub that already reaches the case is decoration.

### RULING-9 — filesystem responsibility  `RATIFIED`

> What a writer does to their project outside Maugham is their risk. What Maugham does on their behalf is Maugham's.

*applied:* Maugham never creates a symlink (verified: no createSymbolicLink anywhere) and importResearchFolder COPIES rather than links. So every symlink in a project is writer-planted, and deleting through one is the writer's risk. No defence needed; the surface is ratified, not closed.

### RULING-19 — L — layered duties: upper layers tell, lower layers protect  `RATIFIED`

> Guards at an ENTRY POINT must fail and TELL THE WRITER. Lower layers — storage, rendering, serialisation — are responsible for protecting the system and the data, and are not obliged to communicate. Redundancy between the two is correct, not duplication.

*shape:* LAYERED — the first ruling that assigns different duties to different layers rather than stating one flat rule

*basis:* Denver: 'the guards above should fail and tell the user. The responsibility at the lower level is to protect the system and data — I think this is actually a decent layered abstraction.'

*scopes RULING 7:* RULING-7 ('never misrepresent a failure') applies to WRITER-FACING surfaces. A lower layer has no surface on which to misrepresent anything. I had been applying R7 to any code path that swallowed something, which is why the renderer's skip looked like a violation.

*settles:*
  - **M1-T-041 / M1-T-042** — RATIFIED with a correct basis at last. The renderer skipping an untagged-empty note is a LOWER layer protecting the round-trip law. Previously ratified under RULING-1, whose scope is accepting at an entry point — wrong layer.
  - **extension TRAP 15** — Answered. The silent drop is correct AT THAT LAYER. The hazard it named — a future back door making the drop a live loss path — is an UPPER-layer failure and belongs there, not an argument against the lower layer's behaviour.

*corollary RULED:* A repair firing at a lower layer means a guard above did not fire — that is a BUG. Confirmed by Denver, promoted from inference to ruled. Lower layers protect silently from the WRITER, but must not be silent to the developer: a repair is a defect signal.

### RULING-20 — ROOT — honour the writer's intent; where intent is unclear, default safe  `RATIFIED`

> We trust the writer to know what they want, and we do our best to honour it. Where their intent is unclear, we default SAFE. Where their intent cannot be parsed at all, what we do must be NON-DESTRUCTIVE and easy for them to recover from and correct.

*basis:* Denver: 'A, B and C are all instances of us honouring the writer's intent — we trust them to know what they want, and we do our best to honour that. If we aren't sure about the intent we default safe. D is a case where we can't parse their intent. What we do though is crucially non-destructive — it's easy for the writer to recover from and do what they meant.'

*collapses my three candidates:*
  - **A same action, same result** — honouring intent — the writer's action means what they meant, wherever taken
  - **B container shape** — honouring intent — they chose that destination; it takes that shape
  - **C a guess never destroys** — the default-safe clause, applied where intent is uncertain

*resolves D:* M1-C-021 is NOT a defect. An empty `kind:` is intent Maugham cannot parse. Its consequence — a later `kind: location` appearing as body prose — is visible, non-destructive and trivially correctable by the writer. That is the safe default working, not a bug.

### RULING-24 — ROOT — protection is TIERED, and the boundary is economic  `RATIFIED`

> DELETING STATE IS NOT DELETING HISTORY. Protection is tiered:
  THE WORK — the prose, the screenplay, the thing being created — is protected AT ALL COSTS and is version-controlled: every change to it is retained.
  RESEARCH TEXT — a table, a note, a palette card — is versioned: its writes, the writer's and the assistant's, keep earlier versions the writer can restore (RULING-56). Research FILES — pictures, voice notes, PDFs — are recoverable but not versioned.
  Research history is held to a LOWER STANDARD than the work's, knowingly: the work keeps every change; research text keeps one version per editing run and a bounded number of them per item on each device, older ones are dropped, and a save may land without its earlier version when that version cannot be kept (the writer is told).
  INGESTED OR DERIVED material — a voice note already promoted as text, a cache, a render — is not protected; losing it costs nothing but annoyance.
The boundary is PRACTICAL ECONOMICS: images, voice notes and PDFs are large, and versioning everything would be expensive; text is cheap.

*shape:* TIERED — protection differs by asset class, not by layer or by surface

*basis:* Denver: 'there is a difference between deleting state and history… why not keep and version everything? It's just practical economics… so we have a boundary — the WORK, the prose, the screenplay, the thing that's being created must be protected at all costs. Research can be recovered, voice notes already promoted as text are losing nothing. But the work must always be protected, that's why we version control everything that happens to it.'

*basis correction:* Denver added 'for the time being we rely on the ⌘S [and] filesystem backups for [research]'. VERIFIED FALSE for the ⌘S half: allDocIds = documentIds(in: manifest.STRUCTURE) — the manuscript binder, not manifest.research — and a Checkpoint stores docPointers [docId: opId], pointers INTO op logs. Research notes have no op log, so a checkpoint could not cover them even if they were enumerated. Research's only safety net is FILESYSTEM BACKUPS, entirely outside Maugham.

*resolves GAP 2:* The op log surviving 'permanently delete' is not a contradiction of RULING-23. Trash deletes STATE; history retention is a separate contract governed by the tier. For a manuscript the history is retained BECAUSE the work is protected at all costs — consistent, not contradictory. RULING-23 stands; my reading of it was wrong.

*scopes RULING 4:* R4's 'authored words are always recoverable' now has a tier attached: absolutely for the work, best-effort for research, not at all for ingested material. Without this, R4 read as an absolute promise the architecture never made.

*explains:*
  - why manuscripts have op logs and research notes do not
  - why three implementers found hard-deleting an inbox asset acceptable
  - why CheckpointCapture walks structure and not research

*future:* Denver: 'in future we might version control parts of research too'

*amended:* 2026-11-11, Denver: accepted the drafted wording (docs/superpowers/notes/2026-11-10-ruling-24-amendment-draft.md) for the RESEARCH line and the boundary line, extended to palette cards by his answer to P2 ('version'), and added 'we might need to be clear we accept a lower SLO on note history compared to manuscript', which became the LOWER STANDARD line. Before the amendment the RESEARCH line read 'RESEARCH is recoverable but not versioned.' and the boundary line ended '…would be expensive.' The 2026-08-02 statement's own future clause anticipated it ('in future we might version control parts of research too'); RULING-56 (2026-10-30) set the direction. Same day: P1 — a canvas Rewrite keeps a version and no longer a Trash entry, landing only once that version is kept (M6-PR-037); P3 — the save rule when a version cannot be kept stays as built (a timed autosave waits; a save at a note switch, close, ⌘S or a move lands with a notice), which the LOWER STANDARD line records.

## Sub-rulings — prefer these. Name the MOST SPECIFIC that reaches a case.

### RULING-1 —   `—`

> Maugham MUST NOT accept, through any of its own entry points, content it cannot read back faithfully. The refusal must be visible at the point of entry rather than discovered later.

*scope:* every entry point Maugham itself offers — the editor, MCP writes, canvas promotion, inbox promote

*rationale:* Product-level, from the constitution's 'the words are safe'. The writer must never be able to create, from inside the app, content that will later be eaten. Stated by Denver as: 'this is what makes it important there isn't a foot gun and people can't enter things that will get eaten within Maugham'.

### RULING-2 —   `—`

> A file on disk MAY contain content Maugham drops when reading it. That is acceptable. The fidelity obligation is on the ENTRY POINTS, not on the file.

*scope:* the parse path, for files arriving from outside — hand-edits, imports, sync

*rationale:* Consistent with the existing hard invariant that external .md edits are not honored and the model owns the file. Deliberately NOT symmetric with RULING-1: strictness applies where a person can act, tolerance applies where a file arrives.

### RULING-3 — E — What is on disk stays legible to the writer  `DEFERRED`

> Filename legibility for non-Latin scripts is NOT YET DECIDED. Today a title producing no ASCII slug yields `NN-untitled.md`, and that is accepted as an interim state — not because it is right, but because multilingual first-language support has not been scoped across the app.

*consequence:* A writer working in Japanese, Russian, Greek or Hebrew has a project folder that is opaque outside the app. This is now a known and accepted limitation rather than an unexamined defect.

* superseded verdict:* DECLINED

*revisit when:* a full cross-app review of multilingual first-language support is undertaken

*correction note:* Originally recorded as DECLINED, which read as a permanent product position. Denver's actual basis is that the governing decision has not been made. A deferral and a decline look identical in the code and are entirely different in the register.

### RULING-4 — A — Nothing is lost without a trace, and loss is recoverable  `RATIFIED_NARROWED`

> Words the writer authored are ALWAYS recoverable. Derived or transient material — a failed transcription, a superseded render, a cache — may be dropped, but the drop must be reported. Recovery is guaranteed only where the writer would look for it.

*consequence:* Every case must be classified as authored or derived, and the line will be argued. A trash-restore that fails with the words intact on disk is a defect under this ruling; a discarded cache is not.

*scope clause added:* Recoverability is owed against ACCIDENTS and against MAUGHAM'S OWN ACTIONS. It is not owed against the writer's own deliberate deletion, which is intent to be honoured (RULING-23).

### RULING-5 — F — What Maugham does on the writer's behalf carries a higher duty  `RATIFIED_STRICT`

> A suggestion whose quoted phrase can no longer be found in the writer's paragraph MUST NOT be applied. It is refused, the writer is told why, and they may ask again. Maugham never guesses where an AI-authored change belongs.

*consequence:* A suggestion the writer still wants becomes unusable after any nearby edit — accepted deliberately as the price of never mis-placing AI text. Directly closes the verified mis-splice defect.

### RULING-6 — C — The writer's text is theirs; presentation is ours  `RATIFIED`

> Stored text is never changed by a formatting convention. An EDITING surface renders as-typed, because a caret indexes into the source and display substitution desyncs it. A READING surface may present the form's conventions. EXPORT is a reading surface that produces an artifact for someone else, so the convention is offered to the writer as an option at publish time rather than chosen for them.

*consequence:* The phone reader's uppercase is ratified, not accidental. The Mac editor's as-typed rendering has a stated reason (the caret). Export gains an option it does not have today.

*provenance:* Recovered from commit de1b69d7 + Maugham/Editor/AREA.md (that text now in docs/history/editor.md): display-time uppercase was BUILT and REJECTED for cursor-positioning reasons; a dead ScreenplayLayoutManager relic was deleted 2026-06-10. The split was considered, not cheap.

### RULING-7 — B — A failure must be reported as what it is  `RATIFIED_BY_DEFAULT`

> Maugham never misrepresents a failure. Unreadable is never presented as empty. A refusal names its real cause. An empty replacement reads as a deletion. A capture this build cannot handle says so rather than appearing broken.

*consequence:* No product trade-off; consistency work only.

*scope clause added:* A surface is WRITER-FACING if what it returns reaches the writer without an independent check — including anything served to Claude (RULING-21).

### RULING-8 — D — One question, one answer, on every surface and every path  `RATIFIED_BY_DEFAULT`

> Where the same product question is answered in more than one place, it has one answer. A second surface or a second code path may not answer it differently.

*consequence:* A meta-rule: cheap to state, expensive to enforce. It is what makes the 17 INCONSISTENT findings defects rather than observations.

*sameness clause RULED:* Two situations that merely look alike may legitimately differ. Sameness is judged from the WRITER'S question — whether the writer is asking the same thing — never from whether the code paths differ. (Recommended by the phase-22 audit and cited by RECONCILE.md discipline 5 before it was written; ruled by Denver 2026-08-08. R8 was unqualified until this date — filings made before it, including M4-RW-019's, weighed an escape clause that did not yet exist.)

### RULING-10 — C/E — a slug collision rewrites the writer's title  `CLOSE`

> When a Collection piece's slug collides, Maugham appends a number to the writer's TITLE (`第二章` -> `第二章 2`) in the binder and manifest. Accepted as an interim state.

*basis:* Multilingual first-language support is not a decided product scope. Some of it falls out and works; this does not. Explicitly accepted on that basis rather than defended.

*revisit when:* the same cross-app multilingual review as RULING-3

*tension noted:* Sits against RULING-6 (stored text is never changed by a formatting convention) — a title is stored text, a slug is a filename convention. The tension is accepted knowingly, scoped to the undecided area, not resolved.

*compounding:* RULING-3 + RULING-10 together mean a non-Latin-script writer can distinguish their chapters neither in the binder nor on disk. That is now a stated interim cost with a named trigger, rather than two unrelated accidents.

* superseded verdict:* DEFERRED

*reclassified by:* RULING-16

*reclassification note:* Closeable without the deferred multilingual decision: make addLoosePiece behave like addResearchTextNote — dedupe the FILENAME, never the writer's title. Fixes the Latin-script case (two same-titled pieces) and the Japanese case for free. RULING-3 remains genuinely deferred: filenames stay illegible for non-Latin scripts until multilingual is scoped.

### RULING-11 — G — Maugham's own bookkeeping must never alter the writer's intent  `RATIFIED`

> Maugham stores invisible metadata inside the writer's text — paragraph anchors, task anchors, structural framing. Adding, removing or interpreting that metadata MUST NOT change what the writer meant, in either direction: not what they see, not what is stored, not what Claude is shown.

*basis:* Denver: 'our implementation is impacting what the writer's intent was — and that's the thing we really want to honour when we're messing about with the metadata.'

*settles:*
  - **MarkdownDisplayFilter word fusion** — stripping a task anchor also eats the preceding character, so 'very <!--t-…-->angry' displays as 'veryangry'. Remove the marker; collapse a RESULTING double space; never fuse. Also fixes what Claude is served, which is the root of the mis-splice.
  - **M1-C-023** — a writer-typed blank line before `kind:` is eaten because it is indistinguishable from the renderer's own structural pad. Same shape: Maugham's bookkeeping destroying a deliberate mark. Now a DEFECT, not a quirk.

*relation to RULING 6:* RULING-6 governs formatting CONVENTIONS and stored text. RULING-11 governs Maugham's own INVISIBLE METADATA and writer intent. Strictly stronger: it covers what the writer sees and what Claude reads, not only what is saved.

### RULING-12 — platform scope  `BASIS_INVALIDATED`

> A CRLF-terminated card parsing as one line and losing every field is accepted as an interim state. The basis is PLATFORM SCOPE, not fidelity: there is no Windows Maugham client, so CRLF means the file was touched by something that is not Maugham (RULING-9 — outside the app is the writer's risk).

*revisit when:* Windows gains official app support, at which point CRLF becomes a first-class input and this becomes a defect

*corrects:* My earlier filing of M1-C-024 as ACCEPTED_LIMIT under RULING-2. The verdict was right and the REASONING was wrong: RULING-2 tolerates content Maugham cannot represent, and a line ending is not that — every field in a CRLF file is perfectly representable. Under my basis it stays accepted forever; under the real basis it expires with the platform decision.

* superseded verdict:* DEFERRED

*evidence:* ParagraphParser recognises \n, \r, \r\n, NEL, LS and PS as line terminators — deliberately, documented, and pinned by PerfFastPathDifferentialTests. Maugham has already decided CRLF should work, for manuscripts. 14 sites do not follow: PaletteCard, MarkdownBlockParser, TranslationDeriver, TaskDeriver, Document+Tasks (x2), ProjectSearchEngine, OpLogStore, BackupSignature, UpdateInstaller, Promotion, CanvasRenderer, ScrapText (x2).

*consequence:* Under RULING-8 this is one question with two answers in the codebase — a defect today, independent of any Windows client. Needs re-ruling on the corrected basis.

### RULING-13 — H — losing identity must not orphan what was attached to it  `RATIFIED`

> When a paragraph's identity is not recovered, its annotations MOVE WITH THE TEXT and are marked STALE. They are never silently detached or archived. Staleness is a signal to the author, who decides whether each one still applies.

*basis:* Denver: 'this is actually a decision we made a long time ago, when fewer things depended on it. Back then this was not a big deal, now I think it's a potential bug. What I'd expect is those annotations move to the new paragraph but get set as STALE as they may no longer be able to be applied, but the author should make that call.'

*reuses existing:* `isStale` already exists for a suggestion whose text changed under it. This extends the same concept to an annotation whose PARAGRAPH changed under it. No new vocabulary.

*consequence for the threshold:* The 0.6 shingle threshold stops being a CORRECTNESS boundary and becomes a heuristic. A wrong identity decision is now recoverable — the annotation is present and marked, not archived elsewhere. Several ShingleMatcher findings drop in severity.

*settles:*
  - ShingleMatcher: whose notes survive when two paragraphs are joined — all of them, marked stale
  - ShingleMatcher: a split is not a rename — annotations follow the text, marked stale
  - ShingleMatcher: 'the obligation to make a loss visible extends to notes' — satisfied by the mark
  - the archive-list discovery problem: there is nothing to discover late, the mark is in place

*open half:* Whether Maugham's OWN smart-typography substitution costing a short paragraph its identity is separately forbidden by RULING-11. Proposed, not asserted — smart typography is an opted-in feature, not metadata, so the R11 reading is a stretch.

*status 2026 12 11:* Joins and splits are plan 2's (milestone 'recorded, not guessed', RULING-76). Plan 1 records which paragraph survives a join (the upper) and which half keeps its identity at a split (the first), from the editor's edits, but writes no join or split record: the absorbed paragraph's notes are still archived as before, and the new half carries none. Plan 2 adds the records (schema 13, paired release) that move notes along a join or split, marked stale, as this ruling says.

*status 2026 12 18:* Built for joins and splits (on the branch `claude/recorded-not-guessed`, unreleased; ships in v0.52.0 with phone-v0.20.0 (schema 13, a paired release)): a note on a paragraph joined into another moves to the survivor and reads Stale "joined"; a span note follows its words to a split's new half and reads Stale "split"; a note on a paragraph the fallback guessed reads Stale "guessed" (M9-OL-065). Mac, phone and MCP agree (one fold).

### RULING-14 — I — promotion is an ingestion boundary  `RATIFIED`

> Promoting a capture is about getting data INTO Maugham. Once inside, the result is an ordinary project artifact — research item, palette note, canvas scrap — and is moved, renamed and deleted by the ordinary rules. There is no reverse-promote.

*basis:* Denver: 'this is fine because this is getting the data into Maugham — once in Maugham it's on us to have the ability to move that import around (and you can do that now, as I ran into this issue and decided that was the right fix). It becomes another piece of research or whatever and can be acted on in the same way.'

*collapses:* Replaces a special case (un-promote machinery, per-destination dedup policy) with a general one already built. Settles InboxEntry #9 and largely dissolves #5.

### RULING-15 — J — delete is normalised: nothing is unlinked  `RATIFIED`

> Maugham does not delete a file. It moves it to trash, from which the writer can restore it — and, for a capture, re-ingest it. This is the single meaning of delete across the app.

*basis:* Denver: 'we don't delete the file on disk, we move it to trash… that might be cleanest as we normalise how we think about delete.'

*immediate defects:*
  - InboxStore:250 promoteToResearch — FileManager.removeItem on the inbox asset (hard unlink)
  - InboxStore:315 palette promote — same
  - InboxStore:396 canvas promote — same

*recovery path:* restore from trash, then re-ingest — which RULING-14 makes sufficient

### RULING-16 — K — a deferral is a hold, not a licence  `RATIFIED`

> A deferral MUST NOT be used as the reason to leave an unrelated surface open. Anything closeable independently of the deferred decision is closed now. The deferred area is opened later intentionally and in scope — not found already occupied by things that drifted in while it was parked.

*basis:* Denver: 'if something is deferred we should try to avoid depending on it for closes — that's a surface area that should later be opened intentionally in a scoped way rather than left open for anything else to happen in between.'

*operational:* For every DEFERRED ruling, ask: what is currently justified by this deferral that does not actually depend on it? Close those.

*immediately found:*
  - RULING-10 (title mutation) was sheltering under RULING-3's multilingual deferral. The correct behaviour already exists one file over in addResearchTextNote; converging is not a multilingual feature. Reclassified DEFERRED -> CLOSE.
  - RULING-12 (CRLF) was deferred on platform scope — but ParagraphParser is ALREADY deliberately CRLF-safe (Character.isNewline's full set, pinned by PerfFastPathDifferentialTests). The decision was made long ago for manuscripts. 14 other sites split on a literal newline. The inconsistency is internal and closeable now; the Windows question is not what is holding it.

### RULING-17 — inbox transcription  `RATIFIED`

> A failed transcription is NOT retried automatically. `.failed` sits outside the worker's eligible set, deliberately, so a corrupt file is not hammered. The writer asks for a retry. This is correct behaviour now.

*basis:* Denver: 'this is something which I'd say is correct behaviour NOW — and the ruling confirms this. Could it be a better experience, yes — but that's enhancement not bug.'

*enhancement noted:* Distinguishing transient failures (model not downloaded, machine busy) from permanent ones (corrupt audio) and re-running the transient ones would be a better experience. Recorded as an ENHANCEMENT, not a defect.

### RULING-18 — (rejects a candidate family)  `RATIFIED`

> Paragraph identity is computed on the text as it is, whoever changed it. A transformation the writer OPTED INTO — smart quotes, em-dash and ellipsis replacement, any configured auto-format — is the WRITER'S edit, not Maugham's, and carries no special duty.

*basis:* Denver: 'I rule 2 as these are options the writer has asked for.'

*verified:* TypographySettings.smartQuotes / emDashAutoReplace / ellipsisAutoReplace are per-project settings with a Settings tab and a project sheet. The writer switched them on.

*rejects:* The candidate family 'an edit Maugham makes on the writer's behalf carries a higher duty'. It dissolves: the category is mostly empty once opted-in transformations are attributed to the writer.

*boundary it draws:* DID THE WRITER ASK FOR THIS TRANSFORMATION?
  yes -> it is the writer's edit. Ordinary rules. (smart typography, configured auto-format)
  no, and it is invisible bookkeeping -> RULING-11 (anchors, structural framing)
  no, and it is AI-authored text -> RULING-5 (a suggestion whose phrase is gone is refused)
This is the line between R11 and R18, which was previously undrawn — I had been treating every transformation Maugham performs as Maugham's.

*consequence:* The verified case stands and is accepted: '"Go."' -> '“Go.”' scores 0.500 bigram overlap, below the 0.6 reuse threshold, so a two-word line of dialogue gets a fresh id. Under RULING-13 its notes follow and are marked stale. The writer may re-adjudicate a note on a line they did not consciously change — accepted, because they asked for the transformation that changed it.

### RULING-21 — RULING-7 scope — Claude is part of the writer's surface  `RATIFIED`

> What Maugham serves to Claude IS a writer-facing surface for the purposes of RULING-7. A surface is writer-facing if what it returns reaches the writer without an independent check — including anything served to Claude. An ANSWER about the writer's content must be true; only a REPAIR may be silent.

*basis RULED:* Denver: 'there are probably bigger risks in Claude clobbering something not realising it's not appending — which is where this could bite… we have made Claude part of the writer's surface.' The operative harm is that Claude ACTS on what it is served, not that the writer forms a false belief.

*basis ARGUED and partly set aside:* The sweep agent argued from false belief — that interposing Claude launders the harm rather than diluting it. Denver's own reaction: 'if Claude told me a note was empty that I knew wasn't, I'd assume the MCP was broken and go check manually.' So the false-belief harm is WEAKER than argued; the acting-on-it harm is stronger. Same verdict, different and better basis.

*verified:* The named risk is LATENT, by construction. add_note CREATES a note (addResearchTextNote) and writes the body to the freshly-created file; it never writes to an existing one. Only two MCP tools write and both write into the planning plane — manuscript text is reachable from neither (CLAUDE.md hard invariant). RULING-21 is therefore PROSPECTIVE INSURANCE: it becomes load-bearing the day a write-to-existing-note tool is added.

*requires:* RULING-7 gains the scope clause explicitly. Its scope was previously settled by argument, which meant it would be re-argued in every sweep and different modules would land on different sides — the sweep agent's own recommendation, which held either way it was ruled.

### RULING-22 — M — never surprise the writer  `RATIFIED`

> Maugham should never surprise the writer. Controls are unambiguous and DO WHAT THEY SAY. Where an action is complex or its consequences are confusing, that warrants an additional confirmation prompt.

*basis:* Denver, verbatim.

*relation to RULING 7:* R7 governs FAILURES — never misrepresent one. R22 governs SUCCESSES — never let one differ from what the writer understood. Together: Maugham tells the truth whether or not something went wrong. R7's scope gap (it reaches only failures and refusals) is what left the six cases below settled by a root only.

*scope:* the writer forms an expectation from what Maugham showed, said or labelled, and the outcome differs from it

*settles IN SCOPE:*
  - **rewind label — FIXED 2026-08-08 (7f741db4), historical evidence only**: 'Rewind to before this…' did ops.prefix(THROUGH: idx) — inclusive — landing AFTER the op; the deep-link now posts the PREDECESSOR op (HistoryPane.predecessorIndex) and the old line numbers no longer hold. The disposition below records the ruling; do not file from this bullet
  - snapshot impact count
  - stale cursor silent no-op
  - unmentioned auto-archive
  - promotion duplicate

*OUT OF SCOPE on the scope test:*
  - **annotations-pane provenance** — the pane does not distinguish Maugham's auto-archiving from the writer's own. Nothing the writer expected failed to happen — this is an ABSENCE OF INFORMATION, not a mismatch between expectation and outcome. R22's scope does not reach it. It wants a separate clause: 'where Maugham resolves something on the writer's behalf, the resolution is labelled as Maugham's wherever it appears.' Left UNRULED rather than swept in.

*escalation clause:* 'complex or confusing warrants an additional confirmation' bears directly on rewind, which is the most complex action in the app and the source of four of these six.

*disposition M4 RW 002 RULED:* Denver, 2026-08-08: fix the BEHAVIOUR, not the label. 'Rewind to before this…' must land BEFORE the selected op (exclusive) — the label already says what a writer wants: pick the change you regret and land before it. First defect taken through the claim→fix→re-verify loop.

### RULING-23 — trash retention  `RATIFIED`

> Trash destroying its contents is Maugham HONOURING the writer's intent — they chose to delete. The retention window is leeway to change their mind, not a promise of permanence. Losing trash is not a defect.

*basis:* Denver: 'clearly the trash should destroy — this was the writer's intent on delete. We pause the actual deletion to give them some leeway to change their mind. But the writer losing trash is not a defect, it's us honouring their intent… having hit delete and having it turn up in something called trash I'm somewhat expecting it to do [that] at some point.'

*enhancement conceded:* Showing time remaining on a trashed item would be better — 'I'd concede the point that it's nicer to know when'. Recorded as an ENHANCEMENT under PRINCIPLE-2, not a defect.

*sharpens RULING 4:* R4's 'words the writer AUTHORED are always recoverable' means recoverable FROM ACCIDENTS AND FROM MAUGHAM'S OWN ACTIONS — not recoverable forever from the writer's own deliberate deletion. Without this clause R4 and R23 read as a contradiction; with it there is none.

*premise corrected:* I reported that the op log surviving 'permanently delete' meant R23 was made on a false premise. RULING-24 shows the error was mine: deleting state is not deleting history, and the two have different contracts. R23 stands as ruled.

### RULING-25 — N — annotations ride the writer's history  `RATIFIED_FROM_OPTIONS`

> Annotations — comments, tasks, suggestion status — are protected to the same standard as the work they annotate. Anything Maugham closes on the writer's behalf when they travel through their history is reopened when they travel back. Time travel never costs an annotation permanently or silently.

*basis:* Denver, 2026-08-08, ruling on GAP-R1 as presented: chose SYMMETRIC TRAVEL — annotations are protected to the same standard as the work; anything Maugham closes on the writer's behalf during time travel is reopened when they travel back — over 'marked stale, never closed' (GAP-R6's shape) and 'recoverable by hand' (GAP-R2's shape).

*resolves GAP R1:* RULING-24's partition (the work / research / ingested) had no class for annotations — a tiering root with a hole in the middle of its own domain. This places them: for the travel case they inherit THE WORK's standard. M4-RW-019 — a forward rewind returns the paragraph and the pane task but leaves the comment archived, permanently and silently — is a clean DEFECT under this ruling, no longer settled by RULING-8 alone.

*scope:* Maugham closing an annotation on ITS OWN initiative during history travel — rewind auto-archive and the return journey. The writer's own archive/resolve actions are their intent (RULING-23's shape) and are untouched by this ruling.

*relation to RULING 13:* R13 governs lost IDENTITY: annotations move with the text and are marked STALE, the author adjudicates. This ruling governs TIME TRAVEL, where identity is not lost — the paragraph genuinely did not exist yet at the travelled-to moment. Complementary, not overlapping. GAP-R6's proposal to stretch R13 over the travel case is superseded by this ruling.

*relation to GAP R2:* A Reopen action on the annotations pane (GAP-R2) remains an open surface question, but symmetric travel removes the rewind case's dependency on it: the return journey itself is the recovery route.

*provenance note:* Ruled via a structured question with a recommended option (accepted). The option labels and ALL surrounding rationale text are the agent's, ratified by Denver — a materially weaker basis than the interview-era rulings, whose bases are Denver verbatim. Weigh accordingly when this ruling's basis is load-bearing for a novel case; where the basis is decisive and thin, ask rather than extrapolate.

*scope boundary note:* 'Symmetric travel' compensates MAUGHAM'S OWN travel-archives. Lifecycle ops never ride the timeline prefix: rewinding back past the writer's own archive op does not reopen it (their intent has duration, RULING-23's shape). The accepted-then-archived case, recorded here as unruled from 2026-08-08 until later the same day, is now RULED by RULING-26: forward travel restores it to .accepted. Two edges stand: the genuine-no-op restore path returns before the return journey runs, and the reopen is direction-agnostic (any .rewind restore whose target contains the anchor paragraph).

### RULING-26 — N — accepted status rides travel too  `RATIFIED_FROM_OPTIONS`

> Travelling forward past an accept restores the suggestion to ACCEPTED, not merely to present. Where Maugham itself closed an annotation during history travel, the status it had at the travelled-to moment is what returns: full symmetry extends to accepted suggestions whose paragraph and applied text come back.

*basis:* Denver, 2026-08-08, structured question presented WITHOUT a recommendation (ratification-drift mitigation): chose 'Restore to accepted — full symmetry; status rides travel for everything Maugham itself closed' over 'stay archived' (the shipped behaviour) and 'reopen to open'.

*resolves:* The accepted-then-archived residual (independently confirmed blind, reconciliation/Rewind.verification-2026-08-08.json). RULING-25's wasOpen guard was the recorded boundary of the unruled case; this rules it.

*mechanism note:* The status-only .claudeAccept re-emission already exists — it is the rewind-undo's own instrument (Document+RewindUndo re-accepts with empty changes). Step 9 gains an accepted branch beside the reopen branch.

### RULING-27 — O — a missing moment is honoured approximately, never silently replaced  `RATIFIED_FROM_OPTIONS`

> A moment the writer selected in their history that no longer exists restores to the NEAREST SURVIVING MOMENT, the notice names what happened ('that exact moment is gone — restored to the nearest'), and the notice itself carries REVERT — the surfaced undo, one click at the moment of surprise. A missing moment is never quietly replaced by the present.

*basis:* Denver, 2026-08-08, structured question presented WITHOUT a recommendation: chose 'nearest surviving moment' — and ADDED the revert requirement unprompted; it was not among the offered options. The strongest provenance of the questionnaire era: the augmentation is Denver's own, verbatim in intent ('2 but with an option to revert'). The revert-form refinement (in the notice, not just ⌘Z) was recommended and accepted.

*settles:* GAP-R4. M4-RW-003/M4-RW-008/M4-RW-022's silent restore-to-the-present — already a defect under RULING-22 — now has its ruled replacement: nearest, named, revertible.

*relation to RULING 19:* If the vanished-cursor case proves impossible by construction (the UNTRACED note suggests the mirror always contains the cursor), R19's corollary still applies to the DERIVER's silent fallback — a repair defending nothing is deleted, and the nearest-moment behaviour lives at the restore boundary where the writer can be told.

### RULING-28 — M — the collateral report has two halves  `RATIFIED_FROM_OPTIONS`

> An operation that changes more than the writer asked about states the FULL set of collateral changes BEFORE they commit AND confirms what it actually did AFTER. Both halves ship: the confirmation names archives and reopens alike; the post-restore report confirms them. Naming one class of collateral change and omitting another is worse than naming none.

*basis:* Denver, 2026-08-08, structured question, no recommendation marked: chose 'Both halves' — the gap's own proposed text — over toast-only and confirm-only.

*settles:* GAP-R5. ProjectWindow's `_ =` discard of RewindRestoreResult (the truth produced and thrown away) is now a clean defect; RewindWindow's confirm-time impactSummary omitting reopens and archives is the other half of the same defect.

### RULING-29 — H — resolution is the writer's to reverse, from the surface that shows it  `RATIFIED_FROM_OPTIONS`

> Any archived or rejected annotation can be reopened by the writer from the annotations pane. Resolution is the writer's to reverse — whether Maugham made it or they did. A single undo immediately afterwards is not a recovery route; it expires. The pane action does not.

*basis:* Denver, 2026-08-08, structured question, no recommendation marked: chose 'Reopen for all archived' over Maugham-archived-only and no-pane-action. Matches RULING-13's basis: staleness and resolution are signals to the author, 'who decides whether each one still applies'.

*settles:* GAP-R2. Document.reopenAnnotation gains its first non-undo production caller; reopening a withdrawn annotation stays out of scope (withdraw is absence from the projection, a different act).

### RULING-30 — P — a blank replacement is a deletion, said plainly  `RATIFIED_FROM_OPTIONS`

> A suggested change with a BLANK replacement is a legitimate suggestion to DELETE the paragraph — and it must read as exactly that on every surface ('suggests deleting this paragraph', never an empty preview). Accepting it deletes; the writer knew, because RULING-7's clause ('an empty replacement reads as a deletion') was honoured everywhere.

*basis:* Denver: recommended option accepted — the recommendation followed RULING-7's existing text.

*settles:* GAP-A1. The blank-suggestion claims filed NO_RULING_REACHES are re-file candidates.

### RULING-31 — Q — a resolution's reason is part of the note's history  `RATIFIED_FROM_OPTIONS`

> When a rejected annotation is reopened, the written rejection reason stays visible on the annotation as part of its record ('previously rejected: …'). The writer's authored words stay where they would look for them.

*basis:* Denver, no recommendation offered: chose 'keep it as history' over discard and on-demand.

*settles:* GAP-A3. The RULING-29 pane-Reopen fix must carry this.

### RULING-32 — R — the typing sweep reports at the pause  `RATIFIED_FROM_OPTIONS`

> When deleting a paragraph archives open notes, Maugham says so in a BATCHED, quiet summary at the writing pause (the burst boundary): 'While you edited: 3 notes archived.' Silent in the moment — typing flow is never interrupted — and never a prompt.

*basis:* Denver, no recommendation offered: chose the batched third option over tell-at-the-time and silent-but-recoverable.

*settles:* GAP-A4; gives M5-AN-041 its specified replacement behaviour.

### RULING-33 — S — status and manuscript may not disagree  `WITHDRAWN`

> When concurrent lifecycle acts race (accept on one device, reject on another), the STATUS WINNER ALSO DECIDES THE TEXT: a reject that beats an accept carries the inverse, removing the applied change so the note's status and the manuscript agree. REVISIT at the collaboration milestone — this is the correct version of today's semantics, not the final word on collaborative conflict.

* superseded verdict:* RATIFIED_FROM_OPTIONS

*withdrawn:* WITHDRAWN 2026-12-01 (Denver). The statement is kept as ruled and no longer binds: no merge changes a paragraph to settle a note, and a reject that beats an accept makes the merge write nothing. Such a reject leaves the note rejected and the words in the text until the writer takes them out. The repair this ruling authorised was removed; it could not tell the writer's typing from the accept's own text. No ruling replaces it.

*withdrawal basis:* Denver, 2026-12-01: 'this feels like we are maybe getting into an area where something is maybe clashing in intent', then 'yes' to removing the repair. The removal is a ratified option (the agent's option text, Denver's yes): RULING-25's weaker basis, not a verbatim ruling. Weigh it accordingly. Design: docs/superpowers/specs/2026-12-01-remove-reject-repair-design.md.

*basis:* Denver verbatim: '1 but also 4 — 1 is the more correct version of what happens now but we may want to revisit.' A composed answer: the semantics ruled, the revisit clause attached (RULING-3's deferral pattern). No recommendation was offered.

*shape:* CONVERGENCE — the first ruling proved by a TLA+ model before it was made

*settles:* GAP-A7 / FM-3: the fix is authorised (models are the acceptance tests); the surface-the-conflict option is explicitly NOT chosen for now.

*revisit when:* the collaboration milestone is scoped

### RULING-34 — J — delete is normalised for annotations too  `RATIFIED_FROM_OPTIONS`

> A deleted (withdrawn) annotation is recoverable later: it lands in a findable Deleted view in the pane and can be restored. RULING-15's single meaning of delete extends to annotations; the op log already retains everything — this is surfacing, not new storage.

*basis:* Denver: recommended option accepted (RULING-15 + RULING-25 coherence).

*settles:* GAP-A2.

### RULING-35 — H — a stale mark and no dead controls  `RATIFIED_FROM_OPTIONS`

> A resolved annotation whose paragraph is deleted stays in the pane as history, gains the STALE mark, and its dead actions are DISABLED with the reason ('its paragraph was deleted'). Nothing renders an enabled control that silently does nothing.

*basis:* Denver: recommended option accepted (RULING-13's vocabulary + RULING-22's conviction of M5-AN-030).

*settles:* GAP-A5; specifies M5-AN-030's fix shape.

### RULING-36 — T — the timeline is the writer's own, under any clock  `RATIFIED_FROM_OPTIONS`

> Time travel is required to be CORRECT under clock skew: the live op list stays sorted across merge-then-append, and a rewind's prefix is always the writer's real timeline — never the peer's text. The fix is cheap and the feature's whole job is showing history faithfully.

*basis:* Denver: recommended option accepted, over accepted-limit-until-collaboration and parked-on-ROI.

*settles:* GAP-A6 + the formal spike's §5.1 (merged). M5-AN-046/047 become clean defects with a specified fix.

### RULING-37 — M — an action that changes nothing costs nothing  `RATIFIED_FROM_OPTIONS`

> A Restore that changes nothing costs the writer nothing: the undo-history clear happens only once the restore is certain to change something, and Restore is not offered when there is nothing to do.

*basis:* Denver: recommended option accepted; the module's own comment conceded 'zero benefit'.

*settles:* GAP-R3. M4-RW-021's VIOLATES filing stands and its fix is specified (joins the RULING-27/28 loop's territory).

### RULING-38 — J — a blocked restore still hands the writer their item  `RATIFIED_FROM_OPTIONS`

> A restore blocked by an occupant restores BESIDE it under a distinguishing name, both visible; nothing is overwritten and nothing is refused. The dedupe-the-filename pattern (RULING-16's reclassification of RULING-10) applied to restore.

*basis:* Denver: recommended option accepted.

*settles:* Trash GAP-1; specifies M3-TR-027's fix.

### RULING-39 — K — retention stays quiet policy; its bugs are still bugs  `RATIFIED_FROM_OPTIONS`

> Op-log history retention through Permanently Delete / Empty Trash / the sweep stays silent policy — it is the work's protection (RULING-24 tier 1) and the current labels are acceptable. No new UI is owed. The invisible-immortal trash entry (meta.json never landed → unlistable, unsweepable, forever) is a plain DEFECT to fix regardless.

*basis:* Denver, no recommendation offered: chose keep-retention-fix-only-the-bugs over honest-label-plus-true-destruction and destroy-history-too.

*settles:* Trash GAP-2. M3-TR-021's sweep-by-list bug is authorised for fixing; M3-TR-049 stands as policy.

### RULING-40 — M — one gesture, one restore  `RATIFIED_FROM_OPTIONS`

> Whatever one delete action removed — one item or fifty — one restore returns, or it refuses and says why. The command is action-scoped and its label follows ('Restore Last Deletion'). It never returns part of a deletion and reports nothing about the rest.

*basis:* Denver, no recommendation offered: chose action-scope over label-is-honest and both-commands.

*settles:* Trash GAP-3; convicts M3-TR-037's single-item scope with a specified replacement.

### RULING-41 — C — the binder and the disk agree after a restore  `RATIFIED_FROM_OPTIONS`

> A restored item that cannot go home lands where the binder says it is, and no folder the writer deleted is silently re-created on disk. The phantom folder that later blocks the folder's own restore is never made.

*basis:* Denver: recommended option accepted.

*settles:* Trash GAP-4; specifies M3-TR-039's fix.

### RULING-42 — A — a restore that returns less says so  `RATIFIED_FROM_OPTIONS`

> A restore that returns less than was deleted names what it could not return, at the moment of the restore. Writer-authored arrangement (order, nesting, titles) counts as something returned or named — RULING-4's report-the-drop shape with the right subject.

*basis:* Denver: recommended option accepted.

*settles:* Trash GAP-5; M3-TR-040's fix specified.

### RULING-43 — G — the writer's Trash shows the writer's deletions  `RATIFIED_FROM_OPTIONS`

> The Trash pane shows things the writer deleted, full stop. Maugham's own safety copies and internal artifacts do not appear there. (And the underlying generalisation stands: a trash entry that cannot restore wiring-included is not offered a Restore that claims success.)

*basis:* Denver: recommended option accepted.

*settles:* Trash GAP-6; M3-TR-042's fix specified.

### RULING-44 — K — trash owes no expiry warning  `RATIFIED_FROM_OPTIONS`

> No warning is owed before trash expires: the writer chose to delete, trash is leeway, and they expect it to empty (RULING-23's own basis, now extended to the warning question). Showing time remaining stays the conceded enhancement RULING-23 already records — nice, not owed.

*basis:* Denver, no recommendation offered: chose no-warning-owed over show-and-warn and clock-pauses-while-absent.

*settles:* Trash GAP-7. M3-TR-019/-020/-050 stand as COMPLIES; the retention contract is closed as ruled-quiet.

### RULING-45 — J — delete has one meaning for every row, including links  `RATIFIED_FROM_OPTIONS`

> A research link is restorable like everything else: deleting it creates a trash entry (its URL and title are trivially storable) and restore returns it. The inequality is dissolved, not labelled — RULING-15's single meaning of delete extended to manifest-only items.

*basis:* Denver, no recommendation offered — and the chosen option only entered the option set after Denver asked for the concrete example (note vs link side by side): the example reframed the question from labelling the inequality to dissolving it. Recorded as a method finding.

*settles:* Trash GAP-8; re-files M3-TR-035's forward-facing half with a specified fix.

### RULING-46 — U — canvas undo is scene-scoped, and says so  `RATIFIED`

> A canvas ⌘Z never reaches into the project's files — promotion's artifact stays when its mark is undone, by design (a canvas undo that deletes research files is its own scary surprise, and the Trash is the artifact's honest disposal route). The LABEL tells the truth about that scope: the undo action is named for the mark it takes back, never for the promotion it does not.

*basis:* Denver, 2026-08-09, discussion of M6-PR-077: 'On 77 I agree with you' — the presented read being fix-the-label-keep-scene-scoped-undo, with the full undo living in the Trash. The inverse of the rewind-label case: there the behaviour was wrong and the label right; here the behaviour is right and the label lied.

*settles:* M6-PR-077: the behaviour RATIFIED, the label convicted and fixed.

### RULING-47 — V — the promotion mark is a bookmark  `RATIFIED`

> A region or card's promotion mark is a BOOKMARK, not a promise: promoting again as New moves it, latest wins, because re-promoting IS the writer deciding what the material now relates to. No warning is owed.

*basis:* Denver verbatim, 2026-08-09: 'latest wins is fine - it's a decision the writer makes. I no longer see this as having that relationship it's now this relationship. Bookmark is a good way of capturing it. If we ever support more complex mapping we could review but for now this would be my call.'

*settles:* M6-PR-040: RATIFIED as ruled — the filing's argue-down path taken by ruling, not by default. GAP-P7's warning sentence dissolves (no warning owed on a ruled writer-decision); GAP-P4 (multi-artifact mapping) carries the revisit.

*revisit when:* multi-artifact contribution mapping is ever supported (GAP-P4)

### RULING-48 — P — research protection tiers (RULING-24's family)  `RATIFIED_FROM_OPTIONS`

> A Rewrite replaces a note's or palette card's text only after the text it replaces has been kept as a version the writer can restore; if that version cannot be kept, the Rewrite is refused and nothing changes. (Until 2026-11-11 the replaced text went to the visible Trash instead — the bridge this ruling first ratified, restorable for the 30-day window a deletion gets; entries from that time still list and restore.) The research-protection milestone it SCHEDULED has landed: research text is versioned (RULING-24, RULING-56).

*basis:* Denver, 2026-08-09, structured question GAP-P1: chose 'Bridge now, milestone scheduled' over the recommended 'Bridge is the standard' and over permanent rewrite copies — the bridge is ratified as the line-holder AND the milestone leaves the register for docs/roadmap.md, which the milestone file itself said was Denver's call.

*settles:* GAP-P1. The trash-window bridge (preservePriorVersion / trashPriorVersionText, TrashSubject.priorVersion) was ratified behaviour from 2026-08-09 to 2026-11-11 and is retired: a Rewrite now keeps a Research version and lands only once it is kept (M6-PR-037, amended 2026-11-11); TrashSubject.priorVersion and its restore arm stay for entries older builds wrote. register/history/MILESTONE-research-protection.md's content moved to docs/roadmap.md as a scheduled milestone, and it shipped (Research tables 2026-10-30, notes 2026-11-10, palette cards 2026-11-11). PRINCIPLE-4 ROI-parking of versioning work lifted when that milestone was scoped.

*amended:* 2026-11-11, Denver's answer to P1 of the note versions plan 2: 'drop the trash entry IF we guarantee a version is created' — the bridge's own stated end ('a bridge, not the standard'). Statement and settles rewritten to what is now true; the ruling's basis is unchanged. Before the amendment the statement read: 'The rewrite-keeps-a-version bridge HOLDS THE LINE: a Rewrite sends the note's (or palette card's) current text to the visible Trash before writing, restorable for the same 30-day window a deletion gets. But it is a bridge, not the standard: real research versioning — at least for text notes, RULING-24's own 'in future we might' clause — is SCHEDULED as the research-protection milestone rather than staying parked in the register's history.' and settles read: 'GAP-P1. The trash-window bridge (preservePriorVersion / trashPriorVersionText, TrashSubject.priorVersion) is ratified behaviour; register/history/MILESTONE-research-protection.md's content moves to docs/roadmap.md as a scheduled milestone. PRINCIPLE-4 ROI-parking of versioning work lifts when that milestone is scoped.'

### RULING-49 — M — never surprise the writer (RULING-22's family)  `RATIFIED_FROM_OPTIONS`

> A rewrite is about the CONTENTS. The promotion sheet withholds the Name field entirely on Rewrite — renaming lives where names live, the research pane. One gesture, one meaning: a rewrite never renames and never reverts a rename.

*basis:* Denver, 2026-08-09, structured question GAP-P2: chose 'Withholding is right' over 'An explicit typed name renames'. Ratifies the shipped behaviour (the sheet's namesTheArtifact gating and the .update arm's never-rename).

*settles:* GAP-P2's live half. The rename-with-rewrite gesture is deliberately absent; a writer who wants both renames in the research pane, then rewrites.

### RULING-50 — W — link identity  `RATIFIED_FROM_OPTIONS`

> Two wiki-links are THE SAME LINK when they point at the same artifact, whatever the label: promotion never adds a link to an artifact the note already points at, under any spelling. Symmetric — a plain [[Target]] blocks a labelled [[Target|label]] and vice versa; a link to a different artifact never blocks.

*basis:* Denver, 2026-08-09, structured question GAP-P3 in two rounds. Round 1 Denver asked back: 'What would happen if it blocked the promotion? What's the user experience?' Presented with the facts — today's reachable direction gives the right outcome by accident, the harmful direction (two links to one artifact) unreachable until something other than the writer's own hand writes labelled links — chose the recommended 'State the rule now': make today's good outcome deliberate, symmetric, and future-proof.

*settles:* GAP-P3 / M6-PR-024 (and the survey's PROMO-D7): the raw asymmetric substring test is now a defect against this identity. The fix is target-based comparison in the duplicate-link check.

### RULING-51 — V — the promotion mark is a bookmark (RULING-47's family)  `RATIFIED_FROM_OPTIONS`

> A contribution record is a FACT, and Maugham holds every one: a card whose words fed two artifacts records both, and spec §6.3's rewrite-guard protects EVERY artifact the card contributed to, not just the latest. The MARK stays a single bookmark — latest wins, RULING-47 — because the mark is the writer's stated relationship; the record is what actually happened, and facts are not overwritten by later facts.

*basis:* Denver, 2026-08-09, structured question GAP-P4 in two rounds. Round 1 Denver asked back: 'I'd need to understand how this happens because that's what tells me the user's intent.' Presented with the mechanics — both contributions are the writer's deliberate placements (the card sits in both regions), and latest-wins disarms the §6.3 guard for every earlier artifact, so the one-card-rewrites-a-six-card-note misoffer returns for note A the moment the card contributes to note B — chose the recommended 'A record is a fact — hold every one'.

*settles:* GAP-P4 (RULING-47's carried revisit, resolved without waiting for multi-artifact mapping): M6-PR-073's single-valued record is a defect; M6-PR-072's clear-first re-record is a defect where the clear discards another artifact's fact; M6-PR-074's surviving picture record COMPLIES. The fix: contributedToItemID becomes multi-valued; a rewrite removes and re-records ITS OWN artifact's fact only.

### RULING-52 — M — the collateral report has two halves (RULING-28's family)  `RATIFIED_FROM_OPTIONS`

> An operation that has already changed the project and then fails says what it did as well as what failed. This completes RULING-28's family: BEFORE states the full set, AFTER confirms it, and a PARTIAL failure names both halves — what landed and what did not. Future operations inherit the duty without a new sitting.

*basis:* Denver, 2026-08-09, structured question GAP-P6: chose the recommended 'Rule it generally' over case-by-case. Promotion's own case was already closed by the validate-first fix (a refused promotion leaves nothing behind), so this ruling is the standing sentence for every future operation.

*settles:* GAP-P6. Filings gain a clause to cite when an operation can fail after its first write: either it validates first so a refusal leaves nothing behind (promotion's route), or its failure report names what it already did (this ruling's route). Silence about a partial change is a defect on sight.

### RULING-53 — J — delete is normalised (RULING-15's family)  `RATIFIED_FROM_OPTIONS`

> The inbox trash keeps the project trash's retention: a trashed capture ages out on the same 30-day clock, swept with the same quietness RULING-39 ratified — one retention story for every trash surface. The sweep disposes the ASSET and hides the row; the manifest row itself stays .trashed (a new status value would decode as .new on older phone builds and resurrect the capture — ADR 0015's own tolerance turned against it).

*basis:* Denver, 2026-08-09, structured question GAP-I1: chose the recommended 'Parity — 30-day sweep' over route-to-project-trash and keep-forever, with the mechanics (status-flip trash, unbounded audio accumulation, two trashes answering one question differently) presented first.

*settles:* GAP-I1 (recorded in M8-IN-011's filing as the retention divergence). The two-trash divergence closes: both age out at 30 days.

### RULING-54 — B — never misrepresent (RULING-7's family)  `RATIFIED_FROM_OPTIONS`

> A reader of a durable store treats an unreadable-yet-present file as an ERROR to surface, never as empty; lenient reads are opt-in with a recorded reason. RULING-7's 'unreadable is never presented as empty' becomes the DEFAULT contract for storage readers, not a per-surface conviction. The four existing lenient consumers of JSONLAppendStore.load (op log, checkpoints, publications, tasks) get a scheduled sweep, OP LOG FIRST — an unreadable op-log file at document load presenting the manuscript as shorter than it is would be the forbidden shape at the highest-stakes surface.

*basis:* Denver, 2026-08-09, structured question GAP-I2: chose the recommended 'Rule it generally' over op-log-only-now and case-by-case.

*settles:* GAP-I2 (the Inbox filings' shared-layer residual). The inbox's loadStrict fix (6955c2d8) becomes the pattern; the sweep of the four consumers is queued in START-HERE, op log first, each with its own characterised loop because the surfacing UX differs per consumer.

### RULING-55 — X — attribution is the signing device  `RATIFIED`

> Who wrote a line is answered by the device that signed it, resolved through the book's register — never by a field the writing client stamps on the op. The legacy WF1 collaborator id (`author_collaborator_id` / `AnnotationAuthor.collaboratorId`) is decoded from old logs so their notes keep their colour, and is never written again by any path.

*basis:* Denver, 2026-09-19, P3 brainstorm (spec 2026-09-19-signed-op-log-p3-roles-scope-collaborator-design.md §8: 'authorCollaboratorId is decoded and never written; attribution is the signing device through the registry'); promoted to a register ruling by Denver 2026-09-24 (option B of the M5-AN-012 question), after P3c plan 1 Task 4 removed the last writer (cfaadc3a).

*settles:* M5-AN-012's filing (NO_RULING_REACHES since the claim moved under the spec ruling) — now COMPLIES; and any later claim about who wrote an annotation, a paragraph or an inbox row.

### RULING-56 — Y — research text is versioned (RULING-24's family)  `RATIFIED`

> Research moves toward being versioned, apart from files and images: what is written in Research (its tables first, every save by the writer or the assistant) keeps earlier versions, and the writer can restore one. Files and images — PDFs, pictures, audio — stay recoverable but unversioned, RULING-24's economic boundary. Until a kind of Research is versioned in the code, RULING-24's 'recoverable but not versioned' still describes it. Research tables, notes and palette cards are versioned in the code (claims M5-AN-067, M5-AN-070 to M5-AN-072); the files named above are not.

*basis:* Denver, 2026-10-30, report plan 9 scoping: chose 'every save, yours and Claude's' for Research tables, 'because I am intending to change research to be versioned apart from files and images'. Fulfils RULING-24's own *future* clause ('in future we might version control parts of research too').

*settles:* figures-and-tables spec §10.1 version history scope (every save of a Research table, not only assistant writes); and the direction for the rest of Research text: notes, versioned since 2026-11-10, and palette cards, since 2026-11-11.

*amended:* 2026-11-11, Denver (with RULING-24's amendment): the last sentence replaced. It read 'Research tables are versioned in the code (report plan 9d, claim M5-AN-067); Research notes are not yet, and RULING-24 still describes them.' Notes were versioned on 2026-11-10 and palette cards on 2026-11-11 (his answer to P2: 'version'). The settles field's last clause read 'and the direction for Research notes, which are not yet versioned.' (corrected in the same amendment).

### RULING-57 — N — a reverted accept rides travel back (RULING-26's family)  `RATIFIED_FROM_OPTIONS`

> Where the writer has REVERTED an accepted suggestion (the pane's Revert, accept's ⌘Z, or the phone's Reopen & Revert), and a restore to a moment at which that suggestion was accepted puts its accepted text back, the suggestion returns to ACCEPTED: the status it had at the travelled-to moment. It never stays open offering Accept for a change already in the text. This holds for a full rewind and for a checkpoint revert alike, and only where the restore itself writes the suggestion's paragraph back.

*basis:* Denver, 2026-11-01, answering 'yes' to a recommended option, during the hardening 11-01 branch. The example put to him: a suggestion is accepted, a checkpoint is taken, the writer later takes the change back out, and restoring the checkpoint (full rewind or partial restore) puts the accepted text back while the note stays OPEN and offers Accept. The recommendation: when travel brings an accepted suggestion's applied text back, the note returns to ACCEPTED, the status it had at the travelled-to moment.

*provenance note:* Ratified from a recommended option: the option text and its rationale are the agent's, ratified by Denver with a 'yes'. That is RULING-25's weaker basis, not the interview era's verbatim one; weigh it accordingly on a novel case. The example as put to Denver said the writer 'reopens' the note. A writer's Reopen is never offered on an accepted suggestion (M5-AN-034; the row offers Revert), and the act that takes the change back out is Revert, a changes-carrying `claudeAcceptRevert`. The controller corrected the wording to 'reverts' on Denver's behalf (2026-11-01). The act ruled on, taking an accepted change back out of the text, is unchanged.

*scope boundary note:* RULING-25's boundary note holds that the writer's own lifecycle ops have duration, and travel does not undo them. This ruling is a deliberate, narrow exception. It applies only where the travel itself puts the accepted change's text back, because otherwise the note's status would contradict the text. The writer's later Revert governed text that the travel has now replaced. A Stet, reject or archive the writer gave the note after the travelled-to moment is not text and stands. So does a Revert made before that moment, because the note was open then. Where Maugham's OWN travel took the change out (a rewind's or a checkpoint revert's status-only reopen, or the return journey's before-accept reopen), RULING-26 already rules the return, and this ruling does not.

*mechanism note:* One rule, `RewindImpact.travelStatusChanges`, compares each note's status at the target with its status now. Its stranded class is step 8's (RULING-28). Its returning class is this ruling's and RULING-26's, kept to the paragraphs the restore writes (`returningAccepts`). The instrument is RULING-26's status-only `.claudeAccept`: `.rewind`-stamped in `restoreToOp`'s step 8b, and checkpoint-stamped in the partial restore (`Restore.travelStatusLines`). The rewind preview and the revert sheet count it, and the toast and the sheet's result report it. ⌘Z of a full rewind, and of a single-chapter checkpoint revert of an open chapter (plan 1 Task 7, `registerRestoreUndo`), reopens it status-only. A closed piece's revert and a whole-project revert register no ⌘Z, and the whole-project revert itself clears no stack; an open chapter whose text it changes clears its own, as any external apply does (the lead's ruling, 2026-12-12: a ⌘Z that undid only the open chapter would leave the book half reverted).

### RULING-58 — N — figure suggestions follow the manuscript's rule on a checkpoint revert (RULING-57's family)  `RATIFIED_FROM_OPTIONS`

> Figure suggestions follow the manuscript's rule on a checkpoint revert. A revert changes a suggestion only where it rewrites that suggestion's cell. A suggestion on a cell the revert does not write keeps its status. The one figure-only arm: a suggestion whose row or column does not exist at the checkpoint is archived, because a figure revert can remove cells and a manuscript revert never removes a paragraph.

*basis:* Denver, 2026-11-11, structured question (the hardening 2026-11-11 sitting): chose the recommended option. The example put to him: "you type 12 by hand, take a checkpoint, then accept a suggestion for 12; reverting reopens it over the 12." Accepted consequence, stated in the option: accept a suggestion, type the old value back by hand, revert, and the note now stays accepted where it used to reopen.

*provenance note:* Ratified from a recommended option: the option text and its rationale are the agent's, ratified by Denver (2026-11-11, a structured question, the recommended option accepted). That is RULING-25's weaker basis, not the interview era's verbatim one; weigh it accordingly on a novel case.

*overtaken in part:* 2026-12-11, Denver (#163: "the whole point of a checkpoint restore is it restores the state and words as they were then"): a manuscript revert now removes the paragraphs written since, and an accept on one is archived with it, as a figure revert archives a note on a cell gone then. The clause "a manuscript revert never removes a paragraph" no longer holds; the figure rule above is unchanged. That #163 overtakes the clause is the lead's reading (plan 1 Task 7), for Denver to confirm.

*mechanism note:* One walk, `FigureRestoreNotePlan.plan` (MaughamCore), the figure twin of `RewindImpact.travelStatusChanges`: stranded (the revert writes the accepted cell away: the cell change becomes the note's `claudeAcceptRevert`), returning (the revert writes a reverted accept's value back: the change becomes a `claudeAccept`, RULING-57's figure half) and gone (row or column absent at the checkpoint: `claudeArchive`, or a status-only reopen where this hand may not dispose). The restore (`FigureCheckpointRestore`) acts on that plan and the revert sheet counts from the same one (`notesPreview`), so RULING-28's before and after cannot drift.

### RULING-59 — M — accept is guarded at the root (RULING-22's family)  `RATIFIED_FROM_OPTIONS`

> Accept is guarded at the root. When the cell already holds the suggestion's value, Accept marks the note accepted and writes nothing to the cell. Figures now. The manuscript too if the same sequence reproduces there; otherwise the manuscript gap is filed in the register.

*basis:* Denver, 2026-11-11, structured question (the hardening 2026-11-11 sitting): chose the recommended option. The example put to him: the phone rejects or archives a suggestion just after the Mac accepted it, a reopen leaves it open over its own value, and accepting again records the suggested value as the "before" value.

*provenance note:* Ratified from a recommended option: the option text and its rationale are the agent's, ratified by Denver (2026-11-11, a structured question, the recommended option accepted). That is RULING-25's weaker basis, not the interview era's verbatim one; weigh it accordingly on a novel case.

*mechanism note:* Figures: `FigureDocument.acceptSuggestion` appends a status-only `claudeAccept` (`FigureAnnotationOps.statusOnlyAccept`) when the cell's content already is the suggested content; ⌘Z and a grid visit's undo are a status-only `claudeAcceptRevert` (`FigureReturnDiff.Change.statusOnly`). The manuscript sequence REPRODUCED (hardening 11-11 Task 5: accept, a peer's archive or stet, a Reopen, accept again, which wrote a `claudeAccept` with prior == next or spliced a span twice), so the guard is built there too, in one Core function (`SuggestionSplice.planAccept`) used by the Mac and the phone. No accept records a before-text equal to its after-text.

### RULING-60 — O — a Research table closes the way a note does (RULING-56's family)  `RATIFIED_FROM_OPTIONS`

> A Research table closes the way a note does. At close, the edits are saved even though the previous version could not be kept. If the save itself fails, the edits are written as a backup copy under `.maugham/conflicts` and the notice names the file. This inherits the notes' "save anyway" rule (`ResearchNoteDoor.whenTheKeepFails`), ruled under RULING-24's 2026-11-11 amendment (P3, as built); if that rule is later changed, tables change with it.

*basis:* Denver, 2026-11-11, structured question (the hardening 2026-11-11 sitting): chose the recommended option. The question named a Research table's edits at window close and at quit, where today a version that cannot be kept stops the save and the last edits can be dropped.

*provenance note:* Ratified from a recommended option: the option text and its rationale are the agent's, ratified by Denver (2026-11-11, a structured question, the recommended option accepted). That is RULING-25's weaker basis, not the interview era's verbatim one; weigh it accordingly on a novel case. The family letter and the wording of the basis above are the agent's; the statement is the spec's R-C verbatim. The ruling says 'at close'; the build reads that as the notes' own split (every flush saves anyway, the debounced save still refuses), a reading Denver ruled as built on 2026-11-11 (RULING-24's amendment, P3). Amended 2026-11-16 (Denver: yes, amend it): wording only.

*mechanism note:* `ResearchTableHost.write(_:by:restoring:source:secondRead:)` is told whether it is the debounced save (`.timer`), a flush (`.flush`: `flush()`, which `DocumentStore.flushPendingSave`, the grid's leave and `close()` all reach) or an assistant write or restore (`.direct`), and answers with a `WriteOutcome`. A flush whose version cannot be kept saves anyway and says so after the save lands. A flush that cannot save writes the held table's CSV through `Document.writeConflictBackup` (kind `unsaved`) and names the file. If that backup fails too, the notice says the edits were not saved.

### RULING-61 — Y — the assistant and Research text (ADR 0034's family)  `RATIFIED_FROM_OPTIONS`

> The assistant never creates a palette card. `add_note` refuses the palette group as its destination, with a sentence saying cards are the writer's; it can still add a note anywhere else in Research.

*basis:* Denver, 2026-11-16, structured question (the hardening 2026-11-16 sitting): chose the recommended option. Example put: `add_note` with `parent_group_id` set to the Palette group makes a card holding the assistant's text, while `update_note` refuses a card (ADR 0034).

*provenance note:* Ratified from a recommended option: the option text and its rationale are the agent's, ratified by Denver (2026-11-16, a structured question, the recommended option accepted). That is RULING-25's weaker basis, not the interview era's verbatim one; weigh it accordingly on a novel case. The family letter and the wording of the basis above are the agent's; the statement is the spec's R-D verbatim.

*mechanism note:* `AddNoteTool.handle` compares `parent_group_id` with `PaletteLookup.paletteGroup(in:)` (role-first, so a renamed group is still the Palette) and throws `MCPError.invalidArgument` ("The Palette holds the writer's cards; add_note can't create one. Add the note to another Research group.") before anything is created. `ResearchTextRole.of(_:structure:research:)` asks the same `PaletteLookup`, so `update_note` and the centre router agree on what a card is. Only the Palette group itself is refused: a subgroup beneath it is not, and a note added there is a note. Pinned by `AddNoteToolTests.test_addNoteIntoThePaletteGroupIsRefused_andCreatesNothing` and `UpdateNoteToolTests.test_aCardUnderARenamedPaletteGroupIsStillRefused`.

### RULING-62 — Y — an open note or card hears an outside change (RULING-56's family)  `RATIFIED_FROM_OPTIONS`

> An open note or card hears an outside change the way a table does. With nothing unsaved, the editor reloads and a notice says "Reloaded “X” — the file changed outside Maugham." With an unsaved edit, the writer's edit is saved, the outside text is kept as a version, and a notice says so and where to find it.

*basis:* Denver, 2026-11-16, structured question (the hardening 2026-11-16 sitting): chose the recommended option. Example put: the file changes on another device or in an external editor; today the next keystroke saves over it and nothing is said.

*provenance note:* Ratified from a recommended option: the option text and its rationale are the agent's, ratified by Denver (2026-11-16, a structured question, the recommended option accepted). That is RULING-25's weaker basis, not the interview era's verbatim one; weigh it accordingly on a novel case. The family letter and the wording of the basis above are the agent's; the statement is the spec's R-E verbatim.

*mechanism note:* `DocumentStore.researchFileMayHaveChanged(at:)` (the window's file presenter) finds the note or card with `researchNoteItem(atPath:)` and asks `ResearchNoteDoor.fileMayHaveChanged(itemId:in:)`, the note twin of `ResearchTableHost.fileMayHaveChanged()` (a twin, not shared code). It speaks only for an item an editor holds open (`holdResearchNoteOpen`, from the note editor's and the card editor's `.task(id:)`) whose bytes the door has read. With nothing pending it waits out a save in flight, reads the file, and for other bytes ends the writer's run, moves the reload signal and posts "Reloaded “X” — the file changed outside Maugham." (a save, edit or read that began during the door's own read asks again). With an edit pending it leaves the edit alone: that save keeps the outside bytes as a version and posts "“X” changed outside Maugham while you were editing it. That version is kept in its Versions; yours was saved." once, after it lands (the writer's own saves only; `outsideKeptForTheWriter`). Pinned by `ResearchNoteDoorTests.test_anOutsideChangeToACleanNoteReloadsItAndSaysSo` and `test_anOutsideChangeUnderAPendingEditIsKeptAsAVersion_andSaidOnce`, `ResearchNoteEditorReloadTests.test_anOutsideChangeToTheOpenNoteIsShown_andTheNextKeystrokeBuildsOnIt`, `PaletteCardEditorReloadTests.test_anOutsideChangeToTheOpenCardIsShown`.

### RULING-63 — M — a delete gesture completes as one (RULING-52's and RULING-40's family)  `RATIFIED_FROM_OPTIONS`

> A row whose file is already missing can be deleted, and a delete gesture completes as one. The row is removed and recorded in the Trash as a row with no file, so the gesture completes and ⌘⌥Z undoes it as one. Any other failure partway stops, saves what was trashed, arms undo for it, and the error names what was and was not deleted (RULING-52's route).

*basis:* Denver, 2026-11-16, structured question (the hardening 2026-11-16 sitting): chose the recommended option. Example put: three notes selected, the second's file deleted in Finder; today the first goes to the Trash with no undo and the dead row can never be deleted.

*provenance note:* Ratified from a recommended option: the option text and its rationale are the agent's, ratified by Denver (2026-11-16, a structured question, the recommended option accepted). That is RULING-25's weaker basis, not the interview era's verbatim one; weigh it accordingly on a novel case. The family letter and the wording of the basis above are the agent's; the statement is the spec's R-F verbatim.

*mechanism note:* `ProjectStore.deleteResearchItems` asks every refusal of every item first (all or nothing), then trashes one `trashResearchItemCore` per id. A non-link row whose file is gone (`namesAMissingFile`: `NSFileReadNoSuchFileError` or POSIX `ENOENT` only, with no `.<name>.icloud` placeholder beside it) is recorded through `TrashStore.recordManifestOnlyTrash` as the row alone (carriesFile false), so the gesture completes and ⌘⌥Z restores the row; an unreadable folder, an unreachable volume or a placeholder takes the ordinary move, which fails and is reported. A throw from the first item rethrows that item's error, saves nothing and leaves the armed undo as it was. A later throw goes through `settleDeletedInPart`: it saves the manifest without the rows already taken, refreshes the Trash list, arms ⌘⌥Z with exactly the entries that landed (clearing it when none did, as a clean delete that makes no entry does) and throws `ProjectStoreError.deletedInPart(trashed:removed:failed:underlying:)`: “Moved 2 to the Trash (“A”, “B”), then “C” could not be deleted: <reason>. ⌘⌥Z puts the 2 back.” (“puts it back.” for one; a row removed with no entry is named apart: “Moved 1 to the Trash (“A”) and removed “B”, then …”; no ⌘⌥Z clause when nothing is undoable); if that save throws, `manifestUnwritable` carries its reason and the sentence. `TrashStore.moveToTrash` takes back the entry folder it minted when its path guard or move throws, and ⌘⌥Z reads every entry of the gesture first, refusing the whole gesture with `TrashError.alreadyInProject` if one clashes with the tree or with another entry. What is the coordinator's, not Denver's: the sentence's wording and the 'N items' label, the arm-or-clear rule, that 'missing' means only a true no-such-file error, the entry-folder cleanup and the duplicate-id refusal. Pinned by `ResearchMoverOutsideResearchTests` (`test_aBatchDeleteWhoseSecondFileIsMissingDeletesAllThree_andUndoesAsOne`, `test_aMissingRowAlone_andABatchWhoseFilesAreAllMissing_deleteAndUndoAsOne`, `test_aRowWhoseFileIsStillComingDownFromICloudIsNotTakenAsMissing`, `test_aNoteWhoseFolderCannotBeReadIsNotTakenAsMissing`, `test_aBatchDeleteThatFailsPartwaySavesWhatItTrashed_armsIt_andNamesBothHalves`, `test_aBatchDeleteWhoseFirstItemFailsChangesNothing_andThrowsItsOwnError`, `test_aPartwayFailureNamesARowRemovedWithNoEntryApart_andCountsOnlyWhatUndoRestores`, `test_aPartwayFailureWithNoEntryClearsTheEarlierUndo_asACleanDeleteDoes`, `test_aRestoreOfAnItemAlreadyInTheProjectIsRefused`, `test_anUndoWhoseSecondEntryClashesRestoresNothing_andWorksOnceTheClashIsGone`) and `TrashCharacterization`'s moveToTrash tests.

### RULING-64 — filesystem responsibility (RULING-9's family)  `RATIFIED_FROM_OPTIONS`

> A stale .md Maugham itself left is not an outside edit. When a document is opened and its .md is exactly Maugham's own text from just before a save that was interrupted, no "diverged" copy is filed in .maugham/conflicts. Any other mismatch is still backed up.

*basis:* Denver, 2026-11-17, options put in conversation with pros and cons: A keep as built in 0.47.0 (recommended), B always back up as before, C widen A to the remaining interrupted-save cases. Denver chose A. Reasons put for A: the conflicts folder then holds only what might be a real outside edit; it fits RULING-9; the exact-match test loses nothing, since that text is already in the history.

*provenance note:* Ratified from a recommended option: the option text and its rationale are the agent's, ratified by Denver (2026-11-17, in conversation, the single reply "A"). That is RULING-25's weaker basis, not the interview era's verbatim one; weigh it accordingly on a novel case. The family (RULING-9's) is the agent's placing. Option C (widening to the burst variant and to a .md older than the pre-fold state) was put and NOT chosen: those cases still file a backup, and widening them is issue #146's question, not settled here.

*mechanism note:* `Document.load` compares the stored .md (anchors stripped) with the render of the derived state; on a mismatch it also compares it with the render of the state before a pending fold this load performed (`opsBeforeFold`) and, when equal, files no 'diverged' backup. The re-render is scheduled either way. Claim M9-OL-018 carries the residuals.

### RULING-65 — roles guard the words (ADR 0032's family; ADR 0037's moves and links)  `RULED`

> Rewriting a chapter's Research note text asks the owning chapter's posture, and so do deleting the note and moving it out of the chapter. In a narrowed book a reviewer, or their assistant, can read another author's chapter research but not rewrite, delete or move it out, on every route: the editor, update_note, a promotion Rewrite, every other write through the note door, the binder's Delete, and move_research_item. This is the rule moves and links of research already follow.

*basis:* Denver, 2026-11-29, in conversation; delete and move-out added by Denver, 2026-11-30, in conversation

*applied:*
  - **D2_the_key** — The agent's application, awaiting Denver's confirmation: the research posture is asked under the Mac's own key (DeviceActor.author), not the assistant's. The assistant's key reads the reviewer row for all text, so asking under it would refuse the assistant every chapter's research even on the chapter author's own Mac, which the ruling does not say. On a reviewer's Mac the assistant is refused because the Mac is.
  - **D3_the_owner** — The agent's application, awaiting Denver's confirmation: the owner is every home ResearchHomes names for the note, and a note with several homes may be rewritten only where every home allows it (the all-of rule TreeStructureVerbs.mayRestructure applies to a group). A whole-book note (no home) and a palette card ask nothing, as before: the ruling names chapter research only. Research tables are outside the ruling and are left as they are; raise them with Denver at smoke.
  - **rename** — The agent's application, awaiting Denver's confirmation: renaming a chapter's note is refused up front (before its file and _assets folder move), with the lock line, since the refs rewrite after the move would be refused and leave its picture links naming a folder that is gone.
  - **group_rename** — The agent's application, awaiting Denver's confirmation: renaming a GROUP that holds a chapter's notes is not gated: the notes' text and their refs are unchanged by the folder's move.
  - **add_note** — The agent's application, awaiting Denver's confirmation: add_note into a group a chapter holds is refused before the note exists (a NEW note in P's group is P's research); so are an inbox promotion and Keep this letter into the chapter's scope.
  - **shared_raw** — The agent's application, awaiting Denver's confirmation: a file in shared Research that no manifest item names (Replace's .raw target) asks nothing: it has no chapter.

*mechanism note:* Posture.Verb.editResearch (probed as .typingBurst in the piece, the same line as .restructure). DocumentStore.researchTextRefusal (drawn, for the editor's mounts, which lock the note under one line naming the chapter) and settledResearchTextRefusal (acting: ResearchNoteDoor.write before its read, and update_note before the door). A timer's text stays pending, a flush's is kept as a conflict backup, any other write is not made; each is said once. Callers counted by tripwire 52 (TripwireGrepTests.researchTextRefusalCallers); behaviour pinned by ResearchPostureTests. Issue #156 N3. Since 2026-11-30: deleteResearchItems asks settledResearchRemovalRefusal (the item and every note it holds) before anything moves; a binder row offers no Delete or Move where researchRemovalRefusal answers (over what the act takes from a chapter, ResearchHomes.take's taken and staying, never a note the held Delete or Move lifts out first, homes kept), and a fold row offers no Rename where researchTextRefusal answers; move_research_item asks settledResearchTextRefusal(losing:) over the plan's losing chapters; Versions' Restore is off with the lock line; an inbox promotion and Keep this letter ask settledResearchTextRefusal(forANewNoteIn: scope) before creating; Replace All names a refused chapter once.

*amended:* 2026-11-30, Denver, in conversation: delete and move-out are covered too (the whole-branch review's I3: a reviewer's Mac could delete a chapter's note, and the assistant's move_research_item could take it out of the chapter). Before the amendment the statement read: 'Rewriting a chapter's Research note text asks the owning chapter's posture. In a narrowed book a reviewer, or their assistant, can read another author's chapter research but not rewrite it, on every route: the editor, update_note, a promotion Rewrite, and every other write through the note door. This is the rule moves and links of research already follow.'

### RULING-66 — a snapshot whose source moved on: the writer refreshes or keeps it (spec F3's "refresh?" note)  `RULED`

> A figure made from a Research item that says its source changed offers two answers, on its To resolve item and in the figure inspector. Refresh from Source re-copies the Research table into the figure, recorded in its history and undoable. Keep This Copy records that the writer has seen the change, in the figure's history: the "changed" mark clears until the source changes again. Both ask the figure's own door, like its other writer verbs.

*basis:* Denver, 2026-11-30, in conversation

*applied:*
  - **D2_the_shape** — The agent's application, awaiting Denver's confirmation: "source seen" is an additive `source_seen` field on a `figure_settings` op whose `settings` is absent, so there is no schema bump and no paired release. An older build decodes the line, refuses a `figure_settings` with no `settings`, drops it with a diagnostic and keeps showing the old "changed" mark: the mark is stale there, no words are lost and nothing is re-saved. A new setting word (an older build quarantines the whole line) and a new op kind (a schema bump that shuts out older Macs and every shipped phone) were weighed and rejected.
  - **D3_the_reach** — The agent's application, awaiting Denver's confirmation: a table figure made from a Research table re-copies the table, keeping the ids of rows and columns that match so the notes and translations on them stay anchored; an image figure made from a Research picture or PDF re-copies the picture; a source that is gone offers Keep This Copy only.
  - **where_it_acts** — The agent's application, awaiting Denver's confirmation; Keep amended by the controller's ruling of 2026-12-12 (Task 7 fix I1): on a table, Refresh from Source acts through the table open in this window (as Refresh from Research does) and is not offered where none is open; Keep This Copy writes no cell, so it acts through that grid when one is open and through the figure itself on the window's own undo when none is. On a picture both act through the figure on the window's own undo. Keep records the source as the writer was shown it, and refuses when it changed again since.

*mechanism note:* FigureSourceSeen and FigureOpPayload.sourceSeen (Core); FigureDeriver.fold sets FigureState.sourceSeen on a figure with a source; FigureSource.hasChanged(currentHash:seen:) is the one rule (tripwire 19); FigureInverse swaps the hashes; FigureReturnDiff.applied simulates it; FigureRestoreDiff.changes puts it back. FigureDocument.keepThisCopy and refreshFromSource, each behind requireWritable (.editFigure), counted by tripwire 52. #157 G1; hardening batch A Task 7.

### RULING-67 — a departure takes its paragraph (RULING-24's and RULING-20's family)  `RULED`

> A paragraph that leaves an open chapter because its lines are no longer trusted (a revocation, a retirement, a registry Restore) leaves even where this writer typed in it during or just before that change, and the answer is the same whichever came first. The writer's typing stays in the chapter's history. Typing in a paragraph another device merely deleted is still kept (RULING-20).

*basis:* Denver, 2026-12-02, in conversation: asked whether a paragraph a revocation removes should stay because the writer typed in it while the change arrived, he answered "It leaves".

*mechanism note:* Document.handleExternalLogChange: a paragraph the merged order drops that the departed ops would have kept (`leftWithTheirLines`, derived from the loaded ops plus the departed ones) is not kept as 'edited' by rebasedOrder; the pending change is still flushed. Pinned by DocumentStoreAdmissionTests.test_aRevokedParagraphTypedInJustBeforeTheRevocationLeaves and test_aRevokedParagraphTypedInDuringTheRevocationsReReadLeaves; claim M9-OL-030. Hardening batch 3 Task 1d.

### RULING-68 — a deletion takes only the words it saw (RULING-20's family; the deletion half beside RULING-67's trust half)  `RULED`

> When a writer typed in a paragraph on one device while another device, not having seen that typing, deleted the paragraph, the paragraph comes back with the writer's words, where it was, once the two devices have each other's changes. The writer can delete it again. A deletion takes a paragraph only when it saw the paragraph's latest words. This is about deletion, not trust: a paragraph that leaves because its lines are no longer trusted still leaves (RULING-67).

*basis:* Denver, 2026-12-03, in conversation, on step 2's design for #162. Case T-2: typing already written to the log in a paragraph the other Mac deleted left the text with it, while typing still pending was kept. Asked which should hold, he answered "keep". It applies RULING-20: the deleter never saw the words, so its intent toward them is unclear, and the safe default keeps them in the text, where a second delete is easy.

*mechanism note:* Step 2 of #162. A step-2 line (`order_rule` 2) records each paragraph it takes out as `removed: [{paragraph_id, witness}]`, the witness being the change this device held as that paragraph's latest. MaughamCore's `Deriver` (`ParagraphMembership`) keeps a paragraph unless a handed removal, newer than the paragraph's latest `restored` mark, has a witness whose visible text (as rendered to the `.md`) equals the paragraph's latest visible text. So words the deleter never saw bring it back, and a write that adds no visible words does not. The Mac picks witnesses in `Document.removals(leavingOut:changes:opId:)`. Pinned by ParagraphMembershipTests.test_typingTheDeleterNeverSawBringsItBack (core), ParagraphOrderTests.test_writtenTypingInAParagraphThePeerDeletedComesBack and MergeTypingTests.test_load_typingAwayAParagraphTheMergeChangedKeepsIt; claim M9-OL-031. Until it updates, a Mac on an older build can still bring a deleted paragraph back with its stale order.

### RULING-69 — words leave the page only with a note and a way back (RULING-4's, RULING-20's, RULING-22's and RULING-24's family)  `RATIFIED_FROM_OPTIONS`

> Words the writer wrote may leave the page they see, other than by their own act on words they had seen, only if Maugham tells them and one step shows or restores those words. That the words are still in History is not enough on its own. Where Maugham has to guess, it shows something twice before it drops anything. Severity follows: a silent loss from the page on a common path is fixed now; a silent loss on a rare path is a defect ranked by how reachable it is (PRINCIPLE-4); a loss that is told, with a way back, is not a defect.

*basis:* Denver, 2026-12-04, in conversation, reviewing why hardening batch 3 went in circles. Offered 'never', 'never silently' and 'History is enough', with the example of two Macs editing one paragraph while apart, he answered: "yes this works. And I do think it's a real problem and this solves it for me. Option 2".

*provenance note:* Ruled in conversation from options the agent wrote, with a recommendation, which Denver accepted. The option text and examples are the agent's: RULING-25's weaker basis, not a verbatim ruling. Where this basis is decisive for a new case, ask.

*scopes RULING 24:* RULING-24 protects the work 'at all costs' and says deleting state is not deleting history. This ruling says what is owed for the STATE: the page. History retention alone was being read two ways, as enough and as nothing; reviews on batch 3 treated every constructible loss from the page as top severity whatever its reach.

*scope:* The manuscript's visible text under sync, merge, recovery and load. Not the writer's own delete, rewind or revert (their intent, RULING-23's shape), and not a departure for trust (RULING-67), which still leaves.

*status:* Built on the Mac as of 2026-12-11 (told-not-silent plan 5; released 2026-12-11 in v0.51.0 and phone-v0.19.0). The words that leave a page are told, with a way back: two edits to one paragraph (RULING-70), a copy that may appear twice (RULING-72), and, for the shapes nobody has found, the safety net: a paragraph whose words leave an open chapter at a merge or an adoption, with no line, note or trust departure to account for it, is recorded on that Mac and listed in To resolve with Show, Restore and Dismiss (M9-OL-039). Known limits: the net is this Mac's only (not the phone, not Claude); it watches merges and adoptions into an open chapter, not loads (R-F); it is blind on a log with no told-rule line and does not judge lines from older builds; Restore needs the piece open; it brings the paragraph back as itself, notes and translation attached, where this chapter's log held it and it is not standing (recorded, not guessed, plan 1 Task 8), else its visible words as a new paragraph, and a to-do the deletion archived stays archived; a three-device window re-write over newer words is told by a replaced-version note and not caught by the net (R-K, M9-OL-040).

*calls made 2026 12 11:* The build controller's, NOT Denver's rulings, for him to confirm: (R-F) the net watches merges and adoptions into an open chapter, not loads; (R-J) a removal explains an absence only when its remover had seen the exact words this page showed, so a replaced version whose paragraph the other device then removes (plan 2's accepted failure) is now caught by the net on the device that lost the words; (R-K) a three-device window re-write over newer words is told by a replaced-version note, a known limit; the net does not judge lines written by older builds; undoing a Restore does not bring the row back.

### RULING-70 — two edits to one paragraph: the later stands, the other waits (RULING-69's family)  `RATIFIED_FROM_OPTIONS`

> When two devices change the same paragraph without having seen each other's change, the page shows the later edit, and the replaced version waits for the writer on that paragraph, where they can see it and choose to use it instead. Maugham does not merge the two into a paragraph nobody wrote, and does not show the paragraph twice.

*basis:* Denver, 2026-12-04, in conversation. Offered 'later wins, and you're told', 'both stay on the page' and 'merge when the edits don't touch', with the examples of a typo fix against a rewritten sentence, two rewrites of one sentence, and a phone accept against an unsynced Mac edit, he answered: "agree with your recommendation" (the first).

*built on:* Amended 2026-12-04. 'Later' is the order the edits were saved to history, which is not always the order they were written. When one version was typed on top of the other (the text its writer was looking at is exactly the other version), its writer had seen the other: it stands, whichever was saved later, and no note is raised, because nothing was replaced unseen. Anything else follows the statement as it is. Example, found by the page oracle: the laptop adds a sentence that has not reached its history; the page reaches the desktop first, the writer chooses Edit Anyway and adds to it, and the desktop saves; the laptop saves afterwards. The desktop's version, which holds both additions, stands. Denver, in conversation, offered 'leave as is' and this exception with that example and a recommendation for the exception, answered: "go".

*provenance note:* Ruled in conversation from options the agent wrote, with a recommendation, which Denver accepted. The option text and examples are the agent's: RULING-25's weaker basis, not a verbatim ruling. Where this basis is decisive for a new case, ask.

*mechanism note:* Each change line already carries the text the paragraph held before it (`Op.ParagraphChange.prior`), so a change made without seeing another is detectable from the log, not guessed from wording. Verify against the fold before relying on it: step 2's Task 2 check found `prior` nil on some non-mints and non-nil on some mints. The built-on test is the same comparison in the other direction: one change's `prior` equals the other change's `next`. It is exact: if the first writer typed on before saving, neither version holds the other and the statement applies.

*revisit when:* the notes turn out to be frequent; merging edits that do not touch was the option kept for later.

*status:* Built on the Mac as of 2026-12-05, and on the phone (its Accept and reverts write under the rule) as of 2026-12-09. The update gate is built as of 2026-12-10 (told-not-silent plan 4): a new Mac raises a book to schema 11 when it opens it, and the phone writes under the rule only in a book at 11.

*decided by denver 2026 12 06:* (1) The lookalike paste: of the three options put to him (identical matches first with "similar" judged against the same candidates as today; identical matches first accepting that a new paragraph can take a deleted one's identity; leave the matcher and rely on the note), option 1. (2) "Use The Other stays offered while the page has only moved on by the writer's own later typing": a note follows the version that replaced it through later edits whose writer had that version in front of them, so the button is withdrawn only when a change the writer had not seen comes between. (3) A replaced version whose paragraph the other Mac then deletes is accepted as a known failure; its pin stays.

*decided by denver 2026 12 08:* Each put to him with a recommendation; he answered "go" to all: (1) the two known paste leftovers are accepted (an identical copy pasted above the original holds the original's identity, as it always has; a lookalike pasted while a different near-duplicate paragraph is edited in the same change lands that paragraph's notes on the lookalike); (2) the property suite's budget is 24 s.

*decided by denver 2026 12 09:* Put to him together after plan 3, each with a recommendation; he answered "go": (1) "The update gate and the phone. The phone writes under the new rule only in a book already at schema 11, that is, one a new Mac has opened. In a book only old Macs have opened it writes as it did before, so it raises no note an old Mac cannot show." (2) "A phone Reopen & Revert over a Mac edit it had not seen raises a note holding the Mac's words, as its Accept does." Both built 2026-12-10 (told-not-silent plan 4, Tasks 3 and 4); the fold is one, so a Mac's revert raises the note too, which he approved for the phone and was told of for the Mac. Calls the build's controller made, NOT his rulings, for him to confirm: a revert that replaces unseen standing words always raises a fresh open note, even where an earlier answered note held the same words; a revert is always applied, even where the standing version may have been typed after it by a device whose clock runs behind (no words are lost, a note holds them).

*superseded for edits through the door:* 2026-12-11 (RULING-76): the lookalike paste's counting rule (decided 2026-12-06, built 2026-12-08) no longer decides an edit the editor reports. Through the door a pasted copy with nothing selected is always a new paragraph and the original keeps its identity; a paste over a selection keeps the first replaced paragraph's (the lead's ruling, to be confirmed: claim M9-OL-044). The counting rule still runs inside the word-matcher, which now decides only a delivery the door could not choose for (a counted fallback, M9-OL-045).

### RULING-71 — a chapter whose history has not arrived is read, not written (RULING-20's family)  `RATIFIED_FROM_OPTIONS`

> A chapter another of the writer's devices started, whose history has not reached this Mac, opens locked for reading and says its history has not arrived. It unlocks by itself when the history comes. The writer may choose Edit Anyway. If the history then turns up, nothing is dropped: RULING-72 and RULING-69 apply.

*basis:* Denver, 2026-12-04, in conversation. Offered 'open as today', 'wait' and 'read, don't write', with the examples of a laptop lid closed before the history uploaded, a new Mac still filling in, a backup restored without its history, and a real import, he answered: "option 3 is the best one here I think. Agree with recomendation".

*provenance note:* Ruled in conversation from options the agent wrote, with a recommendation, which Denver accepted. The option text and examples are the agent's: RULING-25's weaker basis, not a verbatim ruling. Where this basis is decisive for a new case, ask.

*amends:* The area rule 'nothing here refuses to open a manuscript' (Maugham/OpLog/AREA.md). `DocumentLoadError.waitingForPiece` was its one exception, for a narrowed book; this extends the wait, as a readable state, to every book. Built 2026-12-11: `waitingForPiece` now also ends the un-narrowed case; the area rule in `Maugham/OpLog/AREA.md` names it as the one exception.

*unverified:* That `StructureItem.startedBy` is recorded in every un-narrowed book; how a chapter with no starter recorded is told from one in transit; how much of the read-only recovery door the locked view can reuse. The design settles these before anything is built.

*status:* Built on the Mac as of 2026-12-11 (told-not-silent plan 5; released 2026-12-11 in v0.51.0 and phone-v0.19.0). In any book that has a register, a chapter whose recorded starter is not this device, whose history has not arrived and whose `.md` is not empty opens locked: its text, "This chapter's history hasn't arrived from your other device yet." (or "from Sam", or no name), and Edit Anyway where the starter is the one obstacle; it unlocks by itself when the history lands (M9-OL-037). A narrowed book keeps its waiting state with no preview and no button (R-D). Not built: no poll for a missed arrival (R-E); the phone never mints an opening, so it has no locked chapter. Recorded, not guessed plan 1 (on the branch, unreleased) writes a render companion (`RenderIds`) beside each clean render, but Edit Anyway's opening still mints fresh ids: reusing them lost words where the history arrived in part (M9-OL-060); owed to plan 2. Plan 2a (on the branch `claude/recorded-not-guessed`, unreleased; ships in v0.52.0 with phone-v0.20.0 (schema 13, a paired release)): Edit Anyway reuses the companion's ids and vouches for their words, order and membership (M9-OL-060).

*calls made 2026 12 11:* The build controller's, NOT Denver's rulings, for him to confirm: (R-D) Edit Anyway is offered only where the starter is the one obstacle, so a narrowed book keeps today's waiting state; (R-E) nothing polls for a missed arrival: the chapter retries on any change to its history files and when next selected; the permit is asked about the starter only when the load asks about the opening, so a chapter that already has a history costs no extra manifest read; a starter the register cannot place (an unadmitted device) now reads "…hasn't arrived yet." in a narrowed book, where it used to name a four-character code.

### RULING-72 — the same paragraph only when its words are the same (RULING-20's and RULING-13's family)  `RATIFIED_FROM_OPTIONS`

> Where a chapter exists twice underneath (a copy made before its history arrived, and the original), Maugham treats a copy's paragraph and an original as the same one for the writer's typing only when their words are identical, never on position alone. A paragraph it cannot match that way shows twice and says so, and the writer removes one. Notes follow RULING-13: they move with the text and are marked stale where the match is uncertain.

*basis:* Denver, 2026-12-04, in conversation. Offered 'match by words and position (as built)', 'match only identical words' and 'never match', with the examples of an unchanged paragraph, eleven `CUT TO:` lines, a paragraph whose words no history holds, and a note on the original, he answered: "I think 2 is fine".

*provenance note:* Ruled in conversation from options the agent wrote, with a recommendation, which Denver accepted. The option text and examples are the agent's: RULING-25's weaker basis, not a verbatim ruling. Where this basis is decisive for a new case, ask.

*applied:*
  - **twins** — Confirmed by Denver, 2026-12-04 ("1 to 3 I agree", the design's decision 3): paragraphs with identical words on both sides (a repeated slugline or scene break) pair in order only when both sides hold the same number of them; otherwise they show twice.
  - **the_branch** — `ReMintPlan`'s position-only pairing of unflushed text (final re-review N1, on claude/hardening-2026-11-30c) is outside this ruling and comes out.

*status:* Built as of 2026-12-11 (told-not-silent plan 5; released 2026-12-11 in v0.51.0 and phone-v0.19.0), in Core, on the Mac and on the phone. A re-mint written under order rule 4 aliases a copy paragraph only on identical words; twins pair in order only where their stretch holds equal numbers (R-H, R-I); a copy paragraph it cannot match stays, shows twice and carries "This paragraph may appear twice." with Keep Both and Remove This One (M9-OL-031, M9-OL-038). A re-mint written under rule 3 or older derives as before (R-B). The phone shows the note and answers Keep Both; Remove This One is the Mac's. Project schema 12 (R-A). Recorded, not guessed plan 1 (on the branch, unreleased) leaves Edit Anyway's re-mint as it is: the render companion is written but not used until plan 2 (M9-OL-060). Plan 2a (on the branch `claude/recorded-not-guessed`, unreleased; ships in v0.52.0 with phone-v0.20.0 (schema 13, a paired release)): a whole-text write the words decided marks its guesses, so a paragraph the fallback shows twice says so (M9-OL-058); Edit Anyway with a companion joins by id (M9-OL-060).

*calls made 2026 12 11:* The build controller's, NOT Denver's rulings, for him to confirm: (R-A) the project schema rises to 12 so an older build cannot write beside the new matching; (R-B) the new matching applies only to a re-mint written under rule 4, so no existing book's page changes on upgrade; (R-C) "the same words" is any visible text the original ever had; (R-G) a note is raised only for a paragraph the re-mint itself copied, never for one typed afterwards; (R-H) repeated lines pair per stretch between unique-match anchors, then over the whole chapter, still words only; (R-I) a repeated line pairs only with originals still standing, so a deleted scene's repeated line may come back once with a note rather than a live line vanish silently; Remove This One removes that id exactly and never the original, even if late history aliases the copy; Keep Both followed by late history that proves the copy is the original shows it once, the note gone; Remove This One asks the text door only.

### RULING-73 — Maugham's notes: worked out from the history, answered by the writer (RULING-69's surface; RULING-5's family)  `RULED`

> What RULING-69, RULING-70 and RULING-72 owe the writer arrives as a note from Maugham on the paragraph, in To resolve, on every device. The note is worked out from the history and is never written during a sync; only the writer's answer to it is written.

*basis:* Denver, 2026-12-04, in conversation, his own proposal: "I wodner reading these if what we actually want is a mechanism where in these cases you get annotated paragraphs to resolve - with the comment coming from Maugham?" The agent added the condition that the note is worked out and not written (two Macs would otherwise each write one, and a sync writing on the writer's behalf is the shape of the withdrawn RULING-33 repair); asked whether he agreed, he answered "yes".

*open for the design:*
  - These notes get their own answers (Keep This, Use The Other, Keep Both, Remove This One), not the suggestion Accept, which carries the two meanings of 'accepted'.
  - To resolve groups or filters Maugham's notes apart from editorial ones.
  - Whether the writer's answer needs a new line kind, and so a paired phone release, is unverified.
  - The locked chapter of RULING-71 is a state of the chapter, not a note.

*status:* Built on the Mac as of 2026-12-05; on the phone (the list, Keep This, Reopen) and over MCP (`list_annotations`, `get_annotation`) as of 2026-12-09. Not built: Use The Other and Keep Both on the phone. As of 2026-12-10 a Reopen & Revert that replaces words its device had not seen raises a note holding them, on the Mac and the phone alike (one fold; told-not-silent plan 4, Task 4).

*decided by denver 2026 12 06:* (1) The new sentences, the undo name "Reopen Note" and the History labels are approved. (2) "No mark beside the paragraph. A quiet line instead": when a new note from Maugham appears on the chapter in the editor, one line at the top of the editor says so, with Show, which opens To resolve at the note; it goes when clicked or when the note is answered; a chapter that is not open has the binder's dot.

*decided by denver 2026 12 08:* Each put to him with a recommendation; he answered "go" to all: (1) the quiet line waits for read-through to end; its plural is "Paragraphs here were changed on two devices. A version of each is waiting." (2) Use The Other saves unsaved typing first. (3) The phone (plan 3): the group is "From Maugham"; a row reads "Changed on two devices"; the two versions are "On the page" and "The other version"; the button is "Keep This"; under it, "To use the other version, open this on a Mac." The phone may reopen a note it answered with Keep This. The phone's reading screen carries no signal; the Annotations tab's counts are the signal for this release.

*decided by denver 2026 12 09:* "The quiet line says 'devices', not 'Macs'", since one of the two can be the phone: "A paragraph here was changed on two devices. One version is waiting." and the plural to match. Built 2026-12-09.

*the phone:* Denver, 2026-12-04 ("yeah this is fine" to the agent's split): the phone shows every note from Maugham and offers the answers that change no text (Keep This, Keep Both). An answer that changes text says to open it on a Mac. Use The Other may come to the phone in a later release, behind the same fresh-read guard as Accept. Remove This One stays on the Mac.

### RULING-74 — history travel restores what was there (RULING-22's family)  `RULED`

> A checkpoint revert restores the chapter's state and words as they were at the checkpoint: its words, its paragraph order and which paragraphs are in it. Paragraphs written since leave the page (History can bring them back), and paragraphs that had left come back as themselves.

*basis:* Denver, 2026-12-11, on #163: "the whole point of a checkpoint restore is it restores the state and words as they were then".

*status:* Built on the Mac in plan 1 of 'recorded, not guessed' (Task 7, 473992cb and fix rounds f7ab480a, 720b43b8): one restore line through the chapter's Document carries the checkpoint's order and the witnessed removals; claim M4-RW-044. Lead's rulings around it, to be confirmed: a whole-project revert registers no ⌘Z (M4-RW-045); a revert to a checkpoint holding none of the chapter's text is refused (M4-RW-046); the revert sentences (M4-RW-047).

*overtakes:* RULING-58's clause 'a manuscript revert never removes a paragraph' (see its overtaken-in-part note).

### RULING-75 — a join keeps its words together (RULING-13's family)  `RULED`

> Where one device joins two paragraphs and another device, not having seen the join, edits the absorbed paragraph, the join wins: the absorbed paragraph does not come back, and the other device's version is held in a 'changed on two devices' note on the surviving paragraph, to use or discard.

*basis:* Denver, 2026-12-11, deciding the milestone design's open question (design, 'Decided by Denver, 2026-12-11': "a join wins over another device's unseen edit to the absorbed paragraph, which is held in a note").

*exception to:* RULING-68's 'an edit you had not seen brings a deleted paragraph back': a join is not a deletion, because the absorbed paragraph's words are still on the page inside the survivor.

*status:* Built (on the branch `claude/recorded-not-guessed`, unreleased; ships in v0.52.0 with phone-v0.20.0 (schema 13, a paired release)). A join is recorded on its line (`removed[].into`, order rule 5, schema 13) and wins in the fold over another device's unseen edit to the absorbed paragraph; that edit's words are held (`AbsorbedVersion`) and told in a 'changed on two devices' note on the surviving paragraph, on the Mac, the phone and over MCP: the words can be read and copied, Keep This settles it, and nothing swaps them in (M9-OL-064). A second verb to bring the words back in was dropped on merit (RULING-79). Before this branch a join was a change to the survivor plus a witnessed removal (plan 1).

### RULING-76 — identity is recorded at the act (RULING-13's and RULING-8's family)  `RULED`

> Which paragraph is which, and their order, is recorded from the editor's edits at the moment of the act. Guessing from the words is kept only as a named fallback, counted by reason, never recorded as the writer's act.

*basis:* Denver, 2026-12-11, approving the milestone design 'recorded, not guessed' (docs/superpowers/specs/2026-12-11-recorded-not-guessed-design.md, 'The principle') with "go".

*provenance note:* The design's words are the agent's, approved whole; its 'Calls I made for Denver to confirm' are approved with it only as far as the design says. The lead's rulings made while building plan 1 are filed as claims whose intent says so, not here.

*status:* Plan 1 built on the Mac (unreleased): the door (`Document.recordCommittedEdit` → `ParagraphEditIdentity.choose`), returns as itself, the revert and Restore through the Document, the render companion (written; Edit Anyway's use of it withdrawn to plan 2, M9-OL-060), and the fallback counter (Project Settings ▸ Advanced, 'Identity fallbacks: N'); claims M9-OL-042 to M9-OL-053, and M9-OL-061 (a line typed above a paragraph and split off is new, however the typing was broken). Not yet built: the guess mark and telling the writer (plan 2), join and split records (plan 2), occurrences (plan 3). Plan 2a (on the branch `claude/recorded-not-guessed`, unreleased; ships in v0.52.0 with phone-v0.20.0 (schema 13, a paired release)): joins, splits, Edit Anyway's reused ids and order lines' bases are recorded on the line (schema 13, order rule 5); the fallback marks what it guessed (`guessed`, guessed removals) only where it both left an id out and paired or minted one (M9-OL-058). Occurrences (plan 3) were dropped on merit 2026-12-17 (RULING-79).

*supersedes in part:* RULING-70's lookalike counting rule for edits through the door (its note).

### RULING-77 — what a fallback may still cost (RULING-76's)  `RULED`

> In a screenplay, some lines raising "may appear twice" is acceptable for now; the real fix is to reduce the fuzzing.

*basis:* Denver, 2026-12-11, as relayed by the lead with the plan 1 dispatch: screenplay "may appear twice" is fine for now; the real fix is to reduce the fuzzing.

*provenance note:* Relayed through the lead; no verbatim quote is held in the register. Where its exact words are decisive, ask.

*status:* Plan 1 writes the companion that is to reduce it (M9-OL-051), but Edit Anyway does not use it until plan 2 (M9-OL-060): the open matches by words and a screenplay may still raise the note (M9-OL-053). Plan 2a (on the branch `claude/recorded-not-guessed`, unreleased; ships in v0.52.0 with phone-v0.20.0 (schema 13, a paired release)): Edit Anyway reuses the companion's ids, vouching for each, so a screenplay with a companion naming the file raises no "may appear twice"; without one it matches by words as before (M9-OL-053, M9-OL-060).

### RULING-78 — a deletion takes only the words it saw (RULING-68's)  `RULED`

> A deletion that stood down because another device's change it had not seen gave the paragraph other words is spent: it never takes that paragraph again, even when the paragraph is later typed back to the words the deletion saw, or the change is undone. Only a newer deletion, made having seen the paragraph's latest words, takes it. The deleting writer's ⌘Z of a deletion whose paragraph came back this way changes nothing.

*basis:* The project owner's rulings (i) and (ii), 2026-12-14, relayed by the lead while plan 2a of 'recorded, not guessed' was being built: (i) a removal that stood down stays spent, so the screen equals the log read cold on every device; (ii) the deleter's ⌘Z after the paragraph came back does nothing rather than put the deleted words back beside the newer ones.

*provenance note:* Relayed through the lead; no verbatim quote is held in the register. Where its exact words are decisive, ask.

*amends:* RULING-68: 'a deletion takes a paragraph only when it saw the paragraph's latest words' is read once, when the deletion first meets the unseen change; it is not re-judged against later words.

*status:* Built (on the branch `claude/recorded-not-guessed`, unreleased; ships in v0.52.0 with phone-v0.20.0 (schema 13, a paired release)): `ParagraphMembership.isSpent`; claim M9-OL-062.

### RULING-79 — what the op log promises across devices (RULING-69's and RULING-20's family)  `RULED`

> Maugham is built for one writer moving between their own devices, with iCloud sometimes late, and for collaborators, who are rare. The floor: words another person or another device wrote are never lost silently: they are on the page, or Maugham tells the writer where they are. Above that floor Maugham adds no rules for three-device orderings, clock skew or two devices rearranging a chapter at the same moment.

*basis:* Denver, 2026-12-17, in conversation, resetting the scope of 'recorded, not guessed' ("yes go ahead"). His words: "this feels like it's getting over complicated… cases of me editing on my phone and mac at the same time are deeply unrealistic… corner cases of perfection this system can literally never deliver"; "we do allow collaborators but it is rare in practice".

*applied:*
  - **a note outlives its paragraph's deletion** — Denver, 2026-12-17: where the writer typed over another device's unseen words and then deleted the paragraph, the paragraph stays deleted and the other device's words stay told, in a 'changed on two devices' note saying "This paragraph was deleted since." (M9-OL-068).
  - **a join tells what it held** — The floor applied to RULING-75: the words a join held over another device's unseen edit are told in a note on the surviving paragraph (M9-OL-064).

*known limits accepted:*
  - Two rearrangements of one chapter made on two devices while apart: the later one stands, and nothing says the other was replaced (no words move; the paragraphs are all on the page).
  - Clock skew: a move made on a device whose clock is behind can be undone by an earlier move from a device whose clock is ahead, untold (no words move).
  - A checkpoint restore that overwrites a peer's unseen move says nothing (Denver, 2026-12-14: "file it as a known gap and leave it"; M9-OL-069).
  - Edit Anyway's three named differences while the other device's history has arrived in part (M9-OL-060): a paragraph whose deleting line and the line that wrote its last words have both not arrived shows until they do; a paragraph brought back after a deletion that has not arrived is placed by the order standing until it does; an older build's order lines are not vouched for. Each heals when the history arrives; none loses words.

*dropped on merit:*
  - Notes and buttons for two rearrangements colliding (Show, Use The Other Order); the order-collision derivation was removed with them.
  - The rest of plan 2b of 'recorded, not guessed' beyond what the floor needs (a second verb on the held note, chapter-scoped notes, guessed-removal notes with Restore, translation and to-do follow-through).
  - Plan 3 (suggestion occurrences).

*status:* Applied in 'recorded, not guessed' (on the branch `claude/recorded-not-guessed`, unreleased; ships in v0.52.0 with phone-v0.20.0 (schema 13, a paired release)).

## The enforcement gradient — how each ruling is held

prose → test → tripwire → type → model. A prose-only ruling with LIVE reach is a
promotion candidate. (Source: `_meta.enforcement`; metadata, outside the ruling hashes.)

- **RULING-1** `test` — entry-point refusal pins (RULING-5 family); breadth prose
- **RULING-2** `prose` — parse-path tolerance — no mechanism wanted
- **RULING-3** `deferred` — multilingual scope undecided
- **RULING-4** `test` — trash restore/validate pins; op-log append-only pins
- **RULING-5** `type+test` — SuggestionSplice.Outcome makes the violation unrepresentable; pins on Mac/phone/core
- **RULING-6** `prose` — surface conventions
- **RULING-7** `test` — unreadable-note, emptyTrash honesty, decline-notice pins
- **RULING-8** `prose` — meta-rule; enforced case-by-case through filings
- **RULING-9** `prose` — ratified surface
- **RULING-10** `test` — dedupe-the-filename pins; a Collection piece: AddLoosePieceTests.test_addLoosePiece_keepsTheWritersTitleWhenOnlyTheFileNameIsTaken
- **RULING-11** `test` — MarkdownDisplayFilter round-trip property tests
- **RULING-12** `deferred` — needs re-ruling on the corrected basis
- **RULING-13** `test` — stale-mark pins (ShingleMatcher / annotations)
- **RULING-14** `prose` — ingestion boundary
- **RULING-15** `type+test` — typed mover + TrashSubject.captureAsset; M3-TR-059/060 pins
- **RULING-16** `prose` — process discipline
- **RULING-17** `prose` — ratified behaviour
- **RULING-18** `prose` — attribution boundary
- **RULING-19** `prose` — layering principle; applied in filings
- **RULING-20** `prose` — root
- **RULING-21** `prose` — scope clause on R7
- **RULING-22** `test` — many pins across trash/rewind/annotations
- **RULING-23** `test` — sweep/destroy pins
- **RULING-24** `test` — append-only + derive-exact pins; tier boundaries prose
- **RULING-25** `test` — RewindTravelReopenTests + characterisation
- **RULING-26** `test` — accepted-status travel pins
- **RULING-27** `test` — nearest-resolution pins
- **RULING-28** `test` — RewindImpactTests (preview+toast from one mirror)
- **RULING-29** `test` — caller census + undoable-reopen pins
- **RULING-30** `prose` — RULED, NOT YET RE-FILED: the presentation duty (blank reads as deletion everywhere) is unverified against the pane — residual in PLAN
- **RULING-31** `test` — reason-history pin
- **RULING-32** `test` — DocumentNoticeTests sweep-summary pins
- **RULING-33** `test` — WITHDRAWN 2026-12-01 — the withdrawal is pinned by AnnotationConvergenceTests and TripwireGrepTests.test_noProductionCodeWritesRejectConvergence; AnnotationRace_Fixed no longer describes the app
- **RULING-34** `test` — withdrawn-listed-and-restorable pin
- **RULING-35** `test` — AnnotationRowPolicy pin
- **RULING-36** `test` — sorted-mirror pin
- **RULING-37** `test` — no-op-costs-nothing pins
- **RULING-38** `test` — restore-beside pins
- **RULING-39** `test` — directory-sweep pins
- **RULING-40** `test` — gesture-scoped restore pins
- **RULING-41** `test` — disk-matches-binder pin
- **RULING-42** `test` — TrashRestoreReport pin
- **RULING-43** `type+test` — TrashSubject.internalArtifact + refusal pins
- **RULING-44** `prose` — ruled-quiet: no warning owed — nothing to enforce
- **RULING-45** `type+test` — carriesFile:false entries + link round-trip pins
- **RULING-57** `test` — RewindReturningAcceptTests + PartialRestoreStrandedAcceptTests returning pins
- **RULING-58** `test` — FigureRestoreNotePlanTests (core) + FigureReturningAcceptTests, FigureAnnotationDispositionTests restore pins
- **RULING-59** `test` — FigureAnnotationDispositionTests/FigureVisitTests guarded-accept pins; AcceptOverAppliedTextTests; SuggestionSpliceTests.test_planAccept_*
- **RULING-60** `test` — ResearchTableVersionTests flush-arm pins (test_aFlushWhoseVersionCannotBeKeptSavesAnyway and the kept-aside arm tests) + ResearchTableGridTests leave/close pins
- **RULING-61** `test` — AddNoteToolTests.test_addNoteIntoThePaletteGroupIsRefused_andCreatesNothing + UpdateNoteToolTests.test_aCardUnderARenamedPaletteGroupIsStillRefused + ResearchSubjectRoutingTests role-first pins
- **RULING-62** `test` — ResearchNoteDoorTests outside-change pins + ResearchNoteEditorReloadTests / PaletteCardEditorReloadTests reload pins
- **RULING-63** `test` — ResearchMoverOutsideResearchTests missing-row, partway-failure and restore-refusal pins + TrashCharacterization moveToTrash no-folder pins
- **RULING-64** `test` — AutosaveOffMainTests.test_anAutosaveCutBetweenTheMirrorAndTheWriteLeavesNoDivergedBackup + LoadDivergenceSnapshotTests.test_anOutsideEditBesideAPendingFileIsStillBackedUpOnce
- **RULING-65** `tripwire+test` — TripwireGrepTests.test_rewritingAChaptersResearchAsksItsPostureAtTheNamedPlaces (+ planted control) + ResearchPostureTests + PostureTests.test_editResearchAnswersAsRestructureUnderEveryPosture (core)
- **RULING-66** `test+tripwire` — FigureSourceSeenTests (core: the older build's reading, the rule, fold, inverse, simulation, restore) + FigureSourceRefreshTests (Keep, Refresh, a picture, a gone source, the door) + ResolveFigureSourceTests.test_aChangedSnapshotOffersRefreshAndKeepOnlyWhereTheyCanAct + TripwireGrepTests figure mutator census (keepThisCopy, refreshFromSource)
- **RULING-67** `test` — DocumentStoreAdmissionTests.test_aRevokedParagraphTypedInJustBeforeTheRevocationLeaves + test_aRevokedParagraphTypedInDuringTheRevocationsReReadLeaves + ParagraphMembershipTests.test_aMarkedCreationNotHandedLeavesThoughTypedIn + test_anOldCreationNotHandedLeavesThoughTypedIn (core, step 2's trusted creation)
- **RULING-68** `test` — ParagraphMembershipTests.test_typingTheDeleterNeverSawBringsItBack (core) + ParagraphOrderTests.test_writtenTypingInAParagraphThePeerDeletedComesBack + MergeTypingTests.test_load_typingAwayAParagraphTheMergeChangedKeepsIt
- **RULING-69** `test` — UnexplainedLossTests (judge: what explains an absence, and what does not) + UnexplainedLossNetTests (a planted fault through a real Document at the merge and at the adoption; a control; the session's wiring) + ToldNotSilentPropertyTests (every generated shape records nothing, and the net judged and explained a non-zero count) + RestoreAsItselfTests (Restore and Recovered History bring the paragraph back as itself, plan 1 Task 8) + UnexplainedLossSurfaceTests (the row, Show, Restore, Dismiss, the quiet line) + ReplacedVersionTests / PossibleDuplicateNotesTests (the told half) (M9-OL-032, M9-OL-038, M9-OL-039, M9-OL-040).
- **RULING-70** `test` — ReplacedVersionTests (core: the fold records the version a told-rule change replaced unseen; lapse, R5, R6, the typed-on-top exception, a record following its replacing version through typing that saw it, old logs record nothing) + MergeTypingTests.test_load_typingInAParagraphTheMergeChanged + test_aMergeUnderTypingWritesNothing (the merge keeps the `prior` the writer typed over and writes no line of its own) + ToldNotSilentPropertyTests.test_sameParagraph_isTold (53 notes at 10 histories; 97 at 20) + test_typingUnderASync_isTold (29 at 10; 77 at 20) + test_editAnywayAhead_nothingLeavesThePage (2). + PhoneToldAcceptTests.test_aPhoneAcceptOverAnUnsyncedMacEditIsToldOnBothDevices + test_theAcceptIsTheShapeTheMacPinReads + test_theRevertThatPutsTheWordsBackIsMarkedWithNoMarks + test_aLineIsMarkedOnlyWhenItCarriesWords (phone: an Accept over an unsynced Mac edit is told on both devices; a line is marked only when it carries words) + test_aStalePhoneRevertAfterUseTheOtherLeavesTheNoteOnBothDevices (a revert that had not seen Use The Other leaves the note, R9 corrected 2026-12-09) + PhoneToldAcceptSyncTests.test_aPhoneAcceptOverAnUnsyncedMacEditIsToldOnBothMacs (two open Macs)  + ToldSchemaGateTests (a new Mac raises a book to 11 at open and keeps it there) + PhoneToldAcceptTests (a book at 10 writes plain, at 11 or above marked; a lowered or unreadable number writes plain) (the update gate, 2026-12-10) + AcceptRevertOverUnsavedTypingTests (Accept and Revert save unsaved typing first) (M9-OL-032, M9-OL-035).
- **RULING-71** `test` — PermitLoadTests + LocalWritePermitTests (core: only the starter's Mac mints the opening in a book with a register) + DocumentWaitingTests + AdmissionPermitTests (the load door, Edit Anyway, the rename sweep, Replace, the assistant, the arrival) + LockedChapterOutcomeTests (the pane's outcome) (M9-OL-037).
- **RULING-72** `test` — ReMintAliasTests (`wordsOnly_`) + ReMintFuzzTests.test_wordsOnlyLosesNothingAndNeverAliasesWithoutTheWords (core) + PossibleDuplicateNotesTests + PossibleDuplicateAnswerTests + PossibleDuplicateNoteSurfaceTests + ReMintNotesFollowTests + the phone's MaughamNotePresentationTests and PhoneMaughamNoteAnswerTests + ToldNotSilentPropertyTests (twins and the unmatched copies in the edit-anyway shapes) (M9-OL-031, M9-OL-038).
- **RULING-73** `test` — MaughamNotesTests (core: worked out, id the same on every device, a stet settles and a reopen opens, deriving writes nothing) + MaughamNoteAnswerTests (a sync writes no line; Keep This, Use The Other, their ⌘Z, the refusals; Use The Other still offered after the writer's next burst) + ResolveMaughamNotesTests (the From Maugham group, its counts and answers' offers). + PhoneMaughamNotesTests.test_aToldCollisionYieldsOneOpenNoteWithBothTexts + test_anAssistantSignedStetLeavesTheNoteOpen + PhoneMaughamNoteAnswerTests.test_keepThenReopenRoundTripsThroughCoreDerive + test_performRefusesKeepThisWhereDisposeIsRefusedAndWritesNothing (the phone's From Maugham group, Keep This and Reopen) + MaughamNoteAnswerTests.test_aPhonesKeepThisSettlesTheNoteOnAnOpenMacWithNoReload (the Mac reads a phone's answer) + AnnotationReadToolsTests.test_anOpenNoteEndsTheListWithBothTextsAndASettledOneCarriesAnsweredAt + test_getAnnotationReturnsANoteWithItsAnswerHistoryAndAnUnknownMnIdIsNotFound + test_noWriteToolActsOnANoteId (Claude reads them and cannot answer) + ReplacedVersionTests.test_aRevertOverWordsItsWriterNeverSawRecordsThem + PhoneToldAcceptSyncTests.test_aPhoneRevertOverAnUnseenMacEditIsTold_revertFirst / _macEditFirst + PhoneToldAcceptTests.test_aPhoneRevertOverAMacEditItNeverSawRaisesANote (a revert over unseen words is told) (M9-OL-032, M9-OL-033, M9-OL-034, M9-OL-035, M9-OL-036).
- **RULING-74** `test` — CheckpointRevertOrderTests (order and membership on both Macs, a closed piece, the cold read) + ToldNotSilentPropertyTests.test_doorActs_keepEveryNoteOnItsParagraph (every generated revert, live and cold) (M4-RW-044).
- **RULING-75** `prose` — Not built: plan 2's join record. No test holds it yet.
- **RULING-76** `test` — ParagraphEditIdentityTests + EditIdentityGeneratedTests (core) + EditIdentityDoorTests + EditIdentityEditorTests (incl. the wired-surfaces and memory censuses) + IdentityFallbackCounterTests + ToldNotSilentPropertyTests.test_doorActs_keepEveryNoteOnItsParagraph (M9-OL-042, M9-OL-045, M9-OL-047, M9-OL-049, M9-OL-051).
- **RULING-77** `test` — EditAnywayReusesIdsTests.test_withoutACompanionTheSameScreenplayMayAppearTwice (M9-OL-053).

## Principles — how to judge, not what to decide

### PRINCIPLE-1

> A decision's correctness is a function of how much depends on it. A ruling that was right when three things depended on it can be a bug when thirty do — without anyone changing it.

*basis:* Denver, on RULING-13: 'a decision we made a long time ago, when fewer things depended on it.'
*operational:* The register already carries reverse-dependency counts per claim (Phase 5). AGE x REVERSE-DEPENDENCY is the re-examination queue: old rulings whose dependency count has grown are the ones to revisit, and nothing about the code changing signals it. This is what the Phase 5 ratchet analysis measured without knowing what it was for.

### PRINCIPLE-2

> An enhancement is not a defect. A behaviour that violates no ruling is CORRECT, even where a better experience is imaginable. The register records ruling violations; it must not accumulate wishes.

*basis:* Denver, on RULING-17.
*why it matters:* Without this, every characterization finding reads as a potential bug and the defect queue inflates until nobody reads it. The register's authority depends on a DEFECT meaning exactly one thing: this violates a stated ruling.
*test:* name the ruling it violates. If you cannot, it is not a defect.

### PRINCIPLE-3

> Every finding is answered on TWO INDEPENDENT AXES, in order, and an earlier answer never substitutes for a later one.
  1. VIOLATION — does it violate a stated ruling? The ruling must reach it BY SCOPE, not by symptom. Name the ruling AND show the case falls inside its stated scope.
  2. INTENT — did we mean to offer this surface? Answered INDEPENDENTLY of (1).
  3. DISPOSITION — if unintended: CLOSE if the language allows, GUARD if it does not, ACCEPT only with a stated reason.
A finding may be NOT_A_DEFECT and still CLOSE. Those are different questions.

*basis:* Denver: 'the collapsing is useful so this might just be a sequencing issue — we need to make sure we aren't leaving things as open and accepted that should be tagged as close because it's an unwanted surface.'
*catches over application:* Scope-match instead of symptom-match. RULING-11's scope is Maugham's own invisible metadata — anchors, structural framing. The `kind:` one-shot rule is a CONTENT parsing rule, so R11 does not reach M1-C-021. RULING-1's scope is entry points and content that cannot be read back; a SensoryNote's single-line shape reads back fine, so R1 does not reach InboxEntry #7. Both errors are caught by asking 'is this in scope?' rather than 'did the same kind of thing happen?'
*catches under closure:* Axis 2 runs regardless of axis 1. The five items reclassified NOT_A_DEFECT under PRINCIPLE-2 are unwanted surface and must still carry CLOSE.
*audit step:* After any ruling round, list what the ruling was taken to settle and defend each against the ruling's SCOPE clause. ~30% of this session's resolutions failed that test.

### PRINCIPLE-4

> A ruling violation is a DEFECT regardless of how few writers can reach it. Reachability is recorded separately and governs PRIORITY. A defect may rationally never be fixed on ROI grounds — and that is NOT the same as an accepted limit: an accepted limit is correct by decision, a never-fix defect stays wrong.

*basis:* Denver: 'it is technically an issue but so unlikely that the priority of fixing it is miniscule and it would likely never be worth the ROI.'
*why the distinction matters:* Reachability drifts without anyone deciding anything. A defect parked on ROI re-prioritises itself the day its audience changes; an accepted limit does not, because it was ruled correct. Filing the first as the second loses that.
*relation to PRINCIPLE 1:* Same shape one level down. P1: a DECISION's correctness is a function of what depends on it. P4: a DEFECT's priority is a function of who can reach it. Both drift silently and neither is visible to any test.
*caution:* Reachability is the judgement I have been most wrong about — M1-C-053 was filed as a characterization curiosity until its callers were traced and the palette editor turned out to hand it free text. A reachability rating must cite the call path it was derived from, not an intuition.
