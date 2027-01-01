import Foundation

/// Applies a suggested-change replacement to a paragraph. Shared by the Mac
/// (`Document.acceptAnnotation`) and the phone (`AnnotationWriter.makeAccept`)
/// so the accept op's materialised `next` is computed identically on both
/// surfaces (cross-surface contract).
///
/// The op stores the BARE suggested text (so the review UI shows just the
/// replacement, e.g. `→ furious`, not the whole resulting paragraph). The full
/// paragraph is produced HERE, at accept time, by splicing the bare text into
/// the span — so a one-word suggestion replaces one word, not the paragraph.
/// A paragraph-level suggestion (no span) replaces the whole paragraph, which
/// is what the bare text already is.
public enum SuggestionSplice {

    /// The outcome of attempting to apply `bare` to `paragraph`. There is no
    /// String-returning variant: a lost anchor must be impossible to conflate
    /// with a paragraph-level suggestion at the type level, because the old
    /// `apply` did exactly that — its shared fallback returned the bare
    /// span-sized replacement as the WHOLE paragraph, a measured data-loss
    /// path on the writer's prose (M5-AN-049, RULING-5).
    public enum Outcome: Equatable, Sendable {
        /// The full paragraph text after the suggestion is applied.
        case applied(String)
        /// The suggestion carries a span whose quoted phrase can no longer be
        /// found in the paragraph. RULING-5: it MUST NOT be applied — the
        /// caller refuses, tells the writer why, and they may ask again.
        case anchorLost
    }

    /// Attempt to apply `bare` to `paragraph`.
    ///
    /// - Span-anchored (sub-paragraph): the span is re-resolved against
    ///   `paragraph` at call time and only that range is replaced — robust if the
    ///   paragraph was edited between authoring and accept.
    /// - No span / empty quote: the bare text IS the whole paragraph (the
    ///   Claude/MCP `add_suggested_change` contract).
    /// - Span present but its quoted words no longer stand in the paragraph
    ///   (`SpanAnchorResolver.resolveExact`): `.anchorLost` — never a guess,
    ///   and never the lenient resolver's near-match.
    /// - Span resolvable but `bare` detected as whole-paragraph grain (it embeds
    ///   the span's surrounding context): `bare` is used verbatim instead of
    ///   spliced — see `isWholeParagraphGrain`.
    public static func attempt(
        suggestion bare: String, span: SpanAnchor?, to paragraph: String
    ) -> Outcome {
        guard let span, !span.quote.isEmpty else { return .applied(bare) }
        // Exact tier only (#169): the lenient resolver's fuzzy window is a
        // guess, and a splice into it rewrote a different word.
        guard let range = SpanAnchorResolver.resolveExact(anchor: span, in: paragraph)
        else { return .anchorLost }
        let chars = Array(paragraph)
        let prefix = String(chars[..<range.lowerBound])
        let suffix = String(chars[range.upperBound...])
        // Grain salvage: a bare text that already carries the paragraph's
        // surrounding context was authored at whole-paragraph grain (the
        // pre-v2 add_suggested_change contract read that way). Splicing it
        // into the span would duplicate the surroundings — use it verbatim.
        if isWholeParagraphGrain(bare: bare, prefix: prefix, suffix: suffix) {
            return .applied(bare)
        }
        return .applied(prefix + bare + suffix)
    }

    /// Minimum context length (in characters, whitespace-trimmed) for a match
    /// to count as whole-paragraph evidence: required of the single side of a
    /// ONE-SIDED match, and of the COMBINED length of a BOTH-SIDES match.
    /// Guards against coincidences like a suffix of "." matching a
    /// replacement that ends in a period — which would silently delete the
    /// rest of the paragraph.
    static let grainContextMinLength = 12

    /// True when `bare` was authored at whole-paragraph grain: it embeds the
    /// text surrounding the span. Trimmed comparison so a trailing newline or
    /// space difference doesn't defeat detection.
    ///
    /// The both-sides branch ALSO requires the combined trimmed context to
    /// reach `grainContextMinLength`: a false positive deletes the
    /// paragraph's surrounding text (worse than the duplication bug this
    /// salvage fixes), and short both-sides coincidences — prefix "She",
    /// suffix "." on a sentence-shaped span replacement — are common in real
    /// prose. When the floor blocks salvage on a genuinely whole-grain short
    /// paragraph, the damage is bounded small duplication — the safer failure.
    static func isWholeParagraphGrain(
        bare: String, prefix: String, suffix: String
    ) -> Bool {
        let b = bare.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixMatches = !p.isEmpty && b.hasPrefix(p)
        let suffixMatches = !s.isEmpty && b.hasSuffix(s)
        if prefixMatches && suffixMatches,
           p.count + s.count >= grainContextMinLength { return true }
        if prefixMatches && p.count >= grainContextMinLength { return true }
        if suffixMatches && s.count >= grainContextMinLength { return true }
        return false
    }

    /// Reconstruct the `SpanAnchor` an annotation op was created with from its
    /// persisted provenance. Returns nil for a paragraph-level annotation (no
    /// span quote).
    public static func spanAnchor(from provenance: Op.Provenance?) -> SpanAnchor? {
        guard let provenance,
              let quote = provenance.spanQuote, !quote.isEmpty else { return nil }
        return SpanAnchor(
            quote: quote,
            prefix: provenance.spanPrefix ?? "",
            suffix: provenance.spanSuffix ?? "",
            posHint: provenance.spanPosHint ?? 0)
    }

    // MARK: - Accept over applied text (R-B, hardening 11-11 Task 5)

