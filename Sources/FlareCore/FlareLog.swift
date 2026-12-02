import Foundation
import os

/// FlareCore 统一 `os.Logger` subsystem。token 链路用 category `"token"`。
enum FlareLog {
    static let subsystem = "com.flarebar.app"
}

protocol FlareLogging: Sendable {
    func info(_ message: String)
    func error(_ message: String)
}

struct OSFlareLogger: FlareLogging {
    private let logger: Logger

    init(category: String) {
        logger = Logger(subsystem: FlareLog.subsystem, category: category)
    }

    func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }

    func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
    }
}

/// token 验证 / Keychain 写入的日志文案。只含 status、CF code、account id、osstatus；不含 token 明文。
enum TokenFlowLog {
    static func verificationStarted() -> String {
        "token verification started"
    }

    static func verificationSucceeded(accountCount: Int) -> String {
        "token verification succeeded accountCount=\(accountCount)"
    }

    /// addToken 失败行专用：HTTP status 与可选 CF code；传输层失败（offline）status 为 nil。
    static func httpFailure(status: Int?, cloudflareCode: Int?) -> String {
        var parts = ["token verification failed"]
        if let status {
            parts.append("status=\(status)")
        } else {
            parts.append("offline")
        }
        if let cloudflareCode {
            parts.append("cloudflareCode=\(cloudflareCode)")
        }
        return parts.joined(separator: " ")
    }

    static func verificationFailed(_ error: Error) -> String {
        var parts = ["token verification failed"]
        if let cloudflare = error as? CloudflareError {
            if let status = cloudflare.httpStatus {
                parts.append("status=\(status)")
            }
            if let code = cloudflare.cloudflareCode {
                parts.append("cloudflareCode=\(code)")
            }
            if cloudflare.httpStatus == nil {
                parts.append("offline")
            }
            return parts.joined(separator: " ")
        }
        if error is InvalidAccountIDError {
            parts.append("invalid account id")
            return parts.joined(separator: " ")
        }
        if let keychain = error as? KeychainError {
            parts.append("keychain osstatus=\(keychain.osstatus)")
            return parts.joined(separator: " ")
        }
        parts.append(String(describing: type(of: error)))
        return parts.joined(separator: " ")
    }

    static func keychainSaveSucceeded(accountID: String) -> String {
        "keychain save succeeded accountID=\(accountID)"
    }

    static func keychainSaveFailed(accountID: String, osstatus: OSStatus) -> String {
        "keychain save failed accountID=\(accountID) osstatus=\(osstatus)"
    }

    /// 撤销时 Keychain 删除失败的日志行：只含 account id 与 osstatus，不含 token 明文。
    static func keychainDeleteFailed(accountID: String, error: Error) -> String {
        var parts = ["keychain delete failed", "accountID=\(accountID)"]
        if let keychain = error as? KeychainError {
            parts.append("osstatus=\(keychain.osstatus)")
        } else {
            parts.append(String(describing: type(of: error)))
        }
        return parts.joined(separator: " ")
    }
}
