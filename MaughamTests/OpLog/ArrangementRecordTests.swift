import XCTest
@testable import MaughamCore
@testable import Maugham

/// **Every typing burst that carries an order says what it was arranged
/// from** (recorded, not guessed, plan 2a Task 6; design part 6, D5): the
/// order the writer started from (`Document.orderTakenIn`, or the order a
/// merge saved while the writer's unsaved move was kept). So a move on one
/// Mac and an addition on the other both stand, whichever line is newer
/// (the addition after the paragraph it was typed after, wherever that
/// moved);
/// two moves of one chapter while apart collide (the newer stands, an
/// `OrderCollision` holds the other on both Macs). Through the door.
@MainActor
final class ArrangementRecordTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    private var rigs: [SyncRig] = []

    override func tearDown() async throws {
        for rig in rigs { await rig.closeAll() }
        rigs = []
    }

    private static let book = "One.\n\nTwo.\n\nThree."

    private func rig(_ prefix: String) async throws -> SyncRig {
        let rig = try await SyncRig.book(Self.book, prefix: prefix)
        rigs.append(rig)
        return rig
    }

    private func ops(_ mac: SyncMac) async throws -> [Op] {
        try await OpLogStore(projectURL: mac.dir).load(docId: mac.doc.docId)
    }

    /// Cut "Three." from the end and paste it at the top.
    private func moveThreeUp(_ mac: SyncMac) {
        let end = Self.book.utf16.count, start = "One.\n\nTwo.".utf16.count
        mac.edit([CommittedEdit(range: start..<end, replacement: "", act: .cut(token: "up"))], to: "One.\n\nTwo.")
        mac.edit([CommittedEdit(range: 0..<0, replacement: "Three.\n\n", act: .paste(token: "up"))],
                 to: "Three.\n\nOne.\n\nTwo.")
    }

    /// Cut "One." from the top and paste it at the end.
    private func moveOneDown(_ mac: SyncMac) {
        mac.edit([CommittedEdit(range: 0..<"One.\n\n".utf16.count, replacement: "", act: .cut(token: "down"))],
                 to: "Two.\n\nThree.")
        let end = "Two.\n\nThree.".utf16.count
        mac.edit([CommittedEdit(range: end..<end, replacement: "\n\nOne.", act: .paste(token: "down"))],
                 to: "Two.\n\nThree.\n\nOne.")
    }

    /// "Four." typed at the end.
    private func addFour(_ mac: SyncMac) {
        let end = mac.doc.displayText.utf16.count
        mac.edit([CommittedEdit(range: end..<end, replacement: "\n\nFour.", act: .typing)],
                 to: mac.doc.displayText + "\n\nFour.")
    }

    func test_aMoveAndTheOtherMacsUnseenAdditionBothStand_eitherOrder() async throws {
        for aFirst in [true, false] {
            let rig = try await rig("arranged-add-\(aFirst)")
            let a = rig.macs[0], b = rig.macs[1]
            let ids = a.page().map(\.id)
            if aFirst { moveThreeUp(a); try await a.flush() }
            addFour(b)
            try await b.flush()
            if !aFirst { moveThreeUp(a); try await a.flush() }
            let all = try await ops(a)
            let line = try XCTUnwrap(all.last { $0.device == a.device && $0.sequence != nil })
            XCTAssertEqual(line.arrangedFrom, ids, "A first \(aFirst): the order A started from")
            try await rig.settle()
            for mac in [a, b] {
                XCTAssertEqual(mac.page().map(\.text), ["Three.", "Four.", "One.", "Two."],
                               "\(mac.device), A first \(aFirst): the move and the addition both stand")
                let cold = try await mac.logged()
                XCTAssertEqual(cold, "Three.\n\nFour.\n\nOne.\n\nTwo.", "\(mac.device): cold")
            }
        }
    }

    func test_twoMovesWhileApartCollide_theNewerStandsAndTheOtherIsHeld() async throws {
        for aFirst in [true, false] {
            let rig = try await rig("arranged-collide-\(aFirst)")
            let a = rig.macs[0], b = rig.macs[1]
            if aFirst { moveThreeUp(a); try await a.flush() }
            moveOneDown(b)
            try await b.flush()
            if !aFirst { moveThreeUp(a); try await a.flush() }
            try await rig.settle()
            let newer = aFirst ? ["Two.", "Three.", "One."] : ["Three.", "One.", "Two."]
            for mac in [a, b] {
                XCTAssertEqual(mac.page().map(\.text), newer, "\(mac.device), A first \(aFirst): the newer stands")
                let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
                XCTAssertEqual(state.orderCollisions.count, 1, "\(mac.device), A first \(aFirst): the other is held")
            }
        }
    }

    /// Carry (a): A's unsaved move is kept over a merge that brings B's
    /// addition; A's line says it started from the order A saw, not the
    /// merged one (which never stood on A's screen).
    func test_aMergeKeepingTheWritersUnsavedMoveLeavesTheirLinesBaseTheOrderTheySaw() async throws {
        let rig = try await rig("arranged-merge")
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.page().map(\.id)
        moveThreeUp(a)
        addFour(b)
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.page().map(\.text), ["Three.", "Four.", "One.", "Two."], "premise: the move kept")
        try await a.flush()
        let all = try await ops(a)
        let line = try XCTUnwrap(all.last { $0.device == a.device && $0.sequence != nil })
        XCTAssertEqual(line.arrangedFrom, ids, "the order A saw when it moved Three.")
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["Three.", "Four.", "One.", "Two."], mac.device)
        }
    }

    /// A deletes "Two." and saves; B, unseen, moves "Three." up; A's ⌘Z
    /// brings "Two." back and saves, and B's line may arrive AFTER that
    /// save. Either line may sort last: both stand, no note (review I1, I3).
    func test_aSavedReturnAndAPeersUnseenMoveBothStand_eitherOrder() async throws {
        for bFirst in [true, false] {
            let rig = try await rig("arranged-return-\(bFirst)")
            let a = rig.macs[0], b = rig.macs[1]
            let start = "One.".utf16.count
            a.edit([CommittedEdit(range: start..<(start + "\n\nTwo.".utf16.count), replacement: "", act: .typing)],
                   to: "One.\n\nThree.")
            try await a.flush()
            if bFirst { moveThreeUp(b); try await b.flush() }
            a.edit([CommittedEdit(range: start..<start, replacement: "\n\nTwo.", act: .undo)], to: Self.book)
            XCTAssertNotNil(a.doc.lastIdentityOutcome, "premise: the door chose")
            try await a.flush()
            if !bFirst { moveThreeUp(b); try await b.flush() }
            try await rig.settle()
            for mac in [a, b] {
                XCTAssertEqual(mac.page().map(\.text), ["Three.", "One.", "Two."],
                               "\(mac.device), B first \(bFirst): the return and the move both stand")
                let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
                XCTAssertEqual(state.orderCollisions, [], "\(mac.device), B first \(bFirst): nothing to tell")
                let cold = try await mac.logged()
                XCTAssertEqual(cold, "Three.\n\nOne.\n\nTwo.", "\(mac.device): cold")
            }
        }
    }

    /// A cuts "Two." and saves, then pastes it after "Three." and saves: a
    /// move. B, unseen, moves "Three." up. The newer stands on both Macs
    /// and the other is held as an `OrderCollision` (review I1).
    func test_aPasteElsewhereAcrossASaveAgainstAPeersMove_theNewerStandsAndIsTold() async throws {
        for bFirst in [true, false] {
            let rig = try await rig("arranged-paste-\(bFirst)")
            let a = rig.macs[0], b = rig.macs[1]
            let start = "One.\n\n".utf16.count
            a.edit([CommittedEdit(range: start..<(start + "Two.\n\n".utf16.count), replacement: "",
                                  act: .cut(token: "two"))], to: "One.\n\nThree.")
            try await a.flush()
            if bFirst { moveThreeUp(b); try await b.flush() }
            let end = "One.\n\nThree.".utf16.count
            a.edit([CommittedEdit(range: end..<end, replacement: "\n\nTwo.", act: .paste(token: "two"))],
                   to: "One.\n\nThree.\n\nTwo.")
            XCTAssertNotNil(a.doc.lastIdentityOutcome, "premise: the door chose")
            try await a.flush()
            if !bFirst { moveThreeUp(b); try await b.flush() }
            try await rig.settle()
            let newer = bFirst ? ["One.", "Three.", "Two."] : ["Three.", "One.", "Two."]
            for mac in [a, b] {
                XCTAssertEqual(mac.page().map(\.text), newer, "\(mac.device), B first \(bFirst): the newer stands")
                let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
                XCTAssertEqual(state.orderCollisions.count, 1, "\(mac.device), B first \(bFirst): the other is told")
            }
        }
    }

    func test_aCrashBeforeTheFlushRecoversTheMoveWithItsBase() async throws {
        let rig = try await rig("arranged-crash")
        let a = rig.macs[0]
        let ids = a.page().map(\.id)
        moveThreeUp(a)
        try await a.doc.performAutosave()
        try await a.crash()
        XCTAssertEqual(a.page().map(\.text), ["Three.", "One.", "Two."])
        let all = try await ops(a)
        let recovered = try XCTUnwrap(all.last { $0.provenance?.synthesisSource == .pendingRecovery })
        XCTAssertEqual(recovered.arrangedFrom, ids, "from the file's taken")
    }

    /// Carry (f): a revert and its ⌘Z write no `arrangedFrom` (a restore
    /// puts an order back absolutely, it does not rearrange one).
    func test_aRevertAndItsUndoWriteNoArrangedFrom() async throws {
        let rig = try await rig("arranged-revert")
        let a = rig.macs[0]
        try await a.flush()
        let checkpointAt = try XCTUnwrap(a.doc.opLogSnapshot.last?.opId)
        moveThreeUp(a)
        try await a.flush()
        let um = UndoManager()
        _ = try await a.doc.revertToCheckpointUndoable(pointer: checkpointAt, checkpointId: "ckpt", undoManager: um)
        um.undo(); await a.doc.awaitPendingUndoWork()
        let restores = a.doc.opLogSnapshot.filter { $0.kind == .checkpointRestore }
        XCTAssertFalse(restores.isEmpty, "premise: the revert and its undo wrote")
        XCTAssertTrue(restores.allSatisfy { $0.arrangedFrom == nil })
    }
}
