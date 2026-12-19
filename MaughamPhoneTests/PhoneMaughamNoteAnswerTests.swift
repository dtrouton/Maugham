import XCTest
@testable import MaughamCore
@testable import MaughamPhone

/// Told-not-silent plan 3, Task 4: the phone answers one of Maugham's notes
/// with Keep This and reopens one it answered. The answer is one existing
/// op-log line (a stet naming the note, then a reopen), written chained and
/// sealed like `archive`'s, never any manuscript text.
@MainActor
final class PhoneMaughamNoteAnswerTests: XCTestCase {
    private var book: PhoneNarrowedBook!
    private var docId: String { PhoneNarrowedBook.docId }

    override func setUp() async throws {
        book = try PhoneNarrowedBook()
        try book.writeRegister()
        try book.writeFile(by: book.root.author, ops: [
            book.typing("01B000000000000000000000A1", .bootstrap, by: book.root.author, at: 1,
                        [("pppp", nil, "One.")], seq: ["pppp"], created: ["pppp"]),
            book.typing("01B000000000000000000000A2", .typingBurst, by: book.root.author, at: 2,
                        [("pppp", "One.", "One A.")]),
        ])
        try book.writeFile(by: book.denverPhone, ops: [
            book.typing("01B000000000000000000000A3", .typingBurst, by: book.denverPhone, at: 3,
                        [("pppp", "One.", "One B.")]),
        ])
    }

    override func tearDown() async throws {
        book?.remove()
        book = nil
    }

    private func writer() -> AnnotationWriter {
        AnnotationWriter(
            projectRoot: book.projectURL, docId: docId, identity: book.denverPhone,
            appVersion: "0.17.0", osVersion: "iOS 17.4")
    }

    private func notes() async throws -> [MaughamNote] {
        let judged = try await book.phoneRead(as: book.denverPhone)
        return AnnotationLoading.read(judged, docId: docId).notes
    }

    private func theNote() async throws -> MaughamNote {
        let all = try await notes()
        XCTAssertEqual(all.count, 1)
        return try XCTUnwrap(all.first)
    }

    private func phoneFileLines() throws -> [Data] {
        let url = try OpLogStore.opLogFileURL(
            forDocId: docId, deviceSlug: book.denverPhone.slug, in: book.projectURL)
        return try Data(contentsOf: url)
            .split(separator: 0x0A, omittingEmptySubsequences: false)
            .filter { !$0.isEmpty }.map { Data($0) }
    }

    // MARK: - The line

    func test_keepThisIsAStetNamingTheNoteCarryingTheKeptSentenceAndNoText() async throws {
        let note = try await theNote()
        XCTAssertEqual(note.status, .open)
        let op = try await writer().keepThis(note, noteId: note.id, docId: docId)
        XCTAssertEqual(op.kind, .annotationStet)
        XCTAssertEqual(op.provenance?.sourceAnnotationId, note.id)
        XCTAssertEqual(op.provenance?.userResponse, MaughamNotes.keptResponse)
        XCTAssertEqual(MaughamNotes.keptResponse, "Kept the version on the page.")
        XCTAssertTrue(op.changes.isEmpty, "no manuscript text is written for a note")
        XCTAssertNil(op.sequence)
    }

    func test_keepBothIsTheSameStetCarryingTheKeptBothSentence() async throws {
        let replaced = try await theNote()
        // The builder's shape, on a possible duplicate (Keep Both's kind).
        let note = MaughamNote(
            id: replaced.id, kind: .possibleDuplicate(.init(text: "One B.", reMintOpId: "01B000000000000000000000A3")),
            paragraphId: "pppp", createdAt: replaced.createdAt, status: .open, answeredAt: nil)
        let op = try await writer().keepBoth(note, noteId: note.id, docId: docId)
        XCTAssertEqual(op.kind, .annotationStet)
        XCTAssertEqual(op.provenance?.sourceAnnotationId, note.id)
        XCTAssertEqual(op.provenance?.userResponse, MaughamNotes.keptBothResponse)
        XCTAssertEqual(MaughamNotes.keptBothResponse, "Kept both.")
        XCTAssertTrue(op.changes.isEmpty)
    }

