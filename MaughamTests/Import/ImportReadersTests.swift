import XCTest
@testable import Maugham

/// Which reader a file goes to, and what is refused.
final class ImportReadersTests: XCTestCase {

    static func file(_ name: String, _ data: Data) -> ImportFile {
        ImportFile(name: name, modified: nil, data: data, topLevel: URL(fileURLWithPath: "/chosen"))
    }

    private func read(_ name: String, _ text: String) throws -> ImportedDocument {
        try ImportReaders.read(Self.file(name, Data(text.utf8)))
    }

    private func words(_ name: String, _ data: Data) throws -> [String] {
        try ImportReaders.read(Self.file(name, data)).paragraphs.map(\.plainText)
    }

    private func refusal(_ name: String, _ data: Data) -> ImportRefusal? {
        do { _ = try ImportReaders.read(Self.file(name, data)); return nil }
        catch { return error as? ImportRefusal }
    }

    private let rtf = #"{\rtf1\ansi Plain words\par}"#

    func test_aDocThatIsReallyRTFReadsAsRTF() throws {
        XCTAssertEqual(try words("old.doc", Data(rtf.utf8)), ["Plain words"])
        XCTAssertEqual(try words("no extension", Data(rtf.utf8)), ["Plain words"])
    }

    func test_aWordFileIsReadByItsContentWhateverItsName() throws {
        let data = try WordFixture("<w:p><w:r><w:t>Invented line</w:t></w:r></w:p>").data()
        XCTAssertEqual(try words("story.txt", data), ["Invented line"])
    }

    func test_aPagesFileIsAnsweredFromItsName() {
        XCTAssertEqual(refusal("draft.pages", Data()), .pagesDocument)
        XCTAssertEqual(refusal("draft.pages", Data([0x50, 0x4B, 3, 4])), .pagesDocument)
        XCTAssertTrue(ImportRefusal.pagesDocument.message.contains("Export To ▸ Word"))
    }

    func test_finalDraftIsReadByItsContentWhateverItsName() throws {
        var older = FinalDraftFixture(.init(.scene, "INT. PIER"), .init(.dialogue, "Rain."))
        let old = older.data()
        older.layout = .single
        let xml = FinalDraftXMLFixture(FinalDraftXMLFixture.line("Scene Heading", "INT. PIER") + FinalDraftXMLFixture.line("Dialogue", "Rain."))
        let bare = String(xml.text.drop { $0 != "\n" })
        XCTAssertTrue(bare.hasPrefix("\n<FinalDraft"), "premise: no declaration")
        // Two bytes a letter, each way round, with a mark of which and without.
        let text = xml.text.replacingOccurrences(of: "UTF-8", with: "UTF-16")
        var wide: [Data] = []
        for (mark, encoding) in [(Data([0xFF, 0xFE]), String.Encoding.utf16LittleEndian), (Data([0xFE, 0xFF]), .utf16BigEndian)] {
            let plain = try XCTUnwrap(text.data(using: encoding)), undeclared = try XCTUnwrap(bare.data(using: encoding))
            wide += [plain, mark + plain, mark + undeclared]
        }
        let narrow = [old, older.data(), xml.data, Data("\u{FEFF}\(xml.text)".utf8), Data(bare.utf8)]
        for data in narrow + wide {
            for name in ["s.fdr", "s.fdx", "s.fdxt", "s.FDR", "s", "s.txt", "s.docx", "s.doc", "s.rtf", "s.md"] {
                XCTAssertEqual(try ImportReaders.read(Self.file(name, data)).paragraphs.map(\.scriptLine), [.sceneHeading(number: nil), .dialogue], name)
            }
        }
        // And what only has its name is read by its bytes too.
        XCTAssertEqual(try words("s.fdr", Data(rtf.utf8)), ["Plain words"])
    }