    /// What an Accept of a suggested change writes. Asked by the Mac
    /// (`Document.acceptAnnotation`) and the phone (`AnnotationWriter
    /// .makeAccept`) alike, so both surfaces guard the same way (tripwire 19).
    public enum AcceptPlan: Equatable, Sendable {
        /// Splice: the accept carries `prior` = the live paragraph and `next`.
        case splice(next: String)
        /// The suggestion is already in the text: the accept moves the note's
        /// status and carries no change, so no line ever records a before-text
        /// equal to its after-text and the suggestion is never spliced twice.
        case statusOnly
        /// The span's quote is gone and the splice is not in place: refused
        /// (RULING-5).
        case anchorLost
        /// Applied once (the note's history says its splice is live), and the
        /// paragraph no longer reads as though it is in it: refused. Apart
        /// from `anchorLost`, whose sentence would be untrue where the quoted
        /// words are back.
        case changedSinceApplied
        /// The paragraph the note was left on was joined into another, split,
        /// or taken out by a guess since the suggestion was made, and the
        /// splice would write anywhere but one exact occurrence of its span:
        /// refused (C1; RULING-5), told with `reshapedSentence`.
        case reshaped(Reshaped)
    }

    /// What happened to the paragraph a suggestion was left on (C1).
    public enum Reshaped: String, Error, Equatable, Sendable, CaseIterable {
        /// A join took it into another paragraph (its home).
        case joined
        /// It was split since the suggestion was made, or the suggestion's
        /// words went to a half.
        case split
        /// A removal the word matcher marked a guess took it out, naming a
        /// likely successor (plan 2a Task 3).
        case guessed
        /// A Revert's reason only (`revertTarget`): the accept split its
        /// paragraph, and the paragraphs it made no longer stand together as
        /// it wrote them.
        case changed
    }

    /// What both apps say for `.reshaped`. Archive, as for
    /// `changedSinceAppliedSentence`.
    public static func reshapedSentence(_ why: Reshaped) -> String {
        switch why {
        case .joined:
            return "This paragraph was joined into another since the suggestion was made, so it wasn’t applied. Make the change by hand, then archive the note."
        case .split:
            return "This paragraph was split since the suggestion was made, so it wasn’t applied. Make the change by hand, then archive the note."
        case .guessed:
            return "Maugham guessed where this paragraph went, so the suggestion wasn’t applied. Make the change by hand, then archive the note."
        case .changed:
            // No Accept answers it (`reshaped`).
            return changedSinceAppliedSentence
        }
    }

    /// **What an Accept writes, asked by both apps** (tripwire 19; C1):
    /// `planAccept`'s guard over `paragraphId` (`acceptTarget`'s answer),
    /// then one rule for a suggestion left on `anchored`, a paragraph since
    /// joined into another, split, or taken out by a guess (`reshaped`): a
    /// splice stands only where the suggestion's span occurs exactly once,
    /// exactly, in the words written into, its stored context holds there
    /// (`contextHolds`: a span found once in the survivor's own words is not
    /// the absorbed paragraph's, Task 2 re-review N1), and only that
    /// occurrence changes. Anything else — no span (the bare text would replace the survivor's
    /// own words, or a half's), a span found twice, a whole-paragraph grain
    /// salvage — is `.reshaped`, and nothing is written. Status-only and the
    /// other refusals pass through unchanged. `annotationId` is the note's
    /// creation line.
    public static func planAccept(
        annotationId: String, anchoredOn anchored: String, paragraphId: String, suggestion bare: String,
        span: SpanAnchor?, paragraph current: String, ops: [Op], amendments: AnnotationAmendments,
        homes: ParagraphHomes
    ) -> AcceptPlan {
        let plan = planAccept(annotationId: annotationId, paragraphId: paragraphId, suggestion: bare, span: span,
                              paragraph: current, ops: ops, amendments: amendments)
        guard case .splice(let next) = plan,
              let why = reshaped(anchoredOn: anchored, noteCreatedBy: annotationId,
                                 writingInto: paragraphId, homes: homes) else { return plan }
        guard let span, !span.quote.isEmpty,
              SpanAnchorResolver.occurrences(of: Array(SpanText.normalize(span.quote)),
                                             in: Array(SpanText.normalize(current))).count == 1,
              contextHolds(span, in: current,
                           cutBefore: why == .split && homes.cutEdges(of: paragraphId).start,
                           cutAfter: why == .split && homes.cutEdges(of: paragraphId).end),
              let range = SpanAnchorResolver.resolveExact(anchor: span, in: current) else { return .reshaped(why) }
        let chars = Array(current)
        let inPlace = String(chars[..<range.lowerBound]) + bare + String(chars[range.upperBound...])
        return next == inPlace ? plan : .reshaped(why)
    }

