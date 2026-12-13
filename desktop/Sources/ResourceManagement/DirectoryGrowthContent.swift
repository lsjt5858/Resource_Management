import ResourceCore
import SwiftUI

/// Reads accepted reports only. Expanding this section never runs a scan.
struct DirectoryGrowthContent: View {
    let result: DirectoryComparisonSession.Result?
    let reading: Bool
    let interrupted: Bool
    let isComplete: Bool
    @State private var expanded: Bool

    init(result: DirectoryComparisonSession.Result?, reading: Bool, interrupted: Bool,
         isComplete: Bool, initiallyExpanded: Bool = false) {
        self.result = result
        self.reading = reading
        self.interrupted = interrupted
        self.isComplete = isComplete
        _expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        DisclosureGroup("和上一次完整扫描比较", isExpanded: $expanded) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if reading {
                        Text("正在读取；完成后更新对比。")
                    } else if interrupted || !isComplete {
                        Text("上一次读取未完整完成，无法比较。")
                    } else if let result {
                        Text(totalText(result.total)).fontWeight(.semibold)
                        if let detail = result.directComparison {
                            if detail.comparableCount == 0 {
                                Text("两次报告没有可配对的直属条目。")
                            } else {
                                Text("可比较 \(detail.comparableCount) 项 · 增加 \(detail.increasingCount) · 减少 \(detail.decreasingCount)")
                                if detail.increasingCount == 0 && detail.decreasingCount == 0 {
                                    Text("已配对条目的占用没有变化。")
                                }
                                changeList(detail.increases, title: "增加最多", sign: "+")
                                changeList(detail.decreases, title: "减少最多", sign: "−")
                            }
                        } else {
                            Text("有报告未提供直属清单，只能比较合计。")
                        }
                        Text("只比较同一目录中两次都完整测得的同名同类型条目。差值为归因占用，不代表可释放空间。")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("同一目录连续完整扫描两次后可比较。")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
            }
            .frame(maxHeight: 155)
        }
        .font(.callout)
        .accessibilityIdentifier("disk.growth")
    }

    private func totalText(_ total: DirectoryGrowth) -> String {
        switch total {
        case .increased(let bytes): "合计增加 \(bytes.formatted()) B"
        case .decreased(let bytes): "合计减少 \(bytes.formatted()) B"
        case .unchanged: "合计无变化"
        case .differentScope, .unverified: "合计未核验"
        }
    }

    @ViewBuilder private func changeList(_ changes: [DirectoryGrowth.ChildChange], title: String, sign: String) -> some View {
        if !changes.isEmpty {
            Text(title).foregroundStyle(.secondary)
            ForEach(changes.indices, id: \.self) { index in
                let item = changes[index]
                if let name = item.path.split(separator: "/").last {
                    HStack {
                        Text(String(name)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text("\(sign)\(item.bytes.formatted()) B").monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
