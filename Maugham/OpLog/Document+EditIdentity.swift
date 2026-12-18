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

    /// **A writer outside the editor names what it did** (plan 1 Task 6),
    /// handed in by `setFullText(_:reporting:)` before it chooses: the
    /// write's own report and nothing else, so no edit can be left between a
    /// report and its write.
    ///
    /// Every report is a reporter of its own, never an editor view's: the
    /// editor's undo, redo, burst and held line and any edits it left
    /// undelivered are dropped first, so the write is never judged against
    /// them, and an editor's later ⌘Z meets no record of the write's (it
    /// falls back, `.staleBaseline`, never judged against the wrong record).
    /// No state outlives the call but the stack owner it leaves (see
    /// `_identityStackOwner`'s lifecycle), which the next report replaces.
    func takeTheWritersReport(_ report: WriterReport) {
        _recordedEditsUnreportable = false
        _identityMemory.forgetTheEditorsStack()
        _identityStackOwner = EditIdentityReporter()
        switch report {
        case .edits(let edits): _recordedEdits = edits
        case .unreported: _recordedEdits = []
        }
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
            // A burst still running over this text carries on (a typo
            // fixed by arrowing back, a paste, a click away, an undo:
            // the whole-branch review's I2); only none, or one over
            // another text, starts afresh.
            _identityMemory.noteTypingResumed(text: displayText)
        case .typingRunEnded:
            // The burst outlives the run: what was typed stays typed until
            // the page changes outside the door (`noteTextChangedOutsideTheDoor`,
            // which carries it where the change left the words alone) or
            // the stack changes hands.
            break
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
    ///
    /// `oldText` / `oldOrder`, when given (`recomputeDisplayText`: the page
    /// and order the door stood on before this render), carry the burst's
    /// typed runs into the paragraphs the change left word for word
    /// (`Memory.reseed(_:carryingTypedRunsFrom:…)`), so another device's
    /// merge mid-typing does not forget what this writer typed (I2).
    func noteTextChangedOutsideTheDoor(from oldText: String? = nil, oldOrder: [String]? = nil) {
        _recordedEdits = []
        _recordedEditsUnreportable = false
        lastIdentityOutcome = nil
        if let oldText, let oldOrder, _identityMemory.hasBurst {
            _identityMemory.reseed(
                sequence.map { .init(id: $0, text: paragraphs[$0] ?? "") },
                carryingTypedRunsFrom: oldText, oldIds: oldOrder, to: displayText,
                newIds: sequence.filter { paragraphs[$0] != nil },
                preservesHeldBlankLines: DocumentFormat.ofManuscript(url: url).preservesHeldBlankLines)
        } else {
            reseedIdentityMemory(sequence.map { .init(id: $0, text: paragraphs[$0] ?? "") })
        }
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
        // only where the claim is checked: the paragraph count agrees, and no
        // edit could move a boundary (`inPlaceEditsKeepEveryLine`). A claim
        // that fails described its rewrite wrongly, so the words decide,
        // counted as `.inconsistent`: here the reason also means "an in-place
        // claim changed the count or could move a boundary". (`choose` itself
        // would read a changed count by the typing rules; it is never asked.)
        if edits.allSatisfy({ $0.act == .inPlace }),
           displayParsed.count != sequence.count || !Self.inPlaceEditsKeepEveryLine(edits, in: displayText) {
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

    /// **The joins and splits the delivery `setFullText` just applied** (plan
    /// 2a Task 6): each `absorbed` join and each `split` the door chose from
    /// the editor's edits is held pending (`PendingBuffer.recordJoin`,
    /// `.recordSplit`) for the burst that writes it; `pairs` are the
    /// delivery's ids, in the order of `lastIdentityOutcome.slots`. A delivery
    /// that fell back recorded neither (`lastIdentityOutcome` is nil); a
    /// counted fallback dropped what was pending (`fallBack`). The note list
    /// is marked to be worked out again (not bumped: no observable write on
    /// the keystroke), so a joined paragraph's notes show on its survivor the
    /// next time anything reads them. Called once the order stands, after
    /// `recordTheDeliverysReturns`.
    internal func recordTheDeliverysJoinsAndSplits(_ pairs: [(id: String, text: String)]) {
        guard let outcome = lastIdentityOutcome, !(outcome.absorbed.isEmpty && outcome.split.isEmpty) else { return }
        for split in outcome.split where split.newIndex < pairs.count {
            pending.recordSplit(half: pairs[split.newIndex].id, from: split.from)
        }
        for join in outcome.absorbed { pending.recordJoin(absorbed: join.from, into: join.into) }
        _annotationsCacheValid = false
    }

    /// **Whether in-place edits can move no paragraph boundary.** A boundary
    /// moves only where a line ends, becomes blank or stops being blank, or
    /// becomes or stops being a `<!-- ¶id -->` anchor line (`ParagraphSpans`'s
    /// rule). So each edit, applied in order: neither the units it replaces
    /// nor its replacement holds a member of `CharacterSet.newlines`
    /// (U+000A–U+000D, U+0085, U+2028, U+2029: every line terminator the
    /// parser ends a line on, and the vertical tab and form feed it trims as
    /// newlines), and the one line it is inside is written (holds a character
    /// outside `CharacterSet.whitespaces`, as the parser's blank test reads
    /// it) and is not an anchor-looking line (`<!--` first), before and after.
    /// Stricter than the parser by design: a Fountain held blank, an emptied
    /// line or a comment line refuses.
    ///
    /// By offsets: no edit adds or removes a line end (checked first), so
    /// the lines stay the before-text's lines, and an edit touches only its
    /// own. One pass over the text finds its line starts (and takes its
    /// UTF-16 once, to copy a line from); each edit finds
    /// its line by a binary search over those starts shifted by the edits
    /// already applied to lines above it, and copies that one line. Cost:
    /// one pass over the text per delivery, never per edit, then per edit
    /// its line plus O(edits · log lines); asked only of all-`.inPlace`
    /// deliveries.
    static func inPlaceEditsKeepEveryLine(_ edits: [CommittedEdit], in before: String) -> Bool {
        func isNewline(_ u: UInt16) -> Bool { (0x0A...0x0D).contains(u) || u == 0x85 || u == 0x2028 || u == 0x2029 }
        func isWrittenProse(_ line: [UInt16]) -> Bool {
            let s = String(decoding: line, as: UTF16.self)
            return s.unicodeScalars.contains { !CharacterSet.whitespaces.contains($0) }
                && !s.trimmingCharacters(in: .whitespaces).hasPrefix("<!--")
        }
        // Each line's [start, end) in the text before, end at its terminator.
        var starts: [Int] = [0], ends: [Int] = []
        var offset = 0
        for u in before.utf16 {
            if isNewline(u) { ends.append(offset); starts.append(offset + 1) }
            offset += 1
        }
        ends.append(offset)
        let units = Array(before.utf16)
        // The lines edits have rewritten so far, and each one's length change.
        var rewritten: [Int: [UInt16]] = [:]
        var delta: [Int: Int] = [:]
        func start(_ i: Int) -> Int { starts[i] + delta.reduce(0) { $1.key < i ? $0 + $1.value : $0 } }
        for edit in edits {
            let l = edit.range.lowerBound, e = edit.range.upperBound
            let inserted = Array(edit.replacement.utf16)
            guard l >= 0, l <= e, !inserted.contains(where: isNewline) else { return false }
            // The last line whose (shifted) start is at or before l.
            var lo = 0, hi = starts.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if start(mid) <= l { lo = mid } else { hi = mid - 1 }
            }
            let lineStart = start(lo)
            let line = rewritten[lo] ?? Array(units[starts[lo]..<ends[lo]])
            // Past the line's end, the replaced units would hold its terminator.
            guard e - lineStart <= line.count, isWrittenProse(line) else { return false }
            var after = line
            after.replaceSubrange((l - lineStart)..<(e - lineStart), with: inserted)
            guard isWrittenProse(after) else { return false }
            rewritten[lo] = after
            delta[lo, default: 0] += inserted.count - (e - l)
        }
        return true
    }

    /// The words decide (`RenderFilter.restorePairs`, unchanged), and the
    /// memory starts again from its answer. `reason` is counted; nil (a
    /// delivery that changed nothing) is not. `keepingMemoryIfIdsStand`
    /// keeps the memory when the matcher's ids are the order as it was.
    private func fallBack(
        _ reason: IdentityFallback.Reason?, displayParsed: [ParsedParagraph],
        priorByIdStripped: [String: String], keepingMemoryIfIdsStand: Bool = false
    ) -> [(id: String, text: String)] {
        if let reason {
            noteIdentityFallback(reason)
            // The words chose which paragraph is which: a join or split held
            // from an earlier delivery names ids this one may have moved, so
            // none is written (plan 2a Task 6; a guess is Task 7's to mark).
            pending.dropJoinsAndSplits()
        }
        lastIdentityOutcome = nil
        let pairs = RenderFilter.restorePairs(
            priorByIdStripped: priorByIdStripped,
            storedOrder: sequence,
            displayParsed: displayParsed,
            cache: _shingleSetCache,
            neverMinting: idsGivenText)
        // What the words guessed rides the next burst (plan 2a Task 7).
        if reason != nil {
            let guesses = Self.fallbackGuesses(pairs: pairs, before: sequence, priorByIdStripped: priorByIdStripped)
            if !guesses.isEmpty {
                pending.recordGuesses(guesses)
                // A guess moves notes (`liveHomes`): worked out again next read.
                _annotationsCacheValid = false
            }
        }
        if _identityMemory.isBlank || (keepingMemoryIfIdsStand && pairs.map(\.id) == sequence) { return pairs }
        reseedIdentityMemory(pairs.map { .init(id: $0.id, text: $0.text) })
        return pairs
    }
}

extension Document {

    /// **What a fallback delivery guessed** (plan 2a Task 7; Denver D4; the
    /// closing review's narrowing, 1.2): nothing, unless the delivery both
    /// left an id of the order `before` out and gave some paragraph an id
    /// whose words it does not hold (paired by likeness) or a fresh one
    /// (minted). Then each such id is guessed, and each left-out id a guessed
    /// removal whose likely successor is the guessed id nearest its words by
    /// the matcher's own scores (the word-shingle overlap or the character-
    /// bigram overlap, whichever is higher), "" when none shares any. An
    /// exact pairing is no guess: a delivery that only deletes, or only
    /// moves whole paragraphs (a drag in the editor), marks nothing, so no
    /// note turns Stale and no Accept refuses for it. Pure.
    internal nonisolated static func fallbackGuesses(
        pairs: [(id: String, text: String)], before: [String], priorByIdStripped: [String: String]
    ) -> PendingBuffer.GuessMarks {
        let onPage = Set(pairs.map(\.id))
        let leftOut = before.filter { !onPage.contains($0) }
        guard !leftOut.isEmpty else { return .init() }
        let guesses = pairs.filter { priorByIdStripped[$0.id] != $0.text }
        guard !guesses.isEmpty else { return .init() }
        let sets = guesses.map { (id: $0.id, shingles: ShingleMatcher.shingles(of: $0.text, k: 4),
                                  bigrams: ShingleMatcher.bigrams(of: $0.text)) }
        var removed: [String: String] = [:]
        for id in leftOut {
            let words = priorByIdStripped[id] ?? ""
            let shingles = ShingleMatcher.shingles(of: words, k: 4), bigrams = ShingleMatcher.bigrams(of: words)
            var best: (id: String, score: Double)?
            for g in sets {
                let score = max(ShingleMatcher.overlapCoefficient(shingles, g.shingles),
                                ShingleMatcher.bigramOverlap(bigrams, g.bigrams))
                if score > (best?.score ?? 0) { best = (g.id, score) }
            }
            removed[id] = best?.id ?? ""
        }
        return .init(guessed: Set(guesses.map(\.id)), removed: removed)
    }
}

/// **What a writer outside the editor hands `setFullText(_:reporting:)`**:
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

/// **What a writer outside an editor view tells the identity door with its
/// write** (`Document.setFullText(_:reporting:)`; plan 1 Task 6). The act is
/// in the edits themselves (`.inPlace` is checked by the door), so the one
/// thing a caller decides is whether it can say exactly what it did.
public enum WriterReport {
    /// The edits it made, in order, each against the text before it, built
    /// from what it knows (`CommittedEdit.insertion`, `.inverse`, a match's
    /// range), never from a diff of the two texts.
    case edits([CommittedEdit])
    /// It cannot say exactly: the words decide, counted `.noReport`.
    case unreported
}
