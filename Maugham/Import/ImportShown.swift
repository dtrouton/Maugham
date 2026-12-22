import Foundation
import MaughamCore

/// What the import sheet's list and headline show, as finished words: worked
/// out from the plan once for each change, so that drawing a row reads nothing
/// but its own line.
struct ImportShown: Equatable {

    struct Row: Equatable, Identifiable {
        let id: ImportPlan.Row.ID
        var title = ""
        var isTaken = true
        /// Words, date, and what tells it from another of the same name.
        var detail = ""
        /// Where it goes and what it is, where that is not the usual.
        var marks: [String] = []
        /// A copy or a draft, of what.
        var relation: String?
        /// Words that are in no row that is imported.
        var isStranded = false
        /// Words it loses, or why it was not made.
        var alarms: [String] = []
        /// What else is left out or changed.
        var losses: [String] = []
        /// Looks.
        var quiet: [String] = []
        /// It belongs to the heading above it.
        var isInside = false
        /// All of it, as VoiceOver says it.
        var spoken = ""
    }

    enum Line: Equatable, Identifiable {
        case row(Row)
        /// Over the whole files that are copies or drafts of one another. A
        /// part of a cut file stays under that file's heading.
        case group([ImportPlan.Row.ID], String)
        /// Over the parts of one file, with what the file lost that is in none of
        /// them: words, and the rest.
        case file(Int, String, alarms: [String], losses: [String])

        var id: String {
            switch self {
            case .row(let row): return "row \(row.id)"
            case .group(let ids, _): return "group \(ids.first.map { "\($0)" } ?? "")"
            case .file(let n, _, _, _): return "file \(n)"
            }
        }
    }

    var lines: [Line] = []
    var rows: [ImportPlan.Row.ID: Row] = [:]
    /// What Import will do.
    var intent = ""
    var leftOut: String?
    /// Texts that could not be compared, and pieces nothing was compared with.
    var unchecked: String?
    /// The rows of a group, by any one of them; none for a row like no other.
    var groups: [ImportPlan.Row.ID: [ImportPlan.Row.ID]] = [:]

    /// What the comments and changes of each text cost, by its version.
    struct Problems: Sendable {
        private var known: [Int: [String]] = [:]

        subscript(_ row: ImportPlan.Row) -> [String] { known[row.textVersion] ?? [] }

        /// With those of the texts it has not read yet.
        func reading(_ plan: ImportPlan) async -> Problems {
            let new = plan.rows.filter { known[$0.textVersion] == nil && !($0.written.comments.isEmpty && $0.written.changes.isEmpty) }
            guard !new.isEmpty else { return self }
            let old = self
            let task = Task.detached(priority: .userInitiated) {
                var out = old
                for row in new where !Task.isCancelled {
                    out.known[row.textVersion] = ImportNotes(row.written, of: plan.files[row.file].document, in: row.paragraphs).problems
                }
                return out
            }
            return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        }
    }

    init() {}

