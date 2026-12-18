import Foundation

/// What a derive cost, in steps that do not depend on the machine: the
/// cost test's primary measure (wall-clock ratios only back it up).
final class DeriveCost {
    /// Folds of the log: always one.
    var passes = 0
    /// Manuscript changes folded.
    var changes = 0
    /// Changes whose visible text was hashed against the re-mints' texts.
    var indexProbes = 0
    /// Copy paragraphs aligned, and copy + candidates summed per re-mint
    /// (the size every alignment step is bounded by).
    var copyParagraphs = 0
    var alignSize = 0
    /// Building each re-mint's candidates and their texts.
    var alignSetup = 0
    /// Anchor, gap, greedy and leftover steps of the alignments.
    var alignSteps = 0
    /// Steps resolving joins, splits and homes: the join chains' statuses,
    /// each id's flattened home and cause, and the split records' halves.
    var homeSteps = 0
    /// Steps reading orders with an `arrangedFrom`: each id of the line, its
    /// base, the arrangement standing and each open collision's two orders
    /// compared, and each id a placing line places, read out in
    /// `resolveOrder`.
    var orderSteps = 0
}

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
///     never read as a mint marker: it is not a reliable one.
///   - In play: an OLD order line resets play to the ids it names (today's
///     meaning; an old Mac still writes them). A step-2 text change puts its
///     paragraph back in play (T-2, RULING-68), applied or not (the told
///     rule's typed-on-top skip). A step-2 order never does:
///     naming a paragraph never brings it back.
///   - Covered (rule 3): some step-2 removal of it, newer by opId than its
///     latest `restored` mark, whose witness change's visible text equals the
///     paragraph's latest visible text (`Deriver.visibleText`). A witness this
///     device was not handed covers nothing (keep, never lose). A removal
///     an unseen edit stood down is spent (the owner's ruling, 2026-12-14,
///     amending RULING-68): once another line's change to the paragraph,
///     sorting after the witness, gave it other visible words, that removal
///     never covers it again, whatever it reads later (`isSpent`). Only a
///     newer removal can take it. Guessed removals obey the same; joins are
///     rule 5 and untouched.
///   - Joined (rule 5, RULING-75; recorded, not guessed, plan 2a): a removal
///     on a rule-5 line naming `into` (and not marked a guess) is a join. It
///     covers the absorbed paragraph whatever its latest words (the join wins
///     over RULING-68), on three conditions: its witness line is handed, it
///     is newer than the absorbed paragraph's latest `restored` mark (⌘Z of
///     the join, a Restore, a revert bring it back), and its chain of
///     survivors ends on the page, or at a plainly removed survivor while
///     the absorbed paragraph has no words to hold (that remover saw only
///     the survivor's: words it never saw stand again as themselves, the
///     lead's ruling). A survivor not handed yet (rule 2a) or out of play
///     leaves the absorbed paragraph standing: keep, never lose. Of two joins of one
///     paragraph the newest by opId holds (Denver, D8); in joins into each
///     other the oldest of the ring is cut, the rest hold (the lead's ruling).
///     The words the joiner had not seen — the
///     absorbed paragraph's latest, and each open replaced version of it —
///     wait on the survivor as `AbsorbedVersion`s, unless they are the
///     witness words of a join whose chain ends on the page or at a plain
///     removal (seen there), or a plain removal took them
///     having seen them.
/// - **Guessed** (rule 5; plan 2a Task 3; D4). A removal marked `guess` is
///   judged by rule 3 as any removal, never as a join (RULING-68 holds). One
///   that covers a paragraph no removal of the writer's own covers and no
///   join holds: its `into`, when that successor's way home ends on the
///   page, holds the paragraph's notes (`.guessed`); else the paragraph is a
///   `GuessedRemoval`. One judged that did not cover (its witness handed),
///   or whose paragraph was restored after it, makes a guessed copy
///   (M9-OL-058) of a paragraph its line minted, marked `guessed` or named
///   as `into`, whose minted words the standing paragraph holds now or was
///   given unseen; other words make none. An id in `guessed` stales notes
///   made before the line.
///   Every guess rule keys on a mark's presence on a rule-5 line.
/// - **Vouched** (rule 5; plan 2a Task 5). An id a rule-5 bootstrap marks
///   `vouched` is its root's own, never a copy. While the witness is not
///   handed the vouch stands in for it: its words fold where the witness
///   sorts, judged by the told rule by the witness's `prior`, records keyed
///   on the witness's opId, and they serve as a removal's witness words
///   (`VouchedWords`). Keyed on the mark's presence. Its `vouchedOrder`
///   (Task 5b) stands in, while its lines are not handed, for the line that
///   decided the render's order (the re-mint's `sequence` arranges where it
///   sorts) and each removal holding off what the render lacks.
/// - **Homes and splits** (rule 5). `ParagraphHomes`: an id's re-mint alias,
///   then each join that holds or guessed successor, transitively; a rule-5
///   line's `splits` name the halves cut off a paragraph. Notes only; the
///   page is untouched.
/// - **Order (rule 4).** The newest order line arranges the members it names;
///   any other member goes right after its nearest member predecessor in the
///   newest line that names it, applied repeatedly; members no line names go
///   last in first-appearance order.
/// - **Two arrangements (rule 5; plan 2a Task 4; design part 6; D2, D5).** A
///   rule-5 order line carrying `arrangedFrom` (its base: the order its
///   writer saw) is compared with it over the ids both hold, through the
///   aliases. One that keeps its base's relative order moved nothing: it is
///   no order line here, and places only the ids its base lacked, as a
///   re-mint's order does (an addition never undoes another device's move).
///   One that rearranged its base arranges; if the arrangement standing when
///   it folds rearranged that base too, the newer stands and an
///   `OrderCollision` holds the one replaced, until the replaced order's
///   device arranges again (a recorded rearrangement, a checkpoint revert
///   or a rewind; not a plain line with no record), a rearrangement from the
///   replaced order, or the replaced order standing again, ends it. With no arrangement standing a
///   line arranges. A line with no `arrangedFrom` (an older rule; the
///   phone's and Bootstrap's rule-5 lines; every revert, rewind and their ⌘Z,
///   RULING-74) arranges as always and never collides.
/// - **Re-mints (plan Task 3; spec call 3; fix round 2's ruling).** A later
///   `.bootstrap` keeps first-bootstrap-wins: its order never arranges.
///   `ReMintPlan` aligns every re-mint ONCE, before the fold, over the whole
///   handed log: its copy ids (a step-2 re-mint's `created`, every id an old
///   one gives text) against the candidate roots (every other id, removed
///   ones too, and earlier re-mints' unmatched copy ids), matching a copy
///   paragraph to a root that ever had its visible text, under any id that
///   resolves to it. A matched copy id is an ALIAS: its bootstrap text is
///   never applied, and every change, removal, restore, creation mark and
///   order name under it means the root, whenever its line sorts. An
///   unmatched one stays a member under its own id; its re-mint's order, at
///   the re-mint's place among the order lines, names it for placement only.
///   No chapter twice; the result is a function of the sorted log alone.
/// - **The told rule (`Op.toldOrderRule`; told-not-silent plan 2).** On a
///   told-rule typing or accept line, a change whose visible `prior` is not
///   the standing visible text records the standing words as replaced
///   (`ReplacedVersion`) and lapses an open record whose words are its
///   `prior`. If the standing words were typed on top of the change's own
///   (its `next` is in the standing text's lineage: the texts it descends
///   from through an unbroken chain of told typing or accept changes, each
///   but the first starting from the then-standing text; RULING-70 amended,
///   ruling R7), the change is not applied and records nothing. Nor is any
///   change whose visible `next` is its visible `prior` (a restatement: a
///   move's or a return's words, or a change to markup alone, such as an
///   anchor): it changes no visible words, so over words its writer had not
///   seen it is held off whole (its markup does not land either), records
///   nothing and lapses nothing, returning before the lapse. The `restored`
///   mark is not read for this (recorded, not guessed, plan 1). A change applied over replaced
///   words that stand again drops their record, unless it puts the
///   replacing version back (ruling R6: a later act replaced them; on a
///   told-rule line only, ruling R9, and for a kind that is never told, a
///   revert or a restore, only when its visible `prior` is those words:
///   its writer had seen them; corrected 2026-12-09). A told typing
///   or accept change that starts from the standing text moves the records
///   whose replacing text that was on to its own words (`advanceRecords`:
///   a record follows its replacing version; Denver, 2026-12-06). At the
///   end, records for non-members, or whose words stand again (ruling R5),
///   are dropped. A told-rule revert (`claudeAcceptRevert`, plan 4 Task 4; a
///   `checkpointRestore`, the checkpoint revert's and the rewind's line and
///   their ⌘Z's, the lead's ruling of 2026-12-13) whose visible `prior` is
///   not the standing text records the standing
///   words too, replacing an open record that holds the same words; it is
///   always applied (the typed-on-top exception is not asked: the words it
///   puts back usually predate the standing version, though under clock skew
///   that version can have been typed on the revert), starts no lineage,
///   advances nothing, and ends a record only as R9 says. A restore line's
///   `prior` for a paragraph it brings back is the words its Mac last saw.
///
/// The caller sorts by `Deriver.opOrder` and answers `appliesToManuscript`
/// for each op (the one classifier, asked in `Deriver.swift`, tripwire 44).
///
/// Cost (derive is on the load path; `ReMintAliasTests` bounds its steps
/// through `DeriveCost`): one fold, reading ops in place; per change one
/// dictionary probe and `Deriver.visibleText` (a libc scan on plain text);
/// per order line O(1), or with `arrangedFrom` linear in the line, its base
/// and the arrangement standing (hashing only where they differ, and not at
/// all for scattered additions and deletions or a moved block), plus each
/// open collision's two orders. With a re-mint, one pre-pass more over the changes
/// (its visible texts are kept for the fold), and per re-mint an alignment
/// near-linear in copy + candidates. The worst case is a member no order
/// line names: proving it reads every distinct order line once
/// (`resolveOrder`).
struct ParagraphMembership {

    // MARK: - Entry

    static func derive(
        sortedOps: [Op], appliesToManuscript applies: [Bool], isReMint: [Bool],
        step2Log: Bool, synthesizeOrder: Bool, cost: DeriveCost? = nil
    ) -> Deriver.DerivedState {
        let plan = step2Log && isReMint.contains(true)
            ? ReMintPlan(sortedOps: sortedOps, applies: applies, isReMint: isReMint, cost: cost) : nil
        var membership = ParagraphMembership(
            sortedOps: sortedOps, applies: applies, step2Log: step2Log, plan: plan, cost: cost)
        foldAll(&membership, sortedOps, applies, isReMint)
        cost?.passes += 1
        return membership.result(synthesizeOrder: synthesizeOrder)
    }

    /// Folds every line in order, each vouched id's words before the line
    /// its witness sorts before (`VouchedWords`).
    private static func foldAll(
        _ membership: inout ParagraphMembership, _ sortedOps: [Op], _ applies: [Bool], _ isReMint: [Bool]
    ) {
        sortedOps.withUnsafeBufferPointer { ops in
            for i in ops.indices {
                membership.foldVouched(before: i)
                membership.fold(ops[i], appliesToManuscript: applies[i], isReMint: isReMint[i])
            }
        }
        membership.foldVouched(before: .max)
    }

