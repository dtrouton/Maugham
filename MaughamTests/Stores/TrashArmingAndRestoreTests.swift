import XCTest
@testable import Maugham
@testable import MaughamCore

/// **A delete arms ⌘⌥Z before its save, a delete never takes an item a move
/// holds, and a ⌘⌥Z that stops partway says what it did** (#154 R1, R3, R6;
/// #156 N10).
///
/// - R1: a delete whose manifest save fails still leaves ⌘⌥Z holding what
///   reached the Trash, and the error says so.
/// - R3: a delete of a Research item another verb is moving is refused before
///   anything is trashed (`ProjectStore.researchItemIsInFlightElsewhere`).
/// - R6: a restore that fails partway keeps ⌘⌥Z armed with what is still in
///   the Trash and throws `restoredInPart`.
/// - N10: a move's destination folder is resolved before it is created.
@MainActor
final class TrashArmingAndRestoreTests: XCTestCase {

    private var parent: URL!
    private var stores: [DocumentStore] = []
    private var lockedFiles: [String] = []
    private var permissionsToRestore: [(String, NSNumber)] = []

    override func setUp() async throws {
        parent = TestTemp.root.appendingPathComponent("trasharming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: parent.appendingPathComponent("op-log-state.json"))
        Document.registryCacheForTesting = RegistryCache(
            fileURL: parent.appendingPathComponent("registry-cache.json"),
            identity: identities.author.fingerprint)
        Document.admissionMemoryForTesting = AdmissionMemory(
            fileURL: parent.appendingPathComponent("admission-memory.json"),
            identity: identities.author.fingerprint)
    }

    override func tearDown() async throws {
        DocumentStore.afterCoordinatedMoveForTesting = nil
        for (path, original) in permissionsToRestore {
            try? FileManager.default.setAttributes([.posixPermissions: original], ofItemAtPath: path)
        }
        permissionsToRestore = []
        for path in lockedFiles { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path) }
        lockedFiles = []
        for store in stores { await store.close() }
        stores = []
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
        try? FileManager.default.removeItem(at: parent)
    }

    // MARK: - Fixture

    private func novel() async throws -> (URL, ProjectStore, DocumentStore) {
        let url = try await ProjectFactory.createNovelProject(named: "Arming", in: parent)
        let store = try await ProjectStore.load(from: url)
        let ds = try await DocumentStore.open(url: url)
        stores.append(ds)
        store.documentStore = ds
        ds.projectStore = store
        return (url, store, ds)
    }

    private func notes(_ titles: [String], _ store: ProjectStore) async throws -> [ResearchItem] {
        var made: [ResearchItem] = []
        for title in titles { made.append(try await store.addResearchTextNote(parentId: nil, title: title)) }
        return made
    }

