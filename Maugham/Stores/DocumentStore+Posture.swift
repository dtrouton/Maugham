import Foundation
import MaughamCore

/// **The posture door's state, one per `DocumentStore`** (P3c Task 2).
///
/// Held by the store as a single stored property (an extension cannot declare
/// one) and read only through `DocumentStore+Posture`. Two fields are observed
/// — `epoch`, which every trust change and manifest adoption bumps, and
/// `overridden`, the root's *Edit Anyway* set — so a view that asks
/// `posture(forDocId:)` in its `body` re-renders when either moves. Everything
/// else is bookkeeping a view must not re-render over.
@MainActor
@Observable
final class PostureBook {

    /// Bumped on every trust change (`DocumentStore.invalidateTrust`), on every
    /// manifest adoption, and again whenever the off-main refresh that follows
    /// either one lands. The permit cache is cleared with it.
    fileprivate(set) var epoch = 0

    /// **Pieces whose owner this window has chosen not to yield to** (plan
    /// ruling R2): the root's *Edit Anyway*. Per store — so per window — per
    /// piece, for the session. Never persisted, never synced.
    fileprivate(set) var overridden: Set<String> = []

    /// **Locked chapters this window chose to write before their history
    /// arrived** (RULING-71): *Edit Anyway* over the waiting pane. A different
    /// question from `overridden` (that one is a yield to a person; this is a
    /// wait for a file), so a different set — per store, so per window, per
    /// chapter, for the session; never persisted, never synced. Asked only by
    /// the editor's load, and only matters while the chapter has no history:
    /// once the opening is minted the load never consults it again. Not
    /// observed: no view's `body` reads it.
    @ObservationIgnored fileprivate(set) var editedAnyway: Set<String> = []

    fileprivate struct Key: Hashable {
        let docId: String
        let actor: DeviceActor
    }

    /// docId → the piece it is ABOUT (a piece, or its statement), in THIS
    /// epoch — asked only while somebody is yielded to.
    @ObservationIgnored fileprivate var pieceOf: [String: String?] = [:]

    /// path → the id `resolveDocId` answered for a path that is neither open
    /// nor in the live manifest, in THIS epoch (m4) — a research note, a
    /// headless store's every path, a file the manifest does not hold yet.
    /// Without it each such question decoded the manifest from disk, once per
    /// view-body call. Forgotten with the permits on every clearing bump (a
    /// trust change, a manifest adoption), so an adopted manifest that now
    /// names the path is read afresh.
    ///
    /// **Honest** (P3 plan 3 Task 6): an id the manifest NAMED is kept for the
    /// epoch; an id `resolveDocId` had to FABRICATE (the path is in no
    /// manifest, so it hashed one) is kept only while the manifest file is the
    /// one it was fabricated from (`manifestStamp`) — so a piece created after
    /// the miss, by a write no adoption reported, resolves to its real id on
    /// the next ask. The `?? path` fallback for a resolve that THREW is never
    /// kept at all.
    @ObservationIgnored fileprivate var docIdOfUnknownPath: [String: UnknownPathAnswer] = [:]

    /// One cached answer for an unknown path: the id, whether the manifest
    /// NAMED it (then the epoch alone governs it), and the manifest file it
    /// was read from (nil: there was none), which a fabricated id must still
    /// match to be answered.
    fileprivate struct UnknownPathAnswer {
        let docId: String
        let named: Bool
        let readFrom: ManifestFileStamp?

        func stillAnswers(under stamp: ManifestFileStamp?) -> Bool {
            named || readFrom == stamp
        }
    }

    /// The permit answered for each `(docId, actor)` in THIS epoch.
    @ObservationIgnored fileprivate var permits: [Key: LocalWritePermit] = [:]

    /// The permit answered for each `(docId, actor)` TRANSLATION question in
    /// THIS epoch (`translationPosture(forDocId:as:)`) — kept apart from
    /// `permits`, because a figure's id asks two different questions: editing
    /// the figure (`.figure`) and translating it (`.figureTranslation`).
    /// Forgotten at EVERY epoch bump, clearing or not: no refresh warms it, so
    /// the redraw a refresh's bump causes asks afresh off the table it warmed.
    @ObservationIgnored fileprivate var translationPermits:
        [Key: (permit: LocalWritePermit, piece: String?)] = [:]

    /// The last permit answered for each key in ANY epoch — the provisional
    /// answer while a refresh is in flight, never a cache hit.
    @ObservationIgnored fileprivate var lastKnown: [Key: LocalWritePermit] = [:]

    /// Every `(docId, actor)` this window has asked about, in any epoch — what
    /// a refresh warms ahead of its epoch bump (Task 10, ruling AD), so the
    /// redraw the bump causes is answered from the cache rather than by one
    /// builder call per row on the main actor.
    ///
    /// **Pruned at every manifest adoption** (P3 plan 3 Task 6): a key whose
    /// document is neither in the adopted manifest nor open is dropped, so a
    /// deleted piece stops costing every later refresh a builder call. A
    /// dropped key that is asked again is simply asked again.
    @ObservationIgnored fileprivate var asked: Set<Key> = []

    /// docId → the writers this device, as the root, yields to on that piece.
    /// Empty until the off-main `PieceWriters` read lands: until then nobody is
    /// yielded to, because a lock the writer did not earn is the worse error.
    @ObservationIgnored fileprivate var yields: [String: String] = [:]

