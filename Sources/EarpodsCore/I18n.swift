import Combine
import Foundation

// MARK: - 支持的语言

/// i18n 配置文件所支持的语言标识，对应 `Resources/i18n/<rawValue>.json`。
public enum I18nLocale: String, CaseIterable, Codable, Sendable, Identifiable {
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en = "en"

    public var id: String { rawValue }

    /// 语言自身的本地化名称（用于语言选择列表）。
    public var displayName: String {
        switch self {
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        }
    }

    /// 从 `zh_CN` / `zh-TW` / `en-US` 等字符串解析支持的语言；不支持时返回 nil。
    public init?(identifier: String) {
        let normalized = identifier.replacingOccurrences(of: "_", with: "-")
        let locale = Locale(identifier: normalized)
        let language = locale.language.languageCode?.identifier.lowercased() ?? ""
        let script = locale.language.script?.identifier.lowercased() ?? ""
        let region = locale.region?.identifier.uppercased() ?? ""
        switch language {
        case "zh":
            if script == "hant" || ["TW", "HK", "MO"].contains(region) {
                self = .zhHant
            } else {
                self = .zhHans
            }
        case "en":
            self = .en
        default:
            return nil
        }
    }

    /// 根据系统语言解析；不受支持的系统语言回退到英文。
    public static func resolve(locale: Locale) -> I18nLocale {
        let identifier = locale.identifier
        let language = locale.language.languageCode?.identifier.lowercased() ?? ""
        let script = locale.language.script?.identifier.lowercased() ?? ""
        let region = locale.region?.identifier.uppercased() ?? ""
        if language == "zh" {
            let traditional = script == "hant"
                || ["TW", "HK", "MO"].contains(region)
                || identifier.lowercased().contains("hant")
            return traditional ? .zhHant : .zhHans
        }
        return .en
    }

    /// 按 macOS 首选语言列表依次匹配，全部不支持时回退到英文。
    public static func resolve(preferredLanguages: [String]) -> I18nLocale {
        for tag in preferredLanguages {
            if let matched = I18nLocale(identifier: tag) {
                return matched
            }
        }
        return .en
    }
}

// MARK: - 语言表

/// 单个语言的扁平化键值表（JSON 嵌套结构按 `.` 展开，例如 `settings.general.language`）。
public struct I18nTable: Sendable {
    public let locale: I18nLocale
    public let entries: [String: String]

    public init(locale: I18nLocale, entries: [String: String]) {
        self.locale = locale
        self.entries = entries
    }

    public var nativeName: String? { entries["meta.nativeName"] }
    public var count: Int { entries.count }
    public var keys: Set<String> { Set(entries.keys) }

    public func value(forKey key: String) -> String? { entries[key] }
}

// MARK: - 加载与管理

/// 从 `i18n/*.json` 配置文件加载文案，支持跟随系统语言或手动覆盖、缺失 key 回退与占位符插值。
///
/// 用法：
/// ```swift
/// let text = I18n.shared.localize("menu.quit")
/// let text = L10n("app.statusHidSeized", ["names": "EarPods"])
/// ```
///
/// 配置文件查找顺序：显式目录 → 环境变量 `EARPODS_I18N_DIR` → App Bundle 的 `Resources/i18n`
/// → 从 Bundle / 可执行文件向上查找 `<项目根>/Resources/i18n`（便于 `swift run` / `swift test` 调试）。
public final class I18n: ObservableObject {
    /// 用户手动覆盖语言时保存在 UserDefaults 中的键；值为 `"system"` 表示跟随系统。
    public static let preferenceKey = "EarpodsVoice.i18n.locale"
    public static let systemPreference = "system"
    public static let defaultLocale: I18nLocale = .zhHans

    public static let shared = I18n()

    @Published public private(set) var locale: I18nLocale
    @Published public private(set) var preferredLanguage: String
    @Published public private(set) var tables: [I18nLocale: I18nTable] = [:]

    private let directoryURL: URL?
    private let defaults: UserDefaults
    private var localeObserver: NSObjectProtocol?

