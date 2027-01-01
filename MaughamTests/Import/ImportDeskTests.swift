import AppKit
import os
import SwiftUI
import XCTest
@testable import MaughamCore
@testable import Maugham

/// The doors of the import sheet: one press, one sheet, on one window.
@MainActor
final class ImportDeskTests: XCTestCase {

    private var opened: [URL] = []
    private var recorded: [URL] = []
    private var welcomes = 0
    private var chosen = 0

    private var opening: ImportDesk.Opening {
        .init(project: { [unowned self] in opened.append($0) }, welcome: { [unowned self] in welcomes += 1 })
    }

    private func desk(_ sessions: ProjectSessionRegistry? = nil,
                      _ land: (@MainActor (ImportPlan) async -> ImportLanding.Report)? = nil) -> ImportDesk {
        ImportDesk(
            sessions: sessions ?? ProjectSessionRegistry(), record: { [unowned self] in recorded.append($0) },
            choose: { [unowned self] in chosen += 1; return [URL(fileURLWithPath: "/x/Net.txt")] },
            doors: .init(
                expand: { urls, _ in
                    .init(files: urls.map { ImportFile(name: $0.lastPathComponent, modified: nil, data: Data("A net by the tide.".utf8), topLevel: $0) })
                },
                land: { plan, _, _, _ in await land?(plan) ?? .init() }))
    }

    private func made(_ plan: ImportPlan, new: String) -> ImportLanding.Report {
        var report = ImportLanding.Report()
        report.rows = plan.rows.map { .init(id: $0.id, title: $0.title, outcome: .made(id: "a")) }
        report.newProject = URL(fileURLWithPath: new)
        return report
    }

