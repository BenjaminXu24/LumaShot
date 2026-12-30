import AppKit
import CoreText
import XCTest
@testable import LumaShot

@MainActor
final class TranslationPerformanceTests: XCTestCase {
    func testKeepAliveStyleHangTimesOutInsteadOfWaitingMinutes() async throws {
        let transport = HangingTransport(delay: 5)
        let translator = DeepSeekTranslator(transport: transport, timeout: 0.25, batchTimeout: 0.25)
        let start = CFAbsoluteTimeGetCurrent()
        do {
            _ = try await translator.translate(
                text: "Hello world. This is the second sentence.",
                source: .english,
                target: .chinese,
                apiKey: "unit-test-not-a-real-key"
            )
            XCTFail("expected a timeout")
        } catch DeepSeekClientError.timedOut {
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
            print(String(format: "PERF deepseek.timeout hang: %.1f ms", elapsed))
            XCTAssertLessThan(elapsed, 1_500, "A hung DeepSeek call must stop well before a multi-minute wait")
        }
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testBatchTimeoutDoesNotFallBackToSerialRequests() async throws {
        let transport = HangingTransport(delay: 5)
        let translator = DeepSeekTranslator(transport: transport, timeout: 0.25, batchTimeout: 0.25)
        let items = [
            DeepSeekTranslation.BatchItem(id: "b0", text: "Hello world."),
            DeepSeekTranslation.BatchItem(id: "b1", text: "This is the second sentence.")
        ]
        let start = CFAbsoluteTimeGetCurrent()
        do {
            _ = try await translator.translateBatch(items: items, apiKey: "unit-test-not-a-real-key")
            XCTFail("expected a timeout")
        } catch DeepSeekClientError.timedOut {
            let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
            print(String(format: "PERF deepseek.batchTimeout twoSentences: %.1f ms", elapsed))
            XCTAssertLessThan(elapsed, 1_500)
        }
        XCTAssertEqual(transport.requests.count, 1, "Timeout must not start per-item fallback requests")
        XCTAssertFalse(DeepSeekTranslation.shouldFallbackBatch(DeepSeekClientError.timedOut))
        XCTAssertFalse(DeepSeekTranslation.shouldFallbackBatch(DeepSeekClientError.transport))
        XCTAssertFalse(DeepSeekTranslation.shouldFallbackBatch(DeepSeekClientError.httpStatus(401)))
        XCTAssertTrue(DeepSeekTranslation.shouldFallbackBatch(DeepSeekClientError.invalidResponse))
    }

    func testHTTPFailureDoesNotFanOutIntoPerItemCalls() async throws {
        let transport = StatusTransport(statusCode: 401)
        let translator = DeepSeekTranslator(transport: transport, timeout: 1, batchTimeout: 1)
        do {
            _ = try await translator.translateBatch(
                items: [
                    DeepSeekTranslation.BatchItem(id: "b0", text: "Hello"),
                    DeepSeekTranslation.BatchItem(id: "b1", text: "Save")
                ],
                apiKey: "unit-test-not-a-real-key"
            )
            XCTFail("expected HTTP 401")
        } catch DeepSeekClientError.httpStatus(401) {
            XCTAssertEqual(transport.requests.count, 1)
        }
    }

    func testParseFallbackRunsConcurrentlyAndFinishesQuickly() async throws {
        let transport = DelayedFallbackTransport(delay: 0.2)
        let translator = DeepSeekTranslator(transport: transport, timeout: 2, batchTimeout: 2)
        let items = [
            DeepSeekTranslation.BatchItem(id: "b0", text: "Hello"),
            DeepSeekTranslation.BatchItem(id: "b1", text: "Save"),
            DeepSeekTranslation.BatchItem(id: "b2", text: "Upgrade")
        ]
        let start = CFAbsoluteTimeGetCurrent()
        let mapping = try await translator.translateBatch(items: items, apiKey: "unit-test-not-a-real-key")
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        print(String(format: "PERF deepseek.fallback 3 items delay=200ms: %.1f ms requests=%d", elapsed, transport.requests.count))
        XCTAssertEqual(mapping["b0"], "你好")
        XCTAssertEqual(mapping["b1"], "保存")
        XCTAssertEqual(mapping["b2"], "升级")
        XCTAssertEqual(transport.requests.count, 4)
        XCTAssertLessThan(elapsed, 700, "Fallback should overlap the 200 ms item calls instead of summing them")
    }

    func testOCRCacheReturnsTheSameLinesWithoutASecondVisionPass() async throws {
        let image = try retinaTextImage(width: 1280, height: 800, lines: 6)
        let recognizer = VisionLineRecognizer.screenshot()
        let beforeFirst = VisionLineCache.ocrWork()
        let firstStart = CFAbsoluteTimeGetCurrent()
        let first = try await recognizer.recognizeLines(image)
        let firstElapsed = (CFAbsoluteTimeGetCurrent() - firstStart) * 1000
        let afterFirst = VisionLineCache.ocrWork()
        let secondStart = CFAbsoluteTimeGetCurrent()
        let second = try await recognizer.recognizeLines(image)
        let secondElapsed = (CFAbsoluteTimeGetCurrent() - secondStart) * 1000
        let afterSecond = VisionLineCache.ocrWork()
        print(String(format: "PERF ocr.cache 1280x800 first=%.1f ms second=%.1f ms lines=%d", firstElapsed, secondElapsed, first.count))
        XCTAssertEqual(first, second)
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(afterFirst.cacheMisses, beforeFirst.cacheMisses + 1)
        XCTAssertEqual(afterFirst.visionPasses, beforeFirst.visionPasses + 1)
        XCTAssertEqual(afterSecond.cacheHits, afterFirst.cacheHits + 1)
        XCTAssertEqual(afterSecond.visionPasses, afterFirst.visionPasses, "A repeated OCR of the same bitmap must hit the cache instead of calling Vision again")
        XCTAssertLessThan(secondElapsed, firstElapsed * 0.35)
    }

    func testOCRCacheDoesNotReuseAnotherImageOfTheSamePixelSize() async throws {
        let first = try uiTextImage(
            width: 1600,
            height: 900,
            fontSize: 36,
            lines: ["Alpha invoice total is ready", "产品概览保持中文原文不变"]
        )
        let second = try uiTextImage(
            width: 1600,
            height: 900,
            fontSize: 36,
            lines: ["Bravo shipping label is ready", "请点击保存继续下一步"]
        )
        let recognizer = VisionLineRecognizer.screenshot()
        let firstLines = try await recognizer.recognizeLines(first)
        let secondLines = try await recognizer.recognizeLines(second)
        let firstText = firstLines.map(\.text).joined(separator: "\n")
        let secondText = secondLines.map(\.text).joined(separator: "\n")
        XCTAssertTrue(firstText.contains("Alpha invoice"), firstText)
        XCTAssertTrue(secondText.contains("Bravo shipping"), secondText)
        XCTAssertFalse(secondText.contains("Alpha invoice"), secondText)
        XCTAssertNotEqual(VisionLineCache.fingerprint(first), VisionLineCache.fingerprint(second))
    }

    func testRetinaOCRAndLocalScreenshotPipelineStayInteractive() async throws {
        _ = try await VisionTextRecognizer().recognize(try retinaTextImage(width: 640, height: 240, lines: 2))
        let image = try retinaTextImage(width: 3024, height: 1964, lines: 16)
        assertPreparedVisionBudget(image)
        let beforeOCR = VisionLineCache.ocrWork()
        let ocrStart = CFAbsoluteTimeGetCurrent()
        let text = try await VisionTextRecognizer().recognize(image)
        let ocrElapsed = (CFAbsoluteTimeGetCurrent() - ocrStart) * 1000
        let afterOCR = VisionLineCache.ocrWork()
        let lineStart = CFAbsoluteTimeGetCurrent()
        let lines = try await VisionLineRecognizer.screenshot().recognizeLines(image)
        let lineElapsed = (CFAbsoluteTimeGetCurrent() - lineStart) * 1000
        let afterLines = VisionLineCache.ocrWork()
        let grouped = ScreenshotTranslationOCR.blocks(from: lines)
        var overlays = grouped.translatable
        for index in overlays.indices {
            overlays[index].translatedText = "译文\(index)"
        }
        let renderStart = CFAbsoluteTimeGetCurrent()
        let rendered = ScreenshotTranslationRenderer.render(
            image: image,
            overlays: overlays,
            protectedChinese: grouped.keptChinese.map(\.boundingBox)
        )
        let renderElapsed = (CFAbsoluteTimeGetCurrent() - renderStart) * 1000
        print(String(format: "PERF retina.pipeline 3024x1964 ocr=%.1f ms lines=%.1f ms render=%.1f ms ocrChars=%d blocks=%d",
                     ocrElapsed, lineElapsed, renderElapsed, text.count, overlays.count))
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertGreaterThan(text.count, 200)
        XCTAssertGreaterThanOrEqual(lines.count, 10)
        XCTAssertEqual(text, TextRecognition.transcript(lines))
        XCTAssertNotNil(rendered)
        XCTAssertEqual(rendered?.width, image.width)
        XCTAssertEqual(rendered?.height, image.height)
        assertDenseOCRUsedSingleVisionPass(image, before: beforeOCR, after: afterOCR)
        XCTAssertEqual(afterLines.visionPasses, afterOCR.visionPasses, "Screenshot translation should reuse the boxed OCR already produced for 识别文字")
        XCTAssertEqual(afterLines.cacheHits, afterOCR.cacheHits + 1)
        XCTAssertEqual(afterLines.recoveryPasses, afterOCR.recoveryPasses)
    }

    func testDownscaledRetinaOCRKeepsChineseEnglishAndNormalizedBoxes() async throws {
        let samples = [
            "Weekly summary for the design review",
            "Invite teammates to review the latest draft",
            "产品概览保持中文原文不变",
            "Get started with the workspace today"
        ]
        for (width, height, font) in [(3024, 1964, CGFloat(24)), (5120, 2880, CGFloat(24))] {
            let image = try uiTextImage(width: width, height: height, fontSize: font, lines: samples)
            let prepared = OCRImagePrep.imageForVision(image)
            assertPreparedVisionBudget(image)
            XCTAssertEqual(
                Double(prepared.width) / Double(prepared.height),
                Double(image.width) / Double(image.height),
                accuracy: 0.01
            )
            let before = VisionLineCache.ocrWork()
            let lines = try await VisionLineRecognizer.screenshot().recognizeLines(image)
            let work = VisionLineCache.ocrWork()
            try assertRecognized(samples, in: lines, image: image, label: "\(width)x\(height)")
            XCTAssertEqual(work.lastPreparedWidth, prepared.width)
            XCTAssertEqual(work.lastPreparedHeight, prepared.height)
            XCTAssertGreaterThan(work.visionPasses, before.visionPasses)
            print(String(format: "PERF ocr.accuracy %dx%d prepared=%dx%d lines=%d",
                         width, height, prepared.width, prepared.height, lines.count))
        }
    }

    func testSparseLargeScreenshotOCRRecoversCornerTextAndBoxes() async throws {
        let samples = [
            "Weekly summary for the design review",
            "Invite teammates to review the latest draft",
            "产品概览保持中文原文不变",
            "Get started with the workspace today"
        ]
        for (width, height, font) in [(3024, 1964, CGFloat(16)), (5120, 2880, CGFloat(28))] {
            let image = try uiTextImage(width: width, height: height, fontSize: font, lines: samples)
            let lines = try await VisionLineRecognizer.screenshot().recognizeLines(image)
            try assertRecognized(samples, in: lines, image: image, label: "sparse \(width)x\(height)")
            let textBand = CGRect(x: 0, y: 0, width: image.width, height: min(image.height, 420))
            for line in lines {
                let pixel = ScreenshotTranslationGeometry.pixelRect(
                    visionBox: line.boundingBox,
                    imageWidth: image.width,
                    imageHeight: image.height
                )
                XCTAssertTrue(textBand.insetBy(dx: -24, dy: -24).intersects(pixel),
                              "\(width)x\(height) box \(pixel) drifted away from the drawn text")
            }
        }
    }

    func testTileFallbackMapsVisionBoxesBackToTheFullImage() {
        let imageWidth = 2560
        let imageHeight = 1440
        let tiles = OCRTileFallback.tiles(width: imageWidth, height: imageHeight)
        XCTAssertGreaterThan(tiles.count, 1)
        XCTAssertEqual(tiles.first, CGRect(x: 0, y: 0, width: 1400, height: 1400))
        let tile = CGRect(x: 1304, y: 0, width: 1256, height: 1400)
        let local = CGRect(x: 0.10, y: 0.20, width: 0.30, height: 0.10)
        let mapped = OCRTileFallback.map(visionBox: local, tile: tile, imageWidth: imageWidth, imageHeight: imageHeight)
        let full = OCRTileFallback.map(
            visionBox: local,
            tile: CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight),
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )
        XCTAssertEqual(full.origin.x, local.origin.x, accuracy: 0.0001)
        XCTAssertEqual(full.origin.y, local.origin.y, accuracy: 0.0001)
        XCTAssertEqual(full.width, local.width, accuracy: 0.0001)
        XCTAssertEqual(full.height, local.height, accuracy: 0.0001)
        let pixel = ScreenshotTranslationGeometry.pixelRect(
            visionBox: mapped,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )
        XCTAssertEqual(pixel.origin.x, tile.minX + local.minX * tile.width, accuracy: 0.5)
        XCTAssertEqual(pixel.width, local.width * tile.width, accuracy: 0.5)
        XCTAssertEqual(pixel.height, local.height * tile.height, accuracy: 0.5)
        let merged = OCRTileFallback.merge([
            TextRecognition.RecognizedLine(text: "产品概览", boundingBox: CGRect(x: 0.10, y: 0.70, width: 0.20, height: 0.05)),
            TextRecognition.RecognizedLine(text: "产品概览", boundingBox: CGRect(x: 0.11, y: 0.70, width: 0.20, height: 0.05)),
            TextRecognition.RecognizedLine(text: "Get started", boundingBox: CGRect(x: 0.10, y: 0.40, width: 0.18, height: 0.05))
        ])
        XCTAssertEqual(merged.map(\.text), ["产品概览", "Get started"])
    }

