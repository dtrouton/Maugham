// Maugham/Editor/RenderFilter.swift
import Foundation
import MaughamCore

/// Translates between the on-disk markdown (with `<!-- ¶id -->` comments)
/// and the display form (comments hidden). On every editor save we round-
/// trip: parse the prior stored form to know existing IDs, then reattach
/// IDs to the display-edited paragraphs by positional + shingle match.
public enum RenderFilter {
    /// Minimum char-bigram overlap for the third (bigram-fallback) tier to
    /// consider reusing a stored id. (T16 fallback for sub-k-word paragraphs.)
    static let bigramReuseThreshold = 0.6

    /// The best bigram candidate must beat the SECOND-best by at least this
    /// margin before its id is reused — the margin-over-second-best rule that
    /// guards against ambiguous near-duplicate ties (e.g. "Yes." / "Yes?" both
    /// tying a survivor "Yes!" at 0.667). 0.1 ≈ one differing character on a
    /// 5-char string (e.g. "Yes!"→"Yes." flips ~1 of ~3 shared bigrams ⇒ a 0.33
    /// gap, comfortably clearing 0.1) while a genuine tie has gap 0.0 < 0.1 ⇒
    /// mint fresh. Bigram overlaps are coarse-grained on short strings, so the
    /// margin only has to separate "exact tie / near-tie" (mint fresh) from "one
    /// candidate is clearly closer" (reuse) — 0.1 sits well below the smallest
    /// real one-character separation yet above floating-point tie noise.
    static let bigramReuseMargin = 0.1

    /// Per-`Document` memo of candidate shingle/bigram SETS, keyed by paragraph
    /// TEXT. A text's shingle set is a pure function of `(text, k)` and its
    /// bigram set a pure function of `text`, so caching by text value is
    /// semantics-identical — `restorePairs` selection is unchanged, only the set
    /// computation is reused.
    ///
    /// Why it pays off: on a single-keystroke mid-doc edit, exactly ONE
    /// paragraph's text changes; every other candidate text is byte-identical to
    /// the prior keystroke. Tier 2 (`ShingleMatcher.bestMatch`) and tier 3
    /// (`bigramOverlap` ranking) otherwise recompute the word-shingle / bigram
    /// set of every still-unmatched candidate (≈ N/2) from scratch each
    /// keystroke. The cache turns that into a dictionary hit.
    ///
    /// **k is fixed at 4** here — `restorePairs`' tier-2 call and the public
    /// `restoreComments` wrapper both use k=4 word-shingles. The shingle map is
    /// therefore keyed by text alone (k is implicit). If a future caller needs a
    /// different k it must use a separate cache instance (or the key must grow a
    /// k component); asserted by `shingleK`.
    ///
    /// **Eviction:** bounded, not invalidated. Stale entries (texts that no
    /// longer appear in the document) are harmless — they're pure memos that are
    /// simply never read again — so we never need to evict for correctness, only
    /// to bound memory. When the entry count exceeds `4 × paragraphCount` (a
    /// generous slack over the live working set, absorbing the churn of an edit
    /// sequence without thrashing), the cache is cleared wholesale and refills
    /// lazily. `Document.close()` drops the instance entirely. Value semantics
    /// (text → set) make a wholesale clear safe at any point.
    ///
    /// Not thread-safe; lives behind `Document`'s `@MainActor` isolation (the
    /// only `setFullText` caller). A plain dictionary, not `NSCache` — entries
    /// are small, the working set is bounded and known (≈ paragraph count), and
    /// we want deterministic, allocation-free hits on the hot path rather than
    /// `NSCache`'s opaque, purgeable, Obj-C-bridged storage.
    public final class ShingleSetCache {
        /// The fixed shingle width this cache is valid for (see class doc).
        public static let shingleK = 4

        private var shingleSets: [String: Set<String>] = [:]
        private var bigramSets: [String: Set<String>] = [:]

        public init() {}

        /// k=4 word-shingle set for `text`, memoized.
        func shingles(of text: String) -> Set<String> {
            if let hit = shingleSets[text] { return hit }
            let s = ShingleMatcher.shingles(of: text, k: Self.shingleK)
            shingleSets[text] = s
            return s
        }

