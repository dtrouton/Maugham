import Foundation
import MaughamCore

/// Statement store seam (M1A). A statement — the writer's intent, or the book's
/// visual language — is found by **scope, in the manifest**, and its content is
/// an ordinary `Document` living in the open at the project root.
///
/// This is the seam that replaces `ProjectStore+CraftIntent.swift`, and the
/// replacement is what kills that seam's defect rather than fixing it: craft
/// intent was located by the piece's research PATH PREFIX
/// (`ResearchScope.pieceResearchPrefix`, `guard piece.pieceKind == .loose`), so
/// a novel chapter's intent was created into shared `research/` where the lookup
/// never looked, and the next create minted a second copy of the writer's prose.
/// There is no prefix here, so there is nothing to be nil.
extension ProjectStore {

    // MARK: - The one live Document per statement

    /// Record that a pane has this statement's `Document` open.
    ///
    /// Called by `StatementEditorHost` the moment it binds one. Everything else
    /// that writes into a statement asks `openStatementDocument(id:)` FIRST and
    /// only loads its own when the answer is nil — see that property's storage
    /// on `ProjectStore` for what two live `Document`s on one path cost.
    func noteStatementDocumentOpened(_ document: Document, id: String,
                                     undoManager: UndoManager? = nil) {
        openStatementDocuments[id] = OpenStatementDocument(document, undoManager: undoManager)
    }

    // MARK: - A statement's undo (shell plan 3 Task 5 fix 4)

    /// **The manager ⌘Z runs for statement `id` from its editor**: the
    /// private manager of the host that holds it open (registered with the
    /// `Document`), or nil when no editor holds it.
    func statementUndoManager(forId id: String) -> UndoManager? {
        guard openStatementDocument(id: id) != nil else { return nil }
        return openStatementDocuments[id]?.undoManager
    }

    /// The live arm's write. `undo` is THIS write's own and is read nowhere
    /// else: when the verb registered on the holding editor's own manager —
    /// the editor whose buffer this write replaces — the write goes in the
    /// accept order (ADR 0023 D1/D2): the forward verb drops that editor's
    /// TYPING (the range-based entries; earlier verbs' inverses are
    /// range-free and stay, so ⌘Z ⌘Z undoes two verbs), and the apply is
    /// flagged undo-coherent so the editor keeps the stack across its buffer
    /// replace. Every other write is plain — the verb is on the window's
    /// manager, or on another editor's — and the holding editor drops its
    /// whole stack on the replace (D1); a flag an earlier write left
    /// unconsumed is withdrawn, since the buffer it vouched for is not the
    /// one the editor will now be given.
    private func mutateLive(_ live: Document, id: String, undo: StatementWriteUndo,
                            _ mutate: (Document) throws -> Void) throws {
        let before = live.displayText
        try mutate(live)
        guard live.displayText != before else { return }
        guard let manager = undo.registeredOn, manager === statementUndoManager(forId: id) else {
            live._undoCoherentApplyPending = false
            return
        }
        if undo.clearsTyping, !manager.isUndoing, !manager.isRedoing {
            // By target where the manager can name its typing; else everything.
            if let typing = manager as? EditorTypingUndoManager { typing.removeTypingActions() }
            else { manager.removeAllActions() }
        }
        live._undoCoherentApplyPending = true
    }

    /// Drop a pane's registration. Hygiene rather than correctness — the entry
    /// is weak and the read below refuses a closed `Document` — but a registry
    /// that is only ever added to is one nobody can reason about.
    func forgetStatementDocument(id: String) {
        openStatementDocuments[id] = nil
        // The live key loses this pane's text, so readers fall to the derived
        // cache; a pane's own close bumps again once its burst is on disk.
        noteStatementTextChanged()
        wakeStatementReleaseWaiters(id)
    }

    // MARK: - Letting go of one, under the gate

    /// **The one way a host lets go of its statement `Document`** (shell
    /// plan 3 Task 4 fix, I1): take the open gate, withdraw the registration,
    /// close (which flushes the typing burst), and only then release the gate
    /// — whose release says the text changed.
    ///
    /// **Why the gate, and why the registration stays until it is held.** A
    /// close is a suspension (the burst's write), and it used to run detached
    /// and outside the gate with the registration already withdrawn, so a
    /// second host's load found nothing in its way and opened a second
    /// `Document` on the path while the first was still flushing: a pending
    /// mirror folded twice, a stale paragraph written over the flushed one, a
    /// forked chain. Now every opener (`StatementEditorHost.load`, the
    /// transient writers) queues on the gate until this close has returned,
    /// and until the gate is taken the registry still names the live
    /// `Document`, so a load arriving first waits for its release
    /// (`waitForStatementRelease`) rather than loading beside it.
    ///
    /// `document == nil` only withdraws. A registration that is no longer
    /// this `Document` is not this caller's to withdraw.
    ///
    /// **The gate is always released**: `Document.close()` does not throw, so
    /// every return reaches the unlock. A close that never returned would hold
    /// the gate, and every opener of this statement would queue behind it —
    /// deliberately: a close that has not finished flushing is exactly when a
    /// second `Document` must not open. No timer guesses at "too long"; a
    /// hung close is a defect in the close, not something to route around.
    ///
    /// **A close ⌘Q overtakes rotates no segment** (final review M1): the
    /// close asks `isQuitting` when it reaches its seal, not when it was
    /// asked, and the quit's close phase joins it (`closingStatementDocuments`).
    func closeStatementDocument(_ document: Document?, id: String) async {
        await lockStatementOpen(id)
        if document == nil || openStatementDocuments[id]?.document === document {
            forgetStatementDocument(id: id)
        }
        onStatementGateEvent?(.closing(id))
        if let document {
            closingStatementDocuments[ObjectIdentifier(document)] = document
            await document.close(rotatingSegments: { [isQuitting] in !isQuitting() })
            closingStatementDocuments[ObjectIdentifier(document)] = nil
        }
        onStatementGateEvent?(.closed(id))
        unlockStatementOpen(id)
    }

