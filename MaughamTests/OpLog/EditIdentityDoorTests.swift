import XCTest
@testable import MaughamCore
@testable import Maugham

/// **The identity door through a real `Document`** (recorded, not guessed,
/// plan 1 Task 3): `setFullText` takes its ids from the edits the editor
/// reported when there are any (`Document.chooseIdentities` →
/// `ParagraphEditIdentity.choose`), and from the word matcher otherwise,
/// counted by reason. Nothing in production reports edits yet (Task 4), so
/// every delivery there is the `.noReport` fallback, and behaves as before.
@MainActor
final class EditIdentityDoorTests: XCTestCase {

    /// The project's counter, as its session would hold it: every document
    /// in the project finds it by its folder, however it was loaded.
    private var counter: IdentityFallbackCounter!

    private func open(_ md: String) async throws -> Document {
        let (dir, url) = try makeTestProject(prefix: "door", initialMd: md)
        counter = IdentityFallbackCounter(projectRoot: dir, device: DeviceSlug.make(from: "test"))
        return try await Document.load(url: url, device: "test", session: "s", presenter: nil,
                                       burstIdle: .seconds(3600), burstMax: .seconds(3600))
    }

    private static let sixCuts = Array(repeating: "CUT TO:", count: 6).joined(separator: "\n\n")

    /// The edit that rewrites the fourth `CUT TO:` (select it, type).
    private static let fourthRewritten: (edit: CommittedEdit, text: String) = {
        var lines = Array(repeating: "CUT TO:", count: 6)
        lines[3] = "FADE OUT:"
        let start = 3 * ("CUT TO:".utf16.count + 2)
        return (CommittedEdit(range: start..<(start + 7), replacement: "FADE OUT:", act: .typing),
                lines.joined(separator: "\n\n"))
    }()

    // MARK: - The door's answer

    func test_withRecordedEdits_theSixCutToRewriteKeepsEveryIdAndWritesNoRemoval() async throws {
        let doc = try await open(Self.sixCuts)
        let ids = doc.sequence
        XCTAssertEqual(Set(ids).count, 6, "premise: six distinct ids")

        doc.recordCommittedEdit(Self.fourthRewritten.edit)
        doc.setFullText(Self.fourthRewritten.text)

        XCTAssertEqual(doc.sequence, ids, "the rewritten line keeps its own id, and every other line its own")
        XCTAssertEqual(doc.paragraphs[ids[3]], "FADE OUT:")
        XCTAssertEqual(doc.lastIdentityOutcome?.slots, ids.map { .kept($0) })
        XCTAssertEqual(counter.counts, [:], "the door chose; nothing fell back")

        try await doc.flushBurstNow()
        let removals = try await doc.opLog().flatMap { $0.removed ?? [] }
        XCTAssertEqual(removals.map(\.paragraphId), [], "no line was removed, so none is written as removed")
    }

    func test_withNoRecordedEdits_theAnswerIsTheMatchersAndIsCountedAsNoReport() async throws {
        let doc = try await open(Self.sixCuts)
        let ids = doc.sequence
        let parsed = ParagraphParser.parse(Self.fourthRewritten.text)
        let stripped = Dictionary(uniqueKeysWithValues: ids.map { ($0, doc.paragraphs[$0]!) })
        // The matcher's own answer, computed beside the door: FIFO by words.
        let expected = RenderFilter.restorePairs(
            priorByIdStripped: stripped, storedOrder: ids, displayParsed: parsed)

        doc.setFullText(Self.fourthRewritten.text)

        XCTAssertEqual(Array(doc.sequence[0..<3] + doc.sequence[4...]), Array(ids.prefix(5)),
                       "the fallback's look-alike answer, as before the door")
        XCTAssertEqual(doc.sequence.enumerated().filter { $0.offset != 3 }.map(\.element),
                       expected.enumerated().filter { $0.offset != 3 }.map(\.element.id))
        XCTAssertFalse(ids.contains(doc.sequence[3]), "the matcher mints the rewritten slot")
        XCTAssertEqual(counter.counts, ["noReport": 1])
        XCTAssertNil(doc.lastIdentityOutcome)
    }

    func test_aDeliveryThatChangesNothingIsNotCounted() async throws {
        let doc = try await open("One.\n\nTwo.")
        let ids = doc.sequence
        doc.setFullText(doc.displayText)
        XCTAssertEqual(doc.sequence, ids)
        XCTAssertEqual(counter.counts, [:])
    }

