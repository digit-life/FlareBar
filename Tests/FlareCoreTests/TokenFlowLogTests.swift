import Testing
import Foundation
import Security
@testable import FlareCore

final class RecordingFlareLog: FlareLogging, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func info(_ message: String) { lock.withLock { lines.append(message) } }
    func error(_ message: String) { lock.withLock { lines.append(message) } }
    var recorded: [String] { lock.withLock { lines } }
}

struct TokenFlowLogTests {
    private let secret = "cf-secret-token-should-never-appear"

    @Test func messagesNeverIncludeTokenPlaintext() {
        let failed401 = TokenFlowLog.verificationFailed(CloudflareError.tokenInvalid)
        let failedAPI = TokenFlowLog.verificationFailed(
            CloudflareError.api(status: 500, message: "boom", code: 7003)
        )
        let http = TokenFlowLog.httpFailure(status: 401, cloudflareCode: 10000)
        let saved = TokenFlowLog.keychainSaveSucceeded(accountID: "000000000000000000000000000000a1")
        for line in [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.verificationSucceeded(accountCount: 0),
            failed401,
            failedAPI,
            http,
            saved,
            TokenFlowLog.keychainSaveFailed(accountID: "000000000000000000000000000000a1", osstatus: errSecAuthFailed),
        ] {
            #expect(!line.contains(secret))
            #expect(!line.lowercased().contains("bearer"))
        }
        #expect(failed401.contains("status=401"))
        #expect(!failed401.contains("cloudflareCode="))
        #expect(failedAPI.contains("status=500"))
        #expect(failedAPI.contains("cloudflareCode=7003"))
        #expect(!failedAPI.contains("boom"))  // envelope message 不进日志行
        #expect(http == "token verification failed status=401 cloudflareCode=10000")
        #expect(TokenFlowLog.verificationSucceeded(accountCount: 0).contains("accountCount=0"))
        #expect(TokenFlowLog.verificationFailed(CloudflareError.offline).contains("offline"))
    }

    @Test func cloudflareErrorExposesStatusAndStructuredCode() {
        #expect(CloudflareError.tokenInvalid.httpStatus == 401)
        #expect(CloudflareError.permissionDenied.httpStatus == 403)
        #expect(CloudflareError.offline.httpStatus == nil)
        #expect(CloudflareError.offline.cloudflareCode == nil)
        let api = CloudflareError.api(status: 500, message: "You cannot update the source object.", code: 8000069)
        #expect(api.httpStatus == 500)
        #expect(api.cloudflareCode == 8000069)
        #expect(CloudflareError.tokenInvalid.cloudflareCode == nil)
    }

