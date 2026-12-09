import Foundation

/// Both models receive the same editor commands. The sparse model registers
/// each selection on capture. Only a verified clipboard transfer can reinsert
/// its original members after other commands have changed the draft.
protocol SessionDocument {
    associatedtype Anchor
    associatedtype Transfer
    init(_ text: String)
    var text: String { get }
    var fragmentCount: Int { get }
    mutating func capture(_ range: Range<Int>) -> Anchor
    func resolve(_ anchor: Anchor) -> Placement
    func originalText(_ anchor: Anchor) -> String
    mutating func apply(_ edit: Edit, revision: Int)
    mutating func cut(_ range: Range<Int>, revision: Int) -> Transfer
    mutating func paste(_ transfer: Transfer, at offset: Int, revision: Int)
}

extension FragmentDocument: SessionDocument {}
extension SliceDocument: SessionDocument {}

private struct EditorSession: Decodable {
    let initial: String
    let steps: [Action]

    enum Kind: String, Decodable { case mark, checkpoint, cut, paste, replace, undo, redo }
    struct Action: Decodable {
        let name: String
        let kind: Kind
        let group: Int?
        var token: String?
        let location: Int?
        let length: Int?
        let inserted: String?
        let mark: String?
        let after: String
        let committed: [CommittedTextEdit]
        let expected: [String: Expected]?
    }
    struct Expected: Decodable {
        enum State: String, Decodable { case exact, changed, missing }
        let state: State
        let location: Int?
        let length: Int?
    }
}

private func checkedRange(_ location: Int?, _ length: Int?, in text: String) throws -> Range<Int> {
    guard let location, let length, location >= 0, length >= 0,
          location <= text.utf16.count, length <= text.utf16.count - location else {
        throw CheckFailure("Invalid UTF-16 range in editor fixture")
    }
    return location..<(location + length)
}

/// Commands, the native storage observations, and the binding's final value
/// are recorded separately. Validate the observations before accepting the
/// command's narrower range (AppKit can include an unchanged newline).
private func observedEdits(_ step: EditorSession.Action, from input: String) throws -> (edits: [Edit], confirmed: Bool) {
    var text = input
    var edits = [Edit]()
    for delta in step.committed {
        try requireEqual(delta.undoing, step.kind == .undo, "\(step.name) native undo")
        try requireEqual(delta.redoing, step.kind == .redo, "\(step.name) native redo")
        let range = try delta.checkedRange(in: text)
        text = (text as NSString).replacingCharacters(in: NSRange(range), with: delta.inserted)
        edits.append(.replace(range, delta.inserted))
    }
    try requireEqualBytes(text, step.after, "\(step.name) storage disagrees with editor binding")
    if edits.count == 1, let replacement = step.inserted {
        let range = try checkedRange(step.location, step.length, in: input)
        if edits[0].confirmsReplacement(range, with: replacement, in: input) {
            return ([.replace(range, replacement)], true)
        }
    }
    return (edits, false)
}

private struct PendingCut<D: SessionDocument> {
    let group: Int
    let token: String
    let text: String
    let transfer: D.Transfer
    var isApplied = true
}

private struct UndoGroup<D> {
    let id: Int
    var before: D
    var after: D
}

private struct SessionReplay<D: SessionDocument> {
    var document: D
    var marks = [String: D.Anchor]()
    var undo = [UndoGroup<D>]()
    var redo = [UndoGroup<D>]()
    var pending: PendingCut<D>?
    var revision = 0
    var moves = 0
    var checkpoints = 0
    var placements = 0

