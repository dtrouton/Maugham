import Foundation
import MaughamCore

/// One dropped or chosen file, read into memory.
struct ImportFile: Sendable, Equatable {
    /// The file's own name with its extension. Never a path, and never used as one.
    let name: String
    let modified: Date?
    /// Empty for a `.pages` document, which no reader opens.
    let data: Data
    /// The item the writer chose that this came from: itself, a folder or a zip.
    let topLevel: URL
}

/// Something `ImportSource.expand` found and will not hand to a reader.
struct ImportPassedOver: Sendable, Equatable {
    enum Reason: Sendable, Equatable {
        case unknownType, zipInsideZip, googleDocLink, maughamProject
        case zipTooLarge, tooLarge, tooMuch, unsafeName, passwordProtected, damaged, hiddenFolder

        var message: String {
            switch self {
            case .unknownType: return "Maugham can’t read this kind of file."
            case .zipInsideZip: return "A zip inside a zip is not opened. Unzip it and import it on its own."
            case .googleDocLink: return "This is only a link to a Google Doc. In Google Drive, download the document as Word."
            case .maughamProject: return "This is a Maugham project. Open it instead."
            case .zipTooLarge: return "This zip unpacks to more than 2 GB, so it was not opened."
            case .tooLarge: return ImportRefusal.tooLarge.message
            case .tooMuch: return "What you chose comes to more than 2 GB, so this was not read. Import it on its own."
            case .unsafeName: return "Its name in the zip points outside the zip, so it was not read."
            case .passwordProtected: return "It is protected by a password."
            case .damaged: return "It could not be read; it may be damaged or missing."
            case .hiddenFolder: return "This is a hidden folder with documents in it. Rename it to import them."
            }
        }
    }

    let name: String
    let reason: Reason
    let topLevel: URL
}

/// What the writer dropped, as a flat list of files (in memory) and a list of
/// what was passed over. Folders are walked and zips listed; clutter and
/// symlinks are skipped without a word. Synchronous: call it off the main actor.
/// A cancelled task stops between two files, with what was found so far.
///
/// **A file's size is asked before it is read** (`mostBytes`), and all that is
/// held for one import comes to no more than a zip may unpack to.
enum ImportSource {

    struct Expansion: Sendable, Equatable {
        var files: [ImportFile] = []
        var passedOver: [ImportPassedOver] = []
    }

    /// `held` is what the import holds already, in bytes, of the `maxHeldBytes` it may.
    static func expand(
        _ urls: [URL], held: Int = 0, maxZipBytes: Int = ZipArchive.maxTotalBytes, maxHeldBytes: Int = ZipArchive.maxTotalBytes
    ) -> Expansion {
        var walk = Walk(maxZipBytes: maxZipBytes, maxHeldBytes: maxHeldBytes, held: held)
        for url in urls { walk.visit(url, topLevel: url) }
        return walk.out
    }

    /// The most of a file that is read, by its extension: what the reader of its
    /// kind takes. A name that says nothing may be an old file of any kind.
    static func mostBytes(_ ext: String) -> Int {
        switch ext {
        case "docx": return WordPackage.Limits().unpackedBytes
        case "fdx", "fdxt": return FinalDraftXML.Limits().bytes
        case "fdr": return FinalDraftBinary.mostBytes
        case "doc", "rtf", "": return AttributedReader.mostBytes
        default: return PlainTextReader.mostBytes
        }
    }

    /// The extensions a reader makes a document of.
    static let documentExtensions: Set<String> = Set(
        ["docx", "doc", "rtf", "fdr", "fdx", "fdxt", "txt", "text", "markdown"] + DocumentFormat.allCases.map(\.fileExtension))

    /// Those a reader answers for, with a document or with its own refusal.
    /// None at all passes too: old Mac files often have none, and the readers go
    /// by content first.
    private static let readableExtensions = documentExtensions.union(["", "pages"])

    /// Whether a name's ending is a kind of file and not a part of its title.
    static func isDocumentExtension(_ ext: String) -> Bool {
        !ext.isEmpty && (readableExtensions.contains(ext) || ext == "zip")
    }

    /// Folders that are one document, or one app's own store: never walked.
    private static let packageExtensions: Set<String> = ["pages", "rtfd", "scriv", "app", "bundle"]

