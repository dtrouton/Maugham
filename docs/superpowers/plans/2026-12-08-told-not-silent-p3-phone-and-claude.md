# Told, not silent — plan 3: the phone and Claude

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The phone shows every note from Maugham and can answer Keep This; a phone Accept that replaces an unsynced Mac edit raises a note instead of being silent; Claude can read Maugham's notes and cannot answer them.

**Architecture:** The notes are already worked out in Core (`MaughamNotes.derive`). The phone keeps the ops and derived state it already loads and judges, derives the notes beside its annotations, and writes the one existing answer line (`annotationStet` naming the note id) through `PhonePosture.perform`. The phone's text-changing writes are marked with the told rule through the one Core marker (`Op.markedStepTwo`). MCP widens two existing reads; no tool is added.

**Tech Stack:** Swift, SwiftUI (iOS), MaughamCore, XCTest. Gates: `./scripts/test.sh core`, `./scripts/test.sh phone`, `./scripts/test.sh only <Class>`, `./scripts/test.sh full`.

**Spec:** `docs/superpowers/specs/2026-12-04-told-not-silent-design.md` (Part 1, "Older builds and the phone", decision 4). Seams as surveyed 2026-12-08 are named per task with `path:line`; verify each before relying on it.

## Global Constraints

- Tripwire 19: anything both apps touch has one Core implementation. No phone copy of a Mac rule.
- A Maugham note is never an `Annotation` and never enters a list of ordinary notes.
- The only line an answer writes is `annotationStet` with `provenance.sourceAnnotationId` = the note id and `userResponse` = the kept sentence; undo is `annotationReopen` on the same id. Never `claudeAccept`, `claudeAcceptRevert`, `claudeReject`.
- The phone never writes a `.md`, and never writes manuscript text for a Maugham note (decision 4). Use The Other is not offered on the phone.
- Phone: a refused verb is hidden, never disabled; every perform re-asks (`askAgain`) before it writes; every annotation read is judged (`test_everyAnnotationReadOnThePhoneIsJudged`); no other phone file names `PostureDoor.` or `Posture.settling`.
- MCP never writes manuscript text; widening a read changes no tool count; a fact field with no value emits `null`; never remove a shipped wire field; every list response passes `MCPResponseBudget.enforce`.
- No schema change in this plan. The schema-11 gate and the paired release are the release plan's.
- Copy (pending Denver; use verbatim until he says otherwise):
  - Group heading on the phone: `From Maugham`
  - Row: `Changed on two devices`
  - Detail, standing: `On the page`; replaced: `The other version`
  - Button: `Keep This`
  - Under the button: `To use the other version, open this on a Mac.`
  - Kept sentence (`userResponse`): `Kept the version on the page.` (today's `keptResponse`, unchanged)
- An implementer never backgrounds a gate. Run `./gen.sh` after adding a file.
- Commit trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`

## Review Focus

1. A project whose only open items are Maugham's notes: it must still appear in the phone's Annotations tab (`AnnotationsStore.swift:91` drops empty ones today). Task 2.
2. A note answered on the phone while the Mac has the chapter open: the Mac's memo must settle it without a reload, and ⌘Z on the Mac must not claim it. Task 4.
3. A phone Accept in a log that has no step-2 line yet: marking it must not change how the rest of that log derives. Task 5.
4. Claude calling a write tool (`add_comment`, `update_note`, any disposition) with an `mn-` id: a clean refusal, no line written. Task 6.
5. A chapter with hundreds of notes in `list_annotations`: the budget holds and says it truncated. Task 6.

---

### Task 1: The answer's words and line live in Core

**Files:**
- Modify: `Packages/MaughamCore/Sources/MaughamCore/MaughamNotes.swift`
- Modify: `Maugham/OpLog/Document+MaughamNotes.swift` (`keptResponse` :85, `keepThis` :166, `reopenMaughamNote` :297)
- Test: `Packages/MaughamCore/Tests/MaughamCoreTests/` (the existing MaughamNotes suite)

**Interfaces:**
- Produces: `MaughamNotes.keptResponse: String` (= `"Kept the version on the page."`); `MaughamNotes.answerProvenance(noteId:)`-shaped helper only if the Mac and phone would otherwise each spell the provenance. The Mac reads Core's constant; its own is deleted.

- [ ] Failing Core test: `test_theKeptSentenceIsCores` asserts the constant's value and that a stet built with it settles a derived note (`status == .settled`), and a later `annotationReopen` reopens it.
- [ ] Move the constant; the Mac uses it. No behaviour change.
- [ ] `./scripts/test.sh core` and `./scripts/test.sh only MaughamNoteAnswerTests` green. Commit.

### Task 2: The phone works out Maugham's notes

**Files:**
- Modify: `MaughamPhone/Annotations/AnnotationLoading.swift` (:14-42 types, :93 `loadJudged`)
- Modify: `MaughamPhone/Annotations/AnnotationsStore.swift` (:80 `reload`, :91 the empty guard, :107)
- Test: `MaughamPhoneTests/` beside the existing AnnotationLoading tests

**Interfaces:**
- Produces: `struct LoadedMaughamNote: Identifiable, Equatable { let note: MaughamNote; let docId: String; let chapterTitle: String }`; `ChapterAnnotations.maughamOpen: [LoadedMaughamNote]`, `.maughamSettled: [LoadedMaughamNote]`; `ProjectAnnotations` open count includes `maughamOpen`.
- Consumes: `MaughamNotes.derive(ops:state:docId:amendments:)` (`MaughamNotes.swift:84`), fed the judged ops and the amendments `loadJudged` already returns, and the derived state from the same derive the annotations use (one derive per document, not two).

- [ ] Failing tests: a log with a told collision yields one `maughamOpen` note with both texts; a stet naming it moves it to `maughamSettled`; a project with no annotations and one open note is listed; an assistant-signed stet in a rooted book leaves it open (the amendments set it aside).
- [ ] Implement. The read stays judged (extend the census test's population if the new read is a new call site).
- [ ] `./scripts/test.sh phone` green. Commit.

### Task 3: The phone's list and detail

**Files:**
- Modify: `MaughamPhone/Annotations/ChapterAnnotationsView.swift` (sections, `NoteRow` :79), `ProjectChaptersView`, `AnnotationsListView.swift` (counts)
- Create: `MaughamPhone/Annotations/MaughamNoteDetailView.swift`
- Test: `MaughamPhoneTests/` (value-level: a pure `MaughamNotePresentation` struct the views read)

**Interfaces:**
- Produces: `struct MaughamNotePresentation { rowTitle; standingLabel; standingText; otherLabel; otherText; showsKeepThis: Bool; macOnlySentence: String? }` built from a `LoadedMaughamNote` and the posture answer; `MaughamNoteDetailView(note:onAnswered:)`.

- [ ] Failing tests on the presentation: open note → both texts, `showsKeepThis` true when dispose is offered, the Mac sentence present; settled → no button, no Mac sentence; dispose refused → button absent (hidden, not disabled).
- [ ] Views: a `From Maugham` section above Open in the chapter list, with its count; settled notes at the foot of Resolved. Both texts selectable. VoiceOver reads row title then the standing text.
- [ ] `./gen.sh`; `./scripts/test.sh phone` green. Commit.

### Task 4: Keep This on the phone

**Files:**
- Modify: `MaughamPhone/Annotations/AnnotationWriter.swift` (`makeLifecycleOp` :297 takes an `Annotation`; add an id-keyed path), `MaughamPhone/Annotations/PhonePosture.swift` (`Verb` :214, mapping :226-230, `refusal` :301), `MaughamNoteDetailView.swift`
- Test: `PhonePostureTests`, `PhonePostureRoundTripTests`, writer tests; Mac: `MaughamNoteAnswerTests`

**Interfaces:**
- Produces: `AnnotationWriter.keepThis(noteId: String, docId: String) async throws -> Op`; `AnnotationWriter.reopenMaughamNote(noteId:docId:)`; `PhonePosture.Verb.keepNote` and `.reopenNote`, both mapping to `Posture.Verb.dispose`.
- Follows the AREA recipe "Add a disposition verb" (`MaughamPhone/AREA.md:190-194`).

- [ ] Failing tests: the written line is `annotationStet`, names the note id, carries `MaughamNotes.keptResponse`, is chained and sealed like `archive`'s; `perform` re-asks and refuses with the dispose sentence where dispose is refused; round trip: write on the phone → Core derive says settled → reopen → open.
- [ ] Mac pin (Review Focus 2): a phone-written stet arriving while the Mac holds the chapter settles the note in `maughamNotes()` with no reload, and the Mac's ⌘Z does not offer to undo it.
- [ ] Implement; the list refreshes after the answer (AREA :96).
- [ ] `./scripts/test.sh phone`, `./scripts/test.sh only MaughamNoteAnswerTests` green. Commit.

### Task 5: The phone writes under the told rule

The task with design judgment; opus.

**Files:**
- Modify: `MaughamPhone/Annotations/AnnotationWriter.swift` (the text-changing writes: `accept` :413, the revert at :376-401, `reopenAndRevert`)
- Test: `MaughamPhoneTests/`; `MaughamTests/OpLog/ToldNotSilentPropertyTests` or a `SyncRig` case with a phone-shaped writer

**Interfaces:**
- Consumes: `Op.markedStepTwo(removed:created:restored:)` (`Op.swift:339`), the one place a line is marked; `prior` is already the fresh read of what the phone held (#153 S4).

- [ ] Failing test (the design's stated gap, spec :214): Mac edits paragraph P and has not synced; the phone accepts a suggestion on P from the older text; after both logs meet, both devices show one page and one open note holding the Mac's words. Today: no note.
- [ ] Failing test (Review Focus 3): the same Accept in a log with no step-2 line derives the same page before and after marking, for every paragraph the Accept does not touch.
- [ ] Mark the phone's manuscript lines through `markedStepTwo` with empty marks. If the second test cannot be made green by marking alone, stop and report: do not invent a phone-side rule.
- [ ] The disable experiment: remove the marking, see the first test go red, restore.
- [ ] `./scripts/test.sh core`, `phone`, `only ToldNotSilentPropertyTests` green; property counts unchanged or the change explained in the report. Commit.

### Task 6: Claude reads Maugham's notes

**Files:**
- Modify: `Maugham/MCP/Tools/AnnotationReadTools.swift` (`list_annotations` :6, `get_annotation` :174), `AnnotationToolHelpers.swift`
- Modify: the tools' descriptions in the catalogue; `Maugham/MCP/AREA.md`; the skill and guide text that describe reading notes (AREA recipe step 9)
- Test: `MaughamTests/MCP/Tools/AnnotationReadToolsTests.swift`, `MCPResponseBudgetTests`

**Interfaces:**
- Produces, on `list_annotations`: a new top-level array `maugham_notes`, each `{ id, kind: "replaced_version", paragraph_id, status, standing_text, replaced_text, created_at, answered_at }` (`null` where there is none). Reads `doc.maughamNotes()` on the same document `withAnnotationDocument` hands over.
- `get_annotation` given an id where `MaughamNotes.isNoteId` is true returns that note in the same shape plus its answer history (the stet and reopen lines naming it).
- The description says: these are Maugham's own notes about a paragraph changed on two devices; only the writer answers them.

- [ ] Failing tests: the array is present and empty for a chapter with none; one open note round-trips with both texts; a settled note carries `answered_at`; `get_annotation("mn-…")` returns it; an unknown `mn-` id is the ordinary not-found.
- [ ] Review Focus 4: each write tool that takes an annotation id, given an `mn-` id, refuses and appends nothing (one table-driven test over the catalogue's annotation-writing tools).
- [ ] Review Focus 5: 400 notes stay under the budget and the response says it truncated.
- [ ] `./scripts/test.sh only AnnotationReadToolsTests` and the two budget suites, then `./scripts/test.sh` green. Commit.

### Task 7: Words, register, design

**Files:** `MaughamPhone/AREA.md`, the phone's help text, `docs/guide/` (the right-column page's sentence on the phone), the design (Part 1 "Claude can read them", "Older builds and the phone", "Left for later plans"), `register/` (RULING-70 and RULING-73 phone and MCP marked built with their tests; the claims the phone tasks pin), `docs/superpowers/notes/2026-12-05-told-not-silent-release-notes-draft.md` (two bullets: phone, Claude).

- [ ] Sweep for now-false sentences ("the phone does not show them yet", "Claude cannot see these notes yet"). Help describes what ships.
- [ ] `./scripts/test.sh full` and `./scripts/test.sh phone` green (docs censuses). Commit.

---

## Not in this plan

- Use The Other on the phone (decision 4: a later phone release).
- Keep Both (Part 4's answer; Part 4 is unbuilt).
- A signal on the phone's reader screen: the reader shows the clean `.md` and holds no history; the Annotations tab's counts are the signal.
- The schema-11 gate, the too-new-project message on the phone, and the paired release: the release plan.
