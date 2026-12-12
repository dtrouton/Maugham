import Foundation
import MaughamCore

extension Document {

    /// Restore this document to the state it had immediately after the op
    /// with id `targetOpId` was applied. Appends a `.checkpointRestore` op
    /// with `provenance.synthesisSource = .rewind` and
    /// `provenance.sourceCheckpoint = targetOpId` (the field is overloaded
    /// for rewinds — its value is a past op_id rather than a checkpoint_id
    /// when `synthesisSource == .rewind`).
    ///
    /// Flushes any pending typing burst first so a mid-typing rewind doesn't
    /// lose the in-flight characters from the forensic log. Updates the
    /// in-memory paragraph map, sequence, and displayText to match the
    /// target state. Flags an orphan-annotation sweep with cause `.rewind`
    /// for any paragraph ids that disappeared, then flushes again so the
    /// sweep emits its `.claudeArchive` ops before this method returns.
    ///
    /// Returns a `RewindRestoreResult` carrying the restore op, the archive
    /// op ids the sweep produced, and the prior/new sequence counts so
    /// callers (the rewind modal) can render an impact summary without
    /// rummaging through the op log post-hoc.
    ///
    /// `synthesisSource` stamps the restore op's provenance. It defaults to
    /// `.rewind` — the value every existing caller (the History-Rewind modal,
    /// `TaskRewindTests`) relies on and the value `TaskDeriver` keys its
    /// rewind-window matcher on. The undo of a rewind (`restoreToOpUndoable`'s
    /// compensating restore) passes `.undoRewind` so that its restore op is
    /// deliberately INVISIBLE to `TaskDeriver` — an undo must not open a fresh
    /// task-rewind window. This parameter threads onto the restore op ONLY (the
    /// `applyRestore` call and the task-marker fallback); the orphan sweep and
    /// the stranded-accept resolution keep their fixed `.rewind` semantics.
    public func restoreToOp(
        opId requestedOpId: String,
        synthesisSource: SynthesisSource = .rewind,
        answeredByTheUndo: Set<String> = []
    ) async throws -> RewindRestoreResult {
        // Rewind REWRITES the manuscript and stamps a restore op. It owes the
        // caller a result, so it throws rather than returning a fabricated one
        // — and a recovery view is exactly where a rewind would be most
        // damaging, since its target state is derived from a partial history.
        try requireWritable("restoreToOp")
        // 0. The permit door (P3c whole-branch fix wave, C1), BEFORE the flush
        //    and before any op: a restore rewrites every paragraph that
        //    differs, and a line this device's hand may not write here is one
        //    every read sets aside — a whole chapter snapping back.
        try requireRestorePermitted()
        // 1. Flush any pending burst so the rewind boundary is clean.
        try await flushBurstNow()

        // 1b. Resolve the target (RULING-27): a requested moment that is not
        //     in the log restores to the NEAREST SURVIVING MOMENT at-or-before
        //     it — never silently to the present, which is what the deriver's
        //     defensive full-fold fallback used to produce here (the
        //     M4-RW-003/008/022 silent no-op family). The result names the
        //     substitution so the caller can tell the writer and offer Revert.
        let (targetOpId, resolution) = resolveRestoreTarget(requestedOpId)

        // 2. Derive the current and target states from the in-memory mirror.
        let currentOps = _opLogMirror
        let currentState = Deriver.derive(ops: currentOps)
        let targetState = Deriver.derive(
            ops: currentOps,
            upTo: .atOp(opId: targetOpId, at: Date()))

        let priorCount = currentState.sequence.count
        let newCount = targetState.sequence.count
        let priorIds = Set(currentState.sequence)
        let newIds = Set(targetState.sequence)
        let removedIds = Array(priorIds.subtracting(newIds))

        // Whether the range being rewound past contains task-lifecycle ops —
        // i.e. whether a `.rewind`-stamped restore will open a `TaskDeriver`
        // rewind window. Computed up front (not just in the marker branch)
        // because the RESULT reports it either way: `restoreToOpUndoable`
        // needs it to know its undo must close the window again (fix: the
        // rewind-undo task dimension).
        let taskKinds: Set<OpKind> = [
            .taskCreate, .taskStatusChange, .taskPriorityChange,
            .taskParentChange, .taskBodyEdit, .taskArchive
        ]
        let targetIdx = currentOps.firstIndex(where: { $0.opId == targetOpId })
        let hasTaskOpsAfterTarget = targetIdx.map { idx in
            currentOps.dropFirst(idx + 1).contains { taskKinds.contains($0.kind) }
        } ?? false

        // 3. Apply the restore via the shared helper. `applyRestore` handles
        //    the text-change case (paragraphs whose content differs and
        //    paragraphs present in target but not current) AND the pure-
        //    deletion case (sequence shrinks with no text delta). It returns
        //    the appended+stamped op, or nil when `target == current` both
        //    text- and sequence-wise (nothing was appended).
        let stampedOp: Op
        if let applied = try await applyRestore(
            target: targetState,
            sourceCheckpoint: targetOpId,
            synthesisSource: synthesisSource) {
            stampedOp = applied
        } else {
            // `target == current` manuscript-wise. Check whether any task-
            // lifecycle ops lie after `targetOpId`. If so, we still need to
            // append a `.checkpointRestore` marker so `TaskDeriver` can detect
            // the rewind boundary and exclude those task ops from derivation.
            // Without this marker, the task cache would continue to reflect the
            // post-boundary task ops even though the user rewound past them.
            // This marker branch is rewind-specific (it hinges on op position,
            // which `applyRestore` doesn't know about), so it mirrors the
            // helper's stamp→append→fold tail inline rather than extending it.
            guard hasTaskOpsAfterTarget else {
                // Genuine no-op: no manuscript change, no task ops to rewind.
                // `restoreOp == nil` signals "log was not extended."
                return RewindRestoreResult(
                    restoreOp: nil,
                    archivedAnnotationOpIds: [],
                    removedParagraphIds: [],
                    priorSequenceCount: priorCount,
                    newSequenceCount: newCount,
                    reopenedAnnotationOpIds: [],
                    rewoundTaskOps: false,
                    targetResolution: resolution)
            }

            // Emit a task-rewind marker checkpoint_restore with empty changes,
            // stamped with the (unchanged) target sequence so `TaskDeriver` can
            // slice at this boundary.
            let markerOp = Op(
                opId: ULID.generate(),
                docId: docId, at: Date(),
                device: device, session: session,
                kind: .checkpointRestore,
                changes: [],
                sequence: targetState.sequence,
                provenance: .init(
                    sourceCheckpoint: targetOpId,
                    synthesisSource: synthesisSource)
            ).markedStepTwo()
            try await opStore.append(markerOp)
            appendToMirror(markerOp)
            self.paragraphs = targetState.paragraphs
            self.sequence = targetState.sequence
            recomputeDisplayText()
            invalidateAnnotationsCache()
            invalidateTasksCache()
            autosaveScheduler.schedule(())
            stampedOp = markerOp
        }

        // 7. Flag a sweep with cause = .rewind for removed paragraphs and
        //    flush again so the sweep runs synchronously inside this call.
        //    The sweep only emits claude_archive ops for OPEN annotations
        //    anchored to ids in `removedIds`; annotations on surviving
        //    paragraphs are untouched. Capture the op count before/after
        //    so the returned `archivedAnnotationOpIds` reflects exactly
        //    what this restore caused (and nothing the merging path
        //    accumulated incidentally).
        //
        //    Gate on `_hasAnyAnnotationOps`: when the doc has never had
        //    an annotation, `flushBurstNow` skips the entire annotation
        //    block (including the `_pendingSweep = nil` reset), so any
        //    `_pendingSweep` we'd set here would linger until the user's
        //    first annotation triggered the gate — at which point the
        //    sweep would archive against a stale removed-set captured
        //    from a long-past restore. ULID collisions are astronomically
        //    unlikely but the leak is structural. Don't flag what
        //    `flushBurstNow` won't drain.
        if !removedIds.isEmpty, _hasAnyAnnotationOps,
           let reason = SweepReason.rewind(removed: Set(removedIds)) {
            flagSweep(reason)
        }
        let beforeFlushCount = _opLogMirror.count
        try await flushBurstNow()
        let newlyAppended = _opLogMirror.dropFirst(beforeFlushCount)
        var archivedIds = newlyAppended
            .filter { op in
                op.kind == .claudeArchive
                    && op.provenance?.synthesisSource == .rewind
            }
            .map(\.opId)

        // 8. Resolve accepts stranded past the rewind target. The restore
        //    derived from the log PREFIX, so text applied by any claudeAccept
        //    AFTER `targetOpId` is already reverted — but the accept op itself
        //    survives (append-only), so the annotation would still derive
        //    `.accepted` while its change no longer exists. For each accept
        //    `RewindImpact.strandedAccepts` names (the writer's later answer —
        //    a stet, a reject, a reopen — stands; #128 item 3):
        //
        //    - paragraph SURVIVES the rewind → append a changes-free
        //      claudeAcceptRevert (status-only reopen: the restore op already
        //      carries the text) so the suggestion is actionable again.
        //    - paragraph was REMOVED by the rewind → append a claudeArchive
        //      instead (the removed-paragraph convention the step-7 sweep
        //      establishes — reopening would leave an open annotation on a
        //      nonexistent paragraph that the next sweep would archive
        //      anyway). The sweep itself can't cover this: it only archives
        //      OPEN annotations, and this one derives `.accepted`.
        var reopenedIds: [String] = []
        // The accepted notes this step archives (paragraph removed): the
        // undo returns these accepted, where a sweep-archived note reopens.
        var strandedArchivedIds: [String] = []
        var strandedAcceptResolved = false
        //    A deleted (withdrawn) note still gets its op, but is not
        //    reported: the writer cannot see it, and the preview does not
        //    promise it.
        // One walk for step 8 and step 8b (`RewindImpact.travelStatusChanges`).
        let travel = RewindImpact.travelStatusChanges(
            in: currentOps, target: targetOpId, amendments: annotationAmendments,
            current: currentState, atTarget: targetState)
        //    `answeredByTheUndo`: the notes the caller (`restoreToOpUndoable`'s
        //    undo) answers itself — the ones the rewind's own 8b returned and
        //    9 re-accepted — named one by one, never by class, so a note
        //    anything else accepted since (a peer's status-only accept) is
        //    still answered here.
        for stranded in RewindImpact.strandedAccepts(travel)
        where !answeredByTheUndo.contains(stranded.annotationId) {
            let src = stranded.annotationId
            let paragraphSurvives = newIds.contains(stranded.paragraphId)
            let resolutionOp = Op(
                opId: ULID.generate(),
                docId: docId, at: Date(),
                device: device, session: session,
                kind: paragraphSurvives ? .claudeAcceptRevert : .claudeArchive,
                changes: [],
                sequence: nil,
                provenance: Op.Provenance(
                    sessionId: session,
                    synthesisSource: .rewind,
                    sourceAnnotationId: src)
            ).markedStepTwo()
            try await opStore.append(resolutionOp)
            appendToMirror(resolutionOp)
            strandedAcceptResolved = true
            if stranded.isWithdrawn {
                // logged, not reported
            } else if paragraphSurvives {
                reopenedIds.append(src)
            } else {
                archivedIds.append(resolutionOp.opId)
                strandedArchivedIds.append(src)
            }
        }
        // 8b. Step 8's mirror (RULING-57; RULING-26 for travel's own
        //    revert): a suggestion accepted at the target whose change was
        //    taken out since — the writer's Revert, a rewind's or revert's
        //    status-only reopen, the return journey's before-accept reopen —
        //    is open over text this restore writes back. A status-only
        //    `.claudeAccept` (RULING-26's instrument) returns the status it
        //    had at the target. One rule with step 8
        //    (`RewindImpact.travelStatusChanges`), so the preview's count is
        //    this loop's. Gated to `.rewind`, as step 9 is: the `.undoRewind`
        //    compensating restore's statuses are `restoreToOpUndoable`'s
        //    choreography, and it re-accepts step 8's reopens itself.
        var returnedIds: [String] = []
        if synthesisSource == .rewind {
            for returning in RewindImpact.returningAccepts(
                travel,
                writing: RewindImpact.paragraphsWritten(from: currentState, to: targetState)) {
                let reaccept = Op(
                    opId: ULID.generate(),
                    docId: docId, at: Date(),
                    device: device, session: session,
                    kind: .claudeAccept,
                    changes: [],
                    sequence: nil,
                    provenance: Op.Provenance(
                        sessionId: session,
                        synthesisSource: .rewind,
                        sourceAnnotationId: returning.annotationId,
                        userResponse: returning.userResponse)
                ).markedStepTwo()
                try await opStore.append(reaccept)
                appendToMirror(reaccept)
                strandedAcceptResolved = true
                // A deleted note gets its op, unreported — step 8's rule.
                if !returning.isWithdrawn { returnedIds.append(returning.annotationId) }
            }
        }
        if strandedAcceptResolved {
            _hasAnyAnnotationOps = true
            invalidateAnnotationsCache()
        }

        // 9. The return journey (RULING-25: symmetric travel). An annotation
        //    Maugham itself archived during a rewind — latest lifecycle op is
        //    a `.rewind`-stamped `.claudeArchive`, from an OPEN status —
        //    reopens when a restore lands on a state where its paragraph
        //    exists. Mirrors the step-7 sweep exactly: same append mechanism,
        //    same `.rewind` provenance, opposite direction. Gated to `.rewind`
        //    restores: the `.undoRewind` compensating restore must not act
        //    here — undo's lifecycle choreography lives in
        //    `restoreToOpUndoable`, and its backward leg re-archives these
        //    through the step-7 sweep without any bespoke work.
        //
        //    The accepted-then-archived case (the step-8 removed-paragraph
        //    branch) follows RULING-26: the status the annotation had AT THE
        //    TRAVELLED-TO MOMENT returns. Target at-or-after the accept → a
        //    status-only `.claudeAccept` (the rewind-undo's own instrument),
        //    because the restore already re-applied the text. Target after
        //    the paragraph existed but before the accept → reopen to `.open`,
        //    because the change was unapplied at that moment.
        var travelReopenedIds: [String] = []
        var travelReacceptedIds: [String] = []
        if synthesisSource == .rewind {
            // The deriver's own lifecycle rule (`AnnotationDeriver
            // .isHonouredLifecycleOp`),
            // asked for rather than restated: this set and `RewindImpact`'s
            // each held a literal copy of it until M3 P2, and the two have to
            // agree — the preview promises what this loop then does.
            // Honoured ops only (ruling P): a reopen the deriver does not
            // honour never happened as far as the status goes, so it must not
            // be read as the `beforeArchive` the return journey turns on.
            var lifecycleBySource: [String: [Op]] = [:]
            let amendments = annotationAmendments
            for op in _opLogMirror
            where AnnotationDeriver.isHonouredLifecycleOp(op, amendments: amendments) {
                if let src = op.provenance?.sourceAnnotationId {
                    lifecycleBySource[src, default: []].append(op)
                }
            }
            let heldAtTarget = RewindImpact.acceptsHeld(
                at: targetOpId, in: _opLogMirror, amendments: amendments)
            let archived = annotations(filter: AnnotationFilter(statuses: [.archived]))
            for ann in archived.sorted(by: { $0.id < $1.id }) {
                guard let pid = ann.paragraphId, newIds.contains(pid) else { continue }
                let lifecycle = (lifecycleBySource[ann.id] ?? [])
                    .sorted { $0.opId < $1.opId }
                guard let last = lifecycle.last,
                      last.kind == .claudeArchive,
                      last.provenance?.synthesisSource == .rewind else { continue }
                let beforeArchive = lifecycle.dropLast().last
                let wasOpen = beforeArchive == nil
                    || beforeArchive?.kind == .claudeAcceptRevert
                    || beforeArchive?.kind == .annotationReopen
                if wasOpen {
                    try await appendLifecycleOp(
                        kind: .annotationReopen,
                        sourceAnnotationId: ann.id,
                        userResponse: nil,
                        synthesisSource: .rewind)
                    travelReopenedIds.append(ann.id)
                } else if beforeArchive?.kind == .claudeAccept {
                    // RULING-26: the status the travelled-to moment held, by
                    // the one travel rule (`RewindImpact.acceptsHeld`): any
                    // accept there, a guarded one included, re-accepts with
                    // its reply; none reopens.
                    if let held = heldAtTarget[ann.id] {
                        try await appendLifecycleOp(
                            kind: .claudeAccept,
                            sourceAnnotationId: ann.id,
                            userResponse: held.provenance?.userResponse,
                            synthesisSource: .rewind)
                        travelReacceptedIds.append(ann.id)
                    } else {
                        try await appendLifecycleOp(
                            kind: .annotationReopen,
                            sourceAnnotationId: ann.id,
                            userResponse: nil,
                            synthesisSource: .rewind)
                        travelReopenedIds.append(ann.id)
                    }
                }
            }
        }

        return RewindRestoreResult(
            restoreOp: stampedOp,
            archivedAnnotationOpIds: archivedIds,
            removedParagraphIds: removedIds,
            priorSequenceCount: priorCount,
            newSequenceCount: newCount,
            reopenedAnnotationOpIds: reopenedIds,
            rewoundTaskOps: hasTaskOpsAfterTarget,
            travelReopenedAnnotationIds: travelReopenedIds,
            travelReacceptedAnnotationIds: travelReacceptedIds,
            returnedAcceptAnnotationIds: returnedIds,
            strandedArchivedAnnotationIds: strandedArchivedIds,
            targetResolution: resolution)
    }