        /// Character-bigram set for `text`, memoized.
        func bigrams(of text: String) -> Set<String> {
            if let hit = bigramSets[text] { return hit }
            let s = ShingleMatcher.bigrams(of: text)
            bigramSets[text] = s
            return s
        }

        /// Bound memory: clear wholesale once either map outgrows
        /// `4 × paragraphCount`. Called by `restorePairs` after each pass with
        /// the current paragraph count. Stale entries are correctness-harmless
        /// (pure memos), so a wholesale clear is safe — it just refills lazily.
        func evictIfOversized(paragraphCount: Int) {
            let cap = max(64, paragraphCount * 4)
            if shingleSets.count > cap { shingleSets.removeAll(keepingCapacity: true) }
            if bigramSets.count > cap { bigramSets.removeAll(keepingCapacity: true) }
        }

        /// Drop all memoized sets (called on `Document.close()`).
        public func clear() {
            shingleSets.removeAll()
            bigramSets.removeAll()
        }
    }

    /// Strip the manuscript's display anchors (own-line `<!-- ¶id -->`
    /// paragraph anchors + inline `<!--t-XXXXXX-->` task anchors). Delegates to
    /// the shared `MarkdownDisplayFilter` — the single source of truth used by
    /// both this editor and the iOS reader. Kept as a thin forwarder so the
    /// existing editor call sites (Document.displayText etc.) are unchanged.
    public static func stripComments(_ stored: String) -> String {
        MarkdownDisplayFilter.stripAnchors(stored)
    }

    /// Strip inline task anchors from arbitrary text. Forwards to the shared
    /// filter; the save-time `restore…` helpers below rely on it.
    internal static func stripTaskAnchorsInline(_ s: String) -> String {
        MarkdownDisplayFilter.stripTaskAnchorsInline(s)
    }

    /// Given the on-disk stored form and the edited display form, produce a
    /// new stored form with IDs reattached. Strategy:
    ///   1. Parse stored to get [(id, text)] ordered.
    ///   2. Parse displayEdited to get [text] ordered.
    ///   3. Reattach ids with `restorePairs`: identical paragraphs claim their
    ///      ids first; then, in display order, an edited paragraph reuses a
    ///      stored id by likeness (k=4 word-shingles above 0.6, falling back to
    ///      character-bigrams when either side has fewer than 4 words) or is
    ///      minted a new id. The full rule is `restorePairs`' doc.
    ///
    /// Each stored id can only be reused once. This is what makes "insert a
    /// middle paragraph" produce a fresh id for the inserted one rather than
    /// stealing an existing id by shingle match.
    ///
    /// `preservesHeldBlankLines` mirrors `ParagraphParser.parse`: pass `true` for
    /// a Fountain document so a two-space "held blank" dialogue pause (E1) is kept
    /// inside its paragraph on BOTH the prior-stored and display parses rather than
    /// splitting. Defaults to prose. The per-keystroke `Document.setFullText` path
    /// does not route through this wrapper (it calls `restorePairs` directly with
    /// its own extension-aware parse); this stays correct for any other caller.
    public static func restoreComments(
        stored: String, displayEdited: String,
        preservesHeldBlankLines: Bool = false
    ) -> String {
        let storedParsed = ParagraphParser.parse(
            stored, preservesHeldBlankLines: preservesHeldBlankLines)
        let displayParsed = ParagraphParser.parse(
            displayEdited, preservesHeldBlankLines: preservesHeldBlankLines)

        // Build the {id: task-anchor-stripped prior text} map the matcher
        // pairs against, plus the ids in stored order for deterministic
        // exact-tier FIFO claiming. (See `restorePairs` for why the comparison
        // text is anchor-stripped.)
        var priorById: [String: String] = [:]
        var storedOrder: [String] = []
        for p in storedParsed {
            if let id = p.id {
                priorById[id] = stripTaskAnchorsInline(p.text)
                storedOrder.append(id)
            }
        }

        let pairs = restorePairs(
            priorByIdStripped: priorById, storedOrder: storedOrder,
            displayParsed: displayParsed)

        var paragraphs: [String: String] = [:]
        var sequence: [String] = []
        for pair in pairs {
            paragraphs[pair.id] = pair.text
            sequence.append(pair.id)
        }
        return Materializer.materialize(paragraphs: paragraphs, sequence: sequence)
    }

