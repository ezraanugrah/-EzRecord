import AVFoundation
import Combine
import CoreAudio

/// A microphone EZ Capture can record from.
struct AudioInput: Identifiable, Equatable {
    let id: String
    let name: String
    let builtIn: Bool
    let bluetooth: Bool
}

enum Microphones {
    /// Real microphones, the Mac's own first. Virtual devices (BlackHole, Teams Audio…) are left out:
    /// they carry the Mac's sound, which "System audio" already records.
    static func list() -> [AudioInput] {
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        ).devices
        var seen = Set<String>()
        let inputs: [AudioInput] = devices.compactMap { device in
            guard seen.insert(device.uniqueID).inserted else { return nil }
            let transport = UInt32(bitPattern: device.transportType)
            if transport == kAudioDeviceTransportTypeVirtual || transport == kAudioDeviceTransportTypeAggregate {
                return nil
            }
            return AudioInput(
                id: device.uniqueID,
                name: device.localizedName,
                builtIn: transport == kAudioDeviceTransportTypeBuiltIn,
                bluetooth: transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
            )
        }
        return inputs.filter(\.builtIn) + inputs.filter { !$0.builtIn }
    }

    /// The chosen microphone if it is connected, otherwise the Mac's own microphone.
    /// (macOS's default input is often Bluetooth earbuds, which records at phone quality and
    /// makes the earbuds sound worse while recording.)
    static func resolve(savedID: String, in inputs: [AudioInput]) -> AudioInput? {
        inputs.first { $0.id == savedID } ?? inputs.first { $0.builtIn } ?? inputs.first
    }
}

/// The microphone list for the menu, kept up to date when devices are plugged in or out.
@MainActor
final class MicrophoneList: ObservableObject {
    @Published private(set) var inputs: [AudioInput] = []
    private let settings: AppSettings
    private var observers: [AnyCancellable] = []

    init(settings: AppSettings) {
        self.settings = settings
        refresh()
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &observers)
        }
    }

    func refresh() {
        let found = Microphones.list()
        if found != inputs { inputs = found }
    }

    var selected: AudioInput? { Microphones.resolve(savedID: settings.microphoneDeviceID, in: inputs) }
}
