import Foundation
import MaughamCore

/// **Why this Mac may not rewrite a Research note's text**: the chapter whose
/// research it is. `reason` is the clause every refusal of it says
/// (`Couldn’t save “<note>”: <reason>.`); `lockLine` is the line the editor
/// shows over the note it locks.
struct ResearchTextRefusal: Hashable, Sendable {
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
        return await settledRefusal(of: pieces, titled: homes)
    }

    /// **The acting answer for a note not made yet** (`add_note`): the homes
    /// a new note takes in `groupId` — `ResearchHomes.homes(at:)`, the move
    /// oracle's answer to whose a row becomes where it lands; nobody's at the
    /// Research root (nil). Asked before anything is created.
    func settledResearchTextRefusal(forANewNoteIn groupId: String?,
                                    in projectStore: ProjectStore) async -> ResearchTextRefusal? {
        guard let groupId else { return nil }
        let manifest = projectStore.manifest
        let homes = researchHomesCache.homes(structure: manifest.structure, research: manifest.research,
                                             projectType: manifest.type)
        return await settledRefusal(of: homes.homes(at: .group(groupId)), titled: homes)
    }

    /// **The acting answer for a note not made yet, by scope** (an inbox
    /// promotion, Keep this letter): `.document(id)` makes the note that
    /// piece's where it keeps a fold of its own (`ResearchHomes.homes(at:
    /// .piece(id))`, the routing `ProjectStore.createResearchNote` takes);
    /// `.shared` is the book's and asks nothing. Asked before anything is
    /// created.
    func settledResearchTextRefusal(forANewNoteIn scope: ResearchScope,
                                    in projectStore: ProjectStore) async -> ResearchTextRefusal? {
        guard case .document(let docId) = scope else { return nil }
        let homes = homes(in: projectStore)
        return await settledRefusal(of: homes.homes(at: .piece(docId)), titled: homes)
    }

    /// **The drawn answer for a row's Delete and Move** (Denver's ruling
    /// RULING-65 as amended 2026-11-30: delete and move-out too): only what
    /// the act takes from a chapter — `ResearchHomes.take`'s `taken` subtrees
    /// and `staying` groups. A note a chapter holds beyond the row's own
    /// pieces is `held`: the binder's Delete and Move lift it out first, homes
    /// kept (`HeldResearchAct`), so it costs that chapter nothing and asks
    /// nothing (the coordinator's ruling, re-review). The row offers no
    /// Delete or Move where this answers.
    func researchRemovalRefusal(itemIds: [String], in projectStore: ProjectStore) -> ResearchTextRefusal? {
        let research = projectStore.manifest.research
        let take = homes(in: projectStore).take(itemIds, in: research)
        let removed = Self.itemsAndWhatTheyHold(take.taken, in: projectStore) + take.staying
        for id in removed {
            if let refusal = researchTextRefusal(itemId: id, in: projectStore) { return refusal }
        }
        return nil
    }

    /// **The acting answer for the store's delete**: every item and every
    /// note beneath it, since `deleteResearchItems` removes the whole subtree.
    /// The binder's held Delete has already lifted out what a chapter holds
    /// beyond the rows (`researchRemovalRefusal`'s `held`), so what reaches
    /// here is exactly what the act removes.
    func settledResearchRemovalRefusal(itemIds: [String], in projectStore: ProjectStore) async -> ResearchTextRefusal? {
        for id in Self.itemsAndWhatTheyHold(itemIds, in: projectStore) {
            if let refusal = await settledResearchTextRefusal(itemId: id, in: projectStore) { return refusal }
        }
        return nil
    }

    /// **The acting answer for a move's losses** (`move_research_item`, as
    /// the binder asks ADR 0037's losing chapters): the first of `pieces`, in
    /// tree order, whose research this Mac may not change.
    func settledResearchTextRefusal(losing pieces: Set<String>,
                                    in projectStore: ProjectStore) async -> ResearchTextRefusal? {
        let homes = homes(in: projectStore)
        return await settledRefusal(of: homes.pieceOrder.filter(pieces.contains), titled: homes)
    }

    /// `ids` and every item beneath them, ids only.
    private static func itemsAndWhatTheyHold(_ ids: [String], in projectStore: ProjectStore) -> [String] {
        var out: [String] = []
        func walk(_ item: ResearchItem) {
            out.append(item.id)
            for child in item.children ?? [] { walk(child) }
        }
        for id in ids {
            if let item = TreeWalk.find(id: id, in: projectStore.manifest.research) { walk(item) }
        }
        return out
    }

    /// The window's homes for `projectStore`'s manifest, cached.
    private func homes(in projectStore: ProjectStore) -> ResearchHomes {
        let manifest = projectStore.manifest
        return researchHomesCache.homes(structure: manifest.structure, research: manifest.research,
                                        projectType: manifest.type)
    }

    /// **The acting answer for a file no manifest item names** (Replace's
    /// `.raw` target, which has no note door): the piece whose research
    /// folder holds `path` (`ResearchRoots.researchScopePieceId`, the same
    /// folder rule `ResearchHomes` reads) is its owner; a path in shared
    /// Research has none and asks nothing.
    func settledResearchTextRefusal(forUnnamedFileAt path: String,
                                    in projectStore: ProjectStore) async -> ResearchTextRefusal? {
        let manifest = projectStore.manifest
        guard let piece = ResearchRoots.researchScopePieceId(
            ofPath: path, structure: manifest.structure) else { return nil }
        let homes = researchHomesCache.homes(structure: manifest.structure, research: manifest.research,
                                             projectType: manifest.type)
        return await settledRefusal(of: [piece], titled: homes)
    }

    /// The first of `pieces` whose settled posture refuses the verb, named.
    private func settledRefusal(of pieces: [String], titled homes: ResearchHomes) async -> ResearchTextRefusal? {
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
