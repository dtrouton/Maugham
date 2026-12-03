import Foundation

/// **Which paragraphs are in the manuscript, and in what order** — the fold
/// both `Deriver.derive(ops:)` and `deriveWithSequenceFallback(ops:)` run
/// (step 2 of issue #162; spec 2026-12-03-paragraph-order-step2-design.md,
/// "The rule" and "Old lines").
///
/// A log with no step-2 line (`orderRule == nil` everywhere) answers exactly
/// what the deriver always did: the newest order line decides, byte for byte.
/// Once a step-2 line is present:
/// - **Membership (rules 2, 2a).** A paragraph is a member when it has text,
///   its creation is trusted, it is in play, and no removal covers it.
///   - Trusted creation: a handed step-2 line marks it in `created`, or (an id
///     created before step 2) a handed OLD line gave it text. `prior` is
///     never read: it is not a reliable mint marker.
///   - In play: an OLD order line resets play to the ids it names (today's
///     meaning; an old Mac still writes them). A step-2 text change puts its
///     paragraph back in play (T-2, RULING-68). A step-2 order never does:
///     naming a paragraph never brings it back.
///   - Covered (rule 3): some step-2 removal of it, newer by opId than its
///     latest `restored` mark, whose witness change's visible text equals the
///     paragraph's latest visible text (`Deriver.visibleText`). A witness this
///     device was not handed covers nothing (keep, never lose).
/// - **Order (rule 4).** The newest order line arranges the members it names;
///   any other member goes right after its nearest member predecessor in the
///   newest line that names it, applied repeatedly; members no line names go
///   last in first-appearance order.
/// - **Re-mints (plan Task 3; spec call 3).** A later `.bootstrap` keeps
///   first-bootstrap-wins: its order never arranges. Its paragraphs are
///   aligned against the ids that already have text (longest common
///   subsequence; a paragraph matches an id when its visible text equals any
///   visible text that id ever had in the handed log, old lines and step-2
///   lines alike). A matched paragraph is an ALIAS: its bootstrap text is not
///   applied, and every change, removal, restore, creation mark and order
///   name under it means the original. An unmatched one stays a member under
///   its own id; its re-mint's order, at the re-mint's place among the order
///   lines, names it for placement only. No chapter twice.
///
/// The caller sorts by `Deriver.opOrder` and answers `appliesToManuscript`
/// for each op (the one classifier, asked in `Deriver.swift`, tripwire 44).
///
/// Cost (derive is on the load path; `ReMintAliasTests` pins it at most twice
/// the pre-step-2 deriver's): one pass, reading ops in place; per change one
/// dictionary probe and `Deriver.visibleText` (a libc scan on plain text);
/// per order line O(1). Names are
/// read through the aliases only where the result consults them. "Any text
/// an id ever had" is gathered by that same pass; an alignment that a text
/// written later (by opId) would change is caught after the pass and the log
/// folded once more with the whole index (clock skew only). The worst case
/// is a member no order line names: proving it reads every distinct order
/// line once (`resolveOrder`).
struct ParagraphMembership {

    // MARK: - Entry

    static func derive(
        sortedOps: [Op], appliesToManuscript applies: [Bool], isReMint: [Bool],
        step2Log: Bool, synthesizeOrder: Bool
    ) -> Deriver.DerivedState {
        var first = ParagraphMembership(sortedOps: sortedOps, applies: applies, isReMint: isReMint,
                                        step2Log: step2Log, wholeIndex: nil)
        foldAll(&first, sortedOps: sortedOps, applies: applies, isReMint: isReMint)
        if first.alignmentsHoldOverTheWholeLog() { return first.result(synthesizeOrder: synthesizeOrder) }
        var again = ParagraphMembership(sortedOps: sortedOps, applies: applies, isReMint: isReMint,
                                        step2Log: step2Log, wholeIndex: first.index)
        foldAll(&again, sortedOps: sortedOps, applies: applies, isReMint: isReMint)
        return again.result(synthesizeOrder: synthesizeOrder)
    }

    // MARK: - State