    /// Why a paragraph with text is not a member of a step-2 log
    /// (`RecoveredHistory` asks: a deliberate act or a trust departure is
    /// not lost words).
    enum Absence: Equatable {
        /// A step-2 removal covers it (rule 3): someone deleted it having
        /// seen its latest words.
        case removed
        /// A join holds it off the page (rule 5, RULING-75): its words are in
        /// its survivor, or wait there as `AbsorbedVersion`s. Read as a
        /// removal by both readers until 2b gives held words a surface.
        case joined
        /// Its creation is not among the handed lines (rule 2a, RULING-67).
        case departed
        /// An old order line left it out and no step-2 text brought it back.
        case outOfPlay
    }

    /// A paragraph with text that is not a member: why, and its latest text.
    struct NonMember: Equatable {
        let id: String
        let absence: Absence
        let text: String
    }

    /// Each non-member with text, why, and its text, in first-appearance
    /// order — for a step-2 log only (an all-old log answers empty: its
    /// membership is the newest order alone). The same fold `derive` runs;
    /// `members()` is the one rule.
    static func absences(
        sortedOps: [Op], appliesToManuscript applies: [Bool], isReMint: [Bool], step2Log: Bool
    ) -> [NonMember] {
        guard step2Log else { return [] }
        let plan = isReMint.contains(true)
            ? ReMintPlan(sortedOps: sortedOps, applies: applies, isReMint: isReMint, cost: nil) : nil
        var membership = ParagraphMembership(
            sortedOps: sortedOps, applies: applies, step2Log: true, plan: plan, cost: nil)
        foldAll(&membership, sortedOps, applies, isReMint)
        var absences: [String: Absence] = [:]
        _ = membership.members(absences: &absences)
        return membership.ids.indices.compactMap { k in
            absences[membership.ids[k]].map {
                NonMember(id: membership.ids[k], absence: $0, text: membership.texts[k])
            }
        }
    }

    /// **The paragraphs whose creation the log trusts** (rule 2, 2a): each id
    /// a handed manuscript line gave text (its slot; a copy's means its
    /// root) whose creation a step-2 line marks, or an old line gave text.
    /// For an all-old log, every id a manuscript line gave text: under the old
    /// rule a text change is its creation. Whether it is in play or covered by
    /// a removal is not asked: a line that writes it again with a `restored`
    /// mark answers both (recorded, not guessed, plan 1 Task 8).
    static func trustedCreations(
        sortedOps: [Op], appliesToManuscript applies: [Bool], isReMint: [Bool], step2Log: Bool
    ) -> Set<String> {
        let plan = step2Log && isReMint.contains(true)
            ? ReMintPlan(sortedOps: sortedOps, applies: applies, isReMint: isReMint, cost: nil) : nil
        var membership = ParagraphMembership(
            sortedOps: sortedOps, applies: applies, step2Log: step2Log, plan: plan, cost: nil)
        foldAll(&membership, sortedOps, applies, isReMint)
        guard step2Log else { return Set(membership.ids) }
        let created = membership.createdOriginals()
        return Set(membership.ids.indices.lazy
            .filter { membership.isTrusted($0, created: created) }
            .map { membership.ids[$0] })
    }

    /// The ids a step-2 line marks `created`, each by its root.
    private func createdOriginals() -> Set<String> {
        var created: Set<String> = []
        for id in markedCreated { created.insert(original(id)) }
        return created
    }

    /// Rule 2's trusted creation for slot `k`: marked created, or an old line
    /// gave it text. The one spelling `members` and `trustedCreations` share.
    private func isTrusted(_ k: Int, created: Set<String>) -> Bool {
        oldGaveText[k] || created.contains(ids[k])
    }

    // MARK: - State

    private let sortedOps: [Op]
    private let applies: [Bool]
    /// The log holds a step-2 line: the step-2 rule and the alias fold apply.
    private let step2Log: Bool
    private let cost: DeriveCost?
    /// Per re-mint (in fold order): the ids whose bootstrap text is not
    /// applied (aliased, or an original's own id holding words it had), and
    /// the ids it minted.
    private let skipText: [Set<String>]
    private let minted: [Set<String>]
    /// The pre-pass's visible texts, one per non-re-mint manuscript change in
    /// fold order (empty without a re-mint).
    private let knownVisible: [String]
    private var visibleCursor = 0
    private var reMintsFolded = 0
    /// Edit Anyway's vouched words, each placed where its witness sorts
    /// (empty for a log with no vouch), and how many are folded so far.
    private let vouchedWords: VouchedWords
    private var vouchedFolded = 0
    /// How many of its order and removal stand-ins are folded so far.
    private var vouchedOrdersFolded = 0
    private var vouchedRemovalsFolded = 0

    // Paragraphs, by slot. A slot's order is first-appearance order.
    private var slot: [String: Int] = [:]
    private var ids: [String] = []
    private var texts: [String] = []
    private var visibles: [String] = []
    private var latest: [String] = []
    /// Per slot, the two newest lines whose change gave the paragraph other
    /// visible words than it held in fold order (newest first): the spent
    /// removal's question (`isSpent`).
    private var wordsMovedAt: [(newest: String?, before: String?)] = []
    /// Fold position of its newest step-2 text change (-1: none).
    private var step2TextAt: [Int] = []
    /// An old line gave it text (rule 2a's old-creation half).
    private var oldGaveText: [Bool] = []
    /// An old line gave it text before any old order line.
    private var oldTextBeforeAnyOrder: [Bool] = []
    /// **What the standing visible text was typed on top of** (ruling R7):
    /// the visible texts it descends from through an unbroken chain of
    /// told-rule typing or accept changes, oldest first. A told change whose
    /// `prior` is the standing text extends the chain with it; one whose
    /// `prior` is not (it was typed on top of words that never stood here
    /// yet, or applied over a collision) starts it with that `prior`; any
    /// other write that changes the visible text (an untold line, a restore,
    /// a revert, a change with no `prior`) empties it. The strings are the
    /// changes' own visible `prior`s (shared with the op's text where plain).
    private var lineage: [[String]] = []
    /// Versions replaced unseen and not lapsed, by slot (`ReplacedVersion`).
    /// `visible` is the replaced words', `replacing` the replacing version's
    /// latest (`advanceRecords`).
    private var open: [Int: [(record: ReplacedVersion, visible: String, replacing: String)]] = [:]

    /// The newest counted order line, as written (aliases unread).
    private var sequence: [String] = []
    private var sequenceWasExplicit = false

    private var position = 0
    /// The newest old order line (as written) and its fold position. Play
    /// is read once, in `members()`: re-hashing a whole order on every old
    /// order line would cost an all-old log's load O(ops × paragraphs).
    private var latestOldOrder: [String]?
    private var latestOldOrderAt = -1
    // The step-2 marks, by id as written; `members()` reads them through
    // the aliases.
    private var markedCreated: Set<String> = []
    /// `exact`: Remove This One's, never read through the aliases. `into`:
    /// a join's survivor, or a guessed removal's likely successor (a rule-5
    /// removal naming one), as written; nil for every other removal. `guess`:
    /// the removal is marked a guess on a rule-5 line.
    private var removals: [(opId: String, paragraphId: String, witness: String, exact: Bool, into: String?,
                            guess: Bool)] = []
    /// Each id a rule-5 line marks `guessed` (as written) → the newest such
    /// line's opId (folded in order).
    private var guessedMarks: [String: String] = [:]
    /// Each rule-5 line carrying a guessed removal and minting paragraphs:
    /// its guessed removals' (paragraph, witness, likely successor) as
    /// written, and each id it minted (`created`) with the visible words the
    /// line gave it and whether it marks it `guessed`. The crossing
    /// duplicate's evidence (`guessedCopies`).
    private var guessLines: [(opId: String, removed: [(paragraphId: String, witness: String, into: String?)],
                              minted: [(id: String, visible: String, guessed: Bool)])] = []
    /// Each rule-5 line's split records (`Op.SplitRecord`), as written, with
    /// the line's opId.
    private var splitRecords: [(opId: String, record: Op.SplitRecord)] = []
    /// Each id's latest `restored` mark (an opId; folded in order).
    private var latestRestore: [String: String] = [:]
    /// Each paragraph (an original's id) → the newest folded line that
    /// removed it, where that line records the order it was arranged from
    /// (re-review N1): where its writer last saw it, for a later return. A
    /// removal with no record ends the entry.
    private var lastRecordedRemoval: [String: Op] = [:]
    /// Each paragraph (an original's id) a rule-5 join took out, by that
    /// join's line, as the sorted log has folded so far; a plain removal or
    /// a line restoring it ends the entry. Read by a told return of it: an
    /// undone join (fix round 2).
    private var joinedOutBy: [String: String] = [:]
    /// Every order line that counts, oldest first, as written, and each
    /// one's opId. A rule-5 line with `arrangedFrom` that kept its base's
    /// relative order is not one: it places (`placements`).
    private var arrangements: [[String]] = []
    private var arrangementIds: [String] = []
    private var arrangementDevices: [String] = []
    /// **Rearrangements that replaced another device's unseen one, still
    /// open** (`OrderCollision`; plan 2a Task 4): each with the order it
    /// replaced and its own, as written (compared through the aliases). Made and ended
    /// by `arranges(_:from:opId:)` and the order branch of `fold`, in fold
    /// order; the result reports what is open at the end.
    private var openCollisions: [(collision: OrderCollision, other: [String], standing: [String])] = []

    /// Copy id → the root it aliases (decided before the fold).
    private let alias: [String: String]
    /// Every id that is an alias or has one (`OrderComparer`).
    private let aliasTouched: Set<String>
    /// A line that places without arranging: a re-mint's order, placing only
    /// its unmatched paragraphs, or a rule-5 line that kept its
    /// `arrangedFrom`'s relative order, placing only the ids its base did not
    /// hold (read through the aliases); where it sits among `arrangements`
    /// (between `arrangements[at - 1]` and `[at]`), and each id it places
    /// with its position in `line`.
    private var placements: [(at: Int, line: [String], places: [(position: Int, id: String)])] = []
    /// Each words-only re-mint's copies left unmatched (`UnmatchedCopy`), in
    /// fold order; `result` keeps the members.
    private var unmatched: [UnmatchedCopy] = []

    private init(sortedOps: [Op], applies: [Bool], step2Log: Bool, plan: ReMintPlan?, cost: DeriveCost?) {
        self.sortedOps = sortedOps
        self.applies = applies
        self.step2Log = step2Log
        self.cost = cost
        alias = plan?.alias ?? [:]
        aliasTouched = Set(alias.keys).union(alias.values)
        skipText = plan?.skipText ?? []
        minted = plan?.minted ?? []
        knownVisible = plan?.visible ?? []
        vouchedWords = step2Log ? VouchedWords(sortedOps: sortedOps, applies: applies, alias: alias)
            : VouchedWords(sortedOps: [], applies: [])
    }

    // MARK: - The fold

