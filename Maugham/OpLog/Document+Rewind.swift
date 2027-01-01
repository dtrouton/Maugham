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
    ///
    /// `afterTheLastWait`, the caller's own question, runs in the turn that
    /// derives and writes the restore: the flush below has waited for a merge
    /// in flight (or given up on one, `mergeWaitBound`), and nothing suspends
    /// from it to the restore line. A caller that must find the page as it
    /// left it asks there and throws, and nothing is written (#177 U1).
    public func restoreToOp(
        opId requestedOpId: String,
        synthesisSource: SynthesisSource = .rewind,
        answeredByTheUndo: Set<String> = [],
        afterTheLastWait: (@MainActor () throws -> Void)? = nil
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
        try afterTheLastWait?()

        // 1b. Resolve the target (RULING-27): a requested moment that is not
        //     in the log restores to the NEAREST SURVIVING MOMENT at-or-before
        //     it — never silently to the present, which is what the deriver's
        //     defensive full-fold fallback used to produce here (the
        //     M4-RW-003/008/022 silent no-op family). The result names the
        //     substitution so the caller can tell the writer and offer Revert.
        let (targetOpId, resolution) = resolveRestoreTarget(requestedOpId)

        // 2. Derive the current and target states from the in-memory mirror.
        let currentOps = _opLogMirror
        // An undo's leg (`.undoRewind`, a rewind's or a revert's ⌘Z) derives
        // the chapter now with the sequence fallback, as the target already
        // is (`derive(ops:upTo:)`): a legacy log's order is synthesised, never
        // read as empty (review I1).
        return try await restoreChapter(
            current: synthesisSource == .undoRewind
                ? Deriver.deriveWithSequenceFallback(ops: currentOps) : Deriver.derive(ops: currentOps),
            target: Deriver.derive(ops: currentOps, upTo: .atOp(opId: targetOpId, at: Date())),
            moment: targetOpId, act: synthesisSource == .undoRewind ? .undoRewind : .rewind(synthesisSource),
            resolution: resolution, answeredByTheUndo: answeredByTheUndo)
    }

    /// **A checkpoint revert of this chapter** (#163; Denver, 2026-12-11:
    /// "it restores the state and words as they were then"): the words, the
    /// order and which paragraphs are in it all return to the checkpoint's
    /// moment, `pointer` (the checkpoint's op for this document). One
    /// `.checkpointRestore` line, stamped `sourceCheckpoint: checkpointId`
    /// with no synthesis source (so `TaskDeriver` opens no rewind window),
    /// writes the words that differ, brings back each paragraph that left as
    /// itself (`restored`), stamps the order and takes out every paragraph
    /// written since through the one removal door (`applyRestore`). Then the
    /// notes travel as a rewind's do (`answerTheNotesAfterRestore`, RULING-25/
    /// 26/28/57), with the revert's own status lines
    /// (`Restore.travelStatusLines`, stamped with the checkpoint).
    ///
    /// The checkpoint's state is every line at or before `pointer`, derived
    /// with the sequence fallback (`deriveWithSequenceFallback`), and so is
    /// the chapter now: a log whose old lines carry no order still has one,
    /// and a revert never empties the chapter for want of it. A checkpoint
    /// state with no paragraphs over a chapter that has some is refused
    /// (`RevertRefused`), nothing written. Posture: the restore door
    /// (`requireRestorePermitted`), asked before the flush.
    ///
    /// The result's `revertCounts` is what the sheet previewed
    /// (`Restore.RevertCounts`), from the same two states this applied.
    /// `afterTheLastWait`: as `restoreToOp`'s.
    public func revertToCheckpoint(
        pointer: String, checkpointId: String,
        afterTheLastWait: (@MainActor () throws -> Void)? = nil
    ) async throws -> RewindRestoreResult {
        try requireWritable("revertToCheckpoint")
        try requireRestorePermitted()
        try await flushBurstNow()
        try afterTheLastWait?()
        let currentOps = _opLogMirror
        let then = currentOps.filter { $0.opId <= pointer }
        return try await restoreChapter(
            current: Deriver.deriveWithSequenceFallback(ops: currentOps),
            target: Deriver.deriveWithSequenceFallback(ops: then),
            moment: then.last?.opId ?? pointer, act: .checkpointRevert(checkpointId),
            resolution: .exact, answeredByTheUndo: [])
    }

    /// Whether a restore would empty a chapter that has paragraphs, and so is
    /// refused: a checkpoint revert only (the brief's rule; whether a
    /// checkpoint taken of a really empty chapter should be revertable is
    /// Denver's call). Never History's own rewind (any moment the writer
    /// scrubs to, the empty opening included), and never the ⌘Z of either:
    /// a chapter can really be empty, and ⌘Z back to it must work
    /// (re-review N1).
    static func refusesAsEmpty(
        act: RestoreAct, current: Deriver.DerivedState, target: Deriver.DerivedState
    ) -> Bool {
        switch act {
        case .checkpointRevert:
            return target.sequence.isEmpty && !current.sequence.isEmpty
        case .rewind, .undoRewind:
            return false
        }
    }

    /// A checkpoint revert refused before anything was written.
    struct RevertRefused: LocalizedError, Equatable {
        /// The checkpoint's state holds no paragraph while the chapter has
        /// some: applied, it would take every paragraph out.
        var errorDescription: String? { "the checkpoint holds none of its text, so nothing was changed" }
    }

    /// What one restore is, for the steps that differ by it.
    internal enum RestoreAct: Equatable {
        /// History's rewind (`.rewind`, or another source a caller stamps).
        case rewind(SynthesisSource)
        /// The compensating restore of a rewind's or a revert's ⌘Z: its
        /// notes are `registerRestoreUndo`'s choreography, never travel's.
        case undoRewind
        /// A checkpoint revert from History's *Revert here…*.
        case checkpointRevert(String)

        var synthesisSource: SynthesisSource? {
            switch self {
            case .rewind(let source): return source
            case .undoRewind: return .undoRewind
            case .checkpointRevert: return nil
            }
        }
        /// The notes travel (steps 8b and 9, and the reopen owed to a
        /// return): a rewind stamped `.rewind`, and a revert.
        var travels: Bool {
            switch self {
            case .rewind(let source): return source == .rewind
            case .undoRewind: return false
            case .checkpointRevert: return true
            }
        }
        var checkpointId: String? {
            if case .checkpointRevert(let id) = self { return id }
            return nil
        }
    }

    /// **The restore both a rewind and a revert run**, from `current` to
    /// `target` (the state at `moment`): the text, order and membership
    /// through `applyRestore`, then the notes (`answerTheNotesAfterRestore`).
    /// The callers have asked the doors and flushed.
    private func restoreChapter(
        current currentState: Deriver.DerivedState, target targetState: Deriver.DerivedState,
        moment targetOpId: String, act: RestoreAct,
        resolution: RewindRestoreResult.TargetResolution, answeredByTheUndo: Set<String>
    ) async throws -> RewindRestoreResult {
        try requireWritable("restoreChapter")
        let currentOps = _opLogMirror
        // A revert never empties a chapter: a checkpoint state with no
        // paragraphs over a page that has some is refused, nothing written
        // (#163). A ⌘Z back to a really empty chapter is not (N1).
        if Self.refusesAsEmpty(act: act, current: currentState, target: targetState) {
            throw RevertRefused()
        }
        var counts = act.checkpointId == nil
            ? nil : Restore.RevertCounts(from: currentState, to: targetState)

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
        // rewind-undo task dimension). A checkpoint revert opens none: its
        // restore op carries no `.rewind` stamp.
        let taskKinds: Set<OpKind> = [
            .taskCreate, .taskStatusChange, .taskPriorityChange,
            .taskParentChange, .taskBodyEdit, .taskArchive
        ]
        let targetIdx = currentOps.firstIndex(where: { $0.opId == targetOpId })
        let hasTaskOpsAfterTarget = act.checkpointId == nil && (targetIdx.map { idx in
            currentOps.dropFirst(idx + 1).contains { taskKinds.contains($0.kind) }
        } ?? false)

        // 3. Apply the restore via the shared helper. `applyRestore` handles
        //    the text-change case (paragraphs whose content differs and
        //    paragraphs present in target but not current) AND the pure-
        //    deletion case (sequence shrinks with no text delta). It returns
        //    the appended+stamped op, or nil when `target == current` both
        //    text- and sequence-wise (nothing was appended).
        let stampedOp: Op
        if let applied = try await applyRestore(
            target: targetState,
            sourceCheckpoint: act.checkpointId ?? targetOpId,
            synthesisSource: act.synthesisSource,
            current: currentState) {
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
            guard hasTaskOpsAfterTarget, let synthesisSource = act.synthesisSource else {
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
                    targetResolution: resolution,
                    revertCounts: counts)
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
        // Before the notes: answering them waits for a merge again.
        let paragraphsAfter = paragraphs, sequenceAfter = sequence

        let notes = try await answerTheNotesAfterRestore(
            act: act, currentOps: currentOps, current: currentState, target: targetState,
            moment: targetOpId, removedIds: removedIds, answeredByTheUndo: answeredByTheUndo)
        // The notes archived with the paragraphs taken out: the sweep's and
        // the stranded accepts' archives, each named (review M2).
        counts?.archived = notes.archivedIds.count

        var result = RewindRestoreResult(
            restoreOp: stampedOp,
            archivedAnnotationOpIds: notes.archivedIds,
            removedParagraphIds: removedIds,
            priorSequenceCount: priorCount,
            newSequenceCount: newCount,
            reopenedAnnotationOpIds: notes.reopenedIds,
            rewoundTaskOps: hasTaskOpsAfterTarget,
            travelReopenedAnnotationIds: notes.travelReopenedIds,
            travelReacceptedAnnotationIds: notes.travelReacceptedIds,
            returnedAcceptAnnotationIds: notes.returnedIds,
            strandedArchivedAnnotationIds: notes.strandedArchivedIds,
            targetResolution: resolution,
            revertCounts: counts,
            notReopenedCount: notes.notReopened,
            notReacceptedCount: notes.notReaccepted)
        result.paragraphsAfter = paragraphsAfter
        result.sequenceAfter = sequenceAfter
        return result
    }

    /// What `answerTheNotesAfterRestore` did, for the result.
    private struct RestoreNoteAnswers {
        var archivedIds: [String] = []
        var reopenedIds: [String] = []
        var strandedArchivedIds: [String] = []
        var returnedIds: [String] = []
        var travelReopenedIds: [String] = []
        var travelReacceptedIds: [String] = []
        /// A revert's status lines that would not write (named, never only
        /// logged: RULING-52); a rewind's throw instead.
        var notReopened = 0
        var notReaccepted = 0
    }

    /// **The notes after a restore: one step, a rewind's and a revert's**
    /// (#163; lifted out of `restoreToOp`, steps 7 to 9), so a revert's
    /// notes travel exactly as a rewind's do.
    ///
    /// - **7, the sweep.** Open notes on the paragraphs the restore took out
    ///   are archived, stamped `.rewind`, so a later return journey (9)
    ///   reads them as Maugham's and brings them back.
    /// - **8, stranded accepts** (RULING-28). A rewind answers every one
    ///   (`RewindImpact.strandedAccepts`); a revert those on paragraphs it
    ///   writes or removes (`strandedAccepts(_:writing:removing:)`). On a
    ///   paragraph that stays, a status-only reopen (a revert's is
    ///   `Restore.travelStatusLines`', stamped with the checkpoint); on one
    ///   taken out, an archive stamped `.rewind`.
    /// - **8b, returning accepts** (RULING-57, RULING-26), where the notes
    ///   travel (`RestoreAct.travels`): a status-only `.claudeAccept`.
    /// - **9, the return journey** (RULING-25), where the notes travel: a
    ///   note a `.rewind`-stamped archive put down, on a paragraph the
    ///   restore leaves standing, reopens or re-accepts by RULING-26.
    /// - **Then the reopen owed to a return** (`reopenNotesOwedToReturns`,
    ///   plan 1 Task 5), where the notes travel: a note THIS Mac's deletion
    ///   sweep archived (`.paragraphDeleted`) on a paragraph the restore
    ///   brought back. The two reopens never answer one archive: 9 answers
    ///   only a `.rewind` archive and the owed reopen only a
    ///   `.paragraphDeleted` one, each read off the note's latest honoured
    ///   lifecycle line, and each one's reopen ends the other's reading.
    private func answerTheNotesAfterRestore(
        act: RestoreAct, currentOps: [Op], current currentState: Deriver.DerivedState,
        target targetState: Deriver.DerivedState, moment targetOpId: String,
        removedIds: [String], answeredByTheUndo: Set<String>
    ) async throws -> RestoreNoteAnswers {
        var answers = RestoreNoteAnswers()
        let newIds = Set(targetState.sequence)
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
        answers.archivedIds = newlyAppended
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
        var strandedAcceptResolved = false
        //    A deleted (withdrawn) note still gets its op, but is not
        //    reported: the writer cannot see it, and the preview does not
        //    promise it.
        // One walk for step 8 and step 8b (`RewindImpact.travelStatusChanges`).
        let travel = RewindImpact.travelStatusChanges(
            in: currentOps, target: targetOpId, amendments: annotationAmendments,
            current: currentState, atTarget: targetState)
        let written = RewindImpact.paragraphsWritten(from: currentState, to: targetState)
        let stranded = act.checkpointId == nil
            ? RewindImpact.strandedAccepts(travel)
            : RewindImpact.strandedAccepts(travel, writing: written, removing: Set(removedIds))
        //    `answeredByTheUndo`: the notes the caller (`restoreToOpUndoable`'s
        //    undo) answers itself — the ones the rewind's own 8b returned and
        //    9 re-accepted — named one by one, never by class, so a note
        //    anything else accepted since (a peer's status-only accept) is
        //    still answered here.
        for note in stranded where !answeredByTheUndo.contains(note.annotationId) {
            let src = note.annotationId
            let paragraphSurvives = newIds.contains(note.paragraphId)
            let resolutionOp: Op
            if paragraphSurvives, let checkpointId = act.checkpointId {
                // A revert's reopen: stamped with the checkpoint, as the
                // picker wrote it before the revert moved here.
                resolutionOp = Restore.travelStatusLines(
                    [note], docId: docId, device: device, session: session,
                    sourceCheckpoint: checkpointId)[0]
            } else {
                resolutionOp = Op(
                    opId: ULID.generate(),
                    docId: docId, at: Date(),
                    device: device, session: session,
                    kind: paragraphSurvives ? .claudeAcceptRevert : .claudeArchive,
                    changes: [],
                    sequence: nil,
                    provenance: Op.Provenance(
                        sessionId: session,
                        sourceCheckpoint: act.checkpointId,
                        synthesisSource: .rewind,
                        sourceAnnotationId: src)
                ).markedStepTwo()
            }
            guard try await appendNoteAnswer(resolutionOp, failingSoftly: act.checkpointId != nil) else {
                if !note.isWithdrawn, paragraphSurvives { answers.notReopened += 1 }
                continue
            }
            strandedAcceptResolved = true
            if note.isWithdrawn {
                // logged, not reported
            } else if paragraphSurvives {
                answers.reopenedIds.append(src)
            } else {
                answers.archivedIds.append(resolutionOp.opId)
                answers.strandedArchivedIds.append(src)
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
        //    this loop's. Gated to travel, as step 9 is: the `.undoRewind`
        //    compensating restore's statuses are `restoreToOpUndoable`'s
        //    choreography, and it re-accepts step 8's reopens itself.
        if act.travels {
            for returning in RewindImpact.returningAccepts(travel, writing: written) {
                let reaccept: Op
                if let checkpointId = act.checkpointId {
                    reaccept = Restore.travelStatusLines(
                        [returning], docId: docId, device: device, session: session,
                        sourceCheckpoint: checkpointId)[0]
                } else {
                    reaccept = Op(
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
                }
                guard try await appendNoteAnswer(reaccept, failingSoftly: act.checkpointId != nil) else {
                    if !returning.isWithdrawn { answers.notReaccepted += 1 }
                    continue
                }
                strandedAcceptResolved = true
                // A deleted note gets its op, unreported — step 8's rule.
                if !returning.isWithdrawn { answers.returnedIds.append(returning.annotationId) }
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
        //    same `.rewind` provenance, opposite direction. Gated to travel:
        //    the `.undoRewind` compensating restore must not act here —
        //    undo's lifecycle choreography lives in `registerRestoreUndo`,
        //    and its backward leg re-archives these through the step-7 sweep
        //    without any bespoke work.
        //
        //    The accepted-then-archived case (the step-8 removed-paragraph
        //    branch) follows RULING-26: the status the annotation had AT THE
        //    TRAVELLED-TO MOMENT returns. Target at-or-after the accept → a
        //    status-only `.claudeAccept` (the rewind-undo's own instrument),
        //    because the restore already re-applied the text. Target after
        //    the paragraph existed but before the accept → reopen to `.open`,
        //    because the change was unapplied at that moment.
        if act.travels {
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
                    answers.travelReopenedIds.append(ann.id)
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
                        answers.travelReacceptedIds.append(ann.id)
                    } else {
                        try await appendLifecycleOp(
                            kind: .annotationReopen,
                            sourceAnnotationId: ann.id,
                            userResponse: nil,
                            synthesisSource: .rewind)
                        answers.travelReopenedIds.append(ann.id)
                    }
                }
            }
            // The notes this Mac's deletion sweep archived on a paragraph the
            // restore brought back (plan 1 Task 5), answered now rather than
            // at the next load or merge.
            await reopenNotesOwedToReturns()
        }
        reopenTasksOwedToReturns()
        return answers
    }

    /// Appends one of step 8's or 8b's status lines. A rewind's failure
    /// throws, as it always did; a revert's (`failingSoftly`) is logged and
    /// answered false, so the sheet names what did not land (RULING-52) and
    /// the rest still writes.
    private func appendNoteAnswer(_ op: Op, failingSoftly: Bool) async throws -> Bool {
        try requireWritable("appendNoteAnswer")
        guard failingSoftly else {
            try await opStore.append(op)
            appendToMirror(op)
            return true
        }
        do {
            try await opStore.append(op)
            appendToMirror(op)
            return true
        } catch {
            documentLog.error(
                "revertToCheckpoint: status line failed for note \(op.provenance?.sourceAnnotationId ?? "", privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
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
        synthesisSource: SynthesisSource?,
        current: Deriver.DerivedState? = nil
    ) async throws -> Op? {
        // Reached from `restoreToOp` (guarded above) and from the inline-task
        // archive undo. `nil` already means "no restore op was written", so
        // that is the honest refusal here — no new failure mode for callers.
        if rejectMutationIfNotWritable("applyRestore") { return nil }
        // The permit door again, for the caller that does not come through
        // `restoreToOp` (the inline-task archive undo): nothing is built or
        // appended where the table refuses a restore here.
        try requireRestorePermitted()
        // `current`: the state the caller derived (a checkpoint revert's,
        // with the sequence fallback, so a log whose old lines carry no order
        // still removes what the target lacks); else the plain fold.
        let currentState = current ?? Deriver.derive(ops: _opLogMirror)

        let buildResult = Restore.buildRestoreOp(
            current: currentState,
            target: target,
            scope: .document,
            docId: docId,
            device: device,
            session: session,
            sourceCheckpoint: sourceCheckpoint,
            synthesisSource: synthesisSource,
            lastSeen: { self.wordsLastSeen(of: $0) })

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