    mutating func consume(_ step: EditorSession.Action) throws {
        let before = document.text
        let (edits, confirmed) = try observedEdits(step, from: before)
        switch step.kind {
        case .mark:
            guard edits.isEmpty, let name = step.mark, marks[name] == nil else {
                throw CheckFailure("Invalid mark capture in \(step.name)")
            }
            let range = try checkedRange(step.location, step.length, in: before)
            guard !range.isEmpty else { throw CheckFailure("Empty mark in \(step.name)") }
            let anchor = document.capture(range)
            try requireEqualBytes(document.originalText(anchor), before.slice(range), "\(name) captured quotation")
            marks[name] = anchor
        case .checkpoint:
            guard edits.isEmpty, let expected = step.expected, !expected.isEmpty,
                  Set(expected.keys) == Set(marks.keys) else {
                throw CheckFailure("Incomplete mark expectations in \(step.name)")
            }
            for (name, answer) in expected {
                let anchor = marks[name]!
                let placement: Placement
                if answer.state == .missing {
                    placement = .missing
                } else {
                    let range = try checkedRange(answer.location, answer.length, in: before)
                    placement = answer.state == .exact ? .exact(range) : .changed(range)
                    if answer.state == .exact {
                        try requireEqualBytes(document.originalText(anchor), before.slice(range), "\(name) eligible words")
                    }
                }
                try requireEqual(document.resolve(anchor), placement, "\(D.self) \(step.name) / \(name)")
                placements += 1
            }
            checkpoints += 1
        case .undo, .redo:
            // Match the group boundary. AppKit may coalesce its inverse callbacks.
            let isUndo = step.kind == .undo
            guard !edits.isEmpty, var group = isUndo ? undo.popLast() : redo.popLast(),
                  group.id == step.group else { throw CheckFailure("Unknown undo group in \(step.name)") }
            // The writer may have marked the revision after the group ended.
            // Save its registrations when leaving so a return recovers them.
            if isUndo {
                group.after = document
                redo.append(group)
                document = group.before
                if pending?.group == group.id { pending?.isApplied = false }
            } else {
                group.before = document
                undo.append(group)
                document = group.after
                if pending?.group == group.id { pending?.isApplied = true }
            }
        case .cut, .paste, .replace:
            guard !edits.isEmpty, let group = step.group else { throw CheckFailure("Missing edit or group in \(step.name)") }
            let prior = document
            let cut = pending
            if step.kind != .replace || pending?.isApplied == false { pending = nil }
            for edit in edits {
                revision += 1
                guard case .replace(let range, let newText) = edit else {
                    throw CheckFailure("Unexpected storage operation")
                }
                if step.kind == .cut, confirmed, newText.isEmpty, !range.isEmpty,
                   let token = step.token, !token.isEmpty {
                    let transfer = document.cut(range, revision: revision)
                    pending = PendingCut(group: group, token: token, text: before.slice(range), transfer: transfer)
                } else if step.kind == .paste, confirmed, range.isEmpty, let cut, cut.isApplied,
                          step.token == cut.token, newText.utf8.elementsEqual(cut.text.utf8) {
                    document.paste(cut.transfer, at: range.lowerBound, revision: revision)
                    moves += 1
                } else {
                    document.apply(edit, revision: revision)
                }
            }
            if undo.last?.id == group {
                undo[undo.count - 1].after = document
            } else {
                undo.append(UndoGroup(id: group, before: prior, after: document))
            }
            redo.removeAll()
        }
        try requireEqualBytes(document.text, step.after, "\(D.self) disagrees with the binding after \(step.name)")
    }
}

