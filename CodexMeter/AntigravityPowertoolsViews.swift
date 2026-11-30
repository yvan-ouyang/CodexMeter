// Antigravity 本机桌面记录的只读展示；弹窗与设置消费同一发布结果，不访问文件、账号、网络或插件。
import CodexMeterShared
import SwiftUI

/// 新增 Antigravity 文案沿用应用语言偏好，避免系统区域设置与已选界面语言不一致。
func antigravityText(_ chinese: String, _ english: String) -> String {
    AppLocalization.usesEnglish() ? english : chinese
}

/// 两种展示面共用的本地文件检查说明；自动档每 5 分钟检查，手动档仅启动或手动触发时检查。
let antigravityLocalCheckExplanation = (
    chinese: "自动档每 5 分钟检查一次本机统计缓存；手动档仅在启动、打开面板或点击刷新时检查。",
    english: "Automatic mode checks local usage caches every 5 minutes; manual mode checks only at launch, open, or manual refresh."
)

/// 统一显示精确计量、紧凑缩略、USD + 人民币折算及可读日期；不从其他供应商推算金额或用量。
private enum PowertoolsDisplay {
    /// 期间选择保持核心四种口径，保留记录明确不等于账户终身用量。
    static func periodTitle(_ period: PowertoolsUsagePeriod, compact: Bool = false) -> String {
        switch period {
        case .today: return antigravityText("今日", "Today")
        case .sevenDays: return antigravityText("近 7 天", "7D")
        case .month: return antigravityText("本月", "Month")
        case .retained: return compact ? antigravityText("全部缓存", "All") : antigravityText("保留记录", "Retained")
        }
    }

