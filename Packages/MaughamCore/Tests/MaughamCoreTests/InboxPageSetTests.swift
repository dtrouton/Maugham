import XCTest
@testable import MaughamCore

/// The wire fields of a handwritten-pages set and the one grouping function
/// both the Mac's inbox and any future reader share (tripwire 19).
final class InboxPageSetTests: XCTestCase {

    private func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = JSONLAppendStore<InboxEntry>.dateDecoding
        return d
    }

    private func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = JSONLAppendStore<InboxEntry>.dateEncoding
        return e
    }

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func page(_ id: String, batch: String? = "B1", index: Int?, count: Int? = 3,
                      at offset: TimeInterval = 0, written: TimeInterval? = nil,
                      status: InboxEntry.Status = .new,
                      kind: InboxEntry.Kind = .image) -> InboxEntry {
        InboxEntry(id: id, createdAt: t0.addingTimeInterval(offset),
                   writtenAt: t0.addingTimeInterval(written ?? offset),
                   deviceId: "d", kind: kind, sourceFilename: "\(id).jpg",
                   status: status, batchId: batch, pageIndex: index, pageCount: count)
    }

    private func single(_ id: String, at offset: TimeInterval) -> InboxEntry {
        InboxEntry(id: id, createdAt: t0.addingTimeInterval(offset), deviceId: "d",
                   kind: .image, sourceFilename: "\(id).jpg")
    }

    // MARK: wire

    func test_rowWithoutBatchKeys_decodesAllThreeNil() throws {
        let json = #"{"id":"x","created_at":"2026-01-01T00:00:00Z","device_id":"d","kind":"image","transcription_state":"none","status":"new"}"#
        let e = try decoder().decode(InboxEntry.self, from: Data(json.utf8))
        XCTAssertNil(e.batchId)
        XCTAssertNil(e.pageIndex)
        XCTAssertNil(e.pageCount)
    }

    func test_batchFieldsSurviveEncodeDecode_underSnakeCaseKeys() throws {
        let e = page("a", index: 1, count: 6)
        let data = try encoder().encode(e)
        let wire = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(wire.contains(#""batch_id":"B1""#))
        XCTAssertTrue(wire.contains(#""page_index":1"#))
        XCTAssertTrue(wire.contains(#""page_count":6"#))
        let back = try decoder().decode(InboxEntry.self, from: data)
        XCTAssertEqual(back, e)
    }

    func test_plainEntryWritesNoBatchKeys() throws {
        let wire = String(decoding: try encoder().encode(single("a", at: 0)), as: UTF8.self)
        XCTAssertFalse(wire.contains("batch_id"))
        XCTAssertFalse(wire.contains("page_index"))
        XCTAssertFalse(wire.contains("page_count"))
    }

    // MARK: grouping

    func test_completeSet_inShuffledArrivalOrder_isOneSetInIndexOrder() {
        let rows = InboxPageSet.rows(from: [
            page("c", index: 2), page("a", index: 0), page("b", index: 1)])
        XCTAssertEqual(rows.count, 1)
        guard case .set(let s) = rows[0] else { return XCTFail("expected a set") }
        XCTAssertEqual(s.pages.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(s.expected, 3)
        XCTAssertEqual(s.missing, [])
        XCTAssertTrue(s.isComplete)
        XCTAssertEqual(s.batchId, "B1")
    }

    /// Transcribe… on a single photo row files a notebook of one page.
    func test_onePhotograph_isAWholeSetOfOnePage_keyedByItsOwnId() {
        let photo = single("p", at: 0)
        let set = InboxPageSet.PageSet.ofOne(photo)
        XCTAssertEqual(set.batchId, "p")
        XCTAssertEqual(set.pages.map(\.id), ["p"])
        XCTAssertEqual(set.expected, 1)
        XCTAssertTrue(set.isComplete)
    }

    func test_setMissingItsMiddlePage_saysWhichAndIsIncomplete() {
        let rows = InboxPageSet.rows(from: [page("a", index: 0), page("c", index: 2)])
        guard case .set(let s) = rows[0] else { return XCTFail("expected a set") }
        XCTAssertEqual(s.pages.map(\.id), ["a", "c"])
        XCTAssertEqual(s.missing, [1])
        XCTAssertFalse(s.isComplete)
    }

    func test_nilPageIndex_isDrawnAsASingle() {
        let rows = InboxPageSet.rows(from: [page("a", index: nil), page("b", index: 0, count: 2)])
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.contains { if case .single(let e) = $0 { return e.id == "a" } else { return false } })
    }

    func test_outOfRangeIndex_isDrawnAsASingle_notAMissingPage() {
        let rows = InboxPageSet.rows(from: [
            page("a", index: 0, count: 2), page("b", index: 1, count: 2), page("z", index: 5, count: 2)])
        let sets = rows.compactMap { r -> InboxPageSet.PageSet? in if case .set(let s) = r { return s } else { return nil } }
        XCTAssertEqual(sets.count, 1)
        XCTAssertEqual(sets[0].pages.map(\.id), ["a", "b"])
        XCTAssertTrue(sets[0].isComplete)
        XCTAssertTrue(rows.contains { if case .single(let e) = $0 { return e.id == "z" } else { return false } })
        // Negative index too.
        let neg = InboxPageSet.rows(from: [page("n", index: -1, count: 2)])
        guard case .single = neg[0] else { return XCTFail("negative index must be single") }
    }

    func test_duplicatedIndex_newestWrittenAtWins_otherIsSingle() {
        let rows = InboxPageSet.rows(from: [
            page("old", index: 0, count: 2, written: 1),
            page("new", index: 0, count: 2, written: 9),
            page("b", index: 1, count: 2)])
        let set = rows.compactMap { r -> InboxPageSet.PageSet? in if case .set(let s) = r { return s } else { return nil } }
        XCTAssertEqual(set.first?.pages.map(\.id), ["new", "b"])
        XCTAssertTrue(rows.contains { if case .single(let e) = $0 { return e.id == "old" } else { return false } })
    }

    func test_nonImageEntryWithBatchId_isASingle() {
        let rows = InboxPageSet.rows(from: [page("t", index: 0, count: 1, kind: .text)])
        guard case .single = rows[0] else { return XCTFail("a text entry is never a page") }
    }

    func test_twoSetsInterleavedWithSingles_stayApart() {
        let rows = InboxPageSet.rows(from: [
            page("a0", batch: "A", index: 0, count: 2, at: 10),
            single("s1", at: 20),
            page("b0", batch: "B", index: 0, count: 2, at: 30),
            page("a1", batch: "A", index: 1, count: 2, at: 40),
            single("s2", at: 50),
            page("b1", batch: "B", index: 1, count: 2, at: 60)])
        XCTAssertEqual(rows.count, 4)
        let sets = rows.compactMap { r -> InboxPageSet.PageSet? in if case .set(let s) = r { return s } else { return nil } }
        XCTAssertEqual(Set(sets.map(\.batchId)), ["A", "B"])
        for s in sets { XCTAssertTrue(s.isComplete); XCTAssertEqual(s.pages.count, 2) }
    }

    func test_aTrashedOrPromotedPage_isNotComplete_andSaysWhich() {
        for gone in [InboxEntry.Status.trashed, .promoted] {
            let rows = InboxPageSet.rows(from: [
                page("a", index: 0), page("b", index: 1, status: gone), page("c", index: 2)])
            XCTAssertEqual(rows.count, 1)
            guard case .set(let s) = rows[0] else { return XCTFail("expected a set") }
            XCTAssertEqual(s.pages.map(\.id), ["a", "c"])
            XCTAssertEqual(s.missing, [1])
            XCTAssertFalse(s.isComplete)
        }
    }

    func test_aNonNewSingle_isNotDrawn() {
        var e = single("gone", at: 0); e.status = .trashed
        XCTAssertTrue(InboxPageSet.rows(from: [e]).isEmpty)
    }

    // MARK: ordering

    func test_aSetSortsWhereItsNewestPageWould_newestFirst() {
        let rows = InboxPageSet.rows(from: [
            page("a0", batch: "A", index: 0, count: 2, at: 10),
            single("mid", at: 50),
            page("a1", batch: "A", index: 1, count: 2, at: 90),
            single("old", at: 5)])
        XCTAssertEqual(rows.map { $0.id }, ["set:A", "single:mid", "single:old"])
    }
}
