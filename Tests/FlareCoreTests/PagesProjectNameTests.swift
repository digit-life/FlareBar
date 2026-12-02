import Foundation
import Testing
@testable import FlareCore

struct PagesProjectNameTests {
    @Test func slugLowercasesAndStripsInvalid() {
        #expect(PagesProjectName.slug(from: "My Site!") == "my-site")
        #expect(PagesProjectName.slug(from: "--Foo--Bar--") == "foo-bar")
        #expect(PagesProjectName.slug(from: "A") == "a")
        #expect(PagesProjectName.slug(from: "***") == "")
    }

    @Test func slugTruncatesTo58WithoutTrailingDash() {
        let raw = String(repeating: "a", count: 40) + "-" + String(repeating: "b", count: 40)
        let slug = PagesProjectName.slug(from: raw)
        #expect(slug.count <= 58)
        #expect(slug.first != "-")
        #expect(slug.last != "-")
        #expect(PagesProjectName.validationError(slug) == nil)
    }

    @Test func suggestedNameFromFolderZipAndFile() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("My Blog \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(PagesProjectName.suggested(from: [root]) == PagesProjectName.slug(from: root.lastPathComponent))

        let zip = root.appendingPathComponent("Cool App.zip")
        #expect(PagesProjectName.suggested(from: [zip]) == "cool-app")

        let file = root.appendingPathComponent("index.html")
        try Data("ok".utf8).write(to: file)
        #expect(PagesProjectName.suggested(from: [file]) == PagesProjectName.slug(from: root.lastPathComponent))
    }

    @Test func validationRejectsEmptyIllegalAndOversized() {
        #expect(PagesProjectName.validationError("") != nil)
        #expect(PagesProjectName.validationError("-abc") != nil)
        #expect(PagesProjectName.validationError("abc-") != nil)
        #expect(PagesProjectName.validationError("ABC") != nil)
        #expect(PagesProjectName.validationError(String(repeating: "a", count: 59)) != nil)
        #expect(PagesProjectName.validationError("my-site") == nil)
        #expect(PagesProjectName.validationError("a") == nil)
    }
}
