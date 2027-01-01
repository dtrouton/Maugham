import XCTest
@testable import MaughamCore
@testable import Maugham

/// Revert of an accepted suggestion that split its paragraph ("Two B." and
/// "Two C.") or emptied it. The accept writes one paragraph id; the next
/// typing anywhere makes the pieces paragraphs of their own, or drops the
/// emptied one. Revert puts back exactly what stood before, or refuses and
/// says so (`RevertPage.target(of:)`, the phone's too).
@MainActor
final class RevertSplitOrEmptiedTests: XCTestCase {

    private static let split = "Two B.\n\nTwo C."
    private static let changedSentence =
        "This change can't be reverted because the paragraphs it made have been changed since."
    private static let movedSentence = "The suggestion was left as it was — its paragraph has changed since."

    /// "One." / "Two." / "Three." with a suggestion on "Two." accepted on
    /// the first Mac.
    private func accepted(
        _ suggested: String, book: String = "One.\n\nTwo.\n\nThree.", on words: String = "Two.",
        macs: Int = 1, undo: UndoManager? = nil, comment: Bool = false
    ) async throws -> (rig: SyncRig, a: SyncMac, note: String) {
        let rig = try await SyncRig.book(book, macs: macs, prefix: "revert-split")
        let a = rig.macs[0]
        let pid = try XCTUnwrap(a.page().first { $0.text == words }?.id)
        if comment { _ = try await a.doc.addAnnotation(kind: .comment, paragraphId: pid, body: "keep me") }
        let note = try await a.doc.addAnnotation(
            kind: .suggestedChange, paragraphId: pid, body: "b", suggestedText: suggested)
        try await a.doc.acceptAnnotation(id: note, undoManager: undo)
        return (rig, a, note)
    }

    private func words(_ mac: SyncMac) -> [String] { mac.page().map(\.text) }

