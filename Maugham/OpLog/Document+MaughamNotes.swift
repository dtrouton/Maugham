import Foundation
import MaughamCore

/// Why an answer to one of Maugham's notes was refused. Nothing is written.
public enum MaughamNoteError: Error, Equatable {
    /// No note with this id is worked out from this document's log — or none
    /// of the kind the verb answers (Keep This and Use The Other answer a
    /// replaced version, Keep Both and Remove This One a possible duplicate).
    case unknownNote
    /// The note is already answered.
    case alreadySettled
    /// Use The Other: the page no longer shows the version that replaced the
    /// other (a later change, or the writer's unsaved typing).
    case pageMovedOn
    /// Reopen: the note is open.
    case notSettled
    /// Use The Other: its line was written and flushed, but the log still
    /// does not show the other version — the line sorts before the change
    /// that replaced it, so this Mac's clock is behind that device's (final
    /// review M2). The note stays open.
    case otherVersionDidNotStand
}

// MARK: - Maugham's notes (told-not-silent plan 2, Task 4)
//
// Worked out from the log (`_opLogMirror`), never from unsaved typing, and
// never written: the only lines are the writer's answers. Not annotations —
// nothing here enters `annotations()`, so the orphan sweep, Accept and the
// stet undo cannot reach a note (facts, contradictions 5–7).
extension Document {

    /// What `maughamNotes()` remembers per log: the notes, and the raw text
    /// of each one's replaced version (Use The Other writes it back with its
    /// anchors; the note carries only the visible text).
    struct MaughamNoteMemo {
        let notes: [MaughamNote]
        let replacedRaw: [String: String]
        /// **The log's text, held so a typing line can be read against it**
        /// (Task 7 fix round 1; ruling R8): each member paragraph's raw text,
        /// kept when the log is a step-2 log and no later bootstrap carries a
        /// paragraph (a re-mint aligns its copy against every text the log
        /// ever held, so a new line can re-pair it and move paragraphs the
        /// line never named; a junk bootstrap carrying none aligns nothing).
        /// Nil otherwise, and then every append re-derives.
        var held: [String: String]?
        /// Every paragraph holding a replaced version (`DerivedState
        /// .paragraphsHoldingReplacedVersions`) and every guess crossing
        /// (`guessCrossings`: its words can make or end a copy): a line
        /// naming one re-derives.
        var noted: Set<String> = []
        /// Every copy that may appear twice (`unmatchedCopies`,
        /// `guessedCopies`). Typing in one ends nothing (R-G), so the line
        /// keeps the memo and rewrites the note's words from the held text
        /// (fix round 1, I3); a line removing or creating one re-derives.
        var copies: Set<String> = []
        /// Every paragraph a copy or a crossing needs standing (`copies`,
        /// `guessPairs`): a line removing one re-derives.
        var standing: Set<String> = []
        /// The words that let a guessed removal cover its pair's X
        /// (`guessCoverWords`): a change giving X one re-derives (R1).
        var coverWords: [String: Set<String>] = [:]

