import XCTest
import PDFKit
import MaughamCore
@testable import Maugham

/// A published script keeps the lines and the gaps the writer typed inside a
/// speech and inside action (ADR 0022, 2026-12-22): Fountain "takes every
/// carriage return as intent". The nodes, and what each format is handed.
final class PublishedScriptLinesTests: XCTestCase {

    private func nodes(_ text: String) -> [ProjectAST.FountainNode] {
        FountainNodeMapper.map(FountainTokenizer().parse(text))
    }

    private func t(_ s: String) -> ProjectAST.Inline { .text(s) }

    // MARK: - the lines

    func test_aNewLineInASpeechAndInActionIsANewLine() {
        XCTAssertEqual(nodes("WREN\nOne lamp.\nTwo lamps.\n\nShe counts.\nShe stops.\nShe goes."), [
            .character("WREN"),
            .dialogue([t("One lamp."), .lineBreak, t("Two lamps.")]),
            .action([t("She counts."), .lineBreak, t("She stops."), .lineBreak, t("She goes.")]),
        ])
    }

    func test_eachHeldBlankIsAnEmptyLineInTheSpeechOrTheAction() {
        XCTAssertEqual(nodes("WREN\nOne lamp.\n  \nTwo lamps.\n  \n \nThree."), [
            .character("WREN"),
            .dialogue([t("One lamp."), .lineBreak, .lineBreak, t("Two lamps."),
                       .lineBreak, .lineBreak, .lineBreak, t("Three.")]),
        ])
        XCTAssertEqual(nodes("She counts.\n  \nShe stops.\n\nShe goes."), [
            .action([t("She counts."), .lineBreak, .lineBreak, t("She stops.")]),
            .action([t("She goes.")]),
        ])
        // The tokenizer says which: CRLF leaves a truly empty line two long too.
        XCTAssertEqual(nodes("She counts.\r\n\r\nShe stops.").count, 2)
    }

    func test_noBreakStandsAtTheStartOrTheEndOfABlock() {
        XCTAssertEqual(nodes("WREN\n  \nOne lamp.\n  \n\n  \nShe counts.\n  \n\nINT. PIER - DAY"), [
            .character("WREN"), .dialogue([t("One lamp.")]),
            .action([t("She counts.")]),
            .sceneHeading("INT. PIER - DAY", sceneNumber: nil),
        ])
        XCTAssertEqual(nodes("WREN\n  \n"), [.character("WREN")])
        XCTAssertEqual(nodes("WREN\n(low)\n  \n"), [.character("WREN"), .parenthetical([t("(low)")])])
        XCTAssertEqual(nodes("WREN\n(low)\n  \n(lower)\nOne."), [
            .character("WREN"), .parenthetical([t("(low)")]), .parenthetical([t("(lower)")]), .dialogue([t("One.")]),
        ])
    }

    /// The speech goes on over a direction, so a gap beside one is inside it.
    func test_aGapBesideADirectionIsKept_andAPlainLineTakesNoBreakThere() {
        XCTAssertEqual(nodes("WREN\nOne.\n(low)\nTwo.\n  \n(lower)\n  \nThree."), [
            .character("WREN"), .dialogue([t("One.")]),
            .parenthetical([t("(low)")]), .dialogue([t("Two."), .lineBreak]),
            .parenthetical([t("(lower)")]), .dialogue([.lineBreak, t("Three.")]),
        ])
    }

    func test_emphasisOpensAndClosesOnOneLine() {
        XCTAssertEqual(nodes("WREN\nOne *lamp.\nTwo* lamps.\n\nShe _counts.\nShe_ stops."), [
            .character("WREN"),
            .dialogue([t("One *lamp."), .lineBreak, t("Two* lamps.")]),
            .action([t("She _counts."), .lineBreak, t("She_ stops.")]),
        ])
        XCTAssertEqual(nodes("*She counts.*\n**She stops.**"),
                       [.action([.emphasis([t("She counts.")]), .lineBreak, .strong([t("She stops.")])])])
    }

    func test_aNoteLeavesNoEmptyLine() {
        XCTAssertEqual(nodes("She counts.\n[[check this]]\nShe stops [[why]].\n[[a]] [[b]]\nShe goes."), [
            .action([t("She counts."), .lineBreak, t("She stops ."), .lineBreak, t("She goes.")]),
        ])
        // A forced line is no note to the tokenizer, and holds nothing else.
        XCTAssertEqual(nodes("She counts.\n![[check this]]\nShe stops."),
                       [.action([t("She counts."), .lineBreak, t("She stops.")])])
    }

