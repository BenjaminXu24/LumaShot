import AppKit
import XCTest
@testable import LumaShot

final class SelectionGeometryTests: XCTestCase {
    func testPixelCropUsesTopLeftOriginAndRetinaScale() {
        let crop = SelectionGeometry.pixelCropRect(
            localRect: CGRect(x: 10, y: 20, width: 40, height: 30),
            pointSize: CGSize(width: 100, height: 80),
            imageSize: CGSize(width: 200, height: 160)
        )
        XCTAssertEqual(crop, CGRect(x: 20, y: 60, width: 80, height: 60))
    }

    func testPixelCropClampsToBitmapBounds() {
        let crop = SelectionGeometry.pixelCropRect(
            localRect: CGRect(x: -8, y: -4, width: 200, height: 200),
            pointSize: CGSize(width: 100, height: 80),
            imageSize: CGSize(width: 200, height: 160)
        )
        XCTAssertEqual(crop, CGRect(x: 0, y: 0, width: 200, height: 160))
    }

    func testPixelSizeRoundsRetinaPoints() {
        let size = SelectionGeometry.pixelSize(of: CGRect(x: 0, y: 0, width: 100.4, height: 50.6), scale: 2)
        XCTAssertEqual(size.width, 201)
        XCTAssertEqual(size.height, 101)
    }

    func testFrozenCropKeepsTheSelectedPixels() throws {
        let image = makeSplitImage(width: 200, height: 160)
        let frame = try XCTUnwrap(FrozenScreenFrame(
            displayID: 1,
            image: image,
            scale: 2,
            pointSize: CGSize(width: 100, height: 80)
        ))
        let cropped = try XCTUnwrap(frame.crop(localRect: CGRect(x: 0, y: 40, width: 100, height: 40)))
        XCTAssertEqual(cropped.width, 200)
        XCTAssertEqual(cropped.height, 80)
        let pixels = pixelBytes(cropped)
        // Top half of the source is red; the crop of the upper 40 points is that band.
        XCTAssertGreaterThan(pixels[0], 240)
        XCTAssertLessThan(pixels[1], 20)
        XCTAssertEqual(frame.dimmed.width, 200)
        XCTAssertEqual(frame.dimmed.height, 160)
        let dimmed = pixelBytes(frame.dimmed)
        XCTAssertLessThan(dimmed[0], pixels[0], "Dimmed freeze must darken the original pixels")
    }

    func testCaptureTimingDropsTheHardcodedPad() {
        XCTAssertEqual(CaptureTiming.preferenceDelayNanoseconds(0), 0)
        XCTAssertEqual(CaptureTiming.preferenceDelayNanoseconds(3), 3_000_000_000)
        XCTAssertEqual(CaptureTiming.compositorSettleMilliseconds, 32)
        XCTAssertLessThan(CaptureTiming.compositorSettleMilliseconds, 150)
    }

    func testSizeLabelStaysInsideTheScreen() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let nearTop = SelectionGeometry.sizeLabelRect(
            selection: CGRect(x: 20, y: 260, width: 80, height: 30),
            bounds: bounds,
            textWidth: 70
        )
        XCTAssertLessThanOrEqual(nearTop.maxY, bounds.maxY - 8)
        XCTAssertGreaterThanOrEqual(nearTop.minX, bounds.minX + 8)
    }

    private func makeSplitImage(width: Int, height: Int) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4
                if y < height / 2 {
                    pixels[p] = 255
                } else {
                    pixels[p + 2] = 255
                }
                pixels[p + 3] = 255
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }

    private func pixelBytes(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }
}
