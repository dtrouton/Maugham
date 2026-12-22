import Foundation
import MaughamCore

/// Reads a script from Final Draft 8 or later (`.fdx`, or a template, `.fdxt`),
/// or one another app saved as that. Pure: bytes in, a document out, or an
/// `ImportRefusal`.
///
/// Final Draft publishes no description of the format. This rests on what
/// others have worked out, and on 64 files people have made public: some
/// written by Final Draft 8 to 13, some by Fade In and other apps, some made by
/// hand as samples. It reads them all, and loses no word untold but those of a
/// title page nobody filled in (2026-12-22). None is here, no code is taken from
/// any of these, and no script of the writer's own has been tried:
/// - `github.com/sfingali/open-fdx-toolkit`, `FDX_SPEC.md`: the elements, the
///   line types, `Style` as names joined by `+`, `DualDialogue` inside a
///   paragraph, `ScriptNote`, `Summary`.
/// - `github.com/rsdoiel/fdx` and `github.com/wildwinter/screenplay-tools`:
///   models of the whole file, with files Final Draft and Fade In wrote.
/// - `github.com/lmparppei/Beat`, its importer: a note's `Range` is where it
///   starts and ends, and revision 0 is none.
///
/// Seen in files Final Draft wrote:
/// - A `Text` without a `Style` looks as `ElementSettings` says its line type
///   does, so a heading typed in small letters prints in capitals, and outline
///   lines among the script's own are hidden. With a `Style`, that is its look.
/// - `Range` counts characters through the paragraphs of `Content`, one for the
///   end of each. A `DualDialogue` counts as two, whatever is in it: notes and
///   spelling marks after one fall on words only so.
/// - The name of whoever wrote a note is `WriterName` from version 6 on, and
///   `Author`, often empty, before.
/// - `PaginateAs` says how a line type sits on a page. For Final Draft's own that
///   is not what it is: "End of Act" paginates as a speaker.
/// - The `Cast` is the voices the app reads aloud with, unless it names an
///   actor who is not among its `Actors`.
///
/// Assumed, for want of a file that shows it:
/// - A type of the writer's own is the one it paginates as. The few met are all
///   action.
/// - A character of two UTF-16 units counts as two in a `Range`.
/// - An omitted scene is an `OmittedScene` inside the heading that reads
///   "OMITTED", and adds nothing to a `Range`; nor does a picture.
/// - A paragraph shows one of its `Alts`, and `AltCollection` holds them all.
/// - The time of a note, which names no zone, is taken for universal time.
enum FinalDraftXML {

    struct Limits {
        var bytes = 64 * 1024 * 1024
        /// `ImportXML.Budget`. A line in the wordiest file met takes under 40, so
        /// this is forty features, or one with 20 MB of pictures in it.
        var units = 8_000_000
        /// On one word.
        var commentsTogether = 250
    }

    typealias Node = ImportXML.Node

    static func read(_ data: Data, limits: Limits = .init()) throws -> ImportedDocument {
        guard data.count <= limits.bytes else { throw ImportRefusal.tooLarge }
        return try read(data, limits: limits, budget: ImportXML.Budget(units: limits.units))
    }

    /// `budget` stands for `limits.units`, for whoever asks what was spent.
    static func read(_ data: Data, limits: Limits = .init(), budget: ImportXML.Budget) throws -> ImportedDocument {
        let root = try ImportXML.parse(data, prefixes: [:], budget: budget)
        guard root.name == "FinalDraft" else { throw ImportRefusal.notFinalDraft }
        let content = root.children.filter { $0.name == "Content" }
        guard !content.isEmpty else { throw ImportRefusal.damaged }

        var walk = Walk(root, limits: limits, budget: budget)
        if let page = root.child("TitlePage") { walk.titlePage(page) }
        for part in content where !budget.isSpent { walk.blocks(part) }
        for part in root.children where !budget.isSpent { walk.aside(part) }
        let document = walk.finished()
        guard !budget.isSpent else { throw ImportRefusal.tooLarge }
        return document
    }

    // MARK: - Words

