import Foundation

/// **What a figure restore did to its notes** (RULING-28, RULING-57): the
/// accepted suggestions it reopened, those it put back to accepted (its cell
/// written back to the value they accepted), and those it archived, by note id.
public struct FigureRestoreNotes: Equatable, Sendable {
    public var reopened: [String] = []
    public var reaccepted: [String] = []
    public var archived: [String] = []
    public init(reopened: [String] = [], reaccepted: [String] = [], archived: [String] = []) {
        self.reopened = reopened; self.reaccepted = reaccepted; self.archived = archived
    }
    public var isEmpty: Bool { reopened.isEmpty && reaccepted.isEmpty && archived.isEmpty }
}

/// **The lifecycle kinds a note's disposition appends to a figure's stream.**
public enum FigureNoteLifecycle {
    public static let kinds: Set<OpKind> = [
        .claudeAccept, .claudeAcceptRevert, .claudeReject, .claudeArchive,
        .annotationStet, .annotationReopen,
    ]
}

/// **How a figure restore answers the suggestions whose status it would
/// contradict** (RULING-28, RULING-57; hardening 11-11 ruling R-A): a restore
/// changes a suggestion only where it rewrites that suggestion's cell, and a
/// figure-only arm archives one whose cell is gone then. Three classes, one
/// walk — the figure twin of the manuscript's
/// `RewindImpact.travelStatusChanges` (`strandedAccepts(_:revertedBy:)`,
/// `returningAccepts`). The rule is SHARED: both walks ask
/// `TravelNoteRule.verdict` (#153 S2, D5), and `TripwireGrepTests
/// .test_bothTravelWalksAskTheOneTravelRule` fails if either restates it.
/// Each keeps its own cut (here the raw pointer), its own carrying accept
/// (one that wrote a cell) and its own anchor judgement (below).
///
/// A cell the restore **writes** is one a `figureCellSet` sets, or one a
/// row or column revive puts back (the revive's cells ride in its `removed`
/// slice, with no cell set of their own) — written to the value the pointer
/// held there. Values are compared by content, never format. A cell an
/// **earlier run of the same checkpoint** wrote, and that still holds what
/// it wrote, counts as written too (`writtenByAnEarlierRun`, #153 S3, D6):
/// a run stopped after its cell changes and before its status lines finds
/// those cells already at the checkpoint's values, and a re-run still
/// answers their notes. A cell typed back by hand carries no stamp, so it
/// is not counted (R-A).
///
/// **Accepted at the pointer** means the note's latest honoured lifecycle
/// line at the pointer is an accept, whether or not that accept wrote a cell
/// (final review F2, refining the Task 4 ruling).
///
/// - **Stranded**: accepted now, not accepted at the pointer, its newest
///   cell-carrying accept past the pointer — or, with none past it (a
///   suggestion accepted without writing its cell, ruling R-B), judged by
///   its anchor cell and suggested content — and the restore writes its cell
///   to a value other than its own accepted content — that cell's change
///   becomes the note's `claudeAcceptRevert` (cell and note in one op). Two
///   such notes on one cell set: the change carries the one whose
///   cell-carrying accept is newest; the other is reverted status only (its
///   cell WAS written). A revived cell has no cell set to carry the note:
///   reverted status only.
/// - **Returning**: open now, its latest honoured line a `claudeAcceptRevert`
///   past the pointer, accepted at the pointer, and the restore writes its
///   cell back to the content it accepted — that cell's change becomes the
///   note's `claudeAccept`, or, on a revived cell, a status-only
///   `claudeAccept`. It takes the change before any stranded note on that
///   cell, since the value written is its own. With no cell-carrying accept
///   at the pointer (a guarded accept, R-B) it is judged by its anchor cell
///   and suggested content and returns status-only, the cell set left plain.
/// - **Gone**: stranded but for the cell, whose row or column does not exist
///   at the pointer — archived status only, or, where this hand may not
///   dispose of a note (`mayDispose: false`), reverted status only: open over
///   a deleted cell is honest, and the author can archive it.
///
/// Everything else is left alone — in particular a note accepted at the
/// pointer and now ("however many Reverts and re-accepts came since"), a
/// stranded note on a cell the restore does not write (R-A), and a stranded
/// note whose cell the restore writes to its OWN accepted content (Goal 1: a
/// note is never reopened over its own value; it stays accepted, no line).
///
/// Pure: `FigureDocument`'s checkpoint restore acts on it
/// (`FigureCheckpointRestore`).
public struct FigureRestoreNotePlan: Equatable, Sendable {

    /// A note's status-only line: written after the changes.
    public struct StatusLine: Equatable, Sendable {
        public var kind: OpKind
        public var annotationId: String
        public init(kind: OpKind, annotationId: String) {
            self.kind = kind; self.annotationId = annotationId
        }
    }

