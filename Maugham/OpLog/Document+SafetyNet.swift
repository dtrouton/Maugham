import Foundation
import MaughamCore
import os

private let netLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "UnexplainedLoss")

/// **The safety net** (told-not-silent design Part 5, RULING-69; plan 5
/// Task 7). At each merge into this open document, and at the adoption that
/// follows a merge's burst, the page before is compared with the page after
/// (`UnexplainedLoss.judge`); words that left it with nothing to explain them
/// go to `unexplainedLossSink` and are logged as a fault, by id, never words.
///
/// Watches merges, not loads (the plan's ruling R-F): at a load the only
/// "before" is the `.md`, which other devices also write. Both points are
/// taken inside one main-actor turn, so no keystroke falls between them.
extension Document {

    /// Test-observable: how many pages the net has judged, so a suite that
    /// asserts it recorded nothing can show it looked.
    static var netWatchesForTesting = 0
    /// Test-observable: paragraphs whose words left the page in a way only a
    /// line, a note or Core explained (they survived the words check).
    static var netExplainedForTesting = 0

    /// The page as the writer reads it now, for the net; nil when nothing
    /// is listening, so a Document with no sink pays nothing.
    func pageForTheNet() -> [UnexplainedLoss.Paragraph]? {
        guard unexplainedLossSink != nil else { return nil }
        return sequence.map { UnexplainedLoss.Paragraph(id: $0, text: Deriver.visibleText(paragraphs[$0] ?? "")) }
    }

    /// Judges the page now against `before`, the lines `arrived` and the log
    /// `ops` this Document now holds; `departed` are paragraphs that left
    /// with their lines (RULING-67). `absorbed` are the versions the log's
    /// joins hold; `unsavedInAbsorbed` the writer's unsaved changes to
    /// paragraphs those joins absorbed, which a merge took off the page and
    /// the next line writes for the fold to hold (review I4). Records and
    /// logs what it finds.
    func watchTheNet(
        before: [UnexplainedLoss.Paragraph], arrived: [Op], ops: [Op], departed: Set<String>,
        departedLines: [Op] = [], absorbed: [AbsorbedVersion] = [],
        unsavedInAbsorbed: [Op.ParagraphChange] = []
    ) {
        guard let sink = unexplainedLossSink, let after = pageForTheNet() else { return }
        Document.netWatchesForTesting += 1
        let (lost, explained) = UnexplainedLoss.judgeCounting(
            docId: docId, before: before, after: after, arrived: arrived,
            departedLines: departedLines, aliases: aliases,
            witnessLine: { id in ops.last { $0.opId == id } },
            notes: { self.maughamNotes() },
            held: {
                var held: [String: Set<String>] = [:]
                for version in absorbed {
                    held[version.absorbed, default: []].insert(Deriver.visibleText(version.otherText))
                }
                for change in unsavedInAbsorbed {
                    held[change.paragraphId, default: []].insert(Deriver.visibleText(change.next))
                }
                return held
            },
            absences: {
                // An all-old log's page is its newest order line alone: what
                // that line leaves out is out of play, and the net cannot tell
                // more. A step-2 log asks Core.
                guard ops.contains(where: { $0.orderRule != nil }) else { return Set(before.map(\.id)) }
                return Deriver.departedOrOutOfPlay(ops: ops).union(departed)
            },
            at: Date())
        Document.netExplainedForTesting += explained
        guard !lost.isEmpty else { return }
        for loss in lost {
            netLog.fault(
                "words left the page with nothing to explain it: doc \(loss.docId, privacy: .public) paragraph \(loss.paragraphId, privacy: .public) after \(loss.afterParagraphId ?? "the top", privacy: .public)")
        }
        sink(lost)
    }
}

// MARK: - Restore (plan 5 Task 8; recorded, not guessed, plan 1 Task 8)

extension Document {

