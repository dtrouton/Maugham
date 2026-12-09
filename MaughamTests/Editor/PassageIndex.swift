import Foundation
import CryptoKit

/// In-memory occurrence index for the editor experiment. A leaf owns one mark.
/// An internal node encloses its descendants and can translate all of them by
/// one offset. Registration joins equal-height trees, keeping their height
/// logarithmic. Interleaved or widely dispersed marks can defeat range pruning.
final class PassageIndex {
    enum Placement: Equatable {
        case exact(Range<Int>), changed(Range<Int>), missing
    }

    /// The burst record names the suggestion and its original quotation.
    /// Positions here are UTF-16 offsets in the resulting draft (or in the
    /// cut payload for detached fragments). A nil source denotes new wording.
    struct Checkpoint: Codable, Equatable {
        struct Piece: Codable, Equatable {
            let lower: Int
            let upper: Int
            let source: Int?
        }

        struct Cut: Codable, Equatable {
            let token: String
            let digest: Data
            let length: Int
            let pieces: [Piece]

            static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.token.utf8.elementsEqual(rhs.token.utf8) && lhs.digest == rhs.digest &&
                    lhs.length == rhs.length && lhs.pieces == rhs.pieces
            }
        }

        let live: [Piece]
        let pending: Cut?
    }

    struct Work {
        var marksVisited = 0              // individual marks sent through a splice
        var fragmentsVisited = 0          // input and transferred fragments in those splices
        var indexNodesVisited = 0         // nodes tested for pruning or bulk translation
        var textUTF16BytesRead = 0        // logical payload bytes supplied, outside editor verification
        var textUTF16BytesCopied = 0      // explicitly copied to bounded hash scratch space
        let textUTF16BytesRetained = 0    // only a digest and coordinates survive a callback
    }

    private struct Fragment {
        var live: Range<Int>
        var source: Int?                  // offset in the original mark; nil for a successor

        func part(_ range: Range<Int>, shift: Int = 0) -> Self {
            Self(live: (range.lowerBound + shift)..<(range.upperBound + shift),
                 source: source.map { $0 + range.lowerBound - live.lowerBound })
        }
    }

    private final class Node {
        let id: Int?
        let originalLength: Int
        let height: Int
        weak var parent: Node?
        var children: [Node]
        var bounds: Range<Int>?
        var fragments: [Fragment]
        var pendingShift = 0

        init(id: Int, range: Range<Int>) {
            self.id = id
            originalLength = range.count
            height = 0
            children = []
            bounds = range
            fragments = [Fragment(live: range, source: 0)]
        }

        init(_ left: Node, _ right: Node) {
            id = nil
            originalLength = 0
            height = left.height + 1
            children = [left, right]
            fragments = []
            refreshBounds()
            left.parent = self
            right.parent = self
        }

        func refreshBounds() {
            let left = children[0].bounds, right = children[1].bounds
            if let left, let right {
                bounds = min(left.lowerBound, right.lowerBound)..<max(left.upperBound, right.upperBound)
            } else {
                bounds = left ?? right
            }
        }

        func shift(by amount: Int) {
            guard let old = bounds, amount != 0 else { return }
            bounds = (old.lowerBound + amount)..<(old.upperBound + amount)
            pendingShift += amount
        }

        func pushShift() {
            guard pendingShift != 0 else { return }
            if id != nil {
                fragments = fragments.map { $0.part($0.live, shift: pendingShift) }
            } else {
                for child in children { child.shift(by: pendingShift) }
            }
            pendingShift = 0
        }

        func setFragments(_ value: [Fragment]) {
            fragments = value
            if let first = value.first, let last = value.last {
                bounds = first.live.lowerBound..<last.live.upperBound
            } else {
                bounds = nil
            }
        }
    }

    private typealias FragmentsByID = [Int: [Fragment]]

    /// Only marks individually touched by the forward edit need undo records.
    /// Untouched suffixes receive an equal and opposite translation on undo.
    private struct Change {
        let removed: Range<Int>
        let insertedLength: Int
        var before: FragmentsByID = [:]
        var after: FragmentsByID = [:]
    }

    private struct Transfer {
        let token: String
        let digest: Data
        let length: Int
        let fragments: FragmentsByID
        let group: Int
        var cutIsApplied = true
    }

    private struct Group {
        let id: Int
        var changes: [Change]
    }

    private var leaves = [Int: Node]()
    private var roots: [Node] = []
    private var pending: Transfer?
    private var activeGroup: Group?
    private var history = [Group]()
    private var future = [Group]()
    private var nextGroupID = 0
    private(set) var work = Work()

    func resetWork() { work = Work() }

    /// When opening a piece, all its marks are available together. Group
    /// spatial neighbours even if the author added notes in a different order.
    func loadMarks(_ marks: [(id: Int, range: Range<Int>)]) {
        precondition(leaves.isEmpty)
        for mark in marks.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            register(mark.id, range: mark.range)
        }
    }

    func register(_ id: Int, range: Range<Int>) {
        precondition(leaves[id] == nil && !range.isEmpty)
        var node = Node(id: id, range: range)
        leaves[id] = node
        while let left = roots.last, left.height == node.height {
            roots.removeLast()
            node = Node(left, node)
        }
        roots.append(node)
        guard activeGroup != nil || !history.isEmpty else { return }
        // Capturing a note is outside manuscript undo. Its placement becomes
        // available when redo returns to the revision where it was first marked.
        let birth = Change(removed: 0..<0, insertedLength: 0, before: [id: []],
                           after: [id: [Fragment(live: range, source: 0)]])
        if activeGroup != nil {
            activeGroup!.changes.append(birth)
        } else if !history.isEmpty {
            history[history.count - 1].changes.append(birth)
        }
    }

    func placement(_ id: Int) -> Placement {
        guard let leaf = leaves[id], let first = leaf.fragments.first, let last = leaf.fragments.last else { return .missing }
        let offset = Self.accumulatedShift(of: leaf)
        let range = (first.live.lowerBound + offset)..<(last.live.upperBound + offset)
        if leaf.fragments.count == 1, first.source == 0, first.live.count == leaf.originalLength { return .exact(range) }
        for (a, b) in zip(leaf.fragments, leaf.fragments.dropFirst()) where a.live.upperBound != b.live.lowerBound {
            return .missing
        }
        return .changed(range)
    }

    private static func accumulatedShift(of leaf: Node) -> Int {
        var offset = 0
        var ancestor: Node? = leaf
        while let node = ancestor {
            offset += node.pendingShift
            ancestor = node.parent
        }
        return offset
    }

    func checkpoint(_ id: Int) -> Checkpoint? {
        guard let leaf = leaves[id] else { return nil }
        func pieces(_ fragments: [Fragment], shift: Int) -> [Checkpoint.Piece] {
            fragments.map { .init(lower: $0.live.lowerBound + shift, upper: $0.live.upperBound + shift, source: $0.source) }
        }
        let live = pieces(leaf.fragments, shift: Self.accumulatedShift(of: leaf))
        // Only an applied cut carrying this mark can transfer its fragments
        // after launch. Previous-session undo groups do not survive reopening.
        guard let cut = pending, cut.cutIsApplied, let detached = cut.fragments[id] else {
            return .init(live: live, pending: nil)
        }
        return .init(live: live, pending: .init(token: cut.token, digest: cut.digest, length: cut.length,
                                                pieces: pieces(detached, shift: 0)))
    }

    private enum CheckpointError: Error { case invalid }

    static func restoring(_ checkpoint: Checkpoint, id: Int, originalLength: Int, draft: String) throws -> PassageIndex {
        guard originalLength > 0 else { throw CheckpointError.invalid }
        let text = draft as NSString
        var originalRanges: [Range<Int>] = []
        func fragments(_ pieces: [Checkpoint.Piece], limit: Int, live: Bool) throws -> [Fragment] {
            var end = 0
            return try pieces.map { piece in
                guard piece.lower >= end, piece.upper > piece.lower, piece.upper <= limit else {
                    throw CheckpointError.invalid
                }
                let range = piece.lower..<piece.upper
                if live {
                    for offset in [range.lowerBound, range.upperBound] where offset < text.length {
                        if (0xDC00...0xDFFF).contains(text.character(at: offset)) { throw CheckpointError.invalid }
                    }
                }
                if let source = piece.source {
                    guard source >= 0, source <= originalLength, range.count <= originalLength - source else {
                        throw CheckpointError.invalid
                    }
                    originalRanges.append(source..<(source + range.count))
                }
                end = piece.upper
                return Fragment(live: range, source: piece.source)
            }
        }

        let index = PassageIndex()
        let leaf = Node(id: id, range: 0..<originalLength)
        leaf.setFragments(try fragments(checkpoint.live, limit: text.length, live: true))
        index.leaves[id] = leaf
        index.roots = [leaf]
        if let cut = checkpoint.pending {
            guard !cut.token.isEmpty, cut.digest.count == SHA256.Digest.byteCount, cut.length > 0, !cut.pieces.isEmpty else {
                throw CheckpointError.invalid
            }
            let detached = try fragments(cut.pieces, limit: cut.length, live: false)
            index.pending = Transfer(token: cut.token, digest: cut.digest, length: cut.length,
                                     fragments: [id: detached], group: 0)
        }
        // The same original character cannot be both live and in transit.
        let ordered = originalRanges.sorted { $0.lowerBound < $1.lowerBound }
        for (left, right) in zip(ordered, ordered.dropFirst()) where left.overlaps(right) {
            throw CheckpointError.invalid
        }
        return index
    }

    func replace(_ range: Range<Int>, insertedLength: Int) {
        _ = edit(range, inserting: insertedLength)
    }

    func cut(_ range: Range<Int>, text: String, token: String) {
        precondition(text.utf16.count == range.count && !range.isEmpty && !token.isEmpty)
        work.textUTF16BytesRead += range.count * 2
        work.textUTF16BytesCopied += range.count * 2
        let removed = edit(range, inserting: 0, cutting: true)
        pending = Transfer(token: token, digest: Self.digest(text), length: range.count,
                           fragments: removed, group: activeGroup?.id ?? history.last!.id)
    }

    func paste(at offset: Int, text: String, token: String?) {
        let units = text.utf16
        work.textUTF16BytesRead += units.count * 2
        var carried: FragmentsByID = [:]
        if let cut = pending, cut.cutIsApplied, let token, cut.token.utf8.elementsEqual(token.utf8), cut.length == units.count {
            work.textUTF16BytesCopied += units.count * 2
            if cut.digest == Self.digest(text) { carried = cut.fragments }
        }
        pending = nil
        _ = edit(offset..<offset, inserting: units.count, carried: carried)
    }

    /// Verify a one-use transfer without retaining its plaintext. Fixed-size
    /// blocks also bound temporary storage when the writer cuts an entire draft.
    private static func digest(_ payload: String) -> Data {
        var hash = SHA256()
        var block = [UInt16]()
        block.reserveCapacity(256)
        for unit in payload.utf16 {
            block.append(unit.littleEndian)
            if block.count == 256 {
                block.withUnsafeBytes { hash.update(bufferPointer: $0) }
                block.removeAll(keepingCapacity: true)
            }
        }
        block.withUnsafeBytes { hash.update(bufferPointer: $0) }
        return Data(hash.finalize())
    }

    func beginGroup() {
        precondition(activeGroup == nil)
        nextGroupID += 1
        activeGroup = Group(id: nextGroupID, changes: [])
    }

    func endGroup() {
        guard let group = activeGroup else { preconditionFailure("No group open") }
        activeGroup = nil
        if !group.changes.isEmpty { history.append(group) }
    }

    func undo() {
        guard activeGroup == nil, let group = history.popLast() else { preconditionFailure("No completed undo group") }
        for change in group.changes.reversed() {
            let start = change.removed.lowerBound
            _ = transform(start..<(start + change.insertedLength), inserting: change.removed.count, restoring: change.before)
        }
        // The private pasteboard outlives undo. Its still-unused token can
        // move these fragments again if redo actually removes them again.
        if pending?.group == group.id { pending?.cutIsApplied = false }
        future.append(group)
    }

    func redo() {
        guard activeGroup == nil, let group = future.popLast() else { preconditionFailure("No redo group") }
        for change in group.changes {
            _ = transform(change.removed, inserting: change.insertedLength, restoring: change.after)
        }
        if pending?.group == group.id { pending?.cutIsApplied = true }
        history.append(group)
    }

    private func edit(_ range: Range<Int>, inserting length: Int, carried: FragmentsByID = [:], cutting: Bool = false) -> FragmentsByID {
        let implicit = activeGroup == nil
        if implicit { beginGroup() }
        let (change, transferred) = transform(range, inserting: length, carried: carried, cutting: cutting)
        activeGroup!.changes.append(change)
        if pending?.cutIsApplied == false { pending = nil }
        future.removeAll()
        if implicit { endGroup() }
        return transferred
    }

    private func transform(_ range: Range<Int>, inserting length: Int, carried: FragmentsByID = [:],
                           cutting: Bool = false, restoring: FragmentsByID = [:]) -> (Change, FragmentsByID) {
        // A transferred or restored mark can currently live outside the edit,
        // or be wholly absent. Descend its path even when its bounds miss.
        var forced = Set<ObjectIdentifier>()
        for id in Array(carried.keys) + Array(restoring.keys) {
            var cursor = leaves[id]
            while let node = cursor, forced.insert(ObjectIdentifier(node)).inserted { cursor = node.parent }
        }
        var change = Change(removed: range, insertedLength: length)
        var transferred: FragmentsByID = [:]
        func visit(_ node: Node) {
            work.indexNodesVisited += 1
            if !forced.contains(ObjectIdentifier(node)) {
                guard let bounds = node.bounds, bounds.upperBound > range.lowerBound else { return }
                if bounds.lowerBound >= range.upperBound {
                    node.shift(by: length - range.count)
                    return
                }
            }
            node.pushShift()
            if let id = node.id {
                work.marksVisited += 1
                work.fragmentsVisited += node.fragments.count + (carried[id]?.count ?? 0)
                change.before[id] = node.fragments
                if let stored = restoring[id] {
                    node.setFragments(stored)
                } else {
                    let result = Self.splice(node.fragments, range, length, carried: carried[id] ?? [])
                    node.setFragments(result.kept)
                    if cutting, !result.taken.isEmpty { transferred[id] = result.taken }
                }
                change.after[id] = node.fragments
            } else {
                for child in node.children { visit(child) }
                node.refreshBounds()
            }
        }
        for root in roots { visit(root) }
        return (change, transferred)
    }

    /// Fragments stay in live order. Old offsets survive splits. Interior
    /// insertions and replacements become reviewable successors. A confirmed
    /// transfer may bring original offsets in alongside those successors.
    private static func splice(_ fragments: [Fragment], _ range: Range<Int>, _ length: Int,
                               carried: [Fragment]) -> (kept: [Fragment], taken: [Fragment]) {
        var left: [Fragment] = [], right: [Fragment] = [], taken: [Fragment] = []
        var touchesLeft = false, touchesRight = false
        for f in fragments {
            let r = f.live
            if r.lowerBound < range.lowerBound {
                left.append(f.part(r.lowerBound..<min(r.upperBound, range.lowerBound)))
                touchesLeft = touchesLeft || r.upperBound >= range.lowerBound
            }
            if r.overlaps(range) { taken.append(f.part(r.clamped(to: range), shift: -range.lowerBound)) }
            if r.upperBound > range.upperBound {
                right.append(f.part(max(r.lowerBound, range.upperBound)..<r.upperBound, shift: length - range.count))
                touchesRight = touchesRight || r.lowerBound <= range.upperBound
            }
        }
        let inherits = (touchesLeft && touchesRight) || !taken.isEmpty
        var offset = 0
        for f in carried {
            if inherits, offset < f.live.lowerBound {
                left.append(Fragment(live: (range.lowerBound + offset)..<(range.lowerBound + f.live.lowerBound), source: nil))
            }
            left.append(f.part(f.live, shift: range.lowerBound))
            offset = f.live.upperBound
        }
        if inherits, offset < length {
            left.append(Fragment(live: (range.lowerBound + offset)..<(range.lowerBound + length), source: nil))
        }
        var result: [Fragment] = []
        for f in left + right {
            if let last = result.last, last.live.upperBound == f.live.lowerBound,
               last.source.map({ $0 + last.live.count }) == f.source {
                result[result.count - 1].live = last.live.lowerBound..<f.live.upperBound
            } else {
                result.append(f)
            }
        }
        return (result, taken)
    }
}
