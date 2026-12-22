import Foundation
import MaughamCore

/// Reads a Word file (`.docx`), from Word, Google Docs or anything else that
/// writes one. Pure: bytes in, a document out, or an `ImportRefusal`.
///
/// The text is the original's: what somebody deleted is in it, what somebody
/// inserted is not, and each is recorded as a change. What the document has no
/// place for is a loss, with its words counted.
enum WordReader {

    static func read(_ data: Data, limits: WordPackage.Limits = .init()) throws -> ImportedDocument {
        let package = try WordPackage(data, limits: limits)
        guard let root = try package.part(package.documentPath), root.name == "w:document",
              let body = root.child("w:body") else { throw ImportRefusal.notWord }
        let links = try package.links(of: package.documentPath)
        /// The part of one type, which the document names or which is where Word puts it.
        func part(_ type: String) throws -> (path: String, root: ImportXML.Node)? {
            let named = links.values.first { $0.type == type && !$0.isExternal }
            let path = named?.target ?? package.name("\(type).xml", from: package.documentPath)
            return try package.part(path).map { (path, $0) }
        }

        var walk = Walk(package: package, links: links,
                        styles: WordStyles(try part("styles")?.root, budget: package.budget),
                        numbering: WordNumbering(try part("numbering")?.root),
                        comments: WordComments(try part("comments")?.root, threads: try part("commentsExtended")?.root,
                                               budget: package.budget),
                        ended: endedRanges(in: body))
        walk.blocks(body.children)
        for (kind, mark) in [("footnote", "f"), ("endnote", "e")] {
            guard let notes = try part("\(kind)s") else { continue }
            walk.links = try package.links(of: notes.path)
            walk.notes(notes.root.children.filter { $0.name == "w:\(kind)" }, mark)
        }
        for link in links.values.sorted(by: { $0.target < $1.target }) where ["header", "footer"].contains(link.type) && !link.isExternal {
            let words = try package.part(link.target).map { WordText.words(in: $0) } ?? 0
            if words > 0 { walk.document.losses.add(.headersAndFooters, words: words) }
        }
        let document = walk.finished()
        // The walk stops where the budget does; what it has by then is not the file.
        guard !package.budget.isSpent else { throw ImportRefusal.tooLarge }
        return document
    }

    private static func endedRanges(in body: ImportXML.Node) -> Set<String> {
        var out: Set<String> = []
        WordText.visit(body) { node in
            if node.name == "w:commentRangeEnd", let id = node["w:id"] { out.insert(id) }
            return true
        }
        return out
    }
}

/// Text taken from a part of the file with nothing kept but its words.
enum WordText {
    /// The one branch of an alternate to read: they say the same thing twice.
    static func branch(_ alternate: ImportXML.Node) -> [ImportXML.Node] {
        (alternate.child("mc:Choice") ?? alternate.child("mc:Fallback"))?.children ?? []
    }

    static func shown(_ node: ImportXML.Node) -> String {
        var out = ""
        gather(node, &out)
        return out
    }

    static func words(in node: ImportXML.Node) -> Int { words(shown(node)) }

    static func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    private static func gather(_ node: ImportXML.Node, _ out: inout String) {
        switch node.name {
        case "w:t", "w:delText", "a:t", "m:t": out += node.text
        case "w:instrText", "w:delInstrText": break
        case "w:tab", "w:ptab", "w:br", "w:cr": out += " "
        case "w:noBreakHyphen": out += "-"
        case "m:f":
            for child in node.children {
                if child.name == "m:den" { out += "/" }
                gather(child, &out)
            }
        case "v:textpath": out += " \(node["string"] ?? "") "
        case "mc:AlternateContent": for child in branch(node) { gather(child, &out) }
        default:
            for child in node.children { gather(child, &out) }
            if ["w:p", "a:p", "a:t", "c:v", "w:tc"].contains(node.name) { out += "\n" }
        }
    }

    /// `node` and what is under it, in reading order, one branch of each
    /// alternate. `look` says whether to go inside.
    static func visit(_ node: ImportXML.Node, _ look: (ImportXML.Node) -> Bool) {
        var left = [node]
        while let next = left.popLast() {
            guard look(next) else { continue }
            left += (next.name == "mc:AlternateContent" ? branch(next) : next.children).reversed()
        }
    }
}

/// `comments.xml` and `commentsExtended.xml`: who said what, and in answer to whom.
struct WordComments {
    /// The comments that answer no other, with their answers, in the file's order.
    private(set) var threads: [ImportedComment] = []
    /// The thread each comment in the file is in; none for one that is resolved.
    private(set) var open: [String: String] = [:]

    init(_ root: ImportXML.Node?, threads extended: ImportXML.Node?, budget: ImportXML.Budget) {
        let nodes = root?.children.filter { $0.name == "w:comment" } ?? []
        // A comment is known to its thread by its last paragraph.
        var owner: [String: String] = [:]
        for node in nodes {
            if let id = node["w:id"], let last = node.children.last(where: { $0.name == "w:p" })?["w14:paraId"] { owner[last] = id }
        }
        var parent: [String: String] = [:]
        var resolved: Set<String> = []
        for entry in extended?.children ?? [] where entry.name == "w15:commentEx" {
            guard let id = entry["w15:paraId"].flatMap({ owner[$0] }) else { continue }
            parent[id] = entry["w15:paraIdParent"].flatMap { owner[$0] }
            if ["1", "true"].contains(entry["w15:done"]) { resolved.insert(id) }
        }
        let dates = ISO8601DateFormatter()
        var tops: [String: String] = [:]
        var places: [String: Int] = [:]
        var read: Set<String> = []
        for node in nodes {
            guard let id = node["w:id"], read.insert(id).inserted else { continue }
            let top = Self.top(of: id, parent, &tops, budget)
            let author = node["w:author"] ?? ""
            let date = Self.date(node["w:date"], dates)
            let text = node.children.map(WordText.shown).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            let place: Int
            if top != id, let known = places[top] {
                place = known
                threads[place].replies.append(.init(author: author, date: date, text: text))
            } else {
                place = threads.count
                places[id] = place
                // An id of our own, since every run under the comment holds it.
                threads.append(ImportedComment(id: String(place), author: author, date: date, text: text,
                                               isResolved: resolved.contains(id)))
            }
            if !threads[place].isResolved { open[id] = threads[place].id }
        }
    }

    /// The comment at the head of the answers `id` is in. Each link is followed
    /// once, however long the chain, and a ring ends where it closes.
    private static func top(
        of id: String, _ parent: [String: String], _ tops: inout [String: String], _ budget: ImportXML.Budget
    ) -> String {
        var path = [id]
        var seen: Set<String> = [id]
        var top = tops[id]
        while top == nil, budget.spend(1) {
            let here = path[path.count - 1]
            guard let next = parent[here], seen.insert(next).inserted else { top = here; break }
            top = tops[next]
            path.append(next)
        }
        for step in path { tops[step] = top }
        return top ?? id
    }

    static func date(_ written: String?, _ formatter: ISO8601DateFormatter) -> Date? {
        written.flatMap { formatter.date(from: $0) ?? formatter.date(from: $0 + "Z") }
    }

    static func words(_ comment: ImportedComment) -> Int {
        ([comment.text] + comment.replies.map(\.text)).reduce(0) { $0 + WordText.words($1) }
    }
}