    /// **Whether a span found once sits in its own context** (Task 2
    /// re-review N1), compared as the resolver compares (`SpanText.normalize`
    /// on the words, whitespace runs as one space on the stored context):
    /// - a stored prefix that is not empty matches when the words right
    ///   before the occurrence end with it in full, and a stored suffix when
    ///   the words right after begin with it;
    /// - an empty stored side matches whatever is there: the span began (or
    ///   ended) its paragraph, and a join or a guess may have put other words
    ///   before (or after) it;
    /// - on a split, a stored side may also run past an edge the split cut
    ///   (`cutBefore`: the target is a half cut off another paragraph;
    ///   `cutAfter`: a later half was cut off it; `ParagraphHomes.cutEdges`):
    ///   it matches when the words up to the edge agree with it (the rest
    ///   went to the other piece). The original paragraph's start and the
    ///   last piece's end are no cut (re-review N1-a);
    /// - and the context must say something: one side matched in full, or
    ///   an empty side sits at its edge of the paragraph. A span that was its
    ///   whole paragraph (both sides empty) is refused, as is a span found at
    ///   a joined or guessed paragraph's start whose stored prefix is not
    ///   there.
    ///
    /// Left (re-review N1-b): a survivor whose own words hold the quote and
    /// its full stored context exactly once, while the absorbed paragraph
    /// no longer does, still splices there; telling the two apart needs the
    /// join's witness text at Accept time, which no reader carries yet.
    static func contextHolds(_ span: SpanAnchor, in text: String, cutBefore mayCutBefore: Bool, cutAfter mayCutAfter: Bool) -> Bool {
        func collapse(_ s: String) -> [Character] {
            Array(SpanText.normalize("x" + s + "x").dropFirst().dropLast())
        }
        let prefix = collapse(span.prefix), suffix = collapse(span.suffix)
        guard !(prefix.isEmpty && suffix.isEmpty) else { return false }
        let words = Array(SpanText.normalize(text))
        let found = SpanAnchorResolver.occurrences(of: Array(SpanText.normalize(span.quote)), in: words)
        guard found.count == 1, let at = found.first else { return false }
        let before = Array(words[..<at.lowerBound]), after = Array(words[at.upperBound...])
        let fullBefore = !prefix.isEmpty && before.count >= prefix.count && Array(before.suffix(prefix.count)) == prefix
        let fullAfter = !suffix.isEmpty && after.count >= suffix.count && Array(after.prefix(suffix.count)) == suffix
        let cutBefore = mayCutBefore && before.count < prefix.count && Array(prefix.suffix(before.count)) == before
        let cutAfter = mayCutAfter && after.count < suffix.count && Array(suffix.prefix(after.count)) == after
        let prefixOK = prefix.isEmpty || fullBefore || cutBefore
        let suffixOK = suffix.isEmpty || fullAfter || cutAfter
        let says = fullBefore || fullAfter || (prefix.isEmpty && before.isEmpty) || (suffix.isEmpty && after.isEmpty)
        return prefixOK && suffixOK && says
    }

    /// Why the paragraph a note was left on (`anchored`) is not simply the
    /// one written into: a join or a guess on its way home (`ParagraphHomes
    /// .cause`), or a split since the note's creation line, or the words
    /// written into are a half's. Nil for its own paragraph or a re-mint
    /// alias of it.
    static func reshaped(
        anchoredOn anchored: String, noteCreatedBy noteOpId: String, writingInto target: String,
        homes: ParagraphHomes
    ) -> Reshaped? {
        switch homes.cause(of: anchored) {
        case .joined: return .joined
        case .guessed: return .guessed
        case nil: break
        }
        if homes.home(of: target) != homes.home(of: anchored) || homes.wasSplit(anchored, after: noteOpId) {
            return .split
        }
        return nil
    }

    /// **Where an Accept writes** (final review F1, C2). A note is anchored on
    /// the paragraph id it was left on, which may be a re-minted copy the log
    /// has since folded onto its original, or the original while the screen
    /// still shows the copy, or a paragraph a join took into another
    /// (`DerivedState.homes`). The accept writes into the paragraph in the
    /// text whose home is the note's home — the note's own id first — with
    /// that paragraph's live words; or, where `span`'s words are not exactly
    /// there, into the one split half (`ParagraphHomes.halfMoves`) that holds
    /// them exactly, as the note shows (I1). Nil when no paragraph in
    /// `sequence` means it: the paragraph has left the text, and the accept
    /// is refused (RULING-5), never spliced into the note's stale `prior`. An
    /// accept never removes a paragraph. What it may write there is
    /// `planAccept(…anchoredOn:…)`'s question (C1).
    ///
    /// Asked by the Mac (`Document.acceptAnnotation`, over its screen) and
    /// the phone (`AnnotationWriter.makeAccept`, over its judged read), so
    /// both land the same way (tripwire 19).
    public static func acceptTarget(
        paragraphId: String, span: SpanAnchor?, sequence: [String], paragraphs: [String: String],
        homes: ParagraphHomes
    ) -> (id: String, text: String)? {
        let wanted = homes.home(of: paragraphId)
        let id = sequence.contains(paragraphId)
            ? paragraphId : sequence.first { homes.home(of: $0) == wanted }
        if let span, !span.quote.isEmpty,
           id.map({ SpanAnchorResolver.resolveExact(anchor: span, in: paragraphs[$0] ?? "") == nil }) ?? true {
            let holding = homes.halfMoves(of: paragraphId).filter {
                SpanAnchorResolver.resolveExact(anchor: span, in: paragraphs[$0.id] ?? "") != nil
            }
            if holding.count == 1 { return (holding[0].id, paragraphs[holding[0].id] ?? "") }
        }
        guard let id else { return nil }
        return (id, paragraphs[id] ?? "")
    }

    /// `acceptTarget` over a derived state.
    public static func acceptTarget(
        paragraphId: String, span: SpanAnchor?, in state: Deriver.DerivedState
    ) -> (id: String, text: String)? {
        acceptTarget(paragraphId: paragraphId, span: span, sequence: state.sequence,
                     paragraphs: state.paragraphs, homes: state.homes)
    }

    /// What both apps say for `.changedSinceApplied`. Archive, not reject: an
    /// older Mac still runs the retired repair of a rejected note, which can
    /// undo a change made by hand, and its line syncs.
    public static let changedSinceAppliedSentence =
        "This suggestion was applied once and the paragraph has changed since, so it wasn’t applied again. Make the change by hand, then archive the note."

