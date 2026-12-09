#!/bin/bash
# The reader receives closed projects and signed evidence from the writer host.
set -euo pipefail
cd "$(dirname "$0")/../.."
fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/passage-two-device.XXXXXX")
trap 'rm -rf "$fixture_dir"' EXIT
export TEST_RUNNER_MAUGHAM_FORK_ROOT="$fixture_dir"
TEST_RUNNER_MAUGHAM_FORK_PHASE=writer ./scripts/test.sh only PassageForkReopenTests PassageForkEvidenceTests PassageForkPlacementTests
test -s "$fixture_dir/writer.pid"
TEST_RUNNER_MAUGHAM_FORK_PHASE=reader ./scripts/test.sh only PassageForkReopenTests
test -s "$fixture_dir/reader.pid"
test "$(cat "$fixture_dir/writer.pid")" != "$(cat "$fixture_dir/reader.pid")"
test -s "$fixture_dir/report.txt"
cat "$fixture_dir/report.txt"
