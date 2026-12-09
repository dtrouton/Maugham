import Foundation
import XCTest
@testable import MaughamCore

/// Positive control for the two-letter experiment. Copy one real typing burst,
/// add the observed UTF-16 deletion range to its JSON object, then chain and seal
/// those bytes with the writer's test identity. Only the experiment reads these
/// separate samples. The baseline project contains the original app records.
enum PassageRangeControl {
    private enum Invalid: Error { case deletion, seal, burst, mark }

    private struct Deletion: Codable {
        let start: Int
        let length: Int

        func range(prior: String, next: String) throws -> Range<Int> {
            guard start >= 0, length > 0, start <= prior.utf16.count,
                  length <= prior.utf16.count - start else { throw Invalid.deletion }
            let range = NSRange(location: start, length: length)
            guard Range(range, in: prior) != nil else { throw Invalid.deletion }
            let result = (prior as NSString).replacingCharacters(in: range, with: "")
            guard result.utf16.elementsEqual(next.utf16) else { throw Invalid.deletion }
            return start..<(start + length)
        }
    }

    private struct Sample: Codable {
        enum Keys: String, CodingKey { case deletion = "committed_utf16_deletion" }
        let burst: Op
        let deletion: Deletion

        init(burst: Op, deletion: Deletion) {
            self.burst = burst
            self.deletion = deletion
        }

        init(from decoder: Decoder) throws {
            burst = try Op(from: decoder)
            deletion = try decoder.container(keyedBy: Keys.self).decode(Deletion.self, forKey: .deletion)
        }

        func encode(to encoder: Encoder) throws {
            try burst.encode(to: encoder)
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(deletion, forKey: .deletion)
        }
    }

    private static func encodeFields(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        return try encoder.encode(value)
    }

    /// These fixtures have one visible paragraph in each revision and no
    /// intervening manuscript ops. If the matcher minted a new paragraph ID,
    /// its change has no prior. The verified bootstrap still has the old draft.
    private static func drafts(_ burst: Op, base: Op?) throws -> (prior: String, next: String) {
        guard burst.kind == .typingBurst, burst.changes.count == 1, let change = burst.changes.first,
              burst.sequence == nil || burst.sequence == [change.paragraphId] else { throw Invalid.burst }
        guard let base else {
            guard let prior = change.prior else { throw Invalid.burst }
            return (prior, change.next)
        }
        guard base.kind == .bootstrap, base.docId == burst.docId,
              base.changes.count == 1, let old = base.changes.first,
              base.sequence == [old.paragraphId] else { throw Invalid.burst }
        if let prior = change.prior {
            guard old.paragraphId == change.paragraphId, old.next.utf16.elementsEqual(prior.utf16)
            else { throw Invalid.burst }
        } else {
            guard old.paragraphId != change.paragraphId, burst.sequence == [change.paragraphId]
            else { throw Invalid.burst }
        }
        return (old.next, change.next)
    }

    static func encode(burst: Op, observed: NSRange, identity: DeviceIdentity, base: Op? = nil) throws -> Data {
        guard identity.deviceId == burst.device else { throw Invalid.burst }
        let deletion = Deletion(start: observed.location, length: observed.length)
        let draft = try drafts(burst, base: base)
        _ = try deletion.range(prior: draft.prior, next: draft.next)
        let payload = try encodeFields(Sample(burst: burst, deletion: deletion))
        let line = OpLogChain.chainedLine(elementJSON: payload, prev: OpLogChain.genesis)
        let seal = try OpLogChain.Seal.line(head: OpLogChain.lineHash(line), identity: identity, at: burst.at)
        return line + Data([0x0A]) + seal + Data([0x0A])
    }

    /// The caller obtains both the burst and its accepted signer from the
    /// project's history; the sample cannot nominate its own authority.
    static func resolve(_ bytes: Data, burst: Op, authorFingerprint: String,
                        mark: Range<Int>, base: Op? = nil) throws -> Range<Int>? {
        let lines = bytes.split(separator: 0x0A)
        guard lines.count == 2, let seal = OpLogChain.Seal.parse(Data(lines[1])),
              seal.key == authorFingerprint, seal.head == OpLogChain.lineHash(Data(lines[0])),
              seal.verifies(), let prev = OpLogChain.prev(ofLine: Data(lines[0])),
              prev == OpLogChain.genesis else { throw Invalid.seal }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = JSONLAppendStore<Op>.dateDecoding
        let sample = try decoder.decode(Sample.self, from: Data(lines[0]))
        // Compare the serialized fields, preserving UTF-16 distinctions that
        // Swift String equality can collapse through Unicode normalization.
        guard try encodeFields(sample.burst) == encodeFields(burst) else { throw Invalid.burst }
        let draft = try drafts(burst, base: base)
        let removed = try sample.deletion.range(prior: draft.prior, next: draft.next)
        guard !mark.isEmpty, mark.lowerBound >= 0, mark.upperBound <= draft.prior.utf16.count else { throw Invalid.mark }
        if mark.overlaps(removed) { return nil }
        let shift = removed.upperBound <= mark.lowerBound ? removed.count : 0
        return (mark.lowerBound - shift)..<(mark.upperBound - shift)
    }
}

final class PassageRangeControlTests: XCTestCase {
    func test_signedRangeBindsTheDeletionToItsBurstAndSigner() throws {
        let author = DeviceIdentity.softwareForTesting()
        let burst = Op(opId: "01HQ8K2M9N4P5R6S8T0V2W3X4Y", docId: "draft",
                       at: Date(timeIntervalSince1970: 12), device: author.deviceId,
                       session: "writing", kind: .typingBurst,
                       changes: [.init(paragraphId: "ab12", prior: "aa", next: "a")])
        let mark = 1..<2
        let first = try PassageRangeControl.encode(burst: burst, observed: NSRange(location: 0, length: 1), identity: author)
        let second = try PassageRangeControl.encode(burst: burst, observed: NSRange(location: 1, length: 1), identity: author)
        XCTAssertEqual(try PassageRangeControl.resolve(first, burst: burst, authorFingerprint: author.fingerprint, mark: mark), 0..<1)
        XCTAssertNil(try PassageRangeControl.resolve(second, burst: burst, authorFingerprint: author.fingerprint, mark: mark))
        let lines1 = first.split(separator: 0x0A), lines2 = second.split(separator: 0x0A)
        // Either range produces the same text. Only the genuine range matches this seal.
        let swapped = Data(lines2[0]) + Data([0x0A]) + Data(lines1[1])
        XCTAssertThrowsError(try PassageRangeControl.resolve(swapped, burst: burst, authorFingerprint: author.fingerprint, mark: mark))
        XCTAssertThrowsError(try PassageRangeControl.resolve(first, burst: burst.withReplacedOpId("another-burst"), authorFingerprint: author.fingerprint, mark: mark))
        XCTAssertThrowsError(try PassageRangeControl.resolve(first, burst: burst, authorFingerprint: DeviceIdentity.softwareForTesting().fingerprint, mark: mark))
        XCTAssertThrowsError(try PassageRangeControl.resolve(Data(), burst: burst, authorFingerprint: author.fingerprint, mark: mark))
        XCTAssertThrowsError(try PassageRangeControl.encode(burst: burst, observed: NSRange(location: 0, length: 2), identity: author))
    }
}
