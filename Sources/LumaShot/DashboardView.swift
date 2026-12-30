import AppKit
import SwiftUI

struct DashboardView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: CaptureStore
    @StateObject private var ocrSession = OCRSession()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Palette.border.opacity(0.7)).frame(width: 1)
            ZStack(alignment: .bottom) {
                Palette.background
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        header
                        switch model.section {
                        case .capture: captureContent
                        case .history: HistoryView(model: model, store: store)
                        case .settings: SettingsContent(model: model)
                        }
                    }
                    .padding(.horizontal, 38).padding(.top, 36).padding(.bottom, 28)
                    .frame(maxWidth: 1200)
                    .frame(maxWidth: .infinity)
                }.id(model.section)
                if let toast = model.toast {
                    Label(toast, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.onAccent)
                        .padding(.horizontal, 20).padding(.vertical, 14)
                        .background(Palette.toast, in: Capsule())
                        .shadow(color: .black.opacity(0.12), radius: 14, y: 5)
                        .padding(.bottom, 24).transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .foregroundStyle(Palette.ink)
        .background(Palette.background.ignoresSafeArea())
        .tint(Palette.accent)
        .font(.system(size: 13))
        .animation(Motion.easeOut(0.18), value: model.toast)
        .alert("操作提示", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("知道了", role: .cancel) { model.error = nil }
            Button("权限设置") { model.section = .settings; model.error = nil }
        } message: { Text(model.error ?? "") }
        .background(OCRSheetPresenter(session: ocrSession) { model.showToast($0) })
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Palette.accent.gradient).frame(width: 39, height: 39)
                    Image(systemName: "viewfinder").font(.system(size: 24, weight: .medium)).foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("拾光截图").font(.system(size: 17, weight: .bold))
                    Text("L U M A S H O T").font(.system(size: 8, weight: .semibold)).tracking(1.2).foregroundStyle(Palette.muted)
                }
            }.padding(.horizontal, 23).padding(.top, 54).padding(.bottom, 42)

            Text("工作空间").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted).padding(.leading, 27).padding(.bottom, 12)
            VStack(spacing: 7) {
                ForEach(AppSection.allCases) { section in
                    Button {
                        withAnimation(Motion.easeOut(0.18)) { model.section = section }
                    } label: {
                        HStack(spacing: 11) {
                            Image(systemName: section.symbol).font(.system(size: 16, weight: .medium)).frame(width: 21)
                            Text(section.title).font(.system(size: 13, weight: model.section == section ? .semibold : .medium))
                            Spacer()
                            if section == .history && !store.items.isEmpty {
                                Text("\(store.items.count)").font(.system(size: 10, weight: .medium)).padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(model.section == section ? Palette.accent.opacity(0.1) : Palette.ink.opacity(0.06), in: Capsule())
                            }
                        }
                        .foregroundStyle(model.section == section ? Palette.accentText : Palette.muted)
                        .padding(.horizontal, 13).frame(height: 43)
                        .background(model.section == section ? Palette.accent.opacity(0.085) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain)
                    .accessibilityAddTraits(model.section == section ? .isSelected : [])
                    .focusVisible(cornerRadius: 10)
                }
            }.padding(.horizontal, 15)

            Spacer(minLength: 36)
            Button { NSApp.terminate(nil) } label: {
                Label("退出拾光截图", systemImage: "power")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
                    .padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 15).padding(.bottom, 18)
        }.frame(width: 207).background(Palette.sidebar)
    }

    private var header: some View {
        HStack {
            Text(model.section.title)
                .font(.system(size: 25, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: model.importImage) {
                Label("打开图片", systemImage: "plus").font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border))
            }.buttonStyle(.plain).help("打开本地图片并标注 · ⌘O")
            .focusVisible(cornerRadius: 8)
        }
    }

    private var captureContent: some View {
        Group {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("截图").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text("⌃ Control    ⇧ Shift").font(.system(size: 10)).foregroundStyle(Palette.muted)
                }
                HStack(spacing: 12) {
                    ForEach(CaptureMode.allCases) { mode in
                        ModeCard(title: mode.title, symbol: mode.symbol, key: mode.keyNumber, primary: mode == .region, disabled: model.captureInProgress || model.recordingIsActive) { model.capture(mode) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("录屏").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text("停止录屏  ⌃ ⇧ 0").font(.system(size: 10)).foregroundStyle(Palette.muted)
                }
                HStack(spacing: 12) {
                    ForEach(RecordingMode.allCases) { mode in
                        ModeCard(title: mode.title, symbol: mode.symbol, key: mode.keyNumber, primary: false, disabled: model.captureInProgress || model.recordingIsActive) { model.record(mode) }
                    }
                }
            }
            if !model.shortcutIssues.isEmpty {
                Label(model.shortcutIssues.joined(separator: "\n"), systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            if !model.screenPermission {
                HStack(spacing: 11) {
                    Image(systemName: "hand.raised.circle").font(.system(size: 22)).foregroundStyle(Palette.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("截图和录屏需要屏幕录制权限").font(.system(size: 11, weight: .semibold))
                        Text("在系统设置中允许拾光截图访问屏幕。")
                            .font(.system(size: 10)).foregroundStyle(Palette.muted)
                    }
                    Spacer()
                    Button("开启权限", action: model.requestScreenPermission).buttonStyle(.plain).foregroundStyle(Palette.accentText).font(.system(size: 11, weight: .semibold))
                }.padding(15).background(Palette.accent.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("最近截图").font(.system(size: 14, weight: .semibold))
                    if !store.items.isEmpty { Text("\(store.items.count)").font(.system(size: 10)).foregroundStyle(Palette.muted) }
                    Spacer()
                    Button("查看全部") { model.section = .history }.font(.system(size: 11)).foregroundStyle(Palette.muted).buttonStyle(.plain)
                }
                if store.items.isEmpty {
                    HStack(spacing: 15) {
                        Image(systemName: "photo.on.rectangle.angled").font(.system(size: 26, weight: .light)).foregroundStyle(Palette.accent.opacity(0.6))
                        VStack(alignment: .leading, spacing: 5) {
                            Text("暂无截图").font(.system(size: 12, weight: .medium))
                            Text("截图后可在这里重新打开原图。").font(.system(size: 10)).foregroundStyle(Palette.muted)
                        }
                        Spacer()
                        Button("体验标注") { model.openEditor(DemoArtwork.make()) }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.accentText)
                    }.padding(23).frame(maxWidth: .infinity)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 13))
                        .overlay(RoundedRectangle(cornerRadius: 13).stroke(Palette.border.opacity(0.7)))
                } else {
                    HStack(alignment: .top, spacing: 13) {
                        ForEach(Array(store.items.prefix(3))) { item in
                            CaptureThumbnail(item: item, model: model, store: store, onRecognize: { recognize(item) })
                        }
                        if store.items.count < 3 { Spacer(minLength: 0) }
                    }
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "info.circle").foregroundStyle(Palette.accent)
                Text(model.status).foregroundStyle(Palette.muted)
                Spacer()
            }.font(.system(size: 10))
        }
    }

    private func recognize(_ item: CaptureItem) {
        guard let image = store.image(for: item), let cgImage = ImageEncoding.cgImage(from: image) else {
            model.showToast("无法读取这张截图")
            return
        }
        ocrSession.recognize(image: cgImage, region: nil, kind: "历史原图")
    }

}

