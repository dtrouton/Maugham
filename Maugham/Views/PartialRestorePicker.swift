// Maugham/Views/PartialRestorePicker.swift
import SwiftUI
import MaughamCore
import os

// Subsystem from the running bundle id so dev/stable logs separate without
// hardcoding "com.maugham" (tripwire 13 spirit).
private let partialRestoreLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "PartialRestore")

struct PartialRestorePicker: View {
    let checkpoint: Checkpoint
    let projectURL: URL
    let activeDocId: String
    let allDocIds: [String]
    /// The book's registered figures (report plan 6c Task 3, rulings Q-1–Q-3):
    /// a revert winds back each one in scope that has a pointer in the
    /// checkpoint.
    let figures: [FigureRecord]
    let device: String
    let session: String
    /// docId → relative file path, for post-restore materialization.
    let docPaths: [String: String]
    let documentStore: DocumentStore?
    /// The window's undo manager: a revert of an open document registers its
    /// ⌘Z there (`Document.revertToCheckpointUndoable`). Nil registers none.
    weak var undoManager: UndoManager?
    let onComplete: () -> Void
    let onCancel: () -> Void

    @State private var scope: ScopeChoice?
    @State private var isRestoring: Bool = false
    /// Set when the restore door left documents alone (P3c whole-branch fix
    /// wave, C1): the sheet stays up and says which, rather than closing over
    /// a revert that did less than it was asked.
    @State private var leftAloneSentence: String?
    /// What Revert will reopen in the chosen scope (RULING-28's BEFORE
    /// half), worked out whenever the scope changes.
    @State private var confirmSentence: String?

    /// What `_scope` **actually holds** before the sheet is installed on a
    /// view — the value the picker opens with.
    ///
    /// A read of the `@State`'s own box rather than a second stored property
    /// alongside it, and the difference is not cosmetic: written the other way
    /// this was a copy of `initialScope`'s answer, so planting a raw
    /// `.document(checkpoint.activeDoc)` seed on the line below left it green.
    /// A test of a value beside the one that ships is no test at all.
    var seededScope: ScopeChoice? { _scope.wrappedValue }

    enum ScopeChoice: Hashable {
        case wholeProject
        case document(String)
    }

    /// The scope the picker opens on, or **`nil` when the checkpoint gives no
    /// grounds to prefer one** — for a checkpoint whose recorded `activeDoc` is
    /// not trusted to name a document.
    ///
    /// The write side stopped recording non-documents
    /// (`CheckpointCapture.documentSubject(of:in:)`), but `checkpoints.jsonl` is
    /// append-only and tripwire 11 rules out a migration, so old rows still hold
    /// a group id or `BinderSubject.noDocumentSubject`. Seeding
    /// `.document(<that>)` opened the radio group on a tag matching none of the
    /// offered rows, and Revert then ran a restore over an id with no op log.
    ///
    /// **The census membership test covers one case a nil-check plus a sentinel
    /// compare would not**: a document recorded honestly and since deleted. It
    /// is the same question the write side asks, asked of a value that arrived
    /// from disk instead of from the binder.
    ///
    /// **Why `nil` rather than `.wholeProject`** (Denver's ruling, 2026-08-02).
    /// A checkpoint that names no document has not lost the ability to restore
    /// one — `performRestore` reads `checkpoint.docPointers[docId]`, and a
    /// checkpoint carries pointers for **every** document, so either scope is
    /// available. What it has lost is only the *hint*. Defaulting to
    /// `.wholeProject` would arm `Revert`'s `.defaultAction` on rows already on
    /// disk: before this, that same Return was a silent no-op (the seeded tag
    /// matched no row, and `Restore.buildRestoreOp` returns nil for an empty
    /// diff), so one keystroke would have gone from doing nothing to reverting
    /// every document — with no undo registered on this path. The sheet now
    /// says what is true: both are possible, neither is indicated.
    static func initialScope(for checkpoint: Checkpoint,
                            allDocIds: [String]) -> ScopeChoice? {
        // The degenerate case is the one place a preselection is still honest:
        // with no documents to offer, the whole project is the ONLY restore
        // available, so showing it selected is showing what is possible rather
        // than guessing. (Functionally a no-op — `performRestore` would iterate
        // an empty list — but the sheet should not open with a disabled button
        // and a single unchosen row.)
        guard !allDocIds.isEmpty else { return .wholeProject }
        guard let docId = CheckpointCapture.documentSubject(
            of: checkpoint.activeDoc, in: allDocIds)
        else { return nil }
        return .document(docId)
    }

