import XCTest
import MaughamCore
@testable import Maugham

/// A file that says what each line of its script is, as Final Draft's do: read
/// back by the tokenizer the editor and Publish use.
final class ImportScriptLineTests: XCTestCase {

    // MARK: - Building

    private func run(_ text: String, _ traits: EmphasisTraits = [], underlined: Bool = false, comments: [String] = [],
                     _ revision: ImportedRun.Revision? = nil) -> ImportedRun {
        ImportedRun(text: text, traits: traits, underlined: underlined, comments: comments, revision: revision)
    }

    private func line(_ kind: ScriptLine, _ runs: ImportedRun...) -> ImportedParagraph {
        ImportedParagraph(role: .script(kind), runs: runs)
    }

    private func line(_ kind: ScriptLine, _ text: String) -> ImportedParagraph { line(kind, run(text)) }

    private let mara = ScriptLine.character(isDual: false), scene = ScriptLine.sceneHeading(number: nil)

    private func write(_ paragraphs: ImportedParagraph...) -> WrittenText {
        ScriptTextWriter.write(ImportedDocument(paragraphs: paragraphs))
    }

    /// Written under a line of action, so that it opens no text.
    private func alone(_ kind: ScriptLine, _ text: String) -> WrittenText {
        var out = write(line(.action, "Rain."), line(kind, text))
        out.paragraphs.removeFirst()
        return out
    }

    /// Written in a speech: the line under the name.
    private func spoken(_ kind: ScriptLine, _ text: String) -> (text: String, losses: [ImportLoss]) {
        let out = write(line(mara, "MARA"), line(kind, text))
        return (String(out.text.dropFirst("MARA\n".count)), out.losses.all)
    }

    private func read(_ written: WrittenText) -> [FountainLine] {
        FountainTokenizer().parse(written.text).lines.filter { !$0.content.isEmpty }
    }

    private func told(_ kind: ImportLoss.Kind, _ count: Int = 1) -> [ImportLoss] { [ImportLoss(kind: kind, count: count)] }

    // MARK: - Each type

    func test_aSceneIsWrittenAsAWriterWouldTypeIt() {
        let written = write(
            line(scene, "INT. BOATHOUSE - DAY"), line(.action, "Mara mends a net."), line(mara, "MARA"), line(.parenthetical, "(quietly)"),
            line(.dialogue, "It’s late."), line(.dialogue, "Go home."), line(.action, "She goes."), line(.transition, "CUT TO:"))
        XCTAssertEqual(written.paragraphs, [
            "INT. BOATHOUSE - DAY", "Mara mends a net.", "MARA\n(quietly)\nIt’s late.\nGo home.", "She goes.", "CUT TO:",
        ])
        XCTAssertEqual(read(written).map(\.element), [
            .sceneHeading, .action, .character, .parenthetical, .dialogue, .dialogue, .action, .transition,
        ])
        XCTAssertEqual(written.losses.all, [])
        XCTAssertEqual(written.starts.map(\.paragraph), Array(0..<8))
    }

    func test_eachTypeTakesItsMarkOnlyWhereFountainNeedsIt() {
        let cases: [(ScriptLine, String, String, ScreenplayElement)] = [
            (scene, "INT PIER", "INT PIER", .sceneHeading), (scene, "Page 1", ".Page 1", .sceneHeading), (scene, "INT", ".INT", .sceneHeading),
            (.action, "The bell.", "The bell.", .action), (.action, "BANG", "!BANG", .action), (.action, "INT. A sign.", "!INT. A sign.", .action),
            (.action, "BACK TO:", "!BACK TO:", .action),
            (mara, "Dr. Quill", "@Dr. Quill", .character), (mara, "EXT. VOICE", "@EXT. VOICE", .character), (mara, "2", "@2", .character),
            (mara, "МАРА", "МАРА", .character), (mara, "Мара", "@Мара", .character), (mara, "真良", "真良", .character),
            (.transition, "SMASH CUT TO:", "SMASH CUT TO:", .transition), (.transition, "FADE OUT.", "> FADE OUT.", .transition),
            (.lyric, "Row, row", "~Row, row", .lyric), (.centred, "THE END", ">THE END<", .centered),
        ]
        for (kind, text, want, element) in cases {
            let written = alone(kind, text)
            XCTAssertEqual(written.paragraphs, [want])
            XCTAssertEqual(written.losses.all, [], text)
            XCTAssertEqual(read(written).last?.element, element, text)
            XCTAssertEqual(read(written).last?.content, text)
        }
    }

