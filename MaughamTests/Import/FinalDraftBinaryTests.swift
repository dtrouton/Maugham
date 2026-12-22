import XCTest
import MaughamCore
@testable import Maugham

/// Old Final Draft files, built by `FinalDraftFixture` from invented text.
final class FinalDraftBinaryTests: XCTestCase {
    private typealias F = FinalDraftFixture

    private var scene: F {
        F(.init(.scene, "Int. Boathouse - Day"), .init(.action, "Mara mends a net."), .init(.character, "Mara"), .init(.parenthetical, "(quietly)"),
          .init(.dialogue, "It’s late."), .init(.transition, "Cut to:"), .init(.shot, "The oar"), .init(.general, "Rain."))
    }

    private func read(_ fixture: F) throws -> ImportedDocument { try FinalDraftBinary.read(fixture.data()) }

    private func refusal(_ data: Data, mostPieces: Int = FinalDraftBinary.mostPieces) -> ImportRefusal? {
        do { _ = try FinalDraftBinary.read(data, mostPieces: mostPieces); return nil } catch { return error as? ImportRefusal }
    }

    private func refusal(_ fixture: F, _ edit: @escaping (inout [F.Block]) -> Void) -> ImportRefusal? {
        var fixture = fixture
        fixture.edit = edit
        return refusal(fixture.data())
    }

    private func block(_ blocks: [F.Block], _ tag: Int) -> Int { blocks.firstIndex { $0.tag == tag }! }

    // MARK: - What is read

    func test_eachLineIsWhatTheFileSaysItIs() throws {
        for layout in [F.Layout.records, .single] {
            var fixture = scene
            fixture.layout = layout
            XCTAssertTrue(FinalDraftBinary.isOne(fixture.data()))
            let document = try read(fixture)
            XCTAssertEqual(document.paragraphs.map(\.scriptLine), [
                .sceneHeading(number: nil), .action, .character(isDual: false), .parenthetical, .dialogue, .transition, .shot, .action,
            ])
            // What prints in capitals is in capitals.
            XCTAssertEqual(document.paragraphs.map(\.plainText), [
                "INT. BOATHOUSE - DAY", "Mara mends a net.", "MARA", "(quietly)", "It’s late.", "CUT TO:", "THE OAR", "Rain.",
            ])
            XCTAssertEqual(document.losses.all, [])
            let written = ScriptTextWriter.write(document)
            XCTAssertEqual(written.paragraphs, [
                "INT. BOATHOUSE - DAY", "Mara mends a net.", "MARA\n(quietly)\nIt’s late.", "CUT TO:", ".THE OAR", "Rain.",
            ])
            XCTAssertEqual(written.losses.all, [ImportLoss(kind: .shots, count: 1)])
        }
    }

    func test_aStylesNumberIsOnlyWhatTheFilesOwnTableSays() throws {
        var other = scene
        other.order.reverse()
        XCTAssertNotEqual(other.data(), scene.data())
        XCTAssertEqual(try read(other), try read(scene))
    }

    func test_blankLinesAndBreaksAreKept() throws {
        let document = try read(F(.init(.action, "One.\nTwo."), .init(.action, ""), .init(.dialogue, ""), .init(.action, "“Très” — œuf")))
        XCTAssertEqual(document.paragraphs.map { $0.runs.map(\.text) }, [["One.\nTwo."], [], [], ["“Très” — œuf"]])
        XCTAssertEqual(document.paragraphs.map(\.scriptLine), [.action, .action, .dialogue, .action])
    }

    func test_howTheTextIsCutIntoBlocksMakesNoDifference() throws {
        for size in [1, 7, 4_000] {
            var fixture = scene
            fixture.blockSize = size
            XCTAssertEqual(try read(fixture), try read(scene))
        }
    }

