import Foundation
import MaughamCore

/// Returned by `Document.restoreToOp(opId:)`. Carries the full effect of
/// the restore so the modal can both render a confirmation toast
/// (*"Restored. 3 annotations auto-archived."*) and assert the effect in
/// tests without rummaging through the op log post-hoc.
public struct RewindRestoreResult: Equatable, Sendable {
    /// How the requested target op resolved against the log (RULING-27):
    /// `.exact` when it was present; `.nearest` when it had vanished and the
    /// restore landed on the closest surviving moment at-or-before it instead.
    /// A missing moment is never quietly replaced by the present — this field
    /// is the channel the notice (and its Revert) renders from, and it is what
    /// makes a vanished-target result distinguishable from an honest no-op
    /// (the old `==` collapse was M4-RW-008).
    public enum TargetResolution: Equatable, Sendable {
        case exact
        case nearest(requested: String, restoredTo: String)
    }
    /// The appended `.checkpointRestore` op recording the rewind, or
    /// `nil` when the rewind was a no-op (target state equals current —
    /// e.g. rewinding to the latest op in the log). A nil here means
    /// nothing was appended to the op log; spec §7.5 specified
    /// non-optional but the no-op case made that unsound (a sentinel
    /// `Op(opId: "")` would silently propagate through any caller that
    /// inspected `restoreOp.opId`).
    public let restoreOp: Op?
    /// Op ids of the `.claudeArchive` ops — both emitted by the sweep for
    /// annotations whose paragraph_id no longer exists post-restore, and appended
    /// by the stranded-accept resolution pass for accepted suggestions whose change was reverted.
    public let archivedAnnotationOpIds: [String]
    /// Paragraph ids that existed in the pre-restore sequence but not
    /// the post-restore sequence. Drives the impact summary.
    public let removedParagraphIds: [String]
    /// Paragraph count before the restore. For the impact summary.
    public let priorSequenceCount: Int
    /// Paragraph count after the restore.
    public let newSequenceCount: Int
    /// Creation-op ids of accepted suggestions whose `claudeAccept` lay past
    /// the rewind target: the restore reverted their applied text, so the
    /// restore also appended a changes-free `claudeAcceptRevert` per id to
    /// return them to `.open` (a stranded "accepted" row whose change no
    /// longer exists would otherwise hide in the resolved filter).
    public let reopenedAnnotationOpIds: [String]
    /// True when the rewound range (target op → restore op) contained
    /// task-lifecycle ops, i.e. a `.rewind`-stamped restore opened a
    /// `TaskDeriver` rewind window that excludes them. The undo of such a
    /// restore must close that window again (append a `.rewind`-flavored task
    /// marker keyed on THIS restore's op id) or the pane's task state stays
    /// rewound after ⌘Z brings text + annotations back.
    public let rewoundTaskOps: Bool
    /// Creation ids of annotations the return journey reopened (RULING-25):
    /// each had been archived by an earlier rewind's sweep (a rewind-stamped
    /// `.claudeArchive`, latest in its lifecycle, from an open status) and its
    /// anchor paragraph is present in this restore's target state, so the
    /// restore appended a `.rewind`-stamped `.annotationReopen`. The writer's
    /// own archives never appear here. Empty on `.undoRewind` restores — the
    /// undo choreography owns its own lifecycle compensations.
    public let travelReopenedAnnotationIds: [String]
    /// Creation ids of accepted suggestions the return journey restored to
    /// `.accepted` (RULING-26): each had been archived by the stranded-accept
    /// resolution when its paragraph was rewound away, and this restore's
    /// target lies at-or-after the accept, so a status-only `.claudeAccept`
    /// (`.rewind`-stamped) returns the status the annotation had at the
    /// travelled-to moment. A target before the accept lands in
    /// `travelReopenedAnnotationIds` instead — the change was unapplied then.
    public let travelReacceptedAnnotationIds: [String]
    /// Creation ids of suggestions this restore returned to `.accepted`
    /// because it puts their accepted text back (`RewindImpact
    /// .travelStatusChanges`' returning class): open now, accepted at the
    /// target, the change since taken out by the writer's Revert (RULING-57)
    /// or by Maugham's own travel (RULING-26). A status-only `.rewind`
    /// `.claudeAccept` each; the toast counts them with
    /// `travelReacceptedAnnotationIds`, and the undo reopens them. A deleted
    /// note gets its op but is not listed.
    public let returnedAcceptAnnotationIds: [String]
    /// Creation ids of ACCEPTED suggestions step 8 archived because the
    /// rewind removed their paragraph (the stranded-accept archive; each
    /// one's archive op is also in `archivedAnnotationOpIds`). The rewind's
    /// ⌘Z returns these to `.accepted`, not to open: its compensating
    /// restore puts the paragraph back with the suggestion in it. A deleted
    /// note gets its op but is not listed.
    public let strandedArchivedAnnotationIds: [String]
    /// See `TargetResolution`.
    public let targetResolution: TargetResolution
    /// A checkpoint revert's counts (`Restore.RevertCounts`), from the two
    /// states it applied — what the window's result line says. Nil for a
    /// rewind and its undo.
    public let revertCounts: Restore.RevertCounts?
    /// A checkpoint revert's status lines that would not write: stranded
    /// accepts still marked accepted, and returning ones still open
    /// (RULING-52: named in the sheet, never only logged). Always 0 for a
    /// rewind, whose failed line throws.
    public let notReopenedCount: Int
    public let notReacceptedCount: Int
    /// The page as the restore's own line left it, before its notes were
    /// answered: they wait for a merge again, which may land on it (#177 U1).
    /// What the undo expects to find. Empty for a no-op.
    internal var paragraphsAfter: [String: String] = [:]
    internal var sequenceAfter: [String] = []

    public init(
        restoreOp: Op?,
        archivedAnnotationOpIds: [String],
        removedParagraphIds: [String],
        priorSequenceCount: Int,
        newSequenceCount: Int,
        reopenedAnnotationOpIds: [String],
        rewoundTaskOps: Bool = false,
        travelReopenedAnnotationIds: [String] = [],
        travelReacceptedAnnotationIds: [String] = [],
        returnedAcceptAnnotationIds: [String] = [],
        strandedArchivedAnnotationIds: [String] = [],
        targetResolution: TargetResolution = .exact,
        revertCounts: Restore.RevertCounts? = nil,
        notReopenedCount: Int = 0,
        notReacceptedCount: Int = 0
    ) {
        self.restoreOp = restoreOp
        self.archivedAnnotationOpIds = archivedAnnotationOpIds
        self.removedParagraphIds = removedParagraphIds
        self.priorSequenceCount = priorSequenceCount
        self.newSequenceCount = newSequenceCount
        self.reopenedAnnotationOpIds = reopenedAnnotationOpIds
        self.rewoundTaskOps = rewoundTaskOps
        self.travelReopenedAnnotationIds = travelReopenedAnnotationIds
        self.travelReacceptedAnnotationIds = travelReacceptedAnnotationIds
        self.returnedAcceptAnnotationIds = returnedAcceptAnnotationIds
        self.strandedArchivedAnnotationIds = strandedArchivedAnnotationIds
        self.targetResolution = targetResolution
        self.revertCounts = revertCounts
        self.notReopenedCount = notReopenedCount
        self.notReacceptedCount = notReacceptedCount
    }
}
