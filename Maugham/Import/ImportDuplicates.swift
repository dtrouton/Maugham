import Foundation
import MaughamCore

/// Which rows of a plan are copies or drafts of one another, or of pieces their
/// project has already.
///
/// **A copy**, which starts as Leave out, has the same words as another, line
/// for line once spacing and quote style are evened, and nothing the other does
/// not hold: marks, notes, comments, changes, pictures, a title taken from its
/// text and, between two rows, wide gaps and what its file has that no text does. So leaving
/// it out loses nothing. The one that holds more is kept, whichever is newer; of
/// two that hold the same, a piece already there, else the newest by its file's
/// date, a dated file before one with none, else the first in the list. Where
/// each holds something the other does not, neither is a copy. Against a piece,
/// what only a file can hold does not count, as the piece would not have it; its
/// comments and changes are the notes it was ever given, open or dealt with.
///
/// **A draft** has different words: a third or more of the runs of four words of
/// either text are found in the other. Both shares are answered, so an excerpt
/// is nearly all in the whole and the whole is not in the excerpt. A draft stays
/// ticked.
///
/// Rows bound for different projects are never compared.
struct ImportDuplicates: Sendable, Equatable {

    enum Other: Sendable, Hashable {
        case row(ImportPlan.Row.ID)
        case piece(project: String, id: String)
    }

    enum Relation: Sendable, Equatable {
        /// Kept; other rows are copies of it.
        case original
        /// "Same as …". Starts as Leave out.
        case copy(of: Other)
        /// The same words, and each holds something the other does not.
        case sameWords(as: Other, onlyHere: Set<ImportText.Kind>, onlyThere: Set<ImportText.Kind>)
        /// "Another draft of …". `here` is the share of this row found in the
        /// other, `there` the share of the other found in this one, 0 to 1.
        case draft(of: Other, here: Double, there: Double)
    }

    struct Answer: Sendable, Equatable {
        /// Shared by everything that is a copy or a draft of one another: the
        /// first of its rows in the list. Nil for a row like nothing else.
        var group: ImportPlan.Row.ID?
        var relation: Relation?
        /// False where the text was too large to compare at all, or past what
        /// drafts are looked for in: it may still be like something.
        var isCompared = true
        /// False where some piece of its project was not read.
        var isComparedWithAllPieces = true
    }

    fileprivate(set) var answers: [ImportPlan.Row.ID: Answer] = [:]
    /// What `ImportPlan.leaveOutByDefault` takes.
    fileprivate(set) var leftOut: Set<ImportPlan.Row.ID> = []
    /// Titles of pieces nothing was compared with, by project id. A project
    /// whose pieces were not given at all is here with none.
    fileprivate(set) var unreadPieces: [String: [String]] = [:]
    fileprivate(set) var pieceTitles: [Other: String] = [:]
    /// By `textVersion`, so a text written since has none: the set of the same
    /// words a row is in, as the one that stood for them.
    fileprivate var setOf: [Int: Int] = [:]
    /// The sets that are drafts of one another, both ways round.
    fileprivate var draftsOf: [Int: Set<Int>] = [:]

    subscript(_ id: ImportPlan.Row.ID) -> Answer { answers[id] ?? Answer() }

    /// As it is now, so a renamed row is called by its new name.
    func title(of other: Other, in plan: ImportPlan) -> String? {
        if case .row(let id) = other { return plan.row(id)?.title }
        return pieceTitles[other]
    }

    /// Whether two rows are copies, the same words or drafts, themselves and not
    /// by way of a third: a group is a chain, and its ends may share nothing.
    private func areLike(_ a: ImportPlan.Row, _ b: ImportPlan.Row) -> Bool {
        guard let mine = setOf[a.textVersion], let other = setOf[b.textVersion] else { return false }
        return mine == other || draftsOf[mine]?.contains(other) == true
    }

    /// Keep Newest: which of some rows of a group to keep, and which of the
    /// others are like it and so to set to Leave out. A copy is not the one kept
    /// unless they are all copies, as another holds all it does. Where the
    /// newest is in the book already, none is kept.
    func keepNewest(of ids: [ImportPlan.Row.ID], in plan: ImportPlan) -> (keep: ImportPlan.Row.ID?, leaveOut: [ImportPlan.Row.ID])? {
        func isInTheBook(_ n: Int) -> Bool {
            if case .copy(.piece) = self[plan.rows[n].id].relation { true } else { false }
        }
        let members = plan.rows.indices.filter { ids.contains(plan.rows[$0].id) }
        let whole = members.filter { !leftOut.contains(plan.rows[$0].id) || isInTheBook($0) }
        guard let newest = (whole.isEmpty ? members : whole).min(by: { ImportComparer.ranks($0, before: $1, in: plan) }) else { return nil }
        let keep = plan.rows[newest]
        if isInTheBook(newest) { return (nil, members.map { plan.rows[$0] }.filter { areLike($0, keep) }.map(\.id)) }
        return (keep.id, members.map { plan.rows[$0] }.filter { $0.id != keep.id && areLike($0, keep) }.map(\.id))
    }
}

