import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Writes H.264 MP4 files and always finishes the container so the moov atom is present.
final class MovieWriter: @unchecked Sendable {
    struct Configuration: Equatable {
        var width: Int
        var height: Int
        var includeSystemAudio: Bool
        var includeMicrophone: Bool
        var frameRate: Int = 30
    }

    private let queue = DispatchQueue(label: "com.lumashot.movie-writer")
    let outputURL: URL
    private let configuration: Configuration
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var systemAudioInput: AVAssetWriterInput?
    private var microphoneInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var sessionStarted = false
    private var finished = false
    private var videoFrames = 0
    private var startTime: CMTime?

    init(outputURL: URL, configuration: Configuration) throws {
        let aligned = RecordingGeometry.evenAligned(width: configuration.width, height: configuration.height)
        guard aligned.width == configuration.width, aligned.height == configuration.height else {
            throw RecordingFailure.message("录屏尺寸必须是偶数像素，当前为 \(configuration.width) × \(configuration.height)。")
        }
        self.outputURL = outputURL
        self.configuration = configuration
        try queue.sync { try prepareWriter() }
    }

    var framesWritten: Int { queue.sync { videoFrames } }

    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        queue.sync { appendVideoLocked(sampleBuffer) }
    }

    func appendSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        queue.sync { appendAudioLocked(sampleBuffer, input: systemAudioInput) }
    }

    func appendMicrophone(_ sampleBuffer: CMSampleBuffer) {
        queue.sync { appendAudioLocked(sampleBuffer, input: microphoneInput) }
    }

    func appendPixelBuffer(_ pixelBuffer: CVPixelBuffer, at time: CMTime) {
        queue.sync { appendPixelBufferLocked(pixelBuffer, at: time) }
    }

    func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    let writer = try self.prepareFinishLocked()
                    writer.finishWriting {
                        self.queue.async {
                            do {
                                try self.completeFinishLocked(writer)
                                continuation.resume()
                            } catch {
                                continuation.resume(throwing: error)
                            }
                        }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func cancel() {
        queue.sync {
            finished = true
            writer?.cancelWriting()
            writer = nil
            videoInput = nil
            systemAudioInput = nil
            microphoneInput = nil
            adaptor = nil
            try? FileManager.default.removeItem(at: outputURL)
        }
    }

    /// Builds a tiny playable MP4 without ScreenCaptureKit, used by tests and encoder checks.
    static func writeSyntheticMovie(
        to url: URL,
        width: Int,
        height: Int,
        frames: Int = 12,
        fps: Int = 12,
        includeAudio: Bool = false
    ) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let writer = try MovieWriter(
            outputURL: url,
            configuration: Configuration(
                width: width,
                height: height,
                includeSystemAudio: includeAudio,
                includeMicrophone: false,
                frameRate: fps
            )
        )
        for index in 0..<frames {
            let buffer = try makePixelBuffer(width: width, height: height, shade: UInt8((index * 18) % 255))
            let time = CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps))
            writer.appendPixelBuffer(buffer, at: time)
        }
        try await writer.finish()
    }

    private func prepareWriter() throws {
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: configuration.width,
            AVVideoHeightKey: configuration.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(1_500_000, configuration.width * configuration.height * 4),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: configuration.frameRate,
                AVVideoMaxKeyFrameIntervalKey: configuration.frameRate
            ]
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else {
            throw RecordingFailure.message("无法创建视频写入通道。")
        }
        writer.add(videoInput)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: configuration.width,
                kCVPixelBufferHeightKey as String: configuration.height
            ]
        )

        var systemAudioInput: AVAssetWriterInput?
        var microphoneInput: AVAssetWriterInput?
        if configuration.includeSystemAudio {
            systemAudioInput = try makeAudioInput(writer: writer)
        }
        if configuration.includeMicrophone {
            microphoneInput = try makeAudioInput(writer: writer)
        }

        self.writer = writer
        self.videoInput = videoInput
        self.systemAudioInput = systemAudioInput
        self.microphoneInput = microphoneInput
        self.adaptor = adaptor
    }

    private func makeAudioInput(writer: AVAssetWriter) throws -> AVAssetWriterInput {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 160_000
        ]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            throw RecordingFailure.message("无法创建音频写入通道。")
        }
        writer.add(input)
        return input
    }

    private func startSessionIfNeeded(at time: CMTime) throws {
        guard let writer, !sessionStarted else { return }
        guard writer.startWriting() else {
            throw writer.error ?? RecordingFailure.message("无法开始写入录屏文件。")
        }
        writer.startSession(atSourceTime: time)
        sessionStarted = true
        startTime = time
    }

    private func appendVideoLocked(_ sampleBuffer: CMSampleBuffer) {
        guard !finished, CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        appendPixelBufferLocked(imageBuffer, at: time)
    }

    private func appendPixelBufferLocked(_ pixelBuffer: CVPixelBuffer, at time: CMTime) {
        guard !finished, let writer, let videoInput, let adaptor else { return }
        do {
            try startSessionIfNeeded(at: time)
        } catch {
            return
        }
        guard writer.status == .writing else { return }
        var attempts = 0
        while !videoInput.isReadyForMoreMediaData && attempts < 40 {
            Thread.sleep(forTimeInterval: 0.005)
            attempts += 1
        }
        guard videoInput.isReadyForMoreMediaData else { return }
        if adaptor.append(pixelBuffer, withPresentationTime: time) {
            videoFrames += 1
        }
    }

    private func appendAudioLocked(_ sampleBuffer: CMSampleBuffer, input: AVAssetWriterInput?) {
        guard !finished, sessionStarted, let writer, writer.status == .writing, let input else { return }
        guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard input.isReadyForMoreMediaData else { return }
        if let startTime {
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if pts < startTime { return }
        }
        _ = input.append(sampleBuffer)
    }

    private func prepareFinishLocked() throws -> AVAssetWriter {
        guard !finished else {
            throw RecordingFailure.message("录屏写入器已经结束。")
        }
        finished = true
        guard let writer, let videoInput else {
            throw RecordingFailure.message("录屏写入器尚未准备好。")
        }
        if !sessionStarted || videoFrames == 0 {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            throw RecordingFailure.message("录制时间过短，没有写入有效画面。")
        }
        videoInput.markAsFinished()
        systemAudioInput?.markAsFinished()
        microphoneInput?.markAsFinished()
        return writer
    }

    private func completeFinishLocked(_ writer: AVAssetWriter) throws {
        self.writer = nil
        self.videoInput = nil
        self.systemAudioInput = nil
        self.microphoneInput = nil
        self.adaptor = nil
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: outputURL)
            throw writer.error ?? RecordingFailure.message("录屏文件未能完整写入。")
        }
        guard FileManager.default.fileExists(atPath: outputURL.path) else {
            throw RecordingFailure.message("录屏文件没有保存到磁盘。")
        }
    }

    static func makePixelBuffer(width: Int, height: Int, shade: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true
            ] as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw RecordingFailure.message("无法创建测试画面。")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, Int32(shade), CVPixelBufferGetBytesPerRow(buffer) * height)
        }
        return buffer
    }
}

enum RecordingAssetInspector {
    struct Report: Equatable {
        var hasVideoTrack: Bool
        var width: Int
        var height: Int
        var duration: Double
        var audioTrackCount: Int
        var isPlayable: Bool
    }

    static func inspect(url: URL) async throws -> Report {
        let asset = AVURLAsset(url: url)
        let playable = try await asset.load(.isPlayable)
        let duration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let video = videoTracks.first else {
            return Report(hasVideoTrack: false, width: 0, height: 0, duration: duration.seconds, audioTrackCount: audioTracks.count, isPlayable: playable)
        }
        let size = try await video.load(.naturalSize)
        return Report(
            hasVideoTrack: true,
            width: Int(size.width.rounded()),
            height: Int(size.height.rounded()),
            duration: duration.seconds,
            audioTrackCount: audioTracks.count,
            isPlayable: playable
        )
    }
}