    func test_dualDialogueCenteredLinesAndLyrics() {
        XCTAssertEqual(nodes("WREN\nOne.\nTwo.\n\nTAMSIN ^\nThree.\n  \nFour.\n\n~la la\n~lo lo\n\n> ONE <\n> TWO <"), [
            .dualDialogue(
                left: [.character("WREN"), .dialogue([t("One."), .lineBreak, t("Two.")])],
                right: [.character("TAMSIN"), .dialogue([t("Three."), .lineBreak, .lineBreak, t("Four.")])]),
            .lyric([t("la la")]), .lyric([t("lo lo")]), .centered([t("ONE")]), .centered([t("TWO")]),
        ])
    }

    // MARK: - what each format is handed

    private static let script = "WREN\nOne lamp.\nTwo lamps.\n  \nThree lamps.\n  \n(low)\n  \nFour.\n\nShe counts.\nShe stops.\n  \nShe goes."

    private func ast(_ text: String = PublishedScriptLinesTests.script) -> ProjectAST {
        ProjectAST(sections: [.init(pieceID: "p1", title: "T", mode: .fountain,
                                    nodes: nodes(text).map { .fountain($0) })])
    }

    func test_thePDFsBody_givesAnEmptyLineABoxSoThatItPrints() {
        let tex = LaTeXBodyEmitter.emit(ast())
        XCTAssertTrue(tex.contains("\\dialogue{One lamp.\\newline Two lamps.\\newline \\mbox{}\\newline Three lamps.\\newline \\mbox{}}"), tex)
        XCTAssertTrue(tex.contains("\\dialogue{\\mbox{}\\newline Four.}"), tex)
        XCTAssertTrue(tex.contains("\\action{She counts.\\newline She stops.\\newline \\mbox{}\\newline She goes.}"), tex)
    }

    func test_theEPUBsPage() {
        let page = XHTMLBodyEmitter.emit(ast())
        // A page shows nothing for one break at a paragraph's end.
        XCTAssertTrue(page.contains("One lamp.<br/>Two lamps.<br/><br/>Three lamps.<br/><br/></p>"), page)
        XCTAssertTrue(page.contains("<p class=\"dialogue\"><br/>Four.</p>"), page)
        XCTAssertTrue(page.contains("She counts.<br/>She stops.<br/><br/>She goes.</p>"), page)
    }

    func test_theWordFile() throws {
        let ast = ast()
        let resolution = PublishResolution.resolve(ast, context: .empty, bodyTag: nil, imageAllowed: ["png"])
        let xml = DOCXBodyEmitter.emit(
            bodies: [DOCXBodyEmitter.Body(ast: ast, resolution: resolution, bodyTag: nil, figureFiles: [:])],
            config: PublishConfig(), page: .letter).documentXML
        // The words, and a slash for each break.
        let read = xml.replacingOccurrences(of: "<w:br/>", with: "/")
            .replacingOccurrences(of: "</w:p>", with: "|")
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        XCTAssertTrue(read.contains("|One lamp./Two lamps.//Three lamps./|(low)|/Four.|"), read)
        XCTAssertTrue(read.contains("|She counts./She stops.//She goes.|"), read)
    }

    /// Prose breaks where it did: one break is one `\newline`, nothing boxed.
    func test_proseIsUntouched() {
        let prose = ProjectAST(sections: [.init(pieceID: "p1", title: "T", mode: .prose, nodes: [
            .paragraph([t("One"), .lineBreak, t("two")])])])
        XCTAssertTrue(LaTeXBodyEmitter.emit(prose).contains("One\\newline two"))
        XCTAssertFalse(LaTeXBodyEmitter.emit(prose).contains("mbox"))
        XCTAssertTrue(XHTMLBodyEmitter.emit(prose).contains("One<br/>two</p>"))
    }

    // MARK: - a translation

