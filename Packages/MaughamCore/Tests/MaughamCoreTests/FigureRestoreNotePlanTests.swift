import XCTest
@testable import MaughamCore

/// **The figure restore's note walk, in Core** (hardening 11-11 Tasks 1–2,
/// RULING-28, RULING-57, ruling R-A): `FigureRestoreNotePlan.plan` answers
/// the figure suggestions whose status a restore to a checkpoint would
/// contradict — a stranded accept's cell change becomes its
/// `claudeAcceptRevert`, a returning note's (reverted since the checkpoint,
/// its accepted value written back) becomes its `claudeAccept`, a cell gone
/// then is archived (or, where the hand may not dispose, reverted status
/// only), and a cell the restore does not write keeps its note's status. The
/// manuscript's twin is `RewindImpact.travelStatusChanges`, pinned by
/// `RewindReturningAcceptTests` and `PartialRestoreStrandedAcceptTests`.
final class FigureRestoreNotePlanTests: XCTestCase {

    private let figureId = "fig-k3m9q2zt"
    private let r1 = RowID("r1aaaaaa"), r2 = RowID("r2aaaaaa")
    private let c1 = ColumnID("c1aaaaaa")
    private let claude = AnnotationAuthor(sourceKind: .claude, displayName: "Claude")

    /// A figure's stream with sortable op ids, each op folded as a host
    /// folds it (`FigureOpPayload.folds`).
    private struct History {
        let figureId: String
        var ops: [Op] = []
        var state = FigureState()
        var pointer: String { ops.last?.opId ?? "" }
        var stamp: FigureAnnotationOps.Stamp {
            .init(figureId: figureId, device: "macA", session: "s",
                  at: Date(timeIntervalSince1970: TimeInterval(ops.count)))
        }

        /// Appends `op` under the next sortable id; answers that id.
        @discardableResult
        mutating func append(_ op: Op) -> String {
            let id = String(format: "01H%06d", ops.count + 1)
            let op = op.withReplacedOpId(id)
            ops.append(op)
            if FigureOpPayload.folds(op) { FigureDeriver.fold(op, into: &state) }
            return id
        }
        mutating func emit(_ kind: OpKind, _ payload: FigureOpPayload) {
            append(Op(opId: "", docId: figureId, at: Date(timeIntervalSince1970: TimeInterval(ops.count)),
                      device: "macA", session: "s", kind: kind, changes: [], figure: payload))
        }
        mutating func set(_ key: CellKey, _ cell: Cell?) {
            emit(.figureCellSet, FigureOpPayload(cell: key, next: cell, prior: state.table[key]))
        }
    }

    private func text(_ s: String) -> Cell { Cell(content: .value(.text(s))) }
    private func number(_ x: Double) -> Cell { Cell(content: .value(.number(x))) }

    /// A one-row, one-column table whose cell says "old".
    private func table() -> (History, CellKey) {
        var h = History(figureId: figureId)
        h.emit(.figureCreate, FigureOpPayload(kind: .table))
        h.emit(.figureStructure, FigureOpPayload(structure: .insertRow(r1, after: nil)))
        h.emit(.figureStructure, FigureOpPayload(structure: .insertColumn(c1, after: nil)))
        let key = CellKey(row: r1, column: c1)
        h.set(key, text("old"))
        return (h, key)
    }

    /// A suggestion on `key`; answers its note id.
    private func suggest(_ cell: Cell, at key: CellKey, in h: inout History) throws -> String {
        h.append(try FigureAnnotationOps.creation(
            kind: .suggestedChange, anchor: FigureCellAnchor(row: key.row, column: key.column),
            body: "Change it", suggestedCell: cell, prior: h.state.table[key], author: claude, stamp: h.stamp))
    }

    /// The accept that writes the suggestion's cell, as `acceptSuggestion` builds it.
    private func accept(_ id: String, _ cell: Cell, at key: CellKey, in h: inout History) {
        h.append(FigureAnnotationOps.accept(
            annotationId: id, cell: key, next: cell, prior: h.state.table[key], stamp: h.stamp))
    }

    /// The writer's Revert of an accept: the cell put back to `cell`, the note reopened.
    private func revert(_ id: String, to cell: Cell?, at key: CellKey, in h: inout History) {
        h.append(Op(opId: "", docId: figureId, at: h.stamp.at, device: "macA", session: "s",
                    kind: .claudeAcceptRevert, changes: [],
                    provenance: FigureAnnotationOps.lifecycleProvenance(annotationId: id, stamp: h.stamp),
                    figure: FigureOpPayload(cell: key, next: cell, prior: h.state.table[key])))
    }

    /// Deletes row `r1`, keeping its cells in the slice a revive puts back.
    private func deleteRow(_ row: RowID, in h: inout History) {
        h.emit(.figureStructure, FigureOpPayload(structure: .deleteRow(row), removed: h.state.removedSlice(row: row)))
    }

    /// The restore's table changes back to `pointer`, as `restoreToCheckpoint`
    /// works them out, and the plan over them.
    private func plan(
        _ h: History, to pointer: String, checkpoint: String = FigureRestoreNotePlanTests.checkpoint,
        amendments: AnnotationAmendments = .honourEverything, mayDispose: Bool = true
    ) -> (changes: [FigureReturnDiff.Change], plan: FigureRestoreNotePlan) {
        let target = FigureRestoreDiff.target(of: h.ops, through: pointer)
        let changes = FigureRestoreDiff.changes(from: h.state, to: target, parks: [:])
            .filter { $0.kind != .figureImageSet }
        let plan = FigureRestoreNotePlan.plan(
            changes: changes, ops: h.ops, amendments: amendments, current: h.state,
            target: target, above: pointer, checkpointId: checkpoint, mayDispose: mayDispose)
        return (changes, plan)
    }

