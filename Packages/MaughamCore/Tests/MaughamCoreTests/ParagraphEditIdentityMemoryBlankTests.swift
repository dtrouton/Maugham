import XCTest
@testable import MaughamCore

/// `Memory.isBlank` is read off the memory's own state: every write that a
/// `reseed` would drop makes it false, and a `reseed` makes it true again.
/// The door skips a reseed only on a blank memory, so a write that left it
/// true would let a stale burst, cut or undo record outlive a change made
/// outside the door.
final class ParagraphEditIdentityMemoryBlankTests: XCTestCase {
    private typealias P = ParagraphEditIdentity.Paragraph
    private let paragraphs = [P(id: "a1b2", text: "One."), P(id: "c3d4", text: "Two.")]

    func test_aFreshOrReseededMemoryIsBlank() {
        var memory = ParagraphEditIdentity.Memory()
        XCTAssertTrue(memory.isBlank)
        memory.reseed(paragraphs)
        XCTAssertTrue(memory.isBlank, "a reseed leaves only the paragraph count")
    }

    func test_eachWriteMakesItNotBlankAndAReseedMakesItBlankAgain() {
        let writes: [(String, (inout ParagraphEditIdentity.Memory) -> Void)] = [
            ("burst", { $0.noteBurstStart(text: "One.\n\nTwo.") }),
            ("cut", { $0.noteCut(token: "t", paragraphs: [P(id: "a1b2", text: "One.")]) }),
        ]
        for (name, write) in writes {
            var memory = ParagraphEditIdentity.Memory()
            write(&memory)
            XCTAssertFalse(memory.isBlank, name)
            memory.reseed(paragraphs)
            XCTAssertTrue(memory.isBlank, "\(name), reseeded")
        }
    }

    func test_aChoiceFromEditsMakesItNotBlank() {
        var memory = ParagraphEditIdentity.Memory()
        let before = "One.\n\nTwo."
        let result = ParagraphEditIdentity.choose(
            before: paragraphs, beforeText: before,
            edits: [CommittedEdit(range: 4..<4, replacement: "x", act: .typing)],
            afterText: "One.x\n\nTwo.", preservesHeldBlankLines: false, memory: &memory)
        guard case .success = result else { return XCTFail("\(result)") }
        XCTAssertFalse(memory.isBlank, "a choice leaves its undo record and its freshness")
    }

    /// A boundary or a burst's end on a blank memory writes nothing a
    /// reseed would drop.
    func test_aBoundaryOrABurstEndOnABlankMemoryLeavesItBlank() {
        var memory = ParagraphEditIdentity.Memory()
        memory.noteUndoGroupBoundary()
        memory.noteBurstEnd()
        memory.release(reason: .caretLeft)
        XCTAssertTrue(memory.isBlank)
    }

    /// **Every stored field of `Memory`, as `isBlank` and
    /// `forgetTheEditorsStack` account for it.** Read by reflection, so a
    /// field added later fails here until it is named, with what `isBlank`
    /// checks of it and whether one editor's stack owns it.
    static let storedFields: [String: (isBlankChecks: Bool, editorsStack: Bool)] = [
        "expectedLength": (true, false),
        "expectedCount": (false, false),   // the count a reseed leaves: drops nothing when it misses
        "expectedWindow": (true, false),
        "undo": (true, true),
        "undoSize": (false, true),         // follows `undo`
        "groupOpen": (true, true),
        "groupBroken": (true, true),
        "redo": (true, true),
        "redoSize": (false, true),         // follows `redo`
        "cuts": (true, false),
        "held": (true, true),
        "burst": (true, true),
    ]

    func test_everyStoredFieldIsAccountedFor() {
        let fields = Mirror(reflecting: ParagraphEditIdentity.Memory()).children.compactMap(\.label)
        XCTAssertEqual(Set(fields), Set(Self.storedFields.keys),
                       "a stored field of Memory is not accounted for: name it in storedFields, and in isBlank "
                       + "and forgetTheEditorsStack as it needs")
    }

    /// Forgetting an editor's stack drops its burst, held line and undo, and
    /// keeps the cut markers.
    func test_forgettingAnEditorsStackKeepsTheCutMarkers() {
        var memory = ParagraphEditIdentity.Memory()
        memory.noteCut(token: "t", paragraphs: [P(id: "a1b2", text: "One.")])
        memory.noteBurstStart(text: "One.\n\nTwo.")
        _ = ParagraphEditIdentity.choose(
            before: paragraphs, beforeText: "One.\n\nTwo.",
            edits: [CommittedEdit(range: 4..<4, replacement: "x", act: .typing)],
            afterText: "One.x\n\nTwo.", preservesHeldBlankLines: false, memory: &memory)
        XCTAssertFalse(memory.undo.isEmpty)
        memory.forgetTheEditorsStack()
        XCTAssertTrue(memory.undo.isEmpty)
        XCTAssertTrue(memory.redo.isEmpty)
        XCTAssertNil(memory.burst)
        XCTAssertNil(memory.held)
        XCTAssertFalse(memory.groupOpen)
        XCTAssertEqual(memory.cuts.map(\.token), ["t"])
    }
}
