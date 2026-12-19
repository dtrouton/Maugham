import Foundation
import MaughamCore

extension Document {

    public func handleExternalDiskChange(diskMd: String) async throws {
        // A closed doc is husked + abandoned; it shouldn't receive presenter
        // callbacks (the DocumentStore removed the presenter and drained the
        // registry on close), but belt-guard so a stray one can't write a
        // spurious conflict backup against the empty husked `materialize()`.
        // A recovery doc refuses for a different reason: its `materialize()` is
        // a PARTIAL view, so the "diverged" backup it would write and the .md it
        // would then rewrite are both derived from an incomplete history.
        if rejectMutationIfNotWritable("handleExternalDiskChange") { return }
        // Echo guard: the change we ourselves wrote, or are writing — the
        // autosave writes off the main actor, so a callback can carry the
        // bytes in flight or the previous write's (`EchoState.isOurOwn`).
        guard !lastDiskEcho.isOurOwn(diskMd) else { return }
        // The on-disk file is the clean render (ADR 0019). If it already matches
        // what we would write, there is nothing to discard.
        let ourClean = MarkdownDisplayFilter.stripAnchors(materialize())
        guard diskMd != ourClean else { return }
        // External .md edits are never honored (hard invariant). Snapshot the
        // external bytes forensically under .maugham/conflicts/, then re-materialize
        // the op-log truth over them — the edit is discarded; the op log is
        // untouched. Cross-device sync is unaffected (it flows through the op-log
        // merge in handleExternalLogChange, not the .md).
        try Document.writeConflictBackup(
            forFileAt: url, docId: docId, text: diskMd, kind: "discarded")

        // F7 ping-pong damping. Count EVERY discard, a byte-identical
        // re-delivery included. Two Macs that judge a piece differently (one
        // holds lines the other applies; or a load on a Mac that renders
        // differently) each discard the other's `.md` and rewrite their own,
        // so after the first round every delivery is a REPEAT of bytes this
        // document has already seen — counting only distinct bytes never
        // reached the threshold and the pair traded rewrites without bound (P3
        // plan 3's whole-branch Critical). Skipping the rewrite for a repeat
        // instead is NOT the fix: the same outside edit, re-applied, would
        // then survive on disk, and outside `.md` edits are never honoured.
        // Once the count reaches `discardDampThreshold`, stop auto-rewriting:
        // the op log stays authoritative in memory and we keep snapshotting,
        // but we no longer bounce the `.md` back. Log once. A local edit
        // clears the counter (`noteLocalEdit`), re-arming rewriting.
        _discardCount += 1
        if _discardCount >= Document.discardDampThreshold {
            if !_discardDampLogged {
                _discardDampLogged = true
                documentLog.error(
                    "external-discard ping-pong damped for \(self.docId, privacy: .public) after \(self._discardCount, privacy: .public) discards — snapshotting only, no longer rewriting the .md until a local edit")
            }
            return
        }
        autosaveScheduler.schedule(())
        await autosaveScheduler.flush()
    }

