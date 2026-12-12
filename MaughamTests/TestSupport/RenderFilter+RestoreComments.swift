import Foundation
import MaughamCore
@testable import Maugham

extension RenderFilter {
    /// Given an anchored stored form and the edited display form, produce a
    /// new stored form with ids reattached by the word matcher
    /// (`restorePairs`). **The tests' wrapper**: production has no caller of
    /// it (the identity door, `Document.chooseIdentities`, is the matcher's
    /// one production caller — `TripwireGrepTests
    /// .test_paragraphIdentityIsChosenThroughOneDoor`), so it lives here.
    ///
    /// Strategy: parse stored into ordered `(id, text)`; parse the display
    /// into ordered texts; reattach ids with `restorePairs` (identical
    /// paragraphs claim their ids first; then, in display order, an edited
    /// paragraph reuses a stored id by likeness or is minted). Each stored id
    /// is reused at most once. `preservesHeldBlankLines` mirrors
    /// `ParagraphParser.parse` (pass `true` for a Fountain document).
    static func restoreComments(
        stored: String, displayEdited: String,
        preservesHeldBlankLines: Bool = false
    ) -> String {
        let storedParsed = ParagraphParser.parse(
            stored, preservesHeldBlankLines: preservesHeldBlankLines)
        let displayParsed = ParagraphParser.parse(
            displayEdited, preservesHeldBlankLines: preservesHeldBlankLines)
        var priorById: [String: String] = [:]
        var storedOrder: [String] = []
        for p in storedParsed {
            if let id = p.id {
                priorById[id] = stripTaskAnchorsInline(p.text)
                storedOrder.append(id)
            }
        }
        let pairs = restorePairs(
            priorByIdStripped: priorById, storedOrder: storedOrder,
            displayParsed: displayParsed)
        var paragraphs: [String: String] = [:]
        var sequence: [String] = []
        for pair in pairs {
            paragraphs[pair.id] = pair.text
            sequence.append(pair.id)
        }
        return Materializer.materialize(paragraphs: paragraphs, sequence: sequence)
    }
}
