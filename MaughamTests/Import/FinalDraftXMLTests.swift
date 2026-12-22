import XCTest
import MaughamCore
@testable import Maugham

/// Files made here, in the shapes `FinalDraftXML`'s comment tells of.
final class FinalDraftXMLTests: XCTestCase {

    private typealias F = FinalDraftXMLFixture

    private func read(_ content: String, titlePage: String? = nil, rest: String = "") throws -> ImportedDocument {
        try FinalDraftXML.read(F(content, titlePage: titlePage, rest: rest).data)
    }
    private func texts(_ document: ImportedDocument) -> [String] { document.paragraphs.map { $0.runs.map(\.text).joined() } }
    private func lines(_ document: ImportedDocument) -> [ScriptLine?] { document.paragraphs.map(\.scriptLine) }
    private func fountain(_ document: ImportedDocument) -> String { ScriptTextWriter.write(document).text }
    private func words(_ document: ImportedDocument, _ kind: ImportLoss.Kind) -> Int? {
        document.losses.all.first { $0.kind == kind }?.words
    }
    /// Each note, and the words it is on.
    private func notes(_ document: ImportedDocument) -> [String: String] {
        var out: [String: String] = [:]
        for note in document.comments {
            out[note.text] = document.paragraphs.flatMap(\.runs).filter { $0.comments.contains(note.id) }.map(\.text).joined()
        }
        return out
    }
    private func refusal(_ data: Data, limits: FinalDraftXML.Limits = .init()) -> ImportRefusal? {
        do { _ = try FinalDraftXML.read(data, limits: limits); return nil } catch { return error as? ImportRefusal }
    }

    // MARK: - Lines

    func test_eachLineIsTheTypeTheFileSays() throws {
        let document = try read(
            F.line("Scene Heading", "INT. MILL - DAY", "Number=\"4A\"", inside: "<SceneProperties Length=\"2/8\" Page=\"1\" Title=\"\"/>")
                + F.line("Action", "Dust falls.") + F.line("General", "A plain line.") + F.line("Character", "ODA") + F.line("Parenthetical", "(low)")
                + F.line("Dialogue", "Listen.") + F.line("Lyrics", "Turn, wheel") + F.line("Shot", "CLOSE ON: THE WHEEL")
                + F.line("Transition", "CUT TO:", "Alignment=\"Right\"") + F.line("Action", "THE END", "Alignment=\"Center\"")
                + "<Paragraph><Text>No type.</Text></Paragraph>")
        XCTAssertEqual(lines(document), [
            .sceneHeading(number: "4A"), .action, .action, .character(isDual: false), .parenthetical, .dialogue, .lyric, .shot, .transition,
            .centred, .action,
        ])
        XCTAssertEqual(texts(document), [
            "INT. MILL - DAY", "Dust falls.", "A plain line.", "ODA", "(low)", "Listen.", "Turn, wheel", "CLOSE ON: THE WHEEL", "CUT TO:",
            "THE END", "No type.",
        ])
        XCTAssertEqual(document.losses.all, [])
        XCTAssertTrue(document.paragraphs.allSatisfy { $0.startsPart == nil })
        XCTAssertTrue(ScriptShape.suggests(document, document.paragraphs.indices))
        XCTAssertTrue(fountain(document).hasPrefix("INT. MILL - DAY #4A#\n\nDust falls."))
    }

