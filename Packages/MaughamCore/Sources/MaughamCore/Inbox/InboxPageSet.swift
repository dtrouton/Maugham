import Foundation

/// The one grouping of inbox entries into rows: a set of handwritten pages
/// (`InboxEntry.batchId`/`pageIndex`/`pageCount`) draws as one row, anything
/// else as itself (tripwire 19). Pure: it asks nothing of the disk. Whether a
/// page's file has arrived is the Mac's second question, asked by `InboxStore`.
///
/// Only `.new` entries are drawn. A set is complete when every index
/// `0..<expected` has a `.new` image entry. An entry with a `batchId` but a nil
/// or out-of-range `pageIndex`, or that is not an image, is a single. Of two
/// entries claiming one index the newest `writtenAt` (else `createdAt`) wins;
/// the other is a single. Rows are newest first; a set sorts where its newest
/// page would.
public enum InboxPageSet {
    public struct PageSet: Equatable, Sendable {
        public let batchId: String
        /// The pages present, in `pageIndex` order.
        public let pages: [InboxEntry]
        /// The sitting's `pageCount`.
        public let expected: Int
        /// Indices in `0..<expected` with no `.new` page, ascending.
        public let missing: [Int]
        public var isComplete: Bool { missing.isEmpty }
        /// When the set's newest page was made; where the row sorts.
        public var sortDate: Date { pages.map(\.createdAt).max() ?? .distantPast }

        /// **One photograph as a set of one page** (Transcribe… on a single
        /// photo row, handwritten pages plan 2 D12): keyed by the entry's own
        /// id, whole, nothing missing. Never a row: `rows(from:)` draws it
        /// as the single it is.
        public static func ofOne(_ entry: InboxEntry) -> PageSet {
            PageSet(batchId: entry.id, pages: [entry], expected: 1, missing: [])
        }
    }

    public enum Row: Equatable, Sendable {
        case single(InboxEntry)
        case set(PageSet)

        /// Stable row identity: `single:<entry id>` or `set:<batch id>`.
        public var id: String {
            switch self {
            case .single(let e): return "single:\(e.id)"
            case .set(let s): return "set:\(s.batchId)"
            }
        }
        var sortDate: Date {
            switch self {
            case .single(let e): return e.createdAt
            case .set(let s): return s.sortDate
            }
        }
    }

    public static func rows(from entries: [InboxEntry]) -> [Row] {
        func stamp(_ e: InboxEntry) -> Date { e.writtenAt ?? e.createdAt }
        // Newer beats older; the id breaks an exact tie so the answer is stable.
        func wins(_ a: InboxEntry, over b: InboxEntry) -> Bool {
            (stamp(a), a.id) > (stamp(b), b.id)
        }

        var singles: [InboxEntry] = []
        var byBatch: [String: [Int: InboxEntry]] = [:]
        var countOf: [String: Int] = [:]

        for e in entries where e.status == .new {
            guard e.kind == .image, let batch = e.batchId,
                  let idx = e.pageIndex, let count = e.pageCount,
                  count > 0, (0..<count).contains(idx) else {
                singles.append(e)
                continue
            }
            countOf[batch] = max(countOf[batch] ?? 0, count)
            if let held = byBatch[batch]?[idx] {
                if wins(e, over: held) {
                    singles.append(held)
                    byBatch[batch]?[idx] = e
                } else {
                    singles.append(e)
                }
            } else {
                byBatch[batch, default: [:]][idx] = e
            }
        }

        var rows = singles.map(Row.single)
        for (batch, pages) in byBatch {
            let expected = countOf[batch] ?? 0
            let present = pages.filter { $0.key < expected }
            // A member whose own count disagrees and now sits past `expected`
            // cannot happen (expected is the max); kept for safety.
            let ordered = present.keys.sorted().compactMap { present[$0] }
            let missing = (0..<expected).filter { present[$0] == nil }
            rows.append(.set(PageSet(batchId: batch, pages: ordered,
                                     expected: expected, missing: missing)))
        }
        return rows.sorted {
            if $0.sortDate != $1.sortDate { return $0.sortDate > $1.sortDate }
            return $0.id < $1.id
        }
    }
}