    func test_aShotIsASceneHeadingAndTold() {
        for text in ["CLOSE ON: THE OAR", "INT. CABIN"] {
            let written = alone(.shot, text)
            XCTAssertEqual(written.paragraphs, ["." + text])
            XCTAssertEqual(written.losses.all, told(.shots))
        }
    }

    func test_aSceneKeepsItsNumber() {
        for (text, want) in [("INT. PIER", "INT. PIER #4A#"), ("Page 1", ".Page 1 #4A#"), ("INT. PIER #9#", "INT. PIER #9# #4A#")] {
            let written = alone(.sceneHeading(number: "4A"), text)
            XCTAssertEqual(written.paragraphs, [want])
            XCTAssertEqual(read(written).last?.sceneNumber, "4A")
            XCTAssertEqual(read(written).last?.content, text)
            XCTAssertEqual(written.losses.all, [])
        }
        // One it cannot hold is left out and told; an empty one is none.
        for (number, losses) in [("4 A", told(.sceneNumbers)), ("4\nA", told(.sceneNumbers)), ("#", told(.sceneNumbers)), (" ", []), ("", [])] {
            let written = alone(.sceneHeading(number: number), "INT. PIER")
            XCTAssertEqual(written.paragraphs, ["INT. PIER"], number)
            XCTAssertEqual(written.losses.all, losses, number)
        }
    }

    func test_twoWhoSpeakAtOnceArePrintedSideBySide() {
        let written = write(line(mara, "MARA"), line(.dialogue, "Pull!"), line(.character(isDual: true), "Jonah"), line(.dialogue, "Push!"))
        XCTAssertEqual(written.paragraphs, ["MARA\nPull!", "@Jonah ^\nPush!"])
        XCTAssertEqual(written.losses.all, [])
        XCTAssertEqual(FountainNodeMapper.map(FountainTokenizer().parse(written.text)), [
            .dualDialogue(left: [.character("MARA"), .dialogue([.text("Pull!")])], right: [.character("Jonah"), .dialogue([.text("Push!")])]),
        ])
    }

    // MARK: - What was typed is text

    func test_nothingTypedBecomesAMark() {
        let shown = told(.typedMarks)
        let cases: [(ScriptLine, String, String, [ImportLoss])] = [
            (.action, ".38 calibre", "!.38 calibre", []), (.action, "@home", "!@home", []), (.action, "!", "!!", []),
            (.action, "> a < b", "!> a < b", []), (.action, ">so<", "!>so<", []), (.action, "~50 gulls", "!~50 gulls", []),
            (.action, "===", "!===", []), (.action, "= a sum", "!= a sum", []), (.action, "# One", "!# One", []),
            (.action, "/* a", "/\\* a", []), (.action, "a [[b]] *c* _d_", "a [\\[b]] \\*c\\* \\_d\\_", shown),
            (scene, ".barbershop", ". .barbershop", []), (scene, "...and out", ". ...and out", []), (scene, "/* a", "./* a", []),
            (.action, "[[b]] c", "\\[[b]] c", []), (.action, "[[B]]", "![\\[B]]", shown), (.action, "\\.38", "\\\\.38", []),
            (.action, "[[todo: b]]", "[\\[todo: b]]", shown),
            (scene, "INT. PIER #9#", "INT. PIER #9#\\", []), (scene, "INT. PIER #9#\\", ". INT. PIER #9#\\\\", shown), (scene, "INT. *A*", "INT. *A*", []),
            (mara, "@HOME", "@@HOME", []), (mara, "MARA ^", "MARA ^\\", []), (.character(isDual: true), "MARA ^", "MARA ^ ^", []),
            (.transition, "> CUT TO:", "> > CUT TO:", []), (.transition, "a <", "> a <\\", []),
            (.lyric, "~la", "~~la", []), (.centred, "> a <", ">> a <<", []),
        ]
        for (kind, text, want, losses) in cases {
            let written = alone(kind, text)
            XCTAssertEqual(written.paragraphs, [want])
            XCTAssertEqual(written.losses.all, losses, text)
            XCTAssertEqual(read(written).last.map { ScriptLineGuard.matches($0, kind) }, true, text)
        }
    }