    /// **Accept is guarded at the root** (ruling R-B). The race: this device
    /// accepts, another device's newer reject, archive or stet wins the status
    /// (no merge takes the words out), a Reopen leaves the note open over
    /// its own splice, and a second Accept would record the applied text as
    /// its own "before" — or splice a span suggestion a second time — and
    /// leave Revert unable to reach the original. So:
    ///
    /// 1. If the note's splice is still in place (`isAppliedInPlace`), the
    ///    accept is status-only, even where the span's quote no longer
    ///    resolves (the splice itself replaced it).
    /// 2. If the replacement already stands where the span resolves
    ///    (`spanAlreadyApplied`), and either the text can answer for itself
    ///    (`textCanAnswer`: before the suggestion was ever applied, the
    ///    paragraph did not read as the replacement there) or the note's own
    ///    history says its splice is live (`spliceLive`, a fold over its
    ///    honoured lifecycle lines), the accept is status-only: the splice
    ///    is not applied a second time after an edit elsewhere in the
    ///    paragraph, whatever brought it back.
    /// 3. If the note's own history says its splice is live
    ///    (`spliceIsLiveForSpan`) and steps 1 and 2 did not find it in
    ///    place, the span is NOT re-resolved (#153 S1, D4 refined): the
    ///    splice replaced the quote, so a re-resolve can only land on another
    ///    occurrence or a fuzzy near-match and write there. The accept is
    ///    status-only where the replacement stands (`replacementStands`), and is
    ///    otherwise refused (`changedSinceApplied`): a writer who rewrote
    ///    the splice away, or a travel that put the original back while the
    ///    fold stayed live, is told, never shown a false "accepted".
    /// 4. Otherwise the span is re-resolved as ever (`attempt`); a computed
    ///    paragraph equal to the live one (the writer typed the suggestion
    ///    themselves) is status-only too, since there is nothing to write.
    ///
    /// Internal: both apps ask `planAccept(…anchoredOn:…homes:)`, which adds
    /// the reshaped rule (C1); this guard alone is the tests' to pin.
    static func planAccept(
        annotationId: String, paragraphId: String, suggestion bare: String,
        span: SpanAnchor?, paragraph current: String, ops: [Op],
        amendments: AnnotationAmendments
    ) -> AcceptPlan {
        if isAppliedInPlace(annotationId: annotationId, paragraphId: paragraphId,
                            paragraph: current, ops: ops) {
            return .statusOnly
        }
        // The span reading is never trusted bare (fix round 2): a brand-new
        // suggestion whose surroundings already read as the replacement
        // ("It was dark, very dark." on the SECOND "dark") would be marked
        // accepted and silently not written. Where the text can answer, it
        // does, whatever the later history (final review F1); where it
        // cannot, the note's own history decides.
        if let span, spanAlreadyApplied(suggestion: bare, span: span, paragraph: current),
           textCanAnswer(annotationId: annotationId, paragraphId: paragraphId,
                         suggestion: bare, span: span, in: ops, amendments: amendments)
            || spliceLive(annotationId: annotationId, ops: ops, amendments: amendments) {
            return .statusOnly
        }
        if spliceIsLiveForSpan(annotationId: annotationId, span: span, ops: ops,
                               amendments: amendments) {
            // Never re-resolve, never fake (D4 refined): status-only only
            // where the replacement stands in the paragraph; otherwise its
            // own refusal, so the note never reads accepted over text
            // that holds neither the suggestion nor a word about it.
            return replacementStands(suggestion: bare, span: span, in: current)
                ? .statusOnly : .changedSinceApplied
        }
        switch attempt(suggestion: bare, span: span, to: current) {
        case .anchorLost: return .anchorLost
        case .applied(let next): return next == current ? .statusOnly : .splice(next: next)
        }
    }

    /// **Does the paragraph read as though a live span splice is in it?**
    /// (`planAccept` step 3.) It does where it contains the replacement. A
    /// DELETION's replacement is empty or only whitespace, and finding that
    /// proves nothing (`contains("")` is even overload-dependent: false with
    /// Foundation, true without), so a deletion stands where the quoted words
    /// are gone. They are looked for raw and normalized, as the resolver's
    /// exact tier reads them, so a respaced or re-quoted copy still counts.
    /// A copy elsewhere, or inside another word, also counts: that refuses,
    /// and nothing is lost.
    static func replacementStands(
        suggestion bare: String, span: SpanAnchor?, in paragraph: String
    ) -> Bool {
        guard bare.allSatisfy(\.isWhitespace) else { return paragraph.contains(bare) }
        guard let quote = span?.quote else { return false }
        return !paragraph.contains(quote)
            && SpanAnchorResolver.occurrences(
                of: Array(SpanText.normalize(quote)),
                in: Array(SpanText.normalize(paragraph))).isEmpty
    }

    /// **Is this span suggestion already applied, as far as its own history
    /// knows?** (#153 S1, `planAccept` step 3.) True iff `span` carries a
    /// quote and `spliceLive` holds. A paragraph-level suggestion (no span)
    /// is never asked: its bare text is the whole paragraph, so `attempt`
    /// cannot land anywhere else.
    public static func spliceIsLiveForSpan(
        annotationId: String, span: SpanAnchor?, ops: [Op],
        amendments: AnnotationAmendments
    ) -> Bool {
        guard let span, !span.quote.isEmpty else { return false }
        return spliceLive(annotationId: annotationId, ops: ops, amendments: amendments)
    }

