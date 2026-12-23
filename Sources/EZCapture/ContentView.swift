import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var recorder: RecorderController
    @EnvironmentObject private var ui: UIState

    private var locked: Bool { recorder.phase != .idle }

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar(height: ui.titleBarHeight) { ui.showSettings = true }

            VStack(spacing: 0) {
                HStack(spacing: 11) {
                    ForEach(CaptureMode.allCases) { mode in
                        ModeCard(mode: mode, selected: settings.mode == mode) { settings.mode = mode }
                    }
                }
                .frame(height: 92)
                .padding(.top, 20)
                .disabled(locked)
                .opacity(locked && recorder.phase != .recording ? 0.75 : 1)

                HStack(spacing: 14) {
                    ToggleCard(title: "System audio", symbol: "speaker.wave.2", subtitle: "Sound from this Mac",
                               isOn: $settings.systemAudio)
                    MicrophoneCard()
                }
                .frame(height: 43)
                .padding(.top, 21)
                .disabled(locked)

                CameraRow()
                    .frame(height: 43)
                    .padding(.top, 14)
                    .disabled(locked)

                HStack(spacing: 0) {
                    Text("Resolution").font(.system(size: 15))
                    Spacer(minLength: 12)
                    Dropdown(text: settings.resolution.title) {
                        Picker("Resolution", selection: $settings.resolution) {
                            ForEach(ResolutionOption.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    .frame(width: 158)
                    Spacer(minLength: 18)
                    Text("Frame rate").font(.system(size: 15))
                    Spacer(minLength: 12)
                    Dropdown(text: settings.frameRate.title) {
                        Picker("Frame rate", selection: $settings.frameRate) {
                            ForEach(FrameRateOption.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    .frame(width: 149)
                }
                .foregroundStyle(Theme.text)
                .padding(.leading, 14)
                .padding(.trailing, 11)
                .frame(height: 43)
                .background(CardBackground())
                .padding(.top, 14)
                .disabled(locked)

                HStack(spacing: 0) {
                    Text("Save to").font(.system(size: 15))
                    Spacer(minLength: 16)
                    Dropdown(text: settings.saveFolderName, icon: "folder") {
                        SaveFolderMenuItems()
                    }
                    .frame(width: 434)
                }
                .foregroundStyle(Theme.text)
                .padding(.leading, 14)
                .padding(.trailing, 11)
                .frame(height: 43)
                .background(CardBackground())
                .padding(.top, 14)
                .disabled(locked)

                RecordButton(phase: recorder.phase) { recorder.primaryAction() }
                    .padding(.top, 20)

                StatusLine()
                    .frame(height: 18)
                    .padding(.top, 7)
            }
            .padding(.horizontal, 18)

            Spacer(minLength: 0)
        }
        .frame(width: 578, height: 489)
        .background(Theme.window)
        .ignoresSafeArea()
        .sheet(isPresented: $ui.showSettings) {
            SettingsView()
                .environmentObject(settings)
        }
        .background(
            Color.clear
                .sheet(isPresented: $recorder.showWindowPicker, onDismiss: { recorder.windowPickerDismissed() }) {
                    WindowPickerView()
                        .environmentObject(recorder)
                }
        )
    }
}

/// Microphone on/off; the title opens a menu to choose which microphone.
struct MicrophoneCard: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var recorder: RecorderController
    @EnvironmentObject private var microphones: MicrophoneList

    var body: some View {
        ToggleCard(title: "Microphone", symbol: "mic", subtitle: shortName,
                   isOn: Binding(get: { settings.microphone }, set: { recorder.setMicrophone($0) })) {
            Menu {
                if microphones.inputs.isEmpty {
                    Text("No microphone found")
                } else {
                    Section("Record sound from") {
                        Picker("Microphone", selection: Binding(
                            get: { microphones.selected?.id ?? "" },
                            set: { settings.microphoneDeviceID = $0 }
                        )) {
                            ForEach(microphones.inputs) { input in
                                Text(input.bluetooth ? "\(input.name) (Bluetooth)" : input.name).tag(input.id)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text("Microphone").font(.system(size: 15))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Choose the microphone")
            .onAppear { microphones.refresh() }
        }
        .help(microphones.selected?.name ?? "")
    }

    /// "MacBook Pro Microphone" → "MacBook Pro", so it fits under the title.
    private var shortName: String {
        guard let name = microphones.selected?.name else { return "No microphone found" }
        let trimmed = name.replacingOccurrences(of: " Microphone", with: "", options: [.caseInsensitive, .anchored, .backwards])
        return trimmed.isEmpty ? name : trimmed
    }
}

/// Camera on/off, which camera, and how the camera bubble looks.
struct CameraRow: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var recorder: RecorderController
    @EnvironmentObject private var camera: CameraManager

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "video")
                .font(.system(size: 17, weight: .regular))
                .frame(width: 28)
            Text("Camera")
                .font(.system(size: 15))
                .padding(.leading, 12)
            Spacer(minLength: 14)
            Dropdown(text: camera.selectedName, icon: settings.cameraShape == .circle ? "circle" : "rectangle") {
                CameraMenuItems()
            }
            .frame(width: 300)
            Spacer(minLength: 14)
            Toggle("Camera", isOn: Binding(
                get: { settings.camera },
                set: { recorder.setCamera($0) }
            ))
            .toggleStyle(PillToggleStyle())
            .labelsHidden()
        }
        .foregroundStyle(Theme.text)
        .padding(.leading, 13)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CardBackground())
    }
}

struct CameraMenuItems: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var camera: CameraManager

    var body: some View {
        if camera.devices.isEmpty {
            Text("No camera found")
        } else {
            Section("Camera") {
                Picker("Camera", selection: Binding(
                    get: { camera.effectiveDeviceID ?? "" },
                    set: { settings.cameraDeviceID = $0 }
                )) {
                    ForEach(camera.devices) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
        Section("Shape") {
            Picker("Shape", selection: $settings.cameraShape) {
                ForEach(CameraShape.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Section("Size") {
            Picker("Size", selection: $settings.cameraSize) {
                ForEach(CameraSize.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Section {
            Toggle("Mirror", isOn: $settings.cameraMirror)
        }
    }
}

struct HeaderBar: View {
    let height: CGFloat
    let onSettings: () -> Void

    var body: some View {
        ZStack {
            Text("EZ Capture")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.text)
            HStack {
                Spacer()
                Button(action: onSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 19, weight: .regular))
                        .foregroundStyle(Theme.text.opacity(0.92))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Settings")
                .accessibilityLabel("Settings")
                .padding(.trailing, 13)
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.separator).frame(height: 1)
        }
    }
}

struct SaveFolderMenuItems: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let presets = AppSettings.presetFolders
        ForEach(presets, id: \.path) { url in
            Button {
                settings.saveFolderPath = url.path
            } label: {
                if url.path == settings.saveFolderPath {
                    Label(FileManager.default.displayName(atPath: url.path), systemImage: "checkmark")
                } else {
                    Text(FileManager.default.displayName(atPath: url.path))
                }
            }
        }
        if !presets.contains(where: { $0.path == settings.saveFolderPath }) {
            Divider()
            Button {
            } label: {
                Label(settings.saveFolderName, systemImage: "checkmark")
            }
        }
        Divider()
        Button("Choose Folder…") { chooseFolder() }
        Button("Show in Finder") {
            NSWorkspace.shared.open(settings.saveFolder)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where EZ Capture saves recordings"
        panel.directoryURL = settings.saveFolder
        if panel.runModal() == .OK, let url = panel.url {
            settings.saveFolderPath = url.path
        }
    }
}

/// After saving: which sounds are in the video.
struct SoundNote: View {
    let sound: SoundReport

    private var heard: [String] {
        var parts: [String] = []
        if sound.systemAudio && sound.heardSystem { parts.append("Mac") }
        if sound.microphone && sound.heardMicrophone { parts.append("mic") }
        return parts
    }

    var body: some View {
        HStack(spacing: 4) {
            Text("·").foregroundStyle(Theme.secondaryText)
            if sound.microphone && !sound.heardMicrophone {
                Image(systemName: "mic.slash.fill").font(.system(size: 11)).foregroundStyle(Theme.warning)
                Text("Mic was silent").foregroundStyle(Theme.warning)
            } else if heard.isEmpty {
                Image(systemName: "speaker.slash.fill").font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                Text("No sound").foregroundStyle(Theme.secondaryText)
            } else {
                Image(systemName: "waveform").font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                Text("Sound: " + heard.joined(separator: " + ")).foregroundStyle(Theme.secondaryText)
            }
        }
        .fixedSize()
        .help(sound.microphone && !sound.heardMicrophone
              ? "The microphone was on but picked up nothing. Check the microphone chosen under Microphone."
              : "Sounds in this video")
    }
}

struct StatusLine: View {
    @EnvironmentObject private var recorder: RecorderController
    @State private var hovered = false

    var body: some View {
        Group {
            switch recorder.status {
            case .ready:
                Text("Ready to record").foregroundStyle(Theme.secondaryText)
            case .info(let text):
                Text(text).foregroundStyle(Theme.secondaryText)
            case .recording:
                HStack(spacing: 7) {
                    Circle().fill(Theme.red).frame(width: 8, height: 8)
                    Text("Recording  \(TimeFormat.clock(recorder.elapsed))")
                        .monospacedDigit()
                        .foregroundStyle(Theme.text)
                    if recorder.recordingSound.systemAudio {
                        LevelMeter(symbol: "speaker.wave.2.fill", level: recorder.levels.system, label: "System audio level")
                            .padding(.leading, 6)
                    }
                    if recorder.recordingSound.microphone {
                        LevelMeter(symbol: "mic.fill", level: recorder.levels.microphone, label: "Microphone level")
                            .padding(.leading, 4)
                    }
                }
            case .saved(let url, let sound):
                HStack(spacing: 8) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green.opacity(0.85))
                            Text("Saved “\(url.lastPathComponent)”")
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .underline(hovered)
                                .foregroundStyle(Theme.text.opacity(0.9))
                        }
                    }
                    .buttonStyle(.plain)
                    .onHover { hovered = $0 }
                    .help("Show in Finder")
                    if let sound {
                        SoundNote(sound: sound)
                    }
                }
            case .error(let text, let link):
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    Text(text).lineLimit(1).truncationMode(.tail).foregroundStyle(Theme.text.opacity(0.9))
                        .help(text)
                    if let link {
                        Button("Open Settings") { link.open() }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.accentTop)
                            .fixedSize()
                    }
                }
            }
        }
        .font(.system(size: 13.5))
        .frame(maxWidth: .infinity)
    }
}
