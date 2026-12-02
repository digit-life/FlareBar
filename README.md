<div align="center">

<img src="docs/images/social-card.png" alt="FlareBar: Cloudflare Pages in your macOS menu bar" width="640">

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![CI](https://github.com/digit-life/FlareBar/actions/workflows/ci.yml/badge.svg)](https://github.com/digit-life/FlareBar/actions/workflows/ci.yml)

**Cloudflare Pages in your macOS menu bar**

</div>

FlareBar is a native macOS menu bar app for [Cloudflare Pages](https://pages.cloudflare.com). Watch your
deployments at a glance, deploy a folder or a zip by dropping it on the menu bar, and roll back a bad
production deploy in one click — without opening a terminal or the dashboard.

| Project list | Deployment timeline |
|---|---|
| ![Menu, light](docs/images/menu-light.png#gh-light-mode-only) ![Menu, dark](docs/images/menu-dark.png#gh-dark-mode-only) | ![Detail, light](docs/images/detail-light.png#gh-light-mode-only) ![Detail, dark](docs/images/detail-dark.png#gh-dark-mode-only) |

## Features

- **Status at a glance.** Every Pages project across all of your accounts, color-coded by the latest
  production deployment. Polls every 60 seconds (10 seconds while the panel is open, faster while a
  deployment is in flight; slower on accounts with hundreds of projects, to stay within Cloudflare's
  API rate limit).
- **Drag to deploy.** Drop a folder, individual files, or a zip on the panel to deploy to the selected
  project — or to create a new project from it. Uploads go straight to Cloudflare's direct-upload API,
  the same endpoints `wrangler pages deploy` uses.
- **Roll back or retry in a click.** Every deployment keeps its URL; roll back or retry from the timeline
  or from a macOS notification.
- **Build logs.** When a build fails, read the tail of its log right in the timeline.
- **Notifications.** Deployments finish or fail while the panel is closed; macOS notifications tell you,
  and a notification action can roll back. Optional launch-at-login.
- **Keyboard.** A global hotkey (⌃⌥F) shows or hides the panel from anywhere; ⌘R refresh, ⌘, settings and ⌘N
  add a token while the panel or a project's detail panel is open.

## Install

Build from source. Requires macOS 14 (Sonoma) or later, Apple Silicon, and **Xcode 26** (Swift 6.2):

```sh
git clone https://github.com/digit-life/FlareBar.git
cd FlareBar
UNSIGNED_BUILD=1 ./scripts/make-app.sh
open build/FlareBar.app
```

Look in the **menu bar** (no Dock icon by default).

This build is **not notarized** (no paid Apple Developer ID), so Gatekeeper will warn on first launch.

If you use a downloaded zip instead, unzip, drag **FlareBar.app** into `/Applications`, then on first launch:

- Right-click the app → **Open** → **Open**
- On macOS 15+: **System Settings → Privacy & Security** → **Open Anyway**
- Or: `xattr -dr com.apple.quarantine /Applications/FlareBar.app`

## Getting started

FlareBar talks to one host, `api.cloudflare.com`, with a Cloudflare API token you paste on first launch:

- **Monitoring only** — a token with *Cloudflare Pages: Read* and *Account Settings: Read* is enough.
- **Deploy, rollback, retry, create projects** — additionally grant *Cloudflare Pages: Edit*.

On first launch the panel opens by itself and links to two pre-filled token templates on
[dash.cloudflare.com/profile/api-tokens](https://dash.cloudflare.com/profile/api-tokens). The token is stored
only in the macOS Keychain — never in preferences, logs, notifications or the widget. See
[SECURITY.md](SECURITY.md) for exactly what the app does with your data.

## Building from source

Xcode 26 (Swift 6.2) on macOS 14+ is required. The two most common commands:

| What | Command |
|---|---|
| Run the tests | `swift test` |
| Build a dev app bundle | `UNSIGNED_BUILD=1 ./scripts/make-app.sh debug` |

The unsigned bundle does not include a working widget: WidgetKit needs a team-prefixed App Group. Copy
`Configuration/Local.xcconfig.example` to gitignored `Configuration/Local.xcconfig` and set `DEVELOPMENT_TEAM`
if you want that locally. See [CONTRIBUTING.md](CONTRIBUTING.md) for the full developer path and
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for a tour of the codebase.

## Things to know

- **Not sandboxed.** FlareBar reads the folders you drop on it, and unpacks dropped zips with `/usr/bin/ditto`.
- **No auto-updates.** Watch the [Releases](https://github.com/digit-life/FlareBar/releases) page; your Keychain
  token survives upgrades.
- **Unsigned local builds** have limitations (notifications, and no widget unless you sign with your own team) —
  see the table in [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). Third-party acknowledgements: [ACKNOWLEDGEMENTS.md](ACKNOWLEDGEMENTS.md).
FlareBar is an independent open-source project and is not affiliated with Cloudflare, Inc.
"Cloudflare" and "Cloudflare Pages" are trademarks of Cloudflare, Inc.
