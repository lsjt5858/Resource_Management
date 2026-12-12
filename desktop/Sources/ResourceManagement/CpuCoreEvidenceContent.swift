import ResourceCore
import SwiftUI

// F045 · CPU 证据子组件。
//
// 挂点由状态页统一接入：CPU 卡片内部放置
// `CpuCoreEvidenceContent(cpu: snapshot?.cpu)`。本组件不读取宿主指标，也不改状态页、
// Dashboard 或共享离屏 harness。只渲染快照中已通过一致性检查的估算标志与两级逻辑
// 核心数；不按 `per_core` 数组位置推断档位，不输出物理核心数，不显示 GPU 或频率。

struct CpuCoreEvidenceContent: View {
    let evidence: CpuCoreEvidence

    init(cpu: Snapshot.CPU?) {
        evidence = CpuCoreEvidence(cpu: cpu)
    }

    var body: some View {
        if evidence.hasEvidence {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(evidence.lines, id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
