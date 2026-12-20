import XCTest
import MaughamCore
@testable import Maugham

/// Contracts for the `CompilerRunner` seam and its one production
/// implementation, `ClaudeCLISession`.
///
/// **No network and no real `claude` binary.** Every test injects a
/// `cliOverride` pointing at a bash fixture written to a temp directory. The
/// fixture reads stream-json lines off stdin and emits canned stream-json
/// lines back, so the session's process management, framing, parsing, timers
/// and lifetime are exercised against a real subprocess with real pipes —
/// which is the part that can break.
///
/// The fixture also records, per spawn, an invocation line and its argv, and
/// traps its own exit. Those three files are how a test observes process
/// *reuse*, spawn *arguments* and process *death* from outside.
@MainActor
final class ClaudeCLISessionTests: XCTestCase {

    // MARK: - Fixture

    /// How the fake CLI behaves once it is reading stdin.
    private enum FakeMode: String {
        /// Answer every turn immediately with a `result` event.
        case normal
        /// Answer, but precede the answer with event types the parser has
        /// never seen plus one line that is not JSON at all.
        case noisy
        /// Exit non-zero after consuming the first stdin line, on the FIRST
        /// spawn only. A second spawn behaves like `normal`.
        case dieFirst
        /// Say why on stderr, then exit non-zero — the shape of an expired
        /// login. The last line written is blank, so a test can tell "the last
        /// line" from "the last line with something on it".
        case dieWithStderr
        /// Close stdout FIRST, say why on stderr, linger, and only then exit
        /// non-zero — issue #36's race made deterministic.
        ///
        /// The session sees stdout's EOF while the child demonstrably still
        /// lives, which on a loaded machine is exactly what a lagging reap
        /// looks like. It also carries the sharper half: the *why* is written
        /// AFTER the stdout close, so a diagnostic can only report it if the
        /// session waits for the exit before reading stderr.
        case dieAfterClosingStdout
        /// Emit the partial-message events a real turn emits — captured
        /// verbatim from `claude` 2.1.222 on 2026-08-08 — and then answer.
        ///
        /// The capture is the point. A guessed fixture would have carried one
        /// delta shape; the real stream carries THREE (`thinking_delta`,
        /// `signature_delta`, `text_delta`) and only the last is the assistant's
        /// output. See `test_onlyTheAssistantsOwnTextReachesTheHandler`.
        case streaming
        /// Withhold the answer for as long as the `slow` flag file exists.
        ///
        /// Deliberately keyed on a file the TEST owns rather than on the
        /// invocation counter: a process killed mid-cancel may be terminated
        /// during its own startup, before it ever records itself, so a
        /// counter-keyed "first spawn is slow" rule makes the *respawned*
        /// process the slow one. That flaw made `test_cancelDoesNotKillTheSession`
        /// pass for the wrong reason — the next send did work, but only after
        /// waiting out the stale process.
        case slowWhileFlagged
        /// Keep TALKING for as long as the `slow` flag file exists — one
        /// `system/thinking_tokens` progress line every 100 ms, the line the
        /// real CLI emits while the model thinks (captured 2026-09-09) — and
        /// answer once the flag lifts. A session that measures liveness by
        /// silence must not kill this one; a session that measures it by wall
        /// clock did (spec §2).
        case chatterWhileFlagged
        /// Keep talking on STDERR — one line every 100 ms while the `slow` flag
        /// exists, stdout silent throughout — and answer once it lifts. A real
        /// CLI logging a retry backoff does exactly this, and a session that
        /// counted only stdout as liveness called it a stall.
        case stderrChatterWhileFlagged
        /// Emit the thinking-progress event and answer with the TIMED result
        /// line — the 2026-09-09 capture — so the session's `RunTiming` is
        /// read off a real shape.
        case timed
    }

    /// A main-actor box, so an escaping handler can record what it saw.
    /// File-local by the suite convention (`CompilerRunCommandTests` keeps its
    /// own); a shared one would be a test-support module for four lines.
    @MainActor
    private final class Box<T> {
        var value: T
        init(_ value: T) { self.value = value }
    }

    // MARK: - The captured stream

    /// **Real `stream_event` lines, captured rather than invented** — one
    /// `claude -p --include-partial-messages --model haiku` turn on
    /// 2026-08-08, copied out of the capture with only the session/uuid fields
    /// left exactly as they came.
    ///
    /// They are constants rather than a fixture file because their SHAPE is
    /// the contract `classify` reads, and a shape nobody can see in the test
    /// is a shape the next reader has to take on trust. Two facts here were
    /// not guessable and both changed the implementation: the deltas nest
    /// under `event`, and the stream carries the model's **thinking** as
    /// `thinking_delta` alongside the assistant's `text_delta` — forwarding
    /// the wrong one would have fed the orchestrator the model's private
    /// reasoning as though it were the report.
    static let capturedThinkingStart = #"{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}},"session_id":"586491a3-9c71-4c09-af23-cf920396a799","parent_tool_use_id":null,"uuid":"7d39f702-6b39-4aff-8df4-bdaf626b7537"}"#
    static let capturedThinkingDelta = #"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"THE MODELS PRIVATE REASONING","estimated_tokens":null}},"session_id":"586491a3-9c71-4c09-af23-cf920396a799","parent_tool_use_id":null,"uuid":"abf7bf18-8c9c-4627-9d53-73d28e4eabb6"}"#
    static let capturedTextStart = #"{"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}},"session_id":"586491a3-9c71-4c09-af23-cf920396a799","parent_tool_use_id":null,"uuid":"92ccc01d-23e1-44f3-bb6c-6d55180357f6"}"#
    static let capturedTextDelta = #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"hello "}},"session_id":"586491a3-9c71-4c09-af23-cf920396a799","parent_tool_use_id":null,"uuid":"e43f7a65-0886-4e0e-9e79-579bf54aa4bf"}"#
    static let capturedSecondTextDelta = #"{"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"world"}},"session_id":"586491a3-9c71-4c09-af23-cf920396a799","parent_tool_use_id":null,"uuid":"e43f7a65-0886-4e0e-9e79-579bf54aa4bg"}"#
    static let capturedTextStop = #"{"type":"stream_event","event":{"type":"content_block_stop","index":1},"session_id":"586491a3-9c71-4c09-af23-cf920396a799","parent_tool_use_id":null,"uuid":"ec36f353-60a8-408a-aef2-45fe16924d89"}"#

    /// **Captured 2026-09-09 from `claude` 2.1.266** (one `-p --include-partial-
    /// messages --model haiku --effort low` turn; session/uuid fields as they
    /// came). Two lines the 2026-08-08 capture predates: the CLI's own
    /// thinking-token progress event, and a `result` carrying `usage`,
    /// `ttft_ms` and `duration_ms`. The result line is the capture trimmed to
    /// the fields the session reads — `modelUsage`, `subagent_stats` and the
    /// rest are dropped, the key names are verbatim.
    static let capturedThinkingProgress = #"{"type":"system","subtype":"thinking_tokens","estimated_tokens":150,"estimated_tokens_delta":100,"session_id":"3c2e3e65-6fc5-43cb-9509-227661f44a82","uuid":"3dd12b93-b21a-4c94-a2e0-c027c92cf721"}"#
    static let capturedTimedResult = #"{"duration_api_ms":3632,"stop_reason":"end_turn","session_id":"3c2e3e65-6fc5-43cb-9509-227661f44a82","total_cost_usd":0.00253,"usage":{"input_tokens":431,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":227,"output_tokens_details":{"thinking_tokens":185},"service_tier":"standard"},"permission_denials":[],"terminal_reason":"completed","is_error":false,"num_turns":1,"subtype":"success","result":"FAKE RESULT","ttft_ms":2419,"type":"result","duration_ms":2887,"uuid":"6a1d1b2e-0000-4000-8000-000000000001"}"#