    /// The vouched words placed before the line at `i` (`VouchedWords`): each
    /// folded as its witness's stand-in, at the witness's opId, its text a
    /// step-2 text putting it in play, and judged by the told rule as the
    /// witness will be (`Op.Vouch.Prior`: a told change, a told revert, or no
    /// prior, which records nothing and ends no record). The derived
    /// `latestChange` names the vouching bootstrap instead (`result`).
    private mutating func foldVouched(before i: Int) {
        while vouchedFolded < vouchedWords.placed.count, vouchedWords.placed[vouchedFolded].at <= i {
            let v = vouchedWords.placed[vouchedFolded]
            vouchedFolded += 1
            position += 1
            cost?.changes += 1
            // A witness that brought the paragraph back restores it at the
            // witness's opId, as the line will (its `restored` mark).
            if v.restores, latestRestore[v.paragraphId].map({ v.witness > $0 }) ?? true {
                latestRestore[v.paragraphId] = v.witness
            }
            let change = Op.ParagraphChange(paragraphId: v.paragraphId, prior: v.prior?.text, next: v.text)
            var known: String?
            var ends: EndsRecords = .never
            if let prior = v.prior {
                let note = noteReplaced(by: change, prior: prior.text, in: v.witness, visible: nil,
                                        isRevert: prior.isRevert)
                known = note.visible
                if !prior.isRevert, let k = note.typedOnTop {
                    step2TextAt[k] = position
                    continue
                }
                ends = prior.isRevert ? .ifPriorStands(prior.text) : .always
            }
            let k = foldText(v.text, of: v.paragraphId, at: v.witness, visible: known,
                             writerPrior: v.prior.flatMap { $0.isRevert ? nil : $0.text }, endsRecords: ends)
            step2TextAt[k] = position
        }
        // A render's removals, each as its line's (plan 2a Task 5b): judged
        // by `cover()` as that removal, under its line's opId. A stand-in has
        // no base, so a later return of the paragraph is placed as after a
        // removal with no record (`withReturns`).
        while vouchedRemovalsFolded < vouchedWords.removals.count,
              vouchedWords.removals[vouchedRemovalsFolded].at <= i {
            let r = vouchedWords.removals[vouchedRemovalsFolded].removal
            vouchedRemovalsFolded += 1
            removals.append((r.line, r.paragraphId, r.witness, false, r.into, r.isGuess))
            lastRecordedRemoval[original(r.paragraphId)] = nil
            joinedOutBy[original(r.paragraphId)] = r.into != nil && !r.isGuess ? r.line : nil
        }
        // A render's order, standing in for the line that decided it (plan
        // 2a Task 5b): it arranges as that line did in the renderer's fold,
        // under its opId and device, so a later line keeps, places or
        // collides against it as against the line.
        while vouchedOrdersFolded < vouchedWords.orders.count, vouchedWords.orders[vouchedOrdersFolded].at <= i {
            let o = vouchedWords.orders[vouchedOrdersFolded]
            vouchedOrdersFolded += 1
            cost?.orderSteps += o.sequence.count
            arrange(o.sequence, opId: o.witness, device: o.device)
        }
    }

    /// Folds one op. `isReMint` is a later `.bootstrap` (first-bootstrap-wins).
    private mutating func fold(_ op: Op, appliesToManuscript: Bool, isReMint: Bool) {
        guard step2Log else { return foldOld(op, appliesToManuscript: appliesToManuscript, isReMint: isReMint) }
        position += 1
        if isReMint { return foldReMint(op, appliesToManuscript: appliesToManuscript) }
        let step2 = op.orderRule != nil
        let toldRule = (op.orderRule ?? 0) >= Op.toldOrderRule
        let judging = appliesToManuscript ? op.toldJudging : nil
        let told = judging == .change
        // A revert under the rule (a Reopen & Revert, plan 4 Task 4; a
        // checkpoint revert or a rewind, the lead's ruling of 2026-12-13)
        // records the words it replaced unseen as a told change does, but it
        // is not a continuation: it starts no lineage, is never held off as
        // typed-on-top, and ends a record only where its `prior` stands (R9).
        let toldRevert = judging == .revert
        // Remove This One's exact removal of a copy that later history
        // aliased onto an original (fix round 1, I1): its emptying of the
        // copy is not read onto the original. Empty for every other line.
        let exactAliased = Self.exactAliased(op, alias)
        // A first bootstrap's vouched ids (Edit Anyway where the original's
        // bootstrap has not arrived): their words are folded where their
        // witness sorts, never at this line. Empty for every other line.
        let vouchedHere = VouchedWords.ids(of: op)

        if appliesToManuscript {
            for change in op.changes {
                cost?.changes += 1
                var known: String?
                if visibleCursor < knownVisible.count {
                    known = knownVisible[visibleCursor]
                    visibleCursor += 1
                }
                if !exactAliased.isEmpty, exactAliased.contains(change.paragraphId) { continue }
                if !vouchedHere.isEmpty, vouchedHere.contains(change.paragraphId) { continue }
                // A creation (a split's new half included: marked `created`,
                // no `prior`) onto a slot whose standing words were typed on
                // top of exactly its words (they are in the slot's lineage) is
                // held off as typed on top, as a told change is (review I2,
                // the lead's I2' rule: clock skew put the creation after the
                // typing). A pure function of the two lines; no note.
                if step2, change.prior == nil, op.created?.contains(change.paragraphId) == true,
                   let k = existingSlot(change.paragraphId),
                   lineage[k].contains(known ?? Deriver.visibleText(change.next)) {
                    step2TextAt[k] = position
                    continue
                }
                // A deletion's emptying over words its writer never saw
                // (RULING-68; the lead's ruling (a) of 2026-12-17): the line
                // empties the paragraph and removes it, witnessed by itself,
                // so it saw the words its `prior` names. Where others stand
                // (a change it never saw sorts first) the emptying is held
                // off, so the removal, judged by the line's words (""), does
                // not cover; any later change spends it (`isSpent`). Before,
                // the emptying overwrote them unrecorded (rule 3 records no
                // emptying) and the removal covered. A join's emptying of the
                // absorbed paragraph is held off the same way; the join still
                // wins and is not spent, and the unseen words are held on the
                // survivor as an absorbed version (RULING-75). Typing then
                // deleting in one line is not held off: it is judged as the
                // same typing and deletion written as two lines are.
                if told, let prior = change.prior, (known ?? Deriver.visibleText(change.next)).isEmpty,
                   let k = existingSlot(change.paragraphId), visibles[k] != Deriver.visibleText(prior),
                   (op.removed ?? []).contains(where: {
                       !$0.isExact && !$0.isGuess && original($0.paragraphId) == original(change.paragraphId)
                           && ($0.witness == op.opId || $0.into != nil)
                   }) {
                    continue
                }
                var priorVisible: String?
                if toldRevert, let prior = change.prior {
                    known = noteReplaced(by: change, prior: Deriver.visibleText(prior), in: op.opId,
                                         visible: known, isRevert: true).visible
                }
                if told, let prior = change.prior {
                    priorVisible = Deriver.visibleText(prior)
                    let undoesAJoin = step2 && joinedOutBy[original(change.paragraphId)] != nil
                        && op.restored?.contains(change.paragraphId) == true
                    let note = noteReplaced(by: change, prior: priorVisible!, in: op.opId, visible: known,
                                            undoesAJoin: undoesAJoin)
                    known = note.visible
                    if let k = note.typedOnTop {
                        // The standing version was typed on top of this one:
                        // it stands; the line counts for all else it carries.
                        if step2 { step2TextAt[k] = position }
                        continue
                    }
                }
                // An alias's slot is its root's: the change lands there.
                let ends: EndsRecords = !toldRule ? .never
                    : told ? .always
                    : .ifPriorStands(change.prior.map(Deriver.visibleText))
                let k = foldText(change.next, of: change.paragraphId, at: op.opId, visible: known,
                                 writerPrior: priorVisible, endsRecords: ends)
                if step2 {
                    step2TextAt[k] = position
                } else {
                    oldGaveText[k] = true
                    if latestOldOrder == nil { oldTextBeforeAnyOrder[k] = true }
                }
            }
        }

        if step2 {
            if let created = op.created { markedCreated.formUnion(created) }
            // The records are read only on a line at the rule that writes them.
            let records = (op.orderRule ?? 0) >= Op.recordedOrderRule
            if let removed = op.removed {
                for r in removed {
                    removals.append((op.opId, r.paragraphId, r.witness, r.isExact,
                                     records ? r.into : nil, records && r.isGuess))
                    lastRecordedRemoval[original(r.paragraphId)] = records && op.arrangedRecord != nil ? op : nil
                    if records, r.into != nil {
                        joinedOutBy[original(r.paragraphId)] = op.opId
                    } else {
                        joinedOutBy[original(r.paragraphId)] = nil
                    }
                }
            }
            if records, let splits = op.splits { splitRecords.append(contentsOf: splits.map { (op.opId, $0) }) }
            if records, appliesToManuscript {
                let guessed = Set(op.guessed ?? [])
                for id in guessed { guessedMarks[id] = op.opId }
                let guessRemovals = (op.removed ?? []).filter(\.isGuess)
                if !guessRemovals.isEmpty, let created = op.created, !created.isEmpty {
                    var minted: [(id: String, visible: String, guessed: Bool)] = []
                    for id in created {
                        if let change = op.changes.last(where: { $0.paragraphId == id }) {
                            minted.append((id, Deriver.visibleText(change.next), guessed.contains(id)))
                        }
                    }
                    if !minted.isEmpty {
                        guessLines.append((op.opId, guessRemovals.map { ($0.paragraphId, $0.witness, $0.into) },
                                           minted))
                    }
                }
            }
            if let restored = op.restored {
                for pid in restored {
                    latestRestore[pid] = op.opId
                    joinedOutBy[original(pid)] = nil
                }
            }
        }

        guard let s = op.sequence else { return }
        // Junk-bootstrap guard: earlier builds wrote a `.bootstrap` with
        // `sequence: []` and `changes: []` when a doc opened against a
        // momentarily-empty `.md`. It orders nothing. A writer deleting every
        // paragraph writes a typing burst, which this guard leaves alone.
        if op.kind == .bootstrap && s.isEmpty { return }
        // An order line recording the order it started from (rule 5; plan
        // 2a Task 4) arranges only where it rearranged that order. A line
        // with no `arrangedFrom` arranges whatever its rule, as always.
        if step2, (op.orderRule ?? 0) >= Op.recordedOrderRule, let record = op.arrangedRecord, !arrangements.isEmpty {
            if let places = placesKeepingItsBase(record, line: s, restored: op.restored ?? []) {
                if !places.isEmpty { placements.append((arrangements.count, s, places)) }
                return
            }
            // The expansion's steps (M-N1): the line, and each id put back.
            cost?.orderSteps += s.count + (record.put?.count ?? 0) + (record.full?.count ?? 0)
            let base = record.expanded(against: op.sequence)
            guard arranges(s, from: base, restored: op.restored ?? [], opId: op.opId, device: op.device) else { return }
        } else if op.kind == .checkpointRestore, !openCollisions.isEmpty {
            // A checkpoint revert, a rewind or their ⌘Z (RULING-74: never
            // recorded) is its writer choosing another order there: the
            // notes offering that device's older order end (N2, fix round
            // 2). A plain line with no record (the phone's, Bootstrap's, an
            // older build's) is no such act and ends nothing here.
            openCollisions.removeAll { $0.collision.replacedDevice == op.device }
        }
        arrange(s, opId: op.opId, device: op.device)
        if !step2 {
            latestOldOrder = s
            latestOldOrderAt = position
        }
    }

