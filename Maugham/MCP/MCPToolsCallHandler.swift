import Foundation
import os

private let toolErrorLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "MCPToolsCall")

/// MCP `tools/call` handler. Unwraps `{name, arguments}` and dispatches to
/// the underlying tool handler via the router, then wraps the result.
///
/// **Error surface contract:** every failure from a tool handler — whether
/// `MCPError.toolError`, `.invalidArgument`, `.internalError`,
/// `.projectNotOpen`, or any other Swift error — becomes a tool result
/// with `isError: true` and a structured `{error, message, hint?, ...}`
/// payload as the text content. Only true protocol-level failures
/// (`MCPRouterError.methodNotFound`, malformed `tools/call` params)
/// continue to throw as JSON-RPC errors. This is what keeps generic MCP
/// clients (Claude Desktop) from rendering tool failures as a flat
/// "Tool execution failed" with no actionable detail.
public enum MCPToolsCallHandler {
    public static let method = "tools/call"

    public struct Params: Codable {
        public let name: String
        public let arguments: AnyJSON?
    }

    @MainActor
    public static func handle(paramsJSON: Data?, router: MCPRouter) async throws -> Data {
        guard let data = paramsJSON,
              let params = try? JSONDecoder().decode(Params.self, from: data) else {
            // Protocol-level: malformed tools/call envelope. Stays as JSON-RPC.
            throw MCPError.invalidArgument("name and arguments required")
        }
        // A quit has begun: the stores are closing, so no tool may open one.
        if router.isQuitting() {
            return try errorEnvelope(MCPRouter.quittingPayload)
        }
        // Re-encode arguments as Data for the underlying handler.
        let argsData: Data?
        if let args = params.arguments {
            argsData = try JSONEncoder().encode(args)
        } else {
            argsData = nil
        }
        do {
            let resultData = try await router.dispatch(
                method: params.name, paramsJSON: argsData)
            // Polymorphic wrapping: if the tool already returned an MCP envelope
            // (a JSON object with a top-level `content` array), pass it through.
            // This lets tools emit non-text content blocks (image, etc.) without
            // every tool needing to know about the envelope shape.
            if let obj = try? JSONSerialization.jsonObject(with: resultData) as? [String: Any],
               obj["content"] is [Any] {
                return resultData
            }
            // Central byte-budget backstop for text responses (ADR 0004 /
            // tripwire 10). Image tools return the `content`-array envelope
            // handled above and self-budget via ImageResponseBuilder; every
            // other tool lands here and gets checked, so a future text tool
            // can't silently reintroduce the E4 gap even if it forgets to call
            // MCPResponseBudget itself. Tools that already enforce with a
            // tailored hint (read_document, read_publish_file, …) throw before
            // reaching this point, so this never double-reports them.
            try MCPResponseBudget.enforce(resultData, hint: MCPResponseBudget.genericHint)
            // Default: wrap arbitrary JSON as a text content block.
            let asText = String(data: resultData, encoding: .utf8) ?? "{}"
            let wrapped = AnyJSON.object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(asText)
                    ])
                ])
            ])
            return try JSONEncoder().encode(wrapped)
        } catch MCPRouterError.methodNotFound(let name) {
            // Protocol-level: method not registered. Rethrow so it surfaces
            // as a JSON-RPC -32601-style error rather than a tool result.
            throw MCPRouterError.methodNotFound(name)
        } catch {
            // Tool-handler failure. Convert to structured isError=true result.
            return try errorEnvelope(toolErrorPayload(for: error))
        }
    }

    /// The `isError: true` tool result carrying `payload` as its text block.
    /// Shared with `MCPServer.encodeLine`, whose line backstop answers an
    /// oversized `tools/call` in this same shape.
    public static func errorEnvelope(_ payload: MCPError.ToolErrorPayload) throws -> Data {
        let text = String(data: payload.encodedJSON(), encoding: .utf8) ?? "{}"
        let envelope = AnyJSON.object([
            "content": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(text)
                ])
            ]),
            "isError": .bool(true)
        ])
        return try JSONEncoder().encode(envelope)
    }

    /// Map any error thrown from a tool handler into a structured payload.
    /// Tools that build a payload via `MCPError.toolError` pass through
    /// unchanged; legacy MCPError cases and generic Swift errors are
    /// converted to consistent shapes so agents always see actionable
    /// `{error, message, hint?, ...}` instead of a flat "Tool execution
    /// failed". Public so individual tools or tests can preview the
    /// rendered shape without round-tripping through the router.
    public static func toolErrorPayload(for error: Error) -> MCPError.ToolErrorPayload {
        switch error {
        case let MCPError.toolError(payload):
            return payload
        case let MCPError.invalidArgument(message):
            return .init(
                error: "invalid_argument",
                message: message)
        case let MCPError.internalError(message):
            return .init(
                error: "internal_error",
                message: message)
        case MCPError.projectNotOpen:
            return .init(
                error: "project_not_open",
                message: MCPError.projectNotOpen.message,
                hint: "Call list_projects to refresh project IDs, or open the project in Maugham.")
        case MCPError.maughamNotRunning:
            return .init(
                error: "maugham_not_running",
                message: MCPError.maughamNotRunning.message)
        case MCPError.mcpDisabled:
            return .init(
                error: "mcp_disabled",
                message: MCPError.mcpDisabled.message,
                hint: "Enable MCP in Maugham → Settings.")
        case let promoting as ManuscriptBeingPromoted:
            // A piece being promoted to its own project (shell p4 Task 11 fix
            // round 1, I1): nothing is wrong and nothing was written.
            return .init(
                error: "being_promoted",
                message: promoting.errorDescription ?? "This piece is being promoted.",
                hint: "Try again once the promotion has finished; afterwards the piece is its own project.")
        case let importing as ManuscriptBeingImported:
            return .init(
                error: "being_imported",
                message: importing.errorDescription ?? "This piece is still being imported.",
                hint: "Try again once the import has finished.")
        case let waiting as DocumentLoadError:
            // **The waiting state is not an internal error** (P3a Task 8, fix
            // round 1's I1). Every annotation and task tool transient-loads a
            // closed document, so a piece whose history has not reached this
            // Mac reaches the caller through here — and through the `default`
            // arm it arrived as raw enum syntax under `internal_error`, which
            // is both untrue and unactionable. Nothing is broken: this device
            // may not write that piece and its ops have not arrived, so the
            // honest answer names the state and says what changes it.
            return .init(
                error: "waiting_for_piece",
                message: waiting.errorDescription
                    ?? "Waiting for this piece to arrive.",
                // **Two moves, and neither is a guess** (P3b Task 7 fix round
                // 1, M1). The refusal has exactly two causes and this handler
                // holds no project to tell them apart: either the piece's ops
                // have not synced, or this device may write only SOME of the
                // book and this piece is not one of its pieces. The first is
                // fixed by waiting and the second never is — it is fixed by the
                // person who started the book. Naming only the first sent a
                // reviewer's or a scoped author's Claude to wait for a file
                // that was never coming. `historyUnreadable`'s own shape: say
                // both, guess neither.
                hint: "Either this piece's history has not synced to this "
                    + "device yet — wait for sync, or open the project on the "
                    + "device it was written on — or this device may write only "
                    + "some of this book and this piece is not one of them, in "
                    + "which case the Mac the book was started on has to add it "
                    + "(People & Devices).")
        default:
            // An error with a sentence says it (a refused preview or republish
            // reaches the writer through here); the raw value goes in the log.
            toolErrorLog.error("tool failed: \(String(describing: error), privacy: .public)")
            return .init(
                error: "internal_error",
                message: (error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
    }
}