        /// **The rule, in one sentence:** a local typing line that sorts
        /// last, restores nothing, carries no guess mark, names no paragraph
        /// holding a replaced version or a guess crossing (`noted`: no
        /// change, removal or creation of one), creates no copy, removes no
        /// paragraph a copy or crossing needs (`standing`), gives no such
        /// paragraph words a guessed removal of it saw (`coverWords`), and
        /// whose every change either starts from the words standing (visible
        /// `prior` equals the held text's) or makes a paragraph the line
        /// itself created, cannot make a replaced version — the fold records
        /// one only where a `prior` is not the words standing — nor move one
        /// it holds (a record is moved only through its own paragraph's
        /// changes, removals and restores: ruling R8); so the notes stay as
        /// they are (a copy's note showing its words as the line leaves them)
        /// and the held text advances by the line. Any other append answers
        /// nil: re-derive.
        func advanced(by op: Op) -> MaughamNoteMemo? {
            guard var text = held, op.kind == .typingBurst, op.orderRule != nil,
                  op.restored?.isEmpty ?? true
            else { return nil }
            let created = Set(op.created ?? [])
            // A line carrying a guess mark can make a crossing or a copy.
            guard op.guessed?.isEmpty ?? true, !(op.removed ?? []).contains(where: \.isGuess) else { return nil }
            if !standing.isEmpty, (op.removed ?? []).contains(where: { standing.contains($0.paragraphId) }) {
                return nil
            }
            if !copies.isEmpty, !copies.isDisjoint(with: created) { return nil }
            if !coverWords.isEmpty, op.changes.contains(where: { change in
                coverWords[change.paragraphId]?.contains(Deriver.visibleText(change.next)) ?? false
            }) { return nil }
            if !noted.isEmpty {
                guard noted.isDisjoint(with: created),
                      !op.changes.contains(where: { noted.contains($0.paragraphId) }),
                      !(op.removed ?? []).contains(where: { noted.contains($0.paragraphId) })
                else { return nil }
            }
            for change in op.changes {
                if let prior = change.prior {
                    guard let standing = text[change.paragraphId],
                          Deriver.visibleText(prior) == Deriver.visibleText(standing)
                    else { return nil }
                } else if text[change.paragraphId] == nil, !created.contains(change.paragraphId) {
                    return nil
                }
                text[change.paragraphId] = change.next
            }
            for removal in op.removed ?? [] { text[removal.paragraphId] = nil }
            var kept = notes
            if !copies.isEmpty, op.changes.contains(where: { copies.contains($0.paragraphId) }) {
                kept = notes.map { note in
                    guard case .possibleDuplicate(let duplicate) = note.kind, copies.contains(note.paragraphId),
                          op.changes.contains(where: { $0.paragraphId == note.paragraphId })
                    else { return note }
                    return MaughamNote(
                        id: note.id, kind: .possibleDuplicate(MaughamNote.PossibleDuplicate(
                            text: text[note.paragraphId].map(Deriver.visibleText) ?? "",
                            reMintOpId: duplicate.reMintOpId)),
                        paragraphId: note.paragraphId, createdAt: note.createdAt,
                        status: note.status, answeredAt: note.answeredAt)
                }
            }
            return MaughamNoteMemo(notes: kept, replacedRaw: replacedRaw, held: text, noted: noted,
                                   copies: copies, standing: standing, coverWords: coverWords)
        }
    }

    /// Maugham's notes on this document, newest first. Memoised; the memo is
    /// cleared with `restoreStandingMemo`, at every site that assigns or
    /// appends `_opLogMirror` or assigns `annotationAmendments` — the notes'
    /// only inputs (`invalidateRestoreStandingMemo`) — except a local typing
    /// line `MaughamNoteMemo.advanced` proves cannot make one (`appendToMirror`):
    /// a flush that names no paragraph holding a note costs no derive (R8).
    public func maughamNotes() -> [MaughamNote] {
        maughamNoteMemo().notes
    }

    private func maughamNoteMemo() -> MaughamNoteMemo {
        if let memo = maughamNotesMemo { return memo }
        // Counted with the other main-actor derives (Task 7 fix round 1).
        mainActorDerivesForTesting += 1
        let memo = coldNoteMemo()
        maughamNotesMemo = memo
        return memo
    }

    /// The notes worked out from the log as it stands, uncounted and
    /// unstored: the memo's one recipe, and the keep check's yardstick.
    func coldNoteMemo() -> MaughamNoteMemo {
        let state = Deriver.deriveWithSequenceFallback(ops: _opLogMirror)
        let notes = MaughamNotes.derive(
            ops: _opLogMirror, state: state, docId: docId, amendments: annotationAmendments)
        var raw: [String: String] = [:]
        for record in state.replaced {
            raw[MaughamNotes.id(docId: docId, paragraphId: record.paragraphId,
                                replaced: record.replaced, replacedBy: record.replacedBy)] = record.replacedText
        }
        let holdsText = _opLogMirror.contains { $0.orderRule != nil }
            && _opLogMirror.lazy.filter { $0.kind == .bootstrap }.dropFirst().allSatisfy(\.changes.isEmpty)
        let copies = Set((state.unmatchedCopies + state.guessedCopies).map(\.paragraphId))
        return MaughamNoteMemo(notes: notes, replacedRaw: raw,
                               held: holdsText ? state.paragraphs : nil,
                               noted: state.paragraphsHoldingReplacedVersions.union(state.guessCrossings),
                               copies: copies, standing: copies.union(state.guessPairs),
                               coverWords: state.guessCoverWords)
    }

