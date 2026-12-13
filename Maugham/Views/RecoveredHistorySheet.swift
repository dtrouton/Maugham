// Maugham/Views/RecoveredHistorySheet.swift
import SwiftUI
import MaughamCore

/// The read-only report `HistoryPane`'s Retry surfaces when a returned
/// set-aside op-log file carries paragraphs the merged draft doesn't have
/// (Plan B, spec §5's writer-facing half). Each orphan's text is copyable;
/// "Restore" puts it back through `Document.restoreLostWords` (recorded, not
/// guessed, plan 1 Task 8): as itself, under its own id, after the paragraph
/// that stood before it, where it was this document's and is not standing,
/// so its notes and translation are attached again; otherwise as a new
/// paragraph there. Either way it is the writer's press, never the history
/// silently rejoining the draft, and ⌘Z takes it out.
struct RecoveredHistorySheet: View {
    let report: RecoveredHistoryReport
    /// The OPEN document only — the register's Append constraint. `nil` when
    /// the writer hasn't opened this document this session; Append is then
    /// disabled with `documentClosedReason` rather than silently reaching
    /// for a closed doc through some other path.
    let document: Document?
    /// **Whether this Mac may write the document's text** — the drawing
    /// posture's `.writeText`, asked by the host (P3c whole-branch fix wave,
    /// re-review item 1). Append is a typing burst; where it would be set
    /// aside, it is not drawn. The door behind it is `append`'s own.
    let mayAppend: Bool
    /// **The posture the door asks at the press** (#74) — the host's
    /// yield-aware `DocumentStore.posture(forDocId:)`, read fresh on every
    /// press so a yield (or Edit Anyway lifting it) since the sheet opened is
    /// honoured. `nil` where no store stands behind the sheet: the stamp alone.
    let postureNow: @MainActor () -> Posture?
    /// The window's undo manager (the editor's), so ⌘Z takes a Restore out:
    /// the sheet's own environment is the sheet's window.
    let undoManager: UndoManager?
    let onDismiss: () -> Void

    @State private var appendedIds: Set<String> = []
    /// What the door said, when a press reached it after a demotion.
    @State private var refusal: String?
    /// **A press is running** (fix round 1, I1). Lifecycle: set in the
    /// button's own action, before its `Task` is spawned, so a second click
    /// in the same frame finds it; cleared when that `Task`'s run returns,
    /// whether it landed, was refused or threw. While set, Restore and
    /// Restore All are disabled.
    @State private var pressing = false
    /// How many paragraphs showed each orphan's words before this sheet's
    /// first Restore (`wordsShowing`). Lifecycle: taken at the first press,
    /// kept for the sheet's life, gone with it.
    @State private var showingBefore: [String: Int]?

    /// The sentence a refused Restore says.
    static let refusedSentence =
        "This Mac may not change this text, so nothing was restored."

    /// **The door** (re-review item 1, #74): may this press write? The
    /// Document's own stamp, re-stamped on every trust change, AND the
    /// window's posture — the stamp does not know a book author's Mac is
    /// yielding to a piece's starter (Ruling U), nor that Edit Anyway lifted
    /// it; only the posture does. A `nil` posture (no window) is the stamp.
    static func mayAppend(to document: Document, posture: Posture?) -> Bool {
        guard document.mayWriteItsText else { return false }
        return posture?.allows(.writeText) ?? true
    }

    /// Shown in place of the per-orphan Append control when `document` is
    /// nil. Pinned as a `static let` (not inlined) so the copy is testable
    /// without mounting the sheet — same discipline as `HistoryPane`'s
    /// notice statics.
    static let documentClosedReason = "Open the document to restore"

