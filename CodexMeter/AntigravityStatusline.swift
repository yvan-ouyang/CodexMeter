// 官方 Antigravity CLI Statusline 的本地回调、独立快照和用户级配置管理；不访问网络或认证文件。
import Foundation
import CoreFoundation
import Darwin
import SystemConfiguration

/// 仅保存官方已知额度桶的可展示字段；不保存原始 Statusline JSON 或会话内容。
struct AntigravityStatuslineBucket: Codable, Equatable {
    let id: String
    let remainingFraction: Double?
    let resetsAt: Date?
    let disabled: Bool
}

/// 单次本机接受的完整观测（空 buckets 表示已知账号等待数据），不是远端实时账本。
struct AntigravityStatuslineFrame: Codable, Equatable {
    let schemaVersion: Int
    let capturedAt: Date
    let accountEmail: String?
    let planName: String?
    let buckets: [AntigravityStatuslineBucket]
}

/// 本地数据或配置操作失败时的有限可解释原因；避免把原始输入/登录材料写到日志或界面。
enum AntigravityStatuslineError: LocalizedError {
    case invalidSnapshot, invalidFile, busy, invalidConfiguration, configurationConflict, configurationChanged, missingCapability
    case cliNotInstalled, refreshTimedOut, refreshFailed

    var errorDescription: String? {
        switch self {
        case .invalidSnapshot: return "CLI 额度快照格式无效，请等待下一次有效回调。"
        case .invalidFile: return "CLI 本地文件不可读写或文件类型不安全。"
        case .busy: return "CLI 额度快照正在更新，请稍后重试。"
        case .invalidConfiguration: return "Antigravity CLI 设置格式无效，未修改配置。"
        case .configurationConflict: return "已有其他 Statusline 配置，CodexMeter 不会覆盖它。"
        case .configurationChanged: return "CLI 配置在编辑期间已变化，请重试。"
        case .missingCapability: return "当前 CodexMeter 安装包缺少 Statusline 回调入口。"
        case .cliNotInstalled: return "未找到官方 agy CLI，请先安装并完成登录。"
        case .refreshTimedOut: return "刷新 Antigravity 额度超时，请确认 agy CLI 已登录且网络正常。"
        case .refreshFailed: return "未能从官方 agy CLI 获取有效额度，请确认已完成登录。"
        }
    }
}

/// 固定路径下的有界文件读写；拒绝最终路径上的符号链接和异常文件类型，原子替换前设置文件权限。
private enum AntigravityStatuslineFiles {
    /// lstat 不跟随最后一段符号链接；不存在返回 nil，其余系统错误按失败处理。
    static func attributes(_ url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw AntigravityStatuslineError.invalidFile
    }

    /// 只读取受限大小的普通文件；不存在与损坏/权限失败具有不同语义。
    static func read(_ url: URL, limit: Int) throws -> Data? {
        guard let info = try attributes(url) else { return nil }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0, info.st_size <= Int64(limit) else {
            throw AntigravityStatuslineError.invalidFile
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw AntigravityStatuslineError.invalidFile }
        defer { _ = close(fd) }
        // 打开后复核实际文件，避免在检查与读取之间被替换为特殊文件而阻塞。
        var opened = stat()
        guard fstat(fd, &opened) == 0, (opened.st_mode & S_IFMT) == S_IFREG else {
            throw AntigravityStatuslineError.invalidFile
        }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                throw AntigravityStatuslineError.invalidFile
            }
            if n == 0 { return result }
            guard result.count + n <= limit else { throw AntigravityStatuslineError.invalidFile }
            result.append(contentsOf: buffer.prefix(n))
        }
    }

    /// 确保专用目录是普通目录；仅新建或收紧本应用独占快照目录的权限。
    static func directory(_ url: URL, privateMode: Bool) throws {
        if let info = try attributes(url) {
            guard (info.st_mode & S_IFMT) == S_IFDIR else { throw AntigravityStatuslineError.invalidFile }
        } else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        if privateMode {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }

    /// 在同一个目录中写入唯一普通临时文件，验证目标类型后原子替换；不产生可读的中间半份 JSON。
    static func write(_ data: Data, to url: URL, mode: Int) throws {
        if let info = try attributes(url), (info.st_mode & S_IFMT) != S_IFREG {
            throw AntigravityStatuslineError.invalidFile
        }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".codexmeter-statusline-\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(mode))
        guard fd >= 0 else { throw AntigravityStatuslineError.invalidFile }
        defer { _ = close(fd); _ = unlink(temp.path) }
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw AntigravityStatuslineError.invalidFile }
                offset += n
            }
        }
        guard fchmod(fd, mode_t(mode)) == 0, rename(temp.path, url.path) == 0 else {
            throw AntigravityStatuslineError.invalidFile
        }
    }
}

