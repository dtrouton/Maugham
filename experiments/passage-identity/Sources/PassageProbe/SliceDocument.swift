import Foundation

/// A linear piece table for the experiment. Each insertion owns a fresh immutable
/// source. Splitting or moving a piece changes only the ordered references.
struct SliceDocument: PassageDocument {
    fileprivate struct Piece: Equatable, Codable {
        let run: Int
        let offsets: Range<Int>
    }

    struct Anchor: Codable {
        fileprivate let original: [Piece]
        fileprivate let quote: String
        fileprivate let capturedAt: Int
        fileprivate let depth: Int
    }

    private struct Point {
        let run: Int
        let offset: Int
    }

    /// Describe a splice in source coordinates, including its two neighbours.
    /// Moves retain their source addresses. They can also place new material
    /// inside an existing mark when its two neighbours straddle the insertion.
    private struct Change {
        let revision: Int
        let removed: [Piece]
        let inserted: [Piece]
        let left: Point?
        let right: Point?
    }

    private var runs: [Int: NSString]
    private var pieces: [Piece]
    private var changes = [Change]()
    private var length: Int

    init(_ text: String) {
        let initial = text as NSString
        runs = [0: initial]
        length = initial.length
        pieces = initial.length == 0 ? [] : [Piece(run: 0, offsets: 0..<initial.length)]
    }

    var text: String { render(pieces) }

    var fragmentCount: Int { pieces.count }

    struct Transfer {
        fileprivate let pieces: [Piece]
    }

    /// A verified cut keeps its source ranges addressable in the clipboard.
    /// A mark can have members there while edits and new marks accrue in the draft.
    mutating func cut(_ range: Range<Int>, revision: Int) -> Transfer {
        let transfer = Transfer(pieces: slices(in: range))
        splice(range, inserting: [], removing: [], revision: revision)
        return transfer
    }

    mutating func paste(_ transfer: Transfer, at offset: Int, revision: Int) {
        splice(offset..<offset, inserting: transfer.pieces, removing: [], revision: revision)
    }

    func capture(_ range: Range<Int>) -> Anchor {
        precondition(!range.isEmpty && range.lowerBound >= 0 && range.upperBound <= length)
        let selected = slices(in: range)
        return Anchor(original: selected, quote: render(selected),
                      capturedAt: changes.last?.revision ?? 0, depth: changes.count)
    }

    /// The captured quotation remains inspectable even if the receiving
    /// revision precedes the insertion that supplied one of its source runs.
    func originalText(_ anchor: Anchor) -> String { anchor.quote }

    func resolve(_ anchor: Anchor) -> Placement {
        var members = [Int: IndexSet]()
        for piece in anchor.original {
            members[piece.run, default: IndexSet()].insert(integersIn: piece.offsets)
        }

        guard anchor.depth <= changes.count,
              anchor.depth == 0 || changes[anchor.depth - 1].revision == anchor.capturedAt else {
            return .missing
        }
        for change in changes[anchor.depth...] {
            // Include interior insertions. Insertions touching only one end
            // stay outside the mark (outward boundary affinity).
            let interior = contains(change.left, in: members) && contains(change.right, in: members)
            var replacesMember = false
            for piece in change.removed {
                if members[piece.run]?.intersects(integersIn: piece.offsets) == true {
                    replacesMember = true
                    members[piece.run]?.remove(integersIn: piece.offsets)
                }
            }
            if replacesMember || interior {
                // A rewrite through a smaller quotation points its reader to
                // the replacement for review. It cannot authorize a word splice.
                for piece in change.inserted {
                    members[piece.run, default: IndexSet()].insert(integersIn: piece.offsets)
                }
            }
        }

        var selected = [Piece]()
        var position = 0
        var start: Int?
        var end: Int?
        for piece in pieces {
            if let watched = members[piece.run] {
                for interval in watched.rangeView where interval.overlaps(piece.offsets) {
                    let offsets = interval.clamped(to: piece.offsets)
                    let lower = position + offsets.lowerBound - piece.offsets.lowerBound
                    // A partial move can leave two separate passages. Do not
                    // highlight every intervening sentence as if it were one.
                    if let end, end != lower { return .missing }
                    if start == nil { start = lower }
                    end = lower + offsets.count
                    selected.append(Piece(run: piece.run, offsets: offsets))
                }
            }
            position += piece.offsets.count
        }
        guard let start, let end else { return .missing }
        let range = start..<end
        return coalescing(selected) == anchor.original ? .exact(range) : .changed(range)
    }

