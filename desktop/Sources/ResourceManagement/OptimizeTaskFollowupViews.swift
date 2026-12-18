import ResourceCore
import SwiftUI

// F140 / F145 / F150 / F151 · 系统优化只读检查续作视图。
// 预览模式只显示内置合成样例；实时模式进入页面不自动检查，点击按钮后在后台只读执行，
// 离开页面取消并清理任务；全部区块不修改偏好、不弹出卷、不清理或重建缓存。

// MARK: - F140 旧版覆写

struct LegacyOverridesView: View {
    let preview: Bool

    @State private var report: LegacyOverridesAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = LegacyOverridesAudit.Report(
        findings: [
            LegacyOverridesAudit.Finding(
                id: LegacyOverridesAudit.FindingKind.appNapDisabled.rawValue,
                kind: .appNapDisabled,
                label: LegacyOverridesAudit.FindingKind.appNapDisabled.label,
                preferencePath: "Library/Preferences/.GlobalPreferences.plist",
                key: "NSAppSleepDisabled"
            ),
            LegacyOverridesAudit.Finding(
                id: LegacyOverridesAudit.FindingKind.diskImageSkipVerify.rawValue,
                kind: .diskImageSkipVerify,
                label: LegacyOverridesAudit.FindingKind.diskImageSkipVerify.label,
                preferencePath: "Library/Preferences/com.apple.frameworks.diskimages.plist",
                key: "skip-verify"
            )
        ],
        checkedFiles: [
            "Library/Preferences/.GlobalPreferences.plist",
            "Library/Preferences/com.apple.frameworks.diskimages.plist"
        ],
        incomplete: []
    )