    func test_emphasisIsKeptAndASpellingMarkIsNone() throws {
        let document = try read(F(.init(.action, ("Go ", []), ("now", [0]), (" or", [1]), (" never", [0, 1]), (" ever", [2]), (", Jonha", [29]), (".", []))))
        XCTAssertEqual(document.paragraphs[0].runs, [
            ImportedRun(text: "Go "), ImportedRun(text: "now", traits: .bold), ImportedRun(text: " or", traits: .italic),
            ImportedRun(text: " never", traits: [.bold, .italic]), ImportedRun(text: " ever", underlined: true), ImportedRun(text: ", Jonha."),
        ])
        XCTAssertEqual(document.losses.all, [])
        XCTAssertEqual(ScriptTextWriter.write(document).paragraphs, ["Go **now** *or* ***never*** _ever_, Jonha."])
    }

    func test_aLookThatIsNotKeptIsToldOnce() throws {
        // Raised, in a line and again.
        let raised = try read(F(.init(.action, ("a", []), ("b", [12]), ("c", []), ("d", [12]))))
        XCTAssertEqual(raised.losses.all, [ImportLoss(kind: .formatting, count: 1)])
        // Styles that are not laid out as they should be cost the look, and no line.
        var fixture = scene
        fixture.edit = { $0[$0.firstIndex { $0.tag == 6 }!].count -= 1 }
        let plain = try read(fixture)
        XCTAssertEqual(plain.paragraphs[0].plainText, "Int. Boathouse - Day")
        XCTAssertEqual(plain.losses.all, [ImportLoss(kind: .formatting, count: 1)])
    }

    /// A run whose style has the number of its own start is packed as "the same again".
    func test_aNumberLikeTheOneBeforeItIsRead() throws {
        var fixture = F(.init(.action, "123456789"), .init(.dialogue, "x"))
        fixture.order = [.dialogue, .action]
        fixture.edit = { blocks in
            // Style 10 starts at 10.
            blocks[blocks.firstIndex { $0.tag == 5 }!] = F.runs(5, [(0, 9), (10, 10)], end: 11)
        }
        XCTAssertTrue(fixture.data().contains(Data("\u{2}A".utf8) + [0x81]))
        XCTAssertEqual(try read(fixture).paragraphs.map(\.scriptLine), [.dialogue, .action])
    }

    // MARK: - What is refused

    func test_whatIsNoOldFinalDraftFileIsRefused() {
        for data in [Data(), Data("FDpG".utf8), Data("INT. PIER".utf8), Data([0xFD, 0xFD, 0xFD, 0xFD]), Data([UInt8](repeating: 0xFF, count: 900))] {
            XCTAssertFalse(FinalDraftBinary.isOne(data))
            XCTAssertEqual(refusal(data), .oldFinalDraft)
        }
        // One from another kind of computer keeps its text in other characters.
        var windows = scene
        windows.platform = 0x105
        XCTAssertEqual(refusal(windows.data()), .oldFinalDraft)
        XCTAssertEqual(refusal(F().data()), .oldFinalDraft)
    }

    func test_textThatDoesNotJoinIsRefused() {
        let edits: [(inout [F.Block]) -> Void] = [
            { $0[2].count += 1 }, { $0[2].count -= 1 }, { $0.remove(at: 2) }, { $0.insert($0[2], at: 2) }, { $0.swapAt(1, 2) },
            { $0[1].data.remove(at: 8) }, { $0[1].data.insert(0x61, at: 8) }, { $0[1].data[$0[1].data.count - 1] = 0x61 }, { $0[1].data[0] = 1 },
        ]
        for (n, edit) in edits.enumerated() { XCTAssertEqual(refusal(scene, edit), .oldFinalDraft, "\(n)") }
        XCTAssertNil(refusal(scene) { _ in })
    }

