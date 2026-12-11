import XCTest
import MaughamCore

/// **A replaced version's facts, read the way the tests written before the
/// second kind read them** (plan 5 Task 4). Production reads a note's facts
/// only through `switch note.kind`, so a third kind is a compile error at
/// every production reader; these accessors are the tests' alone, and a test
/// that reads them off another kind fails, naming it.
extension MaughamNote {
    enum ReplacedVersionShorthand { case replacedVersion }

    /// The old shape's init: a replaced version.
    init(id: String, kind _: ReplacedVersionShorthand, paragraphId: String, replacedText: String,
         standingText: String, replacedBy: String, createdAt: Date,
         status: Status, answeredAt: Date?, canUseTheOther: Bool) {
        self.init(id: id, kind: .replacedVersion(Replaced(
                    replacedText: replacedText, standingText: standingText,
                    replacedBy: replacedBy, canUseTheOther: canUseTheOther)),
                  paragraphId: paragraphId, createdAt: createdAt, status: status, answeredAt: answeredAt)
    }

    private var replacedFacts: Replaced {
        switch kind {
        case .replacedVersion(let facts): return facts
        case .possibleDuplicate:
            XCTFail("\(id) is a \(kind.name), not a replaced version")
            return Replaced(replacedText: "", standingText: "", replacedBy: "", canUseTheOther: false)
        }
    }

    var replacedText: String { replacedFacts.replacedText }
    var standingText: String { replacedFacts.standingText }
    var replacedBy: String { replacedFacts.replacedBy }
    var canUseTheOther: Bool { replacedFacts.canUseTheOther }
}
