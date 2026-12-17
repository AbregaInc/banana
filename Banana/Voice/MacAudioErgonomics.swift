#if BANANA_FEATURE_VOICE
import Foundation

enum AudioOutputRouteKind: Equatable, Sendable {
    case builtIn
    case wiredHeadphones
    case bluetooth
    case usb
    case other
}

struct MeetingOutputRouteSnapshot: Equatable, Sendable {
    let deviceExists: Bool
    let deviceUID: String?
    let isBuiltIn: Bool
    let isHeadphonesDataSource: Bool
    let terminalTypes: Set<UInt32>
}

enum MeetingAECOutputRouteDisposition: Equatable, Sendable {
    case physicallyClosed
    case supportedSpeaker
    case ambiguous
}

enum MeetingAECOutputRouteClassifier {
    static let headphonesTerminalType: UInt32 = 0x0302
    static let headphonesDataSourceID: UInt32 = 0x6864706E

    static func classify(
        first: MeetingOutputRouteSnapshot,
        second: MeetingOutputRouteSnapshot,
        routeStable: Bool = true
    ) -> MeetingAECOutputRouteDisposition {
        guard routeStable, first == second, second.deviceExists else {
            return .ambiguous
        }
        if (second.isBuiltIn && second.isHeadphonesDataSource)
            || second.terminalTypes.contains(headphonesTerminalType) {
            return .physicallyClosed
        }
        return .supportedSpeaker
    }
}

enum AudioInputTransport: Equatable, Sendable {
    case builtIn
    case usb
    case bluetooth
    case virtual
    case other
}

struct AudioInputDeviceInfo: Identifiable, Equatable, Hashable, Sendable {
    let id: UInt32
    let uid: String
    let name: String
    let transport: AudioInputTransport
    let isDefault: Bool
}

protocol AudioDuckingDeviceClient: AnyObject {
    func isAudioPlayingOrActive() -> Bool
    func defaultOutputDeviceID() -> UInt32?
    func muteElements(for deviceID: UInt32) -> [UInt32]
    func isMuted(deviceID: UInt32, element: UInt32) -> Bool?
    @discardableResult
    func setMuted(_ muted: Bool, deviceID: UInt32, element: UInt32) -> Bool
    func volumeElements(for deviceID: UInt32) -> [UInt32]
    func volume(deviceID: UInt32, element: UInt32) -> Float?
    @discardableResult
    func setVolume(_ volume: Float, deviceID: UInt32, element: UInt32) -> Bool
}

final class AudioDuckingController {
    private struct MuteSnapshot {
        let element: UInt32
        let previousValue: Bool
        let appliedValue: Bool
    }

    private struct VolumeSnapshot {
        let element: UInt32
        let previousValue: Float
        let appliedValue: Float
    }

    private struct Snapshot {
        let deviceID: UInt32
        var mutes: [MuteSnapshot] = []
        var volumes: [VolumeSnapshot] = []
    }

    private let client: AudioDuckingDeviceClient
    private let duckedVolume: Float
    private var snapshot: Snapshot?

    init(client: AudioDuckingDeviceClient, duckedVolume: Float = 0.12) {
        self.client = client
        self.duckedVolume = duckedVolume
    }

    var isDucked: Bool { snapshot != nil }

    func beginDucking(enabled: Bool) {
        guard enabled, snapshot == nil else { return }
        guard client.isAudioPlayingOrActive(), let deviceID = client.defaultOutputDeviceID() else { return }

        var captured = Snapshot(deviceID: deviceID)
        var didMuteAny = false
        for element in client.muteElements(for: deviceID) {
            if let wasMuted = client.isMuted(deviceID: deviceID, element: element), !wasMuted {
                if client.setMuted(true, deviceID: deviceID, element: element) {
                    captured.mutes.append(MuteSnapshot(element: element, previousValue: false, appliedValue: true))
                    didMuteAny = true
                }
            }
        }

        if !didMuteAny {
            for element in client.volumeElements(for: deviceID) {
                if let current = client.volume(deviceID: deviceID, element: element), current > duckedVolume {
                    if client.setVolume(duckedVolume, deviceID: deviceID, element: element) {
                        captured.volumes.append(VolumeSnapshot(element: element, previousValue: current, appliedValue: duckedVolume))
                    }
                }
            }
        }

        if !captured.mutes.isEmpty || !captured.volumes.isEmpty {
            snapshot = captured
        }
    }

