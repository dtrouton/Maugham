# Plan 2 facts (told-not-silent Parts 1 + 2), verified 2026-12-04 on claude/hardening-2026-11-30c

Read-only. Paths are repo-relative to /Users/denver/src/Maugham. "NOT VERIFIED" marks what I could not confirm.

---------------------------------------------------------------------------
## A. The fold

### Entry points — `Packages/MaughamCore/Sources/MaughamCore/Deriver.swift`
- `:20` `public enum Deriver {`
- `:140` `public static func derive(ops: [Op]) -> DerivedState` → `fold(ops: ops, synthesizeOrder: false)`
- `:160` `public static func deriveWithSequenceFallback(ops: [Op]) -> DerivedState` → `fold(ops: ops, synthesizeOrder: true)`
- `:166` `static func deriveWithSequenceFallbackCounting(ops: [Op]) -> (DerivedState, DeriveCost)` (internal; cost test)
- `:171` `private static func fold(ops: [Op], synthesizeOrder: Bool, cost: DeriveCost? = nil) -> DerivedState` → `prepare` then `ParagraphMembership.derive(...)`
- `:185` `static func absences(ops: [Op]) -> [ParagraphMembership.NonMember]` (internal; `RecoveredHistory`)
- `:194` `private static func prepare(_ ops: [Op]) -> (sorted: [Op], applies: [Bool], reMints: [Bool], step2Log: Bool)` — sorts by `opOrder`, sets `step2Log = true` if ANY op has `orderRule != nil` (`:204`), marks every `.bootstrap` after the first as a re-mint (`:221-229`), classifies `applies[i] = Deriver.appliesToManuscript(kind)` (`:230`).
- `:243` `public static func appliesToManuscript(_ kind: OpKind) -> Bool` — true for `.typingBurst, .bootstrap, .externalEdit, .checkpointRestore, .claudeAccept, .claudeAcceptRevert, .claudeReject`; false for every annotation kind incl. `.annotationStet/.annotationReopen` (`:257-268`), figures, `.unknown`.

### `DerivedState` stored properties (`Deriver.swift:21-42`)
```swift
public struct DerivedState: Equatable, Sendable {
    public let paragraphs: [String: String]
    public let sequence: [String]
    public let latestChange: [String: String]   // member → opId of newest change that altered its VISIBLE text
    public let aliases: [String: String]        // re-mint copy id → root (step-2 log only)
    public init(paragraphs:sequence:latestChange: = [:], aliases: = [:])
}
```

### Order and LWW
- `Deriver.opOrder` (`:104`, `static`, internal): `a.opId < b.opId`, tie → canonical sorted-keys JSON. The fold sorts by it itself; LWW per paragraph is BY opId (ULID = writer's clock).

### Where a change is applied — `Packages/MaughamCore/Sources/MaughamCore/ParagraphMembership.swift`
- `:76` `static func derive(sortedOps: [Op], appliesToManuscript applies: [Bool], isReMint: [Bool], step2Log: Bool, synthesizeOrder: Bool, cost: DeriveCost? = nil) -> Deriver.DerivedState` — builds `ReMintPlan` first iff `step2Log && isReMint.contains(true)` (`:80-81`), then ONE pass in sorted order: `membership.fold(ops[i], appliesToManuscript: applies[i], isReMint: isReMint[i])` (`:84-88`).
- `:209` `private mutating func fold(_ op: Op, appliesToManuscript: Bool, isReMint: Bool)`:
  - not step2Log → `foldOld` (`:210`, body `:259-270`: `for change in op.changes { _ = foldText(change.next, of: change.paragraphId, at: op.opId, visible: nil) }`).
  - step2Log: `position += 1`; re-mint → `foldReMint` (`:325`); `let step2 = op.orderRule != nil` (`:213`); the loop `:215-232`:
    ```swift
    if appliesToManuscript {
        for change in op.changes {
            ...known = knownVisible[visibleCursor] (re-mint pre-pass only)...
            // An alias's slot is its root's: the change lands there.
            let k = foldText(change.next, of: change.paragraphId, at: op.opId, visible: known)
            if step2 { step2TextAt[k] = position } else { oldGaveText[k] = true; ... }
        }
    }
    ```
  - then step-2 marks (`created`, `removed`, `restored`) `:234-240`, then order lines `:242-254`.
- **The apply itself** `:274` `private mutating func foldText(_ next: String, of pid: String, at opId: String, visible: String?) -> Int` (verbatim core):
  ```swift
  guard let k = slot[pid] else {
      if let o = alias[pid] {                         // alias → root's slot
          let k = foldText(next, of: o, at: opId, visible: visible)
          slot[pid] = k
          return k
      }
      let k = ids.count; slot[pid] = k; ids.append(pid); texts.append(next)
      visibles.append(visible ?? Deriver.visibleText(next)); latest.append(opId)
      step2TextAt.append(-1); oldGaveText.append(false); oldTextBeforeAnyOrder.append(false)
      return k
  }
  guard texts[k] != next else { return k }          // raw-identical restatement: nothing
  texts[k] = next
  let v = visible ?? Deriver.visibleText(next)
  if visibles[k] != v { visibles[k] = v; latest[k] = opId }
  return k
  ```
  - `prior` is NEVER read by the fold (doc comment `:33-34`: "`prior` is never read: it is not a reliable mint marker").
  - The slot's state before the assignment is the paragraph's text "at that point": `texts[k]` (raw) and `visibles[k]` (visible). A detector at this spot sees the ROOT slot for an alias id (slot index `k`; `ids[k]` is the root id). NB: `slot[pid]` is lazily filled for an alias on its first change; `ids[k]` stays the root's id.
  - A paragraph's first change (new slot) has no earlier visible text.
  - In an all-old log (`foldOld`), `alias` is empty (no plan is built), so no aliasing at all.
- Re-mint text: `foldReMint` (`:325-354`) applies the copy's bootstrap text via `foldText` only for ids not in `skipText[r]` (aliased copies' text never applied).
- Per-paragraph records a detector could extend (all private, per slot): `texts`, `visibles`, `latest` (opId of the newest visible change; published as `DerivedState.latestChange` for members), `step2TextAt` (fold position of newest step-2 text change). There is NO record of history beyond the latest (no per-paragraph change list, no prior `next`, no who-wrote-it).
- `result(synthesizeOrder:)` `:360-377`: old log returns `paragraphs` for ALL slots and `latestChange` only for ids in the order; step-2 log returns members only, `aliases: alias`.

