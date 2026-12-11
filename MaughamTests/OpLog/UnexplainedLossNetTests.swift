import XCTest
@testable import Maugham
@testable import MaughamCore

/// **The safety net, end to end** (told-not-silent plan 5 Task 7, design
/// Part 5, RULING-69): the per-device store, and a fault planted in a real
/// `Document`'s merge and adoption is recorded there, with the words.
@MainActor
final class UnexplainedLossNetTests: XCTestCase {

    private let mac = DeviceSlug.make(from: "net-mac")
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func projectDir() throws -> URL {
        let dir = TestTemp.root.appendingPathComponent("net-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func lost(_ doc: String, _ pid: String, _ text: String) -> UnexplainedLoss.Lost {
        UnexplainedLoss.Lost(docId: doc, paragraphId: pid, text: text, afterParagraphId: nil, at: at)
    }

    // MARK: - The store

    func test_theFileIsTheSlugs() {
        let project = URL(fileURLWithPath: "/tmp/project")
        XCTAssertEqual(
            UnexplainedLossStore.fileURL(projectRoot: project, device: mac).path,
            project.appendingPathComponent(".maugham/unexplained.\(mac.raw).json").path)
    }

    func test_recordedEntriesAreKeptPerDocumentAcrossAReopen_andRemoveForgets() throws {
        let project = try projectDir()
        let first = UnexplainedLossStore(projectRoot: project, device: mac)
        let one = lost("d_one", "aaaa", "Alpha."), two = lost("d_two", "bbbb", "Bravo.")
        first.record([one, two])
        first.record([one])
        XCTAssertEqual(first.entries(for: "d_one"), [one], "the same loss twice is one entry")

        let reopened = UnexplainedLossStore(projectRoot: project, device: mac)
        XCTAssertEqual(reopened.entries(for: "d_one"), [one])
        XCTAssertEqual(reopened.entries(for: "d_two"), [two])
        reopened.remove(id: one.id)
        XCTAssertEqual(UnexplainedLossStore(projectRoot: project, device: mac).entries(for: "d_one"), [])
        XCTAssertEqual(UnexplainedLossStore(projectRoot: project, device: mac).entries(for: "d_two"), [two])
    }

    func test_anUnreadableFileReadsAsEmptyAndIsLeftAsItIs() throws {
        let project = try projectDir()
        let url = UnexplainedLossStore.fileURL(projectRoot: project, device: mac)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let store = UnexplainedLossStore(projectRoot: project, device: mac)
        XCTAssertEqual(store.entries(for: "d_one"), [])
        XCTAssertEqual(try Data(contentsOf: url), Data("not json".utf8))
    }

    /// Fix round 1 (M2): an entry for a document the book no longer holds
    /// can never be shown or dismissed, so the session's open forgets it.
    /// Manuscript pieces and statements are kept.
    func test_theSessionsOpenForgetsEntriesForDocumentsTheBookNoLongerHolds() async throws {
        let url = try await ProjectFactory.createNovelProject(
            named: "NetPrune-\(UUID().uuidString.prefix(6))", in: TestTemp.root)
        let manifest = try await ProjectStore.load(from: url).manifest
        let piece = try XCTUnwrap(UnexplainedLossStore.documentIds(
            structure: manifest.structure, statements: []).sorted().first)
        let device = DeviceIdentity.author.slug
        UnexplainedLossStore(projectRoot: url, device: device)
            .record([lost(piece, "aaaa", "Alpha."), lost("d_gone", "bbbb", "Bravo.")])
        let session = try await ProjectSession.open(url: url)
        defer { Task { await session.close() } }
        XCTAssertEqual(session.unexplainedLosses.entries.map(\.docId), [piece])
        XCTAssertEqual(UnexplainedLossStore(projectRoot: url, device: device).entries.map(\.docId), [piece],
                       "and the file is rewritten without it")
    }

    func test_documentIdsAreEveryPieceAtAnyDepthAndEveryStatement() {
        let child = StructureItem(id: "d_child", title: "Child", type: .document, path: "manuscript/c.md")
        let folder = StructureItem(id: "g_part", title: "Part", type: .group, children: [child])
        let ids = UnexplainedLossStore.documentIds(structure: [folder], statements: ["s_brief"])
        XCTAssertEqual(ids, ["d_child", "g_part", "s_brief"])
    }

    // MARK: - A planted fault through a real Document

    /// A merge that drops a paragraph nobody removed records its words.
    func test_aParagraphTheMergeDropsIsRecorded() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", prefix: "NetPlantedMerge")
        defer { Task { await rig.closeAll() } }
        let a = rig.macs[0], b = rig.macs[1]
        let store = UnexplainedLossStore(projectRoot: b.dir, device: mac)
        b.doc.unexplainedLossSink = { store.record($0) }
        a.type("Three.", "Three, again.")
        try await a.flush()
        let two = try XCTUnwrap(b.page().first { $0.text == "Two." }?.id)
        let one = try XCTUnwrap(b.page().first { $0.text == "One." }?.id)
        b.doc.publishedStateWillChangeForTesting = { $0.removeAll { $0 == two } }
        try a.send(to: b)
        try await b.merge()

        let recorded = store.entries(for: b.doc.docId)
        XCTAssertEqual(recorded.map(\.paragraphId), [two])
        XCTAssertEqual(recorded.first?.text, "Two.")
        XCTAssertEqual(recorded.first?.afterParagraphId, one)
    }