    func test_whatOnlySaysItIsFinalDraftIsToldWhy() throws {
        XCTAssertEqual(refusal("s.fdr", Data([3, 0, 0])), .oldFinalDraft)
        XCTAssertEqual(refusal("s.fdr", Data("INT. PIER".utf8)), .oldFinalDraft)
        XCTAssertEqual(refusal("s.fdx", Data("INT. PIER".utf8)), .damaged)
        XCTAssertEqual(refusal("s.fdxt", Data("<?xml version=\"1.0\"?><opml/>".utf8)), .notFinalDraft)
        XCTAssertEqual(refusal("s", Data("<?xml version=\"1.0\"?><FinalDraft/>".utf8)), .damaged)
        // Text about one is text.
        XCTAssertEqual(try words("s.txt", Data("It starts with <?xml?> and then <FinalDraft>.".utf8)), ["It starts with <?xml?> and then <FinalDraft>."])
    }

    func test_bytesThatAreNoDocumentAndNoTextAreRefused() {
        var noise = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
        XCTAssertEqual(refusal("mystery", noise), .notText)
        XCTAssertEqual(refusal("mystery.txt", noise), .notText)
        XCTAssertEqual(refusal("mystery.doc", noise), .notText)
        noise = Data("{rtf broken".utf8)
        XCTAssertEqual(refusal("broken.rtf", noise), .damaged)
    }

    func test_aLockedWordFileIsSaidToBeLockedAndNotReadAsAnOldDoc() {
        var data = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + Data(repeating: 0, count: 600)
        data += Data("EncryptedPackage".utf8.flatMap { [$0, 0] })
        XCTAssertEqual(refusal("locked.docx", data), .passwordProtected)
    }

    /// The writer's memory grows with one paragraph, cell or footnote, and not
    /// with how many of them there are.
    func test_oneEnormousParagraphIsRefusedWhateverTheFormat() throws {
        typealias W = WordFixture
        func refusal(_ name: String, _ data: Data) -> ImportRefusal? {
            do { _ = try ImportReaders.read(Self.file(name, data), longestParagraph: 40); return nil }
            catch { return error as? ImportRefusal }
        }
        let fits = String(repeating: "wave ", count: 7) + "wave.", past = fits + "."
        func note(_ text: String) throws -> Data {
            var fixture = W(W.p(W.r("a") + W.raw("<w:footnoteReference w:id=\"1\"/>")))
            fixture.footnotes = "<w:footnote w:id=\"1\">\(W.p(W.r(text)))</w:footnote>"
            return try fixture.data()
        }
        for (text, answer) in [(fits, nil), (past, ImportRefusal.tooLarge)] {
            XCTAssertEqual(refusal("a.txt", Data("Dusk.\n\n\(text)\n\nDawn.".utf8)), answer)
            XCTAssertEqual(refusal("a.docx", try W(W.p(W.r("Dusk.")) + W.p(W.r(text))).data()), answer)
            XCTAssertEqual(refusal("a.docx", try W(W.table([[W.p(W.r("a")), W.p(W.r(text))]])).data()), answer, "a cell")
            XCTAssertEqual(refusal("a.docx", try note(text)), answer, "a footnote")
        }
        XCTAssertNil(refusal("a.txt", Data(String(repeating: fits + "\n\n", count: 9).utf8)))
        XCTAssertNil(refusal("a.docx", try W(W.table([[W.p(W.r(fits)), W.p(W.r(fits))], [W.p(W.r(fits)), W.p(W.r(fits))]])).data()))
    }

    func test_markdownAndFountainPassThrough() throws {
        let markdown = "# A *head*\r\n\r\nLine one  \r\nline two\r\n\r\n- a\r\n- b\r\n"
        let document = try read("n.md", markdown)
        XCTAssertEqual(document.paragraphs.map(\.role), [.verbatim, .verbatim, .verbatim])
        XCTAssertEqual(MarkdownWriter.write(document).text, "# A *head*\n\nLine one  \nline two\n\n- a\n- b")
        XCTAssertEqual(try read("n.markdown", markdown), document)
    }

    func test_fountainKeepsItsHeldBlankInsideASpeech() throws {
        let script = "INT. ROOM - DAY\n\nANA\nFirst.\n  \nSecond.\n\nShe leaves."
        let document = try read("s.fountain", script)
        XCTAssertEqual(document.paragraphs.map(\.plainText),
                       ["INT. ROOM - DAY", "ANA\nFirst.\n  \nSecond.", "She leaves."])
        XCTAssertEqual(ScriptTextWriter.write(document).text, script)
    }
}
