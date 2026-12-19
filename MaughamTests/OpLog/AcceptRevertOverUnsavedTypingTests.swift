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
/// That save waits for a merge in flight, so a press whose paragraph the
/// merge changed is refused (the whole-branch review's C1, below).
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

    // MARK: - A press while another device's words are being merged
    //
    // The whole-branch review's C1 (2026-12-10). Saving the typing first
    // waits for a merge in flight; a press that then read the merged
    // paragraph recorded the other device's words as what the writer had
    // seen, so they left the page with no note. The press is refused now
    // when the paragraph it writes changed during that wait; the writer
    // presses again, having seen the merged text.

    func test_anAcceptDuringAMergeOverUnsavedTypingIsRefused() async throws {
        try await pressDuringAMerge(typed: true, revert: false)
    }

    func test_aRevertDuringAMergeOverUnsavedTypingIsRefused() async throws {
        try await pressDuringAMerge(typed: true, revert: true)
    }

    /// The controls: no unsaved typing, so nothing is saved first, the press
    /// reads the paragraph at the click and the other device's words are told.
    func test_anAcceptDuringAMergeWithNoUnsavedTypingTellsTheOtherWords() async throws {
        try await pressDuringAMerge(typed: false, revert: false)
    }

    func test_aRevertDuringAMergeWithNoUnsavedTypingTellsTheOtherWords() async throws {
        try await pressDuringAMerge(typed: false, revert: true)
    }

    /// **#170 N2: an accept written while a merge derives stays.** With no
    /// unsaved typing the press waits for nothing, so it can land inside the
    /// merge's off-main derive. The merge used to assign the mirror and take
    /// in the log it read before that await: the accept left the mirror, the
    /// pre-accept words came back on the screen, and the safety net recorded
    /// the accepted words as "left the page". Pressed inside the derive here,
    /// through the seam; the other device's line is elsewhere in the chapter.
    func test_anAcceptWrittenWhileAMergeDerivesStaysAndRecordsNoLoss() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", macs: 2, prefix: "accept-in-derive")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let pid = try XCTUnwrap(a.page().first { $0.text == "Two." }?.id)
        let id = try await suggest(on: a, pid)
        try await a.flush()
        b.type("Three.", "Three, from the other device.")
        try await b.flush()
        try b.send(to: a)

        var pressed = 0
        a.doc.mergeDeriveDidReturnForTesting = {
            pressed += 1
            guard pressed == 1 else { return }
            try? await a.doc.acceptAnnotation(id: id)
        }
        try await a.merge()
        a.doc.mergeDeriveDidReturnForTesting = nil

        XCTAssertEqual(pressed, 1, "premise: the accept was pressed inside the merge's derive")
        let accepts = try await a.doc.opLog().filter { $0.kind == .claudeAccept }
        XCTAssertEqual(accepts.count, 1, "the accept stays in the mirror")
        XCTAssertEqual(a.page().map(\.text), ["One.", "Two B.", "Three, from the other device."],
                       "the accepted words and the other device's both on the page")
        XCTAssertEqual(a.losses, [], "no false 'left the page' entry")
        try await a.merge()
        XCTAssertEqual(a.page().map(\.text), ["One.", "Two B.", "Three, from the other device."])
        let cold = try await a.logged()
        XCTAssertEqual(cold, "One.\n\nTwo B.\n\nThree, from the other device.",
                       "the screen is the log read cold")
        XCTAssertEqual(a.losses, [])
    }

    /// **#170 N2, the load's window: an accept the merge's read did not see
    /// is no departure.** Pressed as the load returns, it is in the mirror
    /// and not in what was read. Read as a line that LEFT, the presenter
    /// callback for this Mac's own write would pass the echo guard and
    /// re-derive the chapter as if another hand had changed it; it is this
    /// Mac's own line, so the guard holds and nothing is re-derived.
    func test_anAcceptWrittenWhileAMergeLoadsIsNoDepartureAndRecordsNoLoss() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", macs: 1, prefix: "accept-in-load")
        self.rig = rig
        let a = rig.macs[0]
        let pid = try XCTUnwrap(a.page().first { $0.text == "Two." }?.id)
        let id = try await suggest(on: a, pid)
        try await a.flush()
        try await a.merge()   // settle: every line of the log is in the mirror
        let applied = a.doc.externalChangesApplied
        let derives = a.doc.mainActorDerivesForTesting

        var pressed = 0
        a.doc.mergeLoadDidReturnForTesting = {
            pressed += 1
            guard pressed == 1 else { return }
            try? await a.doc.acceptAnnotation(id: id)
        }
        try await a.merge()
        a.doc.mergeLoadDidReturnForTesting = nil

        XCTAssertEqual(pressed, 1, "premise: the accept was pressed as the merge's load returned")
        XCTAssertEqual(a.doc.externalChangesApplied, applied,
                       "this Mac's own line is no change another hand made: the echo guard holds")
        XCTAssertEqual(a.doc.mainActorDerivesForTesting, derives, "nothing re-derived")
        let accepts = try await a.doc.opLog().filter { $0.kind == .claudeAccept }
        XCTAssertEqual(accepts.count, 1, "the accept stays in the mirror")
        XCTAssertEqual(a.page().map(\.text), ["One.", "Two B.", "Three."])
        XCTAssertEqual(a.losses, [])
        try await a.merge()
        XCTAssertEqual(a.page().map(\.text), ["One.", "Two B.", "Three."])
        XCTAssertEqual(a.losses, [])
    }

    private func pressDuringAMerge(typed: Bool, revert: Bool) async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", macs: 2, prefix: "press-merge")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let pid = try XCTUnwrap(a.page().first { $0.text == "Two." }?.id)
        let id = try await suggest(on: a, pid)
        try await a.flush()
        if revert {
            try await a.doc.acceptAnnotation(id: id)
            try await a.flush()
            try a.send(to: b); try await b.merge()
        }
        let base = revert ? "Two B." : "Two."
        let merged = base + " Bee words."
        b.type(base, merged)
        try await b.flush()
        try b.send(to: a)
        if typed { a.type("One.", "One. typed") }   // not saved

        // Hold A's merge after it has begun, press, then let it go.
        var release: CheckedContinuation<Void, Never>?
        var reached = false
        a.doc.externalLogChangeWillBegin = {
            reached = true
            await withCheckedContinuation { release = $0 }
        }
        let merge = Task { try await a.merge() }
        while !reached { await Task.yield() }
        let screenAtPress = a.page().map(\.text)
        let press = Task {
            if revert { try await a.doc.revertAcceptedAnnotation(id: id) }
            else { try await a.doc.acceptAnnotation(id: id) }
        }
        for _ in 0..<50 { await Task.yield() }
        release?.resume()
        try await merge.value
        let refused: Bool
        do { try await press.value; refused = false }
        catch AnnotationAcceptError.paragraphChangedDuringThePress { refused = true }
        a.doc.externalLogChangeWillBegin = nil

        XCTAssertEqual(screenAtPress, [typed ? "One. typed" : "One.", base, "Three."],
                       "premise: the other device's words were not on the screen at the press")
        XCTAssertTrue(
            a.page().map(\.text).contains(merged)
                || a.doc.maughamNotes().map(\.replacedText).contains(merged),
            "the other device's words are on the page or in a note")
        let pressKind: OpKind = revert ? .claudeAcceptRevert : .claudeAccept
        guard typed else {
            XCTAssertFalse(refused, "no typing to save, nothing waited on: the press goes ahead")
            XCTAssertEqual(a.doc.maughamNotes().map(\.replacedText), [merged], "and the words are told")
            return
        }
        XCTAssertTrue(refused, "the paragraph changed while the typing was saved: refused")
        XCTAssertEqual(a.page().map(\.text), ["One. typed", merged, "Three."],
                       "nothing written but the typing; the other device's words on the page")
        let onePid = try XCTUnwrap(a.page().first { $0.text == "One. typed" }?.id)
        let typing = try await logged(a, onePid)
        XCTAssertTrue(typing.contains("One. typed"), "the writer's typing is in the log: \(typing)")
        let pressLines = try await a.doc.opLog().filter { $0.kind == pressKind }.count
        XCTAssertEqual(pressLines, 0, "the refused press wrote no line of its kind")

        // Pressed again, having seen the merged text: an ordinary press whose
        // `prior` is the merged text, so it raises no note (none is due: the
        // writer had those words on the screen).
        if revert { try await a.doc.revertAcceptedAnnotation(id: id) }
        else { try await a.doc.acceptAnnotation(id: id) }
        let afterLog = try await a.doc.opLog()
        let line = try XCTUnwrap(afterLog.last { $0.kind == pressKind })
        XCTAssertEqual(line.changes.first?.prior, merged, "the second press saw the merged text")
        XCTAssertEqual(a.page().map(\.text), ["One. typed", revert ? "Two." : "Two B.", "Three."])
        XCTAssertEqual(a.doc.maughamNotes().map(\.replacedText), [], "none due")
    }
}