struct KeyCap: View {
    var text: String
    var body: some View {
        Text(text).font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(Palette.muted).frame(minWidth: 19, minHeight: 19)
            .background(Palette.surface.opacity(0.94), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Palette.border))
    }
}

private struct ModeCard: View {
    let title: String
    let symbol: String
    let key: String
    let primary: Bool
    let disabled: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Image(systemName: symbol).font(.system(size: 20, weight: .medium))
                        .foregroundStyle(primary ? Palette.onAccent : Palette.accentText)
                        .frame(width: 26, height: 26)
                    Text(title).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(primary ? Palette.onAccent : Palette.ink)
                }
                HStack(spacing: 4) {
                    KeyCap(text: "⌃")
                    KeyCap(text: "⇧")
                    KeyCap(text: key)
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(primary ? Palette.accent : Palette.surface, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(hovered ? Palette.accent : Palette.border))
            .contentShape(RoundedRectangle(cornerRadius: 13))
            .offset(y: hovered && !Motion.reduce ? -2 : 0)
        }
        .buttonStyle(.plain).disabled(disabled)
        .accessibilityLabel(title)
        .accessibilityHint("Control Shift " + key)
        .onHover { hovered = $0 && !disabled }
        .focusVisible(cornerRadius: 13)
        .animation(Motion.easeOut(0.16), value: hovered)
    }
}