### Visible text
- `Deriver.swift:48` `public static func visibleText(_ raw: String) -> String` = `plainVisibleText(raw) ?? MarkdownDisplayFilter.stripAnchors(raw)` (anchors stripped, trimmed). Fast path `:59` `static func plainVisibleText(_ raw: String) -> String?`.

### Alias application
- `ReMintPlan` (`ReMintPlan.swift`) decides `alias: [String:String]` once before the fold (`ParagraphMembership.init` `:195-204`: `alias = plan?.alias ?? [:]`). `foldText` resolves any un-slotted id through `alias` to the root slot (above). Removals/restores/order names are read through `original(_:)` (`:305-309`) in `members()`/`resolveOrder`.
- `ParagraphMembership.swift:432` `private static func witnessVisible(_ witness: String, _ pid: String, _ sortedOps: [Op], _ applies: [Bool], _ alias: [String: String]) -> String?` — binary search over sorted ops by opId; an existing "look up a change by opId and read its visible next" helper.

---------------------------------------------------------------------------
## B. `Op` — `Packages/MaughamCore/Sources/MaughamCore/Op.swift`

- `ParagraphChange` `:54-69`: `public let paragraphId: String` (`paragraph_id`), `public let prior: String?`, `public let next: String`; `init(paragraphId:prior:next:)`.
- `:24` `public let orderRule: Int?` (CodingKey `order_rule`, `:270`); `:36` `public static let currentOrderRule = 2`.
- Other step-2 fields: `removed: [Removal]?` (`Removal{paragraphId, witness}`), `created: [String]?`, `restored: [String]?`.
- `:331` `public func markedStepTwo(removed: [Removal] = [], created: [String] = [], restored: [String] = []) -> Op` — the ONE place a Mac writer sets `orderRule` (`.some(Op.currentOrderRule)`, `:341`); returns `self` unchanged for any kind where `Deriver.appliesToManuscript` is false (`:334`) — so stet/reopen/archive lines never carry `order_rule`.
- `:302` `withReplacedOpId`, `:347` `withSequence`, private `copy(...)` `:308`.

### Every read of `orderRule` / `currentOrderRule` (production)
All reads are `!= nil`; **no production code compares the value**. Only the writer (`markedStepTwo`) uses `currentOrderRule`.
| Site | What |
|---|---|
| `Deriver.swift:204` | `if ops[i].orderRule != nil { step2Log = true }` |
| `ParagraphMembership.swift:213` | `let step2 = op.orderRule != nil` (fold) |
| `ParagraphMembership.swift:327` | `let step2 = op.orderRule != nil` (foldReMint) |
| `ReMintPlan.swift:94`, `:112` | `if op.orderRule != nil {` (step-2 re-mint `created` vs old) |
| `RecoveredHistory.swift:80-81` | `currentOps/returnedOps.contains { $0.orderRule != nil }` |
| `Maugham/OpLog/Document.swift:464` | `noteWritten`: `guard op.orderRule != nil else { return }` |
| `Maugham/OpLog/Document.swift:582` | `adoptTheLogIfSettled`: `_opLogMirror.contains { $0.orderRule != nil }` |
| `Maugham/OpLog/Document+Load.swift:105` | `derivedOrder`: `ops.contains { $0.orderRule != nil }` |
| `Maugham/OpLog/Document+ExternalChange.swift:228`, `:256` | merge: step-2 log or not |
| `Op.swift:341` | writer: `orderRule: .some(Op.currentOrderRule)` |
No read in `MaughamPhone/` or `Maugham/MCP/`.
- **Unknown higher value**: decodes fine (`Int?`), and every reader treats ANY non-nil as a step-2 line. So an older step-2 build reading `order_rule: 3` folds it exactly as a 2 (step-2 rules, no detection). There is no "unknown rule" branch.
- Tests that pin the value: `Packages/MaughamCore/Tests/MaughamCoreTests/OpOrderFieldsTests.swift:34` `XCTAssertEqual(Op.currentOrderRule, 2)`, `:37` `line.contains(#""order_rule":2"#)`, `:68` `orderRule: 2`. Other test files use `Op.currentOrderRule` symbolically (ReMintAliasTests, ReMintFuzzTests, RecoveredHistoryTests, ParagraphMembershipTests, ParagraphOrderTests, ExternalMergePendingTests, MaughamPhoneTests/AnnotationWriterTests).
- `markedStepTwo` callers (Mac writers that would carry a new value automatically): `Document+Annotations.swift:628` (accept), `:888` (revert), `:967` (revertStatusOnly — returns self, not manuscript? NB kind `.claudeAcceptRevert` IS manuscript-applying so it IS marked), `:1790` (appendLifecycleOp — marks only if kind applies, e.g. a ⌘Z put-back `claudeAccept`), `Document+RewindUndo.swift:319`, `Restore.swift:68`, `:99`, `Document+Rewind.swift:136,222,263,519`, `Document.swift:1944` (burst), `Document+Load.swift:643,654` (recovery), `Bootstrap.swift:136` (Core bootstrap).
- **The phone never marks a line**: `MaughamPhone/Annotations/AnnotationWriter.swift` `makeLifecycleOp` (`:297-326`) builds `Op(...)` with no `orderRule`; its accept/revert carry text changes with `order_rule` absent (old lines in the fold).

### `OpKind` annotation cases (`OpKind.swift`)
`claudeComment, claudeSuggestion, claudeQuery, claudeCraftNote` (creations), `claudeAccept, claudeReject, claudeArchive, claudeAcceptRevert` (lifecycle), `annotationEdit, annotationWithdraw, annotationReopen, annotationStet` (`:55` `case annotationStet = "annotation_stet"`), `annotationTriage`. SCHEMA CONTRACT `OpKind.swift:101-108`: adding a CASE ⇒ bump `currentSchemaVersion`.

### Annotation payload on `Op.Provenance` (`Op.swift:71-264`)
- `sourceAnnotationId: String?` (`source_annotation_id`) — the field a lifecycle/amendment op uses to NAME the annotation (= creation opId).
- `userResponse: String?` (`user_response`), `annotationBody` (`annotation_body`), `sessionId`, `synthesisSource: SynthesisSource?`, `authorSourceKind/authorDisplayName/authorCollaboratorId`, span fields, `triageMark`, `reviewPassId`, compiler fields, figure fields. All optional; additive (no bump).

