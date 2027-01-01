import Foundation

// Reverting an accept that split its paragraph or emptied it.
//
// An accept writes its whole text into one paragraph id: "Two B.\n\nTwo C."
// stands under one id, and "" leaves an empty paragraph. The next delivery
// to `Document.setFullText`, wherever the writer typed, parses the page
// afresh: the split's pieces become paragraphs of their own (the accepted id
// keeps one, the rest are minted; no split record, since the words chose),
// and the emptied paragraph is no longer in the text. Read off the accepted
// id alone, a Revert then put the old words over one piece and left the
// others, or found nothing to write into.
//
// So the Revert reads what became of the accept, here, once for both apps.
// The accept itself still writes one id: every log already written holds
// such accepts, so a Revert has to read them whatever a newer accept wrote.

extension SuggestionSplice {

    /// **What a Revert writes where the accept's words are no longer one
    /// paragraph** (`RevertTarget.paragraphs`): the original words into
    /// `paragraphId`, the suggestion's other paragraphs off the page, and the
    /// page's order after it.
    public struct RevertRewrite: Equatable, Sendable {
        /// The accepted paragraph (as the page names it, or an original's id
        /// when it comes back).
        public let paragraphId: String
        /// It is not on the page: the line brings it back.
        public let returns: Bool
        /// Its words now, or the last ones the log gave it: the line's `prior`.
        public let prior: String
        /// The suggestion's other paragraphs, still as it wrote them.
        public let takenOut: [String]
        /// The page's order once reverted.
        public let order: [String]

        /// `op`, a `claudeAcceptRevert` whose one change is `paragraphId`'s,
        /// with this rewrite's order, removals and return on it. `base` is
        /// the page's order before it, so the line places and moves nothing
        /// (`ParagraphMembership`'s two arrangements). A line that brings the
        /// paragraph back carries none: with a base it reads as a return to
        /// the old place, which a paragraph typed there since would then
        /// stand before, not after. Its order arranges, over a move another
        /// device made and this one has not seen. Each removal is
        /// witnessed by the change its reader held (`witness`, by original
        /// id), so another device's unseen words there come back (RULING-68); an unmatched copy's is
        /// that id alone (`Op.Removal.isExact`). Throws `.changed` where a
        /// paragraph to take out has no change to witness: nothing is
        /// written, and both apps say that one reason (#177 U3).
        public func line(
            _ op: Op, base: [String], homes: ParagraphHomes, unmatchedCopies: Set<String>,
            witness: (String) -> String?
        ) throws(Reshaped) -> Op {
            var removed: [Op.Removal] = []
            for id in takenOut {
                let original = homes.original(of: id)
                guard let seen = witness(original) else { throw .changed }
                removed.append(Op.Removal(paragraphId: original, witness: seen, exact: unmatchedCopies.contains(original)))
            }
            return op.withSequence(order).markedStepTwo(
                removed: removed, restored: returns ? [paragraphId] : [], arrangedFrom: returns ? [] : base)
        }
    }

    /// Whether `text` still reads as the accept wrote `next`: the words the
    /// writer sees, so a to-do's anchor or a blank line at an edge is no
    /// change of theirs.
    public static func readsAs(_ text: String, _ next: String) -> Bool {
        text == next || Deriver.visibleText(text) == Deriver.visibleText(next)
    }

    /// The paragraphs `next` makes on the page, as the parser splits it: in
    /// prose, and in a screenplay, whose held blank line (two spaces) stays
    /// inside its paragraph. Each distinct reading, visible text; `[[]]`
    /// where it makes none.
    static func pieces(of next: String) -> [[String]] {
        let prose = ParagraphParser.parse(next).map { Deriver.visibleText($0.text) }
        let held = ParagraphParser.parse(next, preservesHeldBlankLines: true).map { Deriver.visibleText($0.text) }
        return prose == held ? [prose] : [prose, held]
    }
}