    public init(directoryURL: URL? = nil, userDefaults: UserDefaults = .standard) {
        self.directoryURL = directoryURL
        self.defaults = userDefaults
        let stored = userDefaults.string(forKey: Self.preferenceKey)
        let preference = (stored?.isEmpty == false) ? stored! : Self.systemPreference
        self.preferredLanguage = preference
        self.locale = Self.resolvePreference(preference)
        _ = reload()
        localeObserver = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshSystemLocale()
        }
    }

    deinit {
        if let localeObserver {
            NotificationCenter.default.removeObserver(localeObserver)
        }
    }

    /// 当系统语言变化时调用；仅在「跟随系统」模式下更新当前语言。
    public func refreshSystemLocale() {
        guard preferredLanguage == Self.systemPreference || preferredLanguage == "auto" else { return }
        let resolved = Self.resolvePreference(preferredLanguage)
        guard resolved != locale else { return }
        locale = resolved
        objectWillChange.send()
    }

    /// 已成功加载的语言列表。
    public var availableLocales: [I18nLocale] {
        I18nLocale.allCases.filter { tables[$0] != nil }
    }

    /// 重新从磁盘加载所有语言的配置文件（开发期修改 JSON 后可调用）。
    @discardableResult
    public func reload() -> Bool {
        guard let dir = Self.locateDirectory(explicit: directoryURL) else {
            tables = [:]
            return false
        }
        var loaded: [I18nLocale: I18nTable] = [:]
        for loc in I18nLocale.allCases {
            let url = dir.appendingPathComponent("\(loc.rawValue).json")
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            var entries: [String: String] = [:]
            Self.flatten(json, prefix: "", into: &entries)
            loaded[loc] = I18nTable(locale: loc, entries: entries)
        }
        tables = loaded
        return !loaded.isEmpty
    }

    /// 设置语言偏好：`"system"` 跟随系统语言，其余为 `I18nLocale.rawValue`。
    public func setPreferredLanguage(_ value: String) {
        let resolved = Self.resolvePreference(value)
        defaults.set(value, forKey: Self.preferenceKey)
        preferredLanguage = value
        locale = resolved
        objectWillChange.send()
    }

    /// 便捷方法：直接切换到指定语言（传 nil 恢复跟随系统）。
    public func setLocale(_ locale: I18nLocale?) {
        setPreferredLanguage(locale?.rawValue ?? Self.systemPreference)
    }

    /// 取文案：当前语言 → 默认语言（简体中文）→ key 本身；并替换 `{name}` 占位符。
    public func localize(_ key: String, _ args: [String: String] = [:]) -> String {
        let template = tables[locale]?.value(forKey: key)
            ?? tables[Self.defaultLocale]?.value(forKey: key)
            ?? key
        return Self.interpolate(template, with: args)
    }

    /// 替换 `{name}` 形式的占位符；未传入的占位符保持原样（如 URL 模板中的 `{appid}`）。
    public static func interpolate(_ template: String, with args: [String: String]) -> String {
        guard !args.isEmpty else { return template }
        var result = template
        for (name, value) in args {
            result = result.replacingOccurrences(of: "{\(name)}", with: value)
        }
        return result
    }

    private static func resolvePreference(_ value: String?) -> I18nLocale {
        guard let value, !value.isEmpty,
              value != systemPreference, value != "auto" else {
            return I18nLocale.resolve(preferredLanguages: Locale.preferredLanguages)
        }
        if let parsed = I18nLocale(rawValue: value.replacingOccurrences(of: "_", with: "-")) {
            return parsed
        }
        return I18nLocale.resolve(preferredLanguages: Locale.preferredLanguages)
    }

    private static func flatten(_ object: [String: Any], prefix: String, into entries: inout [String: String]) {
        for (key, value) in object {
            let fullKey = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let dict = value as? [String: Any] {
                flatten(dict, prefix: fullKey, into: &entries)
            } else if let str = value as? String {
                entries[fullKey] = str
            }
        }
    }

    private static func locateDirectory(explicit: URL?) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let explicit { candidates.append(explicit) }
        if let env = ProcessInfo.processInfo.environment["EARPODS_I18N_DIR"], !env.isEmpty {
            candidates.append(URL(fileURLWithPath: env))
        }
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("i18n", isDirectory: true))
        }

        var roots: [URL] = [
            Bundle.main.bundleURL,
            URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true),
        ]
        if let exec = Bundle.main.executableURL {
            roots.append(exec.deletingLastPathComponent())
        }
        if let arg0 = CommandLine.arguments.first, !arg0.isEmpty {
            roots.append(URL(fileURLWithPath: arg0).deletingLastPathComponent())
        }
        for root in roots {
            var current: URL? = root
            for _ in 0..<7 {
                guard let dir = current else { break }
                candidates.append(dir.appendingPathComponent("Resources/i18n", isDirectory: true))
                candidates.append(dir.appendingPathComponent("i18n", isDirectory: true))
                current = dir.deletingLastPathComponent()
            }
        }

        let marker = "\(I18nLocale.zhHans.rawValue).json"
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent(marker).path) }
    }
}

/// 便捷访问入口，等价于 `I18n.shared.localize(key, args)`。
public func L10n(_ key: String, _ args: [String: String] = [:]) -> String {
    I18n.shared.localize(key, args)
}
