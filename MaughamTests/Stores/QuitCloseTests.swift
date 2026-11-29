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
        device: String = "t"
    ) async throws -> Document {
        let url = projectURL.appendingPathComponent(name)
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
    private func isOnDisk(_ text: String, docId: String) -> Bool {
        let needle = Data(text.utf8)
        var files = OpLogStore.opLogFileURLs(forDocId: docId, in: projectURL)
        let pendingDir = projectURL.appendingPathComponent(".maugham/pending")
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
}
