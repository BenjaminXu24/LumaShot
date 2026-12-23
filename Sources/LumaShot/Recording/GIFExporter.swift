import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct GIFExportOptions: Equatable, Sendable {
    var framesPerSecond: Double = 12
    var maximumSide: Int = 960
    var loopCount: Int = 0

    static let `default` = GIFExportOptions()
}

struct GIFExportResult: Equatable, Sendable {
    var url: URL
    var frameCount: Int
    var width: Int
    var height: Int
    var fileSize: Int
}

struct GIFInspection: Equatable, Sendable {
    var header: String
    var frameCount: Int
    var width: Int
    var height: Int
    var fileSize: Int
}

enum GIFExportError: LocalizedError, Equatable {
    case missingFile
    case invalidPath
    case unreadableVideo
    case emptyVideo
    case cancelled
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .missingFile: return "找不到要转换的录屏文件。"
        case .invalidPath: return "GIF 保存路径无效。"
        case .unreadableVideo: return "无法读取这段录屏。"
        case .emptyVideo: return "这段录屏没有可用画面。"
        case .cancelled: return "已取消 GIF 导出。"
        case .writeFailed: return "GIF 写入失败。"
        }
    }
}

final class GIFExportCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

enum GIFOutput {
    static let partialPrefix = ".partial-gif-"

    static func destination(for movie: URL) -> URL {
        movie.deletingPathExtension().appendingPathExtension("gif")
    }

    static func uniqueDestination(for movie: URL, fileManager: FileManager = .default) -> URL {
        let preferred = destination(for: movie)
        if !fileManager.fileExists(atPath: preferred.path) { return preferred }
        let stem = preferred.deletingPathExtension().lastPathComponent
        let directory = preferred.deletingLastPathComponent()
        var index = 2
        while true {
            let candidate = directory.appendingPathComponent("\(stem) \(index).gif")
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }

    static func makePartialURL(in directory: URL, id: UUID = UUID()) -> URL {
        directory.appendingPathComponent("\(partialPrefix)\(id.uuidString).gif")
    }

    static func isPartialFile(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix(partialPrefix) && url.pathExtension.lowercased() == "gif"
    }

    static func removePartialFiles(in directory: URL, fileManager: FileManager = .default) {
        guard let items = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for item in items where isPartialFile(item) {
            try? fileManager.removeItem(at: item)
        }
    }
}

enum GIFInspector {
    static func inspect(url: URL) throws -> GIFInspection {
        guard FileManager.default.fileExists(atPath: url.path) else { throw GIFExportError.missingFile }
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard data.count >= 6 else { throw GIFExportError.unreadableVideo }
        let header = String(bytes: data.prefix(6), encoding: .ascii) ?? ""
        guard header == "GIF87a" || header == "GIF89a" else { throw GIFExportError.unreadableVideo }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw GIFExportError.unreadableVideo }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0, let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw GIFExportError.emptyVideo
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attributes[.size] as? NSNumber)?.intValue ?? data.count
        return GIFInspection(
            header: header,
            frameCount: frameCount,
            width: image.width,
            height: image.height,
            fileSize: fileSize
        )
    }
}

enum GIFExporter {
    static func scaledSize(width: Int, height: Int, maximumSide: Int) -> (width: Int, height: Int) {
        let safeWidth = max(1, width)
        let safeHeight = max(1, height)
        let longest = max(safeWidth, safeHeight)
        guard maximumSide > 0, longest > maximumSide else { return (safeWidth, safeHeight) }
        let scale = Double(maximumSide) / Double(longest)
        return (
            max(1, Int((Double(safeWidth) * scale).rounded())),
            max(1, Int((Double(safeHeight) * scale).rounded()))
        )
    }

    static func frameTimes(duration: Double, framesPerSecond: Double) -> [Double] {
        let fps = max(1, framesPerSecond)
        guard duration > 0 else { return [] }
        var times: [Double] = []
        var time = 0.0
        let step = 1.0 / fps
        while time < duration - 0.000_1 {
            times.append(time)
            time += step
        }
        if times.isEmpty { times = [0] }
        if times.count == 1, duration > step * 0.5 {
            times.append(max(0, duration - 0.001))
        }
        return times
    }

