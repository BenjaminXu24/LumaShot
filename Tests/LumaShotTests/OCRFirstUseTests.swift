import AppKit
import CoreText
import Vision
import XCTest
@testable import LumaShot

final class OCRFirstUseTests: XCTestCase {
    private typealias Line = TextRecognition.RecognizedLine
    private static let quick = [Line(text: "产品概览", boundingBox: .zero)]
    private static let system = [Line(text: "Overview", boundingBox: .zero)]
    private enum Fault: Error { case model, vision }

    func testColdReaderLoadsBeforeVisionAndDoesNotWaitForASynchronousLoser() async throws {
        let requests = OCRRequests()
        let events = Calls()
        let systemStarted = AsyncStream<Void>.makeStream()
        let unblock = DispatchSemaphore(value: 0)
        let returned = expectation(description: "CPU reader delivers while Vision is still blocked")
        let finished = expectation(description: "Late system response exits after cancellation")
        let read = Task {
            let page = try await requests.read(key: "a", system: {
                await events.add("vision")
                systemStarted.continuation.yield()
                // Like native compilation, a continuation on a GCD worker can
                // ignore cancellation until after the user has their result.
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().async {
                        unblock.wait()
                        continuation.resume()
                    }
                }
                finished.fulfill()
                return Self.system
            }, backup: {
                for await _ in systemStarted.stream { break }
                await events.add("cpu")
                return Self.quick
            }, prepare: {
                await events.add("prepare")
                return .cold
            })
            returned.fulfill()
            return page
        }
        await fulfillment(of: [returned], timeout: 5)
        unblock.signal()
        await fulfillment(of: [finished], timeout: 5)
        let page = try await read.value
        let calls = await events.values
        XCTAssertEqual(calls, ["prepare", "vision", "cpu"])
        XCTAssertEqual(page, OCRPage(lines: Self.quick, isQuick: true))
        let cached = try await requests.read(key: "a", system: { throw Fault.vision }, backup: { throw Fault.model })
        XCTAssertEqual(cached, page)
    }

    func testExplicitRetryJoinsColdSystemReaderEvenAfterCancellingAnEarlierRetry() async throws {
        let queue = OCRRequests()
        let release = AsyncStream<Void>.makeStream()
        let initial = try await queue.read(key: "first", system: {
            for await _ in release.stream { break }
            try Task.checkCancellation()
            return Self.system
        }, backup: { Self.quick }, prepare: { .cold })
        XCTAssertTrue(initial.isQuick)
        func retry() -> Task<OCRPage, Error> {
            Task {
                try await queue.read(key: "first", system: { throw Fault.vision }, backup: nil)
            }
        }
        func waitForRetry() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while await queue.waitingCount == 0 {
                if ContinuousClock.now > deadline {
                    release.continuation.finish()
                    XCTFail("The retry did not join the original Vision reader")
                    throw Fault.vision
                }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        let cancelled = retry()
        try await waitForRetry()
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("The original quick result must remain usable after cancellation")
        } catch is CancellationError {}
        let next = retry()
        try await waitForRetry()
        release.continuation.finish()
        let system = try await next.value
        XCTAssertEqual(system, OCRPage(lines: Self.system, isQuick: false))
        let cached = try await queue.read(key: "first", system: { throw Fault.vision }, backup: { throw Fault.model })
        XCTAssertEqual(cached, system)
        let remaining = await queue.waitingCount
        XCTAssertEqual(remaining, 0)
    }

    func testQueuedVisionWorkCanCancelWhileTheFirstHandlerIsBusy() async throws {
        let lane = VisionOperation.Lane()
        let first = VisionOperation(lane: lane)
        let next = VisionOperation(lane: lane)
        XCTAssertTrue(lane.needsPreload)
        try first.start(VNRecognizeTextRequest())
        XCTAssertTrue(lane.isBusy)
        let waiting = expectation(description: "Second pass started")
        let cancelled = expectation(description: "Second pass released without entering the handler")
        DispatchQueue.global().async {
            waiting.fulfill()
            do {
                try next.start(VNRecognizeTextRequest())
                XCTFail("A queued pass must not start while the first one is blocked")
                next.end()
            } catch {
                XCTAssertTrue(error is CancellationError)
                cancelled.fulfill()
            }
        }
        await fulfillment(of: [waiting], timeout: 5)
        next.cancel()
        await fulfillment(of: [cancelled], timeout: 5)
        XCTAssertTrue(lane.isBusy)
        first.end()
        XCTAssertFalse(lane.isBusy)
        XCTAssertFalse(lane.needsPreload)
    }

    func testWarmVisionSkipsBackupAndSharesResult() async throws {
        let requests = OCRRequests()
        let calls = Calls()
        let system: OCRRequests.Reader = {
            await calls.add("vision")
            try await Task.sleep(for: .milliseconds(35))
            return Self.system
        }
        let backup: OCRRequests.Reader = {
            await calls.add("cpu")
            return Self.quick
        }
        try await withThrowingTaskGroup(of: OCRPage.self) { group in
            for _ in 0..<12 {
                group.addTask { try await requests.read(key: "same", system: system, backup: backup) }
            }
            for try await page in group {
                XCTAssertEqual(page, OCRPage(lines: Self.system, isQuick: false))
            }
        }
        let invoked = await calls.values
        XCTAssertEqual(invoked, ["vision"])
    }

    func testExplicitSystemReadBypassesAndReplacesQuickCache() async throws {
        let requests = OCRRequests(delay: .zero)
        let first = try await requests.read(key: "a", system: {
            throw Fault.vision
        }, backup: { Self.quick })
        XCTAssertTrue(first.isQuick)
        let empty = try await requests.read(key: "a", system: { [] }, backup: nil)
        XCTAssertTrue(empty.lines.isEmpty)
        let retained = try await requests.read(key: "a", system: { throw Fault.vision }, backup: { throw Fault.model })
        XCTAssertEqual(retained, first)
        let system = try await requests.read(key: "a", system: { Self.system }, backup: nil)
        XCTAssertEqual(system, OCRPage(lines: Self.system, isQuick: false))
        let reused = try await requests.read(key: "a", system: { throw Fault.vision }, backup: { throw Fault.model })
        XCTAssertEqual(reused, system)
    }

    func testMissingOrFailedModelStillAllowsVisionAndErrorsAreNotCached() async throws {
        let requests = OCRRequests(delay: .zero)
        let system = try await requests.read(key: "a", system: { Self.system }, backup: { Self.quick },
                                             prepare: { throw Fault.model })
        XCTAssertFalse(system.isQuick)
        let recovered = try await requests.read(key: "b", system: {
            try await Task.sleep(for: .milliseconds(25))
            return Self.system
        }, backup: { throw Fault.model })
        XCTAssertFalse(recovered.isQuick)
        do {
            _ = try await requests.read(key: "c", system: { throw Fault.vision }, backup: { throw Fault.model })
            XCTFail("Both readers failed")
        } catch Fault.vision {}
        let retry = try await requests.read(key: "c", system: { Self.system }, backup: nil)
        XCTAssertEqual(retry, system)
    }

    func testCancelOneListenerDoesNotCancelAnotherOrPoisonNextRequest() async throws {
        let requests = OCRRequests()
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let reader: OCRRequests.Reader = {
            started.continuation.yield()
            for await _ in release.stream { break }
            try Task.checkCancellation()
            return Self.system
        }
        let first = Task { try await requests.read(key: "a", system: reader, backup: nil) }
        for await _ in started.stream { break }
        let second = Task { try await requests.read(key: "a", system: reader, backup: nil) }
        await Task.yield()
        second.cancel()
        do {
            _ = try await second.value
            XCTFail("A cancelled listener must not deliver an OCR page")
        } catch is CancellationError {}
        release.continuation.yield()
        let page = try await first.value
        XCTAssertFalse(page.isQuick)
        let blocked = AsyncStream<Void>.makeStream()
        let third = Task {
            try await requests.read(key: "b", system: {
                blocked.continuation.yield()
                try await Task.sleep(for: .seconds(10))
                return Self.system
            }, backup: nil)
        }
        for await _ in blocked.stream { break }
        third.cancel()
        do {
            _ = try await third.value
            XCTFail("Cancellation should resume the last listener")
        } catch is CancellationError {}
        let retry = try await requests.read(key: "b", system: { Self.system }, backup: nil)
        XCTAssertEqual(retry, page)
    }

    func testTinyRowsOn5KRemainInReadingOrderEvenWithUnevenLeftEdges() {
        let first = Line(text: "第一行", boundingBox: CGRect(x: 0.08, y: 0.948, width: 0.1, height: 0.006))
        let second = Line(text: "第二行", boundingBox: CGRect(x: 0.01, y: 0.936, width: 0.1, height: 0.006))
        let right = Line(text: "标题", boundingBox: CGRect(x: 0.6, y: 0.949, width: 0.1, height: 0.006))
        XCTAssertEqual(TextRecognition.transcript([second, right, first]), "第一行\n标题\n第二行")
        XCTAssertEqual(ScreenshotTranslationGrouping.clusterRows([second, right, first]).map(\.count), [2, 1])
    }

    func testCacheFingerprintIncludesSmallChangesAndCroppedPixels() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1024, height: 800, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1024, height: 800))
        let original = try XCTUnwrap(context.makeImage())
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 813, y: 93, width: 1, height: 1))
        let altered = try XCTUnwrap(context.makeImage())
        XCTAssertNotEqual(VisionLineCache.fingerprint(original), VisionLineCache.fingerprint(altered))
        let left = try XCTUnwrap(altered.cropping(to: CGRect(x: 0, y: 0, width: 512, height: 800)))
        let right = try XCTUnwrap(altered.cropping(to: CGRect(x: 512, y: 0, width: 512, height: 800)))
        XCTAssertNotEqual(VisionLineCache.fingerprint(left), VisionLineCache.fingerprint(right))
    }
}