    func test_anInconsistentRecordFallsBackAndIsCountedAsInconsistent() async throws {
        let doc = try await open(Self.sixCuts)
        let ids = doc.sequence
        // The report says "FADE IN:"; the text says "FADE OUT:".
        doc.recordCommittedEdit(CommittedEdit(range: 27..<34, replacement: "FADE IN:", act: .typing))
        doc.setFullText(Self.fourthRewritten.text)

        XCTAssertEqual(counter.counts, ["inconsistent": 1])
        XCTAssertNil(doc.lastIdentityOutcome)
        XCTAssertFalse(ids.contains(doc.sequence[3]), "the matcher's answer, never the report's")
    }

    func test_recordedEditsAreConsumedByOneDeliveryOnly() async throws {
        let doc = try await open("One.\n\nTwo.")
        doc.recordCommittedEdit(CommittedEdit(range: 4..<4, replacement: "!", act: .typing))
        doc.setFullText("One.!\n\nTwo.")
        XCTAssertEqual(counter.counts, [:])
        doc.setFullText("One.!\n\nTwo.?")
        XCTAssertEqual(counter.counts, ["noReport": 1], "the first delivery's edits are not read again")
    }

    func test_aJoinsAbsorbedParagraphIsReadableAsTheLastOutcome() async throws {
        let doc = try await open("Upper.\n\nLower.")
        let ids = doc.sequence
        doc.recordCommittedEdit(CommittedEdit(range: 6..<8, replacement: " ", act: .typing))
        doc.setFullText("Upper. Lower.")
        XCTAssertEqual(doc.sequence, [ids[0]], "the upper paragraph survives a join")
        XCTAssertEqual(doc.lastIdentityOutcome?.absorbed,
                       [ParagraphEditIdentity.Join(from: ids[1], into: ids[0])])
    }

    /// **Task 5 flips this**: an undo that brings a deleted paragraph back is
    /// `.returned(id)`, and until `returnParagraph` exists the door mints it
    /// like any new paragraph.
    func test_aReturnedSlotIsMintedUntilTask5() async throws {
        let doc = try await open("Alpha.\n\nBeta.\n\nGamma.")
        let ids = doc.sequence
        doc.recordCommittedEdit(CommittedEdit(range: 6..<13, replacement: "", act: .typing))
        doc.setFullText("Alpha.\n\nGamma.")
        XCTAssertEqual(doc.sequence, [ids[0], ids[2]], "premise: Beta left")

        doc.recordCommittedEdit(CommittedEdit(range: 6..<6, replacement: "\n\nBeta.", act: .undo))
        doc.setFullText("Alpha.\n\nBeta.\n\nGamma.")

        XCTAssertEqual(doc.lastIdentityOutcome?.slots, [.kept(ids[0]), .returned(ids[1]), .kept(ids[2])],
                       "premise: the door knows Beta returned")
        XCTAssertEqual([doc.sequence[0], doc.sequence[2]], [ids[0], ids[2]])
        XCTAssertNotEqual(doc.sequence[1], ids[1], "until Task 5, a return is minted fresh")
        XCTAssertFalse(ids.contains(doc.sequence[1]))
        XCTAssertEqual(counter.counts, [:])
    }

