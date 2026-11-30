// 菜单栏下拉面板：组合额度、活动统计和各供应商的独立卡片。
import AppKit
import CodexMeterShared
import SwiftUI

/// 云端活动图的统计口径，供下拉面板与 Codex 页面共同使用。
enum TokenActivityMode: String, CaseIterable, Identifiable {
    case daily
    case weekly
    case cumulative

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .daily:
            return "每日"
        case .weekly:
            return "每周"
        case .cumulative:
            return "累计"
        }
    }

    func buckets(from stats: CodexProfileStats) -> [CodexTokenUsageBucket] {
        switch self {
        case .daily:
            return stats.dailyUsageBuckets
        case .weekly:
            return stats.weeklyUsageBuckets
        case .cumulative:
            return stats.cumulativeDailyUsageBuckets
        }
    }
}

/// 定义分析卡片的三个官方统计口径，窗口长度与 Codex 分析页保持一致。
private enum CodexAnalyticsMode: String, CaseIterable, Identifiable {
    case packageUsage
    case productActivity
    case toolActivity

    var id: String { rawValue }

    var title: String {
        switch self {
        case .packageUsage: "套餐"
        case .productActivity: "轮次"
        case .toolActivity: "工具"
        }
    }

    /// 从完整分析快照中选择当前图表数据。
    func buckets(from snapshot: CodexAnalyticsSnapshot) -> [CodexAnalyticsDailyBucket] {
        switch self {
        case .packageUsage: snapshot.packageUsage
        case .productActivity: snapshot.productActivity
        case .toolActivity: snapshot.toolActivity
        }
    }
}

/// 定义本机热力图的聚合口径，三种模式共享同一份逐日本机数据。
enum LocalUsageHeatmapMode: String, CaseIterable, Identifiable {
    case daily
    case weekly
    case cumulative

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daily: "每日"
        case .weekly: "每周"
        case .cumulative: "累计"
        }
    }
}

