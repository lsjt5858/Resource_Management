import AppKit
import ResourceCore
import SwiftUI
import UniformTypeIdentifiers

@main struct ResourceManagementApp: App {
    @NSApplicationDelegateAdaptor(ResourceManagementAppDelegate.self) private var appDelegate
    @StateObject private var exclusionPreferences = CandidateExclusionPreferences()
    @StateObject private var preferences = AppControlPreferencesController.shared
    private let statusNotifications = StatusNoticePolling.shared.coordinator

    var body: some Scene {
        WindowGroup("资源管理", id: "resource-main") {
            Dashboard(exclusionPreferences: exclusionPreferences, statusNotifications: statusNotifications)
                .environment(\.locale, preferences.language.locale)
                .frame(minWidth: 820, minHeight: 530)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1200, height: 768)
        .commands {
            DashboardCommandsF077()
            AppBehaviorCommands()
        }
    }
}

private final class ResourceManagementAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let app = notification.object as? NSApplication else { return }

        // 通过 swift run 启动的可执行文件需要显式注册为普通应用，才会出现在 Dock。
        AppControlPreferencesController.shared.restoreDockOnLaunch()
        _ = MenuBarStatusController.shared
        PrivacyAlertController.shared.resumeNotificationsIfEnabled()
        StatusNoticePolling.shared.startIfNeeded()

        if let image = projectLogoImage() { app.applicationIconImage = image }
    }
}

@MainActor private func projectLogoImage() -> NSImage? {
    // The .app ships resources under Contents/Resources; swift run uses a sibling bundle.
    // Check both layouts without triggering Bundle.module's fatal error if the bundle is missing.
    let main = Bundle.main
    for directory in [main.resourceURL, main.bundleURL].compactMap({ $0 }) {
        let url = directory.appendingPathComponent("ResourceManagement_ResourceManagement.bundle")
        if let logo = Bundle(url: url)?.url(forResource: "ProjectLogo", withExtension: "png"),
           let image = NSImage(contentsOf: logo), image.isValid { return image }
    }
    return nil
}

struct DiskReportPresentation {
    var report: DiskReport? {
        didSet { invalidateReportActions() }
    }
    private(set) var reportRevision = UUID()
    private var comparison = DirectoryComparisonSession()
    var growth: DirectoryComparisonSession.Result? { comparison.result }

    init(report: DiskReport? = nil) { self.report = report }

    // Refresh and cancellation may leave the same report visible.
    mutating func invalidateReportActions() { reportRevision = UUID() }

    mutating func acceptScan(_ result: DiskReport, selectedPath: String) {
        comparison.accept(result, forSelectedPath: selectedPath, childLimit: 3)
        report = result
    }

    mutating func clearGrowth() { comparison.clear() }
}

#if F039_DESKTOP_VERIFY
/// Observe the installed view and exercise its actual button callbacks offscreen.
@MainActor final class DiskDashboardVerification {
    var onRender: ((DashboardDiskPage, String?) -> Void)?
}
#endif

/// Main window owned by the dashboard side. Navigation routes are declared in
/// `ResourceCore.DesktopPage`; auxiliary surfaces are hosted through
/// `AuxiliaryPage` provided by the counterpart module.
struct Dashboard: View {
#if F039_DESKTOP_VERIFY
    var diskVerification: DiskDashboardVerification? = nil
#endif
#if DEBUG
    // Observation only: drive the same post-picker action and page callbacks as
    // production, without opening a native picker or activating a window.
    var observeClean: ((CleanDashboardPage, @escaping (URL) -> Void) -> Void)? = nil
    var observeDisk: ((DashboardDiskPage, @escaping (URL) -> Void) -> Void)? = nil
    var observeDiskDistribution: (() -> Void)? = nil
    var observeDiskDistributionControl: ((@escaping () -> Void) -> Void)? = nil
    var observeAuxiliary: ((AuxiliaryPage) -> Void)? = nil
    var readOnlyCLIOverride: ReadOnlyCLI? = nil
    var observeExclusions: ((CandidateExclusionsView) -> Void)? = nil
    /// 离屏注入的命令发送边界；缺省走生产通用粘贴板发送方。
    var commandSenderOverride: (any DiskCommandSending)? = nil
#endif
    @ObservedObject var exclusionPreferences: CandidateExclusionPreferences
    private let statusNotifications: StatusNotificationCoordinatorF070?

    /// Offscreen / test injection. `preview == true` never launches a real
    /// machine read, file picker, host-data read or system prompt; any data
    /// shown is deterministic fixture data. A preview may mimic the normal
    /// appearance of a disabled button, but does not enable its action.
    let preview: Bool
    let previewDisk: DiskReport?
    let previewLargeFiles: Bool
    let previewShowDistribution: Bool
    let previewShowTreemap: Bool
    let previewHealthExpanded: Bool
    let previewSizeFilter: AppSizeFilter?
    let softwareScenario: SoftwarePreviewScenario
    let previewUpdateIgnored: Bool

    @State private var navigation: DashboardNavigation
    @State private var menuOpen: Bool
    @State private var menuFeedback: MenuActionFeedback?
    @StateObject private var mainMenuActions = MainMenuQuickActionController()
    @StateObject private var appControlPreferences = AppControlPreferencesController.shared
    @Environment(\.locale) private var interfaceLocale
    @Environment(\.openWindow) private var openWindow
    @FocusState private var navFocus: NavFocus?