    func test_theLineIsChainedAndSealedLikeArchives() async throws {
        let note = try await theNote()
        let before = try phoneFileLines()
        _ = try await writer().keepThis(note, noteId: note.id, docId: docId)
        let lines = try phoneFileLines()
        XCTAssertEqual(lines.count, before.count + 2, "the op and the seal that settles it")
        let op = lines[lines.count - 2]
        let seal = try XCTUnwrap(OpLogChain.Seal.parse(lines[lines.count - 1]))
        XCTAssertTrue(seal.verifies())
        XCTAssertEqual(seal.key, book.denverPhone.fingerprint)
        XCTAssertEqual(seal.head, OpLogChain.lineHash(op))
        XCTAssertEqual(OpLogChain.prev(ofLine: op) ?? nil,
                       OpLogChain.lineHash(before[before.count - 1]),
                       "chained onto the file's head")
    }

    func test_keepThenReopenRoundTripsThroughCoreDerive() async throws {
        let note = try await theNote()
        _ = try await writer().keepThis(note, noteId: note.id, docId: docId)
        let kept = try await theNote()
        XCTAssertEqual(kept.status, .settled)
        XCTAssertEqual(kept.id, note.id, "the note keeps its id once answered")

        let reopen = try await writer().reopenMaughamNote(noteId: note.id, docId: docId)
        XCTAssertEqual(reopen.kind, .annotationReopen)
        XCTAssertEqual(reopen.provenance?.sourceAnnotationId, note.id)
        XCTAssertTrue(reopen.changes.isEmpty)
        let again = try await theNote()
        XCTAssertEqual(again.status, .open)
    }

    func test_aNoteIdThatIsNotANoteOrAnotherDocumentIsRefusedAndWritesNothing() async throws {
        let note = try await theNote()
        let before = try phoneFileLines().count
        do {
            _ = try await writer().keepThis(note, noteId: "01B000000000000000000000A9", docId: docId)
            XCTFail("not a note id")
        } catch AnnotationWriter.WriteError.noteChanged {}
        do {
            _ = try await writer().keepThis(note, noteId: note.id, docId: "doc-other0001")
            XCTFail("another document")
        } catch AnnotationWriter.WriteError.noteChanged {}
        XCTAssertEqual(try phoneFileLines().count, before)
    }

    /// **#170 N6: the phone's builders ask Core's question, as the Mac's
    /// verbs do** (tripwire 19): a note the log no longer derives, one
    /// already answered, or one of the other kind takes no stet.
    func test_aGoneSettledOrOtherKindNoteIsRefusedAndWritesNothing() async throws {
        let note = try await theNote()
        let before = try phoneFileLines().count
        for (attempt, why) in [
            ({ try await self.writer().keepThis(nil, noteId: note.id, docId: self.docId) }, "a note no longer there"),
            ({ try await self.writer().keepBoth(note, noteId: note.id, docId: self.docId) }, "Keep Both on a replaced version"),
        ] as [(() async throws -> Op, String)] {
            do {
                _ = try await attempt()
                XCTFail(why)
            } catch AnnotationWriter.WriteError.noteChanged {}
        }
        XCTAssertEqual(try phoneFileLines().count, before, "nothing written")

        _ = try await writer().keepThis(note, noteId: note.id, docId: docId)
        let kept = try await theNote()
        XCTAssertEqual(kept.status, .settled, "premise")
        let afterKeep = try phoneFileLines().count
        do {
            _ = try await writer().keepThis(kept, noteId: kept.id, docId: docId)
            XCTFail("already answered")
        } catch AnnotationWriter.WriteError.noteChanged {}
        XCTAssertEqual(try phoneFileLines().count, afterKeep, "no second stet")
    }

    // MARK: - The door

    /// A perform re-asks and refuses with the dispose sentence where dispose
    /// is refused — the write closure never runs.
    func test_performRefusesKeepThisWhereDisposeIsRefusedAndWritesNothing() async throws {
        let note = try await theNote()
        let reviewer = Posture(LocalWritePermit(
            permit: .reviewer, actor: .author, documentClass: .piece(docId)))
        let cache = PhonePosture(prepare: { _ in }, ask: { _, _, _ in reviewer })
        var wrote = false
        let before = try phoneFileLines().count
        let outcome = try await cache.perform(
            .keepNote, forDocId: docId, in: book.projectURL
        ) {
            wrote = true
            _ = try await self.writer().keepThis(note, noteId: note.id, docId: self.docId)
        }
        XCTAssertFalse(wrote)
        XCTAssertEqual(outcome.refusal, PhonePosture.refusal(.keepNote, under: reviewer))
        XCTAssertEqual(outcome.refusal, PhonePosture.refusal(.archive, under: reviewer),
                       "the dispose sentence, whichever dispose verb was pressed")
        XCTAssertEqual(try phoneFileLines().count, before)
        let still = try await theNote()
        XCTAssertEqual(still.status, .open)
    }

