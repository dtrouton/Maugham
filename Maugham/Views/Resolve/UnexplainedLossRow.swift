import SwiftUI
import MaughamCore

/// **What a recorded loss offers on this Mac** (told-not-silent plan 5,
/// Task 8; RULING-69) — a plain value, decided once per row.
///
/// - **Show** goes to where the words stood (`UnexplainedLoss.showParagraph`):
///   always offered; it moves nothing.
/// - **Restore** puts the words back as a new paragraph
///   (`Document.restoreLostWords`): a text write, so only on the piece open
///   in the centre (`ResolveVerbGate`), where its posture allows `.writeText`
///   (asked of `DocumentStore.posture(forDocId:)`, the one door — tripwire
///   51), the piece is not in read-through, and the words are not on the
///   page again.
/// - **Dismiss** forgets the entry: this Mac's own record, never the page,
///   so always offered.
///
/// Hidden, never disabled.
struct UnexplainedLossRowVerbs: Equatable {
    let show: Bool
    let restore: Bool
    let dismiss: Bool

    /// `wordsStand`: the words are on the open page again
    /// (`UnexplainedLoss.wordsStand`), so Restore would set them down twice.
    static func decide(posture: Posture, mayAct: Bool, readThrough: Bool,
                       wordsStand: Bool) -> UnexplainedLossRowVerbs {
        UnexplainedLossRowVerbs(
            show: true,
            restore: mayAct && !readThrough && !wordsStand && posture.allows(.writeText),
            dismiss: true)
    }
}

/// **One loss the safety net recorded** (plan 5 Task 8): "This paragraph left
/// the page and Maugham can't say why." with its words, in From Maugham above
/// the notes. This Mac's only (`UnexplainedLossStore`): not on the phone, not
/// over MCP. A row press reports a refusal in red under the answers.
struct UnexplainedLossRow: View {
    let lost: UnexplainedLoss.Lost
    let verbs: UnexplainedLossRowVerbs
    let onShow: () -> Void
    /// Nil when the words went back; else the sentence its refusal says.
    let onRestore: () async -> String?
    let onDismiss: () -> Void

    @State private var refusal: String?
    @State private var pressing = false
    @State private var showsAll = false

    static let bodyLine = "This paragraph left the page and Maugham can't say why."
    static let showTitle = "Show"
    static let restoreTitle = "Restore"
    static let dismissTitle = "Dismiss"
    /// A Restore pressed after the words came back on their own.
    static let wordsStandLine = "These words are on the page again."

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onShow) {
                rowText
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("resolve.unexplainedLoss.row")
            Text(lost.text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(showsAll ? nil : MaughamNoteRow.shownLines)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .accessibilityIdentifier("resolve.unexplainedLoss.text")
            if MaughamNoteRow.needsShowAll(lost.text) {
                Button {
                    showsAll.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showsAll ? "chevron.down" : "chevron.right")
                            .font(.caption2)
                        Text(showsAll ? MaughamNoteRow.showLessTitle : MaughamNoteRow.showAllTitle)
                            .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 8) {
                if verbs.show {
                    Button(Self.showTitle, action: onShow)
                        .buttonStyle(.bordered).controlSize(.small)
                }
                if verbs.restore {
                    Button(Self.restoreTitle) {
                        refusal = nil
                        pressing = true
                        Task {
                            refusal = await onRestore()
                            pressing = false
                        }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(pressing)
                }
                if verbs.dismiss {
                    Button(Self.dismissTitle, action: onDismiss)
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(pressing)
                }
            }
            if let refusal {
                Text(refusal)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private var rowText: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(ResolveGrouping.fromMaughamTitle, systemImage: "exclamationmark.triangle")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(lost.at, format: .relative(presentation: .named))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(Self.bodyLine)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