    /// The three-tier id-reattachment matcher, factored out of the public
    /// `restoreComments(stored:displayEdited:)` wrapper so the per-keystroke
    /// `Document.setFullText` path can call it WITHOUT re-parsing the stored
    /// form: `setFullText` already holds the {id: text} map in
    /// `paragraphs`/`sequence`, so it skips the materialize→parse roundtrip
    /// that the wrapper performs only to rebuild this dictionary.
    ///
    /// `priorByIdStripped` MUST be keyed by id with TASK-ANCHOR-STRIPPED text
    /// values — the displayed text comes in anchor-free (the editor surface
    /// never carries `<!--t-XXXX-->` in displayText), so comparing raw-anchored
    /// prior against anchor-free displayed would push paragraph-pairing into
    /// the char-bigram fallback for any anchored paragraph. Symmetric strip →
    /// exact-match works again; the anchor itself is re-injected later by
    /// `TaskAnchorAlignment`. The public wrapper strips before calling; the
    /// `setFullText` caller likewise strips its `paragraphs` values.
    ///
    /// Returns `[(id, text)]` in display order — each entry's `text` is the
    /// display paragraph's text, and `id` is either a reused stored id (claimed
    /// at most once, by the first display paragraph that wins it across all
    /// three tiers) or a freshly minted id.
    ///
    /// `storedOrder` lists ids in stored (sequence) order so the exact-tier
    /// index claims duplicate-text paragraphs FIFO by stored position —
    /// deterministic regardless of Dictionary iteration order.
    ///
    /// **The rule (identical paragraphs keep their ids; Denver's option 1,
    /// 2026-12-06; counting form, Task B fix round 1).**
    ///  1. *The one-pass walk runs unchanged:* exact (FIFO by stored order
    ///     among equal texts) → shingle → bigram → mint, per paragraph, top to
    ///     bottom, each winner leaving the pool. Every likeness score and
    ///     margin is therefore taken over the same pool as before.
    ///  2. *A likeness claim stands while text T has a spare copy for it.* For
    ///     each stored text T, `spare = stored ids of T − display paragraphs
    ///     identical to T`. The walk's likeness claims of T's ids, in display
    ///     order, stand up to `max(0, spare)`; any beyond are *cancelled*. A
    ///     claim is cancelled exactly when it left an identical paragraph of
    ///     T without an id of T (the walk takes T's ids only by claims, so
    ///     cancelled claims = identical paragraphs left short).
    ///  3. *A cancelled claim's paragraph may take back an id rule 4
    ///     dropped, else it is minted fresh.* Rule 4 can take an id from a
    ///     paragraph it serves (one the walk gave it by likeness), leaving it
    ///     to no one. For each cancelled paragraph the walk's own tiers are
    ///     run again over its pool as rule 4 left it: every id no earlier
    ///     paragraph holds (a dropped id is back in it), less the ids
    ///     identical paragraphs hold:
    ///     shingle best ≥ 0.6, else bigram best ≥ 0.6 ahead of the second by
    ///     0.1 (ties to the earlier stored id). If the winner is a dropped id
    ///     it is given (shingle wins first,
    ///     then the higher score, then display and stored order; each id
    ///     once); any other winner, or none, and the paragraph mints. The
    ///     ids identical paragraphs hold are left out of the rivals because
    ///     they are never given. That leaves out every untouched
    ///     paragraph's id, so in a real chapter the margin is judged against
    ///     the dropped ids and whatever else is unclaimed; this is harmless
    ///     because only a dropped id can win. Every
    ///     dropped id is one the one-pass matcher gave some paragraph, so a
    ///     take-back only swaps ids against the one-pass result: no id it
    ///     left unused is given, and no paragraph it minted is offered one.
    ///     This is what keeps the id of a paragraph that holds every shingle
    ///     of a refrain below it while it is typed in: the walk gives it the
    ///     refrain's id, the refrain takes its id by likeness, rule 4 returns
    ///     the refrain's and drops its, and this hands it back.
    ///  4. *Where T had a cancellation, T's identical paragraphs take, in
    ///     display order, the ids of T they held plus the cancelled ones, in
    ///     stored order* (FIFO, as if no claim had been made). A paragraph so
    ///     served drops whatever else the walk gave it: an id of another text
    ///     it won by likeness is left to no paragraph (its owner, if edited,
    ///     was already judged against a pool without it, as before).
    ///
    /// Consequences: wherever no likeness claim left an identical paragraph
    /// short — including an edit to one of several identical copies, which
    /// leaves a spare — the result is byte-identical to the one-pass matcher.
    /// No paragraph is given a reused id the one-pass matcher minted, apart
    /// from an identical paragraph taking an id of its own text: no brand-new
    /// paragraph inherits a deleted one's id (removing identical ids from the
    /// pool before scoring would have, by thinning the margin's rivals; the
    /// reverted attempt of plan 2, Task 6). Cost over the walk: one counter
    /// per identical paragraph in the exact tier's existing lookup, and after
    /// the walk work only per likeness claim (on a keystroke, the one edited
    /// paragraph); a cancellation, rare, rescans the page for its text and
    /// re-scores each cancelled paragraph against its walk pool through the
    /// cache (the work the walk did for that paragraph, once more). No new
    /// candidate shingle or bigram set.
    ///
    /// The exact tier consults a prebuilt `[strippedText: [ids in stored
    /// order]]` index (O(1) amortized per paragraph) rather than scanning.
    ///
    /// `cache` (optional) memoizes the CANDIDATE shingle/bigram sets across
    /// calls so the per-keystroke `setFullText` path doesn't recompute the
    /// stable candidate sets every keystroke (the dominant `restorePairs` cost
    /// at scale — see the typing-perf baseline note). Selection is byte-for-byte
    /// identical with or without it: the cache is a pure memo of
    /// `ShingleMatcher.shingles(of:k:4)` / `.bigrams(of:)`, and the needle's
    /// (display paragraph's) sets are always computed fresh inside the matcher.
    /// The public `restoreComments` wrapper passes `nil`; `Document.setFullText`
    /// passes its per-instance cache.
    internal static func restorePairs(
        priorByIdStripped: [String: String],
        storedOrder: [String],
        displayParsed: [ParsedParagraph],
        cache: ShingleSetCache? = nil,
        neverMinting retired: Set<String> = []
    ) -> [(id: String, text: String)] {
        // Resolve candidate sets through the cache when present; otherwise
        // compute fresh (identical result). `restorePairs` tier 2 is fixed at
        // k=4, matching `ShingleSetCache.shingleK`.
        let candidateShingles: (String) -> Set<String> =
            cache.map { c in { c.shingles(of: $0) } }
            ?? { ShingleMatcher.shingles(of: $0, k: 4) }
        let candidateBigrams: (String) -> Set<String> =
            cache.map { c in { c.bigrams(of: $0) } }
            ?? { ShingleMatcher.bigrams(of: $0) }
        defer { cache?.evictIfOversized(paragraphCount: displayParsed.count) }

        var unmatchedById = priorByIdStripped

        // Build the exact-match index in stored order. `next` is the walk's
        // FIFO cursor (the one-pass exact tier); `onPage` counts the display
        // paragraphs identical to the bucket's text (rule 2's spare copies).
        struct Bucket {
            var ids: [String]
            var next = 0
            var onPage = 0
        }
        var exactIndex: [String: Bucket] = [:]
        for id in storedOrder {
            guard let text = unmatchedById[id] else { continue }
            exactIndex[text, default: Bucket(ids: [])].ids.append(id)
        }

        // Every id this pass must never re-issue: all stored ids (claimed or
        // not — an unclaimed stored id still exists in the document universe)
        // plus every fresh mint below. Seeding from `priorByIdStripped.keys`
        // (not just `storedOrder`) is belt-and-braces for callers whose order
        // array is a subset. Without this, large pastes mint colliding ids
        // with near-certainty (birthday over a ~1.05M space; the 2026-06-10
        // paste crash) — see `ParagraphID.mintUnique`.
        var usedIds = Set(priorByIdStripped.keys).union(storedOrder)
        var retiredExcluded = false

        // The walk's likeness claims (pair index, id, the id's stored text),
        // settled by rule 2 after the walk.
        var likenessClaims: [(pairIndex: Int, id: String, text: String)] = []

        func mint() -> String {
            // Mint fresh — unique against every stored id AND every prior
            // mint in this pass (see usedIds above).
            // And never an id a line once gave text that is no longer in the
            // text (`retired`, `Document.idsGivenText`): a fresh mint reusing
            // one would read as that paragraph (step 2, #162). Added only when
            // a paragraph is minted, so typing pays nothing for it.
            if !retired.isEmpty, !retiredExcluded {
                usedIds.formUnion(retired)
                retiredExcluded = true
            }
            let fresh = ParagraphID.mintUnique(excluding: usedIds)
            usedIds.insert(fresh)
            return fresh
        }

        var pairs: [(id: String, text: String)] = []
        pairs.reserveCapacity(displayParsed.count)
        for (i, d) in displayParsed.enumerated() {
            // The one-pass walk, unchanged: `walked` is the id it would give
            // this paragraph (nil = mint), `exactly` whether by the exact tier.
            var walked: String? = nil
            var exactly = false
            // Exact match first — O(1) amortized via the prebuilt index.
            // Advance past any ids a prior tier already claimed (no longer in
            // `unmatchedById`); each id is passed at most once across the walk.
            if let slot = exactIndex.index(forKey: d.text) {
                let ids = exactIndex.values[slot].ids
                exactIndex.values[slot].onPage += 1
                var next = exactIndex.values[slot].next
                while next < ids.count {
                    let candidate = ids[next]
                    next += 1
                    if unmatchedById[candidate] != nil {
                        walked = candidate
                        exactly = true
                        break
                    }
                }
                exactIndex.values[slot].next = next
            }
            // Word-shingle match (good for prose-length paragraphs). The
            // needle's set is computed fresh inside `bestMatch`; candidate sets
            // resolve through the (optional) cache.
            if walked == nil, let m = ShingleMatcher.bestMatch(
                needle: d.text, candidates: unmatchedById,
                k: 4, threshold: 0.6,
                candidateShingles: candidateShingles) {
                walked = m.id
            }
            // Character-bigram fallback for short paragraphs (< k words on
            // either side) where word-shingles collapse to whole-string equality
            // and so can only match exactly.
            //
            // Reuse the best-matching id ONLY when it both clears the 0.6
            // threshold AND beats the second-best candidate by a margin. On a
            // zero- (or sub-) margin tie among 2+ candidates the match is
            // *ambiguous* — the survivor could be inheriting the DELETED
            // sibling's id rather than its own (e.g. dialogue "Yes." / "Yes?"
            // with a survivor "Yes!" that ties both at 0.667). Reattaching one
            // arbitrarily records `prior`/`next` against the wrong identity =
            // silent corruption, so we mint fresh instead. A *single*
            // high-overlap candidate has no competitor, so it is reused (a
            // lightly-edited short paragraph keeps its id — the common minor-edit
            // case, e.g. "First." → "First, edited.").
            // Needle bigrams computed once (its text changed this keystroke);
            // candidate bigrams resolve through the (optional) cache. Identical
            // arithmetic to `bigramOverlap(d.text, $0.value)`.
            if walked == nil {
                let needleBigrams = ShingleMatcher.bigrams(of: d.text)
                let ranked = unmatchedById
                    .map { (id: $0.key,
                            score: ShingleMatcher.bigramOverlap(
                                needleBigrams, candidateBigrams($0.value))) }
                    .sorted { $0.score > $1.score }
                if let best = ranked.first, best.score >= bigramReuseThreshold {
                    let secondScore = ranked.count > 1 ? ranked[1].score : 0.0
                    if best.score - secondScore >= bigramReuseMargin {
                        walked = best.id
                    }
                    // Ambiguous within-margin tie → mint fresh.
                }
            }
            // The walk's claim leaves the pool as it always did (rule 2).
            let walkedText = walked.flatMap { unmatchedById.removeValue(forKey: $0) }

            if let w = walked, !exactly, let text = walkedText {
                likenessClaims.append((pairs.count, w, text))
                pairs.append((w, d.text))
            } else if let w = walked {
                pairs.append((w, d.text))
            } else {
                pairs.append((mint(), d.text))
            }
        }

        // Rule 2: cancel the likeness claims of text T beyond T's spare
        // copies, in display order.
        guard !likenessClaims.isEmpty else { return pairs }
        var claimsOf: [String: Int] = [:]
        var cancelledIds: [String: [String]] = [:]
        var cancelledAt: [Int] = []
        for claim in likenessClaims {
            guard let bucket = exactIndex[claim.text] else { continue }
            let n = claimsOf[claim.text, default: 0] + 1
            claimsOf[claim.text] = n
            if n > max(0, bucket.ids.count - bucket.onPage) {
                cancelledIds[claim.text, default: []].append(claim.id)
                cancelledAt.append(claim.pairIndex)
            }
        }
        guard !cancelledAt.isEmpty else { return pairs }

        // Rule 4: T's identical paragraphs take the ids of T they held plus
        // the cancelled ones, FIFO by stored order. Holders of an id of T are
        // a display-order prefix of T's identical paragraphs (once T's ids
        // run out in the walk they stay out), so the first `pool.count`
        // identical paragraphs are exactly the holders and the ones left short.
                var served = Set<Int>()
        var given = Set<String>()
        var dropped: [String] = []
        for (text, cancelled) in cancelledIds {
            guard let bucket = exactIndex[text] else { continue }
            let identical = displayParsed.indices.filter { displayParsed[$0].text == text }
            var held = Set(cancelled)
            for i in identical where priorByIdStripped[pairs[i].id] == text {
                held.insert(pairs[i].id)
            }
            let pool = bucket.ids.filter { held.contains($0) }
            for (i, id) in zip(identical, pool) {
                let before = pairs[i].id
                if before != id, priorByIdStripped[before] != nil { dropped.append(before) }
                pairs[i].id = id
                served.insert(i)
                given.insert(id)
            }
        }
        // Rule 3: re-run the walk's tiers for each cancelled paragraph over
        // the pool it had in the walk (ids no earlier paragraph had claimed),
        // less the ids identical paragraphs now hold; a dropped id that wins
        // is given (an id rule 4 handed on is not dropped). Best pairing
        // first; else mint.
        var offered = Set(dropped.filter { !given.contains($0) })
        let open = cancelledAt.filter { !served.contains($0) }
        var takenBy: [Int: String] = [:]
        if !offered.isEmpty, !open.isEmpty {
            // Where each id is held after rule 4 (the open paragraphs still
            // carry their cancelled ids, which identical paragraphs hold).
            let openSet = Set(open)
            var heldAt: [String: Int] = [:]
            for (j, pair) in pairs.enumerated() where !openSet.contains(j) && priorByIdStripped[pair.id] != nil {
                heldAt[pair.id] = j
            }
            // Ids an identical paragraph holds (by rule 4 or the exact tier):
            // never given, so no rival.
            var identicalHeld = Set<String>()
            for (j, pair) in pairs.enumerated() where priorByIdStripped[pair.id] == displayParsed[j].text {
                identicalHeld.insert(pair.id)
            }
            let rank = Dictionary(uniqueKeysWithValues: storedOrder.enumerated().map { ($1, $0) }
                .filter { offered.contains($0.0) })
            var wins: [(i: Int, id: String, score: Double, tier: Int)] = []
            for i in open {
                // The walk's pool for this paragraph, as rule 4 left it: every
                // id no earlier paragraph holds (a dropped id is back in it),
                // less the identical paragraphs' ids; in stored order, so
                // ties go to the earlier id.
                let pool = storedOrder.compactMap { id -> (id: String, text: String)? in
                    guard !identicalHeld.contains(id), (heldAt[id] ?? .max) >= i,
                          let t = priorByIdStripped[id] else { return nil }
                    return (id, t)
                }
                let text = displayParsed[i].text
                let needleShingles = ShingleMatcher.shingles(of: text, k: 4)
                var bestShingle: (id: String, score: Double)? = nil
                for c in pool {
                    let score = ShingleMatcher.overlapCoefficient(needleShingles, candidateShingles(c.text))
                    if score >= 0.6, score > (bestShingle?.score ?? -1) { bestShingle = (c.id, score) }
                }
                if let m = bestShingle {
                    if offered.contains(m.id) { wins.append((i, m.id, m.score, 0)) }
                    continue   // the walk would have stopped here
                }
                let needle = ShingleMatcher.bigrams(of: text)
                let scores = pool.map { ShingleMatcher.bigramOverlap(needle, candidateBigrams($0.text)) }
                guard let top = scores.indices.max(by: { scores[$0] < scores[$1] || (scores[$0] == scores[$1] && $0 > $1) })
                else { continue }
                let second = scores.indices.filter { $0 != top }.map { scores[$0] }.max() ?? 0.0
                if scores[top] >= bigramReuseThreshold, scores[top] - second >= bigramReuseMargin,
                   offered.contains(pool[top].id) {
                    wins.append((i, pool[top].id, scores[top], 1))
                }
            }
            wins.sort {
                if $0.tier != $1.tier { return $0.tier < $1.tier }
                if $0.score != $1.score { return $0.score > $1.score }
                if $0.i != $1.i { return $0.i < $1.i }
                return (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max)
            }
            for w in wins where takenBy[w.i] == nil && offered.contains(w.id) {
                takenBy[w.i] = w.id
                offered.remove(w.id)
            }
        }
        for i in cancelledAt where !served.contains(i) {
            pairs[i].id = takenBy[i] ?? mint()
        }
        return pairs
    }