/// 组合各供应商的下拉面板卡片；观察 Go 显示偏好，让隐藏与恢复立即更新面板布局。
struct MenuBarView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject var viewModel: UsageViewModel
    @ObservedObject var radarStore: CodexRadarStore
    @ObservedObject var updater: AppUpdater
    @ObservedObject private var providerSelection: PopoverProviderSelection
    @ObservedObject private var openCodeGoStore = OpenCodeGoStore.shared
    @ObservedObject private var powertoolsStore = AntigravityPowertoolsStore.shared
    let onSizeChange: ((CGSize) -> Void)?
    let onColorSchemeChange: ((ColorScheme) -> Void)?
    @State private var activityMode = TokenActivityMode.daily
    // 真实内容与布局测量副本共享期间和折叠状态，两份视图都不发起本地读取。
    @State private var powertoolsPeriod = PowertoolsUsagePeriod.today
    @State private var powertoolsDetailsExpanded = false
    @State private var lastScrollMeasurement: MenuBarScrollContentMeasurement?
    // 重建后首帧先使用安全的可滚动容器，避免未完成测量的长内容溢出弹窗。
    @State private var usesScrollableContent = true
    @State private var activePaceHelpText: String?
    @State private var popoverColorSchemeOverride: ColorScheme?
    @AppStorage(AppLanguagePreferenceKeys.selectedLanguage, store: MenuBarDisplaySettings.sharedDefaults) private var selectedLanguage = AppLanguage.system.rawValue
    private var formatter: UsageFormatter {
        UsageFormatter(language: currentAppLanguage())
    }
    private var settings: MenuBarDisplaySettings {
        MenuBarDisplaySettings(defaults: MenuBarDisplaySettings.sharedDefaults)
    }
    private var popoverSettings: PopoverDisplaySettings {
        PopoverDisplaySettings(defaults: MenuBarDisplaySettings.sharedDefaults)
    }
    private var geminiSettings: GeminiModelsSettings {
        GeminiModelsSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
    }
    private var appearanceSettings: SurfaceAppearanceSettings {
        SurfaceAppearanceSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
    }

    /// 返回弹窗当前实际使用的主题；临时选择优先，其次跟随设置和系统外观。
    private var effectivePopoverColorScheme: ColorScheme {
        popoverColorSchemeOverride ?? appearanceSettings.appearanceMode.colorScheme ?? systemColorScheme
    }

    /// 注入宿主持有的页选择，重建视图只重建布局，不重置打开期间仍合法的选择。
    init(
        viewModel: UsageViewModel,
        radarStore: CodexRadarStore,
        providerSelection: PopoverProviderSelection,
        updater: AppUpdater = .shared,
        onSizeChange: ((CGSize) -> Void)? = nil,
        onColorSchemeChange: ((ColorScheme) -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.radarStore = radarStore
        self.providerSelection = providerSelection
        self.updater = updater
        self.onSizeChange = onSizeChange
        self.onColorSchemeChange = onColorSchemeChange
    }

    var body: some View {
        themedBody
    }

    /// 将弹窗内容包在全局外观层中，确保设置页的明暗和透明度立即影响下拉框。
    @ViewBuilder private var themedBody: some View {
        let activeAppearance = appearanceSettings
        let activeColorScheme = effectivePopoverColorScheme
        let language = AppLanguage(rawValue: selectedLanguage) ?? .system
        contentBody
            .environment(\.locale, language.locale)
            .environment(\.colorScheme, activeColorScheme)
            .background(
                PopoverSurfaceBackground(
                    appearanceMode: activeColorScheme == .dark ? .dark : .light,
                    opacity: activeAppearance.cardOpacity,
                    glassStyle: activeAppearance.glassStyle
                )
            )
            .onReceive(NotificationCenter.default.publisher(for: .surfaceAppearanceSettingsDidChange)) { _ in
                popoverColorSchemeOverride = nil
            }
            .onChange(of: activeColorScheme, initial: true) { _, colorScheme in
                onColorSchemeChange?(colorScheme)
            }
    }

    /// 固定页签与底部操作不进入卷动区域；页切换只改变展示，不触发任何读取。
    private var contentBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if providerSelection.tabs.count > 1 {
                providerTabs
            }

            Divider()

            contentArea
                .onPreferenceChange(MenuBarScrollContentHeightPreferenceKey.self) { measurement in
                    if let measurement { updateMeasuredScrollContentHeight(measurement) }
                }
                .onChange(of: providerSelection.selected) { _, _ in
                    activePaceHelpText = nil
                }

            Divider()

            HStack {
                Button(action: refreshFromFooter) {
                    Label(
                        viewModel.isRefreshing && hasLocalAntigravitySources
                            ? antigravityText("刷新 Antigravity", "Refresh Antigravity")
                            : AppLocalization.string("刷新"),
                        systemImage: "arrow.clockwise"
                    )
                }
                .disabled(viewModel.isRefreshing && !hasLocalAntigravitySources)
                .help(viewModel.isRefreshing && hasLocalAntigravitySources
                    ? antigravityText("Codex 正在刷新；仍可独立刷新 Antigravity 额度与统计。", "Codex is refreshing; Antigravity quota and usage can still refresh independently.")
                    : AppLocalization.string("刷新"))

                Button {
                    SettingsWindowPresenter.shared.show()
                } label: {
                    Label(AppLocalization.string("设置"), systemImage: "gearshape")
                }

                Spacer()

                if updater.isUpdateAvailable {
                    Button {
                        updater.showAvailableUpdate()
                    } label: {
                        Label(AppLocalization.string("更新"), systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .help(updater.availableVersion.map {
                        AppLocalization.usesEnglish()
                            ? "Install CodexMeter \($0)"
                            : "安装 CodexMeter \($0)"
                    } ?? AppLocalization.string("安装 CodexMeter 新版本"))
                    .accessibilityLabel(AppLocalization.string("更新 CodexMeter"))
                }

                Spacer()

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Label(AppLocalization.string("退出"), systemImage: "power")
                }
            }
        }
        .padding(.horizontal, MenuBarPopoverLayout.horizontalPadding)
        .padding(.top, MenuBarPopoverLayout.topPadding)
        .padding(.bottom, MenuBarPopoverLayout.bottomPadding)
        .frame(width: MenuBarPopoverLayout.width, alignment: .topLeading)
        // 让 AppKit 宿主按真实内容高度收缩，避免较高的初始 popover 把内容向下居中。
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .topLeading) {
            if let activePaceHelpText {
                PaceMarkerHelpBubble(text: activePaceHelpText)
                    .frame(width: MenuBarPopoverLayout.contentWidth, alignment: .leading)
                    .offset(
                        x: MenuBarPopoverLayout.horizontalPadding,
                        y: MenuBarPopoverLayout.paceMarkerTooltipTopOffset
                    )
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: MenuBarSizePreferenceKey.self, value: proxy.size)
            }
        )
        .onPreferenceChange(MenuBarSizePreferenceKey.self) { size in
            guard size.width > 0, size.height > 0 else {
                return
            }
            // 延后到下一轮主线程再调整 AppKit popover，避免 SwiftUI 正在布局时重入布局。
            DispatchQueue.main.async {
                onSizeChange?(size)
            }
        }
    }

    /// 页头只显示当前供应商的身份和读数状态，不把 Codex 登录或刷新失败带到另外两页。
    private var header: some View {
        HStack(spacing: 8) {
            switch providerSelection.selected {
            case .codex:
                Image(systemName: viewModel.statusSymbolName)
                    .font(.headline)
                    .symbolRenderingMode(.hierarchical)
                Text("CodexMeter")
                    .font(.headline)
                Spacer()
                if viewModel.isRefreshing {
                    ProgressView().controlSize(.small)
                }
                if let snapshot = viewModel.snapshot {
                    MenuBarAccountSummary(snapshot: snapshot)
                }
            case .antigravity:
                providerHeaderBrand("Antigravity", imageName: "AntigravityIcon")
                Spacer(minLength: 4)
                if (geminiSettings.usesCLIStatusline && viewModel.isRefreshingCLIStatusline)
                    || (geminiSettings.isEnabled && powertoolsStore.isEnabled && powertoolsStore.isRefreshing) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(antigravityText("检查 Antigravity 本机数据", "Checking Antigravity local data"))
                }
                if viewModel.geminiErrorMessage != nil || (powertoolsStore.isEnabled && powertoolsStore.errorMessage != nil) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .accessibilityLabel(antigravityText("Antigravity 数据部分不可用", "Some Antigravity data is unavailable"))
                }
                if let snapshot = viewModel.geminiSnapshot, geminiSettings.accepts(snapshot.source) {
                    quotaAccountSummary(snapshot)
                }
            case .openCodeGo:
                providerHeaderBrand("OpenCode Go", imageName: "OpenCodeIcon")
                Spacer(minLength: 4)
                if openCodeGoStore.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(antigravityText("读取 OpenCode Go 额度", "Reading OpenCode Go quota"))
                }
                if openCodeGoStore.errorMessage != nil {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .accessibilityLabel(antigravityText("OpenCode Go 额度读取失败", "OpenCode Go quota read failed"))
                }
            }
            Button {
                popoverColorSchemeOverride = effectivePopoverColorScheme == .dark ? .light : .dark
            } label: {
                Image(systemName: effectivePopoverColorScheme == .dark ? "moon.fill" : "sun.max.fill")
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(AppLocalization.usesEnglish() ? "Toggle popover theme" : "切换下拉框主题")
            .accessibilityLabel(AppLocalization.usesEnglish() ? "Toggle popover theme" : "切换下拉框主题")
        }
    }

    /// 品牌图形沿用现有资源，不受其他供应商状态色或账号影响。
    private func providerHeaderBrand(_ title: String, imageName: String) -> some View {
        HStack(spacing: 6) {
            Image(imageName)
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .frame(width: 16, height: 16)
            Text(title)
                .font(.headline)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Antigravity 账号只来自当前接受的额度快照，并明确不是下方桌面记录的账号归属。
    private func quotaAccountSummary(_ snapshot: GeminiModelsSnapshot) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let email = snapshot.accountEmail, !email.isEmpty {
                Text(email).font(.callout.weight(.medium))
            }
            if let plan = snapshot.planName, !plan.isEmpty {
                Text("\(antigravityText("额度", "Quota")) · \(plan)")
                    .font(.caption.weight(.semibold))
            } else if snapshot.accountEmail?.isEmpty == false {
                Text(antigravityText("额度账号", "Quota account"))
                    .font(.caption2)
            }
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.72)
        .frame(maxWidth: 200, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }

    /// 使用宿主选择作为唯一绑定；Picker 控件不负责可见性判定、默认重选或刷新。
    private var providerTabs: some View {
        Picker(antigravityText("供应商", "Provider"), selection: Binding(
            get: { providerSelection.selected },
            set: { providerSelection.select($0) }
        )) {
            ForEach(providerSelection.tabs) { provider in
                Text(provider.title).tag(provider)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
        .accessibilityLabel(antigravityText("供应商", "Provider"))
    }

    /// 即使下拉隐藏 Antigravity 也不取消已启用的本机来源；只有本机能力存在时才解除 Codex 在途禁用。
    private var hasLocalAntigravitySources: Bool {
        geminiSettings.usesCLIStatusline || (geminiSettings.isEnabled && powertoolsStore.isEnabled)
    }

    /// 保留原有全局手动刷新；Powertools 与官方 CLI 主动额度刷新独立于 Codex 网络在途结果。
    private func refreshFromFooter() {
        if geminiSettings.isEnabled, powertoolsStore.isEnabled {
            Task { await powertoolsStore.refresh() }
        }
        if viewModel.isRefreshing {
            if geminiSettings.usesCLIStatusline {
                Task { await viewModel.refreshCLIStatuslineIfSelected(mode: .forceActive) }
            }
        } else {
            // 全局刷新已包含 CLI 主动刷新，不重复触发；Codex 在途时走上面的独立入口。
            Task { await viewModel.refresh() }
        }
    }

    /// 每个可见界面只有一个纯显示时钟，两个内容副本取相同时刻；Codex 和 Go 不增加定时器。
    @ViewBuilder private var contentArea: some View {
        if providerSelection.selected == .antigravity {
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                // 发布可能在两次时钟刻度间到达；取实际当前时间，不能把刚更新的 mtime 判作未来。
                providerContentArea(now: Date())
            }
        } else {
            providerContentArea(now: Date())
        }
    }

    /// 切换页时重建滚动身份，避免从上一个供应商长内容的底部开始浏览新页。
    private func providerContentArea(now: Date) -> some View {
        visibleContentArea(now: now)
            .id(providerSelection.selected)
            .background(alignment: .topLeading) {
                measuredScrollContent(now: now)
            }
    }

    /// 固定页签必须占原布局预算，避免最长滚动内容将底部操作栏挤出宿主。
    private var scrollableContentLimit: CGFloat {
        MenuBarPopoverLayout.maximumScrollableContentHeight - (providerSelection.tabs.count > 1 ? 30 : 0)
    }

    /// 当前内容的真实可视区域，无论有无滚动都取同一个供应商页面。
    @ViewBuilder private func visibleContentArea(now: Date) -> some View {
        let needsMeasurement = lastScrollMeasurement?.provider != providerSelection.selected
            || lastScrollMeasurement?.tabCount != providerSelection.tabs.count
        if needsMeasurement || usesScrollableContent {
            ScrollView(.vertical, showsIndicators: false) {
                scrollContent(now: now)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: scrollableContentLimit)
        } else {
            scrollContent(now: now)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// 使用不参与布局的隐藏副本测量真实内容高度，避免 ScrollView 视口高度反向污染测量值。
    private func measuredScrollContent(now: Date) -> some View {
        // 固定测量身份；即使用户切页导致之前的 GeometryReader 稍晚发布，也不能冒充新页高度。
        let provider = providerSelection.selected
        let tabCount = providerSelection.tabs.count
        return scrollContent(now: now)
            .frame(width: MenuBarPopoverLayout.contentWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: MenuBarScrollContentHeightPreferenceKey.self,
                        value: MenuBarScrollContentMeasurement(provider: provider, tabCount: tabCount, height: ceil(proxy.size.height))
                    )
                }
            )
    }

    /// 只接纳当前页与页签数量匹配的测量，带滞后切换滚动状态；新页首帧先使用安全滚动容器。
    private func updateMeasuredScrollContentHeight(_ measurement: MenuBarScrollContentMeasurement) {
        guard measurement.height > 0 else { return }
        DispatchQueue.main.async {
            guard providerSelection.selected == measurement.provider,
                  providerSelection.tabs.count == measurement.tabCount else { return }
            let hasPreviousMeasurement = lastScrollMeasurement?.provider == measurement.provider
                && lastScrollMeasurement?.tabCount == measurement.tabCount
            let maximumHeight = scrollableContentLimit
            let hysteresis = MenuBarPopoverLayout.scrollOverflowHysteresis
            // 进入滚动状态时不超出预算，只在离开滚动态保留滞后，给固定页签和操作栏留足空间。
            let shouldUseScrollableContent = hasPreviousMeasurement && usesScrollableContent
                ? measurement.height > maximumHeight - hysteresis
                : measurement.height > maximumHeight
            guard lastScrollMeasurement != measurement || usesScrollableContent != shouldUseScrollableContent else { return }

            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                lastScrollMeasurement = measurement
                usesScrollableContent = shouldUseScrollableContent
            }
        }
    }

    private func usageContent(_ snapshot: UsageSnapshot) -> some View {
        let activePopoverSettings = popoverSettings
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionTitle("额度与用量")
                Spacer()
                sourceBadge("额度", source: "云端", color: .blue)
            }

            QuotaSummaryGrid(
                snapshot: snapshot.rateLimits,
                formatter: formatter,
                settings: settings,
                showsPaceComparison: activePopoverSettings.showsPaceComparison,
                resetTimeDisplayStyle: activePopoverSettings.resetTimeDisplayStyle,
                onPaceMarkerHoverChange: updateActivePaceHelpText
            )

            if let credits = snapshot.rateLimits.credits, credits.hasCredits {
                CreditsBalanceSection(credits: credits)
            }

            if activePopoverSettings.showsResetCredits {
                ResetCreditsSection(
                    snapshot: snapshot.resetCredits,
                    isRefreshing: viewModel.isRefreshing,
                    formatter: formatter,
                    onRefresh: {
                        Task { await viewModel.refreshResetCredits() }
                    }
                )
            }

            CodexRadarSection(
                store: radarStore,
                settings: CodexRadarSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
            )

            if activePopoverSettings.showsAnyLocalSection, let localCodexUsage = viewModel.localCodexUsage {
                LocalCodexUsageSection(
                    snapshot: localCodexUsage,
                    formatter: formatter,
                    settings: activePopoverSettings,
                    freshness: viewModel.localCodexUsageFreshness
                )
            }

            if let profileStats = snapshot.profileStats, activePopoverSettings.showsAnyProfileSection {
                ProfileStatsSection(
                    stats: profileStats,
                    activityMode: $activityMode,
                    formatter: formatter,
                    popoverSettings: activePopoverSettings
                )
            }

            if activePopoverSettings.showsSyncDetails {
                SnapshotDetailsSection(snapshot: snapshot, formatter: formatter)
            }
        }
    }

    /// 生成不抢占主指标的来源标签，明确额度与消耗的不同口径。
    private func sourceBadge(_ metric: String, source: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text("\(AppLocalization.string(metric)) · \(AppLocalization.string(source))")
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(.secondary)
    }

    /// 只组合选择的供应商内容；额度在 Antigravity 页面最前，桌面统计不依赖额度快照。
    @ViewBuilder private func scrollContent(now: Date) -> some View {
        switch providerSelection.selected {
        case .antigravity:
            VStack(alignment: .leading, spacing: 6) {
                GeminiModelsSection(
                    geminiSettings: geminiSettings,
                    displaySettings: settings,
                    showsPaceComparison: popoverSettings.showsPaceComparison,
                    snapshot: viewModel.geminiSnapshot,
                    errorMessage: viewModel.geminiErrorMessage,
                    formatter: formatter,
                    resetTimeDisplayStyle: popoverSettings.resetTimeDisplayStyle,
                    onPaceMarkerHoverChange: updateActivePaceHelpText,
                    cliLastCheckedAt: viewModel.cliLastCheckedAt,
                    showsAccountSummary: false
                )
                AntigravityPowertoolsSection(
                    store: powertoolsStore,
                    period: $powertoolsPeriod,
                    detailsExpanded: $powertoolsDetailsExpanded,
                    compact: true,
                    now: now
                )
            }
        case .codex:
            codexContent
        case .openCodeGo:
            OpenCodeGoSection(
                store: openCodeGoStore,
                displaySettings: settings,
                popoverSettings: popoverSettings,
                onPaceMarkerHoverChange: updateActivePaceHelpText
            )
        }
    }

    /// Codex 独立页保留原额度、重置卡、雷达、本机成本、云端统计、同步详情及错误的全部原有条件。
    private var codexContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let snapshot = viewModel.snapshot {
                usageContent(snapshot)
            } else {
                ContentUnavailableView(AppLocalization.string("暂无用量数据"), systemImage: "clock")
                    .frame(width: 320)
                    .padding(.vertical, 24)
            }

            if viewModel.snapshot == nil {
                CodexRadarSection(
                    store: radarStore,
                    settings: CodexRadarSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
                )
                if popoverSettings.showsAnyLocalSection, let localCodexUsage = viewModel.localCodexUsage {
                    LocalCodexUsageSection(
                        snapshot: localCodexUsage,
                        formatter: formatter,
                        settings: popoverSettings,
                        freshness: viewModel.localCodexUsageFreshness
                    )
                }
            }

            if let errorMessage = viewModel.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 统一由弹窗根视图管理理论节奏线说明，避免局部 tooltip 改变卡片布局或内容高度测量。
    private func updateActivePaceHelpText(_ text: String?, _ isHovered: Bool) {
        withAnimation(.easeOut(duration: 0.08)) {
            if isHovered {
                activePaceHelpText = text
            } else if activePaceHelpText == text {
                activePaceHelpText = nil
            }
        }
    }

    private func tone(for window: RateLimitWindow?) -> UsageRemainingTone {
        UsageRemainingTone(remainingPercent: window?.remainingPercent)
    }
}

