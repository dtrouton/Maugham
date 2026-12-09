import Foundation
import XCTest
@testable import MaughamCore

final class PassageCrossBurstEvidenceTests: XCTestCase {
    private typealias Evidence = PassageCrossBurstEvidence

    /// Independent coordinates: the opening contains an emoji paragraph, then
    /// "key.". The cut removes UTF-16 units 4..<7. The paste puts them at 2..<5.
    private struct Fixture {
        // Document derivation folds in op-ID order.
        static let cutID = "01HQ8K2M9N4P5R6S8T0V2W3X43"
        static let pasteID = "01HQ8K2M9N4P5R6S8T0V2W3X44"

        let author = DeviceIdentity.softwareForTesting()
        let cutTimeline: Evidence.Timeline
        let pasteTimeline: Evidence.Timeline
        let unrelatedTimeline: Evidence.Timeline
        let cut = Evidence.Edit(kind: .cut, location: 4, removed: "key", inserted: "", token: "transfer")
        let paste = Evidence.Edit(kind: .paste, location: 2, removed: "", inserted: "key", token: "transfer")

        init() throws {
            let doc = "draft"
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
            let writer = author
            var stream = Data()
            var previous = OpLogChain.genesis
            var number = 0
            func append(_ id: String, _ kind: OpKind, _ changes: [Op.ParagraphChange],
                        sequence: [String]? = nil, provenance: Op.Provenance? = nil) throws {
                number += 1
                let at = Date(timeIntervalSince1970: TimeInterval(number))
                let op = Op(opId: id, docId: doc, at: at, device: writer.deviceId, session: "test", kind: kind,
                            changes: changes, sequence: sequence, provenance: provenance)
                let line = OpLogChain.chainedLine(elementJSON: try encoder.encode(op), prev: previous)
                let seal = try OpLogChain.Seal.line(head: OpLogChain.lineHash(line), identity: writer, at: at)
                stream += line + Data([10]) + seal + Data([10])
                previous = OpLogChain.lineHash(seal)
            }
            try append("01HQ8K2M9N4P5R6S8T0V2W3X41", .bootstrap, [.init(paragraphId: "ab12", prior: nil, next: "🔦"),
                                               .init(paragraphId: "cd34", prior: nil, next: "key.")],
                       sequence: ["ab12", "cd34"])
            try append("01HQ8K2M9N4P5R6S8T0V2W3X42", .claudeSuggestion, [.init(paragraphId: "cd34", prior: "key.", next: "latch")],
                       provenance: .init(spanQuote: "key", spanPrefix: "", spanSuffix: ".", spanPosHint: 0))
            try append(Fixture.cutID, .typingBurst, [.init(paragraphId: "cd34", prior: "key.", next: ".")])
            cutTimeline = try .init(stream: stream, docID: doc, authorFingerprint: writer.fingerprint)
            try append(Fixture.pasteID, .typingBurst, [.init(paragraphId: "ab12", prior: "🔦", next: "🔦key")])
            pasteTimeline = try .init(stream: stream, docID: doc, authorFingerprint: writer.fingerprint)
            try append("01HQ8K2M9N4P5R6S8T0V2W3X45", .typingBurst, [.init(paragraphId: "cd34", prior: ".", next: ".!")])
            unrelatedTimeline = try .init(stream: stream, docID: doc, authorFingerprint: writer.fingerprint)
        }

        func records(_ mode: Evidence.Mode) throws -> [String: Data] {
            let first = try Evidence.append([cut], to: cutTimeline, mode: mode, identity: author) { _ in nil }
            let second = try Evidence.append([paste], to: pasteTimeline, mode: mode, identity: author) { _ in first }
            return [Fixture.cutID: first, Fixture.pasteID: second]
        }
    }

    func test_unrelatedBurstNeedsOnlySignedCoverageButCannotBeOmitted() throws {
        let fixture = try Fixture()
        let timeline = fixture.unrelatedTimeline
        let history = try XCTUnwrap(timeline.bursts.last)
        XCTAssertEqual(history.baseDraft, "🔦key\n\n.")
        XCTAssertEqual(history.finalDraft, "🔦key\n\n.!")
        let records = try fixture.records(.sparse)
        let appendText = Evidence.Edit(kind: .replace, location: 8, removed: "", inserted: "!")
        let coverage = try Evidence.append([appendText], to: timeline, mode: .sparse,
                                           identity: fixture.author) { records[$0] }
        let line = try XCTUnwrap(coverage.split(separator: 10).first)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
        XCTAssertNil(body["edits"])
        XCTAssertNil(body["checkpoint"])
        XCTAssertEqual(Evidence.recover(timeline, mode: .sparse) {
            $0 == history.burst.opId ? coverage : records[$0]
        }, .exact(2..<5))
        XCTAssertEqual(Evidence.recover(timeline, mode: .sparse) { records[$0] }, .unknown)
    }

