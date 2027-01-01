import XCTest
import MaughamCore
@testable import Maugham

/// A row marked Script, read back by the tokenizer the editor and Publish use.
final class ScriptTextWriterTests: XCTestCase {

    // MARK: - Building

    private func run(_ text: String, _ traits: EmphasisTraits = [], underlined: Bool = false, link: String? = nil,
                     comments: [String] = [], _ revision: ImportedRun.Revision? = nil) -> ImportedRun {
        ImportedRun(text: text, traits: traits, underlined: underlined, link: link, comments: comments, revision: revision)
    }

    private func para(_ role: ImportedParagraph.Role = .body, _ runs: ImportedRun..., follows: Bool = false) -> ImportedParagraph {
        ImportedParagraph(role: role, runs: runs, followsOn: follows)
    }

    /// Lines as a word processor holds them: one paragraph each, "" for a blank one.
    private func typed(_ lines: String...) -> ImportedDocument {
        ImportedDocument(paragraphs: ImportedDocument.settlingBlanks(lines.map { para(.body, run($0)) }))
    }

    private func write(_ paragraphs: ImportedParagraph...) -> WrittenText {
        ScriptTextWriter.write(ImportedDocument(paragraphs: paragraphs))
    }

    private func write(_ text: String) -> WrittenText { write(para(.body, run(text))) }

    private func elements(_ written: WrittenText) -> [ScreenplayElement] {
        FountainTokenizer().parse(written.text).lines.filter { !$0.content.isEmpty }.map(\.element)
    }

    // MARK: - Lines and blanks

    func test_linesKeepTheBlanksTheSourceHadAndFountainReadsThem() {
        let document = typed(
            "INT. BOATHOUSE - DAY", "", "Mara mends a net.", "", "\t\tMARA", "\t(quietly)", "\tIt’s late.", "\tGo home.", "", "", "JONAH", "No.")
        let written = ScriptTextWriter.write(document)
        XCTAssertEqual(written.paragraphs, [
            "INT. BOATHOUSE - DAY", "Mara mends a net.", "MARA\n(quietly)\nIt’s late.\nGo home.", "JONAH\nNo.",
        ])
        XCTAssertEqual(elements(written), [
            .sceneHeading, .action, .character, .parenthetical, .dialogue, .dialogue, .character, .dialogue,
        ])
        XCTAssertEqual(written.losses.all, [])
        // Each source line can be split at.
        let speech = written.text.range(of: "It’s late.")!
        let offset = written.text.utf16.distance(from: written.text.startIndex, to: speech.lowerBound)
        XCTAssertEqual(written.sourceParagraph(at: offset).map { document.paragraphs[$0].plainText }, "It’s late.")
        XCTAssertEqual(written.sourceParagraph(at: offset - 1).map { document.paragraphs[$0].plainText }, "(quietly)")
    }

    func test_aFileThatUsesNoBlanksHasEachLineApart() {
        XCTAssertEqual(ScriptTextWriter.write(typed("INT. BOATHOUSE - DAY", "Mara mends a net.", "EXT. PIER - DAY")).paragraphs,
                       ["INT. BOATHOUSE - DAY", "Mara mends a net.", "EXT. PIER - DAY"])
        // One blank under a title is not a file that uses them.
        let long = ["THE NET", ""] + (0..<20).map { "Line \($0) of it." }
        let document = ImportedDocument(paragraphs: ImportedDocument.settlingBlanks(long.map { para(.body, run($0)) }))
        XCTAssertEqual(ScriptTextWriter.write(document).paragraphs.count, 21)
    }

    func test_aBlankLineInsideAParagraphEndsTheSpeechAndABreakDoesNot() {
        XCTAssertEqual(write("MARA\nIt’s late.\n \t\nShe goes.").paragraphs, ["MARA\nIt’s late.", "She goes."])
    }

    func test_oneBlockIsNeverEndless() {
        let line = String(repeating: "wave ", count: 100)
        var paragraphs = [para(.body, run("MARA"))]
        paragraphs += (0..<100).map { _ in para(.body, run(line), follows: true) }
        let written = ScriptTextWriter.write(ImportedDocument(paragraphs: paragraphs))
        XCTAssertEqual(written.paragraphs.count, 3)
        XCTAssertLessThanOrEqual(written.paragraphs.map(\.utf16.count).max() ?? 0, ScriptTextWriter.longestBlock)
        XCTAssertEqual(WordText.words(written.text), 10_001)
    }

