import AudioToolbox
import CoreAudio
import Foundation

/// Thin helpers over Core Audio's property API.
enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var addr = addr, result = initial, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &result) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        return status == noErr ? result : nil
    }

    static func string(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> String? {
        var addr = addr, result: Unmanaged<CFString>?, size = UInt32(MemoryLayout<CFString?>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &result) == noErr else { return nil }
        return result?.takeRetainedValue() as String?
    }

    static func objects(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var addr = addr, size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    @discardableResult
    static func set<T>(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ value: T) -> OSStatus {
        var addr = addr, value = value
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectSetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<T>.size), $0)
        }
    }

    static func isSettable(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> Bool {
        var addr = addr, settable: DarwinBoolean = false
        guard AudioObjectHasProperty(object, &addr) else { return false }
        return AudioObjectIsPropertySettable(object, &addr, &settable) == noErr && settable.boolValue
    }

    static func streams(_ device: AudioObjectID, _ scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        objects(device, address(kAudioDevicePropertyStreams, scope))
    }
}

/// Keeps one property listener alive for as long as it is referenced.
final class Listener {
    private let object: AudioObjectID
    private var addr: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ handler: @escaping () -> Void) {
        self.object = object
        self.addr = addr
        block = { _, _ in handler() }
        AudioObjectAddPropertyListenerBlock(object, &self.addr, .main, block)
    }

    deinit { AudioObjectRemovePropertyListenerBlock(object, &addr, .main, block) }
}

struct OutputDevice: Identifiable, Equatable {
    let object: AudioObjectID
    let id: String // Core Audio UID
    let name: String
    let transport: UInt32
    let sampleRate: Double

    var symbol: String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpods.max" }
        if n.contains("airpods pro") { return "airpods.pro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("headphone") || n.contains("headset") { return "headphones" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        default: return "hifispeaker"
        }
    }

    static func all() -> [OutputDevice] {
        HAL.objects(HAL.system, HAL.address(kAudioHardwarePropertyDevices)).compactMap { id in
            guard !HAL.streams(id, kAudioObjectPropertyScopeOutput).isEmpty,
                  let uid = HAL.string(id, HAL.address(kAudioDevicePropertyDeviceUID)),
                  !uid.hasPrefix(Chain.uidPrefix),
                  HAL.value(id, HAL.address(kAudioDevicePropertyIsHidden), UInt32(0)) != 1
            else { return nil }
            return OutputDevice(
                object: id, id: uid,
                name: HAL.string(id, HAL.address(kAudioObjectPropertyName)) ?? "Unknown Device",
                transport: HAL.value(id, HAL.address(kAudioDevicePropertyTransportType), UInt32(0)) ?? 0,
                sampleRate: HAL.value(id, HAL.address(kAudioDevicePropertyNominalSampleRate), Double(0)) ?? 0)
        }
    }

    static func defaultID() -> AudioObjectID {
        HAL.value(HAL.system, HAL.address(kAudioHardwarePropertyDefaultOutputDevice), AudioObjectID(0)) ?? 0
    }
}
