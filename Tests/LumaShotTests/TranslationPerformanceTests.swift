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
        let firstStart = CFAbsoluteTimeGetCurrent()
        let first = try await recognizer.recognizeLines(image)
        let firstElapsed = (CFAbsoluteTimeGetCurrent() - firstStart) * 1000
        let secondStart = CFAbsoluteTimeGetCurrent()
        let second = try await recognizer.recognizeLines(image)
        let secondElapsed = (CFAbsoluteTimeGetCurrent() - secondStart) * 1000
        print(String(format: "PERF ocr.cache 1280x800 first=%.1f ms second=%.1f ms lines=%d", firstElapsed, secondElapsed, first.count))
        XCTAssertEqual(first, second)
        XCTAssertFalse(first.isEmpty)
        XCTAssertLessThan(secondElapsed, max(40, firstElapsed * 0.35))
    }

    func testRetinaOCRAndLocalScreenshotPipelineStayInteractive() async throws {
        _ = try await VisionTextRecognizer().recognize(try retinaTextImage(width: 640, height: 240, lines: 2))
        let image = try retinaTextImage(width: 3024, height: 1964, lines: 16)
        let ocrStart = CFAbsoluteTimeGetCurrent()
        let text = try await VisionTextRecognizer().recognize(image)
        let ocrElapsed = (CFAbsoluteTimeGetCurrent() - ocrStart) * 1000
        let lineImage = try retinaTextImage(width: 3024, height: 1964, lines: 16)
        let lineStart = CFAbsoluteTimeGetCurrent()
        let lines = try await VisionLineRecognizer.screenshot().recognizeLines(lineImage)
        let lineElapsed = (CFAbsoluteTimeGetCurrent() - lineStart) * 1000
        let grouped = ScreenshotTranslationOCR.blocks(from: lines)
        var overlays = grouped.translatable
        for index in overlays.indices {
            overlays[index].translatedText = "译文\(index)"
        }
        let renderStart = CFAbsoluteTimeGetCurrent()
        let rendered = ScreenshotTranslationRenderer.render(
            image: lineImage,
            overlays: overlays,
            protectedChinese: grouped.keptChinese.map(\.boundingBox)
        )
        let renderElapsed = (CFAbsoluteTimeGetCurrent() - renderStart) * 1000
        print(String(format: "PERF retina.pipeline 3024x1964 ocr=%.1f ms lines=%.1f ms render=%.1f ms ocrChars=%d blocks=%d",
                     ocrElapsed, lineElapsed, renderElapsed, text.count, overlays.count))
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertNotNil(rendered)
        XCTAssertLessThan(ocrElapsed, 4_000)
        XCTAssertLessThan(lineElapsed, 4_000)
        XCTAssertLessThan(renderElapsed, 1_500)
    }

    func testFiveKScreenshotOCRBudget() async throws {
        _ = try await VisionLineRecognizer.screenshot().recognizeLines(try retinaTextImage(width: 640, height: 240, lines: 2))
        let image = try retinaTextImage(width: 5120, height: 2880, lines: 20)
        let start = CFAbsoluteTimeGetCurrent()
        let lines = try await VisionLineRecognizer.screenshot().recognizeLines(image)
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        print(String(format: "PERF ocr.5k 5120x2880 uncached=%.1f ms lines=%d", elapsed, lines.count))
        XCTAssertFalse(lines.isEmpty)
        XCTAssertLessThan(elapsed, 4_000)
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