    // MARK: - Emphasis

    func test_emphasisIsFountainsOwnAndStaysOnItsLine() {
        let written = write(para(.body, run("She reads "), run("the note ", .italic), run("and "), run("shouts.", .bold),
                                 run(" "), run("Closed", [], underlined: true), run(" "), run("for\ngood", [.bold], underlined: true)))
        XCTAssertEqual(written.paragraphs, ["She reads *the note* and **shouts.** _Closed_ _**for**_\n_**good**_"])
        XCTAssertEqual(written.losses.all, [])
        let nodes = FountainNodeMapper.map(FountainTokenizer().parse(written.text))
        XCTAssertEqual(nodes, [.action([
            .text("She reads "), .emphasis([.text("the note")]), .text(" and "), .strong([.text("shouts.")]), .text(" "),
            .underline([.text("Closed")]), .text(" "), .underline([.strong([.text("for")])]), .lineBreak,
            .underline([.strong([.text("good")])]),
        ])])
    }

    /// Publish prints a heading's and a name's marks as they are, and a heading
    /// that starts with a star is none.
    func test_aBoldSceneHeadingIsStillOne() {
        let written = write(para(.body, run("INT. BOATHOUSE - DAY", .bold)), para(.body, run("MARA", [], underlined: true)),
                            para(.body, run("CUT TO:", .italic)), para(.body, run("A bell.", .bold)))
        XCTAssertEqual(written.paragraphs, ["INT. BOATHOUSE - DAY", "MARA", "CUT TO:", "**A bell.**"])
        XCTAssertEqual(elements(written), [.sceneHeading, .character, .transition, .action])
        XCTAssertEqual(written.losses.all, [ImportLoss(kind: .formatting, count: 3)])
    }

    func test_whatFountainHasNoMarkForIsTold() {
        let written = write(para(.body, run("Gone.", .strikethrough)), para(.heading(level: 1), run("Act One")),
                            para(.quote, run("Dear Mara,")), para(.listItem(level: 1, number: 3), run("oars")),
                            para(.listItem(level: 0, number: nil), run("rope")),
                            para(.body, run("a chart", link: "https://example.com/7"), run(" "), run("https://example.com/8", link: "https://example.com/8")),
                            para(.image(id: "p"), run("The pier")), para(.table(rows: [[[run("SOUND")], [run("Gulls.")]]])), para(.sceneBreak))
        XCTAssertEqual(written.paragraphs, ["Gone.", "Act One", "Dear Mara,", "3. oars", "- rope", "a chart https://example.com/8",
                                            "The pier", "SOUND", "Gulls.", "---"])
        XCTAssertEqual(written.losses.all, [
            ImportLoss(kind: .formatting, count: 3), ImportLoss(kind: .nestedLists, count: 1), ImportLoss(kind: .links, count: 1),
            ImportLoss(kind: .images, count: 1), ImportLoss(kind: .tables, count: 1),
        ])
    }

    func test_aFootnotesWordsAreKeptAtTheEnd() {
        let document = ImportedDocument(
            paragraphs: [para(.body, run("The bell"), ImportedRun(text: "", footnote: "f1"), run(" rings."))],
            footnotes: ["f1": [run("Cast in 1802.")]])
        let written = ScriptTextWriter.write(document)
        XCTAssertEqual(written.paragraphs, ["The bell[1] rings.", "[1] Cast in 1802."])
        XCTAssertEqual(written.losses.all, [ImportLoss(kind: .footnotes, count: 1)])
    }

    // MARK: - Typed text that Fountain would hide

    func test_typedTextIsNeverHidden() {
        let guarded = [
            ("# One thing", "!# One thing"), ("= a sum", "!= a sum"), ("a [[note]] b", "a [\\[note]] b"),
            ("[[note", "[\\[note"), (".38 calibre", "!.38 calibre"), ("~50 gulls", "!~50 gulls"), ("<!-- ¶ab12 -->", "<\\!-- ¶ab12 -->"),
        ]
        for (typed, want) in guarded {
            let written = write(typed)
            XCTAssertEqual(written.paragraphs, [want])
            XCTAssertEqual(written.losses.all, [ImportLoss(kind: .typedMarks, count: 1)], typed)
            XCTAssertEqual(elements(written), [.action], typed)
        }
        // A cut that never closes would take the rest with it. The escape every star has is enough.
        let cut = write(para(.body, run("/* a")), para(.body, run("Rain."), follows: true), para(.body, run("Dusk.")))
        XCTAssertEqual(cut.paragraphs, ["/\\* a\nRain.", "Dusk."])
        XCTAssertEqual(elements(cut), [.action, .action, .action])
        XCTAssertEqual(cut.losses.all, [])
    }

