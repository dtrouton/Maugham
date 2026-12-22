import Foundation
import MaughamCore

/// The walk through a Word document's body that `WordReader` makes: every
/// element either adds to the document, or is read through to what is in it.
struct Walk {
    typealias Node = ImportXML.Node

    /// An insertion or deletion around what is being read.
    struct Tracked {
        let isInsertion: Bool
        let author: String
        let date: Date?
    }

    /// How the text being read is to be recorded.
    struct Pen {
        var tracked: Tracked?
        var link: String?
        var isInLink = false
        var traits: EmphasisTraits = []
        var underlined = false
        var isHidden = false
    }

    /// A paragraph as the file has it: blanks and breaks still in place.
    struct Draft {
        var paragraph: ImportedParagraph
        /// Pictures and rules, which follow its text.
        var after: [ImportedParagraph] = []
        /// Its own end, when that was inserted or deleted.
        var mark: ImportedRun.Revision?
        var breakBefore: ImportedPart.Mark?

        var isEmpty: Bool { paragraph.isBlank && after.isEmpty }
    }

    /// The fields the text being read is inside. Kept so that asking costs the
    /// same however many are open, since a broken file may end none of them.
    private struct Fields {
        private struct Field {
            var code = ""
            /// Past its code, in the text it shows.
            var isShowing = false
            var isLink = false
        }

        private var open: [Field] = []
        /// Begun in an earlier paragraph and showing still: only their ends matter.
        private var earlier = 0
        private var inCode = 0
        /// Where each link in `open` leads.
        private(set) var links: [String?] = []

        var isHidden: Bool { inCode > 0 }

        mutating func begin() {
            open.append(Field())
            inCode += 1
        }

        mutating func add(code: String) {
            if !open.isEmpty { open[open.count - 1].code += code }
        }

        /// The code, now that it is complete.
        mutating func separate() -> String? {
            guard let last = open.last, !last.isShowing else { return nil }
            open[open.count - 1].isShowing = true
            inCode -= 1
            return last.code
        }

        mutating func follow(_ link: String?) {
            open[open.count - 1].isLink = true
            links.append(link)
        }

        mutating func end() {
            guard let last = open.popLast() else { earlier = max(0, earlier - 1); return }
            if !last.isShowing { inCode -= 1 }
            if last.isLink { links.removeLast() }
        }

        /// A code, and a link, end with their paragraph whether they say so or not.
        mutating func endParagraph() {
            earlier += open.count - inCode
            (open, inCode, links) = ([], 0, [])
        }
    }

    let package: WordPackage
    var links: [String: WordPackage.Link]
    let styles: WordStyles
    var numbering: WordNumbering
    let comments: WordComments
    /// The comment ranges the file ends; one it never ends marks no words.
    let ended: Set<String>

    var document = ImportedDocument()
    private var drafts: [Draft] = []

    // The paragraph being read.
    private var runs: [ImportedRun] = []
    private var after: [ImportedParagraph] = []
    private var role = ImportedParagraph.Role.body
    private var style = WordStyles.Style()
    private var place: Place?
    /// Inside a cell or a note, where paragraphs only divide the text.
    private var isFlat = false
    private var breakBefore: ImportedPart.Mark?
    private var fields = Fields()
    private var isInOddLook = false

    private var ranges: [String] = []
    /// The threads of `ranges`, one array that every run under them shares.
    private var openThreads: [String] = []
    private var areOpenPlaced = false
    private var placed: Set<String> = []
    /// Comments on no words, waiting for the next one.
    private var waiting: [String] = []
    /// The change the last text read belongs to, which the next may continue.
    private var change: (id: String, author: String)?
    private var pictures: [String: String] = [:]
    private var noted: Set<String> = []
    /// The lettered lists told of already.
    private var lettered: [Int: Set<Int>] = [:]
    private let dates = ISO8601DateFormatter()
    private var lastDate: (written: String?, date: Date?) = (nil, nil)

    init(package: WordPackage, links: [String: WordPackage.Link], styles: WordStyles, numbering: WordNumbering,
         comments: WordComments, ended: Set<String>) {
        self.package = package
        self.links = links
        self.styles = styles
        self.numbering = numbering
        self.comments = comments
        self.ended = ended
    }

    // MARK: - Blocks

    mutating func blocks(_ nodes: [Node], _ tracked: Tracked? = nil) {
        for node in nodes where !package.budget.isSpent { block(node, tracked) }
    }

    private mutating func block(_ node: Node, _ tracked: Tracked?) {
        switch node.name {
        case "w:p": paragraph(node, tracked)
        case "w:tbl": table(node, tracked)
        case "w:ins", "w:moveTo", "w:del", "w:moveFrom": blocks(node.children, self.tracked(by: node, in: tracked))
        case "w:commentRangeStart", "w:commentRangeEnd": range(node)
        case "w:altChunk", "w:subDoc": document.losses.add(.embedded)
        case "mc:AlternateContent": blocks(WordText.branch(node), tracked)
        case "w:r", "w:t", "w:hyperlink", "w:fldSimple", "w:smartTag", "m:oMath", "m:oMathPara":
            paragraph(Node(name: "w:p", children: [node]), tracked)
        default:
            if !node.name.hasSuffix("Pr") { blocks(node.children, tracked) }
        }
    }

