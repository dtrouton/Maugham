import Foundation

/// The on-disk envelope for a single operation in a document's op log.
/// See docs/superpowers/specs/2026-05-17-document-operation-log-design.md §1.2.
public struct Op: Codable, Equatable, Sendable {
    public let opId: String
    public let docId: String
    public let at: Date
    public let device: String
    public let session: String
    public let kind: OpKind
    public let changes: [ParagraphChange]
    public let sequence: [String]?
    public let provenance: Provenance?
    /// A figure op's content (ruling D-a, report plan 6a) — nil on every other
    /// op, and then absent from the line, so an existing op's bytes are
    /// unchanged. See `FigureOpPayload`.
    public let figure: FigureOpPayload?
    /// Paragraphs this line removes from the manuscript (step 2 of issue #162),
    /// each with the witness change that covers it. Nil on every other op, and
    /// then absent from the line, so an existing op's bytes are unchanged.
    public let removed: [Removal]?
    /// Marks a step-2 line (`Op.currentOrderRule`); nil on every older line.
    public let orderRule: Int?
    /// Paragraphs this step-2 line mints (spec rule 2a): an id some step-2
    /// line marks is a member only if a trusted line marks it. Never inferred
    /// from `prior == nil`. Nil on every other op, and then absent from the line.
    public let created: [String]?
    /// Paragraphs this step-2 line brings back (spec rule 3: undo of a delete,
    /// rewind, restore, revert). A removal covers a paragraph only if it is
    /// newer than the paragraph's latest restore. Nil on every other op, and
    /// then absent from the line.
    public let restored: [String]?
    /// A paragraph this rule-5 line cut in two: the first half keeps `from`'s
    /// id and `into` is the id the second half was minted under. Nil on every
    /// other line, and then absent from the line.
    public let splits: [SplitRecord]?
    /// Paragraph ids whose copy on this rule-5 line is a guess (the fold fell
    /// back to matching by words, not by a recorded edit). Nil on every other
    /// line, and then absent from the line.
    public let guessed: [String]?
    /// The paragraph ids, in order, a rule-5 line's `sequence` was arranged
    /// from (the order the writer saw). Nil on every other line. Expanded
    /// from `arrangedRecord` on each ask (fix round 1, E): read it once.
    public var arrangedFrom: [String]? { arrangedRecord?.expanded(against: sequence) }
    /// `arrangedFrom` as the line carries it (`arranged_from`): its
    /// difference from `sequence`, or the whole base where a difference
    /// cannot name it exactly (`ArrangedBase`). Nil on every other line, and
    /// then absent from the line.
    public let arrangedRecord: ArrangedBase?
    /// Paragraphs whose words the writer vouched for at open, each with the
    /// witness change that covers it, that change's told-rule `prior`, and
    /// whether it restored the paragraph.
    /// Nil on every other line, and then absent from the line.
    public let vouched: [Vouch]?
    /// What the writer vouched for of the render's arrangement and
    /// membership at open (plan 2a Task 5b): the line that decided its order
    /// and the removals that took out what it lacks. Only on a rule-5
    /// `.bootstrap` with `vouched`. Nil on every other line, and then absent
    /// from the line.
    public let vouchedOrder: VouchedOrder?

    /// The value `orderRule` carries on a line this build writes. Every
    /// non-nil value is a step-2 line to the fold; 3 adds that its changes'
    /// `prior` is the text the writer saw (`toldOrderRule`); 4 adds that a
    /// re-mint written under it is matched by its words alone
    /// (`wordsOnlyReMintRule`); 5 adds that the line may carry the records
    /// (`recordedOrderRule`).
    public static let currentOrderRule = 5

    /// The first `orderRule` whose lines may carry the records: a removal's
    /// `into` and `guess`, and a line's `splits`, `guessed`, `arranged_from`,
    /// `vouched` and `vouched_order`. A field is written only by a line at this rule or later
    /// and read only on one.
    public static let recordedOrderRule = 5

    /// A split: `from` was cut in two and `into` is the new second half.
    public struct SplitRecord: Codable, Equatable, Sendable {
        public let from: String
        public let into: String

        public init(from: String, into: String) {
            self.from = from
            self.into = into
        }
    }

