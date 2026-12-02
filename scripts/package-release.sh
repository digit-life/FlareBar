#!/bin/zsh
# 组装发布 zip。版本从构建后的 Info.plist 读取。
# 真发版路径：./scripts/package-release.sh --publish
# 需要公证凭据：NOTARY_KEYCHAIN_PROFILE（本机）或 NOTARY_KEY_PATH + NOTARY_KEY_ID + NOTARY_ISSUER_ID（CI）。
# CI：push tag v<MARKETING_VERSION> 触发 .github/workflows/release.yml（self-hosted runner，Xcode 26），
# 配好签名 secrets 时由 CI 跑本脚本 --publish；未配时 CI 只做校验，仍需本机发版。
set -euo pipefail

if [[ "${UNSIGNED_BUILD:-}" == "1" ]]; then
  echo "error: UNSIGNED_BUILD=1 cannot be packaged for release" >&2
  exit 1
fi

PUBLISH=0
if [[ "${1:-}" == "--publish" ]]; then
  PUBLISH=1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ "$PUBLISH" -eq 1 ]]; then
  # 发版前置闸门：CHANGELOG 必须有当前版本的小节（release notes 的来源）。先于构建检查，失败得快。
  PLANNED_VERSION="$(sed -n 's/^MARKETING_VERSION[[:space:]]*=[[:space:]]*//p' Configuration/Version.xcconfig | tail -1 | tr -d '[:space:]')"
  ./scripts/release-notes.sh "$PLANNED_VERSION" >/dev/null
  # release 已存在时不重传：同名资产被覆盖会让 cask 钉死的 sha256 失效。确要重传须显式 FLAREBAR_FORCE_REUPLOAD=1。
  if gh release view "v${PLANNED_VERSION}" >/dev/null 2>&1 && [[ "${FLAREBAR_FORCE_REUPLOAD:-}" != "1" ]]; then
    echo "error: release v${PLANNED_VERSION} already exists; refusing to overwrite its assets (set FLAREBAR_FORCE_REUPLOAD=1 to override)" >&2
    exit 1
  fi
fi

# 公证凭据前置闸门（先于构建）：本机用 notarytool 的 keychain profile，CI 用 App Store Connect API key。
NOTARY_ARGS=()
if [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
  NOTARY_ARGS=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
elif [[ -n "${NOTARY_KEY_PATH:-}" && -n "${NOTARY_KEY_ID:-}" && -n "${NOTARY_ISSUER_ID:-}" ]]; then
  NOTARY_ARGS=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
else
  echo "error: notary credentials are required (set NOTARY_KEYCHAIN_PROFILE, or NOTARY_KEY_PATH + NOTARY_KEY_ID + NOTARY_ISSUER_ID)" >&2
  exit 1
fi

./scripts/make-app.sh release

APP=build/FlareBar.app
APPEX="$APP/Contents/PlugIns/FlareBarWidget.appex"
if [[ ! -d "$APPEX" ]]; then
  echo "error: missing nested widget at $APPEX" >&2
  exit 1
fi

codesign --verify --deep --strict "$APP"
codesign --verify --strict "$APPEX"

# 公证前自检：必须是 Developer ID 签名、开了 hardened runtime、不带 get-task-allow。
SIGNATURE="$(codesign -dvv "$APP" 2>&1)"
if ! print -r -- "$SIGNATURE" | grep -q '^Authority=Developer ID Application:'; then
  echo "error: $APP is not signed with a Developer ID Application certificate" >&2
  exit 1
fi
if ! print -r -- "$SIGNATURE" | grep -q 'flags=.*runtime'; then
  echo "error: hardened runtime is not enabled on $APP" >&2
  exit 1
fi
if codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q 'get-task-allow'; then
  echo "error: $APP carries the get-task-allow entitlement" >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
if [[ -z "$VERSION" ]]; then
  echo "error: missing CFBundleShortVersionString in built Info.plist" >&2
  exit 1
fi

mkdir -p dist Casks

# 公证并把票据钉进 .app，之后才打最终的 zip（zip 本身无法 staple，票据要在包里）。
NOTARY_ZIP="dist/FlareBar-${VERSION}-notarize.zip"
rm -f "$NOTARY_ZIP"
ditto -c -k --keepParent "$APP" "$NOTARY_ZIP"
xcrun notarytool submit "$NOTARY_ZIP" "${NOTARY_ARGS[@]}" --wait
rm -f "$NOTARY_ZIP"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute -vv "$APP"

ZIP="dist/FlareBar-${VERSION}.zip"
rm -f "$ZIP"
# --norsrc 去掉 AppleDouble，sha 对同一构建更稳
ditto -c -k --keepParent --norsrc --noextattr --noacl "$APP" "$ZIP"
SHA="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
printf "%s  %s\n" "$SHA" "FlareBar-${VERSION}.zip" > dist/SHA256SUMS

write_cask() {
  local dest="$1"
  cat > "$dest" <<RUBY
cask "flarebar" do
  version "${VERSION}"
  sha256 "${SHA}"

  url "https://github.com/digit-life/FlareBar/releases/download/v#{version}/FlareBar-#{version}.zip"
  name "FlareBar"
  desc "Cloudflare Pages menubar for macOS"
  homepage "https://github.com/digit-life/FlareBar"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"
  depends_on arch: :arm64

  app "FlareBar.app"
end
RUBY
}

write_cask dist/flarebar.rb
write_cask Casks/flarebar.rb

echo "zip: $ZIP"
echo "sha256: $SHA"
echo "cask: dist/flarebar.rb  Casks/flarebar.rb"

if [[ "$PUBLISH" -eq 1 ]]; then
  TAG="v${VERSION}"
  CHANGES="$(./scripts/release-notes.sh "$VERSION")"
  NOTES="$(cat <<EOF
${CHANGES}

---

**Install**: download \`FlareBar-${VERSION}.zip\`, unzip it and move FlareBar.app to /Applications. Requires macOS 14 or later. The app is signed with a Developer ID and notarized by Apple.

sha256: \`${SHA}\`
EOF
)"
  # 带预发布后缀的版本（如 0.7.0-beta.1）才标 prerelease；正式版本会成为仓库的 latest release。
  if [[ "$VERSION" == *-* ]]; then
    PRERELEASE=true
  else
    PRERELEASE=false
  fi
  if gh release view "$TAG" >/dev/null 2>&1; then
    gh release upload "$TAG" "$ZIP" dist/SHA256SUMS dist/flarebar.rb --clobber
    gh release edit "$TAG" --title "$TAG" --notes "$NOTES" "--prerelease=$PRERELEASE"
  else
    gh release create "$TAG" "$ZIP" dist/SHA256SUMS dist/flarebar.rb \
      --title "$TAG" --notes "$NOTES" "--prerelease=$PRERELEASE"
  fi
  echo "published: $TAG"
fi
