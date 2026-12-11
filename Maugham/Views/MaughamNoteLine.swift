import SwiftUI
import AppKit
import MaughamCore

/// **The quiet line** (told-not-silent; Denver's decision of 2026-12-06):
/// when the chapter in the editor gains a note from Maugham — a paragraph
/// changed on two devices, one version waiting, whichever of them stands; or
/// a paragraph that may appear twice (plan 5); words that left the page and
/// Maugham can't say why (the safety net, plan 5 Task 8) — one line at the top of
/// the editor says so, with **Show**, which opens To resolve at the note. A
/// chapter that is not open has the binder's dot (`ResolvePresence`).
///
/// Every decision is a value here (`reading`, `line`, `announcement`,
/// `show`), so a test asks it over plain notes and a two-Mac rig drives it as
/// the window does (`read`). The window's half is `MaughamNoteLineModifier`.
///
/// **"Already announced" is keyed on note ids.** A note's id never moves
/// (`MaughamNotes.id` hashes the replacing change, `duplicateId` the re-mint,
/// and either follows the writer's own later typing without changing), so an id is the one thing
/// that names "this note" across flushes, answers and their ⌘Z.
enum MaughamNoteLine {

    static let oneSentence = "A paragraph here was changed on two devices. One version is waiting."
    static let severalSentence = "Paragraphs here were changed on two devices. A version of each is waiting."
    /// Possible duplicates only (plan 5, Part 4).
    static let oneDuplicateSentence = "A paragraph here may appear twice."
    static let severalDuplicatesSentence = "Paragraphs here may appear twice."
    /// Recorded losses only (the safety net, plan 5 Task 8).
    static let oneLossSentence = "A paragraph here left the page and Maugham can't say why."
    static let severalLossesSentence = "Paragraphs here left the page and Maugham can't say why."
    /// More than one kind — notes of both kinds, or a loss with any note —
    /// naming the piece by the project's word.
    static func mixedSentence(_ noun: PieceNoun) -> String { "Maugham has notes on this \(noun.singular)." }
    static let showTitle = "Show"

    /// What the window remembers between readings. Held by the modifier,
    /// never by `EditorHost` (tripwire 6).
    struct State: Equatable {
        /// The chapter the editor showed at the last reading; nil for none
        /// (or a chapter whose document has not arrived).
        var docId: String?
        /// Every note id, in any status, the chapter has held since the
        /// editor opened it. A note in here is never new: one open when the
        /// chapter opened (the binder's dot told of it), one the writer
        /// answered and then undid or reopened.
        var known: Set<String> = []
        /// Every note id this window has raised the line for, for the
        /// window's life — shown, or waiting for read-through to end.
        var announced: Set<String> = []
        /// The open notes the line stands for; with `raisedLosses` empty,
        /// no line.
        var raised: [MaughamNote] = []
        /// The recorded losses the line stands for (`UnexplainedLossStore`;
        /// their ids share `known` and `announced` with the notes').
        var raisedLosses: [UnexplainedLoss.Lost] = []
        /// Read-through was on at the last reading: the line WAITS — it is
        /// not drawn, and what it stands for is kept, so it shows when
        /// read-through ends if its notes are still open (final review,
        /// controller's ruling for Denver to confirm).
        var readThrough = false
        /// What the project calls the piece in the editor (`PieceNoun`),
        /// for the sentence that names it; set by the window's `read`.
        var noun: PieceNoun = .chapter
    }

    /// The line as drawn.
    struct Line: Equatable {
        let docId: String
        let message: String
        /// The newest of the notes that raised it: where Show goes.
        let newestNoteId: String
        /// The newest is a recorded loss, not a note.
        var newestIsLoss = false
    }

