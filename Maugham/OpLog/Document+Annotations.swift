import Foundation
import MaughamCore

/// Thrown by `Document.acceptAnnotation` when the accept must be refused.
/// RULING-5: a suggestion whose quoted phrase can no longer be found in the
/// writer's paragraph MUST NOT be applied — it is refused, the writer is told
/// why, and they may ask again. The pane catches this and says so; a caller
/// that swallows it silently is an M5-AN-050 regression.
public enum AnnotationAcceptError: Error, Equatable {
    case suggestionAnchorLost
    /// Applied once and its paragraph has changed since
    /// (`SuggestionSplice.AcceptPlan.changedSinceApplied`). Told the same way.
    case suggestionChangedSinceApplied
    /// The paragraph the suggestion was left on was joined into another,
    /// split, or taken out by a guess since, and the splice would land
    /// anywhere but one exact occurrence of its span
    /// (`SuggestionSplice.AcceptPlan.reshaped`, C1). Told with
    /// `SuggestionSplice.reshapedSentence`.
    case suggestionParagraphReshaped(SuggestionSplice.Reshaped)
    /// The paragraph the press would write changed while the press saved the
    /// writer's unsaved typing first (`flushBurstNow` waits for a merge in
    /// flight): another device's words arrived that the writer never had on
    /// the screen. Nothing is written but the typing; the pane shows its
    /// "changed since" confirm, and a second press acts on the merged text
    /// (told-not-silent plan 4, whole-branch review C1).
    case paragraphChangedDuringThePress
}

/// Thrown by `Document.revertAcceptedAnnotation` when it writes nothing over
/// an accepted suggestion: the pane says it (`ResolveNoteVerbs.revert`), a ⌘Z
/// or ⇧⌘Z declines with it (`refusingLoudly`); never swallowed.
public enum AnnotationRevertError: Error, Equatable, LocalizedError {
    /// The accepted paragraph was joined into another, split, or guessed
    /// away since the accept, or the paragraphs the accept made were changed
    /// (`SuggestionSplice.RevertTarget.reshaped`, #173 R3): the writer's own
    /// words would leave the page with the revert.
    case paragraphReshaped(SuggestionSplice.Reshaped)
    /// The accepted paragraph has left the text (`RevertTarget.gone`).
    case paragraphGone

    public var errorDescription: String? {
        switch self {
        case .paragraphReshaped(let why): return SuggestionSplice.revertRefusedSentence(why)
        case .paragraphGone: return SuggestionSplice.revertGoneSentence()
        }
    }

    /// The decline a refused ⌘Z or ⇧⌘Z reports, in `UndoDecline`'s order.
    var undoDecline: Document.UndoDecline {
        switch self {
        case .paragraphReshaped(.joined): return .revertJoined
        case .paragraphReshaped(.split): return .revertSplit
        case .paragraphReshaped(.guessed): return .revertGuessed
        case .paragraphReshaped(.changed): return .revertChanged
        case .paragraphGone: return .revertGone
        }
    }
}

extension Document {

    internal static func isAnnotationOpKind(_ kind: OpKind) -> Bool {
        switch kind {
        case .claudeComment, .claudeSuggestion, .claudeQuery, .claudeCraftNote,
             .claudeAccept, .claudeReject, .claudeArchive, .claudeAcceptRevert,
             .annotationEdit, .annotationWithdraw, .annotationReopen,
             .annotationStet, .annotationTriage:
            return true
        default:
            return false
        }
    }

    // MARK: - Annotation read API

    public func annotations(
        filter: AnnotationFilter = AnnotationFilter()
    ) -> [Annotation] {
        if !_annotationsCacheValid {
            rebuildAnnotationsCache()
        }
        // `AnnotationFilter.matches` rather than three inline lines: the
        // project-wide snapshot (M3 P2) is derived unfiltered and its readers
        // apply the same filter, so the predicate is shared substrate.
        return _annotationsCache.filter(filter.matches)
    }

    internal func invalidateAnnotationsCache() {
        _annotationsCacheValid = false
        annotationsVersion &+= 1
    }

    /// **Tell the project this document's notes moved** (M3 P2 Task 9).
    ///
    /// `annotationsVersion` above serves every surface HOLDING this document;
    /// this serves the ones that cannot hold it — the board's open-notes column
    /// and the queue's project scope, both of which count notes in documents
    /// that are closed. `MaughamEvent.postAnnotationsChanged` owns the scope
    /// (`.project`, `opStore.projectURL` — the same root `notifyWriter` uses).
    ///
    /// **Called from the APPEND sites, deliberately not from the invalidator
    /// above.** The invalidator fires on keystroke-adjacent paths (the burst
    /// flush's sweep among them) and every receiver walks the whole project;
    /// announcing from there would put that walk on the typing path
    /// (`AnnotationChangeEventTests`, both halves).
    internal func announceAnnotationsChanged() {
        MaughamEvent.postAnnotationsChanged(
            docId: docId, projectURL: opStore.projectURL)
    }

    private func rebuildAnnotationsCache() {
        _annotationsCache = AnnotationDeriver.derive(
            ops: _opLogMirror, paragraphs: paragraphs,
            amendments: annotationAmendments, homes: liveHomes)
        _annotationsCacheValid = true
    }

    // MARK: - Annotation mutation API

    @discardableResult
    public func addAnnotation(
        kind: AnnotationKind,
        paragraphId: String?,
        body: String,
        suggestedText: String? = nil,
        prompt: String? = nil,
        toolArgs: String? = nil,
        span: SpanAnchor? = nil,
        author: AnnotationAuthor? = nil,
        /// The `ReviewPass.id` the writer was working through when this note
        /// was made (M3 P2 Task 8), or nil for a note that belongs to no pass.
        /// Defaulted so every caller that has not been taught about passes
        /// keeps writing unstamped notes rather than inventing one — and an
        /// unstamped note is still listed (To resolve files it under Mine or
        /// Others), so nothing is hidden by the default. Resolution is each caller's: the editor asks the
        /// window, the MCP tools ask `activeReviewPassId`, and both go through
        /// `ActivePassMemory.validatedActivePass`.
        reviewPassId: String? = nil,
        /// **Which compiler run authored this note** (M4 P1 Task 3), threaded
        /// straight onto `Op.Provenance`'s four flat scalars: the run's id, the
        /// numbered round within its pass, whether that round was read cold,
        /// and the fingerprint of the finding it came from. Four parameters
        /// rather than one value type, because the wire shape IS four flat
        /// scalars (Task 2's own decision) and a struct here would be a second
        /// spelling of them.
        ///
        /// All defaulted nil, so every caller that is not a compiler run — the
        /// review toolbar, the MCP tools, the phone — writes exactly what it
        /// wrote before.
        compilerRunId: String? = nil,
        compilerRound: Int? = nil,
        compilerFreshEyes: Bool? = nil,
        compilerFingerprint: String? = nil,
        /// **The habit heading this finding was raised under** (editorial
        /// letter P2) — a heading from the piece's lessons ledger, when the
        /// letter's question came out of a habit the writer has already been
        /// told about. A fifth flat scalar beside the four above and defaulted
        /// like them, so every caller that has no heading to give writes the
        /// op it wrote before, key and all.
        ///
        /// Separate from `compilerRunId` on purpose: it says what the note is
        /// ABOUT, never who wrote it.
        compilerLessonHeading: String? = nil,
        /// **The one seam in the announce contract**, on `appendLifecycleOp`'s
        /// rule and for exactly its reason: a caller that appends N ops for ONE
        /// writer-visible event passes `false` and announces ONCE after its
        /// loop — never to skip announcing altogether. Every receiver of
        /// `.maughamAnnotationsChanged` walks the whole project, so a round
        /// minting a dozen notes posting a dozen times is a dozen project walks
        /// for a single act. Today the batching caller is the compiler's mint
        /// (`CompilerEnvironment+Project`'s `mintAnnotations`).
        /// `AnnotationChangeEventTests` polices both halves.
        announcing: Bool = true
    ) async throws -> String {
        // Owes the caller an annotation id, so it throws rather than
        // fabricating one for an annotation that was never persisted.
        // Recovery-arm only: M5-AN-048 pins craft-note creation as appending to
        // a CLOSED doc (see `rejectMutationIfReadOnlyRecovery`).
        try requireNotReadOnlyRecovery("addAnnotation")
        let opKind: OpKind = {
            switch kind {
            case .comment:         return .claudeComment
            case .suggestedChange: return .claudeSuggestion
            case .query:           return .claudeQuery
            case .craftNote:       return .claudeCraftNote
            }
        }()
        // Validate the paragraph anchor before persisting. For paragraph-
        // scoped kinds (comment/query/suggested_change), the caller must
        // supply a paragraph_id that exists in the current sequence. A
        // stale id (from an old read_document response that the caller
        // didn't refresh after the user edited) would otherwise silently
        // persist as an orphan annotation with prior_text=null — the
        // staleness check has nothing to compare against, the annotation
        // can never be acted on meaningfully, and the row clutters the
        // history with no path to recovery.
        //
        // Throws a structured tool error (MCPError.paragraphNotFound) so
        // MCP clients receive a tools/call result with isError=true and a
        // machine-readable body `{"error":"paragraph_not_found",...}`
        // rather than a generic JSON-RPC failure they surface as "Tool
        // execution failed."
        if kind != .craftNote {
            guard let pid = paragraphId else {
                throw MCPError.paragraphNotFound(
                    paragraphId: "<nil>", currentCount: sequence.count)
            }
            if !sequence.contains(pid) {
                throw MCPError.paragraphNotFound(
                    paragraphId: pid, currentCount: sequence.count)
            }
            // sequence said pid is present but paragraphs map is missing
            // the text — defensive check for an internal inconsistency
            // that shouldn't happen with current code paths but would
            // otherwise persist as a null prior_text again.
            if paragraphs[pid] == nil {
                throw MCPError.priorTextCaptureFailed(paragraphId: pid)
            }
        }
        let changes: [Op.ParagraphChange] = {
            switch kind {
            case .craftNote:
                return []
            case .suggestedChange:
                guard let pid = paragraphId else { return [] }
                // Store the BARE suggested text (so the review UI shows just the
                // replacement, not the whole resulting paragraph). The splice
                // into the span happens at ACCEPT (`acceptAnnotation`), via the
                // shared `SuggestionSplice`. The span is carried on provenance.
                return [.init(paragraphId: pid,
                              prior: paragraphs[pid],
                              next: suggestedText ?? "")]
            case .comment, .query:
                guard let pid = paragraphId else { return [] }
                let prior = paragraphs[pid]
                return [.init(paragraphId: pid, prior: prior, next: "")]
            }
        }()
        let op = Op(
            opId: ULID.generate(),
            docId: docId, at: Date(),
            device: deviceFor(author: author), session: session,
            kind: opKind, changes: changes, sequence: nil,
            provenance: Op.Provenance(
                sessionId: session,
                prompt: prompt,
                toolArgs: toolArgs,
                annotationBody: body,
                authorSourceKind: author?.sourceKind.rawValue,
                authorDisplayName: author?.displayName,
                spanQuote: span?.quote,
                spanPrefix: span?.prefix,
                spanSuffix: span?.suffix,
                spanPosHint: span?.posHint,
                reviewPassId: reviewPassId,
                compilerRunId: compilerRunId,
                compilerRound: compilerRound,
                compilerFreshEyes: compilerFreshEyes,
                compilerFingerprint: compilerFingerprint,
                compilerLessonHeading: compilerLessonHeading))
        try await opStore.append(op)
        // Shell p5 Task 1: the stream this went to is the key that will seal
        // it — the same lookup `OpLogStore.append` signs by — so what its seal
        // will say is known now. A key that cannot sign never seals: the line
        // stays uncovered, exactly what a reload will read.
        if let writer = opStore.identities.identity(forDeviceId: op.device) {
            noteSealReadingsAppendedHere[op.opId] = writer.canSign
                ? .sealed(writer.actor, ofThisWriter: true) : .uncovered
        }
        appendToMirror(op)
        _hasAnyAnnotationOps = true
        invalidateAnnotationsCache()
        invalidateTasksCache()
        if announcing { announceAnnotationsChanged() }
        return op.opId
    }

    /// **Who wrote this annotation, as the op log names devices** (Denver's
    /// ruling, 2026-09-08: *"the mcp is on the device but a different identity
    /// — we know that is an AI"*).
    ///
    /// An annotation CREATION whose author's `sourceKind` is not `.human` is
    /// the ASSISTANT's act, whichever `Document` it arrived through. A closed
    /// document's MCP write already had this, because
    /// `AnnotationToolHelpers` transient-loads it as `.assistant`; an OPEN one
    /// did not, because the tool writes through the live `Document` the editor
    /// loaded as `.author` — so `add_comment` on an open chapter produced an op
    /// carrying the writer's device id in the writer's own file, signed by the
    /// writer's key. Claude's note was signed as the writer's. That is the
    /// defect Denver's smoke of the P1b slice caught.
    ///
    /// This covers the compiler's own ingest too (`mintAnnotations`, and the
    /// translation and translator environments), which reaches this method with
    /// a `.claude` author: those notes are the AI's as well, and now land under
    /// the assistant's key like every other one.
    ///
    /// `session` is deliberately NOT redirected — it is the sitting, and one
    /// sitting can have two writers in it. And the redirect is the CREATION's
    /// alone: `addReviewerAnnotation` below and every disposition op
    /// (accept/reject/stet/triage/edit/withdraw) keep this `Document`'s own
    /// device, because those are the writer's acts however the note arrived.
    ///
    /// Read from `Document.loadIdentities` — the same quartet the load's
    /// `OpLogStore` was built with, so the id naming the file and the key
    /// signing it can never come from two different answers. Naming the actor
    /// mints its key on demand, which is the lazy rule's writer's door
    /// (`LocalIdentities.subscript`). `OpLogStore.append` needs nothing else:
    /// it derives the file and the signer from `op.device`, so the note lands
    /// in `<doc>.assistant-…jsonl`, chained and sealed under the assistant's
    /// key, with no other change.
    private func deviceFor(author: AnnotationAuthor?) -> String {
        guard let author, author.sourceKind != .human else { return device }
        return Self.loadIdentities[.assistant].deviceId
    }