    private static let checkpoint = "cp-1"

    /// Lands a plan the way `FigureCheckpointRestore.run` does: its changes
    /// first, then — up to `lines` of them — its status lines, every op
    /// stamped with the checkpoint (a note's with its note too).
    private func land(
        _ plan: FigureRestoreNotePlan, lines: Int = .max,
        checkpoint: String = FigureRestoreNotePlanTests.checkpoint, in h: inout History
    ) {
        for change in plan.changes {
            let provenance = change.sourceAnnotationId.map {
                FigureAnnotationOps.lifecycleProvenance(annotationId: $0, sourceCheckpoint: checkpoint, stamp: h.stamp)
            } ?? Op.Provenance(sourceCheckpoint: checkpoint)
            h.append(Op(opId: "", docId: figureId, at: h.stamp.at, device: "macA", session: "s",
                        kind: change.kind, changes: [], provenance: provenance, figure: change.payload))
        }
        for line in plan.statusLines.prefix(lines) {
            h.append(Op(opId: "", docId: figureId, at: h.stamp.at, device: "macA", session: "s",
                        kind: line.kind, changes: [],
                        provenance: FigureAnnotationOps.lifecycleProvenance(
                            annotationId: line.annotationId, sourceCheckpoint: checkpoint, stamp: h.stamp)))
        }
    }

    // MARK: - The walk

