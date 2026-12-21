import ResourceCore
import SwiftUI

/// F021 / F022 / F024 / F025 · 卸载只读审查集合页。
///
/// - 预览模式只渲染内置确定性样例，不读取本机应用包、用户目录或群组容器，按钮禁用；
/// - 实时模式进入页面不自动扫描，用户点击各区块按钮后才在后台只读检查；
/// - 每个区块独立维护任务、代次与取消状态，离开页面时取消并清理；
/// - 所有区块只读：不卸载应用、不退出进程、不移除文件、不清理或改写配置。
struct UninstallReviewPage: View {
    let preview: Bool
    let apps: [InstalledApp]

    @State private var sourceReport: AppInstallSourceAudit.Report?
    @State private var sourceBusy = false
    @State private var sourceJob: Task<Void, Never>?
    @State private var sourceGeneration = UUID()
    @State private var sourceNotice: String?

    @State private var copyReport: AppCopyProtectionAudit.Report?
    @State private var copyBusy = false
    @State private var copyJob: Task<Void, Never>?
    @State private var copyGeneration = UUID()
    @State private var copyNotice: String?

    @State private var remnantReport: AppRemnantAudit.Report?
    @State private var remnantBusy = false
    @State private var remnantJob: Task<Void, Never>?
    @State private var remnantGeneration = UUID()
    @State private var remnantNotice: String?
    @State private var remnantSelection: String

    @State private var changeReport: AppChangeRunningAudit.Report?
    @State private var changeBusy = false
    @State private var changeJob: Task<Void, Never>?
    @State private var changeGeneration = UUID()
    @State private var changeNotice: String?
    @State private var changeSelection: String
    @State private var changeBaselines: [String: AppChangeRunningAudit.BundleSnapshot] = [:]

    @State private var browserReport: BrowserProfileAudit.Report?
    @State private var browserBusy = false
    @State private var browserJob: Task<Void, Never>?
    @State private var browserGeneration = UUID()
    @State private var browserNotice: String?

    @State private var configReport: AppConfigReferenceAudit.Report?
    @State private var configBusy = false
    @State private var configJob: Task<Void, Never>?
    @State private var configGeneration = UUID()
    @State private var configNotice: String?
    @State private var configSelection: String

    @State private var trashReport: TrashUninstallAudit.Report?
    @State private var trashBusy = false
    @State private var trashJob: Task<Void, Never>?
    @State private var trashGeneration = UUID()
    @State private var trashNotice: String?

    init(preview: Bool, apps: [InstalledApp]) {
        self.preview = preview
        self.apps = apps
        let effective = preview ? Self.sampleApps : apps
        let first = effective.first?.id ?? ""
        _remnantSelection = State(initialValue: first)
        _changeSelection = State(initialValue: first)
        _configSelection = State(initialValue: first)
    }

    private var effectiveApps: [InstalledApp] {
        preview ? Self.sampleApps : apps
    }

    internal var shownSourceReport: AppInstallSourceAudit.Report? {
        sourceReport ?? (preview ? Self.sampleSourceReport : nil)
    }

    internal var shownCopyReport: AppCopyProtectionAudit.Report? {
        copyReport ?? (preview ? Self.sampleCopyReport : nil)
    }

    internal var shownRemnantReport: AppRemnantAudit.Report? {
        remnantReport ?? (preview ? Self.sampleRemnantReport : nil)
    }

    internal var shownChangeReport: AppChangeRunningAudit.Report? {
        changeReport ?? (preview ? Self.sampleChangeReport : nil)
    }

    internal var shownBrowserReport: BrowserProfileAudit.Report? {
        browserReport ?? (preview ? Self.sampleBrowserReport : nil)
    }

    internal var shownConfigReport: AppConfigReferenceAudit.Report? {
        configReport ?? (preview ? Self.sampleConfigReport : nil)
    }