    /// A translator that drops the spaces of a held blank, or leaves others,
    /// has not ended the speech.
    func test_aTranslationKeepsTheSourcesHeldBlanks() {
        let source = "WREN\nOne lamp.\n  \nTwo lamps."
        let wanted: [ProjectAST.FountainNode] = [
            .character("WREN"), .dialogue([t("Una."), .lineBreak, .lineBreak, t("Dos.")]),
        ]
        for blank in ["", " ", "  "] {
            let text = TranslatedFountainStructure.preserving(source: source, translated: "WREN\nUna.\n\(blank)\nDos.")
            XCTAssertEqual(nodes(text), wanted, "held by \(blank.count)")
        }
        XCTAssertEqual(TranslatedFountainStructure.preserving(source: source, translated: source), source)
        XCTAssertEqual(TranslatedFountainStructure.preserving(source: source, translated: "WREN\nUna.\n \nDos."),
                       "WREN\nUna.\n \nDos.", "one it held already is as it wrote it")
        // The next line may then be read as the source's is: this is no scene.
        XCTAssertEqual(
            nodes(TranslatedFountainStructure.preserving(source: source, translated: "WREN\nUna.\n\nEST. Dos.")),
            [.character("WREN"), .dialogue([t("Una."), .lineBreak, .lineBreak, t("EST. Dos.")])])
        XCTAssertEqual(
            nodes(TranslatedFountainStructure.preserving(source: "She counts.\n  \nShe stops.", translated: "Cuenta.\n\nPara.")),
            [.action([t("Cuenta."), .lineBreak, .lineBreak, t("Para.")])])
        // Two blocks stay two, with a gap in the first or without.
        XCTAssertEqual(
            TranslatedFountainStructure.preserving(source: "One.\n  \nTwo.\n\nThree.", translated: "Una.\n\nDos.\n\nTres."),
            "Una.\n  \nDos.\n\nTres.")
        XCTAssertEqual(
            TranslatedFountainStructure.preserving(source: "She counts.\n\nShe stops.", translated: "Cuenta.\n\nPara."),
            "Cuenta.\n\nPara.")
    }

    // MARK: - a speech longer than a page

    /// `\dialogue` is one box in every starter, and a box taller than the page
    /// runs off it. Lines that no longer run together would fill it sooner.
    func test_aLongSpeechIsHandedOverInPiecesTheBoxCanHold() {
        func speeches(_ lines: [String]) -> [String] {
            LaTeXBodyEmitter.emit(ast("WREN\n" + lines.joined(separator: "\n")))
                .components(separatedBy: "\n").filter { $0.hasPrefix("\\dialogue{") }
        }
        let lines = (1...70).map { "Lamp number \($0)." }
        let cut = speeches(lines)
        // 37 lines are 19 and 18: no page starts with a line left over.
        XCTAssertEqual(speeches(Array(lines.prefix(37))).map { $0.components(separatedBy: "\\newline ").count }, [19, 18])
        XCTAssertGreaterThan(cut.count, 1)
        XCTAssertEqual(cut.flatMap {
            $0.dropFirst("\\dialogue{".count).dropLast().replacingOccurrences(of: "\\strut", with: "")
                .components(separatedBy: "\\newline ").map { $0.trimmingCharacters(in: .whitespaces) }
        }, lines, "every line once, in order, none boxed")
        XCTAssertEqual(speeches(Array(lines.prefix(20))).count, 1, "an ordinary speech is one")
        // A long line fills more than one of the page's.
        XCTAssertGreaterThan(speeches(Array(repeating: String(repeating: "lamps ", count: 40), count: 10)).count, 1)
        // A gap is not lost where the speech is cut.
        let gapped = (1...70).flatMap { ["Lamp \($0).", "  "] }
        let boxes = speeches(gapped).joined().components(separatedBy: "\\mbox{}").count - 1
        XCTAssertEqual(boxes, 69)
    }
}

/// The same, read off the page.
@MainActor
final class PublishedScriptLinesPDFTests: XCTestCase {

    private var tmp: URL!
    private var project: URL!

