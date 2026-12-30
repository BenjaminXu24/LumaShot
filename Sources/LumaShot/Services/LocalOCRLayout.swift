import CoreGraphics
import CoreML
import Foundation

/// Geometry here is in top-left, original pixels. Only the final result is
/// converted to Vision's normalized bottom-left coordinates.
@available(macOS 15, *)
enum LocalOCRLayout {
    static func regions(in image: CGImage) -> [CGRect] {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard max(image.width, image.height) > 1500 else { return [bounds] }

        // A few lines in the corner of a 5K screen disappear at 960px. Trim
        // featureless margins using a small luminance preview before tiling.
        let sample = max(2, Int(ceil(Double(max(image.width, image.height)) / 1600)))
        let w = max(1, image.width / sample), h = max(1, image.height / sample)
        var area = bounds
        if let context = gray(image, width: w, height: h), let pixels = context.data?.assumingMemoryBound(to: UInt8.self) {
            var x0 = w, y0 = h, x1 = 0, y1 = 0
            for y in 1..<h {
                for x in 1..<w {
                    let i = y * w + x
                    let v = Int(pixels[i])
                    if abs(v - Int(pixels[i - 1])) > 10 || abs(v - Int(pixels[i - w])) > 10 {
                        x0 = min(x0, x); x1 = max(x1, x)
                        y0 = min(y0, y); y1 = max(y1, y)
                    }
                }
            }
            // Check featureless screens once instead of running every tile.
            guard x0 <= x1, y0 <= y1 else { return [bounds] }
            let scale = CGAffineTransform(scaleX: bounds.width / CGFloat(w), y: bounds.height / CGFloat(h))
            area = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
                .applying(scale).insetBy(dx: -40, dy: -40).integral.intersection(bounds)
        }
        if max(area.width, area.height) <= 1600 { return [area] }
        return OCRTileFallback.tiles(width: Int(area.width), height: Int(area.height))
            .map { $0.offsetBy(dx: area.minX, dy: area.minY) }
    }

    /// Grow connected text cores in the detector map, then undo the inset
    /// around each core. The map is padded only on the right and bottom.
    static func boxes(_ probabilities: MLMultiArray, region: CGRect) -> [CGRect] {
        let side = 960
        let scale = max(region.width, region.height) / CGFloat(side)
        return probabilities.withUnsafeBufferPointer(ofType: Float.self) { values in
            var seen = [Bool](repeating: false, count: values.count)
            var boxes: [CGRect] = []
            var stack: [Int] = []
            for seed in values.indices where !seen[seed] && values[seed] > 0.55 {
                stack.append(seed)
                seen[seed] = true
                var x0 = side, y0 = side, x1 = 0, y1 = 0
                while let i = stack.popLast() {
                    let x = i % side, y = i / side
                    x0 = min(x0, x); x1 = max(x1, x)
                    y0 = min(y0, y); y1 = max(y1, y)
                    for j in [i - 1, i + 1, i - side, i + side] {
                        guard j >= 0, j < values.count, !seen[j], values[j] >= 0.3,
                              abs(j % side - x) <= 1 else { continue }
                        seen[j] = true
                        stack.append(j)
                    }
                }
                guard x1 - x0 >= 4, y1 - y0 >= 2 else { continue }
                let core = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
                let pad = core.height * 0.7
                let box = core.insetBy(dx: -pad, dy: -pad)
                    .applying(CGAffineTransform(scaleX: scale, y: scale))
                    .offsetBy(dx: region.minX, dy: region.minY).integral.intersection(region)
                if box.width >= 3 && box.height >= 3 { boxes.append(box) }
            }
            return boxes
        }
    }

    /// Detect first and read from original pixels only once. A sentence
    /// crossing a tile seam otherwise contributes two different, truncated
    /// strings that text-based deduplication cannot match.
    static func collect(_ candidates: [CGRect], into boxes: inout [CGRect]) {
        let earlier = boxes.count
        for box in candidates {
            let match = boxes.indices.first { index in
                let other = boxes[index]
                let overlap = other.intersection(box)
                guard !overlap.isNull else { return false }
                let height = min(box.height, other.height)
                let width = min(box.width, other.width)
                guard overlap.height >= height * 0.66,
                      abs(box.midY - other.midY) < max(box.height, other.height) * 0.42 else { return false }
                // Within a single tile only join an isolated glyph whose
                // expanded box intrudes well into the rest of the word.
                if width <= height * 1.35 && overlap.width >= height * 0.32 { return true }
                let seam = CGFloat(OCRTileFallback.overlap)
                return index < earlier && overlap.width >= min(width * 0.55, seam * 0.45)
            }
            if let match {
                boxes[match] = boxes[match].union(box)
            } else {
                boxes.append(box)
            }
        }
    }

    /// The reader has 40 CTC time steps. Split long lines at the widest
    /// inter-word gap near their center instead of squeezing away characters.
    static func split(_ crop: CGImage) -> (left: CGImage, right: CGImage, spaced: Bool)? {
        let w = crop.width, h = crop.height
        guard w > h * 9, let context = gray(crop, width: w, height: h),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var gap = 0, best = 0, cut = w / 2
        for x in (w / 3)..<(2 * w / 3) {
            var low = UInt8.max, high = UInt8.min
            for y in (h / 6)..<(h - h / 6) {
                let value = pixels[y * w + x]
                low = min(low, value); high = max(high, value)
            }
            gap = high - low < 42 ? gap + 1 : 0
            let mid = x + 1 - gap / 2
            if gap > best || (gap == best && abs(mid - w / 2) < abs(cut - w / 2)) {
                cut = mid; best = gap
            }
        }
        let pad = min(best / 2, max(1, h / 9))
        guard let left = crop.cropping(to: CGRect(x: 0, y: 0, width: cut + pad, height: h)),
              let right = crop.cropping(to: CGRect(x: cut - pad, y: 0, width: w - cut + pad, height: h)) else { return nil }
        return (left, right, best * 9 >= h)
    }

    static func join(_ left: String, _ right: String, spaced: Bool) -> String {
        guard spaced, let end = left.last, let start = right.first,
              end.isASCII, start.isASCII else { return left + right }
        return left + " " + right
    }

    private static func gray(_ image: CGImage, width: Int, height: Int) -> CGContext? {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        context?.interpolationQuality = .high
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }
}
