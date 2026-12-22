import os
import XCTest
@testable import MaughamCore
@testable import Maugham

/// What the import sheet does, with no window: reading, editing, looking for
/// copies and landing. Each door is a test's own.
@MainActor
final class ImportSheetModelTests: XCTestCase {

    /// Holds whoever waits at it until it is opened.
    private final class Gate: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (isOpen: false, waiting: [CheckedContinuation<Void, Never>](), arrived: 0))
        var arrived: Int { state.withLock { $0.arrived } }
        func wait() async {
            await withCheckedContinuation { (one: CheckedContinuation<Void, Never>) in
                let goes = state.withLock { state in
                    state.arrived += 1
                    if !state.isOpen { state.waiting.append(one) }
                    return state.isOpen
                }
                if goes { one.resume() }
            }
        }
        func open() {
            let waiting = state.withLock { state in
                state.isOpen = true
                defer { state.waiting = [] }
                return state.waiting
            }
            waiting.forEach { $0.resume() }
        }
    }

    private let folder = URL(fileURLWithPath: "/x/Books")

    nonisolated private static func file(_ name: String, _ text: String, at day: Double? = nil) -> ImportFile {
        ImportFile(name: name, modified: day.map { Date(timeIntervalSince1970: 1_700_000_000 + $0 * 86_400) },
                   data: Data(text.utf8), topLevel: URL(fileURLWithPath: "/x/\(name)"))
    }

    /// Invented, and different for each seed.
    nonisolated private static func story(_ seed: Int) -> String {
        let words = ["tide", "bell", "net", "harbour", "lamp", "salt", "rope", "gull", "stone", "wind", "oar", "mist"]
        return (0..<120).map { words[($0 * (seed * 2 + 1) + $0 / 7 * seed + seed) % words.count] + "\(($0 * seed) % 17)" }.joined(separator: " ") + "."
    }

    private func doors(_ files: [ImportFile] = [], passed: [ImportPassedOver] = []) -> ImportSheetModel.Doors {
        ImportSheetModel.Doors(
            expand: { _ in .init(files: files, passedOver: passed) },
            pieces: { _ in ImportPieces() },
            land: { plan, _, _, _ in Self.all(plan) { _ in .made(id: "a") } })
    }

    nonisolated private static func all(_ plan: ImportPlan, _ outcome: (ImportPlan.Row) -> ImportLanding.Report.Outcome) -> ImportLanding.Report {
        var report = ImportLanding.Report()
        report.rows = plan.rows.map { .init(id: $0.id, title: $0.title, outcome: $0.destination == .leaveOut ? .leftOut : outcome($0)) }
        return report
    }

    private func model(_ doors: ImportSheetModel.Doors, into project: ImportProject? = nil) -> ImportSheetModel {
        ImportSheetModel(into: project, projects: [project].compactMap { $0 }, folder: folder, doors: doors)
    }

    private func project(_ name: String, _ type: ProjectType = .collection) -> ImportProject {
        ImportProject(id: "/x/\(name)", name: name, type: type, titles: [], refusal: nil)
    }

    private func wait(_ what: String = "", _ condition: @MainActor () -> Bool, line: UInt = #line) async {
        for _ in 0..<2_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "never came: \(what)", line: line)
    }

    /// Everything read and compared.
    private func settled(_ model: ImportSheetModel, line: UInt = #line) async {
        await wait("ready", { model.reading == nil && !model.isLookingForCopies && !model.isEditing }, line: line)
    }

    private func read(_ files: [ImportFile], _ change: (inout ImportSheetModel.Doors) -> Void = { _ in }, into project: ImportProject? = nil) async -> ImportSheetModel {
        var doors = doors(files)
        change(&doors)
        let model = model(doors, into: project)
        model.read([folder])
        await settled(model)
        return model
    }

    // MARK: - Reading

    func test_theListFillsAsFilesAreReadAndWhatCantBeReadStandsApart() async {
        let gate = Gate()
        var doors = doors([Self.file("One.txt", "One."), Self.file("Bad.docx", "no"), Self.file("Two.txt", "Two.")],
                          passed: [.init(name: "a.gdoc", reason: .googleDocLink, topLevel: folder)])
        doors.read = { file in
            if file.name == "Two.txt" {
                let wait = DispatchSemaphore(value: 0)
                Task.detached { await gate.wait(); wait.signal() }
                wait.wait()
            }
            return try ImportedFile(reading: file)
        }
        let model = model(doors)
        model.read([folder])
        await wait("the first two") { model.reading?.done == 2 && model.plan.unread.count == 2 && model.plan.rows.count == 1 }
        XCTAssertEqual(model.whyNot, "Reading 3 of 3…")
        XCTAssertFalse(model.canImport)
        gate.open()
        await settled(model)
        XCTAssertEqual(model.plan.rows.map(\.title), ["One", "Two"])
        XCTAssertEqual(model.plan.unread.map(\.name), ["a.gdoc", "Bad.docx"])
        XCTAssertEqual(model.whyNot, "The new project needs a name.")
        model.setName("Tides")
        XCTAssertTrue(model.canImport)
    }

    /// Disable experiment (the `Task.isCancelled` check in `readAll`'s loop
    /// taken out): every file was read after the sheet closed.
    func test_closingStopsTheReading() async {
        let read = OSAllocatedUnfairLock(initialState: 0)
        let gate = Gate()
        var doors = doors((0..<40).map { Self.file("\($0).txt", "Text \($0).") })
        doors.read = { file in
            if read.withLock({ $0 += 1; return $0 }) == 3 {
                let wait = DispatchSemaphore(value: 0)
                Task.detached { await gate.wait(); wait.signal() }
                wait.wait()
            }
            return try ImportedFile(reading: file)
        }
        let model = model(doors)
        model.read([folder])
        await wait("the third file") { gate.arrived == 1 }
        model.close()
        gate.open()
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(read.withLock { $0 }, 3, "files read after the sheet closed")
    }

    func test_aCancelledWalkStopsBetweenFiles() async throws {
        let root = TestTemp.root.appendingPathComponent("walk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for n in 0..<5 { try Data("Text.".utf8).write(to: root.appendingPathComponent("\(n).txt")) }
        let task = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return ImportSource.expand([root])
        }
        task.cancel()
        let found = await task.value
        XCTAssertEqual(found.files.count, 0)
        XCTAssertEqual(ImportSource.expand([root]).files.count, 5, "control")
    }

    func test_filesAddedLaterJoinTheListAndCanBeBoundElsewhere() async {
        let harbour = project("Harbour"), quay = project("Quay")
        let count = OSAllocatedUnfairLock(initialState: 0)
        var doors = doors()
        doors.expand = { _ in
            let n = count.withLock { $0 += 1; return $0 }
            return .init(files: [Self.file("\(n).txt", Self.story(n))])
        }
        let model = model(doors, into: harbour)
        model.read([folder])
        model.read([folder], into: quay)
        await settled(model)
        XCTAssertEqual(model.plan.rows.map(\.project?.name), [nil, "Quay"])
    }

    // MARK: - Edits

    /// Disable experiment (`typed.append` in `now` taken out): the name typed
    /// while the edit ran was gone.
    func test_whatIsTypedWhileAnEditRunsIsKept() async {
        let gate = Gate(), isHeld = OSAllocatedUnfairLock(initialState: false)
        let model = await read([Self.file("One.txt", Self.story(1)), Self.file("Two.txt", Self.story(2))]) {
            $0.beforeEdit = { if isHeld.withLock({ $0 }) { await gate.wait() } }
        }
        isHeld.withLock { $0 = true }
        let ids = model.plan.rows.map(\.id)
        model.setDestination(.research, for: [ids[0]])
        await wait("the edit") { gate.arrived == 1 }
        model.rename(ids[0], "A new title")
        model.setName("Tides")
        model.setKeepsOriginals(false)
        model.setDestination(.leaveOut, for: [ids[1]])
        XCTAssertEqual(model.plan.rows[0].title, "A new title", "typing shows at once")
        XCTAssertEqual(model.shown.rows[ids[0]]?.title, "A new title")
        gate.open()
        await settled(model)
        XCTAssertEqual(model.plan.rows.map(\.title), ["A new title", "Two"])
        XCTAssertEqual(model.plan.rows.map(\.destination), [.research, .leaveOut])
        XCTAssertEqual(model.plan.name, "Tides")
        XCTAssertFalse(model.plan.keepsOriginals)
    }

    func test_twoSplitsAskedOfOneTextBothCutWhereTheyWereAsked() async throws {
        let text = "One tide.\n\nTwo tides.\n\nThree tides.\n\nFour tides."
        let model = await read([Self.file("Tides.txt", text)])
        let id = model.plan.rows[0].id
        let offset = { (words: String) in (text as NSString).range(of: words).location }
        model.split(id, at: offset("Two"))
        model.split(id, at: offset("Four"))
        await settled(model)
        XCTAssertEqual(model.plan.rows.map(\.written.text), ["One tide.", "Two tides.\n\nThree tides.", "Four tides."])
        XCTAssertEqual(model.selection, [model.plan.rows[2].id], "the text just made is the one shown")
        model.joinWithAbove(model.plan.rows[1].id)
        await settled(model)
        XCTAssertEqual(model.plan.rows.map(\.written.text), ["One tide.\n\nTwo tides.\n\nThree tides.", "Four tides."])
        XCTAssertEqual(model.selection, [id])
    }

    func test_splitIsOfferedOnlyBelowTheFirstParagraph() async {
        let model = await read([Self.file("Tides.txt", "One tide.\n\nTwo tides.")])
        XCTAssertFalse(model.canSplit(model.plan.rows[0].id, at: 3))
        XCTAssertTrue(model.canSplit(model.plan.rows[0].id, at: 12))
    }

    // MARK: - Copies

    func test_aCopyIsLeftOutStandsBesideTheKeptOneAndIsNotLostWhenThatIsUnticked() async throws {
        let model = await read([Self.file("Bell.txt", Self.story(1), at: 1), Self.file("Gull.txt", Self.story(2)), Self.file("Bell (1).txt", Self.story(1), at: 2)])
        XCTAssertEqual(model.plan.rows.map(\.file), [0, 2, 1], "the two stand together")
        let (old, new) = (model.plan.rows[0], model.plan.rows[1])
        XCTAssertEqual([old.destination, new.destination], [.leaveOut, .manuscript])
        XCTAssertEqual(model.shown.rows[old.id]?.relation?.hasPrefix("Same as “"), true)
        XCTAssertEqual(model.shown.rows[old.id]?.isStranded, false)
        XCTAssertEqual(model.shown.leftOut, "Left out: 1 copy.")

        model.setTaken(false, for: [new.id])
        await settled(model)
        XCTAssertEqual(model.shown.rows[old.id]?.isStranded, true)
        XCTAssertEqual(model.shown.rows[new.id]?.relation, "Its copy is left out too. This text will not be imported.")
        XCTAssertEqual(model.shown.leftOut, "Left out: 1 you unticked and 1 copy of a text you unticked.")

        model.setTaken(true, for: [old.id])
        await settled(model)
        XCTAssertEqual(model.shown.rows[old.id]?.isStranded, false)
        XCTAssertEqual(model.shown.rows[new.id]?.isStranded, false, "its words are imported, by its copy")
    }

    func test_keepNewestLeavesOneAndCanBeUndoneByATick() async {
        let long = Self.story(3) + "\n\n" + Self.story(4)
        let model = await read([Self.file("Net.txt", Self.story(3), at: 9), Self.file("Net two.txt", long, at: 1)])
        XCTAssertEqual(model.plan.rows.map(\.destination), [.manuscript, .manuscript], "drafts stay ticked")
        model.keepNewest(model.plan.rows.map(\.id))
        await settled(model)
        XCTAssertEqual(model.plan.rows.map(\.destination), [.manuscript, .leaveOut])
        model.setTaken(true, for: [model.plan.rows[1].id])
        await settled(model)
        XCTAssertEqual(model.plan.rows.map(\.destination), [.manuscript, .manuscript])
    }

    /// The chapter of a book that is a draft of them too stays in its book, and
    /// what the heading's button leaves out is what stands under the heading.
    func test_aHeadingStandsOverTheWholeFilesOfAGroupAndActsOnThoseOnly() async throws {
        let bell = Self.story(3)
        let book = "Chapter 1\n\n\(bell)\n\nChapter 2\n\n\(Self.story(5))\n\nChapter 3\n\n\(Self.story(8))"
        let model = await read([
            Self.file("Book.txt", book, at: 20), Self.file("Bell.txt", bell + "\n\nThe end of it.", at: 1),
            Self.file("Bell new.txt", bell + "\n\n" + Self.story(4), at: 9),
        ])
        XCTAssertEqual(model.plan.rows.map(\.file), [0, 0, 0, 1, 2], "premise: the book is cut in three")
        XCTAssertEqual(model.shown.groups[model.plan.rows[0].id]?.count, 3, "premise: its first chapter is like both")
        let headings = model.shown.lines.compactMap { line -> ([ImportPlan.Row.ID], String)? in
            if case .group(let ids, let title) = line { return (ids, title) } else { return nil }
        }
        XCTAssertEqual(headings.map(\.1), ["2 drafts or copies of one text"])
        let ids = try XCTUnwrap(headings.first?.0)
        XCTAssertEqual(ids, model.plan.rows.suffix(2).map(\.id))
        model.keepNewest(ids)
        await settled(model)
        XCTAssertEqual(model.plan.rows.map(\.destination), [.manuscript, .manuscript, .manuscript, .leaveOut, .manuscript])
    }

    func test_aProjectsPiecesAreReadOnceAndTheListIsThereBefore() async {
        let harbour = project("Harbour"), gate = Gate(), asked = OSAllocatedUnfairLock(initialState: 0)
        var doors = doors([Self.file("Bell.txt", Self.story(5))])
        doors.pieces = { _ in
            asked.withLock { $0 += 1 }
            await gate.wait()
            return ImportPieces(pieces: [.init(id: "p", title: "The Bell", text: Self.story(5), format: .markdown)])
        }
        let model = model(doors, into: harbour)
        model.read([folder])
        await wait("the pieces") { gate.arrived == 1 }
        XCTAssertEqual(model.plan.rows.count, 1)
        XCTAssertEqual(model.whyNot, "Looking for copies…")
        gate.open()
        await settled(model)
        XCTAssertEqual(model.shown.rows[model.plan.rows[0].id]?.relation, "Already in “Harbour”, as “The Bell”.")
        XCTAssertEqual(model.plan.rows[0].destination, .leaveOut)
        model.setForm(.script, for: [model.plan.rows[0].id])
        await settled(model)
        XCTAssertEqual(asked.withLock { $0 }, 1)
    }

    func test_aProjectThatCantBeReadIsSaid() async {
        let model = await read([Self.file("Bell.txt", Self.story(6))], { $0.pieces = { _ in nil } }, into: project("Harbour"))
        XCTAssertEqual(model.shown.unchecked, "“Harbour” could not be read, so nothing was compared with it.")
        XCTAssertTrue(model.canImport)
    }

    // MARK: - Import

    /// Disable experiment (`phase = .landing` moved into the task): the second
    /// press landed the plan again.
    func test_twoPressesLandOnce() async {
        let gate = Gate(), landed = OSAllocatedUnfairLock(initialState: 0)
        let model = await read([Self.file("One.txt", Self.story(1))]) {
            $0.land = { plan, _, _, _ in
                landed.withLock { $0 += 1 }
                await gate.wait()
                return Self.all(plan) { _ in .made(id: "a") }
            }
        }
        model.startImport()
        model.startImport()
        XCTAssertFalse(model.canImport)
        await wait("the landing") { gate.arrived >= 1 }
        try? await Task.sleep(for: .milliseconds(100))
        gate.open()
        await wait("the end") { model.phase == .done }
        XCTAssertEqual(landed.withLock { $0 }, 1, "one press, one import")
    }

    func test_anEditAskedForJustBeforeThePressIsLanded() async {
        let landed = OSAllocatedUnfairLock<[ImportPlan.Destination]>(initialState: [])
        let model = await read([Self.file("One.txt", Self.story(1))]) {
            $0.beforeEdit = { try? await Task.sleep(for: .milliseconds(20)) }
            $0.land = { plan, _, _, _ in
                landed.withLock { $0 = plan.rows.map(\.destination) }
                return Self.all(plan) { _ in .made(id: "a") }
            }
        }
        model.setDestination(.research, for: model.plan.rows.map(\.id))
        model.startImport()
        await wait("the end") { model.phase == .done }
        XCTAssertEqual(landed.withLock { $0 }, [.research])
    }

    /// Disable experiment (`landingIn` not worked out again after the wait): the
    /// project the text had just been sent to was not held.
    func test_aProjectSentToJustBeforeThePressIsHeldToo() async {
        let quay = project("Quay"), gate = Gate(), isHeld = OSAllocatedUnfairLock(initialState: false)
        let landed = Gate()
        let model = await read([Self.file("Bell.txt", Self.story(1))]) {
            $0.beforeEdit = { if isHeld.withLock({ $0 }) { await gate.wait() } }
            $0.land = { plan, _, _, _ in
                await landed.wait()
                return Self.all(plan) { _ in .made(id: "a") }
            }
        }
        isHeld.withLock { $0 = true }
        model.send(model.plan.rows.map(\.id), to: quay)
        model.startImport()
        gate.open()
        await wait("the landing") { landed.arrived == 1 }
        XCTAssertEqual(model.landingIn, [quay.id])
        landed.open()
        await wait("the end") { model.phase == .done }
        XCTAssertEqual(model.landingIn, [])
    }

    /// Disable experiment (the blocker not asked for after the wait): the plan
    /// went to the landing with nothing in it.
    func test_anEditThatLeavesNothingToImportComesBackWithTheReason() async {
        let gate = Gate(), isHeld = OSAllocatedUnfairLock(initialState: false), landed = OSAllocatedUnfairLock(initialState: 0)
        let model = await read([Self.file("Bell.txt", Self.story(1))]) {
            $0.beforeEdit = { if isHeld.withLock({ $0 }) { await gate.wait() } }
            $0.land = { plan, _, _, _ in
                landed.withLock { $0 += 1 }
                return Self.all(plan) { _ in .made(id: "a") }
            }
        }
        var told: [URL?] = []
        model.onFinished = { told.append($0) }
        isHeld.withLock { $0 = true }
        model.setDestination(.leaveOut, for: model.plan.rows.map(\.id))
        model.startImport()
        XCTAssertEqual(model.phase, .landing)
        gate.open()
        await wait("the sheet") { model.phase == .choosing }
        await settled(model)
        XCTAssertEqual(landed.withLock { $0 }, 0, "nothing is written")
        XCTAssertEqual(model.whyNot, "Nothing is set to be imported.")
        XCTAssertNil(model.message, "said once, beside the button, and gone when it is put right")
        XCTAssertEqual(told, [nil])
        model.setTaken(true, for: model.plan.rows.map(\.id))
        await settled(model)
        XCTAssertTrue(model.canImport)
    }

    func test_nothingMadeKeepsTheSheetAsItWasAndSaysWhy() async {
        let model = await read([Self.file("One.txt", Self.story(1)), Self.file("Two.txt", Self.story(2))]) {
            $0.land = { plan, _, _, _ in Self.all(plan) { _ in .failed("The disk is full.") } }
        }
        model.rename(model.plan.rows[0].id, "Mine")
        model.setName("Tides")
        var told: [URL?] = []
        model.onFinished = { told.append($0) }
        model.startImport()
        await wait("the end") { model.phase == .choosing }
        XCTAssertEqual(model.message, "The disk is full.")
        XCTAssertEqual(model.plan.rows.map(\.title), ["Mine", "Two"])
        XCTAssertEqual(model.plan.name, "Tides")
        XCTAssertEqual(told, [nil])
        await settled(model)
        XCTAssertTrue(model.canImport)
    }

    /// Disable experiment (`tryAgain` passing `nil` for the earlier report): the
    /// second landing was given nothing to go on from.
    func test_tryAgainGoesOnFromWhatWasMade() async throws {
        let earlier = OSAllocatedUnfairLock<[ImportLanding.Report?]>(initialState: [])
        let model = await read([Self.file("One.txt", Self.story(1)), Self.file("Two.txt", Self.story(2))]) {
            $0.land = { plan, _, before, _ in
                let isSecond = earlier.withLock { $0.append(before); return $0.count == 2 }
                return Self.all(plan) { $0.title == "One" || isSecond ? .made(id: $0.title) : .failed("The disk is full.") }
            }
        }
        model.setName("Tides")
        model.startImport()
        await wait("the first") { model.phase == .done }
        XCTAssertEqual(model.summary?.again, "Try Again")
        XCTAssertEqual(model.summary?.parts.first?.entries.map(\.title), ["Two"])
        model.tryAgain()
        await wait("the second") { model.phase == .done }
        let given = try XCTUnwrap(earlier.withLock { $0 }.last ?? nil, "the second landing was given what the first made")
        XCTAssertEqual(given.rows.map(\.isMade), [true, false])
        XCTAssertNil(model.summary?.again)
        model.tryAgain()
        XCTAssertEqual(model.phase, .done, "nothing is left to try")
    }

    func test_stoppingBeforeAnythingIsMadeComesBackToTheSheet() async {
        let model = await read([Self.file("One.txt", Self.story(1))]) {
            $0.land = { plan, _, _, _ in
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
                return Self.all(plan) { _ in .notMade }
            }
        }
        model.startImport()
        model.stop()
        await wait("the end") { model.phase == .choosing }
        XCTAssertEqual(model.message, "You stopped the import before anything was made.")
    }

    // MARK: - Words

    /// Only a piece is linked to its file (`ImportLanding.keepOriginals`).
    func test_theSummarySaysTheOriginalsAreLinkedOnlyWhereTheyAre() async {
        let lead = "The original files are in Research, under “Imported files”."
        for (notes, expected) in [([], lead + " Each is linked to what was made from it."), ([1], lead + " Each piece is linked to its own."), ([0, 1], lead)] {
            let model = await read([Self.file("Bell.txt", Self.story(1)), Self.file("Gull.txt", Self.story(2))]) {
                $0.land = { plan, _, _, _ in
                    var report = Self.all(plan) { _ in .made(id: "a") }
                    report.originals = ["/x/Tides": .init(group: "g", filed: [0: "a", 1: "b"])]
                    return report
                }
            }
            model.setName("Tides")
            model.setDestination(.research, for: notes.map { model.plan.rows[$0].id })
            await settled(model)
            model.startImport()
            await wait("the end") { model.phase == .done }
            XCTAssertEqual(model.summary?.originals, expected, "notes: \(notes)")
        }
    }

    func test_theSummarySaysImportedAndNotMade() async {
        let model = await read([Self.file("Bell.txt", Self.story(1)), Self.file("Gull.txt", Self.story(2)), Self.file("Net.txt", Self.story(3))]) {
            $0.land = { plan, _, _, _ in
                Self.all(plan) { $0.title == "Bell" ? .made(id: "a") : $0.title == "Gull" ? .failed("The disk is full.") : .notMade }
            }
        }
        model.setName("Tides")
        model.startImport()
        await wait("the end") { model.phase == .done }
        XCTAssertEqual(model.summary?.parts.map(\.id), ["Could not be imported (1)", "Not imported yet (1)", "Imported (1)"])
        XCTAssertEqual(model.summary?.headline.contains("1 text could not be imported."), true)
        XCTAssertEqual(ImportCompareView.differing(0), "no paragraph differs")
    }

    func test_theHeadlineSaysWhatIsMadeAndWhere() async {
        let model = await read([Self.file("Bell.txt", Self.story(1)), Self.file("Gull.txt", Self.story(2)), Self.file("Notes.txt", Self.story(3))])
        model.setName("Tides")
        model.setDestination(.research, for: [model.plan.rows[2].id])
        await settled(model)
        XCTAssertEqual(model.shown.intent, "Makes a new Collection, “Tides”, with 2 pieces and 1 research note.")
        let one = await read([Self.file("The Net.txt", Self.story(1))])
        XCTAssertEqual(one.shown.intent, "Makes a new Short Story, “The Net”.")
        let into = await read([Self.file("The Net.txt", Self.story(1))], into: project("Harbour", .novel))
        XCTAssertEqual(into.shown.intent, "Adds 1 chapter to “Harbour”.")
    }

    func test_draftsAreToldBothWaysRoundAndTruly() {
        XCTAssertEqual(ImportWords.draft(of: "“X”", here: 0.95, there: 0.3), "Another draft of “X”. Nearly all of this is in that one, and some of that one is in this.")
        XCTAssertEqual(ImportWords.draft(of: "“X”", here: 0.7, there: 0.65), "Another draft of “X”. Most of each is in the other.")
        XCTAssertEqual(ImportWords.draft(of: "“X”", here: 1, there: 1),
                       "Another draft of “X”. They share every passage, but the order, the repeats or the punctuation differ.")
        XCTAssertEqual(ImportWords.draft(of: "“X”", here: 0.998, there: 0.998).contains("every"), false)
        XCTAssertEqual(ImportWords.sameWords(as: "“X”", here: [.emphasis, .layout], there: [.layout, .comments]),
                       "The same words as “X”, but their headings, lists or breaks differ, only this one has bold or italics and only the other has comments.")
    }

    func test_oneTextInAProjectOfItsOwnHasOneName() async {
        let model = await read([Self.file("The Net.txt", Self.story(1))])
        XCTAssertTrue(model.nameIsTheTexts)
        model.setName("The Bell")
        XCTAssertEqual(model.plan.rows[0].title, "The Bell")
        XCTAssertEqual(model.shown.intent, "Makes a new Short Story, “The Bell”.")
        let two = await read([Self.file("Bell.txt", Self.story(1)), Self.file("Gull.txt", Self.story(2))])
        two.setName("Tides")
        XCTAssertEqual(two.plan.rows.map(\.title), ["Bell", "Gull"])
    }

    func test_twoOfOneNameAreToldApart() async {
        let model = await read([Self.file("Bell.txt", Self.story(1)), Self.file("Bell.txt", Self.story(2) + " More."), Self.file("Bell.txt", Self.story(1) + " Oh.")])
        let details = model.plan.rows.compactMap { model.shown.rows[$0.id]?.detail }
        XCTAssertEqual(Set(details).count, 3, "\(details)")
    }

    func test_everyLossHasASentenceAndChangesUndoneAreNotTooMany() {
        for kind in ImportLoss.Kind.allCases {
            for loss in [ImportLoss(kind: kind, count: 1), ImportLoss(kind: kind, count: 3, words: 12)] {
                for inScript in [false, true] {
                    let said = loss.sentence(inScript: inScript)
                    XCTAssertTrue(said.hasSuffix(".") && !said.contains("!"), said)
                }
            }
        }
        XCTAssertEqual(ImportLoss(kind: .formatting, count: 9).weight, .quiet)
        XCTAssertEqual(ImportLoss(kind: .textBoxes, count: 2, words: 30).sentence(), "2 text boxes left out (30 words).")
        XCTAssertEqual(ImportLoss(kind: .textBoxes, count: 2, words: 30).weight, .words)
        XCTAssertFalse(ImportLoss(kind: .changes, count: 40).sentence().contains("many"))
    }
}
