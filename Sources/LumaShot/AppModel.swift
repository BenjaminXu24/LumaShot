import AppKit
import SwiftUI
import ServiceManagement
import ApplicationServices

@MainActor
final class AppModel: ObservableObject {
    @Published var section: AppSection = .capture
    @Published var toast: String?
    @Published var error: String?
    @Published var status = "准备好捕捉灵感"
    @Published var screenPermission = false
    @Published var accessibilityPermission = false
    @Published var microphonePermission = false
    @Published var search = ""
    @Published var captureInProgress = false
    @Published var recordingIsActive = false
    var recordingIsLive: Bool { recording.isRecording }
    var recordingElapsedText: String { recording.elapsedText }
    @Published var shortcutIssues: [String] = []
    @Published var autoCopy = UserDefaults.standard.bool(forKey: "autoCopy") {
        didSet { UserDefaults.standard.set(autoCopy, forKey: "autoCopy") }
    }
    @Published var playSound = UserDefaults.standard.object(forKey: "playSound") as? Bool ?? true {
        didSet { UserDefaults.standard.set(playSound, forKey: "playSound") }
    }
    @Published var captureDelay = UserDefaults.standard.integer(forKey: "captureDelay") {
        didSet { UserDefaults.standard.set(captureDelay, forKey: "captureDelay") }
    }
    @Published private(set) var showDockIcon = UserDefaults.standard.bool(forKey: "showDockIcon")
    @Published var showMenuIcon = UserDefaults.standard.bool(forKey: "showMenuIcon") {
        didSet {
            UserDefaults.standard.set(showMenuIcon, forKey: "showMenuIcon")
            onMenuIconChange?(showMenuIcon)
        }
    }
    var onMenuIconChange: ((Bool) -> Void)?

    func setDockIcon(_ visible: Bool) {
        guard NSApp.setActivationPolicy(visible ? .regular : .accessory) else {
            showDockIcon = NSApp.activationPolicy() == .regular
            showToast("无法更改程序坞图标，请重试")
            return
        }
        showDockIcon = visible
        UserDefaults.standard.set(visible, forKey: "showDockIcon")
        // Switching to accessory can hide the app's windows.
        if let window = mainWindow {
            window.canHide = visible
            showMainWindow()
        }
    }

    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var appearancePreference = AppearanceStore.load() {
        didSet {
            AppearanceStore.save(appearancePreference)
            AppearanceStore.apply(appearancePreference)
        }
    }

    let store = CaptureStore()
    let captureService = CaptureService()
    let recording = RecordingCoordinator()
    var onRecordingChromeChange: (() -> Void)?
    var mainWindow: NSWindow? {
        didSet { windowLifecycle.mainWindow = mainWindow }
    }
    private var editors: [EditorWindowController] = []
    private var hotkeys: GlobalHotKeyManager?
    private var toastTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private let windowLifecycle = CaptureWindowLifecycle()