    static func isPackage(_ name: String) -> Bool { packageExtensions.contains(pathExtension(name)) }

    /// What a system leaves beside real files, and what it hides: never a
    /// document, whose name may begin with dots ("...And Then.txt").
    static func isClutter(_ name: String) -> Bool {
        if name == "__MACOSX" || name == ".DS_Store" || name.hasPrefix("~$") || name.hasPrefix("._") { return true }
        return DotfileScan.isDotfile(URL(fileURLWithPath: name)) && !isDocumentExtension(pathExtension(name))
    }

    /// A folder hidden by one dot. More than one opens a title.
    static func isHiddenFolder(_ name: String) -> Bool {
        DotfileScan.isDotfile(URL(fileURLWithPath: name)) && !name.hasPrefix("..")
    }

    static func pathExtension(_ name: String) -> String {
        (name as NSString).pathExtension.lowercased()
    }

    private struct Walk {
        let maxZipBytes: Int
        let maxHeldBytes: Int
        /// The bytes of every file held so far.
        var held: Int
        var out = Expansion()

        mutating func pass(_ name: String, _ reason: ImportPassedOver.Reason, _ topLevel: URL) {
            out.passedOver.append(ImportPassedOver(name: name, reason: reason, topLevel: topLevel))
        }

        mutating func visit(_ url: URL, topLevel: URL) {
            if Task.isCancelled { return }
            let name = url.lastPathComponent
            if name == "__MACOSX" || name == ".DS_Store" || name.hasPrefix("~$") || name.hasPrefix("._") { return }
            let keys: Set<URLResourceKey> = [
                .isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey,
            ]
            guard let values = try? url.resourceValues(forKeys: keys) else {
                return pass(name, .damaged, topLevel)
            }
            if values.isSymbolicLink == true { return }
            if values.isDirectory == true {
                // One the writer chose is walked, whatever its name.
                if url != topLevel, ImportSource.isHiddenFolder(name) {
                    if holdsADocument(url) { pass(name, .hiddenFolder, topLevel) }
                    return
                }
                return folder(url, values, topLevel: topLevel)
            }
            if ImportSource.isClutter(name) { return }
            // A pipe or a socket would block the read for ever.
            guard values.isRegularFile == true else { return pass(name, .unknownType, topLevel) }
            let ext = ImportSource.pathExtension(name)
            guard ext == "zip" || accepts(name, topLevel) else { return }
            // Refused from its name, so its bytes are not wanted.
            if ext == "pages" { return package(name, modified: values.contentModificationDate, topLevel: topLevel) }
            guard let size = values.fileSize else { return pass(name, .damaged, topLevel) }
            if ext == "zip" {
                // It cannot unpack to less than the limit.
                guard size <= maxZipBytes else { return pass(name, .zipTooLarge, topLevel) }
            } else {
                guard hasRoom(for: size, name, topLevel) else { return }
            }
            guard let data = try? Data(contentsOf: url) else {  // adr-0018-ok: a file being imported, not this project's manuscript
                return pass(name, .damaged, topLevel)
            }
            if ext == "zip" { return zip(data, name: name, topLevel: topLevel) }
            keep(data, name: name, modified: values.contentModificationDate, topLevel: topLevel)
        }

        /// Whether `size` bytes of a file of this name are read; says why when not.
        private mutating func hasRoom(for size: Int, _ name: String, _ topLevel: URL) -> Bool {
            if size > ImportSource.mostBytes(ImportSource.pathExtension(name)) { pass(name, .tooLarge, topLevel); return false }
            if size > maxHeldBytes - held { pass(name, .tooMuch, topLevel); return false }
            return true
        }

        private mutating func keep(_ data: Data, name: String, modified: Date?, topLevel: URL) {
            held += data.count
            out.files.append(ImportFile(name: name, modified: modified, data: data, topLevel: topLevel))
        }

        /// Whether anything under a folder has a document's extension. Stops at
        /// the first, and follows no link.
        private func holdsADocument(_ folder: URL) -> Bool {
            let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
            while let url = walk?.nextObject() as? URL {
                let name = url.lastPathComponent
                if !name.hasPrefix("._"), !name.hasPrefix("~$"), ImportSource.isDocumentExtension(ImportSource.pathExtension(name)) {
                    return true
                }
            }
            return false
        }

