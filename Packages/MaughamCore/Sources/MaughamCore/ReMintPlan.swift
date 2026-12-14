import Foundation

/// **Every re-mint's alignment, decided once, before the fold** (step 2 of
/// issue #162; plan Task 3, fix round 2's ruling). A re-mint is a later
/// `.bootstrap`: a Mac opened the chapter from a copy of the `.md` before the
/// history arrived and minted fresh ids for text that already exists.
///
/// Over the whole handed log (any line, old or step-2, sorted anywhere):
/// 1. Each re-mint's COPY IDS are the ids it minted: a step-2 re-mint's
///    `created` less any id named before it (the first bootstrap, an
///    earlier step-2 line's `created`, an earlier old line's order, an
///    earlier re-mint's copy): such an id is a REUSED anchor, the original's
///    own, and never applies its text at its line (final review F2(a)). An id
///    the re-mint vouches for (`Op.vouched`, plan 2a Task 5) is reused whether
///    or not anything named it before (the root's creation may not have
///    arrived); its words are folded where its witness sorts (`VouchedWords`).
///    An old re-mint's
///    copy ids are every id it gives text (the first re-mint to claim an id
///    has it).
/// 2. Each id's visible texts, kept only where some re-mint holds that text.
/// 3. In opId order, each re-mint's copy paragraphs align against the
///    CANDIDATE ROOTS: the order standing at the re-mint, with every other
///    root that is not a copy id of this or a later re-mint (removed
///    paragraphs too, so a stale copy of a deleted scene aliases onto it and
///    stays deleted) placed after its first-appearance predecessor, then
///    earlier re-mints' unmatched copy ids. A root's texts are those of every
///    id that resolves to it through the aliases decided so far. A copy
///    paragraph under an id the re-mint did not mint (an original's own id)
///    is that original when the original ever had its words.
/// 4. The alignment, by the rule the re-mint was written under. Under
///    `Op.wordsOnlyReMintRule` and later (RULING-72), `alignByWords`: a copy
///    paragraph pairs with an original only when the original ever showed
///    its words, and twins pair in order only when both sides hold the same
///    number of them, counted per stretch between unique anchors (R-H). Under an older rule (or none), `align`, the alignment
///    the re-mint was derived with, untouched (plan 5, R-B): anchors on texts
///    unique on both sides, the longest increasing run of them; leftover
///    unique matches; the neighbour extension; the gaps between matched
///    neighbours (exact LCS when small, else greedy in order); leftovers and
///    the extension again; last, unflushed text paired by position where
///    that is unambiguous. A log may hold re-mints of both kinds.
///
/// The fold then reads every line through the final aliases. The answer is a
/// function of the sorted log alone: arrival order, a later delete and undo,
/// or a rebase cannot re-align anything.
struct ReMintPlan {
    /// Copy id → the root it aliases.
    private(set) var alias: [String: String] = [:]
    /// Per re-mint, in fold order: ids whose bootstrap text is not applied.
    private(set) var skipText: [Set<String>] = []
    /// Per re-mint: the ids it minted.
    private(set) var minted: [Set<String>] = []
    /// One visible text per non-re-mint manuscript change, in fold order,
    /// for the fold to reuse.
    private(set) var visible: [String] = []

    /// A gap between anchors gets an exact LCS when copy × candidates in it
    /// is at most this; a larger one is matched greedily in order. It also
    /// bounds the LCS's cells by 64 per paragraph in the gap.
    static let gapBudget = 4096

    /// A re-mint's paragraphs as written: its order first, then any other id
    /// it gives text in change order; each id's last text.
    static func copy(of op: Op) -> [(id: String, text: String)] {
        var text: [String: String] = [:]
        var byChanges: [String] = []
        for c in op.changes where text.updateValue(c.next, forKey: c.paragraphId) == nil {
            byChanges.append(c.paragraphId)
        }
        var out: [(id: String, text: String)] = []
        var seen: Set<String> = []
        for id in op.sequence ?? [] where text[id] != nil && seen.insert(id).inserted { out.append((id, text[id]!)) }
        for id in byChanges where seen.insert(id).inserted { out.append((id, text[id]!)) }
        return out
    }

