import SwiftUI
import MaughamCore

/// Annotation triage detail + write surface (Task F.5). The screen the writer
/// lands on after tapping a row in `AnnotationsListView`: it shows the
/// paragraph context + Claude's note, then offers the three lifecycle actions
/// (Accept / Reject… / Archive) wired to `AnnotationWriter`.
///
/// # The cross-device race-collapse (spec §3.9 / §5.3)
/// The annotation arrives as it was loaded by the list, which may be seconds
/// stale — the writer could have resolved it on the Mac in the meantime. So on
/// appear we RE-DERIVE from the doc's current op log: reload ops, re-run the
/// annotation projection, and look the annotation up by `id`. If it's no longer
/// `.open`, we hide the action buttons and show "Already resolved on another
/// device." rather than letting the writer append a second, conflicting
/// resolution op. (The writer is append-only and the Mac's deriver is
/// last-resolution-wins, so a double-resolve isn't catastrophic — but surfacing
/// the truth beats a phantom second action.)
///
/// # Uniform three-action model (Query included)
/// Per spec §3.9 the lifecycle is exactly accept / reject / archive. We don't
/// special-case `.query` with a separate "reply" op — there is no reply op. A
/// Query's answer is just the reject-reason text, which `AnnotationWriter`
/// already routes into `provenance.userResponse`. So all kinds get the same
/// three actions; the only `.query` nicety is labelling Accept as "Mark
/// answered" and the reason sheet as "Reply" (both feed `userResponse`). This
/// keeps the surface honest about what actually persists.
@MainActor
struct AnnotationDetailView: View {
    /// The annotation as the list loaded it — possibly stale, possibly already
    /// resolved elsewhere. We re-derive `current` from disk on appear.
    let annotation: Annotation
    let projectId: ProjectId
    let projectURL: URL
    let docId: String
    let recents: RecentsTracker
    /// Whether this note was already resolved when the detail opened (entered
    /// from a resolved row in All mode). Drives the read-only review branch and
    /// keeps `rederive()` from mistaking a pure review for the cross-device race.
    let openedResolved: Bool
    /// Called after THIS view resolves the annotation (accept/reject/archive), so
    /// the list can reload and drop the now-resolved item from the open set —
    /// the visible "handled" signal. Default no-op for previews/tests.
    var onResolved: () -> Void = {}
    /// This load's posture cache (P3c plan 2, Task 6): which verbs this phone
    /// may offer for `docId`. Owned by `AnnotationsStore` and replaced on every
    /// reload, so a permit changed on the Mac shows on the next pull.
    let postures: PhonePosture
    /// **The figure this note is on, when `docId` is a figure's stream**
    /// (report plan 9c-1 Task 7): its registry title (`FigureRecord.listTitle`)
    /// for the anchor line. Nil for a document's note.
    let figureTitle: String?
    /// The book's formula names and locale a figure suggestion is read
    /// under — the cards' one reader (`AnnotationsStore.figureReading`).
    let figureReading: @MainActor () async -> PhoneFigureBook.SuggestionReading?

    /// A figure suggestion's before and after as cell text, read off the
    /// figure's table by the appear re-derive (`SuggestionDisplay.figureCells`).
    @State private var figureCells: SuggestionDisplay.FigureCells?

    /// What the door answered for this piece. Starts unanswered — only the
    /// reviewer row, so no disposition is drawn before the door has spoken —
    /// and is re-asked by every perform before it writes.
    @State private var posture: Posture = PhonePosture.unanswered

    /// The freshest copy we have. Starts as the loaded `annotation`; replaced by
    /// the re-derived value (or left as-is if the reload fails / can't find it).
    @State private var current: Annotation
    /// The reloaded paragraph map, for best-effort "current paragraph text" on
    /// non-suggestion kinds. Empty until the appear re-derive runs.
    @State private var paragraphs: [String: String] = [:]
    /// The ops last read (with the ownership judgement they were read
    /// under): `rederive()`'s, replaced by Reopen & Revert's press-time read
    /// (`adopt`). The accept guard's and the revert's fallback when a fresh
    /// read fails.
    @State private var loaded: AnnotationLoading.JudgedOps = .nothingLoaded
    private var loadedOps: [Op] { loaded.ops }
    /// Drives the drift-confirm sheet before a Reopen-&-Revert (Mac parity:
    /// `AnnotationsPane.revert` gates behind `acceptedTextDrifted`).
    @State private var showRevertDriftConfirm = false

