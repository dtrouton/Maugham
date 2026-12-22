import Foundation
import MaughamCore
import os

// Subsystem from the running bundle id so dev/stable logs separate without
// hardcoding "com.maugham" (tripwire 13 spirit); mirrors `documentLog`.
private let compilerLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "Compiler")

/// **The production wiring: one project window's stores, as the closures the
/// orchestrator runs on.**
///
/// Separate from `CompilerOrchestrator.swift` so that file names no store. The
/// `Environment` seam exists to keep the run logic testable without a project
/// on disk, and a factory sitting beside it that reaches for `ProjectStore`
/// would quietly re-couple the two.
///
/// **Every capture is weak.** `ProjectWindow.onDisappear` calls `detach()`,
/// which drops these closures — but SwiftUI never dismantles a closed window's
/// view graph, and an orchestrator that outlived one teardown path while
/// holding a strong `ProjectStore` would keep the whole project in memory with
/// nothing on screen. The weak captures make that impossible rather than
/// merely unlikely; `detach()` is still what stops the *session*, which no
/// capture policy can do.
extension CompilerOrchestrator.Environment {

    /// - Parameters:
    ///   - declaredWorld: the per-device cache of Claude's readings. Held
    ///     weakly like every other store here, and consulted before anything is
    ///     derived — the whole point of the lazy trigger.
    ///   - bible: the per-device ledger of facts the manuscript has
    ///     established. Read before a run (sliced by subject) and written after
    ///     one.
    ///   - makeDeriver: how a derivation is spawned, given the model to spawn
    ///     it on. `nil` — every production caller — means the real one-shot
    ///     `claude -p`. A test that let that through would spawn a real,
    ///     billing process, so the seam exists for the suite that proves a
    ///     derived reading is CACHED
    ///     (`CompilerRunCommandTests.test_productionCachesWhatItDerives`) and
    ///     for nothing else.
    @MainActor
    static func production(
        store: ProjectStore,
        documentStore: DocumentStore,
        projectURL: URL,
        declaredWorld: DeclaredWorldStore,
        bible: BibleStore,
        preferences: UserPreferences,
        model: String = CompilerOrchestrator.defaultModel,
        makeDeriver: (@MainActor (String) -> WorldDeriver)? = nil,
        /// Whether a quit has begun — `QuitRefusal`'s own question. Asked by
        /// the closed-piece landing after each suspension; a seam for tests.
        isQuitting: @escaping @MainActor () -> Bool = { MaughamAppDelegate.quit?.hasBegun ?? false },
        onRunAcknowledged: @escaping @MainActor (CompilerOrchestrator.Acknowledgment) -> Void
    ) -> CompilerOrchestrator.Environment {
        // Built here rather than as a default argument, which cannot see
        // `preferences`. One deriver per derivation, deliberately: the model is
        // a spawn-time argument (as it is for the session), and a derivation
        // holds nothing between calls worth keeping warm — its one cached
        // value, the CLI's path, is re-found from well-known locations without
        // a subprocess in the ordinary case.
        let deriverFactory: @MainActor (String) -> WorldDeriver = makeDeriver ?? { model in
            ClaudeWorldDeriver(
                model: model, cliOverride: nil,
                // Read at every spawn, never captured as a value — the toggle
                // governs derivation exactly as it governs the run (ADR 0028's
                // one toggle), and `nil` preferences means refuse.
                isEnabled: { [weak preferences] in preferences?.mcpEnabled ?? false })
        }
        return CompilerOrchestrator.Environment(
            projectId: ProjectIdentifier.id(for: projectURL),
            // The Diagnostics pane's gear menu (Task 8) — read once here at
            // `configure()` and kept current afterward by
            // `CompilerOrchestrator.updateModel(_:)`, which the gear menu calls
            // directly rather than re-running `production`.
            model: model,
            prepareForRun: { [weak documentStore] docId in
                // **Close the writer's burst before anything reads the log.**
                // ⌘S does the same thing for the same reason
                // (`ProjectWindow`'s checkpoint path): a keystroke that acts on
                // the manuscript has to act on the manuscript as it is, and
                // until the burst closes the last sentences exist only in the
                // `PendingBuffer`. A document that is not open has no burst.
                guard let document = documentStore?.document(forDocId: docId) else { return }
                do {
                    try await document.flushBurstNow()
                } catch {
                    // **Proceed.** Unlike `Document.close()`, which is the last
                    // chance those words have and therefore re-persists them
                    // itself, this failure costs nothing: the pending buffer is
                    // still intact (`flushBurstNow` clears it only after a
                    // successful append), so the next burst or the close still
                    // carries the prose. All this run loses is the newest
                    // paragraphs, and a delta one burst stale is worth more to
                    // the writer than a refused ⌘R. Logged rather than counted
                    // — `closeBurstFlushFailures` is close's own counter and
                    // means something narrower than "a flush failed".
                    compilerLog.error(
                        "burst flush before a compiler run failed for doc \(docId, privacy: .public); running on the un-flushed snapshot: \(error.localizedDescription, privacy: .public)")
                }
            },
            reading: { [weak documentStore] docId in
                // The OPEN document, by id — the live paragraphs, which lead
                // the derived `.md` by up to one debounce window (ADR 0018/0019,
                // tripwire 20). A doc that is not open has no unsaved delta to
                // check and no `Document` to read.
                guard let document = documentStore?.document(forDocId: docId) else {
                    return nil
                }
                return CompilerOrchestrator.DocumentReading(
                    ops: document.opLogSnapshot,
                    paragraphs: document.paragraphs,
                    sequence: document.sequence)
            },
            liveParagraphText: { [weak documentStore] docId, paragraphId in
                documentStore?.document(forDocId: docId)?.paragraph(id: paragraphId)
            },
            intent: { [weak store] docId in
                // `ProjectStore.effectiveIntent(forDocId:)` — the piece-first,
                // project-fallback resolution, shared with the intent strip
                // (M2 §6.1) rather than spelled twice. A strip showing the
                // chapter's intent while the run was briefed on the book's is
                // a lie about what Claude was told.
                guard let store,
                      let resolved = store.effectiveIntent(forDocId: docId) else {
                    // Absence is valid and mints nothing (M1A's rule). The
                    // prompt simply carries nothing declared.
                    return nil
                }
                // The statement WHOLE: the briefing takes its essay half, and
                // the derivation reads all of it — the rulings are half of what
                // there is to derive, and a reading made from the essay alone
                // would drop every decision the writer has ruled.
                // RULING-54: `statementText` throws on an unreadable file.
                // For the briefing that maps to the absence arm above — the
                // run carries nothing declared — and the Intent pane's editor
                // owns surfacing the refusal. RESIDUAL, recorded: a statement
                // the writer DID declare that has become unreadable briefs as
                // undeclared without a run-side signal; if that silence ever
                // matters in practice, this closure wants a throwing
                // signature so the run can refuse instead (register queue).
                guard let text = try? store.statementText(of: resolved) else {
                    return nil
                }
                return CompilerOrchestrator.IntentBriefing(
                    statementText: text,
                    // `DeclaredWorldStore`'s own spelling, asked for rather
                    // than rebuilt (that type's own doc: two spellings are two
                    // caches, and one of them is never hit).
                    scopeKey: DeclaredWorldStore.scopeKey(for: resolved.scope))
            },
            lessons: { [weak store] in
                // The ledger has project scope by construction (Task 1:
                // `StatementConvention.newPath` answers nil for a
                // document-scoped one), so there is nothing to resolve
                // piece-first here the way `intent` above must.
                //
                // RULING-54: `statementText` throws on an unreadable file, and
                // this is a fringe reader like `StatementPane.rulings` — a run
                // briefed on no ledger is the same run every project got
                // before the writer kept their first lesson, and the pane's own
                // editor owns surfacing the refusal. RESIDUAL, recorded with
                // `intent`'s: a ledger the writer DID declare that has become
                // unreadable briefs as absent with no run-side signal.
                guard let store,
                      let ledger = store.statement(kind: .lessons, scope: .project)
                else { return nil }
                return try? store.statementText(of: ledger)
            },
            authorReader: { [weak store, weak documentStore] _ in
                // **Who reads a CHECK — the roster's choice, resolved at the
                // KEYSTROKE** (two loops P2 Task 4).
                //
                // `ProjectManifest.authorReader(choice:statementText:)` is the
                // one resolution: the writer's stored choice where its subject
                // is still there, else the default rule — the coach while her
                // seat is held, else a named first reader, else nobody.
                //
                // **It takes no piece and reads no review-board memory.** What
                // lane a chapter is parked in is a fact about the round loop,
                // and a check that read it signed Author's notes with an editor
                // the writer never chose. The docId is therefore ignored — the
                // seat is held over a book, not over a chapter — and the
                // parameter stays because the orchestrator's closures are keyed
                // alike.
                //
                // **The statement is read HERE, per run, and cached nowhere.**
                // The first reader's description is prose the writer edits in a
                // pane between one ⌘R and the next; a copy held anywhere would
                // brief a reader the writer has since rewritten. `statementText`
                // throws on an unreadable log (RULING-54) and the resolution
                // absorbs it — she keeps her name, which is manifest metadata
                // and true whatever the log says.
                //
                // A closed project answers `.nobody`, which is M2's passless
                // ⌘R rather than a failure: the run still happens, briefed on
                // no reader and signed "Claude".
                guard let store else { return .nobody }
                return store.manifest.authorReader(
                    choice: documentStore?.uiState.authorReaderChoice,
                    statementText: { try store.statementText(of: $0) })
            },
            roundEditor: { [weak store, weak documentStore] docId in
                // **Who reads a ROUND** (two loops P1 Task 2, spec §2):
                // `ProjectManifest.roundEditor(forPiece:memory:)` — the stage
                // the writer put this piece in, validated against the ladder as
                // it stands. It is never the coach, and nil is not a fallback:
                // `runRequested` refuses the press with `.noEditor` and starts
                // nothing.
                //
                // The memory is read off `uiState` rather than any window's
                // `@State` mirror, for the margin stamp's reason
                // (`ProjectWindow`, the `activeReviewPassId` closure): the
                // mirror is per WINDOW, and a second window on the same project
                // recording a pass would leave this one filing rounds into a
                // lane the writer left. A run record is a durable write, so it
                // reads the shared value.
                //
                // Keyed `forPiece:` with a document id, as every other reader
                // of the memory is: the piece IS the document here.
                guard let store, let documentStore,
                      let stage = store.manifest.roundEditor(
                        forPiece: docId,
                        memory: documentStore.uiState.activePassMemory)
                else { return nil }
                return CompilerOrchestrator.ActivePass(
                    id: stage.id, name: stage.name,
                    editorName: stage.effectiveEditorName,
                    brief: stage.effectiveBrief)
            },
            // **May this Mac run a round here** (P3c Task 6, plan ruling R4):
            // the SETTLED posture's answer — an acting door (controller ruling
            // I), so never the drawing door's provisional one, which in the
            // frames after a demotion is still the answer it gave before it
            // (`PostureSurfaceTests.test_theRoundDoorRefusesADemotionBefore…`).
            // A closed window answers nil: there is nothing to run a round in,
            // and *not your piece* would be the wrong thing to say about it.
            mayRunRound: { [weak documentStore] docId in
                guard let documentStore else { return nil }
                return await documentStore.settledPosture(forDocId: docId)
                    .allows(.runRound)
            },
            // **The project's own type**, for the letter's scene position
            // (spec §3.4). `ProjectManifest.type` — the same field
            // `ResearchScope`'s routing asks of it — read weakly like every
            // other store closure here. A closed project answers `nil`, which
            // `ScenePosition.derive` reads as prose.
            projectType: { [weak store] _ in store?.manifest.type },
            cachedWorld: { [weak declaredWorld] briefing in
                // The hash gate is the whole cache: a reading is served only
                // against the exact text it was made from, so the writer
                // editing their statement retires it without anyone
                // remembering to invalidate. `sourceHash` is asked of
                // `DerivedWorld` — the one place it is computed.
                declaredWorld?.cached(
                    forScopeKey: briefing.scopeKey,
                    sourceHash: DerivedWorld.sourceHash(of: briefing.statementText))
            },
            deriveWorld: { [weak declaredWorld] briefing, model in
                guard let world = await deriverFactory(model)
                    .derive(statementText: briefing.statementText) else {
                    // A failure caches nothing. There is no such thing as a
                    // cached "could not read this" — the next run retries, and
                    // by then the CLI may be installed or the toggle back on.
                    return nil
                }
                declaredWorld?.store(world, forScopeKey: briefing.scopeKey)
                return world
            },
            bibleSlice: { [weak bible] deltaProse in
                // **The slice rule lives on the store** (`BibleStore
                // .slice(matching:)`), not here, because the translator's
                // briefing now slices the same ledger — and two copies of the
                // rule is how the two runs would come to disagree about which
                // facts a run is entitled to. What stays here is the
                // compiler's own answer to WHAT prose to slice against: this
                // run's delta.
                bible?.slice(matching: deltaProse) ?? []
            },
            annotationContext: { [weak documentStore] docId in
                // **⌘R requires an open document**, so this resolves in every
                // real run; a document that is not open has nothing to read
                // and briefs nothing rather than reopening it behind the
                // writer. (The landing is the one reader of a closed piece,
                // and only for a run already in flight: `landOnClosedPiece`.)
                guard let document = documentStore?.document(forDocId: docId) else {
                    return []
                }
                // **Unfiltered** — `statuses: nil` rather than the `[.open]`
                // default. Half of what this briefing is for is the notes the
                // writer has SETTLED, and every one of those is invisible to
                // the default filter (M5-AN-002's documented footgun, and the
                // reason `stetAnnotation`'s own drift guard spells the same
                // thing out).
                //
                // Every pass's notes, not this run's lane: the writer's answer
                // is a fact about the note, and a finding they rejected in the
                // Line pass is one Gould must not raise either. The lane
                // decides what a round is FOR; it does not decide what has
                // already been said about the piece.
                //
                // **The projection and the order are `gather`'s**, not this
                // closure's — including the settled half's `resolvedAt` sort,
                // which is what makes the briefing's cap spend its words on
                // the notes the writer settled most recently rather than on
                // the ones the model raised most recently. Written there so it
                // is testable without a project on disk.
                return CompilerAnnotationDisposition.gather(
                    from: document.annotations(filter: AnnotationFilter(statuses: nil)))
            },
            mintAnnotations: { [weak documentStore] notes, context in
                // **The open piece.** ⌘R requires one (`runRequested`'s
                // `reading(docId) != nil` guard), and `finish` comes here only
                // while it is still open; a piece closed between the send and
                // the answer lands through `landOnClosedPiece` below instead.
                guard let document = documentStore?.document(forDocId: context.docId) else {
                    return .nothing
                }
                return await Self.mintCompilerNotes(notes, context, into: document)
            },
            landOnClosedPiece: { [weak store, weak documentStore] docId, stillCurrent, work in
                // **The piece closed mid-run** (#155 E1, D1). Its notes land
                // the way an MCP note reaches a piece that isn't open —
                // `withAnnotationDocument`, the one open-else-transient door,
                // through `DocumentStore.loadManuscript` (tripwire 59) as the
                // assistant. Never registered, never shown; closed (and
                // awaited) after the mint, so the run is over only when its
                // notes are durable. The anchors parse against the piece's
                // CURRENT op-log state, as an open piece's do at ingest.
                guard let store, let documentStore else { return .couldNotLand }
                // Retired, or a quit began (#152 Q7's question): the doc this
                // would load is one Q5's quit sweep never sees.
                let current = { stillCurrent() && !isQuitting() }
                // Posture first, through its one door (tripwire 51): what the
                // assistant may leave on this piece. **Only this path asks**:
                // the open path writes through the writer's own live Document,
                // where the editor's posture already governs; here Maugham
                // loads the piece itself, as the assistant, the way MCP does.
                guard await documentStore.settledPosture(forDocId: docId, as: .assistant)
                    .allows(.annotate)
                else {
                    compilerLog.error(
                        "the compiler's notes were refused by posture on closed doc \(docId, privacy: .public)")
                    return current() ? .couldNotLand : .abandoned
                }
                // After the posture wait, and nothing suspends between here
                // and the door's load.
                guard current() else { return .abandoned }
                do {
                    let landed = try await withAnnotationDocument(
                        store: store, projectURL: projectURL, documentId: docId,
                        awaitingClose: true,
                        // Asked at the close: a quit underway rotates nothing
                        // (D3), whichever suspension it began in.
                        rotatingSegmentsOnClose: { !isQuitting() }
                    ) { document -> Bool in
                        // After the load: a quit that began during it mints
                        // nothing (the door still closes the document).
                        guard current() else { return false }
                        await work(CompilerOrchestrator.Landing(
                            paragraphText: { document.paragraph(id: $0) },
                            mint: { notes, context in
                                await Self.mintCompilerNotes(
                                    notes, context, into: document, stillCurrent: current)
                            }))
                        return true
                    }
                    return landed ? .landed : .abandoned
                } catch {
                    // Trashed, moved away, being promoted, or waiting for its
                    // history: nowhere to land, so the run is not filed (D2).
                    compilerLog.error(
                        "the compiler's notes had nowhere to land: doc \(docId, privacy: .public) could not be loaded: \(error.localizedDescription, privacy: .public)")
                    return current() ? .couldNotLand : .abandoned
                }
            },
            pieceTitle: { [weak store] docId in
                store.flatMap { TreeWalk.find(id: docId, in: $0.manifest.structure)?.title }
            },
            recordFacts: { [weak bible] candidates in
                // `record` dedupes on `(subject, fact)` itself, so a second run
                // over the same delta lands nothing new.
                bible?.record(candidates)
            },
            pinnedListing: { [weak store] docId in
                guard let store else { return [] }
                // `PinnedReferenceResolver`, which the tree's folds also call
                // (`PieceFoldContents`). A run must not
                // be briefed on a different set from the one the writer is
                // looking at, and the assembly is where that could diverge —
                // the attached-or-sidecar scene discriminator, the manifest
                // index, and `linkedResearchIds` rather than
                // `StructureItem.links`. See that file for what each costs.
                // `pinnedListingLines` carries the resolved `PinnedShelf`'s own
                // section grouping into the lines below (references-shelf,
                // Task 3): a run reads the same "## <region>" headings the
                // writer sees in the pane, not a re-alphabetised flat list.
                //
                // **And the notes themselves ride in, under a cap** (the
                // reader's-own-session spec §4). A shelf of titles reads to
                // the model as work to be done before it can start — whole
                // thinking phases went on fetching 700-character notes the
                // briefing could have carried whole — and the writer pinned
                // them precisely so the run would have read them.
                return Self.pinnedListingLines(
                    PinnedReferenceResolver.pins(
                        forDocId: docId, store: store, projectRoot: projectURL),
                    body: { pin in
                        Self.pinnedBody(for: pin, store: store, projectRoot: projectURL)
                    })
            },
            paletteListing: { [weak store] in
                guard let store else { return [] }
                // `PaletteLookup.paletteCards(in:)` reads the manifest only —
                // no file parse — which is what makes this cheap enough to
                // resolve on every run rather than `ProjectStore.loadPalette
                // Cards()` (`list_palette_cards`'s own path), which parses
                // each card's markdown file for fields this listing does not
                // need (kind, swatches, notes).
                return PaletteLookup.paletteCards(in: store.manifest.research)
                    .map { "\($0.title) (\($0.id))" }
            },
            writeMCPConfig: {
                try ClaudeCLISession.writeMCPConfig(
                    bridgeBinary: ClaudeCLISession.bridgeBinary,
                    socketPath: BuildVariant.current.mcpSocketPath,
                    to: ClaudeCLISession.sessionConfigDirectory)
            },
            makeRunner: { configURL, model in
                ClaudeCLISession(
                    model: model,
                    confinement: .bridged(mcpConfigPath: configURL),
                    cliOverride: nil,
                    // Read at every spawn, never captured as a value: a session
                    // already warm when the writer turns Claude off must not
                    // answer one more run. `nil` preferences means refuse,
                    // which is the safe direction.
                    isEnabled: { [weak preferences] in preferences?.mcpEnabled ?? false })
            },
            onRunAcknowledged: onRunAcknowledged)
    }

