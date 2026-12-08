import AppKit

// Unhosted TextKit 1 text view, private undo manager, uniquely named
// pasteboard. Each step calls an AppKit editing API on synthetic text.
// Positions are UTF-16. For every storage event, (location, length) addresses
// the document immediately before that event. Events in one step are ordered.
private struct Proposed: Encodable {
    let location: Int
    let length: Int
    let replacement: String?
}

private struct Commit: Encodable {
    let location: Int
    let length: Int
    let removed: String
    let inserted: String
    let undoing: Bool
    let redoing: Bool

    var rangeBefore: NSRange { NSRange(location: location, length: length) }
}

// Instrumented command entry points supply these facts. TextKit's native
// deltas above contain none of the transfer or undo-group identifiers.
private enum CommandKind: String, Encodable { case edit, cut, paste, undo, redo }
private struct Command: Encodable {
    let kind: CommandKind
    let group: Int
    let transfer: String?
}

private struct Step: Encodable {
    let command: Command
    let name: String
    let before: String
    let after: String
    let markedBefore: Bool
    let markedAfter: Bool
    let proposed: [Proposed]
    let committed: [Commit]
}

private struct Scenario: Encodable {
    let name: String
    let initial: String
    let steps: [Step]
}

@MainActor
private final class Trace: NSObject, NSTextViewDelegate, @preconcurrency NSTextStorageDelegate {
    let manager = UndoManager()
    let view: NSTextView
    let initial: String
    private(set) var steps: [Step] = []
    private var samples: [Commit] = []
    private var proposed: [Proposed] = []
    private var undoGroups = [Int]()
    private var redoGroups = [Int]()
    private var previous: NSString

    init(_ initial: String) {
        let storage = NSTextStorage(string: initial)
        let layout = NSLayoutManager()
        layout.backgroundLayoutEnabled = false
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: 600))
        layout.addTextContainer(container)
        view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 600),
                          textContainer: container)
        self.initial = initial
        previous = initial as NSString
        super.init()
        view.isRichText = false
        view.allowsUndo = true
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.smartInsertDeleteEnabled = false
        view.delegate = self
        storage.delegate = self
        manager.groupsByEvent = false
    }

    func undoManager(for view: NSTextView) -> UndoManager? { manager }

    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                  replacementString: String?) -> Bool {
        proposed.append(Proposed(location: affectedCharRange.location, length: affectedCharRange.length,
                                 replacement: replacementString))
        return true
    }

    func textStorage(_ textStorage: NSTextStorage,
                     didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        let current = textStorage.string as NSString
        let oldRange = NSRange(location: editedRange.location, length: editedRange.length - delta)
        let inserted = current.substring(with: editedRange)
        let edit = Commit(location: oldRange.location, length: oldRange.length,
                          removed: previous.substring(with: oldRange), inserted: inserted,
                          undoing: manager.isUndoing, redoing: manager.isRedoing)
        let reconstructed = previous.replacingCharacters(in: oldRange, with: inserted)
        precondition(reconstructed.utf16.elementsEqual((current as String).utf16),
                     "Committed event failed to reproduce native storage")
        previous = current.copy() as! NSString
        samples.append(edit)
    }

    // The command-line fixture owns undo-group boundaries; all undo actions
    // within them are AppKit's own registrations.
    @discardableResult
    func edit(_ name: String, kind: CommandKind = .edit, transfer: String? = nil, _ body: () -> Void) -> Step {
        view.breakUndoCoalescing()
        manager.beginUndoGrouping()
        let group = steps.count + 1
        let step = record(name, command: Command(kind: kind, group: group, transfer: transfer), body)
        undoGroups.append(group)
        redoGroups.removeAll()
        manager.endUndoGrouping()
        return step
    }

    func undo() -> Step {
        precondition(manager.canUndo, "NSTextView did not register an undo")
        let group = undoGroups.removeLast()
        redoGroups.append(group)
        return record("native undo", command: Command(kind: .undo, group: group, transfer: nil)) { manager.undo() }
    }

    func redo() -> Step {
        precondition(manager.canRedo, "NSTextView has no redo for this group")
        let group = redoGroups.removeLast()
        undoGroups.append(group)
        return record("native redo", command: Command(kind: .redo, group: group, transfer: nil)) { manager.redo() }
    }

    private func record(_ name: String, command: Command, _ body: () -> Void) -> Step {
        samples.removeAll(keepingCapacity: true)
        proposed.removeAll(keepingCapacity: true)
        let before = view.string
        let markedBefore = view.hasMarkedText()
        body()
        let step = Step(command: command, name: name, before: before, after: view.string, markedBefore: markedBefore,
                        markedAfter: view.hasMarkedText(), proposed: proposed, committed: samples)
        steps.append(step)
        for row in samples {
            print("  \(name): UTF-16 \(NSStringFromRange(row.rangeBefore)), \(String(reflecting: row.removed)) → \(String(reflecting: row.inserted)), undo=\(row.undoing), redo=\(row.redoing)")
        }
        return step
    }

    func scenario(_ name: String) -> Scenario {
        Scenario(name: name, initial: initial, steps: steps)
    }
}

