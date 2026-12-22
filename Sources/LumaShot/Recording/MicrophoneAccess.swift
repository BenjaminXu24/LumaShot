import AVFoundation
import Foundation

enum MicrophoneAccess {
    static var authorization: MicrophoneAuthorization {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    static var hasCaptureDevice: Bool {
        AVCaptureDevice.default(for: .audio) != nil
    }

    static func requestIfNeeded() async -> MicrophoneAuthorization {
        let current = authorization
        guard current == .notDetermined else { return current }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        return granted ? .authorized : .denied
    }
}

/// macOS 14 fallback. ScreenCaptureKit microphone capture is used on macOS 15+.
final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    var onSample: ((CMSampleBuffer) -> Void)?
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.lumashot.microphone")
    private var started = false

    func start() throws {
        guard !started else { return }
        guard let device = AVCaptureDevice.default(for: .audio) else {
            throw RecordingFailure.message(RecordingAudioPolicy.unavailableNotice)
        }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        session.inputs.forEach { session.removeInput($0) }
        session.outputs.forEach { session.removeOutput($0) }
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw RecordingFailure.message("无法打开麦克风。")
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
        started = true
    }

    func stop() {
        guard started else { return }
        session.stopRunning()
        started = false
        onSample = nil
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        onSample?(sampleBuffer)
    }
}