    /// **Restores `orphan`** (recorded, not guessed, plan 1 Task 8): through
    /// `Document.restoreLostWords`, the safety net's own Restore, as itself
    /// where it may be (`Document.mayReturnAsItself`), at
    /// `Document.restorePlace(for:)`: after the nearest paragraph before it in
    /// the order that last held it that stands now, the chapter's end when
    /// none does. Read fresh on every press, so orphans restored one after
    /// another rebuild their own order. Saved at once; ⌘Z takes it out.
    ///
    /// A `static` function over an explicit `Document` argument rather than
    /// a private method on the view — testable directly without mounting.
    ///
    /// The door is asked at the press (`mayAppend(to:posture:)`, with
    /// `postureNow()`), and again by `restoreLostWords` and its ⌘Z, each
    /// reading `postureNow()` then. Returns the id that stands; nil when
    /// the press's door refuses and nothing was written. A refusal further
    /// in (a closed piece, a failed save) throws, for the sheet to say.
    /// `keepingTheStack`: an earlier Restore in this sheet registered its ⌘Z.
    ///
    /// **Never set down twice** (fix round 1, I1): once the save has drained,
    /// in the same turn as the write, it asks `standing(of:in:showingBefore:)`;
    /// where the orphan's words already stand it writes nothing, clears no
    /// stack, and answers that id. So a press after a failed save, or a second
    /// press overlapping the first, finds the first one's paragraph.
    /// `showingBefore`: how many paragraphs showed its words before any
    /// Restore of this sheet (`wordsShowing`), the count the instance rule
    /// starts from. `trustedCreations`: asked once for a batch (M1).
    @discardableResult
    static func append(_ orphan: RecoveredHistoryReport.Orphan, to document: Document,
                       postureNow: @escaping @MainActor () -> Posture?,
                       undoManager: UndoManager? = nil, keepingTheStack: Bool = false,
                       showingBefore: Int = 0, trustedCreations: Set<String>? = nil) async throws -> String? {
        guard mayAppend(to: document, posture: postureNow()) else { return nil }
        return try await document.restoreLostWords(
            orphan.text, at: document.restorePlace(for: orphan), asParagraph: orphan.paragraphId,
            undoManager: undoManager, mayWrite: { postureNow()?.allows(.writeText) ?? true },
            keepingTheStack: keepingTheStack, trustedCreations: trustedCreations,
            unlessStanding: { standing(of: orphan, in: document, showingBefore: showingBefore) })
    }

    /// **Where `orphan` already stands**, or nil: more paragraphs show its
    /// words than did before any Restore of this sheet (`showingBefore`),
    /// counted by instance as the safety net's `UnexplainedLoss.wordsStand`
    /// counts them; its own id (or a paragraph sharing its root) when that
    /// is one of them. Its id standing with other words is not it: those
    /// are set down as a new paragraph, as before.
    static func standing(of orphan: RecoveredHistoryReport.Orphan, in document: Document,
                         showingBefore: Int) -> String? {
        let root = document.aliases[orphan.paragraphId] ?? orphan.paragraphId
        let words = Deriver.visibleText(orphan.text)
        let showing = document.sequence.filter { document.paragraphs[$0].map(Deriver.visibleText) == words }
        guard showing.count > showingBefore else { return nil }
        return showing.first { (document.aliases[$0] ?? $0) == root } ?? showing.last
    }

    /// How many paragraphs show each orphan's words now: taken before the
    /// sheet's first Restore, the count `standing` starts from.
    static func wordsShowing(_ orphans: [RecoveredHistoryReport.Orphan], in document: Document) -> [String: Int] {
        var out: [String: Int] = [:]
        for orphan in orphans {
            let words = Deriver.visibleText(orphan.text)
            out[orphan.id] = document.sequence.filter { document.paragraphs[$0].map(Deriver.visibleText) == words }.count
        }
        return out
    }

    /// What a run of Restores did: each orphan set down (its id → the id
    /// that stands), and why the run stopped, if it did.
    struct RestoreRun: Equatable {
        var restored: [String: String] = [:]
        var refusal: String?
    }

