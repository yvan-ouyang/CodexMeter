// 维护用量快照、配额重置检测和主应用的提醒状态。
import CodexMeterShared
import Foundation
import OSLog
@preconcurrency import UserNotifications
import WidgetKit

/// 描述额度来源的稳定标识、显示名称，以及投递提醒时检查的启用规则。
struct UsageNotificationProvider: Equatable, Sendable {
    let id: String
    let title: String
    let isEnabled: @Sendable (UserDefaults) -> Bool

    static let codex = Self(id: "codex", title: "Codex")
    static let antigravity = Self(id: "antigravity", title: "Antigravity") {
        GeminiModelsSettings(defaults: $0).isEnabled
    }

    /// 使用稳定且唯一的标识记录提醒状态；未提供启用规则时允许提醒。
    init(id: String, title: String, isEnabled: @escaping @Sendable (UserDefaults) -> Bool = { _ in true }) {
        self.id = id
        self.title = title
        self.isEnabled = isEnabled
    }

    /// 标识决定来源身份，显示名称和启用规则可以随提供方配置变化。
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }
}

/// 描述一次需要交付给系统通知中心的额度变化。
enum UsageNotificationEvent: Equatable, Sendable {
    case depleted(provider: UsageNotificationProvider, windowTitle: String)
    case lowRemaining(provider: UsageNotificationProvider, windowTitle: String, remainingText: String)
    case reset(provider: UsageNotificationProvider, windowTitle: String)

    /// 返回事件所属厂商，供投递前按厂商总开关做最终复核。
    var provider: UsageNotificationProvider {
        switch self {
        case let .depleted(provider, _):
            provider
        case let .lowRemaining(provider, _, _):
            provider
        case let .reset(provider, _):
            provider
        }
    }
}

/// 只在额度向下跨过边界时生成事件，避免每次轮询重复通知。
enum UsageNotificationEventResolver {
    /// 比较相邻快照并返回需要发送的通知；额度恢复或边界内波动不会重复触发。
    static func events(
        previous: RateLimitSnapshot,
        current: RateLimitSnapshot,
        settings: UsageNotificationSettings,
        provider: UsageNotificationProvider = .codex
    ) -> [UsageNotificationEvent] {
        let windows = [
            (previous.primary, current.primary),
            (previous.secondary, current.secondary)
        ]

        return windows.compactMap { previousWindow, currentWindow in
            guard let previousWindow, let currentWindow else {
                return nil
            }
            let previousRemaining = previousWindow.remainingPercent
            let currentRemaining = currentWindow.remainingPercent
            guard currentRemaining < previousRemaining else {
                return nil
            }
            if settings.notifiesWhenDepleted, previousRemaining > 0, currentRemaining == 0 {
                return .depleted(provider: provider, windowTitle: currentWindow.durationLabel)
            }
            if settings.notifiesWhenLow,
               previousRemaining > settings.lowRemainingThreshold,
               currentRemaining <= settings.lowRemainingThreshold
            {
                return .lowRemaining(
                    provider: provider,
                    windowTitle: currentWindow.durationLabel,
                    remainingText: currentWindow.remainingPercentText
                )
            }
            return nil
        }
    }

    /// 比较 Antigravity 各模型组的同一额度窗口，避免把不同供应商或不同模型组混为一谈。
    static func geminiEvents(
        previous: GeminiModelsSnapshot,
        current: GeminiModelsSnapshot,
        settings: UsageNotificationSettings
    ) -> [UsageNotificationEvent] {
        let previousWindows = previous.groups.reduce(into: [String: GeminiQuotaWindow]()) { result, group in
            for window in group.windows {
                result["\(group.id)|\(window.bucketId)"] = window
            }
        }

        return current.groups.flatMap { group in
            group.windows.compactMap { window in
                let key = "\(group.id)|\(window.bucketId)"
                guard let previousWindow = previousWindows[key],
                      let previousRemaining = previousWindow.remainingPercent,
                      let currentRemaining = window.remainingPercent,
                      currentRemaining < previousRemaining
                else {
                    return nil
                }

                let windowTitle = "\(group.title) · \(window.title)"
                if settings.notifiesWhenDepleted, previousRemaining > 0, currentRemaining == 0 {
                    return .depleted(provider: .antigravity, windowTitle: windowTitle)
                }
                if settings.notifiesWhenLow,
                   previousRemaining > settings.lowRemainingThreshold,
                   currentRemaining <= settings.lowRemainingThreshold
                {
                    return .lowRemaining(
                        provider: .antigravity,
                        windowTitle: windowTitle,
                        remainingText: window.remainingPercentText ?? "--"
                    )
                }
                return nil
            }
        }
    }
}

/// 描述一次已确认的额度窗口重置，供彩带和系统通知分别决定是否消费。
struct UsageResetEvent: Equatable, Sendable {
    let kind: UsageResetCelebrationOption
    let windowTitle: String
}

/// 持久化额度重置检测基线，使睡眠和应用重启后的首次刷新仍能识别真实重置。
struct UsageResetCelebrationDetector {
    private struct State: Codable {
        let wasAboveThreshold: Bool
        let resetBoundary: Int?
    }

    private enum ResetKind: String {
        case session
        case weekly
    }

    private struct ResetObservation {
        let key: String
        let kind: ResetKind
        let window: RateLimitWindow
        let windowTitle: String
    }

    private static let defaultsKey = "celebrations.resetDetectorStates.v1"
    private let defaultsKey: String
    private static let threshold = 1.0

    private let defaults: UserDefaults
    private var states: [String: State]