    /// Speech has no mark of its own, so a backslash holds what would be one,
    /// and does not print.
    func test_nothingTypedInASpeechEndsIt() {
        for text in [".38 calibre", "@home", "!", ">so<", "> so", "===", "= a sum", "# One"] {
            let (written, losses) = spoken(.dialogue, text)
            XCTAssertEqual(written, "\\" + text)
            XCTAssertEqual(losses, [], text)
            XCTAssertEqual(printed(FountainNodeMapper.map(FountainTokenizer().parse("MARA\n" + written))), "MARA" + text)
        }
        for (text, want) in [("[[so]] a", "\\[[so]] a"), ("\\.38", "\\\\.38"), ("~50 gulls", "\\~50 gulls"), ("/* a", "/\\* a"), ("INT. A PIER", "INT. A PIER"), ("NO", "NO"), ("..38", "..38")] {
            let (written, losses) = spoken(.dialogue, text)
            XCTAssertEqual(written, want)
            XCTAssertEqual(losses, [], text)
        }
        let speech = write(line(mara, "MARA"), line(.dialogue, "~50 gulls"))
        XCTAssertEqual(FountainNodeMapper.map(FountainTokenizer().parse(speech.text)), [.character("MARA"), .dialogue([.text("~50 gulls")])])
    }

    /// Its first line would be a title page.
    func test_noLineOpensATitlePage() {
        for (kind, want) in [(ScriptLine.action, "!Notes: Rain"), (scene, ".Notes: Rain"), (mara, "@Notes: Rain"), (.transition, "> Notes: Rain")] {
            let written = write(line(kind, "Notes: Rain"), line(.action, "Mara: x"))
            XCTAssertEqual(written.paragraphs, [want, "Mara: x"])
            XCTAssertNil(FountainTokenizer().parse(written.text).titlePage)
            XCTAssertEqual(written.losses.all, [])
        }
        // A reader that finds a real one puts it first, as ordinary text.
        let page = write(ImportedParagraph(runs: [run("Title: The Net\nAuthor: Ada Quill")]), line(mara, "MARA"), line(.dialogue, "Hello."))
        XCTAssertEqual(page.paragraphs, ["Title: The Net\nAuthor: Ada Quill", "MARA\nHello."])
        XCTAssertEqual(FountainTokenizer().parse(page.text).titlePage?.map(\.value), ["The Net", "Ada Quill"])
        XCTAssertEqual(page.losses.all, [])
    }

    func test_aDirectionIsInBrackets() {
        for (text, want) in [("(beat)", "(beat)"), ("beat", "(beat)"), ("(beat", "(beat)"), ("beat)", "(beat)"), ("(beat).", "((beat).)")] {
            let (written, losses) = spoken(.parenthetical, text)
            XCTAssertEqual(written, want)
            XCTAssertEqual(losses, text == want ? [] : told(.typedMarks, want.count - text.count), text)
        }
        // They stand outside its look, or it would be speech.
        let slanted = write(line(mara, "MARA"), line(.parenthetical, run("(so ", .italic), run("low)", .bold)))
        XCTAssertEqual(slanted.paragraphs, ["MARA\n(*so* **low**)"])
        XCTAssertEqual(read(slanted).last?.element, .parenthetical)
    }

    // MARK: - Speeches and blanks

    func test_aBlankInASpeechIsHeld() {
        let written = write(line(mara, "MARA"), line(.dialogue, "One.\n\n \nTwo."), line(.dialogue, " "), line(.action, ""), line(.dialogue, "Three."),
                            line(.dialogue, ""), line(.action, "Rain."), line(.action, "a\n\nb\nc"))
        XCTAssertEqual(written.paragraphs, ["MARA\nOne.\n  \nTwo.\n  \nThree.", "Rain.", "a", "b\nc"])
        XCTAssertEqual(ParagraphParser.parse(written.text, preservesHeldBlankLines: true).map(\.text), written.paragraphs)
        XCTAssertEqual(read(written).map(\.element), [.character, .dialogue, .dialogue, .dialogue, .action, .action, .action, .action])
        XCTAssertEqual(written.losses.all, [])
    }

