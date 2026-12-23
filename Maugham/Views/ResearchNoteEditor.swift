import SwiftUI
import MaughamCore
import AppKit
import os

/// Subsystem from the running bundle id so dev/stable logs separate without
/// hardcoding "com.maugham" (tripwire 13 spirit).
private let _researchNoteEditorLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.maugham.Maugham",
    category: "ResearchNoteEditor")

/// An editor surface for a research note (.document kind). Research notes
/// are not `Document` actors (no op-log, no paragraph IDs); they autosave
/// through the note door (`DocumentStore.scheduleNoteSave`) on the same 750ms
/// cadence. Selecting a different research item reloads with the new path,
/// flushing the pending save. A write behind the editor (a restore, the
/// assistant, a rename) moves the note's reload count, and the editor re-reads
/// the file into `documentText` — which reaches the text view through the one
/// binding, never through a second path.
struct ResearchNoteEditor: View {
    @Bindable var store: ProjectStore
    @Bindable var documentStore: DocumentStore
    let path: String
    let itemId: String
    let previewVisible: Bool
    /// **The note's piece is in read-through**, threaded from
    /// `ResearchSubjectCentre.readOnly` (shell read-through Task 4; Review's
    /// lock before it) — forwarded into `EditorControl.lockEditing`, the hard
    /// floor selection and scroll survive but typing does not (a reference
    /// view, not an unmounted editor). A refused key is answered with the
    /// read-through line's pulse for this reason only (`answersLockedTyping`).
    let lockEditing: Bool
    /// A view-only iCloud share: typing is refused exactly as Review's lock
    /// refuses it (selection, scroll and copy survive).
    var shareIsReadOnly: Bool = false
    /// **A second editor in its window** (shell p3 Task 7): pulled up in the
    /// right column beside the manuscript's editor, the note answers none of
    /// the window's manuscript commands and keeps its own undo stack
    /// (`EditorSurfaceConfiguration.isSecondEditorInItsWindow`). False in the
    /// centre, where it replaces the manuscript editor.
    var isSecondEditor: Bool = false
    @Environment(UserPreferences.self) private var userPreferences

    /// Review's posture or a view-only share: the editor takes no typing.
    private var locked: Bool { lockEditing || shareIsReadOnly }

    @State private var documentText: String = ""
    @State private var loadedPath: String?
    /// Why this note's file could not be read, when it could not. Non-nil
    /// keeps the editor unmounted: a blank editor over an unreadable file is
    /// one keystroke from replacing it (RULING-7).
    @State private var loadFailure: String?
    @State private var researchCursor: Int? = nil
    /// Real EditorControl populated from userPreferences + project typography
    /// (ADR 0017). Research notes have no `isReviewMode` toggle, so that field
    /// stays false; `lockEditing` mirrors the `lockEditing` parameter above.
    /// The coordinator observes this model so the appearance (and the
    /// membrane) is correct even after the updateNSView pushes are removed.
    @State private var editorControl = EditorControl()

    private var effectiveTypography: TypographySettings {
        ProjectStore.effectiveTypography(
            override: store.manifest.typography,
            userDefault: userPreferences.typography)
    }

    /// The narrowest the text or its preview may be, side by side; the
    /// notebook desk's halves are the same.
    static let halfMinimum: CGFloat = 220

