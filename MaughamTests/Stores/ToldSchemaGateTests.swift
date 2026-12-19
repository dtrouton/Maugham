import XCTest
import MaughamCore
@testable import Maugham

/// **The Mac raises a book to this build's number when it opens it, and
/// keeps it raised** (told-not-silent plan 4, Task 2, for 11; plan 5 Task 3,
/// R-A, for 12; recorded-not-guessed plan 2a, for 13).
///
/// An older build does not know order rule 3 (at 10) or words-only re-mint
/// matching under order rule 4 (at 11), so it must refuse a book whose log
/// can hold such lines rather than derive a different page from it.
/// `ProjectManifest.decodeGuardingSchema` already refuses a number above a
/// build's own; this suite pins the half that puts the number there
/// (`DocumentStore.raiseToThisBuildsNumber`, awaited in the open) and the half that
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

    /// The number this build raises a book to (`currentSchemaVersion`),
    /// written out for the same reason.
    private let thisBuilds = 13

    /// The number a told-rule build without words-only matching wrote.
    private let beforeWordsOnly = 11

    /// The number a words-only build (before the records, order rule 5) wrote.
    private let beforeRecords = 12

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

    func test_openingABookAtTenRaisesItToThisBuildsNumber() async throws {
        try await settleTheBook()
        try writeManifestSchema(beforeTheTold)
        let before = try manifestOnDisk()

        let session = try await ProjectSession.open(url: projectURL)

        XCTAssertEqual(numberOnDisk(), thisBuilds,
                       "the open writes this build's number before it returns")
        var after = try manifestOnDisk()
        XCTAssertEqual(after.schemaVersion, thisBuilds)
        after.schemaVersion = before.schemaVersion
        XCTAssertEqual(after, before, "only the number changed")
        XCTAssertEqual(session.projectStore.manifest.schemaVersion,
                       thisBuilds,
                       "the live store holds the number it will write")
        await session.close()
    }

    func test_aBookAlreadyAtThisBuildsNumberIsNotRewritten() async throws {
        try await settleTheBook()
        XCTAssertEqual(numberOnDisk(), thisBuilds,
                       "the premise: a new book starts at this build's number")
        let before = try Data(contentsOf: manifestURL)

        let session = try await ProjectSession.open(url: projectURL)

        XCTAssertEqual(try Data(contentsOf: manifestURL), before,
                       "a book already at the number is not written")
        let held = await session.documentStore.raiseToThisBuildsNumber()
        XCTAssertEqual(held, .alreadyHeld, "#170 N4: the answer says the gate is held")
        await session.close()
    }

    /// Review Focus 1: an old Mac lowers the number mid-session. The adoption
    /// writes nothing; this Mac's own next structural save carries this
    /// build's number and the other Mac's rename.
    func test_aStructuralSaveAfterAdoptingAnOlderManifestWritesThisBuildsNumber() async throws {
        try await settleTheBook()
        try writeManifestSchema(beforeTheTold)
        let session = try await ProjectSession.open(url: projectURL)
        let store = session.projectStore
        XCTAssertEqual(numberOnDisk(), thisBuilds)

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
        XCTAssertEqual(store.manifest.schemaVersion, thisBuilds,
                       "the adopted copy keeps this build's number")

        _ = try await store.addStructureItem(
            parentId: nil, title: "Chapter Mine", kind: .document(.markdown))

        let disk = try manifestOnDisk()
        XCTAssertEqual(disk.schemaVersion, thisBuilds,
                       "this Mac's next save writes this build's number")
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
        // #170 N4: not holding the gate is told, never silent.
        let refused = await session.documentStore.raiseToThisBuildsNumber()
        XCTAssertEqual(refused, .notHeld(.writeRefused), "the answer says the gate is not held, and why")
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
        XCTAssertEqual(numberOnDisk(), thisBuilds,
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
        let outcome = await store.raiseToThisBuildsNumber()
        XCTAssertEqual(try Data(contentsOf: manifestURL), torn, "nor does the raise asked again")
        XCTAssertEqual(outcome, .notHeld(.unreadableNumber), "#170 N4: and it says the gate is not held")
        await store.close()
    }

    func test_anOlderBuildRefusesTheRaisedBook() async throws {
        try writeManifestSchema(beforeTheTold)
        let session = try await ProjectSession.open(url: projectURL)
        let bytes = try Data(contentsOf: manifestURL)

        for ceiling in [beforeTheTold, beforeWordsOnly, beforeRecords] {
            XCTAssertThrowsError(try ProjectManifest.decodeGuardingSchema(bytes, ceiling: ceiling)) {
                XCTAssertEqual($0 as? ProjectManifest.SchemaTooNewError,
                               .init(found: thisBuilds, supported: ceiling))
            }
        }
        await session.close()
    }

    /// Plan 5, R-A: a book a told-rule build (11) left is raised to this build's number at
    /// open, and only the number changes; the phone's told rule still holds
    /// there (`holdsTheToldRule` asks for 11).
    func test_openingABookAtElevenRaisesItToThisBuildsNumber() async throws {
        try await settleTheBook()
        try writeManifestSchema(beforeWordsOnly)
        let before = try manifestOnDisk()

        let session = try await ProjectSession.open(url: projectURL)

        XCTAssertEqual(numberOnDisk(), thisBuilds)
        var after = try manifestOnDisk()
        after.schemaVersion = before.schemaVersion
        XCTAssertEqual(after, before, "only the number changed")
        XCTAssertEqual(session.projectStore.manifest.schemaVersion, thisBuilds)
        XCTAssertTrue(ProjectManifest.holdsTheToldRule(schemaVersion: numberOnDisk()))
        await session.close()
    }

    /// Recorded-not-guessed plan 2a: a book a words-only build (12) left is
    /// raised to 13 at open, by the open and not by content; only the number
    /// changes. An old build with the book already open is the inherited limit.
    func test_openingABookAtTwelveRaisesItToThirteen() async throws {
        try await settleTheBook()
        try writeManifestSchema(beforeRecords)
        let before = try manifestOnDisk()

        let session = try await ProjectSession.open(url: projectURL)

        XCTAssertEqual(numberOnDisk(), 13)
        var after = try manifestOnDisk()
        after.schemaVersion = before.schemaVersion
        XCTAssertEqual(after, before, "only the number changed")
        XCTAssertEqual(session.projectStore.manifest.schemaVersion, 13)
        await session.close()
    }

    func test_thisBuildsNumberIsTheCurrentSchema() {
        XCTAssertEqual(ProjectManifest.currentSchemaVersion, 13, "the literal this suite is written for")
        XCTAssertEqual(beforeRecords, ProjectManifest.currentSchemaVersion - 1)
        XCTAssertEqual(thisBuilds, ProjectManifest.currentSchemaVersion)
        XCTAssertEqual(beforeWordsOnly, ProjectManifest.toldSchemaVersion)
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

        await ds.raiseToThisBuildsNumber()
        ds.writeManifestWillWrite = nil

        let disk = try manifestOnDisk()
        XCTAssertEqual(disk.title, "Written Elsewhere",
                       "the other device's manifest was not overwritten")
        XCTAssertEqual(disk.schemaVersion, thisBuilds,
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

        let outcome = await ds.raiseToThisBuildsNumber()
        ds.writeManifestWillWrite = nil

        XCTAssertEqual(outcome, .raised, "#170 N4")
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(
            try Data(contentsOf: manifestURL),
            ProjectManifest.raising(before, toAtLeast: thisBuilds))
        await session.close()
    }

    /// #170 N4: the door's own read decides what a raise that wrote nothing
    /// says. A number gone unreadable between the first read and the door is
    /// the gate not held, for that reason; one another device raised
    /// meanwhile is the gate held.
    func test_whatTheDoorFoundIsTheAnswerWhenTheRaiseWritesNothing() async throws {
        try await settleTheBook()
        let session = try await ProjectSession.open(url: projectURL)
        let ds = session.documentStore
        try writeManifestSchema(beforeTheTold)
        ds.presenterDidChangeSubitem(at: manifestURL)

        var raised = try manifestOnDisk()
        raised.schemaVersion = thisBuilds
        let raisedBytes = try ProjectManifest.encodeForDisk(raised)
        ds.raiseWillReadAtTheDoorForTesting = {
            try? raisedBytes.write(to: self.manifestURL, options: .atomic)
        }
        let held = await ds.raiseToThisBuildsNumber()
        XCTAssertEqual(held, .alreadyHeld, "raised elsewhere meanwhile: held")

        try writeManifestSchema(beforeTheTold)
        ds.presenterDidChangeSubitem(at: manifestURL)
        let torn = Data(#"{"title":"Half a Book","schemaVer"#.utf8)
        ds.raiseWillReadAtTheDoorForTesting = {
            try? torn.write(to: self.manifestURL, options: .atomic)
        }
        let unreadable = await ds.raiseToThisBuildsNumber()
        ds.raiseWillReadAtTheDoorForTesting = nil
        XCTAssertEqual(unreadable, .notHeld(.unreadableNumber), "unreadable at the door: not held, and why")
        XCTAssertEqual(try Data(contentsOf: manifestURL), torn, "left as it is")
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

        let outcome = await ds.raiseToThisBuildsNumber()
        ds.writeManifestWillWrite = nil

        XCTAssertEqual(outcome, .notHeld(.keptChanging), "#170 N4: told, never silent")
        let disk = try manifestOnDisk()
        XCTAssertEqual(disk.title, "Elsewhere \(round)", "the last foreign save stands")
        XCTAssertEqual(disk.schemaVersion, beforeTheTold,
                       "unraised; the next open tries again")
        XCTAssertGreaterThan(round, 1, "it went round again")
        await session.close()
    }

    /// The narrowing gate raises to 9 and never higher; this gate raises to
    /// this build's number. A narrowed book at 9 ends there, and the
    /// narrowing heal (which the open also starts) does not take it anywhere
    /// else.
    func test_aNarrowedBookAtNineIsRaisedToThisBuildsNumber() async throws {
        try writeManifestSchema(ProjectManifest.narrowingSchemaVersion)

        let session = try await ProjectSession.open(url: projectURL)
        XCTAssertEqual(numberOnDisk(), thisBuilds)

        await session.documentStore.healTheSchemaGateIfNarrowed()
        XCTAssertEqual(numberOnDisk(), thisBuilds,
                       "the narrowing heal leaves this build's number standing")
        await session.close()
    }
}
