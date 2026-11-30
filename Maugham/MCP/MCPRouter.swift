import Foundation

public enum MCPRouterError: Error, Equatable {
    case methodNotFound(String)
}

/// Pure dispatch: method name → registered handler. Each handler takes the
/// raw params JSON (or nil) and returns the raw result JSON. Tools register
/// themselves with the router during MCPServer initialization.
@MainActor
public final class MCPRouter {
    public typealias Handler = (Data?) async throws -> Data

    private var handlers: [String: Handler] = [:]

    /// Whether the app is quitting (`QuitCoordinator.hasBegun`); while it is,
    /// `tools/call` answers every call with `quittingMessage` (#152 Q7).
    public var isQuitting: @MainActor () -> Bool = { false }

    /// The project a `project_id` names, for the view-only-share refusal
    /// (`MCPShareLock.researchWriteTools`); `MCPToolCatalog.register` sets it.
    var projectURL: (String) -> URL? = { _ in nil }

    public static let quittingMessage = "Maugham is quitting; try again after it relaunches."
    public static let quittingPayload = MCPError.ToolErrorPayload(
        error: "maugham_quitting", message: quittingMessage)

    public init() {}

    public func register(method: String, handler: @escaping Handler) {
        handlers[method] = handler
    }

    /// The protocol methods a quit does not refuse: the handshake and the
    /// catalogues open no store. `tools/call` is exempt only because its
    /// handler answers the refusal as an `isError` result itself.
    private static func staysOpenDuringQuit(_ method: String) -> Bool {
        method == MCPInitializeHandler.method || method == MCPToolsListHandler.method
            || method == MCPToolsCallHandler.method || method.hasPrefix("skills/")
    }

    public func dispatch(method: String, paramsJSON: Data?) async throws -> Data {
        // Every tool is registered under its own method name too, and a
        // client may call it directly; both paths refuse (#152 Q7).
        if isQuitting() && !Self.staysOpenDuringQuit(method) {
            throw MCPError.toolError(payload: Self.quittingPayload)
        }
        // A view-only share takes no Research write: refused once, here, for
        // the whole set, so no tool spells its own. The quit refusal above
        // comes first, so the two never stack.
        try MCPShareLock.refuseResearchWrite(
            method: method, paramsJSON: paramsJSON, projectURL: projectURL)
        guard let handler = handlers[method] else {
            throw MCPRouterError.methodNotFound(method)
        }
        return try await handler(paramsJSON)
    }
}