    func test_readerRequiresEveryBurstInTheRightModeAndOrder() throws {
        let fixture = try Fixture()
        XCTAssertEqual(fixture.cutTimeline.seedRange, 4..<7)
        for mode in Evidence.Mode.allCases {
            let records = try fixture.records(mode)
            let other = try fixture.records(mode == .full ? .sparse : .full)
            XCTAssertEqual(Evidence.recover(fixture.cutTimeline, mode: mode) { records[$0] }, .detached)
            XCTAssertEqual(Evidence.recover(fixture.pasteTimeline, mode: mode) { records[$0] }, .exact(2..<5))
            for incomplete in [Fixture.cutID, Fixture.pasteID] {
                XCTAssertEqual(Evidence.recover(fixture.pasteTimeline, mode: mode) {
                    $0 == incomplete ? nil : records[$0]
                }, .unknown)
            }
            XCTAssertEqual(Evidence.recover(fixture.pasteTimeline, mode: mode) { _ in records[Fixture.cutID] }, .unknown)
            XCTAssertEqual(Evidence.recover(fixture.pasteTimeline, mode: mode) {
                records[$0 == Fixture.cutID ? Fixture.pasteID : Fixture.cutID]
            }, .unknown)
            XCTAssertEqual(Evidence.recover(fixture.pasteTimeline, mode: mode) {
                $0 == Fixture.pasteID ? other[$0] : records[$0]
            }, .unknown)
        }
    }

    func test_aValidRecordFromAnAlternateHistoryOfTheSameBurstBreaksContinuity() throws {
        let fixture = try Fixture()
        let deletion = Evidence.Edit(kind: .replace, location: 4, removed: "key", inserted: "")
        for mode in Evidence.Mode.allCases {
            let records = try fixture.records(mode)
            let other = try Evidence.append([deletion], to: fixture.cutTimeline, mode: mode,
                                            identity: fixture.author) { _ in nil }
            XCTAssertEqual(Evidence.recover(fixture.cutTimeline, mode: mode) { _ in other }, .missing)
            XCTAssertEqual(Evidence.recover(fixture.pasteTimeline, mode: mode) {
                $0 == Fixture.cutID ? other : records[$0]
            }, .unknown)
        }
    }

    func test_sparseReaderChecksSignatureBindingAndOriginalFragmentBytes() throws {
        let fixture = try Fixture()
        let records = try fixture.records(.sparse)
        let second = try XCTUnwrap(records[Fixture.pasteID])
        func check(_ candidate: Data) {
            XCTAssertEqual(Evidence.recover(fixture.pasteTimeline, mode: .sparse) {
                $0 == Fixture.pasteID ? candidate : records[$0]
            }, .unknown)
        }
        let foreign = DeviceIdentity.softwareForTesting()
        check(try rewrite(second, signer: foreign) { _ in })
        check(try rewrite(second, signer: nil) { $0["markID"] = "different" })
        for field in ["markID", "docID", "previousRecord", "burstHash"] {
            check(try rewrite(second, signer: fixture.author) { $0[field] = "different" })
        }
        // 0..<2 is a legal range but contains an emoji, not the original "ke".
        for range in [0..<2, 1..<3, 20..<23] {
            check(try rewrite(second, signer: fixture.author) { body in
                body["checkpoint"] = ["live": [["lower": range.lowerBound, "upper": range.upperBound, "source": 0]]]
            })
        }
        check(try rewrite(second, signer: fixture.author) { $0["edits"] = [] })
    }

    private func rewrite(_ bytes: Data, signer: DeviceIdentity?,
                         mutate: (inout [String: Any]) -> Void) throws -> Data {
        let rows = bytes.split(separator: 10)
        let original = try XCTUnwrap(rows.first)
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(original)) as? [String: Any])
        let previous = try XCTUnwrap(body.removeValue(forKey: "prev") as? String)
        mutate(&body)
        let json = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        let line = OpLogChain.chainedLine(elementJSON: json, prev: previous)
        let seal: Data
        if let signer {
            seal = try OpLogChain.Seal.line(head: OpLogChain.lineHash(line), identity: signer,
                                            at: Date(timeIntervalSince1970: 5))
        } else {
            seal = Data(try XCTUnwrap(rows.last))
        }
        return line + Data([10]) + seal + Data([10])
    }
}
