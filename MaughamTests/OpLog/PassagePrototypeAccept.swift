import Foundation
import XCTest
@testable import Maugham
@testable import MaughamCore

/// Exercises the proposed placement rule on a disposable copy. The original
/// suggestion's paragraph is immutable today. Create a test suggestion at the
/// verified occurrence so the real Accept path performs the splice.
@MainActor
enum PassagePrototypeAccept {
    enum Outcome: String { case applied, review, gone, unknown }
    enum Failure: Error { case unexpectedSplice }

    static func apply(placement: PassageCrossBurstEvidence.Outcome, quote: String, replacement: String,
                      at burstID: String, in document: Document) async throws -> Outcome {
        guard let head = document.opLogSnapshot.last, head.opId == burstID, head.kind == .typingBurst,
              document.pending.isEmpty(), !document._orderingChangedSinceLoad else { return .unknown }
        switch placement {
        case .missing: return .gone
        case .unknown: return .unknown
        case .changed, .detached, .fragmented: return .review
        case .exact(let range):
            let draft = document.displayText
            guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= draft.utf16.count,
                  let span = Range(NSRange(range), in: draft),
                  draft[span].utf16.elementsEqual(quote.utf16),
                  let paragraph = document.paragraphRange(at: range.lowerBound),
                  range.upperBound <= NSMaxRange(paragraph.range),
                  let paragraphSpan = Range(paragraph.range, in: draft) else { return .review }

            let text = String(draft[paragraphSpan])
            // These specimens use plain paragraphs. A display/raw mismatch
            // needs its own offset mapping before it can authorize a splice.
            guard let raw = document.paragraphs[paragraph.id], raw.utf16.elementsEqual(text.utf16) else { return .review }
            let start = draft.distance(from: paragraphSpan.lowerBound, to: span.lowerBound)
            let local = start..<(start + quote.count)
            let anchor = SpanAnchorResolver.capture(in: text, range: local)
            guard SpanAnchorResolver.resolve(anchor: anchor, in: text) == local else { return .review }
            let id = try await document.addReviewerAnnotation(kind: .suggestedChange, paragraphId: paragraph.id,
                span: anchor, body: "Prototype verified placement", suggestedText: replacement, authorName: "Reader")
            try await document.acceptAnnotation(id: id)
            let expected = draft.replacingCharacters(in: span, with: replacement)
            guard document.displayText.utf16.elementsEqual(expected.utf16) else { throw Failure.unexpectedSplice }
            return .applied
        }
    }
}

enum PassagePrototypeMeasurement {
    static func measure<T>(_ action: () throws -> T) rethrows -> (value: T, milliseconds: Double) {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try action()
        return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
    }

    static func format(_ milliseconds: Double) -> String {
        String(format: "%.3f", milliseconds)
    }
}

@MainActor
final class PassagePrototypeAcceptTests: PassageProjectTestCase {
    func test_aVerifiedRangeCannotAuthorizeADifferentWordOrAnUnflushedRetype() async throws {
        let writer = LocalIdentities.softwareForTesting()
        let seed = try await makeMarkedSeed(original: "A key.", firstParagraphRange: 2..<5,
                                            body: "Use latch", replacement: "latch", writer: writer)
        let doc = try await DocumentStore.loadManuscript(path: path, url: seed.appendingPathComponent(path),
            actor: .author, session: "prototype-accept", presenter: nil, through: nil)
        doc.setFullText("A key. Again.")
        try await doc.flushBurstNow()
        let burstID = try XCTUnwrap(doc.opLogSnapshot.last?.opId)
        let ops = doc.opLogSnapshot
        let wrongWord = try await PassagePrototypeAccept.apply(placement: .exact(2..<5), quote: "pin",
            replacement: "latch", at: burstID, in: doc)
        XCTAssertEqual(wrongWord, .review)
        let oldRevision = try await PassagePrototypeAccept.apply(placement: .exact(2..<5), quote: "key",
            replacement: "latch", at: ops[0].opId, in: doc)
        XCTAssertEqual(oldRevision, .unknown)
        doc.setFullText("A . Again.")
        doc.setFullText("A key. Again.")
        let pendingRevision = try await PassagePrototypeAccept.apply(placement: .exact(2..<5), quote: "key",
            replacement: "latch", at: burstID, in: doc)
        XCTAssertEqual(pendingRevision, .unknown)
        XCTAssertEqual(doc.displayText, "A key. Again.")
        XCTAssertEqual(doc.opLogSnapshot, ops)
        await doc.close()
    }
}
