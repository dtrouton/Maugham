import SwiftUI
import MaughamCore

/// One of Maugham's notes: the version on the page and the other version, both
/// selectable, then (open note, dispose offered) Keep This and the sentence
/// pointing at the Mac for the other version. Reads only a
/// `MaughamNotePresentation`; the write is the caller's `onKeepThis`.
@MainActor
struct MaughamNoteDetailView: View {
    let note: LoadedMaughamNote
    let projectURL: URL
    let postures: PhonePosture
    /// Runs when the writer presses Keep This. Required, so no production
    /// caller can ship a button wired to nothing by omission.
    let onKeepThis: () async -> Void

    @State private var disposeOffered = false

    private var presentation: MaughamNotePresentation {
        .make(note, disposeOffered: disposeOffered)
    }

    var body: some View {
        let p = presentation
        List {
            Section(header: Text(p.standingLabel)) {
                Text(p.standingText).textSelection(.enabled)
            }
            Section(header: Text(p.otherLabel)) {
                Text(p.otherText).textSelection(.enabled)
            }
            if p.showsKeepThis || p.macOnlySentence != nil {
                Section {
                    if p.showsKeepThis {
                        Button(MaughamNotePresentation.keepThisTitle) {
                            Task { await onKeepThis() }
                        }
                    }
                    if let sentence = p.macOnlySentence {
                        Text(sentence).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(p.rowTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let posture = await postures.posture(forDocId: note.docId, in: projectURL)
            disposeOffered = PhonePosture.offers(.archive, under: posture)
        }
    }
}
