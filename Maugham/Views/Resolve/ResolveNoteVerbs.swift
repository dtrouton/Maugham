import SwiftUI
import MaughamCore

/// **A note's verbs** — every press that writes a note, the ledger or its
/// host's own state, over bindings to the host's `@State`. Moved out of the
/// Annotations pane for To resolve (shell plan 2 Task 4), unchanged.
///
/// Built fresh per call by its host and never stored (the CanvasView split's
/// shape): a binding writes the same storage the host writes, so nothing is
/// copied and nothing is synchronised. The host's own lens reads
/// (`projectSnapshot`, `visibleAnnotations`, `effectiveSelection`) arrive as
/// closures, so a read after an `await` is the host's live answer.
///
/// **Every verb but Keep as lesson takes a live `Document`**, the one the
/// editor holds: a host reaches these only for a row on the open piece
/// (`ResolveVerbGate`). Keep as lesson files into the ledger and takes none.
@MainActor
struct ResolveNoteVerbs {
    let store: ProjectStore
    let documentStore: DocumentStore
    let world: DeclaredWorldStore?
    let userPreferences: UserPreferences
    let undoManager: UndoManager?
    let onChoiceOfferChanged: (ChoiceOffer?) -> Void
    let projectSnapshot: () -> ProjectAnnotationsSnapshot
    let visibleAnnotations: (Document) -> [Annotation]
    let effectiveSelection: ([Annotation]) -> Set<String>
    @Binding var staleConfirm: ResolveNoteTarget?
    @Binding var anchorLostNotice: ResolveNoteTarget?
    @Binding var revertConfirm: ResolveNoteTarget?
    @Binding var rulingNotice: String?
    @Binding var ledgerNotice: String?
    @Binding var choiceOffer: ChoiceOffer?
    @Binding var stetFlourishIds: Set<String>
    @Binding var bulkInFlight: Bool
    @Binding var selectedIds: Set<String>
    @Binding var bulkNotice: String?
    @Binding var letterLedgerRevision: Int
    @Binding var projectRefreshToken: Int
    /// Where an Answer, a choice or a Keep as lesson filed, once it landed —
    /// the host says so (`FiledNotice`, shell plan 3 Task 6).
    var onFiledUnder: (FiledDestination) -> Void = { _ in }

    /// Run one verb over the planned ids.
    ///
    /// **No undo group wraps this** (ADR 0023's D1 corollary): a group would
    /// have to cover accept, and `Document.acceptAnnotation` calls
    /// `removeAllActions` from inside itself. Each note registers its own undo
    /// action instead; `NSUndoManager`'s event grouping then coalesces the
    /// batch, so one ⌘Z reverses it — which is what one deliberate click should
    /// cost. The accepted consequence is accept's own: each SUGGESTION accept
    /// wipes the previous registrations, so after a bulk accept only the LAST
    /// suggestion is reachable by ⌘Z and the rest need a row's Revert. The
    /// Accept button's tooltip says so; `AnnotationBulkActionsTests` pins it.
    /// It stays true of a mixed batch because `AnnotationBulkActions.plan`
    /// sorts suggestions ahead of textless notes, so the wipes land before any
    /// comment registers — see that function's doc for why the alternative left
    /// an accepted comment reachable by nothing at all.
    func runBulk(
        _ verb: AnnotationBulkActions.BulkVerb, on ids: [String],
        in document: Document
    ) {
        // **Only the document's own notes** (shell plan 3 Task 6): bulk acts
        // through the open piece's `Document` and on nothing else, whatever
        // path pressed it.
        let ids = Self.ownIds(ids, of: document)
        guard !ids.isEmpty, !bulkInFlight else { return }
        bulkInFlight = true
        // The same flourish a single Stet wears, at scale: the rows stay put
        // for ~2.5s wearing the proofreader's mark before they resolve out of
        // the open list, so the writer sees what they just did.
        if verb == .stet { stetFlourishIds.formUnion(ids) }
        Task {
            let outcome = await AnnotationBulkActions.perform(
                verb, on: ids, in: document, undoManager: undoManager,
                mayWrite: mayWriteText(document))
            bulkInFlight = false
            // Selection hygiene: the run may have taken its own rows off
            // screen. Prune to what is still visible rather than leaving ticks
            // pointing at nothing.
            selectedIds = effectiveSelection(visibleAnnotations(document))
            if let notice = outcome.notice { bulkNotice = notice }
            if verb == .stet {
                // Drop the mark from anything that did NOT stet immediately:
                // the flourish says "this note has been let stand", and a row
                // wearing it for 2.5s over a note that is still open is the
                // surface lying about what happened.
                stetFlourishIds.subtract(
                    Set(ids).subtracting(outcome.succeeded))
                try? await Task.sleep(nanoseconds: ResolveStetHold.nanoseconds)
                stetFlourishIds.subtract(outcome.succeeded)
            }
        }
    }

