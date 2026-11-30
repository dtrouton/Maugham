import Foundation
import MaughamCore

// MARK: - Shared path validation

/// Path-traversal hardening for `.maugham/publish/` MCP tools. Mirrors the
/// shape used by `PublicationSnapshotStore.extract`: reject `..` *segments*
/// (not substrings — a filename like `chapter..outline.tex` is legal),
/// leading `/`, null bytes; finally re-check after standardization that
/// the resolved path is still inside the publish root.
enum PublishPath {

    /// What the caller will do with the resolved URL.
    enum Access { case read, change }

    /// **The one `.maugham/publish` spelling in the MCP tools** (#158 P2).
    static func root(in projectURL: URL) -> URL {
        projectURL.appendingPathComponent(".maugham/publish", isDirectory: true) // local-path: the publish folder's fixed spelling
    }

    /// The string checks, then `SafeRelativePath` (tripwire 58). `.change`
    /// (write, delete) refuses a path through a folder a symlink takes out of
    /// the publish folder, and never follows the leaf: a link is replaced or
    /// removed as a link. `.read` also refuses a leaf whose symlink-resolved
    /// path is outside the folder. Both say `path escapes publish dir`.
    static func validateAndResolve(
        relativePath: String, in projectURL: URL, for access: Access
    ) throws -> URL {
        if relativePath.isEmpty {
            throw MCPError.invalidArgument("path is empty")
        }
        if relativePath.contains("\0") {
            throw MCPError.invalidArgument("path contains null byte")
        }
        if relativePath.hasPrefix("/") {
            throw MCPError.invalidArgument("path must be relative")
        }
        // Strict: any path component that is exactly `..` is rejected.
        // Substring-only is allowed (e.g. `chapter..outline.tex` is legal).
        let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        if segments.contains("..") {
            throw MCPError.invalidArgument("path must not contain '..' segments")
        }
        let publishRoot = root(in: projectURL)
        let candidate: URL
        do {
            candidate = try SafeRelativePath.resolveForChange(relativePath, under: publishRoot)
        } catch SafeRelativePath.PathError.emptyComponent {
            throw MCPError.invalidArgument("“\(relativePath)” isn’t a file path.")
        } catch {
            throw MCPError.invalidArgument("path escapes publish dir")
        }
        if access == .read {
            var prefix = publishRoot.resolvingSymlinksInPath().standardizedFileURL.path
            if !prefix.hasSuffix("/") { prefix += "/" }
            let real = candidate.resolvingSymlinksInPath().standardizedFileURL.path
            guard real.hasPrefix(prefix) else {
                throw MCPError.invalidArgument("path escapes publish dir")
            }
        }
        return candidate
    }

    /// Returns true when the given relative path identifies a "load-bearing"
    /// publish file that delete should refuse without `force=true`.
    ///
    /// The original rule was a small hardcoded set (`template.tex`,
    /// `config.json`, `styles.css`) — but compile actually depends on more
    /// than that: `preamble.tex`, `frontmatter.tex`, `backmatter.tex`,
    /// `prose.tex`, `screenplay.tex` are all `\input`-ed by `template.tex`
    /// and silently break every PDF render when missing. External testing
    /// surfaced this gap (2026-05-28): `delete_publish_file preamble.tex`
    /// succeeded without `force` and made subsequent compiles fail with
    /// cryptic LaTeX errors.
    ///
    /// New rule: any `*.tex`, `*.css`, or `*.json` file DIRECTLY under
    /// `.maugham/publish/` (not in `build/`, not in `fonts/`, not in any
    /// nested user dir) is protected. That covers all eight starter files
    /// plus any partials Claude adds (e.g. a hand-crafted `dropcaps.tex`).
    /// Force still bypasses; deletes under nested dirs stay unprotected.
    static func isProtected(relativePath: String) -> Bool {
        // Reject if the path has any directory component.
        // `./template.tex` is the same file as `template.tex`.
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
            .filter { $0 != "." }
        guard components.count == 1 else { return false }
        let lower = components[0].lowercased()
        return lower.hasSuffix(".tex")
            || lower.hasSuffix(".css")
            || lower.hasSuffix(".json")
    }
}

// MARK: - list_publish_files

public enum ListPublishFilesTool: MCPTool {
    public static let method = "list_publish_files"
    public static let description =
    "List files under .maugham/publish/ for a project. Returns {files: [{path, size, modified_at}], build_artifacts: [{path, size, modified_at}]} both sorted by path. Top-level files appear in `files`; transient compile outputs under build/ appear in `build_artifacts` (readable via read_publish_file)."
    public static let inputSchemaJSON = """
    {"type":"object","properties":{"project_id":{"type":"string"}},"required":["project_id"]}
    """

    struct Params: Codable {
        let projectID: String
        enum CodingKeys: String, CodingKey { case projectID = "project_id" }
    }

