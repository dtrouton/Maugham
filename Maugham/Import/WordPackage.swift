import Foundation

/// The zip a Word file is: its parts by name, and what each refers to.
///
/// A name or a target in the file is only ever looked up among the zip's own
/// entries. None becomes a path on disk, and nothing outside the file is
/// fetched.
struct WordPackage {
    /// What one file may cost to read. Past any of these it is refused, never
    /// cut short.
    struct Limits {
        /// Every entry of the zip together, pictures included.
        var unpackedBytes = 512 * 1024 * 1024
        /// One XML part, before it is parsed. A million words from Google Docs,
        /// the wordiest writer of XML met, are 75 MB.
        var partBytes = 100 * 1024 * 1024
        /// `ImportXML.Budget`, for all the parts together. Measured 2026-12-22,
        /// release build: spent on nothing but the costliest element (`<a/>`,
        /// 5.2 million of them in 21 MB) reading peaks at 1.2 GB, and on plain
        /// text at 1.1 GB. A million words take 12.0 million as Google Docs
        /// writes them and 8.8 million as Word does, at 0.5 GB; the longest
        /// novels are near 600,000 words. The largest real file to hand, 18,000
        /// words and 58,800 elements, takes 0.35 million.
        var units = 16_000_000
        /// In one part's relationships: a link or a picture each.
        var links = 50_000
        /// On one word. Each start or end of one is paid for by all that are open.
        var commentsTogether = 250
    }

    struct Link {
        /// The last word of its type: `image`, `hyperlink`, `header`.
        let type: String
        /// Where it leads: an address outside the file, or, inside it, the name
        /// of an entry as `part` and `data` look it up.
        let target: String
        let isExternal: Bool
    }

    /// The parts read so far.
    private final class Seen { var names: Set<String> = [] }

    /// Lower case, since a part's name ignores case.
    private let entries: [String: Result<Data, ZipArchive.ReadError>]
    private(set) var documentPath = "word/document.xml"
    let limits: Limits
    let budget: ImportXML.Budget
    private let seen = Seen()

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

    init(_ data: Data, limits: Limits) throws {
        self.limits = limits
        budget = ImportXML.Budget(units: limits.units)
        let listed: [ZipArchive.ListedEntry]
        do {
            listed = try ZipArchive.list(data, maxTotalBytes: limits.unpackedBytes)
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
        if let main { documentPath = main.target }
    }

    /// The part's tree; nil when the file has no such part. One that is there
    /// and cannot be read is a refusal: its words would go missing unseen.
    /// Each part is read once. Asked for again, whatever led there the second
    /// time, it is nil: its words are counted already.
    func part(_ path: String) throws -> ImportXML.Node? {
        guard seen.names.insert(path.lowercased()).inserted else { return nil }
        switch entries[path.lowercased()] {
        case nil: return nil
        case .failure(.unsupported("encrypted")): throw ImportRefusal.passwordProtected
        case .failure: throw ImportRefusal.damaged
        case .success(let data):
            guard data.count <= limits.partBytes else { throw ImportRefusal.tooLarge }
            return try ImportXML.parse(data, prefixes: Self.prefixes, budget: budget)
        }
    }

    func data(_ path: String) -> Data? { try? entries[path.lowercased()]?.get() }

    /// What the part at `path` refers to, by id. The whole file's own are at "".
    func links(of path: String) throws -> [String: Link] {
        let folder = (path as NSString).deletingLastPathComponent
        let file = (path as NSString).lastPathComponent
        guard let root = try part((folder.isEmpty ? "" : folder + "/") + "_rels/\(file).rels") else { return [:] }
        guard root.children.count <= limits.links else { throw ImportRefusal.tooLarge }
        return Dictionary(root.children.compactMap { link in
            guard link.name == "Relationship", let id = link["Id"], let target = link["Target"] else { return nil }
            let isExternal = link["TargetMode"] == "External"
            return (id, Link(type: (link["Type"] ?? "").split(separator: "/").last.map(String.init) ?? "",
                             target: isExternal ? target : name(target, from: path), isExternal: isExternal))
        }) { first, _ in first }
    }

    /// The entry a target means, told from the part that refers to it: as it is
    /// spelled when there is one, and otherwise with its percent signs read.
    func name(_ target: String, from part: String) -> String {
        let spelled = Self.resolved(target, from: part)
        guard entries[spelled] == nil, let plain = target.removingPercentEncoding else { return spelled }
        return Self.resolved(plain, from: part)
    }

    private static func resolved(_ target: String, from part: String) -> String {
        var names = target.hasPrefix("/") ? [] : part.split(separator: "/").dropLast().map(String.init)
        for piece in target.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            if piece == ".." { _ = names.popLast() } else if piece != "." { names.append(String(piece)) }
        }
        return names.joined(separator: "/").lowercased()
    }
}