    // MARK: - Pinned-reference formatting

    /// One pinned reference as the run's context listing shows it — title,
    /// id, and then either the note itself or the tool that fetches it.
    ///
    /// **A small research note is given whole** (the reader's-own-session spec
    /// §4). A pointer costs the run a tool call and a thinking phase before it
    /// can begin, over material the writer pinned so that it would be read;
    /// past `inlineBodyCap`, or once `inlineBudget` is spent, the line goes
    /// back to being a pointer and says how long the thing is. A LINK is never
    /// advertised for `read_document` at all — that call answers nothing and
    /// the model pays for it once per run.
    ///
    /// **Every line names its own tool, and the section header names none.**
    /// The header used to say "fetch full contents with read_document" for the
    /// whole section, which was already wrong for the palette/photo/scrap
    /// kinds that landed in the same union (Task 2) — a `.photo` pin has no
    /// read tool at all yet (Claude cannot see an owned picture's pixels), and
    /// a `.scrap`'s words are already inside `list_canvas`'s own response. §4
    /// finished the job: a link pin told to use `read_document` buys a wasted
    /// call once per run, so the blanket claim is gone rather than corrected
    /// line by line.
    private static func pinnedListingLine(
        _ pin: PinnedReference, body: PinnedBody?, spent: inout Int
    ) -> String {
        let base = "\(pin.title) (\(pin.id))"
        switch (pin.kind, body) {
        case (.research, .text(let text)):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count <= inlineBodyCap, spent + trimmed.count <= inlineBudget {
                spent += trimmed.count
                // `omittingEmptySubsequences: false` on purpose: a blank line
                // inside a note is a paragraph break, and dropping it would
                // run two beats of the writer's own material together.
                let indented = trimmed.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { "  \($0)" }.joined(separator: "\n")
                return "\(base):\n\(indented)"
            }
            let words = trimmed.split { $0.isWhitespace || $0.isNewline }.count
            return "\(base) — \(RoundNarrative.thousands(words)) words, fetch with read_document"
        case (.research, .link(let url)):
            // An empty URL is a research item that never got one. The trailing
            // colon would promise an address and then show none, which reads
            // as a truncation rather than a fact about the item.
            guard !url.isEmpty else { return "\(base) — web link, not readable" }
            return "\(base) — web link, not readable: \(url)"
        case (.research, .keptOriginal):
            return "\(base) — the original of an imported file, kept as it was; title only"
        case (.research, .unreadable):
            return "\(base) — title only"
        case (.research, .longNote):
            // No word count: nothing was read, and a number invented here
            // would be the one thing this line cannot honestly carry.
            return "\(base) — long note, fetch with read_document"
        case (.research, nil): return "\(base) — read_document"
        case (.palette, _): return "\(base) — read_palette_card"
        case (.scrap, _): return "\(base) — list_canvas"
        case (.photo, _): return "\(base) — no read tool yet, title only"
        }
    }

