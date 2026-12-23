import AppKit
import AVFoundation
import Combine

enum CameraShape: String, CaseIterable, Identifiable {
    case rounded, circle
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rounded: "Rounded box"
        case .circle: "Circle"
        }
    }
}

enum CameraSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
    /// Height of the camera bubble in points.
    var height: CGFloat {
        switch self {
        case .small: 120
        case .medium: 170
        case .large: 240
        }
    }
}

struct CameraDevice: Identifiable, Equatable {
    let id: String
    let name: String
}

/// The camera feed itself. Starting and stopping a capture session blocks, so it runs on its own queue.
final class CameraCapture: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "ezcapture.camera")
    private var currentDeviceID: String?

    func start(deviceID: String?, completion: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let device = deviceID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .video)
            guard let device else { completion(false); return }
            if self.currentDeviceID != device.uniqueID {
                self.session.beginConfiguration()
                for input in self.session.inputs { self.session.removeInput(input) }
                guard let input = try? AVCaptureDeviceInput(device: device), self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    self.currentDeviceID = nil
                    completion(false)
                    return
                }
                self.session.addInput(input)
                if self.session.canSetSessionPreset(.hd1280x720) {
                    self.session.sessionPreset = .hd1280x720
                } else {
                    self.session.sessionPreset = .high
                }
                self.session.commitConfiguration()
                self.currentDeviceID = device.uniqueID
            }
            if !self.session.isRunning { self.session.startRunning() }
            completion(true)
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
        }
    }
}

/// Shows the camera in a floating bubble on screen. Because it is a real window on the screen,
/// it ends up in the recording exactly where the user put it.
@MainActor
final class CameraManager: ObservableObject {
    @Published private(set) var devices: [CameraDevice] = []

    /// Self-test and screenshots: a plain green picture instead of the real camera.
    var fake = false
    var onError: ((String) -> Void)?

    private let settings: AppSettings
    private let capture = CameraCapture()
    private lazy var bubble = CameraBubble(manager: self, session: capture.session)
    private var observers: [AnyCancellable] = []
    private var active = false

    init(settings: AppSettings) {
        self.settings = settings
        refreshDevices()
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            center.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.refreshDevices()
                    self?.apply()
                }
                .store(in: &observers)
        }
    }

    /// Starts following the settings (called once at launch, not in automated checks).
    func activate() {
        guard !active else { return }
        active = true
        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.apply() }
            .store(in: &observers)
        if settings.camera, !fake, AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    if !granted { self.settings.camera = false }
                    self.apply()
                }
            }
        }
        apply()
    }

    var effectiveDeviceID: String? {
        if devices.contains(where: { $0.id == settings.cameraDeviceID }) { return settings.cameraDeviceID }
        if let builtIn = AVCaptureDevice.default(for: .video), devices.contains(where: { $0.id == builtIn.uniqueID }) {
            return builtIn.uniqueID
        }
        return devices.first?.id
    }

    var selectedName: String {
        if fake { return "Test camera" }
        guard let id = effectiveDeviceID, let device = devices.first(where: { $0.id == id }) else { return "No camera found" }
        return device.name
    }

    /// Whether the bubble is on screen, so it should be in the recording.
    var isShowing: Bool { active && bubble.isVisible }
    var windowID: CGWindowID { bubble.windowID }
    var frame: CGRect { bubble.frame }

    func refreshDevices() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        let found = discovery.devices.map { CameraDevice(id: $0.uniqueID, name: $0.localizedName) }
        if found != devices { devices = found }
    }

    /// Shows or hides the bubble to match the settings.
    func apply() {
        guard active else { return }
        bubble.configure(shape: settings.cameraShape, size: settings.cameraSize, mirror: settings.cameraMirror, fake: fake)
        if fake {
            bubble.show()
            return
        }
        guard settings.camera, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            bubble.hide()
            capture.stop()
            return
        }
        guard let deviceID = effectiveDeviceID else {
            bubble.hide()
            capture.stop()
            return
        }
        bubble.show()
        capture.start(deviceID: deviceID) { ok in
            guard !ok else { return }
            Task { @MainActor in
                self.bubble.hide()
                self.onError?("The camera could not be started.")
            }
        }
    }

    /// Shows the green test bubble (automated checks only).
    func showTestBubble(at origin: CGPoint? = nil) {
        fake = true
        active = true
        apply()
        if let origin { bubble.setOrigin(origin) }
    }

    /// Moves the bubble into `region` (AppKit screen coordinates) if it is not already inside,
    /// so the camera is part of what gets recorded.
    func placeInside(_ region: CGRect) {
        guard bubble.isVisible, !region.isEmpty else { return }
        let frame = bubble.frame
        if region.insetBy(dx: -1, dy: -1).contains(frame) { return }
        let margin = min(24, max(0, (region.width - frame.width) / 2), max(0, (region.height - frame.height) / 2))
        var origin = CGPoint(x: region.maxX - frame.width - margin, y: region.minY + margin)
        origin.x = max(region.minX, origin.x)
        origin.y = max(region.minY, min(origin.y, region.maxY - frame.height))
        bubble.setOrigin(origin)
    }

    func moveBy(dx: CGFloat, dy: CGFloat) {
        guard bubble.isVisible else { return }
        bubble.setOrigin(CGPoint(x: bubble.frame.minX + dx, y: bubble.frame.minY + dy))
    }

    // Right-click menu on the bubble.
    func choose(shape: CameraShape) { settings.cameraShape = shape }
    func choose(size: CameraSize) { settings.cameraSize = size }
    func toggleMirror() { settings.cameraMirror.toggle() }
    func turnOff() { settings.camera = false }
    var currentShape: CameraShape { settings.cameraShape }
    var currentSize: CameraSize { settings.cameraSize }
    var mirrored: Bool { settings.cameraMirror }
}

