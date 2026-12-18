import Foundation

/// The result of reconciling a recovered (previously-unreadable, then
/// set-aside) op-log file against the current draft — Plan B's honest half.
/// A writer who quarantined an unreadable device file and later gets it
/// readable again needs to know what it carries that the merged draft, which
/// has been evolving without it, does not.
public struct RecoveredHistoryReport: Equatable, Sendable {
    public struct Orphan: Equatable, Sendable, Identifiable {
        public var id: String { paragraphId }
        public let paragraphId: String
        public let text: String
        /// **Where it stood** (recorded, not guessed, plan 1 Task 8): the
        /// ids before it in the last order line that held it, either log's,
        /// nearest first. `[]`: it was first there. `nil`: no order line ever
        /// held it. Derived from the lines alone (`recordedPredecessors(of:in:)`);
        /// the op log's format does not change.
        public let recordedPredecessors: [String]?

        /// The paragraph it followed in that order; nil when it was first
        /// or no order held it (`recordedPredecessors` tells which).
        public var afterParagraphId: String? { recordedPredecessors?.first }

        public init(paragraphId: String, text: String, recordedPredecessors: [String]? = nil) {
            self.paragraphId = paragraphId
            self.text = text
            self.recordedPredecessors = recordedPredecessors
        }
    }

    /// Recovered paragraphs NOT in the sequence the writer will actually see,
    /// in the returned file's own order. Which derivation that is depends on
    /// whether the return MOVED anything — see `report(currentOps:returnedOps:mergeHappened:)`.
    public let orphans: [Orphan]
    /// True when every returned op already exists in the current log —
    /// sync delivered the history while it was set aside.
    public let redundant: Bool

    public init(orphans: [Orphan], redundant: Bool) {
        self.orphans = orphans
        self.redundant = redundant
    }

    /// The honest aggregate of a sweep that touched several records — the
    /// History pane's Retry and `EditorHost`'s auto-return both attempt every
    /// held record for a document and then have to say ONE thing about it.
    ///
    /// Orphans concatenate in sweep order. `redundant` is true only when there
    /// was at least one report and EVERY one of them was redundant: a sweep in
    /// which anything came back carrying history the current log lacks is not
    /// a redundant sweep, and an EMPTY sweep is not redundant either (nothing
    /// was delivered, so there is nothing for sync to have already delivered).
    public static func aggregate(_ reports: [RecoveredHistoryReport]) -> RecoveredHistoryReport {
        RecoveredHistoryReport(
            orphans: reports.flatMap(\.orphans),
            redundant: !reports.isEmpty && reports.allSatisfy(\.redundant))
    }
}

/// Pure computation — no filesystem, no clock — deciding which paragraphs a
/// recovered history file carries that the sequence the writer will see does
/// not have.
public enum RecoveredHistory {
    /// The orphan accounting for one attempted return.
    ///
    /// `mergeHappened` is the load-bearing argument, and it is the caller's
    /// fact rather than this function's guess: `attemptReturn` has two
    /// outcomes, and only ONE of them moves the archive back into
    /// `.maugham/ops/`.
    ///
    /// - `true` — the file moved. The draft the writer will see derives from
    ///   `union(current, returned)`, so a returned paragraph that survives
    ///   that merge is not missing from anything.
    /// - `false` — nothing moved (sync had already refilled the destination;
    ///   the archive stays where it is). The draft the writer will see derives
    ///   from the CURRENT log alone, and the archive is not in it — so every
    ///   returned paragraph absent from `derive(current)` is an orphan, even
    ///   one that a hypothetical merge would have kept. Computing this branch
    ///   against the merge was the review's C1: an archive whose keyframe
    ///   *would* have won reported zero orphans while living in no readable
    ///   log, and the writer was told "nothing was missing".
    public static func report(
        currentOps: [Op], returnedOps: [Op], mergeHappened: Bool
    ) -> RecoveredHistoryReport {
        // The ops the writer's draft will actually derive from.
        let survivingOps = mergeHappened ? union(currentOps, returnedOps) : currentOps
        let survivingState = Deriver.deriveWithSequenceFallback(ops: survivingOps)
        let returnedState = Deriver.deriveWithSequenceFallback(ops: returnedOps)

        let survivingIds = Set(survivingState.sequence)
        let step2 = currentOps.contains(where: { $0.orderRule != nil })
            || returnedOps.contains(where: { $0.orderRule != nil })
        let removed = step2
            ? Self.removedOverBoth(currentOps, returnedOps, mergeHappened ? survivingOps : nil) : []
        var candidates = returnedState.sequence.map { ($0, returnedState.paragraphs[$0] ?? "") }
        if step2 {
            // A returned file is one device's lines: the paragraphs it types
            // in were mostly created in another file. Its words for one the
            // draft lacks are no less lost for that (fix round 1, I2).
            for absent in Deriver.absences(ops: returnedOps) where absent.absence == .departed {
                candidates.append((absent.id, absent.text))
            }
        }
        // A returned re-mint's copy id means the original the draft's log
        // folds it onto (final review F5): judged as that root.
        let kept = candidates.filter {
            let root = survivingState.aliases[$0.0] ?? $0.0
            return !survivingIds.contains(root) && !removed.contains(root) && !removed.contains($0.0)
        }
        // Where each stood: the last order either log holds that names it.
        let places = recordedPredecessors(of: Set(kept.map(\.0)), in: union(currentOps, returnedOps))
        let orphans = kept.map {
            RecoveredHistoryReport.Orphan(paragraphId: $0.0, text: $0.1, recordedPredecessors: places[$0.0])
        }

        // Unchanged by `mergeHappened`: this asks whether the CURRENT log
        // already holds every op the archive does, which is a fact about the
        // two op sets and not about what the filesystem did with them.
        let currentIds = Set(currentOps.map(\.opId))
        let redundant = returnedOps.allSatisfy { currentIds.contains($0.opId) }

        return RecoveredHistoryReport(orphans: orphans, redundant: redundant)
    }

