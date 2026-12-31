import AppKit
import ApplicationServices
import EarpodsCore
import Foundation

/// 把识别出的文本插入到当前光标焦点处。
@MainActor
enum TextInserter {

    static func insert(_ rawText: String, settings: OutputSettings) async {
        let processor = TextPostProcessor(trimTrailingPunctuation: settings.trimTrailingPunctuation)
        let text = processor.process(rawText)
        guard !text.isEmpty else {
            DiagnosticsLog.shared.info(L10n("error.emptyInsertionText"))
            return
        }

        switch settings.method {
        case .paste:
            await insertByPaste(text, restoreDelayMs: settings.clipboardRestoreDelayMs)
        case .accessibility:
            if !insertByAccessibility(text) {
                DiagnosticsLog.shared.info(L10n("error.accessibilityWriteFallback"))
                await insertByPaste(text, restoreDelayMs: settings.clipboardRestoreDelayMs)
            }
        case .typing:
            await KeySimulator.type(text)
        }

        if settings.pressReturnAfterInsert {
            try? await Task.sleep(nanoseconds: 40_000_000)
            KeySimulator.pressReturn()
        }

        DiagnosticsLog.shared.info(L10n("error.insertedText", ["count": "\(text.count)"]))
    }

    // MARK: - 方式 1：剪贴板粘贴 + 恢复原剪贴板

    private struct PasteboardSnapshotItem {
        var representations: [(NSPasteboard.PasteboardType, Data)]
    }

    private static func snapshotPasteboard(_ pb: NSPasteboard) -> [PasteboardSnapshotItem] {
        guard let items = pb.pasteboardItems else { return [] }
        return items.map { item in
            let reps = item.types.compactMap { type -> (NSPasteboard.PasteboardType, Data)? in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
            return PasteboardSnapshotItem(representations: reps)
        }
    }

    private static func restorePasteboard(_ pb: NSPasteboard, snapshot: [PasteboardSnapshotItem]) {
        pb.clearContents()
        guard !snapshot.isEmpty else { return }
        let newItems: [NSPasteboardItem] = snapshot.compactMap { snap in
            guard !snap.representations.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in snap.representations {
                item.setData(data, forType: type)
            }
            return item
        }
        if !newItems.isEmpty {
            pb.writeObjects(newItems)
        }
    }

    private static func insertByPaste(_ text: String, restoreDelayMs: Int) async {
        let pb = NSPasteboard.general
        let snapshot = snapshotPasteboard(pb)

        pb.clearContents()
        pb.setString(text, forType: .string)
        let expectedChangeCount = pb.changeCount

        // 给系统剪贴板一点同步时间再发 ⌘V
        try? await Task.sleep(nanoseconds: 25_000_000)
        KeySimulator.paste()

        let delay = max(120, restoreDelayMs)
        try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
        // 仅当其间用户没有主动复制新内容时才恢复
        if pb.changeCount == expectedChangeCount {
            restorePasteboard(pb, snapshot: snapshot)
        }
    }

    // MARK: - 方式 2：Accessibility API 直接写 kAXSelectedTextAttribute

    private static func insertByAccessibility(_ text: String) -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusErr == .success, let focused = focusedRef else {
            return false
        }
        let element = focused as! AXUIElement

        var isSettable = DarwinBoolean(false)
        let settableErr = AXUIElementIsAttributeSettable(
            element,
            kAXSelectedTextAttribute as CFString,
            &isSettable
        )
        guard settableErr == .success, isSettable.boolValue else {
            return false
        }

        let setErr = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        return setErr == .success
    }
}
