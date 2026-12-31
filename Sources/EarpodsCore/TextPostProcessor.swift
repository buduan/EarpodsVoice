import Foundation

/// 识别结果的后处理。
public struct TextPostProcessor: Sendable {
    public var trimTrailingPunctuation: Bool

    public init(trimTrailingPunctuation: Bool = false) {
        self.trimTrailingPunctuation = trimTrailingPunctuation
    }

    static let trailingPunctuation: Set<Character> = ["。", ".", "，", ",", "！", "!", "？", "?", "；", ";", "、"]

    public func process(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimTrailingPunctuation {
            while let last = result.last, Self.trailingPunctuation.contains(last) {
                result.removeLast()
            }
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }
}