    init(
        checkpoint: Checkpoint,
        projectURL: URL,
        activeDocId: String,
        allDocIds: [String],
        figures: [FigureRecord],
        device: String,
        session: String,
        docPaths: [String: String],
        documentStore: DocumentStore?,
        undoManager: UndoManager? = nil,
        onComplete: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.checkpoint = checkpoint
        self.projectURL = projectURL
        self.activeDocId = activeDocId
        self.allDocIds = allDocIds
        self.figures = figures
        self.device = device
        self.session = session
        self.docPaths = docPaths
        self.documentStore = documentStore
        self.undoManager = undoManager
        self.onComplete = onComplete
        self.onCancel = onCancel
        _scope = State(
            initialValue: Self.initialScope(for: checkpoint, allDocIds: allDocIds))
    }

    var body: some View {
        let mayWrite = Self.mayWrite(through: documentStore)
        let offered = Self.offeredDocIds(allDocIds, mayWrite: mayWrite)
        RestorePickerContent(
            checkpoint: checkpoint,
            allDocIds: offered,
            titles: Self.titles(
                of: offered, in: documentStore?.projectStore?.manifest.structure),
            offersWholeProject: Self.offersWholeProject(allDocIds, mayWrite: mayWrite),
            scope: $scope,
            // A seeded scope this Mac may not write selects no row and arms
            // nothing — the same shape as the seed that names no document.
            scopeIsOffered: Self.offered(
                scope, allDocIds: allDocIds, mayWrite: mayWrite) != nil,
            isRestoring: isRestoring,
            confirmSentence: confirmSentence,
            leftAloneSentence: leftAloneSentence,
            onCancel: onCancel,
            onRevert: { Task { await performRestore() } },
            onDone: onComplete
        )
        .task(id: scope) {
            confirmSentence = nil
            guard let scope else { return }
            guard let sentence = await Self.unlessCancelled({
                await revertPreview(for: scope)
            }) else { return }
            confirmSentence = sentence
        }
    }

    /// `work`'s answer, or nil when the task was cancelled while it ran. A
    /// scope change cancels `.task(id: scope)`, and a slow plan (a whole
    /// project) must not land after a faster one's and promise another
    /// scope's notes — RULING-28's BEFORE half.
    static func unlessCancelled<T>(_ work: () async -> T) async -> T? {
        let value = await work()
        return Task.isCancelled ? nil : value
    }

    // MARK: - Posture (P3c whole-branch fix wave, C1)

    /// The drawing answer for one document: may this Mac write its text? No
    /// door behind the host fails CLOSED.
    static func mayWrite(through documentStore: DocumentStore?) -> (String) -> Bool {
        { docId in documentStore?.posture(forDocId: docId).allows(.writeText) ?? false }
    }

    /// **The documents the picker lists** — the ones this Mac may write. A
    /// revert rewrites a document's text, so a reviewer is offered none (and
    /// History draws no *Revert here…* to open the sheet at all).
    static func offeredDocIds(
        _ allDocIds: [String], mayWrite: (String) -> Bool
    ) -> [String] {
        allDocIds.filter(mayWrite)
    }

    /// *Whole project* only where every document is this Mac's to write — a
    /// whole-project revert that skipped some would not be what it says.
    static func offersWholeProject(
        _ allDocIds: [String], mayWrite: (String) -> Bool
    ) -> Bool {
        allDocIds.allSatisfy(mayWrite)
    }

    /// A scope, kept only where the picker offers it.
    static func offered(
        _ seeded: ScopeChoice?, allDocIds: [String], mayWrite: (String) -> Bool
    ) -> ScopeChoice? {
        switch seeded {
        case .wholeProject?:
            return offersWholeProject(allDocIds, mayWrite: mayWrite) ? .wholeProject : nil
        case .document(let id)?:
            return mayWrite(id) ? .document(id) : nil
        case nil:
            return nil
        }
    }

    /// **The door** (P3c whole-branch fix wave, C1): a revert appends a
    /// `.checkpointRestore`, which the table classes as manuscript text, so
    /// each document is asked the ACTING answer (controller ruling I) before
    /// anything is built. No `DocumentStore` behind the sheet fails closed.
    static func splitByTheDoor(
        _ docIds: [String], documentStore: DocumentStore?
    ) async -> (writable: [String], leftAlone: [String]) {
        var writable: [String] = []
        var leftAlone: [String] = []
        for docId in docIds {
            if let documentStore,
               await documentStore.settledPosture(forDocId: docId).allows(.writeText) {
                writable.append(docId)
            } else {
                leftAlone.append(docId)
            }
        }
        return (writable, leftAlone)
    }

    /// What the sheet says when the door left documents alone — by their
    /// TITLES (P3c plan 2 Task 9; the sentence named raw doc ids), in Replace
    /// All's own words (`ProjectStore.leftAloneSentence`), since both say the
    /// same thing about the same kind of refusal.
    static func leftAloneSentence(
        for docIds: [String], in structure: [StructureItem]?
    ) -> String? {
        ProjectStore.leftAloneSentence(titles(of: docIds, in: structure))
    }