    #if DEBUG
    /// **The kept memo checked against a cold derive** (Task 7 follow-up): a
    /// wrong keep is a silently missing note, so a test may turn this on and
    /// every append the memo outlives is compared with the log worked out
    /// cold. DEBUG only; uncounted in `mainActorDerivesForTesting`. With the
    /// check on, an append also warms a cold memo first, so the keep path is
    /// exercised whether or not anything read the notes between flushes.
    static var checksKeptNoteMemoForTesting = false
    static var keptNoteMemoChecksForTesting = 0
    /// Of those, the checks of a memo whose log holds a replaced version.
    static var keptNoteMemoChecksHoldingRecordsForTesting = 0
    static var keptNoteMemoMismatchesForTesting: [String] = []

    func warmNoteMemoForCheck() {
        guard Self.checksKeptNoteMemoForTesting, maughamNotesMemo == nil else { return }
        maughamNotesMemo = coldNoteMemo()
    }

    func checkKeptNoteMemo(_ kept: MaughamNoteMemo, after op: Op) {
        guard Self.checksKeptNoteMemoForTesting else { return }
        Self.keptNoteMemoChecksForTesting += 1
        if !kept.noted.isEmpty { Self.keptNoteMemoChecksHoldingRecordsForTesting += 1 }
        let cold = coldNoteMemo()
        if cold.notes != kept.notes || cold.held != kept.held || cold.noted != kept.noted
            || cold.copies != kept.copies || cold.standing != kept.standing || cold.coverWords != kept.coverWords {
            Self.keptNoteMemoMismatchesForTesting.append(
                "\(docId) after \(op.opId): kept \(kept.notes.count) notes, cold \(cold.notes.count); "
                + "held agrees: \(cold.held == kept.held)")
        }
    }
    #endif

    private func maughamNote(_ id: String) -> MaughamNote? {
        maughamNotes().first { $0.id == id }
    }

    // MARK: - Keep This

    /// **Keep This**: the version on the page stands. One `annotationStet`
    /// naming the note, "Kept the version on the page."; ⌘Z writes the
    /// `annotationReopen` that undoes it (ADR 0023: a compensating line).
    /// Behind a stet's doors: a closed or recovery document, and the
    /// disposition door (`requireDispositionPermitted`).
    public func keepThis(noteId id: String, undoManager: UndoManager?) async throws {
        try requireWritable("keepThis")
        try requireDispositionPermitted(.annotationStet)
        guard let note = maughamNote(id) else { throw MaughamNoteError.unknownNote }
        switch note.kind {
        case .replacedVersion: break
        case .possibleDuplicate: throw MaughamNoteError.unknownNote
        }
        guard note.status == .open else { throw MaughamNoteError.alreadySettled }
        try await appendLifecycleOp(
            kind: .annotationStet, sourceAnnotationId: id, userResponse: MaughamNotes.keptResponse)
        registerSettlingUndo(undoManager, actionName: "Keep This", id: id, drifted: .keepThis,
                             redo: { doc, um in
                                 await doc.redoingLoudly(.keepThis) {
                                     try await doc.keepThis(noteId: id, undoManager: um)
                                 }
                             })
    }

    // MARK: - Use The Other

