import Foundation

/// **Once a quit has begun, no new project lease and no MCP call** (#152 Q7):
/// the one place the registry and the router are pointed at
/// `QuitCoordinator.hasBegun`. `MaughamApp.init` calls it once;
/// `QuitRefusalTests` pins both that it works and that the app calls it.
enum QuitRefusal {
    @MainActor
    static func install(sessions: ProjectSessionRegistry, router: MCPRouter,
                        hasBegun: @escaping @MainActor () -> Bool = { MaughamAppDelegate.quit?.hasBegun ?? false }) {
        sessions.isQuitting = hasBegun
        router.isQuitting = hasBegun
    }
}
