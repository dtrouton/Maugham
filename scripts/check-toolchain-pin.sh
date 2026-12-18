#!/usr/bin/env bash
# Fails when the workflows disagree on the macOS runner label or the Xcode
# version (#165: one pinned toolchain for the Mac and phone pipelines).
#
# Reads every `runs-on:` and `xcode-version:` in the workflow files, ignores
# ubuntu-* runners, and exits non-zero if more than one distinct macOS runner
# label or more than one Xcode version appears, naming file:line of each.
#
# Usage: scripts/check-toolchain-pin.sh [workflow-dir]   (default .github/workflows)
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ $# -eq 0 ]; then cd "$HERE/.." || exit 2; fi
DIR="${1:-.github/workflows}"

shopt -s nullglob
files=("$DIR"/*.yml "$DIR"/*.yaml)
if [ ${#files[@]} -eq 0 ]; then
  echo "check-toolchain-pin: no workflow files in $DIR" >&2
  exit 2
fi

# "<kind>\t<value>\t<file>:<line>" for every runner label and Xcode version.
found="$(awk '
  function clean(v) { sub(/[ \t]*#.*$/, "", v); gsub(/^[ \t]+|[ \t]+$/, "", v); gsub(/^["\047]|["\047]$/, "", v); return v }
  /^[ \t-]*runs-on:/ { v = $0; sub(/^[ \t-]*runs-on:[ \t]*/, "", v); v = clean(v)
    if (v !~ /^ubuntu-/) printf "runner\t%s\t%s:%d\n", v, FILENAME, FNR; next }
  /^[ \t-]*xcode-version:/ { v = $0; sub(/^[ \t-]*xcode-version:[ \t]*/, "", v); v = clean(v)
    printf "xcode\t%s\t%s:%d\n", v, FILENAME, FNR }
' "${files[@]}")"

status=0
for kind in runner xcode; do
  distinct="$(printf '%s\n' "$found" | awk -F'\t' -v k="$kind" '$1==k {print $2}' | sort -u)"
  count="$(printf '%s' "$distinct" | grep -c . || true)"
  label="macOS runner label"; [ "$kind" = xcode ] && label="Xcode version"
  if [ "$count" -eq 0 ]; then
    echo "FAIL: no $label found in $DIR" >&2; status=1
  elif [ "$count" -gt 1 ]; then
    echo "FAIL: workflows disagree on the $label ($count distinct values):" >&2
    printf '%s\n' "$found" | awk -F'\t' -v k="$kind" '$1==k {printf "  %s  %s\n", $3, $2}' >&2
    status=1
  fi
done

if [ $status -eq 0 ]; then
  echo "toolchain pin ok: $(printf '%s\n' "$found" | awk -F'\t' '$1=="runner"{print $2}' | sort -u) / Xcode $(printf '%s\n' "$found" | awk -F'\t' '$1=="xcode"{print $2}' | sort -u)"
fi
exit $status
