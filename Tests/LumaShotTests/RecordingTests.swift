import AVFoundation
import XCTest
@testable import LumaShot

final class RecordingTests: XCTestCase {
    @MainActor
    func testStateMachineRejectsDuplicateBeginAndCompletesAFullPass() {
        let session = RecordingSession()
        let first = session.begin(mode: .region)
        XCTAssertNotNil(first)
        XCTAssertNil(session.begin(mode: .window))
        XCTAssertEqual(session.phase, .preparing)

        XCTAssertTrue(session.markSelecting(id: first!))
        XCTAssertTrue(session.markConfiguring(id: first!))
        session.updateAudio(RecordingAudioOptions(capturesSystemAudio: false, capturesMicrophone: true))
        XCTAssertFalse(session.audio.capturesSystemAudio)
        XCTAssertTrue(session.audio.capturesMicrophone)
        XCTAssertTrue(session.markStarting(id: first!))
        XCTAssertTrue(session.markRecording(id: first!, at: Date(timeIntervalSince1970: 100)))
        XCTAssertEqual(session.elapsed(at: Date(timeIntervalSince1970: 112)), 12, accuracy: 0.001)
        XCTAssertTrue(session.markStopping(id: first!))
        XCTAssertTrue(session.markCompleted(id: first!, url: URL(fileURLWithPath: "/tmp/demo.mp4")))
        XCTAssertEqual(session.phase, .completed)
        XCTAssertFalse(session.isActive)
    }

    @MainActor
    func testCancelAndFailureReturnTheSessionToASafeIdleState() {
        let session = RecordingSession()
        let id = session.begin(mode: .fullscreen)!
        XCTAssertTrue(session.markConfiguring(id: id))
        XCTAssertTrue(session.cancel(id: id))
        XCTAssertEqual(session.phase, .idle)
        XCTAssertNil(session.sessionID)

        let next = session.begin(mode: .window)!
        XCTAssertTrue(session.fail(id: next, message: "磁盘写入失败"))
        XCTAssertEqual(session.phase, .failed)
        XCTAssertEqual(session.lastError, "磁盘写入失败")
        session.reset()
        XCTAssertEqual(session.phase, .idle)
        XCTAssertNotNil(session.begin(mode: .region))
    }

    @MainActor
    func testStopIsIgnoredBeforeRecordingStarts() {
        let session = RecordingSession()
        let id = session.begin(mode: .region)!
        XCTAssertFalse(session.markStopping(id: id))
        XCTAssertEqual(session.phase, .preparing)
        XCTAssertTrue(session.canCancel)
        XCTAssertFalse(session.canStop)
    }

    func testEvenAlignmentCropsOddPixelsAndKeepsAMinimumSide() {
        XCTAssertEqual(RecordingGeometry.evenAligned(width: 101, height: 51), RecordingPixelSize(width: 100, height: 50))
        XCTAssertEqual(RecordingGeometry.evenAligned(width: 1920, height: 1080), RecordingPixelSize(width: 1920, height: 1080))
        XCTAssertEqual(RecordingGeometry.evenAligned(width: 1, height: 1), RecordingPixelSize(width: 2, height: 2))

        let aligned = RecordingGeometry.alignedCapture(pointWidth: 101, pointHeight: 51, scale: 1)
        XCTAssertEqual(aligned.pixels, RecordingPixelSize(width: 100, height: 50))
        XCTAssertEqual(aligned.pointWidth, 100)
        XCTAssertEqual(aligned.pointHeight, 50)

        let retina = RecordingGeometry.alignedCapture(pointWidth: 100.5, pointHeight: 40, scale: 2)
        XCTAssertEqual(retina.pixels.width % 2, 0)
        XCTAssertEqual(retina.pixels.height % 2, 0)
        XCTAssertEqual(retina.pixels, RecordingPixelSize(width: 200, height: 80))
    }

    func testH264LimitDownscalesOversizedCapturesToEvenPixels() {
        let aligned = RecordingGeometry.alignedCapture(pointWidth: 5120, pointHeight: 2880, scale: 1)
        XCTAssertLessThanOrEqual(aligned.pixels.width, RecordingGeometry.h264MaximumSide)
        XCTAssertLessThanOrEqual(aligned.pixels.height, RecordingGeometry.h264MaximumSide)
        XCTAssertEqual(aligned.pixels.width % 2, 0)
        XCTAssertEqual(aligned.pixels.height % 2, 0)
    }

