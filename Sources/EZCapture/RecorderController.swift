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
        case saved(URL)
        case error(String, SystemSettingsLink?)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    @Published var status: Status = .ready
    @Published var showWindowPicker = false

    weak var mainWindow: NSWindow?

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

    init(settings: AppSettings) {
        self.settings = settings
        engine.onUnexpectedStop = { [weak self] error in
            Task { @MainActor in await self?.handleUnexpectedStop(error) }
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
        let (filter, config) = try await CapturePlanner.make(target: target, options: options)
        let url = try OutputFiles.newURL(in: options.folder, format: options.format)
        Log.debug("starting stream \(config.width)x\(config.height) → \(url.lastPathComponent)")
        try await engine.start(filter: filter, configuration: config, outputURL: url,
                               fileType: options.format.fileType, codec: options.codec,
                               frameRate: options.frameRate.rawValue)
        Log.debug("recording")
        currentURL = url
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
            try await engine.stop()
            return await finishFile()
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
            try await engine.finishAfterUnexpectedStop()
            _ = await finishFile()
        } catch {
            _ = await finishFile(fallbackError: error)
        }
    }

    /// Checks the file, mixes the audio tracks if needed and shows the result.
    private func finishFile(fallbackError: Error? = nil) async -> URL? {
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
        status = .saved(final)
        if options.revealWhenDone {
            NSWorkspace.shared.activateFileViewerSelecting([final])
        }
        return final
    }

    private func endRecordingUI() {
        timer?.invalidate()
        timer = nil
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
                     resolution: ResolutionOption?, resultPath: String?) {
        Task {
            var result: [String: Any] = ["target": target]
            do {
                var options = settings.captureOptions()
                options.revealWhenDone = false
                options.hideWindowWhileRecording = false
                options.microphone = microphone
                if let resolution { options.resolution = resolution }
                if let outputFolder { options.folder = outputFolder }
                let screen = NSScreen.main ?? NSScreen.screens[0]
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
                    guard let window = content.windows.first(where: {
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
                Log.debug("stopping after \(seconds) s")
                guard let url = await stopRecording() else {
                    throw NSError(domain: "EZCapture", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(status)"])
                }
                result["ok"] = true
                result["file"] = url.path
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
    }
}
