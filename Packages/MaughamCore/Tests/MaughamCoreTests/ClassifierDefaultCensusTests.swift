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
/// The census reads every parameter declared with a `(…) -> Bool` type
/// (optional, `((…) -> Bool)?`, included), and every parameter named
/// `applies…` whatever its type, and refuses a default on one, written on
/// its own line or on the next (review M4). A local `let`/`var` closure is
/// not a parameter and is not read. Each allowed name is allowed ONCE in its
/// file: a second defaulted parameter of that name there fails.
final class ClassifierDefaultCensusTests: XCTestCase {

    /// `File.swift:parameter` → why its default decides nothing about which
    /// lines count. Each key stands for exactly one declaration (the census
    /// counts them), unless `allowedCount` names more.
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
        // A load's sort order (`(Element, Element) -> Bool`), optional: it
        // orders the lines read and drops none (review M4 made the census
        // read optional classifiers, and found these four).
        "JSONLAppendStore.swift:sortedBy": "sort comparator; filters nothing",
    ]
    /// How many declarations an allowed key stands for, where more than one.
    private static let allowedCount: [String: Int] = ["JSONLAppendStore.swift:sortedBy": 4]

    private static var expectedHits: [String] {
        Self.allowed.keys.flatMap { Array(repeating: $0, count: Self.allowedCount[$0] ?? 1) }.sorted()
    }

    private static var sourceDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // MaughamCoreTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // MaughamCore
            .appendingPathComponent("Sources/MaughamCore")
    }

    /// `label? name: @attr… (…) -> Bool = …`, or its optional spelling
    /// `((…) -> Bool)? = …`, opening a line or after `(`/`,`.
    private static let predicate = try! NSRegularExpression(
        pattern: #"(?:^|[(,])\s*(?:\w+\s+)?(\w+)\s*:\s*(?:@\w+\s+)*(?:\(\s*(?:@\w+\s+)*)?\([^()]*\)\s*(?:async\s+)?(?:throws\s+)?->\s*Bool\s*(?:\)\s*[?!])?\s*=(?!=)"#)
    /// `label? applies…: <any type> = …`.
    private static let applies = try! NSRegularExpression(
        pattern: #"(?:^|[(,])\s*(?:\w+\s+)?(applies\w*)\s*:[^=,){]*(?:\([^()]*\)[^=,){]*)?=(?!=)"#)

    /// Every defaulted classifier parameter declared in `source`, by name,
    /// once per declaration. A line whose code opens with `=` (a default
    /// written on the line after its parameter) is read as part of the line
    /// before it.
    static func defaultedClassifiers(in source: String) -> [String] {
        var found: [String] = []
        var lines: [String] = []
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("="), !trimmed.hasPrefix("=="), let last = lines.popLast() {
                lines.append(last + " " + trimmed)
            } else {
                lines.append(line)
            }
        }
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            if trimmed.range(of: #"^(?:@\w+\s+)*(?:(?:public|internal|private|fileprivate|package|static|nonisolated|lazy|weak)\s+)*(?:let|var)\s"#,
                             options: .regularExpression) != nil { continue }
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            var starts: Set<Int> = []   // one parameter both patterns read counts once
            for regex in [predicate, applies] {
                for m in regex.matches(in: line, range: range) where starts.insert(m.range(at: 1).location).inserted {
                    found.append(ns.substring(with: m.range(at: 1)))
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
        XCTAssertEqual(hits.sorted(), Self.expectedHits,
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

        // Review M4: an optional classifier, a default on the next line, and
        // a second defaulted parameter of an allowed name in the same file.
        let hidden = """
            func walk(_ ops: [Op], keeping keeps: ((Op) -> Bool)? = nil) {}
            func walk(_ ops: [Op], counting counts: (@Sendable (Op) -> Bool)? = nil) {}
            func fold(
                ops: [Op],
                applies: (Int) -> Bool
                    = { _ in true },
                accept: (Op) -> Bool
                = { _ in true }
            ) {}
            static func newestText(of pid: String, accept: (String) -> Bool = { _ in true }) {}
            """
        XCTAssertEqual(Self.defaultedClassifiers(in: hidden), ["keeps", "counts", "applies", "accept", "accept"])
        let inDeriver = Self.defaultedClassifiers(in: hidden).filter { $0 == "accept" }.map { "Deriver.swift:\($0)" }
        XCTAssertNotEqual(inDeriver, Self.expectedHits.filter { $0 == "Deriver.swift:accept" },
                          "a second defaulted `accept:` in Deriver.swift is not covered by the one allowed")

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
            func walk(_ ops: [Op], keeping keeps: ((Op) -> Bool)?) {}
            if a
                == b {}
            """
        XCTAssertEqual(Self.defaultedClassifiers(in: control), [])
    }
}
