import XCTest
@testable import MaughamCore
@testable import Maugham

/// The readers over a folder of real files, run by hand. Skips when no folder
/// is named, so it is a skip in the ordinary gate:
///
///     TEST_RUNNER_MAUGHAM_IMPORT_CORPUS="/path/to/folder:/path/to/another" \
///         ./scripts/test.sh only ImportCorpusTests
///
/// `xcodebuild` hands the test host what is prefixed `TEST_RUNNER_`, without the
/// prefix, and `test.sh` passes its environment on. The report is printed and
/// attached to the result.
///
/// **It prints and fails with numbers only.** The files are somebody's work and
/// this repository is public: no name, title or line may reach an output, so no
/// assertion here compares text.
///
/// **Words are counted from the raw file, by code here and not by the readers:**
/// a Word file's XML through `/usr/bin/unzip` and this file's own parser
/// delegate; an old Word file's own piece table; an old Final Draft file's own
/// text blocks; RTF by a small tokenizer; a text file decoded and split. A word is a run between spaces that has a letter
/// or a digit, compared by its letters and digits alone, so marks added by a
/// writer are not words. Every word of the file must be in a written text or a
/// title, or be one of the words a loss says it cost, and no word may be in the
/// output that is not in the file.
///
/// An old Final Draft file's lines are also held to the types its own style runs
/// give them, as read and as Fountain reads what is written. Nothing here counts an
/// `.fdx`; `FinalDraftXMLTests` does, over files it builds.
///
/// Four things are accounted for, not tolerated. A Word list's numbers are not in
/// its text, so the writers add them: all-digit words beyond the file's are
/// allowed up to the count of its numbered or bulleted paragraphs. And a file
/// cut off and padded ends in one byte repeated, which is filler and no word. And
/// what a Final Draft title page says before anybody fills it in may go untold,
/// and one that is filled in gains Fountain's names for its fields.
final class ImportCorpusTests: XCTestCase {

    private static let variable = "MAUGHAM_IMPORT_CORPUS"

