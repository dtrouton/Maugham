import SwiftUI
import AppKit
import MaughamCore

/// **Scribe, wired to the window** (handwritten pages plan 2, Task 4): hands
/// the roster's Scribe and the AI toggle to the tree's `NotebookReading`,
/// re-reads the notebooks' records when the research changes, a run moves,
/// or a record arrives (`.maughamNotebookRecordChanged`, the presenter's
/// `.notebook` arm: another Mac's read), and tells the writer once when a run
/// ends with something to say (`NotebookReading.notice`), in the house
/// banner (`MCPNoteBanner`), with Show going to the notebook.
///
/// Mounted on `ProjectWindow.body` in one line. Load-bearing: without it no
/// notebook row has a line, every verb reads "not ready", and nothing is told.
struct NotebookReadingModifier: ViewModifier {
    let url: URL
    let window: NSWindow?
    let store: ProjectStore?
    let scribe: ScribeOrchestrator
    let claudeIsOn: Bool
    let reading: NotebookReading
    @Binding var subject: WindowSubject

    /// What the last run that ended has to say, until dismissed or shown.
    @State private var notice: NotebookReadingNotice?

    func body(content: Content) -> some View {
        content
            .onChange(of: ObjectIdentifier(scribe), initial: true) { _, _ in
                reading.scribe = scribe
                follow()
            }
            .onChange(of: claudeIsOn, initial: true) { _, _ in follow() }
            .onChange(of: scribe.liveNotebookId) { _, _ in follow() }
            .onChange(of: scribe.runState) { old, new in
                reload()
                follow()
                guard old != new,
                      let next = NotebookReading.notice(for: new, notebookTitle: title(of:)) else { return }
                notice = next
            }
            .onChange(of: store?.manifest.research, initial: true) { _, _ in reload() }
            // A note's save posts nothing: a `Transcription` note edited in
            // its own editor (the centre, or beside) is read again when the
            // writer leaves it, so its mark and its notebook's count follow.
            .onChange(of: subject.open) { old, _ in reloadLeaving(old) }
            .onChange(of: subject.beside) { old, _ in reloadLeaving(old?.treeSubject) }
            .onProjectEvent(.maughamNotebookRecordChanged, url: url, window: window) { _ in reload() }
            .overlay(alignment: .top) {
                if let notice {
                    MCPNoteBanner(message: notice.message, actionTitle: "Show",
                                  onShow: { show(notice) },
                                  onDismiss: { self.notice = nil })
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: notice)
    }

    private func follow() {
        reading.follow(runState: scribe.runState, liveNotebookId: scribe.liveNotebookId,
                       claudeIsOn: claudeIsOn)
    }

    private func reload() {
        guard let store else { return }
        reading.reload(research: store.manifest.research, projectURL: store.url,
                       transcription: { ScribeIngest.body(of: $0, store: store)?.text })
    }

    private func reloadLeaving(_ left: BinderSubject?) {
        guard case .research(let id)? = left, reading.isTranscriptionNoteOfANotebook(id) else { return }
        // Its editor's last keystrokes land first.
        Task { @MainActor in
            await store?.documentStore?.settleResearchNoteEdits(itemId: id)
            reload()
        }
    }

    private func title(of notebookId: String) -> String? {
        store.flatMap { TreeWalk.find(id: notebookId, in: $0.manifest.research)?.title }
    }

    /// Show: the notebook's desk takes the centre (plan 3, D1).
    private func show(_ notice: NotebookReadingNotice) {
        if let store { $subject.openInCentre(.research(notice.notebookId), in: store) }
        self.notice = nil
    }
}