    /// A vouch: the writer vouched for `paragraphId`'s words; `witness` is the
    /// opId of the change that covers it, `prior` what the told rule would
    /// judge that change by (nil: a creation, or a change the told rule does
    /// not judge), and `restores` that the witness line brought the paragraph
    /// back (its `restored` names it), so its stand-in is judged and restores
    /// as it will.
    public struct Vouch: Codable, Equatable, Sendable {
        public let paragraphId: String
        public let witness: String
        public let prior: Prior?
        /// Written only when true.
        public let restores: Bool?

        public var isRestoring: Bool { restores == true }

        /// A witness change's visible `prior` (`Deriver.visibleText`, the
        /// told rule's one normaliser), and whether that change is a told
        /// revert (judged as one) rather than a told typing or accept change.
        public struct Prior: Codable, Equatable, Sendable {
            public let text: String
            /// Written only when true.
            public let revert: Bool?

            public var isRevert: Bool { revert == true }

            public init(text: String, revert: Bool = false) {
                self.text = text
                self.revert = revert ? true : nil
            }
        }

        enum CodingKeys: String, CodingKey {
            case paragraphId = "paragraph_id"
            case witness, prior, restores
        }

        public init(paragraphId: String, witness: String, prior: Prior? = nil, restores: Bool = false) {
            self.paragraphId = paragraphId
            self.witness = witness
            self.prior = prior
            self.restores = restores ? true : nil
        }
    }

    /// **A render's arrangement and membership, vouched** (plan 2a Task 5b):
    /// `witness` is the opId of the line whose order stood in the renderer's
    /// fold (its newest counted arrangement) and `device` that line's device;
    /// `removed` names, for each paragraph the renderer's fold held off the
    /// page by a removal or a join, the removal that did. While a line named
    /// here is not handed, the fold stands in for it (`VouchedWords`).
    public struct VouchedOrder: Codable, Equatable, Sendable {
        public let witness: String
        public let device: String
        /// Written only when not empty.
        public let removed: [VouchedRemoval]?

        public init(witness: String, device: String, removed: [VouchedRemoval] = []) {
            self.witness = witness
            self.device = device
            self.removed = removed.isEmpty ? nil : removed
        }
    }

    /// One removal a render vouches for: `line` removed `paragraphId` (as
    /// the line wrote it) having seen `witness`'s words, joining it `into` a
    /// survivor or as a `guess` (a removal's own fields, `Removal`).
    public struct VouchedRemoval: Codable, Equatable, Sendable {
        public let paragraphId: String
        public let line: String
        public let witness: String
        public let into: String?
        /// Written only when true.
        public let guess: Bool?

        public var isGuess: Bool { guess == true }

        enum CodingKeys: String, CodingKey {
            case paragraphId = "paragraph_id"
            case line, witness, into, guess
        }

        /// Labelled `paragraph:`: a vouched removal is a record of one, never
        /// a removal (`Op.Removal` is built at the door alone).
        public init(paragraph paragraphId: String, line: String, witness: String, into: String? = nil,
                    guess: Bool = false) {
            self.paragraphId = paragraphId
            self.line = line
            self.witness = witness
            self.into = into
            self.guess = guess ? true : nil
        }
    }

    /// The first `orderRule` under which a re-mint (a later `.bootstrap`) is
    /// matched to the original by its words alone, never by position,
    /// neighbourhood or gap (RULING-72; `ReMintPlan.alignByWords`). A re-mint
    /// under an older rule keeps the alignment it was derived with
    /// (`ReMintPlan.align`), so no existing book's page changes on upgrade.
    public static let wordsOnlyReMintRule = 4

    /// The first `orderRule` whose lines may raise a note: on such a line a
    /// typing or accept change whose `prior` is not what stood replaced
    /// words its writer never saw (`Deriver.DerivedState.replaced`). Older
    /// step-2 lines (2) raise none.
    public static let toldOrderRule = 3

    public struct Removal: Codable, Equatable, Sendable {
        public let paragraphId: String
        /// An opId: the change whose text the removal covers.
        public let witness: String
        /// **This id only** (Remove This One, plan 5 Task 4 fix round 1): a
        /// removal of a re-mint's unmatched copy that is never read through
        /// the aliases. If later history aliases the copy onto an original,
        /// it removes nothing, and its line's change to the copy is not
        /// read onto the original (`ParagraphMembership`). Written only when
        /// true (nil otherwise), so every other line's bytes, and what its
        /// chain and seal cover, are as they were.
        public let exact: Bool?
        /// A join: the paragraph this one's words were joined into (rule 5).
        /// Nil on a plain removal, and then absent from the line.
        public let into: String?
        /// The removal is a guess the fold made, not the writer's act (rule
        /// 5). Written only when true (nil otherwise), as `exact`.
        public let guess: Bool?

