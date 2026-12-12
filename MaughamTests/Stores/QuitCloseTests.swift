import XCTest
@testable import Maugham
@testable import MaughamCore

/// ⌘Q's close (#152 Q5, Q4): every open Document's words reach disk before any
/// of them seals, and the quit close rotates no segment (D3).
@MainActor
final class QuitCloseTests: XCTestCase {
    private var projectURL: URL!

    override func setUp() async throws {
        try await super.setUp()
        projectURL = try await ProjectFactory.createShortStoryProject(
            named: "Quit", in: TestTemp.root)
    }

    override func tearDown() async throws {
        Document.segmentSealThresholdForTesting = nil
        try? FileManager.default.removeItem(at: projectURL)
        try await super.tearDown()
    }

    private func loadRegistered(
        _ name: String, in store: DocumentStore,
        device: String = "t", project: URL? = nil
    ) async throws -> Document {
        let url = (project ?? projectURL).appendingPathComponent(name)
        try "First paragraph.\n\nSecond paragraph."
            .write(to: url, atomically: true, encoding: .utf8)
        let doc = try await Document.load(
            url: url, device: device, session: "s", presenter: store.presenter,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        store.register(document: doc, for: name)
        return doc
    }

    /// Whether `text` is on disk for `docId`: in its op log or its pending
    /// mirror, the two places a load folds words back from.
    private func isOnDisk(_ text: String, docId: String, project: URL? = nil) -> Bool {
        let root = project ?? projectURL!
        let needle = Data(text.utf8)
        var files = OpLogStore.opLogFileURLs(forDocId: docId, in: root)
        let pendingDir = root.appendingPathComponent(".maugham/pending")
        let pendings = (try? FileManager.default.contentsOfDirectory(
            at: pendingDir, includingPropertiesForKeys: nil)) ?? []
        files += pendings.filter { $0.lastPathComponent.hasPrefix(docId) }
        return files.contains { (try? Data(contentsOf: $0))?.range(of: needle) != nil }
    }

    /// Hold whichever Document seals first, and look at the other: its
    /// typing must already be on disk. One pass closed them one by one, so
    /// the second piece's words waited in memory behind the first's seal.
    func test_storeClose_everyDocumentsTypingIsOnDiskBeforeAnySeal() async throws {
        let store = try await DocumentStore.open(url: projectURL)
        let a = try await loadRegistered("a.md", in: store)
        let b = try await loadRegistered("b.md", in: store)
        let typed = [a.docId: "Typed into A before quit.",
                     b.docId: "Typed into B before quit."]
        a.setParagraph(id: a.sequence[0], text: typed[a.docId]!)
        b.setParagraph(id: b.sequence[0], text: typed[b.docId]!)
        XCTAssertFalse(isOnDisk(typed[b.docId]!, docId: b.docId),
                       "precondition: B's typing is only in memory")

        var atFirstSeal: [String: Bool]?
        for doc in [a, b] {
            doc.closeSealWillRunForTesting = { [unowned self] in
                guard atFirstSeal == nil else { return }
                atFirstSeal = typed.mapValues { _ in false }
                for (docId, text) in typed {
                    atFirstSeal?[docId] = self.isOnDisk(text, docId: docId)
                }
            }
        }

        await store.close(forQuit: true)

        let seen = try XCTUnwrap(atFirstSeal, "a close reached its seal")
        XCTAssertEqual(seen, typed.mapValues { _ in true },
            "every open Document's typing is on disk before the first seal")
    }

    /// The same rule across BOOKS, through ⌘Q's real path (`quitClosers()` →
    /// `QuitCoordinator`). Book two's flush is made slow; book one's seal
    /// must still wait for it. Closed project by project, book one sealed
    /// while book two's typing was only in memory.
    func test_quit_everyBooksTypingIsOnDiskBeforeAnyBookSeals() async throws {
        let second = try await ProjectFactory.createShortStoryProject(
            named: "Quit-two", in: TestTemp.root)
        defer { try? FileManager.default.removeItem(at: second) }
        let registry = ProjectSessionRegistry()
        let one = try await registry.acquire(projectURL, as: .reader) {
            try await ProjectSession.open(url: self.projectURL)
        }
        let two = try await registry.acquire(second, as: .reader) {
            try await ProjectSession.open(url: second)
        }
        let a = try await loadRegistered("a.md", in: one.session.documentStore)
        let b = try await loadRegistered(
            "b.md", in: two.session.documentStore, project: second)
        let typed: [(Document, URL, String)] = [
            (a, projectURL, "Typed into book one before quit."),
            (b, second, "Typed into book two before quit.")]
        for (doc, _, text) in typed { doc.setParagraph(id: doc.sequence[0], text: text) }

        var slowed = false
        b.quitFlushWillRunForTesting = {
            guard !slowed else { return }
            slowed = true
            try? await Task.sleep(for: .milliseconds(300))
        }
        var atFirstSeal: [String: Bool]?
        for (doc, _, _) in typed {
            doc.closeSealWillRunForTesting = { [unowned self] in
                guard atFirstSeal == nil else { return }
                var seen: [String: Bool] = [:]
                for (d, root, text) in typed {
                    seen[d.docId] = self.isOnDisk(text, docId: d.docId, project: root)
                }
                atFirstSeal = seen
            }
        }

        let quit = QuitCoordinator(
            closers: { registry.quitClosers() },
            wait: { _ in try? await Task.sleep(for: .seconds(60)) })
        let replied = expectation(description: "the quit replied")
        XCTAssertEqual(quit.quitRequested { replied.fulfill() }, .later)
        await fulfillment(of: [replied], timeout: 30)

        let seen = try XCTUnwrap(atFirstSeal, "a close reached its seal")
        XCTAssertEqual(seen, [a.docId: true, b.docId: true],
            "every book's typing is on disk before any book seals")
        XCTAssertTrue(a.isClosed && b.isClosed, "both books closed at the quit")
        await registry.release(one)
        await registry.release(two)
    }

    /// A tail over the threshold, ready to rotate at close.
    private func oversizedTailDoc(_ name: String, in store: DocumentStore) async throws -> Document {
        let doc = try await loadRegistered(
            name, in: store, device: DeviceIdentity.author.deviceId)
        doc.setParagraph(id: doc.sequence[0], text: "Grown past the threshold.")
        try await doc.flushBurstNow()
        return doc
    }

    private func segmentCount(_ docId: String) -> Int {
        OpLogStore.opLogFileURLs(forDocId: docId, in: projectURL)
            .filter { $0.pathExtension == "mzseg" }.count
    }

    func test_quitClose_rotatesNoSegment() async throws {
        let store = try await DocumentStore.open(url: projectURL)
        let doc = try await oversizedTailDoc("a.md", in: store)
        Document.segmentSealThresholdForTesting = 1

        await store.close(forQuit: true)

        XCTAssertEqual(doc.segmentRotationsForTesting, 0,
                       "the quit close asks for no rotation (D3)")
        XCTAssertEqual(segmentCount(doc.docId), 0,
                       "an oversized tail is left for the next open's sweep")
    }

    /// ⌘Q's own path: the registry's quit closers reach
    /// `ProjectSession.closeForQuit`, which must ask for the quit close.
    func test_theRegistrysQuitClosersRotateNoSegment() async throws {
        let registry = ProjectSessionRegistry()
        let lease = try await registry.acquire(projectURL, as: .reader) {
            try await ProjectSession.open(url: self.projectURL)
        }
        let doc = try await oversizedTailDoc("a.md", in: lease.session.documentStore)
        Document.segmentSealThresholdForTesting = 1

        for closer in registry.quitClosers() { await closer() }

        XCTAssertTrue(doc.isClosed, "precondition: the quit closed the piece")
        XCTAssertEqual(segmentCount(doc.docId), 0,
                       "⌘Q's close rotates no segment (D3)")
        await registry.release(lease)
    }

    /// The control: a project close that is not a quit still rotates.
    func test_nonQuitClose_stillRotates() async throws {
        let store = try await DocumentStore.open(url: projectURL)
        let doc = try await oversizedTailDoc("a.md", in: store)
        Document.segmentSealThresholdForTesting = 1

        await store.close()

        XCTAssertEqual(doc.segmentRotationsForTesting, 1)
        XCTAssertEqual(segmentCount(doc.docId), 1,
                       "a non-quit close rotates the oversized tail as before")
    }

    /// A piece switch's close (`Document.close()` with no flag) rotates too.
    func test_documentClose_withoutTheFlag_stillRotates() async throws {
        let store = try await DocumentStore.open(url: projectURL)
        let doc = try await oversizedTailDoc("a.md", in: store)
        Document.segmentSealThresholdForTesting = 1

        await doc.close()

        XCTAssertEqual(segmentCount(doc.docId), 1)
        await store.close()
    }

    /// The quit flush writes the words and leaves the Document open: the close
    /// after it finds nothing to flush, seals, and the words survive a reload.
    func test_flushForQuit_thenClose_keepsTheWordsAcrossAReload() async throws {
        let store = try await DocumentStore.open(url: projectURL)
        let doc = try await loadRegistered("a.md", in: store)
        doc.setParagraph(id: doc.sequence[0], text: "Kept across the quit.")

        await doc.flushForQuit()
        XCTAssertFalse(doc.isClosed)
        XCTAssertTrue(isOnDisk("Kept across the quit.", docId: doc.docId))
        await store.close(forQuit: true)

        let reloaded = try await Document.load(
            url: projectURL.appendingPathComponent("a.md"), device: "t",
            session: "s2", presenter: nil)
        XCTAssertTrue(reloaded.displayText.contains("Kept across the quit."))
        await reloaded.close()
    }

    // MARK: - #167 T4, T6, T7

    /// A Brief is a statement `Document`, held open by its pane and in no
    /// `DocumentStore` registry. ⌘Q's two phases must reach it: typed with
    /// no debounce elapsed, its words are on disk after the quit (T4).
    func test_aStatementTypedJustBeforeQuitIsOnDiskAfterRelaunch() async throws {
        let registry = ProjectSessionRegistry()
        let lease = try await registry.acquire(projectURL, as: .reader) {
            try await ProjectSession.open(url: self.projectURL)
        }
        let store = lease.session.projectStore
        let statement = try await store.createStatement(kind: .intent, scope: .project)
        let url = projectURL.appendingPathComponent(statement.path)
        let brief = try await Document.load(
            url: url, device: DeviceIdentity.author.deviceId, session: "brief",
            presenter: lease.session.documentStore.presenter,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        store.noteStatementDocumentOpened(brief, id: statement.id)
        let typed = "Typed into the Brief a moment before quit."
        brief.setFullText(typed)   // the pane's binding: a fresh Brief has no paragraph yet
        XCTAssertFalse(isOnDisk(typed, docId: brief.docId),
                       "precondition: the Brief's typing is only in memory")

        for closer in registry.quitClosers() { await closer() }

        XCTAssertTrue(brief.isClosed, "the quit closed the Brief it found open")
        let reloaded = try await Document.load(
            url: url, device: DeviceIdentity.author.deviceId, session: "relaunch",
            presenter: nil)
        XCTAssertTrue(reloaded.displayText.contains(typed),
                      "the Brief's last typing survives ⌘Q — found: \(reloaded.displayText)")
        await reloaded.close()
        await registry.release(lease)
    }

    /// A window shut just before ⌘Q leaves its project's close in flight
    /// (`quitClosers` waits for it, never restarts it). Once the quit has
    /// begun, that close rotates no segment either (T6).
    func test_aCloseAlreadyInFlightWhenTheQuitBeginsDoesNotRotate() async throws {
        let registry = ProjectSessionRegistry()
        var quitting = false
        registry.isQuitting = { quitting }
        let lease = try await registry.acquire(projectURL, as: .reader) {
            try await ProjectSession.open(url: self.projectURL)
        }
        let doc = try await oversizedTailDoc("a.md", in: lease.session.documentStore)
        Document.segmentSealThresholdForTesting = 1
        var closeWasInFlight = false
        doc.quitFlushWillRunForTesting = {
            closeWasInFlight = true
            quitting = true   // ⌘Q lands while the close is under way
        }

        await registry.release(lease)

        XCTAssertTrue(closeWasInFlight, "precondition: the quit began mid-close")
        XCTAssertTrue(doc.isClosed)
        XCTAssertEqual(doc.segmentRotationsForTesting, 0,
                       "a close the quit overtook rotates no segment (D3)")
        XCTAssertEqual(segmentCount(doc.docId), 0)
    }

    /// An open still building when the quit begins is not an entry, so no
    /// quit closer reaches it. The acquire refuses it AND closes what it
    /// built (T7).
    func test_anOpenInFlightWhenTheQuitBeginsIsClosed() async throws {
        let registry = ProjectSessionRegistry()
        var quitting = false
        registry.isQuitting = { quitting }
        var built: Document?

        do {
            _ = try await registry.acquire(projectURL, as: .reader) {
                let session = try await ProjectSession.open(url: self.projectURL)
                built = try await self.loadRegistered("a.md", in: session.documentStore)
                quitting = true   // ⌘Q lands before the install
                return session
            }
            XCTFail("an open the quit overtook must be refused")
        } catch ProjectSessionRegistry.AcquireError.quitting {
        }

        let doc = try XCTUnwrap(built)
        XCTAssertTrue(doc.isClosed, "the freshly built session was closed")
        XCTAssertEqual(registry.openCount, 0, "nothing was installed")
    }

    // MARK: - Final review M1, M2: the statements at ⌘Q

    /// A Brief open in `lease`'s session, typed into and not yet flushed.
    private func openBrief(
        _ lease: ProjectSessionRegistry.Lease, typing: String
    ) async throws -> (Document, Statement) {
        let store = lease.session.projectStore
        let statement = try await store.createStatement(kind: .intent, scope: .project)
        let brief = try await Document.load(
            url: projectURL.appendingPathComponent(statement.path), device: DeviceIdentity.author.deviceId,
            session: "brief", presenter: lease.session.documentStore.presenter,
            burstIdle: .seconds(3600), burstMax: .seconds(3600))
        store.noteStatementDocumentOpened(brief, id: statement.id)
        brief.setFullText(typing)
        return (brief, statement)
    }

    /// **The statements go first in both quit phases** (M2): a Brief's last
    /// typing is on disk before any piece's quit flush begins, and the Brief
    /// is closed before any piece's close, so a slow store cannot use up the
    /// quit's bound ahead of it.
    func test_theQuitPhasesReachTheStatementsBeforeThePieces() async throws {
        let registry = ProjectSessionRegistry()
        let lease = try await registry.acquire(projectURL, as: .reader) {
            try await ProjectSession.open(url: self.projectURL)
        }
        let chapter = try await loadRegistered("a.md", in: lease.session.documentStore)
        chapter.setParagraph(id: chapter.sequence[0], text: "A chapter's last words.")
        let typed = "The Brief's last words."
        let (brief, _) = try await openBrief(lease, typing: typed)
        var briefOnDiskAtTheChaptersFlush: Bool?
        chapter.quitFlushWillRunForTesting = { [weak self] in
            briefOnDiskAtTheChaptersFlush = self?.isOnDisk(typed, docId: brief.docId)
        }
        var briefClosedAtTheChaptersClose: Bool?
        chapter.closeBodyWillRun = { briefClosedAtTheChaptersClose = brief.isClosed }

        await lease.session.flushForQuit()
        XCTAssertEqual(briefOnDiskAtTheChaptersFlush, true, "the Brief was flushed before the chapter")
        await lease.session.closeForQuit()
        XCTAssertEqual(briefClosedAtTheChaptersClose, true, "the Brief was closed before the chapter")
        XCTAssertTrue(chapter.isClosed)
        await registry.release(lease)
    }

    /// **A Brief's close that ⌘Q overtakes rotates no segment** (M1): a
    /// pane let go of its Brief (`closeStatementDocument`) and the quit
    /// began while that close ran. The close asks whether to rotate when it
    /// gets there, as a project close does (#167 T6).
    func test_aStatementCloseTheQuitOvertakesDoesNotRotate() async throws {
        let registry = ProjectSessionRegistry()
        var quitting = false
        registry.isQuitting = { quitting }
        let lease = try await registry.acquire(projectURL, as: .reader) {
            try await ProjectSession.open(url: self.projectURL)
        }
        let (brief, statement) = try await openBrief(lease, typing: "Grown past the threshold.")
        try await brief.flushBurstNow()
        Document.segmentSealThresholdForTesting = 1
        brief.closeBodyWillRun = { quitting = true }   // ⌘Q lands while the close is under way

        await lease.session.projectStore.closeStatementDocument(brief, id: statement.id)

        XCTAssertTrue(quitting, "precondition: the quit began mid-close")
        XCTAssertTrue(brief.isClosed)
        XCTAssertEqual(brief.segmentRotationsForTesting, 0, "a close the quit overtook rotates no segment (D3)")
        await registry.release(lease)
    }

    /// The control: a Brief's close with no quit rotates as before.
    func test_aStatementCloseWithNoQuitStillRotates() async throws {
        let registry = ProjectSessionRegistry()
        registry.isQuitting = { false }
        let lease = try await registry.acquire(projectURL, as: .reader) {
            try await ProjectSession.open(url: self.projectURL)
        }
        let (brief, statement) = try await openBrief(lease, typing: "Grown past the threshold.")
        try await brief.flushBurstNow()
        Document.segmentSealThresholdForTesting = 1

        await lease.session.projectStore.closeStatementDocument(brief, id: statement.id)

        XCTAssertEqual(brief.segmentRotationsForTesting, 1)
        await registry.release(lease)
    }
}
