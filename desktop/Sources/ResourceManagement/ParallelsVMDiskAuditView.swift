import ResourceCore
import SwiftUI

/// F010 · Parallels 虚拟磁盘占用只读盘点视图。
/// 预览模式只显示合成样例；实时模式点击按钮后才在后台只读检查，
/// 离开页面取消并清理；不调用 prl_disk_tool、不回收空间、不删除文件。
struct ParallelsVMDiskAuditView: View {
    let preview: Bool

    @State private var report: ParallelsVMDiskAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = ParallelsVMDiskAudit.Report(
        vms: [
            ParallelsVMDiskAudit.VirtualMachine(
                id: "Documents/Parallels/Linux.pvm",
                name: "Linux.pvm",
                path: "Documents/Parallels/Linux.pvm",
                disks: [
                    ParallelsVMDiskAudit.Disk(
                        id: "Documents/Parallels/Linux.pvm/Linux.hdd",
                        path: "Documents/Parallels/Linux.pvm/Linux.hdd",
                        isDirectory: true,
                        logicalBytes: 2 * 1024 * 1024 * 1024,
                        isPartial: false,
                        note: nil
                    )
                ]
            ),
            ParallelsVMDiskAudit.VirtualMachine(
                id: "Parallels/Windows 11.pvm",
                name: "Windows 11.pvm",
                path: "Parallels/Windows 11.pvm",
                disks: [
                    ParallelsVMDiskAudit.Disk(
                        id: "Parallels/Windows 11.pvm/Windows 11.hdd",
                        path: "Parallels/Windows 11.pvm/Windows 11.hdd",
                        isDirectory: true,
                        logicalBytes: 24 * 1024 * 1024 * 1024,
                        isPartial: false,
                        note: nil
                    )
                ]
            )
        ],
        incomplete: []
    )

    internal var shownReport: ParallelsVMDiskAudit.Report? {
        report ?? (preview ? Self.sampleReport : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Parallels 虚拟磁盘（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("clean.parallels.cancel")
                }
                Button("检查 Parallels 虚拟机", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("clean.parallels.scan")
            }
            Text("只读盘点默认 Parallels 目录中的 .pvm 与 .hdd 逻辑大小；不判定虚拟机关机、布局或空闲块，不调用 prl_disk_tool、不回收空间、不删除文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("clean.parallels.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读盘点 Parallels 虚拟机…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机 Parallels 目录。" : "尚未检查。点击「检查 Parallels 虚拟机」开始只读盘点。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func reportView(_ report: ParallelsVMDiskAudit.Report) -> some View {
        let diskCount = report.vms.reduce(0) { $0 + $1.disks.count }
        let totalBytes = report.vms.reduce(UInt64(0)) { sum, vm in
            vm.disks.reduce(sum) { inner, disk in
                let addition = disk.logicalBytes ?? 0
                let (result, overflow) = inner.addingReportingOverflow(addition)
                return overflow ? UInt64.max : result
            }
        }
        let hasPartial = report.vms.contains { vm in vm.disks.contains(where: \.isPartial) }
        return VStack(alignment: .leading, spacing: 6) {
            Text("发现虚拟机 \(report.vms.count) 个 · 虚拟磁盘 \(diskCount) 个 · 逻辑大小\(hasPartial ? "至少 " : "合计 ")\(DashboardFormat.bytes(totalBytes))")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("clean.parallels.summary")
            if report.vms.isEmpty {
                Text("默认 Parallels 目录中未发现 .pvm 虚拟机包。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(report.vms) { vm in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(vm.name).font(.callout.weight(.medium))
                                Spacer(minLength: 8)
                                Text("~/\(vm.path)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if vm.disks.isEmpty {
                                Text("未发现直接 .hdd 虚拟磁盘。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(vm.disks) { disk in
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("~/" + disk.path)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                                            Text(diskSize(disk))
                                                .font(.caption)
                                                .foregroundStyle(disk.isPartial ? Color.orange : Color.secondary)
                                            if let note = disk.note {
                                                Text(note)
                                                    .font(.caption)
                                                    .foregroundStyle(.orange)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            if !report.incomplete.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("检查不完整").font(.caption.weight(.semibold))
                    ForEach(report.incomplete, id: \.self) { item in
                        Text("· \(item)").font(.caption)
                    }
                }
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("clean.parallels.incomplete")
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(ParallelsVMDiskAudit.limitations, id: \.self) { item in
                    Text("· \(item)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(ParallelsVMDiskAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func diskSize(_ disk: ParallelsVMDiskAudit.Disk) -> String {
        guard let bytes = disk.logicalBytes else {
            return disk.isPartial ? "大小未知（部分）" : "大小未知"
        }
        let measured = DashboardFormat.bytes(bytes)
        return disk.isPartial ? "至少 \(measured)（已测下界）" : measured
    }

    private func start() {
        guard !preview, !loading, job == nil else { return }
        let ticket = UUID()
        generation = ticket
        report = nil
        notice = nil
        loading = true
        job = Task { @MainActor in
            defer {
                if generation == ticket {
                    loading = false
                    job = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                ParallelsVMDiskAudit.local()
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard generation == ticket, !Task.isCancelled else { return }
            report = result
        }
    }

    private func stop(announce: Bool = true) {
        guard loading || job != nil else { return }
        generation = UUID()
        job?.cancel()
        job = nil
        loading = false
        if announce { notice = "已取消检查，未更新结果。" }
    }
}
