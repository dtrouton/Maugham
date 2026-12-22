import XCTest
import MaughamCore
@testable import Maugham

/// The plan the import sheet edits.
final class ImportPlanTests: XCTestCase {

    // MARK: - Building

    private let body = "The tide went out past the bell and did not come back until the evening of the next day."
    private let folder = URL(fileURLWithPath: "/x/Harbour Stories")
    private let script = "INT. BOATHOUSE - DAY\n\nMara mends a net.\n\nMARA\nIt’s late.\n\nJONAH\nNo.\n\nEXT. PIER - NIGHT\n\nA bell."

    private func source(_ name: String, _ text: String, in topLevel: URL? = nil) -> ImportFile {
        ImportFile(name: name, modified: nil, data: Data(text.utf8), topLevel: topLevel ?? URL(fileURLWithPath: "/x/\(name)"))
    }

    private func plan(_ files: (String, String)..., in topLevel: URL? = nil, into project: ImportProject? = nil) throws -> ImportPlan {
        var plan = ImportPlan(into: project)
        for (name, text) in files { plan.add(try ImportedFile(reading: source(name, text, in: topLevel))) }
        return plan
    }

    private func plan(_ document: ImportedDocument, name: String = "The Net.docx") -> ImportPlan {
        var plan = ImportPlan()
        plan.add(ImportedFile(source(name, ""), document))
        return plan
    }

    private func project(_ type: ProjectType, titles: [String] = [], refusal: String? = nil) -> ImportProject {
        ImportProject(id: "p", name: "Harbour", type: type, titles: titles, refusal: refusal)
    }

    private func para(_ text: String, _ role: ImportedParagraph.Role = .body) -> ImportedParagraph {
        ImportedParagraph(role: role, runs: [ImportedRun(text: text)])
    }

    private func offset(of words: String, in plan: ImportPlan, _ row: Int = 0) throws -> Int {
        let text = plan.rows[row].written.text
        return text.utf16.distance(from: text.startIndex, to: try XCTUnwrap(text.range(of: words)).lowerBound)
    }

    private var novel: String { "Chapter One\n\nRain fell.\n\nChapter Two\n\nSnow fell.\n\nChapter Three\n\nNothing fell." }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    // MARK: - Rows and titles

    func test_aFileIsOneRowNamedByItsFile() throws {
        let plan = try plan(("Mara_s Net (1).txt", body))
        XCTAssertEqual(plan.rows.map(\.title), ["Mara’s Net"])
        XCTAssertEqual(plan.rows[0].written.text, body)
        XCTAssertEqual(plan.rows[0].words, 19)
        XCTAssertEqual(plan.rows[0].destination, .manuscript)
        XCTAssertEqual(plan.rows[0].form, .prose)
    }

    func test_aTitleIsNotRepeatedInTheText() throws {
        let matched = try plan(("Mara_s Net.txt", "Mara’s Net\n\n\(body)"))
        XCTAssertEqual(matched.rows[0].title, "Mara’s Net")
        XCTAssertEqual(matched.rows[0].written.text, body)
        // The file's own styles say it, whatever the file is called.
        let styled = plan(ImportedDocument(paragraphs: [para("The Bell", .title), para(body)]), name: "draft 3.docx")
        XCTAssertEqual(styled.rows[0].title, "The Bell")
        XCTAssertEqual(styled.rows[0].written.text, body)
        let markdown = try plan(("draft.md", "# The *Bell*\n\(body)"))
        XCTAssertEqual(markdown.rows[0].title, "The Bell")
        XCTAssertEqual(markdown.rows[0].written.text, body)
    }