/// 官方回调输入的白名单解析与独立本地事实存储；同一文件只保留最后一份完整观测。
struct AntigravityStatuslineStore {
    static let maximumInputBytes = 1_048_576
    static let knownBuckets = ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"]
    let snapshotURL: URL

    /// 允许测试注入专用目录；正常运行使用同一用户的独立快照，不依赖 CWD/App Group。
    init(snapshotURL: URL = AntigravityStatuslineHook.snapshotURL()) {
        self.snapshotURL = snapshotURL
    }

    /// 读取原子落盘后的单份数据；不存在为等待，损坏/未知版本明确抛错，绝不更改采集时间。
    func load() throws -> AntigravityStatuslineFrame? {
        try validateSnapshotParents()
        guard let data = try AntigravityStatuslineFiles.read(snapshotURL, limit: Self.maximumInputBytes) else { return nil }
        guard let frame = try? JSONDecoder().decode(AntigravityStatuslineFrame.self, from: data),
              frame.schemaVersion == 1, frame.capturedAt.timeIntervalSince1970.isFinite,
              Set(frame.buckets.map { $0.id }).count == frame.buckets.count,
              frame.buckets.allSatisfy({ bucket in
                  Self.knownBuckets.contains(bucket.id) &&
                  (bucket.remainingFraction.map { $0.isFinite && (0...1).contains($0) } ?? true) &&
                  (!bucket.disabled || bucket.remainingFraction == nil) &&
                  (bucket.resetsAt.map(Self.validReset) ?? true) &&
                  (bucket.remainingFraction != nil || bucket.resetsAt != nil || bucket.disabled)
              }) else { throw AntigravityStatuslineError.invalidSnapshot }
        return frame
    }