/// 下拉弹窗的全局背景层，按用户选择的外观和透明度绘制，不依赖 NSWindow 默认底色。
private struct PopoverSurfaceBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    let appearanceMode: SurfaceAppearanceMode
    let opacity: Double
    let glassStyle: SurfaceGlassStyle

    /// 新系统直接复用 NSPopover 自带的原生玻璃，避免与内容背景重复叠加。
    @ViewBuilder var body: some View {
        ZStack {
            if #unavailable(macOS 26.0) {
                if glassStyle == .clear {
                    Rectangle().fill(.ultraThinMaterial)
                } else {
                    Rectangle().fill(.regularMaterial)
                }
            }
            Rectangle().fill(
                effectiveColorScheme == .light
                    ? .white.opacity(normalizedOpacity)
                    : .black.opacity(normalizedOpacity)
            )
        }
    }

    private var normalizedOpacity: Double {
        SurfaceAppearanceSettings.normalizedCardOpacity(opacity)
    }

    private var effectiveColorScheme: ColorScheme {
        appearanceMode.colorScheme ?? colorScheme
    }
}

/// 菜单栏弹窗头部右侧的账户摘要，只展示邮箱和套餐，不读取本地认证文件。
private struct MenuBarAccountSummary: View {
    let snapshot: UsageSnapshot

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let email = snapshot.accountEmail {
                Text(email)
                    .font(.callout.weight(.medium))
            }
            if let plan = snapshot.accountPlanDisplayText {
                Text(plan)
                    .font(.caption.weight(.semibold))
            }
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.72)
        .frame(maxWidth: 210, alignment: .trailing)
    }
}