    func test_anOrdinaryFirstLineStays() throws {
        let plan = try plan(("draft 3.txt", "The Bell\n\n\(body)"))
        XCTAssertEqual(plan.rows[0].title, "draft 3")
        XCTAssertEqual(plan.rows[0].written.text, "The Bell\n\n\(body)")
        // Nor is a file that is only its title left with nothing.
        let alone = try self.plan(("The Bell.txt", "The Bell"))
        XCTAssertEqual(alone.rows[0].written.text, "The Bell")
        // A heading others point at, and a paragraph in a title's style.
        let labelled = try self.plan(("draft.md", "# The Bell {#sec:bell}\n\n\(body)"))
        XCTAssertEqual(labelled.rows[0].title, "The Bell")
        XCTAssertEqual(labelled.rows[0].written.text, "# The Bell {#sec:bell}\n\n\(body)")
        let long = Array(repeating: "tide", count: 60).joined(separator: " ")
        let shouted = self.plan(ImportedDocument(paragraphs: [para(long, .title), para(body)]))
        XCTAssertEqual(shouted.rows[0].title, Array(repeating: "tide", count: 12).joined(separator: " ") + "…")
        XCTAssertEqual(shouted.rows[0].written.text, "# \(long)\n\n\(body)")
    }

    func test_aFileSplitsIntoARowForEachPart() throws {
        let plan = try plan(("The Net.txt", "A note first.\n\n\(novel)"))
        XCTAssertEqual(plan.rows.map(\.title), ["The Net", "Chapter One", "Chapter Two", "Chapter Three"])
        XCTAssertEqual(plan.rows.map(\.written.text), ["A note first.", "Rain fell.", "Snow fell.", "Nothing fell."])
        XCTAssertEqual(Set(plan.rows.map(\.id)).count, 4)
    }

    func test_partsWithoutTitlesAreNumberedAndNoTwoAreAlike() {
        var second = para("Snow fell."), third = para("Nothing fell.")
        second.startsPart = .pageBreak
        third.startsPart = .pageBreak
        XCTAssertEqual(plan(ImportedDocument(paragraphs: [para("Rain fell."), second, third])).rows.map(\.title), ["The Net", "The Net 2", "The Net 3"])
        var named = para("the net 2", .title)
        named.startsPart = .pageBreak
        XCTAssertEqual(plan(ImportedDocument(paragraphs: [para("Rain fell."), named, para("Snow."), third])).rows.map(\.title),
                       ["The Net", "the net 2", "The Net 3"])
    }

    func test_aFountainFileIsNamedByItsTitlePageWhichStays() throws {
        let text = "Title: _**The Net**_\nAuthor: Ada Quill\n\n\(script)"
        let plan = try plan(("draft.fountain", text))
        XCTAssertEqual(plan.rows[0].title, "The Net")
        XCTAssertEqual(plan.rows[0].form, .script)
        XCTAssertEqual(plan.rows[0].written.text, text)
    }

    func test_emptyRowsStartAsLeaveOut() throws {
        var plan = try plan(("Nothing.txt", "\n\n"), ("The Net.txt", "Chapter 1\n\nRain.\n\nChapter 2"))
        XCTAssertEqual(plan.rows.map(\.destination), [.leaveOut, .manuscript, .leaveOut])
        XCTAssertEqual(plan.rows.map(\.words), [0, 1, 0])
        plan.setDestination(.manuscript, for: [plan.rows[0].id])
        XCTAssertEqual(plan.rows[0].destination, .manuscript)
    }

    // MARK: - What the target is by default

    func test_theDefaultKindFollowsWhatIsImported() throws {
        XCTAssertEqual(try plan(("A.txt", body)).kind, .kind(.shortStory))
        XCTAssertEqual(try plan(("A.txt", body), ("B.txt", body)).kind, .kind(.collection))
        XCTAssertEqual(try plan(("A.txt", novel)).kind, .kind(.novel))
        XCTAssertEqual(try plan(("A.txt", script)).kind, .kind(.screenplay))
        XCTAssertEqual(try plan(("A.txt", script), ("B.txt", script)).kind, .kind(.collection))
        XCTAssertEqual(try plan(("Chapter 1.txt", body), ("Chapter 2.txt", body)).kind, .kind(.novel))
        var mixed = try plan(("A.txt", novel))
        mixed.setForm(.script, for: [mixed.rows[1].id])
        XCTAssertEqual(mixed.kind, .kind(.collection))
        XCTAssertEqual(mixed.rows.map(\.form), [.prose, .script, .prose])
        // What is left out is not counted, and the writer's own choice stands.
        var two = try plan(("A.txt", body), ("B.txt", body))
        two.setDestination(.leaveOut, for: [two.rows[1].id])
        XCTAssertEqual(two.kind, .kind(.shortStory))
        two.setKind(.report)
        two.setDestination(.manuscript, for: [two.rows[1].id])
        XCTAssertEqual(two.kind, .report)
    }