    /// True iff the note's splice is in the live paragraph `paragraphId`
    /// though its status may say otherwise: the newest accept that carries
    /// text (`newestAppliedAccept`) is for that paragraph and has the live
    /// paragraph as its `next`. It also covers a restore op, which is
    /// not a lifecycle op, putting the splice back after a Revert (RULING-57's
    /// travel). Exact text, as `Document.acceptedTextDrifted` compares.
    public static func isAppliedInPlace(
        annotationId: String, paragraphId: String, paragraph: String, ops: [Op]
    ) -> Bool {
        func holds(_ op: Op?) -> Bool {
            guard let change = op?.changes.first, change.paragraphId == paragraphId else {
                return false
            }
            return change.next == paragraph
        }
        return holds(newestAppliedAccept(annotationId: annotationId, in: ops))
    }

    /// **Can the live text say whether this suggestion is applied?** (final
    /// review F1.) Let A be the note's OLDEST honoured `claudeAccept` that
    /// carried text, and `A.prior` the paragraph as it stood before the
    /// suggestion was ever applied. True iff A exists, is for `paragraphId`,
    /// and the replacement did NOT already stand at the anchor in `A.prior`.
    ///
    /// - **Ordinary shape** (true): "dark" → "very dark" on "The night was
    ///   dark and cold." Before the first accept the anchor read "dark", not
    ///   "very dark"; so wherever the live paragraph reads "very dark" at the
    ///   anchor, the suggestion (or the writer's own hand) put it there.
    ///   Writing again would double it and writing nothing is right, whatever
    ///   happened since: a Revert, an archive, a rewind or checkpoint revert
    ///   that put the text back with a restore op and no lifecycle line,
    ///   another device's whole-paragraph edit merged over a Revert.
    /// - **Coincidence shape** (false): the same suggestion on the SECOND
    ///   "dark" of "It was dark, very dark." Its anchor read as the
    ///   replacement before anything was applied, so the text cannot tell
    ///   "applied" from "not applied" and `spliceLive` decides.
    /// - **No text-carrying accept** (false): only status-only accepts, or
    ///   none. There is no before-text to ask; `spliceLive` decides.
    ///
    /// Honoured lines only, as `spliceLive` reads them.
    public static func textCanAnswer(
        annotationId: String, paragraphId: String, suggestion bare: String,
        span: SpanAnchor, in ops: [Op], amendments: AnnotationAmendments
    ) -> Bool {
        let oldest = ops.filter {
            $0.kind == .claudeAccept
                && $0.provenance?.sourceAnnotationId == annotationId
                && !$0.changes.isEmpty
                && AnnotationDeriver.isHonouredLifecycleOp($0, amendments: amendments)
        }.min(by: { $0.opId < $1.opId })
        guard let change = oldest?.changes.first, change.paragraphId == paragraphId,
              let before = change.prior else { return false }
        return !spanAlreadyApplied(suggestion: bare, span: span, paragraph: before)
    }

    /// **The history gate on the span reading** (fix rounds 2 and 3): is
    /// this note's splice in the text, as far as its own log knows? A fold
    /// over the note's HONOURED lifecycle lines (`AnnotationDeriver
    /// .isHonouredLifecycleOp` under `amendments`) in opId order, starting
    /// not live:
    /// - any `claudeAccept` (text-carrying, or status-only: a travel's
    ///   RULING-26/57 re-accept, an earlier guarded accept) → live;
    /// - a text-carrying `claudeAcceptRevert` or `claudeReject` (the writer's
    ///   Revert, an old or older Mac's RULING-33 repair line) → not live;
    /// - a status-only `claudeAcceptRevert` or `annotationReopen` that
    ///   Maugham's own travel wrote (`isTravelStatusLine`) → not live: the
    ///   travel moved the text with a restore op, which is not a lifecycle
    ///   line;
    /// - every other line leaves the answer as it was — the writer's own
    ///   status-only Revert of a hand-typed accept (their text still
    ///   stands), a peer's archive, stet or reject, the pane's Reopen (the
    ///   race the guard exists for), and ANY archive, a travel's included
    ///   (fix round 4). A travel's archive means the paragraph is gone, and
    ///   nothing can be accepted while it is; what the gate says once the
    ///   paragraph is back is decided by the line that brings the note back:
    ///   a travel's `claudeAccept` (live), a travel's status-only revert or
    ///   reopen (not live: the return journey to before the accept), or the
    ///   unstamped reopen a rewind's ⌘Z writes for a note that was open
    ///   before the rewind (unchanged, which is right: that ⌘Z restores the
    ///   pre-rewind text).
    /// A note never accepted is never live, so its first Accept splices as
    /// written.
    public static func spliceLive(
        annotationId: String, ops: [Op], amendments: AnnotationAmendments
    ) -> Bool {
        var live = false
        for op in ops.filter({
            $0.provenance?.sourceAnnotationId == annotationId
                && AnnotationDeriver.isHonouredLifecycleOp($0, amendments: amendments)
        }).sorted(by: { $0.opId < $1.opId }) {
            switch op.kind {
            case .claudeAccept:
                live = true
            case .claudeAcceptRevert where !op.changes.isEmpty,
                 .claudeReject where !op.changes.isEmpty:
                live = false
            case .claudeAcceptRevert, .annotationReopen:
                if isTravelStatusLine(op) { live = false }
            default:
                break
            }
        }
        return live
    }