    init(sortedOps: [Op], applies: [Bool], isReMint: [Bool], cost: DeriveCost?) {
        // The re-mints, their copies, and who minted what.
        var copies: [[(id: String, visible: String)]] = []
        // Per re-mint: written under the words-only rule.
        var byWords: [Bool] = []
        var targets: Set<String> = []
        var mintedBy: [String: Int] = [:]
        // A step-2 re-mint marks every id it writes `created`, an anchor it
        // reused from an older `.md` too (Bootstrap). Such an id was named
        // before the re-mint — by the first bootstrap, an earlier step-2
        // line's `created`, an earlier old line's order, or an earlier
        // re-mint's copy — so it is the original's own, never a copy (final
        // review F2(a), items 12 and 18): it can never alias onto another
        // root with the same text (two `* * *` merged into one) nor apply
        // the snapshot's words over the original's. A FRESH copy id typed
        // under before its re-mint sorts (clock skew) is named only by a
        // change, or a step-2 Mac's order, which do not count: it still
        // aliases (the I3 skew fix). Old re-mints keep today's rule.
        var reused: [Set<String>] = []
        var namedBefore: Set<String> = []
        var firstBootstrapSeen = false
        for i in sortedOps.indices {
            let op = sortedOps[i]
            if isReMint[i] && applies[i] {
                let r = copies.count
                let copy = Self.copy(of: op).map { (id: $0.id, visible: Deriver.visibleText($0.text)) }
                copies.append(copy)
                byWords.append((op.orderRule ?? 0) >= Op.wordsOnlyReMintRule)
                for item in copy { targets.insert(item.visible) }
                var reusedHere: Set<String> = []
                var mints: [String]
                if op.orderRule != nil {
                    // A vouched id is the original's own even where its
                    // root's creation has not arrived: never a mint, so never
                    // aligned onto a look-alike nor said "may appear twice".
                    let vouched = VouchedWords.ids(of: op)
                    mints = []
                    for id in op.created ?? [] {
                        if namedBefore.contains(id) || vouched.contains(id) { reusedHere.insert(id) } else { mints.append(id) }
                    }
                    namedBefore.formUnion(vouched)
                } else {
                    mints = copy.map(\.id)
                }
                for id in mints where mintedBy[id] == nil { mintedBy[id] = r }
                namedBefore.formUnion(mints)
                reused.append(reusedHere)
                continue
            }
            if op.kind == .bootstrap, !isReMint[i], !firstBootstrapSeen {
                firstBootstrapSeen = true
                for c in op.changes { namedBefore.insert(c.paragraphId) }
                namedBefore.formUnion(op.sequence ?? [])
            }
            if op.orderRule != nil {
                namedBefore.formUnion(op.created ?? [])
            } else if let s = op.sequence {
                namedBefore.formUnion(s)
            }
        }
        var targetLength = [Bool](repeating: false, count: (targets.map(\.utf8.count).max() ?? -1) + 1)
        for t in targets { targetLength[t.utf8.count] = true }

        // One pass: every id's texts (as written), first appearances, and
        // the counted order standing at each re-mint.
        var index: [String: Set<String>] = [:]
        var appearance: [String] = []
        var appeared: Set<String> = []
        var orderAt: [[String]] = []
        var current: [String] = []
        var visible: [String] = []
        // Per words-only re-mint: the ids a removal before it names and no
        // later restore before it brings back (ruling R-I: a repeated line
        // pairs only with an original still standing). By id, as written;
        // resolved through the aliases at the re-mint's turn. A removal whose
        // witness does not cover the paragraph counts here too: the copy then
        // stays unmatched and says so, never the other way round.
        var removedAt: [Set<String>] = []
        var removedNow: Set<String> = []
        // Exact removals (Remove This One), kept apart: one names its id
        // only, so a copy since aliased does not count its original removed.
        var exactRemovedAt: [Set<String>] = []
        var exactRemovedNow: Set<String> = []
        sortedOps.withUnsafeBufferPointer { ops in
            for i in ops.indices {
                if isReMint[i] {
                    if applies[i] {
                        orderAt.append(current)
                        removedAt.append(removedNow)
                        exactRemovedAt.append(exactRemovedNow)
                    }
                    continue
                }
                if applies[i], ops[i].orderRule != nil {
                    for x in ops[i].removed ?? [] {
                        if x.isExact { exactRemovedNow.insert(x.paragraphId) } else { removedNow.insert(x.paragraphId) }
                    }
                    for x in ops[i].restored ?? [] { removedNow.remove(x); exactRemovedNow.remove(x) }
                }
                if applies[i] {
                    for c in ops[i].changes {
                        let v = Deriver.visibleText(c.next)
                        visible.append(v)
                        let n = v.utf8.count
                        if n < targetLength.count, targetLength[n] {
                            cost?.indexProbes += 1
                            if targets.contains(v) { index[c.paragraphId, default: []].insert(v) }
                        }
                        if appeared.insert(c.paragraphId).inserted { appearance.append(c.paragraphId) }
                    }
                }
                if let s = ops[i].sequence, !(ops[i].kind == .bootstrap && s.isEmpty) { current = s }
            }
        }
        self.visible = visible

        // Align each re-mint in turn.
        var aliasesOf: [String: [String]] = [:]
        var unmatchedText: [String: String] = [:]
        var earlierUnmatched: [String] = []
        for r in copies.indices {
            let copy = copies[r]
            cost?.copyParagraphs += copy.count
            var skip: Set<String> = []
            var usedRoots: Set<String> = []
            func resolve(_ id: String) -> String { alias[id] ?? id }
            func texts(of root: String) -> Set<String> {
                var all = index[root] ?? []
                if let v = unmatchedText[root] { all.insert(v) }
                for a in aliasesOf[root] ?? [] {
                    all.formUnion(index[a] ?? [])
                    if let v = unmatchedText[a] { all.insert(v) }
                }
                cost?.alignSetup += 1 + all.count
                return all
            }

            var aligning: [(id: String, visible: String)] = []
            for item in copy {
                if mintedBy[item.id] == r {
                    aligning.append(item)
                } else if reused[r].contains(item.id) {
                    // A reused anchor: the original's own, its words not
                    // applied here, whatever they were (a vouched one's are
                    // folded where its witness sorts: `VouchedWords`).
                    skip.insert(item.id)
                    usedRoots.insert(resolve(item.id))
                } else {
                    // An original's own id: that original, when it ever had the words.
                    let root = resolve(item.id)
                    if texts(of: root).contains(item.visible) {
                        skip.insert(item.id)
                        usedRoots.insert(root)
                    }
                }
            }

            // The candidates: the order standing at the re-mint, with every
            // other root (removed, or never named by a counted order) placed
            // right after the paragraph that preceded it in first-appearance
            // order, where it stood (final review F2: a scene cut before the
            // re-mint sorted sits between its neighbours, not at the end);
            // then earlier re-mints' unmatched copy ids.
            var considered = 0
            func admissible(_ id: String) -> String? {
                considered += 1
                if let m = mintedBy[id], m >= r { return nil }
                let root = resolve(id)
                if let m = mintedBy[root], m >= r { return nil }
                return usedRoots.contains(root) ? nil : root
            }
            var standingRoots: [String] = []
            var isCandidate: Set<String> = []
            for id in orderAt[r] {
                if let root = admissible(id), isCandidate.insert(root).inserted { standingRoots.append(root) }
            }
            var head: [String] = []
            var after: [String: [String]] = [:]
            var previous: String?
            for id in appearance {
                guard let root = admissible(id) else { continue }
                if isCandidate.insert(root).inserted {
                    if let p = previous { after[p, default: []].append(root) } else { head.append(root) }
                }
                previous = root
            }
            // Under the words-only rule, an earlier re-mint's unmatched copy
            // is placed where it stands: after its nearest predecessor in its
            // own re-mint's copy (review m1), not at the end of the list, so
            // it counts in its own stretch and a later re-mint of the same
            // chapter pairs with it rather than showing a third time.
            var placedEarlier: Set<String> = []
            if byWords[r] {
                for q in 0..<r {
                    var prior: String?
                    for item in copies[q] {
                        let root = admissible(item.id)
                        if let root, unmatchedText[item.id] != nil, resolve(item.id) == item.id,
                           isCandidate.insert(root).inserted {
                            if let p = prior { after[p, default: []].append(root) } else { head.append(root) }
                            placedEarlier.insert(root)
                        }
                        if let root, isCandidate.contains(root) { prior = root }
                    }
                }
            }
            var candidates: [String] = []
            var standing: [Bool] = []
            let standingSet = Set(standingRoots)
            var stack: [String] = []
            for first in head + standingRoots {
                stack.append(first)
                while let x = stack.popLast() {
                    candidates.append(x)
                    standing.append(standingSet.contains(x))
                    if let next = after[x] { stack.append(contentsOf: next.reversed()) }
                }
            }
            for id in earlierUnmatched {
                if let root = admissible(id), isCandidate.insert(root).inserted {
                    candidates.append(root)
                    standing.append(false)
                }
            }
            cost?.alignSetup += considered
            cost?.alignSize += aligning.count + considered

            // Standing at the re-mint, for the words-only rule (R-I): in the
            // counted order or an earlier re-mint's placed copy, and not
            // removed before it.
            var standingNow: [Bool] = []
            if byWords[r] {
                let removedRoots = Set(removedAt[r].map(resolve))
                    .union(exactRemovedAt[r].filter { alias[$0] == nil })
                standingNow = candidates.indices.map { j in
                    (standing[j] || placedEarlier.contains(candidates[j]))
                        && !removedRoots.contains(candidates[j])
                }
            }

            let matches = byWords[r]
                ? Self.alignByWords(copy: aligning.map(\.visible), candidates: candidates.map(texts(of:)),
                                    standing: standingNow, cost: cost)
                : Self.align(copy: aligning.map(\.visible), candidates: candidates.map(texts(of:)),
                             standing: standing, cost: cost)
            var matched: Set<Int> = []
            for (i, j) in matches {
                let id = aligning[i].id, root = candidates[j]
                alias[id] = root
                aliasesOf[root, default: []].append(id)
                skip.insert(id)
                matched.insert(i)
            }
            for (i, item) in aligning.enumerated() where !matched.contains(i) {
                unmatchedText[item.id] = item.visible
                earlierUnmatched.append(item.id)
            }
            skipText.append(skip)
            minted.append(Set(aligning.map(\.id)))
        }
    }