/// Does the comparing, and keeps what it read: a row is read again only when
/// its text was written again (`textVersion`). One for one sheet, off the main
/// actor.
struct ImportComparer: Sendable {

    /// The share of either text's runs found in the other that makes a draft.
    /// A story revised in one word in every seven keeps about half its runs of
    /// four, one in every four about a third; two different stories share a few
    /// in a thousand, and a title page or a stock phrase some tens of words.
    static let draftShare = 1.0 / 3
    static let wordsInARun = 4
    /// Below this many runs a text is too short to call a draft of anything.
    static let fewestRuns = 30
    /// A run found in more texts than this is a stock phrase, and counts
    /// neither way. It also bounds what comparing costs.
    static let mostTextsForARun = 64
    /// Kept copies of one set of words a row is tried against.
    private static let mostTried = 32

    /// What may be read, so that no drop can exhaust the machine.
    struct Limits: Sendable {
        /// UTF-16 of one text; past it the text is not compared at all.
        var text = 2_000_000
        var allTexts = 40_000_000
        /// Words looked in for drafts, over all the texts.
        var allWords = 4_000_000
    }

    var limits = Limits()
    /// How many texts have been gone over, ever.
    private(set) var textsRead = 0

    private struct Read: Sendable {
        let text: ImportText
        /// Its different runs of words, hashed; nil until asked for.
        var runs: [UInt64]?
        let words: Int
    }
    private var rows: [Int: Read] = [:]
    private var pieces: [ImportDuplicates.Other: (piece: ImportPieces.Piece, read: Read)] = [:]

    /// One thing that can be like another.
    private struct Unit {
        let other: ImportDuplicates.Other
        /// Into `plan.rows`; nil for a piece.
        let row: Int?
        let scope: String?
        var read: Read
    }

