import Foundation
import XCTest
@testable import MaughamCore

/// **The op-log append never yields the main actor** (#174, the plan's D3).
///
/// A writer's line goes to disk and into its Document's mirror in ONE
/// main-actor turn: `OpLogStore` and `JSONLAppendStore` are `@MainActor`,
/// and every `await` on the path from `OpLogStore.append` to the bytes is a
/// same-actor call into another function of the path that itself never
/// suspends (`declareBeforeFirstLine` is synchronous on purpose). So no merge
/// can read a line between its append and the mirror's, and no edit can land
/// "during the append". #152 H1's guard in `Document.emitBurstOnce` and the
/// #174 R1/R2 findings were written against a suspension that is not there;
/// the guard stays as defence, and this census is what holds the fact.
///
/// The census reads the path's functions, named below, from source (comments
/// and string literals blanked). It fires on: a type of the path that is not
/// `@MainActor`; a path function declared `nonisolated` or `@concurrent`, or
/// one whose `async` differs from the table (a sync step turned async is a
/// new place to suspend); any `Task` (a new task, `Task.yield`,
/// `Task.sleep`, `Task.detached`), continuation, task group, `async let`,
/// `DispatchQueue` or `MainActor.run` in a path body; and any `await` whose
/// expression is not a chain of calls to path functions (matched by name and
/// argument labels, defaulted parameters allowed to be left out).
final class OpLogAppendNeverSuspendsTests: XCTestCase {

    struct PathFunction {
        let file: String
        let type: String
        let selector: String
        let isAsync: Bool
    }

    /// The append path, and the seal it may run. A new step on the path
    /// joins this table; a step that must suspend does not belong on it.
    static let path: [PathFunction] = [
        .init(file: "OpLogStore", type: "OpLogStore", selector: "append(_:)", isAsync: true),
        .init(file: "OpLogStore", type: "OpLogStore", selector: "declareBeforeFirstLine(as:)", isAsync: false),
        .init(file: "OpLogStore", type: "OpLogStore", selector: "sealChain(docId:by:)", isAsync: true),
        .init(file: "OpLogStore", type: "OpLogStore", selector: "store(forDocId:deviceSlug:signer:)", isAsync: false),
        .init(file: "JSONLAppendStore", type: "JSONLAppendStore", selector: "append(_:)", isAsync: true),
        .init(file: "JSONLAppendStore", type: "JSONLAppendStore", selector: "appendBatch(_:)", isAsync: true),
        .init(file: "JSONLAppendStore", type: "JSONLAppendStore", selector: "appendSeal(at:)", isAsync: true),
        .init(file: "JSONLAppendStore", type: "JSONLAppendStore", selector: "chainedAppend(elementJSONs:chain:sealAt:)", isAsync: false),
        .init(file: "JSONLAppendStore", type: "JSONLAppendStore", selector: "plainAppend(_:)", isAsync: false),
        .init(file: "JSONLAppendStore", type: "JSONLAppendStore", selector: "encode(_:)", isAsync: false),
    ]