    func test_theDefaultNameIsTheFilesOrTheFolders() throws {
        XCTAssertEqual(try plan(("Mara_s Net.txt", body)).name, "Mara’s Net")
        XCTAssertEqual(try plan(("The Net.txt", novel)).name, "The Net")
        XCTAssertEqual(try plan(("A.txt", body), ("B.txt", body), in: folder).name, "Harbour Stories")
        XCTAssertEqual(try plan(("A.txt", body), ("B.txt", body)).name, "")
        XCTAssertEqual(try plan(("A.txt", body), ("B.txt", body), in: URL(fileURLWithPath: "/x/drive-download-20261221T101112Z-001.zip")).name, "")
        XCTAssertEqual(try plan(("A.txt", body), ("B.txt", body), in: URL(fileURLWithPath: "/x/Harbour-20261221T101112Z-1-001.zip")).name, "Harbour")
        var named = try plan(("A.txt", body), ("B.txt", body))
        XCTAssertEqual(named.blocker, .needsAName)
        named.setName("Harbour")
        XCTAssertEqual(named.name, "Harbour")
        XCTAssertNil(named.blocker)
    }

    // MARK: - Prose or script

    func test_scriptIsOfferedWhereTheProjectCanHoldIt() throws {
        var plan = try plan(("A.txt", script))
        let id = plan.rows[0].id
        XCTAssertTrue(plan.offersForm(id))
        plan.setForm(.prose, for: [id])
        XCTAssertEqual(plan.kind, .kind(.shortStory))
        XCTAssertTrue(plan.offersForm(id))
        plan.setForm(.script, for: [id])
        plan.setKind(.kind(.collection))
        XCTAssertTrue(plan.offersForm(id))
        for kind in [NewProjectChoice.kind(.novel), .kind(.shortStory), .report] {
            plan.setKind(kind)
            XCTAssertFalse(plan.offersForm(id))
            XCTAssertEqual(plan.rows[0].form, .prose, "\(kind)")
        }
        plan.setKind(.kind(.screenplay))
        XCTAssertFalse(plan.offersForm(id))
        XCTAssertEqual(plan.rows[0].form, .script)
        plan.setKind(.kind(.collection))
        plan.setDestination(.research, for: [id])
        XCTAssertFalse(plan.offersForm(id), "a note is prose")
        XCTAssertEqual(plan.rows[0].form, .prose)
    }

    func test_aRowIsWrittenInItsForm() throws {
        var plan = try plan(("A.txt", "MARA\nIt’s *late*."))
        XCTAssertEqual(plan.rows[0].written.text, "MARA  \nIt’s \\*late\\*.")
        plan.setForm(.script, for: [plan.rows[0].id])
        XCTAssertEqual(plan.rows[0].written.text, "MARA\nIt’s \\*late\\*.")
    }

    func test_possibleSceneBreaksAreWrittenOnlyWhenAsked() throws {
        var plan = try plan(("A.txt", "Rain.\n\nMore.\n\nMore.\n\n\n\nSnow."))
        XCTAssertEqual(plan.rows[0].written.text, "Rain.\n\nMore.\n\nMore.\n\nSnow.")
        XCTAssertEqual(plan.rows[0].written.possibleSceneBreaks, [3])
        plan.setWritesSceneBreaks(true, for: plan.rows[0].id)
        XCTAssertEqual(plan.rows[0].written.text, "Rain.\n\nMore.\n\nMore.\n\n---\n\nSnow.")
    }

    // MARK: - An open project

