import CoreAudio
import Foundation
import Observation
import SonyHeadphonesKit

/// Observes what the Mac plays through and whether something is playing, without
/// recording or reading audio samples.
///
/// The device's own "running" flag can't tell: while Timbre's effects are on,
/// Timbre itself keeps the device running, even in silence. So this watches
/// which other processes are running audio output, and to which device. Core
/// Audio notifies on every change, so there is no polling.
@MainActor
@Observable
final class PlaybackMonitor {
    private(set) var isPlaying = false
    /// True while supported headphones are the Mac's sound output, i.e. connected for audio.
    private(set) var headphonesAreOutput = false
    /// The current sound output's Core Audio UID, which carries a Bluetooth device's address.
    private(set) var outputUID: String?
    /// What the Mac is playing through, and that output's name (e.g. "MacBook Pro Speakers").
    private(set) var outputKind: OutputKind = .other
    private(set) var outputName: String?
    @ObservationIgnored private var watchedDevice: AudioDeviceID?
    @ObservationIgnored private var processes: [AudioObjectID] = []
    @ObservationIgnored private let changeListener: AudioObjectPropertyListenerBlock
    @ObservationIgnored private var runningAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    @ObservationIgnored private var processRunningAddress = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyIsRunningOutput,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    @ObservationIgnored private var processDevicesAddress = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyDevices,
        mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)

    init() {
        weak var weakSelf: PlaybackMonitor?
        changeListener = { _, _ in Task { @MainActor in weakSelf?.refresh() } }
        weakSelf = self
        let system = AudioObjectID(kAudioObjectSystemObject)
        var defaultOutput = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(system, &defaultOutput, .main) { _, _ in
            Task { @MainActor in weakSelf?.watchDefaultOutput() }
        }
        var processList = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(system, &processList, .main) { _, _ in
            Task { @MainActor in weakSelf?.watchProcesses() }
        }
        watchProcesses()
        watchDefaultOutput()
    }

    /// Re-checks the current output, e.g. once renamed headphones have been identified.
    func recheck() { watchDefaultOutput() }

    private func watchDefaultOutput() {
        if let watchedDevice {
            AudioObjectRemovePropertyListenerBlock(watchedDevice, &runningAddress, .main, changeListener)
        }
        watchedDevice = nil
        headphonesAreOutput = false
        let output = AudioDevices.defaultOutput()
        outputUID = output?.uid
        outputName = output?.name
        outputKind = output.map { HeadphonesRegistry.kind(name: $0.name, uid: $0.uid) } ?? .other
        if let output {
            // Followed for any output: playback motion shows for the Mac's speakers too.
            watchedDevice = output.id
            headphonesAreOutput = outputKind.isHeadphones
            AudioObjectAddPropertyListenerBlock(output.id, &runningAddress, .main, changeListener)
        }
        refresh()
    }

    /// Follows every other process's output state; Timbre's own is left out.
    private func watchProcesses() {
        for process in processes {
            AudioObjectRemovePropertyListenerBlock(process, &processRunningAddress, .main, changeListener)
            AudioObjectRemovePropertyListenerBlock(process, &processDevicesAddress, .main, changeListener)
        }
        let own = AudioDevices.ownProcessObject()
        processes = Self.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList,
                                 kAudioObjectPropertyScopeGlobal).filter { $0 != own }
        for process in processes {
            AudioObjectAddPropertyListenerBlock(process, &processRunningAddress, .main, changeListener)
            AudioObjectAddPropertyListenerBlock(process, &processDevicesAddress, .main, changeListener)
        }
        refresh()
    }

    private func refresh() {
        // Development preview of the playback motion without headphones.
        if ProcessInfo.processInfo.environment["XM6_DEMO_PLAYING"] == "1" { isPlaying = true; return }
        guard let device = watchedDevice else { isPlaying = false; return }
        guard !processes.isEmpty else {
            // No process list (older systems): fall back to the device's own flag.
            isPlaying = Self.flag(device, kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal)
            return
        }
        isPlaying = processes.contains { process in
            guard Self.flag(process, kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal) else { return false }
            let devices = Self.objects(process, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput)
            return devices.isEmpty || devices.contains(device)
        }
    }

    private static func flag(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
}