    func test_aBreakInANameOrAHeadingIsASpaceAndTold() {
        for (kind, want) in [(scene, "INT. PIER"), (.shot, ".INT. PIER"), (mara, "@INT. PIER"), (.transition, "> INT. PIER")] {
            let written = alone(kind, "INT.\nPIER")
            XCTAssertEqual(written.paragraphs, [want])
            XCTAssertEqual(written.losses.count(.lineBreaks), 1)
        }
        XCTAssertEqual(spoken(.parenthetical, "(so\nlow)").text, "(so low)")
        // The others are as many lines, each of the type.
        XCTAssertEqual(alone(.centred, "A\nB").paragraphs, [">A<\n>B<"])
        XCTAssertEqual(alone(.lyric, "A\nB").paragraphs, ["~A\n~B"])
        XCTAssertEqual(alone(.action, "A.\nMARA\n.b").paragraphs, ["!A.\nMARA\n!.b"])
    }

    /// Nothing makes speech of a line with nobody over it.
    func test_whatFountainCannotSayIsActionAndTold() {
        for (kind, text, want) in [(ScriptLine.dialogue, "Hello.", "Hello."), (.dialogue, "NO", "!NO"), (.parenthetical, "(BEAT)", "!(BEAT)")] {
            let written = alone(kind, text)
            XCTAssertEqual(written.paragraphs, [want])
            XCTAssertEqual(written.losses.all, told(.lineTypes))
        }
        // Printed as typed, in the narrower column.
        let laugh = spoken(.dialogue, "(laughs)")
        XCTAssertEqual(laugh.text, "(laughs)")
        XCTAssertEqual(laugh.losses, told(.lineTypes))
        // A song ends the speech it is in.
        let sung = write(line(mara, "MARA"), line(.lyric, "Row"), line(.lyric, "Row"), line(.dialogue, "Again."), line(.dialogue, "So\nthere."))
        XCTAssertEqual(sung.paragraphs, ["MARA\n~Row\n~Row", "Again.", "So\nthere."])
        XCTAssertEqual(sung.losses.all, told(.lineTypes, 2))
        // Nobody's name is as long as this.
        let long = String(repeating: "A*", count: 3_000)
        let written = write(line(mara, long), line(.dialogue, "Hello."), line(.sceneHeading(number: "3"), long))
        XCTAssertEqual(read(written).map(\.element), [.action, .action, .action])
        XCTAssertEqual(written.losses.count(.lineTypes), 3)
        XCTAssertEqual(written.losses.count(.sceneNumbers), 1)
    }

    // MARK: - As in any other text

    func test_emphasisIsFountainsAndIsLeftOffWhereItWouldPrint() {
        let written = write(line(scene, run("INT. PIER", .bold)), line(.action, run("MARA", .bold)), line(mara, run("MARA", [], underlined: true)),
                            line(.dialogue, run("Go "), run("now", .italic), run(".")), line(.centred, run("END", .bold)), line(.lyric, run("la", .italic)))
        XCTAssertEqual(written.paragraphs, ["INT. PIER", "!**MARA**", "MARA\nGo *now*.", ">**END**<", "~*la*"])
        XCTAssertEqual(written.losses.all, told(.formatting, 2))
    }

    func test_aCommentIsOnItsWordsWhateverIsWrittenBeforeThem() {
        let written = write(line(scene, run("Page 1", comments: ["a"])), line(mara, run("Mara", comments: ["b"])),
                            line(.dialogue, run(".38", comments: ["c"]), run(" and "), run("more", .bold, comments: ["d"])),
                            line(.parenthetical, run("low", comments: ["e"])))
        XCTAssertEqual(written.comments.map(\.comment), ["a", "b", "c", "d", "e"])
        for (comment, words) in zip(written.comments, ["Page 1", "Mara", ".38", "more", "low"]) {
            XCTAssertEqual(String(Array(written.paragraphs[comment.paragraph!])[comment.range!]), words)
        }
    }

    func test_aChangeIsMadeInItsLine() throws {
        let written = write(line(mara, run("M"), run("ARA", [], .deleted(change: "a")), run("ina", [], .inserted(change: "a"))),
                            line(.dialogue, run("Go "), run("now ", [], .inserted(change: "b")), run("home.")))
        XCTAssertEqual(written.paragraphs, ["MARA\nGo home."])
        XCTAssertEqual(written.changes.map(\.change), ["a", "b"])
        var text = written.paragraphs[0]
        for change in written.changes.reversed() {
            guard case .replace(let range, let with, let isWhole) = change.effect,
                  case .applied(let next) = SuggestionSplice.attempt(
                      suggestion: with, span: isWhole ? nil : written.anchor(range, in: 0), to: text) else { return XCTFail("\(change)") }
            text = next
        }
        XCTAssertEqual(text, "@Mina\nGo now home.")
    }