    @MainActor
    public static func handle(paramsJSON: Data?, registry: ProjectRegistry) async throws -> Data {
        let params = try decodeParams(Params.self, from: paramsJSON)
        let entry = try resolveProject(params.projectID, in: registry)
        let publishRoot = PublishPath.root(in: entry.url)
        var files: [[String: Any]] = []
        var buildArtifacts: [[String: Any]] = []

        // An unreadable folder yields an enumerator that silently produces
        // nothing; refuse rather than present it as an empty tree (RULING-7).
        // An ABSENT folder is still an empty tree.
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: publishRoot.path, isDirectory: &isDirectory),
           isDirectory.boolValue,
           !FileManager.default.isReadableFile(atPath: publishRoot.path) {
            throw MCPError.toolError(payload: .init(
                error: "publish_dir_unreadable",
                message: ".maugham/publish/ exists but cannot be read, so its files cannot be listed.",
                hint: "Check the folder's permissions; it is not empty-by-design."))
        }
        if FileManager.default.fileExists(atPath: publishRoot.path),
           let enumerator = FileManager.default.enumerator(
            at: publishRoot,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: []) {
            let rootPath = publishRoot.standardizedFileURL.path + "/"
            let iso = ISO8601DateFormatter()
            while let item = enumerator.nextObject() as? URL {
                // Dotfiles by name; the `hidden` FLAG is not Maugham's to
                // honour under `.maugham/` (`DotfileScan`).
                if DotfileScan.isDotfile(item) {
                    enumerator.skipDescendants()
                    continue
                }
                let abs = item.standardizedFileURL.path
                guard abs.hasPrefix(rootPath) else { continue }
                let res = try? item.resourceValues(forKeys: [
                    .fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
                guard res?.isRegularFile == true else { continue }
                let rel = String(abs.dropFirst(rootPath.count))
                let record: [String: Any] = [
                    "path": rel,
                    "size": res?.fileSize ?? 0,
                    "modified_at": res?.contentModificationDate.map { iso.string(from: $0) } ?? ""
                ]
                if rel.hasPrefix("build/") {
                    buildArtifacts.append(record)
                } else {
                    files.append(record)
                }
            }
        }
        files.sort { ($0["path"] as? String ?? "") < ($1["path"] as? String ?? "") }
        buildArtifacts.sort { ($0["path"] as? String ?? "") < ($1["path"] as? String ?? "") }
        return try JSONSerialization.data(
            withJSONObject: ["files": files, "build_artifacts": buildArtifacts],
            options: [.sortedKeys])
    }
}

// MARK: - read_publish_file

public enum ReadPublishFileTool: MCPTool {
    public static let method = "read_publish_file"
    public static let description =
    "Read a text file under .maugham/publish/ as UTF-8. Files under build/ (body.<lang>.tex, body.xhtml, compile.log) are readable here for diagnosing emitter or compile output; body.tex is the wrapper that inputs each language's body in order. For binary files (covers, font previews) use read_publish_image."
    public static let inputSchemaJSON = """
    {"type":"object","properties":{
       "project_id":{"type":"string"},
       "path":{"type":"string"}
     },"required":["project_id","path"]}
    """

    struct Params: Codable {
        let projectID: String
        let path: String
        enum CodingKeys: String, CodingKey {
            case projectID = "project_id"
            case path
        }
    }

    @MainActor
    public static func handle(paramsJSON: Data?, registry: ProjectRegistry) async throws -> Data {
        let params = try decodeParams(Params.self, from: paramsJSON)
        let entry = try resolveProject(params.projectID, in: registry)
        let url = try PublishPath.validateAndResolve(
            relativePath: params.path, in: entry.url, for: .read)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MCPError.invalidArgument("file not found: \(params.path)")
        }
        let text = try String(contentsOf: url, encoding: .utf8)  // adr-0018-ok: publish-source file read (validated publish path), not manuscript
        let data = try JSONSerialization.data(
            withJSONObject: ["path": params.path, "content": text],
            options: [.sortedKeys])
        return try MCPResponseBudget.enforce(
            data,
            hint: "This publish file is too large to return in one MCP response "
                + "(likely a compile log or generated body). Open it directly on "
                + "disk under .maugham/publish/\(params.path).")
    }
}

// MARK: - read_publish_image

