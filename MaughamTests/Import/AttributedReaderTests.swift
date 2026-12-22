import AppKit
import XCTest
@testable import Maugham

/// RTF and old Word, through `NSAttributedString` with the type always named.
final class AttributedReaderTests: XCTestCase {

    private func read(_ data: Data, _ name: String = "t.rtf") throws -> ImportedDocument {
        try ImportReaders.read(ImportReadersTests.file(name, data))
    }

    private let head = #"{\rtf1\ansi\ansicpg1252{\fonttbl\f0\froman Times;}\f0 "#

    private func rtf(_ body: String) throws -> ImportedDocument { try read(Data((head + body + "}").utf8)) }

    private func texts(_ document: ImportedDocument) -> [String] { document.paragraphs.map(\.plainText) }

    private func words(_ document: ImportedDocument) -> Int {
        document.paragraphs.flatMap(\.allRuns).map(\.text).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).count
    }

    func test_boldItalicStrikeUnderlineAndLinks() throws {
        let document = try rtf(#"a \b bold\b0  \i it\i0  \strike st\strike0  \ul un\ulnone  "#
            + #"{\field{\*\fldinst HYPERLINK "https://example.com"}{\fldrslt link}}\par"#)
        let runs = document.paragraphs[0].runs
        func run(_ text: String) -> ImportedRun? { runs.first { $0.text == text } }
        XCTAssertEqual(run("bold")?.traits, .bold)
        XCTAssertEqual(run("it")?.traits, .italic)
        XCTAssertEqual(run("st")?.traits, .strikethrough)
        XCTAssertEqual(run("un")?.underlined, true)
        XCTAssertEqual(run("link")?.link, "https://example.com")
    }

    func test_oldMacEscapesGiveTheRightQuotesAndDashes() throws {
        let wanted = ["\u{201C}q\u{201D} \u{2013} it\u{2019}s \u{2014}"]
        for header in [#"{\rtf1\mac "#, #"{\rtf1\ansi\ansicpg10000{\fonttbl\f0\fnil\fcharset77 Geneva;}\f0 "#] {
            let data = Data((header + #"\'d2q\'d3 \'d0 it\'d5s \'d1\par}"#).utf8)
            XCTAssertEqual(texts(try read(data)), wanted)
        }
    }

    func test_listsAndTables() throws {
        let document = try rtf(#"{\*\listtable{\list{\listlevel\levelnfc0\levelstartat3{\leveltext\'02\'00.;}{\levelnumbers\'01;}}\listid1}}"#
            + #"{\*\listoverridetable{\listoverride\listid1\ls1}}\pard\ls1\ilvl0{\listtext 3.\tab}first\par{\listtext 4.\tab}second\par"#
            + #"\pard\trowd\cellx2000\cellx4000\pard\intbl a1\cell b1\cell\row\trowd\cellx2000\cellx4000\pard\intbl a2\cell b2\cell\row\pard done\par"#)
        XCTAssertEqual(document.paragraphs.map(\.role).prefix(2),
                       [.listItem(level: 0, number: 3), .listItem(level: 0, number: 4)])
        guard case .table(let rows) = document.paragraphs[2].role else { return XCTFail("no table") }
        XCTAssertEqual(rows.map { $0.map { $0.map(\.text).joined() } }, [["a1", "b1"], ["a2", "b2"]])
        XCTAssertEqual(texts(document).last, "done")
    }

    func test_blanksBreaksAndPageBreaks() throws {
        XCTAssertEqual(try rtf(#"one\par\page two\par"#).paragraphs.map(\.role),
                       [.body, .possibleSceneBreak, .body])
        XCTAssertEqual(texts(try rtf(#"one\line still\par\par two\par"#)), ["one\nstill", "two"])
    }

    /// Every word the source has is in the document or counted.
    func test_whatTheReaderDropsIsCounted() throws {
        let document = try rtf(
            #"{\header Head words here\par}{\footer Foot\par} Body{\super\chftn}{\footnote\pard{\super\chftn} A note of five words.}"#
            + #"{\*\annotation Two words} {\shp{\*\shpinst{\shptxt Boxed text\par}}} kept {\object\objemb{\*\objdata 0105}{\result Embedded words}}"#
            + #"{\*\shppict{\pict\pngblip 00}}{\nonshppict{\pict 00}} {\deleted gone} end\par"#)
        XCTAssertEqual(texts(document), ["Body  kept  gone end"])
        let losses = document.losses
        XCTAssertEqual(losses.count(.headersAndFooters), 2)
        XCTAssertEqual(losses.all.first { $0.kind == .headersAndFooters }?.words, 4)
        XCTAssertEqual(losses.all.first { $0.kind == .footnotes }?.words, 5)
        XCTAssertEqual(losses.all.first { $0.kind == .comments }?.words, 2)
        XCTAssertEqual(losses.all.first { $0.kind == .textBoxes }?.words, 2)
        XCTAssertEqual(losses.all.first { $0.kind == .embedded }?.words, 2)
        XCTAssertEqual(losses.count(.images), 1)
        XCTAssertEqual(losses.count(.changes), 1)
        XCTAssertEqual(words(document) + losses.all.reduce(0) { $0 + $1.words }, 19)
    }

    func test_aTextBoxWhoseTextIsShownIsNotCalledLost() throws {
        let document = try rtf(#"a {\shp{\*\shpinst{\shptxt Box words\par}}{\shprslt Box words\par}} b\par"#)
        XCTAssertEqual(document.losses.count(.textBoxes), 0)
        XCTAssertTrue(texts(document).joined().contains("Box words"))
    }

    func test_aCutOffFileIsReadAndSaysSo() throws {
        for (tail, last) in [
            (#" one {\b two"#, "one two"), (#" one {\b two\"#, "one two"), (#" one {\b two \'d"#, "one two"),
            (#" one {\b two\par"#, "one two"), (#" one \{ {\b two \} \\"#, "one { two } \\"),
        ] {
            let data = Data((head + tail).utf8) + Data([0, 0, 0xFF, 0xFF, 0])
            let document = try read(data)
            XCTAssertEqual(texts(document), [last], tail)
            XCTAssertEqual(document.losses.count(.cutOff), 1, tail)
        }
    }

    func test_fillerAfterAWholeFileIsNotACut() throws {
        let document = try read(Data((head + " fine\\par}").utf8) + Data([0, 0, 0]))
        XCTAssertEqual(texts(document), ["fine"])
        XCTAssertEqual(document.losses.count(.cutOff), 0)
    }

    /// `\binN` holds raw bytes: its braces are not the file's.
    func test_binaryDataIsSkippedWhenCountingBraces() throws {
        let document = try rtf(#"a{\*\x\bin3 }}{} b\par"#)
        XCTAssertEqual(texts(document), ["a b"])
        XCTAssertEqual(document.losses.count(.cutOff), 0)
    }

    private func doc(_ text: NSAttributedString) throws -> Data {
        try text.data(from: NSRange(location: 0, length: text.length),
                      documentAttributes: [.documentType: NSAttributedString.DocumentType.docFormat])
    }

    func test_anOldWordFile() throws {
        let text = NSMutableAttributedString(string: "Plain bold\n\t\u{2022}\tone\nwith a \u{FFFC}picture\n")
        text.addAttribute(.font, value: NSFont(name: "Times-Bold", size: 12)!, range: NSRange(location: 6, length: 4))
        let document = try read(try doc(text), "t.doc")
        XCTAssertEqual(texts(document), ["Plain bold", "one", "with a picture"])
        XCTAssertEqual(document.paragraphs[0].runs.first { $0.text == "bold" }?.traits, .bold)
        XCTAssertEqual(document.paragraphs[1].role, .listItem(level: 0, number: nil))
        XCTAssertEqual(document.losses.count(.images), 1)
    }

    func test_aDamagedDocIsRefusedAndNeverNoise() throws {
        let good = try doc(NSAttributedString(string: "Invented words for a damaged file.\n"))
        var header = good
        header.replaceSubrange(8..<600, with: Data(repeating: 0x5A, count: 592))
        for data in [header, Data(good.prefix(good.count / 2))] {
            // The control: left to guess, the system gives these back as text.
            XCTAssertGreaterThan(try NSAttributedString(data: data, options: [:], documentAttributes: nil).length, 1000)
            XCTAssertThrowsError(try read(data, "t.doc")) { XCTAssertEqual($0 as? ImportRefusal, .damaged) }
        }
    }

    func test_anotherOfficeFileIsNotAWordFile() throws {
        var data = try doc(NSAttributedString(string: "cells\n"))
        let name = Data("WordDocument".utf8.flatMap { [$0, 0] })
        let at = try XCTUnwrap(data.range(of: name))
        data.replaceSubrange(at, with: Data("WorkbookBook".utf8.flatMap { [$0, 0] }))
        XCTAssertThrowsError(try read(data, "t.doc")) { XCTAssertEqual($0 as? ImportRefusal, .notWord) }
    }

    /// What an old Word file keeps outside its body, and `NSAttributedString`
    /// does not give, is counted from the file's own tables.
    func test_footnotesAndHeadersOfAnOldWordFileAreCounted() throws {
        var data = try doc(NSAttributedString(string: "Body words.\nOutside the body here.\n"))
        let fib = try XCTUnwrap(data.range(of: Data([0xEC, 0xA5]))).lowerBound
        func set(_ offset: Int, _ value: Int) {
            for i in 0..<4 { data[fib + offset + i] = UInt8((value >> (8 * i)) & 0xFF) }
        }
        set(76, 12) // the body: "Body words.\r"
        set(80, 23) // and footnotes
        let kinds = DocBinary.asides(in: try XCTUnwrap(CompoundFile(data)))
        XCTAssertEqual(kinds.map(\.kind), [.footnotes])
        XCTAssertEqual(kinds.first?.text.split(whereSeparator: \.isWhitespace).count, 4)
    }

    func test_readingOffTheMainThread() async throws {
        let data = try doc(NSAttributedString(string: "Away from main.\n"))
        let both = try await Task.detached {
            XCTAssertFalse(Thread.isMainThread)
            return try [ImportReaders.read(ImportReadersTests.file("a.doc", data)),
                        ImportReaders.read(ImportReadersTests.file("a.rtf", Data(#"{\rtf1 Away from main.}"#.utf8)))]
        }.value
        XCTAssertEqual(both.map { $0.paragraphs.map(\.plainText) }, [["Away from main."], ["Away from main."]])
    }

    // MARK: - Census

    /// Calls that build a string from a file without naming the document type.
    /// Left to guess, the system reads a damaged `.doc` as its raw bytes.
    private func unnamedReads(in source: String) -> [String] {
        let pattern = #"(NSAttributedString|NSMutableAttributedString|NSTextStorage)\(\s*(data|url|fileURL|contentsOf|docFormat|rtf|rtfd|html)\b"#
        let text = source as NSString
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: source, range: NSRange(location: 0, length: text.length)).compactMap { match in
            var depth = 0, end = match.range.location
            while end < text.length {
                let c = text.character(at: end)
                end += 1
                if c == 40 { depth += 1 }
                if c == 41 { depth -= 1; if depth == 0 { break } }
            }
            let call = text.substring(with: NSRange(location: match.range.location, length: end - match.range.location))
            return call.contains(".documentType:") ? nil : call
        }
    }

    func test_noReadInImportLeavesTheDocumentTypeToTheSystem() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Maugham/Import")
        let sources = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var calls = 0
        for url in sources {
            let source = try String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(unnamedReads(in: source), [], url.lastPathComponent)
            calls += source.components(separatedBy: "NSAttributedString(data").count - 1
        }
        XCTAssertGreaterThan(calls, 0, "the census sees no read at all")
    }

    func test_theCensusCatchesAnUnnamedReadAndPassesANamedOne() {
        XCTAssertEqual(unnamedReads(in: "let a = try NSAttributedString(data: d, options: [:], documentAttributes: nil)").count, 1)
        XCTAssertEqual(unnamedReads(in: "let a = NSAttributedString(\n  url: u, options: [:], documentAttributes: nil)").count, 1)
        XCTAssertEqual(unnamedReads(in: "NSAttributedString(data: d, options: [.documentType: kind], documentAttributes: nil)"), [])
    }
}