---------------------------------------------------------------------------
## C. `AnnotationDeriver` — `Packages/MaughamCore/Sources/MaughamCore/AnnotationDeriver.swift`

### Entry points
- `:22` `public static func derive(ops: [Op], paragraphs: [String: String], amendments: AnnotationAmendments = .honourEverything, figureTable: FigureTable? = nil) -> [Annotation]`
  - **It does NOT run the paragraph fold.** Inputs are the raw op list and a caller-supplied paragraph map. Output sorted newest-first by `createdAt`, tie `id` desc (`:242-245`).
- `:273` `public static func deriveWithdrawn(ops: [Op], amendments: AnnotationAmendments = .honourEverything) -> [WithdrawnAnnotation]`
- `:306` `public static func isWithdrawn(annotationId: String, in ops: [Op], amendments: AnnotationAmendments = .honourEverything) -> Bool`
- `:325` `public static func isHonouredLifecycleOp(_ op: Op, amendments: AnnotationAmendments = .honourEverything) -> Bool`
- `:428` `static func isLifecycleKind(_ kind: OpKind) -> Bool` — `.claudeAccept, .claudeReject, .claudeArchive, .claudeAcceptRevert, .annotationReopen, .annotationStet`.
- `:437` `private static func resolution(creation: Op, lifecycle: Op?) -> (AnnotationStatus, String?, Date?)` — latest lifecycle: `.claudeAcceptRevert`/`.annotationReopen` → `.open` (with the CREATION's userResponse); `.claudeAccept→.accepted`, `.claudeReject→.rejected`, `.claudeArchive→.archived`, `.annotationStet→.stetted`, with the lifecycle op's `userResponse` and `at`.

### How a stet / reopen change state
- `:37-45`: every op where `isHonouredLifecycleOp` is indexed into `latestLifecycle[src]` by `provenance.sourceAnnotationId`, latest opId wins — **for any `src`, whether or not a creation exists**.
- A reopen is honoured in that fold only if `amendments.honoursAsDisposition(op)` (`:329`).
- Withdraw/reopen pairs: `withdrawalStates` `:345-373`.

### Where an op naming an id with no creation op is "dropped"
- Not dropped explicitly: it sits in `latestLifecycle`/`latestEdit`/`latestTriage`, and is never read, because annotations are built only by walking creation ops: `:103-106` `for op in ops { guard let kind = AnnotationKind.fromOpKind(op.kind) else { continue } ...` and looked up with `latestLifecycle[op.opId]` (`:128`).
- `honours` `:404-410`: "An amendment naming a creation op this stream does not hold is left alone" → returns `true`.

### Model — `Packages/MaughamCore/Sources/MaughamCore/Annotation.swift`
- `:3` `public enum AnnotationKind: String, Codable, Equatable, Sendable, CaseIterable { case comment; case suggestedChange = "suggested_change"; case query; case craftNote = "craft_note" }`
- `:10` `public enum AnnotationStatus: String, Codable, Equatable, Sendable, CaseIterable { open, accepted, rejected, archived, stetted }`
- `:36` `public struct Annotation: Equatable, Sendable, Identifiable` — fields: `id` (= creation opId), `kind`, `paragraphId: String?` (nil only for craftNote), `body`, `suggestedText?`, `priorText?`, `createdAt: Date`, `createdBySession?`, `status`, `userResponse?`, `resolvedAt?`, `isStale: Bool`, `author: AnnotationAuthor?`, `span: SpanAnchor?`, `resolvedSpanRange: Range<Int>?`, `language?`, `previousRejectionReason?`, `triage: TriageMark?`, `reviewPassId?`, `compilerRunId?`, `compilerRound?`, `compilerFingerprint?`, `lessonHeading?`, `figureAnchor?`, `suggestedCell?`, `figureAddress?`, `figureOrphaned: Bool`; computed `isCompilerAuthored`.
- `:187` `AnnotationKind.fromOpKind(_ kind: OpKind) -> AnnotationKind?` (the four creation kinds).
- `:153` `public struct AnnotationFilter { kinds: Set<AnnotationKind>?, statuses: Set<AnnotationStatus>?, paragraphId: String? }` (`matches`).
- **Author kinds**: `SpanAnchor.swift:22` `public struct AnnotationAuthor` with `public enum SourceKind: String, Codable { case claude; case human }` (`:23-26`). **There is no app/`maugham` author kind.** (The `maugham` ACTOR exists only in `DeviceActor` for signing: `Permit.allows` `.maugham` → only `.op(.taskPriorityChange)`.)
  - Switches over `SourceKind` (all touched if a case is added): `Maugham/Views/AnnotationAuthorPresentation.swift:13`, `Packages/MaughamCore/Sources/MaughamCore/OpLogPermitContext.swift:230-233`, `Maugham/Canvas/CanvasSceneCodec.swift:122-124` (decodes unknown raw as `.claude`); also `CanvasRegion/CanvasLine/CanvasNode` store it on disk (canvas sidecar) — widening touches a persisted Codable.

### Trust / partition for assistant-signed dispositions
- `Permit.swift:584` `case .claudeArchive, .annotationStet, .annotationTriage: return .disposition`; `:574` `case .annotationEdit, .annotationWithdraw, .annotationReopen: return .ownAnnotation` (reviewer row).
- `Permit.swift:630` `public func allows(_ what: Written, in documentClass: DocumentClass, actor: DeviceActor?) -> Allowed`; `:646` `case .assistant: person = .reviewer` ("the reviewer row, always, under every person — the root's key included").
- `Permit.swift:670` `row(...)`: `.disposition` → `authors(documentClass) ? .yes : .no(...)` (`:681`); reviewer never authors ⇒ an assistant-signed `annotationStet` is `.no` and is set aside by `PermitPartition.partition` (`PermitPartition.swift:141`/`:351`).
- An assistant-signed `annotationReopen` passes the partition (reviewer row) and is then judged in the deriver: `AnnotationOwnership.swift:286` `honoursAsDisposition` → `judged(...)` `:320` → `mayDispose` `:144` → `hasAuthorRights` = `permit.allows(.op(.claudeArchive), …, actor:) == .yes` → false for `.assistant`. Default `.honourEverything` (`:269`) honours everything (phone, rewind, tests).

---------------------------------------------------------------------------
## D. Writers of stet and reopen

### Mac — `Maugham/OpLog/Document+Annotations.swift`
- `:1057` `public func stetAnnotation(id: String, userResponse: String? = nil, undoManager: UndoManager? = nil) async throws` — captures `prior` from the unfiltered projection (`:1063-1064`), `appendLifecycleOp(kind: .annotationStet, sourceAnnotationId: id, userResponse: userResponse)`, then `registerResolutionUndo(undoManager, actionName: "Stet Note", id:, settled: .stetted, drifted: .stet, prior:, redo:)`. **Does not check the id exists in the projection.**
- `:1738` `internal func appendLifecycleOp(kind: OpKind, sourceAnnotationId: String, userResponse: String?, synthesisSource: SynthesisSource? = nil, automation: Bool = false, announcing: Bool = true) async throws` — refuses read-only recovery; signs `device` (or `Document.authorEmissionDevice(loadedAs: device)` when `automation`); permit check `localWritePermit.allows(.op(Self.dispositionProbe(kind))) != .yes` → `PostureRefusal` / `AutomationNotPermitted`; builds `Op(... changes: [], sequence: nil, provenance: Op.Provenance(sessionId:, synthesisSource:, sourceAnnotationId:, userResponse:)).markedStepTwo()`; `opStore.append`, `appendToMirror`, invalidates caches, announces.
  - Who signs: `Document.device` = the actor the Document was loaded as (the author key's device id in the editor). `Document+Load.swift:248` `authorEmissionDevice(loadedAs:)` maps a non-author actor's device to the author's.
- `:1115` `private func registerResolutionUndo(_ undoManager: UndoManager?, actionName: String, id: String, settled: AnnotationStatus, drifted: UndoDecline, prior: Annotation?, redo: @escaping @MainActor (Document, UndoManager?) async throws -> Void)` — ADR 0023 compensating undo: at fire time `undoTargetStillShows(settled, id:)` (`:1447`, reads UNFILTERED projection), then `reopenAnnotation(id:)`, then re-append prior resolution via `appendLifecycleOp` (`.accepted→claudeAccept`, etc.).
- `:1268` `public func reopenAnnotation(id: String) async throws` — reads `current` from the projection: `.rejected/.archived/.stetted` → `AnnotationInverse.reopenOp(undoing:annotationId:currentStatus:docId:device:session:)`; `nil` → withdrawn-or-ignore; `requireDispositionPermitted(.annotationReopen)` (probe = `.annotationStet`, `:1591`). **Works only for an id the projection holds with a resolved status.**
- `:1402` `public func reopenAnnotation(id: String, undoManager: UndoManager?) async throws` — pane Reopen with ⌘Z re-apply.
- `:1576` `internal func requireDispositionPermitted(_ kind: OpKind) throws`.
- `Packages/MaughamCore/Sources/MaughamCore/AnnotationInverse.swift` — `reopenOp` factory (`:43` maps `.annotationStet` → expected `.stetted`).
- Figure stream: `Maugham/OpLog/FigureDocument+Annotations.swift:300` `stetAnnotation(id:undoManager:)` via `FigureAnnotationOps.stet(annotationId:stamp:)` (`FigureAnnotationOps.swift:131`).

### Phone — `MaughamPhone/Annotations/AnnotationWriter.swift`
- Writers: `:180 makeAccept(for:currentParagraph:verifyingAgainst:) throws -> Op`, `:266 makeReject`, `:275 makeArchive`, `:339 makeReopen(for:) throws -> Op` (handles `.stetted` → `undone = .annotationStet`, `:353`), `:383 makeAcceptRevert`, async `accept/reject/archive/reopen/revert`.
- **The phone has NO stet writer** (no `annotationStet` write anywhere in `MaughamPhone/`); `PhonePosture.Verb` (`MaughamPhone/Annotations/PhonePosture.swift:214-222`) = `accept, reject, archive, reopen, reopenAndRevert`; `postureVerb` `:226` exhaustive. Keep This on the phone needs a new writer + verb.
- Phone lines carry no `orderRule` (see B).

---------------------------------------------------------------------------
## E. `Maugham/OpLog/PendingBuffer.swift`

- `:55` `private var buffer: [String: Op.ParagraphChange] = [:]`
- `:94` (verbatim):
  ```swift
  public func recordChange(paragraphId: String, prior: String?, next: String) {
      let priorToKeep = buffer[paragraphId]?.prior ?? prior
      buffer[paragraphId] = .init(paragraphId: paragraphId, prior: priorToKeep, next: next)
  }
  ```
  `prior` is captured at the FIRST record for a paragraph since the last burst; later records keep it. NB a nil first `prior` falls through to the next record's `prior` (`??`) — called out in `Document+Load.swift:124-127`.
- `:107-115` (verbatim; design cites 107-113):
  ```swift
  /// The text underneath moved (a merge): each entry's `prior` becomes what
  /// the merged log says, and an entry it already says is forgotten.
  public func rebase(onto merged: [String: String]) {
      for (id, change) in buffer {
          let prior = merged[id]
          buffer[id] = prior == change.next
              ? nil : .init(paragraphId: id, prior: prior, next: change.next)
      }
  }
  ```
- Only caller: `Maugham/OpLog/Document+ExternalChange.swift:290` `pending.rebase(onto: underneath)` inside `handleExternalLogChange`. `underneath` is:
  - normal branch `:282` `underneath = state.paragraphs` where `state = Document.reconcile(derived: derived)` and `derived` is `Document.deriveForMerge(ops:departedOps:)` over the merged log — the merged derive's RAW paragraph texts (anchors included), members only in a step-2 log;
  - re-mint-went-quiet branch (old log only, `:228-246`): `underneath = derived.paragraphs.filter { mine.contains($0.key) }`.
  - Before rebase (`:286-289`) the typed `next`s are laid over `paragraphs` for ids in the rebased order. `typed = pending.snapshot()` (`:221`).
  - So `prior` becomes nil only where the merged derive lacks the paragraph (RULING-68's peer-removed case, noted at `Document+Load.swift:143-146`).
- `:284` `public func forgetEmitted(_ emitted: [Op.ParagraphChange], orderingSettled: Bool) -> Bool` — after a burst append, an entry typed on meanwhile becomes `prior: change.next` (the emitted text), keeping its newer `next`.
- `:103` `public func forget(paragraphId:)` — accept/revert (`Document+Annotations.swift:661`, `:907`).
- `recordChange` callers (how `prior` is first captured): `Document.swift:1588` (setFullText: `prior = priorById[id]` = `paragraphs` raw, anchor-restored `next`), `:1717` (`setParagraph`: `paragraphs[id]`), `:1752` (`insertParagraph`: nil), `:1776` (`deleteParagraph`: `priorText`, next ""), `Document+Tasks.swift:220`.

---------------------------------------------------------------------------
## F. "Use The Other" equivalents

- Accept path: `Document+Annotations.swift:515` `public func acceptAnnotation(id: String, userResponse: String? = nil, undoManager: UndoManager? = nil, mayWrite: (@MainActor () -> Bool)? = nil) async throws` — guards: `rejectMutationIfNotWritable("acceptAnnotation")`, `requireDispositionPermitted(.claudeAccept)`, **`guard let creation = _opLogMirror.first(where: { $0.opId == id }), let kind = AnnotationKind.fromOpKind(creation.kind) else { return }` (`:528-531`) — a worked-out id silently no-ops**; withdrawn guard; for a suggestion `SuggestionSplice.acceptTarget(paragraphId:sequence:paragraphs:aliases:)` + `planAccept`, `requireYieldAwareWrite(mayWrite, kind:)`; writes `Op(kind: .claudeAccept, changes: [.init(paragraphId: pid, prior: current, next: next)], provenance: sourceAnnotationId…).markedStepTwo(created: mints(in: changes))` (`:614-631`), `opStore.append`, `appendToMirror`, then `paragraphs[...] = next`, `pending.forget(paragraphId:)` (`:661`), undo choreography (`removeAllActions`, revert registration).
- Simpler text mutator: `Document.swift:1712` `public func setParagraph(id: String, text: String)` — `rejectMutationIfNotWritable("setParagraph")`, `rejectTextWriteIfNotPermitted("setParagraph")`, `pending.recordChange(paragraphId: id, prior: paragraphs[id], next: text)`, sets `paragraphs[id]`, schedules burst/autosave, `recomputeDisplayText()`. It goes out as an ordinary `typingBurst` (step-2 marked) at the next burst. Production callers today: `OpUndoRegistrar.swift:131`, `:151` (checkbox flip and its ⌘Z), `Document+Tasks.swift` (1). Also `Restore.swift:22` `buildRestoreOp(...)` + `Document+Rewind.swift:459 applyRestore(` (a `.checkpointRestore` line with `prior: curr`).
- **Tripwire 52 census** — `MaughamTests/TripwireGrepTests.swift`:
  - `:12894` `static let manuscriptWriterPatterns` (spellings: `setFullText(`, `setParagraph(`, `insertParagraph(`, `deleteParagraph(`, `reorder(sequence:`, `applyRestore(`, `restoreToOp(`, `restoreToOpUndoable(`, `buildRestoreOp(`, `replaceAll(`, `replaceMatch(`, `replaceInManuscript(`, figure spellings, `acceptSuggestion(`, `travelStatusLines(`, `figureOpMintSpelling`).
  - `:13355` `static let manuscriptWriterCallSites: [String: [String: Int]]` — per FILE (or `type:<Name>`), per SPELLING, a count (e.g. `"OpUndoRegistrar.swift": ["setParagraph(": 2]`, `"Document+Tasks.swift": ["applyRestore(": 1, "deleteParagraph(": 1, "setParagraph(": 1]`). A new production call of a spelling outside the editor = add/raise its entry with the reason, same commit.
  - `:13560` `static let guardedDocumentMutators: [String: String]` — every `rejectMutationIfNotWritable("…")`/`requireWritable("…")` site name in `Maugham/` classified `"text"` or with its door reason (e.g. `"acceptAnnotation": "a disposition — requireDispositionPermitted, …"`, `"stetAnnotation": …`, `"reopenAnnotation": …`). A NEW guarded mutator name must be added here; `test_everyGuardedDocumentMutatorIsClassified` (`:13676`) fails otherwise. Tests: `test_everyManuscriptWriterOutsideTheEditorIsANamedSite`, `test_theManuscriptWriterCensusFiresOnPlantedOffenders`, `ManuscriptWriterPostureTests`.
  - `acceptAnnotation` is NOT a `manuscriptWriterPatterns` spelling; it is classified as a disposition in `guardedDocumentMutators`.

---------------------------------------------------------------------------
## G. Surfaces

### Mac To resolve
- Model: `Maugham/Stores/ProjectStore+Annotations.swift:57` `public struct ProjectAnnotationsSnapshot { annotations: [ProjectAnnotation], unreadableDocIds, sequences: [String:[String]], figureCells }`; built by `listAnnotationsAcrossProject()` (`:~98`) → `rebuildAnnotationsCache(key:)` (`:~236-345`): an OPEN doc contributes `doc.annotations(filter: allStatuses)`; a CLOSED one `readClosedDocument` (`:~376-396`: `Deriver.deriveWithSequenceFallback(ops:)` then `AnnotationAggregation.allAnnotations(ops:paragraphs: derived.paragraphs, amendments:…)`).
- Live overlay: `Maugham/Views/Resolve/ResolveReader.swift:~205` `static func overlaying(_ walk: ProjectAnnotationsSnapshot, live: [String: ResolveLivePiece])`.
- Items: `Maugham/Views/Resolve/ResolveItem.swift:30` `enum ResolveItem { case note(ProjectAnnotation); finding; todo; translationChange; glossaryProposal; designProposal; compileProblem; figureSourceChanged }`; id `"note:\(docId)/\(annotation.id)"`.
- Grouping: `Maugham/Views/Resolve/ResolveGrouping.swift:5` `struct ResolveGroup { key: Key, title, items }`, `Key` cases `bookLevel, wholePiece, paragraph(docId:paragraphId:), scene, beforeFirstScene, unplaced, removed, piece, figure` (`:6-28`); `enum ResolveGrouping` `:59`, `static func groups(_ snapshot: ResolveSnapshot, scope: ResolveScope, structure: [StructureItem], sceneIndex: [String: Int]?, sceneTitles: [String], figureNames: [String: String], book: PieceNoun.Book) -> [ResolveGroup]` (`:72`). Groups are by LOCATION (paragraph/scene/piece); there is no grouping by source today.
- Source chips: `Maugham/Views/Resolve/ResolveFilter.swift:10` `enum ResolveSource { pass(String), mine, checks, questions, others, changes, design, compile }`; `:46` `static func source(of item: ResolveItem, localName: String) -> ResolveSource` — a note is `.questions` (language), `.checks` (compiler, no round), `.mine` (`AnnotationOwnership.isOwn`), `.pass(id)`, else `.others`.
- Row verbs: `Maugham/Views/AnnotationRow.swift:527` `private func dispositions(useIcons:)` — exhaustive `switch annotation.kind` (`.comment`: Got it/Stet/Archive; `.suggestedChange`: Accept/Reject…/Stet/Archive or Revert when accepted; `.query`: Reply…/ruling/choice/Stet/Archive; `.craftNote`: Accept/ruling/lesson/Reject…/Stet/Archive), gated by `offered` (posture). Verbs wired through `Maugham/Views/Resolve/ResolveNoteVerbs.swift` (`:246 func stet(_ document: Document, _ ann: Annotation)`) and `AnnotationRowWiring.swift`. `AnnotationRow.showsReopen` is an exhaustive switch over status (Views/AREA.md:400).
- Editor inline cards: `Maugham/Editor/ReviewCardActions.swift:93` `static func actions(for kind: AnnotationKind, isOwn: Bool, posture: Posture?) -> [ReviewCardAction]` (exhaustive switch `:96`). The editor renders `Document.annotations` too (`EditorCoordinator+ReviewRender.swift`).
- Bulk: `Maugham/Views/AnnotationBulkActions.swift` (`.stet` gated on `status == .open`).

### Phone
- `MaughamPhone/Annotations/AnnotationsStore.swift:124` `AnnotationLoading.allAnnotations(judged)` → `AnnotationAggregation.allAnnotations(ops:amendments:)` (`AnnotationAggregation.swift:25`, which itself runs `Deriver.derive(ops:).paragraphs`).
- `ChapterAnnotationsView.swift:35-50`: two sections only, "Open" and "Resolved" (mode `.all`).
- `AnnotationDetailView.swift:317` `actionButtons` → `PhonePosture.openNoteVerbs(for:docId:under:)`; `:332` `verbButton(_ verb: PhonePosture.Verb)` exhaustive switch; labels keyed on `current.kind == .query` (`:364-365`); `:665` rederive via `AnnotationLoading.allAnnotations(judged, paragraphs:)`.
- Phone has no `switch` over `AnnotationKind`; it uses `AnnotationKind.systemImageName`/`displayName` (Core) and `== .suggestedChange/.query` comparisons (`AnnotationDetailView.swift:215, 364, 365, 449, 455, 460, 467, 668`; `AnnotationWriter.swift:195`).

### MCP
- `Maugham/MCP/Tools/AnnotationReadTools.swift`: `list_annotations` handler `:~113-160` — kinds filter `Set(raws.compactMap(AnnotationKind.init(rawValue:)))` (`:117-118`), default statuses `[.open]`, reads `doc.annotations(filter:)` of a live Document via `withAnnotationDocument`; `Item` built at `:~339-352` `ListAnnotationsTool.Item.init(_ ann: Annotation, figure:)` (`kind: ann.kind.rawValue`, no author field). `get_annotation` `:~268-296` finds `ann` in `doc.annotations(filter: .init(statuses: nil))`; its `history(of:in:)` (`:298-310`) lists ops with `opId == id || sourceAnnotationId == id`; `Result.init` `:~320-336`.

### Exhaustive `switch` over `AnnotationKind` (production; each must take a new case)
| File:line | What |
|---|---|
| `Packages/MaughamCore/Sources/MaughamCore/Annotation.swift:201` | `systemImageName` |
| `Packages/MaughamCore/Sources/MaughamCore/Annotation.swift:211` | `displayName` |
| `Packages/MaughamCore/Sources/MaughamCore/Table/FigureAnnotationOps.swift:57` | figure note creation op kind |
| `Maugham/OpLog/Document+Annotations.swift:136` | `addAnnotation` op kind |
| `Maugham/OpLog/Document+Annotations.swift:176` | `addAnnotation` changes |
| `Maugham/OpLog/Document+Annotations.swift:561` | `acceptAnnotation` changes |
| `Maugham/Views/FirstReaderRuling.swift:115` | |
| `Maugham/Views/QueryRuling.swift:52` | `language(of:)` |
| `Maugham/Views/AnnotationRow.swift:527` | `dispositions` |
| `Maugham/Views/AnnotationRow.swift:741` | `kindColor` |
| `Maugham/Views/FigureInspector.swift:744` | `kindTitle` |
| `Maugham/Editor/ReviewCardActions.swift:96` | card actions |
| `Maugham/Editor/ReviewRenderViews.swift:136` | `draw(mark:)` (`ResolvedReviewMark.kind: AnnotationKind`) |
| `Maugham/Editor/EditorCoordinator+ReviewRender.swift:400` | composer placeholder — HAS `default:` (`:405`), not forced |
Not AnnotationKind (look-alikes): `Maugham/Editor/AnnotationOffer.swift:44` and `EditorCoordinator+ReviewRender.swift:375` switch over `SelectionToolbarView.Kind`. MCP has no switch over it. Also `AnnotationKind.fromOpKind` (`Annotation.swift:187`) maps op kinds. Phone: none.

### Other readers that would see a worked-out note in `Document.annotations()`
- **Orphan sweep** `Document+Annotations.swift:1827` `internal func sweepOrphanedAnnotations(reason: SweepReason) async` — archives (`claudeArchive`, `automation: true`, author-signed) every OPEN non-craft-note in `_annotationsCache` whose `paragraphId` is in `reason.removed`. Reached after a merge too: `Document+ExternalChange.swift:~297` `flagSweep(SweepReason.externalLog(removed:))`.
- Accept/Revert no-op on an id with no creation op (`:528-531`; revert similar `NOT VERIFIED` line).
- `HistoryRow.swift:395` `case .annotationStet: return "Note stetted"`; `RewindWindow.swift:474`; `RewindImpact.swift:69` derives annotations.

---------------------------------------------------------------------------
## H. Schema gate

- `Packages/MaughamCore/Sources/MaughamCore/ProjectManifest.swift:203` `public static let currentSchemaVersion = 10`. Floor mechanism: `contentSchemaFloor` raised through `encodeForDisk` (`:209-228`); `narrowingSchemaVersion` = 9.
- Rule text: `OpKind.swift:101-108` — bump only for a new op-kind CASE. `Op.swift:137-142` (compiler fields note): additive all-optional fields take no bump because ops are append-only and never re-saved.
- **order_rule 2 precedent**: `docs/superpowers/specs/2026-12-03-paragraph-order-step2-design.md:116` Constraints: "No schema bump that refuses old readers." `:76-81` "Old lines": every manuscript-applying line a step-2 build writes carries the marker; a log with no step-2 line derives byte-identically; mixed logs fold in opId order; old builds' lines accepted. `:97-100` The phone: no phone change, "the Mac release is not paired by force." So `order_rule` 2 shipped as an additive field with NO schema bump. `docs/adr/0016-op-log-growth-without-compaction.md:152` records the field.
- Derived output (a new annotation kind or worked-out note never written to disk) is not covered by any schema rule I found; the bump rule is about written op kinds and manifest content. The design's own decision 1 raises the schema to 11 as an UPDATE GATE (not because of notes). Note older step-2 builds already read `order_rule: 3` as step-2 (B), so the gate is the only thing that changes what they do.

---------------------------------------------------------------------------
## I. Test hooks — `MaughamTests/OpLog/ToldNotSilentPropertyTests.swift`

- `notedTexts` `:157-163` (verbatim):
  ```swift
  /// The texts the notes on `mac` show (the oracle's `shownByNote`): Part
  /// 2's "a later edit replaced this version" note and Part 4's "may appear
  /// twice" note. No such note exists yet, so none: when each lands, read
  /// it here, and its pins start passing (Part 2: the two-edits pins, in
  /// `sameParagraph`, `typingUnderASync`, the swap with B flushed first and
  /// the lookalike paste; Part 4: the stands-twice pins).
  nonisolated static func notedTexts(_ mac: SyncMac) -> [String] { [] }
  ```
  Used at `:175`, `:197`, `:303`, `:351`, `:434`, `:578` (`History.oracle`), `:637` (`unnotedStale`).
- `MaughamTests/OpLog/Support/PageOracle.swift:65` `private let shownByNote: (SyncMac) -> [String]`; `:76` `init(shownByNote: @escaping (SyncMac) -> [String] = { _ in [] })`; used `:233` `for mac in rig.macs { byNote.formUnion(shownByNote(mac)) }` and the leftThePage check `:234-236` compares typed `t.text` against it.

### Every `XCTExpectFailure` (all `strict: true`)
| Line | Test | Reason string (start) | Part |
|---|---|---|---|
| `:150` | `test_editAnywayAhead_nothingLeavesThePage` | "RULING-69 (design Parts 1 and 4): an ahead paragraph whose place changed unflushed before the copy (moved, seed 8002; a paragraph added after it, seed 8010) stands twice after the merge, its copied version beside A's successor, with no note (8002 reduced in test_editAnywayAhead_aMovedAheadParagraphStandsTwice)." | 4 |
| `:198` | `test_editAnywayAhead_aMovedAheadParagraphStandsTwice` | "RULING-69 (design Parts 1 and 4): the older copy \"Three. [a1]\" stands beside the newer \"Three. [a1] [a2]\" with no note." | 4 |
| `:215` | `test_editAnywayAhead_anAdjacentSwapOfTwoAheadParagraphs` | `Self.unsavedAtTheTop` (`:271-274`: "UNEXPECTED: typing still unsaved when the history arrives is placed at the top of the chapter…") | 4 |
| `:239` | `…_anAdjacentSwapOfTwoAheadParagraphs_bFlushed` | "RULING-70 (design Part 2): B's \"Aitch one. [a1] [b1]\" is replaced by A's later-stamped \"Aitch one. [a1]\" for the same paragraph with no note: the two-edits loss by stamp order, through Edit Anyway. B's version was typed on top of A's, so it should stand (RULING-70, amended); passes when Part 2 lets it." | **2** |
| `:263` | `test_editAnywayAhead_aLateOpenWithAMoveAndAnAdd` | `Self.unsavedAtTheTop` | 4 |
| `:408` | `test_sameParagraph_isSilentToday` | "RULING-70: two edits to one paragraph replace one silently until design Part 2 lands and its note shows the replaced version (`notedTexts`). When this starts passing, delete this pin and assert == []." | **2** |
| `:420` | `test_typingUnderASync_isSilentToday` | "RULING-70: typing pending under a merge of the same paragraph is replaced silently until design Part 2's PendingBuffer.rebase lands and its note shows the replaced version (`notedTexts`). When this starts passing, delete this pin and assert == []." | **2** |
| `:455` (closure) | `test_structure_aPastedLookalikeTakesTheOriginalsId` | "UNEXPECTED: structure's finding (seed 3034): a pasted lookalike paragraph takes the original's id in setFullText, and the original moves to a new id." | id question (Part 2 plan investigates) |
| `:459` (closure) | same | "RULING-69 through the lookalike paste (seed 3034): the peer's edit to the original, under the id the paste took, replaces the pasted words with no note. Passes when the id is kept or a note shows the paste (`notedTexts`)." | **2** |
The non-closure ones (`:150, :198, :215, :239, :263, :408, :420`) make every LATER assertion in that test expected.

### "Today" assertions outside pins, marked to change when a part lands
- `:143-149` (`nothingLeavesThePage`): comment "When design Part 2 lands, the losses become notes: update them." — `aheadTypedByB.histories == 7`, `.lost.count == 2` ("their losses today"), `.lost.filter{mac=="opening"} == []`, `.shownTwice == 0`, `.staleShown == 1`.
- `:137-141`: `staleSeeds == [8002, 8010]`, `staleShown == 2` — commented to hold after the note lands too.
- `:224-237` (`_bFlushed`): comment "when Part 2 lands, change it to \"Aitch one. [a1] [b1]\" and drop the \"today\" loss assertion together with the pin": `:232-234` violations `== [.leftThePage]` "today: B's version left the page, once"; `:236` page `== ["Ex.", "Aitch two. [a2]", "Aitch one. [a1]", "Why."]` "today's page"; `:237` A's version once.
- `:284/:294` `assertOnlyMisplaced`: `page.first == moved` "today: the unsaved paragraph is placed at the top" (Part 4).
- `:446-453` lookalike premise asserts (outside pins; unchanged).

### Other existing tests that pin behaviour Part 2 changes
- `MaughamTests/OpLog/MergeTypingTests.swift:111-120` `test_load_typingInAParagraphTheMergeChanged` — "Latest wins, and the line says what it replaced": asserts `line.changes == [.init(paragraphId: beta, prior: "Beta PEER.", next: "Beta typed.")]` — i.e. pins the `rebase` rewrite of `prior` to the merged text.
- `Packages/MaughamCore/Tests/MaughamCoreTests/OpOrderFieldsTests.swift:34,37,68` pin `currentOrderRule == 2` and `"order_rule":2`.

---------------------------------------------------------------------------
## J. Register

- **M9-OL-028** (`register/reconciliation/OpLog.claims.json`, POSTCONDITION, scope `Document.handleExternalLogChange`): "…Each pending entry's `prior` becomes the merged text and an entry the merged log already says is forgotten (`PendingBuffer.rebase`). … Two devices' edits to one paragraph are latest-wins. … Not claimed: a peer whose clock is ahead still sorts after this Mac's later burst (opId order, unchanged)". Source tests: `MergeTypingTests.swift` list incl. `test_load_typingInAParagraphTheMergeChanged`. Filing `OpLog.filings.json` M9-OL-028 COMPLIES under RULING-24. intent: "the coordinator's call, hardening batch 3 Task 1c, not Denver's". **Directly contradicted by Part 2** (both the `prior` rewrite and plain latest-wins).
- **M9-OL-027**: burst flush never discards a change made during its append; `forgetEmitted` keeps newer `next` with emitted `next` as `prior` (touches `prior` semantics; not changed by design but adjacent).
- **M9-OL-010**: unreadable pending file is reported, not dropped (adjacent).
- **M9-OL-026**: compare-and-clear of the pending file (adjacent).
- **M9-OL-029 / M9-OL-031**: named by the design as changing with Part 4, not Part 2. M9-OL-031: "In a log holding any step-2 line (`order_rule` 2), the derive returns a `sequence` that lists exactly the members…" — its text names value 2.
- **M5-AN-008** (Annotations): "a comment or query stores prior = the paragraph's text at creation and next = \"\"; the captured prior is the datum every later staleness test compares against".
- **M5-AN-060, M5-AN-069, M5-AN-062**: stet/reject/archive undo captures prior status from an UNFILTERED query and reopens + re-applies (a worked-out note's stet ⌘Z goes through this).
- **M5-AN-039**: archived/rejected reopenable from Settled section via `reopenAnnotation(id:undoManager:)`.
- **M5-AN-095**: an accept's or revert's text is written once by its own line; both `forget` the buffer entry.
- RULINGS: RULING-70 `register/RULINGS.md:731`, RULING-73 `:775`; enforcement gradient lines `:853`, `:856` ("Ruled 2026-12-04, not built. No pin yet").

---------------------------------------------------------------------------
## Contradictions / gaps against the design (facts only)

1. **"Restores, reverts and rebases write `prior` nil" (design Part 2, line 58) is not what the code does.** `Restore.buildRestoreOp` writes `prior: curr` (current text; nil only when the paragraph is absent from the current derive) — `Restore.swift:~49`; Mac revert writes `prior: currentText` (`Document+Annotations.swift:875-876`); phone revert `prior: currentParagraph ?? ""` (`AnnotationWriter.swift:401`); `rebase` writes the merged text (nil only when absent). The design's next bullet (line 59) itself says restore/rewind/revert record the device's text. So these lines WILL be compared by a `prior`-vs-visible detector unless excluded by kind.
2. **`AnnotationDeriver.derive` never sees the fold.** It takes `ops` + a caller's `paragraphs`; the Mac open-doc path passes `Document.paragraphs` (includes unsaved typing) and `_opLogMirror` (`Document+Annotations.swift:67-71`). The replaced-version facts live only inside `ParagraphMembership` (private). A worked-out note needs new fold output or a second fold.
3. **The phone writes no stet at all** (no writer, no `PhonePosture.Verb`); Keep This on the phone is new writer + verb + posture mapping. It CAN reopen a `.stetted` note.
4. **Phone text lines carry no `order_rule`** (accept/revert), so under "notes only where the replacing line carries the new value" a phone accept never raises a note.
5. **The orphan sweep would answer a worked-out note**: if Maugham's notes appear in `Document.annotations()`, `sweepOrphanedAnnotations` writes a `claudeArchive` naming the worked-out id when its paragraph leaves, including after a merge (`SweepReason.externalLog`). That is a sync-triggered line, and not `annotationStet`.
6. **Accept/Revert silently no-op** on an id with no creation op (`acceptAnnotation` `:528-531`), so routing the generic Accept to a worked-out note does nothing, without error.
7. **Stet's ⌘Z and Reopen read status from the projection** (`reopenAnnotation(id:)` `:1274-1300`, `undoTargetStillShows` `:1447`), so they work for a worked-out note only if the projection carries it with `.stetted`.
8. **No `maugham` author kind**: `AnnotationAuthor.SourceKind` is `claude | human`, persisted also in canvas sidecars; source chips (`ResolveFilter.source`) would file a worked-out note under `.mine`/`.pass`/`.others` by existing rules.
9. **To resolve groups by location, not source**; "its own group" is new grouping logic in `ResolveGrouping.groups` (or a source chip in `ResolveFilter`).
10. `order_rule` value is never compared anywhere, so introducing 3 requires the detector to compare it (first value comparison in the codebase); old step-2 builds treat 3 as 2.
11. Design cites `PendingBuffer.swift:107-113`; the function is `:109-115` (doc comment `:107-108`).
12. `MergeTypingTests.test_load_typingInAParagraphTheMergeChanged` and claim M9-OL-028 pin the rewrite Part 2 removes; they must change in the same branch (register rule).