public enum ReadPublishImageTool: MCPTool {
    public static let method = "read_publish_image"
    public static let description =
    "Read an image under .maugham/publish/ (e.g. cover.jpg, font samples). Returns a downscaled JPEG inside an MCP content envelope. Region coordinates are normalized 0–1 with top-left origin."
    public static let inputSchemaJSON = #"""
    {"type":"object","properties":{
       "project_id":{"type":"string"},
       "path":{"type":"string"},
       "max_dimension":{"type":"integer","description":"Longest-edge cap (256–4096, default 2048)."},
       "quality":{"type":"integer","description":"JPEG quality 10–100 (default 85)."},
       "region":{"type":"object","description":"Optional crop, normalized 0–1, top-left origin.","properties":{"x":{"type":"number"},"y":{"type":"number"},"width":{"type":"number"},"height":{"type":"number"}},"required":["x","y","width","height"]}
     },"required":["project_id","path"]}
    """#

    struct Params: Codable {
        let projectID: String
        let path: String
        let maxDimension: Int?
        let quality: Int?
        let region: ImageResponseBuilder.Region?
        enum CodingKeys: String, CodingKey {
            case projectID = "project_id"
            case path
            case maxDimension = "max_dimension"
            case quality, region
        }
    }

    @MainActor
    public static func handle(paramsJSON: Data?, registry: ProjectRegistry) async throws -> Data {
        let params = try decodeParams(Params.self, from: paramsJSON)
        let entry = try resolveProject(params.projectID, in: registry)
        let url = try PublishPath.validateAndResolve(
            relativePath: params.path, in: entry.url, for: .read)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MCPError.invalidArgument("image not found: \(params.path)")
        }
        return try ImageResponseBuilder.encodeEnvelope(
            at: url,
            region: params.region,
            maxDimension: params.maxDimension,
            quality: params.quality)
    }
}

// MARK: - write_publish_file

public enum WritePublishFileTool: MCPTool {
    public static let method = "write_publish_file"
    public static let description =
    "Write a text or binary file under .maugham/publish/. content_encoding=\"utf8\" (default) writes content as text; \"base64\" decodes content as binary. Creates parent subdirectories as needed."
    public static let inputSchemaJSON = """
    {"type":"object","properties":{
       "project_id":{"type":"string"},
       "path":{"type":"string"},
       "content":{"type":"string"},
       "content_encoding":{"type":"string","enum":["utf8","base64"],"default":"utf8"}
     },"required":["project_id","path","content"]}
    """

    struct Params: Codable {
        let projectID: String
        let path: String
        let content: String
        let contentEncoding: String?
        enum CodingKeys: String, CodingKey {
            case projectID = "project_id"
            case path, content
            case contentEncoding = "content_encoding"
        }
    }

    @MainActor
    public static func handle(paramsJSON: Data?, registry: ProjectRegistry) async throws -> Data {
        let params = try decodeParams(Params.self, from: paramsJSON)
        let entry = try resolveProject(params.projectID, in: registry)
        let url = try PublishPath.validateAndResolve(
            relativePath: params.path, in: entry.url, for: .change)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)

        let encoding = params.contentEncoding ?? "utf8"
        switch encoding {
        case "utf8":
            try params.content.write(to: url, atomically: true, encoding: .utf8)
        case "base64":
            guard let data = Data(base64Encoded: params.content) else {
                throw MCPError.invalidArgument("content is not valid base64")
            }
            try data.write(to: url, options: .atomic)
        default:
            throw MCPError.invalidArgument(
                "content_encoding must be \"utf8\" or \"base64\"")
        }
        return try JSONSerialization.data(
            withJSONObject: ["status": "written", "path": params.path],
            options: [.sortedKeys])
    }
}

// MARK: - delete_publish_file

public enum DeletePublishFileTool: MCPTool {
    public static let method = "delete_publish_file"
    public static let description =
    "Delete a file under .maugham/publish/. Refuses to delete protected files (template.tex, config.json, styles.css) unless force=true."
    public static let inputSchemaJSON = """
    {"type":"object","properties":{
       "project_id":{"type":"string"},
       "path":{"type":"string"},
       "force":{"type":"boolean","default":false}
     },"required":["project_id","path"]}
    """

    struct Params: Codable {
        let projectID: String
        let path: String
        let force: Bool?
        enum CodingKeys: String, CodingKey {
            case projectID = "project_id"
            case path, force
        }
    }

    @MainActor
    public static func handle(paramsJSON: Data?, registry: ProjectRegistry) async throws -> Data {
        let params = try decodeParams(Params.self, from: paramsJSON)
        let entry = try resolveProject(params.projectID, in: registry)
        if PublishPath.isProtected(relativePath: params.path) && !(params.force ?? false) {
            throw MCPError.invalidArgument(
                "\(params.path) is protected (any .tex/.css/.json directly under .maugham/publish/ — these are load-bearing for compile). Pass force=true to delete anyway.")
        }
        let url = try PublishPath.validateAndResolve(
            relativePath: params.path, in: entry.url, for: .change)
        // Existence of the entry itself: a link is removed as a link, even a
        // dangling one (`fileExists` follows it).
        if (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil {
            try FileManager.default.removeItem(at: url)
        }
        return try JSONSerialization.data(
            withJSONObject: ["status": "deleted", "path": params.path],
            options: [.sortedKeys])
    }
}