    func test_aSceneNumberMayBeInItsPropertiesAndNoOtherLineHasOne() throws {
        let document = try read(
            F.line("Scene Heading", "INT. MILL", inside: "<SceneProperties Number=\"7\"/>") + F.line("Dialogue", "One.", "Number=\"12\""))
        XCTAssertEqual(lines(document), [.sceneHeading(number: "7"), .dialogue])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .sceneNumbers, count: 1)])
    }

    func test_aTypeOfTheWritersOwnIsActionAndTold() throws {
        let document = try read(
            F.line("New Act", "ACT ONE") + F.line("Cast List", "ODA, FENN") + F.line("End of Act", "END OF ACT ONE") + F.line("Text Message", "")
                + F.line("Voice From Below", "Hello?"), rest: F.settings("New Act", alignment: "Center"))
        XCTAssertEqual(lines(document), [.centred, .action, .action, .action, .action])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .lineTypes, count: 4)])
    }

    func test_aTypeOfTheWritersOwnIsTheOneItPaginatesAs() throws {
        let document = try read(
            F.line("Slug", "INT. MILL", "Number=\"3\"") + F.line("Voice", "ODA") + F.line("Song", "Turn, wheel") + F.line("Card", "One year on")
                + F.line("Aside", "Rain."),
            rest: F.settings("Slug", paginateAs: "Scene Heading") + F.settings("Voice", style: "Bold", paginateAs: "Character")
                + F.settings("Song", paginateAs: "Dialogue") + F.settings("Card", alignment: "Center", paginateAs: "Action")
                + F.settings("Aside", paginateAs: " general "))
        XCTAssertEqual(lines(document), [.sceneHeading(number: "3"), .character(isDual: false), .dialogue, .centred, .action])
        XCTAssertEqual(document.paragraphs[1].runs, [ImportedRun(text: "ODA", traits: .bold)])
        XCTAssertEqual(document.losses.all, [])
        // Its speakers count as any do.
        let speech = F.line("Voice", "ODA") + F.line("Song", "Pull!")
        let dual = try read("<DualDialogue>\(speech + speech)</DualDialogue>",
                            rest: F.settings("Voice", paginateAs: "Character") + F.settings("Song", paginateAs: "Dialogue"))
        XCTAssertEqual(lines(dual), [.character(isDual: false), .dialogue, .character(isDual: true), .dialogue])
    }

    /// One step, to a type a script has: never to itself, nor by way of another.
    func test_aTypeThatPaginatesAsNoneBuiltInIsActionAndTold() throws {
        for (rest, name) in [(F.settings("Song", paginateAs: "Song"), "itself"), (F.settings("Song", paginateAs: "Hymn"), "unknown"),
                             (F.settings("Song", paginateAs: "Hymn") + F.settings("Hymn", paginateAs: "Song"), "a loop"),
                             (F.settings("Song", paginateAs: "Hymn") + F.settings("Hymn", paginateAs: "Dialogue"), "a chain"),
                             (F.settings("Song", paginateAs: "Outline"), "outline"), (F.settings("Song", paginateAs: ""), "nothing")] {
            let document = try read(F.line("Song", "Turn, wheel"), rest: rest)
            XCTAssertEqual(lines(document), [.action], name)
            XCTAssertEqual(document.losses.all, [ImportLoss(kind: .lineTypes, count: 1)], name)
        }
    }

    /// Final Draft's own say how they sit on a page, not what they are: it sets
    /// the end of an act as a speaker.
    func test_finalDraftsOwnTypesAreNotWhatTheyPaginateAs() throws {
        let document = try read(
            F.line("New Act", "ACT ONE") + F.line("Cast List", "ODA, FENN") + F.line("End of Act", "END OF ACT ONE") + F.line("Sequence", "The mill")
                + F.line("Dialogue", "Hm.") + F.line("Shot", "THE WHEEL") + F.line("Lyrics", "Turn, wheel"),
            rest: F.settings("New Act", alignment: "Center", paginateAs: "Scene Heading") + F.settings("Cast List", paginateAs: "Action")
                + F.settings("End of Act", alignment: "Center", paginateAs: "Character") + F.settings("Sequence", paginateAs: "Scene Heading")
                + F.settings("Dialogue", paginateAs: "Action") + F.settings("Shot", paginateAs: "Scene Heading")
                + F.settings("Lyrics", paginateAs: "Dialogue"))
        XCTAssertEqual(lines(document), [.centred, .action, .centred, .action, .dialogue, .shot, .lyric])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .lineTypes, count: 4)])
    }

    func test_blankLinesAndSpacesAndBreaksStay() throws {
        let document = try read(
            F.paragraph("Action", F.text("Oda ") + F.text("turns", "RevisionID=\"0\"") + F.text(" ") + F.text(" away."))
                + F.paragraph("Action", "<Text/>") + F.paragraph("Action", "") + F.line("Dialogue", "One,\ntwo &amp; three"))
        XCTAssertEqual(texts(document), ["Oda turns  away.", "", "", "One,\ntwo &amp; three"])
        XCTAssertEqual(document.losses.all, [])
    }

    func test_whoSpeaksSecondIsDual() throws {
        let speech = F.line("Character", "ODA") + F.line("Dialogue", "Pull!") + F.line("Character", "FENN") + F.line("Parenthetical", "(up)")
            + F.line("Dialogue", "Push!")
        let want: [ScriptLine] = [.character(isDual: false), .dialogue, .character(isDual: true), .parenthetical, .dialogue]
        // Inside a paragraph of any type, as Final Draft has it, or bare.
        for dual in [F.paragraph("General", "<DualDialogue>\(speech)</DualDialogue>"), F.paragraph("Character", "<DualDialogue>\(speech)</DualDialogue><Text/>"),
                     "<DualDialogue>\(speech)</DualDialogue>"] {
            let document = try read(F.line("Action", "Rain.") + dual + F.line("Character", "ODA") + F.line("Dialogue", "Rest."))
            XCTAssertEqual(lines(document), [.action] + want + [.character(isDual: false), .dialogue])
            XCTAssertEqual(document.losses.all, [])
            XCTAssertEqual(fountain(document), "Rain.\n\nODA\nPull!\n\nFENN ^\n(up)\nPush!\n\nODA\nRest.")
        }
        // Text on either side of it is not lost.
        let document = try read(F.paragraph("Action", F.text("Before.") + "<DualDialogue>\(speech)</DualDialogue>" + F.text("After.")))
        XCTAssertEqual(lines(document), [.action] + want + [.action])
    }

    // MARK: - Looks

    func test_looksAreMarksAndCapitalsAreCapitals() throws {
        let document = try read(F.paragraph("Action", F.text("a", "Style=\"Bold+Italic\"") + F.text("b", "Style=\"Underline\"")
            + F.text("groß", "Style=\"Bold+AllCaps\"") + F.text("c", "Style=\"Strikeout\"") + F.text("d", "Style=\"\"")))
        XCTAssertEqual(document.paragraphs[0].runs, [
            ImportedRun(text: "a", traits: [.bold, .italic]), ImportedRun(text: "b", underlined: true),
            ImportedRun(text: "GROSS", traits: .bold), ImportedRun(text: "c", traits: .strikethrough), ImportedRun(text: "d"),
        ])
        XCTAssertEqual(document.losses.all, [])
    }

    /// Final Draft writes no `Style` where the text looks as its line type does.
    func test_textLooksAsItsLineTypeDoesUnlessItSaysOtherwise() throws {
        let document = try read(
            F.line("Scene Heading", "Int. mill") + F.paragraph("Character", F.text("Oda", "Style=\"\""))
                + F.paragraph("Character", F.text("Fenn", "RevisionID=\"0\"")) + F.line("Outline 1", "The first act") + F.line("Action", "Rain."),
            rest: F.settings("Scene Heading", style: "AllCaps") + F.settings("Character", style: "AllCaps")
                + F.settings("Outline 1", style: "Bold+HiddenText"))
        XCTAssertEqual(texts(document), ["INT. MILL", "Oda", "FENN", "Rain."])
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .hiddenText, count: 1, words: 3)])
    }

    func test_aLookNoScriptHasIsToldOnce() throws {
        let plain = "AdornmentStyle=\"0\" Background=\"#FFFFFFFFFFFF\" Color=\"#000000000000\" Font=\"Courier Final Draft\" RevisionID=\"0\" Size=\"12\" Style=\"\""
        XCTAssertEqual(try read(F.paragraph("Action", F.text("a", plain), "Alignment=\"Left\" StartsNewPage=\"No\"")).losses.all, [])
        for line in [F.paragraph("Action", F.text("a", "Color=\"#FFFF00000000\"")), F.paragraph("Action", F.text("a", "Style=\"SmallCaps\"")),
                     F.line("Action", "a", "StartsNewPage=\"Yes\""), F.line("General", "a", "Alignment=\"Right\""),
                     F.line("Scene Heading", "a", "Alignment=\"Center\"")] {
            XCTAssertEqual(try read(line + line).losses.all, [ImportLoss(kind: .formatting, count: 1)], line)
        }
    }

    // MARK: - Notes

    func test_aNoteInALineIsOnTheWordBeforeItOrTheNext() throws {
        let document = try read(
            F.paragraph("Action", F.note("first", "Author=\"R. Lee\" DateTime=\"20270131T081500\"") + F.text("The set crackles."))
                + F.paragraph("Dialogue", F.text("Louder ") + F.note("second", "WriterName=\"S. Quist\" Author=\"\" Name=\"Sound\" Type=\"Question\"") + F.text(" now."))
                + F.paragraph("Action", F.note("on nothing") + "<Text/>") + F.line("Action", "Rain falls.")
                + F.paragraph("Action", "<ScriptNote><Text>at the end</Text></ScriptNote>") + F.paragraph("Action", F.note("")))
        XCTAssertEqual(notes(document), ["first": "The", "Question: Sound\nsecond": "Louder", "on nothing": "Rain", "at the end": "falls."])
        XCTAssertEqual(document.comments.map(\.author), ["R. Lee", "S. Quist", "", ""])
        XCTAssertEqual(document.comments[0].date, ISO8601DateFormatter().date(from: "2027-01-31T08:15:00Z"))
        XCTAssertNil(document.comments[1].date)
        XCTAssertEqual(texts(document), ["The set crackles.", "Louder  now.", "", "Rain falls.", "", ""])
        XCTAssertEqual(document.losses.all, [])
    }

    /// A break, a character of two units and a dual dialogue each count as they do
    /// in the files Final Draft wrote.
    func test_aNoteWithARangeIsOnItsWords() throws {
        let content = F.paragraph("Action", F.text("The 🥁 ") + F.text("set crackles.", "Style=\"Bold\"")) + F.paragraph("Action", "<Text/>")
            + F.paragraph("General", "<DualDialogue>\(F.line("Character", "ODA") + F.line("Dialogue", "Hm."))</DualDialogue>")
            + F.line("Action", "It rains,\nand rains.")
        // "The 🥁 set crackles." is 20 units and its end; then one; then the dual's two and its end.
        let start = 21 + 1 + 3
        let document = try read(content, rest: F.notes(
            F.note("drum", "Range=\"4,6\""), F.note("set", "Range=\"7,10\""), F.note("both", "Range=\"4,20\""), F.note("point", "Range=\"10,10\""),
            F.note("end", "Range=\"20,20\""), F.note("on a space", "Range=\"6,7\""), F.note("rains", "Range=\"\(start + 3),\(start + 8)\""),
            F.note("across", "Range=\"11,\(start + 2)\""), F.note("half", "Range=\"5,6\"")))
        XCTAssertEqual(notes(document), [
            "drum": "🥁", "set": "set", "both": "🥁 set crackles.", "point": "set", "end": "crackles.", "on a space": "🥁 ", "rains": "rains",
            "across": "crackles.ODAHm.It", "half": "🥁",
        ])
        XCTAssertEqual(texts(document), ["The 🥁 set crackles.", "", "ODA", "Hm.", "It rains,\nand rains."])
    }

    func test_aNoteOnNoPlaceIsOnWhereTheScriptStarts() throws {
        let loose = "<UnanchoredScriptNotes>\(F.note("one"))\(F.note("two"))</UnanchoredScriptNotes>"
            + F.notes(F.note("far", "Range=\"900,950\""), F.note("odd", "Range=\"x\""))
        let document = try read(F.line("Action", "Rain.") + F.line("Action", "Wind."), rest: loose)
        XCTAssertEqual(notes(document), ["one": "", "two": "", "far": "", "odd": ""])
        let written = ScriptTextWriter.write(document)
        let made = ImportNotes(written, of: document, in: document.paragraphs.indices).notes
        XCTAssertEqual(made.map(\.body).sorted(), ["far", "odd", "one", "two"])
        XCTAssertEqual(made.map(\.paragraph), [0, 0, 0, 0])
        XCTAssertTrue(made.allSatisfy { $0.span == nil })
        // With no script to be on, they are told.
        let bare = try read("", rest: loose)
        XCTAssertEqual(bare.comments, [])
        XCTAssertEqual(bare.losses.all, [ImportLoss(kind: .comments, count: 4, words: 4)])
    }

    // MARK: - What is left out

    func test_whatIsNotTheScriptIsToldWithItsWords() throws {
        let cases: [(String, String, ImportLoss)] = [
            (F.paragraph("Scene Heading", F.text("OMITTED") + "<OmittedScene>\(F.line("Scene Heading", "INT. LOFT"))\(F.line("Action", "Dust falls."))</OmittedScene>"),
             "", ImportLoss(kind: .omittedScenes, count: 1, words: 4)),
            (F.line("Scene Heading", "INT. MILL", inside: "<SceneProperties Title=\"The wheel\"><Summary><Paragraph><Text>It stops.</Text></Paragraph></Summary></SceneProperties>"),
             "", ImportLoss(kind: .planning, count: 1, words: 4)),
            (F.line("Scene Heading", "INT. MILL", inside: "<SceneProperties Title=\"The wheel\" Summary=\"It stops.\"><AttributedTitle><Paragraph><Text>The wheel</Text></Paragraph></AttributedTitle></SceneProperties>"),
             "", ImportLoss(kind: .planning, count: 1, words: 4)),
            ("", "<ListItems><ListItem Title=\"Midpoint\" Type=\"Beat\"><Content><Paragraph><Text>She leaves.</Text></Paragraph></Content></ListItem></ListItems>",
             ImportLoss(kind: .planning, count: 1, words: 3)),
            (F.line("Action", "Rain.", inside: "<Alts Current=\"0\"><AltId>a</AltId><AltId>b</AltId></Alts>"),
             "<AltCollection><Alt Id=\"a\"><Paragraph><Text>Rain.</Text></Paragraph></Alt><Alt Id=\"b\"><Paragraph><Text>Hard rain.</Text></Paragraph></Alt></AltCollection>",
             ImportLoss(kind: .alternates, count: 1, words: 2)),
            ("", "<HeaderAndFooter><Header><Paragraph><Text>Blue draft </Text><DynamicLabel Type=\"Page #\"/><Text>.</Text></Paragraph></Header></HeaderAndFooter>",
             ImportLoss(kind: .headersAndFooters, count: 1, words: 2)),
            (F.paragraph("Action", F.text("Rain.", "RevisionID=\"2\"")), "", ImportLoss(kind: .production, count: 1)),
            (F.paragraph("Action", F.text("Rain.", "TagNumber=\"2\"")), "", ImportLoss(kind: .production, count: 1)),
            ("", "<LockedPages><LockedPage Number=\"1\"/></LockedPages>", ImportLoss(kind: .production, count: 1)),
            ("", "<TagData><TagDefinitions><TagDefinition Label=\"brass lamp\"/></TagDefinitions></TagData>", ImportLoss(kind: .production, count: 1, words: 2)),
            ("", "<Cast><Member Actor=\"Ines Vale\" Character=\"ODA\"/></Cast>", ImportLoss(kind: .production, count: 1, words: 2)),
            (F.paragraph("Action", "<Picture Id=\"p\"/>"), "<Images><Image Id=\"p\">abc def</Image></Images>", ImportLoss(kind: .images, count: 1)),
            (F.line("Action", "Rain.", inside: "<Unheard><Text>of words</Text></Unheard>"), "", ImportLoss(kind: .missing, count: 1, words: 2)),
            ("<Paragraph Type=\"Action\">loose <Text>Rain.</Text></Paragraph>", "", ImportLoss(kind: .missing, count: 1, words: 1)),
            ("", "<Unheard>of<Text>words</Text></Unheard>", ImportLoss(kind: .missing, count: 1, words: 1)),
        ]
        for (content, rest, loss) in cases {
            XCTAssertEqual(try read(content, rest: rest).losses.all, [loss], content + rest)
        }
        XCTAssertEqual(texts(try read(cases[0].0)), ["OMITTED"])
    }

    /// What every file has, and nobody wrote, is told by none.
    func test_theAppsOwnSettingsAreNotTold() throws {
        let document = try read(F.line("Action", "Rain."), rest: """
        <HeaderAndFooter><Header><Paragraph><DynamicLabel Type="Page #"/><Text>.</Text></Paragraph></Header></HeaderAndFooter>
        <SpellCheckIgnoreLists><IgnoredWords><Word>Quist</Word></IgnoredWords></SpellCheckIgnoreLists>
        <Revisions><Revision Name="Blue Rev." ID="1"/></Revisions><LockedPages/><DeletedText/><AltCollection/><ListItems/>
        <SmartType><Characters><Character>ODA</Character></Characters></SmartType>
        <Actors><Actor Name="Man 1"/></Actors><Cast><Narrator Actor="Man 1"/><Member Actor="Man 1" Character="ODA"/><Member Actor=""/></Cast>
        <Characters><TableColumnSettings><Column>Role</Column></TableColumnSettings><CharacterTraitData><Traits><Trait Name="Age"/></Traits></CharacterTraitData></Characters>
        <TagData><TagCategories><TagCategory Name="Props"/></TagCategories><TagDefinitions/><Tags/></TagData>
        <TargetScriptLength>120</TargetScriptLength>
        """)
        XCTAssertEqual(document.losses.all, [])
    }

    func test_theNewSentences() {
        func said(_ kind: ImportLoss.Kind, _ count: Int, _ words: Int) -> String { ImportLoss(kind: kind, count: count, words: words).sentence() }
        XCTAssertEqual(said(.omittedScenes, 1, 30), "1 omitted scene left out (30 words).")
        XCTAssertEqual(said(.alternates, 2, 9), "2 alternate lines left out (9 words).")
        XCTAssertEqual(said(.planning, 3, 12), "Notes for planning are left out, such as scene summaries and beats (12 words).")
        XCTAssertEqual(said(.production, 1, 0), "Marks for production are left out, such as revision colours, locked pages and tags.")
        XCTAssertEqual(ImportRefusal.notFinalDraft.message, "This is not a Final Draft script, whatever its name says.")
    }

    // MARK: - The title page

    private func page(_ lines: String...) throws -> [String] {
        let document = try read(F.line("Action", "Rain."), titlePage: lines.joined())
        XCTAssertEqual(texts(document).last, "Rain.")
        guard document.paragraphs.count == 2 else { return [] }
        XCTAssertEqual(document.paragraphs[0].role, .body)
        return texts(document)[0].components(separatedBy: "\n")
    }

    func test_theTitlePageIsFountains() throws {
        XCTAssertEqual(try page(
            F.gap, F.centred("The Mill", "Underline+AllCaps"), F.gap, F.centred("Pilot: “Wheels”"), F.gap, F.centred("Written by"), F.gap, F.centred("Oda Quist"),
            F.gap, F.centred("Based on a true mill"), F.gap, F.foot("Second Draft"), F.foot("3/14/2027"), F.foot("1 Mill Lane"), F.foot("Tel: 555 0100"),
            F.foot("Copyright 2027 O. Quist")), [
            "Title:", "    THE MILL", "    Pilot: “Wheels”", "Credit: Written by", "Author: Oda Quist", "Source: Based on a true mill",
            "Draft date:", "    Second Draft", "    3/14/2027", "Contact:", "    1 Mill Lane", "    Tel: 555 0100", "Copyright: Copyright 2027 O. Quist",
        ])
        XCTAssertEqual(try page(F.centred("The Mill"), F.centred("by Oda Quist"), F.foot("One\n\ntwo")),
                       ["Title: The Mill", "Credit: by Oda Quist", "Contact:", "    One", "    two"])
        XCTAssertEqual(try page(F.centred("The Mill"), F.centred("A play")), ["Title: The Mill", "Notes: A play"])
        XCTAssertEqual(try page("<Paragraph Type=\"Title\"><Text>The Mill</Text></Paragraph>", "<Paragraph Type=\"Author\"><Text>Oda Quist</Text></Paragraph>"),
                       ["Title: The Mill", "Author: Oda Quist"])
        // What comes after the foot is another page.
        XCTAssertEqual(try page(F.centred("The Mill"), F.centred("by"), F.centred("Oda"), F.foot("1 Mill Lane"), F.centred("The story"), F.foot("A wheel turns.")),
                       ["Title: The Mill", "Credit: by", "Author: Oda", "Contact: 1 Mill Lane", "Notes:", "    The story", "    A wheel turns."])
    }

    func test_aLineOfTheTitlePageSortedOnlyByWhereItStoodIsTold() throws {
        func told(_ lines: String...) throws -> Int { try read(F.line("Action", "Rain."), titlePage: lines.joined()).losses.count(.titlePage) }
        XCTAssertEqual(try told(F.centred("The Mill"), F.centred("by"), F.centred("Oda"), F.gap, F.centred("Based on a true mill"), F.foot("1 Mill Lane")), 0)
        XCTAssertEqual(try told(F.centred("The Mill"), F.centred("A play")), 1)
        XCTAssertEqual(try told(F.centred("The Mill"), F.centred("by Oda"), F.centred("A true mill")), 1)
        XCTAssertEqual(try told(F.foot("One"), F.centred("The Mill"), F.centred("by"), F.centred("Oda")), 1)
        XCTAssertEqual(try told(F.centred("The Mill"), F.centred("by"), F.centred("Oda"), F.foot("1 Mill Lane"), F.centred("The story")), 1)
    }

    /// As it is written and as Fountain reads it back.
    func test_aFieldOfSeveralLinesIsStillOneFieldWhenWritten() throws {
        let written = fountain(try read(F.line("Scene Heading", "INT. MILL - DAY"), titlePage: [
            F.centred("The Mill"), F.centred("Part One"), F.gap, F.centred("Written by"), F.gap, F.centred("Oda Quist"), F.centred("Ben Holt"),
            F.gap, F.foot("1 Mill Lane"), F.foot("Tel: 555 0100"),
        ].joined()))
        let script = FountainTokenizer().parse(written)
        XCTAssertEqual(script.titlePage?.map { [$0.key, $0.value] }, [
            ["Title", "The Mill\nPart One"], ["Credit", "Written by"], ["Author", "Oda Quist\nBen Holt"], ["Contact", "1 Mill Lane\nTel: 555 0100"],
        ])
        XCTAssertEqual(script.lines.first { $0.element != .titlePage && !$0.content.isEmpty }?.element, .sceneHeading)
        XCTAssertTrue(written.hasSuffix("\n\nINT. MILL - DAY"), "a blank line ends the title page")
    }

    func test_whatNobodyFilledInIsDropped() throws {
        XCTAssertEqual(try page(F.centred("Script Title", "AllCaps"), F.gap, F.centred("Written by"), F.centred("Name of First Writer"),
                                F.centred("Based on, If Any"), F.foot("Address"), F.foot("Phone Number")), [])
        XCTAssertEqual(try page(F.centred("The Mill"), F.centred("Written by"), F.centred("Name of First Writer"), F.foot("Address")), ["Title: The Mill"])
    }

    func test_aNoteOnTheTitlePageIsKept() throws {
        let document = try read(F.line("Action", "Rain falls."), titlePage: "<Paragraph>\(F.note("on the title"))\(F.text("The Mill"))</Paragraph>"
            + "<Paragraph Alignment=\"Full\">\(F.note("on the form"))\(F.text("Address"))</Paragraph>")
        XCTAssertEqual(notes(document), ["on the title": "The", "on the form": "Rain"])
    }

    // MARK: - Which files

    func test_aTemplateAndAnotherKindOfDocumentAreRead() throws {
        for attributes in ["DocumentType=\"Script\" Template=\"Yes\" Version=\"1\"", "DocumentType=\"Outline\"", ""] {
            var file = F(F.line("Action", "Rain."))
            file.attributes = attributes
            XCTAssertEqual(texts(try FinalDraftXML.read(file.data)), ["Rain."])
        }
    }

    func test_whatIsNoScriptIsRefused() {
        let file = F(F.line("Action", "Rain.")).text
        XCTAssertEqual(refusal(Data("<?xml version=\"1.0\"?><opml><body/></opml>".utf8)), .notFinalDraft)
        XCTAssertEqual(refusal(Data("<?xml version=\"1.0\"?><FinalDraft/>".utf8)), .damaged)
        XCTAssertEqual(refusal(Data(file.dropLast(20).utf8)), .damaged)
        XCTAssertEqual(refusal(Data(file.replacingOccurrences(of: "<FinalDraft ", with: "<!DOCTYPE a [<!ENTITY b \"c\">]><FinalDraft ").utf8)), .damaged)
        XCTAssertEqual(refusal(Data()), .damaged)
    }

    // MARK: - What a file may cost

    func test_whatAFileCostsIsBounded() {
        let deep = String(repeating: "<DualDialogue>", count: 200) + String(repeating: "</DualDialogue>", count: 200)
        XCTAssertEqual(refusal(F(deep).data), .tooDeep)

        let file = F(F.line("Action", "Rain.")).data
        XCTAssertEqual(refusal(file, limits: .init(bytes: file.count - 1)), .tooLarge)
        XCTAssertNil(refusal(file, limits: .init(bytes: file.count)))

        // A paragraph is charged for more than the element it is.
        let blanks = F(String(repeating: "<Paragraph/>", count: 1_000)).data
        XCTAssertEqual(refusal(blanks, limits: .init(units: 5_000)), .tooLarge)
        XCTAssertNil(refusal(blanks, limits: .init(units: 7_000)))
        let notes = F("", rest: "<ScriptNotes>\(String(repeating: "<ScriptNote Name=\"a\"/>", count: 1_000))</ScriptNotes>").data
        XCTAssertEqual(refusal(notes, limits: .init(units: 50_000)), .tooLarge)
        XCTAssertNil(refusal(notes, limits: .init(units: 60_000)))
    }

    /// Read twice at each level, sixty would never end. All say the same title.
    func test_aTitleInATitleIsReadOnce() throws {
        let levels = 60
        let inside = String(repeating: "<SceneProperties Title=\"a\"><AttributedTitle>", count: levels)
            + String(repeating: "</AttributedTitle></SceneProperties>", count: levels)
        XCTAssertEqual(words(try read(F.line("Scene Heading", "INT. MILL", inside: inside)), .planning), 1)
    }

    /// As deep as a file may be, on the stack a background thread has.
    func test_theDeepestFileFitsABackgroundThread() {
        let levels = 60
        let content = String(repeating: "<Paragraph><DualDialogue>", count: levels) + F.line("Action", "Rain.")
            + String(repeating: "</DualDialogue></Paragraph>", count: levels)
        let unheard = String(repeating: "<Unheard>", count: 120) + F.text("words") + String(repeating: "</Unheard>", count: 120)
        let data = F(content, rest: unheard).data
        let done = expectation(description: "read")
        let thread = Thread {
            let document = try? FinalDraftXML.read(data)
            XCTAssertEqual(document?.paragraphs.map(\.plainText), ["Rain."])
            XCTAssertEqual(document?.losses.all, [ImportLoss(kind: .missing, count: 1, words: 1)])
            done.fulfill()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        wait(for: [done], timeout: 60)
    }

    func test_aTitlePageOfManyLinesIsPaidForAndNotJudged() throws {
        let long = F("", titlePage: F.centred("The Mill") + F.foot(String(repeating: "Draft\n", count: 1_000)))
        XCTAssertEqual(refusal(long.data, limits: .init(units: 9_000)), .tooLarge)
        let page = texts(try FinalDraftXML.read(long.data))[0].components(separatedBy: "\n    Draft")
        XCTAssertEqual(page.count, 1_001)
        XCTAssertEqual(page.firstIndex { $0.contains("Notes:") }, 199)
    }

    /// What a file costs once it is parsed, given `units` for that, and how often
    /// the reader went on after there were none.
    private func walk(_ file: F, units: Int = 1 << 40) throws -> (refusal: ImportRefusal?, spent: Int, forNothing: Int) {
        let all = 1 << 40, parse = ImportXML.Budget(units: all)
        _ = try ImportXML.parse(file.data, prefixes: [:], budget: parse)
        let given = all - parse.left + units, budget = ImportXML.Budget(units: given)
        var refusal: ImportRefusal?
        do { _ = try FinalDraftXML.read(file.data, budget: budget) } catch { refusal = error as? ImportRefusal }
        return (refusal, units - budget.left, budget.refused)
    }

    func test_oneLineOfTheTitlePageStopsWithTheBudget() throws {
        let notes = String(repeating: F.note("a"), count: 5_000)
        let read = try walk(F("", titlePage: "<Paragraph>\(notes)\(F.text("The Mill"))</Paragraph>"))
        XCTAssertEqual(read.refusal, .tooLarge)
        XCTAssertLessThan(read.forNothing, 10)
    }

    /// Finding the last word reads and copies the text it is in.
    func test_aNoteIsChargedForTheTextItsWordIsFoundIn() throws {
        let long = String(repeating: "a", count: 100_000), notes = String(repeating: F.note("b"), count: 200)
        let ranged = "<ScriptNotes>\(String(repeating: F.note("b", "Range=\"100000,100000\""), count: 200))</ScriptNotes>"
        for (name, file) in [("a word", F(F.paragraph("Action", F.text(long) + notes))),
                             ("spaces", F(F.paragraph("Action", F.text("a" + String(repeating: " ", count: 100_000)) + notes))),
                             ("at a place", F(F.line("Action", long), rest: ranged)),
                             ("at the end", F("", titlePage: F.centred(long) + String(repeating: "<Paragraph>\(F.note("b"))\(F.text("Address"))</Paragraph>", count: 200)))] {
            XCTAssertEqual(try walk(file, units: 1_000_000).refusal, .tooLarge, name)
            // Each reads 25,000 units of text.
            XCTAssertGreaterThan(try walk(file).spent, 200 * 25_000, name)
        }
    }

    func test_notesLeftByTheTitlePageAreCounted() throws {
        func form(_ count: Int) -> String { String(repeating: "<Paragraph>\(F.note("a"))\(F.text("Address"))</Paragraph>", count: count) }
        XCTAssertNil(try walk(F("<Paragraph/>", titlePage: form(250))).refusal)
        XCTAssertEqual(try walk(F("<Paragraph/>", titlePage: form(251))).refusal, .tooLarge)
        let read = try walk(F("", titlePage: F.centred("The Mill") + form(5_000)))
        XCTAssertEqual(read.refusal, .tooLarge)
        XCTAssertLessThan(read.forNothing, 10)
    }

    /// Each title is held against all that its look says.
    func test_aTitleInATitleIsPaidFor() throws {
        let inside = String(repeating: "<SceneProperties Title=\"b\"><AttributedTitle>", count: 60) + F.text(String(repeating: "a", count: 40_000))
            + String(repeating: "</AttributedTitle></SceneProperties>", count: 60)
        XCTAssertEqual(try walk(F(F.line("Scene Heading", "INT. MILL", inside: inside)), units: 100_000).refusal, .tooLarge)
    }

    func test_aScriptWithHundredsOfNotesIsRead() throws {
        let line = String(repeating: "Rain falls on the mill. ", count: 10)
        let lines = (0..<600).map { _ in F.paragraph("Action", F.text(line) + F.note("inside") + F.text(line)) }.joined()
        let ranged = (0..<600).map { F.note("placed", "Range=\"\($0 * 481 + 5),\($0 * 481 + 300)\"") }.joined()
        let file = F(lines, rest: "<ScriptNotes>\(ranged)</ScriptNotes><UnanchoredScriptNotes>\(String(repeating: F.note("loose"), count: 600))</UnanchoredScriptNotes>")
        let read = try walk(file)
        XCTAssertNil(read.refusal)
        XCTAssertLessThan(read.spent, 1_800 * 150)
        XCTAssertEqual(try FinalDraftXML.read(file.data).comments.count, 1_800)
    }

    func test_onlySoManyNotesAreOnOneWord() {
        func file(_ count: Int, _ range: String) -> Data {
            F(F.line("Action", "Rain falls."), rest: "<ScriptNotes>\(String(repeating: F.note("a", "Range=\"\(range)\""), count: count))</ScriptNotes>").data
        }
        for range in ["0,4", "4,4", "0,0"] {
            XCTAssertNil(refusal(file(250, range)), range)
            XCTAssertEqual(refusal(file(251, range)), .tooLarge, range)
        }
        let inside = { F(F.paragraph("Action", String(repeating: F.note("a"), count: $0) + F.text("Rain."))).data }
        XCTAssertNil(refusal(inside(250)))
        XCTAssertEqual(refusal(inside(251)), .tooLarge)
    }

    /// Two hundred notes that all start and end at different places cost what is
    /// open at each: counted in units, never timed.
    func test_rangesThatOverlapArePaidFor() {
        let content = F.line("Action", String(repeating: "a ", count: 1_000))
        let ranges = (0..<200).map { F.note("a", "Range=\"\(2 * $0),\(1_000 + 2 * $0)\"") }.joined()
        let data = F(content, rest: "<ScriptNotes>\(ranges)</ScriptNotes>").data
        XCTAssertNil(refusal(data))
        let alone = F(content, rest: "<ScriptNotes>\(ranges.replacingOccurrences(of: "Range", with: "Place"))</ScriptNotes>").data
        let units = (0..<40).first { refusal(alone, limits: .init(units: $0 * 1_000)) == nil }! * 1_000
        XCTAssertEqual(refusal(data, limits: .init(units: units + 20_000)), .tooLarge)
        XCTAssertNil(refusal(data, limits: .init(units: units + 50_000)))
    }

    // MARK: - Any file at all

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    /// Every word of a file is in what is read from it or counted as lost, each
    /// once. The words are all different, so none can stand in for another.
    func test_everyWordIsReadOrTold() throws {
        var random = Seeded(state: 20_261_222)
        for round in 0..<600 {
            var made: [String] = []
            func words(_ most: Int) -> String {
                (0..<Int.random(in: 1...most, using: &random)).map { _ in
                    made.append("w\(made.count)")
                    return made[made.count - 1]
                }.joined(separator: Bool.random(using: &random) ? " " : "\n")
            }
            func pick(_ all: [String]) -> String { all.randomElement(using: &random)! }
            func text() -> String {
                F.text(pick(["", " "]) + words(3) + " ", pick(["", "", "Style=\"\"", "Style=\"Bold\"", "Style=\"AllCaps\"", "Style=\"HiddenText\"", "RevisionID=\"3\""]))
            }
            let types = ["Scene Heading", "Action", "General", "Character", "Parenthetical", "Dialogue", "Transition", "Shot", "Lyrics", "New Act",
                         "Outline 1", "Of My Own", ""]
            func paragraph(_ depth: Int) -> String {
                var inside = ""
                for _ in 0..<Int.random(in: 0...3, using: &random) {
                    switch Int.random(in: 0..<12, using: &random) {
                    case 0: inside += F.note(words(3))
                    case 1 where depth < 2:
                        inside += "<DualDialogue>\((0..<4).map { _ in paragraph(depth + 1) }.joined())</DualDialogue>"
                    case 2 where depth < 2: inside += "<OmittedScene>\(paragraph(depth + 1))</OmittedScene>"
                    case 3: inside += "<SceneProperties Title=\"\(words(2))\" Summary=\"\(words(2))\"/>"
                    case 4: inside += "<Unheard>\(text())</Unheard>"
                    case 5: inside += "<Picture/>"
                    case 6: inside += "<Alts><AltId>a</AltId></Alts>"
                    default: inside += text()
                    }
                }
                return F.paragraph(pick(types), inside, pick(["", "", "Alignment=\"Center\"", "Number=\"4\""]))
            }
            let content = (0..<Int.random(in: 0...6, using: &random)).map { _ in paragraph(0) }.joined()
            let page = (0..<Int.random(in: 0...5, using: &random)).map { _ in
                pick([F.gap, F.centred("Written by") + F.centred(words(2)), F.centred(words(2)), F.foot(words(3)), F.foot("Copyright " + words(2)), F.foot("Address")])
            }.joined()
            let notes = (0..<Int.random(in: 0...4, using: &random)).map { _ in
                let from = Int.random(in: 0..<40, using: &random)
                return F.note(words(2), pick(["", "Range=\"\(from),\(from)\"", "Range=\"\(from),\(from + Int.random(in: 0..<30, using: &random))\""]))
            }.joined()
            let rest = "<ScriptNotes>\(notes)</ScriptNotes>" + pick([
                "", F.settings("Outline 1", style: "HiddenText") + F.settings("Character", style: "AllCaps"),
                "<AltCollection><Alt><Paragraph>\(text())</Paragraph></Alt></AltCollection>",
                "<ListItems><ListItem Title=\"\(words(2))\"/></ListItems><HeaderAndFooter><Footer><Paragraph>\(text())</Paragraph></Footer></HeaderAndFooter>",
            ])
            let file = F(content, titlePage: page, rest: rest)
            let document = try FinalDraftXML.read(file.data)

            // Letters set as capitals are the same words.
            func ours(_ text: String) -> [String] {
                text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.wholeMatch(of: /w\d+/) != nil }
            }
            // `pick` makes every choice before one is taken, so ask the file.
            let all = ours(file.text.replacingOccurrences(of: "[<>\"]", with: " ", options: .regularExpression))
            let read = ours(texts(document).joined(separator: "\n") + "\n" + document.comments.map(\.text).joined(separator: "\n"))
            let told = document.losses.all.reduce(0) { $0 + $1.words }
            let context = "round \(round)\n\(file.text)\n\(texts(document))\n\(document.losses.all)"
            XCTAssertEqual(Set(all).count, all.count, context)
            XCTAssertEqual(Set(read).count, read.count, context)
            XCTAssertTrue(Set(read).isSubset(of: all), context)
            // "Copyright", which a page may hold, is told with none of them.
            XCTAssertEqual(all.count, read.count + told, context)
            // Every note is somewhere, once.
            let placed = document.paragraphs.flatMap(\.runs).flatMap(\.comments)
            XCTAssertEqual(Set(placed), Set(document.comments.map(\.id)), context)
        }
    }
}
