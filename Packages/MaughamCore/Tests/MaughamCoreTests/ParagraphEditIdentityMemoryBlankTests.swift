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
}