    /// Each document's title from the window's live manifest; a document the
    /// manifest does not name (or no manifest at all) is named by its id
    /// rather than dropped, so the sentence never under-reports.
    static func titles(of docIds: [String], in structure: [StructureItem]?) -> [String] {
        docIds.map { id in
            structure.flatMap { TreeWalk.find(id: id, in: $0)?.title } ?? id
        }
    }

    // MARK: - Restore logic

    private func performRestore() async {
        // No scope chosen means the checkpoint named no document and the writer
        // has not picked one; `Revert` is disabled in that state, so this is a
        // belt-and-braces refusal rather than a reachable path.
        guard let scope else { return }
        isRestoring = true
        let sentence = await restore(scope)
        isRestoring = false
        if let sentence {
            leftAloneSentence = sentence
            return
        }
        onComplete()
    }

    /// **The revert itself**: every document in `scope` this Mac may write,
    /// then its figures (`restoreFigures`). Answers what the sheet says when
    /// something was left as it was or only partly restored, or `nil` when
    /// everything asked for was done; the window is told what the text
    /// revert did (`Restore.RevertCounts.resultSentence`), in its toast.
    func restore(_ scope: ScopeChoice) async -> String? {
        let outcome = await revert(scope)
        if let result = outcome.result {
            MaughamEvent.postNotice(result, projectURL: projectURL)
        }
        return outcome.sheet
    }

    /// `restore`'s two answers: the sheet's sentence (nil when everything
    /// asked for was done), and the result line for the window (nil when no
    /// text changed).
    ///
    /// Each document goes through a `Document` (#163): the open one, or one
    /// held for the write and closed after through the door-checked route
    /// (`ProjectStore.openManuscriptForWriting`: the settled posture, the
    /// promotion door `DocumentStore.loadManuscript`, the Document's stamp).
    /// A refusal anywhere leaves the document as it was and names it; the
    /// revert itself is `Document.revertToCheckpointUndoable`, one line and
    /// the notes behind it, its ⌘Z registered for an open document.
    func revert(_ scope: ScopeChoice) async -> (sheet: String?, result: String?) {
        let docs: [String]
        switch scope {
        case .wholeProject:
            docs = allDocIds
        case .document(let id):
            docs = [id]
        }
        var (writable, leftAlone) = await Self.splitByTheDoor(docs, documentStore: documentStore)
        var reopened: [RevertNotes.Entry] = []
        var notRestored: [String] = []
        var counts = Restore.RevertCounts.zero
        for docId in writable {
            // A document made since the checkpoint has no moment in it.
            guard let pointer = checkpoint.docPointers[docId] else { continue }
            let held: ProjectStore.WritableManuscript
            do {
                held = try await hold(docId)
            } catch is ProjectStore.ManuscriptReplaceRefused {
                leftAlone.append(docId)
                continue
            } catch {
                notRestored.append("\(title(of: docId)) (\(error.localizedDescription))")
                continue
            }
            do {
                let result = try await held.doc.revertToCheckpointUndoable(
                    pointer: pointer, checkpointId: checkpoint.checkpointId,
                    undoManager: Self.undoManager(undoManager, for: scope, transient: held.isTransient))
                counts = counts + (result.revertCounts ?? .zero)
                reopened.append(RevertNotes.Entry(
                    title: title(of: docId), reopened: result.reopenedAnnotationOpIds.count,
                    notReopened: result.notReopenedCount,
                    reaccepted: result.returnedAcceptAnnotationIds.count,
                    notReaccepted: result.notReacceptedCount))
                if result.restoreOp != nil {
                    MaughamEvent.postAnnotationsChanged(docId: docId, projectURL: projectURL)
                }
            } catch is Document.PostureRefusal {
                leftAlone.append(docId)
            } catch {
                // Nothing was written: the restore line is the first append,
                // and a refused or failed one leaves the text as it was. Said
                // in the sheet (RULING-52), which stays up.
                partialRestoreLog.error(
                    "partial-restore failed for doc \(docId, privacy: .public): \(error.localizedDescription, privacy: .public)")
                notRestored.append("\(title(of: docId)) (\(error.localizedDescription))")
            }
            await held.release()
        }
        // The sheet's list, each re-checked against the live registry.
        let figureResults = await Self.restoreFigures(
            figures, in: scope, to: checkpoint, documentStore: documentStore)
        let sentences = [
            Self.leftAloneSentence(
                for: leftAlone, in: documentStore?.projectStore?.manifest.structure),
            notRestored.isEmpty ? nil : "Not restored: \(notRestored.joined(separator: ", ")).",
            RevertNotes(entries: reopened).reportSentence,
            Self.figureSentence(for: figureResults),
        ].compactMap { $0 }
        return (sentences.isEmpty ? nil : sentences.joined(separator: " "), counts.resultSentence)
    }

