import AppKit
import CoreGraphics
import CoreText
import Foundation

struct ScreenshotTranslationSwatch: Equatable {
    var red: CGFloat
    var green: CGFloat
    var blue: CGFloat

    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

enum ScreenshotTranslationGeometry {
    /// Vision boxes are normalized with a bottom-left origin. Overlay drawing uses
    /// top-left pixel coordinates of the `CGImage`, including Retina 2x/3x buffers.
    static func pixelRect(visionBox: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect {
        let width = CGFloat(imageWidth)
        let height = CGFloat(imageHeight)
        let x = visionBox.minX * width
        let y = (1 - visionBox.maxY) * height
        return CGRect(x: x, y: y, width: visionBox.width * width, height: visionBox.height * height)
    }
}

enum ScreenshotTranslationContrast {
    static let minimumRatio: CGFloat = 4.5
    static let darkInk = ScreenshotTranslationSwatch(red: 0.12, green: 0.13, blue: 0.16)
    static let lightInk = ScreenshotTranslationSwatch(red: 0.97, green: 0.97, blue: 0.98)

    static func relativeLuminance(_ swatch: ScreenshotTranslationSwatch) -> CGFloat {
        func channel(_ value: CGFloat) -> CGFloat {
            let clamped = min(max(value, 0), 1)
            return clamped <= 0.04045 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(swatch.red) + 0.7152 * channel(swatch.green) + 0.0722 * channel(swatch.blue)
    }

    static func ratio(_ lhs: ScreenshotTranslationSwatch, _ rhs: ScreenshotTranslationSwatch) -> CGFloat {
        let first = relativeLuminance(lhs)
        let second = relativeLuminance(rhs)
        let lighter = max(first, second)
        let darker = min(first, second)
        return (lighter + 0.05) / (darker + 0.05)
    }

    static func foreground(on background: ScreenshotTranslationSwatch) -> ScreenshotTranslationSwatch {
        let darkRatio = ratio(darkInk, background)
        let lightRatio = ratio(lightInk, background)
        if darkRatio >= minimumRatio, darkRatio >= lightRatio { return darkInk }
        if lightRatio >= minimumRatio { return lightInk }
        let black = ScreenshotTranslationSwatch(red: 0, green: 0, blue: 0)
        let white = ScreenshotTranslationSwatch(red: 1, green: 1, blue: 1)
        return ratio(black, background) >= ratio(white, background) ? black : white
    }
}

enum ScreenshotTranslationSampler {
    /// Samples a ring just outside the text box, drops channel extremes, then takes the median.
    static func backgroundColor(in image: CGImage, pixelRect: CGRect) -> ScreenshotTranslationSwatch {
        guard let buffer = ScreenshotTranslationPixels(image) else {
            return ScreenshotTranslationSwatch(red: 1, green: 1, blue: 1)
        }
        return backgroundColor(in: buffer, pixelRect: pixelRect)
    }

    static func backgroundColor(in buffer: ScreenshotTranslationPixels, pixelRect: CGRect) -> ScreenshotTranslationSwatch {
        let bounds = CGRect(x: 0, y: 0, width: buffer.width, height: buffer.height)
        let box = pixelRect.integral.intersection(bounds)
        guard box.width >= 1, box.height >= 1 else {
            return ScreenshotTranslationSwatch(red: 1, green: 1, blue: 1)
        }
        let outset = box.insetBy(dx: -3, dy: -3).intersection(bounds)
        var samples: [ScreenshotTranslationSwatch] = []
        let stepX = max(1, Int(outset.width / 24))
        let stepY = max(1, Int(outset.height / 24))
        var y = Int(outset.minY)
        while y < Int(outset.maxY) {
            var x = Int(outset.minX)
            while x < Int(outset.maxX) {
                let point = CGPoint(x: x, y: y)
                let onOuterRing = !box.insetBy(dx: 1, dy: 1).contains(point)
                if onOuterRing, let sample = buffer.swatch(x: x, y: y) {
                    samples.append(sample)
                }
                x += stepX
            }
            y += stepY
        }
        if samples.isEmpty {
            if let fallback = buffer.swatch(x: Int(box.midX), y: Int(box.minY)) { return fallback }
            return ScreenshotTranslationSwatch(red: 1, green: 1, blue: 1)
        }
        return medianAfterTrim(samples)
    }