    /// `s` (written by `opId` on `device`) is now the arrangement standing.
    private mutating func arrange(_ s: [String], opId: String, device: String) {
        sequence = s
        sequenceWasExplicit = true
        arrangements.append(s)
        arrangementIds.append(opId)
        arrangementDevices.append(device)
        if !openCollisions.isEmpty {
            // The other order stands again (Use The Other Order, a revert to
            // it, any line that writes it): its collision ends.
            let orders = self.orders
            openCollisions.removeAll { orders.compare($0.other, s).keeps }
        }
    }

    /// **An order line with `arrangedFrom`** (rule 5; plan 2a Task 4; design
    /// part 6; D2, D5). The line is compared with its base B over the ids
    /// both hold, read through the aliases:
    /// - It keeps B's relative order (its writer added, deleted, split or
    ///   joined, but moved nothing): it places only the ids B did not hold,
    ///   each after its nearest member predecessor in the line, and arranges
    ///   nothing (answers false). An addition never undoes another device's
    ///   move.
    /// - It rearranged B: it arranges (answers true). An open collision ends
    ///   where B keeps its replaced order (the writer saw that order and
    ///   moved on from it), or where the writer is the replaced order's
    ///   device (fix round 2, N2: it chose another order there, whatever its
    ///   base; so a device has at most one open note, the one whose standing
    ///   line replaced its newest arrangement). A base keeping S says
    ///   nothing about the replaced order on another device (fix round 1,
    ///   C1: the device that wrote S rearranging on has that base too). If the
    ///   arrangement standing (S) does not keep B, S rearranged B too: the
    ///   line records an `OrderCollision` holding S, unless the line keeps
    ///   S's relative order (both made the same move: nothing was replaced),
    ///   or S is the line's own device's (fix round 3: a device cannot
    ///   disagree with itself; under a clock that stepped back, the order
    ///   that sorts later stands), or B is an order this device cannot account for (I1: it keeps no
    ///   earlier arrangement, so B's own move is held; no note until it
    ///   lands).
    /// "Keeps" is judged over the ids both orders hold, so two orders
    /// sharing at most one id keep each other (M1: a chapter mostly deleted
    /// on one side ends or suppresses a note about paragraphs gone).
    /// Called only while an arrangement stands: with none, the line has
    /// nothing to keep and arranges.
    /// **A line that keeps its base, read off its record without expanding
    /// it** (re-review M-N1). Where no id the record puts back is on the line,
    /// every id both hold is on the common run, so the line keeps its base's
    /// order and the paragraphs it places are exactly the ids it `drop`s, at
    /// their places on the line: `compare(line, base, places: true)`'s answer,
    /// without the base. Nil (expand and compare) for a whole base, a line
    /// that returns paragraphs (B′ needs the base), more than `fewIds` ids
    /// dropped and put, or any id an alias touches. O(line × few) comparisons.
    private func placesKeepingItsBase(_ record: ArrangedBase, line: [String], restored: [String])
        -> [(position: Int, id: String)]? {
        guard record.full == nil, restored.isEmpty else { return nil }
        let drop = record.drop ?? [], put = record.put ?? []
        guard drop.count + put.count <= ArrangedBase.fewIds else { return nil }
        if !aliasTouched.isEmpty, (drop + put.map(\.id)).contains(where: aliasTouched.contains)
            || line.contains(where: aliasTouched.contains) { return nil }
        cost?.orderSteps += line.count * (drop.count + put.count)
        for p in put where line.contains(p.id) { return nil }
        var places: [(position: Int, id: String)] = []
        for id in drop {
            guard let i = line.firstIndex(of: id) else { return nil }
            places.append((i, id))
        }
        return places.sorted { $0.position < $1.position }
    }

    private mutating func arranges(_ line: [String], from recorded: [String], restored: [String],
                                   opId: String, device: String) -> Bool {
        let orders = self.orders
        let base = withReturns(recorded, line: line, restored: restored)
        let kept = orders.compare(line, base, places: true)
        if kept.keeps {
            if !kept.places.isEmpty { placements.append((arrangements.count, line, kept.places)) }
            return false
        }
        let standing = arrangements.last!
        openCollisions.removeAll { $0.collision.replacedDevice == device || orders.compare($0.other, base).keeps }
        if arrangementDevices.last! != device, !orders.compare(standing, base).keeps,
           !orders.compare(standing, line).keeps, accountsFor(base, orders) {
            openCollisions.append((OrderCollision(otherOrder: originals(standing), replaced: arrangementIds.last!,
                                                  replacedDevice: arrangementDevices.last!, replacedBy: opId),
                                   standing, line))
        }
        return true
    }

    /// **A returning line's base, with its returns in it** (Task 6 review
    /// I1). A line that brings back paragraphs (`restored`) its recorded
    /// base B lacks (a ⌘Z of a saved deletion, a paste of a paragraph cut
    /// in an earlier save) is compared against B′: B with each such
    /// paragraph inserted after its nearest predecessor among B's ids in
    /// the arrangement standing when the line folds (else at the front), in
    /// that arrangement's order. So a return to its old place keeps B′ and
    /// only places, as today (a peer's unseen move stands), and a return
    /// elsewhere is a move: it arranges, and the collision test runs against
    /// B′, in both sort orders. A paragraph the standing arrangement does
    /// not name stays out of B′ (it is placed). Pure: the line, its record
    /// and the standing arrangement, all from the sorted log; B′ is never
    /// written. O(line + arrangement), and only on a returning line.
    private func withReturns(_ base: [String], line: [String], restored: [String]) -> [String] {
        guard !restored.isEmpty, let standing = arrangements.last else { return base }
        func root(_ id: String) -> String { alias[id] ?? id }
        let inBase = Set(base.map(root)), onLine = Set(line.map(root))
        var returning = Set(restored.map(root)).filter { onLine.contains($0) && !inBase.contains($0) }
        guard !returning.isEmpty else { return base }
        var after: [String: [String]] = [:], atFront: [String] = []
        var placed: Set<String> = []
        // Re-review N1: where the writer last saw it, read off the newest
        // line that removed it with a record (its base): after the nearest
        // id before it there that this base holds. The standing arrangement
        // answers only for a return with no recorded removal (an old
        // build's, or one not handed), and heals when it arrives.
        for r in restored.map(root) where returning.contains(r) {
            guard let removal = lastRecordedRemoval[r], let seen = removal.arrangedFrom,
                  let i = seen.firstIndex(where: { root($0) == r }) else { continue }
            cost?.orderSteps += seen.count
            let p = seen[..<i].last { inBase.contains(root($0)) }.map(root)
            if let p { after[p, default: []].append(r) } else { atFront.append(r) }
            placed.insert(r)
        }
        returning.subtract(placed)
        cost?.orderSteps += standing.count + base.count
        var predecessor: String?
        for id in standing where !returning.isEmpty {
            let r = root(id)
            if inBase.contains(r) {
                predecessor = r
            } else if returning.contains(r), placed.insert(r).inserted {
                if let p = predecessor { after[p, default: []].append(r) } else { atFront.append(r) }
            }
        }
        guard !placed.isEmpty else { return base }
        var out = atFront
        for id in base {
            out.append(id)
            if let xs = after.removeValue(forKey: root(id)) { out += xs }
        }
        return out
    }

    /// **Whether a base is an order this device could have seen** (fix
    /// round 1, I1; fix round 2, N1): it keeps some counted arrangement
    /// before the one standing that shares at least two ids with it. A page
    /// keeps the order of the arrangement that stood under it (placed
    /// paragraphs only hang between its ids), so a base from no handed
    /// arrangement is a page whose own move is held. An arrangement sharing
    /// fewer than two ids keeps every base vacuously (a chapter born in
    /// Maugham starts as a line naming one paragraph, and grows by placing)
    /// and is passed over. Newest first, a run of equal consecutive
    /// arrangements read once (an older build wrote the whole order on
    /// every burst; `resolveOrder` skips them too), at most 64 distinct
    /// ones; past that, yes (err toward telling: a device apart for more
    /// than 64 of the other's distinct rearrangements).
    ///
    /// Residual (fix round 3, kept): an older arrangement that predates the
    /// paragraph a held move moved can keep the base, so the interim false
    /// note returns. Mint [a,b]; the laptop adds c, an arrangement [a,b,c]
    /// (no record, or a placing line followed by a laptop move [a,c,b]); the
    /// desktop moves c up ([c,a,b], held) then b up from it: handed without
    /// the held line, the mint keeps [c,a,b] and the laptop's order is
    /// offered until the held line lands. Requiring every base id an
    /// arrangement lacks to have been placed after it hides a true note for
    /// good: the laptop places x after a; the desktop, unseen, moves c up;
    /// from the page [c,a,x,b] the phone moves, and the laptop, not having
    /// seen it, moves: the desktop's move lacks x, placed before it, so the
    /// phone's move would never be told.
    private func accountsFor(_ base: [String], _ orders: OrderComparer) -> Bool {
        let baseIds = Set(base.map { alias[$0] ?? $0 })
        cost?.orderSteps += base.count
        var k = arrangements.count - 2
        var looked = 0
        while k >= 0 {
            let candidate = arrangements[k]
            cost?.orderSteps += 1
            if candidate == arrangements[k + 1] { k -= 1; continue }
            if looked == 64 { return true }
            looked += 1
            var shared = 0
            for id in candidate where baseIds.contains(alias[id] ?? id) {
                shared += 1
                if shared == 2 { break }
            }
            cost?.orderSteps += candidate.count
            if shared == 2, orders.compare(candidate, base).keeps { return true }
            k -= 1
        }
        return false
    }

    private var orders: OrderComparer { OrderComparer(alias: alias, aliasTouched: aliasTouched, cost: cost) }

    /// `OrderComparer.compare`, for tests: whether `a` keeps `b`'s relative
    /// order over the ids both hold through `aliases`, and the ids of `a`
    /// that `b` does not hold, with their positions.
    static func compareOrders(_ a: [String], _ b: [String], aliases: [String: String])
        -> (keeps: Bool, places: [(position: Int, id: String)]) {
        OrderComparer(alias: aliases, aliasTouched: Set(aliases.keys).union(aliases.values), cost: nil).compare(a, b, places: true)
    }

    /// **Two orders compared over the ids both hold, read through the
    /// aliases** (plan 2a Task 4). Linear in the two orders, and in the
    /// common case (an order line beside the order it was arranged from)
    /// hashing only where they differ: their common prefix and suffix are the
    /// same ids in the same places on both sides, so only the middles can
    /// disagree, unless a middle id is or has an alias (an alias beside its
    /// root in one order reads as one id): then both orders are read whole.
    private struct OrderComparer {
        let alias: [String: String]
        let aliasTouched: Set<String>
        let cost: DeriveCost?

