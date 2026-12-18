import SwiftUI

/// F006 / F007 · 清理与回收只读审查集合页。
/// 只统计废纸篓占用与本地快照，不提供清空、删除或清理入口。
struct LocalCleanupReviewPage: View {
    let preview: Bool

    init(preview: Bool) {
        self.preview = preview
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("清理与回收只读检查").font(.title2.bold())
                    Text("仅统计占用与候选，不清空废纸篓、不删除快照，不修改系统。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                TrashReviewF006View(preview: preview)
                Divider()
                LocalSnapshotsF007View(preview: preview)
                Divider()
                ParallelsVMDiskAuditView(preview: preview)
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