    /// The planned ids that are `document`'s own notes, in order.
    static func ownIds(_ ids: [String], of document: Document) -> [String] {
        ownIds(ids, among: Set(document.annotations(filter: AnnotationFilter(statuses: nil)).map(\.id)))
    }

    static func ownIds(_ ids: [String], among own: Set<String>) -> [String] {
        ids.filter(own.contains)
    }

    // MARK: - The verbs
    //
    // Every one of them takes the document EXPLICITLY. In project scope the
    // row's document is not the pane's own, and a verb that reached for
    // `self.document` would answer a note about Chapter Nine by editing
    // whatever happens to be centred. The pane's own document is just the
    // argument document scope passes.
    //
    // None of them bumps `projectRefreshToken`: a `Document` verb moves the
    // piece's `annotationsVersion`, which To resolve splices live without a
    // project walk (review C1). Only a figure's verb, whose stream no
    // `Document` holds, calls `figureNoteChanged()`.

    func accept(_ document: Document, _ ann: Annotation) {
        if ann.kind == .suggestedChange && ann.isStale {
            staleConfirm = ResolveNoteTarget(document: document, annotation: ann)
            return
        }
        Task { await performAccept(document, ann) }
    }

    /// The window's yield-aware answer for a text-writing disposition (#79):
    /// a suggestion's accept, its Revert, and their ⌘Z/⇧⌘Z re-ask it, because
    /// only the posture knows the yield (Ruling U) and Edit Anyway. Weak, as
    /// the undo stack outlives the pane.
    private func mayWriteText(_ document: Document) -> @MainActor () -> Bool {
        let docId = document.docId
        let store = documentStore
        return { [weak store] in
            store?.posture(forDocId: docId).allows(.writeText) ?? false
        }
    }

