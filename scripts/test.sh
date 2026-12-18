#!/bin/bash
# test.sh — one command for the test loops everyone retypes.
#
#   ./scripts/test.sh          # fast: core package + Mac scheme minus the three slow suites
#   ./scripts/test.sh full     # core package + full Mac scheme + ToldNotSilentPropertyTests alone (pre-merge/tag gate)
#   ./scripts/test.sh phone    # the iOS simulator run (slow; CI runs it on every push)
#   ./scripts/test.sh core     # MaughamCore's package tests alone, behind the same lock
#   (each gate first deletes old logs in $TMPDIR: all but the 5 newest `full` result bundles and the 10 newest core logs)
#   ./scripts/test.sh only Foo Bar   # just those MaughamTests classes, behind the same lock
#                                    # (a name containing / passes through: MaughamTests/Foo/test_bar)
#
# Every Mac/phone mode regenerates Maugham.xcodeproj first when it is stale: project.yml
# newer than the pbxproj, the set of .swift files (tracked or not yet added) differs from
# the one recorded in Maugham.xcodeproj/.maugham-fileset, that record is missing, or
# the project is. A bad mode, or `only` with no class, exits 64 before the lock or
# the guard. MAUGHAM_TEST_DRY_RUN=1 (exactly 1) prints the test commands instead of
# running them (the guard still runs; it is what the self-test exercises).
#
# A CORE WORKER CAN DIE SILENTLY, AND THE CORE LEG RE-RUNS IT ONCE (2026-10-28).
# `swift test --parallel` runs each Core test in its own fresh `xctest`
# process. macOS SIGKILLs a fresh worker at its first NSFileCoordinator claim
# when RunningBoard still lists its recycled pid as a suspended extension; the
# backlog of such stale records grows with uptime. SwiftPM then prints only
# that test's `Test Case '…' started.` and exits 1. When those silent deaths
# are the ONLY failures (scripts/lib/core-deaths.sh decides; at most 20), the
# leg names them and re-runs just them, once, in one process; it passes only
# if they pass. Any assertion or crash fails as before. A rarer cause of the
# same line is an `xcodebuild test` starting elsewhere, which kills processes
# named `xctest`; `core` takes the gate lock so this script's own gates never
# overlap it. docs/testing/TROUBLESHOOTING.md, "A Core test dies with only …".
#
# fast skips exactly one thing, documented in docs/testing/TROUBLESHOOTING.md
# ("The suite is slow while iterating"):
#   - the CanvasViewMounting* family (Surface/Editing/Region — three subclasses
#     of CanvasViewMountingCase): ~70 s of per-test window mounts; NOT optional
#     before merge/tag, which is why full includes it. Skipping the base class
#     name does nothing — XCTest schedules the concrete subclasses.
#
# full ends by running ToldNotSilentPropertyTests ALONE, as `only` runs it
# (MAUGHAM_ONLY_RUN=1, behind the same lock): its time budget, 15.6 s of CPU
# and 24 s of wall clock, is asserted only there. Inside the parallel scheme
# run it prints its figures and asserts nothing (a shared worker's CPU time
# bills other classes and contention; it flipped red once at 16.51 s for a
# class that takes 8.67 s alone). So the budget is enforced before every
# merge and tag, under the conditions it names.
#
# full also fails when more tests SKIP than scripts/skip-baseline.txt names (one
# test per line; the count is the ceiling). A rise names the new skips; a fall
# passes and names the stale lines to delete. Local-only: CI set turns it off.
# docs/testing/TROUBLESHOOTING.md, "The full gate fails on the skip count".
#
# full skips NOTHING. The old MCPServerLifecycleTests skip was retired
# 2026-08-08: those three wall-clock MCP tests failed only under a saturated
# single-process serial suite, and per-class parallel workers removed the
# trigger — burn-in evidence in docs/superpowers/notes/2026-07-29-mcp-clock-
# dependent-tests.md's resolution section. If they ever flake again, check for
# OTHER sessions' xcodebuild first (docs/testing/TROUBLESHOOTING.md, "A test
# fails in the parallel suite but passes alone").
#
# The Mac scheme runs its test classes in parallel worker processes
# (parallelizable: true in project.yml, 2026-08-08): full suite 7.6 min →
# 2.75 min on the first parallel run, → ~90s after the canvas-mounting class
# split. MaughamCore's 465 package tests are hosted by no scheme, so both
# modes run them explicitly via swift test (~6 s).
#
# THE GATE IS HEADLESS (2026-08-27). Every worker is an `.accessory` app
# (`TestHost`, no Dock tile, no ⌘-tab entry) and every mounted-view test
# builds its window through `TestWindow` (MaughamTests/TestSupport) — real,
# on screen for SwiftUI's purposes, drawn at alpha 0 and deaf to the mouse.
# Nothing here should be visible while it runs, and nothing takes your
# keyboard: the host never activates itself unless the run opts in with
# MAUGHAM_ALLOW_ACTIVATION=1 (CI does; the runner has nobody to interrupt).
# Measured 2026-08-27: the click-driving suites (TreeTravelTests) land their
# clicks on the inactive accessory host anyway, so a plain local gate runs
# them too; they skip BY NAME only where the click measurably fails (a locked
# screen). To force activation here regardless:
#
#   TEST_RUNNER_MAUGHAM_ALLOW_ACTIVATION=1 ./scripts/test.sh full

