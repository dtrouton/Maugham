import Darwin
import Foundation

// The oracle knows the order of whole scenes and the spelling of each line.
// Every line repeats the passage "brass key". The expected placement comes
// from the scene's identity and position, including when spelling is unchanged.
private struct SessionScenes {
    static let count = 4096
    static let quote = "brass key"

    var order = Array(0..<count)
    var lines = (0..<count).map {
        "Scene " + String(format: "%04d", $0) + ". She put the brass key on the table and stepped into the hall.\n"
    }
    let lineLength: Int
    let quoteOffset: Int

    init() {
        lineLength = lines[0].utf16.count
        quoteOffset = lines[0].location(of: Self.quote).lowerBound
    }

    func render() -> String { order.map { lines[$0] }.joined() }

    func markRange(at slot: Int) -> Range<Int> {
        let start = slot * lineLength + quoteOffset
        return start..<(start + Self.quote.utf16.count)
    }

    mutating func changePunctuation(at slot: Int) -> (offset: Int, text: String) {
        let id = order[slot]
        let replacement = lines[id].hasSuffix(".\n") ? "?" : "."
        lines[id] = String(lines[id].dropLast(2)) + replacement + "\n"
        return ((slot + 1) * lineLength - 2, replacement)
    }
}

private func milliseconds(_ duration: Duration) -> Double {
    let parts = duration.components
    return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
}

private struct SessionCost<D: SessionDocument> {
    private var scenes = SessionScenes()
    private var document: D
    private var anchors: [Int: D.Anchor] = [:]
    private var retyped: Set<Int> = []
    private let markedScenes: [Int]
    private let editedScenes: [Int]
    private let rounds = 160

    private var revision = 0
    private var editTime = Duration.zero
    private var lookupTime = Duration.zero
    private var checkpointQueries = 0
    private var sampledFragments = 0

    init(markCount: Int) {
        let ids = (0..<markCount).map { $0 * SessionScenes.count / markCount }
        markedScenes = ids
        // The 32- and 256-mark trials edit the very same scenes. Additional
        // notes observe the identical history, so density is the only variable.
        let editedCount = min(32, markCount)
        editedScenes = (0..<editedCount).map { ids[$0 * markCount / editedCount] }
        document = D(scenes.render())
    }