    func test_wideGapsStay() {
        XCTAssertEqual(alone(.action, "One.  Two.\tThree.").paragraphs, ["One.  Two.\tThree."])
        let lines = ["a", "b", "", "", "c"].map { line(.action, $0) }
        let settled = ImportedDocument(paragraphs: ImportedDocument.settlingBlanks(lines))
        XCTAssertEqual(settled.paragraphs.map(\.role), [.script(.action), .script(.action), .possibleSceneBreak, .script(.action)])
        XCTAssertEqual(ScriptTextWriter.write(settled).paragraphs, ["a", "b", "c"])
        XCTAssertEqual(MarkdownWriter.write(settled).possibleSceneBreaks, [2])
    }

    // MARK: - Around it

    private var short: ImportedDocument {
        ImportedDocument(paragraphs: [
            line(.action, "Net"), line(scene, "Chapter 1"), line(mara, "Mara"), line(.parenthetical, "(low)"), line(.dialogue, "Go.\n\nNow."),
            line(.sceneHeading(number: "2"), "Chapter 2"), line(.shot, "# THE OAR"), line(.action, "Rain."),
        ])
    }

    private func file(_ document: ImportedDocument) -> ImportedFile {
        let url = URL(fileURLWithPath: "/x/Net.fdr")
        return ImportedFile(ImportFile(name: "Net.fdr", modified: nil, data: Data(), topLevel: url), document)
    }

    func test_itIsOneScriptWhateverItsHeadingsSay() throws {
        var plan = ImportPlan()
        plan.add(file(short))
        XCTAssertEqual(plan.rows.count, 1)
        XCTAssertEqual(plan.rows[0].form, .script)
        XCTAssertEqual(plan.rows[0].title, "Net")
        XCTAssertEqual(plan.kind, .kind(.screenplay))
        XCTAssertTrue(plan.rows[0].written.text.hasPrefix("Net\n\n.Chapter 1"), "its first line is not taken for its title")
        // A page alone suggests it too.
        XCTAssertTrue(ScriptShape.suggests(ImportedDocument(paragraphs: [line(.action, "Rain.")]), 0..<1))
        // The writer can still split it.
        let text = plan.rows[0].written.text
        let at = text.utf16.distance(from: text.startIndex, to: try XCTUnwrap(text.range(of: ".Chapter 2")).lowerBound)
        XCTAssertNotNil(plan.split(plan.rows[0].id, at: at))
        XCTAssertEqual(plan.rows.map(\.form), [.script, .script])
        XCTAssertEqual(plan.rows[1].written.paragraphs, [".Chapter 2 #2#", ".# THE OAR", "Rain."])
    }

    func test_whereNoScriptCanGoItIsProse() {
        var plan = ImportPlan(into: ImportProject(id: "p", name: "Harbour", type: .novel, titles: [], refusal: nil))
        plan.add(file(short))
        XCTAssertEqual(plan.rows[0].form, .prose)
        XCTAssertEqual(plan.rows[0].written.paragraphs, ["Net", "Chapter 1", "MARA", "(low)", "Go.", "Now.", "Chapter 2", "\\# THE OAR", "Rain."])
        XCTAssertEqual(plan.rows[0].written.losses.all, told(.sceneNumbers) + told(.typedMarks) + told(.scriptAsProse))
        XCTAssertEqual(plan.losses(of: plan.rows[0].id).count(.scriptAsProse), 1, "its row says so")
        // As it is where the writer asks for prose, or sends it to Research.
        plan.setTarget(nil)
        XCTAssertEqual(plan.losses(of: plan.rows[0].id).count(.scriptAsProse), 0)
        plan.setDestination(.research, for: [plan.rows[0].id])
        XCTAssertEqual(plan.losses(of: plan.rows[0].id).count(.scriptAsProse), 1)
        XCTAssertEqual(MarkdownWriter.write(ImportedDocument(paragraphs: [ImportedParagraph(runs: [run("Rain.")])])).losses.all, [])
    }