    /// **Where a revert's ⌘Z goes** (the lead's ruling on review I2): one
    /// open chapter's revert registers on the window's manager; a closed
    /// piece's has no window to hold it; and a whole-project revert
    /// registers none, because a ⌘Z that undid only the open chapter would
    /// leave the book half reverted. The wrapper then clears no stack itself;
    /// an open chapter whose text the revert changes clears its own window's
    /// steps through the editor's external apply, as any external apply does.
    static func undoManager(
        _ windowManager: UndoManager?, for scope: ScopeChoice, transient: Bool
    ) -> UndoManager? {
        guard case .document = scope, !transient else { return nil }
        return windowManager
    }

    /// `docId`'s `Document` for the revert: through the door-checked route
    /// where a book stands behind the sheet, which asks the settled posture,
    /// loads a closed piece through the promotion door and asks its stamp
    /// (any refusal throws `ManuscriptReplaceRefused`); else the window's
    /// open one, or nothing (fails closed).
    private func hold(_ docId: String) async throws -> ProjectStore.WritableManuscript {
        let title = title(of: docId)
        if let projectStore = documentStore?.projectStore, let path = docPaths[docId] {
            return try await projectStore.openManuscriptForWriting(
                path: path, title: title, session: session)
        }
        guard let open = documentStore?.document(forDocId: docId), open.mayWriteItsText else {
            throw ProjectStore.ManuscriptReplaceRefused(titles: [title])
        }
        return ProjectStore.WritableManuscript(doc: open, isTransient: false)
    }

    // MARK: - Accepted suggestions (#128 item 2, RULING-28)

    /// **One document's revert, worked out before anything is written**: the
    /// chapter now and at the checkpoint (each with the sequence fallback, as
    /// `Document.revertToCheckpoint` derives them), what the revert does to
    /// it (`counts`), and the notes it moves the text under — the accepts it
    /// strands on paragraphs it keeps
    /// (`RewindImpact.strandedAccepts(_:writing:removing:)`) and the reverted
    /// accepts it returns (`RewindImpact.returningAccepts`, RULING-57 /
    /// RULING-26). The sheet's confirm line counts it, so what the sheet
    /// promises is what Revert does.
    struct RevertPlan {
        let docId: String
        /// What the revert does to the text, with the notes archived on the
        /// paragraphs it removes; zero when nothing differs or it is refused.
        let counts: Restore.RevertCounts
        /// The revert will be refused (`Document.RevertRefused`: the
        /// checkpoint holds none of the text), so the sheet says so instead
        /// of promising it (review M1).
        var refused = false
        /// Stranded (on paragraphs the revert keeps) first, then returning.
        let notes: [RewindImpact.TravelStatusChange]
        /// What the writer is told of: a deleted note still gets its line in
        /// the log but is not named, as the full rewind's step 8.
        func named(_ kind: RewindImpact.TravelStatusChange.Class) -> Int {
            notes.filter { $0.class == kind && !$0.isWithdrawn }.count
        }
    }

    /// `docId`'s plan, from its log now. The notes are judged as the pane
    /// judges them: an open document's own amendment table, or the table a
    /// load would build for a closed one (`Document.closedPieceHistory`).
    func revertPlan(_ docId: String, opStore: OpLogStore) async -> RevertPlan {
        guard let pointer = checkpoint.docPointers[docId] else {
            return RevertPlan(docId: docId, counts: .zero, notes: [])
        }
        let allOps = (try? await opStore.load(docId: docId)) ?? []
        let current = Deriver.deriveWithSequenceFallback(ops: allOps)
        let then = allOps.filter { $0.opId <= pointer }
        let target = Deriver.deriveWithSequenceFallback(ops: then)
        let counts = Restore.RevertCounts(from: current, to: target)
        // Refused (`Document.RevertRefused`, the same predicate): nothing
        // moves, and the sheet says why.
        if Document.refusesAsEmpty(act: .checkpointRevert(checkpoint.checkpointId),
                                   current: current, target: target) {
            return RevertPlan(docId: docId, counts: .zero, refused: true, notes: [])
        }
        guard !counts.isZero, let moment = then.last?.opId else {
            return RevertPlan(docId: docId, counts: counts, notes: [])
        }
        let amendments: AnnotationAmendments
        if let open = documentStore?.document(forDocId: docId) {
            amendments = open.annotationAmendments
        } else {
            amendments = await Document.closedPieceHistory(
                docId: docId, projectURL: projectURL).amendments
        }
        // One walk, both classes, as `Document.answerTheNotesAfterRestore`
        // walks it: the paragraphs now and as the revert leaves them.
        let travel = RewindImpact.travelStatusChanges(
            in: allOps, target: moment, amendments: amendments,
            current: current, atTarget: target)
        let written = RewindImpact.paragraphsWritten(from: current, to: target)
        let removed = Set(current.sequence).subtracting(target.sequence)
        // A stranded accept on a paragraph the revert removes is archived
        // with it and named by no clause; the reopened are those it keeps.
        let strandedAll = RewindImpact.strandedAccepts(travel, writing: written, removing: removed)
        let stranded = strandedAll.filter { !removed.contains($0.paragraphId) }
        // The notes archived with the removed paragraphs, counted as the
        // restore archives them: the sweep's open notes on them (step 7,
        // craft notes aside, as `RewindImpact.preview` counts it) and the
        // accepts stranded on them (step 8), the withdrawn unnamed.
        var withArchives = counts
        if !removed.isEmpty {
            let open = AnnotationDeriver.derive(
                ops: allOps, paragraphs: current.paragraphs, amendments: amendments,
                aliases: current.aliases)
                .filter { $0.status == .open && $0.kind != .craftNote
                    && $0.paragraphId.map(removed.contains) == true }
            withArchives.archived = open.count
                + strandedAll.filter { removed.contains($0.paragraphId) && !$0.isWithdrawn }.count
        }
        return RevertPlan(
            docId: docId, counts: withArchives,
            notes: stranded + RewindImpact.returningAccepts(travel, writing: written))
    }

