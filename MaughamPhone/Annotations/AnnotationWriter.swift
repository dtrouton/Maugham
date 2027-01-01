import Foundation
import MaughamCore

/// Phone-side writer that appends annotation-lifecycle ops (Accept / Reject /
/// Archive) to a document's op log. The correctness-critical counterpart to the
/// Mac's annotation-resolution path (spec §3.9).
///
/// THE LOAD-BEARING RULE — accept copies the suggestion's change verbatim.
/// The Mac re-materializes the manuscript on next load by replaying ops through
/// `Deriver.derive`, and ONLY `claudeAccept` (not the original
/// `claudeSuggestion`) is in the manuscript-apply set (`Deriver.appliesToManuscript`).
/// So when the writer accepts a `.suggestedChange`, the `claudeAccept` op MUST
/// carry the creation op's `ParagraphChange` verbatim — otherwise the accepted
/// suggestion silently fails to materialize after a Mac restart. For
/// comment/query/craftNote there is no manuscript mutation, so `changes` is empty.
///
/// Per-device partitioning (ADR 0012): the phone only ever appends to its OWN
/// stream `.maugham/ops/<docId>.<deviceSlug>.jsonl` (where `docId` is already the
/// full `doc-<hex>` or `scene-<hex>` form per ADR 0008); the Mac globs siblings
/// and merges by `opId`.
///
/// Every op goes through `JSONLAppendStore<Op>` with a `ChainPolicy` — the same
/// store the Mac writes with, and the same one the phone's `InboxCaptureWriter`
/// uses for its manifest. So the store, not this writer, owns the encoding (the
/// bytes the phone writes are by construction the bytes the Mac reads), the op
/// links to the head this phone verified, a run of lines the phone did not write
/// is set aside before anything is appended after them, and a seal signs each op
/// on the spot. A lifecycle op is rare — an accept, a reject, an archive — so one
/// enclave signature each is a cost nobody feels, and no decision ever sits in
/// the tail merely chained. A phone with no key writes chained lines and no
/// seals, and reports nothing wrong: being unsigned is a state, not a failure
/// (spec §4.1).
///
/// **Nonisolated, and deliberately.** `JSONLAppendStore` is `@MainActor`; making
/// the whole writer `@MainActor` to reach it would put every other thing this
/// type does on the main actor too, which is the shape the whole-branch review
/// found on the capture writer (I4). Only the op APPEND hops, and it hops ONCE
/// for the line and its seal together, so nothing else on the main actor can
/// land between a decision and the signature over it.
struct AnnotationWriter: Sendable {
    let projectRoot: URL
    /// The annotation's document id — the full `doc-<hex>` or `scene-<hex>` form
    /// per ADR 0008 (same string the creation op carries in `op.docId`). The op-log file is `<docId>.<slug>.jsonl`.
    let docId: String
    /// This phone, as the chain names it: the key that signs an op's seal, and
    /// the id every op's `device` field and the stream's own filename are
    /// derived from. Injectable so a test can hold a signing key on a
    /// simulator, which has no enclave of its own.
    var identity: DeviceIdentity = .author
    /// e.g. `CFBundleShortVersionString` — forensic only; the deriver ignores it.
    var appVersion: String
    /// e.g. "iOS 17.4" — forensic only.
    var osVersion: String
    /// Injectable clock so tests can pin `at` deterministically.
    var now: @Sendable () -> Date = { Date() }
    /// One session id per writer instance — groups all ops from a single
    /// writing/review session so the Mac history pane shows them together (not as
    /// a string of one-op "sessions"). Reused for every op this writer appends; the
    /// same value populates both `Op.session` and `provenance.sessionId`.
    /// Injectable so tests can pin it deterministically.
    var session: String = ULID.generate()
    /// Whether the malformed-suggestion guard trips an `assertionFailure` before
    /// throwing. True in production so upstream corruption aborts a Debug build
    /// loudly; the throws-test flips it off to exercise the thrown error without
    /// aborting the test process.
    var assertOnMalformed: Bool = true
    /// The phone's coordinated read, for the manifest's number at the press.
    var io: CoordinatedFileIO = .live

    /// The op's `device`, and the slug its stream is named for. Derived from
    /// the identity rather than passed beside it: two spellings of this phone's
    /// name is one rename away from an op filed under a device whose key never
    /// signed it.
    var deviceId: String { identity.deviceId }