    func test_marksTheWriterTypedForFountainAreLeft() {
        for typed in [".barbershop", "@McCall", "> FADE OUT.", ">THE END<", "~la la la", "!NO ONE MOVES", "===", "* * *", "INT. PIER - DAY #4A#"] {
            let written = write(typed)
            XCTAssertEqual(written.paragraphs, [typed])
            XCTAssertEqual(written.losses.all, [], typed)
        }
    }

    func test_starsUnderlinesAndBackslashesAreEscapedSilently() {
        let typed = #"5*3 and *so* and _so_ and a\*b c\ d\"#
        let written = write(typed)
        XCTAssertEqual(written.losses.all, [])
        XCTAssertEqual(FountainNodeMapper.map(FountainTokenizer().parse(written.text)), [.action([.text(typed)])])
    }

    /// A line set in under a field is more of it, in Fountain and as written.
    func test_aFieldOfATitlePageMayHaveSeveralLines() {
        let page = write(para(.body, run("Title: The Net\nContact:\n    Ada Quill\n\t"), run("1 Pier Road", comments: ["a"]), run("\n   Tel: 5")),
                         para(.body, run("Rain.\n    Wind.")))
        XCTAssertEqual(page.paragraphs, ["Title: The Net\nContact:\n    Ada Quill\n    1 Pier Road\n    Tel: 5", "Rain.\nWind."])
        XCTAssertEqual(FountainTokenizer().parse(page.text).titlePage?.map(\.value), ["The Net", "Ada Quill\n1 Pier Road\nTel: 5"])
        XCTAssertEqual(String(Array(page.paragraphs[0])[page.comments[0].range!]), "1 Pier Road")
        XCTAssertEqual(page.losses.all, [])
        // Nowhere else, and not under a first line that is no field.
        XCTAssertEqual(write(para(.body, run("Rain.\n    Wind."))).paragraphs, ["Rain.\nWind."])
    }

    func test_aTitlePageIsLeftAndALineTakenForOneIsNot() {
        let page = write(para(.body, run("Title: The Net")), para(.body, run("Author: Ada Quill"), follows: true), para(.body, run("Rain.")))
        XCTAssertEqual(page.paragraphs, ["Title: The Net\nAuthor: Ada Quill", "Rain."])
        XCTAssertEqual(page.losses.all, [])
        // Its fields print as they stand, stars and all.
        let bold = write(para(.body, run("Title: "), run("The Net", .bold)))
        XCTAssertEqual(bold.paragraphs, ["Title: The Net"])
        XCTAssertEqual(bold.losses.all, [ImportLoss(kind: .formatting, count: 1)])
        // Publish prints a field without its name, which here is who speaks.
        let speech = write(para(.body, run("Notes: read slowly")), para(.body, run("Mara: Hello."), follows: true))
        XCTAssertEqual(speech.paragraphs, ["!Notes: read slowly\nMara: Hello."])
        XCTAssertEqual(speech.losses.all, [ImportLoss(kind: .typedMarks, count: 1)])
        // Only the first lines of a text can be one.
        XCTAssertEqual(write(para(.body, run("Rain.")), para(.body, run("Notes: a\nMara: b"))).losses.all, [])
    }

    // MARK: - Files that are manuscripts already

    private func passed(_ text: String, _ format: DocumentFormat) throws -> ImportedDocument {
        try PlainTextReader.passingThrough(Data(text.utf8), format: format)
    }

    func test_aFountainFileIsWrittenUntouched() throws {
        let script = "Title: The Net\n\n# ACT ONE\n\n.barbershop\n\nMARA\nFirst.\n  \nSecond. [[later]]\n\n/* cut */"
        let written = ScriptTextWriter.write(try passed(script, .fountain))
        XCTAssertEqual(written.text, script)
        XCTAssertEqual(written.losses.all, [])
        XCTAssertEqual(ParagraphParser.parse(written.text, preservesHeldBlankLines: true).map(\.text), written.paragraphs)
    }