    /// **The sheet's line before Revert**: what the text revert will do
    /// (`Restore.RevertCounts.previewSentence`, summed over the documents
    /// in scope), then the note clauses (`revertNotes`) — from the same plans
    /// and behind the same door.
    func revertPreview(
        for scope: ScopeChoice, opStore injected: OpLogStore? = nil
    ) async -> String {
        let opStore = injected ?? OpLogStore(projectURL: projectURL)
        let docs: [String]
        switch scope {
        case .wholeProject: docs = allDocIds
        case .document(let id): docs = [id]
        }
        let (writable, _) = await Self.splitByTheDoor(docs, documentStore: documentStore)
        var counts = Restore.RevertCounts.zero
        var refused: [String] = []
        for docId in writable {
            let plan = await revertPlan(docId, opStore: opStore)
            if plan.refused { refused.append(title(of: docId)) }
            counts = counts + plan.counts
        }
        // A refusal is said instead of a promise (review M1); "Nothing to
        // revert" only when nothing was refused either.
        let refusal = refused.isEmpty
            ? nil : "Can't revert \(refused.joined(separator: ", ")): the checkpoint holds none of \(refused.count == 1 ? "its" : "their") text."
        let textLine = counts.isZero && refusal != nil ? nil : counts.previewSentence
        return RevertNotes.joined([
            textLine,
            refusal,
            await revertNotes(for: scope, opStore: opStore).confirmSentence,
        ]) ?? counts.previewSentence
    }