// Replay the passage experiment using plain selection transfers. Step names
// describe the fixture driver's intent; NSTextStorage does not supply them.
@MainActor
private func keyScene(on board: NSPasteboard) -> Scenario {
    let intro = "He held out his hand."
    let line = "She kept the key."
    let end = "The lock clicked."
    let scene = [intro, line, end].joined(separator: "\n\n")
    let editor = Trace(scene)
    let source = (scene as NSString).range(of: "\n\n" + line)
    editor.view.setSelectedRange(source)
    board.declareTypes(editor.view.writablePasteboardTypes, owner: nil)
    precondition(editor.view.writeSelection(to: board, types: editor.view.writablePasteboardTypes))
    // The probe's command handler puts its own opaque token on its private
    // board. Both paste invocations read the same token back; consumption is
    // enforced by the replay model, independent of board contents.
    let token = UUID().uuidString
    let transferType = NSPasteboard.PasteboardType("org.example.passage-probe.cut")
    board.addTypes([transferType], owner: nil)
    precondition(board.setString(token, forType: transferType))
    editor.edit("delete privately copied passage", kind: .cut, transfer: token) { editor.view.deleteBackward(nil) }

    let tail = editor.view.string.utf16.count
    editor.view.setSelectedRange(NSRange(location: tail, length: 0))
    editor.edit("paste passage at end", kind: .paste, transfer: board.string(forType: transferType)) {
        precondition(editor.view.readSelection(from: board))
    }
    precondition(editor.view.string == [intro, end, line].joined(separator: "\n\n"))
    editor.view.setSelectedRange(NSRange(location: intro.utf16.count, length: 0))
    editor.edit("paste a copy at original position", kind: .paste, transfer: board.string(forType: transferType)) {
        precondition(editor.view.readSelection(from: board))
    }
    let copied = [intro, line, end, line].joined(separator: "\n\n")
    precondition(editor.view.string == copied)

    let occurrence = (copied as NSString).range(of: line, options: .backwards)
    editor.view.setSelectedRange(occurrence)
    let rewritten = [intro, line, end, "Her fist stayed closed."].joined(separator: "\n\n")
    editor.edit("rewrite the moved occurrence") {
        editor.view.insertText("Her fist stayed closed.", replacementRange: editor.view.selectedRange())
    }
    precondition(editor.view.string == rewritten)
    _ = editor.undo()
    precondition(editor.view.string == copied)
    let redo = editor.redo()
    precondition(editor.view.string == rewritten && !redo.committed.isEmpty && redo.committed.allSatisfy(\.redoing))
    return editor.scenario("key scene")
}