        /// The removal means `paragraphId` only.
        public var isExact: Bool { exact == true }

        /// The removal was guessed.
        public var isGuess: Bool { guess == true }

        enum CodingKeys: String, CodingKey {
            case paragraphId = "paragraph_id"
            case witness
            case exact
            case into
            case guess
        }

        public init(paragraphId: String, witness: String, exact: Bool = false,
                    into: String? = nil, guess: Bool = false) {
            self.paragraphId = paragraphId
            self.witness = witness
            self.exact = exact ? true : nil
            self.into = into
            self.guess = guess ? true : nil
        }
    }

    public struct ParagraphChange: Codable, Equatable, Sendable {
        public let paragraphId: String
        public let prior: String?
        public let next: String

        enum CodingKeys: String, CodingKey {
            case paragraphId = "paragraph_id"
            case prior, next
        }

        public init(paragraphId: String, prior: String?, next: String) {
            self.paragraphId = paragraphId
            self.prior = prior
            self.next = next
        }
    }

    public struct Provenance: Codable, Equatable, Sendable {
        public let sessionId: String?
        public let prompt: String?
        public let toolArgs: String?
        public let sourceCheckpoint: String?
        public let synthesisSource: SynthesisSource?
        public let orphanRecoveryMethod: String?

        // Annotation semantics — populated only on claude_* ops.
        public let annotationBody: String?
        public let sourceAnnotationId: String?
        public let userResponse: String?

        // Task semantics — populated only on task_* ops.
        public let taskId: String?
        public let taskBody: String?
        public let taskStatus: String?
        public let taskPriority: Double?
        public let taskParentId: String?
        public let taskKind: String?

        // Forensic metadata — populated only by phone-written ops (the iOS
        // annotation-review path). Mac writes leave these nil; the deriver
        // ignores them. Additive: existing op logs decode with both nil.
        public let appVersion: String?
        public let osVersion: String?

        // Annotation author — who created the annotation (source-agnostic kind;
        // provenance is the authority for "who"). Surfaced as AnnotationAuthor
        // by the deriver. Additive: legacy op logs decode with all nil.
        public let authorSourceKind: String?
        public let authorDisplayName: String?
        public let authorCollaboratorId: String?

        // Sub-paragraph span anchor — the quoted span plus surrounding context
        // for stateless re-find. Surfaced as SpanAnchor by the deriver, which
        // resolves it against the live paragraph on every derive.
        public let spanQuote: String?
        public let spanPrefix: String?
        public let spanSuffix: String?
        public let spanPosHint: Int?

        // Triage mark — populated only on `annotation_triage` ops: the raw
        // `TriageMark` value the writer sorted this note into, or nil for
        // "back to untriaged". Kept a raw `String?` for the same reason every
        // other tolerant field is: an unrecognised mark written by a newer
        // build must survive the round-trip rather than degrade. The deriver
        // parses it to `TriageMark?`. Additive: legacy op logs decode with all
        // nil.
        public let triageMark: String?

        // Review-pass stamp — the id of the pass that was active when this
        // annotation was created (`ReviewPass.id`; M3 P1's presets or the
        // project's own). Surfaced as `Annotation.reviewPassId`. A flat
        // optional scalar deliberately, never smuggled through `toolArgs` —
        // the `language` tag is the anti-precedent, and it is still the one
        // annotation field a reader has to JSON-decode a string to reach.
        public let reviewPassId: String?

        // Compiler-run provenance (M4 P1) — populated only on annotation ops a
        // compiler run authored: which run wrote the note, which numbered round
        // within its pass, whether that round was a Fresh Eyes reread, and the
        // fingerprint of the text the run judged. Four flat optional scalars for
        // `reviewPassId`'s reason above — never smuggled through `toolArgs`.
        // `compilerFreshEyes` rides the wire but is NOT projected onto
        // `Annotation`: it is a fact about the run, not about the note.
        // Additive: legacy op logs decode with all nil — and NO schema bump,
        // because `OpKind`'s SCHEMA CONTRACT scopes the bump to new op-kind
        // CASES (this task adds none), and additive all-optional provenance
        // fields cannot be silently dropped by an older build the way a
        // re-saved manifest can: the op log is append-only, so ops are never
        // rewritten (`ProjectManifest.currentSchemaVersion`'s 6 → 7 note).
        public let compilerRunId: String?
        public let compilerRound: Int?
        public let compilerFreshEyes: Bool?
        public let compilerFingerprint: String?
        /// **The habit heading this finding was raised under** (editorial
        /// letter P2) — a heading from the piece's own lessons ledger, when the
        /// letter's question came out of a habit the writer has already been
        /// told about. Nil for every other note, which is nearly all of them:
        /// a continuity question, a reader's report and anything a person
        /// wrote have no ledger heading to carry.
        ///
        /// A fifth flat scalar rather than a nested value, on the four above's
        /// own rule — the wire shape here IS flat scalars, and a struct would
        /// be a second spelling of the same fields.
        public let compilerLessonHeading: String?