    /// 从偏好存储恢复检测基线；不同供应商使用独立命名空间，损坏数据按空状态处理。
    init(defaults: UserDefaults, namespace: String = "codex") {
        self.defaults = defaults
        self.defaultsKey = namespace == "codex"
            ? Self.defaultsKey
            : "celebrations.resetDetectorStates.\(namespace).v1"
        if let data = defaults.data(forKey: self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: State].self, from: data)
        {
            self.states = decoded
        } else {
            self.states = [:]
        }
    }

    /// 仅在缺少持久化状态时用缓存快照建立基线，避免启动时覆盖更可靠的跨进程记录。
    mutating func seed(with rateLimits: RateLimitSnapshot?) {
        guard let rateLimits else { return }
        seed(observations: observations(in: rateLimits))
    }

    /// 为 Antigravity 的模型额度建立独立检测基线，避免与 Codex 的同周期窗口互相覆盖。
    mutating func seed(with geminiSnapshot: GeminiModelsSnapshot?) {
        guard let geminiSnapshot else { return }
        seed(observations: observations(in: geminiSnapshot))
    }

    /// 清除当前厂商的持久化检测基线；重新启用后首份快照只用于建立新基线。
    mutating func reset() {
        guard !states.isEmpty || defaults.object(forKey: defaultsKey) != nil else { return }
        states.removeAll()
        defaults.removeObject(forKey: defaultsKey)
    }

    /// 只为尚未记录的额度窗口写入检测基线，避免启动时覆盖可靠的跨进程状态。
    private mutating func seed(observations: [ResetObservation]) {
        var changed = false
        for observation in observations where states[observation.key] == nil {
            states[observation.key] = State(
                wasAboveThreshold: observation.window.usedPercent > Self.threshold,
                resetBoundary: observation.window.resetsAt
            )
            changed = true
        }
        if changed {
            persist()
        }
    }

    /// 更新持久化检测状态，并在用量跨过阈值且重置边界前移时返回是否应播放彩带。
    mutating func process(_ rateLimits: RateLimitSnapshot, option: UsageResetCelebrationOption) -> Bool {
        processKind(rateLimits, option: option) != nil
    }

    /// 更新 Antigravity 检测状态，并在模型额度重置时返回是否应播放彩带。
    mutating func process(_ geminiSnapshot: GeminiModelsSnapshot, option: UsageResetCelebrationOption) -> Bool {
        processKind(geminiSnapshot, option: option) != nil
    }

    /// 返回本次快照确认的全部窗口重置，调用方可按产品和窗口分别发送通知。
    mutating func processEvents(_ rateLimits: RateLimitSnapshot) -> [UsageResetEvent] {
        process(observations: observations(in: rateLimits), option: .both)
    }

    /// 返回 Antigravity 本次快照确认的全部窗口重置，调用方可保留模型组名称。
    mutating func processEvents(_ geminiSnapshot: GeminiModelsSnapshot) -> [UsageResetEvent] {
        process(observations: observations(in: geminiSnapshot), option: .both)
    }

    /// 更新 Codex 检测状态，并返回触发彩带的窗口类型；无重置时返回 nil。
    mutating func processKind(
        _ rateLimits: RateLimitSnapshot,
        option: UsageResetCelebrationOption
    ) -> UsageResetCelebrationOption? {
        preferredKind(
            from: process(observations: observations(in: rateLimits), option: option)
        )
    }

    /// 更新 Antigravity 检测状态，并返回触发彩带的窗口类型；无重置时返回 nil。
    mutating func processKind(
        _ geminiSnapshot: GeminiModelsSnapshot,
        option: UsageResetCelebrationOption
    ) -> UsageResetCelebrationOption? {
        preferredKind(
            from: process(observations: observations(in: geminiSnapshot), option: option)
        )
    }

    /// 在多个重置事件中选出彩带展示类型；同轮同时重置时周窗口优先。
    private func preferredKind(from events: [UsageResetEvent]) -> UsageResetCelebrationOption? {
        events.first(where: { $0.kind == .weekly })?.kind ?? events.first?.kind
    }

    /// 统一处理不同供应商的窗口观察值，并持久化跨重启的重置基线。
    private mutating func process(
        observations: [ResetObservation],
        option: UsageResetCelebrationOption
    ) -> [UsageResetEvent] {
        var resetEvents: [UsageResetEvent] = []
        for observation in observations {
            let previous = states[observation.key]
            let isAboveThreshold = observation.window.usedPercent > Self.threshold
            let boundaryAdvanced = previous?.resetBoundary.flatMap { previousBoundary in
                observation.window.resetsAt.map { $0 > previousBoundary }
            } ?? false
            let crossedBelowThreshold = previous?.wasAboveThreshold == true && !isAboveThreshold
            let suppressedCrossing = crossedBelowThreshold && !boundaryAdvanced

            if crossedBelowThreshold, boundaryAdvanced, includes(observation.kind, in: option) {
                let candidate: UsageResetCelebrationOption
                switch observation.kind {
                case .session:
                    candidate = .session
                case .weekly:
                    candidate = .weekly
                }
                resetEvents.append(
                    UsageResetEvent(kind: candidate, windowTitle: observation.windowTitle)
                )
            }
            states[observation.key] = State(
                wasAboveThreshold: suppressedCrossing ? true : isAboveThreshold,
                resetBoundary: boundaryAdvanced
                    ? observation.window.resetsAt
                    : previous?.resetBoundary ?? observation.window.resetsAt
            )
        }
        persist()
        return resetEvents
    }

    /// 按接口实际窗口时长区分会话与周额度，兼容只有 primary 周窗口的账号。
    private func observations(in rateLimits: RateLimitSnapshot) -> [ResetObservation] {
        [rateLimits.primary, rateLimits.secondary].compactMap { window in
            guard let window else { return nil }
            let kind: ResetKind = window.isWeeklyQuotaWindow ? .weekly : .session
            return ResetObservation(
                key: kind.rawValue,
                kind: kind,
                window: window,
                windowTitle: window.durationLabel
            )
        }
    }

    /// 将 Antigravity 支持的 5 小时和 7 天窗口转换为统一的重置观察值。
    private func observations(in snapshot: GeminiModelsSnapshot) -> [ResetObservation] {
        snapshot.groups.flatMap { group in
            group.windows.compactMap { quotaWindow in
                guard let window = quotaWindow.rateLimitWindow else {
                    return nil
                }
                let kind: ResetKind = window.isWeeklyQuotaWindow ? .weekly : .session
                return ResetObservation(
                    key: "\(group.id)|\(quotaWindow.bucketId)",
                    kind: kind,
                    window: window,
                    windowTitle: "\(group.title) · \(quotaWindow.title)"
                )
            }
        }
    }

    /// 判断当前用户选项是否包含指定重置类型。
    private func includes(_ kind: ResetKind, in option: UsageResetCelebrationOption) -> Bool {
        switch kind {
        case .session:
            option.celebratesSessionReset
        case .weekly:
            option.celebratesWeeklyReset
        }
    }

    /// 将小型检测状态写入共享偏好，供下次启动和唤醒后的刷新继续使用。
    private func persist() {
        guard let data = try? JSONEncoder().encode(states) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}

