import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A stale pending file's recovery, the wrap-up of plan 1** (recorded, not
/// guessed; the recovery re-review's N1, N2 and N3).
///
/// - N1: the rebase of a stale file treats every paragraph the writer typed
///   in, and that the file's order still holds, as edited, as a live merge
///   does. A peer's deletion that never saw the typing does not take the
///   paragraph out with the writer's words (RULING-68), whatever else the
///   file holds: an unsaved move, an unsaved deletion, a new paragraph.
/// - N2: a deletion made while a burst's append was suspended, stamped by
///   an autosave there, survives a crash there: its removal is witnessed by
///   the writer's own line that carried the paragraph's newest words.
/// - N3: a file the load read and recovered nothing from is spent where it
///   can be; a removal that fails is logged and the open goes on.
///
/// Every shape is made through production on the two-Mac rig; a crash is the
/// Document dropped without a close and the folder opened again.
@MainActor
final class StaleRecoveryWrapUpTests: XCTestCase {
    private struct Crash: Error {}
    private static let book = "One.\n\nTwo.\n\nThree."

    private var rigs: [SyncRig] = []
    override func tearDown() async throws {
        for rig in rigs { await rig.closeAll() }
        rigs = []
        try await super.tearDown()
    }

    private func pendingDir(_ mac: SyncMac) -> URL {
        mac.dir.appendingPathComponent(".maugham/pending")
    }

    private func pendingFile(_ mac: SyncMac) -> URL {
        pendingDir(mac).appendingPathComponent("\(mac.doc.docId).\(DeviceSlug.make(from: mac.device).raw).pending.jsonl")
    }

    // MARK: - N1: typing in a paragraph a peer deleted unseen, beside an order change