    /// **The restore door** (P3c whole-branch fix wave, C1): throw
    /// `PostureRefusal` unless this device's own hand may write a
    /// `.checkpointRestore` here. `Permit.group(of:)` classes a restore as
    /// manuscript text, so a reviewer, an author of other pieces and the
    /// assistant are all refused — the same stamp every other door reads,
    /// re-stamped on every trust change. History and the rewind window HIDE the
    /// verbs that reach this (`RewindWindow.offersRestore`); this is what stands
    /// behind them for a stale sheet, a registered ⌘Z, or a demotion that
    /// landed while the sheet was open.
    internal func requireRestorePermitted() throws {
        guard localWritePermit.allows(.op(.checkpointRestore)) == .yes else {
            throw PostureRefusal(kind: .checkpointRestore, leftAsItWas: "the text")
        }
    }

    /// Resolve a requested restore target against the log (RULING-27): the
    /// requested id itself when present; otherwise the NEAREST SURVIVING
    /// MOMENT — the greatest opId at-or-before the request (ULID order is the
    /// timeline), falling back to the earliest op when the request sorts
    /// before everything. An empty log resolves to the request itself, which
    /// the deriver folds to the (empty) present exactly as before.
    internal func resolveRestoreTarget(
        _ requestedOpId: String
    ) -> (opId: String, resolution: RewindRestoreResult.TargetResolution) {
        let ops = _opLogMirror
        if ops.contains(where: { $0.opId == requestedOpId }) {
            return (requestedOpId, .exact)
        }
        guard let nearest = ops.last(where: { $0.opId <= requestedOpId }) ?? ops.first else {
            return (requestedOpId, .exact)
        }
        return (nearest.opId,
                .nearest(requested: requestedOpId, restoredTo: nearest.opId))
    }

