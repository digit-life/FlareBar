#!/bin/zsh
# 发版脚本的行为测试（不调用 xcodebuild / codesign / gh）。
# 用法：./scripts/test-release-scripts.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK="$ROOT/scripts/check-release-tag.sh"
NOTES="$ROOT/scripts/release-notes.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0

# expect <name> <want-exit> <want-stdout|-> <want-stderr-substring|-> -- cmd...
expect() {
  local name="$1" want_code="$2" want_out="$3" want_err="$4"
  shift 5
  local out err code
  out="$("$@" 2>"$TMP/stderr")"
  code=$?
  err="$(<"$TMP/stderr")"
  local ok=1
  [[ "$code" == "$want_code" ]] || ok=0
  [[ "$want_out" == "-" || "$out" == "$want_out" ]] || ok=0
  [[ "$want_err" == "-" || "$err" == *"$want_err"* ]] || ok=0
  if (( ok )); then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $name (exit=$code stdout=[$out] stderr=[$err])"
  fi
}

xcconfig() {
  local path="$TMP/$1.xcconfig"
  print -r -- "$2" > "$path"
  echo "$path"
}

STD="$(xcconfig std $'MARKETING_VERSION = 0.3.0\nCURRENT_PROJECT_VERSION = 3')"
TIGHT="$(xcconfig tight $'MARKETING_VERSION=1.2.3')"
CRLF="$(xcconfig crlf $'MARKETING_VERSION = 0.4.0\r\nCURRENT_PROJECT_VERSION = 4\r')"
PRE="$(xcconfig pre $'MARKETING_VERSION = 0.5.0-beta.1')"
COMMENTED="$(xcconfig commented $'// MARKETING_VERSION = 9.9.9\nMARKETING_VERSION = 0.3.0')"
LOOKALIKE="$(xcconfig lookalike $'MARKETING_VERSION_SUFFIX = x\nMARKETING_VERSION = 0.3.0')"
MISSING="$(xcconfig missing $'CURRENT_PROJECT_VERSION = 3')"
EMPTY="$(xcconfig empty $'MARKETING_VERSION =')"
DUPLICATE="$(xcconfig duplicate $'MARKETING_VERSION = 0.2.0\nMARKETING_VERSION = 0.3.0')"

# check-release-tag.sh：匹配
expect "exact match" 0 "0.3.0" - -- "$CHECK" v0.3.0 "$STD"
expect "no spaces around =" 0 "1.2.3" - -- "$CHECK" v1.2.3 "$TIGHT"
expect "CRLF line endings" 0 "0.4.0" - -- "$CHECK" v0.4.0 "$CRLF"
expect "duplicate key: last wins" 0 "0.3.0" - -- "$CHECK" v0.3.0 "$DUPLICATE"
expect "duplicate key: first rejected" 1 "" "expected v0.3.0" -- "$CHECK" v0.2.0 "$DUPLICATE"
expect "prerelease version" 0 "0.5.0-beta.1" - -- "$CHECK" v0.5.0-beta.1 "$PRE"
expect "commented line ignored" 0 "0.3.0" - -- "$CHECK" v0.3.0 "$COMMENTED"
expect "lookalike key ignored" 0 "0.3.0" - -- "$CHECK" v0.3.0 "$LOOKALIKE"
expect "repo default xcconfig" 0 - - -- "$CHECK" "v$(awk -F' *= *' '$1 == "MARKETING_VERSION" {print $2}' "$ROOT/Configuration/Version.xcconfig")"

# check-release-tag.sh：拒绝
expect "different version" 1 "" "expected v0.3.0" -- "$CHECK" v0.3.1 "$STD"
expect "missing v prefix" 1 "" "expected v0.3.0" -- "$CHECK" 0.3.0 "$STD"
expect "tag is prefix of version" 1 "" "expected v0.3.0" -- "$CHECK" v0.3 "$STD"
expect "version is prefix of tag" 1 "" "expected v0.3.0" -- "$CHECK" v0.3.0.1 "$STD"
expect "prerelease tag on release version" 1 "" "expected v0.3.0" -- "$CHECK" v0.3.0-rc1 "$STD"
expect "uppercase V" 1 "" "expected v0.3.0" -- "$CHECK" V0.3.0 "$STD"
expect "MARKETING_VERSION missing" 1 "" "MARKETING_VERSION not set" -- "$CHECK" v0.3.0 "$MISSING"
expect "MARKETING_VERSION empty" 1 "" "MARKETING_VERSION not set" -- "$CHECK" v0.3.0 "$EMPTY"
expect "no args" 2 "" "usage" -- "$CHECK"
expect "empty tag" 2 "" "usage" -- "$CHECK" ""
expect "too many args" 2 "" "usage" -- "$CHECK" v0.3.0 "$STD" extra

# release-notes.sh：从 CHANGELOG 抽取版本小节
changelog() {
  local path="$TMP/$1.md"
  print -r -- "$2" > "$path"
  echo "$path"
}

CL="$(changelog std $'# Changelog\n\n## Unreleased\n\n- pending\n\n## 1.2.0 — 2026-12-01\n\n### Fixed\n\n- fixed a thing\n\n## 1.1.0 — 2026-11-01\n\n- older\n')"
CL_EMPTY="$(changelog empty $'# Changelog\n\n## 1.2.0 — 2026-12-01\n\n## 1.1.0\n\n- older\n')"
CL_NONE="$(changelog none $'# Changelog\n')"

