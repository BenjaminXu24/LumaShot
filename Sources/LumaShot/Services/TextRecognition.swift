import Combine
import CoreGraphics
import CryptoKit
import Vision

/// Caps Vision's working bitmap so Retina and 5K screenshots stay interactive.
/// Boxes stay normalized, so a uniform scale does not move overlay coordinates.
enum OCRImagePrep {
    /// About 3.7 MP keeps 3K near a 2400 px long side and 5K near 2560 px.
    /// Measured Chinese/English UI text stayed readable at those sizes; 1600 px dropped small glyphs.
    static let maxPixelCount = 3_700_000
    static let maxLongSide = 2560

    static func scale(width: Int, height: Int) -> CGFloat {
        guard width > 0, height > 0 else { return 1 }
        var factor: CGFloat = 1
        let pixels = width * height
        if pixels > maxPixelCount {
            factor = min(factor, sqrt(CGFloat(maxPixelCount) / CGFloat(pixels)))
        }
        let longest = max(width, height)
        if longest > maxLongSide {
            factor = min(factor, CGFloat(maxLongSide) / CGFloat(longest))
        }
        return factor
    }

    static func imageForVision(_ image: CGImage) -> CGImage {
        let factor = scale(width: image.width, height: image.height)
        guard factor < 0.999, image.width > 0, image.height > 0 else { return image }
        let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
        let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}

/// Vision sometimes returns no lines for a large canvas whose text sits in one corner,
/// even though a crop of that same text reads cleanly. Tiles recover those screenshots.
enum OCRTileFallback {
    static let minimumLongSide = 1600
    static let tileLength = 1400
    static let overlap = 96

    static func shouldRetry(lines: [TextRecognition.RecognizedLine], image: CGImage) -> Bool {
        lines.isEmpty && max(image.width, image.height) >= minimumLongSide
    }

    /// A downscaled full-frame pass can return lines with small-glyph mistakes.
    /// Sparse screenshots are re-read from the original pixels around the detected text.
    static func shouldRefine(
        lines: [TextRecognition.RecognizedLine],
        original: CGImage,
        prepared: CGImage
    ) -> Bool {
        guard !lines.isEmpty, lines.count <= 8 else { return false }
        guard prepared.width != original.width || prepared.height != original.height else { return false }
        return max(original.width, original.height) >= minimumLongSide
    }

    /// Tile rectangles use top-left pixel coordinates, matching `CGImage.cropping(to:)`.
    static func tiles(width: Int, height: Int) -> [CGRect] {
        guard width > 0, height > 0 else { return [] }
        let step = max(1, tileLength - overlap)
        var rects: [CGRect] = []
        var y = 0
        while y < height {
            let tileHeight = min(tileLength, height - y)
            var x = 0
            while x < width {
                let tileWidth = min(tileLength, width - x)
                rects.append(CGRect(x: x, y: y, width: tileWidth, height: tileHeight))
                if x + tileWidth >= width { break }
                x += step
            }
            if y + tileHeight >= height { break }
            y += step
        }
        return rects
    }

    /// Converts a tile-local Vision box (normalized, bottom-left) into the full image's Vision box.
    static func map(visionBox box: CGRect, tile: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect {
        let imageW = CGFloat(max(imageWidth, 1))
        let imageH = CGFloat(max(imageHeight, 1))
        let pixelX = tile.minX + box.minX * tile.width
        let pixelWidth = box.width * tile.width
        let pixelHeight = box.height * tile.height
        let pixelTop = tile.minY + (1 - box.maxY) * tile.height
        let visionY = (imageH - (pixelTop + pixelHeight)) / imageH
        return CGRect(
            x: pixelX / imageW,
            y: visionY,
            width: pixelWidth / imageW,
            height: pixelHeight / imageH
        )
    }

    static func merge(_ lines: [TextRecognition.RecognizedLine]) -> [TextRecognition.RecognizedLine] {
        let ranked = lines.sorted {
            ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height)
        }
        var kept: [TextRecognition.RecognizedLine] = []
        for line in ranked {
            let duplicate = kept.contains { existing in
                intersectionOverUnion(existing.boundingBox, line.boundingBox) > 0.45
                    && textsMatch(existing.text, line.text)
            }
            if !duplicate { kept.append(line) }
        }
        return kept
    }

