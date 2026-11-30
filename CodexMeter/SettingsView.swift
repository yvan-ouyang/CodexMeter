// 应用设置入口、供应商配置分组和更新管理。
import AppKit
import Combine
import CodexMeterShared
@preconcurrency import Sparkle
import SwiftUI
import WidgetKit

/// 统一管理静默检测和用户主动安装；定时检测只更新应用内提示，不主动弹出窗口。
@MainActor
final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    static let shared = AppUpdater()

    @Published private(set) var isUpdateAvailable = false
    @Published private(set) var availableVersion: String?

    lazy var controller = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: self,
        userDriverDelegate: self
    )

    private override init() {
        super.init()
    }

    /// 在应用启动时创建更新控制器，后续检测周期由系统更新组件管理。
    func start() {
        _ = controller
    }

    /// 用户点击应用内更新按钮后，才把已发现的更新带到前台。
    func showAvailableUpdate() {
        controller.updater.checkForUpdates()
    }

    /// 记录可安装版本，驱动下拉面板底部出现更新按钮。
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        isUpdateAvailable = true
        availableVersion = item.displayVersionString
    }

    /// 没有可用更新时清除旧提示，避免升级完成后继续显示按钮。
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        isUpdateAvailable = false
        availableVersion = nil
    }

    var supportsGentleScheduledUpdateReminders: Bool {
        true
    }

    /// 定时检测由 CodexMeter 自己显示轻量按钮，禁止标准更新窗口抢占用户注意力。
    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    /// Sparkle 把定时发现的版本交给应用后，只更新状态，不展示任何窗口。
    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !state.userInitiated else {
            return
        }
        isUpdateAvailable = true
        availableVersion = update.displayVersionString
    }
}

/// 把 Sparkle 的 KVO 检查状态桥接给 SwiftUI，避免更新进行中仍可重复触发。
@MainActor
final class CheckForUpdatesViewModel: ObservableObject {
    @Published private(set) var canCheckForUpdates = false

    /// 订阅指定更新器的可检查状态；更新器必须由应用级控制器长期持有。
    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }
}

/// 设置页的立即检测入口；只有用户主动操作时才允许出现更新窗口。
struct CheckForUpdatesView: View {
    @ObservedObject private var viewModel: CheckForUpdatesViewModel
    private let updater: SPUUpdater

    /// 绑定应用共享更新器，确保按钮状态和后台更新周期一致。
    init(updater: SPUUpdater) {
        self.updater = updater
        viewModel = CheckForUpdatesViewModel(updater: updater)
    }

    var body: some View {
        Button(AppLocalization.string("立即检测"), action: updater.checkForUpdates)
            .disabled(!viewModel.canCheckForUpdates)
    }
}

/// CodexMeter 设置窗口根视图，负责把启动、菜单栏项目、下拉面板、小组件和 Codex 状态分组呈现。
struct SettingsView: View {
    /// 设置侧边栏页面枚举；保持稳定 rawValue，方便未来接入 SceneStorage 或深链。
    private enum Pane: String, CaseIterable, Identifiable {
        case general
        case notifications
        case menuBar
        case popover
        case widget
        case codex
        case gemini
        case openCodeGo
        case about

        var id: String {
            rawValue
        }

        var title: String {
            switch self {
            case .general:
                return "通用"
            case .notifications:
                return "通知"
            case .menuBar:
                return "菜单栏"
            case .popover:
                return "下拉面板"
            case .widget:
                return "小组件"
            case .codex:
                return "Codex"
            case .gemini:
                return "Antigravity"
            case .openCodeGo:
                return "OpenCode Go"
            case .about:
                return "关于"
            }
        }

        var symbolName: String {
            switch self {
            case .general:
                return "gearshape"
            case .notifications:
                return "bell"
            case .menuBar:
                return "menubar.rectangle"
            case .popover:
                return "macwindow.on.rectangle"
            case .widget:
                return "rectangle.grid.2x2"
            case .codex:
                return "doc.text.magnifyingglass"
            case .gemini:
                return "sparkles"
            case .openCodeGo:
                return "terminal"
            case .about:
                return "info.circle"
            }
        }
    }

    @AppStorage(AppBehaviorPreferenceKeys.opensSettingsAtLaunch, store: MenuBarDisplaySettings.sharedDefaults) private var opensSettingsAtLaunch = AppBehaviorSettings.defaultOpensSettingsAtLaunch
    @AppStorage(AppBehaviorPreferenceKeys.refreshCadence, store: MenuBarDisplaySettings.sharedDefaults) private var refreshCadence = AppBehaviorSettings.defaultRefreshCadence.rawValue
    @AppStorage(AppLanguagePreferenceKeys.selectedLanguage, store: MenuBarDisplaySettings.sharedDefaults) private var selectedLanguage = AppLanguage.system.rawValue
    @AppStorage(UsageNotificationPreferenceKeys.notifiesWhenDepleted, store: MenuBarDisplaySettings.sharedDefaults) private var notifiesWhenDepleted = UsageNotificationSettings.defaultNotifiesWhenDepleted
    @AppStorage(UsageNotificationPreferenceKeys.notifiesWhenLow, store: MenuBarDisplaySettings.sharedDefaults) private var notifiesWhenLow = UsageNotificationSettings.defaultNotifiesWhenLow
    @AppStorage(UsageNotificationPreferenceKeys.notifiesWhenReset, store: MenuBarDisplaySettings.sharedDefaults) private var notifiesWhenReset = UsageNotificationSettings.defaultNotifiesWhenReset
    @AppStorage(UsageNotificationPreferenceKeys.lowRemainingThreshold, store: MenuBarDisplaySettings.sharedDefaults) private var lowRemainingThreshold = UsageNotificationSettings.defaultLowRemainingThreshold
    @AppStorage(UsageCelebrationPreferenceKeys.resetOption, store: MenuBarDisplaySettings.sharedDefaults) private var resetCelebrationOption = UsageResetCelebrationOption.off.rawValue
    @AppStorage(UsageAutomationPreferenceKeys.startsSessionAfterReset, store: MenuBarDisplaySettings.sharedDefaults) private var startsSessionAfterReset = false
    @AppStorage(CodexRadarPreferenceKeys.isEnabled, store: MenuBarDisplaySettings.sharedDefaults) private var codexRadarEnabled = CodexRadarSettings.defaultIsEnabled
    @AppStorage(CodexRadarPreferenceKeys.source, store: MenuBarDisplaySettings.sharedDefaults) private var codexRadarSource = CodexRadarSettings.defaultSource.rawValue
    @AppStorage(CodexRadarPreferenceKeys.showsOtherModels, store: MenuBarDisplaySettings.sharedDefaults) private var codexRadarShowsOtherModels = CodexRadarSettings.defaultShowsOtherModels
    @AppStorage(CodexRadarPreferenceKeys.showsScoreChart, store: MenuBarDisplaySettings.sharedDefaults) private var codexRadarShowsScoreChart = CodexRadarSettings.defaultShowsScoreChart
    @AppStorage(GeminiModelsPreferenceKeys.isEnabled, store: MenuBarDisplaySettings.sharedDefaults) private var geminiModelsEnabled = GeminiModelsSettings.defaultIsEnabled
    @AppStorage(GeminiModelsPreferenceKeys.model, store: MenuBarDisplaySettings.sharedDefaults) private var geminiModel = GeminiModelsSettings.defaultModel.rawValue
    @AppStorage(GeminiModelsPreferenceKeys.dataSource, store: MenuBarDisplaySettings.sharedDefaults) private var geminiDataSource = GeminiModelsDataSource.legacy.rawValue
    @AppStorage(GeminiModelsPreferenceKeys.showsInPopover, store: MenuBarDisplaySettings.sharedDefaults) private var geminiShowsInPopover = GeminiModelsSettings.defaultShowsInPopover
    @AppStorage(GeminiModelsPreferenceKeys.showsInMenuBar, store: MenuBarDisplaySettings.sharedDefaults) private var geminiShowsInMenuBar = GeminiModelsSettings.defaultShowsInMenuBar
    @AppStorage(SurfaceAppearancePreferenceKeys.appearanceMode, store: MenuBarDisplaySettings.sharedDefaults) private var surfaceAppearanceMode = SurfaceAppearanceSettings.defaultAppearanceMode.rawValue
    @AppStorage(SurfaceAppearancePreferenceKeys.cardOpacity, store: MenuBarDisplaySettings.sharedDefaults) private var surfaceCardOpacity = SurfaceAppearanceSettings.defaultCardOpacity
    @AppStorage(SurfaceAppearancePreferenceKeys.glassStyle, store: MenuBarDisplaySettings.sharedDefaults) private var surfaceGlassStyle = SurfaceAppearanceSettings.defaultGlassStyle.rawValue