        /// Whether `a` keeps `b`'s relative order over the ids both hold;
        /// with `places`, and only when it does, also each id of `a` (an
        /// original's, once) that `b` does not hold, with its position in
        /// `a`. Paragraph ids in one order never repeat.
        func compare(_ a: [String], _ b: [String], places: Bool = false)
            -> (keeps: Bool, places: [(position: Int, id: String)]) {
            var lo = 0
            let shorter = min(a.count, b.count)
            while lo < shorter && a[lo] == b[lo] { lo += 1 }
            var ha = a.count, hb = b.count
            while ha > lo && hb > lo && a[ha - 1] == b[hb - 1] { ha -= 1; hb -= 1 }
            cost?.orderSteps += lo + (a.count - ha)
            let plain = alias.isEmpty
            func touches(_ id: String) -> Bool { aliasTouched.contains(id) }
            if let found = merged(a, lo, ha, b, lo, hb) {
                // Ids only one side holds, a few, none of them an alias or
                // aliased: exact as written.
                if plain || !(found.onlyA.contains { touches(a[$0]) } || found.onlyB.contains { touches(b[$0]) }) {
                    if found.moved { return (false, []) }
                    return (true, places ? found.onlyA.map { ($0, a[$0]) } : [])
                }
            } else if turned(a, lo, ha, b, lo, hb), plain || !a[lo..<ha].contains(where: touches) {
                return (false, [])
            }
            cost?.orderSteps += (ha - lo) + (hb - lo)
            if plain || !(a[lo..<ha].contains(where: touches) || b[lo..<hb].contains(where: touches)) {
                return walk(a, from: lo, to: ha, against: b[lo..<hb], places: places, read: nil)
            }
            cost?.orderSteps += a.count + b.count
            return walk(a, from: 0, to: a.count, against: b[...], places: places, read: { alias[$0] ?? $0 })
        }

        /// **Scattered additions and deletions, without hashing.** The
        /// middles `a[i0..<ha]` and `b[j0..<hb]` walked side by side: equal
        /// ids pair; an id the other side lacks here is passed over when the
        /// next id pairs (one look ahead, either side or both). Nil when that
        /// cannot go on or passes over more than 32 ids. Otherwise the ids
        /// passed over on each side, and whether one id was passed over on
        /// both (it moved: some pair is out of order). Exact: when `a` keeps
        /// `b`'s order, the next shared id is the same on both sides, so a
        /// shared id is never passed over; so an id passed over on both sides
        /// means it does not, and none means every shared id paired in order.
        private func merged(_ a: [String], _ i0: Int, _ ha: Int, _ b: [String], _ j0: Int, _ hb: Int)
            -> (onlyA: [Int], onlyB: [Int], moved: Bool)? {
            let cap = 32
            var i = i0, j = j0
            var onlyA: [Int] = [], onlyB: [Int] = []
            while i < ha && j < hb {
                cost?.orderSteps += 1
                if a[i] == b[j] { i += 1; j += 1; continue }
                if i + 1 < ha && a[i + 1] == b[j] {
                    onlyA.append(i); i += 1
                } else if j + 1 < hb && a[i] == b[j + 1] {
                    onlyB.append(j); j += 1
                } else if i + 1 < ha && j + 1 < hb && a[i + 1] == b[j + 1] {
                    onlyA.append(i); onlyB.append(j); i += 1; j += 1
                } else {
                    return nil
                }
                if onlyA.count + onlyB.count > cap { return nil }
            }
            guard (ha - i) + (hb - j) + onlyA.count + onlyB.count <= cap else { return nil }
            onlyA.append(contentsOf: i..<ha)
            onlyB.append(contentsOf: j..<hb)
            cost?.orderSteps += onlyA.count * onlyB.count
            let moved = onlyA.contains { x in onlyB.contains { a[x] == b[$0] } }
            return (onlyA, onlyB, moved)
        }

        /// **A paragraph or a block moved**: the middle `a[lo..<ha]` is
        /// `b[lo..<hb]` turned (a rotation, not the identity, for their first
        /// ids differ), so some pair is out of order. Plain comparisons only.
        private func turned(_ a: [String], _ lo: Int, _ ha: Int, _ b: [String], _ j0: Int, _ hb: Int) -> Bool {
            let m = ha - lo
            guard m >= 2, m == hb - j0, let r = (j0 + 1..<hb).first(where: { b[$0] == a[lo] }) else { return false }
            var j = r
            cost?.orderSteps += 2 * m
            for i in lo..<ha {
                if a[i] != b[j] { return false }
                j = j + 1 == hb ? j0 : j + 1
            }
            return true
        }

        /// `a[from..<to]` against `b`, both read by `read` (nil: as
        /// written, where no id repeats); a repeated reading keeps its first
        /// place.
        private func walk(_ a: [String], from: Int, to: Int, against b: ArraySlice<String>, places: Bool,
                          read: ((String) -> String)?) -> (keeps: Bool, places: [(position: Int, id: String)]) {
            var at: [String: Int] = [:]
            at.reserveCapacity(b.count)
            for id in b { let o = read?(id) ?? id; if at[o] == nil { at[o] = at.count } }
            var seen: Set<String> = []
            var last = -1
            var keeps = true
            var out: [(position: Int, id: String)] = []
            for i in from..<to {
                let o = read?(a[i]) ?? a[i]
                if read != nil { guard seen.insert(o).inserted else { continue } }
                if let p = at[o] {
                    if p < last { keeps = false; break }
                    last = p
                } else if places {
                    out.append((i, o))
                }
            }
            return (keeps, out)
        }
    }

    /// A log with no step-2 line: exactly the pre-step-2 deriver (a re-mint
    /// keeps its text and loses its order), plus `latestChange`.
    private mutating func foldOld(_ op: Op, appliesToManuscript: Bool, isReMint: Bool) {
        if appliesToManuscript {
            for change in op.changes {
                cost?.changes += 1
                _ = foldText(change.next, of: change.paragraphId, at: op.opId, visible: nil)
            }
        }
        guard let s = op.sequence, !isReMint else { return }
        if op.kind == .bootstrap && s.isEmpty { return }
        sequence = s
        sequenceWasExplicit = true
    }

    /// The told rule, before a told-rule change with a `prior` is applied,
    /// when the paragraph's slot exists and the change's visible `prior` is
    /// not the words that stand (else nothing happens here):
    /// 1. A change (not a revert) whose visible `next` is its visible
    ///    `prior` changes no visible words: a move's or a return's
    ///    restatement, or markup alone. It is held off (the answer names the
    ///    slot, so it is not applied and its markup does not land), records
    ///    nothing and lapses nothing: it returns before step 2. The
    ///    `restored` mark is not read.
    /// 2. An open record whose words are its `prior` lapses (its writer had
    ///    them).
    /// 3. Unless the change empties the paragraph, its words are the
    ///    standing ones, or the standing version is empty (no one's words): if the standing version was typed on top of this
    ///    change's words (they are in its `lineage`: RULING-70 amended,
    ///    ruling R7, any depth) the answer names the slot and the change is
    ///    not applied; otherwise the standing words are recorded as replaced.
    /// Also answers the change's visible text when it computed it, else
    /// `visible`.
    ///
    /// `undoesAJoin` (fix round 2, the lead's ruling under RULING-70): a
    /// told line restoring a paragraph a join holds out (⌘Z of the join,
    /// saved) is its writer's own told line, written without the words it
    /// did not see. It stands even where it restates its `prior` (rule 1 is
    /// not asked) or the standing words were typed on top of it (rule 3's
    /// exception is not asked), and the standing words, which the join was
    /// holding, are recorded as replaced on the returned paragraph.
    ///
    /// `isRevert` (a told-rule Reopen & Revert, plan 4 Task 4; a checkpoint
    /// revert, a rewind or their ⌘Z, the lead's ruling of 2026-12-13): a revert puts
    /// back words from before an accept, so they can sit in the standing
    /// version's lineage though that version was usually not typed on the
    /// revert; the typed-on-top exception is not asked and the revert is
    /// always applied (a question for Denver). Under clock skew it can have
    /// been: a Mac stamping behind types on the revert it received, its line
    /// sorts first, and the revert, folded after, takes that typing off the
    /// page into a note. A revert always records the standing words, and
    /// a record already holding them is replaced by the new one (the
    /// controller's ruling, fix round 1): an answer to the old record (a
    /// Keep This) does not settle the new one, whose id differs.
    private mutating func noteReplaced(
        by change: Op.ParagraphChange, prior priorVisible: String, in opId: String, visible: String?,
        isRevert: Bool = false, undoesAJoin: Bool = false
    ) -> (visible: String?, typedOnTop: Int?) {
        guard let k = existingSlot(change.paragraphId) else { return (visible, nil) }
        let standing = visibles[k]
        guard priorVisible != standing else { return (visible, nil) }
        let next = visible ?? Deriver.visibleText(change.next)
        // A change of no visible words (a move's or a return's restatement,
        // or markup alone; the `restored` mark is not read) over words its
        // writer had not seen is held off like a version typed on top of,
        // lapsing and recording nothing (recorded, not guessed, plan 1: the
        // revert across a merge).
        if !isRevert && !undoesAJoin && next == priorVisible { return (next, k) }
        open[k]?.removeAll { $0.visible == priorVisible }
        // An empty standing version is no one's words: nothing to record
        // (the lead's ruling of 2026-12-17).
        guard !next.isEmpty && next != standing && !standing.isEmpty else { return (next, nil) }
        if isRevert {
            open[k]?.removeAll { $0.visible == standing }
        } else if !undoesAJoin, lineage[k].contains(next) {
            return (next, k)
        }
        let record = ReplacedVersion(
            paragraphId: ids[k], replacedText: texts[k], replaced: latest[k],
            replacedBy: opId, replacingText: change.next)
        open[k, default: []].append((record, standing, next))
        return (next, nil)
    }

    /// A paragraph's slot, read through the aliases, without making one.
    private func existingSlot(_ pid: String) -> Int? {
        if let k = slot[pid] { return k }
        return alias[pid].flatMap(existingSlot)
    }

    /// Whether a change that alters replaced words standing again ends
    /// their record (rulings R6, R9; R9 corrected 2026-12-09, whole-branch
    /// review C1).
    enum EndsRecords {
        /// An untold line (an old build): it cannot say what it saw.
        case never
        /// A told typing or accept change: had it not seen the standing
        /// words, `noteReplaced` made its own record of them first.
        case always
        /// Any other kind on a told-rule line (a revert, which made its own
        /// record first where its `prior` was not them; a restore, which
        /// records nothing; a
        /// re-mint, carrying no `prior`, passes `.never`): only when its
        /// writer had the standing words in front of it, its visible `prior`
        /// (nil: none) being them.
        case ifPriorStands(String?)
    }