    public func handleExternalLogChange() async throws {
        // A closed doc is husked + abandoned; belt-guard so a stray presenter
        // callback can't re-derive state from disk and RESURRECT the husk
        // (rebuilding paragraphs/sequence into a doc no reader observes).
        // A recovery doc refuses too: this path flushes and re-derives, and its
        // partial view must neither write nor silently become a fuller one
        // behind the reader's back — the real open is how a fixed file lands.
        if rejectMutationIfNotWritable("handleExternalLogChange") { return }
        // One merge at a time, and no burst while one runs (Task 1d): both
        // wait here. A close may have run meanwhile.
        await awaitNoMergeInFlight()
        if rejectMutationIfNotWritable("handleExternalLogChange") { return }
        beginMerge()
        defer { endMerge() }
        await externalLogChangeWillBegin?()
        // **Nothing is flushed before the merge** (Task 1d). Un-bursted typing
        // used to be flushed here, with the order as it was before the merge:
        // the newest line, so a paragraph another Mac had just added left the
        // text on every Mac. What is pending now stays in the buffer, is put
        // back over the merged state below with the order rebased on the
        // merged one, and is flushed at the end (E3a's promise, kept: nothing
        // un-bursted is discarded by a merge).
        // Reload the log file (OpLogStore.load dedupes by op_id and sorts).
        //
        // Through `loadDiagnosed`, because what this document is MADE OF can
        // change without a single new op arriving (signed op log P2b): a
        // stranger's file syncing in adds lines that are HELD, which produce no
        // op at all, so the echo guard below would return with `provenance`
        // still saying what the open-time load found. Everything downstream of
        // that — History's *N notes waiting*, the admission sheet's trigger —
        // would then be describing a folder that has moved on. It costs
        // nothing: `load` is `loadDiagnosed(...).ops`.
        //
        // Stamped BEFORE the echo guard, for the same reason.
        //
        // **And only when it CHANGED** (the review's Important 2). `Document`
        // is `@Observable` and `HistoryPane` reads `provenance` in `body`, so
        // an unconditional assignment here is an observable write on every
        // presenter callback — and this callback fires on THIS device's own
        // appends, which is the whole reason the echo guard below exists. With
        // the pane open, every typing burst invalidated it and recomputed the
        // document's whole merged history on the main actor (tripwire 3's
        // shape). `OpLogProvenance` is `Equatable`, so the guard costs one
        // comparison and removes the churn entirely.
        // P3a Task 6 fix round 1: re-collected, because a merge is how another
        // device's amendment ARRIVES — and an amendment with no recorded permit
        // falls back to today's, which is the reach-back this carry exists to
        // stop. Reassigned below only past the echo guard, so this Document's
        // own appends change nothing.
        let amendmentPermits = AmendmentPermits()
        let lineSigners = LineSigners()
        let loaded = try await opStore.loadDiagnosed(
            docId: docId, amendmentPermits: amendmentPermits,
            lineSigners: lineSigners)
        await mergeLoadDidReturnForTesting?()
        var ops = loaded.ops
        // A close that ran while the load was suspended (a burst or close
        // waits for this merge only so long, `mergeWaitBound`) leaves nothing
        // to merge into.
        if rejectMutationIfNotWritable("handleExternalLogChange") { return }
        // Shell p5 Task 1: taken BEFORE the echo guard, because a seal
        // arriving (this Document's own included) or a registry change applies
        // no new op and still changes whose a note is; where it did, the
        // marks keyed on `annotationsVersion` must redraw (fix round 1, I-2).
        if adoptSealReadings(lineSigners.resolved) { invalidateAnnotationsCache() }
        if provenance != loaded.provenance { provenance = loaded.provenance }
        let kept = loaded.provenance.ownLinesKeptInHistory
        if ownLinesKeptInHistory != kept { ownLinesKeptInHistory = kept }
        // P3b Task 7, for the same reason and with the same guard: her opening
        // of a new chapter ARRIVES through sync and produces no applied op.
        let started = amendmentPermits.whoStartedAPiece
        if startedAPiece != started { startedAPiece = started }
        let taken = amendmentPermits.whoKeptWritingInATakenPiece
        if keptWritingInATakenPiece != taken { keptWritingInATakenPiece = taken }
        // Echo guard: every op we ourselves appended is already in
        // _opLogMirror. If the disk log has no ops we haven't seen, this
        // is NSFilePresenter firing on our own write — bail out before
        // doing the destructive re-derivation that re-deriving sequence
        // from the log would entail. Without this, every addAnnotation /
        // typingBurst flush would trigger a presenter callback that
        // re-derived state from disk, clobbered sequence (when the legacy
        // op log doesn't capture sequence per burst), and triggered the
        // orphan sweep to mass-archive paragraph-anchored annotations.
        // **And ops can now LEAVE** (Denver's re-smoke, 2026-09-19). Every
        // caller before revocation only ever ADDED — a peer's op syncing in, an
        // admission letting a held span through — so "nothing new" was the same
        // question as "nothing changed", and answering it cheaply was the whole
        // point of the guard. A revocation is the first verb that takes applied
        // ops out: the registry narrows, the next classification refuses lines
        // it used to keep, and `loadDiagnosed` comes back SHORTER. With the old
        // guard `newOps` was empty, this returned, and the revoked device's
        // paragraph stayed on screen — in the draft, in `displayText`, in the
        // autosaved `.md` — until the project was closed and reopened. The
        // record was written and the `.lines` record filed, so everything the
        // writer could check said it had worked.
        //
        // Nothing below needs to change for it: the re-derivation is already a
        // REBUILD from the loaded ops (`deriveWithSequenceFallback` +
        // `reconcile`, then `_opLogMirror = ops`), not a merge into what is
        // held — with one exception: the lines THIS Document wrote while the
        // merge was in flight (`writtenDuringMerge`, #170 N2), which the load
        // may not have read, are never departures and are folded in. It only
        // had to be allowed to run. Retirement and a registry Restore narrow
        // trust the same way and arrive down the same path.
        let mirrorIds = Set(_opLogMirror.map(\.opId))
        let newOps = ops.filter { !mirrorIds.contains($0.opId) }
        // A line this Document wrote during the load, not yet in what it
        // read, is no departure (#170 N2): it is folded in below.
        let departed = mirrorIds.subtracting(ops.map(\.opId))
            .subtracting(writtenDuringMerge.map(\.opId))
        if newOps.isEmpty, departed.isEmpty {
            return
        }
        // Past the echo guard: this re-read APPLIED a change another hand
        // made. The one fact Option A's re-stamp keys on (ruling H, fix round
        // 2): a book author's claim on her piece can only arrive as a newly
        // applied op, never as an echo of her own burst.
        externalChangesApplied += 1

        // Re-derive from the merged log through the SAME path as
        // `Document.load` (E3c): `deriveWithSequenceFallback` + `reconcile`.
        // The durable guarantee is identity with load — whatever `Document.load`
        // would produce for these ops, the live merge produces. The old
        // hand-rolled empty-sequence-PRESERVE branch made the two diverge.
        // Two behaviors ride on that identity:
        //   1. `deriveWithSequenceFallback` synthesizes a sequence from
        //      first-appearance order for a legacy sequence-less log, where the
        //      bare `Deriver.derive` returns an empty sequence. This subsumes
        //      the old PRESERVE branch: it existed only to stop that empty derive
        //      from clobbering the sequence `Document.load` used to recover from
        //      the parsed `.md`, and ADR 0019 replaced that `.md`-recovery with
        //      this same fallback — so preserving is dead. (An explicit
        //      `sequence: []` op — writer deleted every paragraph — still derives
        //      to [] here exactly as in load; `reconcile` leaves paragraphs alone
        //      when the sequence is empty, matching load.)
        //   2. `reconcile` drops orphan paragraphs (ids the merged `sequence`
        //      no longer references but the deriver's accumulator still carries).
        //      Without it a live merge left orphans the load path trims, so the
        //      inline-task deriver surfaced phantom task rows until reopen.
        //
        // **Off the main actor** (final review F3, I1). A full derive of a
        // long step-2 log costs hundreds of milliseconds, so the merge's own
        // derives (the merged log; with lines departed, the log as it was with
        // them) run in ONE await here, over value copies, BEFORE the witnesses
        // are held and the pending buffer is read: nothing after that snapshot
        // awaits. The merge's base is the order this Document already holds
        // (`orderTakenIn`), not a third derive; the only full derive left on
        // the main actor is the burst's adoption, which must share a turn
        // with its forget (`adoptTheLogIfSettled`).
        let mirrorCount = _opLogMirror.count, mirrorLast = _opLogMirror.last?.opId
        let departedOps = _opLogMirror.filter { departed.contains($0.opId) }
        var (derived, orderWithDeparted) = await Document.deriveForMerge(
            ops: ops, departedOps: departedOps)
        await mergeDeriveDidReturnForTesting?()
        if rejectMutationIfNotWritable("handleExternalLogChange") { return }
        // A line written here during the await (an accept, a sweep's archive)
        // is in the mirror and not in what the departure derive saw.
        let mirrorMoved = _opLogMirror.count != mirrorCount || _opLogMirror.last?.opId != mirrorLast
        // **Nor in what the merge read** (#170 N2): a line this Document wrote
        // during the load or the derive (Accept and Revert wait for no merge
        // when there is no typing to save). Assigned without it, the mirror
        // and the order taken in would drop it, the screen would show the
        // words from before it, and the safety net would record its words as
        // having left the page. So it is folded into the merged log, and the
        // log re-derived here (rare: no suspension follows).
        let loadedIds = Set(ops.map(\.opId))
        let unread = writtenDuringMerge.filter { !loadedIds.contains($0.opId) }
        if !unread.isEmpty {
            ops = (ops + unread).sorted { $0.opId < $1.opId }
            mainActorDerivesForTesting += 1
            derived = Deriver.deriveWithSequenceFallback(ops: ops)
        }
        let state = Document.reconcile(derived: derived)
        let priorSequence = self.sequence
        // The safety net's "before" (RULING-69): the page as the writer reads
        // it, unsaved typing included. No suspension from here to its "after".
        let netBefore = pageForTheNet()
        // A paragraph the writer took out and has not written keeps the
        // witness it had before these lines arrived (#162, RULING-68).
        holdRemovalWitnesses()
        // **What the writer has not written yet** (typed before the merge, or
        // while it was suspended: the load, whose trust table resolves off the
        // main actor when the registry moved). Those changes are in the buffer,
        // the order and nowhere else, so they are put back over the merged
        // state here, with no suspension between the read of them and the
        // assignment, and flushed below. Newest wins; the order keeps both
        // hands' changes, so the burst that carries it does not drop a
        // paragraph the peer has just added.
        var typed = pending.snapshot()
        var paragraphs: [String: String]
        let sequence: [String]
        let underneath: [String: String]
        var copyStands = false
        var leftWithTheirLines: Set<String> = []
        // The writer's unsaved changes to paragraphs a holding join absorbed
        // (review I4): off the page from this merge, written by the next
        // burst and held by the fold, so the net reads them as held.
        var unsavedInAbsorbed: [Op.ParagraphChange] = []
        // In a step-2 log the deriver aliases a re-mint's copy onto the
        // original ids itself (`ReMintPlan`), so the copy never goes quiet.
        if !ops.contains(where: { $0.orderRule != nil }),
           Document.aReMintWentQuiet(
            mirror: _opLogMirror, merged: ops, mergedOrder: state.sequence),
           !typed.isEmpty || Document.anythingWrittenAfterTheBootstrap(_opLogMirror) {
            // **The writer's own re-minted copy stands** (Task 1d fix round,
            // C1). This Document's ids came from a bootstrap minted before the
            // real log arrived (iCloud gave this Mac the `.md` first, ADR 0019
            // F3), and that log's earlier bootstrap now wins, so the merged
            // order names none of them. The writer has typed in this copy, so
            // their order is kept and written below: the copy they wrote in
            // stays, and the original's ids leave (ADR 0019's accepted
            // degradation, content kept under new ids). A re-mint nobody wrote
            // in goes quiet, as F3 intends.
            sequence = priorSequence
            copyStands = true
            let mine = Set(priorSequence)
            underneath = derived.paragraphs.filter { mine.contains($0.key) }
            paragraphs = underneath
            markOrderingChanged()
        } else {
            // Their order changes are the live order's against the order the
            // log held as this Document last read or wrote it (its mirror): no
            // burst ran during the merge, so the mirror is the merge's base.
            // In a step-2 log that is the order this Document holds as the
            // log's (`orderTakenIn`: the load's or last merge's derive, moved
            // by every line it has written since), read through the aliases;
            // the same basis its removals are measured from. In a log with no
            // step-2 line, the order lines alone answer it cheaply.
            //
            // **Read through the aliases these lines make** (plan 5 Task 5,
            // design Part 4). When the history of a chapter this Mac re-minted
            // arrives, the copy's ids alias onto the originals the merged
            // order names. The screen, the order taken in and the unsaved
            // typing are all still under the copy's ids, so each is read as
            // the original it now means before the order is rebased: a
            // paragraph matched to an original takes the original's place,
            // with the writer's unsaved words, and its unsaved entry becomes
            // the original's (its `prior`, what the writer saw, kept for
            // Part 2's rule). Read raw, no live predecessor was found for it
            // and it went to the top of the chapter.
            let readAs = Document.copiesReadAsOriginals(
                live: priorSequence, typed: typed.map(\.paragraphId), taken: orderTakenIn,
                aliases: state.aliases)
            // **A copy the writer took out unsaved** (fix wave C1) is the
            // original's removal now, witnessed by what the writer saw: the
            // copy's words, never a newer version of the original the merge
            // brought, so that version stands and comes back at the owed
            // adoption (RULING-68). Unsaved typing in the deleted copy is not
            // carried onto the original: as the original's change it would
            // witness its own removal over the version the writer never saw.
            let onScreen = Set(priorSequence)
            for (copy, root) in readAs where !onScreen.contains(copy) {
                pending.forget(paragraphId: copy)
                if removalWitnesses[root] == nil, let witness = removalWitnesses[copy] {
                    removalWitnesses[root] = witness
                }
            }
            if !readAs.isEmpty {
                pending.rename(readAs)
                typed = pending.snapshot()
            }
            let live = Document.throughAliases(priorSequence, readAs)
            let base = _opLogMirror.contains(where: { $0.orderRule != nil })
                ? Document.throughAliases(orderTakenIn, aliases.merging(readAs) { known, _ in known })
                : Document.derivedOrder(_opLogMirror)
            // RULING-67 (Denver, 2026-12-02, "It leaves"): a paragraph that
            // left because its lines departed (a revocation, a retirement, a
            // registry Restore) leaves even where the writer typed in it,
            // however their typing and the departure interleaved. Their typing
            // is still flushed below, so it stays in the log. A paragraph a
            // peer merely DELETED and the writer typed in stays (RULING-20).
            var withDeparted = orderWithDeparted
            if !departedOps.isEmpty, mirrorMoved || !unread.isEmpty {
                // Rare: a departure and a line of this Mac's during the await.
                mainActorDerivesForTesting += 1
                withDeparted = Document.derivedOrder(
                    ops + _opLogMirror.filter { departed.contains($0.opId) })
            }
            leftWithTheirLines = departedOps.isEmpty ? [] : Set(withDeparted)
                .subtracting(state.sequence)
            // The writer's unsaved rearrangement is kept over the merged
            // order; its line will say it started from this base, an order
            // that stood (`arrangedFromOverride`, carry (a)).
            arrangedFromOverride = Document.rebasedLineBase(saved: arrangedFromOverride, taken: base, page: live)
            // A paragraph a holding join absorbed is not kept for the
            // writer's typing in it (review I4, RULING-75): the fold keeps it
            // absorbed whichever line sorts last, so kept it would stand on
            // this page beside the survivor showing its words until the
            // adoption took it, and cold never shows it. Its unsaved change
            // stays in the buffer and is written; the fold holds it as an
            // `AbsorbedVersion`.
            let absorbed = Set(typed.map(\.paragraphId).filter { state.homes.cause(of: $0) == .joined })
            unsavedInAbsorbed = typed.filter { absorbed.contains($0.paragraphId) }
            takenOffByAMerge.formUnion(absorbed)
            sequence = Document.rebasedOrder(
                base: base, live: live, merged: state.sequence,
                edited: Set(typed.map(\.paragraphId)).subtracting(leftWithTheirLines).subtracting(absorbed))
            underneath = state.paragraphs
            paragraphs = state.paragraphs
            if sequence != state.sequence {
                for id in Set(state.sequence).subtracting(sequence) {
                    paragraphs.removeValue(forKey: id)
                }
                markOrderingChanged()
            }
        }
        let inOrder = Set(sequence)
        for change in typed where inOrder.contains(change.paragraphId) {
            paragraphs[change.paragraphId] = change.next
        }
        pending.rebase(onto: underneath)
        self.paragraphs = paragraphs
        self.sequence = sequence
        publishedStateWillChangeForTesting?(&self.sequence)
        // External op-log changes (cross-Mac sync) can shrink sequence —
        // flag a sweep so any annotations on now-removed paragraphs get
        // auto-archived on the next burst.
        let removedFromLog = Set(priorSequence).subtracting(Set(self.sequence))
        if let reason = SweepReason.externalLog(removed: removedFromLog) {
            flagSweep(reason)
        }
        self.refoldMirror(ops)
        self.invalidateRestoreStandingMemo()
        // What the log now holds is the basis the writer's next line is
        // measured from: their deletions since are what it leaves out.
        takeIn(state, ops: newOps)
        // The copy standing is no deletion of the original's paragraphs: the
        // writer's next line (the first step-2 line here) leaves them to the
        // deriver's re-mint fold, which lands the copy on them.
        if copyStands { orderTakenIn = sequence; arrangedFromOverride = nil }
        // P3a Task 6 fix round 1: and the permits those ops' amendments were
        // written under, re-collected by the load above. A merge is how another
        // device's edit or withdrawal arrives, and the rule that judges it has
        // to be the one that was in force when it was written.
        self.annotationAmendments = Document.judgedAmendments(
            opStore: opStore, permits: amendmentPermits, docId: docId)
        self.invalidateRestoreStandingMemo()
        // Re-derive the sticky flag from the merged log: cross-Mac sync
        // could deliver annotation ops on a doc that previously had none.
        self._hasAnyAnnotationOps = ops.contains {
            Document.isAnnotationOpKind($0.kind)
        }
        invalidateAnnotationsCache()
        invalidateTasksCache()   // log merge may have added task ops

        // The safety net (RULING-69): the page now against the page before,
        // in the same turn. The lines are kept for the adoption this merge's
        // burst may owe, which is watched too.
        arrivedSinceAdoption = _adoptionOwed ? arrivedSinceAdoption + newOps : newOps
        departedSinceAdoption = _adoptionOwed
            ? (departedSinceAdoption.ids.union(leftWithTheirLines), departedSinceAdoption.lines + departedOps)
            : (leftWithTheirLines, departedOps)
        if let netBefore {
            watchTheNet(before: netBefore, arrived: newOps, ops: ops, departed: leftWithTheirLines,
                        departedLines: departedOps, absorbed: state.absorbedVersions,
                        unsavedInAbsorbed: unsavedInAbsorbed)
        }

        // M3 P2 Task 9 — the open half of the cross-device gap. A peer's note
        // merged into a document THIS window has open still reaches no surface
        // that isn't holding the document: the board's open-notes column and the
        // queue's project scope both count notes they never opened.
        //
        // Announced from HERE rather than from the presenter callback that got
        // us here, because this is the far side of the echo guard above:
        // `NSFilePresenter` fires on our own appends, so a post at the callback
        // would announce once per typing burst and put a project-wide walk on
        // the writer's keystrokes. Filtered to annotation ops for the same
        // reason — a peer's paragraph edit changes no count.
        if newOps.contains(where: { Document.isAnnotationOpKind($0.kind) }) {
            announceAnnotationsChanged()
        }

        // No conflict UI for log merge. Just publish the new state.
        //
        // E3(b) — preserve the writer's ⌘Z stack across a PURE-APPEND merge.
        // Publishing flows through `applyExternalText`, which does a wholesale
        // `textView.string = …` and clears the native typing-undo stack on every
        // buffer replace (ADR 0023 D1, the v0.16.0 ⌘Z-crash class) unless the
        // apply is flagged undo-coherent. Without this, a remote peer's op — even
        // one only appending a new paragraph elsewhere in the doc — wipes the
        // entire stack.
        //
        // The safe-to-preserve condition is a range-safety invariant, not a
        // paragraph-set one: a preserved native typing-undo action holds absolute
        // character ranges, so it only stays valid if every character offset it
        // could reference is unmoved — i.e. the NEW display text has the OLD
        // display text as a literal prefix. That admits an end-of-document append
        // and nothing else: a reorder or a MID-SEQUENCE insert shifts offsets
        // after the change point and would let a preserved action pop against text
        // that moved (the exact stale-range crash). `hasPrefix` is
        // necessary-and-sufficient; `removedFromLog.isEmpty` is kept as cheap
        // defense-in-depth (a removal can't grow a prefix, but the guard documents
        // intent and short-circuits). Compare the pre-recompute displayText to the
        // freshly recomputed one, then arm — the flag is a one-shot consumed by
        // the bound editor's LATER `EditorSurface.updateNSView` pass; any
        // non-pure-append merge leaves it false → the D1-consistent clear. The
        // caret-aware variant was declined by design (re-opens the v0.16 class).
        let oldDisplayText = self.displayText
        recomputeDisplayText()
        // A paragraph this page had taken out and the merge brought back (a
        // deletion an unseen edit stood down, now spent) is no append: the
        // kept undo would put the deleted words back beside the newer ones,
        // and ⌘Z of such a deletion changes nothing (the project owner's
        // ruling, 2026-12-14).
        // Known before this merge = a line this page already held gave it
        // words; a peer's new paragraph is no return.
        let cameBack = Set(self.sequence).subtracting(priorSequence).filter { id in
            ops.contains { op in
                mirrorIds.contains(op.opId) && op.changes.contains { $0.paragraphId == id }
            }
        }
        let pureAppend = removedFromLog.isEmpty && cameBack.isEmpty
            && self.displayText.hasPrefix(oldDisplayText)
        if pureAppend {
            _undoCoherentApplyPending = true
        }

        // **The derived `.md` follows the re-read** (P3 plan 3, carry C12,
        // ruling C12-1). This re-read applied somebody else's change — an op
        // syncing in, an admission letting a held span through, a revocation
        // taking one out — and until now nothing rendered it: the `.md`
        // stayed stale until the writer's next keystroke. Scheduled, never
        // performed: the same debounce a keystroke uses, and
        // `performAutosave`'s own guards (closed, recovery, `rendersToDisk`)
        // decide. Rendering is not a text write, so a Mac that may not write
        // this piece's words still renders the words the book holds.
        //
        // Its own write comes back as the presenter's `.otherProjectFile`
        // callback, and `handleExternalDiskChange`'s echo guard
        // (`lastDiskEcho.isOurOwn`) absorbs it.
        if rendersOnItsOwnAccount { autosaveScheduler.schedule(()) }

        // Sweep only when a paragraph genuinely disappeared (flagged above
        // by comparing priorSequence to the merged-state sequence). For
        // cross-Mac sync that only adds new ops without dropping paragraphs,
        // no sweep is needed — and avoiding it prevents the false-archive
        // cascade when sequence reconstruction differs from the live view.
        //
        // AFTER the display: the sweep's appends are awaits, and text typed
        // over a display the merge had not reached yet would read as the
        // writer undoing the peer's change.
        if let reason = _pendingSweep {
            if let gone = pendingSweepLessWhatStands(reason) {
                await sweepOrphanedAnnotations(reason: gone)
            }
            _pendingSweep = nil
        }
        // A return's reopen another Mac's later archive undid, or a crash
        // left unwritten, is completed by the Mac that brought it back.
        await reopenNotesOwedToReturns()
        reopenTasksOwedToReturns()

        // What was typed before and during the merge, in the log now, with the
        // order rebased above: the pending file an autosave wrote meanwhile has
        // the pre-merge basis, and a crash would load it as stale, without its
        // order. `emitBurst`, not `flushBurstNow`, which waits for this merge.
        if !pending.isEmpty() || _orderingChangedSinceLoad {
            // The adoption is owed from here: the burst runs it once it
            // settles (or leaves it owed), so one merge derives for it once.
            // Owed even where the merged log holds no step-2 line yet (final
            // review m1): this burst may write the first, and a re-minted
            // copy that stood must then land on its originals.
            // `adoptTheLogIfSettled` clears it where the log has none.
            _adoptionOwed = true
            try await emitBurst()
        } else {
            // Nothing unwritten: the screen IS the merged derive, so an
            // adoption owed from before is done (final review item 39), and
            // the net has judged these lines: a later adoption (an own line's
            // alias) is judged against the lines after it (fix wave M4).
            _adoptionOwed = false
            arrivedSinceAdoption = []
            departedSinceAdoption = ([], [])
        }
    }

