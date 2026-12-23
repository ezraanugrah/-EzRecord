import SwiftUI

/// Rounded card used for every block in the window.
struct CardBackground: View {
    var selected = false
    var hovered = false
    var cornerRadius: CGFloat = 10

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(
                selected
                    ? AnyShapeStyle(LinearGradient(colors: [Theme.selectedTop, Theme.selectedBottom], startPoint: .top, endPoint: .bottom))
                    : AnyShapeStyle(hovered ? Theme.cardHover : Theme.card)
            )
            .overlay(
                shape.strokeBorder(selected ? Theme.accent : Theme.cardBorder, lineWidth: selected ? 2 : 1)
            )
    }
}

/// One of the three big buttons: Full Screen, Selected Area, Window.
struct ModeCard: View {
    let mode: CaptureMode
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 9) {
                Group {
                    if mode == .fullScreen {
                        MonitorIcon().frame(width: 38, height: 31)
                    } else {
                        Image(systemName: mode.symbol)
                            .font(.system(size: 33, weight: .light))
                    }
                }
                .frame(height: 36)
                Text(mode.title)
                    .font(.system(size: 15.5, weight: .medium))
            }
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CardBackground(selected: selected, hovered: hovered))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Outline monitor (screen, neck, foot) like the design's Full Screen icon.
struct MonitorIcon: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let line: CGFloat = 2
            let screenHeight = h * 0.76
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(lineWidth: line)
                    .frame(width: w, height: screenHeight)
                Rectangle()
                    .frame(width: line, height: h - screenHeight - line)
                    .offset(y: screenHeight)
                Capsule()
                    .frame(width: w * 0.42, height: line)
                    .offset(y: h - line)
            }
            .frame(width: w, height: h, alignment: .top)
        }
    }
}

/// Purple pill switch from the design.
struct PillToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { configuration.isOn.toggle() }
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Theme.accent : Theme.toggleOff)
                    .frame(width: 40, height: 22)
                Circle()
                    .fill(Color.white)
                    .frame(width: 18, height: 18)
                    .padding(2)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// System audio / Microphone card with an icon, a label and a switch.
struct ToggleCard<Title: View>: View {
    let title: String
    let symbol: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    @ViewBuilder var titleView: () -> Title

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .regular))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 0) {
                titleView()
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 2)
            Toggle(title, isOn: $isOn)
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

extension ToggleCard where Title == Text {
    init(title: String, symbol: String, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.init(title: title, symbol: symbol, subtitle: subtitle, isOn: isOn) {
            Text(title).font(.system(size: 15))
        }
    }
}

/// A small sound meter: icon plus a bar that fills with the level (−50 dB … 0 dB).
struct LevelMeter: View {
    let symbol: String
    let level: Float
    let label: String

    private var fraction: CGFloat {
        let db = 20 * log10(max(Double(level), 0.000_01))
        return CGFloat(min(max((db + 50) / 50, 0), 1))
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.text.opacity(0.14))
                Capsule()
                    .fill(fraction > 0.9 ? Theme.warning : Color.green.opacity(0.85))
                    .frame(width: 38 * fraction)
                    .animation(.linear(duration: 0.08), value: fraction)
            }
            .frame(width: 38, height: 5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}

/// The look of a closed dropdown: value, optional leading icon, chevron.
struct DropdownLabel: View {
    let text: String
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 9) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
            }
            Text(text)
                .font(.system(size: 15))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(Theme.text)
        .padding(.leading, icon == nil ? 9 : 11)
        .padding(.trailing, 10)
        .frame(height: 26)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.fieldBorder, lineWidth: 1))
        .contentShape(Rectangle())
        // One element for VoiceOver ("Desktop"), not the folder icon and chevron separately.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// A dropdown that opens a native menu.
struct Dropdown<Items: View>: View {
    let text: String
    var icon: String? = nil
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu {
            items()
        } label: {
            DropdownLabel(text: text, icon: icon)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityValue(text)
    }
}

/// The big purple Start / red Stop button.
struct RecordButton: View {
    let phase: RecorderController.Phase
    let action: () -> Void

    private var isStop: Bool { phase == .recording }

    private var title: String {
        switch phase {
        case .idle: "Start Recording"
        case .selecting: "Select an area…"
        case .pickingWindow: "Choose a window…"
        case .countdown(let n): "Starting in \(n)…"
        case .starting: "Starting…"
        case .recording: "Stop Recording"
        case .stopping: "Saving…"
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                if isStop {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 15, height: 15)
                } else if phase == .stopping || phase == .starting {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    ZStack {
                        Circle().fill(Theme.red)
                        Circle().strokeBorder(Color.white, lineWidth: 2.5)
                    }
                    .frame(width: 22, height: 22)
                }
                Text(title)
                    .font(.system(size: 19, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 45)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(
                        colors: isStop ? [Theme.stopTop, Theme.stopBottom] : [Theme.accentTop, Theme.accentBottom],
                        startPoint: .top, endPoint: .bottom
                    ))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .keyboardShortcut("r", modifiers: .command)
        .disabled(!(phase == .idle || phase == .recording))
    }
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.06 : 0)
            .scaleEffect(configuration.isPressed ? 0.995 : 1)
    }
}

/// Small purple button used in sheets ("Done", "Start Recording" on the area overlay).
struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.accentTop, Theme.accentBottom], startPoint: .top, endPoint: .bottom))
            )
            .brightness(configuration.isPressed ? -0.06 : 0)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Theme.field)
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.fieldBorder, lineWidth: 1))
            )
            .brightness(configuration.isPressed ? -0.05 : 0)
    }
}
