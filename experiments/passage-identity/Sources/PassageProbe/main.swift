import Foundation

do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case []:
        _ = try runGestures(MappedDocument.self, retainsFragments: false)
        _ = try runGestures(SliceDocument.self, retainsFragments: true)
        try runOfflineProbe()
    case ["--benchmark"]:
        try runBenchmarks()
    case let args where args.count == 2 && args[0] == "--editor-session":
        try runEditorSession(args[1])
    case let args where (2...3).contains(args.count) && args[0] == "--session-cost":
        let count = args.count == 3 ? Int(args[2]) : 256
        guard let count, (1...4096).contains(count) else { throw CheckFailure("Mark count must be 1...4096") }
        try runSessionCost(model: args[1], markCount: count)
    case let args where args.count == 2 && args[0] == "--native-trace":
        try replayNativeTrace(with: MappedDocument.self, path: args[1])
        try replayNativeTrace(with: SliceDocument.self, path: args[1])
        try replayCommandTrace(with: MappedDocument.self, path: args[1])
        try replayCommandTrace(with: SliceDocument.self, path: args[1])
    default:
        throw CheckFailure("Usage: PassageProbe [--benchmark | --native-trace FILE | --editor-session FILE | --session-cost fragments|slices [MARK_COUNT]]")
    }
} catch {
    FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
    exit(1)
}
