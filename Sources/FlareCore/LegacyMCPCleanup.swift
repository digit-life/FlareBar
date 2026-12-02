import Foundation

/// 启动时 best-effort 删除旧版本地 MCP 遗留文件；失败忽略。
public enum LegacyMCPCleanup {
    public static let directoryName = "FlareBar"
    public static let fileNames = ["mcp.sock", "mcp-pairing.json", "mcp-adapter.json"]

    public static func removeLeftovers(
        in directory: URL,
        fileManager: FileManager = .default
    ) {
        for name in fileNames {
            try? fileManager.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    public static func removeFromApplicationSupport(fileManager: FileManager = .default) {
        guard let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        removeLeftovers(
            in: base.appendingPathComponent(directoryName, isDirectory: true),
            fileManager: fileManager
        )
    }
}
