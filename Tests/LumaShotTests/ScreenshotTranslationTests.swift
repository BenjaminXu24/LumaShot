import AppKit
import CoreText
import XCTest
@testable import LumaShot

@MainActor
final class ScreenshotTranslationTests: XCTestCase {
    func testLanguageFilterKeepsChineseAndSkipsNonLinguisticBlocks() {
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "你好世界"), .keepChinese)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "請點擊儲存"), .keepChinese)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "请点击 Save 继续操作"), .keepChinese)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "Hello world"), .translate)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "こんにちは世界"), .translate)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "안녕하세요"), .translate)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "Magandang umaga"), .translate)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "12345"), .skipNonLinguistic)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "12:30"), .skipNonLinguistic)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: ">>> ---"), .skipNonLinguistic)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "   \n"), .skipNonLinguistic)
        XCTAssertEqual(ScreenshotTranslationLanguage.disposition(for: "2026"), .skipNonLinguistic)
    }

    func testGroupingMergesSameLineEnglishWithoutTouchingChinese() {
        let hello = TextRecognition.RecognizedLine(text: "Hello", boundingBox: CGRect(x: 0.10, y: 0.70, width: 0.12, height: 0.05))
        let world = TextRecognition.RecognizedLine(text: "world", boundingBox: CGRect(x: 0.23, y: 0.70, width: 0.12, height: 0.05))
        let chinese = TextRecognition.RecognizedLine(text: "产品概览", boundingBox: CGRect(x: 0.10, y: 0.86, width: 0.22, height: 0.06))
        let grouped = ScreenshotTranslationOCR.blocks(from: [world, chinese, hello])
        XCTAssertEqual(grouped.keptChinese.map(\.text), ["产品概览"])
        XCTAssertEqual(grouped.translatable.map(\.sourceText), ["Hello world"])
    }

    func testChineseProtectionKeepsOriginalLineBoxesRatherThanMergedUnions() {
        let title = TextRecognition.RecognizedLine(text: "产品概览", boundingBox: CGRect(x: 0.08, y: 0.86, width: 0.22, height: 0.06))
        let subtitle = TextRecognition.RecognizedLine(text: "这是一段需要原样保留的中文说明。", boundingBox: CGRect(x: 0.08, y: 0.78, width: 0.40, height: 0.04))
        let button = TextRecognition.RecognizedLine(text: "Get started", boundingBox: CGRect(x: 0.10, y: 0.42, width: 0.16, height: 0.05))
        let grouped = ScreenshotTranslationOCR.blocks(from: [title, subtitle, button])
        XCTAssertEqual(Set(grouped.keptChinese.map(\.text)), Set(["产品概览", "这是一段需要原样保留的中文说明。"]))
        XCTAssertEqual(grouped.translatable.map(\.sourceText), ["Get started"])
        let union = title.boundingBox.union(subtitle.boundingBox)
        XCTAssertFalse(grouped.keptChinese.contains(where: { $0.boundingBox.equalTo(union) && $0.text.contains("产品概览这") }))
    }

    func testVisionBoxConvertsToTopLeftRetinaPixels() {
        let box = CGRect(x: 0.10, y: 0.20, width: 0.30, height: 0.10)
        let rect = ScreenshotTranslationGeometry.pixelRect(visionBox: box, imageWidth: 200, imageHeight: 100)
        XCTAssertEqual(rect.origin.x, 20, accuracy: 0.001)
        XCTAssertEqual(rect.origin.y, 70, accuracy: 0.001)
        XCTAssertEqual(rect.width, 60, accuracy: 0.001)
        XCTAssertEqual(rect.height, 10, accuracy: 0.001)

        let retina = ScreenshotTranslationGeometry.pixelRect(visionBox: box, imageWidth: 400, imageHeight: 200)
        XCTAssertEqual(retina.origin.x, 40, accuracy: 0.001)
        XCTAssertEqual(retina.origin.y, 140, accuracy: 0.001)
        XCTAssertEqual(retina.width, 120, accuracy: 0.001)
        XCTAssertEqual(retina.height, 20, accuracy: 0.001)
    }

    func testBackgroundSamplingAndWCAGContrastOnLightAndDarkCards() throws {
        let image = try cardImage()
        let lightRect = CGRect(x: 20, y: 20, width: 80, height: 30)
        let darkRect = CGRect(x: 20, y: 90, width: 80, height: 30)
        let light = ScreenshotTranslationSampler.backgroundColor(in: image, pixelRect: lightRect)
        let dark = ScreenshotTranslationSampler.backgroundColor(in: image, pixelRect: darkRect)
        XCTAssertGreaterThan(light.red, 0.85)
        XCTAssertLessThan(dark.red, 0.25)

        let lightInk = ScreenshotTranslationContrast.foreground(on: light)
        let darkInk = ScreenshotTranslationContrast.foreground(on: dark)
        XCTAssertGreaterThanOrEqual(ScreenshotTranslationContrast.ratio(lightInk, light), 4.5)
        XCTAssertGreaterThanOrEqual(ScreenshotTranslationContrast.ratio(darkInk, dark), 4.5)
        XCTAssertLessThan(ScreenshotTranslationContrast.relativeLuminance(lightInk), 0.4)
        XCTAssertGreaterThan(ScreenshotTranslationContrast.relativeLuminance(darkInk), 0.6)
    }

    func testOverlayLeavesChinesePixelsUntouchedAndWritesTranslatedImage() throws {
        let image = try mixedImage()
        let chineseBox = CGRect(x: 0.08, y: 0.72, width: 0.40, height: 0.16)
        let englishBox = CGRect(x: 0.08, y: 0.18, width: 0.50, height: 0.16)
        let overlay = ScreenshotTranslationBlock(
            id: "b0",
            sourceText: "Get started",
            boundingBox: englishBox,
            translatedText: "开始使用"
        )
        let rendered = try XCTUnwrap(
            ScreenshotTranslationRenderer.render(image: image, overlays: [overlay], protectedChinese: [chineseBox])
        )
        XCTAssertEqual(rendered.width, image.width)
        XCTAssertEqual(rendered.height, image.height)

        let before = try XCTUnwrap(ScreenshotTranslationPixels(image))
        let after = try XCTUnwrap(ScreenshotTranslationPixels(rendered))
        let chineseRect = ScreenshotTranslationGeometry.pixelRect(
            visionBox: chineseBox, imageWidth: image.width, imageHeight: image.height
        ).integral
        var changedChinese = 0
        for y in Int(chineseRect.minY)..<Int(chineseRect.maxY) {
            for x in Int(chineseRect.minX)..<Int(chineseRect.maxX) where before.differs(from: after, x: x, y: y) {
                changedChinese += 1
            }
        }
        XCTAssertEqual(changedChinese, 0, "Chinese regions must keep original pixels")

        let englishRect = ScreenshotTranslationGeometry.pixelRect(
            visionBox: englishBox, imageWidth: image.width, imageHeight: image.height
        ).integral
        var changedEnglish = 0
        for y in Int(englishRect.minY)..<Int(englishRect.maxY) {
            for x in Int(englishRect.minX)..<Int(englishRect.maxX) where before.differs(from: after, x: x, y: y) {
                changedEnglish += 1
            }
        }
        XCTAssertGreaterThan(changedEnglish, 40, "English region should be covered by the translation overlay")
    }

    func testButtonOverlayStillDrawsTranslatedLabel() throws {
        let image = try buttonImage()
        // Tight box inside the purple button, matching a Vision line around the label.
        let overlay = ScreenshotTranslationBlock(
            id: "b0",
            sourceText: "Get started",
            boundingBox: CGRect(x: 70.0 / 220.0, y: 58.0 / 140.0, width: 80.0 / 220.0, height: 24.0 / 140.0),
            translatedText: "开始使用"
        )
        let rendered = try XCTUnwrap(ScreenshotTranslationRenderer.render(image: image, overlays: [overlay]))
        let after = try XCTUnwrap(ScreenshotTranslationPixels(rendered))
        var ink = 0
        var purple = 0
        for y in 62..<78 {
            for x in 80..<140 {
                guard let sample = after.swatch(x: x, y: y) else { continue }
                if sample.red > 0.85, sample.green > 0.85, sample.blue > 0.85 { ink += 1 }
                if sample.blue > 0.8, sample.red < 0.7, sample.green < 0.55 { purple += 1 }
            }
        }
        XCTAssertGreaterThan(ink, 20, "Translated button label should remain visible on the filled button")
        XCTAssertGreaterThan(purple, 20, "The button fill should stay the sampled purple, not the surrounding card")
    }

    func testDeepSeekBatchCodecAndFallback() async throws {
        let items = [
            DeepSeekTranslation.BatchItem(id: "b0", text: "Hello"),
            DeepSeekTranslation.BatchItem(id: "b1", text: "Save")
        ]
        let request = try DeepSeekTranslation.makeBatchRequest(items: items, apiKey: "unit-test-not-a-real-key")
        let body = try JSONDecoder().decode(DeepSeekTranslation.ChatBody.self, from: try XCTUnwrap(request.httpBody))
        XCTAssertTrue(body.messages[0].content.contains("Simplified Chinese"))
        XCTAssertTrue(body.messages[1].content.contains("\"id\":\"b0\""))
        XCTAssertEqual(body.response_format?.type, "json_object")
        XCTAssertEqual(request.timeoutInterval, DeepSeekTranslation.batchResourceTimeout)
        XCTAssertFalse(String(data: try XCTUnwrap(request.httpBody), encoding: .utf8)?.contains("unit-test-not-a-real-key") ?? true)

        let mapping = try DeepSeekTranslation.decodeBatchMapping(
            #"{"items":[{"id":"b0","translation":"你好"},{"id":"b1","translation":"保存"}]}"#,
            expectedIDs: ["b0", "b1"]
        )
        XCTAssertEqual(mapping["b0"], "你好")
        XCTAssertEqual(mapping["b1"], "保存")
        XCTAssertThrowsError(try DeepSeekTranslation.decodeBatchMapping(
            #"{"items":[{"id":"b0","translation":"你好"}]}"#,
            expectedIDs: ["b0", "b1"]
        ))
        XCTAssertThrowsError(try DeepSeekTranslation.decodeBatchMapping("not-json", expectedIDs: ["b0"]))

        let transport = BatchFallbackTransport()
        let translator = DeepSeekTranslator(transport: transport)
        let fallback = try await translator.translateBatch(items: items, apiKey: "unit-test-not-a-real-key")
        XCTAssertEqual(fallback["b0"], "你好")
        XCTAssertEqual(fallback["b1"], "保存")
        XCTAssertEqual(transport.requests.count, 3)
    }

    func testAppleOfflineScreenshotTranslationDoesNotReadKeychain() async throws {
        let defaults = try makeDefaults()
        var preferences = TranslationPreferences.standard
        preferences.engine = .apple
        preferences.save(to: defaults)
        var prepared: [String] = []
        let session = ScreenshotTranslationSession(
            recognizer: FixedLineRecognizer([
                TextRecognition.RecognizedLine(text: "Hello", boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)),
                TextRecognition.RecognizedLine(text: "产品概览", boundingBox: CGRect(x: 0.1, y: 0.7, width: 0.3, height: 0.1))
            ]),
            secrets: ThrowingSecretStore(),
            translator: DeepSeekTranslator(transport: EmptyTransport()),
            defaults: defaults,
            apple: RecordingApplePreparing { text, _, target in
                prepared.append(text)
                XCTAssertEqual(target, "zh-Hans")
                return .ready(AppleLanguagePair(sourceIdentifier: "en", targetIdentifier: "zh-Hans"))
            },
            appleOSAvailable: true
        )
        session.start(image: try solidImage())
        await session.finishCurrentWork()
        try await waitUntil { session.appleRequest != nil }
        XCTAssertEqual(prepared, ["Hello"])
        XCTAssertEqual(session.appleRequest?.text, "Hello")
        XCTAssertEqual(session.appleRequest?.batch.map(\.text), ["Hello"])
        XCTAssertEqual(session.phase, .translating(completed: 0, total: 1))
        let blockID = try XCTUnwrap(session.appleRequest?.batch.first?.id)
        session.completeAppleBatch([blockID: "你好"])
        try await waitUntil { session.phase == .idle }
        XCTAssertNil(session.appleRequest)
    }

    func testAppleOfflineScreenshotTranslationBatchesBySourceLanguage() async throws {
        let defaults = try makeDefaults()
        var preferences = TranslationPreferences.standard
        preferences.engine = .apple
        preferences.save(to: defaults)
        var preparedSources: [String?] = []
        let session = ScreenshotTranslationSession(
            recognizer: FixedLineRecognizer([
                TextRecognition.RecognizedLine(text: "Save the current document", boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.08)),
                TextRecognition.RecognizedLine(text: "これは日本語の説明です", boundingBox: CGRect(x: 0.1, y: 0.4, width: 0.4, height: 0.08)),
                TextRecognition.RecognizedLine(text: "Cancel the current operation", boundingBox: CGRect(x: 0.1, y: 0.6, width: 0.4, height: 0.08))
            ]),
            secrets: ThrowingSecretStore(),
            translator: DeepSeekTranslator(transport: EmptyTransport()),
            defaults: defaults,
            apple: RecordingApplePreparing { _, source, target in
                preparedSources.append(source)
                XCTAssertEqual(target, "zh-Hans")
                return .ready(AppleLanguagePair(sourceIdentifier: source ?? "en", targetIdentifier: "zh-Hans"))
            },
            appleOSAvailable: true
        )
        session.start(image: try solidImage())
        await session.finishCurrentWork()
        try await waitUntil { session.appleRequest != nil }
        XCTAssertEqual(session.appleRequest?.sourceIdentifier, "en")
        XCTAssertEqual(Set(session.appleRequest?.batch.map(\.text) ?? []), Set(["Save the current document", "Cancel the current operation"]))
        let english = Dictionary(uniqueKeysWithValues: (session.appleRequest?.batch ?? []).map { ($0.id, "译文") })
        session.completeAppleBatch(english)
        await session.finishCurrentWork()
        try await waitUntil { session.appleRequest?.sourceIdentifier == "ja" }
        XCTAssertEqual(session.appleRequest?.batch.map(\.text), ["これは日本語の説明です"])
        let japaneseID = try XCTUnwrap(session.appleRequest?.batch.first?.id)
        session.completeAppleBatch([japaneseID: "你好世界"])
        try await waitUntil { session.phase == .idle }
        XCTAssertEqual(preparedSources, ["en", "ja"])
        XCTAssertNil(session.appleRequest)
    }

    func testNoTranslatableTextLeavesOriginalAndReportsMessage() async throws {
        let defaults = try makeDefaults()
        var message: String?
        let session = ScreenshotTranslationSession(
            recognizer: FixedLineRecognizer([
                TextRecognition.RecognizedLine(text: "产品概览", boundingBox: CGRect(x: 0.1, y: 0.7, width: 0.3, height: 0.1)),
                TextRecognition.RecognizedLine(text: "2026", boundingBox: CGRect(x: 0.8, y: 0.1, width: 0.1, height: 0.05))
            ]),
            secrets: MemorySecretStore(),
            defaults: defaults,
            apple: RecordingApplePreparing { _, _, _ in .unavailable }
        )
        session.onMessage = { message = $0 }
        session.start(image: try solidImage())
        await session.finishCurrentWork()
        XCTAssertEqual(message, "未检测到需要翻译的非中文文案")
        XCTAssertEqual(session.phase, .idle)
    }

    func testOriginalAndTranslatedExportSelection() throws {
        var copied: NSImage?
        let original = try solidNSImage(gray: 1)
        let model = AnnotationEditorModel(image: original, onCopy: { copied = $0; return true }, onSave: { _ in true })
        XCTAssertEqual(model.exportBaseImage(), original)
        XCTAssertFalse(model.showingTranslated)

        let overlay = try solidCGImage(gray: 0.2)
        model.applyTranslatedImage(overlay)
        XCTAssertTrue(model.showingTranslated)
        XCTAssertTrue(model.canToggleTranslation)
        let translatedExport = try XCTUnwrap(model.renderedImage())
        let translatedPixels = try XCTUnwrap(ScreenshotTranslationPixels(try XCTUnwrap(ImageEncoding.cgImage(from: translatedExport))))
        XCTAssertLessThan(try XCTUnwrap(translatedPixels.swatch(x: 2, y: 2)).red, 0.3)

        model.showOriginalView()
        XCTAssertFalse(model.showingTranslated)
        let originalExport = try XCTUnwrap(model.renderedImage())
        let originalPixels = try XCTUnwrap(ScreenshotTranslationPixels(try XCTUnwrap(ImageEncoding.cgImage(from: originalExport))))
        XCTAssertGreaterThan(try XCTUnwrap(originalPixels.swatch(x: 2, y: 2)).red, 0.9)

        model.showTranslatedView()
        model.copyImage()
        let copiedImage = try XCTUnwrap(copied)
        let copiedPixels = try XCTUnwrap(ScreenshotTranslationPixels(try XCTUnwrap(ImageEncoding.cgImage(from: copiedImage))))
        XCTAssertLessThan(try XCTUnwrap(copiedPixels.swatch(x: 2, y: 2)).red, 0.3)
    }

    func testVisionReadsFixtureEnglishAndChineseLocally() async throws {
        let image = try XCTUnwrap(ScreenshotTranslationFixture.makeCGImage())
        let lines = try await VisionLineRecognizer.screenshot().recognizeLines(image)
        let joined = lines.map(\.text).joined(separator: "\n")
        XCTAssertTrue(joined.localizedCaseInsensitiveContains("summary") || joined.localizedCaseInsensitiveContains("started") || joined.localizedCaseInsensitiveContains("Upgrade"),
                      "Fixture OCR: \(joined)")
        XCTAssertTrue(joined.contains("产品") || joined.contains("中文") || joined.contains("概览"),
                      "Fixture OCR: \(joined)")
        let grouped = ScreenshotTranslationOCR.blocks(from: lines)
        XCTAssertFalse(grouped.translatable.isEmpty)
        XCTAssertFalse(grouped.keptChinese.isEmpty)

        let dictionary = [
            "Get started": "开始使用",
            "Upgrade": "升级"
        ]
        var overlays = grouped.translatable
        for index in overlays.indices {
            overlays[index].translatedText = dictionary[overlays[index].sourceText] ?? "开始使用"
        }
        let rendered = try XCTUnwrap(
            ScreenshotTranslationRenderer.render(
                image: image,
                overlays: overlays,
                protectedChinese: grouped.keptChinese.map(\.boundingBox)
            )
        )
        let after = try XCTUnwrap(ScreenshotTranslationPixels(rendered))
        var lightInk = 0
        // Interior of the purple Get started button. The white card around it must not count.
        for y in 344..<358 {
            for x in 120..<190 {
                guard let sample = after.swatch(x: x, y: y) else { continue }
                if sample.red > 0.9, sample.green > 0.9, sample.blue > 0.9 { lightInk += 1 }
            }
        }
        var darkInk = 0
        // Interior of the amber Upgrade button.
        for y in 344..<360 {
            for x in 705..<750 {
                guard let sample = after.swatch(x: x, y: y) else { continue }
                if sample.red < 0.35, sample.green < 0.35, sample.blue < 0.4 { darkInk += 1 }
            }
        }
        XCTAssertGreaterThan(lightInk, 12, "Get started should show a light label. OCR=\(lines.map { "\($0.text) \($0.boundingBox)" })")
        XCTAssertGreaterThan(darkInk, 8, "Upgrade should show a dark label. OCR=\(lines.map { "\($0.text) \($0.boundingBox)" })")
    }

    private func waitUntil(_ predicate: @escaping () -> Bool) async throws {
        for _ in 0..<50 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out waiting for translation state")
    }

    private func makeDefaults() throws -> UserDefaults {
        let name = "LumaShotTests.screenshot-translation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func cardImage() throws -> CGImage {
        try raster(width: 140, height: 140) { _, y in
            y < 70 ? (245, 245, 248, 255) : (28, 30, 38, 255)
        }
    }

    private func mixedImage() throws -> CGImage {
        let width = 400
        let height = 240
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw("产品概览", at: CGPoint(x: 36, y: 36), size: 28, in: context)
        draw("Get started", at: CGPoint(x: 36, y: 170), size: 28, in: context)
        return try XCTUnwrap(context.makeImage())
    }

    private func draw(_ text: String, at point: CGPoint, size: CGFloat, in context: CGContext) {
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: NSColor.black
        ]))
        context.saveGState()
        context.translateBy(x: point.x, y: point.y + font.ascender)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private func buttonImage() throws -> CGImage {
        try raster(width: 220, height: 140) { x, y in
            if x >= 40, x <= 180, y >= 48, y <= 92 {
                return (125, 89, 240, 255)
            }
            return (255, 255, 255, 255)
        }
    }

    private func solidImage() throws -> CGImage {
        try raster(width: 32, height: 24) { _, _ in (255, 255, 255, 255) }
    }

    private func solidCGImage(gray: CGFloat) throws -> CGImage {
        let value = UInt8((gray * 255).rounded())
        return try raster(width: 32, height: 24) { _, _ in (value, value, value, 255) }
    }

    private func solidNSImage(gray: CGFloat) throws -> NSImage {
        NSImage(cgImage: try solidCGImage(gray: gray), size: NSSize(width: 32, height: 24))
    }

    private func raster(width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) throws -> CGImage {
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let sample = pixel(x, y)
                let index = y * bytesPerRow + x * 4
                bytes[index] = sample.0
                bytes[index + 1] = sample.1
                bytes[index + 2] = sample.2
                bytes[index + 3] = sample.3
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }
}