    /// What a pin's full text is, for the listing (spec 2026-09-09 §4).
    enum PinnedBody: Equatable {
        case text(String)
        case link(url: String)
        /// An image, PDF or audio asset — nothing a briefing can carry.
        case unreadable
        /// The file an import was made from. The piece made from it is the text;
        /// the old one would brief a check on words the writer has left behind.
        case keptOriginal
        /// A note whose FILE is over `inlineReadCeilingBytes` — refused on its
        /// size alone, without being read. Distinct from a `.text` that turns
        /// out to be over `inlineBodyCap`, which was read and so can say how
        /// many words it holds.
        case longNote
    }

    /// A note under this many characters travels in the briefing whole.
    ///
    /// Four thousand is roughly a thousand words: long enough that a scene
    /// sketch, a character note or a page of dialogue fragments — the shapes a
    /// writer actually pins to a chapter — arrive intact, short enough that
    /// one sprawling file cannot be the whole briefing.
    static let inlineBodyCap = 4_000
    /// A file larger than this is never read to find out it is too long.
    ///
    /// About sixteen times the cap (16.4×), in BYTES against a cap in
    /// CHARACTERS, so no note that would have been inlined can be refused
    /// here: UTF-8 spends at most four bytes on a scalar, and this leaves
    /// four times that headroom again. What it stops is the other end — a
    /// pinned multi-megabyte file read whole on the main actor at every ⌘R,
    /// only to be rejected by the cap one line later.
    static let inlineReadCeilingBytes = 65_536
    /// A briefing inlines at most this many characters of notes, in shelf
    /// order.
    ///
    /// The per-note cap bounds one pin; this bounds the shelf. Spent from the
    /// top down so a writer's own arrangement decides what travels: everything
    /// past it keeps the pointer line it had before, so nothing is hidden,
    /// only deferred to a tool call.
    static let inlineBudget = 40_000