    /// Create a human-authored annotation (review toolbar / collaborator
    /// review). Thin wrapper over `addAnnotation` that stamps the provenance
    /// author as `.human` with the reviewer's display name. Span-anchored to a
    /// sub-paragraph quote when supplied.
    ///
    /// **No collaborator id is written** (signed op log P3 spec §8, Denver's
    /// ruling 2026-09-19): `author_collaborator_id` is decoded from old logs
    /// and never written — attribution is the signing device through the
    /// registry. Claim M5-AN-012.
    @discardableResult
    public func addReviewerAnnotation(
        kind: AnnotationKind,
        paragraphId: String,
        span: SpanAnchor?,
        body: String,
        suggestedText: String? = nil,
        authorName: String,
        /// See `addAnnotation`'s own parameter — this wrapper only carries it.
        reviewPassId: String? = nil
    ) async throws -> String {
        try await addAnnotation(
            kind: kind,
            paragraphId: paragraphId,
            body: body,
            suggestedText: suggestedText,
            span: span,
            author: AnnotationAuthor(
                sourceKind: .human,
                displayName: authorName),
            reviewPassId: reviewPassId)
    }

    /// Author self-service: edit YOUR OWN annotation's body (and, for a
    /// suggested change, the replacement text). Appends an `annotationEdit` op
    /// referencing the creation op via `sourceAnnotationId`; the creation op is
    /// never mutated (append-only). The deriver applies the latest edit by
    /// opId. Stamps the local human author identically to
    /// `addReviewerAnnotation` so the forensic record carries who edited it.
    ///
    /// Ownership is enforced at the UI layer (`AnnotationOwnership.isOwn`): the
    /// Edit affordance only appears on the reviewer's own rows. This method
    /// trusts that gate — there are no accounts in WF1-local.
    public func editReviewerAnnotation(
        id: String,
        newBody: String,
        newSuggestedText: String?,
        authorName: String,
        undoManager: UndoManager? = nil
    ) async throws {
        // Snapshot the pre-edit derived state BEFORE appending, so ⌘Z can
        // append a compensating edit that restores it (append-only; the edit
        // op is never mutated). Unfiltered query — the annotation may be in
        // any status. A suggestion's prior replacement rides the same bare-text
        // channel as the forward edit.
        let priorAnnotation = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }
        let priorBody = priorAnnotation?.body ?? ""
        let priorSuggested: (paragraphId: String, prior: String?, next: String)? = {
            // Only capture a suggested-text inverse when the forward edit
            // actually changes it (newSuggestedText != nil) and the creation is
            // a suggestion — otherwise the deriver leaves the suggestion intact.
            guard newSuggestedText != nil,
                  let creation = _opLogMirror.first(where: { $0.opId == id }),
                  AnnotationKind.fromOpKind(creation.kind) == .suggestedChange,
                  let pid = creation.changes.first?.paragraphId else { return nil }
            return (paragraphId: pid,
                    prior: creation.changes.first?.prior,
                    next: priorAnnotation?.suggestedText ?? "")
        }()

        // Carry the new suggested replacement through the same channel the
        // original suggestion uses: ParagraphChange.next holds the BARE text.
        // Only attach it when the caller supplied one (editing a suggestion);
        // a nil leaves the original suggestion intact in the deriver. The splice
        // into the span happens at accept (`SuggestionSplice`), not here.
        let changes: [Op.ParagraphChange] = {
            guard let suggested = newSuggestedText,
                  let creation = _opLogMirror.first(where: { $0.opId == id }),
                  let pid = creation.changes.first?.paragraphId else { return [] }
            return [.init(paragraphId: pid,
                          prior: creation.changes.first?.prior,
                          next: suggested)]
        }()
        let op = Op(
            opId: ULID.generate(),
            docId: docId, at: Date(),
            device: device, session: session,
            kind: .annotationEdit, changes: changes, sequence: nil,
            provenance: Op.Provenance(
                sessionId: session,
                annotationBody: newBody,
                sourceAnnotationId: id,
                authorSourceKind: AnnotationAuthor.SourceKind.human.rawValue,
                authorDisplayName: authorName))
        try await appendAnnotationOpInternal(op)

