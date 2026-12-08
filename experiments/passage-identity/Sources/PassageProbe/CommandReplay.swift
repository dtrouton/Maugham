import Foundation

// The sideband is supplied by the fixture's command layer. The pasteboard
// actually carries the cut token; NSTextStorage supplies ranges and text.
// Each replay instance owns one document. This proof handles an immediately
// following paste and explicit undo groups with mirrored callback counts.
private struct CommandScene: Decodable {
    let name: String
    let initial: String
    let steps: [Gesture]

    enum Kind: String, Decodable { case edit, cut, paste, undo, redo }
    struct Command: Decodable {
        let kind: Kind
        let group: Int
        let transfer: String?
    }
    struct Gesture: Decodable {
        let before: String
        let after: String
        let command: Command
        let committed: [Delta]
    }
    struct Delta: Decodable {
        let location: Int
        let length: Int
        let removed: String
        let inserted: String
        let undoing: Bool
        let redoing: Bool

        func checkedRange(in text: String) throws -> Range<Int> {
            guard location >= 0, length >= 0, location <= text.utf16.count,
                  length <= text.utf16.count - location else {
                throw CheckFailure("Committed edit is outside its input revision")
            }
            let range = location..<(location + length)
            try requireEqualBytes(text.slice(range), removed, "committed removal")
            return range
        }
    }
}

private func requireEqualBytes(_ actual: String, _ expected: String, _ message: String) throws {
    guard actual.utf8.elementsEqual(expected.utf8) else { throw CheckFailure(message) }
}

private struct CutTransfer<D> {
    let token: String
    let beforeCut: D
    let source: Range<Int>
    let payload: String
}

private struct CommandAdapter<D: PassageDocument> {
    var document: D
    var raw: D
    private var pending: CutTransfer<D>?
    private var revision = 0
    // In the spike we retain value snapshots of the group, including
    // intermediate callbacks, to test correspondence to AppKit's inverses.
    private var groups: [Int: [D]] = [:]
    private var undoStack: [Int] = []
    private var redoStack: [Int] = []
    private(set) var moves = 0

    init(_ initial: String) {
        document = D(initial)
        raw = D(initial)
    }

    mutating func apply(_ gesture: CommandScene.Gesture) throws {
        let command = gesture.command
        let deltas = gesture.committed
        try requireEqualBytes(document.text, gesture.before, "command input mismatch")
        try requireEqualBytes(raw.text, gesture.before, "raw input mismatch")
        let previousCut = pending
        pending = nil  // Consumed once, including on a mismatched paste or any intervening edit.
        var restoring: [D]?
        switch command.kind {
        case .undo, .redo:
            let undo = command.kind == .undo
            guard (undo ? undoStack.last : redoStack.last) == command.group,
                  let checkpoints = groups[command.group], checkpoints.count == deltas.count + 1 else {
                throw CheckFailure("Native undo group and retained group do not correspond")
            }
            if undo {
                undoStack.removeLast()
                redoStack.append(command.group)
                restoring = Array(checkpoints.dropLast().reversed())
            } else {
                redoStack.removeLast()
                undoStack.append(command.group)
                restoring = Array(checkpoints.dropFirst())
            }
        case .cut, .paste, .edit:
            guard groups[command.group] == nil else { throw CheckFailure("Reused command group") }
        }
        var checkpoints = [document]
        for (index, delta) in deltas.enumerated() {
            try requireEqual(delta.undoing, command.kind == .undo, "native undo flag")
            try requireEqual(delta.redoing, command.kind == .redo, "native redo flag")
            let input = document.text
            let range = try delta.checkedRange(in: input)
            let expected = (input as NSString).replacingCharacters(in: NSRange(range), with: delta.inserted)
            let edit = Edit.replace(range, delta.inserted)
            revision += 1
            raw.apply(edit, revision: revision)
            if let restoring {
                document = restoring[index]
            } else if command.kind == .paste, deltas.count == 1, range.isEmpty,
                      let cut = previousCut, command.transfer == cut.token,
                      delta.inserted.utf8.elementsEqual(cut.payload.utf8) {
                // The native insertion position is AFTER the cut. Restore the
                // pre-cut revision and name the destination in its coordinates.
                let destination = range.lowerBound < cut.source.lowerBound
                    ? range.lowerBound : range.lowerBound + cut.source.count
                document = cut.beforeCut
                document.apply(.move(cut.source, to: destination), revision: revision)
                moves += 1
            } else {
                if command.kind == .cut, deltas.count == 1, !range.isEmpty, delta.inserted.isEmpty,
                   let token = command.transfer, !token.isEmpty {
                    pending = CutTransfer(token: token, beforeCut: document, source: range, payload: delta.removed)
                }
                document.apply(edit, revision: revision)
            }
            try requireEqualBytes(document.text, expected, "command did not render native callback")
            try requireEqualBytes(raw.text, expected, "raw replay did not render native callback")
            checkpoints.append(document)
        }
        if restoring == nil {
            groups[command.group] = checkpoints
            undoStack.append(command.group)
            redoStack.removeAll()
        }
        try requireEqualBytes(document.text, gesture.after, "native command result")
        try requireEqualBytes(raw.text, gesture.after, "raw command result")
    }
}

