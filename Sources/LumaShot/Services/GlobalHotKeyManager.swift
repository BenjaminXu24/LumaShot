import AppKit
import Carbon

enum GlobalHotKeyAction: Equatable {
    case capture(CaptureMode)
    case record(RecordingMode)
    case stopRecording
}

/// Registers application-wide shortcuts without taking over macOS screenshot shortcuts.
@MainActor
final class GlobalHotKeyManager {
    private let onAction: (GlobalHotKeyAction) -> Void
    private var hotKeys: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private let signature: OSType = 0x4C554D41 // LUMA

    init(onAction: @escaping (GlobalHotKeyAction) -> Void) {
        self.onAction = onAction
    }

    convenience init(onCapture: @escaping (CaptureMode) -> Void) {
        self.init(onAction: { action in
            if case .capture(let mode) = action { onCapture(mode) }
        })
    }

    @discardableResult
    func registerDefaults() -> [String] {
        unregisterAll()
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handlerStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            lumaShotHotKeyHandler,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
        guard handlerStatus == noErr else {
            return ["无法启用全局快捷键（错误 \(handlerStatus)），仍可使用菜单栏截图。"]
        }

        let bindings: [(UInt32, UInt32, String)] = [
            (1, UInt32(kVK_ANSI_1), "1"),
            (2, UInt32(kVK_ANSI_2), "2"),
            (3, UInt32(kVK_ANSI_3), "3"),
            (4, UInt32(kVK_ANSI_4), "4"),
            (5, UInt32(kVK_ANSI_5), "5"),
            (6, UInt32(kVK_ANSI_6), "6"),
            (7, UInt32(kVK_ANSI_7), "7"),
            (8, UInt32(kVK_ANSI_0), "0")
        ]
        var errors: [String] = []
        for binding in bindings {
            var hotKey: EventHotKeyRef?
            let identifier = EventHotKeyID(signature: signature, id: binding.0)
            let status = RegisterEventHotKey(
                binding.1,
                UInt32(controlKey | shiftKey),
                identifier,
                GetApplicationEventTarget(),
                0,
                &hotKey
            )
            if status == noErr, let hotKey {
                hotKeys.append(hotKey)
            } else {
                errors.append("快捷键 ⌃⇧\(binding.2) 被占用或无法注册（错误 \(status)）。")
            }
        }
        return errors
    }

    func unregisterAll() {
        for hotKey in hotKeys {
            UnregisterEventHotKey(hotKey)
        }
        hotKeys.removeAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }

    fileprivate func handle(identifier: EventHotKeyID) {
        guard identifier.signature == signature else { return }
        switch identifier.id {
        case 1: onAction(.capture(.region))
        case 2: onAction(.capture(.window))
        case 3: onAction(.capture(.fullscreen))
        case 4: onAction(.capture(.scroll))
        case 5: onAction(.record(.region))
        case 6: onAction(.record(.window))
        case 7: onAction(.record(.fullscreen))
        case 8: onAction(.stopRecording)
        default: break
        }
    }

    deinit {
        for hotKey in hotKeys {
            UnregisterEventHotKey(hotKey)
        }
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
    }
}

private let lumaShotHotKeyHandler: EventHandlerUPP = { _, event, userData in
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var identifier = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &identifier
    )
    guard status == noErr else { return status }
    let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    Task { @MainActor in
        manager.handle(identifier: identifier)
    }
    return noErr
}