    /// **Restore** a recorded loss's words, or Recovered History's orphan:
    /// the paragraph back **as itself** where it can be, else a new one, at
    /// `place`, saved at once; ⌘Z takes it out again while it still holds
    /// those words.
    ///
    /// **As itself** (design part 3): when `paragraphId` may return as
    /// itself (`mayReturnAsItself`), it comes back through the one door,
    /// `returnParagraph`, under its own id, so its notes reopen (the sweep's
    /// archives, `reopenNotesOwedToReturns`, after the burst that writes the
    /// mark) and its translation, keyed by the id, is attached again. Its
    /// words are the ones the log last held for it when they show what the
    /// writer is restoring (`wordsToReturn`), so a task's `t-` anchor comes
    /// back with them. Otherwise, or when the return is refused, a new
    /// paragraph through the ordinary insert, as before.
    ///
    /// The writer's unsaved typing is saved first. Asks the text's doors
    /// before it writes: the Document's stamp (`mayWriteItsText`) and the
    /// window's yield-aware posture (`mayWrite`). `whenSaved` runs only once
    /// the words are saved (fix wave M1): until then the entry is the only
    /// copy of them that survives a quit. A second press while they stand
    /// is refused by `UnexplainedLoss.wordsStand`, which counts them back by
    /// instance, so the entry kept through a failed save never writes them
    /// twice. `keepingTheStack`: the press follows one of the same sheet's
    /// own Restores, so the stack holds that Restore's ⌘Z and no native
    /// typing (the sheet is window-modal); it is kept. `trustedCreations`:
    /// `Deriver.trustedCreations` of this mirror, when a batch asked it once
    /// for all its presses (fix round 1, M1); else asked here, and only when
    /// the id is not standing. `unlessStanding`: where the words already
    /// stand, the id showing them; asked after the save drains, in the turn
    /// that writes. `refusingWhereTheWordsStand`: asked in the same turn,
    /// true refuses the press with `UnexplainedLoss.RestoreRefusal`
    /// (the safety net's Restore, #170 N3). Returns the id that stands.
    @discardableResult
    func restoreLostWords(
        _ text: String, at place: UnexplainedLoss.Place, asParagraph paragraphId: String? = nil,
        undoManager: UndoManager?, mayWrite: (@MainActor () -> Bool)? = nil,
        keepingTheStack: Bool = false, trustedCreations: Set<String>? = nil,
        unlessStanding: (@MainActor () -> String?)? = nil,
        refusingWhereTheWordsStand: (@MainActor () -> Bool)? = nil,
        whenSaved: (@MainActor () -> Void)? = nil
    ) async throws -> String {
        try requireWritable("restoreLostWords")
        if !pending.isEmpty() { try await flushBurstNow() }
        guard mayWriteItsText else {
            throw PostureRefusal(kind: .typingBurst, leftAsItWas: "the text", cause: .textNotPermitted)
        }
        try Self.requireYieldAwareWrite(mayWrite, kind: .typingBurst, cause: .textNotPermitted)
        // Asked in the same turn as the write, after the last suspension
        // before it (fix round 1, I1): an overlapping press, or one after a
        // failed save, finds the paragraph an earlier one set down, and
        // writes nothing and clears no stack.
        if let standing = unlessStanding?() { return standing }
        // The safety net's Restore asks again here (#170 N3): its verb asked
        // before the save, and the words can come back during it.
        if refusingWhereTheWordsStand?() == true { throw UnexplainedLoss.RestoreRefusal.wordsStandAgain }
        // How many paragraphs show the words before this press sets them
        // down: its ⇧⌘Z asks against it (#174 R7), until its ⌘Z takes them
        // out and counts again: words that came to stand elsewhere between
        // the press and the ⌘Z are no return of these (#177 U4).
        let showing = ShowingBefore(paragraphsShowing(text))

        // Use The Other's choreography: the text reaches the editor as an
        // external replace, so native typing undo is dropped first and the
        // apply is flagged undo-coherent before the write.
        if !keepingTheStack, let um = undoManager, !um.isUndoing, !um.isRedoing { um.removeAllActions() }
        _undoCoherentApplyPending = true
        let after: String?
        switch place {
        case .after(let id): after = sequence.contains(id) ? id : nil
        case .top, .end: after = nil
        }
        var pid = ""
        // A copy returns as its root (fix round 1, I3): every derive reads a
        // copy's lines as the root's, so the page and a cold read agree.
        let returning = paragraphId.map { aliases[$0] ?? $0 }
        if let id = returning, mayReturnAsItself(id, trusted: trustedCreations) {
            // A refusal here is the door's own (the stamp, a closed piece):
            // the insert below asks the same and refuses too, so the press
            // throws rather than guessing a place.
            let at = place == .top ? nil : (after ?? sequence.last)
            if returnParagraph(id: id, after: at, text: wordsToReturn(id, shown: text)) { pid = id }
        }
        if pid.isEmpty {
            pid = insertParagraph(after: after, text: text)
            guard !pid.isEmpty else {
                throw PostureRefusal(kind: .typingBurst, leftAsItWas: "the text", cause: .textNotPermitted)
            }
            if place == .top, sequence.first != pid {
                reorder(sequence: [pid] + sequence.filter { $0 != pid })
            }
        }
        let restored = pid

        // **Its own ⌘Z step** (fix round 1, M4): the press lands in a Task
        // continuation, outside any event, where the manager's implicit
        // event group opens lazily at the registration and stays open until
        // the next event ends: Restore All's second paragraph, or the
        // writer's next typing, would join it. Bracketed with `groupsByEvent`
        // off, as `EditorCoordinator.applyCommandEdit` brackets a command.
        let um = undoManager
        let ownGroup = um.map { $0.groupingLevel == 0 && !$0.isUndoing && !$0.isRedoing } ?? false
        let groupedByEvent = um?.groupsByEvent ?? false
        if ownGroup {
            um?.groupsByEvent = false
            um?.beginUndoGrouping()
        }
        OpUndoRegistrar.register(
            undoManager, actionName: "Restore", target: self,
            workTaskSink: { [weak self] in self?._lastUndoWorkTask = $0 },
            undo: { doc in
                guard doc.sequence.contains(restored),
                      doc.paragraphs[restored].map(Deriver.visibleText) == Deriver.visibleText(text) else {
                    doc.declineUndo(.restoreLostWords)
                    return
                }
                guard doc.mayWriteItsText, mayWrite?() ?? true else {
                    doc.declineUndo(.restoreLostWordsText)
                    return
                }
                // Through the removal door at the flush (`removals`), as any
                // deletion: the line names the paragraph, never a rewrite.
                doc._undoCoherentApplyPending = true
                doc.deleteParagraph(id: restored)
                showing.count = doc.paragraphsShowing(text)
                await doc.refusingLoudly { try await doc.flushBurstNow() }
            },
            redo: { [weak undoManager] doc in
                do {
                    // Where a merge has brought the words back since the
                    // ⌘Z, the redo writes nothing and says nothing: they
                    // stand (#174 R7, the plan's D2).
                    try await doc.restoreLostWords(
                        text, at: place, asParagraph: returning, undoManager: undoManager, mayWrite: mayWrite,
                        unlessStanding: { doc.wordsStanding(text, root: returning, showingBefore: showing.count) })
                } catch is PostureRefusal {
                    doc.declineUndo(.redoRestoreLostWordsText)
                } catch {
                    netLog.error("Restore redo failed: \(error.localizedDescription, privacy: .public)")
                }
            })
        // Closed before the save is awaited: nothing else joins the step.
        if ownGroup {
            um?.endUndoGrouping()
            um?.groupsByEvent = groupedByEvent
        }
        try await flushBurstNow()
        whenSaved?()
        return restored
    }

