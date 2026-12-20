import Foundation

/// **The one rule for a suggestion whose status a return to a moment
/// contradicts** (#153 S2, decision D5; RULING-26, RULING-28, RULING-57).
/// The manuscript's walk (`RewindImpact.travelStatusChanges`, the full rewind
/// and a checkpoint revert) and the figure's (`FigureRestoreNotePlan.plan`)
/// each ask it, so the two cannot drift; `TripwireGrepTests
/// .test_bothTravelWalksAskTheOneTravelRule` holds them to it.
///
/// Each caller supplies its own half:
/// - **the cut** — the manuscript's `RewindImpact.momentEnd`, the figure's
///   raw pointer;
/// - **what carries the change** — an accept with paragraph changes, or an
///   accept that wrote a cell;
/// - **the anchor judgement** — for the two `ByAnchor` verdicts, where no
///   carrying accept answers: the manuscript asks `SuggestionSplice.stands`
///   of the text, the figure its anchor cell and suggested content;
/// - **which notes it reports** — withdrawn notes are each caller's business.
///
/// Pure.
public enum TravelNoteRule {

    /// One note's lines: its latest honoured lifecycle line now and at the
    /// cut, and its newest change-carrying accept now and at the cut.
    public struct Lines: Equatable, Sendable {
        public var latest: Op
        public var latestAtCut: Op?
        public var carrying: Op?
        public var carryingAtCut: Op?
        public init(latest: Op, latestAtCut: Op? = nil, carrying: Op? = nil, carryingAtCut: Op? = nil) {
            self.latest = latest; self.latestAtCut = latestAtCut
            self.carrying = carrying; self.carryingAtCut = carryingAtCut
        }
    }

    public enum Verdict: Equatable, Sendable {
        /// Accepted now, not at the cut; its newest carrying accept is past
        /// the cut, so the return takes that change out.
        case stranded(by: Op)
        /// Accepted now, not at the cut, and no carrying accept past the cut
        /// (a guarded, status-only accept): the caller judges by the anchor.
        case strandedByAnchor
        /// Accepted at the cut, the change taken out since; the carrying
        /// accept the cut held (it IS the accept the cut held) is what the
        /// return writes back.
        case returning(by: Op)
        /// Accepted at the cut without a carrying accept being the one the cut
        /// held (a guarded accept, alone or after a carrying one the writer
        /// had Reverted), the change taken out since: the caller judges by the
        /// anchor. `accept` is the accept the cut held.
        case returningByAnchor(accept: Op)
    }

    /// Per note, in one pass over `ops` (ULID order: `atCut` is
    /// `opId <= cut`): the latest honoured lifecycle line
    /// (`AnnotationDeriver.isHonouredLifecycleOp`) now and at the cut, and
    /// the newest `claudeAccept` that `carries` the change, now and at the
    /// cut. Only notes `considering` keeps. An id tie on the latest line goes
    /// to the later line in `ops`.
    public static func lines(
        in ops: [Op], cut: String, amendments: AnnotationAmendments,
        carries: (Op) -> Bool, considering: (String) -> Bool
    ) -> [String: Lines] {
        var latest: [String: Op] = [:], latestAtCut: [String: Op] = [:]
        var carrying: [String: Op] = [:], carryingAtCut: [String: Op] = [:]
        for op in ops {
            guard let id = op.provenance?.sourceAnnotationId, considering(id) else { continue }
            let atCut = op.opId <= cut
            if op.kind == .claudeAccept, carries(op) {
                if carrying[id].map({ $0.opId < op.opId }) ?? true { carrying[id] = op }
                if atCut, carryingAtCut[id].map({ $0.opId < op.opId }) ?? true { carryingAtCut[id] = op }
            }
            if AnnotationDeriver.isHonouredLifecycleOp(op, amendments: amendments) {
                if latest[id].map({ $0.opId <= op.opId }) ?? true { latest[id] = op }
                if atCut, latestAtCut[id].map({ $0.opId <= op.opId }) ?? true { latestAtCut[id] = op }
            }
        }
        return latest.reduce(into: [:]) { out, entry in
            out[entry.key] = Lines(latest: entry.value, latestAtCut: latestAtCut[entry.key],
                                   carrying: carrying[entry.key], carryingAtCut: carryingAtCut[entry.key])
        }
    }

    /// **The accept the cut held**: the note's latest honoured line at the
    /// cut, where that is an accept, carrying or not; nil where the note was
    /// not accepted then. `verdict` reads "accepted at the cut" from it, and
    /// the manuscript's return journey (`Document.restoreToOp` step 9,
    /// RULING-26) asks it of a note Maugham archived during travel.
    public static func acceptHeldAtCut(_ lines: Lines) -> Op? {
        lines.latestAtCut.flatMap { $0.kind == .claudeAccept ? $0 : nil }
    }

    /// The rule. **Accepted at the cut** means the latest honoured line there
    /// is an accept, whether it carried the change or not (D5, the figure's
    /// F2 semantics).
    /// - **Stranded**: the latest line is an accept (any accept: a
    ///   status-only re-accept stands in for the carrying one it put back),
    ///   and the note was not accepted at the cut.
    /// - **Returning**: the latest line took the change out (a
    ///   `claudeAcceptRevert`, or a `.rewind`-stamped `annotationReopen`), it
    ///   is past the cut, and the note was accepted at the cut. A Stet,
    ///   reject or archive put after the cut is the writer's answer and
    ///   stands: nil.
    public static func verdict(_ lines: Lines, cut: String) -> Verdict? {
        let acceptedAtCut = acceptHeldAtCut(lines) != nil
        let now = lines.latest
        if now.kind == .claudeAccept, !acceptedAtCut {
            if let carrying = lines.carrying, carrying.opId > cut { return .stranded(by: carrying) }
            return .strandedByAnchor
        }
        let tookTheChangeOut = now.kind == .claudeAcceptRevert
            || (now.kind == .annotationReopen && now.provenance?.synthesisSource == .rewind)
        guard tookTheChangeOut, now.opId > cut, acceptedAtCut,
              let acceptAtCut = lines.latestAtCut else { return nil }
        // The carrying accept answers only where it IS the accept the cut held:
        // a later status-only accept (accept, Revert, typed, guarded accept)
        // is what the cut held, so the anchor and that accept's reply judge
        // (#171 F2).
        if let carrying = lines.carryingAtCut, carrying.opId == acceptAtCut.opId {
            return .returning(by: carrying)
        }
        return .returningByAnchor(accept: acceptAtCut)
    }
}
