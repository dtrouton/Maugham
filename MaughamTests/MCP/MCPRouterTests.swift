import XCTest
@testable import Maugham

@MainActor
final class MCPRouterTests: XCTestCase {
    func test_unknownMethod_throwsMethodNotFound() async {
        let router = MCPRouter()
        do {
            _ = try await router.dispatch(method: "nope", paramsJSON: nil)
            XCTFail("expected throw")
        } catch let MCPRouterError.methodNotFound(method) {
            XCTAssertEqual(method, "nope")
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func test_registeredMethod_dispatchesAndReturnsResult() async throws {
        let router = MCPRouter()
        router.register(method: "echo") { params in
            return params ?? Data("null".utf8)
        }
        let result = try await router.dispatch(method: "echo",
                                               paramsJSON: Data("\"hi\"".utf8))
        XCTAssertEqual(String(data: result, encoding: .utf8), "\"hi\"")
    }

    /// **A quit in progress answers every tool call with one error** (#152 Q7).
    func test_toolsCall_whileQuitting_isRefused_andBeforeQuit_works() async throws {
        let router = MCPRouter()
        var ran = 0
        router.register(method: "echo") { _ in ran += 1; return Data("\"hi\"".utf8) }
        var quitting = false
        router.isQuitting = { quitting }
        let req = Data(#"{"name":"echo","arguments":{}}"#.utf8)

        let ok = try await MCPToolsCallHandler.handle(paramsJSON: req, router: router)
        XCTAssertFalse(String(decoding: ok, as: UTF8.self).contains("isError"))
        XCTAssertEqual(ran, 1)

        quitting = true
        let refused = try await MCPToolsCallHandler.handle(paramsJSON: req, router: router)
        let text = String(decoding: refused, as: UTF8.self)
        XCTAssertTrue(text.contains("\"isError\":true"), text)
        XCTAssertTrue(text.contains("Maugham is quitting; try again after it relaunches."), text)
        XCTAssertEqual(ran, 1, "a refused call runs no tool")
    }
}
