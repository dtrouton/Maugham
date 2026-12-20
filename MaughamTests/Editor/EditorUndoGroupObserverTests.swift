import XCTest
import MaughamCore
import AppKit
import SwiftUI
@testable import Maugham

/// **The undo-group observer listens app-wide** (#174 R8). It cannot pin
/// `object:` at registration — the manager it compares is resolved per group
/// and changes with the window and over a translation — so every undo manager
/// in the process posts to it, on whatever thread opened the group. A group
/// opened off the main thread must neither trap (`MainActor.assumeIsolated`)
/// nor reach the coordinator; one opened on the editor's own manager, on the
/// main thread, still counts.
@MainActor
final class EditorUndoGroupObserverTests: XCTestCase {

    private func makeWiredCoordinator() -> (EditorCoordinator, NSTextView, UndoManager) {
        let storage = NSTextStorage(string: "The fog came.")
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: 600))
        layout.addTextContainer(container)
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 600),
                                  textContainer: container)
        let binding: Binding<String> = .init(
            get: { textView.string }, set: { textView.string = $0 })
        let coordinator = EditorCoordinator(
            text: binding, mode: ProseMode(),
            theme: .light, typography: .defaults,
            typewriterScroll: false,
            sentenceFocus: false, paragraphFocus: false)
        coordinator.attach(to: textView)
        let own = UndoManager()
        own.groupsByEvent = false
        coordinator.undoManagerOverrideForTesting = own
        // Wiring the door installs the observer.
        coordinator.onEditIdentityNote = { _, _ in }
        return (coordinator, textView, own)
    }

    func test_aGroupOpenedOffTheMainThreadOnAForeignManagerDoesNotTrapOrCount() async {
        let (coordinator, textView, _) = makeWiredCoordinator()
        let opened = expectation(description: "a foreign manager opened a group off the main thread")
        DispatchQueue.global(qos: .userInitiated).async {
            precondition(!Thread.isMainThread)
            let foreign = UndoManager()
            foreign.groupsByEvent = false
            foreign.beginUndoGrouping()
            foreign.endUndoGrouping()
            opened.fulfill()
        }
        await fulfillment(of: [opened], timeout: 5)
        XCTAssertEqual(coordinator.undoGroupsOpenedForTesting, 0,
                       "a group no editor opened does not reach the coordinator")
        coordinator.detach()
        _ = textView
    }

    /// Control: the editor's own manager, on the main thread, still counts —
    /// a top-level group once, a nested one not again — and a foreign
    /// manager on the main thread is refused by identity.
    func test_aGroupOnTheEditorsOwnManagerOnTheMainThreadStillCounts() {
        let (coordinator, textView, own) = makeWiredCoordinator()
        own.beginUndoGrouping()
        own.beginUndoGrouping()
        own.endUndoGrouping()
        own.endUndoGrouping()
        XCTAssertEqual(coordinator.undoGroupsOpenedForTesting, 1,
                       "the editor's own top-level group counts once")

        let foreign = UndoManager()
        foreign.groupsByEvent = false
        foreign.beginUndoGrouping()
        foreign.endUndoGrouping()
        XCTAssertEqual(coordinator.undoGroupsOpenedForTesting, 1,
                       "another manager's group on the main thread is not the editor's")
        coordinator.detach()
        _ = textView
    }
}