    /// The count a Restore's ⇧⌘Z asks against, shared with its ⌘Z.
    @MainActor
    private final class ShowingBefore {
        var count: Int
        init(_ count: Int) { self.count = count }
    }

    /// **Where `text`'s words stand**, or nil: more paragraphs show them
    /// than `showingBefore`, counted by instance as
    /// `UnexplainedLoss.wordsStand` counts them; `root`'s paragraph (or one
    /// sharing its root) when it is one of them, else the last. Recovered
    /// History's guard and a Restore's ⇧⌘Z both ask it.
    func wordsStanding(_ text: String, root: String?, showingBefore: Int) -> String? {
        let words = Deriver.visibleText(text)
        let showing = sequence.filter { paragraphs[$0].map(Deriver.visibleText) == words }
        guard showing.count > showingBefore else { return nil }
        return showing.first { root != nil && (aliases[$0] ?? $0) == root } ?? showing.last
    }

    /// How many paragraphs show `text`'s words now: the count
    /// `wordsStanding` starts from.
    func paragraphsShowing(_ text: String) -> Int {
        let words = Deriver.visibleText(text)
        return sequence.filter { paragraphs[$0].map(Deriver.visibleText) == words }.count
    }

    /// **Whether `id` may come back as itself** (recorded, not guessed,
    /// plan 1 Task 8): it is not standing, under its own id or as a copy of
    /// the same paragraph (`aliases`), so a return cannot put one paragraph
    /// on the page twice; and a manuscript line of this document's log gave
    /// it words and its creation is trusted (`Deriver.trustedCreations`,
    /// membership rule 2, fix round 1 I2), since a line can bring back only
    /// a paragraph whose creation stands: one named only by a note's line,
    /// or whose creating line departed, would show here and on no cold
    /// derive. Otherwise Restore sets the words down as a new paragraph.
    /// `trusted`: the set, asked once for a batch; else asked here.
    func mayReturnAsItself(_ id: String, trusted: Set<String>? = nil) -> Bool {
        let root = aliases[id] ?? id
        guard !sequence.contains(where: { $0 == id || (aliases[$0] ?? $0) == root }) else { return false }
        return (trusted ?? Deriver.trustedCreations(ops: _opLogMirror)).contains(root)
    }