    /// Thrown when an op can't be built faithfully. Surfaced to the caller (F.5's
    /// action handler) so the user sees an alert rather than a phantom accept.
    enum WriteError: Error {
        /// A `.suggestedChange` reached `makeAccept` missing the fields needed to
        /// reconstruct its `ParagraphChange`. This is upstream corruption
        /// (`AnnotationDeriver` always populates them), so we fail loud rather than
        /// emit an empty-changes accept — which would mark the annotation accepted
        /// while materializing nothing (silent manuscript data loss).
        case malformedSuggestion(annotationId: String)
        /// `makeReopen` was asked to reopen an annotation whose status has no
        /// reopen inverse — either the local status isn't rejected/archived, or
        /// `AnnotationInverse.reopenOp` declined (state drifted since this view
        /// last re-derived, e.g. another device already reopened it). Either way,
        /// no op is appended — the caller shows an alert rather than a phantom
        /// reopen.
        case notReopenable(annotationId: String)
        /// One of Maugham's notes was answered or reopened from a state it is
        /// no longer in (another device answered it first), or was named for a
        /// document this writer does not write. Nothing is appended.
        case noteChanged(noteId: String)
        /// `makeAcceptRevert` was given an `acceptOp` with no `changes` — upstream
        /// corruption (a real `claudeAccept` for a `.suggestedChange` always
        /// carries the full-paragraph change; see `makeAccept`'s load-bearing
        /// rule). Fail loud rather than fabricate a revert with no paragraph to
        /// restore.
        case malformedAcceptRevert(annotationId: String)
        /// `makeAccept` found the suggestion's span no longer resolvable against
        /// the current paragraph. RULING-5: it MUST NOT be applied — the caller
        /// shows the refusal; the writer may ask for a fresh suggestion. Same
        /// decision as the Mac's `AnnotationAcceptError.suggestionAnchorLost`,
        /// made by the same shared `SuggestionSplice.attempt`.
        case suggestionAnchorLost(annotationId: String)
        /// `makeAccept` was refused because the suggestion was applied once
        /// and its paragraph has changed since: the Mac's
        /// `suggestionChangedSinceApplied`, from the same Core plan.
        case suggestionChangedSinceApplied(annotationId: String)
        /// `makeAccept` was refused because the suggestion's paragraph was
        /// joined, split or guessed away since it was made: the Mac's
        /// `suggestionParagraphReshaped`, from the same Core plan (C1).
        case suggestionParagraphReshaped(annotationId: String, why: SuggestionSplice.Reshaped)
        /// `makeAccept` was given merged ops in which this annotation's latest
        /// withdraw/reopen op is a WITHDRAW: the writer deleted it (possibly on
        /// another device) and a stale view must not splice its text anyway
        /// (RULING-22, intent has duration; the Mac's guard is the
        /// same shared `AnnotationDeriver.isWithdrawn` — tripwire 19).
        case annotationWithdrawn(annotationId: String)
        /// A suggested change on a table figure writes a cell, so it is
        /// accepted in the Mac's grid and nowhere else (report plan 9c-1
        /// ruling) — refused here by construction, before any op is built,
        /// whatever surface asked (`FigureAnnotationOps.acceptsOnlyInTheTable`).
        case acceptsInTheTable(annotationId: String)
        /// Reopen & Revert refused: the accepted paragraph was joined into
        /// another, split, or guessed away since the accept (Core's
        /// `SuggestionSplice.RevertTarget.reshaped`, the Mac's
        /// `AnnotationRevertError`; #173 R3). Nothing is appended.
        case revertParagraphReshaped(annotationId: String, why: SuggestionSplice.Reshaped)
        /// Reopen & Revert refused: the accepted paragraph has left the text
        /// (`RevertTarget.gone`). Nothing is appended.
        case revertParagraphGone(annotationId: String)
    }

    // MARK: - Paths

    /// This device's own op-log stream for `docId`. Delegates to
    /// `OpLogStore.opLogFileURL(forDocId:deviceSlug:in:)` — the single source of
    /// truth for op-log filename construction — so the Mac and phone can never drift
    /// on filename shape. The `docId` is already the full `doc-<hex>` or `scene-<hex>`
    /// form per ADR 0008 (same string the creation op carries in `op.docId`); do NOT
    /// double-prefix it or the file lands in an untracked stream the Mac's
    /// `load(docId:)` glob never finds and the accept/reject silently never reaches the Mac.
    /// Throws for a doc id that cannot name a file
    /// (`SafeRelativePath.requireDocId`): nothing is appended.
    private func opLogURL() throws -> URL {
        try OpLogStore.opLogFileURL(
            forDocId: docId,
            deviceSlug: identity.slug,
            in: projectRoot
        )
    }

    // MARK: - Pure builders (testable without I/O)

