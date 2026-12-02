#!/bin/zsh
# 组装完整 FlareBar.app（含嵌套 Widget extension）。
# 默认真签名：需要 DEVELOPMENT_TEAM 与 SIGNING_IDENTITY。
# 仅编译检查：UNSIGNED_BUILD=1（产物不声称可运行 Widget）。
set -euo pipefail

CONFIG_ARG="${1:-release}"
case "$CONFIG_ARG" in
  debug|Debug) CONFIG=Debug ;;
  release|Release) CONFIG=Release ;;
  *)
    echo "usage: $0 debug|release" >&2
    exit 1
    ;;
esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SIGNING_ARGS=()
if [[ "${UNSIGNED_BUILD:-}" == "1" ]]; then
  # DEVELOPMENT_TEAM 显式置空：即使 Local.xcconfig 里填了 team，无签名产物也不能带 team 前缀的 App Group（见 #36）
  SIGNING_ARGS+=(CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM=)
else
  if [[ -z "${DEVELOPMENT_TEAM:-}" || -z "${SIGNING_IDENTITY:-}" ]]; then
    echo "error: DEVELOPMENT_TEAM and SIGNING_IDENTITY are required (set UNSIGNED_BUILD=1 for compile-only)" >&2
    exit 1
  fi
  SIGNING_ARGS+=(
    CODE_SIGN_STYLE=Manual
    DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM"
    CODE_SIGN_IDENTITY="$SIGNING_IDENTITY"
  )
  if [[ "$CONFIG" == "Release" ]]; then
    # 公证的两个硬要求：安全时间戳；不带 get-task-allow（Xcode 默认会给本地签名的构建注入它）
    SIGNING_ARGS+=(
      OTHER_CODE_SIGN_FLAGS=--timestamp
      CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
    )
  fi
fi

xcodebuild \
  -project FlareBar.xcodeproj \
  -scheme FlareBar \
  -configuration "$CONFIG" \
  -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  "${SIGNING_ARGS[@]}" \
  build

APP_SRC="build/DerivedData/Build/Products/${CONFIG}/FlareBar.app"
if [[ ! -d "$APP_SRC" ]]; then
  echo "error: missing built app at $APP_SRC" >&2
  exit 1
fi

rm -rf build/FlareBar.app
ditto "$APP_SRC" build/FlareBar.app
echo "built: build/FlareBar.app"
