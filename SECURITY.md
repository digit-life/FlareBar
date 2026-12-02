# Security

## Reporting a vulnerability

Please **do not open a public issue** for security problems. Use GitHub's private reporting instead:
open the repository's **Security** tab and choose **Report a vulnerability**. You will get a reply within a week.

Only the latest release is supported with security fixes.

## What FlareBar does with your data

- **Credentials.** You paste a Cloudflare API token. It is stored only in the macOS Keychain (a generic password
  item per account, readable after first unlock so that background polling works). It is never written to
  preferences, logs, notifications or the widget. FlareBar never reads wrangler's configuration or OAuth token.
- **Network.** The app talks to one host: `api.cloudflare.com`. There is no telemetry, analytics, crash reporting
  or automatic update check. Links you click (the Cloudflare dashboard, deployment URLs) open in your browser.
- **Least privilege.** A token with *Cloudflare Pages: Read* and *Account Settings: Read* is enough to monitor.
  Deploy, rollback, retry and creating a project need *Cloudflare Pages: Edit*.
- **Logs.** FlareBar logs to the macOS unified log (subsystem `com.flarebar.app`): HTTP status codes, Cloudflare
  error codes, Keychain status codes and account IDs. Tokens are never logged. If you attach logs to an issue,
  redact account IDs first.
- **Widget.** The app writes a small snapshot file (account and project names, deployment status and URLs — no
  token) into an App Group container that only the app and its widget can read. The widget extension is sandboxed
  and has no network or Keychain access.
- **Sandbox.** The main app is not sandboxed: it needs to read the folders you drop on it. It runs one helper
  process, `/usr/bin/ditto`, to unpack zip archives you drop into a temporary directory.

## Verifying a download

Every release publishes a `SHA256SUMS` file next to the zip. Compare it with `shasum -a 256 FlareBar-<version>.zip`.