    /// Build a `claudeAccept` op for `annotation`.
    ///
    /// For a `.suggestedChange`, `changes` carries the FULL resulting paragraph
    /// as `next` so the Mac re-applies it on replay (the load-bearing rule above).
    /// The annotation stores the BARE suggested text; the full paragraph is
    /// produced here by `SuggestionSplice.apply`, which splices the bare text into
    /// the span (`annotation.span`, re-resolved against `currentParagraph`) so a
    /// one-word suggestion replaces one word, not the whole paragraph. A
    /// paragraph-level suggestion (no span) replaces the whole paragraph — the
    /// bare text already is that paragraph. Identical to the Mac's
    /// `Document.acceptAnnotation` (shared `SuggestionSplice`, cross-surface
    /// contract). The live paragraph is the judged read's own (`loaded`'s
    /// derived paragraph, else `annotation.priorText`) whenever `loaded` is
    /// given (#153 S4); `currentParagraph` is used only without one, and nil
    /// falls back to `annotation.priorText`.
    ///
    /// For every other kind there is nothing to materialize, so `changes` is
    /// empty: a comment/query/craftNote accept must NOT fabricate a manuscript
    /// change.
    ///
    /// Fail loud: a `.suggestedChange` missing `paragraphId` or `suggestedText` is
    /// upstream corruption — emitting an empty-changes accept would mark the
    /// annotation accepted while materializing nothing (silent manuscript data
    /// loss), so we `assertionFailure` (Debug) then `throw .malformedSuggestion`
    /// rather than fabricate or drop the change.
    ///
    /// `loaded` is the merged ops WITH the ownership judgement they were read
    /// under (`AnnotationLoading.loadJudged`, P3c plan 2 Task 5) — one value,
    /// so the ops cannot reach this guard without their judgement. The guard
    /// asks the same withdrawn-or-not walk the Mac's accept guard asks,
    /// judged the same way, so a reviewer's Delete of somebody else's note —
    /// which no Mac honours — does not refuse this accept, and her Delete of
    /// her own does. A caller that genuinely wants the un-narrowed answer
    /// says `.honourEverything` by name.
    ///
    /// **A figure suggestion is never accepted here** (report plan 9c-1):
    /// it writes a cell, so it is the Mac grid's to accept, and this throws
    /// `acceptsInTheTable` before anything else is asked. A figure's comment,
    /// query or craft note accepts as Core's status-only figure accept
    /// (`FigureAnnotationOps`, tripwire 19).
    func makeAccept(
        for annotation: Annotation, currentParagraph: String? = nil,
        verifyingAgainst loaded: AnnotationLoading.JudgedOps? = nil
    ) throws -> Op {
        if FigureAnnotationOps.acceptsOnlyInTheTable(annotation, docId: docId) {
            throw WriteError.acceptsInTheTable(annotationId: annotation.id)
        }
        if let loaded, AnnotationDeriver.isWithdrawn(
            annotationId: annotation.id, in: loaded.ops, amendments: loaded.amendments) {
            throw WriteError.annotationWithdrawn(annotationId: annotation.id)
        }
        if let stamp = figureStamp {
            return FigureAnnotationOps.statusOnlyAccept(annotationId: annotation.id, stamp: stamp)
        }
        let changes: [Op.ParagraphChange]
        if annotation.kind == .suggestedChange {
            guard let pid = annotation.paragraphId, let bare = annotation.suggestedText else {
                if assertOnMalformed {
                    assertionFailure("malformed .suggestedChange reached makeAccept: \(annotation.id)")
                }
                throw WriteError.malformedSuggestion(annotationId: annotation.id)
            }
            // #153 S4: with a judged read, the live paragraph is that read's
            // own (the ops the guard verifies against), falling back as the
            // Mac's `Document.acceptAnnotation` does; the caller's snapshot
            // is used only where no read is given, so a Mac edit that synced
            // in while the view sat open is never spliced over.
            //
            // Final review F1, C2: the read's paragraph is the one in its
            // text that means the note's (Core's `acceptTarget`, the Mac's
            // own answer): a note left on a re-minted copy splices into the
            // original's live words, under the original's id. A paragraph
            // that has left the text is refused (RULING-5), never spliced
            // into the note's stale `priorText`. A read holding no manuscript
            // at all has nothing to judge by, and falls back as before.
            var writeId = pid
            let current: String
            // The paragraph the note was LEFT on (its creation line's), for
            // the reshaped rule (C1): `annotation.paragraphId` is where it
            // stands now, its home or a half.
            var anchored = pid
            var homes = ParagraphHomes.none
            if let loaded {
                let state = Deriver.deriveWithSequenceFallback(ops: loaded.ops)
                homes = state.homes
                anchored = loaded.ops.first { $0.opId == annotation.id }?.changes.first?.paragraphId ?? pid
                if state.sequence.isEmpty && state.paragraphs.isEmpty {
                    current = annotation.priorText ?? ""
                } else if let target = SuggestionSplice.acceptTarget(paragraphId: pid, span: annotation.span, in: state) {
                    writeId = target.id
                    current = target.text
                } else {
                    throw WriteError.suggestionAnchorLost(annotationId: annotation.id)
                }
            } else {
                current = currentParagraph ?? annotation.priorText ?? ""
            }
            // R-B (hardening 11-11 Task 5): the Mac's guard, from the same
            // Core plan — a suggestion whose splice is already in the text
            // (reopened over it after another device's archive or stet) is
            // accepted status-only, never spliced a second time. `loaded` is
            // the fresh judged read the detail view verifies against; without
            // it only the hand-typed arm (computed == current) can apply.
            // Without a judged read there is no history to consult:
            // `.nothingLoaded` (no ops) leaves only the hand-typed arm.
            let history = loaded ?? .nothingLoaded
            switch SuggestionSplice.planAccept(
                annotationId: annotation.id, anchoredOn: anchored, paragraphId: writeId, suggestion: bare,
                span: annotation.span,
                paragraph: current, ops: history.ops,
                amendments: history.amendments, homes: homes) {
            case .statusOnly:
                changes = []
            case .splice(let next):
                changes = [Op.ParagraphChange(paragraphId: writeId, prior: current, next: next)]
            case .anchorLost:
                // RULING-5: a span whose quoted phrase is gone is refused, not
                // guessed at — same decision, same shared splice, as the Mac.
                throw WriteError.suggestionAnchorLost(annotationId: annotation.id)
            case .changedSinceApplied:
                throw WriteError.suggestionChangedSinceApplied(annotationId: annotation.id)
            case .reshaped(let why):
                throw WriteError.suggestionParagraphReshaped(annotationId: annotation.id, why: why)
            }
        } else {
            // comment/query/craftNote: nothing to materialize.
            changes = []
        }
        // Under the told rule when it carries words and the book is at schema
        // 11 (`underTheToldRule`): `prior` is what this phone's fresh read held, so a Mac edit it had
        // not seen is told as one of Maugham's notes, not lost.
        return marked(
            makeLifecycleOp(for: annotation, kind: .claudeAccept, changes: changes, userResponse: nil))
    }