    func start() {
        AppearanceStore.apply(appearancePreference)
        refreshPermissions()
        captureService.onCapture = { [weak self] image, mode in
            guard let self else { return }
            self.captureInProgress = false
            self.restoreCaptureWindows(includingMainWindow: false)
            self.status = "截图完成 · \(image.pixelSizeDescription)"
            if self.store.add(image: image, mode: mode) == nil {
                self.showToast("截图已打开，但历史记录保存失败，请检查磁盘空间")
            }
            if self.playSound { NSSound(named: "Tink")?.play() }
            if self.autoCopy { _ = ExportService.copy(image) }
            self.openEditor(image)
        }
        captureService.onStatus = { [weak self] message in
            self?.status = message
            if !((self?.captureService.isBusy) ?? true) {
                self?.captureInProgress = false
                self?.restoreCaptureWindows()
                if !(self?.mainWindow?.isVisible ?? true) { self?.showMainWindow() }
            }
        }
        captureService.onError = { [weak self] message in
            self?.captureInProgress = false
            self?.restoreCaptureWindows()
            self?.showMainWindow()
            self?.refreshPermissions()
            self?.error = message
        }
        recording.isCaptureBusy = { [weak self] in
            (self?.captureInProgress ?? false) || (self?.captureService.isBusy ?? false)
        }
        recording.onStatus = { [weak self] message in self?.status = message }
        recording.onError = { [weak self] message in
            self?.refreshPermissions()
            self?.error = message
        }
        recording.onToast = { [weak self] message in self?.showToast(message) }
        recording.onChromeChange = { [weak self] in
            guard let self else { return }
            if self.recordingIsActive != self.recording.isActive {
                self.recordingIsActive = self.recording.isActive
            }
            self.onRecordingChromeChange?()
        }
        recording.onSessionEnded = { [weak self] in
            self?.restoreCaptureWindows()
        }
        hotkeys = GlobalHotKeyManager { [weak self] action in
            switch action {
            case .capture(let mode): self?.capture(mode)
            case .record(let mode): self?.record(mode)
            case .stopRecording: self?.recording.handleHotKeyStop()
            }
        }
        shortcutIssues = hotkeys?.registerDefaults() ?? []
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshPermissions() }
        }
    }

    func capture(_ mode: CaptureMode) {
        guard !captureInProgress, !captureService.isBusy, !recordingIsActive else { return }
        captureInProgress = true
        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.status = mode == .scroll ? "准备选择滚动区域" : "准备\(mode.title)"
            self.windowLifecycle.hideForCapture(editorWindows: self.editors.compactMap(\.window))
            let delay = CaptureTiming.preferenceDelayNanoseconds(self.captureDelay)
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard !Task.isCancelled else { self.captureInProgress = false; return }
            self.captureService.capture(mode)
        }
    }

    func cancelCapture() {
        captureTask?.cancel()
        captureService.cancel()
        captureInProgress = false
        restoreCaptureWindows()
        showMainWindow()
    }

    func record(_ mode: RecordingMode) {
        guard !captureInProgress, !captureService.isBusy, !recordingIsActive else { return }
        windowLifecycle.hideForCapture(editorWindows: editors.compactMap(\.window))
        recording.begin(mode)
    }

    func stopRecording() {
        recording.handleHotKeyStop()
    }

    func finishRecordingBeforeQuit() async {
        await recording.finishBeforeQuit()
    }

    private func restoreCaptureWindows(includingMainWindow: Bool = true) {
        windowLifecycle.restoreAfterCapture(includingMainWindow: includingMainWindow)
    }

    func openEditor(_ image: NSImage) {
        let controller = EditorWindowController(image: image, onCopy: { [weak self] image in
            if ExportService.copy(image) {
                self?.showToast("已复制到剪贴板，随处粘贴吧")
                return true
            }
            self?.error = "复制失败，请重试。"
            return false
        }, onSave: { [weak self] image in
            if let url = ExportService.save(image) {
                self?.showToast("已保存到 \(url.lastPathComponent)")
                return true
            }
            return false
        })
        controller.onClose = { [weak self, weak controller] in
            self?.editors.removeAll { $0 === controller }
        }
        editors.append(controller)
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    func showMainWindow() {
        windowLifecycle.showMainWindow()
        NSApp.activate(ignoringOtherApps: true)
    }

    func handleReopen(hasVisibleWindows: Bool) {
        if windowLifecycle.handleReopen(captureInProgress: captureInProgress || captureService.isBusy || recordingIsActive,
                                        hasVisibleWindows: hasVisibleWindows,
                                        editorWindows: editors.compactMap(\.window)) {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func importImage() {
        let panel = NSOpenPanel()
        panel.title = "打开图片并标注"
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) else { return }
        openEditor(image)
    }

    func refreshPermissions() {
        screenPermission = CaptureService.hasScreenPermission
        accessibilityPermission = AXIsProcessTrusted()
        microphonePermission = MicrophoneAccess.authorization == .authorized
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func requestScreenPermission() {
        if !captureService.requestScreenPermission() { openPrivacy("Privacy_ScreenCapture") }
        refreshPermissions()
    }

    func requestMicrophone() {
        Task { @MainActor in
            let status = await MicrophoneAccess.requestIfNeeded()
            microphonePermission = status == .authorized
            if status != .authorized {
                openPrivacy("Privacy_Microphone")
            }
        }
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { openPrivacy("Privacy_Accessibility") }
        refreshPermissions()
    }

    func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
    }

    func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            refreshPermissions()
        } catch { self.error = "无法更新登录启动设置：\(error.localizedDescription)"; refreshPermissions() }
    }

    func revealHistory() { NSWorkspace.shared.open(store.directory) }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }
}