    /// `closeStatementDocument` from a view's teardown (`.onDisappear`,
    /// `willTerminate`), which cannot await: one detached `Task`, every step
    /// inside it under the gate.
    ///
    /// At quit and at a session's close nothing depends on it: the quit's
    /// phases (`flushStatementsForQuit`, `closeStatementsForQuit`, #167 T4)
    /// or `ProjectSession.close()` (#171 F3) close every statement and join
    /// this one's close, so it only withdraws the registration.
    func releaseStatementDocument(_ document: Document?, id: String?) {
        guard let id else {
            if let document { Task { await document.close() } }
            return
        }
        Task { @MainActor in await closeStatementDocument(document, id: id) }
    }

    // MARK: - ⌘Q (#167 T4)

    /// **App quit's first phase for the statements**: every statement
    /// `Document` a pane holds open writes its burst and pending mirror, and
    /// nothing seals. A statement is in no `DocumentStore` registry, so the
    /// store's own quit phases never reach it; `ProjectSession.flushForQuit`
    /// runs this before the store's (final review M2).
    func flushStatementsForQuit() async {
        for document in liveStatementDocuments {
            await document.flushForQuit()
        }
    }

    /// **App quit's second phase for the statements**: every statement
    /// closes without segment rotation (D3, #152 Q4).
    func closeStatementsForQuit() async {
        await closeEveryStatement(rotatingSegments: { false })
    }

    /// **Every statement `Document` this store holds when it is called,
    /// closed**: each `openStatementDocuments` entry, and each close a pane
    /// began (`closingStatementDocuments`), which is JOINED — `Document.close`
    /// is single-flight, so a second caller awaits the running close and
    /// never runs one of its own. Both sets are taken before the first
    /// suspension: a pane's release moves a Brief from one to the other with
    /// none between, so no Brief held then is missed. Not reached (review
    /// M1): a pane's load still in flight, which registers afterwards, and a
    /// one-off write's transient `Document` (`withStatementDocument`), in
    /// neither set, which that function closes itself before it returns —
    /// its words reach the log in the same main-actor turn as the write.
    /// Not under the open gate: a load holding it would hold the close, and
    /// the pane's own late release finds the close done and withdraws the
    /// registration, which stays.
    /// The quit's close phase and `ProjectSession.close()` both end here
    /// (#171 F3), so a closing session's Briefs are part of the quit.
    func closeEveryStatement(rotatingSegments: @escaping @MainActor () -> Bool) async {
        let registered = openStatementDocuments.keys.sorted()
            .compactMap { openStatementDocuments[$0]?.document }
        for document in registered + Array(closingStatementDocuments.values) {
            await document.close(rotatingSegments: rotatingSegments)
        }
    }

    /// Whether a live `Document` other than `own` is registered for `id` —
    /// another host holds the statement (open, or still closing: the
    /// registration is withdrawn only under the gate, before its close).
    func statementIsHeld(_ id: String, byAnotherThan own: Document?) -> Bool {
        guard let live = openStatementDocument(id: id) else { return false }
        return live !== own
    }