    /// A paragraph that carries an inline task anchor (`<!--t-…-->` in
    /// `paragraphs`, never in the display): the door compares the display's
    /// words, so an edit elsewhere and one inside the task line are both
    /// chosen, never a silent `.staleBaseline`, and the anchor stays with its
    /// line.
    func test_aTaskParagraphsAnchorDoesNotMakeTheDoorFallBack() async throws {
        let doc = try await open("Alpha.\n\n- [ ] Buy milk\n\nGamma.")
        _ = doc.tasks(filter: TaskFilter(scope: .document(docId: doc.docId)))
        let ids = doc.sequence
        let anchored = try XCTUnwrap(doc.paragraphs[ids[1]])
        let anchor = try XCTUnwrap(anchored.range(of: #"<!--t-[0-9a-z]+-->"#, options: .regularExpression)
            .map { String(anchored[$0]) }, "premise: the task line carries its anchor: \(anchored)")
        XCTAssertEqual(doc.displayText, "Alpha.\n\n- [ ] Buy milk\n\nGamma.", "premise: the display has none")

        doc.recordCommittedEdit(CommittedEdit(range: 6..<6, replacement: "!", act: .typing))
        doc.setFullText("Alpha.!\n\n- [ ] Buy milk\n\nGamma.")
        doc.recordCommittedEdit(CommittedEdit(range: 23..<23, replacement: " now", act: .typing))
        doc.setFullText("Alpha.!\n\n- [ ] Buy milk now\n\nGamma.")

        XCTAssertEqual(counter.counts, [:], "both deliveries were chosen by the door")
        XCTAssertEqual(doc.lastIdentityOutcome?.slots, ids.map { .kept($0) })
        XCTAssertEqual(doc.sequence, ids)
        XCTAssertTrue(doc.paragraphs[ids[1]]?.contains(anchor) == true,
                      "the alignment keeps the anchor on its line: \(doc.paragraphs[ids[1]] ?? "nil")")
        XCTAssertEqual(doc.tasks(filter: TaskFilter(scope: .document(docId: doc.docId))).count, 1)
    }

    /// A new piece is an empty file: no paragraph is stored, none is shown,
    /// and the first character typed is chosen (a new paragraph), never
    /// counted as a stale baseline.
    func test_aNewEmptyPiecesFirstCharacterIsChosen() async throws {
        let doc = try await open("")
        XCTAssertEqual(doc.sequence, [], "premise: an empty piece stores no paragraph")
        XCTAssertEqual(doc.displayText, "")
        doc.recordCommittedEdit(CommittedEdit(range: 0..<0, replacement: "I", act: .typing))
        doc.setFullText("I")
        XCTAssertEqual(counter.counts, [:])
        XCTAssertEqual(doc.lastIdentityOutcome?.slots, [.new])
        XCTAssertEqual(doc.sequence.count, 1)

        // Every word deleted, then typed again: the same.
        doc.recordCommittedEdit(CommittedEdit(range: 0..<1, replacement: "", act: .typing))
        doc.setFullText("")
        doc.recordCommittedEdit(CommittedEdit(range: 0..<0, replacement: "A", act: .typing))
        doc.setFullText("A")
        XCTAssertEqual(counter.counts, [:])
    }

    // MARK: - Every document is counted, however it was loaded

    /// A Replace over a piece nobody has open (no `DocumentStore`, no
    /// editor) still counts its fallback in the project's counter.
    func test_aReplaceOverAClosedPieceCountsNoReport() async throws {
        let (dir, url) = try makeTestProject(prefix: "door-replace", initialMd: "The cat sat.\n\nThe dog ran.")
        _ = try await Document.load(url: url, device: "test", session: "seed", presenter: nil)
        counter = IdentityFallbackCounter(projectRoot: dir, device: DeviceSlug.make(from: "test"))
        let store = try await ProjectStore.load(from: dir)
        XCTAssertNil(store.documentStore, "premise: the piece is closed, and no store registers it")

        await store.performSearch(query: "cat", options: SearchOptions())
        let deadline = Date().addingTimeInterval(10)
        while store.currentSearch?.matchCount != 1, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let results = try XCTUnwrap(store.currentSearch)
        try await store.replaceAll(in: results, with: "fox")

        XCTAssertEqual(counter.counts, ["noReport": 1])
    }

    /// The counter is found by the project's folder whatever spelling reached
    /// it, so a document whose path runs through a symlink is counted too.
    func test_aDocumentReachedThroughASymlinkIsCountedInItsProject() async throws {
        let (dir, _) = try makeTestProject(prefix: "door-link", initialMd: "One.")
        let link = TestTemp.root.appendingPathComponent("door-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        counter = IdentityFallbackCounter(projectRoot: dir, device: DeviceSlug.make(from: "test"))
        let doc = try await Document.load(url: link.appendingPathComponent("manuscript/c1.md"),
                                          device: "test", session: "s", presenter: nil)
        doc.setFullText("One. Two.")
        XCTAssertEqual(counter.counts, ["noReport": 1])
    }

    // MARK: - Reseeding: the page changed outside the door

    /// A merge between two edits: the door's memory and any unconsumed report
    /// describe the page before it, so the undo the text view still holds
    /// falls back rather than choosing. B's change is the same length and
    /// outside the window A's delete re-split, so only the reseed can tell.
    func test_aMergeBetweenEditsReseeds() async throws {
        let rig = try await SyncRig.book("P1.\n\nP2.\n\nP3.\n\nP4.\n\nP5.", prefix: "door-merge")
        let a = rig.macs[0], b = rig.macs[1]
        counter = IdentityFallbackCounter(projectRoot: a.dir, device: DeviceSlug.make(from: "test"))
        let ids = a.doc.sequence

        a.doc.recordCommittedEdit(CommittedEdit(range: 3..<8, replacement: "", act: .typing))
        a.doc.setFullText("P1.\n\nP3.\n\nP4.\n\nP5.")
        XCTAssertEqual(a.doc.sequence, [ids[0], ids[2], ids[3], ids[4]], "premise: P2 left through the door")

        b.type("P5.", "P5!")
        try await b.flush()
        try b.send(to: a)
        // A report the editor made but no delivery consumed before the merge.
        a.doc.recordCommittedEdit(CommittedEdit(range: 0..<0, replacement: "x", act: .typing))
        try await a.merge()
        XCTAssertEqual(a.doc.displayText, "P1.\n\nP3.\n\nP4.\n\nP5!", "premise: the merge brought B's line")
        XCTAssertNil(a.doc.lastIdentityOutcome)

        a.doc.recordCommittedEdit(CommittedEdit(range: 3..<3, replacement: "\n\nP2.", act: .undo))
        a.doc.setFullText("P1.\n\nP2.\n\nP3.\n\nP4.\n\nP5!")
        XCTAssertEqual(counter.counts, ["staleBaseline": 1],
                       "the merge reseeded: the undo describes no edit the door holds, and the stale report is gone")
    }

    /// An order change no render announced is caught at the door.
    func test_anOrderChangedWithoutARenderReseedsAtTheDoor() async throws {
        let doc = try await open("Alpha.\n\nBeta.\n\nGamma.\n\nDelta.\n\nOmega.")
        let ids = doc.sequence
        doc.recordCommittedEdit(CommittedEdit(range: 6..<13, replacement: "", act: .typing))
        doc.setFullText("Alpha.\n\nGamma.\n\nDelta.\n\nOmega.")
        // Two paragraphs outside the window trade places in the order alone.
        doc.sequence = [ids[0], ids[2], ids[4], ids[3]]
        doc.paragraphs[ids[3]] = "Omega."
        doc.paragraphs[ids[4]] = "Delta."
        XCTAssertEqual(doc.displayText, "Alpha.\n\nGamma.\n\nDelta.\n\nOmega.", "premise: the page reads the same")

        doc.recordCommittedEdit(CommittedEdit(range: 6..<6, replacement: "\n\nBeta.", act: .undo))
        doc.setFullText("Alpha.\n\nBeta.\n\nGamma.\n\nDelta.\n\nOmega.")
        XCTAssertEqual(counter.counts, ["staleBaseline": 1])
    }

    /// An unannounced order change cannot hide behind a delivery with no
    /// edits and no change of text: the door reseeds at that delivery, so
    /// the next one's undo falls back.
    func test_anOrderChangedWithoutARenderIsCaughtEvenByADeliveryWithNoEdits() async throws {
        let doc = try await open("Alpha.\n\nBeta.\n\nGamma.\n\nDelta.\n\nOmega.")
        let ids = doc.sequence
        doc.recordCommittedEdit(CommittedEdit(range: 6..<13, replacement: "", act: .typing))
        doc.setFullText("Alpha.\n\nGamma.\n\nDelta.\n\nOmega.")
        doc.sequence = [ids[0], ids[2], ids[4], ids[3]]
        doc.paragraphs[ids[3]] = "Omega."
        doc.paragraphs[ids[4]] = "Delta."

        doc.setFullText(doc.displayText)
        XCTAssertEqual(counter.counts, [:], "premise: a delivery that changes nothing is not counted")

        doc.recordCommittedEdit(CommittedEdit(range: 6..<6, replacement: "\n\nBeta.", act: .undo))
        doc.setFullText("Alpha.\n\nBeta.\n\nGamma.\n\nDelta.\n\nOmega.")
        XCTAssertEqual(counter.counts, ["staleBaseline": 1])
    }

    func test_anUnchangedRenderKeepsTheMemory() async throws {
        let doc = try await open("Alpha.\n\nBeta.\n\nGamma.")
        let ids = doc.sequence
        doc.recordCommittedEdit(CommittedEdit(range: 6..<13, replacement: "", act: .typing))
        doc.setFullText("Alpha.\n\nGamma.")
        doc.recomputeDisplayText()
        doc.recordCommittedEdit(CommittedEdit(range: 6..<6, replacement: "\n\nBeta.", act: .undo))
        doc.setFullText("Alpha.\n\nBeta.\n\nGamma.")
        XCTAssertEqual(doc.lastIdentityOutcome?.slots[1], .returned(ids[1]))
        XCTAssertEqual(counter.counts, [:])
    }
}