    /// The merge's full derives, off the main actor (final review F3): the
    /// merged log, and with lines departed, the order of the log as it was
    /// with them (`leftWithTheirLines`).
    nonisolated static func deriveForMerge(
        ops: [Op], departedOps: [Op]
    ) async -> (Deriver.DerivedState, [String]) {
        await Task.detached(priority: .userInitiated) {
            let derived = Deriver.deriveWithSequenceFallback(ops: ops)
            let withDeparted = departedOps.isEmpty ? [] : Document.derivedOrder(ops + departedOps)
            return (derived, withDeparted)
        }.value
    }

    /// An order read through the re-mint aliases, a name repeated by the
    /// reading keeping its first place.
    nonisolated static func throughAliases(_ order: [String], _ aliases: [String: String]) -> [String] {
        guard !aliases.isEmpty else { return order }
        var seen: Set<String> = []
        return order.compactMap { id in
            let root = aliases[id] ?? id
            return seen.insert(root).inserted ? root : nil
        }
    }

    /// **The copies a merge reads as their originals** (pure; plan 5 Task 5):
    /// each copy id on the screen (`live`), in the unsaved typing (`typed`)
    /// or in the order taken in (`taken`) that the merged log aliases onto an
    /// original (`DerivedState.aliases`), mapped to it.
    ///
    /// **Only where the original is not already the writer's** (fix round 1).
    /// An original on the screen is the window in which a copy stands beside
    /// it until the burst's adoption (`adoptTheLogIfSettled`, a late alias of
    /// a "may appear twice" copy): the copy, on the screen or deleted from it
    /// with its typing unsaved, is a paragraph of its own there, and reading
    /// it as the original would put a deleted duplicate's words over the
    /// writer's typing in the original. An original with unsaved typing of
    /// its own is left to that typing likewise. And one id per original, the
    /// first in screen, typing, then taken-in order, so two copies never land
    /// on one original (the later keeps its own id). An unmatched copy is no
    /// alias, so it keeps its own id and the place the copy's order gives it.
    internal nonisolated static func copiesReadAsOriginals(
        live: [String], typed: [String], taken: [String], aliases: [String: String]
    ) -> [String: String] {
        guard !aliases.isEmpty else { return [:] }
        var claimed = Set(live).union(typed)
        var readAs: [String: String] = [:]
        for id in live + typed + taken where readAs[id] == nil {
            guard let root = aliases[id], root != id, claimed.insert(root).inserted else { continue }
            readAs[id] = root
        }
        return readAs
    }