    private let sortedOps: [Op]
    private let applies: [Bool]
    /// The log holds a step-2 line: the step-2 rule and the alias fold apply.
    private let step2Log: Bool
    /// The log holds a step-2 line and a re-mint: gather the texts index.
    private let aliasing: Bool
    /// The visible texts re-mints hold: the only texts the index keeps.
    private let targets: Set<String>
    /// `targetLength[n]`: some target is `n` UTF-8 bytes long (a cheap
    /// first test before hashing a change's text).
    private let targetLength: [Bool]
    /// Raw id → visible texts (in `targets`) non-re-mint lines gave it: the
    /// whole log's, on a second fold; else gathered as the fold goes.
    private let wholeIndex: [String: Set<String>]?
    private var index: [String: Set<String>] = [:]
    /// An unmatched re-minted paragraph → its copy's visible text.
    private var reMintIndex: [String: Set<String>] = [:]
    private var reMintRecords: [(copy: [String], copyVisible: [String], originals: [String],
                                 matched: [String: String])] = []
    /// The index took a text after a re-mint had been aligned without it.
    private var indexGrewAfterAReMint = false

    // Paragraphs, by slot. A slot's order is first-appearance order.
    private var slot: [String: Int] = [:]
    private var ids: [String] = []
    private var texts: [String] = []
    private var visibles: [String] = []
    private var latest: [String] = []
    /// Fold position of its newest step-2 text change (-1: none).
    private var step2TextAt: [Int] = []
    /// An old line gave it text (rule 2a's old-creation half).
    private var oldGaveText: [Bool] = []
    /// An old line gave it text before any old order line.
    private var oldTextBeforeAnyOrder: [Bool] = []

    /// The newest counted order line, as written (aliases unread).
    private var sequence: [String] = []
    private var sequenceWasExplicit = false

    private var position = 0
    /// The newest old order line (as written) and its fold position. Play
    /// is read once, in `members()`: re-hashing a whole order on every old
    /// order line would cost an all-old log's load O(ops × paragraphs).
    private var latestOldOrder: [String]?
    private var latestOldOrderAt = -1
    private var markedCreated: Set<String> = []
    /// Each removal, its paragraph read through the aliases known then.
    private var removals: [(opId: String, paragraphId: String, witness: String)] = []
    /// Each paragraph's latest `restored` mark (an opId; folded in order).
    private var latestRestore: [String: String] = [:]
    /// Every order line that counts, oldest first, as written.
    private var arrangements: [[String]] = []

    /// Re-minted id → the original id it aliases.
    private var alias: [String: String] = [:]
    /// A re-mint's order, placing only its unmatched paragraphs, and where it
    /// sits among `arrangements` (between `arrangements[at - 1]` and `[at]`).
    private var placements: [(at: Int, line: [String], places: Set<String>)] = []

    private init(sortedOps: [Op], applies: [Bool], isReMint: [Bool], step2Log: Bool,
                 wholeIndex: [String: Set<String>]?) {
        self.sortedOps = sortedOps
        self.applies = applies
        self.step2Log = step2Log
        self.wholeIndex = wholeIndex
        var targets: Set<String> = []
        if step2Log {
            for i in sortedOps.indices where isReMint[i] && applies[i] {
                for c in sortedOps[i].changes { targets.insert(Deriver.visibleText(c.next)) }
            }
        }
        self.targets = targets
        var targetLength = [Bool](repeating: false, count: (targets.map(\.utf8.count).max() ?? -1) + 1)
        for t in targets { targetLength[t.utf8.count] = true }
        self.targetLength = targetLength
        aliasing = !targets.isEmpty
    }

    /// Reads the ops in place (an op is a large value; derive is on the
    /// load path), from outside the fold so no closure holds `self`.
    private static func foldAll(
        _ membership: inout ParagraphMembership, sortedOps: [Op], applies: [Bool], isReMint: [Bool]
    ) {
        sortedOps.withUnsafeBufferPointer { ops in
            for i in ops.indices {
                membership.fold(ops[i], appliesToManuscript: applies[i], isReMint: isReMint[i])
            }
        }
    }

    // MARK: - The fold