        /// Whether a reader takes a file of this name; says why when not.
        private mutating func accepts(_ name: String, _ topLevel: URL) -> Bool {
            let ext = ImportSource.pathExtension(name)
            if ext == "gdoc" { pass(name, .googleDocLink, topLevel); return false }
            if !ImportSource.readableExtensions.contains(ext) {
                pass(name, .unknownType, topLevel); return false
            }
            return true
        }

        private mutating func folder(_ url: URL, _ values: URLResourceValues, topLevel: URL) {
            let name = url.lastPathComponent
            if ImportSource.packageExtensions.contains(ImportSource.pathExtension(name)) {
                return package(name, modified: values.contentModificationDate, topLevel: topLevel)
            }
            let marker = url.appendingPathComponent(ProjectManifest.fileName)
            if FileManager.default.fileExists(atPath: marker.path) {
                return pass(name, .maughamProject, topLevel)
            }
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: nil, options: []) else {
                return pass(name, .damaged, topLevel)
            }
            for child in children.sorted(by: {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }) {
                visit(child, topLevel: topLevel)
            }
        }

        private mutating func package(_ name: String, modified: Date?, topLevel: URL) {
            guard ImportSource.pathExtension(name) == "pages" else {
                return pass(name, .unknownType, topLevel)
            }
            out.files.append(ImportFile(name: name, modified: modified, data: Data(), topLevel: topLevel))
        }

        private mutating func zip(_ data: Data, name zipName: String, topLevel: URL) {
            let entries: [ZipArchive.ListedEntry]
            do {
                entries = try ZipArchive.list(data, maxTotalBytes: maxZipBytes)
            } catch ZipArchive.ReadError.tooLargeUnpacked {
                return pass(zipName, .zipTooLarge, topLevel)
            } catch {
                return pass(zipName, .damaged, topLevel)
            }
            // Folders inside the zip that are Maugham projects, as component lists.
            let projects: [[String]] = entries.compactMap {
                let parts = $0.path.split(separator: "/").map(String.init)
                return parts.last == ProjectManifest.fileName ? Array(parts.dropLast()) : nil
            }
            var said: Set<[String]> = []
            for entry in entries {
                if Task.isCancelled { return }
                let parts = entry.path.split(separator: "/").map(String.init)
                let name = parts.last ?? entry.path
                // Before the clutter rule, which would swallow a `..` as a dotfile.
                if case .failure(.unsafeName) = entry.result {
                    pass(name, .unsafeName, topLevel)
                    continue
                }
                if parts.contains(where: { $0 == "__MACOSX" }) || ImportSource.isClutter(name) || entry.isSymlink { continue }
                if let i = parts.dropLast().firstIndex(where: ImportSource.isHiddenFolder) {
                    if ImportSource.isDocumentExtension(ImportSource.pathExtension(name)), said.insert(Array(parts[...i])).inserted {
                        pass(parts[i], .hiddenFolder, topLevel)
                    }
                    continue
                }
                if let root = projects.first(where: { parts.starts(with: $0) }) {
                    if said.insert(root).inserted {
                        pass(root.last ?? zipName, .maughamProject, topLevel)
                    }
                    continue
                }
                if let i = parts.dropLast().firstIndex(where: {
                    ImportSource.packageExtensions.contains(ImportSource.pathExtension($0))
                }) {
                    if said.insert(Array(parts[...i])).inserted {
                        package(parts[i], modified: entry.modified, topLevel: topLevel)
                    }
                    continue
                }
                if ImportSource.pathExtension(name) == "zip" {
                    pass(name, .zipInsideZip, topLevel)
                    continue
                }
                guard accepts(name, topLevel) else { continue }
                if ImportSource.pathExtension(name) == "pages" {
                    package(name, modified: entry.modified, topLevel: topLevel)
                    continue
                }
                switch entry.result {
                case .success(let bytes):
                    guard hasRoom(for: bytes.count, name, topLevel) else { continue }
                    keep(bytes, name: name, modified: entry.modified, topLevel: topLevel)
                case .failure(.unsupported("encrypted")):
                    pass(name, .passwordProtected, topLevel)
                case .failure:
                    pass(name, .damaged, topLevel)
                }
            }
        }
    }
}
