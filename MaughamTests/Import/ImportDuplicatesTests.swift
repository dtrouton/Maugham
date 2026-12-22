import XCTest
import MaughamCore
@testable import Maugham

/// Copies and drafts among the rows of a plan.
@MainActor
final class ImportDuplicatesTests: XCTestCase {

    // MARK: - Building

    private func words(_ n: Int, seed: Int) -> [String] {
        var state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 1
        let stock = ["tide", "bell", "net", "pier", "gull", "rope", "salt", "lamp", "keel", "oar", "weed", "shore", "cold",
                     "mended", "waited", "rang", "drifted", "slept", "the", "a", "and", "under", "past", "no"]
        return (0..<n).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return stock[Int((state >> 33) % UInt64(stock.count))]
        }
    }

    private func story(_ seed: Int, _ n: Int = 200) -> String { words(n, seed: seed).joined(separator: " ") + "." }

    private func file(_ name: String, _ date: Double?) -> ImportFile {
        ImportFile(name: name, modified: date.map(Date.init(timeIntervalSince1970:)), data: Data(), topLevel: URL(fileURLWithPath: "/x/\(name)"))
    }

    private func text(_ name: String, _ body: String, at date: Double? = nil) throws -> ImportedFile {
        try ImportedFile(reading: ImportFile(
            name: name, modified: date.map(Date.init(timeIntervalSince1970:)), data: Data(body.utf8),
            topLevel: URL(fileURLWithPath: "/x/\(name)")))
    }

    private func doc(_ name: String, _ paragraphs: [ImportedParagraph], at date: Double? = nil,
                     _ change: (inout ImportedDocument) -> Void = { _ in }) -> ImportedFile {
        var document = ImportedDocument(paragraphs: paragraphs)
        change(&document)
        return ImportedFile(file(name, date), document)
    }

    private func para(_ text: String, _ traits: EmphasisTraits = []) -> ImportedParagraph {
        ImportedParagraph(runs: [ImportedRun(text: text, traits: traits)])
    }

    private func plan(_ files: [ImportedFile], into project: ImportProject? = nil) -> ImportPlan {
        var plan = ImportPlan(into: project)
        for file in files { plan.add(file) }
        return plan
    }

    private func compare(_ plan: ImportPlan, _ pieces: [String: ImportPieces] = [:]) throws -> ImportDuplicates {
        var comparer = ImportComparer()
        return try XCTUnwrap(comparer.compare(plan, pieces: pieces))
    }

    private func relation(_ found: ImportDuplicates, _ plan: ImportPlan, _ n: Int) -> ImportDuplicates.Relation? {
        found[plan.rows[n].id].relation
    }

    private let harbour = ImportProject(id: "p", name: "Harbour", type: .collection, titles: [], refusal: nil)

    private func piece(_ id: String, _ title: String, _ text: String, _ format: DocumentFormat = .markdown) -> ImportPieces.Piece {
        ImportPieces.Piece(id: id, title: title, text: text, format: format)
    }

    // MARK: - Copies

    func test_theNewestOfTwoAlikeIsKept() throws {
        let body = story(1)
        let plan = plan([try text("a.txt", body, at: 10), try text("b.txt", body.replacingOccurrences(of: " ", with: "  "), at: 20)])
        let found = try compare(plan)
        XCTAssertEqual(relation(found, plan, 0), .copy(of: .row(plan.rows[1].id)))
        XCTAssertEqual(relation(found, plan, 1), .original)
        XCTAssertEqual(found.leftOut, [plan.rows[0].id])
        XCTAssertEqual(found[plan.rows[1].id].group, plan.rows[0].id)
    }

    func test_datedBeatsUndatedAndWithoutDatesTheFirstIsKept() throws {
        let dated = plan([try text("a.txt", story(1)), try text("b.txt", story(1), at: 5)])
        XCTAssertEqual(try compare(dated).leftOut, [dated.rows[0].id])
        let neither = plan([try text("a.txt", story(1)), try text("b.txt", story(1))])
        XCTAssertEqual(try compare(neither).leftOut, [neither.rows[1].id])
    }

    func test_quoteStyleAndFormAreNotADifference() throws {
        let said = "\u{201C}It\u{2019}s late,\u{201D} she said. " + story(2)
        let typed = "\"It's late,\" she said. " + story(2)
        let plan = plan([doc("a.docx", [para(said)]), try text("b.txt", typed), try text("c.md", typed)])
        XCTAssertEqual(try compare(plan).leftOut.count, 2)
    }

    /// What Markdown escapes and a script leaves as typed are the same words.
    func test_escapedMarksAndScriptRowsReadAsTyped() throws {
        let line = "# 4 *stars* [[here]] a_b \\ " + story(3, 40)
        var plan = plan([doc("a.docx", [para(line)]), doc("b.docx", [para(line)])])
        plan.setForm(.script, for: [plan.rows[1].id])
        XCTAssertEqual(plan.rows[1].form, .script)
        let found = try compare(plan)
        XCTAssertEqual(found.leftOut.count, 1, "\(plan.rows.map(\.written.text))")
    }

    func test_oneWordsDifferenceIsADraftAndNotACopy() throws {
        var other = words(200, seed: 4)
        other[100] = "harbour"
        for changed in [other.joined(separator: " ") + ".", story(4).replacingOccurrences(of: ".", with: "!"), "T" + story(4).dropFirst()] {
            let plan = plan([try text("a.txt", story(4)), try text("b.txt", changed)])
            let found = try compare(plan)
            XCTAssertEqual(found.leftOut, [])
            guard case .draft = relation(found, plan, 0) else { return XCTFail("\(String(describing: relation(found, plan, 0)))") }
        }
    }

    // MARK: - Nothing lost

    /// A plain-text save of a story has its words and not its italics.
    func test_theOneThatHoldsMoreIsKeptThoughOlder() throws {
        let plan = plan([doc("a.docx", [para(story(5)), para("The bell rang.", .italic)], at: 1),
                         try text("b.txt", "\(story(5))\n\nThe bell rang.", at: 99)])
        let found = try compare(plan)
        XCTAssertEqual(relation(found, plan, 1), .copy(of: .row(plan.rows[0].id)))
        XCTAssertEqual(found.leftOut, [plan.rows[1].id])
    }

    func test_whereEachHoldsSomethingNeitherIsACopy() throws {
        let commented = doc("a.docx", [ImportedParagraph(runs: [ImportedRun(text: story(6), comments: ["1"])])]) {
            $0.comments = [ImportedComment(id: "1", author: "Ada Quill", date: nil, text: "Cut?")]
        }
        let plan = plan([commented, doc("b.docx", [para(story(6), .italic)])])
        let found = try compare(plan)
        XCTAssertEqual(found.leftOut, [])
        XCTAssertEqual(relation(found, plan, 0), .sameWords(as: .row(plan.rows[1].id), onlyHere: [.comments], onlyThere: [.emphasis]))
    }

    func test_picturesAndWhatAFileHoldsBesidesCount() throws {
        func pictured(_ name: String, _ byte: UInt8, at date: Double) -> ImportedFile {
            doc(name, [para(story(7)), ImportedParagraph(role: .image(id: "i"))], at: date) {
                $0.images = [ImportedImage(id: "i", data: Data([byte]), fileExtension: "png")]
            }
        }
        let two = plan([pictured("a.docx", 1, at: 1), pictured("b.docx", 2, at: 2)])
        XCTAssertEqual(try compare(two).leftOut, [])
        let boxed = plan([doc("a.docx", [para(story(7))], at: 1) { $0.losses.add(.textBoxes) }, doc("b.docx", [para(story(7))], at: 2)])
        XCTAssertEqual(try compare(boxed).leftOut, [boxed.rows[1].id])
    }

    /// Word, RTF, Markdown and plain text of one story: one is kept, and it is
    /// one that has the italics.
    func test_oneStoryInFourFormsIsOneStory() throws {
        let first = story(26), second = "The bell rang # twice [[so]] they said."
        let rtf = "{\\rtf1\\ansi " + first + "\\par\n\\par\n{\\i " + second + "}\\par}"
        let plan = plan([try text("a.txt", "\(first)\n\n\(second)", at: 9), try text("b.md", "\(first)\n\n*\(second)*", at: 1),
                         try text("c.rtf", rtf, at: 2),
                         doc("d.docx", [para(first), para(second, .italic)], at: 3)])
        let found = try compare(plan)
        XCTAssertEqual(found.leftOut, Set([0, 1, 2].map { plan.rows[$0].id }), "\(plan.rows.map(\.written.text))")
    }

    // MARK: - Drafts

    /// The same script as each of Final Draft's three files has it, two scenes on.
    func test_aFinalDraftScriptInEachOfItsFormsIsOneText() throws {
        let speeches = (0..<12).map { story($0 + 40, 14) }
        typealias X = FinalDraftXMLFixture
        var old = FinalDraftFixture(.init(.scene, "INT. PIER"))
        var xml = X.line("Scene Heading", "INT. PIER"), rtf = "INT. PIER\\par\n"
        for (n, speech) in speeches.enumerated() {
            old.lines += [.init(.character, "Mara"), .init(.dialogue, speech)]
            let later = n < 9 ? speech : story(n + 80, 14)
            xml += X.line("Character", "MARA") + X.line("Dialogue", later)
            rtf += "\\pard MARA\\par\n\\pard \(later)\\par\n"
        }
        func file(_ name: String, _ data: Data, _ date: Double) throws -> ImportedFile {
            try ImportedFile(reading: ImportFile(name: name, modified: Date(timeIntervalSince1970: date), data: data, topLevel: URL(fileURLWithPath: "/x/\(name)")))
        }
        let plan = plan([try file("a.fdr", old.data(), 1), try file("b.fdx", X(xml).data, 2), try file("c.rtf", Data("{\\rtf1\\ansi \(rtf)}".utf8), 3),
                         try file("d.fdr", old.data(), 4)])
        let found = try compare(plan)
        XCTAssertEqual(Set(plan.rows.map { found[$0.id].group }), [plan.rows[0].id], "one group")
        XCTAssertEqual(found.leftOut.isSuperset(of: [plan.rows[0].id]), true, "the older of the two that are the same")
        XCTAssertEqual(relation(found, plan, 0), .copy(of: .row(plan.rows[3].id)))
        guard case .draft = relation(found, plan, 3) else { return XCTFail("\(String(describing: relation(found, plan, 3)))") }
    }

    func test_anExcerptSaysItIsInTheWholeAndTheWholeIsNotInIt() throws {
        let whole = words(600, seed: 8)
        let plan = plan([try text("whole.txt", whole.joined(separator: " ")),
                         try text("part.txt", whole[100..<180].joined(separator: " "))])
        let found = try compare(plan)
        XCTAssertEqual(found.leftOut, [])
        guard case .draft(_, let here, let there) = relation(found, plan, 1) else { return XCTFail() }
        XCTAssertGreaterThan(here, 0.95)
        XCTAssertLessThan(there, 0.2)
        guard case .draft(_, let mine, _) = relation(found, plan, 0) else { return XCTFail() }
        XCTAssertLessThan(mine, 0.2)
    }

    func test_aSharedTitlePageAndShortTextsAreNotDrafts() throws {
        let page = story(100, 40)
        let shared = plan([try text("a.txt", "\(page)\n\n\(story(9, 400))"), try text("b.txt", "\(page)\n\n\(story(10, 400))")])
        XCTAssertNil(relation(try compare(shared), shared, 0))
        let short = plan([try text("a.txt", "The bell rang under the pier all night."), try text("b.txt", "The bell rang under the pier all day.")])
        XCTAssertNil(relation(try compare(short), short, 0))
    }

    func test_keepNewestKeepsTheNewestOfTheWholeOnes() throws {
        var changed = words(200, seed: 11)
        changed[50] = "harbour"
        let plan = plan([try text("a.txt", story(11), at: 1), try text("b.txt", changed.joined(separator: " "), at: 2),
                         try text("c.txt", story(11), at: 0)])
        let found = try compare(plan)
        let choice = try XCTUnwrap(found.keepNewest(of: plan.rows.map(\.id), in: plan))
        XCTAssertEqual(choice.keep, plan.rows[1].id)
        XCTAssertEqual(Set(choice.leaveOut), [plan.rows[0].id, plan.rows[2].id])
    }

    /// Each text is half the one before it: the first and the last share nothing.
    private func chain() -> [String] {
        let parts = (21...24).map { words(150, seed: $0).joined(separator: " ") + "." }
        return [parts[0] + "\n\n" + parts[1], parts[1] + "\n\n" + parts[2], parts[2] + "\n\n" + parts[3]]
    }

    /// Disable experiment (every other row of the group answered): the story
    /// that is only like the middle one was left out.
    func test_keepNewestLeavesOutOnlyWhatIsLikeTheOneKept() throws {
        let texts = chain()
        let plan = plan([try text("a.txt", texts[0], at: 1), try text("b.txt", texts[1], at: 2), try text("c.txt", texts[2], at: 3)])
        let found = try compare(plan)
        let ids = plan.rows.map(\.id)
        XCTAssertEqual(Set(ids.map { found[$0].group }), [ids[0]], "premise: one group")
        let choice = try XCTUnwrap(found.keepNewest(of: ids, in: plan))
        XCTAssertEqual(choice.keep, ids[2])
        XCTAssertEqual(choice.leaveOut, [ids[1]])
    }

    /// Drafts are looked for between one of each set of the same words, which
    /// need not be the one kept nor the ones it is like.
    func test_keepNewestSeesThroughToEveryRowOfTheSameWords() throws {
        let texts = chain()
        func marked(_ name: String, _ body: String, _ traits: EmphasisTraits, at date: Double) -> ImportedFile {
            doc(name, body.components(separatedBy: "\n\n").enumerated().map { para($1, $0 == (traits == .italic ? 0 : 1) ? traits : []) }, at: date)
        }
        // The kept one's words are there twice, each with marks of its own, and so are the first's.
        let plan = plan([
            marked("a1.docx", texts[0], .italic, at: 1), marked("a2.docx", texts[0], .bold, at: 2),
            marked("b1.docx", texts[1], .italic, at: 3), marked("b2.docx", texts[1], .bold, at: 4),
            marked("c1.docx", texts[2], .italic, at: 5), marked("c2.docx", texts[2], .bold, at: 6),
            try text("c3.txt", texts[2], at: 7),
        ])
        let found = try compare(plan)
        let ids = plan.rows.map(\.id)
        XCTAssertEqual(Set(ids.map { found[$0].group }), [ids[0]], "premise: one group")
        XCTAssertEqual(found.leftOut, [ids[6]], "premise: only the plain one is a copy")
        for kept in [5, 4] {
            // Whichever of the two is kept, and whichever stood for them both.
            let choice = try XCTUnwrap(found.keepNewest(of: kept == 5 ? ids : ids.filter { $0 != ids[5] }, in: plan))
            XCTAssertEqual(choice.keep, ids[kept])
            XCTAssertEqual(Set(choice.leaveOut), Set([2, 3, 4, 5, 6].filter { $0 != kept && (kept == 5 || $0 != 5) }.map { ids[$0] }))
        }
    }

    /// Disable experiment (`.gaps` not added): the one with the gaps was left out.
    func test_wideGapsAreSomethingARowHolds() throws {
        let one = story(41, 60), two = story(42, 60), three = story(43, 60)
        func gapped(_ name: String, _ after: Int, at date: Double) -> ImportedFile {
            var paragraphs = [para(one), para(two), para(three)]
            paragraphs.insert(ImportedParagraph(role: .possibleSceneBreak, runs: []), at: after)
            return doc(name, paragraphs, at: date)
        }
        let plain = doc("new.docx", [para(one), para(two), para(three)], at: 9)
        var both = plan([gapped("old.docx", 1, at: 1), plain])
        XCTAssertEqual(both.rows[0].written.possibleSceneBreaks.count, 1, "premise")
        var found = try compare(both)
        XCTAssertEqual(found.leftOut, [both.rows[1].id], "the one with the gap holds more, though older")
        // Written or only shown, they are the same gaps.
        func twice(_ name: String, at date: Double) -> ImportedFile {
            let gap = ImportedParagraph(role: .possibleSceneBreak, runs: [])
            return doc(name, [para(one), gap, para(two), gap, para(three)], at: date)
        }
        both = plan([twice("old.docx", at: 1), twice("new.docx", at: 9)])
        both.setWritesSceneBreaks(true, for: both.rows[0].id)
        XCTAssertEqual(both.rows[0].written.possibleSceneBreaks.count, 2, "premise")
        found = try compare(both)
        XCTAssertEqual(found.leftOut.count, 1)
        // Elsewhere, it is another.
        both = plan([gapped("old.docx", 1, at: 1), gapped("new.docx", 2, at: 9)])
        found = try compare(both)
        XCTAssertEqual(found.leftOut, [])
        XCTAssertEqual(relation(found, both, 0), .sameWords(as: .row(both.rows[1].id), onlyHere: [.gaps], onlyThere: [.gaps]))
        // A piece in a project has none to show.
        both = plan([gapped("old.docx", 1, at: 1)], into: harbour)
        found = try compare(both, ["p": ImportPieces(pieces: [piece("d1", "old", [one, two, three].joined(separator: "\n\n"))])])
        XCTAssertEqual(found.leftOut, [both.rows[0].id])
    }

    /// Asked with what was found before a text was changed.
    func test_keepNewestDoesNotAnswerForATextWrittenSince() throws {
        var plan = plan([try text("a.txt", story(31) + "\n\nThe end.", at: 1), try text("b.txt", story(31), at: 2)])
        let found = try compare(plan)
        let ids = plan.rows.map(\.id)
        XCTAssertEqual(found.keepNewest(of: ids, in: plan)?.leaveOut, [ids[0]], "premise")
        plan.setForm(.script, for: [ids[0]])
        XCTAssertEqual(found.keepNewest(of: ids, in: plan)?.leaveOut, [])
    }

    // MARK: - Pieces and projects

    func test_aRowThatEqualsAPieceStartsAsLeftOut() throws {
        let plan = plan([doc("The Bell.docx", [ImportedParagraph(role: .title, runs: [ImportedRun(text: "The Bell")]),
                                               para(story(12), .italic)]) { $0.losses.add(.headersAndFooters) }], into: harbour)
        let written = plan.rows[0].written.text
        let found = try compare(plan, ["p": ImportPieces(pieces: [piece("d1", "The Bell", written)])])
        XCTAssertEqual(relation(found, plan, 0), .copy(of: .piece(project: "p", id: "d1")))
        XCTAssertEqual(found.title(of: .piece(project: "p", id: "d1"), in: plan), "The Bell")
    }

    func test_aRowWithMoreThanThePieceStaysTicked() throws {
        let plan = plan([doc("a.docx", [para(story(13), .italic)])], into: harbour)
        let found = try compare(plan, ["p": ImportPieces(pieces: [piece("d1", "a", story(13))])])
        XCTAssertEqual(found.leftOut, [])
        XCTAssertEqual(relation(found, plan, 0), .sameWords(as: .piece(project: "p", id: "d1"), onlyHere: [.emphasis], onlyThere: [.title]))
    }

    func test_rowsForDifferentProjectsAreNotCompared() throws {
        var plan = plan([try text("a.txt", story(14)), try text("b.txt", story(14))])
        plan.send(plan.rows[1].id, to: harbour)
        let found = try compare(plan, ["p": ImportPieces()])
        XCTAssertEqual(found.leftOut, [])
        XCTAssertNil(relation(found, plan, 1))
    }

    func test_theWritersOwnTicksSurvive() throws {
        var plan = plan([try text("a.txt", story(15), at: 1), try text("b.txt", story(15), at: 2)])
        plan.setDestination(.manuscript, for: [plan.rows[0].id])
        plan.leaveOutByDefault(try compare(plan).leftOut)
        XCTAssertEqual(plan.rows.map(\.destination), [.manuscript, .manuscript])
        XCTAssertTrue(plan.rows[0].isLeftOutByDefault)
    }

    func test_aRenamedRowKeepsItsGroup() throws {
        var plan = plan([try text("a.txt", story(16)), try text("b.txt", story(16))])
        let before = try compare(plan)
        plan.rename(plan.rows[0].id, "Another name")
        let after = try compare(plan)
        XCTAssertEqual(after.answers, before.answers)
        XCTAssertEqual(after.title(of: .row(plan.rows[0].id), in: plan), "Another name")
    }

    // MARK: - Reading a project

    func test_aProjectsPiecesAreReadFromTheirHistoryAndAnUnreadableOneIsSaid() async throws {
        let url = try await ProjectFactory.createCollectionProject(named: "Harbour", in: TestTemp.root)
        let store = try await ProjectStore.load(from: url)
        _ = try await store.addPieceHolding(story(17), title: "Kept", linkedTo: nil)
        let lost = try await store.addPieceHolding(story(18), title: "Lost", linkedTo: nil)

        let ops = url.appendingPathComponent(".maugham/ops")
        let files = try FileManager.default.contentsOfDirectory(atPath: ops.path).filter { $0.hasPrefix(lost.id) }
        XCTAssertFalse(files.isEmpty)
        for name in files {
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: ops.appendingPathComponent(name).path)
        }
        store.derivedCache.invalidateAll()
        defer {
            for name in files {
                try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: ops.appendingPathComponent(name).path)
            }
        }

        let read = await ImportPieces.read(store)
        XCTAssertEqual(read.pieces.map(\.title), ["Kept"])
        XCTAssertEqual(read.unread, ["Lost"])

        let plan = plan([try text("a.txt", story(18))], into: harbour)
        let found = try compare(plan, ["p": read])
        XCTAssertEqual(found.unreadPieces, ["p": ["Lost"]])
        XCTAssertFalse(found[plan.rows[0].id].isComparedWithAllPieces)
        // Nor is a project nothing was read of one with nothing like it.
        XCTAssertFalse(try compare(plan)[plan.rows[0].id].isComparedWithAllPieces)
    }

    // MARK: - What it costs

    func test_onlyTheTextsASplitWroteAreReadAgain() throws {
        var plan = plan([try text("a.txt", "\(story(19))\n\n\(story(20))"), try text("b.txt", story(21)), try text("c.txt", story(22))])
        var comparer = ImportComparer()
        _ = comparer.compare(plan, pieces: [:])
        XCTAssertEqual(comparer.textsRead, 3)
        let text = plan.rows[0].written.text
        plan.split(plan.rows[0].id, at: text.utf16.count - 1)
        _ = comparer.compare(plan, pieces: [:])
        XCTAssertEqual(comparer.textsRead, 5)
        plan.rename(plan.rows[0].id, "x")
        _ = comparer.compare(plan, pieces: [:])
        XCTAssertEqual(comparer.textsRead, 5)
    }

    func test_whatIsTooLargeSaysItWasNotCompared() throws {
        let plan = plan([try text("a.txt", story(23)), try text("b.txt", story(23))])
        var comparer = ImportComparer()
        comparer.limits.text = 50
        let found = try XCTUnwrap(comparer.compare(plan, pieces: [:]))
        XCTAssertEqual(found.leftOut, [])
        XCTAssertFalse(found[plan.rows[0].id].isCompared)
        comparer = ImportComparer()
        comparer.limits.allWords = 10
        var changed = words(200, seed: 23)
        changed[3] = "harbour"
        let drafts = self.plan([try text("a.txt", story(23)), try text("b.txt", changed.joined(separator: " "))])
        XCTAssertFalse(try XCTUnwrap(comparer.compare(drafts, pieces: [:]))[drafts.rows[0].id].isCompared)
    }

    func test_manyAlikeAndOneWordOverAndOverDoNotBlowUp() throws {
        let many = try text("a.txt", story(24, 60))
        let plan = plan(Array(repeating: many, count: 1_500) + [try text("z.txt", Array(repeating: "tide", count: 200_000).joined(separator: " "))])
        XCTAssertEqual(try compare(plan).leftOut.count, 1_499)
    }

    func test_aCancelledTaskStops() async throws {
        let plan = plan([try text("a.txt", story(25))])
        let task = Task { () -> ImportDuplicates? in
            withUnsafeCurrentTask { $0?.cancel() }
            var comparer = ImportComparer()
            return comparer.compare(plan, pieces: [:])
        }
        let found = await task.value
        XCTAssertNil(found)
    }
}
