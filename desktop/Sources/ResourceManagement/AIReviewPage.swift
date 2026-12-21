import SwiftUI

/// F015 / F132 / F134 / F135 / F136 · AI 工具数据只读审查集合页。
/// 每个子视图独立管理扫描任务；预览模式不读宿主目录，实时模式只有点击按钮才读取。
struct AIReviewPage: View {
    let preview: Bool

    init(preview: Bool) {
        self.preview = preview
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("AI 数据审查").font(.title2.bold())
                    Text("以下为本地只读检查：只读取元数据与配置引用，不读取会话正文、不删除文件、不修改配置。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                AISessionRetentionView(preview: preview)
                Divider()
                AIMissingProjectsView(preview: preview)
                Divider()
                AIHookMCPAuditView(preview: preview)
                Divider()
                AIAgentVersionsView(preview: preview)
                Divider()
                OllamaModelsView(preview: preview)
                Divider()
                AIHistoryArchiveView(preview: preview)
                Divider()
                AIUninstalledResidueView(preview: preview)
                Divider()
                AIDataOccupancyView(preview: preview)
                Divider()
                AIWorktreeView(preview: preview)
                Divider()
                AISessionCleanupView(preview: preview)
                Divider()
                AIClaudeDuplicateView(preview: preview)
                Divider()
                AIToolDatabaseVacuumView(preview: preview)
                Divider()
                AIToolUninstallView(preview: preview)
                Divider()
                CodexProjectCleanupView(preview: preview)
                Divider()
                CursorChatCleanupView(preview: preview)
                Divider()
                CodexImageCleanupView(preview: preview)
                Divider()
                ToolDatabaseConversationCleanupView(preview: preview)
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