    /// 整数按地区分组显示，供设置页明细和悬停提示核对精确 Token。
    static func number(_ value: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.locale = currentAppLanguage().locale
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// 紧凑弹窗展示采用 K/M/B 缩略，避免 9 位 Token 数字在 380px 下拉窗里被压得难以辨认。
    static func compactNumber(_ value: Int64) -> String {
        let absValue = abs(Double(value))
        let sign = value < 0 ? "-" : ""
        if absValue >= 1_000_000_000 {
            return String(format: "%@%.2fB", sign, absValue / 1_000_000_000)
        }
        if absValue >= 1_000_000 {
            return String(format: "%@%.2fM", sign, absValue / 1_000_000)
        }
        if absValue >= 10_000 {
            return String(format: "%@%.1fK", sign, absValue / 1_000)
        }
        return number(value)
    }

    /// 无已计价记录显示破折号；微小非零费用保留小数或上界，不显示成免费。
    static func cost(_ totals: PowertoolsUsageTotals) -> String {
        guard let value = totals.estimatedCostUSD, value.isFinite, value >= 0 else { return "—" }
        let amount: String
        if value > 0 && value < 0.000001 {
            amount = "< $0.000001"
        } else {
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.numberStyle = .currency
            formatter.currencyCode = "USD"
            formatter.minimumFractionDigits = 2
            formatter.maximumFractionDigits = value > 0 && value < 0.01 ? 6 : 2
            amount = formatter.string(from: NSNumber(value: value)) ?? "$\(value)"
        }
        return totals.pricedRecordCount < totals.recordCount
            ? "\(amount) · \(antigravityText("部分", "Partial"))"
            : amount
    }

    /// 将已计价的 USD 等效费用按当前生效汇率折算为人民币展示，便于直观看懂大致消耗。
    static func cnyCost(_ totals: PowertoolsUsageTotals, rate: PowertoolsExchangeRate, compact: Bool = false) -> String? {
        guard let usd = totals.estimatedCostUSD, usd.isFinite, usd >= 0 else { return nil }
        let cny = usd * rate.usdToCny
        guard cny.isFinite, cny >= 0 else { return nil }
        if cny > 0 && cny < 0.01 {
            return "< ¥0.01"
        }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.numberStyle = .currency
        formatter.currencyCode = "CNY"
        formatter.currencySymbol = "¥"
        formatter.minimumFractionDigits = compact && cny >= 100 ? 0 : 2
        formatter.maximumFractionDigits = compact && cny >= 100 ? 0 : 2
        let text = formatter.string(from: NSNumber(value: cny)) ?? String(format: "¥%.2f", cny)
        return "≈ \(text)"
    }

    /// 说明当前人民币折算使用的汇率和来源，让估算口径完全透明。
    static func exchangeRateSummary(_ rate: PowertoolsExchangeRate) -> String {
        let rateText = String(format: "%.2f", rate.usdToCny)
        switch rate.source {
        case .powertoolsCache:
            return antigravityText("1 USD = \(rateText) CNY（Powertools 缓存汇率）", "1 USD = \(rateText) CNY (Powertools cache)")
        case .ecbLive:
            return antigravityText("1 USD = \(rateText) CNY（公开实时汇率）", "1 USD = \(rateText) CNY (Public live FX)")
        case .referenceFallback:
            return antigravityText("1 USD = \(rateText) CNY（参考汇率）", "1 USD = \(rateText) CNY (Reference rate)")
        }
    }

    /// 比例为核心加权命中率；实际没有输入时返回未知而非 0%。
    static func hitRate(_ totals: PowertoolsUsageTotals) -> String {
        guard let rate = totals.cacheHitFraction else { return "—" }
        return String(format: "%.1f%%", rate * 100)
    }

    /// 所有时刻用快照读取时的本地时区显示；跨系统时区变化时仍能解释原分组。
    static func date(_ date: Date?, calendar: Calendar, includesTime: Bool = true) -> String {
        guard let date = date else { return "—" }
        let formatter = DateFormatter()
        formatter.locale = currentAppLanguage().locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .short
        formatter.timeStyle = includesTime ? .medium : .none
        return formatter.string(from: date)
    }

    /// 紧凑时间标签只展示月日或时分，减少下拉面板底部噪声。
    static func shortTime(_ date: Date?, calendar: Calendar) -> String {
        guard let date = date else { return "—" }
        let formatter = DateFormatter()
        formatter.locale = currentAppLanguage().locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// 只转换读取器预定义的脱敏诊断；未知文案使用通用状态，不附带第三方文件内容。
    static func notice(_ message: String) -> String {
        switch message {
        case "等待 Powertools 生成本机用量记录。":
            return antigravityText(message, "Waiting for Powertools to create local usage records.")
        case "Powertools 本机文件不可读或类型不安全。":
            return antigravityText(message, "Powertools local data is unreadable or not a safe file type.")
        case "Powertools 本机统计超过读取上限。":
            return antigravityText(message, "Powertools local statistics exceed the read limit.")
        case "Powertools 统计格式无效，等待有效记录。":
            return antigravityText(message, "Invalid Powertools data. Waiting for valid records.")
        case "Powertools 正在更新记录，请稍后刷新。":
            return antigravityText(message, "Powertools is updating its records. Please try again later.")
        case "未获得有效模型价格。":
            return antigravityText(message, "No valid model prices are available.")
        case "部分模型价格缺失或冲突。":
            return antigravityText(message, "Some model prices are missing or conflicting.")
        case "CLI 用量缓存暂不可读，当前仅统计桌面记录。":
            return antigravityText(message, "CLI usage cache is unreadable; showing desktop records only.")
        default:
            return antigravityText("当前 Powertools 数据不可用或不完整。", "Current Powertools data is unavailable or incomplete.")
        }
    }
}

/// Powertools 卡片只在调用方明确显示时渲染；时间、期间及折叠均由上层传入，隐藏测量副本和实际界面一致。
struct AntigravityPowertoolsSection: View {
    @ObservedObject var store: AntigravityPowertoolsStore
    @Binding var period: PowertoolsUsagePeriod
    @Binding var detailsExpanded: Bool
    let compact: Bool
    let now: Date

    /// 未启用、未读取、读取失败、成功空及成功非空都有独立文案，不能用零值填充缺失状态。
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label(antigravityText("本机消耗与 API 折算", "Local usage & API cost"), systemImage: "chart.bar.xaxis")
                    .font((compact ? Font.caption : .callout).weight(.semibold))
                Spacer(minLength: 4)
                if let snapshot = store.snapshot {
                    Text(snapshot.includesCLISource
                        ? antigravityText("桌面 + CLI", "Desktop + CLI")
                        : antigravityText("桌面", "Desktop"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Powertools")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if store.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(antigravityText("正在检查本机统计", "Checking local usage"))
                }
            }
            if !compact {
                Text(antigravityText("本机 Powertools 缓存汇总 · 不按账号归属", "Local Powertools cache summary · not attributed to an account"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !store.isEnabled {
                Text(antigravityText("可在设置 → Antigravity 中启用 Powertools 本机用量统计。", "Enable Powertools local usage in Settings → Antigravity."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let snapshot = store.snapshot {
                usage(snapshot)
            } else {
                waitingStatus
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .menuSectionCard(padding: compact ? 8 : 12)
    }

    /// 读取尚未完成或本轮失败；失败时只显示最后检查时间，不生成虚假的文件更新时间或金额。
    private var waitingStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = store.errorMessage {
                Label(PowertoolsDisplay.notice(error), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if store.isRefreshing {
                Text(antigravityText("正在读取本机统计…", "Reading local usage…"))
            } else {
                Text(antigravityText("等待 Powertools 本机记录。", "Waiting for Powertools local records."))
            }
            metadataRow(antigravityText("最近本地检查", "Last local check"),
                        PowertoolsDisplay.date(store.lastCheckedAt, calendar: .current))
            if store.errorMessage != nil {
                Text(antigravityText("本轮未取得有效统计，不代表消耗为零。", "No valid statistics in this check; this does not mean zero usage."))
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 当前缓存中的日、周、月及保留记录均为同次统计；纯显示时钟可以跨日重新选区间，不增加读取。
    private func usage(_ snapshot: PowertoolsUsageSnapshot) -> some View {
        let summary = snapshot.summary(for: period, now: now)
        let exchangeRate = store.effectiveExchangeRate
        return VStack(alignment: .leading, spacing: 8) {
            Picker(antigravityText("统计区间", "Usage period"), selection: $period) {
                ForEach(PowertoolsUsagePeriod.allCases) { option in
                    Text(PowertoolsDisplay.periodTitle(option, compact: compact)).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(compact ? .small : .regular)
            .accessibilityLabel(antigravityText("统计区间", "Usage period"))

            if !compact {
                Text(periodDescription(calendar: snapshot.calendar))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if summary.totals.recordCount > 0 {
                overview(summary.totals, rate: exchangeRate)
            } else {
                Text(antigravityText("当前记录无该时段数据，不能确定消耗为零。", "No records for this period; zero usage cannot be assumed."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if compact {
                DisclosureGroup(antigravityText("模型费用明细与近 7 天趋势", "Models & 7-day trend"), isExpanded: $detailsExpanded) {
                    detailContent(snapshot: snapshot, summary: summary, rate: exchangeRate)
                        .padding(.top, 4)
                }
                .font(.caption.weight(.medium))
                compactFooter(snapshot, rate: exchangeRate)
            } else {
                detailContent(snapshot: snapshot, summary: summary, rate: exchangeRate)
                Divider()
                sourceDetails(snapshot, rate: exchangeRate)
            }
        }
    }

    /// 明确本地日历日期和读取时区；保留记录模式不称累计账本。
    private func periodDescription(calendar: Calendar) -> String {
        let today = calendar.startOfDay(for: now)
        let start: Date?
        switch period {
        case .today: start = today
        case .sevenDays: start = calendar.date(byAdding: .day, value: -6, to: today)
        case .month: start = calendar.dateInterval(of: .month, for: today)?.start
        case .retained: start = nil
        }
        let range: String
        if let start = start {
            let endText = PowertoolsDisplay.date(today, calendar: calendar, includesTime: false)
            let startText = PowertoolsDisplay.date(start, calendar: calendar, includesTime: false)
            range = start == today ? endText : "\(startText) – \(endText)"
        } else {
            range = antigravityText("本份缓存 · 非生命周期合计", "Current cache · not lifetime usage")
        }
        return "\(range) · \(calendar.timeZone.identifier)"
    }

    /// 突出 API 等效费用（USD + 人民币折算）与总 Token；三桶和命中率紧凑排布，悬停可查完整整数。
    private func overview(_ totals: PowertoolsUsageTotals, rate: PowertoolsExchangeRate) -> some View {
        let cnyText = PowertoolsDisplay.cnyCost(totals, rate: rate)
        let usdText = PowertoolsDisplay.cost(totals)
        let tokenDisplay = compact ? PowertoolsDisplay.compactNumber(totals.totalTokens) : PowertoolsDisplay.number(totals.totalTokens)
        let newInDisplay = compact ? PowertoolsDisplay.compactNumber(totals.newInputTokens) : PowertoolsDisplay.number(totals.newInputTokens)
        let cachedInDisplay = compact ? PowertoolsDisplay.compactNumber(totals.cachedInputTokens) : PowertoolsDisplay.number(totals.cachedInputTokens)
        let outDisplay = compact ? PowertoolsDisplay.compactNumber(totals.outputTokens) : PowertoolsDisplay.number(totals.outputTokens)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(antigravityText("API 等效费用", "API equivalent"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(usdText)
                        .font((compact ? Font.title3 : .title2).weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    if let cnyText {
                        Text(cnyText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("\(usdText)\(cnyText.map { " (\($0))" } ?? "") · \(PowertoolsDisplay.exchangeRateSummary(rate))")
                .accessibilityElement(children: .combine)

                VStack(alignment: .leading, spacing: 2) {
                    Text(antigravityText("总 Token", "Total tokens"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(tokenDisplay)
                        .font((compact ? Font.title3 : .title2).weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    Text(antigravityText("\(PowertoolsDisplay.number(Int64(totals.recordCount))) 次 · 命中 \(PowertoolsDisplay.hitRate(totals))", "\(PowertoolsDisplay.number(Int64(totals.recordCount))) reqs · \(PowertoolsDisplay.hitRate(totals)) hit"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help("\(antigravityText("总 Token", "Total tokens")): \(PowertoolsDisplay.number(totals.totalTokens))")
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 12) {
                metric(antigravityText("新输入", "New input"), value: newInDisplay, exactHelp: PowertoolsDisplay.number(totals.newInputTokens))
                metric(antigravityText("缓存输入", "Cached"), value: cachedInDisplay, exactHelp: PowertoolsDisplay.number(totals.cachedInputTokens))
                metric(antigravityText("输出", "Output"), value: outDisplay, exactHelp: PowertoolsDisplay.number(totals.outputTokens))
            }
            if !compact {
                HStack(spacing: 12) {
                    metric(antigravityText("记录数", "Records"), value: PowertoolsDisplay.number(Int64(totals.recordCount)))
                    metric(antigravityText("已计价记录", "Priced records"), value: "\(totals.pricedRecordCount)/\(totals.recordCount)")
                    metric(antigravityText("缓存命中率", "Cache hit rate"), value: PowertoolsDisplay.hitRate(totals))
                }
            }
            if totals.pricedRecordCount < totals.recordCount {
                Label(antigravityText("仅估算已计价记录（\(totals.pricedRecordCount)/\(totals.recordCount)）；未计价记录不按 $0 处理。", "Only priced records (\(totals.pricedRecordCount)/\(totals.recordCount)) are estimated; unpriced records are not treated as $0."), systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 多列指标共用等宽和数字字体；窄弹窗可缩放，悬停和无障碍仍可取得完整精确数值。
    private func metric(_ title: String, value: String, emphasized: Bool = false, exactHelp: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(value)
                .font((emphasized ? (compact ? Font.title3 : .title2) : .caption).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("\(title): \(exactHelp ?? value)")
        .accessibilityElement(children: .combine)
    }

    /// 弹窗只展示靠前模型，设置页展示全量；短期趋势始终是当前日及前六个本地日历日。
    private func detailContent(snapshot: PowertoolsUsageSnapshot, summary: PowertoolsUsagePeriodSummary, rate: PowertoolsExchangeRate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(antigravityText("所选区间 · 按模型", "Selected period · by model"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if summary.models.isEmpty {
                Text(antigravityText("该时段暂无模型记录。", "No model records for this period."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                if compact {
                    let models = Array(summary.models.prefix(5))
                    // 弹窗隐藏测量副本必须展开全部五行，不能依赖尚未进入视口的惰性布局。
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(models) { model in modelRow(model, rate: rate) }
                    }
                    if models.count < summary.models.count {
                        let remaining = summary.models.count - models.count
                        Text(antigravityText("另有 \(remaining) 个模型，在设置 Antigravity 页查看。", "\(remaining) more models in Antigravity Settings."))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(summary.models) { model in modelRow(model, rate: rate) }
                    }
                }
            }
            Divider()
            dailyTrend(snapshot, rate: rate)
        }
    }

    /// 模型金额沿用相同计价覆盖与汇率折算；设置页另列该模型三桶、记录数与缓存命中率。
    private func modelRow(_ model: PowertoolsUsageModel, rate: PowertoolsExchangeRate) -> some View {
        let title = model.id == "unknown" ? antigravityText("未知模型", "Unknown model") : model.id
        let totals = model.totals
        let tokenLabel = compact ? PowertoolsDisplay.compactNumber(totals.totalTokens) : "\(PowertoolsDisplay.number(totals.totalTokens)) Token"
        let cnyLabel = PowertoolsDisplay.cnyCost(totals, rate: rate, compact: compact)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .help(title)
                Spacer(minLength: 4)
                Text(tokenLabel)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text(PowertoolsDisplay.cost(totals))
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                if let cnyLabel {
                    Text(cnyLabel)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
            }
            if !compact {
                Text(antigravityText(
                    "新输入 \(PowertoolsDisplay.number(totals.newInputTokens)) · 缓存 \(PowertoolsDisplay.number(totals.cachedInputTokens)) · 输出 \(PowertoolsDisplay.number(totals.outputTokens))",
                    "New \(PowertoolsDisplay.number(totals.newInputTokens)) · Cached \(PowertoolsDisplay.number(totals.cachedInputTokens)) · Output \(PowertoolsDisplay.number(totals.outputTokens))"
                ))
                .foregroundStyle(.secondary)
                Text(antigravityText("已计价记录 \(totals.pricedRecordCount)/\(totals.recordCount) · 命中率 \(PowertoolsDisplay.hitRate(totals))", "Priced records \(totals.pricedRecordCount)/\(totals.recordCount) · Hit rate \(PowertoolsDisplay.hitRate(totals))"))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption2)
        .help("\(title) · \(PowertoolsDisplay.number(totals.totalTokens)) Token · \(PowertoolsDisplay.cost(totals))\(cnyLabel.map { " (\($0))" } ?? "")")
        .accessibilityElement(children: .combine)
    }

    /// 不存在的日期显式标记无记录；小比例条只比较真实 Token，零值记录和缺失日从视觉上区分。
    private func dailyTrend(_ snapshot: PowertoolsUsageSnapshot, rate: PowertoolsExchangeRate) -> some View {
        let summary = snapshot.summary(for: .sevenDays, now: now)
        let today = snapshot.calendar.startOfDay(for: now)
        let dates = (0..<7).compactMap { snapshot.calendar.date(byAdding: .day, value: $0 - 6, to: today) }
        let maximum = max(Int64(1), summary.days.map(\.totals.totalTokens).max() ?? 0)
        return VStack(alignment: .leading, spacing: 5) {
            Text(antigravityText("近 7 天每日趋势 · Token / API 估算", "Last 7 calendar days · Token / API est."))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(dates, id: \.self) { date in
                HStack(spacing: 6) {
                    Text(PowertoolsDisplay.date(date, calendar: snapshot.calendar, includesTime: false))
                        .foregroundStyle(.secondary)
                    if let day = summary.days.first(where: { $0.date == date }) {
                        GeometryReader { geometry in
                            Capsule()
                                .fill(Color.accentColor.opacity(0.75))
                                .frame(width: geometry.size.width * CGFloat(day.totals.totalTokens) / CGFloat(maximum))
                        }
                        .frame(height: 4)
                        .accessibilityHidden(true)
                        Text(compact ? PowertoolsDisplay.compactNumber(day.totals.totalTokens) : PowertoolsDisplay.number(day.totals.totalTokens))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                        Text(PowertoolsDisplay.cost(day.totals))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                        if !compact, let cny = PowertoolsDisplay.cnyCost(day.totals, rate: rate, compact: true) {
                            Text(cny)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                        }
                    } else {
                        Spacer(minLength: 4)
                        Text(antigravityText("无记录", "No records"))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption2)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// 紧凑下拉卡片底栏只保留更新时间与必要告警，避免长段免责声明挤占弹窗可视高度。
    private func compactFooter(_ snapshot: PowertoolsUsageSnapshot, rate: PowertoolsExchangeRate) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(antigravityText(
                    "更新于 \(PowertoolsDisplay.shortTime(snapshot.sourceModifiedAt, calendar: snapshot.calendar)) · 公开 API 列表价估算",
                    "Updated \(PowertoolsDisplay.shortTime(snapshot.sourceModifiedAt, calendar: snapshot.calendar)) · list-price est."
                ))
                .foregroundStyle(snapshot.isStale(now: now) ? Color.orange : Color.secondary)
                Spacer(minLength: 4)
                Text(String(format: "¥%.2f/$", rate.usdToCny))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .help(PowertoolsDisplay.exchangeRateSummary(rate))

            if let issue = snapshot.pricingIssue {
                Label(PowertoolsDisplay.notice(issue), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if let cliIssue = snapshot.additionalSourceIssue {
                Label(PowertoolsDisplay.notice(cliIssue), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if snapshot.rejectedRecordCount > 0 || snapshot.conflictingIDCount > 0 {
                Label(antigravityText(
                    "已排除 \(snapshot.rejectedRecordCount) 条无效记录、\(snapshot.conflictingIDCount) 组冲突 ID。",
                    "Excluded \(snapshot.rejectedRecordCount) invalid records and \(snapshot.conflictingIDCount) conflicting IDs."
                ), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            }
        }
        .font(.caption2)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 设置页完整展示来源有效性、检查时刻、原事件覆盖、汇率来源与去重诊断；文件长期不动不删除历史。
    private func sourceDetails(_ snapshot: PowertoolsUsageSnapshot, rate: PowertoolsExchangeRate) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            metadataRow(antigravityText("缓存更新", "Cache modified"),
                        PowertoolsDisplay.date(snapshot.sourceModifiedAt, calendar: snapshot.calendar))
            metadataRow(antigravityText("最近本地检查", "Last local check"),
                        PowertoolsDisplay.date(store.lastCheckedAt, calendar: snapshot.calendar))
            metadataRow(antigravityText("记录起止", "Record coverage"),
                        "\(PowertoolsDisplay.date(snapshot.observedStart, calendar: snapshot.calendar)) – \(PowertoolsDisplay.date(snapshot.observedEnd, calendar: snapshot.calendar))")
            metadataRow(antigravityText("价格目录检查", "Price catalog check"),
                        PowertoolsDisplay.date(snapshot.pricingCheckedAt, calendar: snapshot.calendar))
            metadataRow(antigravityText("折算汇率", "FX rate"),
                        PowertoolsDisplay.exchangeRateSummary(rate))

            if snapshot.isStale(now: now) {
                Label(antigravityText("缓存可能滞后或插件处于空闲，仍显示已记录历史。", "Cache may be stale or the plugin idle; recorded history is still shown."), systemImage: "clock.badge.exclamationmark")
                    .foregroundStyle(.orange)
            }
            if snapshot.sourceRecordCount == 0 {
                Text(antigravityText("当前缓存为空。", "The current cache is empty."))
            } else if snapshot.observedStart == nil {
                Label(antigravityText("当前缓存无可验证记录。", "The current cache has no verifiable records."), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if snapshot.rejectedRecordCount > 0 || snapshot.conflictingIDCount > 0 {
                Label(antigravityText(
                    "部分记录不可计：排除 \(snapshot.rejectedRecordCount) 条无效记录、\(snapshot.conflictingIDCount) 组冲突 ID。",
                    "Partial data: excluded \(snapshot.rejectedRecordCount) invalid records and \(snapshot.conflictingIDCount) conflicting ID groups."
                ), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            }
            if snapshot.duplicateRecordCount > 0 {
                Text(antigravityText("相同计量事件已去重（\(snapshot.duplicateRecordCount) 条）。", "Deduplicated \(snapshot.duplicateRecordCount) identical metered records."))
            }
            if let pricingIssue = snapshot.pricingIssue {
                Label(PowertoolsDisplay.notice(pricingIssue), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if let cliIssue = snapshot.additionalSourceIssue {
                Label(PowertoolsDisplay.notice(cliIssue), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Text(antigravityText("插件约保留 90 天、最多 2 万条；按缓存公开单价估算，不含未记录计费项，不是实际订阅扣费。", "Plugin retains about 90 days and up to 20k records. Estimates use cached list prices, exclude unrecorded charges, and are not actual billing."))
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 时间值较长可换行，避免窄弹窗截掉日期；标签与值都归属当前本机来源。
    private func metadataRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
            Spacer(minLength: 4)
            Text(value)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}