    private mutating func tracked(by node: Node, in outer: Tracked?) -> Tracked {
        let own = Tracked(isInsertion: node.name == "w:ins" || node.name == "w:moveTo",
                          author: node["w:author"] ?? "", date: date(node["w:date"]))
        guard let outer, outer.isInsertion != own.isInsertion else { return own }
        // Inserted, and then deleted by somebody else: never in the original.
        document.losses.add(.changes)
        return outer.isInsertion ? outer : own
    }

    /// Every mark of one change has the same date, which is slow to read.
    private mutating func date(_ written: String?) -> Date? {
        if written != lastDate.written { lastDate = (written, WordComments.date(written, dates)) }
        return lastDate.date
    }

    /// The properties before a tracked change to them.
    private static func original(_ properties: Node?, _ change: String, _ inside: String) -> Node? {
        guard let old = properties?.child(change) else { return properties }
        return old.child(inside) ?? Node(name: inside)
    }

    private func shape(_ properties: Node?) -> (role: ImportedParagraph.Role, style: WordStyles.Style) {
        let style = styles.paragraph(properties?.value("w:pStyle"))
        if let role = style.role, role != .body { return (role, style) }
        return (WordStyles.role(outline: properties) ?? .body, style)
    }

    private mutating func paragraph(_ node: Node, _ tracked: Tracked?) {
        begin(node)
        inline(node.children, Pen(tracked: tracked))
        end(node, tracked)
    }

    /// The list the paragraph being read is in.
    private struct Place { let list: Int; let index: Int; let level: WordNumbering.Level }

    private mutating func begin(_ node: Node) {
        let now = node.child("w:pPr")
        let properties = Self.original(now, "w:pPrChange", "w:pPr")
        (role, style) = shape(properties)
        if shape(now).role != role { document.losses.add(.changes) }

        let list = properties?.child("w:numPr")
        let styleID = properties?.value("w:pStyle")
        let listID = list?.value("w:numId").flatMap { Int($0) } ?? style.numbering.id
        let level = numbering.level(listID, list?.number("w:ilvl") ?? style.numbering.level, style: styleID)
        if role == .body, let level, !level.1.isEmpty, !level.1.hasWords {
            role = .listItem(level: min(level.index, 8), number: level.1.isBullet ? nil : 1)
        }
        place = listID.flatMap { list in level.map { Place(list: list, index: $0.index, level: $0.1) } }
        if properties?.child("w:pageBreakBefore")?.isOn ?? style.startsPage ?? false { pageBreak() }
    }

    private mutating func end(_ node: Node, _ tracked: Tracked?) {
        let now = node.child("w:pPr")
        if let place { count(place.list, place.index, place.level) }
        place = nil
        if runs.isEmpty, after.isEmpty, !isFlat, Self.isRule(now) { after.append(ImportedParagraph(role: .sceneBreak)) }

        var end = tracked
        for mark in now?.child("w:rPr")?.children ?? [] where ["w:ins", "w:del", "w:moveTo", "w:moveFrom"].contains(mark.name) {
            end = self.tracked(by: mark, in: end)
        }
        close(end)
        if now?.child("w:sectPr") != nil, !isFlat { breakBefore = .sectionBreak }
        fields.endParagraph()
    }

    /// An empty paragraph with a line above or below it.
    private static func isRule(_ properties: Node?) -> Bool {
        (properties?.child("w:pBdr")?.children ?? []).contains {
            ["w:top", "w:bottom", "w:between"].contains($0.name) && !["nil", "none", nil].contains($0["w:val"])
        }
    }

    /// Counts the paragraph in its list. An item with nothing in it is a blank;
    /// words the numbering makes ("Chapter 1") are there with nothing typed.
    private mutating func count(_ list: Int, _ index: Int, _ level: WordNumbering.Level) {
        let isBlank = ImportedParagraph(runs: runs).isBlank && after.isEmpty
        guard level.hasWords || !isBlank else { return }
        let number = numbering.next(list, index)
        if level.hasWords {
            var label = numbering.label(list, index)
            package.budget.spend(label.utf8.count / 16)
            if isBlank { label = label.trimmingCharacters(in: .whitespaces) }
            runs.insert(ImportedRun(text: label), at: 0)
        } else if case .listItem(let depth, .some) = role {
            role = .listItem(level: depth, number: number)
            // Its letters or numerals are written as numbers.
            if level.format != "decimal", lettered[list, default: []].insert(index).inserted { document.losses.add(.formatting) }
        } else if !level.isBullet, !level.isEmpty {
            document.losses.add(.formatting) // a numbered heading's number
        }
    }

    private mutating func close(_ end: Tracked?) {
        let mark = end.map { revision($0) }
        if mark == nil { change = nil }
        add(Draft(paragraph: ImportedParagraph(role: role, runs: runs), after: after, mark: mark))
        runs = []
        after = []
    }

    private mutating func add(_ draft: Draft) {
        var draft = draft
        if !draft.isEmpty {
            draft.breakBefore = breakBefore
            breakBefore = nil
        }
        package.budget.spend(3) // an empty paragraph is a short element and a long value
        drafts.append(draft)
    }

