<div align="center">

<img src="docs/images/social-card.png" alt="FlareBar: Cloudflare Pages in your macOS menu bar" width="640">

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![CI](https://github.com/digit-life/FlareBar/actions/workflows/ci.yml/badge.svg)](https://github.com/digit-life/FlareBar/actions/workflows/ci.yml)

**Cloudflare Pages in your macOS menu bar**

</div>

Watch your [Cloudflare Pages](https://pages.cloudflare.com) deployments, publish a folder, or roll back a
production deploy without opening the dashboard. [Install FlareBar](#install).

| Project list · Light | Deployment timeline · Light |
|---|---|
| ![Pages projects in light mode](docs/images/menu-light.png) | ![Deployment timeline in light mode](docs/images/detail-light.png) |

<details>
<summary>Dark mode screenshots</summary>

| Project list · Dark | Deployment timeline · Dark |
|---|---|
| ![Pages projects in dark mode](docs/images/menu-dark.png) | ![Deployment timeline in dark mode](docs/images/detail-dark.png) |

</details>

## Features

- **Status at a glance.** See the latest production deployment for each project across your Cloudflare accounts.
- **Drag to deploy.** Drop a folder, files, or a zip onto a project to deploy it, or onto the project list to create a new site.
- **Roll back or retry.** Restore an earlier production deployment or retry a failed build from the timeline.
- **Build logs.** Read the last lines of a failed build without leaving the panel.
- **Notifications and keyboard shortcuts.** Get notified when a deployment succeeds or fails. Press ⌃⌥F to open the panel from anywhere, then ⌘R to refresh.

## Requirements

macOS 14 (Sonoma) or later on Apple Silicon. You only need Xcode 26 (Swift 6.2) if you build from source.

## Install

1. Download the unsigned **FlareBar app zip** from the [latest GitHub Release](https://github.com/digit-life/FlareBar/releases/latest), not the source code archive.
2. Unzip it and drag `FlareBar.app` into `/Applications`.
3. Open FlareBar from Applications. If Gatekeeper blocks it, follow the steps for your macOS version below.

The app is not notarized because the project has no paid Apple Developer ID.

- **macOS 14:** Right-click `FlareBar.app` in Finder, choose **Open**, then click **Open** to confirm.
- **macOS 15 or later:** After the first blocked launch, go to **System Settings → Privacy & Security** and click **Open Anyway** for FlareBar.

If you trust the download and prefer Terminal, remove quarantine from just this app:

```sh
xattr -dr com.apple.quarantine /Applications/FlareBar.app
```

**Build from source** if you prefer, or if no app zip is available:

```sh
git clone https://github.com/digit-life/FlareBar.git
cd FlareBar
UNSIGNED_BUILD=1 ./scripts/make-app.sh
open build/FlareBar.app
```

## Getting started

Look for the flame in your menu bar, not the Dock. On first launch the panel offers two Cloudflare API token templates.
Pick one for the accounts you want to connect:

- **Monitor only:** *Account Settings: Read* and *Cloudflare Pages: Read*.
- **Deploy, roll back, retry, or create projects:** *Account Settings: Read* and *Cloudflare Pages: Edit*.

Paste the token into FlareBar. It stays in your Mac’s Keychain and is sent only to `api.cloudflare.com`.
See [SECURITY.md](SECURITY.md) for details.

## Usage

1. Click the flame in the menu bar to open the panel.
2. On first use, paste your token and click **Save to Keychain**.
3. Find your Pages project in the list and click it to see its deployment timeline.
4. To try a preview, drop your built site folder onto the project panel, keep the preview branch, and click **Start deployment**.

## Things to know

- **Not sandboxed.** FlareBar reads the files and folders you drop on it.
- **No auto-updates.** Download new versions from [Releases](https://github.com/digit-life/FlareBar/releases). Your token stays in Keychain.
- **No official Homebrew cask.** Use the app zip or build from source.
- **Widget.** To use the desktop or Notification Center widget, build locally and sign with your own development team. Set `DEVELOPMENT_TEAM` in `Configuration/Local.xcconfig` as described in [CONTRIBUTING.md](CONTRIBUTING.md).
- **Unsigned builds.** macOS may block notifications and launch at login, especially outside `/Applications`.

## Developers

See [CONTRIBUTING.md](CONTRIBUTING.md) to build and test FlareBar, or [Architecture](docs/ARCHITECTURE.md) for a tour of the code.

## License

[MIT](LICENSE). Third-party acknowledgements: [ACKNOWLEDGEMENTS.md](ACKNOWLEDGEMENTS.md).
FlareBar is an independent open-source project and is not affiliated with Cloudflare, Inc.
"Cloudflare" and "Cloudflare Pages" are trademarks of Cloudflare, Inc.
