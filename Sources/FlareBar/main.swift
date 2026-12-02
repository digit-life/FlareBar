import AppKit
import FlareCore

// 必须从 .app 包启动：UserNotifications 在没有 bundle 的进程里会直接抛异常，
// URL scheme、Widget、登录项也都依赖 bundle。
guard Bundle.main.bundleIdentifier != nil else {
    FileHandle.standardError.write(Data("""
    FlareBar must be launched from an app bundle; `swift run` is not supported.
    Build and open a development bundle with:

        UNSIGNED_BUILD=1 ./scripts/make-app.sh debug && open build/FlareBar.app

    """.utf8))
    exit(64)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated { MinimalMainMenu.install(on: app) }

app.run()
