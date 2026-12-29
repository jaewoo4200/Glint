import Foundation
import GlintCore
@testable import GlintFakes
import Testing

/// The fake world's classic login items resolve their URL anew at every read, as LaunchServices does: an entry whose
/// app went to the Trash follows it there, and one whose app is gone for good has no URL. A fake that kept the old
/// URL hid the live uninstall's bug (it matched the URL of before the move) until the review of 2026-11-25.
@Suite struct ClassicLoginItemFakeTests {
    private static let figma = "/Applications/Figma.app"

    @Test func anEntryFollowsItsAppToTheTrashAndIsFoundThereById() throws {
        // Arrange
        let world = FakeWorld(sample: .standard)
        let classic = FakeClassicLoginItems(world: world)
        let before = try #require(classic.list()?.first { $0.name == "Figma" })

        // Act
        _ = world.moveToTrash(Self.figma)
        let after = try #require(classic.list()?.first { $0.name == "Figma" })
        let exact = classic.remove(before)
        let byIdInTheTrash = classic.remove(before) { url in url.map(ClassicLoginItemTarget.isInTrash) ?? true }

        // Assert: the URL of before the move no longer matches; by id, at its place in the Trash, it does
        #expect(after.itemID == before.itemID && after.url != before.url)
        #expect(after.url.map(ClassicLoginItemTarget.isInTrash) == true)
        #expect(throws: GlintError.self) { try exact.get() }
        #expect(throws: Never.self) { try byIdInTheTrash.get() }
        #expect(classic.list()?.contains { $0.name == "Figma" } == false)
    }

    @Test func anEntryWhoseAppIsGoneForGoodHasNoURLAndIsListedAsBroken() throws {
        // Arrange
        let world = FakeWorld(sample: .standard)

        // Act
        _ = world.remove(Self.figma)
        let entry = try #require(world.classicLoginItems.first { $0.name == "Figma" })
        let brokenRows = FakeToolRunner(world: world).rows(.brokenLoginItems).map(\.name)

        // Assert
        #expect(entry.url == nil)
        #expect(brokenRows.contains("Figma"))
    }

    @Test func anEntryWhoseAppIsStillThereKeepsItsURL() throws {
        // Act
        let entry = try #require(FakeWorld(sample: .standard).classicLoginItems.first { $0.name == "Figma" })

        // Assert
        #expect(entry.url.flatMap(ClassicLoginItemTarget.standardizedPath) == Self.figma)
    }
}