    // MARK: - The alignment by words (RULING-72)

    /// Pairs (copy index, candidate index) by words alone, for a re-mint
    /// written under `Op.wordsOnlyReMintRule` or later. A copy paragraph is
    /// the same as an original only when its visible words are one of the
    /// texts that original ever showed (`candidates[j]`, ruling R-C). Never
    /// by position alone: a paragraph whose words no original ever had
    /// (unflushed text included) stays unmatched, a member under its own id
    /// that shows twice and says so (the "may appear twice" note).
    ///
    /// 1. **Unique words.** A text held by exactly one copy paragraph and
    ///    exactly one candidate pairs the two, wherever each sits (in copy
    ///    order; a candidate already taken by an earlier text stays taken).
    ///    Only this step may alias a copy onto an original that is no longer
    ///    standing (a stale copy of a deleted scene's unique words aliases
    ///    onto it and stays deleted).
    /// 2. **Anchors.** Of those pairs, a longest run increasing on both
    ///    sides: the pairs are read in copy order and each replaces the first
    ///    tail whose candidate index is at or above its own (patience); the
    ///    run is read back from the last tail. A unique pair outside the run
    ///    (a paragraph that moved) still aliases; it cuts nothing.
    /// 3. **Stretches** (ruling R-H). The anchors cut both sides into
    ///    stretches: before the first, between consecutive anchors, after the
    ///    last. Within one stretch, each repeated text pairs in order, first
    ///    with first, only when the copy's stretch and the candidates'
    ///    stretch hold the same number of it (unmatched copy paragraphs
    ///    against untaken STANDING candidates that ever held it, ruling R-I);
    ///    otherwise none of that stretch's copies of it pairs. A scene added on one side leaves
    ///    only its own stretch unmatched, not every `CUT TO:` in the chapter.
    /// 4. **Leftovers.** What is still unmatched, over the whole chapter, by
    ///    the same rule, standing candidates only: equal numbers pair in
    ///    order, unequal ones none (so a chapter with no unique paragraph
    ///    still pairs equal twins).
    ///
    /// R-I's reason is keep-never-lose (RULING-68): a deleted scene's
    /// repeated line may come back once, with a note; a live line must never
    /// vanish into a removed root silently. `standing[j]`: candidate j stands
    /// at the re-mint (missing: none does).
    ///
    /// Order, for determinism: groups are taken in the order of their first
    /// copy paragraph (stretch by stretch in step 3); a candidate that ever
    /// held several repeated texts goes to the first group that pairs it,
    /// and is then taken for the rest. Linear in copy + candidates' texts,
    /// plus O(a log a) for a anchors.
    static func alignByWords(
        copy: [String], candidates: [Set<String>], standing: [Bool], cost: DeriveCost?
    ) -> [(Int, Int)] {
        let n = copy.count, m = candidates.count
        guard n > 0, m > 0 else { return [] }
        // Each text's copy paragraphs, in order, and texts in first-copy order.
        var copiesOf: [String: [Int]] = [:]
        var textOrder: [String] = []
        for (i, v) in copy.enumerated() {
            if copiesOf[v] == nil { textOrder.append(v) }
            copiesOf[v, default: []].append(i)
        }
        // Text → the candidates that ever had it, in order.
        var holders: [String: [Int]] = [:]
        for (j, texts) in candidates.enumerated() {
            for v in texts where copiesOf[v] != nil { holders[v, default: []].append(j) }
            cost?.alignSteps += 1 + texts.count
        }
        var matchOfCopy = [Int](repeating: -1, count: n)
        var taken = [Bool](repeating: false, count: m)
        func pair(_ i: Int, _ j: Int) { matchOfCopy[i] = j; taken[j] = true }

        // 1. Unique on both sides.
        var unique: [(i: Int, j: Int)] = []
        for v in textOrder {
            cost?.alignSteps += 1
            guard let c = copiesOf[v], c.count == 1, let h = holders[v], h.count == 1, !taken[h[0]] else { continue }
            pair(c[0], h[0])
            unique.append((c[0], h[0]))
        }
        unique.sort { $0.i < $1.i }

        // 2. The anchors: the longest run increasing in both.
        var tails: [Int] = []
        var previous = [Int](repeating: -1, count: unique.count)
        for (a, u) in unique.enumerated() {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if unique[tails[mid]].j < u.j { lo = mid + 1 } else { hi = mid }
                cost?.alignSteps += 1
            }
            if lo > 0 { previous[a] = tails[lo - 1] }
            if lo == tails.count { tails.append(a) } else { tails[lo] = a }
        }
        var anchors: [(i: Int, j: Int)] = []
        var a = tails.last ?? -1
        while a >= 0 { anchors.append(unique[a]); a = previous[a] }
        anchors.reverse()

