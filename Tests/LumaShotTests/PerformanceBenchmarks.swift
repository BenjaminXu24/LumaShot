import AppKit
import XCTest
@testable import LumaShot

/// Loose upper bounds so a large regression fails CI. Absolute numbers are
/// printed for before/after comparison and are not a substitute for device traces.
final class PerformanceBenchmarks: XCTestCase {
    func testStitcherAppendBudget() throws {
        let width = 1440
        let viewport = 900
        let source = makePattern(width: width, height: 3600)
        let first = try XCTUnwrap(source.cropping(to: CGRect(x: 0, y: 0, width: width, height: viewport)))
        let stitcher = try XCTUnwrap(ImageStitcher(firstImage: first))
        let start = CFAbsoluteTimeGetCurrent()
        for offset in [420, 840, 1260, 1680] {
            let frame = try XCTUnwrap(source.cropping(to: CGRect(x: 0, y: offset, width: width, height: viewport)))
            XCTAssertEqual(stitcher.append(frame), .appended(addedPixels: 420, totalHeight: viewport + offset))
        }
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        print(String(format: "PERF stitcher.append 4x %dx%d: %.2f ms", width, viewport, elapsed))
        // Debug CI is unoptimized. macos-15 ARM measured 1447 ms and Intel 2198 ms
        // for this path; the -O local baseline is ~6 ms. Keep a hang detector.
        XCTAssertLessThan(elapsed, 8_000, "Scroll stitching should stay under 8 s even on Debug Intel CI")
    }

    func testAnnotationRenderBudget() throws {
        let image = NSImage(cgImage: makePattern(width: 2880, height: 1800), size: NSSize(width: 1440, height: 900))
        var annotations: [EditorAnnotation] = []
        for i in 0..<24 {
            let x = CGFloat(40 + (i % 6) * 400)
            let y = CGFloat(40 + (i / 6) * 400)
            annotations.append(EditorAnnotation(tool: .rectangle, points: [CGPoint(x: x, y: y), CGPoint(x: x + 180, y: y + 120)],
                                                color: .systemPurple, lineWidth: 6))
        }
        annotations.append(EditorAnnotation(tool: .mosaic, points: [CGPoint(x: 200, y: 200), CGPoint(x: 900, y: 700)],
                                            color: .black, lineWidth: 4))
        let start = CFAbsoluteTimeGetCurrent()
        XCTAssertNotNil(AnnotationRenderer.renderedCGImage(image: image, annotations: annotations))
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        print(String(format: "PERF annotation.render 2880x1800: %.2f ms", elapsed))
        XCTAssertLessThan(elapsed, 500)
    }

    func testFrozenDimBudget() throws {
        let image = makePattern(width: 2880, height: 1800)
        let start = CFAbsoluteTimeGetCurrent()
        let dimmed = try XCTUnwrap(FrozenScreenFrame.makeDimmed(image, alpha: SelectionChrome.dimAlpha))
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        print(String(format: "PERF freeze.dim 2880x1800: %.2f ms", elapsed))
        XCTAssertEqual(dimmed.width, 2880)
        XCTAssertLessThan(elapsed, 500)
    }

    private func makePattern(width: Int, height: Int) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                var value = UInt32(x) &* 747_796_405 &+ UInt32(y) &* 2_891_336_453 &+ 1
                value = ((value >> ((value >> 28) + 4)) ^ value) &* 277_803_737
                value = (value >> 22) ^ value
                let p = (y * width + x) * 4
                pixels[p] = UInt8(truncatingIfNeeded: value)
                pixels[p + 1] = UInt8(truncatingIfNeeded: value >> 8)
                pixels[p + 2] = UInt8(truncatingIfNeeded: value >> 16)
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }
}
