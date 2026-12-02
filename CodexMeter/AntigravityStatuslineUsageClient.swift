// 将独立的官方 CLI 本地观测与受控主动刷新适配到已有 Antigravity 卡片；不读取认证文件或绕过官方 CLI。
import Foundation
import CodexMeterShared

/// 区分 CLI 额度刷新的触发语义：仅读本地文件、过期或超过指定年龄时主动拉取，或立即通过官方 CLI 刷新。
enum AntigravityCLIRefreshMode: Sendable, Equatable {
    case localOnly
    case ifStale
    case ifOlderThan(TimeInterval)
    case forceActive
}

/// 扩展 CLI 额度客户端协议，支持区分“仅读本地缓存”和“主动触发官方 agy 刷新”。
protocol AntigravityCLIStatuslineFetching: GeminiModelsUsageFetching, Sendable {
    /// 只读加载当前本地快照文件，不拉起外部 CLI。
    func loadLocalSnapshot() throws -> GeminiModelsSnapshot
    /// 是否具备通过官方 CLI 主动拉取最新额度的能力。
    var supportsActiveRefresh: Bool { get }
    /// 通过受控官方 CLI 主动获取最新额度并写入本地快照，再返回更新后的快照。
    func refreshActiveSnapshot() async throws -> GeminiModelsSnapshot
}

/// 线程安全的取消标记，将 Swift 结构化并发取消状态实时传递给在后台队列阻塞轮询的 CLI 子进程。
private final class AntigravityCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    /// 标记当前刷新已被取消。
    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    /// 供轮询循环快速检查是否应立即终止子进程。
    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

/// CLI 数据缺失、读取错误及受控主动刷新的展示语义与旧网络客户端隔离。
struct AntigravityStatuslineUsageClient: AntigravityCLIStatuslineFetching, Sendable {
    typealias ActiveRefresher = @Sendable () async throws -> Void

    let store: AntigravityStatuslineStore
    let activeRefresher: ActiveRefresher?

    /// 注入真实快照位置与可选主动刷新器；默认仅读本地文件，确保单元测试不会误启动真实 CLI。
    init(
        store: AntigravityStatuslineStore = AntigravityStatuslineStore(),
        activeRefresher: ActiveRefresher? = nil
    ) {
        self.store = store
        self.activeRefresher = activeRefresher
    }

    /// 构造应用运行期客户端：使用独立本地快照，并绑定受控官方 `agy` 主动刷新器。
    static func live(
        store: AntigravityStatuslineStore = AntigravityStatuslineStore(),
        prober: AntigravityStatuslineCLIProber = AntigravityStatuslineCLIProber()
    ) -> AntigravityStatuslineUsageClient {
        AntigravityStatuslineUsageClient(store: store) {
            let flag = AntigravityCancellationFlag()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    DispatchQueue.global(qos: .utility).async {
                        if flag.isCancelled {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        do {
                            _ = try prober.probe(store: store, isCancelled: { flag.isCancelled })
                            continuation.resume(returning: ())
                        } catch {
                            if flag.isCancelled {
                                continuation.resume(throwing: CancellationError())
                            } else {
                                continuation.resume(throwing: error)
                            }
                        }
                    }
                }
            } onCancel: {
                flag.cancel()
            }
        }
    }

    var supportsActiveRefresh: Bool { activeRefresher != nil }

    /// 遵循现有异步供应商协议；默认只读本地快照。
    func fetchGeminiModels() async throws -> GeminiModelsSnapshot { try loadSnapshot() }

    /// 只读加载独立本地快照。
    func loadLocalSnapshot() throws -> GeminiModelsSnapshot { try loadSnapshot() }

    /// 触发一次受控官方 CLI 主动刷新，再读取落盘后的最新完整快照。
    func refreshActiveSnapshot() async throws -> GeminiModelsSnapshot {
        if let activeRefresher {
            try await activeRefresher()
        }
        return try loadSnapshot()
    }

    /// 把当前接受的单份帧映射到现有模型组；无有效观测明确等待，不回退其他来源。
    func loadSnapshot() throws -> GeminiModelsSnapshot {
        guard let frame = try store.load(), !frame.buckets.isEmpty else { throw WaitingForStatusline() }
        let groups: [(String, String, [String])] = [
            ("gemini-models", "Gemini Models", ["gemini-5h", "gemini-weekly"]),
            ("claude-gpt-models", "Claude and GPT models", ["3p-5h", "3p-weekly"])
        ]
        let mapped = groups.compactMap { group -> GeminiQuotaGroup? in
            let windows = group.2.compactMap { id -> GeminiQuotaWindow? in
                guard let bucket = frame.buckets.first(where: { $0.id == id }) else { return nil }
                return GeminiQuotaWindow(bucketId: id,
                    title: id.hasSuffix("-5h") ? "Five Hour Limit Remaining" : "Weekly Limit Remaining",
                    remainingFraction: bucket.remainingFraction, resetsAt: bucket.resetsAt, disabled: bucket.disabled)
            }
            guard !windows.isEmpty else { return nil }
            return GeminiQuotaGroup(id: group.0, title: group.1, windows: windows)
        }
        return GeminiModelsSnapshot(fetchedAt: frame.capturedAt, source: .antigravityCLIStatusline,
            accountEmail: frame.accountEmail, planName: frame.planName, groups: mapped)
    }

    /// 初始化或账号切换时等待下一份有效回调，避免显示无来源的旧值。
    struct WaitingForStatusline: LocalizedError {
        var errorDescription: String? { AppLocalization.string("暂无 Antigravity 额度快照，请点击刷新或确认已登录官方 agy CLI。") }
    }
}