    func test_runsThatDoNotAddUpAreRefused() {
        let end = scene.lines.map { $0.text.count + 1 }.reduce(0, +) - 1
        for tag in [4, 5] {
            let good = [(0, 11), (21, 11)]
            func with(_ block: F.Block) -> ImportRefusal? { refusal(scene) { $0[$0.firstIndex { $0.tag == tag }!] = block } }
            var few = F.runs(tag, good, end: end), many = few
            few.count += 1
            many.count -= 1
            // The end is where it says, and there is more.
            var more = F.runs(tag, good + [(end + 1, 11)], end: end)
            more.count -= 1
            var open = F.runs(tag, good, end: end)
            open.data[open.data.count - 1] = 0x61
            XCTAssertNil(with(F.runs(tag, good, end: end)))
            for (n, bad) in [few, many, more, open, F.runs(tag, [(0, 11), (21, 11), (21, 11)], end: end), F.runs(tag, [(0, 11), (30, 11), (21, 11)], end: end),
                             F.runs(tag, [(1, 11), (21, 11)], end: end), F.runs(tag, good, end: end - 3), F.runs(tag, good, end: end + 1),
                             F.runs(tag, good + [(end, 11)], end: end), F.runs(tag, [], end: end)].enumerated() {
                XCTAssertEqual(with(bad), .oldFinalDraft, "\(tag) \(n)")
            }
            XCTAssertEqual(refusal(scene) { $0.removeAll { $0.tag == tag } }, .oldFinalDraft)
            XCTAssertEqual(refusal(scene) { $0.append(F.runs(tag, good, end: end)) }, .oldFinalDraft)
        }
        // A line that is two things at once.
        XCTAssertEqual(refusal(scene) { $0[$0.firstIndex { $0.tag == 5 }!] = F.runs(5, [(0, 11), (3, 12)], end: end) }, .oldFinalDraft)
    }

    func test_aStyleThatLeadsToNoTypeIsRefused() throws {
        func with(_ block: F.Block, _ kind: ScriptLine? = nil) throws {
            var fixture = F(.init(.general, "Rain."))
            fixture.edit = { $0[$0.firstIndex { $0.tag == 7 }!] = block }
            if let kind { XCTAssertEqual(try read(fixture).paragraphs.map(\.scriptLine), [kind]) } else {
                XCTAssertEqual(refusal(fixture.data()), .oldFinalDraft)
            }
        }
        // The line's style is the tenth.
        let builtIn = Array(0...8)
        try with(F.paragraphStyles(builtIn + [-6]), .dialogue)
        try with(F.paragraphStyles(builtIn + [6]), .dialogue)
        try with(F.paragraphStyles(builtIn + [-6], tabs: 3), .dialogue)
        // One the writer made, from another of theirs, from Character.
        try with(F.paragraphStyles(builtIn + [-12, 12, 11], basedOn: [12: 11, 11: 4]), .character(isDual: false))
        try with(F.paragraphStyles(builtIn + [-12, 12, 11], basedOn: [12: 11, 11: 12]))
        try with(F.paragraphStyles(builtIn + [-12, 12]))
        try with(F.paragraphStyles(builtIn + [-12]))
        try with(F.paragraphStyles(builtIn + [0]))
        try with(F.paragraphStyles(builtIn))
        try with(F.paragraphStyles([0, 1, 2, 3, 0, 0, 0, 0, 0, -6]))
        var short = F.paragraphStyles(builtIn + [-6])
        short.count += 1
        try with(short)
        var long = F.paragraphStyles(builtIn + [-6, -6])
        long.count -= 1
        try with(long)
        try with(F.paragraphStyles(builtIn + [-6], tabs: 33))
    }