private struct FixedLineRecognizer: TextLineRecognizing {
    let lines: [TextRecognition.RecognizedLine]
    init(_ lines: [TextRecognition.RecognizedLine]) { self.lines = lines }
    func recognizeLines(_ image: CGImage) async throws -> [TextRecognition.RecognizedLine] { lines }
}

private struct RecordingApplePreparing: ScreenshotApplePreparing {
    let handler: (String, String?, String) async -> AppleTranslationPrep
    init(_ handler: @escaping (String, String?, String) async -> AppleTranslationPrep) {
        self.handler = handler
    }
    func prepare(text: String, sourceIdentifier: String?, targetIdentifier: String) async -> AppleTranslationPrep {
        await handler(text, sourceIdentifier, targetIdentifier)
    }
}

private final class BatchFallbackTransport: TranslationTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URLRequest] = []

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
            content = "not-a-mapping"
        } else if body.contains("Hello") {
            content = "你好"
        } else {
            content = "保存"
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

private final class EmptyTransport: TranslationTransport, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        XCTFail("Apple screenshot translation must not send network requests")
        throw DeepSeekClientError.transport
    }
}

private final class MemorySecretStore: SecretStoring, @unchecked Sendable {
    var values: [String: String] = [:]
    func secret(service: String, account: String) throws -> String? { values["\(service)\n\(account)"] }
    func setSecret(_ secret: String, service: String, account: String) throws {
        values["\(service)\n\(account)"] = secret
    }
    func removeSecret(service: String, account: String) throws { values["\(service)\n\(account)"] = nil }
}

private struct ThrowingSecretStore: SecretStoring {
    func secret(service: String, account: String) throws -> String? {
        throw KeychainError.unexpectedStatus(errSecAuthFailed)
    }
    func setSecret(_ secret: String, service: String, account: String) throws {
        throw KeychainError.unexpectedStatus(errSecAuthFailed)
    }
    func removeSecret(service: String, account: String) throws {
        throw KeychainError.unexpectedStatus(errSecAuthFailed)
    }
}
