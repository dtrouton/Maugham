#!/bin/bash
# Each invocation of the Mac test gate launches a new XCTest host.
set -euo pipefail
cd "$(dirname "$0")/../.."
fixture_dir=$(mktemp -d "${TMPDIR:-/tmp}/passage-cross-burst.XXXXXX")
trap 'rm -rf "$fixture_dir"' EXIT
export TEST_RUNNER_MAUGHAM_CROSS_BURST_ROOT="$fixture_dir"
for phase in cut move verify; do
    suites=(PassageCrossBurstReopenTests)
    if [[ "$phase" == cut ]]; then
        suites+=(PassageCrossBurstEvidenceTests PassagePrototypeAcceptTests PassageIndexTests)
    fi
    TEST_RUNNER_MAUGHAM_CROSS_BURST_PHASE="$phase" ./scripts/test.sh only "${suites[@]}"
    test -s "$fixture_dir/$phase.pid"
done
host_count=$(sort -u "$fixture_dir/cut.pid" "$fixture_dir/move.pid" "$fixture_dir/verify.pid" | wc -l)
if [[ $host_count -ne 3 ]]; then
    echo "The cross-burst experiment requires three distinct test hosts." >&2
    exit 1
fi
test -s "$fixture_dir/report.txt"
cat "$fixture_dir/report.txt"
