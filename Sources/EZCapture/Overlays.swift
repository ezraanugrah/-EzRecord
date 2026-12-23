import AppKit
import SwiftUI

// MARK: - Selected Area picker

struct AreaSelection {
    let displayID: CGDirectDisplayID
    /// Points, origin at the top-left of the display (what ScreenCaptureKit expects).
    let rectInDisplay: CGRect
    /// AppKit global screen coordinates (origin bottom-left).
    let globalRect: CGRect
}

/// Dims every screen and lets the user drag out the area to record.
@MainActor
final class AreaSelector {
    static let shared = AreaSelector()

    private var windows: [AreaSelectionWindow] = []
    private var completion: ((AreaSelection?) -> Void)?

    func begin(completion: @escaping (AreaSelection?) -> Void) {
        close()
        self.completion = completion
        for screen in NSScreen.screens {
            let window = AreaSelectionWindow(screen: screen, selector: self)
            windows.append(window)
            window.orderFrontRegardless()
        }
        NSApp.activate()
        let mouse = NSEvent.mouseLocation
        let first = windows.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? windows.first
        first?.makeKeyAndOrderFront(nil)
        if let first { first.makeFirstResponder(first.selectionView) }
    }

    func didStartSelecting(in view: AreaSelectionView) {
        for window in windows where window.selectionView !== view {
            window.selectionView.clearSelection()
        }
        if let window = view.window {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
        }
    }

    func confirm(_ rect: NSRect, in view: AreaSelectionView) {
        guard let window = view.window as? AreaSelectionWindow else { return }
        let screen = window.targetScreen
        let global = window.convertToScreen(view.convert(rect, to: nil))
        let frame = screen.frame
        let local = CGRect(
            x: (global.minX - frame.minX).rounded(),
            y: (frame.maxY - global.maxY).rounded(),
            width: global.width.rounded(),
            height: global.height.rounded()
        )
        finish(AreaSelection(displayID: screen.displayID, rectInDisplay: local, globalRect: global))
    }

    func cancel() { finish(nil) }

    private func finish(_ selection: AreaSelection?) {
        let done = completion
        completion = nil
        close()
        done?(selection)
    }

    private func close() {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
    }
}

final class AreaSelectionWindow: NSWindow {
    let selectionView: AreaSelectionView
    let targetScreen: NSScreen

    init(screen: NSScreen, selector: AreaSelector) {
        targetScreen = screen
        selectionView = AreaSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size), selector: selector)
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        contentView = selectionView
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class AreaSelectionView: NSView {
    private weak var selector: AreaSelector?
    private var selection: NSRect?
    private var dragOrigin: NSPoint?
    private var moveOffset: NSPoint?
    private var actionBar: NSView?

    init(frame: NSRect, selector: AreaSelector) {
        self.selector = selector
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    func clearSelection() {
        selection = nil
        removeActionBar()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        if let selection {
            dim.append(NSBezierPath(rect: selection))
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.45).setFill()
        dim.fill()

        guard let selection else {
            drawPill("Drag to select the area to record  ·  Esc to cancel",
                     center: NSPoint(x: bounds.midX, y: bounds.midY), fontSize: 15)
            return
        }

        let outline = NSBezierPath(rect: selection.insetBy(dx: -1, dy: -1))
        outline.lineWidth = 2
        Theme.nsAccent.setStroke()
        outline.stroke()

        let handleSize: CGFloat = 8
        NSColor.white.setFill()
        for point in [
            NSPoint(x: selection.minX, y: selection.minY), NSPoint(x: selection.maxX, y: selection.minY),
            NSPoint(x: selection.minX, y: selection.maxY), NSPoint(x: selection.maxX, y: selection.maxY),
        ] {
            NSBezierPath(ovalIn: NSRect(x: point.x - handleSize / 2, y: point.y - handleSize / 2, width: handleSize, height: handleSize)).fill()
        }

        let scale = window?.backingScaleFactor ?? 2
        let label = "\(Int(selection.width * scale)) × \(Int(selection.height * scale))"
        let labelY = selection.maxY + 22 < bounds.maxY ? selection.maxY + 16 : selection.maxY - 18
        drawPill(label, center: NSPoint(x: selection.minX + 52, y: labelY), fontSize: 12)
    }

    private func drawPill(_ text: String, center: NSPoint, fontSize: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let pill = NSRect(x: center.x - size.width / 2 - 10, y: center.y - size.height / 2 - 4,
                          width: size.width + 20, height: size.height + 8)
        NSColor(hex: 0x1B1C21, alpha: 0.88).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        string.draw(at: NSPoint(x: pill.minX + 10, y: pill.minY + 4))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        removeActionBar()
        if let selection, selection.contains(point) {
            moveOffset = NSPoint(x: point.x - selection.minX, y: point.y - selection.minY)
            dragOrigin = nil
        } else {
            dragOrigin = point
            moveOffset = nil
            selection = nil
            selector?.didStartSelecting(in: self)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = clamp(convert(event.locationInWindow, from: nil))
        if let origin = dragOrigin {
            selection = NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y),
                               width: abs(point.x - origin.x), height: abs(point.y - origin.y)).integral
        } else if let offset = moveOffset, var moved = selection {
            moved.origin.x = min(max(point.x - offset.x, bounds.minX), bounds.maxX - moved.width)
            moved.origin.y = min(max(point.y - offset.y, bounds.minY), bounds.maxY - moved.height)
            selection = moved.integral
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragOrigin = nil
        moveOffset = nil
        if let selection, selection.width >= 16, selection.height >= 16 {
            showActionBar(for: selection)
        } else {
            selection = nil
        }
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: selector?.cancel()                  // Esc
        case 36, 76: confirm()                        // Return / Enter
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        selector?.cancel()
    }

    private func confirm() {
        guard let selection else { return }
        selector?.confirm(selection, in: self)
    }

    private func clamp(_ point: NSPoint) -> NSPoint {
        NSPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
    }

    private func showActionBar(for selection: NSRect) {
        removeActionBar()
        let bar = NSHostingView(rootView: AreaActionBar(
            onCancel: { [weak self] in self?.selector?.cancel() },
            onRecord: { [weak self] in self?.confirm() }
        ))
        let size = bar.fittingSize
        var origin = NSPoint(x: selection.midX - size.width / 2, y: selection.minY - size.height - 12)
        if origin.y < bounds.minY + 8 {
            origin.y = selection.maxY + 12
            if origin.y + size.height > bounds.maxY - 8 {
                origin.y = selection.minY + 12
            }
        }
        origin.x = min(max(origin.x, bounds.minX + 8), bounds.maxX - size.width - 8)
        bar.frame = NSRect(origin: origin, size: size)
        addSubview(bar)
        actionBar = bar
    }

    private func removeActionBar() {
        actionBar?.removeFromSuperview()
        actionBar = nil
    }
}

private struct AreaActionBar: View {
    let onCancel: () -> Void
    let onRecord: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button("Cancel", action: onCancel)
                .buttonStyle(SecondaryButtonStyle())
            Button(action: onRecord) {
                HStack(spacing: 7) {
                    ZStack {
                        Circle().fill(Theme.red)
                        Circle().strokeBorder(Color.white, lineWidth: 1.5)
                    }
                    .frame(width: 13, height: 13)
                    Text("Start Recording")
                }
            }
            .buttonStyle(AccentButtonStyle())
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Theme.window.opacity(0.96))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 1))
        )
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Border shown around the area while it records

