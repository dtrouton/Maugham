import SwiftUI
import MaughamCore

/// **What one of Maugham's notes offers on this Mac** (told-not-silent plan
/// 2, Task 7; plan 5, Task 4) — a plain value, pinned in
/// `ResolveMaughamNotesTests`, decided once per row from the posture of the
/// note's own piece (asked of `DocumentStore.posture(forDocId:)`, the one
/// door — tripwire 51) and the verb gate (`ResolveVerbGate`: only the piece
/// open in the centre acts).
///
/// A replaced version:
/// - **Keep This** settles the note — a disposition (`.dispose`).
/// - **Use The Other** puts the replaced version back on the page — a
///   disposition AND a text write (`.writeText`), the two doors
///   `Document.useTheOther` asks.
///
/// A possible duplicate:
/// - **Keep Both** settles the note — a disposition (`.dispose`).
/// - **Remove This One** deletes the copy paragraph — a text write
///   (`.writeText`), the doors `Document.removeThisOne` asks.
///
/// Either kind: **Reopen** opens a kept note again — a disposition.
///
/// Hidden, never disabled.
struct MaughamNoteRowVerbs: Equatable {
    let keepThis: Bool
    let useTheOther: Bool
    let keepBoth: Bool
    let removeThisOne: Bool
    let reopen: Bool

    static let none = MaughamNoteRowVerbs(
        keepThis: false, useTheOther: false, keepBoth: false, removeThisOne: false, reopen: false)

    static func decide(posture: Posture, mayAct: Bool) -> MaughamNoteRowVerbs {
        guard mayAct else { return .none }
        let dispose = posture.allows(.dispose)
        let writeText = posture.allows(.writeText)
        return MaughamNoteRowVerbs(
            keepThis: dispose,
            useTheOther: dispose && writeText,
            keepBoth: dispose,
            removeThisOne: writeText,
            reopen: dispose)
    }

    /// Whether **Remove This One** is drawn for `note`: an open possible
    /// duplicate, on a piece that may write its text. Never on a settled note.
    func offersRemoval(for note: MaughamNote) -> Bool {
        switch note.kind {
        case .possibleDuplicate: return note.status == .open && removeThisOne
        case .replacedVersion: return false
        }
    }

    /// What the row says about the other version.
    enum OtherVersion: Equatable {
        /// **Use The Other** is offered.
        case offered
        /// The page no longer shows the version that replaced it
        /// (`MaughamNote.canUseTheOther` false): the row says so, in place
        /// of the button, beside Keep This (ruling R4).
        case changedSince
        /// Nothing: a settled note, or a posture that may not write it.
        case hidden
    }

    func otherVersion(for note: MaughamNote) -> OtherVersion {
        switch note.kind {
        case .possibleDuplicate:
            return .hidden
        case .replacedVersion(let facts):
            guard note.status == .open else { return .hidden }
            // Ruling R4: the line stands beside Keep This, so only where it does.
            guard facts.canUseTheOther else { return keepThis ? .changedSince : .hidden }
            return useTheOther ? .offered : .hidden
        }
    }

    /// **A refusal said under the answers, kept or cleared** when the other
    /// version's offer changes outside a press (Task A fix round 1, M1): once
    /// Use The Other is offered again, "This paragraph has changed since." is
    /// no longer true, so it goes. Any other refusal stays until the next press.
    static func refusal(_ refusal: String?, whenOtherVersionBecomes now: OtherVersion,
                        pressing: Bool) -> String? {
        guard !pressing, now == .offered, refusal == MaughamNoteRow.changedSinceLine else { return refusal }
        return nil
    }
}

/// **One of Maugham's notes, as To resolve draws it** (told-not-silent plan
/// 2, Task 7; plan 5, Task 4): the body line, the words it is about (four
/// lines, the rest behind Show all) — a replaced version's replaced words, a
/// possible duplicate's own — and its two answers, or, settled, what was
/// chosen and Reopen. The heading and body line are the row's one click
/// (tripwire 9: `Button(.plain)`), going to the paragraph as a note row's
/// does. The words sit outside it, selectable, so they can be copied (Denver,
/// 2026-12-06); the answers sit outside it too.
///
/// Everything it draws is read off the note the walk already carries; it
/// computes nothing per row but the disclosure's length test (tripwire 4).
/// A refused answer is said here, in red, under the answers.
@MainActor
struct MaughamNoteRow: View {
    let note: MaughamNote
    let verbs: MaughamNoteRowVerbs
    let onJump: () -> Void
    /// Each answer's press; a sentence back when it was refused.
    let onKeepThis: () async -> String?
    let onUseTheOther: () async -> String?
    let onKeepBoth: () async -> String?
    let onRemoveThisOne: () async -> String?
    let onReopen: () async -> String?

    @State private var showsAll = false
    @State private var refusal: String?
    @State private var pressing = false

    // MARK: Copy (exact, told-not-silent plan 2; plan 5)

