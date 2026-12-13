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
    @discardableResult
    static func append(_ orphan: RecoveredHistoryReport.Orphan, to document: Document,
                       postureNow: @escaping @MainActor () -> Posture?,
                       undoManager: UndoManager? = nil, keepingTheStack: Bool = false) async throws -> String? {
        guard mayAppend(to: document, posture: postureNow()) else { return nil }
        return try await document.restoreLostWords(
            orphan.text, at: document.restorePlace(for: orphan), asParagraph: orphan.paragraphId,
            undoManager: undoManager, mayWrite: { postureNow()?.allows(.writeText) ?? true },
            keepingTheStack: keepingTheStack)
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
                    .disabled(document == nil || allAppended)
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
                Button("Restore") {
                    Task { await restore([orphan], to: document) }
                }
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
        Task { await restore(report.orphans.filter { !appendedIds.contains($0.id) }, to: document) }
    }

    /// Restores each of `orphans` in the report's order, each its own ⌘Z;
    /// stops, and says why, at the first one that does not land.
    private func restore(_ orphans: [RecoveredHistoryReport.Orphan], to document: Document) async {
        for orphan in orphans {
            do {
                guard try await Self.append(orphan, to: document, postureNow: postureNow, undoManager: undoManager,
                                            keepingTheStack: !appendedIds.isEmpty) != nil else {
                    refusal = Self.refusedSentence
                    return
                }
            } catch {
                refusal = (error as? LocalizedError)?.errorDescription ?? Self.refusedSentence
                return
            }
            appendedIds.insert(orphan.id)
        }
    }
}