    // MARK: - Task anchor restore (single-paragraph, Pass 1 of V2 alignment)

    /// Per-paragraph task-anchor restore. Given the prior (anchored) content
    /// of a paragraph and the new displayed (anchor-stripped) content, produce
    /// the new stored form with anchors re-attached.
    ///
    /// Algorithm — single-paragraph Pass 1 of the V2 alignment:
    /// 1. Split both inputs by `\n` into lines.
    /// 2. Pass 1a — body-match (greedy first-match): pair displayed lines
    ///    with unclaimed prior lines whose anchor-stripped body matches
    ///    exactly. Catches reorder and unchanged-body cases.
    /// 3. Pass 1b — LCS over the remaining unclaimed lines: classic
    ///    longest-common-subsequence alignment. Catches body-edit / rename
    ///    where line position is roughly stable.
    /// 4. For each paired (displayed, prior) line: reinject the anchor from
    ///    the prior line at the equivalent position in the displayed line.
    /// 5. Unpaired displayed lines stay as-is (anchor minted later by the
    ///    deriver). Unpaired prior lines are dropped — Task 5's multi-
    ///    paragraph orchestration is responsible for emitting `.taskArchive`.
    ///
    /// `prior` and `displayed` are single paragraph contents — no
    /// `\n\n` paragraph separators. Internally we split by `\n` for
    /// line-level alignment. Cross-paragraph correlation lives in Task 5.
    public static func restoreTaskAnchors(
        prior: String, displayed: String
    ) -> String {
        let priorLines = prior.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let displayedLines = displayed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return restoreLineByLine(priorLines: priorLines, displayedLines: displayedLines)
            .joined(separator: "\n")
    }