    /// The registry signature taken just BEFORE the posture store's table was
    /// warmed — nil while no warm table is in hand. A cache miss builds only
    /// while the folder still reads this way; otherwise the builder would
    /// resolve the table on the main actor.
    @ObservationIgnored fileprivate var readySignature: String?

    /// Every scheduled refresh takes a generation; one that finds a newer
    /// generation when it wakes has been superseded and writes nothing.
    @ObservationIgnored fileprivate var generation = 0
    @ObservationIgnored fileprivate var refresh: Task<Void, Never>?

    /// The store the door asks — built through `Document.makeLoadOpStore`, so
    /// it has the loads' identities, device state and registry memory, and
    /// never appends a line.
    @ObservationIgnored fileprivate var opStore: OpLogStore?

    /// Test-observable: how many refreshes have run to the end.
    @ObservationIgnored fileprivate(set) var refreshesLanded = 0

    /// Test-observable: how many times the door has asked the builder.
    @ObservationIgnored fileprivate(set) var builderCalls = 0

    /// Test-observable: how many times a path was resolved from disk.
    @ObservationIgnored fileprivate(set) var unknownPathResolves = 0

    init() {}
}

/// **The Mac's one door onto *what may this window offer*** (P3c Task 2, plan
/// ruling B).
///
/// Every Mac surface asks `posture(forDocId:)` and then `allows(.someVerb)`;
/// nothing else on the Mac builds a `Posture` or asks a permit a question of
/// its own (`TripwireGrepTests.test_postureIsAskedOfThePermitInOnePlace`). The
/// permit underneath is `OpLogStore.localWritePermit`, the one *may this
/// device's actor write here* (tripwire 46): the door wraps it and never
/// computes a second answer beside it.
///
/// **Two accessors, and which one a caller uses is the rule** (controller
/// ruling I). A SURFACE draws from `posture(forDocId:)`; every door that ACTS
/// — Accept/Reject/Stet, ⌘S's op, a round's Run, a ruling, an inbox promote,
/// a translation write — asks `settledPosture(forDocId:as:)`, which never
/// answers provisionally.
///
/// **O(1) in a view body, and never a registry read on the main actor.** The
/// first question per `(docId, actor)` per epoch asks the builder of a store
/// whose table was warmed off the main actor (`OpLogStore.prepareTrust`), so it
/// costs a few stats; every later question is a dictionary hit. `open` awaits
/// the first warm, so a window never draws from a cold door. After a trust
/// change, before the refresh lands, the drawing accessor answers
/// PROVISIONALLY and caches nothing: the last answer it gave for that
/// document and actor, else that document's own stamp (same actor), else —
/// in a book that has a register — `Posture.settling`, which offers the
/// reviewer row alone. **About a document it has never answered, it never
/// fails open.** About one it HAS answered, the last answer is exactly what
/// it draws until the refresh lands — so between a registry change landing
/// and its refresh completing, a surface can still offer a verb the new
/// permit refuses (controller ruling AG's stated limit). The verb's own door
/// asks `settledPosture` and refuses it. A book with no register is always
/// warm and answers `.author` reading nothing.
///
/// **Fresh on every trust change.** `invalidateTrust` and manifest adoption
/// bump the epoch and clear the cache; the refresh that follows warms the new
/// answers into a staging dictionary, then — IN ONE TURN — publishes them to
/// the drawing cache, re-stamps every open `Document`'s `localWritePermit`
/// (the manuscript registry's and every open statement editor's) from the same
/// builder, and bumps the epoch that re-renders the editor. So once the
/// refresh lands a demotion stops the document's own writes, changes what a
/// surface draws and locks its editor together, and a promotion restores all
/// three, with no reopen. Until it lands, all three still answer as before the
/// change.
///
/// **The root's cooperative yield** (spec §2/§8, plan ruling R2). Where this
/// device is the book's root and `PieceWriters` names somebody on a piece — a
/// permit whose scope NAMES pieces; a co-writing whole-book author names none
/// and is never yielded to — the writer's-hand posture on that piece carries
/// `yieldingTo`, until `overrideYield(docId:)` in this window. The piece's
/// statement yields with it (controller ruling H): the yield keys on the piece
/// a document's CLASS is about (`yieldPiece(of:)`). Its translation yields with
/// it by construction rather than by class — every translation surface asks
/// this door by the PIECE's own id (the Translation pane its document's, the
/// desk the piece's as the translator), because no document id resolves to
/// `DocumentClass.translation` (P3c plan 2 Task 8 deleted that arm). Never to this
/// device's own person — the root's own second Mac admitted under the
/// writer's label is the writer.
///
/// **And any book author's yield to a piece's STARTER** (P3c plan 2 fix wave,
/// Ruling U). Where somebody else started a piece and nobody has claimed it,
/// a keystroke of this Mac's would make the text a book author's and set her
/// held words aside on every Mac (§4.5). The permit says so
/// (`LocalWritePermit.unsettledStarter`, decided by the one builder), and
/// `assemble` yields on it with the same *Edit Anyway* — per window, per
/// session — whether or not this Mac holds any of the piece's ops. It is not
/// the root's alone: every book author's typing claims the piece. It lifts
/// when the piece is claimed (*Theirs*, or a book author's text), at the next
/// answer the door rebuilds — a trust change, a manifest adoption, a reopen;
/// Ruling H's re-stamp on an external re-read is the starter's arm only, so
/// another book author's text arriving leaves this yield standing until then
/// (a lock, with Edit Anyway beside it — the safe direction).
extension DocumentStore {

