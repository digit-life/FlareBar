# Changelog

All notable user-facing changes to FlareBar are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Engineering notes (refactors, benchmark numbers, test
infrastructure) live in [docs/engineering-log.md](docs/engineering-log.md).

## Unreleased

## 0.7.0 — 2026-12-06

### Changed

- Redesigned the menu bar popover, floating project detail panel, direct-upload flow, onboarding/token entry, 3-tab Settings window (`Accounts`, `General & Shortcuts`, `About`), and desktop widgets with the Tahoe Glass Utility visual system (Liquid Glass on macOS 26+, translucent material fallback on macOS 14–15, Reduce Transparency/Motion support, opaque content cards, 2-line project rows, dark inline failure log terminal, and updated AppIcon without edge fringe).

## 0.6.0 — 2026-12-02

### Changed

- The public project home is [digit-life/FlareBar](https://github.com/digit-life/FlareBar). The first public
  binary is unsigned / ad-hoc (not notarized). Gatekeeper: right-click Open, Open Anyway, or
  `xattr -dr com.apple.quarantine`. There is no official Homebrew cask. The widget needs a local Team.

### Fixed

- The project detail panel no longer drifts off-screen on small displays or when the menu bar icon sits near a
  screen edge: it is clamped to the visible screen the same way as the main panel.
- Dropping content that contains a named pipe, socket or other non-regular file now stops the scan right away
  with a clear message naming that file, instead of silently counting it as an empty file and hanging the
  upload forever.
- When saving a token that covers several accounts fails partway through the Keychain writes, the app now rolls
  the half-written entry back: the menu shows the add-token guidance again instead of a state with neither
  usable accounts nor guidance.
- Revoking an account whose Keychain entry could not be deleted now says so in Settings (the account could come
  back after a restart) instead of silently pretending the revoke worked.
- Fixed the API token field appearing invisible inside the grouped Settings form, made the Settings window resizable
  with a taller default size, left-aligned multiline token links, and removed the duplicate empty-token notice in
  Settings.
- Fixed the menu bar panel failing to stay open on cold first launch when no Cloudflare token is saved yet.
- Fixed relative timestamps in the menu header, project list, and deployment timeline showing "N seconds ago" right
  after a refresh when the minute-aligned timeline tick lagged behind the wall clock.
- Fixed the project detail header showing a redundant "Environment" label next to the Production/Preview control
  (truncating long project names), aligned deployment cards with the upload area, added rounded containers and drop
  zone padding to upload sections, added an expand/collapse indicator (and log hint on failed rows) to deployments,
  replaced "0 bytes / … · buckets 0/1" with "Uploading …" for single-bucket uploads, and added a Cancel button while
  scanning dropped files.
- New project creation now hides the project-list account filter, shows the dropped source summary with file count,
  total size, 80% limit warnings, and field labels, and scans dropped files before calling Cloudflare so invalid
  drops report an error in the form without leaving an orphan empty project behind.
- Fixed a release-build issue where fetching paginated project lists, polling accounts concurrently, and restoring
  saved accounts at launch could drop results when compiled with Swift 6.4 optimizations.
- Panel shortcuts (⌘R, ⌘, and the others listed in Settings) now also work in a project's detail panel.
- Quitting while an upload is in progress asks for confirmation instead of silently interrupting it.
- An account whose projects have never loaded no longer says "Fetching projects…" forever when the request keeps
  failing; it says that loading failed and is being retried, with the reason when no banner is showing it.
- The green "Connected to … accounts" confirmation goes away once you close the panel or the Settings window,
  instead of staying until you quit.
- ⌘W now closes the Settings window and a project's detail panel.
  It leaves the focused menu bar popover and any windows behind it open.
- When notifications for FlareBar are turned off in System Settings, the Settings window now says so and links
  straight to the notification settings, instead of showing the switch as on while nothing is delivered.
- In Simplified Chinese the Copy button on a deployment is now translated, and the widget extension's name is no
  longer shown in Chinese on systems set to another language.
- Localization fixes: the Refresh / Settings / Quit actions at the bottom of the panel, the Production / Preview
  tabs and a few labels in the deployment list are now translated in Simplified Chinese; in English, counts of
  one read correctly ("1 file", "1 account", "Your project is deployed.").
- The new-project form now checks the project name before asking you to confirm a production deploy, and
  explains what is wrong right under the field — including when the dropped folder's name (for example a
  Chinese one) cannot be turned into a project name.
- Relative times in the project list, the deployment timeline and the "last refreshed" header no longer freeze
  at the value they had when a row was first shown; they now update every minute.
- The upload progress area now says what is happening: while files are being prepared it shows
  "Preparing…" with an activity bar instead of "Zero KB / Zero KB · buckets 0/0", and a small upload no longer
  sits at 0% until it suddenly finishes.
- Dropping a large folder or zip no longer freezes the app while it is scanned: scanning runs in the background,
  the drop zone shows that it is in progress, and dropping something else or leaving the project cancels it.
- A file that changes on disk while its site is being uploaded now stops the upload with a clear message
  instead of risking a broken deployment.
- Direct upload no longer fails on slow connections: asset uploads are no longer cut off after 30 seconds,
  transient upload failures are retried automatically, and an expired upload token is refreshed mid-upload.
- On first launch with no saved token, the panel opens by itself with setup guidance and two token links
  (read-only, or deploy-capable with Pages Edit). Entering a token that reaches zero accounts now shows a red
  error and keeps what you typed; a Keychain write failure is reported as such, not as an invalid token.
