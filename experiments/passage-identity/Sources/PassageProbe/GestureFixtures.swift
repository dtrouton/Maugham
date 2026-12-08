import Foundation

private struct Mark<Anchor: Codable>: Codable {
    let anchor: Anchor
    let quote: String
    let context: String
}

// A small note policy for the prose fixtures. Compare the full paragraph(s)
// touched by the mark, so a join or split that preserves the words can still
// flag a note for review. The shipping parsers decide document-format rules.
private func context(in text: String, around range: Range<Int>) -> String {
    let body = text as NSString
    let before = NSRange(location: 0, length: range.lowerBound)
    let after = NSRange(location: range.upperBound, length: body.length - range.upperBound)
    let leftBreak = body.range(of: "\n\n", options: .backwards, range: before)
    let rightBreak = body.range(of: "\n\n", options: .literal, range: after)
    let start = leftBreak.location == NSNotFound ? 0 : NSMaxRange(leftBreak)
    let end = rightBreak.location == NSNotFound ? body.length : rightBreak.location
    return text.slice(start..<end)
}

// The identity model supplies placement. A reader can inspect a changed
// passage, while replacing words requires the original occurrence and quote.
private struct NoteVerdict {
    let stale: Bool
    let canSplice: Bool

    init<Anchor>(mark: Mark<Anchor>, placement: Placement, text: String) {
        guard case .exact(let range) = placement else {
            stale = true
            canSplice = false
            return
        }
        canSplice = text.slice(range).utf16.elementsEqual(mark.quote.utf16)
        stale = !canSplice || !context(in: text, around: range).utf16.elementsEqual(mark.context.utf16)
    }
}

private struct Fixture<D: PassageDocument> {
    var document: D
    var journal: Journal
    var head = 0
    init(_ initial: String) {
        document = D(initial)
        journal = Journal(original: initial)
    }

    func mark(_ range: Range<Int>) -> Mark<D.Anchor> {
        Mark(anchor: document.capture(range), quote: document.text.slice(range),
             context: context(in: document.text, around: range))
    }

    mutating func edit(_ edit: Edit, expect expected: String) throws {
        let step = journal.append(edit, after: head)
        document.apply(step.edit, revision: step.revision)
        head = step.revision
        try requireEqual(document.text, expected, "render after edit \(head)")
    }

    mutating func checkout(_ revision: Int) throws {
        head = revision
        document = try reopen()
    }

    func reopen() throws -> D {
        let bytes = try JSONEncoder().encode(journal)
        let read = try JSONDecoder().decode(Journal.self, from: bytes)
        return read.replay(D.self, at: head)
    }

    func check(_ mark: Mark<D.Anchor>, _ placement: Placement, stale: Bool, canSplice: Bool) throws {
        let bytes = try JSONEncoder().encode(mark)
        let restoredMark = try JSONDecoder().decode(Mark<D.Anchor>.self, from: bytes)
        for (view, savedMark) in [(document, mark), (try reopen(), restoredMark)] {
            let actual = view.resolve(savedMark.anchor)
            try requireEqual(view.text, document.text, "replayed manuscript")
            try requireEqual(view.originalText(savedMark.anchor), mark.quote, "Show original")
            try requireEqual(actual, placement, "live placement in \(D.self), revision \(head)")
            let verdict = NoteVerdict(mark: savedMark, placement: actual, text: view.text)
            try requireEqual(verdict.canSplice, canSplice, "suggestion write eligibility")
            try requireEqual(verdict.stale, stale, "note needs review")
        }
    }
}

private func duplicates<D: PassageDocument>(_ type: D.Type) throws {
    let transition = "CUT TO:"
    var lines = Array(repeating: transition, count: 6)
    let original = lines.joined(separator: "\n\n")
    var f = Fixture<D>(original)
    let fifth = f.mark(original.location(of: transition, occurrence: 5))
    let fourth = original.location(of: transition, occurrence: 4)
    lines[3] = "FADE OUT:"
    let revised = lines.joined(separator: "\n\n")
    try f.edit(.replace(fourth, lines[3]), expect: revised)
    try f.check(fifth, .exact(revised.location(of: transition, occurrence: 4)), stale: false, canSplice: true)
}

private func joinAndSplit<D: PassageDocument>(_ type: D.Type) throws {
    let left = "🎬 First cue."
    let right = "Next cue."
    let original = left + "\n\n" + right
    var f = Fixture<D>(original)
    let a = f.mark(original.location(of: "First"))
    let b = f.mark(original.location(of: "Next"))
    let joined = left + " " + right
    try f.edit(.replace(original.location(of: "\n\n"), " "), expect: joined)
    try f.check(a, .exact(joined.location(of: "First")), stale: true, canSplice: true)
    try f.check(b, .exact(joined.location(of: "Next")), stale: true, canSplice: true)
    let gap = left.utf16.count
    try f.edit(.replace(gap..<gap+1, "\n\n"), expect: original)
    try f.check(a, .exact(original.location(of: "First")), stale: false, canSplice: true)
    try f.check(b, .exact(original.location(of: "Next")), stale: false, canSplice: true)
}