@MainActor
final class AreaBorderWindow {
    private var window: NSWindow?

    func show(around rect: CGRect) {
        hide()
        let padding: CGFloat = 4
        let frame = rect.insetBy(dx: -padding, dy: -padding)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isReleasedWhenClosed = false
        window.contentView = DashedBorderView(frame: NSRect(origin: .zero, size: frame.size))
        window.orderFrontRegardless()
        self.window = window
    }

    func hide() {
        window?.orderOut(nil)
        window = nil
    }
}

private final class DashedBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        path.lineWidth = 2
        path.setLineDash([8, 5], count: 2, phase: 0)
        Theme.nsAccent.setStroke()
        path.stroke()
    }
}

// MARK: - Countdown

@MainActor
final class CountdownOverlay {
    private final class Model: ObservableObject {
        @Published var value: Int
        init(value: Int) { self.value = value }
    }

    private var window: NSWindow?
    private var timer: Timer?

    /// Shows 3‑2‑1 in the middle of the screen; `tick` reports the number shown.
    func run(seconds: Int, on screen: NSScreen, tick: @escaping (Int) -> Void, completion: @escaping () -> Void) {
        cancel()
        let size: CGFloat = 170
        let frame = NSRect(x: screen.frame.midX - size / 2, y: screen.frame.midY - size / 2, width: size, height: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        let model = Model(value: seconds)
        window.contentView = NSHostingView(rootView: CountdownView(model: model))
        window.orderFrontRegardless()
        self.window = window
        tick(seconds)

        var remaining = seconds
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                remaining -= 1
                if remaining <= 0 {
                    timer.invalidate()
                    self?.close()
                    completion()
                } else {
                    model.value = remaining
                    tick(remaining)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        close()
    }

    private func close() {
        window?.orderOut(nil)
        window = nil
    }

    private struct CountdownView: View {
        @ObservedObject var model: Model

        var body: some View {
            ZStack {
                Circle().fill(Theme.window.opacity(0.9))
                Circle().strokeBorder(Theme.accent, lineWidth: 4)
                Text("\(model.value)")
                    .font(.system(size: 84, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
            }
            .padding(6)
        }
    }
}

// MARK: - Menu bar timer while recording

@MainActor
final class RecordingStatusItem: NSObject {
    private var item: NSStatusItem?
    var onStop: (() -> Void)?
    var onShowApp: (() -> Void)?

    func show() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Recording")?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [.systemRed])))
            image?.isTemplate = false
            button.image = image
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            button.title = " 00:00"
        }
        let menu = NSMenu()
        let stop = NSMenuItem(title: "Stop Recording", action: #selector(stopTapped), keyEquivalent: "")
        stop.target = self
        let show = NSMenuItem(title: "Show EZ Capture", action: #selector(showTapped), keyEquivalent: "")
        show.target = self
        menu.addItem(stop)
        menu.addItem(.separator())
        menu.addItem(show)
        item.menu = menu
        self.item = item
    }

    func update(_ elapsed: TimeInterval) {
        item?.button?.title = " " + TimeFormat.clock(elapsed)
    }

    func hide() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    @objc private func stopTapped() { onStop?() }
    @objc private func showTapped() { onShowApp?() }
}