    /// True once the appear re-derive establishes the annotation is no longer
    /// `.open` on disk (resolved on another device). Hides the action buttons.
    @State private var resolvedElsewhere = false
    /// Drives the action buttons' disabled + spinner state while a write is in
    /// flight, so a double-tap can't append two ops.
    @State private var resolving = false
    /// True after THIS view's action succeeds, so we can show a confirmation +
    /// pop back to the list (which re-derives on next appearance).
    @State private var didResolveHere = false

    @State private var showRejectSheet = false
    @State private var rejectText = ""

    @State private var errorMessage: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(
        annotation: Annotation,
        projectId: ProjectId,
        projectURL: URL,
        docId: String,
        recents: RecentsTracker,
        postures: PhonePosture,
        figureTitle: String? = nil,
        figureReading: @escaping @MainActor () async -> PhoneFigureBook.SuggestionReading? = { nil },
        onResolved: @escaping () -> Void = {}
    ) {
        self.annotation = annotation
        self.projectId = projectId
        self.projectURL = projectURL
        self.docId = docId
        self.recents = recents
        self.postures = postures
        self.figureTitle = figureTitle
        self.figureReading = figureReading
        self.onResolved = onResolved
        _current = State(initialValue: annotation)
        self.openedResolved = (annotation.status != .open)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                contextSection
                noteSection
                if openedResolved {
                    reviewNotice
                } else if resolvedElsewhere || didResolveHere {
                    resolvedNotice
                } else if current.status == .open {
                    actionButtons
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(kindTitle)
        .navigationBarTitleDisplayMode(.inline)
        // Record the project in recents (so the list sections it under "Recent"
        // next time), then collapse the cross-device race by re-deriving status.
        .task {
            recents.recordOpen(projectId)
            await rederive()
            posture = await postures.posture(forDocId: docId, in: projectURL)
        }
        // C5: back at the front, ask the door again — the Mac may have
        // changed this phone's permit while the app was away.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { posture = await postures.askAgain(forDocId: docId, in: projectURL) }
        }
        .sheet(isPresented: $showRejectSheet) {
            rejectSheet
        }
        .confirmationDialog(
            "The paragraph has changed since this was accepted. Revert anyway?",
            isPresented: $showRevertDriftConfirm,
            titleVisibility: .visible
        ) {
            Button("Revert Anyway", role: .destructive) {
                Task { await performRevert() }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            "Couldn't apply",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: AnnotationsIcons.kindSymbol(current.kind))
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(kindTitle)
                .font(.headline)
            if current.isStale {
                Text("stale")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.yellow.opacity(0.25), in: Capsule())
            }
        }
    }

    /// Human label for the annotation kind, also the nav title.
    /// Delegates to `AnnotationKind.displayName` (MaughamCore) — single source
    /// shared with the Mac surface.
    private var kindTitle: String { current.kind.displayName }

    // MARK: - Paragraph context

    /// For a `.suggestedChange` show a clear before/after (priorText "Current" →
    /// suggestedText "Suggested"). For other kinds, show the current paragraph
    /// text if we can find it in the reloaded map (best-effort; absent for
    /// `.craftNote`, which has no paragraphId).
    @ViewBuilder
    private var contextSection: some View {
        if let figureTitle {
            figureContext(figureTitle)
        } else if current.kind == .suggestedChange {
            VStack(alignment: .leading, spacing: 12) {
                // "Current" matches the suggestion's grain — the SPAN's original
                // text for a sub-paragraph suggestion, else the whole paragraph —
                // so a one-word change reads `very angry → furious`, not
                // `<whole paragraph> → furious` (SuggestionDisplay, shared w/ Mac).
                if let prior = SuggestionDisplay.before(for: current), !prior.isEmpty {
                    labeledBlock("Current", text: Self.displayText(prior), tint: .secondary)
                }
                if let next = current.suggestedText {
                    labeledBlock("Suggested", text: Self.displayText(next), tint: .green)
                }
            }
        } else if let context = paragraphContext, !context.isEmpty {
            labeledBlock("Paragraph", text: Self.displayText(context), tint: .secondary)
        }
    }

    /// **A note on a table figure** (report plan 9c-1 Task 7): where it
    /// points ("C3 · Table: Sales", or "cells deleted"), and for a suggestion
    /// the cell as it stands beside what it proposes — Core's words, the
    /// Mac queue's (tripwire 19).
    @ViewBuilder
    private func figureContext(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            labeledBlock("Where", text: SuggestionDisplay.figureAnchorLine(for: current, figureTitle: title),
                         tint: .secondary)
            if let cells = figureCells {
                if let before = cells.before {
                    labeledBlock("Current", text: before.isEmpty ? Self.emptyCell : before, tint: .secondary)
                }
                labeledBlock("Suggested", text: cells.after.isEmpty ? Self.emptyCell : cells.after, tint: .green)
            }
        }
    }

    /// How an empty cell reads in a figure suggestion.
    nonisolated static let emptyCell = "(empty)"

    /// Best-effort paragraph text for a non-suggestion annotation, from the
    /// reloaded paragraph map keyed by `paragraphId`.
    private var paragraphContext: String? {
        guard let pid = current.paragraphId else { return nil }
        return paragraphs[pid]
    }

    /// Strip inline `<!--t-XXXXXX-->` task anchors before showing manuscript
    /// paragraph text (priorText / suggestedText / current paragraph). These
    /// fields are raw manuscript bodies from the op log, which carry inline task
    /// anchors mid-line; without this they render verbatim in the context blocks
    /// (the same anchor-leak class as the screenplay reader). Paragraph `¶`
    /// anchors don't appear here — they're own-line separators, never inside a
    /// paragraph body — so only the task-anchor strip is needed. Routed through
    /// the shared `MarkdownDisplayFilter` (single source of truth, CLAUDE.md).
    /// Pure + static (and `nonisolated` — touches no actor state) so it's
    /// unit-testable without hopping to the main actor.
    nonisolated static func displayText(_ raw: String) -> String {
        MarkdownDisplayFilter.stripTaskAnchorsInline(raw)
    }

    private func labeledBlock(_ label: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.body)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Claude's note

    @ViewBuilder
    private var noteSection: some View {
        if !current.body.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("CLAUDE’S NOTE")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(current.body)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Actions

    /// Accept / Reject… / Archive, disabled while a write is in flight. For a
    /// Query the affirmative reads "Mark answered" and the reject sheet reads
    /// "Reply" — both still feed `userResponse`, no extra op kinds (see header).
    ///
    /// **Only the verbs this phone's posture offers are drawn** (P3c plan 2,
    /// Task 6): a reviewer sees none, an author of some pieces sees them on
    /// her pieces only. Hidden, not disabled — the decision is
    /// `PhonePosture.openNoteVerbs`, pinned without a window.
    @ViewBuilder
    private var actionButtons: some View {
        VStack(spacing: 12) {
            ForEach(PhonePosture.openNoteVerbs(for: current, docId: docId, under: posture), id: \.self) { verb in
                verbButton(verb)
            }

            if resolving {
                ProgressView().padding(.top, 4)
            }
        }
        .disabled(resolving)
        .padding(.top, 8)
    }

    @ViewBuilder
    private func verbButton(_ verb: PhonePosture.Verb) -> some View {
        switch verb {
        case .accept:
            Button {
                Task { await performAccept() }
            } label: {
                Label(acceptLabel, systemImage: "checkmark.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        case .reject:
            Button {
                rejectText = ""
                showRejectSheet = true
            } label: {
                Label(rejectLabel, systemImage: "xmark.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        case .archive:
            Button {
                Task { await performArchive() }
            } label: {
                Label("Archive", systemImage: "archivebox")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        case .reopen, .reopenAndRevert, .keepNote, .reopenNote:
            EmptyView()
        }
    }

    private var acceptLabel: String { current.kind == .query ? "Mark answered" : "Accept" }
    private var rejectLabel: String { current.kind == .query ? "Reply…" : "Reject…" }

    /// Read-only recorded outcome for a note entered already-resolved (All mode).
    /// Reuses the status-chip vocabulary; falls back to a generic label/symbol for
    /// the theoretically-open case (never reached here since `openedResolved` gates
    /// this branch). Shows the writer's recorded response when present.
    @ViewBuilder
    private var reviewNotice: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: AnnotationStatusChip.symbol(current.status) ?? "checkmark.seal")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AnnotationStatusChip.label(current.status) ?? "Resolved")
                        .foregroundStyle(.secondary)
                    if let r = current.userResponse, !r.isEmpty {
                        Text(r).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            reopenAffordance
            if resolving {
                ProgressView()
            }
        }
        .padding(.top, 8)
    }

    /// Reopen surface for a resolved note (Task 8, unified-undo): rejected/
    /// archived get a plain Reopen; an accepted suggestion gets "Reopen &
    /// Revert" (full text restore — Mac Revert parity, user decision
    /// 2026-07-09) gated behind a drift confirm when the paragraph has moved
    /// on since the accept. `AnnotationInverse` (MaughamCore) owns which
    /// resolutions are reopenable at all (tripwire 19); this view only decides
    /// which affordance to show for the status it already has in hand.
    ///
    /// Drawn only where this phone's posture offers it (P3c plan 2, Task 6):
    /// Reopen follows `.dispose`, Reopen & Revert `.acceptOrReject`
    /// (`PhonePosture.reopenVerb`), so a reviewer's phone offers no reopen of
    /// somebody else's archive.
    @ViewBuilder
    private var reopenAffordance: some View {
        switch PhonePosture.reopenVerb(for: current, docId: docId, under: posture) {
        case .reopen?:
            Button {
                Task { await performReopen() }
            } label: {
                Label("Reopen", systemImage: "arrow.uturn.backward.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(resolving)
        case .reopenAndRevert?:
            Button {
                requestRevert()
            } label: {
                Label("Reopen & Revert", systemImage: "arrow.uturn.backward.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(resolving)
        case .accept?, .reject?, .archive?, .keepNote?, .reopenNote?, nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private var resolvedNotice: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal")
                .foregroundStyle(.secondary)
            Text(didResolveHere ? "Done." : "Already resolved on another device.")
                .foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }

    // MARK: - Reject / Reply sheet

    private var rejectSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        current.kind == .query ? "Your reply" : "Reason (optional)",
                        text: $rejectText,
                        axis: .vertical
                    )
                    .lineLimit(3...8)
                } footer: {
                    Text(current.kind == .query
                        ? "Your reply is recorded with the annotation for Claude to read."
                        : "An optional note recorded with the rejection.")
                }
            }
            .navigationTitle(current.kind == .query ? "Reply" : "Reject")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showRejectSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(current.kind == .query ? "Send" : "Reject") {
                        showRejectSheet = false
                        Task { await performReject() }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Write actions

    private func makeWriter() -> AnnotationWriter {
        AnnotationWriter(
            projectRoot: projectURL,
            docId: docId,
            appVersion: appVersion,
            osVersion: "iOS " + UIDevice.current.systemVersion
        )
    }

    private func performAccept() async {
        await runWrite(.accept) { writer in
            // A malformed `.suggestedChange` throws here rather than appending an
            // empty accept (which would mark it accepted while materializing
            // nothing — silent data loss). Surface it as an alert.
            do {
                // Verify against a FRESH read (not the view's loaded snapshot):
                // a withdraw that synced in while this view sat open must
                // refuse the splice (RULING-22; same shared rule as the Mac).
                // Judged (P3c plan 2, Task 5): a withdrawal only counts if the
                // Mac would honour it — a reviewer's Delete of somebody else's
                // note deletes nothing, on the Mac or here.
                let fresh = (try? await AnnotationLoading.loadJudged(
                    docId: docId, from: await postures.judgingStore(for: projectURL))) ?? loaded
                // The splice reads its paragraph from this same read (#153
                // S4), never the view's snapshot, which can be stale.
                try await writer.accept(current, verifyingAgainst: fresh)
            } catch AnnotationWriter.WriteError.malformedSuggestion {
                errorMessage = "This suggestion is malformed and can’t be applied."
                throw CancelledWrite()
            } catch AnnotationWriter.WriteError.acceptsInTheTable {
                errorMessage = AnnotationWriter.WriteError.acceptsInTheTable(annotationId: current.id)
                    .localizedDescription
                throw CancelledWrite()
            } catch AnnotationWriter.WriteError.annotationWithdrawn {
                errorMessage = "You deleted this suggestion on another device, so it can no longer be applied."
                throw CancelledWrite()
            } catch AnnotationWriter.WriteError.suggestionAnchorLost {
                // RULING-5's told-why half, phone surface: same refusal, same
                // words as the Mac pane.
                errorMessage = "The passage this suggestion would replace is no longer in the paragraph, so applying it could put the replacement in the wrong place. The suggestion stays open — ask Claude for a fresh one."
                throw CancelledWrite()
            }
        }
    }

    private func performReject() async {
        let reason = rejectText.trimmingCharacters(in: .whitespacesAndNewlines)
        await runWrite(.reject) { writer in
            try await writer.reject(current, reason: reason.isEmpty ? nil : reason)
        }
    }

    private func performArchive() async {
        await runWrite(.archive) { writer in
            try await writer.archive(current)
        }
    }

    private func performReopen() async {
        await runWrite(.reopen) { writer in
            do {
                try await writer.reopen(current)
            } catch AnnotationWriter.WriteError.notReopenable {
                errorMessage = "This note has already changed — go back and reopen the review to try again."
                throw CancelledWrite()
            }
        }
    }

    /// Drift-confirm gate before reverting an accepted suggestion (Mac parity:
    /// `AnnotationsPane.revert`/`Document.acceptedTextDrifted`). Only prompts
    /// when the live paragraph no longer matches the accept's recorded `next`
    /// — a revert restores the PRE-accept text over whatever is there now, so
    /// a drifted revert would clobber intervening edits.
    ///
    /// Asked of a fresh read taken at the press (whole-branch review I2), so a
    /// Mac edit that synced in while the view sat open is confirmed.
    private func requestRevert() {
        Task {
            adopt(await freshRead())
            if acceptedTextDrifted {
                showRevertDriftConfirm = true
            } else {
                await performRevert()
            }
        }
    }

    /// The judged read of the document now, or the view's own when it fails
    /// (`performAccept`'s fallback).
    private func freshRead() async -> AnnotationLoading.JudgedOps {
        (try? await AnnotationLoading.loadJudged(
            docId: docId, from: await postures.judgingStore(for: projectURL))) ?? loaded
    }

    /// Takes `read` as the view's ops and paragraphs (what the drift confirm
    /// and the gone-paragraph guard read).
    private func adopt(_ read: AnnotationLoading.JudgedOps) {
        loaded = read
        paragraphs = Deriver.derive(ops: read.ops).paragraphs
    }

    private func performRevert() async {
        await runWrite(.reopenAndRevert) { writer in
            // The revert's plan and `prior` come from a read taken now, never
            // the snapshot (#153 S4, as Accept; whole-branch review I2).
            let fresh = await freshRead()
            adopt(fresh)
            // Gone-paragraph guard: the paragraph this accept applied to no
            // longer exists (deleted on the Mac, say). The drift-confirm
            // silently skips on nil, and a revert here would write a phantom
            // `claudeAcceptRevert` against a nonexistent paragraph — decline
            // with the existing alert instead. Only where there is text to
            // restore: with no text-carrying accept (the writer typed the
            // suggestion) Revert just reopens the note (`makeRevert`).
            guard latestAcceptOp == nil || currentParagraphText != nil else {
                errorMessage = "The paragraph this change applied to no longer exists in the manuscript, so it can't be reverted."
                throw CancelledWrite()
            }
            do {
                try await writer.revert(current, verifyingAgainst: fresh)
            } catch AnnotationWriter.WriteError.malformedAcceptRevert {
                errorMessage = "This accepted change is malformed and can’t be reverted."
                throw CancelledWrite()
            }
        }
    }

    /// The newest `claudeAccept` for `current` that CARRIES a change, from
    /// the ops `rederive()` already loaded — Core's one lookup, the Mac's
    /// `revertAcceptedAnnotation` asks the same (tripwire 19). A status-only
    /// accept (R-B's guard, or a rewind's re-accept) moved no text and has
    /// nothing to revert to.
    private var latestAcceptOp: Op? {
        AnnotationWriter.acceptToRevert(annotationId: current.id, in: loadedOps)
    }

    /// Live paragraph text for `current`, from the reloaded paragraph map.
    private var currentParagraphText: String? {
        current.paragraphId.flatMap { paragraphs[$0] }
    }

    /// True iff the paragraph has drifted since the accept — mirrors the
    /// Mac's `Document.acceptedTextDrifted`. False (no confirm) when there's
    /// no accept op / no change / no live paragraph, since the revert itself
    /// loud-no-ops those cases.
    private var acceptedTextDrifted: Bool {
        guard let acceptOp = latestAcceptOp, let change = acceptOp.changes.first,
              let live = currentParagraphText else { return false }
        return live != change.next
    }

    /// Shared write driver: guards against re-entrancy, runs `body`, and on
    /// success marks the annotation resolved-here and dismisses back to the list.
    /// `CancelledWrite` is the internal "already surfaced an error, stop" signal;
    /// any other thrown error becomes a generic alert.
    ///
    /// **It re-asks the posture before writing** (P3c plan 2, Task 6): the
    /// verb was drawn under the answer this view had, and the Mac may have
    /// changed her permit since. A settled answer, fresh from the door
    /// (`PhonePosture.perform`); a refusal is said, and nothing is written.
    private func runWrite(
        _ verb: PhonePosture.Verb,
        _ body: (AnnotationWriter) async throws -> Void
    ) async {
        guard !resolving else { return }
        resolving = true
        defer { resolving = false }
        do {
            // The fresh answer is drawn before the write runs, so a write
            // that throws still leaves the verbs it refuses undrawn (P3 plan
            // 3 Task 7).
            let outcome = try await postures.perform(
                verb, forDocId: docId, in: projectURL,
                onAnswer: { posture = $0 }
            ) {
                try await body(makeWriter())
            }
            if let refusal = outcome.refusal {
                errorMessage = refusal
                return
            }
            didResolveHere = true
            onResolved()   // tell the list to reload so this item leaves the open set
            dismiss()
        } catch is CancelledWrite {
            // errorMessage already set by the caller.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Sentinel so `performAccept`'s malformed-branch can stop `runWrite` without
    /// double-reporting (the alert is already set).
    private struct CancelledWrite: Error {}

    // MARK: - Re-derive (race collapse)

    /// Reload the doc's ops and re-derive this annotation's current status. If it
    /// is no longer open, flag `resolvedElsewhere`; otherwise refresh `current`
    /// (and the paragraph map for context). Best-effort: a failed reload leaves
    /// the loaded values in place and the actions available.
    private func rederive() async {
        guard let judged = try? await AnnotationLoading.loadJudged(
            docId: docId, from: await postures.judgingStore(for: projectURL)) else {
            return
        }
        loaded = judged
        let state = Deriver.derive(ops: judged.ops)
        paragraphs = state.paragraphs
        let derived = AnnotationLoading.allAnnotations(judged, paragraphs: paragraphs, aliases: state.aliases)
        let fresh = derived.first(where: { $0.id == current.id })
        if let fresh { current = fresh }   // refresh context/status when still present
        if figureTitle != nil, current.kind == .suggestedChange,
           let table = AnnotationLoading.figureTable(judged) {
            let reading = await figureReading()
            figureCells = SuggestionDisplay.figureCells(
                for: current, table: table, names: reading?.names ?? .empty,
                locale: reading?.locale ?? TableLocale(languageTag: nil))
        }
        let decision = ResolvedEntryDecision.afterRederive(
            openedResolved: openedResolved, freshStatus: fresh?.status)
        if decision.raceCollapse { resolvedElsewhere = true }
        if decision.notifyList { onResolved() }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
}
