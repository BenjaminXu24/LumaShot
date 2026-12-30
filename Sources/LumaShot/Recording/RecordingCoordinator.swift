import AppKit
import AVFoundation
import ScreenCaptureKit

@MainActor
final class RecordingCoordinator: ObservableObject {
    @Published private(set) var phase: RecordingPhase = .idle
    @Published private(set) var elapsedText = "00:00"
    @Published private(set) var lastSavedURL: URL?
    @Published private(set) var lastGIFURL: URL?

    let session = RecordingSession()
    var onStatus: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onToast: ((String) -> Void)?
    var onChromeChange: (() -> Void)?
    var onSessionEnded: (() -> Void)?
    var isCaptureBusy: () -> Bool = { false }

    private let recorder = ScreenRecorder()
    private let controls = RecordingControls()
    private var writer: MovieWriter?
    private var currentOutputURL: URL?
    private var overlay: SelectionOverlay?
    private var frozenFrames: [CGDirectDisplayID: FrozenScreenFrame] = [:]
    private var target: RecordingTarget?
    private var timer: Timer?
    private var escapeMonitor: Any?
    private var localKeyMonitor: Any?
    private var pendingNotice: String?
    private var finishing = false
    private var gifTask: Task<Void, Never>?
    private var gifCancellation: GIFExportCancellation?
    private let directory: URL

    var isActive: Bool { session.isActive }
    var isRecording: Bool { session.isRecording }

    init(directory: URL = RecordingOutput.recordingsDirectory()) {
        self.directory = directory
        recorder.onStreamStopped = { [weak self] error in
            Task { @MainActor in
                guard let self, self.session.isRecording || self.session.phase == .starting else { return }
                if let error {
                    await self.fail(error.localizedDescription)
                } else {
                    await self.stop(save: true)
                }
            }
        }
        wireControls()
    }

    func begin(_ mode: RecordingMode) {
        guard !isCaptureBusy() else {
            onSessionEnded?()
            return
        }
        guard let id = session.begin(mode: mode) else {
            onSessionEnded?()
            return
        }
        publish()
        guard CaptureService.hasScreenPermission || CGRequestScreenCaptureAccess() else {
            session.fail(id: id, message: "请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」允许 LumaShot 录制屏幕。授权后请重新打开应用再录屏。")
            publish()
            onError?(session.lastError ?? "缺少屏幕录制权限。")
            session.reset()
            publish()
            onSessionEnded?()
            return
        }
        onStatus?("准备\(mode.title)")
        Task { await prepare(mode: mode, id: id) }
    }

    func stopFromUser() {
        Task { await stop(save: true) }
    }

    func cancelFromUser() {
        Task { await cancel() }
    }

    func handleHotKeyStop() {
        if session.canStop {
            stopFromUser()
        } else if session.canCancel {
            cancelFromUser()
        }
    }

    func finishBeforeQuit() async {
        if session.isRecording || session.phase == .starting {
            await stop(save: true)
        } else if session.isActive {
            await cancel()
        }
    }

