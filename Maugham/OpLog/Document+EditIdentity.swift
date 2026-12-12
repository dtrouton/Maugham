import Foundation
import MaughamCore

/// **The identity door** (recorded, not guessed, plan 1): which paragraph is
/// which after a delivery to `setFullText` is chosen here, and only here.
///
/// With edits the editor reported (`recordCommittedEdit`), the answer is
/// `ParagraphEditIdentity.choose`'s: read from the edit, never from the
/// words. Without them, or when they cannot be used, the words decide
/// (`RenderFilter.restorePairs`): a fallback that runs only under an
/// `IdentityFallback.Reason` and is counted by it in the project's
/// `IdentityFallbackCounter` (`noteIdentityFallback`; counts only, never
/// words). `TripwireGrepTests
/// .test_paragraphIdentityIsChosenThroughOneDoor` holds each call to one
/// production site, this file's.
///
/// The state it reads and keeps (`_recordedEdits`, `_identityMemory`,
/// `_identityBaselineOrder`, `lastIdentityOutcome`) is declared in
/// `Document.swift`, each with its lifecycle.
extension Document {

    /// Records one edit the editor committed, against the text before it
    /// (after the edits recorded before it). Plain unobserved storage, the
    /// `recordPostEditCursor` precedent: the next `setFullText` consumes it.
    func recordCommittedEdit(_ edit: CommittedEdit) {
        _recordedEdits.append(edit)
    }

    /// What the editor says beside its edits (Task 4), handed to the door's
    /// memory; plain unobserved storage like `recordCommittedEdit`. Each
    /// lands before the delivery it is about (the editor tells it in
    /// `textDidChange`, before the binding is set), so `displayText` is the
    /// text that delivery's edits begin from. Only a burst's start writes
    /// anything a reseed would drop; boundaries, releases and a burst's end
    /// on a blank memory change nothing, so `_identityMemoryIsBlank` stays
    /// true to its meaning.
    func noteEditIdentity(_ note: EditIdentityNote) {
        switch note {
        case .undoGroupBoundary:
            _identityMemory.noteUndoGroupBoundary()
        case .typingRunStarted:
            _identityMemory.noteBurstStart(text: displayText)
            _identityMemoryIsBlank = false
        case .typingRunEnded:
            _identityMemory.noteBurstEnd()
        case .caretLeft:
            _identityMemory.release(reason: .caretLeft)
        case .unreportableEdit:
            _recordedEditsUnreportable = true
        case .undeliveredEditsAbandoned:
            _recordedEdits = []
            _recordedEditsUnreportable = false
        }
    }

    /// The page changed other than through the door: drops the edits no
    /// delivery consumed and everything the memory held, and stands the door
    /// on the order as it is now. `recomputeDisplayText()` calls it for every
    /// render that changed the page (load, merges and `takeIn`,
    /// `applyRestore`, the primitives, an accept), and the husk at `close()`.
    func noteTextChangedOutsideTheDoor() {
        _recordedEdits = []
        _recordedEditsUnreportable = false
        lastIdentityOutcome = nil
        reseedIdentityMemory(sequence.map { .init(id: $0, text: paragraphs[$0] ?? "") })
        _identityBaselineOrder = sequence
    }

    /// Drops what the memory holds. Skipped when it holds nothing a reseed
    /// would drop (`_identityMemoryIsBlank`): a stale paragraph count left
    /// in a blank memory makes the next `choose` drop nothing, so the
    /// `.noReport` path builds no paragraph list per keystroke.
    private func reseedIdentityMemory(_ paragraphs: @autoclosure () -> [ParagraphEditIdentity.Paragraph]) {
        guard !_identityMemoryIsBlank else { return }
        _identityMemory.reseed(paragraphs())
        _identityMemoryIsBlank = true
    }

    /// Counts one fallback in this document's project's counter, found by
    /// its project folder, so a document is counted however it was loaded.
    /// None open (a bare unit-test document): nothing is counted.
    private func noteIdentityFallback(_ reason: IdentityFallback.Reason) {
        let key = _identityFallbackProjectKey ?? IdentityFallbackCounter.projectKey(for: opStore.projectURL)
        _identityFallbackProjectKey = key
        IdentityFallbackCounter.counter(forProjectKey: key)?.note(reason)
    }