    func restore() {
        guard let captured = snapshot else { return }
        snapshot = nil

        for item in captured.mutes {
            if client.isMuted(deviceID: captured.deviceID, element: item.element) == item.appliedValue {
                client.setMuted(item.previousValue, deviceID: captured.deviceID, element: item.element)
            }
        }

        for item in captured.volumes {
            if let current = client.volume(deviceID: captured.deviceID, element: item.element),
               abs(current - item.appliedValue) < 0.02 {
                client.setVolume(item.previousValue, deviceID: captured.deviceID, element: item.element)
            }
        }
    }
}

enum AudioInputSelectionPolicy {
    static func resolvePreferredDeviceID(
        devices: [AudioInputDeviceInfo],
        preferredUID: String?,
        avoidBluetooth: Bool,
        lidClosed: Bool
    ) -> UInt32? {
        if let preferredUID, !preferredUID.isEmpty,
           let matched = devices.first(where: { $0.uid == preferredUID }) {
            if !(lidClosed && matched.transport == .builtIn) {
                return matched.id
            }
        }
        guard avoidBluetooth,
              let currentDefault = devices.first(where: \.isDefault),
              currentDefault.transport == .bluetooth else {
            return nil
        }
        if let usb = devices.first(where: { $0.transport == .usb }) {
            return usb.id
        }
        if !lidClosed, let builtIn = devices.first(where: { $0.transport == .builtIn }) {
            return builtIn.id
        }
        return nil
    }
}

#if os(macOS)
import AudioToolbox
import CoreAudio
import CoreGraphics
import IOKit

enum ClamshellInspector {
    static func isLidClosed() -> Bool? {
        let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard rootDomain != 0 else { return nil }
        defer { IOObjectRelease(rootDomain) }
        guard let property = IORegistryEntryCreateCFProperty(
            rootDomain,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return nil
        }
        if let boolValue = property as? Bool {
            return boolValue
        }
        return nil
    }

    static func hasActiveExternalDisplay() -> Bool? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
        guard count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.prefix(Int(count)).contains { id in
            CGDisplayIsBuiltin(id) == 0 && CGDisplayIsActive(id) != 0 && CGDisplayIsAsleep(id) == 0
        }
    }
}

final class CoreAudioDuckingClient: AudioDuckingDeviceClient {
    static let shared = CoreAudioDuckingClient()

    func isAudioPlayingOrActive() -> Bool {
        guard let deviceID = defaultOutputDeviceID() else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &running)
        return status == noErr && running != 0
    }

    func defaultOutputDeviceID() -> UInt32? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return status == noErr && deviceID != AudioDeviceID(kAudioObjectUnknown) ? deviceID : nil
    }

    func muteElements(for deviceID: UInt32) -> [UInt32] {
        [kAudioObjectPropertyElementMain, 1, 2].filter { isSettableMute(deviceID: deviceID, element: $0) }
    }

    func isMuted(deviceID: UInt32, element: UInt32) -> Bool? {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address),
              AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value != 0
    }

    @discardableResult
    func setMuted(_ muted: Bool, deviceID: UInt32, element: UInt32) -> Bool {
        var value: UInt32 = muted ? 1 : 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    func volumeElements(for deviceID: UInt32) -> [UInt32] {
        [kAudioObjectPropertyElementMain, 1, 2].filter { isSettableVolume(deviceID: deviceID, element: $0) }
    }

    func volume(deviceID: UInt32, element: UInt32) -> Float? {
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address),
              AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    @discardableResult
    func setVolume(_ volume: Float, deviceID: UInt32, element: UInt32) -> Bool {
        var value = Float32(max(0, min(1, volume)))
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    private func isSettableMute(deviceID: UInt32, element: UInt32) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        var settable = DarwinBoolean(false)
        return AudioObjectHasProperty(deviceID, &address)
            && AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr
            && settable.boolValue
    }

    private func isSettableVolume(deviceID: UInt32, element: UInt32) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: element
        )
        var settable = DarwinBoolean(false)
        return AudioObjectHasProperty(deviceID, &address)
            && AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr
            && settable.boolValue
    }
}

enum MacAudioDeviceManager {
    static let preferredMicUIDKey = "dictationPreferredMicUID"
    static let avoidBluetoothMicKey = "dictationAvoidBluetoothMic"

