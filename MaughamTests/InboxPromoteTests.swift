import XCTest
import MaughamCore
@testable import Maugham

/// InboxStore.promoteToResearch — the shared logic behind both the InboxPane
/// "Promote to Research" action and the MCP `promote_inbox_entry` tool.
@MainActor
final class InboxPromoteTests: XCTestCase {

    // ProjectStore.documentStore is `weak`, so the test must hold the
    // DocumentStore strongly — addResearchAsset throws "DocumentStore not
    // available" if it's deallocated. Hence it's returned and bound per-test.
    private func openProject() async throws
        -> (URL, ProjectStore, InboxStore, DocumentStore) {
        // Manual temp dir (no auto-cleanup) — matching InboxStoreLastWinsTests.
        // A `TempDirectory` value would deinit when this helper returns and
        // delete the project (incl. seeded inbox assets) before the test runs.
        let parent = TestTemp.root
            .appendingPathComponent("promote-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let url = try await ProjectFactory.createNovelProject(named: "Promote", in: parent)
        let store = try await ProjectStore.load(from: url)
        let ds = try await DocumentStore.open(url: url)
        store.documentStore = ds
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(".maugham/inbox/audio"),
            withIntermediateDirectories: true)
        return (url, store, InboxStore(projectURL: url, deviceId: "mac"), ds)
    }

    override func tearDown() async throws {
        DocumentStore.beforeCoordinatedWriteForTesting = nil
        try await super.tearDown()
    }

    private func seed(_ url: URL, _ entries: [InboxEntry]) async throws {
        let file = url.appendingPathComponent(".maugham/inbox/inbox.seed.jsonl")
        let s = JSONLAppendStore<InboxEntry>(fileURL: file)
        for e in entries { try await s.append(e) }
    }

