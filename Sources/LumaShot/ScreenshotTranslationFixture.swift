import AppKit

/// Synthetic mixed Chinese/English screenshot used by tests and preview evidence.
enum ScreenshotTranslationFixture {
    static let pixelWidth = 1280
    static let pixelHeight = 800

    static func makeImage() -> NSImage {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: pixelWidth * 4,
            bitsPerPixel: 32
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight).fill()

        let ink = NSColor(srgbRed: 0.14, green: 0.15, blue: 0.20, alpha: 1)
        let muted = NSColor(srgbRed: 0.38, green: 0.39, blue: 0.45, alpha: 1)
        draw("产品概览", x: 64, y: 720, size: 36, weight: .semibold, color: ink)
        draw("这是一段需要原样保留的中文说明。", x: 64, y: 676, size: 18, color: muted)

        // Light card with English copy.
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: 64, y: 390, width: 540, height: 250), xRadius: 18, yRadius: 18).fill()
        draw("Weekly summary", x: 92, y: 580, size: 26, weight: .semibold, color: ink)
        draw("Your workspace is ready.", x: 92, y: 540, size: 18, color: muted)
        draw("Invite teammates to review the latest draft.", x: 92, y: 508, size: 16, color: muted)
        NSColor(srgbRed: 0.49, green: 0.35, blue: 0.94, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 92, y: 430, width: 148, height: 44), xRadius: 12, yRadius: 12).fill()
        draw("Get started", x: 112, y: 442, size: 16, weight: .semibold, color: .white)

        // Dark card with English copy.
        NSColor(srgbRed: 0.13, green: 0.14, blue: 0.18, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 640, y: 390, width: 576, height: 250), xRadius: 18, yRadius: 18).fill()
        draw("Storage almost full", x: 668, y: 580, size: 26, weight: .semibold, color: .white)
        draw("Upgrade to keep syncing files.", x: 668, y: 540, size: 18, color: NSColor(srgbRed: 0.82, green: 0.84, blue: 0.88, alpha: 1))
        NSColor(srgbRed: 0.98, green: 0.72, blue: 0.22, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 668, y: 430, width: 132, height: 44), xRadius: 12, yRadius: 12).fill()
        draw("Upgrade", x: 694, y: 442, size: 16, weight: .semibold, color: NSColor(srgbRed: 0.16, green: 0.13, blue: 0.08, alpha: 1))

        draw("底部中文脚注保持不变", x: 64, y: 72, size: 18, weight: .medium, color: ink)
        draw("2026", x: 1140, y: 72, size: 18, color: muted)

        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: pixelWidth, height: pixelHeight))
        image.addRepresentation(bitmap)
        return image
    }

    static func makeCGImage() -> CGImage? {
        ImageEncoding.cgImage(from: makeImage())
    }

    /// Use the same mixed-language image in a new process for each first-use
    /// sample. The second call also checks reuse between OCR and translation.
    @MainActor
    static func benchmarkOCR() async throws {
        enum Failure: Error { case missingFixture, missingText, cacheMismatch }
        guard let image = makeCGImage() else { throw Failure.missingFixture }
        let start = ProcessInfo.processInfo.systemUptime
        let first = try await VisionTextRecognizer().read(image)
        let split = ProcessInfo.processInfo.systemUptime
        let lines = try await VisionLineRecognizer.screenshot().recognizeLines(image)
        let end = ProcessInfo.processInfo.systemUptime
        print(String(format: "OCR first=%.1fms repeat=%.1fms reader=%@ lines=%d",
                     (split - start) * 1000, (end - split) * 1000, first.isQuick ? "local" : "vision", lines.count))
        guard first.text.contains("产品"), first.text.localizedCaseInsensitiveContains("summary") else {
            throw Failure.missingText
        }
        guard TextRecognition.transcript(lines) == first.text, VisionLineCache.ocrWork().cacheHits == 1 else {
            throw Failure.cacheMismatch
        }
    }

    private static func draw(
        _ string: String,
        x: CGFloat,
        y: CGFloat,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        color: NSColor
    ) {
        (string as NSString).draw(
            at: NSPoint(x: x, y: y),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: color
            ]
        )
    }
}