    /// True when a restore to `targetOpId` would change neither the text nor
    /// the task window — RULING-37's precondition: an action that changes
    /// nothing costs nothing, so `restoreToOpUndoable` skips its undo-stack
    /// clear entirely. An UNKNOWN target also answers true today (it derives
    /// as the present), so a vanished moment no longer costs the stack either;
    /// its silent-success half remains RULING-27's territory.
    internal func restoreWouldBeGenuineNoOp(targetOpId requestedOpId: String) -> Bool {
        // Resolve exactly as restoreToOp will (RULING-27), or a vanished
        // mid-history target would read as "derives to the present, no-op"
        // here while the actual restore then moves text without the undo
        // clear+registration ever having run.
        let (targetOpId, _) = resolveRestoreTarget(requestedOpId)
        let ops = _opLogMirror
        let current = Deriver.derive(ops: ops)
        let target = Deriver.derive(ops: ops, upTo: .atOp(opId: targetOpId, at: Date()))
        guard current.paragraphs == target.paragraphs,
              current.sequence == target.sequence else { return false }
        let taskKinds: Set<OpKind> = [
            .taskCreate, .taskStatusChange, .taskPriorityChange,
            .taskParentChange, .taskBodyEdit, .taskArchive
        ]
        let targetIdx = ops.firstIndex(where: { $0.opId == targetOpId })
        let hasTaskOpsAfterTarget = targetIdx.map { idx in
            ops.dropFirst(idx + 1).contains { taskKinds.contains($0.kind) }
        } ?? false
        return !hasTaskOpsAfterTarget
    }