/// **What a Revert asks of the log**, read once for every accept in it: which
/// accepts there are, when each paragraph was first given text, its newest
/// words. The Mac keeps one until its log changes, so a list of rows walks the
/// log once however many suggestions were accepted; a press or the phone
/// makes one and drops it. It keeps no copy of the log, which the next line
/// written would then copy whole.
public final class RevertLog {
    /// `SuggestionSplice.newestAppliedAccepts`: each note's accept to revert.
    public let accepts: [String: Op]
    /// Every accept that carried text.
    private let applied: [Op]
    /// Each note's oldest accept that carried text. A piece is measured from
    /// it: an accept undone and made again, then rewound past, has pieces
    /// older than the newest accept that are still the suggestion's.
    private let firstAccept: [String: String]
    /// The accepts reverted and not accepted again, oldest Revert first.
    fileprivate let reverted: [Op]
    /// Each id's oldest manuscript line that gave it text.
    fileprivate let firstText: [String: String]
    /// Each id's newest text, with the line that gave it and the change's
    /// place in that line.
    private let newest: [String: (opId: String, line: Int, change: Int, text: String)]
    /// The orders the log names, newest first: a line's own, then the one it
    /// was arranged from, read for the paragraphs it took out (`only`).
    private let orders: [(order: [String], only: Set<String>?)]
    private var pieces: [String: [[String]]] = [:]
    /// What was read, in lines and paragraphs: a list's cost, pinned by count.
    public private(set) var work: Int

    public init(ops: [Op]) {
        work = ops.count
        accepts = SuggestionSplice.newestAppliedAccepts(in: ops)
        var applied: [Op] = [], firstAccept: [String: String] = [:], firstText: [String: String] = [:]
        var newest: [String: (opId: String, line: Int, change: Int, text: String)] = [:], ordering: [Int] = []
        var decided: [String: Op] = [:]
        for (i, op) in ops.enumerated() where Deriver.appliesToManuscript(op.kind) {
            if op.kind == .claudeAccept, !op.changes.isEmpty {
                applied.append(op)
                if let note = op.provenance?.sourceAnnotationId {
                    firstAccept[note] = min(firstAccept[note] ?? op.opId, op.opId)
                }
            }
            if op.kind == .claudeAccept || op.kind == .claudeAcceptRevert, let note = op.provenance?.sourceAnnotationId,
               decided[note].map({ $0.opId < op.opId }) ?? true { decided[note] = op }
            if op.sequence != nil || op.arrangedFrom != nil { ordering.append(i) }
            for (at, change) in op.changes.enumerated() {
                firstText[change.paragraphId] = min(firstText[change.paragraphId] ?? op.opId, op.opId)
                if newest[change.paragraphId].map({ !Deriver.opOrder(op, ops[$0.line]) }) ?? true {
                    newest[change.paragraphId] = (op.opId, i, at, change.next)
                }
            }
        }
        (self.applied, self.firstAccept, self.firstText, self.newest) = (applied, firstAccept, firstText, newest)
        let accepts = accepts
        reverted = decided.filter { $0.value.kind == .claudeAcceptRevert }
            .sorted { $0.value.opId < $1.value.opId }.compactMap { accepts[$0.key] }
        orders = ordering.sorted { ops[$0].opId > ops[$1].opId }.flatMap { i in
            [ops[i].sequence.map { ($0, nil) },
             ops[i].arrangedFrom.map { ($0, Set((ops[i].removed ?? []).map(\.paragraphId))) }].compactMap { $0 }
        }
    }

    func pieces(of accept: Op) -> [[String]] {
        if let known = pieces[accept.opId] { return known }
        let made = SuggestionSplice.pieces(of: accept.changes.first?.next ?? "")
        pieces[accept.opId] = made
        return made
    }

    /// Whether `accept` wrote other than one paragraph.
    func reshapes(_ accept: Op) -> Bool { pieces(of: accept).contains { $0.count != 1 } }

    func firstAccept(of accept: Op) -> String {
        accept.provenance?.sourceAnnotationId.flatMap { firstAccept[$0] } ?? accept.opId
    }

    /// The oldest first accept that reshaped its paragraph.
    fileprivate lazy var firstReshaping: String? = applied.filter(reshapes).map(firstAccept(of:)).min()

    /// The newest text the log gave any of `names`; of two in one line, the
    /// later change (`Deriver.newestText`'s rule), never a set's own order.
    func newestText(of names: Set<String>) -> String? {
        names.compactMap { newest[$0] }.max { ($0.opId, $0.line, $0.change) < ($1.opId, $1.line, $1.change) }?.text
    }

