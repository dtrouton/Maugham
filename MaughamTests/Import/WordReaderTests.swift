import XCTest
import MaughamCore
@testable import Maugham

final class WordReaderTests: XCTestCase {

    private typealias W = WordFixture

    // MARK: - Asking

    private func texts(_ document: ImportedDocument) -> [String] { document.paragraphs.map(\.plainText) }
    private func roles(_ document: ImportedDocument) -> [ImportedParagraph.Role] { document.paragraphs.map(\.role) }
    private func written(_ document: ImportedDocument) -> [String] { MarkdownWriter.write(document).paragraphs }

    /// The written text once `change` is accepted, worked out by the writer.
    private func effects(_ document: ImportedDocument) -> [WrittenChange.Effect] {
        MarkdownWriter.write(document).changes.map(\.effect)
    }

    private func words(_ document: ImportedDocument, _ kind: ImportLoss.Kind) -> Int? {
        document.losses.all.first { $0.kind == kind }?.words
    }

    private func refusal(_ data: Data) -> ImportRefusal? {
        do { _ = try WordReader.read(data); return nil }
        catch { return error as? ImportRefusal }
    }

    // MARK: - Google Docs

    func test_googlesBlankParagraphBetweenEveryTwoIsSpacingAndNotText() throws {
        let blank = W.google("<w:r><w:rPr><w:rtl w:val=\"0\"/></w:rPr></w:r>")
        let body = ["The kettle sang.", "Nobody came.", "The tide turned."].map { W.google(W.googleRun($0)) }
        let document = try W(body.joined(separator: blank)).read()
        XCTAssertEqual(roles(document), [.body, .body, .body])
        XCTAssertEqual(written(document), ["The kettle sang.", "Nobody came.", "The tide turned."])
        XCTAssertEqual(document.losses.all, [])
        XCTAssertEqual(document.parts.count, 1)

        let gap = body[0] + blank + body[1] + blank + blank + blank + body[2] + blank + body[0]
        XCTAssertEqual(roles(try W(gap).read()), [.body, .body, .possibleSceneBreak, .body, .body])
    }

    /// Google gives a lone space a run of its own between two looks.
    func test_aRunThatIsOnlyASpaceKeepsItsSpace() throws {
        let document = try W(W.google(
            W.googleRun("salt", "<w:i w:val=\"1\"/><w:iCs w:val=\"1\"/>") + W.googleRun(" ")
                + W.googleRun("water", "<w:b w:val=\"1\"/>"))).read()
        XCTAssertEqual(written(document), ["*salt* **water**"])
    }

    func test_aSectionBreakThenATitleStartsAPart() throws {
        let title = "<w:pStyle w:val=\"Title\"/>"
        var fixture = W(W.google(W.googleRun("Harbour"), title) + W.google(W.googleRun("One boat.")) + W.googleTabEnd
            + W.google("") + W.google(W.googleRun("Lantern"), title)
            + W.google(W.googleRun("Plan"), "<w:pStyle w:val=\"Heading1\"/>") + W.google(W.googleRun("Two lamps.")))
        fixture.styles = W.style("Title", "Title") + W.style("Heading1", "heading 1")
        let document = try fixture.read()
        XCTAssertEqual(document.parts, [
            ImportedPart(paragraphs: 0..<2, mark: nil, title: "Harbour"),
            ImportedPart(paragraphs: 2..<5, mark: .sectionBreak, title: "Lantern"),
        ])
    }

    func test_googlesHorizontalLineIsASceneBreak() throws {
        let rule = "<w:r><w:pict><v:rect style=\"width:0.0pt;height:1.5pt\" o:hr=\"t\" o:hrstd=\"t\"/></w:pict></w:r>"
        let document = try W(W.p(W.r("Before.")) + W.p(rule) + W.p(W.r("After."))).read()
        XCTAssertEqual(roles(document), [.body, .sceneBreak, .body])
        XCTAssertEqual(document.losses.all, [])
    }

    // MARK: - Headings and parts

    func test_headingsAreFoundByNameByIdAndByOutlineLevel() throws {
        var fixture = W(["berschrift2", "Heading3", "Chapitre", "Untertitel", "Eigen", "TOCHeading", "Titel", "Zitat"]
            .map { W.styled($0, $0) }.joined() + W.p(W.r("Outlined"), "<w:outlineLvl w:val=\"1\"/>"))
        fixture.styles = W.style("berschrift2", "heading 2")
            + W.style("Heading3", "Something else")
            + W.style("Chapitre", "Chapitre", "<w:pPr><w:outlineLvl w:val=\"0\"/></w:pPr>")
            + W.style("Untertitel", "Subtitle")
            + W.style("Eigen", "My own", basedOn: "berschrift2")
            + W.style("TOCHeading", "TOC Heading", basedOn: "berschrift2", "<w:pPr><w:outlineLvl w:val=\"9\"/></w:pPr>")
            + W.style("Titel", "Title") + W.style("Zitat", "Quote")
        XCTAssertEqual(roles(try fixture.read()), [
            .heading(level: 2), .heading(level: 3), .heading(level: 1), .body, .heading(level: 2), .body,
            .title, .quote, .heading(level: 2),
        ])
    }

    private func outline(_ inside: String) throws -> ImportedDocument {
        var fixture = W(inside)
        fixture.styles = (1...3).map { W.style("H\($0)", "heading \($0)") }.joined() + W.style("T", "Title")
        return try fixture.read()
    }

    func test_theFilesOwnTopHeadingsStartParts() throws {
        let document = try outline(W.styled("H2", "One") + W.p(W.r("a")) + W.styled("H3", "Within") + W.p(W.r("b"))
            + W.styled("H3", "Within too") + W.p(W.raw("<w:br w:type=\"page\"/>")) + W.styled("H2", "Two") + W.p(W.r("c")))
        XCTAssertEqual(document.parts, [
            ImportedPart(paragraphs: 0..<5, mark: .heading, title: "One"),
            ImportedPart(paragraphs: 5..<7, mark: .pageBreak, title: "Two"),
        ])
    }

    func test_oneHeadingOverTheChaptersIsTheFilesTitleAndNoPart() throws {
        for title in ["H1", "T"] {
            let chapters = (1...10).map { W.styled("H2", "Night \($0)") + W.p(W.r("Rain.")) }.joined()
            let document = try outline(W.styled(title, "The Quay") + chapters)
            XCTAssertEqual(document.parts.count, 11, title)
            XCTAssertEqual(document.parts[0], ImportedPart(paragraphs: 0..<1, mark: nil, title: "The Quay"), title)
            XCTAssertEqual(document.parts.dropFirst().map(\.mark), Array(repeating: .heading, count: 10), title)
        }
    }

    func test_aLevelThatComesOnceNeverSplitsAFile() throws {
        let document = try outline(W.styled("H1", "Quay") + W.p(W.r("a")) + W.styled("H2", "Later") + W.p(W.r("b"))
            + W.styled("H3", "Last") + W.p(W.r("c")))
        XCTAssertEqual(document.parts.map(\.paragraphs), [0..<6])
        XCTAssertEqual(document.paragraphs.compactMap(\.startsPart), [])
    }

    func test_textBeforeTheFirstPartIsAPartOfItsOwn() throws {
        let page = W.p(W.raw("<w:br w:type=\"page\"/>"))
        for (style, mark) in [("H1", ImportedPart.Mark.heading), ("T", .pageBreak)] {
            let gap = style == "T" ? page : ""
            let document = try outline(W.p(W.r("For Bo.")) + gap + W.styled(style, "One") + W.p(W.r("a"))
                + gap + W.styled(style, "Two") + W.p(W.r("b")))
            XCTAssertEqual(document.parts, [
                ImportedPart(paragraphs: 0..<1, mark: nil, title: nil),
                ImportedPart(paragraphs: 1..<3, mark: mark, title: "One"),
                ImportedPart(paragraphs: 3..<5, mark: mark, title: "Two"),
            ])
        }
    }

