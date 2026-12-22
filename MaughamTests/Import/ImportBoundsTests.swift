import AppKit
import XCTest
@testable import Maugham

/// A file made to cost far more than its size: each is refused, or read in time
/// that grows with the file.
final class ImportBoundsTests: XCTestCase {

    private func set(_ value: Int, _ at: Int, in data: inout Data) {
        for i in 0..<4 { data[at + i] = UInt8((value >> (8 * i)) & 0xFF) }
    }

    // MARK: - The container

    private var container: Data {
        CompoundFileFixture(streams: [("Small", Array(repeating: 7, count: 100)),
                                      ("Big", Array(repeating: 9, count: 5000))]).data()
    }

    func test_anHonestContainerIsRead() throws {
        let file = try XCTUnwrap(CompoundFile(container))
        XCTAssertEqual(file.stream("Small"), Array(repeating: 7, count: 100))
        XCTAssertEqual(file.stream("Big"), Array(repeating: 9, count: 5000))
    }

    func test_oneTableSectorListedTwiceIsRefused() {
        var data = container
        set(2, 0x2C, in: &data)
        set(0, 0x4C + 4, in: &data)
        XCTAssertNil(CompoundFile(data))
    }

    func test_moreTableSectorsThanTheFileHoldsIsRefused() {
        var data = container
        set(1000, 0x2C, in: &data)
        XCTAssertNil(CompoundFile(data))
    }

    func test_aListOfTableSectorsThatLoopsIsRefused() {
        var data = container
        let sector = (data.count - 512) / 512
        data += Data(repeating: 0xFF, count: 512)
        set(sector, data.count - 4, in: &data)
        set(sector, 0x44, in: &data)
        XCTAssertNil(CompoundFile(data))
    }

    func test_aSmallStreamThatLoopsIsRefused() throws {
        var data = container
        set(0, 3 * 512, in: &data) // the small table's first entry: itself
        XCTAssertNil(try XCTUnwrap(CompoundFile(data)).stream("Small"))
    }

    func test_aContainerWithNoWordStreamIsDamagedUnlessItIsAnotherApps() {
        for (name, wanted) in [("Workbook", ImportRefusal.notWord), ("Book", .notWord),
                               ("PowerPoint Document", .notWord), ("Junk", .damaged)] {
            let data = CompoundFileFixture(streams: [(name, [1, 2, 3])]).data()
            XCTAssertThrowsError(try AttributedReader.doc(data), name) { XCTAssertEqual($0 as? ImportRefusal, wanted, name) }
        }
    }

    // MARK: - A Word file's own tables

    private let text = Array("Body words.\rA note outside.\r".utf8)
    private let stories = [76: 12, 80: 16]

    private func asides(_ fixture: CompoundFileFixture) throws -> [(kind: ImportLoss.Kind, text: String)]? {
        DocBinary.asides(in: try XCTUnwrap(CompoundFile(fixture.data())))
    }

    func test_honestPiecesGiveTheNote() throws {
        XCTAssertEqual(try asides(.word(text, stories: stories))?.map(\.text), ["A note outside.\n"])
    }

    func test_piecesThatRepeatTheFileAreNotCounted() throws {
        let pieces = Array(repeating: (length: 200, offset: 0), count: 30)
        XCTAssertNil(try asides(.word(text, stories: [76: 12, 80: 5988], pieces: pieces)))
    }

    func test_aFileThatCannotBeCheckedSaysSoAndOneWithNothingOutsideNeedNot() throws {
        XCTAssertNil(try asides(.word(text, stories: stories, nFib: 101)))
        XCTAssertNil(try asides(.word(text, stories: stories, table: false)))
        XCTAssertNil(try asides(.word(text, stories: [76: 12, 80: 4000])))
        XCTAssertEqual(try asides(.word(text, stories: [76: 28], table: false))?.count, 0)
    }

