import CryptoKit
import Foundation

/// 腾讯云 ASR（Hy ASR 3.0）鉴权签名生成器：
/// 1. 实时语音识别 WebSocket v2 (`HMAC-SHA1` URL 签名)
/// 2. 一句话识别 API 3.0 `SentenceRecognition` (`TC3-HMAC-SHA256` Header 签名)
public enum TencentCloudSigner {

    public enum SignError: Error, Equatable, LocalizedError {
        case missingAppID
        case missingSecretCredentials
        case invalidEndpointURL(String)

        public var errorDescription: String? {
            switch self {
            case .missingAppID:
                return L10n("error.missingTencentAppID")
            case .missingSecretCredentials:
                return L10n("error.missingTencentSecrets")
            case .invalidEndpointURL(let u):
                return L10n("error.invalidURL", ["url": u])
            }
        }
    }

    // MARK: - 1. 实时语音识别 WebSocket v2 签名 (HMAC-SHA1)

    /// 构造带 `signature` 的腾讯云实时语音识别 WebSocket URL。
    /// - Parameters:
    ///   - endpointTemplate: 支持 `wss://asr.cloud.tencent.com/asr/v2/{appid}` 或已填入 appid 的自定义地址
    ///   - appID: 腾讯云账号 AppID
    ///   - secretID: SecretId
    ///   - secretKey: SecretKey
    ///   - engineModelType: 模型名称，如 `Hy-ASR` 或 `16k_zh`
    ///   - voiceID: 本次音频流唯一标识
    ///   - timestamp: 当前秒级时间戳
    ///   - nonce: 随机正整数
    ///   - voiceFormat: 1 = pcm, 12 = wav
    public static func buildRealtimeWebSocketURL(
        endpointTemplate: String,
        appID: String,
        secretID: String,
        secretKey: String,
        engineModelType: String,
        voiceID: String,
        timestamp: Int,
        nonce: Int,
        voiceFormat: Int = 1,
        needVAD: Int = 1
    ) throws -> URL {
        let cleanSecretID = secretID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSecretKey = secretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanSecretID.isEmpty, !cleanSecretKey.isEmpty else {
            throw SignError.missingSecretCredentials
        }

        var rawEndpoint = endpointTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if rawEndpoint.contains("{appid}") || rawEndpoint.contains("<appid>") {
            guard !cleanAppID.isEmpty else { throw SignError.missingAppID }
            rawEndpoint = rawEndpoint
                .replacingOccurrences(of: "{appid}", with: cleanAppID)
                .replacingOccurrences(of: "<appid>", with: cleanAppID)
        } else if rawEndpoint.hasSuffix("/asr/v2") || rawEndpoint.hasSuffix("/asr/v2/") {
            guard !cleanAppID.isEmpty else { throw SignError.missingAppID }
            rawEndpoint = rawEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/\(cleanAppID)"
        }

        guard let components = URLComponents(string: rawEndpoint),
              let scheme = components.scheme,
              let host = components.host else {
            throw SignError.invalidEndpointURL(endpointTemplate)
        }

        let portPart = components.port.map { ":\($0)" } ?? ""
        let path = components.path.isEmpty ? "/" : components.path

        var params: [String: String] = [
            "engine_model_type": engineModelType.isEmpty ? "Hy-ASR" : engineModelType,
            "expired": String(timestamp + 86400),
            "needvad": String(needVAD),
            "nonce": String(nonce),
            "secretid": cleanSecretID,
            "timestamp": String(timestamp),
            "voice_format": String(voiceFormat),
            "voice_id": voiceID,
        ]
        // 保留用户在自定义 URL 中附带的额外 query 参数
        if let existingItems = components.queryItems {
            for item in existingItems where item.name != "signature" {
                if let val = item.value {
                    params[item.name] = val
                }
            }
        }

        let sortedQuery = params
            .sorted { $0.key < $1.key }
            .map { "\(percentEncodeRFC3986($0.key))=\(percentEncodeRFC3986($0.value))" }
            .joined(separator: "&")

        // 腾讯云签名原文不包含协议头 `wss://`
        let signPlainText = "\(host)\(portPart)\(path)?\(sortedQuery)"
        let key = SymmetricKey(data: Data(cleanSecretKey.utf8))
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(signPlainText.utf8), using: key)
        let base64Sig = Data(mac).base64EncodedString()
        let encodedSig = percentEncodeRFC3986(base64Sig)

        let finalURLString = "\(scheme)://\(host)\(portPart)\(path)?\(sortedQuery)&signature=\(encodedSig)"
        guard let finalURL = URL(string: finalURLString) else {
            throw SignError.invalidEndpointURL(finalURLString)
        }
        return finalURL
    }

    // MARK: - 2. 一句话识别 API 3.0 签名 (TC3-HMAC-SHA256)

    /// 生成腾讯云 API 3.0 请求头（适用于 `SentenceRecognition` 等接口）。
    public static func buildTC3Headers(
        endpoint: String,
        service: String = "asr",
        action: String = "SentenceRecognition",
        version: String = "2019-06-14",
        region: String = "",
        secretID: String,
        secretKey: String,
        payload: Data,
        timestamp: Int
    ) throws -> [String: String] {
        let cleanSecretID = secretID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSecretKey = secretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSecretID.isEmpty, !cleanSecretKey.isEmpty else {
            throw SignError.missingSecretCredentials
        }
        guard let url = URL(string: endpoint), let host = url.host else {
            throw SignError.invalidEndpointURL(endpoint)
        }
        let hostHeader: String
        if let port = url.port {
            hostHeader = "\(host):\(port)"
        } else {
            hostHeader = host
        }

        let contentType = "application/json; charset=utf-8"
        let canonicalURI = url.path.isEmpty ? "/" : url.path
        let canonicalQuery = url.query ?? ""
        let canonicalHeaders = "content-type:\(contentType)\nhost:\(hostHeader.lowercased())\nx-tc-action:\(action.lowercased())\n"
        let signedHeaders = "content-type;host;x-tc-action"
        let hashedPayload = sha256Hex(payload)

        let canonicalRequest = [
            "POST",
            canonicalURI,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            hashedPayload,
        ].joined(separator: "\n")

        let dateString = utcDateString(fromTimestamp: timestamp)
        let credentialScope = "\(dateString)/\(service)/tc3_request"
        let stringToSign = [
            "TC3-HMAC-SHA256",
            String(timestamp),
            credentialScope,
            sha256Hex(Data(canonicalRequest.utf8)),
        ].joined(separator: "\n")

        let secretDate = hmacSHA256(key: Data("TC3\(cleanSecretKey)".utf8), message: Data(dateString.utf8))
        let secretService = hmacSHA256(key: secretDate, message: Data(service.utf8))
        let secretSigning = hmacSHA256(key: secretService, message: Data("tc3_request".utf8))
        let signature = hmacSHA256(key: secretSigning, message: Data(stringToSign.utf8)).hexLower

        let authorization = "TC3-HMAC-SHA256 Credential=\(cleanSecretID)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)"

        var headers: [String: String] = [
            "Authorization": authorization,
            "Content-Type": contentType,
            "Host": hostHeader,
            "X-TC-Action": action,
            "X-TC-Version": version,
            "X-TC-Timestamp": String(timestamp),
        ]
        if !region.isEmpty {
            headers["X-TC-Region"] = region
        }
        return headers
    }

    // MARK: - Helpers

    public static func percentEncodeRFC3986(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    static func sha256Hex(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).hexLower
    }

    static func hmacSHA256(key: Data, message: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }

    static func utcDateString(fromTimestamp ts: Int) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ts))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }
}

extension Data {
    var hexLower: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
