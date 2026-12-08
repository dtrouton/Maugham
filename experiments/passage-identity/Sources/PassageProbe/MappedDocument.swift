import Foundation

/// One linear branch of positional edits. The fixture replays a branch to undo.
struct MappedDocument: PassageDocument {
    struct Anchor: Codable {
        fileprivate let revision: Int
        fileprivate let depth: Int
        fileprivate let range: Range<Int>
        fileprivate let quote: String
    }

    private(set) var text: String
    private var history: [(revision: Int, map: PositionMap)] = []

    init(_ text: String) {
        self.text = text
    }

    func capture(_ range: Range<Int>) -> Anchor {
        precondition(!range.isEmpty && range.lowerBound >= 0 && range.upperBound <= text.utf16.count)
        return Anchor(revision: history.last?.revision ?? 0, depth: history.count,
                      range: range, quote: (text as NSString).substring(with: NSRange(range)))
    }

    func originalText(_ anchor: Anchor) -> String {
        anchor.quote
    }

    func resolve(_ anchor: Anchor) -> Placement {
        guard anchor.depth <= history.count,
              anchor.depth == 0 || history[anchor.depth - 1].revision == anchor.revision else { return .missing }
        var placement = Placement.exact(anchor.range)
        for (_, map) in history[anchor.depth...] {
            switch placement {
            case .missing:
                return .missing
            case .exact(let range):
                placement = map.applying(to: range)
            case .changed(let range):
                // A later move can preserve a changed passage but cannot turn
                // it back into the exact occurrence a suggestion may modify.
                placement = map.applying(to: range)
                if case .exact(let nextRange) = placement {
                    placement = .changed(nextRange)
                }
            }
        }
        return placement
    }

    mutating func apply(_ edit: Edit, revision: Int) {
        // AppKit ranges count UTF-16 code units, including both units of an
        // astral character. Fixtures give valid character boundaries.
        let before = text as NSString
        switch edit {
        case .replace(let range, let inserted):
            text = before.replacingCharacters(in: NSRange(range), with: inserted)
            history.append((revision, .replace(range, insertedLength: inserted.utf16.count)))
        case .move(let source, let destination):
            precondition(destination <= source.lowerBound || destination >= source.upperBound)
            if !source.isEmpty && destination != source.lowerBound && destination != source.upperBound {
                let moved = before.substring(with: NSRange(source))
                let without = before.replacingCharacters(in: NSRange(source), with: "") as NSString
                let insertion = destination > source.upperBound ? destination - source.count : destination
                text = without.replacingCharacters(in: NSRange(location: insertion, length: 0), with: moved)
            }
            history.append((revision, .move(source, to: destination)))
        }
    }

    private enum PositionMap {
        case replace(Range<Int>, insertedLength: Int)
        case move(Range<Int>, to: Int)

        func applying(to target: Range<Int>) -> Placement {
            switch self {
            case .replace(let removed, let insertedLength):
                return mapReplacement(target, removed: removed, insertedLength: insertedLength)
            case .move(let source, let destination):
                return mapMove(target, source: source, destination: destination)
            }
        }

        private func mapReplacement(
            _ target: Range<Int>, removed: Range<Int>, insertedLength: Int
        ) -> Placement {
            let delta = insertedLength - removed.count
            if removed.upperBound <= target.lowerBound {
                return .exact(shift(target, by: delta))
            }
            if removed.lowerBound >= target.upperBound || (removed.isEmpty && insertedLength == 0) {
                return .exact(target)
            }
            // A directly observed replacement provides a reviewable successor,
            // even when it replaced a larger passage containing the whole mark.
            let start = min(target.lowerBound, removed.lowerBound)
            let end = max(removed.upperBound, target.upperBound) + delta
            return start == end ? .missing : .changed(start..<end)
        }

        private func mapMove(_ target: Range<Int>, source: Range<Int>, destination: Int) -> Placement {
            if source.isEmpty || destination == source.lowerBound || destination == source.upperBound {
                return .exact(target)
            }
            let movesLeft = destination < source.lowerBound
            let insertion = movesLeft ? destination : destination - source.count
            if !target.overlaps(source) {
                // An unrelated passage may have moved into this mark. Use the
                // two actual boundaries, so a move just outside it stays exact.
                let afterCut = source.upperBound <= target.lowerBound ? shift(target, by: -source.count) : target
                return mapReplacement(afterCut, removed: insertion..<insertion, insertedLength: source.count)
            }

            // A move permutes three contiguous spans. Split the mark at the
            // affected boundaries, then carry each part by its own translation.
            let shifted = movesLeft ? destination..<source.lowerBound : source.upperBound..<destination
            let cuts = [source.lowerBound, source.upperBound, destination].filter {
                $0 > target.lowerBound && $0 < target.upperBound
            }.sorted()
            let points = [target.lowerBound] + cuts + [target.upperBound]
            let parts = zip(points, points.dropFirst()).map { lower, upper in
                let segment = lower..<upper
                if source.contains(lower) { return shift(segment, by: insertion - source.lowerBound) }
                if shifted.contains(lower) { return shift(segment, by: movesLeft ? source.count : -source.count) }
                return segment
            }
            let inDisplayOrder = parts.sorted { $0.lowerBound < $1.lowerBound }
            for (left, right) in zip(inDisplayOrder, inDisplayOrder.dropFirst()) where left.upperBound != right.lowerBound {
                // The anchor format has room for one live selection. A gap
                // would highlight words the reader never selected.
                return .missing
            }
            let result = inDisplayOrder[0].lowerBound..<inDisplayOrder[inDisplayOrder.count - 1].upperBound
            return inDisplayOrder == parts ? .exact(result) : .changed(result)
        }

        private func shift(_ range: Range<Int>, by offset: Int) -> Range<Int> {
            (range.lowerBound + offset)..<(range.upperBound + offset)
        }
    }
}