    /// Counted, not timed: many lines of a style that is far from a built-in one
    /// cost no more than one line of it.
    func test_aStyleIsFollowedOnceHoweverManyLinesHaveIt() throws {
        /// `links` styles, each made from the one before it, the first from Dialogue.
        func file(_ links: Int, lines: Int) -> Data {
            let own = 9..<(9 + links)
            var fixture = F()
            fixture.lines = Array(repeating: .init(.general, "a"), count: lines)
            fixture.edit = { blocks in
                blocks[blocks.firstIndex { $0.tag == 7 }!] = F.paragraphStyles(
                    Array(0...8) + [-own.last!] + own, basedOn: Dictionary(uniqueKeysWithValues: own.map { ($0, $0 == 9 ? 6 : $0 - 1) }))
            }
            return fixture.data()
        }
        func steps(_ lines: Int) throws -> Int {
            var steps = 0
            let document = try FinalDraftBinary.read(file(FinalDraftBinary.deepestStyle, lines: lines), steps: &steps)
            XCTAssertEqual(document.paragraphs.map(\.scriptLine), Array(repeating: .dialogue, count: lines))
            return steps
        }
        let one = try steps(1)
        XCTAssertGreaterThanOrEqual(one, FinalDraftBinary.deepestStyle, "premise: the chain is followed")
        XCTAssertEqual(try steps(3_000), one)
        // One more is too many, whether or not a line has it.
        XCTAssertEqual(refusal(file(FinalDraftBinary.deepestStyle + 1, lines: 1)), .oldFinalDraft)
        XCTAssertEqual(refusal(scene) { blocks in
            let own = 9..<(10 + FinalDraftBinary.deepestStyle)
            blocks[blocks.firstIndex { $0.tag == 7 }!] = F.paragraphStyles(
                Array(0...8) + F.Kind.allCases.map { -$0.rawValue } + own,
                basedOn: Dictionary(uniqueKeysWithValues: own.map { ($0, $0 == 9 ? 6 : $0 - 1) }))
        }, .oldFinalDraft)
    }

    // MARK: - Beside the script

    private let form = "\r\r(Name of Project)\rby\r(Name of First Writer)\r\r\r(Based on, If Any)\r\r\rRevisions by\r(Names of Subsequent Writers,\r"
        + "in Order of Work Performed)\r\r\rCurrent Revisions by\r(Current Writer, date)\r\r"
    private let formsFoot = "Name\rAddress\rPhone"

    func test_aTitlePageIsFountains() throws {
        var fixture = scene
        (fixture.titlePage, fixture.titleFoot) = (form, formsFoot)
        XCTAssertEqual(try read(fixture), try read(scene))

        let lines = [("(Name of Project)", "The Net:\rA Tide"), ("(Name of First Writer)", "Ada Quill"), ("(Based on, If Any)", "Based on “Tides”"),
                     ("(Current Writer, date)", "Bo Finch, May")]
        fixture.titleFoot = "Ada Quill\r1 Pier Road\rTel: 5"
        fixture.titlePage = lines.reduce(form) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
        let document = try read(fixture)
        XCTAssertEqual(document.losses.all, [])
        XCTAssertNil(document.paragraphs[0].scriptLine)
        let written = ScriptTextWriter.write(document)
        XCTAssertEqual(ParagraphParser.parse(written.text, preservesHeldBlankLines: true).map(\.text), written.paragraphs)
        let script = FountainTokenizer().parse(written.text)
        XCTAssertEqual(script.titlePage?.map { [$0.key, $0.value] }, [
            ["Title", "The Net:\nA Tide"], ["Credit", "by"], ["Author", "Ada Quill"], ["Source", "Based on “Tides”"],
            ["Contact", "Ada Quill\n1 Pier Road\nTel: 5"], ["Notes", "Current Revisions by\nBo Finch, May"],
        ])
        XCTAssertEqual(script.lines.first { $0.element != .titlePage && !$0.content.isEmpty }?.content, "INT. BOATHOUSE - DAY")
        XCTAssertEqual(written.losses.all, [ImportLoss(kind: .shots, count: 1)])
    }

