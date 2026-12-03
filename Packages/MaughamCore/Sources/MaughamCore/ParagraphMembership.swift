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
///
/// The caller folds in `Deriver.opOrder`, and answers `appliesToManuscript`
/// for each op (the one classifier, asked in `Deriver.swift`, tripwire 44).
struct ParagraphMembership {
    /// Witness opId → the paragraph ids removals cover through it. Gathered
    /// before the fold so each witness's visible text is kept as it passes.
    private let witnessed: [String: Set<String>]

    // Shared by both rules.
    private var text: [String: String] = [:]
    private var visible: [String: String] = [:]
    private var latestChange: [String: String] = [:]
    private var firstAppearance: [String] = []
    private var appeared: Set<String> = []

    // The old rule: the newest order line decides.
    private var sequence: [String] = []
    private var sequenceWasExplicit = false

    // The step-2 rule.
    private var sawStep2 = false
    // Play is built once, in `members()`, from the newest old order and what
    // was typed around it: re-hashing a whole order on every old order line
    // would cost an all-old log's load O(ops × paragraphs).
    private var latestOldOrder: [String]?
    private var oldTextBeforeAnyOrder: Set<String> = []
    private var step2TextSinceOldOrder: Set<String> = []
    private var markedCreated: Set<String> = []
    private var oldGaveText: Set<String> = []
    private var removals: [(opId: String, removal: Op.Removal)] = []
    /// Each paragraph's latest `restored` mark (an opId; folded in order).
    private var latestRestore: [String: String] = [:]
    private var witnessVisible: [String: [String: String]] = [:]
    /// Every order line that counts, oldest first (arrays are shared, not copied).
    private var arrangements: [[String]] = []

    init(sortedOps: [Op]) {
        var witnessed: [String: Set<String>] = [:]
        for op in sortedOps where op.orderRule != nil {
            for r in op.removed ?? [] { witnessed[r.witness, default: []].insert(r.paragraphId) }
        }
        self.witnessed = witnessed
    }

    /// Folds one op. `isReMint` is first-bootstrap-wins: a later `.bootstrap`
    /// keeps its text but its order is dropped and it brings nothing into play.
    mutating func fold(_ op: Op, appliesToManuscript: Bool, isReMint: Bool) {
        let step2 = op.orderRule != nil
        if step2 { sawStep2 = true }

        if appliesToManuscript {
            let witnessPids = witnessed[op.opId]
            for change in op.changes {
                let pid = change.paragraphId
                foldText(change.next, of: pid, at: op.opId)
                if let witnessPids, witnessPids.contains(pid) {
                    witnessVisible[op.opId, default: [:]][pid] = Deriver.visibleText(change.next)
                }
                if step2 {
                    if !isReMint { step2TextSinceOldOrder.insert(pid) }
                } else {
                    oldGaveText.insert(pid)
                    if latestOldOrder == nil && !isReMint { oldTextBeforeAnyOrder.insert(pid) }
                }
            }
        }

        // RE-MINT SEAM (Task 3): a re-mint's ids get no creation and no play
        // here, so first-bootstrap-wins holds for step-2 logs as for old ones.
        // The alias fold that carries a re-minted id onto its original joins here.
        if step2, !isReMint {
            if let created = op.created { markedCreated.formUnion(created) }
            for r in op.removed ?? [] { removals.append((op.opId, r)) }
            for pid in op.restored ?? [] { latestRestore[pid] = op.opId }
        }

        guard let s = op.sequence, !isReMint else { return }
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
            step2TextSinceOldOrder = []
        }
    }

    private mutating func foldText(_ next: String, of pid: String, at opId: String) {
        let previous = text[pid]
        text[pid] = next
        if appeared.insert(pid).inserted { firstAppearance.append(pid) }
        guard previous != next || latestChange[pid] == nil else { return }
        let v = Deriver.visibleText(next)
        if latestChange[pid] == nil || visible[pid] != v {
            visible[pid] = v
            latestChange[pid] = opId
        }
    }

    /// The derived state. `synthesizeOrder` is `deriveWithSequenceFallback`'s:
    /// an old log with no order line orders by first appearance.
    func result(synthesizeOrder: Bool) -> Deriver.DerivedState {
        guard sawStep2 else {
            let order = sequenceWasExplicit ? sequence : (synthesizeOrder ? firstAppearance : [])
            let shown = Set(order)
            return Deriver.DerivedState(
                paragraphs: text, sequence: order,
                latestChange: latestChange.filter { shown.contains($0.key) })
        }
        let members = self.members()
        let order = resolveOrder(of: members)
        return Deriver.DerivedState(
            paragraphs: text.filter { members.contains($0.key) },
            sequence: order,
            latestChange: latestChange.filter { members.contains($0.key) })
    }

    private func members() -> Set<String> {
        var inPlay = step2TextSinceOldOrder
        if let order = latestOldOrder {
            inPlay.formUnion(order)
        } else {
            inPlay.formUnion(oldTextBeforeAnyOrder)
        }
        var covered: Set<String> = []
        for (opId, r) in removals {
            let pid = r.paragraphId
            if let restore = latestRestore[pid], opId <= restore { continue }
            if let seen = witnessVisible[r.witness]?[pid], seen == visible[pid] {
                covered.insert(pid)
            }
        }
        var out: Set<String> = []
        for pid in text.keys
        where inPlay.contains(pid)
            && (markedCreated.contains(pid) || oldGaveText.contains(pid))
            && !covered.contains(pid) {
            out.insert(pid)
        }
        return out
    }

    private func resolveOrder(of members: Set<String>) -> [String] {
        var out: [String] = []
        var placed: Set<String> = []
        for id in arrangements.last ?? [] where members.contains(id) && !placed.contains(id) {
            out.append(id)
            placed.insert(id)
        }

        // For each member the newest line leaves out: the newest line naming it.
        var unplaced = members.subtracting(placed)
        var naming: [String: (line: Int, position: Int)] = [:]
        var i = arrangements.count - 2
        while i >= 0 && !unplaced.isEmpty {
            for (position, id) in arrangements[i].enumerated() where unplaced.contains(id) {
                naming[id] = (i, position)
                unplaced.remove(id)
            }
            i -= 1
        }

        var visiting: Set<String> = []
        func place(_ m: String) {
            guard !placed.contains(m), let at = naming[m], visiting.insert(m).inserted else { return }
            defer { visiting.remove(m) }
            let line = arrangements[at.line]
            var predecessor: String?
            var j = at.position - 1
            while j >= 0 {
                if members.contains(line[j]) { predecessor = line[j]; break }
                j -= 1
            }
            if let p = predecessor { place(p) }
            if let p = predecessor, let k = out.firstIndex(of: p) {
                out.insert(m, at: k + 1)
            } else if predecessor == nil {
                out.insert(m, at: 0)
            } else {
                out.append(m)   // a predecessor cycle between older lines
            }
            placed.insert(m)
        }
        for m in firstAppearance where members.contains(m) && naming[m] != nil { place(m) }
        for m in firstAppearance where members.contains(m) && !placed.contains(m) {
            out.append(m)
            placed.insert(m)
        }
        return out
    }
}
