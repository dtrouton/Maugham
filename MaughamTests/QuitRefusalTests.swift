import XCTest
@testable import MaughamCore
@testable import Maugham

/// #152 Q7: the quit refusal is installed, reaches a tool called by its own
/// method name, and every production `acquire(` caller handles `.quitting`.
@MainActor
final class QuitRefusalTests: XCTestCase {
    private var sourceDir: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Maugham", isDirectory: true)
    }

    private func read(_ rel: String) throws -> String {
        try String(contentsOf: sourceDir.appendingPathComponent(rel), encoding: .utf8)
    }

    func test_installPointsBothAtTheCoordinator() {
        let sessions = ProjectSessionRegistry()
        let router = MCPRouter()
        var begun = false
        QuitRefusal.install(sessions: sessions, router: router, hasBegun: { begun })
        XCTAssertFalse(sessions.isQuitting())
        XCTAssertFalse(router.isQuitting())
        begun = true
        XCTAssertTrue(sessions.isQuitting())
        XCTAssertTrue(router.isQuitting())
    }

    func test_theAppInstallsIt_andDefaultReadsTheDelegatesCoordinator() throws {
        XCTAssertEqual(try read("MaughamApp.swift").components(separatedBy: "QuitRefusal.install(").count - 1, 1)
        let saved = MaughamAppDelegate.quit
        defer { MaughamAppDelegate.quit = saved }
        let quit = QuitCoordinator(closers: { [{ }] })
        MaughamAppDelegate.quit = quit
        let router = MCPRouter()
        QuitRefusal.install(sessions: ProjectSessionRegistry(), router: router)
        XCTAssertFalse(router.isQuitting())
        _ = quit.quitRequested(reply: {})
        XCTAssertTrue(router.isQuitting())
    }

    func test_aToolCalledByItsOwnMethodNameIsRefusedMidQuit_butTheHandshakeIsNot() async throws {
        let router = MCPRouter()
        var ran = 0
        router.register(method: "read_document") { _ in ran += 1; return Data("{}".utf8) }
        router.register(method: "initialize") { _ in Data("{}".utf8) }
        router.register(method: "tools/list") { _ in Data("{}".utf8) }
        router.register(method: "skills/list") { _ in Data("{}".utf8) }
        var quitting = false
        router.isQuitting = { quitting }

        _ = try await router.dispatch(method: "read_document", paramsJSON: nil)
        XCTAssertEqual(ran, 1)
        quitting = true
        do {
            _ = try await router.dispatch(method: "read_document", paramsJSON: nil)
            XCTFail("a direct tool method must be refused mid-quit")
        } catch let MCPError.toolError(payload) {
            XCTAssertEqual(payload.message, "Maugham is quitting; try again after it relaunches.")
        }
        XCTAssertEqual(ran, 1)
        for m in ["initialize", "tools/list", "skills/list"] {
            _ = try await router.dispatch(method: m, paramsJSON: nil)
        }
    }

    func test_aRefusedLeaseIsNeverShownAsALoadError() {
        XCTAssertEqual(ProjectSessionRegistry.AcquireError.quitting.localizedDescription, "Maugham is quitting.")
    }

    /// Census: every production file that acquires a lease catches `.quitting`.
    func test_everyAcquireCallerHandlesQuitting() throws {
        var offenders: [String] = []
        var callers = 0
        let walker = FileManager.default.enumerator(at: sourceDir, includingPropertiesForKeys: nil)!
        for case let url as URL in walker where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            guard text.contains(".acquire(") else { continue }
            callers += 1
            if !text.contains("AcquireError.quitting") { offenders.append(url.lastPathComponent) }
        }
        XCTAssertEqual(callers, 2, "the production acquire callers changed; classify the new one")
        XCTAssertEqual(offenders, [])
    }
}
