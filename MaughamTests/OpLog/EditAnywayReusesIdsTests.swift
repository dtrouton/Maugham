import XCTest
@testable import MaughamCore
@testable import Maugham

/// Recorded, not guessed — plan 1 Task 9 and plan 2a Task 5: every clean
/// render has a companion naming the ids it was made from and each id's
/// witness (`RenderIds`), and Edit Anyway on a Mac that has the file but not
/// its history mints the opening under those ids, vouching for each
/// (`Op.vouched`), so the history joins every paragraph by id when it
/// arrives: no "may appear twice". A history that arrives in part (missing
/// the line that wrote a named paragraph's newest words) takes no word off
/// the page: the fold reads a vouched id's words where its witness sorts
/// (`VouchedWords`). A companion that does not name the bytes on disk (stale,
/// another version, malformed) is ignored, and Edit Anyway matches by words
/// as before.
@MainActor
final class EditAnywayReusesIdsTests: XCTestCase {

    private var rig: SyncRig?

    override func setUp() async throws {
        Document.checksKeptNoteMemoForTesting = true
        Document.keptNoteMemoMismatchesForTesting = []
    }

    override func tearDown() async throws {
        XCTAssertEqual(Document.keptNoteMemoMismatchesForTesting, [], "every kept note memo equals a cold derive")
        Document.checksKeptNoteMemoForTesting = false
        if let rig {
            XCTAssertEqual(rig.macs.flatMap(\.losses).map(\.text), [], "the safety net recorded nothing (RULING-69)")
            await rig.closeAll()
        }
        rig = nil
    }

    /// Twelve scenes, each ending `CUT TO:` — the look-alike line words cannot
    /// tell apart.
    private static let screenplay = (1...12).flatMap { n in
        ["INT. ROOM \(n) - DAY", "Bob walks in, take \(n).", "CUT TO:"]
    }.joined(separator: "\n\n")