    /// 接受一份合法回调，串行判断账号/空帧后原子保存；返回是否真的更新了本地观测。
    /// 主动短时探针在 initializing 阶段可能暂缺 plan_tier，仅在显式开启 preserveSameAccountPlan 且邮箱一致时保留原套餐名。
    @discardableResult
    func receive(_ data: Data, at capturedAt: Date = Date(), preserveSameAccountPlan: Bool = false) throws -> Bool {
        guard let parsed = Self.parse(data, at: capturedAt) else { return false }
        try validateSnapshotParents()
        let directory = snapshotURL.deletingLastPathComponent()
        try AntigravityStatuslineFiles.directory(directory, privateMode: true)
        let lockURL = directory.appendingPathComponent(".cli-statusline-v1.lock")
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw AntigravityStatuslineError.invalidFile }
        defer { _ = close(fd) }
        var lockInfo = stat()
        guard fstat(fd, &lockInfo) == 0, (lockInfo.st_mode & S_IFMT) == S_IFREG else {
            throw AntigravityStatuslineError.invalidFile
        }
        let deadline = DispatchTime.now().uptimeNanoseconds + 500_000_000
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EAGAIN || errno == EINTR else {
                throw AntigravityStatuslineError.invalidFile
            }
            guard DispatchTime.now().uptimeNanoseconds < deadline else { throw AntigravityStatuslineError.busy }
            usleep(5_000)
        }
        defer { _ = flock(fd, LOCK_UN) }
        let previous = try? load()
        if parsed.buckets.isEmpty {
            // 初始化未给新账号时不覆盖旧观测；已知账号切换必须清掉不可归属的旧数据。
            guard let email = parsed.accountEmail, email != previous?.accountEmail else { return false }
        }
        let resolvedPlan: String?
        if parsed.planName != nil {
            resolvedPlan = parsed.planName
        } else if preserveSameAccountPlan, !parsed.buckets.isEmpty,
                  let email = parsed.accountEmail, email == previous?.accountEmail {
            resolvedPlan = previous?.planName
        } else {
            resolvedPlan = nil
        }
        let frame = AntigravityStatuslineFrame(schemaVersion: parsed.schemaVersion, capturedAt: parsed.capturedAt,
            accountEmail: parsed.accountEmail, planName: resolvedPlan, buckets: parsed.buckets)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try AntigravityStatuslineFiles.write(encoder.encode(frame), to: snapshotURL, mode: 0o600)
        return true
    }

    /// 复核应用私有目录与它的父目录；拒绝经过这些异常符号链接写入其他目录。
    private func validateSnapshotParents() throws {
        let parent = snapshotURL.deletingLastPathComponent()
        for directory in [parent.deletingLastPathComponent(), parent] {
            if let info = try AntigravityStatuslineFiles.attributes(directory), (info.st_mode & S_IFMT) != S_IFDIR {
                throw AntigravityStatuslineError.invalidFile
            }
        }
    }

    /// 只解析官方声明的 product、quota、套餐/账号与真实数值；不执行或保留其他输入字段。
    static func parse(_ data: Data, at capturedAt: Date) -> AntigravityStatuslineFrame? {
        guard data.count <= maximumInputBytes, capturedAt.timeIntervalSince1970.isFinite,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["product"] as? String == "antigravity" else { return nil }
        let quotas: [String: Any]
        if let raw = root["quota"] {
            guard let value = raw as? [String: Any] else { return nil }
            quotas = value
        } else {
            quotas = [:]
        }
        let buckets = knownBuckets.compactMap { id -> AntigravityStatuslineBucket? in
            guard let raw = quotas[id] as? [String: Any] else { return nil }
            let disabled: Bool
            if let value = raw["disabled"] {
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
                disabled = number.boolValue
            } else { disabled = false }
            let fraction: Double?
            if !disabled, let number = raw["remaining_fraction"] as? NSNumber,
               CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite, (0...1).contains(number.doubleValue) {
                fraction = number.doubleValue
            } else { fraction = nil }
            let reset = absoluteResetDate(raw["reset_time"] as? String)
            guard fraction != nil || reset != nil || disabled else { return nil }
            return AntigravityStatuslineBucket(id: id, remainingFraction: fraction, resetsAt: reset, disabled: disabled)
        }
        return AntigravityStatuslineFrame(schemaVersion: 1, capturedAt: capturedAt,
            accountEmail: boundedText(root["email"], limit: 320)?.lowercased(),
            planName: boundedText(root["plan_tier"], limit: 128), buckets: buckets)
    }

    /// 可选身份字段只接受有限无控制字符的文本，不借用旧身份或推断套餐。
    private static func boundedText(_ value: Any?, limit: Int) -> String? {
        guard let s = value as? String else { return nil }
        let text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= limit,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return text
    }

    /// 严格读取完整 RFC3339 日期；拒绝格式化器会自动归一化的非法日、时分秒和尾随字符。
    /// 支持有/无小数秒及显式时区；无法表示的闰秒、Unix epoch 占位保持未知。
    private static func absoluteResetDate(_ value: String?) -> Date? {
        guard let value = value, value.utf8.count <= 64,
              let pattern = try? NSRegularExpression(pattern: #"\A([0-9]{4})-([0-9]{2})-([0-9]{2})[Tt]([0-9]{2}):([0-9]{2}):([0-9]{2})(?:\.([0-9]+))?([Zz]|([+-])([0-9]{2}):([0-9]{2}))\z"#),
              let match = pattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { return nil }
        func part(_ index: Int) -> String? {
            guard let range = Range(match.range(at: index), in: value) else { return nil }
            return String(value[range])
        }
        guard let year = part(1).flatMap(Int.init), (1...9999).contains(year),
              let month = part(2).flatMap(Int.init), (1...12).contains(month),
              let day = part(3).flatMap(Int.init), (1...31).contains(day),
              let hour = part(4).flatMap(Int.init), (0...23).contains(hour),
              let minute = part(5).flatMap(Int.init), (0...59).contains(minute),
              let second = part(6).flatMap(Int.init), (0...59).contains(second) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let local = calendar.date(from: components) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: local)
        guard check.year == year, check.month == month, check.day == day, check.hour == hour,
              check.minute == minute, check.second == second else { return nil }
        var offset = 0
        if let sign = part(9) {
            guard let hours = part(10).flatMap(Int.init), (0...23).contains(hours),
                  let minutes = part(11).flatMap(Int.init), (0...59).contains(minutes) else { return nil }
            offset = (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
        }
        let fraction = part(7).flatMap { Double("0." + String($0.prefix(9))) } ?? 0
        let date = local.addingTimeInterval(fraction - Double(offset))
        guard validReset(date) else { return nil }
        return date
    }

    /// 持久化输入也必须处于可表示的日期范围，避免下游转 Int 秒数时溢出。
    private static func validReset(_ date: Date) -> Bool {
        let epoch = date.timeIntervalSince1970
        return epoch.isFinite && epoch > 0 && epoch < 253_402_300_800
    }
}

/// 由官方 CLI 自行运行的专用原生入口，必须在 GUI、Updater 及任何网络初始化之前分派。
enum AntigravityStatuslineHook {
    static let argument = "--codexmeter-antigravity-statusline"