    static func export(
        from source: URL,
        to destination: URL,
        options: GIFExportOptions = .default,
        cancellation: GIFExportCancellation? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> GIFExportResult {
        try Task.checkCancellation()
        if cancellation?.isCancelled == true { throw GIFExportError.cancelled }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw GIFExportError.missingFile
        }
        let destinationDirectory = destination.deletingLastPathComponent()
        var destinationIsDirectory: ObjCBool = false
        if destination.path.isEmpty || destination.lastPathComponent.isEmpty {
            throw GIFExportError.invalidPath
        }
        if FileManager.default.fileExists(atPath: destinationDirectory.path, isDirectory: &destinationIsDirectory),
           !destinationIsDirectory.boolValue {
            throw GIFExportError.invalidPath
        }

        let asset = AVURLAsset(url: source)
        let playable: Bool
        let duration: CMTime
        let tracks: [AVAssetTrack]
        do {
            playable = try await asset.load(.isPlayable)
            duration = try await asset.load(.duration)
            tracks = try await asset.loadTracks(withMediaType: .video)
        } catch {
            throw GIFExportError.unreadableVideo
        }
        guard playable, let track = tracks.first else { throw GIFExportError.unreadableVideo }
        let seconds = duration.seconds
        guard seconds.isFinite, seconds > 0 else { throw GIFExportError.emptyVideo }

        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let transformed = naturalSize.applying(transform)
        let sourceWidth = max(1, Int(abs(transformed.width).rounded()))
        let sourceHeight = max(1, Int(abs(transformed.height).rounded()))
        let outputSize = scaledSize(width: sourceWidth, height: sourceHeight, maximumSide: options.maximumSide)
        let times = frameTimes(duration: seconds, framesPerSecond: options.framesPerSecond)
        guard times.count >= 1 else { throw GIFExportError.emptyVideo }

        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        GIFOutput.removePartialFiles(in: destinationDirectory)
        let partial = GIFOutput.makePartialURL(in: destinationDirectory)
        if FileManager.default.fileExists(atPath: partial.path) {
            try FileManager.default.removeItem(at: partial)
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: outputSize.width, height: outputSize.height)
        let tolerance = CMTime(seconds: 0.5 / max(1, options.framesPerSecond), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        guard let imageDestination = CGImageDestinationCreateWithURL(
            partial as CFURL,
            UTType.gif.identifier as CFString,
            times.count,
            nil
        ) else {
            throw GIFExportError.writeFailed
        }

        let gifProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: options.loopCount
            ]
        ]
        CGImageDestinationSetProperties(imageDestination, gifProperties as CFDictionary)
        let delay = 1.0 / max(1, options.framesPerSecond)
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay,
                kCGImagePropertyGIFUnclampedDelayTime: delay
            ]
        ]

        do {
            for (index, secondsAtFrame) in times.enumerated() {
                try Task.checkCancellation()
                if cancellation?.isCancelled == true {
                    generator.cancelAllCGImageGeneration()
                    throw GIFExportError.cancelled
                }
                let time = CMTime(seconds: secondsAtFrame, preferredTimescale: 600)
                let image = try await generator.image(at: time).image
                CGImageDestinationAddImage(imageDestination, image, frameProperties as CFDictionary)
                progress?(Double(index + 1) / Double(times.count))
            }
            if cancellation?.isCancelled == true { throw GIFExportError.cancelled }
            guard CGImageDestinationFinalize(imageDestination) else { throw GIFExportError.writeFailed }
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: partial, to: destination)
        } catch {
            generator.cancelAllCGImageGeneration()
            try? FileManager.default.removeItem(at: partial)
            GIFOutput.removePartialFiles(in: destinationDirectory)
            if error is CancellationError { throw GIFExportError.cancelled }
            throw error
        }

        let inspection = try GIFInspector.inspect(url: destination)
        return GIFExportResult(
            url: destination,
            frameCount: inspection.frameCount,
            width: inspection.width,
            height: inspection.height,
            fileSize: inspection.fileSize
        )
    }
}