/// 复用官方额度窗口的展示与节奏计算，供下拉面板和 Codex 页面使用。
struct QuotaSummaryGrid: View {
    let snapshot: RateLimitSnapshot
    let formatter: UsageFormatter
    let settings: MenuBarDisplaySettings
    let showsPaceComparison: Bool
    let resetTimeDisplayStyle: ResetTimeDisplayStyle
    let onPaceMarkerHoverChange: (String?, Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let primary = snapshot.primary {
                quotaCard(id: "primary", window: primary)
            }
            if let secondary = snapshot.secondary {
                quotaCard(id: "secondary", window: secondary)
            }
        }
    }

    /// 用接口的实际时长生成额度卡，避免把主次窗口误当成固定的 5 小时和 7 天。
    private func quotaCard(id: String, window: RateLimitWindow) -> some View {
        let title = window.localizedDurationLabel(language: currentAppLanguage())
        return QuotaSummaryCard(
            title: title,
            display: UsageMetricDisplay(title: title, window: window, language: currentAppLanguage()),
            resetText: resetText(for: window),
            paceDisplay: paceDisplay(id: id, title: title, window: window),
            tone: UsageRemainingTone(remainingPercent: window.remainingPercent),
            settings: settings,
            workdayMarkers: usageProgressSegmentPercents(
                workDays: settings.weeklyProgressWorkDays,
                windowDurationMins: window.windowDurationMins
            ),
            paceMarker: paceMarker(for: window),
            onPaceMarkerHoverChange: updateActivePaceHelpText
        )
    }

    /// 为额度卡片生成内嵌 Pace 文案；关闭用量速度时只保留基础余量信息。
    private func paceDisplay(id: String, title: String, window: RateLimitWindow?) -> UsagePaceDisplay? {
        guard showsPaceComparison else {
            return nil
        }
        return UsageWindowPaceDisplay(
            id: id,
            title: title,
            window: window,
            weeklyProgressWorkDays: settings.weeklyProgressWorkDays
        )?.display
    }

    /// 根据弹窗时间样式格式化窗口重置文案。
    private func resetText(for window: RateLimitWindow?) -> String {
        switch resetTimeDisplayStyle {
        case .countdown:
            return formatter.resetRemainingText(window: window)
        case .absolute:
            return formatter.resetTime(epochSeconds: window?.resetsAt)
        }
    }

    /// 绿色/红色标记表示按当前时间推进后的理论剩余位置，和灰色工作日刻度分开表达。
    private func paceMarker(for window: RateLimitWindow?) -> ProgressPaceMarker? {
        guard let pace = window?.usagePace(weeklyProgressWorkDays: settings.weeklyProgressWorkDays),
              pace.isDisplayable(),
              abs(pace.roundedDeltaPercent) > 2
        else {
            return nil
        }
        return ProgressPaceMarker(
            percent: 100 - pace.expectedUsedPercent,
            color: pace.deltaPercent <= 0 ? .green : .red,
            helpText: AppLocalization.string(
                pace.deltaPercent <= 0
                    ? "绿色线：按当前时间进度推算的理论剩余位置；绿色表示实际用得比理论慢，有余量。"
                    : "红色线：按当前时间进度推算的理论剩余位置；红色表示实际用得比理论快，可能提前耗尽。"
            )
        )
    }

    /// 统一由弹窗根视图管理理论节奏线说明，避免局部 tooltip 改变卡片布局或内容高度测量。
    private func updateActivePaceHelpText(_ text: String?, _ isHovered: Bool) {
        onPaceMarkerHoverChange(text, isHovered)
    }
}

/// Codex 额度摘要卡，和供应商窗口使用相同的背景自适应状态色。
private struct QuotaSummaryCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let display: UsageMetricDisplay
    let resetText: String
    let paceDisplay: UsagePaceDisplay?
    let tone: UsageRemainingTone
    let settings: MenuBarDisplaySettings
    let workdayMarkers: [Double]
    let paceMarker: ProgressPaceMarker?
    let onPaceMarkerHoverChange: (String?, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                Spacer()
                Text(display.remainingText)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(tone.popoverColor(settings: settings, colorScheme: colorScheme))
            }

            paceDetailRow

            WorkdayMarkedProgressView(
                value: display.progressValue,
                tint: tone.popoverColor(settings: settings, colorScheme: colorScheme),
                markers: workdayMarkers,
                paceMarker: paceMarker,
                onPaceMarkerHoverChange: { isHovered in
                    onPaceMarkerHoverChange(paceMarker?.helpText, isHovered)
                }
            )

            HStack(spacing: 4) {
                Text(usedText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Spacer(minLength: 4)
                Text("\(AppLocalization.string("重置")) \(resetText)")
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(8)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .popoverCardSurface(opacity: 0.55)
    }

    /// 将共享用量文案压缩为卡片底部短标签，并按当前语言切换前缀。
    private var usedText: String {
        if AppLocalization.usesEnglish() {
            return display.usedText
        }
        return display.usedText.replacingOccurrences(of: "已用 ", with: "用 ")
    }

    /// 在剩余额度下方展示完整 Pace 说明，让“有余量/偏快”和持续时间保持在同一行可读。
    @ViewBuilder private var paceDetailRow: some View {
        if let paceDisplay {
            Text(paceDisplay.detailText(language: currentAppLanguage()))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(paceDisplay.tone.popoverColor(settings: settings, colorScheme: colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .help(paceDisplay.detailText(language: currentAppLanguage()))
        }
    }
}

/// 理论节奏线的快速说明气泡，只作为根视图悬浮层展示，不参与额度卡片布局。
private struct PaceMarkerHelpBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
            .allowsHitTesting(false)
    }
}

private struct SectionTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(AppLocalization.string(title))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

/// 在菜单弹窗展示只读本机 token、项目排行和今日任务，不承担数据读取职责。
private struct LocalCodexUsageSection: View {
    let snapshot: LocalCodexUsageSnapshot
    let formatter: UsageFormatter
    let settings: PopoverDisplaySettings
    let freshness: LocalCodexUsageFreshness
    @State private var heatmapMode = LocalUsageHeatmapMode.daily

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(AppLocalization.string("消耗与成本"), systemImage: "dollarsign.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if let freshnessTitle {
                Label(
                    "\(AppLocalization.string(freshnessTitle)) · \(AppLocalization.string("同步")) \(formatter.fetchedAt(snapshot.summary.fetchedAt))",
                    systemImage: freshness == .failed ? "exclamationmark.triangle" : "clock"
                )
                .font(.caption2)
                .foregroundStyle(freshness == .failed ? .orange : .secondary)
            }

