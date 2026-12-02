# Contributing to FlareBar

Thanks for your interest in FlareBar. Issues and pull requests are welcome in **English or Chinese**.

## Requirements

- macOS 14 or later to run the app.
- **Xcode 26 or later** (Swift 6.2) to build. Older Xcode versions fail with a `swift-tools-version` error.

## Build, test, run

| What | Command |
|---|---|
| Build everything | `swift build` |
| Run the unit tests | `swift test` |
| Test the release scripts | `./scripts/test-release-scripts.sh` |
| Build a development app bundle | `UNSIGNED_BUILD=1 ./scripts/make-app.sh debug` |
| Launch it | `open build/FlareBar.app` |
| Run the performance benchmark | `./scripts/bench.sh` |
| Regenerate README screenshots and the social card | `./scripts/render-screenshots.sh` |

Notes:

- `swift run FlareBar` is **not supported** — the app needs a bundle (notifications, URL scheme, widget). It exits
  with a message that points to the command above.
- Tests are run with `swift test`. Pressing ⌘U in the Xcode project runs nothing (the scheme has no test targets).
- The development bundle has its own identity (`com.flarebar.app.dev`, separate preferences and Keychain service),
  so it never touches the tokens or settings of a FlareBar you have installed. You will need to paste a token into
  it once; a read-only token is enough for most work.

### What works in which build

| Feature | Unsigned dev bundle (`UNSIGNED_BUILD=1`) | Signed with your own team |
|---|---|---|
| Menu bar icon, project list, deployment timeline, logs | yes | yes |
| Direct upload, rollback, retry | yes | yes |
| Global hotkey | yes | yes |
| Notifications, launch at login | not guaranteed — macOS may refuse them for an unsigned app or one outside `/Applications` | yes |
| Widget | **no** (needs a team-prefixed App Group) | yes |

To sign locally (or to press Run in Xcode), copy `Configuration/Local.xcconfig.example` to
`Configuration/Local.xcconfig` and set `DEVELOPMENT_TEAM`. The file is git-ignored. Do not pick a team in Xcode's
Signing & Capabilities pane — that writes your Team ID into the tracked project file.

## Project layout

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full picture. In short:

- `Sources/FlareCore` — all logic (API client, stores, polling, upload, presentation of errors and guidance). Tested.
- `Sources/FlareBar` — the AppKit/SwiftUI shell. Keep it thin; it has no test target.
- `Sources/FlareBarWidget`, `Sources/FlareWidgetShared` — the WidgetKit extension and the code it shares with the app.

## Conventions

- **Logic goes in `FlareCore`**, behind an interface that can be tested with fakes. Views render; they do not decide.
- **Tests use Swift Testing** (`import Testing`, `@Test`, `#expect`), not XCTest.
- **Tests never touch the real Keychain, the network, or your preferences.** Inject `InMemoryTokenStore` /
  `FakeSecItems`, a `URLProtocol` stub, and a temporary `UserDefaults` suite. Narrow API fakes conform to
  `CloudflareAPINarrowStub` so that an endpoint you did not stub throws instead of returning an empty success.
- **Fixtures are synthetic.** Never commit a real API response, account ID, project name or token.
- **User-facing error text has one source**: `ErrorPresentation` (and `TokenOnboarding` for token guidance).
  Do not put `String(describing:)` or `localizedDescription` on screen.
- **Persistent state** goes through `AppStorageContainer`; do not use `UserDefaults.standard` directly.
- **Style**: 4-space indentation in Swift, no trailing whitespace (see `.editorconfig`). There is no formatter;
  match the surrounding code.
- **Comments**: most existing comments are in Chinese. New comments may be in English or Chinese. Please do not
  send PRs that only translate comments.
- **Generated files** — do not edit by hand: the app icon PNGs under `Sources/FlareBar/Assets.xcassets`
  (regenerate with `./scripts/render-app-icon.sh`).

## Pull requests

1. Open an issue first for anything larger than a small fix, so the approach can be agreed on.
2. Keep the PR focused; unrelated refactors make review slow.
3. Add or update tests for behaviour changes in `FlareCore`.
4. Add a line under `## Unreleased` in `CHANGELOG.md` (English, user's point of view) for anything a user would notice. Internal notes go to `docs/engineering-log.md`.
5. Commit messages use a conventional prefix: `fix:`, `feat:`, `refactor:`, `test:`, `perf:`, `docs:`, `ci:`, `chore:`.
6. CI must be green: build, unit tests, release-script tests, and an unsigned app build.

For UI changes, include a before/after screenshot. Use synthetic data in screenshots.

## Reporting bugs and security issues

- Bugs and feature requests: use the issue templates.
- Security issues: **do not open a public issue.** See [SECURITY.md](SECURITY.md).

## License

By contributing you agree that your contributions are licensed under the [MIT License](LICENSE).
