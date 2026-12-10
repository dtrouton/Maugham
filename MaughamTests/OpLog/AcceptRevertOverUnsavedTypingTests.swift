import XCTest
@testable import MaughamCore
@testable import Maugham

/// **Accept and Revert over the writer's own unsaved typing raise no note**
/// (told-not-silent plan 4, Task 4 fix round 1). Both read the live paragraph
/// as their `prior`. Typing not yet written to the log made that `prior`
/// differ from the words the log has standing, so the fold read the writer's
/// own line as one written over words it had not seen, and raised one of
/// Maugham's notes about the writer's own text. Both now save the pending
/// typing first, as Use The Other does, so the `prior` is the logged text.
@MainActor
final class AcceptRevertOverUnsavedTypingTests: XCTestCase {
    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    private func mac() async throws -> (SyncMac, String) {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", macs: 1, prefix: "unsaved-revert")
        self.rig = rig
        let a = rig.macs[0]
        let pid = try XCTUnwrap(a.page().first { $0.text == "Two." }?.id)
        return (a, pid)
    }

    private func suggest(on a: SyncMac, _ pid: String) async throws -> String {
        try await a.doc.addAnnotation(
            kind: .suggestedChange, paragraphId: pid, body: "stronger", suggestedText: "Two B.")
    }

    /// The texts every logged line gave the paragraph, oldest first.
    private func logged(_ a: SyncMac, _ pid: String) async throws -> [String] {
        try await a.doc.opLog()
            .filter { Deriver.appliesToManuscript($0.kind) }
            .flatMap { $0.changes.filter { $0.paragraphId == pid }.map(\.next) }
    }

    /// Accept, then type on the accepted words without a save, then Revert
    /// ("Revert anyway"): the page is the text before the accept, and no
    /// note is raised. The typed " more" leaves the page, as Revert always
    /// took it; it is now kept in the log as its own typing line as well.
    func test_aRevertOverUnsavedTypingRaisesNoNote() async throws {
        let (a, pid) = try await mac()
        let id = try await suggest(on: a, pid)
        try await a.doc.acceptAnnotation(id: id)
        XCTAssertEqual(a.page().map(\.text), ["One.", "Two B.", "Three."], "premise")

        a.type("Two B.", "Two B. more")   // not saved: the burst waits an hour
        try await a.doc.revertAcceptedAnnotation(id: id)

        XCTAssertEqual(a.page().map(\.text), ["One.", "Two.", "Three."], "the text before the accept")
        XCTAssertEqual(a.doc.maughamNotes().map(\.replacedText), [], "the writer's own words raise no note")
        let lines = try await logged(a, pid)
        XCTAssertTrue(lines.contains("Two B. more"), "the typing is in the log, not only on a revert's prior: \(lines)")
        let all = try await a.doc.opLog()
        let revert = try XCTUnwrap(all.last { $0.kind == .claudeAcceptRevert })
        XCTAssertEqual(revert.changes.first?.prior, "Two B. more")

        let logs = try await a.logged()
        XCTAssertEqual(logs, "One.\n\nTwo.\n\nThree.", "read cold")
        await a.doc.close()
        try await a.open()
        XCTAssertEqual(a.doc.maughamNotes().map(\.replacedText), [], "none after a reopen")
    }

    /// The same root in Accept: typing in the paragraph not yet saved, then
    /// Accept. The writer's typing is the accept's `prior`, so it is saved
    /// first; no note is raised about the text before it.
    func test_anAcceptOverUnsavedTypingRaisesNoNote() async throws {
        let (a, pid) = try await mac()
        let id = try await suggest(on: a, pid)

        a.type("Two.", "Two. more")   // not saved
        try await a.doc.acceptAnnotation(id: id)

        XCTAssertEqual(a.page().map(\.text), ["One.", "Two B.", "Three."], "a paragraph suggestion replaces the paragraph")
        XCTAssertEqual(a.doc.maughamNotes().map(\.replacedText), [], "the writer's own words raise no note")
        let lines = try await logged(a, pid)
        XCTAssertTrue(lines.contains("Two. more"), "the typing is in the log: \(lines)")
        await a.doc.close()
        try await a.open()
        XCTAssertEqual(a.doc.maughamNotes().map(\.replacedText), [], "none after a reopen")
    }
}