    /// The body behind a `.research` pin, read off the manifest and the
    /// project root the way `read_document` reads it. `nil` for every other
    /// pin kind and for an item the manifest no longer holds.
    ///
    /// A research NOTE is not manuscript — tripwire 20's rule is about reading
    /// derived manuscript `.md` as truth, and a note under `research/` has no
    /// op log behind it to be truth instead. Hence the sanctioned annotation
    /// on the read.
    @MainActor
    static func pinnedBody(
        for pin: PinnedReference, store: ProjectStore, projectRoot: URL
    ) -> PinnedBody? {
        guard case .research(let itemId) = pin.kind,
              let item = TreeWalk.find(id: itemId, in: store.manifest.research),
              item.type == .asset
        else { return nil }
        if item.isKeptOriginal { return .keptOriginal }
        switch item.kind {
        case .document:
            // Manifest-supplied path — a corrupted or hostile manifest must
            // not be able to read a file outside the project root, exactly as
            // `read_document`'s own research arm resolves it (A5).
            guard let path = item.path,
                  let abs = try? SafeRelativePath.resolve(path, under: projectRoot)
            else { return nil }
            // **Stat before read.** The cap below would refuse a huge note
            // anyway, but only after it had been read whole, synchronously,
            // on this actor. A file that cannot possibly inline is answered
            // for out of its size alone. A stat that FAILS falls through to
            // the read, which is the honest direction: the file may still be
            // small, and the read has its own `try?`.
            if let size = (try? abs.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
               size > inlineReadCeilingBytes {
                return .longNote
            }
            // A file of another format has its words, never its codes.
            if !item.isTheWritersText {
                guard let data = try? Data(contentsOf: abs), // adr-0018-ok: a research file for the briefing, not manuscript
                      let words = try? ImportReaders.words(of: abs.lastPathComponent, data) else { return .unreadable }
                return .text(words.text)
            }
            guard let text = try? String(contentsOf: abs, encoding: .utf8) // adr-0018-ok: research-note body for the briefing, not manuscript
            else { return nil }
            return .text(text)
        case .link:
            return .link(url: item.url ?? "")
        case .image, .pdf, .audio, .table:
            return .unreadable
        case .none:
            return nil
        }
    }

    /// The shelf's own grouping, carried into the briefing: one
    /// `pinnedListingLine` per pin, with a `## <title>` line ahead of each
    /// TITLED section — an untitled section (the research run at the top of
    /// the shelf) gets no header. `internal` rather than `private` so it is unit
    /// testable with no project on disk (`CompilerPromptTests`); the closure
    /// above is its only production caller.
    ///
    /// `CompilerPrompt.listingSections` bullets every line it is given
    /// unchanged, so a `##` header rides into the prompt as a bulleted line
    /// too (`- ## Act II fog`) rather than real Markdown structure — accepted
    /// per the references-shelf design's §2 Readers, which asks only that a
    /// run be briefed on the same grouping the writer sees, not that the
    /// prompt itself be pretty.
    ///
    /// **Capped at `pinnedListingCap` pin lines** (whole-branch review I3,
    /// 2026-08-26). The shelf's §2.1 widening means a short story or a
    /// screenplay pins EVERY research asset in the project, on every piece, so
    /// the briefing's length stopped being a property of what the writer chose
    /// and became a property of how much research their project holds — and
    /// this listing ships on every ⌘R, with a running cost. The cap is on pins
    /// and not on lines: a `## <region>` header is what says where the pins
    /// below it came from, and dropping headers to make room would save four
    /// tokens and cost the grouping this milestone exists to carry.
    ///
    /// The trailer is not decoration either — a silently short list reads to
    /// the model as *"this is all of it"*, and a run that concludes a fact is
    /// unsupported because its source was truncated away is the failure this
    /// line exists to prevent. It names the surface that holds the rest, which
    /// is the one place the writer can act on it.
    static func pinnedListingLines(
        _ shelf: PinnedShelf,
        body: (PinnedReference) -> PinnedBody? = { _ in nil }
    ) -> [String] {
        var out: [String] = []
        var emitted = 0
        // Spent across the whole shelf rather than per section, because the
        // budget is the briefing's and the sections are the writer's grouping.
        var spent = 0
        for section in shelf.sections where emitted < pinnedListingCap {
            let taken = section.references.prefix(pinnedListingCap - emitted)
            guard !taken.isEmpty else { continue }
            // The header only when something lands under it — a heading over
            // nothing is the same defect `PinnedShelf`'s own assembly drops.
            if let title = section.title { out.append("## \(title)") }
            for pin in taken {
                // **Spent means spent — don't read what cannot be inlined**
                // (whole-branch review, minor 4). `body` goes to disk, and a
                // shelf of forty notes read all forty on the main actor at
                // every ⌘R just to word-count the ones the budget had already
                // refused. Past the budget a `.research` pin gets the bare
                // fetch line, which is the line a pin with no body has always
                // got; the word count is a courtesy, not one worth a file read
                // apiece. Only `.research` reads a body at all — the other
                // kinds ignore it — so the guard is theirs alone. Exact and
                // not conservative: a pin the REMAINING budget cannot fit is
                // still read once, because a shorter note behind it may fit,
                // and refusing on "less than a note's cap remains" would cost
                // the writer material that would have travelled.
                if case .research = pin.kind, spent >= inlineBudget {
                    out.append(pinnedListingLine(pin, body: nil, spent: &spent))
                } else {
                    out.append(pinnedListingLine(pin, body: body(pin), spent: &spent))
                }
            }
            emitted += taken.count
        }
        let total = shelf.references.count
        if total > emitted {
            out.append("…and \(total - emitted) more pinned — see References")
        }
        return out
    }

    /// How many pinned references a run is briefed on before the listing says
    /// how many more there are.
    ///
    /// **Pins, not lines** — `## <region>` headers do not count against it. Forty
    /// is chosen the way `scrapTitleCharacterLimit` was: enough that a writer's
    /// own arrangement (a chapter's linked notes plus a few bound regions) is
    /// never truncated, small enough that a screenplay whose research tree runs
    /// to hundreds of assets does not ship all of them on every ⌘R.
    static let pinnedListingCap = 40

    // The session's bridge config — the binary and the directory — lives on
    // `ClaudeCLISession` itself now that the translator spawns sessions too
    // (`ClaudeCLISession.bridgeBinary` / `.sessionConfigDirectory`).
}

extension CompilerOrchestrator.Environment {

