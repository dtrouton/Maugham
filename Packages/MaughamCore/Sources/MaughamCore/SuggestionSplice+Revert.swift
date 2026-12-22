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
        /// (`ParagraphMembership`'s two arrangements). Each removal is
        /// witnessed by the change its reader held (`witness`, by original
        /// id), so another device's unseen words there come back (RULING-68); an unmatched copy's is
        /// that id alone (`Op.Removal.isExact`). Nil where a paragraph to
        /// take out has no change to witness: nothing is written.
        public func line(
            _ op: Op, base: [String], homes: ParagraphHomes, unmatchedCopies: Set<String>,
            witness: (String) -> String?
        ) -> Op? {
            var removed: [Op.Removal] = []
            for id in takenOut {
                let original = homes.original(of: id)
                guard let seen = witness(original) else { return nil }
                removed.append(Op.Removal(paragraphId: original, witness: seen, exact: unmatchedCopies.contains(original)))
            }
            return op.withSequence(order).markedStepTwo(
                removed: removed, restored: returns ? [paragraphId] : [], arrangedFrom: base)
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
    /// inside its paragraph. Each distinct reading, visible text.
    private static func pieces(of next: String) -> [[String]] {
        let prose = ParagraphParser.parse(next).map { Deriver.visibleText($0.text) }
        let held = ParagraphParser.parse(next, preservesHeldBlankLines: true).map { Deriver.visibleText($0.text) }
        return prose == held ? [prose] : [prose, held]
    }

    /// Whether `accept` wrote more than one paragraph, so where its Revert
    /// writes depends on the page's words as well as its order.
    public static func splitsItsParagraph(_ accept: Op) -> Bool {
        accept.changes.first.map { ParagraphParser.parse($0.next).count > 1 } ?? false
    }

    /// **`revertTarget` where the accept split its paragraph or emptied it**;
    /// `plain` is the answer read off the accepted paragraph alone, and
    /// stands wherever that paragraph still holds the accept whole.
    ///
    /// - **Split.** The pieces standing side by side, each reading as the
    ///   accept wrote it, are the accept's: the accepted paragraph among them
    ///   (or off the page, its words having gone to a new id), the rest ids
    ///   no line at or before the accept gave text. Exactly one such run, and
    ///   no further copy of a piece beside it (two devices that each split
    ///   the paragraph): written. Otherwise a piece was changed, joined, cut,
    ///   moved apart or deleted, and one still stands: `.changed`, or the
    ///   reason `plain` knows.
    /// - **Emptied.** The paragraph is off the page and its latest words are
    ///   none: it comes back in its old place (`orderBringingBack`). Where
    ///   the writer had put words in it since, or its old place cannot be
    ///   known, `plain` stands.
    static func reshapedByItsAccept(
        _ change: Op.ParagraphChange, acceptedBy accept: Op, plain: RevertTarget,
        sequence: [String], paragraphs: [String: String], homes: ParagraphHomes, ops: [Op]
    ) -> RevertTarget {
        let root = homes.original(of: change.paragraphId)
        let here = sequence.firstIndex(of: change.paragraphId)
            ?? sequence.firstIndex { homes.original(of: $0) == root }
        let text = here.map { paragraphs[sequence[$0]] ?? "" }
        if let text, readsAs(text, change.next) { return plain }

        let written = pieces(of: change.next)
        if written == [[]] {
            guard here == nil, homes.cause(of: root) != .joined,
                  let last = newestText(of: root, homes: homes, in: ops), Deriver.visibleText(last).isEmpty,
                  let order = orderBringingBack(root, to: sequence, homes: homes, ops: ops) else { return plain }
            return .paragraphs(RevertRewrite(paragraphId: root, returns: true, prior: last, takenOut: [], order: order))
        }
        let splits = written.filter { $0.count > 1 }
        guard !splits.isEmpty, text.map({ ParagraphParser.parse($0).count < 2 }) ?? true else { return plain }

        var older: Set<String> = []
        for op in ops where op.opId <= accept.opId && Deriver.appliesToManuscript(op.kind) {
            for c in op.changes { older.insert(homes.original(of: c.paragraphId)) }
        }
        let words = sequence.map { Deriver.visibleText(paragraphs[$0] ?? "") }
        /// The accepted paragraph, or one made since.
        let since = sequence.indices.map { $0 == here || !older.contains(homes.original(of: sequence[$0])) }
        var runs: [(range: Range<Int>, pieces: [String])] = []
        for made in splits where made.count <= sequence.count {
            for start in 0...(sequence.count - made.count) {
                let range = start..<(start + made.count)
                if Array(words[range]) == made, since[range].allSatisfy({ $0 }), here.map(range.contains) ?? true {
                    runs.append((range, made))
                }
            }
        }
        if runs.count == 1, let run = runs.first,
           ![run.range.lowerBound - 1, run.range.upperBound].contains(where: {
               sequence.indices.contains($0) && since[$0] && run.pieces.contains(words[$0])
           }) {
            let id = here.map { sequence[$0] } ?? root
            var order = sequence
            order.replaceSubrange(run.range, with: [id])
            return .paragraphs(RevertRewrite(
                paragraphId: id, returns: here == nil,
                prior: text ?? newestText(of: root, homes: homes, in: ops) ?? change.next,
                takenOut: sequence[run.range].filter { $0 != id }, order: order))
        }
        if case .reshaped = plain { return plain }
        let stillStands = sequence.indices.contains { i in
            i != here && since[i] && (splits.contains { $0.contains(words[i]) } || here.map { abs($0 - i) == 1 } ?? false)
        }
        return stillStands ? .reshaped(.changed) : plain
    }

    /// The newest text the log gave `root` under any of its ids.
    private static func newestText(of root: String, homes: ParagraphHomes, in ops: [Op]) -> String? {
        Deriver.newestText(of: homes.names(of: root), in: ops)
    }

    /// **The page with an emptied paragraph back in its old place**: after
    /// the nearest paragraph that stood before it and still stands (its
    /// halves with it), else before the nearest that stood after it, read
    /// off the newest order in the log that names it. First where it was
    /// first, or where the page is empty. Nil when the log names it in no
    /// order, or nothing that stood beside it is left.
    private static func orderBringingBack(
        _ root: String, to sequence: [String], homes: ParagraphHomes, ops: [Op]
    ) -> [String]? {
        func names(_ order: [String]) -> Int? { order.firstIndex { homes.original(of: $0) == root } }
        var newest: (opId: String, order: [String], at: Int)?
        for op in ops where Deriver.appliesToManuscript(op.kind) && newest.map({ op.opId > $0.opId }) ?? true {
            if let order = op.sequence, let at = names(order) {
                newest = (op.opId, order, at)
            } else if (op.removed ?? []).contains(where: { homes.original(of: $0.paragraphId) == root }),
                      let order = op.arrangedFrom, let at = names(order) {
                newest = (op.opId, order, at)
            }
        }
        guard let old = newest else { return nil }
        var order = sequence
        guard old.at > 0, !sequence.isEmpty else {
            order.insert(root, at: 0)
            return order
        }
        let place = Dictionary(sequence.enumerated().map { (homes.original(of: $1), $0) }, uniquingKeysWith: { a, _ in a })
        if let before = old.order[..<old.at].last(where: { place[homes.home(of: $0)] != nil }),
           var at = place[homes.home(of: before)] {
            let halves = Set(homes.splitHalves(of: before))
            while at + 1 < sequence.count, halves.contains(homes.original(of: sequence[at + 1])) { at += 1 }
            order.insert(root, at: at + 1)
            return order
        }
        if let at = old.order[(old.at + 1)...].lazy.compactMap({ place[homes.home(of: $0)] }).first {
            order.insert(root, at: at)
            return order
        }
        return nil
    }
}
