import Foundation

/// **A rule-5 line's `arranged_from`, as the line carries it** (plan 2a
/// Task 6 fix round 1, E): the order the line's `sequence` was arranged from,
/// written as its difference from that `sequence`, so a line that moved one
/// paragraph in a long chapter carries a few ids, not the chapter's order.
///
/// - `drop`: the ids of the line's `sequence` the base lacks (in its order).
/// - `put`: every base id off one longest common subsequence of the base and
///   the `sequence` less `drop` (a paragraph moved, or taken out, since the
///   base), in base order, each with the base id before it (`after`; nil:
///   the base's first).
/// - `full`: the base itself, written instead where the difference cannot
///   reconstruct it exactly (an id twice in the base or the `sequence`).
///   Never an approximate base.
///
/// Expanded (`expanded(against:)`) only where the fold asks a line for its
/// base, so the mirror holds the difference, never the expanded order. The
/// expansion: the `sequence` less `drop` and less the `put` ids, then each
/// `put` id right after its `after`, in order; exact, because each id has
/// one predecessor in the base and the ids are inserted in base order.
/// `encoding(_:against:)` checks the round trip and writes `full` where it
/// fails.
public struct ArrangedBase: Codable, Equatable, Sendable {
    /// A base id off the common subsequence, and the base id before it.
    public struct Put: Codable, Equatable, Sendable {
        public let id: String
        public let after: String?

        public init(id: String, after: String?) {
            self.id = id
            self.after = after
        }

        /// Written as `[id, after]`, `after` null at the base's front.
        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            id = try c.decode(String.self)
            after = try c.decodeNil() ? nil : c.decode(String.self)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.unkeyedContainer()
            try c.encode(id)
            if let after { try c.encode(after) } else { try c.encodeNil() }
        }
    }

    public let drop: [String]?
    public let put: [Put]?
    public let full: [String]?

    public init(drop: [String]? = nil, put: [Put]? = nil, full: [String]? = nil) {
        self.drop = drop
        self.put = put
        self.full = full
    }

    /// Whether this record carries the whole base (the exact-or-full
    /// fallback) rather than a difference.
    public var isFull: Bool { full != nil }

    /// The record for `base` on a line whose order is `sequence` (nil: the
    /// line carries none, so every base id is put). Deterministic.
    public static func encoding(_ base: [String], against sequence: [String]?) -> ArrangedBase {
        let line = sequence ?? []
        var position: [String: Int] = [:]
        position.reserveCapacity(base.count)
        for (i, id) in base.enumerated() where position.updateValue(i, forKey: id) != nil {
            return ArrangedBase(full: base)
        }
        guard Set(line).count == line.count else { return ArrangedBase(full: base) }
        let drop = line.filter { position[$0] == nil }
        let kept = line.compactMap { position[$0] }
        let onRun = longestIncreasingRun(kept)
        var put: [Put] = []
        for (i, id) in base.enumerated() where !onRun.contains(i) {
            put.append(Put(id: id, after: i > 0 ? base[i - 1] : nil))
        }
        let record = ArrangedBase(drop: drop.isEmpty ? nil : drop, put: put.isEmpty ? nil : put)
        return record.expanded(against: sequence) == base ? record : ArrangedBase(full: base)
    }

    /// The base this record names on a line whose order is `sequence`.
    /// O(sequence + put); a line whose order is its base (no difference)
    /// answers its order without a pass.
    public func expanded(against sequence: [String]?) -> [String] {
        if let full { return full }
        let line = sequence ?? []
        let put = self.put ?? [], drop = self.drop ?? []
        if put.isEmpty && drop.isEmpty { return line }
        var front: String?
        var next: [String: String] = [:]
        for p in put {
            if let after = p.after { next[after] = p.id } else { front = p.id }
        }
        if drop.count + put.count <= Self.fewIds {
            return fewExpanded(line, drop: drop, put: put, front: front, next: next)
        }
        let out = Set(drop).union(put.map(\.id))
        var base: [String] = []
        base.reserveCapacity(line.count + put.count)
        // A record no build writes (a cycle of `after`s) ends: at most one
        // id is put per `put` entry.
        var budget = put.count
        func emit(from id: String?) {
            var at = id
            while let id = at, budget > 0 {
                base.append(id)
                budget -= 1
                at = next[id]
            }
        }
        emit(from: front)
        for id in line where !out.contains(id) {
            base.append(id)
            if !next.isEmpty { emit(from: next[id]) }
        }
        return base
    }

    /// At most this many ids dropped and put: the expansion finds them by
    /// comparing, not hashing, each id of the line (a long chapter's line
    /// that moved or added a paragraph or two: the common case).
    static let fewIds = 16

    /// `expanded(against:)` for a few ids: the line less the ids found in
    /// it, then each chain of put ids after the id it follows. The same
    /// answer as the general walk, in comparisons of short ids and copies.
    private func fewExpanded(_ line: [String], drop: [String], put: [Put],
                             front: String?, next: [String: String]) -> [String] {
        var cut = (drop + put.map(\.id)).compactMap { line.firstIndex(of: $0) }
        cut.sort()
        var core: [String] = []
        core.reserveCapacity(line.count + put.count)
        var lo = 0
        for c in cut where c >= lo {
            core.append(contentsOf: line[lo..<c])
            lo = c + 1
        }
        if lo < line.count { core.append(contentsOf: line[lo...]) }
        let putIds = Set(put.map(\.id))
        var budget = put.count
        func chain(from id: String?) -> [String] {
            var out: [String] = [], at = id
            while let id = at, budget > 0 {
                out.append(id)
                budget -= 1
                at = next[id]
            }
            return out
        }
        // Each chain hangs off an id of the line that is not put.
        var hung: [(at: Int, ids: [String])] = []
        for p in put {
            guard let after = p.after, !putIds.contains(after), let i = core.firstIndex(of: after) else { continue }
            hung.append((i, chain(from: p.id)))
        }
        for h in hung.sorted(by: { $0.at > $1.at }) { core.insert(contentsOf: h.ids, at: h.at + 1) }
        if front != nil { core.insert(contentsOf: chain(from: front), at: 0) }
        return core
    }

    /// The indices into `positions` of one longest strictly increasing run,
    /// as the positions they hold (patience sorting, O(n log n)); the
    /// earliest-ending run on ties, so the record is deterministic.
    private static func longestIncreasingRun(_ positions: [Int]) -> Set<Int> {
        var tails: [Int] = []          // index into positions of each length's best tail
        var parent = Array(repeating: -1, count: positions.count)
        for (i, p) in positions.enumerated() {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if positions[tails[mid]] < p { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { parent[i] = tails[lo - 1] }
            if lo == tails.count { tails.append(i) } else { tails[lo] = i }
        }
        var run: Set<Int> = []
        var at = tails.last ?? -1
        while at >= 0 {
            run.insert(positions[at])
            at = parent[at]
        }
        return run
    }
}