    func test_theCorpusLosesNoWordUntold() throws {
        let named = ProcessInfo.processInfo.environment[Self.variable] ?? ""
        try XCTSkipIf(named.isEmpty, "Set TEST_RUNNER_\(Self.variable) to a folder of files to run this.")
        let expansion = ImportSource.expand(named.split(separator: ":").map { URL(fileURLWithPath: String($0)) })
        XCTAssertFalse(expansion.files.isEmpty, "the named folder has no files to read")

        var report: [String] = ["files \(expansion.files.count), passed over \(expansion.passedOver.count)"]
        XCTAssertEqual(expansion.passedOver.filter { $0.reason.message.isEmpty }.count, 0, "passed over without a reason")

        var plan = ImportPlan()
        var total = (in: 0, out: 0, told: 0, refused: 0, counted: 0)
        var slowest = 0.0
        for (n, file) in expansion.files.enumerated() {
            let format = Self.format(file)
            let start = Date()
            let document: ImportedDocument
            do {
                document = try ImportReaders.read(file)
            } catch let refusal as ImportRefusal {
                XCTAssertFalse(refusal.message.isEmpty, "file \(n): refused without a reason")
                report.append("\(n) \(format): refused (\(refusal))")
                total.refused += 1
                plan.add(refused: file, refusal)
                continue
            } catch {
                XCTFail("file \(n): failed with something that is no refusal")
                continue
            }
            let seconds = Date().timeIntervalSince(start)
            slowest = max(slowest, seconds)
            XCTAssertLessThan(seconds, 2, "file \(n): the reader took too long")

            let read = ImportedFile(file, document)
            plan.add(read)
            guard let (raw, listItems) = try Self.rawText(of: file) else {
                report.append("\(n) \(format): not counted")
                XCTFail("file \(n): no independent count for its format")
                continue
            }
            let wordsIn = Self.words(raw)
            let old = OldFinalDraft(file.data)
            if let old { try report.append("\(n) \(format): " + Self.lineTypes(of: read, against: old, n)) }
            var line = "\(n) \(format): in \(wordsIn.count)"
            for form in [ImportPlan.Form.prose, .script] {
                var out: [String] = []
                var told = read.document.losses.all.reduce(0) { $0 + $1.words }
                for part in read.parts {
                    var piece = part.piece
                    piece.form = form
                    let written = read.write(piece)
                    out += Self.words(Self.withoutMarkup(written.text))
                    if piece.title != nil { out += Self.words(read.piece(part.paragraphs).title ?? "") }
                    told += written.losses.all.reduce(0) { $0 + $1.words }
                }
                var missing = Self.count(of: wordsIn, notIn: out)
                let formWords = old.map { _ in missing - Self.extras(of: Self.extras(of: wordsIn, beyond: out), beyond: OldFinalDraft.form).count } ?? 0
                let unfilled = min(formWords, max(missing - told, 0))
                missing -= unfilled
                // The title page's lines are given Fountain's names for them.
                let fields = old == nil ? 0 : FountainTokenizer().parse(read.write(.init(paragraphs: 0..<1, form: .script)).text).titlePage?.count ?? 0
                let added = Self.extras(of: out, beyond: wordsIn)
                let numbers = min(added.filter { $0.allSatisfy(\.isNumber) }.count, listItems)
                let extra = added.count - numbers - fields
                line += ", \(form == .prose ? "prose" : "script") out \(out.count) told \(told) missing \(missing) extra \(extra) list numbers \(numbers) unfilled \(unfilled)"
                XCTAssertEqual(wordsIn.count, out.count - numbers - fields + told + unfilled, "file \(n), form \(form): words in is not words out and told")
                XCTAssertEqual(missing, told, "file \(n), form \(form): words missing that were not told")
                XCTAssertEqual(extra, 0, "file \(n), form \(form): words in the output that the file does not have")
                if form == .prose {
                    total.in += wordsIn.count
                    total.out += out.count - numbers - fields
                    total.told += told
                    total.counted += 1
                }
            }
            report.append(line + String(format: ", rows %d, read %.3fs", read.parts.count, seconds))
        }

        var comparer = ImportComparer()
        let duplicates = try XCTUnwrap(comparer.compare(plan, pieces: [:]))
        var groups: [ImportPlan.Row.ID: [String]] = [:]
        for row in plan.rows { if let group = duplicates[row.id].group { groups[group, default: []].append(Self.format(plan.files[row.file].source)) } }
        report.append("rows \(plan.rows.count), groups \(groups.values.map { $0.joined(separator: " ") }.sorted()), left out \(duplicates.leftOut.count)")
        var alike = (copies: 0, sameWords: 0, drafts: 0)
        for row in plan.rows {
            switch duplicates[row.id].relation {
            case .copy: alike.copies += 1
            case .sameWords: alike.sameWords += 1
            case .draft: alike.drafts += 1
            case .original, nil: break
            }
        }
        report.append("copies \(alike.copies), same words \(alike.sameWords), drafts \(alike.drafts)")
        report.append("total: counted \(total.counted), refused \(total.refused), words in \(total.in), "
            + "out \(total.out), told \(total.told), " + String(format: "slowest read %.3fs", slowest))

        keep(report)
    }