    static func medianAfterTrim(_ samples: [ScreenshotTranslationSwatch]) -> ScreenshotTranslationSwatch {
        guard !samples.isEmpty else { return ScreenshotTranslationSwatch(red: 1, green: 1, blue: 1) }
        let trim = samples.count >= 10 ? max(1, samples.count / 10) : 0
        func median(_ values: [CGFloat]) -> CGFloat {
            let sorted = values.sorted()
            let sliced = trim > 0 && sorted.count > trim * 2 ? Array(sorted.dropFirst(trim).dropLast(trim)) : sorted
            return sliced[sliced.count / 2]
        }
        return ScreenshotTranslationSwatch(
            red: median(samples.map(\.red)),
            green: median(samples.map(\.green)),
            blue: median(samples.map(\.blue))
        )
    }
}

enum ScreenshotTranslationRenderer {
    static let overlayPadding: CGFloat = 3

    static func render(
        image: CGImage,
        overlays: [ScreenshotTranslationBlock],
        protectedChinese: [CGRect] = []
    ) -> CGImage? {
        guard image.width > 0, image.height > 0 else { return nil }
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.translateBy(x: 0, y: CGFloat(image.height))
        context.scaleBy(x: 1, y: -1)

        let protected = protectedChinese.map {
            ScreenshotTranslationGeometry.pixelRect(visionBox: $0, imageWidth: image.width, imageHeight: image.height)
        }
        let pixels = ScreenshotTranslationPixels(image)

        for overlay in overlays {
            guard let translated = overlay.translatedText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !translated.isEmpty else { continue }
            let pixel = ScreenshotTranslationGeometry.pixelRect(
                visionBox: overlay.boundingBox,
                imageWidth: image.width,
                imageHeight: image.height
            )
            drawOverlay(
                text: translated,
                pixelRect: pixel,
                source: image,
                pixels: pixels,
                protected: protected,
                in: context
            )
        }
        return context.makeImage()
    }

