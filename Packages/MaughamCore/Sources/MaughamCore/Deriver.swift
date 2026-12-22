import Foundation
import os

/// Diagnostic channel for derivation anomalies (F3: partial-sync bootstrap
/// re-mints). MaughamCore is otherwise wall-clock- and side-effect-free; a
/// `Logger` line is the lightest surface that doesn't change `DerivedState`'s
/// shape or every caller's signature.
// Subsystem from the running bundle id so dev/stable logs separate without
// hardcoding "com.maugham" (tripwire 13 spirit). Mirrors the Mac side's
// `documentLog`; MaughamCore links into whichever variant's bundle is running.
private let deriverLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.core",
    category: "Deriver")

/// A version of a paragraph that a change replaced without its writer
/// having seen it: the change's `prior` (what its writer started from) was
/// not what stood. Recorded by the fold on lines at `Op.toldOrderRule` or
/// above, for typing and accepts only; the change itself is applied as
/// always. A later change that starts from the replaced words lapses it.
/// Owed only while the replaced words are off the page (ruling R5); once
/// they stand again, a told-rule change that replaces them drops the record
/// for good, unless it puts the replacing version back (rulings R6, R9; an
/// untold line leaves it to show again). The writer's version typed on top
/// of another, at any depth, is no replacement (ruling R7).
public struct ReplacedVersion: Equatable, Sendable {
    /// The paragraph on the page: an original's id, never a re-mint copy's.
    public let paragraphId: String
    /// The raw text that stood.
    public let replacedText: String
    /// The opId of the change that wrote the replaced words.
    public let replaced: String
    /// The opId of the change that replaced them.
    public let replacedBy: String
    /// The raw text of the replacing version: the replacing change's `next`,
    /// moved on by every later told typing or accept change that started from
    /// it (a record follows its replacing version; Denver, 2026-12-06).
    /// `replacedBy` stays the change that replaced the words.
    public let replacingText: String

    public init(paragraphId: String, replacedText: String, replaced: String,
                replacedBy: String, replacingText: String) {
        self.paragraphId = paragraphId
        self.replacedText = replacedText
        self.replaced = replaced
        self.replacedBy = replacedBy
        self.replacingText = replacingText
    }
}

/// A paragraph a re-mint written under `Op.wordsOnlyReMintRule` or later
/// copied from the `.md` and could not match to an original by its words
/// (RULING-72): it stays on the page under its own id, and may repeat one
/// there. Only the re-mint's own paragraphs (plan 5, R-G), never one typed
/// after it.
public struct UnmatchedCopy: Equatable, Sendable {
    /// The copy's own id, on the page.
    public let paragraphId: String
    /// The re-mint that copied it.
    public let reMintOpId: String

    public init(paragraphId: String, reMintOpId: String) {
        self.paragraphId = paragraphId
        self.reMintOpId = reMintOpId
    }
}

/// **A join held another device's unseen words** (RULING-75): one device
/// joined `absorbed` into a paragraph (its words now inside `survivor`)
/// without having seen `otherText`, which another device wrote into
/// `absorbed`. The join wins (the absorbed paragraph stays off the page) and
/// these words wait on the survivor. Also each open replaced version of the
/// absorbed paragraph (`ReplacedVersion`), moved to the survivor at the join
/// (Denver, D11). Derived by the fold; never written.
public struct AbsorbedVersion: Equatable, Sendable {
    /// The paragraph on the page holding the joined words: the absorbed
    /// paragraph's home (`ParagraphHomes.home(of:)`), through every later join.
    public let survivor: String
    /// The paragraph the join took off the page (an original's id).
    public let absorbed: String
    /// The raw words the joiner had not seen.
    public let otherText: String
    /// The raw words the join absorbed: its witness line's.
    public let joinedText: String
    /// The opId of the join line.
    public let join: String
    /// The opId of the change that wrote `otherText`.
    public let other: String

    public init(survivor: String, absorbed: String, otherText: String, joinedText: String,
                join: String, other: String) {
        self.survivor = survivor
        self.absorbed = absorbed
        self.otherText = otherText
        self.joinedText = joinedText
        self.join = join
        self.other = other
    }
}

/// **A paragraph a guess took out, with no likely successor standing**
/// (recorded, not guessed, plan 2a Task 3; Denver, D4): a removal the word
/// matcher marked a guess (`Op.Removal.guess`, rule 5) covers it by the
/// witness rule, no removal of the writer's own covers it, no join holds it,
/// and the successor the removal names (`into`), if any, is not on the page.
/// 2b draws it, with Restore. Derived by the fold; never written.
public struct GuessedRemoval: Equatable, Sendable {
    /// The paragraph taken out (an original's id).
    public let paragraphId: String
    /// Its raw latest words.
    public let text: String
    /// The opId of the guessing line (the newest guessed removal covering it).
    public let cause: String

    public init(paragraphId: String, text: String, cause: String) {
        self.paragraphId = paragraphId
        self.text = text
        self.cause = cause
    }
}

/// **Which paragraph on the page holds an id's attachments** (RULING-13;
/// recorded, not guessed, design part 4): the one answer every reader of a
/// note's paragraph asks (`AnnotationDeriver`, `SuggestionSplice.acceptTarget`,
/// the phone's revert). Built by the fold (`ParagraphMembership`) from the
/// log's re-mint aliases and its join and split records; never written.
public struct ParagraphHomes: Equatable, Sendable {
    /// Why an id's attachments live on another paragraph.
    public enum Cause: Equatable, Sendable {
        /// A join took it off the page into its home.
        case joined
        /// A removal the word matcher marked a guess took it off the page,
        /// naming its likely successor (plan 2a Task 3).
        case guessed
    }