    private enum NavFocus: Hashable { case more, tab(DesktopPage), panelClose }
    enum ReadInterruption: Equatable { case cancelled, failed }

    // Preserved read-only read state.
    @State private var snapshot: Snapshot?
    @State private var networkSamples: [NetworkTrendSeries.Sample] = []
    @State private var diskPresentation = DiskReportPresentation()
    @State private var diskSystemUsed: UInt64?
    @State private var diskUnavailable = false
    @State private var diskCancelled = false
    @State private var diskReadInProgress = false
    @State private var apps: [InstalledApp]?
    @StateObject private var updateChecks = AppStoreUpdateCheckModel()
    @State private var knownAppUpdates = AppListEvidence.Updates()
    @State private var appsDroppedRows: Int = 0
    @State private var appsPartialRows: Int = 0
    @State private var appsFailed: Bool = false
    @State private var appMetadata: [String: AppLocalMetadata] = [:]
    @State private var softwareCacheEvidence: CachedSoftwareInventory.Evidence?
    @State private var softwareRefreshing = false
    @State private var softwarePreloadTask: Task<Void, Never>?
    @State private var softwareEnrichmentTask: Task<Void, Never>?
    @State private var softwareSizeTask: Task<Void, Never>?
    @State private var directory: URL?
    @State private var diskRoot: URL?
    /// 显式点按后的机器概览口径；无 picked 目录，不复用目录容量与增长对比。
    @State private var diskOverview = false
    @State private var showingPicker = false
    @State private var selectingAIFolder = false
    @State private var cleanMode: CleanPlanetMode = .mac
    @State private var showProjectReview = false
    @State private var showAIReview = false
    @State private var showLocalCleanupReview = false
    @State private var showUninstallReview = false
    @StateObject private var macInventory = LocalCleanInventoryState()
    @StateObject private var aiInventory = LocalCleanInventoryState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var source = "全部来源"
    @State private var reverse = false
    @State private var ordering: AppOrdering = .name
    @State private var showLargeFiles = false
    @State private var candidateRoot: URL?
    @State private var candidates: CandidateReviewSession?
    @State private var candidateSnapshot = UUID()
    @State private var candidateScanRevision: UUID?
    @State private var showingExclusions = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var busy = false
    @State private var issue: String?
    @State private var cleanInterruption: ReadInterruption?
    @State private var appsCancelled = false
    @State private var statusInterruption: ReadInterruption?
    @State private var statusIssue: String?

    init(exclusionPreferences: CandidateExclusionPreferences,
         initialPage: DesktopPage = .clean,
         preview: Bool = false,
         previewDisk: DiskReport? = nil,
         previewLargeFiles: Bool = false,
         previewShowDistribution: Bool = false,
         previewShowTreemap: Bool = false,
         previewSizeFilter: AppSizeFilter? = nil,
         softwareScenario: SoftwarePreviewScenario = .initial,
         previewUpdateIgnored: Bool = false,
         previewSnapshot: Snapshot? = nil,
         previewHealthExpanded: Bool = false,
         statusNotifications: StatusNotificationCoordinatorF070? = nil,
         optimizeFlow: OptimizeFlow? = nil) {
        _optimizeFlow = StateObject(wrappedValue: optimizeFlow ?? OptimizeFlow())
        self.statusNotifications = preview ? nil : statusNotifications
        self.previewHealthExpanded = preview && previewHealthExpanded
        self.previewUpdateIgnored = preview && previewUpdateIgnored
        self.previewSizeFilter = preview ? previewSizeFilter : nil
        self.previewShowDistribution = preview && previewShowDistribution
        self.previewShowTreemap = preview && previewShowTreemap
        self.softwareScenario = preview ? softwareScenario : .initial
        self.exclusionPreferences = exclusionPreferences
        self.preview = preview
        self.previewDisk = previewDisk
        self.previewLargeFiles = previewLargeFiles
        // `.mainMenu` is the open-menu state over the clean background, not a
        // standalone body route.
        _navigation = State(initialValue: DashboardNavigation(initialPage == .ai ? .clean : initialPage))
        _cleanMode = State(initialValue: initialPage == .ai ? .ai : .mac)
        _menuOpen = State(initialValue: initialPage == .mainMenu)
        _showLargeFiles = State(initialValue: previewLargeFiles)
        if preview {
            _snapshot = State(initialValue: (previewSnapshot ?? PreviewSample.snapshot()))
            let previewApps: [InstalledApp]?
            switch softwareScenario {
            case .initial, .failure: previewApps = nil
            case .result: previewApps = PreviewSample.applications(includeUnknownCapacity: previewSizeFilter != nil)
            case .empty: previewApps = []
            }
            _apps = State(initialValue: previewApps)
            _appsFailed = State(initialValue: softwareScenario == .failure)
            _diskPresentation = State(initialValue: DiskReportPresentation(report: previewDisk))
        } else if let cached = SoftwareInventoryCache.load() {
            let visible = AppInventoryVisibility.filterOnDisk(cached.apps())
            let allowed = Set(visible.map(\.path))
            let usable = !visible.isEmpty || cached.rows.isEmpty
            _apps = State(initialValue: usable ? visible : nil)
            _appsDroppedRows = State(initialValue: usable ? cached.droppedRows : 0)
            _appsPartialRows = State(initialValue: usable ? cached.partialRows : 0)
            _appMetadata = State(initialValue: visible.isEmpty ? [:] : cached.metadata().filter { allowed.contains($0.key) })
            _softwareCacheEvidence = State(initialValue: cached.evidence)
        }
    }

