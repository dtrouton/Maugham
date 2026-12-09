import XCTest

final class PassageIndexTests: XCTestCase {
    func test_registrationOrderChangesInteriorLookupCost() {
        let count = 4096
        let middle = count / 2
        func measure(_ ids: [Int], bulkLoad: Bool = false) -> PassageIndex.Work {
            let index = PassageIndex()
            let marks = ids.map { id in (id: id, range: (id * 8)..<(id * 8 + 3)) }
            if bulkLoad { index.loadMarks(marks) }
            else { for mark in marks { index.register(mark.id, range: mark.range) } }
            let start = middle * 8
            index.replace((start + 1)..<(start + 2), insertedLength: 1)
            XCTAssertEqual(index.placement(middle), .changed(start..<(start + 3)))
            XCTAssertEqual(index.placement(middle - 1), .exact((start - 8)..<(start - 5)))
            return index.work
        }
        let ordered = measure(Array(0..<count))
        let alternatingIDs = (0..<middle).flatMap { [$0, count - 1 - $0] }
        let interleaved = measure(alternatingIDs)
        let reopened = measure(alternatingIDs, bulkLoad: true)
        XCTAssertEqual(ordered.marksVisited, 1)
        XCTAssertEqual(interleaved.marksVisited, 1)
        XCTAssertEqual(ordered.fragmentsVisited, 1)
        XCTAssertEqual(interleaved.fragmentsVisited, 1)
        XCTAssertEqual(ordered.indexNodesVisited, 25)
        XCTAssertEqual(reopened.indexNodesVisited, ordered.indexNodesVisited)
        XCTAssertEqual(reopened.marksVisited, ordered.marksVisited)
        XCTAssertEqual(reopened.fragmentsVisited, ordered.fragmentsVisited)
        XCTAssertGreaterThan(interleaved.indexNodesVisited, count)
        print("PassageIndex interior edit, 4096 marks: document order \(ordered.indexNodesVisited) index nodes; "
              + "alternating ends \(interleaved.indexNodesVisited) nodes; one mark and fragment in either order.")
    }

    func test_bulkShiftAndSingleRewriteWithOverlappingSubtrees() {
        let index = PassageIndex()
        for id in 0..<4096 {
            let start = 10 + id * 8
            index.register(id, range: start..<(start + 3))
        }
        index.replace(0..<0, insertedLength: 2)
        XCTAssertEqual(index.work.indexNodesVisited, 1)
        XCTAssertEqual(index.work.marksVisited, 0)
        XCTAssertEqual(index.work.textUTF16BytesRead, 0)
        XCTAssertEqual(index.placement(0), .exact(12..<15))
        XCTAssertEqual(index.placement(4095), .exact(32772..<32775))

        index.register(4096, range: 12..<15)
        index.resetWork()
        index.replace(13..<14, insertedLength: 1)
        XCTAssertEqual(index.work.marksVisited, 2)
        XCTAssertEqual(index.work.fragmentsVisited, 2)
        XCTAssertEqual(index.placement(4096), .changed(12..<15))
        XCTAssertEqual(index.placement(0), .changed(12..<15))
        index.undo()
        XCTAssertEqual(index.placement(4096), .exact(12..<15))
        XCTAssertEqual(index.placement(0), .exact(12..<15))
        index.undo()
        XCTAssertEqual(index.placement(4096), .missing)
        XCTAssertEqual(index.placement(0), .exact(10..<13))
        index.redo()
        XCTAssertEqual(index.placement(4096), .exact(12..<15))
    }

    func test_interruptedCutRepeatedPasteAndSourceReunion() {
        // "abcd|tail". Register a second mark across the temporary "b|" seam.
        let index = PassageIndex()
        index.register(0, range: 0..<4)
        index.register(1, range: 2..<4)
        index.cut(2..<4, text: "cd", token: "one")
        index.register(2, range: 1..<3)
        index.replace(7..<7, insertedLength: 1)
        index.paste(at: 8, text: "cd", token: "one")
        XCTAssertEqual(index.placement(0), .missing)
        XCTAssertEqual(index.placement(1), .exact(8..<10))
        index.paste(at: 2, text: "cd", token: "one")
        XCTAssertEqual(index.placement(0), .missing)
        XCTAssertEqual(index.placement(1), .exact(10..<12))
        XCTAssertEqual(index.placement(2), .changed(1..<5))
        index.replace(2..<4, insertedLength: 0)
        XCTAssertEqual(index.placement(2), .exact(1..<3))
        index.beginGroup()
        index.cut(8..<10, text: "cd", token: "two")
        index.paste(at: 2, text: "cd", token: "two")
        index.endGroup()
        XCTAssertEqual(index.placement(0), .exact(0..<4))
        XCTAssertEqual(index.placement(1), .exact(2..<4))
        XCTAssertEqual(index.placement(2), .changed(1..<5))
        index.undo()
        XCTAssertEqual(index.placement(0), .missing)
        XCTAssertEqual(index.placement(1), .exact(8..<10))
        index.redo()
        XCTAssertEqual(index.placement(0), .exact(0..<4))
        XCTAssertEqual(index.work.textUTF16BytesRetained, 0)
        XCTAssertEqual(index.work.textUTF16BytesCopied, 16)
    }

    func test_changedClipboardPayloadConsumesToken() {
        let index = PassageIndex()
        index.register(0, range: 0..<1)
        index.cut(0..<1, text: "é", token: "one")
        index.paste(at: 0, text: "e\u{301}", token: "one")
        index.paste(at: 2, text: "é", token: "one")
        XCTAssertEqual(index.placement(0), .missing)
    }

    func test_redoneCutCanStillDeliverItsFirstVerifiedPaste() {
        // Cut the first letter of "aa". A later paste with the same bytes can
        // only claim that occurrence while the cut is actually applied.
        let index = PassageIndex()
        index.register(0, range: 0..<1)
        index.cut(0..<1, text: "a", token: "original")
        index.undo()
        XCTAssertEqual(index.placement(0), .exact(0..<1))
        index.redo()
        XCTAssertEqual(index.placement(0), .missing)
        index.paste(at: 1, text: "a", token: "original")
        XCTAssertEqual(index.placement(0), .exact(1..<2))

        // Undo the paste and the cut. Redoing the cut cannot renew a token
        // that already delivered its one move.
        index.undo()
        index.undo()
        index.redo()
        index.paste(at: 0, text: "a", token: "original")
        XCTAssertEqual(index.placement(0), .missing)
    }

    func test_pasteWhileCutIsUndoneCopiesAndNewCutSupersedesOlderToken() {
        let index = PassageIndex()
        index.register(0, range: 0..<1)
        index.cut(0..<1, text: "a", token: "first")
        index.undo()
        index.paste(at: 2, text: "a", token: "first")
        XCTAssertEqual(index.placement(0), .exact(0..<1))

        // Cut two identical letters. The second private clipboard payload
        // supersedes the first one even when both cuts are then undone.
        index.cut(0..<1, text: "a", token: "second")
        index.cut(0..<1, text: "a", token: "third")
        index.undo()
        index.undo()
        index.redo()
        index.paste(at: 1, text: "a", token: "second")
        XCTAssertEqual(index.placement(0), .missing)
    }
}
