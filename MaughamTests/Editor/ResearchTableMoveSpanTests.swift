import XCTest
@testable import Maugham
@testable import MaughamCore

/// **The table door honours the move span the note door honours, and a flush
/// with no store keeps the table aside** (#154 T4, T5). A verb moving a table
/// holds its file's old path empty for a moment: a save from outside the verb
/// that meets it is not a vanished file. A timer's save stays dirty and quiet
/// and lands where the table now is; a flush keeps the table aside, a direct
/// save says so. A flush with no `DocumentStore` keeps the table aside under
/// the project's own conflicts folder. No control is pressed (tripwire 33).
@MainActor
final class ResearchTableMoveSpanTests: XCTestCase {

    private var projectURL: URL!
    private var stores: [DocumentStore] = []
    private var noticeObservers: [NSObjectProtocol] = []

    override func setUp() async throws {
        projectURL = TestTemp.root.appendingPathComponent("tablespan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: projectURL.appendingPathComponent("manuscript"), withIntermediateDirectories: true)
        let identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(
            fileURL: projectURL.appendingPathComponent("op-log-state.json"))
        Document.registryCacheForTesting = RegistryCache(
            fileURL: projectURL.appendingPathComponent("registry-cache.json"),
            identity: identities.author.fingerprint)
        Document.admissionMemoryForTesting = AdmissionMemory(
            fileURL: projectURL.appendingPathComponent("admission-memory.json"),
            identity: identities.author.fingerprint)
    }

    override func tearDown() async throws {
        for observer in noticeObservers { NotificationCenter.default.removeObserver(observer) }
        noticeObservers = []
        for store in stores { await store.close() }
        stores = []
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        Document.registryCacheForTesting = nil
        Document.admissionMemoryForTesting = nil
        try? FileManager.default.removeItem(at: projectURL)
    }

    private func file(_ relative: String) -> URL { projectURL.appendingPathComponent(relative) }

    private func openBook(keepStore: Bool = true) async throws -> (DocumentStore, ProjectStore) {
        try "Words.\n".write(to: file("manuscript/a.md"), atomically: true, encoding: .utf8)
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [StructureItem(id: "doc-a", title: "A", type: .document, path: "manuscript/a.md")],
            research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: file(ProjectManifest.fileName))
        let store = try await DocumentStore.open(url: projectURL)
        if keepStore { stores.append(store) }
        let doc = try await Document.load(
            url: file("manuscript/a.md"), actor: .author, session: "boot", presenter: nil)
        await doc.close()
        let projectStore = try await ProjectStore.load(from: projectURL)
        projectStore.documentStore = store
        store.projectStore = projectStore
        return (store, projectStore)
    }

    private func csv(_ text: String) throws -> URL {
        let folder = TestTemp.root.appendingPathComponent("span-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("model.csv")
        try Data(text.utf8).write(to: url)
        return url
    }

    private final class Heard: @unchecked Sendable { var notices: [String] = [] }   // main actor only

    private func listen() -> Heard {
        let heard = Heard()
        noticeObservers.append(NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamDocumentNotice, object: nil, queue: nil
        ) { note in
            if let message = note.userInfo?[MaughamEvent.noticeMessageKey] as? String {
                MainActor.assumeIsolated { heard.notices.append(message) }
            }
        })
        return heard
    }

    @MainActor private final class Span {
        var release: CheckedContinuation<Void, Never>?
        var verb: Task<Void, Never>?
        func end() async {
            release?.resume()
            release = nil
            await verb?.value
        }
    }

