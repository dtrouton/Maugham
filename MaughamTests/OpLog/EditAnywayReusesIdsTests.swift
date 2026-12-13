import XCTest
@testable import MaughamCore
@testable import Maugham

/// Recorded, not guessed — plan 1 Task 9: every clean render has a companion
/// naming the ids it was made from (`RenderIds`). Edit Anyway does NOT use it
/// yet (`Document.editAnywayUsesTheCompanion`, whole-branch review I1, owed
/// to plan 2): its opening mints fresh ids as before plan 1, and the words-only
/// matching says "may appear twice" where it cannot pair a copy. What this
/// suite pins: the switch is off beside a companion that names the file, a
/// history that arrives missing its newest line takes no words off the page,
/// and every autosave still writes the companion.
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

    // MARK: - The companion is not used (owed to plan 2)

    /// A companion that names B's file exactly is on disk, and B presses
    /// Edit Anyway: the opening still mints fresh ids, and the history is
    /// matched by words when it arrives, as without a companion: the look-alike
    /// `CUT TO:` the history no longer stands in its stretch shows twice,
    /// said, and nothing leaves the page.
    func test_editAnywayMintsFreshIdsBesideACompanionThatNamesTheFile() async throws {
        let (a, b, noteId, copied) = try await screenplayCopiedToB()
        let bytes = try Data(contentsOf: b.url)
        XCTAssertEqual(
            RenderIds.matching(fileBytes: bytes, paragraphCount: copied.count, projectRoot: b.dir, docId: a.doc.docId)?.ids,
            copied, "premise: the companion names B's file, paragraph for paragraph")
        try await b.open(editingAnyway: true)
        let reMint = try XCTUnwrap(b.doc._opLogMirror.last { $0.kind == .bootstrap })
        XCTAssertTrue(Set(reMint.sequence ?? []).isDisjoint(with: copied), "the opening mints fresh ids")

        try await bTypesAndTheHistoryArrives(a, b)
        for mac in [a, b] {
            XCTAssertTrue(mac.page().contains { $0.text == "Bob walks in, take 2, typed on B." },
                          "\(mac.device): B's typing kept")
            XCTAssertEqual(mac.page().filter { $0.text == "SMASH CUT TO:" }.count, 1, "A's change stands")
            XCTAssertGreaterThan(
                mac.doc.maughamNotes().filter { if case .possibleDuplicate = $0.kind { return true } else { return false } }.count, 0,
                "\(mac.device): the unpaired copy is said")
            let note = try XCTUnwrap(mac.doc.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == noteId })
            XCTAssertEqual(mac.page().first { $0.id == note.paragraphId }?.text, "CUT TO:",
                           "\(mac.device): the comment is on a cut")
        }
    }

    /// The control: the same copy opened WITHOUT a companion is matched by
    /// words, and the `CUT TO:` the history no longer holds in its stretch
    /// shows twice, said (RULING-77). Plan 2's companion is to remove it.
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
    /// and autosaves, so the `.md` and its companion (naming the paragraph)
    /// say "One. More.". B's folder gets the `.md` and the companion but no
    /// history, and B presses Edit Anyway. Then A's history reaches B as an
    /// older version of A's log file, up to "One." only. With the companion's
    /// ids reused, B's page fell to "One." and only the safety net offered
    /// "One. More." back (the review's I1). With fresh ids: "One. More." stays
    /// on B's page beside A's logged "One.", said by a "may appear twice"
    /// note. When the rest of A's history arrives, one paragraph says
    /// "One. More.", under A's id, with no note, on both Macs.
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
        XCTAssertEqual(try companion(a)?.ids, ids, "premise: A's companion names both paragraphs")
        let copy = try rig.reMintedCopy(of: a, device: b.device)
        try FileManager.default.removeItem(at: b.dir)
        try FileManager.default.moveItem(at: copy.dir, to: b.dir)
        try await b.open(editingAnyway: true)
        XCTAssertEqual(b.page().map(\.text), ["One. More.", "Two."], "premise: B shows the copy")

        for name in try FileManager.default.contentsOfDirectory(atPath: older.path) {
            try FileManager.default.copyItem(
                at: older.appendingPathComponent(name),
                to: b.dir.appendingPathComponent(".maugham/ops").appendingPathComponent(name))
        }
        try await b.merge()
        XCTAssertEqual(Set(b.page().map(\.text)), ["One.", "One. More.", "Two."],
                       "B's page keeps the words it showed while A's newest line is missing")
        let copyId = try XCTUnwrap(b.page().first { $0.text == "One. More." }?.id)
        XCTAssertEqual(
            b.doc.maughamNotes().compactMap { if case .possibleDuplicate = $0.kind { return $0.paragraphId } else { return nil } },
            [copyId], "the copy beside A's older words is said")
        XCTAssertEqual(b.losses.map(\.text), [], "nothing left B's page for the safety net to offer back")

        try await rig.settle()
        for mac in [a, b] {
            XCTAssertEqual(mac.page().map(\.text), ["One. More.", "Two."], "\(mac.device): one paragraph")
            XCTAssertEqual(mac.page().map(\.id), ids, "\(mac.device): under A's ids")
            XCTAssertEqual(mac.doc.maughamNotes(), [], "\(mac.device): no note once the whole history is in")
        }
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
        XCTAssertEqual(try companion(a), RenderIds(ids: ids, fingerprint: RenderIds.fingerprint(of: bytes)))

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