    func test_performWritesWhereDisposeIsOffered() async throws {
        let note = try await theNote()
        let author = Posture(LocalWritePermit(
            permit: .bookAuthor, actor: .author, documentClass: .piece(docId)))
        let cache = PhonePosture(prepare: { _ in }, ask: { _, _, _ in author })
        let outcome = try await cache.perform(
            .keepNote, forDocId: docId, in: book.projectURL
        ) {
            _ = try await self.writer().keepThis(note, noteId: note.id, docId: self.docId)
        }
        XCTAssertNil(outcome.refusal)
        let kept = try await theNote()
        XCTAssertEqual(kept.status, .settled)
    }

    func test_performRefusesReopenWhereDisposeIsRefusedAndWritesNothing() async throws {
        let note = try await theNote()
        _ = try await writer().keepThis(note, noteId: note.id, docId: docId)
        let reviewer = Posture(LocalWritePermit(
            permit: .reviewer, actor: .author, documentClass: .piece(docId)))
        let cache = PhonePosture(prepare: { _ in }, ask: { _, _, _ in reviewer })
        var wrote = false
        let before = try phoneFileLines().count
        let outcome = try await cache.perform(
            .reopenNote, forDocId: docId, in: book.projectURL
        ) {
            wrote = true
            _ = try await self.writer().reopenMaughamNote(noteId: note.id, docId: self.docId)
        }
        XCTAssertFalse(wrote)
        XCTAssertEqual(outcome.refusal, PhonePosture.refusal(.reopenNote, under: reviewer))
        XCTAssertEqual(outcome.refusal, PhonePosture.refusal(.archive, under: reviewer))
        XCTAssertEqual(try phoneFileLines().count, before)
        let still = try await theNote()
        XCTAssertEqual(still.status, .settled)
    }

    func test_performReopensWhereDisposeIsOffered() async throws {
        let note = try await theNote()
        _ = try await writer().keepThis(note, noteId: note.id, docId: docId)
        let author = Posture(LocalWritePermit(
            permit: .bookAuthor, actor: .author, documentClass: .piece(docId)))
        let cache = PhonePosture(prepare: { _ in }, ask: { _, _, _ in author })
        let outcome = try await cache.perform(
            .reopenNote, forDocId: docId, in: book.projectURL
        ) {
            _ = try await self.writer().reopenMaughamNote(noteId: note.id, docId: self.docId)
        }
        XCTAssertNil(outcome.refusal)
        let reopened = try await theNote()
        XCTAssertEqual(reopened.status, .open)
    }

    /// The other direction of the round trip: a stet in the MAC's shape (as
    /// `Document.keepThis` writes it: no app or OS version, its own device
    /// file) is read by the phone's judged read and shows the note settled.
    func test_aStetInTheMacsShapeShowsTheNoteSettledOnThePhone() async throws {
        let note = try await theNote()
        let mac = book.root.author
        let stet = Op(
            opId: ULID.generate(), docId: docId, at: Date(timeIntervalSince1970: 400),
            device: mac.deviceId, session: "mac-session", kind: .annotationStet,
            changes: [], sequence: nil,
            provenance: Op.Provenance(
                sessionId: "mac-session", sourceAnnotationId: note.id,
                userResponse: MaughamNotes.keptResponse))
        let url = try OpLogStore.opLogFileURL(
            forDocId: docId, deviceSlug: mac.slug, in: book.projectURL)
        let store = JSONLAppendStore<Op>(
            fileURL: url,
            chain: ChainPolicy(
                identity: mac, state: .shared, docId: docId, projectURL: book.projectURL))
        try await store.append(stet)
        try await store.appendSeal()

        let seen = try await theNote()
        XCTAssertEqual(seen.id, note.id)
        XCTAssertEqual(seen.status, .settled)
    }
}
