import Foundation
import MaughamCore

/// Every sentence of the import sheet that is put together from a plan. Pure.
/// What a file loses is said by `ImportLoss`, and why it can't be read by
/// `ImportRefusal` and `ImportPassedOver`.
enum ImportWords {

    static func list(_ parts: [String]) -> String {
        guard let last = parts.last else { return "" }
        return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
    }

    static func counted(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count.formatted()) \(count == 1 ? one : many)"
    }

    static func words(_ count: Int) -> String { counted(count, "word", "words") }

    static func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }

    static func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

    // MARK: - What will be made

    private static func book(_ kind: NewProjectChoice) -> PieceNoun.Book {
        switch kind {
        case .kind(let type): return .init(type: type)
        case .report: return .init(type: .novel, profile: .report)
        }
    }

    /// Whether one piece in a new project of this kind is worth counting.
    private static func countsPieces(_ kind: NewProjectChoice) -> Bool {
        switch kind {
        case .report, .kind(.novel), .kind(.collection), .kind(.unknown): return true
        case .kind(.shortStory), .kind(.screenplay): return false
        }
    }

    /// "8 pieces, 1 script and 2 research notes".
    static func pieces(_ rows: [ImportPlan.Row], in book: PieceNoun.Book) -> [String] {
        let noun = PieceNoun.of(nil, in: book)
        let isScripts = noun == .script
        let pieces = rows.filter { $0.destination == .manuscript }
        let scripts = isScripts ? 0 : pieces.filter { $0.form == .script }.count
        let notes = rows.filter { $0.destination == .research }.count
        return [
            pieces.count > scripts ? noun.counted(pieces.count - scripts) : nil,
            scripts > 0 ? PieceNoun.script.counted(scripts) : nil,
            notes > 0 ? counted(notes, "research note", "research notes") : nil,
        ].compactMap { $0 }
    }

    /// What Import will do, in one or more sentences.
    static func intent(_ plan: ImportPlan) -> String {
        let going = plan.rows.filter { $0.destination != .leaveOut }
        guard !going.isEmpty else { return ImportPlan.Blocker.nothing.message }
        var out: [String] = []
        let main = going.filter { $0.project == nil }
        if !main.isEmpty {
            if let target = plan.target {
                out.append("Adds \(list(pieces(main, in: .init(type: target.type)))) to “\(target.name)”.")
            } else {
                var line = "Makes a new \(plan.kind.name)" + (plan.name.isEmpty ? "" : ", “\(plan.name)”")
                // A project that is one text needs no count of it.
                let parts = pieces(main, in: book(plan.kind))
                let isOne = main.count == 1 && main[0].destination == .manuscript && !countsPieces(plan.kind)
                if !isOne { line += (plan.name.isEmpty ? " with " : ", with ") + list(parts) }
                out.append(line + ".")
            }
        }
        var others: [ImportProject] = []
        for case let project? in going.map(\.project) where !others.contains(where: { $0.id == project.id }) { others.append(project) }
        for project in others {
            let own = going.filter { $0.project?.id == project.id }
            out.append("\(main.isEmpty && project.id == others[0].id ? "Adds" : "Also adds") \(list(pieces(own, in: .init(type: project.type)))) to “\(project.name)”.")
        }
        return out.joined(separator: " ")
    }

    /// What was made, once it is there. `rows` are the ones that were.
    static func made(_ rows: [ImportPlan.Row], in plan: ImportPlan, isNew: Bool) -> String {
        var out: [String] = []
        let main = rows.filter { $0.project == nil }
        if isNew, plan.target == nil, !main.isEmpty {
            out.append("“\(plan.name)” is ready, with \(list(pieces(main, in: book(plan.kind)))).")
        } else if let target = plan.target, !main.isEmpty {
            out.append("Added \(list(pieces(main, in: .init(type: target.type)))) to “\(target.name)”.")
        }
        var others: [ImportProject] = []
        for case let project? in rows.map(\.project) where !others.contains(where: { $0.id == project.id }) { others.append(project) }
        for project in others {
            let own = rows.filter { $0.project?.id == project.id }
            out.append("Added \(list(pieces(own, in: .init(type: project.type)))) to “\(project.name)”.")
        }
        return out.joined(separator: " ")
    }

    /// Why a row is left out.
    enum Omission: Equatable { case copy, strandedCopy, empty, chosen }

    /// What is left out and why, and what can't be read; nil for nothing.
    static func leftOut(_ omissions: [Omission], unread: Int) -> String? {
        var parts: [String] = []
        let copies = omissions.filter { $0 == .copy }.count
        let stranded = omissions.filter { $0 == .strandedCopy }.count
        let empty = omissions.filter { $0 == .empty }.count
        let chosen = omissions.filter { $0 == .chosen }.count
        if copies > 0 { parts.append(counted(copies, "copy", "copies")) }
        if empty > 0 { parts.append(counted(empty, "with no text", "with no text")) }
        if chosen > 0 { parts.append("\(chosen.formatted()) you unticked") }
        if stranded > 0 { parts.append(counted(stranded, "copy of a text you unticked", "copies of texts you unticked")) }
        var out = parts.isEmpty ? [] : ["Left out: \(list(parts))."]
        if unread > 0 { out.append("\(counted(unread, "file", "files")) can’t be read.") }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }

    // MARK: - Copies and drafts

    static func same(as title: String, in project: String?) -> String {
        project.map { "Already in “\($0)”, as \(title)." } ?? "Same as \(title)."
    }

    static func strandedCopy(of title: String) -> String { "Same as \(title), which is left out too. This text will not be imported." }

    static func kept(copies: Int, areLeftOut: Bool) -> String {
        areLeftOut ? "\(counted(copies, "copy", "copies")) of this left out." : "The same text is here \(copies == 1 ? "twice" : "\(copies + 1) times")."
    }

    static func strandedOriginal(copies: Int) -> String {
        copies == 1 ? "Its copy is left out too. This text will not be imported." : "Its copies are left out too. This text will not be imported."
    }

    /// "“The Bell”, already in “Book”", for a piece the project has.
    static func named(_ title: String, in project: String?) -> String { project.map { "\(title), already in “\($0)”" } ?? title }

    static func sameWords(as title: String, here: Set<ImportText.Kind>, there: Set<ImportText.Kind>) -> String {
        func names(_ kinds: Set<ImportText.Kind>) -> String {
            list(ImportText.Kind.allCases.filter(kinds.contains).map(name))
        }
        let both = here.intersection(there), own = here.subtracting(there), others = there.subtracting(here)
        var parts: [String] = []
        if !both.isEmpty { parts.append("their \(names(both)) differ") }
        if !own.isEmpty { parts.append("only this one has \(names(own))") }
        if !others.isEmpty { parts.append("only the other has \(names(others))") }
        return "The same words as \(title)" + (parts.isEmpty ? "." : ", but \(list(parts)).")
    }

    private static func name(_ kind: ImportText.Kind) -> String {
        switch kind {
        case .title: return "titles"
        case .emphasis: return "bold or italics"
        case .layout: return "headings, lists or breaks"
        case .links: return "links"
        case .footnotes: return "footnotes"
        case .pictures: return "pictures"
        case .comments: return "comments"
        case .changes: return "tracked changes"
        case .leftBehind: return "parts that can’t be imported"
        case .gaps: return "wide gaps that may be scene breaks"
        }
    }

    /// `here` is the share of this one found in the other, `there` the other way.
    static func draft(of title: String, here: Double, there: Double) -> String {
        let lead = "Another draft of \(title). "
        if share(here) == share(there) {
            return lead + (share(here) == "all" ? "They share every passage, but the order, the repeats or the punctuation differ."
                : "\(capitalised(share(here))) of each is in the other.")
        }
        return lead + "\(capitalised(share(here))) of this is in that one, and \(share(there)) of that one is in this."
    }

    static func share(_ part: Double) -> String {
        switch part {
        case 0.9995...: return "all"
        case 0.9...: return "nearly all"
        case 0.6...: return "most"
        case 0.4...: return "about half"
        case 0.15...: return "some"
        default: return "a little"
        }
    }

    static func capitalised(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    // MARK: - While it runs

    /// `notes` are the comments and changes that go with the text.
    static func writing(_ title: String, notes: Int) -> String {
        "Adding “\(title)”" + (notes < 20 ? "." : ", with \(notes.formatted()) comments and changes. This one takes a while.")
    }
}