private func keyScene<D: PassageDocument>(_ type: D.Type) throws {
    let line = "She kept the key."
    let intro = "He held out his hand."
    let end = "The lock clicked."
    let scene = [intro, line, end].joined(separator: "\n\n")
    var f = Fixture<D>(scene)
    let sentence = f.mark(scene.location(of: line))
    let kept = f.mark(scene.location(of: "kept"))
    // Transfer the separator before the passage along with its words.
    let source = scene.location(of: "\n\n" + line)
    let moved = [intro, end, line].joined(separator: "\n\n")
    try f.edit(.move(source, to: scene.utf16.count), expect: moved)
    try f.check(sentence, .exact(moved.location(of: line)), stale: false, canSplice: true)
    let gap = intro.utf16.count
    let copied = [intro, line, end, line].joined(separator: "\n\n")
    try f.edit(.replace(gap..<gap, "\n\n" + line), expect: copied)
    let copy = f.mark(copied.location(of: line))
    let originalOccurrence = copied.location(of: line, occurrence: 2)
    try f.check(sentence, .exact(originalOccurrence), stale: false, canSplice: true)
    let beforeRewrite = f.head
    let newLine = "Her fist stayed closed."
    let rewritten = [intro, line, end, newLine].joined(separator: "\n\n")
    try f.edit(.replace(originalOccurrence, newLine), expect: rewritten)
    let successor = rewritten.location(of: newLine)
    try f.check(sentence, .changed(successor), stale: true, canSplice: false)
    try f.check(kept, .changed(successor), stale: true, canSplice: false)
    try f.check(copy, .exact(rewritten.location(of: line)), stale: false, canSplice: true)
    let afterRewrite = f.head
    try f.checkout(beforeRewrite)
    try f.check(kept, .exact(copied.location(of: "kept", occurrence: 2)), stale: false, canSplice: true)
    try f.checkout(afterRewrite)
    try f.check(kept, .changed(successor), stale: true, canSplice: false)
}

private func deleteAndRetype<D: PassageDocument>(_ type: D.Type) throws {
    let original = "She kept the key."
    var f = Fixture<D>(original)
    let kept = f.mark(original.location(of: "kept"))
    try f.edit(.replace(0..<original.utf16.count, ""), expect: "")
    let deleted = f.head
    try f.check(kept, .missing, stale: true, canSplice: false)
    try f.checkout(0)
    try f.check(kept, .exact(original.location(of: "kept")), stale: false, canSplice: true)
    try f.checkout(deleted)
    try f.edit(.replace(0..<0, original), expect: original)
    try f.check(kept, .missing, stale: true, canSplice: false)
}

private func multipleRuns<D: PassageDocument>(_ type: D.Type) throws {
    var f = Fixture<D>("A🎬B")
    try f.edit(.replace(3..<3, "e\u{301}"), expect: "A🎬e\u{301}B")
    let span = f.mark(1..<5)
    try f.edit(.replace(1..<1, "["), expect: "A[🎬e\u{301}B")
    try f.edit(.replace(6..<6, "]"), expect: "A[🎬e\u{301}]B")
    try f.check(span, .exact(2..<6), stale: true, canSplice: true)
    try f.edit(.replace(4..<4, "+"), expect: "A[🎬+e\u{301}]B")
    try f.check(span, .changed(2..<7), stale: true, canSplice: false)
}

// Distinguish the two implemented representations. The single-range control
// has discarded the first fragment by the time the original pieces meet.
private func reunite<D: PassageDocument>(_ type: D.Type, retainsFragments: Bool) throws -> Placement {
    var f = Fixture<D>("abcdXY")
    let span = f.mark(0..<4)
    try f.edit(.move(2..<4, to: 6), expect: "abXYcd")
    try f.check(span, .missing, stale: true, canSplice: false)
    let separated = f.head
    try f.edit(.move(4..<6, to: 2), expect: "abcdXY")
    let result: Placement = retainsFragments ? .exact(0..<4) : .missing
    try f.check(span, result, stale: !retainsFragments, canSplice: retainsFragments)

    // Same resulting text and positions, but the right half was replaced by
    // a fresh copy before the move. Even a reassembled mark cannot authorize
    // a suggestion on these newly inserted words.
    try f.checkout(separated)
    try f.edit(.replace(4..<6, "cd"), expect: "abXYcd")
    try f.edit(.move(4..<6, to: 2), expect: "abcdXY")
    try f.check(span, retainsFragments ? .changed(0..<4) : .missing, stale: true, canSplice: false)
    return result
}

private func identicalSpelling<D: PassageDocument>(_ type: D.Type, retainsFragments: Bool) throws {
    let word = "kept"
    var f = Fixture<D>(word)
    let mark = f.mark(0..<4)
    try f.edit(.replace(2..<2, "x"), expect: "kexpt")
    try f.check(mark, .changed(0..<5), stale: true, canSplice: false)
    // Backspace is a new forward edit. All four original characters survived.
    try f.edit(.replace(2..<3, ""), expect: word)
    let restored: Placement = retainsFragments ? .exact(0..<4) : .changed(0..<4)
    try f.check(mark, restored, stale: !retainsFragments, canSplice: retainsFragments)

    // A real source replacement that happens to spell the same. Neither one
    // replaced character nor a whole retyped word is the original occurrence.
    try f.checkout(0)
    try f.edit(.replace(1..<2, "e"), expect: word)
    try f.check(mark, .changed(0..<4), stale: true, canSplice: false)
    try f.checkout(0)
    try f.edit(.replace(0..<4, word), expect: word)
    try f.check(mark, .changed(0..<4), stale: true, canSplice: false)
}

func runGestures<D: PassageDocument>(_ type: D.Type, retainsFragments: Bool) throws -> Placement {
    try duplicates(type)
    try joinAndSplit(type)
    try keyScene(type)
    try deleteAndRetype(type)
    try multipleRuns(type)
    let result = try reunite(type, retainsFragments: retainsFragments)
    try identicalSpelling(type, retainsFragments: retainsFragments)
    print("\(D.self): duplicate, join/split, move/copy/rewrite, undo/retype, Unicode, replay, source reunion and same-spelling controls passed; reunited mark = \(result)")
    return result
}
