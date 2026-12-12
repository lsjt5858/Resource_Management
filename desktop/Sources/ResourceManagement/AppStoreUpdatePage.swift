import AppKit
import ResourceCore
import SwiftUI
import UniformTypeIdentifiers

/// F030 · 单渠道（Mac App Store）应用更新检测。
///
/// 固定公共签名：`AppStoreUpdatePage(preview:scenario:)`。
///
/// - `preview == true`：只渲染内置确定性样例，不读取本机、不发网络请求；
///   `scenario` 决定 初始未查 / 有更新 / 无更高版本 / 渠道不可用 四种展示。
/// - `preview == false`：进入页面、选中应用、刷新系统源都不联网；只有用户
///   再次点击「查询中国区 Mac App Store」才通过固定 HTTPS Lookup 发一次
///   所选 Bundle ID。不下载、不升级、不打开返回里的任何链接。
struct AppStoreUpdatePage: View {
    let preview: Bool
    let scenario: SoftwarePreviewScenario

    /// 仅离屏预览使用：标注当前样例已处于「已忽略」状态；不读写偏好存储。
    private let previewIgnored: Bool
    /// 集成可注入专用偏好封装；非预览时在 onAppear 惰性创建。预览保持为 nil。
    private let injectedPreferences: AppStoreUpdateIgnorePreferences?

    @State private var local: LocalMASApp?
    @State private var outcome: AppStoreUpdateOutcome = .notSelected
    @State private var busy = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var preferences: AppStoreUpdateIgnorePreferences?
    @State private var ignoredSet = AppStoreUpdateIgnoreSet()
    @State private var saveMessage: String?

    init(
        preview: Bool,
        scenario: SoftwarePreviewScenario,
        previewIgnored: Bool = false,
        preferences: AppStoreUpdateIgnorePreferences? = nil
    ) {
        self.preview = preview
        self.scenario = scenario
        self.previewIgnored = previewIgnored
        self.injectedPreferences = preferences
    }

    /// 离屏预览样例按场景给出；非预览一律从「未选择」开始。
    internal var sample: AppStoreUpdateOutcome {
        guard preview else { return .notSelected }
        switch scenario {
        case .initial: return .notSelected
        // .result 展示有证据的「满足」档；.empty 展示「未知」档；「不满足」由离线 fixture 覆盖。
        case .result: return .updateAvailable(
            local: Self.sampleLocal,
            remote: Self.sampleRemote(version: "2.4.0", minimumOS: "12.0"),
            requirement: .met)
        case .empty: return .upToDate(
            local: Self.sampleLocal,
            remote: Self.sampleRemote(version: "1.8.2", minimumOS: nil),
            requirement: .unknown)
        case .failure: return .unavailable(.noMatch)
        }
    }

    private var shown: AppStoreUpdateOutcome { preview ? sample : outcome }

    /// 当前命中的忽略规则。预览只按注入的 `previewIgnored` 标注；非预览对照本地规则集。
    internal var ignoredRule: AppStoreUpdateIgnoreRule? {
        if preview {
            guard previewIgnored, case .updateAvailable = sample else { return nil }
            return Self.sampleIgnoreRule
        }
        return ignoredSet.matchedRule(for: outcome)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            scopeNote
            requestSummary
            content
            limitationNote
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .onAppear {
            guard !preview else { return }
            let store = injectedPreferences ?? AppStoreUpdateIgnorePreferences()
            preferences = store
            ignoredSet = store.rules
        }
        .onDisappear { stop() }
    }

    private var header: some View {
        HStack {
            Text("Mac App Store 更新检测").font(.headline)
            PlaceholderBadge(text: "待对图")
            if preview { SampleBadge() }
            Spacer()
            if busy {
                Button("取消", action: stop)
            } else {
                Button("选择本地 App…", action: chooseApp).disabled(preview)
                Button("查询中国区 Mac App Store", action: refresh)
                    .disabled(preview || local == nil)
            }
        }
    }

