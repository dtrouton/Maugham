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
    /// (Taking out what the target lacks is the caller's: a checkpoint revert
    /// leaves paragraphs made since alone; a rewind removes them.)
    public static func buildRestoreOp(
        current: Deriver.DerivedState,
        target: Deriver.DerivedState,
        scope: Scope,
        docId: String,
        device: String,
        session: String,
        sourceCheckpoint: String,
        synthesisSource: SynthesisSource? = nil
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
            changes.append(.init(paragraphId: pid, prior: curr, next: next))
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

    /// **The lines that answer the notes a checkpoint revert moves the text
    /// under** (#128 item 2, RULING-28; RULING-57, RULING-26): per note in
    /// `changes` (`RewindImpact.strandedAccepts(_:revertedBy:)` and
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