    mutating func run() throws {
        // Three quarters of the marks predate all edits. The last quarter is
        // registered halfway through, against the draft then displayed.
        let earlyCount = max(1, markedScenes.count * 3 / 4)
        try addMarks(markedScenes.prefix(earlyCount))
        try checkpoint()
        for round in 0..<rounds {
            if round == rounds / 2 {
                try addMarks(markedScenes.dropFirst(earlyCount))
            }
            try editScene(round)
            if (round + 1).isMultiple(of: 20) { try checkpoint() }
        }
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw CheckFailure("getrusage failed") }
        print("\(D.self): \(SessionScenes.count * scenes.lineLength) bytes; \(earlyCount) initial / \(anchors.count) final marks; \(rounds) rounds; \(revision) edits")
        print("9 in-memory checkpoints; \(checkpointQueries) verified checkpoint placements; \(retyped.count) marks with an original character retyped")
        print(String(format: "Edit batch %.2f ms; checkpoint lookups %.2f ms", milliseconds(editTime), milliseconds(lookupTime)))
        print("Live fragments at end \(document.fragmentCount); highest sampled \(sampledFragments)")
        print("Process peak RSS \(usage.ru_maxrss) bytes (Darwin; includes runtime, fixture and temporary renders)")
    }

    private mutating func addMarks(_ ids: ArraySlice<Int>) throws {
        for id in ids {
            let slot = scenes.order.firstIndex(of: id)!
            let anchor = document.capture(scenes.markRange(at: slot))
            try requireEqual(document.originalText(anchor), SessionScenes.quote, "scene \(id) initial words")
            anchors[id] = anchor
        }
    }

    private mutating func apply(_ edit: Edit) {
        revision += 1
        let clock = ContinuousClock()
        let start = clock.now
        document.apply(edit, revision: revision)
        editTime += start.duration(to: clock.now)
    }

    private mutating func editScene(_ round: Int) throws {
        let available = editedScenes.filter { anchors[$0] != nil }
        let id = available[(round * 17) % available.count]
        let anchor = anchors[id]!
        let oldSlot = scenes.order.firstIndex(of: id)!
        let newSlot = (oldSlot + 1 + (round * 97) % (SessionScenes.count - 1)) % SessionScenes.count
        let width = scenes.lineLength
        let source = (oldSlot * width)..<((oldSlot + 1) * width)
        let destination = (newSlot > oldSlot ? newSlot + 1 : newSlot) * width
        apply(.move(source, to: destination))
        scenes.order.remove(at: oldSlot)
        scenes.order.insert(id, at: newSlot)

        let mark = scenes.markRange(at: newSlot)
        let suffix = (mark.upperBound - 3)..<mark.upperBound
        let end = SessionScenes.count * width
        apply(.move(suffix, to: end))
        try requireEqual(document.resolve(anchor), .missing, "split passage, round \(round)")
        sampledFragments = max(sampledFragments, document.fragmentCount)
        apply(.move((end - suffix.count)..<end, to: suffix.lowerBound))

        let middle = mark.lowerBound + 3
        apply(.replace(middle..<middle, "!"))
        try requireEqual(document.resolve(anchor), .changed(mark.lowerBound..<(mark.upperBound + 1)),
                         "interior insertion, round \(round)")
        apply(.replace(middle..<(middle + 1), ""))

        // The punctuation is in a different scene. Every eighth round, this
        // edit lands between cutting the end of the passage and pasting it back.
        let other = (newSlot + SessionScenes.count / 2) % SessionScenes.count
        let punctuation = scenes.changePunctuation(at: other)
        if round.isMultiple(of: 8) {
            let clock = ContinuousClock()
            revision += 1
            var start = clock.now
            let transfer = document.cut(suffix, revision: revision)
            editTime += start.duration(to: clock.now)
            let offset = punctuation.offset < suffix.lowerBound ? punctuation.offset : punctuation.offset - suffix.count
            apply(.replace(offset..<(offset + 1), punctuation.text))
            revision += 1
            start = clock.now
            document.paste(transfer, at: suffix.lowerBound, revision: revision)
            editTime += start.duration(to: clock.now)
        } else {
            apply(.replace(punctuation.offset..<(punctuation.offset + 1), punctuation.text))
        }
        if round.isMultiple(of: 11) {
            apply(.replace(mark.lowerBound..<(mark.lowerBound + 1), "b"))
            retyped.insert(id)
        }
        try requireEqual(document.resolve(anchor), retyped.contains(id) ? .changed(mark) : .exact(mark),
                         "reunited passage, round \(round)")
    }

    private mutating func checkpoint() throws {
        try requireEqual(document.text, scenes.render(), "checkpoint draft at revision \(revision)")
        var queries: [(D.Anchor, Placement)] = []
        for (slot, id) in scenes.order.enumerated() {
            guard let anchor = anchors[id] else { continue }
            let range = scenes.markRange(at: slot)
            queries.append((anchor, retyped.contains(id) ? .changed(range) : .exact(range)))
        }
        let clock = ContinuousClock()
        let start = clock.now
        let actual = queries.map { document.resolve($0.0) }
        lookupTime += start.duration(to: clock.now)
        try requireEqual(actual, queries.map(\.1), "all checkpoint marks at revision \(revision)")
        checkpointQueries += queries.count
        sampledFragments = max(sampledFragments, document.fragmentCount)
    }
}

func runSessionCost(model: String, markCount: Int = 256) throws {
    guard (1...SessionScenes.count).contains(markCount) else {
        throw CheckFailure("Session mark count must be 1...\(SessionScenes.count)")
    }
    switch model {
    case "fragments":
        var trial = SessionCost<FragmentDocument>(markCount: markCount)
        try trial.run()
    case "slices":
        var trial = SessionCost<SliceDocument>(markCount: markCount)
        try trial.run()
    default:
        throw CheckFailure("Session model must be fragments or slices")
    }
}