            if snapshot.summary.hasIncompleteUsage == true {
                Label(AppLocalization.string("部分统计仅包含可解析数据"), systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            if let cost = snapshot.summary.monthCost {
                HStack(alignment: .lastTextBaseline) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(AppLocalization.string("本月估算"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(Self.currency(cost.estimatedCostUSD))
                            .font(.title2.weight(.semibold))
                            .monospacedDigit()
                    }
                    Spacer()
                    Text(AppLocalization.string("API 等效估算"))
                        .help("未记录服务层级的日志按标准价估算；仅在日志明确记录时计算 Fast 等倍数。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            if settings.showsLocalOverview {
                overview
            }
            if settings.showsLocalOverview && (settings.showsLocalTrend || settings.showsLocalProjects) {
                Divider()
            }
            if settings.showsLocalTrend {
                trend
            }
            if settings.showsLocalTrend && settings.showsLocalProjects {
                Divider()
            }
            if settings.showsLocalProjects {
                subsectionTitle("项目")
                projects
            }
        }
        .menuSectionCard(padding: 8)
    }

    /// 返回需要展示的缓存状态；实时数据不额外占用菜单空间。
    private var freshnessTitle: String? {
        switch freshness {
        case .current: nil
        case .cached: "本机缓存"
        case .failed: "本机读取失败"
        }
    }

    /// 生成纵向栏目的紧凑标题，和趋势标题保持同一视觉层级。
    private func subsectionTitle(_ title: String) -> some View {
        Text(AppLocalization.string(title))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    /// 展示最常用的 Token、费用构成和项目消耗排行。
    private var overview: some View {
        let maximum = max(1, snapshot.summary.projects.map(\.tokens).max() ?? 1)
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 0) {
                metric("今日", snapshot.summary.todayTokens)
                Divider().frame(height: 30).padding(.horizontal, 8)
                metric("近 7 天", snapshot.summary.sevenDayTokens)
                Divider().frame(height: 30).padding(.horizontal, 8)
                metric("累计", snapshot.summary.lifetimeTokens)
                Divider().frame(height: 30).padding(.horizontal, 8)
                metric("线程", Int64(snapshot.summary.threadCount))
            }

            if let cost = snapshot.summary.monthCost {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline) {
                        subsectionTitle("Token 构成")
                        Spacer()
                        Text("\(AppLocalization.string("缓存率")) \(percent(cost.cachedInputTokens, of: cost.inputTokens))")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                    }
                    tokenComposition(cost)
                    HStack(spacing: 12) {
                        costMetric("未缓存", max(0, cost.inputTokens - cost.cachedInputTokens), color: CodexMeterChartPalette.tokenInput)
                        costMetric("缓存输入", cost.cachedInputTokens, color: CodexMeterChartPalette.tokenCachedInput)
                        costMetric("输出", cost.outputTokens, color: CodexMeterChartPalette.tokenOutput)
                    }
                }
            }

            if !snapshot.summary.projects.isEmpty {
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    subsectionTitle("项目排行")
                    Spacer()
                    Text(AppLocalization.string("近 7 天"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                projectRanking(maximum: maximum)
            }
        }
    }

    /// 仅用热力图展示半年 Token 活动，并允许切换逐日、逐周和累计口径。
    private var trend: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(AppLocalization.string("趋势"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $heatmapMode) {
                    ForEach(LocalUsageHeatmapMode.allCases) { mode in
                        Text(AppLocalization.string(mode.title)).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .tint(CodexMeterChartPalette.primary)
                .frame(width: 132)
            }

            LocalMenuUsageHeatmap(
                buckets: snapshot.summary.dailyBuckets ?? [],
                fetchedAt: snapshot.summary.fetchedAt,
                mode: heatmapMode,
                formatter: formatter,
                weekCount: 26
            )
        }
    }

    /// 展示今日任务分类与具体条目，让项目页承接任务完成情况。
    private var projects: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                taskCount("进行中", snapshot.taskBoard.activeCount, color: .green)
                taskCount("待处理", snapshot.taskBoard.pendingCount, color: .orange)
                taskCount("定时", snapshot.taskBoard.scheduledCount, color: .blue)
                taskCount("已归档", snapshot.taskBoard.doneCount, color: .secondary)
            }
            ForEach(Array(snapshot.taskBoard.items.prefix(6))) { item in
                HStack(spacing: 6) {
                    Image(systemName: symbol(for: item.kind))
                        .frame(width: 12)
                        .foregroundStyle(color(for: item.kind).opacity(0.72))
                    Text(item.title)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if let detail = item.detail {
                        Text(detail)
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            }
        }
    }

    /// 绘制项目排行条，供概览页快速比较近七天项目消耗。
    private func projectRanking(maximum: Int64) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(snapshot.summary.projects.enumerated()), id: \.element.id) { index, project in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(index + 1)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .frame(width: 14, alignment: .trailing)
                        Text(project.name)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(project.threadCount) \(AppLocalization.string("线程"))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(formatter.tokenCount(project.tokens))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    GeometryReader { geometry in
                        Capsule()
                            .fill(CodexMeterChartPalette.primary.opacity(index == 0 ? 0.9 : 0.64))
                            .frame(width: max(4, geometry.size.width * CGFloat(project.tokens) / CGFloat(maximum)))
                    }
                    .frame(height: 2)
                    .padding(.leading, 20)
                }
            }
        }
    }

    /// 绘制本月未缓存输入、缓存输入和输出的比例条。
    private func tokenComposition(_ cost: LocalCodexCostSummary) -> some View {
        let uncached = max(0, cost.inputTokens - cost.cachedInputTokens)
        let total = max(1, uncached + cost.cachedInputTokens + cost.outputTokens)
        return GeometryReader { geometry in
            let availableWidth = max(0, geometry.size.width - 4)
            HStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(CodexMeterChartPalette.tokenInput.opacity(0.9))
                    .frame(width: availableWidth * CGFloat(uncached) / CGFloat(total))
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(CodexMeterChartPalette.tokenCachedInput.opacity(0.82))
                    .frame(width: availableWidth * CGFloat(cost.cachedInputTokens) / CGFloat(total))
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(CodexMeterChartPalette.tokenOutput.opacity(0.82))
                    .frame(width: availableWidth * CGFloat(cost.outputTokens) / CGFloat(total))
            }
            .help("\(AppLocalization.string("未缓存")) \(formatter.tokenCount(uncached))，\(AppLocalization.string("缓存输入")) \(formatter.tokenCount(cost.cachedInputTokens))，\(AppLocalization.string("输出")) \(formatter.tokenCount(cost.outputTokens))")
        }
        .frame(height: 8)
    }

    /// 计算紧凑百分比，分母为零时保持稳定零值。
    private func percent(_ value: Int64, of total: Int64) -> String {
        guard total > 0 else { return "0%" }
        return "\(Int((Double(value) / Double(total) * 100).rounded()))%"
    }

    /// 生成费用拆分的紧凑 token 指标，颜色与上方构成条保持对应。
    private func costMetric(_ title: String, _ value: Int64, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Capsule()
                .fill(color.opacity(0.88))
                .frame(width: 18, height: 2)
            Text(AppLocalization.string(title))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(formatter.tokenCount(value))
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .font(.caption2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 把美元估算格式化为看板短文本。
    private static func currency(_ value: Double) -> String {
        String(format: "$%.2f", value)
    }

    /// 生成固定宽度的顶部指标，线程数沿用紧凑数字格式。
    private func metric(_ title: String, _ value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(AppLocalization.string(title))
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text(formatter.tokenCount(value))
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 生成任务分类数量标签，颜色只用于快速扫读。
    private func taskCount(_ title: String, _ value: Int, color: Color) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text("\(AppLocalization.string(title)) \(value)")
                .lineLimit(1)
        }
        .font(.caption2)
    }

    /// 返回任务分类对应的系统图标。
    private func symbol(for kind: LocalCodexTaskKind) -> String {
        switch kind {
        case .active: "play.circle.fill"
        case .pending: "circle"
        case .scheduled: "clock"
        case .done: "checkmark.circle.fill"
        }
    }

    /// 返回任务分类对应的提示色。
    private func color(for kind: LocalCodexTaskKind) -> Color {
        switch kind {
        case .active: .green
        case .pending: .orange
        case .scheduled: .blue
        case .done: .secondary
        }
    }
}

/// 设置页展示 52 周、窄下拉面板展示 26 周，方格随宽度等比排列，月份与周列对齐。
/// 复用本地逐日数据和聚合口径，不触发日志扫描或更改缓存。
struct LocalMenuUsageHeatmap: View {
    let buckets: [LocalCodexDailyUsageBucket]
    let fetchedAt: Date
    let mode: LocalUsageHeatmapMode
    let formatter: UsageFormatter
    let weekCount: Int
    @State private var hoveredBucketID: String?