/// 在后台发送最小 Codex 请求；只消费 Codex 的 5 小时重置事件，不处理 Antigravity。
enum CodexSessionStarter {
    static let arguments = ["exec", "--ephemeral", "--skip-git-repo-check", "ok"]
    private static let logger = Logger(subsystem: "com.jinsihou.CodexMeter", category: "Automation")

    /// 仅在用户开启自动化且本轮包含 5 小时重置时启动下一周期。
    static func shouldStart(after events: [UsageResetEvent], defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: UsageAutomationPreferenceKeys.startsSessionAfterReset)
            && events.contains(where: { $0.kind == .session })
    }

    /// 从 GUI 应用可用的 PATH 和常见安装位置寻找 Codex，并在后台执行一次。
    static func start(environment: [String: String] = ProcessInfo.processInfo.environment) {
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            let codexBinary = environment["CODEX_BIN"]
            process.executableURL = URL(fileURLWithPath: codexBinary ?? "/usr/bin/env")
            process.arguments = codexBinary == nil ? ["codex"] + arguments : arguments
            var processEnvironment = environment
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            processEnvironment["PATH"] = [
                environment["PATH"],
                home + "/.local/bin",
                "/opt/homebrew/bin",
                "/usr/local/bin"
            ].compactMap { $0 }.joined(separator: ":")
            process.environment = processEnvironment
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    logger.error("自动启动下一额度周期失败；状态=\(process.terminationStatus)")
                    return
                }
                logger.info("已向 Codex 发送 ok，下一额度周期已启动。")
            } catch {
                logger.error("自动启动下一额度周期失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

/// 根据偏好发送用量通知与烟花；每个供应商的自动重置提醒独立冷却一小时。
@MainActor
final class UsageNotificationController {
    private static let resetReminderCooldown: TimeInterval = 60 * 60
    // 沿用运行状态的键名前缀，使冷却时间只留在本机并跨应用重启生效。
    private static let lastResetReminderKeyPrefix = "celebrations.resetDetectorStates.lastReminderAt."
    private var previousRateLimits: RateLimitSnapshot?
    private var previousGeminiModels: GeminiModelsSnapshot?
    private var resetCelebrationDetector: UsageResetCelebrationDetector
    private var geminiResetCelebrationDetector: UsageResetCelebrationDetector
    private var pendingNotifications: [UsageNotificationEvent] = []
    private var submittingNotifications: [String: UsageNotificationProvider] = [:]
    private var isCheckingNotificationSettings = false
    private let defaults: UserDefaults
    private let discardConfetti: (UsageNotificationProvider) -> Void
    private let playConfetti: (UsageNotificationProvider, UsageResetCelebrationOption) -> Void

    /// 注入带来源的烟花播放和撤销动作，提醒状态独立于窗口实现。
    init(
        defaults: UserDefaults = MenuBarDisplaySettings.sharedDefaults,
        discardConfetti: @escaping (UsageNotificationProvider) -> Void = { _ in },
        playConfetti: @escaping (UsageNotificationProvider, UsageResetCelebrationOption) -> Void = { _, _ in }
    ) {
        self.defaults = defaults
        self.resetCelebrationDetector = UsageResetCelebrationDetector(defaults: defaults)
        self.geminiResetCelebrationDetector = UsageResetCelebrationDetector(
            defaults: defaults,
            namespace: "antigravity"
        )
        self.discardConfetti = discardConfetti
        self.playConfetti = playConfetti
    }

    /// 用已有缓存建立比较基线，避免应用启动后的第一次刷新被误判为额度下降。
    func seed(with snapshot: UsageSnapshot?) {
        previousRateLimits = snapshot?.rateLimits
        resetCelebrationDetector.seed(with: snapshot?.rateLimits)
        if GeminiModelsSettings(defaults: defaults).isEnabled {
            previousGeminiModels = snapshot?.geminiModels
            geminiResetCelebrationDetector.seed(with: snapshot?.geminiModels)
        } else {
            disableAntigravity()
        }
    }

    /// 停用 Antigravity 的通知生命周期，并删除跨刷新保存的比较基线。
    func disableAntigravity() {
        previousGeminiModels = nil
        geminiResetCelebrationDetector.reset()
        discardPendingReminders(for: .antigravity)
    }

    /// 处理快照并交付本轮通知；可指定处理时间和投递动作，以验证冷却期和事件数量。
    @discardableResult
    func process(
        _ snapshot: UsageSnapshot,
        now: Date = .now,
        enqueue: (([UsageNotificationEvent]) -> Void)? = nil
    ) -> [UsageNotificationEvent] {
        let current = snapshot.rateLimits
        let previousCodex = previousRateLimits
        let previousGemini = previousGeminiModels
        let geminiEnabled = GeminiModelsSettings(defaults: defaults).isEnabled
        defer {
            previousRateLimits = current
            previousGeminiModels = geminiEnabled ? snapshot.geminiModels : nil
        }
        let settings = UsageNotificationSettings(defaults: defaults)
        if !geminiEnabled {
            disableAntigravity()
        }
        let codexResetEvents = resetCelebrationDetector.processEvents(current)
        if CodexSessionStarter.shouldStart(after: codexResetEvents, defaults: defaults) {
            CodexSessionStarter.start()
        }
        let geminiResetEvents: [UsageResetEvent]
        if geminiEnabled, let geminiSnapshot = snapshot.geminiModels {
            geminiResetEvents = geminiResetCelebrationDetector.processEvents(geminiSnapshot)
        } else {
            geminiResetEvents = []
        }
        var events = resetReminders(for: [
            (.codex, codexResetEvents),
            (.antigravity, geminiResetEvents)
        ], settings: settings, now: now)
        if let previousCodex {
            events += UsageNotificationEventResolver.events(
                previous: previousCodex,
                current: current,
                settings: settings
            )
        }
        if geminiEnabled,
           let previousGemini,
           let currentGemini = snapshot.geminiModels
        {
            events += UsageNotificationEventResolver.geminiEvents(
                previous: previousGemini,
                current: currentGemini,
                settings: settings
            )
        }
        guard !events.isEmpty else {
            return []
        }

        if let enqueue {
            enqueue(events)
        } else {
            enqueueNotifications(events)
        }
        return events
    }

    /// 接收各额度来源的一批重置事件，按来源标识防抖，播放烟花并返回待投递的系统通知。
    func resetReminders(
        for reports: [(provider: UsageNotificationProvider, resets: [UsageResetEvent])],
        settings: UsageNotificationSettings,
        now: Date
    ) -> [UsageNotificationEvent] {
        let celebrationOption = UsageResetCelebrationOption(
            rawValue: defaults.string(forKey: UsageCelebrationPreferenceKeys.resetOption) ?? ""
        ) ?? .off
        var events: [UsageNotificationEvent] = []
        for (provider, resets) in reports where !resets.isEmpty && provider.isEnabled(defaults) {
            let celebration = resets.first {
                $0.kind == .weekly && celebrationOption.celebratesWeeklyReset
            } ?? resets.first {
                $0.kind == .session && celebrationOption.celebratesSessionReset
            }
            let resetNotification = settings.notifiesWhenReset ? (celebration ?? resets.first) : nil
            guard celebration != nil || resetNotification != nil else { continue }
            let key = Self.lastResetReminderKeyPrefix + provider.id + ".v1"
            if let lastReminder = defaults.object(forKey: key) as? Date,
               now.timeIntervalSince(lastReminder) < Self.resetReminderCooldown
            {
                continue
            }
            // 同一来源的多个窗口合成一次提醒，其他来源的提醒时间不参与判断。
            defaults.set(now, forKey: key)
            if let celebration {
                playConfetti(provider, celebration.kind)
            }
            if let resetNotification {
                events.append(.reset(provider: provider, windowTitle: resetNotification.windowTitle))
            }
        }
        return events
    }

    /// 串行后台队列负责移除待投递通知，避免系统通知服务卡顿时阻塞主线程 UI。
    private nonisolated static let notificationRemovalQueue = DispatchQueue(
        label: "com.jinsihou.CodexMeter.notifications.removal",
        qos: .utility
    )

    /// 删除来源在应用内等待及正在交给系统的提醒，保留其他来源的队列。
    private func discardPendingReminders(for provider: UsageNotificationProvider) {
        discardConfetti(provider)
        pendingNotifications.removeAll { $0.provider == provider }
        let identifiers = submittingNotifications.compactMap { $0.value == provider ? $0.key : nil }
        guard !identifiers.isEmpty else { return }
        for identifier in identifiers {
            submittingNotifications.removeValue(forKey: identifier)
        }
        Self.removePendingNotificationsOffMain(identifiers)
    }

    /// 将通知清理投递到独立串行 utility 队列，保持移除顺序且绝不卡住主线程。
    private nonisolated static func removePendingNotificationsOffMain(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        notificationRemovalQueue.async {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
        }
    }

    /// 等待系统授权设置时合并通知批次，让关闭来源可以立即移除对应事件。
    private func enqueueNotifications(_ events: [UsageNotificationEvent]) {
        pendingNotifications.append(contentsOf: events)
        guard !isCheckingNotificationSettings else { return }
        isCheckingNotificationSettings = true
        Self.checkNotificationAuthorization { [weak self] authorized in
            Task { @MainActor in
                self?.deliverPendingNotifications(authorized: authorized)
            }
        }
    }

    /// 在回调队列只读取权限，避免旧 SDK 的异步 API 传递不可发送的系统设置对象。
    private nonisolated static func checkNotificationAuthorization(
        _ completion: @escaping @Sendable (Bool) -> Void
    ) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            let authorization = settings.authorizationStatus
            completion(authorization == .authorized || authorization == .provisional)
        }
    }

    /// 发送仍启用的来源通知；等待系统确认期间保留请求标识，以便关闭时撤销。
    private func deliverPendingNotifications(authorized: Bool) {
        isCheckingNotificationSettings = false
        let events = pendingNotifications
        pendingNotifications.removeAll()
        guard authorized else { return }

        let center = UNUserNotificationCenter.current()
        for event in events where event.provider.isEnabled(defaults) {
            let content = UNMutableNotificationContent()
            switch event {
            case let .depleted(provider, windowTitle):
                content.title = "\(provider.title) 额度已耗尽"
                content.body = "\(windowTitle)窗口已无剩余额度。"
            case let .lowRemaining(provider, windowTitle, remainingText):
                content.title = "\(provider.title) 额度偏低"
                content.body = "\(windowTitle)窗口剩余 \(remainingText)。"
            case let .reset(provider, windowTitle):
                content.title = "\(provider.title) · \(windowTitle) 已重置"
                content.body = "额度已恢复，可继续使用。"
            }
            content.sound = .default
            let identifier = "CodexMeter.usage.\(UUID().uuidString)"
            submittingNotifications[identifier] = event.provider
            center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.submittingNotifications.removeValue(forKey: identifier) == nil else { return }
                    // 关闭与系统接收交错时，再尝试撤销一次尚未送达的对应请求。
                    Self.removePendingNotificationsOffMain([identifier])
                }
            }
        }
    }

    /// 用户开启任一提醒时请求 alert 与 sound 权限，拒绝后不反复弹窗。
    static func requestAuthorization() {
        Task {
            try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }

}