    /// Its fields as they are written, and whether the writer is asked to look.
    private func titlePage(_ text: String, foot: String? = nil) throws -> (page: String?, isTold: Bool) {
        var fixture = scene
        (fixture.titlePage, fixture.titleFoot) = (text, foot)
        let document = try read(fixture)
        let isThere = document.paragraphs.count > scene.lines.count
        XCTAssertEqual(document.losses.all, document.losses.count(.titlePage) == 0 ? [] : [ImportLoss(kind: .titlePage, count: 1)])
        return (isThere ? document.paragraphs[0].plainText : nil, document.losses.count(.titlePage) > 0)
    }

    func test_everyLineTypedOnATitlePageIsInIt() throws {
        for (text, foot, want) in [
            ("The Net", nil, "Title: The Net"), ("The Net\rby\r(Name of First Writer)", nil, "Title: The Net"), ("(Name of Project)\rby", nil, nil),
            ("The Net\r\rWritten by\rAda\rBo\r\rDraft two", "2 May", "Title: The Net\nCredit: Written by\nAuthor:\n    Ada\n    Bo\nDraft date: Draft two\nContact: 2 May"),
            ("The Net", "Address\rPhone 5", "Title: The Net\nContact: Phone 5"),
            ("Phone\rby\rAda", "Name\rPhone", "Title: Phone\nCredit: by\nAuthor: Ada"),
            ("The Net\rby\rAda\r\rRevisions by\r\rCurrent Revisions by\rBo", nil, "Title: The Net\nCredit: by\nAuthor: Ada\nNotes:\n    Current Revisions by\n    Bo"),
            ("The Net\rRevisions by\rBo", nil, "Title: The Net\nNotes:\n    Revisions by\n    Bo"),
            // The space between them is as wide as the writer made it.
            ("The Net\r\rWritten by\r\rAda Quill\r\r", "1 Pier Road\rHarbour", "Title: The Net\nCredit: Written by\nAuthor: Ada Quill\nContact:\n    1 Pier Road\n    Harbour"),
            ("The Net\r\r\rby\r\r\rAda Quill", nil, "Title: The Net\nCredit: by\nAuthor: Ada Quill"),
            ("Stand By\rby\rAda Quill", nil, "Title: Stand By\nCredit: by\nAuthor: Ada Quill"),
        ] as [(String, String?, String?)] {
            let read = try titlePage(text, foot: foot)
            XCTAssertEqual(read.page, want)
            XCTAssertFalse(read.isTold, text)
        }
    }

    /// Nothing says what these are, so the writer is asked to look.
    func test_aLineSortedOnlyByWhereItStoodIsTold() throws {
        for (text, foot, want) in [
            ("The Net\r\rWritten by\r\rAda Quill\r\r\r1 Pier Road\rHarbour", nil,
             "Title: The Net\nCredit: Written by\nAuthor: Ada Quill\nContact:\n    1 Pier Road\n    Harbour"),
            ("The Net\rby\rAda\r\r\rTides, a novel", nil, "Title: The Net\nCredit: by\nAuthor: Ada\nSource: Tides, a novel"),
            ("The Net\rby\rAda\r\rBo", nil, "Title: The Net\nCredit: by\nAuthor:\n    Ada\n    Bo"),
            ("The Net\r\rA play", nil, "Title: The Net\nNotes: A play"),
        ] as [(String, String?, String?)] {
            let read = try titlePage(text, foot: foot)
            XCTAssertEqual(read.page, want)
            XCTAssertTrue(read.isTold, text)
        }
        XCTAssertEqual(ImportLoss(kind: .titlePage, count: 1).sentence(), "The lines of the title page are sorted by where they stood. Check how it reads.")
        XCTAssertEqual(ImportLoss(kind: .titlePage, count: 1).weight, .shown)
    }