// Only the fixture oracle knows the expected passage and its occurrence.
// The adapter above reads typed command metadata and native deltas.
private func keyScene<D: PassageDocument>(_ scene: CommandScene, _ type: D.Type) throws {
    let sentence = "She kept the key."
    let successor = "Her fist stayed closed."
    let original = scene.initial.location(of: sentence)
    let word = scene.initial.location(of: "kept")
    var adapter = CommandAdapter<D>(scene.initial)
    let question = adapter.document.capture(original)
    let suggestion = adapter.document.capture(word)
    let rawQuestion = adapter.raw.capture(original)
    let rawSuggestion = adapter.raw.capture(word)
    var copy: D.Anchor?
    try requireEqual(scene.steps.count, 6, "key scene step count")
    for (index, gesture) in scene.steps.enumerated() {
        try adapter.apply(gesture)
        let text = adapter.document.text
        let expectedQuestion: Placement
        let expectedWord: Placement
        switch index {
        case 0:
            expectedQuestion = .missing
            expectedWord = .missing
        case 1, 2, 4:
            let occurrence = index == 1 ? 1 : 2
            expectedQuestion = .exact(text.location(of: sentence, occurrence: occurrence))
            expectedWord = .exact(text.location(of: "kept", occurrence: occurrence))
        default:
            let replacement = text.location(of: successor)
            expectedQuestion = .changed(replacement)
            expectedWord = .changed(replacement)
        }
        try requireEqual(adapter.document.resolve(question), expectedQuestion, "question after step \(index)")
        try requireEqual(adapter.document.resolve(suggestion), expectedWord, "suggestion after step \(index)")
        try requireEqualBytes(adapter.document.originalText(question), sentence, "original quotation")
        try requireEqualBytes(adapter.document.originalText(suggestion), "kept", "original suggested word")
        if case .exact(let range) = expectedWord {
            try requireEqualBytes(text.slice(range), "kept", "exact-word eligibility")
        }
        try requireEqual(adapter.raw.resolve(rawQuestion), .missing, "unidentified transfer via raw callbacks")
        try requireEqual(adapter.raw.resolve(rawSuggestion), .missing, "raw callbacks cannot target the twin")
        if index == 2 { copy = adapter.document.capture(text.location(of: sentence)) }
        if let copy {
            try requireEqual(adapter.document.resolve(copy), .exact(text.location(of: sentence)),
                             "copy retains separate occurrence")
        }
    }
    try requireEqual(adapter.moves, 1, "only the first paste consumed the cut")
    // A mismatched token on that first paste yields an ordinary insertion.
    let firstPaste = scene.steps[1]
    let substitution = CommandScene.Gesture(before: firstPaste.before, after: firstPaste.after,
        command: .init(kind: .paste, group: firstPaste.command.group, transfer: nil),
        committed: firstPaste.committed)
    var unverified = CommandAdapter<D>(scene.initial)
    let unverifiedAnchor = unverified.document.capture(original)
    try unverified.apply(scene.steps[0])
    try unverified.apply(substitution)
    try unverified.apply(scene.steps[2])
    try requireEqual(unverified.moves, 0, "unverified and late paste cannot move")
    try requireEqual(unverified.document.resolve(unverifiedAnchor), .missing, "unverified paste has fresh identity")
}

func replayCommandTrace<D: PassageDocument>(with type: D.Type, path: String) throws {
    let scenes = try JSONDecoder().decode([CommandScene].self,
        from: Data(contentsOf: URL(fileURLWithPath: path)))
    guard let passage = scenes.first(where: { $0.name == "key scene" }),
          let grouped = scenes.first(where: { $0.name == "grouped undo" }) else {
        throw CheckFailure("Missing key scene or grouped undo fixture")
    }
    try keyScene(passage, type)
    var adapter = CommandAdapter<D>(grouped.initial)
    let range = grouped.initial.location(of: "a")
    let mark = adapter.document.capture(range)
    let rawMark = adapter.raw.capture(range)
    for gesture in grouped.steps { try adapter.apply(gesture) }
    try requireEqual(adapter.document.resolve(mark), .exact(range), "grouped undo restores occurrence")
    guard adapter.raw.resolve(rawMark) != .exact(range) else {
        throw CheckFailure("Raw edit replay unexpectedly recovered grouped undo provenance")
    }
    print("\(D.self) command replay: checked private move once, second paste fresh, unverified transfer refused, rewritten note retained, exact suggestion restored by native undo and refused after redo; grouped undo restored occurrence. Raw-only lost the moved passage.")
}