    // MARK: - Asking

    /// The epoch views re-render on. Reading it is observing it.
    var postureEpoch: Int { postureBook.epoch }

    /// **What this window may offer for this document**, for `actor`'s key.
    ///
    /// Only the writer's hand (`.author`) is ever yielded: the root's
    /// cooperative posture is about her own typing, not about what the
    /// assistant or the translator may write.
    func posture(forDocId docId: String, as actor: DeviceActor = .author) -> Posture {
        _ = postureBook.epoch  // observed: a trust change re-renders whoever asked
        guard let permit = postureWritePermit(forDocId: docId, as: actor) else {
            return .settling
        }
        return assemble(permit, forDocId: docId, as: actor)
    }

    /// The permit plus the yield. The yield is decided here (it reads the
    /// window's `PieceWriters` answer and its *Edit Anyway* set); the `Posture`
    /// itself is put together by Core's `PostureDoor.posture(permit:)`, the one
    /// place a permit becomes a posture on either surface (P3c plan 2, Task 1).
    ///
    /// **Two yields, one mechanism** (fix wave, Ruling U). Beside the root's
    /// yield to a piece's OWNER there is any book author's yield to a piece's
    /// STARTER: somebody else started it, nobody has claimed it, and one
    /// keystroke here would set her words aside on every Mac. That fact is the
    /// permit's (`LocalWritePermit.unsettledStarter`, decided once by the one
    /// builder — never restated here); this function only names the starter
    /// and honours *Edit Anyway* for it exactly as for the owner's yield. It
    /// takes precedence, because it is the one whose keystroke costs somebody
    /// else's words. It does not wait for the `PieceWriters` read: the permit
    /// already holds the name.
    private func assemble(
        _ permit: LocalWritePermit, forDocId docId: String, as actor: DeviceActor
    ) -> Posture {
        assemble(permit, yieldPiece: postureYieldPiece(forDocId: docId),
                 overrideKey: docId, as: actor)
    }

    /// `assemble` over a yield piece the caller already knows — the class's
    /// piece, or (a figure not yet in the manifest) the piece it will join.
    /// `overrideKey` is what *Edit Anyway* was recorded under where the class
    /// names no piece.
    private func assemble(
        _ permit: LocalWritePermit, yieldPiece: String?, overrideKey: String,
        as actor: DeviceActor
    ) -> Posture {
        let book = postureBook
        if actor == .author, let starter = permit.unsettledStarter,
           !book.overridden.contains(yieldPiece ?? overrideKey) {
            return PostureDoor.posture(
                permit: permit, yieldingTo: starter.yieldName)
        }
        guard actor == .author, !book.yields.isEmpty,
              let piece = yieldPiece,
              !book.overridden.contains(piece),
              let yielding = book.yields[piece]
        else { return PostureDoor.posture(permit: permit) }
        return PostureDoor.posture(permit: permit, yieldingTo: yielding)
    }

    /// The piece a document is about, by its CLASS — the piece itself, or its
    /// statement — cached per epoch. From the live manifest where the window
    /// holds one (pure), else the file.
    private func postureYieldPiece(forDocId docId: String) -> String? {
        let book = postureBook
        if let known = book.pieceOf[docId] { return known }
        let cls: DocumentClass
        if let manifest = projectStore?.manifest {
            cls = DocumentClass.resolve(docId: docId, manifest: manifest)
        } else {
            cls = Document.documentClass(forDocId: docId, in: projectURL)
        }
        let piece = Self.yieldPiece(of: cls)
        book.pieceOf[docId] = .some(piece)
        return piece
    }

    /// **Which piece a class yields with** — the yield lookup's one switch,
    /// spelled here rather than read off `DocumentClass.piece`, whose
    /// `.translation` arm is the PERMIT's (a translation stream is judged as its
    /// piece's) and was unreachable from this door: `DocumentClass.resolve`,
    /// the only way a document id becomes a class, never answers
    /// `.translation`. That arm is deleted here (P3c plan 2 Task 8) rather than
    /// kept as a promise nothing keeps; a translation yields because its
    /// surfaces ask by the piece's own id, which resolves `.piece`. No
    /// `default:`, so a class a later build adds has to say whether it yields.
    static func yieldPiece(of cls: DocumentClass) -> String? {
        switch cls {
        case .piece(let id): return id
        case .pieceStatement(let piece): return piece
        // A figure yields with the piece it belongs to (report plan 6a,
        // Denver's ruling: a figure is its piece's), exactly as the piece's
        // own statement does, and *Edit Anyway* on the piece covers it. A
        // figure of the whole book belongs to no piece and yields to nobody.
        case .figure(_, let piece): return piece
        // A figure's translation, like a piece's, never reaches this door
        // (`DocumentClass.resolve` answers neither) and yields to nobody.
        case .translation, .figureTranslation, .projectStatement, .projectStream, .inbox,
             .unplaceable, .unregisteredFigure:
            return nil
        }
    }

