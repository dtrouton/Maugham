import Foundation
import MaughamCore

// MARK: - Project-scope tasks (milestone-tasks)
//
// Pane-created tasks that don't belong to any particular document live in
// `.maugham/ops/__project__.jsonl` — a synthetic doc id that flows through
// the existing op-log infrastructure (`OpLogStore`, the presenter classifier
// in `MaughamSidecarPath`, etc.) without a new sidecar enum case.
//
// `listTasksAcrossProject(filter:)` is the read API the right-pane Tasks
// segment will use in project scope. It aggregates open documents'
// `Document.tasks(filter:)` projections, closed documents' op-log-derived
// tasks and the project op log, and caches
// the merged result behind a version-token key per spec §9.5.
//
// State for this seam (stored properties + the public observable
// `projectTasksVersion` + the cache) lives on `ProjectStore` itself — the
// `@Observable` macro can't synthesize storage in an extension, so this
// file holds only behavior.

extension ProjectStore {

    /// Reserved synthetic doc id for project-scope pane-created tasks.
    /// Ops written under `.maugham/ops/__project__.jsonl` use this as their
    /// `Op.docId`. `MaughamSidecarPath.classify` already routes that path
    /// to `.opLog(docId: "__project__")` because the path-shape parser is
    /// content-agnostic — no new case needed.
    public static let projectTasksDocId = "__project__"

    // MARK: - The project stream's task door (P3c plan 2 Task 8)

    /// **Why this Mac may not file a task op on the project stream right now,
    /// or nil where it may.**
    ///
    /// Plan 1 gave every DOCUMENT's task ops a door (`Document+Tasks`) and left
    /// the project stream's verbs surface-only — `createProjectPaneTask` and
    /// the Tasks pane's `archiveProjectTask` wrote whatever reached them. Both are
    /// synchronous, so they ask the DRAWING posture (`posture(forDocId:)`) of
    /// `__project__`: the answer every surface that offered the verb drew from.
    /// `.settling` — the window's table still on its way — refuses and says to
    /// try again in a moment, because a first-frame press must not become a
    /// line the register then sets aside. A store no window holds asks Core's
    /// `PostureDoor` directly (`RulingPerformer.postureWithNoWindow`'s shape).
    ///
    /// Asked inside `appendProjectTaskOp`, the one place every project-stream
    /// task op is appended — the two verbs, their ⌘Z inverses and their redos
    /// all pass it (`TripwireGrepTests.projectTaskOpAppendSites` counts the
    /// callers).
    ///
    /// **A refusal while `.settling` CONSUMES a ⌘Z** (whole-branch review,
    /// Minor 5). The undo manager has already popped the entry by the time its
    /// inverse reaches this door, so the refused inverse is dropped rather
    /// than put back — fail closed, and the notice says *try again*, but what
    /// the writer tries again is the verb itself: that ⌘Z step is gone, and
    /// the task stands as it was. Rare (the first frames of a window over a
    /// registered book), and never a line the register sets aside.
    func projectTaskRefusal() -> String? {
        let posture: Posture
        if let documentStore {
            posture = documentStore.posture(forDocId: Self.projectTasksDocId)
        } else {
            posture = PostureDoor.posture(
                forDocId: Self.projectTasksDocId, in: url, as: .author,
                using: Document.makeLoadOpStore(projectURL: url, presenter: nil))
        }
        if posture.isSettling { return Self.projectTaskSettlingRefusal }
        return posture.allows(.task) ? nil : Self.projectTaskNotPermittedRefusal
    }

    /// Said where the window's answer is still on its way.
    static let projectTaskSettlingRefusal =
        "This book\u{2019}s permissions are still being read \u{2014} try again in a moment."

    /// Said where the posture refuses a project task outright.
    static let projectTaskNotPermittedRefusal =
        "Your part in this book doesn\u{2019}t reach the project\u{2019}s own to-dos, "
        + "so nothing was changed."

    // MARK: - Mutation