    /// **The compiler's mint, whatever the doc source** (#155 E1): the open
    /// piece's live `Document` (`mintAnnotations`) or the closed piece loaded
    /// for the landing (`landOnClosedPiece`). One body, so the dedupe backstop
    /// runs on both exactly alike.
    ///
    /// `stillCurrent` is asked before each note (#152/#155 whole-branch M1),
    /// and a `false` mints nothing further. The loop never yields the main
    /// actor between notes (`addAnnotation`'s one `await` is the op-log
    /// append, which never suspends: `OpLogAppendNeverSuspendsTests`; the
    /// whole loop: `CompilerClosedPieceTests.test_theOpenPiecesMintRunsInOneMainActorTurn`),
    /// so no close or quit begins mid-mint (#155 E1b). The open piece's
    /// default is therefore safe; the closed piece's `current` is defence.
    @MainActor
    static func mintCompilerNotes(
        _ notes: [CompilerNote], _ context: CompilerMintContext, into document: Document,
        stillCurrent: @MainActor () -> Bool = { true }
    ) async -> CompilerOrchestrator.MintOutcome {
        // **The dedupe backstop, and it is THE guard on the fresh-eyes
        // path.** A warm round is briefed on what the last one raised
        // and can be asked to leave it alone; ⌘⇧R is briefed on
        // nothing by design, so it re-raises everything it still finds
        // true — and without this, every cold reread would mint the
        // writer a second copy of every question they have not yet
        // answered.
        //
        // Only OPEN notes block. A resolved one is a finding the
        // writer dealt with, and prose that still reads the same way
        // afterwards is news again rather than an echo.
        //
        // **A map from fingerprint to the LANES holding it rather than
        // a bare set of fingerprints** (#42 F-H). The dedupe's answer
        // is the same either way — a finding already open is refused
        // whichever pass raised it, because one finding is one note and
        // the lane it was raised in does not make it two. What the
        // lanes buy is being able to SAY so: a match in this round's
        // own lane is the since-line's *persisting* case and needs
        // nothing from here, while a match in another pass's lane falls
        // outside all three of that line's lane-local counts and used
        // to leave the round reporting three zeroes. Recorded here
        // because this is the one place the comparison is already made;
        // a second scan could disagree with the mint about what it
        // refused.
        //
        // **A SET of lanes, because one fingerprint can be held by two
        // OPEN notes at once** (review fix, #42). Only open notes
        // block, so: Structural mints a note, the writer rejects it,
        // a Line round re-raises the finding and — nothing being open
        // — mints a second note under the same fingerprint, and the
        // writer then clicks Reopen on the first. `reopenAnnotation`
        // has no fingerprint-collision guard and should not grow one:
        // reopening is the writer taking a note back, not a claim about
        // any other note. A single-valued map would keep whichever of
        // the two it walked last, and a later Structural round reading
        // "line" back would report its own lane's persisting note as
        // "was already open in another lane" — counted twice, once on each
        // side of the line.
        //
        // **Own-lane presence wins**: a finding is cross-lane only when
        // NO note holding it is in this round's lane. The writer can
        // see the one in the lane they are working, and the line
        // already counts it.
        //
        // `Set<String?>` rather than `Set<String>`: a passless note's
        // lane is `nil` and the passless lane is a lane, so absence
        // must stay distinguishable from "held, by a passless note" —
        // which `lanes.contains(context.passId)` gets right for a
        // passless run without a special case.
        //
        // **And the ids of the notes holding each one** (#53), so the
        // run can record WHICH notes it matched elsewhere and the
        // since-line can ask the queue, live, whether they are still
        // open and in which pass.
        var taken: [String: Set<String?>] = [:]
        var holders: [String: [String]] = [:]
        for annotation in document.annotations(
            filter: AnnotationFilter(statuses: [.open])
        ) where annotation.isCompilerAuthored {
            guard let fingerprint = annotation.compilerFingerprint else { continue }
            taken[fingerprint, default: []].insert(annotation.reviewPassId)
            holders[fingerprint, default: []].append(annotation.id)
        }
        var minted = 0
        // By fingerprint, not by occurrence and not by matched note: a
        // model that raises one finding twice in a turn is raising one
        // finding (already the rule the mint applies one branch down),
        // and a finding two open notes happen to share is still ONE
        // finding the writer is holding elsewhere — the count is of
        // findings, which is what the sentence it feeds says.
        var elsewhere = Set<String>()
        for note in notes {
            guard stillCurrent() else { break }
            if let fingerprint = note.fingerprint, let lanes = taken[fingerprint] {
                if !lanes.contains(context.passId) { elsewhere.insert(fingerprint) }
                continue
            }
            do {
                _ = try await document.addAnnotation(
                    kind: note.kind,
                    paragraphId: note.paragraphId,
                    body: note.body,
                    // **The exact label is the row's byline**
                    // (`AnnotationAuthorPresentation.label`), which
                    // is the feature: a Copyedit round's notes gather
                    // under "Gould" and the writer can read one
                    // editor at a time. `.claude` keeps `isClaude`
                    // true, so every existing Claude affordance still
                    // applies to them.
                    author: AnnotationAuthor(
                        sourceKind: .claude, displayName: context.editorName),
                    reviewPassId: context.passId,
                    compilerRunId: context.runId,
                    compilerRound: context.round,
                    // Absent rather than `false` on a warm round, on
                    // `CompilerRun.freshEyes`'s own rule: every reader
                    // asks `== true`, so an ordinary run's op stays
                    // byte-for-byte what it was.
                    compilerFreshEyes: context.freshEyes ? true : nil,
                    compilerFingerprint: note.fingerprint,
                    // The habit the question came out of, when it came
                    // out of one — nil for every other finding, and for
                    // every letter question raised out of nothing in
                    // the ledger.
                    compilerLessonHeading: note.lessonHeading,
                    // One round is ONE event to every surface counting
                    // this project's notes, and each of them walks the
                    // whole project to answer it. Paid back once below.
                    announcing: false)
                minted += 1
                // A model that raises the same finding twice in one
                // turn mints it once. The ingest dedupes refs, not
                // findings, and the writer would have no way to tell
                // the copies apart.
                if let fingerprint = note.fingerprint {
                    // Inserted rather than replacing, and stamped with
                    // THIS round's lane, because that is what the note
                    // it just wrote carries: a second copy in the same
                    // turn is the same-lane case, not a cross-lane one
                    // — and a fingerprint already held elsewhere keeps
                    // that lane too, since both notes are now open.
                    taken[fingerprint, default: []].insert(context.passId)
                }
            } catch {
                // **The mint never fails the run.** The commonest
                // cause is the writer deleting the paragraph between
                // the parse and this append, which
                // `addAnnotation` refuses outright — one note lost, the
                // rest written, and a check that still says it
                // finished.
                compilerLog.error(
                    "a compiler note could not be minted on doc \(context.docId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        // Owed exactly once, and only if something really landed —
        // `sweepOrphanedAnnotations`' rule, for its reason.
        if minted > 0 { document.announceAnnotationsChanged() }
        // Every holder of a finding counted elsewhere is in another
        // lane by construction (own-lane presence kept it out of
        // `elsewhere`). Sorted so the record is stable run to run.
        return CompilerOrchestrator.MintOutcome(
            minted: minted, openInOtherLanes: elsewhere.count,
            openInOtherLanesNoteIds: elsewhere.sorted()
                .flatMap { holders[$0] ?? [] })
    }
}
