import AppKit
import XCTest
@testable import Maugham

/// Read-only sample of a real document binding. The fixture driver supplies command
/// intent and cut tokens; AppKit supplies storage edits and native undo direction.
@MainActor
final class PassageSessionCaptureTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        FontWarmup.ensure()
    }

    func test_observeInterruptedMoveAndReunion() async throws {
        let book = try await EditorIntegrationHarness.withRealDocument(
            initialText: "🎬 abcd | key | tail.", useManuscriptTextView: true)
        let rig = book.harness
        let view = try XCTUnwrap(rig.textView as? MaughamTextView)
        let storage = try XCTUnwrap(view.textStorage)
        let undo = try XCTUnwrap(view.undoManager)
        undo.groupsByEvent = false
        view.smartInsertDeleteEnabled = false
        let trace = Capture(storage: storage, manager: undo, readBinding: rig.readBinding)
        let board = NSPasteboard(name: .init("passage-session-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let tokenType = NSPasteboard.PasteboardType("org.example.passage-session.cut")

        func span(_ text: String, last: Bool = false) -> NSRange {
            let found = (view.string as NSString).range(of: text, options: last ? .backwards : [])
            guard found.location != NSNotFound else {
                XCTFail("Missing fixture words \(text) in \(view.string)")
                return NSRange(location: 0, length: 0)
            }
            return found
        }
        var end: NSRange { NSRange(location: view.string.utf16.count, length: 0) }
        func mark(_ name: String, _ quote: String) {
            let selection = span(quote)
            view.setSelectedRange(selection)
            trace.record(Step(name: name, kind: "mark", range: view.selectedRange(), mark: name))
        }
        func replace(_ name: String, _ range: NSRange, _ text: String) {
            view.setSelectedRange(range)
            trace.record(Step(name: name, kind: "replace", group: trace.group, range: range, inserted: text)) {
                view.insertText(text, replacementRange: view.selectedRange())
            }
        }
        func cut(_ name: String, _ range: NSRange, token: String) {
            view.setSelectedRange(range)
            board.declareTypes(view.writablePasteboardTypes, owner: nil)
            XCTAssertTrue(view.writeSelection(to: board, types: view.writablePasteboardTypes))
            board.addTypes([tokenType], owner: nil)
            XCTAssertTrue(board.setString(token, forType: tokenType))
            trace.record(Step(name: name, kind: "cut", group: trace.group,
                              token: board.string(forType: tokenType), range: range, inserted: "")) {
                view.deleteBackward(nil)
            }
        }
        func paste(_ name: String, _ range: NSRange) {
            view.setSelectedRange(range)
            trace.record(Step(name: name, kind: "paste", group: trace.group,
                              token: board.string(forType: tokenType), range: range,
                              inserted: board.string(forType: .string))) {
                view.paste(from: board)
            }
        }
        func group(_ body: () -> Void) {
            view.breakUndoCoalescing()
            trace.group += 1
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }
        var hasLateMark = false
        func checkpoint(_ name: String, word: Expected, half: Expected, seam: Expected? = nil,
                        newlyMarkedX: Expected? = nil) {
            var expected = ["word": word, "half": half]
            if hasLateMark {
                expected["late"] = .exact(span("tail"))
                expected["seam"] = seam ?? .exact(span("b "))
            }
            expected["x"] = newlyMarkedX
            trace.record(Step(name: name, kind: "checkpoint", expected: expected))
        }

        mark("word", "abcd")
        mark("half", "cd")
        checkpoint("Before cut", word: .exact(span("abcd")), half: .exact(span("cd")))
        group { cut("Cut the right half", span("cd"), token: "cut-1") }
        checkpoint("Original letters on clipboard", word: .changed(span("ab")), half: .missing)
        group { replace("Type before delivering the cut", end, "!") }
        mark("late", "tail")
        mark("seam", "b ")
        hasLateMark = true
        checkpoint("Mark added while letters are cut", word: .changed(span("ab")), half: .missing)

        group { paste("Paste the original at the end", end) }
        checkpoint("Original letters separated", word: .missing, half: .exact(span("cd", last: true)))
        let hole = NSRange(location: NSMaxRange(span("ab")), length: 0)
        group { paste("Paste a copy in the original position", hole) }
        checkpoint("Copy spells the word", word: .missing, half: .exact(span("cd", last: true)),
                   seam: .changed(span("bcd ")))
        group { replace("Remove the copy", span("cd"), "") }
        group { cut("Cut the original back out", span("cd"), token: "cut-2") }
        group { paste("Return the original to its neighbors", hole) }
        checkpoint("Reunited original", word: .exact(span("abcd")), half: .exact(span("cd")),
                   seam: .changed(span("bcd ")))

        group {
            replace("Change the inside of the word", hole, "x")
            view.breakUndoCoalescing()
            replace("Append punctuation in the same undo group", end, "?")
        }
        mark("x", "x")
        checkpoint("Interior insertion", word: .changed(span("abxcd")), half: .exact(span("cd")),
                   seam: .changed(span("bxcd ")), newlyMarkedX: .exact(span("x")))
        XCTAssertTrue(undo.canUndo)
        trace.record(Step(name: "Undo both changes", kind: "undo", group: trace.group)) { undo.undo() }
        checkpoint("Undo returns original", word: .exact(span("abcd")), half: .exact(span("cd")),
                   seam: .changed(span("bcd ")), newlyMarkedX: .missing)
        XCTAssertTrue(undo.canRedo)
        trace.record(Step(name: "Redo both changes", kind: "redo", group: trace.group)) { undo.redo() }
        checkpoint("Redo returns insertion", word: .changed(span("abxcd")), half: .exact(span("cd")),
                   seam: .changed(span("bxcd ")), newlyMarkedX: .exact(span("x")))
        XCTAssertEqual(rig.coordinator.applyExternalTextCallCount, 0)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = try encoder.encode(trace.session)
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "public.json")
        attachment.name = "editor-session.json"
        attachment.lifetime = .keepAlways
        add(attachment)
        await book.documentStore.close()

        // AppKit may batch callbacks differently. Each fresh callback was verified
        // against storage; the commands, bound drafts and mark expectations must
        // also reproduce the session shipped with the standalone executable.
        let fixture = SourceTree.repoRoot.appendingPathComponent("experiments/passage-identity/Fixtures/editor-session.json")
        let checkedIn = try JSONDecoder().decode(CapturedSession.self, from: Data(contentsOf: fixture))
        XCTAssertEqual(trace.session.initial, checkedIn.initial)
        XCTAssertEqual(trace.session.steps.count, checkedIn.steps.count)
        for (var captured, var stored) in zip(trace.session.steps, checkedIn.steps) {
            captured.committed.removeAll()
            stored.committed.removeAll()
            XCTAssertEqual(captured, stored, "Checked-in trace diverged at \(captured.name)")
        }
    }
}

