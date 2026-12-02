import Foundation
import Testing
@testable import FlareCore

struct ErrorPresentationTests {
    private struct Boom: Error {}
    private struct TokenBearing: Error, CustomStringConvertible {
        let secret: String
        var description: String { "bearer \(secret)" }
    }

    private let pollingRateLimited = "Rate-limited by Cloudflare; polling resumes automatically."
    private let pollingUnknown = "Temporarily unable to refresh; polling resumes automatically."
    private let actionUnknown = "An unknown error occurred; try again later."
    private let cancelled = "Canceled"

    private func cloudflareCases() -> [CloudflareError] {
        [
            .tokenInvalid,
            .permissionDenied,
            .rateLimited(retryAfterSeconds: nil),
            .rateLimited(retryAfterSeconds: 30),
            .offline,
            .api(status: 500, message: "upstream exploded", code: 7003),
            .opaque,
            .api(status: 403, message: "Unauthorized to access requested resource", code: 9109),
        ]
    }

    // MARK: banner

    @Test func menuSuppressesCredentialFailures() {
        #expect(ErrorPresentation.banner(.tokenInvalid, slot: .menu) == nil)
        #expect(ErrorPresentation.banner(.permissionDenied, slot: .menu) == nil)
    }

    @Test func detailShowsCredentialUserMessage() {
        #expect(ErrorPresentation.banner(.tokenInvalid, slot: .detail) == CloudflareError.tokenInvalid.userMessage)
        #expect(
            ErrorPresentation.banner(.permissionDenied, slot: .detail)
                == CloudflareError.permissionDenied.userMessage
        )
        #expect(ErrorPresentation.banner(.tokenInvalid, slot: .detail) != nil)
        #expect(ErrorPresentation.banner(.permissionDenied, slot: .detail) != nil)
    }

    @Test func rateLimitedPollingSentenceDiffersFromUserMessageOnBothSlots() {
        let limited = CloudflareError.rateLimited(retryAfterSeconds: nil)
        let withRetry = CloudflareError.rateLimited(retryAfterSeconds: 12)
        #expect(ErrorPresentation.banner(limited, slot: .menu) == pollingRateLimited)
        #expect(ErrorPresentation.banner(limited, slot: .detail) == pollingRateLimited)
        #expect(ErrorPresentation.banner(withRetry, slot: .menu) == pollingRateLimited)
        #expect(ErrorPresentation.banner(withRetry, slot: .detail) == pollingRateLimited)
        #expect(pollingRateLimited != limited.userMessage)
        #expect(limited.userMessage.contains("try again later"))
    }

    @Test func realAPIBannerContainsServerMessage() {
        let error = CloudflareError.api(status: 502, message: "upstream exploded", code: nil)
        #expect(ErrorPresentation.banner(error, slot: .menu) == error.userMessage)
        #expect(ErrorPresentation.banner(error, slot: .detail) == error.userMessage)
        #expect(ErrorPresentation.banner(error, slot: .menu)?.contains("upstream exploded") == true)
    }

    @Test func opaqueAPIStatusUsesPollingFallbackNotUserMessage() {
        let error = CloudflareError.opaque
        #expect(ErrorPresentation.banner(error, slot: .menu) == pollingUnknown)
        #expect(ErrorPresentation.banner(error, slot: .detail) == pollingUnknown)
        #expect(pollingUnknown != error.userMessage)
        #expect(error.userMessage == "Cloudflare API error: \(ErrorPresentation.opaqueUnwrapMessage)")
    }

    @Test func remainingCasesUseUserMessageOnBothSlots() {
        for error in [
            CloudflareError.offline,
            .api(status: 500, message: "upstream exploded", code: 7003),
        ] {
            #expect(ErrorPresentation.banner(error, slot: .menu) == error.userMessage)
            #expect(ErrorPresentation.banner(error, slot: .detail) == error.userMessage)
        }
    }

    @Test func bannerMatrixNeverContainsBoomTypeName() {
        for error in cloudflareCases() {
            for slot: BannerSlot in [.menu, .detail] {
                if let text = ErrorPresentation.banner(error, slot: slot) {
                    #expect(!text.contains("Boom"))
                }
            }
        }
    }

    // MARK: action

    @Test func actionMapsKnownTypesToUserMessages() {
        #expect(ErrorPresentation.action(CancellationError()) == cancelled)
        #expect(ErrorPresentation.action(CloudflareError.tokenInvalid) == CloudflareError.tokenInvalid.userMessage)
        #expect(
            ErrorPresentation.action(CloudflareError.rateLimited(retryAfterSeconds: nil))
                == CloudflareError.rateLimited(retryAfterSeconds: nil).userMessage
        )
        #expect(ErrorPresentation.action(PagesOperationError.busy) == PagesOperationError.busy.userMessage)
        #expect(
            ErrorPresentation.action(PagesOperationError.pagesEditRequired)
                == PagesOperationError.pagesEditRequired.userMessage
        )
        #expect(
            ErrorPresentation.action(PagesOperationError.projectNameTaken("taken"))
                == "The project name \"taken\" is taken; choose another."
        )
        #expect(
            ErrorPresentation.action(PagesOperationError.projectNameInvalid("Invalid project name"))
                == "Invalid project name: Invalid project name"
        )
        #expect(
            ErrorPresentation.action(
                CloudflareError.api(
                    status: 403, message: "Unauthorized to access requested resource", code: 9109
                )
            )
                == PagesOperationError.pagesEditRequired.userMessage
        )
        #expect(
            ErrorPresentation.action(InvalidAccountIDError(accountIDs: ["zz"]))
                == InvalidAccountIDError(accountIDs: ["zz"]).userMessage
        )
        #expect(
            ErrorPresentation.action(SiteCollectorError.functionsDirectory)
                == UploadStore.describe(SiteCollectorError.functionsDirectory)
        )
        #expect(
            ErrorPresentation.action(SiteCollectorError.emptySite)
                == UploadStore.describe(SiteCollectorError.emptySite)
        )
    }

    @Test func actionAnonymousErrorUsesFallbackWithoutTypeName() {
        let text = ErrorPresentation.action(Boom())
        #expect(text == actionUnknown)
        #expect(!text.contains("Boom"))
        struct Described: LocalizedError { var errorDescription: String? { "人话" } }
        #expect(ErrorPresentation.action(Described()) == actionUnknown)
        #expect(!ErrorPresentation.action(Described()).contains("人话"))
        #expect(!ErrorPresentation.action(Described()).contains("Described"))
    }

    @Test func actionNeverNilAndNeverContainsBoom() {
        let samples: [Error] = [
            CancellationError(),
            CloudflareError.offline,
            CloudflareError.opaque,
            PagesOperationError.failed("x"),
            InvalidAccountIDError(accountIDs: ["aa"]),
            SiteCollectorError.pathConflict(path: "a/b"),
            Boom(),
        ]
        for error in samples {
            let text = ErrorPresentation.action(error)
            #expect(!text.isEmpty)
            #expect(!text.contains("Boom"))
        }
    }

    // MARK: UnexpectedErrorLog

    @Test func unexpectedLogLineContainsTypeNameWithoutTokenOrBearer() {
        let secret = "cf-secret-token-should-never-appear"
        let line = UnexpectedErrorLog.line(TokenBearing(secret: secret))
        #expect(line.hasPrefix("unexpected error"))
        #expect(line.contains("TokenBearing"))
        #expect(!line.contains(secret))
        #expect(!line.lowercased().contains("bearer"))
        #expect(!line.contains(String(describing: TokenBearing(secret: secret))))
    }

    @Test func unexpectedLogForAPIErrorOmitsMessage() {
        let secret = "cf-secret-token-should-never-appear"
        let error = CloudflareError.api(status: 500, message: "bearer \(secret)", code: 8000069)
        let line = UnexpectedErrorLog.line(error)
        #expect(line.contains("CloudflareError"))
        #expect(line.contains("status=500"))
        #expect(line.contains("cloudflareCode=8000069"))
        #expect(!line.contains(secret))
        #expect(!line.lowercased().contains("bearer"))
    }

    @Test func opaqueAPIWrapsAsMinusOneWithoutLeakingTypeName() {
        let wrapped = ErrorPresentation.opaqueAPI(from: Boom())
        #expect(wrapped == .opaque)
        #expect(ErrorPresentation.opaqueUnwrapMessage != String(describing: Boom()))
        #expect(!ErrorPresentation.opaqueUnwrapMessage.contains("Boom"))
        #expect(ErrorPresentation.banner(wrapped, slot: .menu) == pollingUnknown)
        #expect(!ErrorPresentation.action(wrapped).contains("Boom"))
    }
}