    /// Folds one op. `isReMint` is a later `.bootstrap` (first-bootstrap-wins).
    private mutating func fold(_ op: Op, appliesToManuscript: Bool, isReMint: Bool) {
        guard step2Log else { return foldOld(op, appliesToManuscript: appliesToManuscript, isReMint: isReMint) }
        position += 1
        if isReMint { return foldReMint(op, appliesToManuscript: appliesToManuscript) }
        let step2 = op.orderRule != nil

        if appliesToManuscript {
            for change in op.changes {
                // An alias's slot is its original's: the change lands there.
                let k = foldText(change.next, of: change.paragraphId, at: op.opId)
                if aliasing && wholeIndex == nil { gather(visibles[k], of: change.paragraphId) }
                if step2 {
                    step2TextAt[k] = position
                } else {
                    oldGaveText[k] = true
                    if latestOldOrder == nil { oldTextBeforeAnyOrder[k] = true }
                }
            }
        }

        if step2 {
            if let created = op.created { for pid in created { markedCreated.insert(Self.original(pid, alias)) } }
            if let removed = op.removed {
                for r in removed { removals.append((op.opId, Self.original(r.paragraphId, alias), r.witness)) }
            }
            if let restored = op.restored {
                for pid in restored { latestRestore[Self.original(pid, alias)] = op.opId }
            }
        }

        guard let s = op.sequence else { return }
        // Junk-bootstrap guard: earlier builds wrote a `.bootstrap` with
        // `sequence: []` and `changes: []` when a doc opened against a
        // momentarily-empty `.md`. It orders nothing. A writer deleting every
        // paragraph writes a typing burst, which this guard leaves alone.
        if op.kind == .bootstrap && s.isEmpty { return }
        sequence = s
        sequenceWasExplicit = true
        arrangements.append(s)
        if !step2 {
            latestOldOrder = s
            latestOldOrderAt = position
        }
    }

    /// A log with no step-2 line: exactly the pre-step-2 deriver (a re-mint
    /// keeps its text and loses its order), plus `latestChange`.
    private mutating func foldOld(_ op: Op, appliesToManuscript: Bool, isReMint: Bool) {
        if appliesToManuscript {
            for change in op.changes { _ = foldText(change.next, of: change.paragraphId, at: op.opId) }
        }
        guard let s = op.sequence, !isReMint else { return }
        if op.kind == .bootstrap && s.isEmpty { return }
        sequence = s
        sequenceWasExplicit = true
    }

    /// Applies one text change; answers the paragraph's slot.
    private mutating func foldText(_ next: String, of pid: String, at opId: String) -> Int {
        guard let k = slot[pid] else {
            let k = ids.count
            slot[pid] = k
            ids.append(pid)
            texts.append(next)
            visibles.append(Deriver.visibleText(next))
            latest.append(opId)
            step2TextAt.append(-1)
            oldGaveText.append(false)
            oldTextBeforeAnyOrder.append(false)
            return k
        }
        guard texts[k] != next else { return k }
        texts[k] = next
        let v = Deriver.visibleText(next)
        if visibles[k] != v {
            visibles[k] = v
            latest[k] = opId
        }
        return k
    }

    // MARK: - The alias fold

    /// Keeps `v` in the index under `id` (as written) when a re-mint holds
    /// it. Mutating, as every per-change step is: a debug build copies the
    /// whole fold to call a non-mutating method from a mutating one.
    private mutating func gather(_ v: String, of id: String) {
        let n = v.utf8.count
        guard n < targetLength.count, targetLength[n], targets.contains(v) else { return }
        if index[id, default: []].insert(v).inserted && !reMintRecords.isEmpty {
            indexGrewAfterAReMint = true
        }
    }

    private func original(_ id: String) -> String { Self.original(id, alias) }

    /// Static so the mutating fold can ask without copying itself (debug).
    private static func original(_ id: String, _ alias: [String: String]) -> String {
        alias.isEmpty ? id : (alias[id] ?? id)
    }

    /// An order read through the aliases; a name repeated by the reading
    /// (an alias beside its original) keeps its first place.
    private func originals(_ order: [String]) -> [String] {
        guard !alias.isEmpty else { return order }
        var seen: Set<String> = []
        return order.compactMap { id in
            let o = alias[id] ?? id
            return seen.insert(o).inserted ? o : nil
        }
    }

