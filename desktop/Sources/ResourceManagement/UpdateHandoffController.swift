import AppKit
import Combine
import Foundation

@MainActor
protocol UpdateURLOpening: AnyObject {
    func open(_ url: URL) -> Bool
}

@MainActor
final class WorkspaceUpdateURLOpener: UpdateURLOpening {
    func open(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }
}

/// F031 · 应用更新外部接力真实控制器。
///
/// - 仅执行显式外部接力：打开 App Store 更新页；
/// - 不自动下载、不自动安装、不直接修改应用包；
/// - 打开失败时给出固定手动处理提示。
@MainActor
final class UpdateHandoffController: ObservableObject {
    static let shared = UpdateHandoffController()
    static let appStoreUpdatesURL = URL(string: "macappstore://showUpdatesPage")!

    @Published private(set) var lastMessage: String?

    private let opener: UpdateURLOpening

    init(opener: UpdateURLOpening = WorkspaceUpdateURLOpener()) {
        self.opener = opener
    }

    @discardableResult
    func openAppStoreUpdates() -> Bool {
        guard opener.open(Self.appStoreUpdatesURL) else {
            lastMessage = "无法打开 App Store 更新页，请手动打开 App Store 更新。"
            return false
        }
        lastMessage = "已打开 App Store 更新页；不会自动下载或安装。"
        return true
    }

    func clearMessage() {
        lastMessage = nil
    }
}