/// CLI 来源的显示时间由真实捕获时间计算；本地重读和 UI 计时不得伪造观察时间或额度重置。
enum AntigravityStatuslinePresentation {
    static let staleAfter: TimeInterval = 300

    /// 五分钟本地检查不代表远端刷新；未来时间或观测已满五分钟均不能声称是新鲜数据。
    static func isStale(_ snapshot: GeminiModelsSnapshot, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(snapshot.fetchedAt)
        return !age.isFinite || age < 0 || age >= staleAfter
    }

    /// 已过期或已到达边界的窗口移除计算用 reset，只保留真实剩余量及等待更新提示；输入快照不变。
    static func project(_ snapshot: GeminiModelsSnapshot, now: Date = Date()) -> GeminiModelsSnapshot {
        guard snapshot.source == .antigravityCLIStatusline else { return snapshot }
        let stale = isStale(snapshot, now: now)
        let groups = snapshot.groups.map { group in
            GeminiQuotaGroup(id: group.id, title: group.title, description: group.description, windows: group.windows.map { window in
                let expired = window.resetsAt.map { $0 <= now } ?? false
                let reset = !stale && !expired && !window.disabled ? window.resetsAt : nil
                return GeminiQuotaWindow(bucketId: window.bucketId, title: window.title,
                    remainingFraction: window.remainingFraction, resetsAt: reset,
                    resetDescription: (stale || expired) && window.resetsAt != nil && !window.disabled
                        ? "等待 CLI 更新" : window.resetDescription, disabled: window.disabled)
            })
        }
        return GeminiModelsSnapshot(fetchedAt: snapshot.fetchedAt, source: snapshot.source,
            accountEmail: snapshot.accountEmail, planName: snapshot.planName, groups: groups)
    }

    /// 无比例的窗口也可能有独立有效的重置时间；只显示未来时间，不构造虚假的 RateLimitWindow。
    static func countdown(_ window: GeminiQuotaWindow, formatter: UsageFormatter, now: Date = Date()) -> String? {
        guard !window.disabled, let reset = window.resetsAt, reset > now else { return nil }
        let seconds = Int(ceil(reset.timeIntervalSince(now)))
        let duration = formatter.compactDuration(seconds: seconds)
        return AppLocalization.usesEnglish() ? "in \(duration)" : "\(duration)后"
    }

    /// 菜单栏与额度卡用同一简洁来源与时间文案，区分新鲜实时观测与已超过五分钟的旧快照。
    static func summary(_ snapshot: GeminiModelsSnapshot, now: Date = Date()) -> String {
        let time = DateFormatter()
        time.dateStyle = .none
        time.timeStyle = .short
        let stale = isStale(snapshot, now: now)
        if stale {
            time.dateStyle = .short
            let observed = time.string(from: snapshot.fetchedAt)
            return AppLocalization.usesEnglish()
                ? "CLI quota · updated \(observed) · may be stale"
                : "CLI 额度 · 更新于 \(observed) · 快照可能已过期"
        }
        let observed = time.string(from: snapshot.fetchedAt)
        return AppLocalization.usesEnglish()
            ? "CLI live quota · updated \(observed)"
            : "CLI 实时额度 · 更新于 \(observed)"
    }
}

extension Notification.Name {
    /// CLI 独立展示变化，object 只传当前已投影快照；设置页无需再读或改 Codex 共享缓存。
    static let antigravityCLIStatuslineDidChange = Notification.Name("CodexMeter.antigravityCLIStatuslineDidChange")
    /// 设置窗口或其他显式展示入口请求同一 ViewModel 读取或主动刷新 CLI 快照。
    static let antigravityCLIStatuslineRefreshRequested = Notification.Name("CodexMeter.antigravityCLIStatuslineRefreshRequested")
}
