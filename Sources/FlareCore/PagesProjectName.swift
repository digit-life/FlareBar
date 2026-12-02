import Foundation

/// Cloudflare Pages 项目名：小写 `[a-z0-9-]`、首尾非 `-`、最长 58。
public enum PagesProjectName {
    public static let maxLength = 58

    /// 文件夹/zip 名 → 合法 slug；无法得到非空结果时返回空串。
    public static func slug(from raw: String) -> String {
        var result = ""
        var pendingDash = false
        for character in raw.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                if pendingDash, !result.isEmpty {
                    result.append("-")
                }
                pendingDash = false
                result.append(character)
            } else {
                pendingDash = true
            }
        }
        if result.count > maxLength {
            result = String(result.prefix(maxLength))
            while result.last == "-" {
                result.removeLast()
            }
        }
        return result
    }

    public static func suggested(from urls: [URL]) -> String {
        guard let first = urls.first else { return "" }
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory)
        if isDirectory.boolValue {
            return slug(from: first.lastPathComponent)
        }
        if first.pathExtension.lowercased() == "zip" {
            return slug(from: first.deletingPathExtension().lastPathComponent)
        }
        return slug(from: first.deletingLastPathComponent().lastPathComponent)
    }

    /// `nil` = 合法。
    public static func validationError(_ name: String) -> String? {
        if name.isEmpty {
            return String(localized: "The project name cannot be empty.", bundle: .module)
        }
        if name.count > maxLength {
            return String(localized: "The project name is at most \(maxLength) characters.", bundle: .module)
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        if name.unicodeScalars.contains(where: { !allowed.contains($0) }) {
            return String(localized: "The project name may only contain lowercase letters, digits and hyphens.", bundle: .module)
        }
        if name.first == "-" || name.last == "-" {
            return String(localized: "The project name cannot start or end with a hyphen.", bundle: .module)
        }
        return nil
    }
}