    /// **What this window may offer for a TRANSLATION filed under `docId`**,
    /// for `actor`'s key (report plan 9e-1 final fix wave, I1) — the class the
    /// translation stream's own readers and write door judge
    /// (`DocumentClass.translationClass(ofDocId:facts:)`), so a surface offers
    /// exactly what the door will write. A piece's id is the piece's
    /// translation; a figure's id is the FIGURE's translation, judged by the
    /// figure's piece — a whole-book table's cells are the book authors' to
    /// remove even in a pieces-author's own chapter. Never
    /// `posture(forDocId: figure.id)`: that is the figure-EDITING question.
    ///
    /// A drawing accessor: answered off the warm table (cached for the epoch),
    /// and `settling` while the table is cold — it never fails open. The
    /// translation yields with its piece (the figure's), as a piece's does.
    func translationPosture(forDocId docId: String, as actor: DeviceActor = .author) -> Posture {
        _ = postureBook.epoch  // observed: a trust change re-renders whoever asked
        let book = postureBook
        let key = PostureBook.Key(docId: docId, actor: actor)
        if let hit = book.translationPermits[key] {
            return assemble(hit.permit, yieldPiece: hit.piece, overrideKey: docId, as: actor)
        }
        guard postureTableIsWarm() else {
            schedulePostureRefresh(force: false)
            return .settling
        }
        let built = translationPermitFromTheBuilder(forDocId: docId, as: actor)
        book.translationPermits[key] = built
        return assemble(built.permit, yieldPiece: built.piece, overrideKey: docId, as: actor)
    }

    /// **The acting answer to the translation question** (report plan 9e-2
    /// final fix wave, I1) — `translationPosture(forDocId:as:)` as a verb
    /// acts on it, the way `settledPosture(forDocId:as:)` is `posture`'s:
    /// never provisional, never `settling`. It waits out a refresh, re-warms
    /// a table the folder has moved under, and otherwise asks the builder
    /// directly — so a translator round on a cold table briefs the cells it
    /// owes rather than reading `settling` as "not offered".
    func settledTranslationPosture(
        forDocId docId: String, as actor: DeviceActor = .author
    ) async -> Posture {
        await warmPostureTableForActing()
        let book = postureBook
        let key = PostureBook.Key(docId: docId, actor: actor)
        let built = book.translationPermits[key] ?? {
            let built = translationPermitFromTheBuilder(forDocId: docId, as: actor)
            if postureTableIsWarm() { book.translationPermits[key] = built }
            return built
        }()
        return assemble(built.permit, yieldPiece: built.piece, overrideKey: docId, as: actor)
    }

    /// The one builder over the translation class (tripwire 46), for both
    /// translation accessors.
    private func translationPermitFromTheBuilder(
        forDocId docId: String, as actor: DeviceActor
    ) -> (permit: LocalWritePermit, piece: String?) {
        let cls = DocumentClass.translationClass(ofDocId: docId) {
            (self.projectStore?.manifest).map(DocumentClass.Facts.init)
                ?? OpLogStore.manifestFacts(in: self.projectURL)
        }
        postureBook.builderCalls += 1
        return (postureOpStore.localWritePermit(as: actor) { cls }, cls.piece)
    }

    /// The same door, for the document the window shows by PATH. Resolves the
    /// id through the open document or the manifest and asks `posture(forDocId:)`
    /// — never a second computation.
    func posture(forPath path: String, as actor: DeviceActor = .author) -> Posture {
        posture(forDocId: postureDocId(forPath: path), as: actor)
    }

    /// **The answer a verb's own door acts on** (controller ruling I) —
    /// never provisional, never `settling`.
    ///
    /// Waits for any refresh in flight; then, if the folder has moved since the
    /// table was warmed (a record that landed before the presenter's debounced
    /// invalidation), warms it again off the main actor, a bounded number of
    /// times. A registry that keeps moving under all of them is answered by the
    /// builder directly — a registry read on this actor, the price of a correct
    /// answer in a state that should not persist.
    func settledPosture(
        forDocId docId: String, as actor: DeviceActor = .author
    ) async -> Posture {
        await warmPostureTableForActing()
        let book = postureBook
        let key = PostureBook.Key(docId: docId, actor: actor)
        book.asked.insert(key)
        let permit = book.permits[key] ?? {
            let built = permitFromTheBuilder(forDocId: docId, as: actor)
            if postureTableIsWarm() { book.permits[key] = built }
            book.lastKnown[key] = built
            return built
        }()
        return assemble(permit, forDocId: docId, as: actor)
    }

    /// The acting answer for the document the window names by PATH — the
    /// same id resolution as `posture(forPath:)`, then `settledPosture(forDocId:)`.
    func settledPosture(
        forPath path: String, as actor: DeviceActor = .author
    ) async -> Posture {
        await settledPosture(forDocId: postureDocId(forPath: path), as: actor)
    }

    /// **The acting answer for a figure that does not exist yet** (report
    /// plan 6a, ruling R-6a-8): `createFigure` asks the class the new figure
    /// WILL have — `.figure(id:, piece:)`, which no manifest names yet, so it
    /// cannot be asked by id — and the piece's yields and *Edit Anyway* apply
    /// exactly as they will once it exists (`yieldPiece(of:)`'s figure arm).
    /// Never provisional, never cached.
    func settledPosture(
        forNewFigure figureId: String, piece: String?, as actor: DeviceActor = .author
    ) async -> Posture {
        await warmPostureTableForActing()
        postureBook.builderCalls += 1
        let permit = postureOpStore.localWritePermit(as: actor) {
            .figure(id: figureId, piece: piece)
        }
        return assemble(permit, yieldPiece: piece, overrideKey: figureId, as: actor)
    }