    /// **The order after a merge, with the writer's own changes since `base`
    /// kept** (pure). The merged order, less what they deleted, plus what they
    /// made — and plus a paragraph the merge dropped while they were typing in
    /// it (`edited`) — each after its live predecessor. Where they reordered,
    /// the live order is the frame and the peer's new paragraphs are placed
    /// into it the same way. `merged` itself when they changed nothing.
    internal nonisolated static func rebasedOrder(
        base: [String], live: [String], merged: [String], edited: Set<String>
    ) -> [String] {
        let inBase = Set(base), inLive = Set(live), inMerged = Set(merged)
        let theirs = merged.filter { inLive.contains($0) || !inBase.contains($0) }
        let mine = live.filter {
            inMerged.contains($0) || !inBase.contains($0) || edited.contains($0)
        }
        let reordered = base.filter(inLive.contains) != live.filter(inBase.contains)
        var order = reordered ? mine : theirs
        var placed = Set(order)
        var after: String?
        for id in reordered ? theirs : mine {
            if placed.insert(id).inserted {
                let at = after.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                order.insert(id, at: at)
            }
            after = id
        }
        return order
    }

    /// **A re-mint the real log has made quiet** (ADR 0019 F3): this
    /// Document's order came from a bootstrap alone, the merged log holds an
    /// earlier bootstrap (first bootstrap wins), and the merged order names
    /// NONE of this copy's ids. The last clause is the signature (fix round
    /// 2): a bootstrap seeded from a `.md` that still carried its anchors
    /// reuses the original ids, and that copy loses nothing in the merge; it
    /// is only when every one of its ids is gone from the order that the
    /// writer's copy would leave the screen.
    internal nonisolated static func aReMintWentQuiet(
        mirror: [Op], merged: [Op], mergedOrder: [String]
    ) -> Bool {
        guard let own = mirror.filter({ $0.kind == .bootstrap }).map(\.opId).min(),
              !mirror.contains(where: { $0.kind != .bootstrap && $0.sequence != nil }),
              merged.contains(where: { $0.kind == .bootstrap && $0.opId < own })
        else { return false }
        let copy = Set(derivedOrder(mirror))
        return !copy.isEmpty && copy.isDisjoint(with: mergedOrder)
    }