    /// Line for line, as any script written as prose, and said (#175 I4).
    func test_aFountainFileAsProseKeepsItsLinesAndItsEmphasis() throws {
        let written = MarkdownWriter.write(try passed("INT. PIER - DAY\n\nMARA\nFirst.\n  \nSecond, *slowly*.", .fountain))
        XCTAssertEqual(written.paragraphs, ["INT. PIER - DAY", "MARA", "First.", "Second, *slowly*."])
        XCTAssertEqual(ParagraphParser.parse(written.text).map(\.text), written.paragraphs)
        XCTAssertEqual(written.sourceParagraph(at: written.text.utf16.count), 1)
        XCTAssertEqual(written.losses.all, [ImportLoss(kind: .scriptAsProse, count: 1)])
        XCTAssertEqual(MarkdownWriter.write(try passed("", .fountain)).losses.all, [])
    }

    /// What Fountain means by a mark is not what Markdown does.
    func test_aFountainFilesMarksAreNotReadAsMarkdowns() throws {
        let script = "# ACT ONE\n\n@McCLANE\nA _bell_ **rang**.\n\n> CUT TO:\n\n- a dash\n\n> THE END <\n\nOne * two. See [[the net]] and @fig:map.\n\n1. Rain."
        let written = MarkdownWriter.write(try passed(script, .fountain))
        XCTAssertEqual(written.paragraphs, [
            "# ACT ONE", "MCCLANE", "A *bell* **rang**.", "\\> CUT TO:", "-\u{A0}a dash", "\\> THE END <",
            "One \\* two. See [\\[the net]] and \\@fig:map.", "1.\u{A0}Rain.",
        ])
        let blocks = ManuscriptBlocks.parse(written.text)
        XCTAssertEqual(blocks.count, 8)
        for block in blocks.dropFirst() {
            guard case .other(.paragraph) = block.block else { return XCTFail("\(block)") }
        }
        XCTAssertEqual(written.losses.count(.scriptAsProse), 1)
        XCTAssertEqual(written.losses.count(.typedMarks), 4)
    }

    /// Its emphasis is Fountain's too. A heading would be a section, which does
    /// not print.
    func test_aMarkdownFileAsAScriptKeepsItsMarksAndHidesNothing() throws {
        let written = ScriptTextWriter.write(try passed("# Act One\n\nMARA\nGo *home*.  \nNow. [[boat]]\n\n/* cut", .markdown))
        XCTAssertEqual(written.paragraphs, ["!# Act One", "MARA\nGo *home*.\nNow. [\\[boat]]", "!/* cut"])
        XCTAssertEqual(written.losses.all, [ImportLoss(kind: .typedMarks, count: 3)])
    }

    // MARK: - Any text at all

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static let awkward = [
        "*", "**", "_", "__", "~", "`", "\\", "#", "## ", "=", "= ", "===", "/*", "*/", "[[", "]]", "[", "]", ".", "..", "!", "@", ">", "<", "^",
        "#4#", "(", ")", ":", "TO:", "INT. ", "EXT ", "Title: ", "Notes: ", "Mara: ", "MARA", "JONAH ", "<!--", "<!-- ¶ab12 -->", "-", "1. ",
        "—", "é", "É", "e\u{301}", "\u{301}", "👩‍🚀", "½", "ß", "\u{200B}", "\u{2003}", "\u{A0}", "\t", " ", "  ", "\n", "\n", "\n\n",
        "lamp", "tide", "oar", "9", " and ", "Rain. ",
    ]
    private static let roles: [ImportedParagraph.Role] = [
        .body, .body, .body, .body, .quote, .title, .heading(level: 2), .listItem(level: 0, number: 2),
    ]

    private func randomRuns(_ random: inout Seeded, _ revise: Bool = false) -> [ImportedRun] {
        (0..<Int.random(in: 1...4, using: &random)).map { _ in
            var one = run((0..<Int.random(in: 1...4, using: &random)).map { _ in Self.awkward.randomElement(using: &random)! }.joined(),
                          [[], [], [], .italic, .bold, [.italic, .bold]].randomElement(using: &random)!,
                          underlined: Int.random(in: 0..<6, using: &random) == 0)
            if revise, Int.random(in: 0..<3, using: &random) == 0 {
                one.revision = Bool.random(using: &random) ? .inserted(change: "c") : .deleted(change: "c")
            }
            return one
        }
    }

