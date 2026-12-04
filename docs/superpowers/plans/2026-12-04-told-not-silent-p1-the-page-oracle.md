# Told, not silent — plan 1: the page oracle

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A randomised test, over real `Document`s on several simulated Macs, that fails whenever words a writer typed leave the page without the writer who replaced them having seen them (RULING-69), and that today's known failures are pinned in as expected failures with measured counts.

**Architecture:** Test code only; no production change. The two-Mac rig already inside `ParagraphOrderTests` is lifted into shared test support. A `PageOracle` records what each writer saw and typed, from the screens, and after a full exchange names every typed version that is neither on the page nor was seen by whoever replaced it. A seeded generator drives the rig through shapes of acts; each shape asserts zero violations or carries an `XCTExpectFailure` naming the design part that will remove it.

**Tech Stack:** Swift, XCTest, the Mac test target (`MaughamTests`). No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-04-told-not-silent-design.md` (Part 6). Rulings: RULING-67 to RULING-73 in `register/RULINGS.md`.

## Global Constraints

- Branch `claude/told-not-silent`, cut from `claude/hardening-2026-11-30c` (it needs step 2's membership fold).
- **No production file changes.** If a test cannot be written without one, stop and report.
- Read `Maugham/OpLog/AREA.md` first. Every load goes through `Document.load`; the rig's `Mac.open()` already does.
- Temp files only through `TestTemp.root` / `makeTestProject` (CLAUDE.md build flow).
- Paragraph ids in tests that cross the `.md` boundary come from the alphabet `0123456789abcdefghjkmnpqrstvwxyz` (tripwire 8). The rig never spells an id; it reads them from the `Document`.
- No test waits on a timer or a press (tripwire 33). Every flush, send and merge is called and awaited; `burstIdle` and `burstMax` stay at `.seconds(3600)`.
- No skips: the skip gate's ceiling is 16 and stays 16. A shape that fails today uses `XCTExpectFailure`, never `XCTSkip`.
- The new suites add at most 10 seconds to `./scripts/test.sh`. Measure and write the number in the suite's header comment.
- Run `./gen.sh` after adding each new test file. Gates: `./scripts/test.sh` while iterating, `./scripts/test.sh full` before the final commit. Never background a gate and then wait on it; run it in the foreground.
- A violation in a shape this plan expects to be clean is a finding about step 2, not something to fix here: stop and report it with the seed.

## Review Focus

1. **The oracle passing because it is blind.** A text-identity oracle can be masked by twins. Every typed version in the generator carries a unique token, and Task 2 pins a planted loss that must be reported.
2. **A history that never syncs fully.** If the final exchange leaves a Mac one merge behind, a real loss reads as "not yet arrived". Task 1 pins `settle()` reaching a fixed point (a second pass sends and changes nothing).
3. **Typing pending when a sync lands.** This is the commonest real shape and the one today's code rewrites silently (`PendingBuffer.rebase`). It needs its own shape, not a share of a mixed one (Task 3).
4. **Flakiness.** Seeds are fixed, there is no wall-clock branch, and Task 3 runs the suite five times in a row before commit.
5. **Expected failures that stop failing unnoticed.** `XCTExpectFailure` is strict: when a later plan fixes a shape, the test fails until the pin is removed. Task 3 says so in each pin's reason.

---

### Task 1: The sync rig, shared

**Files:**
- Create: `MaughamTests/OpLog/Support/SyncRig.swift`
- Modify: `MaughamTests/OpLog/ParagraphOrderTests.swift:17-123, 410-431` (use the shared rig; delete the nested `Mac`, `twoMacs`, `exchange`, `reMint`, `bookWrittenOnA`)
- Test: `MaughamTests/OpLog/SyncRigTests.swift`

**Interfaces:**
- Consumes: `Document.load(url:device:session:presenter:burstIdle:burstMax:)`, `Document.setFullText(_:)`, `flushBurstNow()`, `handleExternalLogChange()`, `displayText`, `sequence`, `paragraphs`, `close()`; `makeTestProject(prefix:initialMd:)`; `TestTemp.root`; `DeviceSlug.make(from:)`; `Deriver.visibleText(_:)`.
- Produces (all `@MainActor`):
  - `final class SyncMac { let device: String; let dir: URL; var doc: Document! }` with `open()`, `type(_ old: String, _ new: String)`, `flush()`, `merge()`, `send(to: SyncMac)`, `logged() -> String`, exactly as `ParagraphOrderTests.Mac` has them today, plus:
    - `func page() -> [(id: String, text: String)]` — `doc.sequence` with each paragraph's `Deriver.visibleText`.
    - `func crash() async throws` — drops `doc` without `close()` and calls `open()` again (the pending file is what recovers).
  - `final class SyncRig { private(set) var macs: [SyncMac] }` with:
    - `static func book(_ md: String, macs count: Int = 2, prefix: String) async throws -> SyncRig` — Mac A makes the book and closes it, the folder is copied to each other Mac, all open (today's `twoMacs`, generalised).
    - `func exchange(_ a: SyncMac, _ b: SyncMac) async throws` — today's `exchange`.
    - `func settle() async throws` — every Mac flushes, sends to every other, and merges, repeated until a pass changes no Mac's `page()`; throws `SyncRigError.didNotSettle` after 6 passes.
    - `func reMintedCopy(of a: SyncMac, device: String) throws -> SyncMac` — today's `reMint(device:from:)`; the caller opens it.
    - `func closeAll() async`.

- [ ] **Step 1: Write the failing tests** in `SyncRigTests`:

```swift
func test_settleReachesAFixedPointAndEveryScreenAndFolderAgree() async throws {
    let rig = try await SyncRig.book("Alpha.\n\nBeta.", macs: 3, prefix: "SyncRig")
    rig.macs[0].type("Alpha.", "Alpha one.")
    rig.macs[1].type("Beta.", "Beta two.")
    try await rig.settle()
    let pages = rig.macs.map { $0.page().map(\.text) }
    XCTAssertEqual(pages[0], ["Alpha one.", "Beta two."])
    XCTAssertEqual(pages[1], pages[0]); XCTAssertEqual(pages[2], pages[0])
    for mac in rig.macs { let logged = try await mac.logged(); XCTAssertEqual(logged, "Alpha one.\n\nBeta two.") }
    let before = pages
    try await rig.settle()   // a second pass changes nothing
    XCTAssertEqual(rig.macs.map { $0.page().map(\.text) }, before)
}

