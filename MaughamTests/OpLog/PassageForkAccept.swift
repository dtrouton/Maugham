import Foundation
@testable import Maugham
@testable import MaughamCore

/// The newest op alone cannot identify a merged revision. Keep the complete
/// applied history with the decision made from it. The disposable project
/// stays quiescent while the test exercises the actual suggestion splice.
struct PassageForkAccept {
    let decision: PassageForkPlacement.Decision
    private let revision: [Op]
    private let draft: String
    private let quote: String?
    private let replacement: String?

    init(proofs: [PassageForkEvidence.Proof], appliedOps: [Op], draft: String) {
        decision = PassageForkPlacement.resolve(proofs, appliedOps: appliedOps, draft: draft)
        revision = appliedOps
        self.draft = draft
        let seed = proofs.first?.branch.seed
        quote = seed?.quote
        let creation = seed.flatMap { mark in mark.ops.first { $0.opId == mark.markID } }
        replacement = creation?.changes.first?.next
    }

    @MainActor
    func apply(in document: Document) async throws -> PassagePrototypeAccept.Outcome {
        guard document.pending.isEmpty(), !document._orderingChangedSinceLoad,
              PassageForkPlacement.sameRevision(revision, document.opLogSnapshot),
              document.displayText.utf16.elementsEqual(draft.utf16) else { return .unknown }
        switch decision {
        case .unknown: return .unknown
        case .review, .conflict: return .review
        case .exact(let range):
            guard let quote, let replacement, let head = document.opLogSnapshot.last?.opId else { return .unknown }
            return try await PassagePrototypeAccept.apply(placement: .exact(range), quote: quote, replacement: replacement,
                                                          at: head, in: document)
        }
    }
}