set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-fast}"

# ---- arguments, validated before anything is locked or generated -------------
# A typo must cost nothing: no queueing behind the lock, no regeneration.
case "$MODE" in
  fast|full|phone|core) ;;
  only)
    if [[ $# -lt 2 ]]; then
      echo "usage: $0 only <Class>…" >&2
      exit 64
    fi
    ;;
  *)
    echo "usage: $0 [fast|full|phone|core|only <Class>…]" >&2
    exit 64
    ;;
esac

# ---- cross-session gate lock -------------------------------------------------
# Several Claude sessions share this Mac, and two overlapping full gates host
# 14+ app processes: starvation-shaped failures land on a DIFFERENT victim each
# run (measured 2026-08-08 — docs/testing/TROUBLESHOOTING.md, "A test fails in
# the parallel suite but passes alone"). Queueing gates
# behind a machine-global lock turns that documented hazard into a non-event.
# mkdir is atomic and macOS ships no flock(1); the pid file lets a crashed
# holder's lock be reclaimed instead of wedging every later run.
GATE_LOCK="${TMPDIR:-/tmp}/maugham-test-gate.lock"
acquire_gate_lock() {
  local waited=0
  while ! mkdir "$GATE_LOCK" 2>/dev/null; do
    local holder
    holder=$(cat "$GATE_LOCK/pid" 2>/dev/null || echo "")
    if [[ -n "$holder" ]] && ! kill -0 "$holder" 2>/dev/null; then
      echo "gate lock held by dead pid $holder — reclaiming"
      rm -rf "$GATE_LOCK"
      continue
    fi
    if [[ "$waited" -eq 0 ]]; then
      echo "another test gate is running (pid ${holder:-unknown}) — queueing behind it"
    fi
    sleep 5; waited=$((waited + 5))
  done
  echo $$ > "$GATE_LOCK/pid"
  trap 'rm -rf "$GATE_LOCK"' EXIT
}
acquire_gate_lock

# ---- old logs ----------------------------------------------------------------
# Every `full` keeps a ~220 MB result bundle and every core leg a log, and
# nothing removed them: 24 bundles were 5.3 GB on 2026-11-17. Keep the newest
# few (the flake you are chasing is recent); the rest go at the start of each
# gate, under the lock, so no other gate is writing one.
prune_old_logs() {
  local dir="${TMPDIR:-/tmp}" keep="$1" pattern="$2" old
  # Names are fixed patterns with a timestamp or mktemp suffix: no spaces.
  # `|| true`: no match fails `ls`, and pipefail + -e would end the gate silently.
  # shellcheck disable=SC2012
  { ls -dt "${dir%/}"/$pattern 2>/dev/null || true; } | tail -n +"$((keep + 1))" | while IFS= read -r old; do
    rm -rf "$old" "$old.tests.json"
  done
}
if [[ "${MAUGHAM_TEST_DRY_RUN:-}" != 1 ]]; then
  prune_old_logs 5 'maugham-full-*.xcresult'
  prune_old_logs 10 'maugham-core.*'
fi

# ---- stale-project guard -----------------------------------------------------
# The project is generated from globs, so a new test file with no ./gen.sh runs 0
# times and nothing fails. Editing a file is not adding one: only project.yml's
# mtime and the file SET (a hash of the names) trigger a regeneration. A MISSING
# stamp regenerates too, once: an old checkout's pbxproj predates the stamp, and
# trusting it on the first run after this guard lands would run a stale project.
PBXPROJ="Maugham.xcodeproj/project.pbxproj"
FILESET_STAMP="Maugham.xcodeproj/.maugham-fileset"
fileset_hash() {
  git ls-files --cached --others --exclude-standard '*.swift' | LC_ALL=C sort | shasum | cut -d' ' -f1
}
ensure_project_fresh() {
  local now stale=0
  now=$(fileset_hash)
  if [[ ! -f "$PBXPROJ" ]]; then
    stale=1
  elif [[ project.yml -nt "$PBXPROJ" ]]; then
    stale=1
  elif [[ ! -f "$FILESET_STAMP" ]]; then
    stale=1
  elif [[ "$(cat "$FILESET_STAMP")" != "$now" ]]; then
    stale=1
  fi
  if [[ "$stale" -eq 1 ]]; then
    echo "▸ project.yml or the file set changed — regenerating"
    ./gen.sh
    fileset_hash > "$FILESET_STAMP"
  fi
}
if [[ "$MODE" != "core" ]]; then
  ensure_project_fresh
fi

# Run a command, or under MAUGHAM_TEST_DRY_RUN=1 print it (and that the lock is held).
run_cmd() {
  if [[ "${MAUGHAM_TEST_DRY_RUN:-}" == 1 ]]; then
    echo "DRYRUN [lock held: $([[ -d "$GATE_LOCK" ]] && echo yes || echo no)]${TEST_RUNNER_MAUGHAM_ONLY_RUN:+ [alone]} $*"
  else
    "$@"
  fi
}

CORE_PKG="Packages/MaughamCore"

# The Core leg, with the one-shot re-run of silently killed workers (header).
run_core() {
  echo "▸ MaughamCore package tests (swift test --parallel)"
  if [[ "${MAUGHAM_TEST_DRY_RUN:-}" == 1 ]]; then
    run_cmd swift test --parallel --package-path "$CORE_PKG"
    return 0
  fi
  local log rc verdict names
  log=$(mktemp "${TMPDIR:-/tmp}/maugham-core.XXXXXX")
  set +e
  swift test --parallel --package-path "$CORE_PKG" 2>&1 | tee "$log"
  rc=${PIPESTATUS[0]}
  set -e
  if [[ $rc -eq 0 ]]; then
    rm -f "$log"
    return 0
  fi
  verdict=$(scripts/lib/core-deaths.sh "$log")
  case "$verdict" in
    retry\ *)
      names=$(tail -n +2 <<<"$verdict")
      echo "↻ core: $(wc -l <<<"$names" | tr -d ' ') worker(s) died silently (macOS stale-pid SIGKILL —"
      echo "  docs/testing/TROUBLESHOOTING.md, \"A Core test dies with only …\"); re-running them alone:"
      sed 's/^/    /' <<<"$names"
      set +e
      swift test --package-path "$CORE_PKG" --filter "$(head -1 <<<"$verdict" | cut -d' ' -f2-)" 2>&1 | tee "$log.retry"
      rc=${PIPESTATUS[0]}
      set -e
      if [[ $rc -eq 0 ]] && scripts/lib/core-deaths.sh --verify-retry "$log.retry" "$(wc -l <<<"$names" | tr -d ' ')"; then
        rm -f "$log" "$log.retry"
        return 0
      fi
      [[ $rc -ne 0 ]] || rc=1
      echo "  core logs kept: $log $log.retry" >&2
      return "$rc"
      ;;
    over-cap\ *)
      echo "✗ core: ${verdict#over-cap } workers died silently — too many to re-run; see" >&2
      echo "  docs/testing/TROUBLESHOOTING.md, \"A Core test dies with only …\" (a reboot should clear the backlog)." >&2
      ;;
    real-failure\ *)
      echo "✗ core: real failures (plus ${verdict#real-failure } silent death(s), not re-run)." >&2
      ;;
  esac
  echo "  core log kept: $log" >&2
  return "$rc"
}

