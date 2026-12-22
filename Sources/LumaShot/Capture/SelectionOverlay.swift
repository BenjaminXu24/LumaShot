import AppKit
import ScreenCaptureKit

@MainActor
final class SelectionOverlay {
    struct Selection {
        let screen: NSScreen
        let rect: CGRect // Global Cocoa screen coordinates.
        let window: SCWindow?
    }

    private var panels: [SelectionPanel] = []
    private let mode: CaptureMode
    private let windows: [SCWindow]
    private let frozen: [CGDirectDisplayID: FrozenScreenFrame]
    private let prompt: String?
    private let minimumSize: CGFloat
    private var completion: ((Selection?) -> Void)?

    init(
        mode: CaptureMode,
        windows: [SCWindow],
        frozen: [CGDirectDisplayID: FrozenScreenFrame],
        prompt: String? = nil,
        minimumSize: CGFloat = 2,
        completion: @escaping (Selection?) -> Void
    ) {
        self.mode = mode
        self.windows = windows
        self.frozen = frozen
        self.prompt = prompt
        self.minimumSize = minimumSize
        self.completion = completion
    }

    func show() {
        for screen in NSScreen.screens {
            // Keep the user's app active while still receiving Escape and other
            // keyboard events when capture starts from a global shortcut.
            let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.isOpaque = true
            panel.backgroundColor = .black
            panel.hasShadow = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.acceptsMouseMovedEvents = true
            panel.isReleasedWhenClosed = false
            panel.sharingType = .none
            let frame = screen.displayID.flatMap { frozen[$0] }
            let view = SelectionView(
                frame: CGRect(origin: .zero, size: screen.frame.size),
                screen: screen, mode: mode, windows: windows, frozen: frame,
                prompt: prompt, minimumSize: minimumSize
            )
            view.onComplete = { [weak self] rect, window in
                self?.finish(Selection(screen: screen, rect: rect, window: window))
            }
            view.onCancel = { [weak self] in self?.finish(nil) }
            panel.contentView = view
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        if let panel = panels.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? panels.first {
            panel.makeKey()
            panel.makeFirstResponder(panel.contentView)
        }
        NSCursor.crosshair.push()
    }

    func close() {
        guard !panels.isEmpty else { return }
        panels.forEach { $0.orderOut(nil); $0.close() }
        panels.removeAll()
        NSCursor.pop()
    }

    func cancel() { finish(nil) }

    private func finish(_ selection: Selection?) {
        let callback = completion
        completion = nil
        close()
        callback?(selection)
    }
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class SelectionView: NSView {
    let screen: NSScreen
    let mode: CaptureMode
    let candidates: [SCWindow]
    let frozen: FrozenScreenFrame?
    let prompt: String?
    let minimumSize: CGFloat
    var onComplete: ((CGRect, SCWindow?) -> Void)?
    var onCancel: (() -> Void)?
    private var start: CGPoint?
    private var selection = CGRect.zero
    private var selectedWindow: SCWindow?
    private var tracking: NSTrackingArea?
    private var cursor = CGPoint.zero
    private var lastDirty = CGRect.null

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { frozen != nil }

    init(
        frame: CGRect,
        screen: NSScreen,
        mode: CaptureMode,
        windows: [SCWindow],
        frozen: FrozenScreenFrame?,
        prompt: String? = nil,
        minimumSize: CGFloat = 2
    ) {
        self.screen = screen
        self.mode = mode
        candidates = windows
        self.frozen = frozen
        self.prompt = prompt
        self.minimumSize = minimumSize
        super.init(frame: frame)
        cursor = convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let previous = selection
        cursor = convert(event.locationInWindow, from: nil)
        if mode == .window {
            updateWindowSelection()
        }
        invalidate(previous: previous, next: selection)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        cursor = convert(event.locationInWindow, from: nil)
        if mode == .window {
            updateWindowSelection()
            return
        }
        start = cursor
        selection = .zero
        invalidate(previous: .null, next: bounds)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, mode != .window else { return }
        let previous = selection
        cursor = convert(event.locationInWindow, from: nil)
        var end = cursor
        if event.modifierFlags.contains(.shift) {
            let side = max(abs(end.x - start.x), abs(end.y - start.y))
            end = CGPoint(x: start.x + (end.x >= start.x ? side : -side),
                          y: start.y + (end.y >= start.y ? side : -side))
        }
        selection = SelectionGeometry.normalized(start, end, in: bounds)
        invalidate(previous: previous, next: selection)
    }

    override func mouseUp(with event: NSEvent) {
        if mode == .window {
            guard let selectedWindow else { return }
            onComplete?(selection.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), selectedWindow)
        } else if selection.width >= (mode == .scroll ? 24 : minimumSize) && selection.height >= (mode == .scroll ? 24 : minimumSize) {
            onComplete?(selection.integral.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), nil)
        } else {
            start = nil
            selection = .zero
            invalidate(previous: bounds, next: .zero)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?(); return }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        var delta = CGPoint.zero
        switch event.keyCode {
        case 123: delta.x = -step
        case 124: delta.x = step
        case 125: delta.y = -step
        case 126: delta.y = step
        default:
            super.keyDown(with: event)
            return
        }
        nudge(by: delta)
    }

