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
    /// with their lines (RULING-67). Records and logs what it finds.
    func watchTheNet(
        before: [UnexplainedLoss.Paragraph], arrived: [Op], ops: [Op], departed: Set<String>,
        departedLines: [Op] = []
    ) {
        guard let sink = unexplainedLossSink, let after = pageForTheNet() else { return }
        Document.netWatchesForTesting += 1
        let (lost, explained) = UnexplainedLoss.judgeCounting(
            docId: docId, before: before, after: after, arrived: arrived,
            departedLines: departedLines, aliases: aliases,
            witnessLine: { id in ops.last { $0.opId == id } },
            notes: { self.maughamNotes() },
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
    /// typing (the sheet is window-modal); it is kept. Returns the id that
    /// stands.
    @discardableResult
    func restoreLostWords(
        _ text: String, at place: UnexplainedLoss.Place, asParagraph paragraphId: String? = nil,
        undoManager: UndoManager?, mayWrite: (@MainActor () -> Bool)? = nil,
        keepingTheStack: Bool = false, whenSaved: (@MainActor () -> Void)? = nil
    ) async throws -> String {
        try requireWritable("restoreLostWords")
        if !pending.isEmpty() { try await flushBurstNow() }
        guard mayWriteItsText else {
            throw PostureRefusal(kind: .typingBurst, leftAsItWas: "the text", cause: .textNotPermitted)
        }
        try Self.requireYieldAwareWrite(mayWrite, kind: .typingBurst, cause: .textNotPermitted)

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
        if let id = paragraphId, mayReturnAsItself(id) {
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
                await doc.refusingLoudly { try await doc.flushBurstNow() }
            },
            redo: { [weak undoManager] doc in
                do {
                    try await doc.restoreLostWords(
                        text, at: place, asParagraph: paragraphId, undoManager: undoManager, mayWrite: mayWrite)
                } catch is PostureRefusal {
                    doc.declineUndo(.redoRestoreLostWordsText)
                } catch {
                    netLog.error("Restore redo failed: \(error.localizedDescription, privacy: .public)")
                }
            })
        try await flushBurstNow()
        whenSaved?()
        return restored
    }

    /// **Whether `id` may come back as itself** (recorded, not guessed,
    /// plan 1 Task 8): it is not standing, under its own id or as a copy of
    /// the same paragraph (`aliases`), so a return cannot put one paragraph
    /// on the page twice; this document's log has given it words
    /// (`idsGivenText`, any device's stream), so it was this document's; and
    /// its creation is among the log's lines (`Deriver.departed`, RULING-67),
    /// since a line can bring back only a paragraph whose creation stands.
    /// Otherwise Restore sets the words down as a new paragraph.
    func mayReturnAsItself(_ id: String) -> Bool {
        let root = aliases[id] ?? id
        guard idsGivenText.contains(id) || idsGivenText.contains(root),
              !sequence.contains(where: { $0 == id || (aliases[$0] ?? $0) == root }) else { return false }
        return !Deriver.departed(ops: _opLogMirror).contains(root)
    }

    /// The words a paragraph returns with: the newest words a line of the
    /// log gave it (under its id or a copy's) that show the words the writer
    /// is restoring, so what the page never showed (a task's `t-` anchor)
    /// returns with them; else the words as shown. Not `wordsLastSeen`: a
    /// `deleteParagraph` line's own emptied text is its newest change.
    func wordsToReturn(_ id: String, shown: String) -> String {
        let root = aliases[id] ?? id
        let wanted = Deriver.visibleText(shown)
        var best: (opId: String, words: String)?
        for op in _opLogMirror where Deriver.appliesToManuscript(op.kind) && op.opId > (best?.opId ?? "") {
            if let change = op.changes.last(where: {
                (aliases[$0.paragraphId] ?? $0.paragraphId) == root && Deriver.visibleText($0.next) == wanted
            }) { best = (op.opId, change.next) }
        }
        return best?.words ?? shown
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
