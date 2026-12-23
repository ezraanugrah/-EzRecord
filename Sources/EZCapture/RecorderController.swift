import AppKit
import AVFoundation
import ScreenCaptureKit

/// Runs one recording at a time: choosing the target, countdown, recording, saving.
@MainActor
final class RecorderController: ObservableObject {
    enum Phase: Equatable {
        case idle, selecting, pickingWindow, countdown(Int), starting, recording, stopping
    }

    enum Status: Equatable {
        case ready
        case info(String)
        case recording
        case saved(URL, SoundReport?)
        case error(String, SystemSettingsLink?)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published var status: Status = .ready
    @Published var showWindowPicker = false
    /// Live sound levels while recording, for the meters under the button.
    @Published private(set) var levels = AudioLevels()
    /// Which sounds the current recording takes (system audio, microphone).
    @Published private(set) var recordingSound = SoundReport()
    private(set) var lastSoundReport: SoundReport?

    weak var mainWindow: NSWindow?
    let camera: CameraManager

    private let settings: AppSettings
    private let engine = ScreenRecorder()
    private let statusItem = RecordingStatusItem()
    private let border = AreaBorderWindow()
    private let countdown = CountdownOverlay()
    private var timer: Timer?
    private var startDate: Date?
    private var currentURL: URL?
    private var currentOptions: CaptureOptions?
    private var pendingOptions: CaptureOptions?
    private var currentTarget: CaptureTarget?
    private var follow: WindowFollow?
    private var followFrame: CGRect?
    private var followTimer: Timer?