    /// Build a `claudeReject` op. Carries no manuscript change; the optional
    /// `reason` lands in `provenance.userResponse`.
    /// On a figure's stream it is Core's figure reject (`FigureAnnotationOps`,
    /// tripwire 19) — the line the Mac's `FigureDocument` writes.
    func makeReject(for annotation: Annotation, reason: String?) -> Op {
        if let stamp = figureStamp {
            return FigureAnnotationOps.reject(annotationId: annotation.id, reason: reason, stamp: stamp)
        }
        return makeLifecycleOp(for: annotation, kind: .claudeReject, changes: [], userResponse: reason)
    }

    /// Build a `claudeArchive` op. No manuscript change, no user response.
    /// On a figure's stream it is Core's figure archive (`FigureAnnotationOps`).
    func makeArchive(for annotation: Annotation) -> Op {
        if let stamp = figureStamp {
            return FigureAnnotationOps.archive(annotationId: annotation.id, stamp: stamp)
        }
        return makeLifecycleOp(for: annotation, kind: .claudeArchive, changes: [], userResponse: nil)
    }

    /// **Who writes a figure note's line** (report plan 9c-1): this phone's
    /// device and session, the clock and the forensic versions — the fields
    /// `makeLifecycleOp` stamps — as Core's `FigureAnnotationOps.Stamp`. Nil
    /// for a document's stream.
    private var figureStamp: FigureAnnotationOps.Stamp? {
        guard DocumentClass.isFigureDocId(docId) else { return nil }
        return FigureAnnotationOps.Stamp(
            figureId: docId, device: deviceId, session: session, at: now(),
            appVersion: appVersion, osVersion: osVersion)
    }

    /// Shared lifecycle-op assembly. The writer's `session` populates both
    /// `Op.session` and `provenance.sessionId`; `sequence` is nil (lifecycle ops
    /// never reorder paragraphs); `sourceAnnotationId` keys the op back to the
    /// creation op so `AnnotationDeriver` resolves the annotation's status.
    private func makeLifecycleOp(
        for annotation: Annotation,
        kind: OpKind,
        changes: [Op.ParagraphChange],
        userResponse: String?
    ) -> Op {
        makeLifecycleOp(
            sourceId: annotation.id, kind: kind, changes: changes, userResponse: userResponse)
    }

    /// The same line keyed by a bare id: one of Maugham's notes has no
    /// `Annotation`, only the id its answers name.
    private func makeLifecycleOp(
        sourceId: String,
        kind: OpKind,
        changes: [Op.ParagraphChange],
        userResponse: String?
    ) -> Op {
        Op(
            opId: ULID.generate(),
            docId: docId,
            at: now(),
            device: deviceId,
            session: session,
            kind: kind,
            changes: changes,
            sequence: nil,
            provenance: Op.Provenance(
                sessionId: session,
                annotationBody: nil,
                sourceAnnotationId: sourceId,
                userResponse: userResponse,
                appVersion: appVersion,
                osVersion: osVersion
            )
        )
    }

    // MARK: - Maugham's notes (told-not-silent plan 3, Task 4)

