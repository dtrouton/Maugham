import XCTest
@testable import Maugham

/// **To resolve's edition verbs follow the posture, and the edition key reads
/// no file** (hardening #155 L4, L5). Both are censuses over `ResolvePane`:
/// the rebuild is a private pane method, and `body` cannot be mounted here
/// without a press-then-wait (tripwire 33).
final class ResolveEditionFollowsPostureTests: XCTestCase {

    private static let paneFile = "Maugham/Views/Resolve/ResolvePane.swift"

    private static func codeLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// Every file-system spelling the key's reading may not contain.
    static let fileSystemTokens = ["FileManager", "attributesOfItem", "fileExists", "resourceValues",
                                   "contentsOfFile", "Data(contentsOf", "String(contentsOf",
                                   "fileURL(", "modified("]

    static func fileSystemReads(in code: String) -> [String] {
        fileSystemTokens.filter { codeLines(code).contains($0) }
    }

    /// The pane re-asks its edition verbs when the posture epoch moves, not
    /// only when the list regroups: a permit arriving by sync changes what a
    /// row offers with no change to the list.
    func test_theEditionVerbsAreRebuiltWhenThePostureEpochMoves() throws {
        let text = try String(contentsOf: SourceTree.repoRoot.appendingPathComponent(Self.paneFile),
                              encoding: .utf8)
        let code = Self.codeLines(text)
        let pattern = #"\.onChange\(of:\s*documentStore\.postureEpoch\)\s*\{[^}]*rebuildEditionVerbs\(\)"#
        XCTAssertNotNil(code.range(of: pattern, options: .regularExpression),
            "ResolvePane must call `rebuildEditionVerbs()` from `.onChange(of: documentStore.postureEpoch)` "
            + "(#155 L4); a regroup alone leaves a stale verb after a permit arrives.")
    }

    /// `editionKey` and the struct it builds touch no file system (#155 L5):
    /// `body` evaluates the key on every render.
    func test_theEditionKeyReadsNoFile() throws {
        let key = try SourceTree.declaration(named: "private var editionKey:", under: "Maugham",
                                             base: SourceTree.repoRoot)
        let type = try SourceTree.declaration(named: "struct ResolveEditionKey:", under: "Maugham",
                                              base: SourceTree.repoRoot)
        let shown = try SourceTree.declaration(named: "static func shown(faces:", under: "Maugham",
                                               base: SourceTree.repoRoot)
        let stopping = try SourceTree.declaration(named: "static func stoppingProblems(", under: "Maugham",
                                                  base: SourceTree.repoRoot)
        for (name, code) in [("editionKey", key), ("ResolveEditionKey", type),
                             ("ResolveScope.shown", shown), ("stoppingProblems", stopping)] {
            XCTAssertEqual(Self.fileSystemReads(in: code), [],
                           "`\(name)` reads the file system in body (#155 L5)")
        }
    }

    /// The control: the scan sees every spelling, and ignores a comment.
    func test_theFileSystemScanFiresOnPlantedReads() {
        let planted = """
        // FileManager in a comment
        let a = FileManager.default.fileExists(atPath: p)
        let b = try? url.resourceValues(forKeys: [])
        """
        XCTAssertEqual(Self.fileSystemReads(in: planted), ["FileManager", "fileExists", "resourceValues"])
        XCTAssertEqual(Self.fileSystemReads(in: "// FileManager\nlet x = 1"), [])
    }
}