    /// The control: the same merge with no fault planted records nothing,
    /// and nor does a peer's witnessed deletion.
    func test_anHonestMergeAndAWitnessedDeletionRecordNothing() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", prefix: "NetHonest")
        defer { Task { await rig.closeAll() } }
        let a = rig.macs[0], b = rig.macs[1]
        a.type("Three.", "Three, again.")
        try await a.flush()
        try await rig.exchange(b, a)
        a.type("Two.\n\n", "")
        try await a.flush()
        try await rig.exchange(b, a)
        XCTAssertFalse(b.page().contains { $0.text == "Two." }, "premise: the deletion reached B")
        XCTAssertEqual(rig.macs.flatMap(\.losses), [])
    }

    /// The adoption that follows a merge's burst is watched too.
    func test_aParagraphTheAdoptionDropsIsRecorded() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", prefix: "NetPlantedAdoption")
        defer { Task { await rig.closeAll() } }
        let b = rig.macs[1]
        b.type("Three.", "Three, typed.")
        try await b.flush()
        let two = try XCTUnwrap(b.page().first { $0.text == "Two." }?.id)
        b.doc.publishedStateWillChangeForTesting = { $0.removeAll { $0 == two } }
        b.doc.adoptTheLogIfSettled()
        XCTAssertEqual(b.losses.map(\.paragraphId), [two])
        XCTAssertEqual(b.losses.first?.text, "Two.")
    }

    /// **The adoption reads what departed at the merges before it** (Task
    /// 7/8 fix round, I1 at the adoption): words a departed line gave a
    /// paragraph, leaving at the adoption, are a departure for trust
    /// (RULING-67), not a loss. The control is the test above.
    func test_wordsADepartedLineGaveThatLeaveAtTheAdoptionAreNoLoss() async throws {
        let rig = try await SyncRig.book("One.\n\nTwo.\n\nThree.", prefix: "NetDepartedAdoption")
        defer { Task { await rig.closeAll() } }
        let b = rig.macs[1]
        b.type("Three.", "Three, typed.")
        try await b.flush()
        let two = try XCTUnwrap(b.page().first { $0.text == "Two." }?.id)
        let theirs = Op(opId: "01DEPARTED", docId: b.doc.docId, at: at, device: "their-mac", session: "s",
                        kind: .typingBurst, changes: [.init(paragraphId: two, prior: nil, next: "Two.")],
                        orderRule: Op.currentOrderRule)
        b.doc.departedSinceAdoption = ([two], [theirs])
        b.doc.publishedStateWillChangeForTesting = { $0.removeAll { $0 == two } }
        b.doc.adoptTheLogIfSettled()
        XCTAssertFalse(b.page().contains { $0.id == two }, "premise: the words left at the adoption")
        XCTAssertEqual(b.losses, [])
        XCTAssertEqual(b.doc.departedSinceAdoption.lines, [], "spent by the adoption")
    }

    // MARK: - The session holds it and every registered document reports to it

    func test_aRegisteredDocumentReportsToTheSessionsStore() async throws {
        let url = try await ProjectFactory.createNovelProject(
            named: "Net-\(UUID().uuidString.prefix(6))", in: TestTemp.root)
        let session = try await ProjectSession.open(url: url)
        defer { Task { await session.close() } }
        let (dir, docURL) = try makeTestProject(prefix: "NetSession", initialMd: "One.")
        _ = dir
        let doc = try await Document.load(url: docURL, device: "test", session: "s", presenter: nil)
        session.documentStore.register(document: doc, for: "manuscript/c1.md")
        let sink = try XCTUnwrap(doc.unexplainedLossSink, "register hands the document the session's net")
        sink([lost(doc.docId, "aaaa", "Alpha.")])
        XCTAssertEqual(session.unexplainedLosses.entries(for: doc.docId).map(\.text), ["Alpha."])
        await doc.close()
    }
}
