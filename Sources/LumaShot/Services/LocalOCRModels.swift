import Accelerate
import CoreGraphics
import CoreML
import Foundation

/// PP-OCRv5 mobile. Keep the backup independent of Neural Engine compilation.
/// The actor serializes predictions so only one 960² detector is resident.
@available(macOS 15, *)
actor LocalOCRModels {
    static let shared = LocalOCRModels()
    private var loaded: Models?
    private var release: Task<Void, Never>?

    private struct Models {
        let detector: MLModel
        let reader: MLModel
        let characters: [String]

        init() throws {
            let root: URL
            if Bundle.main.bundleURL.pathExtension.lowercased() == "app", let resources = Bundle.main.resourceURL {
                root = resources.appendingPathComponent("OCRModels")
            } else {
                // SwiftPM copies the source models for swift run and swift test.
                guard let url = Bundle.module.url(forResource: "OCRModels", withExtension: nil) else {
                    throw ModelError.unavailable
                }
                root = url
            }
            let data = try Data(contentsOf: root.appendingPathComponent("characters.json"))
            let tokens = try JSONDecoder().decode([String].self, from: data)
            guard tokens.count == 18_383 else { throw ModelError.invalid }
            characters = [""] + tokens + [" "]
            let config = MLModelConfiguration()
            config.computeUnits = .cpuOnly
            func load(_ name: String) throws -> MLModel {
                let compiled = root.appendingPathComponent(name + ".mlmodelc")
                if FileManager.default.fileExists(atPath: compiled.path) {
                    return try MLModel(contentsOf: compiled, configuration: config)
                }
                let temp = try MLModel.compileModel(at: root.appendingPathComponent(name + ".mlpackage"))
                defer { try? FileManager.default.removeItem(at: temp) }
                return try MLModel(contentsOf: temp, configuration: config)
            }
            detector = try load("pp_ocrv5_det_960")
            reader = try load("pp_ocrv5_rec_48x320")
        }
    }

    enum ModelError: Error { case unavailable, invalid }

    /// Core ML and Vision share a process-wide compiler lock, even when this
    /// reader uses only CPU. Load its programs before starting the first VN request.
    @discardableResult
    func prepare() throws -> Bool {
        try Task.checkCancellation()
        defer { scheduleRelease() }
        if loaded != nil { return false }
        loaded = try Models()
        return true
    }

    private func scheduleRelease() {
        release?.cancel()
        release = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            await self?.releaseIfIdle()
        }
    }

    private func releaseIfIdle() {
        guard !Task.isCancelled else { return }
        if VisionOperation.Lane.shared.isBusy {
            scheduleRelease()
            return
        }
        loaded = nil
        release = nil
    }

    func lines(in image: CGImage) throws -> [TextRecognition.RecognizedLine] {
        try prepare()
        guard let models = loaded else { throw ModelError.unavailable }
        let regions = LocalOCRLayout.regions(in: image)
        var boxes: [CGRect] = []
        for region in regions {
            try Task.checkCancellation()
            guard let tile = image.cropping(to: region) else { continue }
            let detected = try autoreleasepool {
                let probabilities = try Self.predict(tile, model: models.detector, detecting: true)
                return LocalOCRLayout.boxes(probabilities, region: region)
            }
            LocalOCRLayout.collect(detected, into: &boxes)
        }
        var lines: [TextRecognition.RecognizedLine] = []
        for box in boxes {
            try Task.checkCancellation()
            guard let crop = image.cropping(to: box) else { continue }
            let text = try Self.read(crop, models: models)
            if !text.isEmpty {
                lines.append(.init(text: text, boundingBox: CGRect(
                    x: box.minX / CGFloat(image.width), y: 1 - box.maxY / CGFloat(image.height),
                    width: box.width / CGFloat(image.width), height: box.height / CGFloat(image.height)
                )))
            }
        }
        return lines
    }

    private static func read(_ crop: CGImage, models: Models) throws -> String {
        if let split = LocalOCRLayout.split(crop) {
            let left = try read(split.left, models: models)
            try Task.checkCancellation()
            let right = try read(split.right, models: models)
            return LocalOCRLayout.join(left, right, spaced: split.spaced)
        }
        return try autoreleasepool {
            let scores = try predict(crop, model: models.reader, detecting: false)
            var last = -1
            var text = ""
            var confidence: Float = 0
            var count = 0
            scores.withUnsafeBufferPointer(ofType: Float.self) { buffer in
                guard let base = buffer.baseAddress else { return }
                for step in 0..<40 {
                    var value: Float = 0
                    var index: vDSP_Length = 0
                    vDSP_maxvi(base + step * models.characters.count, 1, &value, &index, vDSP_Length(models.characters.count))
                    let token = Int(index)
                    // CTC repeats are collapsed only until the next blank.
                    if token != 0, token != last, token < models.characters.count {
                        text += models.characters[token]
                        confidence += value
                        count += 1
                    }
                    last = token
                }
            }
            guard count > 0, confidence / Float(count) >= 0.60 else { return "" }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Both models take planar RGB, with different normalization and padding.
    private static func predict(_ image: CGImage, model: MLModel, detecting: Bool) throws -> MLMultiArray {
        let width = detecting ? 960 : 320
        let height = detecting ? 960 : 48
        let scale = detecting ? 960 / Double(max(image.width, image.height)) : 48 / Double(image.height)
        let w = min(width, max(1, Int(ceil(Double(image.width) * scale))))
        let h = min(height, max(1, Int(ceil(Double(image.height) * scale))))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ModelError.invalid }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let input = try MLMultiArray(shape: [1, 3, height as NSNumber, width as NSNumber], dataType: .float32)
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, strides in
            buffer.initialize(repeating: 0)
            for c in 0..<3 {
                let mean: Float = detecting ? [0.485, 0.456, 0.406][c] : 0.5
                let deviation: Float = detecting ? [0.229, 0.224, 0.225][c] : 0.5
                for y in 0..<h {
                    let offset = c * strides[1] + y * strides[2]
                    for x in 0..<w {
                        buffer[offset + x] = (Float(pixels[(y * w + x) * 4 + c]) / 255 - mean) / deviation
                    }
                }
            }
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(multiArray: input)])
        let result = try model.prediction(from: features)
        guard let output = result.featureValue(for: detecting ? "probmap" : "logits")?.multiArrayValue,
              output.count == (detecting ? 960 * 960 : 40 * 18_385) else { throw ModelError.invalid }
        // Transfer also packs Core ML's potentially padded float16 rows.
        let values = try MLMultiArray(shape: output.shape, dataType: .float32)
        output.transfer(to: values)
        return values
    }
}