    /// **A status-only line Maugham's own travel wrote**, told by what it
    /// carries, the stamps `RewindImpact.momentEnd`'s `trails` reads: a full
    /// rewind's or its undo's lines are `synthesisSource` `.rewind` /
    /// `.undoRewind` (`Document+Rewind` steps 8, 8b, 9;
    /// `Document+RewindUndo`); a checkpoint revert's are stamped with the
    /// checkpoint (`Restore.travelStatusLines`' `sourceCheckpoint`). No line
    /// the writer's own hand writes carries either. (`spliceLive` asks this
    /// of reverts and reopens only: a travel's archive is neutral there.)
    public static func isTravelStatusLine(_ op: Op) -> Bool {
        guard op.changes.isEmpty else { return false }
        let source = op.provenance?.synthesisSource
        return source == .rewind || source == .undoRewind
            || op.provenance?.sourceCheckpoint != nil
    }

    /// **The span-level reading: the replacement already stands where the
    /// anchor resolves.** True iff the quote occurrence the anchor resolves
    /// to in `paragraph` sits inside an occurrence of the replacement,
    /// aligned so the quote is where it is inside the replacement ("dark" at
    /// offset 5 of "very dark" ⇒ "very dark" must start five characters
    /// before the resolved "dark"). Applying the suggestion there would put
    /// the replacement inside itself ("very very dark"). Only a replacement
    /// that contains its own quote can be found this way; one that does not
    /// ("dark" → "black") is caught by `isAppliedInPlace` while the splice
    /// is the paragraph's text, and otherwise by `planAccept`'s step 3
    /// (`spliceIsLiveForSpan`), which never re-resolves a live splice: it is
    /// status-only where the replacement stands, and refused otherwise.
    ///
    /// It never fires for a replacement standing ELSEWHERE in the paragraph:
    /// "It was dark, very dark." anchored on the first "dark" resolves to the
    /// first "dark", and "was dark," is not "very dark", so it splices.
    public static func spanAlreadyApplied(
        suggestion bare: String, span: SpanAnchor, paragraph: String
    ) -> Bool {
        guard !span.quote.isEmpty,
              let resolved = SpanAnchorResolver.resolveExact(anchor: span, in: paragraph) else {
            return false
        }
        let p = Array(paragraph), b = Array(bare), q = Array(span.quote)
        guard b.count >= q.count else { return false }
        for k in 0...(b.count - q.count) where Array(b[k..<(k + q.count)]) == q {
            let start = resolved.lowerBound - k
            guard start >= 0, start + b.count <= p.count else { continue }
            if Array(p[start..<(start + b.count)]) == b { return true }
        }
        return false
    }

    /// **Does this paragraph hold the suggestion?** The text's reading, asked
    /// by the manuscript's travel walk (`RewindImpact.travelStatusChanges`)
    /// for a note judged by its anchor (`TravelNoteRule`'s `ByAnchor`
    /// verdicts: a guarded accept, which carried no change to read).
    /// - No span, or an empty quote: the paragraph IS the bare text.
    /// - A span: the replacement stands where the anchor resolves
    ///   (`spanAlreadyApplied`), or the anchor's context with the replacement
    ///   in place (`prefix + bare + suffix`, at least one side non-empty)
    ///   occurs in the paragraph — a replacement that does not contain its
    ///   own quote ("dark" → "black") leaves the quote unresolvable once
    ///   applied.
    public static func stands(suggestion bare: String, span: SpanAnchor?, in paragraph: String) -> Bool {
        guard let span, !span.quote.isEmpty else { return paragraph == bare }
        if spanAlreadyApplied(suggestion: bare, span: span, paragraph: paragraph) { return true }
        guard !(span.prefix.isEmpty && span.suffix.isEmpty) else { return false }
        return paragraph.contains(span.prefix + bare + span.suffix)
    }

    /// The newest `claudeAccept` for this note, status-only or not (newest by
    /// opId, so every caller agrees after an out-of-order merge). Its reply is
    /// the one the note shows; whether it carried text decides what its ⌘Z
    /// may do.
    public static func newestAccept(annotationId: String, in ops: [Op]) -> Op? {
        ops.filter {
            $0.kind == .claudeAccept && $0.provenance?.sourceAnnotationId == annotationId
        }.max(by: { $0.opId < $1.opId })
    }

    /// The accept a Revert takes back: the newest `claudeAccept` for this
    /// note that CARRIES a change. A status-only accept (this guard's, or a
    /// rewind's re-accept under RULING-26/57) moved no text, so it has no
    /// pre-accept text to restore; reading it made Revert a silent no-op.
    public static func newestAppliedAccept(annotationId: String, in ops: [Op]) -> Op? {
        ops.filter {
            $0.kind == .claudeAccept
                && $0.provenance?.sourceAnnotationId == annotationId
                && !$0.changes.isEmpty
        }.max(by: { $0.opId < $1.opId })
    }

    /// `newestAppliedAccept` for every note at once, by its creation line's
    /// opId: one walk, for a list of rows.
    public static func newestAppliedAccepts(in ops: [Op]) -> [String: Op] {
        var newest: [String: Op] = [:]
        for op in ops where op.kind == .claudeAccept && !op.changes.isEmpty {
            guard let id = op.provenance?.sourceAnnotationId else { continue }
            if newest[id].map({ $0.opId < op.opId }) ?? true { newest[id] = op }
        }
        return newest
    }

    /// What Revert writes on an accepted suggestion, one answer for the Mac
    /// (`Document.revertAcceptedAnnotation`) and the phone (`AnnotationWriter
    /// .makeAcceptRevert`).
    public enum RevertPlan: Equatable, Sendable {
        /// Restore this accept's pre-accept text (its `changes.first.prior`).
        case restore(accept: Op)
        /// No accept for the note ever carried text (the writer typed the
        /// suggestion themselves, so every accept was status-only): there is
        /// nothing to restore, and Revert writes a status-only
        /// `claudeAcceptRevert` — the note reopens, the writer's text stays
        /// (RULING-29: a resolution is the writer's to reverse from the
        /// surface that shows it).
        case reopenOnly
    }

