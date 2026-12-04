#!/bin/bash
set -euo pipefail

# 按 年(2位) + 一年中第几天(3位) + 时(2位) + 分(2位) 自动更新 AppConfig.xcconfig 中的 APP_BUILD_NUMBER
# 例如 2026年第1天12:01 -> 260011201；2026年12月4日11:29 -> 263381129
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." &>/dev/null && pwd)"
CONFIG_FILE="$REPO_ROOT/AppConfig.xcconfig"

NEW_BUILD="${1:-$(date +%y%j%H%M)}"
if [[ ! "$NEW_BUILD" =~ ^[0-9]{9}$ ]]; then
  echo "error: build number must match YYDDDHHMM (9 digits), got '$NEW_BUILD'" >&2
  exit 1
fi

python3 - "$CONFIG_FILE" "$NEW_BUILD" << 'EOF'
import sys, re
path, new_build = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()
updated, count = re.subn(r"(?m)^APP_BUILD_NUMBER=.*$", f"APP_BUILD_NUMBER={new_build}", text)
if count == 0:
    updated = text.rstrip("\n") + f"\nAPP_BUILD_NUMBER={new_build}\n"
with open(path, "w", encoding="utf-8") as f:
    f.write(updated)
EOF

echo "Updated APP_BUILD_NUMBER=$NEW_BUILD in $CONFIG_FILE"
