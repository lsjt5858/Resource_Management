import ResourceCore
import SwiftUI

/// Arrow input is scoped to the focused tab (not to text fields or the whole window).
struct SiblingNavigation: ViewModifier {
    let tab: DesktopPage
    let active: DesktopPage
    let group: [DesktopPage]
    let navigate: (DesktopPage) -> Void
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(.leftArrow) { move(-1) }
            .onKeyPress(.rightArrow) { move(1) }
            .onChange(of: active) { _, current in if current == tab { focused = true } }
            .accessibilityHint("聚焦标签后，用左右方向键切换")
    }
    private func move(_ offset: Int) -> KeyPress.Result {
        guard let next = DashboardKeyboardF077.adjacent(to: active, offset: offset, within: group) else { return .handled }
        navigate(next); return .handled
    }
}