private actor Calls {
    private(set) var values: [String] = []
    func add(_ event: String) { values.append(event) }
}

@MainActor
final class LocalOCRIntegrationTests: XCTestCase {
    func testReaderLocallyPreservesBothLanguagesButtonTextAndBoxes() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Model requires macOS 15") }
        let image = try XCTUnwrap(ScreenshotTranslationFixture.makeCGImage())
        let start = ContinuousClock.now
        let lines = try await LocalOCRModels.shared.lines(in: image)
        let text = TextRecognition.transcript(lines)
        print("PERF ocr.local \(start.duration(to: .now)) lines=\(lines.count)")
        for phrase in ["产品概览", "中文说明", "Weekly summary", "Get started", "Upgrade",
                       "Invite teammates to review the latest draft.", "底部中文脚注保持不变", "2026"] {
            XCTAssertTrue(text.localizedCaseInsensitiveContains(phrase), "Missing \(phrase) in \(text)")
        }
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        for line in lines {
            XCTAssertFalse(line.boundingBox.isEmpty)
            XCTAssertTrue(bounds.contains(line.boundingBox))
        }
        let button = try XCTUnwrap(lines.first(where: { $0.text == "Get started" }))
        let pixels = ScreenshotTranslationGeometry.pixelRect(
            visionBox: button.boundingBox, imageWidth: image.width, imageHeight: image.height
        )
        XCTAssertTrue(CGRect(x: 92, y: 326, width: 148, height: 44).contains(CGPoint(x: pixels.midX, y: pixels.midY)))
        let blocks = ScreenshotTranslationOCR.blocks(from: lines)
        XCTAssertFalse(blocks.keptChinese.isEmpty)
        XCTAssertTrue(blocks.translatable.contains { $0.sourceText == "Get started" })
    }

    func testModelReadsOnlyTheCropAndHandlesAnEmptyImage() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Model requires macOS 15") }
        let image = try XCTUnwrap(ScreenshotTranslationFixture.makeCGImage())
        let title = try XCTUnwrap(image.cropping(to: CGRect(x: 35, y: 16, width: 400, height: 120)))
        let selected = try await LocalOCRModels.shared.lines(in: title)
        XCTAssertTrue(TextRecognition.transcript(selected).contains("产品概览"))
        XCTAssertFalse(TextRecognition.transcript(selected).contains("Weekly"))
        let empty = try XCTUnwrap(image.cropping(to: CGRect(x: 12, y: 450, width: 800, height: 120)))
        let blank = try await LocalOCRModels.shared.lines(in: empty)
        XCTAssertTrue(blank.isEmpty)
    }

    func testTileSeamsPreserveWholeSentencesAndSeparateNearbyRows() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Model requires macOS 15") }
        let english = "Invite teammates to review the latest draft."
        let chinese = "请查看这里的重要说明，了解今天的发布计划。"
        for dark in [false, true] {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 2500, height: 520, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor((dark ? NSColor.black : NSColor.white).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 2500, height: 520))
            let font = NSFont.systemFont(ofSize: 24, weight: .medium)
            let rows = [(36, 470, "Weekly summary"), (1170, 340, english), (1190, 270, chinese), (2220, 96, "Upgrade now")]
            for (x, y, text) in rows {
                let line = CTLineCreateWithAttributedString(NSAttributedString(
                    string: text, attributes: [.font: font, .foregroundColor: dark ? NSColor.white : NSColor.black]
                ))
                context.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(line, context)
            }
            let image = try XCTUnwrap(context.makeImage())
            XCTAssertGreaterThan(LocalOCRLayout.regions(in: image).count, 1)
            let lines = try await LocalOCRModels.shared.lines(in: image)
            let transcript = TextRecognition.transcript(lines)
            XCTAssertEqual(lines.count, rows.count, transcript)
            XCTAssertTrue(transcript.contains(english), transcript)
            XCTAssertTrue(transcript.contains("请查看这里的重要说明，了解今天的发布计划"), transcript)
        }
    }

    func testOverlappingTilesKeepAdjacentButtonsAndSmallRowsSeparate() throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Model requires macOS 15") }
        var boxes: [CGRect] = []
        LocalOCRLayout.collect([CGRect(x: 1180, y: 70, width: 220, height: 32),
                                CGRect(x: 1180, y: 99, width: 220, height: 32)], into: &boxes)
        LocalOCRLayout.collect([CGRect(x: 1304, y: 71, width: 301, height: 31),
                                CGRect(x: 1304, y: 99, width: 310, height: 33),
                                CGRect(x: 1610, y: 71, width: 60, height: 31)], into: &boxes)
        XCTAssertEqual(boxes, [CGRect(x: 1180, y: 70, width: 425, height: 32),
                               CGRect(x: 1180, y: 99, width: 434, height: 33),
                               CGRect(x: 1610, y: 71, width: 60, height: 31)])
    }

    func testSystemRetryKeepsOldTextOnFailureCancelAndDismissal() async throws {
        let image = try XCTUnwrap(ScreenshotTranslationFixture.makeCGImage())
        let session = OCRSession(recognizer: FixtureReader(value: "快速结果", quick: true))
        session.recognize(image: image, region: nil, kind: "整张图片")
        await session.task?.value
        let original = session.phase
        XCTAssertTrue(original.canCopy)
        XCTAssertEqual(session.retry, .available)
        session.retryWithSystem(using: FixtureReader(value: ""))
        await session.task?.value
        XCTAssertEqual(session.phase, original)
        XCTAssertEqual(session.retry, .failed)
        session.retryWithSystem(using: FixtureReader(value: "取消后不显示"))
        let cancelled = session.task
        XCTAssertTrue(session.phase.canCopy)
        session.cancelRetry()
        await cancelled?.value
        XCTAssertEqual(session.phase, original)
        XCTAssertEqual(session.retry, .available)
        session.retryWithSystem(using: FixtureReader(value: "系统结果"))
        await session.task?.value
        XCTAssertEqual(session.phase, .result(text: "系统结果", scope: "整张图片 · 1280 × 800"))
        XCTAssertEqual(session.retry, .unavailable)
        session.recognize(image: image, region: nil, kind: "整张图片")
        await session.task?.value
        session.retryWithSystem(using: FixtureReader(value: "关闭后不显示"))
        let pending = session.task
        session.dismiss()
        await pending?.value
        XCTAssertFalse(session.isPresented)
        XCTAssertEqual(session.retry, .unavailable)
        XCTAssertEqual(session.phase, original)
    }
}

private struct FixtureReader: TextRecognizing {
    let value: String
    var quick = false
    func recognize(_ image: CGImage) async throws -> String { value }
    func read(_ image: CGImage) async throws -> (text: String, isQuick: Bool) { (value, quick) }
}
