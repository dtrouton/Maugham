import Foundation

/// **Edit Anyway's vouched words, placed where their witness sorts**
/// (recorded, not guessed, plan 2a Task 5; survey design problem 6).
///
/// Edit Anyway opens a chapter whose history has not arrived and mints its
/// paragraphs from the `.md`. Where a render companion (`RenderIds`) names a
/// paragraph's id, the bootstrap takes that id and vouches for it
/// (`Op.vouched`): the id is the original's own, and its words are the words
/// the witness line (the renderer's `latestChange`) gave it. Only a rule-5
/// `.bootstrap` carrying the record vouches; a reused anchor with no vouch
/// (every released build's, Bootstrap's seed path, the phone's lines) keeps
/// today's rule: its words are never applied.
///
/// **The rule.** A vouched id's words are folded as if its witness line had
/// arrived: at the witness's place in the sorted log (the first line sorting
/// after it), or at the bootstrap's own place when the witness sorts after
/// the bootstrap (clock skew), and only while the witness is not handed;
/// once it is, the root's own history decides. The bootstrap's own change for a vouched id is never applied at
/// its line. So a partial delivery shows the words the writer was looking
/// at, never older ones; a line sorting after the witness (a newer line of
/// the renderer's, the writer's own typing, a removal, a join, a split, a
/// revert) folds on top of them exactly as it would on top of the witness;
/// and the witness arriving changes nothing visible. The folded change is
/// the witness's stand-in: it carries the witness's told-rule `prior`
/// (`Op.Vouch.Prior`) and is judged by the told rule exactly as the witness
/// will be (words its renderer never saw become a replaced version), and
/// any record it makes or ends is keyed on the witness's opId, so a note
/// keeps its id (and its answer) when the witness arrives. Only the
/// derived `latestChange` names the bootstrap instead (`standIns`, per
/// witness and paragraph: the Mac's look-ups need a handed line). A vouch
/// with no `prior` (a creation, or a witness the told rule does not judge)
/// records nothing and ends no record. A witness that brought the paragraph
/// back (`Op.Vouch.restores`) restores it at the witness's opId, so a removal
/// sorting before it does not take the paragraph off. A pure function of the
/// sorted lines.
///
/// **A witness not handed is still a witness** for a removal, a join or a
/// guess that names it: `seen(witness:root:)` gives the vouched words, so a
/// deletion the renderer made after the witness covers on this device as it
/// will once the witness lands.
///
/// **The order and membership** (review I3; the project owner's ruling of
/// 2026-12-14; Task 5b): a re-mint carrying `vouchedOrder` stands in for the
/// line that decided the render's order (its `sequence` arranges where that
/// line sorts, keyed on its opId and device: never clamped to the re-mint's
/// place, so the page does not move when the line arrives) and for each
/// removal the renderer's fold held a paragraph off by (judged as that
/// removal: rule 3, the spent rule, a join's `into`, a guess, a restore), each
/// only while its line is not handed. A paragraph the renderer never had
/// is named nowhere and stays (`VouchedOrderTests`).
///
/// **Not stood in for (stated, not hidden).**
/// - *The one named difference on the page: a removal whose word witness
///   is not handed either* covers nothing (keep, never lose): the paragraph
///   shows until the lines arrive, then leaves. Example: R typed "Bravo,
///   R." into "Bravo." (its own line), then deleted it (a second line,
///   witnessed by the first); E holds neither, so "Bravo." shows on E's
///   page until R's two lines arrive. The record carries ids, never words,
///   so nothing else could judge it. A deletion whose OWN line witnesses it
///   (the line empties the paragraph and removes it) is not this case: it
///   stands in with the line that wrote the words the line's change replaced
///   (`Op.VouchedRemoval.standInWitness`). Apart from it and D3 below,
///   partial + stand-in equals the whole (`VouchedOrderTests`' invariant
///   asserts exactly this).
/// - *D2, the order line's own arrangement*: the stand-in arranges with no
///   base (the page does not move when the line arrives). A later line keeps
///   or places against the stand-in as against the line. Since order
///   collisions were removed this shows nowhere: not a difference.
/// - *D3, where a return lands*: a stand-in removal has no base, so a later
///   line bringing that paragraph back places it by the standing
///   arrangement, until the line arrives (placement only; it heals).
/// - *Clock skew*: the writer's own move sorting before a skewed witness
///   gives way to it, with or without the stand-in (the lead's ruling (ii),
///   a named limitation).
/// - *An old build's order line*: membership by play is not vouched.
/// - *A skewed told revert once it arrives* (review I2): when the witness
///   sorts after the bootstrap and the writer typed in the paragraph between
///   the two, a told revert folds over that typing on arrival, told (a
///   replaced version). A told typing witness, a creation and a split's new
///   half are held off as typed on top by the lineage
///   (`ParagraphMembership.fold`, the I2' rule): no vouch is read for it.
struct VouchedWords {
    /// One vouched id's words to fold before the line at `at`.
    struct Placed {
        let at: Int
        let witness: String
        let line: Int
        let paragraphId: String
        let text: String
        /// The vouching bootstrap's opId: the change's `latestChange`.
        let opId: String
        /// The witness's told-rule `prior`, or nil.
        let prior: Op.Vouch.Prior?
        /// The witness brought the paragraph back (`Op.Vouch.restores`).
        let restores: Bool
    }