    @AppStorage(MenuBarPreferenceKeys.layoutDensity, store: MenuBarDisplaySettings.sharedDefaults) private var layoutDensity = MenuBarDisplaySettings.defaultLayoutDensity.rawValue
    @AppStorage(MenuBarPreferenceKeys.itemSpacing, store: MenuBarDisplaySettings.sharedDefaults) private var itemSpacing = MenuBarDisplaySettings.defaultItemSpacing
    @AppStorage(MenuBarPreferenceKeys.rowSpacing, store: MenuBarDisplaySettings.sharedDefaults) private var rowSpacing = MenuBarDisplaySettings.defaultRowSpacing
    @AppStorage(MenuBarPreferenceKeys.numberFontSize, store: MenuBarDisplaySettings.sharedDefaults) private var numberFontSize = MenuBarDisplaySettings.defaultNumberFontSize
    @AppStorage(MenuBarPreferenceKeys.numberFontWeight, store: MenuBarDisplaySettings.sharedDefaults) private var numberFontWeight = MenuBarDisplaySettings.defaultNumberFontWeight.rawValue
    @AppStorage(MenuBarPreferenceKeys.goodColorHex, store: MenuBarDisplaySettings.sharedDefaults) private var goodColorHex = MenuBarDisplaySettings.defaultGoodColorHex
    @AppStorage(MenuBarPreferenceKeys.warningColorHex, store: MenuBarDisplaySettings.sharedDefaults) private var warningColorHex = MenuBarDisplaySettings.defaultWarningColorHex
    @AppStorage(MenuBarPreferenceKeys.dangerColorHex, store: MenuBarDisplaySettings.sharedDefaults) private var dangerColorHex = MenuBarDisplaySettings.defaultDangerColorHex
    @AppStorage(MenuBarPreferenceKeys.showsPercentSymbol, store: MenuBarDisplaySettings.sharedDefaults) private var showsPercentSymbol = MenuBarDisplaySettings.defaultShowsPercentSymbol
    @AppStorage(MenuBarPreferenceKeys.showsHookActivityLight, store: MenuBarDisplaySettings.sharedDefaults) private var showsHookActivityLight = MenuBarDisplaySettings.defaultShowsHookActivityLight
    @AppStorage(MenuBarPreferenceKeys.hookActivityIndicatorStyle, store: MenuBarDisplaySettings.sharedDefaults) private var hookActivityIndicatorStyle = MenuBarDisplaySettings.defaultHookActivityIndicatorStyle.rawValue
    @AppStorage(MenuBarPreferenceKeys.weeklyProgressWorkDays, store: MenuBarDisplaySettings.sharedDefaults) private var weeklyProgressWorkDays = MenuBarDisplaySettings.defaultWeeklyProgressWorkDays

    @AppStorage(WidgetDisplayPreferenceKeys.contentMode, store: MenuBarDisplaySettings.sharedDefaults) private var widgetContentMode = WidgetDisplaySettings.defaultContentMode.rawValue
    @AppStorage(WidgetDisplayPreferenceKeys.showsResetTime, store: MenuBarDisplaySettings.sharedDefaults) private var widgetShowsResetTime = WidgetDisplaySettings.defaultShowsResetTime
    @AppStorage(WidgetDisplayPreferenceKeys.showsPaceComparison, store: MenuBarDisplaySettings.sharedDefaults) private var widgetShowsPaceComparison = WidgetDisplaySettings.defaultShowsPaceComparison
    @AppStorage(WidgetDisplayPreferenceKeys.showsLastSync, store: MenuBarDisplaySettings.sharedDefaults) private var widgetShowsLastSync = WidgetDisplaySettings.defaultShowsLastSync
    @AppStorage(WidgetDisplayPreferenceKeys.showsPlanLabel, store: MenuBarDisplaySettings.sharedDefaults) private var widgetShowsPlanLabel = WidgetDisplaySettings.defaultShowsPlanLabel

