import CoreGraphics
import Foundation

/// Groups Vision lines so a sentence is not split into fragments, without gluing
/// Chinese titles onto neighboring English buttons.
enum ScreenshotTranslationGrouping {
    static let sameLineOverlap: CGFloat = 0.45
    static let horizontalGapFactor: CGFloat = 0.85
    static let paragraphGapFactor: CGFloat = 0.7
    static let paragraphLeftTolerance: CGFloat = 0.035

    static func merge(_ lines: [TextRecognition.RecognizedLine]) -> [TextRecognition.RecognizedLine] {
        let cleaned = lines.compactMap { line -> TextRecognition.RecognizedLine? in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return TextRecognition.RecognizedLine(text: text, boundingBox: line.boundingBox.standardized)
        }
        guard !cleaned.isEmpty else { return [] }
        let rows = clusterRows(cleaned)
        let mergedRows = rows.map(mergeRow)
        return mergeParagraphs(mergedRows)
    }

    private static func clusterRows(_ lines: [TextRecognition.RecognizedLine]) -> [[TextRecognition.RecognizedLine]] {
        let sorted = lines.sorted { lhs, rhs in
            if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.0001 {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }
        var rows: [[TextRecognition.RecognizedLine]] = []
        for line in sorted {
            if var last = rows.last, last.contains(where: { sameRow($0, line) }) {
                last.append(line)
                rows[rows.count - 1] = last
            } else {
                rows.append([line])
            }
        }
        return rows
    }

    private static func sameRow(_ lhs: TextRecognition.RecognizedLine, _ rhs: TextRecognition.RecognizedLine) -> Bool {
        let overlap = verticalOverlap(lhs.boundingBox, rhs.boundingBox)
        let minHeight = min(lhs.boundingBox.height, rhs.boundingBox.height)
        if minHeight > 0, overlap / minHeight >= sameLineOverlap { return true }
        return abs(lhs.boundingBox.midY - rhs.boundingBox.midY) <= TextRecognition.sameLineThreshold
    }

    private static func mergeRow(_ row: [TextRecognition.RecognizedLine]) -> [TextRecognition.RecognizedLine] {
        let sorted = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        var merged: [TextRecognition.RecognizedLine] = []
        for line in sorted {
            guard var current = merged.last else {
                merged.append(line)
                continue
            }
            if canMergeHorizontally(current, line) {
                current = join(current, line)
                merged[merged.count - 1] = current
            } else {
                merged.append(line)
            }
        }
        return merged
    }

    private static func mergeParagraphs(_ rows: [[TextRecognition.RecognizedLine]]) -> [TextRecognition.RecognizedLine] {
        var output: [TextRecognition.RecognizedLine] = []
        for row in rows {
            for line in row {
                guard var current = output.last else {
                    output.append(line)
                    continue
                }
                if canMergeVertically(current, line) {
                    current = join(current, line, separator: paragraphSeparator(current.text, line.text))
                    output[output.count - 1] = current
                } else {
                    output.append(line)
                }
            }
        }
        return output
    }

    private static func canMergeHorizontally(
        _ lhs: TextRecognition.RecognizedLine,
        _ rhs: TextRecognition.RecognizedLine
    ) -> Bool {
        guard compatible(lhs.text, rhs.text) else { return false }
        let gap = rhs.boundingBox.minX - lhs.boundingBox.maxX
        let height = max(lhs.boundingBox.height, rhs.boundingBox.height)
        return gap <= max(0.012, height * horizontalGapFactor)
    }

    private static func canMergeVertically(
        _ lhs: TextRecognition.RecognizedLine,
        _ rhs: TextRecognition.RecognizedLine
    ) -> Bool {
        guard compatible(lhs.text, rhs.text) else { return false }
        let gap = lhs.boundingBox.minY - rhs.boundingBox.maxY
        let height = max(lhs.boundingBox.height, rhs.boundingBox.height)
        guard gap >= -height * 0.25, gap <= height * paragraphGapFactor else { return false }
        return abs(lhs.boundingBox.minX - rhs.boundingBox.minX) <= paragraphLeftTolerance
            || lhs.boundingBox.insetBy(dx: -0.01, dy: 0).intersects(rhs.boundingBox)
    }

    private static func compatible(_ lhs: String, _ rhs: String) -> Bool {
        ScreenshotTranslationLanguage.disposition(for: lhs) == ScreenshotTranslationLanguage.disposition(for: rhs)
    }

    private static func join(
        _ lhs: TextRecognition.RecognizedLine,
        _ rhs: TextRecognition.RecognizedLine,
        separator: String? = nil
    ) -> TextRecognition.RecognizedLine {
        let glue = separator ?? inlineSeparator(lhs.text, rhs.text)
        return TextRecognition.RecognizedLine(
            text: lhs.text + glue + rhs.text,
            boundingBox: lhs.boundingBox.union(rhs.boundingBox)
        )
    }

    private static func inlineSeparator(_ lhs: String, _ rhs: String) -> String {
        if lhs.last?.isWhitespace == true || rhs.first?.isWhitespace == true { return "" }
        if endsWithCJK(lhs) || startsWithCJK(rhs) { return "" }
        return " "
    }

    private static func paragraphSeparator(_ lhs: String, _ rhs: String) -> String {
        if endsWithCJK(lhs) || startsWithCJK(rhs) { return "" }
        return " "
    }

    private static func endsWithCJK(_ text: String) -> Bool {
        guard let scalar = text.unicodeScalars.last else { return false }
        return ScreenshotTranslationLanguage.ScriptCounts(String(scalar)).han
            + ScreenshotTranslationLanguage.ScriptCounts(String(scalar)).kana
            + ScreenshotTranslationLanguage.ScriptCounts(String(scalar)).hangul > 0
    }

    private static func startsWithCJK(_ text: String) -> Bool {
        guard let scalar = text.unicodeScalars.first else { return false }
        return ScreenshotTranslationLanguage.ScriptCounts(String(scalar)).han
            + ScreenshotTranslationLanguage.ScriptCounts(String(scalar)).kana
            + ScreenshotTranslationLanguage.ScriptCounts(String(scalar)).hangul > 0
    }

    private static func verticalOverlap(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        max(0, min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY))
    }
}

struct ScreenshotTranslationBlock: Equatable, Identifiable {
    var id: String
    var sourceText: String
    var boundingBox: CGRect
    var translatedText: String?
}

enum ScreenshotTranslationOCR {
    static func blocks(from lines: [TextRecognition.RecognizedLine]) -> (
        keptChinese: [TextRecognition.RecognizedLine],
        translatable: [ScreenshotTranslationBlock]
    ) {
        let merged = ScreenshotTranslationGrouping.merge(lines)
        // Protect the original Chinese line boxes. Merged paragraph unions can cover
        // nearby buttons and hide the translated labels.
        let kept = lines.filter { ScreenshotTranslationLanguage.disposition(for: $0.text) == .keepChinese }
        var translatable: [ScreenshotTranslationBlock] = []
        for (index, line) in merged.enumerated() {
            switch ScreenshotTranslationLanguage.disposition(for: line.text) {
            case .keepChinese, .skipNonLinguistic:
                break
            case .translate:
                translatable.append(
                    ScreenshotTranslationBlock(
                        id: "b\(index)",
                        sourceText: line.text,
                        boundingBox: line.boundingBox,
                        translatedText: nil
                    )
                )
            }
        }
        return (kept, translatable)
    }
}