    /// **Use The Other**: the replaced version goes back on the page, as an
    /// ordinary change typed over what stands (`setParagraph`, flushed: a
    /// told-rule `typingBurst` whose `prior` is the standing text, so it
    /// replaces nothing unseen). The note then ceases: its words stand again,
    /// so the log works out no record and no note (ruling R5), and a later
    /// change to them leaves none either (ruling R6). No stet is written:
    /// there is nothing left for one to name. One ⌘Z types the standing text
    /// back the same way, which brings the same note back open.
    ///
    /// Unsaved typing is flushed first. Then refused with `.pageMovedOn`
    /// unless the page — the log's (`canUseTheOther`) and the live
    /// paragraph's — still shows the version that replaced it, as followed
    /// through typing that saw it (M9-OL-032). Behind the disposition door
    /// and the text's two doors: the stamp (`mayWriteItsText`, what
    /// `setParagraph` asks) and the window's yield-aware `mayWrite` (#79),
    /// asked again by ⌘Z and ⇧⌘Z. A refused text write says the restore
    /// door's sentence (`PostureRefusal.Cause.textNotPermitted`).
    ///
    /// The ⌘Z is registered before the flush: if the flush throws, the words
    /// are on the page and in the pending buffer (the next burst writes
    /// them), and ⌘Z still puts the standing text back.
    public func useTheOther(
        noteId id: String, undoManager: UndoManager?,
        mayWrite: (@MainActor () -> Bool)? = nil
    ) async throws {
        try requireWritable("useTheOther")
        try requireDispositionPermitted(.annotationStet)
        guard mayWriteItsText else {
            throw PostureRefusal(kind: .typingBurst, leftAsItWas: "the text", cause: .textNotPermitted)
        }
        try Self.requireYieldAwareWrite(mayWrite, kind: .typingBurst, cause: .textNotPermitted)
        // The writer's unsaved typing is saved first (Task A fix round 1,
        // M1), so the press acts on the saved state: typing on the version
        // that stands moves the note with it (M9-OL-032) and Use The Other
        // still applies, while typing that met a sync is told as its own note
        // and this one is refused.
        if !pending.isEmpty() { try await flushBurstNow() }
        let memo = maughamNoteMemo()
        guard let note = memo.notes.first(where: { $0.id == id }),
              let replaced = memo.replacedRaw[id]
        else { throw MaughamNoteError.unknownNote }
        let facts: MaughamNote.Replaced
        switch note.kind {
        case .replacedVersion(let replaced): facts = replaced
        case .possibleDuplicate: throw MaughamNoteError.unknownNote
        }
        guard note.status == .open else { throw MaughamNoteError.alreadySettled }
        let pid = note.paragraphId
        guard facts.canUseTheOther, let standing = paragraphs[pid],
              Deriver.visibleText(standing) == facts.standingText
        else { throw MaughamNoteError.pageMovedOn }

        // InlineToggleUndo's choreography: the text reaches the editor as an
        // external replace, so native typing undo is dropped first and the
        // apply is flagged undo-coherent before the write.
        if let um = undoManager, !um.isUndoing, !um.isRedoing { um.removeAllActions() }
        _undoCoherentApplyPending = true
        setParagraph(id: pid, text: replaced)

        OpUndoRegistrar.register(
            undoManager, actionName: "Use The Other", target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                guard doc.paragraphs[pid].map(Deriver.visibleText) == Deriver.visibleText(replaced) else {
                    documentLog.error("Use The Other undo: \(pid, privacy: .public) changed since — ignoring")
                    doc.declineUndo(.useTheOther)
                    return
                }
                // Registered while this Mac could answer and write here; a
                // demotion or the window's yield may have landed since. Said,
                // not swallowed.
                do {
                    try doc.requireDispositionPermitted(.annotationStet)
                } catch {
                    doc.declineUndo(.notPermitted)
                    return
                }
                // The text's doors — the stamp, or the window's yield — are
                // about the page's words, not answering notes (Task 7).
                guard doc.mayWriteItsText, mayWrite?() ?? true else {
                    doc.declineUndo(.useTheOtherText)
                    return
                }
                doc._undoCoherentApplyPending = true
                doc.setParagraph(id: pid, text: standing)
                await doc.refusingLoudly { try await doc.flushBurstNow() }
                doc.noteMaughamNotesMoved()
            },
            redo: { [weak undoManager] doc in
                // The ⇧⌘Z mirrors the ⌘Z's guard: it repeats the press only
                // while the paragraph shows what the ⌘Z put back. Typing
                // since (which the press itself would now save and follow,
                // M1) is a change the redo does not reach over.
                guard doc.paragraphs[pid].map(Deriver.visibleText) == Deriver.visibleText(standing) else {
                    doc.declineUndo(.redoUseTheOtherMoved)
                    return
                }
                await doc.redoingLoudly(.useTheOther) {
                    try await doc.useTheOther(noteId: id, undoManager: undoManager, mayWrite: mayWrite)
                }
            })
        // The note ceases with the flush; tell the surfaces that read it,
        // thrown or not (the words are on the page either way).
        defer { noteMaughamNotesMoved() }
        try await flushBurstNow()
        // The log decides, not the editor: the note ceases exactly when the
        // worked-out page shows the replaced words (ruling R5). Still open
        // means the line sorted before the change that replaced them — this
        // Mac's clock is behind that device's (final review M2) — so say so.
        if maughamNoteMemo().notes.contains(where: { $0.id == id && $0.status == .open }) {
            throw MaughamNoteError.otherVersionDidNotStand
        }
    }

    // MARK: - Keep Both (plan 5, Part 4)

    /// **Keep Both**: the copy stays beside the paragraph it may repeat. One
    /// `annotationStet` naming the note, "Kept both."; ⌘Z writes the
    /// `annotationReopen` that undoes it. Keep This's doors, word for word.
    public func keepBoth(noteId id: String, undoManager: UndoManager?) async throws {
        try requireWritable("keepBoth")
        try requireDispositionPermitted(.annotationStet)
        guard let note = maughamNote(id) else { throw MaughamNoteError.unknownNote }
        switch note.kind {
        case .possibleDuplicate: break
        case .replacedVersion: throw MaughamNoteError.unknownNote
        }
        guard note.status == .open else { throw MaughamNoteError.alreadySettled }
        try await appendLifecycleOp(
            kind: .annotationStet, sourceAnnotationId: id, userResponse: MaughamNotes.keptBothResponse)
        registerSettlingUndo(undoManager, actionName: "Keep Both", id: id, drifted: .keepBoth,
                             redo: { doc, um in
                                 await doc.redoingLoudly(.keepBoth) {
                                     try await doc.keepBoth(noteId: id, undoManager: um)
                                 }
                             })
    }

    // MARK: - Remove This One (plan 5, Part 4)

    /// **Remove This One**: the copy paragraph leaves the page as an ordinary
    /// delete (`deleteParagraph`, flushed: a told-rule `typingBurst` whose
    /// removal is built through the one door, `Document.removals`). An
    /// unmatched copy is aliased to nothing, so the removal names the copy
    /// itself and never the original it may repeat. The note then ceases: its
    /// paragraph is off the page. No stet is written. One ⌘Z puts the
    /// paragraph back, same id, same place, same words, and the note with it.
    ///
    /// Unsaved typing is flushed first, above every guard, and the press is
    /// refused (`AnnotationAcceptError.paragraphChangedDuringThePress`) if
    /// that flush's wait let another device's words into the paragraph the
    /// writer had on the screen. Behind the text's two doors: the stamp
    /// (`mayWriteItsText`, what `deleteParagraph` asks) and the window's
    /// yield-aware `mayWrite` (#79), asked again by ⌘Z and ⇧⌘Z.
    public func removeThisOne(
        noteId id: String, undoManager: UndoManager?,
        mayWrite: (@MainActor () -> Bool)? = nil
    ) async throws {
        try requireWritable("removeThisOne")
        // What the writer had on the screen, before the save's wait.
        let seen = paragraphs
        if !pending.isEmpty() { try await flushBurstNow() }
        if let seam = removeThisOneDidSaveTypingForTesting {
            removeThisOneDidSaveTypingForTesting = nil
            try await seam()
        }
        guard mayWriteItsText else {
            throw PostureRefusal(kind: .typingBurst, leftAsItWas: "the text", cause: .textNotPermitted)
        }
        try Self.requireYieldAwareWrite(mayWrite, kind: .typingBurst, cause: .textNotPermitted)
        guard let note = maughamNote(id) else { throw MaughamNoteError.unknownNote }
        switch note.kind {
        case .possibleDuplicate: break
        case .replacedVersion: throw MaughamNoteError.unknownNote
        }
        guard note.status == .open else { throw MaughamNoteError.alreadySettled }
        let pid = note.paragraphId
        guard let text = paragraphs[pid], let at = sequence.firstIndex(of: pid)
        else { throw MaughamNoteError.unknownNote }
        try Self.refuseIfChangedDuringThePress(seen: seen[pid], now: text)
        let before = at > 0 ? sequence[at - 1] : nil

        if let um = undoManager, !um.isUndoing, !um.isRedoing { um.removeAllActions() }
        _undoCoherentApplyPending = true
        // That id only (fix round 1, I1): if later history aliases the copy
        // onto an original, this removal removes nothing, never the original.
        exactRemovals.insert(pid)
        deleteParagraph(id: pid)

        OpUndoRegistrar.register(
            undoManager, actionName: "Remove This One", target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                // Later history made the copy an alias of its original: the
                // removal removed nothing, and re-adding the id would write
                // the copy's words onto the original. The page is right.
                guard doc.aliases[pid] == nil else {
                    doc.declineUndo(.removeThisOneMerged)
                    return
                }
                guard doc.paragraphs[pid] == nil, !doc.sequence.contains(pid) else {
                    documentLog.error("Remove This One undo: \(pid, privacy: .public) is back already — ignoring")
                    doc.declineUndo(.removeThisOne)
                    return
                }
                guard doc.mayWriteItsText, mayWrite?() ?? true else {
                    doc.declineUndo(.removeThisOneText)
                    return
                }
                // Back where it stood: after the paragraph before it, or
                // first when that one has gone too.
                var order = doc.sequence
                order.insert(pid, at: before.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
                doc._undoCoherentApplyPending = true
                doc.setParagraph(id: pid, text: text)
                doc.reorder(sequence: order)
                await doc.refusingLoudly { try await doc.flushBurstNow() }
                doc.noteMaughamNotesMoved()
            },
            redo: { [weak undoManager] doc in
                guard doc.paragraphs[pid].map(Deriver.visibleText) == Deriver.visibleText(text) else {
                    doc.declineUndo(.redoRemoveThisOneMoved)
                    return
                }
                await doc.redoingLoudly(.removeThisOne) {
                    try await doc.removeThisOne(noteId: id, undoManager: undoManager, mayWrite: mayWrite)
                }
            })
        defer { noteMaughamNotesMoved() }
        try await flushBurstNow()
    }

    // MARK: - Reopen

    /// **Reopen** a settled note: one `annotationReopen` naming it, no text.
    /// ⌘Z settles it again with the answer it had (a stet carrying the same
    /// `userResponse`).
    public func reopenMaughamNote(noteId id: String, undoManager: UndoManager?) async throws {
        try requireWritable("reopenMaughamNote")
        try requireDispositionPermitted(.annotationReopen)
        guard let note = maughamNote(id) else { throw MaughamNoteError.unknownNote }
        guard note.status == .settled else { throw MaughamNoteError.notSettled }
        let response = _opLogMirror
            .filter { $0.kind == .annotationStet && $0.provenance?.sourceAnnotationId == id }
            .max { $0.opId < $1.opId }?.provenance?.userResponse
        try await appendLifecycleOp(kind: .annotationReopen, sourceAnnotationId: id, userResponse: nil)
        OpUndoRegistrar.register(
            undoManager, actionName: "Reopen Note", target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                guard doc.maughamNote(id)?.status == .open else {
                    doc.declineUndo(.reopen)
                    return
                }
                await doc.refusingLoudly {
                    try await doc.appendLifecycleOp(
                        kind: .annotationStet, sourceAnnotationId: id, userResponse: response)
                }
            },
            redo: { [weak undoManager] doc in
                await doc.redoingLoudly(.reopen) {
                    try await doc.reopenMaughamNote(noteId: id, undoManager: undoManager)
                }
            })
    }

    /// A settling answer's ⌘Z: while the note still shows settled, the
    /// compensating `annotationReopen`; ⇧⌘Z answers again through `redo`.
    private func registerSettlingUndo(
        _ undoManager: UndoManager?, actionName: String, id: String, drifted: UndoDecline,
        redo: @escaping @MainActor (Document, UndoManager?) async -> Void
    ) {
        OpUndoRegistrar.register(
            undoManager, actionName: actionName, target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                guard doc.maughamNote(id)?.status == .settled else {
                    doc.declineUndo(drifted)
                    return
                }
                await doc.refusingLoudly {
                    try await doc.appendLifecycleOp(
                        kind: .annotationReopen, sourceAnnotationId: id, userResponse: nil)
                }
            },
            redo: { [weak undoManager] doc in
                await redo(doc, undoManager)
            })
    }

    // MARK: - Said, never swallowed (Task 7)

    /// Which answer a ⇧⌘Z repeats, for what its refusal says.
    enum MaughamNoteRedo { case keepThis, useTheOther, keepBoth, removeThisOne, reopen }

    /// **A refused ⇧⌘Z of an answer is said** (Task 7, carried from Task 4's
    /// review). `refusingLoudly` says a door's refusal in the disposition's
    /// words and only logs anything else; here a refusal of the TEXT (the
    /// stamp's or the yield's, `textNotPermitted`) says Use The Other's own
    /// sentence, and a note that moved on — the paragraph changed, the note
    /// answered or gone elsewhere — says so too, the way a drifted ⌘Z does.
    func redoingLoudly(_ verb: MaughamNoteRedo, _ work: @MainActor () async throws -> Void) async {
        do {
            try await work()
        } catch let refusal as PostureRefusal {
            declineUndo(refusal.cause == .textNotPermitted ? Self.redoTextDecline(verb) : refusal.undoDecline)
        } catch let error as MaughamNoteError {
            declineUndo(Self.redoDecline(verb, error))
        } catch AnnotationAcceptError.paragraphChangedDuringThePress {
            // Remove This One's press refused: another device's words reached
            // the paragraph while the redo saved typing first.
            declineUndo(Self.redoDecline(verb, .pageMovedOn))
        } catch {
            documentLog.error("Maugham note redo failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A ⇧⌘Z the text's doors refused: the verb's own sentence. A verb that
    /// writes no text is never refused by them; it says the disposition's.
    static func redoTextDecline(_ verb: MaughamNoteRedo) -> UndoDecline {
        switch verb {
        case .useTheOther: return .redoUseTheOtherText
        case .removeThisOne: return .redoRemoveThisOneText
        case .keepThis, .keepBoth, .reopen: return .notPermitted
        }
    }

    static func redoDecline(_ verb: MaughamNoteRedo, _ error: MaughamNoteError) -> UndoDecline {
        switch verb {
        case .keepThis: return .redoKeepThis
        case .keepBoth: return .redoKeepBoth
        case .reopen: return .redoReopenMaughamNote
        case .removeThisOne:
            switch error {
            case .alreadySettled: return .redoRemoveThisOneAnswered
            case .pageMovedOn, .unknownNote, .notSettled, .otherVersionDidNotStand: return .redoRemoveThisOneMoved
            }
        case .useTheOther:
            switch error {
            case .alreadySettled: return .redoUseTheOtherAnswered
            case .pageMovedOn, .unknownNote, .notSettled: return .redoUseTheOtherMoved
            case .otherVersionDidNotStand: return .redoUseTheOtherClock
            }
        }
    }

    /// **Maugham's notes moved under a text write** (Task 7): Use The Other,
    /// Remove This One and their ⌘Z change them by a typing line alone, whose flush moves
    /// `tasksVersion` always but `annotationsVersion` only where the piece
    /// already holds an annotation line — so the note's own signal is moved
    /// here, once, and the live splice does not lean on the task count.
    func noteMaughamNotesMoved() {
        annotationsVersion &+= 1
    }
}