    /// The text before it in the paragraph is a paragraph of its own.
    private mutating func pageBreak() {
        guard !isFlat else { return }
        if !ImportedParagraph(runs: runs).isBlank || !after.isEmpty { close(nil) }
        runs = [] // blank, and not to be looked through again at the next one
        breakBefore = .pageBreak
    }

    // MARK: - Inline

    private mutating func inline(_ nodes: [Node], _ pen: Pen) {
        for node in nodes { inline(node, pen) }
    }

    private mutating func inline(_ node: Node, _ pen: Pen) {
        switch node.name {
        case "w:r": run(node, pen)
        case "w:t", "w:delText": content(node, pen) // out of place, but words
        case "w:ins", "w:moveTo", "w:del", "w:moveFrom", "w:hyperlink", "w:fldSimple":
            inline(node.children, self.pen(inside: node, pen))
        case "w:commentRangeStart", "w:commentRangeEnd": range(node)
        case "m:oMath":
            document.losses.add(.formatting)
            write(WordText.shown(node), pen)
        case "mc:AlternateContent": inline(WordText.branch(node), pen)
        case "w:p":
            write("\n", pen)
            inline(node.children, pen)
        case "w:subDoc": document.losses.add(.embedded)
        default:
            if !node.name.hasSuffix("Pr") { inline(node.children, pen) }
        }
    }

    private mutating func pen(inside node: Node, _ pen: Pen) -> Pen {
        var inner = pen
        switch node.name {
        case "w:hyperlink":
            let link = node["r:id"].flatMap { links[$0] }
            follow(link.flatMap { $0.isExternal ? $0.target : nil } ?? "", &inner)
        case "w:fldSimple": follow(Self.address(inCode: node["w:instr"] ?? ""), &inner)
        default: inner.tracked = tracked(by: node, in: pen.tracked)
        }
        return inner
    }

    /// `address` is nil for what is no link at all. One that leads nowhere
    /// outside the file, or to anything but a page or an address, is its words.
    private mutating func follow(_ address: String?, _ pen: inout Pen) {
        guard let address else { return }
        pen.isInLink = true
        pen.link = Self.safe(address)
        package.budget.spend(address.utf8.count / 16)
        if pen.link == nil { document.losses.add(.links) }
    }

    private static func safe(_ address: String) -> String? {
        let scheme = address.prefix { $0 != ":" }.lowercased()
        return ["http", "https", "mailto"].contains(scheme) ? address : nil
    }

