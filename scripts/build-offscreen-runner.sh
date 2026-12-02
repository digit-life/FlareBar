#!/usr/bin/env bash
# 把 Sources/FlareBar/*.swift（除 main.swift）与离屏入口（FlareBench / Screenshots）同模块编译。
# 用法：scripts/build-offscreen-runner.sh <entry-swift-path> <output-binary-name>
# 编译产物放在实际 .build/release 产物目录内，确保与 FlareBar_FlareCore.bundle 同目录。
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <entry-swift-path> <output-binary-name>" >&2
  exit 2
fi

ENTRY="$1"
OUT_NAME="$2"

cd "$(dirname "$0")/.."

LOG_DIR="$(mktemp -d)"
trap 'rm -rf "$LOG_DIR"' EXIT

swift build -c release --target FlareCore >"$LOG_DIR/build.log" 2>&1 || { tail -40 "$LOG_DIR/build.log"; exit 1; }

BIN_DIR=".build/release"
OBJ_DIR="$(cd "$BIN_DIR" && pwd -P)"
OUT="$OBJ_DIR/$OUT_NAME"

# 兼容传统 SwiftPM 布局（Modules/ + *.build/*.o）与 Swift 6.4 SwiftBuild 扁平布局（直接位于 Products/Release 下）
if [ -d "$OBJ_DIR/Modules" ]; then
  INC_DIR="$OBJ_DIR/Modules"
  OBJS=("$OBJ_DIR"/FlareCore.build/*.o "$OBJ_DIR"/FlareWidgetShared.build/*.o)
else
  INC_DIR="$OBJ_DIR"
  OBJS=("$OBJ_DIR/FlareCore.o" "$OBJ_DIR/FlareWidgetShared.o")
fi

APP_SOURCES=()
while IFS= read -r f; do APP_SOURCES+=("$f"); done < <(find Sources/FlareBar -name '*.swift' ! -name 'main.swift' | sort)

swiftc -O -wmo -swift-version 6 -module-name FlareBar \
  -target "$(uname -m)-apple-macosx14.0" \
  -I "$INC_DIR" \
  "${APP_SOURCES[@]}" "$ENTRY" \
  "${OBJS[@]}" \
  -o "$OUT" >"$LOG_DIR/swiftc.log" 2>&1 || { tail -40 "$LOG_DIR/swiftc.log"; exit 1; }

printf '%s\n' "$OUT"
