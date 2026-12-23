import AppKit
import SwiftUI

@main
struct LumaShotMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = AppModel()
    private var statusItem: NSStatusItem?
    private var window: NSWindow?
    private var previewEditor: EditorWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        let content = DashboardView(model: model, store: model.store)
        let hosting = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1170, height: 850), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "拾光截图 · LumaShot"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        AppearanceStore.apply(model.appearancePreference)
        window.backgroundColor = Palette.backgroundNSColor
        window.minSize = NSSize(width: 1060, height: 760)
        window.contentView = hosting
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("LumaShotMainWindow")
        self.window = window
        model.mainWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let previewIndex = CommandLine.arguments.firstIndex(of: "--render-previews"), CommandLine.arguments.count > previewIndex + 1 {
            Task { await renderPreviews(to: CommandLine.arguments[previewIndex + 1]) }
        } else if let smokeIndex = CommandLine.arguments.firstIndex(of: "--record-smoke"), CommandLine.arguments.count > smokeIndex + 1 {
            Task { await runRecordSmoke(to: CommandLine.arguments[smokeIndex + 1]) }
        } else if let gifIndex = CommandLine.arguments.firstIndex(of: "--export-gif"), CommandLine.arguments.count > gifIndex + 2 {
            Task { await runGIFExport(from: CommandLine.arguments[gifIndex + 1], to: CommandLine.arguments[gifIndex + 2]) }
        } else {
            installStatusItem()
            model.onRecordingChromeChange = { [weak self] in self?.refreshStatusItem() }
            model.start()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.recording.isActive else { return .terminateNow }
        Task { @MainActor in
            await model.finishRecordingBeforeQuit()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.handleReopen(hasVisibleWindows: flag)
        // Our window routing handles this event; AppKit must not also reopen
        // the dashboard when only a capture panel or editor is present.
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let image = NSImage(contentsOf: url) { model.openEditor(image) }
        }
    }

    private func installMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(title: "拾光截图", action: nil, keyEquivalent: "")
        let appMenu = NSMenu()
        appMenu.addItem(item("关于拾光截图", action: #selector(about)))
        appMenu.addItem(.separator())
        appMenu.addItem(item("偏好设置…", action: #selector(settings), key: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(item("隐藏拾光截图", action: #selector(NSApplication.hide(_:)), key: "h", target: NSApp))
        appMenu.addItem(item("退出拾光截图", action: #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        appItem.submenu = appMenu; main.addItem(appItem)

        let fileItem = NSMenuItem(title: "文件", action: nil, keyEquivalent: ""); let file = NSMenu(title: "文件")
        file.addItem(item("打开图片…", action: #selector(openImage), key: "o"))
        file.addItem(item("保存标注图片…", action: #selector(AnnotationCanvasView.saveDocument(_:)), key: "s", target: nil))
        file.addItem(.separator())
        file.addItem(statusItem("区域截图", action: #selector(region), key: "1"))
        file.addItem(statusItem("窗口截图", action: #selector(captureWindow), key: "2"))
        file.addItem(statusItem("全屏截图", action: #selector(fullscreen), key: "3"))
        file.addItem(statusItem("滚动长截图", action: #selector(scroll), key: "4"))
        file.addItem(.separator())
        file.addItem(item("区域录屏", action: #selector(regionRecord)))
        file.addItem(item("窗口录屏", action: #selector(windowRecord)))
        file.addItem(item("全屏录屏", action: #selector(fullscreenRecord)))
        file.addItem(item("停止录屏", action: #selector(stopRecord)))
        file.addItem(item("导出上次录屏为 GIF", action: #selector(exportLastGIF)))
        file.addItem(.separator())
        file.addItem(item("关闭窗口", action: #selector(NSWindow.performClose(_:)), key: "w", target: nil))
        fileItem.submenu = file; main.addItem(fileItem)

        let editItem = NSMenuItem(title: "编辑", action: nil, keyEquivalent: ""); let edit = NSMenu(title: "编辑")
        edit.addItem(item("撤销", action: #selector(AnnotationCanvasView.undo(_:)), key: "z", target: nil))
        let redo = item("重做", action: #selector(AnnotationCanvasView.redo(_:)), key: "z", target: nil); redo.keyEquivalentModifierMask = [.command, .shift]; edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(item("剪切", action: #selector(NSText.cut(_:)), key: "x", target: nil))
        edit.addItem(item("复制", action: #selector(NSText.copy(_:)), key: "c", target: nil))
        edit.addItem(item("粘贴", action: #selector(NSText.paste(_:)), key: "v", target: nil))
        edit.addItem(item("全选", action: #selector(NSText.selectAll(_:)), key: "a", target: nil))
        editItem.submenu = edit; main.addItem(editItem)
        let windowItem = NSMenuItem(title: "窗口", action: nil, keyEquivalent: ""); let windows = NSMenu(title: "窗口")
        windows.addItem(item("显示主窗口", action: #selector(showMain)))
        windows.addItem(item("最小化", action: #selector(NSWindow.performMiniaturize(_:)), key: "m", target: nil))
        windowItem.submenu = windows; main.addItem(windowItem); NSApp.windowsMenu = windows
        let helpItem = NSMenuItem(title: "帮助", action: nil, keyEquivalent: ""); let help = NSMenu(title: "帮助")
        help.addItem(item("体验标注", action: #selector(demo)))
        help.addItem(item("权限与快捷键", action: #selector(settings)))
        helpItem.submenu = help; main.addItem(helpItem)
        NSApp.mainMenu = main
    }

    private func item(_ title: String, action: Selector, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        // First-responder edit/window actions need nil; app actions are implemented here.
        let appActions: [Selector] = [#selector(about), #selector(settings), #selector(openImage), #selector(region), #selector(captureWindow), #selector(fullscreen), #selector(scroll), #selector(regionRecord), #selector(windowRecord), #selector(fullscreenRecord), #selector(stopRecord), #selector(exportLastGIF), #selector(showMain), #selector(demo)]
        item.target = target ?? (appActions.contains(action) ? self : nil)
        return item
    }

    private func statusItem(_ title: String, action: Selector, key: String) -> NSMenuItem {
        let item = item(title, action: action, key: key)
        item.keyEquivalentModifierMask = [.control, .shift]
        return item
    }

    private func installStatusItem() {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "拾光截图")
        let menu = NSMenu()
        menu.addItem(item("拾光截图 · LumaShot", action: #selector(showMain)))
        menu.addItem(.separator())
        menu.addItem(statusItem("区域截图", action: #selector(region), key: "1"))
        menu.addItem(statusItem("窗口截图", action: #selector(captureWindow), key: "2"))
        menu.addItem(statusItem("全屏截图", action: #selector(fullscreen), key: "3"))
        menu.addItem(statusItem("滚动长截图", action: #selector(scroll), key: "4"))
        menu.addItem(.separator())
        menu.addItem(item("区域录屏     ⌃⇧5", action: #selector(regionRecord)))
        menu.addItem(item("窗口录屏     ⌃⇧6", action: #selector(windowRecord)))
        menu.addItem(item("全屏录屏     ⌃⇧7", action: #selector(fullscreenRecord)))
        menu.addItem(item("停止录屏     ⌃⇧0", action: #selector(stopRecord)))
        menu.addItem(item("导出上次录屏为 GIF", action: #selector(exportLastGIF)))
        menu.addItem(.separator())
        menu.addItem(item("显示主窗口", action: #selector(showMain)))
        menu.addItem(item("偏好设置…", action: #selector(settings)))
        menu.addItem(item("退出", action: #selector(NSApplication.terminate(_:)), target: NSApp))
        status.menu = menu; statusItem = status
        refreshStatusItem()
    }

    private func refreshStatusItem() {
        guard let button = statusItem?.button else { return }
        if model.recordingIsLive {
            statusItem?.length = NSStatusItem.variableLength
            button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "正在录屏")
            button.image?.isTemplate = false
            button.contentTintColor = NSColor(calibratedRed: 0.86, green: 0.22, blue: 0.27, alpha: 1)
            button.title = " \(model.recordingElapsedText)"
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        } else {
            statusItem?.length = NSStatusItem.squareLength
            button.title = ""
            button.contentTintColor = nil
            button.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "拾光截图")
        }
    }

    @objc private func showMain() { model.showMainWindow() }
    @objc private func region() { model.capture(.region) }
    @objc private func captureWindow() { model.capture(.window) }
    @objc private func fullscreen() { model.capture(.fullscreen) }
    @objc private func scroll() { model.capture(.scroll) }
    @objc private func regionRecord() { model.record(.region) }
    @objc private func windowRecord() { model.record(.window) }
    @objc private func fullscreenRecord() { model.record(.fullscreen) }
    @objc private func stopRecord() { model.stopRecording() }
    @objc private func exportLastGIF() { model.recording.exportLastRecordingAsGIF() }
    @objc private func openImage() { model.importImage() }
    @objc private func settings() { model.section = .settings; model.showMainWindow() }
    @objc private func demo() { model.openEditor(DemoArtwork.make()) }
    @objc private func about() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "拾光截图 LumaShot", .applicationVersion: AppVersion.current,
            .credits: NSAttributedString(string: "截下此刻，留住灵感。\n原生 macOS 截图、滚动拼接与轻量标注。\n开源许可：MIT · github.com/BenjaminXu24/LumaShot"),
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): "Copyright © 2026 BenjaminXu24. MIT License."
        ])
    }

    private func renderPreviews(to path: String) async {
        do {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for appearance in [AppearancePreference.light, .dark] {
                AppearanceStore.apply(appearance)
                window?.appearance = appearance.nsAppearance
                window?.backgroundColor = Palette.backgroundNSColor
                let output = directory.appendingPathComponent(appearance.rawValue, isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                try await renderPreviewSet(to: output)
            }
            print("PREVIEWS_OK \(path)")
        } catch { fputs("Preview failed: \(error)\n", stderr) }
        NSApp.terminate(nil)
    }

    private func renderPreviewSet(to directory: URL) async throws {
        for (section, filename) in [(AppSection.capture, "01-home.png"), (.history, "02-history.png"), (.settings, "03-settings.png")] {
            model.section = section
            try await Task.sleep(nanoseconds: 700_000_000)
            if let view = window?.contentView {
                scrollPreview(in: view, to: 0)
                try await Task.sleep(nanoseconds: 200_000_000)
                try render(view, to: directory.appendingPathComponent(filename))
            }
        }
        model.section = .capture
        try await Task.sleep(nanoseconds: 400_000_000)
        if let view = window?.contentView {
            scrollPreview(in: view, to: 430)
            try await Task.sleep(nanoseconds: 400_000_000)
            try render(view, to: directory.appendingPathComponent("01-home-recording.png"))
        }
        previewEditor?.close()
        let editor = EditorWindowController(image: DemoArtwork.make(), onCopy: { _ in }, onSave: { _ in })
        editor.window?.appearance = NSApp.appearance
        editor.editorModel.commit(EditorAnnotation(tool: .rectangle, points: [CGPoint(x: 82, y: 273), CGPoint(x: 598, y: 448)], color: NSColor(srgbRed: 0.49, green: 0.35, blue: 0.94, alpha: 1), lineWidth: 5))
        editor.editorModel.commit(EditorAnnotation(tool: .arrow, points: [CGPoint(x: 625, y: 548), CGPoint(x: 826, y: 415)], color: NSColor(srgbRed: 0.98, green: 0.32, blue: 0.38, alpha: 1), lineWidth: 6))
        editor.editorModel.commit(EditorAnnotation(tool: .number, points: [CGPoint(x: 742, y: 210)], color: NSColor(srgbRed: 0.49, green: 0.35, blue: 0.94, alpha: 1), lineWidth: 5, number: 1, fontSize: 32))
        editor.editorModel.commit(EditorAnnotation(tool: .text, points: [CGPoint(x: 812, y: 178)], color: NSColor(srgbRed: 0.49, green: 0.35, blue: 0.94, alpha: 1), lineWidth: 5, text: "留住这一刻", fontSize: 30))
        previewEditor = editor; editor.showWindow(nil)
        try await Task.sleep(nanoseconds: 900_000_000)
        let copyTarget = NSApp.target(forAction: #selector(AnnotationCanvasView.copy(_:)), to: nil, from: nil)
        let undoTarget = NSApp.target(forAction: #selector(AnnotationCanvasView.undo(_:)), to: nil, from: nil)
        print("EDITOR_RESPONDER_COPY \(copyTarget is AnnotationCanvasView) UNDO \(undoTarget is AnnotationCanvasView)")
        if let view = editor.window?.contentView { try render(view, to: directory.appendingPathComponent("04-editor.png")) }
        try renderRecordingChrome(to: directory)
    }

    private func runRecordSmoke(to path: String) async {
        let url = URL(fileURLWithPath: path)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try await model.recording.smokeRecordFullscreen(to: url, duration: 1.6)
            let report = try await RecordingAssetInspector.inspect(url: url)
            guard report.hasVideoTrack, report.width >= 2, report.height >= 2, report.duration > 0.3, report.isPlayable else {
                fputs("RECORD_SMOKE_FAILED: unreadable movie \(report)\n", stderr)
                exit(2)
            }
            print("RECORD_SMOKE_OK \(report.width)x\(report.height) duration=\(String(format: "%.2f", report.duration)) audioTracks=\(report.audioTrackCount) path=\(url.path)")
        } catch {
            fputs("RECORD_SMOKE_FAILED: \(error.localizedDescription)\n", stderr)
            exit(error.localizedDescription == "CAPTURE_PERMISSION_MISSING" ? 77 : 2)
        }
        NSApp.terminate(nil)
    }

    private func runGIFExport(from sourcePath: String, to destinationPath: String) async {
        let source = URL(fileURLWithPath: sourcePath)
        let destination = URL(fileURLWithPath: destinationPath)
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let result = try await GIFExporter.export(from: source, to: destination)
            let inspection = try GIFInspector.inspect(url: destination)
            guard inspection.header.hasPrefix("GIF"), inspection.frameCount > 1, inspection.width >= 2, inspection.height >= 2, inspection.fileSize > 32 else {
                fputs("GIF_EXPORT_FAILED: unreadable gif \(inspection)\n", stderr)
                exit(2)
            }
            print("GIF_EXPORT_OK \(result.width)x\(result.height) frames=\(result.frameCount) bytes=\(result.fileSize) header=\(inspection.header) path=\(destination.path)")
        } catch {
            fputs("GIF_EXPORT_FAILED: \(error.localizedDescription)\n", stderr)
            exit(2)
        }
        NSApp.terminate(nil)
    }

    private func renderRecordingChrome(to directory: URL) throws {
        let state = RecordingControlState()
        state.mode = .region
        try renderPanel(RecordingSetupBar(state: state), size: NSSize(width: RecordingChrome.panelWidth, height: RecordingChrome.setupHeight), to: directory.appendingPathComponent("05-record-setup.png"))
        state.elapsedText = "00:12"
        try renderPanel(RecordingHUDBar(state: state), size: NSSize(width: 248, height: RecordingChrome.hudHeight), to: directory.appendingPathComponent("06-record-hud.png"))
        state.fileName = "拾光录屏 2026-12-21 19.40.00.mp4"
        try renderPanel(RecordingCompletionBar(state: state), size: NSSize(width: RecordingChrome.panelWidth, height: RecordingChrome.doneHeight), to: directory.appendingPathComponent("07-record-done.png"))
    }

    private func renderPanel<Content: View>(_ root: Content, size: NSSize, to url: URL) throws {
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApp.appearance
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hosting
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        try render(hosting, to: url)
        window.orderOut(nil)
    }

    private func scrollPreview(in view: NSView, to offset: CGFloat) {
        guard let scroll = findScrollView(in: view) else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func findScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let scroll = findScrollView(in: subview) { return scroll }
        }
        return nil
    }

    private func render(_ view: NSView, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.fileWriteUnknown) }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }
}
