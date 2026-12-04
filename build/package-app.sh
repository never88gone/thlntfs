#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." &>/dev/null && pwd)"
CONFIG_FILE="$REPO_ROOT/AppConfig.xcconfig"

if [[ "${THLNTFS_AUTO_BUMP:-0}" == "1" ]]; then
  "$SCRIPT_DIR/bump-build.sh"
fi

# 从单一配置源读取名称、版本、编译号
if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "package-app: HARD-STOP — missing $CONFIG_FILE" >&2
  exit 1
fi
while IFS='=' read -r key val; do
  [[ -z "${key:-}" ]] && continue
  export "$key=$val"
done < "$CONFIG_FILE"

OUT_DIR="${THLNTFS_APP_OUT_DIR:-$REPO_ROOT/dist}"
APP_NAME="${THLNTFS_APP_NAME:-THLNTFS.app}"
APP="$OUT_DIR/$APP_NAME"
DERIVED_DATA="${THLNTFS_DERIVED_DATA:-/tmp/thlntfs-deriveddata}"
CONFIGURATION="${THLNTFS_CONFIGURATION:-Release}"
SIGN_IDENTITY="${THLNTFS_SIGN_IDENTITY:--}"

echo "=== ${APP_DISPLAY_NAME} v${APP_VERSION} (${APP_BUILD_NUMBER}) Package Pipeline ($CONFIGURATION) ==="

# 1. 构建 Rust 纯用户态 NTFS 静态引擎库
"$SCRIPT_DIR/build-rust.sh"

# 2. 生成 Xcode 工程（引用 AppConfig.xcconfig）
xcodegen generate --spec "$REPO_ROOT/project.yml" --project "$REPO_ROOT"

# 3. 编译主应用与 FSKit 扩展
mkdir -p "$OUT_DIR"
xcodebuild \
  -project "$REPO_ROOT/THLNTFS.xcodeproj" \
  -scheme THLNTFS \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  build

BUILT_APP="$DERIVED_DATA/Build/Products/$CONFIGURATION/$APP_NAME"
if [[ ! -d "$BUILT_APP" ]]; then
  echo "package-app: HARD-STOP — built app missing at $BUILT_APP" >&2
  exit 1
fi

rm -rf "$APP"
cp -R "$BUILT_APP" "$APP"

EXT_DIR="$APP/Contents/Extensions"
APPEX_PATH="$EXT_DIR/THLNTFSFileSystem.appex"
PLUGINS_APPEX="$APP/Contents/PlugIns/THLNTFSFileSystem.appex"
if [[ ! -d "$APPEX_PATH" && -d "$PLUGINS_APPEX" ]]; then
  mkdir -p "$EXT_DIR"
  mv "$PLUGINS_APPEX" "$APPEX_PATH"
  rmdir "$APP/Contents/PlugIns" 2>/dev/null || true
fi

if [[ ! -d "$APPEX_PATH" ]]; then
  echo "package-app: HARD-STOP — THLNTFSFileSystem.appex missing inside app bundle" >&2
  exit 1
fi

# 4. 清除扩展属性并由内而外签署沙箱 Entitlements
xattr -cr "$APP" 2>/dev/null || true

codesign --force --sign "$SIGN_IDENTITY" \
  --entitlements "$REPO_ROOT/extension/THLNTFSFileSystem.entitlements" \
  "$APPEX_PATH"

codesign --force --sign "$SIGN_IDENTITY" \
  --entitlements "$REPO_ROOT/gui/THLNTFS.entitlements" \
  "$APP"

codesign --verify --deep --strict --verbose=2 "$APP"
echo "package-app: done — $APP (v${APP_VERSION} / build ${APP_BUILD_NUMBER})"