    /// Applies one text change; answers the paragraph's slot. `visible`,
    /// when the pre-pass already computed it, saves computing it again.
    /// `writerPrior` is the change's visible `prior` on a told-rule typing or
    /// accept line (it extends or starts `lineage`); `endsRecords` says
    /// whether the change ends a record whose words stand (rulings R6, R9).
    private mutating func foldText(
        _ next: String, of pid: String, at opId: String, visible: String?, writerPrior prior: String? = nil,
        endsRecords: EndsRecords = .never
    ) -> Int {
        guard let k = slot[pid] else {
            // An alias: whenever its line sorts, it lands on the root's slot.
            if let o = alias[pid] {
                let k = foldText(next, of: o, at: opId, visible: visible, writerPrior: prior,
                                 endsRecords: endsRecords)
                slot[pid] = k
                return k
            }
            let k = ids.count
            slot[pid] = k
            ids.append(pid)
            texts.append(next)
            visibles.append(visible ?? Deriver.visibleText(next))
            latest.append(opId)
            wordsMovedAt.append((nil, nil))
            lineage.append(prior.map { [$0] } ?? [])
            step2TextAt.append(-1)
            oldGaveText.append(false)
            oldTextBeforeAnyOrder.append(false)
            return k
        }
        guard texts[k] != next else { return k }
        texts[k] = next
        let v = visible ?? Deriver.visibleText(next)
        if visibles[k] != v {
            // Ruling R6: replaced words that stand again and are now changed
            // were replaced by a later act; their record goes, unless this
            // change puts the replacing version back (the collision stands):
            // the version the record last followed (`advanceRecords`), which
            // is what Use The Other's ⌘Z writes, not the collision's own
            // `next` once the writer typed on it.
            // Ruling R9: only a change that saw them. A told typing or accept
            // change would have made its own record had it not; any other
            // kind on a told-rule line (a revert, a restore) only when its
            // `prior` is them (corrected 2026-12-09: a stale phone revert
            // after Use The Other left the chosen words in History alone).
            // An untold line (an old build) leaves the record to show again.
            if open[k] != nil {
                let standing = visibles[k]
                let ends: Bool
                switch endsRecords {
                case .never: ends = false
                case .always: ends = true
                case .ifPriorStands(let p): ends = p == standing
                }
                if ends { open[k]!.removeAll { $0.visible == standing && $0.replacing != v } }
            }
            if let prior {
                if prior == visibles[k] {
                    lineage[k].append(prior)
                    advanceRecords(k, from: prior, to: v, next: next)
                } else {
                    lineage[k] = [prior]
                }
            } else {
                lineage[k].removeAll()
            }
            visibles[k] = v
            latest[k] = opId
            if wordsMovedAt[k].newest != opId { wordsMovedAt[k] = (opId, wordsMovedAt[k].newest) }
        }
        return k
    }

    /// **A record follows its replacing version** (Denver, 2026-12-06; final
    /// review I2). A told typing or accept change whose visible `prior` is
    /// the standing text `standing` (its writer had it in front of them)
    /// moves every open record whose replacing text is `standing` on to the
    /// change's words, so Use The Other stays offered while the page moved
    /// on only by such changes. Not a record whose replaced words this
    /// change puts back (Use The Other itself: the record keeps the version
    /// its ⌘Z returns to). The record's identity (`replaced`, `replacedBy`)
    /// never moves; only `replacingText`. Notes only: the page is untouched.
    private mutating func advanceRecords(_ k: Int, from standing: String, to v: String, next: String) {
        guard var records = open[k] else { return }
        for i in records.indices where records[i].replacing == standing && records[i].visible != v {
            let r = records[i].record
            records[i] = (ReplacedVersion(paragraphId: r.paragraphId, replacedText: r.replacedText,
                                          replaced: r.replaced, replacedBy: r.replacedBy, replacingText: next),
                          records[i].visible, v)
        }
        open[k] = records
    }

    // MARK: - Re-mints in the fold

    private func original(_ id: String) -> String { Self.original(id, alias) }

    /// The ids `op` removes exactly (`Op.Removal.isExact`) that alias onto
    /// an original: its changes to them are not read onto the original.
    static func exactAliased(_ op: Op, _ alias: [String: String]) -> Set<String> {
        guard !alias.isEmpty, let removed = op.removed else { return [] }
        var out: Set<String> = []
        for r in removed where r.isExact && alias[r.paragraphId] != nil { out.insert(r.paragraphId) }
        return out
    }

    private static func original(_ id: String, _ alias: [String: String]) -> String {
        alias.isEmpty ? id : (alias[id] ?? id)
    }

    /// An order read through the aliases; a name repeated by the reading
    /// (an alias beside its root) keeps its first place.
    private func originals(_ order: [String]) -> [String] {
        guard !alias.isEmpty else { return order }
        var seen: Set<String> = []
        return order.compactMap { id in
            let o = alias[id] ?? id
            return seen.insert(o).inserted ? o : nil
        }
    }

