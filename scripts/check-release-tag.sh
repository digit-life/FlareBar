#!/bin/zsh
# 校验发版 tag 与 MARKETING_VERSION 一致：tag 必须恰好是 v<MARKETING_VERSION>。
# 用法：./scripts/check-release-tag.sh <tag> [xcconfig]
# 成功时 stdout 输出版本号。
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 || -z "$1" ]]; then
  echo "usage: $0 <tag> [xcconfig]" >&2
  exit 2
fi

TAG="$1"
XCCONFIG="${2:-$(cd "$(dirname "$0")/.." && pwd)/Configuration/Version.xcconfig}"

if [[ ! -f "$XCCONFIG" ]]; then
  echo "error: missing $XCCONFIG" >&2
  exit 1
fi

# xcconfig 同键后者覆盖前者，取最后一次赋值
VERSION="$(awk -F'=' '
  { key = $1; gsub(/[ \t]/, "", key) }
  key == "MARKETING_VERSION" { val = $2; gsub(/[ \t\r]/, "", val) }
  END { print val }
' "$XCCONFIG")"

if [[ -z "$VERSION" ]]; then
  echo "error: MARKETING_VERSION not set in $XCCONFIG" >&2
  exit 1
fi

if [[ "$TAG" != "v${VERSION}" ]]; then
  echo "error: tag $TAG does not match MARKETING_VERSION ${VERSION} (expected v${VERSION})" >&2
  exit 1
fi

echo "$VERSION"
