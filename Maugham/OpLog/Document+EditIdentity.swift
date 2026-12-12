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
    /// `reporter` is the view it comes from (nil from a caller with one
    /// view only, which never changes hands: `takeTheStack`).
    func recordCommittedEdit(_ edit: CommittedEdit, from reporter: EditIdentityReporter? = nil) {
        takeTheStack(for: reporter)
        _recordedEdits.append(edit)
    }

    /// **A writer outside the editor names what it did** (plan 1 Task 6):
    /// the edits it is about to hand `setFullText`, in order, each against
    /// the text before it (as `recordCommittedEdit` takes them), or none from
    /// a writer that cannot say exactly (its delivery then falls back,
    /// counted `.noReport`). Call it immediately before the `setFullText` it
    /// describes; `TripwireGrepTests.test_everySetFullTextCallerNamesItsAct`
    /// holds every caller to a named act.
    ///
    /// Every call is a reporter of its own, never an editor view's: the
    /// editor's undo, redo, burst and held line and any edits it left
    /// undelivered are dropped first, so the write is never judged against
    /// them, and an editor's later ⌘Z meets no record of the write's (it
    /// falls back, `.staleBaseline`, never judged against the wrong record).
    /// No state outlives the call but the stack owner it leaves (see
    /// `_identityStackOwner`'s lifecycle), which the editor's next report
    /// replaces.
    func recordWritersEdits(_ edits: [CommittedEdit]) {
        _recordedEditsUnreportable = false
        _identityMemory.forgetTheEditorsStack()
        _identityStackOwner = EditIdentityReporter()
        _recordedEdits = edits
    }

    /// What the editor says beside its edits (Task 4), handed to the door's
    /// memory; plain unobserved storage like `recordCommittedEdit`. Each
    /// lands before the delivery it is about (the editor tells it in
    /// `textDidChange`, before the binding is set), so `displayText` is the
    /// text that delivery's edits begin from. Whatever it writes, the next
    /// render that changes the page reseeds it: blankness is the memory's
    /// own (`Memory.isBlank`), so no write can leave a stale "blank".
    func noteEditIdentity(_ note: EditIdentityNote, from reporter: EditIdentityReporter? = nil) {
        if note == .undeliveredEditsAbandoned, let reporter, let owner = _identityStackOwner,
           owner != reporter {
            // Another view abandoning its own: none of its edits are held
            // here (they went when this view took the stack).
            return
        }
        takeTheStack(for: reporter)
        switch note {
        case .undoGroupBoundary:
            _identityMemory.noteUndoGroupBoundary()
        case .typingRunStarted:
            _identityMemory.noteBurstStart(text: displayText)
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

    /// **One view's stack at a time** (two windows on one document: one
    /// `Document`, two text views, two undo stacks). A report from a view
    /// other than the one the memory's undo, redo, burst and held line came
    /// from drops them (`Memory.forgetTheEditorsStack`) and the edits the
    /// other view left undelivered, so no delivery is judged against
    /// another view's stack: an undo the first view still holds then falls
    /// back, counted (`.staleBaseline`). The cut markers stay: a cut in one
    /// window pasted in the other is the same writer moving the same words
    /// (the token proves it), on one pasteboard, in one text.
    private func takeTheStack(for reporter: EditIdentityReporter?) {
        guard let reporter else { return }
        if let owner = _identityStackOwner, owner != reporter {
            _recordedEdits = []
            _recordedEditsUnreportable = false
            _identityMemory.forgetTheEditorsStack()
        }
        _identityStackOwner = reporter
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
    /// would drop (`Memory.isBlank`, read off the memory itself): a stale
    /// paragraph count left in a blank memory makes the next `choose` drop
    /// nothing, so the `.noReport` path builds no paragraph list per
    /// keystroke.
    private func reseedIdentityMemory(_ paragraphs: @autoclosure () -> [ParagraphEditIdentity.Paragraph]) {
        guard !_identityMemory.isBlank else { return }
        _identityMemory.reseed(paragraphs())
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
        // A writer that says its rewrite kept every paragraph where it was
        // (`.inPlace`: a link rename, a figure relabel) is taken at its word
        // only while the paragraph count agrees. One that changed the count
        // described its rewrite wrongly, so the words decide, counted as
        // `.inconsistent` (its report does not describe the text after);
        // `choose` itself would read such edits by the typing rules.
        if displayParsed.count != sequence.count, edits.allSatisfy({ $0.act == .inPlace }) {
            return fallBack(.inconsistent, displayParsed: displayParsed, priorByIdStripped: priorByIdStripped)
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
            return fallBack(reason, displayParsed: displayParsed, priorByIdStripped: priorByIdStripped)
        case .success(let answer):
            outcome = answer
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
        var pairs: [(id: String, text: String)] = []
        pairs.reserveCapacity(outcome.slots.count)
        for (slot, parsed) in zip(outcome.slots, displayParsed) {
            switch slot {
            case .kept(let id), .returned(let id):
                // A returned paragraph keeps its id; `recordTheDeliverysReturns`
                // marks it once the delivery stands.
                pairs.append((id, parsed.text))
            case .new:
                pairs.append((mint(), parsed.text))
            }
        }
        lastIdentityOutcome = outcome
        return pairs
    }

    /// Each paragraph the delivery `setFullText` just applied brought back
    /// (`.returned` in `lastIdentityOutcome`) goes through the one primitive,
    /// `returnParagraph`: the delivery has already put it in its place with
    /// its words, so only its return is recorded. Called once the order
    /// stands, and before the page is mirrored, so nothing re-renders.
    internal func recordTheDeliverysReturns() {
        guard let outcome = lastIdentityOutcome else { return }
        for (index, slot) in outcome.slots.enumerated() {
            guard case .returned(let id) = slot, index < sequence.count, sequence[index] == id else { continue }
            returnParagraph(id: id, after: index == 0 ? nil : sequence[index - 1], text: paragraphs[id] ?? "")
        }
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
        if _identityMemory.isBlank || (keepingMemoryIfIdsStand && pairs.map(\.id) == sequence) { return pairs }
        reseedIdentityMemory(pairs.map { .init(id: $0.id, text: $0.text) })
        return pairs
    }
}

/// **What a writer outside the editor hands `Document.recordWritersEdits`**:
/// the edits it made, built from what it knows, never read off a diff of the
/// two texts (a diff cannot tell look-alike lines apart, so its ranges would
/// be a guess reported as a fact).
extension CommittedEdit {

    /// The one edit that makes `after` from `before` by inserting at the
    /// UTF-16 offset `at`, which the writer knows (an append's end, an
    /// essay's end); nil when `after` is not `before` with something
    /// inserted exactly there, so the writer reports nothing.
    static func insertion(at: Int, into before: String, giving after: String, act: Act = .typing) -> CommittedEdit? {
        let b = Array(before.utf16), a = Array(after.utf16)
        let inserted = a.count - b.count
        guard at >= 0, at <= b.count, inserted >= 0,
              a[0..<at].elementsEqual(b[0..<at]),
              a[(at + inserted)...].elementsEqual(b[at...]) else { return nil }
        return CommittedEdit(range: at..<at, replacement: String(decoding: a[at..<(at + inserted)], as: UTF16.self),
                             act: act)
    }

    /// The edits that take `edits`' result back to `before`, in the same
    /// form (in order, each against the text before it): edit k's
    /// replacement, where it stands after it, put back to the words it
    /// replaced, the last edit's first. Nil when an edit does not apply.
    static func inverse(of edits: [CommittedEdit], from before: String) -> [CommittedEdit]? {
        var text = Array(before.utf16)
        var undone: [CommittedEdit] = []
        for edit in edits {
            let l = edit.range.lowerBound, e = edit.range.upperBound
            guard l >= 0, l <= e, e <= text.count else { return nil }
            let replaced = String(decoding: text[l..<e], as: UTF16.self)
            let inserted = Array(edit.replacement.utf16)
            undone.append(CommittedEdit(range: l..<(l + inserted.count), replacement: replaced, act: edit.act))
            text.replaceSubrange(l..<e, with: inserted)
        }
        return undone.reversed()
    }
}
