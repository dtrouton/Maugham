import XCTest
import MaughamCore
@testable import Maugham

/// A publish prints the book as it stood when its source was made. The source
/// used to read the store, its manifest and its open documents whenever a
/// compiler asked, on whatever thread that compiler ran: a crash when the
/// writer's own use of the store met it, and a page of what they typed since.
///
/// Every test here changes the book between making the source and running the
/// door, so a door that reads the store again prints the change.
@MainActor
final class PublishReadsTheBookItWasHandedTests: XCTestCase {
    private var tmp: URL!, url: URL!
    private var store: ProjectStore!, documents: DocumentStore!, open: Document!
    private var stores: PublishingStores!
    private var closedID = "", openID = ""

    override func setUp() async throws {
        tmp = TestTemp.root.appendingPathComponent("PublishOnce-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        url = try await ProjectFactory.createNovelProject(named: "Harbour", in: tmp)
        store = try await ProjectStore.load(from: url)
        let first = try XCTUnwrap(ProjectStore.collectDocuments(in: store.manifest.structure).first)
        let path = try XCTUnwrap(first.path), folder = (path as NSString).deletingLastPathComponent
        let second = StructureItem(id: "doc-pier", title: "The Pier", type: .document, path: folder + "/pier.md")
        store.manifest.structure.append(second)
        try await store.saveManifest()
        (openID, closedID) = (first.id, second.id)
        for (path, text) in [(path, "Written before."), (folder + "/pier.md", "The pier was empty.")] {
            let file = url.appendingPathComponent(path)
            try text.write(to: file, atomically: true, encoding: .utf8)
            let document = try await Document.load(url: file, actor: .author, session: "once", presenter: nil)
            await document.close()
        }
        documents = try await DocumentStore.open(url: url)
        store.documentStore = documents
        open = try await Document.load(url: url.appendingPathComponent(path), actor: .author, session: "once", presenter: nil)
        documents.register(document: open, for: path)
        // Typed and not in the op log yet: only the open document has it.
        open.setFullText("The tide came in.")

        PublishingStores._resetForTesting()
        stores = PublishingStores.sharedFor(projectID: ProjectIdentifier.id(for: url), projectURL: url)
        var config = try await stores.configStore.load() ?? PublishConfig()
        config.metadata.title = "Harbour"
        config.metadata.author = "Tester"
        config.metadata.language = "en"
        try await stores.configStore.save(config)
    }

    override func tearDown() async throws {
        await open?.close()
        await documents?.close()
        PublishingStores._resetForTesting()
        try? FileManager.default.removeItem(at: tmp)
    }

    private func source() -> ProjectStoreASTSource { ProjectStoreASTSource(projectStore: store, figures: .none) }

    /// What the writer does while the publish runs.
    private func changeTheBook() {
        open.setFullText("Typed since.")
        store.manifest.structure.removeAll { $0.id == closedID }
        store.manifest.title = "Renamed since"
    }

    private func orchestrator(_ source: ProjectStoreASTSource) -> PublishOrchestrator {
        PublishOrchestrator(
            projectURL: url, astSource: source, configStore: stores.configStore,
            publicationStore: stores.publicationStore, snapshotStore: stores.snapshotStore,
            jobManager: stores.jobManager, maughamVersion: "0.0.0-test", tectonicVersion: "n/a")
    }

    private func publication(_ outcome: PublishOrchestrator.Outcome) throws -> Publication {
        guard case .completed(let made, _) = outcome else {
            XCTFail("\(outcome)")
            throw CancellationError()
        }
        return made
    }

    /// The words of a finished book.
    private func words(_ path: String) throws -> String {
        let unzip = Process(), out = Pipe()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", path.hasPrefix("/") ? path : url.appendingPathComponent(path).path]
        unzip.standardOutput = out
        unzip.standardError = FileHandle.nullDevice
        try unzip.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        unzip.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func assertAsHanded(_ text: String, _ door: String, line: UInt = #line) {
        XCTAssertTrue(text.contains("The tide came in."), "\(door): the open chapter as it was", line: line)
        XCTAssertTrue(text.contains("The pier was empty."), "\(door): the chapter taken out since", line: line)
        XCTAssertFalse(text.contains("Typed since."), "\(door): what was typed since", line: line)
    }

    func test_anEPUBAndAWordFilePrintTheBookTheyWereHanded() async throws {
        for format in [PublishConfig.Format.epub, .docx] {
            let handed = source()
            let (words, structure, title) = (open.displayText, store.manifest.structure, store.manifest.title)
            changeTheBook()
            let made = try publication(try await orchestrator(handed).compile(format: format, label: nil))
            assertAsHanded(try self.words(made.outputPath), format.rawValue)
            open.setFullText(words)
            store.manifest.structure = structure
            store.manifest.title = title
        }
    }

    func test_aPDFsBodiesAreTheBookTheyWereHanded() throws {
        let handed = source()
        changeTheBook()
        let body = BodyPlan.Body(tag: nil, displayTag: "en", source: handed, config: PublishConfig())
        assertAsHanded("\(try PDFCompiler.resolve(bodies: [body]).map(\.ast))", "pdf")
        XCTAssertEqual(handed.publishContext().projectTitle, "Harbour")
    }

    func test_aPreviewPrintsTheBookItWasHanded() async throws {
        let handed = source()
        changeTheBook()
        let result = try await PreviewCompiler(
            projectURL: url, astSource: handed, configStore: stores.configStore, jobManager: stores.jobManager,
            maughamVersion: "0.0.0-test", tectonicVersion: "n/a").preview(format: .epub, sectionIDs: nil, maxPages: nil)
        assertAsHanded(try words(result.outputPath), "preview")
    }

    func test_aRepublishPrintsTheBookItWasHanded() async throws {
        let made = try publication(try await orchestrator(source()).compile(format: .epub, label: nil))
        let handed = source()
        changeTheBook()
        let outcome = try await Republisher(
            projectURL: url, astSource: handed, publicationStore: stores.publicationStore,
            snapshotStore: stores.snapshotStore, jobManager: stores.jobManager,
            maughamVersion: "0.0.0-test", tectonicVersion: "n/a").republish(snapshotID: made.snapshotID, format: .epub, label: nil)
        guard case .completed(let again, _) = outcome else { return XCTFail("\(outcome)") }
        assertAsHanded(try words(again.outputPath), "republish")
    }

    /// A chapter is read once, whoever asks and in whatever language: a piece
    /// written to between two of a publish's readings is one text in the book.
    func test_aClosedChapterIsReadOnceForTheWholePublish() async throws {
        let handed = source()
        func pier(_ source: any ProjectASTBuilder.Source) async throws -> String? {
            let pieces = try await Task.detached { try source.orderedPieces() }.value
            return pieces.first { $0.pieceID == closedID }?.displayText
        }
        let first = try await pier(handed)
        let path = try XCTUnwrap(ProjectStore.collectDocuments(in: store.manifest.structure).first { $0.id == closedID }?.path)
        let document = try await Document.load(url: url.appendingPathComponent(path), actor: .author, session: "once", presenter: nil)
        document.setFullText("Typed since.")
        await document.close()
        let now = try await pier(source())
        XCTAssertEqual(now?.contains("Typed since."), true, "premise: a new publish reads the change")
        let second = try await pier(handed), rebound = try await pier(handed.rebound(toLanguage: nil))
        XCTAssertEqual(second, first)
        XCTAssertEqual(rebound, first)
    }

    /// A main-actor conformance to a `Sendable` protocol does not compile. These
    /// are the ways round that: a bare conformance of a main-actor type only
    /// warns, and the attributes silence it.
    private static func offenders(in code: String) -> [String] {
        let lines = code.components(separatedBy: "\n")
        return lines.indices.filter { index in
            let line = lines[index]
            guard line.contains(": "), line.contains("ProjectASTBuilder.Source") || line.contains("LanguageRebindableSource"),
                  line.range(of: #"\b(struct|class|enum|actor|extension)\s+\w"#, options: .regularExpression) != nil else { return false }
            return ([line] + lines[max(0, index - 2)..<index]).contains {
                $0.contains("@MainActor") || $0.contains("@preconcurrency") || $0.contains("@unchecked")
            }
        }.map { lines[$0].trimmingCharacters(in: .whitespaces) }
    }

    func test_noSourceReadsTheStoreAsItIsAsked() throws {
        var found: [String] = []
        for file in try SourceTree.swiftFiles(under: "Maugham") {
            found += Self.offenders(in: String(decoding: SourceTree.mask(try SourceTree.read(file)), as: UTF8.self))
        }
        // Its own lock guards the one thing it changes.
        XCTAssertEqual(found, ["final class ReadOnceSource: ProjectASTBuilder.Source, @unchecked Sendable {"])
        for planted in ["@MainActor\nstruct Live: ProjectASTBuilder.Source {",
                        "@MainActor struct Live: @preconcurrency LanguageRebindableSource {",
                        "extension Live: @MainActor ProjectASTBuilder.Source {"] {
            XCTAssertEqual(Self.offenders(in: planted).count, 1, planted)
        }
        XCTAssertEqual(Self.offenders(in: "struct Plain: ProjectASTBuilder.Source {\n    @MainActor func other() {}"), [])
    }

    /// The gate judges the paragraphs the bodies print, so one typed since is
    /// neither printed nor asked for.
    func test_aTranslationIsJudgedOverTheBookItWasHanded() async throws {
        _ = try publication(try await orchestrator(source()).compile(format: .epub, label: nil))
        for piece in try source().orderedPieces() {
            for paragraph in piece.paragraphs ?? [] {
                let record = TranslationRecord(
                    paragraphId: paragraph.id, language: "es", text: "Agua.",
                    sourceHash: TranslationHash.hash(paragraph.text), verbatim: false)
                try await TranslationStore.append(
                    record, forDocId: piece.pieceID, identity: LocalIdentities.current.translator,
                    identities: .current, in: url)
            }
        }
        let handed = source()
        open.setFullText(open.displayText + "\n\nTyped since.")
        let outcome = try await orchestrator(handed).compile(format: .epub, label: nil, language: "es", dryRun: true)
        guard case .dryRunPassed(let warnings) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(warnings.map(\.message), [])
    }
}
