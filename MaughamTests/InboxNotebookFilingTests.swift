import XCTest
import MaughamCore
@testable import Maugham

/// **Filing a set of pages as a notebook** (handwritten pages plan 1, Task 6):
/// `InboxStore.fileAsNotebook`. RULING-7's order — the refusal, the group,
/// every copy, ONE throwing flip of every page, then the originals retired —
/// and RULING-8's convergence: a retry after a failure at any stage makes one
/// group holding each page once, `Page 1` … `Page N` in order.
@MainActor
final class InboxNotebookFilingTests: XCTestCase {

    private var keepAlive: [DocumentStore] = []

    override func tearDown() async throws {
        for ds in keepAlive { await ds.close() }
        keepAlive = []
        try await super.tearDown()
    }

    private func openProject(collection: Bool = false)
        async throws -> (URL, ProjectStore, InboxStore) {
        let parent = TestTemp.root.appendingPathComponent("notebook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let url = collection
            ? try await ProjectFactory.createCollectionProject(named: "Stories", in: parent)
            : try await ProjectFactory.createNovelProject(named: "Notebook", in: parent)
        let store = try await ProjectStore.load(from: url)
        let ds = try await DocumentStore.open(url: url)
        store.documentStore = ds
        keepAlive.append(ds)
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent(".maugham/inbox/images"), withIntermediateDirectories: true)
        return (url, store, InboxStore(projectURL: url, deviceId: "mac"))
    }

    /// 20 December 2026, noon UTC.
    private static let sitting = Date(timeIntervalSince1970: 1_797_768_000)

    /// A set of `n` pages, every photograph landed, each with its own bytes.
    private func seedSet(_ url: URL, _ inbox: InboxStore, pages n: Int = 3, batch: String = "B1")
        async throws -> InboxPageSet.PageSet {
        let seed = JSONLAppendStore<InboxEntry>(
            fileURL: url.appendingPathComponent(".maugham/inbox/inbox.seed-\(batch).jsonl"))
        for i in (0..<n).reversed() {
            let name = "\(batch)-01J\(i)ABCDEFGHJKMNPQRSTV.jpg"
            try Data("the bytes of \(batch) page \(i + 1)".utf8).write(
                to: url.appendingPathComponent(".maugham/inbox/images/\(name)"))
            try await seed.append(InboxEntry(
                id: "\(batch)-p\(i)", createdAt: Self.sitting.addingTimeInterval(Double(i) * 0.001),
                deviceId: "phone", kind: .image, sourceFilename: name,
                batchId: batch, pageIndex: i, pageCount: n))
        }
        await inbox.refresh()
        return try XCTUnwrap(pageSet(inbox, batch))
    }

    private func pageSet(_ inbox: InboxStore, _ batch: String = "B1") -> InboxPageSet.PageSet? {
        for row in inbox.rows { if case .pages(let p) = row, p.id == batch { return p.pageSet } }
        return nil
    }

    private func asset(_ url: URL, _ entry: InboxEntry) -> URL {
        url.appendingPathComponent(".maugham/inbox/images/\(entry.sourceFilename!)")
    }

    private func groups(_ store: ProjectStore) -> [ResearchItem] {
        TreeWalk.collect(in: store.manifest.research) { $0.type == .group && $0.title.hasPrefix("Notebook") }
    }

    private func bytes(_ url: URL, _ item: ResearchItem) throws -> String {
        try String(contentsOf: url.appendingPathComponent(item.path!), encoding: .utf8)
    }

