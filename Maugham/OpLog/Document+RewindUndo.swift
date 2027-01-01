import AppKit
import MaughamCore

extension Document {

    /// `restoreToOp` wrapped in a single grouped ⌘Z action that reverses the
    /// WHOLE rewind: text back to the pre-restore tip, each D3-reopened accept
    /// re-accepted (status-only, preserving each original `userResponse`),
    /// each step-8b re-accept reopened, each step-9 re-accept re-archived,
    /// each sweep-archived annotation reopened, and each ACCEPTED suggestion
    /// step 8 archived with its paragraph returned to accepted (status-only,
    /// its original `userResponse`). Redo re-runs `restoreToOp` from
    /// scratch so it can never disagree with a fresh rewind: it finds that
    /// suggestion accepted and archives it again.
    ///
    /// Choreography follows the manuscript-text-apply pattern (accept /
    /// InlineToggleUndo): a restore replaces the editor buffer, which makes any
    /// stale native typing-undo actions unsound — so `removeAllActions` clears
    /// them first, `_undoCoherentApplyPending` keeps the flag-preserved apply
    /// from wiping the fresh registration, and the registration lands after the
    /// mutation (clear → mutate → register, contiguous).
    ///
    /// The compensating restore is stamped `.undoRewind`, NOT `.rewind`, so it
    /// is invisible to `TaskDeriver`'s rewind-window matcher — an undo must not
    /// open a fresh task-rewind window (that distinction is load-bearing).
    /// When the ORIGINAL rewind opened a task window (`result.rewoundTaskOps`),
    /// the undo instead CLOSES it: it appends a `.rewind`-flavored task marker
    /// keyed on the original rewind op (`appendTaskRewindCloser`) so the
    /// deriver's window moves past the previously-excluded task ops and they
    /// fold back in. This also gives the marker-only rewind (text unchanged,
    /// task ops rewound) a real undo instead of a do-nothing registration.
    @discardableResult
    public func restoreToOpUndoable(
        opId targetOpId: String, undoManager: UndoManager?
    ) async throws -> RewindRestoreResult {
        // The permit door FIRST (P3c whole-branch fix wave, C1): a refused
        // restore must cost the writer nothing, and the stack clear below
        // runs before `restoreToOp`'s own door would throw.
        try requireRestorePermitted()

        // RULING-37: an action that changes nothing costs nothing. Before the
        // destructive clear below, establish whether this restore would be a
        // genuine no-op — no text delta, no task window to move. The burst is
        // flushed first so the answer is computed against the live text
        // (restoreToOp re-flushes; flushBurstNow is idempotent), and the
        // clear→mutate→register contiguity for the REAL-change path is
        // untouched: the guard runs entirely before the clear, and a keystroke
        // landing during ITS await merely re-runs the derive inside
        // restoreToOp as before.
        try await flushBurstNow()
        // — capture BEFORE the restore, AFTER the flush (#174 R6) —
        // The flush waits for a merge in flight at the press; taken before it,
        // the tip predated that merge's lines, and the ⌘Z restored a prefix
        // without them: another device's words off the page for every device.
        // From here to the restore's derive nothing suspends: past its merge
        // wait the flush path never yields the main actor (its appends and
        // seal do not: `OpLogAppendNeverSuspendsTests`), so no merge and no
        // keystroke can begin before `restoreToOp`'s own flush, which then
        // finds no merge to wait for and nothing to write (review M3). That
        // holds on both arms below; were a suspension added to that path,
        // the no-op arm's restore could wait on a merge after this capture.
        // The pre-restore tip: undoing the rewind restores forward to here.
        let preTip = currentFoldBasis
        // Pre-restore paragraphs: tells the undo whether the original restore
        // changed text at all, so it can demand a real compensating restore op
        // when one is expected (and tolerate a nil one when it isn't — the
        // marker-only task-window rewind).
        let preParagraphs = paragraphs
        // The original userResponse per accepted suggestion, keyed by its
        // creation-op id — so the undo's status-only re-accept preserves the
        // writer's recorded reply across ⌘Z.
        var acceptResponses: [String: String?] = [:]
        for op in _opLogMirror where op.kind == .claudeAccept {
            if let src = op.provenance?.sourceAnnotationId {
                acceptResponses[src] = op.provenance?.userResponse
            }
        }
        var precomputedResult: RewindRestoreResult?
        if restoreWouldBeGenuineNoOp(targetOpId: targetOpId) {
            let r = try await restoreToOp(opId: targetOpId)
            if r.restoreOp == nil { return r }
            // The prediction and the restore disagreed (branch review: a
            // keystroke landing inside the await would do it; today none can,
            // as above, so this is defence). Register the undo below WITHOUT
            // the stack clear — clearing now could eat such a keystroke;
            // stale native actions above the registration are the lesser
            // harm than an unregistered restore.
            documentLog.error("restoreToOpUndoable: no-op prediction raced a keystroke — registering without the clear")
            precomputedResult = r
        }

        // D1: drop stale native typing actions BEFORE the buffer-replacing
        // restore (clear → mutate → register, contiguous — accept's ordering).
        // Skipped mid-undo/redo (NSUndoManager forbids removeAllActions there).
        if precomputedResult == nil, let um = undoManager, !um.isUndoing, !um.isRedoing {
            um.removeAllActions()
        }
        // D2: flag the apply undo-coherent so the editor's flag-preserved
        // buffer replace doesn't wipe the registration below.
        _undoCoherentApplyPending = true

        let result: RewindRestoreResult
        if let precomputedResult {
            result = precomputedResult
        } else {
            result = try await restoreToOp(opId: targetOpId)
        }
        // Nothing was appended (genuine no-op) — no state changed, so there is
        // nothing to reverse; skip the registration entirely. Note this is
        // NOT the marker-only rewind: a text-unchanged rewind past task ops
        // returns a non-nil marker restoreOp, and its undo has real work (it
        // reverses the task window below). `preTip` nil only on an empty log
        // (never here).
        guard result.restoreOp != nil, let preTip else { return result }
        registerRestoreUndo(
            result: result, preTip: preTip, preParagraphs: preParagraphs,
            acceptResponses: acceptResponses, undoManager: undoManager,
            actionName: "Restore from History",
            redo: { doc, undoManager in
                // Re-arm through the forward path, forwarding the LIVE manager
                // so ⌘Z/⇧⌘Z cycles indefinitely (never nil — the T3 dead-cycle
                // regression). A fresh restore, never a replay.
                do {
                    _ = try await doc.restoreToOpUndoable(
                        opId: targetOpId, undoManager: undoManager)
                } catch is PostureRefusal {
                    doc.declineUndo(.restoreNotPermitted)
                } catch {
                    documentLog.error("restoreToOpUndoable redo failed: \(error.localizedDescription, privacy: .public)")
                }
            })
        return result
    }

