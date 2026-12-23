import AppKit
import AVFoundation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private let settings = AppSettings.shared
    private let ui = UIState.shared
    private lazy var recorder = RecorderController(settings: settings)
    private lazy var microphones = MicrophoneList(settings: settings)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        buildMainMenu()

        let size = NSSize(width: 578, height: 489)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "EZ Capture"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty compact toolbar makes the title bar taller so the traffic lights sit in the middle of the header.
        let toolbar = NSToolbar(identifier: "EZCaptureToolbar")
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.backgroundColor = Theme.nsWindow
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(size)
        self.window = window

        ui.titleBarHeight = max(38, window.frame.height - window.contentLayoutRect.height)

        let root = ContentView()
            .environmentObject(settings)
            .environmentObject(recorder)
            .environmentObject(recorder.camera)
            .environmentObject(microphones)
            .environmentObject(ui)
            .environment(\.colorScheme, .dark)
        let hosting = NSHostingView(rootView: root)
        // The SwiftUI view already covers the title bar (full-size content view),
        // so the window frame itself is the design size.
        hosting.sizingOptions = []
        window.contentView = hosting
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
        window.center()
        recorder.mainWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()

        handleLaunchArguments()
        if LaunchFlags.fakeCamera {
            recorder.camera.showTestBubble()
        } else if !LaunchFlags.isAutomated {
            recorder.camera.activate()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !window.isVisible { window.makeKeyAndOrderFront(nil) }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard recorder.isRecording else { return .terminateNow }
        Task { @MainActor in
            await recorder.stopRecording()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: Menu

    private func buildMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About EZ Capture", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide EZ Capture", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit EZ Capture", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let recordItem = NSMenuItem()
        let recordMenu = NSMenu(title: "Recording")
        let toggle = NSMenuItem(title: "Start / Stop Recording", action: #selector(toggleRecording), keyEquivalent: "r")
        toggle.target = self
        recordMenu.addItem(toggle)
        recordMenu.addItem(.separator())
        for (index, mode) in CaptureMode.allCases.enumerated() {
            let item = NSMenuItem(title: mode.title, action: #selector(selectMode(_:)), keyEquivalent: "\(index + 1)")
            item.tag = index
            item.target = self
            recordMenu.addItem(item)
        }
        recordItem.submenu = recordMenu
        main.addItem(recordItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }

    @objc private func openSettings() {
        window.makeKeyAndOrderFront(nil)
        if recorder.phase == .idle { ui.showSettings = true }
    }

    @objc private func toggleRecording() {
        recorder.primaryAction()
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard recorder.phase == .idle, CaptureMode.allCases.indices.contains(sender.tag) else { return }
        settings.mode = CaptureMode.allCases[sender.tag]
    }

    // MARK: Launch arguments for the build scripts

    private func handleLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        func value(after flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }

        if args.contains("--print-window-number") {
            print("WINDOW_NUMBER=\(window.windowNumber)")
            print("TITLEBAR_HEIGHT=\(ui.titleBarHeight)")
            fflush(stdout)
        }
        if args.contains("--fake-recording") { recorder.showFakeRecording() }
        if args.contains("--show-settings") { ui.showSettings = true }

        if let path = value(after: "--merge-audio") {
            Task {
                let url = URL(fileURLWithPath: path)
                let type: AVFileType = url.pathExtension.lowercased() == "mov" ? .mov : .mp4
                _ = await AudioTrackMerger.mergeIfNeeded(url, fileType: type)
                NSApp.terminate(nil)
            }
            return
        }

        if args.contains("--selftest"), value(after: "--selftest").flatMap(Double.init) == nil {
            FileHandle.standardError.write(Data("--selftest needs the number of seconds\n".utf8))
            NSApp.terminate(nil)
        }
        if let seconds = value(after: "--selftest").flatMap(Double.init) {
            var area: CGRect?
            if let parts = value(after: "--area")?.split(separator: ",").compactMap({ Double($0) }), parts.count == 4 {
                area = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
            }
            recorder.runSelfTest(
                seconds: seconds,
                target: value(after: "--target") ?? "full",
                area: area,
                outputFolder: value(after: "--out").map { URL(fileURLWithPath: $0, isDirectory: true) },
                microphone: args.contains("--mic"),
                resolution: value(after: "--resolution").flatMap(ResolutionOption.init(rawValue:)) ?? .original,
                cameraTest: args.contains("--camera"),
                windowPID: value(after: "--window-pid").flatMap(Int32.init),
                micDevice: value(after: "--mic-device"),
                resultPath: value(after: "--result")
            )
        }
    }
}
