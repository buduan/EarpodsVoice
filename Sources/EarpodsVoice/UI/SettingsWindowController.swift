import AppKit
import SwiftUI

/// 管理设置页侧边栏选中状态的共享模型，支持从菜单栏平滑切换标签而不重建视图树。
@MainActor
final class SettingsNavigationModel: ObservableObject {
    @Published var selectedTab: SettingsTab = .general
}

/// 管理设置窗口的创建与前置显示（兼容 LSUIElement 无 Dock 图标应用）。
/// 窗口标题栏与侧边栏完全交由 SwiftUI NavigationSplitView + .toolbar 驱动，
/// 以原生呈现 macOS 26 Liquid Glass 悬浮侧边栏与红黄绿按钮一体化布局。
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let store: SettingsStore
    private unowned let controller: AppController
    private let navigation = SettingsNavigationModel()
    private var hostingController: NSHostingController<SettingsView>?

    init(store: SettingsStore, controller: AppController) {
        self.store = store
        self.controller = controller
    }

    func show(tab: SettingsTab? = nil) {
        if let tab {
            navigation.selectedTab = tab
        }

        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let view = SettingsView(store: store, controller: controller, navigation: navigation)
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "EarpodsVoice"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        win.toolbarStyle = .unified
        win.setContentSize(NSSize(width: 820, height: 620))
        win.minSize = NSSize(width: 720, height: 500)
        win.isReleasedWhenClosed = false
        win.center()
        win.delegate = self

        self.hostingController = hosting
        self.window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}
