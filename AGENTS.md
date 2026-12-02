# Notes for AI coding agents

Read [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) first. The short version:

- Build: `swift build`. Test: `swift test` (Swift Testing, not XCTest). App bundle:
  `UNSIGNED_BUILD=1 ./scripts/make-app.sh debug`. `swift run FlareBar` is not supported.
- Requires Xcode 26 / Swift 6.2.
- Put logic in `Sources/FlareCore` with tests in `Tests/FlareCoreTests`. `Sources/FlareBar` is a thin shell with
  no test target — do not move logic into it.
- Tests must not touch the real Keychain, the network or `UserDefaults.standard`. Use the existing fakes
  (`InMemoryTokenStore`, `FakeSecItems`, `FakeAPI`, `CloudflareAPINarrowStub`, `URLProtocol` stubs).
- Never commit real Cloudflare data: account IDs, project names, tokens, API responses. Fixtures are synthetic.
- Never run `scripts/package-release.sh --publish`, push tags, or change signing settings.
- User-facing strings come from `ErrorPresentation` / `TokenOnboarding` in `FlareCore`.
- Add a line under `## Unreleased` in `CHANGELOG.md` (English, user-facing) for user-visible changes; engineering notes go to `docs/engineering-log.md`.
- Existing comments are mostly Chinese; keep them. Do not reformat files you are not changing.
