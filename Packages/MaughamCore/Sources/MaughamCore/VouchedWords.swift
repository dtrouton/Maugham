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
/// the bootstrap (clock skew: no older line of the renderer can then sort
/// between the two unsaid; one that does is told by the line itself), and
/// only while the witness is not handed; once it is, the root's own history
/// decides. The bootstrap's own change for a vouched id is never applied at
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
/// derived `latestChange` names the bootstrap instead (`standIns`: the
/// Mac's look-ups need a handed line). A vouch with no `prior` (a creation,
/// or a witness the told rule does not judge) records nothing and ends no
/// record. A pure function of the sorted lines.
///
/// **A witness not handed is still a witness** for a removal or a join that
/// names it: `seen(witness:paragraph:)` gives the vouched words, so a
/// deletion the renderer made after the witness covers on this device as it
/// will once the witness lands.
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
    }

    /// In fold order: by place, then witness, then line, then the line's own order.
    private(set) var placed: [Placed] = []
    /// Witness → each (paragraph as written, raw words) a vouch gives it.
    private var byWitness: [String: [(paragraphId: String, text: String)]] = [:]
    /// Each placed (unhanded) witness → the vouching bootstrap that stands in
    /// for it as a paragraph's `latestChange`.
    private(set) var standIns: [String: String] = [:]

    var isEmpty: Bool { placed.isEmpty && byWitness.isEmpty }

    /// The ids a line vouches for: on a rule-5 `.bootstrap` only, each also
    /// marked `created` and given words by the line; empty for every other line.
    static func ids(of op: Op) -> Set<String> {
        guard op.kind == .bootstrap, (op.orderRule ?? 0) >= Op.recordedOrderRule,
              let vouched = op.vouched, !vouched.isEmpty else { return [] }
        let created = Set(op.created ?? [])
        let given = Set(op.changes.map(\.paragraphId))
        return Set(vouched.map(\.paragraphId)).intersection(created).intersection(given)
    }

    init(sortedOps: [Op], applies: [Bool]) {
        var placed: [(Placed, Int)] = []
        sortedOps.withUnsafeBufferPointer { ops in
            for i in ops.indices where applies[i] && ops[i].kind == .bootstrap {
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
                    byWitness[w, default: []].append((pid, words))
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
                                          opId: ops[i].opId, prior: vouch.prior), k))
                }
            }
        }
        self.placed = placed.sorted {
            ($0.0.at, $0.0.witness, $0.0.line, $0.1) < ($1.0.at, $1.0.witness, $1.0.line, $1.1)
        }.map(\.0)
        // The newest vouching line stands in (the first in fold order wins a tie).
        for p in self.placed where standIns[p.witness].map({ p.opId > $0 }) ?? true { standIns[p.witness] = p.opId }
    }

    /// The raw words a vouch gives `pid` (read through `original`) under
    /// `witness`, or nil.
    func seen(witness: String, paragraph pid: String, original: (String) -> String) -> String? {
        byWitness[witness]?.last { original($0.paragraphId) == pid }?.text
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
            return Op.Vouch(paragraphId: id, witness: v.witness, prior: v.prior)
        }
        let exact = Deriver.exactAliased(op, aliases: aliases)
        let change = op.changes.last { reads($0.paragraphId) && !exact.contains($0.paragraphId) }
        return Op.Vouch(paragraphId: id, witness: op.opId, prior: change.flatMap { Prior.judging($0, of: op) })
    }
}