    /// The restore's table changes, with each cell change that answers a note
    /// rewritten to that note's lifecycle kind and carrying its id.
    public var changes: [FigureReturnDiff.Change]
    /// Status-only note lines, written after the changes.
    public var statusLines: [StatusLine]
    /// What acting on this plan will have done, by note id (RULING-28).
    public var notes: FigureRestoreNotes

    public init(changes: [FigureReturnDiff.Change], statusLines: [StatusLine], notes: FigureRestoreNotes) {
        self.changes = changes; self.statusLines = statusLines; self.notes = notes
    }

    /// **Does acting on this plan answer a note?** — a status line, or a cell
    /// change carrying a note (a stranded accept's revert or a returning
    /// one's accept). The restore asks `.acceptOrReject` of exactly this, and
    /// announces the figure's notes changed on it.
    public var answersANote: Bool {
        !statusLines.isEmpty || changes.contains { $0.sourceAnnotationId != nil }
    }

    /// The plan for a restore whose table `changes` take the figure — whose
    /// stream is `ops`, judged by `amendments`, and which stands now as
    /// `current` (its fold, `unapplied` included) — back to `target`, the
    /// figure at op `pointer`, restoring
    /// checkpoint `checkpointId` (whose earlier runs' writes count as
    /// written: `writtenByAnEarlierRun`).
    public static func plan(
        changes: [FigureReturnDiff.Change],
        ops: [Op], amendments: AnnotationAmendments,
        current: FigureState,
        target: FigureState, above pointer: String, checkpointId: String,
        mayDispose: Bool
    ) -> FigureRestoreNotePlan {
        let table = current.table
        // The notes as the host shows them: resolved against the table as it
        // stands, withdrawn notes left out (`FigureDocument.annotations()`).
        let shown = AnnotationAggregation.allAnnotations(
            ops: ops, paragraphs: [:], homes: .none, amendments: amendments, figure: current)
        let accepted = Set(shown.filter { $0.status == .accepted }.map(\.id))
        // Each one-cell suggestion's anchor and suggested content.
        let suggestions = Dictionary(shown.compactMap { note in
            FigureReturnDiff.NoteCell(suggestion: note).map { (note.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let open = Set(shown.filter { $0.status == .open }.map(\.id))
        // **An accept or revert the fold did not apply is no line** (#157
        // G6, D8): left out of the travel walk — its carrying accept and its
        // latest line, now and at the pointer — as the walk above leaves it
        // out of the status, so the restore and the inspector agree. And
        // every op the fold did not apply is left out of the earlier run's
        // writes, since it wrote nothing.
        let landed = ops.filter { !AnnotationDeriver.figureFoldDidNotApply($0, current) }
        let applied = ops.filter { !FigureOpPayload.folds($0) || !current.didNotApply($0.opId) }
        // Per note, the one travel rule (`TravelNoteRule`, shared with the
        // manuscript's `RewindImpact.travelStatusChanges`): the latest
        // HONOURED lifecycle line, now and at the pointer (final review M3: a
        // reopen the fold does not honour never happened as far as the
        // note's status goes), and the newest accept that carries a cell.
        // The cut is the raw pointer: the figure walk does not adopt the
        // manuscript's `momentEnd`. Only the notes the host shows.
        let travel = TravelNoteRule.lines(
            in: landed, cut: pointer, amendments: amendments,
            carries: { $0.figure?.cell != nil },
            considering: { accepted.contains($0) || open.contains($0) })
        var stranded: [(id: String, cell: CellKey, value: CellContent?, acceptOpId: String)] = []
        // `statusOnly`: accepted at the pointer without writing its cell
        // (R-B), so it returns by a status line and never takes a cell change.
        var returning: [(id: String, cell: CellKey, value: CellContent?, statusOnly: Bool)] = []
        for id in travel.keys.sorted() {
            guard let line = travel[id] else { continue }
            switch TravelNoteRule.verdict(line, cut: pointer) {
            case .stranded(let written)? where accepted.contains(id):
                // Its newest cell-carrying accept is past the pointer.
                if let cell = written.figure?.cell {
                    stranded.append((id, cell, written.figure?.next?.content, written.opId))
                }
            case .strandedByAnchor? where accepted.contains(id):
                // Accepted without a cell-carrying accept past the pointer —
                // a suggestion accepted over a cell that already held it
                // (ruling R-B): judged by its anchor cell and its suggested
                // content (coordinator's ruling on hardening 11-11 Task 4).
                if let note = suggestions[id] {
                    stranded.append((id, note.cell, note.content, line.latest.opId))
                }
            case .returning(let then)? where open.contains(id):
                // The line that took the accepted cell out is past the
                // pointer, and the pointer held the cell-carrying accept.
                if let cell = then.figure?.cell {
                    returning.append((id, cell, then.figure?.next?.content, false))
                }
            case .returningByAnchor? where open.contains(id):
                // No cell-carrying accept at the pointer (a guarded
                // accept): its anchor cell and suggested content (F2).
                if let note = suggestions[id] {
                    returning.append((id, note.cell, note.content, true))
                }
            default:
                break
            }
        }
        // The cells a revive puts back, at the value the pointer held: every
        // live cell of a revived row or column, read from `target`.
        var revived: [CellKey: CellContent?] = [:]
        for change in changes where change.kind == .figureStructure {
            switch change.payload.structure {
            case let .reviveRow(row)?:
                for column in target.table.columns {
                    let key = CellKey(row: row, column: column)
                    revived[key] = target.table[key]?.content
                }
            case let .reviveColumn(column)?:
                for row in target.table.rows {
                    let key = CellKey(row: row, column: column)
                    revived[key] = target.table[key]?.content
                }
            default: break
            }
        }
        // A stranded note whose cell the restore writes to its OWN accepted
        // content keeps its status and gets no line (Goal 1): the content it
        // accepted is what the cell holds afterwards.
        let cellSets = Dictionary(changes.compactMap { change -> (CellKey, CellContent?)? in
            guard change.kind == .figureCellSet, let cell = change.payload.cell else { return nil }
            return (cell, change.payload.next?.content)
        }, uniquingKeysWith: { _, last in last })
        // A cell an earlier run of THIS checkpoint wrote, and that still
        // holds what it wrote, counts as written by this one (D6): a run
        // stopped after its cell changes and before its note lines finishes
        // its notes when run again, though its cells need no change now.
        // The writer's later word wins (RULING-20, review I1): a note
        // answers to an earlier run's write only while it has no lifecycle
        // line after that write. A run stopped before its note lines always
        // passes; a completed run whose note the writer (or any hand) has
        // answered since never does.
        let earlierWrites = earlierRunWrites(of: checkpointId, ops: applied, table: table, after: pointer)
        func earlier(_ cell: CellKey, for id: String) -> CellContent?? {
            guard let write = earlierWrites[cell],
                  (travel[id]?.latest.opId ?? "") < write.opId else { return nil }
            return .some(write.content)
        }
        func writtenValue(_ cell: CellKey, for id: String) -> CellContent?? {
            cellSets[cell] ?? revived[cell] ?? earlier(cell, for: id)
        }
        stranded.removeAll { note in writtenValue(note.cell, for: note.id).map { $0 == note.value } ?? false }
        var notes = FigureRestoreNotes()
        let answered = changes.map { change -> FigureReturnDiff.Change in
            guard change.kind == .figureCellSet, let cell = change.payload.cell else { return change }
            // The value written back is the one a returning note accepted.
            if let i = returning.firstIndex(where: {
                !$0.statusOnly && $0.cell == cell && $0.value == change.payload.next?.content
            }) {
                let id = returning.remove(at: i).id
                notes.reaccepted.append(id)
                return FigureReturnDiff.Change(kind: .claudeAccept, payload: change.payload, sourceAnnotationId: id)
            }
            // Of the stranded notes on this cell, the newest cell-carrying accept.
            guard let i = stranded.indices.filter({ stranded[$0].cell == cell })
                .max(by: { stranded[$0].acceptOpId < stranded[$1].acceptOpId }) else { return change }
            let id = stranded.remove(at: i).id
            notes.reopened.append(id)
            return FigureReturnDiff.Change(kind: .claudeAcceptRevert, payload: change.payload, sourceAnnotationId: id)
        }
        // Status only, after the changes: a returning note whose revived cell
        // holds its accepted content again is accepted; a stranded note on a
        // cell the restore wrote (for another note, or by a revive) is
        // reverted; one whose cell is gone then is archived; one on a live
        // cell the restore does not write keeps its status (R-A).
        var lines: [StatusLine] = []
        for note in returning {
            // A guarded note's cell may be written by a cell set too: the
            // set stays a plain cell set, since its accept never wrote one.
            // A carrying note's own cell set became its accept above, so
            // only a revive, this run's or an earlier one's, is left.
            guard let value = note.statusOnly ? writtenValue(note.cell, for: note.id)
                    : cellSets[note.cell] == nil ? revived[note.cell] ?? earlier(note.cell, for: note.id) : nil,
                  value == note.value else { continue }
            notes.reaccepted.append(note.id)
            lines.append(StatusLine(kind: .claudeAccept, annotationId: note.id))
        }
        for note in stranded {
            let live = target.table.rowIndex(of: note.cell.row) != nil
                && target.table.columnIndex(of: note.cell.column) != nil
            guard writtenValue(note.cell, for: note.id) != nil || !live else { continue }
            let kind: OpKind = live || !mayDispose ? .claudeAcceptRevert : .claudeArchive
            if kind == .claudeArchive { notes.archived.append(note.id) } else { notes.reopened.append(note.id) }
            lines.append(StatusLine(kind: kind, annotationId: note.id))
        }
        return FigureRestoreNotePlan(changes: answered, statusLines: lines, notes: notes)
    }

    /// **The cells an earlier run of this checkpoint's restore wrote, still
    /// holding what it wrote** (#153 S3, decision D6), at that content. A
    /// cell's latest write past `pointer` decides: a cell-writing op (a
    /// `figureCellSet`, or a `claudeAccept`/`claudeAcceptRevert` carrying a
    /// cell) sets it, and a row or column revive sets every live cell along
    /// it to what its slice put back (an empty one to empty). The cell is
    /// counted when that latest write is stamped
    /// `provenance.sourceCheckpoint == checkpointId` and the cell, live in
    /// `table`, still holds its content. A cell the writer typed back to the
    /// checkpoint's value by hand carries no stamp, so it is not counted
    /// (R-A); nor is one an earlier run wrote and the writer has typed over
    /// since, even back to the same value. A revive writes only the cells
    /// along it that were there when it landed: a column (or row) that
    /// arrived after it is not its write.
    public static func writtenByAnEarlierRun(
        of checkpointId: String, ops: [Op], table: FigureTable, after pointer: String
    ) -> [CellKey: CellContent?] {
        earlierRunWrites(of: checkpointId, ops: ops, table: table, after: pointer).mapValues(\.content)
    }

    /// `writtenByAnEarlierRun`, with each cell's stamped write's op id: the
    /// plan answers a note through it only while the note has no lifecycle
    /// line after that write (RULING-20, the writer's later word wins).
    static func earlierRunWrites(
        of checkpointId: String, ops: [Op], table: FigureTable, after pointer: String
    ) -> [CellKey: (content: CellContent?, opId: String)] {
        // When each row or column last came into the table (an insert or a
        // revive), so a revive is not credited with a slot that arrived later.
        var arrivedRow: [RowID: String] = [:], arrivedColumn: [ColumnID: String] = [:]
        for op in ops {
            switch op.figure?.structure {
            case let .insertRow(row, _)?, let .reviveRow(row)?:
                if arrivedRow[row].map({ $0 < op.opId }) ?? true { arrivedRow[row] = op.opId }
            case let .insertColumn(column, _)?, let .reviveColumn(column)?:
                if arrivedColumn[column].map({ $0 < op.opId }) ?? true { arrivedColumn[column] = op.opId }
            default: break
            }
        }
        var latest: [CellKey: (stamped: Bool, content: CellContent?, opId: String)] = [:]
        for op in ops.filter({ $0.opId > pointer }).sorted(by: { $0.opId < $1.opId }) {
            guard let payload = op.figure else { continue }
            let stamped = op.provenance?.sourceCheckpoint == checkpointId
            switch FigureOpPayload.foldKind(op.kind, payload: payload) {
            case .figureCellSet?:
                if let cell = payload.cell { latest[cell] = (stamped, payload.next?.content, op.opId) }
            case .figureStructure?:
                let slice = Dictionary((payload.removed?.cells ?? []).map { ($0.at, $0.cell?.content) },
                                       uniquingKeysWith: { first, _ in first })
                switch payload.structure {
                case let .reviveRow(row)?:
                    for column in table.columns where (arrivedColumn[column] ?? "") <= op.opId {
                        latest[CellKey(row: row, column: column)] = (stamped, slice[column.raw] ?? nil, op.opId)
                    }
                case let .reviveColumn(column)?:
                    for row in table.rows where (arrivedRow[row] ?? "") <= op.opId {
                        latest[CellKey(row: row, column: column)] = (stamped, slice[row.raw] ?? nil, op.opId)
                    }
                case let .deleteRow(row)?:
                    latest = latest.filter { $0.key.row != row }
                case let .deleteColumn(column)?:
                    latest = latest.filter { $0.key.column != column }
                default:
                    break
                }
            default:
                break
            }
        }
        return latest.reduce(into: [:]) { out, entry in
            let (cell, write) = entry
            guard write.stamped, table.rowIndex(of: cell.row) != nil, table.columnIndex(of: cell.column) != nil,
                  table[cell]?.content == write.content else { return }
            out[cell] = (write.content, write.opId)
        }
    }
}
