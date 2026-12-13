import XCTest
@testable import MaughamCore
@testable import Maugham

/// Recorded, not guessed — plan 1 Task 9: every clean render has a companion
/// naming the ids it was made from (`RenderIds`), and Edit Anyway on a Mac
/// that has the file but not its history mints the opening under those ids,
/// so the history joins every paragraph by id when it arrives: no "may appear
/// twice". A companion that does not name the bytes on disk is ignored, and
/// Edit Anyway matches by words as before.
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

    func test_editAnywayOverAScreenplayJoinsEveryParagraphById() async throws {
        let (a, b, noteId, copied) = try await screenplayCopiedToB()
        let aIds = a.page().map(\.id)
        try await b.open(editingAnyway: true)
        let reMint = try XCTUnwrap(b.doc._opLogMirror.last { $0.kind == .bootstrap })
        XCTAssertEqual(reMint.sequence, copied, "the opening is minted under A's own ids, in the copy's order")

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
    /// words as before, and the `CUT TO:` the history no longer holds in its
    /// stretch shows twice, said. This is what the companion removes.
    func test_withoutACompanionTheSameScreenplayMayAppearTwice() async throws {
        let (a, b, _, _) = try await screenplayCopiedToB()
        try FileManager.default.removeItem(at: b.dir.appendingPathComponent(RenderIds.folder))
        try await b.open(editingAnyway: true)
        try await bTypesAndTheHistoryArrives(a, b)
        XCTAssertGreaterThan(
            a.doc.maughamNotes().filter { if case .possibleDuplicate = $0.kind { return true } else { return false } }.count, 0,
            "premise of the companion: today's matching cannot pair the copied CUT TO:")
    }

    // MARK: - A companion that does not name the file is ignored (Review Focus 5)

    /// A companion that names the right number of paragraphs, under A's own
    /// ids, but whose fingerprint is of other bytes: A's later render, whose
    /// companion reached B before the `.md` it describes (or another Mac's
    /// render is on disk, under ping-pong damping). B ignores it whole and
    /// mints fresh, matching by words as before.
    func test_aCompanionWithAnotherFingerprintIsIgnored() async throws {
        let (a, b, _, copied) = try await screenplayCopiedToB()
        try await a.doc.performAutosave()  // A's later render, on A's disk only
        let url = b.dir.appendingPathComponent(RenderIds.folder)
            .appendingPathComponent(try companionURL(a).lastPathComponent)
        var other = try JSONDecoder().decode(RenderIds.self, from: Data(contentsOf: url))
        XCTAssertEqual(other.ids, copied, "premise: the copy's ids, one per paragraph of B's file")
        other.fingerprint = RenderIds.fingerprint(of: try Data(contentsOf: a.url))
        try JSONEncoder().encode(other).write(to: url)
        try await b.open(editingAnyway: true)
        let reMint = try XCTUnwrap(b.doc._opLogMirror.last { $0.kind == .bootstrap })
        XCTAssertTrue(Set(reMint.sequence ?? []).isDisjoint(with: copied),
                      "no id taken from a companion of other bytes")
    }

    /// A companion whose fingerprint is the file's but which names one entry
    /// too many: ignored whole, never used in part.
    func test_aMatchingFingerprintWithAWrongCountIsIgnored() async throws {
        let (a, b, _, _) = try await screenplayCopiedToB()
        let url = b.dir.appendingPathComponent(RenderIds.folder)
            .appendingPathComponent(try companionURL(a).lastPathComponent)
        var tampered = try JSONDecoder().decode(RenderIds.self, from: Data(contentsOf: url))
        tampered.ids.append("zz99")
        try JSONEncoder().encode(tampered).write(to: url)
        try await b.open(editingAnyway: true)
        let reMint = try XCTUnwrap(b.doc._opLogMirror.last { $0.kind == .bootstrap })
        XCTAssertTrue(Set(reMint.sequence ?? []).isDisjoint(with: a.page().map(\.id)))
    }

    /// Duplicate or malformed ids: ignored whole.
    func test_aCompanionWithADuplicateOrMalformedIdIsIgnored() async throws {
        for spoil in [{ (ids: inout [String?]) in ids[1] = ids[0] }, { (ids: inout [String?]) in ids[1] = "IIII" }] {
            let (a, b, _, _) = try await screenplayCopiedToB()
            let url = b.dir.appendingPathComponent(RenderIds.folder)
                .appendingPathComponent(try companionURL(a).lastPathComponent)
            var tampered = try JSONDecoder().decode(RenderIds.self, from: Data(contentsOf: url))
            spoil(&tampered.ids)
            try JSONEncoder().encode(tampered).write(to: url)
            try await b.open(editingAnyway: true)
            let reMint = try XCTUnwrap(b.doc._opLogMirror.last { $0.kind == .bootstrap })
            XCTAssertTrue(Set(reMint.sequence ?? []).isDisjoint(with: a.page().map(\.id)))
            await rig?.closeAll()
            rig = nil
        }
    }

    /// An ordinary open with no log (a new or imported file) never reads a
    /// companion, even one that names its bytes: only Edit Anyway does.
    func test_anOpenThatIsNotEditAnywayNeverUsesACompanion() async throws {
        let (a, b, _, _) = try await screenplayCopiedToB()
        try await b.open()
        let reMint = try XCTUnwrap(b.doc._opLogMirror.last { $0.kind == .bootstrap })
        XCTAssertTrue(Set(reMint.sequence ?? []).isDisjoint(with: a.page().map(\.id)))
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

    /// A render that cannot be named (here: every paragraph's words still
    /// pending after a fresh open from a copy) removes the device's earlier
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