    /// Headless fullscreen recording used by smoke checks. Does not show chrome.
    func smokeRecordFullscreen(to url: URL, duration: TimeInterval) async throws {
        guard CaptureService.hasScreenPermission else {
            throw RecordingFailure.message("CAPTURE_PERMISSION_MISSING")
        }
        guard let id = session.begin(mode: .fullscreen) else {
            throw RecordingFailure.message("录屏状态机正忙。")
        }
        defer {
            session.reset()
            publish()
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        guard let screen else { throw RecordingFailure.message("没有找到可用的显示器。") }
        let target = RecordingTarget(mode: .fullscreen, screen: screen, rect: screen.frame, window: nil)
        let plan = RecordingAudioPlan(capturesSystemAudio: false, capturesMicrophone: false, microphoneNotice: nil)
        session.markConfiguring(id: id)
        session.markStarting(id: id)
        try await startEngine(target: target, content: content, plan: plan, outputURL: url, sessionID: id, showHUD: false)
        try await Task.sleep(nanoseconds: UInt64(max(0.4, duration) * 1_000_000_000))
        try await finishEngine(finalURL: url, sessionID: id, announce: false)
    }

    private func prepare(mode: RecordingMode, id: UUID) async {
        do {
            // AppModel owns window hiding. Wait one compositor frame so those
            // windows are gone before the freeze capture.
            try await Task.sleep(for: .milliseconds(CaptureTiming.compositorSettleMilliseconds))
            guard session.sessionID == id else { return }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard session.sessionID == id else { return }
            if mode == .fullscreen {
                let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
                guard let screen else { throw RecordingFailure.message("没有找到可用的显示器。") }
                target = RecordingTarget(mode: mode, screen: screen, rect: screen.frame, window: nil)
                session.markConfiguring(id: id)
                publish()
                showSetup(near: nil, screen: screen)
                return
            }
            frozenFrames = try await FrozenDisplayCapture.captureAll(content: content)
            guard session.sessionID == id else { return }
            session.markSelecting(id: id)
            publish()
            let windows = ScreenRecorder.orderedWindows(content.windows)
            let selection = await withCheckedContinuation { continuation in
                let overlay = SelectionOverlay(
                    mode: mode == .window ? .window : .region,
                    windows: windows,
                    frozen: frozenFrames,
                    prompt: mode.selectionPrompt,
                    minimumSize: 16
                ) { selection in
                    continuation.resume(returning: selection)
                }
                self.overlay = overlay
                overlay.show()
            }
            overlay = nil
            frozenFrames.removeAll()
            guard session.sessionID == id else { return }
            guard let selection else {
                await cancel()
                return
            }
            target = RecordingTarget(mode: mode, screen: selection.screen, rect: selection.rect, window: selection.window)
            session.markConfiguring(id: id)
            publish()
            showSetup(near: selection.rect, screen: selection.screen)
        } catch {
            await fail(error.localizedDescription)
        }
    }

    private func startFromControls() {
        guard let id = session.sessionID, session.canStart, let target else { return }
        session.updateAudio(
            RecordingAudioOptions(
                capturesSystemAudio: controls.state.capturesSystemAudio,
                capturesMicrophone: controls.state.capturesMicrophone
            )
        )
        session.markStarting(id: id)
        controls.state.busy = true
        publish()
        Task { await startAfterPermissions(id: id, target: target) }
    }

    private func startAfterPermissions(id: UUID, target: RecordingTarget) async {
        do {
            var microphone = MicrophoneAccess.authorization
            if session.audio.capturesMicrophone {
                microphone = await MicrophoneAccess.requestIfNeeded()
            }
            guard session.sessionID == id else { return }
            let plan = RecordingAudioPolicy.resolve(
                requested: session.audio,
                microphone: microphone,
                microphoneAvailable: MicrophoneAccess.hasCaptureDevice
            )
            pendingNotice = plan.microphoneNotice
            if let notice = plan.microphoneNotice {
                onToast?(notice)
            }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard session.sessionID == id else { return }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            RecordingOutput.removePartialFiles(in: directory)
            let partial = RecordingOutput.makePartialURL(in: directory)
            try await startEngine(target: target, content: content, plan: plan, outputURL: partial, sessionID: id, showHUD: true)
        } catch {
            await fail(error.localizedDescription)
        }
    }

    private func startEngine(
        target: RecordingTarget,
        content: SCShareableContent,
        plan: RecordingAudioPlan,
        outputURL: URL,
        sessionID: UUID,
        showHUD: Bool
    ) async throws {
        let scale = target.screen.backingScaleFactor
        let aligned = RecordingGeometry.alignedCapture(
            pointWidth: target.rect.width,
            pointHeight: target.rect.height,
            scale: scale
        )
        let writer = try MovieWriter(
            outputURL: outputURL,
            configuration: MovieWriter.Configuration(
                width: aligned.pixels.width,
                height: aligned.pixels.height,
                includeSystemAudio: plan.capturesSystemAudio,
                includeMicrophone: plan.capturesMicrophone
            )
        )
        self.writer = writer
        currentOutputURL = outputURL
        try await recorder.start(target: target, content: content, plan: plan, writer: writer)
        guard session.sessionID == sessionID else {
            await recorder.stop()
            writer.cancel()
            return
        }
        session.markRecording(id: sessionID)
        publish()
        if showHUD {
            controls.showHUD(screen: target.screen)
            startTimer()
            installStopMonitors()
            onStatus?("正在录屏 \(elapsedText)")
        }
    }

    private func stop(save: Bool) async {
        guard !finishing else { return }
        guard let id = session.sessionID else { return }
        if session.phase == .configuring || session.phase == .selecting || session.phase == .preparing {
            await cancel()
            return
        }
        guard session.markStopping(id: id) else { return }
        finishing = true
        publish()
        stopTimer()
        removeStopMonitors()
        onStatus?("正在保存录屏…")
        let partial = currentOutputURL
        await recorder.stop()
        do {
            if save, let writer, let partial {
                try await writer.finish()
                let finalURL = uniqueFinalURL()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: finalURL.path) {
                    try FileManager.default.removeItem(at: finalURL)
                }
                try FileManager.default.moveItem(at: partial, to: finalURL)
                let report = try await RecordingAssetInspector.inspect(url: finalURL)
                guard report.hasVideoTrack, report.width >= 2, report.height >= 2, report.duration > 0, report.isPlayable else {
                    try? FileManager.default.removeItem(at: finalURL)
                    throw RecordingFailure.message("录屏文件无法读取，已丢弃不完整的输出。")
                }
                session.markCompleted(id: id, url: finalURL)
                lastSavedURL = finalURL
                self.writer = nil
                currentOutputURL = nil
                finishing = false
                publish()
                onSessionEnded?()
                let screen = target?.screen ?? NSScreen.main ?? NSScreen.screens[0]
                controls.showCompletion(fileName: finalURL.lastPathComponent, notice: pendingNotice, screen: screen)
                onStatus?("录屏完成 · \(finalURL.lastPathComponent)")
                onToast?("录屏已保存")
            } else {
                writer?.cancel()
                self.writer = nil
                currentOutputURL = nil
                session.cancel(id: id)
                finishing = false
                cleanupChrome()
                onSessionEnded?()
                publish()
            }
        } catch {
            writer?.cancel()
            self.writer = nil
            currentOutputURL = nil
            finishing = false
            await fail(error.localizedDescription)
        }
    }