    /// 按可用宽度保持方格比例，悬停坐标与绘制使用同一尺寸，避免宽窗口中被拉扁。
    var body: some View {
        let colorValues = paddedBuckets()
        let detailValues = displayedBuckets(from: colorValues)
        let maximum = max(1, colorValues.compactMap { $0?.tokens }.max() ?? 1)
        let activeBucket = detailValues.compactMap(\.self).first { $0.id == hoveredBucketID }
            ?? detailValues.compactMap(\.self).last

        VStack(alignment: .leading, spacing: 8) {
            if let activeBucket {
                HStack(spacing: 6) {
                    Text(activeBucket.label).foregroundStyle(.secondary)
                    Text(formatter.tokenCount(activeBucket.tokens)).fontWeight(.semibold)
                    Spacer(minLength: 8)
                    if let estimatedCostUSD = activeBucket.estimatedCostUSD {
                        Text("\(AppLocalization.string("成本")) \(Self.currency(estimatedCostUSD))")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption2.monospacedDigit())
            }

            GeometryReader { geometry in
                let spacing: CGFloat = 3
                let cellSize = max(3, (geometry.size.width - spacing * CGFloat(weekCount - 1)) / CGFloat(weekCount))
                let rowCount = 7
                HStack(spacing: spacing) {
                    ForEach(0..<weekCount, id: \.self) { column in
                        VStack(spacing: spacing) {
                            ForEach(0..<rowCount, id: \.self) { row in
                                let index = column * rowCount + row
                                let colorBucket = colorValues[index]
                                let detailBucket = detailValues[index]
                                RoundedRectangle(cornerRadius: min(3, cellSize / 3))
                                    .fill(CodexMeterChartPalette.heatmapColor(value: colorBucket?.tokens ?? 0, maximum: maximum))
                                    .overlay {
                                        if detailBucket?.id == activeBucket?.id {
                                            RoundedRectangle(cornerRadius: min(3, cellSize / 3))
                                                .stroke(Color.primary.opacity(0.75), lineWidth: 1)
                                        }
                                    }
                                    .frame(width: cellSize, height: cellSize)
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(location):
                        let column = min(weekCount - 1, max(0, Int(location.x / (cellSize + spacing))))
                        let row = min(6, max(0, Int(location.y / (cellSize + spacing))))
                        hoveredBucketID = detailValues[column * rowCount + row]?.id
                    case .ended:
                        hoveredBucketID = nil
                    }
                }
            }
            .aspectRatio(Double(weekCount) / 7.0, contentMode: .fit)

            GeometryReader { geometry in
                let step = (geometry.size.width + 3) / CGFloat(weekCount)
                ForEach(Self.monthMarkers(endingAt: fetchedAt, weekCount: weekCount), id: \.column) { marker in
                    Text(marker.date, format: .dateTime.month(.abbreviated))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .offset(x: min(CGFloat(marker.column) * step, max(0, geometry.size.width - 28)))
                }
            }
            .frame(height: 16)
        }
    }

    /// 为包含月初的周列生成刻度；最后一列只看已发生日期，避免提前显示下个月。
    static func monthMarkers(endingAt date: Date, weekCount: Int, calendar: Calendar = .current) -> [(column: Int, date: Date)] {
        let end = calendar.startOfDay(for: date)
        guard let first = calendar.date(byAdding: .day, value: 1 - calendar.component(.weekday, from: end) - (weekCount - 1) * 7, to: end) else {
            return []
        }
        var previousMonth: Int?
        return (0..<weekCount).compactMap { column in
            guard let weekEnd = calendar.date(byAdding: .day, value: column * 7 + 6, to: first) else { return nil }
            let labelDate = min(weekEnd, end)
            let month = calendar.component(.month, from: labelDate)
            guard month != previousMonth else { return nil }
            previousMonth = month
            return (column, labelDate)
        }
    }

    /// 生成交互详情数据；颜色仍由原始逐日数据决定，模式切换不会改变热力图外观。
    private func displayedBuckets(
        from daily: [LocalCodexDailyUsageBucket?]
    ) -> [LocalCodexDailyUsageBucket?] {
        switch mode {
        case .daily:
            return daily
        case .weekly:
            return stride(from: 0, to: daily.count, by: 7).flatMap { start -> [LocalCodexDailyUsageBucket?] in
                let column = daily[start..<min(start + 7, daily.count)]
                let week = column.compactMap(\.self)
                guard let first = week.first, let last = week.last else {
                    return Array(repeating: nil, count: column.count)
                }
                let aggregate = LocalCodexDailyUsageBucket(
                    id: "week-\(first.id)",
                    label: "\(first.label)–\(last.label)",
                    tokens: week.reduce(0) { $0 + $1.tokens },
                    estimatedCostUSD: estimatedCost(for: week)
                )
                return column.map { $0 == nil ? nil : aggregate }
            }
        case .cumulative:
            var total: Int64 = 0
            var totalCost = 0.0
            var hasEstimatedCost = false
            return daily.map { bucket in
                guard let bucket else { return nil }
                total += bucket.tokens
                if let estimatedCostUSD = bucket.estimatedCostUSD {
                    totalCost += estimatedCostUSD
                    hasEstimatedCost = true
                }
                return LocalCodexDailyUsageBucket(
                    id: "cumulative-\(bucket.id)",
                    label: bucket.label,
                    tokens: total,
                    estimatedCostUSD: hasEstimatedCost ? totalCost : nil
                )
            }
        }
    }

    /// 汇总一个周列中已识别模型的 API 等效成本；没有可定价记录时不显示误导性的零金额。
    private func estimatedCost(for buckets: [LocalCodexDailyUsageBucket]) -> Double? {
        let costs = buckets.compactMap(\.estimatedCostUSD)
        return costs.isEmpty ? nil : costs.reduce(0, +)
    }

    /// 把热力图选中时段的 API 等效金额格式化为紧凑美元文本。
    private static func currency(_ value: Double) -> String {
        String(format: "$%.2f", value)
    }

    /// 按当前星期对齐指定周数，并用 nil 表示未来日期。
    private func paddedBuckets(calendar: Calendar = .current) -> [LocalCodexDailyUsageBucket?] {
        let trailingDays = 7 - calendar.component(.weekday, from: fetchedAt)
        let historyCount = weekCount * 7 - trailingDays
        let history = Array(buckets.suffix(historyCount)).map(Optional.some)
        let leading = Array<LocalCodexDailyUsageBucket?>(repeating: nil, count: max(0, historyCount - history.count))
        let trailing = Array<LocalCodexDailyUsageBucket?>(repeating: nil, count: trailingDays)
        return leading + history + trailing
    }

}

private struct PaceComparisonSection: View {
    let displays: [UsageWindowPaceDisplay]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(AppLocalization.string("用量速度"), systemImage: "speedometer")
                .foregroundStyle(.secondary)
            ForEach(displays) { paceDisplay in
                PaceComparisonLine(display: paceDisplay)
            }
        }
        .font(.caption2)
        .menuSectionCard(padding: 8)
    }
}

/// 独立消耗速度行，跟随弹窗主题保持数值和提示的可读性。
private struct PaceComparisonLine: View {
    @Environment(\.colorScheme) private var colorScheme
    let display: UsageWindowPaceDisplay

    private var settings: MenuBarDisplaySettings {
        MenuBarDisplaySettings(defaults: MenuBarDisplaySettings.sharedDefaults)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(display.title)
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
            Text(display.display.valueText)
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(display.display.tone.popoverColor(settings: settings, colorScheme: colorScheme))
            Spacer(minLength: 6)
            Text(display.display.detailText(language: currentAppLanguage()))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.secondary)
        }
    }
}

/// 展示用量接口返回的点数余额；只在账户实际启用点数时出现，避免与速率额度或重置卡混淆。
private struct CreditsBalanceSection: View {
    let credits: CreditsSnapshot

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(
                AppLocalization.usesEnglish() ? "Credits Balance" : "点数余额",
                systemImage: "creditcard"
            )
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            Text(
                credits.unlimited
                    ? (AppLocalization.usesEnglish() ? "Unlimited" : "无限")
                    : (UsageFormatter().creditsBalance(credits.balance) ?? "--")
            )
            .font(.system(.body, design: .rounded).weight(.semibold))
            .monospacedDigit()
        }
        .menuSectionCard(padding: 8)
        .accessibilityElement(children: .combine)
    }
}

/// 额度重置卡模块只展示接口返回的可用张数和到期时间，避免和常规用量窗口语义混淆。
private struct ResetCreditsSection: View {
    let snapshot: ResetCreditsSnapshot?
    let isRefreshing: Bool
    let formatter: UsageFormatter
    let onRefresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(AppLocalization.string("额度重置卡"), systemImage: "creditcard")
                    .foregroundStyle(.secondary)
                Spacer()
                if let snapshot {
                    Text(availableCountText(snapshot.availableCount))
                        .font(.caption.monospacedDigit().weight(.semibold))
                }
                if isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                }
                resetCreditsRefreshButton
            }
            .font(.caption2)

            if let snapshot {
                if snapshot.creditsSortedByExpiration.isEmpty {
                    Text(AppLocalization.string("暂无到期明细"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(snapshot.creditsSortedByExpiration.enumerated()), id: \.offset) { index, credit in
                        ResetCreditRow(index: index + 1, credit: credit, formatter: formatter)
                    }
                }
            } else {
                Text(AppLocalization.string(isRefreshing ? "正在读取重置卡..." : "暂无重置卡信息"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .menuSectionCard(padding: 8)
    }

    /// 重置卡专用手动刷新按钮，和底部普通刷新分离以便明确绕过重置卡每日缓存。
    private var resetCreditsRefreshButton: some View {
        Button {
            onRefresh()
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.plain)
        .imageScale(.small)
        .disabled(isRefreshing)
        .help(AppLocalization.string("刷新额度重置卡"))
        .accessibilityLabel(AppLocalization.string("刷新额度重置卡"))
    }

    /// 格式化可用重置卡数量，英文不沿用中文量词。
    private func availableCountText(_ count: Int) -> String {
        AppLocalization.usesEnglish() ? "\(count) available" : "\(count) 张可用"
    }
}

/// 单张重置卡的到期行；同时展示绝对时间和相对剩余时间，方便快速判断哪张先过期。
private struct ResetCreditRow: View {
    let index: Int
    let credit: ResetCreditSnapshot
    let formatter: UsageFormatter

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("#\(index)")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .leading)
            Text(credit.localizedStatus(language: currentAppLanguage()))
                .font(.caption2.weight(.medium))
                .foregroundStyle(statusColor)
                .frame(width: 42, alignment: .leading)
            Text(formatter.resetCreditExpiration(credit.expiresAt))
                .font(.caption2.monospacedDigit().weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 4)
            TimelineView(.periodic(from: .now, by: 60)) { context in
                Text(formatter.resetCreditExpirationRemaining(credit.expiresAt, now: context.date))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
        }
    }

    private var statusColor: Color {
        switch credit.status.lowercased() {
        case "available", "active":
            return .green
        case "expired":
            return .secondary
        case "used", "consumed":
            return .orange
        default:
            return .secondary
        }
    }
}