    private var scopeNote: some View {
        Text("仅读取所选 .app 的 Bundle ID、营销版本与 MAS 收据存在性作为范围提示；不校验签名或购买凭证。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var requestSummary: some View {
        let request = AppStoreLookupRequest(bundleID: displayedBundleID, country: "cn")
        return VStack(alignment: .leading, spacing: 6) {
            Text("查询约定").font(.subheadline)
            labelRow("目的地", request.destination)
            labelRow("地区", "中国区（cn）")
            labelRow("发送字段", request.sentFields.map { "\($0.name)=\($0.value)" }.joined(separator: " · "))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var displayedBundleID: String {
        switch shown {
        case .selectedLocally(let app), .upToDate(let app, _, _), .updateAvailable(let app, _, _):
            return app.bundleID
        case .notSelected, .unavailable:
            return local?.bundleID ?? "<所选 Bundle ID>"
        }
    }

    private func labelRow(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).font(.caption).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            Text(value).font(.callout).monospacedDigit()
        }
    }

    @ViewBuilder private var content: some View {
        switch shown {
        case .notSelected:
            ContentUnavailableView(
                preview ? "预览样例 · 尚未选择应用" : "尚未选择本机 App",
                systemImage: "app.badge",
                description: Text(preview
                    ? "此为离屏预览状态，不会读取本机目录或发起查询。"
                    : "点击「选择本地 App…」挑选单个 .app；进入页面或刷新系统源都不会联网。")
            )
        case .selectedLocally(let app):
            localSummary(app, remote: nil, requirement: .unknown)
            Text("尚未查询；点击「查询中国区 Mac App Store」发起一次 Lookup。")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .upToDate(let app, let remote, let requirement):
            localSummary(app, remote: remote, requirement: requirement)
            Label("未发现更高版本", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        case .updateAvailable(let app, let remote, let requirement):
            localSummary(app, remote: remote, requirement: requirement)
            if let ignored = ignoredRule {
                Label("此版本更新提醒已忽略", systemImage: "eye.slash.circle")
                    .foregroundStyle(.secondary)
                Text("仅忽略 \(ignored.remoteVersion)；商店出现其他版本时，提醒不会被旧规则吞掉。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("撤销当前忽略", action: revokeIgnore)
            } else {
                Label("发现更高版本", systemImage: "arrow.up.circle")
                    .foregroundStyle(.orange)
                Text("本页只提示版本差异；不下载、不升级，也不打开商店网页。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("忽略此版本", action: ignoreCurrent)
                    .disabled(preview)
            }
            if let saveMessage {
                Label(saveMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .font(.caption)
            }
        case .unavailable(let reason):
            VStack(alignment: .leading, spacing: 8) {
                Label(reason.title, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                Text("保守判定为渠道不可用；不据此推断已是最新，也不展示猜测的更新状态。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func localSummary(
        _ app: LocalMASApp,
        remote: AppStoreRemoteEntry?,
        requirement: AppStoreOSRequirement
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            labelRow("Bundle ID", app.bundleID)
            labelRow("本机版本", app.marketingVersion)
            if let remote {
                labelRow("远端版本", remote.version)
                if let name = remote.name { labelRow("名称", name) }
                if let seller = remote.seller { labelRow("开发者", seller) }
                labelRow("最低系统", requirementText(requirement, minimum: remote.minimumOSVersion))
            }
            labelRow("MAS 收据", app.masReceiptPresent ? "存在（仅作范围提示）" : "未发现")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func requirementText(_ requirement: AppStoreOSRequirement, minimum: String?) -> String {
        switch requirement {
        case .met:
            let required = minimum.map { "要求 macOS \($0) · " } ?? ""
            return "\(required)满足（满足不等于可安装）"
        case .notMet:
            let required = minimum.map { "要求 macOS \($0) · " } ?? ""
            return "\(required)不满足（本机低于商店要求）"
        case .unknown:
            return "未知（缺少可核实的版本字段）"
        }
    }

    private var limitationNote: some View {
        Text("仅核对中国区 Mac 软件记录；响应中的网页链接一律忽略，不跨站、不使用 HTTP。收据存在不等于条目在架或可安装；最低系统满足不等于可安装，不校验芯片架构、授权或收据；没有收据时仍只对照同 ID 的中国区商店版本，不判定本机安装渠道或可升级性。忽略只针对当前精确版本，不是自动查询、更新或通知，也不压制其他版本的提醒。")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func chooseApp() {
        guard !preview else { return }
        stop()
        let ticket = generation
        busy = true
        job = Task {
            defer {
                if generation == ticket {
                    busy = false
                    job = nil
                }
            }
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.applicationBundle]
            panel.prompt = "选择"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let result = AppStoreUpdateBundleReader.read(at: url)
            // 已取消或期间切换过任务：丢弃本次读取结果。
            guard generation == ticket else { return }
            switch result {
            case .success(let app):
                local = app
                outcome = .selectedLocally(app)
            case .failure(let reason):
                // 读取失败必须清掉旧条目，禁止再拿上一个 App 发起查询。
                local = nil
                outcome = .unavailable(reason)
            }
        }
    }

    private func refresh() {
        guard !preview, let local else { return }
        stop()
        let ticket = generation
        busy = true
        saveMessage = nil
        // 发起重查即清掉旧结果，避免 busy/取消期间页面残留上一次结论被误操作。
        outcome = .selectedLocally(local)
        job = Task {
            let result = await AppStoreUpdateChecker.check(
                local: local, transport: AppStoreLookupHTTPClient())
            guard generation == ticket else { return }
            busy = false
            job = nil
            outcome = result
        }
    }

    /// 仅在「已确认有更高版本」且当前所选 App 一致、非 busy 时写规则；
    /// 选择、失败、取消、重查中或过时结果都不走这里。
    private func ignoreCurrent() {
        guard !preview, !busy, let current = local,
              case .updateAvailable(let app, let remote, _) = outcome,
              app.bundleID == current.bundleID else { return }
        guard let rule = AppStoreUpdateIgnoreRule(
            bundleID: app.bundleID,
            channel: .macAppStoreCN,
            remoteVersion: remote.version
        ) else { return }
        do {
            try preferences?.add(rule)
            ignoredSet = preferences?.rules ?? ignoredSet
            saveMessage = nil
        } catch {
            // 持久化失败：不落本地规则，明示原因，仍保留原提醒。
            saveMessage = error.localizedDescription
        }
    }

    /// 撤销当前命中的那一条精确规则；不影响其他 Bundle ID 或版本。
    private func revokeIgnore() {
        guard !preview, !busy, let current = local,
              let rule = ignoredRule,
              rule.bundleID == current.bundleID else { return }
        do {
            try preferences?.remove(rule)
            ignoredSet = preferences?.rules ?? AppStoreUpdateIgnoreSet()
            saveMessage = nil
        } catch {
            // 持久化失败：保持现有规则不变，明示原因。
            saveMessage = error.localizedDescription
        }
    }

    private func stop() {
        generation = UUID()
        job?.cancel()
        job = nil
        busy = false
    }
}

// MARK: - 离屏预览确定性样例（仅 preview == true 使用）

extension AppStoreUpdatePage {
    internal static var sampleLocal: LocalMASApp {
        LocalMASApp(
            bundlePath: "/Applications/预览样例编辑器.app",
            bundleID: "dev.example.preview.editor",
            marketingVersion: "1.8.2",
            masReceiptPresent: true
        )
    }

    /// 离屏预览用的样例忽略规则，与 `.result` 样例远端版本精确对应；不写入任何偏好。
    internal static var sampleIgnoreRule: AppStoreUpdateIgnoreRule? {
        AppStoreUpdateIgnoreRule(
            bundleID: sampleLocal.bundleID,
            channel: .macAppStoreCN,
            remoteVersion: "2.4.0"
        )
    }

    internal static func sampleRemote(version: String, minimumOS: String?) -> AppStoreRemoteEntry {
        AppStoreRemoteEntry(
            bundleID: sampleLocal.bundleID,
            version: version,
            name: "预览样例编辑器",
            seller: "示例开发者",
            minimumOSVersion: minimumOS
        )
    }
}
