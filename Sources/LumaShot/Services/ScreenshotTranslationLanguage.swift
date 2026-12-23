import Foundation
import NaturalLanguage

enum ScreenshotTextDisposition: Equatable {
    case keepChinese
    case skipNonLinguistic
    case translate
}

/// Decides whether a recognized block stays, is ignored, or is translated into Simplified Chinese.
enum ScreenshotTranslationLanguage {
    static let chineseKeepRatio: Double = 0.5

    static func disposition(for text: String) -> ScreenshotTextDisposition {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .skipNonLinguistic }
        let counts = ScriptCounts(trimmed)
        if counts.letters == 0 { return .skipNonLinguistic }
        if counts.kana > 0 || counts.hangul > 0 { return .translate }
        if counts.letters > 0, Double(counts.han) / Double(counts.letters) >= chineseKeepRatio {
            return .keepChinese
        }
        if isChineseByRecognizer(trimmed), counts.han > 0, counts.kana == 0, counts.hangul == 0 {
            let ratio = Double(counts.han) / Double(max(counts.letters, 1))
            if ratio >= 0.35 { return .keepChinese }
        }
        return .translate
    }

    static func shouldTranslate(_ text: String) -> Bool {
        disposition(for: text) == .translate
    }

    /// BCP-47 identifier for Apple Translation, when the recognizer is confident.
    static func appleSourceIdentifier(for text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage else { return nil }
        switch language {
        case .english: return "en"
        case .japanese: return "ja"
        case .korean: return "ko"
        case .french: return "fr"
        case .german: return "de"
        case .spanish: return "es"
        case .italian: return "it"
        case .portuguese: return "pt"
        case .russian: return "ru"
        case .dutch: return "nl"
        case .swedish: return "sv"
        case .polish: return "pl"
        case .turkish: return "tr"
        case .indonesian: return "id"
        case .vietnamese: return "vi"
        case .thai: return "th"
        case .arabic: return "ar"
        default:
            let raw = language.rawValue.lowercased()
            if raw == "fil" || raw == "tl" || raw.hasPrefix("fil") { return "fil" }
            if raw.hasPrefix("zh") { return nil }
            return raw
        }
    }

    private static func isChineseByRecognizer(_ text: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage else { return false }
        switch language {
        case .simplifiedChinese, .traditionalChinese:
            return true
        default:
            return language.rawValue.lowercased().hasPrefix("zh")
        }
    }

    struct ScriptCounts: Equatable {
        var han = 0
        var kana = 0
        var hangul = 0
        var latin = 0
        var otherLetters = 0

        var letters: Int { han + kana + hangul + latin + otherLetters }

        init(_ text: String) {
            for scalar in text.unicodeScalars {
                if Self.isHan(scalar) { han += 1 }
                else if Self.isKana(scalar) { kana += 1 }
                else if Self.isHangul(scalar) { hangul += 1 }
                else if CharacterSet.letters.contains(scalar) {
                    if Self.isLatin(scalar) { latin += 1 }
                    else { otherLetters += 1 }
                }
            }
        }

        private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0x20000...0x2A6DF, 0x2A700...0x2B73F, 0x2B740...0x2B81F,
                 0x2B820...0x2CEAF, 0x2CEB0...0x2EBEF, 0x30000...0x3134F:
                return true
            default:
                return false
            }
        }

        private static func isKana(_ scalar: Unicode.Scalar) -> Bool {
            (0x3040...0x309F).contains(scalar.value) || (0x30A0...0x30FF).contains(scalar.value)
        }

        private static func isHangul(_ scalar: Unicode.Scalar) -> Bool {
            (0x1100...0x11FF).contains(scalar.value)
                || (0x3130...0x318F).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
        }

        private static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
            (0x0041...0x005A).contains(scalar.value)
                || (0x0061...0x007A).contains(scalar.value)
                || (0x00C0...0x024F).contains(scalar.value)
        }
    }
}