    /// Whether the writer wrote manuscript text after the bootstrap: a line
    /// that moves the prose and is not the load's own anchor splice (which
    /// is housekeeping, `SynthesisSource.anchorSplice`). A recovered pending
    /// fold counts: it is the writer's typing from a crashed session.
    internal nonisolated static func anythingWrittenAfterTheBootstrap(_ mirror: [Op]) -> Bool {
        mirror.contains {
            $0.kind != .bootstrap && Deriver.appliesToManuscript($0.kind) && !$0.changes.isEmpty
                && $0.provenance?.synthesisSource != .anchorSplice
        }
    }

    /// **May a re-read or a load re-render the `.md` when nobody typed?**
    /// (P3 plan 3, carry C12.) Not while this document is HOLDING lines: a
    /// stranger's span, a piece-starter's text waiting to be claimed, a line
    /// this build cannot judge. Such a Mac's render omits words the Mac that
    /// wrote them renders, so it is a view waiting for a decision rather than
    /// a staler copy of the same bytes — and writing it would blank those
    /// words in the one human-readable copy iCloud carries (at worst, an
    /// EMPTY `.md` over the piece's only text). The decision that lets them
    /// in re-reads the document, which renders then. A keystroke on such a
    /// Mac still writes the `.md`, exactly as it did before this carry.
    internal var rendersOnItsOwnAccount: Bool {
        provenance?.hasPendingHistory != true
    }

