import XCTest
import MaughamCore
@testable import Maugham

/// **The inbox draws a set of pages as one row** (handwritten pages plan 1,
/// Task 5). `InboxStore.rows` is the value the pane draws from: `entries`
/// grouped by `InboxPageSet` (the one grouping), each set carrying how many of
/// its photographs are on this Mac, recomputed on `refresh` (tripwire 4).
/// These tests read that value, never a mounted view (tripwire 33).
@MainActor
final class InboxPageSetRowsTests: XCTestCase {

    private func project() throws -> (URL, InboxStore) {
        let url = TestTemp.root.appendingPathComponent("inbox-rows-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(".maugham/inbox/images"),
            withIntermediateDirectories: true)
        return (url, InboxStore(projectURL: url, deviceId: "mac"))
    }

    private func seed(_ url: URL, _ entries: [InboxEntry]) async throws {
        let file = url.appendingPathComponent(".maugham/inbox/inbox.seed.jsonl")
        let s = JSONLAppendStore<InboxEntry>(fileURL: file)
        for e in entries { try await s.append(e) }
    }

    private func page(_ i: Int, of n: Int, batch: String = "B1", at t: TimeInterval = 100) -> InboxEntry {
        InboxEntry(id: "\(batch)-p\(i)", createdAt: Date(timeIntervalSince1970: t + Double(i) * 0.001),
                   deviceId: "phone", kind: .image, sourceFilename: "\(batch)-p\(i).jpg",
                   batchId: batch, pageIndex: i, pageCount: n)
    }

    private func land(_ url: URL, _ entry: InboxEntry) throws {
        try Data("page \(entry.id)".utf8).write(
            to: url.appendingPathComponent(".maugham/inbox/images/\(entry.sourceFilename!)"))
    }

    private func pagesRow(_ store: InboxStore) throws -> InboxPagesRow {
        let rows = store.rows.compactMap { row -> InboxPagesRow? in
            if case .pages(let p) = row { return p }
            return nil
        }
        XCTAssertEqual(rows.count, 1)
        return try XCTUnwrap(rows.first)
    }

    /// A set whose every photograph is here: one row, "Pages · 4", its pages
    /// in order, up to four thumbnails, nothing waiting — and it may be filed.
    func test_aWholeArrivedSetIsOneRowThatMayBeFiled() async throws {
        let (url, store) = try project()
        let pages = (0..<5).map { page($0, of: 5) }
        try await seed(url, pages.shuffled() + [InboxEntry(
            id: "solo", createdAt: Date(timeIntervalSince1970: 50), deviceId: "phone", kind: .text,
            inlineText: "a single")])
        for p in pages { try land(url, p) }
        await store.refresh()

        XCTAssertEqual(store.rows.count, 2, "one row for the set, one for the single")
        let row = try pagesRow(store)
        XCTAssertEqual(row.title, "Pages \u{00B7} 5")
        XCTAssertEqual(row.pages.map(\.id), pages.map(\.id), "pages in index order")
        XCTAssertEqual(row.arrived, 5)
        XCTAssertNil(row.arrivalLine, "nothing to say while every page is here")
        XCTAssertEqual(row.thumbnails.map(\.path), pages.prefix(4).compactMap(\.sourceFilename),
                       "a strip of up to four, the first pages")
        XCTAssertNil(row.filingRefusal, "a whole, arrived set may be filed")
        XCTAssertEqual(store.rows.first?.id, "set:B1", "the set sorts where its newest page would")
    }

    /// iCloud lag: every row is here, two photographs are not. The row says
    /// "2 of 4 arrived" and refuses filing with the reason.
    func test_aSetWaitingOnPhotographsSaysHowManyArrivedAndMayNotBeFiled() async throws {
        let (url, store) = try project()
        let pages = (0..<4).map { page($0, of: 4) }
        try await seed(url, pages)
        try land(url, pages[0]); try land(url, pages[3])
        await store.refresh()

        let row = try pagesRow(store)
        XCTAssertEqual(row.arrived, 2)
        XCTAssertEqual(row.arrivalLine, "2 of 4 arrived")
        XCTAssertEqual(row.filingRefusal, "2 pages haven\u{2019}t arrived from iCloud yet.")

        // The photographs land; the next refresh says so.
        try land(url, pages[1]); try land(url, pages[2])
        await store.refresh()
        let after = try pagesRow(store)
        XCTAssertNil(after.arrivalLine)
        XCTAssertNil(after.filingRefusal)
    }

    /// A page no longer in the inbox (trashed here): the set is incomplete,
    /// says which page, and may not be filed even though the rest arrived.
    /// Disable experiment: answer nil from `filingRefusal` for an incomplete
    /// set and this fails.
    func test_aSetMissingAPageMayNotBeFiled() async throws {
        let (url, store) = try project()
        let pages = (0..<3).map { page($0, of: 3) }
        try await seed(url, pages)
        for p in pages { try land(url, p) }
        await store.refresh()
        try await store.trashThrowing(id: pages[1].id)

        let row = try pagesRow(store)
        XCTAssertEqual(row.pages.map(\.id), [pages[0].id, pages[2].id])
        XCTAssertEqual(row.arrivalLine, "2 of 3 arrived")
        XCTAssertEqual(row.filingRefusal, "Page 2 isn\u{2019}t in the inbox any more.")
    }

    /// A photograph with no batch fields is today's single row, unchanged.
    func test_aSinglePhotographIsItsOwnRow() async throws {
        let (url, store) = try project()
        let photo = InboxEntry(id: "one", createdAt: Date(timeIntervalSince1970: 10),
                               deviceId: "phone", kind: .image, sourceFilename: "one.jpg")
        try await seed(url, [photo])
        await store.refresh()
        XCTAssertEqual(store.rows, [.single(store.entries[0])])
        XCTAssertEqual(store.rows.first?.id, "single:one")
    }

    /// Trash every page: one write flips the whole set, and the row is gone.
    func test_trashingASetTrashesEveryPage() async throws {
        let (url, store) = try project()
        let pages = (0..<3).map { page($0, of: 3) }
        try await seed(url, pages)
        await store.refresh()
        try await store.trashThrowing(ids: pages.map(\.id))
        XCTAssertTrue(store.rows.isEmpty)
        XCTAssertEqual(Set(store.trashedEntries.map(\.id)), Set(pages.map(\.id)))
    }
}
