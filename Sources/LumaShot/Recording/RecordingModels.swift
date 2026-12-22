import CoreGraphics
import Foundation

enum RecordingMode: String, CaseIterable, Identifiable, Equatable {
    case region, window, fullscreen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .region: return "区域录屏"
        case .window: return "窗口录屏"
        case .fullscreen: return "全屏录屏"
        }
    }

    var subtitle: String {
        switch self {
        case .region: return "框选一块屏幕后开始"
        case .window: return "只录指定窗口画面"
        case .fullscreen: return "录下鼠标所在显示器"
        }
    }

    var symbol: String {
        switch self {
        case .region: return "rectangle.dashed"
        case .window: return "macwindow.on.rectangle"
        case .fullscreen: return "record.circle"
        }
    }

    var keyNumber: String {
        switch self {
        case .region: return "5"
        case .window: return "6"
        case .fullscreen: return "7"
        }
    }

    var shortcut: String { "⌃ ⇧ " + keyNumber }

    var selectionPrompt: String {
        switch self {
        case .region: return "拖动选择录屏区域  ·  Shift 正方形  ·  方向键微调  ·  Esc 取消"
        case .window: return "点击要录制的窗口  ·  Esc 取消"
        case .fullscreen: return "将录制鼠标所在的显示器"
        }
    }
}

enum RecordingPhase: String, Equatable {
    case idle
    case preparing
    case selecting
    case configuring
    case starting
    case recording
    case stopping
    case completed
    case failed
}

enum MicrophoneAuthorization: Equatable {
    case notDetermined, authorized, denied, restricted
}

struct RecordingAudioOptions: Equatable {
    var capturesSystemAudio = true
    var capturesMicrophone = false
}

struct RecordingAudioPlan: Equatable {
    var capturesSystemAudio: Bool
    var capturesMicrophone: Bool
    var microphoneNotice: String?
}

enum RecordingAudioPolicy {
    static let deniedNotice = "未获得麦克风权限，本次只录画面和系统声音。可在「系统设置 → 隐私与安全性 → 麦克风」中开启。"
    static let unavailableNotice = "没有可用的麦克风，本次只录画面和系统声音。"

    static func resolve(
        requested: RecordingAudioOptions,
        microphone: MicrophoneAuthorization,
        microphoneAvailable: Bool
    ) -> RecordingAudioPlan {
        var plan = RecordingAudioPlan(
            capturesSystemAudio: requested.capturesSystemAudio,
            capturesMicrophone: false,
            microphoneNotice: nil
        )
        guard requested.capturesMicrophone else { return plan }
        switch microphone {
        case .authorized:
            if microphoneAvailable {
                plan.capturesMicrophone = true
            } else {
                plan.microphoneNotice = unavailableNotice
            }
        case .denied, .restricted:
            plan.microphoneNotice = deniedNotice
        case .notDetermined:
            plan.microphoneNotice = deniedNotice
        }
        return plan
    }
}

struct RecordingPixelSize: Equatable {
    var width: Int
    var height: Int
}

enum RecordingGeometry {
    static let h264MaximumSide = 4096
    static let minimumPixelSide = 2

    /// H.264 requires even dimensions. Values below 2 become 2 so the encoder can start.
    static func evenAligned(width: Int, height: Int) -> RecordingPixelSize {
        RecordingPixelSize(
            width: max(minimumPixelSide, width & ~1),
            height: max(minimumPixelSide, height & ~1)
        )
    }

    /// Convert a point-sized capture into encoder pixels, cropping a leftover odd pixel.
    static func alignedCapture(pointWidth: CGFloat, pointHeight: CGFloat, scale: CGFloat) -> (
        pixels: RecordingPixelSize,
        pointWidth: CGFloat,
        pointHeight: CGFloat
    ) {
        let safeScale = max(scale, 1)
        let rawWidth = max(1, Int((pointWidth * safeScale).rounded(.towardZero)))
        let rawHeight = max(1, Int((pointHeight * safeScale).rounded(.towardZero)))
        var pixels = evenAligned(width: rawWidth, height: rawHeight)
        if max(pixels.width, pixels.height) > h264MaximumSide {
            let factor = CGFloat(h264MaximumSide) / CGFloat(max(pixels.width, pixels.height))
            pixels = evenAligned(
                width: Int((CGFloat(pixels.width) * factor).rounded(.towardZero)),
                height: Int((CGFloat(pixels.height) * factor).rounded(.towardZero))
            )
        }
        return (
            pixels,
            CGFloat(pixels.width) / safeScale,
            CGFloat(pixels.height) / safeScale
        )
    }
}

enum RecordingClock {
    static func format(_ elapsed: TimeInterval) -> String {
        let total = max(0, Int(elapsed.rounded(.towardZero)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

enum RecordingOutput {
    static let partialPrefix = ".partial-"

    static func recordingsDirectory(fileManager: FileManager = .default) -> URL {
        if let movies = fileManager.urls(for: .moviesDirectory, in: .userDomainMask).first {
            return movies.appendingPathComponent("LumaShot", isDirectory: true)
        }
        return fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LumaShot", isDirectory: true)
            .appendingPathComponent("Recordings", isDirectory: true)
    }

    static func makeFileName(date: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "拾光录屏 \(formatter.string(from: date)).mp4"
    }

    static func makePartialURL(in directory: URL, id: UUID = UUID()) -> URL {
        directory.appendingPathComponent("\(partialPrefix)\(id.uuidString).mp4")
    }

    static func isPartialFile(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix(partialPrefix) && url.pathExtension.lowercased() == "mp4"
    }

    static func removePartialFiles(in directory: URL, fileManager: FileManager = .default) {
        guard let items = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for item in items where isPartialFile(item) {
            try? fileManager.removeItem(at: item)
        }
    }
}

enum RecordingFailure: LocalizedError, Equatable {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}
