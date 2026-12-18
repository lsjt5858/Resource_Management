import AppKit
import ResourceCore
import SwiftUI
import Testing
@testable import ResourceCore
@testable import ResourceManagement

@MainActor
@Suite struct CacheRemovalSettingsViewTests {
    @Test func cacheRemovalSettingsExposeLivePickerAndPreviewDoesNotWriteStandardDefaults() throws {
        let rows = SettingsAuxiliaryView.generalSections.flatMap(\.rows)
        let row = try #require(rows.first { $0.title == "缓存删除方式" })
        guard case .cacheRemovalMenu = row.control else {
            Issue.record("缓存删除方式应使用可保存的缓存去向菜单")
            return
        }
        #expect(row.description.contains("仅影响清理页缓存"))
        #expect(row.description.contains("卸载内容仍移到废纸篓"))
        #expect(row.description.contains("尚未接入"))
        #expect(!rows.contains {
            if case .unconfiguredMenu = $0.control { return $0.title == "缓存删除方式" }
            return false
        })
        #expect(CacheRemovalPreference.scopeNote.contains("卸载内容仍移到废纸篓"))

        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
        #expect(!app.isActive)

        let standard = UserDefaults.standard
        let key = CacheRemovalPreference.preferenceKey
        let before = standard.object(forKey: key)

        let frame = CGRect(x: 0, y: 0, width: 700, height: 760)
        let host = NSHostingView(rootView: SettingsAuxiliaryView(
            active: .preferencesGeneral,
            navigate: { _ in },
            preview: true
        ).frame(width: frame.width, height: frame.height))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        #expect(!window.isVisible && !app.isActive)

        let after = standard.object(forKey: key)
        #expect((after != nil) == (before != nil))
        if let beforeString = before as? String {
            #expect((after as? String) == beforeString)
        }
    }
}