    private static func textsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty || right.isEmpty { return false }
        return left == right || left.contains(right) || right.contains(left)
    }

    private static func intersectionOverUnion(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else { return 0 }
        let union = lhs.width * lhs.height + rhs.width * rhs.height - intersection.width * intersection.height
        guard union > 0 else { return 0 }
        return (intersection.width * intersection.height) / union
    }
}

/// On-device text recognition. Images are passed to Vision as `CGImage` values and are never uploaded.
enum TextRecognition {
    static let preferredLanguageIdentifiers = ["zh-Hans", "en-US"]

    struct Settings: Equatable {
        var languages: [String]
        var usesLanguageCorrection: Bool
        var automaticallyDetectsLanguage: Bool
    }

    struct Outcome: Equatable {
        var text: String
        var pixelWidth: Int
        var pixelHeight: Int
        var isQuick = false
    }

    /// A recognized string plus its normalized bounding box. Vision's origin is the bottom-left.
    struct RecognizedLine: Equatable, Sendable {
        var text: String
        var boundingBox: CGRect
    }

    static func settings(supportedLanguages: [String]) -> Settings {
        Settings(
            languages: preferredLanguages(supported: supportedLanguages),
            usesLanguageCorrection: true,
            automaticallyDetectsLanguage: false
        )
    }

    /// Keeps Simplified Chinese and English when the system offers them, in that preference order.
    static func preferredLanguages(supported: [String]) -> [String] {
        if supported.isEmpty { return preferredLanguageIdentifiers }
        var chosen: [String] = []
        for identifier in preferredLanguageIdentifiers {
            if let match = supported.first(where: { $0.caseInsensitiveCompare(identifier) == .orderedSame }) {
                chosen.append(match)
            }
        }
        if chosen.isEmpty, let english = supported.first(where: { $0.lowercased().hasPrefix("en") }) {
            chosen.append(english)
        }
        if chosen.isEmpty, let fallback = supported.first {
            chosen.append(fallback)
        }
        return chosen
    }

