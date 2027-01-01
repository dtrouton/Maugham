import AppKit
import os
import SwiftUI
import XCTest
@testable import MaughamCore
@testable import Maugham

/// The import sheet on a real window, where another sheet of that window is up
/// when it is wanted. No clicks: the desk is asked, and the window's own
/// `attachedSheet` is read.
@MainActor
final class ImportSheetMountingTests: XCTestCase {

    private let goOn = OSAllocatedUnfairLock(initialState: false)
    private var opening: ImportDesk.Opening { .init(project: { _ in }, welcome: {}) }

    private func desk(makes id: String = "a") -> ImportDesk {
        ImportDesk(
            sessions: ProjectSessionRegistry(), record: { _ in }, choose: { [] },
            doors: .init(
                expand: { urls, _ in
                    .init(files: urls.map { ImportFile(name: $0.lastPathComponent, modified: nil, data: Data("A net by the tide.".utf8), topLevel: $0) })
                },
                land: { [goOn] plan, _, _, _ in
                    while !goOn.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
                    var report = ImportLanding.Report()
                    report.rows = plan.rows.map { .init(id: $0.id, title: $0.title, outcome: .made(id: id)) }
                    return report
                }))
    }

    /// Whether it came within ten seconds.
    private func comes(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<1_000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// The import sheet is never narrower than 760; the others here are small.
    private func isImport(_ window: NSWindow) -> Bool { (window.attachedSheet?.frame.width ?? 0) >= 700 }

    func test_theSummaryFollowsTheWaitSheetOnTheProjectsWindow() async throws {
        let url = URL(fileURLWithPath: "/x/Book"), key = ProjectSessionRegistry.key(for: url), desk = desk()
        let book = ImportProject(id: key, name: "Book", type: .collection, titles: [], refusal: nil)
        await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .welcome, window: nil, opening)
        let model = try XCTUnwrap(desk.model)
        let isReady = await comes { model.canImport }
        XCTAssertTrue(isReady)
        model.setTarget(book)
        let isSent = await comes { model.canImport && model.plan.target != nil }
        XCTAssertTrue(isSent)

        let window = TestWindow.mount(
            Color.clear.modifier(ImportSheetModifier(url: url, window: nil, store: nil, treeState: BinderTreeSectionsState())).environment(desk),
            size: CGSize(width: 900, height: 700))
        defer { window.close() }
        model.startImport()
        let waits = await comes { window.attachedSheet != nil }
        XCTAssertTrue(waits, "the wait sheet")
        XCTAssertFalse(isImport(window))
        goOn.withLock { $0 = true }
        let isDone = await comes { model.phase == .done }
        XCTAssertTrue(isDone)
        let isThere = await comes { isImport(window) }
        XCTAssertTrue(isThere, "the summary")
    }

    private struct Welcome: View {
        let desk: ImportDesk
        @State var above: Bool
        @State var below: Bool
        var body: some View {
            Color.clear
                .sheet(isPresented: $above) { Text("New project").frame(width: 300, height: 200) }
                .modifier(ImportOnWelcomeModifier(desk: desk) { above = false; below = false })
                .sheet(isPresented: $below) { Text("Welcome").frame(width: 300, height: 200) }
        }
    }

    func test_theSheetFollowsTheWelcomeWindowsOwn() async {
        for isAbove in [true, false] {
            let desk = desk()
            let window = TestWindow.mount(Welcome(desk: desk, above: isAbove, below: !isAbove), size: CGSize(width: 900, height: 700))
            defer { window.close() }
            let isUp = await comes { window.attachedSheet != nil }
            XCTAssertTrue(isUp)
            await desk.begin([URL(fileURLWithPath: "/x/Net.txt")], into: nil, on: .welcome, window: nil, opening)
            let isThere = await comes { isImport(window) }
            XCTAssertTrue(isThere, "above: \(isAbove)")
        }
    }
}