    /// Internal Pass 1 alignment over line arrays. Exposed for the
    /// multi-paragraph orchestration in Task 5.
    internal static func restoreLineByLine(
        priorLines: [String], displayedLines: [String]
    ) -> [String] {
        let priorStripped: [String] = priorLines.map(stripTaskAnchorsInline)
        let (pairing, _) = computePass1Pairing(
            priorStripped: priorStripped,
            displayedLines: displayedLines,
            priorCount: priorLines.count)

        // -- Re-inject anchors from paired prior lines. --
        var out: [String] = []
        out.reserveCapacity(displayedLines.count)
        for i in 0..<displayedLines.count {
            let dLine = displayedLines[i]
            let j = pairing[i]
            if j == -1 {
                out.append(dLine)
                continue
            }
            let pLine = priorLines[j]
            guard let (anchorId, positionHint) = extractAnchor(from: pLine) else {
                // Prior had no anchor — displayed line stays anchorless.
                out.append(dLine)
                continue
            }
            out.append(reinjectAnchor(into: dLine, anchorId: anchorId, hint: positionHint))
        }
        return out
    }

    /// Core Pass 1 pairing algorithm shared by `restoreLineByLine` and
    /// `TaskAnchorAlignment`.
    ///
    /// Returns `(pairing, claimedPrior)` where:
    /// - `pairing[i] == j` means `displayedLines[i]` paired with prior
    ///   line `j`, or -1 if unpaired.
    /// - `claimedPrior[j] == true` once prior line `j` has been paired.
    ///
    /// Pass 1a: body-match (greedy first-match) — pairs displayed lines with
    /// unclaimed prior lines whose anchor-stripped body matches exactly.
    /// Pass 1b: positional zip over remaining unclaimed lines — handles
    /// renames where line position is roughly stable.
    internal static func computePass1Pairing(
        priorStripped: [String],
        displayedLines: [String],
        priorCount: Int
    ) -> (pairing: [Int], claimedPrior: [Bool]) {
        var claimedPrior = [Bool](repeating: false, count: priorCount)
        var pairing = [Int](repeating: -1, count: displayedLines.count)

        // -- Pass 1a: body-match (greedy first-match). --
        for i in 0..<displayedLines.count {
            for j in 0..<priorCount where !claimedPrior[j] {
                if priorStripped[j] == displayedLines[i] {
                    pairing[i] = j
                    claimedPrior[j] = true
                    break
                }
            }
        }

        // -- Pass 1b: positional zip over unclaimed lines. --
        // Walk both unclaimed lists in parallel; pair up to the shorter
        // length. This handles renames where line position is preserved.
        let unclaimedDisplayed: [Int] = (0..<displayedLines.count).filter { pairing[$0] == -1 }
        let unclaimedPrior: [Int] = (0..<priorCount).filter { !claimedPrior[$0] }
        let n = min(unclaimedDisplayed.count, unclaimedPrior.count)
        for k in 0..<n {
            let i = unclaimedDisplayed[k]
            let j = unclaimedPrior[k]
            pairing[i] = j
            claimedPrior[j] = true
        }

        return (pairing, claimedPrior)
    }