    /// The one accept executor for suggestion-capable paths: a refusal for a
    /// lost span anchor (RULING-5) is surfaced, never swallowed — `try?` here
    /// would be the M5-AN-050 silence back again.
    func performAccept(_ document: Document, _ ann: Annotation) async {
        do {
            try await document.acceptAnnotation(
                id: ann.id, undoManager: undoManager,
                mayWrite: mayWriteText(document))
        } catch AnnotationAcceptError.paragraphChangedDuringThePress {
            // A merge changed the paragraph while the press saved the
            // writer's typing: nothing but the typing was written. The
            // stale confirm, on the merged text, is the second press.
            staleConfirm = ResolveNoteTarget(document: document, annotation: ann)
        } catch let error as AnnotationAcceptError {
            anchorLostNotice = ResolveNoteTarget(
                document: document, annotation: ann, acceptRefusal: error)
        } catch {
            documentLog.error("acceptAnnotation failed for \(ann.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Reply to a query — an accept carrying the writer's words, whose
    /// refusal is SAID (`reply(to:with:in:…)`).
    func replyToQuery(
        _ document: Document, _ ann: Annotation, reply: String
    ) {
        let mayWrite = mayWriteText(document)
        let undoManager = undoManager
        Task {
            await Self.reply(to: ann.id, with: reply, in: document, undoManager: undoManager,
                             mayWrite: mayWrite)
        }
    }

    /// **A reply to a question, whose refusal is SAID** (P3c Task 8,
    /// controller ruling Q; moved from the translation review pane with its
    /// translator's queries, shell p4 Task 9): a reply the `Document`'s door
    /// refuses goes to the window's notice channel in its own sentence and
    /// comes back to the caller — never a sheet closing as if it had landed.
    /// Nil means the reply was filed.
    @discardableResult
    static func reply(to annotationId: String, with reply: String, in document: Document,
                      undoManager: UndoManager?,
                      mayWrite: (@MainActor () -> Bool)? = nil) async -> String? {
        do {
            try await document.acceptAnnotation(id: annotationId, userResponse: reply,
                                                undoManager: undoManager, mayWrite: mayWrite)
            return nil
        } catch {
            let sentence = error.localizedDescription
            documentLog.warning("query reply refused: \(sentence, privacy: .public)")
            MaughamEvent.postNotice(sentence, projectURL: document.opStore.projectURL)
            return sentence
        }
    }

    /// Answer a question as doctrine — the ruling and the reply on the thread,
    /// from one sentence.
    ///
    /// **Routed by the same one decision the control was drawn from**
    /// (`RulingDestination.offered`), rather than by a second `if` here: a
    /// button that appeared for one reason and a commit that filed for another
    /// is exactly the drift the shared destination exists to make impossible.
    /// A press that reaches here over a note offered neither refuses in words
    /// rather than guessing a destination — an answer filed under a statement
    /// the note does not belong to is checked against the wrong reader from
    /// then on, silently.
    ///
    /// The refusal is surfaced rather than logged: unlike a reply, this act can
    /// land half-done, and a writer who is not told would answer again and mint
    /// a second ruling for a decision already filed.
    func answerAsRuling(
        _ document: Document, _ ann: Annotation, answer: String
    ) {
        Task {
            switch RulingDestination.offered(for: ann, manifest: store.manifest) {
            case .editionBrief:
                rulingNotice = await QueryRuling.commit(
                    answer, answering: ann, in: document, store: store,
                    undoManager: undoManager, filedUnder: onFiledUnder)
            case .firstReader:
                rulingNotice = await FirstReaderRuling.commit(
                    answer, answering: ann, in: document, store: store,
                    undoManager: undoManager, filedUnder: onFiledUnder)
            case nil:
                rulingNotice = RulingDestination.noDestinationRefusal
            }
        }
    }

    func reject(_ document: Document, _ ann: Annotation, reason: String) {
        Task {
            try? await document.rejectAnnotation(
                id: ann.id, userResponse: reason, undoManager: undoManager)
        }
    }

    /// **Stet, or the offer that a second one raises** (editorial letter P2
    /// Task 8, spec §6).
    ///
    /// Once is a note let stand. Twice on the same habit is a pattern, and the
    /// app *asks* at that point — it never files on its own, because the ledger
    /// moves only by the writer's hand. Everything else, including a first stet
    /// and any stet of a note carrying no heading, is the plain stet below,
    /// unchanged.
    ///
    /// **The twin is looked for across the PROJECT, in both scopes** (P3 Task
    /// 8, Denver's ruling A) — the ledger a press may file into is
    /// project-scope, and a habit shown once in each of two chapters is the
    /// pattern the second stet is about. The cost is one read of the cached
    /// project snapshot at the press, which is where a read the writer is
    /// waiting on can be afforded; the walk itself is `projectSnapshot`'s and
    /// is already paid for whenever project scope is up.
    func stet(_ document: Document, _ ann: Annotation) {
        if let heading = QueueLedgerVerbs.secondStetOffer(
            for: ann, among: projectSnapshot().annotations.map(\.annotation),
            ledgerText: LessonLedgerVerbs.ledgerText(store: store)) {
            setChoiceOffer(ChoiceOffer(
                annotationId: ann.id, heading: heading,
                makeItAChoice: {
                    setChoiceOffer(nil)
                    performChoice(document, ann)
                },
                justStet: {
                    setChoiceOffer(nil)
                    performStet(document, ann)
                },
                cancel: { setChoiceOffer(nil) }))
            return
        }
        performStet(document, ann)
    }

    /// The one place the offer is raised and dropped, so the alert's state and
    /// the witness cannot come apart.
    func setChoiceOffer(_ offer: ChoiceOffer?) {
        choiceOffer = offer
        onChoiceOfferChanged(offer)
    }

    /// Stet — the proofreader's own gesture, and now the only one that wears the
    /// proofreader's mark. The op is recorded immediately (never blocked); the
    /// flag holds the row on-screen ~2.5s so the STET badge and the reinstated
    /// text read clearly before the row resolves out of the open list.
    private func performStet(_ document: Document, _ ann: Annotation) {
        stetFlourishIds.insert(ann.id)
        Task {
            try? await document.stetAnnotation(id: ann.id, undoManager: undoManager)
            try? await Task.sleep(nanoseconds: ResolveStetHold.nanoseconds)
            stetFlourishIds.remove(ann.id)
        }
    }

    /// **This is a choice** — the ledger row and the stet, in that order
    /// (`QueueLedgerVerbs.makeChoice`, which owns both the ordering and the two
    /// refusal sentences).
    ///
    /// The flourish plays exactly as it does for a plain stet: what the writer
    /// did to the note is the same thing, and a choice that resolved a row with
    /// no STET mark would read as a different verb.
    ///
    /// `letterLedgerRevision` moves because the ledger did — the letter's own
    /// Keep and Retire offers are computed against `ledgerText`, and without
    /// this a habit just filed as a choice still draws a Keep button.
    func performChoice(_ document: Document, _ ann: Annotation) {
        stetFlourishIds.insert(ann.id)
        Task {
            let refusal = await QueueLedgerVerbs.makeChoice(
                ann, in: document, store: store, world: world,
                undoManager: undoManager, filedUnder: onFiledUnder)
            ledgerNotice = refusal
            letterLedgerRevision += 1
            // **A refusal takes the mark off at once** — `runBulk`'s own guard,
            // for its reason: the flourish says "this note has been let
            // stand", and a row wearing it for 2.5s over a note that is still
            // open is the surface lying about what happened. Sleeping first
            // would put the lie on screen for exactly as long as the truth.
            guard refusal == nil else {
                stetFlourishIds.remove(ann.id)
                return
            }
            try? await Task.sleep(nanoseconds: ResolveStetHold.nanoseconds)
            stetFlourishIds.remove(ann.id)
        }
    }

    /// **Keep as lesson…** — the writer's shortened sentence, filed. No
    /// annotation op: the note is already accepted, and this is a second,
    /// independent act (`QueueLedgerVerbs.keepAsLesson`).
    @discardableResult
    func keepAsLesson(_ ann: Annotation, docId: String, heading: String) -> Task<Void, Never> {
        Task {
            ledgerNotice = await QueueLedgerVerbs.keepAsLesson(
                heading, from: ann, docId: docId, store: store, world: world,
                filedUnder: onFiledUnder)
            letterLedgerRevision += 1
        }
    }

    /// Mark (or clear) what the writer plans to do about a note. Not a
    /// resolution — the row stays exactly as open as it was; only its place in
    /// the queue moves.
    func triage(_ document: Document, _ ann: Annotation, mark: TriageMark?) {
        Task {
            try? await document.triageAnnotation(
                id: ann.id, mark: mark, undoManager: undoManager)
        }
    }

    func archive(_ document: Document, _ ann: Annotation) {
        Task {
            try? await document.archiveAnnotation(id: ann.id, undoManager: undoManager)
        }
    }

    /// RULING-29's verb, and RULING-34's Restore — one spelling, taking an id
    /// because a withdrawn note is not in the projection to be passed whole.
    /// Extracted from the row's closure so the refresh census can see it; the
    /// `reopenAnnotation` caller census is unmoved, since this is the same file
    /// it already names. Restore reaches the undo-manager overload where it
    /// used to call the bare one, which changes nothing: that overload
    /// registers a ⌘Z pair only for a rejected / archived / stetted note and
    /// falls through un-registered for a withdrawn one, which is all Restore
    /// ever passes it.
    func reopen(_ document: Document, id: String) {
        Task {
            do {
                try await document.reopenAnnotation(id: id, undoManager: undoManager)
            } catch {
                ResolveNoteVerbs.sayRefused(error, in: document)
            }
        }
    }

    /// Revert an accepted suggestion from the pane (visible under the
    /// resolved/All filter). Reaches accepts ⌘Z can't — ⌘Z only undoes the
    /// most recent one. Gated behind a confirm when the paragraph drifted
    /// since the accept (revert restores the PRE-accept text, clobbering the
    /// intervening edits) — mirror of the accept path's `staleConfirm` gate.
    /// Only THIS pane button gates: the ⌘Z undo closure calls
    /// `revertAcceptedAnnotation` directly (undo of an immediately-prior
    /// action needs no confirm).
    func revert(_ document: Document, _ ann: Annotation) {
        if document.acceptedTextDrifted(annotationId: ann.id) {
            revertConfirm = ResolveNoteTarget(document: document, annotation: ann)
            return
        }
        performRevert(document, ann)
    }

    /// Passing the window's undo manager makes the revert itself ⌘Z-undoable
    /// (re-accept, original reply preserved).
    func performRevert(_ document: Document, _ ann: Annotation) {
        let mayWrite = mayWriteText(document)
        let undoManager = undoManager
        Task {
            if await Self.revert(ann.id, in: document, undoManager: undoManager, mayWrite: mayWrite)
                == .changedDuringThePress {
                // As accept's: a merge changed the paragraph during the
                // press, so it wrote nothing but the typing; the drift
                // confirm, on the merged text, is the second press.
                revertConfirm = ResolveNoteTarget(document: document, annotation: ann)
            }
        }
    }

    /// What a Revert press came to.
    enum RevertPress: Equatable {
        case done
        /// The drift confirm is the second press.
        case changedDuringThePress
        /// Refused, and said (`sayRefused`).
        case refused(String)
    }

    /// **A refused Revert is SAID** (#173 R3): a paragraph joined, split or
    /// guessed away since the accept (`AnnotationRevertError`) goes to the
    /// notice channel in Core's words. Other failures are logged, as
    /// `performAccept`'s are.
    static func revert(_ id: String, in document: Document, undoManager: UndoManager?,
                       mayWrite: (@MainActor () -> Bool)?) async -> RevertPress {
        do {
            try await document.revertAcceptedAnnotation(
                id: id, undoManager: undoManager, mayWrite: mayWrite)
            return .done
        } catch AnnotationAcceptError.paragraphChangedDuringThePress {
            return .changedDuringThePress
        } catch let refusal as AnnotationRevertError {
            return .refused(sayRefused(refusal, in: document))
        } catch {
            documentLog.error("revertAcceptedAnnotation failed for \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .done
        }
    }

    /// Author self-service edit of one's own annotation. The pane updates via
    /// `annotationsVersion`; the notification refreshes the key-window editor's
    /// crafted marks immediately (mirrors the create-case refresh).
    func editOwn(
        _ document: Document, _ ann: Annotation,
        newBody: String, newSuggested: String?
    ) {
        Task {
            try? await document.editReviewerAnnotation(
                id: ann.id,
                newBody: newBody,
                newSuggestedText: newSuggested,
                authorName: userPreferences.collaboratorDisplayName,
                undoManager: undoManager)
            // No explicit editor notify: the edit bumps `annotationsVersion` on
            // the shared Document, which EditorHost mirrors into the control model
            // → `applyControl` → `setReviewAnnotations`, recomputing crafted marks
            // automatically (ADR 0017).
        }
    }

    /// Author self-service withdraw (delete) of one's own annotation.
    func withdrawOwn(_ document: Document, _ ann: Annotation) {
        Task {
            try? await document.withdrawReviewerAnnotation(
                id: ann.id,
                authorName: userPreferences.collaboratorDisplayName,
                undoManager: undoManager)
        }
    }

    // MARK: - One of Maugham's notes (told-not-silent plan 2, Task 7)
    //
    // Each answer acts through the open piece's `Document` (the row offers it
    // only there, `MaughamNoteRowVerbs.decide`) and hands back what a refusal
    // says, for the row to show under its answers — never a `try?`. None
    // bumps `projectRefreshToken`: the `Document` moves `annotationsVersion`,
    // which To resolve splices live.

    /// **Keep This**: the version on the page stands; the note settles.
    func keepThis(_ document: Document, _ note: MaughamNote) async -> String? {
        await Self.answering { try await document.keepThis(noteId: note.id, undoManager: undoManager) }
    }

    /// **Use The Other**: the replaced version goes back on the page and the
    /// note ceases. Asks the window's yield-aware door, as a suggestion's
    /// Accept does (#79).
    func useTheOther(_ document: Document, _ note: MaughamNote) async -> String? {
        let mayWrite = mayWriteText(document)
        return await Self.answering {
            try await document.useTheOther(noteId: note.id, undoManager: undoManager, mayWrite: mayWrite)
        }
    }

    /// **Keep Both** (a possible duplicate): the copy stays; the note settles.
    func keepBoth(_ document: Document, _ note: MaughamNote) async -> String? {
        await Self.answering { try await document.keepBoth(noteId: note.id, undoManager: undoManager) }
    }

    /// **Remove This One** (a possible duplicate): the copy paragraph is
    /// deleted and the note ceases. Asks the window's yield-aware door, as
    /// Use The Other does (#79).
    func removeThisOne(_ document: Document, _ note: MaughamNote) async -> String? {
        let mayWrite = mayWriteText(document)
        return await Self.answering {
            try await document.removeThisOne(noteId: note.id, undoManager: undoManager, mayWrite: mayWrite)
        }
    }

    /// **Restore** a recorded loss (plan 5 Task 8): the paragraph back as
    /// itself where it may be (recorded, not guessed, plan 1 Task 8), else
    /// its words as a new paragraph, where `UnexplainedLoss.restorePlace`
    /// says. Asked at the
    /// press: the words are not on the page again, and the posture
    /// (`mayWriteText`) and read-through (`ReadThrough.isOn`, the one answer)
    /// let the text be written. The entry is forgotten once the words are
    /// saved; a save that fails keeps it, with Show and Dismiss, and the
    /// words standing on the page hide Restore and refuse a second press
    /// (`wordsStand`, by instance). ⌘Z takes the paragraph out and does not
    /// bring the entry back: the words are in History, and the row was
    /// answered.
    func restoreLostWords(_ document: Document, _ lost: UnexplainedLoss.Lost,
                          store: UnexplainedLossStore?) async -> String? {
        guard !UnexplainedLoss.wordsStand(lost, paragraphs: document.paragraphs, sequence: document.sequence) else {
            return UnexplainedLossRow.wordsStandLine
        }
        let posture = mayWriteText(document)
        let docId = document.docId
        let readThroughPieces = self.store.readThroughPieceIds
        let mayWrite: @MainActor () -> Bool = {
            posture() && !ReadThrough.isOn(docId, in: readThroughPieces())
        }
        let place = UnexplainedLoss.restorePlace(lost, sequence: document.sequence)
        return await Self.answering {
            // Asked again after the save (#170 N3): a merge it waits for can
            // bring the words back.
            try await document.restoreLostWords(
                lost.text, at: place, asParagraph: lost.paragraphId, undoManager: undoManager, mayWrite: mayWrite,
                refusingWhereTheWordsStand: {
                    UnexplainedLoss.wordsStand(lost, paragraphs: document.paragraphs, sequence: document.sequence)
                },
                whenSaved: { store?.remove(id: lost.id) })
        }
    }

    /// **Reopen** a kept note: one reopen line, no text.
    func reopenMaughamNote(_ document: Document, _ note: MaughamNote) async -> String? {
        await Self.answering {
            try await document.reopenMaughamNote(noteId: note.id, undoManager: undoManager)
        }
    }

    /// Run one answer; nil when it landed, else the sentence its refusal says.
    static func answering(_ act: () async throws -> Void) async -> String? {
        do {
            try await act()
            return nil
        } catch {
            let sentence = maughamNoteRefusal(error)
            documentLog.warning("Maugham note answer refused: \(sentence, privacy: .public)")
            return sentence
        }
    }

    /// **What a refused answer to one of Maugham's notes says.** A door's
    /// refusal says its own sentence; the note's own refusals say what
    /// moved. `.pageMovedOn` is ruling R4's line, word for word.
    static func maughamNoteRefusal(_ error: Error) -> String {
        // Remove This One's press, refused because another device's words
        // reached the paragraph while it saved the writer's typing first: the
        // paragraph has changed since, and a second press acts on it as it is.
        if let accept = error as? AnnotationAcceptError {
            switch accept {
            case .paragraphChangedDuringThePress: return MaughamNoteRow.changedSinceLine
            case .suggestionAnchorLost, .suggestionChangedSinceApplied, .suggestionParagraphReshaped:
                return notAnsweredLine
            }
        }
        if error as? UnexplainedLoss.RestoreRefusal == .wordsStandAgain {
            return UnexplainedLossRow.wordsStandLine
        }
        guard let error = error as? MaughamNoteError else {
            // A door's refusal (`PostureRefusal`) says its own sentence; a
            // closed document or an I/O error is not the writer's to read.
            return (error as? LocalizedError)?.errorDescription ?? notAnsweredLine
        }
        switch error {
        case .pageMovedOn: return MaughamNoteRow.changedSinceLine
        case .alreadySettled: return alreadyAnsweredLine
        case .unknownNote: return noLongerThereLine
        case .notSettled: return alreadyOpenLine
        case .otherVersionDidNotStand: return clockBehindLine
        }
    }

    static let alreadyAnsweredLine = "This note has already been answered."
    static let notAnsweredLine = "This note couldn't be answered just now."
    static let noLongerThereLine = "This note is no longer there."
    static let alreadyOpenLine = "This note is already open."
    static let clockBehindLine =
        "The other version couldn't be used just now — this Mac's clock is behind another device's."

    // MARK: - A note on a figure (report plan 9c-1 Task 7)
    //
    // A figure's notes have no `Document`: each answer goes to the figure's
    // own host — the window's open grid, or one lent for the act and closed
    // after it (`DocumentStore.withFigureHost`) — and its `FigureDocument`
    // verb, which asks the figure's posture and refuses in words. A refusal
    // (a deleted note, a parked figure, a permit) is said, never swallowed.

    /// *Got it*, a craft note's Accept, or a query's Reply (`reply`): a
    /// status-only accept. A suggestion never reaches here (its Accept is the
    /// table's; the row draws it disabled).
    @discardableResult
    func figureAccept(_ figureId: String, _ ann: Annotation, reply: String? = nil) -> Task<Void, Never> {
        onFigureHost(figureId) { host, undo in
            try await host.acceptNote(id: ann.id, userResponse: reply, undoManager: undo)
        }
    }

    @discardableResult
    func figureReject(_ figureId: String, _ ann: Annotation, reason: String) -> Task<Void, Never> {
        onFigureHost(figureId) { host, undo in
            try await host.rejectAnnotation(id: ann.id, reason: reason, undoManager: undo)
        }
    }

    /// Stet, wearing the same flourish as a document note's; a refusal
    /// takes it off at once.
    @discardableResult
    func figureStet(_ figureId: String, _ ann: Annotation) -> Task<Void, Never> {
        stetFlourishIds.insert(ann.id)
        return onFigureHost(figureId, after: { landed in
            guard landed else {
                stetFlourishIds.remove(ann.id)
                return
            }
            try? await Task.sleep(nanoseconds: ResolveStetHold.nanoseconds)
            stetFlourishIds.remove(ann.id)
        }) { host, undo in
            try await host.stetAnnotation(id: ann.id, undoManager: undo)
        }
    }

    @discardableResult
    func figureArchive(_ figureId: String, _ ann: Annotation) -> Task<Void, Never> {
        onFigureHost(figureId) { host, undo in
            try await host.archiveAnnotation(id: ann.id, undoManager: undo)
        }
    }

    @discardableResult
    func figureReopen(_ figureId: String, _ ann: Annotation) -> Task<Void, Never> {
        onFigureHost(figureId) { host, undo in
            try await host.reopenAnnotation(id: ann.id, undoManager: undo)
        }
    }

    /// One act on figure `figureId`'s host. ⌘Z reaches it only while this
    /// window holds the figure open (`DocumentStore.holdsFigureOpen`): a host
    /// lent for the act is closed after it, so its answer is reversed from
    /// the row instead (Reopen, RULING-29). `after` runs once the act landed
    /// (true) or was refused (false). The act's task is returned, so a
    /// caller (a test) can await what the press did.
    @discardableResult
    private func onFigureHost(
        _ figureId: String,
        after: @escaping @MainActor (Bool) async -> Void = { _ in },
        _ act: @escaping @MainActor (FigureDocument, UndoManager?) async throws -> Void
    ) -> Task<Void, Never> {
        let undo = documentStore.holdsFigureOpen(figureId) ? undoManager : nil
        return Task {
            var landed = false
            do {
                try await documentStore.withFigureHost(figureId) { host in
                    try await act(host, undo)
                }
                landed = true
            } catch {
                ResolveNoteVerbs.sayRefused(error, projectURL: store.url)
            }
            figureNoteChanged()
            await after(landed)
        }
    }

    /// A figure's note changed. Bumps the token To resolve's walk is keyed
    /// on, because a figure's stream is read only by the walk, which nothing
    /// else observes (see `projectRefreshToken`).
    func figureNoteChanged() {
        projectRefreshToken &+= 1
    }
}