    // MARK: - Conflict backups (forensic snapshots of discarded / diverged bytes)

    /// The `.maugham/conflicts/` directory for the project that contains `url`.
    /// Resolves the project root via `resolveProjectURL` — which walks UP to the
    /// manifest — so a Collection piece at `pieces/<NN>-<slug>/<file>.md` files
    /// its backups under the PROJECT root, not the piece folder (F8). A fixed
    /// two-level `deletingLastPathComponent` landed Collection backups in
    /// `pieces/.maugham/conflicts/` where nothing ever looks.
    static func conflictsDir(for url: URL) -> URL {
        resolveProjectURL(for: url).appendingPathComponent(".maugham/conflicts")
    }

    /// The newest K conflict backups to retain per doc; older ones are pruned on
    /// every successful write (F7 — an uncapped `.maugham/conflicts/` grew a
    /// backup on every ping-pong rewrite bounce).
    static let conflictBackupRetention = 20

    /// Writes `text` as a forensic backup of the manuscript file `url` under
    /// `<project>/.maugham/conflicts/<stem>-<docId>-<kind>-<stamp>.<ext>`,
    /// returning the URL written. The op log is untouched — this only preserves
    /// bytes about to be discarded (a while-open external edit) or that diverged
    /// from op-log truth while the app was closed (F4). Static so `Document.load`
    /// can call it before a `Document` instance exists.
    ///
    /// The filename carries `docId` (F7/Phase-3 correction) because two Collection
    /// pieces can share a file stem (`pieces/01/scene.md`, `pieces/02/scene.md`)
    /// yet land in the SAME project-scope conflicts dir — grouping retention and
    /// dedup on stem alone would cross-prune them. `MaughamSidecarPath` classifies
    /// on the `.maugham/conflicts/` prefix, not the filename, so the naming change
    /// is transparent to path routing.
    @discardableResult
    static func writeConflictBackup(
        forFileAt url: URL, docId: String, text: String, kind: String,
        at date: Date = Date()
    ) throws -> URL {
        // The doc id is synced and spelled into the name: one that could climb
        // out of `.maugham/conflicts/` writes nothing (tripwire 58).
        let fileId = try SafeRelativePath.requireDocId(docId)
        let conflictsDir = conflictsDir(for: url)
        try FileManager.default.createDirectory(
            at: conflictsDir, withIntermediateDirectories: true)
        let filename = url.lastPathComponent
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        let stamp = ISO8601DateFormatter.quarantineStamp(from: date)
        let base = "\(stem)-\(fileId)-\(kind)-\(stamp)"
        let backupName = ext.isEmpty ? base : "\(base).\(ext)"
        let backupURL = try SafeRelativePath.resolveFile(
            named: backupName, in: ".maugham/conflicts", under: resolveProjectURL(for: url))
        try text.data(using: .utf8)?.write(to: backupURL, options: [.atomic])
        // Stamp the backup's mtime with the logical snapshot time so retention
        // and dedup order by *when the divergence happened*, not by the atomic
        // rename's wall clock (which ties when several land in the same tick).
        try? FileManager.default.setAttributes(
            [.modificationDate: date], ofItemAtPath: backupURL.path)
        pruneConflictBackups(
            in: conflictsDir, forDocFileStem: stem, docId: docId, ext: ext,
            keeping: conflictBackupRetention)
        return backupURL
    }

