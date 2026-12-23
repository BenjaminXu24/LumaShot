import AppKit
import SwiftUI

enum RecordingChrome {
    static let accent = Palette.accent
    static let accentText = Palette.accentText
    static let ink = Palette.ink
    /// Matches Palette.muted so secondary labels stay ≥ 5.0:1 on both appearances.
    static let secondary = Palette.muted
    static let hairline = Palette.border
    static let recordRed = Palette.recordRed
    static let surface = Palette.surface
    static let panelWidth: CGFloat = 428
    static let setupHeight: CGFloat = 118
    static let hudHeight: CGFloat = 52
    static let doneHeight: CGFloat = 188
    static let corner: CGFloat = 14
    static let motion: Double = 0.16

    static var reduceMotion: Bool { Motion.reduce }

    static var animation: Animation? {
        Motion.easeOut(motion)
    }
}

enum GIFExportPhase: Equatable {
    case idle
    case exporting
    case finished
    case failed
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
    @Published var gifPhase: GIFExportPhase = .idle
    @Published var gifProgress: Double = 0
    @Published var gifFileName = ""
    @Published var gifNotice: String?
    var onStart: (() -> Void)?
    var onCancel: (() -> Void)?
    var onStop: (() -> Void)?
    var onOpen: (() -> Void)?
    var onReveal: (() -> Void)?
    var onCopyFile: (() -> Void)?
    var onCopyPath: (() -> Void)?
    var onExportGIF: (() -> Void)?
    var onCancelGIF: (() -> Void)?
    var onRevealGIF: (() -> Void)?
    var onCopyGIFFile: (() -> Void)?
    var onCopyGIFPath: (() -> Void)?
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
        state.gifPhase = .idle
        state.gifProgress = 0
        state.gifFileName = ""
        state.gifNotice = nil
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
                    .foregroundStyle(RecordingChrome.accentText)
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
                    .focusVisible(cornerRadius: 6)
            }
            HStack(spacing: 16) {
                toggle("系统声音", isOn: $state.capturesSystemAudio)
                toggle("麦克风", isOn: $state.capturesMicrophone)
                Spacer()
                Button(action: { state.onStart?() }) {
                    Text(state.busy ? "正在开始…" : "开始录制")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.onAccent)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(RecordingChrome.accent, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(state.busy)
                .keyboardShortcut(.return, modifiers: [])
                .focusVisible(cornerRadius: 8)
            }
            Text(state.notice ?? "辅助控制条不会写入成片。麦克风仅在开启后才会申请权限。")
                .font(.system(size: 11))
                .foregroundStyle(RecordingChrome.secondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: RecordingChrome.panelWidth, height: RecordingChrome.setupHeight, alignment: .topLeading)
        .background(RecordingChrome.surface, in: RoundedRectangle(cornerRadius: RecordingChrome.corner))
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
                    .foregroundStyle(Palette.onAccent)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(RecordingChrome.recordRed, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .focusVisible(cornerRadius: 8)
        }
        .padding(.horizontal, 14)
        .frame(width: 248, height: RecordingChrome.hudHeight)
        .background(RecordingChrome.surface, in: RoundedRectangle(cornerRadius: RecordingChrome.corner))
        .overlay(RoundedRectangle(cornerRadius: RecordingChrome.corner).stroke(RecordingChrome.hairline, lineWidth: 1))
    }
}

struct RecordingCompletionBar: View {
    @ObservedObject var state: RecordingControlState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(state.gifPhase == .finished ? "录屏与 GIF 已保存" : "录屏已保存")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(RecordingChrome.ink)
                Spacer()
                Button("关闭", action: { state.onDismiss?() })
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(RecordingChrome.secondary)
                    .focusVisible(cornerRadius: 6)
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
            gifRow
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: RecordingChrome.panelWidth, height: RecordingChrome.doneHeight, alignment: .topLeading)
        .background(RecordingChrome.surface, in: RoundedRectangle(cornerRadius: RecordingChrome.corner))
        .overlay(RoundedRectangle(cornerRadius: RecordingChrome.corner).stroke(RecordingChrome.hairline, lineWidth: 1))
        .animation(RecordingChrome.animation, value: state.gifPhase)
    }

    @ViewBuilder
    private var gifRow: some View {
        switch state.gifPhase {
        case .idle:
            HStack(spacing: 8) {
                action("导出 GIF", action: { state.onExportGIF?() })
                Text("12 fps · 最长边 960 px")
                    .font(.system(size: 10))
                    .foregroundStyle(RecordingChrome.secondary)
                Spacer(minLength: 0)
            }
        case .exporting:
            HStack(spacing: 8) {
                ProgressView(value: state.gifProgress)
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 180)
                Text("正在导出 GIF \(Int((state.gifProgress * 100).rounded()))%")
                    .font(.system(size: 11))
                    .foregroundStyle(RecordingChrome.secondary)
                Spacer(minLength: 0)
                action("取消", action: { state.onCancelGIF?() })
            }
        case .finished:
            VStack(alignment: .leading, spacing: 6) {
                Text(state.gifFileName)
                    .font(.system(size: 11))
                    .foregroundStyle(RecordingChrome.secondary)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    action("显示 GIF", action: { state.onRevealGIF?() })
                    action("复制 GIF", action: { state.onCopyGIFFile?() })
                    action("复制 GIF 路径", action: { state.onCopyGIFPath?() })
                }
            }
        case .failed:
            HStack(spacing: 8) {
                Text(state.gifNotice ?? "GIF 导出失败")
                    .font(.system(size: 11))
                    .foregroundStyle(RecordingChrome.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                action("重试导出 GIF", action: { state.onExportGIF?() })
            }
        }
    }

    private func action(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(RecordingChrome.accentText)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RecordingChrome.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
            .focusVisible(cornerRadius: 7)
    }
}