    /// **One reading** of the chapter in the editor.
    ///
    /// - `docId`/`notes` nil: nothing in the editor is a chapter, or its
    ///   document has not arrived — no line, and the next chapter read takes
    ///   its notes as its baseline.
    /// - A different chapter: its notes, every status, are the baseline; the
    ///   line goes.
    /// - The same chapter: an OPEN note neither known nor announced is new
    ///   and raises the line. Read-through postpones it: nothing is drawn
    ///   while it is on, and the line stands when it ends. The line keeps only the
    ///   notes still open: answered (Keep This settles, Use The Other makes
    ///   it cease) or gone, it no longer stands for them.
    ///
    /// `losses` are the chapter's recorded losses (`UnexplainedLossStore`),
    /// read as open notes are: one recorded since the chapter opened raises
    /// the line; one restored or dismissed leaves it.
    static func reading(_ state: State, docId: String?, notes: [MaughamNote]?,
                        losses: [UnexplainedLoss.Lost] = [], readThrough: Bool) -> State {
        guard let docId, let notes else {
            return State(announced: state.announced, readThrough: readThrough)
        }
        guard docId == state.docId else {
            return State(docId: docId, known: Set(notes.map(\.id) + losses.map(\.id)),
                         announced: state.announced, readThrough: readThrough)
        }
        let open = notes.filter { $0.status == .open }
        var next = state
        let isFresh = { (id: String) in !state.known.contains(id) && !state.announced.contains(id) }
        let fresh = open.map(\.id).filter(isFresh) + losses.map(\.id).filter(isFresh)
        next.known.formUnion(notes.map(\.id) + losses.map(\.id))
        next.announced.formUnion(fresh)
        let standing = Set(state.raised.map(\.id) + state.raisedLosses.map(\.id)).union(fresh)
        next.raised = open.filter { standing.contains($0.id) }
        next.raisedLosses = losses.filter { standing.contains($0.id) }
        next.readThrough = readThrough
        return next
    }

    /// The line, or nil for none (and none while read-through is on).
    static func line(_ state: State) -> Line? {
        guard !state.readThrough, let docId = state.docId else { return nil }
        let newestNote = state.raised.max(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) })
        let newestLoss = state.raisedLosses.max(by: { ($0.at, $0.id) < ($1.at, $1.id) })
        let message = message(for: state.raised, losses: state.raisedLosses.count, noun: state.noun)
        if let loss = newestLoss, newestNote.map({ $0.createdAt < loss.at }) ?? true {
            return Line(docId: docId, message: message, newestNoteId: loss.id, newestIsLoss: true)
        }
        guard let note = newestNote else { return nil }
        return Line(docId: docId, message: message, newestNoteId: note.id)
    }

    /// The sentence for the notes and losses the line stands for, by their
    /// kinds: a loss is a kind of its own, so a loss with any note names the
    /// piece (`mixedSentence`).
    static func message(for raised: [MaughamNote], losses: Int = 0, noun: PieceNoun) -> String {
        if namesThePiece(raised, losses: losses) { return mixedSentence(noun) }
        if losses > 0 { return losses > 1 ? severalLossesSentence : oneLossSentence }
        let (replaced, duplicates) = kinds(raised)
        if duplicates > 0 { return duplicates > 1 ? severalDuplicatesSentence : oneDuplicateSentence }
        return replaced > 1 ? severalSentence : oneSentence
    }

    /// How many of `raised` are of each kind.
    static func kinds(_ raised: [MaughamNote]) -> (replaced: Int, duplicates: Int) {
        var replaced = 0, duplicates = 0
        for note in raised {
            switch note.kind {
            case .replacedVersion: replaced += 1
            case .possibleDuplicate: duplicates += 1
            }
        }
        return (replaced, duplicates)
    }

    /// The line names the piece only when it stands for more than one kind.
    static func namesThePiece(_ raised: [MaughamNote], losses: Int = 0) -> Bool {
        let (replaced, duplicates) = kinds(raised)
        return [replaced, duplicates, losses].filter { $0 > 0 }.count > 1
    }

    /// Show pressed (or the line closed): it goes, and its notes stay
    /// announced.
    static func dismissed(_ state: State) -> State {
        var next = state
        next.raised = []
        next.raisedLosses = []
        return next
    }

    /// What VoiceOver is told: the sentence, once, when the line appears —
    /// not again as more notes join it.
    static func announcement(from old: State, to new: State) -> String? {
        guard line(old) == nil, let appeared = line(new) else { return nil }
        return appeared.message
    }

    /// **Show**, as a value: the faces go to the open chapter (the line is
    /// about `open`, as the intent strip's click is), the right column shows
    /// To resolve, and To resolve is asked for the newest note's row.
    struct ShowAct: Equatable {
        let opensInspector: Bool
        let position: RightColumnPosition
        let request: ResolveRequest
    }

    static func show(_ line: Line) -> ShowAct {
        ShowAct(opensInspector: true, position: .resolve,
                request: line.newestIsLoss
                    ? .showLoss(docId: line.docId, lossId: line.newestNoteId)
                    : .showMaughamNote(docId: line.docId, noteId: line.newestNoteId))
    }

    /// **The window's reading**, as the modifier makes it: the chapter's
    /// notes off its open `Document` — `maughamNotes()`, whose memo the
    /// presence and To resolve reads share, so this read costs no derive the
    /// presence read does not already pay.
    @MainActor
    static func read(_ state: State, docId: String?, documentStore: DocumentStore,
                     readThrough: Bool) -> State {
        let doc = docId.flatMap { documentStore.document(forDocId: $0) }
        var next = reading(state, docId: doc == nil ? nil : docId, notes: doc?.maughamNotes(),
                           losses: docId.flatMap { documentStore.unexplainedLosses?.entries(for: $0) } ?? [],
                           readThrough: readThrough)
        // The noun is looked up only for the sentence that names the piece.
        if namesThePiece(next.raised, losses: next.raisedLosses.count), let docId, let manifest = documentStore.projectStore?.manifest {
            next.noun = PieceNoun.of(TreeWalk.find(id: docId, in: manifest.structure), in: manifest)
        }
        return next
    }
}