    /// In fold order: by place, then witness, then line, then the line's own order.
    private(set) var placed: [Placed] = []

    /// **A render's order, standing in for the line that decided it** (plan
    /// 2a Task 5b): the re-mint's `sequence` arranges before the line at
    /// `at`, the place its witness sorts (never clamped to the re-mint's:
    /// the page must not move when the witness arrives), keyed on the
    /// witness's opId and device. Only while the witness is not handed.
    struct PlacedOrder {
        let at: Int
        let witness: String
        let device: String
        let line: Int
        let sequence: [String]
    }

    /// **A render's removal, standing in for its line** (plan 2a Task 5b):
    /// judged as that line's removal (rule 3, a join, a guess), under the
    /// line's opId. Only while the line is not handed.
    struct PlacedRemoval {
        let at: Int
        let removal: Op.VouchedRemoval
        let line: Int
    }

    /// Each in fold order: by place, then the vouching line.
    private(set) var orders: [PlacedOrder] = []
    private(set) var removals: [PlacedRemoval] = []
    /// (witness, root) → the raw words a vouch gives that paragraph.
    private var byWitness: [Key: String] = [:]
    /// Each placed vouch's (witness, root) → the vouching bootstrap that
    /// stands in for the witness as that paragraph's `latestChange`.
    private(set) var standIns: [Key: String] = [:]

    struct Key: Hashable {
        let witness: String
        let root: String
    }

    var isEmpty: Bool { placed.isEmpty && byWitness.isEmpty }

    /// The order and membership a line vouches for: on a rule-5 `.bootstrap`
    /// carrying vouched ids and `vouchedOrder` only; nil for every other line.
    static func order(of op: Op) -> Op.VouchedOrder? {
        guard let order = op.vouchedOrder, let sequence = op.sequence, !sequence.isEmpty,
              !ids(of: op).isEmpty else { return nil }
        return order
    }

    /// The ids a line vouches for: on a rule-5 `.bootstrap` only, each also
    /// marked `created` and given words by the line; empty for every other line.
    static func ids(of op: Op) -> Set<String> {
        guard op.kind == .bootstrap, (op.orderRule ?? 0) >= Op.recordedOrderRule,
              let vouched = op.vouched, !vouched.isEmpty else { return [] }
        let created = Set(op.created ?? [])
        let given = Set(op.changes.map(\.paragraphId))
        return Set(vouched.map(\.paragraphId)).intersection(created).intersection(given)
    }

