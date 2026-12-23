import AppKit
import XCTest
@testable import LumaShot

@MainActor
final class EditorWindowRetentionTests: XCTestCase {
    func testCopyAndSaveDismissOnlyAfterSuccess() {
        XCTAssertTrue(EditorWindowRetention.shouldDismiss(after: .copy(.succeeded)))
        XCTAssertTrue(EditorWindowRetention.shouldDismiss(after: .save(.succeeded)))
        XCTAssertFalse(EditorWindowRetention.shouldDismiss(after: .copy(.failed)))
        XCTAssertFalse(EditorWindowRetention.shouldDismiss(after: .copy(.cancelled)))
        XCTAssertFalse(EditorWindowRetention.shouldDismiss(after: .save(.failed)))
        XCTAssertFalse(EditorWindowRetention.shouldDismiss(after: .save(.cancelled)))
    }

    func testOCRAndScreenshotTranslationKeepTheEditorOpen() {
        XCTAssertFalse(EditorWindowRetention.shouldDismiss(after: .recognizeText))
        XCTAssertFalse(EditorWindowRetention.shouldDismiss(after: .translateScreenshot))
    }

    func testCopyAndSaveOutcomeHelpers() {
        XCTAssertEqual(EditorWindowRetention.copyOutcome(exported: true, pasteboardWrote: true), .succeeded)
        XCTAssertEqual(EditorWindowRetention.copyOutcome(exported: true, pasteboardWrote: false), .failed)
        XCTAssertEqual(EditorWindowRetention.copyOutcome(exported: false, pasteboardWrote: true), .failed)
        XCTAssertEqual(
            EditorWindowRetention.saveOutcome(exported: true, savedURLPresent: true, userCancelled: false),
            .succeeded
        )
        XCTAssertEqual(
            EditorWindowRetention.saveOutcome(exported: true, savedURLPresent: false, userCancelled: true),
            .cancelled
        )
        XCTAssertEqual(
            EditorWindowRetention.saveOutcome(exported: true, savedURLPresent: false, userCancelled: false),
            .failed
        )
        XCTAssertEqual(
            EditorWindowRetention.saveOutcome(exported: false, savedURLPresent: false, userCancelled: false),
            .failed
        )
    }

    func testEditorCopyClosesOnlyWhenPasteboardWriteSucceeds() throws {
        var closed = 0
        let image = NSImage(size: NSSize(width: 16, height: 12))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 12).fill()
        image.unlockFocus()

        let success = AnnotationEditorModel(image: image, onCopy: { _ in true }, onSave: { _ in true })
        success.onCloseEditor = { closed += 1 }
        success.copyImage()
        XCTAssertEqual(success.lastSessionAction, .copy(.succeeded))
        XCTAssertEqual(closed, 1)

        let failure = AnnotationEditorModel(image: image, onCopy: { _ in false }, onSave: { _ in true })
        failure.onCloseEditor = { closed += 1 }
        failure.copyImage()
        XCTAssertEqual(failure.lastSessionAction, .copy(.failed))
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(failure.toast, "复制失败，请重试。")
    }

    func testEditorSaveClosesOnlyWhenAFileWasWritten() throws {
        var closed = 0
        let image = NSImage(size: NSSize(width: 16, height: 12))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 12).fill()
        image.unlockFocus()

        let saved = AnnotationEditorModel(image: image, onCopy: { _ in true }, onSave: { _ in true })
        saved.onCloseEditor = { closed += 1 }
        saved.saveImage()
        XCTAssertEqual(saved.lastSessionAction, .save(.succeeded))
        XCTAssertEqual(closed, 1)

        let cancelled = AnnotationEditorModel(image: image, onCopy: { _ in true }, onSave: { _ in false })
        cancelled.onCloseEditor = { closed += 1 }
        cancelled.saveImage()
        XCTAssertEqual(cancelled.lastSessionAction, .save(.cancelled))
        XCTAssertEqual(closed, 1)
    }

    func testRecognizeAndTranslateDoNotCloseTheEditor() throws {
        var closed = 0
        let image = NSImage(size: NSSize(width: 16, height: 12))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 12).fill()
        image.unlockFocus()

        let model = AnnotationEditorModel(image: image, onCopy: { _ in true }, onSave: { _ in true })
        model.onCloseEditor = { closed += 1 }
        model.ocrSession.recognizer = ImmediateRecognizer()
        model.recognizeCurrentImage()
        XCTAssertEqual(model.lastSessionAction, .recognizeText)
        XCTAssertEqual(closed, 0)

        model.translateScreenshot()
        XCTAssertEqual(model.lastSessionAction, .translateScreenshot)
        XCTAssertEqual(closed, 0)
        model.screenshotTranslation.cancel()
        model.ocrSession.dismiss()
    }
}

private struct ImmediateRecognizer: TextRecognizing {
    func recognize(_ image: CGImage) async throws -> String { "ok" }
}
