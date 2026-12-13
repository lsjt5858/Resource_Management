import ResourceCore
import SwiftUI

/// Presents only parent evidence already available in the selected ranking.
struct ProcessOriginContentF052: View {
    let origin: ProcessOriginF052

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("进程来源").fontWeight(.semibold)
            if let pid = origin.parentPID {
                if let parent = origin.ancestors.first {
                    Text("父 PID：\(String(pid)) · \(parent.name ?? "名称未采集")")
                } else {
                    Text("父 PID：\(String(pid))")
                }
            } else {
                Text("父 PID：未取得")
            }
            ForEach(origin.ancestors.dropFirst(), id: \.pid) { ancestor in
                Text("上一级 PID：\(String(ancestor.pid)) · \(ancestor.name ?? "名称未采集")")
                    .padding(.leading, 12)
            }
            Text(endMessage).foregroundStyle(.secondary)
            Text("仅显示 CPU 榜单快照中的父子关系，无法确认启动原因。")
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(8)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityIdentifier("status.processOrigin.detail")
    }

    private var endMessage: LocalizedStringKey {
        switch origin.end {
        case .staleSample: "缓存已陈旧，无法确认进程来源。"
        case .unverifiedSample: "进程采样时间或时效未核验，无法确认进程来源。"
        case .ambiguousProcess: "进程 PID 在榜单中重复，无法确认所选进程。"
        case .parentUnavailable: "未取得父 PID，父链到此为止。"
        case .outsideRanking(let pid): "PID \(String(pid)) 未出现在本次榜单中，无法继续追溯。"
        case .ambiguousParent(let pid): "父 PID \(String(pid)) 在榜单中重复，无法继续追溯。"
        case .cycle: "父链出现重复 PID，已停止追溯。"
        case .depthLimit: "已达父链显示上限。"
        case .recordedZero: "快照记录的父链到此为止（父 PID 为 0）。"
        }
    }
}
