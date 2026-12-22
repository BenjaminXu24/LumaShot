import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit

struct RecordingTarget {
    var mode: RecordingMode
    var screen: NSScreen
    var rect: CGRect
    var window: SCWindow?
}

/// Owns the ScreenCaptureKit stream for one recording. Stop always tears the stream down.
final class ScreenRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let sampleQueue = DispatchQueue(label: "com.lumashot.screen-recorder")
    private var stream: SCStream?
    private var writer: MovieWriter?
    private var microphoneCapture: MicrophoneCapture?
    private var stopping = false
    var onStreamStopped: ((Error?) -> Void)?

    var isRunning: Bool { stream != nil }

    func start(
        target: RecordingTarget,
        content: SCShareableContent,
        plan: RecordingAudioPlan,
        writer: MovieWriter
    ) async throws {
        stopping = false
        self.writer = writer
        let filter = try Self.makeFilter(target: target, content: content)
        let config = try Self.makeConfiguration(target: target, content: content, plan: plan)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if plan.capturesSystemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        }
        if plan.capturesMicrophone {
            if #available(macOS 15.0, *) {
                try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: sampleQueue)
            } else {
                let microphone = MicrophoneCapture()
                microphone.onSample = { [weak self] sample in
                    self?.writer?.appendMicrophone(sample)
                }
                try microphone.start()
                microphoneCapture = microphone
            }
        }
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        stopping = true
        microphoneCapture?.stop()
        microphoneCapture = nil
        if let stream {
            try? await stream.stopCapture()
        }
        stream = nil
        writer = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopping, let writer else { return }
        switch type {
        case .screen:
            writer.appendVideo(sampleBuffer)
        case .audio:
            writer.appendSystemAudio(sampleBuffer)
        default:
            if #available(macOS 15.0, *), type == .microphone {
                writer.appendMicrophone(sampleBuffer)
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamStopped?(error)
    }

    static func makeFilter(target: RecordingTarget, content: SCShareableContent) throws -> SCContentFilter {
        if let window = target.window {
            return SCContentFilter(desktopIndependentWindow: window)
        }
        guard let display = display(for: target.screen, in: content) else {
            throw RecordingFailure.message("所选显示器已断开，请重新选择录屏区域。")
        }
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        return SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
    }

    static func makeConfiguration(
        target: RecordingTarget,
        content: SCShareableContent,
        plan: RecordingAudioPlan
    ) throws -> SCStreamConfiguration {
        let scale = target.screen.backingScaleFactor
        let aligned = RecordingGeometry.alignedCapture(
            pointWidth: target.rect.width,
            pointHeight: target.rect.height,
            scale: scale
        )
        let config = SCStreamConfiguration()
        config.width = aligned.pixels.width
        config.height = aligned.pixels.height
        config.showsCursor = true
        let rawWidth = max(1, Int((target.rect.width * scale).rounded(.towardZero)))
        let rawHeight = max(1, Int((target.rect.height * scale).rounded(.towardZero)))
        config.scalesToFit = max(rawWidth, rawHeight) > RecordingGeometry.h264MaximumSide
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 8
        config.capturesAudio = plan.capturesSystemAudio
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true
        if plan.capturesMicrophone, #available(macOS 15.0, *) {
            config.captureMicrophone = true
            if let deviceID = AVCaptureDevice.default(for: .audio)?.uniqueID {
                config.microphoneCaptureDeviceID = deviceID
            }
        }
        if target.window != nil {
            config.ignoreShadowsSingleWindow = true
            config.shouldBeOpaque = false
        } else {
            guard let display = display(for: target.screen, in: content) else {
                throw RecordingFailure.message("所选显示器已断开，请重新选择录屏区域。")
            }
            let primaryHeight = NSScreen.screens.first?.frame.height ?? target.screen.frame.height
            var quartzRect = CGRect(
                x: target.rect.minX,
                y: primaryHeight - target.rect.maxY,
                width: aligned.pointWidth,
                height: aligned.pointHeight
            )
            // Keep the cropped origin; shrink width/height so the leftover odd pixel is dropped.
            quartzRect.size = CGSize(width: aligned.pointWidth, height: aligned.pointHeight)
            config.sourceRect = quartzRect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            config.shouldBeOpaque = true
        }
        return config
    }

    static func display(for screen: NSScreen, in content: SCShareableContent) -> SCDisplay? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        return content.displays.first(where: { $0.displayID == number.uint32Value })
    }

    static func orderedWindows(_ windows: [SCWindow]) -> [SCWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var order: [CGWindowID: Int] = [:]
        for (index, item) in list.enumerated() {
            if let number = item[kCGWindowNumber as String] as? NSNumber { order[number.uint32Value] = index }
        }
        return windows.filter {
            $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier &&
            $0.windowLayer == 0 && $0.frame.width >= 40 && $0.frame.height >= 40 && $0.isOnScreen
        }.sorted { order[$0.windowID, default: .max] < order[$1.windowID, default: .max] }
    }
}
