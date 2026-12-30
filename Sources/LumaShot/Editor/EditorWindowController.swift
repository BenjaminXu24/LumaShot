import AppKit
import SwiftUI

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    let editorModel: AnnotationEditorModel
    init(image: NSImage, onCopy: @escaping (NSImage) -> Bool, onSave: @escaping (NSImage) -> Bool) {
        editorModel = AnnotationEditorModel(image: image, onCopy: onCopy, onSave: onSave)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1160, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "截图标注 — 拾光截图"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 1000, height: 720)
        window.backgroundColor = Palette.backgroundNSColor
        window.contentView = NSHostingView(rootView: AnnotationEditorView(model: editorModel))
        window.center()
        super.init(window: window)
        window.delegate = self
        editorModel.onCloseEditor = { [weak self] in
            self?.window?.close()
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private struct AnnotationEditorView: View {
    @ObservedObject var model: AnnotationEditorModel
    private let accent = Palette.accent
    private let ink = Palette.ink
    private let muted = Palette.muted
    private let colors: [(name: String, value: NSColor)] = [
        ("紫色", NSColor(srgbRed: 0.49, green: 0.35, blue: 0.94, alpha: 1)),
        ("红色", NSColor(srgbRed: 0.98, green: 0.32, blue: 0.38, alpha: 1)),
        ("橙色", NSColor(srgbRed: 1, green: 0.65, blue: 0.15, alpha: 1)),
        ("绿色", NSColor(srgbRed: 0.20, green: 0.70, blue: 0.54, alpha: 1)),
        ("蓝色", NSColor(srgbRed: 0.22, green: 0.55, blue: 0.96, alpha: 1)),
        ("深灰色", NSColor(srgbRed: 0.15, green: 0.16, blue: 0.21, alpha: 1))
    ]
    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Palette.border.opacity(0.8)).frame(height: 1)
            ZStack(alignment: .top) {
                EditorCanvas(model: model)
                toolPalette.padding(.top, 20).padding(.horizontal, 20)
                if model.screenshotTranslation.phase.isBusy {
                    translationProgress
                        .padding(.top, 84)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let toast = model.toast {
                    VStack {
                        Spacer()
                        Label(toast, systemImage: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.onAccent)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .background(Palette.toast, in: Capsule())
                            .shadow(color: .black.opacity(0.12), radius: 14, y: 5)
                            .padding(.bottom, 28)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
                }
            }
            footer
        }
        .background(Palette.surface)
        .foregroundStyle(ink)
        .tint(accent)
        .animation(Motion.easeOut(0.18), value: model.toast)
        .animation(Motion.easeOut(0.16), value: model.screenshotTranslation.phase)
        .animation(Motion.easeOut(0.15), value: model.showingTranslated)
        .background(OCRSheetPresenter(session: model.ocrSession) { model.showToast($0) })
        .background(ScreenshotTranslationPresenter(session: model.screenshotTranslation))
    }
    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(accent.opacity(0.12))
                Image(systemName: "viewfinder").font(.system(size: 19, weight: .semibold)).foregroundStyle(accent)
            }.frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text("截图标注").font(.system(size: 15, weight: .semibold))
                Text("LUMASHOT  /  拾光截图").font(.system(size: 9, weight: .medium, design: .rounded))
                    .tracking(1.3).foregroundStyle(muted)
            }
            Text("\(Int(model.pixelSize.width)) × \(Int(model.pixelSize.height))")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(muted)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Palette.ink.opacity(0.06), in: Capsule())
                .padding(.leading, 6)
            Spacer(minLength: 12)
            iconButton("folder", help: "打开图片 · ⌘O", action: model.openImage)
                .keyboardShortcut("o", modifiers: .command)
            divider
            iconButton("arrow.uturn.backward", help: "撤销 · ⌘Z", action: model.undo)
                .disabled(!model.canUndo).keyboardShortcut("z", modifiers: .command)
            iconButton("arrow.uturn.forward", help: "重做 · ⇧⌘Z", action: model.redo)
                .disabled(!model.canRedo).keyboardShortcut("z", modifiers: [.command, .shift])
            divider
            Button(action: model.recognizeCurrentImage) {
                Label("识别文字", systemImage: "text.viewfinder")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .focusVisible(cornerRadius: 9)
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .help("识别整张图片中的文字，仅在本机完成 · ⇧⌘R")
            .accessibilityLabel("识别文字")
            Button(action: model.translateScreenshot) {
                Label("截图翻译", systemImage: "character.bubble")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .focusVisible(cornerRadius: 9)
            .disabled(model.screenshotTranslation.phase.isBusy)
            .help("识别非中文文案并原地译为简体中文。中文保持原样。")
            .accessibilityLabel("截图翻译")
            if model.canToggleTranslation {
                translationToggle
            }
            Button(action: model.copyImage) {
                Label("复制", systemImage: "square.on.square")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 15).frame(height: 34)
                    .background(Palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain).keyboardShortcut("c", modifiers: .command).help("复制到剪贴板 · ⌘C")
            .focusVisible(cornerRadius: 9)
            Button(action: model.saveImage) {
                HStack(spacing: 7) {
                    Image(systemName: "arrow.down.to.line")
                    Text("保存图片")
                }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.onAccent)
                .padding(.horizontal, 16).frame(height: 34)
                .background(accent, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain).keyboardShortcut("s", modifiers: .command).help("保存到本地 · ⌘S")
            .focusVisible(cornerRadius: 9)
        }
        .padding(.leading, 84).padding(.trailing, 22)
        .frame(height: 76)
        .background(Palette.surface)
    }
    private var toolPalette: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(AnnotationTool.allCases) { tool in
                    ToolButton(tool: tool, isSelected: model.tool == tool && !model.regionRecognitionArmed, accent: accent) {
                        model.tool = tool
                        model.selectedID = nil
                        model.regionRecognitionArmed = false
                        model.ocrSelection = nil
                    }
                    .keyboardShortcut(shortcut(for: tool), modifiers: [])
                }
                OCRRegionButton(isSelected: model.regionRecognitionArmed, accent: accent) {
                    model.regionRecognitionArmed.toggle()
                    model.selectedID = nil
                    if !model.regionRecognitionArmed { model.ocrSelection = nil }
                }
                .keyboardShortcut("i", modifiers: [])
            }
            divider
            HStack(spacing: 7) {
                ForEach(colors, id: \.name) { swatch in
                    let color = swatch.value
                    Button { model.color = color } label: {
                        Circle().fill(Color(nsColor: color)).frame(width: 18, height: 18)
                            .overlay {
                                if model.color.isEqual(color) {
                                    Circle().strokeBorder(Palette.surface, lineWidth: 2).padding(3)
                                }
                            }
                            .overlay(Circle().strokeBorder(Palette.border, lineWidth: 1))
                            .padding(2)
                    }
                    .buttonStyle(.plain).help(swatch.name)
                    .accessibilityLabel(swatch.name)
                    .accessibilityAddTraits(model.color.isEqual(color) ? .isSelected : [])
                }
            }
            ColorPicker("自定颜色", selection: Binding(get: { Color(nsColor: model.color) },
                                                set: { model.color = NSColor($0) }), supportsOpacity: false)
                .labelsHidden().frame(width: 27).help("自定颜色")
            divider
            Menu {
                let base = max(4, min(14, model.pixelSize.width / 200))
                Button("细线") { model.lineWidth = base * 0.55 }
                Button("标准") { model.lineWidth = base }
                Button("粗线") { model.lineWidth = base * 1.9 }
            } label: {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).frame(width: 19, height: min(6, max(2, model.lineWidth / 3)))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }.frame(width: 37, height: 34)
            }
            .menuStyle(.borderlessButton).fixedSize().help("线条粗细")
            divider
            iconButton("trash", help: "清除全部标注，可撤销", action: model.clear)
                .disabled(model.annotations.isEmpty)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Palette.elevated.opacity(0.97), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.border, lineWidth: 1))
        .shadow(color: Color(red: 0.20, green: 0.17, blue: 0.38).opacity(0.09), radius: 18, y: 7)
        .fixedSize(horizontal: true, vertical: false)
    }
    private var footer: some View {
        HStack(spacing: 8) {
            Circle().fill(accent.opacity(0.8)).frame(width: 5, height: 5)
            Text(footerHint)
                .font(.system(size: 11)).foregroundStyle(muted)
            Spacer()
            if !model.annotations.isEmpty {
                Text("\(model.annotations.count) 处标注").font(.system(size: 11)).foregroundStyle(muted)
                divider.padding(.horizontal, 8)
            }
            iconButton("minus", help: "缩小") { model.changeZoom(by: 1 / 1.25) }
            Menu {
                Button("适应窗口 · ⌘0") { model.zoom = nil }
                Button("实际大小 · ⌘1") { model.zoom = 1 }
                Divider()
                ForEach([25, 50, 75, 100, 150, 200, 400], id: \.self) { value in
                    Button("\(value)%") { model.zoom = CGFloat(value) / 100 }
                }
            } label: {
                Text(model.zoom == nil ? "适应 · \(Int((model.effectiveScale * 100).rounded()))%" : "\(Int((model.effectiveScale * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium, design: .monospaced)).frame(minWidth: 80)
            }.menuStyle(.borderlessButton).fixedSize()
            iconButton("plus", help: "放大") { model.changeZoom(by: 1.25) }
            iconButton("arrow.up.left.and.arrow.down.right", help: "适应窗口 · ⌘0") { model.zoom = nil }
                .keyboardShortcut("0", modifiers: .command)
            Button("") { model.zoom = 1 }.keyboardShortcut("1", modifiers: .command).hidden().frame(width: 0)
        }
        .padding(.horizontal, 22).frame(height: 45)
        .background(Palette.surface)
        .overlay(alignment: .top) { Rectangle().fill(Palette.border.opacity(0.8)).frame(height: 1) }
    }
    private var footerHint: String {
        if model.screenshotTranslation.phase.isBusy {
            return model.screenshotTranslation.phase.progressText ?? "正在翻译截图…"
        }
        if model.regionRecognitionArmed { return "拖动框选区域，松开后识别其中的文字" }
        if model.showingTranslated { return "当前显示译文覆盖图。复制和保存会带上当前标注。" }
        return model.tool.hint
    }
    private var translationToggle: some View {
        HStack(spacing: 0) {
            toggleChip("译文", selected: model.showingTranslated, action: model.showTranslatedView)
            toggleChip("原图", selected: !model.showingTranslated, action: model.showOriginalView)
        }
        .padding(3)
        .background(Palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        .help("在译文覆盖图和原图之间切换")
        .accessibilityLabel("译文或原图")
    }
    private func toggleChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? Palette.onAccent : ink)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(selected ? accent : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }
    private var translationProgress: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(model.screenshotTranslation.phase.progressText ?? "正在翻译截图…")
                .font(.system(size: 12, weight: .medium))
            Button("取消", action: model.cancelScreenshotTranslation)
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Palette.elevated.opacity(0.97), in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
        .foregroundStyle(Palette.ink)
        .shadow(color: Color(red: 0.20, green: 0.17, blue: 0.38).opacity(0.09), radius: 18, y: 7)
    }
    private var divider: some View {
        Rectangle().fill(Palette.border).frame(width: 1, height: 21)
    }
    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .frame(width: 29, height: 31).contentShape(Rectangle())
        }.buttonStyle(EditorIconButtonStyle()).help(help).accessibilityLabel(help)
    }
    private func shortcut(for tool: AnnotationTool) -> KeyEquivalent {
        switch tool {
        case .select: return "v"
        case .arrow: return "a"
        case .rectangle: return "r"
        case .ellipse: return "o"
        case .pen: return "p"
        case .text: return "t"
        case .number: return "n"
        case .mosaic: return "m"
        case .hand: return "h"
        }
    }
}

