import AppKit
import ScreenCaptureKit
import SwiftUI

/// Lists the windows that are open on screen, with a small picture of each.
@MainActor
final class WindowListModel: ObservableObject {
    struct Item: Identifiable {
        let id: CGWindowID
        let title: String
        let appName: String
        let appIcon: NSImage?
        var thumbnail: CGImage?
    }

    @Published var items: [Item] = []
    @Published var loading = true
    @Published var errorText: String?

    private static let hiddenBundleIDs: Set<String> = [
        "com.apple.dock", "com.apple.WindowManager", "com.apple.controlcenter",
        "com.apple.notificationcenterui", "com.apple.Spotlight", "com.apple.systemuiserver",
        "com.apple.wallpaper.agent", "com.apple.screencaptureui", "com.apple.TextInputMenuAgent",
    ]

    func load() async {
        loading = true
        errorText = nil
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let myPID = ProcessInfo.processInfo.processIdentifier
            let windows = content.windows.filter { window in
                guard let app = window.owningApplication else { return false }
                return window.isOnScreen
                    && window.windowLayer == 0
                    && window.frame.width >= 80 && window.frame.height >= 60
                    && app.processID != myPID
                    && !Self.hiddenBundleIDs.contains(app.bundleIdentifier)
            }
            items = windows.map { window in
                let app = window.owningApplication
                let appName = app?.applicationName ?? "App"
                let title = (window.title?.isEmpty == false ? window.title! : appName)
                let icon = app.flatMap { NSRunningApplication(processIdentifier: $0.processID)?.icon }
                return Item(id: window.windowID, title: title, appName: appName, appIcon: icon, thumbnail: nil)
            }
            loading = false
            for window in windows {
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let config = SCStreamConfiguration()
                let aspect = max(window.frame.width, 1) / max(window.frame.height, 1)
                config.width = 320
                config.height = max(2, Int(320 / aspect))
                config.showsCursor = false
                if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                   let index = items.firstIndex(where: { $0.id == window.windowID }) {
                    items[index].thumbnail = image
                }
            }
        } catch {
            loading = false
            errorText = RecorderController.describe(error)
        }
    }
}

struct WindowPickerView: View {
    @EnvironmentObject private var recorder: RecorderController
    @StateObject private var model = WindowListModel()

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Choose a window to record")
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                Button {
                    Task { await model.load() }
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .medium))
                }
                .buttonStyle(.plain)
                .help("Refresh")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Rectangle().fill(Theme.separator).frame(height: 1)

            Group {
                if model.loading {
                    ProgressView().controlSize(.regular).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = model.errorText {
                    Text(error)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(30)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.items.isEmpty {
                    Text("No open windows found")
                        .foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(model.items) { item in
                                WindowTile(item: item) { recorder.windowPicked(item.id) }
                            }
                        }
                        .padding(16)
                    }
                }
            }

            Rectangle().fill(Theme.separator).frame(height: 1)

            HStack {
                Spacer()
                Button("Cancel") { recorder.windowPicked(nil) }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 540, height: 392)
        .foregroundStyle(Theme.text)
        .background(Theme.window)
        .task { await model.load() }
    }
}

private struct WindowTile: View {
    let item: WindowListModel.Item
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.35))
                    if let thumbnail = item.thumbnail {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .padding(5)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(height: 92)

                HStack(spacing: 6) {
                    if let icon = item.appIcon {
                        Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(item.appName)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            .padding(8)
            .background(CardBackground(selected: hovered, hovered: hovered))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(item.appName): \(item.title)")
    }
}
