import XCTest
import MaughamCore
@testable import Maugham

/// Where a file splits, what its pieces are called, and what looks like a script.
final class ImportPartsTests: XCTestCase {

    private func text(_ text: String) throws -> ImportedDocument { try PlainTextReader.read(Data(text.utf8)) }
    private func markdown(_ text: String) throws -> ImportedDocument {
        try PlainTextReader.passingThrough(Data(text.utf8), format: .markdown)
    }

    /// The first line of each part.
    private func openings(_ document: ImportedDocument, _ name: String = "x.txt") -> [String] {
        let marked = document.markingParts(fileName: name)
        return marked.parts.map { marked.paragraphs[$0.paragraphs.lowerBound].plainText }
    }

    private let body = "The tide went out past the bell and did not come back until the evening of the next day."

    // MARK: - Labels

    func test_aLabelIsALineThatIsOnlyOne() {
        for line in ["Chapter 7", "CHAPTER SEVEN", "chapter vii.", "Part Two", "Book 3:", "Chapter Twenty-One", "Chapter twenty one", "7", "12.",
                     "Seven", "VII", "Prologue", "EPILOGUE", "  Chapter 1  "] {
            XCTAssertNotNil(ChapterLabel(line), line)
        }
        for line in ["Chapter 7 began badly", "Chapter 7: The Net", "Chapter", "Part of it", "Seven.", "seven boats", "1987", "ix", "IIX", "MIXED", "Two, three",
                     "“One”", "", "Part", "Book", "Chapter the last"] {
            XCTAssertNil(ChapterLabel(line), line)
        }
    }

    func test_twoLabelsSplitAFileAndOneDoesNot() throws {
        XCTAssertEqual(openings(try text("Chapter One\n\n\(body)\n\nChapter Two\n\n\(body)")), ["Chapter One", "Chapter Two"])
        XCTAssertEqual(openings(try text("\(body)\n\nChapter One\n\n\(body)")), [body])
        XCTAssertEqual(openings(try text("The Net\n\nPrologue\n\n\(body)\n\n1\n\n\(body)\n\n2\n\n\(body)\n\nEpilogue\n\n\(body)")),
                       ["The Net", "Prologue", "1", "2", "Epilogue"])
        XCTAssertEqual(openings(try markdown("Chapter 1\n\n\(body)\n\nChapter 2\n\n\(body)")), ["Chapter 1", "Chapter 2"])
    }

    func test_aLabelWithTextRightUnderItIsCutFromIt() throws {
        let document = try text("Chapter 1\nThe Net\n\n\(body)\n\nChapter 2\nThe Bell\n\n\(body)")
        XCTAssertEqual(openings(document), ["Chapter 1", "Chapter 2"])
        XCTAssertEqual(document.markingParts(fileName: "x").paragraphs.map(\.plainText),
                       ["Chapter 1", "The Net", body, "Chapter 2", "The Bell", body])
    }

    func test_aListOfChaptersIsNotAPieceForEach() throws {
        XCTAssertEqual(openings(try text("Chapter 1\n\nChapter 2\n\nChapter 1\n\n\(body)\n\nChapter 2\n\n\(body)")), ["Chapter 1", "Chapter 2"])
        XCTAssertEqual(openings(try text("Part One\n\nChapter 1\n\n\(body)\n\nChapter 2\n\n\(body)")), ["Part One", "Chapter 2"])
    }

    /// Bare numbers are chapters only where they count.
    func test_numbersThatDoNotCountAreText() throws {
        XCTAssertEqual(openings(try text("\(body)\n\nThree\n\n\(body)\n\nTwo\n\n\(body)\n\nOne\n\n\(body)")).count, 1)
        XCTAssertEqual(openings(try text("\(body)\n\nOne\n\nTwo\n\nThree\n\n\(body)")).count, 1)
        // A page's number falls in the middle of a sentence.
        let half = "The tide went out past the bell and it did not come back in the morning, or on the day that"
        XCTAssertEqual(openings(try text("\(half)\n\n1\n\n\(half)\n\n2\n\n\(half)\n\n3\n\n\(body)")).count, 1)
        XCTAssertEqual(openings(try text("1\n\n\(body)\n\n2\n\n\(body)\n\n1\n\n\(body)")), ["1", "2", "1"])
    }

    // MARK: - Markdown headings

    func test_aMarkdownFileSplitsAtItsTopHeadingsThatRepeat() throws {
        let file = "# The Net\n\nA note.\n\n## One\nRain fell.\n### Later\nMore.\n\n## Two\n\n```\n## not one\n```"
        XCTAssertEqual(openings(try markdown(file)), ["# The Net", "## One", "## Two"])
        XCTAssertEqual(openings(try markdown("# The Net\n\n## One\n\nRain.")), ["# The Net"])
        // Cut apart, it is still the file.
        let marked = try markdown(file).markingParts(fileName: "x.md")
        XCTAssertEqual(MarkdownWriter.write(marked).text, file)
        XCTAssertEqual(MarkdownWriter.write(marked).paragraphs, try markdown(file).paragraphs.map(\.plainText))
    }

    func test_aFountainFileIsNeverCut() throws {
        let script = try PlainTextReader.passingThrough(Data("# One\n\nChapter 1\n\nMara mends a net.\n\n# Two\n\nChapter 2\n\nShe goes.".utf8), format: .fountain)
        XCTAssertEqual(script.markingParts(fileName: "x.fountain"), script)
    }

