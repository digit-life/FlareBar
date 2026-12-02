# Releasing FlareBar

Public homepage and Releases: [digit-life/FlareBar](https://github.com/digit-life/FlareBar).

## Current public path

The first public drop is **source**, plus an optional unsigned zip. Users build with:

```sh
UNSIGNED_BUILD=1 ./scripts/make-app.sh
open build/FlareBar.app
```

Do **not** run `scripts/package-release.sh` for this drop: it still requires Developer ID and notary credentials
and will refuse without them. There is no notarized official binary and no official Homebrew cask yet (see #187).

## Later: Developer ID and notarization (#187)

Once a paid Apple Developer Program membership and notary credentials exist, releases are signed with a
**Developer ID Application** certificate and notarized by Apple.
`scripts/package-release.sh` refuses to run without notary credentials.

### One-time setup

On your machine:

1. Install the Developer ID Application certificate in your login keychain.
2. Store notary credentials once:
   `xcrun notarytool store-credentials flarebar-notary --apple-id <apple id> --team-id <TEAMID> --password <app-specific password>`
3. Package with:
   `DEVELOPMENT_TEAM=<TEAMID> SIGNING_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" NOTARY_KEYCHAIN_PROFILE=flarebar-notary ./scripts/package-release.sh`
   (add `--publish` to create the GitHub release).

In CI (repository or `release` environment secrets): `SIGNING_CERT_P12_BASE64`, `SIGNING_CERT_PASSWORD`,
`DEVELOPMENT_TEAM`, `SIGNING_IDENTITY`, and an App Store Connect API key as `NOTARY_KEY_P8_BASE64`,
`NOTARY_KEY_ID`, `NOTARY_ISSUER_ID`.

### Cut a notarized release

1. **Check the state.** `main` is green in CI, and `## Unreleased` in `CHANGELOG.md` lists every change a user
   would notice (in English, from the user's point of view). Engineering notes go to `docs/engineering-log.md`.
2. **Pick the version** and edit `Configuration/Version.xcconfig`:
   - `MARKETING_VERSION` — the new version, e.g. `0.6.0`. A version with a suffix such as `0.6.0-beta.1` is
     published as a pre-release; anything else becomes the repository's "Latest" release.
   - `CURRENT_PROJECT_VERSION` — always increase it by 1. Nothing checks this for you.
3. **Cut the changelog section.** Rename `## Unreleased` to `## <version> — <YYYY-MM-DD>` and add a new, empty
   `## Unreleased` above it. Do the same in `docs/engineering-log.md`.
4. **Verify locally.**
   - `./scripts/release-notes.sh <version>` prints exactly what the release page will show.
   - `./scripts/test-release-scripts.sh` and `swift test` pass.
5. **Commit and merge** (`chore: release <version>`).
6. **Tag and push**: `git tag v<version> && git push origin v<version>`.
   The tag must be exactly `v<MARKETING_VERSION>`; the Release workflow checks this and that the changelog has a
   section for the version.
7. **Publish.** The Release workflow builds, signs and publishes when the signing secrets are configured. If it
   reports that they are missing, publish from your machine:
   `DEVELOPMENT_TEAM=… SIGNING_IDENTITY=… NOTARY_KEYCHAIN_PROFILE=flarebar-notary ./scripts/package-release.sh --publish`
8. **Check the release page**: the zip, `SHA256SUMS` and `flarebar.rb` are attached, the notes show the changelog
   section, and a version without a suffix is marked "Latest".
9. **Commit the regenerated cask** if `Casks/flarebar.rb` changed in your working tree.
10. **Smoke-test the download** on a clean user account: unzip, move to /Applications, launch, add a token.
