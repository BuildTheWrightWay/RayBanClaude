import Foundation
import AVFoundation

/// Manages the audio session for speaking and listening.
///
/// Important for Ray-Ban Meta Gen 2: the session is configured only ONCE as
/// `.playAndRecord` + Bluetooth HFP and is not switched constantly afterwards –
/// Meta advises against reconfiguring the AVAudioSession while a glasses session
/// is open (otherwise it results in “Device unavailable”).
final class AudioSessionManager {
    static let shared = AudioSessionManager()

    private let options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP]

    /// Which microphone the app listens with
    enum Profile {
        /// Glasses microphone: needs Bluetooth HFP, i.e. an open "phone call" that drains the glasses
        case glassesMic
        /// iPhone microphone; replies still play on the glasses over A2DP (no call, better sound)
        case phoneMic
    }

    /// Last time iOS moved sound or microphone to another device
    private(set) var lastRouteChange: Date = .distantPast

    /// Wait until the route has been left alone for 2 s (at most `limit`)
    func waitUntilRouteIsQuiet(limit: TimeInterval = 6) async {
        let deadline = Date().addingTimeInterval(limit)
        while Date().timeIntervalSince(lastRouteChange) < 2, Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// Takes effect with the next `configureForVoiceChat()`
    var profile: Profile = .glassesMic

    private init() {
        setupNotifications()
    }

    /// Voice chat with Bluetooth microphone (glasses). Idempotent: changes nothing if already suitable.
    func configureForVoiceChat() throws {
        let session = AVAudioSession.sharedInstance()
        if profile == .phoneMic {
            // Not `.voiceChat`: that mode switches Bluetooth HFP on by itself
            let phoneOptions: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP]
            if session.category != .playAndRecord || session.mode != .default
                || !session.categoryOptions.contains(.allowBluetoothA2DP) || session.categoryOptions.contains(.allowBluetoothHFP) {
                try session.setCategory(.playAndRecord, mode: .default, options: phoneOptions)
            }
            try session.setActive(true)
            routeToPhoneMic()
            return
        }
        let alreadyConfigured = session.category == .playAndRecord
            && session.mode == .voiceChat
            && session.categoryOptions.isSuperset(of: options)
        if !alreadyConfigured {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
        }
        try session.setActive(true)
        routeToBluetoothMicIfAvailable()
    }

    /// Order for microphone and speaker: Ray-Ban Meta → other Bluetooth headset → iPhone.
    /// With Bluetooth voice connections (HFP), the speaker automatically follows the microphone.
    func routeToBluetoothMicIfAvailable() {
        let session = AVAudioSession.sharedInstance()
        guard let inputs = session.availableInputs else { return }
        let current = session.currentRoute.inputs.first

        // 1. The glasses always take priority – also over car, AirPods & co.
        if let glasses = inputs.first(where: Self.isMetaGlasses) {
            if current?.uid != glasses.uid { setPreferred(glasses, in: session) }
            return
        }
        // 2. Otherwise another Bluetooth headset, if one is already active or available
        if let current, Self.isBluetooth(current) { return }
        if let headset = inputs.first(where: { $0.portType == .bluetoothHFP }) ?? inputs.first(where: { $0.portType == .bluetoothLE }) {
            setPreferred(headset, in: session)
            return
        }
        print("[Audio] No glasses and no Bluetooth microphone – using the iPhone")
    }

    private func routeToPhoneMic() {
        let session = AVAudioSession.sharedInstance()
        guard session.currentRoute.inputs.first?.portType != .builtInMic,
              let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { return }
        setPreferred(mic, in: session)
    }

    private func setPreferred(_ input: AVAudioSessionPortDescription, in session: AVAudioSession) {
        do {
            try session.setPreferredInput(input)
            print("[Audio] Microphone and speaker: \(input.portName)")
        } catch {
            print("[Audio] Switching to \(input.portName) failed: \(error)")
        }
    }

    private static func isBluetooth(_ port: AVAudioSessionPortDescription) -> Bool {
        port.portType == .bluetoothHFP || port.portType == .bluetoothLE
    }

    /// Ray-Ban Meta / Oakley Meta is recognized by the Bluetooth device name
    static func isMetaGlasses(_ port: AVAudioSessionPortDescription) -> Bool {
        isBluetooth(port) && hasGlassesName(port)
    }

    private static func hasGlassesName(_ port: AVAudioSessionPortDescription) -> Bool {
        let name = port.portName.lowercased()
        return ["ray-ban", "rayban", "ray ban", "meta", "oakley"].contains { name.contains($0) }
    }

    var isBluetoothInputActive: Bool {
        AVAudioSession.sharedInstance().currentRoute.inputs.contains(where: Self.isBluetooth)
    }

    /// The glasses are connected as a speaker (A2DP). While the iPhone's microphone is in use, iOS does not
    /// list their microphone, so this is how to tell that they can be switched to.
    var areGlassesReachable: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            $0.portType == .bluetoothA2DP && Self.hasGlassesName($0)
        }
    }

    /// For display: what are the microphone and voice currently routed through?
    var currentRouteLabel: String {
        let route = AVAudioSession.sharedInstance().currentRoute
        guard let input = route.inputs.first else { return "–" }
        if Self.isMetaGlasses(input) { return "Glasses (\(input.portName))" }
        if Self.isBluetooth(input) { return input.portName }
        if let speaker = route.outputs.first(where: { $0.portType == .bluetoothA2DP }) {
            return "iPhone mic, voice on \(speaker.portName)"
        }
        return "iPhone"
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification, object: nil
        )
    }

    @objc private func handleRouteChange(notification: Notification) {
        lastRouteChange = Date()
        guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        // Glasses (back) or route changed externally → take the glasses back
        if reason == .newDeviceAvailable || reason == .override || reason == .routeConfigurationChange {
            if profile == .phoneMic { routeToPhoneMic() } else { routeToBluetoothMicIfAvailable() }
        }
    }

    @objc private func handleInterruption(notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            NotificationCenter.default.post(name: .audioInterruptionBegan, object: nil)
        case .ended:
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) {
                try? configureForVoiceChat()
                NotificationCenter.default.post(name: .audioInterruptionEnded, object: nil)
            }
        @unknown default:
            break
        }
    }
}

extension Notification.Name {
    static let audioInterruptionBegan = Notification.Name("audioInterruptionBegan")
    static let audioInterruptionEnded = Notification.Name("audioInterruptionEnded")
}