    /// Wait out any refresh, then make sure the table is warm before an acting
    /// answer is built: if the folder moved since it was warmed, warm it again
    /// off the main actor, a bounded number of times.
    private func warmPostureTableForActing() async {
        await postureSettled()
        let book = postureBook
        for _ in 0..<Self.settleAttempts {
            if postureTableIsWarm() { break }
            let generation = book.generation
            let signature = TrustResolution.signature(of: projectURL)
            await postureOpStore.prepareTrust()
            // A trust change that arrived meanwhile forgot the table this
            // warmed; its own refresh will set the signature.
            if book.generation == generation { book.readySignature = signature }
            await postureSettled()
        }
    }

    private static var settleAttempts: Int { 3 }

    /// Wait until no posture refresh is in flight.
    func postureSettled() async {
        while let task = postureBook.refresh {
            await task.value
            if postureBook.refresh == task { postureBook.refresh = nil }
        }
    }

    // MARK: - The root's override

    /// **Edit Anyway** (plan ruling R2): stop yielding on this piece, in this
    /// window, for the session. Not persisted and not synced — a second window
    /// on the same book still yields.
    func overrideYield(docId: String) {
        postureBook.overridden.insert(postureYieldPiece(forDocId: docId) ?? docId)
    }

    // MARK: - A locked chapter's Edit Anyway (RULING-71)

    /// **Edit Anyway over a locked chapter**: write it in this window, for the
    /// session, before its history arrives. The editor reloads after this; the
    /// load mints the opening under `LocalWritePermit.mintingAnyway()`, which
    /// lifts nothing but a starter that is the one obstacle (R-D).
    func editAnyway(docId: String) {
        postureBook.editedAnyway.insert(docId)
    }

    /// Whether this window chose Edit Anyway over `docId` — the editor's load
    /// passes it to `loadManuscript(editingAnyway:)`.
    func isEditingAnyway(docId: String) -> Bool {
        postureBook.editedAnyway.contains(docId)
    }

    // MARK: - The hooks DocumentStore.swift calls

    /// At open: warm the first table and read who writes what, off the main
    /// actor, and WAIT for it — `open` is async, so the first view never asks
    /// a cold door.
    func postureOpened() async {
        schedulePostureRefresh(force: true)
        await postureSettled()
    }

    /// From `invalidateTrust`: every answer this window holds was taken off the
    /// table being forgotten.
    func postureTrustChanged() {
        postureBook.opStore?.invalidateTrust()
        postureBook.readySignature = nil
        bumpPostureEpoch()
        schedulePostureRefresh(force: true)
    }

    /// From manifest adoption: a piece that moved or a statement that arrived
    /// may be a document whose class changed, and the book's writers may have.
    /// The table is still good; the answers and the stamps are re-asked, and
    /// — like a trust change's — published only in the refresh's one turn, so
    /// a redraw meanwhile draws the last answer rather than a new class's
    /// answer over a Document still stamped with the old one.
    func postureManifestAdopted(_ adopted: ProjectManifest) {
        prunePostureAsked(keepingDocIdsOf: adopted)
        postureBook.readySignature = nil
        bumpPostureEpoch()
        schedulePostureRefresh(force: true)
    }

    /// **Forget every asked key whose document has gone** (P3 plan 3 Task 6):
    /// a key stays while its document is in `adopted` — any item of the
    /// structure, or a statement — or is open in this window, or is the
    /// project's own task stream (`__project__`, which no manifest lists and
    /// every book has). Everything else is a piece deleted or moved out of
    /// this book elsewhere, and warming it on every refresh would be a builder
    /// call per refresh for a document nobody can show.
    private func prunePostureAsked(keepingDocIdsOf adopted: ProjectManifest) {
        var live = Set(TreeWalk.collect(in: adopted.structure) { _ in true }.map(\.id))
        live.formUnion(adopted.statements.map(\.id))
        live.formUnion(allOpenDocuments().map(\.docId))
        live.insert(ProjectStore.projectTasksDocId)
        postureBook.asked = postureBook.asked.filter { live.contains($0.docId) }
    }

    // MARK: - Internals

    private var postureOpStore: OpLogStore {
        if let existing = postureBook.opStore { return existing }
        let store = Document.makeLoadOpStore(projectURL: projectURL, presenter: presenter)
        postureBook.opStore = store
        return store
    }

    /// The ONE builder, asked only where it will not resolve on this actor;
    /// nil where nothing is known and the table is cold (the caller draws
    /// `settling`).
    private func postureWritePermit(
        forDocId docId: String, as actor: DeviceActor
    ) -> LocalWritePermit? {
        let book = postureBook
        let key = PostureBook.Key(docId: docId, actor: actor)
        if let hit = book.permits[key] { return hit }
        book.asked.insert(key)
        if postureTableIsWarm() {
            let permit = permitFromTheBuilder(forDocId: docId, as: actor)
            book.permits[key] = permit
            book.lastKnown[key] = permit
            return permit
        }
        // Provisional, and NOT cached: the refresh's epoch bump re-asks.
        schedulePostureRefresh(force: false)
        if let last = book.lastKnown[key] { return last }
        if let open = document(forDocId: docId), open.localWritePermit.actor == actor {
            // Stamped by the load (or the last refresh) from the same builder.
            return open.localWritePermit
        }
        return nil
    }

    /// Would asking the builder now cost no registry resolution on this actor?
    /// True for a book with no register (the builder asks nothing at all), and
    /// for one whose folder still reads as it did when the table was warmed.
    private func postureTableIsWarm() -> Bool {
        postureTableIsWarm(readyAt: postureBook.readySignature)
    }

