import Foundation
@testable import MaughamCore

/// One suggestion in an unchanged paragraph sequence, one concurrent burst
/// per verified device. The shipping deriver still decides all manuscript text.
enum PassageForkPlacement {
    enum Decision: Equatable {
        case exact(Range<Int>), conflict, review, unknown
    }

    /// Compare the whole accepted revision in storage precision. Swift String
    /// equality folds canonically equivalent Unicode spellings. Encoding first
    /// preserves the bytes of paragraph text and all other op fields.
    static func sameRevision(_ lhs: [Op], _ rhs: [Op]) -> Bool {
        guard lhs.count == rhs.count, Set(lhs.map(\.opId)).count == lhs.count,
              Set(rhs.map(\.opId)).count == rhs.count else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = JSONLAppendStore<Op>.dateEncoding
        do {
            let left = try encoder.encode(lhs.sorted { $0.opId < $1.opId })
            let right = try encoder.encode(rhs.sorted { $0.opId < $1.opId })
            return left == right
        } catch {
            return false
        }
    }

    static func resolve(_ branches: [PassageForkEvidence.Proof], appliedOps: [Op], draft: String) -> Decision {
        guard branches.count == 2 else { return .unknown }
        let a = branches[0], b = branches[1]
        let seed = a.branch.seed
        guard a.mode == b.mode, a.branch.signer != b.branch.signer,
              seed.head == b.branch.seed.head,
              a.outcome != .unknown, b.outcome != .unknown,
              sameRevision(seed.ops + [a.branch.burst, b.branch.burst], appliedOps) else { return .unknown }

        let state = Deriver.deriveWithSequenceFallback(ops: appliedOps)
        guard let merged = Layout(state), let original = Layout(seed.state),
              let left = Layout(a.branch.state), let right = Layout(b.branch.state) else { return .review }
        guard merged.text.utf16.elementsEqual(draft.utf16),
              let mark = original.locate(seed.seedRange, matching: seed.quote) else { return .unknown }
        guard [state, a.branch.state, b.branch.state].allSatisfy({ $0.sequence == seed.state.sequence }) else {
            return .review
        }

        func target(_ proof: PassageForkEvidence.Proof, in layout: Layout) -> Location? {
            guard case .exact(let range) = proof.outcome else { return nil }
            return layout.locate(range, matching: seed.quote)
        }
        func wrote(_ proof: PassageForkEvidence.Proof, _ paragraph: String) -> Bool {
            proof.branch.burst.changes.contains { $0.paragraphId == paragraph }
        }
        let first = target(a, in: left), second = target(b, in: right)
        // A global offset can change just because an earlier paragraph grew.
        // A peer is harmless here only if it retained the same local occurrence
        // AND did not write its paragraph, even with byte-identical endpoints.
        let firstNeutral = first == mark && !wrote(a, mark.paragraph)
        let secondNeutral = second == mark && !wrote(b, mark.paragraph)
        guard firstNeutral || secondNeutral else { return .conflict }

        let (active, other, candidate) = firstNeutral ? (b, a, second) : (a, b, first)
        guard let candidate else { return .review }
        // A branch may carry the original into a paragraph independently
        // rewritten by the peer. Last-writer-wins text cannot grant identity.
        guard !wrote(other, candidate.paragraph) else { return .conflict }
        guard let activeText = active.branch.state.paragraphs[candidate.paragraph],
              let mergedText = state.paragraphs[candidate.paragraph],
              activeText.utf16.elementsEqual(mergedText.utf16),
              let placed = merged.global(candidate),
              merged.locate(placed, matching: seed.quote) == candidate else { return .review }
        return .exact(placed)
    }

    private struct Location: Equatable {
        let paragraph: String
        let range: Range<Int>
    }

    /// The specimen uses plain, nonempty paragraphs. Wider selections and
    /// paragraphs with hidden task markers need explicit display/raw mapping.
    private struct Layout {
        var text = ""
        var ranges = [String: Range<Int>]()

        init?(_ state: Deriver.DerivedState) {
            var offset = 0
            for id in state.sequence {
                guard let paragraph = state.paragraphs[id], !paragraph.isEmpty, ranges[id] == nil,
                      MarkdownDisplayFilter.stripTaskAnchorsInline(paragraph).utf16.elementsEqual(paragraph.utf16)
                else { return nil }
                if offset > 0 {
                    text += "\n\n"
                    offset += 2
                }
                let end = offset + paragraph.utf16.count
                ranges[id] = offset..<end
                text += paragraph
                offset = end
            }
        }

        func locate(_ global: Range<Int>, matching quote: String) -> Location? {
            guard !global.isEmpty, global.lowerBound >= 0, global.upperBound <= text.utf16.count,
                  let slice = Range(NSRange(global), in: text), text[slice].utf16.elementsEqual(quote.utf16),
                  let (id, paragraph) = ranges.first(where: { $0.value.lowerBound <= global.lowerBound &&
                      global.upperBound <= $0.value.upperBound }) else { return nil }
            return Location(paragraph: id,
                            range: (global.lowerBound - paragraph.lowerBound)..<(global.upperBound - paragraph.lowerBound))
        }

        func global(_ location: Location) -> Range<Int>? {
            guard let paragraph = ranges[location.paragraph], location.range.lowerBound >= 0,
                  location.range.upperBound <= paragraph.count else { return nil }
            return (paragraph.lowerBound + location.range.lowerBound)..<(paragraph.lowerBound + location.range.upperBound)
        }
    }
}