    static let bodyLine = "A later edit replaced this version."
    static let keepThisTitle = "Keep This"
    static let useTheOtherTitle = "Use The Other"
    static let changedSinceLine = MaughamNotes.changedSinceLine   // one spelling, both apps
    static let deletedSinceLine = MaughamNotes.deletedSinceLine   // one spelling, both apps

    /// What stands in place of Use The Other (`OtherVersion.changedSince`):
    /// "…was deleted since." for a note whose paragraph the writer deleted
    /// (close-out piece B), else "…has changed since.".
    static func sinceLine(for note: MaughamNote) -> String {
        if case .replacedVersion(let facts) = note.kind, facts.paragraphDeleted { return deletedSinceLine }
        return changedSinceLine
    }
    /// What Keep This answers, as its stet line carries it.
    static let keptLine = MaughamNotes.keptResponse
    /// A possible duplicate's body line (one spelling, both apps).
    static let duplicateBodyLine = MaughamNotes.mayAppearTwiceLine
    static let keepBothTitle = "Keep Both"
    static let removeThisOneTitle = "Remove This One"
    /// What Keep Both answers, as its stet line carries it.
    static let keptBothLine = MaughamNotes.keptBothResponse
    static let reopenTitle = "Reopen"
    static let showAllTitle = "Show all"
    static let showLessTitle = "Show less"

    /// What the row draws for its kind: the body line, the words, their
    /// accessibility id, and what a settled note says was chosen.
    struct Copy: Equatable {
        let body: String
        let words: String
        let wordsIdentifier: String
        let kept: String
        let symbol: String
    }

    static func copy(for note: MaughamNote) -> Copy {
        switch note.kind {
        case .replacedVersion(let facts):
            return Copy(body: bodyLine, words: facts.replacedText,
                        wordsIdentifier: "resolve.maughamNote.replacedText", kept: keptLine,
                        symbol: "arrow.triangle.branch")
        case .possibleDuplicate(let facts):
            return Copy(body: duplicateBodyLine, words: facts.text,
                        wordsIdentifier: "resolve.maughamNote.duplicateText", kept: keptBothLine,
                        symbol: "square.on.square")
        }
    }

    /// Lines of the replaced version shown before Show all.
    static let shownLines = 4

    /// Whether the replaced version wants Show all: more lines than shown,
    /// or long enough to wrap past them in the column (an estimate; the
    /// column is narrow, so a long one-line paragraph does).
    static func needsShowAll(_ text: String) -> Bool {
        text.split(separator: "\n", omittingEmptySubsequences: false).count > shownLines
            || text.count > 240
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onJump) {
                rowText
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("resolve.maughamNote.row")
            words
            if Self.needsShowAll(copy.words) {
                Button {
                    showsAll.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showsAll ? "chevron.down" : "chevron.right")
                            .font(.caption2)
                        Text(showsAll ? Self.showLessTitle : Self.showAllTitle)
                            .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            answers
            if let refusal {
                Text(refusal)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .onChange(of: verbs.otherVersion(for: note)) { _, now in
            refusal = MaughamNoteRowVerbs.refusal(refusal, whenOtherVersionBecomes: now, pressing: pressing)
        }
    }

    private var copy: Copy { Self.copy(for: note) }

    @ViewBuilder
    private var rowText: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(ResolveGrouping.fromMaughamTitle, systemImage: copy.symbol)
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(note.createdAt, format: .relative(presentation: .named))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(copy.body)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The words the note is about: selectable and copyable (a `Button`
    /// label is neither), so they sit beside the row's click, not inside it.
    private var words: some View {
        Text(copy.words)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(showsAll ? nil : Self.shownLines)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityIdentifier(copy.wordsIdentifier)
    }

    @ViewBuilder
    private var answers: some View {
        switch note.status {
        case .open:
            HStack(spacing: 8) {
                switch note.kind {
                case .replacedVersion:
                    if verbs.keepThis {
                        Button(Self.keepThisTitle) { press(onKeepThis) }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(pressing)
                    }
                    switch verbs.otherVersion(for: note) {
                    case .offered:
                        Button(Self.useTheOtherTitle) { press(onUseTheOther) }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(pressing)
                    case .changedSince:
                        Text(Self.sinceLine(for: note))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    case .hidden:
                        EmptyView()
                    }
                case .possibleDuplicate:
                    if verbs.keepBoth {
                        Button(Self.keepBothTitle) { press(onKeepBoth) }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(pressing)
                    }
                    if verbs.offersRemoval(for: note) {
                        Button(Self.removeThisOneTitle) { press(onRemoveThisOne) }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(pressing)
                    }
                }
            }
        case .settled:
            HStack(spacing: 8) {
                Text(copy.kept)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if verbs.reopen {
                    Button(Self.reopenTitle) { press(onReopen) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(pressing)
                }
            }
        }
    }

    /// One answer: the previous refusal cleared, the buttons held while it
    /// runs, its refusal (if any) said under them.
    private func press(_ answer: @escaping () async -> String?) {
        refusal = nil
        pressing = true
        Task {
            refusal = await answer()
            pressing = false
        }
    }
}