/// 在菜单窗口用一张可切换卡片展示官方分析页的套餐、轮次和插件活动。
private struct CodexAnalyticsSection: View {
    let snapshot: CodexAnalyticsSnapshot
    @State private var mode = CodexAnalyticsMode.packageUsage

    var body: some View {
        let buckets = mode.buckets(from: snapshot)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(AppLocalization.string("分析"), systemImage: "chart.xyaxis.line")
                    .font(.caption.weight(.semibold))
                Spacer()
                Picker("", selection: $mode) {
                    ForEach(CodexAnalyticsMode.allCases) { item in
                        Text(AppLocalization.string(item.title)).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .tint(CodexMeterChartPalette.primary)
                .frame(width: 132)
            }

            if mode != .packageUsage {
                HStack(alignment: .firstTextBaseline) {
                    Text("7 \(AppLocalization.string("天"))")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.0f", buckets.reduce(0) { $0 + $1.total }))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
                .font(.caption2)
            }

            CodexAnalyticsChart(
                buckets: buckets,
                colors: analyticsColors,
                usesPercentUnit: mode == .packageUsage
            )
                .id(mode)

            Label(AppLocalization.string("分析数据最多延迟 6 小时"), systemImage: "info.circle")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .menuSectionCard(padding: 8)
    }

    /// 复用项目统一图表色，总量最高的系列固定使用暖橙主题色。
    private var analyticsColors: [Color] {
        [
            CodexMeterChartPalette.primary,
            CodexMeterChartPalette.tokenCachedInput,
            CodexMeterChartPalette.tokenOutput,
            Color.secondary
        ]
    }

}

/// 绘制按模型或工具堆叠的紧凑日柱图，最多单列三个主要系列并合并其余项。
private struct CodexAnalyticsChart: View {
    let buckets: [CodexAnalyticsDailyBucket]
    let colors: [Color]
    let usesPercentUnit: Bool
    @State private var selectedDate: String?
    private let otherKey = "__other__"

    var body: some View {
        let keys = visibleKeys
        let maximum = max(1, buckets.map { normalizedTotal($0, keys: keys) }.max() ?? 1)
        VStack(alignment: .leading, spacing: 5) {
            if keys.isEmpty {
                Text(AppLocalization.string("暂无数据"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 52)
            } else {
                HStack {
                    Text(activeBucket.date)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(formattedValue(normalizedTotal(activeBucket, keys: keys)))
                        .fontWeight(.semibold)
                }
                .font(.caption2.monospacedDigit())

                GeometryReader { geometry in
                    HStack(alignment: .bottom, spacing: buckets.count > 10 ? 2 : 5) {
                        ForEach(buckets) { bucket in
                            VStack(spacing: 0) {
                                ForEach(Array(keys.enumerated()), id: \.element) { index, key in
                                    Rectangle()
                                        .fill(colors[index % colors.count])
                                        .frame(height: geometry.size.height * CGFloat(value(for: key, in: bucket) / maximum))
                                }
                            }
                            .opacity(activeBucket.id == bucket.id ? 1 : 0.72)
                            .frame(maxWidth: .infinity, alignment: .bottom)
                            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                            .overlay {
                                if activeBucket.id == bucket.id {
                                    RoundedRectangle(cornerRadius: 2)
                                        .stroke(colors[0], lineWidth: 1)
                                }
                            }
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                if hovering { selectedDate = bucket.date }
                            }
                            .onTapGesture { selectedDate = bucket.date }
                            .help(tooltip(for: bucket, keys: keys))
                        }
                    }
                }
                .frame(height: 52)

                selectedDetails(keys: keys)
            }
        }
        .animation(.easeOut(duration: 0.12), value: selectedDate)
    }

    /// 展示选中日期的各系列数值，同时承担图例职责。
    private func selectedDetails(keys: [String]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.element) { index, key in
                HStack(spacing: 4) {
                    Circle().fill(colors[index % colors.count]).frame(width: 5, height: 5)
                    Text(displayName(key)).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(formattedValue(value(for: key, in: activeBucket)))
                        .monospacedDigit()
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    /// 整数计数不显示小数，套餐用量保留必要小数并补充百分号。
    private func formattedValue(_ value: Double) -> String {
        let number = value.rounded() == value ? String(format: "%.0f", value) : String(format: "%.1f", value)
        return usesPercentUnit ? "\(number)%" : number
    }

    /// 默认选中总量最高的日期；悬停或点击后保留用户选择。
    private var activeBucket: CodexAnalyticsDailyBucket {
        buckets.first { $0.date == selectedDate }
            ?? buckets.max { $0.total < $1.total }
            ?? buckets.last
            ?? CodexAnalyticsDailyBucket(date: "--", values: [:])
    }

    /// 选取总量最高的三个系列，并在需要时追加“其他”。
    private var visibleKeys: [String] {
        var totals: [String: Double] = [:]
        for bucket in buckets {
            for (key, value) in bucket.values { totals[key, default: 0] += value }
        }
        let sorted = totals.keys.sorted { totals[$0, default: 0] > totals[$1, default: 0] }
        return Array(sorted.prefix(3)) + (sorted.count > 3 ? [otherKey] : [])
    }

    /// 返回某天指定可见系列的值，“其他”汇总未进入前三的系列。
    private func value(for key: String, in bucket: CodexAnalyticsDailyBucket) -> Double {
        if key != otherKey { return bucket.values[key, default: 0] }
        let primaryKeys = Set(visibleKeys.filter { $0 != otherKey })
        return bucket.values.filter { !primaryKeys.contains($0.key) }.reduce(0) { $0 + $1.value }
    }

    /// 返回某天参与绘图的总值。
    private func normalizedTotal(_ bucket: CodexAnalyticsDailyBucket, keys: [String]) -> Double {
        keys.reduce(0) { $0 + value(for: $1, in: bucket) }
    }

    /// 生成柱状图悬停明细，不展示零值系列。
    private func tooltip(for bucket: CodexAnalyticsDailyBucket, keys: [String]) -> String {
        let values = keys.compactMap { key -> String? in
            let value = value(for: key, in: bucket)
            return value > 0 ? "\(displayName(key)) \(formattedValue(value))" : nil
        }
        return ([bucket.date] + values).joined(separator: " · ")
    }

    /// 把内部聚合键转换成用户可见名称。
    private func displayName(_ key: String) -> String {
        key == otherKey ? AppLocalization.string("其他") : key
    }
}

/// 展示官方云端统计；由所在页面决定显示栏目，不与本地用量相加。
struct ProfileStatsSection: View {
    let stats: CodexProfileStats
    @Binding var activityMode: TokenActivityMode
    let formatter: UsageFormatter
    let popoverSettings: PopoverDisplaySettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("云端数据")

            if popoverSettings.showsProfileOverview {
                LazyVGrid(columns: metricColumns, alignment: .leading, spacing: 6) {
                    ProfileMetric(title: "累计 Token", value: formatter.tokenCount(stats.lifetimeTokens))
                    ProfileMetric(title: "峰值 Token", value: formatter.tokenCount(stats.peakDailyTokens))
                    ProfileMetric(title: "最长任务", value: formatter.compactDuration(seconds: stats.longestRunningTurnSeconds))
                    ProfileMetric(title: "连续天数", value: streakText)
                }
                .menuSectionCard(padding: 8)
            }

            if popoverSettings.showsTokenActivity {
                TokenActivitySection(
                    stats: stats,
                    activityMode: $activityMode,
                    formatter: formatter
                )
            }

            if popoverSettings.showsAnalytics, let analytics = stats.analytics, analytics.hasData {
                CodexAnalyticsSection(snapshot: analytics)
            }

            if popoverSettings.showsActivityInsights {
                ActivityInsightsSection(stats: stats, formatter: formatter)
            }

            if popoverSettings.showsTopInvocations, !stats.topInvocations.isEmpty {
                TopInvocationsSection(invocations: Array(stats.topInvocations.prefix(3)))
            }
        }
    }

    private var metricColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6)
        ]
    }

    private var streakText: String {
        let current = stats.currentStreakDays.map {
            AppLocalization.usesEnglish() ? "\($0) days" : "\($0) 天"
        } ?? "--"
        let longest = stats.longestStreakDays.map {
            AppLocalization.usesEnglish() ? "\($0) days longest" : "\($0) 天最长"
        }
        return [current, longest].compactMap(\.self).joined(separator: " · ")
    }
}