    /// **Restore and Restore All** (fix round 1, M4/M5): each of `orphans` in
    /// the report's order, each its own ⌘Z (the first press of the sheet
    /// clears the stack, every later one keeps it); stops, and says why, at
    /// the first one that does not land. One that came back as a new
    /// paragraph stands in for its own id in the places of those after it,
    /// so a successor still lands after it. `trustedCreations` is asked once
    /// for the run. `onSetDown` hears each as it is written, before its save
    /// is awaited further, so the sheet never offers it again.
    static func restore(_ orphans: [RecoveredHistoryReport.Orphan], to document: Document,
                        postureNow: @escaping @MainActor () -> Posture?, undoManager: UndoManager?,
                        afterEarlierRestores: Bool, showingBefore: [String: Int],
                        onSetDown: @MainActor (String, String) -> Void = { _, _ in }) async -> RestoreRun {
        var run = RestoreRun()
        var newIds: [String: String] = [:]
        let trusted = Deriver.trustedCreations(ops: document._opLogMirror)
        for orphan in orphans {
            let placed = RecoveredHistoryReport.Orphan(
                paragraphId: orphan.paragraphId, text: orphan.text,
                recordedPredecessors: orphan.recordedPredecessors.map { $0.map { newIds[$0] ?? $0 } })
            do {
                guard let id = try await append(
                    placed, to: document, postureNow: postureNow, undoManager: undoManager,
                    keepingTheStack: afterEarlierRestores || !run.restored.isEmpty,
                    showingBefore: showingBefore[orphan.id] ?? 0, trustedCreations: trusted) else {
                    run.refusal = refusedSentence
                    return run
                }
                run.restored[orphan.id] = id
                if id != (document.aliases[orphan.paragraphId] ?? orphan.paragraphId) { newIds[orphan.paragraphId] = id }
                onSetDown(orphan.id, id)
            } catch {
                // The paragraph may be on the page with its save refused: the
                // next press finds it (`standing`), and the sheet says why.
                if let id = standing(of: orphan, in: document, showingBefore: showingBefore[orphan.id] ?? 0) {
                    run.restored[orphan.id] = id
                    onSetDown(orphan.id, id)
                }
                run.refusal = (error as? LocalizedError)?.errorDescription ?? refusedSentence
                return run
            }
        }
        return run
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if report.orphans.isEmpty {
                ContentUnavailableView(
                    "Nothing recovered",
                    systemImage: "checkmark.circle",
                    description: Text("Recovered history merged — nothing was missing"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(report.orphans) { orphan in
                            orphanRow(orphan)
                            Divider()
                        }
                    }
                }
            }
        }
        .frame(minWidth: 480, minHeight: 360)
    }

    @ViewBuilder
    private var header: some View {
        HStack {
            Text("Recovered history").font(.headline)
            Spacer()
            if let refusal {
                Text(refusal).font(.caption).foregroundStyle(.secondary)
            }
            if !report.orphans.isEmpty, mayAppend {
                Button("Restore All", action: appendAll)
                    .disabled(document == nil || allAppended || pressing)
            }
            Button("Done", action: onDismiss)
        }
        .padding(12)
    }

    private var allAppended: Bool {
        Set(report.orphans.map(\.id)).isSubset(of: appendedIds)
    }

    @ViewBuilder
    private func orphanRow(_ orphan: RecoveredHistoryReport.Orphan) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(orphan.text)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            appendControl(orphan)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder
    private func appendControl(_ orphan: RecoveredHistoryReport.Orphan) -> some View {
        if !mayAppend {
            EmptyView()
        } else if let document {
            if appendedIds.contains(orphan.id) {
                Label("Restored", systemImage: "checkmark")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Restore") { press([orphan], on: document) }
                .disabled(pressing)
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        } else {
            Text(Self.documentClosedReason)
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func appendAll() {
        guard let document else { return }
        press(report.orphans.filter { !appendedIds.contains($0.id) }, on: document)
    }

    /// One press: marked running before its `Task` exists (`pressing`).
    private func press(_ orphans: [RecoveredHistoryReport.Orphan], on document: Document) {
        guard !pressing else { return }
        pressing = true
        let before = showingBefore ?? Self.wordsShowing(report.orphans, in: document)
        showingBefore = before
        let earlier = !appendedIds.isEmpty
        Task {
            let run = await Self.restore(
                orphans, to: document, postureNow: postureNow, undoManager: undoManager,
                afterEarlierRestores: earlier, showingBefore: before,
                onSetDown: { id, _ in appendedIds.insert(id) })
            refusal = run.refusal
            pressing = false
        }
    }
}
