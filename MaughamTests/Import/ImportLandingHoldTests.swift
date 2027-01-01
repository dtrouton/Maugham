import SwiftUI
import XCTest
@testable import MaughamCore
@testable import Maugham

/// A new piece belongs to its landing from the moment the binder lists it until
/// the landing is over: nobody else opens it between (#175, I3).
@MainActor
final class ImportLandingHoldTests: XCTestCase {

    private var root: URL!
    private var sessions: ProjectSessionRegistry!
    private var lease: ProjectSessionRegistry.Lease!

    override class func setUp() {
        super.setUp()
        FontWarmup.ensure()
    }

    override func setUp() async throws {
        root = TestTemp.root.appendingPathComponent("landing-hold-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        Document.localIdentitiesForTesting = LocalIdentities.softwareForTesting()
        Document.deviceStateForTesting = OpLogDeviceState(fileURL: root.appendingPathComponent("op-log-state.json"))
        sessions = ProjectSessionRegistry()
        let url = try await NewProjectChoice.kind(.novel).create(named: "Harbour", in: root, shape: .sections)
        lease = try await sessions.acquire(url, as: .reader) { try await ProjectSession.open(url: url) }
    }

    override func tearDown() async throws {
        await sessions.release(lease)
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        try? FileManager.default.removeItem(at: root)
    }

    private var store: ProjectStore { lease.session.projectStore }
    private var documents: DocumentStore { lease.session.documentStore }

    /// What the landing of a piece with a picture does to its words.
    private static let typed = "Before.\n\nAfter."
    private static let words = "Before.\n\n![The pier](../assets/pier.png)\n\nAfter."

    private func load(_ item: StructureItem) async throws -> Document {
        let path = try XCTUnwrap(item.path)
        return try await DocumentStore.loadManuscript(
            path: path, title: item.title, url: store.url.appendingPathComponent(path), actor: .author,
            session: "another", presenter: documents.presenter, through: documents)
    }

    private struct Stopped: Error {}

    private func add(_ text: @escaping @MainActor (StructureItem) async throws -> String,
                     whileOpen: @escaping @MainActor (Document) async -> Void = { _ in }) async throws -> StructureItem {
        try await store.addPieceHolding(Self.typed, title: "The Net", linkedTo: nil,
                                        landing: NewPieceLanding(text: text, whileOpen: whileOpen))
    }

    /// What the door says to anybody else, or nil where it opened.
    private func refusal(_ item: StructureItem) async throws -> Error? {
        do { try await load(item).close(); return nil } catch { return error }
    }

    private func another(_ kind: ProjectType) async throws {
        await sessions.release(lease)
        let url = try await NewProjectChoice.kind(kind).create(named: "Quay \(kind)", in: root, shape: .sections)
        lease = try await sessions.acquire(url, as: .reader) { try await ProjectSession.open(url: url) }
    }

    // MARK: - The door

    func test_nobodyElseOpensAPieceUntilItHasLanded() async throws {
        for kind in [ProjectType.novel, .collection] {
            try await another(kind)
            var said: [Error?] = []
            let made = try await add({ item in
                said.append(try await self.refusal(item))
                return Self.words
            }, whileOpen: { document in
                let item = self.store.manifest.structure.last!
                said.append(try? await self.refusal(item))
                XCTAssertEqual(document.displayText, Self.words)
            })
            XCTAssertEqual(said.map { $0 as? ManuscriptBeingImported }, [.init(title: "The Net"), .init(title: "The Net")], "\(kind)")
            let document = try await load(made)
            XCTAssertEqual(document.displayText, Self.words)
            await document.close()
        }
    }

    /// Whoever first sees it in the binder finds it held. (The save between the two
    /// does not wait today, so this cannot tell a hold taken just after it.)
    func test_aPieceIsHeldFromTheMomentItIsListed() async throws {
        for kind in [ProjectType.novel, .collection] {
            try await another(kind)
            let before = store.manifest.structure.count
            var firstSeen: Bool?
            let adding = Task { try await self.add { _ in Self.words } }
            for _ in 0..<1_000_000 where firstSeen == nil {
                await Task.yield()
                if store.manifest.structure.count > before, let path = store.manifest.structure.last?.path {
                    firstSeen = documents.isWithdrawn(path: path)
                }
            }
            XCTAssertEqual(firstSeen, true, "\(kind)")
            let made = try await adding.value
            let path = try XCTUnwrap(made.path)
            XCTAssertFalse(documents.isWithdrawn(path: path))
        }
    }

    /// Whoever waits is let go once the piece is gone, never before.
    func test_aLandingThatFailsGivesThePieceBackOnceItIsTakenOut() async throws {
        let ways: [(String, @MainActor (StructureItem) async throws -> String)] = [
            ("a throw", { _ in throw Stopped() }),
            ("a cancel", { _ in throw CancellationError() }),
            ("words no document keeps", { _ in Self.words + "\n\n\n" }),
        ]
        for (way, text) in ways {
            var path = ""
            var waiter: Task<Bool, Never>?
            do {
                _ = try await add { item in
                    path = item.path ?? ""
                    waiter = Task { [path] in
                        await self.documents.waitWhileWithdrawn(path: path)
                        return TreeWalk.find(id: item.id, in: self.store.manifest.structure) != nil
                    }
                    await RunLoopPump.until(deadline: 5) { self.documents.loadsWaiting(path: path) == 1 }
                    return try await text(item)
                }
                XCTFail("it landed after \(way)")
            } catch {
                XCTAssertTrue(error is NewPieceNotLanded, "\(way): \(error)")
            }
            XCTAssertFalse(documents.isWithdrawn(path: path), way)
            let sawIt = await waiter?.value
            XCTAssertEqual(sawIt, false, "after \(way) a waiting editor found the piece still there")
        }
    }

    func test_aPieceWhoseListingCannotBeSavedIsGivenBack() async throws {
        func writable(_ yes: Bool) {
            try? FileManager.default.setAttributes([.posixPermissions: yes ? 0o755 : 0o555], ofItemAtPath: store.url.path)
        }
        let returns = documents.withdrawalReturns
        writable(false)
        defer { writable(true) }
        do {
            _ = try await add { _ in Self.words }
            XCTFail("it landed")
        } catch {
            XCTAssertTrue(error is NewPieceNotLanded, "\(error)")
        }
        XCTAssertEqual(documents.withdrawalReturns, returns + 1)
    }

    /// The piece a new project is made with was listed before its landing.
    func test_aNewProjectsFirstPieceIsHeldToo() async throws {
        let item = try XCTUnwrap(TreeWalk.first(in: store.manifest.structure) { $0.type == .document })
        var said: Error?
        try await store.openFirstPiece(item, holding: "", NewPieceLanding(text: { item in
            said = try await self.refusal(item)
            return Self.words
        }, whileOpen: { _ in }))
        XCTAssertEqual(said as? ManuscriptBeingImported, .init(title: item.title))
        let after = try await refusal(item)
        XCTAssertNil(after)
    }

    /// The landing writes at the path it was given: a mover that would take the
    /// piece from there, itself or by renumbering, is refused before anything
    /// closes or moves, and the piece lands whole.
    func test_aPieceThatIsLandingIsNotMovedRenamedOrDeleted() async throws {
        for kind in [ProjectType.novel, .collection] {
            try await another(kind)
            if kind == .collection {
                _ = try await store.addLoosePiece(title: "The Pier", format: .markdown)
            }
            let first = try XCTUnwrap(store.manifest.structure.first)
            var said: [String: String] = [:]
            func trying(_ verb: String, _ act: () async throws -> Void) async {
                do { try await act() } catch { said[verb] = error.localizedDescription }
            }
            var listed: [String?] = []
            let made = try await add { item in
                listed = self.store.manifest.structure.map(\.path)
                let last = self.store.manifest.structure.count
                if kind == .collection {
                    await trying("rename") { try await self.store.renamePiece(pieceId: item.id, newTitle: "Nets") }
                    await trying("move") { try await self.store.movePiece(pieceId: item.id, toIndex: 0) }
                    await trying("renumber") { try await self.store.movePiece(pieceId: first.id, toIndex: last) }
                } else {
                    await trying("rename") { _ = try await self.store.renameStructureItem(id: item.id, newTitle: "Nets") }
                    await trying("move") { try await self.store.moveStructureItem(id: item.id, toParentId: nil, atIndex: 0) }
                    await trying("renumber") { try await self.store.moveStructureItem(id: first.id, toParentId: nil, atIndex: last) }
                }
                await trying("delete") { try await self.store.deleteStructureItem(id: item.id) }
                XCTAssertEqual(self.store.manifest.structure.map(\.path), listed, "\(kind)")
                return Self.words
            }
            let sentence = ManuscriptBeingImported(title: "The Net").localizedDescription
            XCTAssertEqual(said, ["rename": sentence, "move": sentence, "renumber": sentence, "delete": sentence], "\(kind)")
            let document = try await load(made)
            XCTAssertEqual(document.displayText, Self.words, "\(kind)")
            await document.close()
            if kind == .collection {
                try await store.movePiece(pieceId: made.id, toIndex: 0)
            } else {
                try await store.moveStructureItem(id: made.id, toParentId: nil, atIndex: 0)
            }
            XCTAssertEqual(store.manifest.structure.first?.id, made.id, "\(kind): held after it landed")
        }
    }

    /// Promoting stages the piece's file itself, past the movers, so it asks
    /// before it plans or closes anything. Disable experiment: drop the ask and
    /// the piece becomes a project under its landing.
    func test_aPieceThatIsLandingIsNotPromoted() async throws {
        try await another(.collection)
        let destination = root.appendingPathComponent("The Net alone")
        var said: Error?
        let made = try await add { item in
            do { _ = try await self.store.promotePieceToProject(pieceId: item.id, destination: destination) } catch { said = error }
            return Self.words
        }
        XCTAssertEqual(said as? ManuscriptBeingImported, .init(title: "The Net"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let document = try await load(made)
        XCTAssertEqual(document.displayText, Self.words)
        await document.close()
        _ = try await store.promotePieceToProject(pieceId: made.id, destination: destination)
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path), "once it has landed it can be")
    }

    func test_claudeIsToldToTryAgain() {
        let payload = MCPToolsCallHandler.toolErrorPayload(for: ManuscriptBeingImported(title: "The Net"))
        XCTAssertEqual(payload.error, "being_imported")
        XCTAssertEqual(payload.message, "\u{201C}The Net\u{201D} is still being imported \u{2014} try again in a moment.")
    }

    // MARK: - The editor

    @Observable @MainActor
    final class Selection { var id: String? }

    private struct Centre: View {
        let store: ProjectStore
        let documentStore: DocumentStore
        let selection: Selection
        @State private var control = EditorControl()
        @State private var referenceIndex = ReferenceIndexHost()

        var body: some View {
            EditorHost(store: store, documentStore: documentStore, selectedItemId: selection.id,
                       control: control, referenceIndex: referenceIndex)
        }
    }

    /// The writer clicks the new chapter while its pictures are being kept: it
    /// lands whole, and then opens by itself.
    func test_aPieceClickedWhileItLandsIsKeptAndThenOpens() async throws {
        let selection = Selection()
        let window = TestWindow.mount(
            Centre(store: store, documentStore: documents, selection: selection).environment(UserPreferences()),
            size: CGSize(width: 600, height: 500))
        defer { window.close() }
        var openedMidway = false
        let made = try await store.addPieceHolding(Self.typed, title: "The Net", linkedTo: nil, landing: NewPieceLanding(
            text: { item in
                selection.id = item.id
                let path = item.path ?? ""
                await RunLoopPump.until(deadline: 5) { self.documents.document(for: path) != nil || self.documents.loadsWaiting(path: path) > 0 }
                openedMidway = self.documents.document(for: path) != nil
                return Self.words
            }, whileOpen: { _ in }))
        XCTAssertFalse(openedMidway, "the editor opened a piece that was still landing")
        let path = try XCTUnwrap(made.path)
        await RunLoopPump.until(deadline: 5) { self.documents.document(for: path) != nil }
        XCTAssertEqual(documents.document(for: path)?.displayText, Self.words, "the editor did not open it once it had landed")
        selection.id = nil
        await documents.document(for: path)?.close()
        documents.unregister(path: path)
    }
}