    static func transcript(_ lines: [RecognizedLine]) -> String {
        ScreenshotTranslationGrouping.clusterRows(lines).flatMap { row in
            row.sorted { lhs, rhs in
                if lhs.boundingBox.minX != rhs.boundingBox.minX { return lhs.boundingBox.minX < rhs.boundingBox.minX }
                return lhs.text < rhs.text
            }
        }.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func lines(observations: [VNRecognizedTextObservation]) -> [RecognizedLine] {
        observations.compactMap { observation -> RecognizedLine? in
            guard let text = observation.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            return RecognizedLine(text: text, boundingBox: observation.boundingBox)
        }
    }

    static func transcript(observations: [VNRecognizedTextObservation]) -> String {
        transcript(lines(observations: observations))
    }

    static func scopeDescription(kind: String, image: CGImage, region: CGRect?) -> String {
        if let region {
            guard let area = ImageCrop.pixelRect(region, imageWidth: image.width, imageHeight: image.height) else {
                return kind
            }
            return "\(kind) · \(Int(area.width)) × \(Int(area.height))"
        }
        return "\(kind) · \(image.width) × \(image.height)"
    }

    static func recognize(image: CGImage, region: CGRect?, recognizer: TextRecognizing) async throws -> Outcome {
        let target = try imageForRecognition(image, region: region)
        let reading = try await recognizer.read(target)
        return Outcome(text: reading.text, pixelWidth: target.width, pixelHeight: target.height, isQuick: reading.isQuick)
    }

    static func perform(image: CGImage, region: CGRect?, kind: String, recognizer: TextRecognizing) async -> OCRPhase {
        await result(image: image, region: region, kind: kind, recognizer: recognizer).phase
    }

    static func result(
        image: CGImage, region: CGRect?, kind: String, recognizer: TextRecognizing
    ) async -> (phase: OCRPhase, isQuick: Bool) {
        let scope = scopeDescription(kind: kind, image: image, region: region)
        do {
            let outcome = try await recognize(image: image, region: region, recognizer: recognizer)
            let size = "\(kind) · \(outcome.pixelWidth) × \(outcome.pixelHeight)"
            return (.result(text: outcome.text, scope: size), outcome.isQuick)
        } catch TextRecognitionError.regionTooSmall {
            return (.failed(message: "选区太小或超出图片范围，请重新框选。", scope: scope), false)
        } catch {
            return (.failed(message: "识别失败，请重试。", scope: scope), false)
        }
    }

    private static func imageForRecognition(_ image: CGImage, region: CGRect?) throws -> CGImage {
        guard image.width > 0, image.height > 0 else { throw TextRecognitionError.regionTooSmall }
        guard let region else { return image }
        guard let cropped = ImageCrop.cgImage(image, topLeftRect: region) else {
            throw TextRecognitionError.regionTooSmall
        }
        return cropped
    }
}

enum TextRecognitionError: Error, Equatable {
    case regionTooSmall
}

protocol TextRecognizing {
    func recognize(_ image: CGImage) async throws -> String
    func read(_ image: CGImage) async throws -> (text: String, isQuick: Bool)
}

extension TextRecognizing {
    func read(_ image: CGImage) async throws -> (text: String, isQuick: Bool) {
        (try await recognize(image), false)
    }
}

/// Crops in the same top-left pixel space as editor annotations.
/// `CGImage` row 0 is the first row of pixel data, which is the top of the bitmap.
enum ImageCrop {
    static func cgImage(_ image: CGImage, topLeftRect rect: CGRect) -> CGImage? {
        guard let area = pixelRect(rect, imageWidth: image.width, imageHeight: image.height) else { return nil }
        return image.cropping(to: area)
    }

    static func pixelRect(_ rect: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect? {
        guard imageWidth > 0, imageHeight > 0 else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        let area = rect.standardized.integral.intersection(bounds)
        guard area.width >= 1, area.height >= 1 else { return nil }
        return area
    }
}

/// Local Vision request. Uses the same line recognizer as screenshot translation so
/// 识别文字 and 截图翻译 can share one boxed OCR cache for an unchanged image.
struct VisionTextRecognizer: TextRecognizing {
    var systemOnly = false

    func recognize(_ image: CGImage) async throws -> String {
        try await read(image).text
    }

    func read(_ image: CGImage) async throws -> (text: String, isQuick: Bool) {
        let page = try await VisionLineRecognizer.screenshot().page(image, systemOnly: systemOnly)
        return (TextRecognition.transcript(page.lines), page.isQuick)
    }
}

protocol TextLineRecognizing {
    func recognizeLines(_ image: CGImage) async throws -> [TextRecognition.RecognizedLine]
}

/// Vision request that keeps normalized bounding boxes. Screenshot translation uses a
/// wider language list than plain OCR so Japanese, Korean, and European text stay readable.
struct VisionLineRecognizer: TextLineRecognizing {
    var languages: [String]
    var usesLanguageCorrection: Bool
    var automaticallyDetectsLanguage: Bool

    static let screenshotPreferredLanguages = [
        "zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR",
        "fr-FR", "de-DE", "es-ES", "it-IT", "pt-BR", "ru-RU"
    ]

    static func screenshot() -> VisionLineRecognizer {
        VisionLineRecognizer(
            languages: preferredScreenshotLanguages(supported: VisionLanguageSupport.accurate()),
            usesLanguageCorrection: true,
            automaticallyDetectsLanguage: true
        )
    }