    /// A re-mint copy id → the original it aliases (`DerivedState.aliases`).
    private let aliases: [String: String]
    /// Each paragraph a join took off the page (an original's id) → the
    /// paragraph it was joined into (an original's id). Only joins that hold
    /// (`ParagraphMembership`); acyclic.
    private let joinedInto: [String: String]
    /// Each key of `joinedInto` → the line of the join that holds it (a
    /// writer's own join not written yet: `"~"`, newer than every line).
    /// Read by `absorbedAnother(into:after:)`.
    private let joinLines: [String: String]
    /// Each paragraph (an original's id) → the paragraphs a rule-5 split
    /// cut directly off it (originals' ids), as recorded, whether or not they
    /// stand now; deduplicated and sorted. Read at any depth only when a note
    /// asks (`halfMoves(of:)`), so a long chain of splits costs its length
    /// once per asking note, never its square per derive (I4).
    private let directHalves: [String: [String]]
    /// Each paragraph (an original's id) → each half a rule-5 split cut
    /// directly off it → the newest line that did. A half whose way home is
    /// the paragraph's own (it was joined back) leaves it whole again
    /// (`wasSplit`, plan 2a Task 6: Return then Backspace).
    private let splitLines: [String: [String: String]]
    /// Each member → its place in the page's order.
    private let place: [String: Int]
    /// Each key of `joinedInto` or `guessedInto` → its home and its cause,
    /// flattened once at build (path-compressed; I4): `home(of:)` and
    /// `cause(of:)` are one lookup each.
    private let flatHome: [String: String]
    private let flatCause: [String: Cause]
    /// Each key of `joinedInto` or `guessedInto` → the newest guessed
    /// removal's line on its way home, and the newest `guessed` mark on a
    /// paragraph on its way (itself and its home included); flattened with
    /// the homes, so `guess(of:noteCreatedBy:)` is two lookups (fix round 1,
    /// M4).
    private let flatMove: [String: String]
    private let flatMark: [String: String]
    /// Each paragraph a guessed removal took off the page (an original's id)
    /// → its likely successor (an original's id), only where the successor's
    /// home stands; never a key of `joinedInto`; acyclic with it.
    private let guessedInto: [String: String]
    /// Each key of `guessedInto` → the guessing line's opId.
    private let guessLine: [String: String]
    /// Each paragraph (an original's id) → the newest rule-5 line that marks
    /// it `guessed`: the word matcher gave it its identity there.
    private let guessedAt: [String: String]

    /// No aliases, joins or splits: every id is its own home.
    public static let none = ParagraphHomes(aliases: [:])

    /// Homes from re-mint aliases alone (a log with no join or split record).
    public init(aliases: [String: String]) {
        self.init(aliases: aliases, joinedInto: [:])
    }

    init(aliases: [String: String], joinedInto: [String: String], joinLines: [String: String] = [:],
         directHalves: [String: [String]] = [:], splitLines: [String: [String: String]] = [:],
         place: [String: Int] = [:],
         guessedInto: [String: String] = [:], guessLine: [String: String] = [:],
         guessedAt: [String: String] = [:], cost: DeriveCost? = nil) {
        self.aliases = aliases
        self.joinedInto = joinedInto
        self.joinLines = joinLines.filter { joinedInto[$0.key] != nil }
        self.directHalves = directHalves
        self.splitLines = splitLines
        self.place = place
        self.guessedInto = guessedInto
        self.guessLine = guessLine
        self.guessedAt = guessedAt
        let flat = Self.flatten(joinedInto: joinedInto, guessedInto: guessedInto, guessLine: guessLine,
                                guessedAt: guessedAt, cost: cost)
        (flatHome, flatCause, flatMove, flatMark) = (flat.home, flat.cause, flat.move, flat.mark)
    }

    /// **Each id's home and cause, once** (I4): every walk ends where an
    /// earlier one did or at a paragraph with nowhere to go, and each id is
    /// resolved once on the way back, so a chain of n joins costs O(n), not
    /// O(n²). The cause is `.joined` where any step of the way is a join, else
    /// `.guessed` (the walk `cause(of:)` always described). The joins that
    /// hold and the guessed successors are acyclic (`ParagraphMembership`);
    /// a loop, were one ever built, is resolved by the step-by-step walk.
    private static func flatten(
        joinedInto: [String: String], guessedInto: [String: String], guessLine: [String: String],
        guessedAt: [String: String], cost: DeriveCost?
    ) -> (home: [String: String], cause: [String: Cause], move: [String: String], mark: [String: String]) {
        guard !joinedInto.isEmpty || !guessedInto.isEmpty else { return ([:], [:], [:], [:]) }
        var home: [String: String] = [:]
        var cause: [String: Cause] = [:]
        var move: [String: String] = [:]
        var mark: [String: String] = [:]
        func next(_ id: String) -> String? { joinedInto[id] ?? guessedInto[id] }
        func newest(_ a: String?, _ b: String?) -> String? { [a, b].compactMap { $0 }.max() }
        /// One step's own guess line and mark.
        func stepMove(_ id: String) -> String? { joinedInto[id] == nil ? guessLine[id] : nil }
        for start in Array(joinedInto.keys) + Array(guessedInto.keys) where home[start] == nil {
            var path: [String] = []
            var onPath: Set<String> = []
            var at = start
            while home[at] == nil, let into = next(at), onPath.insert(at).inserted {
                path.append(at)
                at = into
                cost?.homeSteps += 1
            }
            if onPath.contains(at) {
                // A loop: unreachable by construction; walk each step by step.
                for id in path {
                    var to = id, seen: Set<String> = [], why: Cause?, m: String?, k = guessedAt[id]
                    while let into = next(to), seen.insert(to).inserted {
                        why = joinedInto[to] != nil || why == .joined ? .joined : .guessed
                        m = newest(m, stepMove(to))
                        to = into
                        k = newest(k, guessedAt[to])
                    }
                    home[id] = to
                    cause[id] = why
                    move[id] = m
                    mark[id] = k
                }
                continue
            }
            let end = home[at] ?? at
            var why = cause[at]
            var m = move[at]
            var k = home[at] == nil ? guessedAt[at] : mark[at]
            for id in path.reversed() {
                why = joinedInto[id] != nil || why == .joined ? .joined : .guessed
                m = newest(m, stepMove(id))
                k = newest(k, guessedAt[id])
                home[id] = end
                cause[id] = why
                move[id] = m
                mark[id] = k
                cost?.homeSteps += 1
            }
        }
        return (home, cause, move, mark)
    }

