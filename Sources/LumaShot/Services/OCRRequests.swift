import Foundation

struct OCRPage: Equatable, Sendable {
    let lines: [TextRecognition.RecognizedLine]
    let isQuick: Bool
}

/// Shares identical requests between plain text, regions and screenshot translation.
/// A system call may block inside Vision while macOS compiles a model. Do not
/// join a losing task here: a task group would wait for that call on scope exit.
actor OCRRequests {
    typealias Lines = [TextRecognition.RecognizedLine]
    enum Readiness { case cold, busy, warm }
    typealias Prepare = @Sendable () async throws -> Readiness
    typealias Reader = @Sendable () async throws -> Lines
    private typealias Listener = CheckedContinuation<OCRPage, Error>

    private final class Pending {
        let id = UUID()
        let imageKey: String

        init(imageKey: String) {
            self.imageKey = imageKey
        }

        var listeners: [UUID: Listener] = [:]
        var system: Task<Void, Never>?
        var backup: Task<Void, Never>?
        var systemError: Error?
        var backupFailed = false
        var readiness: Readiness = .warm
        var deliveredQuick: OCRPage?

        func stop() {
            system?.cancel()
            backup?.cancel()
        }
    }

    private var active: [String: Pending] = [:]
    private var recent: [(key: String, page: OCRPage)] = []
    var waitingCount: Int { active.values.reduce(0) { $0 + $1.listeners.count } }
    private let delay: Duration

    init(delay: Duration = .milliseconds(450)) {
        self.delay = delay
    }

    func read(
        key imageKey: String, system: @escaping Reader, backup: Reader?, prepare: Prepare? = nil
    ) async throws -> OCRPage {
        try Task.checkCancellation()
        if let match = recent.first(where: { $0.key == imageKey && (backup != nil || !$0.page.isQuick) }) {
            VisionLineCache.recordCacheHit()
            return match.page
        }
        // The first Vision call may still be initializing after a quick
        // delivery. An explicit retry joins it rather than restarting it.
        let autoKey = "auto-" + imageKey
        let delivered = active[autoKey]?.deliveredQuick
        if backup != nil, let delivered { return delivered }
        let key = backup == nil && delivered == nil ? "system-" + imageKey : autoKey
        let listener = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let existing = active[key] {
                    existing.listeners[listener] = continuation
                    return
                }
                VisionLineCache.recordCacheMiss()
                let job = Pending(imageKey: imageKey)
                let id = job.id
                active[key] = job
                job.listeners[listener] = continuation
                job.system = Task {
                    if let backup {
                        do {
                            let readiness = try await prepare?() ?? .warm
                            guard let current = active[key], current.id == id else { return }
                            current.readiness = readiness
                            current.backup = startBackup(backup, key: key, id: id, delay: readiness == .warm ? delay : .zero)
                        } catch {
                            guard let current = active[key], current.id == id else { return }
                            current.backupFailed = true
                        }
                    }
                    do {
                        try Task.checkCancellation()
                        let lines = try await system()
                        finish(key, id, .success(OCRPage(lines: lines, isQuick: false)))
                    } catch {
                        guard let current = active[key], current.id == id else { return }
                        current.systemError = error
                        if current.backupFailed || backup == nil || current.deliveredQuick != nil {
                            finish(key, id, .failure(error))
                        }
                    }
                }
            }
        } onCancel: {
            Task { await self.cancel(key, listener: listener) }
        }
    }

    private func startBackup(
        _ backup: @escaping Reader, key: String, id: UUID, delay: Duration
    ) -> Task<Void, Never> {
        Task {
            do {
                if delay > .zero { try await Task.sleep(for: delay) }
                try Task.checkCancellation()
                let lines = try await backup()
                finish(key, id, .success(OCRPage(lines: lines, isQuick: true)))
            } catch {
                guard let current = active[key], current.id == id else { return }
                current.backupFailed = true
                if let error = current.systemError { finish(key, id, .failure(error)) }
            }
        }
    }

    private func finish(_ key: String, _ id: UUID, _ result: Result<OCRPage, Error>) {
        guard let job = active[key], job.id == id else { return }
        if case .success(let page) = result, page.isQuick, job.readiness == .cold, job.systemError == nil {
            // Keep only the initial Vision request. Cancelling inside the
            // system compiler can leave the next request unable to run.
            job.deliveredQuick = page
            job.backup = nil
        } else {
            active[key] = nil
            job.stop()
        }

        // Late completion with no explicit retry must not change the user's
        // previously displayed text or the boxes used by screenshot translation.
        guard !job.listeners.isEmpty else { return }
        if case .success(let page) = result { cache(page, for: job.imageKey) }
        for listener in job.listeners.values { listener.resume(with: result) }
        job.listeners.removeAll()
    }

    private func cache(_ page: OCRPage, for key: String) {
        if let previous = recent.first(where: { $0.key == key })?.page {
            if page.lines.isEmpty || (page.isQuick && !previous.isQuick) { return }
        }
        recent.removeAll { $0.key == key }
        recent.insert((key, page), at: 0)
        if recent.count > 6 { recent.removeLast() }
    }

    private func cancel(_ key: String, listener: UUID) {
        guard let job = active[key], let waiting = job.listeners.removeValue(forKey: listener) else { return }
        if job.listeners.isEmpty && job.deliveredQuick == nil {
            active[key] = nil
            job.stop()
        }
        waiting.resume(throwing: CancellationError())
    }
}