    func test_anOpenProjectSaysWhatItTakes() throws {
        let collection = try plan(("A.txt", body), ("B.txt", script), into: project(.collection))
        XCTAssertEqual(collection.rows.map(\.form), [.prose, .script])
        XCTAssertEqual(collection.rows.map(\.destination), [.manuscript, .manuscript])
        XCTAssertNil(collection.blocker)
        let novel = try plan(("B.txt", script), into: project(.novel))
        XCTAssertEqual(novel.rows[0].form, .prose)
        XCTAssertFalse(novel.offersForm(novel.rows[0].id))
        // One script in one file, which is there already.
        for full in [project(.screenplay), project(.collection, refusal: "Another device writes this.")] {
            var plan = try plan(("B.txt", script), into: full)
            let id = plan.rows[0].id
            XCTAssertFalse(plan.offersManuscript(id))
            XCTAssertNotNil(full.whyNoPieces)
            XCTAssertEqual(plan.rows[0].destination, .research)
            plan.setDestination(.manuscript, for: [id])
            XCTAssertEqual(plan.rows[0].destination, .research)
            // It was asked for, and stands once it can be.
            plan.setTarget(nil)
            XCTAssertEqual(plan.rows[0].destination, .manuscript)
        }
    }

    func test_aRowCanGoToAnotherProject() throws {
        var plan = try plan(("A.txt", body), ("B.txt", script))
        plan.send(plan.rows[1].id, to: project(.novel))
        XCTAssertEqual(plan.rows[1].form, .prose)
        XCTAssertEqual(plan.rows[1].project?.name, "Harbour")
        XCTAssertEqual(plan.kind, .kind(.shortStory), "only what goes to the new project counts")
        plan.send(plan.rows[0].id, to: project(.novel))
        XCTAssertFalse(plan.makesAProject)
        XCTAssertNil(plan.blocker, "a project that is not made needs no name")
        plan.send(plan.rows[1].id, to: nil)
        XCTAssertEqual(plan.rows[1].form, .script)
        XCTAssertEqual(plan.kind, .kind(.screenplay))
    }

    func test_aTitleAlreadyInTheProjectIsSeen() throws {
        var plan = try plan(("The Net.txt", body), ("The Bell.txt", body), into: project(.collection, titles: ["the net"]))
        XCTAssertTrue(plan.titleIsTaken(plan.rows[0].id))
        XCTAssertFalse(plan.titleIsTaken(plan.rows[1].id))
        plan.rename(plan.rows[0].id, "The Long Net")
        XCTAssertFalse(plan.titleIsTaken(plan.rows[0].id))
    }

    func test_whatStopsAnImportSaysSo() throws {
        XCTAssertEqual(ImportPlan().blocker, .nothing)
        var plan = try plan(("A.txt", script), ("B.txt", script), in: folder)
        XCTAssertNil(plan.blocker)
        plan.setKind(.kind(.screenplay))
        XCTAssertEqual(plan.blocker, .onePieceOnly(2))
        plan.setDestination(.leaveOut, for: [plan.rows[0].id])
        XCTAssertNil(plan.blocker)
        plan.setDestination(.leaveOut, for: plan.rows.map(\.id))
        XCTAssertEqual(plan.blocker, .nothing)
        for blocker in [ImportPlan.Blocker.nothing, .needsAName, .onePieceOnly(2)] { XCTAssertFalse(blocker.message.isEmpty) }
    }

    // MARK: - Split and join

    func test_joiningWhatWasSplitGivesTheSameTextBack() throws {
        let files = [("A.txt", "\(body)\n\nRain *fell*.\n\n\n\nSnow fell.\n\n1. One\n\n\(body)"), ("A.md", "# A\n\nOne\nmore.\n\n## B\nText.\n\n- x\n- y"),
                     ("A.fountain", script), ("A.txt", script)]
        for (name, text) in files {
            var plan = try plan((name, text))
            let before = plan.rows[0]
            let ends = before.written.starts.map(\.offset)
            XCTAssertGreaterThan(ends.count, 2)
            for end in ends.dropFirst() {
                let below = try XCTUnwrap(plan.split(before.id, at: end), "\(name) \(end)")
                XCTAssertEqual(plan.rows.map(\.id), [before.id, below])
                XCTAssertFalse(plan.rows.contains { $0.written.paragraphs.isEmpty })
                XCTAssertTrue(plan.canJoinWithAbove(below))
                plan.joinWithAbove(below)
                XCTAssertEqual(plan.rows.map(\.id), [before.id])
                XCTAssertEqual(plan.rows[0].written, before.written)
                XCTAssertEqual(plan.rows[0].title, before.title)
                XCTAssertEqual(plan.rows[0].form, before.form)
            }
        }
    }