    /// 返回用户私有的 canonical 文件位置；主进程和回调使用同一路径。
    static func snapshotURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory.appendingPathComponent("Library/Application Support/CodexMeter/Antigravity/cli-statusline-v1.json")
    }

    /// 有界读取 stdin，正常忽略空/无效帧亦成功退出；真正落盘失败只返回不含输入内容的错误。
    static func run(store: AntigravityStatuslineStore = AntigravityStatuslineStore()) -> Int32 {
        var data = Data()
        while data.count <= AntigravityStatuslineStore.maximumInputBytes {
            let remaining = AntigravityStatuslineStore.maximumInputBytes + 1 - data.count
            let next = FileHandle.standardInput.readData(ofLength: min(remaining, 16_384))
            if next.isEmpty { break }
            data.append(next)
        }
        do {
            _ = try store.receive(data)
            return 0
        } catch {
            let message = Data("CodexMeter: Antigravity statusline snapshot write failed.\n".utf8)
            FileHandle.standardError.write(message)
            return 1
        }
    }
}

/// 区分用户级配置是否可用、需修复或存在其他命令；安装状态不等于 CLI 已产生数据。
enum AntigravityStatuslineInstallationState: Equatable {
    case notInstalled, installed, needsRepair, conflict, invalid
}

/// 仅在用户显式触发时管理自己的 Statusline 块；不读取认证文件、不执行现有设置中的命令。
enum AntigravityStatuslineInstaller {
    static let markerName = "antigravity-statusline-v1.marker"
    static let configurationURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity-cli/settings.json")
    private static let maximumConfigBytes = 2 * 1024 * 1024

    /// 计算同一 app bundle 的能力标记；降级至无该资源的旧版不会被回调错误启动。
    static func markerURL(for executableURL: URL) -> URL {
        executableURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources").appendingPathComponent(markerName)
    }

