import Foundation
import MaughamCore

/// What a promotion produced.
struct PromotionResult: Equatable {
    /// The artifact's id — a research item's, or, since M1A, an intent
    /// `Statement`'s. Both are resolved through `ArtifactIndex`, which is what
    /// makes a mark carrying either one meaningful to every reader of it.
    let createdItemID: String?
    /// The artifact's title AS CREATED — `addResearchTextNote` dedupes, so this
    /// is not always the title the writer typed.
    let title: String
    /// The members whose own notes gained a link, when the offer was accepted.
    let writtenLinks: [CanvasNodeID]

    /// One sentence naming what was produced, and the link count when links
    /// were actually written.
    ///
    /// **The result used to be discarded at the only call site.** Every field
    /// here was built and thrown away by `CanvasPromotionModifier.commit`, while
    /// `writeOfferedLinks`'s own doc comment said the count "reaches the writer".
    /// It reached nobody — a rule whose stated reason is false, which this
    /// codebase treats as worse than no rule. It bites hardest on a line: a
    /// wiki-link promotion sets no mark by design, so without this the sheet
    /// closes and *nothing observable changes anywhere*.
    ///
    /// A pure function of two values, so the wording is pinned by a test that
    /// hosts no SwiftUI.
    ///
    /// **The craft-intent arm reads the plan's own destination rather than
    /// restating it**, and the second spelling is what let the two drift: this
    /// sentence was written while an intent was always the project's, and 1C-c2a
    /// taught `Promotion.craftIntentDestination` to scope one to a Collection
    /// loose piece. In a Collection the sheet then said *"Story A"'s craft
    /// intent* and the banner, a second later, said *Added to the project's
    /// craft intent* — sending the writer to look in the project's `research/`
    /// for a document sitting in `pieces/story-a/research/`. One value, read
    /// where it was resolved.
    ///
    /// **The `.wikiLink` arm reads the same field, since F10's routed fix.**
    /// It used to hardcode "the note", which said the wrong thing about a line
    /// drawn from a craft-intent card the moment `performWikiLink` learned to
    /// write into one (Task 3): the write landed in the statement and the
    /// banner still called it a note. `plan.destinationDescription` is the one
    /// place `Promotion.plan`'s line arm names its own destination now, so this
    /// reads it rather than choosing the noun a second time.
    func confirmation(for plan: PromotionPlan) -> String {
        let count = writtenLinks.count
        let links = count == 0 ? ""
            : " Linked \(count) note\(count == 1 ? "" : "s") to it."
        switch plan.producedKind {
        case .researchNote: return "Promoted to the note “\(title)”." + links
        case .paletteCard: return "Promoted to the palette card “\(title)”." + links
        case .intentStatement: return "Added to \(plan.destinationDescription)."
        case .wikiLink: return "Wrote the link into \(plan.destinationDescription)."
        // **Both say "a copy", because that is the fact a writer will test.**
        // The picture stays on the canvas and the original file stays in
        // `canvas_assets/` (§6.1's ruling 1) — a sentence reading "Moved" or
        // "Filed" would describe the variant this design rejected.
        case .researchAsset: return "Copied the picture into research as “\(title)”."
        case .paletteCardImage:
            return "Added a copy of the picture to the palette card “\(title)”."
        }
    }
}

enum PromotionFailure: LocalizedError, Equatable {
    case emptyTitle
    /// Nothing to promote. **It carries its source for the NOUN alone**: the
    /// sentence said "this card" for an empty region too, which is the wrong
    /// word on the row whose headline verb is now "a cluster of scraps is a
    /// note".
    case emptyBody(source: PromotionSource)
    case missingWikiLinkWrite
    /// The link is already where it would be written. **It carries the
    /// DESTINATION rather than choosing a noun**, and it is the third surface to
    /// need that: this said "already in the note", which is false about a
    /// statement the moment `performWikiLink` learned to write into one (Task 3).
    /// `PromotionResult.confirmation` and `PromotionSheet.refusal` both read
    /// `PromotionPlan.destinationDescription`, resolved once by the plan's line
    /// arm off the same index the write resolves against — so this reads it too
    /// rather than being a fourth place the noun is decided.
    case linkAlreadyPresent(destination: String)
    case artifactMissing(String)
    /// The mark names a real artifact of the WRONG kind — a palette card or a
    /// craft-intent doc where a research note was to be rewritten.
    case artifactIsADifferentKind(itemID: String, found: String)
    case itemHasNoFile(String)
    /// The destination exists on disk and could not be READ. Distinct from
    /// "no file there", which is legitimately empty — see `readBody`.
    case unreadableFile(String)
    /// The note door wrote nothing (`DocumentStore.saveResearchNote` said
    /// `.notSaved`): its previous version could not be kept, or the save
    /// failed. The door's own notice says which; the note is as it was.
    case noteNotSaved(title: String)
    /// A link-append's destination was not where it was read, or changed
    /// again after it was read twice (#154 R5 and comment): its file was
    /// missing at the path the manifest names, or the note door found other
    /// bytes than the ones the link was appended to. Nothing was written.
    case destinationMoved(title: String)
    /// An accepted offer's member note has a row in Research and no file on
    /// disk, found by `precheckOfferedLinks` before anything is created (a
    /// retry would meet the same, so this is not `destinationMoved`).
    case destinationNotOnDisk(title: String)
    /// The piece association names something a research note cannot be created
    /// under: the piece is gone (title nil), or it is a Collection reference
    /// piece, which keeps its research in its own project.
    ///
    /// **Three axes, because the fix half has to name a control that exists.**
    /// The title says what went wrong; `inherited` says *whose* association it
    /// is — a card that lives in a region whose piece was deleted carries nothing
    /// itself, so "clear the association" would name a Picker already reading
    /// None while the stale field sits on the region.
    ///
    /// **`canCarryItsOwnPiece` is the third, and it is the same rule failing one
    /// arm over** (1C-d Task 8, review M2). The inherited half offered *"or give
    /// this card a piece of its own"*, which is a real act for a scrap and names
    /// **nothing at all** for an owned picture: `ItemInspector` has no Piece
    /// picker, because there is nothing about a photograph to associate. Reached
    /// by promoting a picture whose home region's piece has since been deleted or
    /// converted. `Promotion.canCarryItsOwnPiece(_:in:)` is the one rule and both
    /// callers ask it.
    case pieceIsNotAResearchTarget(title: String?, inherited: Bool,
                                   canCarryItsOwnPiece: Bool)
    /// A picture row whose plan carries no `PromotedPicture` — the node stopped
    /// being an owned item between the sheet opening and Commit, or a caller
    /// hand-built the plan. It refuses rather than reaching into the scene for a
    /// substitute file.
    case nothingToCopy
    /// A file named by the plan is not on disk. Reachable: the well is content
    /// the writer can delete, and `canvas_assets/` and `research/` are ordinary
    /// folders in their project.
    ///
    /// **It carries its SOURCE, and that is `emptyBody`'s axis arriving for
    /// `emptyBody`'s reason** (1C-d Task 12a, review Minor 1). The sentence read
    /// "The picture this **card** shows…" and became reachable from a REGION in
    /// the same task — where the writer selected a region, has not selected any
    /// card, and the only identifier the sentence offers is a minted path that
    /// `CanvasItemFacts.ownedTitle` argues at length is "the clock reading at the
    /// moment they dropped it" rather than the writer's word for the picture. So
    /// it pointed at an unidentifiable card with a filename this codebase has
    /// already ruled meaningless.
    ///
    /// That is the class this area has now fixed three times: `emptyBody` gained
    /// `PromotionSource.noun` for "There is nothing in this **card** to promote"
    /// said over a region, `pieceIsNotAResearchTarget` gained its third axis for
    /// "a refusal may only name a control that is on the arm the writer is
    /// looking at", and this is the same rule on the same file's other sentence.
    case pictureIsGone(path: String, source: PromotionSource)
    /// The chosen palette card is no longer in the project. The picker was built
    /// from a snapshot taken when the sheet opened.
    case paletteCardIsGone
    /// The canvas is read-only: this build refused its layout file (issue #44).
    /// Every promotion writes a mark into that file, and the artifact would be
    /// made before the mark was refused — so nothing is made at all. It carries
    /// the refusal so the sentence is the canvas's own, one per reason.
    case canvasIsReadOnly(CanvasStore.SidecarRefused)

