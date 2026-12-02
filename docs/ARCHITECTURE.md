# Architecture

FlareBar is a menu bar app. All behaviour lives in a tested library (`FlareCore`); the app target is a thin
AppKit/SwiftUI shell around it.

## Targets

| Target | Kind | What it holds |
|---|---|---|
| `FlareCore` (`Sources/FlareCore`) | SwiftPM library | API client, stores, polling, direct upload, error and guidance text. No UI framework types beyond the status icon and the minimal main menu. |
| `FlareWidgetShared` (`Sources/FlareWidgetShared`) | SwiftPM library | The widget snapshot format and the `flarebar://` project reference, shared by the app and the widget. |
| `FlareBar` (`Sources/FlareBar`) | App (built by `FlareBar.xcodeproj`) | `NSStatusItem`, popover, detail panel, settings window, notifications adapter, global hotkey. |
| `FlareBarWidget` (`Sources/FlareBarWidget`) | WidgetKit extension | Reads the snapshot the app writes; has no network or Keychain access. |

`Package.swift` also declares `FlareBar` as an executable target so that `swift build` type-checks the shell, but
the real app (with its bundle, icon, URL scheme and widget) is built by the Xcode project via `scripts/make-app.sh`.

## Data flow

```mermaid
flowchart LR
    Keychain[(Keychain)] --> AccountStore
    AccountStore --> PollingEngine
    PollingEngine -->|CloudflareAPI| Cloudflare[(api.cloudflare.com)]
    PollingEngine --> ProjectStore
    PollingEngine --> DeploymentStore
    ProjectStore --> UI[Menu bar icon and panels]
    DeploymentStore --> UI
    UI -->|deploy / rollback / retry| PagesOperations
    PagesOperations -->|DirectUploadAPI| Cloudflare
    ProjectStore --> DeploymentNoticeCenter --> Notifications[System notifications]
    ProjectStore --> WidgetSnapshotService --> Snapshot[(App Group snapshot file)] --> Widget
```

## Where to start reading

| Type | File | Role |
|---|---|---|
| entry point | `Sources/FlareBar/main.swift` | Creates the application, installs the delegate. |
| `AppDelegate` | `Sources/FlareBar/FlareBarApp.swift` | Status item, popover and detail panel lifecycle, hotkey, notification delegate. |
| `AppModel` | `Sources/FlareBar/FlareBarApp.swift` | Composition root: wires the stores, the engine, operations, the router and notifications. |
| `CloudflareAPI`, `CloudflareClient` | `Sources/FlareCore/CloudflareClient.swift` | The REST protocol and its `URLSession` implementation. |
| `DirectUploadAPI` | `Sources/FlareCore/DirectUploadClient.swift` | The five direct-upload endpoints. |
| `TokenStore`, `KeychainTokenStore` | `Sources/FlareCore/KeychainTokenStore.swift` | Token persistence: one Keychain item per account plus an index in user defaults. |
| `AccountStore`, `ProjectStore` | `Sources/FlareCore/Stores.swift` | Observable ledgers of accounts and of projects per account. |
| `DeploymentStore` | `Sources/FlareCore/DeploymentStore.swift` | The selected project's deployments, logs and the mutation slot. |
| `ProjectSession` | `Sources/FlareCore/ProjectSession.swift` | Lifetime of the open project: selection, unconfirmed upload draft, pending rollback. |
| `PollingEngine` | `Sources/FlareCore/PollingEngine.swift` | Launch restore handshake and the polling loop (60 s closed, 10 s open, faster while a deployment is in flight). |
| `PagesOperations` | `Sources/FlareCore/PagesOperations.swift` | The single entry point for writes: stage, deploy, rollback, retry, create project. |
| `DirectUploadRun`, `UploadStore` | `Sources/FlareCore/DirectUploadRun.swift`, `UploadStore.swift` | The upload protocol sequence and its observable state. |
| `ExternalIntentRouter` | `Sources/FlareCore/ExternalIntentRouter.swift` | Routes widget deep links and notification actions. |
| `DeploymentNoticeCenter` | `Sources/FlareCore/DeploymentNoticeCenter.swift` | Decides when a notification is due; delivery is an adapter in the app target. |
| `TokenOnboarding`, `ErrorPresentation` | `Sources/FlareCore/TokenOnboarding.swift`, `ErrorPresentation.swift` | The only places that produce user-facing guidance and error sentences. |
| `AppHealth` | `Sources/FlareCore/AppHealth.swift` | Maps accounts and projects to the status shown in the menu bar icon. |
| `WidgetSnapshotService` | `Sources/FlareCore/WidgetSnapshotService.swift` | Projects the stores into the snapshot file the widget reads. |
| `AppStorageContainer` | `Sources/FlareCore/AppStorageContainer.swift` | The one user-defaults suite every persistent store receives. |

## Rules that keep it this way

- A view never talks to `CloudflareAPI` or the Keychain. It reads a store and calls a method on `AppModel`.
- Anything asynchronous that can be overtaken by the user (switching project, replacing a token) is guarded by a
  generation check inside `FlareCore`, not in the view.
- Text the user reads is assembled in `FlareCore` so it can be tested.
- The app talks to exactly one host, `api.cloudflare.com`. Adding another is a design decision, not a detail.

## Background reading

- [docs/cloudflare-pages-api-notes.md](cloudflare-pages-api-notes.md) — observed behaviour of the Cloudflare Pages
  API (limits, the direct-upload sequence, rollback and retry rules). Code comments cite it as "Phase 0 §N".