    /// **A checkpoint revert as one ⌘Z action** (#163): `revertToCheckpoint`
    /// with the rewind's undo (`registerRestoreUndo`): ⌘Z puts the chapter
    /// back as it was before the revert — words, order and which paragraphs
    /// are in it, through a compensating restore to the pre-revert tip — and
    /// answers the notes the revert answered; ⇧⌘Z reverts again from
    /// scratch. The same choreography as `restoreToOpUndoable`: the door
    /// first, then the flush, the stack clear, the revert and the
    /// registration, contiguous. `undoManager` nil (a closed piece, loaded
    /// for the revert and closed after it) registers nothing.
    ///
    /// **Lifecycle of the registered step** (the one short-lived state this
    /// adds): created here, once the revert's line has landed; ended by its
    /// ⌘Z (which registers the ⇧⌘Z), by the stack's next clear (another
    /// restore, an accept's apply) or by the window closing. A merge, a flush
    /// or `applyExternalText` meanwhile leaves it registered, and its ⌘Z then
    /// declines when the text is no longer what the revert left (the
    /// fire-time guard in `registerRestoreUndo`, said to the writer). A crash
    /// loses it with the stack; the revert itself is already in the log.
    @discardableResult
    public func revertToCheckpointUndoable(
        pointer: String, checkpointId: String, undoManager: UndoManager?
    ) async throws -> RewindRestoreResult {
        // Every door before the stack is touched (review M1): writability,
        // the restore door, and the refusal of an empty moment — a revert
        // that will not happen costs the stack nothing.
        try requireWritable("revertToCheckpointUndoable")
        try requireRestorePermitted()
        try await flushBurstNow()
        let preTip = currentFoldBasis
        let preParagraphs = paragraphs
        var acceptResponses: [String: String?] = [:]
        for op in _opLogMirror where op.kind == .claudeAccept {
            if let src = op.provenance?.sourceAnnotationId {
                acceptResponses[src] = op.provenance?.userResponse
            }
        }
        let now = Deriver.deriveWithSequenceFallback(ops: _opLogMirror)
        let then = Deriver.deriveWithSequenceFallback(ops: _opLogMirror.filter { $0.opId <= pointer })
        if Self.refusesAsEmpty(act: .checkpointRevert(checkpointId), current: now, target: then) {
            throw RevertRefused()
        }
        let wouldChange = !Restore.RevertCounts(from: now, to: then).isZero
        // RULING-37: a revert that changes nothing costs the stack nothing.
        if wouldChange, let um = undoManager, !um.isUndoing, !um.isRedoing {
            um.removeAllActions()
        }
        // The editor's flag-preserved buffer replace keeps the registration.
        if wouldChange, undoManager != nil { _undoCoherentApplyPending = true }
        let result = try await revertToCheckpoint(pointer: pointer, checkpointId: checkpointId)
        guard result.restoreOp != nil, let preTip else { return result }
        registerRestoreUndo(
            result: result, preTip: preTip, preParagraphs: preParagraphs,
            acceptResponses: acceptResponses, undoManager: undoManager,
            actionName: "Revert to Checkpoint",
            redo: { doc, undoManager in
                do {
                    _ = try await doc.revertToCheckpointUndoable(
                        pointer: pointer, checkpointId: checkpointId, undoManager: undoManager)
                } catch is PostureRefusal {
                    doc.declineUndo(.restoreNotPermitted)
                } catch {
                    documentLog.error("revertToCheckpointUndoable redo failed: \(error.localizedDescription, privacy: .public)")
                }
            })
        return result
    }

