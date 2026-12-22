import XCTest
@testable import MaughamCore
@testable import Maugham

/// Comments and tracked changes landing as notes, and read back from the
/// project the way the writer's own windows read them.
@MainActor
final class ImportNotesTests: XCTestCase {

    private var identities: LocalIdentities!
    private var root: URL!
    private var sessions: ProjectSessionRegistry!

    override func setUp() async throws {
        root = TestTemp.root.appendingPathComponent("notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        identities = LocalIdentities.softwareForTesting()
        Document.localIdentitiesForTesting = identities
        Document.deviceStateForTesting = OpLogDeviceState(fileURL: root.appendingPathComponent("op-log-state.json"))
        sessions = ProjectSessionRegistry()
    }

    override func tearDown() async throws {
        XCTAssertEqual(sessions.openCount, 0)
        Document.localIdentitiesForTesting = nil
        Document.deviceStateForTesting = nil
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Building

    private func run(_ text: String, _ traits: EmphasisTraits = [], on comments: [String] = [], _ revision: ImportedRun.Revision? = nil) -> ImportedRun {
        ImportedRun(text: text, traits: traits, comments: comments, revision: revision)
    }
    private func out(_ text: String, _ change: String, _ traits: EmphasisTraits = []) -> ImportedRun { run(text, traits, .deleted(change: change)) }
    private func new(_ text: String, _ change: String, _ traits: EmphasisTraits = []) -> ImportedRun { run(text, traits, .inserted(change: change)) }
    private func para(_ runs: ImportedRun...) -> ImportedParagraph { ImportedParagraph(runs: runs) }

    private let march = Date(timeIntervalSince1970: 1_772_355_600) // 1 March 2026

    private func comment(_ id: String, _ text: String, by author: String = "Ada Quill") -> ImportedComment {
        ImportedComment(id: id, author: author, date: march, text: text)
    }

    private func document(_ paragraphs: [ImportedParagraph], comments: [ImportedComment] = [], by author: String = "Ada Quill") -> ImportedDocument {
        var document = ImportedDocument(paragraphs: paragraphs, comments: comments)
        let ids = paragraphs.flatMap(\.allRuns).compactMap { run -> String? in
            switch run.revision { case .inserted(let id), .deleted(let id): id; case nil: nil }
        }
        document.changes = Set(ids).sorted().map { ImportedChange(id: $0, author: author, date: march) }
        return document
    }

    /// `document` with the changes in `accepted` made for good.
    private func accepting(_ accepted: Set<String>, _ document: ImportedDocument) -> ImportedDocument {
        var document = document
        for p in document.paragraphs.indices {
            document.paragraphs[p].runs = document.paragraphs[p].runs.compactMap { run in
                var run = run
                switch run.revision {
                case .inserted(let id) where accepted.contains(id): run.revision = nil
                case .deleted(let id) where accepted.contains(id): return nil
                default: break
                }
                return run
            }
        }
        return document
    }

    private func file(_ name: String, _ document: ImportedDocument, at date: Date? = nil) -> ImportedFile {
        ImportedFile(ImportFile(name: name, modified: date, data: Data(), topLevel: URL(fileURLWithPath: "/x/\(name)")), document)
    }

    private func plan(_ files: [ImportedFile], _ destination: ImportPlan.Destination = .manuscript, into project: ImportProject? = nil) -> ImportPlan {
        var plan = ImportPlan(into: project)
        for file in files { plan.add(file) }
        plan.keepsOriginals = false
        if project == nil { plan.setKind(.kind(.collection)) }
        plan.setName("Book \(UUID().uuidString.prefix(6))")
        plan.setDestination(destination, for: plan.rows.map(\.id))
        return plan
    }

    private func land(_ plan: ImportPlan, after earlier: ImportLanding.Report? = nil, own: String = "Mara Lind") async -> ImportLanding.Report {
        var doors = ImportLanding.Doors()
        doors.ownName = { own }
        doors.trash = { try FileManager.default.removeItem(at: $0) }
        return await ImportLanding.land(plan, newProjectIn: root, sessions: sessions, after: earlier, doors: doors)
    }

    private func made(_ document: ImportedDocument, own: String = "Mara Lind") async throws -> (doc: Document, row: ImportLanding.Report.Row) {
        let report = await land(plan([file("The Net.docx", document)]), own: own)
        return (try await open(report), report.rows[0])
    }

    private func open(_ report: ImportLanding.Report, _ n: Int = 0) async throws -> Document {
        let url = try XCTUnwrap(report.newProject ?? report.rows[n].project.map { URL(fileURLWithPath: $0) }, "\(report.rows.map(\.outcome))")
        guard case .made(let id) = report.rows[n].outcome else { throw XCTSkip("\(report.rows[n].outcome)") }
        let manifest = try await ProjectStore.load(from: url).manifest
        let path = try XCTUnwrap(TreeWalk.find(id: id, in: manifest.structure)?.path)
        return try await Document.load(url: url.appendingPathComponent(path), device: identities.author.deviceId, session: "s", presenter: nil)
    }

    private func notes(_ document: Document) -> [Annotation] {
        document.annotations(filter: AnnotationFilter(statuses: nil)).sorted { $0.id < $1.id }
    }

    // MARK: - Suggestions, by accepting and rejecting them

    private var manifest: ProjectManifest {
        ProjectManifest(type: .collection, title: "x", author: "", created: march, modified: march, structure: [], research: [])
    }

    private struct Shape { let name: String; let runs: [ImportedRun] }

    private var shapes: [Shape] {
        [
            Shape(name: "a word", runs: [run("She mended the "), out("old", "1"), new("torn", "1"), run(" net.")]),
            Shape(name: "neighbours", runs: [run("She "), new("slowly ", "1"), run("mended the "), out("old ", "2"), run("net"), out(".", "3"), new("!", "3")]),
            Shape(name: "touching", runs: [run("She mended "), out("the ", "1"), new("a ", "2"), out("old ", "3"), run("net.")]),
            Shape(name: "one letter", runs: [run("The bell"), new("s", "1"), run(" ran"), out("g", "2"), run(" twice.")]),
            Shape(name: "beside emphasis", runs: [run("The "), run("bell", .bold), new(" rang", "1"), run(" "), run("late", .italic), out(" again", "2"), run(".")]),
            Shape(name: "inside emphasis", runs: [run("The "), run("cold ", .italic), out("wet ", "1", .italic), run("bell", .italic), new(" and rope", "2", .italic), run(" hung.")]),
            Shape(name: "emphasis put in", runs: [run("The bell "), new("never", "1", .bold), run(" rang "), out("once", "2", .italic), run(" at all.")]),
            Shape(name: "typed marks", runs: [run("A * star "), new("*and_more* ", "1"), run("[[here]] \\ "), out("~~gone~~ ", "2"), run("# end")]),
            Shape(name: "emoji", runs: [run("Up \u{1F469}\u{200D}\u{1F692} "), out("\u{1F1EB}\u{1F1F7} ", "1"), run("went "), new("\u{1F44D}\u{1F3FD}", "2"), run(" cafe\u{301}")]),
            Shape(name: "combining", runs: [run("Cafe"), new("\u{301}", "1"), run(" noir, "), out("e\u{301}te\u{301} ", "2"), run("tide.")]),
            Shape(name: "everywhere", runs: [run("no no no "), out("no ", "1"), run("no no "), new("not ", "2"), run("no no no no")]),
            Shape(name: "the start and the end", runs: [out("Then ", "1"), run("the bell rang"), new(" out", "2")]),
            Shape(name: "a break in it", runs: [run("One line\nand "), new("then ", "1"), run("another\n"), out("last ", "2"), run("line")]),
            Shape(name: "a task", runs: [run("Ring [[todo: ring it]] "), out("the ", "1"), run("bell "), new("now", "2")]),
        ]
    }

    /// What the writer has once `accepted` are made, whole.
    private func text(_ document: ImportedDocument, accepting accepted: Set<String>) -> String {
        MarkdownWriter.write(accepting(accepted, document)).text
    }

    /// Through the app's own Accept, in either order, and after a reopening.
    func test_acceptingChangesGivesTheChangedTextInEitherOrder() async throws {
        for shape in shapes {
            let source = document([para(run("Before.")), ImportedParagraph(runs: shape.runs), para(run("After."))])
            for backwards in [false, true] {
                let report = await land(plan([file("The Net.docx", source)]))
                XCTAssertEqual(report.rows[0].problems, [], shape.name)
                var doc = try await open(report)
                XCTAssertEqual(doc.displayText, text(source, accepting: []), shape.name)
                let changes = MarkdownWriter.write(source).changes.map { Set([$0.change] + $0.joined) }
                let all = notes(doc)
                XCTAssertEqual(all.map(\.kind), changes.map { _ in .suggestedChange }, shape.name)
                guard all.count == changes.count else { return }
                var taken: Set<String> = []
                for n in backwards ? changes.indices.reversed() : Array(changes.indices) {
                    do { try await doc.acceptAnnotation(id: all[n].id) } catch { XCTFail("\(shape.name): \(error)") }
                    taken.formUnion(changes[n])
                    XCTAssertEqual(doc.displayText, text(source, accepting: taken), "\(shape.name) \(taken)")
                }
                XCTAssertEqual(taken, Set(source.changes.map(\.id)), shape.name)
                await doc.close()
                doc = try await open(report)
                XCTAssertEqual(doc.displayText, text(source, accepting: taken), "\(shape.name), reopened")
                await doc.close()
            }
        }
    }

    func test_rejectingOrRevertingLeavesTheOriginal() async throws {
        for shape in shapes {
            let source = document([para(run("Before.")), ImportedParagraph(runs: shape.runs)])
            let (doc, _) = try await made(source)
            let original = doc.displayText
            for note in notes(doc) { try await doc.rejectAnnotation(id: note.id) }
            XCTAssertEqual(doc.displayText, original, shape.name)
            await doc.close()

            let (other, _) = try await made(source)
            for note in notes(other) {
                try await other.acceptAnnotation(id: note.id)
                try await other.revertAcceptedAnnotation(id: note.id)
                XCTAssertEqual(other.displayText, original, shape.name)
            }
            await other.close()
        }
    }

    /// Any changes at all, by the splice both apps accept with.
    func test_anyChangesTakenInAnyOrderAreSpelledRight() {
        var rng = Seeded(state: 11)
        let words = ["the ", "bell ", "net ", "old ", "*", "\u{301}", "\u{1F469}\u{200D}\u{1F692}", " ", "s", ". ", "\u{201C}net\u{201D} ", "\n", "_", "[[", "went down "]
        let traits: [EmphasisTraits] = [[], [], [], .bold, .italic, [.bold, .italic]]
        var taken = 0
        for round in 0..<600 {
            let isScript = round % 2 == 1
            var runs = [run("It rained. ")]
            for n in 0..<Int.random(in: 1...3, using: &rng) {
                let some = { (rng: inout Seeded) in (0..<Int.random(in: 1...3, using: &rng)).map { _ in words.randomElement(using: &rng)! }.joined() }
                let marked: EmphasisTraits = isScript ? [] : traits.randomElement(using: &rng)!
                runs.append(run(some(&rng), marked))
                if Bool.random(using: &rng) { runs.append(out(some(&rng), "d\(n)", marked)) }
                if Bool.random(using: &rng) { runs.append(new(some(&rng), "i\(n)", marked)) }
            }
            let source = document([ImportedParagraph(runs: runs)])
            let write = { (d: ImportedDocument) in isScript ? ScriptTextWriter.write(d) : MarkdownWriter.write(d) }
            let written = write(source)
            guard written.paragraphs.count == 1, !written.changes.contains(where: { $0.changesParagraphs(written.paragraphs[0]) }) else { continue }
            for order in [Array(written.changes), written.changes.reversed()] {
                var text = written.paragraphs[0]
                var made: Set<String> = []
                for change in order {
                    guard case .replace(let range, let with, let isWhole) = change.effect else { return XCTFail() }
                    guard case .applied(let next) = SuggestionSplice.attempt(
                        suggestion: with, span: isWhole ? nil : written.anchor(range, in: 0), to: text) else {
                        return XCTFail("round \(round): \(change) is refused in \(text)")
                    }
                    made.formUnion([change.change] + change.joined)
                    XCTAssertEqual([next], write(accepting(made, source)).paragraphs, "round \(round): \(change) in \(text)")
                    text = next
                    taken += 1
                }
            }
            if testRun?.failureCount ?? 0 > 0 { return }
        }
        XCTAssertGreaterThan(taken, 1_000)
    }

    /// A suggestion that adds or takes out a paragraph can't be taken back, so
    /// such a change is a comment with its words, and the row says so.
    func test_aChangeOfWholeParagraphsIsACommentWithItsWords() async throws {
        let source = document([
            para(run("The bell rang.")), para(new("A gull *cried*.", "1")), para(out("Nobody came.", "2")), para(run("The tide turned.")),
        ])
        let (doc, row) = try await made(source)
        XCTAssertEqual(doc.displayText, "The bell rang.\n\nNobody came.\n\nThe tide turned.")
        let all = notes(doc)
        XCTAssertEqual(all.map(\.kind), [.comment, .comment])
        XCTAssertEqual(all.map(\.body), [
            "A change made in the file, 1 March 2026.\n\nAfter this paragraph, it adds:\n\nA gull \\*cried\\*.",
            "A change made in the file, 1 March 2026.\n\nIt takes out this paragraph.",
        ])
        XCTAssertEqual(all.map(\.paragraphId), [doc.sequence[0], doc.sequence[1]])
        XCTAssertEqual(row.problems, [
            "2 changes are comments here and not suggestions, because a suggestion can’t add, take out, join or split paragraphs."])
        await doc.close()
    }

    /// Two that overlap can't be offered apart, and each hand is named.
    func test_overlappingChangesByTwoPeopleAreOneSuggestionNamingBoth() throws {
        var source = document([para(run("She mended "), out("the ", "1"), new("a ", "2"), run("net."))])
        source.changes = [ImportedChange(id: "1", author: "Ada Quill", date: march), ImportedChange(id: "2", author: "Bo Marsh", date: nil)]
        let notes = ImportNotes(MarkdownWriter.write(source), of: source, in: source.paragraphs.indices)
        XCTAssertEqual(notes.notes.map(\.body), ["A change made in the file by more than one person: Ada Quill, 1 March 2026; Bo Marsh."])
        XCTAssertEqual(notes.notes.map(\.replacement), ["a"])
        XCTAssertEqual(notes.notes.map { $0.span?.quote }, ["the"])
        XCTAssertEqual(notes.problems, ["1 note holds changes by more than one person, because their words overlap."])
    }

    func test_changesThatUndoEachOtherAreTold() {
        let source = document([para(run("no no no "), out("no ", "1"), run("no no "), new("no ", "2"), run("no no no no"))])
        let written = MarkdownWriter.write(source)
        XCTAssertEqual(written.changes, [])
        XCTAssertEqual(written.losses.all, [ImportLoss(kind: .changes, count: 2, words: 0)])
    }

    // MARK: - Comments

    func test_aCommentIsOnItsWordsWithItsAnswersAndItsDate() async throws {
        var said = comment("1", "Whose net?\n\nHers?")
        said.replies = [.init(author: "Bo Marsh", date: march, text: "Hers.")]
        let source = document([para(run("She mended the "), run("torn net", on: ["1"]), run(" by the door."))], comments: [said])
        let (doc, row) = try await made(source)
        let note = try XCTUnwrap(notes(doc).first)
        XCTAssertEqual(notes(doc).count, 1)
        XCTAssertEqual(note.kind, .comment)
        XCTAssertEqual(note.span?.quote, "torn net")
        XCTAssertEqual(note.status, .open)
        XCTAssertEqual(note.author, AnnotationAuthor(sourceKind: .human, displayName: "Ada Quill"))
        XCTAssertEqual(note.body, "Whose net?\n\nHers?\n\nBo Marsh, 1 March 2026 answered: Hers.\n\nWritten 1 March 2026.")
        XCTAssertGreaterThan(note.createdAt, march.addingTimeInterval(86_400), "the time it was brought in, and not the file's")
        XCTAssertEqual(row.problems, [])
        await doc.close()
    }

    func test_aCommentOnSeveralParagraphsIsOneNoteOnTheFirst() async throws {
        let source = document([para(run("One.")), para(run("Two.", on: ["1"])), para(run("Three.", on: ["1"]))], comments: [comment("1", "Slow.")])
        let (doc, _) = try await made(source)
        XCTAssertEqual(notes(doc).map(\.paragraphId), [doc.sequence[1]])
        XCTAssertEqual(notes(doc).map(\.body), ["On 2 paragraphs, from here.\n\nSlow.\n\nWritten 1 March 2026."])
        await doc.close()
    }

    func test_aCommentOnWordsOnlyInAChangeAndOneOnTheTitleSayWhatTheyAreOn() async throws {
        let source = document([
            ImportedParagraph(role: .title, runs: [run("The Net", on: ["t"])]),
            para(run("She sat."), run(" She wept.", on: ["i"], .inserted(change: "c"))),
        ], comments: [comment("t", "Dull."), comment("i", "Too much.")])
        let (doc, _) = try await made(source)
        let all = notes(doc)
        let title = try XCTUnwrap(all.first { $0.body.contains("Dull.") })
        XCTAssertNil(title.paragraphId)
        XCTAssertEqual(title.kind, .craftNote)
        XCTAssertEqual(title.body, "On: “The Net”\n\nDull.\n\nWritten 1 March 2026.")
        let change = try XCTUnwrap(all.first { $0.body.contains("Too much.") })
        XCTAssertEqual(change.paragraphId, doc.sequence[0])
        XCTAssertNil(change.span)
        XCTAssertEqual(change.body, "On words that are only in a change: “She wept.”\n\nToo much.\n\nWritten 1 March 2026.")
        await doc.close()
    }

    func test_aResolvedCommentIsNotBrought() async throws {
        var said = comment("1", "Done with.")
        said.isResolved = true
        let source = document([para(run("One.", on: ["1"]))], comments: [said])
        XCTAssertEqual(ImportNotes(MarkdownWriter.write(source), of: source, in: 0..<1).notes, [])
    }

    /// Where the paragraph is not as it was written, a note is on the whole piece
    /// with the words it was about, and never on another paragraph.
    func test_aNoteWhoseParagraphIsNotThereIsOnThePiece() async throws {
        let source = document([para(run("One "), run("net", on: ["1"]), run(".")), para(run("Two "), out("old ", "c"), run("nets."))],
                              comments: [comment("1", "Whose?")])
        let written = MarkdownWriter.write(source)
        let (doc, _) = try await made(document([para(run("Another text.")), para(run("Two old nets."))]))
        let names = ImportNames(own: "Mara Lind", cast: manifest, admitted: [])
        let problems = await ImportLanding.add(ImportNotes(written, of: source, in: 0..<2), of: written, to: doc, names: names)
        let all = notes(doc)
        XCTAssertEqual(all.map(\.paragraphId), [nil, doc.sequence[1]] as [String?])
        XCTAssertEqual(all[0].kind, .craftNote)
        XCTAssertEqual(all[0].body, "Whose?\n\nWritten 1 March 2026.\n\nOn: “net”")
        XCTAssertEqual(problems, [])
        await doc.close()
    }

    /// Maugham quitting waits for no more than the note being added.
    func test_theNotesStopBetweenTwo() async throws {
        let ids = (0..<5).map(String.init)
        let source = document([para(run("One.", on: ids))], comments: ids.map { comment($0, "Say \($0).") })
        let (doc, _) = try await made(document([para(run("One."))]))
        let written = MarkdownWriter.write(source)
        var asked = 0
        let problems = await ImportLanding.add(
            ImportNotes(written, of: source, in: 0..<1), of: written, to: doc,
            names: ImportNames(own: "Mara Lind", cast: manifest, admitted: []), stops: { asked += 1; return asked > 2 })
        XCTAssertEqual(notes(doc).count, 2)
        XCTAssertEqual(problems, [])
        await doc.close()
    }

    func test_aNoteThatCannotBeAddedIsToldAndTheWordsStand() async throws {
        let ids = (0..<7).map(String.init)
        let source = document([para(run("One.", on: ids))], comments: ids.map { comment($0, "Say \($0).") })
        let (doc, _) = try await made(document([para(run("One."))]))
        doc.opStore.appendFailureForTesting = CocoaError(.fileWriteOutOfSpace)
        let names = ImportNames(own: "Mara Lind", cast: manifest, admitted: [])
        let written = MarkdownWriter.write(source)
        let problems = await ImportLanding.add(ImportNotes(written, of: source, in: 0..<1), of: written, to: doc, names: names)
        doc.opStore.appendFailureForTesting = nil
        XCTAssertEqual(problems, (0..<5).map { "A comment by Ada Quill could not be added: “Say \($0). Written 1 March 2026.”" }
            + ["2 more comments and changes could not be added. The file has them."])
        XCTAssertEqual(doc.displayText, "One.")
        XCTAssertEqual(notes(doc), [])
        await doc.close()
    }

    // MARK: - Names

    func test_aStrangersNoteIsFiledUnderOthersAndTheWritersUnderMine() async throws {
        let source = document([para(run("One.", on: ["1", "2", "3"]))], comments: [
            comment("1", "a", by: "Ada Quill"), comment("2", "b", by: "Mara Lind"), comment("3", "c", by: "mara  lind"),
        ])
        let (doc, _) = try await made(source)
        let own = notes(doc).filter { AnnotationOwnership.isOwn($0, localName: "Mara Lind") }
        XCTAssertEqual(own.map { $0.body.prefix(1) }, ["b"])
        XCTAssertEqual(notes(doc).compactMap(\.author?.displayName), ["Ada Quill", "Mara Lind", "mara lind (in the file)"])
        XCTAssertEqual(notes(doc).map {
            ResolveFilter.source(of: .note(ProjectAnnotation(docId: doc.docId, annotation: $0)), localName: "Mara Lind")
        }, [.others, .mine, .others])
        // The writer can be done with it as with any other.
        try await doc.archiveAnnotation(id: notes(doc)[0].id)
        XCTAssertEqual(notes(doc).map(\.status), [.archived, .open, .open])
        await doc.close()
    }

    func test_aNameInAFileIsNobodyMaughamKnows() {
        var manifest = self.manifest
        manifest.firstReaderName = "Marnie"
        let names = ImportNames(own: "Mara Lind", cast: manifest, admitted: ["Tobias Reed"])
        for taken in ["Claude", "CLAUDE ", "Claude Code", "\u{FF23}laude", "Cla\u{200B}ude", "Cl\u{0430}ude", "Maugham", "Perkins", "Gordon Lish",
                      "Le Guin", "Tschichold", "Marnie", "Claudette", "Tobias", "tobias reed", "Mara", "M\u{00E1}ra Lind", "Mara\nLind", "Mara Lind ", "", "  \u{202E}"] {
            let name = names.name(for: taken)
            XCTAssertTrue(name.hasSuffix(" (in the file)"), "\(taken.debugDescription) is \(name.debugDescription)")
        }
        XCTAssertEqual(names.name(for: ""), "Unnamed (in the file)")
        XCTAssertEqual(names.name(for: "Claude (in the file)"), "Claude (in the file)")
        for free in ["Ada Quill", "Анна Орлова", "José"] { XCTAssertEqual(names.name(for: free), free) }
        XCTAssertEqual(names.name(for: "Mara Lind"), "Mara Lind")
        XCTAssertEqual(names.name(for: "Ada\u{0}\r\nQuill\u{202E}"), "Ada Quill")
        XCTAssertEqual(names.name(for: String(repeating: "a", count: 100_000)).count, 60)
        XCTAssertLessThan(names.name(for: "a" + String(repeating: "\u{301}", count: 100_000)).unicodeScalars.count, 80)
        let unread = ImportNames(own: "Mara Lind", cast: manifest, admitted: nil)
        XCTAssertEqual(unread.name(for: "Ada Quill"), "Ada Quill (in the file)")
        XCTAssertEqual(unread.name(for: "Mara Lind"), "Mara Lind")
    }

    // MARK: - Bounds

    func test_aCommentsTextHoldsNothingHiddenAndIsBounded() {
        XCTAssertEqual(ImportNotes.plain("a\u{0}b\u{202E}c <!-- ¶abcd --> \r\n\r\n\r\n\u{2028}d\u{1F469}\u{200D}\u{1F692}"),
                       "abc <! -- ¶abcd --> \n\nd\u{1F469}\u{200D}\u{1F692}")
        let source = document([para(run("One.", on: ["1", "2", "3"]))], comments: [
            comment("1", String(repeating: "x", count: 300)), comment("2", "b"), comment("3", "c"),
        ])
        let notes = ImportNotes(MarkdownWriter.write(source), of: source, in: 0..<1, limits: .init(notes: 2, body: 100))
        XCTAssertEqual(notes.notes[0].body, String(repeating: "x", count: 100) + "… (The file has the rest.)")
        XCTAssertEqual(notes.problems, [
            "1 note was too long and was cut. The file has all of it.",
            "1 comment or change was left out, because there are more than one piece can take. The file has it.",
        ])
    }

    func test_aMillionCommentsAreBoundedAndTold() {
        let ids = (0..<1_000_000).map(String.init)
        let source = document([para(run("One.", on: ids))], comments: ids.map { ImportedComment(id: $0, author: "A", date: nil, text: "x") })
        let written = WrittenText(paragraphs: ["One."], comments: ids.map { WrittenComment(comment: $0, paragraph: 0, range: 0..<4) })
        let start = ContinuousClock.now
        let notes = ImportNotes(written, of: source, in: 0..<1)
        XCTAssertEqual(notes.notes.count, 5_000)
        XCTAssertEqual(notes.problems, ["995000 comments and changes were left out, because there are more than one piece can take. The file has them."])
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(60))
    }

    /// The main actor is given back between notes, and the project's windows are
    /// told once: each telling has them go through the whole project.
    func test_manyCommentsLeaveTheMainActorFreeAndAreToldOnce() async throws {
        let source = document([para(run("The tide took "), run("the rest", on: (0..<200).map(String.init)), run("."))],
                              comments: (0..<200).map { comment("\($0)", "Note \($0).") })
        let written = MarkdownWriter.write(source)
        let (doc, _) = try await made(document([para(run("The tide took the rest."))]))
        var told = 0, beats = 0
        let token = NotificationCenter.default.addObserver( // adr-0021-ok: a test observing the production post, not a production subscription
            forName: .maughamAnnotationsChanged, object: nil, queue: nil) { _ in MainActor.assumeIsolated { told += 1 } }
        defer { NotificationCenter.default.removeObserver(token) }
        let beat = Task { @MainActor in while !Task.isCancelled { beats += 1; await Task.yield() } }
        let names = ImportNames(own: "Mara Lind", cast: manifest, admitted: [])
        let problems = await ImportLanding.add(ImportNotes(written, of: source, in: 0..<1), of: written, to: doc, names: names)
        beat.cancel()
        XCTAssertEqual(problems, [])
        XCTAssertEqual(notes(doc).count, 200)
        XCTAssertEqual(told, 1)
        XCTAssertGreaterThanOrEqual(beats, 199)
        await doc.close()
    }

    // MARK: - Once each

    func test_aRetryAddsNoNoteTwice() async throws {
        let good = file("A.docx", document([para(run("One.", on: ["1"]))], comments: [comment("1", "Whose?")]))
        var plan = plan([good])
        let first = await land(plan)
        plan.keepsOriginals = false
        let again = await land(plan, after: first)
        XCTAssertEqual(again.rows.map(\.outcome), first.rows.map(\.outcome))
        let doc = try await open(again)
        XCTAssertEqual(notes(doc).count, 1)
        await doc.close()
    }

    /// What a project's pieces hold, against a file with `source`.
    private func compared(_ source: ImportedDocument, with report: ImportLanding.Report) async throws -> ImportDuplicates {
        let url = try XCTUnwrap(report.newProject)
        let store = try await ProjectStore.load(from: url)
        let project = ImportProject(id: ProjectSessionRegistry.key(for: url), name: "Book", type: store.manifest.type, titles: [], refusal: nil)
        let pieces = await ImportPieces.read(store)
        XCTAssertEqual(pieces.unread, [])
        var comparer = ImportComparer()
        let plan = plan([file("The Net.docx", source)], into: project)
        return try XCTUnwrap(comparer.compare(plan, pieces: [project.id: pieces]))
    }

    private var noted: ImportedDocument {
        document([para(run("She mended the "), run("torn", on: ["1"]), run(" net by the door, "), out("slowly and ", "c"), run("in the rain."))],
                 comments: [comment("1", "Whose?", by: "Claude")])
    }

    func test_aSecondImportIsKnownWhateverBecameOfItsNotes() async throws {
        let report = await land(plan([file("The Net.docx", noted)]))
        let first = try await compared(noted, with: report)
        XCTAssertEqual(first.leftOut.count, 1)

        let doc = try await open(report)
        for note in notes(doc) { try await doc.rejectAnnotation(id: note.id) }
        await doc.close()
        let settled = try await compared(noted, with: report)
        XCTAssertEqual(settled.leftOut.count, 1)
    }

    func test_aFileWithACommentThePieceNeverHadIsNoCopy() async throws {
        let report = await land(plan([file("The Net.docx", noted)]))
        var more = noted
        more.comments.append(comment("2", "And the door?"))
        more.paragraphs[0].runs[0].comments = ["2"]
        let found = try await compared(more, with: report)
        XCTAssertEqual(found.leftOut, [])
        var answered = noted
        answered.comments[0].replies = [.init(author: "Bo Marsh", date: nil, text: "Hers.")]
        let other = try await compared(answered, with: report)
        XCTAssertEqual(other.leftOut, [])
    }

    func test_onceASuggestionIsAcceptedTheFileIsADraft() async throws {
        let report = await land(plan([file("The Net.docx", noted)]))
        let doc = try await open(report)
        let change = try XCTUnwrap(notes(doc).first { $0.kind == .suggestedChange })
        try await doc.acceptAnnotation(id: change.id)
        await doc.close()
        let found = try await compared(noted, with: report)
        XCTAssertEqual(found.leftOut, [])
    }

    /// A picture has its path only once it is in a project.
    func test_aNoteOnAPictureIsKnownByItWhereverItIs() {
        func text(_ path: String) -> ImportText {
            ImportText(piece: .init(id: "a", title: "A", text: "One.", format: .markdown, notes: [
                .init(author: "Ada Quill", body: "Crop.", words: "![The pier](\(path))", replacement: nil)]))
        }
        XCTAssertEqual(text("image1").extras, text("assets/pier.png").extras)
    }

    // MARK: - A research note

    func test_aNotesCommentsAreListedAtItsEndAsNoneOfItsText() async throws {
        var said = comment("1", "# Whose?\n\n---\n\n* hers", by: "**Ada**")
        said.replies = [.init(author: "Bo Marsh", date: nil, text: "> No.")]
        let source = document([para(run("Nets are "), run("dear *here*", on: ["1"]), run(", "), out("very ", "c"), run("in spring."))], comments: [said])
        let report = await land(plan([file("Nets.docx", source)], .research))
        XCTAssertEqual(report.rows[0].problems, [])
        let url = try XCTUnwrap(report.newProject)
        let store = try await ProjectStore.load(from: url)
        let path = try XCTUnwrap(TreeWalk.leaves(in: store.manifest.research).first?.path)
        let text = try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "\n\n"), [
            "Nets are dear \\*here\\*, very in spring.", "---", "## Comments and changes in the file",
            "> dear \\*here\\*", "**\\*\\*Ada\\*\\*:** # Whose?", "“---”", "\\* hers", "Bo Marsh answered: > No.", "Written 1 March 2026.",
            "> very in", "**Ada Quill:** A change made in the file, 1 March 2026.", "It puts this in its place:", "in",
        ])
    }

    // MARK: - The text is the file's

    /// Whatever a landing does to a piece's words while it is open, the piece is
    /// not kept unless they are the ones that were written.
    func test_aPieceWhoseTextIsNotKeptAsWrittenIsTakenBack() async throws {
        let url = try await NewProjectChoice.kind(.collection).create(named: "Harbour", in: root, shape: .sections)
        let lease = try await sessions.acquire(url, as: .reader) { try await ProjectSession.open(url: url) }
        let store = lease.session.projectStore
        let before = TreeWalk.leaves(in: store.manifest.structure).count
        do {
            _ = try await store.addPieceHolding("One.\n\nTwo.", title: "A", linkedTo: nil, landing: NewPieceLanding(
                text: { _ in "One.\n\nTwo." }, whileOpen: { $0.setFullText("One.\n\nTwo") }))
            XCTFail("kept")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Its text was not kept as it was written.")
        }
        XCTAssertEqual(TreeWalk.leaves(in: store.manifest.structure).count, before)
        await sessions.release(lease)
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (state >> 32) ^ (state << 32)
        }
    }
}