    /// Position hint for re-injection. `.afterCloseBrackets` for
    /// `[[todo:…]]<!--t-X-->` inline form; `.endOfLine` for
    /// `- [ ] foo <!--t-X-->` markdown checkbox form.
    internal enum AnchorPositionHint {
        case endOfLine
        case afterCloseBrackets(remainderAfter: String)
    }

    /// Extract the first task anchor's id + position hint from a prior line.
    /// Returns nil when the line has no anchor.
    internal static func extractAnchor(
        from line: String
    ) -> (anchorId: String, hint: AnchorPositionHint)? {
        let ns = line as NSString
        // The task-anchor grammar lives once, in the shared MarkdownDisplayFilter.
        guard let (matchRange, anchorId) = MarkdownDisplayFilter.firstTaskAnchor(in: line)
        else { return nil }

        // What's immediately before the matched range? If "]]" the anchor was
        // inline-after-brackets; otherwise the anchor was at end-of-line.
        let priorChunk = ns.substring(with: NSRange(location: 0, length: matchRange.location))
        let afterMatch = ns.substring(
            with: NSRange(
                location: matchRange.location + matchRange.length,
                length: ns.length - (matchRange.location + matchRange.length)))

        if priorChunk.hasSuffix("]]") {
            return (anchorId, .afterCloseBrackets(remainderAfter: afterMatch))
        } else {
            return (anchorId, .endOfLine)
        }
    }

    /// Re-attach an anchor to a displayed line. The hint tells us whether to
    /// place it after the first `]]` (inline-fountain form) or at end-of-line.
    internal static func reinjectAnchor(
        into displayedLine: String, anchorId: String, hint: AnchorPositionHint
    ) -> String {
        let comment = TaskAnchorID.formatComment(anchorId)
        switch hint {
        case .endOfLine:
            return "\(displayedLine) \(comment)"
        case .afterCloseBrackets:
            // Find the first `]]` in the displayed line and insert the
            // anchor immediately after it (no separating space). If `]]`
            // is absent (e.g. the user removed the bracket markup), fall
            // back to end-of-line so the anchor isn't lost.
            if let bracketRange = displayedLine.range(of: "]]") {
                var result = displayedLine
                result.insert(contentsOf: comment, at: bracketRange.upperBound)
                return result
            }
            return "\(displayedLine) \(comment)"
        }
    }
}