expect "release notes: section body" 0 $'### Fixed\n\n- fixed a thing' - -- "$NOTES" 1.2.0 "$CL"
expect "release notes: last section" 0 "- older" - -- "$NOTES" 1.1.0 "$CL"
expect "release notes: heading without date" 0 "- older" - -- "$NOTES" 1.1.0 "$CL_EMPTY"
expect "release notes: env override" 0 "- older" - -- env FLAREBAR_CHANGELOG="$CL" "$NOTES" 1.1.0
expect "release notes: missing version" 1 "" "no CHANGELOG section for 9.9.9" -- "$NOTES" 9.9.9 "$CL"
expect "release notes: version prefix is not a match" 1 "" "no CHANGELOG section for 1.2" -- "$NOTES" 1.2 "$CL"
expect "release notes: empty section" 1 "" "no CHANGELOG section for 1.2.0" -- "$NOTES" 1.2.0 "$CL_EMPTY"
expect "release notes: missing file" 1 "" "missing" -- "$NOTES" 1.2.0 "$TMP/nope.md"
expect "release notes: no args" 2 "" "usage" -- "$NOTES"

# 发版脚本前置闸门：在任何构建之前拒绝。
# PATH 前置会失败的 xcodebuild/codesign/gh 桩：闸门若回归，用例快速失败而不是真构建/发版。
STUBS="$TMP/stubs"
mkdir -p "$STUBS"
for tool in xcodebuild codesign gh ditto xcrun spctl; do
  printf '#!/bin/sh\necho "stub %s must not run" >&2\nexit 97\n' "$tool" > "$STUBS/$tool"
  chmod +x "$STUBS/$tool"
done
export PATH="$STUBS:$PATH"
expect "stubs fail loudly when reached" 97 "" "stub xcodebuild must not run" -- xcodebuild -version
expect "package-release refuses unsigned" 1 "" "UNSIGNED_BUILD=1 cannot be packaged" -- \
  env UNSIGNED_BUILD=1 "$ROOT/scripts/package-release.sh" --publish
expect "make-app requires signing env" 1 "" "DEVELOPMENT_TEAM and SIGNING_IDENTITY are required" -- \
  env -u UNSIGNED_BUILD -u DEVELOPMENT_TEAM -u SIGNING_IDENTITY "$ROOT/scripts/make-app.sh" release
expect "make-app requires identity too" 1 "" "DEVELOPMENT_TEAM and SIGNING_IDENTITY are required" -- \
  env -u UNSIGNED_BUILD -u SIGNING_IDENTITY DEVELOPMENT_TEAM=ABCDE12345 "$ROOT/scripts/make-app.sh" release
expect "make-app rejects bad config" 1 "" "usage" -- "$ROOT/scripts/make-app.sh" beta
expect "package-release --publish requires a changelog section" 1 "" "no CHANGELOG section" -- \
  env -u UNSIGNED_BUILD FLAREBAR_CHANGELOG="$CL_NONE" DEVELOPMENT_TEAM=ABCDE12345 SIGNING_IDENTITY=x \
  "$ROOT/scripts/package-release.sh" --publish
# release 已存在：默认拒绝；显式 FLAREBAR_FORCE_REUPLOAD=1 时放行（继续跑到真构建的桩，以 exit 97 证明过了闸门）。
# GATE_ENV 不绑 FLAREBAR_CHANGELOG="$CL"（CL 只有 1.2.0/1.1.0，对不上 MARKETING_VERSION 0.5.2）；
# 并带上 NOTARY_KEYCHAIN_PROFILE，否则 #123 公证闸门会在 xcodebuild 之前挡住 force 路径。
GH_STUBS="$TMP/gh-stubs"
mkdir -p "$GH_STUBS"
printf '#!/bin/sh\nif [[ "$1" == release && "$2" == view ]]; then exit 0; fi\necho "stub gh must not run" >&2\nexit 97\n' > "$GH_STUBS/gh"
chmod +x "$GH_STUBS/gh"
GATE_ENV=(env -u UNSIGNED_BUILD DEVELOPMENT_TEAM=ABCDE12345 SIGNING_IDENTITY=x NOTARY_KEYCHAIN_PROFILE=test)
expect "package-release refuses existing release" 1 "" "already exists" -- \
  env PATH="$GH_STUBS:$PATH" "${GATE_ENV[@]}" "$ROOT/scripts/package-release.sh" --publish
expect "package-release --force reupload passes the gate" 97 "" "stub xcodebuild must not run" -- \
  env PATH="$GH_STUBS:$PATH" "${GATE_ENV[@]}" FLAREBAR_FORCE_REUPLOAD=1 "$ROOT/scripts/package-release.sh" --publish

expect "package-release requires notary credentials" 1 "" "notary credentials are required" -- \
  env -u UNSIGNED_BUILD -u NOTARY_KEYCHAIN_PROFILE -u NOTARY_KEY_PATH -u NOTARY_KEY_ID -u NOTARY_ISSUER_ID \
  DEVELOPMENT_TEAM=ABCDE12345 SIGNING_IDENTITY=x "$ROOT/scripts/package-release.sh"
expect "package-release rejects a partial notary API key" 1 "" "notary credentials are required" -- \
  env -u UNSIGNED_BUILD -u NOTARY_KEYCHAIN_PROFILE -u NOTARY_KEY_ID -u NOTARY_ISSUER_ID NOTARY_KEY_PATH=/tmp/key.p8 \
  DEVELOPMENT_TEAM=ABCDE12345 SIGNING_IDENTITY=x "$ROOT/scripts/package-release.sh"
expect "package-release with notary credentials reaches the build" 97 "" "stub xcodebuild must not run" -- \
  env -u UNSIGNED_BUILD NOTARY_KEYCHAIN_PROFILE=test DEVELOPMENT_TEAM=ABCDE12345 SIGNING_IDENTITY=x \
  "$ROOT/scripts/package-release.sh"

echo "release scripts: $PASS passed, $FAIL failed"
(( FAIL == 0 ))
