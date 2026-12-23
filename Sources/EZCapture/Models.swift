import AppKit
import AVFoundation
import CoreGraphics

enum CaptureMode: String, CaseIterable, Identifiable {
    case fullScreen, area, window

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullScreen: "Full Screen"
        case .area: "Selected Area"
        case .window: "Window"
        }
    }

    var symbol: String {
        switch self {
        case .fullScreen: "display"
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        }
    }
}

enum ResolutionOption: String, CaseIterable, Identifiable {
    case original, uhd2160, qhd1440, fhd1080, hd720, sd480

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Original"
        case .uhd2160: "4K (2160p)"
        case .qhd1440: "1440p"
        case .fhd1080: "1080p"
        case .hd720: "720p"
        case .sd480: "480p"
        }
    }

    /// Largest long side and short side in pixels; nil keeps the source size.
    var box: (long: CGFloat, short: CGFloat)? {
        switch self {
        case .original: nil
        case .uhd2160: (3840, 2160)
        case .qhd1440: (2560, 1440)
        case .fhd1080: (1920, 1080)
        case .hd720: (1280, 720)
        case .sd480: (854, 480)
        }
    }
}

enum FrameRateOption: Int, CaseIterable, Identifiable {
    case fps15 = 15, fps24 = 24, fps30 = 30, fps60 = 60

    var id: Int { rawValue }
    var title: String { "\(rawValue) FPS" }
}

enum CountdownOption: Int, CaseIterable, Identifiable {
    case off = 0, three = 3, five = 5, ten = 10

    var id: Int { rawValue }
    var title: String { self == .off ? "Off" : "\(rawValue) seconds" }
}

enum VideoFormat: String, CaseIterable, Identifiable {
    case mp4, mov

    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var fileExtension: String { rawValue }
    var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
}

enum VideoCodec: String, CaseIterable, Identifiable {
    case h264, hevc

    var id: String { rawValue }
    var title: String { self == .h264 ? "H.264" : "HEVC (H.265)" }
    var avCodec: AVVideoCodecType { self == .h264 ? .h264 : .hevc }
}

/// What to record, decided after the user has picked a mode and (for area/window) a target.
enum CaptureTarget {
    case display(CGDirectDisplayID)
    /// `rect` is in points with the origin at the top-left of the display; `globalRect` is in AppKit screen coordinates.
    case area(displayID: CGDirectDisplayID, rect: CGRect, globalRect: CGRect)
    case window(CGWindowID)
}

/// A snapshot of the settings used for one recording.
struct CaptureOptions {
    var systemAudio: Bool
    var microphone: Bool
    /// Which microphone (AVCaptureDevice unique ID); nil = macOS's default input.
    var microphoneDeviceID: String?
    var resolution: ResolutionOption
    var frameRate: FrameRateOption
    var folder: URL
    var showCursor: Bool
    var highlightClicks: Bool
    var format: VideoFormat
    var codec: VideoCodec
    var revealWhenDone: Bool
    var hideWindowWhileRecording: Bool
}

enum OutputSizing {
    /// Pixel size for the video. "Original" keeps the screen's own pixels; any other choice scales the
    /// picture (up or down, same shape) until it fills that size, e.g. 4K = long side 3840 or short side 2160.
    /// The codec's own limits always apply.
    static func pixelSize(points: CGSize, scale: CGFloat, resolution: ResolutionOption, codec: VideoCodec) -> CGSize {
        var width = max(points.width * scale, 2)
        var height = max(points.height * scale, 2)
        if let box = resolution.box {
            let factor = min(box.long / max(width, height), box.short / min(width, height))
            width *= factor
            height *= factor
        }
        let limit: (long: CGFloat, short: CGFloat) = codec == .h264 ? (4096, 2304) : (8192, 4320)
        let factor = min(1, limit.long / max(width, height), limit.short / min(width, height))
        width *= factor
        height *= factor
        return CGSize(width: even(width), height: even(height))
    }

    private static func even(_ value: CGFloat) -> CGFloat {
        max(2, (value / 2).rounded(.down) * 2)
    }
}

enum TimeFormat {
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

enum OutputFiles {
    /// A new, unused file URL such as "EZ Capture 2026-12-23 at 14.30.12.mp4".
    static func newURL(in folder: URL, format: VideoFormat) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: folder.path, isDirectory: &isDir) || !isDir.boolValue {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "EZ Capture \(formatter.string(from: Date()))"
        var url = folder.appendingPathComponent("\(base).\(format.fileExtension)")
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) (\(n)).\(format.fileExtension)")
            n += 1
        }
        return url
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

enum SystemSettingsLink {
    case screenRecording, microphone, camera

    var url: URL {
        switch self {
        case .camera:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!
        case .screenRecording:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        case .microphone:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
        }
    }

    func open() { NSWorkspace.shared.open(url) }
}

/// Launch options used by the automated checks and design screenshots.
enum LaunchFlags {
    static let args = ProcessInfo.processInfo.arguments
    /// Automated runs never turn on the real camera (that would ask for camera access).
    static let isAutomated = ["--selftest", "--print-window-number", "--fake-recording", "--show-settings", "--merge-audio"]
        .contains(where: args.contains)
    static let fakeCamera = args.contains("--fake-camera")
}

/// Progress lines for the self-test (stderr); silent in normal use.
enum Log {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--selftest")

    static func debug(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        FileHandle.standardError.write(Data("[EZCapture] \(message())\n".utf8))
    }
}