    /// A re-mint in a step-2 log. Its order never arranges (first-bootstrap-
    /// wins); its paragraphs alias onto the originals they align with.
    private mutating func foldReMint(_ op: Op, appliesToManuscript: Bool) {
        guard appliesToManuscript else { return }
        let step2 = op.orderRule != nil

        // The copy's paragraphs, in its own order, read through earlier aliases.
        var copyText: [String: String] = [:]
        var byChanges: [String] = []
        for c in op.changes {
            let id = original(c.paragraphId)
            if copyText.updateValue(c.next, forKey: id) == nil { byChanges.append(id) }
        }
        var copy: [String] = []
        var inCopy: Set<String> = []
        for id in originals(op.sequence ?? []) where copyText[id] != nil && inCopy.insert(id).inserted {
            copy.append(id)
        }
        for id in byChanges where inCopy.insert(id).inserted { copy.append(id) }

        // The originals: every id with text so far, in the current order,
        // then by first appearance.
        var originals: [String] = []
        var inOriginals: Set<String> = []
        for id in self.originals(sequence) where slot[id] != nil && inOriginals.insert(id).inserted {
            originals.append(id)
        }
        for id in ids where inOriginals.insert(id).inserted { originals.append(id) }

        let copyVisible = copy.map { Deriver.visibleText(copyText[$0]!) }
        let matched = Self.align(copy: copy, copyVisible: copyVisible, originals: originals,
                                 index: wholeIndex ?? index, reMintIndex: reMintIndex, alias: alias)
        reMintRecords.append((copy, copyVisible, originals, matched))
        for (p, o) in matched where p != o {
            alias[p] = o
            slot[p] = slot[o]
        }

        var createdHere: Set<String> = []
        for id in op.created ?? [] { createdHere.insert(original(id)) }
        var places: Set<String> = []
        for (n, id) in copy.enumerated() where matched[id] == nil {
            // A matched paragraph's bootstrap text is never applied: the
            // original's own words, older or newer, stand. The rest stay.
            let isNew = slot[id] == nil
            let k = foldText(copyText[id]!, of: id, at: op.opId)
            reMintIndex[id, default: []].insert(copyVisible[n])
            if step2 {
                if createdHere.contains(id) { markedCreated.insert(id) }
                step2TextAt[k] = position
            } else {
                oldGaveText[k] = true
                if latestOldOrder == nil { oldTextBeforeAnyOrder[k] = true }
            }
            if isNew { places.insert(id) }
        }
        if !places.isEmpty { placements.append((arrangements.count, copy, places)) }
    }

    /// Was every re-mint aligned as the whole log's texts would align it?
    /// The fold gathered the index as it went, so a text an original first
    /// had AFTER a re-mint (by opId: clock skew) was not yet in it. Replays
    /// each alignment, in order, against the whole index.
    private func alignmentsHoldOverTheWholeLog() -> Bool {
        guard aliasing, wholeIndex == nil, indexGrewAfterAReMint else { return true }
        var alias: [String: String] = [:]
        var reMintIndex: [String: Set<String>] = [:]
        for record in reMintRecords {
            let matched = Self.align(copy: record.copy, copyVisible: record.copyVisible,
                                     originals: record.originals, index: index,
                                     reMintIndex: reMintIndex, alias: alias)
            guard matched == record.matched else { return false }
            for (p, o) in matched where p != o { alias[p] = o }
            for (n, id) in record.copy.enumerated() where matched[id] == nil {
                reMintIndex[id, default: []].insert(record.copyVisible[n])
            }
        }
        return true
    }