    private func finishEngine(finalURL: URL, sessionID: UUID, announce: Bool) async throws {
        session.markStopping(id: sessionID)
        await recorder.stop()
        guard let writer else { throw RecordingFailure.message("录屏写入器丢失。") }
        try await writer.finish()
        self.writer = nil
        currentOutputURL = nil
        let report = try await RecordingAssetInspector.inspect(url: finalURL)
        guard report.hasVideoTrack, report.duration > 0, report.isPlayable else {
            throw RecordingFailure.message("录屏文件无法读取。")
        }
        session.markCompleted(id: sessionID, url: finalURL)
        if announce {
            onToast?("录屏已保存")
        }
    }

    private func cancel() async {
        guard let id = session.sessionID else {
            cleanupChrome()
            onSessionEnded?()
            return
        }
        stopTimer()
        removeStopMonitors()
        overlay?.cancel()
        overlay = nil
        frozenFrames.removeAll()
        await recorder.stop()
        writer?.cancel()
        writer = nil
        currentOutputURL = nil
        session.cancel(id: id)
        finishing = false
        cleanupChrome()
        onSessionEnded?()
        onStatus?("已取消录屏")
        publish()
    }

    private func fail(_ message: String) async {
        let id = session.sessionID
        stopTimer()
        removeStopMonitors()
        overlay?.cancel()
        overlay = nil
        frozenFrames.removeAll()
        await recorder.stop()
        writer?.cancel()
        writer = nil
        currentOutputURL = nil
        if let id { session.fail(id: id, message: message) }
        finishing = false
        cleanupChrome()
        onSessionEnded?()
        publish()
        onError?(message)
        session.reset()
        publish()
    }

    private func showSetup(near rect: CGRect?, screen: NSScreen) {
        controls.state.capturesSystemAudio = session.audio.capturesSystemAudio
        controls.state.capturesMicrophone = session.audio.capturesMicrophone
        controls.showSetup(mode: session.mode ?? .region, near: rect, screen: screen)
        installStopMonitors()
        onStatus?("确认声音选项后开始录制")
    }

