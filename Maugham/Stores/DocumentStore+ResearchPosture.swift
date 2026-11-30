import Foundation
import MaughamCore

/// **Why this Mac may not rewrite a Research note's text**: the chapter whose
/// research it is. `reason` is the clause every refusal of it says
/// (`Couldn’t save “<note>”: <reason>.`); `lockLine` is the line the editor
/// shows over the note it locks.
struct ResearchTextRefusal: Equatable {
    /// The refusing chapter's title, as the tree names it.
    let chapter: String

    var reason: String { "this Mac may not change \u{201C}\(chapter)\u{201D}\u{2019}s research" }

    var lockLine: String {
        "This is \u{201C}\(chapter)\u{201D}\u{2019}s research. This Mac may not change it."
    }
}

/// **Rewriting a chapter's Research note asks the chapter's posture**
/// (Denver's ruling RULING-65; #156 N3) — the one question, on every route:
/// the editor's lock, the note door (`ResearchNoteDoor.write`, which every
/// writer of a note's text passes: a timer, a flush, a restore, a promotion,
/// a rename's link sweep, Replace, a move's refs) and `update_note`'s error.
///
/// - **The owner** is every home `ResearchHomes` names for the note — a
///   chapter that links it, a piece whose folder holds it, the homes of a
///   group it sits in — and the note may be rewritten only where EVERY home
///   allows it (D3, the all-of rule `TreeStructureVerbs.mayRestructure`
///   applies to a group). A whole-book note (no home), a palette card and a
///   Research table ask nothing: the ruling names chapter notes only.
/// - **The key** is the Mac's own (`DeviceActor.author`, D2), never the
///   assistant's: the assistant's key reads the reviewer row for all text, so
///   asking under it would refuse it every chapter's research even on the
///   chapter author's own Mac. On a reviewer's Mac the assistant is refused
///   because the Mac is.
///
/// The only production asker of `Posture.Verb.editResearch` (tripwire 51:
/// asked of `Posture` through the one door, `posture(forDocId:)`); its
/// callers are counted (tripwire 52, `TripwireGrepTests`).
extension DocumentStore {

    /// **The drawn answer**, for a view: nil when this Mac may rewrite note
    /// `itemId`'s text. Observes the posture epoch, so a mount that reads it
    /// in `body` redraws on a trust change. A door acts on
    /// `settledResearchTextRefusal` instead.
    func researchTextRefusal(itemId: String, in projectStore: ProjectStore) -> ResearchTextRefusal? {
        guard let (homes, pieces) = chapterHomes(of: itemId, in: projectStore) else { return nil }
        for piece in pieces where !posture(forDocId: piece, as: .author).allows(.editResearch) {
            return ResearchTextRefusal(chapter: homes.pieceTitles[piece] ?? piece)
        }
        return nil
    }

    /// **The acting answer** (controller ruling I): each home's
    /// `settledPosture`, never a provisional or settling one — a door that
    /// refused on a cold table would refuse a writer who may write. A note
    /// with no home asks nothing and never waits.
    func settledResearchTextRefusal(itemId: String, in projectStore: ProjectStore) async -> ResearchTextRefusal? {
        guard let (homes, pieces) = chapterHomes(of: itemId, in: projectStore) else { return nil }
        for piece in pieces {
            let posture = await settledPosture(forDocId: piece, as: .author)
            if !posture.allows(.editResearch) {
                return ResearchTextRefusal(chapter: homes.pieceTitles[piece] ?? piece)
            }
        }
        return nil
    }

    /// The homes of `itemId` when it is a chapter's NOTE, in the tree's order;
    /// nil for anything that asks nothing (whole-book, a card, a table, an id
    /// the research tree does not hold).
    private func chapterHomes(
        of itemId: String, in projectStore: ProjectStore
    ) -> (ResearchHomes, [String])? {
        let manifest = projectStore.manifest
        guard let item = TreeWalk.find(id: itemId, in: manifest.research),
              case .note = ResearchTextRole.of(item, structure: manifest.structure,
                                               research: manifest.research) else { return nil }
        let homes = researchHomesCache.homes(structure: manifest.structure, research: manifest.research,
                                             projectType: manifest.type)
        let pieces = homes.homes(of: itemId)
        return pieces.isEmpty ? nil : (homes, pieces)
    }
}
