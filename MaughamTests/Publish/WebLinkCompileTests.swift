import XCTest
import PDFKit
import MaughamCore
@testable import Maugham

/// A book with web links, compiled for real: the typesetter's own reading of
/// `\MaughamWebLink`, and the pages an EPUB ships.
@MainActor
final class WebLinkCompileTests: XCTestCase {

    private var tmp: URL!
    private var project: URL!

    override func setUp() async throws {
        tmp = TestTemp.root.appendingPathComponent("WebLinks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        project = try await ProjectFactory.createNovelProject(named: "Links", in: tmp)
        PublishingStores._resetForTesting()
    }

    override func tearDown() async throws {
        PublishingStores._resetForTesting()
        try? FileManager.default.removeItem(at: tmp)
    }

    private struct Book: ProjectASTBuilder.Source {
        let text: String
        func orderedPieces() -> [ProjectASTBuilder.PieceRef] {
            [.init(pieceID: "one", title: "Opening", mode: .prose, displayText: text)]
        }
        func publishContext() -> PublishContext { .empty }
    }

    /// A longer address than any line, box or string buffer expects.
    private static let long = "https://long.example.com/" + String(repeating: "abcdefghi/", count: 300)

    /// Every place a link can stand, and every character TeX would act on.
    private static let text = """
        # Heading [HeadWord](https://head.example.com/a%20b/~x$1#c_d&e)

        Plain [PlainWord](https://en.wikipedia.org/wiki/Heat_(film)) and **bold [BoldWord](https://bold.example.com/~me)** \
        and ~~struck [StruckWord](https://struck.example.com/$1)~~ and [MailWord](mailto:mary@example.com?subject=a%20b).

        - item [ItemWord](https://item.example.com/{x}\\y)

        > quote [QuoteWord](https://пример.рф/путь)

        | [CellWord](https://cell.example.com/?a=1&b=2) | b |
        |---|---|
        | c | [LongWord](\(long)) |
        Table: Caption [CaptionWord](https://caption.example.com/#t)

        A note[^1].

        [^1]: Said [NoteWord](https://note.example.com/100%).
        """

    private static let addresses: Set<String> = [
        "https://head.example.com/a%20b/~x$1#c_d&e", "https://en.wikipedia.org/wiki/Heat_(film)",
        "https://bold.example.com/~me", "https://struck.example.com/$1",
        "mailto:mary@example.com?subject=a%20b", "https://item.example.com/%7Bx%7D%5Cy",
        "https://xn--e1afmkfd.xn--p1ai/%D0%BF%D1%83%D1%82%D1%8C", "https://cell.example.com/?a=1&b=2", long,
        "https://caption.example.com/#t", "https://note.example.com/100%25",
    ]
    private static let words = ["HeadWord", "PlainWord", "BoldWord", "StruckWord", "MailWord", "ItemWord",
                                "QuoteWord", "CellWord", "LongWord", "CaptionWord", "NoteWord"]

    // MARK: - PDF

    /// Every link out of the file, as it is written in it: its address, and
    /// the width of the box drawn round it (1 when the file names none).
    private func links(in document: PDFDocument) -> [(url: String, box: CGFloat)] {
        var out: [(String, CGFloat)] = []
        for n in 0..<document.pageCount {
            var annots: CGPDFArrayRef?
            guard let page = document.page(at: n)?.pageRef?.dictionary,
                  CGPDFDictionaryGetArray(page, "Annots", &annots), let annots else { continue }
            for i in 0..<CGPDFArrayGetCount(annots) {
                var annot: CGPDFDictionaryRef?, action: CGPDFDictionaryRef?, uri: CGPDFStringRef?
                guard CGPDFArrayGetDictionary(annots, i, &annot), let annot,
                      CGPDFDictionaryGetDictionary(annot, "A", &action), let action,
                      CGPDFDictionaryGetString(action, "URI", &uri), let uri,
                      let url = CGPDFStringCopyTextString(uri) as String? else { continue }
                var width: CGPDFReal = 1
                var border: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(annot, "Border", &border), let border {
                    CGPDFArrayGetNumber(border, 2, &width)
                }
                out.append((url, width))
            }
        }
        return out
    }

    private func compile(_ text: String = WebLinkCompileTests.text) async throws -> PDFDocument {
        let compiler = try PDFCompiler(
            projectURL: project, astSource: Book(text: text),
            config: PublishConfig(metadata: .init(title: "Link Book", author: "Tester")),
            jobManager: CompileJobManager(), maughamVersion: "0.0.0-test")
        let result = try await compiler.compile(label: nil)
        XCTAssertTrue(result.errors.isEmpty && !result.outputPath.isEmpty,
                      "\(result.errors.map(\.message))\n\(result.logExcerpt.suffix(3000))")
        return try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: result.outputPath)))
    }

    private func assertPrintsWordsAndNoAddress(_ pdf: PDFDocument, file: StaticString = #filePath,
                                               line: UInt = #line) {
        // Whitespace out: an address could only hide behind a line break.
        let printed = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined()
            .components(separatedBy: .whitespacesAndNewlines).joined()
        for word in Self.words { XCTAssertTrue(printed.contains(word), "\(word) in \(printed)", file: file, line: line) }
        for part in ["http", "mailto", "example.com", "wikipedia", "](", "pdfborder", "xn--"] {
            XCTAssertFalse(printed.contains(part), "\(part) in \(printed)", file: file, line: line)
        }
    }

    private var preamble: URL { project.appendingPathComponent(".maugham/publish/preamble.tex") }

    private func rewritePreamble(_ change: (String) -> String) async throws {
        await PublishStarter.installIfMissing(into: project)
        let old = try String(contentsOf: preamble, encoding: .utf8)
        let new = change(old)
        XCTAssertNotEqual(old, new, "premise: the preamble changed")
        try new.write(to: preamble, atomically: true, encoding: .utf8)
    }

    func test_thePDFCarriesEveryLink_andPrintsNoAddress() async throws {
        try await TectonicProbe.requireReady()
        let pdf = try await compile()
        assertPrintsWordsAndNoAddress(pdf)
        let found = links(in: pdf)
        XCTAssertEqual(Set(found.map(\.url)), Self.addresses)
        XCTAssertTrue(found.allSatisfy { $0.box == 0 }, "\(found)")
        // The bookmark is the heading's words.
        func labels(_ o: PDFOutline?) -> [String] {
            guard let o else { return [] }
            return [o.label ?? ""] + (0..<o.numberOfChildren).flatMap { labels(o.child(at: $0)) }
        }
        XCTAssertTrue(labels(pdf.outlineRoot).contains("Heading HeadWord"), "\(labels(pdf.outlineRoot))")
    }

    /// The first starters loaded hyperref bare, which boxes every link in
    /// colour, and a project keeps the preamble it began with.
    func test_anOldPreamble_getsTheSameQuietLinks() async throws {
        try await TectonicProbe.requireReady()
        try await rewritePreamble { $0.replacingOccurrences(of: "\\usepackage[hidelinks]{hyperref}",
                                                      with: "\\usepackage{hyperref}") }
        let pdf = try await compile()
        assertPrintsWordsAndNoAddress(pdf)
        let found = links(in: pdf)
        XCTAssertEqual(Set(found.map(\.url)), Self.addresses)
        XCTAssertTrue(found.allSatisfy { $0.box == 0 }, "\(found)")
    }

    func test_aPreambleWithoutHyperref_printsTheWords() async throws {
        try await TectonicProbe.requireReady()
        try await rewritePreamble { text in
            guard let load = text.range(of: "\\usepackage[hidelinks]{hyperref}"),
                  let end = text.range(of: "pdfcreator={Maugham}\n}", range: load.upperBound..<text.endIndex)
            else { return text }
            return text.replacingCharacters(in: load.lowerBound..<end.upperBound, with: "")
        }
        let pdf = try await compile()
        assertPrintsWordsAndNoAddress(pdf)
        XCTAssertTrue(links(in: pdf).isEmpty)
    }

    // MARK: - a design that works on its headings

    /// A heading, a caption, a table and a note are all arguments, and a
    /// design may set one in capitals, space its letters or move it to the
    /// running head. The words follow; the address is still the address.
    private static func argumentText(_ argumentHeading: String) -> String { """
        \(argumentHeading) Intro [site](https://head.example/Path_a%20b/~x$1#c&d) end

        Text[^1].

        | [Cell](https://cell.example/Path_a) | b |
        |---|---|
        | c | d |
        Table: Caption [there](https://caption.example/Path_a) end

        [^1]: Said [Note](https://note.example/Path_a).
        """ }
    private static let argumentAddresses: Set<String> = [
        "https://head.example/Path_a%20b/~x$1#c&d", "https://cell.example/Path_a",
        "https://caption.example/Path_a", "https://note.example/Path_a",
    ]

    private func assertArgumentLinksSurvive(
        _ design: String, explicit: Bool = true, mark: String = "#", heading: String, caption: String = "Captionthereend",
        file: StaticString = #filePath, line: UInt = #line) async throws {
        try await TectonicProbe.requireReady()
        try await rewritePreamble {
            $0.replacingOccurrences(of: "\\usepackage{titlesec}",
                                    with: "\\usepackage\(explicit ? "[explicit]" : ""){titlesec}\n\(design)")
        }
        let pdf = try await compile(Self.argumentText(mark))
        XCTAssertEqual(Set(links(in: pdf).map(\.url)), Self.argumentAddresses, file: file, line: line)
        let printed = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }.joined()
            .components(separatedBy: .whitespacesAndNewlines).joined()
        for part in [heading, caption] {
            XCTAssertTrue(printed.contains(part), "\(part) in \(printed)", file: file, line: line)
        }
        XCTAssertFalse(printed.lowercased().contains("example"), printed, file: file, line: line)
    }

    func test_aHeadingSetInCapitals_keepsItsAddress() async throws {
        try await assertArgumentLinksSurvive(
            #"\titleformat{\section}{\bfseries}{}{0pt}{\MakeUppercase}"#, explicit: false, heading: "INTROSITEEND")
    }

    func test_aHeadingSetInCapitals_byTitlesecsExplicitForm_keepsItsAddress() async throws {
        try await assertArgumentLinksSurvive(
            #"\titleformat{\section}{\bfseries}{}{0pt}{\MakeUppercase{#1}}"#, heading: "INTROSITEEND")
    }

    /// soul's commands read their argument letter by letter; the starter
    /// loads soul. (A subsection: soul breaks the contents' own title.)
    func test_aLetterspacedHeading_keepsItsAddress() async throws {
        try await assertArgumentLinksSurvive(
            #"\titleformat{\subsection}{\bfseries}{}{0pt}{\so{#1}}"#, mark: "##", heading: "Intrositeend")
    }

    /// The running head is set when its page ships, for the last page after
    /// the body's group has closed. The book's own `\MaughamWebLink`, as the
    /// guide first gave it, is handed the address here too.
    func test_aRunningHeadAndACaptionInCapitals_andTheBooksOwnLink_keepTheAddress() async throws {
        try await assertArgumentLinksSurvive(#"""
            \titleformat{\section}{\bfseries}{}{0pt}{\MakeUppercase{#1}\markright{\MakeUppercase{#1}}}
            \makeatletter
            \def\ps@plain{\def\@oddhead{HEAD \expandafter\@secondoftwo\botmark}\let\@evenhead\@oddhead\def\@oddfoot{}\let\@evenfoot\@oddfoot}
            \AtBeginDocument{\pagestyle{plain}\def\LT@makecaption#1#2#3{\LT@mcol\LT@cols c{\MakeUppercase{#3}}}}
            \makeatother
            \newcommand{\MaughamWebLink}[2]{\href{#1}{\underline{#2}}}
            """#, heading: "HEADINTROSITEEND", caption: "CAPTIONTHEREEND")
    }

    // MARK: - EPUB

    func test_theEPUBsPages_carryEveryLink_quietly() async throws {
        let compiler = try EPUBCompiler(
            projectURL: project, astSource: Book(text: Self.text),
            config: PublishConfig(metadata: .init(title: "Link Book", author: "Tester")),
            jobManager: CompileJobManager(), maughamVersion: "0.0.0-test", tectonicVersion: "n/a")
        let result = try await compiler.compile(label: "epub")
        let epub = URL(fileURLWithPath: result.outputPath)
        let section = try XCTUnwrap(epubEntryNames(inEPUBAt: epub).first { $0.contains("section-") })
        let text = try epubEntryText(section, inEPUBAt: epub)
        let page = try XMLDocument(xmlString: text)
        func values(_ path: String) throws -> [String] {
            try page.nodes(forXPath: path).compactMap(\.stringValue)
        }
        let anchors = "//*[local-name()='a'][@class='web-link']"
        XCTAssertEqual(Set(try values(anchors + "/@href")), Self.addresses)
        XCTAssertEqual(Set(try values(anchors)), Set(Self.words))
        let body = try values("//*[local-name()='body']").joined()
        XCTAssertFalse(body.contains("http") || body.contains("mailto"), body)
        let nested = "//*[local-name()='a'][ancestor::*[local-name()='a']]"
        XCTAssertEqual(try page.nodes(forXPath: nested).count, 0, "a link inside a link")
        XCTAssertEqual(try XMLDocument(xmlString: "<p><a>x<b><a>y</a></b></a><a>z</a></p>")
            .nodes(forXPath: nested).count, 1, "control: the query finds one")
        // Quiet by default, and the book's own stylesheet is read after it.
        let quiet = try XCTUnwrap(text.range(of: "a.web-link { color: inherit; text-decoration: none; }"))
        let own = try XCTUnwrap(text.range(of: "href=\"styles.css\""))
        XCTAssertLessThan(quiet.lowerBound, own.lowerBound)
        // The navigation reads the words alone.
        let nav = try epubEntryText("OEBPS/nav.xhtml", inEPUBAt: epub)
        XCTAssertFalse(nav.contains("head.example.com") || nav.contains("web-link"), nav)
    }

    /// A page with no link is the page it always was.
    func test_aSectionWithNoLink_hasNoStyleOfItsOwn() throws {
        let page = EPUBOPFWriter.sectionXHTML(for: .init(id: "s1", filename: "s.xhtml", title: "T", xhtmlBody: "<p>a.web-link</p>", language: "en"))
        XCTAssertTrue(page.contains("  <title>T</title>\n  <link rel=\"stylesheet\""), page)
        XCTAssertFalse(page.contains("<style"))
    }

    // MARK: - Word

    /// The package is one Word opens, and AppKit's own Word reader finds the
    /// links in the text and in a footnote's part.
    func test_theWordFile_isSound() async throws {
        let ast = try ProjectASTBuilder.build(from: Book(text: Self.text))
        let resolution = PublishResolution.resolve(ast, context: .empty, bodyTag: nil, imageAllowed: ["png"])
        let body = DOCXBodyEmitter.emit(
            bodies: [.init(ast: ast, resolution: resolution, bodyTag: nil, figureFiles: [:])],
            config: PublishConfig(), page: .letter)
        let file = tmp.appendingPathComponent("links.docx")
        try DOCXPackage.write(body: body, styles: .builtIn(language: "en"),
                              metadata: .init(title: "T", author: "A", created: Date(timeIntervalSince1970: 0)),
                              customProperties: [], to: file)
        XCTAssertEqual(DOCXValidator.problems(in: file), [])
        let printed = try DOCXValidator.importedText(of: file)
        XCTAssertFalse(printed.contains("http"), printed)
        for word in Self.words where word != "NoteWord" { XCTAssertTrue(printed.contains(word), word) }
        let parts = try XMLDocument(xmlString: body.documentXML).nodes(forXPath: "//*[name()='w:instrText']")
            + XMLDocument(xmlString: body.footnotesXML).nodes(forXPath: "//*[name()='w:instrText']")
        let fields = parts.compactMap(\.stringValue).filter { $0.contains("HYPERLINK") }
        XCTAssertEqual(Set(fields), Set(Self.addresses.map { " HYPERLINK \"\($0)\" " }))
    }
}