    /// **A writer's own joins and splits, before its log is taken in again**
    /// (plan 2a Task 6): these homes, plus `joins` (absorbed → survivor, as
    /// the writer's lines wrote them or will) and `splits` (each with the line
    /// that wrote it; nil: not written yet, newer than every note), over the
    /// writer's page `order`. Ids are read through the aliases; a join of a
    /// paragraph into itself, or one that would close a loop, is left out; a
    /// join here replaces the fold's for the same paragraph (the writer's is
    /// newer, D8), its line from `joinLines` (absent: not written yet, newer
    /// than every line). The next derive of the log says the same once these lines
    /// are in it; the fold alone decides which joins HOLD against other
    /// devices (`ParagraphMembership`), so this is for the writer's own page.
    ///
    /// And the writer's own fallback guesses (plan 2a Task 7): `guessedOut`,
    /// each id a guessed removal took off → its likely successor, with the
    /// guessing line (nil: not written yet), never over a join; `guessed`,
    /// each id marked guessed with its line. Same reading as the fold's.
    public func adding(
        joins: [String: String], joinLines addedLines: [String: String] = [:], splits: [(from: String, into: String, line: String?)], order: [String],
        guessedOut: [(id: String, into: String, line: String?)] = [],
        guessed: [(id: String, line: String?)] = []
    ) -> ParagraphHomes {
        guard !joins.isEmpty || !splits.isEmpty || !guessedOut.isEmpty || !guessed.isEmpty else { return self }
        func root(_ id: String) -> String { aliases[id] ?? id }
        var joined = joinedInto
        var lines = joinLines
        for (absorbed, survivor) in joins.sorted(by: { $0.key < $1.key }) {
            let a = root(absorbed), s = root(survivor)
            guard a != s else { continue }
            // Would `s`'s way home reach `a`? Then the join closes a loop.
            var at = s, seen: Set<String> = [a]
            var loops = false
            while let next = joined[at] ?? guessedInto[at] {
                if next == a { loops = true; break }
                guard seen.insert(next).inserted else { break }
                at = next
            }
            if !loops {
                joined[a] = s
                lines[a] = addedLines[absorbed] ?? "~"
            }
        }
        var halves = directHalves
        var cuts = splitLines
        // Not written yet: newer than any note's creation line (a ULID).
        let unwritten = "~"
        for split in splits {
            let from = root(split.from), half = root(split.into)
            guard from != half else { continue }
            var list = halves[from] ?? []
            if !list.contains(half) { list.append(half); list.sort() }
            halves[from] = list
            let line = split.line ?? unwritten
            if cuts[from]?[half].map({ line > $0 }) ?? true { cuts[from, default: [:]][half] = line }
        }
        var place: [String: Int] = [:]
        for (i, id) in order.enumerated() where place[root(id)] == nil { place[root(id)] = i }
        var guessedTo = guessedInto.filter { joined[$0.key] == nil }
        var guessLines = guessLine, marks = guessedAt
        for guess in guessedOut.sorted(by: { $0.id < $1.id }) {
            let a = root(guess.id), s = root(guess.into)
            guard a != s, joined[a] == nil else { continue }
            var at = s, seen: Set<String> = [a]
            var loops = false
            while let next = joined[at] ?? guessedTo[at] {
                if next == a { loops = true; break }
                guard seen.insert(next).inserted else { break }
                at = next
            }
            guard !loops else { continue }
            guessedTo[a] = s
            guessLines[a] = guess.line ?? unwritten
        }
        for mark in guessed {
            let id = root(mark.id), line = mark.line ?? unwritten
            if marks[id].map({ line > $0 }) ?? true { marks[id] = line }
        }
        return ParagraphHomes(aliases: aliases, joinedInto: joined, joinLines: lines, directHalves: halves, splitLines: cuts,
                              place: place, guessedInto: guessedTo, guessLine: guessLines, guessedAt: marks)
    }

    /// The paragraph holding `id`'s attachments: its re-mint alias's original,
    /// then the paragraph each join or guessed removal took it into,
    /// transitively; else `id`.
    public func home(of id: String) -> String {
        let original = aliases[id] ?? id
        return flatHome[original] ?? original
    }

    /// The id `id` is an original's re-minted copy of; itself when it is none.
    public func original(of id: String) -> String { aliases[id] ?? id }

    /// Every id that means `original`: its own and each re-minted copy's.
    func names(of original: String) -> Set<String> {
        Set(aliases.lazy.filter { $0.value == original }.map(\.key)).union([original])
    }

    /// The paragraphs on the page holding a half split off `id`'s paragraph
    /// (`halfMoves(of:)`), in page order; empty when none.
    public func splitHalves(of id: String) -> [String] {
        halfMoves(of: id).map(\.id)
    }

