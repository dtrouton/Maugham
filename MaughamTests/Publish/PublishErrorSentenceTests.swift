import XCTest
import MaughamCore
@testable import Maugham

/// Every error a compile, a republish, a preview, a sample or the desk's
/// Compile can stop on says a sentence, never its case name.
///
/// The compiler asks for the sentence: each `errorDescription` is a switch
/// with no `default`. The source asks for the case here: an error type or a
/// case that `errors` does not hold fails the first test.
final class PublishErrorSentenceTests: XCTestCase {

    /// File → one of every error it declares.
    private static let errors: [String: [any Error]] = [
        "Maugham/Publish/TectonicLocator.swift": [TectonicLocator.Error.notFound, TectonicLocator.Error.notExecutable],
        "Maugham/Publish/TectonicCache.swift": [TectonicCache.Error.noCachesDirectory],
        "Maugham/Publish/EPUBZipPackager.swift": [EPUBZipPackager.Error.zipFailed(exitCode: 14, stderr: "zip I/O error")],
        "Maugham/Publish/ZipArchive.swift": [ZipArchive.WriteError.tooLarge],
        "Maugham/Publish/DOCXPackage.swift": [DOCXPackage.PackageError.unrasterised("ab12.png")],
        "Maugham/Publish/PublicationSnapshotStore.swift": [
            PublicationSnapshotStore.Error.invalidSnapshotID("../x"),
            PublicationSnapshotStore.Error.pathTraversal(relativePath: "../x"),
        ],
        "Maugham/Publish/PublishStarter.swift": [
            PublishStarter.Error.alreadyInitialized, PublishStarter.Error.starterResourceMissing("template.tex"),
        ],
        "Maugham/Publish/SampleCompiler.swift": [
            SampleCompiler.Error.noLivePublishTree("Harbour"), SampleCompiler.Error.stagedPathEscapesTheScratch("a.tex"),
            SampleCompiler.Error.stagedFileMissing("a.tex"),
        ],
        "Maugham/Publish/PublicationStore.swift": [PublicationStore.ReadError.unreadableFile(name: "p.jsonl", underlying: "no")],
        "Maugham/Publish/Republisher.swift": [
            RepublishError.invalidSnapshotConfig("Its settings are wrong."),
            RepublishError.unreadableSnapshotConfig("Its settings can't be read."),
            RepublishError.unproducibleFormat("scroll"), RepublishError.wordIsNotRepublished,
        ],
        "Maugham/Publish/LanguageSet.swift": [LanguageSet.Invalid(message: "duplicate language 'es'")],
        "Maugham/Publish/PublishConfig.swift": [PublishFormatRefusal(raw: "scroll")],
        "Maugham/Publish/PDFCompiler.swift": [PDFCompiler.NoBodies()],
        "Maugham/Publish/EPUBCompiler.swift": [EPUBCompiler.NoBodies()],
        "Maugham/Publish/DOCXCompiler.swift": [DOCXCompiler.NoBodies()],
        "Maugham/Publish/PreviewCompiler.swift": [PreviewCompiler.UnpreviewableFormat(format: .docx)],
        "Maugham/Publish/PublishConfig+Imprints.swift": [
            PublishConfig.UnknownImprint(requested: "x", known: []),
            PublishConfig.ImprintResolutionFailure(imprint: "x", block: "metadata", reason: "is not valid"),
        ],
        "Maugham/Publish/BodyPlan.swift": [BodyPlan.NotRebindable(message: "this book has no languages")],
        "Maugham/Publish/EditionStatus.swift": [EditionStatus.ReadOptions.Unreadable()],
        "Maugham/Stores/SentCopyStore.swift": [SentCopyStore.WriteError.noFreeExportID("d1"), SentCopyStore.WriteError.exportIDTaken("d1")],
        "Maugham/Stores/DesignProposalStore.swift": [
            DesignProposalStore.StoreError.notFound(id: "p1"), DesignProposalStore.StoreError.promotionBackupStands(id: "p1"),
        ],
        "Packages/MaughamCore/Sources/MaughamCore/OpLogStore.swift": [
            OpLogStore.ReadError.unreadableFile(name: "a.jsonl", underlying: "no"),
            OpLogStore.ReadError.unlistableOpsDirectory(underlying: "no"),
            OpLogStore.ReadError.unlistableStreamDirectory(name: "inbox", underlying: "no"),
            OpLogStore.ReadError.streamMissingFromSweep(streamKey: "a"),
        ],
        "Packages/MaughamCore/Sources/MaughamCore/SafeRelativePath.swift": [
            SafeRelativePath.PathError.emptyPath, SafeRelativePath.PathError.absolutePath("a"),
            SafeRelativePath.PathError.emptyComponent("a"), SafeRelativePath.PathError.escapesRoot("a"),
            SafeRelativePath.PathError.notAPlainFileName("a"), SafeRelativePath.PathError.notADocId("a"),
        ],
    ]