    /// Create a new project-scope pane task. Returns a synthetic preview
    /// `WriterTask`; the next `listTasksAcrossProject(filter:)` call will
    /// re-derive and produce a matching task.
    ///
    /// **Refused at the project stream's door** (P3c plan 2 Task 8) — the
    /// refusal is said and nothing is appended or registered; the preview is
    /// still returned, `Document.createPaneTask`'s shape (its door refuses
    /// inside `appendTaskOpInternal` and returns the preview too).
    @discardableResult
    public func createProjectPaneTask(
        body: String, parentTaskId: String? = nil, undoManager: UndoManager? = nil
    ) -> WriterTask {
        ensureProjectOpLogLoaded()
        let opId = ULID.generate()
        let priority = lowestProjectTaskPriority() + 1.0
        let op = Op(
            opId: opId,
            docId: Self.projectTasksDocId,
            at: Date(),
            device: projectOpDevice,
            session: projectOpSession,
            kind: .taskCreate,
            changes: [],
            sequence: nil,
            provenance: Op.Provenance(
                sessionId: projectOpSession,
                taskId: opId,
                taskBody: body,
                taskPriority: priority,
                taskParentId: parentTaskId,
                taskKind: TaskKind.paneCreated.rawValue))
        let appended = appendProjectTaskOp(op)
        let preview = WriterTask(
            id: opId, kind: .paneCreated,
            anchor: TaskAnchor(
                docId: Self.projectTasksDocId, paragraphId: nil),
            body: body, status: .open, priority: priority,
            parentTaskId: parentTaskId, createdAt: op.at,
            createdBySession: projectOpSession)

        // ⌘Z: undo archives the just-created project pane task; redo re-creates
        // (a fresh id, per the create-undo convention). The `preview` IS the
        // pre-mutation snapshot — the task didn't exist before this call.
        // Nothing to undo where the door refused the create.
        if appended, let inverse = TaskInverse.inverse(
            undoing: .taskCreate, prior: preview,
            docId: Self.projectTasksDocId, device: projectOpDevice,
            session: projectOpSession, sessionId: projectOpSession) {
            OpUndoRegistrar.register(
                undoManager, actionName: "New To-Do", target: self,
                workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
                undo: { store in
                    // Fire-time guard: only archive if still present and not
                    // already archived. Deliberately looser than an exact-status
                    // compare: create's "forward-written value" is the task's
                    // EXISTENCE, so later field edits don't invalidate the undo.
                    let now = store.listTasksAcrossProject(filter: TaskFilter(
                        scope: .project, statuses: Set(TaskStatus.allCases)))
                        .first { $0.id == opId }
                    guard let now, now.status != .archived else {
                        projectStoreLog.error("createProjectPaneTask undo: \(opId, privacy: .public) already gone/archived — ignoring")
                        return
                    }
                    store.appendProjectTaskOp(inverse)
                },
                redo: { [weak undoManager] store in
                    store.createProjectPaneTask(
                        body: body, parentTaskId: parentTaskId, undoManager: undoManager)
                })
        }
        return preview
    }

