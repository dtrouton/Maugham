import AppKit
import XCTest
@testable import MaughamCore
@testable import Maugham

/// **The statement editor reports to the identity door** (recorded, not
/// guessed, plan 1 Task 6 fix round 1): the real statement pane's editor,
/// over a statement with a rulings section under its essay, through
/// AppKit's own gestures. The essay the editor holds is a verbatim prefix of
/// the statement's whole text, so its edits are in the whole text's
/// coordinates: each keystroke is chosen (outcome non-nil, counter unmoved)
/// and the rulings below never shift an offset. Where the recomposition
/// puts something back the edits did not make, the delivery falls back,
/// counted `.inconsistent`.
@MainActor
final class StatementEditorIdentityTests: XCTestCase {
    override class func setUp() { super.setUp(); FontWarmup.ensure() }

    @MainActor private final class Mounted {
        let fixture: StatementMountFixture
        let window: NSWindow
        let textView: MaughamTextView
        let document: Document
        let counter: IdentityFallbackCounter
        let initialIds: [String]
        init(fixture: StatementMountFixture, window: NSWindow, textView: MaughamTextView, document: Document,
             counter: IdentityFallbackCounter) {
            self.fixture = fixture
            self.window = window
            self.textView = textView
            self.document = document
            self.counter = counter
            self.initialIds = document.sequence
        }
        var undo: UndoManager { textView.undoManager! }
        var labels: [String] {
            document.sequence.map { id in initialIds.firstIndex(of: id).map { String($0 + 1) } ?? "new" }
        }
        func event(_ body: () -> Void) {
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }
        func caret(_ at: Int) { event { textView.setSelectedRange(NSRange(location: at, length: 0)) } }
        func type(_ s: String) {
            for c in s {
                event { textView.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            }
        }
        func returnKey() { event { textView.doCommand(by: #selector(NSResponder.insertNewline(_:))) } }
        func backspace() { event { textView.doCommand(by: #selector(NSResponder.deleteBackward(_:))) } }
        func endOf(_ s: String) -> Int { NSMaxRange((textView.string as NSString).range(of: s)) }
        func startOf(_ s: String) -> Int { (textView.string as NSString).range(of: s).location }
    }

    /// The pane mounted over a document-scoped intent holding `essay` and,
    /// below it, one ruling; the counter starts after the setup's writes.
    private func mount(essay: String, named name: String) async throws -> Mounted {
        let fixture = try await StatementMountFixture.novel(named: name)
        addTeardownBlock { await fixture.closeAndTearDown() }
        let scope = Statement.Scope.document(fixture.documentItemId)
        let statement = try await fixture.store.createStatement(kind: .intent, scope: scope)
        if !essay.isEmpty {
            try await fixture.store.appendToStatement(essay, to: statement, session: "test")
        }
        _ = try await RulingPerformer.rule("Kelly only acts on what she has heard", provenance: "test",
                                           kind: .intent, forScope: scope, store: fixture.store, world: nil)
        let window = await fixture.host(kind: .intent, subject: .item(fixture.documentItemId))
        _ = await pumpUntil(deadline: 5) { fixture.store.openStatementDocument(id: statement.id) != nil }
        let document = try XCTUnwrap(fixture.store.openStatementDocument(id: statement.id), "the pane bound")
        let textView = try fixture.textView(in: window)
        _ = await pumpUntil(deadline: 5) { textView.string == StatementEssay.half(of: document.displayText) }
        XCTAssertEqual(textView.string, StatementEssay.half(of: document.displayText), "premise: the editor holds the essay")
        XCTAssertTrue(document.displayText.contains("Kelly only acts"), "premise: a ruling stands below the essay")
        let counter = IdentityFallbackCounter(projectRoot: fixture.projectURL, device: DeviceSlug.make(from: "test"))
        window.makeFirstResponder(textView)
        textView.undoManager?.groupsByEvent = false
        textView.undoManager?.removeAllActions()
        return Mounted(fixture: fixture, window: window, textView: textView, document: document, counter: counter)
    }

    private func check(_ m: Mounted, _ labels: [String], _ message: String,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(m.labels, labels, "ids \(message)", file: file, line: line)
        XCTAssertNotNil(m.document.lastIdentityOutcome, "chosen from the edit \(message)", file: file, line: line)
        XCTAssertEqual(m.counter.counts, [:], "nothing fell back \(message)", file: file, line: line)
        XCTAssertTrue(m.document.displayText.hasPrefix(m.textView.string),
                      "the essay is a verbatim prefix of the statement \(message)", file: file, line: line)
        XCTAssertTrue(m.document.displayText.contains("Kelly only acts"), "the ruling stands \(message)",
                      file: file, line: line)
    }

    /// Typing, a split by Return, a join by Backspace and the join's undo,
    /// each chosen.
    func test_statementKeystrokesAreChosen() async throws {
        let m = try await mount(essay: "One here.\n\nTwo here.", named: "statement-door")
        // The rulings' own paragraphs (the heading, the ruling) follow the essay.
        let rulings = Array(m.labels.dropFirst(2))
        XCTAssertFalse(rulings.isEmpty, "premise: the rulings are paragraphs of the same document")

        m.caret(m.endOf("One"))
        m.type("x")
        check(m, ["1", "2"] + rulings, "after typing")

        m.caret(m.endOf("Onex here."))
        m.returnKey()
        m.returnKey()
        m.type("Mid.")
        check(m, ["1", "new", "2"] + rulings, "after a new paragraph between")

        m.caret(m.startOf("Two here."))
        m.backspace()
        m.backspace()
        XCTAssertTrue(m.textView.string.contains("Mid.Two here."), "premise: joined")
        check(m, ["1", "new"] + rulings, "after the join: the upper paragraph survives")

        m.undo.undo()
        XCTAssertTrue(m.textView.string.contains("Mid.\nTwo here."), "premise: the first undo delivered")
        check(m, ["1", "new"] + rulings, "after the first undo: still one paragraph")
        m.undo.undo()
        XCTAssertTrue(m.textView.string.contains("Mid.\n\nTwo here."), "premise: the second undo delivered")
        check(m, ["1", "new", "2"] + rulings, "after the second undo: Two comes back as itself")
    }

    /// A statement whose rulings heading stands on line 0 (no essay): the
    /// first character typed into the empty essay is recomposed with the
    /// delimiter put back, which the edit did not make, so the delivery
    /// does not reproduce and falls back, counted `.inconsistent`; the text
    /// is still the recomposed one.
    func test_aRecompositionTheEditsDidNotMakeFallsBackAsInconsistent() async throws {
        let m = try await mount(essay: "", named: "statement-door-delimiter")
        XCTAssertEqual(m.textView.string, "", "premise: the essay is empty")
        XCTAssertTrue(m.document.displayText.hasPrefix("## "), "premise: the heading is on line 0")

        m.caret(0)
        m.type("x")

        XCTAssertTrue(m.document.displayText.hasPrefix("x\n\n## "), "the delimiter was put back")
        XCTAssertNil(m.document.lastIdentityOutcome)
        XCTAssertEqual(m.counter.counts, ["inconsistent": 1])
    }

    /// **A cross-window drag on one statement cannot happen, and if it ever
    /// could it would fall back** (fix round 2, item 1). A statement has one
    /// holder at a time: a second pane on a statement another pane holds waits
    /// for the holder to let go (`StatementEditorHost.load` →
    /// `waitForStatementRelease`) behind its placeholder, so no second editor
    /// exists to drag to or from. The editor still names its bound document
    /// to a drop, asked at the drop (`editIdentityDocumentAtTheCall`), so
    /// were the one-holder gate loosened, a drag between two views of one
    /// statement would be the move it is and fall back at both halves, as
    /// the manuscript editor's does (`EditIdentityEditorTests.test_l1_…`).
    func test_oneStatementHasOneEditor_andItNamesItsBoundDocumentToADrop() async throws {
        let a = try await mount(essay: "One here.\n\nTwo here.", named: "statement-door-two-windows")
        XCTAssertEqual(a.textView.coordinator?.editIdentityDocument, ObjectIdentifier(a.document),
                       "the editor names the bound statement to a drop")
        let second = await a.fixture.host(kind: .intent, subject: .item(a.fixture.documentItemId))
        XCTAssertNil(a.fixture.firstTextView(in: second),
                     "a second pane on a held statement waits behind its placeholder: no second editor")
        XCTAssertNotNil(a.fixture.firstTextView(in: a.window), "the holder keeps its editor")
    }
}
