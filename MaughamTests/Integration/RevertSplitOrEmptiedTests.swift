import XCTest
@testable import MaughamCore
@testable import Maugham

/// Revert of an accepted suggestion that split its paragraph ("Two B." and
/// "Two C.") or emptied it. The accept writes one paragraph id; the next
/// typing anywhere makes the pieces paragraphs of their own, or drops the
/// emptied one. Revert puts back exactly what stood before, or refuses and
/// says so (`SuggestionSplice.reshapedByItsAccept`, the phone's too).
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
