import XCTest
import MaughamCore
@testable import Maugham

/// Words a reader or a writer lost, changed or kept without saying so.
final class ImportLostWordsTests: XCTestCase {

    private typealias W = WordFixture

    private func texts(_ document: ImportedDocument) -> [String] { document.paragraphs.map(\.plainText) }
    private func words(_ document: ImportedDocument, _ kind: ImportLoss.Kind) -> Int? {
        document.losses.all.first { $0.kind == kind }?.words
    }
    private func rtf(_ body: String) throws -> ImportedDocument {
        try AttributedReader.rtf(Data((#"{\rtf1\ansi\ansicpg1252 "# + body).utf8))
    }

    // MARK: - Old Word's characters

    /// An old Word file as the system writes it, with the words in bold, italics
    /// and struck through, whose properties are then made deleted, inserted and
    /// hidden: the same length, in the file's own runs.
    private func doc(_ text: String, deleted: String? = nil, inserted: String? = nil, hidden: String? = nil) throws -> Data {
        let string = NSMutableAttributedString(string: text)
        let looks: [(String?, [NSAttributedString.Key: Any], UInt8, UInt8)] = [
            (deleted, [.font: NSFont(name: "Times-Bold", size: 12)!], 0x35, 0x00),
            (inserted, [.font: NSFont(name: "Times-Italic", size: 12)!], 0x36, 0x01),
            (hidden, [.strikethroughStyle: 1], 0x37, 0x3C),
        ]
        for (word, attributes, _, _) in looks {
            if let word { string.addAttributes(attributes, range: (text as NSString).range(of: word)) }
        }
        var data = try string.data(from: NSRange(location: 0, length: string.length),
                                   documentAttributes: [.documentType: NSAttributedString.DocumentType.docFormat])
        for (word, _, from, to) in looks where word != nil {
            var patched = 0
            while let at = data.range(of: Data([from, 0x08, 0x01])) {
                data.replaceSubrange(at, with: [to, 0x08, 0x01])
                patched += 1
            }
            XCTAssertGreaterThan(patched, 0, "the fixture has no such run to patch")
        }
        return data
    }

    func test_anOldWordFileWithTrackedChangesIsReadAsItWasBeforeThemAndSaysSo() throws {
        let document = try AttributedReader.doc(try doc(
            "The gull struck landed and newly added sat.\n", deleted: "struck ", inserted: "newly added "))
        XCTAssertEqual(texts(document), ["The gull struck landed and sat."])
        XCTAssertEqual(document.losses.count(.changes), 2)
        XCTAssertEqual(words(document, .changes), 2)
        XCTAssertEqual(document.losses.count(.missing), 0)
    }

    func test_anOldWordFilesHiddenWordsAreCounted() throws {
        let document = try AttributedReader.doc(try doc("A lamp secret bright flame burned.\n", hidden: "secret bright "))
        XCTAssertEqual(texts(document), ["A lamp flame burned."])
        XCTAssertEqual(words(document, .hiddenText), 2)
        XCTAssertEqual(document.losses.count(.missing), 0)
        XCTAssertEqual(document.losses.count(.changes), 0)
    }

    func test_anOrdinaryOldWordFileHasNoWordMissing() throws {
        let document = try AttributedReader.doc(try doc("Plain words, one after another’s 3rd.\nMore.\n"))
        XCTAssertEqual(document.losses.all, [])
    }

    func test_wordsTheSystemDidNotGiveAreCounted() {
        XCTAssertEqual(AttributedReader.missing(of: "one two two three, fourteen", in: "three. one two fourteen"), 1)
        XCTAssertEqual(AttributedReader.missing(of: "a b", in: "\t1.\ta b"), 0)
    }

    // MARK: - RTF

    func test_rtfTrackedInsertionsAreLeftOutAndCounted() throws {
        let document = try rtf(#"The old {\revised new shiny }word \deleted gone \deleted0 stays\revised  indeed\revised0 .\par}"#)
        XCTAssertEqual(texts(document), ["The old word gone stays."])
        XCTAssertEqual(words(document, .changes), 3)
    }

    func test_rtfHiddenTextIsLeftOutAndCounted() throws {
        let document = try rtf(#"a \v hidden\'20words\par more\v0  b {\v never} c\v tail\plain  d\par}"#)
        XCTAssertEqual(texts(document), ["a  b  c d"])
        XCTAssertEqual(words(document, .hiddenText), 5)
    }

    func test_rtfTextAfterAnEarlyClosingBraceIsReadOrTold() throws {
        let read = try rtf(#"one\par} two\par three\par}"#)
        XCTAssertEqual(texts(read), ["one", "two", "three"])
        XCTAssertEqual(read.losses.all, [])
        let told = try rtf("one\\par}junk words \u{0}\u{0}")
        XCTAssertEqual(texts(told), ["one"])
        XCTAssertEqual(words(told, .missing), 2)
    }

    /// Counted, never timed: the file is answered for once, however many
    /// braces too many it has, and only a few of them are borne.
    func test_rtfBracesTooManyAreAnsweredForOnceAndOnlyAFewBorne() {
        for body in [String(repeating: "}", count: 1_000_000), String(repeating: "}\\par ", count: 150_000) + "}"] {
            let data = Data((#"{\rtf1 one\par"# + body).utf8)
            let source = RTFSource(data)
            XCTAssertLessThanOrEqual(source.lookedAhead, 3 * data.count)
            XCTAssertLessThan(source.cleaned.count, 200)
        }
    }

    func test_rtfListLabelsWithNoListTableAreKept() throws {
        let document = try rtf(#"{\listtext\tab a.\tab}one\par{\listtext\tab b.\tab}two\par{\pntext\f0 3.\tab}{\*\pn\pnlvlbody}three\par}"#)
        XCTAssertEqual(texts(document), ["one", "two", "three"])
        XCTAssertEqual(document.paragraphs.map(\.role), [1, 2, 3].map { .listItem(level: 0, number: $0) })
        XCTAssertEqual(document.losses.count(.formatting), 1)
    }

    func test_anOldWordFilesLetteredListIsAListAndSaysSo() throws {
        let document = try AttributedReader.doc(try doc("\ta.\tone\n\tII.\ttwo\n\tc)\tthree\n"))
        XCTAssertEqual(texts(document), ["one", "two", "three"])
        XCTAssertEqual(document.paragraphs.map(\.role), [1, 2, 3].map { .listItem(level: 0, number: $0) })
        XCTAssertEqual(document.losses.count(.formatting), 1)
    }

    func test_anEnDashInRTFSideTextStaysOne() {
        let source = RTFSource(Data(#"{\rtf1 {\footnote 1\endash 2\emdash 3}}"#.utf8))
        XCTAssertEqual(source.asides.map(\.text), ["1\u{2013}2\u{2014}3"])
    }

    // MARK: - Text files

    private func text(_ bytes: [UInt8]) throws -> ImportedDocument { try PlainTextReader.read(Data(bytes)) }
    private let accented = Array("Énid café naïve résumé ".utf8)

    func test_aUTF8FileWithABadByteIsStillUTF8() throws {
        let document = try text(accented + [0xC3] + Array(" end.".utf8))
        XCTAssertEqual(texts(document), ["Énid café naïve résumé \u{FFFD} end."])
        XCTAssertEqual(document.losses.count(.symbols), 1)
        XCTAssertEqual(document.losses.count(.cutOff), 0)
        let marked = try text([0xEF, 0xBB, 0xBF, 0x61, 0xFF, 0x62])
        XCTAssertEqual(texts(marked), ["a\u{FFFD}b"])
    }

    func test_aUTF8FileCutInItsLastLetterSaysSo() throws {
        let document = try text(Array(accented + Array("café".utf8)).dropLast())
        XCTAssertEqual(texts(document), ["Énid café naïve résumé caf\u{FFFD}"])
        XCTAssertEqual(document.losses.count(.symbols), 1)
        XCTAssertEqual(document.losses.count(.cutOff), 1)
    }

    func test_windowsAndOldMacFilesReadAsBefore() throws {
        let windows: [UInt8] = Array("caf".utf8) + [0xE9, 0x20, 0x93, 0x6E, 0x61, 0xEF, 0x76, 0x65, 0x94]
        XCTAssertEqual(texts(try text(windows)), ["café “naïve”"])
        let mac: [UInt8] = Array("caf".utf8) + [0x8E, 0x20, 0xD2, 0x6E, 0xD3, 0x0D]
        XCTAssertEqual(texts(try text(mac)), ["café “n”"])
    }

    // MARK: - Word

    func test_aDropCapJoinsItsWord() throws {
        let cap = W.p(W.r("T"), "<w:framePr w:dropCap=\"drop\" w:lines=\"3\"/>")
        let document = try W(cap + W.p(W.r("he story began.")) + W.p(W.r("Next."))).read()
        XCTAssertEqual(texts(document), ["The story began.", "Next."])
        XCTAssertEqual(texts(try W(W.p(W.r("Before.")) + cap).read()), ["Before.", "T"])
    }

    /// What stands with the letter is kept beside its word.
    func test_aDropCapsPictureAndRuleAreKept() throws {
        let cap = "<w:framePr w:dropCap=\"drop\"/>"
        let picture = W.raw(W.picture("one"))
        func roles(_ body: String) throws -> [String] {
            var fixture = W(body)
            fixture.media = ["word/media/image1.png": W.png]
            fixture.links = [.init(id: "one", type: "image", target: "media/image1.png")]
            return try fixture.read().paragraphs.map { paragraph in
                switch paragraph.role {
                case .image: "picture"
                case .sceneBreak: "rule"
                default: paragraph.runs.map(\.text).joined()
                }
            }
        }
        XCTAssertEqual(try roles(W.p(W.r("T") + picture, cap) + W.p(W.r("he story."))), ["The story.", "picture"])
        XCTAssertEqual(try roles(W.p(picture, cap) + W.p(W.r("The story."))), ["picture", "The story."], "the letter is the picture")
        let rule = "<w:pBdr><w:top w:val=\"single\"/></w:pBdr>"
        XCTAssertEqual(try roles(W.p("", cap + rule) + W.p(W.r("The story."))), ["rule", "The story."])
    }

    func test_dropCapsInARowAreNotGatheredIntoOne() throws {
        let cap = "<w:framePr w:dropCap=\"drop\"/>"
        let document = try W(W.p(W.r("A"), cap) + W.p(W.r("B"), cap) + W.p(W.r("C"), cap) + W.p(W.r("at."))).read()
        XCTAssertEqual(texts(document), ["A", "B", "Cat."])
    }

    func test_wordsGoneOnceAreCountedOnce() throws {
        let inner = W.ins(W.r("twice "), by: "Cy")
        let struck = "<w:del w:id=\"1\" w:author=\"Ben\">\(inner)</w:del>"
        let document = try W(W.p(W.r("A ") + W.ins(struck) + W.r("day."))).read()
        XCTAssertEqual(texts(document), ["A day."])
        XCTAssertEqual(words(document, .changes), 1)
        XCTAssertEqual(document.changes, [])
    }

    func test_privateUseCharactersTypedIntoWordAreCounted() throws {
        let document = try W(W.p(W.r("a \u{F0B7}b\u{E000} c"))).read()
        XCTAssertEqual(texts(document), ["a b c"])
        XCTAssertEqual(document.losses.count(.symbols), 2)
    }

    func test_aFractionKeepsItsBar() throws {
        func m(_ text: String) -> String { "<m:r><m:t>\(text)</m:t></m:r>" }
        let fraction = "<m:oMath><m:f><m:num>\(m("a"))</m:num><m:den>\(m("b"))</m:den></m:f></m:oMath>"
        XCTAssertEqual(texts(try W(W.p(fraction)).read()), ["a/b"])
    }

    func test_wordsStruckFromSomebodyElsesInsertionAreNotOffered() throws {
        let body = W.p(W.r("A ") + W.ins(W.r("very ")) + W.ins(W.del("extremely ", by: "Ben Ash"))
                       + W.ins(W.r("cold ")) + W.r("day."))
        let document = try W(body).read()
        XCTAssertEqual(document.paragraphs[0].runs.filter { $0.isShown(accepting: Set(document.changes.map(\.id))) }
            .map(\.text).joined(), "A very cold day.")
        XCTAssertEqual(texts(document), ["A day."])
        XCTAssertEqual(words(document, .changes), 1)
    }

    // MARK: - Names

    func test_aNameRunTogetherSaysItIsFromTheFile() {
        let names = ImportNames(own: "Mara Lind", cast: ProjectManifest(type: .novel, title: "T", author: "", created: Date(), modified: Date(), structure: [], research: []), admitted: [])
        for name in ["ClaudeAI", "Claude2", "Claude 2", "MaughamAI", "MaraLind", "mara-lind2", "C laude"] {
            XCTAssertEqual(names.name(for: name), name + ImportNames.mark)
        }
        XCTAssertEqual(names.name(for: "Mara Lind"), "Mara Lind")
        XCTAssertEqual(names.name(for: "Tobias Reed"), "Tobias Reed")
    }

    // MARK: - Many changes

    func test_moreChangesThanCanBePlacedQuicklyAreToldWithoutBeingTried() {
        func paragraph(_ changes: Int) -> ImportedDocument {
            var runs: [ImportedRun] = []
            var list: [ImportedChange] = []
            for n in 0..<changes {
                runs.append(ImportedRun(text: "word\(n) "))
                runs.append(ImportedRun(text: "new\(n) ", revision: .inserted(change: "c\(n)")))
                list.append(ImportedChange(id: "c\(n)", author: "A", date: nil))
            }
            var document = ImportedDocument(paragraphs: [ImportedParagraph(runs: runs)])
            document.changes = list
            return document
        }
        let most = MarkdownWriter.Options().changesTogether
        XCTAssertEqual(MarkdownWriter.write(paragraph(most)).changes.reduce(0) { $0 + 1 + $1.joined.count }, most)
        let over = MarkdownWriter.write(paragraph(most + 1))
        XCTAssertEqual(over.changes, [])
        XCTAssertEqual(over.losses.count(.changes), most + 1)
        XCTAssertEqual(MarkdownWriter.changeWork(paragraph(most + 1)), 0)
    }

    // MARK: - Changes all together

    /// Two that stand apart as a pair, or in one order, may not once every one
    /// of a paragraph's is made: each pair of these came out right.
    func test_allAParagraphsChangesMadeInEitherOrderGiveTheChangedText() {
        let italic = EmphasisTraits.italic
        let runs = [
            ImportedRun(text: "a ", traits: [.bold, .italic], revision: .inserted(change: "a")),
            ImportedRun(text: ". . "),
            ImportedRun(text: "s a ", traits: italic, revision: .deleted(change: "b")),
            ImportedRun(text: ". . "),
            ImportedRun(text: ". bell a ", traits: italic, revision: .inserted(change: "c")),
        ]
        var source = ImportedDocument(paragraphs: [ImportedParagraph(runs: runs)])
        source.changes = ["a", "b", "c"].map { ImportedChange(id: $0, author: "A", date: nil) }
        func text(accepting made: Set<String>) -> [String] {
            MarkdownWriter.write(ImportedDocument(paragraphs: [ImportedParagraph(runs: runs.compactMap { run in
                var run = run
                switch run.revision {
                case .inserted(let id): if made.contains(id) { run.revision = nil }
                case .deleted(let id): if made.contains(id) { return nil }
                case nil: break
                }
                return run
            })])).paragraphs
        }
        let written = MarkdownWriter.write(source)
        for order in [written.changes, written.changes.reversed()] {
            var now = written.paragraphs[0]
            var made: Set<String> = []
            for change in order {
                guard case .replace(let range, let with, let isWhole) = change.effect,
                      case .applied(let next) = SuggestionSplice.attempt(
                          suggestion: with, span: isWhole ? nil : written.anchor(range, in: 0), to: now)
                else { return XCTFail("\(change) is refused in \(now)") }
                now = next
                made.formUnion([change.change] + change.joined)
                XCTAssertEqual([now], text(accepting: made), "after \(change.change)")
            }
        }
    }
}