    var errorDescription: String? {
        switch self {
        case .emptyTitle: return "This needs a name before it can be promoted."
        case .emptyBody(let source):
            return "There is nothing in this \(source.noun) to promote."
        case .missingWikiLinkWrite: return "This line has nothing to link."
        case .linkAlreadyPresent(let destination):
            return "That link is already in \(destination)."
        case .artifactMissing(let id):
            return "The artifact this card produced is no longer in the project (\(id))."
        case .artifactIsADifferentKind(_, let found):
            return "What this produced is \(found) now, not a research note, so "
                + "Maugham did not write over it."
        case .itemHasNoFile(let id): return "That artifact has no file on disk (\(id))."
        case .unreadableFile(let path):
            return "Maugham could not read what is already in \(path), so it did not "
                + "write over it."
        case .noteNotSaved(let title):
            return "Maugham couldn’t save “\(title)”, so it is as it was."
        case .destinationMoved(let title):
            return "“\(title)” moved while the link was being written, so it wasn’t changed. Try again."
        case .destinationNotOnDisk(let title):
            return "“\(title)” isn’t in the project’s files, so nothing was promoted."
        case .pieceIsNotAResearchTarget(let title, let inherited, let canCarryItsOwnPiece):
            // Composed from halves rather than written out six times: what is
            // wrong, then the act that fixes it. The second half is the one that
            // has to be right — a refusal naming a control the writer cannot use
            // leaves them stuck at it.
            let problem = title.map { "“\($0)” cannot keep research of its own" }
                ?? "The piece this is associated with is no longer in the project"
            let fix: String
            switch (inherited, canCarryItsOwnPiece) {
            case (true, true):
                fix = "That piece comes from the region this card lives in — change "
                    + "it there, or give this card a piece of its own."
            case (true, false):
                // An owned picture: the region's picker is the ONLY control, and
                // offering a second one it does not have is what this axis exists
                // to prevent.
                fix = "That piece comes from the region this lives in — change it there."
            case (false, _):
                fix = "Pick another piece for it, or clear the association."
            }
            // **"it" rather than "the note", since 1C-d.** This sentence is
            // reached by a research ASSET as well now (`Promotion.scopedTargets`),
            // and a picture told its *note* has nowhere to go is a refusal
            // describing something the writer is not doing.
            return problem + ", so there is nowhere to file it. " + fix
        case .nothingToCopy:
            return "There is no picture on this card to promote."
        case .pictureIsGone(let path, let source):
            // The SUBJECT differs by source and the rest of the sentence does
            // not — `pieceIsNotAResearchTarget`'s halves, one failure over.
            let subject: String
            switch source {
            case .scrap:
                // A card the writer selected and is looking at, which is what
                // makes "this card" exact rather than sloppy: a card holds a
                // picture, and the two can be spoken of separately
                // (`PromotionSource.noun`'s ruling).
                subject = "The picture this card shows"
            case .region:
                // They selected a region and no card, so no card is "this" one.
                subject = "A picture in this region"
            case .line:
                // **Unreachable, and neutral rather than borrowing either
                // noun**: a line's plan carries no pictures, and a later row
                // that could reach this must not silently inherit a subject
                // that is wrong for it.
                subject = "A picture this would copy"
            }
            return subject + " is no longer in the project (\(path)), so there "
                + "is nothing to copy."
        case .paletteCardIsGone:
            return "That palette card is no longer in the project, so the picture "
                + "has nowhere to go."
        case .canvasIsReadOnly(let refused):
            return refused.reason.sentence
        }
    }
}

extension PromotionPiece {

    /// Resolve a source's piece association against the LIVE manifest.
    ///
    /// **The one place the pure half meets the router**, and the reason it is one
    /// place rather than two: the sheet calls it when it opens and the performer
    /// calls it when it validates, so the destination the writer read and the
    /// destination they get cannot disagree about which row of §6.2's table this
    /// is.
    ///
    /// The piece itself comes from `Promotion.piece` — the precedence resolver —
    /// never from `node.boundPieceID`, or an inherited association would resolve
    /// to nothing here while the performer routed by it.
    @MainActor
    static func resolve(for source: PromotionSource, in scene: CanvasScene,
                        store: ProjectStore) -> PromotionPiece {
        guard let id = Promotion.piece(for: source, in: scene) else { return .none }
        // Nil for a piece that has been deleted — which is the case that gets its
        // own sentence, so it is resolved rather than defaulted to the raw id.
        let title = TreeWalk.collect(in: store.manifest.structure,
                                     where: { $0.id == id }).first?.title
        // Asked through `Promotion` rather than by reading the node's field, so
        // the refusal's "whose association is this" and the pane's
        // "(from its region)" are one answer.
        let inherited = Promotion.pieceIsInherited(for: source, in: scene)
        guard let routing = try? store.researchRouting(forDocumentId: id) else {
            return .unroutable(id: id, title: title, inherited: inherited)
        }
        switch routing {
        case .pieceFolder:
            return .routed(id: id, title: title ?? id, route: .ownResearch)
        case .sharedPlusLink:
            return .routed(id: id, title: title ?? id, route: .sharedPlusLink)
        case .sharedOnly:
            return .routed(id: id, title: title ?? id, route: .sharedOnly)
        }
    }
}

/// Performs a `PromotionPlan`.
///
/// **`@MainActor`, `async throws`, and no `inout` on this path.** `ProjectStore`
/// is `@MainActor` and every creation API is `async throws`; an
/// `inout CanvasScene` cannot cross an `await` in Swift 6. Scene changes go
/// through `CanvasModel`, synchronously, after the awaits.
///
/// **Tripwire 32: every scene change here is `mutateFromInspector`.** This is
/// not `CanvasView`, and `beginPromotion` can run while a focused scrap holds
/// "Edit Scrap" open — nested, the mark would register no undo step of its own
/// and would ride into the writer's next sentence, where a ⌘Z aimed at a
/// sentence takes the mark with it. `TripwireGrepTests` names this file.
///
/// **Validate first, write second.** A refused promotion leaves nothing behind;
/// a half-created artifact on a surface whose whole promise is predictability is
/// worse than a refusal.
///
/// **What ⌘Z takes back is the MARK, not the artifact.** The canvas's undo is
/// scene-scoped by design (ADR 0026 §5); the note it produced is a real file
/// with the research tree's own lifecycle. The guide says so, because a writer
/// will try it.
@MainActor
struct PromotionPerformer {

    let store: ProjectStore
    let model: CanvasModel

    /// Awaited once a link-append has settled its destination's edits, just
    /// before it looks the destination up and reads it (tests move or remove
    /// the note there).
    var destinationSettledForTesting: (@MainActor (String) async -> Void)?

    /// The live index over BOTH artifact registries, read off the manifest at
    /// the moment it is asked.
    ///
    /// **A property rather than a value threaded in**, because a plan is a
    /// snapshot taken when the sheet opened and every reader here is deliberately
    /// re-reading the manifest at Commit — the artifact can have changed kind, or
    /// gone, in between.
    private var artifacts: ArtifactIndex {
        ArtifactIndex.over(research: store.manifest.research,
                           statements: store.manifest.statements,
                           structure: store.manifest.structure)
    }

    /// A manuscript document's title, for the one thing that needs it: naming a
    /// document-scoped statement (`ArtifactIndex.statementTitle`).
    private func documentTitle(_ id: String) -> String? {
        TreeWalk.collect(in: store.manifest.structure, where: { $0.id == id }).first?.title
    }

    func perform(_ plan: PromotionPlan) async throws -> PromotionResult {
        // FIRST, above validation and every write: a read-only canvas (issue
        // #44) makes no artifact. `CanvasPromotionModifier.isPromotable` already
        // greys the command; this is the door, for a plan that got here anyway.
        if let refused = model.sidecarRefusal {
            throw PromotionFailure.canvasIsReadOnly(refused)
        }
        try validate(plan)
        try await precheckOfferedLinks(plan)
        switch plan.producedKind {
        case .researchNote: return try await performResearchNote(plan)
        case .paletteCard: return try await performPaletteCard(plan)
        case .intentStatement: return try await performCraftIntent(plan)
        case .wikiLink: return try await performWikiLink(plan)
        case .researchAsset: return try await performResearchAsset(plan)
        case .paletteCardImage: return try await performPaletteCardImage(plan)
        }
    }