    static func preferredScreenshotLanguages(supported: [String]) -> [String] {
        if supported.isEmpty { return screenshotPreferredLanguages }
        var chosen: [String] = []
        for identifier in screenshotPreferredLanguages {
            if let match = supported.first(where: { $0.caseInsensitiveCompare(identifier) == .orderedSame }) {
                chosen.append(match)
            } else if let prefix = supported.first(where: {
                $0.lowercased().hasPrefix(String(identifier.prefix(2)).lowercased())
            }), !chosen.contains(prefix) {
                chosen.append(prefix)
            }
        }
        if chosen.isEmpty { return TextRecognition.preferredLanguages(supported: supported) }
        return chosen
    }

    func recognizeLines(_ image: CGImage) async throws -> [TextRecognition.RecognizedLine] {
        try await page(image).lines
    }

    func page(_ image: CGImage, systemOnly: Bool = false) async throws -> OCRPage {
        try await VisionLineCache.shared.page(
            image: image,
            languages: languages,
            usesLanguageCorrection: usesLanguageCorrection,
            automaticallyDetectsLanguage: automaticallyDetectsLanguage,
            systemOnly: systemOnly
        )
    }
}

enum VisionLanguageSupport {
    private static let lock = NSLock()
    private static var cachedAccurate: [String]?

    static func accurate() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if let cachedAccurate { return cachedAccurate }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.revision = VNRecognizeTextRequest.currentRevision
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        cachedAccurate = supported
        return supported
    }
}

/// Observable Vision work for tests. Counts stay independent of shared-host wall clocks.
struct VisionOCRWork: Equatable {
    var cacheHits = 0
    var cacheMisses = 0
    // Count every prepared Vision pass, including one cancelled while queued.
    var visionPasses = 0
    var handlerStarts = 0
    var recoveryPasses = 0
    var lastPreparedWidth = 0
    var lastPreparedHeight = 0
}

/// Reuses Vision line results for the same bitmap and language profile so a second
/// 识别文字 or 截图翻译 on an unchanged image does not pay for OCR again.
final class VisionLineCache: @unchecked Sendable {
    static let shared = VisionLineCache()
    private let requests = OCRRequests()
    private static let workLock = NSLock()
    private static var work = VisionOCRWork()

    static func ocrWork() -> VisionOCRWork {
        workLock.lock()
        defer { workLock.unlock() }
        return work
    }

    func page(
        image: CGImage,
        languages: [String],
        usesLanguageCorrection: Bool,
        automaticallyDetectsLanguage: Bool,
        systemOnly: Bool
    ) async throws -> OCRPage {
        try Task.checkCancellation()
        let fingerprintStart = CFAbsoluteTimeGetCurrent()
        let key = Self.key(
            image: image,
            languages: languages,
            usesLanguageCorrection: usesLanguageCorrection,
            automaticallyDetectsLanguage: automaticallyDetectsLanguage
        )
        let fingerprintMs = (CFAbsoluteTimeGetCurrent() - fingerprintStart) * 1000
        let prepare: OCRRequests.Prepare?
        let backup: OCRRequests.Reader?
        if #available(macOS 15, *), !systemOnly {
            prepare = {
                let lane = VisionOperation.Lane.shared
                // Once Vision is warm, a cache miss shouldn't force the CPU
                // models back into memory after their idle timeout.
                guard lane.needsPreload else { return lane.isBusy ? .busy : .warm }
                let loaded = try await LocalOCRModels.shared.prepare()
                if lane.isBusy { return .busy }
                return loaded ? .cold : .warm
            }
            backup = { try await LocalOCRModels.shared.lines(in: image) }
        } else {
            prepare = nil
            backup = nil
        }
        return try await requests.read(key: key, system: {
            try await Self.perform(
                image: image,
                languages: languages,
                usesLanguageCorrection: usesLanguageCorrection,
                automaticallyDetectsLanguage: automaticallyDetectsLanguage,
                fingerprintMs: fingerprintMs
            )
        }, backup: backup, prepare: prepare)
    }