        // Figure cell anchor (report plan 6a, the wire shape fixed for plans 7
        // and 9) — an annotation on a figure names its cell, or the corners of
        // a range, by row and column ids; the figure itself is the stream's
        // `docId`. Four flat optional scalars on the rule above. Additive: no
        // schema bump.
        public let figureRowId: String?
        public let figureRowEndId: String?
        public let figureColId: String?
        public let figureColEndId: String?

        enum CodingKeys: String, CodingKey {
            case sessionId = "session_id"
            case prompt
            case toolArgs = "tool_args"
            case sourceCheckpoint = "source_checkpoint"
            case synthesisSource = "synthesis_source"
            case orphanRecoveryMethod = "orphan_recovery_method"
            case annotationBody = "annotation_body"
            case sourceAnnotationId = "source_annotation_id"
            case userResponse = "user_response"
            case taskId = "task_id"
            case taskBody = "task_body"
            case taskStatus = "task_status"
            case taskPriority = "task_priority"
            case taskParentId = "task_parent_id"
            case taskKind = "task_kind"
            case appVersion = "app_version"
            case osVersion = "os_version"
            case authorSourceKind = "author_source_kind"
            case authorDisplayName = "author_display_name"
            case authorCollaboratorId = "author_collaborator_id"
            case spanQuote = "span_quote"
            case spanPrefix = "span_prefix"
            case spanSuffix = "span_suffix"
            case spanPosHint = "span_pos_hint"
            case triageMark = "triage_mark"
            case reviewPassId = "review_pass_id"
            case compilerRunId = "compiler_run_id"
            case compilerRound = "compiler_round"
            case compilerFreshEyes = "compiler_fresh_eyes"
            case compilerFingerprint = "compiler_fingerprint"
            case compilerLessonHeading = "compiler_lesson_heading"
            case figureRowId = "figure_row_id"
            case figureRowEndId = "figure_row_end_id"
            case figureColId = "figure_col_id"
            case figureColEndId = "figure_col_end_id"
        }

        public init(
            sessionId: String? = nil, prompt: String? = nil,
            toolArgs: String? = nil, sourceCheckpoint: String? = nil,
            synthesisSource: SynthesisSource? = nil, orphanRecoveryMethod: String? = nil,
            annotationBody: String? = nil, sourceAnnotationId: String? = nil,
            userResponse: String? = nil,
            taskId: String? = nil, taskBody: String? = nil,
            taskStatus: String? = nil, taskPriority: Double? = nil,
            taskParentId: String? = nil, taskKind: String? = nil,
            appVersion: String? = nil, osVersion: String? = nil,
            authorSourceKind: String? = nil, authorDisplayName: String? = nil,
            authorCollaboratorId: String? = nil,
            spanQuote: String? = nil, spanPrefix: String? = nil,
            spanSuffix: String? = nil, spanPosHint: Int? = nil,
            triageMark: String? = nil, reviewPassId: String? = nil,
            compilerRunId: String? = nil, compilerRound: Int? = nil,
            compilerFreshEyes: Bool? = nil, compilerFingerprint: String? = nil,
            compilerLessonHeading: String? = nil,
            figureRowId: String? = nil, figureRowEndId: String? = nil,
            figureColId: String? = nil, figureColEndId: String? = nil
        ) {
            self.sessionId = sessionId
            self.prompt = prompt
            self.toolArgs = toolArgs
            self.sourceCheckpoint = sourceCheckpoint
            self.synthesisSource = synthesisSource
            self.orphanRecoveryMethod = orphanRecoveryMethod
            self.annotationBody = annotationBody
            self.sourceAnnotationId = sourceAnnotationId
            self.userResponse = userResponse
            self.taskId = taskId
            self.taskBody = taskBody
            self.taskStatus = taskStatus
            self.taskPriority = taskPriority
            self.taskParentId = taskParentId
            self.taskKind = taskKind
            self.appVersion = appVersion
            self.osVersion = osVersion
            self.authorSourceKind = authorSourceKind
            self.authorDisplayName = authorDisplayName
            self.authorCollaboratorId = authorCollaboratorId
            self.spanQuote = spanQuote
            self.spanPrefix = spanPrefix
            self.spanSuffix = spanSuffix
            self.spanPosHint = spanPosHint
            self.triageMark = triageMark
            self.reviewPassId = reviewPassId
            self.compilerRunId = compilerRunId
            self.compilerRound = compilerRound
            self.compilerFreshEyes = compilerFreshEyes
            self.compilerFingerprint = compilerFingerprint
            self.compilerLessonHeading = compilerLessonHeading
            self.figureRowId = figureRowId
            self.figureRowEndId = figureRowEndId
            self.figureColId = figureColId
            self.figureColEndId = figureColEndId
        }
    }