    func test_theWordsOfAHeaderAreTold() throws {
        var fixture = scene
        fixture.headers = ["[].", " ", "The Net, draft 2 []", "The Net, draft 2 []"]
        XCTAssertEqual(try read(fixture).losses.all, [ImportLoss(kind: .headersAndFooters, count: 1, words: 4)])
        // One whose text does not join has no words to count.
        fixture.headers = []
        let broken = fixture.data() + Data(F.story([F.text(Array("ab".utf8), at: 5)], ends: true))
        XCTAssertEqual(try FinalDraftBinary.read(broken).losses.all, [ImportLoss(kind: .missing, count: 1)])
        fixture.headers = ["The Net, draft 2 []"]
        // In the older layout nothing says what a text beside the script is.
        fixture.layout = .single
        XCTAssertEqual(try read(fixture).losses.all, [ImportLoss(kind: .missing, count: 1, words: 4)])
    }

    func test_aFileWhoseEndIsGoneSaysSo() throws {
        for layout in [F.Layout.records, .single] {
            var fixture = scene
            fixture.layout = layout
            (fixture.titlePage, fixture.titleFoot) = (form, formsFoot)
            fixture.headers = ["[].", "[]. "]
            let whole = fixture.data()
            for cut in [30, 150] {
                let short = whole.dropLast(cut), padded = short + Data(repeating: 0xFF, count: cut)
                for data in [Data(short), Data(padded)] {
                    let document = try FinalDraftBinary.read(data)
                    XCTAssertEqual(document.losses.all, [ImportLoss(kind: .damagedEnd, count: 1)], "\(layout) \(cut)")
                    XCTAssertEqual(document.paragraphs.count, 8)
                }
            }
            XCTAssertEqual(try FinalDraftBinary.read(whole + Data(repeating: 0xFF, count: 90)).losses.all, [])
        }
        // A title page cut in its words is not taken for one: what is left of the form would look typed.
        var fixture = scene
        (fixture.titlePage, fixture.titleFoot) = (form, formsFoot)
        let document = try FinalDraftBinary.read(fixture.data().dropLast(400))
        XCTAssertEqual(document.paragraphs.count, 8)
        XCTAssertEqual(document.losses.all.map(\.kind), [.missing, .damagedEnd])
    }

    func test_whatIsSetInALineIsCounted() throws {
        var fixture = F(.init(.action, ("A net", []), ("[]", [10]), (" and an oar", [])))
        fixture.edit = { blocks in
            // The last style's field that says it stands for something.
            let at = blocks.firstIndex { $0.tag == 6 }!
            let short = Set(0...6).union(9...16).union(39...70).union(73...75)
            let styles = [0, 1, 2, 3, 4, 5, 6, 7, 8, -3, -3]
            blocks[at] = F.Block(tag: 6, count: styles.count, data: F.packed([(1, 11)] + styles.enumerated().flatMap { n, id in
                (0..<77).map { (short.contains($0) ? 1 : 2, $0 == 8 ? id : $0 == 37 && n == 10 ? 1 : 0) }
            }))
        }
        let document = try read(fixture)
        XCTAssertEqual(document.paragraphs[0].plainText, "A net and an oar")
        XCTAssertEqual(document.losses.all, [ImportLoss(kind: .embedded, count: 1)])
    }

    // MARK: - Bounds

    func test_aLengthPastTheFileIsNotFollowed() {
        for tag in [0, 2, 4, 5, 7] {
            for length in [0xFFFF_FFFF, 0x7FFF_FFFF, 100_000, 0] {
                XCTAssertEqual(refusal(scene) { blocks in blocks[blocks.firstIndex { $0.tag == tag }!].length = length }, .oldFinalDraft)
            }
        }
        // The length a text gives itself.
        XCTAssertEqual(refusal(scene) { $0[1].data = [0] + "FFFFFFFF,".utf8 + $0[1].data.dropFirst(4) }, .oldFinalDraft)
        for tag in [4, 5, 7] {
            XCTAssertEqual(refusal(scene) { blocks in blocks[blocks.firstIndex { $0.tag == tag }!].count = 150_000 }, .oldFinalDraft)
            XCTAssertEqual(refusal(scene) { blocks in blocks[blocks.firstIndex { $0.tag == tag }!].count = 0xFFFF_FFFF }, .tooLarge)
        }
        XCTAssertEqual(refusal(scene) { blocks in blocks[blocks.firstIndex { $0.tag == 6 }!].count = 0xFFFF_FFFF }, .tooLarge)
        XCTAssertEqual(refusal(scene.data() + Data(count: FinalDraftBinary.mostBytes)), .tooLarge)
    }

