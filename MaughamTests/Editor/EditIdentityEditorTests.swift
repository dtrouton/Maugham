import AppKit
import SwiftUI
import XCTest
@testable import MaughamCore
@testable import Maugham

/// **A mounted manuscript editor over a real `Document`, reporting to the
/// identity door** (recorded, not guessed, plan 1 Task 4): the app's
/// `EditorSurface` (its `MaughamTextView` and `EditorCoordinator`), the
/// production binding (`setFullText`, then `recordEditorTextWrite`), and the
/// callbacks `EditorHost.makeSurfaceConfiguration` wires — so every gesture
/// reaches the door exactly as in the app. Each gesture is one user event in
/// its own undo group (`event`): the test host runs no event loop, so the
/// window's event grouping never closes a group by itself (observed: every
/// edit until an undo lands in one group), and the rig opens and closes one
/// per event as the app's event loop does.
@MainActor
final class EditIdentityRig {
    let window: KeyTestWindow
    let textView: MaughamTextView
    let coordinator: EditorCoordinator
    let document: Document
    let documentStore: DocumentStore
    let counter: IdentityFallbackCounter
    let initialIds: [String]
    private let tempDir: TempDirectory
    let projectStore: ProjectStore
    private let docPath: String
    private let wired: Bool
    /// Nil for a second view (`mountSecondView`): its first rig closes the
    /// store.
    private let ownsTheStore: Bool
    /// The rig's own pasteboard (tripwire 60), shared with a second view.
    let board: NSPasteboard
    /// What the editor told the door, and each delivery's ids, in order
    /// (printed by a failing test's message).
    var trace: [String] = []
    /// How long the last delivery's `setFullText` took (the door, or the
    /// matcher it falls back to, and everything else it does).
    var lastSetFullTextNanos: UInt64 = 0
    /// Off for a timing run: no text kept per delivery.
    var recordsDeliveries = true
    /// Every text handed to the binding, in order.
    private(set) var deliveries: [String] = []

    private init(window: KeyTestWindow, textView: MaughamTextView, coordinator: EditorCoordinator,
                 document: Document, documentStore: DocumentStore, counter: IdentityFallbackCounter,
                 tempDir: TempDirectory, projectStore: ProjectStore, docPath: String, wired: Bool,
                 board: NSPasteboard, initialIds: [String], ownsTheStore: Bool) {
        self.window = window
        self.textView = textView
        self.coordinator = coordinator
        self.document = document
        self.documentStore = documentStore
        self.counter = counter
        self.tempDir = tempDir
        self.projectStore = projectStore
        self.docPath = docPath
        self.wired = wired
        self.board = board
        self.initialIds = initialIds
        self.ownsTheStore = ownsTheStore
    }

    final class Box { weak var rig: EditIdentityRig? }

    /// `wired: false` mounts a surface no host wired for the door.
    static func mount(_ text: String, screenplay: Bool = false, wired: Bool = true) async throws -> EditIdentityRig {
        let tempDir = TempDirectory()
        let name = "EIE-\(UUID().uuidString.prefix(8))"
        let projectURL = screenplay
            ? try await ProjectFactory.createScreenplayProject(named: name, in: tempDir.url)
            : try await ProjectFactory.createNovelProject(named: name, in: tempDir.url)
        let projectStore = try await ProjectStore.load(from: projectURL)
        let documentStore = try await DocumentStore.open(url: projectURL)
        guard let item = projectStore.manifest.structure.first(where: { $0.type == .document }),
              let docPath = item.path else { throw NSError(domain: "EditIdentityRig", code: 1) }
        let docURL = projectURL.appendingPathComponent(docPath)
        try text.data(using: .utf8)!.write(to: docURL, options: .atomic)
        let counter = IdentityFallbackCounter(projectRoot: projectURL, device: DeviceSlug.make(from: "test"),
                                              writeDelay: .seconds(3600))
        let document = try await Document.load(url: docURL, device: "test-device", session: "test-session",
                                               presenter: documentStore.presenter,
                                               burstIdle: .seconds(3600), burstMax: .seconds(3600))
        documentStore.register(document: document, for: docPath)
        let box = Box()
        let (window, tv, coordinator) = try mountView(
            document: document, documentStore: documentStore, projectStore: projectStore, docPath: docPath,
            wired: wired, box: box)
        let rig = EditIdentityRig(window: window, textView: tv, coordinator: coordinator, document: document,
                                  documentStore: documentStore, counter: counter, tempDir: tempDir,
                                  projectStore: projectStore, docPath: docPath, wired: wired,
                                  board: NSPasteboard(name: .init("edit-identity-\(UUID().uuidString)")),
                                  initialIds: document.sequence, ownsTheStore: true)
        box.rig = rig
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        return rig
    }

    /// **A second window's editor on the same `Document`**: two windows on
    /// one project share its session's `DocumentStore`
    /// (`ProjectSessionRegistry`), which holds one `Document` per path, and
    /// each mounts its own `EditorHost`, so two text views, two undo stacks
    /// and two coordinators report to one door. Shares this rig's document,
    /// store, counter and pasteboard; its own window, view, trace and
    /// deliveries. What one view delivers reaches the other as SwiftUI
    /// would bring it (`showTheDocument`).
    func mountSecondView() throws -> EditIdentityRig {
        let box = Box()
        let (window, tv, coordinator) = try Self.mountView(
            document: document, documentStore: documentStore, projectStore: projectStore, docPath: docPath,
            wired: wired, box: box)
        let rig = EditIdentityRig(window: window, textView: tv, coordinator: coordinator, document: document,
                                  documentStore: documentStore, counter: counter, tempDir: tempDir,
                                  projectStore: projectStore, docPath: docPath, wired: wired, board: board,
                                  initialIds: initialIds, ownsTheStore: false)
        box.rig = rig
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        return rig
    }

    /// The document's text reaches this view as `EditorSurface.updateNSView`
    /// brings it after the other view's delivery: `applyExternalText`, the
    /// undo stack kept only on the one-shot undo-coherent apply.
    func showTheDocument(undoCoherent: Bool = false) {
        coordinator.applyExternalText(document.displayText, preserveUndoStack: undoCoherent)
    }

    private static func mountView(document: Document, documentStore: DocumentStore, projectStore: ProjectStore,
                                  docPath: String, wired: Bool, box: Box)
        throws -> (KeyTestWindow, MaughamTextView, EditorCoordinator) {
        let binding = Binding<String>(
            get: { document.displayText },
            set: { newText in
                let t0 = DispatchTime.now().uptimeNanoseconds
                document.setFullText(newText)
                box.rig?.lastSetFullTextNanos = DispatchTime.now().uptimeNanoseconds &- t0
                documentStore.recordEditorTextWrite(documentId: document.docId, newText: newText,
                                                    mode: WritingModeFactory.mode(for: docPath), store: projectStore)
                guard box.rig?.recordsDeliveries != false else { return }
                box.rig?.deliveries.append(newText)
                box.rig?.trace.append("DELIVERED -> \(box.rig?.labels ?? []) outcome=\(document.lastIdentityOutcome.map { "\($0.slots)" } ?? "nil")")
            })
        var configuration = EditorSurfaceConfiguration(
            presentation: .init(theme: .light, typography: .defaults, mode: WritingModeFactory.mode(for: docPath),
                                typewriterScroll: false, sentenceFocus: false,
                                paragraphFocus: false, showElementGutter: false),
            control: EditorControl())
        configuration.callbacks.onCursorChanged = { document.recordCursorAt($0) }
        configuration.callbacks.onPostEditCursor = { document.recordPostEditCursor($0) }
        if wired {
            // As `EditorHost.makeSurfaceConfiguration` wires them
            // (`test_theManuscriptAndStatementEditorsAreTheSurfacesWiredToTheDoor`).
            configuration.callbacks.onCommittedEdit = {
                box.rig?.trace.append("edit \($0.range) \($0.replacement.debugDescription) \($0.act)")
                document.recordCommittedEdit($0, from: $1)
            }
            configuration.callbacks.onEditIdentityNote = {
                box.rig?.trace.append("note \($0)")
                document.noteEditIdentity($0, from: $1)
            }
            configuration.callbacks.editIdentityDocument = ObjectIdentifier(document)
        }
        let window = TestWindow.mount(EditorSurface(text: binding, configuration: configuration),
                                      size: CGSize(width: 800, height: 600), as: KeyTestWindow.self)
        guard let tv = Self.textView(in: window.contentView) as? MaughamTextView,
              let coordinator = tv.coordinator else { throw NSError(domain: "EditIdentityRig", code: 2) }
        window.makeFirstResponder(tv)
        tv.undoManager?.groupsByEvent = false
        tv.undoManager?.removeAllActions()
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        return (window, tv, coordinator)
    }

    func tearDown() async {
        window.reportsKey = false
        window.close()
        guard ownsTheStore else { return }
        board.releaseGlobally()
        await documentStore.close()
    }