    private var tempDir: URL!
    /// One line per spawn of the fake CLI.
    private var counterURL: URL { tempDir.appendingPathComponent("invocations") }
    /// argv of the most recent spawn, one argument per line.
    private var argsURL: URL { tempDir.appendingPathComponent("args") }
    /// One line per fake-CLI process exit.
    private var exitsURL: URL { tempDir.appendingPathComponent("exits") }
    /// The working directory the most recent spawn was given, resolved.
    private var cwdURL: URL { tempDir.appendingPathComponent("cwd") }
    /// While this file exists, a `slowWhileFlagged` fixture withholds its answer.
    private var slowFlagURL: URL { tempDir.appendingPathComponent("be-slow") }

    override func setUp() async throws {
        try await super.setUp()
        tempDir = TestTemp.root
            .appendingPathComponent("ClaudeCLISessionTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
        tempDir = nil
        try await super.tearDown()
    }

    /// Write an executable bash script that impersonates `claude` in
    /// `--input-format stream-json --output-format stream-json` mode.
    /// `chatterInterval` is the gap between the chatter modes' lines (seconds);
    /// `maxStallSeconds` caps a flagged loop in wall seconds at any interval.
    private func makeFakeCLI(mode: FakeMode, maxStallSeconds: Int = 10,
                             chatterInterval: Double = 0.1) throws -> URL {
        let maxTicks = Int((Double(maxStallSeconds) / chatterInterval).rounded())
        let url = tempDir.appendingPathComponent("fake-claude")
        let script = """
        #!/bin/bash
        COUNTER="\(counterURL.path)"
        ARGS="\(argsURL.path)"
        EXITS="\(exitsURL.path)"
        CWD="\(cwdURL.path)"
        FLAG="\(slowFlagURL.path)"
        MODE="\(mode.rawValue)"

        trap 'echo bye >> "$EXITS"; exit 143' TERM
        trap 'echo bye >> "$EXITS"' EXIT

        echo "spawn" >> "$COUNTER"
        N=$(wc -l < "$COUNTER" | tr -d ' ')
        printf '%s\\n' "$@" > "$ARGS"
        pwd -P > "$CWD"

        if [ "$MODE" = "dieFirst" ] && [ "$N" -eq 1 ]; then
          IFS= read -r _line
          exit 3
        fi

        if [ "$MODE" = "dieWithStderr" ]; then
          IFS= read -r _line
          echo "Loading configuration" >&2
          echo "Invalid API key - Please run /login" >&2
          echo "" >&2
          exit 1
        fi

        if [ "$MODE" = "dieAfterClosingStdout" ]; then
          IFS= read -r _line
          exec 1>&-
          echo "Loading configuration" >&2
          echo "Invalid API key - Please run /login" >&2
          echo "" >&2
          sleep 0.4
          exit 1
        fi

        while IFS= read -r _line; do
          if [ "$MODE" = "slowWhileFlagged" ]; then
            # Short sleeps, not one long one: bash defers a trapped signal until
            # the running foreground command returns, so a single `sleep 10`
            # would keep the process alive ~10s past its own SIGTERM.
            waited=0
            while [ -e "$FLAG" ] && [ "$waited" -lt \(maxStallSeconds * 10) ]; do
              sleep 0.1
              waited=$((waited+1))
            done
          fi
          if [ "$MODE" = "chatterWhileFlagged" ]; then
            waited=0
            while [ -e "$FLAG" ] && [ "$waited" -lt \(maxTicks) ]; do
              printf '%s\\n' '{"type":"system","subtype":"thinking_tokens","estimated_tokens":50,"estimated_tokens_delta":50,"session_id":"fake-session","uuid":"00000000-0000-0000-0000-000000000000"}'
              sleep \(chatterInterval)
              waited=$((waited+1))
            done
          fi
          if [ "$MODE" = "stderrChatterWhileFlagged" ]; then
            waited=0
            while [ -e "$FLAG" ] && [ "$waited" -lt \(maxTicks) ]; do
              echo "retrying in 1s (attempt $waited)" >&2
              sleep \(chatterInterval)
              waited=$((waited+1))
            done
          fi
          if [ "$MODE" = "streaming" ]; then
            printf '%s\\n' '\(Self.capturedThinkingStart)'
            printf '%s\\n' '\(Self.capturedThinkingDelta)'
            printf '%s\\n' '\(Self.capturedTextStart)'
            printf '%s\\n' '\(Self.capturedTextDelta)'
            printf '%s\\n' '\(Self.capturedSecondTextDelta)'
            printf '%s\\n' '\(Self.capturedTextStop)'
          fi
          if [ "$MODE" = "noisy" ]; then
            printf '%s\\n' '{"type":"wibble","payload":7}'
            printf '%s\\n' 'this line is not JSON at all'
            printf '%s\\n' '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}'
            printf '%s\\n' '{"no_type_field":true}'
          fi
          if [ "$MODE" = "timed" ]; then
            printf '%s\\n' '\(Self.capturedThinkingProgress)'
            printf '%s\\n' '\(Self.capturedTimedResult)'
            continue
          fi
          printf '%s\\n' '{"type":"system","subtype":"init","session_id":"fake-session"}'
          printf '%s\\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"partial"}]}}'
          printf '%s\\n' '{"is_error":false,"subtype":"success","result":"FAKE RESULT","session_id":"fake-session","type":"result"}'
        done
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func makeSession(
        cli: URL?,
        model: String = "haiku",
        confinement: ClaudeCLISession.Confinement? = nil,
        isEnabled: @escaping () -> Bool = { true },
        idleTimeout: TimeInterval = 600,
        silenceTimeout: TimeInterval = 20,
        runTimeout: TimeInterval = 20,
        deathReapGrace: TimeInterval = ClaudeCLISession.defaultDeathReapGrace,
        locator: (@Sendable () -> URL?)? = nil
    ) -> ClaudeCLISession {
        ClaudeCLISession(
            model: model,
            confinement: confinement
                ?? .bridged(mcpConfigPath: tempDir.appendingPathComponent("mcp.json")),
            cliOverride: cli,
            isEnabled: isEnabled,
            idleTimeout: idleTimeout,
            silenceTimeout: silenceTimeout,
            runTimeout: runTimeout,
            deathReapGrace: deathReapGrace,
            locator: locator ?? { nil })
    }

    /// A locator whose FIRST call is held open until the test lets it go, so a
    /// test can decide which of two overlapping probes finishes first. Later
    /// calls answer immediately.
    private final class GatedLocator: @unchecked Sendable {
        private let lock = NSLock()
        private var _calls = 0
        private let firstCallGate = DispatchSemaphore(value: 0)
        private let answer: URL

        init(answer: URL) { self.answer = answer }

        var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }

        func locate() -> URL? {
            lock.lock()
            _calls += 1
            let isFirst = _calls == 1
            lock.unlock()
            // Safe to block: the locator runs in a detached task, never on the
            // main actor — which `test_cliResolutionNeverRunsOnTheMainActor`
            // is the standing proof of.
            if isFirst { firstCallGate.wait() }
            return answer
        }

        func releaseFirstCall() { firstCallGate.signal() }
    }

    /// Records what the injected locator saw, from whatever thread ran it.
    private final class LocatorProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var _calls = 0
        private var _ranOnMainThread = false
        private let answer: URL?

        init(answer: URL?) { self.answer = answer }

        var calls: Int { lock.lock(); defer { lock.unlock() }; return _calls }
        var ranOnMainThread: Bool {
            lock.lock(); defer { lock.unlock() }; return _ranOnMainThread
        }

        func locate() -> URL? {
            lock.lock()
            _calls += 1
            // A login-shell probe blocks; if it ever runs here, the whole app
            // window is frozen for its duration.
            if Thread.isMainThread { _ranOnMainThread = true }
            lock.unlock()
            return answer
        }
    }

    /// Number of lines in `url`, or 0 when it does not exist.
    private func lineCount(_ url: URL) -> Int {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
        return text.split(separator: "\n").count
    }

    /// Poll until `predicate` holds or `timeout` elapses. Used only for the
    /// fixture's own out-of-process side effects (its exit marker), never for
    /// the session's own state, which resolves through `await`.
    private func waitUntil(
        _ timeout: TimeInterval = 3,
        _ predicate: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return predicate()
    }

    // MARK: - Contracts

    /// Nothing is spawned by construction — entering the Author persona must
    /// not cost a subprocess; only the first run does (spec §3.4).
    func test_initSpawnsNothing() throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: cli)

        XCTAssertFalse(session.hasLiveProcess,
            "init must not spawn — the first send does")
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(lineCount(counterURL), 0,
            "the fake CLI must not have been invoked by init")
        _ = session
    }

    /// The point of the warm session: two runs, one process.
    func test_secondSendReusesTheProcess() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: cli)

        let first = await session.send(message: "one", systemPreamble: "preamble")
        XCTAssertEqual(first, .resultText("FAKE RESULT"))
        XCTAssertEqual(lineCount(counterURL), 1)

        let second = await session.send(message: "two", systemPreamble: nil)
        XCTAssertEqual(second, .resultText("FAKE RESULT"))
        XCTAssertEqual(lineCount(counterURL), 1,
            "the second send must reuse the warm process, not spawn a second one")

        session.shutdown()
    }

    /// A `result` event — and only a `result` event — ends the turn, and its
    /// `result` field is the text the caller gets.
    func test_resultEventResolvesTheSend() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: cli)

        let event = await session.send(message: "hello", systemPreamble: nil)

        XCTAssertEqual(event, .resultText("FAKE RESULT"))
        XCTAssertFalse(session.isRunning, "the turn is over once it resolves")
        session.shutdown()
    }

    /// The toggle is enforced at the RUNNER, not at the UI: a disabled session
    /// refuses before it spawns anything, and `shutdown` ends a live process.
    func test_toggleGovernsSpawnAndLifetime() async throws {
        let cli = try makeFakeCLI(mode: .normal)

        // Refusal happens before any spawn.
        var enabled = false
        let disabled = makeSession(cli: cli, isEnabled: { enabled })
        let refused = await disabled.send(message: "hello", systemPreamble: nil)
        XCTAssertEqual(refused, .failed(.disabledByToggle))
        XCTAssertFalse(disabled.hasLiveProcess)
        // Settle before believing the counter: a wrongly-spawned process needs
        // a moment to record itself, so an immediate read of 0 proves nothing.
        let spawnedAnyway = await waitUntil(0.5) { self.lineCount(self.counterURL) > 0 }
        XCTAssertFalse(spawnedAnyway,
            "a disabled runner must not spawn the CLI at all")

        // Enabled: it spawns, and shutdown kills the process for real.
        enabled = true
        _ = await disabled.send(message: "hello", systemPreamble: nil)
        XCTAssertTrue(disabled.hasLiveProcess)
        XCTAssertEqual(lineCount(counterURL), 1)

        disabled.shutdown()
        XCTAssertFalse(disabled.hasLiveProcess)
        let exited = await waitUntil { self.lineCount(self.exitsURL) >= 1 }
        XCTAssertTrue(exited, "shutdown must terminate the OS process, not just drop the reference")
    }

    /// No `claude` on the machine is an ordinary, reportable outcome — not a
    /// throw, not a crash.
    func test_missingCLIFailsHonestly() async throws {
        let nowhere = tempDir.appendingPathComponent("no-such-claude")
        let session = makeSession(cli: nowhere)

        let event = await session.send(message: "hello", systemPreamble: nil)

        XCTAssertEqual(event, .failed(.cliNotFound))
        XCTAssertFalse(session.hasLiveProcess)
    }

    /// A process that dies mid-turn fails that turn visibly ONCE; the next
    /// send starts a fresh session. Self-healing, no state to repair (§3.4).
    func test_sessionDeathSelfHeals() async throws {
        let cli = try makeFakeCLI(mode: .dieFirst)
        let session = makeSession(cli: cli)

        let died = await session.send(message: "one", systemPreamble: nil)
        guard case .failed(.sessionDied) = died else {
            return XCTFail("expected .sessionDied, got \(died)")
        }
        XCTAssertEqual(lineCount(counterURL), 1)

        let healed = await session.send(message: "two", systemPreamble: nil)
        XCTAssertEqual(healed, .resultText("FAKE RESULT"),
            "the next send must start a fresh session")
        XCTAssertEqual(lineCount(counterURL), 2)

        session.shutdown()
    }

    /// **A death that said why carries the why** (spec §8). The case the spec
    /// names is an expired login: without this the writer presses ⌘R and reads
    /// "the CLI exited with status 1", which is honest and names nothing they
    /// can act on. The last non-empty line is the one that carries — a CLI
    /// says what it was doing first and what went wrong last, and it often
    /// signs off with a blank line.
    func test_aDeathThatSaidWhyCarriesItsLastWord() async throws {
        let cli = try makeFakeCLI(mode: .dieWithStderr)
        let session = makeSession(cli: cli)

        let event = await session.send(message: "hello", systemPreamble: nil)

        guard case .failed(.sessionDied(let detail)) = event else {
            return XCTFail("expected .sessionDied, got \(event)")
        }
        XCTAssertTrue(detail.contains("status 1"), "got: \(detail)")
        XCTAssertTrue(detail.contains("Invalid API key - Please run /login"),
                      "the essence of stderr is missing from: \(detail)")
        XCTAssertFalse(detail.contains("Loading configuration"),
                       "one line, not a log: \(detail)")

        session.shutdown()
    }

    /// The converse: a process that went quietly gets the bare sentence and no
    /// invented cause.
    func test_aSilentDeathSaysOnlyWhatItKnows() async throws {
        let cli = try makeFakeCLI(mode: .dieFirst)
        let session = makeSession(cli: cli)

        let event = await session.send(message: "hello", systemPreamble: nil)

        XCTAssertEqual(event, .failed(.sessionDied(detail: "the CLI exited with status 3")))
        session.shutdown()
    }

    /// Issue #36's race, made deterministic and permanent: stdout's EOF and
    /// the child's exit are independent deliveries, and on a loaded machine
    /// the EOF wins — `receiveEOF` used to poll `isRunning` at that instant,
    /// give up on the status, and collapse the writer's diagnostic to "the
    /// CLI closed its output" (CI runs 31613211133, 31627910133, 31668027497).
    /// The fixture closes stdout, says why on stderr, LINGERS, then exits —
    /// so EOF always arrives with the child alive, and only a session that
    /// waits for the exit can name the status and carry the last word.
    func test_aDeathReapedLateStillCarriesItsStatusAndLastWord() async throws {
        let cli = try makeFakeCLI(mode: .dieAfterClosingStdout)
        let session = makeSession(cli: cli)

        let event = await session.send(message: "hello", systemPreamble: nil)

        guard case .failed(.sessionDied(let detail)) = event else {
            return XCTFail("expected .sessionDied, got \(event)")
        }
        XCTAssertTrue(detail.contains("status 1"), "got: \(detail)")
        XCTAssertTrue(detail.contains("Invalid API key - Please run /login"),
                      "stderr written after the stdout close is still the essence; got: \(detail)")

        session.shutdown()
    }

    /// The bounded join's other door: if the exit never arrives inside the
    /// grace, the session says today's honest sentence rather than hanging
    /// toward the run timeout. Nothing here asserts a status, because the whole
    /// point is that none was learnable in time.
    ///
    /// **A 0.1 s grace against the fixture's 0.4 s linger, and the direction of
    /// the margin is the reason for those numbers.** `sleep` is a floor, so
    /// under load the child's exit can only arrive LATER, which widens the gap;
    /// the only way this test loses is the grace task waking more than 300 ms
    /// behind its own deadline, which is also the only thing it could lose to.
    /// Shrinking the grace rather than lengthening the linger keeps the pair
    /// fast — the linger is shared with the test above, whose join completes at
    /// the exit and would pay for every millisecond of it.
    func test_aDeathWhoseReapOutlivesTheGraceFallsBackToTheHonestSentence() async throws {
        let cli = try makeFakeCLI(mode: .dieAfterClosingStdout)
        let session = makeSession(cli: cli, deathReapGrace: 0.1)

        let event = await session.send(message: "hello", systemPreamble: nil)

        XCTAssertEqual(event, .failed(.sessionDied(detail: "the CLI closed its output")))
        session.shutdown()
    }

    /// Cancelling ends the turn and leaves the runner usable. Whether it does
    /// that by killing and respawning is an implementation choice; the
    /// contract is that the next send works.
    func test_cancelDoesNotKillTheSession() async throws {
        let cli = try makeFakeCLI(mode: .slowWhileFlagged)
        try Data().write(to: slowFlagURL)
        let session = makeSession(cli: cli)

        async let inFlight = session.send(message: "slow one", systemPreamble: nil)
        let started = await waitUntil { session.isRunning }
        XCTAssertTrue(started, "the first send should be in flight")

        let cancelledAt = Date()
        session.cancelCurrentRun()
        _ = await inFlight
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 2,
            "cancel must return the turn promptly, not wait out the CLI")
        XCTAssertFalse(session.isRunning, "cancel ends the turn")

        // Let the next process answer, so this measures the runner's recovery
        // and not the fixture's stall.
        try FileManager.default.removeItem(at: slowFlagURL)

        let resumedAt = Date()
        let next = await session.send(message: "two", systemPreamble: nil)
        XCTAssertLessThan(Date().timeIntervalSince(resumedAt), 3,
            "the respawned session must answer on its own, not wait out the "
            + "process the cancel killed")
        XCTAssertEqual(next, .resultText("FAKE RESULT"),
            "the runner must still be usable after a cancel")

        session.shutdown()
    }

    /// The two budgets are the spec's numbers (§2), and the translation cast's
    /// separate 900 s constant is gone: one ceiling for every session type.
    func test_theBudgetsAreTheSpecs() {
        XCTAssertEqual(ClaudeCLISession.defaultSilenceTimeout, 180)
        XCTAssertEqual(ClaudeCLISession.defaultRunTimeout, 1_200)
    }

    /// A child that has stopped writing is what "hung" means: the silence
    /// budget ends it, and the stall says so.
    ///
    /// **Margin**: the fixture never answers at all, so the only clock this
    /// test races is its own upper bound — 6 s against a 0.4 s budget, ~15×.
    /// The gate runs seven XCTest workers in parallel (docs/testing/
    /// TROUBLESHOOTING.md, "A test fails in the parallel suite but passes
    /// alone"), and a spawn scheduled behind six other hosts is the confounder
    /// that makes a tight bound fail in-suite and pass in isolation.
    func test_silenceEndsATurnAndSaysSo() async throws {
        let cli = try makeFakeCLI(mode: .slowWhileFlagged)
        try Data().write(to: slowFlagURL)   // never lifted: the turn never lands
        let session = makeSession(cli: cli, silenceTimeout: 0.4, runTimeout: 20)

        let started = Date()
        let event = await session.send(message: "slow", systemPreamble: nil)
        let elapsed = Date().timeIntervalSince(started)

        guard case .failed(.timedOut(let stall)) = event else {
            return XCTFail("expected a stall, got \(event)")
        }
        XCTAssertEqual(stall.cause, .silence)
        XCTAssertGreaterThanOrEqual(stall.after, 0.4)
        XCTAssertLessThan(elapsed, 6,
            "the silence budget must fire well before the fixture answers \u{2014} and the "
            + "bound is loose enough that a spawn queued behind six other workers is not a "
            + "failure")
        XCTAssertFalse(session.isRunning)
        session.shutdown()
    }

    /// A child still WRITING past the old per-turn budget is not hung. The
    /// silence timer resets on every line — thinking-progress lines included,
    /// which the classifier otherwise ignores — so the turn is allowed to
    /// finish (spec §2: liveness, not wall clock).
    ///
    /// **Margin**: the fixture writes a line every 0.5 s for 11 s against a
    /// 5 s silence budget. The chatter is 2.2× the budget, so without the
    /// lines the run WOULD stall; the budget is 10× the line interval, so ten
    /// consecutive lines would have to be lost to scheduling before this
    /// stalls. The gate runs seven XCTest workers in parallel (docs/testing/
    /// TROUBLESHOOTING.md, "A test fails in the parallel suite but passes
    /// alone") and a starved child (load average 7+) can go quiet for over
    /// 1.5 s, which the old 1.5 s budget read as silence (#107).
    func test_aChildStillWritingIsNotKilled() async throws {
        let cli = try makeFakeCLI(mode: .chatterWhileFlagged, maxStallSeconds: 20, chatterInterval: 0.5)
        try Data().write(to: slowFlagURL)
        // A silence budget shorter than the chatter's total, a ceiling far off.
        let session = makeSession(cli: cli, silenceTimeout: 5, runTimeout: 30)

        let flag = slowFlagURL
        Task.detached {
            try? await Task.sleep(nanoseconds: 11_000_000_000)
            try? FileManager.default.removeItem(at: flag)
        }
        let event = await session.send(message: "chatty", systemPreamble: nil)

        XCTAssertEqual(event, .resultText("FAKE RESULT"),
            "11 s of chatter at 0.5 s a line against a 5 s silence budget must not be a stall")
        session.shutdown()
    }

    /// **Stderr is liveness too.** A CLI logging a retry backoff writes on
    /// stderr with stdout silent — the writer's read is progressing, and a
    /// watch that counted only stdout would kill it. The stderr drain, which
    /// exists to keep the pipe from wedging, therefore says the child is
    /// alive on the same discipline the stdout reader uses.
    ///
    /// **Margin**: the same ratios as `test_aChildStillWritingIsNotKilled` —
    /// a line every 0.5 s for 11 s against a 5 s budget (2.2× chatter, 10×
    /// interval) — and for the same reason: a starved child went quiet past
    /// the old 1.5 s budget on CI (#107).
    func test_stderrCountsAsLiveness() async throws {
        let cli = try makeFakeCLI(mode: .stderrChatterWhileFlagged, maxStallSeconds: 20, chatterInterval: 0.5)
        try Data().write(to: slowFlagURL)
        let session = makeSession(cli: cli, silenceTimeout: 5, runTimeout: 30)

        let flag = slowFlagURL
        Task.detached {
            try? await Task.sleep(nanoseconds: 11_000_000_000)
            try? FileManager.default.removeItem(at: flag)
        }
        let event = await session.send(message: "noisy on stderr", systemPreamble: nil)

        XCTAssertEqual(event, .resultText("FAKE RESULT"),
            "11 s of stderr at 0.5 s a line, stdout silent, must not read as a stall")
        session.shutdown()
    }

    /// The ceiling still bounds a child that never stops talking.
    ///
    /// **Margin**: the two budgets have to stay apart under load, and it is
    /// their RATIO that decides which one fires — a 1.5 s ceiling under a
    /// 10 s silence budget is 6.7×, so the ceiling wins even if the fixture's
    /// 0.1 s lines arrive a hundredfold late. Under seven parallel XCTest
    /// workers (docs/testing/TROUBLESHOOTING.md, "A test fails in the
    /// parallel suite but passes alone") the old 0.6 s / 5 s pair left only
    /// 8× and no headroom for a starved spawn; the chatter also has to get
    /// its first line out before the ceiling, which 1.5 s affords and 0.6 s
    /// barely did.
    func test_theCeilingEndsAChildThatNeverStopsTalking() async throws {
        let cli = try makeFakeCLI(mode: .chatterWhileFlagged)
        try Data().write(to: slowFlagURL)   // never lifted
        let session = makeSession(cli: cli, silenceTimeout: 10, runTimeout: 1.5)

        let event = await session.send(message: "chatty", systemPreamble: nil)

        guard case .failed(.timedOut(let stall)) = event else {
            return XCTFail("expected a stall, got \(event)")
        }
        XCTAssertEqual(stall.cause, .ceiling)
        XCTAssertGreaterThanOrEqual(stall.after, 1.5)
        XCTAssertFalse(session.isRunning)
        session.shutdown()
    }

    /// The stream interleaves `system`, `assistant` and `rate_limit_event`
    /// today and will carry types that do not exist yet. Anything that is not
    /// a `result` is skipped, including a line that is not JSON.
    func test_unknownStreamEventsAreTolerated() async throws {
        let cli = try makeFakeCLI(mode: .noisy)
        let session = makeSession(cli: cli)

        let event = await session.send(message: "hello", systemPreamble: nil)

        XCTAssertEqual(event, .resultText("FAKE RESULT"),
            "unknown event types and unparseable lines must not fail the turn")
        session.shutdown()
    }

    /// The bridge config the runner hands the CLI is the shape the spike
    /// measured — and its server key is the variant's, never a literal
    /// (tripwire 13).
    func test_mcpConfigShapeMatchesTheSpike() throws {
        let bridge = URL(fileURLWithPath: "/Applications/Maugham.app/Contents/MacOS/maugham-mcp")
        let url = try ClaudeCLISession.writeMCPConfig(
            bridgeBinary: bridge, socketPath: "/tmp/some.sock", to: tempDir)

        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let servers = try XCTUnwrap(root["mcpServers"] as? [String: Any])
        XCTAssertEqual(Array(servers.keys), [BuildVariant.current.mcpServerKey],
            "exactly the one Maugham server, keyed by the running variant")
        let entry = try XCTUnwrap(
            servers[BuildVariant.current.mcpServerKey] as? [String: Any])
        XCTAssertEqual(entry["command"] as? String, bridge.path)
        let env = try XCTUnwrap(entry["env"] as? [String: String])
        XCTAssertEqual(env["MAUGHAM_MCP_SOCKET"], "/tmp/some.sock")

        // No socket override → no env key, matching ClaudeDesktopConfig.
        let defaulted = try ClaudeCLISession.writeMCPConfig(
            bridgeBinary: bridge, socketPath: nil, to: tempDir)
        let dRoot = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: try Data(contentsOf: defaulted)) as? [String: Any])
        let dServers = try XCTUnwrap(dRoot["mcpServers"] as? [String: Any])
        let dEntry = try XCTUnwrap(
            dServers[BuildVariant.current.mcpServerKey] as? [String: Any])
        XCTAssertNil(dEntry["env"],
            "the default socket wants no env override")
    }

    /// **Writing a config sweeps yesterday's out of the same directory.**
    ///
    /// Every session's config is removed by the orchestrator that made it, on
    /// `shutdown()`/`detach()` — and that is the only path. A `claude` that
    /// crashed, an orchestrator released without a shutdown, an app macOS
    /// killed: each leaves a file nothing will ever reclaim. Denver's temp root
    /// held 235 of them by 2026-09-06.
    ///
    /// A day's floor is the load-bearing half. A warm compiler session lives as
    /// long as the writer keeps typing, and seven gate workers share this
    /// directory, so a sweep short enough to reach a live peer's config would
    /// delete the file a running `claude -p` was spawned against — a worse
    /// defect than the leak.
    func test_writingAConfigSweepsYesterdaysOutOfTheSameDirectory() throws {
        let bridge = URL(fileURLWithPath: "/Applications/Maugham.app/Contents/MacOS/maugham-mcp")
        let fm = FileManager.default
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let stale = tempDir.appendingPathComponent("compiler-mcp-\(UUID().uuidString).json")
        try Data("{}".utf8).write(to: stale, options: .atomic)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-48 * 3600)],
                             ofItemAtPath: stale.path)

        let live = tempDir.appendingPathComponent("compiler-mcp-\(UUID().uuidString).json")
        try Data("{}".utf8).write(to: live, options: .atomic)

        let foreign = tempDir.appendingPathComponent("not-ours.json")
        try Data("{}".utf8).write(to: foreign, options: .atomic)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-500 * 3600)],
                             ofItemAtPath: foreign.path)

        let written = try ClaudeCLISession.writeMCPConfig(
            bridgeBinary: bridge, socketPath: "/tmp/some.sock", to: tempDir)

        XCTAssertFalse(fm.fileExists(atPath: stale.path),
            "a config orphaned a day ago is the only thing that can be here")
        XCTAssertTrue(fm.fileExists(atPath: live.path),
            "a config written an instant ago belongs to a session that is running")
        XCTAssertTrue(fm.fileExists(atPath: foreign.path),
            "the sweep is bounded by name — another tool's temp file is not ours "
            + "however old it is")
        XCTAssertTrue(fm.fileExists(atPath: written.path),
            "…and the config just written is obviously kept")
    }

    /// Locating the CLI must not run on the main actor. The fallback shells out
    /// to a login shell that sources the writer's profile — on a real machine
    /// that is hundreds of milliseconds to seconds of frozen window, and it
    /// would be paid again on every respawn.
    func test_cliResolutionNeverRunsOnTheMainActor() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let probe = LocatorProbe(answer: cli)
        let session = makeSession(cli: nil, locator: { probe.locate() })

        let event = await session.send(message: "hello", systemPreamble: nil)

        XCTAssertEqual(event, .resultText("FAKE RESULT"),
            "the probe path must still produce a working session")
        XCTAssertGreaterThan(probe.calls, 0, "the locator should have been consulted")
        XCTAssertFalse(probe.ranOnMainThread,
            "the CLI probe blocks; running it on the main actor freezes the app")

        session.shutdown()
    }

    /// The answer is kept for the session. Death, cancel, timeout and a toggle
    /// cycle all respawn, and none of them should re-pay for a login shell.
    func test_cliResolutionIsCachedAcrossRespawns() async throws {
        let cli = try makeFakeCLI(mode: .dieFirst)
        let probe = LocatorProbe(answer: cli)
        let session = makeSession(cli: nil, locator: { probe.locate() })

        // First send dies mid-turn, so the second one respawns.
        let died = await session.send(message: "one", systemPreamble: nil)
        guard case .failed(.sessionDied) = died else {
            return XCTFail("expected .sessionDied, got \(died)")
        }
        let healed = await session.send(message: "two", systemPreamble: nil)
        XCTAssertEqual(healed, .resultText("FAKE RESULT"))
        XCTAssertEqual(lineCount(counterURL), 2, "the second send must have respawned")

        XCTAssertEqual(probe.calls, 1,
            "the resolved CLI must be reused by the respawn, not probed again")

        session.shutdown()
    }

    /// A superseded turn must not clear the claim of the turn that replaced it.
    ///
    /// The chain: turn A suspends on a cold CLI probe; a cancel lands; turn B
    /// retries, wins its own probe, spawns and is genuinely running; only then
    /// does A's stale probe come back. If A resets `isRunning` on its way out
    /// without checking it still owns the turn, it clears B's claim — and the
    /// next `cancelCurrentRun`, aimed at B's real process, silently does
    /// nothing. The writer would press cancel on a live run and watch it keep
    /// going until the run timeout.
    func test_aSupersededTurnCannotDisarmCancelForTheLiveOne() async throws {
        let cli = try makeFakeCLI(mode: .slowWhileFlagged)
        try Data().write(to: slowFlagURL)   // keeps turn B in flight
        let locator = GatedLocator(answer: cli)
        let session = makeSession(cli: nil, locator: { locator.locate() })

        // Turn A: suspended inside its probe, claim taken, no continuation yet.
        async let turnA = session.send(message: "A", systemPreamble: nil)
        let aProbing = await waitUntil { locator.calls >= 1 }
        XCTAssertTrue(aProbing, "turn A should be inside the probe")
        XCTAssertTrue(session.isRunning)

        // Cancel A while it is still resolving, then start turn B.
        session.cancelCurrentRun()
        async let turnB = session.send(message: "B", systemPreamble: nil)
        let bRunning = await waitUntil { session.hasLiveProcess && session.isRunning }
        XCTAssertTrue(bRunning, "turn B should have spawned and be in flight")

        // Now let A's stale probe come back.
        locator.releaseFirstCall()
        let aEvent = await turnA
        guard case .failed = aEvent else {
            return XCTFail("the superseded turn must fail, got \(aEvent)")
        }

        XCTAssertTrue(session.isRunning,
            "the superseded turn must not clear the live turn's claim")

        // The real proof: a cancel aimed at B must actually reach B.
        session.cancelCurrentRun()
        let bEvent = await turnB
        guard case .failed(.sessionDied(let detail)) = bEvent, detail == "cancelled" else {
            return XCTFail("cancel must reach the live turn, got \(bEvent)")
        }
        XCTAssertFalse(session.isRunning)
        XCTAssertFalse(session.hasLiveProcess)
    }

    /// Resolving the CLI suspends, which opens a window that did not exist when
    /// resolution was synchronous: a `shutdown` can land while a send is
    /// off-main. It must not come back and spawn a process moments after the
    /// session was told to stop.
    func test_shutdownDuringCLIResolutionNeverSpawns() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: nil, locator: {
            Thread.sleep(forTimeInterval: 0.3)   // a login shell, in miniature
            return cli
        })

        async let pending = session.send(message: "hello", systemPreamble: nil)
        let claimed = await waitUntil { session.isRunning }
        XCTAssertTrue(claimed, "the turn should be claimed before resolution finishes")
        XCTAssertFalse(session.hasLiveProcess, "nothing is spawned until the CLI resolves")

        session.shutdown()
        let event = await pending

        guard case .failed = event else {
            return XCTFail("a send interrupted by shutdown must fail, got \(event)")
        }
        XCTAssertFalse(session.hasLiveProcess)
        let spawned = await waitUntil(0.6) { self.lineCount(self.counterURL) > 0 }
        XCTAssertFalse(spawned,
            "a session shut down mid-resolution must never spawn the CLI")
    }

    /// The same window, seen from the other side: the second send must be
    /// refused rather than spawning over the first, even though the first has
    /// not stored its continuation yet.
    func test_aSecondSendDuringCLIResolutionIsRefused() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: nil, locator: {
            Thread.sleep(forTimeInterval: 0.3)
            return cli
        })

        async let firstRun = session.send(message: "one", systemPreamble: nil)
        let claimed = await waitUntil { session.isRunning }
        XCTAssertTrue(claimed)

        let second = await session.send(message: "two", systemPreamble: nil)
        guard case .failed(.sessionDied(let detail)) = second else {
            return XCTFail("expected a refusal, got \(second)")
        }
        XCTAssertTrue(detail.contains("already in flight"), "got detail: \(detail)")

        let firstEvent = await firstRun
        XCTAssertEqual(firstEvent, .resultText("FAKE RESULT"),
            "the first turn must be unharmed by the refusal")
        XCTAssertEqual(lineCount(counterURL), 1, "exactly one process")

        session.shutdown()
    }

    /// The retired-process guard: a callback carrying a dead spawn's generation
    /// must not resolve the turn that replaced it. Without it a kill-and-respawn
    /// lets the corpse answer for the live run — the writer would see the
    /// cancelled turn's diagnostics attributed to the new one.
    func test_aRetiredProcessCannotResolveTheLiveTurn() async throws {
        let cli = try makeFakeCLI(mode: .slowWhileFlagged)
        try Data().write(to: slowFlagURL)
        let session = makeSession(cli: cli)

        // A first process, alive and mid-turn: capture the generation its
        // reader callbacks carry.
        async let first = session.send(message: "first", systemPreamble: nil)
        let firstStarted = await waitUntil { session.isRunning }
        XCTAssertTrue(firstStarted, "the first turn should be in flight")
        let retiredGeneration = session.sessionEpoch

        // Kill it, then start a turn that stays in flight on a fresh process.
        session.cancelCurrentRun()
        _ = await first
        async let live = session.send(message: "second", systemPreamble: nil)
        let inFlight = await waitUntil { session.isRunning }
        XCTAssertTrue(inFlight, "the second turn should be in flight")
        XCTAssertNotEqual(session.sessionEpoch, retiredGeneration,
            "the respawn must have moved the generation on")

        // The corpse speaks.
        session.deliverAsIfFromProcess(
            line: #"{"type":"result","result":"STALE ANSWER FROM THE DEAD PROCESS"}"#,
            generation: retiredGeneration)

        XCTAssertTrue(session.isRunning,
            "a retired process's result must not end the live turn")

        // The live process answers for itself.
        try FileManager.default.removeItem(at: slowFlagURL)
        let event = await live
        XCTAssertEqual(event, .resultText("FAKE RESULT"),
            "the live turn must resolve with its OWN process's result")

        session.shutdown()
    }

    /// The invocation is the one the spike measured, and the system preamble
    /// rides on `--system-prompt` — REPLACING the coding-agent prompt rather
    /// than appending to it (verified 2026-09-09 on `claude` 2.1.266) — rather
    /// than being smuggled into the first user message.
    ///
    /// **`--tools ""` is the membrane's other half and the reason this test is
    /// not cosmetic.** `--allowedTools` removes nothing — it pre-approves the
    /// tools it names so they skip the permission prompt, and Claude Code's
    /// built-in Read/Glob/Grep do not prompt inside the working directory, so
    /// the enumerated MCP list alone leaves the spawned model able to read any
    /// file on the machine. Verified live against `claude` 2.1.222 on
    /// 2026-08-05, both directions: the same invocation returned a scratch
    /// file's contents without the flag and answered "CANNOT" with it, and a
    /// composed `--tools "" --mcp-config --allowedTools` turn still reached
    /// `mcp__maugham__list_projects`. The empty value is the whole point of the
    /// flag, which is why the argv is parsed here without dropping blanks.
    func test_spawnArgumentsMatchTheSpike() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: cli)

        _ = await session.send(message: "hello", systemPreamble: "BE TERSE")

        // `components`, not `split`: `split` discards empty subsequences, which
        // is exactly the argument this test exists to see. The fixture writes a
        // trailing newline, so one empty element at the end is the printf's,
        // not an argument's.
        var argv = try String(contentsOf: argsURL, encoding: .utf8)
            .components(separatedBy: "\n")
        if argv.last?.isEmpty == true { argv.removeLast() }

        for flag in ["-p", "--verbose", "--strict-mcp-config"] {
            XCTAssertTrue(argv.contains(flag), "missing \(flag) in \(argv)")
        }
        func value(after flag: String) -> String? {
            guard let i = argv.firstIndex(of: flag), i + 1 < argv.count else { return nil }
            return argv[i + 1]
        }
        XCTAssertEqual(value(after: "--input-format"), "stream-json")
        XCTAssertEqual(value(after: "--output-format"), "stream-json")
        XCTAssertEqual(value(after: "--model"), "haiku")
        XCTAssertEqual(value(after: "--mcp-config"),
                       tempDir.appendingPathComponent("mcp.json").path)
        // **The session is the reader's own** (spec 2026-09-09 §3). Verified
        // live on claude 2.1.266: `--setting-sources ""` keeps OAuth and drops
        // every hook, plugin, CLAUDE.md and the writer's global effort;
        // `--system-prompt` REPLACES the coding-agent prompt rather than
        // appending to it; `--effort` is explicit so ignoring the settings
        // files does not fall back to the CLI's own default.
        XCTAssertEqual(value(after: "--setting-sources"), "",
                       "no settings file may reach the reader's session")
        XCTAssertEqual(value(after: "--system-prompt"), "BE TERSE",
                       "the preamble is the WHOLE system prompt")
        XCTAssertFalse(argv.contains("--append-system-prompt"),
                       "appending keeps the coding-agent prompt in front of the reader")
        XCTAssertFalse(argv.contains("--bare"),
                       "--bare never reads OAuth and would log the writer out")
        XCTAssertEqual(value(after: "--effort"), "high",
                       "this milestone pins every session on the effort the writer's runs already inherited")
        XCTAssertEqual(value(after: "--allowedTools"),
                       CompilerAllowlist.cliArguments()[1],
                       "the allowlist is Task 4's, passed through whole")
        XCTAssertEqual(value(after: "--tools"), "",
                       "--allowedTools only pre-approves; --tools \"\" is what "
                       + "removes the built-in Read/Glob/Grep")

        // The subprocess must not stand in the writer's project: the built-ins
        // are gone, and its cwd is a directory with nothing of theirs in it.
        let cwd = try String(contentsOf: cwdURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(
            URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path,
            tempDir.appendingPathComponent("mcp.json")
                .deletingLastPathComponent().resolvingSymlinksInPath().path,
            "the session runs in its own config directory, never an inherited cwd")

        session.shutdown()
    }

    /// Additive to `test_spawnArgumentsMatchTheSpike` on that test's own rule
    /// (`:840` below, "additive rather than folded in"): Exhaustive's own
    /// model name (`CompilerModelChoice.exhaustive.claudeModel == "fable"`,
    /// editorial letter P1, Task 8) reaches the spawned argv exactly as any
    /// other model literal does — proving the confinement membrane makes no
    /// exception for the fourth depth.
    func test_exhaustiveModelSpawnsWithFable() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: cli, model: "fable")

        _ = await session.send(message: "hello", systemPreamble: nil)

        let argv = try String(contentsOf: argsURL, encoding: .utf8)
            .components(separatedBy: "\n")
        func value(after flag: String) -> String? {
            guard let i = argv.firstIndex(of: flag), i + 1 < argv.count else { return nil }
            return argv[i + 1]
        }
        XCTAssertEqual(value(after: "--model"), "fable")

        session.shutdown()
    }

    /// **Scribe's twin of `test_spawnArgumentsMatchTheSpike`** (handwritten
    /// pages plan 2, S7): a session that keeps no transcript spawns with
    /// `--no-session-persistence`, so the CLI saves no copy of the writer's
    /// notebook pages under `~/.claude/projects/`. Every other argument is the
    /// bridged session's own, in its order; a session that says nothing keeps
    /// the argv the spike pinned, without the flag.
    /// Disable experiment: emit the flag for `.kept` too and the last
    /// assertion fails; drop it for `.notKept` and the first does.
    func test_aSessionThatKeepsNoTranscriptSpawnsWithNoSessionPersistence() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let config = tempDir.appendingPathComponent("mcp.json")
        let session = ClaudeCLISession(
            model: "haiku", confinement: .bridged(mcpConfigPath: config),
            transcript: .notKept, cliOverride: cli, isEnabled: { true },
            silenceTimeout: 20, runTimeout: 20, locator: { nil })

        _ = await session.send(message: "hello", systemPreamble: "BE TERSE")

        var argv = try String(contentsOf: argsURL, encoding: .utf8)
            .components(separatedBy: "\n")
        if argv.last?.isEmpty == true { argv.removeLast() }
        XCTAssertEqual(argv.filter { $0 == "--no-session-persistence" }.count, 1,
                       "Scribe's session must keep no transcript: \(argv)")
        var kept = ClaudeCLISession.arguments(
            model: "haiku", effort: .high, confinement: .bridged(mcpConfigPath: config),
            preamble: "BE TERSE")
        XCTAssertFalse(kept.contains("--no-session-persistence"),
                       "every other session's arguments are unchanged")
        argv.removeAll { $0 == "--no-session-persistence" }
        kept.removeAll { $0 == "--no-session-persistence" }
        XCTAssertEqual(argv, kept, "the flag is the only difference")

        session.shutdown()
    }

    /// **The sealed membrane, pinned the way the bridged one is** (translation
    /// pipeline spec §11): a reader, a collator or a gloss is blind by
    /// construction — no bridge config, no allowlist, built-ins emptied.
    func test_aSealedSessionSpawnsWithNoBridgeAndNoAllowlist() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: cli, confinement: .sealed)

        _ = await session.send(message: "hello", systemPreamble: "BE TERSE")

        var argv = try String(contentsOf: argsURL, encoding: .utf8)
            .components(separatedBy: "\n")
        if argv.last?.isEmpty == true { argv.removeLast() }

        for flag in ["-p", "--verbose", "--strict-mcp-config"] {
            XCTAssertTrue(argv.contains(flag), "missing \(flag) in \(argv)")
        }
        XCTAssertFalse(argv.contains("--mcp-config"),
                       "a sealed session must not be handed Maugham's bridge: \(argv)")
        XCTAssertFalse(argv.contains("--allowedTools"),
                       "there is nothing to pre-approve in a sealed session: \(argv)")
        func value(after flag: String) -> String? {
            guard let i = argv.firstIndex(of: flag), i + 1 < argv.count else { return nil }
            return argv[i + 1]
        }
        XCTAssertEqual(value(after: "--tools"), "",
                       "--tools \"\" is what removes Read/Glob/Grep")
        // A sealed session is the reader's own too (spec 2026-09-09 §3): the
        // preamble IS its system prompt, and no settings file reaches it.
        XCTAssertEqual(value(after: "--system-prompt"), "BE TERSE")
        XCTAssertEqual(value(after: "--setting-sources"), "")
        XCTAssertFalse(argv.contains("--append-system-prompt"))

        let cwd = try String(contentsOf: cwdURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(
            URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path,
            ClaudeCLISession.sessionConfigDirectory.resolvingSymlinksInPath().path,
            "a sealed process stands in the session config directory, never the "
            + "writer's project")
        session.shutdown()
    }

    /// The pure half — no subprocess — so the difference between the two
    /// confinements is readable in one assertion each.
    func test_argumentsDifferBetweenBridgedAndSealedExactlyWhereTheMembraneSaysTheyDo() {
        let config = URL(fileURLWithPath: "/tmp/x/mcp.json")
        let bridged = ClaudeCLISession.arguments(
            model: "haiku", effort: .high,
            confinement: .bridged(mcpConfigPath: config), preamble: nil)
        let sealed = ClaudeCLISession.arguments(
            model: "haiku", effort: .high, confinement: .sealed, preamble: nil)

        XCTAssertTrue(bridged.contains("--mcp-config"))
        XCTAssertTrue(bridged.contains("--allowedTools"))
        XCTAssertFalse(sealed.contains("--mcp-config"))
        XCTAssertFalse(sealed.contains("--allowedTools"))
        for args in [bridged, sealed] {
            XCTAssertTrue(args.contains("--strict-mcp-config"))
            XCTAssertTrue(args.contains("--include-partial-messages"))
            let toolsIndex = try? XCTUnwrap(args.firstIndex(of: "--tools"))
            XCTAssertEqual(toolsIndex.map { args[$0 + 1] }, "")
        }
        XCTAssertEqual(ClaudeCLISession.Confinement.sealed.workingDirectory,
                       ClaudeCLISession.sessionConfigDirectory)
        XCTAssertEqual(
            ClaudeCLISession.Confinement.bridged(mcpConfigPath: config).workingDirectory,
            config.deletingLastPathComponent())
    }

    /// The effort levels are the CLI's five, spelled as it accepts them — an
    /// unknown value is ignored by `claude` with a warning, which is a silent
    /// fallback to its default.
    func test_effortLevelsAreTheCLIsFive() {
        XCTAssertEqual(ClaudeCLISession.Effort.allCases.map(\.rawValue),
                       ["low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ClaudeCLISession.defaultEffort, .high)
    }

    /// A caller with no preamble still gets a system prompt of Maugham's, so
    /// the coding-agent prompt can never come back through a nil.
    func test_aNilPreambleStillReplacesTheSystemPrompt() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: cli)
        _ = await session.send(message: "hello", systemPreamble: nil)
        var argv = try String(contentsOf: argsURL, encoding: .utf8)
            .components(separatedBy: "\n")
        if argv.last?.isEmpty == true { argv.removeLast() }
        guard let i = argv.firstIndex(of: "--system-prompt"), i + 1 < argv.count else {
            return XCTFail("--system-prompt missing from \(argv)")
        }
        XCTAssertEqual(argv[i + 1], ClaudeCLISession.defaultSystemPrompt)
        session.shutdown()
    }

    // MARK: - Streaming (Task 4)

    /// The stream has to be **asked for**. Without the flag the CLI batches the
    /// whole turn into its `result` and nothing arrives mid-turn — the sections
    /// would still render, all at once, at the end.
    ///
    /// Additive to `test_spawnArgumentsMatchTheSpike` rather than folded into
    /// it: that test is the membrane's standing proof and stays exactly as it
    /// was.
    func test_theSessionAsksForPartialMessages() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: cli)

        _ = await session.send(message: "hello", systemPreamble: nil)

        let argv = try String(contentsOf: argsURL, encoding: .utf8)
            .components(separatedBy: "\n")
        XCTAssertTrue(argv.contains("--include-partial-messages"),
            "without the flag there is no stream to render: \(argv)")

        session.shutdown()
    }

    /// **The captured shape, read by the classifier** — the same four lines the
    /// real CLI wrote, classified without a subprocess.
    ///
    /// The `thinking_delta` assertion is the one that earns this test. Both
    /// delta kinds arrive as `content_block_delta` and differ only in
    /// `delta.type`, so a classifier keyed one level too high would forward the
    /// model's reasoning as report text — and every existing test would still
    /// be green, because none of them looks at a delta at all.
    func test_classifyReadsTheCapturedDeltaShape() {
        XCTAssertEqual(
            ClaudeCLISession.classify(line: Self.capturedTextDelta),
            .partialText("hello "),
            "the assistant's own text is what streams")
        XCTAssertEqual(
            ClaudeCLISession.classify(line: Self.capturedThinkingDelta), .ignore,
            "a thinking_delta is the model reasoning, not the report")
        XCTAssertEqual(
            ClaudeCLISession.classify(line: Self.capturedTextStart), .ignore,
            "a block opening carries no text yet")
        XCTAssertEqual(
            ClaudeCLISession.classify(line: Self.capturedTextStop), .ignore)
    }

    /// End to end through a real subprocess: the deltas reach the handler, in
    /// order, and the turn still resolves with its `result` exactly as before.
    func test_onlyTheAssistantsOwnTextReachesTheHandler() async throws {
        let cli = try makeFakeCLI(mode: .streaming)
        let session = makeSession(cli: cli)
        let chunks = Box<[String]>([])
        session.setPartialHandler { chunks.value.append($0) }

        let event = await session.send(message: "hello", systemPreamble: nil)

        XCTAssertEqual(event, .resultText("FAKE RESULT"),
            "streaming must not disturb how a turn ends")
        XCTAssertEqual(chunks.value, ["hello ", "world"],
            "the deltas arrive whole and in order")
        XCTAssertFalse(chunks.value.contains { $0.contains("PRIVATE REASONING") },
            "the model's thinking must never be forwarded as report text")

        session.shutdown()
    }

    /// **The stale-delta guard, planted** — tripwire-shaped, and the reason
    /// this path rides the same `receive` the result does.
    ///
    /// A cancelled process can have deltas already enqueued on the main actor
    /// when its replacement spawns. Delivered without the generation check they
    /// would be appended to the LIVE run's accumulator, and the orchestrator
    /// would splice a dead turn's half-sentence into a living report — with
    /// nothing red anywhere, because the run it corrupts still resolves
    /// normally.
    func test_aRetiredProcessesDeltasNeverReachTheHandler() async throws {
        let cli = try makeFakeCLI(mode: .slowWhileFlagged)
        try Data().write(to: slowFlagURL)
        let session = makeSession(cli: cli)
        let chunks = Box<[String]>([])
        session.setPartialHandler { chunks.value.append($0) }

        async let first = session.send(message: "first", systemPreamble: nil)
        let firstStarted = await waitUntil { session.isRunning }
        XCTAssertTrue(firstStarted, "the first turn should be in flight")
        let retiredGeneration = session.sessionEpoch

        session.cancelCurrentRun()
        _ = await first
        async let live = session.send(message: "second", systemPreamble: nil)
        let liveStarted = await waitUntil { session.isRunning }
        XCTAssertTrue(liveStarted, "the second turn should be in flight")
        XCTAssertNotEqual(session.sessionEpoch, retiredGeneration)

        // The corpse streams.
        session.deliverAsIfFromProcess(
            line: Self.capturedTextDelta, generation: retiredGeneration)

        XCTAssertEqual(chunks.value, [],
            "a retired process's delta must not reach the live run's reader")

        try FileManager.default.removeItem(at: slowFlagURL)
        _ = await live
        session.shutdown()
    }

    /// A delta arriving with no turn in flight is dropped too — the same guard
    /// `receive` already applies to a `result`, restated for the path that now
    /// shares it. Without a run there is no accumulator for a chunk to belong
    /// to, and the next run's would start with someone else's words in it.
    func test_aDeltaWithNoTurnInFlightIsDropped() async throws {
        let cli = try makeFakeCLI(mode: .normal)
        let session = makeSession(cli: cli)
        let chunks = Box<[String]>([])
        session.setPartialHandler { chunks.value.append($0) }

        _ = await session.send(message: "hello", systemPreamble: nil)
        chunks.value = []

        session.deliverAsIfFromProcess(
            line: Self.capturedTextDelta, generation: session.sessionEpoch)

        XCTAssertEqual(chunks.value, [], "no turn is in flight to stream into")
        session.shutdown()
    }

    // MARK: - The run knows how long it took (spec 2026-09-09 §5)

    func test_theThinkingProgressEventIsClassifiedAsProgress() {
        XCTAssertEqual(
            ClaudeCLISession.classify(line: Self.capturedThinkingProgress),
            .thinkingProgress(estimatedTokens: 150))
    }

    func test_theResultLineYieldsItsFacts() throws {
        let facts = try XCTUnwrap(ClaudeCLISession.resultFacts(fromLine: Self.capturedTimedResult))
        XCTAssertEqual(facts.apiDuration ?? 0, 3.632, accuracy: 0.0005)
        XCTAssertEqual(facts.turns, 1)
        XCTAssertEqual(facts.outputTokens, 227)
        XCTAssertEqual(facts.thinkingTokens, 185)
        XCTAssertEqual(facts.costUSD ?? 0, 0.00253, accuracy: 0.000001)
    }

    func test_aTurnRecordsItsTimingAndReportsProgress() async throws {
        let cli = try makeFakeCLI(mode: .timed)
        let session = makeSession(cli: cli, model: "haiku")
        let progress = Box<[RunProgress]>([])
        session.setProgressHandler { progress.value.append($0) }

        XCTAssertNil(session.lastTurnTiming, "nothing has run")
        let event = await session.send(message: "hello", systemPreamble: nil)

        XCTAssertEqual(event, .resultText("FAKE RESULT"))
        let timing = try XCTUnwrap(session.lastTurnTiming)
        XCTAssertGreaterThan(timing.elapsed, 0)
        XCTAssertNotNil(timing.firstLineAfter)
        XCTAssertEqual(timing.thinkingTokens, 185)
        XCTAssertEqual(timing.outputTokens, 227)
        XCTAssertEqual(timing.turns, 1)
        XCTAssertEqual(timing.model, "haiku")
        XCTAssertEqual(timing.effort, "high")
        XCTAssertEqual(progress.value.map(\.thinkingTokens), [150],
            "the CLI's own estimate reaches the handler as it arrives")
        session.shutdown()
    }
}