    init(settings: AppSettings) {
        self.settings = settings
        camera = CameraManager(settings: settings)
        camera.onError = { [weak self] message in
            self?.settings.camera = false
            self?.status = .error(message, .camera)
        }
        engine.onUnexpectedStop = { [weak self] error in
            Task { @MainActor in await self?.handleUnexpectedStop(error) }
        }
        engine.onLevels = { [weak self] levels in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.phase == .recording else { return }
                    self.levels = levels
                }
            }
        }
        statusItem.onStop = { [weak self] in
            Task { @MainActor in await self?.stopRecording() }
        }
        statusItem.onShowApp = { [weak self] in self?.showMainWindow() }
    }

    var isRecording: Bool { phase == .recording }

    // MARK: Start

    /// The big button: start when idle, stop while recording.
    func primaryAction() {
        switch phase {
        case .idle: start()
        case .recording: Task { await stopRecording() }
        default: break
        }
    }

    func start() {
        guard phase == .idle else { return }
        guard ensureScreenPermission() else { return }
        var options = settings.captureOptions()
        if options.microphone && AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            options.microphone = false
            settings.microphone = false
            status = .error("Microphone access is off for EZ Capture.", .microphone)
            return
        }
        pendingOptions = options

        switch settings.mode {
        case .fullScreen:
            let screen = fullScreenTarget()
            prepare(.display(screen.displayID), screen: screen)
        case .area:
            phase = .selecting
            status = .info("Drag to select the area to record")
            AreaSelector.shared.begin { [weak self] selection in
                guard let self else { return }
                if let selection {
                    let screen = NSScreen.screens.first(where: { $0.displayID == selection.displayID }) ?? NSScreen.main
                    self.prepare(.area(displayID: selection.displayID, rect: selection.rectInDisplay, globalRect: selection.globalRect),
                                 screen: screen)
                } else {
                    self.phase = .idle
                    self.status = .ready
                    self.showMainWindow()
                }
            }
        case .window:
            phase = .pickingWindow
            status = .info("Choose a window to record")
            showWindowPicker = true
        }
    }

    func windowPicked(_ id: CGWindowID?) {
        showWindowPicker = false
        guard phase == .pickingWindow else { return }
        if let id {
            prepare(.window(id), screen: mainWindow?.screen ?? NSScreen.main)
        } else {
            phase = .idle
            status = .ready
        }
    }

    func windowPickerDismissed() {
        if phase == .pickingWindow {
            phase = .idle
            status = .ready
        }
    }

    private func prepare(_ target: CaptureTarget, screen: NSScreen?) {
        guard let options = pendingOptions else { phase = .idle; return }
        let seconds = settings.countdown.rawValue
        if seconds > 0, let screen {
            countdown.run(seconds: seconds, on: screen, tick: { [weak self] n in
                self?.phase = .countdown(n)
                self?.status = .info("Recording starts in \(n)…")
            }, completion: { [weak self] in
                Task { @MainActor in await self?.beginFromUI(target, options: options) }
            })
        } else {
            Task { await beginFromUI(target, options: options) }
        }
    }

    private func beginFromUI(_ target: CaptureTarget, options: CaptureOptions) async {
        do {
            try await begin(target, options: options)
        } catch {
            phase = .idle
            status = .error(Self.describe(error), Self.settingsLink(for: error))
            showMainWindow()
        }
    }

    private func begin(_ target: CaptureTarget, options: CaptureOptions) async throws {
        phase = .starting
        status = .info("Starting…")
        Log.debug("planning capture")
        var include: [CGWindowID] = []
        if camera.isShowing {
            // Make sure the camera is inside what gets recorded.
            if let region = Self.region(of: target) { camera.placeInside(region) }
            include = [camera.windowID]
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        let (filter, config, follow) = try await CapturePlanner.make(target: target, options: options, include: include)
        let url = try OutputFiles.newURL(in: options.folder, format: options.format)
        Log.debug("starting stream \(config.width)x\(config.height) → \(url.lastPathComponent)")
        try await engine.start(filter: filter, configuration: config, outputURL: url,
                               fileType: options.format.fileType, codec: options.codec,
                               frameRate: options.frameRate.rawValue)
        Log.debug("recording")
        currentURL = url
        currentTarget = target
        levels = AudioLevels()
        recordingSound = SoundReport(systemAudio: options.systemAudio, microphone: options.microphone)
        lastSoundReport = nil
        self.follow = follow
        followFrame = follow?.frame
        if follow != nil { startFollowing() }
        currentOptions = options
        startDate = Date()
        elapsed = 0
        phase = .recording
        status = .recording
        startTimer()
        statusItem.show()
        if case .area(_, _, let globalRect) = target {
            border.show(around: globalRect)
        }
        if options.hideWindowWhileRecording {
            mainWindow?.orderOut(nil)
        }
    }

    // MARK: Stop

    @discardableResult
    func stopRecording() async -> URL? {
        guard phase == .recording else { return nil }
        phase = .stopping
        status = .info("Saving…")
        endRecordingUI()
        do {
            let report = try await engine.stop()
            return await finishFile(report: report)
        } catch {
            return await finishFile(fallbackError: error)
        }
    }

    private func handleUnexpectedStop(_ error: Error) async {
        guard phase == .recording else { return }
        phase = .stopping
        status = .info("Saving…")
        endRecordingUI()
        do {
            let report = try await engine.finishAfterUnexpectedStop()
            _ = await finishFile(report: report)
        } catch {
            _ = await finishFile(fallbackError: error)
        }
    }

    /// Checks the file, mixes the audio tracks if needed and shows the result.
    private func finishFile(report: SoundReport? = nil, fallbackError: Error? = nil) async -> URL? {
        defer {
            phase = .idle
            currentURL = nil
            showMainWindow()
        }
        guard let url = currentURL, let options = currentOptions else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else {
            status = .error(Self.describe(fallbackError ?? RecorderError.emptyFile), nil)
            return nil
        }
        // ScreenCaptureKit creates the file readable by the owner only; make it a normal file.
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        let final = await AudioTrackMerger.mergeIfNeeded(url, fileType: options.format.fileType)
        lastSoundReport = report
        status = .saved(final, report)
        if options.revealWhenDone {
            NSWorkspace.shared.activateFileViewerSelecting([final])
        }
        return final
    }

    private func endRecordingUI() {
        timer?.invalidate()
        timer = nil
        followTimer?.invalidate()
        followTimer = nil
        follow = nil
        levels = AudioLevels()
        statusItem.hide()
        border.hide()
    }

    // MARK: Helpers

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let start = self.startDate else { return }
                self.elapsed = Date().timeIntervalSince(start)
                self.statusItem.update(self.elapsed)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Keeps recording a window (with the camera on it) when the window is moved or resized.
    private func startFollowing() {
        followTimer?.invalidate()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followWindow() }
        }
        RunLoop.main.add(timer, forMode: .common)
        followTimer = timer
    }

    private func followWindow() {
        guard let follow, let last = followFrame, let now = Self.windowFrame(follow.windowID), now != last else { return }
        followFrame = now
        let display = CGRect(origin: .zero, size: follow.displayFrame.size)
        let source = now.offsetBy(dx: -follow.displayFrame.minX, dy: -follow.displayFrame.minY).intersection(display)
        guard !source.isEmpty else { return }
        Task { await engine.updateSourceRect(source) }
        if now.size == last.size {
            // Global top-left points go down, AppKit's go up.
            camera.moveBy(dx: now.minX - last.minX, dy: -(now.minY - last.minY))
        } else if let region = Self.appKitRect(fromTopLeft: now) {
            camera.placeInside(region)
        }
    }

    /// A window's frame in global top-left points, from the window server.
    static func windowFrame(_ id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let bounds = list.first?[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
        else { return nil }
        return rect
    }

    static func appKitRect(fromTopLeft rect: CGRect) -> CGRect? {
        guard let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// What a target records, in AppKit screen coordinates.
    static func region(of target: CaptureTarget) -> CGRect? {
        switch target {
        case .display(let id):
            return NSScreen.screens.first(where: { $0.displayID == id })?.visibleFrame
        case .area(_, _, let globalRect):
            return globalRect
        case .window(let id):
            return windowFrame(id).flatMap(appKitRect(fromTopLeft:))
        }
    }

    private func fullScreenTarget() -> NSScreen {
        if settings.fullScreenDisplayID != 0,
           let chosen = NSScreen.screens.first(where: { $0.displayID == settings.fullScreenDisplayID }) {
            return chosen
        }
        return mainWindow?.screen ?? NSScreen.main ?? NSScreen.screens[0]
    }

    func showMainWindow() {
        guard let window = mainWindow else { return }
        if !window.isVisible { window.makeKeyAndOrderFront(nil) }
    }

    private func ensureScreenPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if CGRequestScreenCaptureAccess() { return true }
        status = .error("Allow EZ Capture under Screen & System Audio Recording, then reopen it.", .screenRecording)
        return false
    }

    func setCamera(_ on: Bool) {
        guard on else {
            settings.camera = false
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            settings.camera = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    self.settings.camera = granted
                    if !granted {
                        self.status = .error("Camera access is off for EZ Capture.", .camera)
                    }
                }
            }
        default:
            settings.camera = false
            status = .error("Camera access is off for EZ Capture.", .camera)
        }
    }

    func setMicrophone(_ on: Bool) {
        guard on else {
            settings.microphone = false
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            settings.microphone = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                Task { @MainActor in
                    self.settings.microphone = granted
                    if !granted {
                        self.status = .error("Microphone access is off for EZ Capture.", .microphone)
                    }
                }
            }
        default:
            settings.microphone = false
            status = .error("Microphone access is off for EZ Capture.", .microphone)
        }
    }

    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain {
            switch SCStreamError.Code(rawValue: ns.code) {
            case .userDeclined:
                return "Screen recording is not allowed for EZ Capture."
            case .noCaptureSource, .noWindowList, .noDisplayList:
                return "Nothing to record was found."
            case .userStopped:
                return "Recording was stopped by macOS."
            default:
                break
            }
        }
        return error.localizedDescription
    }

    static func settingsLink(for error: Error) -> SystemSettingsLink? {
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.Code.userDeclined.rawValue {
            return .screenRecording
        }
        return nil
    }

    // MARK: Automated check (used by scripts/selftest.sh, not by the UI)

    func runSelfTest(seconds: Double, target: String, area: CGRect?, outputFolder: URL?, microphone: Bool,
                     resolution: ResolutionOption?, cameraTest: Bool, windowPID: Int32?, micDevice: String?,
                     resultPath: String?) {
        Task {
            var result: [String: Any] = ["target": target]
            do {
                var options = settings.captureOptions()
                options.revealWhenDone = false
                options.hideWindowWhileRecording = false
                // The checks need the Mac's sound on, whatever the user last chose.
                options.systemAudio = !ProcessInfo.processInfo.arguments.contains("--no-system-audio")
                options.microphone = microphone
                if microphone {
                    let inputs = Microphones.list()
                    options.microphoneDeviceID = micDevice.flatMap { wanted in inputs.first { $0.id == wanted || $0.name == wanted } }?.id
                        ?? Microphones.resolve(savedID: "", in: inputs)?.id
                }
                if let resolution { options.resolution = resolution }
                if let outputFolder { options.folder = outputFolder }
                let screen = NSScreen.main ?? NSScreen.screens[0]
                if cameraTest {
                    // Green test bubble, started in the bottom-left corner of the screen so it has to be moved in.
                    camera.showTestBubble(at: CGPoint(x: screen.visibleFrame.minX + 10, y: screen.visibleFrame.minY + 10))
                    try await Task.sleep(nanoseconds: 300_000_000)
                }
                let captureTarget: CaptureTarget
                switch target {
                case "area":
                    let rect = area ?? CGRect(x: 100, y: 120, width: 640, height: 360)
                    let global = CGRect(x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY,
                                        width: rect.width, height: rect.height)
                    captureTarget = .area(displayID: screen.displayID, rect: rect, globalRect: global)
                case "window":
                    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    let myPID = ProcessInfo.processInfo.processIdentifier
                    let byPID = windowPID.flatMap { pid in
                        content.windows.first(where: { $0.owningApplication?.processID == pid && $0.frame.width > 100 })
                    }
                    guard let window = byPID ?? content.windows.first(where: {
                        $0.windowLayer == 0 && $0.frame.width > 200 && $0.owningApplication?.processID != myPID
                            && $0.owningApplication?.bundleIdentifier == "com.apple.finder"
                    }) ?? content.windows.first(where: {
                        $0.windowLayer == 0 && $0.frame.width > 200 && $0.owningApplication != nil
                            && $0.owningApplication?.processID != myPID
                    }) else { throw RecorderError.windowGone }
                    result["window"] = "\(window.owningApplication?.applicationName ?? "?"): \(window.title ?? "")"
                    captureTarget = .window(window.windowID)
                default:
                    captureTarget = .display(screen.displayID)
                }
                try await begin(captureTarget, options: options)
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if cameraTest, let region = currentTarget.flatMap(Self.region(of:)) {
                    // Where the bubble's centre is in the video, as a fraction from the top-left.
                    var recorded = region
                    if case .display(let id) = captureTarget, let full = NSScreen.screens.first(where: { $0.displayID == id }) {
                        recorded = full.frame
                    }
                    let bubble = camera.frame
                    result["cameraCenter"] = [(bubble.midX - recorded.minX) / recorded.width,
                                              (recorded.maxY - bubble.midY) / recorded.height]
                    if let frame = currentTarget.flatMap({ target -> CGRect? in
                        if case .window(let id) = target { return Self.windowFrame(id) } else { return nil }
                    }) {
                        result["windowFrame"] = [frame.minX, frame.minY, frame.width, frame.height]
                    }
                }
                Log.debug("stopping after \(seconds) s")
                guard let url = await stopRecording() else {
                    throw NSError(domain: "EZCapture", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(status)"])
                }
                result["ok"] = true
                result["file"] = url.path
                if let sound = lastSoundReport {
                    result["sound"] = ["systemAudio": sound.systemAudio, "microphone": sound.microphone,
                                       "heardSystem": sound.heardSystem, "heardMicrophone": sound.heardMicrophone]
                }
                result["microphoneDevice"] = options.microphoneDeviceID ?? ""
            } catch {
                result["ok"] = false
                result["error"] = "\(error)"
            }
            let data = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            if let resultPath { try? data.write(to: URL(fileURLWithPath: resultPath)) }
            print(String(data: data, encoding: .utf8) ?? "")
            NSApp.terminate(nil)
        }
    }

    /// Only for screenshots of the design (scripts/snapshot.sh).
    func showFakeRecording() {
        phase = .recording
        status = .recording
        elapsed = 12
        recordingSound = SoundReport(systemAudio: true, microphone: true)
        levels = AudioLevels(system: 0.35, microphone: 0.06)
    }
}