    static func key(
        image: CGImage,
        languages: [String],
        usesLanguageCorrection: Bool,
        automaticallyDetectsLanguage: Bool
    ) -> String {
        // Pointer identity is not stable: a later CGImage of the same size can reuse the address
        // and would otherwise return another screenshot's OCR.
        return "\(fingerprint(image))-\(languages.joined(separator: ","))-\(usesLanguageCorrection)-\(automaticallyDetectsLanguage)"
    }

    static func fingerprint(_ image: CGImage) -> String {
        // Even a single digit between sampling points changes the result. Hash
        // the full provider without building a second bitmap for large screens.
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else {
            return UUID().uuidString
        }
        var digest = SHA256()
        digest.update(bufferPointer: UnsafeRawBufferPointer(start: bytes, count: CFDataGetLength(data)))
        let header = "\(image.width)x\(image.height)-\(image.bytesPerRow)-\(image.bitsPerPixel)-\(image.bitmapInfo.rawValue)"
        return "\(header)-\(Data(digest.finalize()).base64EncodedString())"
    }

    private static func perform(
        image: CGImage,
        languages: [String],
        usesLanguageCorrection: Bool,
        automaticallyDetectsLanguage: Bool,
        fingerprintMs: Double
    ) async throws -> [TextRecognition.RecognizedLine] {
        let operation = VisionOperation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try operation.checkCancellation()
                        let scaleStart = CFAbsoluteTimeGetCurrent()
                        let prepared = OCRImagePrep.imageForVision(image)
                        Self.recordPrepared(prepared)
                        let scaleMs = (CFAbsoluteTimeGetCurrent() - scaleStart) * 1000
                        let visionStart = CFAbsoluteTimeGetCurrent()
                        var lines = try recognize(
                            prepared,
                            languages: languages,
                            usesLanguageCorrection: usesLanguageCorrection,
                            automaticallyDetectsLanguage: automaticallyDetectsLanguage,
                            operation: operation
                        )
                        let visionMs = (CFAbsoluteTimeGetCurrent() - visionStart) * 1000
                        #if DEBUG
                        let recoveryStart = CFAbsoluteTimeGetCurrent()
                        #endif
                        if OCRTileFallback.shouldRetry(lines: lines, image: prepared) {
                            Self.recordRecoveryPass()
                            lines = try recognizeTiles(
                                prepared,
                                languages: languages,
                                usesLanguageCorrection: usesLanguageCorrection,
                                automaticallyDetectsLanguage: automaticallyDetectsLanguage,
                                operation: operation
                            )
                        }
                        // Scaled tiles can locate text and still misread small glyphs.
                        // Re-read the original pixels whenever the working bitmap was reduced.
                        if OCRTileFallback.shouldRefine(lines: lines, original: image, prepared: prepared) {
                            Self.recordRecoveryPass()
                            let refined = try refineFromOriginal(
                                image,
                                lines: lines,
                                languages: languages,
                                usesLanguageCorrection: usesLanguageCorrection,
                                automaticallyDetectsLanguage: automaticallyDetectsLanguage,
                                operation: operation
                            )
                            if recognitionScore(refined) >= recognitionScore(lines), !refined.isEmpty {
                                lines = refined
                            }
                        }
                        if lines.isEmpty, max(image.width, image.height) >= OCRTileFallback.minimumLongSide,
                           prepared.width != image.width || prepared.height != image.height {
                            Self.recordRecoveryPass()
                            lines = try recognizeTiles(
                                image,
                                languages: languages,
                                usesLanguageCorrection: usesLanguageCorrection,
                                automaticallyDetectsLanguage: automaticallyDetectsLanguage,
                                operation: operation
                            )
                        }
                        #if DEBUG
                        if max(image.width, image.height) >= OCRTileFallback.minimumLongSide {
                            let recoveryMs = (CFAbsoluteTimeGetCurrent() - recoveryStart) * 1000
                            print(String(
                                format: "PERF ocr.stages %dx%d fingerprint=%.1f ms scale=%.1f ms vision=%.1f ms recovery=%.1f ms prepared=%dx%d lines=%d",
                                image.width, image.height, fingerprintMs, scaleMs, visionMs, recoveryMs,
                                prepared.width, prepared.height, lines.count
                            ))
                        }
                        #endif
                        continuation.resume(returning: lines)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            operation.cancel()
        }
    }

    static func recordCacheHit() {
        workLock.lock()
        work.cacheHits += 1
        workLock.unlock()
    }

    static func recordCacheMiss() {
        workLock.lock()
        work.cacheMisses += 1
        workLock.unlock()
    }

    private static func recordVisionPass() {
        workLock.lock()
        work.visionPasses += 1
        workLock.unlock()
    }

    private static func recordRecoveryPass() {
        workLock.lock()
        work.recoveryPasses += 1
        workLock.unlock()
    }

    private static func recordPrepared(_ image: CGImage) {
        workLock.lock()
        work.lastPreparedWidth = image.width
        work.lastPreparedHeight = image.height
        workLock.unlock()
    }

    private static func recognize(
        _ image: CGImage,
        languages: [String],
        usesLanguageCorrection: Bool,
        automaticallyDetectsLanguage: Bool,
        operation: VisionOperation
    ) throws -> [TextRecognition.RecognizedLine] {
        try operation.checkCancellation()
        recordVisionPass()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.revision = VNRecognizeTextRequest.currentRevision
        request.usesLanguageCorrection = usesLanguageCorrection
        request.automaticallyDetectsLanguage = automaticallyDetectsLanguage
        request.recognitionLanguages = languages
        request.minimumTextHeight = 0
        try operation.start(request)
        defer { operation.end() }
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        workLock.withLock { work.handlerStarts += 1 }
        try handler.perform([request])
        try operation.checkCancellation()
        let observations: [VNRecognizedTextObservation] = request.results ?? []
        return TextRecognition.lines(observations: observations)
    }

    private static func refineFromOriginal(
        _ image: CGImage,
        lines: [TextRecognition.RecognizedLine],
        languages: [String],
        usesLanguageCorrection: Bool,
        automaticallyDetectsLanguage: Bool,
        operation: VisionOperation
    ) throws -> [TextRecognition.RecognizedLine] {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var union = CGRect.null
        for line in lines {
            let pixel = ScreenshotTranslationGeometry.pixelRect(
                visionBox: line.boundingBox,
                imageWidth: image.width,
                imageHeight: image.height
            )
            union = union.union(pixel)
        }
        // A tight crop drops neighboring lines the scaled pass skipped, and it
        // can clip glyph edges so Vision misreads an otherwise sharp original.
        let padX = max(220, union.width * 0.2)
        let padY = max(280, union.height * 1.25)
        let padded = union.insetBy(dx: -padX, dy: -padY).integral.intersection(bounds)
        guard padded.width >= 8, padded.height >= 8,
              padded.width * padded.height < CGFloat(image.width * image.height) * 0.72,
              let cropped = image.cropping(to: padded) else { return lines }
        // Keep original glyph pixels when the crop already fits Vision's budget.
        let cropForVision = OCRImagePrep.scale(width: cropped.width, height: cropped.height) < 0.999
            ? OCRImagePrep.imageForVision(cropped)
            : cropped
        let local = try recognize(
            cropForVision,
            languages: languages,
            usesLanguageCorrection: usesLanguageCorrection,
            automaticallyDetectsLanguage: automaticallyDetectsLanguage,
            operation: operation
        )
        return local.map { line in
            TextRecognition.RecognizedLine(
                text: line.text,
                boundingBox: OCRTileFallback.map(
                    visionBox: line.boundingBox,
                    tile: padded,
                    imageWidth: image.width,
                    imageHeight: image.height
                )
            )
        }
    }

    private static func recognizeTiles(
        _ image: CGImage,
        languages: [String],
        usesLanguageCorrection: Bool,
        automaticallyDetectsLanguage: Bool,
        operation: VisionOperation
    ) throws -> [TextRecognition.RecognizedLine] {
        var collected: [TextRecognition.RecognizedLine] = []
        for tile in OCRTileFallback.tiles(width: image.width, height: image.height) {
            guard let cropped = image.cropping(to: tile) else { continue }
            let local = try recognize(
                cropped,
                languages: languages,
                usesLanguageCorrection: usesLanguageCorrection,
                automaticallyDetectsLanguage: automaticallyDetectsLanguage,
                operation: operation
            )
            collected.append(contentsOf: local.map { line in
                TextRecognition.RecognizedLine(
                    text: line.text,
                    boundingBox: OCRTileFallback.map(
                        visionBox: line.boundingBox,
                        tile: tile,
                        imageWidth: image.width,
                        imageHeight: image.height
                    )
                )
            })
        }
        return OCRTileFallback.merge(collected)
    }

    private static func recognitionScore(_ lines: [TextRecognition.RecognizedLine]) -> Int {
        lines.reduce(0) { $0 + $1.text.count } + lines.count * 8
    }
}

