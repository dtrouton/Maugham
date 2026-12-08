import Foundation

private struct BenchmarkFixture {
    let journal: Journal
    let expected: String
    let originalRanges: [Range<Int>]
    let recentRanges: [Range<Int>]
    let finalRanges: [Range<Int>]
    let renderedBytesAcrossEdits: Int

    static let stepCount = 120
    static let recentDepth = stepCount - 8

    init(bytes: Int, paragraph: String) {
        // ASCII fixtures keep UTF-8 bytes and UTF-16 units equal. The gesture
        // suite exercises Unicode separately. Only setup constructs the oracle.
        let repeated = String(repeating: paragraph, count: bytes / paragraph.utf8.count + 1)
        let original = String(repeated.prefix(bytes))
        var journal = Journal(original: original)
        let oracle = NSMutableString(string: original)
        let ranges = [4, 9, 14, 19, 81, 86, 91, 96].map {
            let start = bytes * $0 / 100
            return start..<(start + 12)
        }
        func shifted(by delta: Int) -> [Range<Int>] {
            ranges.map { range in
                range.lowerBound < bytes / 2 ? range : (range.lowerBound + delta)..<(range.upperBound + delta)
            }
        }
        var recent = [Range<Int>]()
        var renderedBytes = 0
        for index in 0..<Self.stepCount {
            // Six editing locations in the middle half, with 20 nearby edits
            // at each. Two single-unit insertions for each one-unit replacement.
            let start = bytes / 4 + (index / 20) * (bytes / 13) + index % 20
            let replacing = index % 3 == 2
            let range = start..<(start + (replacing ? 1 : 0))
            let insertion = replacing ? "s" : "e"
            _ = journal.append(.replace(range, insertion), after: index)
            oracle.replaceCharacters(in: NSRange(range), with: insertion)
            renderedBytes += oracle.length
            if index + 1 == Self.recentDepth { recent = shifted(by: oracle.length - bytes) }
        }
        self.journal = journal
        expected = oracle as String
        originalRanges = ranges
        recentRanges = recent
        finalRanges = shifted(by: oracle.length - bytes)
        renderedBytesAcrossEdits = renderedBytes
    }
}

private func milliseconds<T>(_ work: () -> T) -> (Double, T) {
    let clock = ContinuousClock()
    let start = clock.now
    let value = work()
    let elapsed = start.duration(to: clock.now).components
    return (Double(elapsed.seconds) * 1e3 + Double(elapsed.attoseconds) / 1e15, value)
}

// Consume the complete String returned by each model's public rendering path.
// Computing a digest would add an unrelated linear scan to every timed step.
@inline(never) private func renderedByteCount(_ text: String) -> Int { text.utf8.count }

private func median(_ samples: [Double]) -> Double { samples.sorted()[samples.count / 2] }

private func benchmark<D: PassageDocument>(_ type: D.Type, _ fixture: BenchmarkFixture) throws {
    var edits = [Double](), editsWithRender = [Double](), replay = [Double]()
    var oldLookup = [Double](), recentLookup = [Double]()
    var anchorBytes = 0
    let journal = fixture.journal
    let depth = BenchmarkFixture.recentDepth
    let expectedPlacements = fixture.finalRanges.map(Placement.exact)
    // Warm up each implementation, then take five samples on the same input.
    for sample in 0...5 {
        var document = D(journal.original)
        let originals = fixture.originalRanges.map(document.capture)
        let (earlyMS, _) = milliseconds {
            for step in journal.steps.prefix(depth) { document.apply(step.edit, revision: step.revision) }
        }
        let recent = fixture.recentRanges.map(document.capture)
        let (lateMS, _) = milliseconds {
            for step in journal.steps.dropFirst(depth) { document.apply(step.edit, revision: step.revision) }
        }
        try requireEqual(document.text, fixture.expected, "Benchmark final manuscript")
        let (oldMS, oldResults) = milliseconds { originals.map(document.resolve) }
        let (recentMS, recentResults) = milliseconds { recent.map(document.resolve) }
        try requireEqual(oldResults, expectedPlacements, "Benchmark old mark ranges")
        try requireEqual(recentResults, expectedPlacements, "Benchmark recent mark ranges")
        if sample == 0 {
            // Both payloads carry the quotation, source revision, and the
            // information needed to place the mark after reopening the journal.
            anchorBytes = try JSONEncoder().encode(originals + recent).count
        }

        var eager = D(journal.original)
        let (renderMS, renderedBytes) = milliseconds {
            var bytes = 0
            for step in journal.steps {
                eager.apply(step.edit, revision: step.revision)
                bytes += renderedByteCount(eager.text)
            }
            return bytes
        }
        try requireEqual(renderedBytes, fixture.renderedBytesAcrossEdits, "Benchmark rendered every revision")
        let (replayMS, rebuilt) = milliseconds {
            journal.replay(type, at: journal.steps.count).text
        }
        try requireEqual(rebuilt, fixture.expected, "Benchmark replay and render")
        if sample > 0 {
            edits.append(earlyMS + lateMS)
            oldLookup.append(oldMS * 1000 / Double(originals.count))
            recentLookup.append(recentMS * 1000 / Double(recent.count))
            editsWithRender.append(renderMS)
            replay.append(replayMS)
        }
    }
    let values = [median(edits), median(editsWithRender), median(oldLookup), median(recentLookup), median(replay)]
    let row = values.map { String(format: "%.3f", $0) }.joined(separator: " | ")
    print("\(type) | \(row) | \(anchorBytes)")
}

func runBenchmarks() throws {
    let corpora = [
        ("Prose", 30_000, "The rain stopped just before she came to the door.\n\n"),
        ("Screenplay", 250_000, "INT. HALL - NIGHT\n\nANNA\nI know where the key is.\n\nCUT TO:\n\n")
    ]
    print("Medians of 5 samples after 1 warmup. 120 edits. Lookup costs per mark over 8 unchanged marks.")
    for (name, bytes, paragraph) in corpora {
        let fixture = BenchmarkFixture(bytes: bytes, paragraph: paragraph)
        let wireBytes = try JSONEncoder().encode(fixture.journal).count
        print("\(name) \(bytes) UTF-8 bytes; shared uncompressed JSON including the initial text: \(wireBytes) bytes.")
        print("Model | edit batch ms | edit + render every step ms | old mark µs | recent mark µs | replay + render ms | 16 anchors JSON bytes")
        try benchmark(MappedDocument.self, fixture)
        try benchmark(SliceDocument.self, fixture)
    }
}
