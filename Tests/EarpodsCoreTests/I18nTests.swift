import Foundation
import Testing
@testable import EarpodsCore

@Suite("I18n")
struct I18nTests {
    /// 定位项目根目录下的 `Resources/i18n`。
    private static var configDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // EarpodsCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // 项目根
            .appendingPathComponent("Resources/i18n", isDirectory: true)
    }

    private static func placeholders(in text: String) -> Set<String> {
        let pattern = try! NSRegularExpression(pattern: #"\{([A-Za-z0-9_]+)\}"#)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return Set(pattern.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            return String(text[Range(match.range(at: 1), in: text)!])
        })
    }

    @Test func allLocaleConfigsLoadWithIdenticalKeys() {
        let i18n = I18n(directoryURL: Self.configDirectory, userDefaults: UserDefaults(suiteName: "i18n.test.parity")!)
        #expect(Set(i18n.availableLocales) == Set(I18nLocale.allCases))

        let base = i18n.tables[.zhHans]
        #expect(base != nil && (base?.count ?? 0) > 100)
        for locale in I18nLocale.allCases {
            let table = i18n.tables[locale]
            #expect(table?.keys == base?.keys)
            #expect(table?.nativeName?.isEmpty == false)
            for (key, value) in i18n.tables[locale]!.entries {
                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "空文案: \(locale.rawValue).\(key)")
                #expect(Self.placeholders(in: value) == Self.placeholders(in: base!.value(forKey: key)!),
                        "占位符不一致: \(locale.rawValue).\(key)")
            }
        }
    }

    @Test func localeIdentifierResolution() {
        #expect(I18nLocale(identifier: "zh-CN") == .zhHans)
        #expect(I18nLocale(identifier: "zh_CN") == .zhHans)
        #expect(I18nLocale(identifier: "zh-SG") == .zhHans)
        #expect(I18nLocale(identifier: "zh-TW") == .zhHant)
        #expect(I18nLocale(identifier: "zh-HK") == .zhHant)
        #expect(I18nLocale(identifier: "zh-Hant-TW") == .zhHant)
        #expect(I18nLocale(identifier: "en-US") == .en)
        #expect(I18nLocale(identifier: "ja-JP") == nil)
        #expect(I18nLocale.resolve(preferredLanguages: ["ja-JP", "zh-HK", "en-US"]) == .zhHant)
        #expect(I18nLocale.resolve(preferredLanguages: ["fr-FR"]) == .en)
    }

    @Test func localizationSwitchAndInterpolation() {
        let defaults = UserDefaults(suiteName: "i18n.test.switch")!
        defaults.removePersistentDomain(forName: "i18n.test.switch")
        let i18n = I18n(directoryURL: Self.configDirectory, userDefaults: defaults)

        i18n.setLocale(.zhHans)
        #expect(i18n.localize("menu.preferences") == "偏好设置…")
        #expect(i18n.localize("app.statusHidSeized", ["names": "EarPods"]) == "HID 已独占：EarPods")

        i18n.setLocale(.zhHant)
        #expect(i18n.localize("menu.preferences") == "偏好設定…")
        #expect(i18n.localize("hud.recognizing") == "正在辨識…")

        i18n.setLocale(.en)
        #expect(i18n.localize("menu.preferences") == "Settings…")
        #expect(i18n.localize("hud.listening") == "Listening…")
        // 未传入的占位符（如 URL 模板 {appid}）应保持原样
        #expect(i18n.localize("settings.recognition.tencentAppIDPrompt") == "Required when the streaming URL contains {appid}")

        i18n.setLocale(nil)
        #expect(i18n.preferredLanguage == I18n.systemPreference)
        #expect(defaults.string(forKey: I18n.preferenceKey) == I18n.systemPreference)

        #expect(i18n.localize("not.existing.key") == "not.existing.key")
    }

    @Test func fallbackToDefaultLocaleWhenKeyMissingInActiveTable() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("earpods-i18n-fallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        for locale in I18nLocale.allCases {
            let source = Self.configDirectory.appendingPathComponent("\(locale.rawValue).json")
            var object = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as! [String: Any]
            if locale == .en {
                var common = object["common"] as! [String: Any]
                common.removeValue(forKey: "refresh")
                object["common"] = common
            }
            let data = try JSONSerialization.data(withJSONObject: object)
            try data.write(to: tmp.appendingPathComponent("\(locale.rawValue).json"))
        }

        let i18n = I18n(directoryURL: tmp, userDefaults: UserDefaults(suiteName: "i18n.test.fallback")!)
        i18n.setLocale(.en)
        #expect(i18n.localize("common.refresh") == "刷新")
        #expect(i18n.localize("common.none") == "None")
    }
}
