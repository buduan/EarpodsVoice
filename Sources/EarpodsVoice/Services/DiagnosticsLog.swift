import Combine
import Foundation
import os

/// 应用内诊断日志（设置 › 诊断 页面展示），同时写入系统统一日志。
@MainActor
final class DiagnosticsLog: ObservableObject {
    static let shared = DiagnosticsLog()

    enum Level: String {
        case event = "EVT"
        case info = "INF"
        case warning = "WRN"
        case error = "ERR"
    }

    struct Entry: Identifiable {
        let id = UUID()
        let date: Date
        let level: Level
        let message: String
    }

    @Published private(set) var entries: [Entry] = []
    /// 最近一次错误，用于菜单栏显示
    @Published private(set) var lastError: String?

    private let capacity = 600
    private let logger = Logger(subsystem: "dev.earpodsvoice.app", category: "app")

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    func event(_ message: String) { append(.event, message) }
    func info(_ message: String) { append(.info, message) }
    func warning(_ message: String) { append(.warning, message) }
    func error(_ message: String) {
        lastError = message
        append(.error, message)
    }

    func clearLastError() { lastError = nil }

    func clear() {
        entries.removeAll()
        lastError = nil
    }

    func format(_ entry: Entry) -> String {
        "\(Self.timeFormatter.string(from: entry.date)) [\(entry.level.rawValue)] \(entry.message)"
    }

    var exportText: String {
        entries.map(format).joined(separator: "\n")
    }

    private func append(_ level: Level, _ message: String) {
        entries.append(Entry(date: Date(), level: level, message: message))
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        switch level {
        case .error: logger.error("\(message, privacy: .public)")
        case .warning: logger.warning("\(message, privacy: .public)")
        default: logger.info("\(message, privacy: .public)")
        }
    }
}