    /// The next manifest save fails: the project folder turns read-only just
    /// before it writes (after the trash moved its files), so the save's
    /// temporary file cannot be made — the disk's own failure.
    private func failTheNextManifestSave(_ url: URL, _ ds: DocumentStore) throws {
        let original = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        permissionsToRestore.append((url.path, original))
        ds.writeManifestWillWrite = { [weak ds] in
            ds?.writeManifestWillWrite = nil
            try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: url.path)
        }
    }

    private func letTheProjectBeWritten() {
        for (path, original) in permissionsToRestore {
            try? FileManager.default.setAttributes([.posixPermissions: original], ofItemAtPath: path)
        }
    }

    private func lock(_ path: String) throws {
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: path)
        lockedFiles.append(path)
    }

    private func unlockAll() {
        for path in lockedFiles { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path) }
    }

    /// The file a Trash entry holds.
    private func trashedFile(_ entry: TrashEntry, in url: URL) -> String {
        url.appendingPathComponent(".trash").appendingPathComponent(entry.id)
            .appendingPathComponent((entry.originalRelativePath as NSString).lastPathComponent).path
    }

    private func copies(of id: String, in store: ProjectStore) -> Int {
        TreeWalk.collect(in: store.manifest.research) { $0.id == id }.count
    }

    // MARK: - R1: ⌘⌥Z is armed before the save

    func test_aResearchDeleteWhoseSaveFails_stillPutsBothBackWithCmdOptZ_andSaysSo() async throws {
        let (url, store, ds) = try await novel()
        let made = try await notes(["Note One", "Note Two"], store)
        try failTheNextManifestSave(url, ds)

        do {
            try await store.deleteResearchItems(ids: made.map(\.id))
            XCTFail("expected the save to fail")
        } catch let error as ProjectStoreError {
            guard case .manifestUnwritable = error else { return XCTFail("wrong case: \(error)") }
            let message = try XCTUnwrap(error.errorDescription)
            XCTAssertTrue(message.hasSuffix(". 2 items are in the Trash; ⌘⌥Z puts them back."), message)
        }
        letTheProjectBeWritten()
        XCTAssertEqual(store.lastDeletion?.trashIds.count, 2, "⌘⌥Z holds both entries")

        try await store.restoreLastDeletion()
        for note in made {
            XCTAssertNotNil(store.findResearchItem(id: note.id, in: store.manifest.research), note.title)
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: url.appendingPathComponent(try XCTUnwrap(note.path)).path), note.title)
        }
        XCTAssertNil(store.lastDeletion)
    }

    func test_aManuscriptDeleteWhoseSaveFails_stillPutsItBackWithCmdOptZ_andSaysSo() async throws {
        let (url, store, ds) = try await novel()
        let chapter = try XCTUnwrap(store.manifest.structure.first { $0.type == .document })
        try failTheNextManifestSave(url, ds)

        do {
            try await store.deleteStructureItem(id: chapter.id)
            XCTFail("expected the save to fail")
        } catch let error as ProjectStoreError {
            guard case .manifestUnwritable = error else { return XCTFail("wrong case: \(error)") }
            let message = try XCTUnwrap(error.errorDescription)
            XCTAssertTrue(message.hasSuffix(". “\(chapter.title)” is in the Trash; ⌘⌥Z puts it back."), message)
        }
        letTheProjectBeWritten()
        XCTAssertEqual(store.lastDeletion?.label, chapter.title)

        try await store.restoreLastDeletion()
        XCTAssertNotNil(store.findItem(id: chapter.id, in: store.manifest.structure))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(try XCTUnwrap(chapter.path)).path))
    }

    // MARK: - R3: an item a move holds is refused

    func test_deletingANoteAMoveHolds_isRefused_andTheNoteEndsUpOnceAndNotInTheTrash() async throws {
        let (_, store, _) = try await novel()
        let group = try await store.addResearchItem(parentId: nil, title: "World", kind: nil)
        let note = try await notes(["Maps"], store)[0]
        let entriesBefore = store.trashEntries.count

        // The move is held after its coordinated move, inside its span.
        var gate: CheckedContinuation<Void, Never>?
        var moveError: Error?
        var move: Task<Void, Never>!
        await withCheckedContinuation { (atTheMove: CheckedContinuation<Void, Never>) in
            DocumentStore.afterCoordinatedMoveForTesting = { _, _ in
                DocumentStore.afterCoordinatedMoveForTesting = nil
                await withCheckedContinuation { (held: CheckedContinuation<Void, Never>) in
                    gate = held
                    atTheMove.resume()
                }
            }
            move = Task { @MainActor in
                do { _ = try await store.moveResearchItems(ids: [note.id], to: .group(group.id)) }
                catch { moveError = error }
            }
        }
        XCTAssertTrue(store.researchItemsInFlight.contains(note.id), "premise: the move holds the note")

        var deleteError: Error?
        do { try await store.deleteResearchItems(ids: [note.id]) } catch { deleteError = error }

        gate?.resume()
        await move.value

        XCTAssertNil(moveError, "the move completes")
        XCTAssertEqual(deleteError?.localizedDescription,
                       "Couldn’t delete “Maps”: it was being moved just then. Try again in a moment.")
        XCTAssertEqual(copies(of: note.id, in: store), 1, "the note is in the tree once")
        XCTAssertEqual(store.trashEntries.count, entriesBefore, "the Trash holds no entry for it")
        XCTAssertFalse(store.trashEntries.contains { $0.displayTitle == "Maps" })
    }

    /// Control: a move's own trash (its task holds the ids) is not refused.
    func test_aTrashInsideTheVerbsOwnSpan_stillTrashes() async throws {
        let (_, store, _) = try await novel()
        let note = try await notes(["Maps"], store)[0]

        try await store.withResearchItemsInFlight([note.id]) {
            XCTAssertFalse(store.researchItemIsInFlightElsewhere(note.id), "the span is this task's own")
            try await store.deleteResearchItems(ids: [note.id])
        }
        XCTAssertNil(store.findResearchItem(id: note.id, in: store.manifest.research))
        XCTAssertTrue(store.trashEntries.contains { $0.displayTitle == "Maps" })
    }

    /// Control: with no move under way, a delete trashes.
    func test_aDeleteWithNoMoveUnderWay_trashes() async throws {
        let (_, store, _) = try await novel()
        let note = try await notes(["Maps"], store)[0]
        XCTAssertFalse(store.researchItemIsInFlightElsewhere(note.id))
        try await store.deleteResearchItems(ids: [note.id])
        XCTAssertTrue(store.trashEntries.contains { $0.displayTitle == "Maps" })
    }

    // MARK: - R6: a restore that stops partway

    func test_aRestoreThatFailsOnTheSecondEntry_saysWhatItDid_andCmdOptZTriesTheRest() async throws {
        let (url, store, _) = try await novel()
        let made = try await notes(["Note One", "Note Two", "Note Three"], store)
        try await store.deleteResearchItems(ids: made.map(\.id))
        let armed = try XCTUnwrap(store.lastDeletion)
        XCTAssertEqual(armed.trashIds.count, 3)
        let two = try XCTUnwrap(store.trashEntries.first { $0.displayTitle == "Note Two" })
        let three = try XCTUnwrap(store.trashEntries.first { $0.displayTitle == "Note Three" })
        XCTAssertEqual(armed.trashIds.last, three.id, "premise: the gesture restores in delete order")
        try lock(trashedFile(two, in: url))

        do {
            try await store.restoreLastDeletion()
            XCTFail("expected the second restore to fail")
        } catch let error as ProjectStoreError {
            guard case .restoredInPart(let restored, let failed, let underlying, let cameBack, _) = error else {
                return XCTFail("wrong case: \(error)")
            }
            XCTAssertEqual(restored, ["Note One"])
            XCTAssertEqual(failed, "Note Two")
            XCTAssertFalse(underlying.isEmpty)
            XCTAssertFalse(cameBack, "the locked file stayed in the Trash")
            let message = try XCTUnwrap(error.errorDescription)
            XCTAssertTrue(message.hasPrefix("Restored “Note One”, then “Note Two” could not be restored: "), message)
            XCTAssertTrue(message.hasSuffix(". ⌘⌥Z tries the rest again."), message)
            XCTAssertFalse(message.contains(".. "), message)
        }
        XCTAssertNotNil(store.findResearchItem(id: made[0].id, in: store.manifest.research))
        XCTAssertEqual(store.lastDeletion?.trashIds, [two.id, three.id], "⌘⌥Z holds exactly what is still in the Trash")

        unlockAll()
        try await store.restoreLastDeletion()
        for note in made {
            XCTAssertEqual(copies(of: note.id, in: store), 1, note.title)
        }
        XCTAssertNil(store.lastDeletion)
    }

    /// A failure on the first entry restored nothing: its own error, ⌘⌥Z as it was.
    func test_aRestoreThatFailsOnTheFirstEntry_throwsItsOwnError_andLeavesCmdOptZAsItWas() async throws {
        let (url, store, _) = try await novel()
        let made = try await notes(["Note One", "Note Two"], store)
        try await store.deleteResearchItems(ids: made.map(\.id))
        let armed = try XCTUnwrap(store.lastDeletion)
        let one = try XCTUnwrap(store.trashEntries.first { $0.displayTitle == "Note One" })
        try lock(trashedFile(one, in: url))

        do {
            try await store.restoreLastDeletion()
            XCTFail("expected the first restore to fail")
        } catch let error as ProjectStoreError {
            XCTFail("the first entry's own error, not \(error)")
        } catch {}
        XCTAssertEqual(store.lastDeletion, armed)
    }

    /// The second entry's file comes back but its save fails: it is no
    /// longer in the Trash, so ⌘⌥Z holds only the third, the pane is
    /// refreshed, and the sentence says the second came back unsaved.
    func test_aRestoreWhoseSecondSaveFails_saysItCameBackUnsaved_andCmdOptZHoldsOnlyWhatIsStillInTheTrash() async throws {
        let (url, store, ds) = try await novel()
        let made = try await notes(["Note One", "Note Two", "Note Three"], store)
        try await store.deleteResearchItems(ids: made.map(\.id))
        let three = try XCTUnwrap(store.trashEntries.first { $0.displayTitle == "Note Three" })
        let original = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
        permissionsToRestore.append((url.path, original))
        // The first restore's save lands; the second's fails.
        ds.writeManifestWillWrite = { [weak ds] in
            ds?.writeManifestWillWrite = { [weak ds] in
                ds?.writeManifestWillWrite = nil
                try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: url.path)
            }
        }

        do {
            try await store.restoreLastDeletion()
            XCTFail("expected the second save to fail")
        } catch let error as ProjectStoreError {
            guard case .restoredInPart(let restored, let failed, _, let cameBack, let restArmed) = error else {
                return XCTFail("wrong case: \(error)")
            }
            XCTAssertEqual(restored, ["Note One"])
            XCTAssertEqual(failed, "Note Two")
            XCTAssertTrue(cameBack)
            XCTAssertTrue(restArmed)
            let message = try XCTUnwrap(error.errorDescription)
            XCTAssertTrue(message.hasPrefix("Restored “Note One”, then “Note Two” came back but was not saved: "), message)
            XCTAssertTrue(message.hasSuffix(". ⌘⌥Z tries the rest again."), message)
        }
        letTheProjectBeWritten()
        XCTAssertEqual(store.lastDeletion?.trashIds, [three.id], "⌘⌥Z holds exactly what is still in the Trash")
        XCTAssertEqual(store.trashEntries.map(\.id), [three.id], "the pane is refreshed")

        try await store.restoreLastDeletion()
        for note in made { XCTAssertEqual(copies(of: note.id, in: store), 1, note.title) }
        XCTAssertNil(store.lastDeletion)
    }

    /// The FIRST entry's file comes back but its save fails: ⌘⌥Z must not be
    /// left naming it (it is no longer in the Trash, so the next ⌘⌥Z would
    /// refuse the whole gesture); it holds the rest, and says so.
    func test_aRestoreWhoseFirstSaveFails_leavesCmdOptZWithTheRest() async throws {
        let (url, store, ds) = try await novel()
        let made = try await notes(["Note One", "Note Two", "Note Three"], store)
        try await store.deleteResearchItems(ids: made.map(\.id))
        let two = try XCTUnwrap(store.trashEntries.first { $0.displayTitle == "Note Two" })
        let three = try XCTUnwrap(store.trashEntries.first { $0.displayTitle == "Note Three" })
        try failTheNextManifestSave(url, ds)

        do {
            try await store.restoreLastDeletion()
            XCTFail("expected the first save to fail")
        } catch let error as ProjectStoreError {
            guard case .restoredInPart(let restored, let failed, _, let cameBack, _) = error else {
                return XCTFail("wrong case: \(error)")
            }
            XCTAssertEqual(restored, [])
            XCTAssertEqual(failed, "Note One")
            XCTAssertTrue(cameBack)
            let message = try XCTUnwrap(error.errorDescription)
            XCTAssertTrue(message.hasPrefix("“Note One” came back but was not saved: "), message)
            XCTAssertTrue(message.hasSuffix(". ⌘⌥Z tries the rest again."), message)
        }
        letTheProjectBeWritten()
        XCTAssertEqual(store.lastDeletion?.trashIds, [two.id, three.id])

        try await store.restoreLastDeletion()
        for note in made { XCTAssertEqual(copies(of: note.id, in: store), 1, note.title) }
        XCTAssertNil(store.lastDeletion)
    }

    /// The last entry comes back unsaved: nothing is left for ⌘⌥Z, and the
    /// sentence offers none.
    func test_aRestoreWhoseLastSaveFails_offersNoCmdOptZ() async throws {
        let (url, store, ds) = try await novel()
        let made = try await notes(["Note One"], store)
        try await store.deleteResearchItems(ids: made.map(\.id))
        try failTheNextManifestSave(url, ds)

        do {
            try await store.restoreLastDeletion()
            XCTFail("expected the save to fail")
        } catch let error as ProjectStoreError {
            let message = try XCTUnwrap(error.errorDescription)
            XCTAssertTrue(message.hasPrefix("“Note One” came back but was not saved: "), message)
            XCTAssertFalse(message.contains("⌘⌥Z"), message)
        }
        letTheProjectBeWritten()
        XCTAssertNil(store.lastDeletion)
    }

    // MARK: - N10: the destination folder is resolved before it is made

    /// A synced group whose folder IS the link out of the project.
    func test_aMoveIntoAGroupWhoseFolderIsALinkOutOfTheProject_isRefused_andMovesNothingOutside() async throws {
        let (url, store, _) = try await novel()
        let outside = parent.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("Theirs.\n".utf8).write(to: outside.appendingPathComponent("maps.md"))
        try FileManager.default.createSymbolicLink(
            at: url.appendingPathComponent("research/away"), withDestinationURL: outside)
        let group = ResearchItem(id: "res-awaygrp2", title: "Away", type: .group,
                                 kind: nil, path: "research/away", children: [])
        store.manifest.research.append(group)
        let note = try await notes(["Maps"], store)[0]

        do {
            _ = try await store.moveResearchItems(ids: [note.id], to: .group(group.id))
            XCTFail("expected the destination to be refused")
        } catch ProjectStoreError.unsafeProjectPath(let path, _) {
            XCTAssertEqual(path, "research/away", "the folder is refused before its listing is read, not a step")
        } catch {
            XCTFail("refused as \(error), not as a path that leaves the project")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), ["maps.md"],
                       "nothing is moved outside the project")
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("maps.md"), encoding: .utf8), "Theirs.\n")
        XCTAssertEqual(store.findResearchItem(id: note.id, in: store.manifest.research)?.path, note.path)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(try XCTUnwrap(note.path)).path), "the note did not move")
    }

    func test_aMoveIntoAGroupWhoseFolderRunsThroughALinkOutOfTheProject_isRefused_andMakesNothingOutside() async throws {
        let (url, store, _) = try await novel()
        let outside = parent.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: url.appendingPathComponent("research/away"), withDestinationURL: outside)
        // A synced manifest's group whose folder runs through the link.
        let group = ResearchItem(id: "res-awaygrp1", title: "Away", type: .group,
                                 kind: nil, path: "research/away/sub", children: [])
        store.manifest.research.append(group)
        let note = try await notes(["Maps"], store)[0]

        do {
            _ = try await store.moveResearchItems(ids: [note.id], to: .group(group.id))
            XCTFail("expected the destination to be refused")
        } catch ProjectStoreError.unsafeProjectPath {
        } catch {
            XCTFail("refused as \(error), not as a path that leaves the project")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [],
                       "nothing is created outside the project")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: url.appendingPathComponent(try XCTUnwrap(note.path)).path), "the note did not move")
    }
}