    private static func textView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let tv = view as? NSTextView { return tv }
        for sub in view.subviews { if let tv = textView(in: sub) { return tv } }
        return nil
    }

    // MARK: - What a test reads

    var undo: UndoManager { textView.undoManager! }
    var string: String { textView.string }
    var ids: [String] { document.sequence }
    /// The ids as labels: "1"… a paragraph's place at the start, "new" an id
    /// minted since.
    var labels: [String] { ids.map { id in initialIds.firstIndex(of: id).map { String($0 + 1) } ?? "new" } }
    var fallbacks: [String: Int] { counter.counts }
    /// The last delivery's choice, slot by slot: a kept id's label, `↩<label>`
    /// for an id the door returned, `+` for a new slot.
    var choice: [String] {
        (document.lastIdentityOutcome?.slots ?? []).map { slot in
            switch slot {
            case .kept(let id): return label(id)
            case .returned(let id): return "↩" + label(id)
            case .new: return "+"
            }
        }
    }
    private func label(_ id: String) -> String {
        initialIds.firstIndex(of: id).map { String($0 + 1) } ?? "new"
    }

    func range(of s: String, occurrence: Int = 1) -> NSRange {
        let ns = textView.string as NSString
        var from = 0
        var found = NSRange(location: NSNotFound, length: 0)
        for _ in 0..<occurrence {
            found = ns.range(of: s, options: [], range: NSRange(location: from, length: ns.length - from))
            if found.location == NSNotFound { return found }
            from = NSMaxRange(found)
        }
        return found
    }
    func endOf(_ s: String, occurrence: Int = 1) -> Int { NSMaxRange(range(of: s, occurrence: occurrence)) }
    func startOf(_ s: String, occurrence: Int = 1) -> Int { range(of: s, occurrence: occurrence).location }

    // MARK: - Gestures: what AppKit's key and menu paths call, one event each

    /// One user event in its own undo group, as the app's event loop makes
    /// one per event.
    func event(_ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    func caret(_ at: Int) { event { textView.setSelectedRange(NSRange(location: at, length: 0)) } }
    func select(_ range: NSRange) { event { textView.setSelectedRange(range) } }
    func type(_ s: String) {
        for c in s {
            event { textView.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        }
    }
    func command(_ selector: Selector) { event { textView.doCommand(by: selector) } }
    func returnKey() { command(#selector(NSResponder.insertNewline(_:))) }
    func backspace() { command(#selector(NSResponder.deleteBackward(_:))) }
    func forwardDelete() { command(#selector(NSResponder.deleteForward(_:))) }
    func cut() { event { textView.cut(to: board) } }
    func copy() {
        event {
            let types = textView.writablePasteboardTypes
            board.declareTypes(types, owner: nil)
            _ = textView.writeSelection(to: board, types: types)
        }
    }
    func paste() { event { textView.paste(from: board) } }
    func undoOnce() { undo.undo() }
    func redoOnce() { undo.redo() }

    // MARK: - What a test asserts after each delivery

    /// The ids are `labels`, the fallback counter reads `fallbacks` (what it
    /// has counted since the mount), and, unless it fell back, the last
    /// delivery's ids were chosen from the edit (`lastIdentityOutcome`).
    ///
    /// `choice`, when given, is what the door chose (`EditIdentityRig.choice`).
    /// A returned id keeps its label (`Document.returnParagraph`), and the
    /// door's memory keeps naming it, so an undo or redo past it is chosen.
    func check(_ labels: [String], choice: [String]? = nil, fallbacks: [String: Int] = [:], chosen: Bool = true,
               _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(self.labels, labels, "ids \(message)\n\(trace.suffix(12).joined(separator: "\n"))",
                       file: file, line: line)
        if let choice {
            XCTAssertEqual(self.choice, choice, "the door's choice \(message)", file: file, line: line)
        }
        XCTAssertEqual(self.fallbacks, fallbacks, "fallback counter \(message)", file: file, line: line)
        if chosen {
            XCTAssertNotNil(document.lastIdentityOutcome, "the delivery's ids were chosen from the edit \(message)",
                            file: file, line: line)
        }
        XCTAssertEqual(textView.string, document.displayText, "the page is the document's \(message)",
                       file: file, line: line)
    }

    /// Types `s` a key at a time, checking `labels` and an unmoved counter
    /// after every key's delivery.
    func typeChecking(_ s: String, _ labels: [String], fallbacks: [String: Int] = [:],
                      file: StaticString = #filePath, line: UInt = #line) {
        for c in s {
            let before = deliveries.count
            type(String(c))
            XCTAssertEqual(deliveries.count, before + 1, "one delivery for \(c)", file: file, line: line)
            check(labels, fallbacks: fallbacks, "after typing \(c)", file: file, line: line)
        }
    }

    /// Selects from the start of `first` to the start of `next` (a whole
    /// paragraph with its blank line).
    func selectWholeParagraph(_ first: String, _ next: String) {
        let from = startOf(first), to = startOf(next)
        select(NSRange(location: from, length: to - from))
    }

    /// Replace (one or all) as `NSTextFinder` drives its client: one
    /// multi-range question, one storage edit, `didChangeText`.
    func finderReplace(_ ranges: [NSRange], with s: String) {
        event {
            let values = ranges.map { NSValue(range: $0) }
            guard textView.shouldChangeText(inRanges: values, replacementStrings: ranges.map { _ in s }) else { return }
            textView.textStorage?.beginEditing()
            for r in ranges.reversed() { textView.textStorage?.replaceCharacters(in: r, with: s) }
            textView.textStorage?.endEditing()
            textView.didChangeText()
        }
    }

    func ranges(of s: String) -> [NSRange] {
        let ns = string as NSString
        var found: [NSRange] = [], from = 0
        while true {
            let r = ns.range(of: s, options: [], range: NSRange(location: from, length: ns.length - from))
            if r.location == NSNotFound { return found }
            found.append(r); from = NSMaxRange(r)
        }
    }
}


// MARK: - The editor reports its committed edits

/// **The mounted editor reports every committed edit to the identity door**
/// (recorded, not guessed, plan 1 Task 4), and the ids each delivery gets are
/// chosen from the act, never from the words. Each scenario is the spike's
/// (`spike/edit-range-ids`, `experiments/edit-range-ids/README.md`), driven
/// through the real gesture; after each delivery the test reads the ids and
/// the fallback counter (`EditIdentityRig.check`). Labels: `1…n` are the
/// paragraphs' places at the mount, `new` an id minted since.
@MainActor
final class EditIdentityEditorTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    static let prose = [
        "Alpha one two three four.",
        "Bravo five six seven eight.",
        "Charlie nine ten eleven twelve.",
        "Delta thirteen fourteen.",
        "Echo fifteen sixteen.",
    ].joined(separator: "\n\n")

    static let sixCuts = Array(repeating: "CUT TO:", count: 6).joined(separator: "\n\n")

    static let screenplay = [
        "INT. KITCHEN - NIGHT",
        "Mara stands at the sink.",
        "MARA\nWhere is the key?",
        "CUT TO:",
        "EXT. GARDEN - NIGHT",
        "MARA\nHere it is.",
    ].joined(separator: "\n\n")

    static let replaceText = ["The cat sat.", "The dog ran.", "A bird flew.", "The end."].joined(separator: "\n\n")

    static let five = ["1", "2", "3", "4", "5"]
    static let six = ["1", "2", "3", "4", "5", "6"]

    private func mount(_ text: String, screenplay: Bool = false) async throws -> EditIdentityRig {
        try await EditIdentityRig.mount(text, screenplay: screenplay)
    }

    // MARK: (a) six identical CUT TO: lines

    /// a1: Backspace ×7 empties the 4th line; the door holds its id while the
    /// caret stays, so `FADE OUT:` typed there is the 4th again.
    func test_a1_sixCutsRetypedCharByChar_markdown() async throws { try await sixCutsCharByChar(screenplay: false) }
    func test_a1_sixCutsRetypedCharByChar_fountain() async throws { try await sixCutsCharByChar(screenplay: true) }
    private func sixCutsCharByChar(screenplay: Bool) async throws {
        let rig = try await mount(Self.sixCuts, screenplay: screenplay)
        rig.caret(rig.endOf("CUT TO:", occurrence: 4))
        for _ in 0..<6 {
            rig.backspace()
            rig.check(Self.six, "a Backspace in the 4th")
        }
        rig.backspace()
        rig.check(["1", "2", "3", "5", "6"], "the 4th emptied: no longer a paragraph, its id held")
        rig.type("F")
        rig.check(Self.six, choice: ["1", "2", "3", "↩4", "5", "6"],
                  "the held id comes back where the writer types")
        rig.typeChecking("ADE OUT:", Self.six)
        await rig.tearDown()
    }

    /// a2: select the 4th and type over it — ids 1…6 throughout, no removal.
    func test_a2_sixCutsSelectAndReplace_markdown() async throws { try await sixCutsSelect(screenplay: false) }
    func test_a2_sixCutsSelectAndReplace_fountain() async throws { try await sixCutsSelect(screenplay: true) }
    private func sixCutsSelect(screenplay: Bool) async throws {
        let rig = try await mount(Self.sixCuts, screenplay: screenplay)
        rig.select(rig.range(of: "CUT TO:", occurrence: 4))
        rig.typeChecking("FADE OUT:", Self.six)
        XCTAssertEqual(rig.document.lastIdentityOutcome?.absorbed ?? [], [], "no paragraph was removed or absorbed")
        await rig.tearDown()
    }

    // MARK: (b) Return

    func test_b0_oneReturnMidParagraphIsALineBreak() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("Bravo five"))
        rig.returnKey()
        rig.check(Self.five)
        await rig.tearDown()
    }

    func test_b1_splitMidParagraphTheLeadingHalfKeeps() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("Bravo five"))
        rig.returnKey(); rig.check(Self.five)
        rig.returnKey(); rig.check(["1", "2", "new", "3", "4", "5"])
        await rig.tearDown()
    }

    func test_b1f_returnAfterACueSplitsTheCueKeeps() async throws {
        let rig = try await mount(Self.screenplay, screenplay: true)
        rig.caret(rig.endOf("MARA"))
        rig.returnKey(); rig.check(["1", "2", "3", "new", "4", "5", "6"])
        await rig.tearDown()
    }

    func test_b2_returnTwiceAtAParagraphsStart() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.startOf("Charlie"))
        rig.returnKey(); rig.check(Self.five)
        rig.returnKey(); rig.check(Self.five)
        await rig.tearDown()
    }

    func test_b3_returnTwiceAtTheEndThenType() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("eight."))
        rig.returnKey(); rig.check(Self.five)
        rig.returnKey(); rig.check(Self.five)
        rig.type("N"); rig.check(["1", "2", "new", "3", "4", "5"])
        rig.typeChecking("ew words.", ["1", "2", "new", "3", "4", "5"])
        await rig.tearDown()
    }

    /// b4: words typed at a paragraph's start in this typing run, then split
    /// off, are the new paragraph; Charlie keeps its id.
    func test_b4_wordsTypedAtTheStartThenSplitOffAreNew() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.startOf("Charlie"))
        rig.typeChecking("Inserted.", Self.five)
        rig.returnKey(); rig.check(Self.five)
        rig.returnKey(); rig.check(["1", "2", "new", "3", "4", "5"])
        await rig.tearDown()
    }

    func test_b5_aHeldBlankInDialogueSplitsNothing() async throws {
        let rig = try await mount(Self.screenplay, screenplay: true)
        rig.caret(rig.endOf("Where is the key?"))
        rig.returnKey(); rig.check(Self.six)
        rig.typeChecking("  ", Self.six)
        rig.returnKey(); rig.check(Self.six)
        rig.typeChecking("Tell me.", Self.six)
        await rig.tearDown()
    }

    // MARK: (c) joins

    func test_c1_backspaceAtAStartJoinsTheUpperSurvives() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.startOf("Charlie"))
        rig.backspace(); rig.check(["1", "2", "4", "5"])
        await rig.tearDown()
    }

    func test_c1b_backspaceTwiceAtAStart() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.startOf("Charlie"))
        rig.backspace(); rig.check(["1", "2", "4", "5"])
        rig.backspace(); rig.check(["1", "2", "4", "5"])
        await rig.tearDown()
    }

    func test_c2_forwardDeleteAtAnEnd() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("eight."))
        rig.forwardDelete(); rig.check(["1", "2", "4", "5"])
        await rig.tearDown()
    }

    // MARK: (d) selections

    func test_d1_selectAcrossThreeAndType() async throws {
        let rig = try await mount(Self.prose)
        let from = rig.startOf("six"), to = rig.endOf("thirteen")
        rig.select(NSRange(location: from, length: to - from))
        rig.type("X"); rig.check(["1", "2", "5"])
        await rig.tearDown()
    }

    func test_d2_selectAcrossTwoAndDelete() async throws {
        let rig = try await mount(Self.prose)
        let from = rig.startOf("six"), to = rig.endOf("ten")
        rig.select(NSRange(location: from, length: to - from))
        rig.backspace(); rig.check(["1", "2", "4", "5"])
        await rig.tearDown()
    }

    // MARK: (e) cut, copy, paste

    /// e1: the cut writes a one-use token beside its words; the paste reads
    /// it, and the paragraph comes back as itself.
    func test_e1_cutAndPasteMovesTheParagraph() async throws {
        let rig = try await mount(Self.prose)
        rig.selectWholeParagraph("Bravo", "Charlie")
        rig.cut(); rig.check(["1", "3", "4", "5"])
        let token = try XCTUnwrap(rig.board.string(forType: CutMarker.pasteboardType), "the cut wrote its token")
        XCTAssertFalse(token.contains("Bravo"), "the token carries no words")
        rig.caret(rig.startOf("Echo"))
        rig.paste(); rig.check(["1", "3", "4", "2", "5"], choice: ["1", "3", "4", "↩2", "5"])
        await rig.tearDown()
    }

    /// The same paste from a board no cut of this editor wrote (another
    /// app's words) is a copy: a new paragraph, not a fallback.
    func test_e1n_aPasteWithNoTokenIsACopy() async throws {
        let rig = try await mount(Self.prose)
        rig.selectWholeParagraph("Bravo", "Charlie")
        rig.cut(); rig.check(["1", "3", "4", "5"])
        let words = try XCTUnwrap(rig.board.string(forType: .string))
        rig.board.clearContents()
        rig.board.setString(words, forType: .string)
        rig.caret(rig.startOf("Echo"))
        rig.paste(); rig.check(["1", "3", "4", "new", "5"])
        await rig.tearDown()
    }

    func test_e2_cutTypeElsewhereThenPaste() async throws {
        let rig = try await mount(Self.prose)
        rig.selectWholeParagraph("Bravo", "Charlie")
        rig.cut(); rig.check(["1", "3", "4", "5"])
        rig.caret(rig.endOf("four"))
        rig.typeChecking(" more", ["1", "3", "4", "5"])
        rig.caret(rig.startOf("Echo"))
        rig.paste(); rig.check(["1", "3", "4", "2", "5"], choice: ["1", "3", "4", "↩2", "5"])
        await rig.tearDown()
    }

    /// e3: the token is used once; the second paste of the same board is a copy.
    func test_e3_pasteTwiceTheSecondIsACopy() async throws {
        let rig = try await mount(Self.prose)
        rig.selectWholeParagraph("Bravo", "Charlie")
        rig.cut(); rig.check(["1", "3", "4", "5"])
        rig.caret(rig.startOf("Echo"))
        rig.paste(); rig.check(["1", "3", "4", "2", "5"], choice: ["1", "3", "4", "↩2", "5"])
        rig.caret(0)
        rig.paste(); rig.check(["new", "1", "3", "4", "2", "5"], choice: ["+", "1", "3", "4", "2", "5"])
        await rig.tearDown()
    }

    /// Cut, ⌘Z of the cut, then the paste with its token: the undo puts the
    /// paragraph back, so the paste is a copy. No id is ever held twice.
    func test_e5_cutUndoneThenPastedLeavesNoDuplicateId() async throws {
        let rig = try await mount(Self.prose)
        rig.selectWholeParagraph("Bravo", "Charlie")
        rig.cut(); rig.check(["1", "3", "4", "5"])
        rig.undoOnce()
        XCTAssertEqual(rig.string, Self.prose)
        XCTAssertEqual(rig.choice, ["1", "↩2", "3", "4", "5"])
        rig.caret(rig.startOf("Echo"))
        rig.paste()
        XCTAssertEqual(Set(rig.ids).count, rig.ids.count, "no id twice: \(rig.labels)")
        XCTAssertEqual(rig.labels.count, 6)
        XCTAssertEqual(rig.labels.filter { $0 == "new" }.count, 1, "the copy alone is new; the return is itself")
        await rig.tearDown()
    }

    /// e4: a copy pasted above its original is the new one.
    func test_e4_aCopyPastedAboveItsOriginalIsNew() async throws {
        let rig = try await mount(Self.prose)
        rig.selectWholeParagraph("Charlie", "Delta")
        rig.copy()
        rig.caret(rig.startOf("Charlie"))
        rig.paste(); rig.check(["1", "2", "new", "3", "4", "5"])
        await rig.tearDown()
    }

    /// A cut through the general pasteboard's menu path (`cut(_:)`) writes
    /// no words of the token: the cut marker type is the variant's.
    func test_theCutMarkerTypeIsTheVariantsOwn() {
        XCTAssertEqual(CutMarker.pasteboardType.rawValue, BuildVariant.cutMarkerPasteboardType)
    }

    // MARK: (f) undo and redo

    func test_f1_undoAParagraphsDeletion() async throws {
        let rig = try await mount(Self.prose)
        rig.selectWholeParagraph("Charlie", "Delta")
        rig.backspace(); rig.check(["1", "2", "4", "5"])
        rig.undoOnce(); rig.check(Self.five, choice: ["1", "2", "↩3", "4", "5"])
        await rig.tearDown()
    }

    /// The redo past a return is chosen: the door's memory still names the
    /// returned id, which kept its own.
    func test_f2_redoAParagraphsDeletion() async throws {
        let rig = try await mount(Self.prose)
        rig.selectWholeParagraph("Charlie", "Delta")
        rig.backspace(); rig.check(["1", "2", "4", "5"])
        rig.undoOnce(); rig.check(Self.five, choice: ["1", "2", "↩3", "4", "5"])
        rig.redoOnce(); rig.check(["1", "2", "4", "5"], choice: ["1", "2", "4", "5"])
        await rig.tearDown()
    }

    func test_f2b_undoRedoUndo() async throws {
        let rig = try await mount(Self.prose)
        rig.selectWholeParagraph("Charlie", "Delta")
        rig.backspace(); rig.check(["1", "2", "4", "5"])
        rig.undoOnce(); rig.check(Self.five, choice: ["1", "2", "↩3", "4", "5"])
        rig.redoOnce(); rig.check(["1", "2", "4", "5"], choice: ["1", "2", "4", "5"])
        rig.undoOnce(); rig.check(Self.five, choice: ["1", "2", "↩3", "4", "5"])
        await rig.tearDown()
    }

    func test_f3_undoASplit() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("Bravo five"))
        rig.returnKey(); rig.returnKey(); rig.check(["1", "2", "new", "3", "4", "5"])
        rig.undoOnce(); rig.check(Self.five)
        rig.undoOnce(); rig.check(Self.five)
        XCTAssertEqual(rig.string, Self.prose)
        await rig.tearDown()
    }

    func test_f4_undoAJoin() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.startOf("Charlie"))
        rig.backspace(); rig.check(["1", "2", "4", "5"])
        rig.undoOnce(); rig.check(Self.five, choice: ["1", "2", "↩3", "4", "5"])
        await rig.tearDown()
    }

    /// f5: typing in two places and a deletion, then ⌘Z to the start. Each
    /// undo is one delivery; the first returns paragraph 2 as itself, and
    /// every one after it is chosen too.
    func test_f5_undoAcrossSeveralGroups() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("four"))
        rig.typeChecking(" abc", Self.five)
        rig.caret(rig.endOf("fourteen"))
        rig.typeChecking(" def", Self.five)
        rig.selectWholeParagraph("Bravo", "Charlie")
        rig.backspace(); rig.check(["1", "3", "4", "5"])
        let before = rig.deliveries.count
        rig.undoOnce()
        XCTAssertEqual(rig.deliveries.count, before + 1, "one undo, one delivery")
        rig.check(Self.five, choice: ["1", "↩2", "3", "4", "5"])
        var undos = 0
        while rig.string != Self.prose, rig.undo.canUndo, undos < 30 {
            let before = rig.deliveries.count
            rig.undoOnce()
            guard rig.deliveries.count > before else { continue }
            XCTAssertEqual(rig.deliveries.count, before + 1, "one undo, one delivery")
            undos += 1
            rig.check(Self.five, "after undo \(undos)")
        }
        XCTAssertGreaterThan(undos, 0, "premise: the typing was undone after the return")
        XCTAssertEqual(rig.string, Self.prose)
        await rig.tearDown()
    }

    /// Typing in two places, then ⌘Z back to the start: each keystroke is
    /// its own group in the test host, and every undo is one delivery
    /// replacing exactly its group's range, chosen.
    func test_f5b_everyTypingUndoIsChosen() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("four"))
        rig.typeChecking(" abc", Self.five)
        rig.caret(rig.endOf("fourteen"))
        rig.returnKey(); rig.returnKey(); rig.check(["1", "2", "3", "4", "new", "5"])
        rig.typeChecking("def", ["1", "2", "3", "4", "new", "5"])
        var undos = 0
        while rig.string != Self.prose, rig.undo.canUndo, undos < 30 {
            let before = rig.deliveries.count
            rig.undoOnce(); undos += 1
            guard rig.deliveries.count > before else { continue }
            XCTAssertEqual(rig.deliveries.count, before + 1, "one undo, one delivery")
            rig.check(rig.string.contains("fourteen\n\n") ? ["1", "2", "3", "4", "new", "5"] : Self.five,
                      "after undo \(undos)")
        }
        XCTAssertEqual(rig.string, Self.prose)
        rig.check(Self.five)
        await rig.tearDown()
    }

    /// f6 — grouped typing: a run AppKit holds as one undo group (the app's
    /// coalesced typing) undoes as ONE delivery replacing the whole run.
    func test_f6_aGroupedTypingRunUndoesAsOneDelivery() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("eight."))
        let atStart = rig.deliveries.count
        rig.event {
            for c in " and more" { rig.textView.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            rig.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            rig.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            for c in "Tail." { rig.textView.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        }
        XCTAssertEqual(rig.deliveries.count, atStart + 16)
        rig.check(["1", "2", "new", "3", "4", "5"])
        let beforeUndo = rig.deliveries.count
        rig.undoOnce()
        XCTAssertEqual(rig.deliveries.count, beforeUndo + 1, "the run undoes as one delivery")
        XCTAssertEqual(rig.string, Self.prose)
        rig.check(Self.five)
        await rig.tearDown()
    }

    // MARK: (g) drag and drop

    /// g1: a drag-move within the view. The drop is an insertion whose
    /// source range reaches no delegate call, so it falls back
    /// `.unsupportedAct`, never guessed; AppKit deletes the source later, at
    /// the session's end (`test_g1s_…`).
    func test_g1_aDragMoveWithinTheViewFallsBack() async throws {
        let rig = try await mount(Self.prose)
        try drop(rig, mask: [.move, .copy, .generic])
        rig.check(["1", "2", "3", "4", "new", "5"], fallbacks: ["unsupportedAct": 1], chosen: false)
        await rig.tearDown()
    }

    /// g1s: the same move's source half. AppKit deletes the dragged range
    /// when the session ends (`-[NSTextView draggingSession:endedAtPoint:
    /// operation:]` → `_NSDoUserDeleteForCharRange`, a user delete through
    /// the delegate); under a drop from this view it falls back too, never
    /// an exact deletion of paragraph 2's id. The session's end disarms it:
    /// the next ordinary edit is chosen.
    func test_g1s_theSourceHalfOfAMoveWithinTheViewFallsBackAtTheSessionsEnd() async throws {
        let rig = try await mount(Self.prose)
        try drop(rig, mask: [.move, .copy, .generic])
        rig.check(["1", "2", "3", "4", "new", "5"], fallbacks: ["unsupportedAct": 1], chosen: false)
        let source = rig.range(of: "Bravo five six seven eight.\n\n")
        endDragSession(rig, operation: .move, deleting: source)
        XCTAssertEqual(rig.string.components(separatedBy: "Bravo").count, 2, "the source is gone, the drop stays")
        XCTAssertEqual(rig.fallbacks, ["unsupportedAct": 2], "the source deletion fell back too")
        XCTAssertNil(rig.document.lastIdentityOutcome)
        rig.caret(rig.endOf("Alpha"))
        rig.type("x")
        XCTAssertEqual(rig.fallbacks, ["unsupportedAct": 2], "disarmed: the next edit is chosen")
        XCTAssertNotNil(rig.document.lastIdentityOutcome)
        await rig.tearDown()
    }

    /// A drag from this view dropped elsewhere with a move: there is no drop
    /// here, so the source deletion is the paragraph leaving this page, an
    /// exact deletion; and a cancelled drag deletes nothing. Neither leaves
    /// anything armed.
    func test_g1e_aMoveDroppedElsewhereOrACancelledDragArmsNothing() async throws {
        let rig = try await mount(Self.prose)
        endDragSession(rig, operation: [], deleting: nil)   // cancelled
        let source = rig.range(of: "Bravo five six seven eight.\n\n")
        endDragSession(rig, operation: .move, deleting: source)   // dropped in another window
        rig.check(["1", "3", "4", "5"])
        rig.caret(rig.endOf("Alpha"))
        rig.type("x")
        rig.check(["1", "3", "4", "5"])
        await rig.tearDown()
    }

    /// AppKit reaches the view's own end-of-session handler: the selector is
    /// overridden at the Objective-C level.
    func test_theDragSessionsEndReachesTheViewsOwnHandler() {
        let sel = NSSelectorFromString("draggingSession:endedAtPoint:operation:")
        XCTAssertTrue(MaughamTextView.instancesRespond(to: sel))
        XCTAssertNotEqual(class_getMethodImplementation(MaughamTextView.self, sel),
                          class_getMethodImplementation(NSTextView.self, sel))
    }

    /// Ends a drag session the view started, as AppKit's
    /// `draggingSession:endedAtPoint:operation:` does: with a move, the
    /// source range is deleted as `_NSDoUserDeleteForCharRange` deletes it
    /// (the delegate asked, the storage edited, `didChangeText`). The test
    /// host has no drag session, so AppKit's own deletion stands in.
    private func endDragSession(_ rig: EditIdentityRig, operation: NSDragOperation, deleting source: NSRange?) {
        rig.event {
            rig.textView.draggingSessionEnded(operation: operation) {
                guard let source, operation.contains(.move) else { return }
                guard rig.textView.shouldChangeText(in: source, replacementString: "") else { return }
                rig.textView.textStorage?.replaceCharacters(in: source, with: "")
                rig.textView.didChangeText()
            }
        }
    }

    /// g2: a copy-only drag within the view is a paste of a copy.
    func test_g2_aCopyOnlyDragIsACopy() async throws {
        let rig = try await mount(Self.prose)
        try drop(rig, mask: [.copy])
        rig.check(["1", "2", "3", "4", "new", "5"])
        await rig.tearDown()
    }

    /// Drags paragraph 2 from `source` (this view, by default) to the start
    /// of "Echo" in `rig`.
    private func drop(_ rig: EditIdentityRig, mask: NSDragOperation, from source: EditIdentityRig? = nil) throws {
        let source = source ?? rig
        source.selectWholeParagraph("Bravo", "Charlie")
        let board = NSPasteboard(name: .init("edit-identity-drag-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.declareTypes(source.textView.writablePasteboardTypes, owner: nil)
        _ = source.textView.writeSelection(to: board, types: source.textView.writablePasteboardTypes)
        let target = rig.startOf("Echo")
        let lm = try XCTUnwrap(rig.textView.layoutManager), tc = try XCTUnwrap(rig.textView.textContainer)
        lm.ensureLayout(for: tc)
        var rect = lm.boundingRect(forGlyphRange: NSRange(location: lm.glyphIndexForCharacter(at: target), length: 1),
                                   in: tc)
        rect.origin.x += rig.textView.textContainerOrigin.x
        rect.origin.y += rig.textView.textContainerOrigin.y
        let point = rig.textView.convert(NSPoint(x: rect.minX + 1, y: rect.midY), to: nil)
        let info = EditIdentityDraggingInfo(source: source.textView, pasteboard: board, location: point,
                                            window: rig.window, mask: mask)
        rig.event {
            _ = rig.textView.draggingEntered(info)
            _ = rig.textView.draggingUpdated(info)
            _ = rig.textView.prepareForDragOperation(info)
            _ = rig.textView.performDragOperation(info)
            rig.textView.concludeDragOperation(info)
        }
    }

    // MARK: (l) two views on one document

    /// l1: two windows on one project hold one `Document` and two text
    /// views. A move dragged from view A to view B is a move within this
    /// document: B's drop falls back, and A's session end, which deletes
    /// the source, falls back too, never an exact deletion of paragraph 2's
    /// id. Then both are disarmed.
    func test_l1_aMoveDraggedToAnotherViewOfTheSameDocumentFallsBackAtBothHalves() async throws {
        let a = try await mount(Self.prose)
        let b = try a.mountSecondView()
        try drop(b, mask: [.move, .copy, .generic], from: a)
        b.check(["1", "2", "3", "4", "new", "5"], fallbacks: ["unsupportedAct": 1], chosen: false)
        a.showTheDocument()
        endDragSession(a, operation: .move, deleting: a.range(of: "Bravo five six seven eight.\n\n"))
        XCTAssertEqual(a.string.components(separatedBy: "Bravo").count, 2, "the source is gone, the drop stays")
        XCTAssertEqual(a.fallbacks, ["unsupportedAct": 2], "the source deletion fell back too")
        XCTAssertNil(a.document.lastIdentityOutcome)
        a.trace.append("after the move: \(a.labels)")
        a.caret(a.endOf("Alpha"))
        a.type("x")
        XCTAssertEqual(a.fallbacks, ["unsupportedAct": 2], "disarmed: the next edit is chosen")
        XCTAssertNotNil(a.document.lastIdentityOutcome)
        await b.tearDown()
        await a.tearDown()
    }

    /// l1d: the same drag dropped in a view of ANOTHER document is a copy
    /// there and the paragraph leaving this page here: both exact.
    func test_l1d_aMoveDroppedInAnotherDocumentStaysExact() async throws {
        let a = try await mount(Self.prose)
        let other = try await mount(Self.prose)
        try drop(other, mask: [.move, .copy, .generic], from: a)
        other.check(["1", "2", "3", "4", "new", "5"])
        endDragSession(a, operation: .move, deleting: a.range(of: "Bravo five six seven eight.\n\n"))
        a.check(["1", "3", "4", "5"])
        await other.tearDown()
        await a.tearDown()
    }

    /// l2: A types, B types, A undoes. In the app the other view's undo
    /// stack does not survive the first view's delivery: `updateNSView`
    /// brings the text with `applyExternalText`, which clears that view's
    /// stack (kept only on the one-shot undo-coherent apply), and A's ⌘Z
    /// has nothing to undo. Where a stack is kept, A's undo still reaches
    /// the door after B's reports: it is never judged against B's record
    /// (which here it would match, range for range), and falls back counted.
    func test_l2_anUndoInOneViewIsNeverJudgedAgainstTheOtherViewsStack() async throws {
        let a = try await mount(Self.prose)
        let b = try a.mountSecondView()
        let k = a.endOf("Alpha")
        a.caret(k); a.type("x"); a.check(Self.five)
        b.showTheDocument()
        XCTAssertFalse(b.undo.canUndo, "the apply cleared B's stack")
        b.caret(k); b.type("y"); b.check(Self.five)
        a.showTheDocument()
        XCTAssertFalse(a.undo.canUndo, "the apply cleared A's stack: its ⌘Z undoes nothing")
        XCTAssertTrue(b.undo.canUndo)

        // A stack kept across B's delivery: A's undo of its "x" replays
        // against B's text, removing the character at k, which is B's "y".
        let undone = (a.document.displayText as NSString).replacingCharacters(
            in: NSRange(location: k, length: 1), with: "")
        a.document.recordCommittedEdit(CommittedEdit(range: k..<(k + 1), replacement: "", act: .undo),
                                       from: a.coordinator.editIdentityReporter)
        a.document.setFullText(undone)
        XCTAssertNil(a.document.lastIdentityOutcome, "never chosen against B's record")
        XCTAssertEqual(a.fallbacks.values.reduce(0, +), 1, "counted: \(a.fallbacks)")
        XCTAssertEqual(a.labels, Self.five)
        await b.tearDown()
        await a.tearDown()
    }

    /// l2a: a view that does not hold the stack abandoning its delivery
    /// (its buffer replaced) drops nothing of the view that does: its own
    /// edits went when the other view took the stack.
    func test_l2a_anotherViewsAbandonDropsNothingOfThisViewsEdits() async throws {
        let a = try await mount(Self.prose)
        let b = try a.mountSecondView()
        let k = a.endOf("Alpha")
        let typed = (a.document.displayText as NSString).replacingCharacters(
            in: NSRange(location: k, length: 0), with: "x")
        a.document.recordCommittedEdit(CommittedEdit(range: k..<k, replacement: "x", act: .typing),
                                       from: a.coordinator.editIdentityReporter)
        a.document.noteEditIdentity(.undeliveredEditsAbandoned, from: b.coordinator.editIdentityReporter)
        a.document.setFullText(typed)
        XCTAssertNotNil(a.document.lastIdentityOutcome, "A's edit was still there to choose from")
        XCTAssertEqual(a.fallbacks, [:])
        await b.tearDown()
        await a.tearDown()
    }

    /// l3: a cut in one window pasted in the other is a move. The same
    /// writer, the same document, one pasteboard; the token proves this
    /// paste is that cut's words, and the door keeps cut markers when the
    /// reporting view changes (only one view's undo, redo, burst and held
    /// line are dropped).
    func test_l3_aCutInOneViewPastedInTheOtherIsAMove() async throws {
        let a = try await mount(Self.prose)
        let b = try a.mountSecondView()
        a.selectWholeParagraph("Bravo", "Charlie")
        a.cut(); a.check(["1", "3", "4", "5"])
        b.showTheDocument()
        b.caret(b.startOf("Echo"))
        b.paste(); b.check(["1", "3", "4", "2", "5"], choice: ["1", "3", "4", "↩2", "5"])
        await b.tearDown()
        await a.tearDown()
    }

    /// l4: A starts a typing run, B edits elsewhere at equal length, A
    /// continues. B's report drops A's burst (one view's stack at a time),
    /// and B's delivery reaches A by `applyExternalText`, which ends A's
    /// run: A's next keystroke starts a new one over the text as it now is,
    /// so no burst noted before B's edit is ever used. **Owed to plan 2**:
    /// the upper half keeps the id here, where one view (m1–m6, l4c) gives
    /// it to the old words; two windows on one document typing into each
    /// other is the one broken run plan 1 does not carry.
    func test_l4_aTypingRunDoesNotContinueAcrossTheOtherViewsEdit() async throws {
        let a = try await mount(Self.prose)
        let b = try a.mountSecondView()
        a.caret(a.startOf("Charlie"))
        a.typeChecking("Ins", Self.five)
        b.showTheDocument()
        b.select(NSRange(location: b.startOf("five"), length: 1))
        b.type("g"); b.check(Self.five)
        a.showTheDocument()
        let started = a.trace.filter { $0 == "note typingRunStarted" }.count
        a.typeChecking("erted.", Self.five)
        XCTAssertEqual(a.trace.filter { $0 == "note typingRunStarted" }.count, started + 1,
                       "A's run started again after B's edit")
        a.returnKey(); a.check(Self.five)
        // Only "erted." is in the new run, so the upper half keeps the id:
        // today's behaviour, owed to plan 2 (l4c, one view, gives it to
        // Charlie's words).
        a.returnKey(); a.check(["1", "2", "3", "new", "4", "5"])
        await b.tearDown()
        await a.tearDown()
    }

    /// l4c (control for l4): one view, a run broken by an edit that is not
    /// typing (a word cut and pasted back elsewhere). Since I2 the burst
    /// outlives the break, so `Insert` and `erted.` both count as typed and
    /// the typed line splits off as new; Charlie keeps its id. (Before I2:
    /// `["1", "2", "3", "new", "4", "5"]`, the upper half keeping it.)
    func test_l4c_aBrokenRunInOneViewSplitsTheSameWay() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.startOf("Charlie"))
        rig.typeChecking("Ins", Self.five)
        let back = rig.textView.selectedRange().location
        rig.select(rig.range(of: "one"))
        rig.cut(); rig.paste(); rig.check(Self.five)
        rig.caret(back)
        rig.typeChecking("erted.", Self.five)
        rig.returnKey(); rig.check(Self.five)
        rig.returnKey(); rig.check(["1", "2", "new", "3", "4", "5"])
        await rig.tearDown()
    }

    // MARK: (m) a new line typed above a paragraph, the typing broken
    // (whole-branch review I2)

    /// A comment on Charlie, then `act` breaks the typing of a new line at
    /// Charlie's start, then Return twice: Charlie's id, and the comment,
    /// stay on Charlie's words; the typed line is the new paragraph.
    private func typedLineAboveCharlie(_ act: (EditIdentityRig) async throws -> Void) async throws {
        let rig = try await mount(Self.prose)
        let charlie = rig.initialIds[2]
        let note = try await rig.document.addAnnotation(kind: .comment, paragraphId: charlie, body: "on Charlie")
        rig.caret(rig.startOf("Charlie"))
        try await act(rig)
        rig.caret(rig.startOf("Charlie"))
        rig.returnKey(); rig.check(Self.five)
        rig.returnKey(); rig.check(["1", "2", "new", "3", "4", "5"])
        let comment = try XCTUnwrap(rig.document.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == note })
        XCTAssertEqual(comment.paragraphId, charlie, "the comment stays on Charlie")
        XCTAssertEqual(rig.document.paragraphs[charlie].map(Deriver.visibleText), "Charlie nine ten eleven twelve.",
                       "Charlie's id is on Charlie's words")
        await rig.tearDown()
    }

    /// m1: a typo fixed by arrowing back mid-line.
    func test_m1_aTypoFixedByArrowingBackMidLine() async throws {
        try await typedLineAboveCharlie { rig in
            rig.typeChecking("A new lien", Self.five)
            rig.caret(rig.startOf("Charlie") - 2)
            rig.backspace(); rig.check(Self.five)
            rig.typeChecking("i", Self.five)
            rig.caret(rig.startOf("Charlie"))
            rig.typeChecking(" here.", Self.five)
        }
    }

    /// m2: a paste inside the new line (a word copied from Delta).
    func test_m2_aPasteInsideTheNewLine() async throws {
        try await typedLineAboveCharlie { rig in
            rig.typeChecking("A new ", Self.five)
            let back = rig.textView.selectedRange().location
            rig.select(rig.range(of: "thirteen"))
            rig.copy()
            rig.caret(back)
            rig.paste(); rig.check(Self.five)
            rig.typeChecking(" line.", Self.five)
        }
    }

    /// m3: a click away (into Echo) and back.
    func test_m3_aClickAwayAndBack() async throws {
        try await typedLineAboveCharlie { rig in
            rig.typeChecking("A new", Self.five)
            let back = rig.textView.selectedRange().location
            rig.caret(rig.endOf("sixteen."))
            rig.caret(back)
            rig.typeChecking(" line.", Self.five)
        }
    }

    /// m3b: a click away with typing there, then back.
    func test_m3b_aClickAwayTypingElsewhereAndBack() async throws {
        try await typedLineAboveCharlie { rig in
            rig.typeChecking("A new", Self.five)
            rig.caret(rig.endOf("sixteen."))
            rig.typeChecking(" More.", Self.five)
            rig.caret(rig.startOf("Charlie"))
            rig.typeChecking(" line.", Self.five)
        }
    }

    /// m4: undo and redo of part of the new line, then typing on.
    func test_m4_undoAndRedoOfPartOfTheNewLine() async throws {
        try await typedLineAboveCharlie { rig in
            rig.typeChecking("A new line", Self.five)
            rig.undoOnce(); rig.check(Self.five)
            rig.undoOnce(); rig.check(Self.five)
            rig.redoOnce(); rig.check(Self.five)
            rig.caret(rig.startOf("Charlie"))
            rig.typeChecking("e.", Self.five)
        }
    }

    /// m5: the buffer is written mid-line (the burst timer, ⌘S, a compiler
    /// check): the writer cannot see it, so it changes nothing.
    func test_m5_aFlushMidLine() async throws {
        try await typedLineAboveCharlie { rig in
            rig.typeChecking("A new", Self.five)
            try await rig.document.flushBurstNow()
            rig.typeChecking(" line.", Self.five)
        }
    }

    /// m6: another device's edit to Echo merges in mid-line; the merged text
    /// reaches the editor as SwiftUI brings it (`applyExternalText`).
    func test_m6_anotherDevicesEditMergesInMidLine() async throws {
        try await typedLineAboveCharlie { rig in
            rig.typeChecking("A new", Self.five)
            let echo = rig.initialIds[4]
            let op = Op(opId: ULID.generate(), docId: rig.document.docId, at: Date(), device: "mac-b",
                        session: "s", kind: .typingBurst,
                        changes: [.init(paragraphId: echo, prior: "Echo fifteen sixteen.",
                                        next: "Echo fifteen sixteen, from B.")],
                        sequence: nil, provenance: nil)
            try await OpLogStore(projectURL: rig.document.opStore.projectURL).append(op)
            try await rig.document.handleExternalLogChange()
            rig.showTheDocument()
            XCTAssertTrue(rig.string.contains("from B."), "premise: B's edit merged")
            rig.caret(rig.startOf("Charlie"))
            rig.typeChecking(" line.", Self.five)
        }
    }

    /// m7: a paragraph typed earlier in the session, then, after a click
    /// away and back, a line typed at its start and split off. The burst
    /// outlives both runs, so the earlier paragraph's characters are typed
    /// too; the older run is its words (`Memory.Burst.ages`), and its id
    /// and comment stay on them.
    func test_m7_aLineTypedAboveAParagraphTypedEarlierInTheSession() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("sixteen."))
        rig.returnKey(); rig.returnKey()
        rig.typeChecking("Foxtrot words.", ["1", "2", "3", "4", "5", "new"])
        let foxtrot = try XCTUnwrap(rig.ids.last)
        let note = try await rig.document.addAnnotation(kind: .comment, paragraphId: foxtrot, body: "on Foxtrot")
        rig.caret(rig.startOf("Alpha"))
        rig.caret(rig.startOf("Foxtrot"))
        rig.typeChecking("Above.", ["1", "2", "3", "4", "5", "new"])
        rig.returnKey(); rig.returnKey()
        XCTAssertEqual(rig.ids.last, foxtrot, "Foxtrot keeps its id")
        XCTAssertEqual(rig.ids.count, 7)
        XCTAssertFalse(rig.initialIds.contains(rig.ids[5]), "the typed line is new")
        XCTAssertNotEqual(rig.ids[5], foxtrot)
        let comment = try XCTUnwrap(rig.document.annotations(filter: AnnotationFilter(statuses: nil)).first { $0.id == note })
        XCTAssertEqual(comment.paragraphId, foxtrot, "the comment stays on Foxtrot")
        XCTAssertEqual(rig.document.paragraphs[foxtrot].map(Deriver.visibleText), "Foxtrot words.")
        XCTAssertEqual(rig.fallbacks, [:])
        await rig.tearDown()
    }

    // MARK: (h) find and replace

    func test_h1m_replaceAllReportsEachRange() async throws {
        let rig = try await mount(Self.replaceText)
        rig.finderReplace(rig.ranges(of: "The"), with: "A")
        XCTAssertEqual(rig.string, ["A cat sat.", "A dog ran.", "A bird flew.", "A end."].joined(separator: "\n\n"))
        rig.check(["1", "2", "3", "4"])
        await rig.tearDown()
    }

    /// Replace All undone: AppKit's undo of a multi-range change, one
    /// covering delivery.
    func test_h1u_replaceAllUndoneIsOneDelivery() async throws {
        let rig = try await mount(Self.replaceText)
        rig.finderReplace(rig.ranges(of: "The"), with: "A")
        rig.check(["1", "2", "3", "4"])
        let before = rig.deliveries.count
        rig.undoOnce()
        XCTAssertEqual(rig.deliveries.count, before + 1)
        XCTAssertEqual(rig.string, Self.replaceText)
        rig.check(["1", "2", "3", "4"])
        await rig.tearDown()
    }

    func test_h2_replaceOne() async throws {
        let rig = try await mount(Self.replaceText)
        rig.finderReplace([rig.range(of: "The", occurrence: 2)], with: "A")
        rig.check(["1", "2", "3", "4"])
        await rig.tearDown()
    }

    // MARK: (i) composition and smart typography

    /// Review Focus 1 (spike i1–i3): a composition's marked-text proposals
    /// reach no delivery until its commit, and ride into the one that
    /// carries them; a cancelled one rides into the next keystroke's.
    func test_compositionCommitComposesItsProposals() async throws {
        // i1: inside a paragraph
        do {
            let rig = try await mount(Self.prose)
            rig.caret(rig.endOf("Bravo"))
            let before = rig.deliveries.count
            rig.event {
                rig.textView.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0),
                                           replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            XCTAssertEqual(rig.document.displayText, Self.prose, "no delivery while the text is marked")
            rig.event { rig.textView.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0)) }
            XCTAssertEqual(rig.deliveries.count, before + 1, "the commit is the one delivery, carrying the mark's edits")
            XCTAssertTrue(rig.string.contains("Bravoé"))
            rig.check(Self.five, "i1")
            await rig.tearDown()
        }
        // i2: on an empty line between paragraphs
        do {
            let rig = try await mount(Self.prose)
            rig.caret(rig.endOf("eight."))
            rig.returnKey(); rig.returnKey(); rig.check(Self.five)
            rig.event {
                rig.textView.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0),
                                           replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            rig.event { rig.textView.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0)) }
            rig.check(["1", "2", "new", "3", "4", "5"], "i2")
            await rig.tearDown()
        }
        // i3: cancelled, then a keystroke
        do {
            let rig = try await mount(Self.prose)
            rig.caret(rig.endOf("Bravo"))
            rig.event {
                rig.textView.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0),
                                           replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            rig.event {
                rig.textView.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                           replacementRange: NSRange(location: NSNotFound, length: 0))
                rig.textView.unmarkText()
            }
            rig.type("x")
            XCTAssertTrue(rig.string.contains("Bravox"))
            rig.check(Self.five, "i3")
            await rig.tearDown()
        }
    }

    /// i4 (RULING-18's case): the straight quote is refused and the curled one
    /// inserted by a nested edit; only the committed one is reported.
    func test_i4_smartQuotesReportTheCommittedEditOnly() async throws {
        let text = ["Alpha one two three four.", "Go.", "Charlie nine ten eleven twelve."].joined(separator: "\n\n")
        let rig = try await mount(text)
        rig.caret(rig.startOf("Go."))
        rig.type("\""); rig.check(["1", "2", "3"])
        rig.caret(rig.endOf("Go."))
        rig.type("\""); rig.check(["1", "2", "3"])
        XCTAssertTrue(rig.string.contains("\u{201C}Go.\u{201D}"), "the quotes curled: \(rig.string)")
        await rig.tearDown()
    }

    func test_i5_smartTypographyInANewParagraph() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("eight."))
        rig.returnKey(); rig.returnKey()
        rig.type("\""); rig.check(["1", "2", "new", "3", "4", "5"])
        rig.typeChecking("Go...\" --", ["1", "2", "new", "3", "4", "5"])
        await rig.tearDown()
    }

    // MARK: (j) the coordinator's own edits

    func test_j1_aCommandEditMidParagraph() async throws {
        let rig = try await mount(Self.prose)
        let at = rig.endOf("Bravo")
        rig.event {
            rig.coordinator.applyCommandEdit(replacing: NSRange(location: at, length: 0), with: " [@smith2020]",
                                             selecting: NSRange(location: at + 13, length: 0), actionName: "Insert")
        }
        rig.check(Self.five)
        await rig.tearDown()
    }

    func test_j1b_aCommandEditInsertsAParagraph() async throws {
        let rig = try await mount(Self.prose)
        let at = rig.endOf("eight.")
        rig.event {
            rig.coordinator.applyCommandEdit(replacing: NSRange(location: at, length: 0),
                                             with: "\n\n![A cat](figures/cat.png){#fig:cat}",
                                             selecting: NSRange(location: at, length: 0), actionName: "Insert Figure")
        }
        rig.check(["1", "2", "new", "3", "4", "5"])
        await rig.tearDown()
    }

    func test_j2_theTabCycleRewritesALine() async throws {
        let rig = try await mount(Self.screenplay, screenplay: true)
        rig.caret(rig.endOf("at the sink."))
        let before = rig.string
        rig.command(#selector(NSResponder.insertTab(_:)))
        XCTAssertNotEqual(rig.string, before, "the Tab cycle rewrote the line")
        rig.check(Self.six)
        await rig.tearDown()
    }

    // MARK: (k) speed

    func test_k1_fifteenKeystrokesBackToBack() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("twelve."))
        let before = rig.deliveries.count
        rig.type(" quick brown fox")
        XCTAssertEqual(rig.deliveries.count, before + 16)
        rig.check(Self.five)
        await rig.tearDown()
    }

    // MARK: - What reports nothing

    /// `applyExternalText` reports nothing; the document reseeds the door
    /// before the next delivery, so the next keystroke is chosen against the
    /// page as it now stands (the spike's j3b, which fell back without it).
    func test_applyExternalTextReseedsBeforeTheNextDelivery() async throws {
        let rig = try await mount(Self.prose)
        let before = rig.deliveries.count
        // The document changes the page (as a merge or the checkbox toggle
        // would) and the editor is shown it.
        rig.document.setParagraph(id: rig.initialIds[3], text: "Delta! thirteen fourteen.")
        rig.coordinator.applyExternalText(rig.document.displayText, preserveUndoStack: false)
        XCTAssertTrue(rig.string.contains("Delta!"))
        XCTAssertEqual(rig.deliveries.count, before, "the external apply delivers nothing")
        XCTAssertTrue(rig.document._recordedEdits.isEmpty, "and reports nothing")
        rig.caret(rig.endOf("Bravo"))
        rig.type("x")
        rig.check(Self.five, "the keystroke after it is chosen")
        await rig.tearDown()
    }

    /// **A burst noted, then an equal-length change outside the door to
    /// the paragraph holding the typed run**: the render reseeds the memory
    /// and the run, in a paragraph the change touched, is not carried
    /// (`Memory.reseed(_:carryingTypedRunsFrom:…)`), so the next delivery's
    /// split does not read the stale burst. With it, `Inserted.` would
    /// count as typed and split off as the new paragraph (b4's answer);
    /// without it the stated convention holds, and the leading half keeps.
    /// Driven through the Document's own door, as the editor drives it.
    /// (Before I2 any outside change dropped the burst; this pins the half
    /// of that guarantee the carry keeps.)
    func test_aBurstNotedBeforeAnEqualLengthOutsideChangeIsNotUsed() async throws {
        let rig = try await mount(Self.prose)
        let document = rig.document
        let at = try notedBurstAtCharlie(rig)
        // Charlie's own paragraph changes outside the door, keeping the
        // page's length, the paragraph count and the window the choice
        // re-split (2–4), so nothing but the reseed can tell the memory it
        // is stale.
        let length = (document.displayText as NSString).length
        document.setParagraph(id: rig.initialIds[2], text: "Inserted.Charlie nine ten eleven twelvf.")
        XCTAssertEqual((document.displayText as NSString).length, length)
        XCTAssertTrue(document._identityMemory.isBlank, "the render reseeded the memory, carrying no run")
        returnTwiceAfterInserted(rig, at: at)
        XCTAssertEqual(rig.choice, ["1", "2", "3", "+", "4", "5"], "the leading half keeps: no stale burst")
        XCTAssertEqual(rig.fallbacks, [:])
        await rig.tearDown()
    }

    /// The control (I2): the same, the outside change in another paragraph
    /// (Echo). The run's paragraph stands word for word, so the run is
    /// carried to its place and `Inserted.` splits off as new (b4's answer).
    func test_aBurstNotedBeforeAnOutsideChangeElsewhereIsCarried() async throws {
        let rig = try await mount(Self.prose)
        let document = rig.document
        let at = try notedBurstAtCharlie(rig)
        document.setParagraph(id: rig.initialIds[4], text: "Echo fifteen sixteen, longer now.")
        XCTAssertTrue(document._identityMemory.hasBurst, "the run is carried")
        returnTwiceAfterInserted(rig, at: at)
        XCTAssertEqual(rig.choice, ["1", "2", "+", "3", "4", "5"], "the typed line is new")
        XCTAssertEqual(rig.fallbacks, [:])
        await rig.tearDown()
    }

    /// The editor's typing run, through the door: `Inserted.` typed at
    /// Charlie's start. Returns where it was typed.
    private func notedBurstAtCharlie(_ rig: EditIdentityRig) throws -> Int {
        let document = rig.document
        XCTAssertTrue(document._identityMemory.isBlank)
        document.noteEditIdentity(.typingRunStarted)
        let at = (document.displayText as NSString).range(of: "Charlie").location
        document.recordCommittedEdit(CommittedEdit(range: at..<at, replacement: "Inserted.", act: .typing))
        document.setFullText((document.displayText as NSString).replacingCharacters(
            in: NSRange(location: at, length: 0), with: "Inserted."))
        XCTAssertEqual(rig.choice, Self.five)
        XCTAssertFalse(document._identityMemory.isBlank, "the burst and the choice are held")
        return at
    }

    /// The next delivery: Return twice after `Inserted.`.
    private func returnTwiceAfterInserted(_ rig: EditIdentityRig, at: Int) {
        let document = rig.document
        let split = at + 9
        document.recordCommittedEdit(CommittedEdit(range: split..<split, replacement: "\n", act: .typing))
        document.recordCommittedEdit(CommittedEdit(range: split + 1..<split + 1, replacement: "\n", act: .typing))
        document.setFullText((document.displayText as NSString).replacingCharacters(
            in: NSRange(location: split, length: 0), with: "\n\n"))
    }

    /// Review Focus 2: an external apply that keeps the undo stack leaves a
    /// ⌘Z whose inverse lands on a page no delivery produced; the door says
    /// so (`.staleBaseline`) and the words decide.
    func test_undoAfterAnExternalApplyFallsBack() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("Bravo"))
        rig.typeChecking("xyz", Self.five)
        // The document changes paragraph 4 outside the editor, which is shown
        // it keeping the writer's ⌘Z.
        rig.document.setParagraph(id: rig.initialIds[3], text: "Delta! thirteen fourteen.")
        rig.coordinator.applyExternalText(rig.document.displayText, preserveUndoStack: true)
        XCTAssertTrue(rig.string.contains("Delta!"))
        let before = rig.deliveries.count
        rig.undoOnce()
        XCTAssertEqual(rig.deliveries.count, before + 1)
        rig.check(Self.five, fallbacks: ["staleBaseline": 1], chosen: false)
        await rig.tearDown()
    }

    /// A surface no host wired reports nothing: its deliveries are the
    /// matcher's, counted `.noReport`.
    func test_anUnwiredSurfaceReportsNothing() async throws {
        let rig = try await EditIdentityRig.mount(Self.prose, wired: false)
        rig.caret(rig.endOf("Bravo"))
        rig.type("x")
        XCTAssertTrue(rig.document._recordedEdits.isEmpty)
        rig.check(Self.five, fallbacks: ["noReport": 1], chosen: false)
        await rig.tearDown()
    }

    /// A refused edit (review's read-only membrane) records nothing.
    func test_aRefusedEditRecordsNothing() async throws {
        let rig = try await mount(Self.prose)
        rig.coordinator.setReviewMode(true)
        rig.caret(rig.endOf("Bravo"))
        let before = rig.deliveries.count
        rig.type("x")
        rig.backspace()
        rig.event { rig.textView.paste(from: rig.board) }
        XCTAssertEqual(rig.deliveries.count, before)
        XCTAssertEqual(rig.string, Self.prose)
        XCTAssertTrue(rig.document._recordedEdits.isEmpty)
        XCTAssertEqual(rig.fallbacks, [:])
        rig.coordinator.setReviewMode(false)
        rig.type("y")
        rig.check(Self.five, "the next edit after it is chosen")
        await rig.tearDown()
    }

    // MARK: - The undo-group boundary

    /// The boundary is read off the undo manager: a caret jump mid-run, a
    /// paste and Return each start AppKit's next group, and each undo
    /// replaces exactly its own group's range (one delivery, chosen).
    func test_theUndoBoundaryFollowsAppKitsGroups() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("Bravo"))
        rig.event {   // one run, coalesced into one group
            for c in "abc" { rig.textView.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        }
        rig.caret(rig.endOf("Delta"))   // a caret jump mid-run
        rig.event {
            for c in "de" { rig.textView.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        }
        rig.returnKey()
        rig.board.clearContents(); rig.board.setString("pasted", forType: .string)
        rig.paste()
        rig.check(Self.five)
        // ⌘Z back to the start. Each undo that changes the page is one
        // delivery, chosen; an undo of a group with no text in it (the
        // caret's) delivers nothing.
        var delivering = 0, undos = 0
        while rig.string != Self.prose, rig.undo.canUndo, undos < 12 {
            let before = rig.deliveries.count
            rig.undoOnce(); undos += 1
            guard rig.deliveries.count > before else { continue }
            delivering += 1
            XCTAssertEqual(rig.deliveries.count, before + 1, "undo \(undos) is one delivery")
            rig.check(Self.five, "after undo \(undos)")
        }
        XCTAssertEqual(rig.string, Self.prose)
        XCTAssertEqual(delivering, 4, "paste, Return, de and abc each undo as one step")
        await rig.tearDown()
    }

    /// A run interrupted by the autosave and the op log's burst flush: they
    /// change nothing the door holds, so the undo after them is chosen.
    func test_aRunInterruptedByAutosaveStillUndoesExactly() async throws {
        let rig = try await mount(Self.prose)
        rig.caret(rig.endOf("eight."))
        rig.returnKey(); rig.returnKey()
        rig.typeChecking("New", ["1", "2", "new", "3", "4", "5"])
        try await rig.document.flushBurstNow()
        try await rig.documentStore.flushPendingSave()
        rig.typeChecking(" words", ["1", "2", "new", "3", "4", "5"])
        while rig.string != Self.prose, rig.undo.canUndo { rig.undoOnce() }
        XCTAssertEqual(rig.string, Self.prose)
        rig.check(Self.five)
        await rig.tearDown()
    }

    // MARK: - Censuses

    /// The binding's two censuses (tripwires 3 and 6) are unchanged by the
    /// door: the setter calls only `mode`, `recordEditorTextWrite`,
    /// `setFullText`, and `EditorHost` declares no new observable.
    func test_theBindingCensusIsUnchanged() throws {
        XCTAssertEqual(TripwireGrepTests.editorBindingSetterCalls, ["mode", "recordEditorTextWrite", "setFullText"])
        let census = TripwireGrepTests()
        try census.test_editorHostDeclaresOneBindingAndNoUnlistedObservable()
        try census.test_theEditorBindingSetterCallsOnlyTheAllowListedFunctions()
    }

    /// Two hosts wire the door, each by name: the manuscript editor's
    /// (`EditorHost.makeSurfaceConfiguration`) and the statement editor's
    /// (`StatementEditorHost.makeSurfaceConfiguration`, plan 1 Task 6), and
    /// no other production file.
    func test_theManuscriptAndStatementEditorsAreTheSurfacesWiredToTheDoor() throws {
        var wiring: [String] = []
        for root in SourceTree.productionRoots {
            for file in try SourceTree.swiftFiles(under: root) {
                let lines = try SourceTree.read(file).components(separatedBy: "\n")
                for line in lines where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
                    && (line.contains("onCommittedEdit: {") || line.contains("onEditIdentityNote: {")) {
                    wiring.append((file as NSString).lastPathComponent)
                }
            }
        }
        XCTAssertEqual(wiring.sorted(), ["EditorHost.swift", "EditorHost.swift",
                                         "StatementEditorHost.swift", "StatementEditorHost.swift"])
        let host = try SourceTree.read("Maugham/Views/EditorHost.swift")
        XCTAssertTrue(host.contains("onCommittedEdit: { doc.recordCommittedEdit($0, from: $1) }"))
        XCTAssertTrue(host.contains("onEditIdentityNote: { doc.noteEditIdentity($0, from: $1) }"))
        XCTAssertTrue(host.contains("editIdentityDocument: ObjectIdentifier(doc)"))
        let statement = try SourceTree.read("Maugham/Views/StatementEditorHost.swift")
        XCTAssertTrue(statement.contains(
            "editIdentityDocumentAtTheCall: { [target] in target.document.map(ObjectIdentifier.init) }"),
            "two windows on one statement are known as one document at a drop")
        XCTAssertTrue(statement.contains(
            "onCommittedEdit: { [target] in target.document?.recordCommittedEdit($0, from: $1) }"))
        XCTAssertTrue(statement.contains(
            "onEditIdentityNote: { [target] in target.document?.noteEditIdentity($0, from: $1) }"))
    }

    /// **The door's memory is touched in one file** (the blank-memory skip
    /// is unforgeable only if every write goes through the door): every
    /// production reference to `Document._identityMemory` is in
    /// `Document+EditIdentity.swift`, but for its declaration in
    /// `Document.swift`. Read over comment- and string-masked code.
    func test_theDoorsMemoryIsTouchedInOneFileOnly() throws {
        var found: [String: Int] = [:]
        for root in SourceTree.productionRoots {
            for file in try SourceTree.swiftFiles(under: root) {
                let masked = String(decoding: try SourceTree.checkedMask(try SourceTree.read(file), path: file),
                                    as: UTF8.self)
                let n = Self.memoryTouches(in: masked)
                if n > 0 { found[file] = n }
            }
        }
        XCTAssertEqual(Set(found.keys), ["Maugham/OpLog/Document+EditIdentity.swift", "Maugham/OpLog/Document.swift"],
                       "the door's memory is read or written outside Document+EditIdentity.swift: \(found)")
        XCTAssertEqual(found["Maugham/OpLog/Document.swift"], 1, "Document.swift only declares it")
    }

    /// The census sees a planted write and not a comment, a string or a
    /// longer name.
    func test_theMemoryCensusFiresOnAPlantedOffender() {
        let planted = """
        extension Document {
            func offender() { _identityMemory.noteBurstStart(text: displayText) }
            // _identityMemory.reseed([])
            let note = "_identityMemory"
            var _identityMemoryShadow: Int { 0 }
        }
        """
        let masked = String(decoding: SourceTree.mask(planted), as: UTF8.self)
        XCTAssertEqual(Self.memoryTouches(in: masked), 1)
    }

    static let memoryReference = try! NSRegularExpression(pattern: #"\b_identityMemory\b"#)
    static func memoryTouches(in masked: String) -> Int {
        memoryReference.numberOfMatches(in: masked, range: NSRange(masked.startIndex..., in: masked))
    }

    /// **Every storage mutation the editor makes itself is proposed first**
    /// (`shouldChangeText(in:replacementString:)` just above it), so the
    /// delegate reports it; the two that are not are the named whole-buffer
    /// loads the door reseeds after.
    static let unproposedStorageWrites: [String: String] = [
        "EditorCoordinator.swift: textView.string = text":
            "applyExternalText: the document's own page, which reseeds the door",
        "EditorSurface.swift: textView.string = text":
            "makeNSView: the page at mount, before any edit",
    ]

    func test_everyStorageMutationInTheEditorIsProposedFirst() throws {
        var found: [String] = []
        for file in try SourceTree.swiftFiles(under: "Maugham/Editor") {
            found += Self.unproposedStorageWrites(in: try SourceTree.read(file),
                                                  file: (file as NSString).lastPathComponent)
        }
        XCTAssertEqual(found.sorted(), Self.unproposedStorageWrites.keys.sorted(),
                       "a storage write in Maugham/Editor that the delegate never sees: propose it with "
                       + "shouldChangeText(in:replacementString:) or it never reaches the identity door")
    }

    /// The census sees a planted unproposed write and not a proposed one.
    func test_theStorageCensusFiresOnAPlantedOffender() {
        let planted = """
        func offender(_ storage: NSTextStorage) {
            storage.replaceCharacters(in: range, with: "x")
        }
        func proposed(_ textView: NSTextView) {
            guard textView.shouldChangeText(in: range, replacementString: s) else { return }
            storage.replaceCharacters(in: range, with: s)
            textView.didChangeText()
        }
        // storage.replaceCharacters(in: range, with: "commented")
        """
        XCTAssertEqual(Self.unproposedStorageWrites(in: planted, file: "Planted.swift"),
                       ["Planted.swift: storage.replaceCharacters(in: range, with: \"x\")"])
    }

    static let storageWritePattern = try! NSRegularExpression(
        pattern: #"replaceCharacters\(in:|\.string = |setAttributedString\(|deleteCharacters\(in:|insert\(NSAttributedString|\.append\(NSAttributedString"#)

    /// The storage writes in `source` with no `shouldChangeText(in:` in the
    /// twelve lines above them, as `"<file>: <line>"`.
    static func unproposedStorageWrites(in source: String, file: String) -> [String] {
        let lines = source.components(separatedBy: "\n")
        var found: [String] = []
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("//"),
                  storageWritePattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            else { continue }
            let above = lines[max(0, i - 12)..<i].filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            if !above.contains(where: { $0.contains("shouldChangeText(in:") }) {
                found.append("\(file): \(trimmed)")
            }
        }
        return found
    }
}

final class EditIdentityDraggingInfo: NSObject, NSDraggingInfo {
    let source: AnyObject
    let pasteboard: NSPasteboard
    let location: NSPoint
    weak var window: NSWindow?
    let mask: NSDragOperation
    init(source: AnyObject, pasteboard: NSPasteboard, location: NSPoint, window: NSWindow, mask: NSDragOperation) {
        self.source = source; self.pasteboard = pasteboard; self.location = location
        self.window = window; self.mask = mask
    }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { mask }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { 4243 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination: Bool = false
    var numberOfValidItemsForDrop: Int = 1
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