    /// A directory squats on this Mac's manifest: every append fails, reads survive.
    private func sabotageAppends(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: InboxManifest.inboxManifestURL(forDeviceSlug: DeviceSlug.make(from: "mac"), in: url),
            withIntermediateDirectories: true)
    }

    private func healAppends(_ url: URL) throws {
        try FileManager.default.removeItem(
            at: InboxManifest.inboxManifestURL(forDeviceSlug: DeviceSlug.make(from: "mac"), in: url))
    }

    /// The pages' files in the group's folder on disk.
    private func filesIn(_ url: URL, _ group: ResearchItem) throws -> [String] {
        try FileManager.default.contentsOfDirectory(
            atPath: url.appendingPathComponent(group.path!).path).sorted()
    }

    /// The whole path: one notebook group at the top of shared research,
    /// titled by the sitting's date, holding Page 1…N in order with the
    /// pages' own bytes as `page-N.jpg`; the set has left the inbox and the
    /// originals are in the Trash.
    func test_aSetIsFiledAsOneNotebookOfPagesInOrder() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)

        let notebook = try await inbox.fileAsNotebook(set, projectStore: store)

        XCTAssertTrue(notebook.isNotebook)
        XCTAssertEqual(notebook.title, InboxStore.filingTitle(for: Self.sitting, role: .notebook))
        let group = try XCTUnwrap(TreeWalk.find(id: notebook.id, in: store.manifest.research))
        XCTAssertTrue(store.manifest.research.contains { $0.id == group.id }, "at the top of shared research")
        let pages = try XCTUnwrap(group.children)
        XCTAssertEqual(pages.map(\.title), ["Page 1", "Page 2", "Page 3"])
        XCTAssertEqual(pages.map { ($0.path! as NSString).lastPathComponent },
                       ["page-1.jpg", "page-2.jpg", "page-3.jpg"])
        XCTAssertEqual(try pages.map { try bytes(url, $0) },
                       (1...3).map { "the bytes of B1 page \($0)" })
        XCTAssertTrue(pages.allSatisfy { $0.kind == .image })
        XCTAssertNil(pageSet(inbox), "the set left the inbox")
        XCTAssertTrue(inbox.entries.isEmpty)
        for page in set.pages {
            XCTAssertFalse(FileManager.default.fileExists(atPath: asset(url, page).path),
                           "the original was retired")
        }
        XCTAssertEqual(store.trashEntries.count, 3, "each original went to the Trash, never off the disk")
    }

    /// **Transcribe… on a single photo row** (plan 2, D12): the photograph
    /// filed as a notebook of one page, through the set's own verb; a capture
    /// that is not a photograph is refused and stays.
    func test_onePhotographIsFiledAsANotebookOfOnePage() async throws {
        let (url, store, inbox) = try await openProject()
        let seed = JSONLAppendStore<InboxEntry>(
            fileURL: url.appendingPathComponent(".maugham/inbox/inbox.seed-single.jsonl"))
        let name = "01JSINGLEABCDEFGHJKMNPQRST.jpg"
        try Data("one page".utf8).write(to: url.appendingPathComponent(".maugham/inbox/images/\(name)"))
        try await seed.append(InboxEntry(id: "photo", createdAt: Self.sitting, deviceId: "phone",
                                         kind: .image, sourceFilename: name))
        try await seed.append(InboxEntry(id: "words", createdAt: Self.sitting, deviceId: "phone",
                                         kind: .text, inlineText: "a line"))
        await inbox.refresh()
        let photo = try XCTUnwrap(inbox.entries.first { $0.id == "photo" })
        let words = try XCTUnwrap(inbox.entries.first { $0.id == "words" })

        do {
            _ = try await inbox.fileAsNotebook(photo: words, projectStore: store)
            XCTFail("a text capture is not a page")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                           "Only a photograph can be transcribed as a notebook page.")
        }
        XCTAssertTrue(groups(store).isEmpty, "nothing was made")

        let notebook = try await inbox.fileAsNotebook(photo: photo, projectStore: store)

        XCTAssertTrue(notebook.isNotebook)
        let group = try XCTUnwrap(TreeWalk.find(id: notebook.id, in: store.manifest.research))
        XCTAssertEqual(group.children?.map(\.title), ["Page 1"])
        XCTAssertEqual(try bytes(url, try XCTUnwrap(group.children?.first)), "one page")
        XCTAssertEqual(inbox.entries.map(\.id), ["words"], "the photograph left the inbox")
    }

    /// The date title, in the writer's locale's long date.
    func test_theTitleIsTheSittingsLongDate() {
        let gb = Locale(identifier: "en_GB"), utc = TimeZone(identifier: "UTC")!
        XCTAssertEqual(InboxStore.filingTitle(for: Self.sitting, role: .notebook, locale: gb, timeZone: utc),
                       "Notebook, 20 December 2026")
        XCTAssertEqual(InboxStore.filingTitle(for: Self.sitting, role: nil, locale: gb, timeZone: utc),
                       "Photographs, 20 December 2026")
    }

    /// Keep as Photographs: the same copying half into a plain group.
    func test_keepAsPhotographsFilesAPlainGroup() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)

        let group = try await inbox.fileAsNotebook(set, projectStore: store, role: nil)

        XCTAssertNil(group.role)
        XCTAssertFalse(group.isNotebook)
        XCTAssertEqual(group.title, InboxStore.filingTitle(for: Self.sitting, role: nil))
        XCTAssertEqual(TreeWalk.find(id: group.id, in: store.manifest.research)?.children?.map(\.title),
                       ["Page 1", "Page 2", "Page 3"])
        XCTAssertTrue(inbox.entries.isEmpty)
    }

    /// A second sitting the same day is its own notebook, its title and
    /// folder de-duplicated, never a second set of pages in the first.
    func test_aSecondSetTheSameDayIsItsOwnNotebook() async throws {
        let (url, store, inbox) = try await openProject()
        let first = try await inbox.fileAsNotebook(try await seedSet(url, inbox, batch: "B1"), projectStore: store)
        let second = try await inbox.fileAsNotebook(try await seedSet(url, inbox, batch: "B2"), projectStore: store)

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(second.title, first.title + " (2)")
        XCTAssertNotEqual(first.path, second.path)
        let held = try XCTUnwrap(TreeWalk.find(id: second.id, in: store.manifest.research)?.children)
        XCTAssertEqual(try held.map { try bytes(url, $0) }, (1...3).map { "the bytes of B2 page \($0)" })
    }

    /// RULING-7: the flip fails. Every page is still in the inbox and every
    /// original is in place; the retry re-copies nothing, flips, retires.
    /// Disable experiments: retire the originals before the flip and the
    /// originals are gone after the failure; drop the byte check and the
    /// retry copies every page a second time.
    func test_aFailedFlipLeavesEverythingAndTheRetryConverges() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)

        try sabotageAppends(url)
        do {
            _ = try await inbox.fileAsNotebook(set, projectStore: store)
            XCTFail("a failed flip throws")
        } catch {}
        await inbox.refresh()
        XCTAssertEqual(Set(inbox.entries.map(\.id)), Set(set.pages.map(\.id)), "no page was reported filed")
        for page in set.pages {
            XCTAssertTrue(FileManager.default.fileExists(atPath: asset(url, page).path),
                          "no original is retired before its flip")
        }
        XCTAssertEqual(groups(store).count, 1, "premise: the group and its pages landed before the flip")

        try healAppends(url)
        let retrySet = try XCTUnwrap(pageSet(inbox))
        let notebook = try await inbox.fileAsNotebook(retrySet, projectStore: store)

        XCTAssertEqual(groups(store).map(\.id), [notebook.id], "one group")
        let group = try XCTUnwrap(TreeWalk.find(id: notebook.id, in: store.manifest.research))
        XCTAssertEqual(group.children?.map(\.title), ["Page 1", "Page 2", "Page 3"], "no page copied twice")
        XCTAssertEqual(try filesIn(url, group), ["page-1.jpg", "page-2.jpg", "page-3.jpg"], "no duplicate files")
        XCTAssertTrue(inbox.entries.isEmpty)
    }

    /// A copy fails partway (page 2's photograph cannot be read): page 1 is
    /// in the group, nothing is flipped; the retry reuses the group, copies
    /// pages 2 and 3 after page 1, and the order holds.
    func test_aCopyFailingPartwayIsFinishedByTheRetryInOrder() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        let second = asset(url, set.pages[1])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: second.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: second.path) }

        do {
            _ = try await inbox.fileAsNotebook(set, projectStore: store)
            XCTFail("an unreadable page fails the filing")
        } catch {}
        XCTAssertEqual(inbox.entries.count, 3, "nothing flipped")
        XCTAssertEqual(groups(store).first?.children?.map(\.title), ["Page 1"], "premise: page 1 landed")

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: second.path)
        let notebook = try await inbox.fileAsNotebook(try XCTUnwrap(pageSet(inbox)), projectStore: store)

        XCTAssertEqual(groups(store).map(\.id), [notebook.id])
        let group = try XCTUnwrap(TreeWalk.find(id: notebook.id, in: store.manifest.research))
        XCTAssertEqual(group.children?.map(\.title), ["Page 1", "Page 2", "Page 3"])
        XCTAssertEqual(try group.children!.map { try bytes(url, $0) }, (1...3).map { "the bytes of B1 page \($0)" })
        XCTAssertEqual(try filesIn(url, group), ["page-1.jpg", "page-2.jpg", "page-3.jpg"])
    }

    /// The group was made and no page landed (page 1 unreadable): the retry
    /// reuses that empty notebook rather than making a second.
    func test_anEmptyNotebookLeftByAFailureIsReused() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        let first = asset(url, set.pages[0])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: first.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: first.path) }

        do { _ = try await inbox.fileAsNotebook(set, projectStore: store); XCTFail("throws") } catch {}
        XCTAssertEqual(groups(store).count, 1)
        XCTAssertEqual(groups(store).first?.children ?? [], [], "premise: an empty notebook was left")

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: first.path)
        let notebook = try await inbox.fileAsNotebook(try XCTUnwrap(pageSet(inbox)), projectStore: store)
        XCTAssertEqual(groups(store).map(\.id), [notebook.id], "one group")
        XCTAssertEqual(notebook.title, InboxStore.filingTitle(for: Self.sitting, role: .notebook),
                       "the reused group keeps its title, no (2)")
    }

    /// RULING-8 reuse, really exercised: the copies land and the flip fails,
    /// then the retry adopts THAT group — the same group, the same page items
    /// (nothing copied again), the same N files — and flips.
    func test_aRetryAfterTheCopiesReusesTheGroupAndCopiesNothing() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        try sabotageAppends(url)
        do { _ = try await inbox.fileAsNotebook(set, projectStore: store); XCTFail("throws") } catch {}
        let first = try XCTUnwrap(groups(store).first)
        let pageIds = try XCTUnwrap(first.children).map(\.id)
        XCTAssertEqual(pageIds.count, 3, "premise: every copy landed before the flip")

        try healAppends(url)
        let notebook = try await inbox.fileAsNotebook(try XCTUnwrap(pageSet(inbox)), projectStore: store)

        XCTAssertEqual(notebook.id, first.id, "the earlier attempt's group was adopted")
        XCTAssertEqual(notebook.children?.map(\.id), pageIds, "no page was copied again")
        XCTAssertEqual(try filesIn(url, notebook), ["page-1.jpg", "page-2.jpg", "page-3.jpg"])
        XCTAssertEqual(groups(store).count, 1)
        XCTAssertTrue(inbox.entries.isEmpty)
    }

    /// A set already filed is stale: filing it again names the first page
    /// that is no longer in the inbox and makes nothing.
    func test_filingASetAlreadyFiledThrowsEntryNotFoundAndMakesNothing() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        _ = try await inbox.fileAsNotebook(set, projectStore: store)
        let before = store.manifest.research

        do { _ = try await inbox.fileAsNotebook(set, projectStore: store); XCTFail("throws") }
        catch InboxStore.InboxError.entryNotFound {}
        XCTAssertEqual(store.manifest.research, before, "nothing was made")
    }

    /// F2: a second filing of one set starts while the first is between its
    /// group and its copies (a double click; File as Notebook then Keep as
    /// Photographs). It is refused quietly: one notebook, each page once, no
    /// duplicate files, nothing left marked in flight. Disable experiment:
    /// drop the in-flight guard and the group holds every page twice.
    func test_twoFilingsOfOneSetAtOnceMakeOneNotebook() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        var second: Result<ResearchItem, Error>?
        inbox.filingWillCopyForTesting = {
            inbox.filingWillCopyForTesting = nil
            do { second = .success(try await inbox.fileAsNotebook(set, projectStore: store)) }
            catch { second = .failure(error) }
        }

        let notebook = try await inbox.fileAsNotebook(set, projectStore: store)

        guard case .failure(InboxStore.InboxError.alreadyFiling)? = second else {
            return XCTFail("the second filing is refused as already filing: \(String(describing: second))")
        }
        let all = TreeWalk.collect(in: store.manifest.research) { $0.type == .group }
        XCTAssertEqual(all.map(\.id), [notebook.id], "one group")
        let group = try XCTUnwrap(all.first)
        XCTAssertEqual(group.children?.map(\.title), ["Page 1", "Page 2", "Page 3"])
        XCTAssertEqual(try filesIn(url, group), ["page-1.jpg", "page-2.jpg", "page-3.jpg"])
        XCTAssertTrue(inbox.entries.isEmpty)
        XCTAssertTrue(inbox.filingBatchIds.isEmpty, "the flag is cleared")
    }

    /// While an act on a set is in flight its batch id is up, and every
    /// other act on that set is refused with `alreadyFiling` (which the pane
    /// does not alert on); the flag clears when the act fails as when it
    /// succeeds.
    func test_anActInFlightRefusesTheOthersAndItsFlagClearsOnFailure() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        struct Planted: Error {}

        do {
            try await inbox.whileFiling(set.batchId) {
                XCTAssertEqual(inbox.filingBatchIds, ["B1"], "up while in flight")
                do { _ = try await inbox.fileAsNotebook(set, projectStore: store, role: nil); XCTFail("refused") }
                catch InboxStore.InboxError.alreadyFiling {}
                do { try await inbox.separatePages(set); XCTFail("refused") }
                catch InboxStore.InboxError.alreadyFiling {}
                throw Planted()
            }
            XCTFail("the act's own failure is thrown")
        } catch is Planted {}

        XCTAssertTrue(inbox.filingBatchIds.isEmpty, "cleared on the failure path")
        XCTAssertEqual(inbox.entries.count, 3, "nothing was filed or separated")
        XCTAssertTrue(TreeWalk.collect(in: store.manifest.research) { $0.type == .group }.isEmpty)
    }

    /// F3: a plain group the writer made, of byte-identical photographs under
    /// another title, is never adopted by Keep as Photographs — not even one
    /// whose pages happen to be titled Page 1…N.
    func test_keepAsPhotographsNeverAdoptsAGroupTheWriterMadeUnderAnotherTitle() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        let mine = try await store.addResearchGroup(parentId: nil, title: "Harbour", role: nil)
        for (i, page) in set.pages.enumerated() {
            _ = try await store.addResearchAsset(parentId: mine.id, fromURL: asset(url, page), title: "Page \(i + 1)")
        }
        let before = try XCTUnwrap(TreeWalk.find(id: mine.id, in: store.manifest.research))

        let filed = try await inbox.fileAsNotebook(set, projectStore: store, role: nil)

        XCTAssertNotEqual(filed.id, mine.id)
        XCTAssertEqual(TreeWalk.find(id: mine.id, in: store.manifest.research), before, "the writer's group is untouched")
        XCTAssertEqual(TreeWalk.find(id: filed.id, in: store.manifest.research)?.children?.count, 3)
    }

    /// F3: a group bearing the filing's own title is still not adopted when
    /// its photographs are titled by the writer, not `Page k` for their place.
    func test_aGroupUnderTheFilingTitleWhosePagesTheWriterNamedIsNotAdopted() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        let title = InboxStore.filingTitle(for: Self.sitting, role: nil)
        let mine = try await store.addResearchGroup(parentId: nil, title: title, role: nil)
        for (page, name) in zip(set.pages, ["Quay", "Nets", "Gulls"]) {
            _ = try await store.addResearchAsset(parentId: mine.id, fromURL: asset(url, page), title: name)
        }

        let filed = try await inbox.fileAsNotebook(set, projectStore: store, role: nil)

        XCTAssertNotEqual(filed.id, mine.id)
        XCTAssertEqual(TreeWalk.find(id: mine.id, in: store.manifest.research)?.children?.map(\.title),
                       ["Quay", "Nets", "Gulls"])
    }

    /// F3: a notebook from an earlier, smaller set of the same photographs,
    /// filed under another day's title, is not this set's group.
    func test_anEarlierNotebookOfTheSamePhotographsUnderAnotherDayIsNotAdopted() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        let earlier = try await store.addResearchGroup(
            parentId: nil, title: InboxStore.filingTitle(for: Self.sitting.addingTimeInterval(-86_400), role: .notebook),
            role: .notebook)
        for (i, page) in set.pages.prefix(2).enumerated() {
            _ = try await store.addResearchAsset(parentId: earlier.id, fromURL: asset(url, page), title: "Page \(i + 1)")
        }

        let notebook = try await inbox.fileAsNotebook(set, projectStore: store)

        XCTAssertNotEqual(notebook.id, earlier.id)
        XCTAssertEqual(TreeWalk.find(id: earlier.id, in: store.manifest.research)?.children?.count, 2,
                       "the earlier notebook is untouched")
        XCTAssertEqual(TreeWalk.find(id: notebook.id, in: store.manifest.research)?.children?.count, 3)
    }

    /// F4: the rows of the flip land and only the seal after them fails. That
    /// is not a failed write: the filing proceeds as landed — the set leaves
    /// the inbox, the originals are retired, success is returned — and the
    /// next append seals. Disable experiment: let the seal's throw escape and
    /// the filing reports a failure for a set it filed.
    func test_aSealThatFailsAfterTheFlipLandedIsNotAFailedFiling() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        inbox.sealWillAppendForTesting = { throw CocoaError(.fileWriteUnknown) }

        let notebook = try await inbox.fileAsNotebook(set, projectStore: store)

        XCTAssertEqual(TreeWalk.find(id: notebook.id, in: store.manifest.research)?.children?.count, 3)
        XCTAssertTrue(inbox.entries.isEmpty, "the flip landed")
        for page in set.pages {
            XCTAssertFalse(FileManager.default.fileExists(atPath: asset(url, page).path), "the original was retired")
        }
    }

    /// F4, the single-entry path: a promote whose flip landed unsealed reports
    /// success too, so the writer never promotes it twice.
    func test_aSinglePromoteWhoseSealFailsAfterTheFlipLandedSucceeds() async throws {
        let (url, store, inbox) = try await openProject()
        let name = "solo-01JABCDEFGHJKMNPQRSTVW.jpg"
        try Data("solo".utf8).write(to: url.appendingPathComponent(".maugham/inbox/images/\(name)"))
        try await JSONLAppendStore<InboxEntry>(
            fileURL: url.appendingPathComponent(".maugham/inbox/inbox.seed-solo.jsonl")
        ).append(InboxEntry(id: "solo", createdAt: Self.sitting, deviceId: "phone",
                            kind: .image, sourceFilename: name))
        await inbox.refresh()
        inbox.sealWillAppendForTesting = { throw CocoaError(.fileWriteUnknown) }

        _ = try await inbox.promoteToResearch(try XCTUnwrap(inbox.entries.first), projectStore: store)

        XCTAssertTrue(inbox.entries.isEmpty, "the flip landed and was reported as landed")
    }

    /// A page taken out of the set never blocks it: the pages present are
    /// filed as Page 1…K by their place among themselves (no gap), and the
    /// taken-out page stays where it went. Disable experiment: refuse while
    /// `missing` is non-empty and this throws.
    func test_aSetWithAPageTakenOutFilesThePagesPresent() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        try await inbox.trashThrowing(id: set.pages[1].id)

        let notebook = try await inbox.fileAsNotebook(try XCTUnwrap(pageSet(inbox)), projectStore: store)

        let group = try XCTUnwrap(TreeWalk.find(id: notebook.id, in: store.manifest.research))
        XCTAssertEqual(group.children?.map(\.title), ["Page 1", "Page 2"])
        XCTAssertEqual(try group.children!.map { try bytes(url, $0) },
                       ["the bytes of B1 page 1", "the bytes of B1 page 3"])
        XCTAssertTrue(inbox.entries.isEmpty)
        XCTAssertEqual(inbox.trashedEntries.map(\.id), [set.pages[1].id], "the taken-out page stays trashed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: asset(url, set.pages[1]).path),
                      "a trashed capture keeps its photograph in the inbox")
    }

    /// A photograph that has not arrived still blocks: its bytes are not here
    /// to copy. Refused before anything exists, in the row's own sentence.
    func test_aSetWaitingOnAPhotographIsRefusedBeforeAnythingIsMade() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        try FileManager.default.removeItem(at: asset(url, set.pages[2]))
        await inbox.refresh()
        let before = store.manifest.research

        do {
            _ = try await inbox.fileAsNotebook(try XCTUnwrap(pageSet(inbox)), projectStore: store)
            XCTFail("a set waiting on a photograph is refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "1 page hasn\u{2019}t arrived from iCloud yet.")
        }
        XCTAssertEqual(store.manifest.research, before)
        XCTAssertEqual(inbox.entries.count, 3)
    }

    /// A novel chapter: the notebook is in shared research and the chapter
    /// links the GROUP, not each page.
    func test_aChaptersNotebookIsSharedAndTheChapterLinksTheGroup() async throws {
        let (url, store, inbox) = try await openProject()
        let chapter = try XCTUnwrap(TreeWalk.collect(in: store.manifest.structure) { $0.type == .document }.first)
        let set = try await seedSet(url, inbox)

        let notebook = try await inbox.fileAsNotebook(set, projectStore: store, scope: .document(chapter.id))

        XCTAssertTrue(store.manifest.research.contains { $0.id == notebook.id })
        let linked = TreeWalk.find(id: chapter.id, in: store.manifest.structure)?.linkedResearchIds ?? []
        XCTAssertEqual(linked, [notebook.id], "the chapter links the notebook, not its pages")
    }

    /// A collection piece: the notebook lives in that piece's research folder.
    func test_aPiecesNotebookLivesInThePiecesResearchFolder() async throws {
        let (url, store, inbox) = try await openProject(collection: true)
        let piece = try await store.addLoosePiece(title: "The Lake", format: .markdown)
        let prefix = try XCTUnwrap(ProjectStore.pieceResearchPrefix(for: piece))
        let set = try await seedSet(url, inbox)

        let notebook = try await inbox.fileAsNotebook(set, projectStore: store, scope: .document(piece.id))

        XCTAssertTrue(notebook.path?.hasPrefix(prefix) == true, "\(notebook.path ?? "nil") under \(prefix)")
        let group = try XCTUnwrap(TreeWalk.find(id: notebook.id, in: store.manifest.research))
        XCTAssertTrue(group.children?.allSatisfy { $0.path?.hasPrefix(group.path! + "/") == true } == true)
        XCTAssertEqual(store.pieceResearchSectionRoots(forDocumentId: piece.id).map(\.id), [notebook.id])
    }

    // MARK: - A page promoted on its own meanwhile (#176 S2)

    /// **A page promoted while its set is filed does not fail the others**:
    /// by `promote_inbox_entry`'s route, before the pages are copied. The rest
    /// are filed in order, each once, and leave the inbox. Disable experiment:
    /// drop the copy loop's `hasLeftTheInbox` and page 2's original, already
    /// in the Trash, fails the copies.
    func test_aPagePromotedWhileItsSetIsFiledDoesNotFailTheOthers() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        inbox.filingWillCopyForTesting = {
            inbox.filingWillCopyForTesting = nil
            _ = try? await inbox.promoteToResearch(set.pages[1], projectStore: store)
        }

        let notebook = try await inbox.fileAsNotebook(set, projectStore: store)

        XCTAssertEqual(notebook.children?.map(\.title), ["Page 1", "Page 2"], "by place among those filed")
        XCTAssertEqual(try notebook.children!.map { try bytes(url, $0) },
                       ["the bytes of B1 page 1", "the bytes of B1 page 3"])
        XCTAssertTrue(inbox.entries.isEmpty)
        XCTAssertEqual(store.trashEntries.count, 3, "each original retired once")
    }

    /// The same once every page is copied: the flip is of those still here.
    /// Disable experiment: flip every page filed whatever its state and the
    /// filing throws `entryNotFound`.
    func test_aPagePromotedAfterItsCopyIsLeftAsItWasPromoted() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        try sabotageAppends(url)
        do { _ = try await inbox.fileAsNotebook(set, projectStore: store); XCTFail("throws") } catch {}
        try healAppends(url)
        XCTAssertEqual(groups(store).first?.children?.count, 3, "premise: every page is copied")
        // Nothing is left to copy, so this is between the copies and the flip.
        inbox.filingWillCopyForTesting = {
            inbox.filingWillCopyForTesting = nil
            _ = try? await inbox.promoteToResearch(set.pages[1], projectStore: store)
        }

        let notebook = try await inbox.fileAsNotebook(set, projectStore: store)

        XCTAssertEqual(groups(store).map(\.id), [notebook.id])
        XCTAssertEqual(notebook.children?.map(\.title), ["Page 1", "Page 2", "Page 3"])
        XCTAssertTrue(inbox.entries.isEmpty)
        XCTAssertEqual(store.trashEntries.count, 3, "each original retired once")
    }

    /// **The retry after a page has gone copies no page twice**: every page
    /// was copied and the flip failed; page 2 is then promoted on its own; the
    /// retry of the two left knows pages 1 and 3 by their bytes, though page
    /// 3's place has moved. Disable experiment: match a child to the page at
    /// its title's place only and a second notebook holds pages 1 and 3 again.
    func test_aRetryAfterAPageLeftCopiesNoPageTwice() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        try sabotageAppends(url)
        do { _ = try await inbox.fileAsNotebook(set, projectStore: store); XCTFail("throws") } catch {}
        try healAppends(url)
        let first = try XCTUnwrap(groups(store).first)
        _ = try await inbox.promoteToResearch(set.pages[1], projectStore: store)

        let notebook = try await inbox.fileAsNotebook(try XCTUnwrap(pageSet(inbox)), projectStore: store)

        XCTAssertEqual(groups(store).map(\.id), [first.id], "one notebook")
        XCTAssertEqual(notebook.children?.map(\.id), first.children?.map(\.id), "nothing copied again")
        XCTAssertTrue(inbox.entries.isEmpty)
    }

    /// A page still to copy takes a title no page there has: page 3's copy
    /// failed, page 2 was copied and then promoted on its own. Disable
    /// experiment: drop the taken-number arm and it is a second `Page 2`.
    func test_aRetrysCopyNeverTakesAnotherPagesTitle() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        let third = asset(url, set.pages[2])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: third.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: third.path) }
        do { _ = try await inbox.fileAsNotebook(set, projectStore: store); XCTFail("throws") } catch {}
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: third.path)
        XCTAssertEqual(groups(store).first?.children?.map(\.title), ["Page 1", "Page 2"], "premise")
        _ = try await inbox.promoteToResearch(set.pages[1], projectStore: store)

        let notebook = try await inbox.fileAsNotebook(try XCTUnwrap(pageSet(inbox)), projectStore: store)

        XCTAssertEqual(notebook.children?.map(\.title), ["Page 1", "Page 2", "Page 3"])
        XCTAssertEqual(try bytes(url, try XCTUnwrap(notebook.children?.last)), "the bytes of B1 page 3")
    }

    /// **A whole set is never added to another day-mate's notebook** for one
    /// photograph the two share: that notebook holds pages this set never
    /// lost. Disable experiment: drop `others > gone` and it is adopted.
    func test_aSetSharingOnePhotographWithAFiledNotebookIsItsOwn() async throws {
        let (url, store, inbox) = try await openProject()
        let first = try await inbox.fileAsNotebook(try await seedSet(url, inbox, batch: "B1"), projectStore: store)
        let set = try await seedSet(url, inbox, pages: 2, batch: "B2")
        try Data("the bytes of B1 page 1".utf8).write(to: asset(url, set.pages[0]))

        let second = try await inbox.fileAsNotebook(set, projectStore: store)

        XCTAssertNotEqual(second.id, first.id)
        XCTAssertEqual(second.children?.map(\.title), ["Page 1", "Page 2"])
        XCTAssertEqual(TreeWalk.find(id: first.id, in: store.manifest.research)?.children?.count, 3)
    }

    /// **A group is this set's only where its pages stand in the set's order**,
    /// each at its own place or earlier by no more pages than the set lost.
    /// Nothing is missing here, so a notebook holding the set's second
    /// photograph as its Page 1, or the two the other way round, is another.
    /// Disable experiment: match a child at any place and the old notebook is
    /// taken for this one, its pages out of order.
    func test_aNotebookHoldingTheSetsPagesOutOfPlaceIsAnotherOne() async throws {
        for (old, new) in [(["X"], ["Y", "X", "Z"]), (["A"], ["B", "A"]), (["X", "Y"], ["Y", "X"])] {
            let (url, store, inbox) = try await openProject()
            func seed(_ batch: String, _ photographs: [String]) async throws -> InboxPageSet.PageSet {
                let set = try await seedSet(url, inbox, pages: photographs.count, batch: batch)
                for (page, bytes) in zip(set.pages, photographs) { try Data(bytes.utf8).write(to: asset(url, page)) }
                return set
            }
            let first = try await inbox.fileAsNotebook(try await seed("B1", old), projectStore: store)
            let second = try await inbox.fileAsNotebook(try await seed("B2", new), projectStore: store)

            XCTAssertNotEqual(second.id, first.id, "\(old) then \(new)")
            XCTAssertEqual(second.children?.map(\.title), (1...new.count).map { "Page \($0)" })
            XCTAssertEqual(try second.children?.map { try bytes(url, $0) }, new)
            let before = TreeWalk.find(id: first.id, in: store.manifest.research)?.children ?? []
            XCTAssertEqual(try before.map { try bytes(url, $0) }, old, "the first is as it was")
        }
    }

    /// The same with a page missing, which a lost page explains only where the
    /// pages before it stand: another set's notebook that ends with the same
    /// photograph is not this set's. Disable experiment: pass over a page of
    /// the set that the notebook does not hold, and it is taken for this one.
    func test_aMissingPageDoesNotMakeAnotherSetsNotebookThisOnes() async throws {
        let (url, store, inbox) = try await openProject()
        func seed(_ batch: String, _ photographs: [String]) async throws -> InboxPageSet.PageSet {
            let set = try await seedSet(url, inbox, pages: photographs.count, batch: batch)
            for (page, bytes) in zip(set.pages, photographs) { try Data(bytes.utf8).write(to: asset(url, page)) }
            return set
        }
        let first = try await inbox.fileAsNotebook(try await seed("B1", ["X", "Z"]), projectStore: store)
        let set = try await seed("B2", ["Y", "Q", "Z"])
        _ = try await inbox.promoteToResearch(set.pages[1], projectStore: store)

        let second = try await inbox.fileAsNotebook(try XCTUnwrap(pageSet(inbox, "B2")), projectStore: store)

        XCTAssertNotEqual(second.id, first.id)
        XCTAssertEqual(try second.children?.map { try bytes(url, $0) }, ["Y", "Z"])
        XCTAssertEqual(TreeWalk.find(id: first.id, in: store.manifest.research)?.children?.count, 2)
    }

    /// Two alike in one set, and the page before them gone since the copies:
    /// the retry finds both. Disable experiment: look for each at its own place
    /// first and the first takes the second's.
    func test_aRetryFindsTwoPagesAlikeWhereAnEarlierOneLeft() async throws {
        let (url, store, inbox) = try await openProject()
        let set = try await seedSet(url, inbox)
        for (page, bytes) in zip(set.pages, ["P", "A", "A"]) { try Data(bytes.utf8).write(to: asset(url, page)) }
        try sabotageAppends(url)
        do { _ = try await inbox.fileAsNotebook(set, projectStore: store); XCTFail("throws") } catch {}
        try healAppends(url)
        let first = try XCTUnwrap(groups(store).first)
        _ = try await inbox.promoteToResearch(set.pages[0], projectStore: store)

        let notebook = try await inbox.fileAsNotebook(try XCTUnwrap(pageSet(inbox)), projectStore: store)

        XCTAssertEqual(groups(store).map(\.id), [first.id], "one notebook")
        XCTAssertEqual(notebook.children?.map(\.id), first.children?.map(\.id), "nothing copied again")
        XCTAssertTrue(inbox.entries.isEmpty)
    }

    /// A page's number is what its title says, which the writer can type: one
    /// past this set's, or any set's, is no page of it, and stops nothing.
    /// Disable experiment: take any `Int` and this stops the app.
    func test_aPageNumberNoSetHasIsNoPage() async throws {
        for number in ["50", "\(Int.max)", "\(Int.min)", "0", "-1"] {
            let (url, store, inbox) = try await openProject()
            let first = try await inbox.fileAsNotebook(try await seedSet(url, inbox, pages: 1, batch: "B1"), projectStore: store)
            let page = try XCTUnwrap(first.children?.first)
            try await store.updateResearchItem(id: page.id, title: "Page \(number)")
            let set = try await seedSet(url, inbox, pages: 2, batch: "B2")
            try Data("the bytes of B1 page 1".utf8).write(to: asset(url, set.pages[0]))

            let second = try await inbox.fileAsNotebook(set, projectStore: store)

            XCTAssertNotEqual(second.id, first.id, number)
            XCTAssertEqual(second.children?.map(\.title), ["Page 1", "Page 2"], number)
        }
    }
}