    private func wireControls() {
        controls.state.onStart = { [weak self] in self?.startFromControls() }
        controls.state.onCancel = { [weak self] in self?.cancelFromUser() }
        controls.state.onStop = { [weak self] in self?.stopFromUser() }
        controls.state.onOpen = { [weak self] in
            guard let url = self?.lastSavedURL else { return }
            NSWorkspace.shared.open(url)
        }
        controls.state.onReveal = { [weak self] in
            guard let url = self?.lastSavedURL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        controls.state.onCopyFile = { [weak self] in
            guard let url = self?.lastSavedURL else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
            self?.onToast?("已复制录屏文件")
        }
        controls.state.onCopyPath = { [weak self] in
            guard let url = self?.lastSavedURL else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
            self?.onToast?("已复制录屏路径")
        }
        controls.state.onExportGIF = { [weak self] in self?.exportLastRecordingAsGIF() }
        controls.state.onCancelGIF = { [weak self] in self?.cancelGIFExport() }
        controls.state.onRevealGIF = { [weak self] in
            guard let url = self?.lastGIFURL else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        controls.state.onCopyGIFFile = { [weak self] in
            guard let url = self?.lastGIFURL else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
            self?.onToast?("已复制 GIF 文件")
        }
        controls.state.onCopyGIFPath = { [weak self] in
            guard let url = self?.lastGIFURL else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.path, forType: .string)
            self?.onToast?("已复制 GIF 路径")
        }
        controls.state.onDismiss = { [weak self] in
            self?.cancelGIFExport()
            self?.controls.close()
            self?.session.reset()
            self?.target = nil
            self?.pendingNotice = nil
            self?.publish()
        }
    }

    func exportLastRecordingAsGIF() {
        guard let source = lastSavedURL else {
            onError?("还没有可导出的录屏。")
            return
        }
        exportGIF(from: source)
    }

    func cancelGIFExport() {
        gifCancellation?.cancel()
        gifTask?.cancel()
        gifTask = nil
        if controls.state.gifPhase == .exporting {
            controls.state.gifPhase = .idle
            controls.state.gifProgress = 0
            controls.state.gifNotice = "已取消 GIF 导出。"
        }
        gifCancellation = nil
    }

    private func exportGIF(from source: URL) {
        cancelGIFExport()
        let cancellation = GIFExportCancellation()
        gifCancellation = cancellation
        controls.state.gifPhase = .exporting
        controls.state.gifProgress = 0
        controls.state.gifNotice = nil
        let destination = GIFOutput.uniqueDestination(for: source)
        gifTask = Task { [weak self] in
            do {
                let result = try await GIFExporter.export(
                    from: source,
                    to: destination,
                    cancellation: cancellation
                ) { [weak self] value in
                    Task { @MainActor in
                        self?.controls.state.gifProgress = value
                    }
                }
                guard let self, !cancellation.isCancelled else { return }
                self.lastGIFURL = result.url
                self.controls.state.gifPhase = .finished
                self.controls.state.gifProgress = 1
                self.controls.state.gifFileName = result.url.lastPathComponent
                self.onToast?("GIF 已保存")
                self.onStatus?("GIF 完成 · \(result.url.lastPathComponent)")
            } catch GIFExportError.cancelled {
                guard let self else { return }
                self.controls.state.gifPhase = .idle
                self.controls.state.gifProgress = 0
                self.controls.state.gifNotice = "已取消 GIF 导出。"
            } catch {
                guard let self else { return }
                self.controls.state.gifPhase = .failed
                self.controls.state.gifNotice = error.localizedDescription
                self.onToast?(error.localizedDescription)
            }
        }
    }

    private func startTimer() {
        stopTimer()
        controls.state.elapsedText = elapsedText
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        let formatted = RecordingClock.format(session.elapsed())
        guard session.isRecording, formatted != elapsedText else { return }
        elapsedText = formatted
        controls.state.elapsedText = elapsedText
        onChromeChange?()
        onStatus?("正在录屏 \(elapsedText)")
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func installStopMonitors() {
        removeStopMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor in self?.handleHotKeyStop() }
                return nil
            }
            return event
        }
    }

    private func removeStopMonitors() {
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        localKeyMonitor = nil
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    private func cleanupChrome() {
        controls.close()
        elapsedText = "00:00"
    }

    private func uniqueFinalURL() -> URL {
        let base = RecordingOutput.makeFileName()
        var url = directory.appendingPathComponent(base)
        var index = 2
        while FileManager.default.fileExists(atPath: url.path) {
            let stem = (base as NSString).deletingPathExtension
            url = directory.appendingPathComponent("\(stem) \(index).mp4")
            index += 1
        }
        return url
    }

    private func publish() {
        phase = session.phase
        onChromeChange?()
    }
}