    @AppStorage(PopoverPreferenceKeys.showsPaceComparison, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsPaceComparison = PopoverDisplaySettings.defaultShowsPaceComparison
    @AppStorage(PopoverPreferenceKeys.showsProfileOverview, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsProfileOverview = PopoverDisplaySettings.defaultShowsProfileOverview
    @AppStorage(PopoverPreferenceKeys.showsTokenActivity, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsTokenActivity = PopoverDisplaySettings.defaultShowsTokenActivity
    @AppStorage(PopoverPreferenceKeys.showsActivityInsights, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsActivityInsights = PopoverDisplaySettings.defaultShowsActivityInsights
    @AppStorage(PopoverPreferenceKeys.showsTopInvocations, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsTopInvocations = PopoverDisplaySettings.defaultShowsTopInvocations
    @AppStorage(PopoverPreferenceKeys.showsAnalytics, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsAnalytics = PopoverDisplaySettings.defaultShowsAnalytics
    @AppStorage(PopoverPreferenceKeys.showsSyncDetails, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsSyncDetails = PopoverDisplaySettings.defaultShowsSyncDetails
    @AppStorage(PopoverPreferenceKeys.showsResetCredits, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsResetCredits = PopoverDisplaySettings.defaultShowsResetCredits
    @AppStorage(PopoverPreferenceKeys.showsLocalOverview, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsLocalOverview = PopoverDisplaySettings.defaultShowsLocalOverview
    @AppStorage(PopoverPreferenceKeys.showsLocalTrend, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsLocalTrend = PopoverDisplaySettings.defaultShowsLocalTrend
    @AppStorage(PopoverPreferenceKeys.showsLocalProjects, store: MenuBarDisplaySettings.sharedDefaults) private var popoverShowsLocalProjects = PopoverDisplaySettings.defaultShowsLocalProjects
    @AppStorage(PopoverPreferenceKeys.resetTimeDisplayStyle, store: MenuBarDisplaySettings.sharedDefaults) private var popoverResetTimeDisplayStyle = PopoverDisplaySettings.defaultResetTimeDisplayStyle.rawValue

    @ObservedObject private var powertoolsStore = AntigravityPowertoolsStore.shared
    @State private var powertoolsPeriod = PowertoolsUsagePeriod.today
    @State private var selectedPane = Pane.general
    @State private var configurationInfo = CodexConfigurationInfo.current()
    @State private var previewSnapshot: UsageSnapshot?
    @State private var cliPreviewSnapshot: GeminiModelsSnapshot?
    @State private var cliPreviewError: String?
    @State private var cliLastCheckedAt: Date?
    @State private var cliIsRefreshing = false
    @State private var statuslineInstallation = AntigravityStatuslineInstaller.status()
    @State private var statuslineInstallationMessage: String?
    @State private var launchAtLoginEnabled = false
    @State private var launchAtLoginError: String?
    @State private var cacheActionMessage: String?
    @State private var activityInstallationMessage: String?
    @State private var activityHookInstalled = CodexActivityHookInstaller.isInstalled()
    @State private var menuBarLayoutChoice = MenuBarLayoutChoice.custom
    @State private var menuBarLayout = MenuBarLayoutStore.load()
    @State private var explicitlyUsesCustomColors = false
    @Environment(\.colorScheme) private var systemColorScheme
    private let hookActivityURL = CodexHookActivityLocation.activityURL()

    /// 使用应用级 Sparkle 控制器，确保设置页关闭后后台检查仍继续工作。
    private var updater: SPUUpdater {
        AppUpdater.shared.controller.updater
    }

    var body: some View {
        themedContent
    }

    /// 设置窗口统一应用语言、配色和整行可点击的折叠样式。
    private var themedContent: some View {
        let mode = currentSurfaceAppearanceSettings.appearanceMode
        let language = AppLanguage(rawValue: selectedLanguage) ?? .system
        return content
            .environment(\.locale, language.locale)
            .preferredColorScheme(mode.colorScheme)
            .disclosureGroupStyle(SettingsDisclosureGroupStyle())
    }

    /// 当前选择直接参与视图渲染，确保切换语言时侧栏和窗口标题同步刷新。
    private var activeLanguage: AppLanguage {
        AppLanguage(rawValue: selectedLanguage) ?? .system
    }

    /// 翻译设置页直接展示的文案，避免依赖偏好存储的再次读取。
    private func localized(_ key: String) -> String {
        AppLocalization.string(key, language: activeLanguage)
    }

    /// 使用明确的侧栏和正文层级承载设置页，避免 SwiftUI 分栏额外覆盖 AppKit 材质。
    private var content: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: SettingsPanelLayout.sidebarWidth)
                .background {
                    Color.primary.opacity(0.055)
                        .ignoresSafeArea()
                }

            contentPane
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background {
                    SettingsDetailMaterialBackground()
                        .ignoresSafeArea()
                }
        }
        .background {
            ZStack {
                SettingsWindowGlassBackground(style: currentSurfaceAppearanceSettings.glassStyle)
                (systemColorScheme == .dark ? Color.black : Color.white)
                    .opacity(SurfaceAppearanceSettings.normalizedCardOpacity(surfaceCardOpacity))
            }
            .ignoresSafeArea()
        }
        .frame(
            minWidth: 800,
            idealWidth: SettingsPanelLayout.windowWidth,
            minHeight: 560,
            idealHeight: SettingsPanelLayout.windowHeight
        )
        .onAppear {
            normalizeStoredSettings()
            updateLaunchAtLoginState()
            configurationInfo = CodexConfigurationInfo.current()
            loadPreviewSnapshot()
            // CLI/Powertools 检查由 SettingsWindowPresenter 的真实显示入口发起，视图出现和重绘不重复读文件。
            menuBarLayoutChoice = MenuBarLayoutChoice.matching(settings: currentSettings)
            menuBarLayout = MenuBarLayoutStore.load()
        }
        .onChange(of: selectedLanguage) { _, _ in
            NSApp.keyWindow?.title = localized("CodexMeter 设置")
        }
        .onReceive(NotificationCenter.default.publisher(for: .usageSnapshotDidChange)) { _ in
            loadPreviewSnapshot()
        }
        .onReceive(NotificationCenter.default.publisher(for: .antigravityCLIStatuslineDidChange)) { notification in
            let selected = GeminiModelsSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
            cliPreviewSnapshot = selected.usesCLIStatusline ? notification.object as? GeminiModelsSnapshot : nil
            cliPreviewError = selected.usesCLIStatusline ? notification.userInfo?["error"] as? String : nil
            cliLastCheckedAt = selected.usesCLIStatusline ? notification.userInfo?["checkedAt"] as? Date : nil
            cliIsRefreshing = selected.usesCLIStatusline ? (notification.userInfo?["isRefreshing"] as? Bool ?? false) : false
        }
    }

    /// 从普通图片资源读取当前明暗模式图标，避免非默认 App Icon Set 被构建缓存替换。
    private var settingsApplicationIcon: NSImage {
        let mode = currentSurfaceAppearanceSettings.appearanceMode
        let resourceName = mode.appIconResourceName(systemColorScheme: systemColorScheme)
        return NSImage(named: NSImage.Name(resourceName)) ?? NSApplication.shared.applicationIconImage
    }

    /// 原生侧栏展示功能和供应商入口，底部版本入口始终可见并可跳转到关于页。
    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: sidebarSelection) {
                ForEach(Pane.allCases) { pane in
                    Label {
                        Text(localized(pane.title))
                    } icon: {
                        if pane == .gemini || pane == .openCodeGo {
                            Image(pane == .openCodeGo ? "OpenCodeIcon" : "AntigravityIcon")
                                .resizable()
                                .renderingMode(.template)
                                .scaledToFit()
                                .frame(width: 18, height: 18)
                        } else {
                            Image(systemName: pane.symbolName)
                        }
                    }
                        .font(.system(size: 13))
                        .padding(.leading, 6)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .tag(pane)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            Divider()

            Button {
                selectedPane = .about
            } label: {
                HStack(spacing: 9) {
                    Image(nsImage: settingsApplicationIcon)
                        .resizable()
                        .frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text(AppVersionDisplay.text())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .buttonStyle(.plain)
            .help(localized("打开关于"))
        }
    }

    /// List 使用可空选择以支持系统侧栏语义，清空选择时仍保留当前页面。
    private var sidebarSelection: Binding<Pane?> {
        Binding(
            get: { selectedPane },
            set: { pane in
                if let pane {
                    selectedPane = pane
                }
            }
        )
    }

    /// 按侧栏选择展示独立设置页，供应商凭据不混入 Codex 的连接配置。
    @ViewBuilder
    private var contentPane: some View {
        switch selectedPane {
        case .general:
            generalPane
        case .notifications:
            notificationsPane
        case .menuBar:
            menuBarPane
        case .popover:
            popoverPane
        case .widget:
            widgetPane
        case .codex:
            codexPane
        case .gemini:
            geminiPane
        case .openCodeGo:
            OpenCodeGoSettingsView()
        case .about:
            aboutPane
        }
    }

    /// 通用页集中系统行为与全局外观，低频微调收进原生折叠组。
    private var generalPane: some View {
        Form {
            Section(AppLocalization.string("系统")) {
                SettingsPickerRow(
                    title: "语言",
                    subtitle: "更改后立即应用；部分系统文案在重新启动后生效。",
                    selection: appLanguageBinding,
                    options: AppLanguage.allCases.map { ($0.rawValue, $0.title) }
                )
                SettingsToggleRow(
                    title: "登录时启动",
                    subtitle: "登录 macOS 后自动启动菜单栏用量组件。",
                    isOn: launchAtLoginBinding
                )

                if let launchAtLoginError {
                    Label(launchAtLoginError, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }

                SettingsPickerRow(
                    title: "刷新频率",
                    subtitle: "手动模式只在点击下拉面板里的刷新按钮时请求接口。",
                    selection: appBehaviorBinding($refreshCadence, key: AppBehaviorPreferenceKeys.refreshCadence),
                    options: UsageRefreshCadence.allCases.map { ($0.rawValue, $0.title) }
                )
                SettingsPickerRow(
                    title: "界面外观",
                    subtitle: "自动会跟随系统；浅色和深色会强制所有浮层使用对应配色。",
                    selection: surfaceAppearanceBinding(
                        $surfaceAppearanceMode,
                        key: SurfaceAppearancePreferenceKeys.appearanceMode
                    ),
                    options: SurfaceAppearanceMode.allCases.map { ($0.rawValue, $0.title) }
                )
            }

            Section(AppLocalization.string("外观")) {
                SettingsPreferenceRow(title: "状态颜色", subtitle: "选择三档余量状态的配色方案。") {
                    Picker("", selection: colorPresetBinding) {
                        ForEach(MenuBarColorPreset.allCases) { preset in
                            Text(AppLocalization.string(preset.title)).tag(Optional(preset))
                        }
                        Text(AppLocalization.string("自定义")).tag(Optional<MenuBarColorPreset>.none)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }

                if showsCustomColorControls {
                    ColorHexPicker(title: "充足", hex: menuBarBinding($goodColorHex, key: MenuBarPreferenceKeys.goodColorHex))
                    ColorHexPicker(title: "偏低", hex: menuBarBinding($warningColorHex, key: MenuBarPreferenceKeys.warningColorHex))
                    ColorHexPicker(title: "紧张", hex: menuBarBinding($dangerColorHex, key: MenuBarPreferenceKeys.dangerColorHex))
                }

                DisclosureGroup(AppLocalization.string("更多选项")) {
                    SettingsToggleRow(
                        title: "启动时打开设置",
                        subtitle: "应用启动后自动显示设置窗口；关闭后仍可从菜单栏进入。",
                        isOn: appBehaviorBinding(
                            $opensSettingsAtLaunch,
                            key: AppBehaviorPreferenceKeys.opensSettingsAtLaunch
                        )
                    )

                    SettingsPreferenceRow(
                        title: "组件透明度",
                        subtitle: "统一控制菜单栏下拉面板、主窗口和小组件背景的透明程度。"
                    ) {
                        HStack(spacing: 10) {
                            Slider(
                                value: $surfaceCardOpacity,
                                in: SurfaceAppearanceSettings.cardOpacityRange,
                                onEditingChanged: { isEditing in
                                    if !isEditing {
                                        notifySurfaceAppearanceChanged()
                                    }
                                }
                            )
                            Text("\(Int((surfaceCardOpacity * 100).rounded()))%")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 42, alignment: .trailing)
                        }
                        .frame(width: 180)
                    }

                    SettingsPickerRow(
                        title: "玻璃样式",
                        subtitle: "选择原生玻璃的标准或清透样式。",
                        selection: surfaceAppearanceBinding(
                            $surfaceGlassStyle,
                            key: SurfaceAppearancePreferenceKeys.glassStyle
                        ),
                        options: SurfaceGlassStyle.allCases.map { ($0.rawValue, $0.title) }
                    )

                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// 通知页只提供已有用量快照可以可靠判断的提醒，避免展示无实际交付能力的开关。
    private var notificationsPane: some View {
        Form {
            Section(AppLocalization.string("用量提醒")) {
                SettingsToggleRow(
                    title: "额度耗尽提醒",
                    subtitle: "Codex 或 Antigravity 的 5 小时或 7 天窗口剩余降至 0% 时发送系统通知。",
                    isOn: usageNotificationBinding(
                        $notifiesWhenDepleted,
                        key: UsageNotificationPreferenceKeys.notifiesWhenDepleted
                    )
                )
                SettingsToggleRow(
                    title: "低额度提醒",
                    subtitle: "Codex 或 Antigravity 剩余额度首次降到设定阈值时发送一次系统通知。",
                    isOn: usageNotificationBinding(
                        $notifiesWhenLow,
                        key: UsageNotificationPreferenceKeys.notifiesWhenLow
                    )
                )
                if notifiesWhenLow {
                    SettingsPreferenceRow(title: "提醒阈值", subtitle: "额度恢复到阈值以上后，下一次下降会再次提醒。") {
                        Picker("", selection: $lowRemainingThreshold) {
                            Text("5%").tag(5)
                            Text("10%").tag(10)
                            Text("15%").tag(15)
                            Text("20%").tag(20)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                }
            }

            Section(AppLocalization.string("自动化")) {
                SettingsToggleRow(
                    title: "重置后启动下一周期",
                    subtitle: "Codex 的 5 小时额度重置后自动发送一次 ok，让下一周期立即开始计时。",
                    isOn: $startsSessionAfterReset
                )
            }

            Section(AppLocalization.string("庆祝")) {
                SettingsToggleRow(
                    title: "重置通知",
                    subtitle: "Codex 或 Antigravity 的 5 小时或 7 天窗口重置时发送系统通知，并标明产品和窗口。",
                    isOn: usageNotificationBinding(
                        $notifiesWhenReset,
                        key: UsageNotificationPreferenceKeys.notifiesWhenReset
                    )
                )
                SettingsPickerRow(
                    title: "重置时播放彩带",
                    subtitle: "额度重置时播放全屏彩带。",
                    selection: $resetCelebrationOption,
                    options: UsageResetCelebrationOption.allCases.map { ($0.rawValue, $0.title) }
                )
                SettingsActionRow(
                    title: "播放彩带",
                    subtitle: "临时入口：按上方选择预览对应彩带。",
                    systemImage: "party.popper"
                ) {
                    NotificationCenter.default.post(
                        name: .playUsageResetConfettiPreview,
                        object: UsageResetCelebrationOption(rawValue: resetCelebrationOption)
                    )
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// 关于页沿用系统分组表单，让窗口缩放时的内容宽度与其他设置页一致。
    private var aboutPane: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: settingsApplicationIcon)
                        .resizable()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text("CodexMeter")
                            .font(.title2.weight(.bold))
                        Text(AppVersionDisplay.text())
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(AppLocalization.string("让 Codex 剩余额度、重置时间和使用节奏一眼可见。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

            }
            .listRowBackground(Color.clear)

            Section(AppLocalization.string("更新")) {
                SettingsToggleRow(
                    title: "自动检查更新",
                    subtitle: "",
                    isOn: automaticallyChecksForUpdatesBinding
                )

                HStack(spacing: 12) {
                    Text(updateStatusText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    CheckForUpdatesView(updater: updater)
                }
            }

            Section(AppLocalization.string("链接")) {
                Link(destination: URL(string: "https://github.com/jinsihou19/CodexMeter")!) {
                    Label(AppLocalization.string("GitHub 项目主页"), systemImage: "chevron.left.forwardslash.chevron.right")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                Link(destination: URL(string: "https://github.com/jinsihou19/CodexMeter/releases")!) {
                    Label(AppLocalization.string("版本发布记录"), systemImage: "shippingbox")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                Link(destination: URL(string: "https://github.com/jinsihou19/CodexMeter/issues")!) {
                    Label(AppLocalization.string("反馈问题"), systemImage: "exclamationmark.bubble")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// 把 Sparkle 的自动检查设置直接桥接到开关，沿用其持久化和更新周期管理。
    private var automaticallyChecksForUpdatesBinding: Binding<Bool> {
        Binding(
            get: { updater.automaticallyChecksForUpdates },
            set: { updater.automaticallyChecksForUpdates = $0 }
        )
    }

    /// 关于页只展示当前状态或新版版本号，不暴露更新实现细节。
    private var updateStatusText: String {
        if let version = AppUpdater.shared.availableVersion {
            return "\(AppLocalization.string("发现新版本")) \(version)"
        }
        return AppVersionDisplay.text()
    }

    /// 菜单栏页集中配置内容、项目顺序和项目内堆叠。
    private var menuBarPane: some View {
        Form {
            Section {
                MenuBarLayoutEditor(
                    layout: $menuBarLayout,
                    onChange: saveMenuBarLayout,
                    settings: currentSettings,
                    snapshot: previewSnapshot,
                    geminiSettings: GeminiModelsSettings(defaults: MenuBarDisplaySettings.sharedDefaults),
                    geminiSnapshot: displayedGeminiPreview
                )
            }

            Section(AppLocalization.string("显示内容")) {
                SettingsPickerRow(
                    title: "活动样式",
                    subtitle: "自动会按状态切换；固定样式会一直使用选中的系统符号。",
                    selection: activityStyleBinding,
                    options: HookActivityIndicatorStyle.allCases.map { ($0.rawValue, $0.title) }
                )
                if currentSettings.showsHookActivityLight {
                    SettingsPreferenceRow(
                        title: "活动钩子",
                        subtitle: activityHookInstalled
                            ? "请在 Codex 的 /hooks → 用户配置中信任命令含 --codexmeter-activity-hook 的 10 个钩子，再开始新回合；已有配置已备份。"
                            : "所有项目通用，无需复制脚本或手动启动服务。"
                    ) {
                        if activityHookInstalled {
                            Text(localized("已安装"))
                                .foregroundStyle(.secondary)
                        } else {
                            Button(localized("安装"), action: installActivityHook)
                                .controlSize(.small)
                        }
                    }
                    if let activityInstallationMessage {
                        Text(activityInstallationMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section(AppLocalization.string("文字排版")) {
                SettingsPreferenceRow(title: "文字排版", subtitle: "字号、字重和间距只影响布局项目的视觉密度。") {
                    Picker("", selection: menuBarLayoutChoiceBinding) {
                        ForEach(MenuBarLayoutChoice.allCases) { choice in
                            Text(AppLocalization.string(choice.title)).tag(choice)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                if menuBarLayoutChoice == .custom {
                    SettingsToggleRow(
                        title: "显示百分号",
                        subtitle: "关闭后只显示数字，适合菜单栏空间很紧张时使用。",
                        isOn: menuBarBinding($showsPercentSymbol, key: MenuBarPreferenceKeys.showsPercentSymbol)
                    )
                    if usesMultilineMenuBarDisplay {
                        DensitySettingRow(layoutDensity: menuBarBinding($layoutDensity, key: MenuBarPreferenceKeys.layoutDensity))
                        SliderSettingRow(
                            title: "项目间距",
                            value: menuBarBinding($itemSpacing, key: MenuBarPreferenceKeys.itemSpacing),
                            range: 0...8,
                            step: 0.5,
                            suffix: "pt"
                        )
                        SliderSettingRow(
                            title: "两行行距",
                            value: menuBarBinding($rowSpacing, key: MenuBarPreferenceKeys.rowSpacing),
                            range: -5...0,
                            step: 0.5,
                            suffix: "pt"
                        )
                    }
                    SliderSettingRow(
                        title: "数字字号",
                        value: menuBarBinding($numberFontSize, key: MenuBarPreferenceKeys.numberFontSize),
                        range: 7...13,
                        step: 0.5,
                        suffix: "pt"
                    )
                    SettingsPreferenceRow(title: "数字字重", subtitle: "控制菜单栏读数的视觉重量。") {
                        Picker("", selection: menuBarBinding($numberFontWeight, key: MenuBarPreferenceKeys.numberFontWeight)) {
                            ForEach(MenuBarNumberFontWeight.allCases) { weight in
                                Text(AppLocalization.string(weight.title)).tag(weight.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                }
            }

        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear(perform: refreshActivityHookInstallation)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshActivityHookInstallation()
        }
    }

    /// 小组件页只展示用户可配置项，不暴露时间线与缓存文件等实现信息。
    private var widgetPane: some View {
        Form {
            Section(AppLocalization.string("小组件内容")) {
                SettingsPickerRow(
                    title: "显示内容",
                    subtitle: "跟随菜单栏会复用菜单栏的 5 小时 / 7 天窗口选择。",
                    selection: widgetBinding($widgetContentMode, key: WidgetDisplayPreferenceKeys.contentMode),
                    options: WidgetContentMode.allCases.map { ($0.rawValue, $0.title) }
                )
                SettingsToggleRow(
                    title: "显示重置时间",
                    subtitle: "在每行额度旁显示距离窗口重置还有多久。",
                    isOn: widgetBinding($widgetShowsResetTime, key: WidgetDisplayPreferenceKeys.showsResetTime)
                )
                SettingsToggleRow(
                    title: "显示预期消耗速度",
                    subtitle: "在每个窗口下显示节奏偏差，以及预计耗尽或持续到重置。",
                    isOn: widgetBinding($widgetShowsPaceComparison, key: WidgetDisplayPreferenceKeys.showsPaceComparison)
                )
                SettingsToggleRow(
                    title: "显示最近同步",
                    subtitle: "在底部显示最近一次成功读取的时间。",
                    isOn: widgetBinding($widgetShowsLastSync, key: WidgetDisplayPreferenceKeys.showsLastSync)
                )
                SettingsToggleRow(
                    title: "显示账户摘要",
                    subtitle: "在标题栏右侧显示账户邮箱和可读套餐标签。",
                    isOn: widgetBinding($widgetShowsPlanLabel, key: WidgetDisplayPreferenceKeys.showsPlanLabel)
                )
            }

        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// 下拉面板按额度、云端数据、本机消耗、雷达和显示分组，明确云端与本机数据边界。
    private var popoverPane: some View {
        Form {
            Section(AppLocalization.string("额度与用量")) {
                SettingsToggleRow(
                    title: "显示用量速度",
                    subtitle: "展示当前用量相对预期节奏是偏快还是有余量。",
                    isOn: popoverBinding(
                        $popoverShowsPaceComparison,
                        key: PopoverPreferenceKeys.showsPaceComparison
                    )
                )
                SettingsPreferenceRow(
                    title: "工作日刻度线",
                    subtitle: "用于每周用量条刻度和节奏计算；选择无时不显示预期消耗。"
                ) {
                    Picker(
                        "",
                        selection: menuBarBinding(
                            $weeklyProgressWorkDays,
                            key: MenuBarPreferenceKeys.weeklyProgressWorkDays
                        )
                    ) {
                        Text(AppLocalization.string("无")).tag(0)
                        Text(AppLocalization.string("4 天")).tag(4)
                        Text(AppLocalization.string("5 天")).tag(5)
                        Text(AppLocalization.string("7 天")).tag(7)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }
                SettingsToggleRow(
                    title: "显示额度重置卡",
                    subtitle: "在额度与用量中显示可用重置卡数量和到期时间。",
                    isOn: popoverResetCreditsBinding
                )
                SettingsPickerRow(
                    title: "重置时间",
                    subtitle: "倒计时适合快速扫读，具体时间适合规划任务开始时间。",
                    selection: popoverBinding(
                        $popoverResetTimeDisplayStyle,
                        key: PopoverPreferenceKeys.resetTimeDisplayStyle
                    ),
                    options: ResetTimeDisplayStyle.allCases.map { ($0.rawValue, $0.title) }
                )
            }

            Section(AppLocalization.string("云端数据")) {
                SettingsToggleRow(
                    title: "显示云端概览",
                    subtitle: "展示累计 Token、峰值、最长任务和连续天数。",
                    isOn: popoverBinding(
                        $popoverShowsProfileOverview,
                        key: PopoverPreferenceKeys.showsProfileOverview
                    )
                )
                SettingsToggleRow(
                    title: "显示 Token 活动",
                    subtitle: "展示每日、每周和累计 Token 活动柱状图。",
                    isOn: popoverBinding($popoverShowsTokenActivity, key: PopoverPreferenceKeys.showsTokenActivity)
                )
                SettingsToggleRow(
                    title: "显示活动洞察",
                    subtitle: "展示快速模式、推理强度、技能和会话统计。",
                    isOn: popoverBinding(
                        $popoverShowsActivityInsights,
                        key: PopoverPreferenceKeys.showsActivityInsights
                    )
                )
                SettingsToggleRow(
                    title: "显示最常用插件",
                    subtitle: "展示最近统计里最常用的插件或技能。",
                    isOn: popoverBinding($popoverShowsTopInvocations, key: PopoverPreferenceKeys.showsTopInvocations)
                )
                SettingsToggleRow(
                    title: "显示分析",
                    subtitle: "展示套餐用量、模型轮次和工具调用趋势。",
                    isOn: popoverBinding($popoverShowsAnalytics, key: PopoverPreferenceKeys.showsAnalytics)
                )
            }

            Section(AppLocalization.string("本机消耗与成本")) {
                SettingsToggleRow(
                    title: "显示概览",
                    subtitle: "展示本机 Token、费用构成和项目消耗排行。",
                    isOn: popoverBinding(
                        $popoverShowsLocalOverview,
                        key: PopoverPreferenceKeys.showsLocalOverview
                    )
                )
                SettingsToggleRow(
                    title: "显示趋势",
                    subtitle: "展示可切换每日、每周和累计口径的热力图。",
                    isOn: popoverBinding(
                        $popoverShowsLocalTrend,
                        key: PopoverPreferenceKeys.showsLocalTrend
                    )
                )
                SettingsToggleRow(
                    title: "显示项目",
                    subtitle: "展示任务分类、进度和最近任务。",
                    isOn: popoverBinding(
                        $popoverShowsLocalProjects,
                        key: PopoverPreferenceKeys.showsLocalProjects
                    )
                )

            }

            Section(AppLocalization.string("降智雷达")) {
                SettingsToggleRow(
                    title: "开启降智雷达",
                    subtitle: AppLocalization.usesEnglish()
                        ? "Show three-task radar scores or model IQ from the selected source."
                        : "读取所选公开数据源，展示雷达分或模型 IQ。",
                    isOn: codexRadarBinding($codexRadarEnabled, key: CodexRadarPreferenceKeys.isEnabled)
                )
                if codexRadarEnabled {
                    SettingsPickerRow(
                        title: "数据源",
                        subtitle: "不同来源的评分口径独立，不应直接横向比较。",
                        selection: codexRadarBinding($codexRadarSource, key: CodexRadarPreferenceKeys.source),
                        options: CodexRadarSource.allCases.map { ($0.rawValue, $0.title) }
                    )
                    if currentCodexRadarSettings.source.supportsOtherModels {
                        SettingsToggleRow(
                            title: "显示其他模型智商",
                            subtitle: "默认关闭；开启后显示该来源排名靠前的非 GPT 模型。",
                            isOn: codexRadarBinding(
                                $codexRadarShowsOtherModels,
                                key: CodexRadarPreferenceKeys.showsOtherModels
                            )
                        )
                    }
                    if currentCodexRadarSettings.source.supportsScoreHistory {
                        SettingsToggleRow(
                            title: "显示分值折线图",
                            subtitle: AppLocalization.usesEnglish()
                                ? "Off by default; show at most three days of score history."
                                : "默认关闭；开启后最多展示三天的历史分值。",
                            isOn: codexRadarScoreChartBinding
                        )
                    }
                }
            }

            Section(AppLocalization.string("显示")) {
                SettingsToggleRow(
                    title: "显示同步详情",
                    subtitle: "展示限制状态和最近同步时间。",
                    isOn: popoverBinding($popoverShowsSyncDetails, key: PopoverPreferenceKeys.showsSyncDetails)
                )
            }

        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// Gemini 页保存独立展示偏好，并用共享额度卡呈现随快照更新的实际使用进度。
    private var geminiPane: some View {
        Form {
            Section {
                SettingsToggleRow(
                    title: "启用 Antigravity",
                    subtitle: "以独立配置显示 Antigravity 模型配额。",
                    isOn: geminiBinding(
                        $geminiModelsEnabled,
                        key: GeminiModelsPreferenceKeys.isEnabled
                    )
                )
                SettingsPickerRow(
                    title: "数据来源",
                    subtitle: "CLI Statusline 通过已登录的官方 agy CLI 自动刷新实时额度，也兼容终端 Statusline 回调。",
                    selection: geminiBinding($geminiDataSource, key: GeminiModelsPreferenceKeys.dataSource),
                    options: ([GeminiModelsDataSource.legacy, .cliStatusline] + (geminiDataSource == GeminiModelsDataSource.unavailable.rawValue ? [.unavailable] : [])).map { ($0.rawValue, $0.title) }
                )
                SettingsPickerRow(
                    title: "模型配额组",
                    subtitle: "选择菜单和下拉面板展示的配额模型组。",
                    selection: geminiBinding($geminiModel, key: GeminiModelsPreferenceKeys.model),
                    options: GeminiModelOption.allCases.map { ($0.rawValue, $0.title) }
                )
                SettingsToggleRow(
                    title: "显示在下拉面板",
                    subtitle: "在下拉面板中展示 Antigravity 配额卡片。",
                    isOn: geminiBinding(
                        $geminiShowsInPopover,
                        key: GeminiModelsPreferenceKeys.showsInPopover
                    )
                )
                SettingsToggleRow(
                    title: "显示在菜单栏",
                    subtitle: "在菜单栏中显示当前配额模型组。",
                    isOn: geminiBinding(
                        $geminiShowsInMenuBar,
                        key: GeminiModelsPreferenceKeys.showsInMenuBar
                    )
                )
            }

            if geminiDataSource == GeminiModelsDataSource.cliStatusline.rawValue {
                statuslineSetupSection
            }

            if geminiModelsEnabled {
                Section {
                    if geminiDataSource == GeminiModelsDataSource.cliStatusline.rawValue {
                        HStack {
                            Text(antigravityText("实时配额预览", "Live quota preview"))
                                .font(.callout.weight(.medium))
                            Spacer()
                            if cliIsRefreshing {
                                ProgressView().controlSize(.small)
                            }
                            Button(antigravityText("立即刷新额度", "Refresh quota now")) {
                                NotificationCenter.default.post(
                                    name: .antigravityCLIStatuslineRefreshRequested,
                                    object: nil,
                                    userInfo: ["forceActive": true]
                                )
                            }
                            .disabled(cliIsRefreshing)
                        }
                    }
                    GeminiModelsSection(
                        geminiSettings: GeminiModelsSettings(defaults: MenuBarDisplaySettings.sharedDefaults),
                        displaySettings: currentSettings,
                        showsPaceComparison: currentPopoverSettings.showsPaceComparison,
                        snapshot: displayedGeminiPreview,
                        errorMessage: geminiDataSource == GeminiModelsDataSource.cliStatusline.rawValue ? cliPreviewError : nil,
                        formatter: UsageFormatter(language: activeLanguage),
                        resetTimeDisplayStyle: currentPopoverSettings.resetTimeDisplayStyle,
                        onPaceMarkerHoverChange: { _, _ in },
                        cliLastCheckedAt: cliLastCheckedAt,
                        compact: false
                    )
                }
            }

            powertoolsUsageSection

            Section {
                Text(localized(geminiDataSource == GeminiModelsDataSource.cliStatusline.rawValue
                    ? "CLI 模式在自动档每 5 分钟通过官方 agy CLI 静默刷新实时额度，手动档点击「刷新」立即拉取；不发消息、不消耗 Token。此来源不参与旧版额度通知与彩带。"
                    : "配额优先读取正在运行的 Antigravity，本地服务不可用时尝试已保存的 Google OAuth。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// 独立统计 opt-in 只调用应用级 Store；不走额度来源绑定或 Widget 刷新通知，详细数据复用下拉发布源。
    private var powertoolsUsageSection: some View {
        Section(antigravityText("Powertools 本机用量", "Powertools local usage")) {
            SettingsToggleRow(
                title: antigravityText("启用 Powertools 本机统计", "Enable Powertools local usage"),
                subtitle: antigravityText("默认关闭；只读桌面与 CLI 的 Powertools 统计缓存，并按公开单价折算 USD / CNY。", "Off by default; reads desktop and CLI Powertools usage caches and estimates API equivalent cost in USD / CNY."),
                isOn: Binding(
                    get: { powertoolsStore.isEnabled },
                    set: { powertoolsStore.setEnabled($0) }
                )
            )
            if !geminiModelsEnabled {
                Text(antigravityText("Antigravity 总开关已关闭；保留此偏好，停止本机统计的读取和展示。", "Antigravity is disabled. This preference is retained; local usage reads and display are suspended."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if geminiModelsEnabled && powertoolsStore.isEnabled {
                HStack {
                    Text(antigravityText("详细统计", "Detailed statistics"))
                        .font(.callout.weight(.medium))
                    Spacer()
                    Button(antigravityText("立即检查本机记录", "Check local records now")) {
                        Task { await powertoolsStore.refresh() }
                    }
                    .disabled(powertoolsStore.isRefreshing)
                }
                // 显示时间更新与跨日选区间不重新访问文件；切换设置侧栏也不触发读取。
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    AntigravityPowertoolsSection(
                        store: powertoolsStore,
                        period: $powertoolsPeriod,
                        detailsExpanded: .constant(true),
                        compact: false,
                        now: Date()
                    )
                }
            }
            Text(antigravityText(antigravityLocalCheckExplanation.chinese, antigravityLocalCheckExplanation.english))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(antigravityText("只消费现有 Powertools 桌面记录及公开单价缓存；不启动插件、CLI 或网络，不读取会话内容或认证信息。", "Consumes existing Powertools desktop usage and cached list prices only; does not launch the plugin or CLI, access the network, or read conversations or credentials."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// CLI 配置与数据采集独立，只有用户点击安装/修复/移除才修改官方配置。
    private var statuslineSetupSection: some View {
        Section {
            SettingsPreferenceRow(title: "CLI Statusline 回调", subtitle: "安装后请正常重开已登录的 agy 会话，再使用 /usage；已安装不代表数据已经更新。") {
                HStack(spacing: 8) {
                    Text(localized(statuslineInstallationTitle)).foregroundStyle(.secondary)
                    if statuslineInstallation == .notInstalled || statuslineInstallation == .needsRepair {
                        Button(localized(statuslineInstallation == .needsRepair ? "修复" : "安装")) { changeStatuslineInstallation(remove: false) }
                            .controlSize(.small)
                    }
                    if statuslineInstallation == .installed || statuslineInstallation == .needsRepair {
                        Button(localized("移除")) { changeStatuslineInstallation(remove: true) }
                            .controlSize(.small)
                    }
                }
            }
            if let statuslineInstallationMessage {
                Text(localized(statuslineInstallationMessage)).font(.caption).foregroundStyle(.secondary)
            }
            if statuslineInstallation == .conflict || statuslineInstallation == .invalid {
                Text(localized("已有其他 Statusline 或设置文件异常；CodexMeter 不会覆盖。"))
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .onAppear { statuslineInstallation = AntigravityStatuslineInstaller.status() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            statuslineInstallation = AntigravityStatuslineInstaller.status()
        }
    }

    /// 将配置可验证的状态与实时数据状态区分，避免把安装误报为回调已生效。
    private var statuslineInstallationTitle: String {
        switch statuslineInstallation {
        case .notInstalled: return "未安装"
        case .installed: return "已安装"
        case .needsRepair: return "需修复"
        case .conflict: return "配置冲突"
        case .invalid: return "配置异常"
        }
    }

    /// 使用官方配置安装器更新自有块；保留他人命令，并提示正在运行的 CLI 重新加载。
    private func changeStatuslineInstallation(remove: Bool) {
        do {
            if remove { try AntigravityStatuslineInstaller.remove() }
            else { try AntigravityStatuslineInstaller.install() }
            statuslineInstallationMessage = remove
                ? "已移除自有回调；请正常重开 CLI 会话，历史快照仍保留。"
                : "已写入 CLI 设置；请正常重开 CLI 会话并查看 /usage。"
        } catch {
            statuslineInstallationMessage = error.localizedDescription
        }
        statuslineInstallation = AntigravityStatuslineInstaller.status()
        loadStatuslinePreview()
        GeminiModelsSettings.notifyDidChange()
    }

    /// 新来源预览只读独立文件；旧源预览沿用历史快照和关闭后的原有配置行为。
    private var displayedGeminiPreview: GeminiModelsSnapshot? {
        let selected = GeminiModelsSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
        if selected.usesCLIStatusline { return cliPreviewSnapshot }
        if selected.dataSource == .legacy && !selected.legacyBaselinePending {
            return previewSnapshot?.geminiModels.flatMap { $0.source == .antigravityCLIStatusline ? nil : $0 }
        }
        return nil
    }

    /// 切换或安装后立即清空旧来源的预览；随后的已有额度设置通知由唯一 ViewModel 触发读取。
    private func loadStatuslinePreview() {
        cliPreviewSnapshot = nil
        cliPreviewError = nil
        cliLastCheckedAt = nil
        cliIsRefreshing = false
    }

    /// Codex 页优先展示费用与用量，沿用共享快照；低频连接和诊断入口放在统计之后。
    private var codexPane: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image("OpenAIStatusIcon")
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: 32, height: 32)
                        .foregroundStyle(.primary)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Codex")
                            .font(.title3.weight(.semibold))
                        Label(
                            AppLocalization.string(
                                configurationInfo.authFileExists ? "已连接本机登录信息" : "未找到本机登录信息"
                            ),
                            systemImage: configurationInfo.authFileExists
                                ? "checkmark.circle.fill"
                                : "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(configurationInfo.authFileExists ? .green : .orange)
                    }

                    Spacer(minLength: 12)

                    if let plan = previewSnapshot?.accountPlanDisplayText {
                        Text(plan)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        configurationInfo = CodexConfigurationInfo.current()
                        loadPreviewSnapshot()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help(AppLocalization.string("重新读取 Codex 配置"))
                }
            }

            CodexDashboardSections(snapshot: previewSnapshot, displaySettings: currentSettings)

            Section(AppLocalization.string("连接")) {
                SettingsCompactActionButton(
                    title: "打开 Codex 目录",
                    subtitle: "在 Finder 中打开 Codex 配置目录。",
                    systemImage: "folder"
                ) {
                    openCodexDirectory()
                }

                DisclosureGroup(AppLocalization.string("连接详情")) {
                    ForEach(configurationInfo.displayRows) { row in
                        SettingsInfoRow(title: row.title, value: row.value)
                    }
                    SettingsInfoRow(title: "读取方式", value: "CODEX_HOME/auth.json 或 ~/.codex/auth.json")
                }
            }

            Section {
                DisclosureGroup(AppLocalization.string("诊断与维护")) {
                    HStack(spacing: SettingsPanelLayout.cardSpacing) {
                        SettingsCompactActionButton(
                            title: "打开缓存目录",
                            subtitle: "在 Finder 中打开快照缓存目录。",
                            systemImage: "externaldrive"
                        ) {
                            openCacheDirectory()
                        }
                        .frame(maxWidth: .infinity)

                        SettingsCompactActionButton(
                            title: "打开状态目录",
                            subtitle: "在 Finder 中打开 hook 活动状态目录。",
                            systemImage: "point.3.connected.trianglepath.dotted"
                        ) {
                            openActivityDirectory()
                        }
                        .frame(maxWidth: .infinity)

                        SettingsCompactActionButton(
                            title: "查看诊断日志",
                            subtitle: "打开应用诊断日志。",
                            systemImage: "doc.text.magnifyingglass"
                        ) {
                            openAppDiagnosticLog()
                        }
                        .frame(maxWidth: .infinity)

                        SettingsCompactActionButton(
                            title: "打开日志目录",
                            subtitle: "在 Finder 中打开应用日志目录。",
                            systemImage: "folder"
                        ) {
                            openAppLogDirectory()
                        }
                        .frame(maxWidth: .infinity)
                    }

                    SettingsInfoRow(title: "状态文件", value: hookActivityURL.path)
                    SettingsInfoRow(title: "日志文件", value: AppDiagnosticLog.shared.fileURL.path)
                    SettingsInfoRow(title: "Hook 配置", value: CodexActivityHookInstaller.configurationURL.path)
                    SettingsInfoRow(title: "活动状态来源", value: "CodexMeter 内置，全局 Hook")

                    SettingsActionRow(
                        title: "清除最近同步缓存",
                        subtitle: "删除本地最新快照，下次刷新会重新保存。",
                        systemImage: "trash"
                    ) {
                        clearSnapshotCache()
                    }

                    if let cacheActionMessage {
                        Text(cacheActionMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var currentAppBehaviorSettings: AppBehaviorSettings {
        AppBehaviorSettings(
            opensSettingsAtLaunch: opensSettingsAtLaunch,
            refreshCadence: UsageRefreshCadence(rawValue: refreshCadence) ?? .seconds30
        )
    }

    private var currentSurfaceAppearanceSettings: SurfaceAppearanceSettings {
        SurfaceAppearanceSettings(
            appearanceMode: SurfaceAppearanceMode(rawValue: surfaceAppearanceMode)
                ?? SurfaceAppearanceSettings.defaultAppearanceMode,
            cardOpacity: surfaceCardOpacity,
            glassStyle: SurfaceGlassStyle(rawValue: surfaceGlassStyle)
                ?? SurfaceAppearanceSettings.defaultGlassStyle
        )
    }

    private var currentCodexRadarSettings: CodexRadarSettings {
        CodexRadarSettings(
            isEnabled: codexRadarEnabled,
            source: CodexRadarSource(rawValue: codexRadarSource) ?? CodexRadarSettings.defaultSource,
            showsOtherModels: codexRadarShowsOtherModels,
            showsScoreChart: codexRadarShowsScoreChart
        )
    }

    private var currentSettings: MenuBarDisplaySettings {
        MenuBarDisplaySettings(
            layoutDensity: MenuBarLayoutDensity(rawValue: layoutDensity) ?? .compact,
            itemSpacing: itemSpacing,
            rowSpacing: rowSpacing,
            numberFontSize: numberFontSize,
            numberFontWeight: MenuBarNumberFontWeight(rawValue: numberFontWeight) ?? .medium,
            goodColorHex: goodColorHex,
            warningColorHex: warningColorHex,
            dangerColorHex: dangerColorHex,
            showsPercentSymbol: showsPercentSymbol,
            showsHookActivityLight: showsHookActivityLight,
            hookActivityIndicatorStyle: HookActivityIndicatorStyle(rawValue: hookActivityIndicatorStyle)
                ?? MenuBarDisplaySettings.defaultHookActivityIndicatorStyle,
            weeklyProgressWorkDays: weeklyProgressWorkDays
        )
    }

    private var currentWidgetSettings: WidgetDisplaySettings {
        WidgetDisplaySettings(
            contentMode: WidgetContentMode(rawValue: widgetContentMode) ?? WidgetDisplaySettings.defaultContentMode,
            showsResetTime: widgetShowsResetTime,
            showsPaceComparison: widgetShowsPaceComparison,
            showsLastSync: widgetShowsLastSync,
            showsPlanLabel: widgetShowsPlanLabel
        )
    }

    private var currentPopoverSettings: PopoverDisplaySettings {
        PopoverDisplaySettings(
            showsPaceComparison: popoverShowsPaceComparison,
            showsProfileOverview: popoverShowsProfileOverview,
            showsTokenActivity: popoverShowsTokenActivity,
            showsActivityInsights: popoverShowsActivityInsights,
            showsTopInvocations: popoverShowsTopInvocations,
            showsAnalytics: popoverShowsAnalytics,
            showsSyncDetails: popoverShowsSyncDetails,
            showsResetCredits: popoverShowsResetCredits,
            showsLocalOverview: popoverShowsLocalOverview,
            showsLocalTrend: popoverShowsLocalTrend,
            showsLocalProjects: popoverShowsLocalProjects,
            resetTimeDisplayStyle: ResetTimeDisplayStyle(rawValue: popoverResetTimeDisplayStyle) ?? .countdown
        )
    }

    private var selectedColorPreset: MenuBarColorPreset? {
        MenuBarColorPreset.matchingPreset(
            for: (
                goodColorHex: currentSettings.goodColorHex,
                warningColorHex: currentSettings.warningColorHex,
                dangerColorHex: currentSettings.dangerColorHex
            )
        )
    }

    /// 自定义颜色在用户主动选择或现有颜色不匹配预设时显示。
    private var showsCustomColorControls: Bool {
        explicitlyUsesCustomColors || selectedColorPreset == nil
    }

    /// 颜色菜单允许显式进入自定义状态；选择预设时沿用原有批量写入与刷新路径。
    private var colorPresetBinding: Binding<MenuBarColorPreset?> {
        Binding(
            get: { explicitlyUsesCustomColors ? nil : selectedColorPreset },
            set: { preset in
                if let preset {
                    explicitlyUsesCustomColors = false
                    applyColorPreset(preset)
                } else {
                    explicitlyUsesCustomColors = true
                }
            }
        )
    }

    /// 布局模式只负责应用两档公开预设；选择自定义时保留当前字段并展开细调控件。
    private var menuBarLayoutChoiceBinding: Binding<MenuBarLayoutChoice> {
        Binding(
            get: { menuBarLayoutChoice },
            set: { choice in
                let previousChoice = menuBarLayoutChoice
                menuBarLayoutChoice = choice
                if let preset = choice.preset {
                    applyDisplayPreset(preset)
                } else if previousChoice != .custom {
                    seedCustomTypographyFromCurrentDisplay()
                }
            }
        )
    }

    /// 保存布局；图标、窗口和 Pace 项目都只由这份自定义布局决定。
    private func saveMenuBarLayout(_ layout: MenuBarLayout) {
        let normalized = layout.normalized
        menuBarLayout = normalized
        MenuBarLayoutStore.save(normalized)
    }

    /// 进入自定义时保留当前实际排版；只有单行需把原生按钮的 13pt Regular 写回控件。
    private func seedCustomTypographyFromCurrentDisplay() {
        guard !usesMultilineMenuBarDisplay else { return }
        numberFontSize = NativeStatusBarTitle.fontSize
        numberFontWeight = MenuBarNumberFontWeight.regular.rawValue
        MenuBarDisplaySettings.sharedDefaults.set(numberFontSize, forKey: MenuBarPreferenceKeys.numberFontSize)
        MenuBarDisplaySettings.sharedDefaults.set(numberFontWeight, forKey: MenuBarPreferenceKeys.numberFontWeight)
        notifyMenuBarDisplaySettingsDidChange()
    }

    /// 密度、项目间距和行距只影响 SwiftUI 双行布局，单行原生标题不展示无效控件。
    private var usesMultilineMenuBarDisplay: Bool {
        menuBarLayout.items.contains { $0.count > 1 }
    }

    /// 语言选择写入共享偏好、更新下次启动覆盖，并立即刷新桌面小组件时间线。
    private var appLanguageBinding: Binding<String> {
        storedBinding($selectedLanguage, key: AppLanguagePreferenceKeys.selectedLanguage) { rawValue in
            (AppLanguage(rawValue: rawValue) ?? .system).apply()
            reloadWidgetTimelinesInBackground(reloadAll: true)
        }
    }

    /// 开启通知时才向系统请求权限；关闭开关只更新偏好，不重复触发授权流程。
    private func usageNotificationBinding(_ binding: Binding<Bool>, key: String) -> Binding<Bool> {
        storedBinding(binding, key: key) { isEnabled in
            if isEnabled {
                UsageNotificationController.requestAuthorization()
            }
        }
    }

    /// 用“无”统一控制关闭状态，并同步旧版开关键，避免重新选择样式后仍被旧开关隐藏。
    private var activityStyleBinding: Binding<String> {
        Binding(
            get: { currentSettings.showsHookActivityLight ? hookActivityIndicatorStyle : HookActivityIndicatorStyle.none.rawValue },
            set: { rawValue in
                hookActivityIndicatorStyle = rawValue
                showsHookActivityLight = rawValue != HookActivityIndicatorStyle.none.rawValue
                let defaults = MenuBarDisplaySettings.sharedDefaults
                defaults.set(rawValue, forKey: MenuBarPreferenceKeys.hookActivityIndicatorStyle)
                defaults.set(showsHookActivityLight, forKey: MenuBarPreferenceKeys.showsHookActivityLight)
                activityInstallationMessage = nil
                refreshActivityHookInstallation()
                notifyMenuBarDisplaySettingsDidChange()
            }
        )
    }

    /// 包装设置控件的写入路径，点击后立即落到共享 defaults，再通知外层界面重读。
    private func storedBinding<Value>(
        _ binding: Binding<Value>,
        key: String,
        didSet: @escaping (Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                binding.wrappedValue = newValue
                MenuBarDisplaySettings.sharedDefaults.set(newValue, forKey: key)
                didSet(newValue)
            }
        )
    }

    /// App 行为设置影响启动和后台刷新任务，写入后要唤醒 UsageViewModel。
    private func appBehaviorBinding<Value>(_ binding: Binding<Value>, key: String) -> Binding<Value> {
        storedBinding(binding, key: key) { _ in
            AppBehaviorSettings.notifyDidChange()
        }
    }

    /// 全局外观会同时影响菜单栏、下拉面板和小组件。
    private func surfaceAppearanceBinding<Value>(_ binding: Binding<Value>, key: String) -> Binding<Value> {
        storedBinding(binding, key: key) { _ in
            notifySurfaceAppearanceChanged()
        }
    }

    /// 在外观调整完成后统一刷新其他组件，避免滑块拖动期间反复重建界面。
    private func notifySurfaceAppearanceChanged() {
        SurfaceAppearanceSettings.notifyDidChange()
        SettingsWindowPresenter.shared.applyCurrentAppearance()
        reloadWidgetTimelinesInBackground()
    }

    /// 菜单栏设置被小组件的“跟随菜单栏”模式复用，因此也刷新 WidgetKit 时间线。
    private func menuBarBinding<Value>(_ binding: Binding<Value>, key: String) -> Binding<Value> {
        storedBinding(binding, key: key) { _ in
            notifyMenuBarDisplaySettingsDidChange()
        }
    }

    /// 小组件设置写入后立刻刷新时间线，避免等待系统下一次拉取。
    private func widgetBinding<Value>(_ binding: Binding<Value>, key: String) -> Binding<Value> {
        storedBinding(binding, key: key) { _ in
            notifyWidgetDisplaySettingsDidChange()
        }
    }

    /// 下拉面板模块开关写入后立刻重建 popover 内容。
    private func popoverBinding<Value>(_ binding: Binding<Value>, key: String) -> Binding<Value> {
        storedBinding(binding, key: key) { _ in
            PopoverDisplaySettings.notifyDidChange()
        }
    }

    /// 重置卡开关需要把新状态带给 UsageViewModel，用来决定是否绕过当天缓存。
    private var popoverResetCreditsBinding: Binding<Bool> {
        storedBinding(
            $popoverShowsResetCredits,
            key: PopoverPreferenceKeys.showsResetCredits
        ) { newValue in
            PopoverDisplaySettings.notifyDidChange(showsResetCredits: newValue)
        }
    }

    /// 降智雷达开关影响独立的后台 store，通知后由 store 自己决定是否拉取。
    private func codexRadarBinding<Value>(_ binding: Binding<Value>, key: String) -> Binding<Value> {
        storedBinding(binding, key: key) { _ in
            CodexRadarSettings.notifyDidChange()
        }
    }

    /// Gemini 展示偏好复用菜单栏通知，使菜单栏和下拉面板在设置写入后立即重建。
    private func geminiBinding<Value>(_ binding: Binding<Value>, key: String) -> Binding<Value> {
        storedBinding(binding, key: key) { _ in
            if key == GeminiModelsPreferenceKeys.dataSource || key == GeminiModelsPreferenceKeys.isEnabled {
                loadStatuslinePreview()
            }
            GeminiModelsSettings.notifyDidChange()
            notifyMenuBarDisplaySettingsDidChange()
        }
    }

    /// 折线图开关发生任何变化时都立即通知 Store 刷新雷达数据。
    private var codexRadarScoreChartBinding: Binding<Bool> {
        storedBinding(
            $codexRadarShowsScoreChart,
            key: CodexRadarPreferenceKeys.showsScoreChart
        ) { _ in
            CodexRadarSettings.notifyDidChange()
        }
    }

    /// 统一发送菜单栏设置变更通知，并同步依赖菜单栏偏好的小组件。
    private func notifyMenuBarDisplaySettingsDidChange() {
        MenuBarDisplaySettings.notifyDidChange()
        reloadWidgetTimelinesInBackground()
    }

    /// 统一发送小组件设置变更通知，并要求 WidgetKit 马上重建时间线。
    private func notifyWidgetDisplaySettingsDidChange() {
        WidgetDisplaySettings.notifyDidChange()
        reloadWidgetTimelinesInBackground()
    }

    /// WidgetKit 唤醒不参与设置点击的即时反馈，避免系统时间线重建阻塞主线程。
    private func reloadWidgetTimelinesInBackground(reloadAll: Bool = false) {
        DispatchQueue.global(qos: .utility).async {
            if reloadAll {
                WidgetCenter.shared.reloadAllTimelines()
            } else {
                WidgetCenter.shared.reloadTimelines(ofKind: "CodexMeterWidget")
                WidgetCenter.shared.reloadTimelines(ofKind: "CodexLocalUsageWidget")
            }
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLoginEnabled },
            set: { newValue in
                do {
                    try LaunchAtLoginManager.shared.setEnabled(newValue)
                    launchAtLoginEnabled = LaunchAtLoginManager.shared.isEnabled
                    launchAtLoginError = nil
                } catch {
                    launchAtLoginEnabled = LaunchAtLoginManager.shared.isEnabled
                    launchAtLoginError = error.localizedDescription
                }
            }
        )
    }

    /// 应用菜单栏快速预设，只覆盖排版相关字段，保留用户对内容和颜色的选择。
    private func applyDisplayPreset(_ preset: MenuBarDisplayPreset) {
        let settings = preset.settings
        layoutDensity = settings.layoutDensity.rawValue
        itemSpacing = settings.itemSpacing
        rowSpacing = settings.rowSpacing
        numberFontSize = settings.numberFontSize
        numberFontWeight = settings.numberFontWeight.rawValue
        notifyMenuBarDisplaySettingsDidChange()
    }

    /// 应用全局颜色预设，只覆盖三档余量颜色，菜单栏项目、下拉面板和小组件会共同读取。
    private func applyColorPreset(_ preset: MenuBarColorPreset) {
        let colors = preset.colors
        goodColorHex = colors.goodColorHex
        warningColorHex = colors.warningColorHex
        dangerColorHex = colors.dangerColorHex
        notifyMenuBarDisplaySettingsDidChange()
    }

    /// 读取本地快照用于菜单栏预览；失败时保留占位数据，不阻塞设置窗口。
    private func loadPreviewSnapshot() {
        previewSnapshot = try? UsageSnapshotStore().load()
    }

    /// 用模型初始化器归一化所有 rawValue 设置，避免旧值或手工写入导致 UI 处于未知状态。
    private func normalizeStoredSettings() {
        let appBehavior = currentAppBehaviorSettings
        opensSettingsAtLaunch = appBehavior.opensSettingsAtLaunch
        refreshCadence = appBehavior.refreshCadence.rawValue
        selectedLanguage = (AppLanguage(rawValue: selectedLanguage) ?? .system).rawValue
        let notificationSettings = UsageNotificationSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
        notifiesWhenDepleted = notificationSettings.notifiesWhenDepleted
        notifiesWhenLow = notificationSettings.notifiesWhenLow
        notifiesWhenReset = notificationSettings.notifiesWhenReset
        lowRemainingThreshold = notificationSettings.lowRemainingThreshold
        let codexRadarSettings = CodexRadarSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
        codexRadarEnabled = codexRadarSettings.isEnabled
        codexRadarSource = codexRadarSettings.source.rawValue
        codexRadarShowsOtherModels = codexRadarSettings.showsOtherModels
        codexRadarShowsScoreChart = codexRadarSettings.showsScoreChart

        let geminiSettings = GeminiModelsSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
        geminiModelsEnabled = geminiSettings.isEnabled
        geminiModel = geminiSettings.model.rawValue
        geminiDataSource = geminiSettings.dataSource.rawValue
        geminiShowsInPopover = geminiSettings.showsInPopover
        geminiShowsInMenuBar = geminiSettings.showsInMenuBar

        let surfaceAppearance = SurfaceAppearanceSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
        surfaceAppearanceMode = surfaceAppearance.appearanceMode.rawValue
        surfaceCardOpacity = surfaceAppearance.cardOpacity
        surfaceGlassStyle = surfaceAppearance.glassStyle.rawValue

        let settings = currentSettings
        layoutDensity = settings.layoutDensity.rawValue
        itemSpacing = settings.itemSpacing
        rowSpacing = settings.rowSpacing
        numberFontSize = settings.numberFontSize
        numberFontWeight = settings.numberFontWeight.rawValue
        goodColorHex = settings.goodColorHex
        warningColorHex = settings.warningColorHex
        dangerColorHex = settings.dangerColorHex
        showsPercentSymbol = settings.showsPercentSymbol
        showsHookActivityLight = settings.showsHookActivityLight
        hookActivityIndicatorStyle = settings.hookActivityIndicatorStyle.rawValue
        weeklyProgressWorkDays = settings.weeklyProgressWorkDays

        let widgetSettings = currentWidgetSettings
        widgetContentMode = widgetSettings.contentMode.rawValue
        widgetShowsResetTime = widgetSettings.showsResetTime
        widgetShowsPaceComparison = widgetSettings.showsPaceComparison
        widgetShowsLastSync = widgetSettings.showsLastSync
        widgetShowsPlanLabel = widgetSettings.showsPlanLabel

        let popoverSettings = PopoverDisplaySettings(defaults: MenuBarDisplaySettings.sharedDefaults)
        popoverShowsPaceComparison = popoverSettings.showsPaceComparison
        popoverShowsProfileOverview = popoverSettings.showsProfileOverview
        popoverShowsTokenActivity = popoverSettings.showsTokenActivity
        popoverShowsActivityInsights = popoverSettings.showsActivityInsights
        popoverShowsTopInvocations = popoverSettings.showsTopInvocations
        popoverShowsAnalytics = popoverSettings.showsAnalytics
        popoverShowsSyncDetails = popoverSettings.showsSyncDetails
        popoverShowsResetCredits = popoverSettings.showsResetCredits
        popoverResetTimeDisplayStyle = popoverSettings.resetTimeDisplayStyle.rawValue
    }

    /// 刷新登录项开关状态；系统可能在设置窗口外改变注册状态。
    private func updateLaunchAtLoginState() {
        launchAtLoginEnabled = LaunchAtLoginManager.shared.isEnabled
    }

    /// 在 Finder 中打开 Codex 配置目录，便于用户确认 auth.json 是否存在。
    private func openCodexDirectory() {
        openDirectory(URL(fileURLWithPath: configurationInfo.codexHomePath, isDirectory: true))
    }

    /// 在 Finder 中打开快照缓存目录，便于用户定位 widget 读取的最新数据。
    private func openCacheDirectory() {
        openDirectory(UsageSnapshotStore().snapshotURL().deletingLastPathComponent())
    }

    /// 在 Finder 中打开 hook 活动状态目录，便于确认脚本是否正在写入 JSON。
    private func openActivityDirectory() {
        openDirectory(hookActivityURL.deletingLastPathComponent())
    }

    /// 由用户主动安装或修复全局桥接；保留其他 Hook，失败原因直接显示在当前设置页。
    private func installActivityHook() {
        do {
            try CodexActivityHookInstaller.install()
            activityInstallationMessage = nil
        } catch {
            activityInstallationMessage = "安装失败：\(error.localizedDescription)"
        }
        refreshActivityHookInstallation()
    }

    /// 每次进入菜单栏设置或返回应用时核对完整配置；已安装不代表已通过 Codex 的信任审核。
    private func refreshActivityHookInstallation() {
        activityHookInstalled = CodexActivityHookInstaller.isInstalled()
    }

    /// 确保应用诊断日志存在，并交给系统默认文本查看器打开。
    private func openAppDiagnosticLog() {
        let diagnostics = AppDiagnosticLog.shared
        diagnostics.prepareFile()
        NSWorkspace.shared.open(diagnostics.fileURL)
    }

    /// 在 Finder 中打开应用日志目录，方便复制日志给维护者。
    private func openAppLogDirectory() {
        openDirectory(AppDiagnosticLog.shared.directoryURL)
    }

    /// 删除最近同步快照并刷新小组件，让“暂无数据”状态立即可见。
    private func clearSnapshotCache() {
        do {
            try UsageSnapshotStore().deleteSnapshot()
            previewSnapshot = nil
            cacheActionMessage = localized("最近同步缓存已清除。")
            reloadWidgetTimelinesInBackground()
        } catch {
            cacheActionMessage = "\(localized("清除失败：")) \(error.localizedDescription)"
        }
    }

    /// 打开目录前确保目录存在；创建失败时交给 NSWorkspace 安静忽略，避免设置页崩溃。
    private func openDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }
}

/// 为设置详情栏提供稳定的窗口材质，避免清透模式下背景文字穿透正文。
private struct SettingsDetailMaterialBackground: NSViewRepresentable {
    /// 创建跟随窗口激活状态的原生详情材质。
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .windowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    /// 详情材质没有运行时参数，复用系统自动更新即可。
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// 为整个设置窗口提供系统原生玻璃底层，旧系统退化为标准窗口材质。
private struct SettingsWindowGlassBackground: NSViewRepresentable {
    let style: SurfaceGlassStyle

    /// 优先创建 macOS 26 的原生玻璃视图。
    func makeNSView(context: Context) -> NSView {
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let view = NSGlassEffectView()
            view.cornerRadius = 18
            configure(view)
            return view
        }
#endif

        let view = NSVisualEffectView()
        view.material = .windowBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    /// 设置变化时原地切换原生玻璃样式，避免重建窗口和改变布局。
    func updateNSView(_ nsView: NSView, context: Context) {
#if compiler(>=6.2)
        if #available(macOS 26.0, *), let view = nsView as? NSGlassEffectView {
            configure(view)
        }
#endif
    }

#if compiler(>=6.2)
    /// 将共享样式映射到 AppKit 原生玻璃枚举。
    @available(macOS 26.0, *)
    private func configure(_ view: NSGlassEffectView) {
        view.style = style == .clear ? .clear : .regular
    }
#endif
}