    // MARK: - Titles

    func test_aFileNameIsTidied() {
        for (name, title) in [
            ("The Net.docx", "The Net"), ("The Net (1).docx", "The Net"), ("The Net(12).txt", "The Net"), ("the_long_net.rtf", "the long net"),
            ("Mara_s Net.docx", "Mara’s Net"), ("Nets_ A History.docx", "Nets: A History"), ("Won_t They.docx", "Won’t They"),
            ("Nets_.docx", "Nets"), (".docx", "Untitled"), ("___.txt", "Untitled"), ("Vol. 2", "Vol. 2"), ("Net v1.2.docx", "Net v1.2"),
        ] {
            XCTAssertEqual(ImportTitle.tidied(name), title, name)
        }
    }

    func test_aFirstLineMatchesItsFileNameButForWhatDriveChanged() {
        for (line, name) in [
            ("Mara’s Net", "Mara_s Net.docx"), ("Nets: A History", "Nets_ A History (1).docx"), ("The Net", "the net.docx"),
            ("The Net", "The Net(2).txt"), ("  The  Net ", "The Net.docx"), ("The Net (1)", "The Net (1).docx"), ("Mara's Net", "Mara’s Net.docx"),
            ("The Long Net", "the_long_net.txt"),
        ] {
            XCTAssertTrue(ImportTitle.matches(line, fileName: name), line)
        }
        for (line, name) in [("The Net.", "The Net.docx"), ("The Nets", "The Net.docx"), ("The Net", "The Nets.docx"), ("Maras Net", "Mara_s Net.docx"), ("The Net?", "The Net!.docx"), ("The-Net", "The Net.docx"), ("", ".docx")] {
            XCTAssertFalse(ImportTitle.matches(line, fileName: name), line)
        }
    }

    func test_aTitleOnTheLineAboveTheTextIsCutFromIt() throws {
        let marked = try text("The Net\nby Ada Quill\n\n\(body)").markingParts(fileName: "The Net.txt")
        XCTAssertEqual(marked.paragraphs.map(\.plainText), ["The Net", "by Ada Quill", body])
    }

    // MARK: - Script or prose

    private func suggests(_ lines: String) throws -> Bool {
        let document = try text(lines)
        return ScriptShape.suggests(document, document.paragraphs.indices)
    }

    func test_aScriptIsSuggested() throws {
        XCTAssertTrue(try suggests("INT. BOATHOUSE - DAY\n\nMara mends a net.\n\nMARA\nIt’s late.\n\nJONAH\nNo.\n\nEXT. PIER - NIGHT\n\nA bell."))
        XCTAssertTrue(try suggests("MARA\nIt’s late.\n\nJONAH (O.S.)\nNo.\n\nMARA (CONT’D)\nGo home.\n\nJONAH\n(quietly)\nIn a while."), "a play")
        XCTAssertTrue(try suggests("PAGE ONE\n\nPanel 1\n\nA pier at night.\n\nPanel 2: The bell.\n\nMARA\nLate.\n\nPage 2 (four panels)\n\nPanel 1\n\nRain."), "a comic")
        // Every line set apart by a blank, as many files are.
        XCTAssertTrue(try suggests("INT. BOATHOUSE - DAY\n\nMARA\n\nIt’s late.\n\nJONAH\n\nNo.\n\nMARA\n\nGo home."))
    }

    func test_proseVerseAndOutlinesAreNot() throws {
        XCTAssertFalse(try suggests("“It’s late,” Mara said.\n\n“No,” said Jonah.\n\n“GO HOME!”\n\nHe went. INT. was painted on the door.\n\n\(body)"), "dialogue")
        XCTAssertFalse(try suggests("THE TIDE\n\nLow and slow\nthe water goes\nout to the bell\n\nTHE BELL\n\nIt rings\nfor nobody\n\nTHE PIER\n\nLong\nas a year"), "verse")
        XCTAssertFalse(try suggests("CHARACTERS\n\nMARA\nA net maker, forty.\n\nJONAH\nHer brother.\n\nSETTING\nA harbour.\n\nTHEME\nWhat is owed.\n\nPLOT\nMara leaves."), "an outline")
        XCTAssertFalse(try suggests("STOP!\nHe stopped.\n\nWAIT, MARA\nShe waited.\n\nSTOP!\nHe went on.\n\nWAIT, MARA\nShe did not."), "shouting")
        XCTAssertFalse(try suggests("Int. was painted on the door.\n\nExt. was painted on the other."))
        XCTAssertFalse(try suggests("Page 4 was missing.\n\nPanel members voted.\n\nPage 5 was not.\n\nPage 6 had a stain."))
        XCTAssertFalse(try suggests(""))
        XCTAssertFalse(try suggests(Array(repeating: "潮水\nThe tide.\n\n钟声\nThe bell.", count: 3).joined(separator: "\n\n")), "letters with no capitals")
        // Two headings quoted in a long story do not make it one.
        let long = Array(repeating: body, count: 200).joined(separator: "\n\n")
        XCTAssertFalse(try suggests("INT. BOATHOUSE - DAY\n\n\(long)\n\nEXT. PIER - DAY\n\n\(long)"))
    }
}
