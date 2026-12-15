import DistillCore
import Foundation
import Testing

@testable import DistillSystem

@MainActor
@Suite struct InstalledAppsTests {
    @Test func anAppInTheTrashIsNotInstalled() {
        #expect(InstalledApps.isInTrash(URL(fileURLWithPath: "/Users/someone/.Trash/Old.app")))
        #expect(!InstalledApps.isInTrash(URL(fileURLWithPath: "/Applications/New.app")))
        #expect(!InstalledApps.isInTrash(URL(fileURLWithPath: "/Applications/Trash Can.app")))
    }

    @Test func theNameIsWhatFinderShowsWithoutTheExtension() {
        let name = InstalledApps.displayName(at: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
        #expect(!name.isEmpty && !name.hasSuffix(".app"))
    }

    @Test func anInstalledAppHasANameAndAMissingOneDoesNot() {
        #expect(InstalledApps.name(for: "com.apple.finder") != nil)
        #expect(InstalledApps.name(for: "no.such.app.anywhere") == nil)
    }

    @Test func runningAppsHaveIdsAndNames() {
        for app in InstalledApps.running() { #expect(!app.bundleID.isEmpty && !app.name.isEmpty) }
    }

    @Test func anAppChosenByPlaceGivesItsIdAndNameAndAFolderGivesNothing() throws {
        let terminal = InstalledApps.app(at: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
        #expect(terminal?.bundleID == "com.apple.Terminal")
        #expect(InstalledApps.app(at: URL(fileURLWithPath: "/no/such/place.app")) == nil)
    }
}