    /// Where a break and a Title mark the parts, the headings inside them do not.
    func test_headingsInsideTitledPartsStartNone() throws {
        let page = W.p(W.raw("<w:br w:type=\"page\"/>"))
        let inside = W.styled("H1", "Plan") + W.p(W.r("a")) + W.styled("H1", "Cast") + W.p(W.r("b"))
        let document = try outline(W.styled("T", "One") + inside + page + W.styled("T", "Two") + inside)
        XCTAssertEqual(document.parts.map(\.paragraphs), [0..<5, 5..<10])
    }

    func test_aPageBreakBeforeOrdinaryTextIsAPossibleSceneBreakAndNoPart() throws {
        let page = "<w:br w:type=\"page\"/>"
        for body in [
            W.p(W.r("a")) + W.p(W.raw(page)) + W.p(W.r("b")),
            W.p(W.r("a") + W.raw(page) + W.r("b")),
            W.p(W.r("a")) + W.p(W.r("b"), "<w:pageBreakBefore/>"),
        ] {
            let document = try W(body).read()
            XCTAssertEqual(roles(document), [.body, .possibleSceneBreak, .body], body)
            XCTAssertEqual(texts(document), ["a", "", "b"], body)
            XCTAssertEqual(document.parts.count, 1, body)
        }
        let first = try W(W.p(W.raw(page) + W.r("a")) + W.p(W.r("b"), "<w:pageBreakBefore w:val=\"0\"/>")).read()
        XCTAssertEqual(roles(first), [.body, .body])
    }

    // MARK: - Emphasis

    func test_emphasisIsInheritedAndZeroTurnsItOff() throws {
        var fixture = W(
            W.p(W.r("a") + W.r("b", "<w:b w:val=\"0\"/>") + W.r("c", "<w:rStyle w:val=\"Leaning\"/>"),
                "<w:pStyle w:val=\"Loud2\"/>")
            + W.p(W.r("d", "<w:b w:val=\"false\"/><w:i w:val=\"off\"/><w:strike/>") + W.r("e", "<w:b w:val=\"on\"/>")
                + W.r("f", "<w:rStyle w:val=\"Heavy\"/>") + W.r("g", "<w:u w:val=\"none\"/>") + W.r("h", "<w:u w:val=\"single\"/>")))
        fixture.styles = W.style("Loud", "Loud", "<w:rPr><w:b/></w:rPr>") + W.style("Loud2", "Louder", basedOn: "Loud")
            + W.style("Slant", "Slant", type: "character", "<w:rPr><w:i/></w:rPr>")
            + W.style("Leaning", "Leaning", basedOn: "Slant", type: "character")
            + W.style("Heavy", "Strong", type: "character", "<w:rPr><w:b/></w:rPr>")
        let document = try fixture.read()
        XCTAssertEqual(document.paragraphs[0].runs, [
            ImportedRun(text: "a", traits: .bold), ImportedRun(text: "b"), ImportedRun(text: "c", traits: [.bold, .italic]),
        ])
        XCTAssertEqual(document.paragraphs[1].runs, [
            ImportedRun(text: "d", traits: .strikethrough), ImportedRun(text: "ef", traits: .bold),
            ImportedRun(text: "g"), ImportedRun(text: "h", underlined: true),
        ])
    }

    /// Bold named by both a paragraph's style and a word's style is off: that
    /// is how Word sets a strong word apart in a bold paragraph.
    func test_twoStylesThatAgreeCancelOut() throws {
        var fixture = W(W.p(W.r("a") + W.r("b", "<w:rStyle w:val=\"Strong\"/>"), "<w:pStyle w:val=\"Loud\"/>"))
        fixture.styles = W.style("Loud", "Loud", "<w:rPr><w:b/></w:rPr>")
            + W.style("Strong", "Strong", type: "character", "<w:rPr><w:b/></w:rPr>")
        XCTAssertEqual(try fixture.read().paragraphs[0].runs, [
            ImportedRun(text: "a", traits: .bold), ImportedRun(text: "b"),
        ])
    }

    func test_aHeadingsOwnBoldIsItsLookAndAWordsOwnIsKept() throws {
        var fixture = W(W.p(W.r("The ", "<w:b/>") + W.r("Long", "<w:i/>") + W.r(" Night"), "<w:pStyle w:val=\"H1\"/>")
            + W.p(W.r("Said so."), "<w:pStyle w:val=\"Q\"/>"))
        fixture.styles = W.style("H1", "heading 1", "<w:rPr><w:b/></w:rPr>") + W.style("Q", "Quote", "<w:rPr><w:i/></w:rPr>")
        XCTAssertEqual(written(try fixture.read()), ["# The *Long* Night", "> Said so."])
    }