    /// The first line of a title page is no text of the script's.
    func test_itsTitleIsTheOneOnItsTitlePage() {
        func title(_ first: String) -> (String, String?) {
            var plan = ImportPlan()
            plan.add(file(ImportedDocument(paragraphs: [ImportedParagraph(runs: [run(first)]), line(scene, "INT. PIER"), line(.action, "Rain.")])))
            return (plan.rows[0].title, plan.rows[0].written.paragraphs.first)
        }
        XCTAssertEqual(title("Title: The *Long* Net\nAuthor: Ada Quill").0, "The *Long* Net")
        XCTAssertEqual(title("Title: The Net\nAuthor: Ada Quill").1, "Title: The Net\nAuthor: Ada Quill", "and it stays")
        XCTAssertEqual(title("Author: Ada Quill").0, "Net", "the file's name, where the page has none")
    }

    /// What a line is, and what holds a typed mark, are not words.
    func test_itsWordsAreThoseOfTheSameScriptTypedPlainly() {
        let marked = write(line(.sceneHeading(number: "4A"), "Page 1"), line(.action, ".38"), line(.character(isDual: true), "Mara"),
                           line(.dialogue, "=so"), line(.dialogue, "= so"), line(.dialogue, ".b"), line(mara, "JO ^"), line(.transition, "Out"))
        XCTAssertEqual(ImportText(marked.text, format: .fountain).words, "Page 1\n.38\nMara\n=so\n= so\n.b\nJO ^\nOut")
        let plain = ImportText("INT. PIER", format: .fountain), numbered = ImportText("INT. PIER #4A#", format: .fountain)
        XCTAssertEqual(plain.words, numbered.words)
        XCTAssertNotEqual(plain.extras, numbered.extras)
    }

    func test_theSentences() {
        func said(_ kind: ImportLoss.Kind, _ count: Int) -> String { ImportLoss(kind: kind, count: count).sentence(inScript: true) }
        XCTAssertEqual(said(.lineTypes, 1), "1 line is a different kind of line now, such as a speech with no name above it. Check how it reads.")
        XCTAssertEqual(said(.lineTypes, 2), "2 lines are a different kind of line now, such as a speech with no name above it. Check how they read.")
        XCTAssertEqual(said(.shots, 1), "1 shot is a scene heading now.")
        XCTAssertEqual(said(.sceneNumbers, 2), "2 scene numbers left out.")
        XCTAssertEqual(said(.scriptAsProse, 1), "This script is written as prose. Each line is a paragraph of its own, with names in capitals.")
        XCTAssertEqual(said(.lineBreaks, 1), "1 line break inside a heading, a name or a direction is a space now.")
    }

    // MARK: - Cost

    /// Counted, not timed: reads of the tokenizer, and the lines given to it.
    func test_aFeatureIsReadAFewTimesALineAndNoMore() {
        let page: [ImportedParagraph] = [
            line(scene, "INT. BOATHOUSE - DAY"), line(.action, "Mara mends a net."), line(mara, "MARA"), line(.dialogue, "It’s late."),
            line(.dialogue, "Go home."), line(.sceneHeading(number: "7"), "Page 1 #9#"),
        ]
        let document = ImportedDocument(paragraphs: (0..<500).flatMap { _ in page })
        let tally = ScriptLineGuard.Tally()
        XCTAssertEqual(ScriptTextWriter.write(document, tally: tally).losses.all, [])
        XCTAssertLessThanOrEqual(tally.reads, 3_000 + 1_000 + 1, "a line that reads right is read once, and here one in six thrice")
        XCTAssertLessThanOrEqual(tally.lines, 3 * tally.reads + 3_000 * 2)

        // The worst there is: every form tried.
        let worst = ImportedDocument(paragraphs: (0..<200).map { _ in line(.sceneHeading(number: "4 A"), "..a #9#") })
        let most = ScriptLineGuard.Tally()
        _ = ScriptTextWriter.write(worst, tally: most)
        XCTAssertLessThanOrEqual(most.reads, 200 * ScriptLineGuard.mostReads + 1)
    }

    /// What marks cost to read grows with their square.
    func test_aLineOfTooManyLooksHasNone() {
        for (count, want) in [(ScriptLineGuard.mostLooks, []), (ScriptLineGuard.mostLooks + 2, told(.formatting))] {
            let runs = (0...count).map { run("a", $0 % 2 == 0 ? .italic : []) }
            let written = write(ImportedParagraph(role: .script(.action), runs: runs))
            XCTAssertEqual(written.losses.all, want)
            XCTAssertEqual(written.text.contains("*"), want.isEmpty)
            XCTAssertEqual(written.text.replacingOccurrences(of: "*", with: "").count, count + 1)
        }
    }

