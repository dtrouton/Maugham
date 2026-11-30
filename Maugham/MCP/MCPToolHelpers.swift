import Foundation
import MaughamCore

/// Shared boilerplate for `MCPTool` conformers. Every tool that takes typed
/// params decodes them the same way, and every tool that operates on a project
/// resolves its `project_id` against the live registry the same way. Lifting
/// both here collapses ~30 near-identical guard blocks and gives the tool layer
/// a single, canonical "unknown project" failure (`unknownProjectID`).
public extension MCPTool {
    /// Decode the tool's typed params from the raw request JSON, or throw a
    /// structured `invalidArgument` naming the offending tool. Mirrors the
    /// `try?`-guard shape the tools used inline before this refactor.
    static func decodeParams<P: Decodable>(_ type: P.Type, from json: Data?) throws -> P {
        guard let json,
              let decoded = try? JSONDecoder().decode(P.self, from: json) else {
            throw MCPError.invalidArgument("malformed or missing parameters for \(method)")
        }
        return decoded
    }

    /// Resolve an open project by id, or throw the canonical structured
    /// unknown-project error. Returns the full registry `Entry` (id + url +
    /// store) because callers need all three.
    @MainActor
    static func resolveProject(_ id: String, in registry: ProjectRegistry) throws -> ProjectRegistry.Entry {
        guard let entry = registry.lookup(id: id) else {
            throw MCPError.unknownProjectID(id)
        }
        return entry
    }
}

/// **The JSON-Schema `enum` of a publish `format` parameter, derived from
/// `PublishConfig.Format`** (report plan 4, R-4-5): a format this build learns
/// reaches every tool's schema with no literal list to update.
enum MCPFormatEnum {
    /// `["pdf","epub",…]` — the raw names, in order.
    static func json(_ formats: [PublishConfig.Format]) -> String {
        "[" + formats.map { "\"\($0.rawValue)\"" }.joined(separator: ",") + "]"
    }

    /// Every format this build produces: `compile`, `list_publications`,
    /// `republish`.
    static var produced: String { json(PublishConfig.Format.allCases) }

    /// What `preview_compile` renders: the produced formats less every one
    /// the preview refuses (`PreviewCompiler.previewRefusal`).
    static var previewed: String {
        json(PublishConfig.Format.allCases.filter { PreviewCompiler.previewRefusal($0) == nil })
    }
}

/// **The view-only share lock, asked by MCP's Research writers** (report plan
/// 9d fix round 1): a project iCloud shares read-only with this user takes no
/// Research write, whether or not a grid is open on it. The lock's one
/// spelling is `ShareMetadata.isReadOnly`, the window's own
/// (`ProjectWindow.shareIsReadOnly`); the read is the shared
/// `FileURLShareMetadataReader`.
@MainActor
enum MCPShareLock {
    /// Test seam: the reader asked (a fake share in a test).
    static var readerForTesting: (any ShareMetadataReading)?

    /// **Every tool that writes Research or its manifest entries** — the one
    /// named set (#156 N6). `MCPRouter.dispatch` asks it before any of them
    /// runs, so a view-only share refuses once, centrally, in one sentence;
    /// no tool asks the lock itself. `MCPShareAndPublishPathTests` pins that every
    /// catalog tool whose file calls a Research mutator is a member.
    static let researchWriteTools: Set<String> = [
        "add_note", "update_note", "write_research_cells", "create_research_table",
        "link_research", "unlink_research", "move_research_item",
        "update_research_citation", "promote_inbox_entry",
    ]

    static let viewOnlySentence = "This share is view-only, so its Research can’t be changed."

    /// Throws the one view-only sentence when `method` writes Research and
    /// the project `paramsJSON` names is a read-only share. A call with no
    /// string `project_id` passes: the tool's own decode says what is wrong.
    static func refuseResearchWrite(
        method: String, paramsJSON: Data?, projectURL: (String) -> URL?
    ) throws {
        guard researchWriteTools.contains(method), let data = paramsJSON,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["project_id"] as? String else { return }
        // An id that names no project is refused here, as the tool would, so
        // this read of the JSON and the tool's own decode can never disagree
        // in the permissive direction (a duplicated key).
        guard let url = projectURL(id) else { throw MCPError.unknownProjectID(id) }
        try refuseUnderAViewOnlyShare(url, sentence: viewOnlySentence)
    }

    /// Throws `invalidArgument(sentence)` when the project at `url` is a
    /// read-only share.
    static func refuseUnderAViewOnlyShare(_ url: URL, sentence: String) throws {
        let reader = readerForTesting ?? FileURLShareMetadataReader()
        if ShareMetadata.isReadOnly(reader.read(for: url)) {
            throw MCPError.invalidArgument(sentence)
        }
    }
}