    private func spanHeldOpen(over ids: [String], _ projectStore: ProjectStore,
                              then rest: @escaping @MainActor () async throws -> Void) async -> Span {
        let span = Span()
        await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
            span.verb = Task { @MainActor in
                try? await projectStore.withResearchItemsInFlight(ids) {
                    await withCheckedContinuation { (gate: CheckedContinuation<Void, Never>) in
                        span.release = gate
                        entered.resume()
                    }
                    try await rest()
                }
            }
        }
        return span
    }

    private func conflictFiles() -> [String] {
        let dir = file(".maugham/conflicts")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    private func editRent(_ host: ResearchTableHost) async throws {
        let table = host.state.table
        try await host.setCell(Cell(content: .value(.number(20))),
                               at: CellKey(row: table.rows[1], column: table.columns[1]), undoManager: nil)
    }

    private static let beingMoved = "it was being moved or deleted just then"

    /// A table whose file is out of its place for the span (the mover has taken
    /// it), put at `newPath` where the span's body ends.
    private struct Moving { let item: ResearchItem; let host: ResearchTableHost; let oldPath: String
        let newPath: String; let stash: URL }

    private func moving(_ store: DocumentStore, _ projectStore: ProjectStore) async throws -> Moving {
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try csv("Item,Amount\nRent,10\n"))
        let host = try await store.openResearchTable(itemId: item.id)
        host.saveDelay = .seconds(3600)
        let oldPath = try XCTUnwrap(item.path)
        let newPath = "research/moved-\(UUID().uuidString.prefix(6)).csv"
        let stash = TestTemp.root.appendingPathComponent("stash-\(UUID().uuidString).csv")
        try FileManager.default.moveItem(at: file(oldPath), to: stash)
        return Moving(item: item, host: host, oldPath: oldPath, newPath: newPath, stash: stash)
    }

    private func finishTheMove(_ m: Moving, _ projectStore: ProjectStore) throws {
        try FileManager.default.createDirectory(
            at: file("research"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: m.stash, to: file(m.newPath))
        projectStore.mutateResearchItem(id: m.item.id) { $0.path = m.newPath }
    }

    // MARK: - T4

    /// A timer's save that meets the span says nothing and writes no backup;
    /// when the span ends its timer is set again and the table lands where it
    /// now is.
    func test_aTimerSaveDuringTheSpanStaysQuietAndLandsAfterTheMove() async throws {
        let (store, projectStore) = try await openBook()
        let m = try await moving(store, projectStore)
        let heard = listen()
        try await editRent(m.host)
        let span = await spanHeldOpen(over: [m.item.id], projectStore) { [self] in
            try finishTheMove(m, projectStore)
        }
        await m.host.saveAsTheTimerForTesting()
        XCTAssertTrue(m.host.isDirty, "the edit waits")
        XCTAssertEqual(heard.notices, [], "no notice")
        XCTAssertEqual(conflictFiles(), [], "no backup")

        m.host.saveDelay = .zero
        await span.end()
        let rearmed = try XCTUnwrap(m.host.scheduledSave, "the span's end set the timer again")
        await rearmed.value
        XCTAssertFalse(m.host.isDirty)
        XCTAssertTrue(try String(contentsOf: file(m.newPath), encoding: .utf8).contains("20"),
                      "the table landed at the new path")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(m.oldPath).path))
        XCTAssertEqual(heard.notices, [])
    }

    /// A flush that meets the span keeps the table aside, said in the note
    /// door's words.
    func test_aFlushDuringTheSpanKeepsTheTableAsideSayingWhy() async throws {
        let (store, projectStore) = try await openBook()
        let m = try await moving(store, projectStore)
        let heard = listen()
        try await editRent(m.host)
        let span = await spanHeldOpen(over: [m.item.id], projectStore) { [self] in
            try finishTheMove(m, projectStore)
        }
        await m.host.flush()
        let backups = conflictFiles()
        XCTAssertEqual(backups.count, 1, "kept aside: \(backups)")
        XCTAssertEqual(heard.notices.count, 1, "\(heard.notices)")
        XCTAssertTrue(heard.notices.first?.hasPrefix("Couldn’t save “model”: \(Self.beingMoved). Your edits were kept") == true,
                      "\(heard.notices)")
        await span.end()
    }

    /// An assistant's save says the same sentence and writes nothing.
    func test_anAssistantsSaveDuringTheSpanIsRefusedSayingWhy() async throws {
        let (store, projectStore) = try await openBook()
        let m = try await moving(store, projectStore)
        let heard = listen()
        let span = await spanHeldOpen(over: [m.item.id], projectStore) { [self] in
            try finishTheMove(m, projectStore)
        }
        do {
            try await m.host.assistantEdit { table in
                table.setCell(Cell(content: .value(.number(20))),
                              at: CellKey(row: table.rows[1], column: table.columns[1]))
            }
            XCTFail("refused")
        } catch is ResearchTableHost.NotSaved {}
        XCTAssertEqual(heard.notices, ["Couldn’t save “model”: \(Self.beingMoved)."])
        await span.end()
    }

    /// The control: a file that is gone with no verb moving it keeps today's arm.
    func test_aMissingFileWithNoVerbMovingItKeepsTheOldRefusal() async throws {
        let (store, projectStore) = try await openBook()
        let m = try await moving(store, projectStore)
        let heard = listen()
        try await editRent(m.host)
        await m.host.saveAsTheTimerForTesting()
        XCTAssertEqual(heard.notices, ["“model” isn’t there any more, so its edits weren’t saved."])
        try? FileManager.default.removeItem(at: m.stash)
    }

    // MARK: - T5

    /// A host whose store has gone flushes its table aside under the
    /// project's conflicts folder, and says so; a timer's save stays refused.
    func test_aFlushWithNoStoreKeepsTheTableAside() async throws {
        let heard = listen()
        let (store, projectStore) = try await openBook()
        let item = try await projectStore.addResearchAsset(parentId: nil, fromURL: try csv("Item,Amount\nRent,10\n"))
        let host = try await store.openResearchTable(itemId: item.id)
        host.saveDelay = .seconds(3600)
        try await editRent(host)
        host.dropStoreForTesting()
        await host.flush()
        XCTAssertTrue(conflictFiles().contains { $0.contains("-unsaved-") }, "\(conflictFiles())")
        XCTAssertEqual(heard.notices.count, 1, "\(heard.notices)")
        XCTAssertTrue(heard.notices.first?.hasPrefix("Couldn’t save a Research table: the project was closing. Your edits were kept") == true,
                      "\(heard.notices)")
    }
}