    /// A re-mint in a step-2 log, aligned already (`ReMintPlan`). Its order
    /// never arranges (first-bootstrap-wins). An aliased paragraph's text is
    /// never applied: the root's own words, older or newer, stand.
    private mutating func foldReMint(_ op: Op, appliesToManuscript: Bool) {
        guard appliesToManuscript else { return }
        let step2 = op.orderRule != nil
        let r = reMintsFolded
        reMintsFolded += 1
        let copy = ReMintPlan.copy(of: op)
        let skip = r < skipText.count ? skipText[r] : []
        let mintedHere = r < minted.count ? minted[r] : []
        // A vouched id (plan 2a Task 5) is the original's own: its words are
        // folded where its witness sorts (`VouchedWords`), never here. The
        // re-mint's mark counts as its creation, so it stands where the
        // root's creation has not arrived, as today's fresh copy would; and
        // its order places it.
        let vouchedHere = VouchedWords.ids(of: op)
        var places: [(position: Int, id: String)] = []
        if step2, !vouchedHere.isEmpty {
            for (position, item) in copy.enumerated() where vouchedHere.contains(item.id) {
                markedCreated.insert(item.id)
                places.append((position, item.id))
            }
        }
        for (position, (id, text)) in copy.enumerated() where !skip.contains(id) {
            let isNew = slot[id] == nil && alias[id] == nil
            let k: Int
            if !isNew, mintedHere.contains(id), let existing = slot[id] {
                // A line under this minted id sorted before its re-mint
                // (clock skew): that line's words stand.
                k = existing
            } else {
                // A re-mint's text carries no `prior`: it never says it saw
                // the words a record holds, so it ends none (R9).
                k = foldText(text, of: id, at: op.opId, visible: nil)
            }
            if step2 {
                if mintedHere.contains(id) { markedCreated.insert(id) }
                step2TextAt[k] = position
            } else {
                oldGaveText[k] = true
                if latestOldOrder == nil { oldTextBeforeAnyOrder[k] = true }
            }
            if isNew { places.append((position, id)) }
        }
        if !places.isEmpty { placements.append((arrangements.count, copy.map(\.id), places)) }
        // RULING-72: a copy paragraph this re-mint minted and could not
        // match by its words stays under its own id, and may repeat an
        // original. Only under the words-only rule (R-B), and only the
        // re-mint's own paragraphs (R-G).
        if (op.orderRule ?? 0) >= Op.wordsOnlyReMintRule {
            for (id, _) in copy where mintedHere.contains(id) && alias[id] == nil {
                unmatched.append(UnmatchedCopy(paragraphId: id, reMintOpId: op.opId))
            }
        }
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
        let cover = self.cover()
        let members = cover.members
        for k in ids.indices where members.contains(ids[k]) {
            paragraphs[ids[k]] = texts[k]
            // An unhanded witness's words name their vouching bootstrap.
            latestChange[ids[k]] = vouchedWords.standIn(for: latest[k], root: ids[k]) ?? latest[k]
        }
        // Slots in first-appearance order, so the sort's input is fixed. A
        // record is owed while its paragraph is on the page and its words
        // are not (ruling R5); one made before a removal returns with a
        // restore. A paragraph the writer's own removal took off keeps its
        // records (the owner's ruling, 2026-12-17: the note survives its
        // paragraph's deletion), never one a guess or a join took (a join's
        // ride on its survivor as absorbed versions).
        let replaced = open.keys.sorted().filter { members.contains(ids[$0]) || cover.writerRemoved.contains(ids[$0]) }
            .flatMap { k in open[k]!.filter { $0.visible != visibles[k] }.map(\.record) }
            .sorted { ($0.replacedBy, $0.paragraphId) < ($1.replacedBy, $1.paragraphId) }
        let sequence = resolveOrder(of: members)
        let joinedInto = cover.joined.mapValues(\.survivor)
        let guessedInto = guessedSuccessors(cover, joinedInto: joinedInto)
        var guessedAt: [String: String] = [:]
        for (id, opId) in guessedMarks {
            let o = original(id)
            if guessedAt[o].map({ opId > $0 }) ?? true { guessedAt[o] = opId }
        }
        let splits = splitRecordsByParagraph()
        let homes = ParagraphHomes(
            aliases: alias, joinedInto: joinedInto,
            directHalves: splits.halves, splitLines: splits.lines,
            place: splits.halves.isEmpty ? [:] : Dictionary(sequence.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a }),
            guessedInto: guessedInto, guessLine: guessedInto.keys.reduce(into: [:]) { $0[$1] = cover.guessedOut[$1]?.opId },
            guessedAt: guessedAt, cost: cost)
        let unmatchedCopies = unmatched.filter { members.contains($0.paragraphId) }
        let guessed = guessedCopies(members: members, told: Set(unmatchedCopies.map(\.paragraphId)))
        let guessedRemovals = cover.guessedOut.compactMap { pid, guess -> GuessedRemoval? in
            guard guessedInto[pid] == nil, let k = slot[pid] else { return nil }
            return GuessedRemoval(paragraphId: pid, text: texts[k], cause: guess.opId)
        }.sorted { ($0.cause, $0.paragraphId) < ($1.cause, $1.paragraphId) }
        return Deriver.DerivedState(
            paragraphs: paragraphs, sequence: sequence, latestChange: latestChange,
            aliases: alias, replaced: replaced,
            paragraphsHoldingReplacedVersions: Set(open.compactMap { $0.value.isEmpty ? nil : ids[$0.key] }),
            unmatchedCopies: unmatchedCopies,
            homes: homes, absorbedVersions: absorbedVersions(cover, homes: homes),
            guessedCopies: guessed.copies, guessedRemovals: guessedRemovals, guessCrossings: guessed.crossings, guessPairs: guessed.pairs,
            orderCollisions: openCollisions.map(\.collision).sorted { $0.replacedBy < $1.replacedBy },
            orderVouch: orderVouch(cover))
    }

    /// **What a render of this state vouches for its order and membership**
    /// (plan 2a Task 5b; `DerivedState.orderVouch`): the arrangement standing
    /// (its line, or the line a stand-in is keyed on) and the removal holding
    /// off each paragraph a removal or a join holds off, by its root, sorted
    /// by id. Nil with no arrangement.
    /// The handed manuscript line `opId`, by binary search; nil when none.
    private func line(_ opId: String) -> Op? {
        var lo = 0, hi = sortedOps.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sortedOps[mid].opId < opId { lo = mid + 1 } else { hi = mid }
        }
        while lo < sortedOps.count, sortedOps[lo].opId == opId {
            if applies[lo] { return sortedOps[lo] }
            lo += 1
        }
        return nil
    }

    private func orderVouch(_ cover: Cover) -> Op.VouchedOrder? {
        guard let witness = arrangementIds.last, let device = arrangementDevices.last else { return nil }
        // Each paragraph's changing lines (by root; indices into `sortedOps`,
        // ascending, so by opId), built once and only when a held removal
        // its own line witnesses asks (measurements item 3: a walk of the
        // whole log per such removal made a derive quadratic).
        var changedAt: [String: [Int]]?
        func changingLines() -> [String: [Int]] {
            if let changedAt { return changedAt }
            var built: [String: [Int]] = [:]
            for (i, op) in sortedOps.enumerated() where applies[i] {
                var seen: Set<String> = []
                for c in op.changes {
                    let r = original(c.paragraphId)
                    if seen.insert(r).inserted { built[r, default: []].append(i) }
                }
            }
            changedAt = built
            return built
        }
        let removed = cover.heldOffBy.sorted { $0.key < $1.key }.map { pid, index -> Op.VouchedRemoval in
            let r = removals[index]
            var witness = r.witness
            if let line = line(r.opId) {
                witness = Op.VouchedRemoval.standInWitness(witness, line: line, paragraph: pid, root: original) {
                    // The forward walk's answer: the first line of the
                    // highest opId below the removal's line that changes it.
                    let list = changingLines()[pid] ?? []
                    var lo = 0, hi = list.count
                    while lo < hi {
                        let mid = (lo + hi) / 2
                        if sortedOps[list[mid]].opId < line.opId { lo = mid + 1 } else { hi = mid }
                    }
                    guard lo > 0 else { return nil }
                    var at = lo - 1
                    let top = sortedOps[list[at]].opId
                    while at > 0, sortedOps[list[at - 1]].opId == top { at -= 1 }
                    let op = sortedOps[list[at]]
                    guard let c = op.changes.last(where: { original($0.paragraphId) == pid }) else { return nil }
                    return (op.opId, c.next)
                }
            }
            return Op.VouchedRemoval(paragraph: pid, line: r.opId, witness: witness,
                                     into: r.into.map(original), guess: r.guess)
        }
        return Op.VouchedOrder(witness: witness, device: device, removed: removed)
    }

    /// **A guessed removal's likely successor holds its notes** (plan 2a
    /// Task 3): each paragraph only guesses took out whose newest guess names
    /// a successor (`into`, through the aliases) whose way home — through the
    /// joins that hold and the other successors — ends on the page. A way
    /// that ends off the page or loops holds nothing: that paragraph is a
    /// `GuessedRemoval` and its notes stay on it. Never a joined paragraph.
    private func guessedSuccessors(_ cover: Cover, joinedInto: [String: String]) -> [String: String] {
        var candidate: [String: String] = [:]
        for (pid, guess) in cover.guessedOut {
            if let into = guess.into, into != pid { candidate[pid] = into }
        }
        guard !candidate.isEmpty else { return [:] }
        // Along a way that ends on the page every edge ends there too, so
        // keeping exactly the candidates whose walk ends on the page is
        // closed under the walk (one answer, whatever the dictionary order).
        // Each walk stops where an earlier one ended (memoized), so a chain
        // of k guesses costs O(k), not O(k²) (fix round 1, M4).
        var endsOnPage: [String: Bool] = [:]
        var out: [String: String] = [:]
        for (pid, into) in candidate {
            var path = [pid]
            var onPath: Set<String> = [pid]
            var at = into
            var answer: Bool
            while true {
                cost?.homeSteps += 1
                if cover.members.contains(at) { answer = true; break }
                if let known = endsOnPage[at] { answer = known; break }
                guard let next = joinedInto[at] ?? candidate[at], onPath.insert(at).inserted else {
                    answer = false
                    break
                }
                path.append(at)
                at = next
            }
            for id in path { endsOnPage[id] = answer }
            if answer { out[pid] = into }
        }
        return out
    }

    /// **The crossing duplicate through the fallback** (M9-OL-058, RULING-72;
    /// plan 2a Task 3 and its fix round 1): on a rule-5 line, a guessed
    /// removal of X beside a paragraph M the same line minted, both standing.
    /// X is then a crossing (`guessCrossings`: a change to it can make or
    /// end a copy). M is a copy when the removal was JUDGED and did not
    /// cover — its witness line is handed, so X stands because its words
    /// moved on unseen (RULING-68) — or X was restored after the line (I1:
    /// a device missing the witness tells nothing); and the line marks M
    /// guessed or names it its likely successor (`into`); and M's words as
    /// the line minted them equal X's words now, or words a change X's
    /// removal never saw gave it (any change of X sorting after the
    /// witness). Plainly different words make no copy, named or not (I4, the
    /// lead's ruling pending Denver). So typing on in either afterwards does
    /// not end the note, as an unmatched copy's (R-G). An `into` naming a
    /// paragraph the line did not mint (paired by likeness) makes no copy:
    /// it had its own identity before the line. The note's line is the line
    /// that minted M, the same on every device that tells it. One per
    /// paragraph; none for a paragraph `told` already (an unmatched copy).
    private func guessedCopies(members: Set<String>, told: Set<String>)
        -> (copies: [UnmatchedCopy], crossings: Set<String>, pairs: Set<String>) {
        guard !guessLines.isEmpty else { return ([], [], []) }
        var restoredAt: [String: String] = [:]
        for (id, opId) in latestRestore {
            let o = original(id)
            if restoredAt[o].map({ opId > $0 }) ?? true { restoredAt[o] = opId }
        }
        var out: [UnmatchedCopy] = []
        var crossings: Set<String> = []
        var pairs: Set<String> = []
        var named = told
        for line in guessLines {
            for (raw, witness, into) in line.removed {
                let x = original(raw)
                guard members.contains(x), let kx = slot[x] else { continue }
                // The mints that could be a copy: standing, marked guessed or
                // named the successor, not told already.
                let candidates = line.minted.filter {
                    let m = original($0.id)
                    return m != x && members.contains(m) && !named.contains(m)
                        && ($0.guessed || into.map(original) == m)
                }
                guard !candidates.isEmpty else { continue }
                let restored = restoredAt[x].map { $0 >= line.opId } ?? false
                let seen = seenText(witness, x)
                guard restored || seen != nil else { continue }
                pairs.insert(x)
                var unseen: Set<String>?
                func seenUnseen(_ words: String) -> Bool {
                    if unseen == nil { unseen = unseenWords(of: x, after: witness) }
                    return unseen!.contains(words)
                }
                for (rawM, words, _) in candidates {
                    let m = original(rawM)
                    pairs.insert(m)
                    if seenUnseen(words) {
                        // Words a change after the witness gave X: the log
                        // keeps that change, so X's words now cannot end it.
                        out.append(UnmatchedCopy(paragraphId: m, reMintOpId: line.opId))
                        named.insert(m)
                    } else if words == visibles[kx] {
                        // X's words now (a restore brought them back): a
                        // change to X can end it.
                        out.append(UnmatchedCopy(paragraphId: m, reMintOpId: line.opId))
                        named.insert(m)
                        crossings.insert(x)
                    } else {
                        // Not a copy yet: a change to X can make it one.
                        crossings.insert(x)
                    }
                }
            }
        }
        return (out, crossings, pairs)
    }

    /// The visible words each manuscript change of `pid` (through the
    /// aliases) sorting after `witness` gave it: words a removal witnessed by
    /// `witness` never saw. A binary search, then a scan of the later lines;
    /// asked only for a guessed removal that did not cover.
    private func unseenWords(of pid: String, after witness: String) -> Set<String> {
        sortedOps.withUnsafeBufferPointer { ops in
            var lo = 0, hi = ops.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if ops[mid].opId <= witness { lo = mid + 1 } else { hi = mid }
            }
            var out: Set<String> = []
            for i in lo..<ops.count where applies[i] {
                for c in ops[i].changes where original(c.paragraphId) == pid {
                    out.insert(Deriver.visibleText(c.next))
                }
            }
            return out
        }
    }

    /// **What each join held** (RULING-75; Denver, D11): for each paragraph
    /// a join takes off the page that no plain removal took having seen its
    /// words, its latest words and each open replaced version, unless they
    /// are some join's witness words (on the page in its survivor) or empty,
    /// held on its home. Members only; sorted by join, absorbed, other.
    private func absorbedVersions(_ cover: Cover, homes: ParagraphHomes) -> [AbsorbedVersion] {
        var out: [AbsorbedVersion] = []
        for k in ids.indices {
            let pid = ids[k]
            guard let join = cover.joined[pid] else { continue }
            let survivor = homes.home(of: pid)
            guard cover.members.contains(survivor) else { continue }
            for held in heldWords(k, witnessed: cover.joinWitnesses[pid] ?? [],
                                  plainlyRemoved: cover.plainlyRemoved.contains(pid)) {
                out.append(AbsorbedVersion(survivor: survivor, absorbed: pid, otherText: held.text,
                                           joinedText: join.witnessText, join: join.opId, other: held.other))
            }
        }
        return out.sorted { ($0.join, $0.absorbed, $0.other) < ($1.join, $1.absorbed, $1.other) }
    }

    /// The rule-5 split records by paragraph (through the aliases): the
    /// halves cut directly off each, deduplicated and sorted, and each half's
    /// newest split line. One pass over the records (I4); the halves are read at
    /// depth only when a note asks (`ParagraphHomes.halfMoves(of:)`).
    private func splitRecordsByParagraph() -> (halves: [String: [String]], lines: [String: [String: String]]) {
        guard !splitRecords.isEmpty else { return ([:], [:]) }
        var direct: [String: Set<String>] = [:]
        var lines: [String: [String: String]] = [:]
        for (opId, record) in splitRecords {
            cost?.homeSteps += 1
            let from = original(record.from), into = original(record.into)
            guard from != into else { continue }
            direct[from, default: []].insert(into)
            if lines[from]?[into].map({ opId > $0 }) ?? true { lines[from, default: [:]][into] = opId }
        }
        return (direct.mapValues { $0.sorted() }, lines)
    }

    private func members() -> Set<String> {
        var unused: [String: Absence]?
        return members(explaining: &unused)
    }

    private func members(absences: inout [String: Absence]) -> Set<String> {
        var explained: [String: Absence]? = [:]
        let out = members(explaining: &explained)
        absences = explained ?? [:]
        return out
    }

    /// Rules 2, 2a and 3; with `absences` non-nil, also why each paragraph
    /// with text is not a member.
    private func members(explaining absences: inout [String: Absence]?) -> Set<String> {
        cover(explaining: &absences).members
    }

    /// Where a join's chain of survivors ends: on the page, at a plainly
    /// removed survivor, or nowhere it can hold.
    private enum JoinStatus { case notHeld, onThePage, throughARemoval }

    /// **The words a join of slot `k` would hold** (RULING-75; D11): its
    /// latest words and each open replaced version, unless empty, the visible
    /// text some join of it witnessed (on the page in that survivor), or
    /// taken by a plain removal that saw them. Each as (raw text, the opId
    /// that wrote it), latest first.
    private func heldWords(_ k: Int, witnessed: Set<String>, plainlyRemoved: Bool) -> [(text: String, other: String)] {
        guard !plainlyRemoved else { return [] }
        var out: [(text: String, other: String)] = []
        if !visibles[k].isEmpty, !witnessed.contains(visibles[k]) { out.append((texts[k], latest[k])) }
        for held in open[k] ?? [] where held.visible != visibles[k]
            && !held.visible.isEmpty && !witnessed.contains(held.visible) {
            out.append((held.record.replacedText, held.record.replaced))
        }
        return out
    }

    /// A join that holds (rule 5): its line, its survivor (an original's id)
    /// and the raw words its witness gave the absorbed paragraph.
    private struct Join {
        let opId: String
        let survivor: String
        let witnessText: String
        /// Its entry in `removals`.
        let removal: Int
    }

    /// The fold's membership answer: the members; each paragraph a join
    /// takes off the page, by the join that holds it; the paragraphs a plain
    /// removal covers (rule 3); and every visible text a join of a paragraph
    /// witnessed (its words on the page in that join's survivor).
    private struct Cover {
        var members: Set<String> = []
        var joined: [String: Join] = [:]
        var plainlyRemoved: Set<String> = []
        var joinWitnesses: [String: Set<String>] = [:]
        /// Each paragraph only guesses took out (plan 2a Task 3): it stood
        /// by rules 2 and 2a, a guessed removal covers it by rule 3, no
        /// removal of the writer's own does and no join holds it. The newest
        /// such guess's line and its likely successor (an original's id), if
        /// it names one.
        var guessedOut: [String: (opId: String, into: String?)] = [:]
        /// Each paragraph a removal of the writer's own covers (rule 3, not
        /// a guess): it keeps its replaced versions off the page.
        var writerRemoved: Set<String> = []
        /// Each paragraph held off the page by a removal or a join (an
        /// original's id) → the entry in `removals` that does: the holding
        /// join, else the newest covering removal (`orderVouch`).
        var heldOffBy: [String: Int] = [:]
    }

    private func cover() -> Cover {
        var unused: [String: Absence]?
        return cover(explaining: &unused)
    }

    /// Rules 2, 2a, 3 and the join rule (header). With `absences` non-nil,
    /// also why each paragraph with text is not a member.
    private func cover(explaining absences: inout [String: Absence]?) -> Cover {
        let oldOrder = latestOldOrder.map { Set(originals($0)) }
        let created = createdOriginals()
        var restoredAt: [String: String] = [:]
        for (id, opId) in latestRestore {
            let o = original(id)
            if let have = restoredAt[o], have >= opId { continue }
            restoredAt[o] = opId
        }
        var result = Cover()
        // The newest join of each paragraph whose witness is handed and that
        // is newer than its latest restore (Denver, D8), and every such join's
        // survivor and visible witness words (I3 reads them).
        var newestJoin: [String: Join] = [:]
        var joinsOf: [String: [(survivor: String, witness: String)]] = [:]
        // A guessed removal is judged by rule 3 as any removal (never a
        // join); the newest covering guess per paragraph, and the paragraphs
        // a removal of the writer's own covers.
        var newestGuess: [String: (opId: String, into: String?)] = [:]
        var writerRemoved: Set<String> = []
        var newestCover: [String: Int] = [:]
        for (index, r) in removals.enumerated() {
            // An exact removal means its id only: once that id aliases onto
            // an original it removes nothing (the copy is not drawn; the
            // original stands).
            if r.exact, alias[r.paragraphId] != nil { continue }
            let pid = original(r.paragraphId)
            if let restore = restoredAt[pid], r.opId <= restore { continue }
            guard let k = slot[pid], let seen = seenText(r.witness, pid) else {
                continue
            }
            if !r.guess, let into = r.into {
                let survivor = original(into)
                guard survivor != pid else { continue }
                joinsOf[pid, default: []].append((survivor, Deriver.visibleText(seen)))
                if newestJoin[pid].map({ r.opId > $0.opId }) ?? true {
                    newestJoin[pid] = Join(opId: r.opId, survivor: survivor, witnessText: seen, removal: index)
                }
            } else if Deriver.visibleText(seen) == visibles[k], !isSpent(k, witness: r.witness, removal: r.opId) {
                result.plainlyRemoved.insert(pid)
                if newestCover[pid].map({ r.opId > removals[$0].opId }) ?? true { newestCover[pid] = index }
                if !r.guess {
                    writerRemoved.insert(pid)
                } else if newestGuess[pid].map({ r.opId > $0.opId }) ?? true {
                    newestGuess[pid] = (r.opId, r.into.map(original))
                }
            }
        }

        // Rules 2 and 2a, before any removal: in play and trusted.
        var standing = [Bool](repeating: false, count: ids.count)
        for k in ids.indices {
            var inPlay = step2TextAt[k] > latestOldOrderAt
            if !inPlay {
                if let oldOrder { inPlay = oldOrder.contains(ids[k]) } else { inPlay = oldTextBeforeAnyOrder[k] }
            }
            standing[k] = inPlay && isTrusted(k, created: created)
        }

        if !newestJoin.isEmpty {
            // Joins into each other (a cycle): the oldest join of the ring by
            // opId is cut and the newer ones hold (the lead's ruling, I2), so
            // the paragraph the cut join would have taken stands and the
            // others' joined words wait on it as absorbed versions. Each
            // paragraph has one newest join, so each ring is found once,
            // whatever paragraph the walk starts from.
            var edges = newestJoin.mapValues(\.survivor)
            var done: Set<String> = []
            for start in ids where edges[start] != nil && !done.contains(start) {
                var path: [String] = []
                var index: [String: Int] = [:]
                var at = start
                while !done.contains(at) {
                    cost?.homeSteps += 1
                    if let loop = index[at] {
                        let ring = path[loop...]
                        if let oldest = ring.min(by: { newestJoin[$0]!.opId < newestJoin[$1]!.opId }) {
                            edges[oldest] = nil
                        }
                        break
                    }
                    index[at] = path.count
                    path.append(at)
                    guard let next = edges[at] else { break }
                    at = next
                }
                done.formUnion(path)
            }
            // Where a survivor's chain ends: on the page (a standing
            // survivor), at a plainly removed one, or nowhere it can hold.
            func end(_ survivor: String) -> JoinStatus {
                result.plainlyRemoved.contains(survivor) ? .throughARemoval
                    : slot[survivor].map { standing[$0] } == true ? .onThePage : .notHeld
            }
            // Each held paragraph's status, survivors first: one walk per
            // chain to where an earlier walk ended, each link judged once on
            // the way back (I4; no recursion per link). `judge` sees the
            // status the chain reaches through the survivor.
            func statuses(_ judge: (String, JoinStatus) -> JoinStatus) -> [String: JoinStatus] {
                var out: [String: JoinStatus] = [:]
                for start in edges.keys where out[start] == nil {
                    var path: [String] = []
                    var at = start
                    while out[at] == nil, let next = edges[at] {
                        path.append(at)
                        at = next
                        cost?.homeSteps += 1
                    }
                    for pid in path.reversed() {
                        let survivor = edges[pid]!
                        let reached = out[survivor] ?? .notHeld
                        out[pid] = judge(pid, reached != .notHeld ? reached : end(survivor))
                        cost?.homeSteps += 1
                    }
                }
                return out
            }
            // **Which witness words a join put somewhere a reader saw them**
            // (I3): a join's witness counts only where its survivor's chain
            // ends on the page, or at a plainly removed paragraph (whose
            // remover saw them there). A survivor that is not on the page
            // (its creation untrusted, out of play) shows them to no one, so
            // they are held. Judged on the chains before the ruling's arm
            // below, which reads this same set (so it cannot depend on it),
            // and the absorbed versions read it too.
            let plain = statuses { _, reached in reached }
            for (pid, joins) in joinsOf {
                for join in joins {
                    let reached = plain[join.survivor] ?? .notHeld
                    let through = reached != .notHeld ? reached : end(join.survivor)
                    if through != .notHeld { result.joinWitnesses[pid, default: []].insert(join.witness) }
                }
            }
            // A join holds when its chain ends on the page (a standing
            // survivor, or one held by its own join that ends there), or ends
            // at a plainly removed survivor while the absorbed paragraph has
            // nothing to hold: that remover saw only the survivor's words, so
            // words it never saw stand again as themselves (the lead's
            // ruling; RULING-68's family).
            let status = statuses { pid, reached in
                guard reached == .throughARemoval, let k = slot[pid],
                      !heldWords(k, witnessed: result.joinWitnesses[pid] ?? [],
                                 plainlyRemoved: result.plainlyRemoved.contains(pid)).isEmpty else { return reached }
                return .notHeld
            }
            for (pid, join) in newestJoin where (status[pid] ?? .notHeld) != .notHeld { result.joined[pid] = join }
        }

        for k in ids.indices {
            let pid = ids[k]
            let covered = result.plainlyRemoved.contains(pid) || result.joined[pid] != nil
            if let join = result.joined[pid] {
                result.heldOffBy[pid] = join.removal
            } else if let index = newestCover[pid] {
                result.heldOffBy[pid] = index
            }
            if writerRemoved.contains(pid) { result.writerRemoved.insert(pid) }
            if standing[k] && !covered {
                result.members.insert(pid)
            } else if standing[k], result.joined[pid] == nil, !writerRemoved.contains(pid),
                      let guess = newestGuess[pid] {
                result.guessedOut[pid] = guess
            }
            if !(standing[k] && !covered), absences != nil {
                absences?[pid] = result.plainlyRemoved.contains(pid) ? .removed
                    : result.joined[pid] != nil ? .joined
                    : !isTrusted(k, created: created) ? .departed : .outOfPlay
            }
        }
        return result
    }

    /// **A spent removal** (the project owner's ruling, 2026-12-14; amends
    /// RULING-68's wording): a removal that stood down because of an edit
    /// its device never saw never covers again, whatever the paragraph reads
    /// later; only a newer removal can take it. Read off the sorted lines: a
    /// line other than the removal's own, sorting after its witness, gave
    /// the paragraph other visible words than it held (its device would have
    /// witnessed any change it held, so a later-sorting one is unseen). Which
    /// of the removal and that line sorts later does not matter. Asked only
    /// where the witness's words equal the standing words (a removal whose
    /// words moved on stands down as before).
    private func isSpent(_ k: Int, witness: String, removal: String) -> Bool {
        let moved = wordsMovedAt[k]
        return [moved.newest, moved.before].contains { $0.map { $0 > witness && $0 != removal } ?? false }
    }

    /// The raw text the witness line gave `pid`, or, where that line is not
    /// handed, the words a vouch gives `pid` under that witness
    /// (`VouchedWords`: the renderer's line, known by its words).
    private func seenText(_ witness: String, _ pid: String) -> String? {
        Self.witnessText(witness, pid, sortedOps, applies, alias)
            ?? (vouchedWords.isEmpty ? nil : vouchedWords.seen(witness: witness, root: original(pid)))
    }

    /// The raw text the witness line gave `pid` (read through the aliases),
    /// or nil when no handed manuscript line has that opId.
    /// Found by binary search over the sorted log: only removals ask.
    private static func witnessText(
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
                    // A duplicate's exact removal keeps its change off the
                    // original (`exactAliased`), here as in the fold (plan 5
                    // Task 5 fix round 2).
                    let exactAliased = Self.exactAliased(ops[lo], alias)
                    for c in ops[lo].changes
                    where original(c.paragraphId, alias) == pid && !exactAliased.contains(c.paragraphId) {
                        seen = c.next
                    }
                }
                lo += 1
            }
            return seen
        }
        return seen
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
                for (position, id) in placement.places where unplaced.contains(id) {
                    cost?.orderSteps += 1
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
        // Its predecessor could not be placed: a predecessor cycle, which is
        // unreachable without clock skew (a placement line's predecessor
        // named by an older counted line that names the member before it).
        var tail: [String] = []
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
