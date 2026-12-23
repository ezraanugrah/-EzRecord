import AppKit
import Combine

/// Everything the user can choose, saved between launches.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    @Published var mode: CaptureMode { didSet { defaults.set(mode.rawValue, forKey: Keys.mode) } }
    @Published var systemAudio: Bool { didSet { defaults.set(systemAudio, forKey: Keys.systemAudio) } }
    @Published var microphone: Bool { didSet { defaults.set(microphone, forKey: Keys.microphone) } }
    @Published var resolution: ResolutionOption { didSet { defaults.set(resolution.rawValue, forKey: Keys.resolution) } }
    @Published var frameRate: FrameRateOption { didSet { defaults.set(frameRate.rawValue, forKey: Keys.frameRate) } }
    @Published var saveFolderPath: String { didSet { defaults.set(saveFolderPath, forKey: Keys.saveFolder) } }
    @Published var showCursor: Bool { didSet { defaults.set(showCursor, forKey: Keys.showCursor) } }
    @Published var highlightClicks: Bool { didSet { defaults.set(highlightClicks, forKey: Keys.highlightClicks) } }
    @Published var countdown: CountdownOption { didSet { defaults.set(countdown.rawValue, forKey: Keys.countdown) } }
    @Published var format: VideoFormat { didSet { defaults.set(format.rawValue, forKey: Keys.format) } }
    @Published var codec: VideoCodec { didSet { defaults.set(codec.rawValue, forKey: Keys.codec) } }
    @Published var revealWhenDone: Bool { didSet { defaults.set(revealWhenDone, forKey: Keys.reveal) } }
    @Published var hideWindowWhileRecording: Bool { didSet { defaults.set(hideWindowWhileRecording, forKey: Keys.hideWindow) } }
    /// Empty means the Mac's own microphone.
    @Published var microphoneDeviceID: String { didSet { defaults.set(microphoneDeviceID, forKey: Keys.microphoneDevice) } }
    @Published var camera: Bool { didSet { defaults.set(camera, forKey: Keys.camera) } }
    /// Empty means the built-in camera.
    @Published var cameraDeviceID: String { didSet { defaults.set(cameraDeviceID, forKey: Keys.cameraDevice) } }
    @Published var cameraShape: CameraShape { didSet { defaults.set(cameraShape.rawValue, forKey: Keys.cameraShape) } }
    @Published var cameraSize: CameraSize { didSet { defaults.set(cameraSize.rawValue, forKey: Keys.cameraSize) } }
    @Published var cameraMirror: Bool { didSet { defaults.set(cameraMirror, forKey: Keys.cameraMirror) } }
    /// 0 means "the screen EZ Capture is on".
    @Published var fullScreenDisplayID: UInt32 { didSet { defaults.set(Int(fullScreenDisplayID), forKey: Keys.display) } }

    private enum Keys {
        static let mode = "mode"
        static let systemAudio = "systemAudio"
        static let microphone = "microphone"
        static let resolution = "resolution"
        static let frameRate = "frameRate"
        static let saveFolder = "saveFolder"
        static let showCursor = "showCursor"
        static let highlightClicks = "highlightClicks"
        static let countdown = "countdown"
        static let format = "format"
        static let codec = "codec"
        static let reveal = "revealWhenDone"
        static let hideWindow = "hideWindowWhileRecording"
        static let display = "fullScreenDisplayID"
        static let camera = "camera"
        static let microphoneDevice = "microphoneDevice"
        static let cameraDevice = "cameraDevice"
        static let cameraShape = "cameraShape"
        static let cameraSize = "cameraSize"
        static let cameraMirror = "cameraMirror"
    }

    static var desktopPath: String {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path
            ?? NSHomeDirectory() + "/Desktop"
    }

    private init() {
        defaults.register(defaults: [
            Keys.mode: CaptureMode.area.rawValue,
            Keys.systemAudio: true,
            Keys.microphone: false,
            Keys.resolution: ResolutionOption.original.rawValue,
            Keys.frameRate: FrameRateOption.fps30.rawValue,
            Keys.saveFolder: Self.desktopPath,
            Keys.showCursor: true,
            Keys.highlightClicks: false,
            Keys.countdown: CountdownOption.off.rawValue,
            Keys.format: VideoFormat.mp4.rawValue,
            Keys.codec: VideoCodec.h264.rawValue,
            Keys.reveal: true,
            Keys.hideWindow: false,
            Keys.display: 0,
            Keys.camera: false,
            Keys.microphoneDevice: "",
            Keys.cameraDevice: "",
            Keys.cameraShape: CameraShape.rounded.rawValue,
            Keys.cameraSize: CameraSize.medium.rawValue,
            Keys.cameraMirror: true,
        ])
        mode = CaptureMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .area
        systemAudio = defaults.bool(forKey: Keys.systemAudio)
        microphone = defaults.bool(forKey: Keys.microphone)
        resolution = ResolutionOption(rawValue: defaults.string(forKey: Keys.resolution) ?? "") ?? .original
        frameRate = FrameRateOption(rawValue: defaults.integer(forKey: Keys.frameRate)) ?? .fps30
        saveFolderPath = defaults.string(forKey: Keys.saveFolder) ?? Self.desktopPath
        showCursor = defaults.bool(forKey: Keys.showCursor)
        highlightClicks = defaults.bool(forKey: Keys.highlightClicks)
        countdown = CountdownOption(rawValue: defaults.integer(forKey: Keys.countdown)) ?? .off
        format = VideoFormat(rawValue: defaults.string(forKey: Keys.format) ?? "") ?? .mp4
        codec = VideoCodec(rawValue: defaults.string(forKey: Keys.codec) ?? "") ?? .h264
        revealWhenDone = defaults.bool(forKey: Keys.reveal)
        hideWindowWhileRecording = defaults.bool(forKey: Keys.hideWindow)
        fullScreenDisplayID = UInt32(clamping: defaults.integer(forKey: Keys.display))
        camera = defaults.bool(forKey: Keys.camera)
        microphoneDeviceID = defaults.string(forKey: Keys.microphoneDevice) ?? ""
        cameraDeviceID = defaults.string(forKey: Keys.cameraDevice) ?? ""
        cameraShape = CameraShape(rawValue: defaults.string(forKey: Keys.cameraShape) ?? "") ?? .rounded
        cameraSize = CameraSize(rawValue: defaults.string(forKey: Keys.cameraSize) ?? "") ?? .medium
        cameraMirror = defaults.bool(forKey: Keys.cameraMirror)
    }

    var saveFolder: URL { URL(fileURLWithPath: saveFolderPath, isDirectory: true) }

    var saveFolderName: String {
        FileManager.default.fileExists(atPath: saveFolderPath)
            ? FileManager.default.displayName(atPath: saveFolderPath)
            : (saveFolderPath as NSString).lastPathComponent
    }

    /// Folders offered in the "Save to" menu.
    static var presetFolders: [URL] {
        let fm = FileManager.default
        let dirs: [FileManager.SearchPathDirectory] = [.desktopDirectory, .documentDirectory, .downloadsDirectory, .moviesDirectory]
        return dirs.compactMap { fm.urls(for: $0, in: .userDomainMask).first }
    }

    func captureOptions() -> CaptureOptions {
        var folder = saveFolder
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir) || !isDir.boolValue {
            folder = URL(fileURLWithPath: Self.desktopPath, isDirectory: true)
        }
        return CaptureOptions(
            systemAudio: systemAudio,
            microphone: microphone,
            microphoneDeviceID: microphone ? Microphones.resolve(savedID: microphoneDeviceID, in: Microphones.list())?.id : nil,
            resolution: resolution,
            frameRate: frameRate,
            folder: folder,
            showCursor: showCursor,
            highlightClicks: highlightClicks,
            format: format,
            codec: codec,
            revealWhenDone: revealWhenDone,
            hideWindowWhileRecording: hideWindowWhileRecording
        )
    }
}

/// Small bits of UI state shared between the menu bar and SwiftUI.
@MainActor
final class UIState: ObservableObject {
    static let shared = UIState()
    @Published var showSettings = false
    /// Height of the window's title bar area, so the custom header lines up with the traffic lights.
    @Published var titleBarHeight: CGFloat = 42
}