    static func inputDevices() -> [AudioInputDeviceInfo] {
        var size: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: AudioDeviceID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else {
            return []
        }

        let defaultInput = defaultInputDeviceID()
        return ids.compactMap { deviceID in
            guard inputChannelCount(deviceID: deviceID) > 0,
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, deviceID: deviceID),
                  let name = stringProperty(kAudioDevicePropertyDeviceNameCFString, deviceID: deviceID) else {
                return nil
            }
            return AudioInputDeviceInfo(
                id: deviceID,
                uid: uid,
                name: name,
                transport: transportType(deviceID: deviceID),
                isDefault: deviceID == defaultInput
            )
        }
    }

    static func preferredInputDeviceIDForCapture() -> UInt32? {
        let defaults = UserDefaults.standard
        let uid = defaults.string(forKey: preferredMicUIDKey)
        let avoidBT = defaults.object(forKey: avoidBluetoothMicKey) as? Bool ?? true
        let closed = ClamshellInspector.isLidClosed() ?? false
        return AudioInputSelectionPolicy.resolvePreferredDeviceID(
            devices: inputDevices(),
            preferredUID: uid,
            avoidBluetooth: avoidBT,
            lidClosed: closed
        )
    }

    static func defaultInputDeviceID() -> UInt32? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return status == noErr && deviceID != AudioDeviceID(kAudioObjectUnknown) ? deviceID : nil
    }

    static func effectiveInputIsBuiltIn() -> Bool? {
        let devices = inputDevices()
        if let chosen = preferredInputDeviceIDForCapture(),
           let device = devices.first(where: { $0.id == chosen }) {
            return device.transport == .builtIn
        }
        return devices.first(where: \.isDefault).map { $0.transport == .builtIn }
    }

    static func currentOutputRouteSnapshot() -> MeetingOutputRouteSnapshot {
        guard let outputID = CoreAudioDuckingClient.shared.defaultOutputDeviceID() else {
            return MeetingOutputRouteSnapshot(
                deviceExists: false,
                deviceUID: nil,
                isBuiltIn: false,
                isHeadphonesDataSource: false,
                terminalTypes: []
            )
        }
        let uid = stringProperty(kAudioDevicePropertyDeviceUID, deviceID: outputID)
        let builtIn = transportType(deviceID: outputID) == .builtIn
        let dataSource = outputDataSourceID(deviceID: outputID)
        let terminals = outputStreamTerminalTypes(deviceID: outputID)
        return MeetingOutputRouteSnapshot(
            deviceExists: true,
            deviceUID: uid,
            isBuiltIn: builtIn,
            isHeadphonesDataSource: dataSource == MeetingAECOutputRouteClassifier.headphonesDataSourceID,
            terminalTypes: terminals
        )
    }

    private static func outputDataSourceID(deviceID: AudioDeviceID) -> UInt32? {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address),
              AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    private static func outputStreamTerminalTypes(deviceID: AudioDeviceID) -> Set<UInt32> {
        var size: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address),
              AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioStreamID>.size
        var streamIDs = [AudioStreamID](repeating: AudioStreamID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &streamIDs) == noErr else {
            return []
        }
        var result: Set<UInt32> = []
        for streamID in streamIDs {
            var terminal: UInt32 = 0
            var termSize = UInt32(MemoryLayout<UInt32>.size)
            var termAddress = AudioObjectPropertyAddress(
                mSelector: kAudioStreamPropertyTerminalType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectHasProperty(streamID, &termAddress),
               AudioObjectGetPropertyData(streamID, &termAddress, 0, nil, &termSize, &terminal) == noErr {
                result.insert(terminal)
            }
        }
        return result
    }

    private static func inputChannelCount(deviceID: AudioDeviceID) -> Int {
        var size: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let listPtr = raw.assumingMemoryBound(to: AudioBufferList.self)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, listPtr) == noErr else { return 0 }
        let bufferList = UnsafeMutableAudioBufferListPointer(listPtr)
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func transportType(deviceID: AudioDeviceID) -> AudioInputTransport {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return .other
        }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return .virtual
        default: return .other
        }
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, deviceID: AudioDeviceID) -> String? {
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &unmanaged) == noErr,
              let str = unmanaged?.takeRetainedValue() else {
            return nil
        }
        return str as String
    }
}
#endif
#endif