    /// **Where a note left on `id` may find its words after a split** (I1):
    /// every half split off `id`'s paragraph (through its alias) or off its
    /// home, at any depth, each read through its own home, members only,
    /// never the note's home itself, deduplicated, in page order. `joined`
    /// says a join stands on the way: the note's paragraph was joined before
    /// the split, or the half was joined since. Walked when a note asks: its
    /// cost is the halves below the note's paragraph.
    public func halfMoves(of id: String) -> [(id: String, joined: Bool)] {
        guard !directHalves.isEmpty else { return [] }
        let original = aliases[id] ?? id
        let noteHome = home(of: id)
        var found: [String: Bool] = [:]
        func walk(from root: String, throughAJoin: Bool) {
            var stack = directHalves[root] ?? []
            var seen: Set<String> = [root]
            while let half = stack.popLast() {
                guard seen.insert(half).inserted else { continue }
                stack.append(contentsOf: directHalves[half] ?? [])
                let at = home(of: half)
                guard at != noteHome, place[at] != nil else { continue }
                let joined = throughAJoin || cause(of: half) == .joined
                found[at] = found[at].map { $0 && joined } ?? joined
            }
        }
        walk(from: original, throughAJoin: false)
        if noteHome != original { walk(from: noteHome, throughAJoin: true) }
        return found.map { (id: $0.key, joined: $0.value) }
            .sorted { (place[$0.id] ?? .max, $0.id) < (place[$1.id] ?? .max, $1.id) }
    }

    /// **Which edges of `id`'s paragraph a split cut** (Task 3 re-review
    /// N1-a): its start, when it is a half some split cut off another
    /// paragraph; its end, when a split cut a later half off it. The
    /// original paragraph's start and the last piece's end were never cut.
    /// Asked by an Accept only.
    public func cutEdges(of id: String) -> (start: Bool, end: Bool) {
        let original = aliases[id] ?? id
        guard !directHalves.isEmpty else { return (false, false) }
        return (directHalves.values.contains { $0.contains(original) }, !(directHalves[original] ?? []).isEmpty)
    }

    /// True when a rule-5 split of `id`'s paragraph (through its alias) or of
    /// its home is newer than `opId` (a note's creation line) and the half it
    /// cut has not gone back into the note's paragraph: the paragraph the
    /// note was written on has been cut since. A half joined back (Return,
    /// then Backspace or ⌘Z, across two saves) leaves the paragraph whole:
    /// its words are all in it again (plan 2a Task 6).
    public func wasSplit(_ id: String, after opId: String) -> Bool {
        !halvesApart(id, after: opId).isEmpty
    }

    /// **Whether a half cut off `id`'s paragraph since `opId` stands on the
    /// page apart from it** (review I2): `wasSplit`, less the halves that
    /// have left the page since (deleted, or taken out by a restore to a
    /// moment before the split). Asked by a Revert (`SuggestionSplice
    /// .revertTarget`): setting the paragraph back is safe once no half of
    /// its words stands beside it.
    public func splitHalfStands(_ id: String, after opId: String) -> Bool {
        halvesApart(id, after: opId).contains { place[$0] != nil }
    }

    /// The homes of the halves cut off `id`'s paragraph (through its alias)
    /// or off its home by a line newer than `opId`, where they are not the
    /// paragraph's own home.
    private func halvesApart(_ id: String, after opId: String) -> [String] {
        let original = aliases[id] ?? id
        let noteHome = home(of: id)
        return [original, noteHome].flatMap { from in
            (splitLines[from] ?? [:]).compactMap { half, line -> String? in
                guard line > opId else { return nil }
                let at = home(of: half)
                return at != noteHome ? at : nil
            }
        }
    }

    /// **Whether `id`'s paragraph absorbed another by a join newer than
    /// `opId`** (review I1): some paragraph a holding join took into it
    /// (directly, or through a chain whose home is its home) by a line
    /// newer than `opId`, other than a half cut off it since `opId` and
    /// joined back (Return then Backspace leaves it whole: plan 2a Task 6).
    /// A join undone since (the absorbed paragraph `restored`) holds no
    /// longer and is not counted. Its words are in the paragraph now, beside
    /// its own.
    public func absorbedAnother(into id: String, after opId: String) -> Bool {
        let noteHome = home(of: id)
        let ownHalves = Set(splitLines.flatMap { from, cut in
            home(of: from) == noteHome ? cut.filter { $0.value > opId }.map(\.key) : []
        })
        return joinLines.contains { absorbed, line in
            line > opId && !ownHalves.contains(absorbed) && home(of: absorbed) == noteHome
        }
    }

    /// Why `id`'s attachments are not on its own paragraph: `.joined` when a
    /// join took it, or anything on its way home (through its alias), off
    /// the page; else `.guessed` when a guessed removal did; nil when it is
    /// its own.
    public func cause(of id: String) -> Cause? {
        flatCause[aliases[id] ?? id]
    }

    /// **The guess a note on `id` has not been answered since**, if any: the
    /// newest guessing line on the note's way home, by opId. A guessed
    /// removal that moved it counts whenever the note was made (its paragraph
    /// is not the one it was written on); a `guessed` mark on a paragraph it
    /// stands on or passes through counts only when newer than `noteOpId`,
    /// the note's creation line (a note made after the guess was made on the
    /// guessed paragraph). The caller compares the answer with the note's
    /// latest answer (`AnnotationDeriver`).
    public func guess(of id: String, noteCreatedBy noteOpId: String) -> String? {
        let original = aliases[id] ?? id
        let marked = flatHome[original] == nil ? guessedAt[original] : flatMark[original]
        let mark = marked.flatMap { $0 > noteOpId ? $0 : nil }
        return [flatMove[original], mark].compactMap { $0 }.max()
    }
}