    /// **What a revert in `scope` will reopen, restore to accepted or
    /// archive**, before it runs — RULING-28's
    /// BEFORE half, from the same plans `restore` acts on, behind the SAME
    /// door: `splitByTheDoor`'s settled (acting) posture, not the drawing one,
    /// because the acting answer is the one Revert obeys — a document the
    /// drawing answer still shows as settling must not be promised, nor one
    /// it would offer be counted while the act leaves it alone.
    func revertNotes(
        for scope: ScopeChoice, opStore injected: OpLogStore? = nil
    ) async -> RevertNotes {
        let opStore = injected ?? OpLogStore(projectURL: projectURL)
        let docs: [String]
        switch scope {
        case .wholeProject: docs = allDocIds
        case .document(let id): docs = [id]
        }
        var entries: [RevertNotes.Entry] = []
        let (writable, _) = await Self.splitByTheDoor(docs, documentStore: documentStore)
        for docId in writable {
            let plan = await revertPlan(docId, opStore: opStore)
            entries.append(.init(title: title(of: docId), reopened: plan.named(.stranded),
                                 reaccepted: plan.named(.returning)))
        }
        // The figures `restoreFigures` will reach, through the same reach and
        // the store's borrow door, each counted from the preparation its
        // restore runs (`FigureDocument.restoreNotesPreview`, #136 W3). A
        // figure the restore would skip or refuse counts nothing.
        for listed in figures {
            guard let documentStore,
                  case .reachable(let record, let pointer) = await Self.reach(
                      listed, in: scope, to: checkpoint, documentStore: documentStore)
            else { continue }
            let preview: FigureRestoreNotes?
            do {
                preview = try await documentStore.withFigureHost(record.id) {
                    await $0.restoreNotesPreview(checkpoint.checkpointId, through: pointer)
                }
            } catch {
                // A figure that will not load counts nothing; its revert
                // will name it (`.failed`).
                partialRestoreLog.error(
                    "partial-restore could not count the notes of figure \(record.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                continue
            }
            guard let notes = preview else { continue }
            entries.append(.init(
                title: record.name, reopened: notes.reopened.count,
                reaccepted: notes.reaccepted.count, archived: notes.archived.count))
        }
        return RevertNotes(entries: entries)
    }

    private func title(of docId: String) -> String {
        Self.titles(of: [docId], in: documentStore?.projectStore?.manifest.structure)[0]
    }

    /// **The accepted suggestions a revert reopens, by document** — what the
    /// sheet says before Revert (`confirmSentence`, the full rewind's "will
    /// be reopened") and after (`reportSentence`, the figure restore's
    /// "Reopened … on …"), and any that would not write ("Couldn't reopen
    /// … on …"). A document with none is not named; with none anywhere,
    /// both are nil.
    struct RevertNotes: Equatable {
        struct Entry: Equatable {
            let title: String
            var reopened: Int
            /// Stranded accepts whose reopen did not write: still accepted.
            var notReopened: Int = 0
            /// Suggestions returned to accepted (RULING-57, RULING-26).
            var reaccepted: Int = 0
            /// Returning accepts whose re-accept did not write: still open.
            var notReaccepted: Int = 0
            /// Stranded accepts whose cell is gone then, archived — a
            /// figure's only (#136 W3).
            var archived: Int = 0
        }
        var entries: [Entry]

        /// A class of note a revert answers, by the noun its count takes.
        enum NoteClass {
            /// Stranded accepts reopened: "accepted suggestion(s)".
            case reopened
            /// Reverted accepts returned: "suggestion(s)" (it is open now).
            case reaccepted
            /// Stranded accepts whose cell is gone then: "accepted suggestion(s)".
            case archived
        }

        /// **One wording for BEFORE and AFTER** (RULING-28): "<n> accepted
        /// suggestion(s)" or "<n> suggestion(s)", as `class` counts — what
        /// `confirmSentence`, `reportSentence` and the figure report
        /// (`figureSentence`) all say, so the two halves cannot disagree.
        static func counted(_ n: Int, _ noteClass: NoteClass) -> String {
            let noun = noteClass == .reaccepted ? "suggestion" : "accepted suggestion"
            return n == 1 ? "1 \(noun)" : "\(n) \(noun)s"
        }

        /// "a", "a and b", "a, b and c" — the clauses of one sentence.
        static func series(_ parts: [String]) -> String {
            guard parts.count > 2 else { return parts.joined(separator: " and ") }
            return parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        }

        /// The `count`ed phrase and the titles counted by it.
        private func phrase(_ count: (Entry) -> Int, as noteClass: NoteClass) -> (String, String)? {
            let total = entries.map(count).reduce(0, +)
            guard total > 0 else { return nil }
            let named = entries.filter { count($0) > 0 }.map(\.title).joined(separator: ", ")
            return (Self.counted(total, noteClass), named)
        }

        /// The sentences present, one after another; nil when none is.
        static func joined(_ parts: [String?]) -> String? {
            let present = parts.compactMap { $0 }
            return present.isEmpty ? nil : present.joined(separator: " ")
        }

        var confirmSentence: String? {
            Self.joined([
                phrase(\.reopened, as: .reopened).map { "\($0) will be reopened on \($1)." },
                phrase(\.reaccepted, as: .reaccepted)
                    .map { "\($0) will be restored to accepted on \($1)." },
                phrase(\.archived, as: .archived).map { phrase, named in
                    let one = entries.map(\.archived).reduce(0, +) == 1
                    return "\(phrase) will be archived on \(named) — \(one ? "its cell is" : "their cells are") gone then."
                },
            ])
        }
        var reportSentence: String? {
            Self.joined([
                phrase(\.reopened, as: .reopened).map { "Reopened \($0) on \($1)." },
                phrase(\.reaccepted, as: .reaccepted)
                    .map { "Restored \($0) to accepted on \($1)." },
                phrase(\.notReopened, as: .reopened).map { "Couldn't reopen \($0) on \($1) — still marked accepted." },
                phrase(\.notReaccepted, as: .reaccepted)
                    .map { "Couldn't restore \($0) to accepted on \($1) — still open." },
            ])
        }
    }

    // MARK: - Figures (report plan 6c Task 3, rulings Q-1, Q-2, Q-3)

    /// What reverting one figure came to.
    enum FigureResult: Equatable {
        /// Its host's answer (`FigureRestoreOutcome`), and the notes the
        /// restore reopened or archived (`FigureDocument.lastRestoreNotes`).
        case outcome(FigureRestoreOutcome, notes: FigureRestoreNotes = FigureRestoreNotes())
        /// The figure's door refused `.editFigure`: nothing was appended.
        case refused
        /// The restore threw before any op landed (the error's description).
        case failed(String)
    }

    /// **The figures a revert reaches** (Q-1, Q-3): whole project, every
    /// registered figure; a document, the figures whose piece it is. Only
    /// those with a pointer in the checkpoint — one created since has none
    /// and is left alone, as is a pointer whose figure is no longer
    /// registered (it is not in `figures`).
    static func figuresInScope(
        _ figures: [FigureRecord], _ scope: ScopeChoice, of checkpoint: Checkpoint
    ) -> [FigureRecord] {
        figures.filter { record in
            guard checkpoint.docPointers[record.id] != nil else { return false }
            switch scope {
            case .wholeProject: return true
            case .document(let docId): return record.piece == docId
            }
        }
    }

    /// **Each figure wound back through its host** — the open one, or one
    /// opened for this and closed after (`DocumentStore.withFigureHost`).
    /// Each is first checked against the LIVE registry: one removed or
    /// promoted since the sheet was built is left alone (Q-1), and document
    /// scope reads its piece from there. Then it asks its own door
    /// (`settledPosture(forDocId:)`, `.editFigure`, Q-2) before any host
    /// opens; no `DocumentStore` behind the sheet fails closed. The figure at
    /// the checkpoint is the fold of the host's own ops through the pointer;
    /// one memo hashes `figures/` once for the whole restore. Not registered
    /// for ⌘Z (an open document's text revert is).
    static func restoreFigures(
        _ figures: [FigureRecord], in scope: ScopeChoice, to checkpoint: Checkpoint,
        documentStore: DocumentStore?
    ) async -> [(record: FigureRecord, result: FigureResult)] {
        var results: [(record: FigureRecord, result: FigureResult)] = []
        // One memo for the whole restore: `figures/` is hashed once (M6).
        let pictureHashes = FigurePictureHashes()
        for listed in figures {
            // No `DocumentStore` behind the sheet fails closed.
            guard let documentStore else {
                results.append((listed, .refused))
                continue
            }
            let record: FigureRecord, pointer: String
            switch await reach(listed, in: scope, to: checkpoint, documentStore: documentStore) {
            case .outOfScope: continue
            case .refused(let refused):
                results.append((refused, .refused))
                continue
            case .reachable(let reached, let reachedPointer):
                (record, pointer) = (reached, reachedPointer)
            }
            let result: FigureResult
            do {
                let (outcome, notes) = try await documentStore.withFigureHost(record.id) { host in
                    let outcome = try await host.restoreToCheckpoint(
                        checkpoint.checkpointId, through: pointer, pictureHashes: pictureHashes)
                    return (outcome, host.lastRestoreNotes)
                }
                result = .outcome(outcome, notes: notes)
            } catch is FigureEditRefused {
                result = .refused
            } catch {
                partialRestoreLog.error(
                    "partial-restore failed for figure \(record.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                result = .failed(error.localizedDescription)
            }
            results.append((record, result))
        }
        return results
    }

    /// Whether a revert in `scope` reaches one listed figure.
    enum FigureReach: Equatable {
        /// Removed or promoted since the sheet was built, out of scope, or
        /// with no pointer in the checkpoint: left alone, unnamed.
        case outOfScope
        /// Its door refuses `.editFigure`: left as it was, named.
        case refused(FigureRecord)
        /// The live record, and the figure's op at the checkpoint.
        case reachable(FigureRecord, pointer: String)
    }

    /// **The one answer to "does this revert reach this figure"**, which
    /// `restoreFigures` acts on and `revertNotes` counts from: the figure
    /// re-read from the LIVE registry (Q-1), in scope by its live piece, with
    /// a pointer in the checkpoint, then its own door
    /// (`settledPosture(forDocId:)`, `.editFigure`, Q-2) asked before any
    /// host opens. Its callers fail closed where no `DocumentStore` stands
    /// behind the sheet.
    static func reach(
        _ listed: FigureRecord, in scope: ScopeChoice, to checkpoint: Checkpoint,
        documentStore: DocumentStore
    ) async -> FigureReach {
        guard let record = documentStore.projectStore?.manifest.figures?
                .first(where: { $0.id == listed.id }),
              let pointer = checkpoint.docPointers[record.id],
              !figuresInScope([record], scope, of: checkpoint).isEmpty else { return .outOfScope }
        guard await documentStore.settledPosture(forDocId: record.id).allows(.editFigure) else {
            return .refused(record)
        }
        return .reachable(record, pointer: pointer)
    }

    /// What the sheet says about the figures a revert did not fully restore,
    /// by name, beside the documents it left alone; `nil` when every figure
    /// in scope was restored or already stood as it did then.
    static func figureSentence(
        for results: [(record: FigureRecord, result: FigureResult)]
    ) -> String? {
        var refused: [String] = [], parked: [String] = [], wentToResearch: [String] = []
        var pictures: [String] = []
        var partly: [String] = [], failed: [String] = []
        var reopened = 0, reaccepted = 0, archived = 0, answeredOn: [String] = []
        for (record, result) in results {
            if case .outcome(_, let notes) = result, !notes.isEmpty {
                reopened += notes.reopened.count
                reaccepted += notes.reaccepted.count
                archived += notes.archived.count
                answeredOn.append(record.name)
            }
            switch result {
            case .refused: refused.append(record.name)
            case .failed(let why): failed.append("\(record.name) (\(why))")
            case .outcome(.skippedParked, _): parked.append(record.name)
            case .outcome(.skippedWentToResearch, _): wentToResearch.append(record.name)
            case .outcome(.skippedPicture, _): pictures.append(record.name)
            case .outcome(.partlyRestored, _): partly.append(record.name)
            case .outcome(.restored, _), .outcome(.unchanged, _): break
            }
        }
        func list(_ names: [String]) -> String { names.joined(separator: ", ") }
        var sentences: [String] = []
        if !refused.isEmpty {
            sentences.append("Left as it was — this Mac may not change the "
                + (refused.count == 1 ? "figure " : "figures ") + list(refused) + ".")
        }
        if !parked.isEmpty {
            sentences.append("Not restored, in Research — bring it back first: \(list(parked)).")
        }
        if !wentToResearch.isEmpty {
            sentences.append("Left as it is — went to Research since this checkpoint: \(list(wentToResearch)).")
        }
        if !pictures.isEmpty {
            sentences.append("The rest restored, but the picture from then is no longer on disk: \(list(pictures)).")
        }
        if !partly.isEmpty {
            sentences.append("Partly restored — revert again to finish: \(list(partly)).")
        }
        if !failed.isEmpty {
            sentences.append("Not restored: \(list(failed)).")
        }
        // RULING-28's AFTER half: what the restore changed beyond the cells.
        // Counted in the confirm sentence's words (`RevertNotes.counted`);
        // the returning class in the manuscript toast's ("restored to
        // accepted", `RewindImpact.toast`).
        if reopened + reaccepted + archived > 0 {
            let parts = RevertNotes.series([
                reopened > 0 ? "reopened \(RevertNotes.counted(reopened, .reopened))" : nil,
                reaccepted > 0 ? "restored \(RevertNotes.counted(reaccepted, .reaccepted)) to accepted" : nil,
                archived > 0 ? "archived \(RevertNotes.counted(archived, .archived)) whose cells are gone" : nil,
            ].compactMap { $0 })
            sentences.append(parts.prefix(1).uppercased() + parts.dropFirst() + " on \(list(answeredOn)).")
        }
        return RevertNotes.joined(sentences)
    }
}

// MARK: - Content subview (extracted to avoid type-checker timeout)

private struct RestorePickerContent: View {
    let checkpoint: Checkpoint
    let allDocIds: [String]
    /// The rows' names, parallel to `allDocIds` — titles, not ids (Task 9).
    let titles: [String]
    let offersWholeProject: Bool
    @Binding var scope: PartialRestorePicker.ScopeChoice?
    let scopeIsOffered: Bool
    let isRestoring: Bool
    let confirmSentence: String?
    let leftAloneSentence: String?
    let onCancel: () -> Void
    let onRevert: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Revert to \u{201C}\(checkpoint.label)\u{201D}")
                .font(.headline)
            // Tags are OPTIONAL to match the selection's type — a non-optional
            // tag against a `Binding<ScopeChoice?>` matches nothing, and the
            // radio group would render with no row ever selectable.
            Picker("Scope", selection: $scope) {
                if offersWholeProject {
                    Text("Whole project")
                        .tag(PartialRestorePicker.ScopeChoice?.some(.wholeProject))
                }
                ForEach(Array(zip(allDocIds, titles)), id: \.0) { docId, title in
                    Text("Document: \(title)")
                        .tag(PartialRestorePicker.ScopeChoice?.some(.document(docId)))
                }
            }
            .pickerStyle(.radioGroup)
            if leftAloneSentence == nil, let confirmSentence {
                Text(confirmSentence)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let leftAloneSentence {
                Text(leftAloneSentence)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if leftAloneSentence != nil {
                    Button("Done") { onDone() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) { onCancel() }
                        .disabled(isRestoring)
                    // Disabled until a scope is chosen. `.defaultAction` means
                    // Return fires this button, and for a checkpoint that names
                    // no document there is nothing the writer has asked for yet.
                    Button("Revert") { onRevert() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isRestoring || scope == nil || !scopeIsOffered)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 360)
    }
}