    func test_aWordFileThatCannotBeCheckedIsReadAndTold() throws {
        let words = NSAttributedString(string: "Invented words for an unchecked file.\n")
        var data = try words.data(from: NSRange(location: 0, length: words.length),
                                  documentAttributes: [.documentType: NSAttributedString.DocumentType.docFormat])
        XCTAssertEqual(try AttributedReader.doc(data).losses.count(.unchecked), 0)
        let at = try XCTUnwrap(data.range(of: Data([0xEC, 0xA5]))).lowerBound
        data.replaceSubrange(at..<at + 64, with: Data(repeating: 0x5A, count: 64))
        let document = try AttributedReader.doc(data)
        XCTAssertEqual(document.losses.count(.unchecked), 1)
        XCTAssertEqual(document.paragraphs.map(\.plainText), ["Invented words for an unchecked file."])
    }

    // MARK: - Text kept outside the body

    private func lost(_ asides: [String], body: String) -> Int {
        var losses = ImportLosses()
        AttributedReader.count(asides.map { (.footnotes, $0) }, shown: body, into: &losses)
        return losses.all.reduce(0) { $0 + $1.words }
    }

    func test_aLineIsFoundOnlyAsWholeWordsInOrder() {
        let body = "one two three four two five"
        XCTAssertEqual(lost(["two three", "four two five", "one"], body: body), 0)
        XCTAssertEqual(lost(["three two"], body: body), 2)
        XCTAssertEqual(lost(["ne two"], body: body), 2)
        XCTAssertEqual(lost(["two fiv"], body: body), 2)
        XCTAssertEqual(lost(["two three four two three"], body: body), 5)
        XCTAssertEqual(lost(["two three\nnowhere"], body: body), 1)
    }

    func test_manyLinesAgainstALongBodyAreSearchedOnce() {
        func steps(_ size: Int) -> Int {
            var losses = ImportLosses()
            let line = String(repeating: "a ", count: 20) + "b"
            return AttributedReader.count(
                Array(repeating: (.footnotes, line), count: size / 100),
                shown: String(repeating: "a ", count: size), into: &losses)
        }
        let small = steps(2000), large = steps(8000)
        // A step or two for each word of the body, however many the lines.
        XCTAssertGreaterThanOrEqual(small, 2000)
        XCTAssertLessThanOrEqual(large, 3 * 8000)
        XCTAssertLessThanOrEqual(large, 5 * small)
    }

    // MARK: - RTF

    private func rtfRefusal(_ source: String, maxDepth: Int) -> ImportRefusal? {
        do { _ = try AttributedReader.rtf(Data(source.utf8), maxDepth: maxDepth); return nil }
        catch { return error as? ImportRefusal }
    }

    private func nested(_ depth: Int) -> String {
        "{\\rtf1 " + String(repeating: "{", count: depth - 1) + "word" + String(repeating: "}", count: depth)
    }

    private func isTooDeep(_ source: String, maxDepth: Int = RTFSource.maxDepth) -> Bool {
        RTFSource(Data(source.utf8), maxDepth: maxDepth).isTooDeep
    }

    func test_groupsNestedPastTheLimitAreRefused() {
        XCTAssertFalse(isTooDeep(nested(10), maxDepth: 10))
        XCTAssertTrue(isTooDeep(nested(11), maxDepth: 10))
        XCTAssertTrue(isTooDeep(nested(100_000)))
        // Cut off before closing: still too deep, not a file cut short.
        XCTAssertTrue(isTooDeep("{\\rtf1 " + String(repeating: "{", count: 50), maxDepth: 10))
        // The reader says so. A file this small is safe to hand on if it did not.
        XCTAssertEqual(rtfRefusal(nested(11), maxDepth: 10), .tooDeep)
    }