    private func wait(_ what: String, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<2_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "never came: \(what)", line: line)
    }

    private func ready(_ model: ImportSheetModel?) async { await wait("ready") { model?.canImport == true } }

    // MARK: - One sheet

    /// Disable experiment (`bringForward()` taken out of every door): the second press opened a second panel, and a second model
    /// took the first one's place.
    func test_aSecondPressBringsTheOpenSheetForward() async {
        let desk = desk()
        desk.pressed(projectInFront: false, opening)
        await wait("the sheet") { welcomes == 1 && desk.model != nil }
        let first = desk.model
        desk.pressed(projectInFront: false, opening)
        XCTAssertEqual(chosen, 1, "no second panel")
        XCTAssertEqual(welcomes, 2, "the window it is on comes forward")
        await desk.begin([URL(fileURLWithPath: "/x/Bell.txt")], into: nil, on: .window(UUID()), window: nil, opening)
        XCTAssertTrue(desk.model === first)
        XCTAssertEqual(desk.host, .welcome)
        await ready(desk.model)
        XCTAssertEqual(first?.plan.rows.count, 2, "what was dropped joins the open sheet")
    }

    func test_twoDropsAtOnceMakeOneSheetWithBoth() async {
        let desk = desk(), one = UUID(), two = UUID()
        async let first: Void = desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .window(one), window: nil, opening)
        async let second: Void = desk.begin([URL(fileURLWithPath: "/x/Bell.txt")], into: nil, on: .window(two), window: nil, opening)
        _ = await (first, second)
        XCTAssertEqual([one, two].filter { desk.sheet(on: .window($0)) != nil }.count, 1, "one window has the sheet")
    }

    /// Disable experiment (the `host ==` guard in `claim` taken out): the second
    /// window took the summary from the first.
    func test_theSummaryGoesToOneWindowOfTheProject() async {
        let desk = desk() { [unowned self] in made($0, new: "/x/Tides") }
        await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .welcome, window: nil, opening)
        await ready(desk.model)
        desk.model?.startImport()
        await wait("the end") { desk.model?.phase == .done }
        XCTAssertEqual(opened.map(\.path), ["/x/Tides"])
        XCTAssertEqual(recorded.map(\.path), ["/x/Tides"], "and it is in Recents")
        XCTAssertNil(desk.sheet(on: .welcome))
        let key = ProjectSessionRegistry.key(for: URL(fileURLWithPath: "/x/Tides"))
        let one = UUID(), two = UUID()
        desk.claim(for: "/x/Another", as: UUID(), window: nil, opening)
        desk.claim(for: key, as: one, window: nil, opening)
        desk.claim(for: key, as: two, window: nil, opening)
        XCTAssertNotNil(desk.sheet(on: .window(one)))
        XCTAssertNil(desk.sheet(on: .window(two)))
        desk.close()
        XCTAssertNil(desk.model)
    }

    // MARK: - A window that goes

    func test_closingTheWindowWhileChoosingEndsItAndWhileAddingDoesNot() async {
        let goOn = OSAllocatedUnfairLock(initialState: false)
        let desk = desk() { [unowned self] plan in
            while !goOn.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
            return made(plan, new: "/x/Tides")
        }
        let id = UUID()
        await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .window(id), window: nil, opening)
        desk.hostClosed(.window(id))
        XCTAssertNil(desk.model, "nothing was asked for yet")

        await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .window(id), window: nil, opening)
        await ready(desk.model)
        desk.model?.startImport()
        desk.hostClosed(.window(id))
        XCTAssertNotNil(desk.model)
        XCTAssertEqual(desk.quitClosers { [] }.count, 1, "quit waits for it")
        goOn.withLock { $0 = true }
        await wait("the end") { !opened.isEmpty }
        XCTAssertEqual(desk.host, .project(ProjectSessionRegistry.key(for: URL(fileURLWithPath: "/x/Tides"))))
        XCTAssertTrue(desk.quitClosers { [] }.isEmpty)
    }

    /// Disable experiment (`host` nil not asked about in `bringForward`): the
    /// next press took the place of the import that was still being made.
    func test_anImportWhoseWindowWentIsBroughtToTheWelcomeWindow() async {
        let goOn = OSAllocatedUnfairLock(initialState: false)
        let desk = desk { [unowned self] plan in
            while !goOn.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
            return made(plan, new: "/x/Tides")
        }
        let id = UUID()
        await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .window(id), window: nil, opening)
        await ready(desk.model)
        let first = desk.model
        first?.startImport()
        desk.hostClosed(.window(id))
        desk.pressed(projectInFront: false, opening)
        XCTAssertEqual(chosen, 0, "no panel over an import that is going on")
        XCTAssertEqual(desk.host, .welcome)
        XCTAssertEqual(welcomes, 1)
        await desk.begin([URL(fileURLWithPath: "/x/Bell.txt")], into: nil, on: .window(UUID()), window: nil, opening)
        XCTAssertTrue(desk.model === first)
        XCTAssertEqual(desk.quitClosers { [] }.count, 1, "quit waits for it")
        goOn.withLock { $0 = true }
        await wait("the end") { !opened.isEmpty }
    }

    /// Quit waits ten seconds and no more: what is typed in the open projects is
    /// not to wait for a slow piece, and nothing closes under it.
    func test_quitSavesWhatIsTypedBeforeItWaitsForThePiece() async throws {
        let root = TestTemp.root.appendingPathComponent("quit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        Document.localIdentitiesForTesting = LocalIdentities.softwareForTesting()
        Document.deviceStateForTesting = OpLogDeviceState(fileURL: root.appendingPathComponent("op-log-state.json"))
        defer {
            Document.localIdentitiesForTesting = nil
            Document.deviceStateForTesting = nil
            try? FileManager.default.removeItem(at: root)
        }
        let project = try await NewProjectChoice.kind(.novel).create(named: "Harbour", in: root, shape: .sections)
        let sessions = ProjectSessionRegistry()
        let lease = try await sessions.acquire(project, as: .reader) { try await ProjectSession.open(url: project) }
        let store = lease.session.projectStore
        let piece = try XCTUnwrap(ProjectStore.collectDocuments(in: store.manifest.structure).first)
        let path = try XCTUnwrap(piece.path)
        let document = try await Document.load(url: project.appendingPathComponent(path), actor: .author, session: "s", presenter: nil)
        lease.session.documentStore.register(document: document, for: path)
        document.setFullText("Typed before the quit.")
        // Not by either's own timer.
        var isFlushed = false
        document.quitFlushWillRunForTesting = { isFlushed = true }
        lease.session.documentStore.researchNoteDoor.saveDelay = .seconds(600)
        let note = try await store.addResearchTextNote(parentId: nil, title: "Notes")
        lease.session.documentStore.scheduleNoteSave(itemId: note.id, text: "Noted before the quit.")

        let goOn = OSAllocatedUnfairLock(initialState: false)
        let desk = desk(sessions) { [unowned self] plan in
            while !goOn.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
            return made(plan, new: "/x/Tides")
        }
        await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .welcome, window: nil, opening)
        await ready(desk.model)
        desk.model?.startImport()
        var closing = false
        let closers = desk.quitClosers { closing = true; return sessions.quitClosers() }
        let quit = Task { for closer in closers { await closer() } }
        await wait("the typing on disk, with the piece still being made") {
            isFlushed && (try? DerivedManuscriptCache().displayText(forDocId: piece.id, in: project)) == "Typed before the quit."
                && (try? String(contentsOf: project.appendingPathComponent(note.path ?? ""), encoding: .utf8)) == "Noted before the quit."
        }
        XCTAssertFalse(closing || document.isClosed)
        goOn.withLock { $0 = true }
        await quit.value
        XCTAssertTrue(closing && document.isClosed)
        await sessions.release(lease)
        desk.close()
    }

    /// An import that ends while Maugham quits opens no window over it.
    func test_quittingOpensNoWindowForTheSummary() async throws {
        for isMade in [true, false] {
            opened = []
            recorded = []
            welcomes = 0
            var quitting = false
            let sessions = ProjectSessionRegistry()
            sessions.isQuitting = { quitting }
            let goOn = OSAllocatedUnfairLock(initialState: false)
            let desk = desk(sessions) { [unowned self] plan in
                while !goOn.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
                return isMade ? made(plan, new: "/x/Tides") : .init()
            }
            let id = UUID()
            await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .window(id), window: nil, opening)
            await ready(desk.model)
            desk.model?.startImport()
            desk.hostClosed(.window(id))
            let closers = desk.quitClosers { [] }
            quitting = true
            goOn.withLock { $0 = true }
            for closer in closers { await closer() }
            XCTAssertNotEqual(desk.model?.phase, .landing)
            XCTAssertEqual(opened, [])
            XCTAssertEqual(welcomes, 0)
            XCTAssertEqual(recorded, isMade ? [URL(fileURLWithPath: "/x/Tides", isDirectory: true)] : [], "a new project is among the recent ones")
            desk.close()
        }
    }

    // MARK: - Files that come at a bad moment

    /// Disable experiment (`join` reading into the sheet whatever it is doing):
    /// what was dropped while pieces were added was never seen again.
    func test_whatIsDroppedWhilePiecesAreAddedOpensWhenThatSheetIsDone() async {
        let goOn = OSAllocatedUnfairLock(initialState: false)
        let desk = desk() { [unowned self] plan in
            while !goOn.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
            return made(plan, new: "/x/Tides")
        }
        let other = UUID(), window = TestWindow.make(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200))
        defer { window.close() }
        await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .welcome, window: nil, opening)
        await ready(desk.model)
        let first = desk.model
        first?.startImport()
        await desk.begin([URL(fileURLWithPath: "/x/Bell.txt")], into: nil, on: .window(other), window: window, opening)
        goOn.withLock { $0 = true }
        await wait("the summary") { first?.phase == .done }
        await desk.begin([URL(fileURLWithPath: "/x/Gull.txt")], into: nil, on: .window(other), window: window, opening)
        XCTAssertTrue(desk.model === first, "the summary stays until it is put away")
        desk.close()
        desk.openNext()
        await wait("both files") { desk.model !== first && desk.model?.plan.rows.count == 2 }
        XCTAssertEqual(desk.host, .window(other), "on the window they were dropped on")
        XCTAssertEqual(desk.model?.plan.rows.map(\.title), ["Bell", "Gull"])
        desk.close()
        desk.openNext()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(desk.model, "and once only")
    }

    /// Disable experiment (`gone` not asked in `begin`): the sheet was on a
    /// window that was no longer there.
    func test_aWindowThatClosesBeforeItsSheetIsUpLeavesItToTheWelcomeWindow() async {
        let desk = desk(), id = UUID()
        desk.hostClosed(.window(id))
        await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .window(id), window: nil, opening)
        XCTAssertEqual(desk.host, .welcome)
        XCTAssertEqual(welcomes, 1)
        await ready(desk.model)
        XCTAssertEqual(desk.model?.plan.rows.count, 1)
        desk.close()
        // The same window shown again.
        desk.claim(for: "/x/Tides", as: id, window: nil, opening)
        await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .window(id), window: nil, opening)
        XCTAssertEqual(desk.host, .window(id))
    }

    /// The window gone without a word: the next press starts afresh.
    func test_aSheetOnAWindowThatIsGoneDoesNotBlockTheNextPress() async {
        let desk = desk()
        let window = TestWindow.make(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200))
        await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .window(UUID()), window: window, opening)
        XCTAssertTrue(desk.bringForward())
        window.close()
        XCTAssertFalse(desk.bringForward())
        XCTAssertNil(desk.model)
    }

    // MARK: - The panel and the drop

    func test_thePanelLetsEverythingBeChosen() {
        let panel = ImportPanelConfiguration.forImport
        XCTAssertTrue(panel.canChooseFiles && panel.canChooseDirectories && panel.allowsMultipleSelection)
        XCTAssertEqual(panel.allowedContentTypes, [], "any file is choosable, to be told why it can't be read")
    }

    func test_whichDroppedFilesAreTexts() async throws {
        let root = TestTemp.root.appendingPathComponent("drop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func make(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
            return url
        }
        let documents = try ["a.docx", "a.doc", "a.rtf", "a.txt", "a.md", "a.fountain", "a.pages", "a.fdr", "a.fdx", "a.fdxt", "a.gdoc", "a.zip", "Old story"].map(make)
        let others = try ["a.png", "a.jpg", "a.pdf", "a.csv", "a.mp3", "a.bin"].map(make)
        // What the Finder leaves in every folder, before the rest and hidden.
        _ = try make("Stories v1.2/.DS_Store")
        _ = try make("Stories v1.2/Early/net.docx")
        _ = try make("Pictures/.old/net.docx")
        _ = try make("Pictures/net.png")
        // A title may open with dots, as the sheet has it.
        _ = try make("Late/...And Then.txt")
        _ = try make("Later/...Dusk/net.docx")
        let folders = ["Stories v1.2", "Late", "Later", "Pictures"].map { root.appendingPathComponent($0) }
        let (texts, rest) = await ImportDrop.split(documents + others + folders)
        XCTAssertEqual(texts.map(\.lastPathComponent), (documents + folders.prefix(3)).map(\.lastPathComponent))
        XCTAssertEqual(rest, others + [folders[3]])
    }
}