    /// Each paragraph → the newest of `orders` that names it, as far as they
    /// have been read. One reading serves every accept, and goes back no
    /// further than the oldest paragraph asked for.
    private var named: [String: Int] = [:]
    private var ordersRead = 0
    private var orderAfter: [String] = []

    /// **The newest order in the log that held `id`**, read through `homes`:
    /// for a paragraph off the page, the one its removal recorded, else the
    /// last a line gave. What a returning line is measured against
    /// (`Document.recordedLine`).
    public func lastOrder(holding id: String, homes: ParagraphHomes) -> [String]? {
        newest(naming: homes.names(of: homes.original(of: id))).map { orders[$0].order }
    }

    /// The newest order in the log that names one of `names`, a line's own
    /// or, where the line takes it out, the one it was arranged from.
    func newestOrder(naming names: Set<String>) -> (order: [String], at: Int)? {
        guard let order = newest(naming: names).map({ orders[$0].order }) else { return nil }
        return order.firstIndex(where: names.contains).map { (order, $0) }
    }

    /// Where in `orders` that one is.
    private func newest(naming names: Set<String>) -> Int? {
        while true {
            if let newest = names.compactMap({ named[$0] }).min() { return newest }
            guard ordersRead < orders.count else { return nil }
            let (order, only) = orders[ordersRead]
            work += order.count
            if let only {
                for id in order where only.contains(id) && named[id] == nil { named[id] = ordersRead }
            } else {
                // What this order shares with the one read before it, at its
                // start and end, is named already.
                let start = zip(order, orderAfter).prefix { $0 == $1 }.count
                let end = zip(order[start...].reversed(), orderAfter[start...].reversed()).prefix { $0 == $1 }.count
                for id in order[start..<(order.count - end)] where named[id] == nil { named[id] = ordersRead }
                orderAfter = order
            }
            ordersRead += 1
        }
    }
}

/// **Where Reverts write on one page**, for one accept or a list of them:
/// `SuggestionSplice.revertTarget`'s answer, the page read once for them all.
public final class RevertPage {
    private let log: RevertLog
    private let sequence: [String]
    private let paragraphs: [String: String]
    private let homes: ParagraphHomes
    /// What was read of the page (`RevertLog.work`'s twin).
    public private(set) var work = 0

    public init(log: RevertLog, sequence: [String], paragraphs: [String: String], homes: ParagraphHomes) {
        (self.log, self.sequence, self.paragraphs, self.homes) = (log, sequence, paragraphs, homes)
    }

    private lazy var place: [String: Int] = {
        work += sequence.count
        return Dictionary(sequence.enumerated().map { (homes.original(of: $1), $0) }, uniquingKeysWith: { a, _ in a })
    }()

    /// The first paragraph at each home.
    private lazy var atHome: [String: String] = {
        work += sequence.count
        return Dictionary(sequence.map { (homes.home(of: $0), $0) }, uniquingKeysWith: { a, _ in a })
    }()

    /// Each original's oldest text, by any of its ids.
    private lazy var firstText: [String: String] = {
        work += log.firstText.count
        return Dictionary(log.firstText.map { (homes.original(of: $0), $1) }, uniquingKeysWith: min)
    }()

    private lazy var standing = Set(sequence)

    private func text(_ i: Int) -> String { paragraphs[sequence[i]] ?? "" }

    private func word(_ i: Int) -> String {
        work += 1
        return Deriver.visibleText(text(i))
    }

    /// Whether the paragraph was made after the line `first`.
    private func made(_ i: Int, after first: String) -> Bool {
        work += 1
        return firstText[homes.original(of: sequence[i])].map { $0 > first } ?? true
    }

    /// The paragraphs made since the oldest accept that reshaped, by their
    /// words: where any accept's pieces can stand.
    private lazy var candidates: [String: [Int]] = {
        guard let first = log.firstReshaping else { return [:] }
        return Dictionary(grouping: sequence.indices.filter { made($0, after: first) }, by: word)
    }()

