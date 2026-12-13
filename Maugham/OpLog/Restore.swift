// Maugham/OpLog/Restore.swift
import Foundation
import MaughamCore

public enum Restore {
    public enum Scope: Equatable {
        case document
        case paragraph(String)
    }

    /// Build a checkpoint_restore op that turns `current` into `target` for the
    /// given scope. Returns nil when no changes are needed.
    ///
    /// A step-2 line (#162, spec rule 3): a paragraph the target holds and the
    /// present does not is brought back, so the line lists it in `restored`
    /// and writes its text as a change, even where the words are the ones it
    /// had when it left. Only the target's paragraphs are written: in an old
    /// log's derive `paragraphs` also holds every paragraph ever taken out,
    /// and a step-2 line giving one of those text would bring it back.
    /// (Taking out what the target lacks is the caller's: `Document
    /// .applyRestore` removes it, for a rewind and a checkpoint revert alike.)
    public static func buildRestoreOp(
        current: Deriver.DerivedState,
        target: Deriver.DerivedState,
        scope: Scope,
        docId: String,
        device: String,
        session: String,
        sourceCheckpoint: String,
        synthesisSource: SynthesisSource? = nil,
        lastSeen: (String) -> String? = { _ in nil }
    ) -> Op? {
        // A legacy log with no order derives an empty sequence through
        // `derive`; its members are then every paragraph it holds.
        func members(_ state: Deriver.DerivedState) -> Set<String> {
            state.sequence.isEmpty ? Set(state.paragraphs.keys) : Set(state.sequence)
        }
        let inTarget = members(target), inCurrent = members(current)
        let candidatePids: [String]
        switch scope {
        case .document:
            candidatePids = inTarget.sorted()
        case .paragraph(let pid):
            candidatePids = [pid]
        }
        var changes: [Op.ParagraphChange] = []
        var restored: [String] = []
        for pid in candidatePids {
            let curr = current.paragraphs[pid]
            guard let next = target.paragraphs[pid] else { continue }
            let comesBack = inTarget.contains(pid) && !inCurrent.contains(pid)
            guard curr != next || comesBack else { continue }
            // A paragraph off the page now has no current text: its `prior`
            // is the words this Mac last saw of it (`lastSeen`), so a return
            // over words another device typed unseen is told, not silent
            // (the lead's ruling, 2026-12-13; `ParagraphMembership`'s told
            // revert).
            let prior = curr ?? (comesBack ? lastSeen(pid) : nil)
            changes.append(.init(paragraphId: pid, prior: prior, next: next))
            if comesBack { restored.append(pid) }
        }
        guard !changes.isEmpty else { return nil }
        return Op(
            opId: ULID.generate(),
            docId: docId,
            at: Date(),
            device: device,
            session: session,
            kind: .checkpointRestore,
            changes: changes,
            sequence: nil,
            provenance: .init(
                sourceCheckpoint: sourceCheckpoint,
                synthesisSource: synthesisSource)
        ).markedStepTwo(restored: restored)
    }

    /// **What a checkpoint revert does to a chapter, counted** (#163; Denver,
    /// 2026-12-11: "it restores the state and words as they were then"): the
    /// sheet's preview and the window's result line both read it, so what the
    /// sheet promises is what the toast reports. Pure, from the chapter now
    /// and the chapter at the checkpoint, each derived with the sequence
    /// fallback.
    ///
    /// - `changed`: paragraphs in both whose words differ.
    /// - `moved`: paragraphs in both put back in their old place — as few as
    ///   the order needs: those outside the longest run the two orders share.
    /// - `broughtBack`: paragraphs the checkpoint holds that are not on the
    ///   page now, returned as themselves.
    /// - `removed`: paragraphs on the page now the checkpoint does not hold,
    ///   written since.
    ///
    /// - `archived`: the notes archived with the removed paragraphs (the
    ///   sweep's open notes on them, and accepts stranded on them), set by
    ///   whoever knows the notes (`PartialRestorePicker.revertPlan` before,
    ///   `Document.revertToCheckpoint` after); never more than zero without
    ///   a removal.
    ///
    /// A paragraph that both moved and changed counts once in `changed` and
    /// once in `moved`: the sentence says both things happen to it.
    public struct RevertCounts: Equatable, Sendable {
        public var changed = 0
        public var moved = 0
        public var broughtBack = 0
        public var removed = 0
        public var archived = 0

        public static let zero = RevertCounts()
        public var isZero: Bool { self == .zero }

        public static func + (a: RevertCounts, b: RevertCounts) -> RevertCounts {
            RevertCounts(changed: a.changed + b.changed, moved: a.moved + b.moved,
                         broughtBack: a.broughtBack + b.broughtBack, removed: a.removed + b.removed,
                         archived: a.archived + b.archived)
        }

        public init(changed: Int = 0, moved: Int = 0, broughtBack: Int = 0, removed: Int = 0,
                    archived: Int = 0) {
            (self.changed, self.moved, self.broughtBack, self.removed, self.archived)
                = (changed, moved, broughtBack, removed, archived)
        }

