import Carbon
import EarpodsCore
import Foundation

/// 系统输入法（TIS）管理。
@MainActor
enum InputSourceManager {

    struct Source: Identifiable, Hashable {
        let id: String
        let name: String
    }

    private static func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
        guard let ptr = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
    }

    private static func allSelectableSources() -> [TISInputSource] {
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceIsSelectCapable: true,
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as Any,
        ]
        guard let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource] else {
            return []
        }
        return list
    }

    /// 已启用、可选择的键盘输入法 / 输入模式
    static func availableSources() -> [Source] {
        allSelectableSources().compactMap { src in
            guard let id = property(src, kTISPropertyInputSourceID) as? String else { return nil }
            let name = (property(src, kTISPropertyLocalizedName) as? String) ?? id
            return Source(id: id, name: name)
        }
    }

    static func currentSourceID() -> String? {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return property(src, kTISPropertyInputSourceID) as? String
    }

    @discardableResult
    static func select(id: String) -> Bool {
        guard let src = allSelectableSources().first(where: { (property($0, kTISPropertyInputSourceID) as? String) == id }) else {
            DiagnosticsLog.shared.warning(L10n("error.inputSourceNotFound", ["id": id]))
            return false
        }
        let status = TISSelectInputSource(src)
        if status != noErr {
            DiagnosticsLog.shared.warning(L10n("error.switchInputSourceFailed", ["status": "\(status)", "id": id]))
        }
        return status == noErr
    }

    /// 按关键字模糊匹配输入法 ID（不区分大小写）
    static func firstSource(matching keyword: String) -> Source? {
        let k = keyword.lowercased()
        return availableSources().first { $0.id.lowercased().contains(k) || $0.name.lowercased().contains(k) }
    }
}