    // MARK: - Validation

    private func validate(_ plan: PromotionPlan) throws {
        // **Every file this plan copies, whichever row planned it** — the two
        // picture rows plan one and a region's palette row plans as many as it
        // holds (1C-d Task 12a). One spelling rather than one per arm: the well
        // and `research/` are both ordinary folders in the writer's project, so
        // a node naming a file that is gone is a real state on every row that
        // copies one, and "validate first, write second" is what keeps a
        // half-furnished palette card off the wall. `Promotion` cannot
        // pre-filter these — it is the pure half and touches no disk — so a
        // refusal here is the only honest answer to a preview that named the
        // picture.
        //
        // **Above the switch, and that position is the refusal ORDER** (review
        // Minor 3). Below it, a `.paletteCardImage` plan whose file and whose
        // card had both gone met `paletteCardIsGone` first — so the writer
        // picked another card and met `pictureIsGone` on the next attempt, two
        // round trips for one dead promotion. A missing file kills the promotion
        // whatever card is chosen; a missing card does not. The more fundamental
        // refusal goes first, and `test_aPromotionWhosePictureAndCardAreBothGone
        // NamesThePictureFirst` pins it so the next hoist is a decision.
        //
        // **`assetURL` throws its own refusal before this one can be reached**
        // (F8), and that is the right order: a path that escapes the project is
        // not a picture that is gone, and answering it in the writer's "no
        // longer in the project" words would describe a file that is very much
        // there.
        for picture in plan.pictures
        where !FileManager.default.fileExists(atPath: try assetURL(picture).path) {
            throw PromotionFailure.pictureIsGone(path: picture.assetPath,
                                                 source: plan.source)
        }
        switch plan.producedKind {
        case .researchNote, .paletteCard:
            guard !plan.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw PromotionFailure.emptyTitle }
            guard !plan.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw PromotionFailure.emptyBody(source: plan.source) }
        case .intentStatement:
            // **No title guard**, because `performCraftIntent` never reads one:
            // the intent doc is find-or-create at a fixed title and the body is
            // appended. Refusing a plan for a missing name would refuse it for
            // a field that changes nothing — and the sheet stopped asking for
            // one in the same edit, so the two agree.
            guard !plan.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw PromotionFailure.emptyBody(source: plan.source) }
        case .wikiLink:
            guard plan.wikiLinkWrite != nil else { throw PromotionFailure.missingWikiLinkWrite }
            guard !plan.linkAlreadyPresent
            else {
                throw PromotionFailure.linkAlreadyPresent(
                    destination: plan.destinationDescription)
            }
        case .researchAsset, .paletteCardImage:
            // **A FILE rather than a body, and that is why these are their own
            // arms.** A picture has no prose: routed through the arm above, every
            // owned promotion would refuse with `emptyBody` — "There is nothing
            // in this card to promote." — for the one thing that is not true of
            // it, and in the wrong noun besides
            // (`PromotionSource.noun`'s own reachability argument).
            let picture = try requirePicture(plan)
            if plan.producedKind == .paletteCardImage {
                // Read back off the live store, not off the plan: the picker was
                // built from a snapshot taken when the sheet opened, and
                // `addImage` would otherwise throw `structureMissing` — a
                // store-shaped sentence naming nothing the writer can act on —
                // AFTER the flush.
                guard let cardID = picture.paletteCardID,
                      store.loadPaletteCards().contains(where: { $0.researchItemId == cardID })
                else { throw PromotionFailure.paletteCardIsGone }
            }
        }
        // Asked of the index rather than of `manifest.research` directly, and
        // the difference is one case: since M1A a mark can name a STATEMENT, and
        // a research-only existence check would refuse that update as
        // `artifactMissing` — "no longer in the project", said of the writer's
        // intent, which is right there — instead of letting
        // `refuseIfNotAResearchNote` say what it actually is.
        if case .update(let itemID, _) = plan.mode, artifacts.title(of: itemID) == nil {
            throw PromotionFailure.artifactMissing(itemID)
        }
        // **A stale association, refused here rather than inside
        // `createResearchNote`.** The picker no longer offers a piece the router
        // throws on, but an association already made can go stale — the piece
        // deleted, or converted to a Collection reference piece. Without this the
        // writer met `ProjectStoreError`'s own sentence ("Referenced pieces keep
        // research in their own project: ref-1"), which names an id and describes
        // the store. And it belongs in `validate` because that is what makes it
        // write nothing: refused inside the creation call it would already have
        // been past the flush.
        if let failure = Promotion.pieceFailure(
            target: plan.producedKind, mode: plan.mode,
            piece: PromotionPiece.resolve(for: plan.source, in: model.scene, store: store),
            canCarryItsOwnPiece: Promotion.canCarryItsOwnPiece(plan.source, in: model.scene)) {
            throw failure
        }
    }

    /// Read every member note the link pass will read, BEFORE anything is
    /// created, marked or stamped (M6-PR-075, RULING-22, fixed 2026-08-09).
    ///
    /// **This file's contract is "validate first, write second — a refused
    /// promotion leaves nothing behind", and the link pass was outside it.**
    /// `writeOfferedLinks` runs last, after the artifact exists, its body is
    /// written, the source is marked and every contribution record is stamped;
    /// its `readBody` throws `unreadableFile` on a member's note that exists and
    /// will not read as UTF-8. So the writer read *"Maugham could not read what
    /// is already in research/… , so it did not write over it"* — true about the
    /// member's note, and false about the sentence they take from it, which is
    /// that nothing happened. The promotion had happened in full.
    ///
    /// The reads are the only fallible part of that pass that can be asked
    /// early: a destination that is GONE is skipped rather than refused (the
    /// honest skip `writeOfferedLinks` documents), and a statement is appended
    /// to through its op log with nothing to read back first. So this walks the
    /// same offers, resolves the same destinations, and reads the file arm —
    /// which is exactly what a refusal here has to be able to promise.
    ///
    /// **The flush comes first**, for `writeOfferedLinks`' own reason: a queued
    /// 750 ms save for a member's note would otherwise land between this check
    /// and the write, and the file this read a verdict from would not be the
    /// file that gets appended to.
    private func precheckOfferedLinks(_ plan: PromotionPlan) async throws {
        guard plan.linksAccepted, !plan.offeredLinks.isEmpty else { return }
        try? await store.documentStore?.flushPendingSave()
        for offer in plan.offeredLinks {
            // A member whose file is not on disk is refused here, before
            // anything is made: the link pass would refuse it after the
            // artifact and its mark exist (M6-PR-075).
            if case .researchFile(let item, let path) = writableDestination(of: offer.itemID),
               try readBody(atPath: path) == nil {
                throw PromotionFailure.destinationNotOnDisk(title: item.title)
            }
        }
    }

    /// Refuse an update whose target is not a plain research note.
    ///
    /// Read off the live manifest through the same index the sheet uses, so the
    /// performer and the preview cannot disagree about what an item *is*. The
    /// palette path needs no twin of this: `performPaletteCard`'s update branch
    /// reads the card back out of `loadPaletteCards()` and already throws
    /// `.artifactMissing` when the id is not a palette card, and craft intent is
    /// not updatable at all.
    private func refuseIfNotAResearchNote(_ itemID: String) throws {
        switch artifacts.kind(of: itemID) {
        case nil: return   // `artifactMissing`'s case, thrown by `validate`
        case .researchNote:
            // **The kind is the index's; whether Maugham may write it as a
            // note is the role's** (`ResearchTextRole`, the door's own
            // question). Asked here, before the Trash keeps a copy: a synced
            // manifest's `.document` naming the manuscript or a `.maugham/`
            // file is refused before anything is written, the Trash included.
            // A row with no file yet is `writeBody`'s `itemHasNoFile`.
            guard let item = TreeWalk.find(id: itemID, in: store.manifest.research),
                  item.path != nil else { return }
            guard case .note = ResearchTextRole.of(item, structure: store.manifest.structure,
                                                   research: store.manifest.research) else {
                throw PromotionFailure.artifactIsADifferentKind(itemID: itemID, found: "outside Research")
            }
        case .paletteCard:
            throw PromotionFailure.artifactIsADifferentKind(itemID: itemID,
                                                            found: "a palette card")
        case .craftIntent:
            // "a craft intent" rather than "the project's": since M1A a chapter
            // has one of its own, so naming the project's would be wrong about
            // which artifact was spared.
            throw PromotionFailure.artifactIsADifferentKind(itemID: itemID,
                                                            found: "a craft intent")
        case .researchAsset:
            // Not reachable from the UI — nothing offers an Update against a
            // picture's mark — and the cheapest possible insurance against the
            // one thing below this line: `updateResearchItem` renames the backing
            // file and `writeBody` writes over it, which for an asset means a
            // `.png` renamed to a card's first line with prose inside it.
            throw PromotionFailure.artifactIsADifferentKind(itemID: itemID,
                                                            found: "a picture")
        }
    }

    // MARK: - The four targets

    private func performResearchNote(_ plan: PromotionPlan) async throws -> PromotionResult {
        store.beginStructuralVerb(); defer { store.endStructuralVerb() }
        let itemID: String
        switch plan.mode {
        case .new:
            // **The piece decides where, and the deciding is not done here**
            // (spec §6.2). `ResearchScope.route` has routed `.document(id)` by
            // project type since the 2026-07-07 scoped-research milestone — the
            // piece's own `research/` for a collection loose piece, shared plus
            // a `linkResearch` record for a novel chapter, shared alone for a
            // short story or screenplay — and it writes the link itself. A
            // `switch manifest.type` in this file would be a second copy of that
            // table, and a copy is how the two drift.
            itemID = try await store.createResearchNote(
                scope: scope(for: plan.source), title: plan.title).id
        case .update(let existing, _):
            // **No scope on this arm, deliberately.** The artifact already
            // exists where it exists; an update is about the body, and re-filing
            // the writer's note — or retrofitting a link — because they changed
            // a card's association is exactly the surprise §6.1 forbids.
            //
            // **The plan is a SNAPSHOT and the artifact can change under it**,
            // so the kind is checked here as well as in `Promotion`: the sheet
            // read the manifest when it opened, and between then and Commit the
            // writer can have converted the note, moved it into the palette
            // group, or stamped it. Everything below this line renames a file
            // and writes raw scrap text over its body — cheap insurance against
            // doing that to a palette card.
            try refuseIfNotAResearchNote(existing)
            // **A rewrite does not rename** (M6-PR-038, RULING-22, fixed
            // 2026-08-09). This called `store.updateResearchItem(id:title:)`
            // with the plan's title, which was the CARD's first line — so a
            // writer who had renamed the note in the research pane got it
            // renamed back, and the file on disk moved with it
            // (`research/fog-act-ii.md` → `research/the-falls-at-night.md`).
            // Nothing on the sheet said the name would move; the mode picker and
            // the destination line both named the note by the writer's own title.
            // The artifact is already named, and an update is about the body —
            // `Promotion.plannedTitle` now carries the artifact's own name, and
            // this arm reads no name at all.
            //
            // **What it replaces is kept as a version, or nothing is written**
            // (M6-PR-037 as amended 2026-11-11, Denver's P1: the Trash entry
            // goes because a version is guaranteed). `writeBody(rewriting:)`
            // goes through the note door only, whose direct write keeps the
            // bytes it replaces before it writes them and refuses when it
            // cannot (`whenTheKeepFails(.direct(mustLand: false))`).
            itemID = existing
        }
        let rewriting: Bool
        if case .update = plan.mode { rewriting = true } else { rewriting = false }
        try await writeBody(plan.body, toItem: itemID, rewriting: rewriting)
        if case .update = plan.mode {
            // **The project was modified, and only this arm has to say so**
            // (whole-branch review, 2026-08-09). `createResearchNote` stamps and
            // saves the manifest on the `.new` arm; the rewrite arm used to
            // reach `updateResearchItem`, which did the same, and when M6-PR-038
            // took the rename away it took the stamp with it. A rewrite replaces
            // a note's whole body — the largest edit this file makes — and left
            // the project reading as untouched since the afternoon before, which
            // is what the Recents list orders on and what a sync layer compares.
            store.manifest.modified = Date()
            try await store.saveManifest()
        }
        let title = TreeWalk.find(id: itemID, in: store.manifest.research)?.title ?? plan.title
        // The mark BEFORE the offer: a link-write failure must not leave an
        // artifact the canvas has forgotten it produced, because the writer's
        // retry would then mint a second one.
        mark(itemID, for: plan.source,
             named: "Promotion Mark",
             contributors: plan.contributors)
        let written = try await writeOfferedLinks(plan, artifactTitle: title)
        return PromotionResult(createdItemID: itemID, title: title, writtenLinks: written)
    }

    private func performPaletteCard(_ plan: PromotionPlan) async throws -> PromotionResult {
        // **The flush is not optional here either**: a queued 750 ms
        // `scheduleFileSave` for this card would fire AFTER the promotion and
        // restore the pre-promotion prose. It runs before the
        // `loadPaletteCards()` read-back too, or the swatches and images
        // carried across would themselves be stale.
        try? await store.documentStore?.flushPendingSave()
        let itemID: String
        /// A Rewrite's one door, held strongly from the check to the write:
        /// `ProjectStore.documentStore` is weak and may go between them.
        var door: DocumentStore?
        switch plan.mode {
        case .new:
            // **A palette card is NEVER routed** (spec §6.2). The wall is
            // project-level and `addPaletteCard` has to put the card under the
            // palette group — a card filed into a piece's `research/` is off the
            // wall entirely. What the association buys the card is the LINK, and
            // only where the routing would have been `.sharedPlusLink`, read
            // from the same function the note path routes through so the
            // decision has one source.
            itemID = try await store.addPaletteCard(title: plan.title,
                                                    kind: plan.paletteKind).id
            if let documentID = linkTargetForCard(plan.source) {
                try await store.linkResearch(researchId: itemID, toDocumentId: documentID)
            }
        case .update(let existing, _):
            // Refused before anything is read or written, as the note arm's
            // `refuseIfNotAResearchNote` is: a card a synced manifest files
            // outside a research root is never written (`updatePaletteCard`
            // refuses it too).
            if let path = TreeWalk.find(id: existing, in: store.manifest.research)?.path,
               !ResearchTextRole.isInsideAResearchRoot(path, structure: store.manifest.structure) {
                throw PromotionFailure.artifactIsADifferentKind(itemID: existing, found: "outside Research")
            }
            // A Rewrite lands only through the note door, which keeps the
            // card's current text as a version first: with no window store
            // there is no door, and the palette funnel's raw fallback would
            // write over the card keeping nothing.
            guard let held = store.documentStore else {
                throw PromotionFailure.noteNotSaved(title: TreeWalk.find(id: existing, in: store.manifest.research)?.title ?? plan.title)
            }
            door = held
            itemID = existing
        }
        // Read the card back and replace ONLY the title, kind and body. A card
        // the writer has since given swatches, sensory notes or images must not
        // lose them to an update that was always about the prose.
        guard case let (current, read)? = store.readPaletteCard(itemID)
        else { throw PromotionFailure.artifactMissing(itemID) }
        // **The card's whole file as it is now is kept as a version before
        // the write, or the write is refused** (M6-PR-037 as amended
        // 2026-11-11, P1): `updatePaletteCard` writes through the note door,
        // whose direct write keeps what it replaces first. A version of the
        // FILE rather than the prose alone: restoring it brings back the card
        // exactly as it was, swatches and all, where the Trash entry this
        // replaced kept only the body.
        //
        // **A Rewrite never renames** (RULING-49): it writes the card's CURRENT
        // title, never the plan's, which is a snapshot from when the sheet
        // opened — a card renamed since would be renamed back, and that
        // rename would run (moving the file and rewriting its asset refs)
        // before the version is kept, so a refused Rewrite would leave the
        // card renamed. With no rename, nothing changes before the keep, and
        // a refused Rewrite leaves file, title, path and refs exactly as they
        // were. The write goes `through` the door held above, so it can never
        // fall to the funnel's raw fallback. A new card takes the plan's name.
        // Only over the bytes read: a card changed since is read again and
        // the prose put into it (#154 R5).
        let cardTitle = door == nil && !plan.title.isEmpty
            ? plan.title
            // The ROW's title (the heading in the file can lag a rename).
            : (TreeWalk.find(id: itemID, in: store.manifest.research)?.title ?? current.title)
        let promoted = { (card: PaletteCard) -> PaletteCard in
            PaletteCard(researchItemId: itemID, title: cardTitle, kind: plan.paletteKind,
                        swatches: card.swatches, notes: card.notes,
                        imagePaths: card.imagePaths, body: plan.body)
        }
        do {
            try await store.updatePaletteCard(
                promoted(current), through: door,
                reading: PaletteCardReading(read: read, remake: { promoted($0) }))
        } catch ProjectStoreError.researchTextNotSaved {
            throw PromotionFailure.noteNotSaved(title: current.title)
        }
        // **The pictures in the region, AFTER that write and never before**
        // (spec §6's 2026-07-29 amendment, built 1C-d Task 12a). The line above
        // writes the whole card from `current`, which was read before any
        // append — so appending first and updating second would carry the stale
        // image list back over the new one and drop every picture this promotion
        // just added. `addImage` reads the card fresh and appends, so each of
        // these lands on top of everything already there: the card's own
        // pictures, and the ones before it in the region's reading order.
        //
        // **Append, never replace** — the 1C-c2 Critical's exact shape is a
        // promotion that rewrites a palette card's backing file and takes its
        // swatches, kind, sensory notes and image references with it, and ⌘Z
        // gives back only the mark. `PromotionPicturePerformerTests` and
        // `PromotionRegionPicturePerformerTests` both assert the card's earlier
        // images survive rather than assuming it.
        for picture in plan.pictures {
            _ = try await store.addImage(toPaletteCard: itemID,
                                         fileURL: try assetURL(picture))
        }

        let title = TreeWalk.find(id: itemID, in: store.manifest.research)?.title ?? plan.title
        mark(itemID, for: plan.source,
             named: "Promotion Mark",
             contributors: plan.contributors)
        let written = try await writeOfferedLinks(plan, artifactTitle: title)
        return PromotionResult(createdItemID: itemID, title: title, writtenLinks: written)
    }

    /// Add this card's words to the end of an intent statement (M1A).
    ///
    /// **The statement is found by SCOPE, and the scope is the source's own
    /// document.** Nothing here reads a path prefix, which is what the old craft
    /// intent was located by and what forced its narrowing rule — see
    /// `intentScope` for the rule that replaced it.
    private func performCraftIntent(_ plan: PromotionPlan) async throws -> PromotionResult {
        // Find-or-create, idempotent: one statement per (kind, scope).
        let statement = try await store.createStatement(kind: .intent,
                                                        scope: intentScope(plan.source))
        try await store.appendToStatement(plan.body, to: statement,
                                          session: Self.promotionSession)
        // `plan.contributors` rather than `[]`, and it is not defensive padding:
        // only a scrap can reach an intent statement today (`Promotion.targets`
        // offers a region `.researchNote` and `.paletteCard` only), so this list
        // is always empty — but writing `[]` here would be a second rule about
        // who records, and if a region ever gains this target the second rule is
        // the one that would silently be wrong.
        mark(statement.id, for: plan.source, named: "Promotion Mark",
             contributors: plan.contributors)
        return PromotionResult(createdItemID: statement.id,
                               title: ArtifactIndex.statementTitle(
                                statement, documentTitle: documentTitle),
                               writtenLinks: [])
    }

    /// Session id for the ops a promotion writes when no pane has the statement
    /// open. Stable for the launch, like every other session stamp.
    private static let promotionSession = "promotion-\(UUID().uuidString)"

    /// The two places a mark's artifact can be WRITTEN — `manifest.research`
    /// first (every pre-M1A case, unchanged), else `manifest.statements`.
    ///
    /// **One spelling, because the preview and the commit must agree about what
    /// "writable" means.** `Promotion.targets`/`plan`/`blockedReason` resolve a
    /// mark through `ArtifactIndex`, which has read both registries since M1A —
    /// so a line drawn from an intent card previews as a real promotion and then
    /// met `artifactMissing` at Commit, told that the writer's intent is "no
    /// longer in the project" while it is open in the pane beside them. This is
    /// the write side of that index, and it is a separate resolver rather than
    /// `ArtifactIndex` itself because the two questions differ: the index knows
    /// what an artifact is CALLED, and this knows where its words go.
    ///
    /// A research item with no `path` stays unwritable, as it always was.
    private enum WritableDestination {
        case researchFile(item: ResearchItem, path: String)
        case statement(Statement)
    }

    private func writableDestination(of itemID: String) -> WritableDestination? {
        if let item = TreeWalk.find(id: itemID, in: store.manifest.research),
           let path = item.path {
            return .researchFile(item: item, path: path)
        }
        if let statement = store.manifest.statements.first(where: { $0.id == itemID }) {
            return .statement(statement)
        }
        return nil
    }

    private func performWikiLink(_ plan: PromotionPlan) async throws -> PromotionResult {
        guard let link = plan.wikiLinkWrite else { throw PromotionFailure.missingWikiLinkWrite }
        // No mark on either arm: a line's artifact is text inside somebody
        // else's note, and a flag on the line could disagree with what is there.
        switch writableDestination(of: link.intoItemID) {
        case nil:
            throw PromotionFailure.artifactMissing(link.intoItemID)
        case .researchFile(let first, _):
            try? await store.documentStore?.flushPendingSave()
            // The plan's own check was against a SNAPSHOT taken when the sheet
            // opened. This one is against the file — and it compares link
            // TARGETS, not spellings (RULING-50): a plain link already there
            // refuses a labelled twin the raw text check would have missed.
            let item = try await appendToResearchFile(first, link.intoItemID) { body in
                guard !Promotion.alreadyLinks(to: link.targetTitle, in: body) else {
                    throw PromotionFailure.linkAlreadyPresent(
                        destination: plan.destinationDescription)
                }
                return body + link.appendedText
            }
            guard let item else { throw PromotionFailure.artifactMissing(link.intoItemID) }
            return PromotionResult(createdItemID: item.id, title: item.title, writtenLinks: [])
        case .statement(let statement):
            // **The freshest text, and not the file.** `statementText`'s live arm
            // reads the pane's own `Document`, which leads the op log by a burst
            // window — the file arm's read-the-destination dedupe, asked of the
            // representation that is true for a statement (tripwire 20).
            //
            // **No flush dance, and its absence is the point**: an op-log append
            // cannot be raced by the debounced 750 ms save the way a
            // read-append-write over a whole file can (`appendToStatement`'s own
            // rule). `link.linkText` rather than `link.appendedText` for the same
            // reason — `statementAppending` owns the blank line between what is
            // there and what is arriving, so pre-padded text would double it.
            guard !Promotion.alreadyLinks(to: link.targetTitle,
                                          in: try store.statementText(of: statement)) else {
                throw PromotionFailure.linkAlreadyPresent(
                    destination: plan.destinationDescription)
            }
            try await store.appendToStatement(link.linkText, to: statement,
                                              session: Self.promotionSession)
            return PromotionResult(
                createdItemID: statement.id,
                title: ArtifactIndex.statementTitle(statement, documentTitle: documentTitle),
                writtenLinks: [])
        }
    }

    // MARK: - The picture (spec §6's 2026-07-30 amendment)

    /// File a COPY of the owned picture in `research/`.
    ///
    /// **A copy, and the node stays owned** (§6.1's ruling 1). Nothing here
    /// touches `canvas_assets/` or the node's kind: `createResearchAsset` copies
    /// through `DocumentStore.executeCopy`, so the canvas keeps its picture and
    /// research gets one of its own — exactly as promoting a scrap leaves the
    /// card's words on the canvas. Handing the file over instead would make this
    /// the one verb on the surface that moves, and a writer who promoted and
    /// then pressed ⌘Z would be relying on a file move to reverse.
    ///
    /// **The scope is `Promotion.piece`'s, unchanged.** `createResearchAsset` and
    /// `createResearchNote` are two arms of the same `ResearchScope.route`, so a
    /// picture in a region bound to a chapter is filed the way a note from that
    /// region would be — including the `linkResearch` record on a novel, which
    /// the router writes itself.
    private func performResearchAsset(_ plan: PromotionPlan) async throws -> PromotionResult {
        let picture = try requirePicture(plan)
        let item = try await store.createResearchAsset(scope: scope(for: plan.source),
                                                       fromURL: try assetURL(picture))
        // The MARK, because this promotion produced an artifact of its own —
        // "I am this thing" is true of it, which is what `promotedItemID` means.
        mark(item.id, for: plan.source, named: Self.pictureStep,
             contributors: plan.contributors)
        return PromotionResult(createdItemID: item.id, title: item.title, writtenLinks: [])
    }

    /// Append a COPY of the owned picture to an existing palette card's image
    /// well.
    ///
    /// **It records a CONTRIBUTION and never the mark, and that is the whole of
    /// this method's design** (spec §6.3's rule, arriving on a new row).
    /// `promotedItemID` means *"I am this artifact"* and
    /// `Promotion.existingArtifact` reads it — only it — to offer **Rewrite**.
    /// A picture stamped with the palette card's id would therefore offer, on
    /// the second promotion, to rewrite a card holding swatches, sensory notes
    /// and other images with one photograph: the 1C-c2 Critical exactly, and the
    /// failure §6's amendment names. What is true is that the picture is *in*
    /// that card, alongside whatever else is, which is what the contribution
    /// record says.
    ///
    /// **The flush is not optional**, for `performPaletteCard`'s reason: the
    /// palette seam does not flush, and a queued 750 ms save for this card — the
    /// writer was editing it in the research pane a moment ago — would otherwise
    /// fire after the append and restore the pre-append image list.
    private func performPaletteCardImage(_ plan: PromotionPlan) async throws -> PromotionResult {
        let picture = try requirePicture(plan)
        guard let cardID = picture.paletteCardID else { throw PromotionFailure.paletteCardIsGone }
        try? await store.documentStore?.flushPendingSave()
        // `addImage(toPaletteCard:fileURL:)` — the ingestion pair §3.1's
        // amendment names, and the same call `InboxStore.promoteToPaletteCard`
        // makes for a photograph one hop earlier. It copies into the card's
        // `<slug>_assets/`, appends the path, and preserves everything else on
        // the card; the canvas is a caller here, never a storage decision.
        let card = try await store.addImage(toPaletteCard: cardID,
                                            fileURL: try assetURL(picture))
        recordPicture(in: cardID, on: picture.node)
        return PromotionResult(createdItemID: cardID, title: card.title, writtenLinks: [])
    }

    /// The undo step both picture rows register. One name, because the writer
    /// took one action and reads this in the Edit menu.
    private static let pictureStep = "Promote Picture"

    /// The ONE picture the two picture rows promote.
    ///
    /// **`first` rather than an assertion that there is exactly one**, and the
    /// refusal is for an EMPTY list rather than a missing value since 1C-d Task
    /// 12a widened the field to a list for the region's row. Both of these rows
    /// are planned by `picturePlan`, which builds a single-element list, so a
    /// second element here is unreachable and a `count == 1` guard would be a
    /// rule with no failure behind it. What IS reachable is empty — the node
    /// stopped being an owned item between the sheet opening and Commit, or a
    /// caller hand-built the plan — and this refuses rather than reaching into
    /// the scene for a substitute file.
    private func requirePicture(_ plan: PromotionPlan) throws -> PromotedPicture {
        guard let picture = plan.pictures.first else { throw PromotionFailure.nothingToCopy }
        return picture
    }

    /// The owned file, absolute. The stored path is project-relative and stays
    /// that way — see `CanvasItemReference.owned(path:)` for what an absolute one
    /// costs — so this is the one place it is resolved against the project, and
    /// therefore the one place the containment gate runs (F8, issue #28).
    ///
    /// **It throws, and the throw is the point.** The path comes from a sidecar,
    /// and promotion is the act that reads the file it names and writes a copy
    /// into the writer's research tree — so a `../` here files a file the project
    /// does not own as though it were the project's. `SafeRelativePath.resolve`
    /// returns exactly the URL `appendingPathComponent` returned before it, so
    /// nothing about a legitimate path changes.
    ///
    /// **`PathError` reaches the writer as itself rather than as a
    /// `PromotionFailure`**: every case of that enum is a sentence about
    /// something the writer did — a name they left blank, a card they deleted —
    /// and a corrupted or hostile sidecar is not one of those. It surfaces the
    /// way every other unexpected failure on this path does, through
    /// `perform`'s `throws` and `ProjectWindow.commit`'s `localizedDescription`.
    private func assetURL(_ picture: PromotedPicture) throws -> URL {
        try SafeRelativePath.resolve(picture.assetPath, under: store.url)
    }

    /// **Stamp WITHOUT clearing, and that is the difference from `record`.**
    /// A region's note is rewritten from its current members, so that path
    /// clears every record naming the artifact before it stamps; an image well
    /// is APPENDED to, and the card's earlier pictures are still in it. Routing
    /// this through `record` would make the second picture promoted onto a card
    /// erase the first one's record — a false sentence in a pane, which is the
    /// bug §6.3 exists to remove.
    ///
    /// One `mutateFromInspector` bracket, so one ⌘Z takes the record back
    /// (tripwire 32; the bracket cannot be `mutate`, and this can run while a
    /// focused scrap holds "Edit Scrap" open).
    private func recordPicture(in cardID: String, on node: CanvasNodeID) {
        model.mutateFromInspector(Self.pictureStep) {
            $0.addContribution(cardID, to: node)
        }
        model.bumpSceneRevision()
    }

    // MARK: - The offer (§6.1: may suggest, must never impose)

    /// Append `[[artifact]]` to each offered member's OWN artifact — the member
    /// pointing at what the region produced. Runs only when the writer accepted.
    ///
    /// **Returns what it actually WROTE, not what was offered.** Two members are
    /// skipped rather than written: one whose artifact already holds the link,
    /// and one that is genuinely gone since the sheet opened. "Linked 2 notes"
    /// when it linked none is a lie on a surface whose whole promise is that you
    /// can see what a command will do.
    ///
    /// **F10 (2026-08-09 audit): the offer counted an intent-marked member and
    /// this loop silently skipped it**, because it only ever looked the member
    /// up in `store.manifest.research` — a statement lives in
    /// `store.manifest.statements` and has no `path`. "Also link 2 cards"
    /// linked 1, the same lie the doc comment above already forbids, just
    /// reached through the offer rather than the confirmation. `writableDestination`
    /// (Task 3) resolves either registry, so the statement member now gets the
    /// same link a research note does.
    ///
    /// **The count reaches the writer through `PromotionResult.confirmation(for:)`**,
    /// and this sentence used to be false: `CanvasPromotionModifier.commit`
    /// discarded the whole result, so every field here was built and thrown
    /// away. A rule whose stated reason is false is worse than no rule, and
    /// `PromotionCommandTests`' census now requires that call site by name.
    @discardableResult
    private func writeOfferedLinks(_ plan: PromotionPlan,
                                   artifactTitle: String) async throws -> [CanvasNodeID] {
        guard plan.linksAccepted, !plan.offeredLinks.isEmpty else { return [] }
        let link = Promotion.linkText(to: artifactTitle, label: nil)
        try? await store.documentStore?.flushPendingSave()
        var written: [CanvasNodeID] = []
        for offer in plan.offeredLinks {
            switch writableDestination(of: offer.itemID) {
            case nil:
                continue   // genuinely gone since the sheet opened — the honest skip
            case .researchFile(let first, _):
                // Target-based, one spelling with `performWikiLink`'s guards
                // (RULING-50). For the plain link this pass writes the raw
                // containment test was already equivalent — the brackets close
                // the token — but two spellings of one identity is how the
                // asymmetry shipped in the first place.
                var alreadyLinked = false
                let item = try await appendToResearchFile(first, offer.itemID) { body in
                    alreadyLinked = Promotion.alreadyLinks(to: artifactTitle, in: body)
                    return alreadyLinked ? nil : body + "\n\n" + link + "\n"
                }
                // Gone since the sheet opened (the honest skip), or linked already.
                guard item != nil, !alreadyLinked else { continue }
                written.append(offer.node)
            case .statement(let statement):
                guard !Promotion.alreadyLinks(to: artifactTitle,
                                              in: try store.statementText(of: statement))
                else { continue }
                try await store.appendToStatement(link, to: statement,
                                                  session: Self.promotionSession)
                written.append(offer.node)
            }
        }
        return written
    }

    // MARK: - Disk

    /// **Append to a research note's text, only over what was read** (#154
    /// R5 and its comment): the flushes and settles before the read are
    /// awaits, and a note can move or change during any of them.
    ///
    /// Each attempt settles the note's edits, then looks the destination up
    /// again (`writableDestination`), reads it and hands the door the text
    /// with the bytes it was made from, with no await between the lookup,
    /// the read and the door's call. A file missing where the manifest names
    /// it is refused, never appended to as empty; a note the door finds
    /// changed is read and appended to again, once; a second change is
    /// refused. Both refusals are `destinationMoved`, and nothing is written.
    ///
    /// `append` makes the new text from the body read (nil: nothing to
    /// write); it may throw a refusal. Returns the item appended to (or
    /// whose append was nil), nil when the destination is gone from Research.
    private func appendToResearchFile(
        _ first: ResearchItem, _ itemID: String,
        _ append: (String) throws -> String?
    ) async throws -> ResearchItem? {
        for _ in 1...2 {
            await store.documentStore?.settleResearchNoteEdits(itemId: first.id)
            await destinationSettledForTesting?(first.id)
            switch writableDestination(of: itemID) {
            case nil:
                return nil
            case .statement:
                throw PromotionFailure.destinationMoved(title: first.title)
            case .researchFile(let item, let path):
                guard let read = try readBody(atPath: path) else {
                    throw PromotionFailure.destinationMoved(title: item.title)
                }
                guard let text = try append(read.text) else { return item }
                switch try await write(text, over: item, at: path, expecting: read.bytes) {
                case .written: return item
                case .changedSinceRead: continue
                }
            }
        }
        let title = TreeWalk.find(id: itemID, in: store.manifest.research)?.title ?? first.title
        throw PromotionFailure.destinationMoved(title: title)
    }

    /// What one write through `write(_:over:at:)` did.
    private enum NoteWrite { case written, changedSinceRead }

    /// Write a body to a research item's file.
    ///
    /// **The flush is not optional** (`AddNoteTool.swift:48-55`): a queued 750 ms
    /// `scheduleFileSave` for this path otherwise fires AFTER the write and
    /// overwrites it with stale content.
    /// `rewriting`: a Rewrite, which lands only when the text it replaces
    /// was kept as a version — through the note door, never the raw
    /// no-`DocumentStore` fallback (`write(_:over:at:requiringTheDoor:)`).
    private func writeBody(_ text: String, toItem id: String, rewriting: Bool) async throws {
        guard let item = TreeWalk.find(id: id, in: store.manifest.research),
              let path = item.path else { throw PromotionFailure.itemHasNoFile(id) }
        try? await store.documentStore?.flushPendingSave()
        try await write(text, over: item, at: path, requiringTheDoor: rewriting)
    }

    /// **A note's or a palette card's text goes through the note door** (note
    /// versions plan 2; cards since 2026-11-11): what it replaces is kept as a
    /// version, and an editor open on it reloads. A write with no
    /// `DocumentStore` keeps `write(_:toPath:of:)`. The door writing nothing
    /// throws, so the promotion says the note is unchanged. An item that is
    /// neither a note nor a card inside a research root (`ResearchTextRole`
    /// nil: a synced manifest's `.document` naming the manuscript or a
    /// `.maugham/` file) is refused and never written. `requiringTheDoor`
    /// (a Rewrite) refuses rather than take the raw fallback, which keeps
    /// nothing.
    ///
    /// `expecting`: the bytes `text` was made from (a link-append's read);
    /// the door writes nothing over anything else (`.changedSinceRead`).
    @discardableResult
    private func write(_ text: String, over item: ResearchItem, at path: String,
                       requiringTheDoor: Bool = false,
                       expecting: ResearchNoteExpectation? = nil) async throws -> NoteWrite {
        guard ResearchNoteDoor.takes(item, structure: store.manifest.structure) else {
            throw PromotionFailure.artifactIsADifferentKind(itemID: item.id, found: "outside Research")
        }
        guard let ds = store.documentStore else {
            if requiringTheDoor { throw PromotionFailure.noteNotSaved(title: item.title) }
            // A store that had a DocumentStore and lost it (teardown) refuses
            // rather than write raw (#141 N6).
            guard store.rawNoteWriteWithNoDoor() == .allowed else {
                throw ProjectStoreError.noteWriteRefusedAsTheProjectCloses
            }
            try await write(text, toPath: path, of: item)
            return .written
        }
        switch await ds.saveResearchNote(itemId: item.id, text: text, expecting: expecting, from: store) {
        case .saved: return .written
        case .changedSinceTheCallerRead: return .changedSinceRead
        // The door's notice is the refusal: nothing more is said.
        case .notSaved: throw ResearchTextRefusedAndSaid(title: item.title)
        case .notSavedSilently: throw PromotionFailure.noteNotSaved(title: item.title)
        }
    }

    /// Text with no `DocumentStore`, in a store never given one (a load-only
    /// context such as a unit test; `rawNoteWriteWithNoDoor`): the direct
    /// write, mirroring `ProjectStore+Palette.paletteCoordinatedWrite`'s
    /// fallback. It keeps nothing.
    private func write(_ text: String, toPath path: String, of item: ResearchItem) async throws {
        // Its caller asked the role already; asked again at the write itself.
        guard ResearchTextRole.isInsideAResearchRoot(path, structure: store.manifest.structure) else {
            throw PromotionFailure.artifactIsADifferentKind(itemID: item.id, found: "outside Research")
        }
        try text.write(to: try store.resolvedProjectPathToChange(path),  // raw-research-text: no-door fallback
                       atomically: true, encoding: .utf8)
    }

    /// What is already in the destination, for the paths that APPEND to it and
    /// write the result back — `performWikiLink` and `writeOfferedLinks`
    /// (through `appendToResearchFile`) — and the bytes it was read from, the
    /// expectation the door writes over (#154 R5). (`performCraftIntent` was
    /// a third until M1A; a statement is appended to through its op log,
    /// which has no read-back-and-rewrite step to be raced.)
    ///
    /// **Three answers, not two, and a `try?` cannot tell them apart.** An
    /// empty file is legitimately empty: a just-created research note is a
    /// zero-byte file. **No file at the path the manifest names is nil**, and
    /// every caller refuses it (#154's comment): it answered `""`, so the
    /// link alone was written there while the note's words were wherever
    /// the note had gone. A note this promotion has just created would be
    /// the one exception (`.noFile`), and no append path reaches one: a new
    /// note is written whole by `writeBody`, never appended to. A file that
    /// exists and will not read — manifest/disk drift, a decoding failure, an
    /// uncoordinated read racing an iCloud materialise — throws
    /// `unreadableFile`: swallowed, an unreadable note becomes the link and
    /// nothing else, and the writer's words are gone (constitution must #1).
    ///
    /// The `// adr-0018-ok:` annotation sits on the line the read STARTS on,
    /// which is what the whole-tree ADR 0018 guard scans for.
    private func readBody(atPath path: String) throws -> (text: String, bytes: ResearchNoteExpectation)? {
        let url = try store.resolvedProjectPath(path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url),  // adr-0018-ok: a research note is not manuscript — no op log, no second representation to drift from
              let text = String(data: data, encoding: .utf8) else {
            throw PromotionFailure.unreadableFile(path)
        }
        return (text, .of(data))
    }

    // MARK: - The piece (spec §6.2)

    /// The scope a new research note is created in — the source's piece by
    /// `Promotion.piece`'s precedence (its own, else its home region's, else
    /// none), or the project's own research.
    ///
    /// It hands `ResearchScope` a piece id and nothing else. Which of the four
    /// rows of §6.2's table that is, and whether a link record gets written, is
    /// `route(_:shared:piece:)`'s answer and not this file's.
    private func scope(for source: PromotionSource) -> ResearchScope {
        Promotion.piece(for: source, in: model.scene).map(ResearchScope.document) ?? .shared
    }

    /// The document a `.sharedPlusLink` routing would have linked the new note
    /// to — the only case in which a palette card takes a link.
    ///
    /// **`try?` rather than `try`, and that is the whole of "nothing
    /// otherwise".** `researchRouting` throws for an id it cannot route (a
    /// collection reference piece, a group, an id since deleted). The card is
    /// created regardless — the wall is project-level — so a throw here would
    /// have to arrive AFTER `addPaletteCard`, leaving a card on the wall and
    /// reporting a failure: the half-created artifact this file's contract
    /// refuses to produce. A piece that cannot be routed buys the card no link,
    /// which is what §6.2 says it should.
    private func linkTargetForCard(_ source: PromotionSource) -> String? {
        guard let piece = Promotion.piece(for: source, in: model.scene),
              let routing = try? store.researchRouting(forDocumentId: piece),
              case .sharedPlusLink(let documentID) = routing else { return nil }
        return documentID
    }

    /// The scope an intent statement is found in: the source's own piece, on
    /// **every** routed row.
    ///
    /// **The narrowing rule died with the defect it existed for** (M1A). This
    /// returned a piece only where `researchRouting` answered `.pieceFolder` —
    /// a Collection loose piece — because `craftIntentItem(forPieceId:)` located
    /// an existing intent doc by that piece's research PATH PREFIX, which a
    /// novel chapter has none of: a chapter's intent doc would land in shared
    /// `research/` where the lookup never looked, and the next promotion would
    /// mint a second one. A statement is found by scope in the manifest, so
    /// there is no prefix to be nil and a chapter's intent is the chapter's.
    ///
    /// **What survives is the fallback, and it is a ruling rather than a
    /// leftover.** A piece the router refuses — deleted since, a group, a
    /// Collection *reference* piece whose research belongs to its own project —
    /// scopes to the project. `Promotion.pieceFailure` says so from the other
    /// side: `.intentStatement` is deliberately not a `scopedTarget`, "the craft
    /// intent falls back to project scope by design", so refusing here would
    /// make a stale association cost the writer a promotion that has always
    /// worked. `isResearchScopeTarget` is the exact predicate:
    /// `createStatement`'s own guard (a `.document` in this project's structure)
    /// is strictly weaker, so anything it accepts this has already accepted.
    private func intentScope(_ source: PromotionSource) -> Statement.Scope {
        guard let piece = Promotion.piece(for: source, in: model.scene),
              store.isResearchScopeTarget(piece) else { return .project }
        return .document(piece)
    }

    // MARK: - The mark

    private func isRegion(_ source: PromotionSource) -> Bool {
        if case .region = source { return true }
        return false
    }

    /// The one scene change a promotion makes, through the outside verb — the
    /// source's own mark **and** the contribution record on every card whose
    /// words went into the artifact (spec §6.3).
    ///
    /// **ONE bracket, and that is the whole reason this is one function.**
    /// §6.3's "one gesture, one undo step": a ⌘Z that took back the region's
    /// mark and left its members claiming a note the region no longer names is
    /// two truths on one screen, which is the defect §6.3 exists to fix
    /// arriving through the undo stack instead. A second
    /// `mutateFromInspector` would not merely split the step — nested inside
    /// this one it takes no snapshot and registers nothing, so the records
    /// would sit on no undo step at all and ride into the writer's next
    /// sentence (tripwire 32).
    ///
    /// `contributors` is empty for a scrap and a line, so the stamping is a
    /// no-op there and only a region's promotion writes records.
    private func mark(_ itemID: String, for source: PromotionSource, named: String,
                      contributors: [CanvasNodeID]) {
        switch source {
        case .scrap(let node):
            model.mutateFromInspector(named) {
                $0.setPromotedItem(itemID, for: node)
                Self.record(itemID, contributors: contributors, in: &$0)
            }
        case .region(let region):
            model.mutateFromInspector(named) {
                $0.updateRegion(region) { $0.promotedItemID = itemID }
                Self.record(itemID, contributors: contributors, in: &$0)
            }
        case .line:
            return   // nothing on a line to mark; no undo step either
        }
        model.bumpSceneRevision()
    }

    /// Rebuild the set of cards recording that their words are inside `itemID`.
    ///
    /// **Clear first, then stamp** (§6.3: "an update re-records"). An update
    /// rewrites the artifact from the region's CURRENT members, so the record
    /// has to follow the same set: a card that has left since must stop
    /// claiming the note, and one that joined must start. Stamping alone would
    /// leave the departed card pointing at a note its words are no longer in —
    /// the same false sentence in the inspector that §6.3 was written to
    /// remove, one promotion later.
    ///
    /// The clear is **scoped to this artifact**, so this promotion cannot wipe a
    /// record naming somebody else's note. On a `.new` promotion the id is
    /// freshly minted and the clear matches nothing.
    ///
    /// **But the record is SINGLE-VALUED, and the most recent contribution
    /// wins** — the scope limits the *clear*, not the *stamp*. Reachable, and
    /// intended: card X lives in region A, A is promoted so X records A's note;
    /// X is dragged into region B (`CanvasMembership.join` moves the home, and
    /// there is only ever one home), B is promoted, and the stamp **overwrites**
    /// X's record with B's note. A's note was never rewritten, so X's words
    /// really are in both and the inspector names only the later one. It is the
    /// honest cost of one field: recording a *set* would put a growing,
    /// never-collected list of ids on every node, each of which can dangle, to
    /// describe a snapshot the writer took once — and the field is provenance,
    /// which the most recent act is the most useful reading of. Pinned by
    /// `PromotionContributionPerformerTests`, so the next author reads it as a
    /// decision rather than as a bug to fix.
    ///
    /// **It runs on the scrap arm too, and that is the right answer rather than
    /// an oversight.** `contributors` is empty there, so nothing is stamped —
    /// but if a single card's promotion ever rewrote an artifact other cards
    /// claim, their words really would no longer be in it, and the clear is
    /// what keeps the record meaning what it says. Not reachable from the UI
    /// today: `existingArtifact` offers an Update off `promotedItemID` alone
    /// (§6.3), so a scrap can only rewrite an artifact it produced itself.
    /// **The clear is scoped to the artifact AND to what this path can have
    /// written** (1C-d Task 8, review M1). A palette card now has two producers
    /// with different semantics: a region rewrites one from its current members,
    /// and a picture is *appended* to one. Scoped to the id alone, the sequence
    /// is reachable and silent — promote region R to card P, promote an owned
    /// picture onto P, then re-promote R with **Update**, and the picture's
    /// record is cleared while its image is still in P's well. The pane then says
    /// nothing about a photograph that is demonstrably on that card, which is
    /// §6.3's own false-pane defect in its mild direction.
    ///
    /// **An item node is skipped, and 1C-d Task 12a changed the REASON without
    /// changing the predicate — which is worth reading before touching either.**
    /// It was "this path can never have stamped one": `contributors` came from
    /// `Promotion.regionBodies`, which reads the scrap table and cannot see a
    /// picture. That is now false — a region's palette promotion carries the
    /// pictures in it and records them (spec §6.3's 2026-07-31 amendment) — and
    /// the skip is nevertheless still right, for a stronger reason:
    ///
    /// **a picture's contribution is never undone by a rewrite, because the
    /// image well is append-only for every producer.** `performPaletteCard`'s
    /// update branch replaces the title, the kind and the BODY and carries
    /// `current.imagePaths` across untouched; `addImage` appends. So a picture
    /// that has since left the region still has its image on that card, and a
    /// card whose words have left really has had them written out of the body.
    /// The record follows what the artifact still CONTAINS, which is the rule
    /// this whole function is an expression of — the id scope is the same rule
    /// on the axis the kind cannot see.
    ///
    /// The stamp is deliberately not filtered: an item node in `contributors`
    /// is a picture this promotion just copied, and it must record that.
    private static func record(_ itemID: String, contributors: [CanvasNodeID],
                               in scene: inout CanvasScene) {
        // Per-artifact on BOTH sides (RULING-51): the removal takes back only
        // THIS artifact's fact from cards that no longer feed it, and the stamp
        // appends rather than overwrites — a record naming another artifact is
        // a fact this promotion has no standing to discard.
        for node in scene.unorderedNodes
        where node.contributedToItemIDs.contains(itemID) && node.kind.isScrap {
            scene.removeContribution(itemID, from: node.id)
        }
        for node in contributors { scene.addContribution(itemID, to: node) }
    }
}