    private func assertPreparedVisionBudget(_ image: CGImage, file: StaticString = #filePath, line: UInt = #line) {
        let prepared = OCRImagePrep.imageForVision(image)
        XCTAssertLessThanOrEqual(
            prepared.width * prepared.height,
            OCRImagePrep.maxPixelCount + 8_000,
            "Vision must not receive the original oversized bitmap",
            file: file,
            line: line
        )
        XCTAssertLessThanOrEqual(
            max(prepared.width, prepared.height),
            OCRImagePrep.maxLongSide,
            file: file,
            line: line
        )
        XCTAssertLessThanOrEqual(prepared.width, 2560, file: file, line: line)
        if max(image.width, image.height) > OCRImagePrep.maxLongSide
            || image.width * image.height > OCRImagePrep.maxPixelCount {
            XCTAssertTrue(
                prepared.width < image.width || prepared.height < image.height,
                "Retina and 5K screenshots must be scaled before Vision",
                file: file,
                line: line
            )
        }
    }

    private func assertDenseOCRUsedSingleVisionPass(
        _ image: CGImage,
        before: VisionOCRWork,
        after: VisionOCRWork,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let prepared = OCRImagePrep.imageForVision(image)
        XCTAssertEqual(after.cacheMisses, before.cacheMisses + 1, file: file, line: line)
        XCTAssertEqual(after.visionPasses, before.visionPasses + 1, "Dense screenshots should need one Vision pass", file: file, line: line)
        XCTAssertEqual(after.recoveryPasses, before.recoveryPasses, "Dense screenshots must not start recovery OCR", file: file, line: line)
        XCTAssertEqual(after.lastPreparedWidth, prepared.width, file: file, line: line)
        XCTAssertEqual(after.lastPreparedHeight, prepared.height, file: file, line: line)
        XCTAssertLessThanOrEqual(after.lastPreparedWidth, 2560, file: file, line: line)
        XCTAssertLessThanOrEqual(
            after.lastPreparedWidth * after.lastPreparedHeight,
            OCRImagePrep.maxPixelCount + 8_000,
            file: file,
            line: line
        )
    }