    /// **The restore writes the accepted cell back**: that cell's change
    /// becomes the note's `claudeAcceptRevert`, payload unchanged, carrying
    /// the note's id; no status-only line.
    func test_aStrandedAcceptWhoseCellTheRestoreWritesBecomesItsRevert() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        let pointer = h.pointer
        accept(id, number(42), at: key, in: &h)

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.kind), [.figureCellSet], "premise: the restore writes the cell back")
        XCTAssertEqual(plan.changes, [FigureReturnDiff.Change(
            kind: .claudeAcceptRevert, payload: changes[0].payload, sourceAnnotationId: id)])
        XCTAssertEqual(plan.changes.first?.payload.next, text("old"))
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reopened: [id]))
    }

    /// **The cell already stands as it did then** (re-pinned by ruling R-A,
    /// hardening 11-11 Task 2): the restore writes no change to it, so the
    /// note keeps its status — no status-only revert, nothing planned. Was:
    /// reopened by a status-only revert.
    func test_aStrandedAcceptWhoseCellTheRestoreDoesNotWriteKeepsItsStatus() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        let pointer = h.pointer
        accept(id, number(42), at: key, in: &h)
        h.set(key, text("old"))

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes, [], "premise: the cell already stands as it did then")
        XCTAssertEqual(plan.changes, [])
        XCTAssertEqual(plan.statusLines, [], "R-A: a cell the restore does not write keeps its note")
        XCTAssertEqual(plan.notes, FigureRestoreNotes())
    }

    /// **A returning accept** (RULING-57's figure twin,
    /// `RewindReturningAcceptTests`): accepted at the pointer, reverted since,
    /// open now — the restore writes its accepted value back, so that cell's
    /// change becomes the note's `claudeAccept`, payload unchanged.
    func test_aRevertedAcceptReturnsWhenTheRestoreWritesItsValueBack() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        accept(id, number(42), at: key, in: &h)
        let pointer = h.pointer
        revert(id, to: text("old"), at: key, in: &h)

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.payload.next), [number(42)], "premise: the restore writes the value back")
        XCTAssertEqual(plan.changes, [FigureReturnDiff.Change(
            kind: .claudeAccept, payload: changes[0].payload, sourceAnnotationId: id)])
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reaccepted: [id]))
    }

    /// **A returning accept answers a note** (Review Focus 4): the restore
    /// asks `.acceptOrReject` of `answersANote`, so a hand that may not
    /// answer notes is refused before any op though no status line is
    /// planned; a plan that answers none does not ask.
    func test_aReturningAcceptAnswersANote_soTheRestoreAsksAcceptOrReject() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        accept(id, number(42), at: key, in: &h)
        let pointer = h.pointer
        revert(id, to: text("old"), at: key, in: &h)

        let (_, returning) = plan(h, to: pointer)
        XCTAssertEqual(returning.statusLines, [], "premise: no status line")
        XCTAssertEqual(returning.changes.map(\.kind), [.claudeAccept], "premise: the change carries the note")
        XCTAssertTrue(returning.answersANote)

        let afterTheRevert = h.pointer
        h.set(key, text("hand"))
        let (changes, plain) = plan(h, to: afterTheRevert)
        XCTAssertEqual(plain.changes, changes, "premise: a plain cell set, no note carried")
        XCTAssertFalse(plain.answersANote)
    }

    /// **Accepted at the pointer and now is never stranded** (the manuscript's
    /// `acceptedAtTarget`, M4-RW-042): accept, checkpoint, Revert, accept
    /// again, a hand edit — the restore writes the accepted value back as a
    /// plain cell set and plans nothing for the note.
    func test_acceptedAtThePointerAndNow_isNotStranded() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        accept(id, number(42), at: key, in: &h)
        let pointer = h.pointer
        revert(id, to: text("old"), at: key, in: &h)
        accept(id, number(42), at: key, in: &h)
        h.set(key, text("hand"))

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.kind), [.figureCellSet], "premise: the restore writes the cell back")
        XCTAssertEqual(plan.changes, changes, "a plain cell set")
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes())
    }

    /// **Two stranded notes on one written cell** (coordinator's ruling,
    /// Review Focus 3): the change carries the note whose cell-carrying
    /// accept is newest; the other — its cell WAS written — is reverted
    /// status only.
    func test_twoStrandedNotesOnOneCell_theNewestAcceptCarriesTheChange() throws {
        var (h, key) = table()
        let first = try suggest(number(42), at: key, in: &h)
        let second = try suggest(number(7), at: key, in: &h)
        let pointer = h.pointer
        accept(first, number(42), at: key, in: &h)
        accept(second, number(7), at: key, in: &h)
        XCTAssertLessThan(first, second, "premise: the id order is not the accept order's answer")

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(plan.changes, [FigureReturnDiff.Change(
            kind: .claudeAcceptRevert, payload: changes[0].payload, sourceAnnotationId: second)])
        XCTAssertEqual(plan.statusLines, [.init(kind: .claudeAcceptRevert, annotationId: first)])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reopened: [second, first]))
    }

    /// **A returning note takes its cell's change before a stranded one**:
    /// the value written is the one it accepted; the stranded note on that
    /// written cell is reverted status only.
    func test_aReturningNoteTakesTheChangeBeforeAStrandedOne() throws {
        var (h, key) = table()
        let returning = try suggest(number(42), at: key, in: &h)
        accept(returning, number(42), at: key, in: &h)
        let pointer = h.pointer
        revert(returning, to: text("old"), at: key, in: &h)
        let stranded = try suggest(number(7), at: key, in: &h)
        accept(stranded, number(7), at: key, in: &h)

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.payload.next), [number(42)], "premise: the restore writes 42 back")
        XCTAssertEqual(plan.changes, [FigureReturnDiff.Change(
            kind: .claudeAccept, payload: changes[0].payload, sourceAnnotationId: returning)])
        XCTAssertEqual(plan.statusLines, [.init(kind: .claudeAcceptRevert, annotationId: stranded)])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reopened: [stranded], reaccepted: [returning]))
    }

    /// **A returning note whose cell the restore writes to another value
    /// stays open**: the accept the pointer held wrote 42, a hand edit before
    /// the pointer made it 43, so the value written back is not its own.
    func test_aReturningNoteWhoseCellIsWrittenToAnotherValueStaysOpen() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        accept(id, number(42), at: key, in: &h)
        h.set(key, number(43))
        let pointer = h.pointer
        revert(id, to: text("old"), at: key, in: &h)

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.payload.next), [number(43)], "premise: the restore writes 43")
        XCTAssertEqual(plan.changes, changes, "a plain cell set")
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes())
    }

    /// **The cell's row is gone then**: the note is archived — or, where
    /// this hand may not dispose of a note, reopened status only.
    func test_aStrandedAcceptWhoseRowIsGoneIsArchived_orRevertedWhereItMayNotDispose() throws {
        var (h, _) = table()
        let pointer = h.pointer
        h.emit(.figureStructure, FigureOpPayload(structure: .insertRow(r2, after: r1)))
        let added = CellKey(row: r2, column: c1)
        let id = try suggest(number(7), at: added, in: &h)
        accept(id, number(7), at: added, in: &h)

        let (changes, disposing) = plan(h, to: pointer)
        XCTAssertFalse(changes.contains { $0.payload.cell == added }, "premise: the restore writes no cell there")
        XCTAssertEqual(disposing.changes, changes, "no change answers the note")
        XCTAssertEqual(disposing.statusLines, [.init(kind: .claudeArchive, annotationId: id)])
        XCTAssertEqual(disposing.notes, FigureRestoreNotes(archived: [id]))

        let (_, notDisposing) = plan(h, to: pointer, mayDispose: false)
        XCTAssertEqual(notDisposing.changes, changes)
        XCTAssertEqual(notDisposing.statusLines, [.init(kind: .claudeAcceptRevert, annotationId: id)])
        XCTAssertEqual(notDisposing.notes, FigureRestoreNotes(reopened: [id]))
    }

    /// **An accept the fold dropped is no line to the restore** (#157 G6,
    /// D8): another device deleted the row before the author's accept
    /// folded, so the accept wrote nothing and the note is open, as the
    /// inspector shows it. The restore revives the row; it neither reopens
    /// the note (it was never accepted) nor reports it.
    func test_anAcceptTheFoldDroppedIsNotStranded() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        let pointer = h.pointer
        deleteRow(r1, in: &h)
        accept(id, number(42), at: key, in: &h)
        XCTAssertTrue(h.state.didNotApply(h.pointer), "premise: the fold dropped the accept")

        let (changes, plan) = plan(h, to: pointer)
        XCTAssertEqual(changes.map(\.kind), [.figureStructure], "premise: the restore revives the row")
        XCTAssertEqual(plan.changes, changes)
        XCTAssertEqual(plan.statusLines, [], "the note was never accepted: nothing to reopen")
        XCTAssertEqual(plan.notes, FigureRestoreNotes())
    }

    /// **A reopen the fold does not honour does not hide the accept** (final
    /// review M3): newest on the note, it never happened as far as the
    /// note's status goes, so the accept is still stranded.
    func test_anUnhonouredReopenDoesNotHideTheAccept() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        let pointer = h.pointer
        accept(id, number(42), at: key, in: &h)
        h.append(FigureAnnotationOps.reopen(annotationId: id, stamp: h.stamp))
        let dishonouring = AnnotationAmendments(honours: { _, _ in true }, disposing: { _ in false })

        let (changes, plan) = plan(h, to: pointer, amendments: dishonouring)

        XCTAssertEqual(h.ops.last?.kind, .annotationReopen, "premise: the reopen is the newest line")
        XCTAssertEqual(plan.changes, [FigureReturnDiff.Change(
            kind: .claudeAcceptRevert, payload: changes[0].payload, sourceAnnotationId: id)])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reopened: [id]))
    }

    /// **A status-only re-accept is judged against the newest accept that
    /// carries a cell** (N1): accept, stet, its ⌘Z's re-accept (no cell) —
    /// the cell-carrying accept is after the pointer, so it is stranded.
    func test_aStatusOnlyReAcceptIsJudgedAgainstTheNewestCellCarryingAccept() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        let pointer = h.pointer
        accept(id, number(42), at: key, in: &h)
        h.append(FigureAnnotationOps.stet(annotationId: id, stamp: h.stamp))
        h.append(FigureAnnotationOps.statusOnlyAccept(annotationId: id, stamp: h.stamp))

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertNil(h.ops.last?.figure, "premise: the latest accept carries no cell")
        XCTAssertEqual(plan.changes, [FigureReturnDiff.Change(
            kind: .claudeAcceptRevert, payload: changes[0].payload, sourceAnnotationId: id)])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reopened: [id]))
    }

    /// **An accept at or before the pointer is not stranded**: the restore
    /// keeps it, and plans nothing for its note.
    func test_anAcceptBeforeThePointerIsNotStranded() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        accept(id, number(42), at: key, in: &h)
        let pointer = h.pointer
        h.set(key, text("later"))

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.kind), [.figureCellSet], "premise: the restore writes the cell back")
        XCTAssertEqual(plan.changes, changes, "the cell change stays a plain cell set")
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes())
    }

    // MARK: - Revived cells and a note's own value (fix round 1)

    /// **A revived row's cells are written** (Important 1): accepted after
    /// the pointer, its row deleted since — the restore revives the row with
    /// the old value inside the revive (no cell set to carry the note), so
    /// the note is reverted status only, never left accepted over "old".
    func test_aStrandedNoteOnARevivedRowIsRevertedStatusOnly() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        let pointer = h.pointer
        accept(id, number(42), at: key, in: &h)
        deleteRow(r1, in: &h)

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.kind), [.figureStructure], "premise: a revive, no cell set")
        XCTAssertEqual(changes.first?.payload.structure, .reviveRow(r1))
        XCTAssertEqual(plan.changes, changes)
        XCTAssertEqual(plan.statusLines, [.init(kind: .claudeAcceptRevert, annotationId: id)])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reopened: [id]))
    }

    /// **A returning note on a revived row is accepted status only**
    /// (Important 1): accepted at the pointer, reverted since, its row then
    /// deleted — the revive puts 42 back, so the note returns to accepted by
    /// a status-only `claudeAccept`.
    func test_aReturningNoteOnARevivedRowIsAcceptedStatusOnly() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        accept(id, number(42), at: key, in: &h)
        let pointer = h.pointer
        revert(id, to: text("old"), at: key, in: &h)
        deleteRow(r1, in: &h)

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.kind), [.figureStructure], "premise: a revive, no cell set")
        XCTAssertEqual(plan.changes, changes)
        XCTAssertEqual(plan.statusLines, [.init(kind: .claudeAccept, annotationId: id)])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reaccepted: [id]))
        XCTAssertTrue(plan.answersANote)
    }

    /// **A note is never reopened over its own value** (Important 2, Goal 1):
    /// 42 typed by hand, checkpoint, the old→42 suggestion accepted, a hand
    /// edit — the restore writes 42, the note's own content, so the change
    /// stays a plain cell set and the note keeps its status.
    func test_aStrandedNoteWhoseCellIsWrittenToItsOwnValueKeepsItsStatus() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        h.set(key, number(42))
        let pointer = h.pointer
        accept(id, number(42), at: key, in: &h)
        h.set(key, text("hand"))

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.payload.next), [number(42)], "premise: the restore writes 42")
        XCTAssertEqual(plan.changes, changes, "a plain cell set")
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes())
    }

    /// **Two stranded notes, one written to its own value** (Important 2):
    /// 42 by hand at the pointer, A (→42) then B (→7) accepted after it —
    /// the change back to 42 carries B's revert; A, whose own content the
    /// cell holds again, keeps accepted with no line.
    func test_twoStrandedNotes_theOneWrittenToItsOwnValueKeepsItsStatus() throws {
        var (h, key) = table()
        let a = try suggest(number(42), at: key, in: &h)
        let b = try suggest(number(7), at: key, in: &h)
        h.set(key, number(42))
        let pointer = h.pointer
        accept(a, number(42), at: key, in: &h)
        accept(b, number(7), at: key, in: &h)

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.payload.next), [number(42)], "premise: the restore writes 42")
        XCTAssertEqual(plan.changes, [FigureReturnDiff.Change(
            kind: .claudeAcceptRevert, payload: changes[0].payload, sourceAnnotationId: b)])
        XCTAssertEqual(plan.statusLines, [], "A keeps accepted: the cell holds its own value")
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reopened: [b]))
    }

    /// **A revived cell holding the note's own value** (Important 1 × 2): 42
    /// by hand at the pointer, the suggestion accepted after it, the row
    /// deleted — the revive puts 42 back, so the note keeps accepted.
    func test_aStrandedNoteOnARevivedCellHoldingItsOwnValueKeepsItsStatus() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        h.set(key, number(42))
        let pointer = h.pointer
        accept(id, number(42), at: key, in: &h)
        deleteRow(r1, in: &h)

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.kind), [.figureStructure], "premise: a revive, no cell set")
        XCTAssertEqual(plan.changes, changes)
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes())
    }

    // MARK: - A suggestion accepted without writing its cell (hardening 11-11 Task 4, fix round 1)

    /// The writer types the suggested value by hand, then accepts: the
    /// accept writes no cell (ruling R-B), as `acceptSuggestion` builds it.
    private func acceptByHand(_ id: String, _ cell: Cell, at key: CellKey, in h: inout History) {
        h.set(key, cell)
        h.append(FigureAnnotationOps.statusOnlyAccept(annotationId: id, stamp: h.stamp))
    }

    /// **A guarded accept is stranded when the restore writes its cell away
    /// from the suggestion** (coordinator's ruling on Task 4, R-A): with no
    /// cell-carrying accept, the note is judged by its anchor cell and its
    /// suggested content — the restore writes "old" over 42, so that cell
    /// change becomes the note's `claudeAcceptRevert`.
    func test_aGuardedAcceptIsStranded_whenTheRestoreWritesItsCellAwayFromTheSuggestion() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        let pointer = h.pointer
        acceptByHand(id, number(42), at: key, in: &h)

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertNil(h.ops.last?.figure, "premise: the accept wrote no cell")
        XCTAssertEqual(changes.map(\.kind), [.figureCellSet], "premise: the restore writes the cell back")
        XCTAssertEqual(plan.changes, [FigureReturnDiff.Change(
            kind: .claudeAcceptRevert, payload: changes[0].payload, sourceAnnotationId: id)])
        XCTAssertEqual(plan.changes.first?.payload.next, text("old"))
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reopened: [id]))
    }

    /// **A guarded accept keeps its status where the restore leaves its cell,
    /// or writes it to the suggested content** (R-A; the own-value rule): the
    /// cell held 42 at the pointer — untouched by the restore, or written back
    /// to 42 over a later 7.
    func test_aGuardedAcceptKeepsItsStatus_whereTheRestoreLeavesOrWritesItsOwnValue() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        h.set(key, number(42))
        let pointer = h.pointer
        h.append(FigureAnnotationOps.statusOnlyAccept(annotationId: id, stamp: h.stamp))

        let (untouched, leaves) = plan(h, to: pointer)
        XCTAssertEqual(untouched, [], "premise: the restore writes nothing")
        XCTAssertEqual(leaves.changes, [])
        XCTAssertEqual(leaves.statusLines, [])
        XCTAssertEqual(leaves.notes, FigureRestoreNotes())

        h.set(key, number(7))
        let (written, ownValue) = plan(h, to: pointer)
        XCTAssertEqual(written.map(\.kind), [.figureCellSet], "premise: the restore writes 42 back")
        XCTAssertEqual(written.first?.payload.next?.content, number(42).content)
        XCTAssertEqual(ownValue.changes, written, "the cell change stays a plain cell set")
        XCTAssertEqual(ownValue.statusLines, [])
        XCTAssertEqual(ownValue.notes, FigureRestoreNotes())
    }

    /// **A guarded accept whose cell is gone then is archived** — or reopened
    /// status only where this hand may not dispose — like any other.
    func test_aGuardedAcceptWhoseRowIsGoneIsArchived_orRevertedWhereItMayNotDispose() throws {
        var (h, _) = table()
        let pointer = h.pointer
        h.emit(.figureStructure, FigureOpPayload(structure: .insertRow(r2, after: r1)))
        let added = CellKey(row: r2, column: c1)
        let id = try suggest(number(7), at: added, in: &h)
        acceptByHand(id, number(7), at: added, in: &h)

        let (changes, disposing) = plan(h, to: pointer)
        XCTAssertEqual(disposing.changes, changes)
        XCTAssertEqual(disposing.statusLines, [.init(kind: .claudeArchive, annotationId: id)])
        XCTAssertEqual(disposing.notes, FigureRestoreNotes(archived: [id]))

        let (_, notDisposing) = plan(h, to: pointer, mayDispose: false)
        XCTAssertEqual(notDisposing.statusLines, [.init(kind: .claudeAcceptRevert, annotationId: id)])
        XCTAssertEqual(notDisposing.notes, FigureRestoreNotes(reopened: [id]))
    }

    /// **A guarded accept on a revived row is reverted status only**: the
    /// revive puts "old" back inside its slice, away from the suggestion.
    func test_aGuardedAcceptOnARevivedRowIsRevertedStatusOnly() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        let pointer = h.pointer
        acceptByHand(id, number(42), at: key, in: &h)
        deleteRow(r1, in: &h)

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.first?.payload.structure, .reviveRow(r1), "premise: a revive")
        XCTAssertEqual(plan.changes, changes)
        XCTAssertEqual(plan.statusLines, [.init(kind: .claudeAcceptRevert, annotationId: id)])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reopened: [id]))
    }

    // MARK: - Final review F2: a guarded accept AT the checkpoint

    /// **A guarded accept that was accepted at the checkpoint is not reopened
    /// by a revert**: type 42, Accept (status only), edit to 7, checkpoint,
    /// edit to 9. The restore writes 9 → 7; the note was accepted over 7 at
    /// the checkpoint and is accepted now, so it is never stranded (spec §2),
    /// exactly as with a cell-writing accept
    /// (`test_acceptedAtThePointerAndNow_isNotStranded`).
    func test_aGuardedAcceptAcceptedAtThePointerIsNotStranded_whateverItsCellHeldThen() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        acceptByHand(id, number(42), at: key, in: &h)
        h.set(key, number(7))
        let pointer = h.pointer
        h.set(key, number(9))

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.kind), [.figureCellSet], "premise: the restore writes the cell")
        XCTAssertEqual(changes.first?.payload.next?.content, number(7).content, "premise: 9 → 7")
        XCTAssertEqual(plan.changes, changes, "the cell change stays a plain cell set")
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes())
        XCTAssertFalse(plan.answersANote)
    }

    /// **The mirror: a guarded accept taken back since the checkpoint
    /// returns accepted when the restore writes its value back**: type 42,
    /// Accept (status only), checkpoint, ⌘Z (a status-only revert), edit to
    /// 7. The restore writes 42 back; the note returns accepted by a
    /// status-only line, not left open over its own value, and the cell set
    /// stays plain (its accept never wrote a cell).
    func test_aGuardedAcceptRevertedSinceThePointerReturnsStatusOnly_whenItsValueIsWrittenBack() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        acceptByHand(id, number(42), at: key, in: &h)
        let pointer = h.pointer
        h.append(FigureAnnotationOps.statusOnlyRevert(annotationId: id, stamp: h.stamp))

        // Nothing written: a restore changes a note only where it rewrites
        // its cell (R-A), so the note stays open.
        let (none, untouched) = plan(h, to: pointer)
        XCTAssertEqual(none, [], "premise")
        XCTAssertEqual(untouched.statusLines, [])
        XCTAssertEqual(untouched.notes, FigureRestoreNotes())

        h.set(key, number(7))
        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.kind), [.figureCellSet], "premise: the restore writes the cell")
        XCTAssertEqual(changes.first?.payload.next?.content, number(42).content, "premise: 7 → 42")
        XCTAssertEqual(plan.changes, changes, "the cell change stays a plain cell set")
        XCTAssertEqual(plan.statusLines, [.init(kind: .claudeAccept, annotationId: id)])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reaccepted: [id]))
        XCTAssertTrue(plan.answersANote)
    }

    // MARK: - The shared rule's twin (#153 S2, D5)

    /// **The figure twin of `TravelNoteRuleTests.histories`**: every named
    /// history but `carryCutTravelReopen` (a figure stream never holds a
    /// `.rewind` reopen), played on one cell suggested from "old" to "new",
    /// gives the class its verdict names. A carrying accept writes the cell;
    /// a guarded one sets it by hand and accepts status only; the writer's
    /// Revert puts "old" back (with the cell where an accept wrote one, by
    /// hand after a status-only revert where none did). The manuscript twin
    /// is `RewindReturningAcceptTests`' guarded cases and controls.
    func test_theNamedHistoriesGiveTheirVerdictsOnAFigure() throws {
        for history in TravelNoteRuleTests.histories where !history.steps.contains(.travelReopen) {
            var (h, key) = table()
            let id = try suggest(text("new"), at: key, in: &h)
            var pointer = h.pointer
            var carried = false
            for step in history.steps {
                switch step {
                case .cut: pointer = h.pointer
                case .carry: accept(id, text("new"), at: key, in: &h); carried = true
                case .guarded: acceptByHand(id, text("new"), at: key, in: &h)
                case .revert:
                    if carried {
                        revert(id, to: text("old"), at: key, in: &h)
                    } else {
                        h.append(FigureAnnotationOps.statusOnlyRevert(annotationId: id, stamp: h.stamp))
                        h.set(key, text("old"))
                    }
                case .stet: h.append(FigureAnnotationOps.stet(annotationId: id, stamp: h.stamp))
                case .travelReopen: XCTFail("not a figure history")
                }
            }

            let (_, plan) = plan(h, to: pointer)

            switch history.expected {
            case .stranded, .strandedByAnchor:
                XCTAssertEqual(plan.notes, FigureRestoreNotes(reopened: [id]), history.name)
            case .returning, .returningByAnchor:
                XCTAssertEqual(plan.notes, FigureRestoreNotes(reaccepted: [id]), history.name)
            case .none:
                XCTAssertEqual(plan.notes, FigureRestoreNotes(), history.name)
            }
        }
    }

    /// **#171 F2, the figure walk of `carryRevertGuardedCutRevert`**: Accept
    /// writes 42 (carrying), Revert puts "old" back, the writer types 42 and
    /// accepts again (status only), checkpoint, ⌘Z (a status-only revert),
    /// edit to 7. The accept the checkpoint held is the guarded one, so the
    /// note returns by a status-only line and the cell set stays plain; it
    /// does not take the earlier carrying accept's cell write.
    func test_aGuardedAcceptAfterACarryingOneReturnsStatusOnly() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        accept(id, number(42), at: key, in: &h)
        revert(id, to: text("old"), at: key, in: &h)
        acceptByHand(id, number(42), at: key, in: &h)
        let pointer = h.pointer
        h.append(FigureAnnotationOps.statusOnlyRevert(annotationId: id, stamp: h.stamp))
        h.set(key, number(7))

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes.map(\.kind), [.figureCellSet], "premise: the restore writes the cell")
        XCTAssertEqual(changes.first?.payload.next?.content, number(42).content, "premise: 7 → 42")
        XCTAssertEqual(plan.changes, changes, "the cell set stays plain: the accept the pointer held wrote no cell")
        XCTAssertEqual(plan.statusLines, [.init(kind: .claudeAccept, annotationId: id)])
        XCTAssertEqual(plan.notes, FigureRestoreNotes(reaccepted: [id]))
    }

    // MARK: - A re-run finishes its notes (#153 S3, decision D6)

    /// A stranded pair on `key` (the newer accept carries the restore's cell
    /// change, the older gets a status-only revert) and a guarded note on a
    /// second row, accepted at the pointer, taken back since and its row
    /// deleted (the revive returns it, status only). Answers the ids and the
    /// pointer.
    private func strandedPairAndReturningGuarded(
        _ h: inout History, _ key: CellKey
    ) throws -> (older: String, newer: String, guarded: String, pointer: String) {
        h.emit(.figureStructure, FigureOpPayload(structure: .insertRow(r2, after: r1)))
        let second = CellKey(row: r2, column: c1)
        let guarded = try suggest(number(42), at: second, in: &h)
        acceptByHand(guarded, number(42), at: second, in: &h)
        let older = try suggest(number(42), at: key, in: &h)
        let newer = try suggest(number(7), at: key, in: &h)
        let pointer = h.pointer
        accept(older, number(42), at: key, in: &h)
        accept(newer, number(7), at: key, in: &h)
        h.append(FigureAnnotationOps.statusOnlyRevert(annotationId: guarded, stamp: h.stamp))
        deleteRow(r2, in: &h)
        return (older, newer, guarded, pointer)
    }

    /// **A run of this checkpoint that stopped after its last cell change
    /// left its notes; running it again finishes them** (D6): the cells
    /// already stand as the checkpoint held them, so the re-run writes no
    /// change, yet it counts the cells the earlier run wrote (its
    /// checkpoint-stamped cell change and revive) as written — the older
    /// stranded note is reverted and the guarded one returns accepted, each
    /// status only, as the whole run would have done.
    func test_aReRunCountsTheCellsAnEarlierRunOfTheSameCheckpointWrote() throws {
        var (h, key) = table()
        let (older, newer, guarded, pointer) = try strandedPairAndReturningGuarded(&h, key)
        let (_, whole) = plan(h, to: pointer)
        XCTAssertEqual(whole.statusLines, [.init(kind: .claudeAccept, annotationId: guarded),
                                           .init(kind: .claudeAcceptRevert, annotationId: older)], "premise")
        XCTAssertEqual(whole.notes, FigureRestoreNotes(reopened: [newer, older], reaccepted: [guarded]), "premise")
        land(whole, lines: 0, in: &h)

        let (changes, again) = plan(h, to: pointer)

        XCTAssertEqual(changes, [], "premise: the cells stand as the checkpoint held them")
        XCTAssertEqual(again.statusLines, whole.statusLines)
        XCTAssertEqual(again.notes, FigureRestoreNotes(reopened: [older], reaccepted: [guarded]))
        XCTAssertTrue(again.answersANote)

        // Finished: a third run finds nothing left.
        land(again, in: &h)
        let (_, third) = plan(h, to: pointer)
        XCTAssertEqual(third.statusLines, [])
        XCTAssertEqual(third.notes, FigureRestoreNotes())
    }

    /// **Another checkpoint's writes are not this run's** (D6): the same
    /// stopped run, re-planned for a different checkpoint over the same
    /// pointer, counts no cell as written, so the notes keep their status
    /// (R-A).
    func test_aWriteStampedWithAnotherCheckpointIsNotCounted() throws {
        var (h, key) = table()
        let (_, _, _, pointer) = try strandedPairAndReturningGuarded(&h, key)
        let (_, whole) = plan(h, to: pointer)
        land(whole, lines: 0, in: &h)

        let (_, other) = plan(h, to: pointer, checkpoint: "cp-2")

        XCTAssertEqual(other.statusLines, [])
        XCTAssertEqual(other.notes, FigureRestoreNotes())
    }

    /// **A cell typed back to the checkpoint's value by hand is not counted**
    /// (R-A, D6): it carries no stamp, so the note on it keeps its status.
    func test_aCellTypedBackByHandIsNotCounted() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        let pointer = h.pointer
        accept(id, number(42), at: key, in: &h)
        h.set(key, text("old"))

        let (changes, plan) = plan(h, to: pointer)

        XCTAssertEqual(changes, [], "premise: the cell already holds the checkpoint's value")
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes())
    }

    /// **A note whose cell an earlier run wrote to its OWN accepted content
    /// keeps its status** (Goal 1): 42 typed by hand, checkpoint, the old→42
    /// suggestion accepted, a hand edit to 7, a run that wrote 42 back and
    /// stopped — the re-run counts 42 as written and leaves the note
    /// accepted, no line.
    func test_aCellAnEarlierRunWroteToTheNotesOwnValueKeepsItsStatus() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        h.set(key, number(42))
        let pointer = h.pointer
        accept(id, number(42), at: key, in: &h)
        h.set(key, number(7))
        let (_, whole) = plan(h, to: pointer)
        land(whole, lines: 0, in: &h)

        XCTAssertEqual(FigureRestoreNotePlan.writtenByAnEarlierRun(
            of: Self.checkpoint, ops: h.ops, table: h.state.table, after: pointer),
            [key: number(42).content], "premise: the earlier run's write is counted")
        let (_, plan) = plan(h, to: pointer)
        XCTAssertEqual(plan.statusLines, [])
        XCTAssertEqual(plan.notes, FigureRestoreNotes())
    }

    /// **Only the cell's latest write counts, and only while the cell holds
    /// it** (D6): a stamped write the writer has since typed over is not
    /// counted, even once they type the same value back by hand; a stamped
    /// revive counts each live cell of its row at the value its slice put
    /// back, an empty one as empty.
    func test_theEarlierRunsWritesAreTheLatestWritesTheCellStillHolds() throws {
        var (h, key) = table()
        h.emit(.figureStructure, FigureOpPayload(structure: .insertRow(r2, after: r1)))
        let c2 = ColumnID("c2aaaaaa")
        h.emit(.figureStructure, FigureOpPayload(structure: .insertColumn(c2, after: c1)))
        let second = CellKey(row: r2, column: c1), empty = CellKey(row: r2, column: c2)
        h.set(second, number(5))
        let pointer = h.pointer
        h.set(key, number(1))
        deleteRow(r2, in: &h)
        let (_, whole) = plan(h, to: pointer)
        land(whole, in: &h)

        XCTAssertEqual(FigureRestoreNotePlan.writtenByAnEarlierRun(
            of: Self.checkpoint, ops: h.ops, table: h.state.table, after: pointer),
            [key: text("old").content, second: number(5).content, empty: nil])

        h.set(key, text("hand"))
        h.set(key, text("old"))
        XCTAssertEqual(FigureRestoreNotePlan.writtenByAnEarlierRun(
            of: Self.checkpoint, ops: h.ops, table: h.state.table, after: pointer),
            [second: number(5).content, empty: nil], "typed over, then typed back by hand")
        XCTAssertEqual(FigureRestoreNotePlan.writtenByAnEarlierRun(
            of: "cp-2", ops: h.ops, table: h.state.table, after: pointer), [:])
    }

    // MARK: - Fix round 1 (review I1, m1, m2)

    /// **The writer's later word wins** (review I1, RULING-20): a restore of
    /// the checkpoint ran to the end (the guarded note accepted again by its
    /// status line), then another hand reopened that note. Running the same
    /// checkpoint again finds the revive it stamped still the cell's latest
    /// write, but the note has a line after it, so the earlier run's write
    /// does not answer it: no line, and the note stays open.
    func test_aReRunAfterACompletedRunLeavesANoteReopenedSince() throws {
        var (h, key) = table()
        let (_, _, guarded, pointer) = try strandedPairAndReturningGuarded(&h, key)
        let (_, whole) = plan(h, to: pointer)
        land(whole, in: &h)
        h.append(FigureAnnotationOps.statusOnlyRevert(annotationId: guarded, stamp: h.stamp))
        XCTAssertNotNil(FigureRestoreNotePlan.writtenByAnEarlierRun(
            of: Self.checkpoint, ops: h.ops, table: h.state.table, after: pointer)[CellKey(row: r2, column: c1)],
            "premise: the stamped revive is still the cell's latest write")

        let (changes, again) = plan(h, to: pointer)

        XCTAssertEqual(changes, [], "premise: nothing to write")
        XCTAssertEqual(again.statusLines, [])
        XCTAssertEqual(again.notes, FigureRestoreNotes())
    }

    /// **A returning note whose accept carried its cell** (review m2): the
    /// suggestion accepted (writing 42) before the checkpoint, reverted
    /// since and its row deleted. A run that revived the row and stopped
    /// before its status line leaves the note open; the re-run reads the
    /// earlier run's revive and accepts it status only.
    func test_aReRunAcceptsACarryingReturningNoteOnARowAnEarlierRunRevived() throws {
        var (h, key) = table()
        let id = try suggest(number(42), at: key, in: &h)
        accept(id, number(42), at: key, in: &h)
        let pointer = h.pointer
        revert(id, to: text("old"), at: key, in: &h)
        deleteRow(r1, in: &h)
        let (_, whole) = plan(h, to: pointer)
        XCTAssertEqual(whole.statusLines, [.init(kind: .claudeAccept, annotationId: id)], "premise")
        land(whole, lines: 0, in: &h)

        let (changes, again) = plan(h, to: pointer)

        XCTAssertEqual(changes, [], "premise: the row stands as the checkpoint held it")
        XCTAssertEqual(again.statusLines, [.init(kind: .claudeAccept, annotationId: id)])
        XCTAssertEqual(again.notes, FigureRestoreNotes(reaccepted: [id]))
    }

    /// **A revive writes only the cells there when it landed** (review m1):
    /// a column inserted after the stamped revive is not its write, so that
    /// column's empty cell is not counted.
    func test_aColumnInsertedAfterAStampedReviveIsNotItsWrite() throws {
        var (h, _) = table()
        h.emit(.figureStructure, FigureOpPayload(structure: .insertRow(r2, after: r1)))
        let second = CellKey(row: r2, column: c1)
        h.set(second, number(5))
        let pointer = h.pointer
        deleteRow(r2, in: &h)
        let (_, whole) = plan(h, to: pointer)
        land(whole, in: &h)
        let c3 = ColumnID("c3aaaaaa")
        h.emit(.figureStructure, FigureOpPayload(structure: .insertColumn(c3, after: c1)))

        XCTAssertEqual(FigureRestoreNotePlan.writtenByAnEarlierRun(
            of: Self.checkpoint, ops: h.ops, table: h.state.table, after: pointer),
            [second: number(5).content])
    }
}