    public static func revertPlan(annotationId: String, in ops: [Op]) -> RevertPlan {
        if let accept = newestAppliedAccept(annotationId: annotationId, in: ops) {
            return .restore(accept: accept)
        }
        return .reopenOnly
    }

    // MARK: - Where a Revert writes (#173 R3)

    /// Where a `.restore(accept:)` Revert writes, one answer for the Mac
    /// (`Document.revertAcceptedAnnotation`, `acceptedTextDrifted`) and the
    /// phone (`AnnotationWriter.makeRevert`, its drift confirm).
    public enum RevertTarget: Equatable, Sendable {
        /// The paragraph in the text holding the accept's words (its own id,
        /// or the re-minted copy that folds onto it) and its live words: the
        /// revert's `prior`.
        case paragraph(id: String, text: String)
        /// The accept split its paragraph and the pieces still read as it
        /// wrote them, or it emptied the paragraph, which has since left the
        /// page: the original comes back whole (`RevertRewrite`).
        case paragraphs(RevertRewrite)
        /// The paragraph has left the text: nothing to write into. The Mac's
        /// row draws Revert disabled (RULING-35), and a press that reaches it
        /// is refused with `revertGoneSentence` (M5-AN-030).
        case gone
        /// Joined into another, split, or taken out by a guess since the
        /// accept: the paragraph holding its words holds other words too, so
        /// setting it back to the accept's `prior` would take those out.
        /// Refused, nothing written, told with `revertRefusedSentence`.
        case reshaped(Reshaped)
    }

    /// **Where a Revert of `accept` writes** (#173 R3): the paragraph in
    /// `sequence` whose home is the accepted paragraph's home, as
    /// `acceptTarget` finds an Accept's, refused (`.reshaped`) where, since
    /// the accept line, the accepted paragraph was joined into another or
    /// guessed away (`reshaped(anchoredOn:noteCreatedBy:writingInto:homes:)`,
    /// Accept's rule, with the accept as the line the reshaping must
    /// postdate), a half cut off it still stands beside it
    /// (`ParagraphHomes.splitHalfStands`: a half deleted or restored away
    /// since leaves nothing to duplicate, review I2), or it absorbed another
    /// paragraph (`ParagraphHomes.absorbedAnother`: those words would leave
    /// with the revert, review I1). An accept that carries no change has
    /// nowhere to write: `.gone`. An accept that split or emptied its
    /// paragraph is read with what became of it (`RevertPage.target(of:)`).
    /// `ops` is the log the page is derived from.
    public static func revertTarget(
        of accept: Op, sequence: [String], paragraphs: [String: String], homes: ParagraphHomes, ops: [Op]
    ) -> RevertTarget {
        RevertPage(log: RevertLog(ops: ops), sequence: sequence, paragraphs: paragraphs, homes: homes).target(of: accept)
    }

    /// `revertTarget` read off the accepted paragraph `pid` alone, `id` being
    /// the paragraph on the page at its home.
    static func plainRevertTarget(
        of accept: Op, into pid: String, standing id: String?, paragraphs: [String: String], homes: ParagraphHomes
    ) -> RevertTarget {
        guard let id else { return .gone }
        if let why = reshaped(anchoredOn: pid, noteCreatedBy: accept.opId, writingInto: id, homes: homes),
           why != .split || homes.splitHalfStands(pid, after: accept.opId) {
            return .reshaped(why)
        }
        if homes.absorbedAnother(into: pid, after: accept.opId) { return .reshaped(.joined) }
        return .paragraph(id: id, text: paragraphs[id] ?? "")
    }

    /// `revertTarget` over a derived state.
    public static func revertTarget(of accept: Op, in state: Deriver.DerivedState, ops: [Op]) -> RevertTarget {
        revertTarget(of: accept, sequence: state.sequence, paragraphs: state.paragraphs, homes: state.homes, ops: ops)
    }

    /// **Whether a Revert asks "changed since?" first**, on both apps: the
    /// note's newest applied accept (`newestAppliedAccept`) has a writable
    /// target (`revertTarget`) whose words no longer read as the accept's
    /// `next` (`readsAs`). False where there is no such accept, where the
    /// target is gone or reshaped (the revert itself refuses those), and
    /// where the revert rewrites the accept's own paragraphs, which it does
    /// only while they read as it wrote them: nothing to confirm.
    public static func acceptedTextDrifted(
        annotationId: String, ops: [Op], sequence: [String], paragraphs: [String: String],
        homes: ParagraphHomes
    ) -> Bool {
        guard let accept = newestAppliedAccept(annotationId: annotationId, in: ops),
              let change = accept.changes.first,
              case .paragraph(_, let text) = revertTarget(
                of: accept, sequence: sequence, paragraphs: paragraphs, homes: homes, ops: ops) else { return false }
        return !readsAs(text, change.next)
    }

    /// **Whether a Revert would reopen the note and write no words**: its
    /// target already reads as before the accept. The confirm says so.
    public static func revertLeavesTheWords(
        annotationId: String, ops: [Op], sequence: [String], paragraphs: [String: String], homes: ParagraphHomes
    ) -> Bool {
        guard let accept = newestAppliedAccept(annotationId: annotationId, in: ops),
              case .paragraph(_, let text) = revertTarget(
                of: accept, sequence: sequence, paragraphs: paragraphs, homes: homes, ops: ops) else { return false }
        return text == accept.changes.first?.prior ?? ""
    }

