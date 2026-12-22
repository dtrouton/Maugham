import Foundation
import MaughamCore

/// The looks a set of run properties turns on or off; one not named is left as
/// it was.
struct WordLook: Equatable {
    private var switches: [String: Bool] = [:]
    var underline: Bool?

    private static let names: Set<String> = ["w:b", "w:bCs", "w:i", "w:iCs", "w:strike", "w:dstrike", "w:vanish"]

    init(_ properties: ImportXML.Node?) {
        for node in properties?.children ?? [] {
            if Self.names.contains(node.name) { switches[node.name] = node.isOn }
            if node.name == "w:u" { underline = node["w:val"] != "none" }
        }
    }

    subscript(_ name: String) -> Bool? { switches[name] }

    /// This over what it is based on.
    func over(_ base: WordLook) -> WordLook {
        var out = self
        out.switches.merge(base.switches) { own, _ in own }
        out.underline = underline ?? base.underline
        return out
    }
}

extension ImportXML.Node {
    /// A switch is on when it is there at all, unless its value says not.
    var isOn: Bool { !["0", "false", "off", "none"].contains(self["w:val"] ?? "1") }

    func value(_ child: String) -> String? { self.child(child)?["w:val"] }

    /// Numbers in a file are anybody's; nothing here needs a larger one.
    func number(_ child: String) -> Int? {
        value(child).flatMap { Int($0) }.map { min(max($0, 0), 1_000_000) }
    }
}

/// `styles.xml`: what each style's name and ancestry say about a paragraph.
struct WordStyles {
    struct Style {
        /// Nil: nothing in its ancestry says.
        var role: ImportedParagraph.Role?
        var look = WordLook(nil)
        var numbering: (id: Int?, level: Int?) = (nil, nil)
        var startsPage: Bool?

        init(role: ImportedParagraph.Role? = nil) { self.role = role }

        init(_ node: ImportXML.Node, id: String, over base: Style) {
            let paragraph = node.child("w:pPr"), list = paragraph?.child("w:numPr")
            look = WordLook(node.child("w:rPr")).over(base.look)
            role = WordStyles.role(named: node.value("w:name") ?? "") ?? WordStyles.role(named: id)
                ?? WordStyles.role(outline: paragraph) ?? base.role
            numbering = (list?.value("w:numId").flatMap { Int($0) } ?? base.numbering.id, list?.number("w:ilvl") ?? base.numbering.level)
            startsPage = paragraph?.child("w:pageBreakBefore")?.isOn ?? base.startsPage
        }
    }

    private var styles: [String: Style] = [:]
    private var defaultParagraph = Style()
    private var defaults = WordLook(nil)

    /// A style's name is kept in English by a localised Word and its id is
    /// not; another program may keep neither. The outline level is always there.
    init(_ root: ImportXML.Node?, budget: ImportXML.Budget) {
        let nodes = root?.children.filter { $0.name == "w:style" } ?? []
        let byID = Dictionary(nodes.compactMap { node in node["w:styleId"].map { ($0, node) } }) { first, _ in first }
        defaults = WordLook(root?.child("w:docDefaults")?.child("w:rPrDefault")?.child("w:rPr"))
        // Each style is read once and each ancestor followed once, however long
        // the chain. A ring is gone round twice, so each style in it has the rest.
        for id in byID.keys {
            var path: [String] = []
            var seen: Set<String> = []
            var next: String? = id
            while budget.spend(1), let here = next, styles[here] == nil, byID[here] != nil, seen.insert(here).inserted {
                path.append(here)
                next = byID[here]?.value("w:basedOn")
            }
            if let next, seen.contains(next) { path += path }
            var base = next.flatMap { styles[$0] } ?? Style()
            for here in path.reversed() {
                guard let node = byID[here] else { continue }
                base = Style(node, id: here, over: base)
                styles[here] = base
            }
        }
        for (id, node) in byID {
            if node["w:type"] == "paragraph", ["1", "true", "on"].contains(node["w:default"]) {
                defaultParagraph = styles[id] ?? Style()
            }
        }
    }

    func paragraph(_ id: String?) -> Style {
        guard let id else { return defaultParagraph }
        return styles[id] ?? Style(role: Self.role(named: id))
    }