    /// The longest common subsequence of the copy and the originals, where a
    /// copy paragraph matches an original that ever had its visible text:
    /// under its own id or an alias of it (`index`: non-re-mint lines, keyed
    /// by the id as written; `reMintIndex`: unmatched re-minted paragraphs).
    /// A copy paragraph that reuses an original's id can match only that id.
    /// Ties break by position: of the longest alignments, the one whose
    /// pairs come earliest (by copy position, then original position);
    /// original ids are distinct, so position decides before id.
    /// Answers copy id → original id.
    private static func align(
        copy: [String], copyVisible: [String], originals: [String],
        index: [String: Set<String>], reMintIndex: [String: Set<String>], alias: [String: String]
    ) -> [String: String] {
        let n = copy.count, m = originals.count
        guard n > 0, m > 0 else { return [:] }
        var position: [String: Int] = [:]
        for (j, o) in originals.enumerated() { position[o] = j }
        // Visible text → the originals that ever had it. Both indexes hold
        // only the texts some re-mint holds, so this is small.
        var had: [String: Set<Int>] = [:]
        for source in [index, reMintIndex] {
            for (id, texts) in source {
                guard let j = position[alias[id] ?? id] else { continue }
                for v in texts { had[v, default: []].insert(j) }
            }
        }
        // Candidate originals per copy paragraph (sparse: usually one).
        var candidates: [[Int]] = Array(repeating: [], count: n)
        for (i, id) in copy.enumerated() {
            guard let js = had[copyVisible[i]] else { continue }
            if let j = position[id] {   // a reused id
                if js.contains(j) { candidates[i] = [j] }
            } else {
                candidates[i] = js.sorted()
            }
        }
        guard candidates.contains(where: { !$0.isEmpty }) else { return [:] }

        // The matches are sparse, so the alignment is the longest chain of
        // match pairs increasing in both positions. `chain[p]`: the longest
        // chain starting at pair p (pairs in copy-then-original order).
        var pairs: [(i: Int, j: Int)] = []
        for (i, js) in candidates.enumerated() { for j in js { pairs.append((i, j)) } }
        var chain = [Int](repeating: 1, count: pairs.count)
        for p in pairs.indices.reversed() {
            for q in (p + 1)..<pairs.count
            where pairs[q].i > pairs[p].i && pairs[q].j > pairs[p].j && chain[q] + 1 > chain[p] {
                chain[p] = chain[q] + 1
            }
        }
        // Walk the longest, taking at each step the earliest pair (by copy
        // position, then original position) that still completes it.
        var out: [String: String] = [:]
        var need = chain.max() ?? 0
        var last: (i: Int, j: Int) = (-1, -1)
        for p in pairs.indices where need > 0
            && chain[p] == need && pairs[p].i > last.i && pairs[p].j > last.j {
            out[copy[pairs[p].i]] = originals[pairs[p].j]
            last = pairs[p]
            need -= 1
        }
        return out
    }

    // MARK: - The result

    /// The derived state. `synthesizeOrder` is `deriveWithSequenceFallback`'s:
    /// an old log with no order line orders by first appearance.
    private func result(synthesizeOrder: Bool) -> Deriver.DerivedState {
        var paragraphs: [String: String] = [:]
        var latestChange: [String: String] = [:]
        guard step2Log else {
            let order = sequenceWasExplicit ? sequence : (synthesizeOrder ? ids : [])
            for k in ids.indices { paragraphs[ids[k]] = texts[k] }
            for id in order { if let k = slot[id] { latestChange[id] = latest[k] } }
            return Deriver.DerivedState(paragraphs: paragraphs, sequence: order, latestChange: latestChange)
        }
        let members = self.members()
        for k in ids.indices where members.contains(ids[k]) {
            paragraphs[ids[k]] = texts[k]
            latestChange[ids[k]] = latest[k]
        }
        return Deriver.DerivedState(
            paragraphs: paragraphs, sequence: resolveOrder(of: members), latestChange: latestChange)
    }

    private func members() -> Set<String> {
        let oldOrder = latestOldOrder.map { Set(originals($0)) }
        var covered: Set<String> = []
        for r in removals {
            let pid = original(r.paragraphId)
            if let restore = latestRestore[pid], r.opId <= restore { continue }
            if let k = slot[pid],
               let seen = Self.witnessVisible(r.witness, pid, sortedOps, applies, alias), seen == visibles[k] {
                covered.insert(pid)
            }
        }
        var out: Set<String> = []
        for k in ids.indices {
            let pid = ids[k]
            var inPlay = step2TextAt[k] > latestOldOrderAt
            if !inPlay {
                if let oldOrder { inPlay = oldOrder.contains(pid) } else { inPlay = oldTextBeforeAnyOrder[k] }
            }
            if inPlay && (oldGaveText[k] || markedCreated.contains(pid)) && !covered.contains(pid) {
                out.insert(pid)
            }
        }
        return out
    }