func test_crashRecoversPendingTyping() async throws {
    let rig = try await SyncRig.book("Alpha.", prefix: "SyncRigCrash")
    rig.macs[0].type("Alpha.", "Alpha typed.")
    try await rig.macs[0].doc.performAutosave()   // mirrors the pending file
    try await rig.macs[0].crash()
    XCTAssertEqual(rig.macs[0].page().map(\.text), ["Alpha typed."])
}
```

If `performAutosave()` is not what mirrors the pending file, find the call the existing crash tests use (`grep -rn "pending" MaughamTests/OpLog/*Recovery*Tests.swift | head`) and use that; say which in the report.

- [ ] **Step 2: Run** `./gen.sh && ./scripts/test.sh` — expected: compile failure, `SyncRig` undefined.
- [ ] **Step 3: Implement** `SyncRig.swift` by moving the rig out of `ParagraphOrderTests` and adding the four new members above. `ParagraphOrderTests` keeps a `tearDown` that calls `closeAll()` on the rigs it made.
- [ ] **Step 4: Run** `./scripts/test.sh` — expected: `SyncRigTests` 2 passed; every `ParagraphOrderTests` test passes or expected-fails exactly as before (compare the counts with a run on the base commit).
- [ ] **Step 5: Commit** — "Test support: the sync rig, shared".

### Task 2: The page oracle

**Files:**
- Create: `MaughamTests/OpLog/Support/PageOracle.swift`
- Test: `MaughamTests/OpLog/PageOracleTests.swift`

**Interfaces:**
- Consumes: `SyncMac.page()`, `SyncRig.settle()`, `SyncMac.logged()` (Task 1).
- Produces (`@MainActor`):

```swift
struct PageOracle {
    struct Violation: Equatable, CustomStringConvertible {
        enum Kind { case leftThePage, screensDisagree, folderDisagrees }
        let kind: Kind
        let mac: String        // the device that typed it (or whose screen differs)
        let text: String       // the typed version, or "" for a disagreement
        let act: Int           // the index of the act that typed it
    }
    struct Report { var violations: [Violation]; var shownTwice: Int }

    /// `shownByNote`: the texts a Mac's notes show (RULING-73). Empty until plan 2.
    init(shownByNote: @escaping (SyncMac) -> [String] = { _ in [] })

    /// Wrap ONE writer act. Reads the Mac's page before and after `act`.
    mutating func writerAct(on mac: SyncMac, _ act: () throws -> Void) rethrows

    /// After `rig.settle()`.
    func check(_ rig: SyncRig) async throws -> Report
}
```

The rule, which the tests below pin:
- **Seen-and-replaced.** In `writerAct`, every paragraph text on the page before the act that is not on the page after it (by paragraph id: changed or gone) goes into `seenAndReplaced`. Only a writer's act adds to it; a merge never does.
- **Typed.** Every paragraph text on the page after the act that was not on it before goes into `typed` with the Mac and the act's index.
- **Check.** A typed text is accounted for when it is on the settled page, or is in `seenAndReplaced`, or is in `shownByNote` for any Mac. Otherwise it is a `.leftThePage` violation.
- **Agreement.** Every Mac's `page()` texts equal Mac 0's (`.screensDisagree` otherwise), and every Mac's `logged()` equals its screen joined by blank lines (`.folderDisagrees`).
- **Shown twice.** The number of settled-page texts that appear more often on the page than writers typed them.

- [ ] **Step 1: Write the failing tests.** Each builds `SyncRig.book("Alpha.\n\nBeta.", prefix: "PageOracle")`, wraps every `type` in `oracle.writerAct`, settles, and checks:

| Test | Script | Expected |
|---|---|---|
| `test_twoWritersInDifferentParagraphsLoseNothing` | A types in Alpha, B types in Beta, settle | `violations == []`, `shownTwice == 0` |
| `test_typingOnWhatYouSawIsNotALoss` | A types "Alpha one.", exchange, B types "Alpha one." → "Alpha two." | `[]` |
| `test_aDeleteThatSawTheWordsIsNotALoss` | A types in Beta, exchange, B deletes Beta (`type("\n\nBeta one.", "")`) | `[]`, page is `["Alpha."]` |
| `test_typingADeleterNeverSawComesBack` (RULING-68) | A types "Beta one." and flushes; B, unsynced, deletes Beta; settle | `[]`, page holds "Beta one." |
| `test_twoEditsToOneParagraphAreReported` | A: "Alpha." → "Alpha from A."; B, unsynced: "Alpha." → "Alpha from B."; both flush; settle | exactly one `.leftThePage`, whose `text` is whichever of the two is not on the page |
| `test_aPlantedLossIsReported` | A types "Alpha kept."; then the test adds `("mac-a", "Never on any page.")` to the oracle through a `#if DEBUG`-free test seam `mutating func plantTyped(_ text: String, mac: String)` | one `.leftThePage` for that text |
| `test_aNoteAccountsForAReplacedVersion` | as "two edits", with `shownByNote` returning the replaced text | `[]` |

- [ ] **Step 2: Run** `./gen.sh && ./scripts/test.sh` — expected: compile failure.
- [ ] **Step 3: Implement** `PageOracle`.
- [ ] **Step 4: Run** `./scripts/test.sh` — expected: 7 passed. `test_twoEditsToOneParagraphAreReported` passing is the first pin of today's behaviour: the oracle sees the loss RULING-70 is about.
- [ ] **Step 5: Commit** — "Test support: the page oracle (RULING-69 as a check)".

### Task 3: The generated histories

**Files:**
- Create: `MaughamTests/OpLog/ToldNotSilentPropertyTests.swift`

**Interfaces:**
- Consumes: `SyncRig`, `SyncMac`, `PageOracle` (Tasks 1, 2); `MembershipRNG` is in the Core test target and is not visible here, so declare a private `SplitMix` generator in this file with the same three-line body.
- Produces: `enum Shape: CaseIterable { case apart, sameParagraph, typingUnderASync, structure, crash }` and `func run(_ shape: Shape, histories: Int) async throws -> (violations: [PageOracle.Violation], shownTwice: Int, firstFailingSeed: UInt64?)`, used by Task 4.

Each history: a book of 6 paragraphs with unique words (`"Paragraph k of seed s."`), 2 Macs (3 for every fifth seed), 6 to 12 acts drawn by the seeded generator, then `settle()` and `check`. Every typed version carries a unique token (`"[s.act]"`) so no two typed texts are equal.

| Shape | Acts drawn from | Today |
|---|---|---|
| `apart` | type in a paragraph no other Mac has touched since the last exchange; exchange | must be 0 |
| `structure` | `apart`, plus add a paragraph, delete one this Mac's screen shows, move one, split, join; exchanges at random | must be 0 (step 2's claim) |
| `crash` | `apart`, plus autosave-then-`crash()` | must be 0 |
| `sameParagraph` | both Macs type in one paragraph, flush, then exchange | expected to fail (design Part 2) |
| `typingUnderASync` | A types and flushes; B types in the same paragraph and does NOT flush; A's lines are sent and B merges with typing pending; settle | expected to fail (design Part 2, the `PendingBuffer` rewrite) |

- [ ] **Step 1: Write the tests.** One test per shape, `histories: 40`:

```swift
func test_apart_nothingLeavesThePage() async throws {
    let r = try await run(.apart, histories: 40)
    XCTAssertEqual(r.violations, [], "first failing seed: \(String(describing: r.firstFailingSeed))")
}
// structure, crash: the same assertion.

func test_sameParagraph_isSilentToday() async throws {
    let r = try await run(.sameParagraph, histories: 40)
    XCTExpectFailure("RULING-70: two edits to one paragraph replace one silently until design Part 2 lands. "
        + "When this starts passing, delete this pin and assert == [].", strict: true)
    XCTAssertEqual(r.violations.filter { $0.kind == .leftThePage }, [])
}
// typingUnderASync: the same, its reason naming PendingBuffer.rebase.
```

For the two expected-failure shapes also assert, outside the expected failure, that no violation is `.screensDisagree` or `.folderDisagrees`: the Macs must still agree with each other.

- [ ] **Step 2: Run** `./gen.sh && ./scripts/test.sh` — expected: compile failure, then after Step 3 the results below.
- [ ] **Step 3: Implement** the generator and `run`.
- [ ] **Step 4: Run and record.** `./scripts/test.sh`. Expected: `apart`, `structure`, `crash` pass; the other two are expected failures. Write in the suite's header comment, for each shape: histories, violations, shown-twice, and the suite's wall time. If `structure` or `crash` reports a violation, stop: report the seed and the acts; do not adjust the generator to avoid it.
- [ ] **Step 5: Run the suite five times in a row** (`for i in 1 2 3 4 5; do ./scripts/test.sh || break; done` from a script file) — expected: identical counts each time.
- [ ] **Step 6: Commit** — "The page holds what was typed: generated histories, with today's two silent shapes pinned".

### Task 4: Edit Anyway, rewind and accept

**Files:**
- Modify: `MaughamTests/OpLog/ToldNotSilentPropertyTests.swift`

**Interfaces:**
- Consumes: Task 3's `run`, `Shape`; `SyncRig.reMintedCopy(of:device:)`; `Document.restoreToOp` and the suggestion calls (find the signatures the existing suites use: `grep -n "restoreToOp\|acceptSuggestion\|addAnnotation" MaughamTests/Integration/RewindReturningAcceptTests.swift MaughamTests/Integration/AcceptOverAppliedTextTests.swift | head -20`).
- Produces: three more `Shape` cases.

| Shape | Acts | Today |
|---|---|---|
| `editAnyway` | A writes the book and closes; B is `reMintedCopy`, opens, types in 1 to 3 paragraphs; A's history arrives; B merges; B types again in a paragraph it had not touched; settle | record, do not assert zero: this measures final re-review N1. Assert `screensDisagree`/`folderDisagrees` are absent, and report `leftThePage` and `shownTwice`. Pin with `XCTExpectFailure` (strict) only if `leftThePage > 0`, naming design Part 4. |
| `rewind` | `apart`, plus one Mac rewinds to an earlier op of its own and later types | must be 0 (a rewind is the writer's own act: the oracle treats the rewind as a writer act, so what it replaces was seen) |
| `accept` | `apart`, plus a suggestion added on one Mac and accepted on another after an exchange | must be 0 |

- [ ] **Step 1: Write the three tests** in the style of Task 3.
- [ ] **Step 2: Implement** the acts. A rewind and an accept are wrapped in `oracle.writerAct`.
- [ ] **Step 3: Run and record** counts in the header comment, as Task 3 Step 4. The stop rule applies to `rewind` and `accept`.
- [ ] **Step 4: Commit** — "Generated histories: Edit Anyway measured, rewind and accept clean".

### Task 5: Record and gate

**Files:**
- Modify: `docs/superpowers/specs/2026-12-04-told-not-silent-design.md` (Part 6: what was built, the measured counts, where clock skew stands)
- Modify: `docs/testing/` — the page that lists suites by purpose, if one exists (`ls docs/testing`); otherwise no doc beyond the spec.
- Modify: `Maugham/OpLog/AREA.md` — one line under "Merge / derive resolution contract" naming `ToldNotSilentPropertyTests` as the check of RULING-69. Mind the area's word ceiling (`DocBudgetTests`); shorten a neighbouring line if needed and say which.

- [ ] **Step 1: Clock skew.** Look for a seam that lets a test set a device's op-id clock (`grep -rn "ULID.generate\|clockForTesting\|nowForTesting" Packages/MaughamCore/Sources Maugham/OpLog | head`). If one exists, add a `skew` shape (one Mac's clock 10 minutes behind, `apart` acts) asserting zero, and record it. If none exists, write "no seam; not covered" in the spec. Adding a seam is a production change and is out of this plan.
- [ ] **Step 2: Update the three documents.**
- [ ] **Step 3: Gates.** `./scripts/test.sh full`, then `./scripts/test.sh core`, in the foreground. Quote both summaries in the report, with the skip count (16).
- [ ] **Step 4: Commit** — "Told-not-silent plan 1: the record".

---

## After this plan

Plan 2 (design Parts 1 and 2: Maugham's notes, two edits to one paragraph) is written against what this plan built, not before (workflow rule 11). Its first acceptance is the two strict pins from Task 3 flipping to passing.