- After a restart the panel no longer claims that no token has been entered while saved accounts are still
  being restored; it shows "restoring saved accounts" instead.
- **Direct upload and symlinks (high severity).** A symlink pointing outside the dropped folder could be
  published under a garbage path, and a symlink pointing inside it could abort the upload with a false
  "path conflict". Symlinks are now collected under their own name.
- Accounts added, revoked or re-entered while the app is still restoring at launch are no longer lost,
  resurrected, or overwritten with a stale token.
- Results of requests that were started with an old token are discarded after you replace or revoke that token,
  so a late "unauthorized" answer can no longer mark a fresh token as invalid.
- The upload progress bar no longer stalls on sites that contain duplicate files; sites made only of empty files
  show a full bar.
- Cancelling an upload always takes effect, no longer shows a "cancelled" alert in the new-project flow, and no
  longer sends a notification.
- An unconfirmed upload draft is discarded when you switch projects, close the panel or revoke the account,
  instead of showing up under another project.
- Rollback from the menu re-checks the live production deployment before rolling back, even when the panel had
  no cached production deployment.
- The production confirmation uses the project's current production branch, so changing it in the Cloudflare
  dashboard after dropping files still asks for confirmation.
- A zip that fails to deploy no longer leaves its temporary extraction folder behind.
- Widget links and notifications for an account whose token has expired or lacks permission now say which of
  the two it is, and open Settings.
- The failed-build log header shows the same number of lines as the log tail (40); quickly expanding and
  collapsing a failed deployment no longer requests its log again.
- Quitting during a poll is no longer reported as "network unreachable".
- Closing the panel or switching projects hides finished upload banners that belong to other projects. A
  finished upload that completed while the panel was closed is still there when you reopen that project.
  Reopening a project no longer leaves a failed-build log stuck on loading.
- A failed first deploy when creating a project now shows only the failure banner, without a second alert.
- Toggling Open at Login still works when the setting had drifted from what macOS reports. A failure to
  register the login item no longer shows the raw system error.
- A failed rollback or retry no longer leaves its error showing after you switch between Production and Preview.
- Roll back is no longer offered on every deployment (where clicking it did nothing) once a project has disappeared
  from the project list, for example after its account's token expired.

### Added

- The project detail panel links to the Cloudflare dashboard: the project page, each deployment's page (where
  the full build log is), and a pointer to older deployments when the list is full.
- The project list can be used from the keyboard: with the panel open, ↑ / ↓ move the highlight and Return
  opens the project. Rows also highlight under the pointer, their tooltip starts with the deployment status,
  and VoiceOver announces them as buttons.
- Creating a new project asks for confirmation before the first production deploy, matching the upload path.
- The menu bar icon shows a tooltip summarizing credentials and project health.
- Menu rows and the menu bar button expose VoiceOver labels (status word plus relative time).
- VoiceOver announces each deployment's status and can expand it; hovering a deployment's time shows the exact
  date and time.

### Changed

- The first public binary is unsigned / ad-hoc; it is not Developer ID signed or notarized.
- The global hotkey (⌃⌥F) now hides the panel when it is already open, like clicking the menu bar icon.
- Deployment notifications name the project and are grouped per project in Notification Center.
- With many projects, polling now spaces itself out so that FlareBar uses at most a quarter of your Cloudflare API
  rate limit (which wrangler, CI and the dashboard share), and when Cloudflare does rate-limit it, FlareBar waits as
  long as Cloudflare asks before trying again. Accounts with a few dozen projects poll exactly as before.
- Direct upload uses far less memory: files are hashed one at a time and only the files that actually need
  uploading are read back, bucket by bucket, instead of holding the whole site in memory.
- The interface defaults to English with a Simplified Chinese localization covering the menu, panels,
  notifications, widget and error messages.
- Faster panels: opening a project, switching between Production and Preview, and opening the popover all
  render noticeably faster.
- Faster launch: stored tokens are read from the Keychain in one batch off the main thread, and after a restart
  all project pages are requested in parallel on the first poll.
- Lower background CPU: API responses that have not changed are no longer decoded again.

## 0.5.2 — 2026-10-13

### Changed

- Polling fetches all accounts and all project pages concurrently; a token that covers several accounts is
  verified once at launch.
- Opening a project or switching environment only loads that project's deployments, and the other environment
  is prefetched so that switching shows cached data immediately.
- With many projects the popover scrolls instead of growing past the screen.
- The interface no longer rebuilds when a poll returns unchanged data.

### Fixed

- Revoking an account or replacing its token while a poll is in flight no longer brings the old data back.

## 0.5.1 — 2026-10-12

### Changed

- Direct upload pre-processing is about 300 times faster (a 30 MB, 400-file site: 7.7 s → 24 ms).

## 0.5.0 — 2026-10-12

### Added

- New flame logo: the menu bar icon adapts to light and dark menu bars, and its core shows the deployment status
  (green, orange, red, grey). New app icon.

### Changed

- When deploy, rollback, retry or creating a project is rejected with HTTP 403, the message now says to change
  the token's Cloudflare Pages permission from Read to Edit.

### Removed

- The local MCP server. Automation should use `wrangler` (`wrangler pages deploy`, `wrangler pages deployment list`).
  Leftover `mcp.sock`, `mcp-pairing.json` and `mcp-adapter.json` files are deleted at launch.

Versions before 0.5.0 were private betas without a changelog.