enum OCRPhase: Equatable {
    case idle
    case recognizing(scope: String)
    case result(text: String, scope: String)
    case failed(message: String, scope: String)

    var scope: String? {
        switch self {
        case .idle: return nil
        case .recognizing(let scope), .result(_, let scope), .failed(_, let scope):
            return scope
        }
    }

    var canCopy: Bool {
        guard case .result(let text, _) = self else { return false }
        return text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil
    }
}

/// Presents one local recognition at a time. Closing the sheet drops a late result.
final class OCRSession: ObservableObject {
    enum RetryState { case unavailable, available, running, failed }

    @Published var isPresented = false
    @Published private(set) var phase: OCRPhase = .idle
    @Published private(set) var retry: RetryState = .unavailable
    var recognizer: TextRecognizing
    private(set) var task: Task<Void, Never>?
    private var generation = 0
    private var source: (image: CGImage, region: CGRect?, kind: String)?

    init(recognizer: TextRecognizing = VisionTextRecognizer()) {
        self.recognizer = recognizer
    }

    @MainActor
    func recognize(image: CGImage, region: CGRect?, kind: String) {
        resetRequest()
        let token = generation
        let engine = recognizer
        phase = .recognizing(scope: TextRecognition.scopeDescription(kind: kind, image: image, region: region))
        // Begin the first model load during AppKit's sheet presentation.
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let next = await TextRecognition.result(image: image, region: region, kind: kind, recognizer: engine)
            guard let self, !Task.isCancelled else { return }
            await MainActor.run {
                guard token == self.generation else { return }
                if next.isQuick {
                    self.source = (image, region, kind)
                    self.retry = .available
                }
                self.phase = next.phase
            }
        }
        isPresented = true
    }

    /// Keep the usable text selectable and copyable throughout an explicit retry.
    @MainActor
    func retryWithSystem(using engine: TextRecognizing = VisionTextRecognizer(systemOnly: true)) {
        guard let source, retry != .running else { return }
        generation += 1
        let token = generation
        retry = .running
        task = Task { @MainActor [weak self] in
            let next = await TextRecognition.perform(
                image: source.image, region: source.region, kind: source.kind, recognizer: engine
            )
            guard let self, token == self.generation else { return }
            guard next.canCopy else {
                self.retry = .failed
                return
            }
            self.phase = next
            self.retry = .unavailable
            self.source = nil
        }
    }

    @MainActor
    func cancelRetry() {
        guard retry == .running else { return }
        generation += 1
        task?.cancel()
        task = nil
        retry = .available
    }

    @MainActor
    func copyToPasteboard() -> Bool {
        guard case .result(let text, _) = phase else { return false }
        return ExportService.copyText(text)
    }

    @MainActor
    func dismiss() {
        resetRequest()
        if isPresented { isPresented = false }
    }

    @MainActor
    private func resetRequest() {
        generation += 1
        task?.cancel()
        task = nil
        retry = .unavailable
        source = nil
    }
}