    @StateObject private var optimizeFlow: OptimizeFlow
    private var visible: DesktopPage { navigation.primaryRoute }
    private var hasModal: Bool { showingPicker || showingExclusions }

    var body: some View {
        ZStack(alignment: .topLeading) {
            DashboardTheme.background(navigation.panel ?? visible).ignoresSafeArea()
            if navigation.panel == nil, visible == .clean, cleanMode == .ai, !showProjectReview {
                DashboardTheme.background(.ai).ignoresSafeArea().transition(.opacity)
            }

            VStack(spacing: 0) {
                if !(navigation.panel == nil && !menuOpen && ((visible == .clean && !showProjectReview && currentInventory.showingResult && currentInventory.items != nil) || (visible == .optimize && optimizeFlow.coversNavigation))) { topBar }
                ZStack {
                    VStack(spacing: 0) {
                        chrome
                        content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .environment(\.dashboardDecorationVisible, navigation.panel == nil)
                    .opacity(navigation.panel == nil ? 1 : 0)
                    .allowsHitTesting(navigation.panel == nil && !menuOpen)
                    .disabled(navigation.panel != nil || menuOpen)
                    .accessibilityHidden(navigation.panel != nil || menuOpen)
                    if let panel = navigation.panel { panelBody(panel) }
                    if menuOpen {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { closeMenu() }
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .background { if !preview { DashboardWindowBinding(openNew: { openWindow(id: "resource-main") },
            showPanel: { navigate(.menuPanel) }) } }
        .onChange(of: appControlPreferences.showsAIEntry) { _, enabled in
            if !enabled { aiInventory.stop(); showAIReview = false; setCleanMode(.mac) }
        }
        .preferredColorScheme(.dark)
        .defaultFocus($navFocus, .tab(visible.primary))
        .focusedSceneValue(\.dashboardNavigate, preview || hasModal ? nil : navigateFromKeyboard)
        .focusedSceneValue(\.dashboardRefresh, canUseKeyboardRefresh ? refreshFromKeyboard : nil)
        .sheet(isPresented: $showingExclusions, content: exclusionsPage)
        .overlay(alignment: .top) {
            if let feedback = menuFeedback {
                MenuActionToast(feedback: feedback, onRoute: { route in
                    withAnimation(.easeOut(duration: 0.15)) { menuFeedback = nil }
                    navigate(route)
                }, onDismiss: {
                    withAnimation(.easeOut(duration: 0.15)) { menuFeedback = nil }
                })
                .padding(.top, 58)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: menuFeedback?.id)
        .task(id: menuFeedback?.id) {
            guard menuFeedback != nil else { return }
            do { try await Task.sleep(for: .seconds(3.4)) } catch { return }
            withAnimation(.easeOut(duration: 0.2)) { menuFeedback = nil }
        }
        .task {
            guard !preview, navigation.panel == nil else { return }
            startCachedSoftwareEnrichmentIfNeeded()
            startSoftwarePreloadIfNeeded()
            if visible == .apps, apps == nil, !busy, !appsFailed, !appsCancelled { refresh() }
            if snapshot == nil, visible == .status { refresh() }
        }
        .onReceive(exclusionPreferences.$rules, perform: exclusionsChanged)
        .onReceive(NotificationCenter.default.publisher(for: .moleOpenMenuPanel)) { _ in
            guard !preview else { return }
            navigate(.menuPanel)
        }
        .onDisappear { candidates?.resetSelection(); stop(); macInventory.stop(); aiInventory.stop() }
        .fileImporter(isPresented: $showingPicker, allowedContentTypes: [.folder]) { result in
            defer { selectingAIFolder = false }
            switch result {
            case .success(let url):
                applyPickedFolder(url)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { issue = error.localizedDescription }
            }
        }
    }

    private var chrome: some View {
        HStack(spacing: 12) {
            if let issue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .accessibilityLabel(issue)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 4)
    }

    // MARK: - Top navigation

    private var topBar: some View {
        navCluster
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) { localBadge }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 7)
            .zIndex(1)
    }

    private var navCluster: some View {
        HStack(spacing: 0) {
            logoButton.padding(.trailing, 10)
            ForEach(DesktopPage.primaryTabs, id: \.self) { tab in primaryTab(tab) }
        }
        .padding(4)
        .background(DashboardTheme.surface, in: Capsule())
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(DashboardTheme.line).allowsHitTesting(false) }
        .overlay(alignment: .topLeading) {
            if menuOpen {
                MainMenuDropdown(navigate: { page in
                    closeMenu()
                    navigate(page)
                }, onQuickAction: { action in
                    closeMenu()
                    guard !preview else { return }
                    let outcome = mainMenuActions.perform(action)
                    if case .completed = outcome { issue = nil }
                    withAnimation(.easeOut(duration: 0.18)) {
                        menuFeedback = MenuActionFeedback(action: action, outcome: outcome)
                    }
                }, onDismiss: closeMenu, preview: preview)
                    .fixedSize()
                    .offset(x: -4, y: 50)
            }
        }
    }

    private var logoButton: some View {
        Button {
            if menuOpen { closeMenu() } else { menuOpen = true }
        } label: {
            Group {
                if let image = projectLogoImage() {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "circle.fill")
                }
            }
            .frame(width: 30, height: 30)
            .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($navFocus, equals: .more)
        .onKeyPress(.escape) {
            guard menuOpen else { return .ignored }
            closeMenu()
            return .handled
        }
        .accessibilityIdentifier("menu.toggle")
        .accessibilityLabel("更多")
        .accessibilityValue(menuOpen ? "已展开" : "已收起")
    }

    private func primaryTab(_ tab: DesktopPage) -> some View {
        let active = visible.primary == tab
        return Button {
            navigate(tab)
            navFocus = .tab(tab)
        } label: {
            InterfaceText(tab.title)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 69, height: 35)
                .background(active ? Color.white.opacity(0.98) : Color.clear, in: Capsule())
                .foregroundStyle(active ? Color.black : Color.white.opacity(0.65))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable()
        // The active route is the sole visual highlight; focus still drives keyboard navigation.
        .focusEffectDisabled()
        .focused($navFocus, equals: .tab(tab))
        .onKeyPress(.leftArrow) { moveTab(by: -1) }
        .onKeyPress(.rightArrow) { moveTab(by: 1) }
        .help("聚焦标签后，用左右方向键切换")
        .accessibilityIdentifier("route.\(tab.rawValue)")
        .accessibilityLabel(InterfaceCopy.text(tab.title, locale: interfaceLocale))
        .accessibilityHint(DashboardKeyboardF077.accessibilityHint(for: tab))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Local build marker; does not imply that confirmed maintenance actions are read-only.
    private var localBadge: some View {
        let version = DesktopVersion.display()
        return HStack(spacing: 6) {
            Circle().fill(DashboardTheme.mint).frame(width: 6, height: 6)
            Text("本地版 · \(version)").font(.system(size: 11, weight: .medium)).monospacedDigit()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(DashboardTheme.mint.opacity(0.10), in: Capsule())
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(DashboardTheme.mint.opacity(0.24)).allowsHitTesting(false) }
        .foregroundStyle(.white.opacity(0.77))
        .accessibilityIdentifier("build.readonly")
        .accessibilityLabel("本地版 \(version)：无激活或购买入口")
    }

    // MARK: - Content routing

    @ViewBuilder private var content: some View {
        switch visible {
        case .clean:
            let projectPage = cleanPage
            if showLocalCleanupReview {
                VStack(spacing: 0) {
                    HStack {
                        Button("返回清理首页") { showLocalCleanupReview = false }
                            .accessibilityIdentifier("clean.localCleanupReview.back")
                        Spacer()
                    }.padding(.horizontal, 24).padding(.top, 12)
                    LocalCleanupReviewPage(preview: preview)
                }
            } else if showAIReview {
                VStack(spacing: 0) {
                    HStack {
                        Button("返回清理首页") { showAIReview = false }
                            .accessibilityIdentifier("clean.aiReview.back")
                        Spacer()
                    }.padding(.horizontal, 24).padding(.top, 12)
                    AIReviewPage(preview: preview)
                }
            } else if showProjectReview {
                VStack(spacing: 0) {
                    HStack {
                        Button("返回清理首页") { if busy { stop() }; showProjectReview = false }
                        Spacer()
                    }.padding(.horizontal, 24)
                    projectPage
                }
            } else {
                localCleanPage
            }
        case .apps, .updates, .startup:
            if showUninstallReview && visible == .apps {
                VStack(spacing: 0) {
                    HStack {
                        Button("返回软件") { showUninstallReview = false }
                            .accessibilityIdentifier("apps.uninstallReview.back")
                        Spacer()
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    UninstallReviewPage(preview: preview, apps: apps ?? [])
                }
            } else {
                appsPage
            }
        case .optimize:
            OptimizeCommandPage(preview: preview, flow: optimizeFlow)
        case .disk:
            diskPage
        case .status:
            statusPage
        default:
            PlaceholderDashboardPage(page: visible, preview: preview)
        }
    }

    private func panelBody(_ route: DesktopPage) -> some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(action: closePanel) {
                    Label("关闭\(route.title)", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .focusable()
                .focused($navFocus, equals: .panelClose)
                .accessibilityIdentifier("panel.close")
            }
            .padding(.horizontal, 24)
            .padding(.top, 4)
            auxiliaryPage(route)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(!menuOpen)
        .disabled(menuOpen)
        .accessibilityHidden(menuOpen)
        .onExitCommand { if !hasModal && !menuOpen { closePanel() } }
    }

    private func auxiliaryPage(_ route: DesktopPage) -> some View {
        let page = AuxiliaryPage(page: route, snapshot: snapshot, navigate: navigate, preview: preview,
                                 statusNotifications: statusNotifications, openExclusions: openExclusions,
                                 interruption: statusInterruption, onOpenStatus: { navigate(.status) },
                                 networkSamples: networkSamples)
#if DEBUG
        observeAuxiliary?(page)
#endif
        return page
    }

    private func applyPickedFolder(_ url: URL) {
        if visible == .clean, selectingAIFolder {
            startInventory(aiInventory, scope: .selectedAI, at: url)
        } else if visible == .clean {
            showProjectReview = true
            candidateRoot = url
            refresh()
        } else if visible == .disk { showLargeFiles = false; pickRoot(url) }
    }

    private var currentInventory: LocalCleanInventoryState { cleanMode == .mac ? macInventory : aiInventory }
    private var cleanScope: AIDataInventory.Scope { cleanMode == .mac ? .mac : .ai }
    private var inventoryBusy: Bool { macInventory.busy || aiInventory.busy }

    private func startInventory(_ inventory: LocalCleanInventoryState, scope: AIDataInventory.Scope, at root: URL) {
        guard !preview, !busy, !inventoryBusy, let rules = exclusionPreferences.reloadRules() else { return }
        inventory.start(root: root, scope: scope, rules: rules)
    }

    private func setCleanMode(_ mode: CleanPlanetMode) {
        guard !inventoryBusy else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.55)) { cleanMode = mode }
    }

    @ViewBuilder private var localCleanPage: some View {
        let inventory = currentInventory
        if inventory.busy {
            LocalScanActivityView(mode: cleanMode, progress: inventory.progress, cancel: inventory.stop)
        } else if inventory.showingResult, let items = inventory.items {
            LocalScanReviewPage(items: items, mode: cleanMode, close: { inventory.showingResult = false }, rescan: {
                if let root = inventory.root, let scope = inventory.scope { startInventory(inventory, scope: scope, at: root) }
            }, canRescan: !preview && !busy && !inventoryBusy && exclusionPreferences.rules != nil,
            pathAction: inventory.pathHandler(currentRules: exclusionPreferences.reloadRules, copy: { path in
                let board = NSPasteboard.general; board.clearContents(); return board.setString(path, forType: .string)
            }, reveal: { NSWorkspace.shared.activateFileViewerSelecting([$0]) }))
        } else {
            CleanOrbitView(mode: cleanMode, showsAIEntry: preview || appControlPreferences.showsAIEntry, canSwitch: !inventoryBusy, switchMode: { setCleanMode(cleanMode.other) }) {
                Button(InterfaceCopy.text(cleanMode.action, locale: interfaceLocale)) {
                    startInventory(inventory, scope: cleanScope, at: FileManager.default.homeDirectoryForCurrentUser)
                }
                .buttonStyle(DashboardHeroButtonStyle(sampleAppearance: preview))
                .accessibilityIdentifier("clean.local.scan")
                .disabled(preview || busy || inventoryBusy || exclusionPreferences.rules == nil)
            } extras: {
                VStack(spacing: 10) {
                    if !preview, exclusionPreferences.rules == nil {
                        Button("排除规则不可用，重试读取") { _ = exclusionPreferences.reloadRules() }
                            .buttonStyle(.link)
                    } else if let message = inventory.message {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var cleanPage: some View {
        let page = CleanDashboardPage(
            preview: preview,
            busy: busy,
            candidateRoot: candidateRoot,
            candidates: candidates,
            candidateSnapshot: candidateSnapshot,
            rulesAvailable: exclusionPreferences.rules != nil,
            onChooseProject: { showingPicker = true },
            onRefresh: refresh,
            onStop: stop,
            onOpenExclusions: openExclusions,
            onRetryRules: { _ = exclusionPreferences.reloadRules() },
            onExcludePath: { path in editExclusions { try $0.addPath(path) } },
            onExcludeCategory: { category in editExclusions { $0.setCategory(category, excluded: true) } },
            onOpenAI: appControlPreferences.showsAIEntry ? { navigate(.ai) } : nil,
            interruption: cleanInterruption
        )
#if DEBUG
        observeClean?(page, applyPickedFolder)
#endif
        return page
    }

    private func openExclusions() {
        guard !preview, !hasModal else { return }
        showingExclusions = true
    }

    private func exclusionsPage() -> CandidateExclusionsView {
        let page = CandidateExclusionsView(preferences: exclusionPreferences,
                                           onClose: { showingExclusions = false })
#if DEBUG
        observeExclusions?(page)
#endif
        return page
    }

    private var appsPage: some View {
        AppsDashboardPage(
            active: visible,
            preview: preview,
            scenario: softwareScenario,
            apps: apps,
            droppedRows: appsDroppedRows,
            partialRows: appsPartialRows,
            loadFailed: appsFailed,
            busy: busy,
            onRefresh: refresh,
            navigate: navigate,
            onOpenUninstallReview: { showUninstallReview = true },
            search: $search,
            source: $source,
            reverse: $reverse,
            ordering: $ordering,
            previewSizeFilter: previewSizeFilter,
            previewUpdateIgnored: previewUpdateIgnored,
            knownUpdates: $knownAppUpdates,
            updateChecks: updateChecks,
            cancelled: appsCancelled,
            onStop: stop,
            appMetadata: appMetadata,
            backgroundRefreshing: softwareRefreshing
        )
    }

    private var diskCommandSender: (any DiskCommandSending)? {
        guard !preview else { return nil }
#if DEBUG
        if let sender = commandSenderOverride { return sender }
#endif
        return DiskCommandPasteboardSender(pasteboard: .general)
    }

    private var diskPage: some View {
        var page = DashboardDiskPage(
            preview: preview,
            busy: busy,
            report: diskPresentation.report,
            directory: directory,
            onChooseDirectory: { showingPicker = true },
            onRefresh: refresh,
            onStop: stop,
            onPick: { url in
                // 概览下钻产生的无边界选中目录，作为新的面包屑根锚定；目录点按不在这里
                // 隐式切回概览（概览只走显式 `onOpenOverview`），也不对 `/` 发起正式根扫描。
                if diskRoot == nil { pickRoot(url) } else { pick(url) }
            },
            onReveal: reveal,
            showLargeFiles: $showLargeFiles,
            previewShowDistribution: previewShowDistribution,
            previewShowTreemap: previewShowTreemap,
            currentReportRevision: { visible == .disk ? diskPresentation.reportRevision : nil },
            rootDirectory: diskRoot,
            isOverview: diskOverview,
            onOpenOverview: { showOverview() },
            onReviewCleanable: { parent in
                discardCandidates()
                candidateRoot = parent
                showProjectReview = true
                navigate(.clean)
            },
            onOpenCleanReview: { showProjectReview = true; navigate(.clean) },
            commandSender: diskCommandSender
        ).withCapacityEvidence(systemUsed: diskSystemUsed, unavailable: diskUnavailable, cancelled: diskCancelled)
            .withGrowth(diskPresentation.growth)
        page.onBackToStart = resetAnalysis
#if DEBUG
        page.didShowDistributionForVerification = observeDiskDistribution
        page.distributionControlForVerification = observeDiskDistributionControl
        observeDisk?(page, applyPickedFolder)
#endif
#if F039_DESKTOP_VERIFY
        diskVerification?.onRender?(page, issue)
#endif
        return page
    }

    private var statusPage: some View {
        StatusDashboardPage(
            preview: preview,
            busy: busy,
            snapshot: snapshot,
            onRefresh: refresh,
            onStop: stop,
            previewHealthExpanded: previewHealthExpanded,
            onDiagnostics: { navigate(.diagnostics) }, interruption: statusInterruption, readError: statusIssue,
            autoRefresh: !preview
        )
    }

    // MARK: - Read-only actions (preserved)

    private func reveal(_ path: String, report: DiskReport) {
        guard let url = report.revealURL(for: path) else {
            issue = "项目已移动、不可访问，或不在当前扫描目录内。请刷新后重试。"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func exclusionsChanged(_ rules: CandidateExclusions?) {
        macInventory.updateRules(rules)
        aiInventory.updateRules(rules)
        if let candidateScanRevision, candidateScanRevision != exclusionPreferences.revision {
            stop()
            if visible == .clean, rules != nil {
                issue = "排除规则已更改，已停止扫描。请刷新后重新扫描。"
            }
        }
        guard let rules else { discardCandidates(); return }
        do { try candidates?.applyExclusions(rules) }
        catch {
            discardCandidates()
            if visible == .clean { issue = "无法更新当前审查结果。请刷新后重新扫描。" }
        }
    }

    private func editExclusions(_ edit: (inout CandidateExclusions) throws -> Void) {
        issue = nil
        do { try exclusionPreferences.update(edit) }
        catch { issue = error.localizedDescription }
    }

    /// 新选目录：重置面包屑根边界。下钻与面包屑上溯走 `pick`，保留根边界。
    private func pickRoot(_ url: URL) {
        diskRoot = url.standardizedFileURL
        pick(url)
    }

    private func pick(_ url: URL) {
        diskPresentation.clearGrowth()
        diskPresentation.report = nil
        diskSystemUsed = nil
        diskUnavailable = false
        diskCancelled = false
        directory = url
        diskOverview = false
        refresh()
    }

    /// 概览入口只能由用户显式点按触发；进入后清空目录边界与增长对比，
    /// 上一次所选根目录的面包屑边界不得泄漏到概览。
    private func resetAnalysis() {
        stop()
        issue = nil
        diskPresentation.clearGrowth()
        diskPresentation.report = nil
        diskSystemUsed = nil
        diskUnavailable = false
        diskCancelled = false
        directory = nil
        diskRoot = nil
        diskOverview = false
        showLargeFiles = false
    }

    private func showOverview() {
        diskPresentation.clearGrowth()
        diskPresentation.report = nil
        diskSystemUsed = nil
        diskUnavailable = false
        diskCancelled = false
        directory = nil
        diskRoot = nil
        diskOverview = true
        refresh()
    }

    @State private var readingPage: DesktopPage?

    private func stop() {
        switch readingPage {
        case .clean: cleanInterruption = .cancelled
        case .apps: appsCancelled = true
        case .status: statusInterruption = .cancelled
        default: break
        }
        if readingPage == .apps || visible == .apps {
            softwarePreloadTask?.cancel()
            softwarePreloadTask = nil
            softwareRefreshing = false
            softwareEnrichmentTask?.cancel()
            softwareEnrichmentTask = nil
            softwareSizeTask?.cancel()
            softwareSizeTask = nil
        }
        readingPage = nil
        if diskReadInProgress {
            diskCancelled = true
            diskReadInProgress = false
            diskPresentation.clearGrowth()
        }
        generation = UUID()
        if diskPresentation.report != nil {
            diskPresentation.invalidateReportActions()
        }
        job?.cancel()
        job = nil
        candidateScanRevision = nil
        busy = false
    }

    private func discardCandidates() {
        candidates?.resetSelection()
        candidates = nil
    }

    private func refresh() {
        guard !preview else { return }
        stop(); issue = nil
        let page: DesktopPage = visible == .updates ? .apps : visible
        let url = directory, project = candidateRoot, ticket = generation
        guard page == .status || page == .apps || (page == .disk && (url != nil || diskOverview)) || (page == .clean && project != nil) else { return }
        let scanRules: CandidateExclusions?
        if page == .clean {
            discardCandidates()
            guard let rules = exclusionPreferences.reloadRules() else { return }
            scanRules = rules
        } else {
            scanRules = nil
        }
        let scanRevision = exclusionPreferences.revision
        candidateScanRevision = scanRules == nil ? nil : scanRevision
        if page == .clean { cleanInterruption = nil }
        if page == .apps { appsFailed = false; appsCancelled = false }
        if page == .status { statusInterruption = nil; statusIssue = nil }
        if page == .disk {
            diskReadInProgress = true
            diskCancelled = false
            diskUnavailable = false
            diskSystemUsed = nil
        }
        busy = true
        readingPage = page
        job = Task {
            defer {
                if generation == ticket {
                    busy = false
                    readingPage = nil
                    diskReadInProgress = false
                    job = nil
                    candidateScanRevision = nil
                }
            }
            do {
                if page == .clean, let project, let scanRules {
                    try Task.checkCancellation()
                    let hasScope = project.startAccessingSecurityScopedResource()
                    defer { if hasScope { project.stopAccessingSecurityScopedResource() } }
                    let result = try await CandidateScan.scan(project, excluding: scanRules)
                    guard generation == ticket else { return }
                    guard exclusionPreferences.revision == scanRevision else {
                        issue = "扫描期间排除规则已更改。请刷新后重新扫描。"
                        return
                    }
                    candidates = CandidateReviewSession(report: result, exclusions: scanRules)
                    candidateSnapshot = UUID()
                    return
                }
                if page == .disk, let url {
                    let systemUsed = await DiskCapacityF039.readInBackground(at: url)
                    try Task.checkCancellation()
                    guard generation == ticket else { return }
                    diskSystemUsed = systemUsed
                }
                switch page {
                case .status:
                    let result = try await locateReadOnlyCLI().status()
                    guard generation == ticket else { return }
                    snapshot = result
                    networkSamples.append(.from(result.networkDetail))
                    if networkSamples.count > NetworkTrendSeries.limit { networkSamples.removeFirst() }
                    await statusNotifications?.consume(result)
                case .disk:
                    let cli = try locateReadOnlyCLI()
                    if let url {
                        let selectedPath = try ReadOnlyCLI.selectedDirectoryPath(url)
                        let result = try await cli.analyze(url)
                        if generation == ticket {
                            diskPresentation.acceptScan(result, selectedPath: selectedPath)
                            diskUnavailable = false
                        }
                    } else if diskOverview {
                        let result = try await cli.overview()
                        if generation == ticket {
                            diskPresentation.acceptScan(result, selectedPath: "/")
                            diskUnavailable = false
                        }
                    }
                case .apps:
                    let scan = await Task.detached(priority: .utility) {
                        NativeAppInventory.scan(previous: SoftwareInventoryCache.load())
                    }.value
                    try Task.checkCancellation()
                    if generation == ticket { applyNativeSoftwareScan(scan) }
                default: break
                }
            } catch is CancellationError {}
            catch {
                if generation == ticket {
                    if page == .status {
                        statusInterruption = .failed
                        statusIssue = error.localizedDescription
                    } else { issue = error.localizedDescription }
                    if page == .clean { cleanInterruption = .failed }
                    if page == .disk {
                        diskUnavailable = true
                        diskPresentation.clearGrowth()
                    }
                    if page == .apps { appsFailed = true }
                }
            }
        }
    }

    private func locateReadOnlyCLI() throws -> ReadOnlyCLI {
#if DEBUG
        try readOnlyCLIOverride ?? ReadOnlyCLI.locate()
#else
        try ReadOnlyCLI.locate()
#endif
    }

    private func applyNativeSoftwareScan(_ scan: NativeAppInventory.ScanResult) {
        let filtered = AppInventoryVisibility.filterOnDisk(scan.apps)
        let allowed = Set(filtered.map(\.path))
        apps = filtered
        appsDroppedRows = 0
        appsPartialRows = 0
        appsFailed = false
        appMetadata = scan.metadata.filter { allowed.contains($0.key) }
        softwareCacheEvidence = scan.evidence
        if !appSources.contains(source) { source = "全部来源" }
        persistSoftwareCache(apps: filtered, metadata: appMetadata,
                             droppedRows: 0, partialRows: 0, evidence: scan.evidence)
        startSoftwareEnrichment(filtered, droppedRows: 0, partialRows: 0)
    }

    private func startCachedSoftwareEnrichmentIfNeeded() {
        guard softwareEnrichmentTask == nil, softwareSizeTask == nil,
              let current = apps, !current.isEmpty else { return }
        startSoftwareEnrichment(current, droppedRows: appsDroppedRows, partialRows: appsPartialRows)
    }

    /// 后台完成精确 helper 过滤，随后补齐未知容量；不阻塞旧清单首屏。
    private func startSoftwareEnrichment(_ list: [InstalledApp], droppedRows: Int, partialRows: Int) {
        softwareEnrichmentTask?.cancel()
        softwareSizeTask?.cancel()
        softwareSizeTask = nil
        let expectedIDs = list.map(\.id)
        softwareEnrichmentTask = Task { @MainActor in
            defer { if !Task.isCancelled { softwareEnrichmentTask = nil } }
            let filtered = await Task.detached(priority: .utility) {
                AppInventoryVisibility.filterExactHelpers(list)
            }.value
            guard !Task.isCancelled, apps?.map(\.id) == expectedIDs else { return }
            let allowed = Set(filtered.map(\.path))
            let metadata = appMetadata.filter { allowed.contains($0.key) }
            apps = filtered
            appMetadata = metadata
            if !appSources.contains(source) { source = "全部来源" }
            persistSoftwareCache(apps: filtered, metadata: metadata,
                                 droppedRows: droppedRows, partialRows: partialRows,
                                 evidence: softwareCacheEvidence)
            startSoftwareSizeBackfill(for: filtered, droppedRows: droppedRows, partialRows: partialRows)
        }
    }

    /// 只补齐未知容量；结果回写列表与本地缓存，失败或超时保持未知。
    private func startSoftwareSizeBackfill(for list: [InstalledApp], droppedRows: Int, partialRows: Int) {
        softwareSizeTask?.cancel()
        softwareSizeTask = nil
        guard !preview, list.contains(where: AppSizeBackfill.needsSize) else { return }
        let expectedIDs = list.map(\.id)
        softwareSizeTask = Task { @MainActor in
            defer { if !Task.isCancelled { softwareSizeTask = nil } }
            let measured = await AppSizeBackfill.measureUnknownSizes(apps: list)
            guard !Task.isCancelled, apps?.map(\.id) == expectedIDs,
                  let current = apps, !measured.isEmpty else { return }
            let updated = current.map { app in
                guard AppSizeBackfill.needsSize(app), let size = measured[app.path] else { return app }
                return app.withSize(size)
            }
            guard updated != current else { return }
            apps = updated
            persistSoftwareCache(apps: updated, metadata: appMetadata,
                                 droppedRows: droppedRows, partialRows: partialRows,
                                 evidence: softwareCacheEvidence)
        }
    }

    private func persistSoftwareCache(apps: [InstalledApp], metadata: [String: AppLocalMetadata],
                                      droppedRows: Int, partialRows: Int,
                                      evidence: CachedSoftwareInventory.Evidence? = nil) {
        guard !preview else { return }
        _ = SoftwareInventoryCache.save(apps: apps, metadata: metadata,
                                        droppedRows: droppedRows, partialRows: partialRows,
                                        evidence: evidence ?? softwareCacheEvidence)
    }

    private func startSoftwarePreloadIfNeeded() {
        guard !preview, softwarePreloadTask == nil, !softwareRefreshing else { return }
        let cachedApps = apps
        let cachedMetadata = appMetadata
        let cachedEvidence = softwareCacheEvidence
        softwarePreloadTask = Task { @MainActor in
            defer { if !Task.isCancelled { softwarePreloadTask = nil } }
            if let cachedApps, !cachedApps.isEmpty {
                let valid = await Task.detached(priority: .utility) {
                    NativeAppInventory.isCacheValid(evidence: cachedEvidence, apps: cachedApps)
                }.value
                if valid || Task.isCancelled { return }
                // 缓存过期时先让旧清单完成首帧渲染，再在后台原地更新。
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            if visible == .apps, apps == nil, (busy || readingPage != nil) { return }
            softwareRefreshing = true
            defer { softwareRefreshing = false }
            let scan = await Task.detached(priority: .utility) {
                NativeAppInventory.scan(previous: SoftwareInventoryCache.load())
            }.value
            guard !Task.isCancelled else { return }
            applyNativeSoftwareScan(scan)
        }
    }

    private var appSources: [String] {
        ["全部来源"] + Set((apps ?? []).compactMap(\.source.text)).sorted()
    }

    private var canUseKeyboardRefresh: Bool {
        DashboardKeyboardF077.canRefresh(visible, preview: preview, busy: busy || hasModal || menuOpen || navigation.panel != nil,
                                        hasDisk: directory != nil || diskOverview, hasProject: showProjectReview && candidateRoot != nil)
    }

    private func refreshFromKeyboard() {
        if canUseKeyboardRefresh { refresh() }
    }

    private func navigateFromKeyboard(_ page: DesktopPage) {
        guard !preview, !hasModal else { return }
        navigate(page)
        navFocus = .tab(page)
    }

    private func moveTab(by offset: Int) -> KeyPress.Result {
        guard !preview, !hasModal, !menuOpen, navigation.panel == nil else { return .ignored }
        // AppKit can leave focus on the previous button after selection changes.
        // Advance from the visible page so repeated arrows never reuse a stale tab.
        guard let next = DashboardKeyboardF077.adjacent(to: visible, offset: offset) else { return .handled }
        navigateFromKeyboard(next)
        return .handled
    }

    private func closeMenu() {
        menuOpen = false
        navFocus = .more
    }

    private func closePanel() {
        guard !hasModal else { return }
        navigation.closePanel()
        navFocus = navigation.panel == nil ? .more : .panelClose
    }

    private func navigate(_ page: DesktopPage) {
        guard !hasModal else { return }
        if menuOpen { closeMenu() }
        showAIReview = false
        showLocalCleanupReview = false
        showUninstallReview = false
        if page == .ai {
            guard !inventoryBusy else { return }
            if navigation.panel != nil { closePanel() }
            if visible != .clean { navigate(.clean) }
            if showProjectReview && busy { stop() }
            showProjectReview = false
            setCleanMode(.ai)
            return
        }
        if DashboardNavigation.isPanel(page) {
            let wasSibling = DesktopPage.settingsTabs.contains(page) && navigation.panel.map(DesktopPage.settingsTabs.contains) == true
                || DesktopPage.networkTabs.contains(page) && navigation.panel.map(DesktopPage.networkTabs.contains) == true
            navigation.open(page)
            if !wasSibling { navFocus = .panelClose }
            return
        }
        let previous = visible
        navigation.open(page)
        guard previous != visible else {
            if page == .status, snapshot == nil, statusInterruption == nil, !busy { refresh() }
            return
        }
        stop(); issue = nil
        if previous == .clean { candidates?.resetSelection() }
        guard !preview else { return }
        if (visible == .apps && apps == nil && !appsCancelled && !appsFailed) ||
            (visible == .status && snapshot == nil && statusInterruption == nil) { refresh() }
        if visible == .updates && apps == nil { startSoftwarePreloadIfNeeded() }
    }
}
