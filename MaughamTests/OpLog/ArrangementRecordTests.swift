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

    /// Re-review N1: A deletes "Two." and saves; B, unseen, moves "Two."
    /// itself to the top; A's ⌘Z brings it back and saves. Either line may
    /// sort last: B's move stands on both Macs and cold, no note.
    func test_aReturnOfTheParagraphAPeerMovedKeepsThePeersMove_eitherOrder() async throws {
        for bFirst in [true, false] {
            let rig = try await rig("arranged-return-moved-\(bFirst)")
            let a = rig.macs[0], b = rig.macs[1]
            let start = "One.".utf16.count
            a.edit([CommittedEdit(range: start..<(start + "\n\nTwo.".utf16.count), replacement: "", act: .typing)],
                   to: "One.\n\nThree.")
            try await a.flush()
            func moveTwoUp() async throws {
                let from = "One.\n\n".utf16.count
                b.edit([CommittedEdit(range: from..<(from + "Two.\n\n".utf16.count), replacement: "",
                                      act: .cut(token: "two"))], to: "One.\n\nThree.")
                b.edit([CommittedEdit(range: 0..<0, replacement: "Two.\n\n", act: .paste(token: "two"))],
                       to: "Two.\n\nOne.\n\nThree.")
                try await b.flush()
            }
            if bFirst { try await moveTwoUp() }
            a.edit([CommittedEdit(range: start..<start, replacement: "\n\nTwo.", act: .undo)], to: Self.book)
            XCTAssertNotNil(a.doc.lastIdentityOutcome, "premise: the door chose")
            try await a.flush()
            if !bFirst { try await moveTwoUp() }
            try await rig.settle()
            for mac in [a, b] {
                XCTAssertEqual(mac.page().map(\.text), ["Two.", "One.", "Three."],
                               "\(mac.device), B first \(bFirst): B's move stands")
                let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
                XCTAssertEqual(state.orderCollisions, [], "\(mac.device), B first \(bFirst)")
                let cold = try await mac.logged()
                XCTAssertEqual(cold, "Two.\n\nOne.\n\nThree.", "\(mac.device), B first \(bFirst): cold")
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

    /// Review I2: A types "Four." after "Three.", autosaves and dies before
    /// the flush. B moves "Three." up; C, having seen B's move, moves "One."
    /// to the end, sorting after B. Both reach A's folder; A opens again.
    /// The stale file only added, so its recovered line is a placement: its
    /// base is the order the log derives (not the file's `taken`, which
    /// would make it a rearrangement A never made, standing over C's move
    /// with a note). C's move stands, no note, on every Mac and cold.
    func test_aStaleFilesRecoveryThatOnlyAddedIsAPlacement() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 3, prefix: "arranged-stale-recovery")
        rigs.append(rig)
        let a = rig.macs[0], b = rig.macs[1], c = rig.macs[2]
        addFour(a)
        try await a.doc.performAutosave()
        moveThreeUp(b)
        try await b.flush()
        try b.send(to: c)
        try await c.merge()
        XCTAssertEqual(c.page().map(\.text), ["Three.", "One.", "Two."], "premise: C saw B's move")
        c.edit([CommittedEdit(range: "Three.\n\n".utf16.count..<"Three.\n\nOne.\n\n".utf16.count, replacement: "",
                              act: .cut(token: "one"))], to: "Three.\n\nTwo.")
        let end = "Three.\n\nTwo.".utf16.count
        c.edit([CommittedEdit(range: end..<end, replacement: "\n\nOne.", act: .paste(token: "one"))],
               to: "Three.\n\nTwo.\n\nOne.")
        try await c.flush()
        try b.send(to: a)
        try c.send(to: a)
        let derived = Deriver.deriveWithSequenceFallback(ops: try await ops(a)).sequence
        try await a.crash()
        let all = try await ops(a)
        let recovered = try XCTUnwrap(all.last { $0.provenance?.synthesisSource == .pendingRecovery })
        XCTAssertEqual(recovered.arrangedFrom, derived, "the base is the order the log derived")
        try await rig.settle()
        for mac in [a, b, c] {
            XCTAssertEqual(mac.page().map(\.text), ["Three.", "Four.", "Two.", "One."], "\(mac.device): C's move stands")
            let state = Deriver.deriveWithSequenceFallback(ops: try await ops(mac))
            XCTAssertEqual(state.orderCollisions, [], "\(mac.device): A moved nothing")
            let cold = try await mac.logged()
            XCTAssertEqual(cold, "Three.\n\nFour.\n\nTwo.\n\nOne.", "\(mac.device): cold")
        }
    }

    /// Review cannot-verify 2: a merge lands while A's burst carrying a move
    /// is on disk but not yet in the mirror (`burstAppendDidLandForTesting`,
    /// the seam the append already has), and A moves again before the next
    /// save. The second line's base is an order A's window showed, and both
    /// Macs settle on the cold derive.
    func test_aMergeDuringAnInFlightMoveThenAnotherMove() async throws {
        let rig = try await rig("arranged-in-flight")
        let a = rig.macs[0], b = rig.macs[1]
        moveOneDown(b)
        try await b.flush()
        var shown: [[String]] = [a.page().map(\.id)]
        moveThreeUp(a)
        shown.append(a.page().map(\.id))
        let bOps = try await ops(b)
        let bLine = try XCTUnwrap(bOps.last { $0.device == b.device }?.opId)
        var merging: Task<Void, Error>?
        var overrideAfterLanding: [String]?
        a.doc.burstAppendDidLandForTesting = {
            try b.send(to: a)
            // The merge runs while this burst is still landing; its tail
            // (its own flush) waits for this burst, so it is not awaited
            // here: only until it has taken B's line in.
            merging = Task { @MainActor in try await a.merge() }
            for _ in 0..<5_000 where !a.doc.opLogSnapshot.contains(where: { $0.opId == bLine }) {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            XCTAssertTrue(a.doc.opLogSnapshot.contains { $0.opId == bLine }, "premise: the merge took B's line in")
            XCTAssertNotNil(a.doc.arrangedFromOverride, "premise: the merge saved the base of A's kept move")
            shown.append(a.page().map(\.id))
            // A moves "Two." to the top, unsaved, while the first line is
            // still landing.
            let text = a.doc.displayText
            let paras = text.components(separatedBy: "\n\n")
            let i = try XCTUnwrap(paras.firstIndex(of: "Two."))
            var moved = paras
            moved.remove(at: i)
            moved.insert("Two.", at: 0)
            let start = paras[..<i].reduce(0) { $0 + $1.utf16.count + 2 }
            let cutRange = i == paras.count - 1
                ? (start - 2)..<text.utf16.count : start..<(start + "Two.\n\n".utf16.count)
            a.edit([CommittedEdit(range: cutRange, replacement: "", act: .cut(token: "two-up"))],
                   to: paras.filter { $0 != "Two." }.joined(separator: "\n\n"))
            a.edit([CommittedEdit(range: 0..<0, replacement: "Two.\n\n", act: .paste(token: "two-up"))],
                   to: moved.joined(separator: "\n\n"))
            shown.append(a.page().map(\.id))
        }
        try await a.flush()
        try await merging?.value
        XCTAssertNil(a.doc.burstAppendDidLandForTesting, "premise: the seam ran")
        overrideAfterLanding = a.doc.arrangedFromOverride
        try await a.flush()
        let mine = try await ops(a).filter { $0.device == a.device && $0.arrangedFrom != nil }
        XCTAssertEqual(mine.count, 2, "premise: two order lines")
        let second = try XCTUnwrap(mine.last?.arrangedFrom)
        XCTAssertEqual(second, shown[2], "the second base is the page A moved \"Two.\" on")
        XCTAssertTrue(shown.contains(second), "the second base \(second) is an order A showed: \(shown); override after the landing \(String(describing: overrideAfterLanding)); lines \(mine.map { "\($0.sequence ?? []) from \($0.arrangedFrom ?? [])" })")
        try await rig.settle()
        for mac in [a, b] {
            let cold = try await mac.logged()
            XCTAssertEqual(mac.page().map(\.text).joined(separator: "\n\n"), cold, "\(mac.device): page == cold")
            XCTAssertEqual(mac.page().first?.text, "Two.", "\(mac.device): A's newest move stands")
        }
        XCTAssertEqual(a.page().map(\.text), b.page().map(\.text), "the Macs agree")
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