    /// What the app keeps for itself, with nothing of the writer's in it.
    private static let settings: Set<String> = [
        "ElementSettings", "Revisions", "SmartType", "MoresAndContinueds", "SceneNumberOptions", "SpellCheckIgnoreLists", "SplitState",
        "Macros", "Actors", "WindowState", "TextState", "CastList", "CharacterHighlighting", "TargetScriptLength", "WriterMarkup",
        "DocumentRef", "Navigator", "ScriptNavigatorPreferences", "CharacterNavigatorPreferences", "TagsNavigatorPreferences",
        "SceneNavigatorPreferences", "TableColumnSettings", "ChartOptions", "ScriptNoteDefinitions", "PageLayout", "Images", "AltId",
    ]

    /// All the words in it, a line for each paragraph.
    private static func shown(_ node: Node, _ budget: ImportXML.Budget) -> String {
        var out = ""
        gather(node, &out, budget)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func gather(_ node: Node, _ out: inout String, _ budget: ImportXML.Budget) {
        guard !settings.contains(node.name) else { return }
        var title = ""
        if node.name == "SceneProperties" || node.name == "ListItem" {
            title = node["Title"] ?? ""
            out += (node["Summary"] ?? "") + "\n"
        }
        // Between elements there is only the file's own indenting.
        if node.name == "Text" || WordText.words(node.text) > 0 { out += node.text }
        for child in node.children where !budget.isSpent {
            let start = out.utf8.count
            gather(child, &out, budget)
            guard child.name == "AttributedTitle", !title.isEmpty else { continue }
            // A title with a look is there twice. One in another is read again.
            budget.spend((out.utf8.count - start) / 4)
            if out[out.utf8.index(out.startIndex, offsetBy: start)...].trimmingCharacters(in: .whitespacesAndNewlines) == title { title = "" }
        }
        if node.name != "Text" { out += "\n" + title + "\n" }
    }

    /// How a stretch of text looks.
    fileprivate struct Look {
        var traits: EmphasisTraits = []
        var isUnderlined = false
        /// Prints in capitals, whatever was typed.
        var isCapitals = false
        var isHidden = false
        /// A look a script has no mark for.
        var isOdd = false

        init(_ style: String) {
            for name in style.lowercased().split(separator: "+") {
                switch name.trimmingCharacters(in: .whitespaces) {
                case "bold": traits.insert(.bold)
                case "italic": traits.insert(.italic)
                case "strikeout": traits.insert(.strikethrough)
                case "underline": isUnderlined = true
                case "allcaps": isCapitals = true
                case "hiddentext": isHidden = true
                case "", "0": break
                default: isOdd = true
                }
            }
        }
    }

    // MARK: - The walk

    fileprivate struct Walk {
        let limits: Limits
        let budget: ImportXML.Budget
        /// Of each line type, by its name in small letters.
        private var looks: [String: Look] = [:]
        private var alignments: [String: String] = [:]
        private var bases: [String: String] = [:]
        private let voices: Set<String>

        private var document = ImportedDocument()

        // The paragraph being read.
        private var runs: [ImportedRun] = []
        /// It holds something that is not written where it stands.
        private var hasMore = false
        /// How many have spoken in the dual dialogue being read.
        private var speakers: Int?

        // Told once a file.
        private var isPlainer = false
        private var hasMarks = false
        /// What the paragraphs that have alternates show.
        private var chosen: Set<String> = []

        // Notes on a range of the text.
        private struct Range { let id: String; let lower: Int; let upper: Int }
        /// By where they start.
        private var ranges: [Range] = []
        private var next = 0
        private var open: [Range] = []
        /// The ids of `open`, one array that every run under them shares.
        private var openNotes: [String] = []
        private var areOpenPlaced = false
        /// How far into the text of `Content` the walk is, and where one of
        /// `ranges` next starts or ends.
        private var at = 0
        private var stop = 0

        private var placed: Set<String> = []
        /// Notes on no words, for the next one.
        private var waiting: [String] = []

        init(_ root: Node, limits: Limits, budget: ImportXML.Budget) {
            self.limits = limits
            self.budget = budget
            voices = Set(root.child("Actors")?.children.compactMap { $0["Name"] } ?? [])
            for settings in root.children where settings.name == "ElementSettings" {
                guard let written = settings["Type"] else { continue }
                let type = Self.typeName(written)
                looks[type] = settings.child("FontSpec")?["Style"].map(Look.init)
                alignments[type] = settings.child("ParagraphSpec")?["Alignment"]?.lowercased()
                if !Self.ownTypes.contains(type) { bases[type] = Self.typeName(settings.child("Behavior")?["PaginateAs"]) }
            }
            for list in root.children where ["ScriptNotes", "UnanchoredScriptNotes"].contains(list.name) {
                for note in list.children where !budget.isSpent {
                    guard note.name == "ScriptNote" else { lose(note, as: .missing); continue }
                    guard let id = comment(note), let places = note["Range"]?.split(separator: ","), places.count == 2,
                          let lower = Int(places[0].trimmingCharacters(in: .whitespaces)),
                          let upper = Int(places[1].trimmingCharacters(in: .whitespaces)), 0 <= lower, lower <= upper else { continue }
                    ranges.append(Range(id: id, lower: lower, upper: upper))
                }
                loose(list)
            }
            ranges.sort { ($0.lower, $0.upper) < ($1.lower, $1.upper) }
            stop = ranges.first?.lower ?? .max
        }

        // MARK: Lines

        /// Types Final Draft has that Fountain does not.
        private static let ownTypes: Set<String> = [
            "new act", "end of act", "cast list", "sequence", "summary", "note", "outline 1", "outline 2", "outline 3", "outline 4", "outline body",
        ]

        private static func typeName(_ written: String?) -> String { written?.trimmingCharacters(in: .whitespaces).lowercased() ?? "" }

        /// The line a type that Fountain has too is; nil for any other.
        private static func line(_ type: String, isCentred: Bool) -> ScriptLine? {
            switch type {
            case "scene heading": return .sceneHeading(number: nil)
            case "character": return .character(isDual: false)
            case "parenthetical": return .parenthetical
            case "dialogue": return .dialogue
            case "transition": return .transition
            case "shot": return .shot
            case "lyrics", "lyric": return .lyric
            case "action", "general": return isCentred ? .centred : .action
            default: return nil
            }
        }

        /// What a paragraph's type and attributes make of it. Asked once, since a
        /// dual dialogue in it ends it and it goes on.
        private struct Kind {
            var line: ScriptLine
            let look: Look?
            /// Neither a type Fountain has nor one that paginates as it.
            var isUnknown = false
            /// Has a number, and is no heading.
            var isNumbered = false
            var isPlainer = false
        }

        private func kind(_ node: Node) -> Kind {
            let type = Self.typeName(node["Type"])
            let own = node["Alignment"]?.lowercased(), usual = alignments[type]
            let isCentred = (own ?? usual) == "center"
            // One step, so no chain and no loop.
            let known = Self.line(type.isEmpty ? "action" : type, isCentred: isCentred)
                ?? bases[type].flatMap { Self.line($0, isCentred: isCentred) }
            var kind = Kind(line: known ?? (isCentred ? .centred : .action), look: looks[type], isUnknown: known == nil)
            if case .sceneHeading = kind.line {
                kind.line = .sceneHeading(number: [node["Number"], node.child("SceneProperties")?["Number"]].compactMap { $0 }.first { !$0.isEmpty })
            } else {
                kind.isNumbered = node["Number"]?.isEmpty == false
            }
            kind.isPlainer = node["StartsNewPage"]?.lowercased() == "yes"
            if kind.line != .centred, let own, own != usual, own == "center" || (own == "right" && kind.line != .transition) { kind.isPlainer = true }
            return kind
        }

        mutating func blocks(_ node: Node) {
            loose(node)
            for child in node.children where !budget.isSpent {
                switch child.name {
                case "Paragraph": paragraph(child)
                case "DualDialogue": dual(child)
                default: self.child(child, nil)
                }
            }
        }

        private mutating func dual(_ node: Node) {
            guard speakers == nil else { return blocks(node) }
            reach(at)
            speakers = 0
            blocks(node)
            speakers = nil
            at += 2
        }

        private mutating func paragraph(_ node: Node) {
            budget.spend(3) // what a paragraph takes, which its bytes may not
            loose(node)
            let kind = kind(node)
            let losses = document.losses.count(.missing)
            begin()
            for child in node.children where !budget.isSpent {
                if child.name == "DualDialogue" {
                    hasMore = true
                    end(kind)
                    dual(child)
                    hasMore = true
                } else {
                    self.child(child, kind.look)
                }
            }
            if document.losses.count(.missing) > losses { hasMore = true }
            if node.child("Alts") != nil {
                chosen.insert(node.children.filter { $0.name == "Text" }.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if speakers == nil { reach(at) }
            end(kind)
            if speakers == nil { at += 1 }
        }

        private mutating func begin() { (runs, hasMore) = ([], false) }

        /// Anything in a paragraph but a dual dialogue.
        private mutating func child(_ node: Node, _ look: Look?) {
            switch node.name {
            case "Text": write(node, look)
            case "ScriptNote":
                if let id = comment(node) { refer(id) }
            case "SceneProperties": lose(node, as: .planning)
            case "OmittedScene":
                document.losses.add(.omittedScenes, words: words(in: node))
            case "Alts": lose(node, as: .alternates)
            case "Picture":
                document.losses.add(.images)
                hasMore = true
            default: lose(node, as: .missing)
            }
        }

        /// The paragraph as what `kind` makes it, unless all there was in it is
        /// told or written elsewhere.
        private mutating func end(_ kind: Kind) {
            // So that no later note is put on a word already written.
            defer { begin() }
            let isBlank = !runs.contains { $0.text.contains { !$0.isWhitespace } }
            guard !(isBlank && hasMore) else { return }
            var line = kind.line
            if case .character = line {
                speakers? += 1
                line = .character(isDual: speakers == 2)
            }
            if kind.isUnknown, !isBlank { document.losses.add(.lineTypes) }
            if kind.isNumbered { document.losses.add(.sceneNumbers) }
            if kind.isPlainer { isPlainer = true }
            document.paragraphs.append(ImportedParagraph(role: .script(line), runs: runs))
        }

        // MARK: Text

        private mutating func write(_ node: Node, _ usual: Look?) {
            for child in node.children where !budget.isSpent { lose(child, as: .missing) }
            for mark in ["RevisionID", "TagNumber"] where !["", "0"].contains(node[mark] ?? "") { hasMarks = true }
            let look = node["Style"].map(Look.init) ?? usual ?? Look("")
            if look.isOdd || isColoured(node["Color"], "0") || isColoured(node["Background"], "F") { isPlainer = true }
            if look.isHidden {
                let words = WordText.words(node.text)
                if words > 0 { document.losses.add(.hiddenText, words: words) }
                hasMore = true
            }
            func add(_ text: String) { if !look.isHidden { put(text, look) } }
            guard speakers == nil, !isTitlePage else { return add(node.text) }

            let text = node.text
            var from = text.startIndex
            // `reach` does nothing once the budget is spent, and `stop` stays behind.
            repeat {
                reach(at)
                guard !budget.isSpent else { return }
                let left = text.utf16.distance(from: from, to: text.endIndex)
                // One inside a character of two units stands for its start.
                let to = stop - at >= left ? text.endIndex : text.utf16.index(from, offsetBy: stop - at)
                add(String(text[from..<to]))
                at += text.utf16.distance(from: from, to: to)
                from = to
            } while from < text.endIndex
        }

        /// "#RRRRGGGGBBBB", which is all one digit where nobody chose it.
        private func isColoured(_ colour: String?, _ digit: Character) -> Bool {
            colour.map { $0.contains { $0 != "#" && $0 != digit } } ?? false
        }

        private mutating func put(_ text: String, _ look: Look) {
            guard !text.isEmpty else { return }
            var run = ImportedRun(text: look.isCapitals ? text.uppercased() : text, traits: look.traits, underlined: look.isUnderlined,
                                  comments: openNotes)
            if let start = run.text.firstIndex(where: { !$0.isWhitespace }) {
                if !areOpenPlaced { placed.formUnion(openNotes) }
                areOpenPlaced = true
                if !waiting.isEmpty {
                    let end = run.text[start...].firstIndex(where: \.isWhitespace) ?? run.text.endIndex
                    var word = run
                    word.text = String(run.text[..<end])
                    word.comments += waiting
                    check(word.comments.count)
                    placed.formUnion(waiting)
                    waiting = []
                    runs.append(word)
                    run.text = String(run.text[end...])
                }
            }
            if !run.text.isEmpty { runs.append(run) }
        }

        // MARK: Notes

        /// Records what a note says, under a title or kind it was given. Nil for
        /// one that says nothing.
        private mutating func comment(_ node: Node) -> String? {
            budget.spend(50) // its date is slow to read
            let text = shown(node), name = node["Name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !(text.isEmpty && name.isEmpty) else { return nil }
            let head = [node["Type"] ?? "", name == text ? "" : name].filter { !$0.isEmpty }.joined(separator: ": ")
            let author = [node["WriterName"], node["Author"]].compactMap { $0 }.first { !$0.isEmpty } ?? ""
            let id = "n\(document.comments.count + 1)"
            document.comments.append(ImportedComment(
                id: id, author: author, date: (node["DateTime"] ?? node["DateModified"]).flatMap(date),
                text: [head, text].filter { !$0.isEmpty }.joined(separator: "\n")))
            return id
        }

        private static let calendar = Calendar(identifier: .gregorian)

        /// "20270131T235959".
        private func date(_ written: String) -> Date? {
            guard let match = written.wholeMatch(of: /(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)Z?/) else { return nil }
            let parts = DateComponents(
                timeZone: TimeZone(identifier: "UTC"), year: Int(match.1), month: Int(match.2), day: Int(match.3),
                hour: Int(match.4), minute: Int(match.5), second: Int(match.6))
            return Self.calendar.date(from: parts)
        }

        /// More notes on one word than any script has make a little text cost much.
        private func check(_ count: Int) { if count > limits.commentsTogether { budget.spend(.max) } }

        /// Starts and ends the notes that do so by `place`.
        private mutating func reach(_ place: Int) {
            guard place >= stop, !budget.isSpent else { return }
            // One that held no words.
            for note in open where !budget.isSpent && note.upper <= place && !placed.contains(note.id) { refer(note.id) }
            open.removeAll { $0.upper <= place }
            while !budget.isSpent, next < ranges.count, ranges[next].lower <= place {
                if ranges[next].upper <= place { refer(ranges[next].id) } else { open.append(ranges[next]) }
                next += 1
            }
            check(open.count)
            budget.spend(open.count)
            openNotes = open.map(\.id)
            areOpenPlaced = false
            stop = min(next < ranges.count ? ranges[next].lower : .max, open.map(\.upper).min() ?? .max)
        }

        /// A note on no words goes on the word before it, or on the next one
        /// where the paragraph has none yet.
        private mutating func refer(_ id: String) {
            guard !budget.isSpent else { return }
            if Self.mark(id, onTheLastWordOf: &runs, limits, budget) {
                placed.insert(id)
            } else {
                waiting.append(id)
                check(waiting.count)
            }
        }

        /// False if there is no word, or nothing left to look for one with: it is
        /// charged for the text it reads and copies. Not the walk's own, or `runs`
        /// would be copied whole for each note.
        private static func mark(_ id: String, onTheLastWordOf runs: inout [ImportedRun], _ limits: Limits, _ budget: ImportXML.Budget) -> Bool {
            var n = runs.count
            repeat {
                n -= 1
                guard n >= 0, budget.spend(1 + runs[n].text.utf8.count / 4) else { return false }
            } while runs[n].text.allSatisfy(\.isWhitespace)
            guard let last = runs[n].text.lastIndex(where: { !$0.isWhitespace }) else { return false }
            let text = runs[n].text, end = text.index(after: last)
            let start = text[..<end].lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
            var pieces = [text[..<start], text[start..<end], text[end...]].map { piece in
                var run = runs[n]
                run.text = String(piece)
                return run
            }
            pieces[1].comments.append(id)
            if pieces[1].comments.count > limits.commentsTogether { budget.spend(.max) }
            runs.replaceSubrange(n...n, with: pieces.filter { !$0.text.isEmpty })
            return true
        }

        // MARK: What is left out

        private func shown(_ node: Node) -> String { FinalDraftXML.shown(node, budget) }
        private func words(in node: Node) -> Int { WordText.words(shown(node)) }

        private mutating func lose(_ node: Node, as kind: ImportLoss.Kind) {
            let words = words(in: node)
            if words > 0 { document.losses.add(kind, words: words) }
        }

        /// Text where only elements belong.
        private mutating func loose(_ node: Node) {
            let words = WordText.words(node.text)
            if words > 0 { document.losses.add(.missing, words: words) }
        }

        /// A part of the file that is not the script.
        mutating func aside(_ node: Node) {
            switch node.name {
            case "Content", "TitlePage", "ScriptNotes", "UnanchoredScriptNotes": break
            case "HeaderAndFooter", "Watermark", "Watermarking": furniture(node)
            case "ListItems", "DisplayBoards", "Outlines", "Characters":
                for child in node.children where !budget.isSpent { lose(child, as: .planning) }
            case "AltCollection":
                for alternate in node.children where !budget.isSpent && !chosen.contains(shown(alternate)) { lose(alternate, as: .alternates) }
            case "LockedPages", "DeletedText": if !node.children.isEmpty { hasMarks = true }
            case "TagData":
                mark(words: node.child("TagDefinitions")?.children.compactMap { $0["Label"] } ?? [])
            case "Cast":
                mark(words: node.children.compactMap { $0["Actor"] }.filter { !$0.isEmpty && !voices.contains($0) })
            default: lose(node, as: .missing)
            }
        }

        private mutating func mark(words: [String]) {
            guard !words.isEmpty else { return }
            document.losses.add(.production, words: words.reduce(0) { $0 + WordText.words($1) })
        }

        /// What stands on every page. A page number is a mark and its full stop.
        private mutating func furniture(_ node: Node) {
            let words = shown(node).split(whereSeparator: \.isWhitespace).filter { $0.contains { $0.isLetter || $0.isNumber } }
            if !words.isEmpty { document.losses.add(.headersAndFooters, words: words.count) }
        }

        // MARK: The title page

        private var isTitlePage = false

        mutating func titlePage(_ node: Node) {
            isTitlePage = true
            var page = TitlePage()
            for part in node.children where !budget.isSpent {
                switch part.name {
                case "Content":
                    loose(part)
                    for child in part.children where !budget.isSpent {
                        guard child.name == "Paragraph" else { self.child(child, nil); continue }
                        loose(child)
                        begin()
                        let look = looks[Self.typeName(child["Type"])]
                        for inner in child.children where !budget.isSpent { self.child(inner, look) }
                        budget.spend(10 * page.add(runs, child))
                    }
                case "HeaderAndFooter": furniture(part)
                default: lose(part, as: .missing)
                }
            }
            begin()
            isTitlePage = false
            let (written, left) = page.written()
            // On a line of the form that nobody filled in.
            waiting += left
            check(waiting.count)
            if page.hadLooks { isPlainer = true }
            if !written.isEmpty { document.paragraphs.append(ImportedParagraph(runs: written)) }
        }

        // MARK: The whole

        mutating func finished() -> ImportedDocument {
            reach(at)
            // Nothing came after these: the last word there is.
            if !waiting.isEmpty, let last = document.paragraphs.lastIndex(where: { !$0.isBlank }) {
                for id in waiting where !budget.isSpent {
                    if Self.mark(id, onTheLastWordOf: &document.paragraphs[last].runs, limits, budget) { placed.insert(id) }
                }
            }
            // A note on no place in the script is on where it starts.
            let left = document.comments.filter { !placed.contains($0.id) }
            if !left.isEmpty, document.paragraphs.isEmpty {
                document.comments = document.comments.filter { placed.contains($0.id) }
                document.losses.add(.comments, count: left.count, words: left.reduce(0) { $0 + WordText.words($1.text) })
            } else if !left.isEmpty {
                document.paragraphs[0].runs.insert(ImportedRun(text: "", comments: left.map(\.id)), at: 0)
            }
            if hasMarks { document.losses.add(.production) }
            if isPlainer { document.losses.add(.formatting) }
            return document
        }
    }
}

// MARK: - The title page

/// Final Draft's title page is lines set on a page, and says of none what it is:
/// the title is above the "by", whoever wrote it is under that, and what is not
/// centred is at the foot. It starts as a form to fill in; what is left of the
/// form is not the writer's.
private struct TitlePage {
    private struct Line {
        let runs: [ImportedRun]
        let text: String
        /// Set at a side.
        let isAside: Bool
        /// Blank lines over it.
        let gap: Int
        /// The field another app says it is.
        let field: String?
    }

    private static let keys = ["Title", "Credit", "Author", "Source", "Draft date", "Contact", "Copyright", "Notes"]
    private static let form: Set<String> = [
        "script title", "name of first writer", "based on, if any", "based on,", "address", "phone number", "email address",
    ]

    /// Lines past this many are notes: no title page has them, and judging one is slow.
    private static let mostJudged = 200
    private static let formsBy: Set<String> = ["by", "written by"]

    private var lines: [Line] = []
    private var gap = 0
    /// Notes on lines of the form.
    private var left: [String] = []
    private(set) var hadLooks = false

    /// Answers how many lines that was.
    mutating func add(_ runs: [ImportedRun], _ node: ImportXML.Node) -> Int {
        var own: [[ImportedRun]] = [[]]
        let hasLooks = runs.contains { !$0.traits.isEmpty || $0.underlined }
        for var run in runs {
            (run.traits, run.underlined) = ([], false)
            for (n, text) in run.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                if n > 0 { own.append([]) }
                var piece = run
                piece.text = String(text)
                if !text.isEmpty { own[own.count - 1].append(piece) }
            }
        }
        let alignment = node["Alignment"]?.lowercased()
        let named = [node["Type"], node["ScriptCraftField"], node["StorytellerField"]].compactMap { $0?.lowercased() }
        for runs in own {
            let text = runs.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { gap += 1; continue }
            if Self.form.contains(text.lowercased()) {
                left += runs.flatMap(\.comments)
            } else {
                lines.append(Line(runs: runs, text: text, isAside: alignment != nil && alignment != "center", gap: gap,
                                  field: Self.keys.first { named.contains($0.lowercased()) }))
                if hasLooks { hadLooks = true }
            }
            gap = 0
        }
        return own.count
    }

    /// The page as Fountain's fields, one to a line, and one of several lines
    /// with each of them indented under it. And the notes that have no line.
    mutating func written() -> (runs: [ImportedRun], left: [String]) {
        var fields: [String: [Line]] = [:]
        // A page's first line is its title, whatever it says, unless only the
        // form's own is left.
        let credit = lines.indices.prefix(Self.mostJudged).first {
            lines[$0].field == nil && (Self.formsBy.contains(lines[$0].text.lowercased()) || ($0 > 0 && Self.isCredit(lines[$0].text)))
        }
        let namesNobody = credit.map { Self.endsInBy(lines[$0].text) } ?? false
        var isAtFoot = false, isPast = false
        for (n, line) in lines.enumerated() {
            let isUnder = credit.map { n > $0 } ?? (n > 0)
            let key: String
            if let field = line.field {
                key = field
            } else if n == credit {
                key = "Credit"
            } else if !isUnder {
                key = line.isAside ? "Notes" : "Title"
            } else if line.isAside, n < Self.mostJudged {
                isAtFoot = true
                key = isPast ? "Notes" : Self.footField(line.text)
            } else if isAtFoot || credit == nil || n >= Self.mostJudged {
                // Another page, or a line about the title.
                isPast = isAtFoot
                key = "Notes"
            } else if namesNobody, fields["Source"] == nil, !Self.isSource(line.text), fields["Author"] == nil || line.gap < 2 {
                key = "Author"
            } else {
                key = "Source"
            }
            fields[key, default: []].append(line)
        }
        // The form's own, with nobody after it.
        if fields["Author"] == nil, let line = fields["Credit"]?.first, Self.formsBy.contains(line.text.lowercased()) {
            left += line.runs.flatMap(\.comments)
            fields["Credit"] = nil
        }
        var out: [ImportedRun] = []
        for key in Self.keys {
            guard let lines = fields[key] else { continue }
            let start = (out.isEmpty ? "" : "\n") + key + ":"
            for (n, line) in lines.enumerated() {
                out.append(ImportedRun(text: (n == 0 ? start : "") + (lines.count == 1 ? " " : "\n    ")))
                out += line.runs
            }
        }
        return (out, left)
    }

    private static func endsInBy(_ text: String) -> Bool {
        let words = text.lowercased().trimmingCharacters(in: .init(charactersIn: ": ")).split(separator: " ")
        return words.last == "by" && words.count <= 6
    }

    private static func isCredit(_ text: String) -> Bool {
        endsInBy(text) || ["by ", "written by ", "screenplay by ", "teleplay by ", "story by "].contains(where: text.lowercased().hasPrefix)
    }

    private static func isSource(_ text: String) -> Bool {
        ["based on", "inspired by", "adapted from", "from the"].contains(where: text.lowercased().hasPrefix)
    }

    private static func footField(_ text: String) -> String {
        let text = text.lowercased()
        if ["copyright", "©", "(c)"].contains(where: text.hasPrefix) { return "Copyright" }
        if text.count > 200 { return "Notes" }
        if text.contains(/\b(draft|revised|revisions?)\b/) || text.wholeMatch(of: /\d{1,4}[-.\/]\d{1,2}[-.\/]\d{1,4}/) != nil
            || text.wholeMatch(of: /(\d{1,2}\s+)?(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2},?\s+)?\d{4}/) != nil {
            return "Draft date"
        }
        return "Contact"
    }
}