    /// What in a path body can yield the main actor, with the reason said.
    static let forbidden: [(pattern: String, reason: String)] = [
        (#"\bTask\b"#, "a Task (a new task, Task.yield, Task.sleep, Task.detached)"),
        (#"\bwith(?:Checked|Unsafe)(?:Throwing)?Continuation\b"#, "a continuation"),
        (#"\bwith(?:Throwing)?(?:Discarding)?TaskGroup\b"#, "a task group"),
        (#"\basync\s+let\b"#, "an async let"),
        (#"\bDispatchQueue\b"#, "a dispatch hop"),
        (#"\bMainActor\s*\.\s*run\b"#, "a MainActor.run hop"),
        (#"\bnonisolated\b"#, "a nonisolated hop"),
        (#"@concurrent\b"#, "an @concurrent hop"),
    ]

    private static var sourceDir: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // MaughamCoreTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // MaughamCore
            .appendingPathComponent("Sources/MaughamCore")
    }

    // MARK: - The census

    func test_theAppendPathHasNoSuspensionThatCanYieldTheMainActor() throws {
        var sources: [String: String] = [:]
        for file in Set(Self.path.map(\.file)) {
            sources[file] = try String(
                contentsOf: Self.sourceDir.appendingPathComponent("\(file).swift"), encoding: .utf8)
        }
        XCTAssertEqual(Self.offenders(path: Self.path, sources: sources), [],
                       "the op-log append must finish in one main-actor turn: a writer's line reaches the mirror before any merge can run")
    }

    // MARK: - Planted offenders and the control

    /// The path's shape in miniature, with prose and strings that name the
    /// forbidden words: the control passes.
    private static let plantedPath: [PathFunction] = [
        .init(file: "A", type: "OpLogStore", selector: "append(_:)", isAsync: true),
        .init(file: "A", type: "OpLogStore", selector: "sealChain(docId:by:)", isAsync: true),
        .init(file: "A", type: "OpLogStore", selector: "store(forDocId:signer:)", isAsync: false),
        .init(file: "B", type: "JSONLAppendStore", selector: "append(_:)", isAsync: true),
        .init(file: "B", type: "JSONLAppendStore", selector: "appendBatch(_:)", isAsync: true),
        .init(file: "B", type: "JSONLAppendStore", selector: "appendSeal(at:)", isAsync: true),
        .init(file: "B", type: "JSONLAppendStore", selector: "plainAppend(_:)", isAsync: false),
    ]

    private static let plantedA = """
        /// @MainActor named in prose is not the attribute
        @MainActor
        public final class OpLogStore {
            /// Task.yield() in a comment is prose; so is `await Task.sleep`.
            public func append(_ op: Op) async throws {
                let said = "await Task.detached { } in a string is words"
                beforeChainedAppendForTesting?()
                try await store(
                    forDocId: op.docId, signer: nil
                ).append(op)
                if try await sealChain(docId: op.docId, by: said) { count = 0 }
            }
            private func sealChain(docId: String, by actor: String) async throws -> Bool {
                return try await self.store(forDocId: docId, signer: actor).appendSeal()
            }
            private func store(forDocId docId: String, signer: String?) throws -> JSONLAppendStore<Op> {
                JSONLAppendStore<Op>(fileURL: url(docId), dedupKey: { $0.opId })
            }
        }
        """

    private static let plantedB = """
        @MainActor
        public final class JSONLAppendStore<Element: Codable & Sendable> {
            public func append(_ element: Element) async throws {
                try await appendBatch([element])
            }
            public func appendBatch(_ elements: [Element]) async throws {
                try plainAppend(Data())
            }
            @discardableResult
            public func appendSeal(at date: Date = Date()) async throws -> Bool { true }
            private func plainAppend(_ line: Data) throws {
                coord.coordinate(writingItemAt: fileURL) { wu in try? line.write(to: wu) }
            }
        }
        """

    private func planted(a: String = plantedA, b: String = plantedB) -> [String] {
        Self.offenders(path: Self.plantedPath, sources: ["A": a, "B": b])
    }

    func test_theControlPasses() {
        XCTAssertEqual(planted(), [])
    }

    func test_theCensusCatchesPlantedOffenders() {
        func fires(
            _ from: String, _ to: String, inB: Bool = true, naming expected: String,
            file: StaticString = #filePath, line: UInt = #line
        ) {
            let source = inB ? Self.plantedB : Self.plantedA
            XCTAssertTrue(source.contains(from), "premise: \(from)", file: file, line: line)
            let mutated = source.replacingOccurrences(of: from, with: to)
            let found = inB ? planted(b: mutated) : planted(a: mutated)
            XCTAssertTrue(found.contains { $0.contains(expected) },
                          "planting \(to) should name \(expected); found \(found)", file: file, line: line)
        }
        let write = "try plainAppend(Data())"
        fires(write, "await Task.yield()\n" + write, naming: "appendBatch(_:): a Task")
        fires(write, "await Task.yield()\n" + write, naming: "appendBatch(_:): await on Task.yield")
        fires(write, "try await Task.sleep(for: .zero)\n" + write, naming: "appendBatch(_:): a Task")
        fires(write, "Task { await other() }\n" + write, naming: "appendBatch(_:): a Task")
        fires(write, "await withCheckedContinuation { $0.resume() }\n" + write, naming: "a continuation")
        fires(write, "try await self.reload()\n" + write, naming: "appendBatch(_:): await on reload()")
        fires(write, "for await x in stream { _ = x }\n" + write, naming: "appendBatch(_:): await on")
        fires(write, "async let x = load()\n" + write, naming: "an async let")
        fires(write, "await MainActor.run { }\n" + write, naming: "a MainActor.run hop")
        fires("private func plainAppend(_ line: Data) throws",
              "private func plainAppend(_ line: Data) async throws", naming: "plainAppend(_:): declared async")
        fires("public func appendBatch", "nonisolated public func appendBatch", naming: "appendBatch(_:): declared nonisolated")
        fires("public func appendBatch", "@concurrent public func appendBatch", naming: "appendBatch(_:): declared nonisolated")
        fires("@MainActor\npublic final class JSONLAppendStore", "public final class JSONLAppendStore",
              naming: "JSONLAppendStore is not @MainActor")
        fires("public func appendSeal(at", "public func appendSealing(at", naming: "appendSeal(at:): not declared")
        // An await of a path function's name with labels it does not have
        // is a different function: not on the path.
        fires("if try await sealChain(docId: op.docId, by: said)",
              "if try await sealChain(docId: op.docId)", inB: false, naming: "append(_:): await on sealChain(docId:)")
        // A step taken off the path's async side and awaited anyway.
        fires("beforeChainedAppendForTesting?()", "await beforeChainedAppendForTesting?()", inB: false,
              naming: "append(_:): await on")
    }

    // MARK: - The reader

    /// Every reason the path in `sources` (file name → source) can suspend,
    /// as `Type.selector: reason`.
    static func offenders(path: [PathFunction], sources: [String: String]) -> [String] {
        var out: [String] = []
        let stripped = sources.mapValues(strip)
        for type in Set(path.map { "\($0.file)|\($0.type)" }).sorted() {
            let parts = type.split(separator: "|").map(String.init)
            if !isMainActorType(parts[1], in: stripped[parts[0]] ?? "") {
                out.append("\(parts[1]) is not @MainActor")
            }
        }
        var declared: [String: [Declaration]] = [:]
        for (file, source) in stripped { declared[file] = declarations(in: source) }
        let pathDeclarations: [(PathFunction, Declaration)] = path.compactMap { fn in
            let matches = (declared[fn.file] ?? []).filter { $0.selector == fn.selector }
            guard matches.count == 1 else {
                out.append("\(fn.type).\(fn.selector): \(matches.isEmpty ? "not declared" : "declared \(matches.count) times")")
                return nil
            }
            return (fn, matches[0])
        }
        for (fn, decl) in pathDeclarations {
            let name = "\(fn.type).\(fn.selector)"
            if decl.isAsync != fn.isAsync {
                out.append("\(name): declared \(decl.isAsync ? "async" : "sync"), the path says \(fn.isAsync ? "async" : "sync")")
            }
            if decl.modifiers.range(of: #"\bnonisolated\b|@concurrent\b"#, options: .regularExpression) != nil {
                out.append("\(name): declared nonisolated or @concurrent")
            }
            for (pattern, reason) in forbidden
            where decl.body.range(of: pattern, options: .regularExpression) != nil {
                out.append("\(name): \(reason)")
            }
            for awaited in awaitedChains(in: decl.body) {
                let onPath = !awaited.calls.isEmpty && awaited.calls.allSatisfy { call in
                    pathDeclarations.contains { $0.1.name == call.name && $0.1.accepts(call.labels) }
                }
                if !onPath { out.append("\(name): await on \(awaited.text)") }
            }
        }
        return out
    }

    struct Declaration {
        let name: String
        let params: [(label: String, hasDefault: Bool)]
        let modifiers: String
        let isAsync: Bool
        let body: String
        var selector: String { "\(name)(\(params.map { "\($0.label):" }.joined()))" }

        /// Whether a call with `labels` reaches this function: the labels in
        /// order, any parameter with a default left out.
        func accepts(_ labels: [String]) -> Bool {
            var j = 0
            for param in params {
                if j < labels.count, labels[j] == param.label { j += 1 } else if !param.hasDefault { return false }
            }
            return j == labels.count
        }
    }

    /// Comments and string literals blanked to spaces (newlines kept), so a
    /// forbidden word in prose or in a log line is not code.
    static func strip(_ source: String) -> String {
        let c = Array(source)
        var out: [Character] = []
        out.reserveCapacity(c.count)
        var i = 0
        func blank(_ ch: Character) { out.append(ch == "\n" ? "\n" : " ") }
        while i < c.count {
            if c[i] == "/", i + 1 < c.count, c[i + 1] == "/" {
                while i < c.count, c[i] != "\n" { blank(c[i]); i += 1 }
            } else if c[i] == "/", i + 1 < c.count, c[i + 1] == "*" {
                var depth = 0
                repeat {
                    if c[i] == "/", i + 1 < c.count, c[i + 1] == "*" { depth += 1; blank(c[i]); blank(c[i + 1]); i += 2; continue }
                    if c[i] == "*", i + 1 < c.count, c[i + 1] == "/" { depth -= 1; blank(c[i]); blank(c[i + 1]); i += 2; continue }
                    blank(c[i]); i += 1
                } while i < c.count && depth > 0
            } else if c[i] == "\"" {
                let triple = i + 2 < c.count && c[i + 1] == "\"" && c[i + 2] == "\""
                let quotes = triple ? 3 : 1
                for _ in 0..<quotes { blank(c[i]); i += 1 }
                while i < c.count {
                    if c[i] == "\\" { blank(c[i]); if i + 1 < c.count { blank(c[i + 1]) }; i += 2; continue }
                    if c[i] == "\"", !triple { blank(c[i]); i += 1; break }
                    if triple, c[i] == "\"", i + 2 < c.count, c[i + 1] == "\"", c[i + 2] == "\"" {
                        for _ in 0..<3 { blank(c[i]); i += 1 }
                        break
                    }
                    blank(c[i]); i += 1
                }
            } else {
                out.append(c[i]); i += 1
            }
        }
        return String(out)
    }

    /// `typeName`'s declaration carries `@MainActor` on its line or the
    /// attribute lines directly above.
    static func isMainActorType(_ typeName: String, in source: String) -> Bool {
        let lines = source.components(separatedBy: "\n")
        let header = #"\b(?:class|struct|enum)\s+"# + NSRegularExpression.escapedPattern(for: typeName) + #"\b"#
        guard let at = lines.firstIndex(where: { $0.range(of: header, options: .regularExpression) != nil })
        else { return false }
        var attributes = lines[at]
        var k = at - 1
        while k >= 0, lines[k].trimmingCharacters(in: .whitespaces).hasPrefix("@") {
            attributes += " " + lines[k]
            k -= 1
        }
        return attributes.range(of: #"@MainActor\b"#, options: .regularExpression) != nil
    }

    /// Every `func` in `source` (already stripped) with its parameters,
    /// modifiers, whether it is async, and its body.
    static func declarations(in source: String) -> [Declaration] {
        let c = Array(source)
        let ns = source as NSString
        let funcRE = try! NSRegularExpression(pattern: #"\bfunc\s+(\w+)\s*(?:<[^>(]*>)?\s*\("#)
        var out: [Declaration] = []
        // Character offsets: the source is converted to an Array<Character>,
        // so map NSRange (UTF-16) offsets through String.Index.
        for m in funcRE.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1))
            guard let openR = Range(NSRange(location: m.range.upperBound - 1, length: 1), in: source),
                  let startR = Range(NSRange(location: m.range.location, length: 0), in: source)
            else { continue }
            let open = source.distance(from: source.startIndex, to: openR.lowerBound)
            guard let close = matching(c, from: open, "(", ")") else { continue }
            let params = topLevelSplit(String(c[(open + 1)..<close])).compactMap { param -> (String, Bool)? in
                let p = param.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !p.isEmpty else { return nil }
                let label = String(p.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
                return (label, topLevelContains(p, "="))
            }
            // The signature runs to the body's `{`.
            var b = close + 1
            while b < c.count, c[b] != "{", c[b] != "}" { b += 1 }
            guard b < c.count, c[b] == "{", let end = matching(c, from: b, "{", "}") else { continue }
            let signature = String(c[(close + 1)..<b])
            // Modifiers: the declaration's line up to `func`, and the
            // attribute lines directly above it.
            let start = source.distance(from: source.startIndex, to: startR.lowerBound)
            var lineStart = start
            while lineStart > 0, c[lineStart - 1] != "\n" { lineStart -= 1 }
            var modifiers = String(c[lineStart..<start])
            var above = lineStart - 1
            while above > 0 {
                var s = above
                while s > 0, c[s - 1] != "\n" { s -= 1 }
                let prior = String(c[s..<above]).trimmingCharacters(in: .whitespaces)
                guard prior.hasPrefix("@") else { break }
                modifiers = prior + " " + modifiers
                above = s - 1
            }
            out.append(Declaration(
                name: name, params: params.map { (label: $0.0, hasDefault: $0.1) }, modifiers: modifiers,
                isAsync: signature.range(of: #"\basync\b"#, options: .regularExpression) != nil,
                body: String(c[(b + 1)..<end])))
        }
        return out
    }

    struct Call { let name: String; let labels: [String] }

    /// Each `await` in `body`: the chain of calls it awaits (`a(…).b(…)`,
    /// `self.`/`Self.` allowed in front), and its text. A chain that is not
    /// all calls (a property, a closure, `for await`) yields no calls.
    static func awaitedChains(in body: String) -> [(text: String, calls: [Call])] {
        let c = Array(body)
        var out: [(String, [Call])] = []
        let ns = body as NSString
        let re = try! NSRegularExpression(pattern: #"\bawait\b"#)
        for m in re.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
            guard let r = Range(NSRange(location: m.range.upperBound, length: 0), in: body) else { continue }
            var i = body.distance(from: body.startIndex, to: r.lowerBound)
            func skipSpace() { while i < c.count, c[i].isWhitespace { i += 1 } }
            func word() -> String {
                let s = i
                while i < c.count, c[i].isLetter || c[i].isNumber || c[i] == "_" { i += 1 }
                return String(c[s..<i])
            }
            skipSpace()
            let begin = i
            var mark = i
            if word() == "try" {
                if i < c.count, c[i] == "?" || c[i] == "!" { i += 1 }
                skipSpace()
            } else {
                i = mark
            }
            mark = i
            if ["self", "Self"].contains(word()), i < c.count, c[i] == "." { i += 1 } else { i = mark }
            var calls: [Call] = []
            var allCalls = true
            while true {
                let name = word()
                guard !name.isEmpty else { allCalls = false; break }
                skipSpace()
                guard i < c.count, c[i] == "(", let close = matching(c, from: i, "(", ")") else {
                    allCalls = false; break
                }
                let labels = topLevelSplit(String(c[(i + 1)..<close])).compactMap { arg -> String? in
                    let a = arg.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !a.isEmpty else { return nil }
                    let label = String(a.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
                    let rest = a.dropFirst(label.count).drop { $0.isWhitespace }
                    return !label.isEmpty && rest.first == ":" ? label : "_"
                }
                calls.append(Call(name: name, labels: labels))
                i = close + 1
                skipSpace()
                guard i < c.count, c[i] == "." else { break }
                i += 1
                skipSpace()
            }
            if allCalls {
                out.append((calls.map { "\($0.name)(\($0.labels.map { "\($0):" }.joined()))" }
                    .joined(separator: "."), calls))
            } else {
                // Not a chain of calls: the rest of the line says what it is.
                var e = begin
                while e < c.count, c[e] != "\n" { e += 1 }
                out.append((String(c[begin..<e]).trimmingCharacters(in: .whitespaces), []))
            }
        }
        return out
    }

    /// The index of the bracket closing the one at `open`.
    static func matching(_ c: [Character], from open: Int, _ l: Character, _ r: Character) -> Int? {
        var depth = 0
        var i = open
        while i < c.count {
            if c[i] == l { depth += 1 } else if c[i] == r { depth -= 1; if depth == 0 { return i } }
            i += 1
        }
        return nil
    }

    /// `text` split at commas outside any bracket.
    static func topLevelSplit(_ text: String) -> [String] {
        var parts: [String] = []
        var depth = 0
        var current = ""
        for ch in text {
            if "([{".contains(ch) { depth += 1 } else if ")]}".contains(ch) { depth -= 1 }
            if ch == ",", depth == 0 { parts.append(current); current = "" } else { current.append(ch) }
        }
        parts.append(current)
        return parts
    }

    /// Whether `ch` occurs in `text` outside any bracket.
    static func topLevelContains(_ text: String, _ ch: Character) -> Bool {
        var depth = 0
        for x in text {
            if "([{".contains(x) { depth += 1 } else if ")]}".contains(x) { depth -= 1 }
            if x == ch, depth == 0 { return true }
        }
        return false
    }
}