    func test_promoteText_createsResearchNote_andHidesEntry() async throws {
        let (url, store, inbox, ds) = try await openProject()
        let beforeCount = store.manifest.research.count
        try await seed(url, [InboxEntry(
            id: "t1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "Promote this idea.")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "t1" })

        let created = try await inbox.promoteToResearch(entry, projectStore: store)

        XCTAssertEqual(store.manifest.research.count, beforeCount + 1,
                       "a research item is created")
        // The note body was written to disk.
        let body = try String(contentsOf: url.appendingPathComponent(created.path!),
                              encoding: .utf8)
        XCTAssertEqual(body, "Promote this idea.")
        // The entry left the pane (promoted is terminal).
        XCTAssertFalse(inbox.entries.contains { $0.id == "t1" })
        withExtendedLifetime(ds) {}   // documentStore is weak; keep it alive
    }

    /// M8-IN-001 on the store-wired arm (#141 N5): the body goes through the
    /// note door, and a door save that does not land throws BEFORE the flip —
    /// the entry stays in the inbox, never an empty note reported as promoted.
    /// The file is changed outside at both of the door's write attempts, so
    /// its retry is refused too (`.notSaved`).
    /// Disable experiments: drop the `guard case .saved … else { throw }`, or
    /// move it after the flip, and the entry leaves the inbox.
    func test_aDoorSaveThatDoesNotLandFailsThePromotionBeforeTheFlip() async throws {
        let (url, store, inbox, ds) = try await openProject()
        try await seed(url, [InboxEntry(
            id: "t9", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "Fog")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "t9" })
        let path = url.appendingPathComponent("research/fog.md")
        var left = ["outside 1", "outside 2"]
        DocumentStore.beforeCoordinatedWriteForTesting = {
            guard !left.isEmpty else { return }
            try? Data(left.removeFirst().utf8).write(to: path)
        }

        do {
            _ = try await inbox.promoteToResearch(entry, projectStore: store)
            XCTFail("a body save that does not land fails the promotion")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                "Maugham couldn’t save “Fog”; the note “Fog” was left in Research because its file changed outside Maugham.")
        }
        XCTAssertTrue(left.isEmpty, "premise: both write attempts were changed under the door")
        XCTAssertNotNil(TreeWalk.first(in: store.manifest.research) { $0.path == "research/fog.md" },
                        "the note holds bytes the promotion did not write, so it is left (#148 D1)")
        await inbox.refresh()
        XCTAssertTrue(inbox.entries.contains { $0.id == "t9" }, "the entry was not flipped: it is still in the inbox")
        withExtendedLifetime(ds) {}
    }

    /// #148 D1: the body save fails with the new note's file still empty —
    /// the promotion throws, the empty note it made is taken back (no row,
    /// no file, no Trash entry), the entry stays in the inbox, and a retry
    /// makes exactly ONE note, at the title's own path (not a second "Fog").
    /// Disable experiment: throw `researchTextNotSaved` without
    /// `takeBackUnsavedNewNote` and the retry makes a second note.
    func test_aRefusedBodySaveLeavesNoNoteAndARetryMakesOne() async throws {
        let (url, store, inbox, ds) = try await openProject()
        try await seed(url, [InboxEntry(
            id: "t7", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "Fog")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "t7" })
        let rowsBefore = TreeWalk.collectIds(in: store.manifest.research)
        let refusal = RefusedNoteBodySave(in: url.appendingPathComponent("research"), cleanupCanRun: true)
        defer { refusal.end() }

        do {
            _ = try await inbox.promoteToResearch(entry, projectStore: store)
            XCTFail("a body save that does not land fails the promotion")
        } catch let said as ResearchTextRefusedAndSaid {
            // The door said why in its notice; nothing more is said (final review I2).
            XCTAssertEqual(said.title, "Fog")
        }
        XCTAssertTrue(refusal.refused, "premise: the door refused the body save")
        XCTAssertEqual(TreeWalk.collectIds(in: store.manifest.research), rowsBefore, "no new row")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent("research/fog.md").path))
        XCTAssertTrue(store.trashEntries.isEmpty, "no Trash entry")
        await inbox.refresh()
        let still = try XCTUnwrap(inbox.entries.first { $0.id == "t7" }, "the entry was not flipped")

        refusal.end()
        let created = try await inbox.promoteToResearch(still, projectStore: store)
        let fogs = TreeWalk.collect(in: store.manifest.research) { $0.title.hasPrefix("Fog") }
        XCTAssertEqual(fogs.map(\.id), [created.id], "the retry made one note")
        XCTAssertEqual(created.path, "research/fog.md")
        XCTAssertEqual(try String(contentsOf: url.appendingPathComponent("research/fog.md"), encoding: .utf8), "Fog")
        withExtendedLifetime(ds) {}
    }