    /// **Keep This**, the line the Mac's `Document.keepThis` appends: an
    /// `annotationStet` naming the note, carrying `MaughamNotes.keptResponse`.
    /// Only the field values are shared (the constant, the kind, the id) — the
    /// Mac assembles its op through its own main-actor append funnel and the
    /// phone through `makeLifecycleOp`, so there is no op-building function to
    /// move to Core; `MaughamNoteAnswerTests` pins the Mac's reading of this
    /// shape. No manuscript text: `changes` is empty.
    ///
    /// Takes the judged note (`note`: the log as just read derives it, nil
    /// where it does not) and asks Core whether it may be answered so, as the
    /// Mac's verb does (#170 N6, tripwire 19): gone, settled or of the other
    /// kind, nothing is built.
    func makeKeepThis(_ note: MaughamNote?, noteId: String, docId: String) throws -> Op {
        try makeKeep(note, noteId: noteId, docId: docId, answer: .keepThis, response: MaughamNotes.keptResponse)
    }

    /// **Keep Both**, the line the Mac's `Document.keepBoth` appends: the same
    /// stet as Keep This, carrying `MaughamNotes.keptBothResponse`, behind
    /// the same question.
    func makeKeepBoth(_ note: MaughamNote?, noteId: String, docId: String) throws -> Op {
        try makeKeep(note, noteId: noteId, docId: docId, answer: .keepBoth, response: MaughamNotes.keptBothResponse)
    }

    private func makeKeep(
        _ note: MaughamNote?, noteId: String, docId: String, answer: MaughamNotes.Answer, response: String
    ) throws -> Op {
        guard docId == self.docId, MaughamNotes.isNoteId(noteId), note.map({ $0.id == noteId }) ?? true,
              MaughamNotes.refusal(answering: note, with: answer) == nil else {
            throw WriteError.noteChanged(noteId: noteId)
        }
        return makeLifecycleOp(
            sourceId: noteId, kind: .annotationStet, changes: [], userResponse: response)
    }

    /// The reopen of a settled note: Core's `AnnotationInverse.reopenOp` for a
    /// stet (the Mac's `reopenMaughamNote` writes the same kind, same id, no
    /// response), so the decision of what undoes a stet stays in one place.
    func makeReopenMaughamNote(noteId: String, docId: String) throws -> Op {
        guard docId == self.docId, MaughamNotes.isNoteId(noteId),
              case .op(let op) = AnnotationInverse.reopenOp(
                undoing: .annotationStet, annotationId: noteId, currentStatus: .stetted,
                docId: docId, device: deviceId, session: session,
                appVersion: appVersion, osVersion: osVersion)
        else { throw WriteError.noteChanged(noteId: noteId) }
        return op
    }

    /// Build the compensating `annotation_reopen` op for a rejected/archived
    /// annotation. The inverse DECISION — which resolution kinds have a reopen
    /// inverse, and the state-drift guard — lives entirely in
    /// `AnnotationInverse.reopenOp` (MaughamCore, cross-surface contract,
    /// tripwire 19); this only maps the annotation's local status to the
    /// resolution kind it undoes and adds the phone's write-path stamping
    /// (`docId`/`deviceId`/`session`, forensic `appVersion`/`osVersion`) —
    /// exactly the fields `makeLifecycleOp` stamps above.
    ///
    /// An accepted suggestion has NO reopen inverse — use `makeAcceptRevert`
    /// instead, which also restores the pre-accept text (Mac Revert parity).
    ///
    /// On a figure's stream (report plan 9c-1 Task 7) it is Core's figure
    /// reopen, or — for an accepted note that wrote no cell — Core's
    /// status-only revert, the Mac's `FigureDocument.reopenAnnotation` line.
    /// An accepted figure suggestion is the Mac grid's (`acceptsInTheTable`).
    func makeReopen(for annotation: Annotation) throws -> Op {
        if let stamp = figureStamp {
            do {
                return try FigureAnnotationOps.reopen(for: annotation, docId: docId, stamp: stamp)
            } catch FigureAnnotationOps.ReopenRefusal.acceptedInTheTable {
                throw WriteError.acceptsInTheTable(annotationId: annotation.id)
            } catch {
                throw WriteError.notReopenable(annotationId: annotation.id)
            }
        }
        let undone: OpKind
        switch annotation.status {
        case .rejected: undone = .claudeReject
        case .archived: undone = .claudeArchive
        case .stetted:  undone = .annotationStet
        case .open, .accepted:
            throw WriteError.notReopenable(annotationId: annotation.id)
        }
        guard case .op(let op) = AnnotationInverse.reopenOp(
            undoing: undone,
            annotationId: annotation.id,
            currentStatus: annotation.status,
            docId: docId, device: deviceId, session: session,
            appVersion: appVersion, osVersion: osVersion
        ) else {
            // State drifted since this view last re-derived (e.g. another
            // device already reopened it) — no op to append.
            throw WriteError.notReopenable(annotationId: annotation.id)
        }
        return op
    }

