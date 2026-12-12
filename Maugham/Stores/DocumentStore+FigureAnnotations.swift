import Foundation
import MaughamCore

// MARK: - A note on a figure, written (report plan 9c-1 Task 3)
//
// A figure's notes ride the figure's own stream (`docId` = the figure id),
// built by Core's `FigureAnnotationOps`. This is the Mac's one door that
// appends a note's CREATION there: the open host's store when this window
// holds the figure, so its fold sees the line; otherwise a windowless store.
// Nothing here reads `figures/<name>.csv` (tripwire 20).

/// Why `addFigureAnnotation` wrote nothing (a parked figure throws
/// `FigureParkedRefused` instead, as every figure verb does).
enum FigureAnnotationWriteError: LocalizedError, Equatable {
    /// The op names a figure this book's registry does not list.
    case unknownFigure(String)
    /// The op is not a note's creation: a disposition or a cell write is the
    /// author's, through the figure's host.
    case notANoteCreation(OpKind)
    /// The op's anchor names a row or column the open figure no longer holds:
    /// the figure changed between the caller reading it and this append. The
    /// MCP tools turn it into their own orphaned-anchor refusal.
    case orphanedAnchor(rows: Int, columns: Int)
    /// The op's anchor names a row or column the open figure has no slot for
    /// yet: its insert is still on its way from another device (#157 G9).
    case waitingAnchor

    var errorDescription: String? {
        switch self {
        case .unknownFigure(let id): "There is no figure \(id) in this book."
        case .notANoteCreation(let kind): "A \(kind.rawValue) op is not a note on a figure."
        case .orphanedAnchor: "The note's cell is no longer in the figure."
        case .waitingAnchor: "The note’s row or column hasn’t arrived from another device yet."
        }
    }
}

extension DocumentStore {

    /// The op kinds a figure note's creation is (`FigureAnnotationOps.creation`).
    static let figureNoteCreationKinds: Set<OpKind> = [
        .claudeComment, .claudeQuery, .claudeSuggestion, .claudeCraftNote,
    ]

    /// **Append a note's creation to its figure's stream** — `op` as
    /// `FigureAnnotationOps.creation` built it, signed by the device it names
    /// (`OpLogStore.append` picks the file and the key from `op.device`, so an
    /// MCP note stamped with the assistant's device lands in the figure's
    /// `.assistant-` stream under the assistant's key).
    ///
    /// - **Through the open host when this window holds the figure**: the
    ///   anchor is first re-resolved against `host.state` (a row deleted since
    ///   the caller built it refuses, `orphanedAnchor`), then the host appends
    ///   the op and adopts it (`adoptNoteCreation`), so its streams and
    ///   frontier include the note and its next edit is minted after it. It is
    ///   not a reload: `reloadGeneration` does not move, so a checkpoint
    ///   restore in flight is not stopped by a note (a note changes no cell).
    /// - **Otherwise windowless**: a store built as a load's is
    ///   (`Document.makeLoadOpStore`), sealed straight after the append.
    ///
    /// Then the figure's cached line and the window's cards are dropped, and
    /// `maughamAnnotationsChanged` names the figure once. No CSV render: a
    /// note changes no computed value.
    ///
    /// Refuses a figure the registry does not list, an op that is not a note's
    /// creation, and a figure parked in Research (`FigureParkedRefused`), each
    /// before anything is written. Creation is the reviewer's row, so no
    /// posture is asked (as `add_comment` on a manuscript asks none).
    func addFigureAnnotation(_ op: Op) async throws {
        guard Self.figureNoteCreationKinds.contains(op.kind) else {
            throw FigureAnnotationWriteError.notANoteCreation(op.kind)
        }
        let figureId = op.docId
        guard let record = projectStore?.manifest.figures?.first(where: { $0.id == figureId }) else {
            throw FigureAnnotationWriteError.unknownFigure(figureId)
        }
        if let host = openFigure(forId: figureId) {
            guard host.state.parked == nil else {
                throw FigureParkedRefused(site: "addFigureAnnotation", kind: host.state.kind)
            }
            // The figure may have changed since the caller built the anchor
            // (a row deleted through this host after the snapshot): a note
            // already orphaned, or naming a row or column this host has no
            // slot for (`.waiting`), is never appended.
            switch FigureCellAnchor(provenance: op.provenance)?.resolve(in: host.state.table) {
            case .orphaned?:
                throw FigureAnnotationWriteError.orphanedAnchor(
                    rows: host.state.table.rows.count, columns: host.state.table.columns.count)
            case .waiting?:
                throw FigureAnnotationWriteError.waitingAnchor
            case .live?, nil:
                break
            }
            try await host.adoptNoteCreation(op)
        } else {
            guard try await !figureIsParked(figureId) else {
                throw FigureParkedRefused(site: "addFigureAnnotation", kind: record.kind)
            }
            let store = Document.makeLoadOpStore(projectURL: projectURL, presenter: presenter)
            try await store.append(op)
            // Sealed now, as `ProjectStore`'s windowless figure write seals:
            // this store dies with the call, so no cadence or close would
            // ever sign the line. The counter seals exactly the file the
            // append wrote; a failure is logged, never thrown (the note is
            // on disk).
            do { _ = try await store.sealChain(docId: figureId) } catch {
                documentLog.error(
                    "figure \(figureId, privacy: .public) note was not sealed: \(error.localizedDescription, privacy: .public)")
            }
        }
        figureCache.invalidate(figureId: figureId)
        invalidateFigureCards()
        MaughamEvent.postAnnotationsChanged(docId: figureId, projectURL: projectURL)
    }
}
