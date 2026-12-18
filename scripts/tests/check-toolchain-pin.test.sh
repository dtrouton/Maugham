#!/usr/bin/env bash
# Unit test for scripts/check-toolchain-pin.sh, on fixture workflow dirs.
# Usage: bash scripts/tests/check-toolchain-pin.test.sh   (exit 0 = all passed)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../check-toolchain-pin.sh"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   - $1"; else echo "FAIL - $1 (want $2, got $3)"; fails=$((fails+1)); fi; }
contains() { if grep -qF -- "$2" <<<"$3"; then echo "ok   - $1"; else echo "FAIL - $1 (missing '$2' in: $3)"; fails=$((fails+1)); fi; }

mkdir -p "$WORK/good" "$WORK/badrunner" "$WORK/badxcode" "$WORK/empty"

cat > "$WORK/good/a.yml" <<'Y'
jobs:
  a:
    runs-on: xcode-27
    steps:
      - with:
          xcode-version: '27.3'
  b:
    runs-on: ubuntu-latest
  c:
    runs-on: xcode-27 # note
    steps:
      - with:
          xcode-version: "27.3"
Y
out="$("$SCRIPT" "$WORK/good" 2>&1)"; check "agreeing files pass" 0 $?
contains "pass names the pin" "xcode-27 / Xcode 27.3" "$out"

cp "$WORK/good/a.yml" "$WORK/badrunner/a.yml"
printf 'jobs:\n  p:\n    runs-on: macos-15\n' > "$WORK/badrunner/b.yml"
out="$("$SCRIPT" "$WORK/badrunner" 2>&1)"; check "runner disagreement fails" 1 $?
contains "names the odd file and line" "b.yml:3  macos-15" "$out"

cp "$WORK/good/a.yml" "$WORK/badxcode/a.yml"
printf "jobs:\n  p:\n    steps:\n      - with:\n          xcode-version: '26.3'\n" > "$WORK/badxcode/b.yml"
out="$("$SCRIPT" "$WORK/badxcode" 2>&1)"; check "xcode disagreement fails" 1 $?
contains "names the odd line" "b.yml:5  26.3" "$out"

printf 'jobs:\n  a:\n    runs-on: ubuntu-latest\n' > "$WORK/empty/a.yml"
"$SCRIPT" "$WORK/empty" >/dev/null 2>&1; check "no macOS pin at all fails" 1 $?

"$SCRIPT" >/dev/null 2>&1; check "real workflows agree" 0 $?
if [ $fails -eq 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