    /// 按 POSIX shell 字面值引用绝对路径，包括单引号；参数均为安装器的固定字符串。
    private static func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }

    /// 生成完整自有命令。缺能力标记或可执行文件直接成功退出，内置状态行不受影响。
    static func command(for executableURL: URL) -> String {
        let binary = quoted(executableURL.path)
        return "if [ -f \(quoted(markerURL(for: executableURL).path)) ] && [ -x \(binary) ]; then exec \(binary) \(AntigravityStatuslineHook.argument); else exit 0; fi"
    }

    /// 仅识别安装器产生的完整命令语法及 CodexMeter app 的合法路径，不通过产品名或参数子串判断归属。
    private static func ownedExecutable(_ command: String) -> URL? {
        let suffix = " \(AntigravityStatuslineHook.argument); else exit 0; fi"
        guard command.hasSuffix(suffix), let range = command.range(of: "; then exec ") else { return nil }
        let end = command.index(command.endIndex, offsetBy: -suffix.count)
        guard range.upperBound < end else { return nil }
        let literal = String(command[range.upperBound..<end])
        guard literal.hasPrefix("'"), literal.hasSuffix("'"), literal.count >= 2 else { return nil }
        let path = String(literal.dropFirst().dropLast()).replacingOccurrences(of: "'\"'\"'", with: "'")
        guard path.hasPrefix("/"), quoted(path) == literal else { return nil }
        let url = URL(fileURLWithPath: path)
        let macOS = url.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        guard url.lastPathComponent == "CodexMeter", macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              contents.deletingLastPathComponent().pathExtension == "app", self.command(for: url) == command else { return nil }
        return url
    }

    /// 读取官方用户级设置的根对象及原始字节，只用于保全其他配置和写前并发复核；不记录正文。
    private static func read(_ url: URL) throws -> (Data?, [String: Any]) {
        guard let data = try AntigravityStatuslineFiles.read(url, limit: maximumConfigBytes) else { return (nil, [:]) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AntigravityStatuslineError.invalidConfiguration
        }
        return (data, object)
    }

    /// 官方字段可以省略并使用默认值，但显式类型损坏时禁止安装、修复或移除。
    private static func validBlock(_ line: [String: Any]) -> Bool {
        if let type = line["type"], (type as? String) != "command" { return false }
        for key in ["enabled", "stack_with_default"] {
            if let value = line[key] {
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
            }
        }
        if let value = line["padding"] {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                number.doubleValue.isFinite, number.doubleValue >= 0,
                number.doubleValue.rounded(.towardZero) == number.doubleValue else { return false }
        }
        return true
    }

    /// 检查 Statusline 是否由本应用管理及是否指向当前路径；异常格式不静默覆盖。
    private static func state(_ value: Any?, executableURL: URL?) -> AntigravityStatuslineInstallationState {
        guard let value = value else { return .notInstalled }
        guard let line = value as? [String: Any], let text = line["command"] as? String, validBlock(line) else { return .invalid }
        guard let old = ownedExecutable(text) else { return .conflict }
        guard let executableURL = executableURL else { return .invalid }
        if old.path == executableURL.path, line["type"] as? String == "command", line["enabled"] as? Bool == true,
           line["stack_with_default"] as? Bool == true,
           FileManager.default.isExecutableFile(atPath: executableURL.path), FileManager.default.fileExists(atPath: markerURL(for: executableURL).path) { return .installed }
        return .needsRepair
    }

    /// 公开只读状态检测，损坏或权限问题归为 invalid 而非未安装。
    static func status(at url: URL = configurationURL, executableURL: URL? = Bundle.main.executableURL) -> AntigravityStatuslineInstallationState {
        do { return state(try read(url).1["statusLine"], executableURL: executableURL) }
        catch { return .invalid }
    }

    /// 只写本应用的 block；设置在读写之间改变时拒绝覆盖，保留原有文件权限及全部其他键。
    private static func save(_ object: [String: Any], original: Data?, at url: URL) throws {
        try AntigravityStatuslineFiles.directory(url.deletingLastPathComponent(), privateMode: false)
        guard try AntigravityStatuslineFiles.read(url, limit: maximumConfigBytes) == original else {
            throw AntigravityStatuslineError.configurationChanged
        }
        let attributes = try AntigravityStatuslineFiles.attributes(url)
        // 原子 rename 不应绕过用户显式设置的只读权限/ACL；失败时不覆盖原文件。
        if let existing = attributes {
            guard (existing.st_mode & 0o222) != 0, FileManager.default.isWritableFile(atPath: url.path) else {
                throw AntigravityStatuslineError.invalidFile
            }
        }
        guard FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path) else {
            throw AntigravityStatuslineError.invalidFile
        }
        let mode = attributes.map { Int($0.st_mode & 0o777) } ?? 0o600
        let output = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        guard output.count <= maximumConfigBytes else { throw AntigravityStatuslineError.invalidConfiguration }
        try AntigravityStatuslineFiles.write(output, to: url, mode: mode)
    }

    /// 用户点击安装/修复时建立自有 Statusline；拒绝第三方配置，重复正常安装不写文件。
    static func install(at url: URL = configurationURL, executableURL: URL? = Bundle.main.executableURL) throws {
        guard let exe = executableURL, ownedExecutable(command(for: exe)) != nil,
              FileManager.default.isExecutableFile(atPath: exe.path), FileManager.default.fileExists(atPath: markerURL(for: exe).path) else {
            throw AntigravityStatuslineError.missingCapability
        }
        let (original, loaded) = try read(url)
        var object = loaded
        switch state(object["statusLine"], executableURL: exe) {
        case .installed: return
        case .conflict: throw AntigravityStatuslineError.configurationConflict
        case .invalid: throw AntigravityStatuslineError.invalidConfiguration
        case .notInstalled, .needsRepair: break
        }
        var line = object["statusLine"] as? [String: Any] ?? [:]
        line["type"] = "command"; line["command"] = command(for: exe); line["enabled"] = true; line["stack_with_default"] = true
        object["statusLine"] = line
        try save(object, original: original, at: url)
    }

    /// 仅移除已确认归属自己的块；不清除已有额度文件、其他设置或用户登录状态。
    static func remove(at url: URL = configurationURL, executableURL: URL? = Bundle.main.executableURL) throws {
        let (original, loaded) = try read(url)
        var object = loaded
        guard let value = object["statusLine"] else { return }
        guard let line = value as? [String: Any], let text = line["command"] as? String, validBlock(line) else {
            throw AntigravityStatuslineError.invalidConfiguration
        }
        guard ownedExecutable(text) != nil else { throw AntigravityStatuslineError.configurationConflict }
        object.removeValue(forKey: "statusLine")
        try save(object, original: original, at: url)
    }
}

/// 通过官方 `agy` CLI 的会话级 `--settings` 短时拉起并收取最新 Statusline 额度帧；
/// 不发送模型消息、不修改全局 CLI 配置、不触碰认证文件，收到有效配额后立即终止整个子进程组并清理临时目录。
struct AntigravityStatuslineCLIProber {
    // 慢网或跨国链路下冷启动可能串行发起多次官方认证/配额接口，45 秒上限兼顾高成功率与后台不阻塞 UI。
    static let defaultTimeoutSeconds: TimeInterval = 45.0
    private static let partialSettleSeconds: TimeInterval = 0.35
    private static let terminationGraceSeconds: TimeInterval = 1.5

    let executableURL: URL?
    let homeDirectory: URL
    let environment: [String: String]
    let timeoutSeconds: TimeInterval
    let inheritSystemProxy: Bool

    /// 允许测试注入模拟可执行文件与隔离目录；运行期默认自动探测本机官方 `agy` 安装位置并透传 macOS 系统代理。
    init(
        executableURL: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeoutSeconds: TimeInterval = AntigravityStatuslineCLIProber.defaultTimeoutSeconds,
        inheritSystemProxy: Bool = true
    ) {
        self.executableURL = executableURL
        self.homeDirectory = homeDirectory
        self.environment = environment
        self.timeoutSeconds = max(0.5, timeoutSeconds)
        self.inheritSystemProxy = inheritSystemProxy
    }