    var body: some View {
        HSplitView {
            // Each half says how narrow it may go and that it takes what is
            // left. Without that the split view gives a preview that opens more
            // than the whole column, so the halves lie over each other, or,
            // where scroll bars always show, creep apart a scroll bar's width
            // per layout pass (`ResearchNotePreviewWidthTests`).
            editorContent
                .frame(minWidth: Self.halfMinimum, maxWidth: .infinity, maxHeight: .infinity)
            if previewVisible {
                ResearchNotePreviewPane(
                    notePath: path,
                    projectURL: store.url,
                    noteText: documentText)
                    .frame(minWidth: Self.halfMinimum, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: path) { await loadDocument() }
        // Shown here: the door hears an outside change to this note only
        // while an editor holds it (let go on a switch or on disappearing).
        .task(id: itemId) { await documentStore.holdResearchNoteOpen(itemId: itemId) }
        // A write behind the editor: re-read, schedule nothing. Observes this
        // note's count only (`researchNoteReloadCount`).
        .onChange(of: documentStore.researchNoteReloadCount(itemId: itemId)) { _, _ in
            reloadWrittenBehind()
        }
        // Mirror appearance into editorControl (ADR 0017). isReviewMode stays
        // false — research notes have no review render — but lockEditing now
        // carries Review's posture, mirrored below like every other field here.
        .onChange(of: userPreferences.theme) { _, t in editorControl.theme = t }
        .onChange(of: effectiveTypography) { _, t in editorControl.typography = t }
        .onChange(of: userPreferences.typewriterScroll) { _, v in editorControl.typewriterScroll = v }
        .onChange(of: userPreferences.sentenceFocus) { _, v in editorControl.sentenceFocus = v }
        .onChange(of: userPreferences.paragraphFocus) { _, v in editorControl.paragraphFocus = v }
        .onChange(of: locked) { _, v in editorControl.lockEditing = v }
        .onAppear {
            // Seed all fields from current sources; onChange only fires on
            // transitions, not on first render.
            editorControl.theme = userPreferences.theme
            editorControl.typography = effectiveTypography
            editorControl.typewriterScroll = userPreferences.typewriterScroll
            editorControl.sentenceFocus = userPreferences.sentenceFocus
            editorControl.paragraphFocus = userPreferences.paragraphFocus
            editorControl.lockEditing = locked
            // `referenceIndexVersion` and `figureCardVersion` stay 0: a note
            // has no reference index and no figure cards (report plan 7a Task 4).
        }
    }

    @ViewBuilder
    private var editorContent: some View {
        Group {
            if let loadFailure {
                // No editor at all — mounting one would put a blank surface
                // over bytes we could not read, and its binding setter saves
                // on the first keystroke (RULING-7).
                ContentUnavailableView {
                    Label("This note can’t be read", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Maugham couldn’t read \(path). It has not been changed.\n\n\(loadFailure)")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if loadedPath == path {
                EditorSurface(
                    text: Binding(
                        get: { documentText },
                        set: { newValue in
                            documentText = newValue
                            documentStore.scheduleNoteSave(itemId: itemId, text: newValue)
                        }
                    ),
                    configuration: EditorSurfaceConfiguration(
                        presentation: .init(
                            theme: userPreferences.theme,
                            typography: effectiveTypography,
                            mode: WritingModeFactory.mode(for: path, notePictures: true),
                            typewriterScroll: userPreferences.typewriterScroll,
                            sentenceFocus: userPreferences.sentenceFocus,
                            paragraphFocus: userPreferences.paragraphFocus,
                            showElementGutter: false),
                        control: editorControl,
                        callbacks: .init(
                            initialCursorLocation: researchCursor,
                            onCursorChanged: { position in
                                researchCursor = position
                            },
                            // A key typed while the note reads FOR ITS PIECE'S
                            // READ-THROUGH pulses the line over it, as the
                            // text's does; a share-locked note answers nothing
                            // (no line of its own to point at).
                            onTypingRefused: {
                                MaughamEvent.post(.maughamTypingRefused, to: .keyWindow)
                            },
                            answersLockedTyping: lockEditing),
                        paragraphProviders: .init(
                            // **Gated on the lock, not just unconditionally
                            // wired** (shell-finish stage 3b Task 6 review
                            // finding). `EditorSurface.paste(_:)` calls this
                            // handler SYNCHRONOUSLY and BEFORE `insertText` —
                            // `ImagePasteHandler.saveAndReference` writes the
                            // PNG to `<slug>_assets/` on disk first, and only
                            // then does the (locked) `shouldChangeTextIn`
                            // refuse the markdown ref. A locked editor with an
                            // active handler wrote an orphaned file straight
                            // through the lock — the write isn't text
                            // mutation, so nothing here ever gated it. Nil
                            // also flips `readablePasteboardTypes`'
                            // `coordinator?.imagePasteHandler != nil` check,
                            // so Paste's image affordance itself goes away in
                            // Review rather than accepting a paste that then
                            // silently drops the ref.
                            imagePasteHandler: locked ? nil : makeImagePasteHandler(),
                            // The pictures drawn under the note's picture
                            // lines, found as ⌘⇧P finds them, off the main
                            // thread. Locked or not: nothing is written.
                            figureImageResolver: { [projectURL = store.url, path] written in
                                NotePictures.resolve(written, notePath: path, projectURL: projectURL)
                            }),
                        isSecondEditorInItsWindow: isSecondEditor)
                )
                .id(path)
            } else {
                VStack {
                    Text("Loading…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func makeImagePasteHandler() -> ((NSImage) -> String?) {
        let projectURL = store.url
        let notePath = path
        return { image in
            do {
                return try ImagePasteHandler.saveAndReference(
                    image: image,
                    forNoteAt: notePath,
                    in: projectURL)
            } catch {
                _researchNoteEditorLog.error("Image paste failed: \(error, privacy: .public)")
                return nil
            }
        }
    }

    private func loadDocument() async {
        guard loadedPath != path else { return }
        // Flush any pending file save before switching research notes.
        try? await documentStore.flushPendingSave()
        // A synced path that leaves the project is shown as unreadable, the
        // state that keeps a blank from being saved over it (tripwire 58).
        let load: ResearchNoteLoad, bytes: Data?
        do { (load, bytes) = ResearchNoteLoad.readWithBytes(try store.resolvedProjectPath(path)) } catch {
            (load, bytes) = (.unreadable(error.localizedDescription), nil)
        }
        adopt(load, bytes: bytes)
        researchCursor = nil
        loadedPath = path
    }

    /// **The door wrote this note for someone else.** The file is read into
    /// `documentText` and nothing is scheduled: the binding's getter carries
    /// it to the text view (`EditorSurface.reconcileTextBuffer`). An edit the
    /// writer made after that write is still pending: it stands, and its save
    /// keeps what was written behind it (`ResearchNoteDoor.keepsRegardlessOfTheRun`).
    private func reloadWrittenBehind() {
        // A load under way reads the newest bytes itself.
        guard loadedPath == path else { return }
        guard !documentStore.researchNoteHasPendingSave(itemId: itemId) else { return }
        let load: ResearchNoteLoad, bytes: Data?
        do { (load, bytes) = ResearchNoteLoad.readWithBytes(try store.resolvedProjectPath(path)) } catch {
            (load, bytes) = (.unreadable(error.localizedDescription), nil)
        }
        adopt(load, bytes: bytes)
    }

    /// `bytes` are the file's bytes as read, told to the door as they are —
    /// not the text re-encoded, which drops a BOM: the door hears its own
    /// read come back as no outside change (`ResearchNoteDoor.fileMayHaveChanged`).
    private func adopt(_ load: ResearchNoteLoad, bytes: Data?) {
        switch load {
        case .text(let text):
            documentStore.researchNoteWasRead(itemId: itemId, bytes: bytes ?? Data(text.utf8))
            documentText = text
            loadFailure = nil
        case .unreadable(let reason):
            documentText = ""
            loadFailure = reason
        }
    }
}

/// Reading a research note's file for editing. A read that FAILS is not an
/// empty note (RULING-7: unreadable is never presented as empty) — and the
/// distinction is load-bearing here rather than cosmetic, because the editor's
/// binding setter schedules an atomic whole-file save on the first keystroke,
/// so a note shown as blank is one character away from being replaced by that
/// blank. Research notes have no op log to recover from.
enum ResearchNoteLoad: Equatable {
    case text(String)
    case unreadable(String)

    /// A file that is not there reads as empty, as it always has: there is
    /// nothing at risk, and a note's file is written the moment it is created.
    /// A file that IS there and cannot be decoded is reported as what it is.
    static func read(_ url: URL) -> ResearchNoteLoad { readWithBytes(url).load }

    /// The same, with the bytes the text was decoded from (nil when there
    /// were none: a missing file, or one that would not read).
    static func readWithBytes(_ url: URL) -> (load: ResearchNoteLoad, bytes: Data?) {
        do {
            let bytes = try Data(contentsOf: url)  // adr-0018-ok: research-note read, not manuscript
            guard let text = String(data: bytes, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            return (.text(text), bytes)
        } catch {
            guard FileManager.default.fileExists(atPath: url.path) else { return (.text(""), nil) }
            return (.unreadable(error.localizedDescription), nil)
        }
    }
}
