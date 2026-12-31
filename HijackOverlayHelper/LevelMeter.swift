@preconcurrency import AVFoundation

/// Reads the sound level of one audio input device, such as the virtual device a session plays into.
/// The capture session is touched only on `queue`; `level` only reads the output's meter.
final class LevelMeter: @unchecked Sendable {
    private let session = AVCaptureSession()
    private let output = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "level-meter")

    static var deviceNames: [String] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map(\.localizedName)
    }

    /// macOS asks for microphone access on the first call: it gives no level without it, even for a virtual device.
    func start(deviceName: String) {
        AVCaptureDevice.requestAccess(for: .audio) { [self] granted in
            guard granted else { return }
            queue.async { [self] in
                session.stopRunning()
                session.inputs.forEach(session.removeInput)
                let devices = AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
                guard let device = devices.first(where: { $0.localizedName == deviceName }),
                      let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
                session.addInput(input)
                if session.outputs.isEmpty, session.canAddOutput(output) { session.addOutput(output) }
                session.startRunning()
            }
        }
    }

    func stop() {
        queue.async { [self] in session.stopRunning() }
    }

    /// 0 (silence) to 1. nil: nothing is captured, for example access was refused or the device is gone.
    var level: Float? {
        guard session.isRunning, let channel = output.connections.first?.audioChannels.first else { return nil }
        // shortcut: below -50 dB counts as silence, make it a setting if a noisy device never reads as silent.
        return LevelMeter.level(decibels: channel.averagePowerLevel)
    }

    static func level(decibels: Float) -> Float {
        decibels.isFinite ? min(1, max(0, (decibels + 50) / 50)) : 0
    }
}
