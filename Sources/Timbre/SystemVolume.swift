import AudioToolbox
import CoreAudio
import Observation

/// The Mac's output volume for the current sound output. Over Bluetooth this is the
/// headphones' absolute (AVRCP) volume, so it stands in for headphones that have no
/// volume command of their own, like the WH-1000XM5. Follows changes made elsewhere.
@MainActor
@Observable
final class SystemVolume {
    static let shared = SystemVolume()

    /// 0…1.
    private(set) var level: Double = 0
    private(set) var available = false

    @ObservationIgnored private var device = AudioDeviceID(0)
    @ObservationIgnored private var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    @ObservationIgnored private let volumeListener: AudioObjectPropertyListenerBlock

    private init() {
        weak var weakSelf: SystemVolume?
        volumeListener = { _, _ in Task { @MainActor in weakSelf?.refresh() } }
        weakSelf = self
        var defaultOutput = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultOutput, .main) { _, _ in
            Task { @MainActor in weakSelf?.watchDefaultOutput() }
        }
        watchDefaultOutput()
    }

    func set(_ value: Double) {
        guard available else { return }
        var volume = Float32(max(0, min(1, value)))
        level = Double(volume)
        AudioObjectSetPropertyData(device, &volumeAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume)
    }

    private func watchDefaultOutput() {
        if device != 0 { AudioObjectRemovePropertyListenerBlock(device, &volumeAddress, .main, volumeListener) }
        device = AudioDevices.defaultOutput()?.id ?? 0
        if device != 0 { AudioObjectAddPropertyListenerBlock(device, &volumeAddress, .main, volumeListener) }
        refresh()
    }

    private func refresh() {
        var volume = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        available = device != 0 && AudioObjectGetPropertyData(device, &volumeAddress, 0, nil, &size, &volume) == noErr
        if available { level = Double(volume) }
    }
}
