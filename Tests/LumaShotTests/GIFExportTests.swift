import AVFoundation
import XCTest
@testable import LumaShot

final class GIFExportTests: XCTestCase {
    func testScaledSizeCapsTheLongestSideAndKeepsAspect() {
        XCTAssertEqual(GIFExporter.scaledSize(width: 1920, height: 1080, maximumSide: 960).width, 960)
        XCTAssertEqual(GIFExporter.scaledSize(width: 1920, height: 1080, maximumSide: 960).height, 540)
        XCTAssertEqual(GIFExporter.scaledSize(width: 640, height: 480, maximumSide: 960).width, 640)
        XCTAssertEqual(GIFExporter.scaledSize(width: 640, height: 480, maximumSide: 960).height, 480)
    }

    func testFrameTimesUseTwelveFPSAndAlwaysCoverAShortClipWithMoreThanOneFrame() {
        let times = GIFExporter.frameTimes(duration: 1.0, framesPerSecond: 12)
        XCTAssertGreaterThan(times.count, 1)
        XCTAssertEqual(times.first, 0)
        XCTAssertEqual(GIFExporter.frameTimes(duration: 0, framesPerSecond: 12), [])
    }

    func testExportWritesAReadableAnimatedGIFAndLeavesTheSourceMovieIntact() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("clip.mp4")
        try await MovieWriter.writeSyntheticMovie(to: movie, width: 320, height: 180, frames: 18, fps: 12)
        let movieSize = try fileSize(movie)
        let gif = directory.appendingPathComponent("clip.gif")

        let progress = ProgressRecorder()
        let result = try await GIFExporter.export(from: movie, to: gif) { value in
            progress.append(value)
        }
        let inspection = try GIFInspector.inspect(url: gif)

        XCTAssertTrue(inspection.header == "GIF87a" || inspection.header == "GIF89a")
        XCTAssertGreaterThan(inspection.frameCount, 1)
        XCTAssertEqual(inspection.width, 320)
        XCTAssertEqual(inspection.height, 180)
        XCTAssertGreaterThan(inspection.fileSize, 32)
        XCTAssertEqual(result.frameCount, inspection.frameCount)
        XCTAssertEqual(progress.last, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertEqual(try fileSize(movie), movieSize)
        XCTAssertFalse(try leftoverPartialGIFs(in: directory))
    }

    func testExportDownscalesWhenTheMovieExceedsTheMaximumSide() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("wide.mp4")
        try await MovieWriter.writeSyntheticMovie(to: movie, width: 1280, height: 720, frames: 12, fps: 12)
        let gif = directory.appendingPathComponent("wide.gif")
        let result = try await GIFExporter.export(
            from: movie,
            to: gif,
            options: GIFExportOptions(framesPerSecond: 12, maximumSide: 960, loopCount: 0)
        )
        XCTAssertEqual(result.width, 960)
        XCTAssertEqual(result.height, 540)
        XCTAssertGreaterThan(result.frameCount, 1)
    }

    func testMissingAndUnreadableSourcesFailWithoutCreatingAGIF() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let missing = directory.appendingPathComponent("missing.mp4")
        let gif = directory.appendingPathComponent("missing.gif")
        do {
            _ = try await GIFExporter.export(from: missing, to: gif)
            XCTFail("missing movies should fail")
        } catch GIFExportError.missingFile {
            XCTAssertFalse(FileManager.default.fileExists(atPath: gif.path))
        }

        let junk = directory.appendingPathComponent("junk.mp4")
        try Data("not a movie".utf8).write(to: junk)
        do {
            _ = try await GIFExporter.export(from: junk, to: directory.appendingPathComponent("junk.gif"))
            XCTFail("unreadable movies should fail")
        } catch GIFExportError.unreadableVideo {
            XCTAssertTrue(FileManager.default.fileExists(atPath: junk.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("junk.gif").path))
        } catch GIFExportError.emptyVideo {
            XCTAssertTrue(FileManager.default.fileExists(atPath: junk.path))
        }
    }

    func testCancellationRemovesTemporaryGIFAndKeepsTheOriginalMovie() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("cancel.mp4")
        try await MovieWriter.writeSyntheticMovie(to: movie, width: 480, height: 270, frames: 36, fps: 12)
        let gif = directory.appendingPathComponent("cancel.gif")
        let cancellation = GIFExportCancellation()
        cancellation.cancel()

        do {
            _ = try await GIFExporter.export(from: movie, to: gif, cancellation: cancellation)
            XCTFail("pre-cancelled export should stop")
        } catch GIFExportError.cancelled {
            XCTAssertFalse(FileManager.default.fileExists(atPath: gif.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
            XCTAssertFalse(try leftoverPartialGIFs(in: directory))
        }

        let live = GIFExportCancellation()
        let task = Task {
            try await GIFExporter.export(from: movie, to: gif, cancellation: live) { value in
                if value > 0 { live.cancel() }
            }
        }
        do {
            _ = try await task.value
        } catch GIFExportError.cancelled {
            // Expected when the first progress callback cancels the rest of the frames.
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertFalse(try leftoverPartialGIFs(in: directory))
        if FileManager.default.fileExists(atPath: gif.path) {
            // A race can finish the short clip before cancel lands; the movie must still be intact.
            XCTAssertGreaterThan(try GIFInspector.inspect(url: gif).frameCount, 1)
        }
    }

    func testInvalidDestinationPathFailsCleanly() async throws {
        let directory = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("clip.mp4")
        try await MovieWriter.writeSyntheticMovie(to: movie, width: 64, height: 48, frames: 8, fps: 12)
        let blocked = URL(fileURLWithPath: "/dev/null/lumashot.gif")
        do {
            _ = try await GIFExporter.export(from: movie, to: blocked)
            XCTFail("invalid destination should fail")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
        }
    }

    private func leftoverPartialGIFs(in directory: URL) throws -> Bool {
        let items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return items.contains(where: GIFOutput.isPartialFile)
    }

    private func fileSize(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }

    private func makeTemporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("LumaShotGIFTests-\(UUID().uuidString)", isDirectory: true)
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []

    var last: Double? {
        lock.lock()
        defer { lock.unlock() }
        return values.last
    }

    func append(_ value: Double) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }
}
