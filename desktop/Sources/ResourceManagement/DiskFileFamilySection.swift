import ResourceCore
import SwiftUI

struct DiskFileFamilySection: View {
    let distribution: DiskDistribution

    struct Row: Identifiable {
        let family: DiskDistribution.FileFamily
        let count: Int
        let measured: String
        let incomplete: Int
        var id: String { family.rawValue }
    }

    var rows: [Row] {
        let incomplete = Dictionary(grouping: distribution.partial + distribution.unavailable + distribution.unknown, by: \.family)
        return distribution.familyGroups.map { group in
            let measured = group.measuredBytes.map { bytes in
                bytes == 0 ? "0 B" : bytes > UInt64(Int64.max) ? "超出显示范围" : DashboardFormat.bytes(bytes)
            } ?? "未能测量"
            return Row(family: group.family, count: group.count, measured: measured,
                       incomplete: incomplete[group.family]?.count ?? 0)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("文件族（仅直属文件，按后缀推断）").font(.callout)
                .accessibilityAddTraits(.isHeader)
            let results = rows
            if results.isEmpty {
                Text("没有文件可按族分组。").font(.caption).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        Text("文件族"); Text("文件数"); Text("实测占用"); Text("未完整测得")
                    }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(results) { row in
                        GridRow {
                            Text(row.family == .image ? "磁盘映像" : row.family.label)
                            Text("\(row.count)").monospacedDigit()
                            Text(row.measured).monospacedDigit()
                            Text("\(row.incomplete)").monospacedDigit()
                        }.accessibilityElement(children: .combine)
                    }
                }.accessibilityIdentifier("disk.distribution.fileFamilies")
                Text("部分下界、不可用及未知条目不计入实测占用；见下方明细。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