    /// **The undo of a restore** — a rewind's (`restoreToOpUndoable`) and a
    /// checkpoint revert's (`revertToCheckpointUndoable`): one grouped ⌘Z
    /// that restores forward to `preTip` (stamped `.undoRewind`) and answers
    /// each note the restore answered, from `result`; `redo` re-runs the
    /// forward act from scratch.
    private func registerRestoreUndo(
        result: RewindRestoreResult, preTip: String, preParagraphs: [String: String],
        acceptResponses: [String: String?], undoManager: UndoManager?, actionName: String,
        redo: @escaping @MainActor (Document, UndoManager?) async -> Void
    ) {
        guard let originalRestoreOp = result.restoreOp else { return }
        // The task dimension: a `.rewind`-stamped restore whose rewound range
        // contained task ops opened a `TaskDeriver` rewind window that
        // excludes them. The compensating `.undoRewind` restore is invisible
        // to TaskDeriver (correct — an undo must not open a NEW window), but
        // nothing would close the ORIGINAL one — so after ⌘Z, text and
        // annotations returned while pane-task ops rewound past the target
        // stayed excluded. The undo therefore ALSO appends a `.rewind`-
        // flavored task marker whose `sourceCheckpoint` is THIS restore op's
        // id: the deriver keys its window on that newer marker, whose target
        // position (the original rewind op) lies AFTER the previously-excluded
        // task ops, so they fold back in. Redo re-runs `restoreToOp` from
        // scratch, whose fresh `.rewind` marker re-excludes them.
        let hadTaskWindow = result.rewoundTaskOps
        let originalRewindOpId = originalRestoreOp.opId

        // — capture AFTER the restore (for the fire-time guard + the undo work) —
        let postParagraphs = paragraphs
        // And the order (M1, plan 2a Task 6): a peer's move merged since is
        // the document changing as surely as their words.
        let postSequence = sequence
        let restoreChangedText = preParagraphs != postParagraphs
        // Creation ids of accepts the restore reopened (status → .open) on
        // SURVIVING paragraphs: the undo re-accepts these status-only.
        let reopened = result.reopenedAnnotationOpIds
        // Creation ids of suggestions the restore returned to accepted (step
        // 8b, RULING-57/26): the undo reopens these status-only, over the
        // reverted text the compensating restore puts back.
        let returned = result.returnedAcceptAnnotationIds
        // Creation ids of archived accepts the return journey re-accepted
        // (step 9, RULING-26): the undo takes their paragraph away again, so
        // it re-archives them.
        let travelReaccepted = result.travelReacceptedAnnotationIds
        // `archivedAnnotationOpIds` are appended `claudeArchive` OP ids; resolve
        // each back to its annotation (creation) id so the undo can reopen it.
        let sweepArchivedAnnotationIds: [String] = result.archivedAnnotationOpIds.compactMap { aid in
            _opLogMirror.first(where: { $0.opId == aid })?.provenance?.sourceAnnotationId
        }
        // Of those, the ones that were ACCEPTED when step 8 archived them
        // (the stranded-accept archive): the undo returns these accepted.
        let strandedArchived = Set(result.strandedArchivedAnnotationIds)

        OpUndoRegistrar.register(
            undoManager, actionName: actionName, target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                // Compensating restore FORWARD to the pre-rewind tip, stamped
                // `.undoRewind` so it never opens a task-rewind window.
                //
                // Gate the lifecycle compensations on this restore SUCCEEDING
                // (inline-archive-sibling shape): a swallowed throw here used
                // to fall through to the status-only re-accepts below, leaving
                // the stranded-accept state (annotation derives `.accepted`
                // while its applied text stays rewound) on a plain I/O failure.
                let compensating: RewindRestoreResult
                do {
                    // The notes this undo answers below (the rewind's 8b
                    // returns and 9 re-accepts) are left out of the
                    // compensating restore's step 8, so each gets one line.
                    compensating = try await doc.restoreToOp(
                        opId: preTip, synthesisSource: .undoRewind,
                        answeredByTheUndo: Set(returned).union(travelReaccepted),
                        afterTheLastWait: {
                            // Fire-time guard: the live text must still equal
                            // the post-restore state. Native typing actions
                            // above us already unwound; anything else, a
                            // cross-device merge, means decline (History
                            // Rewind is the tool for that tangle), never
                            // clobber. Asked here, after the restore's own
                            // flush: asked before it, a merge in flight at
                            // the press landed inside the flush's wait, and
                            // the restore to `preTip` took its words off the
                            // page for every device (#177 U1). A merge the
                            // flush gave up on has lines this mirror does not
                            // hold, so it declines too.
                            guard doc.mergesInFlight == 0, doc.paragraphs == postParagraphs,
                                  doc.sequence == postSequence else { throw DriftedSinceTheRestore() }
                            // Buffer swap runs mid-undo: the clear is both
                            // forbidden and unnecessary here (accept's
                            // revert-from-⌘Z precedent). Flag keeps the
                            // apply's fresh registration alive. Never before
                            // the wait: the merge's own apply would spend it
                            // and keep a stack its text has moved under.
                            doc._undoCoherentApplyPending = true
                        })
                } catch is DriftedSinceTheRestore {
                    // RULING-7 / M4-RW-026. The decline is correct and stays;
                    // what was wrong is that only the log heard it, while the
                    // writer pressed ⌘Z on a menu item reading "Undo Restore
                    // from History" and got silence. Name the real cause and
                    // point at the tool that CAN get them back, because
                    // declining is not the same as being unable to help.
                    documentLog.error("restoreToOpUndoable undo: text drifted since restore, or a merge is still in flight — ignoring")
                    doc.notifyWriter(
                        "Couldn't undo the restore — the document has changed since. History Rewind can take you back.")
                    return
                } catch is PostureRefusal {
                    // Registered while this Mac could write here; a demotion
                    // has landed since. Said, never swallowed (Task 5's rule).
                    doc.declineUndo(.restoreNotPermitted)
                    return
                } catch {
                    documentLog.error("restoreToOpUndoable undo: compensating restore failed (\(error.localizedDescription, privacy: .public)) — declining before any lifecycle re-accept")
                    // The flush or the restore's line would not write: said,
                    // unless the line landed (a note's answer behind it
                    // failed) or the piece has closed since.
                    let landed = doc._opLogMirror.contains {
                        $0.opId > originalRewindOpId && $0.kind == .checkpointRestore
                            && $0.provenance?.synthesisSource == .undoRewind
                    }
                    if !landed, !(error is DocumentNotWritableError) {
                        // No apply comes for the guard's flag to keep.
                        if doc.paragraphs == postParagraphs, doc.sequence == postSequence {
                            doc._undoCoherentApplyPending = false
                        }
                        doc.notifyWriter("Couldn't undo the restore — the change couldn't be saved.")
                    }
                    return
                }
                if restoreChangedText && compensating.restoreOp == nil {
                    // The original rewind changed text, so its undo MUST have
                    // appended a restore op; nil means the log/derive no longer
                    // matches the capture — decline before half-applying.
                    documentLog.error("restoreToOpUndoable undo: compensating restore appended nothing despite an expected text delta — declining before any lifecycle re-accept")
                    return
                }
                // Close the original task-rewind window (see the capture-site
                // comment): the previously-excluded task ops fold back into
                // the derive. Gated on restore success like the re-accepts —
                // a task window closed over un-restored text would be its own
                // partial compound.
                if hadTaskWindow {
                    do {
                        try await doc.appendTaskRewindCloser(
                            originalRewindOpId: originalRewindOpId)
                    } catch {
                        documentLog.error("restoreToOpUndoable undo: to-do window closer append failed (\(error.localizedDescription, privacy: .public)) — project to-dos stay rewound")
                    }
                }
                // Re-accept each reopened suggestion status-only (empty changes;
                // the restore above already carries the text), preserving the
                // original userResponse. Append failures are loud (never silent
                // `try?` — a dropped re-accept leaves a reopened row whose text
                // is already re-applied).
                for src in reopened {
                    do {
                        try await doc.appendLifecycleOp(
                            kind: .claudeAccept,
                            sourceAnnotationId: src,
                            userResponse: acceptResponses[src] ?? nil,
                            synthesisSource: .undoRewind)
                    } catch {
                        documentLog.error("restoreToOpUndoable undo: status-only re-accept failed for \(src, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                }
                // Reopen each suggestion step 8b returned to accepted — the
                // mirror of the re-accepts above, the same loud failure.
                for src in returned {
                    do {
                        try await doc.appendLifecycleOp(
                            kind: .claudeAcceptRevert,
                            sourceAnnotationId: src,
                            userResponse: nil,
                            synthesisSource: .undoRewind)
                    } catch {
                        documentLog.error("restoreToOpUndoable undo: status-only reopen failed for \(src, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                }
                // Re-archive each note step 9 re-accepted: its paragraph is
                // gone again, as when step 8 first archived it. Stamped
                // `.rewind`, as the compensating restore's own sweep archives
                // are, so a later forward travel's step 9 reads it as
                // Maugham's and returns it again (M4-RW-035).
                for src in travelReaccepted {
                    do {
                        try await doc.appendLifecycleOp(
                            kind: .claudeArchive,
                            sourceAnnotationId: src,
                            userResponse: nil,
                            synthesisSource: .rewind)
                    } catch {
                        documentLog.error("restoreToOpUndoable undo: re-archive failed for \(src, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                }
                // Return each archived annotation to the status the rewind
                // took it from (its paragraph is back). A note that was
                // ACCEPTED (step 8's stranded-accept archive) is accepted
                // again, status-only — the restore above put its text back —
                // with its original reply, exactly as `reopened` above: left
                // open it would sit over its own applied text, and a later
                // Accept could splice it a second time. A note that was OPEN
                // (the step-7 sweep) is reopened.
                for src in sweepArchivedAnnotationIds {
                    if strandedArchived.contains(src) {
                        do {
                            try await doc.appendLifecycleOp(
                                kind: .claudeAccept,
                                sourceAnnotationId: src,
                                userResponse: acceptResponses[src] ?? nil,
                                synthesisSource: .undoRewind)
                        } catch {
                            documentLog.error("restoreToOpUndoable undo: status-only re-accept failed for archived \(src, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        }
                        continue
                    }
                    do { try await doc.reopenAnnotation(id: src) }
                    catch {
                        documentLog.error("restoreToOpUndoable undo: reopen failed for sweep-archived \(src, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    }
                }
            },
            redo: { [weak undoManager] doc in
                await redo(doc, undoManager)
            })
    }

    /// A restore's ⌘Z found the page other than the restore left it, or a
    /// merge still in flight: nothing is written.
    private struct DriftedSinceTheRestore: Error {}

    /// Append the `.rewind`-flavored task marker that CLOSES the task-rewind
    /// window an earlier restore opened. `TaskDeriver` keys its window on the
    /// LAST `.rewind`-stamped `.checkpointRestore`; this marker's
    /// `sourceCheckpoint` is the ORIGINAL rewind op's id, so the new window is
    /// (original rewind op, this marker) — which contains no task ops, while
    /// everything up to and including the original rewind op (the previously-
    /// excluded task ops among it) folds back into the derive's prefix.
    ///
    /// Text-inert by construction: empty `changes`, nil `sequence` — the text
    /// `Deriver` folds nothing from it, on this device or after a cross-Mac
    /// merge. Append-only (nothing is truncated; the excluded ops were always
    /// in the log — this only moves the deriver's window).
    internal func appendTaskRewindCloser(originalRewindOpId: String) async throws {
        if rejectMutationIfNotWritable("appendTaskRewindCloser") { return }
        let marker = Op(
            opId: ULID.generate(),
            docId: docId, at: Date(),
            device: device, session: session,
            kind: .checkpointRestore,
            changes: [], sequence: nil,
            provenance: .init(
                sourceCheckpoint: originalRewindOpId,
                synthesisSource: .rewind)
        ).markedStepTwo()
        try await opStore.append(marker)
        appendToMirror(marker)
        invalidateTasksCache()
    }
}