    /// Wait until another host lets go of `id` (its forget, or a release of
    /// the gate with nothing registered), or until this task is cancelled. Returns at once when
    /// nothing else holds it. The caller re-asks `statementIsHeld` after.
    func waitForStatementRelease(_ id: String, notHeldBy own: Document?) async {
        guard statementIsHeld(id, byAnotherThan: own) else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(); return }
                statementReleaseWaiters[id, default: []].append(continuation)
            }
        } onCancel: {
            Task { @MainActor in self.wakeStatementReleaseWaiters(id) }
        }
    }

    func wakeStatementReleaseWaiters(_ id: String) {
        let waiters = statementReleaseWaiters.removeValue(forKey: id) ?? []
        for waiter in waiters { waiter.resume() }
    }

    /// Say that a statement's text may have changed where no observer could see
    /// it. Bumps `statementTextRevision`. Call it AFTER the text is on disk: a
    /// reader keyed on the bump reads the derived cache at once. **Its callers
    /// are a census** (`BriefLineTests.statementTextBumpSites`), one per way a
    /// statement's text changes out of sight: the open gate's release (every
    /// opener — writes, adoption, rollback, promotion, a pane binding), the
    /// live-document write arm, a pane forgetting or closing its `Document`, an
    /// op log arriving or appended on disk (sync, merge), and a trust change
    /// (the same log derives to different words). Typing, undo and redo in an
    /// open pane are seen through its `displayText` (`BriefLine.RefreshKey`);
    /// a statement added or removed changes the manifest.
    func noteStatementTextChanged() {
        statementTextRevision &+= 1
    }

    /// The live `Document` for a statement, or nil.
    ///
    /// **Nil for a CLOSED one, and that is the load-bearing half.** A pane that
    /// has gone away closes its `Document` and may still hold the reference
    /// (`.onDisappear` closes but does not release), so a registry that answered
    /// with a husk would send an append into `setFullText`'s closed-doc no-op.
    /// Nil sends the caller down its own transient-load path, which is correct
    /// because there is no longer a second live `Document` to collide with.
    func openStatementDocument(id: String) -> Document? {
        guard let document = openStatementDocuments[id]?.document else {
            openStatementDocuments[id] = nil
            return nil
        }
        guard !document.isClosed else { return nil }
        return document
    }

    /// **Every statement `Document` a pane holds open** (not closed) — what
    /// the posture door re-stamps beside the manuscript registry on every trust
    /// change (P3c whole-branch fix wave, I1). Through `openStatementDocument(id:)`,
    /// so a closed husk is never among them.
    var liveStatementDocuments: [Document] {
        openStatementDocuments.keys.sorted().compactMap { openStatementDocument(id: $0) }
    }

    /// What a statement currently SAYS, **derived rather than read off the
    /// `.md`** (tripwire 20). A statement is a `Document` with an op log, so the
    /// file beside it is derived output and lags whenever an op lands out of
    /// band — a peer syncing `.maugham/ops/` before the render leaves exactly
    /// those bytes.
    ///
    /// ADR 0018's two branches, with the open one reached by a seam of its own:
    /// a statement is deliberately in no `DocumentStore` registry (spec §8 — it
    /// would join `allOpenDocuments()` and pollute the project Tasks
    /// aggregation), so `documentStore.document(forDocId:)` answers nil for one
    /// and the branch `read_document` and `find_references` take is unavailable
    /// here. `openStatementDocument(id:)` — built for promotion's own collision
    /// on this path — is what finds the pane's live `Document`, and it is the
    /// fresher answer by up to one debounce window: a burst the writer is still
    /// typing has not reached `.maugham/ops/` yet, and the derived branch cannot
    /// see it.
    ///
    /// **One spelling, for every statement reader.** `read_craft_intent` and
    /// `read_visual_language` both answer through here; a second copy of this
    /// choice is two readers that can come to different conclusions about which
    /// text is real, which is the drift `CanvasClaudeWrite.readScene` is shared
    /// to prevent on the canvas.
    ///
    /// Display form, not the materialised one: a statement carries no
    /// annotations, so nothing on these surfaces anchors to a `¶id`, and what
    /// the writer sees in the pane is what Claude should read.
    func statementText(of statement: Statement) throws -> String {
        if let live = openStatementDocument(id: statement.id) {
            return live.displayText
        }
        // RULING-54: an unreadable statement log throws — a pane or tool
        // showing the writer's INTENT as empty over a file it could not read
        // is the M1-C-055 shape one surface over.
        return try derivedCache.displayText(forDocId: statement.id, in: url)
    }

    /// `(id, composed title)` for every statement — the resolution-side spelling
    /// of "what a statement is called". `ArtifactIndex.statementTitle` is the ONE
    /// composer (its doc comment says why); this walks `structure` once, as
    /// `ArtifactIndex.over` does, rather than per statement.
    func statementTitlePairs() -> [(id: String, title: String)] {
        let titlesByDocument = Dictionary(
            TreeWalk.collect(in: manifest.structure, where: { _ in true })
                .map { ($0.id, $0.title) },
            uniquingKeysWith: { _, later in later })
        return manifest.statements.map {
            ($0.id, ArtifactIndex.statementTitle($0, documentTitle: { titlesByDocument[$0] }))
        }
    }

    // MARK: - Opening one, which is not the same as holding one

    /// Take exclusive right to OPEN a `Document` on this statement's path, and
    /// wait if somebody else already has it.
    ///
    /// **The registry above is not enough on its own, and the gap is a
    /// suspension rather than a race that can be avoided by ordering.**
    /// `openStatementDocument(id:)` answers for a `Document` that is already
    /// open; `Document.load` is `async` and constructs a fresh instance per call
    /// (there is no instance sharing), so between "the registry says nobody has
    /// this" and "I have registered mine" there is a window in which a second
    /// opener asks the same question and gets the same answer. Both then hold a
    /// live `Document` on one path, each with its own `PendingBuffer`, and the
    /// one that loaded first has content the other never saw — which is the
    /// paragraph-loss `StatementEditorHost.reconcile` calls unreachable for the
    /// case IT controls.
    ///
    /// **Who takes it is a census, not a count** —
    /// `TripwireGrepTests.statementOpenGateTakers`, which names every member and
    /// goes red when the set changes. Read it rather than a sentence here: this
    /// comment said "Both openers take it" for a whole slice, over three openers,
    /// one of which took nothing, while naming `PromotionPerformer` — which is
    /// not an opener at all and reaches the gate through `appendToStatement` —
    /// and omitting `promotePieceToProject`, which takes the gate while opening
    /// nothing because it MOVES the file the gate is over.
    ///
    /// **The lock is only over the OPENING** — the pane releases as soon as it
    /// has registered, so a writer that queues behind it finds the registry
    /// populated and takes the live-`Document` path instead of loading at all.
    /// That is why everyone who waits re-asks once it is inside, each its own
    /// question: the transient arm re-asks the REGISTRY
    /// (`withStatementDocument`),
    /// and the pane re-asks its own text box (`StatementEditorHost.gateArrival`,
    /// which is what keeps its mint and its `reconcile` from binding one
    /// statement twice). Waiting alone is a delay; the re-ask is the fix.
    ///
    /// `defer { unlockStatementOpen(id) }` at every call site. There is no
    /// suspension between the check and the claim below, so two callers arriving
    /// in one main-actor turn cannot both claim it.
    func lockStatementOpen(_ id: String) async {
        while statementOpensInFlight.contains(id) {
            await withCheckedContinuation { continuation in
                statementOpenWaiters[id, default: []].append(continuation)
            }
        }
        statementOpensInFlight.insert(id)
    }

    /// Release the open lock and wake everyone queued behind it. Each waiter
    /// re-checks, so waking them all is correct rather than merely convenient.
    ///
    /// **Every member that opens a statement `Document` releases here**
    /// (`TripwireGrepTests.statementOpenGateTakers`), after its write and its
    /// close — so the release is the one place every such writer says its
    /// text may have changed (`noteStatementTextChanged`).
    func unlockStatementOpen(_ id: String) {
        noteStatementTextChanged()
        statementOpensInFlight.remove(id)
        let waiters = statementOpenWaiters.removeValue(forKey: id) ?? []
        for waiter in waiters { waiter.resume() }
        // A `Document` closed without a forget reads as released too. Only
        // when nothing holds it: two loads waiting on one holder must not wake
        // each other in turn through their own unlocks.
        if openStatementDocument(id: id) == nil { wakeStatementReleaseWaiters(id) }
    }

    /// The statement for a scope, or nil. **Absence is valid**: this mints
    /// nothing, stamps nothing and logs nothing — unlike `craftIntentItem`,
    /// which lazily healed a legacy identity on read, a statement's identity is
    /// its manifest entry and there is nothing to heal.
    public func statement(kind: Statement.Kind, scope: Statement.Scope) -> Statement? {
        StatementLookup.statement(in: manifest.statements, kind: kind, scope: scope)
    }

    /// The intent that **applies to** a document: the document's own if it has
    /// one, else the project's, else none.
    ///
    /// **One spelling, because two readers of "which intent applies here" can
    /// disagree and nothing on screen would say so.** The compiler briefs a run
    /// with this resolution (`CompilerEnvironment+Project`'s `intent` closure)
    /// and the intent strip shows the writer the line it produces
    /// (`IntentStrip.line(store:docId:…)`); a strip reading the chapter's while
    /// the run was briefed on the book's is a lie about what Claude was told.
    /// The scope that resolved rides back on `Statement.scope`, which is what
    /// the compiler's prompt label is derived from.
    ///
    /// **Not `StatementPane.effectiveScope`, and not a rival to it.** That one
    /// answers "which scope is this window's subject *about*" from the binder
    /// selection alone, and never falls back — a chapter with no intent yet
    /// resolves to `.document(id)` there, because the pane's empty editor is
    /// what mints one. This one answers "which intent should be *read*", where
    /// absence is the whole reason the project's exists. A reader wanting the
    /// pane's answer must not use this, and vice versa.
    ///
    /// Absence is valid and mints nothing (M1A's rule).
    func effectiveIntent(forDocId docId: String) -> Statement? {
        statement(kind: .intent, scope: .document(docId))
            ?? statement(kind: .intent, scope: .project)
    }

    /// Find-or-create the statement for a scope. **Idempotent**: called twice
    /// for the same `(kind, scope)` it returns the same statement and creates no
    /// second file.
    ///
    /// Throws — never silently falls back to project scope — when the scope
    /// names something that is not a manuscript document in this project
    /// (`.structureMissing`), and when the `(kind, scope)` pair has no row in
    /// the §2.2 storage table (`.statementHasNoStorage`). The old seam kept the
    /// same discipline (`ProjectStore+CraftIntent.swift`) and it is worth
    /// keeping: a chapter's intent quietly written into the book's file is the
    /// same class of loss as writing it into a second file nobody reads.
    ///
    /// Two more refusals guard the PATH this mints (issue #43, F-F), and both
    /// are here rather than at the callers because a path is the store's own
    /// business:
    ///
    /// - `.languageTagInvalid` for an edition brief whose tag is not a language
    ///   tag **verbatim** — stricter than `translatorRole(for:)`, which tests
    ///   the lowercased tag, because this one is spelling a filename.
    ///   `editions/EN.md` is a brief every lowercase-tagged reader
    ///   (`read_edition_brief`, the translator briefing, the desk) would miss,
    ///   and `editions/../../x.md` is not in the project at all.
    /// - `.statementPathUnsafe` for any kind whose minted path does not resolve
    ///   inside the project. The table's paths are constants and the one
    ///   caller-supplied segment is `Slugifier`-sanitized, so this is the gate
    ///   that catches the kind added later — the containment check the rest of
    ///   the store already runs on untrusted segments (`SafeRelativePath`).
    ///
    /// A refusal costs nothing: both throw before the directory is created and
    /// before the manifest row is appended, so nothing reaches disk.
    ///
    /// **Both run AFTER the find, and that order is deliberate.** A project that
    /// already carries a brief under an odd tag — minted before this gate, or by
    /// a hand-edited manifest — still gets it handed back. The gate is over what
    /// this verb CREATES; refusing to return a statement the manifest already
    /// holds would take the writer's existing words away to protect a file that
    /// is already there.
    @discardableResult
    public func createStatement(
        kind: Statement.Kind, scope: Statement.Scope
    ) async throws -> Statement {
        if let existing = statement(kind: kind, scope: scope) { return existing }

        if case .editionBrief(let language) = kind {
            guard TranslationRecord.isValidLanguageTag(language) else {
                throw ProjectStoreError.languageTagInvalid(language)
            }
        }

        let slug = try documentSlug(for: scope)
        guard let candidate = StatementConvention.newPath(
            kind: kind, scope: scope, documentSlug: slug) else {
            throw ProjectStoreError.statementHasNoStorage(
                kind: kind.rawValue, scope: scope.rawValue)
        }
        let relativePath = vacantStatementPath(basedOn: candidate)

        let fileURL: URL
        do {
            fileURL = try SafeRelativePath.resolveForChange(relativePath, under: url)
        } catch let error as SafeRelativePath.PathError {
            throw ProjectStoreError.statementPathUnsafe(
                relativePath: relativePath,
                reason: error.errorDescription ?? "\(error)")
        }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Empty scaffolding, as every other creator in this store writes it
            // (`addStructureItem`, `addResearchTextNote`): a brand-new file with
            // no second writer for NSFileCoordinator to arbitrate. Content
            // arrives through the op log from here on.
            try Data().write(to: fileURL, options: .withoutOverwriting) // a link already there (even a dangling one) refuses rather than being followed
        } catch {
            throw ProjectStoreError.fileSystemError(error.localizedDescription)
        }

        let created = Statement(
            id: Self.newId(prefix: "stmt"), kind: kind, scope: scope, path: relativePath)
        manifest.statements.append(created)
        manifest.modified = Date()
        try await saveManifest()
        return created
    }

    /// **Whether a picture is already sitting in this statement's well** — the
    /// question `rollbackUnusedStatement` asks so that it never takes a
    /// statement away from a photograph (issue #35).
    ///
    /// The well is `<slug>_assets/` beside the statement's own file, and its
    /// location comes from `ImagePasteHandler.wellURL` — the saver's own
    /// derivation, so the guard cannot go looking somewhere the saver stopped
    /// writing. Asking is a `contentsOfDirectory`, never a read of anything in
    /// it: what a picture *is* is not this verb's business, only that the
    /// writer's disk holds one.
    ///
    /// **Dotfiles do not count.** A `.DS_Store` the Finder dropped in while the
    /// writer merely looked at the folder is not a deposit, and letting it
    /// refuse would make an ordinary empty mint permanently un-rollbackable on
    /// any Mac that has displayed the directory. Skipped by NAME, through
    /// `DotfileScan.isDotfile` and never `.skipsHiddenFiles`, which also honours
    /// the BSD `hidden` flag something outside Maugham may have set on a real
    /// photograph (`TripwireGrepTests.test_noSkipsHiddenFilesInProductionScans`).
    /// Sub-directories do not count either — the saver makes none, so anything
    /// that is not a regular file is not something this ingest put there.
    func statementWellHoldsAnything(_ statement: Statement) -> Bool {
        // A path that leaves the project is a well this verb cannot see into:
        // answered as holding something, so nothing is rolled back over it.
        guard let well = try? ImagePasteHandler.wellURL(forNoteAt: statement.path, in: url)
        else { return true }
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: well, includingPropertiesForKeys: [.isRegularFileKey], options: []
        ) else { return false }
        return entries.contains { entry in
            guard !DotfileScan.isDotfile(entry) else { return false }
            return (try? entry.resourceValues(
                forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
    }

    /// Undo one `createStatement` whose purpose failed before anything reached
    /// it (issue #29: an image save that threw, a superseded mint nothing was
    /// deposited into). `createStatement` commits exactly two things — an empty
    /// file and a manifest row — and this removes exactly those two, **manifest
    /// FIRST**: a row pointing at a missing file is a dangle every reader hits,
    /// while a stray empty file with no row is inert, and `vacantStatementPath`
    /// steers the next mint around it.
    ///
    /// **REFUSES — returning false**, because a refusal is a normal answer on a
    /// failure path and not a second failure for the caller to handle:
    ///
    /// - when a pane has the statement **open**, whatever its text says: a
    ///   `Document` whose file was deleted under it is a writer typing into
    ///   nothing;
    /// - when its op-log **derivation has words**. That question is asked of the
    ///   derivation and never of the `.md` (tripwire 20) — the op log is the
    ///   record of whether any deposit ever landed, and an unreadable log
    ///   (RULING-54 throws) cannot prove emptiness, so it refuses too;
    /// - when the **file has bytes** even though the derivation is empty. Not
    ///   belt-and-braces: a freshly promoted Collection piece carries its
    ///   intent's prose in the `.md` with no `.maugham/` at all
    ///   (`stagePromotedIntent`), so the derive says `""` over a file full of
    ///   paragraphs. A `stat` and never a read — the same non-zero-size question
    ///   `propagateWikiLinkRename` asks for the same state, which is why it is
    ///   not the manuscript-as-truth read ADR 0018 forbids;
    /// - when its **well holds a picture** (issue #35). The drop side writes the
    ///   photograph into `<slug>_assets/` and only *then* takes this gate to
    ///   append its ref, so a mint racing it finds no words, no bytes and a
    ///   known row — every other question here says "roll back" while the
    ///   writer's photograph is already on the disk beside the statement it
    ///   belongs to. An orphaned photograph is worse than an empty statement
    ///   (`ProjectStore+StatementAssets.swift`'s `rollBack`), so the well is
    ///   asked too;
    /// - when the manifest **no longer knows** it. Identity is the manifest `id`
    ///   (tripwire 22), so a stale handle naming a path a *later* statement now
    ///   lives at removes nothing.
    ///
    /// **The well is asked TWICE, and neither asking is the other's spare.**
    /// The FIRST is what closes the in-process race this guard exists for: from
    /// it to `removeItem` nothing suspends today — `saveManifest`'s `await`
    /// reaches a `writeManifest` with no inner `await` of its own, so no other
    /// main-actor work can interleave — which means the first check is the one
    /// that actually stops the drop side's picture being orphaned. The SECOND
    /// stands guard over what that argument rests on: `await` is a suspension
    /// point by contract, so a `writeManifest` that one day does suspend
    /// re-opens the window silently, and the well is a directory in the open
    /// that another PROCESS can write into while the save runs — the
    /// `NSFileCoordinator` shape
    /// `test_rollbackRefusesAPictureThatLandedDuringItsOwnSave` forces. So the
    /// question is asked again with nothing left between it and `removeItem`.
    /// A picture that landed in that window puts the row back, restores the
    /// stamp, saves again, and refuses. **If that second save also fails the
    /// refusal still stands, and it says so at error level**: disk has already
    /// lost the row and cannot be given it back, so memory and disk disagree
    /// until the next save settles it — which is a worse state than an empty
    /// statement but a better one than a photograph whose statement was deleted,
    /// and the only one in this verb that no return value can describe.
    ///
    /// The removal is a direct `removeItem` rather than the typed mover
    /// (tripwire 14) because it is the exact inverse of `createStatement`'s own
    /// direct `Data().write(to:)`, and the mover's discipline is
    /// close-before-surgery for a path with a live autosave on it — which the
    /// open refusal above has already established there is not.
    ///
    /// **The caller must NOT already hold `lockStatementOpen` for this id — the
    /// gate is not reentrant.** This takes it unconditionally at entry, and
    /// `lockStatementOpen` parks a caller that finds the id in flight on a
    /// continuation resumed only by `unlockStatementOpen`, so a re-entrant call
    /// waits on a lock it is itself holding: a **hang**, with no error and
    /// nothing red to explain it. The rollback callers are failure paths inside
    /// `createStatement`'s own callers, which hold nothing — but a future one
    /// reaching for this from inside `withStatementDocument`'s gate, or from a
    /// pane that has taken it to load, is the shape to refuse at review.
    @discardableResult
    public func rollbackUnusedStatement(_ statement: Statement) async -> Bool {
        beginStructuralVerb(); defer { endStructuralVerb() }
        // Under the open gate, so a pane cannot bind this statement between the
        // check below and the file going away.
        await lockStatementOpen(statement.id)
        defer { unlockStatementOpen(statement.id) }
        guard openStatementDocument(id: statement.id) == nil else { return false }

        guard let derived = try? statementText(of: statement),
              derived.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }

        // Kept for `removeItem` below; the size question is the shared helper's.
        // A synced path that leaves the project is refused here, before the
        // row goes: nothing outside is deleted (tripwire 58).
        let fileURL: URL
        do { fileURL = try resolvedProjectPathToChange(statement.path) } catch {
            projectStoreLog.error(
                "Statement rollback refused: \(error.localizedDescription, privacy: .public)")
            return false
        }
        // `propagateWikiLinkRename`'s own `stat`, inverted: the same question
        // about the same path, so the two cannot come to different conclusions
        // about whether this file holds anything (RULING-8).
        guard !statementFileHasBytes(statement) else { return false }

        guard !statementWellHoldsAnything(statement) else { return false }

        guard let row = manifest.statements.firstIndex(where: { $0.id == statement.id })
        else { return false }
        let previouslyModified = manifest.modified
        manifest.statements.remove(at: row)
        manifest.modified = Date()
        do {
            try await saveManifest()
        } catch {
            // The row could not be dropped, so put it back — including the
            // stamp, since nothing was modified — and refuse. Deleting the file
            // under a live row is the dangle this order exists to avoid.
            reinstate(statement, at: row, stampedAt: previouslyModified)
            return false
        }

        // Asked again, with nothing between here and the removal: see the
        // doc-comment's "asked TWICE". A picture that arrived during the save
        // must keep its statement, so the row goes back on disk as well as in
        // memory.
        guard !statementWellHoldsAnything(statement) else {
            reinstate(statement, at: row, stampedAt: previouslyModified)
            do {
                try await saveManifest()
            } catch {
                // **The double failure, said out loud.** The first save
                // succeeded, so disk has already lost the row; this one failed,
                // so it cannot be put back. We still refuse — a photograph
                // outlives a manifest row, and the writer's file and well are
                // untouched — but memory and disk now disagree, and the next
                // save of anything else will quietly settle it whichever way
                // that save happens to go. Nothing else in this verb can tell
                // the writer, so the log does.
                //
                // Composed as a plain `String` first: `OSLogMessage` is a
                // string LITERAL type and cannot be built up with `+`.
                let complaint = "Statement rollback refused after its row was "
                    + "already dropped from disk: \(statement.id) in \(url.path). "
                    + "The manifest on disk is MISSING a row that memory still "
                    + "holds; the statement's file and its pictures well are both "
                    + "intact. Re-save failed: \(error.localizedDescription)"
                projectStoreLog.error("\(complaint, privacy: .public)")
            }
            return false
        }

        try? FileManager.default.removeItem(at: fileURL) // raw-delete: an empty, unopened statement (see doc-comment)
        return true
    }

    /// Put a row the rollback lifted back where it came from, stamp and all.
    ///
    /// **`min` because `row` was read before a suspension.** Both callers
    /// captured the index, then awaited `saveManifest`; a concurrent removal in
    /// that window leaves `row` past the end, and `insert(at:)` traps rather
    /// than refusing. Clamping puts the row back at the nearest honest place
    /// instead of crashing the app on a failure path.
    ///
    /// **The stamp goes back with it**, because a refusal modified nothing —
    /// the same restore `commitProductionRoles` performs, pinned there by
    /// `ProductionRoleStoreTests.test_aFailedSaveLeavesNoPhantomTranslatorBehind`
    /// and here by `test_aFailedSaveDuringRollbackPutsTheRowAndTheStampBack`.
    /// Two verbs undoing the same shape must not disagree about it (RULING-8).
    private func reinstate(_ statement: Statement, at row: Int, stampedAt stamp: Date) {
        manifest.statements.insert(statement, at: min(row, manifest.statements.count))
        manifest.modified = stamp
    }

    // MARK: - Writing into one

    /// Run `mutate` against a statement's `Document` — the one somebody already
    /// has open when there is one, else one opened and closed for the purpose.
    /// **The ONE statement open-and-mutate dance**, so that a second writer of
    /// statements cannot ship a subtly different copy of it.
    ///
    /// **The live `Document` FIRST, and never a second one on the same path.**
    /// A statement's `Document` is deliberately in no `DocumentStore` registry
    /// (spec §8, `StatementEditorHost`), so `document(forDocId:)` cannot find an
    /// open statement — and the Intent pane is offered with the canvas open in
    /// the centre, so the writer really can have this statement open in
    /// the right column while promoting a card in the centre, or rename a
    /// chapter in the binder beside it. Two `Document`s on one path each hold
    /// their own paragraph state and their own `PendingBuffer`; whichever writes
    /// last decides the sequence, so the paragraph this call just wrote is
    /// written back out of the statement by the pane's next burst.
    /// `ProjectStore.openStatementDocument(id:)` is the seam both sides go
    /// through, and the lookup-plus-mutate below does not suspend, so the pane
    /// cannot close its `Document` between them.
    ///
    /// **The open pane redraws off the shared `Document` with no push from
    /// here, and that is measured rather than assumed** (2026-08-01). It is not
    /// obvious: `StatementEditorHost.body` deliberately reads no text, so the
    /// expectation was that nothing would invalidate it — the first cut of this
    /// added an out-of-band-change event for the pane to service. Instrumented,
    /// SwiftUI's observation reaches the binding's own `get` inside
    /// `EditorSurface.updateNSView`, so writing `displayText` re-renders the host
    /// and the buffer swaps through the one sanctioned `applyExternalText` site.
    /// The event was deleted as machinery nothing needed;
    /// `test_promotingWhileTheIntentPaneIsOpenDoesNotOpenASecondDocument` is what
    /// holds the OUTCOME — the writer's next keystroke does not write the
    /// promotion back out — so if that ever stops being true it goes red rather
    /// than the loss being silent.
    ///
    /// `session` is the caller's, so the ops carry who wrote them, and
    /// `Document.load` stays the only construction path (hard invariant;
    /// `BootstrapWiringTests`).
    /// **"The end" means the end of the ESSAY, not the end of the file**
    /// (declared-world Task 6). Once the intent statement has a `## Rulings`
    /// section, appending to the whole text puts the arriving paragraph *below*
    /// the list — where `RulingsSection.parse` does not read it and the Intent
    /// pane's essay editor therefore cannot show it. The words are safe on disk
    /// and invisible in the one surface that owns them, which is its own kind of
    /// loss and the one this seam is closest to.
    ///
    /// Byte-identical for every statement without a rulings section
    /// (`StatementEssay.recomposed` is the identity there), and for visual
    /// language always — `carriesRulings` says intent and the edition brief
    /// have strata and visual language does not, so a `## Rulings` heading a
    /// writer typed in their visual language is ordinary prose and stays that
    /// way.
    ///
    /// (Merge 2026-08-09: origin's thin `appendToStatement` — a pre-rulings
    /// wrapper over `withStatementDocument` — is superseded by this one, which
    /// its callers get unchanged; without the essay split their append would
    /// land below `## Rulings`, invisible.)
    func appendToStatement(_ text: String, to statement: Statement,
                           session: String) async throws {
        let splits = StatementEssay.carriesRulings(statement.kind)
        // Where the words go is known: the essay's end (the whole text's,
        // where nothing follows it), so the append is reported as the
        // insertion it is.
        let describe: (String, String) -> [CommittedEdit]? = { before, after in
            let end = (splits ? StatementEssay.half(of: before) : before).utf16.count
            return CommittedEdit.insertion(at: end, into: before, giving: after).map { [$0] }
        }
        try await mutateStatementText(of: statement, session: session, edits: describe) { existing in
            guard splits else { return Self.statementAppending(text, to: existing) }
            let essay = StatementEssay.half(of: existing)
            return StatementEssay.recomposed(
                essay: Self.statementAppending(text, to: essay), into: existing)
        }
    }

    /// Rewrite a statement's WHOLE text through `transform`, on the same
    /// `Document` and under the same gate `appendToStatement` uses.
    ///
    /// **Why both this and `appendToStatement` exist**, rather than one of them
    /// (declared-world Task 4). An append is a *paragraph* verb: it puts a blank
    /// line and then the arriving words at the end, which is the whole of what
    /// promotion and the picture ingest need and is worth keeping as its own
    /// named act — a call site that wants that shape should not have to spell a
    /// closure to get it, and a closure at each of those sites is three chances
    /// to disagree about the blank line. A **ruling**, by contrast, is a line
    /// *inside a section*: `RulingsSection.appending`/`removing` take the
    /// statement's whole markdown and hand back the whole markdown, so there is
    /// no suffix to append and nothing an append verb can express. So the append
    /// stays, expressed as one call of this, and there is exactly one copy of
    /// the discipline — the live-first lookup, the open gate, the re-ask inside
    /// it, and the awaited close — in `withStatementDocument` below, which this
    /// wraps.
    ///
    /// **`transform` may throw, and a throw writes nothing.** It is called with
    /// the text the write is about to be made from, so a caller whose act
    /// depends on what is currently there (revoking a ruling that must still be
    /// present) decides against the same string it edits, with no window between
    /// the check and the write for a peer's op or the writer's own keystroke to
    /// arrive in.
    ///
    /// **`edits` names what the transform did, for the identity door**, from
    /// the text before and after: a caller that knows where it wrote (an
    /// append) says so; nil (every other caller) or a nil answer reports
    /// nothing, and the delivery falls back, counted `.noReport`, since a
    /// transform hands back only the whole text.
    func mutateStatementText(
        of statement: Statement, session: String,
        undo: StatementWriteUndo = .plain,
        edits describe: ((String, String) -> [CommittedEdit]?)? = nil,
        transform: (String) throws -> String
    ) async throws {
        try await withStatementDocument(statement, session: session, undo: undo) { document in
            // **The door every statement writer passes** (P3c whole-branch fix
            // wave, C1): rulings, proposals, promotion's appends and the
            // picture ingest all reach `setFullText` through here, and a burst's
            // emission is not permit-guarded. The Document's own stamp is the
            // answer — the load's, re-stamped on every trust change, the open
            // statement editors' included (I1). The ruling and proposal doors
            // ask the settled posture first and say it in their own words; this
            // is what stands behind every caller, including the ones that do not.
            guard document.mayWriteItsText else {
                throw StatementWriteRefused(kind: statement.kind)
            }
            let before = document.displayText
            let after = try transform(before)
            document.setFullText(after, reporting: describe?(before, after).map(WriterReport.edits) ?? .unreported)
        }
    }

    /// A statement write this device's hand may not make — thrown by
    /// `mutateStatementText` before anything is written.
    struct StatementWriteRefused: LocalizedError, Equatable {
        let kind: Statement.Kind
        var errorDescription: String? {
            "This Mac may not change that statement's text, so it was left as it was."
        }
    }

    /// The ONE open/gate/transient dance for statement writes: the live
    /// `Document` first, the gate over the opening, the second ask inside it,
    /// and the awaited close. Origin's spelling (a `Document` closure, for
    /// callers like the rename path that act on the document rather than its
    /// text), upgraded in the 2026-08-09 merge to a THROWING closure carrying
    /// the second draft's discipline: **a throw writes nothing**, and on the
    /// transient arm the just-loaded `Document` is closed on the refusing path
    /// too — left open it would outlive the gate the `defer` releases, and the
    /// next opener would load a second one against it.
    func withStatementDocument(_ statement: Statement, session: String,
                               undo: StatementWriteUndo = .plain,
                               _ mutate: (Document) throws -> Void) async throws {
        // Every exit, the refusing one included (a bump that changes nothing
        // costs one re-read): after the flush or the awaited close below.
        defer { noteStatementTextChanged() }
        if let live = openStatementDocument(id: statement.id) {
            try mutateLive(live, id: statement.id, undo: undo, mutate)
            // Durable now rather than on the pane's own debounce: a write
            // through here is an act the writer has committed to — a promotion
            // they confirmed, a picture they dropped, a rename they typed — and
            // the surface says it landed.
            try? await live.flushBurstNow()
            return
        }
        // **The registry alone leaves a window and this closes it.** Nobody has
        // this statement open *yet* — but `Document.load` suspends, and a pane
        // arriving on this scope mid-load asks the same registry, gets the same
        // answer, and loads a second `Document` on the same path. The gate is
        // over the OPENING, so the pane simply queues behind us; see
        // `ProjectStore.lockStatementOpen(_:)`.
        await lockStatementOpen(statement.id)
        defer { unlockStatementOpen(statement.id) }
        // Asked AGAIN inside the gate: a pane can have bound while we queued,
        // and its `Document` is the one that will still be live in a moment.
        if let live = openStatementDocument(id: statement.id) {
            try mutateLive(live, id: statement.id, undo: undo, mutate)
            try? await live.flushBurstNow()
            return
        }
        let document = try await Document.load(
            url: try resolvedProjectPath(statement.path),
            actor: .author,
            session: session,
            presenter: documentStore?.presenter)
        // Closed on the refusing path too: a `Document` left open on this path
        // outlives the gate released by the `defer` above, so the next opener
        // would load a second one against it.
        do {
            try mutate(document)
        } catch {
            await document.close()
            throw error
        }
        // Awaited, unlike `withAnnotationDocument`'s fire-and-forget close: that
        // path has already appended its ops itself, and this one's words are
        // still in the pending buffer until the close flushes it. Inside the
        // gate, so nothing else opens this path until the ops are on disk.
        await document.close()
    }

    /// A blank line between what is there and what is arriving, and nothing at
    /// all in front of the first thing to reach an empty statement.
    private static func statementAppending(_ text: String, to existing: String) -> String {
        existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? text
            : existing + "\n\n" + text
    }

    // MARK: - Path minting

    /// The slug a new document-scoped statement's filename is built from, or nil
    /// for a scope that needs none. Derived from the document's title **once, at
    /// creation** — identity is the manifest `id` (tripwire 22), so a later
    /// rename moves the title and leaves the path where it is.
    ///
    /// Throws for a scope that names anything other than a manuscript document
    /// in this project: an unknown id, or a group. A statement is about a
    /// document the writer writes in.
    private func documentSlug(for scope: Statement.Scope) throws -> String? {
        guard case .document(let docId) = scope else { return nil }
        guard let item = findItem(id: docId, in: manifest.structure),
              item.type == .document else {
            throw ProjectStoreError.structureMissing
        }
        return Slugifier.slug(from: item.title)
    }

    /// `candidate` if nothing holds it, else the same name with a `-2`, `-3`, …
    /// inserted before the extension.
    ///
    /// **Two things can hold a path, and both matter.** Another statement can
    /// (two documents may share a title, so their slugs collide) — and so can an
    /// **untracked file the project knows nothing about**. The manifest is the
    /// only authority on a statement's identity, so registering one at an
    /// occupied path would point `resolveDocId` at that file, bootstrap the
    /// statement from its bytes, and then own it: a file the writer put there
    /// eaten by a registry entry they never made. Steering around is
    /// non-destructive and recoverable; taking the path is neither.
    private func vacantStatementPath(basedOn candidate: String) -> String {
        let ns = candidate as NSString
        let ext = ns.pathExtension
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        let claimed = Set(manifest.statements.map(\.path))
        let root = url
        let free = Self.dedupedName(ns.deletingPathExtension) { stem in
            let relative = stem + suffix
            // `attributesOfItem`, not `fileExists`: a link there — even a
            // dangling one — occupies the path rather than reading as vacant.
            return claimed.contains(relative)
                || (try? FileManager.default.attributesOfItem(
                    atPath: root.appendingPathComponent(relative).path)) != nil // local-path: StatementConvention mints the candidate; createStatement resolves the one chosen
        }
        return free + suffix
    }
}

