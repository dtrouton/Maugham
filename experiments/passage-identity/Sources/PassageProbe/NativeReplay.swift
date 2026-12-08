import Foundation

private struct NativeScene: Decodable {
    let name: String
    let initial: String
    let steps: [Gesture]
    struct Gesture: Decodable {
        let name: String
        let before: String
        let after: String
        let committed: [Change]
        let proposed: [Proposal]
    }
    struct Change: Decodable {
        let location: Int
        let length: Int
        let removed: String
        let inserted: String
    }
    struct Proposal: Decodable {
        let location: Int
        let length: Int
        let replacement: String?
    }
}

// Prefer a precisely proposed single change only when the storage snapshot
// confirms it byte-for-byte. This isolates the scope question. Gesture
// provenance (cut tokens, undo groups and IME commits) is a separate input.
private func replacements(for gesture: NativeScene.Gesture, precise: Bool) throws -> [Edit] {
    var text = gesture.before
    var output: [Edit] = []
    for sample in gesture.committed {
        let length = text.utf16.count
        guard sample.location >= 0, sample.location <= length,
              sample.length >= 0, sample.length <= length - sample.location else {
            throw CheckFailure("Invalid native range in \(gesture.name)")
        }
        let r = sample.location..<sample.location + sample.length
        guard text.slice(r).utf16.elementsEqual(sample.removed.utf16) else {
            throw CheckFailure("Removed text disagrees with the trace in \(gesture.name)")
        }
        text = (text as NSString).replacingCharacters(in: NSRange(r), with: sample.inserted)
        output.append(.replace(r, sample.inserted))
    }
    try requireEqual(Array(text.utf8), Array(gesture.after.utf8), "native edits reproduce \(gesture.name)")
    if precise, output.count == 1, gesture.proposed.count == 1,
       let proposal = gesture.proposed.first, let insert = proposal.replacement {
        let ns = gesture.before as NSString
        if proposal.location >= 0, proposal.location <= ns.length,
           proposal.length >= 0, proposal.length <= ns.length - proposal.location {
            let proposed = proposal.location..<proposal.location + proposal.length
            let candidate = ns.replacingCharacters(in: NSRange(proposed), with: insert)
            if candidate.utf8.elementsEqual(gesture.after.utf8) { return [.replace(proposed, insert)] }
        }
    }
    return output
}

func replayNativeTrace<D: PassageDocument>(with type: D.Type, path: String) throws {
    let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
    let scenes = try JSONDecoder().decode([NativeScene].self, from: bytes)
    guard !scenes.isEmpty else { throw CheckFailure("The native input trace is empty") }
    var events = 0
    var refined = 0
    for scene in scenes {
        var raw = D(scene.initial)
        var precise = D(scene.initial)
        var revision = 0
        let newlineProbe = scene.initial == "🎬 CUT TO:\nCUT TO:\nTAIL"
            && scene.steps.first?.after == "🎬 CUT TO:\nFADE OUT:\nTAIL"
        let seam = newlineProbe ? scene.initial.location(of: "\n", occurrence: 2) : nil
        let rawAnchor = seam.map(raw.capture)
        let preciseAnchor = seam.map(precise.capture)
        for (i, gesture) in scene.steps.enumerated() {
            try requireEqual(raw.text, gesture.before, "gesture start")
            let rawEdits = try replacements(for: gesture, precise: false)
            let preciseEdits = try replacements(for: gesture, precise: true)
            if preciseEdits != rawEdits { refined += 1 }
            try requireEqual(rawEdits.count, preciseEdits.count, "one corresponding range per callback")
            for (a, b) in zip(rawEdits, preciseEdits) {
                revision += 1
                raw.apply(a, revision: revision)
                precise.apply(b, revision: revision)
            }
            events += rawEdits.count
            try requireEqual(raw.text, gesture.after, "raw gesture render")
            try requireEqual(precise.text, gesture.after, "refined gesture render")
            if i == 0, let rawAnchor, let preciseAnchor {
                let newline = gesture.after.location(of: "\n", occurrence: 2)
                try requireEqual(precise.resolve(preciseAnchor), .exact(newline), "untouched newline")
                print("\(D.self) newline after rewritten transition: storage=\(raw.resolve(rawAnchor)); verified delegate=\(precise.resolve(preciseAnchor))")
            }
        }
    }
    print("\(D.self) replayed \(events) actual AppKit deltas from \(scenes.count) scenes; steps refined using a verified delegate replacement: \(refined).")
}