        // 3. Stretches: each paragraph's stretch is the number of anchors
        // before it on its own side.
        var copyStretch = [Int](repeating: 0, count: n)
        var candidateStretch = [Int](repeating: 0, count: m)
        var k = 0
        for i in 0..<n {
            while k < anchors.count && anchors[k].i < i { k += 1 }
            copyStretch[i] = k
        }
        k = 0
        for j in 0..<m {
            while k < anchors.count && anchors[k].j < j { k += 1 }
            candidateStretch[j] = k
        }
        cost?.alignSteps += n + m
        struct Group: Hashable { let stretch: Int; let text: String }
        var groupOrder: [Group] = []
        var rowsOf: [Group: [Int]] = [:]
        for i in 0..<n where matchOfCopy[i] < 0 {
            let g = Group(stretch: copyStretch[i], text: copy[i])
            if rowsOf[g] == nil { groupOrder.append(g) }
            rowsOf[g, default: []].append(i)
        }
        var colsOf: [Group: [Int]] = [:]
        for (v, h) in holders {
            for j in h where !taken[j] {
                let g = Group(stretch: candidateStretch[j], text: v)
                if rowsOf[g] != nil { colsOf[g, default: []].append(j) }
            }
            cost?.alignSteps += h.count
        }
        func stands(_ j: Int) -> Bool { j < standing.count && standing[j] }
        func pairEqual(_ rows: [Int], _ allCols: [Int]) {
            let cols = allCols.filter { !taken[$0] && stands($0) }
            cost?.alignSteps += 1 + allCols.count
            guard !rows.isEmpty, rows.count == cols.count else { return }
            for (i, j) in zip(rows, cols) { pair(i, j) }
        }
        for g in groupOrder { pairEqual(rowsOf[g]!, colsOf[g] ?? []) }