/// **The quiet line, in the window** — mounted once on the centre column
/// beside `CentreTopLines` (`ProjectWindow.contentColumn`), drawn as a top
/// inset in the standing line's register. Its state is this modifier's own
/// `@State`: nothing on `EditorHost` (tripwires 2, 6), and the read runs from
/// `onChange`, never from a binding setter (tripwire 3).
struct MaughamNoteLineModifier: ViewModifier {
    /// The chapter the editor shows, or nil (the Book, the canvas, research…).
    let docId: String?
    let documentStore: DocumentStore
    /// `ReadThroughModifier.Facts.openIsOn` for the open piece.
    let readThrough: Bool
    let window: NSWindow?
    let structure: [StructureItem]
    @Binding var subject: WindowSubject
    @Binding var showInspector: Bool
    @Binding var position: RightColumnPosition
    @Binding var resolveRequest: ResolveRequest?

    @State private var state = MaughamNoteLine.State()

    /// What a reading is keyed on: the chapter, whether its document is
    /// here, and its two live versions — a sync's merge moves
    /// `annotationsVersion`; a flush moves `tasksVersion`, and a flush of
    /// typing held across a sync makes a note too (this Mac's version won,
    /// the other Mac's waits: Denver, 2026-12-08, the line shows for both).
    /// Both are needed: without either, a note waits for an unrelated bump.
    /// Each is a counter read; nothing is derived here.
    struct ReadKey: Equatable {
        let docId: String?
        let loaded: Bool
        let annotations: Int
        let tasks: Int
        /// The chapter's recorded losses, by id: one recorded, restored or
        /// dismissed moves the key (the store is observable).
        var losses: [String] = []
        let readThrough: Bool
    }

    @MainActor
    static func key(docId: String?, documentStore: DocumentStore, readThrough: Bool) -> ReadKey {
        let doc = docId.flatMap { documentStore.document(forDocId: $0) }
        return ReadKey(docId: docId, loaded: doc != nil, annotations: doc?.annotationsVersion ?? 0,
                       tasks: doc?.tasksVersion ?? 0,
                       losses: docId.flatMap { documentStore.unexplainedLosses?.entries(for: $0).map(\.id) } ?? [],
                       readThrough: readThrough)
    }

    private var key: ReadKey {
        Self.key(docId: docId, documentStore: documentStore, readThrough: readThrough)
    }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if let line = MaughamNoteLine.line(state) {
                    MaughamNoteLineView(line: line, onShow: { show(line) })
                }
            }
            .onChange(of: key, initial: true) { _, _ in read() }
    }

    private func read() {
        let next = MaughamNoteLine.read(state, docId: docId, documentStore: documentStore,
                                        readThrough: readThrough)
        if let sentence = MaughamNoteLine.announcement(from: state, to: next) {
            let element: Any = (window as Any?) ?? (NSApp as Any)
            NSAccessibility.post(element: element, notification: .announcementRequested,
                                 userInfo: [.announcement: sentence,
                                            .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        if next != state { state = next }
    }

    private func show(_ line: MaughamNoteLine.Line) {
        let act = MaughamNoteLine.show(line)
        let faces = RightColumnContent.facesForTheStrip(subject, structure: structure)
        if faces != subject { subject = faces }
        if act.opensInspector { showInspector = true }
        position = act.position
        resolveRequest = act.request
        state = MaughamNoteLine.dismissed(state)
    }
}

/// The thin view: one sentence and Show, in the standing line's register
/// (`PostureStandingLineView`). Show is a real button, reachable by the
/// keyboard.
struct MaughamNoteLineView: View {
    let line: MaughamNoteLine.Line
    let onShow: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 11, weight: .regular))
                .accessibilityHidden(true)
            // No `fixedSize(vertical:)`: a top inset on the writing column
            // (`PostureStandingLineView`'s reason).
            Text(line.message)
                .lineLimit(2)
            Button(MaughamNoteLine.showTitle, action: onShow)
                .buttonStyle(.link)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, weight: .regular))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial)
        .accessibilityElement(children: .contain)
    }
}
