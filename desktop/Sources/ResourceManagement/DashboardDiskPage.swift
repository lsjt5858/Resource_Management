import ResourceCore
import SwiftUI

/// Disk analysis surface (reference 05). Hosts both wired secondary results:
/// directory contents and ranked largest files. In preview mode the report is
/// the injected `previewDisk` fixture; no folder picker or CLI read runs, but
/// the same buttons remain visible in a disabled state.
struct DashboardDiskPage: View {
    let preview: Bool
    let busy: Bool
    let report: DiskReport?
    let directory: URL?
    let onChooseDirectory: () -> Void
    let onRefresh: () -> Void
    let onStop: () -> Void
    let onPick: (URL) -> Void
    let onReveal: (String, DiskReport) -> Void

    @Binding var showLargeFiles: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let report {
                reportBody(report)
            } else {
                emptyState
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            DashboardCenterpiece(accent: DashboardTheme.accent(.disk))
            Text("按占用浏览目录与最大文件；部分或无法读取的结果不计作空目录。")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("查看空间去向", action: onChooseDirectory)
                    .disabled(preview)
                if preview { SampleBadge() }
            }
            if preview {
                Text("预览样例：未注入目录结果。").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reportBody(_ report: DiskReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(report.path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                if preview { SampleBadge() }
                Button("选择目录…", action: onChooseDirectory)
                    .disabled(preview)
                if !preview {
                    if busy { Button("取消读取", action: onStop) }
                    else { Button("刷新", action: onRefresh) }
                }
            }
            HStack {
                if !preview,
                   let directory,
                   directory.deletingLastPathComponent().path != directory.path {
                    Button("上一级") { onPick(directory.deletingLastPathComponent()) }
                }
                Text(DashboardFormat.scanDescription(report.scan_status, report.total_size))
                if let files = report.total_files {
                    Text("已统计 \(files) 个文件").foregroundStyle(.secondary)
                } else if report.scan_status == "complete" {
                    Text("未计入文件").foregroundStyle(.secondary)
                }
                Spacer()
            }
            .font(.callout)

            Picker("视图", selection: $showLargeFiles) {
                Text("目录内容").tag(false)
                Text("最大文件").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 320)

            if showLargeFiles {
                largeFiles(report)
            } else {
                entries(report)
            }
        }
    }

    private func largeFiles(_ report: DiskReport) -> some View {
        let files = report.rankedLargeFiles
        return VStack(alignment: .leading, spacing: 8) {
            Text("按上游返回的扫描范围和占用排序；未返回时不代表不存在大文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if files.isEmpty {
                ContentUnavailableView(
                    "没有返回大文件",
                    systemImage: "doc",
                    description: Text(report.scan_status == "complete" ? "扫描未找到符合上游条件的文件。" : "本次结果未完整覆盖该目录。")
                )
            } else {
                Table(files) {
                    TableColumn("文件") { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                            Text(row.path).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    TableColumn("占用") { Text(DashboardFormat.scanDescription("complete", $0.size)).monospacedDigit() }.width(100)
                    TableColumn("打开位置") { row in revealButton(row.path, report: report) }.width(120)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func entries(_ report: DiskReport) -> some View {
        let rows = (report.entries ?? []).sorted {
            $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size
        }
        return VStack(alignment: .leading, spacing: 8) {
            if rows.isEmpty {
                ContentUnavailableView(
                    report.scan_status == "complete" ? "目录为空" : "没有可读取的条目",
                    systemImage: "folder"
                )
            } else {
                Table(rows) {
                    TableColumn("名称") { entry in
                        if entry.is_dir {
                            Button { onPick(URL(fileURLWithPath: entry.path)) } label: {
                                Label(entry.name, systemImage: "folder")
                            }
                            .buttonStyle(.plain)
                            .disabled(preview)
                            .help("进入目录")
                        } else {
                            Label(entry.name, systemImage: "doc")
                        }
                    }
                    TableColumn("占用") {
                        Text(DashboardFormat.scanDescription($0.scan_status, $0.size)).monospacedDigit()
                    }
                    .width(min: 120, ideal: 150)
                    TableColumn("打开位置") { row in revealButton(row.path, report: report) }.width(120)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func revealButton(_ path: String, report: DiskReport) -> some View {
        Button("在访达显示") { onReveal(path, report) }
            .buttonStyle(.link)
            .disabled(preview)
    }
}
