import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A return the pending file holds, at crash recovery** (recorded, not
/// guessed, plan 1 Task 10 fix round 2; the recovery review's I1 and I2).
///
/// Both shapes are made through production: the writer types in Beta and
/// deletes it, unsaved; a burst (B1) carries Beta's words and its removal;
/// during B1's append the writer presses ⌘Z (Beta returns as itself, its
/// change equal to the one B1 carried) and an autosave stamps the file with
/// what B1 has not yet told the mirror.
@MainActor
final class PendingReturnRecoveryTests: XCTestCase {
    private struct Crash: Error {}
    private static let book = "Alpha.\n\nBeta.\n\nGamma."
    private static let typed = "Alpha.\n\nBeta more.\n\nGamma."

    /// Types " more" into Beta and deletes Beta, both unsaved, through the door.
    private func typeThenDeleteBeta(_ c: SyncMac) {
        let at = "Alpha.\n\nBeta".utf16.count
        c.edit([CommittedEdit(range: at..<at, replacement: " more", act: .typing)], to: Self.typed)
        let start = "Alpha.".utf16.count
        c.edit([CommittedEdit(range: start..<(start + "\n\nBeta more.".utf16.count), replacement: "", act: .typing)],
               to: "Alpha.\n\nGamma.")
    }

    /// The writer's ⌘Z of the deletion, through the door.
    private func undoTheDeletion(_ c: SyncMac) {
        let start = "Alpha.".utf16.count
        c.edit([CommittedEdit(range: start..<start, replacement: "\n\nBeta more.", act: .undo)], to: Self.typed)
    }

    private func linesRestoring(_ id: String, in mac: SyncMac) async throws -> [Op] {
        try await OpLogStore(projectURL: mac.dir).load(docId: mac.doc.docId)
            .filter { ($0.restored ?? []).contains(id) }
    }

    /// I1: B1 lands, the crash comes before the mirror learns of it. The
    /// file holds Beta's change (equal to B1's, so the stale filter skips it)
    /// and Beta's mark. The return must survive the crash.
    func test_aReturnDuringTheBurstsAppend_survivesACrashThere() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "return-recovery-i1")
        let c = rig.macs[0]
        let ids = c.page().map(\.id)
        let beta = ids[1]
        typeThenDeleteBeta(c)
        c.doc.burstAppendDidLandForTesting = { [self] in
            self.undoTheDeletion(c)
            XCTAssertTrue(c.doc.pending.returnedIds.contains(beta), "premise: Beta is marked returned")
            try await c.doc.performAutosave()
            throw Crash()
        }
        do { try await c.flush(); XCTFail("premise: the crash") } catch is Crash {}
        try await c.crash()
        XCTAssertEqual(c.page().map { "\($0.id) \($0.text)" },
                       ["\(ids[0]) Alpha.", "\(beta) Beta more.", "\(ids[2]) Gamma."],
                       "Beta is back under its own id, with the words it had")
        let restoring = try await linesRestoring(beta, in: c)
        XCTAssertFalse(restoring.isEmpty, "a line says Beta came back")
        await rig.closeAll()
    }

    /// I2: B1 lands and the re-stamp leaves a file holding only Beta's mark;
    /// B2 writes the mark (`restored: [Beta]`) and lands; the crash comes
    /// before the file is removed. The peer sees Beta back and deletes it.
    /// The stale file must not bring Beta back over that informed deletion.
    func test_aMarkAnOwnLaterLineWrote_isNotWrittenAgain_overAPeersInformedDeletion() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: "return-recovery-i2")
        let (b, c) = (rig.macs[0], rig.macs[1])
        let beta = c.page()[1].id
        typeThenDeleteBeta(c)
        c.doc.burstAppendDidLandForTesting = { [self] in
            self.undoTheDeletion(c)
            try await c.doc.performAutosave()
        }
        try await c.flush()
        let file = c.dir.appendingPathComponent(
            ".maugham/pending/\(c.doc.docId).\(DeviceSlug.make(from: c.device).raw).pending.jsonl")
        let held = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(held["returned"] as? [String], [beta], "premise: the file holds only Beta's mark")
        XCTAssertEqual((held["changes"] as? [Any])?.count, 0, "premise: and no words")
        c.doc.burstAppendDidLandForTesting = { c.die(); throw Crash() }
        do { try await c.flush(); XCTFail("premise: the crash") } catch is Crash {}
        let written = try await linesRestoring(beta, in: c)
        XCTAssertEqual(written.count, 1, "premise: B2 wrote the return")
        // The peer sees Beta back, and deletes it.
        try c.send(to: b)
        try await b.merge()
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", "Beta more.", "Gamma."], "premise: the peer sees the return")
        let start = "Alpha.".utf16.count
        b.edit([CommittedEdit(range: start..<(start + "\n\nBeta more.".utf16.count), replacement: "", act: .typing)],
               to: "Alpha.\n\nGamma.")
        try await b.flush()
        try b.send(to: c)
        try await c.crash()
        XCTAssertEqual(c.page().map(\.text), ["Alpha.", "Gamma."], "the peer's informed deletion stands")
        let after = try await linesRestoring(beta, in: c)
        XCTAssertEqual(after.count, 1, "no recovery line writes Beta's return again")
        let recoveries = try await OpLogStore(projectURL: c.dir).load(docId: c.doc.docId)
            .filter { $0.provenance?.synthesisSource == .pendingRecovery }
        XCTAssertEqual(recoveries.filter { ($0.sequence ?? []).contains(beta) }.count, 0,
                       "nor an order naming Beta over the peer's deletion")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the file is spent")
        try c.send(to: b)
        try await b.merge()
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", "Gamma."], "and on the peer")
        await rig.closeAll()
    }
}