        public init(from current: Deriver.DerivedState, to target: Deriver.DerivedState) {
            let now = Set(current.sequence), then = Set(target.sequence)
            let common = now.intersection(then)
            changed = common.filter { current.paragraphs[$0] != target.paragraphs[$0] }.count
            broughtBack = then.subtracting(now).count
            removed = now.subtracting(then).count
            // The common paragraphs in today's order, each by its place then;
            // the longest increasing run stays, every other one moves back.
            var placeThen: [String: Int] = [:]
            for (i, id) in target.sequence.enumerated() where common.contains(id) && placeThen[id] == nil {
                placeThen[id] = i
            }
            var seen: Set<String> = []
            let places = current.sequence.compactMap { id -> Int? in
                guard seen.insert(id).inserted else { return nil }
                return placeThen[id]
            }
            moved = places.count - Self.longestIncreasingRun(places)
        }

        /// The length of the longest strictly increasing subsequence.
        private static func longestIncreasingRun(_ xs: [Int]) -> Int {
            var tails: [Int] = []
            for x in xs {
                var lo = 0, hi = tails.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if tails[mid] < x { lo = mid + 1 } else { hi = mid }
                }
                if lo == tails.count { tails.append(x) } else { tails[lo] = x }
            }
            return tails.count
        }

        /// **The sheet's preview**: "Reverting will change N paragraphs, move
        /// M back, bring back K, remove J written since, and archive A notes
        /// on them." Each clause only when its count is not zero (the archive
        /// clause follows the removal, "on it" for one paragraph); "paragraph(s)" rides on whichever
        /// clause comes first. With nothing to do: "Nothing to revert: the
        /// text is as it was then."
        public var previewSentence: String {
            var clauses: [String] = []
            func counted(_ n: Int) -> String {
                guard clauses.isEmpty else { return "\(n)" }
                return n == 1 ? "1 paragraph" : "\(n) paragraphs"
            }
            if changed > 0 { clauses.append("change \(counted(changed))") }
            if moved > 0 { clauses.append("move \(counted(moved)) back") }
            if broughtBack > 0 { clauses.append("bring back \(counted(broughtBack))") }
            if removed > 0 { clauses.append("remove \(counted(removed)) written since") }
            if archived > 0 {
                clauses.append("archive \(archived) note\(archived == 1 ? "" : "s") on \(removed == 1 ? "it" : "them")")
            }
            guard !clauses.isEmpty else { return "Nothing to revert: the text is as it was then." }
            return "Reverting will \(Self.series(clauses))."
        }

        /// **The window's result line**: "Reverted: N changed, M moved, K
        /// brought back, J removed, A notes archived." Each clause only when not zero; nil when
        /// the revert changed nothing (nothing is said).
        public var resultSentence: String? {
            let clauses = [
                changed > 0 ? "\(changed) changed" : nil,
                moved > 0 ? "\(moved) moved" : nil,
                broughtBack > 0 ? "\(broughtBack) brought back" : nil,
                removed > 0 ? "\(removed) removed" : nil,
                archived > 0 ? "\(archived) note\(archived == 1 ? "" : "s") archived" : nil,
            ].compactMap { $0 }
            return clauses.isEmpty ? nil : "Reverted: \(clauses.joined(separator: ", "))."
        }

        /// "a", "a and b", "a, b, and c" — the preview's serial comma.
        private static func series(_ parts: [String]) -> String {
            guard parts.count > 2 else { return parts.joined(separator: " and ") }
            return parts.dropLast().joined(separator: ", ") + ", and " + parts[parts.count - 1]
        }
    }

    /// **The lines that answer the notes a checkpoint revert moves the text
    /// under** (#128 item 2, RULING-28; RULING-57, RULING-26): per note in
    /// `changes` (`RewindImpact.strandedAccepts(_:writing:removing:)` and
    /// `returningAccepts`), a changes-free
    /// `claudeAcceptRevert` for one it strands and a changes-free
    /// `claudeAccept` carrying the accept's reply for one it returns — the
    /// full rewind's instruments, stamped with the checkpoint rather than
    /// `.rewind`. Built, never appended: the caller appends them behind the
    /// restore op they answer, and the writer census counts that caller
    /// (`manuscriptWriterCallSites`).
    static func travelStatusLines(
        _ changes: [RewindImpact.TravelStatusChange],
        docId: String, device: String, session: String,
        sourceCheckpoint: String
    ) -> [Op] {
        changes.map { note in
            Op(
                opId: ULID.generate(),
                docId: docId, at: Date(),
                device: device, session: session,
                kind: note.class == .stranded ? .claudeAcceptRevert : .claudeAccept,
                changes: [],
                sequence: nil,
                provenance: Op.Provenance(
                    sessionId: session,
                    sourceCheckpoint: sourceCheckpoint,
                    sourceAnnotationId: note.annotationId,
                    userResponse: note.class == .returning ? note.userResponse : nil)
            ).markedStepTwo()
        }
    }
}
