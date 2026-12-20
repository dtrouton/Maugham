import Foundation
import XCTest

/// **No classifier parameter in MaughamCore has a default** (#173 V1,
/// decision D4). `Op.VouchedRemoval.standInWitness(…ops:applies:…)` took
/// `applies: { _ in true }` by default, and its one production caller (the
/// Mac's live vouch, `Document.noteVouchedOrder`) left it off: every note's
/// line counted as a manuscript line, and the live answer drifted from the
/// cold fold's. A defaulted predicate is a decision about which lines count
/// made silently at every call site that forgets it, so none is defaulted
/// unless it is named below with the reason it decides nothing about ops.
///
/// The census reads every parameter declared with a `(…) -> Bool` type, and
/// every parameter named `applies…` whatever its type, and refuses a default
/// on one. A local `let`/`var` closure is not a parameter and is not read.
final class ClassifierDefaultCensusTests: XCTestCase {

    /// `File.swift:parameter` → why its default decides nothing about which
    /// lines count.
    private static let allowed: [String: String] = [
        // A filter over a change's TEXT (`next`), not over lines: the body
        // asks `Deriver.appliesToManuscript` of every line itself, so the
        // default narrows nothing past the classifier.
        "Deriver.swift:accept": "text filter; the body asks the classifier",
        // A permission judgement on a reopen (ruling P), not which ops move
        // words. Its one production builder, `AnnotationAmendments.judged`,
        // passes it; the default is the pre-P rule a test's own policy keeps.
        "AnnotationOwnership.swift:disposing": "permission judgement; production passes it",
        // Probes of the machine, not of ops: a process id, a file URL.
        "DeviceState.swift:isAlive": "process probe",
        "OpLogQuarantine.swift:isDatalessStub": "file probe",
    ]

    private static var sourceDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // MaughamCoreTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // MaughamCore
            .appendingPathComponent("Sources/MaughamCore")
    }

    /// `label? name: @attr… (…) -> Bool = …`, opening a line or after `(`/`,`.
    private static let predicate = try! NSRegularExpression(
        pattern: #"(?:^|[(,])\s*(?:\w+\s+)?(\w+)\s*:\s*(?:@\w+\s+)*\([^()]*\)\s*(?:async\s+)?(?:throws\s+)?->\s*Bool\s*=(?!=)"#)
    /// `label? applies…: <any type> = …`.
    private static let applies = try! NSRegularExpression(
        pattern: #"(?:^|[(,])\s*(?:\w+\s+)?(applies\w*)\s*:[^=,){]*(?:\([^()]*\)[^=,){]*)?=(?!=)"#)

    /// Every defaulted classifier parameter declared in `source`, by name.
    static func defaultedClassifiers(in source: String) -> [String] {
        var found: [String] = []
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            if trimmed.range(of: #"^(?:@\w+\s+)*(?:(?:public|internal|private|fileprivate|package|static|nonisolated|lazy|weak)\s+)*(?:let|var)\s"#,
                             options: .regularExpression) != nil { continue }
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            for regex in [predicate, applies] {
                for m in regex.matches(in: line, range: range) {
                    let name = ns.substring(with: m.range(at: 1))
                    if !found.contains(name) { found.append(name) }
                }
            }
        }
        return found
    }

    func test_noClassifierParameterInCoreHasADefault() throws {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: Self.sourceDir, includingPropertiesForKeys: nil) else {
            return XCTFail("no source tree at \(Self.sourceDir.path)")
        }
        var hits: [String] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for name in Self.defaultedClassifiers(in: text) {
                hits.append("\(url.lastPathComponent):\(name)")
            }
        }
        XCTAssertGreaterThan(hits.count, 0, "premise: the census reads the tree")
        XCTAssertEqual(Set(hits), Set(Self.allowed.keys),
            "A classifier parameter in MaughamCore has a default, or a named one lost it. "
            + "Take the default off (every caller says which lines count), or name it in "
            + "`allowed` with why it decides nothing about ops. Found: \(hits.sorted())")
    }

    /// The census against planted code: V1's own shape fires, as does any
    /// defaulted `(Op) -> Bool` and any defaulted `applies`; the same
    /// parameters without a default, a local closure, and prose do not.
    func test_theCensusCatchesAPlantedOffender() {
        let offenders = """
            public static func standInWitness(
                _ witness: String, line: Op, paragraph pid: String, ops: [Op],
                applies: (Int) -> Bool = { _ in true }, root: (String) -> String
            ) -> String {
            func keep(_ ops: [Op], where keeps: @escaping @Sendable (Op) -> Bool = { _ in true }) {}
            func fold(ops: [Op], appliesToManuscript: [Bool] = []) {}
            """
        XCTAssertEqual(Self.defaultedClassifiers(in: offenders), ["applies", "keeps", "appliesToManuscript"])

        let control = """
            public static func standInWitness(
                _ witness: String, line: Op, paragraph pid: String, ops: [Op],
                applies: (Int) -> Bool, root: (String) -> String
            ) -> String {
            func keep(_ ops: [Op], where keeps: @escaping @Sendable (Op) -> Bool) {}
            let reads: (String) -> Bool = { $0 == root }
            Op.VouchedRemoval.standInWitness(w, line: op, paragraph: p, ops: ops, applies: { ops[$0].kind == k }, root: r)
            private let isClear: (String) -> Bool = { _ in false }
            // applies: (Int) -> Bool = { _ in true } was the old default.
            """
        XCTAssertEqual(Self.defaultedClassifiers(in: control), [])
    }
}