    /// `pieces` is by `ImportProject.id`, for every project rows go into. Nil
    /// when the task was cancelled.
    mutating func compare(_ plan: ImportPlan, pieces given: [String: ImportPieces]) -> ImportDuplicates? {
        var out = ImportDuplicates()
        var units: [Unit] = []
        var seenRows: [Int: Read] = [:]
        var seenPieces: [ImportDuplicates.Other: (piece: ImportPieces.Piece, read: Read)] = [:]
        var charactersLeft = limits.allTexts

        func affordable(_ text: String) -> Bool {
            let length = text.utf16.count
            guard length <= limits.text, length <= charactersLeft else { return false }
            charactersLeft -= length
            return true
        }

        let scopes = Set(plan.rows.compactMap { ($0.project ?? plan.target)?.id })
        for scope in scopes.sorted() {
            guard let own = given[scope] else { out.unreadPieces[scope] = []; continue }
            var unread = own.unread
            for piece in own.pieces {
                if Task.isCancelled { return nil }
                let other = ImportDuplicates.Other.piece(project: scope, id: piece.id)
                guard affordable(piece.text) else { unread.append(piece.title); continue }
                let read: Read
                if let known = pieces[other], known.piece == piece {
                    read = known.read
                } else {
                    textsRead += 1
                    let text = ImportText(piece: piece)
                    read = Read(text: text, words: Self.words(text.words))
                }
                seenPieces[other] = (piece, read)
                out.pieceTitles[other] = piece.title
                units.append(Unit(other: other, row: nil, scope: scope, read: read))
            }
            if !unread.isEmpty { out.unreadPieces[scope] = unread }
        }

        for (n, row) in plan.rows.enumerated() {
            if Task.isCancelled { return nil }
            let scope = (row.project ?? plan.target)?.id
            var answer = ImportDuplicates.Answer()
            answer.isComparedWithAllPieces = scope.map { out.unreadPieces[$0] == nil } ?? true
            if affordable(row.written.text) {
                let read: Read
                if let known = rows[row.textVersion] {
                    read = known
                } else {
                    textsRead += 1
                    let text = ImportText(row, in: plan)
                    read = Read(text: text, words: Self.words(text.words))
                }
                seenRows[row.textVersion] = read
                units.append(Unit(other: .row(row.id), row: n, scope: scope, read: read))
            } else {
                answer.isCompared = false
            }
            out.answers[row.id] = answer
        }

        var joined = Array(units.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while joined[i] != i { joined[i] = joined[joined[i]]; i = joined[i] }
            return i
        }
        func join(_ a: Int, _ b: Int) { joined[root(a)] = root(b) }

        // The same words.
        struct Words: Hashable { let scope: String?; let words: String }
        var same: [Words: [Int]] = [:]
        var order: [Words] = []
        for (i, unit) in units.enumerated() where !unit.read.text.words.isEmpty {
            let key = Words(scope: unit.scope, words: unit.read.text.words)
            if same[key] == nil { order.append(key) }
            same[key, default: []].append(i)
        }
        var standsFor: [Int] = []
        for key in order {
            if Task.isCancelled { return nil }
            let members = same[key]!
            for i in members.dropFirst() { join(i, members[0]) }
            let one = settle(members, units, plan, into: &out)
            standsFor.append(one)
            for case let n? in members.map({ units[$0].row }) { out.setOf[plan.rows[n].textVersion] = one }
        }

        // Drafts, between one of each set of words.
        var wordsLeft = limits.allWords
        var looked: [Int] = []
        for i in standsFor {
            if Task.isCancelled { return nil }
            let count = units[i].read.words
            guard count >= Self.fewestRuns + Self.wordsInARun - 1 else { continue }
            guard count <= wordsLeft else {
                if let n = units[i].row { out.answers[plan.rows[n].id]?.isCompared = false }
                else if let scope = units[i].scope, case .piece = units[i].other {
                    out.unreadPieces[scope, default: []].append(out.pieceTitles[units[i].other] ?? "")
                }
                continue
            }
            wordsLeft -= count
            if units[i].read.runs == nil {
                units[i].read.runs = Self.runs(units[i].read.text.words)
                if let n = units[i].row { seenRows[plan.rows[n].textVersion] = units[i].read }
                else { seenPieces[units[i].other]?.read = units[i].read }
            }
            looked.append(i)
        }
        guard let pairs = drafts(looked, units) else { return nil }
        /// The likest draft of each, and its two shares.
        var likest: [Int: (other: Int, here: Double, there: Double)] = [:]
        for pair in pairs {
            join(pair.a, pair.b)
            out.draftsOf[pair.a, default: []].insert(pair.b)
            out.draftsOf[pair.b, default: []].insert(pair.a)
            for (mine, theirs, here, there) in [(pair.a, pair.b, pair.ofA, pair.ofB), (pair.b, pair.a, pair.ofB, pair.ofA)] {
                if let best = likest[mine], max(best.here, best.there) >= max(here, there) { continue }
                likest[mine] = (theirs, here, there)
            }
        }
        for (i, found) in likest {
            guard let n = units[i].row else { continue }
            let id = plan.rows[n].id
            switch out.answers[id]?.relation {
            case nil, .original:
                out.answers[id]?.relation = .draft(of: units[found.other].other, here: found.here, there: found.there)
            case .copy, .sameWords, .draft:
                break
            }
        }

        var members: [Int: [Int]] = [:]
        for i in units.indices { members[root(i), default: []].append(i) }
        for group in members.values where group.count > 1 {
            let own = group.compactMap { units[$0].row }.sorted()
            guard let first = own.first else { continue }
            for n in own { out.answers[plan.rows[n].id]?.group = plan.rows[first].id }
        }

        rows = seenRows
        self.pieces = seenPieces
        return out
    }

    // MARK: - The same words

    /// Whether row `a` is the one to keep of two that hold the same.
    static func ranks(_ a: Int, before b: Int, in plan: ImportPlan) -> Bool {
        let dates = (plan.files[plan.rows[a].file].source.modified, plan.files[plan.rows[b].file].source.modified)
        switch dates {
        case (let x?, let y?): return x == y ? a < b : x > y
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return a < b
        }
    }