    /// The ids for `text`'s paragraphs (`displayParsed`, in order), each with
    /// its display text: the ONE place a delivery's identity is chosen.
    /// Consumes the recorded edits whatever the answer.
    ///
    /// `before` is `sequence` with each paragraph's anchor-stripped text, and
    /// the text it is checked against is `displayText`: the text the editor
    /// held before the edits, as the door or the last render left it. Where
    /// they do not describe each other (`choose` checks every paragraph: an
    /// empty stored paragraph, one holding a blank line, one with leading or
    /// trailing whitespace the parse trims, an id in `sequence` with no
    /// text, an id held twice) the delivery falls back as `.staleBaseline`;
    /// the check is never bent.
    internal func chooseIdentities(
        for text: String, displayParsed: [ParsedParagraph],
        priorByIdStripped: [String: String], preservesHeldBlankLines: Bool
    ) -> [(id: String, text: String)] {
        let edits = _recordedEdits
        _recordedEdits = []
        let unreportable = _recordedEditsUnreportable
        _recordedEditsUnreportable = false
        // The order changed since the door last stood on it with no render to
        // say so: what the memory holds is about another page. Asked of every
        // delivery, so one with no edits cannot carry the change past it.
        if sequence != _identityBaselineOrder {
            reseedIdentityMemory(sequence.map { .init(id: $0, text: priorByIdStripped[$0] ?? "") })
            _identityBaselineOrder = sequence
        }
        // The editor made an edit it could not describe (a drag within it):
        // this delivery's words decide, whatever else was reported.
        if unreportable {
            return fallBack(.unsupportedAct, displayParsed: displayParsed, priorByIdStripped: priorByIdStripped)
        }
        guard !edits.isEmpty else {
            // No report. A delivery that changes nothing chose nothing, so it
            // is not a fallback and is not counted; its answer is still the
            // matcher's, byte for byte as before the door.
            let unchanged = text == displayText
            return fallBack(unchanged ? nil : .noReport, displayParsed: displayParsed,
                            priorByIdStripped: priorByIdStripped, keepingMemoryIfIdsStand: unchanged)
        }
        var before: [ParagraphEditIdentity.Paragraph] = []
        before.reserveCapacity(sequence.count)
        for id in sequence {
            guard let prior = priorByIdStripped[id] else {
                return fallBack(.staleBaseline, displayParsed: displayParsed, priorByIdStripped: priorByIdStripped)
            }
            before.append(.init(id: id, text: prior))
        }
        let chosen = ParagraphEditIdentity.choose(
            before: before, beforeText: displayText, edits: edits, afterText: text,
            preservesHeldBlankLines: preservesHeldBlankLines, memory: &_identityMemory)
        let outcome: ParagraphEditIdentity.Outcome
        switch chosen {
        case .failure(let reason):
            _identityMemoryIsBlank = true   // `choose` dropped it
            return fallBack(reason, displayParsed: displayParsed, priorByIdStripped: priorByIdStripped)
        case .success(let answer):
            outcome = answer
            _identityMemoryIsBlank = false
        }
        // `choose` re-splits with `ParagraphSpans`, which agrees with the
        // parser on every input; a slot count that differs says it did not.
        guard outcome.slots.count == displayParsed.count else {
            return fallBack(.parserDisagrees, displayParsed: displayParsed, priorByIdStripped: priorByIdStripped)
        }

        // Every id this answer must never re-issue: the order before, every
        // returned id, and (`idsGivenText`) any id a line once gave text,
        // as `restorePairs` excludes. Built only when something mints.
        var used: Set<String>?
        func mint() -> String {
            if used == nil {
                var all = Set(sequence).union(idsGivenText)
                for case .returned(let id) in outcome.slots { all.insert(id) }
                used = all
            }
            let fresh = ParagraphID.mintUnique(excluding: used!)
            used!.insert(fresh)
            return fresh
        }
        var mintedAReturn = false
        var pairs: [(id: String, text: String)] = []
        pairs.reserveCapacity(outcome.slots.count)
        for (slot, parsed) in zip(outcome.slots, displayParsed) {
            switch slot {
            case .kept(let id):
                pairs.append((id, parsed.text))
            case .returned:
                // Until Task 5's primitive puts a paragraph back as itself, a
                // return is minted like any new paragraph
                // (`EditIdentityDoorTests.test_aReturnedSlotIsMintedUntilTask5`).
                mintedAReturn = true
                pairs.append((mint(), parsed.text))
            case .new:
                pairs.append((mint(), parsed.text))
            }
        }
        lastIdentityOutcome = outcome
        // The memory now names an id the page does not hold; until a return
        // keeps its id, it starts again from the page as it stands.
        if mintedAReturn {
            reseedIdentityMemory(pairs.map { .init(id: $0.id, text: $0.text) })
        }
        return pairs
    }

    /// The words decide (`RenderFilter.restorePairs`, unchanged), and the
    /// memory starts again from its answer. `reason` is counted; nil (a
    /// delivery that changed nothing) is not. `keepingMemoryIfIdsStand`
    /// keeps the memory when the matcher's ids are the order as it was.
    private func fallBack(
        _ reason: IdentityFallback.Reason?, displayParsed: [ParsedParagraph],
        priorByIdStripped: [String: String], keepingMemoryIfIdsStand: Bool = false
    ) -> [(id: String, text: String)] {
        if let reason { noteIdentityFallback(reason) }
        lastIdentityOutcome = nil
        let pairs = RenderFilter.restorePairs(
            priorByIdStripped: priorByIdStripped,
            storedOrder: sequence,
            displayParsed: displayParsed,
            cache: _shingleSetCache,
            neverMinting: idsGivenText)
        if _identityMemoryIsBlank || (keepingMemoryIfIdsStand && pairs.map(\.id) == sequence) { return pairs }
        reseedIdentityMemory(pairs.map { .init(id: $0.id, text: $0.text) })
        return pairs
    }
}
