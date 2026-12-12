import Foundation
import CoreGraphics

/// **What the editor's card under a table figure's line shows** (report plan 7a): the
/// first rows of the computed table as display strings, and the height they reserve.
/// Pure values; the Mac draws them and passes its own metrics to `FigureCardLayout`.
public struct FigureCardModel: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case table, image, removed, ambiguous, parked }

    /// The most rows a card shows, header and total rows included.
    public static let maxShownRows = 12

    public var kind: Kind
    public var headerRows: [[String]]
    public var bodyRows: [[String]]
    /// Rows past the shown ones ("+ N more rows").
    public var moreRows: Int
    /// The last of `bodyRows` is the total row (it is kept when the rest is cut short).
    public var hasTotalRow: Bool
    /// One per column, never `.automatic`: a column's first filled cell, else numbers and dates right, text left.
    public var columnAlignments: [CellAlignment]
    /// The figure holds at least one research pin (`state.pins` is non-empty).
    public var readsResearch: Bool
    /// A source a pin read has changed since the pin was taken.
    public var pinChanged: Bool
    /// The figure was made from a Research item (*Use in document*).
    public var fromResearchSource: Bool
    /// The Research item the figure was made from has changed since (or is gone):
    /// `FigureSource.hasChanged(currentHash:seen:)` (report plan 8b Task 1, spec §4.1; RULING-66).
    public var sourceChanged: Bool
    /// **The figure has an open note anchored to a live cell** (report plan 9c-2,
    /// `FigureCellNotes.hasLive`), shown on the card or not: the in-place grid reserves
    /// its suggestion strip's room while this holds. It moves the card's version (so the
    /// room changes at that edge, never per selection) and never its height. Default false.
    public var hasOpenCellNotes: Bool

    /// **A shown cell of the card**: `row` indexes `headerRows + bodyRows` as shown
    /// (the total row, when kept, is the last), `column` the table's live columns.
    public struct Position: Hashable, Sendable {
        public let row: Int
        public let column: Int
        public init(row: Int, column: Int) { self.row = row; self.column = column }
    }
    /// **The shown cells that carry a note's dot** (report plan 9c-2): each open live
    /// cell note's top-left cell (`FigureCellNotes.marked`) where the card shows it. A
    /// note on a row cut short marks nothing here, yet still counts in `hasOpenCellNotes`.
    /// Never moves the height.
    public var markedCells: Set<Position>

    /// **Research has changed under this figure** — a pin's source or the snapshot's
    /// own: what the card's banner and the tree's "changed" tag say (spec §4.4).
    public var changed: Bool { pinChanged || sourceChanged }

    public init(
        kind: Kind, headerRows: [[String]] = [], bodyRows: [[String]] = [], moreRows: Int = 0,
        hasTotalRow: Bool = false, columnAlignments: [CellAlignment] = [],
        readsResearch: Bool = false, pinChanged: Bool = false, fromResearchSource: Bool = false,
        sourceChanged: Bool = false, hasOpenCellNotes: Bool = false, markedCells: Set<Position> = []
    ) {
        self.kind = kind; self.headerRows = headerRows; self.bodyRows = bodyRows; self.moreRows = moreRows
        self.hasTotalRow = hasTotalRow; self.columnAlignments = columnAlignments
        self.readsResearch = readsResearch; self.pinChanged = pinChanged; self.fromResearchSource = fromResearchSource
        self.sourceChanged = sourceChanged
        self.hasOpenCellNotes = hasOpenCellNotes
        self.markedCells = markedCells
    }

    /// A card with no table: removed, ambiguous, parked or image (drawn labelled at the placeholder height).
    public static func placeholder(_ kind: Kind) -> FigureCardModel { FigureCardModel(kind: kind) }

    public var shownRowCount: Int { headerRows.count + bodyRows.count }

    /// - `values`: the computed value at a cell of this figure (bind `Workbook.value(at:)` to its id).
    /// - `labelLookup`: `(figureId, row, column, language)`'s stored translation of a text cell, or nil;
    ///   consulted only for stored literal text cells (`FigureTextCells.isTextCell`) and only when
    ///   non-nil — the Mac's translation review passes the language's fresh labels (plan 9e-1 Task 7).
    /// - `pinChanged`: the caller's answer from `PinStatus` (any `.sourceChanged`).
    /// - `sourceChanged`: the caller's answer from `FigureSource.hasChanged(currentHash:seen:)` for
    ///   `state.source`; a picture's placeholder carries it too.
    /// - `openCellNotes`: the figure's open live cell notes, against this `state`'s table
    ///   (`FigureCache.cellNotes`); they mark a table card only.
    public static func build(
        figureId: String,
        state: FigureState,
        values: (CellKey) -> CellValue,
        locale: TableLocale,
        language: String?,
        labelLookup: ((String, RowID, ColumnID, String?) -> String?)? = nil,
        pinChanged: Bool = false,
        sourceChanged: Bool = false,
        openCellNotes: FigureCellNotes = .none
    ) -> FigureCardModel {
        if state.parked != nil { return placeholder(.parked) }
        if state.kind == .image {
            return FigureCardModel(kind: .image, fromResearchSource: state.source != nil,
                                   sourceChanged: sourceChanged)
        }
        let table = state.table
        let rows = table.rows, columns = table.columns
        let headerCount = min(table.headerRows, rows.count)
        let totalIndex = table.hasTotalRow && rows.count > headerCount ? rows.count - 1 : nil

        func text(_ row: RowID, _ column: ColumnID) -> String {
            let key = CellKey(row: row, column: column)
            let value = values(key)
            // A stored literal text cell only (R1): a formula whose result is text is
            // shared across languages and shows as computed.
            if FigureTextCells.isTextCell(table[key]),
               let label = labelLookup?(figureId, row, column, language) { return label }
            return CellDisplay.string(for: value, format: table[key]?.format ?? CellFormat(), locale: locale)
        }
        func line(_ i: Int) -> [String] { columns.map { text(rows[i], $0) } }

        let budget = max(maxShownRows - headerCount, 0)
        var bodyIndexes = Array(headerCount..<rows.count)
        if bodyIndexes.count > budget {
            if let totalIndex, budget > 0 {
                bodyIndexes = Array(bodyIndexes.prefix(budget - 1)) + [totalIndex]
            } else {
                bodyIndexes = Array(bodyIndexes.prefix(budget))
            }
        }
        let shown = headerCount + bodyIndexes.count
        let shownRows = Array(0..<headerCount) + bodyIndexes

        // Each marked cell at its shown position; a cell on a row cut short has none.
        var marks = Set<Position>()
        if !openCellNotes.marked.isEmpty {
            let shownIndex = Dictionary(uniqueKeysWithValues: shownRows.enumerated().map { (rows[$1], $0) })
            for key in openCellNotes.marked {
                guard let row = shownIndex[key.row], let column = table.columnIndex(of: key.column) else { continue }
                marks.insert(Position(row: row, column: column))
            }
        }

        let alignments = FigureTableLayout.alignments(
            table: table, columns: columns, rows: bodyIndexes.map { rows[$0] }, values: values)

        return FigureCardModel(
            kind: .table,
            headerRows: (0..<headerCount).map(line),
            bodyRows: bodyIndexes.map(line),
            moreRows: rows.count - shown,
            hasTotalRow: totalIndex != nil && bodyIndexes.last == totalIndex,
            columnAlignments: alignments,
            readsResearch: !state.pins.isEmpty,
            pinChanged: pinChanged,
            fromResearchSource: state.source != nil,
            sourceChanged: sourceChanged,
            hasOpenCellNotes: openCellNotes.hasLive,
            markedCells: marks
        )
    }
}