        // ⌘Z: undo appends a compensating edit carrying the pre-edit body (and
        // prior suggested replacement); redo re-invokes the forward edit with
        // the LIVE undo manager so ⇧⌘Z re-arms a fresh undo pair (accept's
        // precedent — indefinite ⌘Z/⇧⌘Z cycling). These ops never touch
        // manuscript text, so no removeAllActions / coherent-flag choreography
        // (unlike accept).
        OpUndoRegistrar.register(
            undoManager, actionName: "Edit Note", target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                // Fire-time drift guard: only revert if the annotation still
                // shows the values THIS action wrote. A concurrent edit
                // (cross-device merge, second local edit) since registration
                // would otherwise be silently clobbered by capture-time state.
                let live = doc.annotations(filter: AnnotationFilter(statuses: nil))
                    .first { $0.id == id }
                guard let live,
                      live.body == newBody,
                      newSuggestedText == nil || live.suggestedText == newSuggestedText
                else {
                    // RULING-22 / M5-AN-019. The guard is right — it stops a
                    // concurrent edit being clobbered by capture-time state —
                    // but the Edit menu said "Undo Edit Annotation" and the
                    // writer pressed it. Declining to `documentLog` and to
                    // nobody else is the control not doing what it says.
                    //
                    // Through `declineUndo` rather than `notifyWriter` (#41
                    // A1): one ⌘Z can fire this closure once per note, and the
                    // sentence is spent once for the whole burst.
                    documentLog.error("editReviewerAnnotation undo: \(id, privacy: .public) drifted since edit — ignoring")
                    doc.declineUndo(.annotationEdit)
                    return
                }
                let revert = AnnotationInverse.editRevertOp(
                    annotationId: id,
                    priorBody: priorBody,
                    priorSuggested: priorSuggested,
                    authorSourceKind: AnnotationAuthor.SourceKind.human.rawValue,
                    authorDisplayName: authorName,
                    docId: doc.docId, device: doc.device, session: doc.session)
                try? await doc.appendAnnotationOpInternal(revert)
            },
            redo: { [weak undoManager] doc in
                try? await doc.editReviewerAnnotation(
                    id: id, newBody: newBody, newSuggestedText: newSuggestedText,
                    authorName: authorName,
                    undoManager: undoManager)
            })
    }

    /// Author self-service: withdraw (delete) YOUR OWN annotation. Appends an
    /// `annotationWithdraw` op referencing the creation op; the deriver drops
    /// the annotation from the projection entirely. The op stays in the log
    /// (append-only / audit / rewind). Ownership gated at the UI layer.
    public func withdrawReviewerAnnotation(
        id: String,
        authorName: String,
        undoManager: UndoManager? = nil
    ) async throws {
        // RULING-22 / M5-AN-036: capture the status this annotation had BEFORE
        // the withdraw, so ⌘Z can put it back. `annotationReopen` is one op
        // kind serving two inverses and `AnnotationDeriver` honours it through
        // both its passes, so the reopen that undoes a withdrawal also cancels
        // an archive or a rejection the writer made separately and never asked
        // to undo — one ⌘Z taking two of their decisions, the shape tripwire 32
        // records on the canvas. The fix is here rather than in
        // `AnnotationInverse.reopenOp`: the factory is cross-surface (tripwire
        // 19) and the phone's Reopen means "reopen this", which is exactly what
        // it does today. What differs is the UNDO's obligation, and the undo is
        // the Mac's.
        let priorStatus = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }?.status
        let priorResponse = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }?.userResponse
        let op = Op(
            opId: ULID.generate(),
            docId: docId, at: Date(),
            device: device, session: session,
            kind: .annotationWithdraw, changes: [], sequence: nil,
            provenance: Op.Provenance(
                sessionId: session,
                sourceAnnotationId: id,
                authorSourceKind: AnnotationAuthor.SourceKind.human.rawValue,
                authorDisplayName: authorName))
        try await appendAnnotationOpInternal(op)

        // ⌘Z: undo reopens (annotationReopen restores it to the projection),
        // then puts back the resolution the withdraw was sitting on top of —
        // a status-only lifecycle op, the same shape the rewind undo's
        // re-accept uses. Undoing "delete my annotation" returns the
        // annotation, and nothing else. `.open` needs no second op; that is
        // what the reopen already leaves.
        // Redo re-withdraws with the LIVE undo manager so ⇧⌘Z re-arms a fresh
        // undo pair (accept's precedent).
        OpUndoRegistrar.register(
            undoManager, actionName: "Withdraw Note", target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                // The reopen that undoes a withdrawal follows OWNERSHIP
                // (ruling P, P3c plan 2): her own Delete is hers to undo
                // whatever her rung. What can still refuse it is the ownership
                // rule itself — a note that turned out not to be hers — and
                // then the refusal is said and nothing after it is tried.
                do {
                    try await doc.reopenAnnotation(id: id)
                } catch is PostureRefusal {
                    doc.declineUndo(.notPermitted)
                    return
                } catch {}
                // Where the reopen left the prior resolution standing — a
                // reviewer's reopen is not honoured against the root's archive
                // (the lifecycle fold judges it as a disposition) — there is
                // nothing to put back, and asking would be refused.
                let live = doc.annotations(filter: AnnotationFilter(statuses: nil))
                    .first { $0.id == id }?.status
                if live == priorStatus { return }
                switch priorStatus {
                case .archived, .rejected, .accepted, .stetted:
                    // The reopen may itself have declined (a peer already
                    // reopened it, the doc husked) — re-applying the prior
                    // status regardless is still right: it is the status the
                    // writer had, and the deriver takes the latest lifecycle
                    // op either way.
                    let kind: OpKind = switch priorStatus {
                    case .archived: .claudeArchive
                    case .rejected: .claudeReject
                    case .stetted:  .annotationStet
                    default:        .claudeAccept
                    }
                    do {
                        try await doc.appendLifecycleOp(
                            kind: kind, sourceAnnotationId: id,
                            userResponse: priorResponse)
                    } catch {
                        documentLog.error("withdrawReviewerAnnotation undo: restoring the prior \(String(describing: priorStatus), privacy: .public) status for \(id, privacy: .public) failed: \(error.localizedDescription, privacy: .public) — the note is back but open")
                    }
                case .open, nil:
                    break
                }
            },
            redo: { [weak undoManager] doc in
                try? await doc.withdrawReviewerAnnotation(
                    id: id, authorName: authorName,
                    undoManager: undoManager)
            })
    }

    public func acceptAnnotation(
        id: String,
        userResponse: String? = nil,
        undoManager: UndoManager? = nil,
        mayWrite: (@MainActor () -> Bool)? = nil
    ) async throws {
        // Accept SPLICES the suggestion into the manuscript and appends the
        // accept op — two writes, neither reachable on a doc that must not
        // write. (It reaches `opStore.append` directly, so the funnel guards
        // below do not cover it.)
        if rejectMutationIfNotWritable("acceptAnnotation") { return }
        // The writer's unsaved typing is saved first (told-not-silent plan 4,
        // Task 4 fix round 1), as Use The Other does: the accept's `prior` is
        // the live paragraph, and typing not yet in the log made it differ
        // from the words the log has standing, so the fold read the writer's
        // own accept as one written over words it had not seen and raised a
        // note about the writer's own text.
        //
        // Saved BEFORE every guard below (whole-branch review C1, FW1, FW2):
        // the save waits for a merge in flight, and that merge can bring a
        // withdraw, a peer's accept or another device's words, and the wait
        // is long enough for a re-stamp. So the stamp, the note, its status
        // and the paragraph are all read after it, on the merged state — and
        // `seen`, taken before it, is what the writer had on the screen: the
        // splice below is refused if the merge changed the paragraph it
        // writes (`refuseIfChangedDuringThePress`). Saving typing asks
        // nothing of these doors; autosave would write it anyway.
        let seen = paragraphs
        if !pending.isEmpty() { try await flushBurstNow() }
        // The posture door (P3c Task 5): refused before the splice and the op.
        try requireDispositionPermitted(.claudeAccept)
        guard let creation = _opLogMirror.first(where: { $0.opId == id }),
              let kind = AnnotationKind.fromOpKind(creation.kind) else {
            return  // unknown id or non-annotation op — no-op
        }
        // RULING-22 / M5-AN-028: a WITHDRAWN annotation is one the writer
        // deleted, and that instruction has duration. Accepting it anyway used
        // to splice its replacement into the manuscript while the annotation
        // stayed absent from every surface — no row to notice it, no Revert to
        // reach for. The reachable path is a merge race (a second Mac's pane,
        // rendered before the withdraw arrived, still offering Accept), so the
        // guard belongs here rather than in the pane that can be stale.
        // Silent to the writer by design: on the device that clicked, nothing
        // they can see said this annotation existed.
        if isWithdrawn(annotationId: id) {
            documentLog.error("acceptAnnotation: \(id, privacy: .public) was withdrawn — refusing to rewrite the manuscript for a deleted note")
            return
        }

        // Determine the changes payload. Only suggestedChange mutates the
        // manuscript on accept. The creation op stores the BARE suggested text;
        // the full paragraph is produced HERE by splicing the bare text into the
        // span (re-resolved against the CURRENT paragraph) so a one-word
        // suggestion replaces one word, not the whole paragraph. A paragraph-
        // level suggestion (no span) replaces the whole paragraph. The accept
        // op carries the resulting full paragraph as `next`, so replay
        // (`Materializer`) applies it unchanged. See `SuggestionSplice`.
        //
        // A span whose quoted phrase is GONE from the current paragraph is
        // REFUSED before anything is appended (RULING-5: Maugham never guesses
        // where an AI-authored change belongs; the writer is told and may ask
        // again). This throw is the layer that actually protects the prose —
        // the pane's staleness gate is advisory and its cache can lag a typing
        // edit (M5-AN-005/050).
        let changes: [Op.ParagraphChange]
        switch kind {
        case .suggestedChange:
            // The host's YIELD-AWARE answer (#79): a book author's Mac
            // yielding to a piece's starter (Ruling U) has a stamp that says
            // yes, and only the window's posture knows the yield — or that
            // Edit Anyway lifted it. So the host hands it in as a closure
            // (`InlineToggleUndo.perform`'s shape) and every re-accepting
            // redo below forwards it, so a ⇧⌘Z asks afresh. It is asked only
            // where this accept would SPLICE (the `.splice` and `.anchorLost`
            // arms below): a status-only accept, like a textless one, moves
            // no words, and `.writeText` is not its question. `nil` where no window stands behind the call — the
            // stamp is then the whole answer.
            guard let orig = creation.changes.first else { changes = []; break }
            // The paragraph in the text the note means (final review F1, C2):
            // its own id, or the one its re-minted copy folds onto. Gone from
            // the text: refused (RULING-5), never spliced into `orig.prior`.
            let span = SuggestionSplice.spanAnchor(from: creation.provenance)
            guard let target = SuggestionSplice.acceptTarget(
                paragraphId: orig.paragraphId, span: span, sequence: sequence,
                paragraphs: paragraphs, homes: liveHomes) else {
                try Self.requireYieldAwareWrite(mayWrite, kind: .claudeAccept)
                throw AnnotationAcceptError.suggestionAnchorLost
            }
            let pid = target.id
            let current = target.text
            // R-B (hardening 11-11 Task 5): Accept is guarded at the root.
            // A note reopened over its own splice (another device's newer
            // archive or stet won, then a Reopen) is accepted STATUS-ONLY:
            // splicing again recorded the applied text as its own "before",
            // or applied a span twice, and left Revert unable to reach the
            // original. Shared with the phone (`SuggestionSplice.planAccept`,
            // tripwire 19). A status-only accept moves no words, so — like a
            // textless accept — it does not ask the yield-aware `.writeText`
            // question; a splice still does.
            // A paragraph joined, split or guessed away since the note was
            // made takes a splice only at one exact occurrence of its span
            // (C1): the survivor's own words are never replaced.
            switch SuggestionSplice.planAccept(
                annotationId: id, anchoredOn: orig.paragraphId, paragraphId: pid, suggestion: orig.next,
                span: span, paragraph: current, ops: _opLogMirror, amendments: annotationAmendments,
                homes: liveHomes) {
            case .statusOnly:
                changes = []
            case .splice(let next):
                try Self.requireYieldAwareWrite(mayWrite, kind: .claudeAccept)
                try Self.refuseIfChangedDuringThePress(seen: seen[pid], now: current)
                changes = [.init(paragraphId: pid, prior: current, next: next)]
            case .anchorLost:
                try Self.requireYieldAwareWrite(mayWrite, kind: .claudeAccept)
                throw AnnotationAcceptError.suggestionAnchorLost
            case .changedSinceApplied:
                try Self.requireYieldAwareWrite(mayWrite, kind: .claudeAccept)
                throw AnnotationAcceptError.suggestionChangedSinceApplied
            case .reshaped(let why):
                try Self.requireYieldAwareWrite(mayWrite, kind: .claudeAccept)
                throw AnnotationAcceptError.suggestionParagraphReshaped(why)
            }
        case .comment, .query, .craftNote:
            changes = []
        }

        // A step-2 line (#162). An accept writes words into a paragraph in
        // the text (`acceptTarget`) and never removes one (final review F1).
        let acceptOp = Op(
            opId: ULID.generate(),
            docId: docId, at: Date(),
            device: device, session: session,
            kind: .claudeAccept,
            changes: changes,
            sequence: nil,
            provenance: Op.Provenance(
                sessionId: session,
                sourceAnnotationId: id,
                userResponse: userResponse)
        ).markedStepTwo(
            // A paragraph typed and not yet written: this line is the first
            // to give it text, so it mints it.
            created: mints(in: changes))
        try await opStore.append(acceptOp)
        appendToMirror(acceptOp)
        _hasAnyAnnotationOps = true

        // ⌘Z contract: the buffer replace that follows this accept invalidates
        // every native typing-undo action (they reference the pre-replace text
        // storage — the ⌘Z segfault class). Clear them, then register the
        // revert action, then flag the editor's next external apply as
        // undo-coherent so it doesn't wipe the fresh registration. The clear
        // sits AFTER the async op append so clear→mutate→register is
        // contiguous — a keystroke landing during the append would otherwise
        // register a typing action the flag-preserved replace then leaves
        // stale on the stack. Skipped mid-undo/redo: NSUndoManager forbids
        // removeAllActions during undo/redo, and the stacks are coherent in
        // that flow anyway.
        if kind == .suggestedChange, !changes.isEmpty, let um = undoManager,
           !um.isUndoing, !um.isRedoing {
            um.removeAllActions()
        }

        // Apply manuscript mutation for suggestedChange. This is the
        // "two effects, one op" case: the same op resolves the annotation
        // AND mutates `paragraphs` + writes `_displayText`. The single-
        // observable-write rule still holds because annotationsVersion and
        // displayText are distinct surfaces driving distinct views.
        if kind == .suggestedChange, let change = changes.first {
            paragraphs[change.paragraphId] = change.next
            // The op above is this text's one line: a burst emitting it again
            // would override a peer's Revert that arrived in between.
            pending.forget(paragraphId: change.paragraphId)
            burstScheduler.recordActivity()
            autosaveScheduler.schedule(())

            if let um = undoManager {
                um.registerUndo(withTarget: self) { [weak um] doc in
                    // Nested registration runs SYNCHRONOUSLY inside undo, so
                    // NSUndoManager routes it to the REDO stack. The actual
                    // re-accept / revert hops to a task (op append is async).
                    // `[weak um]`: NSUndoManager retains the registered handler,
                    // and the handler re-registers onto `um`, so a strong capture
                    // is a retain cycle that leaks the manager (and, transitively,
                    // the Document) — XCTMemoryChecker aborts on it, and in
                    // production it strands both across the window's lifetime.
                    //
                    // Known dead-redo edge: the nested redo registers here,
                    // BEFORE the async revert's guards run — if the revert
                    // no-ops (annotation no longer .accepted, paragraph gone),
                    // the redo action would re-accept something that was never
                    // reverted. Bounded: any intervening external buffer
                    // replace clears the stack, and the re-accept itself is a
                    // legal op-log append, never a crash.
                    // A revert refused under the yield leaves a re-accept redo over
                    // a still-accepted note; that redo asks `mayWrite` again.
                    guard let um else { return }
                    um.registerUndo(withTarget: doc) { [weak um] d2 in
                        guard let um else { return }
                        // `[weak d2]`: the async hop must not keep a closed
                        // document alive past its window. `d2` is the live target;
                        // the handle lets tests await the re-accept's completion.
                        // Forward the ORIGINAL accept's userResponse: the redo
                        // re-accept appends a fresh claudeAccept op, and the
                        // deriver reads userResponse off the latest lifecycle op
                        // — dropping it here would erase the writer's recorded
                        // reply after ⌘Z + ⇧⌘Z.
                        d2._lastUndoWorkTask = Task.detached { [weak d2] in
                            guard let d2 else { return }
                            await d2.refusingLoudly {
                                try await d2.reaccept(
                                    id: id, userResponse: userResponse, undoManager: um,
                                    mayWrite: mayWrite)
                            }
                        }
                    }
                    doc._lastUndoWorkTask = Task.detached { [weak doc] in
                        guard let doc else { return }
                        await doc.refusingLoudly {
                            // ⌘Z has no confirm to show, so where the pane's
                            // Revert would ask, it writes nothing and says so.
                            if doc.acceptedTextDrifted(annotationId: id) {
                                throw AnnotationAcceptError.suggestionChangedSinceApplied
                            }
                            try await doc.revertAcceptedAnnotation(
                                id: id, undoManager: nil, mayWrite: mayWrite)
                        }
                    }
                }
                um.setActionName("Accept Suggestion")
                _undoCoherentApplyPending = true
            }

            recomputeDisplayText()
        }

        // ⌘Z for the OTHER kinds — a comment, a query, a craft note (Denver's
        // 2026-08-18 ruling). Accepting one moves no manuscript text, so this
        // is reject's and stet's shape exactly rather than accept's: a
        // compensating reopen through `OpUndoRegistrar` (ADR 0023 — append,
        // never truncate), a fire-time re-check with a LOUD decline
        // (RULING-22), and a redo forwarding the LIVE undo manager so ⌘Z/⇧⌘Z
        // cycles indefinitely. None of the suggestion path's text choreography
        // applies (`removeAllActions`, `_undoCoherentApplyPending`): there is
        // no buffer replace here to make the native stack unsound.
        //
        // **What this fixes.** Until now these kinds registered NOTHING, so
        // after "Got it" the top of the writer's undo stack was still whatever
        // they had typed before pressing it — one ⌘Z aimed at the note took a
        // sentence instead, silently. Carried from the M3 handoff and surfaced
        // three times before it was ruled.
        //
        // **A status-only accept of a suggestion takes this arm too** (R-B,
        // ruling 4b): it moved no words, so its ⌘Z undoes exactly what it did
        // — the note reopens and the text stays (the pane's Revert is what
        // takes the splice back out) — and its ⇧⌘Z re-accepts, guarded again.
        if changes.isEmpty {
            OpUndoRegistrar.register(
                undoManager,
                actionName: kind == .suggestedChange ? "Accept Suggestion" : "Accept Note",
                target: self,
                workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
                undo: { doc in
                    // Unfiltered query — an `.accepted` note is invisible to
                    // the default `[.open]` filter (M5-AN-002).
                    let live = doc.annotations(filter: AnnotationFilter(statuses: nil))
                        .first { $0.id == id }
                    // A guarded accept's ⌘Z is a bare reopen, right only
                    // while the note's newest accept is still status-only.
                    // Another device's TEXT-CARRYING accept, newest now,
                    // leaves the note accepted but makes a bare reopen wrong
                    // (its splice would stay): declined, and said.
                    let spliceArrived = kind == .suggestedChange
                        && SuggestionSplice.newestAccept(annotationId: id, in: doc._opLogMirror)?
                            .changes.isEmpty != true
                    guard live?.status == .accepted, !spliceArrived else {
                        // `declineUndo`, not `notifyWriter` (#41 A1): a bulk
                        // accept coalesces into ONE ⌘Z, so this closure runs
                        // once per note and the burst says it once.
                        documentLog.error("acceptAnnotation undo: \(id, privacy: .public) drifted (\(String(describing: live?.status), privacy: .public)) — ignoring")
                        doc.declineUndo(.acceptNote)
                        return
                    }
                    await doc.refusingLoudly {
                        try await doc.reopenAcceptedTextlessAnnotation(id: id)
                    }
                },
                redo: { [weak undoManager] doc in
                    await doc.refusingLoudly {
                        try await doc.acceptAnnotation(
                            id: id, userResponse: userResponse, undoManager: undoManager,
                            mayWrite: mayWrite)
                    }
                })
        }

        invalidateAnnotationsCache()
        invalidateTasksCache()   // accept may have changed paragraph text → inline tasks
        announceAnnotationsChanged()
    }

    /// **Accept again, from ⌘Z of a Revert or ⇧⌘Z of an accept**. A
    /// whole-paragraph suggestion replaces what stands, so it is written only
    /// over the words its last accept replaced: over newer ones it is
    /// refused, and `refusingLoudly` says so.
    private func reaccept(
        id: String, userResponse: String?, undoManager: UndoManager?, mayWrite: (@MainActor () -> Bool)?
    ) async throws {
        // Still accepted: the ⌘Z this would do again was refused, so its
        // words are on the page, or were changed there and are the writer's.
        if annotations(filter: AnnotationFilter(statuses: nil)).first(where: { $0.id == id })?.status == .accepted {
            try Self.requireYieldAwareWrite(mayWrite, kind: .claudeAccept)
            guard let accept = SuggestionSplice.newestAppliedAccept(annotationId: id, in: _opLogMirror) else { return }
            switch SuggestionSplice.revertTarget(
                of: accept, sequence: sequence, paragraphs: paragraphs, homes: liveHomes, ops: _opLogMirror) {
            case .paragraphs: return
            case .paragraph where !acceptedTextDrifted(annotationId: id): return
            case .paragraph, .gone, .reshaped: throw AnnotationAcceptError.suggestionChangedSinceApplied
            }
        }
        if let creation = _opLogMirror.first(where: { $0.opId == id }),
           SuggestionSplice.spanAnchor(from: creation.provenance) == nil,
           let change = SuggestionSplice.newestAppliedAccept(annotationId: id, in: _opLogMirror)?.changes.first,
           let now = paragraphs[change.paragraphId],
           !SuggestionSplice.readsAs(now, change.prior ?? ""), !SuggestionSplice.readsAs(now, change.next) {
            throw AnnotationAcceptError.suggestionChangedSinceApplied
        }
        try await acceptAnnotation(id: id, userResponse: userResponse, undoManager: undoManager, mayWrite: mayWrite)
    }

    /// True iff the paragraph's live text has DRIFTED since this annotation's
    /// accept — i.e. it no longer reads as the latest changes-carrying
    /// `claudeAccept` op's `next` (`SuggestionSplice.readsAs`). The
    /// Annotations pane gates its Revert button behind a confirm when true:
    /// `revertAcceptedAnnotation` restores the PRE-accept text over whatever
    /// the paragraph now holds, so a drifted revert clobbers the intervening
    /// edits (mirror of the accept path's `isStale` → staleConfirm gate).
    /// False when there's no accept op / no change / no live paragraph, or
    /// the paragraph was joined, split or guessed away since — the revert
    /// itself no-ops or refuses those, so there's nothing to confirm. Core's
    /// one answer, the phone's too (`SuggestionSplice.acceptedTextDrifted`,
    /// over `revertTarget`; #173 R3).
    public func acceptedTextDrifted(annotationId: String) -> Bool {
        SuggestionSplice.acceptedTextDrifted(
            annotationId: annotationId, ops: _opLogMirror, sequence: sequence,
            paragraphs: paragraphs, homes: liveHomes)
    }

    /// Whether a Revert would reopen the note and write no words
    /// (`SuggestionSplice.revertLeavesTheWords`): what its confirm says.
    public func revertLeavesTheWords(annotationId: String) -> Bool {
        SuggestionSplice.revertLeavesTheWords(
            annotationId: annotationId, ops: _opLogMirror, sequence: sequence,
            paragraphs: paragraphs, homes: liveHomes)
    }

    /// How many other accepted suggestions a Revert would take out with its
    /// own (`SuggestionSplice.othersARevertTakesOut`): its confirm says so.
    public func othersARevertTakesOut(annotationId: String) -> Int {
        SuggestionSplice.othersARevertTakesOut(
            annotationId: annotationId, ops: _opLogMirror, sequence: sequence,
            paragraphs: paragraphs, homes: liveHomes)
    }

    /// **Which accepted suggestions' Revert would be refused**, and why: each
    /// note's newest applied accept whose target is reshaped
    /// (`SuggestionSplice.revertTarget`). One walk of the log, for a list of
    /// rows, and none while nothing it reads has changed (tripwire 4; review
    /// M5a: `revertRefusalsMemo`, keyed on the page's order, `liveHomes` and
    /// the few words an answer turns on, `RevertWatch`; `revertLog` is the
    /// log's half, kept until the log changes); the press asks the same
    /// answer.
    public func revertRefusals() -> [String: SuggestionSplice.Reshaped] { revertStandings().refused }

    /// **Which accepted suggestions' Revert is offered though their paragraph
    /// is off the page**: it brings the paragraph back, or the writer has put
    /// the words back by hand and the note alone reopens.
    /// `revertRefusals`' walk and memo.
    public func revertsBringingBack() -> Set<String> { revertStandings().bringsBack }

    /// `revertLog`, made where the log has changed since.
    internal func logForReverts() -> RevertLog {
        let log = revertLog ?? RevertLog(ops: _opLogMirror)
        revertLog = log
        return log
    }

    private func revertStandings() -> (refused: [String: SuggestionSplice.Reshaped], bringsBack: Set<String>) {
        let homes = liveHomes
        if let memo = revertRefusalsMemo, memo.sequence == sequence, memo.homes == homes,
           revertRefusalsMemo?.watch?.holds(over: paragraphs, read: &revertWorkForTesting) ?? true {
            return (memo.refused, memo.bringsBack)
        }
        revertRefusalsWalksForTesting += 1
        let before = revertLog?.work ?? 0
        let log = logForReverts()
        let page = RevertPage(log: log, sequence: sequence, paragraphs: paragraphs, homes: homes)
        defer { revertWorkForTesting += page.work + log.work - before }
        var refused: [String: SuggestionSplice.Reshaped] = [:]
        var bringsBack: Set<String> = []
        for (id, accept) in log.accepts {
            switch page.target(of: accept) {
            case .reshaped(let why): refused[id] = why
            case .paragraphs(let rewrite) where rewrite.returns: bringsBack.insert(id)
            case .paragraph(let at, _) where homes.home(of: at) != homes.home(of: accept.changes[0].paragraphId):
                bringsBack.insert(id)
            case .paragraphs, .paragraph, .gone: break
            }
        }
        revertRefusalsMemo = (sequence, homes, page.watch(), refused, bringsBack)
        return (refused, bringsBack)
    }

    /// Inverse of an accepted suggestion — the ⌘Z path. Appends a
    /// `claudeAcceptRevert` op carrying the restore (prior = post-accept text,
    /// next = pre-accept text) and returns the annotation to `.open`
    /// (AnnotationDeriver). Append-only: the accept op is never touched.
    ///
    /// Loud no-op (log, no throw) when the annotation isn't currently
    /// `.accepted` — an undo action can outlive the state it captured (e.g. a
    /// rewind in between); never crash. A paragraph that no longer exists is
    /// refused and told (`AnnotationRevertError.paragraphGone`).
    ///
    /// Where the accept split its paragraph or emptied it, the one line also
    /// takes the suggestion's other paragraphs out, or brings the emptied one
    /// back (`SuggestionSplice.RevertRewrite`).
    ///
    /// `undoManager` semantics mirror `acceptAnnotation`'s: a DIRECT revert
    /// (Annotations-pane "Revert" button) passes the window's manager and gets
    /// a ⌘Z re-accept registered; the ⌘Z undo closure passes nil (its nested
    /// redo registration already covers re-accept — registering here too would
    /// double up).
    public func revertAcceptedAnnotation(
        id: String, undoManager: UndoManager? = nil,
        mayWrite: (@MainActor () -> Bool)? = nil
    ) async throws {
        // The mirror of accept: restores the paragraph text and appends the
        // revert op. Same two writes, same refusal.
        if rejectMutationIfNotWritable("revertAcceptedAnnotation") { return }
        // The writer's unsaved typing is saved first, as in accept (plan 4,
        // Task 4 fix round 1): the revert's `prior` is the live paragraph, and
        // under the told rule a `prior` that is not the logged text raises a
        // note (here, about the writer's own accepted words). Saved, the
        // typing is also its own line in History, not only this revert's
        // `prior`. Revert still takes it off the page, as it always did.
        //
        // Before every guard below, and refused if a merge the save waited
        // for changed the paragraph, exactly as in accept (review C1).
        // **Everything unwritten, not the buffer alone** (review C1): a
        // paragraph just deleted or moved is in no pending entry, and a
        // Revert that carries the page's order would write it into the log
        // with no removal, so the deletion would never be written and the
        // paragraph would come back at the next open.
        let seen = paragraphs
        if !nothingUnwritten { try await flushBurstNow() }
        try requireDispositionPermitted(.claudeAcceptRevert)
        guard let creation = _opLogMirror.first(where: { $0.opId == id }),
              AnnotationKind.fromOpKind(creation.kind) == .suggestedChange else {
            documentLog.error("revertAcceptedAnnotation: \(id, privacy: .public) is not a suggestion creation op — ignoring")
            return
        }
        // Query with an explicit status filter: `annotations()` defaults to
        // `statuses: [.open]` (AnnotationFilter), which would EXCLUDE the very
        // `.accepted` annotation we're reverting and make this a silent no-op.
        let current = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }
        guard current?.status == .accepted else {
            documentLog.error("revertAcceptedAnnotation: \(id, privacy: .public) is not accepted (\(String(describing: current?.status), privacy: .public)) — ignoring")
            return
        }
        // The newest accept that CARRIES a change holds the definitive
        // prior (pre-accept) / next (post-accept) pair. A status-only accept
        // (R-B's guard, or a travel's RULING-26/57 re-accept) moved no text;
        // reading it made this Revert a silent no-op. Where NO accept ever
        // carried text (the writer typed the suggestion), Revert reopens the
        // note and leaves their words (`SuggestionSplice.revertPlan`, shared
        // with the phone's Reopen & Revert).
        let acceptOp: Op
        switch SuggestionSplice.revertPlan(annotationId: id, in: _opLogMirror) {
        case .reopenOnly:
            try await revertStatusOnly(id: id, undoManager: undoManager, mayWrite: mayWrite)
            return
        case .restore(let accept):
            acceptOp = accept
        }
        guard let acceptChange = acceptOp.changes.first else { return }
        // Where the revert writes: Core's one answer, the phone's too
        // (#173 R3). The paragraph holding the accept's words, home-resolved;
        // refused and told where it was joined, split or guessed away since
        // (it holds other words too) and where it was deleted (M5-AN-030:
        // the row draws Revert disabled, RULING-35).
        let pid: String
        let currentText: String
        var rewrite: SuggestionSplice.RevertRewrite?
        switch SuggestionSplice.revertTarget(
            of: acceptOp, sequence: sequence, paragraphs: paragraphs, homes: liveHomes, ops: _opLogMirror) {
        case .gone:
            throw AnnotationRevertError.paragraphGone
        case .reshaped(let why):
            throw AnnotationRevertError.paragraphReshaped(why)
        case .paragraph(let id, let text):
            pid = id
            currentText = text
        case .paragraphs(let whole):
            pid = whole.paragraphId
            currentText = whole.prior
            rewrite = whole
            // An edit made while the save was ending is in no line yet, and
            // this one carries the page's order.
            guard nothingUnwritten else { throw AnnotationAcceptError.paragraphChangedDuringThePress }
        }
        let restored = acceptChange.prior ?? ""
        // The live text already reads as the text Revert would restore (the
        // writer typed the original back, then chose "Revert anyway"): there
        // is nothing to write, so the revert is status-only — no line ever
        // records a before-text equal to its after-text (R-B).
        if rewrite == nil, currentText == restored {
            try await revertStatusOnly(id: id, undoManager: undoManager, mayWrite: mayWrite)
            return
        }
        // Restores the paragraph's text, so the host's yield-aware answer is
        // asked here too (#79) — the pane's Revert press, and accept's ⌘Z.
        // The status-only arms above move no words and do not ask it.
        try Self.requireYieldAwareWrite(mayWrite, kind: .claudeAcceptRevert)
        // A paragraph the revert brings back was not on the screen to change;
        // a piece changed meanwhile no longer reads as the accept wrote it,
        // and was refused above.
        if rewrite?.returns != true {
            try Self.refuseIfChangedDuringThePress(seen: seen[pid], now: currentText)
        }
        let change = Op.ParagraphChange(
            paragraphId: pid, prior: currentText, next: restored)

        let words = Op(
            opId: ULID.generate(),
            docId: docId, at: Date(),
            device: device, session: session,
            kind: .claudeAcceptRevert,
            changes: [change],
            sequence: nil,
            provenance: Op.Provenance(
                sessionId: session,
                sourceAnnotationId: id))
        let op: Op
        if let rewrite {
            do {
                op = try rewrite.line(
                    words, base: arrangedFrom, homes: liveHomes, unmatchedCopies: Set(unmatchedCopyWords.keys),
                    witness: { removalWitnesses[$0] ?? latestChange[$0] })
            } catch {
                throw AnnotationRevertError.paragraphReshaped(error)
            }
        } else {
            op = words.markedStepTwo(created: mints(in: [change]))
        }
        try await opStore.append(op)
        appendToMirror(op)
        _hasAnyAnnotationOps = true

        // Direct pane-revert: same ⌘Z contract as accept — the buffer replace
        // that follows invalidates every native typing-undo action, so clear
        // them AFTER the async append (contiguous clear→mutate→register, same
        // await-gap rationale as acceptAnnotation) and register a re-accept.
        // Skipped when called FROM the ⌘Z undo closure: that path passes
        // undoManager == nil (redo is its nested registration), and the
        // isUndoing/isRedoing guard covers a direct call landing mid-undo.
        let registerUndo = undoManager.map {
            !$0.isUndoing && !$0.isRedoing } ?? false
        if registerUndo, let um = undoManager {
            um.removeAllActions()
        }

        paragraphs[pid] = restored
        if let rewrite {
            for gone in rewrite.takenOut {
                paragraphs[gone] = nil
                pending.forget(paragraphId: gone)
            }
            sequence = rewrite.order
            // A note on a paragraph taken out is archived at the next pause,
            // as for any paragraph that leaves (RULING-32).
            if let reason = SweepReason.userTyped(removed: Document.removedForTheSweep(
                Set(rewrite.takenOut), standing: rewrite.order, aliases: aliases)) { flagSweep(reason) }
        }
        // The op above is its one line, as in accept. The flush above emptied
        // the buffer for it; this still drops anything that reached the
        // buffer during the append's await, which the assignment above has
        // already taken off the page, so a later burst cannot write it back
        // over the revert.
        pending.forget(paragraphId: pid)
        burstScheduler.recordActivity()
        autosaveScheduler.schedule(())

        if registerUndo, let um = undoManager {
            // Undo of a pane-revert = re-accept, carrying the reverted accept
            // op's ORIGINAL userResponse so the writer's recorded reply
            // survives the round trip (same provenance rule as redo's
            // re-accept in acceptAnnotation). Weak-capture pattern identical
            // to accept's registration.
            // The newest accept's reply, status-only or not: that is the
            // answer the note shows, and the one the re-accept puts back.
            let originalUserResponse = SuggestionSplice.newestAccept(
                annotationId: id, in: _opLogMirror)?.provenance?.userResponse
            um.registerUndo(withTarget: self) { [weak um] doc in
                guard let um else { return }
                doc._lastUndoWorkTask = Task.detached { [weak doc] in
                    guard let doc else { return }
                    await doc.refusingLoudly {
                        try await doc.reaccept(
                            id: id, userResponse: originalUserResponse,
                            undoManager: um, mayWrite: mayWrite)
                    }
                }
            }
            um.setActionName("Revert Suggestion")
        }

        _undoCoherentApplyPending = true
        recomputeDisplayText()

        invalidateAnnotationsCache()
        invalidateTasksCache()
        announceAnnotationsChanged()
        // As for any paragraph that comes back (RULING-32's reopen).
        if rewrite?.returns == true {
            reopenTasksOwedToReturns()
            await reopenNotesOwedToReturns()
        }
    }

    /// Revert's arm for a suggestion no accept ever spliced (the writer typed
    /// it; every accept was status-only): a `claudeAcceptRevert` with no
    /// change, so the note reopens and the writer's words stay (RULING-29;
    /// `SuggestionSplice.RevertPlan.reopenOnly`). The status and the text
    /// never disagree here — the text is the suggestion either way. No buffer
    /// replace, so none of the splice's ⌘Z choreography: a plain
    /// `OpUndoRegistrar` pair whose ⌘Z accepts again (status-only, by the
    /// same plan) and whose ⇧⌘Z reverts again.
    private func revertStatusOnly(
        id: String, undoManager: UndoManager?,
        mayWrite: (@MainActor () -> Bool)?
    ) async throws {
        let reply = SuggestionSplice.newestAccept(
            annotationId: id, in: _opLogMirror)?.provenance?.userResponse
        let op = Op(
            opId: ULID.generate(),
            docId: docId, at: Date(),
            device: device, session: session,
            kind: .claudeAcceptRevert,
            changes: [],
            sequence: nil,
            provenance: Op.Provenance(
                sessionId: session,
                sourceAnnotationId: id)
        ).markedStepTwo()
        try await appendAnnotationOpInternal(op)
        OpUndoRegistrar.register(
            undoManager, actionName: "Revert Suggestion", target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                guard doc.undoTargetStillShows(.open, id: id) else {
                    documentLog.error("revertAcceptedAnnotation undo: \(id, privacy: .public) drifted — ignoring")
                    doc.declineUndo(.reopen)
                    return
                }
                await doc.refusingLoudly {
                    try await doc.acceptAnnotation(
                        id: id, userResponse: reply, mayWrite: mayWrite)
                }
            },
            redo: { [weak undoManager] doc in
                await doc.refusingLoudly {
                    try await doc.revertAcceptedAnnotation(
                        id: id, undoManager: undoManager, mayWrite: mayWrite)
                }
            })
    }

    public func rejectAnnotation(
        id: String, userResponse: String? = nil,
        undoManager: UndoManager? = nil
    ) async throws {
        // Captured BEFORE the append, unfiltered (M5-AN-002): the answer this
        // rejection may displace, which its ⌘Z puts back (#128).
        let prior = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }
        try await appendLifecycleOp(
            kind: .claudeReject,
            sourceAnnotationId: id,
            userResponse: userResponse)

        // ⌘Z puts back what the rejection displaced; ⇧⌘Z re-rejects with the
        // original userResponse (fdbf12f precedent).
        registerResolutionUndo(
            undoManager, actionName: "Reject Note", id: id,
            settled: .rejected, drifted: .reject, prior: prior,
            redo: { doc, undoManager in
                try await doc.rejectAnnotation(
                    id: id, userResponse: userResponse, undoManager: undoManager)
            })
    }

    /// **Stet** — the fourth resolution (spec §5): the note was read,
    /// considered, and the words stand. Not an accept (nothing is applied),
    /// not a reject (nothing is refused), not an archive (it was not set aside
    /// unread) — the writer answered it, and the answer was no change.
    ///
    /// Status-only, exactly like reject and archive: no manuscript text moves,
    /// so none of accept's `removeAllActions` / `_undoCoherentApplyPending`
    /// choreography applies (ADR 0023's D1 is about undo stacks that reference
    /// pre-replace text storage; there is no replace here).
    ///
    /// Like reject, it refuses nothing on the way in: the deriver's
    /// latest-lifecycle-op-wins rule settles a stet over an earlier
    /// resolution. Which notes the queue OFFERS Stet on is the pane's business
    /// — and the pane's answer is that it offers Stet on a RESOLVED note too:
    /// `AnnotationRow.showsReopen` is `false` for `.accepted`, so with
    /// show-resolved on an accepted comment draws its dispositions and Stet is
    /// among them.
    ///
    /// So the permissiveness on the way in has an obligation on the way out
    /// (#41 A2): the UNDO restores what the stet displaced. "Undo Stet
    /// Annotation" must undo ONE decision — before this it reopened to `.open`
    /// and the accept underneath, with the reply the writer typed into
    /// **Reply…**, was gone; one ⌘Z took two of their decisions (RULING-22,
    /// M5-AN-036's shape at the fourth resolution). The capture-and-re-apply
    /// (`registerResolutionUndo`, shared with reject and archive since #128) is
    /// `withdrawReviewerAnnotation`'s: the obligation is the UNDO's, and the
    /// undo is the Mac's — `AnnotationInverse.reopenOp` is cross-surface
    /// (tripwire 19) and the phone's Reopen means "reopen this", which is
    /// what it already does.
    ///
    /// **And when the re-apply fails, it says so** (`declineUndo(.putBack)`,
    /// #41's final review): the reopen has landed, so the note is in the queue
    /// open with its earlier resolution missing — indistinguishable, from the
    /// writer's side, from the defect this fixed. A failure the writer can't
    /// tell from a bug is one they will report as a bug.
    ///
    /// **A coalesced bulk stet can never span differing priors**, which is what
    /// makes the A2×A1 interaction a non-case: `AnnotationBulkActions.applies`
    /// gates `.stet` on `annotation.status == .open`, so every note the bulk
    /// bar stets has the same (absent) prior and `registerResolutionUndo`'s
    /// `.open` arm simply returns for all of them. A stet OVER a resolution
    /// arrives one row at a time.
    public func stetAnnotation(
        id: String, userResponse: String? = nil,
        undoManager: UndoManager? = nil
    ) async throws {
        // Captured BEFORE the append, from an UNFILTERED query — the default
        // `[.open]` filter hides every status this restore is about
        // (M5-AN-002).
        let prior = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }

        try await appendLifecycleOp(
            kind: .annotationStet,
            sourceAnnotationId: id,
            userResponse: userResponse)

        // ⌘Z puts back what the stet displaced (#41 A2); ⇧⌘Z re-stets with
        // the original userResponse.
        registerResolutionUndo(
            undoManager, actionName: "Stet Note", id: id,
            settled: .stetted, drifted: .stet, prior: prior,
            redo: { doc, undoManager in
                try await doc.stetAnnotation(
                    id: id, userResponse: userResponse, undoManager: undoManager)
            })
    }

    public func archiveAnnotation(
        id: String, undoManager: UndoManager? = nil
    ) async throws {
        // Reject's capture (#128): the answer an archive may displace.
        let prior = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }
        try await appendLifecycleOp(
            kind: .claudeArchive,
            sourceAnnotationId: id,
            userResponse: nil)

        registerResolutionUndo(
            undoManager, actionName: "Archive Note", id: id,
            settled: .archived, drifted: .archive, prior: prior,
            redo: { doc, undoManager in
                try await doc.archiveAnnotation(id: id, undoManager: undoManager)
            })
    }

    /// Reject's, archive's and stet's ⌘Z — **one ⌘Z undoes one decision**
    /// (RULING-22). The manuscript lets the writer answer over an answer, so
    /// a bare reopen would throw away the earlier answer too: #41 A2 fixed
    /// that for stet, #128 for reject and archive (M5-AN-060, M5-AN-069; the
    /// figure verbs' `registerSettlingUndo` is the same rule).
    ///
    /// At fire time, while the note still shows `settled` (else decline out
    /// loud with `drifted`, #51): reopen it, then put back `prior` — its
    /// status and its words — as one status-only lifecycle op. An open prior
    /// needs nothing more. `AnnotationInverse.reopenOp` and
    /// `reopenAnnotation(id:)` stay untouched (tripwire 19; the phone's Reopen
    /// means "reopen this"). ⇧⌘Z runs `redo` with the LIVE undo manager so
    /// the pair re-arms (`[weak undoManager]`: NSUndoManager retains it).
    private func registerResolutionUndo(
        _ undoManager: UndoManager?, actionName: String, id: String,
        settled: AnnotationStatus, drifted: UndoDecline, prior: Annotation?,
        redo: @escaping @MainActor (Document, UndoManager?) async throws -> Void
    ) {
        let priorStatus = prior?.status
        let priorResponse = prior?.userResponse
        OpUndoRegistrar.register(
            undoManager, actionName: actionName, target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                guard doc.undoTargetStillShows(settled, id: id) else {
                    documentLog.error("\(actionName, privacy: .public) undo: \(id, privacy: .public) drifted — ignoring")
                    doc.declineUndo(drifted)
                    return
                }
                // The put-back WAITS on the reopen having landed: if it
                // failed, nothing moved, so nothing else is said or done.
                do {
                    try await doc.reopenAnnotation(id: id)
                } catch let refusal as PostureRefusal {
                    doc.declineUndo(refusal.undoDecline)
                    return
                } catch {
                    documentLog.error("\(actionName, privacy: .public) undo: the reopen for \(id, privacy: .public) failed: \(error.localizedDescription, privacy: .public) — nothing moved")
                    return
                }
                guard doc.undoTargetStillShows(.open, id: id) else { return }

                let kind: OpKind
                switch priorStatus {
                case .accepted: kind = .claudeAccept
                case .rejected: kind = .claudeReject
                case .archived: kind = .claudeArchive
                case .stetted:  kind = .annotationStet
                case .open, nil: return
                }
                do {
                    try await doc.appendLifecycleOp(
                        kind: kind, sourceAnnotationId: id,
                        userResponse: priorResponse)
                } catch {
                    // LOUD: the note is open with its earlier answer missing,
                    // which from the writer's side reads exactly like the
                    // defect this fixes (#41's final review).
                    documentLog.error("\(actionName, privacy: .public) undo: putting back the prior \(String(describing: priorStatus), privacy: .public) for \(id, privacy: .public) failed: \(error.localizedDescription, privacy: .public) — the note is back but open")
                    doc.declineUndo(.putBack)
                }
            },
            redo: { [weak undoManager] doc in
                await doc.refusingLoudly { try await redo(doc, undoManager) }
            })
    }

    // MARK: - Triage (the mark, not a resolution)

    /// **Triage** — what the writer intends to DO about a note they are still
    /// holding (spec §5): `do`, `decline`, `discuss`, or `nil` for untriaged.
    /// This is how a writer plans a pass over a queue rather than answering it
    /// note by note in arrival order.
    ///
    /// It is NOT a resolution and must never read as one. `.annotationTriage`
    /// is outside `lifecycleOpKinds` (Task 1's deriver indexes marks
    /// separately), so a mark can neither displace a resolution nor be
    /// displaced by one, and a triaged note stays exactly as open as it was.
    ///
    /// A RESOLVED note takes a mark too, deliberately: the mark is metadata,
    /// and a note the writer let stand can still be worth marking `discuss`
    /// for the conversation that follows. Refusing here would make them reopen
    /// a note they had already settled just to label it.
    ///
    /// Loud no-op when the projection does not hold the id (unknown, or
    /// withdrawn) — a mark op naming a note nobody can see would sit in the
    /// log forever marking nothing.
    public func triageAnnotation(
        id: String, mark: TriageMark?, undoManager: UndoManager? = nil
    ) async throws {
        // The posture door (P3c Task 5). A mark is not a resolution, but it is
        // a disposition all the same: it settles what somebody's note is FOR.
        try requireDispositionPermitted(.annotationTriage)
        // Unfiltered: `annotations()` defaults to `[.open]`, and a resolved
        // note is a legitimate target (M5-AN-002, the documented footgun).
        // This query is doing two jobs — the existence guard, and reading the
        // mark ⌘Z has to put back.
        let current = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }
        guard let current else {
            documentLog.error("triageAnnotation: \(id, privacy: .public) is not in the projection — ignoring")
            return
        }
        let priorMark = current.triage

        let op = Op(
            opId: ULID.generate(),
            docId: docId, at: Date(),
            device: device, session: session,
            kind: .annotationTriage, changes: [], sequence: nil,
            provenance: Op.Provenance(
                sessionId: session,
                sourceAnnotationId: id,
                triageMark: mark?.rawValue))
        try await appendAnnotationOpInternal(op)

        // ⌘Z: undo appends another triage carrying the mark the note had
        // BEFORE this one — not a clear. Marking `do`, changing your mind to
        // `discuss` and pressing ⌘Z must leave `do` standing; blanket-clearing
        // would take a decision the writer never asked to undo (M5-AN-036's
        // lesson in the mark's own key). `nil` is a legitimate prior state and
        // the factory writes it as one.
        //
        // Redo re-marks with the LIVE undo manager so ⇧⌘Z re-arms a fresh
        // pair (reject's precedent — indefinite cycling; `[weak undoManager]`
        // because NSUndoManager retains the closure).
        OpUndoRegistrar.register(
            undoManager, actionName: "Triage Note", target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                // Fire-time re-check with a LOUD decline (RULING-22,
                // `stetAnnotation`'s shape): if a peer has re-marked the note
                // since, reverting would overwrite their mark with
                // capture-time state, and declining silently is the Edit menu
                // saying "Undo Triage Annotation" and doing nothing.
                let live = doc.annotations(filter: AnnotationFilter(statuses: nil))
                    .first { $0.id == id }
                guard let live, live.triage == mark else {
                    // `declineUndo`, not `notifyWriter` (#41 A1): bulk triage
                    // marks a whole selection, so one ⌘Z fires this per note.
                    documentLog.error("triageAnnotation undo: \(id, privacy: .public) drifted (\(String(describing: live?.triage), privacy: .public)) — ignoring")
                    doc.declineUndo(.triage)
                    return
                }
                let revert = AnnotationInverse.triageRevertOp(
                    annotationId: id, priorMark: priorMark,
                    docId: doc.docId, device: doc.device, session: doc.session)
                await doc.refusingLoudly {
                    try doc.requireDispositionPermitted(.annotationTriage)
                    try await doc.appendAnnotationOpInternal(revert)
                }
            },
            redo: { [weak undoManager] doc in
                await doc.refusingLoudly {
                    try await doc.triageAnnotation(
                        id: id, mark: mark, undoManager: undoManager)
                }
            })
    }

    /// Appends the compensating reopen for a rejected / archived / withdrawn
    /// annotation. Loud no-op (log + return, never throw/crash) when the current
    /// derived status no longer matches what's being undone — a stale ⌘Z after
    /// another device already acted. The reopen decision lives in the shared
    /// `AnnotationInverse` factory (cross-surface contract, tripwire 19); this
    /// method owns only the current-status query the factory is fed.
    public func reopenAnnotation(id: String) async throws {
        // Decline atomically on a husked doc (whole-branch review, 2026-07-11):
        // a compound-undo hop resuming after `close()` husked must not append a
        // reopen op-side while the paired text restore no-ops (isClosed-guarded).
        // Sibling of the `appendTaskOpInternal` guard.
        if rejectMutationIfNotWritable("reopenAnnotation") { return }
        let current = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }
        let undoneKind: OpKind
        switch current?.status {
        case .rejected: undoneKind = .claudeReject
        case .archived: undoneKind = .claudeArchive
        case .stetted:  undoneKind = .annotationStet
        case nil:
            // Absent from the projection — withdrawn iff the deriver's own
            // walk says so (`isWithdrawn`, judged by `annotationAmendments`);
            // otherwise the id is unknown (never existed, or already reopened
            // by another device). Never the raw latest op: since ruling P a
            // reopen the deriver does not honour reaches the mirror, and read
            // raw it would make her Restore a silent no-op.
            guard isWithdrawn(annotationId: id) else {
                documentLog.error("reopenAnnotation: \(id, privacy: .public) unknown or not withdrawn — ignoring")
                return
            }
            undoneKind = .annotationWithdraw
        default:
            documentLog.error("reopenAnnotation: \(id, privacy: .public) status drifted (\(String(describing: current?.status), privacy: .public)) — ignoring")
            return
        }
        // **The door, by what this reopen undoes** (ruling P, P3c plan 2).
        // Undoing a disposition — an archive, a rejection, a stet — settles
        // the note again, which is the writer's act: the stamp is asked, as
        // for every disposition. Undoing a withdrawal is the ownership rule's,
        // asked below of the op itself once it exists.
        if undoneKind != .annotationWithdraw {
            try requireDispositionPermitted(.annotationReopen)
        }
        let built: Op?
        if undoneKind == .annotationWithdraw {
            built = restoreOp(annotationId: id)
        } else if case .op(let op) = AnnotationInverse.reopenOp(
            undoing: undoneKind, annotationId: id, currentStatus: current?.status,
            docId: docId, device: device, session: session) {
            built = op
        } else {
            built = nil
        }
        guard let op = built else {
            documentLog.error("reopenAnnotation: factory declined for \(id, privacy: .public) — ignoring")
            return
        }
        if undoneKind == .annotationWithdraw {
            try requireRestoreHonoured(op)
        }
        try await appendAnnotationOpInternal(op)
    }

    /// The compensating reopen for an *accepted* annotation that moved no
    /// manuscript text — a comment, a query, a craft note (Denver's 2026-08-18
    /// ruling), or a suggestion whose accept was status-only because its
    /// splice was already in the text (R-B, 2026-11-12). ⌘Z's alone: `acceptAnnotation`'s registration is the only
    /// caller, and it has already re-checked the live status by the time it
    /// gets here.
    ///
    /// **Deliberately NOT folded into `reopenAnnotation(id:)`.** That verb is
    /// the annotations pane's Reopen and the phone's as well as ⌘Z's, and
    /// widening its status switch to `.accepted` would offer Reopen on an
    /// accepted *suggestion*, whose inverse must also restore the spliced
    /// prose (`revertAcceptedAnnotation`). This caller knows it is holding a
    /// textless kind; that verb's callers do not — so M5-AN-034 ("reopen acts
    /// only from .rejected, .archived, .stetted and withdrawn") stays exactly
    /// as true as it was.
    ///
    /// **The textlessness is verified here, not trusted from the caller.** The
    /// name says what this verb is for and today's one caller honours it, but a
    /// second caller handed an accepted SUGGESTION would leave the manuscript
    /// rewritten with the note open again — the exact defect
    /// `AnnotationInverse.reopenOp`'s default refusal exists to prevent,
    /// arriving through the one door built to bypass it. So the kind is read
    /// off the creation op (`acceptAnnotation`'s own three lines) and a
    /// suggestion is refused before the factory is asked. A guard the type
    /// cannot enforce belongs in the function, not in its name.
    ///
    /// Loud no-op rather than a throw on every refusal, `reopenAnnotation`'s
    /// contract: an undo action can outlive the state it captured.
    internal func reopenAcceptedTextlessAnnotation(id: String) async throws {
        // The husk decline, atomically — `reopenAnnotation`'s sibling guard.
        if rejectMutationIfNotWritable("reopenAcceptedTextlessAnnotation") { return }
        try requireDispositionPermitted(.annotationReopen)
        // The kind gate, ahead of everything: an unknown id, a non-annotation
        // op, or a suggestion all stop here. `acceptAnnotation` resolves the
        // kind exactly this way, from the CREATION op rather than from the
        // projection, because that is where the kind lives.
        guard let creation = _opLogMirror.first(where: { $0.opId == id }),
              let kind = AnnotationKind.fromOpKind(creation.kind) else {
            documentLog.error("reopenAcceptedTextlessAnnotation: \(id, privacy: .public) is not a note creation op — ignoring")
            return
        }
        // One exception, checked rather than trusted: a suggestion whose
        // NEWEST accept is status-only (R-B's guard, hardening 11-11 Task 5)
        // spliced nothing, so the bare reopen IS that accept's whole inverse
        // (ruling 4b: its ⌘Z reopens and leaves the text). Any other accepted
        // suggestion is refused here, as before.
        let newestAccept = SuggestionSplice.newestAccept(annotationId: id, in: _opLogMirror)
        guard kind != .suggestedChange || newestAccept?.changes.isEmpty == true else {
            documentLog.error("reopenAcceptedTextlessAnnotation: \(id, privacy: .public) is a suggestion — a bare reopen would leave the splice in the manuscript; revertAcceptedAnnotation is its inverse")
            return
        }
        let current = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }
        guard case .op(let op) = AnnotationInverse.reopenOp(
            undoing: .claudeAccept, annotationId: id, currentStatus: current?.status,
            acceptSplicedManuscriptText: false,
            docId: docId, device: device, session: session) else {
            documentLog.error("reopenAcceptedTextlessAnnotation: factory declined for \(id, privacy: .public) (status \(String(describing: current?.status), privacy: .public)) — ignoring")
            return
        }
        try await appendAnnotationOpInternal(op)
    }

    /// The Deleted view's content (RULING-34): annotations the writer
    /// withdrew, recoverable later via `reopenAnnotation`. Derived from the
    /// live mirror on each call — the list is small and the view is cold.
    public func withdrawnAnnotations() -> [AnnotationDeriver.WithdrawnAnnotation] {
        AnnotationDeriver.deriveWithdrawn(
            ops: _opLogMirror, amendments: annotationAmendments)
    }

    /// The pane's Reopen (RULING-29): `reopenAnnotation` wrapped in a ⌘Z pair.
    /// Undo re-applies the PRIOR resolution whole — a reject returns with its
    /// written reason, and so does a stet (RULING-31's history is the
    /// projection's job; undo's job is fidelity). Statuses without a clean
    /// prior resolution to re-apply (withdrawn) fall through to the plain
    /// reopen, un-registered.
    public func reopenAnnotation(id: String, undoManager: UndoManager?) async throws {
        let prior = annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }
        try await reopenAnnotation(id: id)
        guard let priorStatus = prior?.status,
              priorStatus == .rejected || priorStatus == .archived
                || priorStatus == .stetted else { return }
        let priorResponse = prior?.userResponse
        OpUndoRegistrar.register(
            undoManager, actionName: "Reopen Note", target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                // The re-apply lands only over the `.open` this Reopen left
                // (#51). A note that moved since — stetted, accepted, archived
                // or withdrawn on another device — is not this undo's to
                // overwrite with the resolution it had before.
                guard doc.undoTargetStillShows(.open, id: id) else {
                    documentLog.error("reopenAnnotation undo: \(id, privacy: .public) drifted — ignoring")
                    doc.declineUndo(.reopen)
                    return
                }
                await doc.refusingLoudly {
                    switch priorStatus {
                    case .rejected:
                        try await doc.rejectAnnotation(id: id, userResponse: priorResponse)
                    case .archived:
                        try await doc.archiveAnnotation(id: id)
                    case .stetted:
                        try await doc.stetAnnotation(id: id, userResponse: priorResponse)
                    default:
                        break
                    }
                }
            },
            redo: { [weak undoManager] doc in
                await doc.refusingLoudly {
                    try await doc.reopenAnnotation(id: id, undoManager: undoManager)
                }
            })
    }

    /// Whether the note `id` still shows `status` — the fire-time re-check of
    /// the reject, archive and pane-Reopen undos (#51). Unfiltered, because
    /// the default `[.open]` filter hides every resolved status (M5-AN-002); a
    /// withdrawn note is absent from the projection and so never matches.
    private func undoTargetStillShows(_ status: AnnotationStatus, id: String) -> Bool {
        annotations(filter: AnnotationFilter(statuses: nil))
            .first { $0.id == id }?.status == status
    }

    /// Shared tail for annotation-only ops (reopen, edit-revert): persist,
    /// mirror, mark the sticky flag, invalidate caches. Never touches manuscript
    /// text — the manuscript-mutating accept path keeps its own bespoke tail.
    internal func appendAnnotationOpInternal(_ op: Op) async throws {
        // The funnel guards, so every public verb that reaches the op log
        // through it (reopen, edit-revert, withdraw…) is covered at one place
        // rather than each remembering. Recovery arm only: M5-AN-048 pins
        // withdraw and edit as appending to a CLOSED doc.
        if rejectMutationIfReadOnlyRecovery("appendAnnotationOpInternal") { return }
        try await opStore.append(op)
        appendToMirror(op)
        _hasAnyAnnotationOps = true
        invalidateAnnotationsCache()
        invalidateTasksCache()
        announceAnnotationsChanged()
    }

    /// Shared helper for reject/archive (and the paragraph-deletion sweep in
    /// T12, which uses `synthesisSource = "paragraph_deleted"`).
    ///
    /// `internal` (not `private`) so `restoreToOpUndoable`'s undo closure can
    /// append a status-only re-accept (`.claudeAccept` with empty `changes`) —
    /// the deriver folds only `changes` for text, so an empty-changes accept is
    /// a pure status transition back to `.accepted`, the exact mirror of D3's
    /// empty-changes `claudeAcceptRevert` reopen.
    ///
    /// It takes no `changes`: every line it writes is status only. The
    /// lines that change text are built elsewhere, by the writer's own Accept
    /// and Revert.
    ///
    /// `announcing` is the one seam in the announce contract, and it exists for
    /// a caller that appends N ops for ONE writer-visible event: the deletion
    /// sweep, which archives every note orphaned by a burst of paragraph
    /// deletions. Every receiver of `.maughamAnnotationsChanged` walks the
    /// whole project, so a sweep of a dozen notes posting a dozen times is a
    /// dozen project walks for a single act. Pass `false` and announce ONCE
    /// after the loop — never to skip announcing altogether.
    /// `AnnotationChangeEventTests` polices both halves: the funnel still
    /// announces by default, and the sweep is the only site that suppresses it.
    /// **An automation of the writer's hand asked to write where it may
    /// not** (final fix wave, W4). Its one caller, the orphan sweep, logs it
    /// and moves on, which is the whole intent: the tidying is not urgent and
    /// the author's own Mac does it anyway.
    internal struct AutomationNotPermitted: LocalizedError {
        let kind: OpKind
        var errorDescription: String? {
            "this Mac may not write \(kind.rawValue) here, "
                + "so the app left the note as it was"
        }
    }

    /// **A disposition this device's own hand may not write here** (P3c Task
    /// 5) — Accept, Reject, Revert, Stet, Archive, Triage or Reopen, asked of a
    /// document whose stamp says this Mac is a reviewer here, or an author of
    /// other pieces.
    ///
    /// The P3a automation guard (`AutomationNotPermitted`) widened from the
    /// app's own tidying to every caller: the surfaces HIDE these verbs where
    /// the posture forbids them, and this is the door behind them, so a stale
    /// row, a margin card drawn before a demotion landed, or a ⌘Z registered
    /// while this Mac could still write does not append a line every read then
    /// sets aside. Thrown BEFORE any write — nothing reaches the op log, the
    /// mirror or the manuscript. A separate type rather than that one, because
    /// its sentence is about tidying the app declined to do, and these are
    /// the writer's own presses.
    internal struct PostureRefusal: LocalizedError, Equatable {
        let kind: OpKind
        /// What the sentence says was left alone — the note, for a disposition;
        /// the text, for a restore (P3c whole-branch fix wave, C1).
        var leftAsItWas: String = "the note"
        /// Why, where the reason is not this Mac's rung (P3 plan 3 Task 5).
        var cause: Cause = .notPermitted
        /// What `refusingLoudly` says when this refusal declines a ⌘Z/⇧⌘Z.
        /// The stamp's refusal is about answering notes; the host's
        /// yield-aware `mayWrite` refusal (#79) is about the piece's TEXT, and
        /// says the restore door's sentence (batch-c ruling: no new case).
        var undoDecline: UndoDecline = .notPermitted

        enum Cause: Equatable {
            /// The door's own answer: this Mac may not write this here.
            case notPermitted
            /// **Her Restore was hers to make, and another device's Delete
            /// sorts after it** — clock skew between two Macs, and nothing
            /// about her permit. Only ever set by `requireRestoreHonoured`,
            /// and only where the same reopen WOULD be honoured without the
            /// later-sorting withdrawals, so it is never said about a note
            /// that was not hers to restore.
            case deletedAgainElsewhere
            /// **This Mac may not change this text** (told-not-silent plan 2,
            /// Use The Other): a text write refused by the stamp or the
            /// window's yield, said in the restore door's words
            /// (`RewindWindow.refusedRestoreSentence`), never an op kind's.
            case textNotPermitted
        }

        /// A refused text write's sentence, verbatim — the restore door's.
        static let textNotPermittedSentence =
            "This Mac may not change this text, so it was left as it was."

        /// The skew case's sentence (P3 plan 3 Task 5), verbatim.
        static let deletedAgainElsewhereSentence =
            "Another device deleted this note after you restored it. "
            + "Restore it again to keep it."

        var errorDescription: String? {
            switch cause {
            case .deletedAgainElsewhere:
                return Self.deletedAgainElsewhereSentence
            case .textNotPermitted:
                return Self.textNotPermittedSentence
            case .notPermitted:
                return "this Mac may not write \(kind.rawValue) here, "
                    + "so \(leftAsItWas) was left as it was"
            }
        }
    }

    /// **The host's half of a text-writing disposition** (#79): `mayWrite` is
    /// the window's yield-aware posture (`.writeText`), handed in because this
    /// file may not ask the posture (tripwire 51). `nil` asks nothing.
    /// `cause` is what the refusal says: the default keeps a suggestion's
    /// sentence as it was; Use The Other passes `.textNotPermitted`.
    internal static func requireYieldAwareWrite(
        _ mayWrite: (@MainActor () -> Bool)?, kind: OpKind,
        cause: PostureRefusal.Cause = .notPermitted
    ) throws {
        if let mayWrite, !mayWrite() {
            throw PostureRefusal(
                kind: kind, leftAsItWas: "the text", cause: cause,
                undoDecline: .suggestionNotPermitted)
        }
    }

    /// **A press refused when a merge changed its paragraph** (plan 4,
    /// whole-branch review C1). Accept and Revert save the writer's unsaved
    /// typing first, and that save waits for a merge in flight; `seen` is the
    /// paragraph as the writer had it before the wait, `now` as it stands
    /// after. The writer's own typing does not change the live text, so they
    /// differ only where the merge brought words the writer never had on the
    /// screen — written over, those words would leave as the press's `prior`
    /// with no note. Visible text, as the fold compares it: a merge that only
    /// moved an anchor changed nothing the writer could see.
    internal static func refuseIfChangedDuringThePress(seen: String?, now: String) throws {
        guard let seen, Deriver.visibleText(seen) == Deriver.visibleText(now) else {
            throw AnnotationAcceptError.paragraphChangedDuringThePress
        }
    }

    /// **The door** (P3c Task 5): throw `PostureRefusal` unless this device's
    /// own hand may write `kind` here. The stamp is the one answer — resolved
    /// at load by `OpLogStore.localWritePermit` and re-stamped on every trust
    /// change by the posture door (P3c Task 2), so a demotion arriving
    /// mid-session closes it at the next press and a promotion reopens it.
    internal func requireDispositionPermitted(_ kind: OpKind) throws {
        guard localWritePermit.allows(.op(Self.dispositionProbe(kind))) == .yes else {
            throw PostureRefusal(kind: kind)
        }
    }

    /// **The line a disposition door asks the stamp about** — the kind
    /// itself, except a reopen (ruling P, P3c plan 2). The table files
    /// `annotationReopen` with edit and withdraw, because the partition cannot
    /// see what a reopen undoes; asked about itself it would answer the
    /// reviewer row, and a reviewer could reopen the root's archive through a
    /// door that looked shut. Every caller of a DISPOSITION door with a reopen
    /// is undoing a disposition (a withdrawal's undo asks
    /// `requireAmendmentHonoured` instead), so it is asked as the stet it is
    /// the sibling of — `Posture.dispose`'s own probe.
    private static func dispositionProbe(_ kind: OpKind) -> OpKind {
        kind == .annotationReopen ? .annotationStet : kind
    }

    /// **The restore door** (ruling P, controller Ruling D): throw
    /// `PostureRefusal` unless the deriver, handed this reopen, would bring
    /// the note back — asked of the deriver's own walk
    /// (`AnnotationDeriver.isWithdrawn` over the mirror plus this op, judged by
    /// `annotationAmendments`), never restated here. So her own Delete is hers
    /// to undo whatever her rung, the root's Delete of her note is not, and a
    /// note somebody else deleted is not hers to restore.
    ///
    /// **The skew case has its own sentence** (P3 plan 3 Task 5). The deriver
    /// walks a note's withdrawals and reopens in opId order, and an opId is
    /// its WRITER's clock: another Mac whose clock runs ahead can have a
    /// Delete in the mirror that sorts after the reopen minted here now. Her
    /// Restore is then refused for order, not for permission, and telling her
    /// *this Mac may not* would be the wrong sentence. So the refusal asks the
    /// deriver once more, over the WHOLE mirror plus a PROBE copy of her
    /// reopen whose opId sorts after every op on this note: if that probe
    /// brings the note back, the only thing standing in her way is order, and
    /// the cause says so. Never where the latest Delete is not hers to undo —
    /// somebody else's note, or the root's Delete of hers sorting last under a
    /// fast clock (fix wave, RP-1): the probe is refused there too, so the
    /// ordinary sentence stands and Restore is hidden. The reopen's opId is
    /// NOT re-minted to sort later: that would be a second opinion about
    /// order, in the writer's name; the probe is asked and never appended.
    internal func requireRestoreHonoured(_ reopen: Op) throws {
        guard let src = reopen.provenance?.sourceAnnotationId else { return }
        guard AnnotationDeriver.isWithdrawn(
            annotationId: src, in: _opLogMirror + [reopen],
            amendments: annotationAmendments)
        else { return }
        // Judged by ORDER, never by deletion (whole-branch review, RP-1): a
        // PROBE copy of this reopen, identical but for an opId that sorts
        // after every op on this note, asked of the FULL mirror. Dropping the
        // later-sorting withdrawals instead also dropped a later Delete that
        // is not hers to undo (the root's, under a fast clock), and drew
        // Restore over a press the door then refused. The minted reopen is
        // untouched — no second opinion about order is written anywhere.
        let latestOnThisNote = _opLogMirror
            .filter { $0.provenance?.sourceAnnotationId == src }
            .map(\.opId)
            .max() ?? reopen.opId
        let probe = reopen.withReplacedOpId(max(latestOnThisNote, reopen.opId) + "~")
        let honouredInItsPlace = !AnnotationDeriver.isWithdrawn(
            annotationId: src, in: _opLogMirror + [probe],
            amendments: annotationAmendments)
        throw PostureRefusal(
            kind: reopen.kind,
            cause: honouredInItsPlace ? .deletedAgainElsewhere : .notPermitted)
    }

    /// **Whether Restore on a deleted note would be honoured, and on what
    /// footing** (P3c plan 2 Task 8, carried from Task 2's re-review).
    ///
    /// Restore used to be DRAWN by display name (`AnnotationOwnership.isOwn`
    /// over `WithdrawnAnnotation.withdrawnBy`) while the door above decides
    /// by KEY — the deriver's own walk, whose same-person arm is the trust
    /// table's `sameWriter`. Where the root and a reviewer share a display
    /// name, the root's Delete of her note drew Restore and the door refused
    /// it. This asks the DOOR's own question of the op the door would be
    /// handed (`requireRestoreHonoured`, the reopen `AnnotationInverse` mints
    /// for a withdrawal), so the drawing and the act cannot disagree; nothing
    /// here restates the rule.
    enum RestoreStanding: Equatable {
        /// The door would refuse it: not withdrawn here, a husk, or a Delete
        /// that is not hers to undo.
        case refused
        /// Honoured only because she is the same writer as the one who deleted
        /// it — the ownership arm, which every rung holds (the reviewer row,
        /// like Edit and Delete of her own note).
        case asTheDeleter
        /// Honoured on author rights over this document's notes — a
        /// disposition's footing, which the window's posture may still hide
        /// (the root's cooperative yield).
        case withAuthorRights
    }

    ///
    /// **Memoised per derive** (P3 plan 3 Task 5): the pane asks this once per
    /// Deleted row per redraw, and each answer is two walks of the mirror.
    /// The answer turns on the mirror and the amendment table and nothing
    /// else a redraw can change (the reopen it judges is this device's own,
    /// minted fresh, and only its opId varies), so `restoreStandingMemo` is
    /// cleared wherever either changes — `invalidateRestoreStandingMemo()`'s
    /// callers, which are exactly the sites that assign or append to
    /// `_opLogMirror` or assign `annotationAmendments`. `isClosed` and the
    /// recovery flag are asked BEFORE the memo, so a husk never answers from it.
    ///
    /// The skew refusal (`PostureRefusal.Cause.deletedAgainElsewhere`) DRAWS
    /// Restore: its sentence asks her to restore it again, the right is hers,
    /// and only the order stood in the way. Every other refusal hides it.
    func restoreStanding(annotationId id: String) -> RestoreStanding {
        guard !isClosed, !isReadOnlyRecovery else { return .refused }
        if let memo = restoreStandingMemo[id] { return memo }
        restoreStandingWalksForTesting += 1
        let answer = restoreStandingWalk(annotationId: id)
        restoreStandingMemo[id] = answer
        return answer
    }

    private func restoreStandingWalk(annotationId id: String) -> RestoreStanding {
        guard isWithdrawn(annotationId: id),
              let reopen = restoreOp(annotationId: id)
        else { return .refused }
        do {
            try requireRestoreHonoured(reopen)
        } catch let refusal as PostureRefusal where refusal.cause == .deletedAgainElsewhere {
            // Hers to restore; drawn on the footing it would be honoured on.
        } catch {
            return .refused
        }
        return annotationAmendments.honoursAsDisposition(reopen)
            ? .withAuthorRights : .asTheDeleter
    }

    /// The reopen a Restore appends — `AnnotationInverse`'s, for a withdrawal.
    /// The one builder `reopenAnnotation`'s withdrawal arm and
    /// `restoreStanding` share, so the op judged for the drawing is the op the
    /// door is handed.
    internal func restoreOp(annotationId id: String) -> Op? {
        guard case .op(let op) = AnnotationInverse.reopenOp(
            undoing: .annotationWithdraw, annotationId: id, currentStatus: nil,
            docId: docId, device: device, session: session) else { return nil }
        return op
    }

    /// **⌘Z and ⇧⌘Z's half of the door** (P3c Task 5). An undo registered
    /// while this Mac could write here can fire after it no longer may; the
    /// compensating op is refused like any other press, and the refusal is
    /// SAID (`declineUndo(refusal.undoDecline)`, `.notPermitted` unless a
    /// host's `mayWrite` refused) rather than swallowed — the Edit
    /// menu named the act, the writer pressed it, and a silent no-op is the
    /// control not doing what it says (RULING-22's shape). Every other error
    /// keeps the `try?` it replaced: those closures' other failures were
    /// already their own business.
    internal func refusingLoudly(_ work: @MainActor () async throws -> Void) async {
        do {
            try await work()
        } catch let refusal as PostureRefusal {
            declineUndo(refusal.undoDecline)
        } catch let refusal as AnnotationRevertError {
            declineUndo(refusal.undoDecline)
        } catch is AnnotationAcceptError {
            // A suggestion's undo or redo whose paragraph changed since: the
            // Edit menu named the act, so it is said too.
            declineUndo(.suggestionMoved)
        } catch {
            documentLog.error("note undo/redo failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    internal func appendLifecycleOp(
        kind: OpKind,
        sourceAnnotationId: String,
        userResponse: String?,
        synthesisSource: SynthesisSource? = nil,
        // **Before `announcing:`, deliberately.** `AnnotationChangeEventTests
        // .test_theOnlySitesThatSuppressTheAnnounceBatchItInstead` pins the
        // sweep's call as ending `announcing: false)` — pinned to the closing
        // paren, because its own comment records that a looser match stayed
        // green when the argument was flipped to `true`. A new parameter added
        // after it would break that premise without breaking anything it is
        // about, so this one goes in front.
        automation: Bool = false,
        announcing: Bool = true
    ) async throws {
        // The other annotation funnel (reject / archive / the deletion sweep).
        // Recovery arm only: M5-AN-048 pins archive and reject as appending to
        // a CLOSED doc.
        if rejectMutationIfReadOnlyRecovery("appendLifecycleOp") { return }
        // **The app's own tidying is the writer's hand, and is not done at
        // all where this device may not make them** (final fix wave, W4 —
        // Task 8's rule; the orphan sweep is the one automation that reaches
        // this funnel).
        //
        // ONE flag rather than a device argument plus a guard at the site,
        // because two things to remember is one thing to forget. The throw
        // is what the sweep already handles: it logs and carries on, which
        // is right — a reviewer's Mac declining to tidy somebody else's
        // piece has lost nothing, and the piece's own author's Mac archives
        // the same notes the next time she opens it.
        let signing = automation
            ? Document.authorEmissionDevice(loadedAs: device)
            : device
        // …and since P3c Task 5, not made by ANY caller where this device may
        // not make them: every kind this funnel writes is a disposition or an
        // accept (reject, archive, stet, the restores ⌘Z puts back), so the
        // one question is asked here for all of them. The automation keeps
        // its own error, which the sweep catches by type.
        if localWritePermit.allows(.op(Self.dispositionProbe(kind))) != .yes {
            if automation { throw AutomationNotPermitted(kind: kind) }
            throw PostureRefusal(kind: kind)
        }
        let op = Op(
            opId: ULID.generate(),
            docId: docId, at: Date(),
            device: signing, session: session,
            kind: kind, changes: [], sequence: nil,
            provenance: Op.Provenance(
                sessionId: session,
                synthesisSource: synthesisSource,
                sourceAnnotationId: sourceAnnotationId,
                userResponse: userResponse)
        ).markedStepTwo()
        try await opStore.append(op)
        appendToMirror(op)
        _hasAnyAnnotationOps = true
        invalidateAnnotationsCache()
        invalidateTasksCache()
        if announcing { announceAnnotationsChanged() }
    }

    /// Merge a fresh sweep reason into any pending one. The merge unions
    /// the removed sets so multiple deletion paths between two
    /// `flushBurstNow` runs accumulate correctly.
    internal func flagSweep(_ reason: SweepReason) {
        if let existing = _pendingSweep {
            _pendingSweep = existing.merging(reason)
        } else {
            _pendingSweep = reason
        }
    }

    /// **The pending sweep, less what came back** (recorded, not guessed,
    /// plan 1 Task 5): an id flagged when its paragraph left and back on the
    /// page since (⌘Z, a cut's paste, `returnParagraph`) is no orphan, so the
    /// two sites that run `_pendingSweep` (the burst and the merge) drop it
    /// first. Nil when nothing is left to sweep. The sweep itself still
    /// archives exactly the set it is handed (M5-AN-042): this only decides
    /// what goes in it, and never adds an id for being absent.
    internal func pendingSweepLessWhatStands(_ reason: SweepReason) -> SweepReason? {
        let gone = reason.removed.subtracting(sequence)
        return gone.isEmpty ? nil : SweepReason(removed: gone, cause: reason.cause)
    }

    /// Auto-archive any open annotations anchored to paragraphs that the
    /// caller observed being removed. Synthesizes `claude_archive` lifecycle
    /// ops with `provenance.synthesisSource = "paragraph_deleted"` for
    /// forensic context.
    ///
    /// The `reason.removed` set is the *exact* group of paragraph ids
    /// whose annotations should be archived — not "anything not in
    /// `sequence`." This matters for transient `Document` instances loaded
    /// by `withAnnotationDocument`: their reconstructed sequence can be a
    /// strict subset of the live Document's in-memory sequence, and
    /// archiving every annotation not in the reconstruction would falsely
    /// vanish open annotations the live editor is still working on.
    ///
    /// Runs from flushBurstNow (every 30s idle / 90s max during typing)
    /// and from external-change handlers. NOT scheduled from per-keystroke
    /// paragraph mutation — see setFullText for the cycle/reentrancy
    /// rationale.
    internal func sweepOrphanedAnnotations(reason: SweepReason) async {
        if !_annotationsCacheValid {
            rebuildAnnotationsCache()
        }
        let removed = reason.removed
        let orphans = _annotationsCache.filter { ann in
            ann.status == .open
                && ann.kind != .craftNote
                && (ann.paragraphId.map { removed.contains($0) } ?? false)
        }
        var archived = 0
        for orphan in orphans {
            do {
                // `announcing: false` — one deletion burst is ONE event to
                // every surface counting this project's notes, and each of
                // them walks the whole project to answer it. The announce is
                // batched below rather than skipped.
                // `automation: true` — this is the app tidying up after a
                // deletion, not the writer disposing of a note, so it signs
                // with the AUTHOR key and is not made at all on a device that
                // may not write a disposition here (final fix wave, W4).
                try await appendLifecycleOp(
                    kind: .claudeArchive,
                    sourceAnnotationId: orphan.id,
                    userResponse: nil,
                    synthesisSource: reason.cause,
                    automation: true,
                    announcing: false)
                // RULING-32: count what was actually archived, so the summary
                // at the next burst boundary reports a number the log agrees
                // with. Incremented on SUCCESS only — a swallowed append that
                // still bumped the count would tell the writer a note went
                // away that is still open in front of them.
                _sweptSinceLastReport += 1
                archived += 1
            } catch is AutomationNotPermitted {
                // **Expected, and therefore not an error** (P3b Task 10). A
                // reviewer's Mac may not write a disposition in a piece that
                // is not hers, so the app's own tidying up is simply not done
                // here — which is exactly what W4 built and what the author's
                // Mac will do instead. Logged at `error` it was one red line
                // PER ORPHAN, so a chapter's deletion burst filled the log
                // with a decision nothing had got wrong.
                documentLog.debug("sweepOrphanedAnnotations: this Mac may not archive \(orphan.id, privacy: .public) here; the author's Mac will")
            } catch {
                documentLog.error("sweepOrphanedAnnotations: archive append failed for \(orphan.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        // appendLifecycleOp already invalidates the cache on each call;
        // no extra invalidation needed here. The announce is the one thing it
        // did NOT do, and it is owed exactly once — and only if something was
        // really archived, on the same rule as `_sweptSinceLastReport`: a
        // sweep that swallowed every append changed nothing to hear about.
        if archived > 0 { announceAnnotationsChanged() }
    }

    /// **The notes come back with the paragraph** (recorded, not guessed,
    /// plan 1 Task 5; design part 3, call 8). The notes this Mac's own
    /// deletion sweep archived on a paragraph that has come back, each to be
    /// reopened by Maugham's own `.annotationReopen`, stamped
    /// `.paragraphDeleted` (RULING-25's return journey, `restoreToOp` step 9,
    /// for a departure). A note is owed when:
    /// - it is on a paragraph on the page;
    /// - its latest honoured lifecycle line is a sweep archive (a
    ///   `.claudeArchive` stamped `.paragraphDeleted`) that THIS Mac wrote
    ///   (`op.device` one of its two: the Document's, or the author's it
    ///   signs automation with). The writer's own archives carry no stamp and
    ///   stay archived (RULING-23); a rewind's (`.rewind`) are the rewind's;
    /// - the note was open when the sweeps archived it, in the log's order:
    ///   the honoured line before them is none, a reopen or an accept's
    ///   revert, never the writer's archive, reject, accept or stet, nor a
    ///   rewind's archive (a sweep on another Mac that had not heard of them
    ///   found it open; the writer had put it down);
    /// - and some line, by any device, marks the paragraph `restored` later
    ///   than the removal that archive answered (the latest removal of it
    ///   older than the archive; under clock skew, the oldest). Every line
    ///   in the mirror is one the load or merge applied: held and refused
    ///   lines never reach it (`OpLogStore.heldLines`), so a mark here is a
    ///   trusted one, folded by the deriver as it is read here.
    ///
    /// **Each archive has one answerer, its writer** (fix round 2): no two
    /// Macs reopen for one archive, a return needs no word from the Mac that
    /// made it, and a crash on either side is answered at its next load or
    /// merge. Once a reopen lands it is the latest line, and a second pass
    /// owes nothing. An archive whose writer can no longer write the piece
    /// stays archived: its Mac's reopen is refused at the permit like the
    /// sweep's own archive (`AutomationNotPermitted`), and no other Mac
    /// answers for it.
    ///
    /// Synchronous, so a caller asks before it suspends (the load adds no
    /// suspension point where nothing is owed). Cost where nothing is owed:
    /// one pass over the mirror reading two fields per line (any `restored`
    /// mark; any sweep archive this Mac wrote), stopping once both are seen;
    /// only then the archived notes and the lifecycle walk.
    internal func notesOwedReopening() -> [String] {
        guard _hasAnyAnnotationOps else { return [] }
        let mine: Set<String> = [device, Document.authorEmissionDevice(loadedAs: device)]
        var anyRestore = false, anyOwnSweepArchive = false
        for op in _opLogMirror {
            if !anyRestore, op.restored != nil, op.orderRule != nil { anyRestore = true }
            if !anyOwnSweepArchive, op.kind == .claudeArchive,
               op.provenance?.synthesisSource == .paragraphDeleted, mine.contains(op.device) {
                anyOwnSweepArchive = true
            }
            if anyRestore && anyOwnSweepArchive { break }
        }
        guard anyRestore && anyOwnSweepArchive else { return [] }

        func root(_ id: String) -> String { aliases[id] ?? id }
        let onPage = Set(sequence.map(root))
        let archived = annotations(filter: AnnotationFilter(statuses: [.archived])).filter {
            $0.paragraphId.map { onPage.contains(root($0)) } ?? false
        }
        guard !archived.isEmpty else { return [] }
        let wanted = Set(archived.map(\.id))
        let amendments = annotationAmendments
        var lifecycle: [String: [Op]] = [:]   // honoured, in opId order
        var restoredAt: [String: [String]] = [:]
        var removedAt: [String: [String]] = [:]
        for op in _opLogMirror {
            if op.orderRule != nil {
                for pid in op.restored ?? [] { restoredAt[root(pid), default: []].append(op.opId) }
                for removal in op.removed ?? [] {
                    removedAt[removal.isExact ? removal.paragraphId : root(removal.paragraphId), default: []]
                        .append(op.opId)
                }
            }
            if AnnotationDeriver.isHonouredLifecycleOp(op, amendments: amendments),
               let src = op.provenance?.sourceAnnotationId, wanted.contains(src) {
                lifecycle[src, default: []].append(op)
            }
        }
        func isSweepArchive(_ op: Op) -> Bool {
            op.kind == .claudeArchive && op.provenance?.synthesisSource == .paragraphDeleted
        }
        return archived.sorted(by: { $0.id < $1.id }).compactMap { note in
            let lines = (lifecycle[note.id] ?? []).sorted { $0.opId < $1.opId }
            guard let last = lines.last, isSweepArchive(last), mine.contains(last.device),
                  let pid = note.paragraphId.map(root) else { return nil }
            // Only a note the sweep found open (fix round 3, RULING-23): the
            // honoured line before the sweeps' archives, in the log's order,
            // is none, a reopen or an accept's revert. After the writer's
            // archive, reject, accept or stet the writer had put it down; after
            // a rewind's archive it is that rewind's return journey's to answer.
            let before = lines.last { !isSweepArchive($0) }
            if let before, before.kind != .annotationReopen, before.kind != .claudeAcceptRevert { return nil }
            let removals = (removedAt[pid] ?? []).sorted()
            guard let answered = removals.last(where: { $0 < last.opId }) ?? removals.first,
                  (restoredAt[pid] ?? []).contains(where: { $0 > answered }) else { return nil }
            return note.id
        }
    }

    /// Reopens the notes `notesOwedReopening` names. Called by the burst that
    /// wrote a `restored` mark, after each merge, and by the load where
    /// anything is owed. Like the sweep it is the app's tidying, signed with
    /// the author key whoever opened the file (`automation`), and not done
    /// where this device may not answer notes.
    internal func reopenNotesOwedToReturns(_ owed: [String]? = nil) async {
        let owed = owed ?? notesOwedReopening()
        guard !owed.isEmpty else { return }
        var reopened = 0
        for noteId in owed {
            do {
                try await appendLifecycleOp(
                    kind: .annotationReopen,
                    sourceAnnotationId: noteId,
                    userResponse: nil,
                    synthesisSource: .paragraphDeleted,
                    automation: true,
                    announcing: false)
                reopened += 1
            } catch is AutomationNotPermitted {
                documentLog.debug("reopenNotesOwedToReturns: this Mac may not reopen \(noteId, privacy: .public) here")
            } catch {
                documentLog.error("reopenNotesOwedToReturns: reopen append failed for \(noteId, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        if reopened > 0 { announceAnnotationsChanged() }
    }

    // MARK: - Withdrawn, and the lifecycle kinds

    /// True iff the writer has withdrawn (deleted) this annotation and not
    /// reopened it — i.e. it is absent from the projection by their own
    /// instruction rather than because the id is unknown. Latest-by-opId
    /// between the withdraw/reopen pair, the same rule `AnnotationDeriver`'s
    /// `withdrawState` pass uses; kept here rather than derived from
    /// `annotations()` because a withdrawn annotation has no row to read.
    internal func isWithdrawn(annotationId id: String) -> Bool {
        AnnotationDeriver.isWithdrawn(
            annotationId: id, in: _opLogMirror,
            amendments: annotationAmendments)
    }

    /// The kinds `AnnotationDeriver` reads as lifecycle — the ops that can move
    /// an annotation's status. Mirrors its `isLifecycleKind`, which is internal
    /// to MaughamCore and so unreachable from here; the rewind must apply the
    /// deriver's own rule rather than a second opinion about which op wins.
    /// `AnnotationStetTests`' census binds the restatement
    /// case by case — `.annotationStet` is exactly the member one list gains
    /// and the other silently does not.
    ///
    /// `.annotationTriage` is deliberately NOT here: a triage is a MARK on a
    /// note the writer is still holding, and a mark that could displace a
    /// resolution would take notes out of the queue for being labelled.
    internal nonisolated static func isLifecycleOpKind(_ kind: OpKind) -> Bool {
        switch kind {
        case .claudeAccept, .claudeReject, .claudeArchive, .claudeAcceptRevert,
             .annotationReopen, .annotationStet:
            return true
        default:
            return false
        }
    }

    /// The same rule as a `Set`. It served the two rewind sites that test
    /// membership over an op stream (`RewindImpact.preview` and
    /// `restoreToOp`'s step-9 return journey) until ruling P, when both moved
    /// to `AnnotationDeriver.isHonouredLifecycleOp` — the same kinds, less a
    /// reopen the deriver does not honour; `AnnotationStetTests`' census
    /// still binds it.
    /// Each carried its own literal copy until M3 P2 — four spellings of one
    /// rule, none of them tested. Derived from the predicate so there is
    /// nothing left to keep in step.
    ///
    /// `nonisolated` because `RewindImpact.preview` is a pure function with no
    /// isolation of its own; an immutable `Set<OpKind>` is `Sendable`, so the
    /// only thing `Document`'s `@MainActor` would buy here is a Swift 6 error.
    internal nonisolated static let lifecycleOpKinds: Set<OpKind> =
        Set(OpKind.allCases.filter(Document.isLifecycleOpKind))
}
