import Foundation

do {
    switch Array(CommandLine.arguments.dropFirst()) {
    case []:
        _ = try runGestures(MappedDocument.self, retainsFragments: false)
        _ = try runGestures(SliceDocument.self, retainsFragments: true)
        try runOfflineProbe()
    case ["--benchmark"]:
        try runBenchmarks()
    case let args where args.count == 2 && args[0] == "--native-trace":
        try replayNativeTrace(with: MappedDocument.self, path: args[1])
        try replayNativeTrace(with: SliceDocument.self, path: args[1])
        try replayCommandTrace(with: MappedDocument.self, path: args[1])
        try replayCommandTrace(with: SliceDocument.self, path: args[1])
    default:
        throw CheckFailure("Usage: PassageProbe [--benchmark | --native-trace FILE]")
    }
} catch {
    FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
    exit(1)
}