    func test_splittingPutsEachParagraphInOneRow() throws {
        var plan = try plan(("The Net.txt", "The Net\n\nRain fell.\n\nSnow fell.\n\nNothing fell."))
        let above = plan.rows[0].id
        plan.setDestination(.research, for: [above])
        let below = try XCTUnwrap(plan.split(above, at: try offset(of: "now fell", in: plan)))
        XCTAssertEqual(plan.rows.map(\.written.text), ["Rain fell.", "Snow fell.\n\nNothing fell."])
        XCTAssertEqual(plan.rows.map(\.title), ["The Net", "The Net 2"])
        XCTAssertEqual(plan.rows.map(\.destination), [.research, .research], "what was chosen for the row is for both")
        // Nothing is above the first line but its title.
        XCTAssertNil(plan.split(above, at: 0))
        XCTAssertNil(plan.split(below, at: 3))
        XCTAssertFalse(plan.canJoinWithAbove(above))
        plan.joinWithAbove(above)
        XCTAssertEqual(plan.rows.count, 2)
    }

    func test_joiningTwoPartsPutsTheTitleBackInTheText() throws {
        var plan = try plan(("The Net.txt", novel), ("B.txt", body))
        plan.rename(plan.rows[0].id, "First")
        plan.joinWithAbove(plan.rows[1].id)
        XCTAssertEqual(plan.rows.map(\.title), ["First", "Chapter Three", "B"])
        XCTAssertEqual(plan.rows[0].written.text, "Rain fell.\n\nChapter Two\n\nSnow fell.")
        XCTAssertFalse(plan.canJoinWithAbove(plan.rows[2].id), "another file’s")
        // Split at its label again, it has its own title again.
        XCTAssertNotNil(plan.split(plan.rows[0].id, at: try offset(of: "Chapter Two", in: plan)))
        XCTAssertEqual(plan.rows.map(\.title), ["First", "Chapter Two", "Chapter Three", "B"])
        XCTAssertEqual(plan.rows[1].written.text, "Snow fell.")
    }

    /// Whatever is cut where, every letter is in one row, as its title or in its text.
    func test_everyLetterIsInOneRowHoweverItIsCut() throws {
        let lines = ["Chapter 1", "Chapter Two", "1", "2", "# Net", "## Bell", "```", "The Net", "Part One", "MARA", "Rain fell.", "- oar", "*Snow*",
                     "INT. PIER - DAY", "and on the day that the tide went out past the bell and the pier and never", "Prologue", "    x"]
        var random = Seeded(state: 20_261_222)
        func letters(_ text: String) -> String { String(text.filter { $0.isLetter || $0.isNumber }) }
        var split = 0, cut = 0
        for round in 0..<1_500 {
            let text = (0..<Int.random(in: 1...14, using: &random))
                .map { _ in lines.randomElement(using: &random)! + ["\n", "\n\n", "\n\n\n\n"].randomElement(using: &random)! }.joined()
            let name = ["The Net.txt", "The Net.md", "other.md", "The Net.fountain"][round % 4]
            var plan = try plan((name, text))
            func check() {
                XCTAssertEqual(plan.rows.map(\.paragraphs.upperBound).dropLast(), plan.rows.map(\.paragraphs.lowerBound).dropFirst(), text)
                let whole = plan.rows.map { ($0.titleParagraph.map { plan.files[0].document.paragraphs[$0].plainText } ?? "") + " " + $0.written.text }
                XCTAssertEqual(letters(whole.joined()), letters(text), "\(name)\n\(text)\n\(whole)")
            }
            check()
            if plan.rows.count > 1 { cut += 1 }
            for _ in 0..<4 {
                let row = plan.rows.randomElement(using: &random)!
                if Bool.random(using: &random) { plan.joinWithAbove(row.id) } else {
                    let before = row, count = plan.rows.count
                    guard let below = plan.split(row.id, at: Int.random(in: 0...row.written.text.utf16.count, using: &random)) else { continue }
                    split += 1
                    XCTAssertEqual(plan.rows.count, count + 1)
                    check()
                    if Bool.random(using: &random) {
                        plan.joinWithAbove(below)
                        XCTAssertEqual(plan.row(row.id)?.written, before.written, text)
                    }
                }
                check()
            }
            if testRun?.failureCount ?? 0 > 0 { return }
        }
        XCTAssertGreaterThan(split, 300)
        XCTAssertGreaterThan(cut, 200)
    }