    mutating func apply(_ edit: Edit, revision: Int) {
        switch edit {
        case .replace(let range, let replacement):
            let value = replacement as NSString
            var inserted = [Piece]()
            if value.length > 0 {
                precondition(revision != 0 && runs[revision] == nil, "insertion needs a fresh run ID")
                runs[revision] = value
                inserted.append(Piece(run: revision, offsets: 0..<value.length))
            }
            let removed = slices(in: range)
            splice(range, inserting: inserted, removing: removed, revision: revision)
        case .move(let range, let to):
            precondition(to >= 0 && to <= length)
            precondition(to <= range.lowerBound || to >= range.upperBound)
            if range.isEmpty || to == range.lowerBound || to == range.upperBound {
                changes.append(Change(revision: revision, removed: [], inserted: [], left: nil, right: nil))
                return
            }
            let moved = slices(in: range)
            let remaining = slices(in: 0..<range.lowerBound) + slices(in: range.upperBound..<length)
            pieces = coalescing(remaining)
            length -= range.count
            let insertion = to >= range.upperBound ? to - range.count : to
            splice(insertion..<insertion, inserting: moved, removing: [], revision: revision)
        }
    }

    private mutating func splice(_ range: Range<Int>, inserting: [Piece], removing: [Piece], revision: Int) {
        let before = slices(in: 0..<range.lowerBound)
        let after = slices(in: range.upperBound..<length)
        changes.append(Change(
            revision: revision, removed: removing, inserted: inserting,
            left: before.last.map { Point(run: $0.run, offset: $0.offsets.upperBound - 1) },
            right: after.first.map { Point(run: $0.run, offset: $0.offsets.lowerBound) }
        ))
        pieces = coalescing(before + inserting + after)
        length += inserting.reduce(0) { $0 + $1.offsets.count } - range.count
    }

    private func contains(_ point: Point?, in members: [Int: IndexSet]) -> Bool {
        guard let point else { return false }
        return members[point.run]?.contains(point.offset) == true
    }

    private func slices(in range: Range<Int>) -> [Piece] {
        precondition(range.lowerBound >= 0 && range.upperBound <= length)
        var selected = [Piece]()
        var position = 0
        for piece in pieces {
            if position >= range.upperBound { break }
            let end = position + piece.offsets.count
            let visible = position..<end
            if visible.overlaps(range) {
                let overlap = visible.clamped(to: range)
                let lower = piece.offsets.lowerBound + overlap.lowerBound - position
                selected.append(Piece(run: piece.run, offsets: lower..<(lower + overlap.count)))
            }
            position = end
        }
        return selected
    }

    /// Representation-only coalescing. Original source coordinates survive
    /// even when the display splits and later rejoins one run.
    private func coalescing(_ pieces: [Piece]) -> [Piece] {
        var result = [Piece]()
        for piece in pieces {
            if let prior = result.last, prior.run == piece.run && prior.offsets.upperBound == piece.offsets.lowerBound {
                result[result.count - 1] = Piece(run: piece.run, offsets: prior.offsets.lowerBound..<piece.offsets.upperBound)
            } else {
                result.append(piece)
            }
        }
        return result
    }

    private func render(_ selection: [Piece]) -> String {
        selection.map { piece in
            let range = NSRange(location: piece.offsets.lowerBound, length: piece.offsets.count)
            return runs[piece.run]!.substring(with: range)
        }.joined()
    }
}