    init(_ plan: ImportPlan, _ found: ImportDuplicates, _ problems: Problems, failures: [ImportPlan.Row.ID: String] = [:]) {
        let byID = Dictionary(uniqueKeysWithValues: plan.rows.map { ($0.id, $0) })
        let rowsOfFile = Dictionary(grouping: plan.rows, by: \.file)
        var members: [ImportPlan.Row.ID: [ImportPlan.Row.ID]] = [:]
        var copies: [ImportDuplicates.Other: [ImportPlan.Row.ID]] = [:]
        for row in plan.rows {
            if let group = found[row.id].group { members[group, default: []].append(row.id) }
            if case .copy(let other) = found[row.id].relation { copies[other, default: []].append(row.id) }
        }
        let wholes = members.mapValues { $0.filter { id in byID[id].map { rowsOfFile[$0.file]?.count == 1 } ?? false } }
        let details = Self.details(plan)

        func isTaken(_ id: ImportPlan.Row.ID) -> Bool { byID[id].map { $0.destination != .leaveOut } ?? false }
        /// Whether the text of a set of the same words goes anywhere.
        func isSafe(_ other: ImportDuplicates.Other) -> Bool {
            guard case .row(let kept) = other else { return true }
            return isTaken(kept) || (copies[other] ?? []).contains(where: isTaken)
        }
        func title(_ other: ImportDuplicates.Other) -> String? {
            guard let title = found.title(of: other, in: plan) else { return nil }
            guard case .row(let id) = other, let apart = details[id]?.apart else { return "“\(title)”" }
            return "“\(title)” (\(apart))"
        }

        /// The project a piece of it is in, by name.
        func book(_ other: ImportDuplicates.Other, _ row: ImportPlan.Row) -> String? {
            if case .piece = other { (row.project ?? plan.target)?.name } else { nil }
        }

        var omissions: [ImportWords.Omission] = []
        for row in plan.rows {
            var out = Row(id: row.id)
            out.title = row.title
            out.isTaken = row.destination != .leaveOut
            out.detail = details[row.id]?.whole ?? ""
            if row.destination == .research { out.marks.append("Research") }
            if row.form == .script, row.destination != .research { out.marks.append(ImportWords.capitalised(PieceNoun.script.singular)) }
            if let project = row.project { out.marks.append("To “\(project.name)”") }

            var omission = row.isEmpty ? ImportWords.Omission.empty : .chosen
            switch found[row.id].relation {
            case nil: break
            case .original:
                let own = copies[.row(row.id)] ?? []
                if !out.isTaken, !own.contains(where: isTaken) {
                    out.relation = ImportWords.strandedOriginal(copies: own.count)
                    out.isStranded = true
                } else if !own.isEmpty {
                    out.relation = ImportWords.kept(copies: own.count, areLeftOut: !own.contains(where: isTaken))
                }
            case .copy(let other):
                guard let name = title(other) else { break }
                if !isSafe(other) {
                    out.relation = ImportWords.strandedCopy(of: name)
                    out.isStranded = true
                    omission = .strandedCopy
                } else {
                    out.relation = ImportWords.same(as: name, in: book(other, row))
                    omission = .copy
                }
            case .sameWords(let other, let here, let there):
                out.relation = title(other).map { ImportWords.sameWords(as: ImportWords.named($0, in: book(other, row)), here: here, there: there) }
            case .draft(let other, let here, let there):
                out.relation = title(other).map { ImportWords.draft(of: ImportWords.named($0, in: book(other, row)), here: here, there: there) }
            }
            if !out.isTaken { omissions.append(omission) }

            if row.isEmpty { out.losses.append("There is no text in it.") }
            if let failure = failures[row.id] { out.alarms.append(failure) }
            for loss in plan.losses(of: row.id).all.sorted(by: { $0.weight < $1.weight }) {
                let line = loss.sentence(inScript: row.form == .script && row.destination != .research)
                switch loss.weight {
                case .words: out.alarms.append(line)
                case .shown: out.losses.append(line)
                case .quiet: out.quiet.append(line)
                }
            }
            out.losses += problems[row]
            if plan.titleIsTaken(row.id), let project = row.project ?? plan.target {
                out.losses.append("“\(project.name)” has one of this name already. "
                    + (project.type.holdsPieces ? "A number will be added." : "There will be two."))
            }
            if row.destination == .research, let why = (row.project ?? plan.target)?.whyNoPieces { out.losses.append(why) }
            rows[row.id] = out
        }

        // In the plan's order, with a heading over what belongs together.
        var last: ImportPlan.Row.ID?
        for row in plan.rows {
            guard var out = rows[row.id] else { continue }
            if let group = found[row.id].group, let all = members[group], all.count > 1 {
                groups[row.id] = all
                let whole = wholes[group] ?? []
                if whole.count > 1, whole.contains(row.id) {
                    out.isInside = true
                    // Over each run of them: one, once the plan has gathered them.
                    if last.map({ !whole.contains($0) }) ?? true {
                        let drafts = whole.contains { if case .draft = found[$0].relation { true } else { false } }
                        let isWords = whole.contains { if case .sameWords = found[$0].relation { true } else { false } }
                        lines.append(.group(whole, drafts ? "\(whole.count) drafts or copies of one text"
                            : isWords ? "\(whole.count) versions with the same words" : "\(whole.count) copies of one text"))
                    }
                }
            }
            if let parts = rowsOfFile[row.file], parts.count > 1 {
                out.isInside = true
                if last.flatMap({ byID[$0]?.file }) != row.file {
                    let shared = plan.sharedLosses(of: row.file).all.sorted { $0.weight < $1.weight }
                    lines.append(.file(row.file, "\(plan.files[row.file].source.name), in \(parts.count) parts",
                                       alarms: shared.filter { $0.weight == .words }.map { $0.sentence() },
                                       losses: shared.filter { $0.weight != .words }.map { $0.sentence() }))
                }
            }
            out.spoken = Self.spoken(out)
            rows[row.id] = out
            lines.append(.row(out))
            last = row.id
        }

        intent = ImportWords.intent(plan)
        leftOut = ImportWords.leftOut(omissions, unread: plan.unread.count)
        unchecked = Self.unchecked(plan, found)
    }

