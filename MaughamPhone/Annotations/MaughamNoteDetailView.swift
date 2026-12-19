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
    /// Tells the list to reload once an answer is written.
    let onResolved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var disposeOffered = false
    @State private var message: String?
    @State private var working = false

    private var presentation: MaughamNotePresentation {
        .make(note, disposeOffered: disposeOffered)
    }

    var body: some View {
        let p = presentation
        List {
            if let label = p.standingLabel, let standing = p.standingText {
                Section(header: Text(label)) {
                    Text(standing).textSelection(.enabled)
                }
            }
            if let sentence = p.bodySentence {
                Section {
                    Text(sentence)
                    Text(p.otherText).textSelection(.enabled)
                }
            } else {
                Section(header: Text(p.otherLabel)) {
                    Text(p.otherText).textSelection(.enabled)
                }
            }
            if let answered = p.answeredSentence {
                Section { Text(answered).foregroundStyle(.secondary) }
            }
            if MaughamNotePresentation.showsAnswerSection(p, message: message) {
                Section {
                    if p.showsKeepThis {
                        Button(MaughamNotePresentation.keepThisTitle) {
                            run(.keepNote)
                        }
                        .disabled(working)
                    }
                    if p.showsKeepBoth {
                        Button(MaughamNotePresentation.keepBothTitle) {
                            run(.keepNote)
                        }
                        .disabled(working)
                    }
                    if p.showsReopen {
                        Button {
                            run(.reopenNote)
                        } label: {
                            Label(MaughamNotePresentation.reopenTitle,
                                  systemImage: "arrow.uturn.backward.circle")
                        }
                        .disabled(working)
                    }
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.red)
                    }
                    if let sentence = p.macOnlySentence ?? p.changedSinceSentence {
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
            disposeOffered = MaughamNotePresentation.answerOffered(for: note, under: posture)
        }
    }

    /// **Answer the note**, through the same door every annotation write
    /// passes (`PhonePosture.perform`): the posture is asked again, a refusal
    /// is said and nothing is written. The answer is re-read first, so a note
    /// another device already answered (or reopened) is told so, not
    /// double-written.
    private func run(_ verb: PhonePosture.Verb) {
        guard !working else { return }
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                let outcome = try await postures.perform(
                    verb, forDocId: note.docId, in: projectURL,
                    onAnswer: { disposeOffered = MaughamNotePresentation.answerOffered(for: note, under: $0) }
                ) {
                    try await write(verb)
                }
                if let refusal = outcome.refusal {
                    message = refusal
                    return
                }
                onResolved()
                dismiss()
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func write(_ verb: PhonePosture.Verb) async throws {
        let writer = AnnotationWriter(
            projectRoot: projectURL, docId: note.docId,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—",
            osVersion: "iOS " + UIDevice.current.systemVersion)
        let judged = try await AnnotationLoading.loadJudged(
            docId: note.docId, from: await postures.judgingStore(for: projectURL))
        let judgedNote = AnnotationLoading.read(judged, docId: note.docId).notes
            .first { $0.id == note.note.id }
        let standing = judgedNote?.status
        switch verb {
        case .keepNote:
            // The builders ask Core whether the judged note may take the
            // answer (#170 N6): open, and of the answer's kind.
            switch note.note.kind {
            case .replacedVersion:
                try await writer.keepThis(judgedNote, noteId: note.note.id, docId: note.docId)
            case .possibleDuplicate:
                try await writer.keepBoth(judgedNote, noteId: note.note.id, docId: note.docId)
            }
        case .reopenNote:
            guard standing == .settled else { throw AnnotationWriter.WriteError.noteChanged(noteId: note.note.id) }
            try await writer.reopenMaughamNote(noteId: note.note.id, docId: note.docId)
        case .accept, .reject, .archive, .reopen, .reopenAndRevert:
            assertionFailure("a note of Maugham's is answered by keepNote or reopenNote only")
        }
    }
}
