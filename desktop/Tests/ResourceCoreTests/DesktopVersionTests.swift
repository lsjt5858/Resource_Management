import Foundation
import ResourceCore
import Testing

@Test func desktopVersionUsesBundleStringAndFallsBackWhenMissing() {
    #expect(DesktopVersion.current(["CFBundleShortVersionString": "1.2.3"]) == "1.2.3")
    #expect(DesktopVersion.display(["CFBundleShortVersionString": "v1.2.3"]) == "v1.2.3")
    #expect(DesktopVersion.current(nil) == DesktopVersion.fallback)
    #expect(DesktopVersion.current([:]) == DesktopVersion.fallback)
    #expect(DesktopVersion.current(["CFBundleShortVersionString": "   "]) == DesktopVersion.fallback)
    #expect(DesktopVersion.current(["CFBundleShortVersionString": 42]) == DesktopVersion.fallback)
    #expect(DesktopVersion.current(["CFBundleShortVersionString": "1.0\nbeta"]) == DesktopVersion.fallback)
    #expect(DesktopVersion.display() == "v\(DesktopVersion.fallback)")
}
