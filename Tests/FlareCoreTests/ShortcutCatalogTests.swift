import Testing
import Foundation
@testable import FlareCore

struct ShortcutCatalogTests {
    @Test func panelChordsAreUnique() {
        let chords = ShortcutCatalog.panel.map(\.chord)
        #expect(Set(chords).count == chords.count)
    }

    @Test func lookupRoundTripsDefaultBindings() {
        for command in FlareCommand.allCases {
            guard let chord = ShortcutCatalog.chord(for: command) else {
                Issue.record("missing chord for \(command)")
                continue
            }
            #expect(ShortcutCatalog.command(matching: chord) == command)
        }
    }

    @Test func unknownChordMatchesNothing() {
        #expect(ShortcutCatalog.command(matching: KeyChord(key: "z", commandKey: true)) == nil)
    }

    @Test func displayUsesMacModifierGlyphs() {
        #expect(ShortcutCatalog.globalOpenPanel.display == "⌃⌥F")
        #expect(KeyChord(key: ",", commandKey: true).display == "⌘,")
        #expect(KeyChord(key: "r", commandKey: true).display == "⌘R")
    }
}