    enum CodingKeys: String, CodingKey {
        case opId = "op_id"
        case docId = "doc_id"
        case at, device, session, kind, changes, sequence, provenance, figure, removed
        case orderRule = "order_rule"
        case created, restored, splits, guessed, vouched
        case arrangedRecord = "arranged_from"
        case vouchedOrder = "vouched_order"
    }

    public init(
        opId: String, docId: String, at: Date, device: String,
        session: String, kind: OpKind, changes: [ParagraphChange],
        sequence: [String]? = nil, provenance: Provenance? = nil,
        figure: FigureOpPayload? = nil,
        removed: [Removal]? = nil, orderRule: Int? = nil,
        created: [String]? = nil, restored: [String]? = nil,
        splits: [SplitRecord]? = nil, guessed: [String]? = nil,
        arrangedFrom: [String]? = nil, vouched: [Vouch]? = nil, vouchedOrder: VouchedOrder? = nil
    ) {
        self.opId = opId
        self.docId = docId
        self.at = at
        self.device = device
        self.session = session
        self.kind = kind
        self.changes = changes
        self.sequence = sequence
        self.provenance = provenance
        self.figure = figure
        self.removed = removed
        self.orderRule = orderRule
        self.created = created
        self.restored = restored
        self.splits = splits
        self.guessed = guessed
        self.arrangedRecord = arrangedFrom.map { ArrangedBase.encoding($0, against: sequence) }
        self.vouched = vouched
        self.vouchedOrder = vouchedOrder
    }

    /// The memberwise init with the record as the line carries it (`copy`).
    private init(
        opId: String, docId: String, at: Date, device: String,
        session: String, kind: OpKind, changes: [ParagraphChange],
        sequence: [String]?, provenance: Provenance?, figure: FigureOpPayload?,
        removed: [Removal]?, orderRule: Int?, created: [String]?, restored: [String]?,
        splits: [SplitRecord]?, guessed: [String]?, arrangedRecord: ArrangedBase?, vouched: [Vouch]?,
        vouchedOrder: VouchedOrder?
    ) {
        self.opId = opId
        self.docId = docId
        self.at = at
        self.device = device
        self.session = session
        self.kind = kind
        self.changes = changes
        self.sequence = sequence
        self.provenance = provenance
        self.figure = figure
        self.removed = removed
        self.orderRule = orderRule
        self.created = created
        self.restored = restored
        self.splits = splits
        self.guessed = guessed
        self.arrangedRecord = arrangedRecord
        self.vouched = vouched
        self.vouchedOrder = vouchedOrder
    }

    /// Returns a copy of this op with `opId` replaced. All other fields are
    /// preserved identically. Used by `Document.rebuildTasksCache` to rewrite
    /// `TaskDeriver`'s placeholder rebalance op ids (`rebalance_<task_id>`)
    /// into the project's standard `ULID.generate()` format before appending.
    public func withReplacedOpId(_ newOpId: String) -> Op {
        copy(opId: newOpId)
    }