    internal var shownReport: LegacyOverridesAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("旧版休眠与磁盘镜像校验覆写（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("optimize.legacyOverrides.cancel")
                }
                Button("检查旧版覆写", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("optimize.legacyOverrides.scan")
            }
            Text("只读检查旧工具可能遗留的 App Nap 与磁盘镜像校验隐藏偏好；不修改、不删除任何偏好设置，发现项供人工复核。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.legacyOverrides.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读检查旧版覆写…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机偏好设置。" : "尚未检查。点击「检查旧版覆写」开始只读检查。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func reportView(_ report: LegacyOverridesAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("已读取偏好文件 \(report.checkedFiles.count) 个 · 发现旧版覆写 \(report.findings.count) 项")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .accessibilityIdentifier("optimize.legacyOverrides.summary")
            if report.findings.isEmpty {
                Text("未发现 App Nap 或磁盘镜像校验的旧版覆写（未修改任何偏好）。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(report.findings) { finding in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(finding.label)
                                .font(.callout.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Text("偏好：~/\(finding.preferencePath) · 键：\(finding.key)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityElement(children: .combine)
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
                .accessibilityIdentifier("optimize.legacyOverrides.incomplete")
            }
            Text(LegacyOverridesAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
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
                LegacyOverridesAudit.local()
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

// MARK: - F145 已挂载磁盘镜像

struct MountedDiskImagesView: View {
    let preview: Bool

    @State private var report: MountedDiskImageAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = MountedDiskImageAudit.Report(
        available: true,
        reason: nil,
        images: [
            MountedDiskImageAudit.MountedImage(
                id: "/示例镜像/示例.dmg",
                imagePath: "/示例镜像/示例.dmg",
                mountPaths: ["/Volumes/示例"],
                isSystemManaged: false,
                isDetachCandidate: true
            ),
            MountedDiskImageAudit.MountedImage(
                id: "/示例系统/系统镜像.dmg",
                imagePath: "/示例系统/系统镜像.dmg",
                mountPaths: ["/Library/Developer/CoreSimulator/Volumes/示例"],
                isSystemManaged: true,
                isDetachCandidate: false
            )
        ]
    )

    internal var shownReport: MountedDiskImageAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("已挂载磁盘镜像（只读）").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("optimize.diskImages.cancel")
                }
                Button("检查已挂载磁盘镜像", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("optimize.diskImages.scan")
            }
            Text("只读运行 hdiutil info 并列出带挂载点的磁盘镜像，标记系统托管与可复核候选；不判断闲置时长、不弹出或卸载任何卷。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.diskImages.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读查询已挂载磁盘镜像…").controlSize(.small)
            } else {
                Text(preview ? "预览不执行 hdiutil，也不读取本机挂载信息。" : "尚未检查。点击「检查已挂载磁盘镜像」开始只读查询。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func reportView(_ report: MountedDiskImageAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !report.available {
                Text("无法核验：\(report.reason ?? "未知原因")")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("optimize.diskImages.summary")
            } else {
                let candidates = report.images.filter(\.isDetachCandidate).count
                let systemManaged = report.images.filter(\.isSystemManaged).count
                Text("已挂载镜像 \(report.images.count) 个 · 可复核候选 \(candidates) 个 · 系统托管 \(systemManaged) 个")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .accessibilityIdentifier("optimize.diskImages.summary")
                if report.images.isEmpty {
                    Text("未发现带挂载点的已挂载磁盘镜像。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(report.images) { image in
                            imageRow(image)
                        }
                    }
                }
            }
            Text(MountedDiskImageAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func imageRow(_ image: MountedDiskImageAudit.MountedImage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(image.imagePath)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text("挂载点：" + image.mountPaths.joined(separator: "、"))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 6) {
                if image.isSystemManaged { badge("系统托管") }
                if image.isDetachCandidate { badge("可复核候选（未判定闲置）", warning: true) }
                if !image.isSystemManaged && !image.isDetachCandidate { badge("保留") }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private func badge(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(warning ? Color.orange : Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().strokeBorder((warning ? Color.orange : Color.secondary).opacity(0.35)))
            .fixedSize(horizontal: false, vertical: true)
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
                await MountedDiskImageAudit.local()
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

// MARK: - F150 / F151 快速查看与图标缓存

struct QuickLookCacheView: View {
    let preview: Bool

    @State private var report: QuickLookCacheAudit.Report?
    @State private var loading = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var notice: String?
    @State private var pendingRebuild: QuickLookCacheRebuildController.Action?
    @StateObject private var rebuild = QuickLookCacheRebuildController.shared

    init(preview: Bool) {
        self.preview = preview
    }

    static let sampleReport = QuickLookCacheAudit.Report(
        targets: [
            QuickLookCacheAudit.Target(
                id: "Library/Caches/com.apple.QuickLook.thumbnailcache",
                label: "快速查看缩略图缓存",
                role: "F150",
                exists: true,
                logicalBytes: 24 * 1024 * 1024,
                isPartial: false,
                note: nil
            ),
            QuickLookCacheAudit.Target(
                id: "Library/Caches/com.apple.iconservices.store",
                label: "图标服务存储",
                role: "F151",
                exists: true,
                logicalBytes: 3_145_728,
                isPartial: true,
                note: "跳过 2 个符号链接"
            ),
            QuickLookCacheAudit.Target(
                id: "Library/Caches/com.apple.iconservices",
                label: "图标服务缓存",
                role: "F151",
                exists: false,
                logicalBytes: nil,
                isPartial: false,
                note: nil
            )
        ],
        incomplete: ["图标服务存储：跳过 2 个符号链接，大小为已测下界"]
    )

    internal var shownReport: QuickLookCacheAudit.Report? {
        preview ? Self.sampleReport : report
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("快速查看与图标缓存").font(.headline)
                if preview { SampleBadge() }
                Spacer(minLength: 12)
                if loading && !preview {
                    ProgressView().controlSize(.small)
                    Button("取消检查", action: { stop() })
                        .accessibilityIdentifier("optimize.quickLookCache.cancel")
                }
                Button("检查快速查看与图标缓存", action: start)
                    .disabled(preview || loading)
                    .accessibilityIdentifier("optimize.quickLookCache.scan")
            }
            Text("「检查」只读统计快速查看缩略图与图标服务缓存的逻辑大小；「重建」会把固定缓存目录移到废纸篓并调用 qlmanage / 重启程序坞，不删除个人文件。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(QuickLookCacheRebuildController.Action.thumbnails.title) {
                    pendingRebuild = .thumbnails
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(preview || loading)
                .accessibilityIdentifier("optimize.quickLookCache.rebuildThumbnails")
                Button(QuickLookCacheRebuildController.Action.icons.title) {
                    pendingRebuild = .icons
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(preview || loading)
                .accessibilityIdentifier("optimize.quickLookCache.rebuildIcons")
                ForEach(QuickLookCacheRebuildController.Action.allCases) { action in
                    if !preview, let outcome = rebuild.outcome(for: action) {
                        Text("\(action.title)：\(outcome.title)")
                            .font(.caption)
                            .foregroundStyle(action == .icons && outcome == .completed ? Color.green : Color.secondary)
                            .accessibilityIdentifier("optimize.quickLookCache.rebuildStatus.\(action.rawValue)")
                    }
                }
            }
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("optimize.quickLookCache.notice")
            }
            if let report = shownReport {
                reportView(report)
            } else if loading && !preview {
                ProgressView("正在只读统计快速查看与图标缓存…").controlSize(.small)
            } else {
                Text(preview ? "预览不读取本机缓存目录。" : "尚未检查。点击「检查快速查看与图标缓存」开始只读统计。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(
            pendingRebuild?.title ?? "重建缓存？",
            isPresented: Binding(
                get: { pendingRebuild != nil },
                set: { if !$0 { pendingRebuild = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let action = pendingRebuild {
                Button(action == .icons ? "重建并刷新程序坞" : "重建并移到废纸篓", role: .destructive) {
                    let outcome = rebuild.run(action)
                    pendingRebuild = nil
                    if outcome == .completed || outcome == .skipped("未发现图标服务缓存") {
                        start()
                    }
                }
                Button("取消", role: .cancel) {
                    pendingRebuild = nil
                }
            }
        } message: {
            if let action = pendingRebuild {
                Text(action == .icons
                    ? "会把固定图标服务缓存目录移到废纸篓并重启程序坞，程序坞会短暂刷新；不删除个人文件。"
                    : "会把固定快速查看缩略图缓存目录移到废纸篓并调用 qlmanage 刷新；不删除个人文件。")
            }
        }
        .onDisappear { stop(announce: false) }
    }

    private func reportView(_ report: QuickLookCacheAudit.Report) -> some View {
        let existing = report.targets.filter(\.exists).count
        return VStack(alignment: .leading, spacing: 6) {
            Text("缓存目标 \(report.targets.count) 个 · 存在 \(existing) 个")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .accessibilityIdentifier("optimize.quickLookCache.summary")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(report.targets) { target in
                    targetRow(target)
                }
            }
            if !report.incomplete.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("统计不完整").font(.caption.weight(.semibold))
                    ForEach(report.incomplete, id: \.self) { item in
                        Text("· \(item)").font(.caption)
                    }
                }
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("optimize.quickLookCache.incomplete")
            }
            Text(QuickLookCacheAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func targetRow(_ target: QuickLookCacheAudit.Target) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(target.label).font(.callout.weight(.medium))
                Text(target.role).font(.caption2.monospaced()).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(sizeDescription(target))
                    .font(.caption)
                    .foregroundStyle(target.isPartial ? Color.orange : Color.secondary)
            }
            Text("~/" + target.id)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let note = target.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(target.isPartial ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private func sizeDescription(_ target: QuickLookCacheAudit.Target) -> String {
        guard target.exists else {
            return target.isPartial ? "未检查" : "未发现"
        }
        guard let bytes = target.logicalBytes else {
            return target.isPartial ? "大小未知（部分）" : "大小未知"
        }
        let measured = DashboardFormat.bytes(bytes)
        return target.isPartial ? "至少 \(measured)（已测下界）" : measured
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
                QuickLookCacheAudit.local()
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