    /// The same question about a table warmed at `ready` — what a refresh asks
    /// of the table IT warmed before that table is published to the drawing
    /// accessor (`runPostureRefresh`).
    private func postureTableIsWarm(readyAt ready: String?) -> Bool {
        let cache = Document.loadRegistryCache
        guard TrustResolution.hasAnythingToResolve(in: projectURL, cache: cache) else {
            return true
        }
        guard let ready else { return false }
        return ready == TrustResolution.signature(of: projectURL)
    }

    /// The ONE builder (tripwire 46); only where the document's CLASS comes
    /// from is this door's choice. The window's live manifest where the store
    /// holds one — `DocumentClass.resolve(docId:facts:)`, pure and free,
    /// which is what `OpLogStore.documentClass(forDocId:in:)` asks of the
    /// facts it decodes — else that disk read (a headless store). A
    /// manifest adoption bumps the epoch, so the live manifest is never
    /// older than an answer cached from it (Task 10, ruling AD: the disk read
    /// was 0.47 ms of every 0.84 ms miss).
    private func permitFromTheBuilder(
        forDocId docId: String, as actor: DeviceActor
    ) -> LocalWritePermit {
        postureBook.builderCalls += 1
        return postureOpStore.localWritePermit(
            as: actor, placement: postureManifestPlacement(forDocId: docId))
    }

    /// **The one manifest the builder reads, for BOTH its questions** (P3
    /// plan 3 Task 6): the window's live copy where the store holds one, else
    /// the file, decoded once. Never the class from one and the piece's
    /// starter (Option A) from the other — `ManifestPlacement` answers both
    /// from the single value it was given.
    private func postureManifestPlacement(forDocId docId: String) -> ManifestPlacement {
        if let live = projectStore?.manifest {
            return ManifestPlacement(docId: docId, manifest: live)
        }
        return ManifestPlacement(docId: docId, in: projectURL)
    }

    /// **The drawn posture follows a Document's re-stamp** (P3c plan 2,
    /// controller ruling H; fix round 2). THIS door re-stamps a Document whose
    /// permit carries Option A's arm (`Document
    /// .restampWhereItsStarterArmMayHaveClosed`), after a re-read that APPLIED
    /// another hand's change (`Document.externalChangesApplied` moved), because
    /// a book author's text arriving closes the arm — and does it in the same
    /// turn as the bump below. The door caches per epoch and prefers that
    /// cache, so a changed stamp forgets this document's cached answer (the
    /// next draw rebuilds it off the warm table and the live manifest), leaves
    /// the new stamp as the provisional answer, and bumps the epoch so every
    /// surface that asked redraws. An unchanged stamp — every re-read of every
    /// document outside Option A — touches nothing.
    func withPostureFollowingReStamp(
        of document: Document, _ reRead: () async throws -> Void
    ) async throws {
        let appliedBefore = document.externalChangesApplied
        try await reRead()
        // **One turn, from here to the bump** (fix round 2, N3): no `await`
        // between the re-stamp and `postureFollowsReStamp`, so no turn sees
        // the Document's stamp and the drawn answer disagree (ruling AG). And
        // only after a re-read that applied somebody else's change (N2): an
        // echo of her own burst cannot have claimed her piece, so her typing
        // never pays for the builder.
        guard document.externalChangesApplied != appliedBefore else { return }
        let before = document.localWritePermit
        document.restampWhereItsStarterArmMayHaveClosed()
        postureFollowsReStamp(of: document, from: before)
    }

    private func postureFollowsReStamp(of document: Document, from before: LocalWritePermit) {
        let after = document.localWritePermit
        guard after != before else { return }
        let key = PostureBook.Key(docId: document.docId, actor: after.actor)
        postureBook.permits[key] = nil
        postureBook.lastKnown[key] = after
        // **The piece's figures follow it** (report plan 6b Task 10, ruling
        // R-D4): a figure's permit carries the same starter arms, decided from
        // the same piece's lines, so a claim this re-read brought in closes
        // them too. Forgotten here, a figure's next answer is the builder's.
        let figures = postureBook.permits.keys.filter {
            $0.actor == after.actor && DocumentClass.isFigureDocId($0.docId)
                && postureBook.pieceOf[$0.docId] == .some(document.docId)
        }
        for figure in figures { postureBook.permits[figure] = nil }
        postureBook.epoch += 1
    }

    /// A new epoch: every view that asked re-renders. `clearing` forgets the
    /// cached answers too — a trust change or a manifest adoption, whose
    /// answers were taken off a table or a manifest being replaced. A refresh
    /// that has just WARMED the cache from the table it warmed bumps without
    /// clearing, so the redraw it causes is all hits.
    private func bumpPostureEpoch(clearing: Bool = true) {
        postureBook.epoch += 1
        postureBook.translationPermits.removeAll()
        guard clearing else { return }
        postureBook.permits.removeAll()
        postureBook.pieceOf.removeAll()
        postureBook.docIdOfUnknownPath.removeAll()
    }

    /// How many keys a refresh warms between yields of the main actor. The
    /// builder costs a fraction of a millisecond a key (its own
    /// is-there-a-register question and folder signature), so a chunk holds
    /// the actor for a few milliseconds and a redraw can land between chunks.
    private static var prewarmChunk: Int { 16 }

