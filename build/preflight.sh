#!/bin/bash
set -euo pipefail

FAIL=0

check_tool() {
  local name="$1" cmd="$2" flag="${3:---version}"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    printf '%-20s %-10s %s\n' "$name" "FAIL" "not found on PATH"
    FAIL=1
    return
  fi
  local out
  out="$("$cmd" "$flag" 2>&1 | head -n 1 || true)"
  printf '%-20s %-10s %s\n' "$name" "OK" "$out"
}

echo "=== THLNTFS v2.0 build preflight ==="
check_tool "cargo" cargo --version
check_tool "rustc" rustc --version
check_tool "xcodegen" xcodegen --version
check_tool "xcodebuild" xcodebuild -version
check_tool "codesign" codesign -h

if [[ "$FAIL" -ne 0 ]]; then
  echo "preflight: FAILED" >&2
  exit 1
fi
echo "preflight: PASS"