    static func role(named name: String) -> ImportedParagraph.Role? {
        let plain = name.lowercased().filter { !$0.isWhitespace }
        switch plain {
        case "title": return .title
        case "quote", "intensequote", "blocktext", "quotations": return .quote
        default:
            guard plain.hasPrefix("heading"), let level = Int(plain.dropFirst(7)), (1...9).contains(level) else { return nil }
            return .heading(level: min(level, 6))
        }
    }

    /// Level 9 is Word's "body text".
    static func role(outline properties: ImportXML.Node?) -> ImportedParagraph.Role? {
        guard let level = properties?.number("w:outlineLvl") else { return nil }
        return level < 9 ? .heading(level: min(level + 1, 6)) : .body
    }

    struct Look {
        var traits: EmphasisTraits = []
        var underlined = false
        var isHidden = false
        /// Something the paragraph's style sets is turned off here.
        var undoesStyle = false
    }

    /// How a run looks. A paragraph's and a word's style cancel out where both
    /// turn the same thing on; the run's own properties settle it. With
    /// `droppingStyle` (a heading, a quote) what the paragraph's style gives is
    /// that paragraph's look and no emphasis.
    func look(_ properties: ImportXML.Node?, paragraph: Style, droppingStyle: Bool) -> Look {
        let own = WordLook(properties)
        let word = properties?.value("w:rStyle").flatMap { styles[$0]?.look } ?? WordLook(nil)
        let isComplex = properties?.child("w:rtl")?.isOn ?? properties?.child("w:cs")?.isOn ?? false
        var out = Look()
        func isOn(_ name: String) -> Bool {
            let fromStyle = defaults[name] == true || paragraph.look[name] == true
            let settled = own[name] ?? (defaults[name] == true || (paragraph.look[name] ?? false) != (word[name] ?? false))
            guard droppingStyle, fromStyle else { return settled }
            if !settled { out.undoesStyle = true }
            return false
        }
        if isOn(isComplex ? "w:bCs" : "w:b") { out.traits.insert(.bold) }
        if isOn(isComplex ? "w:iCs" : "w:i") { out.traits.insert(.italic) }
        if isOn("w:strike") || own["w:dstrike"] ?? word["w:dstrike"] ?? paragraph.look["w:dstrike"] ?? false {
            out.traits.insert(.strikethrough)
        }
        let styleUnderlines = paragraph.look.underline ?? defaults.underline ?? false
        out.underlined = own.underline ?? word.underline ?? (styleUnderlines && !droppingStyle)
        out.isHidden = own["w:vanish"] ?? ((paragraph.look["w:vanish"] ?? false) != (word["w:vanish"] ?? false))
        return out
    }
}

/// `numbering.xml`: what stands before each paragraph of a list.
struct WordNumbering {
    struct Level {
        var format = "decimal"
        var start = 1
        var text = ""
        var style: String?
        var isTight = false

        var isBullet: Bool { format == "bullet" }
        /// Words nobody typed: the "Chapter" of "Chapter %1".
        var hasWords: Bool { !isBullet && text.contains(where: \.isLetter) }
        /// Nothing at all is shown.
        var isEmpty: Bool { format == "none" && !hasWords }
    }

    private struct List { let abstract: Int; let starts: [Int: Int]; let levels: [Int: Level] }

    private var abstracts: [Int: [Int: Level]] = [:]
    private var lists: [Int: List] = [:]
    /// Lists of one abstract definition count on together.
    private var counters: [Int: [Int: Int]] = [:]
    /// By list, the levels started again already.
    private var restarted: [Int: Set<Int>] = [:]