    /// Every Final Draft script of the folder, by itself in a new project: written,
    /// closed, opened again, and its scenes counted there.
    @MainActor
    func test_everyFinalDraftScriptOfTheCorpusLands() async throws {
        let named = ProcessInfo.processInfo.environment[Self.variable] ?? ""
        try XCTSkipIf(named.isEmpty, "Set TEST_RUNNER_\(Self.variable) to a folder of files to run this.")
        let files = ImportSource.expand(named.split(separator: ":").map { URL(fileURLWithPath: String($0)) }).files
            .filter { ["fdr", "fdx", "fdxt"].contains(ImportSource.pathExtension($0.name)) }
        let root = TestTemp.root.appendingPathComponent("corpus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        Document.localIdentitiesForTesting = LocalIdentities.softwareForTesting()
        Document.deviceStateForTesting = OpLogDeviceState(fileURL: root.appendingPathComponent("op-log-state.json"))
        defer {
            Document.localIdentitiesForTesting = nil
            Document.deviceStateForTesting = nil
            try? FileManager.default.removeItem(at: root)
        }
        var report = ["scripts \(files.count)"]
        for (n, file) in files.enumerated() {
            guard let read = try? ImportedFile(reading: file) else { report.append("\(n): refused"); continue }
            var plan = ImportPlan()
            plan.add(read)
            XCTAssertTrue(plan.kind == .kind(.screenplay), "script \(n): not a Screenplay")
            plan.setName("Script \(n)")
            let landed = await ImportLanding.land(plan, newProjectIn: root, sessions: ProjectSessionRegistry(), after: nil, now: Date()) { _ in }
            guard let url = landed.newProject else { XCTFail("script \(n): did not land"); continue }
            let store = try await ProjectStore.load(from: url)
            let script = ScreenplayScriptSource.derive(store: store)
            let shown = script?.lines.filter { $0.element == .sceneHeading }.count ?? 0
            func count(_ isOne: (ScriptLine) -> Bool) -> Int {
                read.document.paragraphs.filter { !$0.isBlank && $0.scriptLine.map(isOne) == true }.count
            }
            let scenes = count { if case .sceneHeading = $0 { true } else { false } }, shots = count { $0 == .shot }
            XCTAssertEqual(shown, scenes + shots, "script \(n): scenes listed")
            let kept = store.manifest.research.first?.children?.first?.path.flatMap { try? Data(contentsOf: url.appendingPathComponent($0)) }
            XCTAssertTrue(kept == file.data, "script \(n): the original is not as it was")
            let text = try? store.derivedCache.displayText(forDocId: XCTUnwrap(TreeWalk.leaves(in: store.manifest.structure).first).id, in: url)
            XCTAssertTrue(text == plan.rows[0].written.text, "script \(n): not kept as written")
            report.append("\(n): scenes \(scenes), shots \(shots), listed \(shown)")
        }
        keep(report)
    }

    private func keep(_ report: [String]) {
        let text = report.joined(separator: "\n")
        print(text)
        let attachment = XCTAttachment(string: text)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: - Counting

    /// How many paragraphs are not what the file's own table says, as read and as
    /// Fountain reads them once written.
    private static func lineTypes(of file: ImportedFile, against old: OldFinalDraft, _ n: Int) throws -> String {
        let own = file.document.paragraphs.filter { $0.scriptLine != nil }
        XCTAssertLessThanOrEqual(own.count, old.types.count, "file \(n): more lines than it has")
        let others = zip(own, old.types).filter { !OldFinalDraft.name($0.scriptLine).contains($1) }.count
        XCTAssertEqual(others, 0, "file \(n): lines of another type than the file gives them")
        // Blank ones at the end are no lines.
        XCTAssertLessThan(old.types.count - own.count, 10, "file \(n): lines left at its end")

        let written = file.write(ImportedFile.Piece(paragraphs: file.document.paragraphs.indices, form: .script))
        var elements: [ScreenplayElement: Int] = [:]
        for line in FountainTokenizer().parse(written.text).lines where !line.content.isEmpty { elements[line.element, default: 0] += 1 }
        func typed(_ types: Int...) -> Int { zip(own, old.types).filter { !$0.isBlank && types.contains($1) }.count }
        let told = written.losses.count(.lineTypes)
        var astray = 0
        for (element, types) in [(ScreenplayElement.sceneHeading, [2, 8]), (.character, [4]), (.parenthetical, [5]), (.transition, [7])] {
            astray += abs(elements[element, default: 0] - types.reduce(0) { $0 + typed($1) })
        }
        XCTAssertLessThanOrEqual(astray, 2 * told, "file \(n): lines Fountain reads as another type, untold")
        func backslashes(_ text: String) -> Int { text.utf8.filter { $0 == UInt8(ascii: "\\") }.count }
        let held = backslashes(written.text) - own.reduce(0) { $0 + backslashes($1.plainText) }
        return "paragraphs \(old.types.count), read \(own.count), of another type \(others); in Fountain \(astray) astray, told \(told), backslashes added \(held)"
    }

    private static func format(_ file: ImportFile) -> String {
        let ext = ImportSource.pathExtension(file.name)
        return ["docx", "doc", "rtf", "fdr", "txt", "text", "md", "markdown", "fountain"].contains(ext) ? ext : "other"
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).compactMap {
            let kept = $0.lowercased().filter { $0.isLetter || $0.isNumber }
            return kept.isEmpty ? nil : kept
        }
    }

    /// Without what a writer adds that holds letters or digits: a picture's
    /// line, a link's address and a footnote's mark.
    private static func withoutMarkup(_ text: String) -> String {
        var out = text
        for (pattern, with) in [
            (#"!\[[^\]\n]*\]\([^)\n]*\)"#, " "), (#"\]\([^)\n]*\)"#, " "),
            (#"\[\^[^\]\n]*\]:?"#, " "),
        ] {
            out = out.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return out
    }

    private static func count(of words: [String], notIn others: [String]) -> Int {
        extras(of: words, beyond: others).count
    }

    private static func extras(of words: [String], beyond others: [String]) -> [String] {
        var left: [String: Int] = [:]
        for word in others { left[word, default: 0] += 1 }
        return words.filter { word in
            guard let held = left[word], held > 0 else { return true }
            left[word] = held - 1
            return false
        }
    }

    /// Everything the file says, told by its bytes, and how many of its
    /// paragraphs are list items. Nil where this cannot tell.
    private static func rawText(of file: ImportFile) throws -> (text: String, listItems: Int)? {
        let data = file.data
        if data.starts(with: [0x50, 0x4B]) { return try wordText(data) }
        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { return OldWord(data).map { ($0.text, 0) } }
        if data.starts(with: Array("{\\rtf".utf8)) { return (rtfText(withoutFiller(data)), 0) }
        if let old = OldFinalDraft(data) { return (old.texts.joined(separator: "\n"), 0) }
        return plainText(data).map { ($0, 0) }
    }

    private static func withoutFiller(_ data: Data) -> Data {
        guard let last = data.last else { return data }
        let run = data.reversed().prefix { $0 == last }.count
        return run > 16 ? data.dropLast(run) : data
    }

    private static func plainText(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        let isMac = data.contains(0x0D) && !data.contains(0x0A)
        return String(data: data, encoding: isMac ? .macOSRoman : .windowsCP1252)
    }

    /// The text of every part that holds words, as the file was before any
    /// tracked change: deletions in, insertions out.
    private static func wordText(_ data: Data) throws -> (text: String, listItems: Int) {
        let zip = TestTemp.root.appendingPathComponent("corpus.zip")
        try data.write(to: zip)
        func unzip(_ arguments: [String]) throws -> Data {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let out = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return out
        }
        let names = String(decoding: try unzip(["-Z1", zip.path]), as: UTF8.self).split(separator: "\n").map(String.init)
        let wanted = names.filter {
            $0.range(of: #"^word/(document|footnotes|endnotes|comments|header\d*|footer\d*)\.xml$"#, options: .regularExpression) != nil
        }
        var out = "", listItems = 0
        for name in wanted {
            let parser = XMLParser(data: try unzip(["-p", zip.path, name]))
            let reader = WordXMLText()
            parser.delegate = reader
            guard parser.parse() else { throw CocoaError(.fileReadCorruptFile) }
            out += reader.text + "\n"
            listItems += reader.listItems
        }
        return (out, listItems)
    }

    private final class WordXMLText: NSObject, XMLParserDelegate {
        var text = ""
        var listItems = 0
        private var skipping = 0
        private var taking = false
        private static let skipped: Set<String> = ["w:ins", "w:moveTo", "mc:Fallback"]

        func parser(_: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            if Self.skipped.contains(name) { skipping += 1 }
            if name == "w:numPr" { listItems += 1 }
            if ["w:t", "w:delText", "a:t", "m:t"].contains(name) { taking = true }
            if ["w:tab", "w:br", "w:cr"].contains(name) { text += " " }
            if name == "w:noBreakHyphen" { text += "-" }
        }

        func parser(_: XMLParser, foundCharacters string: String) {
            if taking, skipping == 0 { text += string }
        }

        func parser(_: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if Self.skipped.contains(name) { skipping -= 1 }
            if ["w:t", "w:delText", "a:t", "m:t"].contains(name) { taking = false }
            if name == "w:p" || name == "a:p" { text += "\n" }
        }
    }

    /// Word 97 and later: the compound file's `WordDocument` stream, and the
    /// piece table that says where its characters are.
    private struct OldWord {
        let text: String

        init?(_ file: Data) {
            let bytes = [UInt8](file)
            func number(_ b: [UInt8], _ at: Int, _ size: Int) -> Int {
                guard at >= 0, at + size <= b.count else { return 0 }
                return (0..<size).reduce(0) { $0 | Int(b[at + $1]) << (8 * $1) }
            }
            let sector = 1 << number(bytes, 30, 2), small = 1 << number(bytes, 32, 2)
            guard sector >= 512 else { return nil }
            func at(_ n: Int) -> [UInt8] {
                let start = (n + 1) * sector
                return start + sector <= bytes.count ? Array(bytes[start..<start + sector]) : []
            }
            var fatSectors = (0..<109).map { number(bytes, 76 + $0 * 4, 4) }
            var more = number(bytes, 68, 4)
            for _ in 0..<number(bytes, 72, 4) {
                let block = at(more)
                fatSectors += (0..<(sector / 4 - 1)).map { number(block, $0 * 4, 4) }
                more = number(block, sector - 4, 4)
            }
            var fat: [Int] = []
            for n in fatSectors.prefix(number(bytes, 44, 4)) {
                let block = at(n)
                fat += (0..<(sector / 4)).map { number(block, $0 * 4, 4) }
            }
            func chain(_ first: Int, _ table: [Int], _ read: (Int) -> [UInt8]) -> [UInt8] {
                var out: [UInt8] = [], n = first, steps = 0
                while n >= 0, n < table.count, steps <= table.count {
                    out += read(n)
                    n = table[n]
                    steps += 1
                }
                return out
            }
            let directory = chain(number(bytes, 48, 4), fat, at)
            var entries: [String: (start: Int, size: Int)] = [:]
            var root = (start: 0, size: 0)
            for offset in stride(from: 0, to: directory.count - 127, by: 128) {
                let length = max(0, number(directory, offset + 64, 2) - 2)
                let name = String(decoding: stride(from: 0, to: min(length, 62), by: 2).map {
                    UInt16(number(directory, offset + $0, 2))
                }, as: UTF16.self)
                let entry = (start: number(directory, offset + 116, 4), size: number(directory, offset + 120, 4))
                if directory[offset + 66] == 5 { root = entry } else if entries[name] == nil { entries[name] = entry }
            }
            let miniStream = chain(root.start, fat, at)
            let miniTable = chain(number(bytes, 60, 4), fat, at)
            let miniFat = (0..<(miniTable.count / 4)).map { number(miniTable, $0 * 4, 4) }
            func stream(_ name: String) -> [UInt8]? {
                guard let entry = entries[name] else { return nil }
                let all = entry.size >= number(bytes, 56, 4) ? chain(entry.start, fat, at) : chain(entry.start, miniFat) {
                    let start = $0 * small
                    return start + small <= miniStream.count ? Array(miniStream[start..<start + small]) : []
                }
                return Array(all.prefix(entry.size))
            }

            guard let word = stream("WordDocument"), number(word, 0, 2) == 0xA5EC, number(word, 2, 2) >= 0xC1,
                  number(word, 10, 2) & 0x100 == 0,
                  let table = stream(number(word, 10, 2) & 0x200 == 0 ? "0Table" : "1Table") else { return nil }
            // Body, footnotes, headers, macros, comments, endnotes, text boxes.
            let characters = (0..<8).reduce(0) { $0 + number(word, 0x4C + $1 * 4, 4) }
            var clx = number(word, 0x1A2, 4)
            while clx < table.count, table[clx] == 1 { clx += 3 + number(table, clx + 1, 2) }
            guard clx < table.count, table[clx] == 2 else { return nil }
            let length = number(table, clx + 1, 4), plc = clx + 5, pieces = (length - 4) / 12
            var units: [UInt16] = []
            for i in 0..<max(0, pieces) {
                let from = number(table, plc + i * 4, 4), to = min(number(table, plc + (i + 1) * 4, 4), characters)
                guard to > from else { continue }
                let fc = number(table, plc + (pieces + 1) * 4 + i * 8 + 2, 4)
                if fc & 0x4000_0000 != 0 {
                    let start = (fc & 0x3FFF_FFFF) / 2
                    guard start + (to - from) <= word.count else { return nil }
                    let narrow = Data(word[start..<start + (to - from)])
                    units += Array((String(data: narrow, encoding: .windowsCP1252) ?? "").utf16)
                } else {
                    units += (0..<(to - from)).map { UInt16(number(word, fc + $0 * 2, 2)) }
                }
            }
            // A field shows its result: what is between its start and its
            // separator is its instruction.
            var out: [UInt16] = []
            var fields: [Bool] = []
            for unit in units {
                switch unit {
                case 0x13: fields.append(true)
                case 0x14: if !fields.isEmpty { fields[fields.count - 1] = false }
                case 0x15: _ = fields.popLast()
                case _ where fields.contains(true): continue
                case 0x07, 0x0B, 0x0C, 0x0D, 0x0E, 0x09: out.append(0x20)
                case 0x1E: out.append(0x2D)
                case 0x01, 0x02, 0x05, 0x08, 0x1F: continue
                default: out.append(unit)
                }
            }
            text = String(decoding: out, as: UTF16.self)
        }
    }

    /// An old Final Draft file: every text in it, found by its blocks, and what
    /// the script's own table says each of its paragraphs is.
    private struct OldFinalDraft {
        /// Each once, the script first; what is no script is the headers and the title page.
        private(set) var texts: [String] = []
        /// The number of a built-in line type for each paragraph of the script.
        private(set) var types: [Int] = []

        /// The form a title page starts as. What nobody filled in is not the writer's.
        static let form = words("""
            (Name of Project) by (Name of First Writer) (Based on, If Any) Revisions by (Names of Subsequent Writers, in Order of Work Performed)
            Current Revisions by (Current Writer, date) Name Address Phone
            """)

        init?(_ data: Data) {
            guard data.count > 64, data[4..<8].elementsEqual("FDpG".utf8) || data.starts(with: [0xFD, 0xFD, 0xFD, 0xFD]) else { return nil }
            let bytes = [UInt8](data)
            func hex(_ range: Range<Int>) -> Int? {
                guard range.upperBound <= bytes.count, bytes[range].allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else { return nil }
                return Int(String(decoding: bytes[range], as: UTF8.self), radix: 16)
            }
            /// By tag, the text's blocks joined.
            var stories: [[Int: [UInt8]]] = []
            for start in bytes.indices where bytes[start...].starts(with: "FFFF00000006".utf8) {
                var blocks: [Int: [UInt8]] = [:], at = start + 26
                while let tag = hex(at..<(at + 4)), let length = hex((at + 4)..<(at + 12)), tag != 0xFFFE, at + 20 + length <= bytes.count {
                    let own = bytes[(at + 20)..<(at + 20 + length)].dropLast()
                    blocks[tag, default: []] += tag == 2 ? own[own.index(after: own.firstIndex(of: 0x2C) ?? own.startIndex)...] : own
                    at += 20 + length
                }
                if blocks[2] != nil { stories.append(blocks) }
            }
            guard let script = stories.first, let text = script[2], let runs = script[5].map(Self.numbers), let table = script[7].map(Self.numbers) else { return nil }
            for story in stories {
                let own = String(data: Data(story[2] ?? []), encoding: .macOSRoman) ?? ""
                if texts.dropFirst().contains(own) { continue }
                texts.append(own)
            }

            /// Each style's own number, and the one it is made from.
            var styles: [(id: Int, base: Int)] = []
            var n = 0
            while n + 37 <= table.count {
                let tabs = 4 * table[n + 29]
                guard n + 37 + tabs <= table.count else { return nil }
                styles.append((table[n + 2], table[n + 34 + tabs]))
                n += 37 + tabs
            }
            var offset = 0
            for paragraph in text.split(separator: 0x0D, omittingEmptySubsequences: false) {
                var style = 0
                for n in stride(from: 0, to: runs.count - 1, by: 2) where runs[n] <= offset { style = runs[n + 1] }
                guard styles.indices.contains(style) else { return nil }
                var id = abs(styles[style].id)
                for _ in styles where id > 8 { id = styles.first { $0.id == id }?.base ?? 0 }
                types.append(id)
                offset += paragraph.count + 1
            }
        }

        /// A block's numbers, all of them.
        private static func numbers(_ data: [UInt8]) -> [Int] {
            var out: [Int] = [], at = 0
            while at < data.count {
                switch data[at] {
                case 0x81, 0x82: out.append(out.last ?? 0); at += 1
                case 0xC1, 0xC2:
                    out += Array(repeating: out.last ?? 0, count: at + 1 < data.count ? Int(data[at + 1]) : 0)
                    at += 2
                default:
                    let digits = data[(at + 1)...].prefix { $0 == 0x2D || (48...57).contains($0) || (65...70).contains($0) }
                    out.append(Int(String(decoding: digits, as: UTF8.self), radix: 16) ?? 0)
                    at += 1 + digits.count
                }
            }
            return out
        }

        /// What a reader should have made of a line type.
        static func name(_ line: ScriptLine?) -> [Int] {
            switch line {
            case .action: return [1, 3]
            case .sceneHeading: return [2]
            case .character: return [4]
            case .parenthetical: return [5]
            case .dialogue: return [6]
            case .transition: return [7]
            case .shot: return [8]
            case .lyric, .centred, nil: return []
            }
        }
    }

    private static func rtfText(_ data: Data) -> String {
        let bytes = [UInt8](data)
        let isMac = String(decoding: bytes.prefix(200), as: UTF8.self).contains("\\mac")
        let encoding: String.Encoding = isMac ? .macOSRoman : .windowsCP1252
        let dropped: Set<String> = ["fonttbl", "colortbl", "stylesheet", "info", "pict", "object", "listtext", "pntext",
                                    "expandedcolortbl", "fldinst", "listtable", "listoverridetable"]
        let spaces: Set<String> = ["par", "line", "tab", "cell", "row", "sect", "page", "column", "footnote", "header", "footer"]
        let shown: [String: String] = ["emdash": "—", "endash": "–", "lquote": "‘", "rquote": "’",
                                       "ldblquote": "“", "rdblquote": "”", "bullet": "•"]
        var out = String.UnicodeScalarView()
        var skipped: [Bool] = [false]
        var skip = 0, unicodeSkip = 1, i = 0
        func put(_ text: String) {
            if skip > 0 { skip -= 1; return }
            if skipped.last == false { out.append(contentsOf: text.unicodeScalars) }
        }
        func byte(_ value: UInt8) { put(String(data: Data([value]), encoding: encoding) ?? "") }
        while i < bytes.count {
            switch bytes[i] {
            case UInt8(ascii: "{"): skipped.append(skipped.last ?? false); i += 1
            case UInt8(ascii: "}"): if skipped.count > 1 { skipped.removeLast() }; i += 1
            case 0, 10, 13: i += 1
            case UInt8(ascii: "\\"):
                i += 1
                guard i < bytes.count else { break }
                var word = ""
                while i < bytes.count, Character(UnicodeScalar(bytes[i])).isASCII, Character(UnicodeScalar(bytes[i])).isLetter {
                    word.append(Character(UnicodeScalar(bytes[i])))
                    i += 1
                }
                if word.isEmpty {
                    let symbol = bytes[i]
                    i += 1
                    switch symbol {
                    case UInt8(ascii: "'"):
                        if i + 1 < bytes.count, let value = UInt8(String(decoding: bytes[i...(i + 1)], as: UTF8.self), radix: 16) {
                            byte(value)
                        }
                        i += 2
                    case UInt8(ascii: "*"): skipped[skipped.count - 1] = true
                    case UInt8(ascii: "~"): put(" ")
                    case UInt8(ascii: "_"): put("-")
                    case UInt8(ascii: "-"): break
                    case 10, 13: put(" ")
                    default: byte(symbol)
                    }
                    continue
                }
                var digits = ""
                if i < bytes.count, bytes[i] == UInt8(ascii: "-") { digits = "-"; i += 1 }
                while i < bytes.count, (48...57).contains(bytes[i]) { digits.append(Character(UnicodeScalar(bytes[i]))); i += 1 }
                if i < bytes.count, bytes[i] == UInt8(ascii: " ") { i += 1 }
                if dropped.contains(word) { skipped[skipped.count - 1] = true }
                if spaces.contains(word) { put(" ") }
                if let text = shown[word] { put(text) }
                if word == "uc" { unicodeSkip = Int(digits) ?? 1 }
                if word == "u", let value = Int(digits), let scalar = UnicodeScalar(value < 0 ? value + 65536 : value) {
                    put(String(scalar))
                    skip = unicodeSkip
                }
                if word == "bin" { i += max(0, Int(digits) ?? 0) }
            default: byte(bytes[i]); i += 1
            }
        }
        return String(out)
    }
}