/// Folds an op log into the current manuscript state (`paragraphs` + `sequence`)
/// — the single shared op-replay. The Mac editor (`Document.load`) and the iOS
/// reader (`AnnotationsListView`) both derive paragraph state through it; the
/// rewind-cursor variant (`derive(ops:upTo:)`) stays Mac-side in
/// `Deriver+Rewind.swift` because `RewindCursor` is editor-only.
public enum Deriver {
    public struct DerivedState: Equatable, Sendable {
        public let paragraphs: [String: String]
        public let sequence: [String]
        /// Each member's latest visible-text change: the opId of the newest
        /// change that altered what the `.md` shows of it (`visibleText`). A
        /// change that alters no visible text (an anchor splice, whitespace)
        /// does not advance it. A step-2 removal names this as its witness.
        public let latestChange: [String: String]
        /// A re-mint's copy id → the original id it lands on (`ReMintPlan`),
        /// in a step-2 log; empty otherwise. A writer resolves a paragraph it
        /// takes out through it: taking out a copy whose original stays in the
        /// text removes nothing (Task 4 fix round 2).
        public let aliases: [String: String]
        /// Versions a told-rule change replaced without its writer having
        /// seen them (`ReplacedVersion`), for members only; sorted by
        /// `replacedBy`, then `paragraphId`. Empty for a log with no line at
        /// `Op.toldOrderRule` or above.
        public let replaced: [ReplacedVersion]
        /// Every paragraph (an original's id) for which the fold holds a
        /// replaced version open — owed now (`replaced`) or held back: its
        /// words on the page again (ruling R5), or its paragraph out of the
        /// text. Only a change, removal or restore of one of these can move
        /// a record already held; elsewhere only a line whose `prior` is not
        /// the words standing can make one (`Document`'s note memo leans on
        /// both, ruling R8). Empty for a log with no told-rule line.
        public let paragraphsHoldingReplacedVersions: Set<String>
        /// Whether the fold holds ANY replaced version open.
        public var holdsReplacedVersions: Bool { !paragraphsHoldingReplacedVersions.isEmpty }
        /// The copies words-only re-mints left unmatched (`UnmatchedCopy`),
        /// members only; in fold order, then the re-mint's own order. Empty
        /// for a log with no re-mint at `Op.wordsOnlyReMintRule` or above.
        public let unmatchedCopies: [UnmatchedCopy]
        /// Where each id's attachments live (`ParagraphHomes`): its re-mint
        /// alias, then the joins that hold, plus the halves split off each
        /// paragraph. Just the aliases for a log with no rule-5 record.
        public let homes: ParagraphHomes
        /// Words joins held (`AbsorbedVersion`, RULING-75), on members only;
        /// sorted by `join`, then `absorbed`, then `other`. Empty for a log
        /// with no join record.
        public let absorbedVersions: [AbsorbedVersion]
        /// **The crossing duplicate through the fallback** (M9-OL-058,
        /// RULING-72): paragraphs a rule-5 line minted while its guessed
        /// removal of another paragraph did not cover (an unseen change
        /// brought that one back, RULING-68): the removal's `into`, whatever
        /// its words, or one the line marked guessed whose words as minted
        /// equal words that paragraph was given unseen by the removal or
        /// holds now. Members only, both of them; a paragraph already in
        /// `unmatchedCopies` is not repeated. `reMintOpId` is the guessing
        /// line's opId. `MaughamNotes` tells each as an unmatched copy. In
        /// fold order; empty for a log with no guess mark.
        public let guessedCopies: [UnmatchedCopy]
        /// Paragraphs a guess took out with no likely successor standing
        /// (`GuessedRemoval`); sorted by `cause`, then `paragraphId`. Empty for
        /// a log with no guessed removal.
        public let guessedRemovals: [GuessedRemoval]
        /// **Where a copy may yet appear or end** (plan 2a Task 3 fix round
        /// 1, I2): each member X behind a rule-5 line's guessed removal, judged
        /// and not covering, beside a paragraph that line minted that stands
        /// and could be a copy, whose words now can still make or end one:
        /// a candidate not yet a copy, or a copy of X's words now that no
        /// change after the witness gave it. A reader keeping its notes across
        /// a line (the Mac's note memo) re-derives on a line naming one.
        /// Empty for a log with no guess mark.
        public let guessCrossings: Set<String>
        /// Every such X and its standing candidates, crossing or copy: a
        /// line removing one re-derives (a copy needs both standing). Typing
        /// in a candidate makes or ends nothing: it is judged on its words
        /// as minted.
        public let guessPairs: Set<String>
        /// **What a render of this state vouches for its arrangement and
        /// membership** (plan 2a Task 5b; `RenderIds`): the line whose order
        /// stands (the newest counted arrangement, or the line a vouch
        /// stands in for) with its device, and the removal that holds each
        /// paragraph off the page (rule 3 or a join; the newest that covers).
        /// Nil for a log with no step-2 line.
        public internal(set) var orderVouch: Op.VouchedOrder?
        public init(paragraphs: [String: String], sequence: [String],
                    latestChange: [String: String] = [:],
                    aliases: [String: String] = [:],
                    replaced: [ReplacedVersion] = [],
                    paragraphsHoldingReplacedVersions: Set<String>? = nil,
                    unmatchedCopies: [UnmatchedCopy] = [],
                    homes: ParagraphHomes? = nil,
                    absorbedVersions: [AbsorbedVersion] = [],
                    guessedCopies: [UnmatchedCopy] = [],
                    guessedRemovals: [GuessedRemoval] = [],
                    guessCrossings: Set<String> = [], guessPairs: Set<String> = [],
                    orderVouch: Op.VouchedOrder? = nil) {
            self.paragraphs = paragraphs
            self.sequence = sequence
            self.latestChange = latestChange
            self.aliases = aliases
            self.replaced = replaced
            self.unmatchedCopies = unmatchedCopies
            self.paragraphsHoldingReplacedVersions = paragraphsHoldingReplacedVersions
                ?? Set(replaced.map(\.paragraphId))
            self.homes = homes ?? ParagraphHomes(aliases: aliases)
            self.absorbedVersions = absorbedVersions
            self.guessedCopies = guessedCopies
            self.guessedRemovals = guessedRemovals
            self.guessCrossings = guessCrossings
            self.guessPairs = guessPairs
            self.orderVouch = orderVouch
        }
    }