    init(sortedOps: [Op], applies: [Bool], alias: [String: String] = [:]) {
        let original: (String) -> String = { alias[$0] ?? $0 }
        var placed: [(Placed, Int)] = []
        var orders: [PlacedOrder] = []
        var removals: [PlacedRemoval] = []
        sortedOps.withUnsafeBufferPointer { ops in
            // Where `opId` sorts: the first line after it, and whether a
            // manuscript line with that opId is handed.
            func place(_ opId: String) -> (at: Int, handed: Bool) {
                var lo = 0, hi = ops.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if ops[mid].opId < opId { lo = mid + 1 } else { hi = mid }
                }
                var handed = false
                while lo < ops.count && ops[lo].opId == opId {
                    if applies[lo] { handed = true }
                    lo += 1
                }
                return (lo, handed)
            }
            for i in ops.indices where applies[i] && ops[i].kind == .bootstrap {
                if let order = Self.order(of: ops[i]) {
                    let w = place(order.witness)
                    if !w.handed {
                        orders.append(PlacedOrder(at: w.at, witness: order.witness, device: order.device,
                                                  line: i, sequence: ops[i].sequence!))
                    }
                    for removal in order.removed ?? [] {
                        let r = place(removal.line)
                        if !r.handed { removals.append(PlacedRemoval(at: r.at, removal: removal, line: i)) }
                    }
                }
                let ids = Self.ids(of: ops[i])
                guard !ids.isEmpty else { continue }
                var text: [String: String] = [:]
                for c in ops[i].changes { text[c.paragraphId] = c.next }
                // One vouch per id: the newest witness the line names.
                var vouchOf: [String: Op.Vouch] = [:]
                var order: [String] = []
                for v in ops[i].vouched ?? [] where ids.contains(v.paragraphId) {
                    if vouchOf[v.paragraphId] == nil { order.append(v.paragraphId) }
                    if vouchOf[v.paragraphId].map({ v.witness > $0.witness }) ?? true { vouchOf[v.paragraphId] = v }
                }
                for (k, pid) in order.enumerated() {
                    let vouch = vouchOf[pid]!, w = vouch.witness, words = text[pid]!
                    let key = Key(witness: w, root: original(pid))
                    byWitness[key] = words
                    var lo = 0, hi = ops.count
                    while lo < hi {
                        let mid = (lo + hi) / 2
                        if ops[mid].opId < w { lo = mid + 1 } else { hi = mid }
                    }
                    var handed = false
                    var j = lo
                    while j < ops.count && ops[j].opId == w {
                        if applies[j] { handed = true }
                        j += 1
                    }
                    guard !handed else { continue }
                    placed.append((Placed(at: min(j, i), witness: w, line: i, paragraphId: pid, text: words,
                                          opId: ops[i].opId, prior: vouch.prior, restores: vouch.isRestoring), k))
                }
            }
        }
        self.orders = orders.sorted { ($0.at, $0.line) < ($1.at, $1.line) }
        self.removals = removals.sorted { ($0.at, $0.line) < ($1.at, $1.line) }
        self.placed = placed.sorted {
            ($0.0.at, $0.0.witness, $0.0.line, $0.1) < ($1.0.at, $1.0.witness, $1.0.line, $1.1)
        }.map(\.0)
        // The newest vouching line stands in, per paragraph (review M1).
        for p in self.placed {
            let key = Key(witness: p.witness, root: original(p.paragraphId))
            if standIns[key].map({ p.opId > $0 }) ?? true { standIns[key] = p.opId }
        }
    }

    /// The bootstrap standing in for `witness` as `root`'s `latestChange`, or nil.
    func standIn(for witness: String, root: String) -> String? {
        standIns.isEmpty ? nil : standIns[Key(witness: witness, root: root)]
    }

    /// The raw words a vouch gives `root` (an original's id) under
    /// `witness`, or nil.
    func seen(witness: String, root: String) -> String? {
        byWitness.isEmpty ? nil : byWitness[Key(witness: witness, root: root)]
    }
}

extension Op {
    /// How the told rule judges this line's manuscript changes that carry a
    /// `prior` (`ParagraphMembership.fold`; a vouch's stand-in is judged the
    /// same way, `Op.Vouch.Prior.judging`): a told typing or accept change, a
    /// told revert, or nil (not judged). The one spelling of which lines
    /// the told rule judges.
    enum ToldJudging { case change, revert }

    var toldJudging: ToldJudging? {
        guard (orderRule ?? 0) >= Op.toldOrderRule else { return nil }
        switch kind {
        case .typingBurst, .claudeAccept: return .change
        case .claudeAcceptRevert, .checkpointRestore: return .revert
        default: return nil
        }
    }
}

extension Op {
    /// **Whether this line arranges** as the fold reads it (plan 2a Task 4;
    /// asked by a writer keeping what its render vouches, Task 5b): a line
    /// with an order and no `arrangedFrom` arranges; one with it arranges
    /// only where it did not keep its base's relative order (over the ids
    /// both hold, through `aliases`). A re-mint never arranges. The fold's
    /// own reading compares a returning line against its base with the
    /// returns in it (`withReturns`); this reads the base as recorded.
    public func arranges(aliases: [String: String]) -> Bool {
        guard let sequence, !sequence.isEmpty, kind != .bootstrap else { return false }
        guard (orderRule ?? 0) >= Op.recordedOrderRule, let base = arrangedFrom else { return true }
        return !ParagraphMembership.compareOrders(sequence, base, aliases: aliases).keeps
    }
}

