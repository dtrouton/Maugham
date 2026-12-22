import XCTest
@testable import Maugham

/// Text files: their encodings, their line ends and the lines a wrapper made.
final class PlainTextReaderTests: XCTestCase {

    private func read(_ data: Data, _ name: String = "t.txt") throws -> ImportedDocument {
        try ImportReaders.read(ImportReadersTests.file(name, data))
    }

    private func read(_ text: String) throws -> ImportedDocument { try read(Data(text.utf8)) }

    private func texts(_ document: ImportedDocument) -> [String] { document.paragraphs.map(\.plainText) }

    private let quoted = "\u{201C}Stay\u{201D} \u{2014} she said, it\u{2019}s late."

    func test_utf8AndUTF16ByMarkOrByValidity() throws {
        for data in [
            Data(quoted.utf8),
            Data([0xEF, 0xBB, 0xBF]) + Data(quoted.utf8),
            quoted.data(using: .utf16)!,
            Data([0xFE, 0xFF]) + quoted.data(using: .utf16BigEndian)!,
            quoted.data(using: .utf16LittleEndian)!,
            quoted.data(using: .utf16BigEndian)!,
        ] {
            XCTAssertEqual(texts(try read(data)), [quoted])
        }
    }

    func test_bareCarriageReturnsMeanMacRoman() throws {
        let data = (quoted + "\rNext.\r").data(using: .macOSRoman)!
        XCTAssertEqual(texts(try read(data)), [quoted + "\nNext."])
    }

    func test_otherwiseWindows1252() throws {
        XCTAssertEqual(texts(try read((quoted + "\r\nNext.\r\n").data(using: .windowsCP1252)!)),
                       [quoted + "\nNext."])
    }

    func test_allThreeLineEndsEndLines() throws {
        for end in ["\n", "\r\n", "\r"] {
            XCTAssertEqual(texts(try read(["one", "two", "", "three"].joined(separator: end))), ["one\ntwo", "three"])
        }
    }

    func test_aLineOfAWordProcessorsParagraphIsItsOwnParagraph() throws {
        let long = String(repeating: "invented words here ", count: 8).trimmingCharacters(in: .whitespaces)
        XCTAssertEqual(texts(try read("\(long)\nShort one.\n")), [long, "Short one."])
        XCTAssertTrue(try read("\(long)\nShort one.\n").losses.all.isEmpty)
    }

    func test_blankLinesPartParagraphsAndALongRunOfThemIsAPossibleBreak() throws {
        let document = try read("one\n\ntwo\n\nthree\n\n\n\nfour")
        XCTAssertEqual(document.paragraphs.map(\.role), [.body, .body, .body, .possibleSceneBreak, .body])
    }

    func test_aFormFeedIsAPossibleBreak() throws {
        XCTAssertEqual(try read("one\n\u{0C}two").paragraphs.map(\.role), [.body, .possibleSceneBreak, .body])
    }

    /// Greedy wrapping at 60 columns.
    private func wrapped(_ text: String) -> String {
        var lines = [""]
        for word in text.split(separator: " ") {
            if lines[lines.count - 1].isEmpty { lines[lines.count - 1] = String(word) }
            else if lines[lines.count - 1].count + 1 + word.count <= 60 { lines[lines.count - 1] += " " + word }
            else { lines.append(String(word)) }
        }
        return lines.joined(separator: "\n")
    }

    private let prose = "the lighthouse keeper counted the gulls every morning and wrote the number "
        + "into a ledger that nobody had asked for, then he boiled water and stood by the window while "
        + "the kettle ticked, thinking about the ferry, which had not come on time since the spring and "
        + "which nobody on the island expected to come on time again before the winter was over"

    func test_aHardWrappedFileHasItsLinesJoinedAndSaysSo() throws {
        let text = wrapped(prose) + "\n\n" + wrapped(prose)
        let document = try read(text)
        XCTAssertEqual(texts(document), [prose, prose])
        XCTAssertEqual(document.losses.count(.joinedLines), text.split(separator: "\n").count - 2)
    }

    func test_verseIsNotJoined() throws {
        let verse = """
        The kettle ticked beside the harbour window through the night
        And no one came to tell the keeper of the hour,
        The gulls were counted twice and then as quickly
        Forgotten by the leaning and abandoned tower,
        A ledger lay upon the sill beside a candle
        With all its patient numbers slowly growing sour,
        The ferry would not come again to anybody
        Until the island had consumed its flour.
        """
        let document = try read(verse)
        XCTAssertEqual(texts(document), [verse])
        XCTAssertEqual(document.losses.count(.joinedLines), 0)
    }

    func test_aScriptIsNotJoined() throws {
        let script = """
        INT. LIGHTHOUSE - MORNING

        The keeper counts the gulls through a window crusted with salt.

        KEEPER
        Forty one. Forty two. That one has been here before.

        VISITOR
        How can you possibly know that about a gull?

        KEEPER
        He has opinions about the ferry.
        VISITOR
        Does he keep a ledger as well?
        KEEPER
        Everyone on this island keeps a ledger.
        """
        let document = try read(script)
        XCTAssertEqual(document.losses.count(.joinedLines), 0)
        XCTAssertTrue(texts(document).contains { $0.hasPrefix("KEEPER\nHe has opinions about the ferry.") })
    }

    func test_aZeroByteInAnEightBitFileIsNotText() {
        XCTAssertThrowsError(try read(Data("some words\0\0 and more words after".utf8))) {
            XCTAssertEqual($0 as? ImportRefusal, .notText)
        }
    }

    func test_anEmptyFileIsAnEmptyDocument() throws {
        XCTAssertTrue(try read(Data()).paragraphs.isEmpty)
    }

    func test_oldPaddingAtTheEndIsNotText() throws {
        XCTAssertEqual(texts(try read(Data("end.".utf8) + Data([0x1A, 0, 0, 0]))), ["end."])
    }
}
