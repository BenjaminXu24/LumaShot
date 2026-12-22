import AppKit
import CoreGraphics
import ScreenCaptureKit

/// One frozen display capture used by the selection overlay.
/// The original stays at native Retina pixels; `dimmed` is computed once.
struct FrozenScreenFrame {
    let displayID: CGDirectDisplayID
    let image: CGImage
    let dimmed: CGImage
    let scale: CGFloat
    let pointSize: CGSize

    var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }

    init?(displayID: CGDirectDisplayID, image: CGImage, scale: CGFloat, pointSize: CGSize, dimAlpha: CGFloat = SelectionChrome.dimAlpha) {
        guard image.width > 0, image.height > 0, let dimmed = Self.makeDimmed(image, alpha: dimAlpha) else { return nil }
        self.displayID = displayID
        self.image = image
        self.dimmed = dimmed
        self.scale = max(scale, 1)
        self.pointSize = pointSize
    }

    /// Local AppKit coordinates (origin bottom-left of this screen) → top-left pixel crop.
    func crop(localRect: CGRect) -> CGImage? {
        let crop = SelectionGeometry.pixelCropRect(
            localRect: localRect,
            pointSize: pointSize,
            imageSize: pixelSize
        )
        guard crop.width >= 1, crop.height >= 1 else { return nil }
        return image.cropping(to: crop)
    }

    static func makeDimmed(_ image: CGImage, alpha: CGFloat) -> CGImage? {
        let width = image.width
        let height = image.height
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.interpolationQuality = .none
        context.draw(image, in: bounds)
        context.setFillColor(CGColor(gray: 0, alpha: alpha))
        context.fill(bounds)
        return context.makeImage()
    }
}

enum SelectionChrome {
    /// Darker than the previous 0.38 live veil so the undimmed selection reads clearly.
    static let dimAlpha: CGFloat = 0.46
    static let borderWidth: CGFloat = 2
    static let handleSize: CGFloat = 8
    static let handleStroke: CGFloat = 1.5
    static let sizeLabelHeight: CGFloat = 22
    static let sizeLabelMinWidth: CGFloat = 78
    static let magnifierSize: CGFloat = 108
    static let magnifierZoom: CGFloat = 8
    static let accent = NSColor(srgbRed: 0.46, green: 0.36, blue: 0.91, alpha: 1)
}

enum SelectionGeometry {
    static func normalized(_ a: CGPoint, _ b: CGPoint, in bounds: CGRect) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).intersection(bounds)
    }

    static func pixelSize(of localRect: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        (max(0, Int((localRect.width * scale).rounded())), max(0, Int((localRect.height * scale).rounded())))
    }

    /// Converts a bottom-left local rect into a top-left pixel crop, clamped to the bitmap.
    static func pixelCropRect(localRect: CGRect, pointSize: CGSize, imageSize: CGSize) -> CGRect {
        guard pointSize.width > 0, pointSize.height > 0, imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let scaleX = imageSize.width / pointSize.width
        let scaleY = imageSize.height / pointSize.height
        let x = localRect.minX * scaleX
        let y = (pointSize.height - localRect.maxY) * scaleY
        let width = localRect.width * scaleX
        let height = localRect.height * scaleY
        let crop = CGRect(x: x, y: y, width: width, height: height).integral
        return crop.intersection(CGRect(origin: .zero, size: imageSize))
    }

    static func handleRects(for selection: CGRect, size: CGFloat = SelectionChrome.handleSize) -> [CGRect] {
        let half = size / 2
        return [
            CGPoint(x: selection.minX, y: selection.minY),
            CGPoint(x: selection.maxX, y: selection.minY),
            CGPoint(x: selection.minX, y: selection.maxY),
            CGPoint(x: selection.maxX, y: selection.maxY),
            CGPoint(x: selection.midX, y: selection.minY),
            CGPoint(x: selection.midX, y: selection.maxY),
            CGPoint(x: selection.minX, y: selection.midY),
            CGPoint(x: selection.maxX, y: selection.midY)
        ].map { CGRect(x: $0.x - half, y: $0.y - half, width: size, height: size) }
    }

    static func sizeLabelRect(selection: CGRect, bounds: CGRect, textWidth: CGFloat) -> CGRect {
        let width = max(SelectionChrome.sizeLabelMinWidth, textWidth + 16)
        let height = SelectionChrome.sizeLabelHeight
        var x = selection.midX - width / 2
        var y = selection.maxY + 8
        if y + height > bounds.maxY - 8 { y = selection.minY - height - 8 }
        x = min(max(x, bounds.minX + 8), bounds.maxX - width - 8)
        y = min(max(y, bounds.minY + 8), bounds.maxY - height - 8)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func magnifierRect(cursor: CGPoint, bounds: CGRect) -> CGRect {
        let size = SelectionChrome.magnifierSize
        var origin = CGPoint(x: cursor.x + 18, y: cursor.y + 18)
        if origin.x + size > bounds.maxX - 8 { origin.x = cursor.x - size - 18 }
        if origin.y + size > bounds.maxY - 8 { origin.y = cursor.y - size - 18 }
        origin.x = min(max(origin.x, bounds.minX + 8), bounds.maxX - size - 8)
        origin.y = min(max(origin.y, bounds.minY + 8), bounds.maxY - size - 8)
        return CGRect(origin: origin, size: CGSize(width: size, height: size))
    }

    static func dirtyRect(previous: CGRect, next: CGRect, cursor: CGPoint?, bounds: CGRect) -> CGRect {
        var dirty = previous.union(next).insetBy(dx: -18, dy: -36)
        if let cursor {
            dirty = dirty.union(magnifierRect(cursor: cursor, bounds: bounds).insetBy(dx: -4, dy: -4))
        }
        if dirty.isNull || dirty.isEmpty { return bounds }
        return dirty.intersection(bounds)
    }
}

enum CaptureTiming {
    /// One WindowServer frame after ordering LumaShot windows out.
    static let compositorSettleMilliseconds = 32
    static let overlayDismissMilliseconds = 32

    static func preferenceDelayNanoseconds(_ seconds: Int) -> UInt64 {
        UInt64(max(0, seconds)) * 1_000_000_000
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

/// Still capture used to freeze each display before the selection overlay.
enum FrozenDisplayCapture {
    enum Failure: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let message): return message }
        }
    }

    @MainActor
    static func captureAll(content: SCShareableContent) async throws -> [CGDirectDisplayID: FrozenScreenFrame] {
        var frames: [CGDirectDisplayID: FrozenScreenFrame] = [:]
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID else { continue }
            let image = try await captureImage(content: content, screen: screen, rect: screen.frame)
            if let frame = FrozenScreenFrame(
                displayID: displayID,
                image: image,
                scale: screen.backingScaleFactor,
                pointSize: screen.frame.size
            ) {
                frames[displayID] = frame
            }
        }
        guard !frames.isEmpty else { throw Failure.message("无法冻结当前屏幕画面，请重试。") }
        return frames
    }

    @MainActor
    static func captureImage(content: SCShareableContent, screen: NSScreen, rect: CGRect) async throws -> CGImage {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else {
            throw Failure.message("所选显示器已断开，请重新选择截图区域。")
        }
        let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let quartzRect = CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        config.sourceRect = quartzRect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = max(1, Int(rect.width * scale))
        config.height = max(1, Int(rect.height * scale))
        config.showsCursor = false
        config.scalesToFit = false
        config.shouldBeOpaque = true
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