    func test_coloursAndFontsAreCountedOnceForEachStretch() throws {
        let document = try W(W.p(
            W.r("red", "<w:color w:val=\"FF0000\"/>") + W.r(" too", "<w:color w:val=\"FF0000\"/><w:b/>") + W.r(" plain ")
                + W.r("big", "<w:sz w:val=\"40\"/>") + W.r(" none", "<w:color w:val=\"auto\"/><w:highlight w:val=\"none\"/><w:rFonts w:hint=\"eastAsia\"/>")
        )).read()
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .formatting, count: 2)])
    }

    // MARK: - Lists

    private static let numbering = """
    <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl>\
    <w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%2)"/></w:lvl></w:abstractNum>\
    <w:abstractNum w:abstractNumId="2"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="&#8226;"/></w:lvl></w:abstractNum>\
    <w:abstractNum w:abstractNumId="3"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="upperRoman"/><w:pStyle w:val="H1"/><w:lvlText w:val="Chapter %1"/></w:lvl></w:abstractNum>\
    <w:num w:numId="1"><w:abstractNumId w:val="1"/></w:num><w:num w:numId="2"><w:abstractNumId w:val="2"/></w:num>\
    <w:num w:numId="3"><w:abstractNumId w:val="3"/></w:num>\
    <w:num w:numId="4"><w:abstractNumId w:val="1"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="1"/></w:lvlOverride></w:num>
    """

    private func item(_ text: String, _ num: Int, _ level: Int = 0) -> String {
        W.p(text.isEmpty ? "" : W.r(text), "<w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(num)\"/></w:numPr>")
    }

    func test_listsFollowTheirNumbering() throws {
        var fixture = W(item("oar", 1) + item("rope", 1, 1) + item("net", 1, 1) + item("", 1) + item("sail", 1)
            + W.p(W.r("Then:")) + item("salt", 1) + item("again", 4) + item("tar", 2) + item("not a list", 0) + item("nor this", 99))
        fixture.numbering = Self.numbering
        let document = try fixture.read()
        XCTAssertEqual(roles(document).filter { $0 != .possibleSceneBreak }, [
            .listItem(level: 0, number: 1), .listItem(level: 1, number: 1), .listItem(level: 1, number: 2),
            .listItem(level: 0, number: 2), .body, .listItem(level: 0, number: 3), .listItem(level: 0, number: 1),
            .listItem(level: 0, number: nil), .body, .body,
        ])
        // The second level's letters.
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .formatting, count: 1)])
    }

    func test_aNumberPastAnyListsIsBroughtWithinReach() throws {
        for (start, first) in [("\(Int.max)", 1_000_000), ("\(Int.min)", 0), ("-3", 0), ("9\(Int.max)", 1)] {
            for place in ["<w:start w:val=\"1\"/><w:numFmt w:val=\"decimal\"/><w:lvlText w:val=\"%1.\"/>", "<w:startOverride w:val=\"1\"/>"] {
                var fixture = W(item("oar", 4) + item("rope", 4))
                let changed = place.replacingOccurrences(of: "w:val=\"1\"", with: "w:val=\"\(start)\"")
                fixture.numbering = Self.numbering.replacingOccurrences(of: place, with: changed)
                XCTAssertNotEqual(fixture.numbering, Self.numbering)
                if place.contains("%1.") { fixture.body = item("oar", 1) + item("rope", 1) }
                XCTAssertEqual(roles(try fixture.read()), [
                    .listItem(level: 0, number: first), .listItem(level: 0, number: first + 1),
                ], start)
            }
        }
        // Numbers that are names of a list, a level or an outline and no count.
        let odd = W.p(W.r("a"), "<w:outlineLvl w:val=\"\(Int.max)\"/><w:numPr><w:ilvl w:val=\"\(Int.max)\"/><w:numId w:val=\"\(Int.max)\"/></w:numPr>")
        XCTAssertEqual(roles(try W(odd).read()), [.body])
    }

    /// Word types nothing: the words "Chapter I" are only in the numbering.
    func test_wordsMadeByNumberingAreWritten() throws {
        var fixture = W(W.styled("H1", "The Quay") + W.p("", "<w:pStyle w:val=\"H1\"/>") + W.p(W.r("Rain.")))
        fixture.numbering = Self.numbering
        fixture.styles = W.style("H1", "heading 1", "<w:pPr><w:numPr><w:numId w:val=\"3\"/></w:numPr></w:pPr>")
        XCTAssertEqual(written(try fixture.read()), ["# Chapter I The Quay", "# Chapter II", "Rain."])
    }

    // MARK: - Tables

    func test_aPlainTableIsAPipeTable() throws {
        let document = try W(W.table([
            [W.p(W.r("Boat")), W.p(W.r("Crew"))],
            [W.p(W.r("Gannet")), W.p(W.r("two")) + W.p(W.r("or three"))],
        ])).read()
        XCTAssertEqual(roles(document), [.table(rows: [
            [[ImportedRun(text: "Boat")], [ImportedRun(text: "Crew")]],
            [[ImportedRun(text: "Gannet")], [ImportedRun(text: "two\nor three")]],
        ])])
        XCTAssertEqual(document.losses.all, [])
    }

    func test_mergedCellsAreFilledOutAndTold() throws {
        let wide = "<w:tbl><w:tr><w:tc><w:tcPr><w:gridSpan w:val=\"2\"/></w:tcPr>\(W.p(W.r("Both")))</w:tc></w:tr>"
            + "<w:tr><w:tc><w:tcPr><w:vMerge/></w:tcPr>\(W.p(W.r("kept")))</w:tc><w:tc>\(W.p(W.r("b")))</w:tc></w:tr></w:tbl>"
        let document = try W(wide).read()
        XCTAssertEqual(roles(document), [.table(rows: [
            [[ImportedRun(text: "Both")], []], [[ImportedRun(text: "kept")], [ImportedRun(text: "b")]],
        ])])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .tables, count: 1)])
        let silly = try W(wide.replacingOccurrences(of: "\"2\"", with: "\"999999999\"")).read()
        guard case .table(let rows) = silly.paragraphs[0].role else { return XCTFail("no table") }
        XCTAssertLessThan(rows[0].count, 100)
    }

    func test_aTableUsedAsABoxOrHoldingATableIsWrittenOutAsParagraphs() throws {
        let inner = W.table([[W.p(W.r("x")), W.p(W.r("y"))]])
        let document = try W(W.table([[W.p(W.r("One.")) + W.p(W.r("Two."))]])
            + W.table([[W.p(W.r("Left.")), W.p(W.r("Right.")) + inner + W.p("")]])).read()
        XCTAssertEqual(texts(document), ["One.", "Two.", "Left.", "Right.", "xy"])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .tables, count: 2)])
    }

    // MARK: - Tracked changes

    func test_theTextIsTheOriginalAndAReplacementIsOneChange() throws {
        let document = try W(W.p(W.r("The ") + W.del("grey") + W.ins(W.r("green"), at: "2026-03-01T09:01:00Z") + W.r(" sea ")
            + W.ins(W.r("quietly "), by: "Bo Marsh") + W.r("rose."))).read()
        XCTAssertEqual(texts(document), ["The grey sea rose."])
        XCTAssertEqual(document.changes.map(\.author), ["Ada Quill", "Bo Marsh"])
        XCTAssertEqual(document.changes[0].date, ISO8601DateFormatter().date(from: "2026-03-01T09:00:00Z"))
        let ids = document.changes.map(\.id)
        XCTAssertEqual(document.paragraphs[0].runs, [
            ImportedRun(text: "The "), ImportedRun(text: "grey", revision: .deleted(change: ids[0])),
            ImportedRun(text: "green", revision: .inserted(change: ids[0])), ImportedRun(text: " sea "),
            ImportedRun(text: "quietly ", revision: .inserted(change: ids[1])), ImportedRun(text: "rose."),
        ])
    }

    func test_twoPeoplesChangesSideBySideAreTwo() throws {
        let document = try W(W.p(W.del("a") + W.ins(W.r("b"), by: "Bo Marsh"))).read()
        XCTAssertEqual(document.changes.map(\.author), ["Ada Quill", "Bo Marsh"])
    }

    func test_aMoveIsADeletionAndAnInsertion() throws {
        let author = "w:id=\"5\" w:author=\"Ada Quill\""
        let document = try W(W.p("<w:moveFrom \(author)>\(W.r("Early. "))</w:moveFrom>" + W.r("Middle. ")
            + "<w:moveTo \(author)>\(W.r("Early."))</w:moveTo>")).read()
        XCTAssertEqual(texts(document), ["Early. Middle."])
        XCTAssertEqual(document.changes.count, 2)
        XCTAssertNil(document.changes[0].date)
        XCTAssertEqual(document.paragraphs[0].runs.map(\.revision), [
            .deleted(change: document.changes[0].id), nil, .inserted(change: document.changes[1].id),
        ])
    }

    /// Inserted by one person and struck out by another: it is in neither the
    /// original nor the last version, and stays a change the writer can see.
    func test_textInsertedAndThenDeletedIsNotInTheOriginal() throws {
        let document = try W(W.p(W.r("a") + W.ins(W.del("b", by: "Bo Marsh")))).read()
        XCTAssertEqual(texts(document), ["a"])
        XCTAssertEqual(document.changes.map(\.author), ["Ada Quill"])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .changes, count: 1)])
    }

    func test_wholeParagraphsInsertedAndDeletedKeepTheirOwnPlace() throws {
        let document = try W(W.p(W.r("One."))
            + W.p(W.ins(W.r("New.")), W.mark("ins")) + W.p("", W.mark("ins"))
            + W.p(W.del("Old."), W.mark("del")) + W.p(W.r("Two."))).read()
        XCTAssertEqual(written(document), ["One.", "Old.", "Two."])
        XCTAssertEqual(document.changes.count, 1)
        XCTAssertEqual(effects(document), [.addAfter("New."), .removeParagraph])
    }

    /// Return pressed in the middle of a paragraph, and not yet accepted.
    func test_anInsertedParagraphMarkIsOneParagraphUntilItIsAccepted() throws {
        let document = try W(W.p(W.r("One. "), W.mark("ins")) + W.p(W.ins(W.r("Mid.")), W.mark("ins"))
            + W.p(W.r("Two."))).read()
        XCTAssertEqual(written(document), ["One. Two."])
        XCTAssertEqual(effects(document), [.replace(range: 0..<9, with: "One.\n\nMid.\n\nTwo.", isWhole: true)])
        XCTAssertEqual(document.changes.count, 1)
    }

    func test_aDeletedParagraphMarkIsTwoParagraphsUntilItIsAccepted() throws {
        let document = try W(W.p(W.r("One, ") + W.del("gone."), W.mark("del")) + W.p(W.del("Lost."), W.mark("del"))
            + W.p(W.del("And ") + W.r("two."))).read()
        XCTAssertEqual(written(document), ["One, gone.", "Lost.", "And two."])
        XCTAssertEqual(document.changes.count, 1)
        XCTAssertEqual(effects(document).count, 3)
        guard case .replace(_, let text, _) = effects(document)[0] else { return XCTFail("\(effects(document))") }
        XCTAssertTrue(text.hasSuffix("two."), text)
        XCTAssertEqual(effects(document).dropFirst(), [.removeParagraph, .removeParagraph])
        XCTAssertEqual(document.losses.all, [])
    }

    func test_aDeletedMarkBetweenAHeadingAndTextIsTold() throws {
        var fixture = W(W.p(W.r("Head"), "<w:pStyle w:val=\"H1\"/>" + W.mark("del")) + W.p(W.r("Body.")))
        fixture.styles = W.style("H1", "heading 1")
        let document = try fixture.read()
        XCTAssertEqual(written(document), ["# Head", "Body."])
        XCTAssertEqual(document.changes, [])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .changes, count: 1)])
    }

    func test_aTrackedChangeOfLookKeepsTheOriginalLookAndIsTold() throws {
        let change = "w:id=\"3\" w:author=\"Ada Quill\""
        let document = try W(W.p(W.r("Loud", "<w:b/><w:rPrChange \(change)><w:rPr><w:i/></w:rPr></w:rPrChange>")
            + W.r(" same", "<w:sz w:val=\"24\"/><w:rPrChange \(change)><w:rPr/></w:rPrChange>"))).read()
        XCTAssertEqual(document.paragraphs[0].runs, [ImportedRun(text: "Loud", traits: .italic), ImportedRun(text: " same")])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .changes, count: 1)])
    }

    func test_anInsertedTableRowIsLeftOutAndItsWordsCounted() throws {
        let row = "<w:tr><w:trPr><w:ins w:id=\"1\" w:author=\"Ada Quill\"/></w:trPr><w:tc>\(W.p(W.ins(W.r("two words"))))</w:tc><w:tc>\(W.p(""))</w:tc></w:tr>"
        let table = W.table([[W.p(W.r("a")), W.p(W.r("b"))]]).replacingOccurrences(of: "</w:tbl>", with: row + "</w:tbl>")
        let document = try W(table).read()
        XCTAssertEqual(roles(document), [.table(rows: [[[ImportedRun(text: "a")], [ImportedRun(text: "b")]]])])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .changes, count: 1, words: 2)])
    }

    // MARK: - Comments

    private func comment(_ id: Int, _ text: String, para: String, by author: String = "Cy Fenn") -> String {
        "<w:comment w:id=\"\(id)\" w:author=\"\(author)\" w:date=\"2026-02-03T04:05:06Z\">"
            + "<w:p w14:paraId=\"FFFF\(para)\">\(W.raw("<w:annotationRef/>"))\(W.r("First."))</w:p>"
            + "<w:p w14:paraId=\"\(para)\">\(W.r(text))</w:p></w:comment>"
    }

    private func start(_ id: Int) -> String { "<w:commentRangeStart w:id=\"\(id)\"/>" }
    private func end(_ id: Int) -> String { "<w:commentRangeEnd w:id=\"\(id)\"/>" }
    private func reference(_ id: Int) -> String { W.raw("<w:commentReference w:id=\"\(id)\"/>") }

    func test_aCommentKeepsItsWordsItsRepliesAndItsAuthor() throws {
        var fixture = W(W.p(W.r("The ") + start(0) + start(1) + W.r("old", "<w:b/>") + W.r(" boat") + end(0) + end(1)
            + reference(0) + reference(1) + W.r(" sank.")))
        fixture.comments = comment(0, "Which?", para: "0000000A") + comment(1, "The red one.", para: "0000000B", by: "Ada Quill")
        fixture.commentsExtended = "<w15:commentEx w15:paraId=\"0000000A\" w15:done=\"0\"/>"
            + "<w15:commentEx w15:paraId=\"0000000B\" w15:paraIdParent=\"0000000A\" w15:done=\"0\"/>"
        let document = try fixture.read()
        let date = ISO8601DateFormatter().date(from: "2026-02-03T04:05:06Z")
        XCTAssertEqual(document.comments, [ImportedComment(
            id: "0", author: "Cy Fenn", date: date, text: "First.\nWhich?",
            replies: [.init(author: "Ada Quill", date: date, text: "First.\nThe red one.")])])
        XCTAssertEqual(document.paragraphs[0].runs.map(\.comments), [[], ["0"], ["0"], []])
        XCTAssertEqual(MarkdownWriter.write(document).comments, [WrittenComment(comment: "0", paragraph: 0, range: 6..<16)])
        XCTAssertEqual(document.losses.all, [])
    }

    func test_aResolvedCommentIsCountedAndOnNoWords() throws {
        var fixture = W(W.p(start(0) + W.r("Fine.") + end(0) + reference(0)))
        fixture.comments = comment(0, "Settled now.", para: "0000000A")
        fixture.commentsExtended = "<w15:commentEx w15:paraId=\"0000000A\" w15:done=\"1\"/>"
        let document = try fixture.read()
        XCTAssertEqual(document.comments.map(\.isResolved), [true])
        XCTAssertEqual(document.paragraphs[0].runs, [ImportedRun(text: "Fine.")])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .resolvedComments, count: 1, words: 3)])
    }

    func test_aCommentOnNoWordsGoesOnTheWordBeforeItOrTheNextOne() throws {
        var fixture = W(W.p(W.r("The tide ") + reference(0) + W.r("rose.")) + W.p(reference(1)) + W.p(W.r("It fell.")))
        fixture.comments = comment(0, "a", para: "0000000A") + comment(1, "b", para: "0000000B")
        let runs = try fixture.read().paragraphs.map(\.runs)
        XCTAssertEqual(runs[0], [ImportedRun(text: "The "), ImportedRun(text: "tide", comments: ["0"]), ImportedRun(text: " rose.")])
        XCTAssertEqual(runs[1], [ImportedRun(text: "It", comments: ["1"]), ImportedRun(text: " fell.")])
    }

    func test_aCommentOverTwoParagraphsIsOnBoth() throws {
        var fixture = W(W.p(W.r("a") + start(0) + W.r("b")) + W.p(W.r("c") + end(0) + reference(0) + W.r("d")))
        fixture.comments = comment(0, "Hm.", para: "0000000A")
        XCTAssertEqual(try fixture.read().paragraphs.map { $0.runs.map(\.comments) }, [[[], ["0"]], [["0"], []]])
    }

    /// Its start is there and its end is not: Word marks no words for it.
    func test_aRangeThatNeverEndsDoesNotRunToTheEndOfTheFile() throws {
        var fixture = W(W.p(W.r("One ") + start(0) + reference(0) + W.r("two")) + W.p(W.r("three")))
        fixture.comments = comment(0, "Hm.", para: "0000000A")
        XCTAssertEqual(try fixture.read().paragraphs.flatMap { $0.runs.filter { !$0.comments.isEmpty }.map(\.text) }, ["One"])
    }

    func test_aCommentOnTextThatIsLeftOutIsTold() throws {
        let boxed = W.textBox(W.p(start(0) + W.r("Boxed in.") + end(0) + reference(0)))
        var fixture = W(W.p(W.r("Here.") + W.raw(boxed)))
        fixture.comments = comment(0, "Why?", para: "0000000A")
        let document = try fixture.read()
        XCTAssertEqual(document.comments, [])
        XCTAssertEqual(document.losses.all, [
            ImportLoss(kind: .textBoxes, count: 1, words: 2), ImportLoss(kind: .comments, count: 1, words: 2),
        ])
    }

    // MARK: - What is left out

    func test_onlyOneBranchOfAnAlternateIsRead() throws {
        let box = W.textBox(W.p(W.r("three boxed words")))
        let old = "<w:pict><v:shape><v:textbox><w:txbxContent>\(W.p(W.r("three boxed words")))</w:txbxContent></v:textbox></v:shape></w:pict>"
        let document = try W(W.p(W.r("Text.") + W.raw(
            "<mc:AlternateContent><mc:Choice Requires=\"wps\">\(box)</mc:Choice><mc:Fallback>\(old)</mc:Fallback></mc:AlternateContent>"
        )) + "<mc:AlternateContent><mc:Choice Requires=\"w14\">\(W.p(W.r("New.")))</mc:Choice><mc:Fallback>\(W.p(W.r("Old.")))</mc:Fallback></mc:AlternateContent>"
            + W.p(W.raw("<mc:AlternateContent><mc:Fallback>\(W.t("Only."))</mc:Fallback></mc:AlternateContent>"))).read()
        XCTAssertEqual(texts(document), ["Text.", "New.", "Only."])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .textBoxes, count: 1, words: 3)])
    }

    func test_headersFootersAndDrawingsAreCountedWithTheirWords() throws {
        var fixture = W(W.p(W.r("Text.")
            + W.raw("<w:drawing><a:graphic><a:graphicData><wps:wsp/></a:graphicData></a:graphic></w:drawing>")
            + W.raw("<w:drawing><a:graphic><a:graphicData><c:chart r:id=\"chart\"/></a:graphicData></a:graphic></w:drawing>")
            + W.raw("<w:pict><v:shape><v:textpath string=\"DRAFT COPY\"/></v:shape></w:pict>")))
        fixture.media["word/header1.xml"] = Data(W.part("w:hdr", W.p(W.r("My Long") + W.raw("<w:tab/>") + W.r("Book"))).utf8)
        fixture.media["word/header2.xml"] = Data(W.part("w:hdr", W.p("")).utf8)
        fixture.media["word/footer1.xml"] = Data(W.part("w:ftr", W.p(W.r("Page 1"))).utf8)
        fixture.media["word/charts/chart1.xml"] = Data(W.part("c:chartSpace", "<a:t>Boats by year</a:t>").utf8)
        fixture.links = [
            .init(id: "h1", type: "header", target: "header1.xml"), .init(id: "h2", type: "header", target: "header2.xml"),
            .init(id: "f1", type: "footer", target: "/word/footer1.xml"), .init(id: "chart", type: "chart", target: "charts/chart1.xml"),
        ]
        let document = try fixture.read()
        XCTAssertEqual(texts(document), ["Text."])
        XCTAssertEqual(document.losses.count(.drawings), 3)
        XCTAssertEqual(words(document, .drawings), 5)
        XCTAssertEqual(document.losses.count(.headersAndFooters), 2)
        XCTAssertEqual(words(document, .headersAndFooters), 5)
    }

    func test_hiddenTextIsLeftOutAndItsWordsCounted() throws {
        let document = try W(W.p(W.r("Seen.") + W.r(" not seen here", "<w:vanish/>") + W.r(" Seen.", "<w:vanish w:val=\"0\"/>"))).read()
        XCTAssertEqual(texts(document), ["Seen. Seen."])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .hiddenText, count: 1, words: 3)])
    }

    func test_aPartInAnotherFormatIsTold() throws {
        let document = try W(W.p(W.r("a")) + "<w:altChunk r:id=\"x\"/>").read()
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .embedded, count: 1)])
    }

    // MARK: - Fields and links

    private func field(_ code: String, _ shown: String?) -> String {
        W.raw("<w:fldChar w:fldCharType=\"begin\"/>") + W.raw("<w:instrText>\(code)</w:instrText>")
            + (shown.map { W.raw("<w:fldChar w:fldCharType=\"separate\"/>") + $0 } ?? "")
            + W.raw("<w:fldChar w:fldCharType=\"end\"/>")
    }

    func test_aFieldGivesItsShownTextOnly() throws {
        let document = try W(W.p(W.r("See ") + field(" PAGEREF quay \\h ", W.r("12")) + W.r(", ")
            + "<w:fldSimple w:instr=\" DATE \">\(W.r("1 May"))</w:fldSimple>" + W.r(", ")
            + field(" IF 1 = 1 ", field(" TITLE ", W.r("inner")) + W.r(" outer")) + field(" XE \"Quay\" ", nil) + W.r("."))).read()
        XCTAssertEqual(texts(document), ["See 12, 1 May, inner outer."])
        XCTAssertEqual(document.losses.all, [])
    }

    func test_aFieldThatNeverEndsDoesNotSwallowTheRest() throws {
        let begin = W.raw("<w:fldChar w:fldCharType=\"begin\"/>")
        let document = try W(W.p(W.r("One. ") + begin + W.r("two words")) + W.p(W.r("Three."))
            + W.p(W.raw("<w:fldChar w:fldCharType=\"end\"/>") + W.r("Four."))).read()
        XCTAssertEqual(texts(document), ["One.", "Three.", "Four."])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .hiddenText, count: 1, words: 2)])
    }

    func test_linksAreCarriedByRelationshipAndByField() throws {
        let look = "<w:color w:val=\"1155CC\"/><w:u w:val=\"single\"/>"
        var fixture = W(W.p("<w:hyperlink r:id=\"out\">\(W.r("the quay", look))</w:hyperlink>" + W.r(" ")
            + field(" HYPERLINK \"https://example.org/b\" \\o \"tip\" ", W.r("the boat", look)) + W.r(" ")
            + "<w:hyperlink w:anchor=\"here\">\(W.r("below"))</w:hyperlink>" + W.r(" ")
            + "<w:hyperlink r:id=\"bad\">\(W.r("run me"))</w:hyperlink>"))
        fixture.links = [.init(id: "out", type: "hyperlink", target: "https://example.org/a", external: true),
                         .init(id: "bad", type: "hyperlink", target: "file:///etc/hosts", external: true)]
        let document = try fixture.read()
        XCTAssertEqual(document.paragraphs[0].runs, [
            ImportedRun(text: "the quay", link: "https://example.org/a"), ImportedRun(text: " "),
            ImportedRun(text: "the boat", link: "https://example.org/b"), ImportedRun(text: " below run me"),
        ])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .links, count: 2)])
    }

    // MARK: - Characters and wrappers

    func test_charactersThatAreElements() throws {
        let document = try W(W.p(W.raw(W.t("a") + "<w:tab/>" + W.t("b") + "<w:br/>" + W.t("c") + "<w:cr/>" + W.t("well")
            + "<w:noBreakHyphen/>" + W.t("worn sea") + "<w:softHyphen/>" + W.t("side ") + "<w:sym w:font=\"Wingdings\" w:char=\"F0E0\"/>"
            + "<w:sym w:font=\"Symbol\" w:char=\"F061\"/><w:sym w:font=\"Georgia\" w:char=\"00E9\"/>"
            + "<w:sym w:font=\"Webdings\" w:char=\"F021\"/><w:lastRenderedPageBreak/>" + "<w:t> trimmed\n </w:t>"))).read()
        XCTAssertEqual(texts(document), ["a\tb\nc\nwell-worn seaside \u{2192}\u{3B1}\u{E9}trimmed"])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .symbols, count: 1)])
    }

    func test_wrappersAreReadThrough() throws {
        func control(_ inside: String) -> String { "<w:sdt><w:sdtPr><w:text/></w:sdtPr><w:sdtContent>\(inside)</w:sdtContent></w:sdt>" }
        let smart = "<w:smartTag w:element=\"place\"><w:smartTagPr/>\(W.r("Skye"))</w:smartTag>"
        let row = "<w:tbl>" + control("<w:tr>" + control("<w:tc>\(W.p(W.r("in")))</w:tc>") + "<w:tc>\(W.p(W.r("out")))</w:tc></w:tr>") + "</w:tbl>"
        let document = try W(control(W.p(W.r("Held. ") + control(W.r("Kept. ")) + smart))
            + "<w:customXml w:element=\"x\">\(W.p(W.r("Mine.")))</w:customXml>" + W.r("Loose.") + row
            + W.p("<w:unheardOf>\(W.r("Still here."))</w:unheardOf>")).read()
        XCTAssertEqual(texts(document), ["Held. Kept. Skye", "Mine.", "Loose.", "inout", "Still here."])
    }

    func test_equationsAndRubyKeepTheirWords() throws {
        let document = try W(W.p("<m:oMath><m:r><m:t>x+y</m:t></m:r></m:oMath>" + W.raw(
            "<w:ruby><w:rubyPr/><w:rt>\(W.r("over it"))</w:rt><w:rubyBase>\(W.r(" base"))</w:rubyBase></w:ruby>"))).read()
        XCTAssertEqual(texts(document), ["x+y base"])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .formatting, count: 2, words: 2)])
    }

    // MARK: - Pictures

    func test_picturesFollowTheirTextAndNothingOutsideTheFileIsFetched() throws {
        var fixture = W(W.p(W.r("Look:") + W.raw(W.picture("one")) + W.r(" there.") + W.raw(W.picture("two")))
            + W.p(W.raw(W.picture("one"))) + W.p(W.raw(W.picture("web", attribute: "r:link")) + W.raw(W.picture("web"))
                + W.raw(W.picture("gone")) + W.raw(W.picture("metafile")) + W.raw(W.picture("climbs"))))
        fixture.media = ["word/media/image1.png": W.png, "word/media/photo.txt": W.jpeg, "word/media/i.emf": Data([1, 0, 0, 0])]
        fixture.links = [
            .init(id: "one", type: "image", target: "media/image1.png"), .init(id: "two", type: "image", target: "/word/media/photo.txt"),
            .init(id: "web", type: "image", target: "http://127.0.0.1:1/x.png", external: true),
            .init(id: "metafile", type: "image", target: "media/i.emf"),
            .init(id: "climbs", type: "image", target: "../../../../../../etc/hosts"),
        ]
        let document = try fixture.read()
        XCTAssertEqual(document.images.map(\.data), [W.png, W.jpeg])
        XCTAssertEqual(document.images.map(\.fileExtension), ["png", "jpg"])
        let ids = document.images.map(\.id)
        XCTAssertEqual(roles(document), [.body, .image(id: ids[0]), .image(id: ids[1]), .image(id: ids[0])])
        XCTAssertFalse(ids.contains { $0.contains("/") || $0.contains(".") })
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .images, count: 5)])
    }

    /// A target that climbs is still only a name among the zip's own entries.
    func test_aClimbingTargetFindsAnEntryOrNothing() throws {
        var fixture = W(W.p(W.raw(W.picture("up"))))
        fixture.media = ["media/a.png": W.png]
        fixture.links = [.init(id: "up", type: "image", target: "../media/a.png")]
        XCTAssertEqual(try fixture.read().images.map(\.data), [W.png])
    }

    // MARK: - Footnotes

    func test_footnotesAndEndnotesKeepTheirPlaceAndTheirText() throws {
        var fixture = W(W.p(W.r("Sea") + W.raw("<w:footnoteReference w:id=\"2\"/>") + W.r(" and sky")
            + W.raw("<w:endnoteReference w:id=\"2\"/>") + W.r(".")))
        fixture.footnotes = "<w:footnote w:type=\"separator\" w:id=\"-1\">\(W.p(W.raw("<w:separator/>")))</w:footnote>"
            + "<w:footnote w:id=\"2\">\(W.p(W.raw("<w:footnoteRef/>") + W.r(" Salt", "<w:i/>")))\(W.p(W.r("Twice.")))</w:footnote>"
            + "<w:footnote w:id=\"3\">\(W.p(W.r("Nobody points here.")))</w:footnote>"
        fixture.endnotes = "<w:endnote w:id=\"2\">\(W.p(W.r("Blue.")))</w:endnote>"
        let document = try fixture.read()
        XCTAssertEqual(written(document), ["Sea[^1] and sky[^2].", "[^1]: *Salt*  \n    Twice.", "[^2]: Blue."])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .footnotes, count: 1, words: 3)])
    }

    // MARK: - Every shape of package

    func test_anotherPrefixTheStrictNamespaceAndAnotherPathReadTheSame() throws {
        var fixture = W(W.p(W.r("Same.", "<w:b/>")))
        fixture.documentPath = "word/document2.xml"
        XCTAssertEqual(written(try fixture.read()), ["**Same.**"])
        let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        for (old, new) in [(word, "http://purl.oclc.org/ooxml/wordprocessingml/main"), ("w:", "ns0:")] {
            let parts = fixture.parts.map { part -> (path: String, data: Data) in
                guard part.path == "word/document2.xml" else { return part }
                return (part.path, Data(String(decoding: part.data, as: UTF8.self)
                    .replacingOccurrences(of: old, with: new).replacingOccurrences(of: "xmlns:w=", with: "xmlns:ns0=\"\(word)\" xmlns:w=").utf8))
            }
            XCTAssertEqual(written(try WordReader.read(W.zip(parts))), ["**Same.**"], new)
        }
    }

    func test_aMissingOptionalPartIsNoError() throws {
        let bare = try W.zip([("word/document.xml", Data(W.part("w:document", "<w:body>\(W.styled("Heading1", "Alone"))</w:body>").utf8))])
        XCTAssertEqual(roles(try WordReader.read(bare)), [.heading(level: 1)])
    }

    // MARK: - Refusals

    func test_whatIsNotAWordFileIsRefusedWithItsReason() throws {
        XCTAssertEqual(refusal(Data("just words".utf8)), .notWord)
        XCTAssertEqual(refusal(try W.zip([("readme.txt", Data("hello".utf8))])), .notWord)
        let sheet = W.relationships([.init(id: "r", type: "officeDocument", target: "xl/workbook.xml")])
        XCTAssertEqual(refusal(try W.zip([("_rels/.rels", Data(sheet.utf8)), ("xl/workbook.xml", Data("<workbook/>".utf8))])), .notWord)
        XCTAssertFalse(ImportRefusal.allCases.contains { $0.message.isEmpty })
    }

    func test_aFileOfficeLockedWithAPasswordSaysSo() {
        var locked = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + Data(count: 600)
        locked += Data("EncryptedPackage".utf8.flatMap { [$0, 0] })
        XCTAssertEqual(refusal(locked), .passwordProtected)
    }

    /// The zip's own directory, patched: a locked entry, and one that says it
    /// unpacks to more than any document does.
    func test_aLockedOrHugeEntryIsRefusedBeforeItIsUnpacked() throws {
        func patched(_ offset: Int, _ byte: UInt8) throws -> Data {
            var bytes = [UInt8](try W(W.p(W.r("One."))).data())
            for i in 0..<(bytes.count - 46) where Array(bytes[i..<(i + 4)]) == [0x50, 0x4B, 1, 2] { bytes[i + offset] |= byte }
            return Data(bytes)
        }
        XCTAssertEqual(refusal(try patched(8, 1)), .passwordProtected)
        XCTAssertEqual(refusal(try patched(27, 0x20)), .tooLarge)
    }

    func test_aPartThatWillNotParseIsRefusedAndNeverHalfRead() throws {
        var fixture = W(W.p(W.r("One.")) + W.p(W.r("Two.")))
        fixture.styles = W.style("H1", "heading 1")
        for path in ["word/document.xml", "word/styles.xml", "word/_rels/document.xml.rels"] {
            let parts = fixture.parts.map { ($0.path, $0.path == path ? $0.data.dropLast(20) : $0.data) }
            XCTAssertEqual(refusal(try W.zip(parts)), .damaged, path)
        }
    }

    func test_aFileWithADTDIsRefusedSoNoEntityIsEverRead() throws {
        let secret = TestTemp.root.appendingPathComponent("secret-\(UUID().uuidString)")
        try Data("stolen".utf8).write(to: secret)
        let document = { (dtd: String, text: String) in
            Data("<?xml version=\"1.0\"?>\(dtd)<w:document \(W.names)><w:body>\(W.p("<w:r><w:t>\(text)</w:t></w:r>"))</w:body></w:document>".utf8)
        }
        for data in [
            document("<!DOCTYPE d [<!ENTITY e SYSTEM \"\(secret.absoluteString)\">]>", "&e;"),
            document("<!DOCTYPE d [<!ENTITY a \"ha\"><!ENTITY b \"&a;&a;&a;&a;&a;&a;&a;&a;&a;\">]>", "&b;"),
            Data(String(decoding: document("", "x"), as: UTF8.self)
                .replacingOccurrences(of: "?>", with: " encoding=\"UTF-7\"?>").utf8),
            document("<!DOCTYPE d SYSTEM \"\(secret.absoluteString)\">", "&e;"),
            document("<!DOCTYPE d [<!ENTITY % p SYSTEM \"\(secret.absoluteString)\"> %p;]>", "x"),
        ] {
            let text = String(decoding: data, as: UTF8.self)
            for encoded in [data, text.data(using: .utf16)!, text.data(using: .utf16BigEndian)!, text.data(using: .utf32)!] {
                XCTAssertEqual(refusal(try W.zip([("word/document.xml", encoded)])), .damaged, text)
            }
        }
    }

    func test_aPartInUTF16IsRead() throws {
        let part = W.part("w:document", "<w:body>\(W.p(W.r("Caf\u{E9}.")))</w:body>").replacingOccurrences(of: "UTF-8", with: "UTF-16")
        XCTAssertEqual(texts(try WordReader.read(W.zip([("word/document.xml", part.data(using: .utf16)!)]))), ["Caf\u{E9}."])
    }

    /// On a thread with a background queue's small stack, where the sheet reads.
    func test_nestingIsReadToTheCapAndRefusedPastItAndNeverACrash() throws {
        func read(_ open: String, _ close: String, _ times: Int) throws -> Result<[String], Error> {
            let body = String(repeating: open, count: times) + "<w:t>x</w:t>" + String(repeating: close, count: times)
            let data = try W(body).data()
            nonisolated(unsafe) var result: Result<[String], Error> = .success([])
            let done = DispatchSemaphore(value: 0)
            let thread = Thread {
                result = Result { try WordReader.read(data).paragraphs.map(\.plainText) }
                done.signal()
            }
            thread.stackSize = 512 * 1024
            thread.start()
            done.wait()
            return result
        }
        // `w:document`, `w:body` and the `w:t` are three of the depth.
        for (open, close, levels) in [
            ("<w:tbl><w:tr><w:tc>", "</w:tc></w:tr></w:tbl>", 3), ("<w:sdt><w:sdtContent>", "</w:sdtContent></w:sdt>", 2),
            ("<w:customXml>", "</w:customXml>", 1), ("<w:p><w:ins>", "</w:ins></w:p>", 2),
            ("<w:p><w:r><w:pict><w:txbxContent>", "</w:txbxContent></w:pict></w:r></w:p>", 4),
            ("<w:p><w:r>", "</w:r></w:p>", 2), ("<mc:AlternateContent><mc:Choice>", "</mc:Choice></mc:AlternateContent>", 2),
            ("<w:p><w:hyperlink><w:smartTag>", "</w:smartTag></w:hyperlink></w:p>", 3),
        ] {
            let fits = (ImportXML.maxDepth - 3) / levels
            guard case .success = try read(open, close, fits) else { XCTFail("refused \(fits) of \(open)"); continue }
            for past in [fits + 1, 50_000] {
                guard case .failure(let error) = try read(open, close, past) else { XCTFail("read \(past) of \(open)"); break }
                XCTAssertEqual(error as? ImportRefusal, .tooDeep, open)
            }
        }
    }

    func test_stylesThatGoRoundInARingAreReadOnce() throws {
        var fixture = W(W.styled("A", "Round."))
        fixture.styles = W.style("A", "A", basedOn: "B") + W.style("B", "B", basedOn: "A", "<w:rPr><w:i/></w:rPr>")
        var few = WordPackage.Limits()
        few.units = 2_000 // so that going round for ever would be refused
        XCTAssertEqual(written(try fixture.read(few)), ["*Round.*"])
    }

    // MARK: - Files made to cost more than they hold

    private func refusal(_ fixture: WordFixture, _ change: (inout WordPackage.Limits) -> Void) throws -> ImportRefusal? {
        var limits = WordPackage.Limits()
        change(&limits)
        do { _ = try fixture.read(limits); return nil }
        catch { return error as? ImportRefusal }
    }

    func test_aPartPastTheByteLimitIsRefused() throws {
        let fixture = W(W.p(W.r(String(repeating: "wave ", count: 1_000))))
        XCTAssertNil(try refusal(fixture) { $0.partBytes = 8_000 })
        XCTAssertEqual(try refusal(fixture) { $0.partBytes = 4_000 }, .tooLarge)
    }

    /// Few bytes, and a tree of many times that.
    func test_elementsAndTheirAttributesAreCountedAcrossEveryPart() throws {
        let empty = String(repeating: "<w:p/>", count: 400)
        XCTAssertNil(try refusal(W(empty)) { $0.units = 3_000 })
        XCTAssertEqual(try refusal(W(empty)) { $0.units = 1_000 }, .tooLarge)
        XCTAssertEqual(try refusal(W(empty)) { $0.units = 2_000 }, .tooLarge, "the paragraphs made of them")
        let text = W(W.p(W.r(String(repeating: "wave ", count: 8_000))))
        XCTAssertNil(try refusal(text) { $0.units = 12_000 })
        XCTAssertEqual(try refusal(text) { $0.units = 5_000 }, .tooLarge)

        let attributes = (0..<400).map { "w:a\($0)=\"\"" }.joined(separator: " ")
        XCTAssertNil(try refusal(W("<w:p \(attributes)/>")) { $0.units = 600 })
        XCTAssertEqual(try refusal(W("<w:p \(attributes)/>")) { $0.units = 300 }, .tooLarge)

        var both = W(empty)
        both.media["word/header1.xml"] = Data(W.part("w:hdr", empty).utf8)
        XCTAssertNil(try refusal(both) { $0.units = 3_000 }, "nothing names the header")
        both.links = [.init(id: "h", type: "header", target: "header1.xml")]
        XCTAssertEqual(try refusal(both) { $0.units = 3_000 }, .tooLarge)
        XCTAssertNil(try refusal(both) { $0.units = 4_500 })
    }

    /// However many relationships lead to a part, and however they spell it.
    func test_onePartIsReadOnceHoweverItIsNamed() throws {
        var fixture = W(W.p(W.r("Text.") + ["c1", "c2", "c3"].map {
            W.raw("<w:drawing><a:graphic><a:graphicData><c:chart r:id=\"\($0)\"/></a:graphicData></a:graphic></w:drawing>")
        }.joined() + W.raw(W.picture("p1")) + W.raw(W.picture("p2"))))
        fixture.media = [
            "word/header1.xml": Data(W.part("w:hdr", W.p(W.r("Three plain words"))).utf8),
            "word/charts/chart1.xml": Data(W.part("c:chartSpace", "<a:t>Boats by year</a:t>").utf8),
            "word/media/image1.png": W.png,
        ]
        let headers = ["header1.xml", "HEADER1.xml", "./header1.xml", "/word/header1.xml", "../word/%68eader1.xml"]
        fixture.links = headers.enumerated().map { .init(id: "h\($0.offset)", type: "header", target: $0.element) } + [
            .init(id: "c1", type: "chart", target: "charts/chart1.xml"), .init(id: "c2", type: "chart", target: "Charts/chart1.xml"),
            .init(id: "c3", type: "chart", target: "charts/./chart%31.xml"),
            .init(id: "p1", type: "image", target: "media/image1.png"), .init(id: "p2", type: "image", target: "MEDIA/image1.png"),
        ]
        let document = try fixture.read()
        XCTAssertEqual(document.losses.all, [
            ImportLoss(kind: .drawings, count: 3, words: 3), ImportLoss(kind: .headersAndFooters, count: 1, words: 3),
        ])
        XCTAssertEqual(document.images.count, 1)
        XCTAssertEqual(document.paragraphs.filter { $0.role == .image(id: "image1") }.count, 2)
    }

    /// A name in the zip may itself hold a percent sign.
    func test_anEntrysOwnSpellingIsTriedFirst() throws {
        var fixture = W(W.p(W.raw(W.picture("p"))))
        fixture.media = ["word/media/a%20b.png": W.png]
        fixture.links = [.init(id: "p", type: "image", target: "media/a%20b.png")]
        XCTAssertEqual(try fixture.read().images.count, 1)
    }

    func test_aPartWithTooManyRelationshipsIsRefused() throws {
        var fixture = W(W.p(W.r("Text.")))
        fixture.links = (0..<20).map { .init(id: "l\($0)", type: "hyperlink", target: "https://example.org/\($0)", external: true) }
        XCTAssertNil(try refusal(fixture) { $0.links = 20 })
        XCTAssertEqual(try refusal(fixture) { $0.links = 19 }, .tooLarge)
    }

    /// One wide row makes every other row as wide.
    func test_aTablesEmptyCellsAreCounted() throws {
        let wide = "<w:tr>" + String(repeating: "<w:tc><w:tcPr><w:gridSpan w:val=\"63\"/></w:tcPr></w:tc>", count: 10) + "</w:tr>"
        let rows = String(repeating: "<w:tr><w:tc>\(W.p(W.r("a")))</w:tc><w:tc/></w:tr>", count: 20)
        let fixture = W("<w:tbl>\(wide)\(rows)</w:tbl>")
        XCTAssertNil(try refusal(fixture) { $0.units = 20_000 })
        XCTAssertEqual(try refusal(fixture) { $0.units = 5_000 }, .tooLarge)
    }

    /// Long words the file holds once and shows at every paragraph or link.
    func test_textRepeatedByReferenceIsCounted() throws {
        let long = String(repeating: "wave ", count: 2_000)
        var numbered = W(String(repeating: W.p("", "<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"3\"/></w:numPr>"), count: 100))
        numbered.numbering = Self.numbering.replacingOccurrences(of: "Chapter", with: long)
        var linked = W(W.p(String(repeating: "<w:hyperlink r:id=\"l\">\(W.r("a"))</w:hyperlink>\(W.r("b"))", count: 100)))
        linked.links = [.init(id: "l", type: "hyperlink", target: "https://example.org/" + long.replacingOccurrences(of: " ", with: ""), external: true)]
        for fixture in [numbered, linked] {
            XCTAssertNil(try refusal(fixture) { $0.units = 100_000 })
            XCTAssertEqual(try refusal(fixture) { $0.units = 3_000 }, .tooLarge)
        }
    }

    func test_tooManyCommentsOnTheSameWordsAreRefused() throws {
        func fixture(_ body: String) -> WordFixture {
            var fixture = W(W.p(body))
            fixture.comments = (0..<6).map { comment($0, "Hm.", para: "0000000\($0)") }.joined()
            return fixture
        }
        let ids = Array(0..<6)
        let over = ids.map(start).joined() + W.r("word") + ids.map(end).joined()
        let after = W.r("word") + ids.map(reference).joined(), before = ids.map(reference).joined() + W.r("word")
        for body in [over, after, before] {
            XCTAssertNil(try refusal(fixture(body)) { $0.commentsTogether = 6 }, body)
            XCTAssertEqual(try refusal(fixture(body)) { $0.commentsTogether = 5 }, .tooLarge, body)
        }
        let apart = ids.map { W.r("word\($0) ") + reference($0) }.joined()
        let again = String(repeating: start(0), count: 9) + W.r("word") + end(0)
        for body in [apart, again] { XCTAssertNil(try refusal(fixture(body)) { $0.commentsTogether = 5 }, body) }
    }

    /// The writer writes a paragraph, or a list, again for each change in it.
    func test_aLongStretchWithManyChangesIsCounted() throws {
        let changed = W.r(String(repeating: "wave ", count: 40)) + W.ins(W.r("new "))
        var list = W(String(repeating: W.p(changed, "<w:numPr><w:numId w:val=\"2\"/></w:numPr>"), count: 40))
        list.numbering = Self.numbering
        for fixture in [W(W.p(String(repeating: changed, count: 40))), list] {
            XCTAssertNil(try refusal(fixture) { $0.units = 40_000 })
            XCTAssertEqual(try refusal(fixture) { $0.units = 10_000 }, .tooLarge)
        }
        // More than the writer places it only counts, which costs nothing.
        let past = W(W.p(String(repeating: W.r("wave ") + W.ins(W.r("new ")), count: 1_000)))
        XCTAssertNil(try refusal(past) { $0.units = 60_000 })
        let apart = W(String(repeating: W.p(changed), count: 40))
        XCTAssertNil(try refusal(apart) { $0.units = 10_000 })
    }

    /// Each looks back for a word past the same inserted runs.
    func test_lookingBackForACommentsWordIsCounted() throws {
        let inserted = W.ins((0..<200).map { W.r("a", $0 % 2 == 0 ? "<w:b/>" : "") }.joined())
        var fixture = W(W.p(W.r("word") + inserted + (0..<9).map(reference).joined()))
        fixture.comments = (0..<9).map { comment($0, "Hm.", para: "0000000\($0)") }.joined()
        XCTAssertNil(try refusal(fixture) { $0.units = 6_000 })
        XCTAssertEqual(try refusal(fixture) { $0.units = 4_000 }, .tooLarge)
    }

    /// Text under many comments costs its length once for each of them.
    func test_longTextUnderManyCommentsIsCounted() throws {
        var fixture = W(W.p((0..<6).map(start).joined() + W.r(String(repeating: "wave ", count: 20_000)) + (0..<6).map(end).joined()))
        fixture.comments = (0..<6).map { comment($0, "Hm.", para: "0000000\($0)") }.joined()
        XCTAssertNil(try refusal(fixture) { $0.units = 80_000 })
        XCTAssertEqual(try refusal(fixture) { $0.units = 40_000 }, .tooLarge)
    }

    /// Each answers the other; both are still read, once.
    func test_commentsThatAnswerEachOtherInARingAreBothKept() throws {
        var fixture = W(W.p(W.r("a") + reference(0) + W.r(" b") + reference(1)))
        fixture.comments = comment(0, "One.", para: "0000000A") + comment(1, "Two.", para: "0000000B")
        fixture.commentsExtended = "<w15:commentEx w15:paraId=\"0000000A\" w15:paraIdParent=\"0000000B\"/>"
            + "<w15:commentEx w15:paraId=\"0000000B\" w15:paraIdParent=\"0000000A\"/>"
        var few = WordPackage.Limits()
        few.units = 2_000 // so that going round for ever would be refused
        let comments = try fixture.read(few).comments
        XCTAssertEqual(comments.map(\.text) + comments.flatMap { $0.replies.map(\.text) }, ["First.\nOne.", "First.\nTwo."])
    }

    // MARK: - No word lost untold

    /// Every word of the file is one of its own kind (`w17`), so each is found
    /// by name: in the writing, in a note, or counted among the losses.
    func test_everyWordIsWrittenOrCounted() throws {
        var n = 0
        func w(_ count: Int = 1) -> String { (0..<count).map { _ in n += 1; return "w\(n)" }.joined(separator: " ") }
        var fixture = W("")
        fixture.styles = W.style("H1", "heading 1") + W.style("T", "Title")
        fixture.body = W.styled("T", w(2)) + W.p(W.r(w()) + W.del(" " + w()) + W.ins(W.r(" " + w(2))) + W.r(" " + w()))
            + W.p(W.r(w()), W.mark("del")) + W.p(W.r(w(2) + " "), W.mark("ins")) + W.p(W.r(w()))
            + W.p(W.r(w()) + W.raw(W.textBox(W.p(W.r(w(3))) + W.p(W.r(w())))) + W.r(" " + w(2), "<w:vanish/>"))
            + W.table([[W.p(W.r(w())), W.p(W.r(w()))], [W.p(W.r(w())) + W.p(W.r(w(2))), W.table([[W.p(W.r(w()))]])]])
            + W.table([[W.p(W.r(w())), W.p(W.r(w(2)))]])
            + W.p(field(" X ", W.r(w())) + W.raw("<w:fldChar w:fldCharType=\"begin\"/>") + W.r(w(2)))
            + W.p(W.r(w()) + W.raw("<w:footnoteReference w:id=\"1\"/>") + W.raw("<w:commentReference w:id=\"0\"/>"))
            + W.styled("H1", w(3)) + "<w:ins><w:p>\(W.r(w()))</w:p></w:ins>"
        fixture.footnotes = "<w:footnote w:id=\"1\">\(W.p(W.r(w(2))))</w:footnote><w:footnote w:id=\"9\">\(W.p(W.r(w(4))))</w:footnote>"
        fixture.comments = "<w:comment w:id=\"0\">\(W.p(W.r(w(2))))</w:comment><w:comment w:id=\"5\">\(W.p(W.r(w(3))))</w:comment>"
        fixture.media["word/header1.xml"] = Data(W.part("w:hdr", W.p(W.r(w(3)))).utf8)
        fixture.links = [.init(id: "h", type: "header", target: "header1.xml")]
        let document = try fixture.read()

        let writing = MarkdownWriter.write(document)
        let changed = writing.changes.map { change -> String in
            switch change.effect {
            case .replace(_, let text, _), .addAfter(let text): return text
            case .removeParagraph: return ""
            }
        }
        let all = ([writing.text] + changed + document.comments.map(\.text)).joined(separator: " ")
        let found = Set(all.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let missing = (1...n).filter { !found.contains("w\($0)") }
        XCTAssertGreaterThan(missing.count, 0)
        XCTAssertEqual(missing.count, document.losses.all.reduce(0) { $0 + $1.words }, "\(missing) \(document.losses.all)")
    }
}
