import ResourceCore
import SwiftUI

// F036 · 大文件年龄标记行组件。只陈述已记录的访问/修改时间，不输出“可删除”
// “从未移动”之类推断；证据未知时显示中性的未记录状态。

extension DiskReport.LargeFile {
    /// 该大文件的年龄状态。参考时间默认取当前时间，测试可注入固定参考时间。
    func ageStatus(reference: Date = Date()) -> LargeFileAgeStatus {
        var parser = LargeFileTimestampParser()
        return LargeFileAge.evaluate(
            lastAccessRaw: last_access,
            modifiedAtRaw: modified_at,
            reference: reference,
            parser: &parser
        )
    }
}

struct LargeFileAgeBadge: View {
    let status: LargeFileAgeStatus

    var body: some View {
        switch status {
        case .recordedOlderThan365Days:
            Label("长期未用", systemImage: "clock.arrow.circlepath")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("已记录的访问/修改均超过 365 天；这不代表可以安全删除，也不代表从未移动过。")
        case .recent:
            Text("近期有记录")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .unknown:
            Text("时间未记录")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
