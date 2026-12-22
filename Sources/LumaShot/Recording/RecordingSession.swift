import Foundation

/// Single source of truth for a recording pass. UI and capture engines only
/// react to `phase`; they never keep a second busy flag of their own.
@MainActor
final class RecordingSession {
    private(set) var phase: RecordingPhase = .idle
    private(set) var mode: RecordingMode?
    private(set) var audio = RecordingAudioOptions()
    private(set) var startedAt: Date?
    private(set) var outputURL: URL?
    private(set) var lastError: String?
    private(set) var sessionID: UUID?

    var isActive: Bool {
        switch phase {
        case .idle, .completed, .failed: return false
        default: return true
        }
    }

    var isRecording: Bool { phase == .recording }
    var canStart: Bool { phase == .configuring }
    var canStop: Bool { phase == .recording || phase == .starting }
    var canCancel: Bool {
        switch phase {
        case .preparing, .selecting, .configuring, .starting, .recording: return true
        default: return false
        }
    }

    @discardableResult
    func begin(mode: RecordingMode) -> UUID? {
        guard phase == .idle || phase == .completed || phase == .failed else { return nil }
        let id = UUID()
        sessionID = id
        self.mode = mode
        audio = RecordingAudioOptions()
        startedAt = nil
        outputURL = nil
        lastError = nil
        phase = .preparing
        return id
    }

    @discardableResult
    func markSelecting(id: UUID) -> Bool {
        guard sessionID == id, phase == .preparing else { return false }
        phase = .selecting
        return true
    }

    @discardableResult
    func markConfiguring(id: UUID) -> Bool {
        guard sessionID == id, phase == .preparing || phase == .selecting else { return false }
        phase = .configuring
        return true
    }

    func updateAudio(_ options: RecordingAudioOptions) {
        guard phase == .configuring else { return }
        audio = options
    }

    @discardableResult
    func markStarting(id: UUID) -> Bool {
        guard sessionID == id, phase == .configuring else { return false }
        phase = .starting
        return true
    }

    @discardableResult
    func markRecording(id: UUID, at date: Date = Date()) -> Bool {
        guard sessionID == id, phase == .starting else { return false }
        startedAt = date
        phase = .recording
        return true
    }

    @discardableResult
    func markStopping(id: UUID) -> Bool {
        guard sessionID == id, phase == .recording || phase == .starting else { return false }
        phase = .stopping
        return true
    }

    @discardableResult
    func markCompleted(id: UUID, url: URL) -> Bool {
        guard sessionID == id, phase == .stopping else { return false }
        outputURL = url
        phase = .completed
        return true
    }

    @discardableResult
    func fail(id: UUID, message: String) -> Bool {
        guard sessionID == id, isActive else { return false }
        lastError = message
        phase = .failed
        return true
    }

    @discardableResult
    func cancel(id: UUID) -> Bool {
        guard sessionID == id, canCancel || phase == .stopping else { return false }
        phase = .idle
        startedAt = nil
        outputURL = nil
        lastError = nil
        sessionID = nil
        mode = nil
        return true
    }

    func reset() {
        phase = .idle
        mode = nil
        audio = RecordingAudioOptions()
        startedAt = nil
        outputURL = nil
        lastError = nil
        sessionID = nil
    }

    func elapsed(at date: Date = Date()) -> TimeInterval {
        guard let startedAt, phase == .recording || phase == .stopping else { return 0 }
        return max(0, date.timeIntervalSince(startedAt))
    }
}