    /// Fold the document to `target` by appending a `.checkpointRestore` op
    /// and updating the in-memory derived state — the shared append/fold core
    /// of `restoreToOp`, reused by compound undos that must rebuild document
    /// state (e.g. inline-task archive undo restoring the spliced paragraph).
    ///
    /// Builds the restore op via `Restore.buildRestoreOp` (which correctly
    /// re-inserts paragraphs present in `target` but absent from the current
    /// derived state — the deleted-paragraph case), with a pure-deletion
    /// fallback when only the sequence shrank. Stamps the op with
    /// `target.sequence` so cross-Mac merge sees the ordering change, appends
    /// it to the store + mirror, folds `paragraphs`/`sequence`, recomputes
    /// `displayText`, and invalidates the annotation + task caches.
    ///
    /// Returns the stamped op, or `nil` when `target` matches the current
    /// derived state both text- and sequence-wise (nothing appended, no state
    /// change) — the caller decides whether that case still warrants a marker.
    ///
    /// Derives the current state from `_opLogMirror` on each call (cheap at
    /// user-action frequency); callers must have flushed any pending burst so
    /// the mirror reflects the live paragraph text.
    internal func applyRestore(
        target: Deriver.DerivedState,
        sourceCheckpoint: String,
        synthesisSource: SynthesisSource
    ) async throws -> Op? {
        // Reached from `restoreToOp` (guarded above) and from the inline-task
        // archive undo. `nil` already means "no restore op was written", so
        // that is the honest refusal here — no new failure mode for callers.
        if rejectMutationIfNotWritable("applyRestore") { return nil }
        // The permit door again, for the caller that does not come through
        // `restoreToOp` (the inline-task archive undo): nothing is built or
        // appended where the table refuses a restore here.
        try requireRestorePermitted()
        let currentState = Deriver.derive(ops: _opLogMirror)

        let buildResult = Restore.buildRestoreOp(
            current: currentState,
            target: target,
            scope: .document,
            docId: docId,
            device: device,
            session: session,
            sourceCheckpoint: sourceCheckpoint,
            synthesisSource: synthesisSource)

        let baseOp: Op
        if let built = buildResult {
            baseOp = built
        } else if currentState.sequence != target.sequence {
            // Pure-deletion restore: no paragraph-text change, only a sequence
            // shrink. Emit a checkpoint_restore with empty `changes` so the
            // stamped `sequence` below carries the delta.
            baseOp = Op(
                opId: ULID.generate(),
                docId: docId, at: Date(),
                device: device, session: session,
                kind: .checkpointRestore,
                changes: [],
                sequence: nil,
                provenance: .init(
                    sourceCheckpoint: sourceCheckpoint,
                    synthesisSource: synthesisSource))
        } else {
            // Target matches current both text- and sequence-wise: nothing to
            // append. Signal "log was not extended."
            return nil
        }

        // Stamp the post-restore sequence on the op so cross-Mac merge sees the
        // ordering change. (Deriver folds `op.sequence` whenever it's non-nil.)
        // Every field of the built line is kept (its `restored` marks among
        // them), and each paragraph the target lacks is removed, witnessed by
        // the change the log held as its latest (#162, spec rule 1): a peer's
        // paragraph the rewind took out comes back only for words it never saw.
        // Through the one removal door (final review F1): a target naming a
        // re-minted copy keeps the original it means, and an unmatched copy's
        // removal is that id alone (fix wave I1).
        let removed = Document.removals(
            leavingOut: target.sequence, changes: baseOp.changes, opId: baseOp.opId,
            basis: currentState.sequence, latestChange: currentState.latestChange,
            aliases: currentState.aliases, heldWitnesses: [:],
            exact: Set(currentState.unmatchedCopies.map(\.paragraphId)))
        let stampedOp = baseOp.withSequence(target.sequence).markedStepTwo(removed: removed)
        try await opStore.append(stampedOp)
        appendToMirror(stampedOp)

        // Update in-memory derived state to match the target.
        self.paragraphs = target.paragraphs
        self.sequence = target.sequence
        recomputeDisplayText()

        // The restore op is a manuscript mutation; refresh the annotation cache
        // (priorText snapshots may no longer match) and the task cache (inline
        // tasks are derived from paragraph text).
        invalidateAnnotationsCache()
        invalidateTasksCache()

        // Schedule an autosave so the .md on disk reflects the restore.
        autosaveScheduler.schedule(())

        return stampedOp
    }
}
