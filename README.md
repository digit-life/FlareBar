<div align="center">

<img src="docs/images/social-card.png" alt="FlareBar: Cloudflare Pages in your macOS menu bar" width="720">

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-111318.svg?logo=apple&logoColor=white)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6-EA580C.svg?logo=swift&logoColor=white)](#building-from-source)
[![License: MIT](https://img.shields.io/badge/License-MIT-2563EB.svg)](LICENSE)
[![CI](https://github.com/digit-life/FlareBar/actions/workflows/ci.yml/badge.svg)](https://github.com/digit-life/FlareBar/actions/workflows/ci.yml)

**Cloudflare Pages in your macOS menu bar**

Watch deployments at a glance, drag a folder or `.zip` to deploy, and roll back production in one click — native AppKit + SwiftUI.

</div>

---

| Project list | Deployment timeline |
|---|---|
| ![Pages projects in light mode](docs/images/menu-light.png#gh-light-mode-only)![Pages projects in dark mode](docs/images/menu-dark.png#gh-dark-mode-only) | ![Deployment timeline in light mode](docs/images/detail-light.png#gh-light-mode-only)![Deployment timeline in dark mode](docs/images/detail-dark.png#gh-dark-mode-only) |

## Features

- **At-a-Glance Menu Bar Health** — Adaptive 4-state `FlareMark` silhouette (`Failed > Building > Live > Idle`) with grouped account cards and smart adaptive polling (`60s` closed, `10s` open) across every connected Cloudflare account.
- **Drag-and-Drop Direct Upload** — Drop static build folders, loose files, or `.zip` archives onto the project list to create a new site, or onto the floating detail panel to deploy via Cloudflare's direct-upload API (multi-bucket uploads, 25 MiB per-file limit checks, and explicit production-branch danger guards).
- **One-Click Rollback & Failure Logs** — Browse the latest 25 Production or Preview deployments per tab, inspect stage timelines, read inline build log tails when a stage fails (or jump straight to the Cloudflare Dashboard), and roll back or retry with destructive confirmation dialogs.
- **Native Widgets & Global Hotkey (`⌃⌥F`)** — Desktop and Notification Center `WidgetKit` small/medium snapshots (zero Keychain or network access in the extension), native deployment notifications, full keyboard navigation (`↑/↓/↩`, `⌘[`, `⌘R`, `⌘,`, `⌘N`, `⌘0`, `⌘Q`), and a global `⌃⌥F` toggle.

## Getting started

Look for the flame in your menu bar, not the Dock. On first launch FlareBar opens with two scoped Cloudflare API token templates — pick the least privilege you need:

| Mode | Required Cloudflare Token Permissions | What it enables |
|---|---|---|
| **Monitoring Only** | `Cloudflare Pages: Read` + `Account Settings: Read` | Menu bar status, project list, deployment timelines, failure logs, notifications, widgets — zero write scope |
| **Deploy & Rollback** | `Cloudflare Pages: Edit` + `Account Settings: Read` | Everything above, plus drag-to-deploy, create new project, roll back production, and retry failed builds |

> **Keychain-only storage · Talks exclusively to `api.cloudflare.com`**
> Your API token stays in macOS Keychain, is sent only to `api.cloudflare.com`, and never touches preferences, logs, notifications, or widget snapshots. See [SECURITY.md](SECURITY.md) for details.

1. Click the flame in the menu bar (or press `⌃⌥F`) to open FlareBar.
2. Create a token from either template link, paste it, and click **Save to Keychain**.
3. Click any project to inspect its Production and Preview timelines.
4. Drop a built site folder onto the detail panel, verify the Preview branch, and click **Start Deployment**.

## Install

### Release download (current)

1. Download the unsigned **`FlareBar-<version>.zip`** (and `SHA256SUMS`) from the [latest GitHub Release](https://github.com/digit-life/FlareBar/releases/latest) — not the source archive.
2. Verify the checksum, unzip, and drag `FlareBar.app` into `/Applications`:

```sh
shasum -a 256 -c SHA256SUMS
```

3. Open FlareBar from `/Applications`. Because the project currently ships unsigned / ad-hoc builds (no paid Apple Developer ID), Gatekeeper blocks the first launch:
   - **macOS 15 or later:** After the first blocked launch, open **System Settings → Privacy & Security** and click **Open Anyway** for FlareBar.
   - **macOS 14:** Right-click `FlareBar.app` in Finder, choose **Open**, then click **Open** to confirm.
   - Or remove quarantine from Terminal if you trust the download:

```sh
xattr -dr com.apple.quarantine /Applications/FlareBar.app
```

### Homebrew (once accepted into `homebrew/cask`)

```sh
# Once accepted into homebrew/cask (until then, use the Release zip above):
brew install --cask flarebar
```

## Requirements

- **Running the app:** macOS 14 (Sonoma) or later on Apple Silicon. Uses Tahoe Liquid Glass on macOS 26+ with automatic material fallback on macOS 14–15 and Reduce Transparency support.
- **Building from source:** Xcode 26 or later (Swift 6.2).

## Building from source

```sh
git clone https://github.com/digit-life/FlareBar.git
cd FlareBar
UNSIGNED_BUILD=1 ./scripts/make-app.sh
open build/FlareBar.app
```

| Task | Command |
|---|---|
| Run unit tests | `swift test` |
| Build SwiftPM targets | `swift build` |
| Build unsigned dev `.app` | `UNSIGNED_BUILD=1 ./scripts/make-app.sh debug` |
| Regenerate README screenshots | `./scripts/render-screenshots.sh` |

See [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for development conventions and module boundaries.

## Things to know

- **Not sandboxed.** FlareBar reads the folders, files, and `.zip` archives you drop on it.
- **No auto-updates.** Download new versions from [Releases](https://github.com/digit-life/FlareBar/releases); your Keychain tokens carry over.
- **Widget extension.** Desktop and Notification Center widgets require an Apple Developer Team-prefixed App Group. To enable the widget, build locally with `DEVELOPMENT_TEAM` set in `Configuration/Local.xcconfig` (see [CONTRIBUTING.md](CONTRIBUTING.md)).
- **Unsigned builds.** macOS may restrict notifications or launch-at-login for unsigned apps, especially outside `/Applications`.

## License

[MIT](LICENSE). Third-party acknowledgements: [ACKNOWLEDGEMENTS.md](ACKNOWLEDGEMENTS.md).

FlareBar is an independent open-source project and is not affiliated with or endorsed by Cloudflare, Inc. "Cloudflare" and "Cloudflare Pages" are trademarks of Cloudflare, Inc.
