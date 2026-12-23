import XCTest
import AppKit
import SwiftUI
import MaughamCore
@testable import Maugham

/// **A note's preview opens inside its column** (2026-12-23, a crash in 0.54.0
/// while the preview was in use: AppKit stopped a window that kept asking for
/// another layout pass). The split view gave the opened preview more than the
/// whole column, so it lay over the text, or crept back over some thirty
/// passes where scroll bars always show. Only the whole window, at rest,
/// shows it. The crash itself was never reproduced.
@MainActor
final class ResearchNotePreviewWidthTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        FontWarmup.ensure()
    }

    private func splitViews(in view: NSView) -> [NSSplitView] {
        ((view as? NSSplitView).map { [$0] } ?? []) + view.subviews.flatMap(splitViews)
    }

    /// The note's own split view: the one inside the window's columns.
    private func halves(in window: NSWindow) -> NSSplitView? {
        guard let content = window.contentView else { return nil }
        let all = splitViews(in: content)
        return all.count > 1 ? all.last : nil
    }

    private func wait(until ready: () -> Bool) async {
        for _ in 0..<500 where !ready() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func test_theTextAndItsPreviewFitTheirColumn() async throws {
        // Where scroll bars always show, the halves crept back inside the
        // column by the time the window rested, so this could not fail.
        try XCTSkipIf(NSScroller.preferredScrollerStyle == .legacy, "needs overlay scroll bars")
        let root = TestTemp.root.appendingPathComponent("note-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try await ProjectFactory.createNovelProject(named: "Preview", in: root)
        let store = try await ProjectStore.load(from: url)
        await store.wordCountPopulationTask?.value
        let documentStore = try await DocumentStore.open(url: url)
        store.documentStore = documentStore
        documentStore.projectStore = store
        let item = try await store.createResearchNote(scope: .shared, title: "Harbour")
        let text = String(repeating: "The bell on the long wall rang twice and stopped.\n\n", count: 40)
        try Data(text.utf8).write(to: url.appendingPathComponent(try XCTUnwrap(item.path)))
        documentStore.updateUIState {
            $0.windowSubject = WindowSubject(open: .research(item.id), faces: .research(item.id))
            $0.researchPreviewVisible = false
        }
        await documentStore.close()

        let registry = ProjectRegistry()
        let window = TestWindow.mount(
            AnyView(ProjectWindow(url: url)
                .environment(UserPreferences())
                .environment(registry)
                .environment(ProjectSessionRegistry(mcp: registry))
                .environment(BackupCoordinator())),
            size: CGSize(width: 1100, height: 600),
            as: KeyTestWindow.self,
            styleMask: [.titled, .resizable])
        defer { window.contentView = NSView(frame: .zero) }
        await wait { self.halves(in: window)?.arrangedSubviews.count == 1 }
        XCTAssertEqual(halves(in: window)?.arrangedSubviews.count, 1, "premise: the note has the centre")
        // The fault needs a window at rest: a layout still under way folds the
        // new half into itself and hides it. Too short a rest can only let the
        // fault pass, never fail the fix.
        try await Task.sleep(for: .seconds(1.5))

        MaughamEvent.post(.maughamToggleResearchPreview, to: .keyWindow)
        await wait { self.halves(in: window)?.arrangedSubviews.count == 2 }
        let split = try XCTUnwrap(halves(in: window))
        XCTAssertEqual(split.arrangedSubviews.count, 2, "premise: the preview is open")
        try await Task.sleep(for: .milliseconds(300))

        let widths = split.arrangedSubviews.map(\.frame.width)
        XCTAssertLessThanOrEqual(widths.reduce(0, +), split.bounds.width + 0.5,
                                 "the halves are \(split.arrangedSubviews.map(\.frame)) "
                                 + "in a \(split.bounds.width)pt column")
        for width in widths {
            XCTAssertGreaterThanOrEqual(width, ResearchNoteEditor.halfMinimum - 0.5)
        }
    }
}