    /// The system never finishes a table nested a thousand million deep, so
    /// the large ones are only ever shown to `RTFSource`.
    func test_aTableNestedPastTheLimitIsRefused() {
        func table(_ depth: String) -> String { #"{\rtf1\pard\intbl\itap"# + depth + #" a\par}"# }
        XCTAssertFalse(isTooDeep(table("10"), maxDepth: 10))
        for value in ["11", "1000000000", "99999999999999999999"] {
            XCTAssertTrue(isTooDeep(table(value), maxDepth: 10), value)
        }
        XCTAssertEqual(rtfRefusal(table("11"), maxDepth: 10), .tooDeep)
    }

    func test_textUnderManyGroupsIsKeptOnce() {
        let source = "{\\rtf1 {\\footnote a " + String(repeating: "{x ", count: 30) + "word"
            + String(repeating: "}", count: 30) + "}}"
        let asides = RTFSource(Data(source.utf8)).asides
        XCTAssertEqual(asides.map(\.text), ["a " + String(repeating: "x ", count: 30) + "word"])
    }

    func test_numbersPastAnyFilesAreNotTrusted() {
        let bin = RTFSource(Data(#"{\rtf1 a \bin99999999999999999999 rest}"#.utf8))
        XCTAssertTrue(bin.isCutOff)
        let skip = RTFSource(Data(#"{\rtf1{\footnote\uc999999999 \u8212 "#.utf8)
            + Data(String(repeating: "word ", count: 20).utf8) + Data("}}".utf8))
        XCTAssertGreaterThan(skip.asides.first?.text.split(separator: " ").count ?? 0, 10)
    }

    // MARK: - The mapping

    private func table(_ cells: [(Int, Int)]) -> NSAttributedString {
        let table = NSTextTable()
        let out = NSMutableAttributedString()
        for (row, column) in cells {
            let style = NSMutableParagraphStyle()
            style.textBlocks = [NSTextTableBlock(table: table, startingRow: row, rowSpan: 1,
                                                 startingColumn: column, columnSpan: 1)]
            out.append(NSAttributedString(string: "c\(row)\(column)\n", attributes: [.paragraphStyle: style]))
        }
        return out
    }

    func test_aTableWhoseSquareIsFarLargerThanItsCellsIsReadAsText() {
        let cells = [(0, 0), (0, 1), (0, 2), (0, 3), (1, 0), (2, 0), (3, 0)]
        let kept = AttributedReader.document(from: table(cells), maxCells: 16)
        XCTAssertEqual(kept.losses.count(.tables), 0)
        let flat = AttributedReader.document(from: table(cells), maxCells: 15)
        XCTAssertEqual(flat.losses.count(.tables), 1)
        XCTAssertEqual(flat.paragraphs.map(\.plainText), cells.map { "c\($0.0)\($0.1)" })
    }

    func test_aListNumberNearTheLimitDoesNotOverflow() {
        let list = NSTextList(markerFormat: NSTextList.MarkerFormat("{decimal}."), options: 0)
        list.startingItemNumber = Int.max
        let style = NSMutableParagraphStyle()
        style.textLists = [list]
        let text = NSAttributedString(string: "one\ntwo\n", attributes: [.paragraphStyle: style])
        let roles = AttributedReader.document(from: text).paragraphs.map(\.role)
        XCTAssertEqual(roles, [.listItem(level: 0, number: 999_999), .listItem(level: 0, number: 999_999)])
    }

    func test_piecesOfOneLookAreOneRun() {
        let text = NSMutableAttributedString()
        let red = NSAttributedString(string: "ab ", attributes: [.foregroundColor: NSColor.red])
        let dark = NSAttributedString(string: "gh ", attributes: [.foregroundColor: NSColor.black])
        for _ in 0..<100 { text.append(red); text.append(dark) }
        let runs = AttributedReader.document(from: text).paragraphs.first?.runs
        XCTAssertEqual(runs?.map(\.text), [String(repeating: "ab gh ", count: 100)])
    }

    // MARK: - Fields in an old Word file

    private func doc(_ string: String) throws -> Data {
        let text = NSAttributedString(string: string)
        return try text.data(from: NSRange(location: 0, length: text.length),
                             documentAttributes: [.documentType: NSAttributedString.DocumentType.docFormat])
    }

    private func field(_ code: String, _ result: String?) -> String {
        "\u{13}\(code)" + (result.map { "\u{14}\($0)" } ?? "") + "\u{15}"
    }

    func test_aFieldsCodeIsNotTextAndItsLinkIsKept() throws {
        let link = field(" HYPERLINK \"https://example.com/p\" \u{01}", "linked")
        let document = try AttributedReader.doc(try doc("Before \(link) after.\n"))
        XCTAssertEqual(document.paragraphs.map(\.plainText), ["Before linked after."])
        XCTAssertEqual(document.paragraphs[0].runs.first { $0.link != nil }?.text, "linked")
        XCTAssertEqual(document.paragraphs[0].runs.first { $0.link != nil }?.link, "https://example.com/p")
        XCTAssertTrue(document.losses.all.isEmpty)
    }

    func test_aLinkThatIsNotAWebAddressIsCounted() throws {
        let link = field(" HYPERLINK \"file:///tmp/x\" ", "there")
        let document = try AttributedReader.doc(try doc("Go \(link).\n"))
        XCTAssertEqual(document.paragraphs.map(\.plainText), ["Go there."])
        XCTAssertEqual(document.losses.count(.links), 1)
    }

    func test_otherFieldsShowTheirResultAlone() throws {
        let document = try AttributedReader.doc(try doc(
            "Page \(field(" PAGE ", "7")) of it\(field(" XE \"gulls\" ", nil)) and PAGE typed.\n"))
        XCTAssertEqual(document.paragraphs.map(\.plainText), ["Page 7 of it and PAGE typed."])
    }

    /// The writer may type what looks like a field. Only what the file itself
    /// does not hold as text is taken out.
    func test_typedWordsThatMatchAFieldStay() throws {
        let document = try AttributedReader.doc(try doc("A \(field(" PAGE ", "7")) then  PAGE 7 typed.\n"))
        XCTAssertEqual(document.paragraphs.map(\.plainText), ["A 7 then  PAGE 7 typed."])
    }

    func test_aTypedCopyOfAFieldsCodeStays() throws {
        let code = " HYPERLINK \"https://example.com/p\" "
        let document = try AttributedReader.doc(try doc("\(code)linked, typed. \(field(code, "linked")) real.\n"))
        XCTAssertEqual(document.paragraphs.map(\.plainText),
                       ["HYPERLINK \"https://example.com/p\" linked, typed. linked real."])
        XCTAssertEqual(document.paragraphs[0].runs.filter { $0.link != nil }.map(\.text), ["linked"])
    }

    func test_aFieldInsideAFieldLeaksNoCode() throws {
        let inner = field(" PAGE ", "3")
        let document = try AttributedReader.doc(try doc(
            "A \(field(" IF \(inner) = 3 ", "yes")) B \(field(" TOC ", "see \(field(" XE \"x\" ", nil))here")) C.\n"))
        XCTAssertEqual(document.paragraphs.map(\.plainText), ["A yes B see here C."])
    }

    func test_aFieldThatNeverEndsHidesNoWords() throws {
        let document = try AttributedReader.doc(try doc("Kept \u{13} every word.\n"))
        XCTAssertEqual(document.paragraphs.map(\.plainText), ["Kept  every word."])
    }

    /// No real sample holds a picture: these are the characters that anchor one.
    func test_picturesTheSystemDropsAreCounted() throws {
        let document = try AttributedReader.doc(try doc(
            "A \u{01} drawn \u{08} thing \(field(" HYPERLINK \"https://example.com/p\" \u{01}", "here")).\n"))
        XCTAssertEqual(document.losses.count(.images), 2)
    }
}
