import AppKit
import Combine
import CoreGraphics
import Foundation

struct DisplayPowerDisplay: Identifiable, Equatable, Sendable {
    let id: UInt32
    let name: String
    let isBuiltin: Bool
    let isMain: Bool
}

enum DisplayPowerOutcome: Equatable, Sendable {
    case completed
    case blocked(String)
    case failed(String)

    var title: String {
        switch self {
        case .completed: return "已完成"
        case .blocked(let reason): return "已阻止：\(reason)"
        case .failed(let reason): return "失败：\(reason)"
        }
    }
}

@MainActor
protocol DisplayPowerBackend: AnyObject {
    func displays() -> [DisplayPowerDisplay]
    func isOn(displayID: UInt32) -> Bool
    func setOn(_ on: Bool, displayID: UInt32) -> Bool
}

@MainActor
final class ProcessDisplayPowerBackend: DisplayPowerBackend {
    private var captured: Set<UInt32> = []

    func displays() -> [DisplayPowerDisplay] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        var externalIndex = 0
        return ids.prefix(Int(count)).map { id in
            let builtin = CGDisplayIsBuiltin(id) != 0
            let name: String
            if builtin {
                name = "内建显示器"
            } else {
                externalIndex += 1
                name = "外接显示器 \(externalIndex)"
            }
            return DisplayPowerDisplay(
                id: id,
                name: name,
                isBuiltin: builtin,
                isMain: CGDisplayIsMain(id) != 0
            )
        }
    }

    func isOn(displayID: UInt32) -> Bool {
        !captured.contains(displayID)
    }

    func setOn(_ on: Bool, displayID: UInt32) -> Bool {
        if on {
            let result = CGDisplayRelease(displayID)
            guard result == .success else { return false }
            captured.remove(displayID)
            return true
        }
        let result = CGDisplayCapture(displayID)
        guard result == .success else { return false }
        captured.insert(displayID)
        return true
    }
}

/// F064 · 外接或内建屏幕开关真实控制器。
///
/// 使用 CoreGraphics 捕获/释放显示器输出，保持供电与连接；至少保留一个开启的屏幕；
/// 未知显示器、关闭最后一个开启屏幕与系统捕获失败都会被阻止并提示。
@MainActor
final class DisplayPowerController: ObservableObject {
    static let shared = DisplayPowerController()

    @Published private(set) var displays: [DisplayPowerDisplay] = []
    @Published private(set) var states: [UInt32: Bool] = [:]
    @Published private(set) var lastMessage: String?

    private let backend: DisplayPowerBackend

    init(backend: DisplayPowerBackend = ProcessDisplayPowerBackend()) {
        self.backend = backend
    }

    func refresh() {
        displays = backend.displays()
        states = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, backend.isOn(displayID: $0.id)) })
        lastMessage = nil
    }

    @discardableResult
    func setPower(displayID: UInt32, on: Bool) -> DisplayPowerOutcome {
        guard let display = displays.first(where: { $0.id == displayID }) else {
            let outcome = DisplayPowerOutcome.blocked("未知显示器。")
            lastMessage = outcome.title
            return outcome
        }
        if !on {
            let onCount = displays.filter { states[$0.id] ?? true }.count
            if onCount <= 1, states[displayID] ?? true {
                let outcome = DisplayPowerOutcome.blocked("至少保留一个开启的屏幕。")
                lastMessage = outcome.title
                return outcome
            }
        }
        guard backend.setOn(on, displayID: displayID) else {
            let outcome = DisplayPowerOutcome.failed("无法切换 \(display.name)，请检查系统是否允许捕获该显示器。")
            lastMessage = outcome.title
            return outcome
        }
        states[displayID] = on
        lastMessage = on ? "已重新开启 \(display.name)。" : "已关闭 \(display.name)（保持供电与连接）。"
        return .completed
    }

    func restoreAll() {
        for display in displays where states[display.id] == false {
            if backend.setOn(true, displayID: display.id) {
                states[display.id] = true
            }
        }
        lastMessage = "已重新开启全部屏幕。"
    }
}