extension Op.Vouch.Prior {
    /// What the told rule would judge `change` of the manuscript line `op`
    /// by: its visible `prior` and whether it is a revert; nil for a
    /// creation (no `prior`) or a line the told rule does not judge. The Mac
    /// asks this of a render's witness (`RenderIds.make`).
    public static func judging(_ change: Op.ParagraphChange, of op: Op) -> Op.Vouch.Prior? {
        guard let prior = change.prior, let judging = op.toldJudging else { return nil }
        return Op.Vouch.Prior(text: Deriver.visibleText(prior), revert: judging == .revert)
    }
}

extension Op.Vouch {
    /// **What a render vouches for a paragraph** (`RenderIds.make`'s `vouch`):
    /// `latest` is the line the renderer holds as the paragraph's latest
    /// change (its `latestChange`, by `root`, the original the rendered `id`
    /// reads through `aliases`). Where that line is a bootstrap standing in
    /// for a witness it vouched for (the renderer itself opened with Edit
    /// Anyway and the witness has not reached it), the vouch passes that
    /// witness and its prior on, so a third device judges the words as the
    /// witness will be judged; otherwise the line is the witness, with the
    /// told-rule prior of its change to the paragraph (`Prior.judging`).
    public static func rendered(_ id: String, root: String, latest op: Op, aliases: [String: String]) -> Op.Vouch {
        let reads: (String) -> Bool = { (aliases[$0] ?? $0) == root }
        let vouchedHere = VouchedWords.ids(of: op)
        if !vouchedHere.isEmpty,
           let v = (op.vouched ?? []).filter({ vouchedHere.contains($0.paragraphId) && reads($0.paragraphId) })
            .max(by: { $0.witness < $1.witness }) {
            return Op.Vouch(paragraphId: id, witness: v.witness, prior: v.prior, restores: v.isRestoring)
        }
        let exact = Deriver.exactAliased(op, aliases: aliases)
        let change = op.changes.last { reads($0.paragraphId) && !exact.contains($0.paragraphId) }
        let restores = (op.restored ?? []).contains(where: reads)
        return Op.Vouch(paragraphId: id, witness: op.opId, prior: change.flatMap { Prior.judging($0, of: op) },
                        restores: restores)
    }
}

extension Op.VouchedRemoval {
    /// **The witness a vouched removal carries** (plan 2a Task 5b). A
    /// removal its own line witnesses (a deletion through the door: the
    /// line empties the paragraph and removes it) is judged by words only
    /// that line carries, so until it is handed it would cover nothing. It
    /// stands in with the line that wrote the words the line's change
    /// replaced (its `prior`), where that line's words are exactly those;
    /// otherwise the line's own, which covers nothing until it arrives.
    /// `ops` in any order; `applies` says which count (by index), and has no
    /// default: a note's line carries a change on its paragraph too, and
    /// counted it stands in for no words (#173 V1). The fold counts the lines
    /// `Deriver.appliesToManuscript` admits; a caller asks the same.
    public static func standInWitness(
        _ witness: String, line: Op, paragraph pid: String, ops: [Op],
        applies: (Int) -> Bool, root: (String) -> String
    ) -> String {
        standInWitness(witness, line: line, paragraph: pid, root: root) {
            var best: (opId: String, next: String)?
            for (i, op) in ops.enumerated() where op.opId < line.opId && applies(i) {
                guard best.map({ op.opId > $0.opId }) ?? true,
                      let c = op.changes.last(where: { root($0.paragraphId) == pid }) else { continue }
                best = (op.opId, c.next)
            }
            return best
        }
    }

    /// The same answer, with the paragraph's latest change before `line`
    /// (the lowest-indexed line of the highest opId below `line.opId` that
    /// changes it, and that change's `next`) found by `latestBefore`, asked
    /// only for a removal its own line witnesses over a recorded prior: the
    /// fold answers it from an index it builds once (`ParagraphMembership`),
    /// so a derive never walks the log once per removal.
    public static func standInWitness(
        _ witness: String, line: Op, paragraph pid: String, root: (String) -> String,
        latestBefore: () -> (opId: String, next: String)?
    ) -> String {
        guard witness == line.opId,
              let prior = line.changes.last(where: { root($0.paragraphId) == pid })?.prior else { return witness }
        guard let best = latestBefore(), Deriver.visibleText(best.next) == Deriver.visibleText(prior) else {
            return witness
        }
        return best.opId
    }
}
