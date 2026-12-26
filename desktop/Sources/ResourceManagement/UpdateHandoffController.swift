import AppKit
import Combine
import Foundation
import ResourceCore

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
/// - 根据已核实的更新逐项打开商店、官方安装包 URL 或应用内更新入口；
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

    /// Dispatch only evidence for the exact installation still on disk. Store updates share one destination.
    func handoff(_ checks: [AppStoreUpdateCheckModel.Check],
                 read: (URL) -> Result<LocalMASApp, AppStoreUpdateUnavailable> = AppStoreUpdateBundleReader.read(at:)) {
        var storeOpened: Bool?, handed = 0, skipped = 0
        for check in checks {
            let path = URL(fileURLWithPath: check.local.bundlePath)
            guard case .updateAvailable(let app, _, let requirement) = check.outcome,
                  app == check.local, requirement != .notMet, read(path) == .success(app) else { skipped += 1; continue }
            let ok: Bool
            if let product = check.product {
                guard product == UpdateProduct(bundleID: app.bundleID) else { skipped += 1; continue }
                if product == .pycharm { ok = opener.open(path) }
                else if let url = check.download { ok = opener.open(url) }
                else { ok = false }
            } else {
                if storeOpened == nil { storeOpened = opener.open(Self.appStoreUpdatesURL) }
                ok = storeOpened == true
            }
            if ok { handed += 1 } else { skipped += 1 }
        }
        lastMessage = handed > 0 ? "已为 \(handed) 个 App 打开更新入口，请在对应窗口完成安装。" : "没有打开更新入口，请刷新后重试。"
        if skipped > 0 { lastMessage = (lastMessage ?? "") + " \(skipped) 项未交接。" }
    }
}