private struct ProfileMetric: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(AppLocalization.string(title))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.68)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TokenActivitySection: View {
    let stats: CodexProfileStats
    @Binding var activityMode: TokenActivityMode
    let formatter: UsageFormatter

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(AppLocalization.string("Token 活动"))
                    .font(.caption.weight(.semibold))
                Spacer()
                Picker("", selection: $activityMode) {
                    ForEach(TokenActivityMode.allCases) { mode in
                        Text(AppLocalization.string(mode.title)).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .tint(CodexMeterChartPalette.primary)
                .frame(width: 132)
            }

            HStack(alignment: .firstTextBaseline) {
                TokenActivitySummary(title: "最近日", value: formatter.tokenCount(stats.latestDailyTokens))
                Spacer()
                TokenActivitySummary(title: "近 30 天", value: formatter.tokenCount(stats.recentDailyTokens))
            }

            TokenActivityChart(buckets: activityMode.buckets(from: stats), formatter: formatter)
        }
        .padding(8)
        .popoverCardSurface(opacity: 0.52)
    }
}

private struct TokenActivitySummary: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(AppLocalization.string(title))
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
    }
}

private struct TokenActivityChart: View {
    let buckets: [CodexTokenUsageBucket]
    let formatter: UsageFormatter
    @State private var hoveredBucketID: String?

    var body: some View {
        let visibleBuckets = Array(buckets.suffix(32))
        let maximumTokens = max(visibleBuckets.map(\.tokens).max() ?? 0, 1)
        let activeBucket = visibleBuckets.first { $0.id == hoveredBucketID } ?? visibleBuckets.last

        VStack(alignment: .leading, spacing: 3) {
            if let activeBucket {
                HStack(spacing: 6) {
                    Text(activeBucket.startDate)
                        .foregroundStyle(.secondary)
                    Text(formatter.tokenCount(activeBucket.tokens))
                        .fontWeight(.semibold)
                }
                .font(.caption2.monospacedDigit())
            }

            HStack(alignment: .bottom, spacing: 3) {
                ForEach(visibleBuckets) { bucket in
                    let ratio = Double(bucket.tokens) / Double(maximumTokens)
                    let isActive = activeBucket?.id == bucket.id
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(CodexMeterChartPalette.primary.opacity(isActive ? 0.95 : 0.34 + (0.44 * ratio)))
                        .overlay(alignment: .top) {
                            if isActive {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .stroke(CodexMeterChartPalette.primary, lineWidth: 1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    .frame(height: max(3, CGFloat(ratio) * 32))
                        .contentShape(Rectangle())
                        .onHover { isInside in
                            hoveredBucketID = isInside ? bucket.id : nil
                        }
                        .accessibilityLabel("\(bucket.startDate) \(bucket.tokens) tokens")
                }
            }
            .frame(height: 34, alignment: .bottom)
        }
        .frame(height: 48, alignment: .bottom)
    }
}

private struct ActivityInsightsSection: View {
    let stats: CodexProfileStats
    let formatter: UsageFormatter

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
            DetailChip(title: "快速", value: formatter.percent(stats.fastModeUsagePercentage))
            DetailChip(title: "推理", value: reasoningText)
            DetailChip(title: "技能", value: countText(stats.uniqueSkillsUsed))
            DetailChip(title: "技能次数", value: countText(stats.totalSkillsUsed))
            DetailChip(title: "会话", value: countText(stats.totalThreads))
        }
        .menuSectionCard(padding: 8)
    }

    private var columns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6)
        ]
    }

    private var reasoningText: String {
        let effort = formatter.reasoningEffort(stats.mostUsedReasoningEffort)
        let percentage = formatter.percent(stats.mostUsedReasoningEffortPercentage)
        if effort == "--" {
            return percentage
        }
        if percentage == "--" {
            return effort
        }
        return "\(effort) · \(percentage)"
    }

    private func countText(_ value: Int?) -> String {
        value.map(String.init) ?? "--"
    }
}

private struct TopInvocationsSection: View {
    let invocations: [CodexTopInvocation]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTitle("最常用的插件")
            ForEach(invocations) { invocation in
                HStack(spacing: 8) {
                    Image(systemName: invocation.type == "plugin" ? "puzzlepiece.extension" : "shippingbox")
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(invocation.displayName)
                        .lineLimit(1)
                    Spacer()
                    Text(
                        AppLocalization.usesEnglish()
                            ? "\(invocation.usageCount) uses"
                            : "\(invocation.usageCount) 次"
                    )
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .font(.caption2)
            }
        }
        .menuSectionCard(padding: 8)
    }
}

private struct SnapshotDetailsSection: View {
    let snapshot: UsageSnapshot
    let formatter: UsageFormatter

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
            DetailChip(title: "限制", value: snapshot.rateLimits.rateLimitReachedType ?? "未触发")
            DetailChip(title: "同步", value: formatter.fetchedAt(snapshot.fetchedAt))
        }
        .menuSectionCard(padding: 8)
    }

    private var columns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6)
        ]
    }
}

private struct DetailChip: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 4) {
            Text(AppLocalization.string(title))
                .foregroundStyle(.secondary)
            Text(AppLocalization.string(value))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .font(.caption2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct InfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(AppLocalization.string(title))
                .foregroundStyle(.secondary)
            Spacer()
            Text(AppLocalization.string(value))
                .multilineTextAlignment(.trailing)
        }
        .font(.caption)
    }
}

/// 带页面身份的测量值，防止设置变更或切页时旧尺寸覆盖新页面，标签数量还决定固定区预算。
private struct MenuBarScrollContentMeasurement: Equatable, Sendable {
    let provider: PopoverProviderSelection.Provider
    let tabCount: Int
    let height: CGFloat
}

/// 当前选择的隐藏内容只发布一个有效测量；不能合并不同供应商的高度。
private struct MenuBarScrollContentHeightPreferenceKey: PreferenceKey {
    static let defaultValue: MenuBarScrollContentMeasurement? = nil

    /// 忽略缺失或零高度值，保留实际隐藏副本的测量身份。
    static func reduce(value: inout MenuBarScrollContentMeasurement?, nextValue: () -> MenuBarScrollContentMeasurement?) {
        if let next = nextValue(), next.height > 0 { value = next }
    }
}

private struct MenuBarSizePreferenceKey: PreferenceKey {
    static let defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let nextValue = nextValue()
        if nextValue.width > 0, nextValue.height > 0 {
            value = nextValue
        }
    }
}

private extension PopoverDisplaySettings {
    /// 云端数据分成多个模块显示；全部关闭时整块区域都隐藏。
    var showsAnyProfileSection: Bool {
        showsProfileOverview || showsTokenActivity || showsActivityInsights || showsTopInvocations || showsAnalytics
    }
}