    internal var shownTrashReport: TrashUninstallAudit.Report? {
        trashReport ?? (preview ? Self.sampleTrashReport : nil)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                BatchUninstallView(apps: effectiveApps, preview: preview)
                Divider()
                if effectiveApps.isEmpty {
                    Text("尚未读取应用清单。请先在软件页读取应用清单后再审查来源、多副本、残留证据、配置引用与运行变更。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    sourceSection
                    Divider()
                    copySection
                    Divider()
                    remnantSection
                    Divider()
                    changeSection
                    Divider()
                    configSection
                    Divider()
                }
                browserSection
                Divider()
                trashSection
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: apps.map(\.id)) { _, ids in
            guard !preview else { return }
            if !ids.contains(remnantSelection) { remnantSelection = ids.first ?? "" }
            if !ids.contains(changeSelection) { changeSelection = ids.first ?? "" }
            if !ids.contains(configSelection) { configSelection = ids.first ?? "" }
        }
        .onDisappear {
            cancelSource(announce: false)
            cancelCopy(announce: false)
            cancelRemnant(announce: false)
            cancelChange(announce: false)
            cancelConfig(announce: false)
            cancelBrowser(announce: false)
            cancelTrash(announce: false)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("卸载只读审查").font(.title2.bold())
                if preview { SampleBadge() }
                Spacer(minLength: 12)
            }
            Text("以下为卸载前的本地只读证据审查：不卸载应用、不退出进程、不移除文件、不清理配置。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if preview {
                Text("预览样例：不读取本机应用包、用户目录或群组容器。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - F024 安装来源

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("安装来源审查（F024）", busy: sourceBusy, cancel: { cancelSource() }, preview: preview)
            Text("只读结合 CLI 清单来源与包内收据是否存在分类；不读收据内容、不校验签名，不卸载或改动应用。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("检查安装来源") { startSource() }
                    .disabled(preview || sourceBusy || effectiveApps.isEmpty)
                    .accessibilityIdentifier("uninstall.source.scan")
                if sourceBusy && !preview { ProgressView().controlSize(.small) }
            }
            if let sourceNotice {
                Text(sourceNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("uninstall.source.notice")
            }
            if let report = shownSourceReport {
                sourceReportView(report)
            } else if sourceBusy && !preview {
                ProgressView("正在只读检查安装来源…").controlSize(.small)
            } else {
                emptyHint("尚未检查。点击「检查安装来源」开始只读分类。", previewHint: "预览不读取本机应用包。")
            }
        }
        .accessibilityIdentifier("uninstall.source")
    }

    private func sourceReportView(_ report: AppInstallSourceAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已检查 \(report.checked) 个应用 · App Store \(sourceCount(.appStore, in: report)) 个 · Homebrew \(sourceCount(.homebrewCask(token: nil), in: report)) 个 · 冲突 \(sourceCount(.conflict, in: report)) 个 · 其他/未核验 \(sourceCount(.unverified, in: report)) 个 · 无法核验 \(sourceCount(.unreadable, in: report)) 个")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("uninstall.source.summary")
            if report.entries.isEmpty {
                Text("没有可分类的应用条目。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(report.entries) { entry in
                        sourceRow(entry)
                    }
                }
            }
            if !report.incomplete.isEmpty {
                incompleteNotes(report.incomplete)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(AppInstallSourceAudit.limitations, id: \.self) { text in
                    Text("· \(text)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityIdentifier("uninstall.source.report")
    }

    private func sourceRow(_ entry: AppInstallSourceAudit.Entry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.name).font(.callout.weight(.medium))
                Spacer(minLength: 8)
                badge(entry.source.label, warning: entry.source == .conflict || entry.source == .unreadable)
            }
            Text("Bundle ID：\(entry.bundleID ?? "未知") · 版本：\(entry.version ?? "未知")")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(entry.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
            Text("依据：" + entry.evidence.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("uninstall.source.row")
    }

    private func sourceCount(_ target: AppInstallSourceAudit.Source, in report: AppInstallSourceAudit.Report) -> Int {
        report.entries.filter { entry in
            switch (entry.source, target) {
            case (.appStore, .appStore), (.unverified, .unverified), (.conflict, .conflict), (.unreadable, .unreadable):
                return true
            case (.homebrewCask, .homebrewCask):
                return true
            default:
                return false
            }
        }.count
    }

    // MARK: - F022 多副本与共享容器

    private var copySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("多副本与共享容器保护（F022）", busy: copyBusy, cancel: { cancelCopy() }, preview: preview)
            Text("同 App 多份副本只处理选中项；群组容器无法证明无其他 App 使用，一律保留。不删除、不移动、不移除。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("检查多副本与共享容器") { startCopy() }
                    .disabled(preview || copyBusy || effectiveApps.isEmpty)
                    .accessibilityIdentifier("uninstall.copy.scan")
                if copyBusy && !preview { ProgressView().controlSize(.small) }
            }
            if let copyNotice {
                Text(copyNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("uninstall.copy.notice")
            }
            if let report = shownCopyReport {
                copyReportView(report)
            } else if copyBusy && !preview {
                ProgressView("正在只读检查多副本与群组容器…").controlSize(.small)
            } else {
                emptyHint("尚未检查。点击「检查多副本与共享容器」开始只读盘点。", previewHint: "预览不读取本机目录。")
            }
        }
        .accessibilityIdentifier("uninstall.copy")
    }

    private func copyReportView(_ report: AppCopyProtectionAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已检查应用 \(report.checkedApps) 个 · 多副本 \(report.duplicates.count) 组 · 群组容器 \(report.sharedContainers.scanned ? "\(report.sharedContainers.total) 个" : "未检查")")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .accessibilityIdentifier("uninstall.copy.summary")
            if report.duplicates.isEmpty {
                Text("未发现同一 Bundle ID 的多份副本。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(report.duplicates) { group in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("多副本：\(group.bundleID)（\(group.copies.count) 份）")
                                .font(.callout.weight(.medium))
                                .textSelection(.enabled)
                            ForEach(group.copies) { copy in
                                Text("· \(copy.name) — \(copy.path)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Text("保护：仅选中项会被处理，其他副本保留；本版不执行移除。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("共享容器保护").font(.callout.weight(.medium))
                if report.sharedContainers.scanned {
                    Text("群组容器目录共 \(report.sharedContainers.total) 个真实目录；可能关联 \(report.sharedContainers.possibleMatches.count) 个（仅按 Bundle ID 标记，不证明归属）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(report.sharedContainers.possibleMatches, id: \.self) { name in
                        Text("· \(name)（可能关联，保留）")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                } else {
                    Text("未找到可读取的群组容器目录；或该路径是符号链接/非目录，未检查。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !report.incomplete.isEmpty {
                incompleteNotes(report.incomplete)
            }
            Text(AppCopyProtectionAudit.retentionNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("uninstall.copy.report")
    }

    // MARK: - F021 残留证据

    private var remnantSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("残留证据审查（F021）", busy: remnantBusy, cancel: { cancelRemnant() }, preview: preview)
            Text("只匹配完全相同的 Bundle ID（自动匹配）或应用名称（需确认）；相似名称、前缀和相邻目录不匹配，不读内容、不删除。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                appPicker(selection: $remnantSelection, identifier: "uninstall.remnant.app")
                    .disabled(preview || remnantBusy)
                Button("检查残留证据") { startRemnant() }
                    .disabled(preview || remnantBusy || selectedApp(remnantSelection) == nil)
                    .accessibilityIdentifier("uninstall.remnant.scan")
                if remnantBusy && !preview { ProgressView().controlSize(.small) }
            }
            if let remnantNotice {
                Text(remnantNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("uninstall.remnant.notice")
            }
            if let report = shownRemnantReport {
                remnantReportView(report)
            } else if remnantBusy && !preview {
                ProgressView("正在只读检查残留证据…").controlSize(.small)
            } else {
                emptyHint("尚未检查。选择应用后点击「检查残留证据」。", previewHint: "预览不读取本机用户目录。")
            }
        }
        .accessibilityIdentifier("uninstall.remnant")
    }

    private func remnantReportView(_ report: AppRemnantAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已检查类别 \(report.checkedCategories.count) 个 · 自动匹配 \(report.autoMatches.count) 个 · 需确认 \(report.needsConfirmation.count) 个")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .accessibilityIdentifier("uninstall.remnant.summary")
            if report.findings.isEmpty {
                Text("在已检查的固定目录中未发现精确匹配的残留证据。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !report.autoMatches.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("自动匹配（Bundle ID 精确）").font(.callout.weight(.semibold))
                    ForEach(report.autoMatches) { finding in
                        findingRow(finding)
                    }
                }
            }
            if !report.needsConfirmation.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("需确认（名称精确匹配，名称相似不等于归属）").font(.callout.weight(.semibold))
                    ForEach(report.needsConfirmation) { finding in
                        findingRow(finding)
                    }
                }
            }
            if !report.checkedCategories.isEmpty {
                Text("已检查类别：" + report.checkedCategories.joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !report.incomplete.isEmpty {
                incompleteNotes(report.incomplete)
            }
        }
        .accessibilityIdentifier("uninstall.remnant.report")
    }

    private func findingRow(_ finding: AppRemnantAudit.Finding) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(finding.category).font(.caption.weight(.semibold))
                Spacer(minLength: 8)
                badge(finding.confidence == .bundleIDExact ? "自动匹配" : "需确认",
                      warning: finding.confidence == .nameOnly)
            }
            Text("~/" + finding.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(finding.isDirectory ? "目录" : "文件") · \(finding.clue)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    // MARK: - F025 运行与变更

    private var changeSection: some View {
        let selected = selectedApp(changeSelection)
        let hasBaseline = selected.map { changeBaselines[$0.path] != nil } ?? false
        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle("运行与变更审查（F025）", busy: changeBusy, cancel: { cancelChange() }, preview: preview)
            Text("首次核对记录当前应用包快照作为基准，再次核对时比较 Bundle ID、版本与目录身份；只读探测运行占用，不退出进程、不卸载。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                appPicker(selection: $changeSelection, identifier: "uninstall.change.app")
                    .disabled(preview || changeBusy)
                Button(hasBaseline ? "重新核对变更与运行" : "记录基准并检查运行") { startChange() }
                    .disabled(preview || changeBusy || selected == nil)
                    .accessibilityIdentifier("uninstall.change.scan")
                if hasBaseline && !preview {
                    Button("清除基准") {
                        if let selected { changeBaselines[selected.path] = nil }
                        changeReport = nil
                        changeNotice = "已清除该应用的变更基准。"
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityIdentifier("uninstall.change.resetBaseline")
                }
                if changeBusy && !preview { ProgressView().controlSize(.small) }
            }
            if let changeNotice {
                Text(changeNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("uninstall.change.notice")
            }
            if let report = shownChangeReport {
                changeReportView(report)
            } else if changeBusy && !preview {
                ProgressView("正在只读核对应用包与运行占用…").controlSize(.small)
            } else {
                emptyHint(
                    hasBaseline ? "已记录基准，尚未核对。" : "尚未检查。选择应用后点击「记录基准并检查运行」。",
                    previewHint: "预览不读取本机应用包，也不执行进程探测。"
                )
            }
        }
        .accessibilityIdentifier("uninstall.change")
    }

    private func changeReportView(_ report: AppChangeRunningAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(report.appName).font(.callout.weight(.medium))
                Spacer(minLength: 8)
                badge(report.change.label, warning: !isNeutralChange(report.change))
            }
            Text(report.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(2)
            Text("基准：\(snapshotText(report.baseline)) · 当前：\(snapshotText(report.current))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("运行占用").font(.caption.weight(.semibold))
                Spacer(minLength: 8)
                badge(report.running.label, warning: isRunningWarning(report.running))
            }
            Text(report.recheckAdvice)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("未观察到占用不等于可以卸载；本版不识别进程名、不退出进程、不执行卸载。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("uninstall.change.report")
    }

    private func snapshotText(_ snapshot: AppChangeRunningAudit.BundleSnapshot?) -> String {
        guard let snapshot else { return "未记录" }
        return "\(snapshot.bundleID) \(snapshot.version)"
    }

    private func isNeutralChange(_ state: AppChangeRunningAudit.ChangeState) -> Bool {
        switch state {
        case .baselineRecorded, .unchanged: return true
        case .changed, .missing, .unverifiable: return false
        }
    }

    private func isRunningWarning(_ state: AppChangeRunningAudit.RunningState) -> Bool {
        switch state {
        case .notObserved: return false
        case .inUse, .unknown: return true
        }
    }

    // MARK: - F023 浏览器个人资料

    private var browserSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("浏览器个人资料审查（F023）", busy: browserBusy, cancel: { cancelBrowser() }, preview: preview)
            Text("只读清点 Chromium 系浏览器固定资料目录，区分个人、共享/访客、系统与未验证资料；只检查敏感条目是否存在，不读 Cookie、密码、扩展或自动填充内容，不删除。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("检查浏览器个人资料") { startBrowser() }
                    .disabled(preview || browserBusy)
                    .accessibilityIdentifier("uninstall.browser.scan")
                if browserBusy && !preview { ProgressView().controlSize(.small) }
            }
            if let browserNotice {
                Text(browserNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("uninstall.browser.notice")
            }
            if let report = shownBrowserReport {
                browserReportView(report)
            } else if browserBusy && !preview {
                ProgressView("正在只读检查浏览器个人资料…").controlSize(.small)
            } else {
                emptyHint("尚未检查。点击「检查浏览器个人资料」开始只读盘点。", previewHint: "预览不读取本机浏览器资料。")
            }
        }
        .accessibilityIdentifier("uninstall.browser")
    }

    private func browserReportView(_ report: BrowserProfileAudit.Report) -> some View {
        let scannedBrowsers = report.browsers.filter(\.scanned)
        let profiles = scannedBrowsers.flatMap(\.profiles)
        let sensitiveCount = profiles.filter { !$0.sensitivity.isEmpty }.count
        return VStack(alignment: .leading, spacing: 8) {
            Text("已扫描浏览器 \(scannedBrowsers.count) 个 · 资料 \(profiles.count) 个 · 含敏感线索 \(sensitiveCount) 个")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .accessibilityIdentifier("uninstall.browser.summary")
            ForEach(report.browsers) { browser in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(browser.id).font(.callout.weight(.semibold))
                        Spacer(minLength: 8)
                        badge(browser.scanned ? "已扫描" : "未扫描", warning: false)
                    }
                    Text("~/\(browser.root)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if browser.scanned && browser.profiles.isEmpty {
                        Text("该资料目录为空或没有直接资料子目录。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(browser.profiles) { profile in
                        profileRow(profile)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            if !report.incomplete.isEmpty {
                incompleteNotes(report.incomplete)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(BrowserProfileAudit.limitations, id: \.self) { text in
                    Text("· \(text)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityIdentifier("uninstall.browser.report")
    }

    private func profileRow(_ profile: BrowserProfileAudit.Profile) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(profile.name).font(.caption.weight(.semibold))
                Spacer(minLength: 8)
                badge(profile.kind.label, warning: profile.kind == .unverified)
            }
            Text("~/" + profile.path)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if profile.sensitivity.isEmpty {
                Text("未发现已知敏感条目（不代表没有其他数据）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("敏感线索：" + profile.sensitivity.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Text(BrowserProfileAudit.sensitiveNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    // MARK: - F026 配置引用

    private var configSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("卸载后配置引用审查（F026）", busy: configBusy, cancel: { cancelConfig() }, preview: preview)
            Text("只报告 home 固定 Shell 与 Hook/MCP 配置文件中引用所选应用的相对路径行号；不展示或改写配置内容，不执行其中的命令。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                appPicker(selection: $configSelection, identifier: "uninstall.config.app")
                    .disabled(preview || configBusy)
                Button("检查配置引用") { startConfig() }
                    .disabled(preview || configBusy || selectedApp(configSelection) == nil)
                    .accessibilityIdentifier("uninstall.config.scan")
                if configBusy && !preview { ProgressView().controlSize(.small) }
            }
            if let configNotice {
                Text(configNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("uninstall.config.notice")
            }
            if let report = shownConfigReport {
                configReportView(report)
            } else if configBusy && !preview {
                ProgressView("正在只读检查配置引用…").controlSize(.small)
            } else {
                emptyHint("尚未检查。选择应用后点击「检查配置引用」。", previewHint: "预览不读取本机配置文件。")
            }
        }
        .accessibilityIdentifier("uninstall.config")
    }

    private func configReportView(_ report: AppConfigReferenceAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已检查配置文件 \(report.checkedFiles.count) 个 · 发现引用 \(report.references.count) 处")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .accessibilityIdentifier("uninstall.config.summary")
            if report.references.isEmpty {
                Text("在已检查的固定配置文件中未发现引用。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.references) { reference in
                        Text("\(reference.configPath):\(reference.lineNumber) · \(reference.kind.label)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            if !report.checkedFiles.isEmpty {
                Text("已检查文件：" + report.checkedFiles.joined(separator: "、"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !report.incomplete.isEmpty {
                incompleteNotes(report.incomplete)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(AppConfigReferenceAudit.limitations, id: \.self) { text in
                    Text("· \(text)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityIdentifier("uninstall.config.report")
    }

    // MARK: - F027 废纸篓中的 App

    private var trashSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("废纸篓 App 联动审查（F027）", busy: trashBusy, cancel: { cancelTrash() }, preview: preview)
            Text("只读列出用户废纸篓中的 .app 应用包及其 Bundle ID 与版本；不清空废纸篓、不移除残留、不处理 Homebrew 记录，也不管理跳过或关闭提醒。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("检查废纸篓中的 App") { startTrash() }
                    .disabled(preview || trashBusy)
                    .accessibilityIdentifier("uninstall.trash.scan")
                if trashBusy && !preview { ProgressView().controlSize(.small) }
            }
            if let trashNotice {
                Text(trashNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("uninstall.trash.notice")
            }
            if let report = shownTrashReport {
                trashReportView(report)
            } else if trashBusy && !preview {
                ProgressView("正在只读检查废纸篓中的 App…").controlSize(.small)
            } else {
                emptyHint("尚未检查。点击「检查废纸篓中的 App」开始只读盘点。", previewHint: "预览不读取本机废纸篓。")
            }
        }
        .accessibilityIdentifier("uninstall.trash")
    }

    private func trashReportView(_ report: TrashUninstallAudit.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if report.trashScanned {
                Text("用户废纸篓中 App \(report.apps.count) 个")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .accessibilityIdentifier("uninstall.trash.summary")
                if report.apps.isEmpty {
                    Text("用户废纸篓中没有发现 .app 应用包目录。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(report.apps) { app in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(app.name).font(.callout.weight(.medium))
                                    Spacer(minLength: 8)
                                    badge(app.status.label, warning: app.status != .readable)
                                }
                                Text("Bundle ID：\(app.bundleID ?? "未知") · 版本：\(app.version ?? "未知")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("~/" + app.path)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            } else if report.incomplete.isEmpty {
                Text("未找到用户废纸篓目录。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !report.incomplete.isEmpty {
                incompleteNotes(report.incomplete)
            }
            Text(TrashUninstallAudit.note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("残留与 Homebrew 记录未在本页处理；可按所选应用使用上方「残留证据审查」进一步只读查看。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("uninstall.trash.report")
    }

    // MARK: - Shared UI

    private func sectionTitle(
        _ title: String,
        busy: Bool,
        cancel: @escaping () -> Void,
        preview: Bool
    ) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.headline)
            Spacer(minLength: 12)
            if busy && !preview {
                Button("取消检查", action: cancel)
                    .accessibilityIdentifier("uninstall.cancel")
            }
        }
    }

    private func appPicker(selection: Binding<String>, identifier: String) -> some View {
        Picker("应用", selection: selection) {
            ForEach(effectiveApps) { app in
                Text(app.name).tag(app.id)
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .accessibilityIdentifier(identifier)
    }

    private func selectedApp(_ id: String) -> InstalledApp? {
        effectiveApps.first { $0.id == id }
    }

    private func emptyHint(_ text: String, previewHint: String) -> some View {
        Text(preview ? previewHint : text)
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func incompleteNotes(_ notes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("检查不完整").font(.caption.weight(.semibold))
            ForEach(notes, id: \.self) { note in
                Text("· \(note)").font(.caption)
            }
        }
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("uninstall.incomplete")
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

    // MARK: - Background read-only orchestration

    private func startSource() {
        guard !preview, !sourceBusy, sourceJob == nil else { return }
        let ticket = UUID()
        let list = apps
        sourceGeneration = ticket
        sourceReport = nil
        sourceNotice = nil
        sourceBusy = true
        sourceJob = Task { @MainActor in
            defer {
                if sourceGeneration == ticket {
                    sourceBusy = false
                    sourceJob = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                AppInstallSourceAudit.local(apps: list)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard sourceGeneration == ticket, !Task.isCancelled else { return }
            sourceReport = result
        }
    }

    private func cancelSource(announce: Bool = true) {
        guard sourceBusy || sourceJob != nil else { return }
        sourceGeneration = UUID()
        sourceJob?.cancel()
        sourceJob = nil
        sourceBusy = false
        if announce { sourceNotice = "已取消检查，未更新结果。" }
    }

    private func startCopy() {
        guard !preview, !copyBusy, copyJob == nil else { return }
        let ticket = UUID()
        let list = apps
        copyGeneration = ticket
        copyReport = nil
        copyNotice = nil
        copyBusy = true
        copyJob = Task { @MainActor in
            defer {
                if copyGeneration == ticket {
                    copyBusy = false
                    copyJob = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                AppCopyProtectionAudit.local(apps: list)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard copyGeneration == ticket, !Task.isCancelled else { return }
            copyReport = result
        }
    }

    private func cancelCopy(announce: Bool = true) {
        guard copyBusy || copyJob != nil else { return }
        copyGeneration = UUID()
        copyJob?.cancel()
        copyJob = nil
        copyBusy = false
        if announce { copyNotice = "已取消检查，未更新结果。" }
    }

    private func startRemnant() {
        guard !preview, !remnantBusy, remnantJob == nil, let app = selectedApp(remnantSelection) else { return }
        let ticket = UUID()
        remnantGeneration = ticket
        remnantReport = nil
        remnantNotice = nil
        remnantBusy = true
        let name = app.name
        let bundleID = UninstallAuditSubject(app).bundleID
        remnantJob = Task { @MainActor in
            defer {
                if remnantGeneration == ticket {
                    remnantBusy = false
                    remnantJob = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                AppRemnantAudit.local(name: name, bundleID: bundleID)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard remnantGeneration == ticket, !Task.isCancelled else { return }
            remnantReport = result
        }
    }

    private func cancelRemnant(announce: Bool = true) {
        guard remnantBusy || remnantJob != nil else { return }
        remnantGeneration = UUID()
        remnantJob?.cancel()
        remnantJob = nil
        remnantBusy = false
        if announce { remnantNotice = "已取消检查，未更新结果。" }
    }

    private func startChange() {
        guard !preview, !changeBusy, changeJob == nil, let app = selectedApp(changeSelection) else { return }
        let ticket = UUID()
        changeGeneration = ticket
        changeReport = nil
        changeNotice = nil
        changeBusy = true
        let name = app.name
        let path = app.path
        let baseline = changeBaselines[app.path]
        changeJob = Task { @MainActor in
            defer {
                if changeGeneration == ticket {
                    changeBusy = false
                    changeJob = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                await AppChangeRunningAudit.localReport(appName: name, path: path, baseline: baseline)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard changeGeneration == ticket, !Task.isCancelled else { return }
            if let snapshot = result.baseline {
                changeBaselines[app.path] = snapshot
            }
            changeReport = result
        }
    }

    private func cancelChange(announce: Bool = true) {
        guard changeBusy || changeJob != nil else { return }
        changeGeneration = UUID()
        changeJob?.cancel()
        changeJob = nil
        changeBusy = false
        if announce { changeNotice = "已取消检查，未更新结果。" }
    }

    private func startBrowser() {
        guard !preview, !browserBusy, browserJob == nil else { return }
        let ticket = UUID()
        browserGeneration = ticket
        browserReport = nil
        browserNotice = nil
        browserBusy = true
        browserJob = Task { @MainActor in
            defer {
                if browserGeneration == ticket {
                    browserBusy = false
                    browserJob = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                BrowserProfileAudit.local()
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard browserGeneration == ticket, !Task.isCancelled else { return }
            browserReport = result
        }
    }

    private func cancelBrowser(announce: Bool = true) {
        guard browserBusy || browserJob != nil else { return }
        browserGeneration = UUID()
        browserJob?.cancel()
        browserJob = nil
        browserBusy = false
        if announce { browserNotice = "已取消检查，未更新结果。" }
    }

    private func startConfig() {
        guard !preview, !configBusy, configJob == nil, let app = selectedApp(configSelection) else { return }
        let ticket = UUID()
        configGeneration = ticket
        configReport = nil
        configNotice = nil
        configBusy = true
        let name = app.name
        let path = app.path
        let bundleID = UninstallAuditSubject(app).bundleID
        configJob = Task { @MainActor in
            defer {
                if configGeneration == ticket {
                    configBusy = false
                    configJob = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                AppConfigReferenceAudit.local(appName: name, bundleID: bundleID, appPath: path)
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard configGeneration == ticket, !Task.isCancelled else { return }
            configReport = result
        }
    }

    private func cancelConfig(announce: Bool = true) {
        guard configBusy || configJob != nil else { return }
        configGeneration = UUID()
        configJob?.cancel()
        configJob = nil
        configBusy = false
        if announce { configNotice = "已取消检查，未更新结果。" }
    }

    private func startTrash() {
        guard !preview, !trashBusy, trashJob == nil else { return }
        let ticket = UUID()
        trashGeneration = ticket
        trashReport = nil
        trashNotice = nil
        trashBusy = true
        trashJob = Task { @MainActor in
            defer {
                if trashGeneration == ticket {
                    trashBusy = false
                    trashJob = nil
                }
            }
            let worker = Task.detached(priority: .utility) {
                TrashUninstallAudit.local()
            }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard trashGeneration == ticket, !Task.isCancelled else { return }
            trashReport = result
        }
    }

    private func cancelTrash(announce: Bool = true) {
        guard trashBusy || trashJob != nil else { return }
        trashGeneration = UUID()
        trashJob?.cancel()
        trashJob = nil
        trashBusy = false
        if announce { trashNotice = "已取消检查，未更新结果。" }
    }

    // MARK: - Deterministic preview samples

    static let sampleNow = Date(timeIntervalSince1970: 1_760_000_000)

    static let sampleApps: [InstalledApp] = [
        InstalledApp(
            name: "示例笔记",
            path: "/示例应用/示例笔记.app",
            bundleID: .value("com.example.notes"),
            source: .value("App"),
            uninstallName: .value("示例笔记"),
            size: .value("12 MB")
        ),
        InstalledApp(
            name: "示例笔记（副本）",
            path: "/示例备份/示例笔记.app",
            bundleID: .value("com.example.notes"),
            source: .value("App"),
            uninstallName: .value("示例笔记"),
            size: .value("12 MB")
        ),
        InstalledApp(
            name: "示例终端",
            path: "/Applications/示例终端.app",
            bundleID: .value("com.example.terminal"),
            source: .value("Homebrew"),
            uninstallName: .value("example-terminal"),
            size: .value("8 MB")
        )
    ]

    static let sampleSourceReport = AppInstallSourceAudit.Report(
        entries: [
            AppInstallSourceAudit.Entry(
                id: "/示例应用/示例笔记.app",
                name: "示例笔记",
                path: "/示例应用/示例笔记.app",
                bundleID: "com.example.notes",
                version: "1.4.0",
                source: .appStore,
                evidence: [
                    "CLI 清单来源为 App",
                    "包内存在 MAS 收据文件（仅检查存在性，不读内容）"
                ]
            ),
            AppInstallSourceAudit.Entry(
                id: "/Applications/示例终端.app",
                name: "示例终端",
                path: "/Applications/示例终端.app",
                bundleID: "com.example.terminal",
                version: "2.1.0",
                source: .homebrewCask(token: "example-terminal"),
                evidence: [
                    "CLI 清单来源为 Homebrew",
                    "cask token：example-terminal",
                    "包内未发现 MAS 收据"
                ]
            ),
            AppInstallSourceAudit.Entry(
                id: "/示例应用/示例冲突.app",
                name: "示例冲突",
                path: "/示例应用/示例冲突.app",
                bundleID: "com.example.conflict",
                version: "1.0",
                source: .conflict,
                evidence: [
                    "CLI 清单来源为 Homebrew",
                    "cask token：example-conflict",
                    "包内存在 MAS 收据文件（仅检查存在性，不读内容）"
                ]
            ),
            AppInstallSourceAudit.Entry(
                id: "/示例应用/示例未知.app",
                name: "示例未知",
                path: "/示例应用/示例未知.app",
                bundleID: "com.example.unknown",
                version: "1.0",
                source: .unverified,
                evidence: ["CLI 清单来源为 App", "包内未发现 MAS 收据"]
            ),
            AppInstallSourceAudit.Entry(
                id: "/示例应用/示例已移除.app",
                name: "示例已移除",
                path: "/示例应用/示例已移除.app",
                bundleID: "com.example.missing",
                version: nil,
                source: .unreadable,
                evidence: ["应用包路径不存在", "CLI 清单来源未知"]
            )
        ],
        incomplete: []
    )

    static let sampleCopyReport = AppCopyProtectionAudit.Report(
        duplicates: [
            AppCopyProtectionAudit.DuplicateGroup(
                id: "com.example.notes",
                bundleID: "com.example.notes",
                copies: [
                    AppCopyProtectionAudit.Copy(id: "/示例应用/示例笔记.app", name: "示例笔记", path: "/示例应用/示例笔记.app"),
                    AppCopyProtectionAudit.Copy(id: "/示例备份/示例笔记.app", name: "示例笔记（副本）", path: "/示例备份/示例笔记.app")
                ]
            )
        ],
        sharedContainers: AppCopyProtectionAudit.SharedContainers(
            scanned: true,
            total: 3,
            possibleMatches: ["group.com.example.notes.shared"]
        ),
        checkedApps: 3,
        incomplete: []
    )

    static let sampleRemnantReport = AppRemnantAudit.Report(
        appName: "示例笔记",
        bundleID: "com.example.notes",
        findings: [
            AppRemnantAudit.Finding(
                id: "Library/Application Support/示例笔记",
                category: "应用支持",
                path: "Library/Application Support/示例笔记",
                confidence: .nameOnly,
                isDirectory: true
            ),
            AppRemnantAudit.Finding(
                id: "Library/Caches/com.example.notes",
                category: "缓存",
                path: "Library/Caches/com.example.notes",
                confidence: .bundleIDExact,
                isDirectory: true
            ),
            AppRemnantAudit.Finding(
                id: "Library/Preferences/com.example.notes.plist",
                category: "偏好设置",
                path: "Library/Preferences/com.example.notes.plist",
                confidence: .bundleIDExact,
                isDirectory: false
            )
        ],
        checkedCategories: ["应用支持", "缓存", "偏好设置", "日志", "窗口状态"],
        incomplete: ["跳过符号链接：Library/Caches/com.example.notes-link"]
    )

    static let sampleChangeReport = AppChangeRunningAudit.Report(
        appName: "示例笔记",
        path: "/示例应用/示例笔记.app",
        baseline: AppChangeRunningAudit.BundleSnapshot(
            path: "/示例应用/示例笔记.app",
            bundleID: "com.example.notes",
            version: "1.4.0",
            device: 1,
            inode: 100
        ),
        current: AppChangeRunningAudit.BundleSnapshot(
            path: "/示例应用/示例笔记.app",
            bundleID: "com.example.notes",
            version: "1.5.0",
            device: 1,
            inode: 100
        ),
        change: .changed("版本已变化：1.4.0 → 1.5.0"),
        running: .inUse("本次在当前用户可见进程中检测到打开项"),
        baselineRecordedNow: false,
        checkedAt: sampleNow
    )

    static let sampleBrowserReport = BrowserProfileAudit.Report(
        browsers: [
            BrowserProfileAudit.Browser(
                id: "Google Chrome",
                root: "Library/Application Support/Google/Chrome",
                scanned: true,
                profiles: [
                    BrowserProfileAudit.Profile(
                        id: "Library/Application Support/Google/Chrome/Default",
                        browser: "Google Chrome",
                        name: "Default",
                        path: "Library/Application Support/Google/Chrome/Default",
                        kind: .personal,
                        sensitivity: [
                            "可能保存登录数据与密码",
                            "可能包含扩展数据",
                            "可能包含 Cookie 会话",
                            "可能包含自动填充与支付线索（仅检查文件存在）"
                        ]
                    ),
                    BrowserProfileAudit.Profile(
                        id: "Library/Application Support/Google/Chrome/Guest Profile",
                        browser: "Google Chrome",
                        name: "Guest Profile",
                        path: "Library/Application Support/Google/Chrome/Guest Profile",
                        kind: .shared,
                        sensitivity: []
                    ),
                    BrowserProfileAudit.Profile(
                        id: "Library/Application Support/Google/Chrome/System Profile",
                        browser: "Google Chrome",
                        name: "System Profile",
                        path: "Library/Application Support/Google/Chrome/System Profile",
                        kind: .system,
                        sensitivity: []
                    ),
                    BrowserProfileAudit.Profile(
                        id: "Library/Application Support/Google/Chrome/Work Profile",
                        browser: "Google Chrome",
                        name: "Work Profile",
                        path: "Library/Application Support/Google/Chrome/Work Profile",
                        kind: .unverified,
                        sensitivity: []
                    )
                ]
            ),
            BrowserProfileAudit.Browser(
                id: "Microsoft Edge",
                root: "Library/Application Support/Microsoft Edge",
                scanned: false,
                profiles: []
            )
        ],
        incomplete: ["跳过符号链接：Library/Application Support/Google/Chrome/Profile 8"]
    )

    static let sampleConfigReport = AppConfigReferenceAudit.Report(
        appName: "示例笔记",
        bundleID: "com.example.notes",
        references: [
            AppConfigReferenceAudit.Reference(
                id: ".zshrc|3|path",
                configPath: ".zshrc",
                lineNumber: 3,
                kind: .appPath
            ),
            AppConfigReferenceAudit.Reference(
                id: ".bashrc|8|bundle",
                configPath: ".bashrc",
                lineNumber: 8,
                kind: .bundleID
            ),
            AppConfigReferenceAudit.Reference(
                id: ".claude/settings.json|12|name",
                configPath: ".claude/settings.json",
                lineNumber: 12,
                kind: .appName
            )
        ],
        checkedFiles: [".zshrc", ".bashrc", ".zprofile", ".claude/settings.json"],
        incomplete: ["跳过符号链接：.profile"]
    )

    static let sampleTrashReport = TrashUninstallAudit.Report(
        trashScanned: true,
        apps: [
            TrashUninstallAudit.TrashedApp(
                id: ".Trash/示例笔记.app",
                name: "示例笔记.app",
                path: ".Trash/示例笔记.app",
                bundleID: "com.example.notes",
                version: "1.4.0",
                status: .readable
            ),
            TrashUninstallAudit.TrashedApp(
                id: ".Trash/旧应用.app",
                name: "旧应用.app",
                path: ".Trash/旧应用.app",
                bundleID: nil,
                version: nil,
                status: .unverifiable("无法读取应用包 Info.plist")
            )
        ],
        incomplete: []
    )
}