/// The floating window that shows the camera.
@MainActor
final class CameraBubble: NSObject {
    private let panel: NSPanel
    private let view: CameraBubbleView
    private weak var manager: CameraManager?
    private var configured: (CameraShape, CameraSize, Bool, Bool)?
    private static let positionKey = "cameraBubbleOrigin"

    init(manager: CameraManager, session: AVCaptureSession) {
        self.manager = manager
        view = CameraBubbleView(session: session)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 227, height: 170),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.title = "EZ Capture Camera"
        panel.contentView = view
        view.manager = manager
        view.onMoved = { [weak self] in self?.savePosition() }
    }

    var isVisible: Bool { panel.isVisible }
    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }
    var frame: CGRect { panel.frame }

    func configure(shape: CameraShape, size: CameraSize, mirror: Bool, fake: Bool) {
        guard configured.map({ $0 != (shape, size, mirror, fake) }) ?? true else { return }
        configured = (shape, size, mirror, fake)
        let height = size.height
        let width = shape == .circle ? height : (height * 4 / 3).rounded()
        let old = panel.frame
        // Keep the bubble's centre where it was.
        let center = old.width > 0 ? CGPoint(x: old.midX, y: old.midY) : nil
        panel.setContentSize(NSSize(width: width, height: height))
        if let center {
            panel.setFrameOrigin(CGPoint(x: center.x - width / 2, y: center.y - height / 2))
        }
        view.style(cornerRadius: shape == .circle ? height / 2 : 18, mirror: mirror, fake: fake)
        panel.invalidateShadow()
        if panel.isVisible { keepOnScreen() }
    }

    func show() {
        guard !panel.isVisible else { return }
        restorePosition()
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
    }

    func setOrigin(_ origin: CGPoint) {
        panel.setFrameOrigin(origin)
        savePosition()
    }

    private func restorePosition() {
        let size = panel.frame.size
        if let saved = UserDefaults.standard.string(forKey: Self.positionKey) {
            let point = NSPointFromString(saved)
            let rect = CGRect(origin: point, size: size)
            if NSScreen.screens.contains(where: { $0.frame.intersects(rect.insetBy(dx: size.width / 3, dy: size.height / 3)) }) {
                panel.setFrameOrigin(point)
                return
            }
        }
        let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        panel.setFrameOrigin(CGPoint(x: visible.maxX - size.width - 28, y: visible.minY + 28))
    }

    private func keepOnScreen() {
        let frame = panel.frame
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(frame) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        var origin = frame.origin
        origin.x = min(max(origin.x, visible.minX), visible.maxX - frame.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - frame.height)
        if origin != frame.origin { panel.setFrameOrigin(origin) }
    }

    private func savePosition() {
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: Self.positionKey)
    }
}

/// Camera picture with rounded corners or a circle, an accent ring, drag to move, right-click for options.
final class CameraBubbleView: NSView {
    weak var manager: CameraManager?
    var onMoved: (() -> Void)?
    private let preview: AVCaptureVideoPreviewLayer
    private let testPattern = CALayer()
    private let ring = CALayer()

    init(session: AVCaptureSession) {
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        preview.videoGravity = .resizeAspectFill
        layer?.addSublayer(preview)
        testPattern.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).cgColor
        testPattern.isHidden = true
        layer?.addSublayer(testPattern)
        ring.borderColor = Theme.nsAccent.cgColor
        ring.borderWidth = 3
        layer?.addSublayer(ring)
    }

    required init?(coder: NSCoder) { fatalError() }

    func style(cornerRadius: CGFloat, mirror: Bool, fake: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = cornerRadius
        ring.cornerRadius = cornerRadius
        preview.setAffineTransform(mirror ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        testPattern.isHidden = !fake
        preview.isHidden = fake
        CATransaction.commit()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.frame = bounds
        testPattern.frame = bounds
        ring.frame = bounds
        CATransaction.commit()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
        onMoved?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let manager else { return nil }
        let menu = NSMenu()
        for shape in CameraShape.allCases {
            let item = NSMenuItem(title: shape.title, action: #selector(pickShape(_:)), keyEquivalent: "")
            item.representedObject = shape.rawValue
            item.state = manager.currentShape == shape ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for size in CameraSize.allCases {
            let item = NSMenuItem(title: size.title, action: #selector(pickSize(_:)), keyEquivalent: "")
            item.representedObject = size.rawValue
            item.state = manager.currentSize == size ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let mirror = NSMenuItem(title: "Mirror", action: #selector(toggleMirror), keyEquivalent: "")
        mirror.state = manager.mirrored ? .on : .off
        mirror.target = self
        menu.addItem(mirror)
        menu.addItem(.separator())
        let off = NSMenuItem(title: "Turn Off Camera", action: #selector(turnOff), keyEquivalent: "")
        off.target = self
        menu.addItem(off)
        return menu
    }

    @objc private func pickShape(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let shape = CameraShape(rawValue: raw) else { return }
        MainActor.assumeIsolated { manager?.choose(shape: shape) }
    }

    @objc private func pickSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let size = CameraSize(rawValue: raw) else { return }
        MainActor.assumeIsolated { manager?.choose(size: size) }
    }

    @objc private func toggleMirror() {
        MainActor.assumeIsolated { manager?.toggleMirror() }
    }

    @objc private func turnOff() {
        MainActor.assumeIsolated { manager?.turnOff() }
    }
}
