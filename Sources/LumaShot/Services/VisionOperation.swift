import Foundation
import Vision

/// A first VNImageRequestHandler.perform can stay in Apple's model compiler
/// even after cancellation. Don't let a burst of captures pile up there. A
/// waiting pass can release its source and scaled bitmap as soon as it loses.
final class VisionOperation: @unchecked Sendable {
    final class Lane: @unchecked Sendable {
        static let shared = Lane()
        fileprivate let condition = NSCondition()
        fileprivate var occupied = false
        fileprivate var finishedOnce = false

        var needsPreload: Bool { condition.withLock { !finishedOnce } }

        var isBusy: Bool { condition.withLock { occupied } }
    }

    private let lane: Lane
    private var cancelled = false
    private var current: VNRecognizeTextRequest?

    init(lane: Lane = .shared) { self.lane = lane }

    func checkCancellation() throws {
        if lane.condition.withLock({ cancelled }) { throw CancellationError() }
    }

    /// Called only on the GCD worker, never on the main actor or Swift executor.
    func start(_ request: VNRecognizeTextRequest) throws {
        try lane.condition.withLock {
            while lane.occupied && !cancelled { lane.condition.wait() }
            guard !cancelled else { throw CancellationError() }
            lane.occupied = true
            current = request
        }
    }

    func end() {
        lane.condition.withLock {
            current = nil
            lane.occupied = false
            lane.finishedOnce = true
            lane.condition.broadcast()
        }
    }

    func cancel() {
        let request = lane.condition.withLock {
            cancelled = true
            lane.condition.broadcast()
            // Avoid cancelling the compiler underneath another reader. The
            // cancelled operation still skips all remaining recognition passes.
            return lane.finishedOnce ? current : nil
        }
        // Don't block the competing reader or the UI on a framework call.
        if let request {
            DispatchQueue.global(qos: .utility).async { request.cancel() }
        }
    }
}