    /// Says which of one set of the same words are copies, and answers the one
    /// that stands for them all in the search for drafts.
    private func settle(_ members: [Int], _ units: [Unit], _ plan: ImportPlan, into out: inout ImportDuplicates) -> Int {
        var kept = members.filter { units[$0].row == nil }
        let size = { (i: Int) in units[i].read.text.extras.values.reduce(0, +) }
        let ownRows = members.filter { units[$0].row != nil }
        let sizes = Dictionary(uniqueKeysWithValues: ownRows.map { ($0, size($0)) })
        let sorted = ownRows.sorted {
            sizes[$0]! == sizes[$1]! ? Self.ranks(units[$0].row!, before: units[$1].row!, in: plan) : sizes[$0]! > sizes[$1]!
        }
        var alike: [[ImportText.Extra: Int]: Int] = [:]
        var hasCopies: Set<Int> = []
        for i in sorted {
            let extras = units[i].read.text.extras
            let holder = alike[extras] ?? kept.prefix(Self.mostTried).first { beyond(units[i], units[$0]).isEmpty }
            guard let n = units[i].row else { continue }
            if let holder {
                out.answers[plan.rows[n].id]?.relation = .copy(of: units[holder].other)
                out.leftOut.insert(plan.rows[n].id)
                hasCopies.insert(holder)
                alike[extras] = holder
            } else {
                kept.append(i)
                alike[extras] = i
            }
        }
        for i in kept {
            guard let n = units[i].row else { continue }
            if let other = kept.prefix(2).first(where: { $0 != i }) {
                out.answers[plan.rows[n].id]?.relation = .sameWords(
                    as: units[other].other, onlyHere: beyond(units[i], units[other]), onlyThere: beyond(units[other], units[i]))
            } else if hasCopies.contains(i) {
                out.answers[plan.rows[n].id]?.relation = .original
            }
        }
        return kept[0]
    }

    /// The kinds of thing `a` holds more of than `b`.
    private func beyond(_ a: Unit, _ b: Unit) -> Set<ImportText.Kind> {
        var out: Set<ImportText.Kind> = []
        for (extra, count) in a.read.text.extras where count > b.read.text.extras[extra, default: 0] {
            if extra.kind == .leftBehind || extra.kind == .gaps, b.row == nil { continue }
            out.insert(extra.kind)
        }
        return out
    }

    // MARK: - Drafts

    private static func words(_ text: String) -> Int {
        var count = 0
        var between = true
        for byte in text.utf8 {
            if byte == 32 || byte == 10 { between = true } else if between { count += 1; between = false }
        }
        return count
    }

    /// The different runs of `wordsInARun` words, case and punctuation put
    /// aside, as `ShingleMatcher` cuts them but hashed: a set of strings for
    /// every row would be many times the text.
    static func runs(_ text: String) -> [UInt64] {
        var last: [UInt64] = []
        var out: Set<UInt64> = []
        for word in text.lowercased().split(whereSeparator: \.isWhitespace) {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            var isWord = false
            for scalar in word.unicodeScalars where scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                hash = (hash ^ UInt64(scalar.value)) &* 0x0000_0100_0000_01b3
                isWord = true
            }
            guard isWord else { continue }
            last.append(hash)
            if last.count > wordsInARun { last.removeFirst() }
            if last.count == wordsInARun {
                out.insert(last.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ $1) &* 0x0000_0100_0000_01b3 })
            }
        }
        return Array(out)
    }

    private struct Pair {
        let a: Int, b: Int
        /// The share of each one found in the other.
        let ofA: Double, ofB: Double
    }

    /// The pairs of `looked` that are drafts, one of each pair at least a row.
    /// Every run is looked up once, never one text against every other.
    private func drafts(_ looked: [Int], _ units: [Unit]) -> [Pair]? {
        var out: [Pair] = []
        for (_, group) in Dictionary(grouping: looked, by: { units[$0].scope }) {
            var holders: [UInt64: [Int32]] = [:]
            for (n, i) in group.enumerated() {
                if Task.isCancelled { return nil }
                for run in units[i].read.runs ?? [] where (holders[run]?.count ?? 0) <= Self.mostTextsForARun {
                    holders[run, default: []].append(Int32(n))
                }
            }
            let sizes = group.map { i in
                (units[i].read.runs ?? []).reduce(0) { $0 + ((holders[$1]?.count ?? 0) <= Self.mostTextsForARun ? 1 : 0) }
            }
            var shared = [Int](repeating: 0, count: group.count)
            for (n, i) in group.enumerated() where sizes[n] >= Self.fewestRuns {
                if Task.isCancelled { return nil }
                var met: [Int] = []
                for run in units[i].read.runs ?? [] {
                    guard let list = holders[run], list.count > 1, list.count <= Self.mostTextsForARun else { continue }
                    for other in list where other > n {
                        let m = Int(other)
                        if shared[m] == 0 { met.append(m) }
                        shared[m] += 1
                    }
                }
                for m in met {
                    defer { shared[m] = 0 }
                    let j = group[m]
                    guard sizes[m] >= Self.fewestRuns, units[i].row != nil || units[j].row != nil else { continue }
                    let inI = Double(shared[m]) / Double(sizes[n]), inJ = Double(shared[m]) / Double(sizes[m])
                    guard max(inI, inJ) >= Self.draftShare else { continue }
                    out.append(Pair(a: i, b: j, ofA: inI, ofB: inJ))
                }
            }
        }
        return out.sorted { ($0.a, $0.b) < ($1.a, $1.b) }
    }
}