    /// The ids `op` removes exactly that alias onto an original
    /// (`Op.Removal.isExact`): each means that copy alone, so its change in
    /// the line is not the original's and its removal leaves the original
    /// standing. The fold's rule (`ParagraphMembership.exactAliased`), asked
    /// by a writer keeping its own state (plan 5 Task 5 fix round 2).
    public static func exactAliased(_ op: Op, aliases: [String: String]) -> Set<String> {
        ParagraphMembership.exactAliased(op, aliases)
    }

    /// The one visible transform: a paragraph's text as the clean `.md`
    /// shows it (ADR 0019: anchors stripped). Delegates to the same
    /// `MarkdownDisplayFilter.stripAnchors` the `.md` render goes through,
    /// so a removal's coverage compares exactly what the writer saw.
    public static func visibleText(_ raw: String) -> String {
        plainVisibleText(raw) ?? MarkdownDisplayFilter.stripAnchors(raw)
    }

    /// `stripAnchors` without its line split and join, for text it would not
    /// change but trim: no `<` (so no anchor of either kind) and no line
    /// break but `\n` (so splitting on line breaks and joining with `\n` is
    /// the identity). Then the answer is the text trimmed, as `stripAnchors`
    /// trims it. Derive asks this for nearly every change on the load path.
    /// `nil` means "ask `stripAnchors`". Pinned against it in
    /// `ReMintAliasTests.test_visibleTextsFastPathAgreesWithStripAnchors`.
    static func plainVisibleText(_ raw: String) -> String? {
        // `memchr` does the scans (vectorised): derive runs this per change,
        // debug builds too. A string without contiguous UTF-8 asks the slow way.
        let edges: (first: UInt8, last: UInt8)?? = raw.utf8.withContiguousStorageIfAvailable { buf in
            guard let p = buf.baseAddress, buf.count > 0 else { return (0x41, 0x41) }   // "" is plain
            let n = buf.count
            if memchr(p, 0x3C, n) != nil || memchr(p, 0x0D, n) != nil   // `<` (anchors), CR
                || memchr(p, 0x0B, n) != nil || memchr(p, 0x0C, n) != nil { return nil }   // VT, FF
            // U+0085 is C2 85; U+2028/2029 are E2 80 A8/A9. Prose's other C2
            // and E2 characters (« » ’ “ ” — …) are stepped over.
            if Self.holds(p, n, lead: 0xC2, { $1 >= 2 && $0[1] == 0x85 })
                || Self.holds(p, n, lead: 0xE2, { $1 >= 3 && $0[1] == 0x80 && ($0[2] == 0xA8 || $0[2] == 0xA9) }) {
                return nil
            }
            return (p[0], p[n - 1])
        }
        guard let scanned = edges, let edges = scanned else { return nil }
        func inner(_ b: UInt8) -> Bool { b > 0x20 && b < 0x80 }   // ASCII, not whitespace
        return inner(edges.first) && inner(edges.last)
            ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether some `lead` byte in `p[0..<n]` starts a sequence `match`
    /// accepts (given the pointer at the lead byte and the bytes left).
    private static func holds(
        _ p: UnsafePointer<UInt8>, _ n: Int, lead: Int32, _ match: (UnsafePointer<UInt8>, Int) -> Bool
    ) -> Bool {
        var at = 0
        while at < n, let hit = memchr(p + at, lead, n - at) {
            let q = hit.assumingMemoryBound(to: UInt8.self)
            let i = UnsafePointer(q) - p
            if match(UnsafePointer(q), n - i) { return true }
            at = i + 1
        }
        return false
    }

    /// A total order over ops `(opId, canonicalContentEncoding)` — the SAME order
    /// `OpLogStore.mergeSortedDedup` uses, so derive is correct-by-construction
    /// regardless of input order (defense in depth: a caller that forgets to
    /// pre-sort still derives the documented result). For a given paragraph,
    /// last-write-wins is BY opId; the canonical-content tiebreaker only matters
    /// for the astronomically-unlikely same-opId/divergent-content collision and
    /// keeps even that deterministic. The canonical encoding is the store's
    /// `.sortedKeys` + ISO8601-fractional JSON — a stable function of content.
    static func opOrder(_ a: Op, _ b: Op) -> Bool {
        if a.opId != b.opId { return a.opId < b.opId }
        func canonical(_ op: Op) -> String {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
            enc.outputFormatting = [.sortedKeys]
            return (try? enc.encode(op)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        return canonical(a) < canonical(b)
    }

    /// Fold ops into a paragraph_id → text map and the current sequence.
    ///
    /// Order-independent by construction: derive sorts its input by the total
    /// `(opId, canonicalContent)` order itself before folding, so last-write-wins
    /// per paragraph is BY opId no matter what order the caller passes (no
    /// unenforced "caller must sort" precondition). Two devices with identical
    /// logs derive identical state.
    ///
    /// Which paragraphs are members and in what order is `ParagraphMembership`'s
    /// (step 2 of issue #162): a log with no step-2 line derives exactly as it
    /// always did (the newest order line decides); once a step-2 line is
    /// present, `sequence` lists exactly the members in resolved order and
    /// `paragraphs` holds the members only — a paragraph leaves only by a
    /// witnessed removal.
    ///
    /// Only manuscript-mutation ops contribute paragraph text. Annotation
    /// creation ops (claude_comment/claude_query/claude_suggestion/
    /// claude_craft_note) carry a change entry purely as a paragraph anchor
    /// + priorText snapshot for stale detection — their `change.next` is
    /// empty (or the proposed text for suggestions) and MUST NOT overwrite
    /// the live paragraph. Same for `claude_archive`, which always carries
    /// empty changes. claude_accept of a suggested change DOES mutate the
    /// manuscript and is included — and so does `claude_reject`: a writer's
    /// rejects carry nothing, but logs hold lines from a retired repair that
    /// carry the inverse of an accept. See `appliesToManuscript`.
    public static func derive(ops: [Op]) -> DerivedState {
        fold(ops: ops, synthesizeOrder: false)
    }

    /// Same as `derive(ops:)` but with a fallback: when no op in the stream
    /// provided an explicit `sequence` field (legacy projects whose typing
    /// bursts predate the "always capture sequence" fix in
    /// `Document.flushBurstNow`), synthesize one from paragraph_id
    /// insertion order in changes.
    ///
    /// Used by `RewindWindow` so the preview / scrubber works on legacy
    /// projects whose ops have non-empty `changes` but no `sequence`.
    /// Otherwise the deriver returns `sequence == []` and the materialized
    /// preview collapses to "" even though `paragraphs` is fully populated.
    ///
    /// Now the `Document.load` derivation path (ADR 0019) as well as
    /// `RewindWindow`; for legacy sequence-less logs order is synthesized
    /// from first-appearance — the `.md` is no longer consulted for order.
    /// A log holding a step-2 line resolves its order by membership, which
    /// already places a member no line names (first appearance, at the end).
    public static func deriveWithSequenceFallback(ops: [Op]) -> DerivedState {
        fold(ops: ops, synthesizeOrder: true)
    }

    /// `deriveWithSequenceFallback`, reporting what the fold cost in
    /// machine-independent steps (`ReMintAliasTests` bounds them).
    static func deriveWithSequenceFallbackCounting(ops: [Op]) -> (DerivedState, DeriveCost) {
        let cost = DeriveCost()
        return (fold(ops: ops, synthesizeOrder: true, cost: cost), cost)
    }

    private static func fold(ops: [Op], synthesizeOrder: Bool, cost: DeriveCost? = nil) -> DerivedState {
        let (sorted, applies, reMints, step2Log) = prepare(ops)
        // The membership fold may read the log twice (a re-mint aligned
        // against texts written after it), so the classifier is asked once
        // per op, in `prepare`.
        return ParagraphMembership.derive(
            sortedOps: sorted, appliesToManuscript: applies, isReMint: reMints,
            step2Log: step2Log, synthesizeOrder: synthesizeOrder, cost: cost)
    }

    /// Each paragraph with text in a step-2 log that is not a member, why
    /// (`ParagraphMembership.Absence`) and its text, in first-appearance
    /// order; empty for an all-old log. The same fold as `derive`, read for
    /// its non-members (`RecoveredHistory`).
    static func absences(ops: [Op]) -> [ParagraphMembership.NonMember] {
        let (sorted, applies, reMints, step2Log) = prepare(ops)
        return ParagraphMembership.absences(
            sortedOps: sorted, appliesToManuscript: applies, isReMint: reMints, step2Log: step2Log)
    }

    /// **The paragraphs a log leaves off the page without anyone removing
    /// them** — departed for trust (RULING-67) or out of play under an old
    /// order line — by id: `absences`, read for those two reasons alone.
    /// Empty for an all-old log. The Mac's safety net asks it
    /// (`UnexplainedLoss`, RULING-69): such a paragraph leaving is no loss.
    /// A removal is not here: the net judges it by what its writer saw.
    public static func departedOrOutOfPlay(ops: [Op]) -> Set<String> {
        Set(absences(ops: ops).filter { $0.absence == .departed || $0.absence == .outOfPlay }.map(\.id))
    }

    /// **The paragraphs a step-2 log leaves off because their creation is
    /// not among its lines** (rule 2a, RULING-67), by id; empty for an
    /// all-old log. A later line cannot bring one back under its own id: the
    /// id is not new, so no line marks it created. The Mac's Restore and
    /// Recovered History ask it before they return a paragraph as itself
    /// (recorded, not guessed, plan 1 Task 8).
    public static func departed(ops: [Op]) -> Set<String> {
        Set(absences(ops: ops).filter { $0.absence == .departed }.map(\.id))
    }

    /// **The newest text a handed manuscript line gave any of `ids`**, by
    /// `opOrder`, whose text `accept` takes. The Mac's Restore reads a
    /// returning paragraph's stored words by it, a task's `t-` anchor with
    /// them (recorded, not guessed, plan 1 Task 8, fix round 1).
    public static func newestText(
        of ids: Set<String>, in ops: [Op], where accept: (String) -> Bool = { _ in true }
    ) -> String? {
        var best: (op: Op, text: String)?
        for op in ops where appliesToManuscript(op.kind) {
            if let have = best, !opOrder(have.op, op) { continue }
            if let change = op.changes.last(where: { ids.contains($0.paragraphId) && accept($0.next) }) {
                best = (op, change.next)
            }
        }
        return best?.text
    }

    /// **The paragraphs a line can bring back under their own id** (rule 2,
    /// 2a): each a handed manuscript line gave text, whose creation is
    /// trusted (`ParagraphMembership.trustedCreations`), by its root. One the
    /// log holds only through a note's line, or whose creating line departed,
    /// is not here: a return would show it on this page and on no cold derive.
    /// The Mac's Restore and Recovered History ask it (recorded, not guessed,
    /// plan 1 Task 8, fix round 1).
    public static func trustedCreations(ops: [Op]) -> Set<String> {
        let (sorted, applies, reMints, step2Log) = prepare(ops)
        return ParagraphMembership.trustedCreations(
            sortedOps: sorted, appliesToManuscript: applies, isReMint: reMints, step2Log: step2Log)
    }

    /// The log sorted by `opOrder`, each op classified once
    /// (`appliesToManuscript`), each later bootstrap marked a re-mint, and
    /// whether any line is a step-2 line.
    private static func prepare(_ ops: [Op]) -> (sorted: [Op], applies: [Bool], reMints: [Bool], step2Log: Bool) {
        let sorted = ops.sorted(by: opOrder)
        var applies = [Bool](repeating: false, count: sorted.count)
        var reMints = [Bool](repeating: false, count: sorted.count)
        var sawBootstrap = false
        var step2Log = false
        // Ops are read in place (borrowed, not copied out of the array one by
        // one): derive is on the load path and an op is a large value.
        sorted.withUnsafeBufferPointer { ops in
            for i in ops.indices {
                if ops[i].orderRule != nil { step2Log = true }
                // F3 — first-bootstrap-wins. A doc bootstraps exactly once; any
                // LATER `.bootstrap` op is a partial-sync re-mint (iCloud delivered
                // the clean `.md` before `.maugham/ops/`, so device B re-minted every
                // ¶id). Skip its SEQUENCE — the re-mint must not win ordering — but
                // KEEP its changes (paragraph text), so a subsequent burst carrying an
                // explicit sequence of the re-minted ids renders full content instead
                // of a near-empty doc (Minor 4). Ordered by opId (ULID), so the FIRST
                // bootstrap is the original; the original sequence therefore still
                // orders the doc. Residual risk: with no post-re-mint edit the kept
                // re-mint texts are orphan paragraphs (ids not in the surviving
                // sequence) that `Document.reconcile` drops; WITH a post-re-mint edit
                // the doc degrades to content-preserved-under-new-ids (an annotation
                // archive) rather than the near-empty render the old drop-changes
                // behavior produced (ADR 0019 addendum). Once the log holds a step-2
                // line, `ParagraphMembership` aliases a re-mint's copied paragraphs
                // onto the originals instead, so nothing shows twice.
                if ops[i].kind == .bootstrap {
                    if sawBootstrap {
                        deriverLog.error(
                            "ignoring re-mint bootstrap op \(ops[i].opId, privacy: .public) for doc \(ops[i].docId, privacy: .public) — first-bootstrap-wins (keeping its changes as orphan text, dropping its ordering)")
                        reMints[i] = true
                    } else {
                        sawBootstrap = true
                    }
                }
                applies[i] = Deriver.appliesToManuscript(ops[i].kind)
            }
        }
        return (sorted, applies, reMints, step2Log)
    }

    /// Whether an op of this kind mutates the derived manuscript text.
    /// `public` because derive is no longer the only reader: the compiler's
    /// `DeltaBuilder` asks the same question of the same op stream, and a
    /// target-local copy of this switch would be free to drift out of the
    /// compile-forcing gate below. The exhaustive switch is that gate for
    /// future kinds (ADR 0015); the schema-evolution tests assert `.unknown`
    /// is inert through it.
    public static func appliesToManuscript(_ kind: OpKind) -> Bool {
        switch kind {
        // `.claudeReject` is here for lines already written, and for nothing
        // else. Every reject a writer issues carries `changes: []`, so folding
        // it is a no-op. The one reject that carries a payload is the retired
        // RULING-33 repair's (withdrawn 2026-12-01; this build and later write
        // none): it took an accept's words out of the text. Old logs hold such lines
        // and older Macs still write them, so dropping this would bring back
        // words every Mac has shown as removed. Manifest schemaVersion 5 keeps
        // a build that folds none of this from opening such a project.
        case .typingBurst, .bootstrap, .externalEdit,
             .checkpointRestore, .claudeAccept, .claudeAcceptRevert,
             .claudeReject:
            return true
        case .checkpoint, .claudeSuggestion, .claudeComment,
             .claudeQuery, .claudeCraftNote, .claudeArchive,
             .annotationEdit, .annotationWithdraw, .annotationReopen,
             .annotationStet, .annotationTriage,
             .taskCreate, .taskStatusChange, .taskPriorityChange,
             .taskParentChange, .taskBodyEdit, .taskArchive:
            // annotationEdit/annotationWithdraw/annotationReopen live purely
            // in the annotation projection (AnnotationDeriver) — they never
            // touch derived .md. So do annotationStet and annotationTriage
            // (M3 P2): a stet's whole point is that the WORDS DO NOT CHANGE,
            // and a triage is a mark on a note, not on the prose.
            return false
        case .figureCreate, .figureParked, .figureResumed, .figureCellSet,
             .figureStructure, .figureSettings, .figureImageSet,
             .figurePinSet, .figurePinClear:
            // A figure's ops build a table or an image in the figure's own
            // stream, never words: they carry `changes: []` and their content
            // rides in `Op.figure`, which this deriver never reads. (The
            // permit table still files them with manuscript text — ruling
            // D-c, `Permit.group(of:)`.)
            return false
        case .unknown:
            // An op kind written by a newer build. We can't know whether it
            // mutates the manuscript, so we treat it as inert — never apply it
            // to derived text. The op stays in the log (not quarantined) so the
            // newer build still sees it. When a future kind is added as a named
            // case, this exhaustive switch FAILS TO COMPILE here, forcing the
            // dev to classify it as manuscript-affecting or not. See ADR 0015.
            return false
        }
    }
}
