import AppKit
import MaughamCore
@testable import Maugham

/// **The undo-less spellings the figure-grid tests write with** through
/// `FigureGridController.host` (`any FigureGridHost`), as `FigureDocument`'s
/// default arguments gave them before the host seam (report plan 8b Task 6).
/// Test-only: no production host carries an undo-less writer, nor a
/// single-row (column) delete.
extension FigureGridHost {
    func setCell(_ cell: Cell?, at key: CellKey) async throws {
        try await setCell(cell, at: key, undoManager: nil)
    }

    func setHeaderRows(_ rows: Int) async throws {
        try await setHeaderRows(rows, undoManager: nil)
    }

    /// **One row deleted as the grid deletes it** (final review C1): the
    /// grid's own plan (`FigureGridController.rowDeletes`) through the host's
    /// one batch door, `applyChanges`, so its ⌘Z is the one the writer gets.
    /// No host has a single-row delete verb. A row already gone is refused.
    func deleteRow(_ id: RowID, undoManager: UndoManager? = nil) async throws {
        let state = self.state
        guard state.table.rowIndex(of: id) != nil else { throw FigureEditInvalid(reason: "that row is gone") }
        try await applyChanges(FigureGridController.rowDeletes([id], in: state), expecting: state,
                               actionName: "Delete Row", undoManager: undoManager)
    }

    /// The column's twin of `deleteRow`.
    func deleteColumn(_ id: ColumnID, undoManager: UndoManager? = nil) async throws {
        let state = self.state
        guard state.table.columnIndex(of: id) != nil else { throw FigureEditInvalid(reason: "that column is gone") }
        try await applyChanges(FigureGridController.columnDeletes([id], in: state), expecting: state,
                               actionName: "Delete Column", undoManager: undoManager)
    }
}