/// **The height a card reserves under its figure line**: a pure function of the model and
/// plain metrics, so Core stays platform-free. The Mac passes its font's row height and
/// `FigureThumbnailLayout.reservedHeight` as `placeholderHeight`.
public enum FigureCardLayout {
    /// Rows are one line each (long cells truncate), so `columnWidth` does not change the height today.
    /// The "+ N more rows" line and the changed banner (`FigureCardModel.changed`) each take one
    /// `moreLineHeight` line of their own, so neither covers a row.
    public static func height(
        for model: FigureCardModel, columnWidth: CGFloat,
        rowHeight: CGFloat, moreLineHeight: CGFloat, verticalPadding: CGFloat,
        placeholderHeight: CGFloat
    ) -> CGFloat {
        guard model.kind == .table, model.shownRowCount > 0 else { return placeholderHeight }
        let more = model.moreRows > 0 ? moreLineHeight : 0
        let banner = model.changed ? moreLineHeight : 0
        return CGFloat(model.shownRowCount) * rowHeight + more + banner + 2 * verticalPadding
    }
}

extension FigureSource {
    /// **Has the Research item this figure was made from moved on?** (report plan 8b Task 1,
    /// spec §4.1: a snapshot shows the same "changed" note a pin does.) `currentHash` is the
    /// `ContentHash` of the item's file now, or nil when the item or its file is gone.
    /// `seen` is the figure's `FigureState.sourceSeen` (RULING-66): the hash the copy
    /// answers to is the one the writer last kept or refreshed from — nil there meaning
    /// gone — else the one it was made from. Changed iff the current hash differs from it,
    /// so a gone source is changed until the writer keeps the copy. One rule for every
    /// surface that asks (tripwire 19).
    public func hasChanged(currentHash: String?, seen: FigureSourceSeen?) -> Bool {
        currentHash != answeredHash(seen: seen)
    }

    /// **The source hash the copy answers to** (RULING-66): `seen`'s, where the writer
    /// has kept or refreshed it (nil: kept while the source was gone), else
    /// `contentHash`. What a seen line's `priorContentHash` records.
    public func answeredHash(seen: FigureSourceSeen?) -> String? {
        guard let seen else { return contentHash }
        return seen.contentHash
    }
}