/// A **weak** handle to the `Document` a statement pane has open.
///
/// Weak because the PANE owns it: `StatementEditorHost` holds the strong
/// reference for as long as it is showing that scope, closes it on the way out,
/// and an entry outliving that would hand a writer's promotion a husk to write
/// into — `Document.setFullText` no-ops on a closed doc, so the words would go
/// nowhere and nothing would be red.
@MainActor
final class OpenStatementDocument {
    weak var document: Document?
    /// The holding editor's own undo manager (`MaughamTextView`'s private
    /// one), for the statement's verbs to register on.
    weak var undoManager: UndoManager?
    init(_ document: Document, undoManager: UndoManager? = nil) {
        self.document = document
        self.undoManager = undoManager
    }
}

/// **How ONE statement write treats the holding editor's undo stack.** A
/// value passed into that write (`ProjectStore.mutateStatementText(…undo:)`)
/// and never stored: no write can see another's.
///
/// It names the manager the verb registered on. The write is undo-coherent
/// only when that is the manager of the editor holding the statement at the
/// moment of the write; with any other (the window's, a dead one, none) it is
/// the plain write, after which the editor drops its stack.
struct StatementWriteUndo {
    weak var registeredOn: UndoManager?
    /// The forward verb drops the editor's typing (stale ranges); the verb's
    /// own undo and redo do not (the stack is the verb's history).
    let clearsTyping: Bool

    static var plain: StatementWriteUndo { StatementWriteUndo(registeredOn: nil, clearsTyping: false) }
    /// The forward verb's writes.
    static func verb(on manager: UndoManager?) -> StatementWriteUndo {
        StatementWriteUndo(registeredOn: manager, clearsTyping: true)
    }
    /// The writes of that verb's undo and redo.
    static func replay(on manager: UndoManager?) -> StatementWriteUndo {
        StatementWriteUndo(registeredOn: manager, clearsTyping: false)
    }
}

/// The open gate's order, for a test to read (`ProjectStore.onStatementGateEvent`).
enum StatementGateEvent: Equatable {
    /// A host's `Document` is about to close, the gate held.
    case closing(String)
    /// It has closed; the gate is released next.
    case closed(String)
    /// A host is about to `Document.load` the statement, the gate held.
    case loading(String)
}
