import XCTest
import MaughamCore
@testable import Maugham

/// **The Mac raises a book to the told rule's number when it opens it, and
/// keeps it raised** (told-not-silent plan 4, Task 2).
///
/// An older build does not know order rule 3, so it must refuse a book whose
/// log can hold told-rule lines rather than reorder its paragraphs silently.
/// `ProjectManifest.decodeGuardingSchema` already refuses a number above a
/// build's own; this suite pins the half that puts the number there
/// (`DocumentStore.raiseTheToldGate`, awaited in the open) and the half that
/// keeps it there after an old Mac's save lowers it mid-session (the
/// adoption keeps the in-memory number, so this Mac's next save carries it).
///
/// Every test opens a real project folder through `ProjectSession.open`, the
/// production open both the window and the statistics window take.
@MainActor
final class ToldSchemaGateTests: XCTestCase {

    /// The number an existing book carries before a told-rule build opens it.
    /// Written out rather than derived, so the suite fails the day the gate
    /// stops moving anything.
    private let beforeTheTold = 10

    private var projectURL: URL!

    override func setUp() async throws {
        try await super.setUp()
        projectURL = try await ProjectFactory.createNovelProject(
            named: "Told-\(UUID().uuidString.prefix(6))", in: TestTemp.root)
    }

    override func tearDown() async throws {
        if let projectURL {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: projectURL.path)
        }
        projectURL = nil
        try await super.tearDown()
    }

    // MARK: - Fixtures

    private var manifestURL: URL {
        projectURL.appendingPathComponent(ProjectManifest.fileName)
    }

    private func manifestOnDisk() throws -> ProjectManifest {
        try ProjectManifest.makeDecoder().decode(
            ProjectManifest.self, from: Data(contentsOf: manifestURL))
    }

    private func numberOnDisk() -> Int? {
        ProjectManifest.schemaVersion(ofFileAt: manifestURL)
    }

    /// The book as an older build left it: the same manifest at `version`.
    private func writeManifestSchema(_ version: Int) throws {
        var manifest = try manifestOnDisk()
        manifest.schemaVersion = version
        try ProjectManifest.encodeForDisk(manifest).write(to: manifestURL, options: .atomic)
    }

    /// Open and close the book once, so what the first load mints for itself
    /// (the project's id) is already on disk and a later open's bytes differ
    /// only by what the gate did.
    private func settleTheBook() async throws {
        let session = try await ProjectSession.open(url: projectURL)
        await session.close()
    }

    // MARK: - The open raises

    func test_openingABookAtTenRaisesItToEleven() async throws {
        try await settleTheBook()
        try writeManifestSchema(beforeTheTold)
        let before = try manifestOnDisk()

        let session = try await ProjectSession.open(url: projectURL)

        XCTAssertEqual(numberOnDisk(), ProjectManifest.toldSchemaVersion,
                       "the open writes the told number before it returns")
        var after = try manifestOnDisk()
        XCTAssertEqual(after.schemaVersion, ProjectManifest.toldSchemaVersion)
        after.schemaVersion = before.schemaVersion
        XCTAssertEqual(after, before, "only the number changed")
        XCTAssertEqual(session.projectStore.manifest.schemaVersion,
                       ProjectManifest.toldSchemaVersion,
                       "the live store holds the number it will write")
        await session.close()
    }

    func test_aBookAlreadyAtElevenIsNotRewritten() async throws {
        try await settleTheBook()
        XCTAssertEqual(numberOnDisk(), ProjectManifest.toldSchemaVersion,
                       "the premise: a new book starts at the told number")
        let before = try Data(contentsOf: manifestURL)

        let session = try await ProjectSession.open(url: projectURL)

        XCTAssertEqual(try Data(contentsOf: manifestURL), before,
                       "a book already at the number is not written")
        await session.close()
    }

    /// Review Focus 1: an old Mac lowers the number mid-session. The adoption
    /// writes nothing; this Mac's own next structural save carries 11 and the
    /// other Mac's rename.
    func test_aStructuralSaveAfterAdoptingAnOlderManifestWritesEleven() async throws {
        try await settleTheBook()
        try writeManifestSchema(beforeTheTold)
        let session = try await ProjectSession.open(url: projectURL)
        let store = session.projectStore
        XCTAssertEqual(numberOnDisk(), ProjectManifest.toldSchemaVersion)

        // Another device's save, from a build that writes 10, renaming the
        // first chapter.
        var theirs = try manifestOnDisk()
        let renamedId = try XCTUnwrap(theirs.structure.first?.id)
        theirs.structure[0].title = "Renamed Elsewhere"
        theirs.schemaVersion = beforeTheTold
        try ProjectManifest.encodeForDisk(theirs).write(to: manifestURL, options: .atomic)
        session.documentStore.presenterDidChangeSubitem(at: manifestURL)

        XCTAssertEqual(store.manifest.structure.first?.title, "Renamed Elsewhere",
                       "the premise: the other device's manifest was adopted")
        XCTAssertEqual(numberOnDisk(), beforeTheTold, "no write at adoption")
        XCTAssertEqual(store.manifest.schemaVersion, ProjectManifest.toldSchemaVersion,
                       "the adopted copy keeps the told number")

        _ = try await store.addStructureItem(
            parentId: nil, title: "Chapter Mine", kind: .document(.markdown))

        let disk = try manifestOnDisk()
        XCTAssertEqual(disk.schemaVersion, ProjectManifest.toldSchemaVersion,
                       "this Mac's next save writes the told number")
        XCTAssertEqual(disk.structure.first { $0.id == renamedId }?.title,
                       "Renamed Elsewhere", "and carries the other device's rename")
        await session.close()
    }

    /// Review Focus 2: the book cannot be raised. It opens, a chapter loads,
    /// nothing throws to the writer, and the next open tries again.
    func test_aBookThatCannotBeRaisedStillOpens() async throws {
        try await settleTheBook()
        try writeManifestSchema(beforeTheTold)
        let before = try Data(contentsOf: manifestURL)
        // The coordinated door writes a temporary beside the manifest and
        // swaps it in: a read-only project folder refuses exactly that.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: projectURL.path)

        let session = try await ProjectSession.open(url: projectURL)

        XCTAssertEqual(try Data(contentsOf: manifestURL), before,
                       "the premise: the raise could not be written")
        let chapter = try XCTUnwrap(
            session.projectStore.manifest.structure.first { $0.path != nil })
        let path = try XCTUnwrap(chapter.path)
        let doc = try await DocumentStore.loadManuscript(
            path: path, title: chapter.title,
            url: projectURL.appendingPathComponent(path), actor: .author,
            session: "s", presenter: session.documentStore.presenter,
            through: session.documentStore)
        // A chapter of the book loaded (the load would have thrown).
        await doc.close()
        await session.close()

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: projectURL.path)
        let again = try await ProjectSession.open(url: projectURL)
        XCTAssertEqual(numberOnDisk(), ProjectManifest.toldSchemaVersion,
                       "the next open tries again")
        await again.close()
    }

    /// Review Focus 5: a manifest with no readable number (a torn write,
    /// mid-sync) is left exactly as it is.
    func test_aManifestWithNoReadableNumberIsLeftAlone() async throws {
        let torn = Data(#"{"title":"Half a Book","schemaVer"#.utf8)
        try torn.write(to: manifestURL, options: .atomic)

        let store = try await DocumentStore.open(url: projectURL)
        XCTAssertEqual(try Data(contentsOf: manifestURL), torn, "the open wrote nothing")
        await store.raiseTheToldGate()
        XCTAssertEqual(try Data(contentsOf: manifestURL), torn, "nor does the raise asked again")
        await store.close()
    }

    func test_anOlderBuildRefusesTheRaisedBook() async throws {
        try writeManifestSchema(beforeTheTold)
        let session = try await ProjectSession.open(url: projectURL)
        let bytes = try Data(contentsOf: manifestURL)

        XCTAssertThrowsError(try ProjectManifest.decodeGuardingSchema(bytes, ceiling: 10)) {
            XCTAssertEqual($0 as? ProjectManifest.SchemaTooNewError,
                           .init(found: ProjectManifest.toldSchemaVersion, supported: 10))
        }
        await session.close()
    }

    // MARK: - Another device's manifest lands between the read and the write

    /// **Review M1.** The raise reads the manifest, then writes it back
    /// raised. Another device's manifest that syncs in between must not be
    /// overwritten by the stale bytes: it is taken on, and the raise goes
    /// round again on top of it.
    func test_aManifestThatLandsMidRaiseIsKeptAndRaised() async throws {
        try await settleTheBook()
        let session = try await ProjectSession.open(url: projectURL)
        let ds = session.documentStore
        // An older Mac's save lowers the number mid-session.
        try writeManifestSchema(beforeTheTold)
        ds.presenterDidChangeSubitem(at: manifestURL)
        XCTAssertEqual(numberOnDisk(), beforeTheTold, "the premise: a raise is owed")

        var theirs = try manifestOnDisk()
        theirs.title = "Written Elsewhere"
        theirs.schemaVersion = beforeTheTold
        let theirBytes = try ProjectManifest.encodeForDisk(theirs)
        var writes = 0
        ds.writeManifestWillWrite = {
            writes += 1
            guard writes == 1 else { return }
            // Their save lands after the raise read and before it writes; no
            // presenter callback has run for it yet.
            try? theirBytes.write(to: self.manifestURL, options: .atomic)
        }

        await ds.raiseTheToldGate()
        ds.writeManifestWillWrite = nil

        let disk = try manifestOnDisk()
        XCTAssertEqual(disk.title, "Written Elsewhere",
                       "the other device's manifest was not overwritten")
        XCTAssertEqual(disk.schemaVersion, ProjectManifest.toldSchemaVersion,
                       "and it was raised")
        XCTAssertEqual(session.projectStore.manifest.title, "Written Elsewhere",
                       "it was adopted, not swallowed as this window's own echo")
        await session.close()
    }

    /// The control: with nobody else writing, the raise writes once and
    /// changes only the number.
    func test_anUncontestedRaiseWritesOnceAndOnlyTheNumber() async throws {
        try await settleTheBook()
        let session = try await ProjectSession.open(url: projectURL)
        let ds = session.documentStore
        try writeManifestSchema(beforeTheTold)
        ds.presenterDidChangeSubitem(at: manifestURL)
        let before = try Data(contentsOf: manifestURL)
        var writes = 0
        ds.writeManifestWillWrite = { writes += 1 }

        await ds.raiseTheToldGate()
        ds.writeManifestWillWrite = nil

        XCTAssertEqual(writes, 1)
        XCTAssertEqual(
            try Data(contentsOf: manifestURL),
            ProjectManifest.raising(before, toAtLeast: ProjectManifest.toldSchemaVersion))
        await session.close()
    }

    /// A manifest that changes under every attempt is never written over, and
    /// the raise still does not throw: the next open tries again.
    func test_aManifestThatNeverSettlesIsLeftAsItsOwnerWroteIt() async throws {
        try await settleTheBook()
        let session = try await ProjectSession.open(url: projectURL)
        let ds = session.documentStore
        try writeManifestSchema(beforeTheTold)
        ds.presenterDidChangeSubitem(at: manifestURL)
        var theirs = try manifestOnDisk()
        theirs.schemaVersion = beforeTheTold
        var round = 0
        ds.writeManifestWillWrite = {
            round += 1
            theirs.title = "Elsewhere \(round)"
            try? ProjectManifest.encodeForDisk(theirs)
                .write(to: self.manifestURL, options: .atomic)
        }

        await ds.raiseTheToldGate()
        ds.writeManifestWillWrite = nil

        let disk = try manifestOnDisk()
        XCTAssertEqual(disk.title, "Elsewhere \(round)", "the last foreign save stands")
        XCTAssertEqual(disk.schemaVersion, beforeTheTold,
                       "unraised; the next open tries again")
        XCTAssertGreaterThan(round, 1, "it went round again")
        await session.close()
    }

    /// The narrowing gate raises to 9 and never to 11; this gate raises to
    /// 11. A narrowed book at 9 ends at 11, and the narrowing heal (which
    /// the open also starts) does not take it anywhere else.
    func test_aNarrowedBookAtNineIsRaisedToEleven() async throws {
        try writeManifestSchema(ProjectManifest.narrowingSchemaVersion)

        let session = try await ProjectSession.open(url: projectURL)
        XCTAssertEqual(numberOnDisk(), ProjectManifest.toldSchemaVersion)

        await session.documentStore.healTheSchemaGateIfNarrowed()
        XCTAssertEqual(numberOnDisk(), ProjectManifest.toldSchemaVersion,
                       "the narrowing heal leaves the told number standing")
        await session.close()
    }
}
