import AppKit
import Foundation

/// F040 · 命令文本送出边界。协议让离屏测试持有自己命名的粘贴板，生产页面
/// 才注入通用粘贴板；命令只被复制，绝不经过本协议执行。
public protocol DiskCommandSending {
    /// 返回目的地是否接受了命令文本。
    func copy(_ command: String) -> Bool
}

/// 复制结果，映射为页面可见反馈。
public enum DiskCommandCopyOutcome: Equatable, Sendable {
    /// 发送方接受了命令文本。
    case copied
    /// 没有可复制的已核验目标。
    case nothingToCopy
    /// 目的地拒绝了载荷。
    case copyFailed
}

/// 粘贴板后端。粘贴板由调用方注入：测试传入自持命名粘贴板并在结束时释放；
/// 生产页面传入通用粘贴板。访问留在主域，不跨 actor 边界。
public struct DiskCommandPasteboardSender: DiskCommandSending {
    private let pasteboard: NSPasteboard

    public init(pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
    }

    public func copy(_ command: String) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(command, forType: .string) else { return false }
        _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.writeObjects([item])
    }
}