    /// A cleanup that itself fails (the folder still read-only) names the
    /// empty note it left; the entry stays in the inbox.
    func test_aCleanupThatFailsSaysTheEmptyNoteWasLeft() async throws {
        let (url, store, inbox, ds) = try await openProject()
        try await seed(url, [InboxEntry(
            id: "t6", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "Fog")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "t6" })
        let refusal = RefusedNoteBodySave(in: url.appendingPathComponent("research"), cleanupCanRun: false)
        defer { refusal.end() }

        do {
            _ = try await inbox.promoteToResearch(entry, projectStore: store)
            XCTFail("a body save that does not land fails the promotion")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                "Maugham couldn’t save “Fog”; the empty note “Fog” was left in Research.")
        }
        refusal.end()
        XCTAssertNotNil(TreeWalk.first(in: store.manifest.research) { $0.path == "research/fog.md" })
        await inbox.refresh()
        XCTAssertTrue(inbox.entries.contains { $0.id == "t6" })
        withExtendedLifetime(ds) {}
    }

    /// **A store that had a `DocumentStore` and lost it (teardown) refuses**
    /// a text promotion's raw fallback before the flip: it throws, the note's
    /// file holds none of the text, and the entry is still in the inbox.
    /// Disable experiment: drop the `rawNoteWriteWithNoDoor() == .allowed`
    /// guard and the text is written raw and the entry leaves the inbox.
    func test_anInboxPromotionOnAStoreThatLostItsDocumentStoreIsRefused() async throws {
        let (url, store, inbox, ds) = try await openProject()
        try await seed(url, [InboxEntry(
            id: "t8", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "Fog")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "t8" })
        store.documentStore = nil
        XCTAssertEqual(store.rawNoteWriteWithNoDoor(), .refused)

        do {
            _ = try await inbox.promoteToResearch(entry, projectStore: store)
            XCTFail("a promotion with the door gone must refuse, not write raw")
        } catch let error as ProjectStoreError {
            XCTAssertEqual(error, .fileSystemError("The project is closing; the note was not written."))
        }
        XCTAssertEqual(try Data(contentsOf: url.appendingPathComponent("research/fog.md")), Data(),
                       "the note's bytes are unchanged: still empty")
        await inbox.refresh()
        XCTAssertTrue(inbox.entries.contains { $0.id == "t8" }, "the entry is still in the inbox")
        withExtendedLifetime(ds) {}
    }

    /// RULING-8 (fix for M8-IN-003): the image arm converges on retry like
    /// the note arm — a picture whose bytes are already the well's most recent
    /// image is not appended twice.
    func test_aPaletteImageRetryDoesNotAppendASecondCopy() async throws {
        let (url, store, inbox, ds) = try await openProject()
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(".maugham/inbox/images"),
            withIntermediateDirectories: true)
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        try Data(png).write(to: url.appendingPathComponent(".maugham/inbox/images/p1.png"))
        try await seed(url, [InboxEntry(
            id: "p1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .image, sourceFilename: "p1.png")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "p1" })
        let card = try await store.addPaletteCard(title: "Fog", kind: .location)

        let own = InboxManifest.inboxManifestURL(
            forDeviceSlug: DeviceSlug.make(from: "mac"), in: url)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        do {
            _ = try await inbox.promoteToPaletteCard(
                entry, projectStore: store, cardId: card.id)
            XCTFail("expected the throwing flip to fail")
        } catch {}
        try FileManager.default.removeItem(at: own)
        await inbox.refresh()
        let retryEntry = try XCTUnwrap(inbox.entries.first { $0.id == "p1" })
        _ = try await inbox.promoteToPaletteCard(
            retryEntry, projectStore: store, cardId: card.id)

        let after = try XCTUnwrap(store.loadPaletteCards()
            .first { $0.researchItemId == card.id })
        XCTAssertEqual(after.imagePaths.count, 1,
                       "the retry converges to ONE copy, like the note arm")
        withExtendedLifetime(ds) {}
    }

    /// RULING-7 (fix for M8-IN-002): the asset arm adopts the palette
    /// sibling's ordering — copy, THROWING flip, retire. A flip whose append
    /// fails now throws (never a silent success), leaves the inbox original in
    /// place, and the retry the pane invites SUCCEEDS.
    func test_aFailedStatusFlipThrowsAndLeavesTheOriginalSoARetrySucceeds() async throws {
        let (url, store, inbox, ds) = try await openProject()
        try Data([0x52, 0x49, 0x46, 0x46]).write(
            to: url.appendingPathComponent(".maugham/inbox/audio/a1.m4a"))
        try await seed(url, [InboxEntry(
            id: "a1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .audio, sourceFilename: "a1.m4a",
            transcript: "the fog came in")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "a1" })

        // A directory squatting on this device's manifest path fails the flip.
        let own = InboxManifest.inboxManifestURL(
            forDeviceSlug: DeviceSlug.make(from: "mac"), in: url)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        do {
            _ = try await inbox.promoteToResearch(entry, projectStore: store)
            XCTFail("a failed terminal flip must throw, not report success")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(".maugham/inbox/audio/a1.m4a").path),
            "the inbox original is still in place — the retry is alive")

        try FileManager.default.removeItem(at: own)
        await inbox.refresh()
        let retryEntry = try XCTUnwrap(inbox.entries.first { $0.id == "a1" })
        _ = try await inbox.promoteToResearch(retryEntry, projectStore: store)
        await inbox.refresh()
        XCTAssertFalse(inbox.entries.contains { $0.id == "a1" },
                       "the retry completes: promoted and gone from the pane")
        withExtendedLifetime(ds) {}
    }

    func test_promoteAudio_copiesAssetIntoResearch_removesInboxOriginal_hidesEntry() async throws {
        let (url, store, inbox, ds) = try await openProject()
        let assetURL = url.appendingPathComponent(".maugham/inbox/audio/a1.m4a")
        try Data("fake-audio".utf8).write(to: assetURL)
        try await seed(url, [InboxEntry(
            id: "a1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .audio, sourceFilename: "a1.m4a",
            transcript: "a dictated line", transcriptionState: .whisperFinal)])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "a1" })

        let created = try await inbox.promoteToResearch(entry, projectStore: store)

        // Asset copied into research/ …
        let researchAsset = url.appendingPathComponent(created.path!)
        XCTAssertTrue(FileManager.default.fileExists(atPath: researchAsset.path))
        // … and the inbox original removed to complete the move.
        XCTAssertFalse(FileManager.default.fileExists(atPath: assetURL.path),
                       "inbox original is removed after promote")
        XCTAssertFalse(inbox.entries.contains { $0.id == "a1" })
        withExtendedLifetime(ds) {}   // documentStore is weak; keep it alive
    }

    func test_promoteAudio_missingAsset_throws() async throws {
        let (url, store, inbox, ds) = try await openProject()
        try await seed(url, [InboxEntry(
            id: "gone", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .audio, sourceFilename: "missing.m4a")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "gone" })
        do {
            _ = try await inbox.promoteToResearch(entry, projectStore: store)
            XCTFail("expected assetMissing")
        } catch InboxStore.InboxError.assetMissing { /* expected */ }
        withExtendedLifetime(ds) {}
    }

    // MARK: - Scoped promotion (spec 2026-07-07)

    private func openCollection() async throws
        -> (URL, ProjectStore, InboxStore, DocumentStore, StructureItem) {
        let parent = TestTemp.root
            .appendingPathComponent("promote-coll-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let url = try await ProjectFactory.createCollectionProject(named: "PC", in: parent)
        let store = try await ProjectStore.load(from: url)
        let ds = try await DocumentStore.open(url: url)
        store.documentStore = ds
        let piece = try await store.addLoosePiece(title: "Story A", format: .markdown)
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(".maugham/inbox/audio"),
            withIntermediateDirectories: true)
        return (url, store, InboxStore(projectURL: url, deviceId: "mac"), ds, piece)
    }

    func test_promoteText_pieceScope_landsInPieceFolder() async throws {
        let (url, store, inbox, ds, piece) = try await openCollection()
        try await seed(url, [InboxEntry(
            id: "tp1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "Piece-scoped idea.")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "tp1" })

        let created = try await inbox.promoteToResearch(
            entry, projectStore: store, scope: .document(piece.id))

        XCTAssertTrue(created.path?.hasPrefix("pieces/01-story-a/research/") == true,
                      "got: \(created.path ?? "nil")")
        let body = try String(contentsOf: url.appendingPathComponent(created.path!),
                              encoding: .utf8)
        XCTAssertEqual(body, "Piece-scoped idea.")
        XCTAssertFalse(inbox.entries.contains { $0.id == "tp1" })
        withExtendedLifetime(ds) {}
    }

    func test_promoteAudio_pieceScope_assetLandsInPieceFolder_originalRemoved() async throws {
        let (url, store, inbox, ds, piece) = try await openCollection()
        let assetURL = url.appendingPathComponent(".maugham/inbox/audio/p1.m4a")
        try Data("fake-audio".utf8).write(to: assetURL)
        try await seed(url, [InboxEntry(
            id: "pa1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .audio, sourceFilename: "p1.m4a",
            transcript: "dictated", transcriptionState: .whisperFinal)])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "pa1" })

        let created = try await inbox.promoteToResearch(
            entry, projectStore: store, scope: .document(piece.id))

        XCTAssertTrue(created.path?.hasPrefix("pieces/01-story-a/research/") == true)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(created.path!).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: assetURL.path))
        XCTAssertFalse(inbox.entries.contains { $0.id == "pa1" })
        withExtendedLifetime(ds) {}
    }

    func test_promoteText_novelChapterScope_createsLink() async throws {
        let (url, store, inbox, ds) = try await openProject()
        let chapterId = try XCTUnwrap(
            TreeWalk.collect(in: store.manifest.structure,
                             where: { $0.type == .document }).first?.id)
        try await seed(url, [InboxEntry(
            id: "tn1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "Chapter-scoped idea.")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "tn1" })

        let created = try await inbox.promoteToResearch(
            entry, projectStore: store, scope: .document(chapterId))

        XCTAssertTrue(created.path?.hasPrefix("research/") == true)
        XCTAssertTrue(store.linkedResearchIds(forDocumentId: chapterId).contains(created.id))
        withExtendedLifetime(ds) {}
    }

    func test_promote_unknownTargetId_throws_andEntryStaysNew() async throws {
        let (url, store, inbox, ds) = try await openProject()
        try await seed(url, [InboxEntry(
            id: "tx1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "Orphan idea.")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "tx1" })
        do {
            _ = try await inbox.promoteToResearch(
                entry, projectStore: store, scope: .document("doc-nope"))
            XCTFail("expected throw")
        } catch is ProjectStoreError { /* expected — fail loudly, no shared fallback */ }
        XCTAssertTrue(inbox.entries.contains { $0.id == "tx1" },
                      "failed promote must leave the entry in the inbox")
        withExtendedLifetime(ds) {}
    }

    // MARK: - Promote into a palette card (Task 7)

    /// Seed an inbox image asset under `.maugham/inbox/images/`.
    private func seedImageAsset(_ url: URL, name: String) throws -> URL {
        let dir = url.appendingPathComponent(".maugham/inbox/images")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let asset = dir.appendingPathComponent(name)
        try Data("fake-image".utf8).write(to: asset)
        return asset
    }

    func test_promoteText_toPaletteCard_appendsTaggedNote_andHidesEntry() async throws {
        let (url, store, inbox, ds) = try await openProject()
        let card = try await store.addPaletteCard(title: "The Flat", kind: .location)
        try await seed(url, [InboxEntry(
            id: "pt1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "turpentine and cold ash",
            paletteSubject: "The Flat", sense: "smell")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "pt1" })

        let result = try await inbox.promoteToPaletteCard(
            entry, projectStore: store, cardId: card.id)

        let note = try XCTUnwrap(result.notes.last)
        XCTAssertEqual(note.sense, .smell)
        XCTAssertEqual(note.text, "turpentine and cold ash")
        // Persisted, not just returned.
        let reloaded = try XCTUnwrap(
            store.loadPaletteCards().first { $0.researchItemId == card.id })
        XCTAssertEqual(reloaded.notes.last?.sense, .smell)
        XCTAssertEqual(reloaded.notes.last?.text, "turpentine and cold ash")
        XCTAssertFalse(inbox.entries.contains { $0.id == "pt1" })
        withExtendedLifetime(ds) {}
    }

    func test_promoteText_toPaletteCard_noSense_appendsUntaggedNote() async throws {
        let (url, store, inbox, ds) = try await openProject()
        let card = try await store.addPaletteCard(title: "The Flat", kind: .location)
        try await seed(url, [InboxEntry(
            id: "pt2", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "just a plain observation",
            paletteSubject: "The Flat")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "pt2" })

        let result = try await inbox.promoteToPaletteCard(
            entry, projectStore: store, cardId: card.id)

        XCTAssertNil(result.notes.last?.sense, "no/absent sense → untagged")
        XCTAssertEqual(result.notes.last?.text, "just a plain observation")
        withExtendedLifetime(ds) {}
    }

    func test_promoteImage_toPaletteCard_landsInAssets_removesInboxOriginal() async throws {
        let (url, store, inbox, ds) = try await openProject()
        let card = try await store.addPaletteCard(title: "Marlowe", kind: .character)
        let asset = try seedImageAsset(url, name: "img1.png")
        try await seed(url, [InboxEntry(
            id: "pi1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .image, sourceFilename: "img1.png",
            paletteSubject: "Marlowe")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "pi1" })

        let result = try await inbox.promoteToPaletteCard(
            entry, projectStore: store, cardId: card.id)

        let addedPath = try XCTUnwrap(result.imagePaths.last)
        XCTAssertTrue(addedPath.contains("_assets/"), "got: \(addedPath)")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(addedPath).path),
            "image copied into the card's asset well")
        XCTAssertFalse(FileManager.default.fileExists(atPath: asset.path),
                       "inbox original removed to complete the move")
        XCTAssertFalse(inbox.entries.contains { $0.id == "pi1" })
        withExtendedLifetime(ds) {}
    }

    func test_promoteAudio_toPaletteCard_withTranscript_appendsNote() async throws {
        let (url, store, inbox, ds) = try await openProject()
        let card = try await store.addPaletteCard(title: "The Flat", kind: .location)
        try await seed(url, [InboxEntry(
            id: "pa1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .audio, sourceFilename: "pa1.m4a",
            transcript: "tram-rattle through the shutters",
            transcriptionState: .whisperFinal,
            paletteSubject: "The Flat", sense: "sound")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "pa1" })

        let result = try await inbox.promoteToPaletteCard(
            entry, projectStore: store, cardId: card.id)

        XCTAssertEqual(result.notes.last?.sense, .sound)
        XCTAssertEqual(result.notes.last?.text, "tram-rattle through the shutters")
        XCTAssertFalse(inbox.entries.contains { $0.id == "pa1" })
        withExtendedLifetime(ds) {}
    }

    func test_promoteAudio_toPaletteCard_emptyTranscript_throws_andEntryStaysNew() async throws {
        let (url, store, inbox, ds) = try await openProject()
        let card = try await store.addPaletteCard(title: "The Flat", kind: .location)
        try await seed(url, [InboxEntry(
            id: "pa2", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .audio, sourceFilename: "pa2.m4a",
            transcript: "   ", transcriptionState: .none,
            paletteSubject: "The Flat")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "pa2" })
        do {
            _ = try await inbox.promoteToPaletteCard(
                entry, projectStore: store, cardId: card.id)
            XCTFail("expected nothingToPromote")
        } catch InboxStore.InboxError.nothingToPromote { /* expected */ }
        XCTAssertTrue(inbox.entries.contains { $0.id == "pa2" },
                      "empty-transcript promote must leave the entry .new")
        // The card gained no note from the failed attempt.
        let reloaded = try XCTUnwrap(
            store.loadPaletteCards().first { $0.researchItemId == card.id })
        XCTAssertTrue(reloaded.notes.isEmpty)
        withExtendedLifetime(ds) {}
    }

    func test_promote_toPaletteCard_unknownCardId_throws_andEntryStaysNew() async throws {
        let (url, store, inbox, ds) = try await openProject()
        try await seed(url, [InboxEntry(
            id: "px1", createdAt: Date(timeIntervalSince1970: 100),
            deviceId: "phone", kind: .text, inlineText: "orphan")])
        await inbox.refresh()
        let entry = try XCTUnwrap(inbox.entries.first { $0.id == "px1" })
        do {
            _ = try await inbox.promoteToPaletteCard(
                entry, projectStore: store, cardId: "card-nope")
            XCTFail("expected throw")
        } catch is ProjectStoreError { /* expected — fail loudly */ }
        XCTAssertTrue(inbox.entries.contains { $0.id == "px1" })
        withExtendedLifetime(ds) {}
    }
}