    /// **Warm every key this window has asked about, off the table just
    /// warmed — into a STAGING dictionary** (Task 10, rulings AD and AG; the
    /// whole-branch fix wave's Minor 1). The same builder over the same inputs
    /// a miss would use, for EVERY key, cached or not. Nothing here is visible
    /// to the drawing accessor: the staged answers are published by
    /// `runPostureRefresh` in the one turn that re-stamps the documents and
    /// bumps the epoch, so no redraw during the warm's yields can draw the new
    /// answer over a Document still stamped with the old one. The folder's
    /// signature is checked once per chunk rather than once per key; a chunk
    /// that finds the folder moved (or a newer refresh) abandons the warm and
    /// answers nil, and the caller falls back to the clearing bump.
    private func stagePostureCache(
        generation: Int, readyAt signature: String
    ) async -> [PostureBook.Key: LocalWritePermit]? {
        let book = postureBook
        let keys = Array(book.asked)
        var staged: [PostureBook.Key: LocalWritePermit] = [:]
        var index = 0
        while index < keys.count {
            guard book.generation == generation,
                  postureTableIsWarm(readyAt: signature) else { return nil }
            // EVERY key, cached or not (controller ruling AG): a refresh that
            // no clearing bump preceded — the one a drawing miss schedules when
            // the folder moved before the debounced invalidation — must not
            // keep an answer taken off the table it is replacing.
            for key in keys[index..<min(index + Self.prewarmChunk, keys.count)] {
                staged[key] = permitFromTheBuilder(forDocId: key.docId, as: key.actor)
            }
            index += Self.prewarmChunk
            if index < keys.count { await Task.yield() }
        }
        return book.generation == generation ? staged : nil
    }