    /// The words a paragraph returns with: the newest words a line of the
    /// log gave it (under its id or a copy's, by `Deriver.opOrder`) that show
    /// the words the writer is restoring, so what the page never showed (a
    /// task's `t-` anchor) returns with them; else the words as shown. Not
    /// `wordsLastSeen`: a `deleteParagraph` line's own emptied text is its
    /// newest change. A `t-` anchor that stands in another paragraph now is
    /// left out (fix round 1, M3): one to-do is never in two paragraphs.
    func wordsToReturn(_ id: String, shown: String) -> String {
        let root = aliases[id] ?? id
        let wanted = Deriver.visibleText(shown)
        var words = Deriver.newestText(of: idsSharing(root), in: _opLogMirror) {
            Deriver.visibleText($0) == wanted
        } ?? shown
        let returning = TaskAnchorID.anchors(in: words)
        guard !returning.isEmpty else { return words }
        let standing = Set(sequence.lazy.filter { $0 != id }.flatMap { TaskAnchorID.anchors(in: self.paragraphs[$0] ?? "") })
        for anchor in returning where standing.contains(anchor) {
            words = words.replacingOccurrences(of: TaskAnchorID.formatComment(anchor), with: "")
        }
        return words
    }

    /// `root` and every copy id the log aliases onto it.
    func idsSharing(_ root: String) -> Set<String> {
        var ids: Set<String> = [root]
        for (copy, original) in aliases where original == root { ids.insert(copy) }
        return ids
    }

    /// **Where Recovered History puts an orphan back** (plan 1 Task 8):
    /// after the nearest paragraph before it in the order that last held it
    /// (`RecoveredHistoryReport.Orphan.recordedPredecessors`) that stands
    /// now, under its own id or a copy's; first when it was first there;
    /// the chapter's end when none of them stands or no order held it.
    func restorePlace(for orphan: RecoveredHistoryReport.Orphan) -> UnexplainedLoss.Place {
        guard let predecessors = orphan.recordedPredecessors else { return .end }
        if predecessors.isEmpty { return .top }
        for p in predecessors {
            let root = aliases[p] ?? p
            if let standing = sequence.first(where: { $0 == p }) ?? sequence.first(where: { (aliases[$0] ?? $0) == root }) {
                return .after(standing)
            }
        }
        return .end
    }
}