    /// **Where a Revert of `accept` writes.** The answer read off the
    /// accepted paragraph alone (`plain`) stands wherever that paragraph
    /// still holds the accept whole.
    ///
    /// - **Split.** The pieces standing side by side, each reading as the
    ///   accept wrote it, are the accept's: the accepted paragraph among them
    ///   (or off the page, its words having gone to a new id), the rest made
    ///   since the suggestion was first accepted. Exactly one such run, and
    ///   no further copy of a piece beside it (two devices that each split
    ///   the paragraph): written. Otherwise a piece was changed, joined, cut,
    ///   moved apart or deleted, and one still stands: `.changed`, or the
    ///   reason `plain` knows.
    /// - **Emptied.** The paragraph is off the page and its latest words are
    ///   none: it comes back in its old place (`placeToReturn`), or,
    ///   where the writer has put its words back there by hand, that
    ///   paragraph is the answer, reading as before the accept already: the
    ///   note reopens and no words are written (one paragraph serves one
    ///   note: `serving`). Where the writer had put
    ///   words in it since, or its old place cannot be known, `plain`.
    public func target(of accept: Op) -> SuggestionSplice.RevertTarget {
        guard let change = accept.changes.first else { return .gone }
        let plain = SuggestionSplice.plainRevertTarget(
            of: accept, into: change.paragraphId,
            standing: standing.contains(change.paragraphId)
                ? change.paragraphId : atHome[homes.home(of: change.paragraphId)],
            paragraphs: paragraphs, homes: homes)
        guard log.reshapes(accept) else { return plain }
        let root = homes.original(of: change.paragraphId)
        let here = place[root]
        if let here, SuggestionSplice.readsAs(text(here), change.next) { return plain }

        let written = log.pieces(of: accept), first = log.firstAccept(of: accept)
        if written == [[]] {
            guard let (at, last) = emptiedPlace(root) else { return plain }
            if let prior = change.prior, let back = putBack(prior, around: at, since: first, except: serving) {
                return .paragraph(id: sequence[back], text: prior)
            }
            var order = sequence
            order.insert(root, at: at)
            return .paragraphs(.init(paragraphId: root, returns: true, prior: last, takenOut: [], order: order))
        }

        let splits = written.filter { $0.count > 1 }
        /// The accepted paragraph, or one made since.
        func ours(_ i: Int) -> Bool { sequence.indices.contains(i) && (i == here || made(i, after: first)) }
        var runs: [(range: Range<Int>, pieces: [String])] = []
        for pieces in splits {
            // It holds the accepted paragraph where that is on the page.
            let starts = here.map { here in pieces.indices.filter { pieces[$0] == word(here) }.map { here - $0 } }
                ?? candidates[pieces[0]] ?? []
            for start in starts where pieces.indices.allSatisfy({ ours(start + $0) && word(start + $0) == pieces[$0] }) {
                runs.append((start..<(start + pieces.count), pieces))
            }
        }
        if runs.count == 1, let run = runs.first,
           ![run.range.lowerBound - 1, run.range.upperBound].contains(where: { ours($0) && run.pieces.contains(word($0)) }) {
            let id = here.map { sequence[$0] } ?? root
            var order = sequence
            order.replaceSubrange(run.range, with: [id])
            return .paragraphs(.init(
                paragraphId: id, returns: here == nil,
                prior: here.map(text) ?? log.newestText(of: homes.names(of: root)) ?? change.next,
                takenOut: sequence[run.range].filter { $0 != id }, order: order))
        }
        if case .reshaped = plain { return plain }
        let stands = splits.joined().contains { (candidates[$0] ?? []).contains { $0 != here && ours($0) } }
            || here.map { ours($0 - 1) || ours($0 + 1) } ?? false
        return stands ? .reshaped(.changed) : plain
    }

    /// Where the emptied paragraph `root`, off the page, would return, and
    /// its last words; nil where it stands, was joined away, or had words
    /// typed in it since.
    private func emptiedPlace(_ root: String) -> (at: Int, last: String)? {
        guard place[root] == nil, homes.cause(of: root) != .joined,
              let last = log.newestText(of: homes.names(of: root)), Deriver.visibleText(last).isEmpty,
              let at = placeToReturn(root) else { return nil }
        return (at, last)
    }