    private func assertRecognized(
        _ samples: [String],
        in lines: [TextRecognition.RecognizedLine],
        image: CGImage,
        label: String
    ) throws {
        let joined = lines.map(\.text).joined(separator: "\n")
        for sample in samples {
            XCTAssertTrue(joined.contains(sample), "\(label) missed \(sample). OCR=\(joined)")
        }
        XCTAssertFalse(lines.isEmpty, "\(label) returned no lines")
        for line in lines {
            XCTAssertGreaterThanOrEqual(line.boundingBox.minX, -0.01)
            XCTAssertGreaterThanOrEqual(line.boundingBox.minY, -0.01)
            XCTAssertLessThanOrEqual(line.boundingBox.maxX, 1.01)
            XCTAssertLessThanOrEqual(line.boundingBox.maxY, 1.01)
            let pixel = ScreenshotTranslationGeometry.pixelRect(
                visionBox: line.boundingBox,
                imageWidth: image.width,
                imageHeight: image.height
            )
            XCTAssertGreaterThan(pixel.width, 8)
            XCTAssertGreaterThan(pixel.height, 8)
            XCTAssertTrue(
                CGRect(x: 0, y: 0, width: image.width, height: image.height).insetBy(dx: -2, dy: -2).contains(pixel),
                "\(label) box \(pixel) left the original \(image.width)x\(image.height) bitmap"
            )
        }
    }

