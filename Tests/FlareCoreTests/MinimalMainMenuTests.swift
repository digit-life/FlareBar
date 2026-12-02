import AppKit
import Testing
@testable import FlareCore

@MainActor
struct MinimalMainMenuTests {
    @Test func editMenuDispatchesPasteAndSelectAll() throws {
        let menu = MinimalMainMenu.make()
        #expect(menu.items.count == 2)

        let edit = try #require(menu.items.last?.submenu)
        #expect(edit.title == "Edit")

        let paste = try #require(edit.items.first { $0.keyEquivalent == "v" })
        #expect(paste.title == "Paste")
        #expect(paste.action == #selector(NSText.paste(_:)))

        let selectAll = try #require(edit.items.first { $0.keyEquivalent == "a" })
        #expect(selectAll.title == "Select All")
        #expect(selectAll.action == #selector(NSText.selectAll(_:)))

        let cut = try #require(edit.items.first { $0.keyEquivalent == "x" })
        #expect(cut.action == #selector(NSText.cut(_:)))
        let copy = try #require(edit.items.first { $0.keyEquivalent == "c" })
        #expect(copy.action == #selector(NSText.copy(_:)))
    }

    @Test func appMenuKeepsQuit() throws {
        let appMenu = try #require(MinimalMainMenu.make().items.first?.submenu)
        let quit = try #require(appMenu.items.first { $0.keyEquivalent == "q" })
        #expect(quit.title == "Quit FlareBar")
        #expect(quit.action == #selector(NSApplication.terminate(_:)))
    }
}