    /// Where a `HYPERLINK` field goes, empty for a place in the file itself;
    /// nil for any other field.
    static func address(inCode code: String) -> String? {
        var words: [String] = []
        for (n, part) in code.split(separator: "\"", omittingEmptySubsequences: false).enumerated() {
            words += n % 2 == 1 ? [String(part)] : part.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        guard words.first?.uppercased() == "HYPERLINK" else { return nil }
        var n = 1
        while n < words.count {
            if ["\\l", "\\o", "\\t"].contains(words[n]) { n += 2 } else if words[n].hasPrefix("\\") { n += 1 } else { return words[n] }
        }
        return ""
    }

    // MARK: - Runs

    private mutating func run(_ node: Node, _ outer: Pen) {
        let pen = pen(for: node, outer)
        for child in node.children { content(child, pen) }
    }

    /// How a run's text is written. Apart from `run`, which nests: what nests
    /// holds little, so the deepest file allowed fits a small stack.
    private mutating func pen(for node: Node, _ outer: Pen) -> Pen {
        let now = node.child("w:rPr")
        let properties = Self.original(now, "w:rPrChange", "w:rPr")
        let dropsStyle = role.isTitleOrHeading || role == .quote
        let look = styles.look(properties, paragraph: style, droppingStyle: dropsStyle)
        if now?.child("w:rPrChange") != nil {
            let after = styles.look(now, paragraph: style, droppingStyle: dropsStyle)
            if after.traits != look.traits || after.underlined != look.underlined || after.isHidden != look.isHidden {
                document.losses.add(.changes)
            }
        }
        var pen = outer
        if let link = fields.links.last, !pen.isInLink {
            pen.isInLink = true
            pen.link = link
            package.budget.spend((link?.utf8.count ?? 0) / 16)
        }
        pen.traits = look.traits
        pen.underlined = look.underlined && !pen.isInLink
        pen.isHidden = pen.isHidden || look.isHidden
        let hasWords = node.children.contains { $0.name == "w:t" && $0.text.contains { !$0.isWhitespace } }
        if hasWords, !pen.isHidden {
            let isOdd = look.undoesStyle || Self.hasOddLook(properties, inLink: pen.isInLink)
            if isOdd, !isInOddLook { document.losses.add(.formatting) }
            isInOddLook = isOdd
        }
        return pen
    }

    /// A colour, a face, a size: what Maugham does not keep.
    private static func hasOddLook(_ properties: Node?, inLink: Bool) -> Bool {
        (properties?.children ?? []).contains { node in
            let value = node["w:val"]?.lowercased()
            switch node.name {
            case "w:color": return !inLink && !["auto", "000000", nil].contains(value)
            case "w:highlight": return value != "none"
            case "w:shd": return !["auto", nil].contains(node["w:fill"]?.lowercased())
            case "w:rFonts": return node["w:ascii"] != nil || node["w:asciiTheme"] != nil
            case "w:sz": return true
            case "w:vertAlign": return value != "baseline"
            case "w:caps", "w:smallCaps": return node.isOn
            default: return false
            }
        }
    }

    private mutating func content(_ node: Node, _ pen: Pen) {
        switch node.name {
        case "w:t", "w:delText": text(node, pen)
        case "w:tab", "w:ptab": write("\t", pen)
        case "w:br":
            if node["w:type"] == "page", pen.tracked == nil, !isFlat, !isListItem { pageBreak() } else { write("\n", pen) }
        case "w:cr": write("\n", pen)
        case "w:noBreakHyphen": write("-", pen)
        case "w:sym": symbol(node, pen)
        case "w:footnoteReference": note("f", node, pen)
        case "w:endnoteReference": note("e", node, pen)
        case "w:commentReference": reference(node)
        case "w:fldChar": field(node)
        case "w:instrText", "w:delInstrText": fields.add(code: node.text)
        case "w:drawing", "w:pict", "w:object": graphic(node, pen)
        case "w:rt": document.losses.add(.formatting, words: WordText.words(in: node))
        case "mc:AlternateContent": for child in WordText.branch(node) { content(child, pen) }
        case "w:r", "w:p", "w:ins", "w:del", "w:hyperlink", "m:oMath": inline(node, pen)
        default:
            if !node.name.hasSuffix("Pr") { for child in node.children { content(child, pen) } }
        }
    }

    private mutating func text(_ node: Node, _ pen: Pen) {
        let text = String(node.text.map { $0.isNewline ? " " : $0 })
        write(node.preservesSpace ? text : text.trimmingCharacters(in: CharacterSet(charactersIn: " \t")), pen)
    }

    private var isListItem: Bool { if case .listItem = role { return true } else { return false } }

    private mutating func field(_ node: Node) {
        switch node["w:fldCharType"] {
        case "begin": fields.begin()
        case "separate":
            guard let code = fields.separate(), let address = Self.address(inCode: code) else { return }
            let link = Self.safe(address)
            if link == nil { document.losses.add(.links) }
            fields.follow(link)
        case "end": fields.end()
        default: break
        }
    }

    private mutating func symbol(_ node: Node, _ pen: Pen) {
        guard let code = node["w:char"].flatMap({ UInt32($0, radix: 16) }) else { return }
        if let text = WordSymbols.text(code, font: node["w:font"] ?? "") {
            write(text, pen)
        } else {
            document.losses.add(.symbols)
        }
    }

    private mutating func note(_ mark: String, _ node: Node, _ pen: Pen) {
        guard let id = node["w:id"], !pen.isHidden, !fields.isHidden else { return }
        noted.insert(mark + id)
        let revision = pen.tracked.map { self.revision($0) }
        if revision == nil { change = nil }
        runs.append(ImportedRun(text: "", footnote: mark + id, comments: openThreads, revision: revision))
    }

    // MARK: - Writing

    private mutating func write(_ text: String, _ pen: Pen) {
        guard !text.isEmpty else { return }
        if pen.isHidden || fields.isHidden {
            let words = WordText.words(text)
            if words > 0 { document.losses.add(.hiddenText, words: words) }
            return
        }
        let revision = pen.tracked.map { self.revision($0) }
        if revision == nil { change = nil }
        var run = ImportedRun(text: text, traits: pen.traits, underlined: pen.underlined, link: pen.link,
                              comments: openThreads, revision: revision)
        if text.contains(where: { !$0.isWhitespace }) {
            if !areOpenPlaced { placed.formUnion(openThreads) }
            areOpenPlaced = true
            if !waiting.isEmpty {
                let start = text.firstIndex { !$0.isWhitespace } ?? text.startIndex
                let end = text[start...].firstIndex(where: \.isWhitespace) ?? text.endIndex
                var word = run
                word.text = String(text[..<end])
                word.comments += waiting.filter { !openThreads.contains($0) }
                checkTogether(word.comments.count)
                waiting = []
                Self.join(word, to: &runs)
                run.text = String(text[end...])
            }
        }
        Self.join(run, to: &runs)
    }

    /// Adds `run`, as part of the last one when they look the same.
    private static func join(_ run: ImportedRun, to runs: inout [ImportedRun]) {
        guard !run.text.isEmpty || run.footnote != nil else { return }
        if let last = runs.last, looksAlike(last, run) {
            runs[runs.count - 1].text += run.text
        } else {
            runs.append(run)
        }
    }

    private static func looksAlike(_ a: ImportedRun, _ b: ImportedRun) -> Bool {
        a.footnote == nil && b.footnote == nil && a.traits == b.traits && a.underlined == b.underlined
            && a.revision == b.revision && a.link == b.link && a.comments == b.comments
    }

    /// One change goes on for as long as one person's marks touch: a deletion
    /// and what was typed in its place are a replacement.
    private mutating func revision(_ tracked: Tracked) -> ImportedRun.Revision {
        let id: String
        if let change, change.author == tracked.author {
            id = change.id
        } else {
            id = "c\(document.changes.count + 1)"
            document.changes.append(ImportedChange(id: id, author: tracked.author, date: tracked.date))
            change = (id, tracked.author)
        }
        return tracked.isInsertion ? .inserted(change: id) : .deleted(change: id)
    }

    // MARK: - Comments

    /// More comments on one word than any book has make a little text cost much.
    private func checkTogether(_ count: Int) {
        if count > package.limits.commentsTogether { package.budget.spend(.max) }
    }

    private mutating func range(_ node: Node) {
        guard let id = node["w:id"], comments.open[id] != nil else { return }
        if node.name == "w:commentRangeEnd" {
            ranges.removeAll { $0 == id }
        } else if ended.contains(id), !ranges.contains(id) {
            ranges.append(id)
        } else {
            return
        }
        checkTogether(ranges.count)
        guard !package.budget.isSpent else { return }
        var seen: Set<String> = []
        openThreads = ranges.compactMap { comments.open[$0] }.filter { seen.insert($0).inserted }
        areOpenPlaced = false
    }

    /// A comment whose range held no words goes on the word before it, or the
    /// next one where the paragraph has none yet.
    private mutating func reference(_ node: Node) {
        guard let thread = node["w:id"].flatMap({ comments.open[$0] }), placed.insert(thread).inserted else { return }
        if !mark(thread, onTheLastWordOf: &runs) {
            waiting.append(thread)
            checkTogether(waiting.count)
        }
    }

    private func mark(_ comment: String, onTheLastWordOf runs: inout [ImportedRun]) -> Bool {
        guard let n = runs.lastIndex(where: { $0.isShown(accepting: []) && $0.text.contains { !$0.isWhitespace } }) else {
            package.budget.spend(runs.count)
            return false
        }
        package.budget.spend(runs.count - n)
        let text = runs[n].text
        guard let last = text.lastIndex(where: { !$0.isWhitespace }) else { return false }
        let end = text.index(after: last)
        let start = text[..<end].lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
        let pieces = [text[..<start], text[start..<end], text[end...]].map { piece in
            var run = runs[n]
            run.text = String(piece)
            return run
        }
        var word = pieces[1]
        word.comments.append(comment)
        checkTogether(word.comments.count)
        runs.replaceSubrange(n...n, with: [pieces[0], word, pieces[2]].filter { !$0.text.isEmpty })
        return true
    }

    // MARK: - Tables

    /// The rows of a table or the cells of a row, out of whatever holds them.
    private static func unwrapped(_ nodes: [Node]) -> [Node] {
        var out: [Node] = []
        func unwrap(_ nodes: [Node]) {
            for node in nodes {
                switch node.name {
                case "w:sdt": unwrap(node.child("w:sdtContent")?.children ?? [])
                case "w:customXml", "w:ins", "w:del", "w:moveTo", "w:moveFrom": unwrap(node.children)
                case "mc:AlternateContent": unwrap(WordText.branch(node))
                default: out.append(node)
                }
            }
        }
        unwrap(nodes)
        return out
    }

    private static func holdsATable(_ table: Node) -> Bool {
        var count = 0
        WordText.visit(table) { node in
            if node.name == "w:tbl" { count += 1 }
            return count < 2 && !["w:drawing", "w:pict", "w:object"].contains(node.name)
        }
        return count > 1
    }

    private mutating func table(_ node: Node, _ tracked: Tracked?) {
        change = nil
        var width = 0
        let rows = Self.unwrapped(node.children)
        let only = rows.filter { $0.name == "w:tr" }
        let isBox = only.count == 1 && Self.unwrapped(only[0].children).filter { $0.name == "w:tc" }.count == 1
        let isWrittenOut = isBox || Self.holdsATable(node)
        var cells: [[[ImportedRun]]] = []
        var others: [ImportedParagraph] = []
        var isMerged = false
        for row in rows {
            guard row.name == "w:tr" else { stray(row, tracked); continue }
            if row.child("w:trPr")?.child("w:ins") != nil {
                document.losses.add(.changes, words: WordText.words(in: row))
                continue
            }
            if row.child("w:trPr")?.child("w:del") != nil { document.losses.add(.changes) }
            var line = Array(repeating: [ImportedRun](), count: min(row.child("w:trPr")?.number("w:gridBefore") ?? 0, 62))
            for cell in Self.unwrapped(row.children) {
                guard cell.name == "w:tc" else { stray(cell, tracked); continue }
                if isWrittenOut {
                    let start = drafts.count
                    blocks(cell.children, tracked)
                    while drafts.count > start, let last = drafts.last, last.isEmpty { drafts.removeLast() }
                    continue
                }
                let held = flat(cell.children, tracked)
                line.append(held.runs)
                others += held.others
                let properties = cell.child("w:tcPr")
                // Word itself stops at 63 columns.
                let span = min(properties?.number("w:gridSpan") ?? 1, 63)
                if span > 1 { line += Array(repeating: [], count: span - 1) }
                let runsOn = properties?.child("w:vMerge").map { $0["w:val"] != "restart" } ?? false
                isMerged = isMerged || span > 1 || runsOn
            }
            cells.append(line)
            width = max(width, line.count)
        }
        // Every row is written as wide as the widest.
        package.budget.spend(width * cells.count)
        if isWrittenOut || isMerged { document.losses.add(.tables) }
        if !isWrittenOut, !cells.isEmpty { add(Draft(paragraph: ImportedParagraph(role: .table(rows: cells)), after: others)) }
        change = nil
    }

    /// What stands between rows or cells: a comment's ends, or words out of place.
    private mutating func stray(_ node: Node, _ tracked: Tracked?) {
        block(node, tracked)
    }

    /// The text of a cell or a note as one stretch, a break between its
    /// paragraphs, and the pictures in it.
    private mutating func flat(_ nodes: [Node], _ tracked: Tracked? = nil) -> (runs: [ImportedRun], others: [ImportedParagraph]) {
        let outside = (drafts, runs, after, role, style, place, isFlat, fields)
        (drafts, runs, after, isFlat, fields) = ([], [], [], true, Fields())
        blocks(nodes, tracked)
        let inside = drafts
        (drafts, runs, after, role, style, place, isFlat, fields) = outside

        var text: [ImportedRun] = []
        var end: ImportedRun.Revision?
        // A cell and a note hold no list.
        if inside.contains(where: { if case .listItem = $0.paragraph.role { return !$0.paragraph.isBlank } else { return false } }) {
            document.losses.add(.formatting)
        }
        for draft in inside where !draft.paragraph.isBlank {
            var pieces = [draft.paragraph.runs]
            if case .table(let rows) = draft.paragraph.role { pieces = rows.flatMap { $0 } }
            for piece in pieces where !piece.isEmpty {
                if !text.isEmpty { Self.join(ImportedRun(text: "\n", revision: end), to: &text) }
                for run in piece { Self.join(run, to: &text) }
                end = nil
            }
            end = draft.mark
        }
        return (text, inside.flatMap(\.after))
    }

    // MARK: - Notes

    mutating func notes(_ nodes: [Node], _ mark: String) {
        for node in nodes where [nil, "normal"].contains(node["w:type"]) {
            guard let id = node["w:id"], document.footnotes[mark + id] == nil else { continue }
            guard noted.contains(mark + id) else {
                let words = WordText.words(in: node)
                if words > 0 { document.losses.add(.footnotes, words: words) }
                continue
            }
            change = nil
            let note = flat(node.children)
            document.footnotes[mark + id] = note.runs
            document.losses.add(.images, count: note.others.count)
        }
    }

    // MARK: - Pictures, boxes and drawings

    private mutating func graphic(_ node: Node, _ pen: Pen) {
        var found: [String?] = []
        var parts: Set<String> = []
        var boxes = 0
        var isRule = false
        /// Whether there are words in it; each element is met once, however
        /// deep the boxes in boxes go.
        func look(in inner: Node) -> Bool {
            var hasWords = false
            switch inner.name {
            case "a:blip": found.append(inner["r:embed"])
            case "v:imagedata": found.append(inner["r:id"])
            case "w:t", "w:delText", "a:t", "m:t": hasWords = inner.text.contains { !$0.isWhitespace }
            default:
                if ["t", "true", "1"].contains(inner["o:hr"]) { isRule = true }
                for name in ["r:id", "r:dm"] { if let id = inner[name] { parts.insert(id) } }
            }
            for child in inner.name == "mc:AlternateContent" ? WordText.branch(inner) : inner.children where look(in: child) {
                hasWords = true
            }
            if hasWords, inner.name == "w:txbxContent" { boxes += 1 }
            return hasWords
        }
        _ = look(in: node)
        var words = WordText.words(in: node)
        if boxes > 0 {
            document.losses.add(.textBoxes, count: boxes, words: words)
            words = 0
        }
        let isLeftOut = pen.isHidden || pen.tracked?.isInsertion == true
        if isRule, !isFlat, !isLeftOut {
            after.append(ImportedParagraph(role: .sceneBreak))
        } else if found.isEmpty, boxes == 0 {
            for id in parts { words += self.words(inPart: id) }
            document.losses.add(.drawings, words: words)
        } else if words > 0 {
            document.losses.add(.drawings, words: words)
        }
        for id in found {
            guard let picture = picture(id) else {
                document.losses.add(node.name == "w:object" ? .drawings : .images)
                continue
            }
            if isLeftOut || pen.tracked != nil { document.losses.add(pen.isHidden ? .images : .changes) }
            if !isLeftOut {
                after.append(ImportedParagraph(role: .image(id: picture)))
                change = nil
            }
        }
    }

    /// A chart's or a diagram's words, which are in a part of its own.
    private mutating func words(inPart id: String) -> Int {
        guard let link = links[id], !link.isExternal, let part = try? package.part(link.target) else { return 0 }
        var words = 0
        WordText.visit(part) { node in
            if node.name == "a:t" || node.name == "c:v" { words += WordText.words(node.text) }
            return node.name != "c:numCache"
        }
        return words
    }

    /// The id of a picture that is in the file, in a format the Mac shows.
    private mutating func picture(_ id: String?) -> String? {
        guard let link = id.flatMap({ links[$0] }), !link.isExternal else { return nil }
        if let known = pictures[link.target] { return known }
        guard let data = package.data(link.target), let kind = Self.format(data) else { return nil }
        let picture = "image\(document.images.count + 1)"
        document.images.append(ImportedImage(id: picture, data: data, fileExtension: kind))
        pictures[link.target] = picture
        return picture
    }

    /// By what it is, never by what the file calls it.
    private static func format(_ data: Data) -> String? {
        let head = [UInt8](data.prefix(12))
        func has(_ bytes: [UInt8], at start: Int = 0) -> Bool { head.dropFirst(start).starts(with: bytes) }
        if has([0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if has([0xFF, 0xD8, 0xFF]) { return "jpg" }
        if has(Array("GIF8".utf8)) { return "gif" }
        if has([0x49, 0x49, 0x2A, 0]) || has([0x4D, 0x4D, 0, 0x2A]) { return "tiff" }
        if has(Array("RIFF".utf8)), has(Array("WEBP".utf8), at: 8) { return "webp" }
        if has(Array("ftyphei".utf8), at: 4) { return "heic" }
        if has(Array("BM".utf8)) { return "bmp" }
        return nil
    }

    // MARK: - The whole

    mutating func finished() -> ImportedDocument {
        // Nothing came after these: the last word there is.
        let last = waiting.isEmpty ? nil : drafts.lastIndex { draft in
            draft.paragraph.runs.contains { $0.isShown(accepting: []) && $0.text.contains { !$0.isWhitespace } }
        }
        if let last { waiting = waiting.filter { !mark($0, onTheLastWordOf: &drafts[last].paragraph.runs) } }
        placed.subtract(waiting)
        for comment in comments.threads {
            if comment.isResolved {
                document.losses.add(.resolvedComments, words: WordComments.words(comment))
            } else if !placed.contains(comment.id) {
                document.losses.add(.comments, words: WordComments.words(comment))
                continue
            }
            document.comments.append(comment)
        }
        settleMarks()
        document.paragraphs = ImportedDocument.settlingBlanks(partsMarked())
        let runs = document.paragraphs.flatMap(\.allRuns) + document.footnotes.values.flatMap { $0 }
        let used = Set(runs.compactMap { run -> String? in
            switch run.revision {
            case .inserted(let id), .deleted(let id): return id
            case nil: return nil
            }
        })
        document.changes.removeAll { !used.contains($0.id) }
        spendOnMarks()
        return document
    }

    /// `MarkdownWriter` goes through a paragraph, or the whole of a list, again
    /// for each comment and each change in it: here, one unit for 16 characters.
    /// Changes past what it places it only counts.
    private func spendOnMarks() {
        let written = MarkdownWriter.Options()
        var characters = 0
        var comments: Set<String> = [], changes: Set<String> = []
        func settle() {
            let isPlaced = characters * changes.count <= written.changeCharacters
            package.budget.spend(characters / 16 * (comments.count + (isPlaced ? changes.count : 0)))
            (characters, comments, changes) = (0, [], [])
        }
        func count(_ runs: [ImportedRun]) {
            for run in runs {
                switch run.revision {
                case .inserted(let id), .deleted(let id): changes.insert(id)
                case nil: break
                }
                if !run.comments.isEmpty { comments.formUnion(run.comments) }
            }
        }
        for paragraph in document.paragraphs {
            var isItem = false
            if case .listItem = paragraph.role { isItem = true }
            if !isItem { settle() }
            if case .table(let rows) = paragraph.role {
                characters += min(MarkdownWriter.size(ofTable: rows), written.tableCharacters)
            }
            characters += paragraph.runs.reduce(0) { $0 + $1.text.utf16.count + 1 }
            count(paragraph.allRuns)
            if !isItem { settle() }
        }
        settle()
        for note in document.footnotes.values {
            characters += note.reduce(0) { $0 + $1.text.utf16.count + 1 }
            count(note)
            settle()
        }
    }

    /// Makes one paragraph of those an inserted or deleted paragraph end lies
    /// between, with a blank line there that is inserted or deleted. Only where
    /// text that is not part of the change stands on both sides: a paragraph
    /// wholly inserted or deleted is a change by itself, in its own place.
    private mutating func settleMarks() {
        var out: [Draft] = []
        var i = 0
        while i < drafts.count {
            guard let mark = drafts[i].mark else { out.append(drafts[i]); i += 1; continue }
            let isInsertion = Self.isInsertion(mark)
            var end = i
            while end + 1 < drafts.count, let next = drafts[end].mark, Self.isInsertion(next) == isInsertion,
                  !drafts[end + 1].isTable { end += 1 }
            let kept = (i...end).filter { n in
                drafts[n].paragraph.runs.contains { run in
                    (run.footnote != nil || run.text.contains { !$0.isWhitespace })
                        && run.revision.map { Self.isInsertion($0) != isInsertion } ?? true
                }
            }
            guard let first = kept.first, let last = kept.last, first == i, last > first else {
                let isAlone = kept.count < 2
                let next = max(i + 1, isAlone ? end : kept[0])
                out += drafts[i..<next].filter { !isInsertion || !$0.isEmpty }
                i = next
                continue
            }
            let joined = drafts[first...last]
            let roles = joined.filter { !$0.isEmpty }.map(\.paragraph.role)
            let canJoin = isInsertion || (roles.allSatisfy { $0 == roles[0] } && [.body, .quote].contains(roles[0]))
            guard canJoin, joined.dropFirst().allSatisfy({ $0.breakBefore == nil }) else {
                document.losses.add(.changes)
                out += joined.dropLast().map { Draft(paragraph: $0.paragraph, after: $0.after, breakBefore: $0.breakBefore) }
                i = last
                continue
            }
            var whole = drafts[last]
            whole.paragraph.runs = joined.enumerated().flatMap { n, draft -> [ImportedRun] in
                let between = n < joined.count - 1 ? draft.mark.map { ImportedRun(text: "\n\n", revision: $0) } : nil
                return draft.paragraph.runs + (between.map { [$0] } ?? [])
            }
            whole.after = joined.flatMap(\.after)
            whole.breakBefore = drafts[first].breakBefore
            drafts[last] = whole
            i = last
        }
        drafts = out
    }

    private static func isInsertion(_ revision: ImportedRun.Revision) -> Bool {
        if case .inserted = revision { return true } else { return false }
    }

    /// The paragraphs in order, with where a part starts: at a Title after a
    /// page or section break. A file with none of those starts one at each
    /// heading of its shallowest level that comes more than once; a shallower
    /// one that comes once is the file's title. Any other page or section
    /// break is a possible scene break.
    private func partsMarked() -> [ImportedParagraph] {
        var paragraphs: [ImportedParagraph] = []
        var breaks: [Int: ImportedPart.Mark] = [:]
        for draft in drafts {
            if let mark = draft.breakBefore { breaks[paragraphs.count] = mark }
            if !draft.paragraph.isBlank || draft.after.isEmpty { paragraphs.append(draft.paragraph) }
            paragraphs += draft.after
        }
        func level(_ n: Int) -> Int? {
            guard case .heading(let level) = paragraphs[n].role, !paragraphs[n].plainText.isEmpty else { return nil }
            return level
        }
        var starts = breaks.filter { paragraphs[$0.key].role == .title && !paragraphs[$0.key].plainText.isEmpty }
        if starts.isEmpty {
            let levels = Dictionary(grouping: paragraphs.indices.compactMap(level)) { $0 }
            if let top = levels.filter({ $0.value.count > 1 }).keys.min() {
                for n in paragraphs.indices where level(n) == top { starts[n] = breaks[n] ?? .heading }
            }
        }
        var out: [ImportedParagraph] = []
        for (n, paragraph) in paragraphs.enumerated() {
            if breaks[n] != nil, starts[n] == nil, !paragraph.role.standsApart,
               let before = out.last(where: { !$0.isBlank }), !before.role.standsApart {
                out.append(ImportedParagraph(role: .possibleSceneBreak))
            }
            out.append(paragraph)
            out[out.count - 1].startsPart = starts[n]
        }
        return out
    }
}

extension Walk.Draft {
    fileprivate var isTable: Bool { if case .table = paragraph.role { return true } else { return false } }
}

/// What the characters of the fonts that hold pictures and Greek stand for.
enum WordSymbols {
    /// Nil where there is nothing to put in its place.
    static func text(_ code: UInt32, font: String) -> String? {
        // Word keeps these fonts' characters at F000 and up.
        let own = (0xF000...0xF0FF).contains(code) ? code - 0xF000 : code
        switch font.lowercased() {
        case "symbol":
            if let greek = greek[own] { return String(greek) }
            return (0x30...0x39).contains(own) ? UnicodeScalar(own).map { String($0) } : nil
        case "wingdings": return wingdings[own].map { String($0) }
        case "wingdings 2", "wingdings 3", "webdings", "zapfdingbats": return nil
        default:
            guard code == own, code >= 0x20, let scalar = UnicodeScalar(code) else { return nil }
            return String(scalar)
        }
    }

    private static let greek: [UInt32: Character] = {
        let small = Array("αβχδεφγηιϕκλμνοπθρστυϖωξψζ"), capital = Array("ΑΒΧΔΕΦΓΗΙϑΚΛΜΝΟΠΘΡΣΤΥςΩΞΨΖ")
        var out: [UInt32: Character] = [
            0xA3: "≤", 0xA5: "∞", 0xAC: "←", 0xAD: "↑", 0xAE: "→", 0xAF: "↓", 0xB0: "°", 0xB1: "±", 0xB3: "≥",
            0xB4: "×", 0xB7: "•", 0xB8: "÷", 0xB9: "≠", 0xBB: "≈", 0xBC: "…", 0xD6: "√", 0xE5: "∑",
        ]
        for n in 0..<26 {
            out[0x61 + UInt32(n)] = small[n]
            out[0x41 + UInt32(n)] = capital[n]
        }
        return out
    }()

    private static let wingdings: [UInt32: Character] = [
        0x4A: "☺", 0x4C: "☹", 0x6C: "●", 0x6E: "■", 0xA7: "▪", 0xA8: "□", 0xD8: "➢", 0xDF: "←", 0xE0: "→",
        0xE1: "↑", 0xE2: "↓", 0xFB: "✗", 0xFC: "✓", 0xFE: "☑",
    ]
}
