import Foundation
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor @Suite struct MenuPanelCustomizationF057Tests {
    private typealias Preferences = MenuPanelCustomization
    private typealias Indicator = Preferences.Indicator

    @Test(arguments: [
        nil,
        "broken preferences",
        #"{"layout":"row","indicators":["battery"]}"#,
        #"{"isEnabled":"true","layout":"row","indicators":["battery"]}"#,
        #"{"isEnabled":true,"layout":"row","indicators":42}"#
    ] as [String?])
    func missingLegacyOrCorruptPreferencesKeepTheOriginalPanel(_ stored: String?) throws {
        try withDefaults { defaults in
            defaults.set(stored, forKey: Preferences.preferenceKey)
            let loaded = storage(in: defaults).wrappedValue
            #expect(!loaded.isEnabled)
            #expect(defaults.string(forKey: Preferences.preferenceKey) == stored)
        }
    }

    @Test func loadingKeepsTheFirstFourUniqueKnownIndicatorsInOrder() throws {
        try withDefaults { defaults in
            defaults.set(#"{"isEnabled":true,"layout":"future","indicators":["battery","retired","cpu","battery","memory","health","startupVolume"]}"#,
                         forKey: Preferences.preferenceKey)
            let loaded = storage(in: defaults).wrappedValue
            #expect(loaded.isEnabled)
            #expect(loaded.indicators == [.battery, .cpu, .memory, .health])
            #expect(loaded.layout == .grid)
            #expect(loaded.columnCount == 2)
        }
    }

    @Test func validOptInWithNoRemainingIndicatorsGetsTheUsablePreset() throws {
        try withDefaults { defaults in
            defaults.set(#"{"isEnabled":true,"layout":"row","indicators":["retired"]}"#, forKey: Preferences.preferenceKey)
            let loaded = storage(in: defaults).wrappedValue
            #expect(loaded.isEnabled)
            #expect(loaded.indicators == [.cpu, .memory, .startupVolume, .health])
            #expect(loaded.columnCount == 4)
        }
    }

    @Test func editingKeepsOneToFourUniqueIndicators() {
        var preferences = Preferences.standard
        #expect(!preferences.canToggle(.battery))
        preferences.toggle(.battery)
        #expect(preferences.indicators == [.cpu, .memory, .startupVolume, .health])

        preferences.toggle(.memory)
        #expect(preferences.canToggle(.battery))
        preferences.toggle(.battery)
        #expect(preferences.indicators == [.cpu, .startupVolume, .health, .battery])

        for indicator in [Indicator.cpu, .startupVolume, .health] { preferences.toggle(indicator) }
        #expect(!preferences.canToggle(.battery))
        preferences.toggle(.battery)
        #expect(preferences.indicators == [.battery])
    }

    @Test func isolatedAppPreferencesSurviveReopeningAndOptingOut() throws {
        try withDefaults { defaults in
            let editor = storage(in: defaults)
            editor.projectedValue.isEnabled.wrappedValue = true
            editor.projectedValue.layout.wrappedValue = .row
            var customization = editor.wrappedValue
            customization.toggle(.cpu)
            customization.toggle(.health)
            customization.toggle(.battery)
            editor.wrappedValue = customization

            let reopened = storage(in: defaults).wrappedValue
            #expect(reopened.isEnabled)
            #expect(reopened.layout == .row)
            #expect(reopened.columnCount == 3)
            #expect(reopened.indicators == [.memory, .startupVolume, .battery])

            editor.projectedValue.isEnabled.wrappedValue = false
            let restored = storage(in: defaults).wrappedValue
            #expect(!restored.isEnabled)
            #expect(restored.layout == .row && restored.indicators == reopened.indicators)
        }
    }

    @Test func selectedValuesComeFromTheSnapshotAndKeepUnavailableDistinctFromZero() throws {
        let fixture = try JSONDecoder().decode(Snapshot.self, from: Data(#"""
            {"cpu":{"usage":0},"memory":{"used_percent":55.2},"health_score":82,
             "disks":[{"mount":"/Volumes/External","device":"/dev/disk9","total":1000,"used":910,"used_percent":91},
                      {"mount":"/","device":"/dev/disk1","total":1000,"used":423,"used_percent":42.3}],
             "batteries":[{"percent":0}]}
            """#.utf8))
        #expect(Indicator.cpu.reading(in: fixture) == 0)
        #expect(Indicator.memory.reading(in: fixture) == 55.2)
        #expect(Indicator.startupVolume.reading(in: fixture) == 42.3)
        #expect(Indicator.health.reading(in: fixture) == 82)
        #expect(Indicator.battery.reading(in: fixture) == 0)
        let sparse = try JSONDecoder().decode(Snapshot.self, from: Data(#"""
            {"cpu":{},"memory":{"used_percent":-1},"batteries":[],
             "disks":[{"mount":"/Volumes/External","device":"/dev/disk9","total":1000,"used":910,"used_percent":91}]}
            """#.utf8))
        #expect(Indicator.allCases.allSatisfy { $0.reading(in: sparse) == nil && $0.reading(in: nil) == nil })
    }

    private func withDefaults(_ run: (UserDefaults) throws -> Void) throws {
        let suite = "ResourceManagement.F057.Preferences.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try run(defaults)
    }

    private func storage(in defaults: UserDefaults) -> AppStorage<Preferences> {
        AppStorage(wrappedValue: .standard, Preferences.preferenceKey, store: defaults)
    }
}