/// 描述本机统计相对于当前读取周期的新鲜度，供界面区分实时结果与保留缓存。
enum LocalCodexUsageFreshness: Equatable, Sendable {
    case current
    case cached
    case failed
}

@MainActor
final class UsageViewModel: ObservableObject {
    @Published private(set) var snapshot: UsageSnapshot?
    @Published private(set) var localCodexUsage: LocalCodexUsageSnapshot?
    @Published private(set) var localCodexUsageFreshness = LocalCodexUsageFreshness.current
    @Published private(set) var isRefreshing = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var geminiSnapshot: GeminiModelsSnapshot?
    @Published private(set) var geminiErrorMessage: String?
    @Published private(set) var localAntigravityUsage: LocalAntigravityUsageSnapshot?

    private let client: any UsageRateLimitFetching
    private let geminiClient: any GeminiModelsUsageFetching
    private let store: UsageSnapshotStore
    private let reloadWidgetTimelines: () -> Void
    private let refreshCadenceProvider: @MainActor @Sendable () -> UsageRefreshCadence
    private let resetCreditsVisibilityProvider: @MainActor @Sendable () -> Bool
    private let geminiSettingsProvider: @MainActor @Sendable () -> GeminiModelsSettings
    private let processUsageNotifications: @MainActor @Sendable (UsageSnapshot) -> Void
    private let onGeminiDisabled: @MainActor @Sendable () -> Void
    private let localCodexUsageLoader: @Sendable () async -> LocalCodexUsageSnapshot?
    private let localAntigravityUsageLoader: @Sendable () async -> LocalAntigravityUsageSnapshot?
    private let logger = Logger(subsystem: "com.jinsihou.CodexMeter", category: "Usage")
    private var refreshTask: Task<Void, Never>?
    private var geminiRefreshTask: Task<GeminiModelsSnapshot, Error>?
    private var geminiRefreshGeneration = 0
    private var hasStartedRefreshLoop = false
    private var isRefreshingLocalUsage = false
    private var isRefreshingLocalAntigravityUsage = false
    private var lastPublishedWidgetFingerprint: Data?
    private var appBehaviorObserver: NSObjectProtocol?
    private var popoverDisplayObserver: NSObjectProtocol?
    private var geminiSettingsObserver: NSObjectProtocol?
    private var lastShowsResetCredits: Bool

