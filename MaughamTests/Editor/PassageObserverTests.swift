import AppKit
import XCTest
@testable import Maugham

/// The experiment listens to character edits on the manuscript view. The
/// fixture supplies command identity; a native range and undo direction must
/// agree before it can transfer or restore any marked fragments.
@MainActor
private final class PassageStorageObserver: NSObject {
    enum Intent {
        case replace
        case cut(String, token: String)
        case paste(String, token: String?)
        case undo(String)
        case redo(String)
    }

    let index = PassageIndex()
    let storage: NSTextStorage
    let manager: UndoManager
    var expected: (range: NSRange, insertedLength: Int, intent: Intent)?
    private(set) var callbacks = 0
    private(set) var editorPayloadBytes = 0

    init(storage: NSTextStorage, manager: UndoManager) {
        self.storage = storage
        self.manager = manager
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(committed(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: storage)
    }

    func detach() { NotificationCenter.default.removeObserver(self) }

    func expect(_ old: NSRange, inserting length: Int, intent: Intent = .replace) {
        XCTAssertNil(expected, "Previous command emitted no confirmed edit")
        expected = (old, length, intent)
    }

    @objc private func committed(_ notification: Notification) {
        guard storage.editedMask.contains(.editedCharacters) else { return }
        defer { callbacks += 1 }
        guard let command = expected else { return XCTFail("Extra callback in the single-edit command fixture") }
        expected = nil
        let edited = storage.editedRange
        let removed = NSRange(location: edited.location, length: edited.length - storage.changeInLength)
        guard removed == command.range, edited.length == command.insertedLength else {
            return XCTFail("Storage does not confirm the command range: \(removed), insertion \(edited)")
        }
        let old = removed.location..<NSMaxRange(removed)
        // Only verified transfer / undo commands read manuscript characters.
        // Ordinary edits use the committed range and changeInLength alone.
        func confirmedText(_ payload: String) -> Bool {
            let result = storage.mutableString.substring(with: edited)
            editorPayloadBytes += 2 * edited.length
            return result.utf16.elementsEqual(payload.utf16)
        }
        switch command.intent {
        case .undo(let insertion):
            guard manager.isUndoing, confirmedText(insertion) else { return XCTFail("Unconfirmed undo") }
            index.undo()
        case .redo(let insertion):
            guard manager.isRedoing, confirmedText(insertion) else { return XCTFail("Unconfirmed redo") }
            index.redo()
        default:
            guard !manager.isUndoing, !manager.isRedoing else { return XCTFail("Unexpected undo direction") }
            index.beginGroup()
            defer { index.endGroup() }
            switch command.intent {
            case .replace:
                index.replace(old, insertedLength: edited.length)
            case .cut(let payload, let token):
                guard edited.length == 0, payload.utf16.count == old.count else { return XCTFail("Unconfirmed cut") }
                index.cut(old, text: payload, token: token)
            case .paste(let payload, let token):
                guard old.isEmpty, confirmedText(payload) else { return XCTFail("Unconfirmed paste") }
                index.paste(at: old.lowerBound, text: payload, token: token)
            case .undo, .redo:
                XCTFail("Unexpected undo in a forward group")
            }
        }
    }
}

@MainActor
final class PassageObserverTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        FontWarmup.ensure()
    }

    func test_nativeInterruptedMoveCopyAndUndo() async throws {
        let book = try await EditorIntegrationHarness.withRealDocument(initialText: "abcd tail", useManuscriptTextView: true)
        let view = try XCTUnwrap(book.harness.textView as? MaughamTextView)
        let manager = try XCTUnwrap(view.undoManager)
        manager.groupsByEvent = false
        view.smartInsertDeleteEnabled = false
        let observer = PassageStorageObserver(storage: try XCTUnwrap(view.textStorage), manager: manager)
        defer { observer.detach() }
        let index = observer.index
        index.register(1, range: 0..<4)
        index.register(2, range: 2..<4)
        let board = NSPasteboard(name: .init("indexed-passage-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let tokenType = NSPasteboard.PasteboardType("org.example.passage-index-transfer")
        func group(_ body: () -> Void) {
            view.breakUndoCoalescing()
            manager.beginUndoGrouping()
            body()
            manager.endUndoGrouping()
            XCTAssertNil(observer.expected)
        }
        func cut(_ r: NSRange, token: String) throws {
            view.setSelectedRange(r)
            board.declareTypes(view.writablePasteboardTypes, owner: nil)
            XCTAssertTrue(view.writeSelection(to: board, types: view.writablePasteboardTypes))
            board.addTypes([tokenType], owner: nil)
            XCTAssertTrue(board.setString(token, forType: tokenType))
            let payload = try XCTUnwrap(board.string(forType: .string))
            let readToken = try XCTUnwrap(board.string(forType: tokenType))
            observer.expect(r, inserting: 0, intent: .cut(payload, token: readToken))
            group { view.deleteBackward(nil) }
        }
        func paste(at pos: Int) throws {
            let r = NSRange(location: pos, length: 0)
            view.setSelectedRange(r)
            let payload = try XCTUnwrap(board.string(forType: .string))
            observer.expect(r, inserting: payload.utf16.count, intent: .paste(payload, token: board.string(forType: tokenType)))
            group { view.paste(from: board) }
        }
        func replace(_ r: NSRange, _ text: String) {
            view.setSelectedRange(r)
            observer.expect(r, inserting: text.utf16.count)
            group { view.insertText(text, replacementRange: r) }
        }
        try cut(NSRange(location: 2, length: 2), token: "first")
        XCTAssertEqual(index.placement(1), .changed(0..<2))
        XCTAssertEqual(index.placement(2), .missing)
        replace(NSRange(location: 7, length: 0), "!")
        try paste(at: 8)
        XCTAssertEqual(index.placement(1), .missing)
        XCTAssertEqual(index.placement(2), .exact(8..<10))
        try paste(at: 2)
        XCTAssertEqual(book.harness.boundValue, "abcd tail!cd")
        XCTAssertEqual(index.placement(1), .missing)
        XCTAssertEqual(index.placement(2), .exact(10..<12))
        replace(NSRange(location: 2, length: 2), "")
        try cut(NSRange(location: 8, length: 2), token: "second")
        try paste(at: 2)
        XCTAssertEqual(book.harness.boundValue, "abcd tail!")
        XCTAssertEqual(index.placement(1), .exact(0..<4))
        XCTAssertEqual(index.placement(2), .exact(2..<4))

        replace(NSRange(location: 2, length: 1), "c")
        XCTAssertEqual(index.placement(1), .changed(0..<4), "Retyped identical letter has fresh identity")
        observer.expect(NSRange(location: 2, length: 1), inserting: 1, intent: .undo("c"))
        manager.undo()
        XCTAssertEqual(index.placement(1), .exact(0..<4))
        observer.expect(NSRange(location: 2, length: 1), inserting: 1, intent: .redo("c"))
        manager.redo()
        XCTAssertEqual(index.placement(1), .changed(0..<4))
        XCTAssertEqual(book.harness.boundValue, "abcd tail!")
        XCTAssertNil(observer.expected)
        await book.documentStore.close()
    }

    private struct Corpus {
        let text: String
        let words: [Range<Int>]

        init() {
            var paragraphs: [String] = [], ranges: [Range<Int>] = [], offset = 0
            for paragraph in 0..<128 {
                let heading = "Room \(paragraph). "
                var line = heading
                offset += heading.utf16.count
                for _ in 0..<32 {
                    ranges.append(offset..<(offset + 3))
                    line += "key "
                    offset += 4
                }
                line += "End."
                paragraphs.append(line)
                offset += 6 // End. plus the blank line before the next room
            }
            text = paragraphs.joined(separator: "\n\n")
            words = ranges
        }
    }

    private struct Sample {
        let enabled: Bool
        let block: Int
        let count: Int
        let order: String
        let site: String
        let insertion: Bool
        let us: Double
        let work: PassageIndex.Work
    }

    func test_editToBindingCost() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MAUGHAM_PERF_FIXTURE"] == "1",
                          "Use TEST_RUNNER_MAUGHAM_PERF_FIXTURE=1 for the editor latency fixture")
        let corpus = Corpus()
        let mid = corpus.words.count / 2
        var samples = [Sample]()
        let configurations = [(0, "ordered"), (32, "ordered"), (256, "ordered"),
                              (4096, "ordered"), (4096, "alternating-ends")]
        for (count, order) in configurations {
            var finish: UInt64?
            var writes = 0
            var checkCallbackOrder: (() -> Void)?
            let book = try await EditorIntegrationHarness.withRealDocument(
                initialText: corpus.text, useManuscriptTextView: true, didWriteBinding: {
                    finish = DispatchTime.now().uptimeNanoseconds
                    writes += 1
                    checkCallbackOrder?()
                })
            let view = try XCTUnwrap(book.harness.textView as? MaughamTextView)
            let storage = try XCTUnwrap(view.textStorage)
            let manager = try XCTUnwrap(view.undoManager)
            manager.groupsByEvent = false
            book.harness.coordinator.restyleSettleDelayMs = 3_600_000
            book.documentStore.wordCountSettleDelay = .seconds(3600)
            let ids = count == 0 ? [] : Array(stride(from: 0, to: corpus.words.count, by: corpus.words.count / count))
            XCTAssertEqual(ids.count, count)
            let registration = order == "alternating-ends" ? ids.indices.map { i in
                ids[i.isMultiple(of: 2) ? i / 2 : ids.count - 1 - i / 2]
            } : ids
            for (block, enabled) in [false, true, true, false].enumerated() {
                XCTAssertEqual(book.harness.boundValue, corpus.text)
                manager.removeAllActions()
                let observer = enabled ? PassageStorageObserver(storage: storage, manager: manager) : nil
                if let index = observer?.index {
                    for id in registration { index.register(id, range: corpus.words[id]) }
                }
                for (site, offset) in [("prefix", 0), ("interior", corpus.words[mid].lowerBound + 1)] {
                    // Warm the exact edit path per block. Every pair returns to
                    // the same draft; both toggles execute the same commands.
                    for cycle in 0..<15 {
                        for inserting in [true, false] {
                            let r = NSRange(location: offset, length: inserting ? 0 : 1)
                            let replacement = inserting ? "x" : ""
                            view.setSelectedRange(r)
                            view.breakUndoCoalescing()
                            manager.beginUndoGrouping()
                            observer?.index.resetWork()
                            observer?.expect(r, inserting: inserting ? 1 : 0)
                            // Calibrate during warm-up. At the end of the binding setter
                            // the observer must have finished applying this storage edit.
                            if cycle == 0, let observer {
                                let completed = observer.callbacks
                                checkCallbackOrder = { XCTAssertEqual(observer.callbacks, completed + 1) }
                            }
                            finish = nil
                            writes = 0
                            let start = DispatchTime.now().uptimeNanoseconds
                            view.insertText(replacement, replacementRange: r)
                            checkCallbackOrder = nil
                            manager.endUndoGrouping()
                            let end = try XCTUnwrap(finish)
                            XCTAssertEqual(writes, 1)
                            XCTAssertNil(observer?.expected)
                            let work = observer?.index.work ?? PassageIndex.Work()
                            if cycle >= 2 {
                                samples.append(Sample(enabled: enabled, block: block, count: count, order: order,
                                                      site: site, insertion: inserting, us: Double(end-start) / 1000,
                                                      work: work))
                            }
                            // Outside the clock. Check every registered mark
                            // against fixed word coordinates in the fixture.
                            if cycle == 1, let index = observer?.index {
                                for id in ids {
                                    let original = corpus.words[id]
                                    let expected: PassageIndex.Placement
                                    if inserting, site == "interior", id == mid {
                                        expected = .changed(original.lowerBound..<(original.upperBound + 1))
                                    } else {
                                        let shift = inserting && offset < original.lowerBound ? 1 : 0
                                        expected = .exact((original.lowerBound + shift)..<(original.upperBound + shift))
                                    }
                                    XCTAssertEqual(index.placement(id), expected)
                                }
                            }
                            if enabled {
                                XCTAssertEqual(work.textUTF16BytesRead, 0)
                                XCTAssertEqual(work.textUTF16BytesRetained, 0)
                                XCTAssertEqual(work.textUTF16BytesCopied, 0)
                                XCTAssertEqual(work.marksVisited, site == "interior" && count > 0 ? 1 : 0)
                            }
                        }
                    }
                    XCTAssertEqual(book.harness.boundValue, corpus.text)
                }
                XCTAssertEqual(observer?.editorPayloadBytes ?? 0, 0)
                if let index = observer?.index {
                    for id in ids { XCTAssertEqual(index.placement(id), .exact(corpus.words[id])) }
                }
                observer?.detach()
            }
            await book.documentStore.close()
        }
        // Nearest rank p50 and p95 across two blocks per mode, 52 samples
        // per cell (26 insertions and 26 deletions). Keep raw values for noise.
        let header = "marks order site enabled samples p50_us p95_us max_leaf_marks max_nodes max_fragments max_index_UTF16_bytes_read max_index_UTF16_bytes_retained max_index_UTF16_bytes_copied"
        var lines = ["draft UTF-16 units \(corpus.text.utf16.count)", header]
        for (count, order) in configurations {
            for site in ["prefix", "interior"] {
                for enabled in [false, true] {
                    let cell = samples.filter { $0.count == count && $0.order == order && $0.site == site && $0.enabled == enabled }
                    XCTAssertEqual(cell.count, 52)
                    let times = cell.map(\.us).sorted()
                    let p50 = times[Int(ceil(Double(times.count) * 0.50)) - 1]
                    let p95 = times[Int(ceil(Double(times.count) * 0.95)) - 1]
                    let metrics = [cell.map(\.work.marksVisited).max()!, cell.map(\.work.indexNodesVisited).max()!,
                                   cell.map(\.work.fragmentsVisited).max()!, cell.map(\.work.textUTF16BytesRead).max()!,
                                   cell.map(\.work.textUTF16BytesRetained).max()!, cell.map(\.work.textUTF16BytesCopied).max()!]
                    lines.append("\(count) \(order) \(site) \(enabled) \(cell.count) " + String(format: "%.1f %.1f ", p50, p95)
                                 + metrics.map(String.init).joined(separator: " "))
                }
            }
        }
        let summary = XCTAttachment(string: lines.joined(separator: "\n"))
        summary.name = "passage-observer-summary.txt"
        summary.lifetime = .keepAlways
        add(summary)
        let raw = ["marks,order,site,enabled,block,inserting,microseconds"] + samples.map {
            "\($0.count),\($0.order),\($0.site),\($0.enabled),\($0.block),\($0.insertion)," + String(format: "%.3f", $0.us)
        }
        let attachment = XCTAttachment(string: raw.joined(separator: "\n"))
        attachment.name = "passage-observer-samples.csv"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
