import Foundation

/// Stable vs. Dev build differentiation. Drives all variant-aware identity
/// (display name, support folder, MCP socket path, Claude Desktop config key,
/// MCP serverInfo.name, updater enabled).
///
/// See docs/superpowers/specs/2026-05-22-production-release-design.md §3.1.
public enum BuildVariant: Equatable {
    case stable
    case dev

    public static let current: BuildVariant = {
        #if MAUGHAM_DEV_BUILD
        return .dev
        #else
        return .stable
        #endif
    }()

    public var displayName: String       { self == .dev ? "Maugham Dev" : "Maugham" }
    public var supportFolderName: String { self == .dev ? "Maugham Dev" : "Maugham" }
    public var mcpServerKey: String      { self == .dev ? "maugham-dev" : "maugham" }
    public var updaterEnabled: Bool      { self == .stable }

    /// **The table grid's own pasteboard type** (report plan 7d Task 3,
    /// ruling R7d-3): a copy out of a table figure's grid carries its cells —
    /// formulas included — the figure they came from and where, beside the
    /// display text other apps read. One type for both variants, so a copy in
    /// the dev build pastes into the stable one as cells.
    public static let figureCellsPasteboardType = "com.maugham.Maugham.figure-cells"

    /// **A cut's one-use marker** (recorded, not guessed, plan 1 Task 4): a
    /// random token the manuscript editor writes beside a cut's text, so
    /// the paste that brings it back moves the paragraph rather than copying
    /// it. Never words.
    public static let cutMarkerPasteboardType = "com.maugham.Maugham.cut-marker"

    public var mcpSocketPath: String {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return lib
            .appendingPathComponent("Application Support")
            .appendingPathComponent(supportFolderName)
            .appendingPathComponent("mcp.sock")
            .path
    }
}