    init(
        client: any UsageRateLimitFetching = DirectCodexUsageClient(),
        store: UsageSnapshotStore = UsageSnapshotStore(),
        reloadWidgetTimelines: @escaping () -> Void = {
            DispatchQueue.global(qos: .utility).async {
                WidgetCenter.shared.reloadTimelines(ofKind: "CodexMeterWidget")
                WidgetCenter.shared.reloadTimelines(ofKind: "CodexLocalUsageWidget")
            }
        },
        refreshCadenceProvider: @escaping @MainActor @Sendable () -> UsageRefreshCadence = {
            AppBehaviorSettings(defaults: MenuBarDisplaySettings.sharedDefaults).refreshCadence
        },
        resetCreditsVisibilityProvider: @escaping @MainActor @Sendable () -> Bool = {
            PopoverDisplaySettings(defaults: MenuBarDisplaySettings.sharedDefaults).showsResetCredits
        },
        geminiClient: any GeminiModelsUsageFetching = AntigravityGeminiModelsClient(),
        geminiSettingsProvider: @escaping @MainActor @Sendable () -> GeminiModelsSettings = {
            GeminiModelsSettings(defaults: MenuBarDisplaySettings.sharedDefaults)
        },
        processUsageNotifications: @escaping @MainActor @Sendable (UsageSnapshot) -> Void = { _ in },
        onGeminiDisabled: @escaping @MainActor @Sendable () -> Void = {},
        localCodexUsageLoader: @escaping @Sendable () async -> LocalCodexUsageSnapshot? = {
            await LocalCodexUsageReader().load()
        },
        localAntigravityUsageLoader: @escaping @Sendable () async -> LocalAntigravityUsageSnapshot? = {
            await LocalAntigravityUsageReader().load()
        }
    ) {
        self.client = client
        self.geminiClient = geminiClient
        self.store = store
        self.reloadWidgetTimelines = reloadWidgetTimelines
        self.refreshCadenceProvider = refreshCadenceProvider
        self.resetCreditsVisibilityProvider = resetCreditsVisibilityProvider
        self.geminiSettingsProvider = geminiSettingsProvider
        self.processUsageNotifications = processUsageNotifications
        self.onGeminiDisabled = onGeminiDisabled
        self.localCodexUsageLoader = localCodexUsageLoader
        self.localAntigravityUsageLoader = localAntigravityUsageLoader
        self.lastShowsResetCredits = resetCreditsVisibilityProvider()
        if let cachedSnapshot = try? store.load() {
            self.snapshot = cachedSnapshot
            self.geminiSnapshot = cachedSnapshot.geminiModels
            if let cachedLocalUsage = cachedSnapshot.localCodexUsage {
                // 共享缓存不保存任务标题；启动后先展示最近成功的统计，任务明细等待本次读取补齐。
                self.localCodexUsage = LocalCodexUsageSnapshot(
                    summary: cachedLocalUsage,
                    taskBoard: LocalCodexTaskBoard(items: [], fallbackCounts: cachedLocalUsage.taskCounts)
                )
                self.localCodexUsageFreshness = .cached
            }
        } else {
            self.snapshot = nil
        }
    }