private struct Expected: Codable, Equatable {
    let state: String
    let location: Int?
    let length: Int?
    static func exact(_ r: NSRange) -> Self { .init(state: "exact", location: r.location, length: r.length) }
    static func changed(_ r: NSRange) -> Self { .init(state: "changed", location: r.location, length: r.length) }
    static let missing = Self(state: "missing", location: nil, length: nil)
}

private struct Commit: Codable, Equatable {
    let location, length: Int
    let removed, inserted: String
    let undoing, redoing: Bool
}

private struct Step: Codable, Equatable {
    let name, kind: String
    let group: Int?
    let token: String?
    let location, length: Int?
    let inserted, mark: String?
    let expected: [String: Expected]?
    var after = ""
    var committed: [Commit] = []

    init(name: String, kind: String, group: Int? = nil, token: String? = nil, range: NSRange? = nil,
         inserted: String? = nil, mark: String? = nil, expected: [String: Expected]? = nil) {
        self.name = name
        self.kind = kind
        self.group = group
        self.token = token
        location = range?.location
        length = range?.length
        self.inserted = inserted
        self.mark = mark
        self.expected = expected
    }
}

private struct CapturedSession: Codable {
    let initial: String
    var steps: [Step] = []
}

@MainActor
private final class Capture: NSObject {
    let storage: NSTextStorage
    let manager: UndoManager
    let readBinding: () -> String
    var group = 0
    private(set) var session: CapturedSession
    private var previous: String
    private var commits: [Commit] = []

    init(storage: NSTextStorage, manager: UndoManager, readBinding: @escaping () -> String) {
        self.storage = storage
        self.manager = manager
        self.readBinding = readBinding
        self.previous = String(storage.string)
        self.session = CapturedSession(initial: previous)
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(processed(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: storage)
    }

    @objc private func processed(_ notification: Notification) {
        guard storage.editedMask.contains(.editedCharacters) else { return }
        let edited = storage.editedRange
        let newText = storage.string as NSString
        let prior = previous as NSString
        let oldLength = edited.length - storage.changeInLength
        guard edited.location <= newText.length, edited.length <= newText.length - edited.location,
              edited.location <= prior.length, oldLength >= 0, oldLength <= prior.length - edited.location else {
            XCTFail("Invalid UTF-16 storage edit \(edited), delta \(storage.changeInLength)")
            previous = String(storage.string)
            return
        }
        let old = NSRange(location: edited.location, length: oldLength)
        let inserted = newText.substring(with: edited)
        let reconstructed = prior.replacingCharacters(in: old, with: inserted)
        XCTAssertEqual(Array(reconstructed.utf16), Array(storage.string.utf16))
        commits.append(Commit(location: old.location, length: old.length, removed: prior.substring(with: old),
                              inserted: inserted, undoing: manager.isUndoing, redoing: manager.isRedoing))
        previous = String(storage.string)
    }

    func record(_ description: Step, _ perform: () -> Void = {}) {
        XCTAssertTrue(commits.isEmpty, "Unexpected edit between commands")
        let before = previous as NSString
        perform()
        var step = description
        step.committed = commits
        commits.removeAll(keepingCapacity: true)
        step.after = readBinding()
        XCTAssertEqual(Array(step.after.utf16), Array(storage.string.utf16), "Editor binding at \(step.name)")
        XCTAssertEqual(Array(step.after.utf16), Array(previous.utf16), "Observed storage at \(step.name)")
        if let location = step.location, let length = step.length, let inserted = step.inserted {
            let after = before.replacingCharacters(in: NSRange(location: location, length: length), with: inserted)
            XCTAssertEqual(Array(step.after.utf16), Array(after.utf16), "Declared edit at \(step.name)")
        }
        if step.kind == "mark" || step.kind == "checkpoint" {
            XCTAssertTrue(step.committed.isEmpty, "Observing a mark or checkpoint changed the manuscript")
        } else {
            XCTAssertFalse(step.committed.isEmpty, "Missing storage edits for \(step.name)")
            XCTAssertTrue(step.committed.allSatisfy { $0.undoing == (step.kind == "undo")
                                                  && $0.redoing == (step.kind == "redo") })
        }
        session.steps.append(step)
    }
}