    // MARK: - The writer's choices

    func test_theWritersChoicesOutlastTheDefaults() throws {
        var plan = try plan(("A.txt", body), ("B.txt", body), ("C.txt", body))
        let ids = plan.rows.map(\.id)
        XCTAssertNil(plan.rows[1].chosenDestination)
        plan.leaveOutByDefault([ids[1], ids[2]])
        XCTAssertEqual(plan.rows.map(\.destination), [.manuscript, .leaveOut, .leaveOut])
        plan.setDestination(.manuscript, for: [ids[1]])
        plan.leaveOutByDefault([ids[0], ids[1]])
        XCTAssertEqual(plan.rows.map(\.destination), [.leaveOut, .manuscript, .manuscript])
        XCTAssertEqual(plan.rows.map(\.chosenDestination), [nil, .manuscript, nil])
    }

    func test_aTitleRubbedOutIsTheOneItHad() throws {
        var plan = try plan(("The Net.txt", body))
        let id = plan.rows[0].id
        plan.rename(id, "")
        XCTAssertEqual(plan.rows[0].chosenTitle, "")
        XCTAssertEqual(plan.rows[0].title, "The Net")
        plan.rename(id, "  The Bell ")
        XCTAssertEqual(plan.rows[0].chosenTitle, "  The Bell ", "the field keeps what is typed")
        XCTAssertEqual(plan.rows[0].title, "The Bell")
    }

    /// The test for the cost of an edit: a version is new only when a text was written again.
    func test_anEditWritesNoOtherRowAgain() throws {
        var plan = try plan(("A.txt", novel), ("B.txt", body), ("C.txt", script), ("D.md", "# x\n\n\(body)"))
        func edited(_ edit: (inout ImportPlan) -> Void) -> [Int] {
            let before = Dictionary(uniqueKeysWithValues: plan.rows.map { ($0.id, $0.textVersion) })
            edit(&plan)
            return plan.rows.indices.filter { before[plan.rows[$0].id] != plan.rows[$0].textVersion }
        }
        let ids = plan.rows.map(\.id)
        XCTAssertEqual(edited { $0.rename(ids[1], "New") }, [])
        XCTAssertEqual(edited { $0.setName("Harbour") }, [])
        XCTAssertEqual(edited { $0.setDestination(.leaveOut, for: [ids[0], ids[4]]) }, [])
        XCTAssertEqual(edited { $0.setDestination(.manuscript, for: [ids[0], ids[4]]) }, [])
        XCTAssertEqual(edited { $0.setForm(.script, for: [ids[3]]) }, [3])
        XCTAssertEqual(edited { $0.setForm(.script, for: [ids[3]]) }, [])
        XCTAssertEqual(edited { $0.setWritesSceneBreaks(true, for: ids[1]) }, [1])
        XCTAssertEqual(edited { $0.joinWithAbove(ids[2]) }, [1])
        XCTAssertEqual(edited { $0.split(ids[1], at: $0.rows[1].written.text.utf16.count) }, [1, 2])
        XCTAssertEqual(edited { $0.add(try! ImportedFile(reading: self.source("E.txt", self.body))) }, [6])
        XCTAssertEqual(edited { $0.setKind(.kind(.novel)) }, [3, 4], "the scripts, now prose")
    }

    // MARK: - What is told