    /// The paragraph reading as `prior` among those made since `first` that
    /// stand where the emptied one would return.
    private func putBack(_ prior: String, around at: Int, since first: String, except: Set<Int>) -> Int? {
        let want = Deriver.visibleText(prior)
        func isIt(_ i: Int) -> Bool { word(i) == want && !except.contains(i) }
        var i = at - 1
        while i >= 0, made(i, after: first) { if isIt(i) { return i }; i -= 1 }
        i = at
        while i < sequence.count, made(i, after: first) { if isIt(i) { return i }; i += 1 }
        return nil
    }

    /// **The paragraphs put back by hand that already serve a note** whose
    /// Revert found its words there and wrote none (its own paragraph is
    /// still off the page), each read as that Revert
    /// read it, in the order they were pressed: another note emptied of the
    /// same words brings its own paragraph back.
    private lazy var serving: Set<Int> = {
        var taken: Set<Int> = []
        for accept in log.reverted where log.pieces(of: accept) == [[]] {
            guard let change = accept.changes.first, let prior = change.prior,
                  let (at, _) = emptiedPlace(homes.original(of: change.paragraphId)),
                  let back = putBack(prior, around: at, since: log.firstAccept(of: accept), except: taken) else { continue }
            taken.insert(back)
        }
        return taken
    }()

    /// **An emptied paragraph's old place on the page**: after the nearest
    /// paragraph that stood before it and still stands (its halves with it),
    /// else before the nearest that stood after it, read off the newest order
    /// in the log that names it. First where it was first, or where the page
    /// is empty. Nil when the log names it in no order, or nothing that stood
    /// beside it is left.
    private func placeToReturn(_ root: String) -> Int? {
        guard let old = log.newestOrder(naming: homes.names(of: root)) else { return nil }
        guard old.at > 0, !sequence.isEmpty else { return 0 }
        if let before = old.order[..<old.at].last(where: { place[homes.home(of: $0)] != nil }),
           var at = place[homes.home(of: before)] {
            let halves = Set(homes.splitHalves(of: before))
            while at + 1 < sequence.count, halves.contains(homes.original(of: sequence[at + 1])) { at += 1 }
            return at + 1
        }
        return old.order[(old.at + 1)...].lazy.compactMap { self.place[self.homes.home(of: $0)] }.first
    }

    /// The words these answers depend on: `RevertWatch`.
    public func watch() -> RevertWatch {
        var telling: Set<String> = [], watched = Set(candidates.values.joined())
        for accept in log.accepts.values where log.reshapes(accept) {
            guard let change = accept.changes.first else { continue }
            telling.formUnion(log.pieces(of: accept).joined())
            telling.insert(Deriver.visibleText(change.next))
            telling.insert(Deriver.visibleText(change.prior ?? ""))
            if let here = place[homes.original(of: change.paragraphId)] { watched.insert(here) }
        }
        return RevertWatch(telling: telling, texts: Dictionary(
            watched.map { (sequence[$0], text($0)) }, uniquingKeysWith: { a, _ in a }))
    }
}

/// **The words a page's Revert answers depend on** beside its order: of the
/// paragraphs an accept made or could have made, which read as a piece, a
/// suggestion or what it replaced. A keystroke anywhere else, or one that
/// leaves a paragraph reading as none of them, changes no answer.
public struct RevertWatch {
    private let telling: Set<String>
    private var texts: [String: String]

    init(telling: Set<String>, texts: [String: String]) { (self.telling, self.texts) = (telling, texts) }

    /// Whether the answers still hold over `paragraphs`, the page's order
    /// unchanged; `read` counts the paragraphs it had to read again.
    public mutating func holds(over paragraphs: [String: String], read: inout Int) -> Bool {
        func tells(_ text: String) -> String? {
            let words = Deriver.visibleText(text)
            return telling.contains(words) ? words : nil
        }
        for (id, was) in texts {
            let now = paragraphs[id] ?? ""
            if now == was { continue }
            read += 1
            guard tells(now) == tells(was) else { return false }
            texts[id] = now
        }
        return true
    }
}