    /// Append an op to the project-scope op log. Updates the sync mirror
    /// immediately, bumps the project-log version + the SwiftUI-observable
    /// `projectTasksVersion`, and fires a fire-and-forget disk append.
    /// JSONLAppendStore dedupes by opId so even pathological re-entry is
    /// safe on disk.
    ///
    /// **The door first** (`projectTaskRefusal`, P3c plan 2 Task 8): a
    /// refusal is SAID through the window's notice channel and nothing is
    /// appended; answers whether the op was appended, so a caller registers
    /// no ⌘Z for an act that did not happen.
    @discardableResult
    public func appendProjectTaskOp(_ op: Op) -> Bool {
        if let refusal = projectTaskRefusal() {
            projectStoreLog.error(
                "project to-do op \(op.kind.rawValue, privacy: .public) refused at the project stream's door")
            MaughamEvent.postNotice(refusal, projectURL: url)
            return false
        }
        ensureProjectOpLogLoaded()
        _projectOpLogMirror.append(op)
        _projectLogVersion &+= 1
        projectTasksVersion &+= 1
        // Invalidate the cross-project cache so the next list rebuilds.
        _projectTasksCacheKey = nil

        let store = projectOpLogStore
        Task { @MainActor in
            // LOG (can't propagate): `appendProjectTaskOp` is a sync
            // fire-and-forget; the Task outlives it. A swallowed `try?` would
            // drop a project-scope task op from `.maugham/ops/` silently while
            // the in-memory mirror reports success. Surface it.
            do { try await store.append(op) }
            catch {
                projectStoreLog.error(
                    "project to-do op append failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return true
    }

    /// The one store the project stream appends through — see
    /// `ProjectStore._projectOpLogStore` for why it must not be per-append.
    var projectOpLogStore: OpLogStore {
        if let existing = _projectOpLogStore { return existing }
        let minted = OpLogStore(projectURL: url)
        _projectOpLogStore = minted
        return minted
    }

    /// In-memory snapshot of the project-scope op log. Lazily-loaded from
    /// disk on first call; thereafter the sync mirror is authoritative.
    public func projectTasksOpLog() -> [Op] {
        ensureProjectOpLogLoaded()
        return _projectOpLogMirror
    }

    // MARK: - Aggregation read API

    /// Aggregate task list across every document in the manifest, open or
    /// closed, plus the project-scope op log. Behind a version-token cache
    /// (spec §9.5): repeated calls without intervening mutation reuse the
    /// same derivation.
    ///
    /// Closed documents ARE included: their tasks are derived from their op
    /// logs on disk, and the cache key (`currentAggregationKey`) folds every
    /// closed document's op-log file mtimes, so a closed piece's to-dos
    /// re-derive when any device's file for it changes. Pane-created
    /// project-wide tasks come from the project op log.
    public func listTasksAcrossProject(
        filter: TaskFilter
    ) -> [WriterTask] {
        ensureProjectOpLogLoaded()
        let key = currentAggregationKey()
        if _projectTasksCacheKey == key {
            return _projectTasksCache.filter(matches(filter))
        }
        return rebuildAggregationCache(key: key).filter(matches(filter))
    }

    // MARK: - Helpers

    private func currentAggregationKey() -> ProjectTasksCacheKey {
        let openSum = (documentStore?.allOpenDocuments() ?? [])
            .reduce(0) { $0 &+ $1.tasksVersion }
        // Fold closed-doc op log mtimes into the key so the cache
        // re-derives when a closed doc's tasks change (cross-Mac sync,
        // external edit, or a doc that was open earlier in the session
        // and has since been unloaded).
        var closedSum: Int = 0
        let openDocIds = Set((documentStore?.allOpenDocuments() ?? [])
            .map(\.docId))
        for item in Self.collectDocuments(in: manifest.structure) {
            if openDocIds.contains(item.id) { continue }
            // Per-device partitioning (ADR 0012): fold every op-log file's mtime
            // (legacy + per-device), not just `<docId>.jsonl`, so the cache
            // re-derives when any device's file for this doc changes.
            for opLogURL in OpLogStore.opLogFileURLs(forDocId: item.id, in: url) {
                if let attrs = try? FileManager.default.attributesOfItem(
                    atPath: opLogURL.path),
                   let mtime = attrs[.modificationDate] as? Date {
                    closedSum &+= Int(mtime.timeIntervalSince1970 * 1000)
                }
            }
        }
        return .init(
            perDocVersionSum: openSum &+ closedSum,
            projectLogVersion: _projectLogVersion)
    }

    @discardableResult
    private func rebuildAggregationCache(
        key: ProjectTasksCacheKey
    ) -> [WriterTask] {
        #if DEBUG
        _debugTasksRebuildCount &+= 1
        #endif

        var all: [WriterTask] = []

        // 1a. Open-doc tasks (every status, so the cached array can serve
        //     any follow-up filter without re-derive).
        let allStatuses = Set(TaskStatus.allCases)
        var openDocIds: Set<String> = []
        if let ds = documentStore {
            for doc in ds.allOpenDocuments() {
                openDocIds.insert(doc.docId)
                let docTasks = doc.tasks(
                    filter: TaskFilter(
                        scope: .document(docId: doc.docId),
                        statuses: allStatuses))
                all.append(contentsOf: docTasks)
            }
        }

        // 1b. Closed-doc tasks. Walk every document in the manifest that
        //     isn't currently open; derive its paragraphs from the op log
        //     (ADR 0018) without instantiating a full `Document` actor.
        //     This keeps the Tasks pane's Project scope honest — every
        //     chapter contributes, not just whatever's loaded in the
        //     editor right now.
        //
        //     Sync disk reads here are deliberate: the project-pane
        //     refresh shouldn't block on async actor initialization for
        //     every doc, and per-doc op logs are small. The aggregation
        //     cache key folds each closed doc's op-log mtime so we
        //     re-derive only when something on disk changes.
        // ONE trust resolution for the whole walk. `loadSyncMerged` resolves
        // its own when given none, and that is a verified read of the registry
        // folder — thirty chapters would be thirty of them.
        //
        // **A resolution that throws leaves this walk KEYLESS, and the fallback
        // has to be spelled** (whole-branch review, I2): a bare `try?` yields
        // nil, `loadSyncMerged` then resolves its own table per document, that
        // throws the same error again, and the `try?` below skips EVERY closed
        // chapter — so an unreadable registry record emptied the project pane's
        // closed-document tasks with nothing recorded anywhere. Keyless is P1's
        // behaviour exactly: this device's own seals verify and everything else
        // is unsigned history.
        //
        // **It stays on the main actor, and that is a decision** (P2b Task 10).
        // A resolve is a directory read plus a P256 verify per registry record,
        // and `TrustResolution`'s own note asks callers to run it off-main.
        // This one cannot be: the method is a synchronous `@MainActor`
        // accessor that every pane calls for a value, so moving the resolve
        // off-main means making the method `async`, and an `async` accessor
        // here is a redraw that arrives after the pane has already drawn —
        // the very shape tripwire 3 is about. The walk it heads is already a
        // main-actor synchronous disk read per closed document (see the note
        // above), so the resolve is a small fraction of a cost that is
        // deliberate and cached: the aggregation key folds every closed doc's
        // op-log mtime, so nothing here runs again until something moved.
        // One fallback for every reader (fix round 2, minor 2) — see
        // `TrustResolution.rememberedOrKeyless` for why `keyless` alone is the
        // wrong answer to an unreadable record.
        let trust = (try? TrustResolution.resolve(projectURL: url, identities: .current))
            ?? TrustResolution.rememberedOrKeyless(
                projectURL: url, identities: .current)
        let facts = DocumentClass.Facts(manifest)
        let documents = Self.collectDocuments(in: manifest.structure)
        let tokens = closedPieceTokens(
            documents.filter { !openDocIds.contains($0.id) && $0.path != nil }.map(\.id),
            among: documents, trust: trust, facts: facts)
        for item in documents {
            if openDocIds.contains(item.id) { continue }
            guard item.path != nil else { continue }
            // Derived from the op log (ADR 0018: the .md is derived, never
            // authoritative). Sync read is deliberate — see the function
            // header note on avoiding async actor init per doc — and it is
            // the read the annotation walk holds per piece (`closedPiece`),
            // so a piece whose files have not moved is read by neither walk.
            // RULING-54 lenient, reason recorded: the task pane skips an
            // unreadable closed doc; opening it refuses loudly.
            guard let read = closedPiece(item.id, token: tokens[item.id], trust: trust, facts: facts)
            else { continue }
            all.append(contentsOf: read.tasks)
        }

        // 2. Project-scope pane-created tasks.
        all.append(contentsOf: projectLevelTasks())

        _projectTasksCache = all
        _projectTasksCacheKey = key
        projectTasksVersion &+= 1
        return all
    }

    /// **One closed document's to-dos** (every status), from its merged ops
    /// and derived paragraphs — the task walk's rule, nonisolated so the
    /// tree's presence read (`ResolveChunkedWalk`) derives them off the main
    /// actor from the same read it takes the notes from.
    ///
    /// `maughamDeviceId: nil` — this projection reads and never writes, so
    /// the rebalance ops it would build are discarded. Nil builds none of
    /// them and applies the priorities anyway (M2); the id it used to default
    /// to is disk I/O for a value bound to `_`.
    nonisolated static func closedDocumentTasks(
        ops: [Op], paragraphs: [String: String], docId: String
    ) -> [WriterTask] {
        TaskDeriver.derive(ops: ops, paragraphs: paragraphs, docId: docId, maughamDeviceId: nil).0
    }

    /// **The Book's own to-dos** (every status): derived from the synthetic
    /// project op log directly. No paragraphs (this log never references
    /// any). A small in-memory derive.
    func projectLevelTasks() -> [WriterTask] {
        ensureProjectOpLogLoaded()
        return TaskDeriver.derive(
            ops: _projectOpLogMirror,
            paragraphs: [:],
            docId: Self.projectTasksDocId,
            maughamDeviceId: nil).0   // read-only projection (M2)
    }

    private func matches(_ filter: TaskFilter) -> (WriterTask) -> Bool {
        return { task in
            guard filter.statuses.contains(task.status) else { return false }
            switch filter.scope {
            case .document(let docId):
                return task.anchor?.docId == docId
            case .project:
                return true
            }
        }
    }

    /// Lowest priority across the project-scope op log's currently-derived
    /// tasks. New project pane tasks get `lowest + 1.0` so they land at the
    /// head of the list. Mirrors `Document.lowestPriorityForDoc`.
    private func lowestProjectTaskPriority() -> Double {
        let (projectTasks, _, _) = TaskDeriver.derive(
            ops: _projectOpLogMirror,
            paragraphs: [:],
            docId: Self.projectTasksDocId,
            maughamDeviceId: nil)   // read-only projection (M2)
        return projectTasks.map(\.priority).min() ?? 0.0
    }

    /// Lazily populate `_projectOpLogMirror` from disk the first time any
    /// project-task entry point is hit. After the first call the mirror is
    /// authoritative — disk writes are fire-and-forget but `JSONLAppendStore`
    /// dedupes by opId so we won't double-count on a future reload.
    private func ensureProjectOpLogLoaded() {
        guard !_projectOpLogLoaded else { return }
        _projectOpLogLoaded = true
        // Synchronous, partition-aware read (legacy + per-device files, and
        // each device's sealed segments alongside its live tail; ADR 0012 /
        // ADR 0016). Each tail is bounded at `segmentSealThreshold` by the
        // open sweep, so this reads a rotated history rather than one
        // ever-growing file; skipping NSFileCoordinator is acceptable for this
        // local-only synthetic log.
        // If iCloud coordination ever matters, route through the async
        // OpLogStore.load via a startup task instead.
        // RULING-54 lenient, reason recorded: the tiny synthetic project
        // task log falls back to empty — its pane has no error surface, and
        // nothing manuscript-shaped lives in it.
        _projectOpLogMirror = (try? OpLogStore.loadSyncMerged(
            forDocId: Self.projectTasksDocId, in: url)) ?? []
    }
}