    func testFiveKScreenshotOCRBudget() async throws {
        _ = try await VisionLineRecognizer.screenshot().recognizeLines(try retinaTextImage(width: 640, height: 240, lines: 2))
        let image = try retinaTextImage(width: 5120, height: 2880, lines: 20)
        assertPreparedVisionBudget(image)
        let before = VisionLineCache.ocrWork()
        let start = CFAbsoluteTimeGetCurrent()
        let lines = try await VisionLineRecognizer.screenshot().recognizeLines(image)
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        let work = VisionLineCache.ocrWork()
        print(String(format: "PERF ocr.5k 5120x2880 uncached=%.1f ms lines=%d", elapsed, lines.count))
        XCTAssertGreaterThanOrEqual(lines.count, 12)
        assertDenseOCRUsedSingleVisionPass(image, before: before, after: work)
        XCTAssertGreaterThan(lines.count, 8, "A dense 5K screenshot must not look sparse enough to trigger recovery OCR")
    }

    private func uiTextImage(width: Int, height: Int, fontSize: CGFloat, lines: [String]) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        for (index, text) in lines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: NSColor.black
            ]))
            let y = 48 + CGFloat(index) * (fontSize + 16)
            context.saveGState()
            context.translateBy(x: 48, y: y + font.ascender)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(line, context)
            context.restoreGState()
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func retinaTextImage(width: Int, height: Int, lines: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let samples = [
            "Weekly summary for the design review.",
            "Invite teammates to review the latest draft.",
            "Storage almost full, upgrade to keep syncing.",
            "产品概览保持中文原文不变。",
            "Get started with the workspace today."
        ]
        let fontSize = max(22, CGFloat(height) / 55)
        for i in 0..<lines {
            let text = samples[i % samples.count] + " #\(i + 1)"
            let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: NSColor.black
            ]))
            let y = 40 + CGFloat(i) * (fontSize + 16)
            context.saveGState()
            context.translateBy(x: 48, y: y + font.ascender)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(line, context)
            context.restoreGState()
        }
        return try XCTUnwrap(context.makeImage())
    }
}