    /// **Where each of `ids` stood** (recorded, not guessed, plan 1 Task 8):
    /// for each, the ids before it in the newest order line (by
    /// `Deriver.opOrder`) of a manuscript op that names it, nearest first;
    /// absent from the answer when no order line names it. Read newest
    /// first and stopped once every id is placed, so a long log pays for its
    /// tail only.
    public static func recordedPredecessors(of ids: Set<String>, in ops: [Op]) -> [String: [String]] {
        guard !ids.isEmpty else { return [:] }
        var out: [String: [String]] = [:]
        for op in ops.sorted(by: Deriver.opOrder).reversed() where Deriver.appliesToManuscript(op.kind) {
            guard let order = op.sequence else { continue }
            for (index, id) in order.enumerated() where ids.contains(id) && out[id] == nil {
                out[id] = Array(order[..<index].reversed())
            }
            if out.count == ids.count { break }
        }
        return out
    }

    /// **Returned paragraphs someone deleted having seen their words**
    /// (step 2 of #162), or a join holds (their words are in its survivor):
    /// not lost words, so not orphans. Judged over BOTH op
    /// sets: a removal covers a paragraph only when its witness saw the
    /// paragraph's newest words, so words in the returned file the deleter
    /// never saw uncover it (RULING-68). With the file moved they bring it
    /// back; left where it is, they live in no readable log and are reported.
    ///
    /// Nothing else is excused. A paragraph whose creation the draft lacks
    /// may have departed by trust (RULING-67) or may be in a file that is
    /// still set aside; the report cannot read the trust table to tell, and
    /// over-reporting words is the safe side (fix round 1, I2).
    private static func removedOverBoth(_ current: [Op], _ returned: [Op], _ both: [Op]?) -> Set<String> {
        Set(Deriver.absences(ops: both ?? union(current, returned))
            .filter { $0.absence == .removed || $0.absence == .joined }.map(\.id))
    }

    /// Local opId-keyed union of the two op sets, deduped first-occurrence-
    /// wins over the SAME total order `(opId, canonicalContent)` that
    /// `Deriver.opOrder` already sorts by (and that `OpLogStore.mergeSortedDedup`
    /// documents as its own dedup order — see that function's doc comment).
    /// Reimplemented locally rather than widening `mergeSortedDedup` to
    /// `public`: this pure report computation has no business depending on
    /// the op-log store's storage-facing API, and `Deriver.opOrder` (already
    /// internal-and-shared within this module) is the one piece of that
    /// ordering worth reusing rather than re-deriving.
    private static func union(_ a: [Op], _ b: [Op]) -> [Op] {
        var seen = Set<String>()
        var result: [Op] = []
        for op in (a + b).sorted(by: Deriver.opOrder) {
            if seen.insert(op.opId).inserted {
                result.append(op)
            }
        }
        return result
    }
}