    /// Full revert of an accepted suggestion — same behavior as the Mac
    /// Annotations pane's Revert: restores the pre-accept text over whatever
    /// the paragraph currently holds AND reopens the annotation (user decision
    /// 2026-07-09; `claudeAcceptRevert` WITH changes, mirroring the Mac's
    /// `Document.revertAcceptedAnnotation`).
    ///
    /// Writes only into Core's `revertTarget` (#173 R3): the paragraph that
    /// holds the accept's words now, under its own id, with its own words as
    /// `prior` — never the accepted id read raw, never another paragraph's
    /// words. The caller is responsible for the drift confirm
    /// (`acceptedTextDrifted`, the Mac's question).
    ///
    /// The caller marks the line: a revert whose `prior` is not the words
    /// that stand (the phone had not seen them) then raises a note holding
    /// them (plan 4, Task 4), and it ends one only where its `prior` is the
    /// chosen words (R9).
    private func makeAcceptRevert(
        for annotation: Annotation, acceptOp: Op, into id: String, currentParagraph: String
    ) throws -> Op {
        guard let change = acceptOp.changes.first else {
            throw WriteError.malformedAcceptRevert(annotationId: annotation.id)
        }
        let restored = change.prior ?? ""
        return Op(
            opId: ULID.generate(),
            docId: docId, at: now(),
            device: deviceId, session: session,
            kind: .claudeAcceptRevert,
            changes: [Op.ParagraphChange(
                paragraphId: id, prior: currentParagraph, next: restored)],
            sequence: nil,
            provenance: Op.Provenance(
                sessionId: session,
                sourceAnnotationId: annotation.id,
                appVersion: appVersion,
                osVersion: osVersion)
        )
    }

    // MARK: - Build + coordinated append

    @discardableResult
    func accept(
        _ annotation: Annotation, currentParagraph: String? = nil,
        verifyingAgainst loaded: AnnotationLoading.JudgedOps? = nil
    ) async throws -> Op {
        await ensureManifestDownloaded()
        return try await append(makeAccept(
            for: annotation, currentParagraph: currentParagraph,
            verifyingAgainst: loaded))
    }

    @discardableResult
    func reject(_ annotation: Annotation, reason: String?) async throws -> Op {
        try await append(makeReject(for: annotation, reason: reason))
    }

    @discardableResult
    func archive(_ annotation: Annotation) async throws -> Op {
        try await append(makeArchive(for: annotation))
    }

    /// Answer one of Maugham's notes with Keep This. See `makeKeepThis`.
    @discardableResult
    func keepThis(_ note: MaughamNote?, noteId: String, docId: String) async throws -> Op {
        try await append(makeKeepThis(note, noteId: noteId, docId: docId))
    }

    /// Answer a possible duplicate with Keep Both. See `makeKeepBoth`.
    @discardableResult
    func keepBoth(_ note: MaughamNote?, noteId: String, docId: String) async throws -> Op {
        try await append(makeKeepBoth(note, noteId: noteId, docId: docId))
    }

    /// Reopen a note this phone or another device answered. See
    /// `makeReopenMaughamNote`.
    @discardableResult
    func reopenMaughamNote(noteId: String, docId: String) async throws -> Op {
        try await append(makeReopenMaughamNote(noteId: noteId, docId: docId))
    }

    /// Reopen a rejected/archived annotation. See `makeReopen`.
    @discardableResult
    func reopen(_ annotation: Annotation) async throws -> Op {
        try await append(makeReopen(for: annotation))
    }

    /// **Reopen & Revert's plan** (R-B fix round 1):
    /// Core's one revert decision (`SuggestionSplice.revertPlan`, the Mac's
    /// too), over `ops`, the read the press is planned on. The newest accept
    /// that carried text is restored into Core's `revertTarget` (#173 R3):
    /// refused where its paragraph was joined, split or guessed away since
    /// (`revertParagraphReshaped`) or has left the text
    /// (`revertParagraphGone`) — this writer's own guard, whatever the view
    /// checked. Where no accept ever carried text — the writer typed the
    /// suggestion, so every accept was status-only — Revert writes a
    /// `claudeAcceptRevert` with no change: the note reopens and the
    /// writer's words stay (RULING-29).
    func makeRevert(for annotation: Annotation, in ops: [Op]) throws -> Op {
        if FigureAnnotationOps.acceptsOnlyInTheTable(annotation, docId: docId) {
            throw WriteError.acceptsInTheTable(annotationId: annotation.id)
        }
        switch SuggestionSplice.revertPlan(annotationId: annotation.id, in: ops) {
        case .restore(let accept):
            let state = Deriver.deriveWithSequenceFallback(ops: ops)
            switch SuggestionSplice.revertTarget(of: accept, in: state, ops: ops) {
            case .paragraph(_, let text) where text == accept.changes.first?.prior ?? "":
                // It reads as before the accept already: the note reopens
                // and no words are written, as on the Mac.
                return marked(makeLifecycleOp(
                    for: annotation, kind: .claudeAcceptRevert, changes: [], userResponse: nil))
            case .paragraph(let id, let text):
                return marked(try makeAcceptRevert(for: annotation, acceptOp: accept, into: id, currentParagraph: text))
            case .paragraphs(let rewrite):
                // The accept split its paragraph or emptied it: Core's one
                // line takes the pieces out or brings the paragraph back. It
                // carries those records, so only a book that holds the rule
                // takes it; in an older one the revert is refused, as before.
                guard bookHoldsTheToldRule() else {
                    if rewrite.returns { throw WriteError.revertParagraphGone(annotationId: annotation.id) }
                    throw WriteError.revertParagraphReshaped(annotationId: annotation.id, why: .split)
                }
                let line = try makeAcceptRevert(
                    for: annotation, acceptOp: accept, into: rewrite.paragraphId, currentParagraph: rewrite.prior)
                do {
                    return try rewrite.line(
                        line, base: state.sequence, homes: state.homes,
                        unmatchedCopies: Set(state.unmatchedCopies.map(\.paragraphId)),
                        witness: { state.latestChange[$0] })
                } catch {
                    throw WriteError.revertParagraphReshaped(annotationId: annotation.id, why: error)
                }
            case .reshaped(let why):
                throw WriteError.revertParagraphReshaped(annotationId: annotation.id, why: why)
            case .gone:
                throw WriteError.revertParagraphGone(annotationId: annotation.id)
            }
        case .reopenOnly:
            return marked(makeLifecycleOp(
                for: annotation, kind: .claudeAcceptRevert, changes: [], userResponse: nil))
        }
    }