    override func rightMouseDown(with event: NSEvent) { onCancel?() }

    override func draw(_ dirtyRect: NSRect) {
        if let frozen {
            drawFrozen(frozen, dirtyRect: dirtyRect)
        } else {
            drawLiveFallback()
        }
        drawChrome()
    }

    private func drawFrozen(_ frozen: FrozenScreenFrame, dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .none
        context.draw(frozen.dimmed, in: bounds)
        if !selection.isEmpty {
            context.saveGState()
            context.clip(to: selection)
            context.draw(frozen.image, in: bounds)
            context.restoreGState()
        }
        if mode != .window, start != nil || !selection.isEmpty {
            drawMagnifier(frozen, in: context)
        }
    }

    private func drawLiveFallback() {
        let shade = NSBezierPath(rect: bounds)
        if !selection.isEmpty { shade.appendRect(selection) }
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(SelectionChrome.dimAlpha).setFill()
        shade.fill()
    }

    private func drawChrome() {
        if !selection.isEmpty {
            let radius: CGFloat = mode == .window ? 10 : 0
            let border = NSBezierPath(roundedRect: selection.insetBy(dx: -1, dy: -1), xRadius: radius, yRadius: radius)
            SelectionChrome.accent.setStroke()
            border.lineWidth = SelectionChrome.borderWidth
            border.stroke()
            if mode != .window {
                for handle in SelectionGeometry.handleRects(for: selection) {
                    NSColor.white.setFill()
                    NSBezierPath(roundedRect: handle, xRadius: 1.5, yRadius: 1.5).fill()
                    SelectionChrome.accent.setStroke()
                    let stroke = NSBezierPath(roundedRect: handle.insetBy(dx: 0.5, dy: 0.5), xRadius: 1.5, yRadius: 1.5)
                    stroke.lineWidth = SelectionChrome.handleStroke
                    stroke.stroke()
                }
            }
            let scale = frozen?.scale ?? screen.backingScaleFactor
            let pixels = SelectionGeometry.pixelSize(of: selection, scale: scale)
            let size = "\(pixels.width) × \(pixels.height)"
            let textWidth = (size as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)]).width
            drawSizeLabel(size, in: SelectionGeometry.sizeLabelRect(selection: selection, bounds: bounds, textWidth: textWidth))
        }
        let hint: String
        if let prompt {
            hint = prompt
        } else {
            switch mode {
            case .window: hint = "点击窗口截图  ·  Esc 取消"
            case .scroll: hint = "框选滚动内容区域  ·  尽量避开侧栏与固定工具栏  ·  Esc 取消"
            default: hint = "拖动选择截图区域  ·  Shift 正方形  ·  方向键微调  ·  Esc 取消"
            }
        }
        let width = min(bounds.width - 40, (prompt != nil || mode == .scroll) ? 510.0 : 430.0)
        drawPill(hint, at: CGPoint(x: (bounds.width - width) / 2, y: bounds.height - 86), width: width)
    }

    private func drawMagnifier(_ frozen: FrozenScreenFrame, in context: CGContext) {
        let loupe = SelectionGeometry.magnifierRect(cursor: cursor, bounds: bounds)
        let sample: CGFloat = SelectionChrome.magnifierSize / SelectionChrome.magnifierZoom
        let local = CGRect(x: cursor.x - sample / 2, y: cursor.y - sample / 2, width: sample, height: sample)
        let crop = SelectionGeometry.pixelCropRect(localRect: local, pointSize: frozen.pointSize, imageSize: frozen.pixelSize)
        guard crop.width >= 1, crop.height >= 1, let patch = frozen.image.cropping(to: crop) else { return }
        context.saveGState()
        context.addEllipse(in: loupe)
        context.clip()
        context.interpolationQuality = .none
        context.draw(patch, in: loupe)
        context.restoreGState()
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(2)
        context.strokeEllipse(in: loupe.insetBy(dx: 1, dy: 1))
        context.setStrokeColor(SelectionChrome.accent.cgColor)
        context.setLineWidth(1)
        context.strokeEllipse(in: loupe.insetBy(dx: 2.5, dy: 2.5))
        let cx = loupe.midX, cy = loupe.midY
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        context.setLineWidth(1)
        context.move(to: CGPoint(x: cx - 7, y: cy))
        context.addLine(to: CGPoint(x: cx + 7, y: cy))
        context.move(to: CGPoint(x: cx, y: cy - 7))
        context.addLine(to: CGPoint(x: cx, y: cy + 7))
        context.strokePath()
    }

    private func drawSizeLabel(_ text: String, in rect: CGRect) {
        NSColor(calibratedWhite: 0.08, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        (text as NSString).draw(in: rect.insetBy(dx: 6, dy: 4), withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ])
    }

    private func drawPill(_ text: String, at point: CGPoint, width: CGFloat) {
        let rect = CGRect(origin: point, size: CGSize(width: width, height: 34))
        NSColor(calibratedWhite: 0.09, alpha: 0.93).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        (text as NSString).draw(in: rect.insetBy(dx: 8, dy: 9), withAttributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ])
    }

    private func updateWindowSelection() {
        let global = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let quartz = CGPoint(x: global.x, y: primaryHeight - global.y)
        selectedWindow = candidates.first { $0.frame.contains(quartz) }
        if let selectedWindow {
            let rect = CGRect(x: selectedWindow.frame.minX, y: primaryHeight - selectedWindow.frame.maxY,
                              width: selectedWindow.frame.width, height: selectedWindow.frame.height)
            selection = rect.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        } else {
            selection = .zero
        }
    }

    private func nudge(by delta: CGPoint) {
        let previous = selection
        cursor.x = min(max(cursor.x + delta.x, bounds.minX), bounds.maxX)
        cursor.y = min(max(cursor.y + delta.y, bounds.minY), bounds.maxY)
        if let start, mode != .window {
            selection = SelectionGeometry.normalized(start, cursor, in: bounds)
        }
        invalidate(previous: previous, next: selection)
        let global = CGPoint(x: cursor.x + screen.frame.minX, y: cursor.y + screen.frame.minY)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        CGWarpMouseCursorPosition(CGPoint(x: global.x, y: primaryHeight - global.y))
    }

    private func invalidate(previous: CGRect, next: CGRect) {
        let dirty = SelectionGeometry.dirtyRect(previous: previous.isNull ? lastDirty : previous, next: next, cursor: cursor, bounds: bounds)
        lastDirty = next
        setNeedsDisplay(dirty)
        // Hint pill sits at the top; keep it fresh when the first selection appears.
        if previous.isEmpty != next.isEmpty {
            setNeedsDisplay(CGRect(x: 0, y: bounds.height - 96, width: bounds.width, height: 96))
        }
    }
}
