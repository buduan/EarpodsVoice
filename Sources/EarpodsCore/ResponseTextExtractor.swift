import Foundation

/// 从识别接口的响应中提取文本。
public enum ResponseTextExtractor {

    public enum ExtractError: Error, Equatable, LocalizedError {
        case pathNotFound(String)
        case notText(String)

        public var errorDescription: String? {
            switch self {
            case .pathNotFound(let p): return L10n("error.responsePathMissing", ["path": p])
            case .notText(let p): return L10n("error.responsePathNotText", ["path": p])
            }
        }
    }

    /// - Parameters:
    ///   - data: HTTP 响应体
    ///   - path: 点分路径，数字段表示数组下标，例如 `results.0.transcript`；空路径表示整个响应就是文本
    /// - Returns: 提取出的文本。响应不是 JSON 时直接按 UTF-8 文本返回。
    public static func extract(from data: Data, path: String) throws -> String {
        let trimmedPath = path.trimmingCharacters(in: .whitespaces)
        guard let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return String(decoding: data, as: UTF8.self)
        }
        if trimmedPath.isEmpty {
            if let s = json as? String { return s }
            return String(decoding: data, as: UTF8.self)
        }
        var current: Any = json
        for segment in trimmedPath.split(separator: ".").map(String.init) {
            if let dict = current as? [String: Any], let next = dict[segment] {
                current = next
            } else if let array = current as? [Any], let index = Int(segment), array.indices.contains(index) {
                current = array[index]
            } else {
                throw ExtractError.pathNotFound(trimmedPath)
            }
        }
        if let s = current as? String { return s }
        if let parts = current as? [String] { return parts.joined() }
        throw ExtractError.notText(trimmedPath)
    }

    /// 尝试从错误响应中提取可读的错误信息（OpenAI 风格 `error.message` 等）
    public static func errorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let s = String(decoding: data.prefix(300), as: UTF8.self)
            return s.isEmpty ? nil : s
        }
        if let err = json["error"] as? [String: Any], let msg = err["message"] as? String { return msg }
        if let msg = json["error"] as? String { return msg }
        if let msg = json["message"] as? String { return msg }
        if let msg = json["detail"] as? String { return msg }
        return nil
    }
}
