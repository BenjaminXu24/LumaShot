import AppKit
import SwiftUI

enum RecordingChrome {
    static let accent = Color(red: 0.46, green: 0.36, blue: 0.91)
    static let ink = Color(red: 0.12, green: 0.14, blue: 0.22)
    static let secondary = Color(red: 0.33, green: 0.35, blue: 0.43)
    static let hairline = Color(red: 0.86, green: 0.87, blue: 0.91)
    static let recordRed = Color(red: 0.86, green: 0.22, blue: 0.27)
    static let panelWidth: CGFloat = 428
    static let setupHeight: CGFloat = 118
    static let hudHeight: CGFloat = 52
    static let doneHeight: CGFloat = 132
    static let corner: CGFloat = 14
    static let motion: Double = 0.16

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static var animation: Animation? {
        reduceMotion ? nil : .easeOut(duration: motion)
    }
}

@MainActor
final class RecordingControlState: ObservableObject {
    @Published var mode: RecordingMode = .region
    @Published var capturesSystemAudio = true
    @Published var capturesMicrophone = false
    @Published var elapsedText = "00:00"
    @Published var notice: String?
    @Published var fileName = ""
    @Published var busy = false
    var onStart: (() -> Void)?
    var onCancel: (() -> Void)?
    var onStop: (() -> Void)?
    var onOpen: (() -> Void)?
    var onReveal: (() -> Void)?
    var onCopyFile: (() -> Void)?
    var onCopyPath: (() -> Void)?
    var onDismiss: (() -> Void)?
}

@MainActor
final class RecordingControls {
    private var panel: NSPanel?
    let state = RecordingControlState()

    func showSetup(mode: RecordingMode, near rect: CGRect?, screen: NSScreen) {
        state.mode = mode
        state.notice = nil
        state.busy = false
        present(
            size: CGSize(width: RecordingChrome.panelWidth, height: RecordingChrome.setupHeight),
            near: rect,
            screen: screen,
            root: RecordingSetupBar(state: state)
        )
    }

    func showHUD(screen: NSScreen) {
        present(
            size: CGSize(width: 248, height: RecordingChrome.hudHeight),
            near: nil,
            screen: screen,
            root: RecordingHUDBar(state: state)
        )
    }

    func showCompletion(fileName: String, notice: String?, screen: NSScreen) {
        state.fileName = fileName
        state.notice = notice
        present(
            size: CGSize(width: RecordingChrome.panelWidth, height: RecordingChrome.doneHeight),
            near: nil,
            screen: screen,
            root: RecordingCompletionBar(state: state)
        )
    }

    func close() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private func present<Content: View>(size: CGSize, near rect: CGRect?, screen: NSScreen, root: Content) {
        close()
        let visible = screen.visibleFrame
        let origin: CGPoint
        if let rect {
            var y = rect.maxY + 12
            if y + size.height > visible.maxY { y = rect.minY - size.height - 12 }
            y = min(max(y, visible.minY + 12), visible.maxY - size.height - 12)
            let x = min(max(rect.midX - size.width / 2, visible.minX + 12), visible.maxX - size.width - 12)
            origin = CGPoint(x: x, y: y)
        } else {
            origin = CGPoint(
                x: visible.midX - size.width / 2,
                y: visible.maxY - size.height - 18
            )
        }
        let panel = RecordingPanel(
            contentRect: CGRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: root)
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

private final class RecordingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct RecordingSetupBar: View {
    @ObservedObject var state: RecordingControlState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: state.mode.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(RecordingChrome.accent)
                    .frame(width: 22, height: 22)
                Text(state.mode.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(RecordingChrome.ink)
                Spacer()
                Button("取消", action: { state.onCancel?() })
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(RecordingChrome.secondary)
                    .disabled(state.busy)
            }
            HStack(spacing: 16) {
                toggle("系统声音", isOn: $state.capturesSystemAudio)
                toggle("麦克风", isOn: $state.capturesMicrophone)
                Spacer()
                Button(action: { state.onStart?() }) {
                    Text(state.busy ? "正在开始…" : "开始录制")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(RecordingChrome.accent, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(state.busy)
                .keyboardShortcut(.return, modifiers: [])
            }
            Text(state.notice ?? "辅助控制条不会写入成片。麦克风仅在开启后才会申请权限。")
                .font(.system(size: 11))
                .foregroundStyle(RecordingChrome.secondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: RecordingChrome.panelWidth, height: RecordingChrome.setupHeight, alignment: .topLeading)
        .background(.white, in: RoundedRectangle(cornerRadius: RecordingChrome.corner))
        .overlay(RoundedRectangle(cornerRadius: RecordingChrome.corner).stroke(RecordingChrome.hairline, lineWidth: 1))
        .animation(RecordingChrome.animation, value: state.busy)
    }

    private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(RecordingChrome.ink)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .disabled(state.busy)
    }
}

struct RecordingHUDBar: View {
    @ObservedObject var state: RecordingControlState

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(RecordingChrome.recordRed)
                .frame(width: 8, height: 8)
            Text(state.elapsedText)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(RecordingChrome.ink)
                .frame(minWidth: 48, alignment: .leading)
            Spacer()
            Button(action: { state.onStop?() }) {
                Text("停止")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(RecordingChrome.recordRed, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(width: 248, height: RecordingChrome.hudHeight)
        .background(.white, in: RoundedRectangle(cornerRadius: RecordingChrome.corner))
        .overlay(RoundedRectangle(cornerRadius: RecordingChrome.corner).stroke(RecordingChrome.hairline, lineWidth: 1))
    }
}

struct RecordingCompletionBar: View {
    @ObservedObject var state: RecordingControlState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("录屏已保存")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(RecordingChrome.ink)
                Spacer()
                Button("关闭", action: { state.onDismiss?() })
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(RecordingChrome.secondary)
            }
            Text(state.fileName)
                .font(.system(size: 11))
                .foregroundStyle(RecordingChrome.secondary)
                .lineLimit(1)
            if let notice = state.notice {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundStyle(RecordingChrome.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                action("打开", action: { state.onOpen?() })
                action("在访达中显示", action: { state.onReveal?() })
                action("复制文件", action: { state.onCopyFile?() })
                action("复制路径", action: { state.onCopyPath?() })
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: RecordingChrome.panelWidth, height: RecordingChrome.doneHeight, alignment: .topLeading)
        .background(.white, in: RoundedRectangle(cornerRadius: RecordingChrome.corner))
        .overlay(RoundedRectangle(cornerRadius: RecordingChrome.corner).stroke(RecordingChrome.hairline, lineWidth: 1))
    }

    private func action(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(RecordingChrome.accent)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RecordingChrome.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
    }
}