    /// 解析官方 `agy` 可执行路径；显式覆盖常见用户安装目录，避免 macOS GUI 进程缺少 `~/.local/bin` 导致找不到命令。
    func resolveExecutable() -> URL? {
        if let explicit = executableURL {
            return FileManager.default.isExecutableFile(atPath: explicit.path) ? explicit : nil
        }
        var candidates: [URL] = [
            homeDirectory.appendingPathComponent(".local/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy")
        ]
        if let rawPath = environment["PATH"] {
            for entry in rawPath.split(separator: ":") {
                let dir = String(entry).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !dir.isEmpty else { continue }
                candidates.append(URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent("agy"))
            }
        }
        var seen = Set<String>()
        for url in candidates {
            let path = url.standardizedFileURL.path
            guard seen.insert(path).inserted else { continue }
            if FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    /// 启动隔离 PTY 会话获取最新有效额度，写入独立快照后返回最新帧；超时、取消或退出无有效帧时抛错且不破坏旧快照。
    @discardableResult
    func probe(
        store: AntigravityStatuslineStore = AntigravityStatuslineStore(),
        now: () -> Date = { Date() },
        isCancelled: () -> Bool = { false }
    ) throws -> AntigravityStatuslineFrame {
        guard let binary = resolveExecutable() else {
            throw AntigravityStatuslineError.cliNotInstalled
        }
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexmeter-agy-probe-\(UUID().uuidString)", isDirectory: true)
        let cwdDir = tempRoot.appendingPathComponent("cwd", isDirectory: true)
        let framesDir = tempRoot.appendingPathComponent("frames", isDirectory: true)
        let captureScript = tempRoot.appendingPathComponent("capture.sh")
        let settingsFile = tempRoot.appendingPathComponent("settings.json")

        try FileManager.default.createDirectory(at: cwdDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let quotedFramesDir = Self.shellQuoted(framesDir.path)
        let scriptText = "#!/bin/sh\nset -e\ntmp=\(quotedFramesDir)/.tmp.$$\n/bin/cat > \"$tmp\"\n/bin/mv \"$tmp\" \(quotedFramesDir)/frame.$$.json\n"
        try AntigravityStatuslineFiles.write(Data(scriptText.utf8), to: captureScript, mode: 0o700)

        let settingsObject: [String: Any] = [
            "statusLine": [
                "type": "command",
                "command": Self.shellQuoted(captureScript.path),
                "enabled": true,
                "stack_with_default": true
            ]
        ]
        let settingsData = try JSONSerialization.data(withJSONObject: settingsObject, options: [.sortedKeys])
        try AntigravityStatuslineFiles.write(settingsData, to: settingsFile, mode: 0o600)

        var masterFD: Int32 = -1
        var slaveFD: Int32 = -1
        var windowSize = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&masterFD, &slaveFD, nil, nil, &windowSize) == 0, masterFD >= 0, slaveFD >= 0 else {
            throw AntigravityStatuslineError.refreshFailed
        }
        defer {
            if masterFD >= 0 { _ = close(masterFD) }
            if slaveFD >= 0 { _ = close(slaveFD) }
        }
        _ = fcntl(masterFD, F_SETFD, FD_CLOEXEC)
        let currentFlags = fcntl(masterFD, F_GETFL)
        if currentFlags >= 0 {
            _ = fcntl(masterFD, F_SETFL, currentFlags | O_NONBLOCK)
        }

        let systemProxies = inheritSystemProxy ? Self.currentSystemProxyEnvironment() : [:]
        let pid = try Self.spawnIsolated(
            executable: binary,
            arguments: [binary.path, "--settings", settingsFile.path, "--log-file", "/dev/null"],
            workingDirectory: cwdDir,
            environment: Self.buildEnvironment(
                base: environment,
                binaryDirectory: binary.deletingLastPathComponent().path,
                systemProxies: systemProxies
            ),
            slaveFD: slaveFD,
            masterFD: masterFD
        )
        // 父进程无需保留从端句柄，及时关闭以便子进程退出后主端收到 EOF。
        _ = close(slaveFD)
        slaveFD = -1

        var childExited = false
        defer {
            if !childExited {
                Self.terminateProcessGroup(pid: pid, graceSeconds: Self.terminationGraceSeconds)
            }
        }

        let startTime = Date()
        let deadline = startTime.addingTimeInterval(timeoutSeconds)
        var capturedData: Data?
        var capturedBucketCount = 0
        var firstCaptureAt: Date?
        var inspectedFiles = Set<String>()
        var drainBuffer = [UInt8](repeating: 0, count: 8192)

        while true {
            if isCancelled() {
                throw AntigravityStatuslineError.refreshFailed
            }
            // 持续排空 PTY 输出缓冲区，防止 TUI 写满管道后阻塞状态行回调。
            while true {
                let n = drainBuffer.withUnsafeMutableBytes { Darwin.read(masterFD, $0.baseAddress, $0.count) }
                if n <= 0 { break }
            }

            Self.scanCapturedFrames(
                in: framesDir,
                inspected: &inspectedFiles,
                bestData: &capturedData,
                bestBucketCount: &capturedBucketCount,
                firstCaptureAt: &firstCaptureAt
            )
            if capturedBucketCount >= AntigravityStatuslineStore.knownBuckets.count {
                break
            }
            if let first = firstCaptureAt, Date().timeIntervalSince(first) >= Self.partialSettleSeconds {
                break
            }

            var status: Int32 = 0
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid || (waited < 0 && errno == ECHILD) {
                childExited = true
                // 子进程退出瞬间可能刚完成最后一帧重命名，再补扫一次。
                Self.scanCapturedFrames(
                    in: framesDir,
                    inspected: &inspectedFiles,
                    bestData: &capturedData,
                    bestBucketCount: &capturedBucketCount,
                    firstCaptureAt: &firstCaptureAt
                )
                break
            }

            if Date() >= deadline {
                break
            }
            usleep(50_000)
        }

        if let data = capturedData {
            _ = try store.receive(data, at: now(), preserveSameAccountPlan: true)
            guard let frame = try store.load(), !frame.buckets.isEmpty else {
                throw AntigravityStatuslineError.refreshFailed
            }
            return frame
        }
        if !childExited && Date() >= deadline {
            throw AntigravityStatuslineError.refreshTimedOut
        }
        throw AntigravityStatuslineError.refreshFailed
    }

    /// 扫描临时目录中新出现的原子帧文件，优先保留桶数最完整的合法观测。
    private static func scanCapturedFrames(
        in framesDir: URL,
        inspected: inout Set<String>,
        bestData: inout Data?,
        bestBucketCount: inout Int,
        firstCaptureAt: inout Date?
    ) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: framesDir.path) else { return }
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            guard inspected.insert(name).inserted else { continue }
            let fileURL = framesDir.appendingPathComponent(name)
            guard let data = try? AntigravityStatuslineFiles.read(fileURL, limit: AntigravityStatuslineStore.maximumInputBytes),
                  let parsed = AntigravityStatuslineStore.parse(data, at: Date()),
                  !parsed.buckets.isEmpty else {
                continue
            }
            if parsed.buckets.count >= bestBucketCount {
                bestData = data
                bestBucketCount = parsed.buckets.count
                if firstCaptureAt == nil {
                    firstCaptureAt = Date()
                }
            }
        }
    }

    /// 使用 posix_spawn 创建独立进程组并绑定 PTY 从端，便于超时或收帧后整组清理。
    private static func spawnIsolated(
        executable: URL,
        arguments: [String],
        workingDirectory: URL,
        environment: [String: String],
        slaveFD: Int32,
        masterFD: Int32
    ) throws -> pid_t {
        var actions: posix_spawn_file_actions_t? = nil
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            throw AntigravityStatuslineError.refreshFailed
        }
        defer { posix_spawn_file_actions_destroy(&actions) }

        posix_spawn_file_actions_adddup2(&actions, slaveFD, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, slaveFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, slaveFD, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, slaveFD)
        posix_spawn_file_actions_addclose(&actions, masterFD)
        posix_spawn_file_actions_addchdir_np(&actions, workingDirectory.path)

        var attr: posix_spawnattr_t? = nil
        guard posix_spawnattr_init(&attr) == 0 else {
            throw AntigravityStatuslineError.refreshFailed
        }
        defer { posix_spawnattr_destroy(&attr) }

        // 使用独立会话（含新进程组）启动，避免继承父进程控制终端引发 SIGTTIN/SIGTTOU 挂起，并支持按进程组整组回收。
        let flags = Int16(POSIX_SPAWN_SETSID)
        posix_spawnattr_setflags(&attr, flags)

        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { for ptr in argv { if let p = ptr { free(p) } } }

        let envPairs = environment.map { "\($0.key)=\($0.value)" }
        let envp: [UnsafeMutablePointer<CChar>?] = envPairs.map { strdup($0) } + [nil]
        defer { for ptr in envp { if let p = ptr { free(p) } } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable.path, &actions, &attr, argv, envp)
        guard rc == 0, pid > 0 else {
            throw AntigravityStatuslineError.refreshFailed
        }
        return pid
    }

    /// 先向子进程组发送 SIGTERM，超时未退出再升级为 SIGKILL 并回收僵尸进程。
    private static func terminateProcessGroup(pid: pid_t, graceSeconds: TimeInterval) {
        _ = kill(-pid, SIGTERM)
        _ = kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(graceSeconds)
        var status: Int32 = 0
        while Date() < deadline {
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid || (waited < 0 && errno == ECHILD) {
                return
            }
            usleep(25_000)
        }
        _ = kill(-pid, SIGKILL)
        _ = kill(pid, SIGKILL)
        _ = waitpid(pid, &status, 0)
    }

    /// 读取当前 macOS 系统动态代理配置，补齐 LaunchServices 启动的 GUI 进程默认缺失的代理环境变量。
    static func currentSystemProxyEnvironment() -> [String: String] {
        guard let raw = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return [:] }
        return systemProxyEnvironment(from: raw)
    }

    /// 将 macOS 系统代理字典转换为 Go CLI 可识别的环境变量；SOCKS 与 HTTP 同开时优先仅注入 SOCKS5，避免混合端口 HTTP CONNECT 阻塞。
    static func systemProxyEnvironment(from proxies: [String: Any]) -> [String: String] {
        var result: [String: String] = [:]
        func hostPort(_ enableKey: String, _ hostKey: String, _ portKey: String) -> (String, Int)? {
            guard let enabled = proxies[enableKey] as? NSNumber, enabled.intValue != 0,
                  let rawHost = proxies[hostKey] as? String else { return nil }
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty,
                  let portNumber = proxies[portKey] as? NSNumber,
                  CFGetTypeID(portNumber) != CFBooleanGetTypeID(),
                  (1...65535).contains(portNumber.intValue) else { return nil }
            let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
            return (formattedHost, portNumber.intValue)
        }

        if let (host, port) = hostPort(kSCPropNetProxiesSOCKSEnable as String,
                                       kSCPropNetProxiesSOCKSProxy as String,
                                       kSCPropNetProxiesSOCKSPort as String) {
            let value = "socks5://\(host):\(port)"
            result["all_proxy"] = value
            result["ALL_PROXY"] = value
        } else {
            if let (host, port) = hostPort(kSCPropNetProxiesHTTPEnable as String,
                                           kSCPropNetProxiesHTTPProxy as String,
                                           kSCPropNetProxiesHTTPPort as String) {
                let value = "http://\(host):\(port)"
                result["http_proxy"] = value
                result["HTTP_PROXY"] = value
            }
            if let (host, port) = hostPort(kSCPropNetProxiesHTTPSEnable as String,
                                           kSCPropNetProxiesHTTPSProxy as String,
                                           kSCPropNetProxiesHTTPSPort as String) {
                let value = "http://\(host):\(port)"
                result["https_proxy"] = value
                result["HTTPS_PROXY"] = value
            }
        }

        if !result.isEmpty, let exceptions = proxies[kSCPropNetProxiesExceptionsList as String] as? [String] {
            let cleaned = exceptions
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !$0.hasPrefix("<") }
            if !cleaned.isEmpty {
                let joined = cleaned.joined(separator: ",")
                result["no_proxy"] = joined
                result["NO_PROXY"] = joined
            }
        }
        return result
    }

    /// 为非交互 PTY 探针准备最小终端环境变量，同时保留既有登录凭据定位所需的 HOME/PATH，并在未显式设置代理时透传系统代理。
    static func buildEnvironment(
        base: [String: String],
        binaryDirectory: String,
        systemProxies: [String: String] = [:]
    ) -> [String: String] {
        var env = base
        env["TERM"] = "xterm-256color"
        env["COLUMNS"] = "80"
        env["LINES"] = "24"
        env["NO_COLOR"] = "1"
        let standardPath = "\(binaryDirectory):/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(binaryDirectory):\(existing)"
        } else {
            env["PATH"] = standardPath
        }
        let explicitProxyKeys = ["http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"]
        let hasExplicitProxy = explicitProxyKeys.contains { key in
            guard let value = env[key] else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !hasExplicitProxy {
            for (key, value) in systemProxies {
                if env[key] == nil || env[key]?.isEmpty == true {
                    env[key] = value
                }
            }
        }
        return env
    }

    /// 按 POSIX shell 单引号安全转义路径，避免空格或单引号注入。
    private static func shellQuoted(_ path: String) -> String {
        return "'" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

#if swift(>=5.5)
extension AntigravityStatuslineBucket: Sendable {}
extension AntigravityStatuslineFrame: Sendable {}
extension AntigravityStatuslineStore: Sendable {}
extension AntigravityStatuslineInstallationState: Sendable {}
extension AntigravityStatuslineCLIProber: Sendable {}
#endif
