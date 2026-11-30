import Foundation
import MaughamCore

/// **The words and the cadence both Research doors share** (#156 N5): the
/// note door (`ResearchNoteDoor`) and the table host (`ResearchTableHost`)
/// say whose change a refused or unversioned save was in one spelling, and
/// debounce the editor's edit by one default.
enum ResearchSaveWords {

    /// How long after the last edit the editor's change is saved. Each door
    /// keeps its own `saveDelay` var, because tests set it.
    static let defaultSaveDelay: Duration = .milliseconds(750)

    /// The words for whose change a refused save did not write.
    static func whose(_ writer: ResearchWriter, restoring: Bool) -> String {
        if restoring { return "the restored version wasn’t" }
        switch writer {
        case .writer: return "your edits weren’t"
        case .assistant: return "the assistant’s change wasn’t"
        }
    }

    /// The words for whose change was saved without its version kept.
    static func saved(_ writer: ResearchWriter, restoring: Bool) -> String {
        if restoring { return "the restored version was saved" }
        switch writer {
        case .writer: return "your edits were saved"
        case .assistant: return "the assistant’s change was saved"
        }
    }
}
