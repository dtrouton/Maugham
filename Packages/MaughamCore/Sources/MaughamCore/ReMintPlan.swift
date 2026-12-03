import Foundation

/// **Every re-mint's alignment, decided once, before the fold** (step 2 of
/// issue #162; plan Task 3, fix round 2's ruling). A re-mint is a later
/// `.bootstrap`: a Mac opened the chapter from a copy of the `.md` before the
/// history arrived and minted fresh ids for text that already exists.
///
/// Over the whole handed log (any line, old or step-2, sorted anywhere):
/// 1. Each re-mint's COPY IDS are the ids it minted: a step-2 re-mint's
///    `created`, every id an old re-mint gives text (the first re-mint to
///    claim an id has it).
/// 2. Each id's visible texts, kept only where some re-mint holds that text.
/// 3. In opId order, each re-mint's copy paragraphs align against the
///    CANDIDATE ROOTS: every id that is not a copy id of this or a later
///    re-mint (removed paragraphs too, so a stale copy of a deleted scene
///    aliases onto it and stays deleted), plus earlier re-mints' unmatched
///    copy ids. A root's texts are those of every id that resolves to it
///    through the aliases decided so far. A copy paragraph under an id the
///    re-mint did not mint (an original's own id) is that original when the
///    original ever had its words.
/// 4. The alignment (`align`): anchors on texts unique on both sides, the
///    longest increasing run of them; inside each gap between anchors an
///    exact LCS when the gap is small, else an in-order greedy match by
///    text; then any copy paragraph left over matches a candidate left over
///    when their text is unique among the leftovers on both sides, wherever
///    it sits (a paragraph rearranged after the copy still aliases); and a
///    matched pair carries its untaken neighbours whose texts agree.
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
        var targets: Set<String> = []
        var mintedBy: [String: Int] = [:]
        for i in sortedOps.indices where isReMint[i] && applies[i] {
            let op = sortedOps[i]
            let r = copies.count
            let copy = Self.copy(of: op).map { (id: $0.id, visible: Deriver.visibleText($0.text)) }
            copies.append(copy)
            for item in copy { targets.insert(item.visible) }
            let mints = op.orderRule != nil ? (op.created ?? []) : copy.map(\.id)
            for id in mints where mintedBy[id] == nil { mintedBy[id] = r }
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
        sortedOps.withUnsafeBufferPointer { ops in
            for i in ops.indices {
                if isReMint[i] {
                    if applies[i] { orderAt.append(current) }
                    continue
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
                } else {
                    // An original's own id: that original, when it ever had the words.
                    let root = resolve(item.id)
                    if texts(of: root).contains(item.visible) {
                        skip.insert(item.id)
                        usedRoots.insert(root)
                    }
                }
            }

            var candidates: [String] = []
            var seen = usedRoots
            var considered = 0
            func consider(_ id: String) {
                considered += 1
                if let m = mintedBy[id], m >= r { return }
                let root = resolve(id)
                if let m = mintedBy[root], m >= r { return }
                if seen.insert(root).inserted { candidates.append(root) }
            }
            for id in orderAt[r] { consider(id) }
            for id in appearance { consider(id) }
            for id in earlierUnmatched { consider(id) }
            cost?.alignSetup += considered
            cost?.alignSize += aligning.count + considered

            let matches = Self.align(copy: aligning.map(\.visible), candidates: candidates.map(texts(of:)),
                                     cost: cost)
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

    // MARK: - The alignment

    /// Pairs (copy index, candidate index), increasing in both, where the
    /// candidate ever had the copy paragraph's visible text. See the type's
    /// doc, step 4. Deterministic: every tie breaks by position.
    static func align(copy: [String], candidates: [Set<String>], cost: DeriveCost?) -> [(Int, Int)] {
        let n = copy.count, m = candidates.count
        guard n > 0, m > 0 else { return [] }
        var copyCount: [String: Int] = [:]
        for v in copy { copyCount[v, default: 0] += 1 }
        // Text → the candidates that ever had it, in order.
        var holders: [String: [Int]] = [:]
        for (j, texts) in candidates.enumerated() {
            for v in texts where copyCount[v] != nil { holders[v, default: []].append(j) }
            cost?.alignSteps += 1 + texts.count
        }
        func holds(_ j: Int, _ v: String) -> Bool { candidates[j].contains(v) }

        var matchOfCopy = [Int](repeating: -1, count: n)
        var taken = [Bool](repeating: false, count: m)
        func pair(_ i: Int, _ j: Int) { matchOfCopy[i] = j; taken[j] = true }

        // Anchors: texts unique on both sides; keep their longest run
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

        // The gaps between anchors.
        let bounds = [(i: -1, j: -1)] + run + [(i: n, j: m)]
        for g in 0..<(bounds.count - 1) {
            let i0 = bounds[g].i + 1, i1 = bounds[g + 1].i
            let j0 = bounds[g].j + 1, j1 = bounds[g + 1].j
            guard i0 < i1, j0 < j1 else { continue }
            let gn = i1 - i0, gm = j1 - j0
            if gn * gm <= gapBudget {
                // Exact LCS, suffix table; the walk takes the earliest pair.
                let width = gm + 1
                var table = [Int32](repeating: 0, count: (gn + 1) * width)
                for i in stride(from: gn - 1, through: 0, by: -1) {
                    for j in stride(from: gm - 1, through: 0, by: -1) {
                        table[i * width + j] = holds(j0 + j, copy[i0 + i])
                            ? table[(i + 1) * width + j + 1] + 1
                            : max(table[(i + 1) * width + j], table[i * width + j + 1])
                    }
                }
                cost?.alignSteps += gn * gm
                var i = 0, j = 0
                while i < gn && j < gm && table[i * width + j] > 0 {
                    cost?.alignSteps += 1
                    if holds(j0 + j, copy[i0 + i]) && table[i * width + j] == table[(i + 1) * width + j + 1] + 1 {
                        pair(i0 + i, j0 + j)
                        i += 1; j += 1
                    } else if table[i * width + j + 1] == table[i * width + j] {
                        j += 1
                    } else {
                        i += 1
                    }
                }
            } else {
                // Greedy in order: each copy paragraph takes the first
                // holder of its text after the last one taken.
                var last = j0 - 1
                for i in i0..<i1 {
                    guard let h = holders[copy[i]] else { continue }
                    var lo = 0, hi = h.count
                    while lo < hi {
                        let mid = (lo + hi) / 2
                        if h[mid] <= last { lo = mid + 1 } else { hi = mid }
                        cost?.alignSteps += 1
                    }
                    if lo < h.count, h[lo] < j1 {
                        pair(i, h[lo])
                        last = h[lo]
                    }
                }
            }
        }

        // Leftovers: a text unique among the unmatched on both sides matches,
        // wherever the two sit.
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

        // Neighbours: a matched pair (i, j) carries its untaken neighbours
        // with it, (i+1, j+1) and (i-1, j-1), when their texts agree;
        // repeated until nothing changes. A cut or moved scene's `CUT TO:`
        // follows its unique slugline and action to their root instead of
        // staying a stray (several untaken holders defeat the pass above).
        // Each pair enters the worklist once: O(n).
        var work: [(i: Int, j: Int)] = []
        for i in 0..<n where matchOfCopy[i] >= 0 { work.append((i, matchOfCopy[i])) }
        var w = 0
        while w < work.count {
            let (i, j) = work[w]
            w += 1
            for (ni, nj) in [(i + 1, j + 1), (i - 1, j - 1)] {
                cost?.alignSteps += 1
                guard ni >= 0, ni < n, nj >= 0, nj < m, matchOfCopy[ni] < 0, !taken[nj],
                      holds(nj, copy[ni]) else { continue }
                pair(ni, nj)
                work.append((ni, nj))
            }
        }

        var out: [(Int, Int)] = []
        for i in 0..<n where matchOfCopy[i] >= 0 { out.append((i, matchOfCopy[i])) }
        return out
    }
}