    private func status(_ mac: SyncMac, _ id: String) -> AnnotationStatus? {
        mac.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == id }?.status
    }

    private func press(_ mac: SyncMac, _ note: String, undo: UndoManager? = nil) async -> ResolveNoteVerbs.RevertPress {
        await ResolveNoteVerbs.revert(note, in: mac.doc, undoManager: undo, mayWrite: nil)
    }

    private func rowOffersRevert(_ mac: SyncMac, _ note: String) throws -> Bool {
        let ann = try XCTUnwrap(mac.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == note })
        return AnnotationRowPolicy.revertEnabled(
            ann, livePids: Set(mac.doc.sequence), refused: mac.doc.revertRefusals(),
            bringingBack: mac.doc.revertsBringingBack())
    }

    /// What the phone's Reopen & Revert is answered over the same log.
    private func phoneTarget(_ mac: SyncMac, _ note: String) throws -> SuggestionSplice.RevertTarget {
        let ops = mac.doc.opLogSnapshot
        let accept = try XCTUnwrap(SuggestionSplice.newestAppliedAccept(annotationId: note, in: ops))
        return SuggestionSplice.revertTarget(of: accept, in: Deriver.deriveWithSequenceFallback(ops: ops), ops: ops)
    }

    /// The page, the same read cold, after typing on, and after a reopen.
    private func assertPage(
        _ mac: SyncMac, _ want: [String], _ message: String = "", file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        XCTAssertEqual(words(mac), want, "the page. \(message)", file: file, line: line)
        try await mac.flush()
        let cold = try await mac.logged()
        XCTAssertEqual(cold, want.joined(separator: "\n\n"), "read cold. \(message)", file: file, line: line)
        await mac.doc.close()
        try await mac.open()
        XCTAssertEqual(words(mac), want, "reopened. \(message)", file: file, line: line)
    }

    private func notices(during body: () async throws -> Void) async rethrows -> [String] {
        var seen: [String] = []
        let token = NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let m = note.userInfo?[MaughamEvent.noticeMessageKey] as? String { seen.append(m) }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        try await body()
        return seen
    }

    private func refuses(
        _ mac: SyncMac, _ note: String, _ sentence: String, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await mac.flush()
        let page = words(mac), lines = mac.doc.opLogSnapshot.count
        XCTAssertFalse(try rowOffersRevert(mac, note), "the row draws Revert disabled", file: file, line: line)
        XCTAssertFalse(mac.doc.acceptedTextDrifted(annotationId: note), "refused: no confirm", file: file, line: line)
        var said: ResolveNoteVerbs.RevertPress?
        let posted = await notices { said = await press(mac, note) }
        XCTAssertEqual(said, .refused(sentence), file: file, line: line)
        XCTAssertEqual(posted, [sentence], file: file, line: line)
        XCTAssertEqual(words(mac), page, "the writer's words stay", file: file, line: line)
        XCTAssertEqual(mac.doc.opLogSnapshot.count, lines, "nothing written", file: file, line: line)
        XCTAssertEqual(status(mac, note), .accepted, file: file, line: line)
    }

    // MARK: - What the writer did just before the press

    private static let five = "One.\n\nTwo.\n\nThree.\n\nFour.\n\nFive."

    /// One edit as the editor reports it: `old` becomes `new`.
    private func edit(_ mac: SyncMac, _ old: String, _ new: String, act: CommittedEdit.Act = .typing,
                      file: StaticString = #filePath, line: UInt = #line) {
        let text = mac.doc.displayText
        guard let hit = text.range(of: old) else { return XCTFail("premise: \(text)", file: file, line: line) }
        let start = text[..<hit.lowerBound].utf16.count
        mac.edit([CommittedEdit(range: start..<(start + old.utf16.count), replacement: new, act: act)],
                 to: text.replacingCharacters(in: hit, with: new))
    }

    /// **A paragraph the writer has just deleted stays deleted** (review C1).
    /// A deletion leaves nothing in the pending buffer, so a Revert that
    /// saved first only for the buffer wrote its own order over it: the log
    /// held no removal, no later pause wrote one, and the paragraph came back
    /// at the next open. The same for a paragraph moved.
    func test_aDeletionNotYetSavedOutlivesTheRevert() async throws {
        for suggested in [Self.split, ""] {
            for reported in [false, true] {
                let leg = "\(suggested.isEmpty ? "emptied" : "split"), reported \(reported)"
                let (rig, a, note) = try await accepted(suggested, book: Self.five)
                a.type("Three.", "Three more.")
                try await a.flush()
                if reported { edit(a, "\n\nFive.", "") } else { a.type("\n\nFive.", "") }
                XCTAssertTrue(a.doc.pending.isEmpty(), "premise, \(leg): the deletion is in no pending entry")
                let pressed = await press(a, note)
                XCTAssertEqual(pressed, .done, leg)
                try await assertPage(a, ["One.", "Two.", "Three more.", "Four."], leg)
                await rig.closeAll()
            }
        }
        let (rig, a, note) = try await accepted(Self.split, book: Self.five)
        a.type("Three.", "Three more.")
        try await a.flush()
        edit(a, "\n\nFive.", "", act: .cut(token: "up"))
        a.edit([CommittedEdit(range: 0..<0, replacement: "Five.\n\n", act: .paste(token: "up"))],
               to: "Five.\n\n" + a.doc.displayText)
        let pressed = await press(a, note)
        XCTAssertEqual(pressed, .done)
        try await assertPage(a, ["Five.", "One.", "Two.", "Three more.", "Four."], "moved")
        await rig.closeAll()
    }

    /// The same by accept's ⌘Z, and a deletion before the Revert's own ⌘Z
    /// and before the next (a re-accept, then a revert of it).
    func test_aDeletionNotYetSavedOutlivesEveryUndo() async throws {
        for suggested in [Self.split, ""] {
            let um = UndoManager()
            let (rig, a, _) = try await accepted(suggested, book: Self.five, undo: um)
            a.type("Three.", "Three more.")
            try await a.flush()
            a.type("\n\nFive.", "")
            um.undo()
            await a.doc.awaitPendingUndoWork()
            try await assertPage(a, ["One.", "Two.", "Three more.", "Four."], "accept's undo")
            await rig.closeAll()

            let (second, b, note) = try await accepted(suggested, book: Self.five)
            b.type("Three.", "Three more.")
            let um2 = UndoManager()
            _ = await press(b, note, undo: um2)
            b.type("\n\nFive.", "")
            um2.undo()
            await b.doc.awaitPendingUndoWork()
            XCTAssertEqual(status(b, note), .accepted)
            b.type("\n\nFour.", "")
            um2.undo()   // the re-accept's own ⌘Z
            await b.doc.awaitPendingUndoWork()
            XCTAssertEqual(status(b, note), .open)
            try await assertPage(b, ["One.", "Two.", "Three more."], "the Revert's undo, twice")
            await second.closeAll()
        }
    }

    /// A deletion typed while the save before the Revert is still ending (its
    /// line down, its seal and sweep to come) is in no line: refused, and the
    /// next press writes it.
    func test_aDeletionTypedDuringTheSaveIsNotWrittenOver() async throws {
        let (rig, a, note) = try await accepted(Self.split, book: Self.five)
        a.type("Three.", "Three more.")
        a.doc.burstAppendDidLandForTesting = { a.type("\n\nFive.", "") }
        _ = await press(a, note)
        XCTAssertEqual(status(a, note), .accepted, "refused")
        let again = await press(a, note)
        XCTAssertEqual(again, .done)
        try await assertPage(a, ["One.", "Two.", "Three more.", "Four."])
        await rig.closeAll()
    }

    /// **The writer put the emptied paragraph back by hand** (review I1): the
    /// text already reads as before the accept, so the Revert reopens the
    /// note and writes no words, as where the paragraph itself was retyped.
    func test_aParagraphTheWriterPutBackIsNotDoubled() async throws {
        for retyped in ["One.\n\nTwo.\n\nThree more.", "One.\n\nNew.\n\nTwo.\n\nThree more."] {
            let (rig, a, note) = try await accepted("")
            a.type("Three.", "Three more.")
            try await a.flush()
            a.doc.setFullText(retyped)
            try await a.flush()
            let page = words(a)
            XCTAssertTrue(try rowOffersRevert(a, note))
            XCTAssertTrue(a.doc.acceptedTextDrifted(annotationId: note), "asked first, as for any suggestion")
            XCTAssertTrue(a.doc.revertLeavesTheWords(annotationId: note), "and told that nothing will change")
            let pressed = await press(a, note)
            XCTAssertEqual(pressed, .done)
            XCTAssertEqual(status(a, note), .open)
            let line = try XCTUnwrap(a.doc.opLogSnapshot.last { $0.kind == .claudeAcceptRevert })
            XCTAssertTrue(line.changes.isEmpty && line.sequence == nil, "no words written")
            try await assertPage(a, page, retyped)
            XCTAssertEqual(status(a, note), .open, "and the note stays open")
            await rig.closeAll()
        }
        // Elsewhere on the page it is another paragraph.
        let (rig, a, note) = try await accepted("")
        a.doc.setFullText("One.\n\nThree.\n\nTwo.")
        try await a.flush()
        let pressed = await press(a, note)
        XCTAssertEqual(pressed, .done)
        try await assertPage(a, ["One.", "Two.", "Three.", "Two."])
        await rig.closeAll()
    }

    /// Two splitting suggestions, the second on the first's piece, whose
    /// paragraph then holds two of its own (review M1a): "Revert anyway"
    /// would leave the first's other piece, so it is refused.
    func test_aSecondSplitOnAPieceRefusesTheFirstsRevert() async throws {
        let (rig, a, note) = try await accepted(Self.split)
        a.type("Three.", "Three more.")
        try await a.flush()
        let pid = try XCTUnwrap(a.page().first { $0.text == "Two B." }?.id)
        let second = try await a.doc.addAnnotation(
            kind: .suggestedChange, paragraphId: pid, body: "b", suggestedText: "X one.\n\nY two.")
        try await a.doc.acceptAnnotation(id: second)
        try await refuses(a, note, Self.changedSentence)
        let pressed = await press(a, second)
        XCTAssertEqual(pressed, .done)
        let first = await press(a, note)
        XCTAssertEqual(first, .done, "the second taken back, the first is whole again")
        try await assertPage(a, ["One.", "Two.", "Three more."])
        await rig.closeAll()
    }

    /// Reverted, accepted again by ⌘Z, then rewound to the first accept's
    /// pieces (review M1b): they are older than the second accept, and still
    /// the suggestion's.
    func test_piecesOfAnEarlierAcceptAreStillTheSuggestions() async throws {
        let (rig, a, note) = try await accepted(Self.split)
        a.type("Three.", "Three more.")
        try await a.flush()
        let moment = try XCTUnwrap(a.doc.opLogSnapshot.last?.opId)
        let um = UndoManager()
        _ = await press(a, note, undo: um)
        um.undo()
        await a.doc.awaitPendingUndoWork()
        a.type("One.", "One more.")
        try await a.flush()
        _ = try await a.doc.restoreToOp(opId: moment)
        XCTAssertEqual(words(a), ["One.", "Two B.", "Two C.", "Three more."], "premise")
        XCTAssertEqual(status(a, note), .accepted, "premise")
        let pressed = await press(a, note)
        XCTAssertEqual(pressed, .done)
        try await assertPage(a, ["One.", "Two.", "Three more."])
        await rig.closeAll()
    }

    /// **A paragraph a Revert brings back stays where the screen put it**,
    /// with a new one typed in the emptied place: read cold and reopened, the
    /// two had changed places. By Revert, by the accept's ⌘Z, and by a second
    /// ⌘Z after its ⇧⌘Z; emptied, and split with no piece under the accepted
    /// id, the new paragraph on either side.
    func test_aReturnBesideANewParagraphKeepsItsPlace() async throws {
        for (suggested, typed, want) in [
            ("", "One.\n\nMine.\n\nThree.\n\nFour.", ["One.", "Two.", "Mine.", "Three.", "Four."]),
            ("X\n\nY", "One.\n\nX\n\nY\n\nMine.\n\nThree.\n\nFour.", ["One.", "Two.", "Mine.", "Three.", "Four."]),
            ("X\n\nY", "One.\n\nMine.\n\nX\n\nY\n\nThree.\n\nFour.", ["One.", "Mine.", "Two.", "Three.", "Four."]),
        ] {
            for byUndo in [false, true] {
                let leg = "\(typed) by \(byUndo ? "undo" : "Revert")"
                let um = UndoManager()
                let (rig, a, note) = try await accepted(
                    suggested, book: "One.\n\nTwo.\n\nThree.\n\nFour.", undo: byUndo ? um : nil)
                let pid = try XCTUnwrap(a.doc.annotations(filter: AnnotationFilter(statuses: nil))
                    .first { $0.id == note }?.paragraphId)
                a.type("Four.", "Four")
                try await a.flush()
                a.doc.setFullText(typed)
                try await a.flush()
                XCTAssertFalse(a.doc.sequence.contains(pid), "premise, \(leg)")
                if byUndo {
                    um.undo()
                    await a.doc.awaitPendingUndoWork()
                    XCTAssertEqual(words(a), want, leg)
                    let cold = try await a.logged()
                    XCTAssertEqual(cold, want.joined(separator: "\n\n"), "read cold, \(leg)")
                    um.redo()
                    await a.doc.awaitPendingUndoWork()
                    XCTAssertEqual(status(a, note), .accepted, leg)
                    a.type("Four.", "Four more.")
                    try await a.flush()
                    let again = try await a.logged()
                    XCTAssertEqual(again, words(a).joined(separator: "\n\n"), "redone, read cold, \(leg)")
                    um.undo()
                    await a.doc.awaitPendingUndoWork()
                    try await assertPage(a, want.dropLast() + ["Four more."], "undone again, \(leg)")
                } else {
                    let pressed = await press(a, note)
                    XCTAssertEqual(pressed, .done, leg)
                    try await assertPage(a, want, leg)
                }
                XCTAssertEqual(status(a, note), .open, leg)
                await rig.closeAll()
            }
        }
    }

    /// ⇧⌘Z after a ⌘Z that was refused: the suggestion is still accepted, so
    /// there is nothing to do again, and its words are not written twice.
    func test_aRedoAfterARefusedUndoWritesNothing() async throws {
        let um = UndoManager()
        let (rig, a, note) = try await accepted("Two.\n\nAdded.", undo: um)
        a.type("Added.", "Added. Mine.")
        for (act, sentence) in [({ um.undo() }, Self.changedSentence), ({ um.redo() }, Self.movedSentence)] {
            let posted = await notices {
                act()
                await a.doc.awaitPendingUndoWork()
            }
            XCTAssertEqual(posted, [sentence])
        }
        XCTAssertEqual(status(a, note), .accepted)
        try await assertPage(a, ["One.", "Two.", "Added. Mine.", "Three."])
        await rig.closeAll()

        // Refused because this Mac might not write then, and may now: the
        // suggestion's words still stand, so the redo has nothing to write.
        for suggested in [Self.split, "Two!"] {
            let um = UndoManager()
            let (rig, a, _) = try await accepted("Three!", on: "Three.")
            let pid = try XCTUnwrap(a.page().first { $0.text == "Two." }?.id)
            let note = try await a.doc.addAnnotation(
                kind: .suggestedChange, paragraphId: pid, body: "b", suggestedText: suggested)
            var may = true
            try await a.doc.acceptAnnotation(id: note, undoManager: um, mayWrite: { may })
            let lines = a.doc.opLogSnapshot.count, page = words(a)
            may = false
            um.undo()
            await a.doc.awaitPendingUndoWork()
            may = true
            let posted = await notices {
                um.redo()
                await a.doc.awaitPendingUndoWork()
            }
            XCTAssertEqual(posted, [], "and nothing said of a change nobody made")
            XCTAssertEqual(status(a, note), .accepted)
            XCTAssertEqual(words(a), page)
            XCTAssertEqual(a.doc.opLogSnapshot.count, lines, "nothing written, \(suggested)")
            await rig.closeAll()
        }
    }

    /// The confirm says a Revert replaces the text only where it does.
    func test_theConfirmSaysWhatTheRevertDoes() async throws {
        let (rig, a, note) = try await accepted("Two!")
        a.type("Two!", "Two! More.")
        XCTAssertTrue(a.doc.acceptedTextDrifted(annotationId: note))
        XCTAssertFalse(a.doc.revertLeavesTheWords(annotationId: note))
        a.type("Two! More.", "Two.")
        XCTAssertTrue(a.doc.acceptedTextDrifted(annotationId: note))
        XCTAssertTrue(a.doc.revertLeavesTheWords(annotationId: note))
        XCTAssertEqual(SuggestionSplice.revertConfirmMessage(leavesTheWords: true),
                       "The text already reads as it did before the accept, so nothing in it will change. "
                       + "The suggestion will be open again.")
        XCTAssertTrue(SuggestionSplice.revertConfirmMessage(leavesTheWords: false).hasPrefix("Reverting will replace"))
        await rig.closeAll()
    }

    /// Two paragraphs that read alike, each emptied by its own suggestion,
    /// and one typed back: it is one note's original, never both's.
    func test_aParagraphPutBackByHandServesOneNote() async throws {
        for firstFirst in [true, false] {
            let (rig, a, one) = try await accepted("", book: "One.\n\nYes.\n\nYes.\n\nThree.", on: "Yes.")
            let pid = try XCTUnwrap(a.page().first { $0.text == "Yes." }?.id)
            let two = try await a.doc.addAnnotation(kind: .suggestedChange, paragraphId: pid, body: "b", suggestedText: "")
            try await a.doc.acceptAnnotation(id: two)
            a.type("Three.", "Three more.")
            try await a.flush()
            XCTAssertEqual(words(a), ["One.", "Three more."], "premise")
            a.doc.setFullText("One.\n\nYes.\n\nThree more.")
            try await a.flush()
            for note in firstFirst ? [one, two] : [two, one] {
                XCTAssertTrue(try rowOffersRevert(a, note))
                let pressed = await press(a, note)
                XCTAssertEqual(pressed, .done)
                XCTAssertEqual(status(a, note), .open)
            }
            try await assertPage(a, ["One.", "Yes.", "Yes.", "Three more."])
            await rig.closeAll()
        }
    }

    /// Rewound to just after an emptying accept that was reverted since
    /// (review M3): the suggestion is accepted there, so Revert is offered.
    func test_aRewindToTheEmptyingAcceptKeepsItsRevert() async throws {
        let (rig, a, note) = try await accepted("")
        let moment = try XCTUnwrap(a.doc.opLogSnapshot.last?.opId)
        a.type("Three.", "Three more.")
        try await a.flush()
        _ = await press(a, note)
        _ = try await a.doc.restoreToOp(opId: moment)
        XCTAssertEqual(status(a, note), .accepted)
        try await a.flush()
        XCTAssertEqual(status(a, note), .accepted, "after the next pause")
        let pressed = await press(a, note)
        XCTAssertEqual(pressed, .done)
        try await assertPage(a, ["One.", "Two.", "Three."])
        await rig.closeAll()
    }

    /// **A keystroke that can change no answer reads nothing** (review I2),
    /// with Settled open: in an old paragraph, or in a new one that reads as
    /// no piece before or after. One that makes or breaks a piece is seen.
    func test_aKeystrokeElsewhereReadsNothing() async throws {
        let (rig, a, note) = try await accepted(Self.split, book: Self.five)
        a.type("Five.", "Five.\n\nNew.")
        try await a.flush()
        XCTAssertEqual(a.doc.revertRefusals(), [:])
        let walks = a.doc.revertRefusalsWalksForTesting, work = a.doc.revertWorkForTesting
        for end in 1...20 {
            a.type("Four", "Four" + "x")
            _ = (a.doc.revertRefusals(), a.doc.revertsBringingBack())
            XCTAssertEqual(a.doc.revertWorkForTesting, work, "an old paragraph, key \(end)")
        }
        for end in 1...20 {
            a.type("New", "New" + "y")
            _ = (a.doc.revertRefusals(), a.doc.revertsBringingBack())
            XCTAssertEqual(a.doc.revertWorkForTesting, work + end, "a new one: itself, once a key")
        }
        XCTAssertEqual(a.doc.revertRefusalsWalksForTesting, walks, "no walk of the page or the log")
        a.type("Two C.", "Two C more.")
        XCTAssertEqual(a.doc.revertRefusals(), [note: .changed])
        a.type("Two C more.", "Two C.")
        XCTAssertEqual(a.doc.revertRefusals(), [:])
        // A Return re-reads the page, never the log.
        let lines = a.doc.opLogSnapshot.count, before = a.doc.revertWorkForTesting
        XCTAssertNotNil(a.doc.revertLog)
        let log = a.doc.revertLog
        a.type("Four", "Fo\n\nur")
        XCTAssertEqual(a.doc.revertRefusals(), [:])
        XCTAssertTrue(a.doc.revertLog === log, "\(lines) lines kept, \(a.doc.revertWorkForTesting - before) read")
        await rig.closeAll()
    }

    // MARK: - Beside other work

    /// A log an older build wrote: no order rule, no removals, no records.
    func test_aDocumentOpenedOnAnOldLog() async throws {
        for (suggested, seq, pieces) in [
            (Self.split, ["aaaa", "bbbb", "dddd", "cccc"], [("bbbb", "Two B."), ("dddd", "Two C.")]),
            ("", ["aaaa", "cccc"], []),
        ] {
            let (dir, url) = try makeTestProject(prefix: "revert-old-log", initialMd: "One.\n\nTwo.\n\nThree.")
            let docId = try resolveDocId(for: url)
            let store = OpLogStore(projectURL: dir)
            let note = ULID.generate()
            func old(_ id: String, _ kind: OpKind, _ changes: [(String, String?, String)], _ seq: [String]? = nil,
                     about: String? = nil) -> Op {
                Op(opId: id, docId: docId, at: Date(), device: "mac-a", session: "old", kind: kind,
                   changes: changes.map { .init(paragraphId: $0.0, prior: $0.1, next: $0.2) }, sequence: seq,
                   provenance: Op.Provenance(sessionId: "old", annotationBody: "b", sourceAnnotationId: about))
            }
            try await store.append(old(ULID.generate(), .bootstrap,
                                       [("aaaa", nil, "One."), ("bbbb", nil, "Two."), ("cccc", nil, "Three.")],
                                       ["aaaa", "bbbb", "cccc"]))
            try await store.append(old(note, .claudeSuggestion, [("bbbb", "Two.", suggested)]))
            try await store.append(old(ULID.generate(), .claudeAccept, [("bbbb", "Two.", suggested)], about: note))
            try await store.append(old(ULID.generate(), .typingBurst,
                                       pieces.map { ($0.0, nil, $0.1) } + [("cccc", "Three.", "Three more.")], seq))
            let a = SyncMac(device: "mac-a", dir: dir)
            try await a.open()
            XCTAssertFalse(a.doc.opLogSnapshot.contains { $0.orderRule != nil }, "premise: an old log")
            XCTAssertEqual(status(a, note), .accepted, "premise")
            XCTAssertTrue(try rowOffersRevert(a, note))
            let pressed = await press(a, note)
            XCTAssertEqual(pressed, .done)
            try await assertPage(a, ["One.", "Two.", "Three more."], "suggested \(suggested)")
            await a.doc.close()
        }
    }

    /// The scene the pieces stand in, cut and pasted at the end; and two
    /// other paragraphs joined.
    func test_piecesMovedTogether_andAJoinElsewhere() async throws {
        let (rig, a, note) = try await accepted(Self.split, book: Self.five)
        a.type("Three.", "Three more.")
        try await a.flush()
        let scene = "One.\n\nTwo B.\n\nTwo C.\n\n"
        edit(a, scene, "", act: .cut(token: "scene"))
        let end = a.doc.displayText.utf16.count
        a.edit([CommittedEdit(range: end..<end, replacement: "\n\nOne.\n\nTwo B.\n\nTwo C.", act: .paste(token: "scene"))],
               to: a.doc.displayText + "\n\nOne.\n\nTwo B.\n\nTwo C.")
        edit(a, "Four.\n\nFive.", "Four. Five.")
        XCTAssertEqual(words(a), ["Three more.", "Four. Five.", "One.", "Two B.", "Two C."], "premise")
        let pressed = await press(a, note)
        XCTAssertEqual(pressed, .done)
        try await assertPage(a, ["Three more.", "Four. Five.", "One.", "Two."])
        await rig.closeAll()
    }

    /// Translations: the original paragraph's own is current again, and a
    /// piece's asks for nothing once the piece has gone.
    func test_translationsOfThePieces() async throws {
        let (rig, a, note) = try await accepted(Self.split)
        a.type("Three.", "Three more.")
        try await a.flush()
        let page = a.page()
        func record(_ id: String, _ source: String, _ text: String) -> TranslationRecord {
            TranslationRecord(paragraphId: id, language: "es", text: text, sourceHash: TranslationHash.hash(source))
        }
        let records = [record(page[1].id, "Two.", "Dos."), record(page[2].id, "Two C.", "Dos C.")]
        _ = await press(a, note)
        let derived = TranslationDeriver.derive(
            records: records, sequence: a.doc.sequence, paragraphs: a.doc.paragraphs, language: "es")
        XCTAssertEqual(derived.entries.map(\.paragraphId), a.doc.sequence)
        XCTAssertEqual(derived.entries[1].translatedText, "Dos.")
        XCTAssertEqual(derived.entries[1].status, .fresh)
        XCTAssertEqual(derived.orphans.map(\.text), ["Dos C."], "kept, as for any paragraph that left, and asked for no more")
        await rig.closeAll()
    }

    /// History: the Revert is one line, and a rewind to it or to before it
    /// gives the page of that moment.
    func test_historyHoldsTheRevertAsOneMoment() async throws {
        for (suggested, before) in [(Self.split, ["One.", "Two B.", "Two C.", "Three more."]), ("", ["One.", "Three more."])] {
            let (rig, a, note) = try await accepted(suggested)
            a.type("Three.", "Three more.")
            try await a.flush()
            let lines = a.doc.opLogSnapshot.count
            _ = await press(a, note)
            let added = a.doc.opLogSnapshot.dropFirst(lines)
            XCTAssertEqual(added.filter { Deriver.appliesToManuscript($0.kind) }.map(\.kind), [.claudeAcceptRevert])
            let moment = try XCTUnwrap(added.first { $0.kind == .claudeAcceptRevert }?.opId)
            let ops = a.doc.opLogSnapshot
            func at(_ id: String) -> [String] {
                let state = Deriver.derive(ops: ops, upTo: .atOp(opId: id, at: Date()))
                return state.sequence.map { state.paragraphs[$0] ?? "" }
            }
            XCTAssertEqual(at(moment), ["One.", "Two.", "Three more."])
            XCTAssertEqual(at(ops[lines - 1].opId), before)
            a.type("One.", "One more.")
            _ = try await a.doc.restoreToOp(opId: moment)
            try await assertPage(a, ["One.", "Two.", "Three more."])
            await rig.closeAll()
        }
    }

    // MARK: - Still as the accept wrote it

    func test_revertTakesOutEveryPieceWhateverWasTypedElsewhere() async throws {
        for saved in [true, false] {
            let (rig, a, note) = try await accepted(Self.split)
            a.type("Three.", "Three more.")
            if saved { try await a.flush() }
            XCTAssertEqual(words(a), ["One.", "Two B.", "Two C.", "Three more."], "premise: two paragraphs")
            XCTAssertTrue(try rowOffersRevert(a, note))
            XCTAssertFalse(a.doc.acceptedTextDrifted(annotationId: note), "nothing the writer changed: no confirm")
            let pressed = await press(a, note)
            XCTAssertEqual(pressed, .done)
            XCTAssertEqual(status(a, note), .open)
            try await assertPage(a, ["One.", "Two.", "Three more."], "saved \(saved)")
            a.type("One.", "One more.")
            try await assertPage(a, ["One more.", "Two.", "Three more."], "typing on, saved \(saved)")
            await rig.closeAll()
        }
    }

    /// A note on a piece the Revert takes out is archived at the next pause,
    /// as for any paragraph that leaves (RULING-32); the accepted one's stays.
    func test_aNoteOnAPieceTakenOutIsArchived() async throws {
        let (rig, a, note) = try await accepted(Self.split)
        a.type("Three.", "Three more.")
        try await a.flush()
        let piece = try XCTUnwrap(a.page().first { $0.text == "Two C." }?.id)
        let onPiece = try await a.doc.addAnnotation(kind: .comment, paragraphId: piece, body: "p")
        let pressed = await press(a, note)
        XCTAssertEqual(pressed, .done)
        try await a.flush()
        XCTAssertEqual(status(a, onPiece), .archived)
        XCTAssertEqual(status(a, note), .open)
        await rig.closeAll()
    }

    /// Short pieces: the word matcher keeps neither under the accepted id,
    /// so the paragraph itself has left the page and comes back.
    func test_revertBringsTheParagraphBackWhereNoPieceKeptItsId() async throws {
        let (rig, a, note) = try await accepted("X\n\nY")
        let pid = a.doc.sequence[1]
        a.type("Three.", "Three more.")
        try await a.flush()
        XCTAssertEqual(words(a), ["One.", "X", "Y", "Three more."], "premise")
        XCTAssertFalse(a.doc.sequence.contains(pid), "premise: no piece kept the accepted id")
        await a.doc.close()
        try await a.open()
        let pressed = await press(a, note)
        XCTAssertEqual(pressed, .done)
        XCTAssertEqual(a.doc.sequence.dropFirst().first, pid, "the original paragraph, itself")
        let ann = a.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == note }
        XCTAssertEqual(ann?.paragraphId, pid, "the note stands on it, not on the piece that went")
        try await a.flush()
        XCTAssertEqual(status(a, note), .open, "and no sweep archives it")
        try await assertPage(a, ["One.", "Two.", "Three more."])
        await rig.closeAll()
    }

    func test_revertBringsAnEmptiedParagraphBackInItsPlace() async throws {
        for saved in [true, false] {
            let (rig, a, note) = try await accepted("", comment: true)
            let pid = a.doc.sequence[1]
            a.type("Three.", "Three more.")
            if saved { try await a.flush() }
            XCTAssertEqual(words(a), ["One.", "Three more."], "premise: the emptied paragraph is gone")
            XCTAssertTrue(try rowOffersRevert(a, note), "offered though its paragraph is off the page")
            XCTAssertFalse(a.doc.acceptedTextDrifted(annotationId: note))
            let pressed = await press(a, note)
            XCTAssertEqual(pressed, .done)
            XCTAssertEqual(a.doc.sequence[1], pid, "the original paragraph, itself")
            XCTAssertEqual(status(a, note), .open)
            let comment = a.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.body == "keep me" }
            XCTAssertEqual(comment?.status, .open, "its notes come back with it")
            try await assertPage(a, ["One.", "Two.", "Three more."], "saved \(saved)")
            await rig.closeAll()
        }
    }

    /// First on the page; and with its neighbours gone, by the one that is
    /// left; with none left, told.
    func test_anEmptiedParagraphsPlace() async throws {
        let (first, a, note) = try await accepted("", on: "One.")
        a.type("Three.", "Three more.")
        let pressed = await press(a, note)
        XCTAssertEqual(pressed, .done)
        try await assertPage(a, ["One.", "Two.", "Three more."])
        await first.closeAll()

        let (gone, b, second) = try await accepted("")
        b.doc.setFullText("Three.")
        try await b.flush()
        let again = await press(b, second)
        XCTAssertEqual(again, .done)
        try await assertPage(b, ["Two.", "Three."], "before the paragraph that followed it")
        await gone.closeAll()

        let (none, c, third) = try await accepted("")
        c.doc.setFullText("Wholly different prose about ships.")
        for id in c.doc.sequence { c.doc.deleteParagraph(id: id) }
        _ = c.doc.insertParagraph(after: nil, text: "New.")
        try await refuses(c, third, SuggestionSplice.revertGoneSentence())
        await none.closeAll()
    }

    /// The old way of writing it: a log with an accept from before this
    /// change, read by a second Mac that never saw the typing.
    func test_theOtherMacRevertsAndBothShowOnePage() async throws {
        for (suggested, reshaped) in [(Self.split, ["One.", "Two B.", "Two C.", "Three more."]), ("", ["One.", "Three more."])] {
            let (rig, a, note) = try await accepted(suggested, macs: 2)
            let b = rig.macs[1]
            a.type("Three.", "Three more.")
            try await rig.settle()
            XCTAssertEqual(words(b), reshaped, "premise")
            let pressed = await press(b, note)
            XCTAssertEqual(pressed, .done)
            try await rig.settle()
            XCTAssertEqual(words(a), ["One.", "Two.", "Three more."])
            XCTAssertEqual(status(a, note), .open)
            XCTAssertTrue(a.losses.isEmpty && b.losses.isEmpty, "no loss is reported for the suggestion's own words")
            try await assertPage(a, ["One.", "Two.", "Three more."])
            try await assertPage(b, ["One.", "Two.", "Three more."])
            await rig.closeAll()
        }
    }

    /// A word typed in a piece on another Mac, unseen here, comes back
    /// (RULING-68): the revert took only the words it saw.
    func test_anotherMacsUnseenWordsInAPieceComeBack() async throws {
        let (rig, a, note) = try await accepted(Self.split, macs: 2)
        let b = rig.macs[1]
        a.type("Three.", "Three more.")
        try await rig.settle()
        b.type("Two C.", "Two C, and rain.")
        try await b.flush()
        let pressed = await press(a, note)
        XCTAssertEqual(pressed, .done)
        try await rig.settle()
        XCTAssertEqual(words(a), words(b))
        XCTAssertTrue(words(a).contains("Two C, and rain."), "\(words(a))")
        await rig.closeAll()
    }

    // MARK: - The writer changed it

    func test_aChangedPieceIsRefusedAndTold() async throws {
        let acts: [(String, (SyncMac) -> Void)] = [
            ("the second half edited", { $0.type("Two C.", "Two C more.") }),
            ("the first half edited", { $0.type("Two B.", "Two B more.") }),
            ("words between the halves", { $0.type("Two B.", "Two B.\n\nBetween.") }),
            ("the halves joined", { $0.type("Two B.\n\nTwo C.", "Two B. Two C.") }),
            ("a half cut in two", { $0.type("Two C.", "Two\n\nC.") }),
            ("the first half deleted", { $0.doc.setFullText("One.\n\nTwo C.\n\nThree.") }),
            ("the second half deleted", { $0.doc.setFullText("One.\n\nTwo B.\n\nThree.") }),
            ("the second half moved to the end", {
                $0.doc.setFullText("One.\n\nTwo B.\n\nThree.\n\nTwo C.") }),
        ]
        for (act, change) in acts {
            let (rig, a, note) = try await accepted(Self.split)
            a.type("One.", "One more.")
            try await a.flush()
            a.type("One more.", "One.")
            try await a.flush()
            change(a)
            try await a.flush()
            let ops = a.doc.opLogSnapshot.count
            let page = words(a)
            if a.doc.acceptedTextDrifted(annotationId: note) {
                // Only the accepted paragraph itself is left of the
                // suggestion, so the drift confirm asks, as for any edit.
                XCTAssertTrue(["the halves joined", "the second half deleted"].contains(act), act)
            } else {
                var said: ResolveNoteVerbs.RevertPress?
                let posted = await notices { said = await press(a, note) }
                guard case .refused(let sentence)? = said else { XCTFail("\(act): \(String(describing: said))"); continue }
                XCTAssertEqual(posted, [sentence], act)
                XCTAssertFalse(try rowOffersRevert(a, note), act)
            }
            XCTAssertEqual(words(a), page, act)
            XCTAssertEqual(a.doc.opLogSnapshot.count, ops, act)
            await rig.closeAll()
        }
    }

    func test_theChangedSentence_andChangingItBackOffersRevertAgain() async throws {
        let (rig, a, note) = try await accepted(Self.split)
        a.type("Two C.", "Two C more.")
        try await refuses(a, note, Self.changedSentence)
        a.type("Two C more.", "Two C.")
        XCTAssertTrue(try rowOffersRevert(a, note), "unsaved, and the memo reads the words")
        let pressed = await press(a, note)
        XCTAssertEqual(pressed, .done)
        try await assertPage(a, ["One.", "Two.", "Three."])
        await rig.closeAll()
    }

    /// Two copies of a piece side by side (two Macs that each split the
    /// paragraph before they synced): which is the accept's is not known.
    func test_aSecondCopyOfAPieceIsRefused() async throws {
        let (rig, a, note) = try await accepted(Self.split)
        a.type("Two C.", "Two C.\n\nTwo C.")
        try await refuses(a, note, Self.changedSentence)
        await rig.closeAll()
    }

    /// A piece that reads the same as the writer's own next paragraph: which
    /// of the two is the accept's cannot be told, so neither is taken out.
    func test_theWritersOwnOlderParagraphIsNeverTakenOut() async throws {
        let (rig, a, note) = try await accepted("Two B.\n\nThree.")
        a.type("One.", "One more.")
        try await a.flush()
        XCTAssertEqual(words(a), ["One more.", "Two B.", "Three.", "Three."], "premise")
        try await refuses(a, note, Self.changedSentence)
        await rig.closeAll()
    }

    /// A paragraph the writer deleted themselves: refused and told.
    func test_aDeletedParagraphsRevertIsTold() async throws {
        let (rig, a, note) = try await accepted("Two!")
        a.doc.setFullText("One.\n\nThree.")
        try await refuses(a, note, SuggestionSplice.revertGoneSentence())
        await rig.closeAll()
    }

    // MARK: - Undo and redo

    func test_undoOfTheAccept_andItsRedo() async throws {
        for (suggested, back) in [(Self.split, ["One.", "Two B.\n\nTwo C.", "Three."]), ("", ["One.", "", "Three."])] {
            let um = UndoManager()
            let (rig, a, note) = try await accepted(suggested, undo: um)
            // Typed and typed back: the page reads as accepted, reshaped.
            a.type("Three.", "Three more.")
            try await a.flush()
            a.type("Three more.", "Three.")
            um.undo()
            await a.doc.awaitPendingUndoWork()
            XCTAssertEqual(words(a), ["One.", "Two.", "Three."])
            XCTAssertEqual(status(a, note), .open)
            XCTAssertTrue(um.canRedo)
            um.redo()
            await a.doc.awaitPendingUndoWork()
            XCTAssertEqual(words(a), back)
            XCTAssertEqual(status(a, note), .accepted)
            let pressed = await press(a, note)
            XCTAssertEqual(pressed, .done)
            try await assertPage(a, ["One.", "Two.", "Three."])
            await rig.closeAll()
        }
    }

    func test_undoOfTheRevert_andRevertAgain() async throws {
        for (suggested, back) in [(Self.split, ["One.", "Two B.\n\nTwo C.", "Three more."]),
                                  ("X\n\nY", ["One.", "X\n\nY", "Three more."]), ("", ["One.", "", "Three more."])] {
            let (rig, a, note) = try await accepted(suggested)
            a.type("Three.", "Three more.")
            // Reopened: the log's own account of where the paragraph went
            // (guessed away) is what this Mac holds when Revert is pressed.
            try await a.flush()
            await a.doc.close()
            try await a.open()
            let um = UndoManager()
            let pressed = await press(a, note, undo: um)
            XCTAssertEqual(pressed, .done)
            XCTAssertEqual(words(a), ["One.", "Two.", "Three more."])
            let posted = await notices {
                um.undo()
                await a.doc.awaitPendingUndoWork()
            }
            XCTAssertEqual(posted, [])
            XCTAssertEqual(words(a), back, "the suggestion's words, once")
            XCTAssertEqual(status(a, note), .accepted)
            a.type("One.", "One more.")
            try await a.flush()
            let again = await press(a, note)
            XCTAssertEqual(again, .done)
            try await assertPage(a, ["One more.", "Two.", "Three more."])
            await rig.closeAll()
        }
    }

    /// ⌘Z of an accept over words changed since writes nothing and says so,
    /// split or whole; and so does ⌘Z of a Revert.
    func test_anUndoOverChangedWordsIsTold() async throws {
        for (suggested, old, new, sentence) in [
            (Self.split, "Two C.", "Two C more.", Self.changedSentence), ("Two!", "Two!", "Two! More.", Self.movedSentence),
        ] {
            let um = UndoManager()
            let (rig, a, note) = try await accepted(suggested, undo: um)
            a.type(old, new)
            let page = words(a)
            let posted = await notices {
                um.undo()
                await a.doc.awaitPendingUndoWork()
            }
            XCTAssertEqual(posted, [sentence])
            XCTAssertEqual(words(a), page)
            XCTAssertEqual(status(a, note), .accepted)
            await rig.closeAll()
        }

        let (rig, a, note) = try await accepted("Two!")
        let um = UndoManager()
        _ = await press(a, note, undo: um)
        a.type("Two.", "Two, mine.")
        let posted = await notices {
            um.undo()
            await a.doc.awaitPendingUndoWork()
        }
        XCTAssertEqual(posted, [Self.movedSentence])
        XCTAssertEqual(words(a), ["One.", "Two, mine.", "Three."])
        await rig.closeAll()
    }

    // MARK: - One answer for both apps

    func test_thePhoneIsAnsweredAsTheMac() async throws {
        for suggested in [Self.split, ""] {
            let (rig, a, note) = try await accepted(suggested)
            a.type("Three.", "Three more.")
            try await a.flush()
            guard case .paragraphs(let rewrite) = try phoneTarget(a, note) else {
                XCTFail("\(try phoneTarget(a, note))"); continue
            }
            XCTAssertEqual(rewrite.returns, suggested.isEmpty)
            let pressed = await press(a, note)
            XCTAssertEqual(pressed, .done)
            XCTAssertEqual(a.doc.sequence, rewrite.order)
            await rig.closeAll()
        }
        let (rig, a, note) = try await accepted(Self.split)
        a.type("Two C.", "Two C more.")
        try await a.flush()
        XCTAssertEqual(try phoneTarget(a, note), .reshaped(.changed))
        await rig.closeAll()
    }
}