    /// **Reopen & Revert against a fresh judged read** (whole-branch review
    /// I2; #153 S4, as `makeAccept`'s `verifyingAgainst`): the plan and the
    /// paragraph the revert writes over come from the same read, taken at the
    /// press, never the detail view's snapshot, so the `prior` is the text
    /// the phone is putting the old words over (a Mac edit that synced in
    /// while the view sat open included).
    func makeRevert(
        for annotation: Annotation, verifyingAgainst fresh: AnnotationLoading.JudgedOps
    ) throws -> Op {
        try makeRevert(for: annotation, in: fresh.ops)
    }

    /// **The drift confirm before Reopen & Revert**: Core's one answer, the
    /// Mac's `Document.acceptedTextDrifted` too (#173 R3), over `read`.
    static func acceptedTextDrifted(annotationId: String, in read: AnnotationLoading.JudgedOps) -> Bool {
        SuggestionSplice.acceptedTextDrifted(
            annotationId: annotationId, ops: read.ops, in: Deriver.deriveWithSequenceFallback(ops: read.ops))
    }

    /// What that confirm says: Core's words, the Mac's too. That nothing in
    /// the text will change where the writer has put the old words back
    /// (#177 U2); else that edits go, and any other suggestion accepted in
    /// the paragraph since.
    static func revertConfirmMessage(annotationId: String, in read: AnnotationLoading.JudgedOps) -> String {
        let state = Deriver.deriveWithSequenceFallback(ops: read.ops)
        return SuggestionSplice.revertConfirmMessage(
            leavesTheWords: SuggestionSplice.revertLeavesTheWords(annotationId: annotationId, ops: read.ops, in: state),
            others: SuggestionSplice.othersARevertTakesOut(annotationId: annotationId, ops: read.ops, in: state))
    }

    /// **The phone marks a line only when it carries words, and only in a
    /// book at schema 11** (whole-branch review, T5 M1; told-not-silent plan 4,
    /// Task 3). A line with `changes` goes through `Op.markedStepTwo()` (this
    /// build's order rule, at or above the told rule 3; no marks: the phone
    /// writes into paragraphs it read, mints none and removes none; it writes
    /// no bootstrap, so the words-only rule 4 changes nothing it writes), as
    /// the Mac's do, so the fold can judge what it
    /// replaced. A wordless line (a status-only accept, a comment's Mark
    /// answered, a reopen-only revert, a reject, an archive, a stet) has
    /// nothing to judge and is written plain: marking it would make a log no
    /// newer build has written a step-2 log. And in a book not yet raised to
    /// 11 (no told-rule Mac has opened it, or the number cannot be read) even
    /// a line with words is written plain: an old Mac that opens that book
    /// would meet a line it cannot judge. Every phone line that may carry
    /// words asks this, and nothing else.
    static func underTheToldRule(_ op: Op, bookHoldsTheRule: Bool) -> Op {
        op.changes.isEmpty || !bookHoldsTheRule ? op : op.markedStepTwo()
    }

    /// `underTheToldRule` for this writer's book; the number is read at the
    /// press, and only for a line that carries words.
    private func marked(_ op: Op) -> Op {
        Self.underTheToldRule(
            op, bookHoldsTheRule: op.changes.isEmpty ? false : bookHoldsTheToldRule())
    }