    private static func spoken(_ row: Row) -> String {
        ([row.title, row.isTaken ? "Will be imported" : "Left out", row.detail] + row.marks
            + [row.relation].compactMap { $0 } + row.alarms + row.losses)
            .map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
    }

    /// `apart` is what tells a row from the others of its name, where there are any.
    private static func details(_ plan: ImportPlan) -> [ImportPlan.Row.ID: (whole: String, apart: String?)] {
        var out: [ImportPlan.Row.ID: (String, String?)] = [:]
        for same in Dictionary(grouping: plan.rows, by: { $0.title.lowercased() }).values {
            func source(_ row: ImportPlan.Row) -> ImportFile { plan.files[row.file].source }
            /// The first of these that is different for each of them.
            let ways: [(ImportPlan.Row) -> String?] = [
                { source($0).modified.map(ImportWords.day) }, { ImportWords.words($0.words) },
                { ImportWords.size(source($0).data.count) }, { "begins “\(ImportNotes.opening($0.written.text, 40))”" },
            ]
            let way = same.count < 2 ? nil : ways.first { way in
                let said = same.map(way)
                return !said.contains(nil) && Set(said).count == same.count
            }
            for (n, row) in same.enumerated() {
                let apart = same.count < 2 ? nil : way?(row) ?? "number \(n + 1) of \(same.count)"
                var parts = [ImportWords.words(row.words)]
                if let day = source(row).modified.map(ImportWords.day) { parts.append(day) }
                if let apart, !parts.contains(apart) { parts.append(apart) }
                out[row.id] = (parts.joined(separator: " · "), apart)
            }
        }
        return out
    }

    private static func unchecked(_ plan: ImportPlan, _ found: ImportDuplicates) -> String? {
        var out: [String] = []
        let long = plan.rows.filter { !found[$0.id].isCompared }.count
        if long > 0 { out.append("\(ImportWords.counted(long, "text is", "texts are")) too long to be checked for copies.") }
        for (id, titles) in found.unreadPieces.sorted(by: { $0.key < $1.key }) {
            guard let project = ([plan.target] + plan.rows.map(\.project)).compactMap({ $0 }).first(where: { $0.id == id }) else { continue }
            out.append(titles.isEmpty ? "“\(project.name)” could not be read, so nothing was compared with it."
                : "Not compared with \(ImportWords.list(titles.prefix(3).map { "“\($0)”" } + (titles.count > 3 ? ["\(titles.count - 3) more"] : []))) in “\(project.name)”, which could not be read.")
        }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }
}