private final class HangingTransport: TranslationTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []
    let delay: TimeInterval

    init(delay: TimeInterval) { self.delay = delay }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        stored.append(request)
        lock.unlock()
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        let response = try XCTUnwrap(HTTPURLResponse(
            url: request.url ?? DeepSeekTranslation.endpoint,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        ))
        return (Data(#"{"choices":[{"message":{"content":"迟到的译文"}}]}"#.utf8), response)
    }
}

private final class StatusTransport: TranslationTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []
    let statusCode: Int

    init(statusCode: Int) { self.statusCode = statusCode }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        stored.append(request)
        lock.unlock()
        let response = try XCTUnwrap(HTTPURLResponse(
            url: request.url ?? DeepSeekTranslation.endpoint,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        ))
        return (Data(#"{"error":{"message":"nope"}}"#.utf8), response)
    }
}

private final class DelayedFallbackTransport: TranslationTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []
    let delay: TimeInterval

    init(delay: TimeInterval) { self.delay = delay }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        stored.append(request)
        let count = stored.count
        lock.unlock()
        let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
        let content: String
        if count == 1 {
            content = "not-json"
        } else {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if body.contains("Hello") { content = "你好" }
            else if body.contains("Save") { content = "保存" }
            else { content = "升级" }
        }
        let payload = #"{"choices":[{"message":{"content":"\#(content)"}}]}"#
        let response = try XCTUnwrap(HTTPURLResponse(
            url: request.url ?? DeepSeekTranslation.endpoint,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        ))
        return (Data(payload.utf8), response)
    }
}
