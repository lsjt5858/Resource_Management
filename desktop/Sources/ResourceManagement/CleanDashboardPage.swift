import ResourceCore
import SwiftUI

/// Cleanup surface (reference 01). The only real action is a read-only
/// candidate review of a user-selected project root; deletion, uninstall and
/// any system change are not performed here.
struct CleanDashboardPage: View {
    let preview: Bool
    let busy: Bool
    let candidateRoot: URL?
    let candidates: CandidateReviewSession?
    let candidateSnapshot: UUID
    let rulesAvailable: Bool
    let onChooseProject: () -> Void
    let onRefresh: () -> Void
    let onStop: () -> Void
    let onOpenExclusions: () -> Void
    let onRetryRules: () -> Void
    let onExcludePath: (String) -> Void
    let onExcludeCategory: (CandidateScan.Category) -> Void

    var onOpenAI: (() -> Void)? = nil
    var interruption: Dashboard.ReadInterruption? = nil

    var body: some View {
        if preview || (candidateRoot == nil && rulesAvailable) {
            DashboardHero(page: .clean, note: "查看项目中的依赖、构建产物与缓存，不删除文件。") {
                VStack(spacing: 12) {
                    Button("扫描项目…", action: onChooseProject)
                        .buttonStyle(DashboardHeroButtonStyle(sampleAppearance: preview))
                        .disabled(preview)
                        .help("先选择项目根目录，再进行只读扫描")
                    HStack(spacing: 15) {
                        Button("排除规则…", action: onOpenExclusions).buttonStyle(.link).disabled(preview)
                        if let onOpenAI {
                            Button("AI 工具清理与维护", action: onOpenAI).buttonStyle(.link)
                                .help("查看入口；可选择目录进行只读盘点，不执行清理")
                        }
                        if preview { SampleBadge() }
                    }
                    .font(.caption)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                actionRow
                reviewSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var actionRow: some View {
        HStack(spacing: 12) {
            Button("选择项目…", action: onChooseProject)
                .disabled(preview)
            if !preview, candidateRoot != nil {
                Button("刷新", action: onRefresh)
                    .disabled(busy)
                if busy { Button("取消扫描", action: onStop).accessibilityIdentifier("clean.cancel") }
            }
            Button("排除规则…", action: onOpenExclusions)
                .disabled(preview)
            if preview { SampleBadge() }
            if let candidateRoot {
                Text(candidateRoot.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if preview {
                Text("预览样例：未读取本机项目，也未启动扫描或排除规则。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var reviewSection: some View {
        if preview {
            EmptyView()
        } else if !rulesAvailable {
            ContentUnavailableView {
                Label("排除规则不可用", systemImage: "exclamationmark.circle")
            } description: {
                Text(CandidateExclusionPreferences.SaveError.unavailable.localizedDescription)
            } actions: {
                Button("重试读取规则", action: onRetryRules)
            }
        } else if busy {
            ProgressView("正在扫描当前项目…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let candidates {
            VStack(alignment: .leading, spacing: 10) {
                if !candidates.review.report.complete {
                    Label("部分扫描：有项目被跳过、无法测量，或达到扫描上限。", systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                CandidateReviewView(
                    session: candidates,
                    excludePath: onExcludePath,
                    excludeCategory: onExcludeCategory
                )
                .id(candidateSnapshot)
                .frame(maxHeight: .infinity)
            }
        } else if candidateRoot == nil {
            ContentUnavailableView(
                "先选择项目根目录",
                systemImage: "folder",
                description: Text("例如包含 package.json 或 pyproject.toml 的目录。")
            )
        } else if let interruption {
            ContentUnavailableView {
                Label(interruption == .cancelled ? "已取消扫描" : "扫描失败",
                      systemImage: interruption == .cancelled ? "stop.circle" : "exclamationmark.triangle")
            } description: {
                Text("未执行删除，可重新扫描当前项目。")
            } actions: {
                Button("重新扫描", action: onRefresh)
            }
        } else {
            ContentUnavailableView {
                Label("项目已选定", systemImage: "folder")
            } description: {
                Text("扫描只读取当前项目，不删除文件。")
            } actions: {
                Button("扫描当前项目", action: onRefresh)
            }
        }
    }
}