    private static func drawOverlay(
        text: String,
        pixelRect: CGRect,
        source: CGImage,
        pixels: ScreenshotTranslationPixels?,
        protected: [CGRect],
        in context: CGContext
    ) {
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        var cover = pixelRect.insetBy(dx: -overlayPadding, dy: -overlayPadding).intersection(bounds)
        let originalCover = cover
        cover = avoidProtected(cover, protected: protected, bounds: bounds)
        if cover.width < originalCover.width * 0.6 || cover.height < originalCover.height * 0.6 {
            cover = originalCover
        }
        guard cover.width >= 2, cover.height >= 2 else { return }

        let background: ScreenshotTranslationSwatch
        if let pixels {
            background = ScreenshotTranslationSampler.backgroundColor(in: pixels, pixelRect: pixelRect)
        } else {
            background = ScreenshotTranslationSampler.backgroundColor(in: source, pixelRect: pixelRect)
        }
        let foreground = ScreenshotTranslationContrast.foreground(on: background)
        let radius = min(8, min(cover.width, cover.height) / 4)
        context.saveGState()
        context.setFillColor(background.nsColor.cgColor)
        context.addPath(CGPath(roundedRect: cover, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()
        context.restoreGState()

        drawFittedText(text, in: cover.insetBy(dx: 3, dy: 2), color: foreground.nsColor, context: context)
    }

    private static func avoidProtected(_ cover: CGRect, protected: [CGRect], bounds: CGRect) -> CGRect {
        var result = cover
        for region in protected where result.intersects(region) {
            if region.minX >= result.midX {
                result.size.width = max(2, region.minX - result.minX - 1)
            } else if region.maxX <= result.midX {
                let delta = region.maxX + 1 - result.minX
                result.origin.x += delta
                result.size.width = max(2, result.width - delta)
            } else if region.minY >= result.midY {
                result.size.height = max(2, region.minY - result.minY - 1)
            } else if region.maxY <= result.midY {
                let delta = region.maxY + 1 - result.minY
                result.origin.y += delta
                result.size.height = max(2, result.height - delta)
            }
        }
        return result.intersection(bounds)
    }

    private static func drawFittedText(_ text: String, in rect: CGRect, color: NSColor, context: CGContext) {
        guard rect.width >= 4, rect.height >= 4 else { return }
        let maximum = min(max(rect.height * 0.72, 10), 42)
        let minimum: CGFloat = 9
        var frame = textFrame(text, size: maximum, in: rect, color: color)
        if frame == nil {
            var low = minimum
            var high = maximum
            var best: CTFrame?
            if let minimumFrame = textFrame(text, size: minimum, in: rect, color: color) {
                best = minimumFrame
                while high - low > 0.4 {
                    let mid = (low + high) / 2
                    if let candidate = textFrame(text, size: mid, in: rect, color: color) {
                        best = candidate
                        low = mid
                    } else {
                        high = mid
                    }
                }
            }
            frame = best
        }
        context.saveGState()
        context.textMatrix = .identity
        context.translateBy(x: 0, y: rect.maxY + rect.minY)
        context.scaleBy(x: 1, y: -1)
        if let frame {
            CTFrameDraw(frame, context)
        } else {
            drawLineFallback(text, size: minimum, in: rect, color: color, context: context)
        }
        context.restoreGState()
    }

    /// `CTFramesetterSuggestFrameSize` can report that a string fits when
    /// `CTFramesetterCreateFrame` then lays out zero lines. Button labels are
    /// short and their Vision boxes are only a few pixels taller than the
    /// glyphs, so the frame itself is the fit test.
    private static func textFrame(_ text: String, size: CGFloat, in rect: CGRect, color: NSColor) -> CTFrame? {
        let attributed = attributedText(text, size: size, color: color)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: attributed.length), path, nil)
        let visible = CTFrameGetVisibleStringRange(frame)
        guard visible.length == attributed.length, (CTFrameGetLines(frame) as NSArray).count > 0 else { return nil }
        return frame
    }

    private static func drawLineFallback(_ text: String, size: CGFloat, in rect: CGRect, color: NSColor, context: CGContext) {
        let line = CTLineCreateWithAttributedString(attributedText(text, size: size, color: color))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let y = rect.minY + max(0, (rect.height - (ascent + descent)) / 2) + descent
        context.textPosition = CGPoint(x: rect.minX, y: y)
        CTLineDraw(line, context)
    }

    private static func attributedText(_ text: String, size: CGFloat, color: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .left
        return NSAttributedString(string: text, attributes: [
            .font: chineseFont(size: size),
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ])
    }

    static func chineseFont(size: CGFloat) -> NSFont {
        NSFont(name: "PingFangSC-Medium", size: size)
            ?? NSFont(name: "PingFang SC", size: size)
            ?? NSFont.systemFont(ofSize: size, weight: .medium)
    }
}

struct ScreenshotTranslationPixels {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let bytes: [UInt8]

    init?(_ image: CGImage) {
        let pixelWidth = image.width
        let pixelHeight = image.height
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let rowBytes = pixelWidth * 4
        var data = [UInt8](repeating: 0, count: rowBytes * pixelHeight)
        let drawn = data.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: rowBytes,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            return true
        }
        guard drawn else { return nil }
        width = pixelWidth
        height = pixelHeight
        bytesPerRow = rowBytes
        bytes = data
    }

    func swatch(x: Int, y: Int) -> ScreenshotTranslationSwatch? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let index = y * bytesPerRow + x * 4
        return ScreenshotTranslationSwatch(
            red: CGFloat(bytes[index]) / 255,
            green: CGFloat(bytes[index + 1]) / 255,
            blue: CGFloat(bytes[index + 2]) / 255
        )
    }

    func differs(from other: ScreenshotTranslationPixels, x: Int, y: Int) -> Bool {
        guard let lhs = swatch(x: x, y: y), let rhs = other.swatch(x: x, y: y) else { return true }
        return abs(lhs.red - rhs.red) > 0.01 || abs(lhs.green - rhs.green) > 0.01 || abs(lhs.blue - rhs.blue) > 0.01
    }
}