    /// Warm the table, re-stamp the open documents, bump; then read who writes
    /// what and bump again. `force` supersedes a refresh already in flight
    /// (a trust change it did not see); otherwise one in flight is enough.
    private func schedulePostureRefresh(force: Bool) {
        let book = postureBook
        if !force, book.refresh != nil { return }
        book.generation += 1
        let generation = book.generation
        book.refresh = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runPostureRefresh(generation: generation)
            if self.postureBook.generation == generation {
                self.postureBook.refresh = nil
            }
        }
    }

    private func runPostureRefresh(generation: Int) async {
        let book = postureBook
        let projectURL = self.projectURL
        let store = postureOpStore
        // Taken BEFORE the warm, so a registry that changes mid-resolve reads
        // as not-yet-warm rather than as a table it is not.
        let signature = TrustResolution.signature(of: projectURL)
        await store.prepareTrust()
        guard book.generation == generation else { return }

        // The staging pre-warm first: it yields the main actor between chunks,
        // so it must finish before anything this refresh changes becomes
        // visible — and until the one turn below, NOTHING it did is: the
        // table is not yet published (`readySignature` still names the old
        // one, or nil after a trust change), so a drawing miss during a yield
        // answers provisionally from the last answer or the Document's own
        // stamp, never from the new table.
        var staged: [PostureBook.Key: LocalWritePermit]?
        if postureTableIsWarm(readyAt: signature) {
            staged = await stagePostureCache(generation: generation, readyAt: signature)
            guard book.generation == generation else { return }
        }

        // **Publishing the table, the re-stamp and the epoch bump are ONE
        // main-actor turn** — controller ruling AG, and no `await` may come
        // between them. The Document's stamp decides whether its own writes
        // are made; the drawing cache is what a surface draws; the epoch is
        // what re-renders the editor's membrane. Between any two of them a
        // keystroke would reach an editor drawn one way over a Document
        // answering the other, and a burst could be signed in her name only to
        // be set aside. `DocumentStorePostureTests
        // .test_theRestampAndTheBumpAreOneTurn` samples every turn — the stamp
        // AND the drawn answer — to pin it.
        //
        // The re-stamp: every open document — the manuscript registry AND the
        // open statement editors, which are deliberately in no `DocumentStore`
        // registry (whole-branch fix wave, I1) — from the one builder, over the
        // table just warmed, for the SAME actor its stamp was made for (the
        // load stamps the author's, because what it emits on its own account
        // is the author's — tripwire 38 — so a re-stamp that named the loading
        // actor instead would change what the stamp means). Only when that
        // table still describes the folder — otherwise the builder would
        // resolve here, and the next refresh (the presenter's own
        // invalidation) re-stamps anyway.
        book.readySignature = signature
        let stillWarm = postureTableIsWarm()
        if stillWarm {
            if let staged {
                for (key, permit) in staged {
                    book.permits[key] = permit
                    book.lastKnown[key] = permit
                }
            }
            for document in everyOpenDocument() {
                document.stamp(localWritePermit: permitFromTheBuilder(
                    forDocId: document.docId, as: document.localWritePermit.actor))
            }
        }
        // Staged and still warm: the cache holds this table's answers, so the
        // bump re-renders without forgetting them. Otherwise (the folder moved
        // mid-resolve): forget, as before — the presenter's own invalidation
        // refreshes again.
        bumpPostureEpoch(clearing: !(staged != nil && stillWarm))

        let yields = await resolvePostureYields()
        guard book.generation == generation else { return }
        book.yields = yields
        // A permit does not depend on who is yielded to (`assemble` applies
        // the yield at the question), so the second bump keeps the cache.
        bumpPostureEpoch(clearing: false)
        book.refreshesLanded += 1
    }

    /// **Who this device, as the root, yields to on which piece.** One
    /// verified read off the main actor; `PieceWriters.resolve` is the one
    /// decision about who writes which piece, so only a permit whose scope
    /// NAMES pieces yields — a co-writing whole-book author never does.
    ///
    /// Empty unless this device holds its own root record and judges by it: a
    /// whole-book author admitted by somebody else is not the root, and yields
    /// to nobody.
    private func resolvePostureYields() async -> [String: String] {
        let projectURL = self.projectURL
        let cache = Document.loadRegistryCache
        guard TrustResolution.hasAnythingToResolve(in: projectURL, cache: cache) else {
            return [:]
        }
        let identities = Document.loadIdentities
        let structure = projectStore?.manifest.structure
        return await Task.detached(priority: .utility) {
            guard let resolved = try? TrustResolution.resolveVerified(
                projectURL: projectURL, identities: identities, cache: cache),
                  let root = resolved.table.ownRootRecord,
                  resolved.table.myRoot == root
            else { return [:] }
            let items = structure ?? Self.structureOnDisk(in: projectURL)
            let pieces = PermitControl.pieces(in: items)
            let writers = PieceWriters.resolve(
                registry: resolved.registry, table: resolved.table, pieces: pieces)
            // Never to this device's own person: the root's own second Mac,
            // admitted under the writer's own label, is the writer.
            let mine = resolved.registry.person(root)?.label
            var yields: [String: String] = [:]
            for piece in pieces {
                let others = writers.writers(of: piece.id).filter { $0 != mine }
                if let names = PieceWriters.sentence(naming: others) {
                    yields[piece.id] = names
                }
            }
            return yields
        }.value
    }

    /// A headless store holds no manifest of its own; the file is read.
    nonisolated private static func structureOnDisk(in projectURL: URL) -> [StructureItem] {
        let url = projectURL.appendingPathComponent(ProjectManifest.fileName)
        guard let data = try? Data(contentsOf: url),  // adr-0018-ok: project manifest JSON read, not manuscript
              let manifest = try? ProjectManifest.makeDecoder().decode(
                ProjectManifest.self, from: data)
        else { return [] }
        return manifest.structure
    }

    /// The id a path names: the open document's, else the manifest's (a
    /// manuscript item first, then a statement — `resolveDocId`'s own order),
    /// else what `resolveDocId` answers from disk — ONCE per path per epoch
    /// (m4): that answer is cached until the next clearing bump. The open
    /// document and the live manifest are still asked first every time, so a
    /// path that opens or joins the manifest is never answered from the cache.
    private func postureDocId(forPath path: String) -> String {
        if let open = document(for: path) { return open.docId }
        if let manifest = projectStore?.manifest {
            if let item = TreeWalk.first(in: manifest.structure, where: { $0.path == path }) {
                return item.id
            }
            if let statement = manifest.statements.first(where: { $0.path == path }) {
                return statement.id
            }
        }
        let book = postureBook
        let stamp = ManifestFileStamp(of: projectURL)
        if let known = book.docIdOfUnknownPath[path], known.stillAnswers(under: stamp) {
            return known.docId
        }
        book.unknownPathResolves += 1
        guard let fileURL = try? resolvedProjectPath(path),
              let resolved = try? resolveDocIdTellingIfNamed(for: fileURL)
        else {
            // A resolve that threw: answered with the path, and never kept.
            book.docIdOfUnknownPath[path] = nil
            return path
        }
        book.docIdOfUnknownPath[path] = PostureBook.UnknownPathAnswer(
            docId: resolved.docId, named: resolved.named, readFrom: stamp)
        return resolved.docId
    }

    // MARK: - Test seams

    /// How many posture refreshes have landed in full.
    var postureRefreshesLandedForTesting: Int { postureBook.refreshesLanded }

    /// How many times the door has asked the one builder — a cache hit asks it
    /// nothing, so a redraw that moves this is a redraw of misses.
    var postureBuilderCallsForTesting: Int { postureBook.builderCalls }

    /// How many times a path neither open nor in the live manifest was
    /// resolved from disk — a cached miss resolves nothing.
    var postureUnknownPathResolvesForTesting: Int { postureBook.unknownPathResolves }

    /// The id the path door resolves `path` to — the cache's answer.
    func postureDocIdForTesting(forPath path: String) -> String {
        postureDocId(forPath: path)
    }

    /// The docIds of every key a refresh would warm.
    var postureAskedDocIdsForTesting: Set<String> { Set(postureBook.asked.map(\.docId)) }

    /// The placement the builder would read for `docId`.
    func postureManifestPlacementForTesting(forDocId docId: String) -> ManifestPlacement {
        postureManifestPlacement(forDocId: docId)
    }
}

/// **Which manifest file an answer was read from** — its inode, size and
/// modification time, by `stat`, uncached. An atomic write (every manifest
/// save) replaces the inode, and any write moves the time, so two stamps
/// that match are the same bytes for any purpose this cache has. Nil where
/// there is no manifest file.
struct ManifestFileStamp: Equatable {
    let inode: UInt64
    let size: Int64
    let seconds: Int
    let nanoseconds: Int

    init?(of projectURL: URL) {
        var info = stat()
        let path = projectURL.appendingPathComponent(ProjectManifest.fileName).path
        guard stat(path, &info) == 0 else { return nil }
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        seconds = Int(info.st_mtimespec.tv_sec)
        nanoseconds = Int(info.st_mtimespec.tv_nsec)
    }
}
