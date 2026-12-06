#!/bin/zsh
# 重新生成 Sources/FlareBar/Assets.xcassets/AppIcon.appiconset（几何来自 Sources/FlareCore/FlareMark.swift，
# 也支持传入 `--source <AppIcon-1024.png>` 从 Sketch 矢量母版高质量重采样）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/render-app-icon"
swiftc -parse-as-library -o "$BIN" \
  "$ROOT/scripts/render-app-icon.swift" \
  "$ROOT/Sources/FlareCore/FlareMark.swift"
"$BIN" "$@" "$ROOT/Sources/FlareBar/Assets.xcassets/AppIcon.appiconset"
echo "rendered: Sources/FlareBar/Assets.xcassets/AppIcon.appiconset"