# The skipped tests in a result bundle, checked against the committed baseline.
skip_gate() {
  xcrun xcresulttool get test-results tests --path "$1" > "$1.tests.json"
  scripts/lib/skip-gate.sh "$1.tests.json" scripts/skip-baseline.txt
}

# A PARKED TEST MUST BE KILLED AND NAMED, not left to eat the gate.
#
# CI has passed these two since it was written; local runs did not, and the
# difference cost three whole local gates on 2026-08-14/15. A single test in
# `MCPServerLifecycleTests` parked forever with no deadline, no output and no
# test name — under CI's allowance it would have died at 120s carrying its own
# name, which is the entire difference between a diagnosable failure and a dead
# afternoon. 120s matches CI exactly; the slowest honest test in the suite is
# well under a tenth of it (the mounted-canvas family, ~9s).
TIMEOUTS="-test-timeouts-enabled YES -default-test-execution-time-allowance 120"

# Just these MaughamTests classes, by themselves (`only`, and full's last step).
# A suite with a budget "alone" asserts it only here (ToldNotSilentPropertyTests
# reads MAUGHAM_ONLY_RUN); the subshell keeps the variable off whatever follows.
run_only() {
  local args=() cls
  for cls in "$@"; do
    if [[ "$cls" == */* ]]; then args+=("-only-testing:$cls"); else args+=("-only-testing:MaughamTests/$cls"); fi
  done
  (
    export TEST_RUNNER_MAUGHAM_ONLY_RUN=1
    # shellcheck disable=SC2086
    run_cmd xcodebuild -project Maugham.xcodeproj -scheme Maugham test \
      CODE_SIGNING_ALLOWED=NO $TIMEOUTS "${args[@]}"
  )
}

case "$MODE" in
  fast)
    run_core
    echo "▸ Mac scheme (skipping the CanvasViewMounting* family)"
    # shellcheck disable=SC2086
    run_cmd xcodebuild -project Maugham.xcodeproj -scheme Maugham test \
      CODE_SIGNING_ALLOWED=NO $TIMEOUTS \
      -skip-testing:MaughamTests/CanvasViewMountingSurfaceTests \
      -skip-testing:MaughamTests/CanvasViewMountingEditingTests \
      -skip-testing:MaughamTests/CanvasViewMountingRegionTests
    ;;
  full)
    run_core
    # Keep an xcresult: parallel-mode stdout does NOT carry assertion messages,
    # so without the bundle an in-suite flake leaves nothing to diagnose (the
    # 2026-08-08 WindowedTypographyEquivalenceTests one-off failed at 0.000s
    # with no recoverable detail — never again).
    BUNDLE="${TMPDIR:-/tmp}/maugham-full-$(date +%Y%m%d-%H%M%S).xcresult"
    echo "▸ Mac scheme, full — no skips (result bundle: $BUNDLE)"
    # shellcheck disable=SC2086
    run_cmd xcodebuild -project Maugham.xcodeproj -scheme Maugham test \
      CODE_SIGNING_ALLOWED=NO $TIMEOUTS \
      -resultBundlePath "$BUNDLE"
    # The skip gate: more skips than scripts/skip-baseline.txt names fails.
    # Local-only — the baseline is this Mac's environment; CI never runs `full`,
    # and CI=… set (any value) skips the check in case it ever does.
    if [[ -n "${CI:-}" ]]; then
      echo "▸ skip gate: off under CI"
    else
      echo "▸ skip gate (scripts/skip-baseline.txt)"
      run_cmd skip_gate "$BUNDLE"
    fi
    # Last: the one class whose budget is asserted only alone (header).
    echo "▸ ToldNotSilentPropertyTests alone (MAUGHAM_ONLY_RUN=1: its time budget is asserted)"
    run_only ToldNotSilentPropertyTests
    ;;
  core)
    run_core
    ;;
  phone)
    echo "▸ Phone scheme (iOS Simulator)"
    run_cmd xcodebuild -project Maugham.xcodeproj -scheme MaughamPhone \
      -destination 'platform=iOS Simulator,name=iPhone 17' test \
      CODE_SIGNING_ALLOWED=NO
    ;;
  only)
    shift   # at least one class: checked above, before the lock
    echo "▸ Mac scheme, only: $*"
    run_only "$@"
    ;;
  *)
    echo "usage: $0 [fast|full|phone|core|only <Class>…]" >&2
    exit 64
    ;;
esac