    /// The visible text the witness line gave `pid` (read through the
    /// aliases), or nil when no handed manuscript line has that opId.
    /// Found by binary search over the sorted log: only removals ask.
    private static func witnessVisible(
        _ witness: String, _ pid: String, _ sortedOps: [Op], _ applies: [Bool], _ alias: [String: String]
    ) -> String? {
        let seen: String? = sortedOps.withUnsafeBufferPointer { ops in
            var lo = 0, hi = ops.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if ops[mid].opId < witness { lo = mid + 1 } else { hi = mid }
            }
            var seen: String?
            while lo < ops.count && ops[lo].opId == witness {
                if applies[lo] {
                    for c in ops[lo].changes where original(c.paragraphId, alias) == pid { seen = c.next }
                }
                lo += 1
            }
            return seen
        }
        return seen.map(Deriver.visibleText)
    }

    /// Rule 4. Each member the newest line leaves out hangs after its
    /// predecessor; a later hang sits nearer its predecessor than an earlier
    /// one (it was inserted right after it). Built as a forest and read out
    /// once, so placing M members costs O(M), not O(M²).
    private func resolveOrder(of members: Set<String>) -> [String] {
        var newest: [String] = []
        var placed: Set<String> = []
        for id in originals(arrangements.last ?? []) where members.contains(id) && placed.insert(id).inserted {
            newest.append(id)
        }

        // For each member the newest line leaves out: the newest line naming
        // it. A re-mint's order names its unmatched paragraphs, at its place.
        var unplaced = members.subtracting(placed)
        var naming: [String: (line: [String], position: Int)] = [:]
        var i = arrangements.count - 2
        var p = placements.count - 1
        while !unplaced.isEmpty && (i >= 0 || p >= 0) {
            if p >= 0 && placements[p].at > i {
                let placement = placements[p]
                for (position, id) in placement.line.enumerated()
                where placement.places.contains(id) && unplaced.contains(id) {
                    naming[id] = (placement.line, position)
                    unplaced.remove(id)
                }
                p -= 1
                continue
            }
            let line = arrangements[i]
            // A line equal to the newer one beside it names nothing new (old
            // builds wrote the whole order on every burst).
            if i + 1 < arrangements.count - 1, line == arrangements[i + 1] { i -= 1; continue }
            for (position, raw) in line.enumerated() {
                let id = original(raw)
                if unplaced.contains(id) {
                    naming[id] = (line, position)
                    unplaced.remove(id)
                }
            }
            i -= 1
        }

        var front: [String] = []          // no member before it: goes first
        var tail: [String] = []           // its predecessor could not be placed
        var after: [String: [String]] = [:]
        var visiting: Set<String> = []
        func place(_ m: String) {
            guard !placed.contains(m), let at = naming[m], visiting.insert(m).inserted else { return }
            defer { visiting.remove(m) }
            var predecessor: String?
            var j = at.position - 1
            while j >= 0 {
                let id = original(at.line[j])
                if id != m && members.contains(id) { predecessor = id; break }
                j -= 1
            }
            if let p = predecessor {
                place(p)
                if placed.contains(p) { after[p, default: []].append(m) } else { tail.append(m) }
            } else {
                front.append(m)
            }
            placed.insert(m)
        }
        for m in ids where members.contains(m) && naming[m] != nil { place(m) }

        // Read the forest out: roots in place, each followed by what hangs
        // after it, latest hang first.
        var out: [String] = []
        out.reserveCapacity(members.count)
        var stack: [String] = Array((front.reversed() + newest + tail).reversed())
        while let id = stack.popLast() {
            out.append(id)
            if let hung = after[id] { stack.append(contentsOf: hung) }
        }
        for m in ids where members.contains(m) && !placed.contains(m) {
            out.append(m)
            placed.insert(m)
        }
        return out
    }
}