    /// B deletes Two, having seen only "Two."; C types in Two and makes
    /// `cChanges`, all unsaved, and autosaves; B's line reaches C's folder;
    /// C dies and opens again. Then both settle.
    private func peerDeletesTwoUnseen(
        prefix: String, _ cChanges: (SyncMac) -> Void
    ) async throws -> SyncRig {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: prefix)
        rigs.append(rig)
        let (b, c) = (rig.macs[0], rig.macs[1])
        b.type("\n\nTwo.", ""); try await b.flush()
        c.type("Two.", "Two more.")
        cChanges(c)
        try await c.doc.performAutosave()
        try b.send(to: c)
        try await c.crash()
        return rig
    }

    /// The page on C at the reopen, on both Macs after the settle, and read
    /// cold from both folders.
    private func everyMacShows(
        _ rig: SyncRig, _ expected: [String], _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let (b, c) = (rig.macs[0], rig.macs[1])
        XCTAssertEqual(c.page().map(\.text), expected, "\(what): C's reopen", file: file, line: line)
        try await rig.settle()
        XCTAssertEqual(c.page().map(\.text), expected, "\(what): C after the settle", file: file, line: line)
        XCTAssertEqual(b.page().map(\.text), expected, "\(what): B after the settle", file: file, line: line)
        let cold = expected.joined(separator: "\n\n")
        let coldC = try await c.logged(), coldB = try await b.logged()
        XCTAssertEqual(coldC, cold, "\(what): C's folder read cold", file: file, line: line)
        XCTAssertEqual(coldB, cold, "\(what): B's folder read cold", file: file, line: line)
    }

    func test_typingAndAnUnsavedMove_aPeersUnseenDeletionLeavesTheTypedParagraph() async throws {
        let rig = try await peerDeletesTwoUnseen(prefix: "wrap-n1-move") { c in
            c.type("One.\n\nTwo more.\n\nThree.", "Three.\n\nOne.\n\nTwo more.")
        }
        try await everyMacShows(rig, ["Three.", "One.", "Two more."], "typing + an unsaved move")
    }

    func test_typingAndAnUnsavedDeletion_aPeersUnseenDeletionLeavesTheTypedParagraph() async throws {
        let rig = try await peerDeletesTwoUnseen(prefix: "wrap-n1-delete") { c in
            c.type("\n\nThree.", "")
        }
        try await everyMacShows(rig, ["One.", "Two more."], "typing + an unsaved deletion")
    }

    func test_typingAndANewParagraph_aPeersUnseenDeletionLeavesTheTypedParagraph() async throws {
        let rig = try await peerDeletesTwoUnseen(prefix: "wrap-n1-new") { c in
            c.type("Three.", "Three.\n\nFour.")
        }
        try await everyMacShows(rig, ["One.", "Two more.", "Three.", "Four."], "typing + a new paragraph")
    }

    /// The control: B saw C's typing (flushed and merged) before it deleted
    /// Two, so its deletion is informed and stands beside C's unsaved move.
    func test_control_aPeerThatSawTheTypingDeletesTheParagraph() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 2, prefix: "wrap-n1-control")
        rigs.append(rig)
        let (b, c) = (rig.macs[0], rig.macs[1])
        c.type("Two.", "Two more."); try await c.flush()
        try c.send(to: b); try await b.merge()
        XCTAssertEqual(b.page().map(\.text), ["One.", "Two more.", "Three."], "premise: B saw the typing")
        b.type("\n\nTwo more.", ""); try await b.flush()
        c.type("One.\n\nTwo more.\n\nThree.", "Three.\n\nOne.\n\nTwo more.")
        try await c.doc.performAutosave()
        try b.send(to: c)
        try await c.crash()
        try await everyMacShows(rig, ["Three.", "One."], "an informed deletion")
    }

    // MARK: - N2: a deletion during a burst's append, then a crash there

    /// C types in Two (B1 carries it); during B1's append C deletes Two and an
    /// autosave stamps the file with what the mirror had before B1; the crash
    /// comes before the mirror learns of B1. The deletion must stand.
    func test_aDeletionDuringTheBurstsAppend_survivesACrashThere() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "wrap-n2")
        rigs.append(rig)
        let c = rig.macs[0]
        let at = "One.\n\nTwo".utf16.count
        c.edit([CommittedEdit(range: at..<at, replacement: " more", act: .typing)], to: "One.\n\nTwo more.\n\nThree.")
        c.doc.burstAppendDidLandForTesting = {
            let start = "One.".utf16.count
            c.edit([CommittedEdit(range: start..<(start + "\n\nTwo more.".utf16.count), replacement: "", act: .typing)],
                   to: "One.\n\nThree.")
            try await c.doc.performAutosave()
            throw Crash()
        }
        do { try await c.flush(); XCTFail("premise: the crash") } catch is Crash {}
        let landed = try await OpLogStore(projectURL: c.dir).load(docId: c.doc.docId)
        XCTAssertTrue(landed.contains { $0.changes.contains { $0.next == "Two more." } }, "premise: B1 landed")
        try await c.crash()
        XCTAssertEqual(c.page().map(\.text), ["One.", "Three."], "the deletion made during the append stands")
        let cold = try await c.logged()
        XCTAssertEqual(cold, "One.\n\nThree.", "and in the folder read cold")
    }

    // MARK: - N3: a failed spend where nothing was recovered

    /// A current file that folds nothing, in a folder whose removal fails:
    /// the open goes on, and the file stays for the next load.
    func test_aFileThatRecoveredNothing_andCannotBeRemoved_doesNotFailTheOpen() async throws {
        let rig = try await SyncRig.book(Self.book, macs: 1, prefix: "wrap-n3")
        rigs.append(rig)
        let c = rig.macs[0]
        c.type("Two.", "Two more."); try await c.flush()
        try await c.doc.performAutosave()
        let file = pendingFile(c), dir = pendingDir(c)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "premise: the autosave wrote a mirror")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        try await c.crash()
        XCTAssertEqual(c.page().map(\.text), ["One.", "Two more.", "Three."], "the open went on")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the file stays, for the next load")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        try await c.crash()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the next load spends it")
        XCTAssertEqual(c.page().map(\.text), ["One.", "Two more.", "Three."])
    }
}
