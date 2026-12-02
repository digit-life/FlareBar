import Foundation
import Testing
@testable import FlareWidgetShared

struct ProjectReferenceTests {
    @Test func roundTripPreservesAccountAndProjectIDs() throws {
        let reference = ProjectReference(accountID: "acc-a", projectID: "proj-1")
        let url = reference.url
        #expect(url.absoluteString == "flarebar://project?accountID=acc-a&projectID=proj-1")
        let parsed = try #require(ProjectReference(url: url))
        #expect(parsed == reference)
    }

    @Test func sameProjectNameDifferentAccountsHaveDistinctEntityIDs() {
        let a = ProjectReference(accountID: "account-a", projectID: "shared-name-id-1")
        let b = ProjectReference(accountID: "account-b", projectID: "shared-name-id-2")
        #expect(a.url.absoluteString != b.url.absoluteString)
        #expect(a != b)
    }

    @Test func percentEncodedValuesRoundTrip() throws {
        let reference = ProjectReference(accountID: "a c", projectID: "p/q")
        let parsed = try #require(ProjectReference(url: reference.url))
        #expect(parsed == reference)
    }

    @Test func rejectsEmptyIdentifiers() {
        #expect(ProjectReference(url: URL(string: "flarebar://project?accountID=&projectID=p")!) == nil)
        #expect(ProjectReference(url: URL(string: "flarebar://project?accountID=a&projectID=")!) == nil)
    }

    @Test func rejectsDuplicateQueryItems() {
        #expect(
            ProjectReference(url: URL(string: "flarebar://project?accountID=a&projectID=p&accountID=a")!) == nil
        )
    }

    @Test func rejectsExtraQueryItems() {
        #expect(
            ProjectReference(url: URL(string: "flarebar://project?accountID=a&projectID=p&foo=1")!) == nil
        )
    }

    @Test func rejectsOtherHostPathUserinfoPortFragment() {
        #expect(ProjectReference(url: URL(string: "https://project?accountID=a&projectID=p")!) == nil)
        #expect(ProjectReference(url: URL(string: "flarebar://other?accountID=a&projectID=p")!) == nil)
        #expect(ProjectReference(url: URL(string: "flarebar://project/extra?accountID=a&projectID=p")!) == nil)
        #expect(ProjectReference(url: URL(string: "flarebar://user:pass@project?accountID=a&projectID=p")!) == nil)
        #expect(ProjectReference(url: URL(string: "flarebar://project:443?accountID=a&projectID=p")!) == nil)
        #expect(ProjectReference(url: URL(string: "flarebar://project?accountID=a&projectID=p#frag")!) == nil)
    }

    @Test func acceptsQueryItemsInEitherOrder() throws {
        let parsed = try #require(
            ProjectReference(url: URL(string: "flarebar://project?projectID=p1&accountID=a1")!)
        )
        #expect(parsed.accountID == "a1")
        #expect(parsed.projectID == "p1")
        #expect(parsed.url.absoluteString == "flarebar://project?accountID=a1&projectID=p1")
    }
}