    func testMicrophoneDenialFallsBackWithoutBlockingVideo() {
        let requested = RecordingAudioOptions(capturesSystemAudio: true, capturesMicrophone: true)
        let denied = RecordingAudioPolicy.resolve(requested: requested, microphone: .denied, microphoneAvailable: true)
        XCTAssertTrue(denied.capturesSystemAudio)
        XCTAssertFalse(denied.capturesMicrophone)
        XCTAssertEqual(denied.microphoneNotice, RecordingAudioPolicy.deniedNotice)

        let missing = RecordingAudioPolicy.resolve(requested: requested, microphone: .authorized, microphoneAvailable: false)
        XCTAssertFalse(missing.capturesMicrophone)
        XCTAssertEqual(missing.microphoneNotice, RecordingAudioPolicy.unavailableNotice)

        let granted = RecordingAudioPolicy.resolve(requested: requested, microphone: .authorized, microphoneAvailable: true)
        XCTAssertTrue(granted.capturesMicrophone)
        XCTAssertNil(granted.microphoneNotice)

        let unused = RecordingAudioPolicy.resolve(
            requested: RecordingAudioOptions(capturesSystemAudio: true, capturesMicrophone: false),
            microphone: .denied,
            microphoneAvailable: true
        )
        XCTAssertFalse(unused.capturesMicrophone)
        XCTAssertNil(unused.microphoneNotice)
    }

    func testClockFormattingUsesMenuBarStyleDurations() {
        XCTAssertEqual(RecordingClock.format(0), "00:00")
        XCTAssertEqual(RecordingClock.format(12.9), "00:12")
        XCTAssertEqual(RecordingClock.format(61), "01:01")
        XCTAssertEqual(RecordingClock.format(3661), "1:01:01")
    }

    func testPartialFilesAreRecognizedAndRemovedWithoutTouchingFinishedMovies() throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let partial = RecordingOutput.makePartialURL(in: directory)
        let finished = directory.appendingPathComponent("拾光录屏 2026-12-21 19.40.00.mp4")
        try Data("partial".utf8).write(to: partial)
        try Data("final".utf8).write(to: finished)

        XCTAssertTrue(RecordingOutput.isPartialFile(partial))
        XCTAssertFalse(RecordingOutput.isPartialFile(finished))
        RecordingOutput.removePartialFiles(in: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: finished.path))
    }

    func testSyntheticMovieIsPlayableAndKeepsEvenDimensions() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("synthetic.mp4")
        try await MovieWriter.writeSyntheticMovie(to: url, width: 64, height: 48, frames: 12, fps: 12)

        let report = try await RecordingAssetInspector.inspect(url: url)
        XCTAssertTrue(report.hasVideoTrack)
        XCTAssertTrue(report.isPlayable)
        XCTAssertEqual(report.width, 64)
        XCTAssertEqual(report.height, 48)
        XCTAssertGreaterThan(report.duration, 0.8)
        XCTAssertEqual(report.audioTrackCount, 0)
    }

    func testWriterRejectsOddDimensionsAndCleansCancelledOutput() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let odd = directory.appendingPathComponent("odd.mp4")
        XCTAssertThrowsError(
            try MovieWriter(
                outputURL: odd,
                configuration: .init(width: 63, height: 48, includeSystemAudio: false, includeMicrophone: false)
            )
        )

        let cancelled = directory.appendingPathComponent("cancel.mp4")
        let writer = try MovieWriter(
            outputURL: cancelled,
            configuration: .init(width: 64, height: 48, includeSystemAudio: false, includeMicrophone: false)
        )
        let buffer = try MovieWriter.makePixelBuffer(width: 64, height: 48, shade: 40)
        writer.appendPixelBuffer(buffer, at: .zero)
        writer.cancel()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))
    }

    func testFinishingWithoutFramesFailsAndRemovesTheBrokenFile() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("empty.mp4")
        let writer = try MovieWriter(
            outputURL: url,
            configuration: .init(width: 64, height: 48, includeSystemAudio: false, includeMicrophone: false)
        )
        do {
            try await writer.finish()
            XCTFail(" finishing an empty recording should fail")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }

    func testWriterReportsFailureWhenTheDestinationCannotBeCreated() {
        let blocked = URL(fileURLWithPath: "/dev/null/lumashot-recording.mp4")
        XCTAssertThrowsError(
            try MovieWriter(
                outputURL: blocked,
                configuration: .init(width: 64, height: 48, includeSystemAudio: false, includeMicrophone: false)
            )
        )
    }

    private func makeTemporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("LumaShotRecordingTests-\(UUID().uuidString)", isDirectory: true)
    }
}
