import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text("Settings")
                .font(.system(size: 17, weight: .bold))
                .padding(.top, 13)
                .padding(.bottom, 10)

            VStack(spacing: 8) {
                SettingsGroup {
                    SettingsRow("Show mouse cursor") {
                        Toggle("Show mouse cursor", isOn: $settings.showCursor).toggleStyle(PillToggleStyle()).labelsHidden()
                    }
                    SettingsDivider()
                    SettingsRow("Highlight mouse clicks") {
                        Toggle("Highlight mouse clicks", isOn: $settings.highlightClicks).toggleStyle(PillToggleStyle()).labelsHidden()
                    }
                    SettingsDivider()
                    SettingsRow("Countdown before recording") {
                        Dropdown(text: settings.countdown.title) {
                            Picker("Countdown", selection: $settings.countdown) {
                                ForEach(CountdownOption.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.inline).labelsHidden()
                        }
                        .frame(width: 140)
                    }
                }

                SettingsGroup {
                    SettingsRow("File format") {
                        Dropdown(text: settings.format.title) {
                            Picker("File format", selection: $settings.format) {
                                ForEach(VideoFormat.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.inline).labelsHidden()
                        }
                        .frame(width: 140)
                    }
                    SettingsDivider()
                    SettingsRow("Video codec") {
                        Dropdown(text: settings.codec.title) {
                            Picker("Video codec", selection: $settings.codec) {
                                ForEach(VideoCodec.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.inline).labelsHidden()
                        }
                        .frame(width: 140)
                    }
                    SettingsDivider()
                    SettingsRow("Show file in Finder when done") {
                        Toggle("Show file in Finder when done", isOn: $settings.revealWhenDone).toggleStyle(PillToggleStyle()).labelsHidden()
                    }
                }

                SettingsGroup {
                    SettingsRow("Hide EZ Capture while recording") {
                        Toggle("Hide EZ Capture while recording", isOn: $settings.hideWindowWhileRecording).toggleStyle(PillToggleStyle()).labelsHidden()
                    }
                    SettingsDivider()
                    SettingsRow("Full Screen records") {
                        Dropdown(text: displayTitle) {
                            Picker("Full Screen records", selection: $settings.fullScreenDisplayID) {
                                Text("The screen EZ Capture is on").tag(UInt32(0))
                                ForEach(NSScreen.screens, id: \.displayID) { screen in
                                    Text(screen.localizedName).tag(screen.displayID)
                                }
                            }
                            .pickerStyle(.inline).labelsHidden()
                        }
                        .frame(width: 190)
                    }
                }
            }
            .padding(.horizontal, 18)

            HStack {
                Text("EZ Capture \(Self.version)")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(AccentButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
        }
        .frame(width: 500)
        .foregroundStyle(Theme.text)
        .background(Theme.window)
    }

    private var displayTitle: String {
        guard settings.fullScreenDisplayID != 0,
              let screen = NSScreen.screens.first(where: { $0.displayID == settings.fullScreenDisplayID })
        else { return "This screen" }
        return screen.localizedName
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
}

private struct SettingsGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) { content() }
            .background(CardBackground())
    }
}

private struct SettingsRow<Control: View>: View {
    let title: String
    let control: () -> Control

    init(_ title: String, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.control = control
    }

    var body: some View {
        HStack {
            Text(title).font(.system(size: 14))
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 14)
        .frame(height: 33)
    }
}

private struct SettingsDivider: View {
    var body: some View {
        Rectangle().fill(Theme.separator).frame(height: 1).padding(.leading, 14)
    }
}
