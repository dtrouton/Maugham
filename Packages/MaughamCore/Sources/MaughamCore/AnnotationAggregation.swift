import Foundation

/// The pure ops→annotations derivation both surfaces read through (tripwire 19).
///
/// This pair lived only in the phone's `AnnotationLoading` until M3 P2 Task 6
/// gave the Mac a project-wide annotation walk that needs exactly the same
/// derivation. Rather than let the Mac grow a second copy — the shape that
/// shipped the phone-v0.1.1 doc-id bug — the pair moved here and the phone's
/// two functions became one-line delegates.
///
/// Nothing here touches the filesystem: callers bring the merged op stream
/// (the phone from `OpLogStore.load`, the Mac from `loadSyncMerged` or a live
/// `Document`'s mirror) and get the projection back.
public enum AnnotationAggregation {

    /// Every derived annotation for one document's merged op stream (all
    /// statuses), in `AnnotationDeriver`'s newest-first order. Withdrawn notes
    /// are absent from the projection by the deriver's own rule.
    ///
    /// Derives the paragraph text itself and, on a figure's stream, the
    /// figure's state its notes' cell anchors resolve against and its
    /// accepts are judged by (`figureState(in:)`). A caller that already has the derived paragraphs
    /// in hand should use the overload below rather than pay for a second
    /// walk of the stream.
    public static func allAnnotations(
        ops: [Op], amendments: AnnotationAmendments = .honourEverything
    ) -> [Annotation] {
        let state = Deriver.derive(ops: ops)
        return allAnnotations(
            ops: ops, paragraphs: state.paragraphs, homes: state.homes,
            amendments: amendments, figure: figureState(in: ops))
    }

    /// Same projection, over paragraphs the caller already derived.
    ///
    /// The Mac's project-wide walk needs each closed doc's `sequence` as well
    /// (to sort notes in document order), so it runs
    /// `Deriver.deriveWithSequenceFallback` once and hands the paragraphs in.
    /// The two derives differ only in how they recover a missing `sequence`;
    /// `paragraphs` is identical, so both spellings of `allAnnotations` agree.
    ///
    /// `figure` is the figure's folded state when `ops` is a figure's stream
    /// (report plan 9c-1; #157 G6): the caller derives it from the same ops
    /// with `figureState(in:)`. A figure note's anchor resolves against its
    /// table, and an accept its fold did not apply is not the note's
    /// lifecycle line (`FigureState.didNotApply`).
    ///
    /// `homes` is the same derive's `DerivedState.homes`, required so no
    /// caller forgets it (plan 5 Task 5): a note on a re-minted copy is read
    /// on the original the copy aliases onto, one on a joined paragraph on
    /// its survivor. A figure's stream has none (`.none`).
    public static func allAnnotations(
        ops: [Op], paragraphs: [String: String], homes: ParagraphHomes,
        amendments: AnnotationAmendments = .honourEverything,
        figure: FigureState? = nil
    ) -> [Annotation] {
        AnnotationDeriver.derive(
            ops: ops, paragraphs: paragraphs, amendments: amendments,
            figure: figure, homes: homes)
    }

    /// **The figure state a stream's figure ops fold to** (report plan 9c-1;
    /// #157 G6, G9), for resolving its notes' cell anchors and judging its
    /// accepts — nil when the stream holds no figure op (a manuscript's, a
    /// research note's). Folds what folds onto the table only
    /// (`FigureOpPayload.folds`: the figure kinds and an accept's cell), as
    /// `FigureDocument` does, so the stream's other annotation ops add no
    /// diagnostics. Its `unapplied` keeps the ops the fold dropped or still
    /// holds, which the walk reads.
    public static func figureState(in ops: [Op]) -> FigureState? {
        let figureOps = ops.filter(FigureOpPayload.folds)
        guard !figureOps.isEmpty else { return nil }
        return FigureDeriver.derive(figureOps)
    }

    /// Open annotations only — the triage subset. Kept as the thin filter over
    /// `allAnnotations` so the two never drift; `.stetted` resolves like an
    /// accept or a reject and is not open.
    public static func openAnnotations(
        ops: [Op], amendments: AnnotationAmendments = .honourEverything
    ) -> [Annotation] {
        allAnnotations(ops: ops, amendments: amendments)
            .filter { $0.status == .open }
    }
}