    override func setUp() async throws {
        try await TectonicProbe.requireReady()
        tmp = TestTemp.root.appendingPathComponent("ScriptLines-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        project = try await ProjectFactory.createNovelProject(named: "Lamps", in: tmp)
        await PublishStarter.installIfMissing(into: project)
        PublishingStores._resetForTesting()
    }

    override func tearDown() async throws {
        PublishingStores._resetForTesting()
        try? FileManager.default.removeItem(at: tmp)
    }

    private struct Book: ProjectASTBuilder.Source {
        let script: String
        /// A mixed book: the script stands between two pieces of prose.
        func orderedPieces() -> [ProjectASTBuilder.PieceRef] {
            [.init(pieceID: "a", title: "Before", mode: .prose, displayText: "Prosewordone\nprosewordtwo."),
             .init(pieceID: "b", title: "Script", mode: .fountain, displayText: script),
             .init(pieceID: "c", title: "After", mode: .prose, displayText: "Afterword.")]
        }
        func publishContext() -> PublishContext { .empty }
    }

    private func compile(_ script: String) async throws -> PDFDocument {
        let compiler = try PDFCompiler(
            projectURL: project, astSource: Book(script: script),
            config: PublishConfig(metadata: .init(title: "Lamp Book", author: "Tester")),
            jobManager: CompileJobManager(), maughamVersion: "0.0.0-test")
        let result = try await compiler.compile(label: nil)
        XCTAssertTrue(result.errors.isEmpty && !result.outputPath.isEmpty,
                      "\(result.errors.map(\.message))\n\(result.logExcerpt.suffix(3000))")
        return try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: result.outputPath)))
    }

    /// Where a word stands: its page, its left edge and the middle of its line.
    private func place(_ word: String, in pdf: PDFDocument, file: StaticString = #filePath,
                       line: UInt = #line) throws -> (page: Int, x: CGFloat, y: CGFloat) {
        let found = pdf.findString(word, withOptions: [])
        XCTAssertEqual(found.count, 1, "\(word) once", file: file, line: line)
        let selection = try XCTUnwrap(found.first, "\(word) is on no page", file: file, line: line)
        let page = try XCTUnwrap(selection.pages.first)
        let box = selection.bounds(for: page)
        XCTAssertTrue(page.bounds(for: .mediaBox).contains(box), "\(word) is off the page", file: file, line: line)
        return (pdf.index(for: page), box.minX, box.midY)
    }

    /// Each word's distance below the one before it, in lines of the page.
    private func steps(_ words: [String], in pdf: PDFDocument, pitch: CGFloat) throws -> [Int] {
        let ys = try words.map { try place($0, in: pdf).y }
        return zip(ys, ys.dropFirst()).map { Int((($0 - $1) / pitch).rounded()) }
    }

    private static let script = """
        INT. PIER - DAY

        Actionone.
        Actiontwo.
        \("  ")
        Actionthree.

        WREN
        Speechone *leaning*.
        Speechtwo.
        \("  ")
        Speechthree.
        \("  ")
        \("  ")
        Speechfour.
        \("  ")
        (low)
        \("  ")
        Speechfive.

        TAMSIN
        Leftone.
        Lefttwo.
        \("  ")
        Leftthree.

        ORLA ^
        Rightone.
        \("  ")
        Righttwo.
        Rightthree.
        """

    private func assertTheLinesAndGaps(_ pdf: PDFDocument, pitch: CGFloat, file: StaticString = #filePath,
                                       line: UInt = #line) throws {
        XCTAssertEqual(try steps(["Actionone", "Actiontwo", "Actionthree"], in: pdf, pitch: pitch), [1, 2],
                       file: file, line: line)
        XCTAssertEqual(try steps(["Speechone", "Speechtwo", "Speechthree", "Speechfour"], in: pdf, pitch: pitch),
                       [1, 2, 3], file: file, line: line)
        XCTAssertEqual(try steps(["Leftone", "Lefttwo", "Leftthree"], in: pdf, pitch: pitch), [1, 2],
                       file: file, line: line)
        XCTAssertEqual(try steps(["Rightone", "Righttwo", "Rightthree"], in: pdf, pitch: pitch), [2, 1],
                       file: file, line: line)
        // Each line begins where the first does.
        for words in [["Speechone", "Speechtwo", "Speechthree", "Speechfour", "Speechfive"],
                      ["Leftone", "Leftthree"], ["Rightone", "Rightthree"]] {
            let xs = try words.map { try place($0, in: pdf).x }
            XCTAssertLessThan(try XCTUnwrap(xs.max()) - XCTUnwrap(xs.min()), 1, "\(words)", file: file, line: line)
        }
        XCTAssertGreaterThan(try place("Rightone", in: pdf).x, try place("Leftone", in: pdf).x + 100,
                             file: file, line: line)
        // Prose still runs on.
        XCTAssertEqual(try place("Prosewordone", in: pdf).y, try place("prosewordtwo", in: pdf).y, accuracy: 3,
                       file: file, line: line)
    }

    func test_theStarter() async throws {
        let pdf = try await compile(Self.script)
        try assertTheLinesAndGaps(pdf, pitch: 14)
        // The gaps each side of a direction.
        XCTAssertEqual(try steps(["Speechfour", "(low)", "Speechfive"], in: pdf, pitch: 14), [2, 2])
    }

    /// The starter's environment with other macros in it.
    private func give(_ macros: String) throws {
        let file = project.appendingPathComponent(".maugham/publish/screenplay.tex")
        let starter = try String(contentsOf: file, encoding: .utf8)
        let head = try XCTUnwrap(starter.range(of: "\\newcommand{\\scene}"))
        try (starter[..<head.lowerBound] + macros).write(to: file, atomically: true, encoding: .utf8)
    }

    /// The first starter's macros, which a project of that day still has.
    func test_anOldStarter() async throws {
        try give(#"""
            \newcommand{\scene}[1]{\par\vspace{1em}\textbf{\MakeUppercase{#1}}\par}
            \newcommand{\action}[1]{\par #1\par}
            \newcommand{\character}[1]{\par\hspace*{2in}\MakeUppercase{#1}\par}
            \newcommand{\dialogue}[1]{\par\hspace*{1in}\begin{minipage}{4in}#1\end{minipage}\par}
            \newcommand{\parenthetical}[1]{\par\hspace*{1.5in}\textit{#1}\par}
            \newcommand{\transition}[1]{\par\hfill\MakeUppercase{#1}\par}
            \newcommand{\dualdialogue}[2]{%
              \par\noindent
              \begin{minipage}[t]{0.45\textwidth}#1\end{minipage}\hfill
              \begin{minipage}[t]{0.45\textwidth}#2\end{minipage}\par
            }
            """#)
        try assertTheLinesAndGaps(try await compile(Self.script), pitch: 14)
    }

    /// A book's own macros, in environments and columns.
    func test_aBooksOwnTemplate() async throws {
        try give(#"""
            \newcommand{\scene}[1]{\par\textbf{#1}\par}
            \newcommand*{\action}[1]{\par{\raggedright #1\par}}
            \newcommand{\character}[1]{\par\textsc{#1}\par}
            \newcommand{\dialogue}[1]{\begin{quote}\itshape #1\end{quote}}
            \newcommand{\parenthetical}[1]{\par\textit{#1}\par}
            \newcommand{\transition}[1]{\par #1\par}
            \newcommand{\dualdialogue}[2]{\par\noindent\begin{tabular}[t]{@{}p{2.9in}p{2.9in}@{}}#1 & #2\end{tabular}\par}
            """#)
        try assertTheLinesAndGaps(try await compile(Self.script), pitch: 14)
    }

    /// Letters with nothing above or below them: two boxes of these would
    /// stand closest.
    private static let low = Array("acemnorsuvwxz")
    private static let words = (0..<70).map { "nun\(low[$0 / 13])\(low[$0 % 13])." }

    /// Seventy short lines were a page of run-on speech; as lines they are
    /// more than one, and none may fall off the foot of it.
    func test_aSpeechLongerThanAPageLosesNoLine() async throws {
        let pdf = try await compile("WREN\n" + Self.words.joined(separator: "\n"))
        let places = try Self.words.map { try place($0, in: pdf) }
        XCTAssertEqual(places.map(\.page), places.map(\.page).sorted())
        XCTAssertGreaterThan(Set(places.map(\.page)).count, 1, "premise: longer than a page")
    }

    /// Forty lines are cut too, and stand on one page: the cut does not show.
    func test_theCutInALongSpeechDoesNotShow() async throws {
        let words = Self.words.prefix(40)
        let pdf = try await compile("WREN\n" + words.joined(separator: "\n"))
        let places = try words.map { try place($0, in: pdf) }
        XCTAssertEqual(Set(places.map(\.page)).count, 1, "premise: one page")
        for (a, b) in zip(places, places.dropFirst()) { XCTAssertEqual(a.y - b.y, 14, accuracy: 1.5) }
    }
}
