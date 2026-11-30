import XCTest
import AppKit
@testable import Maugham
@testable import MaughamCore

/// **Every writer of an existing Research note's text goes through the note
/// door** (note versions plan 2, Task 4): a wiki rename's link sweep, Search &
/// Replace, and a note's asset refs rewritten after a rename or a move each
/// keep the text they replace as a version, and none is undone by an edit the
/// editor had queued. A palette card keeps a version the same way (Denver,
/// 2026-11-11). The promotion writers are pinned in
/// `PromotionPerformerTests` beside their fixture.
@MainActor
final class ResearchNoteWritersTests: XCTestCase {

    private var projectURL: URL!
    private var stores: [DocumentStore] = []
    private var lockedPaths: [URL] = []

    override func setUp() async throws {
        projectURL = TestTemp.root.appendingPathComponent("notewriters-\(UUID().uuidString)")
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
        for path in lockedPaths {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
        }
        lockedPaths = []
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

    // MARK: - Fixture

    /// A novel with one chapter, "Alpha", and both stores wired both ways, as
    /// `ProjectSession.open` wires them.
    private func openBook() async throws -> (DocumentStore, ProjectStore) {
        try writeBook()
        let store = try await DocumentStore.open(url: projectURL)
        stores.append(store)
        let doc = try await Document.load(
            url: file("manuscript/a.md"), actor: .author, session: "boot", presenter: nil)
        await doc.close()
        let projectStore = try await ProjectStore.load(from: projectURL)
        projectStore.documentStore = store
        store.projectStore = projectStore
        return (store, projectStore)
    }

    /// The book's files on disk: one chapter, "Alpha", and its manifest.
    private func writeBook() throws {
        try "Words.\n".write(to: file("manuscript/a.md"), atomically: true, encoding: .utf8)
        let manifest = ProjectManifest(
            type: .novel, title: "T", author: "A", created: Date(), modified: Date(),
            structure: [StructureItem(id: "doc-a", title: "Alpha", type: .document, path: "manuscript/a.md")],
            research: [])
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(manifest).write(to: file(ProjectManifest.fileName))
    }

    private func file(_ relative: String) -> URL { projectURL.appendingPathComponent(relative) }

    /// A note made the way the writer makes one, holding `text` on disk.
    private func note(_ text: String, titled title: String = "Notes",
                      in projectStore: ProjectStore) async throws -> ResearchItem {
        let item = try await projectStore.createResearchNote(scope: .shared, title: title)
        try Data(text.utf8).write(to: file(try XCTUnwrap(item.path)))
        return item
    }

    private func current(_ item: ResearchItem, _ projectStore: ProjectStore) throws -> ResearchItem {
        try XCTUnwrap(projectStore.findResearchItem(id: item.id, in: projectStore.manifest.research))
    }

    private func text(of item: ResearchItem, _ projectStore: ProjectStore) throws -> String {
        String(decoding: try Data(contentsOf: file(try XCTUnwrap(current(item, projectStore).path))),
               as: UTF8.self)
    }

    private func versions(of item: ResearchItem) -> [ResearchVersion] {
        ResearchVersionStore(projectURL: projectURL).versions(itemId: item.id)
    }

    /// The text of the newest version kept for `item`.
    private func newestVersionText(of item: ResearchItem) throws -> String {
        let newest = try XCTUnwrap(versions(of: item).max(by: { $0.savedAt < $1.savedAt }),
                                   "no version was kept")
        XCTAssertEqual(newest.payload, .note)
        return String(decoding: try ResearchVersionStore(projectURL: projectURL).read(newest).0,
                      as: UTF8.self)
    }

    /// An edit the open editor has queued and not yet saved (its debounce
    /// never fires on its own inside the test).
    private func queueEdit(_ text: String, of item: ResearchItem, _ store: DocumentStore) {
        store.researchNoteDoor.saveDelay = .seconds(3600)
        store.scheduleNoteSave(itemId: item.id, text: text)
        XCTAssertTrue(store.researchNoteHasPendingSave(itemId: item.id))
    }

    /// The editor's own save of `text`, flushed now: afterwards the store
    /// knows the bytes on disk and the writer's typing run is under way.
    private func typed(_ text: String, into item: ResearchItem, _ store: DocumentStore) async throws {
        store.researchNoteDoor.saveDelay = .seconds(3600)
        store.scheduleNoteSave(itemId: item.id, text: text)
        try await store.flushPendingSave()
    }

    private func versionTexts(of item: ResearchItem) throws -> [String] {
        let versions = ResearchVersionStore(projectURL: projectURL)
        return try versions.versions(itemId: item.id).map {
            String(decoding: try versions.read($0).0, as: UTF8.self)
        }
    }

    private final class Heard: @unchecked Sendable { var notices: [String] = [] }   // touched on the main actor only
    private var noticeObservers: [NSObjectProtocol] = []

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

    private func search(_ query: String, _ projectStore: ProjectStore) async -> SearchResults {
        await ProjectSearchEngine().search(query: query, options: SearchOptions(), in: projectStore)
    }

    private func lock(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path)
        lockedPaths.append(url)
    }

    // MARK: - The rename's link sweep (recon §6 row 4)

    func test_aWikiRenameKeepsTheLinkingNotesTextAsAVersion() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("See [[Alpha]] for the fog.", in: projectStore)

        await projectStore.propagateWikiLinkRename(excludeId: "doc-a", oldTitle: "Alpha", newTitle: "Omega")

