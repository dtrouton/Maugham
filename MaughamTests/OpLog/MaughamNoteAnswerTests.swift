import XCTest
@testable import MaughamCore
@testable import Maugham

/// Told-not-silent plan 2, Task 4: Maugham's notes on two Macs, and the two
/// answers to one — Keep This and Use The Other — with their ⌘Z and Reopen.
/// A note is worked out from each Mac's log, never written; the only lines
/// are the writer's: a stet (or a reopen), and Use The Other's ordinary text
/// change.
@MainActor
final class MaughamNoteAnswerTests: XCTestCase {

    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    /// Two Macs each edit "Alpha." unsynced, then settle: one version stands
    /// and the other is what the note is about (PageOracleTests' collision).
    private func collision() async throws -> (SyncRig, SyncMac, SyncMac, MaughamNote) {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "MaughamNote")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        a.type("Alpha.", "Alpha from A.")
        b.type("Alpha.", "Alpha from B.")
        try await a.flush()
        try await b.flush()
        try await rig.settle()
        let notes = a.doc.maughamNotes()
        XCTAssertEqual(notes.count, 1, "premise: one collision, one note")
        let note = try XCTUnwrap(notes.first)
        XCTAssertEqual(Set([note.replacedText, note.standingText]), ["Alpha from A.", "Alpha from B."])
        XCTAssertEqual(a.page().map(\.text), [note.standingText, "Beta."], "premise")
        return (rig, a, b, note)
    }

    private func note(_ mac: SyncMac, _ id: String) -> MaughamNote? {
        mac.doc.maughamNotes().first { $0.id == id }
    }

    private func assertThrows(
        _ expected: MaughamNoteError, _ act: () async throws -> Void,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await act()
            XCTFail("not refused", file: file, line: line)
        } catch let error as MaughamNoteError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("threw \(error), not \(expected)", file: file, line: line)
        }
    }

    // MARK: - Worked out

    func test_bothMacsShowTheSameNote() async throws {
        let (_, a, b, note) = try await collision()
        XCTAssertEqual(a.doc.maughamNotes(), b.doc.maughamNotes())
        XCTAssertEqual(note.status, .open)
        XCTAssertTrue(note.canUseTheOther)
        XCTAssertEqual(a.doc.annotations(filter: AnnotationFilter(statuses: nil)), [],
                       "a Maugham note is not an annotation")
    }

    /// The sizes are taken before the sync that delivers the colliding line
    /// (final review M3): the sync that produces the note, and the reads
    /// that work it out, write nothing to either Mac's own file. (Typing
    /// still held at a merge is the writer's own line, `MergeTypingTests`;
    /// here both Macs flushed first.)
    func test_aSyncWritesNoLineForANote() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "MaughamNoteSync")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        a.type("Alpha.", "Alpha from A.")
        b.type("Alpha.", "Alpha from B.")
        try await a.flush()
        try await b.flush()
        func own(_ mac: SyncMac) -> [String: Int] {
            Dictionary(uniqueKeysWithValues: mac.opLogFiles().filter { $0.name.contains(mac.device) }
                .map { ($0.name, $0.size) })
        }
        let before = (own(a), own(b))
        XCTAssertFalse(before.0.isEmpty || before.1.isEmpty, "premise: each Mac's own file is found: \(before)")
        XCTAssertEqual(a.doc.maughamNotes(), [], "premise: no note before the sync")
        try await rig.settle()
        XCTAssertEqual(a.doc.maughamNotes().count, 1, "premise: the sync produced the note")
        XCTAssertEqual(a.doc.maughamNotes(), b.doc.maughamNotes())
        try await rig.settle()
        XCTAssertEqual(own(a), before.0, "A's own file")
        XCTAssertEqual(own(b), before.1, "B's own file")
    }

    /// Final review I1: a note from Maugham on a paragraph that holds every
    /// word-shingle of a refrain below it survives typing in that paragraph.
    /// Before rule 3's offer, each keystroke gave the paragraph a fresh id,
    /// its old id left the page, and the note went with it, silently.
    func test_aNoteOnAParagraphAboveARefrainItContainsSurvivesTypingInIt() async throws {
        let refrain = "And then she laughed."
        let rig = try await SyncRig.book(
            "The rain came on. And then she laughed.\n\n\(refrain)", prefix: "MaughamNoteRefrain")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        let pid = try XCTUnwrap(a.page().first { $0.text != refrain }?.id)
        let qid = try XCTUnwrap(a.page().first { $0.text == refrain }?.id)
        a.type("The rain came on. And then she laughed.", "The rain came on fast. And then she laughed.")
        b.type("The rain came on. And then she laughed.", "The rain came on slow. And then she laughed.")
        try await a.flush()
        try await b.flush()
        try await rig.settle()
        let n = try XCTUnwrap(a.doc.maughamNotes().first, "premise: the two edits of P raise a note")
        XCTAssertEqual(a.doc.maughamNotes().count, 1)
        XCTAssertEqual(n.paragraphId, pid, "premise: the note is on P's id")
        var standing = n.standingText
        for more in [" and hard", " and harder", " and harder still"] {
            let typed = standing.replacingOccurrences(of: ". And then", with: "\(more). And then")
            a.type(standing, typed)
            try await a.flush()
            XCTAssertEqual(a.page().map(\.id), [pid, qid], "both ids stay: typed \(typed)")
            XCTAssertNotNil(note(a, n.id), "the note survives typing: \(typed)")
            standing = typed
        }
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.id), [pid, qid], mac.device)
            XCTAssertEqual(note(mac, n.id)?.status, .open, mac.device)
        }
    }

    // MARK: - A deleted paragraph's note (close-out piece B)

    /// The owner's ruling, 2026-12-17: B changes "Beta." to "Beta, B." and
    /// saves; A, not having seen it, types in Beta (its version replaces
    /// B's) and then deletes Beta, saving after each, or once for both.
    /// Beta stays deleted, and B's words are never gone untold: on both Macs
    /// and cold they stand on the page or in an open note, and where a note
    /// holds them it is a replaced version on Beta's id, Keep This only,
    /// saying the paragraph was deleted; Keep This settles it on both Macs
    /// and it stays settled. The net records nothing.
    func test_aNoteOutlivesItsParagraphsDeletion() async throws {
        for twoSaves in [true, false] {
            let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "DeletedNote-\(twoSaves)")
            self.rig = rig
            let (a, b) = (rig.macs[0], rig.macs[1])
            let beta = a.page().map(\.id)[1]
            b.type("Beta.", "Beta, B.")
            try await b.flush()
            a.type("Beta.", "Beta, A.")
            if twoSaves { try await a.flush() }
            a.type("\n\nBeta, A.", "")
            try await a.flush()
            try await rig.settle()

            var told: MaughamNote?
            for mac in [a, b] {
                let tag = "\(mac.device), two saves \(twoSaves)"
                let log = try await OpLogStore(projectURL: mac.dir).load(docId: mac.doc.docId)
                let cold = MaughamNotes.derive(ops: log, state: Deriver.deriveWithSequenceFallback(ops: log),
                                               docId: mac.doc.docId)
                XCTAssertEqual(mac.losses, [], "\(tag): the net records nothing")
                let page = mac.page().map(\.text)
                if page.contains("Beta, B.") { continue }
                XCTAssertEqual(page, ["Alpha."], "\(tag): Beta stays deleted")
                for (place, notes) in [("open", mac.doc.maughamNotes()), ("cold", cold)] {
                    let held = notes.filter { $0.status == .open && $0.replacedText == "Beta, B." }
                    XCTAssertEqual(held.count, 1, "\(tag), \(place): B's words told: \(notes)")
                    guard let note = held.first, case .replacedVersion(let facts) = note.kind else { continue }
                    XCTAssertEqual(note.paragraphId, beta, "\(tag), \(place)")
                    XCTAssertFalse(facts.canUseTheOther, "\(tag), \(place)")
                    XCTAssertTrue(facts.paragraphDeleted, "\(tag), \(place)")
                    XCTAssertEqual(MaughamNoteRow.sinceLine(for: note), MaughamNotes.deletedSinceLine, "\(tag), \(place)")
                    told = note
                }
            }
            if twoSaves { XCTAssertNotNil(told, "premise: the review's case is the note, not the page") }
            if let told {
                await assertThrows(.pageMovedOn) { try await a.doc.useTheOther(noteId: told.id, undoManager: nil) }
                try await a.doc.keepThis(noteId: told.id, undoManager: nil)
                try await rig.settle()
                b.type("Alpha.", "Alpha, later.")
                try await b.flush()
                try await rig.settle()
                for mac in [a, b] {
                    XCTAssertEqual(mac.doc.maughamNotes().filter { $0.id == told.id }.map(\.status), [.settled],
                                   "\(mac.device), two saves \(twoSaves): kept, and stays kept")
                    XCTAssertEqual(mac.page().map(\.text), ["Alpha, later."], mac.device)
                    XCTAssertEqual(mac.losses, [], mac.device)
                }
            }
            await rig.closeAll()
            self.rig = nil
        }
    }

    // MARK: - Keep This

    func test_keepThisSettlesItEverywhere() async throws {
        let (rig, a, b, n) = try await collision()
        let page = a.page().map(\.text)
        try await a.doc.keepThis(noteId: n.id, undoManager: nil)
        let stet = try XCTUnwrap(a.doc._opLogMirror.last)
        XCTAssertEqual(stet.kind, .annotationStet)
        XCTAssertEqual(stet.provenance?.sourceAnnotationId, n.id)
        XCTAssertEqual(stet.provenance?.userResponse, "Kept the version on the page.")
        XCTAssertEqual(stet.changes, [])
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(note(mac, n.id)?.status, .settled, mac.device)
            XCTAssertNotNil(note(mac, n.id)?.answeredAt, mac.device)
            XCTAssertEqual(mac.page().map(\.text), page, mac.device)
        }
        await assertThrows(.alreadySettled) { try await a.doc.keepThis(noteId: n.id, undoManager: nil) }
        await assertThrows(.alreadySettled) { try await a.doc.useTheOther(noteId: n.id, undoManager: nil) }
    }

    func test_anUnknownIdIsRefused() async throws {
        let (_, a, _, _) = try await collision()
        let count = a.doc._opLogMirror.count
        await assertThrows(.unknownNote) { try await a.doc.keepThis(noteId: "mn-nope", undoManager: nil) }
        await assertThrows(.unknownNote) { try await a.doc.useTheOther(noteId: "mn-nope", undoManager: nil) }
        await assertThrows(.unknownNote) { try await a.doc.reopenMaughamNote(noteId: "mn-nope", undoManager: nil) }
        XCTAssertEqual(a.doc._opLogMirror.count, count)
    }

    func test_undoOfKeepThisReopensIt() async throws {
        let (_, a, _, n) = try await collision()
        let um = UndoManager()
        try await a.doc.keepThis(noteId: n.id, undoManager: um)
        XCTAssertEqual(um.undoActionName, "Keep This")
        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(note(a, n.id)?.status, .open)
        XCTAssertEqual(a.doc._opLogMirror.last?.kind, .annotationReopen, "a compensating line (ADR 0023)")
        XCTAssertEqual(a.doc._opLogMirror.last?.provenance?.sourceAnnotationId, n.id)
        um.redo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(note(a, n.id)?.status, .settled)
        XCTAssertEqual(a.doc._opLogMirror.last?.provenance?.userResponse, "Kept the version on the page.")
    }

    // MARK: - Use The Other

    func test_useTheOtherPutsTheReplacedVersionOnThePageEverywhere() async throws {
        let (rig, a, b, n) = try await collision()
        let count = a.doc._opLogMirror.count
        try await a.doc.useTheOther(noteId: n.id, undoManager: nil)
        // One line: an ordinary told-rule typing change over what stood.
        XCTAssertEqual(a.doc._opLogMirror.count, count + 1)
        let typed = try XCTUnwrap(a.doc._opLogMirror.last)
        XCTAssertEqual(typed.kind, .typingBurst)
        XCTAssertEqual(typed.orderRule, Op.currentOrderRule)
        let change = try XCTUnwrap(typed.changes.first { $0.paragraphId == n.paragraphId })
        XCTAssertEqual(change.prior.map(Deriver.visibleText), n.standingText)
        XCTAssertEqual(Deriver.visibleText(change.next), n.replacedText)
        XCTAssertFalse(a.doc._opLogMirror.contains { $0.kind == .annotationStet },
                       "the note ceases with the choice: no stet names it")
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), [n.replacedText, "Beta."], mac.device)
            // The replaced words stand again, so the record is gone (R5); the
            // version that stood was replaced by a writer who saw it, so it
            // raises no note of its own.
            XCTAssertEqual(mac.doc.maughamNotes(), [], mac.device)
        }
    }

    /// Final review M2: another device's clock runs ahead, so its line —
    /// the one that replaced this Mac's version — sorts after anything this
    /// Mac writes now. Use The Other's line sorts before it and the log still
    /// shows the other device's words: the writer is told, in the refusal
    /// channel, and the note stays open.
    func test_useTheOtherUnderAClockBehindSaysSoAndLeavesTheNoteOpen() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "MaughamNoteSkew")
        self.rig = rig
        let a = rig.macs[0]
        let pid = try XCTUnwrap(a.page().first { $0.text == "Alpha." }?.id)
        a.type("Alpha.", "Alpha from A.")
        try await a.flush()
        let ahead = Op(opId: "7ZZZZZZZZZ" + ULID.generate().suffix(16), docId: a.doc.docId, at: Date(),
                       device: "peer-mac", session: "peer", kind: .typingBurst,
                       changes: [.init(paragraphId: pid, prior: "Alpha.", next: "Alpha from B.")],
                       orderRule: Op.currentOrderRule)
        try await OpLogStore(projectURL: a.dir).append(ahead)
        try await a.merge()
        let n = try XCTUnwrap(a.doc.maughamNotes().first, "premise: the ahead line replaced A's version")
        XCTAssertEqual(n.replacedText, "Alpha from A.")
        XCTAssertTrue(n.canUseTheOther, "premise")
        XCTAssertEqual(a.page().first?.text, "Alpha from B.", "premise")

        let sentence = await ResolveNoteVerbs.answering {
            try await a.doc.useTheOther(noteId: n.id, undoManager: nil)
        }
        XCTAssertEqual(sentence,
                       "The other version couldn't be used just now — this Mac's clock is behind another device's.")
        XCTAssertLessThan(try XCTUnwrap(a.doc._opLogMirror.last { $0.device == a.device }).opId, ahead.opId,
                          "premise: the line Use The Other wrote sorts before the ahead line")
        XCTAssertEqual(Deriver.deriveWithSequenceFallback(ops: a.doc._opLogMirror).paragraphs[pid], "Alpha from B.",
                       "the log still shows the other device's words")
        XCTAssertEqual(note(a, n.id)?.status, .open, "the note stays open")
    }

    /// A change the writer had not seen comes between (final review I2): A
    /// and B each type on the standing version, unsynced. One of the two
    /// replaces the other unseen; the first note no longer matches the page.
    func test_useTheOtherRefusesWhenAnUnseenChangeCameBetween() async throws {
        let (rig, a, b, n) = try await collision()
        a.type(n.standingText, n.standingText + " On A.")
        b.type(n.standingText, n.standingText + " On B.")
        try await a.flush()
        try await b.flush()
        try await rig.settle()
        let moved = try XCTUnwrap(note(a, n.id), "the note stays: its words are still off the page")
        XCTAssertEqual(moved.status, .open)
        XCTAssertFalse(moved.canUseTheOther)
        XCTAssertEqual(a.doc.maughamNotes().count, 2, "premise: the second collision has its own note")
        let page = a.page().map(\.text)
        XCTAssertTrue([n.standingText + " On A.", n.standingText + " On B."].contains(page.first), "\(page)")
        let count = a.doc._opLogMirror.count
        await assertThrows(.pageMovedOn) { try await a.doc.useTheOther(noteId: n.id, undoManager: nil) }
        XCTAssertEqual(a.doc._opLogMirror.count, count)
        XCTAssertEqual(a.page().map(\.text), page)
        XCTAssertEqual(a.page().first?.id, n.paragraphId, "premise: the same paragraph")
        XCTAssertEqual(note(a, n.id)?.status, .open)
    }

    /// Denver, 2026-12-06 (final review I2): the page moved on only by the
    /// writer's own typing on the version that replaced the other. The note
    /// follows it on both Macs, keeps its id, and Use The Other puts the
    /// replaced words on the page; ⌘Z brings back the page and the note.
    func test_useTheOtherStaysOfferedAfterASecondOwnBurst() async throws {
        let (rig, a, b, n) = try await collision()
        let typedOn = n.standingText + " Typed on."
        b.type(n.standingText, typedOn)
        try await b.flush()
        try await rig.settle()
        for mac in [a, b] {
            let followed = try XCTUnwrap(note(mac, n.id), "\(mac.device): the same note")
            XCTAssertEqual(followed.standingText, typedOn, mac.device)
            XCTAssertTrue(followed.canUseTheOther, mac.device)
            XCTAssertEqual(mac.page().map(\.text), [typedOn, "Beta."], mac.device)
        }
        let followed = try XCTUnwrap(note(a, n.id))
        let um = UndoManager()
        try await a.doc.useTheOther(noteId: n.id, undoManager: um)
        XCTAssertEqual(a.page().map(\.text), [n.replacedText, "Beta."])
        XCTAssertEqual(a.doc.maughamNotes(), [])
        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.page().map(\.text), [typedOn, "Beta."])
        XCTAssertEqual(a.doc.maughamNotes(), [followed], "the same note, open again")
        try await rig.settle()
        XCTAssertEqual(b.page().map(\.text), [typedOn, "Beta."])
        XCTAssertEqual(b.doc.maughamNotes(), [followed])
    }

    /// The same through typing under a sync: A's typing still unsaved when
    /// B's line lands replaces B's version; A's next burst, on its own
    /// words, leaves Use The Other offered.
    func test_useTheOtherStaysOfferedAfterTheNextBurstOfTypingUnderASync() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "MaughamNoteUnder")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        b.type("Alpha.", "Alpha from B.")
        try await b.flush()
        a.type("Alpha.", "Alpha from A.")
        try b.send(to: a)
        try await a.merge()
        try await a.flush()
        let n = try XCTUnwrap(a.doc.maughamNotes().first, "premise: A's typing replaced B's version")
        XCTAssertEqual(n.replacedText, "Alpha from B.")
        XCTAssertEqual(n.standingText, "Alpha from A.")
        a.type("Alpha from A.", "Alpha from A, and more.")
        try await a.flush()
        try await rig.settle()
        for mac in [a, b] {
            let followed = try XCTUnwrap(note(mac, n.id), mac.device)
            XCTAssertEqual(followed.standingText, "Alpha from A, and more.", mac.device)
            XCTAssertTrue(followed.canUseTheOther, mac.device)
        }
        try await b.doc.useTheOther(noteId: n.id, undoManager: nil)
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["Alpha from B.", "Beta."], mac.device)
            XCTAssertEqual(mac.doc.maughamNotes(), [], mac.device)
        }
    }

    /// Task A fix round 1 (M1): a press during the writer's own unsaved
    /// typing on the standing version saves the typing first and acts on it:
    /// the note followed the typing, so Use The Other applies, and ⌘Z brings
    /// back the typed text and the note.
    func test_useTheOtherOverUnsavedOwnTypingSavesItFirstAndApplies() async throws {
        let (_, a, _, n) = try await collision()
        let typed = n.standingText + " Typed, not yet saved."
        a.type(n.standingText, typed)
        XCTAssertFalse(a.doc.pending.isEmpty(), "premise: the typing is unsaved")
        let count = a.doc._opLogMirror.count
        let um = UndoManager()
        try await a.doc.useTheOther(noteId: n.id, undoManager: um)
        XCTAssertEqual(a.doc._opLogMirror.count, count + 2, "the typing's line, then Use The Other's")
        XCTAssertEqual(a.page().map(\.text), [n.replacedText, "Beta."])
        XCTAssertEqual(a.doc.maughamNotes(), [])
        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.page().map(\.text), [typed, "Beta."])
        let back = try XCTUnwrap(note(a, n.id), "the same note, open again")
        XCTAssertEqual(back.standingText, typed)
        XCTAssertTrue(back.canUseTheOther)
    }

    /// The control: typing on the standing version that a sync then met (B
    /// typed on it too, unseen by A) is a collision of its own, so this note
    /// no longer matches the page and is refused.
    func test_useTheOtherAfterTypingThatMetAnUnseenChangeIsRefused() async throws {
        let (_, a, b, n) = try await collision()
        b.type(n.standingText, n.standingText + " On B.")
        try await b.flush()
        a.type(n.standingText, n.standingText + " On A, unsaved.")
        try b.send(to: a)
        try await a.merge()
        try await a.flush()
        await assertThrows(.pageMovedOn) { try await a.doc.useTheOther(noteId: n.id, undoManager: nil) }
        XCTAssertEqual(note(a, n.id)?.status, .open)
        XCTAssertEqual(a.doc.maughamNotes().count, 2, "the typing's own collision is told")
    }

    func test_undoOfUseTheOtherRestoresThePageAndTheNote() async throws {
        let (rig, a, b, n) = try await collision()
        let um = UndoManager()
        try await a.doc.useTheOther(noteId: n.id, undoManager: um)
        XCTAssertEqual(um.undoActionName, "Use The Other")
        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.page().map(\.text), [n.standingText, "Beta."])
        XCTAssertEqual(a.doc._opLogMirror.last?.kind, .typingBurst, "flushed: an ordinary change back")
        XCTAssertEqual(a.doc.maughamNotes(), [n], "the same note, open again")
        try await rig.settle()
        XCTAssertEqual(b.page().map(\.text), [n.standingText, "Beta."])
        XCTAssertEqual(b.doc.maughamNotes(), [n])
        um.redo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.page().map(\.text), [n.replacedText, "Beta."])
        XCTAssertEqual(a.doc.maughamNotes(), [])
    }

    /// Final review M3 (A): ⇧⌘Z of Use The Other declines over typing still
    /// pending — unflushed — in the paragraph the ⌘Z put back. The redo does
    /// not flush that typing (the press would), writes nothing, leaves the
    /// typing on the page and in the pending buffer, and the note open.
    func test_redoOfUseTheOtherDeclinesOverTypingStillPending() async throws {
        let (_, a, _, n) = try await collision()
        let um = UndoManager()
        try await a.doc.useTheOther(noteId: n.id, undoManager: um)
        um.undo()
        await a.doc.awaitPendingUndoWork()
        let typed = n.standingText + " Still typing."
        a.type(n.standingText, typed)
        XCTAssertFalse(a.doc.pending.isEmpty(), "premise: the typing is unflushed")
        let lines = a.doc._opLogMirror.count
        um.redo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(a.doc._opLogMirror.count, lines, "declined: nothing written, nothing flushed")
        XCTAssertFalse(a.doc.pending.isEmpty(), "the typing is still pending")
        XCTAssertEqual(a.page().map(\.text), [typed, "Beta."], "the typing stays on the page")
        XCTAssertEqual(note(a, n.id)?.status, .open)
        try await a.flush()
        XCTAssertEqual(a.page().map(\.text), [typed, "Beta."], "and is saved as typed")
    }

    /// Fix round 1, Critical 1 (ruling R6): after Use The Other, an ordinary
    /// edit of the paragraph — on either Mac — raises no note, open or
    /// settled.
    func test_anEditAfterUseTheOtherRaisesNoNoteOnEitherMac() async throws {
        let (rig, a, b, n) = try await collision()
        try await a.doc.useTheOther(noteId: n.id, undoManager: nil)
        try await rig.settle()
        for (writer, words) in [(a, " Revised by A."), (b, " And by B.")] {
            let now = try XCTUnwrap(writer.page().first?.text)
            writer.type(now, now + words)
            try await writer.flush()
            try await rig.settle()
            for mac in [a, b] {
                XCTAssertEqual(mac.page().first?.id, n.paragraphId, "premise: the same paragraph")
                XCTAssertEqual(mac.doc.maughamNotes(), [], "\(mac.device) after \(writer.device)'s edit")
            }
        }
        XCTAssertEqual(a.page().map(\.text), [n.replacedText + " Revised by A. And by B.", "Beta."])
    }

    /// Fix round 1, Important 1: a Mac whose window has yielded the hand is
    /// refused, says the text door's sentence, and writes nothing.
    func test_aWindowThatHasYieldedIsRefusedAndWritesNothing() async throws {
        let (_, a, _, n) = try await collision()
        let count = a.doc._opLogMirror.count
        let text = a.doc.displayText
        do {
            try await a.doc.useTheOther(noteId: n.id, undoManager: nil, mayWrite: { false })
            XCTFail("not refused")
        } catch let refusal as Document.PostureRefusal {
            XCTAssertEqual(refusal.errorDescription, "This Mac may not change this text, so it was left as it was.")
            XCTAssertEqual(refusal.errorDescription, RewindWindow.refusedRestoreSentence, "the restore door's words")
        }
        try await a.flush()
        XCTAssertEqual(a.doc._opLogMirror.count, count)
        XCTAssertEqual(a.doc.displayText, text)
        XCTAssertEqual(note(a, n.id)?.status, .open)
    }

    /// ⌘Z and ⇧⌘Z ask the window again: a yield that began after the press
    /// declines the undo, and the page keeps the other version.
    func test_theUndoAsksTheWindowAgain() async throws {
        let (_, a, _, n) = try await collision()
        var mayWrite = true
        let um = UndoManager()
        try await a.doc.useTheOther(noteId: n.id, undoManager: um, mayWrite: { mayWrite })
        mayWrite = false
        let count = a.doc._opLogMirror.count
        um.undo()
        await a.doc.awaitPendingUndoWork()
        try await a.flush()
        XCTAssertEqual(a.page().map(\.text), [n.replacedText, "Beta."])
        XCTAssertEqual(a.doc._opLogMirror.count, count)
        XCTAssertEqual(a.doc.maughamNotes(), [])
    }

    /// Minor: a flush that throws leaves the other version on the page and
    /// in the pending buffer, with its ⌘Z registered.
    func test_aFlushThatThrowsStillLeavesItsUndo() async throws {
        struct InjectedDiskError: Error {}
        let (_, a, _, n) = try await collision()
        let um = UndoManager()
        a.doc.opStore.appendFailureForTesting = InjectedDiskError()
        do {
            try await a.doc.useTheOther(noteId: n.id, undoManager: um)
            XCTFail("the flush did not throw")
        } catch is InjectedDiskError {}
        a.doc.opStore.appendFailureForTesting = nil
        XCTAssertEqual(a.page().map(\.text), [n.replacedText, "Beta."], "the words are on the page")
        XCTAssertEqual(um.undoActionName, "Use The Other")
        um.undo()
        await a.doc.awaitPendingUndoWork()
        try await a.flush()
        XCTAssertEqual(a.page().map(\.text), [n.standingText, "Beta."])
        XCTAssertEqual(a.doc.maughamNotes(), [n], "the same note, open")
    }

    /// Fix round 1 (c): the collision through an Edit Anyway copy (a re-mint
    /// on a third Mac). The note names the paragraph on the page, and its id
    /// is the same on both Macs.
    func test_aCollisionThroughAReMintedCopyIsOneNoteOnBothMacs() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "MaughamNoteCopy")
        self.rig = rig
        let a = rig.macs[0]
        try await a.doc.performAutosave()   // the clean render: no anchors to keep
        let c = try rig.reMintedCopy(of: a, device: "mac-c")
        try await c.open()
        XCTAssertNotEqual(c.page().first?.id, a.page().first?.id, "premise: the copy re-minted its ids")
        a.type("Alpha.", "Alpha from A.")
        try await a.flush()
        c.type("Alpha.", "Alpha from C.")
        try await c.flush()
        for _ in 0..<3 {
            try a.send(to: c); try c.send(to: a)
            try await a.merge(); try await c.merge()
            try await a.flush(); try await c.flush()
        }
        let onA = a.doc.maughamNotes()
        let onC = c.doc.maughamNotes()
        let cPage = c.page()
        await c.doc.close()
        XCTAssertEqual(onA.count, 1, "\(a.page())")
        XCTAssertEqual(onA, onC)
        let note = try XCTUnwrap(onA.first)
        XCTAssertEqual(Set([note.replacedText, note.standingText]), ["Alpha from A.", "Alpha from C."])
        XCTAssertEqual(a.page().first?.id, note.paragraphId, "A's page")
        XCTAssertEqual(cPage.first?.id, note.paragraphId, "C's page: \(cPage)")
    }

    // MARK: - Reopen

    func test_reopenAfterKeepThisOpensItAndUndoSettlesItAgain() async throws {
        let (rig, a, b, n) = try await collision()
        try await a.doc.keepThis(noteId: n.id, undoManager: nil)
        let um = UndoManager()
        let text = a.doc.displayText
        try await a.doc.reopenMaughamNote(noteId: n.id, undoManager: um)
        XCTAssertEqual(a.doc._opLogMirror.last?.kind, .annotationReopen)
        XCTAssertEqual(a.doc._opLogMirror.last?.changes, [])
        XCTAssertEqual(a.doc.displayText, text, "a reopen never touches text")
        XCTAssertEqual(note(a, n.id)?.status, .open)
        try await rig.settle()
        XCTAssertEqual(note(b, n.id)?.status, .open)
        await assertThrows(.notSettled) { try await a.doc.reopenMaughamNote(noteId: n.id, undoManager: nil) }

        um.undo()
        await a.doc.awaitPendingUndoWork()
        XCTAssertEqual(note(a, n.id)?.status, .settled)
        let stet = try XCTUnwrap(a.doc._opLogMirror.last)
        XCTAssertEqual(stet.kind, .annotationStet)
        XCTAssertEqual(stet.provenance?.userResponse, "Kept the version on the page.", "the answer it had")
    }

    // MARK: - Another device's answer (told-not-silent plan 3, Task 4)

    /// One line as the PHONE writes it (`AnnotationWriter.makeKeepThis` /
    /// `makeReopenMaughamNote`): its own file, chained and sealed by its own
    /// key, sent into this Mac's folder the way iCloud would.
    private func phoneLine(
        _ kind: OpKind, noteId: String, response: String?, to mac: SyncMac,
        identity: DeviceIdentity
    ) async throws {
        let url = try OpLogStore.opLogFileURL(
            forDocId: mac.doc.docId, deviceSlug: identity.slug, in: mac.dir)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let op = Op(
            opId: ULID.generate(), docId: mac.doc.docId, at: Date(),
            device: identity.deviceId, session: "phone-session", kind: kind,
            changes: [], sequence: nil,
            provenance: Op.Provenance(
                sessionId: "phone-session", sourceAnnotationId: noteId, userResponse: response,
                appVersion: "0.17.0", osVersion: "iOS 17.4"))
        let store = JSONLAppendStore<Op>(
            fileURL: url,
            chain: ChainPolicy(
                identity: identity, state: .shared,
                docId: mac.doc.docId, projectURL: mac.dir))
        try await store.append(op)
        try await store.appendSeal()
    }

    /// **A phone's Keep This settles the note on a Mac that already holds the
    /// chapter, through the ordinary external-change path and with no reload.**
    /// The phone's Reopen opens it again the same way.
    func test_aPhonesKeepThisSettlesTheNoteOnAnOpenMacWithNoReload() async throws {
        let (_, a, _, n) = try await collision()
        XCTAssertEqual(note(a, n.id)?.status, .open, "premise (and the memo is warm)")
        let page = a.page().map(\.text)
        let text = a.doc.displayText
        let phone = DeviceIdentity.softwareForTesting()

        try await phoneLine(
            .annotationStet, noteId: n.id, response: MaughamNotes.keptResponse,
            to: a, identity: phone)
        try await a.merge()
        XCTAssertEqual(note(a, n.id)?.status, .settled, "no reload: the same open Document")
        XCTAssertNotNil(note(a, n.id)?.answeredAt)
        XCTAssertEqual(a.page().map(\.text), page)
        XCTAssertEqual(a.doc.displayText, text)

        try await phoneLine(.annotationReopen, noteId: n.id, response: nil, to: a, identity: phone)
        try await a.merge()
        XCTAssertEqual(note(a, n.id)?.status, .open)
    }

    /// **The Mac's ⌘Z of its own Keep This, after a phone reopened the note,
    /// writes nothing**: the note is no longer settled, so the undo takes the
    /// drift decline (`.keepThis`) the Mac already has for an answer that
    /// moved, rather than a second reopen.
    func test_theMacsUndoOfKeepThisAfterAPhoneReopenedItWritesNothing() async throws {
        let (_, a, _, n) = try await collision()
        let um = UndoManager()
        try await a.doc.keepThis(noteId: n.id, undoManager: um)
        XCTAssertEqual(note(a, n.id)?.status, .settled)
        let phone = DeviceIdentity.softwareForTesting()
        try await phoneLine(.annotationReopen, noteId: n.id, response: nil, to: a, identity: phone)
        try await a.merge()
        XCTAssertEqual(note(a, n.id)?.status, .open, "premise: the phone's reopen landed")
        let lines = a.doc._opLogMirror.count

        XCTAssertTrue(um.canUndo, "the Mac's own answer is still on its stack")
        um.undo()
        await a.doc.awaitPendingUndoWork()

        XCTAssertEqual(a.doc._opLogMirror.count, lines, "no second reopen, nothing written")
        XCTAssertEqual(note(a, n.id)?.status, .open)
        XCTAssertEqual(a.doc._opLogMirror.last?.kind, .annotationReopen)
        XCTAssertEqual(a.doc._opLogMirror.last?.device, phone.deviceId, "still the phone's line")
    }

    func test_reopenAfterUseTheOtherFindsNoNoteAndLeavesTheOtherVersion() async throws {
        let (_, a, _, n) = try await collision()
        try await a.doc.useTheOther(noteId: n.id, undoManager: nil)
        let count = a.doc._opLogMirror.count
        await assertThrows(.unknownNote) { try await a.doc.reopenMaughamNote(noteId: n.id, undoManager: nil) }
        XCTAssertEqual(a.doc._opLogMirror.count, count)
        XCTAssertEqual(a.page().map(\.text), [n.replacedText, "Beta."])
    }

    // MARK: - Posture

    func test_aReaderWhoMayNotAuthorIsRefused() async throws {
        let (_, a, _, n) = try await collision()
        a.doc.stamp(localWritePermit: LocalWritePermit(
            permit: .reviewer, actor: .author, documentClass: .piece(a.doc.docId)))
        let count = a.doc._opLogMirror.count
        let text = a.doc.displayText
        for (label, act) in [
            ("keepThis", { try await a.doc.keepThis(noteId: n.id, undoManager: nil) }),
            ("useTheOther", { try await a.doc.useTheOther(noteId: n.id, undoManager: nil) }),
        ] as [(String, () async throws -> Void)] {
            do {
                try await act()
                XCTFail("\(label) was not refused")
            } catch is Document.PostureRefusal {
            } catch {
                XCTFail("\(label) threw \(error), not PostureRefusal")
            }
        }
        try await a.flush()
        XCTAssertEqual(a.doc._opLogMirror.count, count, "nothing written, not even a pending burst")
        XCTAssertEqual(a.doc.displayText, text)
        XCTAssertEqual(note(a, n.id)?.status, .open)
    }
}
