import Foundation

// A separate merge experiment. Both trackers receive the same operations from
// this policy; neither tracker establishes causality or authorizes a peer.
private enum AdmittedBase {
    case available(revision: Int, text: String)
    case missing
    case held
}

private struct PeerEdit: Equatable {
    let id: Int
    let parent: Int
    let range: Range<Int>
    let replacement: String

    var edit: Edit { .replace(range, replacement) }
}

private enum MergeReading: Equatable {
    case waitingForBase
    case draft(String)
    case choice(range: Range<Int>, base: String, alternatives: [Alternative])

    struct Alternative: Equatable {
        let revision: Int
        let text: String
    }
}

private func reconcileSiblings<D: PassageDocument>(
    _ deliveries: [PeerEdit], base: AdmittedBase, using type: D.Type
) throws -> MergeReading {
    // The prototype takes the result of admission as input. Returning here
    // exposes no descendant words, even when a child carries the full passage.
    guard case .available(let parent, let text) = base else { return .waitingForBase }
    guard deliveries.allSatisfy({ $0.parent == parent }) else { return .waitingForBase }
    var unique = [Int: PeerEdit]()
    for change in deliveries {
        if let seen = unique[change.id], seen != change {
            throw CheckFailure("Divergent edits share a revision ID")
        }
        unique[change.id] = change
    }
    let edits = unique.values.sorted { $0.id < $1.id }
    guard edits.count == 2 else { throw CheckFailure("The offline fixture requires exactly two siblings") }
    for change in edits {
        guard change.range.lowerBound >= 0, change.range.upperBound <= text.utf16.count,
              Range(NSRange(change.range), in: text) != nil else {
            throw CheckFailure("Invalid base-relative range")
        }
    }
    let a = edits[0].range, b = edits[1].range
    // Inserting strictly inside another edit's removed text competes with it.
    // At either outside edge the two changes compose with a defined affinity.
    let compete: Bool
    if a.isEmpty || b.isEmpty {
        let insertion = a.isEmpty ? a : b
        let other = a.isEmpty ? b : a
        compete = other.lowerBound < insertion.lowerBound && insertion.lowerBound < other.upperBound
    } else {
        compete = a.overlaps(b)
    }
    if compete {
        let span = min(a.lowerBound, b.lowerBound)..<max(a.upperBound, b.upperBound)
        let alternatives = edits.map { change -> MergeReading.Alternative in
            var branch = D(text)
            branch.apply(change.edit, revision: change.id)
            let end = span.upperBound + change.replacement.utf16.count - change.range.count
            return .init(revision: change.id, text: branch.text.slice(span.lowerBound..<end))
        }
        return .choice(range: span, base: text.slice(span), alternatives: alternatives)
    }

    // Applying right to left keeps offsets in the common base valid. At a
    // shared start, replace before inserting. At a shared gap, greater ID is
    // inserted first, leaving siblings in ascending ID order on the page.
    let applicationOrder = edits.sorted { left, right in
        if left.range.lowerBound != right.range.lowerBound {
            return left.range.lowerBound > right.range.lowerBound
        }
        if left.range.isEmpty != right.range.isEmpty { return !left.range.isEmpty }
        return left.id > right.id
    }
    var document = D(text)
    for change in applicationOrder { document.apply(change.edit, revision: change.id) }
    return .draft(document.text)
}

func runOfflineProbe() throws {
    let parent = 10
    func peer(_ id: Int, _ range: Range<Int>, _ value: String) -> PeerEdit {
        PeerEdit(id: id, parent: parent, range: range, replacement: value)
    }
    func check(_ label: String, _ base: AdmittedBase, _ left: PeerEdit, _ right: PeerEdit,
               _ expected: MergeReading) throws {
        // Duplicate both records on opposite sides of a replay so tie-breaking
        // or a double insertion cannot pass merely by sharing arrival order.
        for order in [[left, right], [right, left], [left, right, left], [right, left, right]] {
            try requireEqual(try reconcileSiblings(order, base: base, using: MappedDocument.self),
                             expected, "mapped offline: " + label)
            try requireEqual(try reconcileSiblings(order, base: base, using: SliceDocument.self),
                             expected, "slice offline: " + label)
        }
        print("  PASS offline · " + label)
    }
    let blocks = AdmittedBase.available(revision: parent, text: "A\n\nB")
    try check("independent insertions", blocks, peer(11, 3..<3, "X\n\n"), peer(12, 4..<4, "\n\nY"),
              .draft("A\n\nX\n\nB\n\nY"))
    try check("same gap, stable ID order", blocks, peer(11, 3..<3, "X\n\n"), peer(12, 3..<3, "Y\n\n"),
              .draft("A\n\nX\n\nY\n\nB"))
    let prose = AdmittedBase.available(revision: parent, text: "He sat. It rained.")
    try check("disjoint sentence edits", prose, peer(11, 0..<2, "She"), peer(12, 11..<17, "snowed"),
              .draft("She sat. It snowed."))

    let verb = 3..<8
    let phrase = AdmittedBase.available(revision: parent, text: "He waits.")
    let left = peer(11, verb, "runs"), right = peer(12, verb, "stays")
    try check("competing rewrites retain both readings", phrase, left, right,
              .choice(range: verb, base: "waits", alternatives: [
                .init(revision: left.id, text: "runs"), .init(revision: right.id, text: "stays")
              ]))
    try check("deletion versus rewrite", phrase, peer(11, verb, ""), right,
              .choice(range: verb, base: "waits", alternatives: [
                .init(revision: 11, text: ""), .init(revision: right.id, text: "stays")
              ]))
    try check("missing base waits", .missing, left, right, .waitingForBase)
    try check("held base waits", .held, left, right, .waitingForBase)
}