    /// The one field-by-field copy of a line: every copy goes through it, so
    /// a field added to `Op` is added here once and no copy drops it.
    private func copy(
        opId newOpId: String? = nil, sequence newSequence: [String]?? = nil,
        removed newRemoved: [Removal]?? = nil, orderRule newOrderRule: Int?? = nil,
        created newCreated: [String]?? = nil, restored newRestored: [String]?? = nil,
        splits newSplits: [SplitRecord]?? = nil, guessed newGuessed: [String]?? = nil,
        arrangedFrom newArrangedFrom: [String]?? = nil, vouched newVouched: [Vouch]?? = nil,
        vouchedOrder newVouchedOrder: VouchedOrder?? = nil
    ) -> Op {
        // The record is relative to `sequence`: kept as carried where
        // neither changes, else re-written so the base it names is the same.
        let sequence = newSequence ?? self.sequence
        let record: ArrangedBase?
        if let newArrangedFrom {
            record = newArrangedFrom.map { ArrangedBase.encoding($0, against: sequence) }
        } else if newSequence != nil, let base = arrangedFrom {
            record = ArrangedBase.encoding(base, against: sequence)
        } else {
            record = arrangedRecord
        }
        return Op(
            opId: newOpId ?? opId, docId: docId, at: at, device: device,
            session: session, kind: kind, changes: changes,
            sequence: sequence, provenance: provenance, figure: figure,
            removed: newRemoved ?? removed, orderRule: newOrderRule ?? orderRule,
            created: newCreated ?? created, restored: newRestored ?? restored,
            splits: newSplits ?? splits, guessed: newGuessed ?? guessed,
            arrangedRecord: record, vouched: newVouched ?? vouched,
            vouchedOrder: newVouchedOrder ?? vouchedOrder)
    }

    /// **This line as a step-2 build writes it** (issue #162, spec
    /// 2026-12-03-paragraph-order-step2-design.md, "Old lines"): every field
    /// kept, `orderRule` set, and the given marks attached (an empty list is
    /// written as no field). A line of a kind that moves no words
    /// (`Deriver.appliesToManuscript`) is returned as it is: the marker is the
    /// manuscript's, and an annotation line carrying it would turn an old
    /// log's derive into a step-2 one for no word.
    ///
    /// The one place a Mac writer marks a line, so a writer cannot set the
    /// marker and forget a field, or copy a line and drop one. A line may be
    /// marked twice (the restore); the lists merge, but `arrangedFrom` is one
    /// order, so a given base replaces the line's and none keeps it (#173 V6).
    public func markedStepTwo(
        removed: [Removal] = [], created: [String] = [], restored: [String] = [],
        splits: [SplitRecord] = [], guessed: [String] = [],
        arrangedFrom: [String] = [], vouched: [Vouch] = [], vouchedOrder: VouchedOrder? = nil
    ) -> Op {
        guard Deriver.appliesToManuscript(kind) else { return self }
        func merged<T>(_ old: [T]?, _ new: [T]) -> [T]? {
            let all = (old ?? []) + new
            return all.isEmpty ? nil : all
        }
        return copy(
            removed: .some(merged(self.removed, removed)),
            orderRule: .some(Op.currentOrderRule),
            created: .some(merged(self.created, created)),
            restored: .some(merged(self.restored, restored)),
            splits: .some(merged(self.splits, splits)),
            guessed: .some(merged(self.guessed, guessed)),
            arrangedFrom: .some(arrangedFrom.isEmpty ? self.arrangedFrom : arrangedFrom),
            vouched: .some(merged(self.vouched, vouched)),
            vouchedOrder: .some(vouchedOrder ?? self.vouchedOrder))
    }

    /// A copy of this line with `sequence` replaced, every other field kept.
    public func withSequence(_ sequence: [String]?) -> Op {
        copy(sequence: .some(sequence))
    }

    /// **The kind a raw op line carries**, read off the OBJECT rather than by
    /// decoding an `Op` — `RevocationSplit.opId(ofLine:)`'s sibling, and here
    /// for its reason exactly.
    ///
    /// A line a later build wrote — a field this build has no property for, a
    /// shape its decoder refuses — still has a readable `kind`, where a full
    /// decode would fail and let a caller file the line as unjudgeable on the
    /// strength of something the decision does not turn on. An unrecognised
    /// word answers `.unknown`, which is the forward-tolerant case ADR 0015
    /// already gives the decoder; a line with no `kind` at all answers nil,
    /// which is not an op and is `JSONLAppendStore.parse`'s to report.
    ///
    /// The key is this type's own `CodingKeys`, asked rather than spelled
    /// again: a second spelling would go on reading nil, silently, the day
    /// that name changed.
    nonisolated public static func kind(ofLine line: Data) -> OpKind? {
        let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
        guard let raw = object?[CodingKeys.kind.stringValue] as? String else { return nil }
        return OpKind(rawValue: raw) ?? .unknown
    }
}
