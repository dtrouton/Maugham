import Foundation

/// **A figure op's undo** (ADR 0023: undo appends a compensating op, never
/// removes one). Pure; the host registers the result on its window's
/// `UndoManager`. Each inverse reads only the payload, which carries what the
/// op replaced (`prior`, `priorAfter`, a setting's prior, `priorImage`, a
/// delete's `removed` slice — ruling P-2, a pin's `priorPin` — ruling P-8).
public enum FigureInverse {

    /// The op that undoes `payload` under `kind`, or nil when there is none:
    /// - a cell set swaps `next` and `prior`;
    /// - an insert becomes a delete of the same id with an empty `removed`
    ///   slice, so undoing that delete revives it empty — an insert's redo;
    /// - a delete becomes a revive of the same id carrying its `removed`
    ///   slice (ruling P-1/P-2) — nil for a delete that carries no slice,
    ///   since what it took is not known and a revive would bring back an
    ///   empty row or column as if it had held nothing;
    /// - a revive becomes a delete carrying the same slice;
    /// - a move becomes a move back to `priorAfter`;
    /// - a setting swaps its value and prior, and a seen source change
    ///   (RULING-66) its hash and prior hash;
    /// - an image set swaps to `priorImage` — nil when there was none, since
    ///   no op clears an image;
    /// - a pin set swaps to `priorPin`, or — for a cell that held no pin from
    ///   that source — clears the pin it set (ruling P-8);
    /// - a pin clear that names its pin swaps back to a pin set of that pin
    ///   (report plan 7d, `priorPin` nil: after the clear the cell held no pin
    ///   from that source) — so a visit holding a Research formula entered and
    ///   undone inside the grid (a pin set, then its clear) still collapses to
    ///   one undo. The set re-adds the pin after any other source's pins on
    ///   the cell, so their order may differ; the pins themselves are the same;
    /// - a suggestion's accept writing a cell becomes its `claudeAcceptRevert`
    ///   with the cell swapped back, and a revert becomes the accept again
    ///   (report plan 9c-1): the note's id rides beside the payload
    ///   (`FigureReturnDiff.Change.sourceAnnotationId`), so the undo reopens
    ///   the note as it puts the cell back;
    /// - create, park, resume and a pin clear that names no pin (it cleared
    ///   every pin on the cell, which it does not carry) have none.
    public static func inverse(of payload: FigureOpPayload, kind: OpKind) -> (OpKind, FigureOpPayload)? {
        guard FigureOpPayload.validate(kind: kind, payload: payload) else { return nil }
        switch kind {
        case .figureCellSet:
            return (.figureCellSet, FigureOpPayload(cell: payload.cell, next: payload.prior, prior: payload.next))

        case .figureStructure:
            guard let change = payload.structure else { return nil }
            let back: FigureStructureChange
            var removed: FigureRemovedSlice?
            switch change {
            case let .insertRow(id, _): back = .deleteRow(id); removed = FigureRemovedSlice()
            case let .insertColumn(id, _): back = .deleteColumn(id); removed = FigureRemovedSlice()
            case let .deleteRow(id):
                guard let slice = payload.removed else { return nil }
                back = .reviveRow(id); removed = slice
            case let .deleteColumn(id):
                guard let slice = payload.removed else { return nil }
                back = .reviveColumn(id); removed = slice
            case let .reviveRow(id): back = .deleteRow(id); removed = payload.removed
            case let .reviveColumn(id): back = .deleteColumn(id); removed = payload.removed
            case let .moveRow(id, after, priorAfter): back = .moveRow(id, after: priorAfter, priorAfter: after)
            case let .moveColumn(id, after, priorAfter): back = .moveColumn(id, after: priorAfter, priorAfter: after)
            }
            return (.figureStructure, FigureOpPayload(structure: back, removed: removed))

        case .figureSettings:
            var back = FigureOpPayload()
            switch payload.settings {
            case let .headerRows(rows, prior)?: back.settings = .headerRows(prior, prior: rows)
            case let .totalRow(total, prior)?: back.settings = .totalRow(prior, prior: total)
            case let .columnWidth(column, width, prior)?: back.settings = .columnWidth(column, prior, prior: width)
            case nil: break
            }
            // A seen source change (RULING-66) swaps its hashes: ⌘Z puts
            // back the hash the copy answered to, so the mark returns.
            if let seen = payload.sourceSeen {
                back.sourceSeen = FigureSourceSeen(contentHash: seen.priorContentHash,
                                                   priorContentHash: seen.contentHash)
            }
            return (.figureSettings, back)

        case .figureImageSet:
            guard let prior = payload.priorImage else { return nil }
            return (.figureImageSet, FigureOpPayload(image: prior, priorImage: payload.image))

        case .figurePinSet:
            guard let prior = payload.priorPin else {
                return (.figurePinClear, FigureOpPayload(cell: payload.cell, pin: payload.pin))
            }
            return (.figurePinSet, FigureOpPayload(cell: payload.cell, pin: prior, priorPin: payload.pin))

        case .figurePinClear:
            guard let pin = payload.pin else { return nil }
            return (.figurePinSet, FigureOpPayload(cell: payload.cell, pin: pin))

        case .claudeAccept, .claudeAcceptRevert:
            let back: OpKind = kind == .claudeAccept ? .claudeAcceptRevert : .claudeAccept
            return (back, FigureOpPayload(cell: payload.cell, next: payload.prior, prior: payload.next))

        default:
            return nil
        }
    }

    /// **One undo for a whole visit** (plan 7's one ⌘Z): the inverses of
    /// `visit`, last op first. All or nothing — when any op in the visit has no
    /// inverse the answer is empty, so a surface offers no undo rather than half
    /// of one.
    public static func compensating(visit: [(OpKind, FigureOpPayload)]) -> [(OpKind, FigureOpPayload)] {
        var out: [(OpKind, FigureOpPayload)] = []
        out.reserveCapacity(visit.count)
        for (kind, payload) in visit.reversed() {
            guard let inv = inverse(of: payload, kind: kind) else { return [] }
            out.append(inv)
        }
        return out
    }

    /// `compensating(visit:)` over changes that may name a note: each inverse
    /// keeps its change's `sourceAnnotationId`, so a visit holding an accept
    /// takes back the cell and reopens the note in the same step (and its
    /// redo accepts again). A note's status-only line (an accept that wrote
    /// no cell, `FigureReturnDiff.Change.statusOnly`) inverts to the other
    /// status-only line. All or nothing, as the tuple form is.
    public static func compensating(_ changes: [FigureReturnDiff.Change]) -> [FigureReturnDiff.Change] {
        var out: [FigureReturnDiff.Change] = []
        out.reserveCapacity(changes.count)
        for change in changes.reversed() {
            if change.isStatusOnly, let id = change.sourceAnnotationId {
                out.append(.statusOnly(change.kind == .claudeAccept ? .claudeAcceptRevert : .claudeAccept,
                                       annotationId: id))
                continue
            }
            guard let inv = inverse(of: change.payload, kind: change.kind) else { return [] }
            out.append(FigureReturnDiff.Change(
                kind: inv.0, payload: inv.1, sourceAnnotationId: change.sourceAnnotationId))
        }
        return out
    }
}