    /// Faults the manifest in before a press that may be marked reads its
    /// number (as `ProjectsBrowser.refresh` does): an evicted file reads empty
    /// with no error, which would write plain in a book at 11. Best-effort; a
    /// failure leaves the read to say "no number". The sync `make…` builders
    /// stay sync, so the async entry points below call this first.
    private func ensureManifestDownloaded() async {
        let url = projectRoot.appendingPathComponent(ProjectManifest.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? await DownloadCoordinator(downloader: io).ensureDownloaded(url)
    }

    /// Whether the book's manifest, on disk now, is at schema 11 or above:
    /// the phone's own coordinated read, the minimal probe of the one field,
    /// never a decode. Unreadable, evicted (reads empty) or numberless is
    /// "does not hold the rule". The phone writes no manifest and raises
    /// nothing.
    private func bookHoldsTheToldRule() -> Bool {
        let url = projectRoot.appendingPathComponent(ProjectManifest.fileName)
        let number = (try? io.coordinatedRead(at: url)).flatMap(ProjectManifest.schemaVersion(of:))
        return ProjectManifest.holdsTheToldRule(schemaVersion: number)
    }

    /// The accept Reopen & Revert takes back and the drift confirm reads —
    /// the detail view's one lookup (Core's `newestAppliedAccept`).
    static func acceptToRevert(annotationId: String, in ops: [Op]) -> Op? {
        SuggestionSplice.newestAppliedAccept(annotationId: annotationId, in: ops)
    }

    /// Reopen & Revert against a fresh read, as the detail view asks it.
    /// See `makeRevert(for:verifyingAgainst:)`.
    @discardableResult
    func revert(
        _ annotation: Annotation, verifyingAgainst fresh: AnnotationLoading.JudgedOps
    ) async throws -> Op {
        await ensureManifestDownloaded()
        return try await append(makeRevert(for: annotation, verifyingAgainst: fresh))
    }

    /// Append one op as a chained JSONL line to this device's op-log stream,
    /// then seal it. The store creates intermediate directories and the file
    /// itself on first use, and it — not this writer — owns the encoding, so
    /// the bytes the phone writes are by construction the bytes the Mac reads.
    ///
    /// The seal is per op, for the reason the type comment gives: the phone's
    /// ops are rare lifecycle decisions, not a keystroke stream.
    private func append(_ op: Op) async throws -> Op {
        try await Self.appendChained(
            op, to: try opLogURL(), identity: identity,
            docId: docId, projectRoot: projectRoot)
        return op
    }

    /// The one main-actor hop, doing the line and its seal inside it.
    @MainActor
    private static func appendChained(
        _ op: Op, to url: URL, identity: DeviceIdentity,
        docId: String, projectRoot: URL
    ) async throws {
        // Who wrote this, BEFORE what they wrote (P2a, spec §2.1): a reader
        // meeting the seal below should already have the record that says
        // whose key it is. Best-effort — `PhoneDeviceRecord` never fails a
        // write — and quiet, because a record that already says this touches
        // no file.
        await PhoneDeviceRecord.ensure(in: projectRoot, identity: identity)
        // **The default single-signer trust, on purpose** (P3c plan 2, C7).
        // This store only ever APPENDS and SEALS — it never reads for the
        // phone (the phone's reads go through `OpLogStore`, whose `trust()` is
        // the verified table) — and the chained write asks one question of
        // the closure, *is this key `.mine`*, because the truncating rewrite
        // is licensed by this file having one writer. The phone holds one key,
        // so the default answers that exactly as the table would
        // (`PhoneChainPolicyTests`). A READ through this store would need the
        // table; `TripwirePhoneGrepTest`'s write-only census keeps one out.
        let store = JSONLAppendStore<Op>(
            fileURL: url,
            chain: ChainPolicy(
                identity: identity, state: .shared,
                docId: docId, projectURL: projectRoot))
        try await store.append(op)
        try await store.appendSeal()
    }
}


extension AnnotationWriter.WriteError: LocalizedError {
    /// A raw Foundation rendering of these ("…WriteError error 3.") reached a
    /// writer once (branch review); every case names itself now.
    var errorDescription: String? {
        switch self {
        case .malformedSuggestion:
            return "This suggestion is malformed and can’t be applied."
        case .notReopenable:
            return "This annotation can’t be reopened — its status changed on another device."
        case .noteChanged:
            return "This note has changed on another device — go back and reopen the review to try again."
        case .malformedAcceptRevert:
            return "This accept can’t be reverted — its record is incomplete."
        case .suggestionAnchorLost:
            return "The passage this suggestion would replace is no longer in the paragraph. The suggestion stays open — ask Claude for a fresh one."
        case .suggestionChangedSinceApplied:
            return SuggestionSplice.changedSinceAppliedSentence
        case .suggestionParagraphReshaped(_, let why):
            return SuggestionSplice.reshapedSentence(why)
        case .annotationWithdrawn:
            return "You deleted this suggestion on another device, so it can no longer be applied."
        case .acceptsInTheTable:
            return "A suggested change to a table cell is accepted in the table, on your Mac."
        case .revertParagraphReshaped(_, let why):
            return SuggestionSplice.revertRefusedSentence(why)
        case .revertParagraphGone:
            return SuggestionSplice.revertGoneSentence()
        }
    }
}