    /// **How many other accepted suggestions a Revert takes out with its
    /// own**: a Revert puts the paragraph back whole, as it was before the
    /// accept, so every suggestion accepted in it since goes too. Not one an
    /// earlier Revert has taken out already (its note may still say
    /// Accepted), nor any where the paragraph reads as before the accept.
    /// Reverting the newest first takes out one at a time. What both apps'
    /// question says (`revertConfirmMessage`).
    public static func othersARevertTakesOut(
        annotationId: String, ops: [Op], sequence: [String], paragraphs: [String: String], homes: ParagraphHomes
    ) -> Int {
        let accepts = newestAppliedAccepts(in: ops)
        guard let accept = accepts[annotationId],
              case .paragraph(let id, let text) = revertTarget(
                of: accept, sequence: sequence, paragraphs: paragraphs, homes: homes, ops: ops),
              text != accept.changes.first?.prior ?? "" else { return 0 }
        func isHere(_ op: Op) -> Bool { op.changes.contains { homes.home(of: $0.paragraphId) == homes.home(of: id) } }
        let later = accepts.filter { $0.key != annotationId && $0.value.opId > accept.opId && isHere($0.value) }
        guard !later.isEmpty else { return 0 }
        // The Reverts since, each with the accept it took back.
        var accepted: [String: String] = [:], reverted: [String: String] = [:]
        var reverts: [(at: String, of: String)] = []
        for op in ops.sorted(by: { $0.opId < $1.opId }) {
            guard let note = op.provenance?.sourceAnnotationId else { continue }
            if op.kind == .claudeAccept, !op.changes.isEmpty { accepted[note] = op.opId }
            guard op.kind == .claudeAcceptRevert else { continue }
            reverted[note] = op.opId
            if let of = accepted[note], isHere(op) { reverts.append((op.opId, of)) }
        }
        return later.filter { note, other in
            (reverted[note] ?? "") < (newestAccept(annotationId: note, in: ops)?.opId ?? other.opId)
                && !reverts.contains { $0.at > other.opId && $0.of < other.opId }
        }.count
    }

    /// `othersARevertTakesOut` over a derived state.
    public static func othersARevertTakesOut(annotationId: String, ops: [Op], in state: Deriver.DerivedState) -> Int {
        othersARevertTakesOut(annotationId: annotationId, ops: ops, sequence: state.sequence,
                              paragraphs: state.paragraphs, homes: state.homes)
    }

    /// What `revertConfirmMessage` adds where a Revert takes `others` out too.
    static func revertTakesOthersSentence(_ others: Int) -> String? {
        switch others {
        case ...0: nil
        case 1: "Another suggestion accepted in this paragraph since goes with it: to take out one change at a time, revert the newest first."
        default: "\(others) other suggestions accepted in this paragraph since go with it: to take out one change at a time, revert the newest first."
        }
    }

    /// `revertLeavesTheWords` over a derived state.
    public static func revertLeavesTheWords(annotationId: String, ops: [Op], in state: Deriver.DerivedState) -> Bool {
        revertLeavesTheWords(annotationId: annotationId, ops: ops, sequence: state.sequence,
                             paragraphs: state.paragraphs, homes: state.homes)
    }

    /// **What both apps' Revert question says** under its title. Where the
    /// writer has already put the old text back (`revertLeavesTheWords`), a
    /// Revert replaces nothing; where other suggestions were accepted in the
    /// paragraph since, they go too, and it says so.
    public static func revertConfirmMessage(leavesTheWords: Bool, others: Int = 0) -> String {
        if leavesTheWords {
            return "The text already reads as it did before the accept, so nothing in it will change. The suggestion will be open again."
        }
        return ["Reverting will replace the current paragraph text with what it was before the accept. Edits made since the accept will be lost.",
                revertTakesOthersSentence(others)].compactMap { $0 }.joined(separator: " ")
    }

    /// `acceptedTextDrifted` over a derived state.
    public static func acceptedTextDrifted(annotationId: String, ops: [Op], in state: Deriver.DerivedState) -> Bool {
        acceptedTextDrifted(annotationId: annotationId, ops: ops, sequence: state.sequence,
                            paragraphs: state.paragraphs, homes: state.homes)
    }

    /// **What both apps say for a refused Revert** (`RevertTarget.reshaped`),
    /// for one change or `count` of them (the Mac's ⌘Z batch). The one place
    /// these sentences live.
    public static func revertRefusedSentence(_ why: Reshaped, count: Int = 1) -> String {
        if count > 1 {
            switch why {
            case .joined:
                return "These \(count) changes can't be reverted because their paragraphs have been joined with others since."
            case .split:
                return "These \(count) changes can't be reverted because their paragraphs have been split since."
            case .guessed:
                return "These \(count) changes can't be reverted because Maugham guessed where their paragraphs went."
            case .changed:
                return "These \(count) changes can't be reverted because the paragraphs they made have been changed since."
            }
        }
        switch why {
        case .joined:
            return "This change can't be reverted because its paragraph has been joined with another since."
        case .split:
            return "This change can't be reverted because its paragraph has been split since."
        case .guessed:
            return "This change can't be reverted because Maugham guessed where its paragraph went."
        case .changed:
            return "This change can't be reverted because the paragraphs it made have been changed since."
        }
    }

    /// **What both apps say for a Revert with nothing to write into**
    /// (`RevertTarget.gone`), for one change or `count` of them.
    public static func revertGoneSentence(count: Int = 1) -> String {
        count > 1
            ? "The paragraphs these \(count) changes applied to no longer exist in the manuscript, so they can't be reverted."
            : "The paragraph this change applied to no longer exists in the manuscript, so it can't be reverted."
    }
}