    private func randomDocument(_ random: inout Seeded, _ revise: Bool = false) -> ImportedDocument {
        ImportedDocument(paragraphs: (0..<Int.random(in: 1...4, using: &random)).map { _ in
            ImportedParagraph(role: Self.roles.randomElement(using: &random)!, runs: randomRuns(&random, revise),
                              followsOn: Bool.random(using: &random))
        })
    }

    /// Letters and marks with their look; the spaces are left out.
    private struct Print {
        var scalars: [Unicode.Scalar] = []
        var looks: [EmphasisTraits] = []
        mutating func add(_ text: String, _ look: EmphasisTraits = []) {
            for scalar in text.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                scalars.append(scalar)
                looks.append(look)
            }
        }
    }

    /// Everything Publish would print, title page and scene numbers included.
    private func printed(_ script: FountainScript) -> Print {
        var out = Print()
        func add(_ nodes: [ProjectAST.Inline], _ look: EmphasisTraits = []) {
            for node in nodes {
                switch node {
                case .text(let text): out.add(text, look)
                case .emphasis(let inner): add(inner, look.union(.italic))
                case .strong(let inner): add(inner, look.union(.bold))
                case .underline(let inner): add(inner, look.union(.underline))
                case .lineBreak: break
                case .strikethrough, .code, .wikiLink, .link, .footnoteRef, .citation, .crossRef: XCTFail("\(node)")
                }
            }
        }
        func add(_ node: ProjectAST.FountainNode) {
            switch node {
            case .titlePage(let fields): for field in fields { out.add("\(field.key):\(field.value)") }
            case .sceneHeading(let text, let number): out.add(text + (number ?? ""))
            case .character(let text), .transition(let text): out.add(text)
            case .action(let text), .dialogue(let text), .parenthetical(let text), .centered(let text), .lyric(let text): add(text)
            case .dualDialogue(let left, let right): for node in left + right { add(node) }
            case .pageBreak: break
            }
        }
        for node in FountainNodeMapper.map(script) { add(node) }
        return out
    }

    /// How many backslashes the print adds; nil when it lacks anything of
    /// `typed` but the marks Fountain takes for its own, or looks different.
    private func added(_ print: Print, over typed: Print, looks: Bool) -> Int? {
        let marks = Set("#=.!@><^~".unicodeScalars)
        // With a backslash typed to hold one.
        let own = typed.scalars.indices.map { i in
            marks.contains(typed.scalars[i]) || (typed.scalars[i] == "\\"
                && [i - 1, i + 1].contains { typed.scalars.indices.contains($0) && (marks.contains(typed.scalars[$0]) || "[/".unicodeScalars.contains(typed.scalars[$0])) })
        }
        var k = 0, shown = 0
        for (r, look) in zip(print.scalars, print.looks) {
            var next = k
            while next < typed.scalars.count, typed.scalars[next] != r, own[next] { next += 1 }
            if next < typed.scalars.count, typed.scalars[next] == r {
                if looks, typed.looks[next] != look { return nil }
                k = next + 1
            } else if r == "\\" { shown += 1 } else { return nil }
        }
        return own[k...].allSatisfy({ $0 }) ? shown : nil
    }

    func test_anyTextIsPrintedWholeAndToldWhereMarked() {
        var random = Seeded(state: 20_261_222)
        var looksCompared = 0
        for round in 0..<4_000 {
            let document = randomDocument(&random)
            let written = ScriptTextWriter.write(document)
            let context = "round \(round)\n\(document.paragraphs)\n\(written.text)"
            XCTAssertEqual(ParagraphParser.parse(written.text, preservesHeldBlankLines: true),
                           written.paragraphs.map { ParsedParagraph(id: nil, text: $0) }, context)
            XCTAssertEqual(MarkdownDisplayFilter.stripAnchors(written.text), written.text, context)

            let script = FountainTokenizer().parse(written.text)
            for line in script.lines {
                switch line.element {
                case .boneyard, .note, .section, .synopsis: XCTFail("hidden: \(line.content)\n\(context)")
                default: break
                }
                XCTAssertFalse(line.inlineSpans.contains { $0.kind == .note }, context)
            }
            var typed = Print()
            for paragraph in document.paragraphs {
                if case .listItem(_, let number?) = paragraph.role, !paragraph.isBlank { typed.add("\(number).") }
                for run in paragraph.runs { typed.add(run.text, run.underlined ? run.traits.union(.underline) : run.traits) }
            }
            // Looks are compared wherever none was given up.
            let looks = written.losses.count(.emphasis) == 0 && written.losses.count(.formatting) == 0
            if looks { looksCompared += 1 }
            guard let shown = added(printed(script), over: typed, looks: looks) else { return XCTFail(context) }
            XCTAssertLessThanOrEqual(shown, written.losses.count(.typedMarks), context)
            if testRun?.failureCount ?? 0 > 0 { return }
        }
        XCTAssertGreaterThan(looksCompared, 400)
    }

    // MARK: - Comments and changes

    func test_aCommentsWordsAreFoundInTheSpeech() {
        let written = write(para(.body, run("MARA")), para(.body, run("It’s *"), run("late", .bold, comments: ["c"]), run("."), follows: true),
                            para(.body, run("INT. PIER", .bold, comments: ["d"])))
        XCTAssertEqual(written.comments.map(\.comment), ["c", "d"])
        for (comment, words) in zip(written.comments, ["late", "INT. PIER"]) {
            let text = Array(written.paragraphs[comment.paragraph!])
            XCTAssertEqual(String(text[comment.range!]), words)
        }
    }

    func test_anyChangeAcceptedGivesTheChangedScript() {
        var random = Seeded(state: 7)
        var spliced = 0
        for round in 0..<1_500 {
            var document = randomDocument(&random, true)
            // What a title page is depends on the text's first lines being there.
            document.paragraphs.insert(para(.body, run("Rain.")), at: 0)
            let written = ScriptTextWriter.write(document)
            var after = document
            for n in after.paragraphs.indices {
                after.paragraphs[n].runs = after.paragraphs[n].runs.filter { $0.isShown(accepting: ["c"]) }
                for r in after.paragraphs[n].runs.indices { after.paragraphs[n].runs[r].revision = nil }
            }
            var result: [String?] = written.paragraphs
            var first: [String] = [], added: [Int: [String]] = [:]
            for change in written.changes.reversed() {
                switch change.effect {
                case .addAfter(let text):
                    if let at = change.paragraph { added[at] = [text] + (added[at] ?? []) } else { first = [text] + first }
                case .removeParagraph: result[change.paragraph!] = nil
                case .replace(let range, let with, let isWhole):
                    let old = written.paragraphs[change.paragraph!]
                    guard case .applied(let new) = SuggestionSplice.attempt(
                        suggestion: with, span: isWhole ? nil : written.anchor(range, in: change.paragraph!), to: old) else {
                        return XCTFail("round \(round) \(change)")
                    }
                    result[change.paragraph!] = new
                    spliced += 1
                }
            }
            let changed = first + result.enumerated().flatMap { n, text in (text.map { [$0] } ?? []) + (added[n] ?? []) }
            XCTAssertEqual(changed.joined(separator: "\n\n"), ScriptTextWriter.write(after).text,
                           "round \(round)\n\(document.paragraphs)\n\(written)")
            if testRun?.failureCount ?? 0 > 0 { return }
        }
        XCTAssertGreaterThan(spliced, 200)
    }

    func test_placingChangesHasTheSameLimits() {
        let lines = (0..<30).map { n in
            ImportedParagraph(runs: [run("The tide takes "), run("oar \(n) ", [], .inserted(change: "\(n)")), run("out.")], followsOn: n > 0)
        }
        let document = ImportedDocument(paragraphs: lines)
        // Made together, since the lines are alike and one would move the next.
        XCTAssertEqual(ScriptTextWriter.write(document).changes.map { [$0.change] + $0.joined }, [(0..<30).map(String.init)])
        // One block, so each change costs the whole of it.
        XCTAssertGreaterThan(ScriptTextWriter.changeWork(document), 30 * 600)
        let told = ScriptTextWriter.write(document, options: .init(changeCharacters: 10_000))
        XCTAssertEqual(told.changes, [])
        XCTAssertEqual(told.losses.all, [ImportLoss(kind: .changes, count: 30, words: 60)])
        XCTAssertEqual(ScriptTextWriter.write(document, options: .init(documentChangeCharacters: 10_000)).changes, [])
    }
}