    deinit {
        refreshTask?.cancel()
        geminiRefreshTask?.cancel()
    }

    var menuBarTitle: String {
        [snapshot?.rateLimits.primary, snapshot?.rateLimits.secondary]
            .compactMap { $0 }
            .map { "\($0.compactDurationLabel) \($0.remainingPercentText)" }
            .joined(separator: "\n")
    }

    var menuBarPrimaryTitle: String {
        "\(menuBarPrimaryLabel) \(menuBarPrimaryValue)"
    }

    var menuBarSecondaryTitle: String {
        "\(menuBarSecondaryLabel) \(menuBarSecondaryValue)"
    }

    var menuBarPrimaryLabel: String {
        snapshot?.rateLimits.primary?.compactDurationLabel ?? "quota"
    }

    var menuBarPrimaryValue: String {
        guard let rateLimits = snapshot?.rateLimits else {
            return "--"
        }
        return rateLimits.primary?.remainingPercentText ?? "--"
    }

    var menuBarSecondaryLabel: String {
        snapshot?.rateLimits.secondary?.compactDurationLabel ?? "quota"
    }

    var menuBarSecondaryValue: String {
        guard let rateLimits = snapshot?.rateLimits else {
            return "--"
        }
        return rateLimits.secondary?.remainingPercentText ?? "--"
    }

    var menuBarPrimaryTone: UsageRemainingTone {
        Self.tone(for: snapshot?.rateLimits.primary?.remainingPercent)
    }

    var menuBarSecondaryTone: UsageRemainingTone {
        Self.tone(for: snapshot?.rateLimits.secondary?.remainingPercent)
    }

    var menuHeaderPrimaryText: String {
        guard let window = snapshot?.rateLimits.primary else {
            return "用量窗口剩余 --"
        }
        return "\(window.durationLabel)剩余 \(window.remainingPercentText)"
    }

    var menuHeaderSecondaryText: String {
        guard let window = snapshot?.rateLimits.secondary else {
            return "用量窗口剩余 --"
        }
        return "\(window.durationLabel)剩余 \(window.remainingPercentText)"
    }

    var statusSymbolName: String {
        if errorMessage != nil {
            return "exclamationmark.triangle"
        }
        if isRefreshing {
            return "arrow.triangle.2.circlepath"
        }
        return "gauge.with.needle"
    }

    var planType: String {
        snapshot?.rateLimits.planType ?? "--"
    }

    var isStale: Bool {
        guard let snapshot else {
            return false
        }
        return Date().timeIntervalSince(snapshot.fetchedAt) > 120
    }

    func start() {
        guard !hasStartedRefreshLoop else {
            return
        }

        hasStartedRefreshLoop = true
        observeAppBehaviorSettings()
        observePopoverDisplaySettings()
        observeGeminiSettings()
        if !geminiSettingsProvider().isEnabled {
            disableGeminiModels()
        }
        applyRefreshCadence()
        Task { [weak self] in
            await self?.refreshLocalCodexUsage()
        }
        if geminiSettingsProvider().isEnabled {
            Task { [weak self] in
                await self?.refreshLocalAntigravityUsage()
            }
        }
        // 本地已有缓存时也要唤醒 WidgetKit，避免上一次空时间线继续显示“暂无数据”。
        if let snapshot {
            lastPublishedWidgetFingerprint = snapshot.widgetContentFingerprint()
            reloadWidgetTimelines()
        }
    }

    func refresh() async {
        let localUsageTask = Task { [weak self] in
            await self?.refreshLocalCodexUsage()
        }
        let localAntigravityTask = Task { [weak self] in
            await self?.refreshLocalAntigravityUsage()
        }
        await refresh(forceRefreshResetCredits: false)
        await localUsageTask.value
        await localAntigravityTask.value
    }

    /// 串行刷新 Antigravity 本机 Token 消耗与模型折算；关闭厂商时跳过读取。
    func refreshLocalAntigravityUsage() async {
        guard geminiSettingsProvider().isEnabled else {
            localAntigravityUsage = nil
            return
        }
        guard !isRefreshingLocalAntigravityUsage else { return }
        isRefreshingLocalAntigravityUsage = true
        defer { isRefreshingLocalAntigravityUsage = false }
        let loaded = await localAntigravityUsageLoader()
        guard geminiSettingsProvider().isEnabled else {
            localAntigravityUsage = nil
            return
        }
        if let loaded {
            localAntigravityUsage = loaded
        }
    }

