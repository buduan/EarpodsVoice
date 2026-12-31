import AppKit
import Combine
import EarpodsCore
import SwiftUI

@MainActor
final class HUDViewModel: ObservableObject {
    enum Phase: Equatable {
        case hidden
        case listening
        case recognizing
        case inputMethod
        case error
    }

    @Published var phase: Phase = .hidden
    @Published var statusText: String = ""
    @Published var transcriptText: String = ""
    @Published var audioLevel: Float = 0
}

struct HUDView: View {
    @ObservedObject var model: HUDViewModel

    private var phaseTint: Color {
        switch model.phase {
        case .listening: return .red
        case .recognizing: return .indigo
        case .inputMethod: return .teal
        case .error: return .orange
        case .hidden: return .clear
        }
    }

    var body: some View {
        LiquidGlassGroup {
            HStack(spacing: 12) {
                indicator

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.statusText)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(model.phase == .error ? Color.orange : Color.primary)
                        .lineLimit(1)

                    if !model.transcriptText.isEmpty {
                        Text(model.transcriptText)
                            .font(.system(size: 13))
                            .foregroundStyle(.primary.opacity(0.92))
                            .lineLimit(2)
                            .truncationMode(.head)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }

                Spacer(minLength: 4)

                if model.phase == .listening {
                    LevelMeterView(level: CGFloat(model.audioLevel))
                        .frame(width: 30, height: 18)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minWidth: 248, maxWidth: 480)
            .liquidGlassSurface(
                tint: phaseTint.opacity(0.16),
                in: RoundedRectangle(cornerRadius: model.transcriptText.isEmpty ? 26 : 20, style: .continuous)
            )
            .animation(.spring(response: 0.28, dampingFraction: 0.84), value: model.transcriptText.isEmpty)
            .animation(.easeInOut(duration: 0.2), value: model.phase)
        }
        .padding(8)
    }

    @ViewBuilder
    private var indicator: some View {
        switch model.phase {
        case .listening:
            ZStack {
                Circle()
                    .fill(Color.red.gradient)
                    .frame(width: 30, height: 30)
                    .shadow(color: .red.opacity(0.35), radius: 6, y: 1)
                Image(systemName: "mic.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .symbolEffect(.pulse, options: .repeating)
            }
        case .recognizing:
            ZStack {
                Circle()
                    .fill(Color.indigo.opacity(0.18))
                    .frame(width: 30, height: 30)
                ProgressView()
                    .controlSize(.small)
            }
        case .inputMethod:
            ZStack {
                Circle()
                    .fill(Color.teal.gradient)
                    .frame(width: 30, height: 30)
                    .shadow(color: .teal.opacity(0.3), radius: 6, y: 1)
                Image(systemName: "keyboard.badge.waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }
        case .error:
            ZStack {
                Circle()
                    .fill(Color.orange.gradient)
                    .frame(width: 30, height: 30)
                    .shadow(color: .orange.opacity(0.3), radius: 6, y: 1)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
            }
        case .hidden:
            EmptyView()
        }
    }
}

private struct LevelMeterView: View {
    let level: CGFloat
    private let scales: [CGFloat] = [0.42, 0.78, 1.0, 0.82, 0.48]

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<scales.count, id: \.self) { idx in
                let h = max(4, min(18, 4 + 14 * level * scales[idx]))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.red, .pink],
                            startPoint: .bottom,
                            endPoint: .top
                        )
                    )
                    .frame(width: 3.2, height: h)
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
    }
}

/// 底部居中、不抢夺键盘焦点的非激活 Liquid Glass HUD 悬浮面板。
@MainActor
final class HUDController {
    let model = HUDViewModel()
    private var panel: NSPanel?
    private var autoHideItem: DispatchWorkItem?

    func showListening(note: String = L10n("hud.listening")) {
        cancelAutoHide()
        model.phase = .listening
        model.statusText = note
        model.transcriptText = ""
        model.audioLevel = 0
        presentPanel()
    }

    func showInputMethod(note: String) {
        cancelAutoHide()
        model.phase = .inputMethod
        model.statusText = note
        model.transcriptText = ""
        presentPanel()
    }

    func showRecognizing(note: String = L10n("hud.recognizing")) {
        cancelAutoHide()
        model.phase = .recognizing
        model.statusText = note
        presentPanel()
    }

    func updatePartialText(_ text: String) {
        model.transcriptText = text
        repositionIfVisible()
    }

    func updateStatusNote(_ note: String) {
        model.statusText = note
    }

    func updateLevel(_ level: Float) {
        model.audioLevel = level
    }

    func showError(_ message: String, autoHideAfter seconds: TimeInterval = 3.2) {
        cancelAutoHide()
        model.phase = .error
        model.statusText = L10n("hud.errorTitle")
        model.transcriptText = message
        presentPanel()
        scheduleAutoHide(after: seconds)
    }

    func hide() {
        cancelAutoHide()
        model.phase = .hidden
        panel?.orderOut(nil)
    }

    private func presentPanel() {
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 340, height: 68),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false

            let hosting = NSHostingView(rootView: HUDView(model: model))
            hosting.sizingOptions = [.intrinsicContentSize]
            p.contentView = hosting
            self.panel = p
        }

        repositionPanel()
        panel?.orderFrontRegardless()
    }

    private func repositionIfVisible() {
        guard panel?.isVisible == true else { return }
        repositionPanel()
    }

    private func repositionPanel() {
        guard let panel, let contentView = panel.contentView else { return }
        let fitting = contentView.fittingSize
        let width = min(max(fitting.width, 264), 496)
        let height = max(fitting.height, 64)

        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let x = visible.midX - width / 2
        let y = visible.minY + 56
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    private func scheduleAutoHide(after seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            self?.hide()
        }
        autoHideItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func cancelAutoHide() {
        autoHideItem?.cancel()
        autoHideItem = nil
    }
}
