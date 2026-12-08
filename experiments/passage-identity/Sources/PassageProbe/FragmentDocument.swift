import Foundation

/// A plain draft with source offsets retained only for registered selections.
/// Each mark numbers its own original UTF-16 units from zero. An overlapping
/// mark can therefore be created at any time, including while a cut is pending.
struct FragmentDocument {
    struct Anchor: Codable {
        fileprivate let id: UUID
        fileprivate let quote: String
    }

    struct Transfer {
        let text: String
        fileprivate let carried: [UUID: [Fragment]]

        var fragmentCount: Int { carried.values.reduce(0) { $0 + $1.count } }
    }

    fileprivate struct Fragment {
        let live: Range<Int>
        /// A nil source is a reviewable successor introduced after capture.
        let sourceStart: Int?

        func portion(_ range: Range<Int>, shiftedBy shift: Int = 0) -> Fragment {
            Fragment(live: (range.lowerBound + shift)..<(range.upperBound + shift),
                     sourceStart: sourceStart.map { $0 + range.lowerBound - live.lowerBound })
        }
    }

    private struct Mark {
        let originalLength: Int
        var fragments: [Fragment]   // ordered by live position

        var placement: Placement {
            guard let first = fragments.first, let last = fragments.last else { return .missing }
            // Adjacent fragments with consecutive source offsets are coalesced
            // on every splice, so an exact original is always one fragment.
            if fragments.count == 1, first.sourceStart == 0, first.live.count == originalLength {
                return .exact(first.live)
            }
            for (left, right) in zip(fragments, fragments.dropFirst())
                where left.live.upperBound != right.live.lowerBound { return .missing }
            return .changed(first.live.lowerBound..<last.live.upperBound)
        }

        /// Replace live coordinates, preserving the local source offsets of
        /// surviving fragments. The returned fragments use cut-relative offsets.
        mutating func splice(
            _ removed: Range<Int>, inserting length: Int, carried: [Fragment] = []
        ) -> [Fragment] {
            let shift = length - removed.count
            if carried.isEmpty {
                guard let first = fragments.first, let last = fragments.last else { return [] }
                if removed.lowerBound >= last.live.upperBound { return [] }
                if removed.upperBound <= first.live.lowerBound {
                    if shift != 0 {
                        for index in fragments.indices {
                            let fragment = fragments[index]
                            fragments[index] = fragment.portion(fragment.live, shiftedBy: shift)
                        }
                    }
                    return []
                }
            }
            let interior = fragments.contains { $0.live.contains(removed.lowerBound - 1) }
                && fragments.contains { $0.live.contains(removed.upperBound) }
            var before: [Fragment] = []
            var taken: [Fragment] = []
            var after: [Fragment] = []
            for fragment in fragments {
                let live = fragment.live
                if live.lowerBound < removed.lowerBound {
                    before.append(fragment.portion(live.lowerBound..<min(live.upperBound, removed.lowerBound)))
                }
                if live.overlaps(removed) {
                    taken.append(fragment.portion(live.clamped(to: removed), shiftedBy: -removed.lowerBound))
                }
                if live.upperBound > removed.upperBound {
                    after.append(fragment.portion(max(live.lowerBound, removed.upperBound)..<live.upperBound,
                                                  shiftedBy: shift))
                }
            }

            // A replacement through a mark, or an insertion between two of
            // its members, gives the mark a reviewable successor. A verified
            // transfer can also return original units inside that insertion.
            let inherits = interior || !taken.isEmpty
            var cursor = 0
            for fragment in carried {
                if inherits, cursor < fragment.live.lowerBound {
                    before.append(Fragment(live: (removed.lowerBound + cursor)..<(removed.lowerBound + fragment.live.lowerBound),
                                           sourceStart: nil))
                }
                before.append(fragment.portion(fragment.live, shiftedBy: removed.lowerBound))
                cursor = fragment.live.upperBound
            }
            if inherits, cursor < length {
                before.append(Fragment(live: (removed.lowerBound + cursor)..<(removed.lowerBound + length),
                                       sourceStart: nil))
            }
            fragments = []
            for fragment in before + after {
                if let prior = fragments.last,
                   prior.live.upperBound == fragment.live.lowerBound,
                   prior.sourceStart.map({ $0 + prior.live.count }) == fragment.sourceStart {
                    fragments[fragments.count - 1] = Fragment(
                        live: prior.live.lowerBound..<fragment.live.upperBound, sourceStart: prior.sourceStart)
                } else {
                    fragments.append(fragment)
                }
            }
            return taken
        }
    }

    private(set) var text: String
    private var marks: [UUID: Mark] = [:]

    init(_ text: String) { self.text = text }

    var fragmentCount: Int { marks.values.reduce(0) { $0 + $1.fragments.count } }
    var trackedMarkCount: Int { marks.count }

    mutating func capture(_ range: Range<Int>) -> Anchor {
        precondition(!range.isEmpty && range.lowerBound >= 0 && range.upperBound <= text.utf16.count)
        let anchor = Anchor(id: UUID(), quote: text.slice(range))
        marks[anchor.id] = Mark(originalLength: range.count, fragments: [Fragment(live: range, sourceStart: 0)])
        return anchor
    }

    func resolve(_ anchor: Anchor) -> Placement { marks[anchor.id]?.placement ?? .missing }
    func originalText(_ anchor: Anchor) -> String { anchor.quote }

    mutating func apply(_ edit: Edit, revision: Int) {
        switch edit {
        case .replace(let range, let replacement):
            text = (text as NSString).replacingCharacters(in: NSRange(range), with: replacement)
            let length = replacement.utf16.count
            for id in marks.keys {
                _ = marks[id]!.splice(range, inserting: length)
            }
        case .move(let source, let destination):
            precondition(destination >= 0 && destination <= text.utf16.count)
            precondition(destination <= source.lowerBound || destination >= source.upperBound)
            guard !source.isEmpty, destination != source.lowerBound, destination != source.upperBound else { return }
            let transfer = cut(source, revision: revision)
            let insertion = destination < source.lowerBound ? destination : destination - source.count
            paste(transfer, at: insertion, revision: revision)
        }
    }

    mutating func cut(_ range: Range<Int>, revision: Int) -> Transfer {
        let payload = text.slice(range)
        text = (text as NSString).replacingCharacters(in: NSRange(range), with: "")
        var carried: [UUID: [Fragment]] = [:]
        for id in marks.keys {
            let taken = marks[id]!.splice(range, inserting: 0)
            if !taken.isEmpty { carried[id] = taken }
        }
        return Transfer(text: payload, carried: carried)
    }

    /// Caller has validated and consumed the cut token. Other pastes use
    /// apply(.replace(...)) and cannot acquire these per-mark offsets.
    mutating func paste(_ transfer: Transfer, at offset: Int, revision: Int) {
        let insertion = offset..<offset
        text = (text as NSString).replacingCharacters(in: NSRange(insertion), with: transfer.text)
        let length = transfer.text.utf16.count
        for id in marks.keys {
            _ = marks[id]!.splice(insertion, inserting: length, carried: transfer.carried[id] ?? [])
        }
    }
}