private struct OCRRegionButton: View {
    let isSelected: Bool
    let accent: Color
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: "crop").font(.system(size: 16, weight: .medium)).frame(height: 18)
                Text("框选").font(.system(size: 10, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Palette.accentText : Palette.muted)
            .frame(width: 44, height: 46)
            .background(isSelected ? accent.opacity(0.1) : hovered ? Palette.ink.opacity(0.06) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? accent.opacity(0.35) : .clear, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .focusVisible(cornerRadius: 8)
        .onHover { hovered = $0 }
        .animation(Motion.easeOut(0.12), value: hovered)
        .animation(Motion.easeOut(0.15), value: isSelected)
        .help("拖动框选区域，松开后识别其中的文字 · I")
        .accessibilityLabel("框选识别")
    }
}

private struct ToolButton: View {
    let tool: AnnotationTool
    let isSelected: Bool
    let accent: Color
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: tool.symbol).font(.system(size: 16, weight: .medium)).frame(height: 18)
                Text(tool.name).font(.system(size: 10, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Palette.accentText : Palette.muted)
            .frame(width: 44, height: 46)
            .background(isSelected ? accent.opacity(0.1) : hovered ? Palette.ink.opacity(0.06) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? accent.opacity(0.35) : .clear, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .focusVisible(cornerRadius: 8)
        .onHover { hovered = $0 }
        .animation(Motion.easeOut(0.12), value: hovered)
        .animation(Motion.easeOut(0.15), value: isSelected)
        .help("\(tool.hint) · \(Self.shortcutHint(tool))")
        .accessibilityLabel(tool.name)
    }

    private static func shortcutHint(_ tool: AnnotationTool) -> String {
        switch tool {
        case .select: return "V"
        case .arrow: return "A"
        case .rectangle: return "R"
        case .ellipse: return "O"
        case .pen: return "P"
        case .text: return "T"
        case .number: return "N"
        case .mosaic: return "M"
        case .hand: return "H"
        }
    }
}

private struct EditorIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Palette.muted.opacity(enabled ? 1 : 0.45))
            .background(configuration.isPressed ? Palette.ink.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct ScreenshotTranslationPresenter: View {
    @ObservedObject var session: ScreenshotTranslationSession

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .modifier(AppleTranslationAttachment(
                request: $session.appleRequest,
                onSuccess: { session.completeApple($0) },
                onFailure: { session.failApple($0) },
                onBatchSuccess: { session.completeAppleBatch($0) }
            ))
            .alert("允许在线翻译？", isPresented: $session.showConsent) {
                Button("允许并翻译") { session.grantConsentAndContinue() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("默认不联网。同意之后，只有在你点击翻译且选择 DeepSeek 时，才会把识别出的文字发送到 api.deepseek.com。不会发送图片，也不会保存译文。")
            }
            .sheet(isPresented: $session.showKeyPrompt) {
                DeepSeekKeyPrompt(onSaved: {
                    session.showKeyPrompt = false
                    session.continueAfterKeySaved()
                }, onCancel: {
                    session.showKeyPrompt = false
                })
            }
    }
}
