import Foundation

/// Outcome of an editor export action. Cancel and failure both keep the window open.
enum EditorExportOutcome: Equatable {
    case succeeded
    case failed
    case cancelled
}

/// User actions that might dismiss the screenshot editor.
enum EditorSessionAction: Equatable {
    case copy(EditorExportOutcome)
    case save(EditorExportOutcome)
    case recognizeText
    case translateScreenshot
}

/// Close rules for the screenshot editor that appears after capture.
/// Copy and save dismiss only after a successful export. OCR and screenshot
/// translation stay in the current window so the user can keep working.
enum EditorWindowRetention {
    static func shouldDismiss(after action: EditorSessionAction) -> Bool {
        switch action {
        case .copy(.succeeded), .save(.succeeded):
            return true
        case .copy(.failed), .copy(.cancelled),
             .save(.failed), .save(.cancelled),
             .recognizeText, .translateScreenshot:
            return false
        }
    }

    static func copyOutcome(exported: Bool, pasteboardWrote: Bool) -> EditorExportOutcome {
        guard exported else { return .failed }
        return pasteboardWrote ? .succeeded : .failed
    }

    static func saveOutcome(exported: Bool, savedURLPresent: Bool, userCancelled: Bool) -> EditorExportOutcome {
        guard exported else { return .failed }
        if savedURLPresent { return .succeeded }
        return userCancelled ? .cancelled : .failed
    }
}