@MainActor
private func run() throws {
    _ = NSApplication.shared
    let text = "🎬 CUT TO:\nCUT TO:\nTAIL"
    let first = (text as NSString).range(of: "CUT TO:")
    let second = (text as NSString).range(of: "CUT TO:", options: .backwards)
    precondition(first.location == 3 && second.location == 11)
    let repeated = Trace(text)
    repeated.view.setSelectedRange(second)
    let edit = repeated.edit("edit second transition") {
        repeated.view.insertText("FADE OUT:", replacementRange: repeated.view.selectedRange())
    }
    precondition(edit.proposed.contains { $0.location == second.location && $0.length == second.length })
    precondition(edit.committed.contains { NSIntersectionRange($0.rangeBefore, second).length > 0 })
    print("  proposed replacement range: \(NSStringFromRange(second))")
    precondition(repeated.view.string == "🎬 CUT TO:\nFADE OUT:\nTAIL")

    let cutAndPaste = Trace(text)
    let board = NSPasteboard(name: .init("passage-probe-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    board.declareTypes(cutAndPaste.view.writablePasteboardTypes, owner: nil)
    cutAndPaste.view.setSelectedRange(second)
    precondition(cutAndPaste.view.writeSelection(to: board, types: cutAndPaste.view.writablePasteboardTypes),
                 "Could not export selected text to private board")
    cutAndPaste.edit("delete privately copied selection") { cutAndPaste.view.deleteBackward(nil) }
    cutAndPaste.view.setSelectedRange(NSRange(location: (cutAndPaste.view.string as NSString).length, length: 0))
    let paste1 = cutAndPaste.edit("private paste 1") {
        precondition(cutAndPaste.view.readSelection(from: board))
    }
    let paste2 = cutAndPaste.edit("private paste 2") {
        precondition(cutAndPaste.view.readSelection(from: board))
    }
    precondition(paste1.committed.map(\.inserted) == ["CUT TO:"])
    precondition(paste2.committed.map(\.inserted) == ["CUT TO:"])
    precondition(cutAndPaste.view.string == "🎬 CUT TO:\n\nTAILCUT TO:CUT TO:")

    let undoText = "🎬 CUT TO:\nCUT TO:"
    let restored = Trace(undoText)
    restored.view.setSelectedRange(second)
    restored.edit("delete for undo") { restored.view.deleteBackward(nil) }
    let undo = restored.undo()
    precondition(restored.view.string == undoText && !undo.committed.isEmpty && undo.committed.allSatisfy(\.undoing))

    let retyped = Trace(undoText)
    retyped.view.setSelectedRange(second)
    retyped.edit("delete for re-entry") { retyped.view.deleteBackward(nil) }
    let replacement = retyped.edit("re-enter identical text") {
        retyped.view.insertText("CUT TO:", replacementRange: retyped.view.selectedRange())
    }
    precondition(retyped.view.string == undoText && !replacement.committed.isEmpty && replacement.committed.allSatisfy { !$0.undoing })
    let equivalentDeltas = undo.committed.elementsEqual(replacement.committed) { left, right in
        left.rangeBefore == right.rangeBefore && left.inserted == right.inserted && left.removed == right.removed
    }
    print("  EOF undo and identical text re-entry have equal storage deltas: \(equivalentDeltas)")

    retyped.view.setSelectedRange(second)
    retyped.edit("delete for character-by-character retyping") { retyped.view.deleteBackward(nil) }
    let typed = retyped.edit("retype one character at a time") {
        for character in "CUT TO:" {
            retyped.view.insertText(String(character), replacementRange: retyped.view.selectedRange())
        }
    }
    precondition(retyped.view.string == undoText && !typed.committed.isEmpty
                 && typed.committed.allSatisfy { !$0.undoing && !$0.redoing })

    let grouped = Trace("abc")
    grouped.edit("two replacements in one group") {
        grouped.view.insertText("X", replacementRange: NSRange(location: 0, length: 1))
        grouped.view.breakUndoCoalescing()
        grouped.view.insertText("Z", replacementRange: NSRange(location: 2, length: 1))
    }
    precondition(grouped.view.string == "XbZ")
    let undoGroup = grouped.undo()
    precondition(grouped.view.string == "abc" && !undoGroup.committed.isEmpty)
    precondition(undoGroup.committed.allSatisfy(\.undoing))

    // Drive NSTextInputClient's marked-text protocol directly. This exercises
    // composition staging without requiring an installed IME or a keyboard.
    let composition = Trace("🎬 ")
    let end = (composition.view.string as NSString).length
    composition.view.setSelectedRange(NSRange(location: end, length: 0))
    let proposedMark = composition.edit("start marked text") {
        composition.view.setMarkedText("ka", selectedRange: NSRange(location: 2, length: 0),
                                       replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    precondition(proposedMark.markedAfter && composition.view.string == "🎬 ka")
    let commit = composition.edit("commit composition") {
        composition.view.insertText("か", replacementRange: composition.view.markedRange())
    }
    precondition(commit.markedBefore && !commit.markedAfter && composition.view.string == "🎬 か")

    let scenarios = [repeated.scenario("duplicate"), cutAndPaste.scenario("private transfer"),
                     restored.scenario("undo"), retyped.scenario("re-entry"),
                     grouped.scenario("grouped undo"), composition.scenario("composition"),
                     keyScene(on: board)]
    let args = Array(CommandLine.arguments.dropFirst())
    if args.count == 2 && args[0] == "--trace" {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(scenarios).write(to: URL(fileURLWithPath: args[1]), options: .atomic)
    } else if !args.isEmpty {
        throw NSError(domain: "AppKitProbe", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Usage: AppKitProbe [--trace /path/to/trace.json]"
        ])
    }
    print("PASS: \(scenarios.count) AppKit scenarios, including native undo, private selection transfer and marked text.")
}

try MainActor.assumeIsolated { try run() }