    @MainActor
    @Test func addTokenLogsStartSuccessCountWithoutToken() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: "000000000000000000000000000000a1", name: "One"),
        ])
        let recorder = RecordingFlareLog()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api, log: recorder)
        _ = try await accounts.addToken("  \(secret)  ")
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.verificationSucceeded(accountCount: 1),
        ])
        #expect(recorder.recorded.allSatisfy { !$0.contains(secret) })
    }

    @MainActor
    @Test func addTokenEmptyAccountsLogsSuccessCountZero() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([])
        let recorder = RecordingFlareLog()
        let store = InMemoryTokenStore()
        let accounts = AccountStore(tokenStore: store, api: api, log: recorder)
        let added = try await accounts.addToken(secret)
        #expect(added.isEmpty)
        #expect(!accounts.hasAnyToken)
        #expect(try store.allAccountIDs().isEmpty)
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.verificationSucceeded(accountCount: 0),
        ])
        #expect(recorder.recorded.allSatisfy { !$0.contains(secret) })
    }

    @MainActor
    @Test func addToken401LogsStatusWithoutToken() async {
        let api = FakeAPI()
        api.accountsResult = .failure(CloudflareError.tokenInvalid)
        let recorder = RecordingFlareLog()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api, log: recorder)
        await #expect(throws: CloudflareError.tokenInvalid) {
            try await accounts.addToken(secret)
        }
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.verificationFailed(CloudflareError.tokenInvalid),
        ])
        #expect(recorder.recorded[1].contains("status=401"))
        #expect(recorder.recorded.allSatisfy { !$0.contains(secret) })
    }

    @MainActor
    @Test func addTokenAPIErrorLogsStatusAndCloudflareCode() async {
        let api = FakeAPI()
        let error = CloudflareError.api(status: 500, message: "internal", code: 7003)
        api.accountsResult = .failure(error)
        let recorder = RecordingFlareLog()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api, log: recorder)
        await #expect(throws: error) {
            try await accounts.addToken(secret)
        }
        #expect(recorder.recorded.last == TokenFlowLog.verificationFailed(error))
        #expect(recorder.recorded.last?.contains("status=500") == true)
        #expect(recorder.recorded.last?.contains("cloudflareCode=7003") == true)
        #expect(recorder.recorded.allSatisfy { !$0.contains(secret) })
    }

    @MainActor
    @Test func addToken403LogsStatusWithoutToken() async {
        let api = FakeAPI()
        api.accountsResult = .failure(CloudflareError.permissionDenied)
        let recorder = RecordingFlareLog()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api, log: recorder)
        await #expect(throws: CloudflareError.permissionDenied) {
            try await accounts.addToken(secret)
        }
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.verificationFailed(CloudflareError.permissionDenied),
        ])
        #expect(recorder.recorded[1].contains("status=403"))
        #expect(recorder.recorded.allSatisfy { !$0.contains(secret) })
    }

    @MainActor
    @Test func addTokenEmptyLogsFailureWithoutNetworkToken() async {
        let api = FakeAPI()
        let recorder = RecordingFlareLog()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api, log: recorder)
        await #expect(throws: CloudflareError.tokenInvalid) {
            try await accounts.addToken("   ")
        }
        #expect(api.calls.isEmpty)
        #expect(recorder.recorded == [
            TokenFlowLog.verificationStarted(),
            TokenFlowLog.verificationFailed(CloudflareError.tokenInvalid),
        ])
    }

    @MainActor
    @Test func addTokenMalformedAccountIDLogsWithoutToken() async {
        let api = FakeAPI()
        api.accountsResult = .success([CloudflareAccount(id: "a1", name: "Bad")])
        let recorder = RecordingFlareLog()
        let accounts = AccountStore(tokenStore: InMemoryTokenStore(), api: api, log: recorder)
        await #expect(throws: InvalidAccountIDError.self) {
            try await accounts.addToken(secret)
        }
        #expect(recorder.recorded.first == TokenFlowLog.verificationStarted())
        #expect(recorder.recorded.last == TokenFlowLog.verificationFailed(InvalidAccountIDError(accountIDs: ["a1"])))
        #expect(recorder.recorded.allSatisfy { !$0.contains(secret) })
    }

    @Test func httpFailureOmitsCodeWhenMissing() {
        #expect(TokenFlowLog.httpFailure(status: 401, cloudflareCode: nil) == "token verification failed status=401")
        #expect(CloudflareError.api(status: 500, message: "no code here", code: nil).cloudflareCode == nil)
    }

    @Test func httpFailureMarksOfflineWhenStatusMissing() {
        #expect(TokenFlowLog.httpFailure(status: nil, cloudflareCode: nil) == "token verification failed offline")
        #expect(!TokenFlowLog.httpFailure(status: nil, cloudflareCode: nil).contains("status="))
    }

    /// 协议默认实现转发 accounts()：FakeAPI 这类无诊断 adapter 不必实现 verifyToken，
    /// 失败行经通用 catch 走 verificationFailed（无 cloudflareCode=）。
    @Test func verifyTokenDefaultForwardsToAccounts() async throws {
        let api = FakeAPI()
        api.accountsResult = .success([
            CloudflareAccount(id: "000000000000000000000000000000a1", name: "One"),
        ])
        let viaDefault = try await api.verifyToken(secret)
        #expect(viaDefault.map(\.id) == ["000000000000000000000000000000a1"])

        api.accountsResult = .failure(CloudflareError.tokenInvalid)
        await #expect(throws: CloudflareError.tokenInvalid) {
            _ = try await api.verifyToken(secret)
        }
    }

}
