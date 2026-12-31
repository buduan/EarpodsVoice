import Combine
import EarpodsCore
import Foundation

/// 配置持久化（UserDefaults JSON）。各云端服务商的 API Key / SecretKey 按服务商独立存入 macOS 钥匙串。
@MainActor
final class SettingsStore: ObservableObject {
    private static let defaultsKey = "EarpodsVoice.settings.v1"

    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            save()
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = decoded
        } else {
            settings = AppSettings()
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(settings)
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        } catch {
            DiagnosticsLog.shared.error(L10n("error.saveSettingsFailed", ["message": error.localizedDescription]))
        }
    }

    func resetToDefaults() {
        settings = AppSettings()
    }

    // MARK: - 按服务商隔离的钥匙串凭证管理

    private static func apiKeyAccount(for provider: CloudASRProvider) -> String {
        "cloudASR.apiKey.\(provider.rawValue)"
    }
    private static let legacyAPIKeyAccount = "customAPIKey"
    private static let tencentSecretIDAccount = "cloudASR.tencent.secretID"
    private static let tencentSecretKeyAccount = "cloudASR.tencent.secretKey"

    func apiKey(for provider: CloudASRProvider) -> String {
        if let val = KeychainStore.read(account: Self.apiKeyAccount(for: provider)), !val.isEmpty {
            return val
        }
        // 兼容迁移 v1.0 旧版钥匙串条目到 Whisper / 自定义服务
        if provider == .whisper || provider == .custom {
            return KeychainStore.read(account: Self.legacyAPIKeyAccount) ?? ""
        }
        return ""
    }

    func setAPIKey(_ newValue: String, for provider: CloudASRProvider) {
        objectWillChange.send()
        let account = Self.apiKeyAccount(for: provider)
        if newValue.isEmpty {
            KeychainStore.delete(account: account)
        } else {
            KeychainStore.write(newValue, account: account)
        }
    }

    var tencentSecretID: String {
        get { KeychainStore.read(account: Self.tencentSecretIDAccount) ?? "" }
        set {
            objectWillChange.send()
            if newValue.isEmpty {
                KeychainStore.delete(account: Self.tencentSecretIDAccount)
            } else {
                KeychainStore.write(newValue, account: Self.tencentSecretIDAccount)
            }
        }
    }

    var tencentSecretKey: String {
        get { KeychainStore.read(account: Self.tencentSecretKeyAccount) ?? "" }
        set {
            objectWillChange.send()
            if newValue.isEmpty {
                KeychainStore.delete(account: Self.tencentSecretKeyAccount)
            } else {
                KeychainStore.write(newValue, account: Self.tencentSecretKeyAccount)
            }
        }
    }

    func credentials(for provider: CloudASRProvider) -> CloudASRCredentials {
        CloudASRCredentials(
            apiKey: apiKey(for: provider),
            tencentSecretID: tencentSecretID,
            tencentSecretKey: tencentSecretKey
        )
    }
}