    func test_aFilesOwnLossIsToldOnce() throws {
        var document = try PlainTextReader.read(Data("Chapter 1\n\nRain *fell*.\n\nChapter 2\n\nSnow fell.".utf8))
        document.paragraphs[1].runs[0].underlined = true
        document.losses.add(.textBoxes, count: 2, words: 9)
        var plan = plan(document)
        XCTAssertEqual(plan.rows.count, 2)
        XCTAssertEqual(plan.sharedLosses(of: 0).all, [ImportLoss(kind: .textBoxes, count: 2, words: 9)])
        XCTAssertEqual(plan.losses(of: plan.rows[0].id).all, [ImportLoss(kind: .underline, count: 1)])
        XCTAssertEqual(plan.losses(of: plan.rows[1].id).all, [])
        plan.joinWithAbove(plan.rows[1].id)
        XCTAssertEqual(plan.sharedLosses(of: 0).all, [])
        XCTAssertEqual(plan.losses(of: plan.rows[0].id).all,
                       [ImportLoss(kind: .textBoxes, count: 2, words: 9), ImportLoss(kind: .underline, count: 1)])
    }

    func test_whatIsOnATitleIsKeptOrTold() {
        var title = para("The Net", .title)
        title.runs[0].comments = ["c", "both"]
        title.runs.append(ImportedRun(text: " mended twice", revision: .inserted(change: "x")))
        title.runs.append(ImportedRun(text: "", footnote: "f"))
        var text = para("Rain fell.")
        text.runs[0].comments = ["both"]
        let plan = plan(ImportedDocument(paragraphs: [title, text], footnotes: ["f": [ImportedRun(text: "Of three.")]]))
        XCTAssertEqual(plan.rows[0].title, "The Net")
        XCTAssertEqual(plan.rows[0].written.text, "Rain fell.")
        XCTAssertEqual(plan.rows[0].written.comments, [
            WrittenComment(comment: "c", paragraph: nil, range: nil), WrittenComment(comment: "both", paragraph: 0, range: 0..<10),
        ])
        XCTAssertEqual(plan.losses(of: plan.rows[0].id).all,
                       [ImportLoss(kind: .changes, count: 1, words: 2), ImportLoss(kind: .footnotes, count: 1, words: 2)])
    }

    func test_whatCouldNotBeReadHasAReasonAndNoRow() throws {
        var plan = ImportPlan()
        let bad = source("Old.pages", "")
        XCTAssertThrowsError(try ImportedFile(reading: bad)) { plan.add(refused: bad, $0 as? ImportRefusal ?? .damaged) }
        plan.add(ImportPassedOver(name: "photo.heic", reason: .unknownType, topLevel: folder))
        XCTAssertEqual(plan.unread.map(\.name), ["Old.pages", "photo.heic"])
        XCTAssertEqual(plan.unread.map(\.reason), [ImportRefusal.pagesDocument.message, ImportPassedOver.Reason.unknownType.message])
        XCTAssertEqual(plan.rows.count, 0)
    }

    func test_imagesAreHeldInProseAndToldInAScript() {
        let image = ImportedImage(id: "i 1", data: Data([1]), fileExtension: "png")
        var plan = plan(ImportedDocument(paragraphs: [para("Rain."), ImportedParagraph(role: .image(id: "i 1"))], images: [image]))
        let id = plan.rows[0].id
        XCTAssertEqual(plan.losses(of: id).all, [])
        XCTAssertEqual(plan.rows[0].written.paragraphs.count, 2)
        XCTAssertEqual(plan.written(id) { $0 == "i 1" ? "./figures/net.png" : nil }.paragraphs[1], "![](./figures/net.png)")
        plan.setForm(.script, for: [id])
        XCTAssertEqual(plan.losses(of: id).all, [ImportLoss(kind: .images, count: 1)])
    }

    func test_originalsAreKeptForWhatIsImported() throws {
        var plan = try plan(("A.txt", novel), ("B.txt", body))
        XCTAssertTrue(plan.keepsOriginals)
        XCTAssertEqual(plan.originalsBytes, novel.utf8.count + body.utf8.count)
        plan.setDestination(.leaveOut, for: plan.rows.suffix(1).map(\.id) + [plan.rows[0].id])
        XCTAssertEqual(plan.originals, [0])
        XCTAssertEqual(plan.originalsBytes, novel.utf8.count)
    }
}
