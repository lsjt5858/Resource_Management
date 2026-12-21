import Combine
import Foundation
import ResourceCore

struct MaintenanceTaskSpec {
    let id: String
    let title: String
    let group: MaintenanceReport.Group
    let run: () -> (outcome: MaintenanceReport.Outcome, detail: String?)
}

/// F042 · 维护任务与结果报告真实控制器。
///
/// - 一次运行固定维护任务集合，并按「快速查看与内存 / 搜索 / 数据库 / 系统维护」四组汇总；
/// - 任务均复用已有真实动作：快速查看/图标缓存重建、内存压力检查、Spotlight 界面刷新、
///   数据库可压缩空间只读检查、通知中心与输入法界面刷新；
/// - 区分完成、跳过、不需要与失败；只展示固定简述，不包含命令输出或私人内容。
@MainActor
final class MaintenanceTaskCenterController: ObservableObject {
    static let shared = MaintenanceTaskCenterController()

    @Published private(set) var report: MaintenanceReport.Report?
    @Published private(set) var isRunning = false
    @Published private(set) var lastMessage: String?

    private let specs: [MaintenanceTaskSpec]

    init(specs: [MaintenanceTaskSpec]? = nil) {
        self.specs = specs ?? Self.defaultSpecs()
    }

    func runAll() {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        var results: [MaintenanceReport.TaskResult] = []
        for spec in specs {
            let output = spec.run()
            results.append(MaintenanceReport.TaskResult(
                id: spec.id,
                title: spec.title,
                group: spec.group,
                outcome: output.outcome,
                detail: output.detail
            ))
        }
        report = MaintenanceReport.Report(results: results)
        lastMessage = nil
    }

    private static func defaultSpecs() -> [MaintenanceTaskSpec] {
        [
            MaintenanceTaskSpec(id: "quicklook.thumbnails", title: "重建快速查看缓存", group: .quickLookMemory) {
                switch QuickLookCacheRebuildController.shared.run(.thumbnails) {
                case .completed: return (.completed, nil)
                case .skipped(let reason): return (.skipped, reason)
                case .failed(let reason): return (.failed, reason)
                }
            },
            MaintenanceTaskSpec(id: "quicklook.icons", title: "重建图标服务缓存", group: .quickLookMemory) {
                switch QuickLookCacheRebuildController.shared.run(.icons) {
                case .completed: return (.completed, nil)
                case .skipped(let reason): return (.skipped, reason)
                case .failed(let reason): return (.failed, reason)
                }
            },
            MaintenanceTaskSpec(id: "memory.release", title: "释放闲置物理内存", group: .quickLookMemory) {
                switch MemoryCleanupController.shared.run() {
                case .completed: return (.completed, nil)
                case .notNeeded(let reason): return (.notNeeded, reason)
                case .skipped(let reason): return (.skipped, reason)
                case .failed(let reason): return (.failed, reason)
                }
            },
            MaintenanceTaskSpec(id: "search.spotlight", title: "刷新 Spotlight 界面", group: .search) {
                switch CommonRepairController.shared.run(.spotlight) {
                case .completed: return (.completed, nil)
                case .skipped(let reason): return (.skipped, reason)
                case .failed(let reason): return (.failed, reason)
                }
            },
            MaintenanceTaskSpec(id: "database.check", title: "检查数据库可压缩空间", group: .database) {
                let audit = DatabaseVacuumAudit.local()
                let candidates = audit.entries.filter { $0.state == .vacuumCandidate }.count
                if candidates > 0 {
                    return (.skipped, "检测到 \(candidates) 个可压缩候选；VACUUM 需退出相关应用后单独确认。")
                }
                let detail = audit.incomplete.isEmpty
                    ? "未发现可压缩数据库。"
                    : "未发现可压缩候选；部分数据库无法核验。"
                return (.notNeeded, detail)
            },
            MaintenanceTaskSpec(id: "system.notifications", title: "刷新通知中心界面", group: .systemMaintenance) {
                switch CommonRepairController.shared.run(.notificationCenter) {
                case .completed: return (.completed, nil)
                case .skipped(let reason): return (.skipped, reason)
                case .failed(let reason): return (.failed, reason)
                }
            },
            MaintenanceTaskSpec(id: "system.inputMethod", title: "刷新输入法切换", group: .systemMaintenance) {
                switch CommonRepairController.shared.run(.inputMethod) {
                case .completed: return (.completed, nil)
                case .skipped(let reason): return (.skipped, reason)
                case .failed(let reason): return (.failed, reason)
                }
            }
        ]
    }
}