    /// All conflict backups for the manuscript file `url` + `docId`, newest
    /// first (by mtime). Matched by the `<stem>-<docId>-` prefix — the trailing
    /// `-` keeps `docId` `d1` from matching `d10-…`, and the stem+docId pairing
    /// keeps two same-stem Collection pieces from colliding.
    private static func conflictBackups(
        in dir: URL, forDocFileStem stem: String, docId: String, ext: String
    ) -> [URL] {
        let prefix = "\(stem)-\(docId)-"
        let suffix = ext.isEmpty ? "" : ".\(ext)"
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []) else { return [] }
        let matches = entries.filter { entry in
            let name = entry.lastPathComponent
            // By name, never by the `hidden` flag (`DotfileScan`).
            guard !name.hasPrefix(".") else { return false }
            guard name.hasPrefix(prefix) else { return false }
            // An extensionless doc must not match a candidate that carries an
            // extension (e.g. `c1` should not dedup against `c1.md`).
            return suffix.isEmpty
                ? (name as NSString).pathExtension.isEmpty
                : name.hasSuffix(suffix)
        }
        return matches.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            return da > db
        }
    }

    /// The most-recently-written conflict backup for the manuscript file `url`
    /// + `docId` (any `kind`), or nil if none exists. Used to dedup repeated
    /// snapshots of an unchanged divergent file.
    static func newestConflictBackup(forFileAt url: URL, docId: String) -> URL? {
        let filename = url.lastPathComponent
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        return conflictBackups(
            in: conflictsDir(for: url), forDocFileStem: stem, docId: docId,
            ext: ext).first
    }

    /// Prunes the doc's conflict backups to the newest `keeping`, deleting the
    /// rest. Called after every write so the dir can't grow unbounded (F7).
    private static func pruneConflictBackups(
        in dir: URL, forDocFileStem stem: String, docId: String, ext: String,
        keeping: Int
    ) {
        let ordered = conflictBackups(
            in: dir, forDocFileStem: stem, docId: docId, ext: ext)
        guard ordered.count > keeping else { return }
        for stale in ordered[keeping...] {
            try? FileManager.default.removeItem(at: stale)
        }
    }
}
