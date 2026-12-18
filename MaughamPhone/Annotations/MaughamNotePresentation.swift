import Foundation
import MaughamCore

/// **What the phone draws for one of Maugham's notes** — a plain value built by
/// a pure function, so every decision (which texts, whether Keep This is drawn,
/// whether the Mac sentence is) is pinned without a window (tripwire 33).
///
/// The copy is Denver's, verbatim from the plan's Global Constraints. The
/// phone has no *Use The Other*: that writes manuscript text, so an open note
/// says so under the button and points at the Mac.
struct MaughamNotePresentation: Equatable {
    static let groupHeading = "From Maugham"
    static let rowTitleText = "Changed on two devices"
    static let standingLabelText = "On the page"
    static let otherLabelText = "The other version"
    static let keepThisTitle = "Keep This"
    static let reopenTitle = "Reopen"
    static let macOnlyText = "To use the other version, open this on a Mac."
    static let duplicateRowTitleText = "May appear twice"
    static let keepBothTitle = "Keep Both"
    static let removeMacOnlyText = "To remove this one, open this on a Mac."

    let rowTitle: String
    /// The "On the page" section: nil when the paragraph has changed since
    /// (`canUseTheOther` false), because then the standing version is no
    /// longer what the page shows.
    let standingLabel: String?
    let standingText: String?
    /// The list row's second line: the standing text, or the other version
    /// when the paragraph has changed since.
    let rowSubtitle: String
    let otherLabel: String
    let otherText: String
    /// Drawn only for an OPEN note whose piece offers the dispose verb. Hidden
    /// when refused, never disabled.
    let showsKeepThis: Bool
    /// Drawn only for a SETTLED note whose piece offers the reopen verb.
    let showsReopen: Bool
    /// Drawn only for an OPEN possible duplicate whose piece offers the dispose
    /// verb. The same press as Keep This (`.keepNote`), the other sentence.
    let showsKeepBoth: Bool
    /// Core's sentence for a possible duplicate (the Mac's row says the same),
    /// above the paragraph's words; nil for a replaced version.
    let bodySentence: String?
    /// How the note was answered, for a settled note: Core's kept sentence.
    let answeredSentence: String?
    /// The pointer to the Mac, present only while the note is open and the
    /// Mac would offer Use The Other.
    let macOnlySentence: String?
    /// Core's `MaughamNotes.changedSinceLine`, in the pointer's place, for an
    /// open note whose paragraph has changed since (the Mac says the same).
    let changedSinceSentence: String?
    /// What VoiceOver reads for the list row: the title, then `rowSubtitle`.
    let rowAccessibilityLabel: String

    /// **Is the verb THIS note would be answered with offered?** Keep This for
    /// an open note, Reopen for a settled one, asked of `PhonePosture`. The
    /// detail view feeds this into `make(_:disposeOffered:)`, so the value
    /// comes from the `.keepNote` / `.reopenNote` offers and nothing else.
    nonisolated static func answerOffered(
        for loaded: LoadedMaughamNote, under posture: Posture
    ) -> Bool {
        PhonePosture.offers(loaded.note.status == .open ? .keepNote : .reopenNote, under: posture)
    }

    /// **Is the answer section drawn?** When it has a button or the Mac
    /// sentence to show, or a refusal to say: a refused Reopen takes its own
    /// button away (the re-ask turns `disposeOffered` off), and the sentence
    /// that says why must outlive it.
    nonisolated static func showsAnswerSection(
        _ p: MaughamNotePresentation, message: String?
    ) -> Bool {
        p.showsKeepThis || p.showsKeepBoth || p.showsReopen || p.macOnlySentence != nil || p.changedSinceSentence != nil
            || message != nil
    }

    /// `disposeOffered`: `answerOffered(for:under:)` for the note's document.
    static func make(_ loaded: LoadedMaughamNote, disposeOffered: Bool) -> MaughamNotePresentation {
        let note = loaded.note
        let open = note.status == .open
        switch note.kind {
        case .replacedVersion(let facts):
            return replaced(facts, open: open, disposeOffered: disposeOffered)
        case .possibleDuplicate(let facts):
            return MaughamNotePresentation(
                rowTitle: duplicateRowTitleText, standingLabel: nil, standingText: nil,
                rowSubtitle: facts.text, otherLabel: "", otherText: facts.text,
                showsKeepThis: false, showsReopen: !open && disposeOffered,
                showsKeepBoth: open && disposeOffered,
                bodySentence: MaughamNotes.mayAppearTwiceLine,
                answeredSentence: open ? nil : MaughamNotes.keptBothResponse,
                macOnlySentence: open ? removeMacOnlyText : nil, changedSinceSentence: nil,
                rowAccessibilityLabel: "\(duplicateRowTitleText). \(facts.text)")
        }
    }

    private static func replaced(
        _ note: MaughamNote.Replaced, open: Bool, disposeOffered: Bool
    ) -> MaughamNotePresentation {
        let onThePage = note.canUseTheOther
        let subtitle = onThePage ? note.standingText : note.replacedText
        return MaughamNotePresentation(
            rowTitle: rowTitleText,
            standingLabel: onThePage ? standingLabelText : nil,
            standingText: onThePage ? note.standingText : nil,
            rowSubtitle: subtitle,
            otherLabel: otherLabelText,
            otherText: note.replacedText,
            showsKeepThis: open && disposeOffered,
            showsReopen: !open && disposeOffered,
            showsKeepBoth: false, bodySentence: nil,
            answeredSentence: open ? nil : MaughamNotes.keptResponse,
            macOnlySentence: open && onThePage ? macOnlyText : nil,
            changedSinceSentence: open && !onThePage
                ? (note.paragraphDeleted ? MaughamNotes.deletedSinceLine : MaughamNotes.changedSinceLine) : nil,
            rowAccessibilityLabel: "\(rowTitleText). \(subtitle)")
    }
}
