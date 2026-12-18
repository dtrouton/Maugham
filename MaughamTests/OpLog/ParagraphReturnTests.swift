import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A paragraph that left the page comes back as itself** (recorded, not
/// guessed, plan 1 Task 5; design part 3, "Notes come back with the
/// paragraph"). ⌘Z of a deletion, a cut pasted elsewhere, a line emptied and
/// retyped: the door answers `.returned(id)`, `Document.returnParagraph` puts
/// the id back, the next burst writes the paragraph's words with a `restored`
/// mark (a mark alone brings nothing back into play), and every note the
/// deletion sweep archived on it is reopened by Maugham's own line. The
/// writer's own archives stay archived (RULING-23).
@MainActor
final class ParagraphReturnTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    private var rig: SyncRig?

    override func tearDown() async throws {
        await rig?.closeAll()
        rig = nil
    }

    private func open(_ md: String) async throws -> Document {
        let (_, url) = try makeTestProject(prefix: "return", initialMd: md)
        return try await Document.load(url: url, device: "test", session: "s", presenter: nil,
                                       burstIdle: .seconds(3600), burstMax: .seconds(3600))
    }

    private static let three = "Alpha.\n\nBeta.\n\nGamma."

    /// Beta deleted through the door (select it with its blank line, delete).
    private func deleteBeta(_ doc: Document) {
        doc.recordCommittedEdit(CommittedEdit(range: 6..<13, replacement: "", act: .typing))
        doc.setFullText("Alpha.\n\nGamma.")
    }

    /// ⌘Z of that deletion, as the editor reports it.
    private func undoBeta(_ doc: Document) {
        doc.recordCommittedEdit(CommittedEdit(range: 6..<6, replacement: "\n\nBeta.", act: .undo))
        doc.setFullText(Self.three)
    }

    private func status(_ doc: Document, _ note: String) -> AnnotationStatus? {
        doc.annotations(filter: .init(statuses: nil)).first { $0.id == note }?.status
    }

    /// What a cold open of the log derives (History reads the same lines).
    private func derived(_ doc: Document) async throws -> Deriver.DerivedState {
        Document.reconcile(derived: Deriver.deriveWithSequenceFallback(ops: try await doc.opLog()))
    }

    /// Every id any line of the log ever gave words to.
    private func idsEverGivenText(_ doc: Document) async throws -> Set<String> {
        Set(try await doc.opLog().filter { Deriver.appliesToManuscript($0.kind) }
            .flatMap { $0.changes.map(\.paragraphId) })
    }

    private func reopens(_ doc: Document, of note: String) async throws -> [Op] {
        try await doc.opLog().filter {
            $0.kind == .annotationReopen && $0.provenance?.sourceAnnotationId == note
        }
    }

    // MARK: - ⌘Z of a deletion

    func test_anUndoneDeletionAcrossAFlushReturnsAsItselfWithItsNoteOpen() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        let note = try await doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")

        deleteBeta(doc)
        try await doc.flushBurstNow()
        XCTAssertEqual(status(doc, note), .archived, "premise: the deletion's sweep archived the note")

        undoBeta(doc)
        XCTAssertEqual(doc.lastIdentityOutcome?.slots, [.kept(ids[0]), .returned(ids[1]), .kept(ids[2])])
        XCTAssertEqual(doc.sequence, ids, "Beta is back under its own id, in its place")
        try await doc.flushBurstNow()

        XCTAssertEqual(status(doc, note), .open, "the note the deletion archived is open again")
        let fetched1 = try await reopens(doc, of: note).last
        let reopen = try XCTUnwrap(fetched1)
        XCTAssertEqual(reopen.provenance?.synthesisSource, .paragraphDeleted, "Maugham's own reopen, for the departure")
        let fetched2 = try await doc.opLog().last { $0.kind == .typingBurst }
        let burst = try XCTUnwrap(fetched2)
        XCTAssertEqual(burst.restored, [ids[1]], "the burst marks Beta restored")
        XCTAssertEqual(burst.changes.map(\.paragraphId), [ids[1]], "and writes its words, which bring it into play")

        let cold = try await derived(doc)
        XCTAssertEqual(cold.sequence, ids, "every device derives Beta back, in its place")
        XCTAssertEqual(cold.paragraphs[ids[1]], "Beta.")
        let fetched3 = try await idsEverGivenText(doc)
        XCTAssertEqual(fetched3, Set(ids), "History holds one paragraph Beta, never a second")
    }

    /// Deleted and returned before any flush: the sweep the deletion flagged
    /// finds Beta back on the page and archives nothing.
    func test_aSweepNeverArchivesAParagraphThatIsBack() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        let note = try await doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")

        deleteBeta(doc)
        undoBeta(doc)
        XCTAssertEqual(doc.sequence, ids)
        try await doc.flushBurstNow()

        XCTAssertEqual(status(doc, note), .open)
        let archives = try await doc.opLog().filter {
            $0.kind == .claudeArchive && $0.provenance?.sourceAnnotationId == note
        }
        XCTAssertEqual(archives.count, 0, "nothing archived the note of a paragraph that is back")
        let fetched4 = try await derived(doc)
        XCTAssertEqual(fetched4.sequence, ids)
    }

    /// The pending sweep, less what stands again: only the ids still gone
    /// reach the sweep, with the cause they were flagged under.
    func test_thePendingSweepDropsIdsBackOnThePage() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        doc.deleteParagraph(id: ids[2])
        let reason = SweepReason(removed: [ids[1], ids[2]], cause: .rewind)
        XCTAssertEqual(doc.pendingSweepLessWhatStands(reason), SweepReason(removed: [ids[2]], cause: .rewind))
        XCTAssertNil(doc.pendingSweepLessWhatStands(SweepReason(removed: [ids[0]])), "nothing left to sweep")
    }

    /// A merge runs the pending sweep too: a paragraph deleted and returned
    /// before another device's lines arrive keeps its note.
    func test_aMergeNeverArchivesAParagraphThatIsBack() async throws {
        let rig = try await SyncRig.book(Self.three, prefix: "return-merge")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        deleteBeta(a.doc)
        undoBeta(a.doc)
        b.type("Gamma.", "Gamma!")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.doc.sequence, ids)
        XCTAssertEqual(status(a.doc, note), .open)
    }

    func test_theWritersOwnArchiveStaysArchived() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        let mine = try await doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "archived by the writer")
        let swept = try await doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "archived by the sweep")
        try await doc.archiveAnnotation(id: mine)

        deleteBeta(doc)
        try await doc.flushBurstNow()
        undoBeta(doc)
        try await doc.flushBurstNow()

        XCTAssertEqual(status(doc, swept), .open, "control: the sweep's archive is answered")
        XCTAssertEqual(status(doc, mine), .archived, "the writer's own archive stands (RULING-23)")
        let fetched5 = try await reopens(doc, of: mine)
        XCTAssertEqual(fetched5.count, 0)
    }

    /// A rewind's archive (cause `.rewind`) belongs to the rewind's own
    /// return journey, not to this one.
    func test_aNoteArchivedForAnotherCauseIsNotReopened() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        let note = try await doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        try await doc.appendLifecycleOp(kind: .claudeArchive, sourceAnnotationId: note, userResponse: nil,
                                        synthesisSource: .rewind, automation: true)
        deleteBeta(doc)
        try await doc.flushBurstNow()
        undoBeta(doc)
        try await doc.flushBurstNow()
        XCTAssertEqual(status(doc, note), .archived)
    }

    // MARK: - The editor's acts

    /// Cut, flush, paste elsewhere: the paragraph moves, its note comes back
    /// open, and History holds it once.
    func test_aCutAndPasteMoveAcrossAFlushIsTheSameParagraph() async throws {
        let rig = try await EditIdentityRig.mount(EditIdentityEditorTests.prose)
        let doc = rig.document
        let note = try await doc.addAnnotation(kind: .comment, paragraphId: rig.initialIds[1], body: "on Bravo")
        rig.selectWholeParagraph("Bravo", "Charlie")
        rig.cut(); rig.check(["1", "3", "4", "5"])
        try await doc.flushBurstNow()
        XCTAssertEqual(status(doc, note), .archived, "premise: the cut's sweep archived the note")

        rig.caret(rig.startOf("Echo"))
        rig.paste(); rig.check(["1", "3", "4", "2", "5"], choice: ["1", "3", "4", "↩2", "5"])
        try await doc.flushBurstNow()

        XCTAssertEqual(status(doc, note), .open)
        let cold = try await derived(doc)
        XCTAssertEqual(cold.sequence, [1, 3, 4, 2, 5].map { rig.initialIds[$0 - 1] }, "moved, as itself")
        let fetched6 = try await idsEverGivenText(doc)
        XCTAssertEqual(fetched6, Set(rig.initialIds), "History holds one Bravo")
        await rig.tearDown()
    }

    /// A line emptied (it leaves), a flush, and the line retyped in place
    /// while the caret stayed: the same paragraph, its note open.
    func test_anEmptiedLineRetypedAcrossAFlushIsTheSameParagraph() async throws {
        let rig = try await EditIdentityRig.mount(EditIdentityEditorTests.sixCuts)
        let doc = rig.document
        let fourth = rig.initialIds[3]
        let note = try await doc.addAnnotation(kind: .comment, paragraphId: fourth, body: "on the 4th")
        rig.caret(rig.endOf("CUT TO:", occurrence: 4))
        for _ in 0..<7 { rig.backspace() }
        rig.check(["1", "2", "3", "5", "6"], "premise: the 4th emptied left the page")
        try await doc.flushBurstNow()
        XCTAssertEqual(status(doc, note), .archived)

        rig.type("F")
        rig.check(Self.sixLabels, choice: ["1", "2", "3", "↩4", "5", "6"])
        rig.typeChecking("ADE OUT:", Self.sixLabels)
        try await doc.flushBurstNow()

        XCTAssertEqual(status(doc, note), .open)
        let cold = try await derived(doc)
        XCTAssertEqual(cold.sequence, rig.initialIds)
        XCTAssertEqual(cold.paragraphs[fourth], "FADE OUT:")
        await rig.tearDown()
    }

    private static let sixLabels = ["1", "2", "3", "4", "5", "6"]

    // MARK: - Two devices

    func test_aReturnReachesTheOtherDeviceAsTheSameParagraphWithItsNoteOpen() async throws {
        let rig = try await SyncRig.book(Self.three, prefix: "return-two")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        deleteBeta(a.doc)
        try await a.flush()
        try a.send(to: b)
        try await b.merge()
        XCTAssertEqual(b.doc.sequence, [ids[0], ids[2]], "premise: B saw Beta leave")
        XCTAssertEqual(status(b.doc, note), .archived, "premise: and its note archived")

        undoBeta(a.doc)
        try await a.flush()
        try a.send(to: b)
        try await b.merge()

        XCTAssertEqual(b.doc.sequence, ids, "B has Beta back under its own id, in its place")
        XCTAssertEqual(status(b.doc, note), .open, "with its note open")
        let fetched7 = try await b.logged()
        XCTAssertEqual(fetched7, Self.three)
    }

    // MARK: - Fix round 1, C1: a return over another device's newer words

    /// A's return of Beta, made one of two ways, after B (not yet merged with
    /// A's deletion) changed Beta and flushed; both lines then meet.
    private enum ReturnWay { case direct, undo }

    private func returnBeta(_ a: SyncMac, _ ids: [String], _ way: ReturnWay) {
        switch way {
        case .direct: XCTAssertTrue(a.doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta."))
        case .undo: undoBeta(a.doc)
        }
        XCTAssertEqual(a.doc.sequence, ids, "premise: A has Beta back")
    }

    private func meetAfterAReturn(
        _ way: ReturnWay, prefix: String, onB: (SyncMac) -> Void
    ) async throws -> (a: SyncMac, b: SyncMac, ids: [String]) {
        let rig = try await SyncRig.book(Self.three, prefix: prefix)
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        deleteBeta(a.doc)
        try await a.flush()
        onB(b)
        try await b.flush()
        returnBeta(a, ids, way)
        try await a.flush()
        try await rig.settle()
        return (a, b, ids)
    }

    /// B typed on top of the words A saw when it took Beta out; A's return
    /// restates those words. The told rule's existing answer for a change
    /// whose words the standing version was typed on top of (RULING-70
    /// amended, R7): B's words stand, on both Macs, and nothing is replaced.
    private func checkBsRevisionStands(_ way: ReturnWay, prefix: String) async throws {
        let (a, b, ids) = try await meetAfterAReturn(way, prefix: prefix) { b in
            b.type("Beta.", "Beta, revised.")
        }
        for mac in [a, b] {
            XCTAssertEqual(mac.doc.sequence, ids, "\(mac.device): Beta stands, as itself")
            XCTAssertEqual(mac.doc.paragraphs[ids[1]], "Beta, revised.", "\(mac.device): B's revision stands")
            let logged = try await mac.logged()
            XCTAssertEqual(logged, "Alpha.\n\nBeta, revised.\n\nGamma.", "\(mac.device)")
        }
    }

    func test_aDirectReturnNeverOverwritesAnotherDevicesNewerWords() async throws {
        try await checkBsRevisionStands(.direct, prefix: "return-c1-direct")
    }

    func test_anUndoneDeletionNeverOverwritesAnotherDevicesNewerWords() async throws {
        try await checkBsRevisionStands(.undo, prefix: "return-c1-undo")
    }

    /// B deleted Beta too, before A's return reached it. A's `restored` is
    /// the later act, so neither removal covers Beta (RULING-68, the
    /// `restored` mark): it stands on both Macs with the words A put back,
    /// which are the words both removals witnessed, so nothing is replaced.
    private func checkTheLaterReturnStands(_ way: ReturnWay, prefix: String) async throws {
        let (a, b, ids) = try await meetAfterAReturn(way, prefix: prefix) { b in
            b.type("\n\nBeta.", "")
        }
        for mac in [a, b] {
            XCTAssertEqual(mac.doc.sequence, ids, "\(mac.device): the later return stands")
            XCTAssertEqual(mac.doc.paragraphs[ids[1]], "Beta.", "\(mac.device)")
            XCTAssertEqual(mac.doc.maughamNotes().count, 0, "\(mac.device): nothing was replaced")
        }
    }

    func test_aDirectReturnAfterAnotherDevicesDeletionStands() async throws {
        try await checkTheLaterReturnStands(.direct, prefix: "return-c1-redelete-direct")
    }

    func test_anUndoneDeletionAfterAnotherDevicesDeletionStands() async throws {
        try await checkTheLaterReturnStands(.undo, prefix: "return-c1-redelete-undo")
    }

    /// The return's change says what this Mac saw: the words its removal
    /// witnessed, the editor's way (no emptied text) and `deleteParagraph`'s
    /// (the emptied text it logged).
    func test_aReturnsPriorIsTheWordsThisMacLastLogged() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        deleteBeta(doc)
        try await doc.flushBurstNow()
        undoBeta(doc)
        try await doc.flushBurstNow()
        let fetched = try await doc.opLog().last { $0.kind == .typingBurst }
        let editors = try XCTUnwrap(fetched?.changes.first { $0.paragraphId == ids[1] })
        XCTAssertEqual(editors.prior, "Beta.")

        doc.deleteParagraph(id: ids[2])
        try await doc.flushBurstNow()
        XCTAssertTrue(doc.returnParagraph(id: ids[2], after: ids[1], text: "Gamma."))
        try await doc.flushBurstNow()
        let fetched2 = try await doc.opLog().last { $0.kind == .typingBurst }
        let direct = try XCTUnwrap(fetched2?.changes.first { $0.paragraphId == ids[2] })
        XCTAssertEqual(direct.prior, "", "deleteParagraph logged the emptied text")
        XCTAssertEqual(doc.sequence, ids)
        let cold = try await derived(doc)
        XCTAssertEqual(cold.sequence, ids)
    }

    // MARK: - Fix round 1, M1: a reopen any load or merge completes

    /// The Mac dies after the return's line lands and before its reopen: the
    /// next open reopens it, once.
    func test_aCrashBetweenTheReturnAndItsReopenIsCompletedAtTheNextOpen() async throws {
        let rig = try await SyncRig.book(Self.three, macs: 1, prefix: "return-m1-crash")
        self.rig = rig
        let a = rig.macs[0]
        let ids = a.doc.sequence
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        deleteBeta(a.doc)
        try await a.flush()
        XCTAssertEqual(status(a.doc, note), .archived, "premise")
        undoBeta(a.doc)
        struct Died: Error {}
        a.doc.burstAppendDidLandForTesting = { throw Died() }
        do { try await a.flush(); XCTFail("premise: the Mac died") } catch is Died {}

        try await a.crash()
        let lines = try await a.doc.opLog()
        let landed = lines.filter { $0.restored == [ids[1]] && $0.provenance?.synthesisSource != .pendingRecovery }
        XCTAssertEqual(landed.count, 1, "premise: the return's own line landed before the Mac died")
        XCTAssertEqual(a.doc.sequence, ids)
        XCTAssertEqual(status(a.doc, note), .open, "the open completes the reopen")
        try await a.crash()
        let after = try await reopens(a.doc, of: note)
        XCTAssertEqual(after.count, 1, "and a second open writes nothing")
    }

    /// B read A's deletion line before A's sweep archived the note, and
    /// merged it only after A's reopen, so B's own sweep archive sorts after
    /// that reopen. A then sends its lines and never opens the piece again:
    /// B, the archive's writer, answers it with no word from A (fix round 2:
    /// each archive has one answerer, its writer), and A, coming back later,
    /// writes nothing more.
    func test_anArchiveLaterThanTheReopenIsAnsweredByItsWriter() async throws {
        let rig = try await SyncRig.book(Self.three, prefix: "return-m1-late")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        try a.send(to: b)
        try await b.merge()
        deleteBeta(a.doc)
        a.doc.burstAppendDidLandForTesting = { try a.send(to: b) }
        try await a.flush()            // the deletion reaches B's folder before A's archive…
        undoBeta(a.doc)
        try await a.flush()            // …A brings Beta back and reopens…
        XCTAssertEqual(status(a.doc, note), .open, "premise")
        try await b.merge()            // …and B, merging only now, archives later.
        XCTAssertEqual(status(b.doc, note), .archived, "premise: B's sweep archived it")
        let bArchives = try await b.doc.opLog().filter {
            $0.kind == .claudeArchive && $0.device == b.device && $0.provenance?.sourceAnnotationId == note
        }
        let aReopens = try await reopens(a.doc, of: note)
        XCTAssertEqual(bArchives.count, 1, "premise: B's own sweep archive")
        XCTAssertGreaterThan(bArchives.first?.opId ?? "", aReopens.first?.opId ?? "~", "premise: sorting after A's reopen")

        try a.send(to: b)              // A's lines reach B; A is not opened again.
        try await b.merge()
        XCTAssertEqual(b.doc.sequence, ids)
        XCTAssertEqual(status(b.doc, note), .open, "B answers its own archive")

        try await rig.settle()         // A comes back much later.
        for mac in [a, b] { XCTAssertEqual(status(mac.doc, note), .open, "\(mac.device)") }
        let lines = try await reopens(a.doc, of: note)
        XCTAssertEqual(lines.filter { $0.device == a.device }.count, 1, "A's burst answered A's archive")
        XCTAssertEqual(lines.filter { $0.device == b.device }.count, 1, "B answered B's, once")
        try await rig.settle()
        let again = try await reopens(a.doc, of: note)
        XCTAssertEqual(again.count, 2, "a second pass writes nothing")
    }

    /// The same late archive, but A merges it before B has answered: it is
    /// not A's to answer, so A writes nothing, and B's one answer reopens it
    /// on both. Answered by both, the archive would carry two reopens.
    func test_anArchiveAnotherMacWroteIsNotAnsweredHere() async throws {
        let rig = try await SyncRig.book(Self.three, prefix: "return-m1-not-mine")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        try a.send(to: b)
        try await b.merge()
        deleteBeta(a.doc)
        a.doc.burstAppendDidLandForTesting = { try a.send(to: b) }
        try await a.flush()
        undoBeta(a.doc)
        try await a.flush()
        try await b.merge()
        XCTAssertEqual(status(b.doc, note), .archived, "premise: B's late archive")

        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.doc.sequence, ids)
        XCTAssertEqual(status(a.doc, note), .archived, "B's archive is B's to answer")
        let mine = try await reopens(a.doc, of: note)
        XCTAssertEqual(mine.count, 1, "A wrote only its burst's reopen")

        try a.send(to: b)
        try await b.merge()
        try await rig.settle()
        for mac in [a, b] { XCTAssertEqual(status(mac.doc, note), .open, "\(mac.device)") }
        let lines = try await reopens(a.doc, of: note)
        XCTAssertEqual(lines.filter { $0.device == a.device }.count, 1)
        XCTAssertEqual(lines.filter { $0.device == b.device }.count, 1, "one answer to B's archive")
    }

    // MARK: - Fix round 3: only a note the sweep found open comes back

    /// How the note was put down on A before A took Beta out.
    private enum PutDown { case writer, rewind }

    /// A put the note down, deleted Beta and flushed; B, hearing of neither,
    /// deleted Beta too and its sweep archived the note it still saw open;
    /// A undid its deletion; the Macs settle. B's sweep archive sorts last,
    /// and A's return is later than both removals.
    private func putDownThenBothDelete(_ how: PutDown, prefix: String) async throws {
        let rig = try await SyncRig.book(Self.three, prefix: prefix)
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        try await rig.settle()
        switch how {
        case .writer: try await a.doc.archiveAnnotation(id: note)
        case .rewind:
            try await a.doc.appendLifecycleOp(kind: .claudeArchive, sourceAnnotationId: note, userResponse: nil,
                                              synthesisSource: .rewind, automation: true)
        }
        deleteBeta(a.doc)
        try await a.flush()
        deleteBeta(b.doc)
        try await b.flush()
        XCTAssertEqual(status(b.doc, note), .archived, "premise: B's sweep archived it")
        undoBeta(a.doc)
        try await a.flush()
        try await rig.settle()

        let archives = try await a.doc.opLog().filter {
            $0.kind == .claudeArchive && $0.provenance?.sourceAnnotationId == note
        }
        XCTAssertEqual(archives.last?.device, b.device, "premise: B's sweep archive sorts last")
        for mac in [a, b] {
            XCTAssertEqual(mac.doc.sequence, ids, "\(mac.device): Beta is back")
            XCTAssertEqual(status(mac.doc, note), .archived, "\(mac.device): the note stays down")
        }
        let lines = try await reopens(a.doc, of: note)
        XCTAssertEqual(lines.count, 0)
    }

    /// RULING-23: the writer dismissed it before the sweep came.
    func test_aWritersArchiveBeforeAnotherMacsSweepStaysArchived() async throws {
        try await putDownThenBothDelete(.writer, prefix: "return-r3-writer")
    }

    /// A rewind's archive is answered by that rewind's own return journey
    /// (`restoreToOp` step 9), never by a paragraph's return: a later sweep
    /// archive over it found the note already down.
    func test_aRewindsArchiveBeforeAnotherMacsSweepStaysArchived() async throws {
        try await putDownThenBothDelete(.rewind, prefix: "return-r3-rewind")
    }

    /// The mirror image: the writer's archive sorts after the sweep's, so it
    /// is the latest line and nothing answers it.
    func test_aWritersArchiveAfterTheSweepStaysArchived() async throws {
        let rig = try await SyncRig.book(Self.three, prefix: "return-r3-after")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        try await rig.settle()
        deleteBeta(b.doc)
        try await b.flush()
        XCTAssertEqual(status(b.doc, note), .archived, "premise: B's sweep")
        try await a.doc.archiveAnnotation(id: note)
        deleteBeta(a.doc)
        try await a.flush()
        undoBeta(a.doc)
        try await a.flush()
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.doc.sequence, ids, "\(mac.device)")
            XCTAssertEqual(status(mac.doc, note), .archived, "\(mac.device)")
        }
        let lines = try await reopens(a.doc, of: note)
        XCTAssertEqual(lines.count, 0)
    }

    /// Both Macs took Beta out and both undid it, each before hearing of the
    /// other: each sweep archived the note, and each Mac answers only the
    /// archive it wrote.
    func test_twoMacsThatEachUndidAnswerOnlyTheirOwnArchives() async throws {
        let rig = try await SyncRig.book(Self.three, prefix: "return-m1-both")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        try await rig.settle()
        for mac in [a, b] {
            deleteBeta(mac.doc)
            try await mac.flush()
            XCTAssertEqual(status(mac.doc, note), .archived, "premise: \(mac.device)'s sweep")
        }
        for mac in [a, b] {
            undoBeta(mac.doc)
            try await mac.flush()
        }
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.doc.sequence, ids, "\(mac.device)")
            XCTAssertEqual(status(mac.doc, note), .open, "\(mac.device)")
        }
        let archives = try await a.doc.opLog().filter {
            $0.kind == .claudeArchive && $0.provenance?.sourceAnnotationId == note
        }
        XCTAssertEqual(Set(archives.map(\.device)), [a.device, b.device], "premise: one archive each")
        let lines = try await reopens(a.doc, of: note)
        XCTAssertEqual(lines.filter { $0.device == a.device }.count, 1, "A answered its own")
        XCTAssertEqual(lines.filter { $0.device == b.device }.count, 1, "B answered its own")
        try await rig.settle()
        let again = try await reopens(a.doc, of: note)
        XCTAssertEqual(again.count, 2, "a second pass writes nothing")
    }

    /// The completion never answers the writer's own archive, made after the
    /// return, nor a rewind's.
    func test_theCompletionLeavesTheWritersAndARewindsArchivesAlone() async throws {
        let rig = try await SyncRig.book(Self.three, macs: 1, prefix: "return-m1-own")
        self.rig = rig
        let a = rig.macs[0]
        let ids = a.doc.sequence
        let mine = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "mine")
        let rewound = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "rewound")
        deleteBeta(a.doc)
        try await a.flush()
        undoBeta(a.doc)
        try await a.flush()
        XCTAssertEqual(status(a.doc, mine), .open, "premise")
        try await a.doc.archiveAnnotation(id: mine)
        try await a.doc.appendLifecycleOp(kind: .claudeArchive, sourceAnnotationId: rewound, userResponse: nil,
                                          synthesisSource: .rewind, automation: true)
        try await a.crash()
        XCTAssertEqual(status(a.doc, mine), .archived)
        XCTAssertEqual(status(a.doc, rewound), .archived)
    }

    // MARK: - Fix round 2: the prior's sources

    /// Typing flushed after an earlier return is newer than the words the
    /// earlier removal witnessed: an unwritten deletion's ⌘Z carries it.
    func test_aReturnsPriorIsTheNewerOfTheWitnessAndTheLatestChange() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        deleteBeta(doc)
        try await doc.flushBurstNow()
        undoBeta(doc)
        try await doc.flushBurstNow()
        doc.setFullText("Alpha.\n\nBeta two.\n\nGamma.")
        try await doc.flushBurstNow()
        doc.recordCommittedEdit(CommittedEdit(range: 6..<17, replacement: "", act: .typing))
        doc.setFullText("Alpha.\n\nGamma.")
        doc.recordCommittedEdit(CommittedEdit(range: 6..<6, replacement: "\n\nBeta two.", act: .undo))
        doc.setFullText("Alpha.\n\nBeta two.\n\nGamma.")
        XCTAssertEqual(doc.sequence, ids, "premise: it came back as itself")
        let change = doc.pending.snapshot().first { $0.paragraphId == ids[1] }
        XCTAssertEqual(change?.prior, "Beta two.")
    }

    /// An exact removal (Remove This One's) names its copy alone: a copy taken
    /// out after the original was is not the original's witness.
    func test_aReturnsPriorReadsAnExactRemovalAsItsCopyAlone() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        let bootstrap = try XCTUnwrap(doc._opLogMirror.first)
        func line(_ changes: [Op.ParagraphChange], removed: [Op.Removal]) -> Op {
            Op(opId: ULID.generate(), docId: doc.docId, at: Date(), device: doc.device, session: "s",
               kind: .typingBurst, changes: changes, sequence: nil).markedStepTwo(removed: removed)
        }
        doc._opLogMirror.append(line([], removed: [.init(paragraphId: ids[1], witness: bootstrap.opId)]))
        let copyLine = line([.init(paragraphId: "c0py", prior: nil, next: "Beta, the copy.")], removed: [])
        doc._opLogMirror.append(copyLine)
        let exactId = ULID.generate()
        // Another Mac's Remove This One: exactness is the line's, whoever wrote it.
        doc._opLogMirror.append(Op(opId: exactId, docId: doc.docId, at: Date(), device: "mac-other", session: "s",
            kind: .typingBurst, changes: [.init(paragraphId: "c0py", prior: "Beta, the copy.", next: "")],
            sequence: nil).markedStepTwo(removed: [.init(paragraphId: "c0py", witness: exactId, exact: true)]))
        doc.aliases = ["c0py": ids[1]]
        doc.latestChange[ids[1]] = nil
        XCTAssertEqual(doc.wordsLastSeen(of: ids[1]), "Beta.", "the original's own removal")
        XCTAssertEqual(doc.wordsLastSeen(of: "c0py"), "", "the copy's, its own")

        // One line takes out both, the copy exactly: its change to the copy
        // is kept off the original, as the fold keeps it.
        let bothId = ULID.generate()
        doc._opLogMirror.append(Op(opId: bothId, docId: doc.docId, at: Date(), device: doc.device, session: "s",
            kind: .typingBurst,
            changes: [.init(paragraphId: ids[1], prior: "Beta.", next: "Beta, last."),
                      .init(paragraphId: "c0py", prior: "", next: "")],
            sequence: nil).markedStepTwo(removed: [
                .init(paragraphId: ids[1], witness: bothId),
                .init(paragraphId: "c0py", witness: bothId, exact: true)]))
        XCTAssertEqual(doc.wordsLastSeen(of: ids[1]), "Beta, last.")
    }

    /// Another Mac revised Beta and took it out; this Mac never removed it.
    /// A return here carries the words that removal witnessed.
    func test_aReturnOfAParagraphAnotherMacRemovedCarriesItsWitnessedWords() async throws {
        let rig = try await SyncRig.book(Self.three, prefix: "return-other-removed")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        b.type("Beta.", "Beta, revised.")
        try await b.flush()
        b.type("\n\nBeta, revised.", "")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.doc.sequence, [ids[0], ids[2]], "premise: B took it out")
        XCTAssertTrue(a.doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta."))
        let change = a.doc.pending.snapshot().first { $0.paragraphId == ids[1] }
        XCTAssertEqual(change?.prior, "Beta, revised.")
    }

    /// A's own witness is older than the words B revised and took out after
    /// A's ⌘Z: the newest witnessed words, whoever's removal, are the prior.
    func test_aReturnsPriorIsTheNewestWitnessWhoeverRemovedIt() async throws {
        let rig = try await SyncRig.book(Self.three, prefix: "return-r3-newest")
        self.rig = rig
        let a = rig.macs[0], b = rig.macs[1]
        let ids = a.doc.sequence
        deleteBeta(a.doc)
        try await a.flush()
        undoBeta(a.doc)
        try await a.flush()
        try await rig.settle()
        b.type("Beta.", "Beta, revised.")
        try await b.flush()
        b.type("\n\nBeta, revised.", "")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()
        XCTAssertEqual(a.doc.sequence, [ids[0], ids[2]], "premise: B took it out")
        XCTAssertTrue(a.doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta."))
        let change = a.doc.pending.snapshot().first { $0.paragraphId == ids[1] }
        XCTAssertEqual(change?.prior, "Beta, revised.")
    }

    // MARK: - Fix round 1, M2: a return a merge reads as its original

    /// B re-minted the chapter (its `.md` arrived before the log), took its
    /// copy of Beta out and flushed, then brought it back with ⌘Z; before B
    /// flushed again, A's history arrived and aliased B's copy onto A's Beta.
    /// The return follows the paragraph onto the original's id, so the page
    /// and the other Mac agree that Beta stands.
    func test_aReturnAMergeReadsAsItsOriginalIsStillWritten() async throws {
        let (dirA, _) = try makeTestProject(prefix: "return-m2", initialMd: Self.three)
        let a = SyncMac(device: "mac-a", dir: dirA)
        try await a.open()
        let rig = SyncRig()
        self.rig = rig
        try await a.flush()
        try await a.doc.performAutosave()
        let b = try rig.reMintedCopy(of: a, device: "mac-b")
        try await b.open()
        defer { Task { @MainActor in await a.doc?.close(); await b.doc?.close() } }
        let original = a.doc.sequence
        XCTAssertNotEqual(b.doc.sequence[1], original[1], "premise: B's Beta is a copy")
        deleteBeta(b.doc)
        try await b.flush()
        undoBeta(b.doc)
        XCTAssertEqual(b.doc.pending.returnedIds, [b.doc.sequence[1]], "premise: the return is marked")


        try a.send(to: b)
        try await b.merge()

        XCTAssertEqual(b.doc.sequence[1], original[1], "premise: B's copy is read as A's Beta")
        try await b.flush()
        try b.send(to: a)
        try await a.merge()

        XCTAssertEqual(b.page().map(\.text), ["Alpha.", "Beta.", "Gamma."], "B's page")
        let bLogged = try await b.logged()
        XCTAssertEqual(bLogged, Self.three, "B's log agrees with B's page")
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta.", "Gamma."], "and A agrees")
    }

    /// The M2 input with a crash: B's ⌘Z marked its copy and the pending file
    /// was written, then B died before flushing; A's history reached B's
    /// folder meanwhile, and B's relaunch recovers. The recovery line marks
    /// the copy it carries, read through the aliases, so Beta stands on both.
    func test_aReturnAMergeReadsAsItsOriginalSurvivesACrash() async throws {
        let (dirA, _) = try makeTestProject(prefix: "return-m2-crash", initialMd: Self.three)
        let a = SyncMac(device: "mac-a", dir: dirA)
        try await a.open()
        let rig = SyncRig()
        self.rig = rig
        try await a.flush()
        try await a.doc.performAutosave()
        let b = try rig.reMintedCopy(of: a, device: "mac-b")
        try await b.open()
        defer { Task { @MainActor in await a.doc?.close(); await b.doc?.close() } }
        XCTAssertNotEqual(b.doc.sequence[1], a.doc.sequence[1], "premise: B's Beta is a copy")
        deleteBeta(b.doc)
        try await b.flush()
        undoBeta(b.doc)
        try await b.doc.performAutosave()      // the pending file carries the return
        try a.send(to: b)                      // A's history arrives while B is down
        try await b.crash()

        for _ in 0..<2 {
            try await b.flush(); try b.send(to: a); try await a.merge()
            try await a.flush(); try a.send(to: b); try await b.merge()
        }
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", "Beta.", "Gamma."], "B's page")
        let bLogged = try await b.logged()
        XCTAssertEqual(bLogged, Self.three, "B's log")
        XCTAssertEqual(a.page().map(\.text), ["Alpha.", "Beta.", "Gamma."], "A")
    }

    // MARK: - Review Focus 3: a crash between the return and the flush

    func test_aReturnSurvivesACrashBeforeTheFlush() async throws {
        let rig = try await SyncRig.book(Self.three, macs: 1, prefix: "return-crash")
        self.rig = rig
        let a = rig.macs[0]
        let ids = a.doc.sequence
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        deleteBeta(a.doc)
        try await a.flush()
        XCTAssertEqual(status(a.doc, note), .archived, "premise")

        undoBeta(a.doc)
        try await a.doc.performAutosave()   // the pending file now carries the return
        try await a.crash()

        XCTAssertEqual(a.doc.sequence, ids, "recovery brings Beta back as itself, in its place")
        XCTAssertEqual(status(a.doc, note), .open, "with its note")
        let fetched8 = try await a.doc.opLog().last { $0.kind == .typingBurst }
        let recovered = try XCTUnwrap(fetched8)
        XCTAssertEqual(recovered.provenance?.synthesisSource, .pendingRecovery)
        XCTAssertEqual(recovered.restored, [ids[1]])
        let fetched9 = try await a.logged()
        XCTAssertEqual(fetched9, Self.three)
    }

    /// Deleted and returned in one session with no flush, then a crash: the
    /// recovered line names Beta as it stands, and nothing was archived.
    func test_aReturnBeforeAnyFlushSurvivesACrash() async throws {
        let rig = try await SyncRig.book(Self.three, macs: 1, prefix: "return-crash0")
        self.rig = rig
        let a = rig.macs[0]
        let ids = a.doc.sequence
        deleteBeta(a.doc)
        undoBeta(a.doc)
        try await a.doc.performAutosave()
        try await a.crash()
        XCTAssertEqual(a.doc.sequence, ids)
        let fetched10 = try await a.logged()
        XCTAssertEqual(fetched10, Self.three)
    }

    // MARK: - The primitive, called directly (the restores of Tasks 7 and 8)

    func test_returnParagraphPutsItBackAfterTheNamedParagraphWithItsWords() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        let note = try await doc.addAnnotation(kind: .comment, paragraphId: ids[1], body: "on Beta")
        doc.deleteParagraph(id: ids[1])
        try await doc.flushBurstNow()

        XCTAssertTrue(doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta again."))
        XCTAssertEqual(doc.sequence, ids)
        XCTAssertEqual(doc.displayText, "Alpha.\n\nBeta again.\n\nGamma.", "the page shows it at once")
        try await doc.flushBurstNow()

        XCTAssertEqual(status(doc, note), .open)
        let cold = try await derived(doc)
        XCTAssertEqual(cold.sequence, ids)
        XCTAssertEqual(cold.paragraphs[ids[1]], "Beta again.")
    }

    func test_returnParagraphAfterNilPutsItFirst() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        doc.deleteParagraph(id: ids[0])
        try await doc.flushBurstNow()
        XCTAssertTrue(doc.returnParagraph(id: ids[0], after: nil, text: "Alpha."))
        XCTAssertEqual(doc.sequence, ids)
        try await doc.flushBurstNow()
        let fetched11 = try await derived(doc)
        XCTAssertEqual(fetched11.sequence, ids)
    }

    /// Words returned with the very words they left with: the `restored`
    /// mark is what uncovers them (a removal whose witness is the paragraph's
    /// latest words covers it otherwise). The deletion is the editor's, which
    /// writes no emptied text, only the order that leaves it out.
    func test_aReturnWithTheWordsItLeftWithIsBroughtBackByTheMark() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        doc.recordCommittedEdit(CommittedEdit(range: 13..<21, replacement: "", act: .typing))
        doc.setFullText("Alpha.\n\nBeta.")
        XCTAssertEqual(doc.sequence, [ids[0], ids[1]], "premise: Gamma left through the door")
        try await doc.flushBurstNow()
        XCTAssertTrue(doc.returnParagraph(id: ids[2], after: ids[1], text: "Gamma."))
        try await doc.flushBurstNow()
        let fetched12 = try await derived(doc)
        XCTAssertEqual(fetched12.sequence, ids)
    }

    /// `after` no longer on the page: nothing is placed by a guess. The call
    /// answers false, and the page and the buffer are untouched.
    func test_aReturnAfterAParagraphNotOnThePageIsRefused() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        doc.deleteParagraph(id: ids[0])
        doc.deleteParagraph(id: ids[1])
        try await doc.flushBurstNow()
        let page = doc.displayText

        XCTAssertFalse(doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta."))
        XCTAssertEqual(doc.sequence, [ids[2]])
        XCTAssertEqual(doc.displayText, page)
        XCTAssertTrue(doc.pending.isEmpty())
        XCTAssertEqual(doc.pending.returnedIds, [])
    }

    /// An id that already stands is never put on the page twice, never
    /// moved, and keeps its words: only the return is recorded (the door's
    /// delivery has already placed it), and the burst writes it beside the
    /// words that stand.
    func test_aReturnOfAStandingParagraphIsNotDuplicated() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        let page = doc.displayText
        XCTAssertTrue(doc.returnParagraph(id: ids[1], after: ids[2], text: "Other words."))
        XCTAssertEqual(doc.sequence, ids, "not duplicated, not moved")
        XCTAssertEqual(doc.paragraphs[ids[1]], "Beta.", "its words stand")
        XCTAssertEqual(doc.displayText, page)
        try await doc.flushBurstNow()
        let fetched = try await doc.opLog().last { $0.kind == .typingBurst }
        let burst = try XCTUnwrap(fetched)
        XCTAssertEqual(burst.restored, [ids[1]])
        XCTAssertEqual(burst.changes, [.init(paragraphId: ids[1], prior: "Beta.", next: "Beta.")])
        XCTAssertEqual(doc.pending.returnedIds, [], "and the mark is spent by the burst")
        let cold = try await derived(doc)
        XCTAssertEqual(cold.sequence, ids)
    }

    /// Flushes run one at a time (main's #167 T5): a flush that waited for the
    /// flight skips only when nothing is unwritten, and a return marked during
    /// that flight is unwritten even with no words in the buffer. The waiter
    /// writes it, so the return is in the log when the flush it awaited ends.
    func test_aFlushQueuedBehindAFlightWritesAReturnMadeDuringIt() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        doc.setFullText("Alpha!\n\nBeta.\n\nGamma.")
        final class Box { var waiter: Task<Void, Error>? }
        let box = Box()
        doc.burstAppendDidLandForTesting = { [doc] in
            XCTAssertTrue(doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta."), "standing: marked only")
            box.waiter = Task { @MainActor in try await doc.flushBurstNow() }
        }
        try await doc.flushBurstNow()
        try await XCTUnwrap(box.waiter).value
        let fetched = try await doc.opLog().last { $0.kind == .typingBurst }
        XCTAssertEqual(fetched?.restored, [ids[1]], "the waiting flush wrote the return")
        XCTAssertEqual(doc.pending.returnedIds, [])
    }

    /// The return lands in the middle of a burst whose line carried the very
    /// entry it records (the paragraph had come back, left again, and the
    /// burst took its words out with a removal): the buffer spends the equal
    /// entry, so the next burst writes the paragraph's standing words itself
    /// beside the newer mark, which the earlier burst did not spend.
    func test_aReturnDuringAnAppendThatCarriedItsWordsIsStillWritten() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        deleteBeta(doc)
        try await doc.flushBurstNow()
        XCTAssertTrue(doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta."))
        doc.setFullText("Alpha.\n\nGamma.")
        XCTAssertEqual(doc.sequence, [ids[0], ids[2]], "premise: it left again")
        doc.burstAppendDidLandForTesting = { [doc] in
            XCTAssertTrue(doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta."))
        }
        try await doc.flushBurstNow()
        XCTAssertEqual(doc.pending.returnedIds, [ids[1]], "the newer return outlives the burst")
        try await doc.flushBurstNow()
        let cold = try await derived(doc)
        XCTAssertEqual(cold.sequence, ids, "the log holds Beta, as the page does")
        XCTAssertEqual(doc.sequence, ids)
    }

    // MARK: - "Returned, not yet flushed"

    /// A return made while a burst's append is suspended is not that burst's
    /// to spend: it stays marked, and the next burst writes it.
    func test_aReturnMadeDuringABurstsAppendIsWrittenByTheNextBurst() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        doc.deleteParagraph(id: ids[1])
        try await doc.flushBurstNow()
        doc.setFullText("Alpha!\n\nGamma.")
        doc.burstAppendDidLandForTesting = { [doc] in
            XCTAssertTrue(doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta."))
        }
        try await doc.flushBurstNow()
        XCTAssertEqual(doc.pending.returnedIds, [ids[1]], "the return outlives the burst it did not ride")
        try await doc.flushBurstNow()
        let fetched13 = try await doc.opLog().last { $0.kind == .typingBurst }
        let burst = try XCTUnwrap(fetched13)
        XCTAssertEqual(burst.restored, [ids[1]])
        let fetched14 = try await derived(doc)
        XCTAssertEqual(fetched14.sequence, ids)
    }

    /// A burst that throws before it finishes spends nothing: the buffer and
    /// the mark stay, and the next burst writes the return again.
    func test_aBurstThatThrowsKeepsTheReturn() async throws {
        let doc = try await open(Self.three)
        let ids = doc.sequence
        doc.deleteParagraph(id: ids[1])
        try await doc.flushBurstNow()
        XCTAssertTrue(doc.returnParagraph(id: ids[1], after: ids[0], text: "Beta."))
        struct Boom: Error {}
        doc.burstAppendDidLandForTesting = { throw Boom() }
        do { try await doc.flushBurstNow(); XCTFail("premise: the seam throws") } catch is Boom {}
        XCTAssertEqual(doc.pending.returnedIds, [ids[1]], "a burst that did not finish spent no return")
        try await doc.flushBurstNow()
        let fetched15 = try await doc.opLog().last { $0.kind == .typingBurst }
        let burst = try XCTUnwrap(fetched15)
        XCTAssertEqual(burst.restored, [ids[1]])
        XCTAssertEqual(doc.pending.returnedIds, [])
        let fetched16 = try await derived(doc)
        XCTAssertEqual(fetched16.sequence, ids)
    }

    // MARK: - The pending file

    func test_thePendingFileCarriesReturnsAndAnOldFileLoadsNone() async throws {
        let (dir, _) = try makeTestProject(prefix: "return-pending", initialMd: "One.")
        let buf = PendingBuffer(projectURL: dir, docId: "d", device: "m")
        buf.recordChange(paragraphId: "aaaa", prior: nil, next: "Back.")
        buf.markReturned("aaaa")
        try await buf.flushToDisk()
        let again = PendingBuffer(projectURL: dir, docId: "d", device: "m")
        await again.loadFromDisk()
        XCTAssertEqual(again.returnedIds, ["aaaa"])

        // A file from before the field.
        let url = dir.appendingPathComponent(".maugham/pending/d.\(DeviceSlug.make(from: "m").raw).pending.jsonl")
        try Data(#"{"changes":[{"next":"Back.","paragraph_id":"aaaa"}],"sequence":["aaaa"]}"#.utf8).write(to: url)
        let old = PendingBuffer(projectURL: dir, docId: "d", device: "m")
        let outcome = await old.loadFromDisk()
        XCTAssertEqual(outcome, .loaded)
        XCTAssertEqual(old.returnedIds, [])
        XCTAssertEqual(old.snapshot().count, 1)

        // A buffer with no return writes no field (files stay as they were).
        let plain = PendingBuffer(projectURL: dir, docId: "d", device: "m")
        plain.recordChange(paragraphId: "bbbb", prior: nil, next: "x")
        try await plain.flushToDisk()
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("returned"))
    }
}