    /// 串行刷新本机统计并合并进已有额度缓存；读取失败时保留最近一次成功结果。
    func refreshLocalCodexUsage() async {
        guard !isRefreshingLocalUsage else { return }
        isRefreshingLocalUsage = true
        defer { isRefreshingLocalUsage = false }
        guard let loadedLocalCodexUsage = await localCodexUsageLoader() else {
            localCodexUsageFreshness = .failed
            return
        }
        localCodexUsage = loadedLocalCodexUsage
        localCodexUsageFreshness = .current
        guard let cachedSnapshot = snapshot else { return }
        guard cachedSnapshot.localCodexUsage != loadedLocalCodexUsage.summary else { return }
        let updatedSnapshot = cachedSnapshot.withLocalCodexUsage(loadedLocalCodexUsage.summary)
        persistSnapshotAndReloadWidgetIfNeeded(updatedSnapshot)
        snapshot = updatedSnapshot
        NotificationCenter.default.post(name: .usageSnapshotDidChange, object: updatedSnapshot)
    }

    /// 按去重后的小组件内容摘要决定是否重写磁盘与刷新 WidgetKit；若缓存文件缺失仍会补写。
    @discardableResult
    private func persistSnapshotAndReloadWidgetIfNeeded(_ updatedSnapshot: UsageSnapshot) -> Bool {
        let fingerprint = updatedSnapshot.widgetContentFingerprint()
        if let fingerprint,
           fingerprint == lastPublishedWidgetFingerprint,
           store.hasSavedSnapshot()
        {
            return false
        }
        try? store.save(updatedSnapshot)
        lastPublishedWidgetFingerprint = fingerprint
        reloadWidgetTimelines()
        return true
    }

    /// 用户主动刷新重置卡时绕过每日缓存，确保测试机上已经发放的卡能被立刻补读出来。
    func refreshResetCredits() async {
        await refresh(forceRefreshResetCredits: true)
    }

    /// 下拉框打开时补齐重置卡数据；只有数量但缺少到期明细时，也绕过当天缓存重读一次。
    func refreshResetCreditsIfNeeded() async {
        let resetCredits = snapshot?.resetCredits
        let needsResetCreditsRefresh = resetCredits == nil
            || (resetCredits?.availableCount ?? 0) > 0 && resetCredits?.credits.isEmpty == true
        guard resetCreditsVisibilityProvider(), needsResetCreditsRefresh else {
            return
        }
        await refresh(forceRefreshResetCredits: true)
    }