/// Counterfactual controls for ambiguous commands. Two deletions in "aa"
/// can render the same binding. A paste token must not bridge those occurrences,
/// or transfer ownership after a clipboard payload has changed.
private func checkTransferEvidence<D: SessionDocument>(_ type: D.Type) throws {
    func callback(_ offset: Int, _ removed: String, _ inserted: String,
                  undoing: Bool = false, redoing: Bool = false) -> CommittedTextEdit {
        CommittedTextEdit(location: offset, length: removed.utf16.count, removed: removed,
                          inserted: inserted, undoing: undoing, redoing: redoing)
    }
    func command(_ kind: EditorSession.Kind, group: Int, at offset: Int, removing length: Int,
                 inserting text: String, after: String, deltas: [CommittedTextEdit]) -> EditorSession.Action {
        .init(name: "clipboard evidence control", kind: kind, group: group, token: "local-cut",
              location: offset, length: length, inserted: text, mark: nil, after: after, committed: deltas, expected: nil)
    }
    for ambiguous in [[callback(1, "a", "")], [callback(0, "a", ""), callback(0, "a", "a")]] {
        var replay = SessionReplay(document: D("aa"))
        let second = replay.document.capture(1..<2)
        try replay.consume(command(.cut, group: 1, at: 0, removing: 1, inserting: "", after: "a", deltas: ambiguous))
        try replay.consume(command(.paste, group: 2, at: 0, removing: 0, inserting: "a", after: "aa",
                                   deltas: [callback(0, "", "a")]))
        try requireEqual(replay.moves, 0, "unconfirmed cut must not transfer identity")
        let expected: Placement = ambiguous.count == 1 ? .missing : .changed(1..<2)
        try requireEqual(replay.document.resolve(second), expected, "every native callback determines identity")
    }

    var replay = SessionReplay(document: D("a"))
    let original = replay.document.capture(0..<1)
    try replay.consume(command(.cut, group: 1, at: 0, removing: 1, inserting: "", after: "",
                               deltas: [callback(0, "a", "")]))
    // The different payload consumes this token. A later matching paste is fresh.
    for (i, payload) in ["x", "a"].enumerated() {
        try replay.consume(command(.paste, group: i + 2, at: i, removing: 0, inserting: payload,
                                   after: i == 0 ? "x" : "xa", deltas: [callback(i, "", payload)]))
    }
    try requireEqual(replay.moves, 0, "changed clipboard payload")
    try requireEqual(replay.document.resolve(original), .missing, "late matching copy has fresh identity")

    var redone = SessionReplay(document: D("aa"))
    let first = redone.document.capture(0..<1)
    try redone.consume(command(.cut, group: 1, at: 0, removing: 1, inserting: "", after: "a",
                               deltas: [callback(0, "a", "")]))
    try redone.consume(command(.undo, group: 1, at: 0, removing: 0, inserting: "a", after: "aa",
                               deltas: [callback(0, "", "a", undoing: true)]))
    try redone.consume(command(.redo, group: 1, at: 0, removing: 1, inserting: "", after: "a",
                               deltas: [callback(0, "a", "", redoing: true)]))
    try redone.consume(command(.paste, group: 2, at: 1, removing: 0, inserting: "a", after: "aa",
                               deltas: [callback(1, "", "a")]))
    try requireEqual(redone.document.resolve(first), .exact(1..<2), "unused transfer after redoing its cut")
}

/// Replay exactly the same native ranges, removed/inserted strings and binding
/// values in two histories. In the second, the first paste came from a copy.
/// The only distinguishing input is evidence linking this paste to its cut.
private func checkMoveVersusCopy<D: SessionDocument>(_ session: EditorSession, _ type: D.Type) throws -> Int {
    var replay = SessionReplay(document: D(session.initial))
    var cutMarks: [D.Anchor] = []
    var checks = 0
    for step in session.steps {
        if step.kind == .cut {
            cutMarks = []
            if let location = step.location, let length = step.length {
                let selection = try checkedRange(location, length, in: replay.document.text)
                cutMarks = replay.marks.values.filter { replay.document.resolve($0) == .exact(selection) }
            }
        }
        let before = replay
        try replay.consume(step)
        if replay.moves > before.moves, !cutMarks.isEmpty, let offset = step.location, let pasted = step.inserted {
            var copy = before
            var alternative = step
            alternative.token = nil
            try copy.consume(alternative)
            try requireEqualBytes(replay.document.text, copy.document.text, "same draft from both histories")
            let expected = offset..<(offset + pasted.utf16.count)
            for mark in cutMarks {
                try requireEqual(replay.document.resolve(mark), .exact(expected), "original letters at paste destination")
                try requireEqual(copy.document.resolve(mark), .missing, "copy has fresh identity at the same range")
                checks += 1
            }
        }
    }
    return checks
}

func runEditorSession(_ path: String) throws {
    let session = try JSONDecoder().decode(EditorSession.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    guard !session.steps.isEmpty else { throw CheckFailure("Empty editor session") }
    func replay<D: SessionDocument>(_ type: D.Type) throws {
        var replay = SessionReplay(document: D(session.initial))
        for step in session.steps { try replay.consume(step) }
        guard replay.moves > 0, replay.checkpoints > 0 else { throw CheckFailure("Missing transfer or placement checks") }
        print("\(D.self): \(session.steps.count) editor actions, \(replay.moves) verified moves, \(replay.placements) mark checks across \(replay.checkpoints) checkpoints.")
        try checkTransferEvidence(type)
        let transfers = try checkMoveVersusCopy(session, type)
        print("\(D.self): \(transfers) marked transfers compared with copies at identical native edit ranges.")
    }
    try replay(FragmentDocument.self)
    try replay(SliceDocument.self)
}