    /// Error types that never reach one of those doors as they are.
    private static let notShown: [String: String] = [
        "JSONMergePatch.swift Error": "nothing throws it",
        "ZipArchive.swift ReadError": "only a writer's reference.docx is read, and the warning says so in its own words",
        "DOCXPackage.swift ReferenceUnusable": "its reason is part of that warning",
        "DOCXCompiler.swift RasterFailure": "its reason is part of a figure's own refusal",
        "ProposalPromotion.swift Error": "approving or reverting a design, not a compile; worded in `description`",
    ]

    // MARK: - Reading the declarations

    /// The error types `source` declares, with an enum's cases; a struct has none.
    private static func declared(in source: String) throws -> [(type: String, cases: [String]?)] {
        let code = String(decoding: SourceTree.mask(source), as: UTF8.self)
        let type = try NSRegularExpression(
            pattern: #"\b(enum|struct|class)\s+(\w+)\s*:([^{]*\b(?:Error|LocalizedError)\b[^{]*)\{"#)
        let one = try NSRegularExpression(pattern: #"(?m)^\s*(?:indirect\s+)?case\s+([a-z]\w*(?:\([^)]*\))?(?:\s*,\s*[a-z]\w*(?:\([^)]*\))?)*)\s*$"#)
        let name = try NSRegularExpression(pattern: #"([a-z]\w*)(?:\([^)]*\))?(?:\s*,\s*|$)"#)
        let text = code as NSString
        return type.matches(in: code, range: NSRange(location: 0, length: text.length)).map { match in
            // The type's own lines, without what its functions and nested types hold.
            var depth = 1, end = NSMaxRange(match.range), body = ""
            while end < text.length, depth > 0 {
                let character = text.substring(with: NSRange(location: end, length: 1))
                if character == "}" { depth -= 1 }
                if depth == 1 { body += character }
                if character == "{" { depth += 1 }
                end += 1
            }
            guard text.substring(with: match.range(at: 1)) == "enum" else {
                return (text.substring(with: match.range(at: 2)), nil)
            }
            let cases = one.matches(in: body, range: NSRange(location: 0, length: (body as NSString).length)).flatMap { line in
                let list = (body as NSString).substring(with: line.range(at: 1))
                return name.matches(in: list, range: NSRange(location: 0, length: (list as NSString).length))
                    .map { (list as NSString).substring(with: $0.range(at: 1)) }
            }
            return (text.substring(with: match.range(at: 2)), cases)
        }
    }

    /// `type` or `type.case`, as `declared` spells it.
    private static func name(of error: any Error) -> String {
        let type = String(describing: type(of: error))
        guard let shape = Mirror(reflecting: error).displayStyle, shape == .enum else { return type }
        return type + "." + caseName(of: error)
    }

    private static func caseName(of error: any Error) -> String {
        Mirror(reflecting: error).children.first?.label ?? "\(error)"
    }

    /// Why what the writer would read is not a sentence; nil when it is one.
    private static func fault(in error: any Error) -> String? {
        let said = error.refusalSentence.trimmingCharacters(in: .whitespaces)
        if !said.contains(" ") { return "\(name(of: error)): “\(said)” is not a sentence" }
        if Mirror(reflecting: error).displayStyle == .enum, said.hasPrefix(caseName(of: error)) { return "\(name(of: error)): says its case name" }
        if said.contains("The operation couldn") { return "\(name(of: error)): the system's filler" }
        return nil
    }

    // MARK: - The tests

    func test_everyErrorAPublishCanStopOnIsListedHere() throws {
        var files = try SourceTree.swiftFiles(under: "Maugham/Publish")
        files += Self.errors.keys.filter { !$0.hasPrefix("Maugham/Publish/") }
        var unused = Set(Self.notShown.keys)
        for file in files {
            var expected: Set<String> = []
            for (type, cases) in try Self.declared(in: SourceTree.read(file)) {
                let key = (file as NSString).lastPathComponent + " " + type
                if Self.notShown[key] != nil { unused.remove(key); continue }
                if let cases { expected.formUnion(cases.map { type + "." + $0 }) } else { expected.insert(type) }
            }
            XCTAssertEqual(Set((Self.errors[file] ?? []).map(Self.name)), expected, file)
        }
        XCTAssertEqual(unused, [], "a type that is gone needs no reason")
    }

    func test_everyErrorAPublishCanStopOnSaysASentence() {
        XCTAssertEqual(Self.errors.values.joined().compactMap(Self.fault), [])
    }

    /// The sentences written for the errors that had none: Maugham speaks, no
    /// path or identifier shows, and the raw value is still there for the log.
    func test_theSentencesAreForAWriter() {
        let worded = ["TectonicLocator", "TectonicCache", "EPUBZipPackager", "ZipArchive", "DOCXPackage",
                      "PublicationSnapshotStore", "PublishStarter"]
        for error in worded.flatMap({ Self.errors["Maugham/Publish/\($0).swift"] ?? [] }) {
            let said = error.refusalSentence
            XCTAssertTrue(said.contains("Maugham") && said.hasSuffix("."), said)
            XCTAssertNil(said.range(of: #"[/_\\]|\.\.|tectonic|zip|snapshot"#, options: [.regularExpression, .caseInsensitive]), said)
            XCTAssertTrue("\(error)".hasPrefix(Self.caseName(of: error)), "the raw value: \(error)")
        }
    }

    func test_plantedErrorsWithoutASentenceAreCaught() throws {
        enum Bare: Error { case notFound, broken(path: String) }
        enum Silent: LocalizedError { case notFound; var errorDescription: String? { nil } }
        enum Parrot: LocalizedError { case notFound; var errorDescription: String? { "notFound in the app" } }
        let planted: [any Error] = [Bare.notFound, Bare.broken(path: "a b"), Silent.notFound, Parrot.notFound]
        XCTAssertEqual(planted.compactMap(Self.fault).count, planted.count, "\(planted.map(Self.fault))")

        let found = try Self.declared(in: """
            enum Door {
                enum Shut: Swift.Error, LocalizedError {
                    case locked, stuck(by: String)
                    case gone // moved
                    enum Why: String { case rust }
                    var errorDescription: String? {
                        switch self {
                        case .locked: return "case closed"
                        case .stuck, .gone: return nil
                        }
                    }
                }
                struct Jammed: Error { let reason: String }
                enum Colour: String { case red }
            }
            """)
        XCTAssertEqual(found.map(\.type), ["Shut", "Jammed"])
        XCTAssertEqual(found.map(\.cases), [["locked", "stuck", "gone"], nil])
    }

    /// Claude reads a refused preview or republish through the tool handler.
    func test_aToolThatStopsOnOneSaysItsSentence() {
        let missing = TectonicLocator.Error.notFound
        XCTAssertEqual(MCPToolsCallHandler.toolErrorPayload(for: missing).message, missing.errorDescription)
    }
}
