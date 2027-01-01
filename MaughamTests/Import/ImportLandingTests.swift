import SwiftUI
import XCTest
@testable import MaughamCore
@testable import Maugham

/// Rows landing as pieces and notes in real projects, in a folder of the test's own.
@MainActor
final class ImportLandingTests: XCTestCase {

    private var identities: LocalIdentities!
    private var root: URL!
    private var sessions: ProjectSessionRegistry!
    /// Where these tests' new projects go, and what stands in for the Trash.
    private var folder: URL!
    private var trash: URL!

    override func setUp() async throws {
        root = TestTemp.root.appendingPathComponent("landing-\(UUID().uuidString)")
        folder = root.appendingPathComponent("Books")
        trash = root.appendingPathComponent("Trash")
        for url in [folder!, trash!] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(fileURL: root.appendingPathComponent("op-log-state.json"))
        sessions = ProjectSessionRegistry()
    }

    override func tearDown() async throws {
        XCTAssertEqual(sessions.openCount, 0, "every borrowed session was given back")
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)! {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - What is written is what is kept

    /// Texts that something between the writer and the op log could change.
    static let awkward: [(name: String, text: String)] = [
        ("one line", "Only this."),
        ("empty", ""),
        ("blank lines", "One.\n\n\n\nTwo.\n\n \n\nThree."),
        ("spaces at the ends", "   One.   \n\nTwo.  \n\n    Three.   "),
        ("tabs at the ends", "\tOne.\t\n\n\tTwo.\t"),
        ("line ends", "One.\r\n\r\nTwo.\r\rThree.\n\nFour."),
        ("separators", "One.\u{2028}Two.\u{2029}Three.\u{85}Four.\u{0B}Five."),
        ("a page break", "One.\n\u{0C}\nTwo.\u{0C}Three.\n\n\u{0C}Four."),
        ("a paragraph's anchor", "<!-- ¶ab12 -->\n\nOne.\n\n<!-- ¶ab12 -->\n\nTwo.\n<!--¶cd34-->\nThree."),
        ("an anchor alone", "<!-- ¶ab12 -->"),
        ("a task's anchor", "A bell [[todo: ring it]] <!--t-abc234--> rang.\n\n<!--t-abc234-->"),
        ("an anchor made by taking one out", "<!--t-ab<!--t-abc234-->c234--> One."),
        ("comments", "One <!-- not an anchor --> two.\n\n<!-- TODO -->\n\n<!-- ¶toolong -->"),
        ("odd spaces", "\u{A0}One.\u{A0}\n\n\u{3000}Two.\u{2003}\n\n\u{FEFF}Three."),
        ("marks composed two ways", "Cafe\u{301}.\n\nCaf\u{E9}. \u{1F469}\u{200D}\u{1F692}"),
        ("a script", "Title: The Net\nAuthor: Mara\n\nINT. BOATHOUSE - DAY\n\nMara mends a net.\n\nMARA\nIt’s late.\n  \nVery late.\n\nJONAH\nNo.\n\nEXT. PIER - NIGHT\n\n!A bell.  "),
        ("an indented script", "\n   INT. BOATHOUSE - DAY\n\n        MARA\n    It’s late.\n\n  CUT TO:  "),
        ("long", String(repeating: "The tide went out past the bell. ", count: 9_000)),
        ("many paragraphs", (0..<900).map { "Wave \($0)." }.joined(separator: "\n\n")),
    ]

    private func source(_ name: String, _ text: String) -> ImportFile {
        ImportFile(name: name, modified: nil, data: Data(text.utf8), topLevel: URL(fileURLWithPath: "/x/\(name)"))
    }

    func test_whatIsWrittenIsWhatADocumentKeeps() throws {
        for (name, text) in Self.awkward {
            for ext in ["txt", "md", "fountain"] {
                for form in [ImportPlan.Form.prose, .script] {
                    var plan = ImportPlan()
                    plan.add(try ImportedFile(reading: source("a.\(ext)", text)))
                    plan.setKind(.kind(.collection))
                    plan.setForm(form, for: plan.rows.map(\.id))
                    for row in plan.rows {
                        let context = "\(name), .\(ext), \(form)"
                        let kept = ParagraphParser.parse(row.written.text, preservesHeldBlankLines: form == .script)
                        XCTAssertEqual(kept.map(\.text), row.written.paragraphs, context)
                        let render = kept.map(\.text).joined(separator: "\n\n")
                        XCTAssertEqual(Array(MarkdownDisplayFilter.stripAnchors(render).unicodeScalars), Array(row.written.text.unicodeScalars), context)
                    }
                }
            }
        }
    }

    // MARK: - What the tests ask

    private var doors: ImportLanding.Doors {
        var doors = ImportLanding.Doors()
        doors.trash = { [trash] url in try FileManager.default.moveItem(at: url, to: trash!.appendingPathComponent(url.lastPathComponent)) }
        return doors
    }

    private func land(
        _ plan: ImportPlan, after earlier: ImportLanding.Report? = nil, doors: ImportLanding.Doors? = nil,
        progress: @escaping @MainActor (ImportLanding.Progress) -> Void = { _ in }
    ) async -> ImportLanding.Report {
        await ImportLanding.land(plan, newProjectIn: folder, sessions: sessions, after: earlier, doors: doors ?? self.doors,
                                 now: Date(timeIntervalSince1970: 1_797_811_200), progress: progress)
    }

    private func made(_ kind: NewProjectChoice, _ name: String = "Harbour") async throws -> ImportProject {
        let url = try await kind.create(named: name, in: folder, shape: .sections)
        let store = try await ProjectStore.load(from: url)
        return ImportProject(id: ProjectSessionRegistry.key(for: url), name: name, type: store.manifest.type, titles: [], refusal: nil)
    }

    private func plan(_ texts: [(String, String)], into project: ImportProject? = nil) throws -> ImportPlan {
        var plan = ImportPlan(into: project)
        for (name, text) in texts { plan.add(try ImportedFile(reading: source(name, text))) }
        return plan
    }

    private func url(_ project: ImportProject) -> URL { URL(fileURLWithPath: project.id) }

    /// The manifest on disk.
    private func manifest(_ url: URL) throws -> ProjectManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ProjectManifest.self, from: Data(contentsOf: url.appendingPathComponent(ProjectManifest.fileName)))
    }

    private func pieces(_ url: URL) throws -> [StructureItem] { TreeWalk.leaves(in: try manifest(url).structure) }

    private func derived(_ item: StructureItem, _ url: URL) throws -> String {
        try DerivedManuscriptCache().displayText(forDocId: item.id, in: url)
    }

    private func id(_ report: ImportLanding.Report, _ n: Int) throws -> String {
        guard case .made(let id) = report.rows[n].outcome else { throw XCTSkip("premise: row \(n) was made, not \(report.rows[n].outcome)") }
        return id
    }

    /// Every file under `url` a writer could look for, and its bytes; and which op logs there are.
    private func contents(_ url: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let url = url.resolvingSymlinksInPath()
        for case let file as URL in FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey])! {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let path = String(file.resolvingSymlinksInPath().path.dropFirst(url.path.count))
            if path.hasPrefix("/.maugham/ops/") { out[path] = Data() } else if !path.hasPrefix("/.maugham/") { out[path] = try Data(contentsOf: file) }
        }
        return out
    }

    private func setWritable(_ writable: Bool, _ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: writable ? 0o755 : 0o555], ofItemAtPath: url.path)
    }

    // MARK: - Pieces

    func test_eachPieceIsKeptExactlyAndIsTheAuthors() async throws {
        let project = try await made(.kind(.collection))
        var plan = ImportPlan(into: project)
        for (n, (_, text)) in Self.awkward.enumerated() {
            for ext in ["txt", "md", "fountain"] { plan.add(try ImportedFile(reading: source("Piece \(n) \(ext).\(ext)", text))) }
        }
        plan.setDestination(.manuscript, for: plan.rows.map(\.id))
        let report = await land(plan)
        XCTAssertNil(report.refusal)
        XCTAssertEqual(report.rows.filter { !$0.isMade }.map { "\($0.title): \($0.outcome)" }, [])

        let pieces = try pieces(url(project))
        XCTAssertEqual(pieces.map(\.id), try report.rows.indices.map { try id(report, $0) }, "in the sheet's order")
        for (row, piece) in zip(plan.rows, pieces) {
            XCTAssertEqual(Array(try derived(piece, url(project)).utf8), Array(row.written.text.utf8), row.title)
            let file = url(project).appendingPathComponent(try XCTUnwrap(piece.path))
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .newlines).utf8.count, row.written.text.utf8.count, "\(row.title): its file is the clean text")
            XCTAssertEqual(DocumentFormat.ofManuscript(path: piece.path).isScreenplay, row.form == .script, row.title)
            let logs = OpLogStore.opLogFileURLs(forDocId: piece.id, in: url(project))
            let author = try OpLogStore.opLogFileURL(forDocId: piece.id, deviceSlug: identities.author.slug, in: url(project))
            XCTAssertEqual(logs.map(\.lastPathComponent), row.written.text.isEmpty ? [] : [author.lastPathComponent], row.title)
            for log in logs {
                let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
                XCTAssertTrue(OpLogChain.isSealLine(Data(try XCTUnwrap(lines.last).utf8)), "\(row.title): sealed")
            }
        }
    }

    func test_piecesGoAtTheEndAndNothingThereChanges() async throws {
        let project = try await made(.kind(.novel))
        let first = try await land(plan([("The Bell.txt", "Old words.")], into: project))
        XCTAssertEqual(first.rows.map(\.isMade), [true])
        let before = try contents(url(project)), old = try pieces(url(project))

        let report = try await land(plan([("The Net.txt", "One."), ("The Bell.txt", "Two."), ("The Oar.md", "Three.")], into: project))
        XCTAssertEqual(try pieces(url(project)).map(\.title).suffix(3), ["The Net", "The Bell", "The Oar"])
        XCTAssertEqual(try pieces(url(project)).prefix(old.count).map(\.id), old.map(\.id))
        XCTAssertEqual(report.rows.map(\.project), [project.id, project.id, project.id])
        let after = try contents(url(project))
        for (path, data) in before where !path.hasSuffix(ProjectManifest.fileName) { XCTAssertEqual(after[path], data, path) }
    }

    func test_aTitleThatIsTakenIsStepped() async throws {
        let project = try await made(.kind(.collection))
        let report = try await land(plan([("The Bell.txt", "One."), ("The Bell.md", "Two.")], into: project))
        XCTAssertEqual(report.rows.map(\.title), ["The Bell", "The Bell 2"])
        XCTAssertEqual(try pieces(url(project)).map(\.title), ["The Bell", "The Bell 2"])
    }

    func test_noNameBecomesAPath() async throws {
        let project = try await made(.kind(.collection))
        var plan = try plan([("a.txt", "One."), ("b.txt", "Two.")], into: project)
        plan.rename(plan.rows[0].id, "../../../out")
        plan.rename(plan.rows[1].id, "/" + String(repeating: "long ", count: 200))
        plan.setDestination(.research, for: [plan.rows[1].id])
        let report = await land(plan)
        XCTAssertEqual(report.rows.map(\.isMade), [true, true])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted().filter { !$0.hasPrefix("op-log") }, ["Books", "Trash"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Harbour"])

        for (typed, name) in [("../out", "-out"), ("a/b:c", "a-b-c"), ("..", ""), (" .hidden ", "hidden"), ("One\nTwo\u{0}", "One-Two"),
                              (String(repeating: "é", count: 300), String(repeating: "é", count: 100))] {
            XCTAssertEqual(ImportLanding.folderName(typed), name)
        }
    }

    // MARK: - A new project

    func test_aNewProjectHoldsItsPiecesAndNoEmptyOne() async throws {
        for (n, kind) in NewProjectChoice.all.enumerated() {
            for count in kind == .kind(.screenplay) ? [1] : [1, 3] {
                var plan = try plan((0..<count).map { ("Part \($0).txt", "Words of \($0).\n\nMore.") })
                plan.setKind(kind)
                plan.setName("Book \(n) \(count)")
                let report = await land(plan)
                XCTAssertNil(report.refusal)
                let url = try XCTUnwrap(report.newProject, "\(kind): \(report.rows.map(\.outcome))")
                XCTAssertEqual(url.lastPathComponent, "Book \(n) \(count)")
                let pieces = try pieces(url)
                XCTAssertEqual(pieces.map(\.title), (0..<count).map { "Part \($0)" }, "\(kind)")
                XCTAssertEqual(try pieces.map { try derived($0, url) }, plan.rows.map(\.written.text), "\(kind)")
                XCTAssertEqual(report.rows.map(\.project), Array(repeating: ProjectSessionRegistry.key(for: url), count: count))
            }
        }
    }

    /// A folder is a project as soon as its manifest is there, and another
    /// window can be given it then. It gets the project once the import is
    /// over: every piece landed, or nothing where one failed and the folder
    /// went to the Trash, with whatever had been typed in it. Disable
    /// experiment: drop `reserve` and it opens the project part-made.
    func test_nobodyElseOpensANewProjectUntilItIsWholeOrGone() async throws {
        for failing in [false, true] {
            var plan = try plan([("One.txt", "One."), ("Two.txt", "Two."), ("Three.txt", "Three.")])
            plan.setName("Book \(failing)")
            let place = folder.appendingPathComponent("Book \(failing)")
            let manifest = place.appendingPathComponent(ProjectManifest.fileName)
            var importing = true, askedWhileImporting = false
            var opened: [String]?
            let window = Task { @MainActor in
                while !FileManager.default.fileExists(atPath: manifest.path), importing { await Task.yield() }
                askedWhileImporting = importing
                let lease = try await self.sessions.acquire(place, as: .reader) { try await ProjectSession.open(url: place) }
                opened = TreeWalk.leaves(in: lease.session.projectStore.manifest.structure).map(\.title)
                XCTAssertFalse(importing, "it was opened under the import")
                await self.sessions.release(lease)
            }
            let report = await land(plan) { step in
                if failing, step.title == "Two" { self.setWritable(false, place.appendingPathComponent(".maugham/ops")) }
            }
            importing = false
            _ = await window.result

            XCTAssertTrue(askedWhileImporting, "premise")
            XCTAssertEqual(report.newProject == nil, failing)
            XCTAssertEqual(opened, failing ? nil : ["One", "Two", "Three"])
            XCTAssertEqual(FileManager.default.fileExists(atPath: place.path), !failing)
        }
    }

    func test_aFailedPieceSendsTheWholeNewProjectToTheTrash() async throws {
        for failing in [0, 1] {
            var plan = try plan([("One.txt", "One."), ("Two.txt", "Two."), ("Three.txt", "Three.")])
            plan.setName("Book \(failing)")
            let place = folder.appendingPathComponent("Book \(failing)")
            let report = await land(plan) { step in
                if step.title == ["One", "Two"][failing] { self.setWritable(false, place.appendingPathComponent(".maugham/ops")) }
            }
            XCTAssertNil(report.newProject)
            XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("Book \(failing)").path))
            for row in report.rows {
                guard case .failed(let said) = row.outcome else { return XCTFail("\(row)") }
                XCTAssertTrue(said.hasPrefix("The new project was not made, because one part of it failed. “\(["One", "Two"][failing])”: "), said)
                XCTAssertTrue(said.hasSuffix(" What there was of the project is in the Trash."), said)
            }
            XCTAssertEqual(sessions.openCount, 0)

            // And once whatever was wrong is put right, all of it is made.
            let again = await land(plan, after: report)
            XCTAssertEqual(try pieces(try XCTUnwrap(again.newProject)).map(\.title), ["One", "Two", "Three"])
        }
    }

    func test_aProjectThatCannotBeTrashedIsSaidToBeThere() async throws {
        let plan = try plan([("One.txt", "One.")])
        var doors = doors
        doors.trash = { _ in throw CocoaError(.fileWriteNoPermission) }
        let report = await land(plan, doors: doors) { _ in
            self.setWritable(false, self.folder.appendingPathComponent("One/.maugham/ops"))
        }
        guard case .failed(let said) = report.rows[0].outcome else { return XCTFail("\(report)") }
        XCTAssertTrue(said.hasSuffix("could not be put in the Trash, and is at \(folder.appendingPathComponent("One").path)."), said)
    }

    func test_aFolderAlreadyThereIsLeftAlone() async throws {
        let there = folder.appendingPathComponent("One")
        try FileManager.default.createDirectory(at: there, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: there.appendingPathComponent("a.txt"))
        let report = try await land(plan([("One.txt", "One.")]))
        XCTAssertEqual(report.refusal, "There is a folder called “One” in “\(folder.lastPathComponent)” already. Give the new project another name, or choose another place for it.")
        XCTAssertEqual(report.rows[0].outcome, .notMade)
        XCTAssertEqual(try contents(there), ["/a.txt": Data("mine".utf8)])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [])
    }

    /// Disable experiment (the folder not looked for first): "One" went into the
    /// open project, and the rest could never follow.
    func test_aFolderAlreadyThereStopsWhatGoesElsewhereToo() async throws {
        let harbour = try await made(.kind(.collection), "Harbour")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Two"), withIntermediateDirectories: true)
        var plan = try plan([("One.txt", "One."), ("Two.txt", "Two.")])
        plan.send(plan.rows[0].id, to: harbour)
        let before = try contents(url(harbour))
        let report = await land(plan)
        XCTAssertNotNil(report.refusal)
        XCTAssertEqual(report.rows.map(\.outcome), [.notMade, .notMade])
        XCTAssertEqual(try contents(url(harbour)), before)
    }

    func test_aNewProjectThatFailsDoesNotStopTheOpenOne() async throws {
        let project = try await made(.kind(.collection))
        var plan = try plan([("One.txt", "One."), ("Two.txt", "Two.")])
        plan.send(plan.rows[0].id, to: project)
        let report = await land(plan) { _ in self.setWritable(false, self.folder.appendingPathComponent("Two/.maugham/ops")) }
        XCTAssertEqual(report.rows.map(\.isMade), [true, false])
        XCTAssertEqual(try pieces(url(project)).map(\.title), ["One"])
    }

    // MARK: - Refusals

    func test_nothingIsWrittenAnywhereWhenOneProjectRefuses() async throws {
        let one = try await made(.kind(.collection), "Harbour"), two = try await made(.kind(.novel), "Quay")
        for project in [one, two] { await sessions.release(try await sessions.acquire(url(project), as: .reader) { try await ProjectSession.open(url: self.url(project)) }) }
        var plan = try plan([("One.txt", "One."), ("Two.txt", "Two."), ("Three.txt", "Three.")])
        plan.send(plan.rows[0].id, to: one)
        plan.send(plan.rows[1].id, to: two)
        plan.setName("New")
        let before = try [contents(url(one)), contents(url(two))]
        var asked: [String] = []
        var doors = doors
        doors.admits = { store in
            asked.append(store.manifest.title)
            return store.manifest.title != "Quay"
        }
        let report = await land(plan, doors: doors)
        XCTAssertEqual(report.refusal, "Nothing was imported into “Quay”. \(StartAPieceDoor.refusal)")
        XCTAssertEqual(report.rows.map(\.outcome), [.notMade, .notMade, .notMade])
        XCTAssertEqual(asked, ["Harbour", "Quay"])
        XCTAssertEqual(try [contents(url(one)), contents(url(two))], before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["Harbour", "Quay"])
        XCTAssertEqual(sessions.openCount, 0)
    }

    /// Made a reviewer on another Mac halfway: one sentence, not a failure each
    /// (#175 I7).
    func test_aProjectThatRefusesHalfwayKeepsWhatLandedAndStopsTheRest() async throws {
        let one = try await made(.kind(.collection), "Harbour"), two = try await made(.kind(.novel), "Quay")
        var plan = try plan([("One.txt", "One."), ("Two.txt", "Two."), ("Three.txt", "Three."), ("Four.txt", "Four.")], into: one)
        plan.setDestination(.research, for: [plan.rows[2].id])
        plan.send(plan.rows[3].id, to: two)
        var admitted = true
        var doors = doors
        doors.admits = { $0.manifest.title == "Quay" || admitted }
        let report = await land(plan, doors: doors) { if $0.title == "One" { admitted = false } }
        XCTAssertEqual(report.rows.map(\.isMade), [true, false, false, true])
        XCTAssertEqual(report.rows[1...2].map(\.outcome), [.notMade, .notMade])
        XCTAssertEqual(report.refusal, "The rest was not imported into “Harbour”. \(StartAPieceDoor.refusal)")
        XCTAssertEqual(try pieces(url(one)).map(\.title), ["One"])
        XCTAssertTrue(report.leavesSomething)
        XCTAssertTrue(ImportSummary(report, plan, ImportShown(plan, ImportDuplicates(), .init())).headline.hasSuffix(" 2 texts are still to come, because the import was stopped."))

        admitted = true
        let again = await land(plan, after: report, doors: doors)
        XCTAssertNil(again.refusal)
        XCTAssertEqual(again.rows.map(\.isMade), [true, true, true, true])
    }

    func test_aPlanThatCannotBeImportedIsRefusedHereToo() async throws {
        var plan = try plan([("One.txt", "One.")])
        plan.setName("..")
        let unnamed = await land(plan)
        XCTAssertEqual(unnamed.refusal, "The new project needs a name.")
        plan.setDestination(.leaveOut, for: plan.rows.map(\.id))
        let nothing = await land(plan)
        XCTAssertNil(nothing.newProject)
        XCTAssertEqual(nothing.rows.map(\.outcome), [.leftOut])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func test_aProjectThatWillNotOpenRefuses() async throws {
        let gone = ImportProject(id: folder.appendingPathComponent("Gone").path, name: "Gone", type: .collection, titles: [], refusal: nil)
        let project = try await made(.kind(.collection))
        var plan = try plan([("One.txt", "One."), ("Two.txt", "Two.")], into: project)
        plan.send(plan.rows[1].id, to: gone)
        let report = await land(plan)
        XCTAssertTrue(try XCTUnwrap(report.refusal).hasPrefix("“Gone” could not be opened. "))
        XCTAssertEqual(try pieces(url(project)).count, 0)
    }

    // MARK: - Failures in an open project

    func test_aFailedPieceIsTakenBackAndTheRestGoOn() async throws {
        let project = try await made(.kind(.collection))
        let ops = url(project).appendingPathComponent(".maugham/ops")
        let plan = try plan([("One.txt", "One."), ("Two.txt", "Two."), ("Three.txt", "Three.")], into: project)
        let report = await land(plan) { self.setWritable($0.title != "Two", ops) }
        XCTAssertEqual(report.rows.map(\.isMade), [true, false, true])
        XCTAssertEqual(try pieces(url(project)).map(\.title), ["One", "Three"])
        XCTAssertTrue(report.leavesSomething)
        let group = try XCTUnwrap(report.originals[project.id]?.group)
        XCTAssertEqual(try manifest(url(project)).research.map(\.id), [group])

        let again = await land(plan, after: report)
        XCTAssertEqual(again.rows.map(\.isMade), [true, true, true])
        XCTAssertEqual(try [0, 2].map { try id(again, $0) }, try [0, 2].map { try id(report, $0) })
        XCTAssertEqual(try pieces(url(project)).map(\.title), ["One", "Three", "Two"])
        XCTAssertFalse(again.leavesSomething)
        let research = try manifest(url(project)).research
        XCTAssertEqual(research.map(\.id), [group], "one group")
        XCTAssertEqual(research[0].children?.map(\.title).sorted(), ["One", "Three", "Two"], "each original once")
        XCTAssertEqual(try pieces(url(project)).map(\.linkedResearchIds?.count), [1, 1, 1])
    }

    func test_aPieceThatCannotBeTakenBackIsSaidToBeThere() async throws {
        let project = try await made(.kind(.collection))
        let plan = try plan([("One.txt", "One.")], into: project)
        try Data().write(to: url(project).appendingPathComponent(".trash"))
        let report = await land(plan) { _ in self.setWritable(false, self.url(project).appendingPathComponent(".maugham/ops")) }
        guard case .failed(let said) = report.rows[0].outcome else { return XCTFail("\(report)") }
        XCTAssertTrue(said.hasSuffix(". What there is of it is still in the project."), said)
        XCTAssertEqual(try pieces(url(project)).map(\.title), ["One"])
        XCTAssertFalse(report.leavesSomething, "making it again would make a second")
        setWritable(true, url(project).appendingPathComponent(".maugham/ops"))
        let again = await land(plan, after: report)
        XCTAssertEqual(again.rows, report.rows, "and what is said of it stands")
        XCTAssertEqual(try pieces(url(project)).map(\.title), ["One"])

        // Sent elsewhere since, it is another.
        let other = try await made(.kind(.collection), "Tides")
        var elsewhere = plan
        elsewhere.send(plan.rows[0].id, to: other)
        let there = await land(elsewhere, after: report)
        XCTAssertEqual(there.rows.map(\.isMade), [true])
        var asNote = plan
        asNote.setDestination(.research, for: plan.rows.map(\.id))
        let note = await land(asNote, after: report)
        XCTAssertEqual(note.rows.map(\.isMade), [true])
        XCTAssertEqual(try pieces(url(project)).map(\.title), ["One"])
    }

    func test_aManifestThatCannotBeSavedLeavesNoPiece() async throws {
        let project = try await made(.kind(.collection))
        let plan = try plan([("One.txt", "One."), ("Two.txt", "Two."), ("Three.txt", "Three.")], into: project)
        let report = await land(plan) { self.setWritable($0.title != "Two", self.url(project)) }
        XCTAssertEqual(report.rows.map(\.isMade), [true, false, true], "\(report.rows.map(\.outcome))")
        XCTAssertEqual(try pieces(url(project)).map(\.title), ["One", "Three"])
        XCTAssertEqual(try contents(url(project)).keys.filter { $0.hasPrefix("/pieces/") }.sorted(),
                       ["/pieces/01-one/one.md", "/pieces/02-three/three.md"], "nor a file no row names")
    }

    // MARK: - Cancelling

    func test_cancellingLeavesWholePiecesAndARetryGoesOnWithTheSameProject() async throws {
        var plan = try plan([("Notes.txt", "Notes."), ("One.txt", "One."), ("Two.txt", "Two."), ("Three.txt", "Three.")])
        plan.setKind(.kind(.novel))
        plan.setName("Book")
        plan.setDestination(.research, for: [plan.rows[0].id])
        var work: Task<ImportLanding.Report, Never>?
        work = Task { await self.land(plan) { if $0.title == "Notes" { work?.cancel() } } }
        let report = await work!.value
        XCTAssertEqual(report.rows.map(\.isMade), [true, true, false, false])
        XCTAssertEqual(report.rows.suffix(2).map(\.outcome), [.notMade, .notMade])
        let url = try XCTUnwrap(report.newProject)
        XCTAssertEqual(try pieces(url).map(\.title), ["One"])
        XCTAssertEqual(try derived(try pieces(url)[0], url), "One.")

        let again = await land(plan, after: report)
        XCTAssertEqual(again.newProject, url)
        XCTAssertEqual(try pieces(url).map(\.title), ["One", "Two", "Three"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Book"])
        XCTAssertEqual(try manifest(url).research.filter { $0.type == .group }.count, 1)
    }

    /// Titles that make one file name, past the ninety-ninth chapter: the whole
    /// new project went to the Trash.
    func test_moreThanAHundredChaptersOfOneFileName() async throws {
        let texts = (0..<105).map { ("浜の話\(String(UnicodeScalar(0x4E00 + $0)!)).txt", "Text \($0).") }
        var plan = try plan(texts)
        plan.setKind(.kind(.novel))
        plan.setName("Shore")
        plan.keepsOriginals = false
        let report = await land(plan)
        XCTAssertEqual(report.rows.filter(\.isMade).count, 105, "\(report.rows.first?.outcome as Any)")
        let made = try XCTUnwrap(report.newProject)
        XCTAssertEqual(try pieces(made).map(\.title), plan.rows.map(\.title))
        XCTAssertEqual(Set(try pieces(made).map(\.path)).count, 105)
        XCTAssertEqual(try derived(try pieces(made)[104], made), "Text 104.")
    }

    func test_quittingStopsItBetweenPieces() async throws {
        let project = try await made(.kind(.collection))
        let plan = try plan([("One.txt", "One."), ("Two.txt", "Two.")], into: project)
        var quitting = false
        sessions.isQuitting = { quitting }
        let report = await land(plan) { _ in quitting = true }
        XCTAssertEqual(report.rows.map(\.isMade), [true, false])
        XCTAssertEqual(report.rows[1].outcome, .notMade)
        let refused = await land(plan, after: report)
        XCTAssertEqual(refused.refusal, "Nothing was imported, because Maugham is quitting.")
        XCTAssertEqual(refused.rows.map(\.isMade), [true, false])
        XCTAssertEqual(try pieces(url(project)).map(\.title), ["One"])
        XCTAssertEqual(try manifest(url(project)).research, [], "nor is time spent on the original")
    }

    // MARK: - A project changed on another Mac meanwhile

    /// What the writer's other Mac sends may hold none of the new pieces.
    func test_aPieceThatIsNoLongerThereIsNotToldAsMade() async throws {
        let project = try await made(.kind(.collection))
        let plan = try plan([("One.txt", "One."), ("Two.txt", "Two."), ("Three.txt", "Three.")], into: project)
        let report = await land(plan) { step in
            guard step.title == "Three", let store = self.sessions.session(for: self.url(project))?.projectStore else { return }
            store.manifest.structure.removeAll { $0.title == "One" }
            store.manifest.research = []
        }
        XCTAssertEqual(report.rows.map(\.isMade), [false, true, true])
        XCTAssertEqual(report.rows[0].outcome, .failed("It was added, but it is not in the project now. The project may have been changed on another Mac meanwhile."))
        XCTAssertEqual(report.originals[project.id]?.problems,
                       ["The original of “One.txt” was added, but it is not in Research now. Nor was that of 1 other file."])
        let again = await land(plan, after: report)
        XCTAssertEqual(again.rows.map(\.isMade), [true, true, true])
        XCTAssertEqual(try pieces(url(project)).map(\.title), ["Two", "Three", "One"])
        XCTAssertEqual(again.originals[project.id]?.problems, [])
        XCTAssertEqual(try pieces(url(project)).map(\.linkedResearchIds?.last), try [1, 2, 0].map { try XCTUnwrap(again.originals[project.id]?.filed[$0]) })
    }

    func test_progressIsToldByPiece() async throws {
        var steps: [ImportLanding.Progress] = []
        var plan = try plan([("One.txt", "One."), ("Two.txt", "Two.")])
        plan.setName("Book")
        _ = await land(plan) { steps.append($0) }
        XCTAssertEqual(steps, [.init(done: 0, total: 2, title: "One"), .init(done: 1, total: 2, title: "Two"), .init(done: 2, total: 2, title: nil)])
    }

    // MARK: - Pictures

    private func picture(_ side: Int, _ shade: CGFloat) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: shade, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:]))
    }

    private func enormous() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 15_000, height: 15_000, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        return try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:]))
    }

    private func illustrated(_ name: String, _ images: [Data]) -> ImportedFile {
        var document = ImportedDocument(paragraphs: [ImportedParagraph(runs: [ImportedRun(text: "Before.")])])
        for (n, data) in images.enumerated() {
            document.images.append(ImportedImage(id: "image\(n + 1)", data: data, fileExtension: "png"))
            // Shown twice over: it is still one picture.
            document.paragraphs += [ImportedParagraph(role: .image(id: "image\(n + 1)"), runs: [ImportedRun(text: "Picture \(n + 1)")]),
                                    ImportedParagraph(role: .image(id: "image\(n + 1)"))]
        }
        document.paragraphs.append(ImportedParagraph(runs: [ImportedRun(text: "After.")]))
        return ImportedFile(source(name, ""), document)
    }

    /// The paths the image lines of a text name.
    private func paths(_ text: String) -> [String] {
        text.components(separatedBy: "](").dropFirst().compactMap { $0.components(separatedBy: ")").first }
    }

    func test_picturesLandOnceEachWithThePieceTheyAreIn() async throws {
        let one = try picture(4, 0), two = try picture(5, 1)
        for kind in NewProjectChoice.all where kind != .kind(.screenplay) {
            var plan = ImportPlan()
            plan.add(illustrated("One.docx", [one, two]))
            plan.add(illustrated("Two.docx", [two]))
            plan.setKind(kind)
            plan.setName("Book of \(kind.name)")
            let report = await land(plan)
            let url = try XCTUnwrap(report.newProject, "\(report.rows)")
            XCTAssertEqual(report.rows.flatMap(\.problems), [])
            let figures = try manifest(url).figures ?? []
            XCTAssertEqual(figures.map(\.piece), [try id(report, 0), try id(report, 0), try id(report, 1)], "\(kind)")
            for (n, want) in [[one, one, two, two], [two, two]].enumerated() {
                let piece = try pieces(url)[n]
                let text = try derived(piece, url)
                XCTAssertTrue(text.hasPrefix("Before.") && text.hasSuffix("After."))
                let from = url.appendingPathComponent(try XCTUnwrap(piece.path)).deletingLastPathComponent()
                XCTAssertEqual(try paths(text).map { try Data(contentsOf: from.appendingPathComponent($0).standardizedFileURL) }, want, "\(kind)\n\(text)")
            }
        }
    }

    func test_aBrokenPictureIsToldAndThePieceStands() async throws {
        let good = try picture(4, 0), large = try enormous()
        for destination in [ImportPlan.Destination.manuscript, .research] {
            let project = try await made(.kind(.collection), "Book \(destination)")
            var plan = ImportPlan(into: project)
            plan.add(illustrated("One.docx", [Data("no picture".utf8), good, large, Data(good.prefix(40))]))
            plan.setDestination(destination, for: plan.rows.map(\.id))
            let report = await land(plan)
            XCTAssertEqual(report.rows.map(\.isMade), [true])
            XCTAssertEqual(report.rows[0].problems, [
                "Picture 1 was left out. It is damaged, or no picture.",
                "Picture 3 was left out. It is too large, at 15000 by 15000 pixels.",
                "Picture 4 was left out. It is damaged, or no picture.",
            ])
            let text: String
            if destination == .manuscript {
                text = try derived(try pieces(url(project))[0], url(project))
            } else {
                text = try String(contentsOf: url(project).appendingPathComponent(try XCTUnwrap(manifest(url(project)).research[0].path)), encoding: .utf8)
            }
            XCTAssertEqual(Set(paths(text)).count, 1, text)
            XCTAssertTrue(text.contains("Picture 1") && text.contains("Picture 3"), "a caption stays: \(text)")
        }
    }

    func test_thePicturesOfAFailedPieceGoWithIt() async throws {
        let project = try await made(.kind(.collection))
        var plan = ImportPlan(into: project)
        plan.add(illustrated("One.docx", [try picture(4, 0)]))
        ProjectStore.beforeFigureAppendForTesting = { _ in
            // Its picture is in; the piece's own log then has nowhere to go.
            DocumentStore.beforeCoordinatedWriteForTesting = { self.setWritable(false, self.url(project).appendingPathComponent(".maugham/ops")) }
        }
        defer {
            ProjectStore.beforeFigureAppendForTesting = nil
            DocumentStore.beforeCoordinatedWriteForTesting = nil
        }
        let report = await land(plan)
        XCTAssertEqual(report.rows.map(\.isMade), [false])
        XCTAssertEqual(try pieces(url(project)).count, 0)
        XCTAssertEqual(try manifest(url(project)).figures ?? [], [])
    }

    /// A figure of the whole book was sent to the Trash with them, and so was
    /// any made meanwhile that no piece in the binder owns (#175 I1).
    func test_noFigureButAFailedPiecesOwnGoesWithIt() async throws {
        let project = try await made(.kind(.collection))
        var plan = ImportPlan(into: project)
        plan.add(illustrated("One.docx", [try picture(4, 0)]))
        let whole = FigureRecord(id: "fig-00000001", name: "cashflow", kind: .table, piece: nil, path: "figures/cashflow.csv")
        let others = FigureRecord(id: "fig-00000002", name: "map", kind: .image, piece: "doc-elsewhere", path: "figures/map.png")
        ProjectStore.beforeFigureAppendForTesting = { _ in
            DocumentStore.beforeCoordinatedWriteForTesting = {
                DocumentStore.beforeCoordinatedWriteForTesting = nil
                self.sessions.session(for: self.url(project))?.projectStore.manifest.figures?.append(contentsOf: [whole, others])
                self.setWritable(false, self.url(project).appendingPathComponent(".maugham/ops"))
            }
        }
        defer {
            ProjectStore.beforeFigureAppendForTesting = nil
            DocumentStore.beforeCoordinatedWriteForTesting = nil
        }
        let report = await land(plan)
        XCTAssertEqual(report.rows.map(\.isMade), [false])
        XCTAssertEqual(try manifest(url(project)).figures ?? [], [whole, others])
    }

    // MARK: - Research

    func test_aNoteHoldsItsTextAndHasItsPicturesBesideIt() async throws {
        let project = try await made(.kind(.screenplay))
        let one = try picture(4, 0)
        var plan = ImportPlan(into: project)
        plan.add(illustrated("One.docx", [one]))
        plan.add(try ImportedFile(reading: source("Two.md", "A note.\n\n- and a list")))
        XCTAssertEqual(plan.rows.map(\.destination), [.research, .research])
        let before = try pieces(url(project))
        let report = await land(plan)
        XCTAssertEqual(report.rows.map(\.isMade), [true, true])
        let notes = try manifest(url(project)).research.filter { $0.type != .group }
        XCTAssertEqual(notes.map(\.id), [try id(report, 0), try id(report, 1)])
        let place = url(project).appendingPathComponent(try XCTUnwrap(notes[0].path))
        let text = try String(contentsOf: place, encoding: .utf8)
        XCTAssertEqual(try paths(text).map { try Data(contentsOf: place.deletingLastPathComponent().appendingPathComponent($0).standardizedFileURL) }, [one, one], text)
        XCTAssertEqual(Set(paths(text)).count, 1)
        XCTAssertEqual(try String(contentsOf: url(project).appendingPathComponent(try XCTUnwrap(notes[1].path)), encoding: .utf8), "A note.\n\n- and a list")
        XCTAssertEqual(try pieces(url(project)), before)
    }

    func test_aNoteWhoseTextWasNotSavedIsTakenBack() async throws {
        let project = try await made(.kind(.collection))
        let research = url(project).appendingPathComponent("research")
        var plan = ImportPlan(into: project)
        plan.add(illustrated("One.docx", [try picture(4, 0)]))
        plan.add(try ImportedFile(reading: source("Two.txt", "Two.")))
        plan.setDestination(.research, for: plan.rows.map(\.id))
        plan.keepsOriginals = false
        DocumentStore.beforeCoordinatedWriteForTesting = { self.setWritable(false, research) }
        ProjectStore.beforeTakingBackTheNoteForTesting = {
            self.setWritable(true, research)
            DocumentStore.beforeCoordinatedWriteForTesting = nil
        }
        defer {
            DocumentStore.beforeCoordinatedWriteForTesting = nil
            ProjectStore.beforeTakingBackTheNoteForTesting = nil
        }
        let report = await land(plan)
        XCTAssertEqual(report.rows.map(\.isMade), [false, true], "\(report.rows)")
        XCTAssertEqual(try manifest(url(project)).research.map(\.title), ["Two"])
        XCTAssertEqual(try contents(research).keys.sorted(), ["/two.md"])
    }

    // MARK: - The originals

    func test_theFilesAreKeptOncePerFileAndLinked() async throws {
        let project = try await made(.kind(.novel))
        let word = try WordFixture(WordFixture.p(WordFixture.r("Words."))).data()
        var plan = ImportPlan(into: project)
        plan.add(try ImportedFile(reading: ImportFile(name: "The Net.docx", modified: nil, data: word, topLevel: URL(fileURLWithPath: "/x/drive.zip"))))
        plan.add(try ImportedFile(reading: source("Chapters.txt", "Chapter One\n\nRain.\n\nChapter Two\n\nSnow.")))
        plan.add(try ImportedFile(reading: source("Script.fountain", "INT. PIER - DAY\n\nA bell.")))
        plan.add(try ImportedFile(reading: source("Out.txt", "Not wanted.")))
        plan.setDestination(.leaveOut, for: [plan.rows.last!.id])
        XCTAssertEqual(plan.rows.map(\.file), [0, 1, 1, 2, 3])
        let report = await land(plan)
        XCTAssertEqual(report.originals[project.id]?.problems, [])
        let research = try manifest(url(project)).research
        XCTAssertEqual(research.map(\.title), ["Imported files, \(Date(timeIntervalSince1970: 1_797_811_200).formatted(date: .long, time: .omitted))"])
        let kept = try XCTUnwrap(research.first?.children)
        XCTAssertEqual(kept.map(\.title), ["The Net", "Chapters", "Script"])
        XCTAssertEqual(try kept.map { try Data(contentsOf: url(project).appendingPathComponent(try XCTUnwrap($0.path))) },
                       plan.files.prefix(3).map(\.source.data))
        XCTAssertEqual(kept.compactMap(\.path).map { ($0 as NSString).pathExtension }, ["docx", "txt", "fountain"])
        let links = try pieces(url(project)).suffix(4).map { $0.linkedResearchIds ?? [] }
        XCTAssertEqual(links, [[kept[0].id], [kept[1].id], [kept[1].id], [kept[2].id]])
    }

    /// Undo is of what the writer did: what they typed, and what they deleted.
    func test_undoStraightAfterAnImportIntoAnOpenProjectLeavesWhatWasImported() async throws {
        let project = try await made(.kind(.collection))
        _ = await land(try plan([("The Bell.txt", "Old words."), ("The Oar.txt", "Oars.")], into: project))
        let lease = try await sessions.acquire(url(project), as: .reader) { try await ProjectSession.open(url: self.url(project)) }
        let store = lease.session.projectStore
        let old = try pieces(url(project))

        func editor(_ piece: StructureItem) async throws -> (harness: EditorIntegrationHarness, document: Document) {
            let path = try XCTUnwrap(piece.path)
            let document = try await Document.load(
                url: url(project).appendingPathComponent(path), device: identities.author.deviceId, session: "s", presenter: nil)
            // Its folder is removed with it, so it is given one of its own.
            let own = folder.appendingPathComponent("editor-\(piece.id)")
            return (EditorIntegrationHarness(mode: ProseMode(), initialText: document.displayText, projectURL: own, docPath: path,
                                             boundText: Binding(get: { document.displayText }, set: { document.setFullText($0) })), document)
        }
        let bell = try await editor(old[0])
        await bell.harness.typeString(" New.")
        XCTAssertEqual(bell.document.displayText, "Old words. New.", "premise")
        try await store.deleteStructureItem(id: old[1].id)

        let report = await land(try plan([("The Net.txt", "One.\n\nTwo.")], into: project))
        XCTAssertEqual(report.rows.map(\.isMade), [true])
        while let undo = bell.harness.textView.undoManager, undo.canUndo { undo.undo() }
        XCTAssertEqual(bell.document.displayText, "Old words.")
        _ = try await store.restoreLastDeletion()
        XCTAssertNil(store.lastDeletion)
        XCTAssertEqual(try pieces(url(project)).map(\.title).sorted(), ["The Bell", "The Net", "The Oar"])
        let net = try XCTUnwrap(pieces(url(project)).first { $0.title == "The Net" })
        XCTAssertEqual(try derived(net, url(project)), "One.\n\nTwo.")
        XCTAssertEqual(store.manifest.structure, try manifest(url(project)).structure)

        // The new piece opened: nothing of it can be undone but what is typed now.
        let new = try await editor(net)
        XCTAssertEqual(new.harness.textView.undoManager?.canUndo, false)
        await new.harness.typeString("!")
        XCTAssertEqual(new.document.displayText, "One.\n\nTwo.!", "premise")
        while let undo = new.harness.textView.undoManager, undo.canUndo { undo.undo() }
        XCTAssertEqual(new.document.displayText, "One.\n\nTwo.")
        await bell.document.close()
        await new.document.close()
        await sessions.release(lease)
        XCTAssertEqual(try derived(net, url(project)), "One.\n\nTwo.")
    }

    /// A script's notes are listed under it, on the words they were about.
    func test_aScriptWithNotesGoesToResearchWithThem() async throws {
        typealias X = FinalDraftXMLFixture
        let file = X(X.line("Scene Heading", "INT. BOATHOUSE - DAY") + X.line("Character", "MARA") + X.paragraph("Dialogue", X.text("It’s late.") + X.note("Too soon?"))
            + X.line("Action", "Rain."), rest: "<UnanchoredScriptNotes>\(X.note("Check the tide."))</UnanchoredScriptNotes>")
        let project = try await made(.kind(.collection))
        var plan = ImportPlan(into: project)
        plan.add(try ImportedFile(reading: ImportFile(name: "Net.fdx", modified: nil, data: file.data, topLevel: URL(fileURLWithPath: "/x/Net.fdx"))))
        plan.keepsOriginals = false
        plan.setDestination(.research, for: plan.rows.map(\.id))
        let report = await land(plan)
        XCTAssertEqual(report.rows.first?.problems, [])
        let made = try id(report, 0)
        let item = try XCTUnwrap(TreeWalk.find(id: made, in: manifest(url(project)).research))
        let text = try String(contentsOf: url(project).appendingPathComponent(XCTUnwrap(item.path)), encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "\n\n"), [
            "INT. BOATHOUSE - DAY", "MARA", "It’s late.", "Rain.", "---", "## Comments in the file",
            "**Unnamed (in the file):** Check the tide.", "> late.", "**Unnamed (in the file):** Too soon?",
        ])
        XCTAssertEqual(try pieces(url(project)).count, 0)
    }

    /// One script makes a Screenplay, whose scenes are there when it is opened again.
    func test_aFinalDraftScriptBecomesAScreenplay() async throws {
        var old = FinalDraftFixture(
            .init(.scene, "INT. BOATHOUSE - DAY"), .init(.character, "MARA"), .init(.dialogue, "It’s late."), .init(.scene, "THE FAR PIER"), .init(.action, "Rain."))
        old.titlePage = "The Long Net\rby\rAda Quill"
        typealias X = FinalDraftXMLFixture
        let xml = X(X.line("Scene Heading", "INT. BOATHOUSE - DAY") + X.line("Character", "MARA") + X.line("Dialogue", "It’s late.")
            + X.line("Scene Heading", "THE FAR PIER") + X.line("Action", "Rain."), titlePage: X.centred("The Long Net") + X.centred("by") + X.centred("Ada Quill"))
        for (name, data) in [("old.fdr", old.data()), ("new.fdx", xml.data)] {
            var plan = ImportPlan()
            plan.add(try ImportedFile(reading: ImportFile(name: name, modified: nil, data: data, topLevel: URL(fileURLWithPath: "/x/\(name)"))))
            XCTAssertEqual(plan.kind, .kind(.screenplay))
            XCTAssertEqual(plan.name, "The Long Net")
            plan.setName("Net \(name)")
            let report = await land(plan)
            let url = try XCTUnwrap(report.newProject, "\(report.rows.map(\.outcome))")
            let store = try await ProjectStore.load(from: url)
            XCTAssertEqual(store.manifest.type, .screenplay)
            let piece = try XCTUnwrap(pieces(url).first)
            XCTAssertEqual((try XCTUnwrap(piece.path) as NSString).pathExtension, DocumentFormat.fountain.fileExtension)
            XCTAssertEqual(try derived(piece, url), "Title: The Long Net\nCredit: by\nAuthor: Ada Quill\n\nINT. BOATHOUSE - DAY\n\nMARA\nIt’s late.\n\n.THE FAR PIER\n\nRain.")
            XCTAssertEqual(ScreenplayScriptSource.derive(store: store)?.lines.filter { $0.element == .sceneHeading }.map(\.content),
                           ["INT. BOATHOUSE - DAY", "THE FAR PIER"])
            let kept = try XCTUnwrap(store.manifest.research.first?.children?.first?.path)
            XCTAssertEqual((kept as NSString).pathExtension, (name as NSString).pathExtension)
            XCTAssertEqual(try Data(contentsOf: url.appendingPathComponent(kept)), data)
        }
    }

    /// So that Maugham dying costs the one piece it was at, and no other's.
    func test_eachFileIsKeptRightAfterItsPiece() async throws {
        let project = try await made(.kind(.collection))
        let plan = try plan([("One.txt", "One."), ("Two.txt", "Two.")], into: project)
        var there: [String]?
        _ = await land(plan) { step in
            guard step.title == "Two", let now = try? self.manifest(self.url(project)) else { return }
            there = now.research.first?.children?.map(\.title)
            XCTAssertEqual(now.structure.last?.linkedResearchIds, now.research.first?.children?.map(\.id))
        }
        XCTAssertEqual(there, ["One"])
    }

    func test_theFilesAreNotKeptWhenTheWriterSaysSo() async throws {
        let project = try await made(.kind(.novel))
        var plan = try plan([("One.txt", "One.")], into: project)
        plan.keepsOriginals = false
        let report = await land(plan)
        XCTAssertEqual(report.rows.map(\.isMade), [true])
        XCTAssertEqual(try manifest(url(project)).research, [])
    }

    func test_aFileThatCannotBeKeptUndoesNoPiece() async throws {
        let project = try await made(.kind(.novel))
        let plan = try plan([("One.txt", "One."), ("Two.txt", "Two."), ("Three.txt", "Three.")], into: project)
        setWritable(false, url(project).appendingPathComponent("research"))
        let report = await land(plan)
        XCTAssertEqual(report.rows.map(\.isMade), [true, true, true])
        XCTAssertEqual(try derived(try pieces(url(project)).last!, url(project)), "Three.")
        XCTAssertEqual(report.originals[project.id]?.problems.count, 1)
        XCTAssertTrue(try XCTUnwrap(report.originals[project.id]?.problems.first).hasSuffix(" Nor were those of 2 other files."), "the others are not tried")
        XCTAssertTrue(try XCTUnwrap(report.originals[project.id]?.problems.first).hasPrefix("The original of “One.txt” was not kept in Research. "))
        setWritable(true, url(project).appendingPathComponent("research"))
        let again = await land(plan, after: report)
        XCTAssertEqual(again.originals[project.id]?.problems, [], "a retry keeps it")
        XCTAssertEqual(try pieces(url(project)).suffix(3).map(\.linkedResearchIds?.count), [1, 1, 1])
        XCTAssertEqual(try manifest(url(project)).research.map { $0.children?.map(\.title) }, [["One", "Two", "Three"]])
    }
}
