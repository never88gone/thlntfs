#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." &>/dev/null && pwd)"
ENGINE_MANIFEST="$REPO_ROOT/engine/Cargo.toml"

# 严格锚定 macOS 15.4 部署目标，防止随宿主 Xcode/rustc 升级漂移导致低版本系统不兼容
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-15.4}"

if ! command -v cargo >/dev/null 2>&1; then
  if [ -x "$HOME/.cargo/bin/cargo" ]; then
    export PATH="$HOME/.cargo/bin:$PATH"
  else
    echo "error: cargo not found. Install Rust toolchain first." >&2
    exit 1
  fi
fi

ARGS=(build --manifest-path "$ENGINE_MANIFEST" --release)
if [[ "${THLNTFS_CARGO_OFFLINE:-0}" == "1" ]]; then
  ARGS+=(--offline)
fi

UNIVERSAL="${THLNTFS_UNIVERSAL:-auto}"
if [[ "$UNIVERSAL" == "auto" ]]; then
  if command -v rustup >/dev/null 2>&1; then
    INSTALLED_TARGETS="$(rustup target list --installed 2>/dev/null || true)"
    if [[ "$INSTALLED_TARGETS" == *"aarch64-apple-darwin"* && "$INSTALLED_TARGETS" == *"x86_64-apple-darwin"* ]]; then
      UNIVERSAL="1"
    else
      UNIVERSAL="0"
    fi
  else
    UNIVERSAL="0"
  fi
fi

if [[ "$UNIVERSAL" == "1" ]]; then
  rustup target add aarch64-apple-darwin x86_64-apple-darwin >/dev/null 2>&1 || true
  cargo "${ARGS[@]}" --target aarch64-apple-darwin
  cargo "${ARGS[@]}" --target x86_64-apple-darwin
  mkdir -p "$REPO_ROOT/engine/target/release"
  lipo -create \
    "$REPO_ROOT/engine/target/aarch64-apple-darwin/release/libthlntfs_ntfs.a" \
    "$REPO_ROOT/engine/target/x86_64-apple-darwin/release/libthlntfs_ntfs.a" \
    -output "$REPO_ROOT/engine/target/release/libthlntfs_ntfs.a"
else
  cargo "${ARGS[@]}"
fi

lipo -info "$REPO_ROOT/engine/target/release/libthlntfs_ntfs.a"
ls -lh "$REPO_ROOT/engine/target/release/libthlntfs_ntfs.a"
