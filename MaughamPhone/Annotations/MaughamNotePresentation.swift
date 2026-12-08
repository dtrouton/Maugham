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
    static let macOnlyText = "To use the other version, open this on a Mac."

    let rowTitle: String
    let standingLabel: String
    let standingText: String
    let otherLabel: String
    let otherText: String
    /// Drawn only for an OPEN note whose piece offers the dispose verb. Hidden
    /// when refused, never disabled.
    let showsKeepThis: Bool
    /// The pointer to the Mac, present only while the note is open.
    let macOnlySentence: String?
    /// What VoiceOver reads for the list row: the title, then the standing text.
    let rowAccessibilityLabel: String

    /// `disposeOffered`: the posture answer for the note's document, through
    /// `PhonePosture` (the archive verb stands in until the keep verb exists).
    static func make(_ loaded: LoadedMaughamNote, disposeOffered: Bool) -> MaughamNotePresentation {
        let note = loaded.note
        let open = note.status == .open
        return MaughamNotePresentation(
            rowTitle: rowTitleText,
            standingLabel: standingLabelText,
            standingText: note.standingText,
            otherLabel: otherLabelText,
            otherText: note.replacedText,
            showsKeepThis: open && disposeOffered,
            macOnlySentence: open ? macOnlyText : nil,
            rowAccessibilityLabel: "\(rowTitleText). \(note.standingText)")
    }
}