        XCTAssertEqual(try text(of: item, projectStore), "See [[Omega]] for the fog.")
        XCTAssertEqual(try newestVersionText(of: item), "See [[Alpha]] for the fog.",
                       "the text the rename replaced is a version")
        XCTAssertGreaterThan(store.researchNoteReloadCount(itemId: item.id), 0,
                             "an editor open on the note re-reads it")
    }

    func test_aWikiRenameOverAQueuedEditKeepsTheEdit() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("See [[Alpha]].", in: projectStore)
        queueEdit("See [[Alpha]]. Typed a moment ago.", of: item, store)

        await projectStore.propagateWikiLinkRename(excludeId: "doc-a", oldTitle: "Alpha", newTitle: "Omega")
        try await store.flushPendingSave()

        XCTAssertEqual(try text(of: item, projectStore), "See [[Omega]]. Typed a moment ago.",
                       "the queued edit is saved first and renamed with the rest")
    }

    func test_aWikiRenameThatRewritesAPaletteCardKeepsItsTextAsAVersion() async throws {
        let (store, projectStore) = try await openBook()
        let card = try await projectStore.addPaletteCard(title: "Fog", kind: .other)
        let cardText = "# Fog\n\nThe light in [[Alpha]].\n"
        try Data(cardText.utf8).write(to: file(try XCTUnwrap(card.path)))

        await projectStore.propagateWikiLinkRename(excludeId: "doc-a", oldTitle: "Alpha", newTitle: "Omega")

        XCTAssertEqual(try text(of: card, projectStore), "# Fog\n\nThe light in [[Omega]].\n",
                       "the card is still rewritten")
        XCTAssertEqual(try newestVersionText(of: card), cardText, "the card's text the rename replaced is a version")
        XCTAssertGreaterThan(store.researchNoteReloadCount(itemId: card.id), 0,
                             "a card editor open on it re-reads it")
    }

    // MARK: - Search & Replace (recon §6 row 5)

    func test_replaceAllKeepsTheNotesTextAsAVersion() async throws {
        let (_, projectStore) = try await openBook()
        let item = try await note("The fog came in. The fog stayed.", in: projectStore)

        let results = await search("fog", projectStore)
        XCTAssertEqual(results.matches.filter { $0.documentSource == .research }.count, 2)
        try await projectStore.replaceAll(in: results, with: "mist")

        XCTAssertEqual(try text(of: item, projectStore), "The mist came in. The mist stayed.")
        XCTAssertEqual(try newestVersionText(of: item), "The fog came in. The fog stayed.")
    }

    func test_replaceMatchKeepsTheNotesTextAsAVersion() async throws {
        let (_, projectStore) = try await openBook()
        let item = try await note("The fog came in.", in: projectStore)

        let results = await search("fog", projectStore)
        projectStore.currentSearch = results
        let match = try XCTUnwrap(results.matches.first { $0.documentSource == .research })
        try await projectStore.replaceMatch(match, with: "mist")

        XCTAssertEqual(try text(of: item, projectStore), "The mist came in.")
        XCTAssertEqual(try newestVersionText(of: item), "The fog came in.")
    }

    /// The editor's queued edit used to land AFTER the raw write and put the
    /// unreplaced text back: Replace now flushes first and writes through the
    /// door, so both the edit and the replacement stand.
    func test_replaceAllOverANoteWithAnUnflushedEditDoesNotClobberIt() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("The fog came in.", in: projectStore)
        let results = await search("fog", projectStore)
        queueEdit("The fog came in. Then the rain.", of: item, store)

        try await projectStore.replaceAll(in: results, with: "mist")
        try await store.flushPendingSave()

        XCTAssertEqual(try text(of: item, projectStore), "The mist came in. Then the rain.")
        XCTAssertFalse(store.researchNoteHasPendingSave(itemId: item.id))
    }

    func test_replaceAllInAPaletteCardKeepsItsTextAsAVersion() async throws {
        let (_, projectStore) = try await openBook()
        let card = try await projectStore.addPaletteCard(title: "Weather", kind: .other)
        try Data("# Weather\n\nCold fog.\n".utf8).write(to: file(try XCTUnwrap(card.path)))

        try await projectStore.replaceAll(in: await search("fog", projectStore), with: "mist")

        XCTAssertEqual(try text(of: card, projectStore), "# Weather\n\nCold mist.\n")
        XCTAssertEqual(try newestVersionText(of: card), "# Weather\n\nCold fog.\n")
    }

    /// A Replace whose version cannot be kept is refused by the door, and
    /// the door's notice is the one thing said (#154 R4, the coordinator's
    /// ruling): a single Replace adds no error of its own, and Replace All
    /// names the note in no list of its own, and goes on (RULING-52).
    func test_aReplaceWhoseVersionCannotBeKeptSaysOnlyTheDoorsNotice_andLeavesTheNote() async throws {
        let (_, projectStore) = try await openBook()
        let item = try await note("The fog came in.", in: projectStore)
        try lock(file(".maugham/research-versions"))
        let results = await search("fog", projectStore)
        projectStore.currentSearch = results
        let doorSays = "“Notes”’s previous version couldn’t be kept, so your edits weren’t saved over it."

        let single = listen()
        try await projectStore.replaceMatch(try XCTUnwrap(researchMatches(results).first), with: "mist")
        XCTAssertEqual(single.notices, [doorSays], "the door's notice, and nothing else")
        XCTAssertEqual(try text(of: item, projectStore), "The fog came in.")

        let all = listen()
        let outcome = try await projectStore.replaceAll(in: await search("fog", projectStore), with: "mist")
        XCTAssertEqual(outcome.leftAlone, [], "not named again")
        XCTAssertEqual(outcome.couldNotBeSaved, [])
        XCTAssertNil(outcome.notice, "the outcome says nothing more")
        XCTAssertEqual(all.notices, [doorSays])
        XCTAssertEqual(try text(of: item, projectStore), "The fog came in.")
    }

    /// A note the door refuses without a word (here: it stopped being a
    /// note as the save was queued) is named by Replace, once, in its own
    /// sentence — by the single Replace's error, and in Replace All's outcome.
    func test_aReplaceTheDoorRefusesSilentlyIsNamedOnce() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("The fog came in.", in: projectStore)
        let sentence = "Left as it was — “Notes” couldn’t be saved. Search again."
        func unNoteItAsItsSaveIsQueued() {
            store.researchNoteDoor.enqueuedForTesting = { [weak store, weak projectStore] id in
                guard id == item.id else { return }
                store?.researchNoteDoor.enqueuedForTesting = nil
                projectStore?.mutateResearchItem(id: id) { $0.kind = .pdf }
            }
        }
        let results = await search("fog", projectStore)
        projectStore.currentSearch = results
        let heard = listen()

        unNoteItAsItsSaveIsQueued()
        do {
            try await projectStore.replaceMatch(try XCTUnwrap(researchMatches(results).first), with: "mist")
            XCTFail("a replace the door refused silently must say so")
        } catch ProjectStoreError.fileSystemError(let reason) {
            XCTAssertEqual(reason, sentence)
        }
        XCTAssertEqual(heard.notices, [], "the door said nothing")

        projectStore.mutateResearchItem(id: item.id) { $0.kind = .document }
        let again = await search("fog", projectStore)
        unNoteItAsItsSaveIsQueued()
        let outcome = try await projectStore.replaceAll(in: again, with: "mist")
        XCTAssertEqual(outcome.couldNotBeSaved, ["Notes"])
        XCTAssertEqual(outcome.leftAlone, [])
        XCTAssertEqual(outcome.notice, sentence)
        XCTAssertEqual(heard.notices, [])
        XCTAssertEqual(try text(of: item, projectStore), "The fog came in.")
    }

    // MARK: - Replace re-finds its match in the text it read (#141 N2)

    /// The research matches of `results`, left to right.
    private func researchMatches(_ results: SearchResults) -> [SearchMatch] {
        results.matches.filter { $0.documentSource == .research }
            .sorted { $0.charRangeInDocument.location < $1.charRangeInDocument.location }
    }

    // MARK: - Replace refuses when the occurrences changed since the search (final fix wave)

    /// An edit on the clicked occurrence's own line changes what the result
    /// showed, so Replace refuses rather than guess (final fix wave): the
    /// edit stands, nothing is written, and the results are refreshed.
    func test_replaceAfterAnEditOnTheClickedOccurrencesLineIsRefused() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("alpha beta alpha", in: projectStore)
        let results = await search("alpha", projectStore)
        projectStore.currentSearch = results
        let matches = researchMatches(results)
        XCTAssertEqual(matches.count, 2)
        queueEdit("xx alpha beta alpha", of: item, store)

        try await assertReplaceIsRefused(matches[1], of: item, before: "alpha beta alpha",
                                         leaving: "xx alpha beta alpha",
                                         projectStore, store)
    }

    /// `match` is refused as stale; the note holds exactly `edited` (the
    /// writer's queued edit, saved by Replace's flush and untouched by
    /// Replace); the only version kept is the one the writer's own save kept
    /// of `before` — Replace kept none of `edited` — and no open editor
    /// re-read; and the results are refreshed to what the note holds now.
    private func assertReplaceIsRefused(
        _ match: SearchMatch, of item: ResearchItem, before: String, leaving edited: String,
        _ projectStore: ProjectStore, _ store: DocumentStore,
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let reloads = store.researchNoteReloadCount(itemId: item.id)
        do {
            try await projectStore.replaceMatch(match, with: "Z")
            XCTFail("a Replace whose occurrences changed since the search must be refused",
                    file: file, line: line)
        } catch ProjectStoreError.staleSearchMatch {}
        XCTAssertEqual(try text(of: item, projectStore), edited, "Replace wrote nothing",
                       file: file, line: line)
        XCTAssertEqual(try versionTexts(of: item), [before],
                       "only the writer's own save kept a version; Replace kept none", file: file, line: line)
        XCTAssertEqual(store.researchNoteReloadCount(itemId: item.id), reloads,
                       "nothing went through the door, so no open editor re-reads", file: file, line: line)
        let fresh = researchMatches(try XCTUnwrap(projectStore.currentSearch))
        XCTAssertEqual(fresh.count, Self.occurrences(of: match, in: edited),
                       "the refusal refreshed the results", file: file, line: line)
        XCTAssertTrue(fresh.allSatisfy { $0.id != match.id }, file: file, line: line)
    }

    /// How many times the query `match` was found by occurs in `text` (the
    /// tests' queries are plain words, case as written).
    private static func occurrences(of match: SearchMatch, in text: String) -> Int {
        let query = (match.linePreview as NSString).substring(with: match.matchRangeInLine)
        return text.components(separatedBy: query).count - 1
    }

    /// One more "Anna." typed before the clicked (second) one: ordinal 1 now
    /// names the line just typed — the same words, so only the count tells.
    func test_replaceAfterAnOccurrenceWasAddedBeforeTheClickedOneIsRefused() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("Anna.\nAnna.", in: projectStore)
        let results = await search("Anna", projectStore)
        projectStore.currentSearch = results
        let matches = researchMatches(results)
        XCTAssertEqual(matches.count, 2)
        queueEdit("Anna.\nAnna.\nAnna.", of: item, store)

        try await assertReplaceIsRefused(matches[1], of: item, before: "Anna.\nAnna.",
                                         leaving: "Anna.\nAnna.\nAnna.",
                                         projectStore, store)
    }

    /// One occurrence added before the clicked one and one removed after
    /// it: the count is as the search found it, but ordinal 1 now names a
    /// line the result never showed.
    func test_replaceAfterOneOccurrenceWasAddedAndAnotherRemovedIsRefused() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("Anna one.\nAnna two.\nAnna three.", in: projectStore)
        let results = await search("Anna", projectStore)
        projectStore.currentSearch = results
        let matches = researchMatches(results)
        XCTAssertEqual(matches.count, 3)
        let edited = "Anna one.\nAnna new.\nAnna two.\nBob three."
        queueEdit(edited, of: item, store)

        try await assertReplaceIsRefused(matches[1], of: item, before: "Anna one.\nAnna two.\nAnna three.",
                                         leaving: edited, projectStore, store)
    }

    /// The control: an edit elsewhere — a line typed above, moving every
    /// offset and line number — neither adds nor removes an occurrence and
    /// leaves the clicked line alone, so the clicked occurrence is replaced,
    /// re-found in the text just read, never at the old offsets.
    func test_replaceAfterAnEditThatLeavesTheOccurrencesAloneStillReplacesTheClickedOne() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("Anna one.\nAnna two.", in: projectStore)
        let results = await search("Anna", projectStore)
        projectStore.currentSearch = results
        let matches = researchMatches(results)
        XCTAssertEqual(matches.count, 2)
        queueEdit("Prologue.\nAnna one.\nAnna two.", of: item, store)

        try await projectStore.replaceMatch(matches[1], with: "Z")

        XCTAssertEqual(try text(of: item, projectStore), "Prologue.\nAnna one.\nZ two.")
        XCTAssertEqual(try newestVersionText(of: item), "Prologue.\nAnna one.\nAnna two.",
                       "a note's Replace still keeps what it replaced")
    }

    // MARK: - The check reads the text the search read (final fix wave, correction)

    /// The research matches of `results` in `item`, left to right.
    private func researchMatches(_ results: SearchResults, in item: ResearchItem) -> [SearchMatch] {
        researchMatches(results).filter { $0.documentPath == item.path }
    }

    /// The search reads `stripAnchors(stored)`, which joins `\r\n` lines with
    /// `\n`; the Replace still lands on the clicked occurrence in the stored
    /// text, and every other `\r\n` is left exactly as it was.
    func test_replaceInANoteWithWindowsLineEndingsReplacesTheClickedOccurrence() async throws {
        let (_, projectStore) = try await openBook()
        let stored = "Anna one.\r\nAnna two.\r\nThe end.\r\n"
        let item = try await note(stored, in: projectStore)
        let results = await search("Anna", projectStore)
        projectStore.currentSearch = results
        let matches = researchMatches(results)
        XCTAssertEqual(matches.count, 2)

        try await projectStore.replaceMatch(matches[1], with: "Z")

        XCTAssertEqual(try text(of: item, projectStore), "Anna one.\r\nZ two.\r\nThe end.\r\n")
        XCTAssertEqual(try newestVersionText(of: item), stored, "a note's Replace still keeps what it replaced")
    }

    /// The search trims the note's leading and trailing whitespace; a Replace
    /// on its first or its last line lands in place, the whitespace kept.
    func test_replaceOnTheEdgeLinesOfANoteWithLeadingAndTrailingWhitespaceReplacesTheClickedOccurrence() async throws {
        let (_, projectStore) = try await openBook()
        let stored = "  Anna one.\nAnna two.  \n\n"
        let first = try await note(stored, titled: "First", in: projectStore)
        let last = try await note(stored, titled: "Last", in: projectStore)
        let results = await search("Anna", projectStore)
        projectStore.currentSearch = results
        let firstMatches = researchMatches(results, in: try current(first, projectStore))
        XCTAssertEqual(firstMatches.count, 2)

        try await projectStore.replaceMatch(firstMatches[0], with: "Z")

        XCTAssertEqual(try text(of: first, projectStore), "  Z one.\nAnna two.  \n\n")
        let lastMatches = researchMatches(try XCTUnwrap(projectStore.currentSearch),
                                          in: try current(last, projectStore))
        XCTAssertEqual(lastMatches.count, 2)

        try await projectStore.replaceMatch(lastMatches[1], with: "Z")

        XCTAssertEqual(try text(of: last, projectStore), "  Anna one.\nZ two.  \n\n")
    }

    /// The protection still holds in a `\r\n` note: one more occurrence typed
    /// before the clicked one is refused, nothing written.
    func test_replaceInAWindowsLineEndingNoteStillRefusesWhenAnOccurrenceWasAdded() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("Anna.\r\nAnna.\r\n", in: projectStore)
        let results = await search("Anna", projectStore)
        projectStore.currentSearch = results
        let matches = researchMatches(results)
        XCTAssertEqual(matches.count, 2)
        queueEdit("Anna.\r\nAnna.\r\nAnna.\r\n", of: item, store)

        try await assertReplaceIsRefused(matches[1], of: item, before: "Anna.\r\nAnna.\r\n",
                                         leaving: "Anna.\r\nAnna.\r\nAnna.\r\n", projectStore, store)
    }

    /// A line shaped like a paragraph anchor is dropped from what the search
    /// reads; when it holds the query, the stored text holds one occurrence
    /// more than the results listed, so the Replace is refused rather than
    /// aimed at the anchor.
    func test_replaceInANoteHoldingAnAnchorShapedLineWithTheQueryIsRefused() async throws {
        let (store, projectStore) = try await openBook()
        let stored = "<!-- ¶ab12 -->\nab12 is here."
        let item = try await note(stored, in: projectStore)
        let results = await search("ab12", projectStore)
        projectStore.currentSearch = results
        let matches = researchMatches(results)
        XCTAssertEqual(matches.count, 1, "the search does not see the anchor-shaped line")

        do {
            try await projectStore.replaceMatch(matches[0], with: "Z")
            XCTFail("a Replace whose stored text holds an occurrence the search did not list must be refused")
        } catch ProjectStoreError.staleSearchMatch {}
        XCTAssertEqual(try text(of: item, projectStore), stored, "Replace wrote nothing")
        XCTAssertTrue(versions(of: item).isEmpty, "nothing was written, so nothing was kept")
        XCTAssertEqual(store.researchNoteReloadCount(itemId: item.id), 0)
    }

    /// Replace All in a `\r\n` note (not the clicked-occurrence rule)
    /// replaces both and keeps the line endings.
    func test_replaceAllInAWindowsLineEndingNoteKeepsTheLineEndings() async throws {
        let (_, projectStore) = try await openBook()
        let item = try await note("Anna one.\r\nAnna two.\r\n", in: projectStore)

        try await projectStore.replaceAll(in: await search("Anna", projectStore), with: "Z")

        XCTAssertEqual(try text(of: item, projectStore), "Z one.\r\nZ two.\r\n")
    }

    /// **A single Replace leaves the results fresh, and a stale match is
    /// refused** — the research arm's mirror of
    /// `ProjectSearchReplaceTests.test_aSecondReplaceOfTheSameStaleMatchIsRefused_andAFreshMatchLands`:
    /// the same match value clicked again, or another from the old list,
    /// says "search again" and writes nothing; the match the fresh results
    /// list second replaces that one.
    func test_aSecondReplaceOfTheSameStaleMatchInANoteIsRefused_andAFreshMatchLands() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("fog one fog two fog three", in: projectStore)
        let results = await search("fog", projectStore)
        projectStore.currentSearch = results
        let matches = researchMatches(results)
        XCTAssertEqual(matches.count, 3)

        try await projectStore.replaceMatch(matches[0], with: "mist!!")

        let fresh = researchMatches(try XCTUnwrap(projectStore.currentSearch))
        XCTAssertEqual(fresh.map(\.charRangeInDocument.location), [11, 19],
                       "the results are fresh when the Replace returns")
        XCTAssertTrue(Set(fresh.map(\.id)).isDisjoint(with: matches.map(\.id)))
        let reloads = store.researchNoteReloadCount(itemId: item.id)
        let kept = versions(of: item).count

        for stale in [matches[0], matches[1]] {
            do {
                try await projectStore.replaceMatch(stale, with: "mist!!")
                XCTFail("a match from the old results must be refused")
            } catch ProjectStoreError.staleSearchMatch {}
        }
        XCTAssertEqual(try text(of: item, projectStore), "mist!! one fog two fog three",
                       "a refused Replace writes nothing")
        XCTAssertEqual(versions(of: item).count, kept, "and keeps nothing")
        XCTAssertEqual(store.researchNoteReloadCount(itemId: item.id), reloads)

        try await projectStore.replaceMatch(fresh[1], with: "mist!!")

        XCTAssertEqual(try text(of: item, projectStore), "mist!! one fog two mist!! three")
    }

    /// **Replace clicked twice quickly on the same match** (Review Focus 5):
    /// both presses in flight at once; one lands, the other finds the match
    /// gone and says so — it never replaces the next occurrence.
    func test_replaceClickedTwiceQuicklyOnTheSameNoteMatchReplacesOnce() async throws {
        let (_, projectStore) = try await openBook()
        let item = try await note("fog one fog two fog three", in: projectStore)
        let results = await search("fog", projectStore)
        projectStore.currentSearch = results
        let first = try XCTUnwrap(researchMatches(results).first)

        func press() async -> Bool {
            do {
                try await projectStore.replaceMatch(first, with: "mist!!")
                return true
            } catch ProjectStoreError.staleSearchMatch {
                return false
            } catch {
                XCTFail("unexpected: \(error)")
                return false
            }
        }
        let one = Task { await press() }
        let two = Task { await press() }
        let landed = [await one.value, await two.value]

        XCTAssertEqual(landed.filter { $0 }.count, 1, "one press lands, one is refused: \(landed)")
        XCTAssertEqual(try text(of: item, projectStore), "mist!! one fog two fog three")
    }

    /// **A single Replace of an old match after Replace All is refused** —
    /// the research arm's mirror of
    /// `ProjectSearchReplaceTests.test_aSingleReplaceOfAnOldMatchAfterReplaceAllIsRefused`.
    func test_aSingleReplaceOfAnOldNoteMatchAfterReplaceAllIsRefused() async throws {
        let (_, projectStore) = try await openBook()
        let item = try await note("Tom met Tom.", in: projectStore)
        let results = await search("Tom", projectStore)
        projectStore.currentSearch = results
        let old = researchMatches(results)
        XCTAssertEqual(old.count, 2)

        try await projectStore.replaceAll(in: results, with: "Tommy")

        XCTAssertEqual(researchMatches(try XCTUnwrap(projectStore.currentSearch))
                        .map(\.charRangeInDocument.location), [0, 10],
                       "the results are fresh when Replace All returns")
        let kept = versions(of: item).count
        do {
            try await projectStore.replaceMatch(old[1], with: "Tommy")
            XCTFail("a match from before Replace All must be refused")
        } catch ProjectStoreError.staleSearchMatch {}
        XCTAssertEqual(try text(of: item, projectStore), "Tommy met Tommy.", "the text is as Replace All left it")
        XCTAssertEqual(versions(of: item).count, kept, "and nothing more was kept")
    }

    func test_replaceMatchWhoseQueryIsGoneFromTheNoteThrowsAndWritesNothing() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("The fog came in.", in: projectStore)
        let results = await search("fog", projectStore)
        projectStore.currentSearch = results
        let match = try XCTUnwrap(researchMatches(results).first)
        try Data("The rain came in.".utf8).write(to: file(try XCTUnwrap(item.path)))

        do {
            try await projectStore.replaceMatch(match, with: "mist")
            XCTFail("a match whose query has left the note must say so")
        } catch ProjectStoreError.staleSearchMatch {}
        XCTAssertEqual(try text(of: item, projectStore), "The rain came in.")
        XCTAssertTrue(versions(of: item).isEmpty, "nothing was written, so nothing was kept")
        XCTAssertEqual(store.researchNoteReloadCount(itemId: item.id), 0,
                       "nothing went through the door, so no open editor re-reads")
    }

    /// Fewer occurrences than the ordinal clicked: the second match's
    /// ordinal is past what the note now holds, so Replace refuses with
    /// "That match has changed. Search again."
    func test_replaceMatchWhoseNoteNowHoldsFewerMatchesThanItsOrdinalThrowsAndWritesNothing() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("fog and fog", in: projectStore)
        let results = await search("fog", projectStore)
        projectStore.currentSearch = results
        let matches = researchMatches(results)
        XCTAssertEqual(matches.count, 2)
        try Data("fog and rain".utf8).write(to: file(try XCTUnwrap(item.path)))

        do {
            try await projectStore.replaceMatch(matches[1], with: "mist")
            XCTFail("an ordinal past what the note holds must say so")
        } catch ProjectStoreError.staleSearchMatch {}
        XCTAssertEqual(try text(of: item, projectStore), "fog and rain")
        XCTAssertTrue(versions(of: item).isEmpty, "nothing was written, so nothing was kept")
        XCTAssertEqual(store.researchNoteReloadCount(itemId: item.id), 0,
                       "nothing went through the door, so no open editor re-reads")
    }

    /// A note whose query is gone by the time Replace All runs is skipped:
    /// nothing is written to it and nothing is kept.
    func test_replaceAllSkipsANoteWhoseQueryIsGone() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("The fog came in.", in: projectStore)
        let results = await search("fog", projectStore)
        XCTAssertEqual(researchMatches(results).count, 1)
        try Data("The rain came in.".utf8).write(to: file(try XCTUnwrap(item.path)))

        let outcome = try await projectStore.replaceAll(in: results, with: "mist")

        XCTAssertEqual(try text(of: item, projectStore), "The rain came in.")
        XCTAssertTrue(versions(of: item).isEmpty, "nothing was written, so nothing was kept")
        XCTAssertEqual(store.researchNoteReloadCount(itemId: item.id), 0,
                       "nothing went through the door, so no open editor re-reads")
        XCTAssertEqual(outcome.leftAlone, [], "nothing was left alone: there was nothing to replace")
    }

    /// `replaceAll` returns what it left alone, not a count; the three
    /// replacements are counted in the note itself.
    func test_replaceAllReplacesWhatTheNoteHoldsNow() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("fog and fog", in: projectStore)
        let results = await search("fog", projectStore)
        XCTAssertEqual(researchMatches(results).count, 2)
        queueEdit("fog and fog and fog", of: item, store)

        try await projectStore.replaceAll(in: results, with: "mist")

        XCTAssertEqual(try text(of: item, projectStore), "mist and mist and mist")
        let after = await search("mist", projectStore)
        XCTAssertEqual(researchMatches(after).count, 3)
    }

    // MARK: - Replace is compare-and-swap (#147 R2)

    /// Lands `outside` on `item`'s file once, as the door is about to read
    /// it: after Replace's own read, before anything is written.
    private func landOutsideAfterReplacesRead(_ outside: String, on item: ResearchItem,
                                              _ store: DocumentStore) throws {
        let url = file(try XCTUnwrap(item.path))
        store.researchNoteDoor.willReadForTesting = { [weak store] itemId in
            guard itemId == item.id else { return }
            store?.researchNoteDoor.willReadForTesting = nil
            try? Data(outside.utf8).write(to: url)
        }
    }

    /// A change made outside Maugham between Replace's read of a note and
    /// the door's write is never written over: Replace refuses as stale, the
    /// outside text stands, and nothing is kept as a version.
    func test_aNoteChangedOutsideBetweenReplacesReadAndItsWriteIsRefused_andTheOutsideTextStands() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("The fog came in.", in: projectStore)
        let results = await search("fog", projectStore)
        projectStore.currentSearch = results
        let match = try XCTUnwrap(researchMatches(results).first)
        try landOutsideAfterReplacesRead("The fog came in. From outside.", on: item, store)

        do {
            try await projectStore.replaceMatch(match, with: "mist")
            XCTFail("a note changed since Replace read it must be refused")
        } catch ProjectStoreError.staleSearchMatch {}

        XCTAssertEqual(try text(of: item, projectStore), "The fog came in. From outside.",
                       "the outside bytes are on disk untouched")
        XCTAssertTrue(versions(of: item).isEmpty, "nothing was written, so nothing was kept")
        XCTAssertEqual(store.researchNoteReloadCount(itemId: item.id), 0,
                       "nothing was written, so no open editor re-reads")
    }

    /// Replace All skips (does not abort on) a note changed outside after
    /// its read: that note is left as it was and named in its own list
    /// (`changedSinceRead`, never with the documents this Mac may not
    /// change), and every other note is still replaced.
    func test_replaceAllSkipsANoteChangedOutsideAfterItsRead_andReplacesTheRest() async throws {
        let (store, projectStore) = try await openBook()
        let changed = try await note("The fog came in.", titled: "Changed", in: projectStore)
        let other = try await note("The fog stayed.", titled: "Other", in: projectStore)
        let results = await search("fog", projectStore)
        XCTAssertEqual(researchMatches(results).count, 2)
        try landOutsideAfterReplacesRead("The fog came in. From outside.", on: changed, store)

        let outcome = try await projectStore.replaceAll(in: results, with: "mist")

        XCTAssertEqual(try text(of: changed, projectStore), "The fog came in. From outside.")
        XCTAssertTrue(versions(of: changed).isEmpty, "nothing was written over it, so nothing was kept")
        XCTAssertEqual(try text(of: other, projectStore), "The mist stayed.", "the rest is replaced")
        XCTAssertEqual(outcome.changedSinceRead, ["Changed"], "named as changed while Replace was running")
        XCTAssertEqual(outcome.leftAlone, [], "not named as a document this Mac may not change")
        XCTAssertEqual(outcome.notice,
                       "Left as it was — “Changed” changed while Replace was running. Search again.")
    }

    // MARK: - The door's compare-and-swap comes first; Replace All skips and names (#154 R4)

    /// A single Replace whose note a verb moves between Replace's read and
    /// the door's write answers `staleSearchMatch` only: the door's
    /// expectation is tested before its move arm, so no "being moved" notice
    /// is said on top of the refusal.
    func test_aReplaceWhoseNoteMovesBeforeTheWriteIsStale_andSaysNothingElse() async throws {
        let (store, projectStore) = try await openBook()
        let heard = listen()
        let item = try await note("The fog came in.", in: projectStore)
        let results = await search("fog", projectStore)
        projectStore.currentSearch = results
        let match = try XCTUnwrap(researchMatches(results).first)
        let url = file(try XCTUnwrap(item.path))
        let away = projectURL.appendingPathComponent("moved-away.md") // local-path: a test's stand-in for the mover's destination
        store.researchNoteDoor.willReadForTesting = { [weak store, weak projectStore] itemId in
            guard itemId == item.id else { return }
            store?.researchNoteDoor.willReadForTesting = nil
            // A move's span, mid-move: the file has left its old path and
            // the manifest does not name the new one yet.
            projectStore?.researchItemsInFlightCounts[item.id] = 1
            try? FileManager.default.moveItem(at: url, to: away)
        }
        defer { projectStore.researchItemsInFlightCounts[item.id] = nil }

        do {
            try await projectStore.replaceMatch(match, with: "mist")
            XCTFail("a note moved since Replace read it must be refused")
        } catch ProjectStoreError.staleSearchMatch {}

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "nothing is written afresh at the old path")
        XCTAssertEqual(String(decoding: try Data(contentsOf: away), as: UTF8.self), "The fog came in.")
        XCTAssertEqual(heard.notices, [], "the refusal is the one thing said")
    }

    /// Replace All over three notes: the second trashed after the search,
    /// the third changed outside after Replace's read. Nothing throws; the
    /// first is replaced, and the other two are named as changed while
    /// Replace was running.
    func test_replaceAllSkipsATrashedNoteAndAChangedOne_andReplacesTheRest() async throws {
        let (store, projectStore) = try await openBook()
        let made = [try await note("The fog came in.", titled: "Alder", in: projectStore),
                    try await note("The fog stayed.", titled: "Birch", in: projectStore),
                    try await note("The fog lifted.", titled: "Cedar", in: projectStore)]
        let walked = made.sorted { ($0.path ?? "") < ($1.path ?? "") }
        let (first, trashed, changed) = (walked[0], walked[1], walked[2])
        let results = await search("fog", projectStore)
        XCTAssertEqual(researchMatches(results).count, 3)
        try await projectStore.deleteResearchItems(ids: [trashed.id])
        try landOutsideAfterReplacesRead("Outside.", on: changed, store)

        let outcome = try await projectStore.replaceAll(in: results, with: "mist")

        XCTAssertTrue(try text(of: first, projectStore).contains("mist"), "the first is replaced")
        XCTAssertEqual(try text(of: changed, projectStore), "Outside.", "the outside text stands")
        XCTAssertEqual(Set(outcome.changedSinceRead), [trashed.title, changed.title])
        XCTAssertEqual(outcome.leftAlone, [])
    }

    /// Replace All over a note that will not read: it is named for that —
    /// never as one this Mac may not change — and the others are still
    /// replaced. Nothing throws.
    func test_replaceAllNamesAnUnreadableNoteAsUnread_andReplacesTheRest() async throws {
        let (_, projectStore) = try await openBook()
        let unreadable = try await note("The fog came in.", titled: "Locked", in: projectStore)
        let other = try await note("The fog stayed.", titled: "Other", in: projectStore)
        let results = await search("fog", projectStore)
        XCTAssertEqual(researchMatches(results).count, 2)
        let lockedURL = file(try XCTUnwrap(unreadable.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedURL.path)
        lockedPaths.append(lockedURL)

        let outcome = try await projectStore.replaceAll(in: results, with: "mist")

        XCTAssertEqual(try text(of: other, projectStore), "The mist stayed.", "the rest is replaced")
        XCTAssertEqual(outcome.couldNotBeRead, ["Locked"])
        XCTAssertEqual(outcome.leftAlone, [], "not the permission sentence")
        XCTAssertEqual(outcome.changedSinceRead, [])
        XCTAssertEqual(outcome.notice, "Left as it was — “Locked” couldn’t be read.")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lockedURL.path)
        XCTAssertEqual(try text(of: unreadable, projectStore), "The fog came in.", "nothing was written to it")
    }

    /// A single Replace over a note that will not read says so, in its own words.
    func test_aReplaceOverAnUnreadableNoteSaysItCouldNotBeRead() async throws {
        let (_, projectStore) = try await openBook()
        let unreadable = try await note("The fog came in.", titled: "Locked", in: projectStore)
        let results = await search("fog", projectStore)
        projectStore.currentSearch = results
        let lockedURL = file(try XCTUnwrap(unreadable.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedURL.path)
        lockedPaths.append(lockedURL)

        do {
            try await projectStore.replaceMatch(try XCTUnwrap(researchMatches(results).first), with: "mist")
            XCTFail("an unreadable note must be refused")
        } catch ProjectStoreError.fileSystemError(let reason) {
            XCTAssertEqual(reason, "“Locked” couldn’t be read, so it was not changed.")
        }
    }

    /// The sentence for notes changed while Replace All ran: its own reason,
    /// one note or several, beside the left-alone sentence when both apply.
    func test_theChangedSinceReadSentenceSaysWhyForOneNoteOrSeveral() {
        XCTAssertNil(ProjectStore.changedSinceReadSentence([]))
        XCTAssertEqual(ProjectStore.changedSinceReadSentence(["Fog"]),
                       "Left as it was — “Fog” changed while Replace was running. Search again.")
        XCTAssertEqual(ProjectStore.changedSinceReadSentence(["Fog", "Rain"]),
                       "Left as they were — “Fog” and “Rain” changed while Replace was running. Search again.")
        XCTAssertEqual(ProjectStore.changedSinceReadSentence(["Fog", "Rain", "Snow"]),
                       "Left as they were — “Fog”, “Rain”, “Snow” changed while Replace was running. Search again.")
        XCTAssertNil(ProjectStore.ReplaceAllOutcome(leftAlone: []).notice)
        XCTAssertEqual(ProjectStore.ReplaceAllOutcome(leftAlone: ["Alpha"], changedSinceRead: ["Fog"]).notice,
                       ProjectStore.leftAloneSentence(["Alpha"])! + " "
                       + ProjectStore.changedSinceReadSentence(["Fog"])!)
    }

    // MARK: - Asset refs after a rename or a move (recon §6 row 6)

    func test_renamingANoteWithAssetsKeepsItsTextAsAVersion() async throws {
        let (_, projectStore) = try await openBook()
        let item = try await note("![](./harbor_assets/img.png)", titled: "Harbor", in: projectStore)
        let assets = file("research/harbor_assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try Data([0xFF]).write(to: assets.appendingPathComponent("img.png"))

        try await projectStore.updateResearchItem(id: item.id, title: "Quay")

        XCTAssertEqual(try current(item, projectStore).path, "research/quay.md")
        XCTAssertEqual(try text(of: item, projectStore), "![](./quay_assets/img.png)")
        XCTAssertEqual(try newestVersionText(of: item), "![](./harbor_assets/img.png)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file("research/harbor.md").path),
                       "the write lands where the note now is, not at its old path")
    }

    func test_movingANoteWhoseStemDedupsKeepsItsTextAsAVersion() async throws {
        let (_, projectStore) = try await openBook()
        let group = try await projectStore.addResearchItem(parentId: nil, title: "World", kind: nil)
        let groupPath = try XCTUnwrap(current(group, projectStore).path)
        let item = try await note("![](./sarah_assets/img.png)", titled: "Sarah", in: projectStore)
        let assets = file("research/sarah_assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try Data([0xFF]).write(to: assets.appendingPathComponent("img.png"))
        // An orphaned `sarah_assets` at the destination makes the stem dedup.
        try FileManager.default.createDirectory(
            at: file("\(groupPath)/sarah_assets"), withIntermediateDirectories: true)

        try await projectStore.moveResearchItems(ids: [item.id], to: .group(group.id))

        XCTAssertEqual(try current(item, projectStore).path, "\(groupPath)/sarah-2.md")
        XCTAssertEqual(try text(of: item, projectStore), "![](./sarah-2_assets/img.png)")
        XCTAssertEqual(try newestVersionText(of: item), "![](./sarah_assets/img.png)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file("research/sarah.md").path))
    }

    // MARK: - A direct write inside the writer's typing run (fix round 1)

    /// The editor saved a moment ago, so the store knows the bytes and the
    /// writer's run is open: Replace still keeps what it replaces (it has no
    /// undo), whatever the run says.
    func test_aReplaceInsideTheWritersTypingRunStillKeepsWhatItReplaces() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("Before.", in: projectStore)
        try await typed("The fog I typed.", into: item, store)
        let before = versions(of: item).count

        try await projectStore.replaceAll(in: await search("fog", projectStore), with: "mist")

        XCTAssertEqual(try text(of: item, projectStore), "The mist I typed.")
        XCTAssertEqual(versions(of: item).count, before + 1)
        XCTAssertTrue(try versionTexts(of: item).contains("The fog I typed."))
    }

    func test_aRenameSweepInsideTheWritersTypingRunStillKeepsWhatItReplaces() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("Before.", in: projectStore)
        try await typed("Typed: see [[Alpha]].", into: item, store)
        let before = versions(of: item).count

        await projectStore.propagateWikiLinkRename(excludeId: "doc-a", oldTitle: "Alpha", newTitle: "Omega")

        XCTAssertEqual(try text(of: item, projectStore), "Typed: see [[Omega]].")
        XCTAssertEqual(versions(of: item).count, before + 1)
        XCTAssertTrue(try versionTexts(of: item).contains("Typed: see [[Alpha]]."))
    }

    /// A direct write ends the writer's run: their next typed save keeps the
    /// direct write's text, so it can be got back too.
    func test_theWritersNextTypedSaveAfterADirectWriteKeepsAgain() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("Before.", in: projectStore)
        try await typed("The fog I typed.", into: item, store)
        try await projectStore.replaceAll(in: await search("fog", projectStore), with: "mist")
        // The open editor reloads what the Replace wrote (it has now seen it).
        store.researchNoteWasRead(itemId: item.id, bytes: Data(try text(of: item, projectStore).utf8))
        let before = versions(of: item).count

        try await typed("The mist I typed, and more.", into: item, store)

        XCTAssertEqual(versions(of: item).count, before + 1, "the run ended at the Replace")
        XCTAssertTrue(try versionTexts(of: item).contains("The mist I typed."))
    }

    // MARK: - Asset refs land even when the version cannot be kept (fix round 1)

    /// The move has happened, so refs left stale would point at a folder that
    /// is gone: the rewrite is saved anyway, and the writer is told the
    /// earlier version was not kept.
    func test_anAssetRefRewriteWhoseVersionCannotBeKeptStillLands_andSaysSo() async throws {
        let (_, projectStore) = try await openBook()
        let item = try await note("![](./harbor_assets/img.png)", titled: "Harbor", in: projectStore)
        let assets = file("research/harbor_assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try Data([0xFF]).write(to: assets.appendingPathComponent("img.png"))
        try lock(file(".maugham/research-versions"))
        let heard = listen()

        try await projectStore.updateResearchItem(id: item.id, title: "Quay")

        XCTAssertEqual(try text(of: item, projectStore), "![](./quay_assets/img.png)",
                       "the refs follow the folder that moved")
        XCTAssertTrue(versions(of: item).isEmpty)
        XCTAssertEqual(heard.notices.filter { $0 == "“Quay”’s previous version couldn’t be kept; its picture links were updated anyway." }.count, 1,
                       "the notice speaks of the refs, not of edits the writer never typed, once: \(heard.notices)")
    }

    // MARK: - A writer that reads the note waits for a save in flight (whole-branch C1)

    /// An edit is pending; a flush (a note switch, ⌘S, any MCP tool's
    /// `flushPendingSave`) takes it and is in its keep when a
    /// read-modify-write writer reaches the note. The writer must read the
    /// flushed text, not the bytes before it: its own save queues behind the
    /// flush, so text made from the older bytes would be written over the
    /// writer's edit.
    func test_aWriterThatReadsTheNoteWaitsForAFlushAlreadyInFlight() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("v1 ![](./harbor_assets/img.png)", titled: "Harbor", in: projectStore)
        queueEdit("v2, typed ![](./harbor_assets/img.png)", of: item, store)

        var writer: Task<Void, Never>?
        store.researchNoteDoor.keepWillRunForTesting = {
            guard writer == nil else { return }
            // Started, not awaited: the writer waits for this very save.
            writer = Task { @MainActor in
                await projectStore.rewriteMovedNoteAssetRefs(itemId: item.id, oldStem: "harbor", newStem: "quay")
            }
            // Let it run as far as it goes while this save is mid-keep.
            for _ in 0..<20 { await Task.yield() }
        }
        try await store.flushPendingSave()
        let started = try XCTUnwrap(writer)
        await started.value

        XCTAssertEqual(try text(of: item, projectStore), "v2, typed ![](./quay_assets/img.png)",
                       "the typed text and the writer's change both stand")
    }

    /// Two direct writers on one note: the second, reaching the note while
    /// the first's save is mid-keep, reads the first's text.
    func test_twoWritersOnOneNoteEachKeepTheOthersChange() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("![](./a_assets/1.png) ![](./b_assets/2.png)", titled: "Harbor", in: projectStore)

        var second: Task<Void, Never>?
        store.researchNoteDoor.keepWillRunForTesting = {
            guard second == nil else { return }
            second = Task { @MainActor in
                await projectStore.rewriteMovedNoteAssetRefs(itemId: item.id, oldStem: "b", newStem: "d")
            }
            for _ in 0..<20 { await Task.yield() }
        }
        await projectStore.rewriteMovedNoteAssetRefs(itemId: item.id, oldStem: "a", newStem: "c")
        let started = try XCTUnwrap(second)
        await started.value

        XCTAssertEqual(try text(of: item, projectStore), "![](./c_assets/1.png) ![](./d_assets/2.png)")
    }

    // MARK: - Every read-modify-write passes the door what it read (#154 R5)

    /// Lands each of `outside`, in turn, on `item`'s file as the door is about
    /// to read it: after the caller's own read, before anything is written.
    private func landOutside(_ outside: [String], on item: ResearchItem,
                             _ store: DocumentStore, _ projectStore: ProjectStore) {
        var left = outside
        store.researchNoteDoor.willReadForTesting = { [weak projectStore] itemId in
            guard itemId == item.id, !left.isEmpty, let projectStore else { return }
            let text = left.removeFirst()
            guard let path = projectStore.findResearchItem(id: item.id, in: projectStore.manifest.research)?.path
            else { return }
            try? Data(text.utf8).write(to: self.file(path))
        }
    }

    /// Every text the door wrote for `item`, in order.
    private func countWrites(of item: ResearchItem, _ store: DocumentStore) -> () -> [String] {
        var writes: [String] = []
        store.researchNoteDoor.wroteForTesting = { id, text in if id == item.id { writes.append(text) } }
        return { writes }
    }

    func test_aRenameSweepOverAChangeLandingAfterItsReadRenamesTheChange() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("See [[Alpha]].", in: projectStore)
        landOutside(["See [[Alpha]]. From outside."], on: item, store, projectStore)

        await projectStore.propagateWikiLinkRename(excludeId: "doc-a", oldTitle: "Alpha", newTitle: "Omega")

        XCTAssertEqual(try text(of: item, projectStore), "See [[Omega]]. From outside.",
                       "the sweep re-read the change and renamed it; it was not versioned away")
    }

    func test_aRenameSweepWhoseNoteChangesTwiceSkipsIt_andTheChangeStands() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("See [[Alpha]].", in: projectStore)
        let other = try await note("Also [[Alpha]].", titled: "Other", in: projectStore)
        landOutside(["See [[Alpha]]. Once.", "See [[Alpha]]. Twice."], on: item, store, projectStore)

        await projectStore.propagateWikiLinkRename(excludeId: "doc-a", oldTitle: "Alpha", newTitle: "Omega")

        XCTAssertEqual(try text(of: item, projectStore), "See [[Alpha]]. Twice.", "skipped, the change untouched")
        XCTAssertEqual(try text(of: other, projectStore), "Also [[Omega]].", "the sweep goes on")
    }

    func test_aRenameSweepWithNoChangeWritesOnce() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("See [[Alpha]].", in: projectStore)
        let writes = countWrites(of: item, store)

        await projectStore.propagateWikiLinkRename(excludeId: "doc-a", oldTitle: "Alpha", newTitle: "Omega")

        XCTAssertEqual(writes(), ["See [[Omega]]."])
    }

    func test_anAssetRefRewriteOverAChangeLandingAfterItsReadRewritesTheChange() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("![](./harbor_assets/img.png)", titled: "Harbor", in: projectStore)
        landOutside(["![](./harbor_assets/img.png) From outside."], on: item, store, projectStore)

        let left = await projectStore.rewriteMovedNoteAssetRefs(itemId: item.id, oldStem: "harbor", newStem: "quay")

        XCTAssertNil(left)
        XCTAssertEqual(try text(of: item, projectStore), "![](./quay_assets/img.png) From outside.")
    }

    func test_anAssetRefRewriteWhoseNoteChangesTwiceIsLeftAndNamed_andTheChangeStands() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("![](./harbor_assets/img.png)", titled: "Harbor", in: projectStore)
        landOutside(["![](./harbor_assets/img.png) Once.", "![](./harbor_assets/img.png) Twice."],
                    on: item, store, projectStore)

        let left = await projectStore.rewriteMovedNoteAssetRefs(itemId: item.id, oldStem: "harbor", newStem: "quay")

        XCTAssertEqual(left, "Harbor", "named in assetRefsLeftIn")
        XCTAssertEqual(try text(of: item, projectStore), "![](./harbor_assets/img.png) Twice.")
    }

    func test_anAssetRefRewriteWithNoChangeWritesOnce() async throws {
        let (store, projectStore) = try await openBook()
        let item = try await note("![](./harbor_assets/img.png)", titled: "Harbor", in: projectStore)
        let writes = countWrites(of: item, store)

        let left = await projectStore.rewriteMovedNoteAssetRefs(itemId: item.id, oldStem: "harbor", newStem: "quay")

        XCTAssertNil(left)
        XCTAssertEqual(writes(), ["![](./quay_assets/img.png)"])
    }

    /// A card's file as `PaletteCardRenderer` writes it, with `body`.
    private func cardText(_ card: ResearchItem, title: String, body: String,
                          swatches: [String] = []) throws -> String {
        PaletteCardRenderer.render(
            PaletteCard(researchItemId: card.id, title: title, kind: .other, swatches: swatches,
                        notes: [], imagePaths: [], body: body),
            cardDirectory: ((try XCTUnwrap(card.path)) as NSString).deletingLastPathComponent)
    }

    private func pngFile() throws -> URL {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let url = projectURL.appendingPathComponent("drop.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        return url
    }

    func test_thePaletteFunnelOverAChangeLandingAfterItsReadKeepsTheChange() async throws {
        let (store, projectStore) = try await openBook()
        let card = try await projectStore.addPaletteCard(title: "Fog", kind: .other)
        try Data(try cardText(card, title: "Fog", body: "Mine.").utf8).write(to: file(try XCTUnwrap(card.path)))
        landOutside([try cardText(card, title: "Fog", body: "From outside.", swatches: ["#112233"])],
                    on: card, store, projectStore)

        let written = try await projectStore.addImage(toPaletteCard: card.id, fileURL: try pngFile())

        let onDisk = try XCTUnwrap(projectStore.loadPaletteCards().first { $0.researchItemId == card.id })
        XCTAssertEqual(onDisk.body, "From outside.", "re-derived from the change, not versioned away")
        XCTAssertEqual(onDisk.swatches, ["#112233"])
        XCTAssertEqual(onDisk.imagePaths.count, 1, "and the picture is added to it")
        XCTAssertEqual(written, onDisk, "the card returned is the card written")
    }

    func test_thePaletteFunnelWhoseCardChangesTwiceThrows_andTheChangeStands() async throws {
        let (store, projectStore) = try await openBook()
        let card = try await projectStore.addPaletteCard(title: "Fog", kind: .other)
        let twice = try cardText(card, title: "Fog", body: "Twice.")
        landOutside([try cardText(card, title: "Fog", body: "Once."), twice], on: card, store, projectStore)

        do {
            _ = try await projectStore.addImage(toPaletteCard: card.id, fileURL: try pngFile())
            XCTFail("a card that changed twice must not be written")
        } catch ProjectStoreError.researchTextNotSaved(let title) {
            XCTAssertEqual(title, "Fog")
        }
        XCTAssertEqual(try text(of: card, projectStore), twice)
    }

    func test_aPaletteRenameOverAChangeLandingAfterItsReadKeepsTheChange() async throws {
        let (store, projectStore) = try await openBook()
        let card = try await projectStore.addPaletteCard(title: "Fog", kind: .other)
        try Data(try cardText(card, title: "Fog", body: "Mine.").utf8).write(to: file(try XCTUnwrap(card.path)))
        landOutside([try cardText(card, title: "Fog", body: "From outside.")], on: card, store, projectStore)

        try await projectStore.renamePaletteCard(card.id, to: "Mist")

        let onDisk = try XCTUnwrap(projectStore.loadPaletteCards().first { $0.researchItemId == card.id })
        XCTAssertEqual(onDisk.title, "Mist")
        XCTAssertEqual(onDisk.body, "From outside.", "re-derived from the change, not versioned away")
    }

    func test_thePaletteFunnelWithNoChangeWritesOnce() async throws {
        let (store, projectStore) = try await openBook()
        let card = try await projectStore.addPaletteCard(title: "Fog", kind: .other)
        try Data(try cardText(card, title: "Fog", body: "Mine.").utf8).write(to: file(try XCTUnwrap(card.path)))
        let writes = countWrites(of: card, store)

        let written = try await projectStore.addImage(toPaletteCard: card.id, fileURL: try pngFile())

        XCTAssertEqual(writes().count, 1)
        XCTAssertEqual(written.body, "Mine.")
        XCTAssertEqual(written.imagePaths.count, 1)
    }

    // MARK: - No writer's fallback writes outside a research root (whole-branch C2)

    /// A `.document` Research item planted at `path` (as a synced manifest
    /// can list one), its file holding `text`.
    private func stray(_ path: String, _ text: String, id: String,
                       in projectStore: ProjectStore) throws -> ResearchItem {
        let url = file(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        let item = ResearchItem(id: id, title: "Stray \(id)", type: .asset, kind: .document, path: path)
        projectStore.manifest.research.append(item)
        return item
    }

    private static let outsidePaths = ["manuscript/stray.md", ".maugham/stray.md", "research-old/stray.md"]

    func test_theRenameSweepWritesNothingOutsideAResearchRoot() async throws {
        let (_, projectStore) = try await openBook()
        let strays = try Self.outsidePaths.enumerated().map {
            try stray($1, "See [[Alpha]].", id: "res-sweep00\($0)", in: projectStore)
        }
        await projectStore.propagateWikiLinkRename(excludeId: "doc-a", oldTitle: "Alpha", newTitle: "Omega")
        for item in strays {
            XCTAssertEqual(try text(of: item, projectStore), "See [[Alpha]].", item.path ?? "")
            XCTAssertTrue(versions(of: item).isEmpty)
        }
    }

    func test_anAssetRefRewriteWritesNothingOutsideAResearchRoot() async throws {
        let (_, projectStore) = try await openBook()
        for (n, path) in Self.outsidePaths.enumerated() {
            let item = try stray(path, "![](./a_assets/1.png)", id: "res-asset00\(n)", in: projectStore)
            await projectStore.rewriteMovedNoteAssetRefs(itemId: item.id, oldStem: "a", newStem: "b")
            XCTAssertEqual(try text(of: item, projectStore), "![](./a_assets/1.png)", path)
            XCTAssertTrue(versions(of: item).isEmpty)
        }
    }

    /// Replace All leaves a file outside a research root as it was and names
    /// it (its existing "left alone" story); Replace (one match) throws.
    /// A Research file with no manifest item keeps its raw write only inside
    /// a research root.
    func test_replaceWritesNothingOutsideAResearchRoot() async throws {
        let (_, projectStore) = try await openBook()
        let strays = try Self.outsidePaths.enumerated().map {
            try stray($1, "The fog.", id: "res-repla00\($0)", in: projectStore)
        }
        let loose = try stray("research/loose.md", "The fog.", id: "res-loose000", in: projectStore)
        let unlisted = try stray("manuscript/unlisted.md", "The fog.", id: "res-unlist00", in: projectStore)
        let results = await search("fog", projectStore)
        XCTAssertEqual(Set(results.matches.map(\.documentPath)),
                       Set(Self.outsidePaths + ["research/loose.md", "manuscript/unlisted.md"]),
                       "premise: Search finds every planted file")
        // Gone from the manifest since the search: no item names these paths.
        projectStore.manifest.research.removeAll { $0.id == loose.id || $0.id == unlisted.id }

        projectStore.currentSearch = results
        for path in Self.outsidePaths {
            let match = try XCTUnwrap(results.matches.first { $0.documentPath == path })
            do {
                try await projectStore.replaceMatch(match, with: "mist")
                XCTFail("\(path): a replace outside a research root must refuse")
            } catch {}
        }
        let outcome = try await projectStore.replaceAll(in: results, with: "mist")

        for item in strays {
            XCTAssertEqual(try String(contentsOf: file(try XCTUnwrap(item.path)), encoding: .utf8), "The fog.")
            XCTAssertTrue(outcome.leftAlone.contains(item.title), "\(outcome.leftAlone)")
        }
        XCTAssertEqual(try String(contentsOf: file("manuscript/unlisted.md"), encoding: .utf8), "The fog.")
        XCTAssertEqual(try String(contentsOf: file("research/loose.md"), encoding: .utf8), "The mist.",
                       "an unlisted file inside research/ keeps its raw write")
    }

    // MARK: - No raw write behind a door that was there (#141 N6)

    /// `card` as it loads, its body now "Walk-up.".
    private func walkUp(_ card: ResearchItem, _ projectStore: ProjectStore) throws -> PaletteCard {
        let loaded = try XCTUnwrap(projectStore.loadPaletteCards().first { $0.researchItemId == card.id })
        return PaletteCard(researchItemId: loaded.researchItemId, title: loaded.title, kind: loaded.kind,
                           swatches: loaded.swatches, notes: loaded.notes,
                           imagePaths: loaded.imagePaths, body: "Walk-up.")
    }

    /// **A store that had a `DocumentStore` and lost it (the window's
    /// teardown) refuses the raw fallback**: the raw write keeps no version,
    /// so taking it there would silently replace the door's write. The link
    /// sweep (it cannot throw) writes nothing; Replace throws; the asset-ref
    /// rewrite writes nothing. Each note's bytes are as they were.
    func test_aStoreThatLostItsDocumentStoreRefusesTheRawNoteWrite() async throws {
        let (_, projectStore) = try await openBook()
        let swept = try await note("See [[Alpha]].", titled: "Swept", in: projectStore)
        let replaced = try await note("The fog came in.", titled: "Replaced", in: projectStore)
        let moved = try await note("![](./a_assets/1.png)", titled: "Moved", in: projectStore)
        let card = try await projectStore.addPaletteCard(title: "Fog", kind: .other)
        let cardBefore = try text(of: card, projectStore)
        let results = await search("fog", projectStore)
        XCTAssertEqual(researchMatches(results).filter { $0.documentPath == replaced.path }.count, 1,
                       "premise: the note's match is found")
        let before = try [swept, replaced, moved].map { try text(of: $0, projectStore) }

        projectStore.documentStore = nil   // what the window's teardown leaves behind
        XCTAssertEqual(projectStore.rawNoteWriteWithNoDoor(), .refused)

        await projectStore.propagateWikiLinkRename(excludeId: "doc-a", oldTitle: "Alpha", newTitle: "Omega")
        // Refused, not written raw; named, and the walk goes on (final review T2).
        let replacedAll = try await projectStore.replaceAll(in: results, with: "mist")
        XCTAssertTrue(replacedAll.couldNotBeSaved.contains("Replaced"),
                      "Replace with the door gone refuses, never writes raw: \(replacedAll.couldNotBeSaved)")
        await projectStore.rewriteMovedNoteAssetRefs(itemId: moved.id, oldStem: "a", newStem: "b")
        let edited = try walkUp(card, projectStore)
        do {
            try await projectStore.updatePaletteCard(edited)
            XCTFail("the palette funnel with the door gone must refuse, not write raw")
        } catch let error as ProjectStoreError {
            XCTAssertEqual(error, .fileSystemError("The project is closing; the note was not written."))
        }
        XCTAssertEqual(try text(of: card, projectStore), cardBefore, "the card's bytes are unchanged")

        let after = try [swept, replaced, moved].map { try text(of: $0, projectStore) }
        XCTAssertEqual(after, before, "no note's bytes changed")
        XCTAssertEqual(before, ["See [[Alpha]].", "The fog came in.", "![](./a_assets/1.png)"])
        for item in [swept, replaced, moved] { XCTAssertTrue(versions(of: item).isEmpty) }
    }

    /// **Review Focus 5: a `ProjectStore` never given a `DocumentStore` (a
    /// load-only context) still writes raw**, keeping nothing, as it always
    /// has.
    func test_aStoreNeverGivenADocumentStoreStillWritesRaw() async throws {
        try writeBook()
        let projectStore = try await ProjectStore.load(from: projectURL)
        XCTAssertFalse(projectStore.hadADocumentStore)
        XCTAssertEqual(projectStore.rawNoteWriteWithNoDoor(), .allowed)
        let swept = try await note("See [[Alpha]].", titled: "Swept", in: projectStore)
        let replaced = try await note("The fog came in.", titled: "Replaced", in: projectStore)
        let moved = try await note("![](./a_assets/1.png)", titled: "Moved", in: projectStore)

        await projectStore.propagateWikiLinkRename(excludeId: "doc-a", oldTitle: "Alpha", newTitle: "Omega")
        try await projectStore.replaceAll(in: await search("fog", projectStore), with: "mist")
        await projectStore.rewriteMovedNoteAssetRefs(itemId: moved.id, oldStem: "a", newStem: "b")
        XCTAssertEqual(try text(of: swept, projectStore), "See [[Omega]].")
        XCTAssertEqual(try text(of: replaced, projectStore), "The mist came in.")
        XCTAssertEqual(try text(of: moved, projectStore), "![](./b_assets/1.png)")
        for item in [swept, replaced, moved] { XCTAssertTrue(versions(of: item).isEmpty, "the raw write keeps nothing") }
    }
}