        // 4. The leftovers, over the whole chapter.
        for v in textOrder {
            let rows = (copiesOf[v] ?? []).filter { matchOfCopy[$0] < 0 }
            pairEqual(rows, holders[v] ?? [])
        }

        var out: [(Int, Int)] = []
        for i in 0..<n where matchOfCopy[i] >= 0 { out.append((i, matchOfCopy[i])) }
        return out
    }

    // MARK: - The alignment by words and position (order rules before 4)

    /// Pairs (copy index, candidate index) where the candidate ever had the
    /// copy paragraph's visible text — or, last, a small gap paired by
    /// position (phase 6). See the type's doc, step 4. Deterministic: every
    /// tie breaks by position. `standing[j]`: candidate j is in the order
    /// standing at the re-mint (`orderAt`); only those fill phase 6(c)'s
    /// gap (nil: all are).
    ///
    /// The phases (final review F2(b), (c)), adjacency evidence before the
    /// gap's earliest-pair choice, so a repeated text is not handed to the
    /// first holder in a gap while its own copy needed it:
    /// 1. anchors: texts unique on both sides, their longest increasing run;
    /// 2. leftover unique matches: unique among the unmatched on both sides;
    /// 3. the neighbour extension;
    /// 4. the gap fill (exact LCS within `gapBudget`, else greedy in order)
    ///    for each run of unmatched copy paragraphs, between its nearest
    ///    matched copy neighbours' candidates, untaken only; a run whose two
    ///    neighbours' candidates are not increasing is skipped;
    /// 5. leftover unique matches and the extension, once more;
    /// 6. unflushed text (copy paragraphs whose words no candidate ever
    ///    had): across a hole of ≤ 3, an exact hole between matched
    ///    neighbours, or a run of k ≤ 3 facing exactly k untaken candidates
    ///    of the standing order, between its neighbours or at either end,
    ///    pairs by position.
    static func align(
        copy: [String], candidates: [Set<String>], standing: [Bool]? = nil, cost: DeriveCost?
    ) -> [(Int, Int)] {
        let n = copy.count, m = candidates.count
        guard n > 0, m > 0 else { return [] }
        func inOrder(_ j: Int) -> Bool { standing.map { j < $0.count && $0[j] } ?? true }
        var copyCount: [String: Int] = [:]
        for v in copy { copyCount[v, default: 0] += 1 }
        // Text → the candidates that ever had it, in order.
        var holders: [String: [Int]] = [:]
        for (j, texts) in candidates.enumerated() {
            for v in texts where copyCount[v] != nil { holders[v, default: []].append(j) }
            cost?.alignSteps += 1 + texts.count
        }
        func holds(_ j: Int, _ v: String) -> Bool { candidates[j].contains(v) }
        /// No candidate ever had this copy paragraph's words: unflushed text
        /// (phase 6 pairs only these).
        func unheld(_ i: Int) -> Bool { holders[copy[i]] == nil }

        var matchOfCopy = [Int](repeating: -1, count: n)
        var taken = [Bool](repeating: false, count: m)
        var work: [(i: Int, j: Int)] = []
        func pair(_ i: Int, _ j: Int) { matchOfCopy[i] = j; taken[j] = true; work.append((i, j)) }

        // 1. Anchors: texts unique on both sides; keep their longest run
        // increasing in both (patience, O(a log a)).
        var anchors: [(i: Int, j: Int)] = []
        for (i, v) in copy.enumerated() where copyCount[v] == 1 {
            if let h = holders[v], h.count == 1 { anchors.append((i, h[0])) }
        }
        var tails: [Int] = []                 // index into anchors
        var previous = [Int](repeating: -1, count: anchors.count)
        for (a, anchor) in anchors.enumerated() {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if anchors[tails[mid]].j < anchor.j { lo = mid + 1 } else { hi = mid }
                cost?.alignSteps += 1
            }
            if lo > 0 { previous[a] = tails[lo - 1] }
            if lo == tails.count { tails.append(a) } else { tails[lo] = a }
        }
        var run: [(i: Int, j: Int)] = []
        var a = tails.last ?? -1
        while a >= 0 { run.append(anchors[a]); a = previous[a] }
        run.reverse()
        for anchor in run { pair(anchor.i, anchor.j) }

        // 2. Leftovers: a text unique among the unmatched on both sides
        // matches, wherever the two sit.
        func uniqueLeftovers() {
            var leftCopy: [String: Int] = [:]
            for i in 0..<n where matchOfCopy[i] < 0 { leftCopy[copy[i], default: 0] += 1 }
            var leftHolder: [String: [Int]] = [:]
            for (v, c) in leftCopy where c == 1 {
                for j in holders[v] ?? [] where !taken[j] { leftHolder[v, default: []].append(j) }
                cost?.alignSteps += holders[v]?.count ?? 0
            }
            for i in 0..<n where matchOfCopy[i] < 0 {
                cost?.alignSteps += 1
                let v = copy[i]
                guard leftCopy[v] == 1, let h = leftHolder[v], h.count == 1, !taken[h[0]] else { continue }
                pair(i, h[0])
            }
        }

        // 3. Neighbours: a matched pair (i, j) carries its untaken neighbours
        // with it, (i+1, j+1) and (i-1, j-1), when their texts agree;
        // repeated until nothing changes. A cut or moved scene's `CUT TO:`
        // follows its unique slugline and action to their root instead of
        // staying a stray. Each pair enters the worklist once: O(n).
        var w = 0
        func extend() {
            while w < work.count {
                let (i, j) = work[w]
                w += 1
                for (ni, nj) in [(i + 1, j + 1), (i - 1, j - 1)] {
                    cost?.alignSteps += 1
                    guard ni >= 0, ni < n, nj >= 0, nj < m, matchOfCopy[ni] < 0, !taken[nj],
                          holds(nj, copy[ni]) else { continue }
                    pair(ni, nj)
                }
            }
        }
        /// Phase 6's extension across a hole: from each pair, past d ≤ 3
        /// copy paragraphs and candidates that are all unmatched and untaken,
        /// to the next pair whose texts agree. Each pair is tried once.
        var jw = 0
        func extendAcrossHoles() {
            while jw < work.count || w < work.count {
                extend()
                guard jw < work.count else { continue }
                let (i, j) = work[jw]
                jw += 1
                for step in [1, -1] {
                    for d in 1...3 {
                        cost?.alignSteps += 1
                        let ni = i + step * (d + 1), nj = j + step * (d + 1)
                        guard ni >= 0, ni < n, nj >= 0, nj < m else { break }
                        let e = i + step * d, f = j + step * d
                        guard matchOfCopy[e] < 0, !taken[f], unheld(e) else { break }
                        if matchOfCopy[ni] < 0, !taken[nj], holds(nj, copy[ni]) {
                            pair(ni, nj)
                            break
                        }
                    }
                }
            }
        }

        /// Each maximal run of unmatched copy paragraphs, with its nearest
        /// matched neighbours' candidates (-1 / m at an open end), in order.
        func gaps() -> [(i0: Int, i1: Int, j0: Int, j1: Int, open: Bool)] {
            var out: [(i0: Int, i1: Int, j0: Int, j1: Int, open: Bool)] = []
            var i = 0
            while i < n {
                guard matchOfCopy[i] < 0 else { i += 1; continue }
                let i0 = i
                while i < n && matchOfCopy[i] < 0 { i += 1 }
                let before = i0 > 0 ? matchOfCopy[i0 - 1] : -1
                let after = i < n ? matchOfCopy[i] : m
                out.append((i0, i, before, after, i0 == 0 || i == n))
                cost?.alignSteps += i - i0
            }
            return out
        }

        uniqueLeftovers()
        extend()

        // 4. The gaps, each between its neighbours' candidates.
        for gap in gaps() where gap.j0 < gap.j1 {
            let rows = Array(gap.i0..<gap.i1)
            var cols: [Int] = []
            for j in (gap.j0 + 1)..<max(gap.j0 + 1, gap.j1) where !taken[j] { cols.append(j) }
            cost?.alignSteps += gap.j1 - gap.j0
            let gn = rows.count, gm = cols.count
            guard gn > 0, gm > 0 else { continue }
            if gn * gm <= gapBudget {
                // Exact LCS, suffix table; the walk takes the earliest pair.
                let width = gm + 1
                var table = [Int32](repeating: 0, count: (gn + 1) * width)
                for i in stride(from: gn - 1, through: 0, by: -1) {
                    for j in stride(from: gm - 1, through: 0, by: -1) {
                        table[i * width + j] = holds(cols[j], copy[rows[i]])
                            ? table[(i + 1) * width + j + 1] + 1
                            : max(table[(i + 1) * width + j], table[i * width + j + 1])
                    }
                }
                cost?.alignSteps += gn * gm
                var i = 0, j = 0
                while i < gn && j < gm && table[i * width + j] > 0 {
                    cost?.alignSteps += 1
                    if holds(cols[j], copy[rows[i]]) && table[i * width + j] == table[(i + 1) * width + j + 1] + 1 {
                        pair(rows[i], cols[j])
                        i += 1; j += 1
                    } else if table[i * width + j + 1] == table[i * width + j] {
                        j += 1
                    } else {
                        i += 1
                    }
                }
            } else {
                // Greedy in order: each copy paragraph takes the first
                // untaken holder of its text in the gap after the last taken.
                var last = gap.j0
                for i in rows {
                    guard let h = holders[copy[i]] else { continue }
                    var lo = 0, hi = h.count
                    while lo < hi {
                        let mid = (lo + hi) / 2
                        if h[mid] <= last { lo = mid + 1 } else { hi = mid }
                        cost?.alignSteps += 1
                    }
                    while lo < h.count, h[lo] < gap.j1, taken[h[lo]] { lo += 1; cost?.alignSteps += 1 }
                    if lo < h.count, h[lo] < gap.j1 {
                        pair(i, h[lo])
                        last = h[lo]
                    }
                }
            }
        }

        // 5. Once more, over what the gaps left.
        uniqueLeftovers()
        extend()

        // 6. Unflushed text: the re-minting Mac copied a `.md` rendered
        // ahead of its log, so a paragraph being typed (most often the last)
        // has words no line holds yet: a copy paragraph no candidate ever
        // had the words of (`unheld`). Only such paragraphs, and only where
        // position is unambiguous: (a) the extension carries a pair across
        // a hole of at most 3 of them (and as many untaken candidates) to
        // the next pair whose texts agree; (b) a hole of k ≤ 3 between
        // matched neighbours exactly k + 1 candidates apart pairs by
        // position; (c) a gap of k ≤ 3 facing exactly k untaken paragraphs
        // of the standing order, between its neighbours or at either end,
        // pairs by position.
        // Loss-free: an alias only withholds the snapshot's text and routes
        // the copy's later lines to the root, and the snapshot's words are
        // flushed by their own Mac under the root's id.
        extendAcrossHoles()
        for gap in gaps() where !gap.open {
            let k = gap.i1 - gap.i0
            guard k <= 3, gap.j1 - gap.j0 == k + 1, (gap.i0..<gap.i1).allSatisfy(unheld) else { continue }
            cost?.alignSteps += k
            guard ((gap.j0 + 1)..<gap.j1).allSatisfy({ !taken[$0] }) else { continue }
            for (i, j) in zip(gap.i0..<gap.i1, (gap.j0 + 1)..<gap.j1) { pair(i, j) }
        }
        for gap in gaps() {
            let k = gap.i1 - gap.i0
            guard k <= 3, gap.j0 < gap.j1, (gap.i0..<gap.i1).allSatisfy(unheld),
                  gap.j0 < 0 || inOrder(gap.j0), gap.j1 == m || inOrder(gap.j1) else { continue }
            var cols: [Int] = []
            for j in (gap.j0 + 1)..<gap.j1 {
                cost?.alignSteps += 1
                if !taken[j] && inOrder(j) { cols.append(j) }
                if cols.count > k { break }
            }
            guard cols.count == k else { continue }
            for (i, j) in zip(gap.i0..<gap.i1, cols) { pair(i, j) }
        }

        var out: [(Int, Int)] = []
        for i in 0..<n where matchOfCopy[i] >= 0 { out.append((i, matchOfCopy[i])) }
        return out
    }
}