    private func companionFiles(_ mac: SyncMac) -> [String] {
        let dir = mac.dir.appendingPathComponent(RenderIds.folder)
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    private func companionURL(_ mac: SyncMac) throws -> URL {
        try RenderIds.fileURL(projectRoot: mac.dir, docId: mac.doc.docId, device: DeviceSlug.make(from: mac.device))
    }

    private func companion(_ mac: SyncMac) throws -> RenderIds? {
        let url = try companionURL(mac)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try JSONDecoder().decode(RenderIds.self, from: data)
    }

    /// The screenplay on A and B; B closes. A's writer puts a comment on the
    /// fourth `CUT TO:` and flushes, so A's log holds every word its page
    /// shows, and the autosave writes the `.md` and its companion. B's folder
    /// becomes a copy of A's without the history (`reMintedCopy`). Then A
    /// turns the seventh `CUT TO:` into `SMASH CUT TO:` and flushes: B's copy
    /// still says `CUT TO:` there. And A deletes the tenth `CUT TO:`, so
    /// the copy's stretch holds a `CUT TO:` the history no longer stands.
    private func screenplayCopiedToB() async throws -> (SyncMac, SyncMac, noteId: String, copied: [String]) {
        let rig = try await SyncRig.book(
            Self.screenplay, prefix: "EditAnywayReusesIds",
            docPath: "manuscript/s1.fountain", type: .screenplay)
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        await b.doc.close()
        let cuts = a.page().filter { $0.text == "CUT TO:" }.map(\.id)
        XCTAssertEqual(cuts.count, 12, "premise: twelve CUT TO: lines")
        let note = try await a.doc.addAnnotation(kind: .comment, paragraphId: cuts[3], body: "on the fourth cut")
        try await a.flush()
        try await a.doc.performAutosave()
        let copied = a.page().map(\.id)
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        // One paragraph's words, by id: a whole-text write with no edit
        // report would fall back to matching by words, which is the very
        // guess among twelve `CUT TO:` this suite is not about.
        a.doc.setParagraph(id: cuts[6], text: "SMASH CUT TO:")
        a.doc.deleteParagraph(id: cuts[9])
        try await a.flush()
        XCTAssertEqual(a.page().map(\.id), copied.filter { $0 != cuts[9] }, "premise: A's ids are the copy's")
        return (a, b, note, copied)
    }

    /// B types in scene 2's action line and flushes; A's history reaches B
    /// and the Macs settle.
    private func bTypesAndTheHistoryArrives(_ a: SyncMac, _ b: SyncMac) async throws {
        let line = try XCTUnwrap(b.page().first { $0.text == "Bob walks in, take 2." }?.id)
        b.doc.setParagraph(id: line, text: "Bob walks in, take 2, typed on B.")
        try await b.flush()
        try await rig!.settle()
    }

    // MARK: - The companion is used

    /// B presses Edit Anyway over the copy and A's companion: the opening is
    /// minted under A's own ids, each vouched for with its witness, and when
    /// A's history arrives every paragraph joins by id: none twice, no note,
    /// A's change and deletion standing, B's typing kept, the comment on the
    /// fourth cut.
    func test_editAnywayOverAScreenplayJoinsEveryParagraphById() async throws {
        let (a, b, noteId, copied) = try await screenplayCopiedToB()
        let aIds = a.page().map(\.id)
        try await b.open(editingAnyway: true)
        let reMint = try XCTUnwrap(b.doc._opLogMirror.last { $0.kind == .bootstrap })
        XCTAssertEqual(reMint.sequence, copied, "the opening is minted under A's own ids, in the copy's order")
        XCTAssertEqual(reMint.vouched?.map(\.paragraphId), copied, "each id vouched for")
        XCTAssertEqual(b.doc.maughamNotes(), [], "nothing said before the history arrives")

        try await bTypesAndTheHistoryArrives(a, b)
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.id), aIds,
                           "\(mac.device): every paragraph joined by id, none twice, A's deletion standing")
            XCTAssertEqual(mac.doc.maughamNotes(), [], "\(mac.device): no \"may appear twice\", no replaced version")
            XCTAssertTrue(mac.page().contains { $0.text == "Bob walks in, take 2, typed on B." },
                          "\(mac.device): B's typing kept")
            XCTAssertEqual(mac.page().filter { $0.text == "CUT TO:" }.count, 10)
            XCTAssertEqual(mac.page().filter { $0.text == "SMASH CUT TO:" }.count, 1, "A's change stands")
            let note = try XCTUnwrap(mac.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == noteId })
            XCTAssertEqual(mac.page().filter { $0.text == "CUT TO:" }.map(\.id)[3], note.paragraphId,
                           "\(mac.device): the comment is on the fourth cut")
        }
    }

    /// The control: the same copy opened WITHOUT a companion is matched by
    /// words, and the `CUT TO:` the history no longer holds in its stretch
    /// shows twice, said (RULING-77). This is what the companion removes.
    func test_withoutACompanionTheSameScreenplayMayAppearTwice() async throws {
        let (a, b, _, _) = try await screenplayCopiedToB()
        try FileManager.default.removeItem(at: b.dir.appendingPathComponent(RenderIds.folder))
        try await b.open(editingAnyway: true)
        try await bTypesAndTheHistoryArrives(a, b)
        XCTAssertGreaterThan(
            a.doc.maughamNotes().filter { if case .possibleDuplicate = $0.kind { return true } else { return false } }.count, 0,
            "premise of the companion: today's matching cannot pair the copied CUT TO:")
    }

    // MARK: - The history arrives missing its newest line (whole-branch review I1)

    /// A's paragraph says "One." in A's log; A types "One. More.", flushes
    /// and autosaves, so the `.md` and its companion (naming the paragraph,
    /// witnessed by that line) say "One. More.". B's folder gets the `.md`
    /// and the companion but no history, and B presses Edit Anyway. Then A's
    /// history reaches B as an older version of A's log file, up to "One."
    /// only. B's page keeps "One. More.", under A's id, unnoted: no word
    /// leaves it (plan 1 had to mint fresh ids here and show both, said).
    /// When the rest of A's history arrives nothing changes.
    func test_aHistoryArrivingWithoutItsNewestLineLeavesTheCopysWordsOnThePage() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.", prefix: "EditAnywayPartialHistory")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        await b.doc.close()
        let ids = a.page().map(\.id)
        try await a.flush()
        // A's log file as it stands now: the older version iCloud hands B.
        let older = TestTemp.root.appendingPathComponent("EditAnywayPartialHistory-older-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: a.dir.appendingPathComponent(".maugham/ops"), to: older)
        a.type("One.", "One. More.")
        try await a.flush()
        try await a.doc.performAutosave()
        let witness = try XCTUnwrap(a.doc._opLogMirror.last { $0.device == a.device }?.opId)
        XCTAssertEqual(try companion(a)?.ids, ids, "premise: A's companion names both paragraphs")
        XCTAssertEqual(try companion(a)?.witnesses.first, witness, "premise: witnessed by A's newest line")
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        try await b.open(editingAnyway: true)
        XCTAssertEqual(b.page().map(\.text), ["One. More.", "Two."], "premise: B shows the copy")
        XCTAssertEqual(b.page().map(\.id), ids, "premise: under A's ids")

        for name in try FileManager.default.contentsOfDirectory(atPath: older.path) {
            try FileManager.default.copyItem(
                at: older.appendingPathComponent(name),
                to: b.dir.appendingPathComponent(".maugham/ops").appendingPathComponent(name))
        }
        try await b.merge()
        XCTAssertEqual(b.page().map(\.text), ["One. More.", "Two."],
                       "B's page keeps the words it showed while A's newest line is missing")
        XCTAssertEqual(b.page().map(\.id), ids, "under A's ids, once")
        XCTAssertEqual(b.doc.maughamNotes(), [], "nothing to say: no copy, no replaced version")
        XCTAssertEqual(b.losses.map(\.text), [], "nothing left B's page for the safety net to offer back")

        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["One. More.", "Two."], "\(mac.device): one paragraph")
            XCTAssertEqual(mac.page().map(\.id), ids, "\(mac.device): under A's ids")
            XCTAssertEqual(mac.doc.maughamNotes(), [], "\(mac.device): no note once the whole history is in")
        }
    }

    // MARK: - The order and membership (plan 2a Task 5b; review I3)

    /// A joins "Rain." into the paragraph above, or deletes it, or moves
    /// "Morning came." to the top, then flushes and autosaves: the companion
    /// vouches the render's order and what it took out. B presses Edit
    /// Anyway over that render; A's history reaches B only as far as A's
    /// opening. No paragraph the render lacked shows on B, none it showed
    /// leaves, in A's order, at every step: with no history, with the older
    /// history merged, and once the Macs settle.
    func test_editAnywayKeepsTheRendersOrderAndMembershipWhileItsLinesAreMissing() async throws {
        let book = "It was late.\n\nRain.\n\nMorning came."
        let seam = "It was late.".utf16.count
        let shapes: [(String, (SyncMac) -> Void)] = [
            ("join", { mac in
                mac.edit([CommittedEdit(range: seam..<(seam + 2), replacement: "", act: .typing)],
                         to: "It was late.Rain.\n\nMorning came.")
            }),
            ("deletion", { mac in
                mac.doc.deleteParagraph(id: mac.page()[1].id)
            }),
            ("move", { mac in
                let start = "It was late.\n\nRain.".utf16.count
                mac.edit([CommittedEdit(range: start..<book.utf16.count, replacement: "", act: .cut(token: "up"))],
                         to: "It was late.\n\nRain.")
                mac.edit([CommittedEdit(range: 0..<0, replacement: "Morning came.\n\n", act: .paste(token: "up"))],
                         to: "Morning came.\n\nIt was late.\n\nRain.")
            })]
        for (name, shape) in shapes {
            if let rig { await rig.closeAll() }
            let rig = try await SyncRig.book(book, prefix: "EditAnywayOrder-\(name)")
            self.rig = rig
            let (a, b) = (rig.macs[0], rig.macs[1])
            await b.doc.close()
            try await a.flush()
            let older = TestTemp.root.appendingPathComponent("EditAnywayOrder-older-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: a.dir.appendingPathComponent(".maugham/ops"), to: older)
            let before = a.page()
            shape(a)
            try await a.flush()
            try await a.doc.performAutosave()
            let rendered = a.page()
            XCTAssertNotEqual(rendered.map(\.text), before.map(\.text), "premise (\(name)): A's page changed")
            let order = try XCTUnwrap(try companion(a)?.order, "\(name): the companion vouches the order")
            if name != "move" {
                XCTAssertEqual(order.removed?.map(\.paragraphId), [before[1].id],
                               "\(name): the companion names what the render took out")
                XCTAssertEqual(order.removed?.first?.into, name == "join" ? before[0].id : nil)
            }
            let copy = try rig.reMintedCopy(of: a, device: b.device)
            try FileManager.default.removeItem(at: b.dir)
            try FileManager.default.moveItem(at: copy.dir, to: b.dir)
            try await b.open(editingAnyway: true)
            XCTAssertEqual(b.doc._opLogMirror.last { $0.kind == .bootstrap }?.vouchedOrder?.witness, order.witness,
                           "\(name): the re-mint records the order")
            func assertTheRender(_ step: String) {
                XCTAssertEqual(b.page().map(\.text), rendered.map(\.text), "\(name), \(step): the render's page")
                XCTAssertEqual(b.page().map(\.id), rendered.map(\.id), "\(name), \(step): under A's ids")
            }
            assertTheRender("no history")
            for file in try FileManager.default.contentsOfDirectory(atPath: older.path) {
                try FileManager.default.copyItem(
                    at: older.appendingPathComponent(file),
                    to: b.dir.appendingPathComponent(".maugham/ops").appendingPathComponent(file))
            }
            try await b.merge()
            assertTheRender("A's opening merged, its \(name) missing")
            XCTAssertEqual(b.doc.maughamNotes(), [], "\(name): nothing to say")
            try await rig.settle()
            for mac in [a, b] {
                XCTAssertEqual(mac.page().map(\.text), rendered.map(\.text), "\(name), \(mac.device): settled")
                XCTAssertEqual(mac.page().map(\.id), rendered.map(\.id), "\(name), \(mac.device): under A's ids")
            }
            XCTAssertEqual(rig.macs.flatMap(\.losses).map(\.text), [], "\(name): no loss")
        }
    }

    // MARK: - Words the witness never saw (the lead's rulings 2 and 5)

    /// Three Macs. P types "One. P." over "One." and flushes; A, never having
    /// seen it, types "One. More." over "One.", flushes and autosaves, so its
    /// companion vouches for the paragraph with that line (W) and its prior.
    /// E presses Edit Anyway over A's render; P's history reaches E, and A's
    /// only as far as its bootstrap. E's page shows "One. More." and tells
    /// P's words at once (a replaced version), as the whole history will.
    /// The writer answers Keep This; A's history then arrives whole: the
    /// note keeps its id and stays answered, and the page does not move.
    func test_wordsTheWitnessNeverSawAreToldBeforeItArrivesAndTheAnswerHolds() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.", macs: 3, prefix: "EditAnywayStandIn")
        self.rig = rig
        let (a, p, e) = (rig.macs[0], rig.macs[1], rig.macs[2])
        await e.doc.close()
        let ids = a.page().map(\.id)
        try await a.flush()
        let older = TestTemp.root.appendingPathComponent("EditAnywayStandIn-older-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: a.dir.appendingPathComponent(".maugham/ops"), to: older)
        p.type("One.", "One. P.")
        try await p.flush()
        a.type("One.", "One. More.")
        try await a.flush()
        try await a.doc.performAutosave()
        let x = try XCTUnwrap(p.doc._opLogMirror.last { $0.device == p.device }?.opId)
        let w = try XCTUnwrap(a.doc._opLogMirror.last { $0.device == a.device }?.opId)
        XCTAssertLessThan(x, w, "premise: P's line sorts before A's witness")
        XCTAssertEqual(try companion(a)?.priors.first, Op.Vouch.Prior(text: "One."),
                       "premise: the companion carries W's told prior")

        let copy = try rig.reMintedCopy(of: a, device: e.device)
        try FileManager.default.removeItem(at: e.dir)
        try FileManager.default.moveItem(at: copy.dir, to: e.dir)
        try await e.open(editingAnyway: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: older.path) {
            try FileManager.default.copyItem(
                at: older.appendingPathComponent(name),
                to: e.dir.appendingPathComponent(".maugham/ops").appendingPathComponent(name))
        }
        try p.send(to: e)
        try await e.merge()
        XCTAssertEqual(e.page().map(\.text), ["One. More.", "Two."], "the words the writer was looking at")
        XCTAssertEqual(e.page().map(\.id), ids)
        let notes = e.doc.maughamNotes()
        XCTAssertEqual(notes.count, 1, "P's words, told before W arrives: \(notes)")
        let note = try XCTUnwrap(notes.first)
        XCTAssertEqual(note.paragraphId, ids[0])
        try await e.doc.keepThis(noteId: note.id, undoManager: nil)
        XCTAssertEqual(e.doc.maughamNotes().first?.status, .settled, "premise: answered")

        try a.send(to: e)
        try await e.merge()
        XCTAssertEqual(e.page().map(\.text), ["One. More.", "Two."], "W arriving moves nothing")
        XCTAssertEqual(e.doc.maughamNotes().map(\.id), [note.id], "the same note, by id")
        XCTAssertEqual(e.doc.maughamNotes().first?.status, .settled, "and still answered")
    }

    // MARK: - A companion with nil entries, and several devices' (review I1)

    /// A's `.md` is ahead of its log: A typed in Beta and autosaved without
    /// flushing, so A's companion leaves Beta unnamed and B's Edit Anyway
    /// mints Beta fresh. A's history reaches B WITHOUT that burst (A has not
    /// flushed; it may never, after a crash): B's page keeps the words its
    /// copy showed beside A's logged Beta, said by a "may appear twice" note.
    func test_aParagraphAheadOfItsLogKeepsTheCopysWordsWhenTheHistoryArrivesWithoutThem() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", prefix: "EditAnywayAhead")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        await b.doc.close()
        let ids = a.page().map(\.id)
        a.type("Beta.", "Beta, ahead.")
        try await a.doc.performAutosave()
        XCTAssertEqual(try companion(a)?.ids, [ids[0], nil, ids[2]], "premise: Beta's words are pending on A")
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        try await b.open(editingAnyway: true)
        XCTAssertEqual(b.page().map(\.id)[0], ids[0], "premise: the companion is used")
        XCTAssertNotEqual(b.page().map(\.id)[1], ids[1], "the unnamed paragraph is minted fresh")

        try a.send(to: b)
        try await b.merge()
        let gamma = try XCTUnwrap(b.page().first { $0.text == "Gamma." }?.id)
        b.doc.setParagraph(id: gamma, text: "Gamma, typed on B.")
        try await b.flush()
        XCTAssertEqual(b.page().map(\.text), ["Alpha.", "Beta, ahead.", "Beta.", "Gamma, typed on B."],
                       "the ahead words stay on B's page while A's burst has not arrived")
        XCTAssertEqual(b.page().map(\.id), [ids[0], b.page()[1].id, ids[1], ids[2]],
                       "Alpha, A's Beta and Gamma joined by id; the copy's Beta its own")
        let notes = b.doc.maughamNotes()
        XCTAssertEqual(notes.map(\.paragraphId), [b.page()[1].id], "one note, on the copy's Beta")
        if case .possibleDuplicate = notes.first?.kind {} else { XCTFail("a \"may appear twice\" note: \(notes)") }
    }

    /// Three Macs: A and C rendered the same bytes, each with a paragraph
    /// its pending buffer held (A's Gamma, C's Beta), so each companion names
    /// what the other cannot. B, with the `.md` and both companions but no
    /// history, uses Edit Anyway: the combination names every paragraph,
    /// and all three settle to one page, one set of ids and one set of notes.
    func test_threeMacsWhoseCompanionsEachNameWhatTheOtherCannotSettleAsOne() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.\n\nDelta.", macs: 3, prefix: "EditAnywayThree")
        self.rig = rig
        let (a, b, c) = (rig.macs[0], rig.macs[1], rig.macs[2])
        await b.doc.close()
        let ids = a.page().map(\.id)
        XCTAssertEqual(c.page().map(\.id), ids, "premise: one book")
        let noteId = try await a.doc.addAnnotation(kind: .comment, paragraphId: ids[2], body: "on Gamma")
        a.type("Beta.", "Beta, again.")
        c.type("Gamma.", "Gamma, again.")
        try await c.flush()
        try await rig.exchange(a, c)
        a.type("Gamma, again.", "Gamma, again!")
        a.type("Gamma, again!", "Gamma, again.")
        c.type("Beta, again.", "Beta, again!")
        c.type("Beta, again!", "Beta, again.")
        try await a.doc.performAutosave()
        try await c.doc.performAutosave()
        XCTAssertEqual(try Data(contentsOf: a.url), try Data(contentsOf: c.url), "premise: the same bytes")
        XCTAssertEqual(try companion(a)?.ids, [ids[0], ids[1], nil, ids[3]], "premise: A cannot name Gamma")
        XCTAssertEqual(try companion(c)?.ids, [ids[0], nil, ids[2], ids[3]], "premise: C cannot name Beta")

        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        let cCompanion = try companionURL(c)
        try FileManager.default.copyItem(
            at: cCompanion,
            to: b.dir.appendingPathComponent(RenderIds.folder).appendingPathComponent(cCompanion.lastPathComponent))
        try await b.open(editingAnyway: true)
        XCTAssertEqual(b.page().map(\.id), ids, "the two companions together name every paragraph")

        b.doc.setParagraph(id: ids[3], text: "Delta, typed on B.")
        try await b.flush()
        try await rig.settle()
        for mac in [a, b, c] {
            XCTAssertEqual(mac.page().map(\.id), ids, "\(mac.device): every paragraph joined by id")
            XCTAssertEqual(mac.page().map(\.text), ["Alpha.", "Beta, again.", "Gamma, again.", "Delta, typed on B."],
                           "\(mac.device)")
            XCTAssertEqual(mac.doc.maughamNotes(), [], "\(mac.device): no \"may appear twice\", no replaced version")
            let note = try XCTUnwrap(
                mac.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == noteId }, mac.device)
            XCTAssertEqual(note.paragraphId, ids[2], "\(mac.device): the comment is on Gamma")
        }
    }

    // MARK: - Clock skew (review M2)

    /// A's clock runs ahead of B's, so the line that created a paragraph A's
    /// companion names sorts AFTER B's re-mint. Built here by writing the
    /// line after the re-mint, with A's companion naming the paragraph as a
    /// skewed A would have, under a witness B never receives (the vouch then
    /// reads at the re-mint's own place). The vouched id is the original's
    /// own: A's later creation folds into the same paragraph, one paragraph,
    /// no words lost, and no note on either Mac (plan 1 pinned a "may appear
    /// twice" here, the I3 skew rule for a fresh copy, which an unvouched
    /// copy still keeps).
    func test_aCreationLineThatSortsAfterTheReMintStillGivesOneParagraph() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", prefix: "EditAnywaySkew")
        self.rig = rig
        let (a, b) = (rig.macs[0], rig.macs[1])
        await b.doc.close()
        a.doc.setFullText(a.doc.displayText + "\n\nGamma, added.")
        let added = a.page().map(\.id)[2]
        try await a.doc.performAutosave()
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        let url = b.dir.appendingPathComponent(RenderIds.folder)
            .appendingPathComponent(try companionURL(a).lastPathComponent)
        var skewed = try JSONDecoder().decode(RenderIds.self, from: Data(contentsOf: url))
        XCTAssertNil(skewed.ids[2], "premise: an unskewed A does not name a paragraph no line holds")
        skewed.ids[2] = added
        skewed.witnesses[2] = "7ZZZZZZZZZZZZZZZZZZZZZZZZZ"
        try JSONEncoder().encode(skewed).write(to: url)
        try await b.open(editingAnyway: true)
        XCTAssertEqual(b.page().map(\.id), a.page().map(\.id), "premise: B's re-mint names A's paragraph")
        let reMint = try XCTUnwrap(b.doc._opLogMirror.last { $0.kind == .bootstrap }?.opId)

        try await a.flush()
        let creation = try XCTUnwrap(a.doc._opLogMirror.last { $0.device == a.device }?.opId)
        XCTAssertGreaterThan(creation, reMint, "premise: A's creation line sorts after B's re-mint")
        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["Alpha.", "Beta.", "Gamma, added."],
                           "\(mac.device): one paragraph, no words lost")
            XCTAssertEqual(mac.page().map(\.id), a.page().map(\.id), "\(mac.device)")
            XCTAssertEqual(mac.doc.maughamNotes(), [], "\(mac.device): nothing to say")
        }
    }

    // MARK: - A companion that does not name the file is ignored

    /// Opens B with Edit Anyway over a companion `spoil` has changed, and
    /// asserts the opening took no id from it.
    private func assertIgnored(_ what: String, _ spoil: (inout RenderIds, SyncMac) throws -> Void) async throws {
        let (a, b, _, _) = try await screenplayCopiedToB()
        let url = b.dir.appendingPathComponent(RenderIds.folder)
            .appendingPathComponent(try companionURL(a).lastPathComponent)
        var tampered = try JSONDecoder().decode(RenderIds.self, from: Data(contentsOf: url))
        try spoil(&tampered, a)
        try JSONEncoder().encode(tampered).write(to: url)
        try await b.open(editingAnyway: true)
        // Bootstrap vouches for every id it takes from a companion, so no
        // vouch is the proof none was taken. (Not "disjoint from A's ids": a
        // fresh mint may by chance equal one of A's, one in 32⁴ per pair.)
        let reMint = try XCTUnwrap(b.doc._opLogMirror.last { $0.kind == .bootstrap })
        XCTAssertNil(reMint.vouched, "\(what): no id taken from the companion")
        XCTAssertNotEqual(reMint.sequence, a.page().map(\.id), "\(what): the opening is not A's ids")
        await rig?.closeAll()
        rig = nil
    }

    /// A companion of other bytes (A's later render, whose companion reached
    /// B before the `.md` it describes), one naming one entry too many, a
    /// repeated or malformed id, a witness missing for a named id or one for
    /// an unnamed entry, or a version-1 file: each ignored whole, never used
    /// in part; B mints fresh and matches by words as before.
    func test_aCompanionThatDoesNotNameTheFileIsIgnoredWhole() async throws {
        try await assertIgnored("another fingerprint") { c, a in
            c.fingerprint = RenderIds.fingerprint(of: Data("Some other render.".utf8))
        }
        try await assertIgnored("one entry too many") { c, _ in c.ids.append("zz99"); c.witnesses.append("01JDZZZZZZZZZZZZZZZZZZZZZZ") }
        try await assertIgnored("an id twice") { c, _ in c.ids[1] = c.ids[0] }
        try await assertIgnored("a malformed id") { c, _ in c.ids[1] = "IIII" }
        try await assertIgnored("a witness missing") { c, _ in c.witnesses[1] = nil }
        try await assertIgnored("fewer witnesses") { c, _ in c.witnesses.removeLast() }
        try await assertIgnored("a witness that is not an opId") { c, _ in c.witnesses[1] = "not-an-op-id" }
        try await assertIgnored("version 1") { c, _ in c.version = 1 }
    }

    /// An ordinary open with no log (a new or imported file) never reads a
    /// companion, even one that names its bytes: only Edit Anyway does.
    func test_anOpenThatIsNotEditAnywayNeverUsesACompanion() async throws {
        let (a, b, _, _) = try await screenplayCopiedToB()
        try await b.open()
        let reMint = try XCTUnwrap(b.doc._opLogMirror.last { $0.kind == .bootstrap })
        XCTAssertNil(reMint.vouched, "no id taken from the companion (see `assertIgnored`)")
        XCTAssertNotEqual(reMint.sequence, a.page().map(\.id))
    }

    // MARK: - Writing it

    /// Every autosave writes the companion of the render it wrote. A
    /// paragraph whose words are still pending, or that is new since the last
    /// burst, is not named until a line holds them.
    func test_theAutosaveWritesTheCompanionOfItsRender() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", macs: 1, prefix: "RenderIdsWrite")
        self.rig = rig
        let a = rig.macs[0]
        try await a.doc.performAutosave()
        let ids = a.page().map(\.id)
        XCTAssertEqual(companionFiles(a), [try companionURL(a).lastPathComponent], "one file, this device's")
        let bytes = try Data(contentsOf: a.url)
        let witnesses = ids.map { a.doc.latestChange[$0] }
        XCTAssertFalse(witnesses.contains(nil), "premise: every paragraph's latest line is known")
        // Task 5b: the companion also carries the render's order, witnessed
        // by the opening (the one line that arranged), and no removal.
        let opening = try XCTUnwrap(a.doc.opLogSnapshot.first { $0.kind == .bootstrap })
        XCTAssertEqual(try companion(a), RenderIds(ids: ids, witnesses: witnesses,
                                                   order: Op.VouchedOrder(witness: opening.opId, device: opening.device),
                                                   fingerprint: RenderIds.fingerprint(of: bytes)))

        a.type("Beta.", "Beta, typed.")
        a.doc.setFullText(a.doc.displayText + "\n\nDelta.")
        try await a.doc.performAutosave()
        let typed = try XCTUnwrap(companion(a))
        XCTAssertEqual(typed.ids.count, 4)
        XCTAssertEqual(typed.ids[0], ids[0])
        XCTAssertNil(typed.ids[1], "Beta's words are still pending")
        XCTAssertEqual(typed.ids[2], ids[2])
        XCTAssertNil(typed.ids[3], "Delta is in no line yet")
        XCTAssertEqual(typed.fingerprint, RenderIds.fingerprint(of: try Data(contentsOf: a.url)))

        try await a.flush()
        try await a.doc.performAutosave()
        XCTAssertEqual(try companion(a)?.ids, a.page().map(\.id), "once the burst is written, every id is named")
        XCTAssertEqual(try companion(a)?.witnesses, a.page().map { a.doc.latestChange[$0.id] },
                       "each witnessed by the line that wrote its words")
    }

    /// **The live order vouch reads only the lines that move the prose**
    /// (#173 V1). A types in "Beta.", leaves a comment on it, then deletes
    /// it through the door (the line witnesses its own removal, so it stands
    /// in with the line that wrote the words it emptied). The comment's line
    /// carries a change on Beta (`next` ""), and counted as the latest
    /// change it made the live answer the deletion's own line while the
    /// cold fold answers the typing: the companion carried a witness no
    /// cold derive gives. Live equals cold; without the comment they always
    /// did (the control).
    func test_aCommentOnTheDeletedParagraphLeavesTheLiveOrderVouchTheColdOne() async throws {
        let live = try await deleteTypedBeta(commenting: true, prefix: "LiveVouchComment")
        XCTAssertEqual(live.removed?.first?.witness, live.typing, "the stand-in is A's typing")
    }

    func test_withoutTheCommentTheLiveOrderVouchWasAlreadyTheColdOne() async throws {
        let live = try await deleteTypedBeta(commenting: false, prefix: "LiveVouchControl")
        XCTAssertEqual(live.removed?.first?.witness, live.typing, "the stand-in is A's typing")
    }

    /// Asserts the live `orderVouch` equals the cold derive's, and returns
    /// its removals with the typing line's id.
    private func deleteTypedBeta(
        commenting: Bool, prefix: String
    ) async throws -> (removed: [Op.VouchedRemoval]?, typing: String?) {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.\n\nGamma.", macs: 1, prefix: prefix)
        self.rig = rig
        let a = rig.macs[0]
        let beta = try XCTUnwrap(a.page().first { $0.text == "Beta." }?.id)
        a.type("Beta.", "Beta, typed.")
        try await a.flush()
        let typing = a.doc.latestChange[beta]
        if commenting {
            _ = try await a.doc.addAnnotation(kind: .comment, paragraphId: beta, body: "Cut this?")
            let ops = try await a.doc.opLog()
            XCTAssertTrue(ops.contains { !Deriver.appliesToManuscript($0.kind) && $0.changes.contains { $0.paragraphId == beta } },
                          "premise: the comment's line carries a change on Beta")
        }
        a.doc.deleteParagraph(id: beta)
        try await a.flush()
        XCTAssertFalse(a.page().contains { $0.id == beta }, "premise: Beta is deleted")
        let cold = Deriver.deriveWithSequenceFallback(ops: try await a.doc.opLog()).orderVouch
        XCTAssertNotNil(cold?.removed?.first { $0.paragraphId == beta }, "premise: the cold fold vouches the removal")
        XCTAssertEqual(a.doc.orderVouch, cold, "the live vouch is the cold one")
        return (a.doc.orderVouch?.removed, typing)
    }

    /// A crash between the `.md` write and the companion's leaves the
    /// companion of the render before: it names other bytes, so it matches
    /// nothing, and the next Edit Anyway mints fresh.
    func test_aCrashBetweenTheTwoWritesLeavesACompanionThatMatchesNothing() async throws {
        let rig = try await SyncRig.book("Alpha.\n\nBeta.", macs: 1, prefix: "RenderIdsCrash")
        self.rig = rig
        let a = rig.macs[0]
        try await a.flush()
        try await a.doc.performAutosave()
        XCTAssertNotNil(RenderIds.matching(
            fileBytes: try Data(contentsOf: a.url), paragraphCount: 2, projectRoot: a.dir, docId: a.doc.docId),
            "premise: the companion names the render")
        struct Crash: Error {}
        a.doc.renderIdsWriteHook = { throw Crash() }
        a.type("Beta.", "Beta, typed on.")
        try await a.flush()
        try await a.doc.performAutosave()
        let bytes = try Data(contentsOf: a.url)
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("typed on"), "premise: the .md was written")
        XCTAssertNil(RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: a.dir, docId: a.doc.docId),
                     "the stale companion matches nothing")
    }

    /// A render that cannot be named (here: the only paragraph was typed in
    /// and its words are still pending) removes the device's earlier
    /// companion, so an older file never outlives it.
    func test_aRenderThatNamesNothingRemovesTheDevicesCompanion() async throws {
        let rig = try await SyncRig.book("Alpha.", macs: 1, prefix: "RenderIdsRemove")
        self.rig = rig
        let a = rig.macs[0]
        try await a.doc.performAutosave()
        XCTAssertNotNil(try companion(a), "premise")
        a.type("Alpha.", "Alpha, typed.")
        try await a.doc.performAutosave()
        XCTAssertNil(try companion(a), "the only paragraph is pending: nothing to name, nothing left behind")
    }

    // MARK: - Rename, move, delete

    /// The companion is keyed by doc id, never by path: a renamed, moved, or
    /// deleted-and-restored chapter keeps it, and it still names the file.
    func test_renameMoveAndRestoreKeepTheCompanion() async throws {
        let url = try await ProjectFactory.createShortStoryProject(named: "RenderIdsMove", in: TestTemp.root)
        let store = try await ProjectStore.load(from: url)
        let documentStore = try await DocumentStore.open(url: url)  // held: the store's reference is weak
        store.documentStore = documentStore
        let item = try await store.addStructureItem(parentId: nil, title: "Chapter 2", kind: .document(.markdown))
        let group = try await store.addStructureItem(parentId: nil, title: "Act One", kind: .group)
        let doc = try await Document.load(
            url: url.appendingPathComponent(item.path!), device: "mac-a", session: "s", presenter: nil,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        doc.setFullText("One.\n\nTwo.")
        try await doc.flushBurstNow()
        try await doc.performAutosave()
        let ids = doc.sequence
        await doc.close()

        func stillNamed(_ step: String) throws {
            let current = try XCTUnwrap(store.findItem(id: item.id, in: store.manifest.structure)?.path, step)
            let bytes = try Data(contentsOf: url.appendingPathComponent(current))
            XCTAssertEqual(
                RenderIds.matching(fileBytes: bytes, paragraphCount: 2, projectRoot: url, docId: item.id)?.ids,
                ids, step)
        }
        try await store.renameStructureItem(id: item.id, newTitle: "The Funeral")
        try stillNamed("renamed")
        try await store.moveStructureItem(id: item.id, toParentId: group.id, atIndex: 0)
        try stillNamed("moved")
        try await store.deleteStructureItem(id: item.id)
        XCTAssertNotNil(RenderIds.matching(
            fileBytes: Data("One.\n\nTwo.".utf8), paragraphCount: 2, projectRoot: url, docId: item.id),
            "in the Trash: kept, as its op log is, for a restore")
        _ = try await store.restoreLastDeletion()
        try stillNamed("restored")
        await documentStore.close()
    }
}
