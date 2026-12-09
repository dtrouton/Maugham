#!/bin/bash
# Each gate starts a new test host. Only closed projects and the separate
# positive controls cross the boundary between the two hosts.
set -euo pipefail
cd "$(dirname "$0")/../.."
pair_dir=$(mktemp -d "${TMPDIR:-/tmp}/passage-reopen.XXXXXX")
trap 'rm -rf "$pair_dir"' EXIT
reopen_suites=(PassageSignedReopenTests PassageBurstReopenTests)
TEST_RUNNER_MAUGHAM_PASSAGE_REOPEN_OUTPUT="$pair_dir" ./scripts/test.sh only "${reopen_suites[@]}" PassageRangeControlTests PassageBurstEvidenceTests
test -s "$pair_dir/writer-pid"
test -s "$pair_dir/burst-writer-pid"
TEST_RUNNER_MAUGHAM_PASSAGE_REOPEN_INPUT="$pair_dir" ./scripts/test.sh only "${reopen_suites[@]}"
test -s "$pair_dir/reader-result"
test -s "$pair_dir/burst-reader-result"
cat "$pair_dir/reader-result"
printf '\n'
cat "$pair_dir/burst-reader-result"
