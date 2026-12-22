import Foundation

/// The zip a Word file is: its parts by name, and what each refers to.
///
/// A name or a target in the file is only ever looked up among the zip's own
/// entries. None becomes a path on disk, and nothing outside the file is
/// fetched.
struct WordPackage {
    struct Link {
        /// The last word of its type: `image`, `hyperlink`, `header`.
        let type: String
        let target: String
        let isExternal: Bool
    }

    /// Lower case, since a part's name ignores case.
    private let entries: [String: Result<Data, ZipArchive.ReadError>]
    private(set) var documentPath = "word/document.xml"

    /// Far past any manuscript, and what a small zip made to fill memory meets.
    private static let maxBytes = 512 * 1024 * 1024
    private static let maxPartBytes = 100 * 1024 * 1024

    private static let prefixes: [String: String] = {
        var out = [
            "http://schemas.openxmlformats.org/markup-compatibility/2006": "mc",
            "http://schemas.microsoft.com/office/word/2010/wordml": "w14",
            "http://schemas.microsoft.com/office/word/2012/wordml": "w15",
            "urn:schemas-microsoft-com:vml": "v", "urn:schemas-microsoft-com:office:office": "o",
        ]
        // Each has a second name, in files saved as Strict.
        for (prefix, usual, strict) in [
            ("w", "wordprocessingml/2006/main", "wordprocessingml/main"),
            ("r", "officeDocument/2006/relationships", "officeDocument/relationships"),
            ("a", "drawingml/2006/main", "drawingml/main"), ("c", "drawingml/2006/chart", "drawingml/chart"),
            ("m", "officeDocument/2006/math", "officeDocument/math"),
        ] {
            out["http://schemas.openxmlformats.org/" + usual] = prefix
            out["http://purl.oclc.org/ooxml/" + strict] = prefix
        }
        return out
    }()

    init(_ data: Data) throws {
        let listed: [ZipArchive.ListedEntry]
        do {
            listed = try ZipArchive.list(data, maxTotalBytes: Self.maxBytes)
        } catch ZipArchive.ReadError.tooLargeUnpacked {
            throw ImportRefusal.tooLarge
        } catch ZipArchive.ReadError.notAZip {
            // Office wraps a file it locks in its older format, which says so.
            let locked = Data("EncryptedPackage".utf8.flatMap { [$0, 0] })
            throw data.range(of: locked) == nil ? ImportRefusal.notWord : .passwordProtected
        } catch {
            throw ImportRefusal.damaged
        }
        entries = Dictionary(listed.map {
            ($0.path.replacingOccurrences(of: "\\", with: "/").lowercased(), $0.result)
        }) { first, _ in first }
        let main = try links(of: "").values.first { $0.type == "officeDocument" && !$0.isExternal }
        if let main { documentPath = Self.name(main.target, from: "") }
    }

    /// The part's tree; nil when the file has no such part. One that is there
    /// and cannot be read is a refusal: its words would go missing unseen.
    func part(_ path: String) throws -> ImportXML.Node? {
        switch entries[path.lowercased()] {
        case nil: return nil
        case .failure(.unsupported("encrypted")): throw ImportRefusal.passwordProtected
        case .failure: throw ImportRefusal.damaged
        case .success(let data):
            guard data.count <= Self.maxPartBytes else { throw ImportRefusal.tooLarge }
            return try ImportXML.parse(data, prefixes: Self.prefixes)
        }
    }

    func data(_ path: String) -> Data? { try? entries[path.lowercased()]?.get() }

    /// What the part at `path` refers to, by id. The whole file's own are at "".
    func links(of path: String) throws -> [String: Link] {
        let folder = (path as NSString).deletingLastPathComponent
        let file = (path as NSString).lastPathComponent
        guard let root = try part((folder.isEmpty ? "" : folder + "/") + "_rels/\(file).rels") else { return [:] }
        return Dictionary(root.children.compactMap { link in
            guard link.name == "Relationship", let id = link["Id"], let target = link["Target"] else { return nil }
            return (id, Link(type: (link["Type"] ?? "").split(separator: "/").last.map(String.init) ?? "",
                             target: target, isExternal: link["TargetMode"] == "External"))
        }) { first, _ in first }
    }

    /// The entry a target means, told from the part that refers to it.
    static func name(_ target: String, from part: String) -> String {
        var names = target.hasPrefix("/") ? [] : part.split(separator: "/").dropLast().map(String.init)
        for piece in (target.removingPercentEncoding ?? target).split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            if piece == ".." { _ = names.popLast() } else if piece != "." { names.append(String(piece)) }
        }
        return names.joined(separator: "/")
    }
}