    func test_moreLinesThanAnyScriptAreRefused() {
        let rain = F.Line(.action, "a")
        var fixture = F()
        fixture.lines = Array(repeating: rain, count: 30)
        XCTAssertEqual(refusal(fixture.data(), mostPieces: 29), .tooLarge)
        XCTAssertNil(refusal(fixture.data(), mostPieces: 30))
    }

    /// Texts whose blocks lead into one chain would each walk all of it.
    func test_aBlockIsWalkedOnce() throws {
        var fixture = scene
        fixture.headers = []
        let shared = F.story([F.text(Array("a".utf8), at: 0)], ends: true)
        let head = Array(shared.prefix(26))
        // The first's own block reaches over the second to what both go on with.
        let over = F.Block(tag: 9, count: 0, data: head)
        let data = fixture.data() + Data(head + over.bytes + shared.dropFirst(26))
        XCTAssertEqual(try FinalDraftBinary.read(data).losses.all, [
            ImportLoss(kind: .headersAndFooters, count: 1, words: 1), ImportLoss(kind: .damagedEnd, count: 1),
        ])
    }

    /// Each text here is the one before it and a little more.
    func test_textsInsideTextsAreNotReadOverAndOver() {
        var nested: [UInt8] = []
        for _ in 0..<40 { nested = F.story([F.text(nested, at: 0)], ends: true) }
        XCTAssertEqual(refusal(scene.data() + Data(nested)), .tooLarge)
    }

    /// Whatever is done to a file, it is refused or read, and what is read is no
    /// larger than the file.
    func test_aSpoiltFileIsAnsweredOrRefused() throws {
        var fixture = scene
        fixture.titlePage = form.replacingOccurrences(of: "(Name of Project)", with: "The Net")
        fixture.lines.append(.init(.dialogue, ("One", [0]), (" two", [1]), (" three", [])))
        var seed: UInt64 = 0x2545_F491_4F6C_DD1D
        func random(_ below: Int) -> Int {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Int(seed % UInt64(below))
        }
        var tally = (read: 0, refused: 0)
        for layout in [F.Layout.records, .single] {
            fixture.layout = layout
            let whole = [UInt8](fixture.data())
            for round in 0..<1_500 {
                var bytes = whole
                for _ in 0...random(3) {
                    let at = random(bytes.count)
                    switch round % 5 {
                    case 0: bytes.removeSubrange(at...)
                    case 1: bytes[at] = UInt8(random(256))
                    case 2: bytes.insert(contentsOf: (0..<random(60)).map { _ in UInt8(random(256)) }, at: at)
                    case 3: bytes.removeSubrange(at..<min(at + random(40), bytes.count))
                    // Digits for digits, which leaves the headers readable and wrong.
                    default: bytes.indices.dropFirst(at).first { (0x30...0x39).contains(bytes[$0]) }.map { bytes[$0] = UInt8(ascii: "0") + UInt8(random(10)) }
                    }
                    if bytes.isEmpty { break }
                }
                do {
                    let document = try FinalDraftBinary.read(Data(bytes))
                    tally.read += 1
                    XCTAssertLessThanOrEqual(document.paragraphs.flatMap(\.runs).reduce(0) { $0 + $1.text.count }, bytes.count)
                } catch {
                    XCTAssertTrue(error is ImportRefusal)
                    tally.refused += 1
                }
            }
        }
        XCTAssertGreaterThan(tally.read, 100)
        XCTAssertGreaterThan(tally.refused, 100)
    }
}