    /// 刷新用量快照并通知设置页同步预览；只有重置卡模块从关到开时才绕过当天缓存。
    /// Antigravity 配额与 Codex 配额并发独立刷新，避免 Codex 鉴权失败（如 401）短路 Antigravity 更新。
    private func refresh(forceRefreshResetCredits: Bool) async {
        logger.info("Refresh started")
        isRefreshing = true
        defer { isRefreshing = false }

        let geminiTask = Task { [weak self] () -> GeminiModelsSnapshot? in
            await self?.refreshGeminiSnapshotIfEnabled()
        }

        do {
            let networkSnapshot = try await client.fetchUsageSnapshot(forceRefreshResetCredits: forceRefreshResetCredits)
            let refreshedGeminiSnapshot = await geminiTask.value
            let updatedSnapshot = networkSnapshot.withLocalCodexUsage(
                localCodexUsage?.summary ?? snapshot?.localCodexUsage
            ).withGeminiModels(refreshedGeminiSnapshot)
            let fingerprint = updatedSnapshot.widgetContentFingerprint()
            let shouldPublishWidget = fingerprint == nil
                || fingerprint != lastPublishedWidgetFingerprint
                || !store.hasSavedSnapshot()
            if shouldPublishWidget {
                try store.save(updatedSnapshot)
                lastPublishedWidgetFingerprint = fingerprint
            }
            snapshot = updatedSnapshot
            geminiSnapshot = updatedSnapshot.geminiModels
            NotificationCenter.default.post(name: .usageSnapshotDidChange, object: updatedSnapshot)
            processUsageNotifications(updatedSnapshot)
            errorMessage = nil
            logger.info("Refresh saved snapshot")
            if shouldPublishWidget {
                reloadWidgetTimelines()
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            logger.error("Refresh failed: \(self.errorMessage ?? "unknown", privacy: .public)")
            let refreshedGeminiSnapshot = await geminiTask.value
            let restoredCachedSnapshot = snapshot == nil
            if snapshot == nil {
                snapshot = try? store.load()
            }
            var reloadedWidget = false
            if geminiSettingsProvider().isEnabled {
                if let currentSnapshot = snapshot,
                   let refreshedGeminiSnapshot,
                   currentSnapshot.geminiModels != refreshedGeminiSnapshot
                {
                    let updatedSnapshot = currentSnapshot.withGeminiModels(refreshedGeminiSnapshot)
                    reloadedWidget = persistSnapshotAndReloadWidgetIfNeeded(updatedSnapshot)
                    snapshot = updatedSnapshot
                    processUsageNotifications(updatedSnapshot)
                    NotificationCenter.default.post(name: .usageSnapshotDidChange, object: updatedSnapshot)
                }
                geminiSnapshot = refreshedGeminiSnapshot ?? geminiSnapshot ?? snapshot?.geminiModels
            } else {
                disableGeminiModels()
            }
            if restoredCachedSnapshot, snapshot != nil, !reloadedWidget {
                // 网络刷新失败但旧缓存可用时，同步恢复额度小组件显示。
                reloadWidgetTimelines()
            }
        }
    }

    /// 独立刷新 Gemini 配额；关闭时取消并丢弃在途结果，开启时读取失败仍保留上一次快照。
    private func refreshGeminiSnapshotIfEnabled() async -> GeminiModelsSnapshot? {
        guard geminiSettingsProvider().isEnabled else {
            disableGeminiModels()
            return nil
        }
        geminiRefreshTask?.cancel()
        geminiRefreshGeneration += 1
        let generation = geminiRefreshGeneration
        let client = geminiClient
        let task = Task {
            try await client.fetchGeminiModels()
        }
        geminiRefreshTask = task
        defer {
            if generation == geminiRefreshGeneration {
                geminiRefreshTask = nil
            }
        }
        do {
            let fetchedSnapshot = try await task.value
            guard generation == geminiRefreshGeneration else {
                return geminiSettingsProvider().isEnabled
                    ? geminiSnapshot ?? snapshot?.geminiModels
                    : nil
            }
            guard geminiSettingsProvider().isEnabled else {
                disableGeminiModels()
                return nil
            }
            geminiSnapshot = fetchedSnapshot
            geminiErrorMessage = nil
            return fetchedSnapshot
        } catch {
            guard generation == geminiRefreshGeneration else {
                return geminiSettingsProvider().isEnabled
                    ? geminiSnapshot ?? snapshot?.geminiModels
                    : nil
            }
            guard geminiSettingsProvider().isEnabled else {
                disableGeminiModels()
                return nil
            }
            geminiErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            let cachedSnapshot = geminiSnapshot ?? snapshot?.geminiModels
            geminiSnapshot = cachedSnapshot
            return cachedSnapshot
        }
    }

    /// 设置页启用 Gemini 后立即把独立快照合并进现有缓存；没有 Codex 快照时仍先发布到卡片。
    private func refreshGeminiModels() async {
        guard geminiSettingsProvider().isEnabled else {
            disableGeminiModels()
            return
        }
        let localTask = Task { [weak self] in
            await self?.refreshLocalAntigravityUsage()
        }
        let refreshedSnapshot = await refreshGeminiSnapshotIfEnabled()
        await localTask.value
        guard let refreshedSnapshot else {
            return
        }
        guard let currentSnapshot = snapshot else {
            return
        }
        let updatedSnapshot = currentSnapshot.withGeminiModels(refreshedSnapshot)
        guard updatedSnapshot != currentSnapshot else {
            return
        }
        persistSnapshotAndReloadWidgetIfNeeded(updatedSnapshot)
        snapshot = updatedSnapshot
        processUsageNotifications(updatedSnapshot)
        NotificationCenter.default.post(name: .usageSnapshotDidChange, object: updatedSnapshot)
    }

    /// 关闭 Antigravity 后取消读取、清空运行状态，并只从共享快照中移除该厂商数据。
    private func disableGeminiModels() {
        geminiRefreshGeneration += 1
        geminiRefreshTask?.cancel()
        geminiRefreshTask = nil
        geminiSnapshot = nil
        geminiErrorMessage = nil
        localAntigravityUsage = nil
        onGeminiDisabled()

        guard let currentSnapshot = snapshot else { return }
        let updatedSnapshot = currentSnapshot.withGeminiModels(nil)
        guard updatedSnapshot != currentSnapshot else { return }
        persistSnapshotAndReloadWidgetIfNeeded(updatedSnapshot)
        snapshot = updatedSnapshot
        NotificationCenter.default.post(name: .usageSnapshotDidChange, object: updatedSnapshot)
    }

    private static func tone(for remainingPercent: Int?) -> UsageRemainingTone {
        UsageRemainingTone(remainingPercent: remainingPercent)
    }

    /// 监听 Gemini 独立配置；模型或开关变化时只刷新 Gemini，不重复请求 Codex。
    private func observeGeminiSettings() {
        guard geminiSettingsObserver == nil else {
            return
        }
        geminiSettingsObserver = NotificationCenter.default.addObserver(
            forName: .geminiModelsSettingsDidChange,
            object: MenuBarDisplaySettings.sharedDefaults,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshGeminiModels()
            }
        }
    }

    /// 监听设置页里刷新频率的变化；只关心本 app 的偏好通知，避免 UserDefaults 全局噪声反复重启任务。
    private func observeAppBehaviorSettings() {
        guard appBehaviorObserver == nil else {
            return
        }
        appBehaviorObserver = NotificationCenter.default.addObserver(
            forName: .appBehaviorSettingsDidChange,
            object: MenuBarDisplaySettings.sharedDefaults,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.applyRefreshCadence()
            }
        }
    }

    /// 监听下拉面板模块开关；重置卡从隐藏恢复显示时，立即补一次真实接口请求。
    private func observePopoverDisplaySettings() {
        guard popoverDisplayObserver == nil else {
            return
        }
        lastShowsResetCredits = resetCreditsVisibilityProvider()
        popoverDisplayObserver = NotificationCenter.default.addObserver(
            forName: .popoverDisplaySettingsDidChange,
            object: MenuBarDisplaySettings.sharedDefaults,
            queue: .main
        ) { [weak self] notification in
            let notifiedShowsResetCredits = notification.userInfo?[PopoverPreferenceKeys.showsResetCredits] as? Bool
            Task { @MainActor in
                guard let self else {
                    return
                }
                let showsResetCredits = notifiedShowsResetCredits ?? self.resetCreditsVisibilityProvider()
                let previousShowsResetCredits = self.lastShowsResetCredits
                self.lastShowsResetCredits = showsResetCredits
                guard showsResetCredits, !previousShowsResetCredits else {
                    return
                }
                await self.refresh(forceRefreshResetCredits: true)
            }
        }
    }

    /// 按当前刷新频率重建后台任务；手动模式不做启动同步，也不保留定时循环。
    private func applyRefreshCadence() {
        refreshTask?.cancel()
        refreshTask = nil

        guard let intervalNanoseconds = refreshCadenceProvider().intervalNanoseconds else {
            return
        }

        refreshTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.refresh(forceRefreshResetCredits: false)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: intervalNanoseconds)
                guard !Task.isCancelled else {
                    return
                }
                await self.refresh(forceRefreshResetCredits: false)
            }
        }
    }
}