    init(_ root: ImportXML.Node?) {
        func levels(_ node: ImportXML.Node) -> [Int: Level] {
            Dictionary(node.children.filter { $0.name == "w:lvl" }.compactMap { level in
                // Word has nine.
                guard let index = Int(level["w:ilvl"] ?? "0"), (0..<9).contains(index) else { return nil }
                return (index, Level(
                    format: level.value("w:numFmt") ?? "decimal", start: level.number("w:start") ?? 1,
                    text: level.value("w:lvlText") ?? "", style: level.value("w:pStyle"),
                    isTight: level.value("w:suff") == "nothing"))
            }) { first, _ in first }
        }
        var styled: [String: Int] = [:]
        var borrowed: [Int: String] = [:]
        for node in root?.children ?? [] where node.name == "w:abstractNum" {
            guard let id = node["w:abstractNumId"].flatMap({ Int($0) }) else { continue }
            abstracts[id] = levels(node)
            if let style = node.value("w:styleLink") { styled[style] = id }
            if let style = node.value("w:numStyleLink") { borrowed[id] = style }
        }
        for node in root?.children ?? [] where node.name == "w:num" {
            guard let id = node["w:numId"].flatMap({ Int($0) }), let named = node.value("w:abstractNumId").flatMap({ Int($0) }) else { continue }
            let abstract = borrowed[named].flatMap { styled[$0] } ?? named
            var starts: [Int: Int] = [:]
            var own: [Int: Level] = [:]
            for override in node.children where override.name == "w:lvlOverride" {
                let level = Int(override["w:ilvl"] ?? "") ?? 0
                starts[level] = override.number("w:startOverride")
                own.merge(levels(override)) { first, _ in first }
            }
            lists[id] = List(abstract: abstract, starts: starts, levels: own)
        }
    }

    /// Nil when the list is not in the file, or is Word's "no list".
    func level(_ list: Int?, _ level: Int?, style: String?) -> (index: Int, Level)? {
        guard let list, let found = lists[list], let abstract = abstracts[found.abstract] else { return nil }
        let index = level ?? abstract.first { style != nil && $0.value.style == style }?.key ?? 0
        guard let answer = found.levels[index] ?? abstract[index] else { return nil }
        return (index, answer)
    }

    /// Counts one more paragraph and gives its number.
    mutating func next(_ list: Int, _ index: Int) -> Int {
        guard let found = lists[list] else { return 1 }
        let level = found.levels[index] ?? abstracts[found.abstract]?[index] ?? Level()
        var counter = counters[found.abstract] ?? [:]
        if let start = found.starts[index], restarted[list, default: []].insert(index).inserted {
            counter[index] = start
        } else {
            counter[index] = counter[index].map { $0 &+ 1 } ?? level.start
        }
        counters[found.abstract] = counter.filter { $0.key <= index }
        return counter[index] ?? 1
    }

    /// What is shown before the paragraph just counted.
    func label(_ list: Int, _ index: Int) -> String {
        guard let found = lists[list] else { return "" }
        func level(_ n: Int) -> Level { found.levels[n] ?? abstracts[found.abstract]?[n] ?? Level() }
        var out = level(index).text
        for n in 0..<9 where out.contains("%\(n + 1)") {
            let number = counters[found.abstract]?[n] ?? level(n).start
            out = out.replacingOccurrences(of: "%\(n + 1)", with: Self.written(number, level(n).format))
        }
        return out + (level(index).isTight ? "" : " ")
    }

    private static func written(_ number: Int, _ format: String) -> String {
        switch format {
        case "upperRoman", "lowerRoman":
            guard (1..<4000).contains(number) else { return String(number) }
            var left = number, out = ""
            for (value, mark) in [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"),
                                  (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
                while left >= value { out += mark; left -= value }
            }
            return format == "upperRoman" ? out : out.lowercased()
        case "upperLetter", "lowerLetter":
            guard (1...780).contains(number), let a = UnicodeScalar(format == "upperLetter" ? "A" : "a") else { return String(number) }
            let letter = UnicodeScalar(UInt8(a.value) + UInt8((number - 1) % 26))
            return String(repeating: Character(letter), count: (number - 1) / 26 + 1)
        case "cardinalText", "ordinal", "ordinalText":
            let speller = NumberFormatter()
            speller.locale = Locale(identifier: "en")
            speller.numberStyle = format == "cardinalText" ? .spellOut : .ordinal
            let words = speller.string(from: number as NSNumber) ?? String(number)
            return words.prefix(1).uppercased() + words.dropFirst()
        case "decimalZero": return number < 10 ? "0\(number)" : String(number)
        case "none": return ""
        default: return String(number)
        }
    }
}
