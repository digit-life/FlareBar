#!/bin/zsh
# 从 CHANGELOG.md 抽取某个版本小节，作为 GitHub release notes 正文。
# 用法：./scripts/release-notes.sh <version> [changelog]
# 版本小节 = 以 "## <version>" 开头的标题行（其后可跟 " — 日期"）到下一个 "## " 标题之间的内容。
# 小节不存在或为空 → 退出码 1。
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 || -z "$1" ]]; then
  echo "usage: $0 <version> [changelog]" >&2
  exit 2
fi

VERSION="$1"
CHANGELOG="${2:-${FLAREBAR_CHANGELOG:-$(cd "$(dirname "$0")/.." && pwd)/CHANGELOG.md}}"

if [[ ! -f "$CHANGELOG" ]]; then
  echo "error: missing $CHANGELOG" >&2
  exit 1
fi

BODY="$(awk -v version="$VERSION" '
  /^## / {
    if (found) exit
    if ($2 == version) { found = 1; next }
  }
  found { print }
' "$CHANGELOG" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | sed '/./,$!d')"

if [[ -z "${BODY//[[:space:]]/}" ]]; then
  echo "error: no CHANGELOG section for ${VERSION} in $CHANGELOG" >&2
  exit 1
fi

print -r -- "$BODY"