    /// One speech of any length costs no more a line than a short one.
    func test_aSpeechOfManyLinesIsNotReadOverAndOver() {
        let document = ImportedDocument(paragraphs: [line(mara, "MARA")] + (0..<5_000).map { _ in line(.dialogue, ".a") })
        let tally = ScriptLineGuard.Tally()
        _ = ScriptTextWriter.write(document, tally: tally)
        XCTAssertLessThanOrEqual(tally.reads, 5_001 * 3 + 1)
        XCTAssertLessThanOrEqual(tally.lines, 3 * tally.reads + 5_001 * 2)
    }

    // MARK: - Any script at all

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
        "*", "**", "_", "~", "`", "\\", "#", "# ", "=", "= ", "===", "/*", "*/", "[[", "]]", "[", ".", "..", "!", "@", ">", "<", "^", " ^", "#4#",
        "(", ")", ":", "TO:", "CUT TO:", "INT", "INT. ", "EXT ", "I/E ", "Title: ", "Notes: ", "Page 1", "Dr. Quill", "MARA", "MARA (V.O.)", "Jonah",
        "<!--", "<!-- ¶ab12 -->", "---", "1. ", "—", "é", "É", "\u{301}", "👩‍🚀", "ß", "МАРА", "Ада", "真良", "مارا", "a", "I", "9", "\u{200B}", "\u{2003}",
        "\u{A0}", "\t", " ", "  ", "\n", "\n\n", "oar", " and ", "Rain. ", "(low)", String(repeating: "wave ", count: 300),
    ]
    private static let kinds: [ScriptLine] = [
        .sceneHeading(number: nil), .sceneHeading(number: "4A"), .sceneHeading(number: "4 A"), .action, .action, .character(isDual: false),
        .character(isDual: false), .character(isDual: false), .character(isDual: true), .parenthetical, .parenthetical, .dialogue, .dialogue,
        .dialogue, .dialogue, .transition, .shot, .lyric, .centred,
    ]

    private func randomRuns(_ random: inout Seeded) -> [ImportedRun] {
        if Int.random(in: 0..<12, using: &random) == 0 { return [] }
        return (0..<Int.random(in: 1...3, using: &random)).map { _ in
            run((0..<Int.random(in: 1...3, using: &random)).map { _ in Self.awkward.randomElement(using: &random)! }.joined(),
                [[], [], [], .italic, .bold].randomElement(using: &random)!, underlined: Int.random(in: 0..<8, using: &random) == 0)
        }
    }

    /// Everything Publish would print, spaces left out.
    private func printed(_ nodes: [ProjectAST.FountainNode]) -> String {
        func text(_ nodes: [ProjectAST.Inline]) -> String {
            nodes.map { node -> String in
                switch node {
                case .text(let text): return text
                case .emphasis(let inner), .strong(let inner), .underline(let inner): return text(inner)
                case .lineBreak: return ""
                case .strikethrough, .code, .wikiLink, .link, .footnoteRef, .citation, .crossRef: XCTFail("\(node)"); return ""
                }
            }.joined()
        }
        return nodes.map { node -> String in
            switch node {
            case .titlePage: XCTFail("a title page"); return ""
            case .pageBreak: XCTFail("a page break"); return ""
            case .sceneHeading(let words, let number): return words + (number.map { "‹\($0)›" } ?? "")
            case .character(let words), .transition(let words): return words
            case .action(let words), .dialogue(let words), .parenthetical(let words), .centered(let words), .lyric(let words): return text(words)
            case .dualDialogue(let left, let right): return printed(left) + printed(right)
            }
        }.joined()
    }

    /// Whether Fountain has no way to say what a paragraph is: speech with no
    /// name over it, speech in brackets, or a name that is a page long.
    private func cannotBe(_ source: Int, in document: ImportedDocument) -> Bool {
        func isLong(_ n: Int) -> Bool { document.paragraphs[n].runs.map(\.text).joined().unicodeScalars.count > ScriptLineGuard.longestName }
        func speaks(_ n: Int) -> Bool {
            switch document.paragraphs[n].scriptLine {
            case .character?: return !isLong(n)
            case .dialogue?, .parenthetical?: return isUnderAName(n)
            default: return false
            }
        }
        func isUnderAName(_ n: Int) -> Bool { document.paragraphs[..<n].lastIndex { !$0.isBlank }.map(speaks) ?? false }
        switch document.paragraphs[source].scriptLine {
        case .parenthetical?: return !isUnderAName(source)
        case .dialogue?:
            return !isUnderAName(source) || document.paragraphs[source].plainText.split(whereSeparator: \.isNewline).contains {
                let line = $0.trimmingCharacters(in: .whitespaces)
                return line.hasPrefix("(") && line.hasSuffix(")")
            }
        case .sceneHeading?, .shot?, .character?, .transition?: return isLong(source)
        case .action?, .lyric?, .centred?, nil: return false
        }
    }

    private func scalars(_ text: String) -> [Unicode.Scalar] {
        text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    func test_anyScriptReadsBackAsItWasOrIsToldAndKeepsEveryCharacter() {
        var random = Seeded(state: 20_261_222)
        var kept = 0, changed = 0
        for round in 0..<4_000 {
            let document = ImportedDocument(paragraphs: (0..<Int.random(in: 1...7, using: &random)).map { _ in
                ImportedParagraph(role: .script(Self.kinds.randomElement(using: &random)!), runs: randomRuns(&random))
            })
            let written = ScriptTextWriter.write(document)
            let context = "round \(round)\n\(document.paragraphs.map { "\($0.role) \($0.runs.map(\.text))" })\n\(written.text)\n\(written.losses.all)".replacingOccurrences(of: String(repeating: "wave ", count: 300), with: "…waves…")
            XCTAssertEqual(ParagraphParser.parse(written.text, preservesHeldBlankLines: true),
                           written.paragraphs.map { ParsedParagraph(id: nil, text: $0) }, context)
            XCTAssertEqual(MarkdownDisplayFilter.stripAnchors(written.text), written.text, context)

            // Types, counted here from the text alone.
            let script = FountainTokenizer().parse(written.text)
            var differ: Set<Int> = [], numbersLost: Set<Int> = []
            for line in script.lines where !line.content.isEmpty {
                XCTAssertFalse(line.inlineSpans.contains { $0.kind == .note }, context)
                guard let source = written.sourceParagraph(at: line.range.location), let kind = document.paragraphs[source].scriptLine else {
                    return XCTFail("no source\n\(context)")
                }
                let wanted: ScreenplayElement
                switch kind {
                case .sceneHeading(let number):
                    wanted = .sceneHeading
                    if number != line.sceneNumber { numbersLost.insert(source) }
                case .shot: wanted = .sceneHeading
                case .action: wanted = .action
                case .character(let isDual):
                    wanted = .character
                    if line.element == .character { XCTAssertEqual(line.isDualSecond, isDual, context) }
                case .parenthetical: wanted = .parenthetical
                case .dialogue: wanted = .dialogue
                case .transition: wanted = .transition
                case .lyric: wanted = .lyric
                case .centred: wanted = .centered
                }
                if line.element != wanted { differ.insert(source) } else { kept += 1 }
            }
            changed += differ.count
            for source in differ { XCTAssertTrue(cannotBe(source, in: document), "\(source) need not have changed\n\(context)") }
            XCTAssertEqual(differ.count, written.losses.count(.lineTypes), context)
            XCTAssertEqual(numbersLost.count, written.losses.count(.sceneNumbers), context)

            // Every character typed is printed, in order, and any other is told.
            var typed: [Unicode.Scalar] = []
            for paragraph in document.paragraphs {
                typed += scalars(paragraph.runs.map(\.text).joined())
            }
            let print = scalars(printed(FountainNodeMapper.map(script)))
            var k = 0, added = 0, inNumber = false
            for scalar in print {
                if scalar == "‹" { inNumber = true } else if scalar == "›" { inNumber = false } else if inNumber { continue }
                else if k < typed.count, typed[k] == scalar { k += 1 } else if "\\()".unicodeScalars.contains(scalar) { added += 1 }
                else { return XCTFail("\(scalar.debugDescription) is printed and was not typed\n\(context)") }
            }
            XCTAssertEqual(k, typed.count, "something typed is not printed\n\(context)")
            XCTAssertLessThanOrEqual(added, 2 * written.losses.count(.typedMarks), context)
            if testRun?.failureCount ?? 0 > 0 { return }
        }
        XCTAssertGreaterThan(kept, 8_000)
        XCTAssertGreaterThan(changed, 400)
    }
}
