#!/bin/bash
# Each gate starts a new test host. Only closed projects and the separate
# positive controls cross the boundary between the two hosts.
set -euo pipefail
cd "$(dirname "$0")/../.."
pair_dir=$(mktemp -d "${TMPDIR:-/tmp}/passage-reopen.XXXXXX")
trap 'rm -rf "$pair_dir"' EXIT
TEST_RUNNER_MAUGHAM_PASSAGE_REOPEN_OUTPUT="$pair_dir" ./scripts/test.sh only PassageSignedReopenTests PassageRangeControlTests
test -s "$pair_dir/writer-pid"
TEST_RUNNER_MAUGHAM_PASSAGE_REOPEN_INPUT="$pair_dir" ./scripts/test.sh only PassageSignedReopenTests
cat "$pair_dir/reader-result"
