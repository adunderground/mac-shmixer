import CoreAudio
import Foundation
import RenderCore
import os

let log = Logger(subsystem: "local.mac-shmixer", category: "engine")

struct EngineError: Error, CustomStringConvertible {
    let step: String
    let status: OSStatus
    var description: String { "\(step) failed (\(status))" }
}

/// What should be happening to one app's audio right now.
struct ChainSpec: Equatable {
    var objects: [AudioObjectID]
    var deviceUID: String
    var sampleRate: Double
    var gain: Float
    var active: Bool  // true: we replace the app's audio. false: we only listen, for the meter.
    var running: Bool
}

final class RenderBox {
    let pointer: OpaquePointer
    init(gain: Float, active: Bool) { pointer = RenderStateCreate(gain, active) }
    deinit { RenderStateFree(pointer) }
}

/// One app: tap its audio, change it, and play it on the chosen device.
final class Chain {
    static let uidPrefix = "local.mac-shmixer."

    private(set) var spec: ChainSpec
    let state: RenderBox
    private let description: CATapDescription
    private var tap = AudioObjectID(0)
    private var aggregate = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?
    private var started = false
    private var lastCycles: UInt64 = 0
    private var stalls = 0

    init(_ spec: ChainSpec) throws {
        self.spec = spec
        state = RenderBox(gain: spec.gain, active: spec.active)
        description = CATapDescription(stereoMixdownOfProcesses: spec.objects)
        description.uuid = UUID()
        description.name = "mac-shmixer"
        description.isPrivate = true
        description.muteBehavior = spec.active ? .muted : .unmuted
        do { try build() } catch { tearDown(); throw error }
    }

    deinit { tearDown() }

    private func check(_ step: String, _ status: OSStatus) throws {
        if status != noErr { throw EngineError(step: step, status: status) }
    }

    private func build() throws {
        try check("Creating tap", AudioHardwareCreateProcessTap(description, &tap))
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "mac-shmixer",
            kAudioAggregateDeviceUIDKey: Self.uidPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: spec.deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: spec.deviceUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        try check("Creating device", AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate))

        // Refuse to run unless the tap really is there: otherwise the last input could be a microphone.
        let deviceInputs = OutputDevice.all().first { $0.id == spec.deviceUID }
            .map { HAL.streams($0.object, kAudioObjectPropertyScopeInput).count } ?? 0
        var inputs = 0
        for _ in 0..<50 {
            inputs = HAL.streams(aggregate, kAudioObjectPropertyScopeInput).count
            if inputs > deviceInputs { break }
            usleep(10_000)
        }
        guard inputs == deviceInputs + 1 else { throw EngineError(step: "Attaching tap", status: OSStatus(inputs)) }

        try check("Creating callback", AudioDeviceCreateIOProcID(
            aggregate, RenderProc, UnsafeMutableRawPointer(state.pointer), &proc))
        if inputs > 1 { try useOnlyLastInput(of: inputs) }
        if spec.running { try start() }
    }

    /// Leaves a device's own microphone switched off; we only want its speakers.
    private func useOnlyLastInput(of count: Int) throws {
        let flags = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = max(MemoryLayout<AudioHardwareIOProcStreamUsage>.size, flags + count * 4)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        raw.storeBytes(of: unsafeBitCast(proc, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        raw.storeBytes(of: UInt32(count), toByteOffset: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams)!, as: UInt32.self)
        raw.storeBytes(of: 1, toByteOffset: flags + (count - 1) * 4, as: UInt32.self)
        var addr = HAL.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        try check("Disabling microphone", AudioObjectSetPropertyData(aggregate, &addr, 0, nil, UInt32(size), raw))
    }

    private func start() throws {
        guard !started else { return }
        try check("Starting audio", AudioDeviceStart(aggregate, proc))
        started = true
        stalls = 0
    }

    /// Applies a new spec in place, without interrupting sound. False means: build a new chain instead.
    func update(_ new: ChainSpec) -> Bool {
        guard new.deviceUID == spec.deviceUID, new.sampleRate == spec.sampleRate else { return false }
        if new.objects != spec.objects || new.active != spec.active {
            description.processes = new.objects
            description.muteBehavior = new.active ? .muted : .unmuted
            guard HAL.set(tap, HAL.address(kAudioTapPropertyDescription), description) == noErr else { return false }
        }
        RenderStateSetGain(state.pointer, new.gain)
        RenderStateSetActive(state.pointer, new.active)
        if new.running, !started {
            do { try start() } catch { return false }
        } else if !new.running, started {
            AudioDeviceStop(aggregate, proc)
            started = false
        }
        spec = new
        return true
    }

    /// True once audio should be flowing but the callback has stopped being called.
    func isStalled() -> Bool {
        let cycles = RenderStateCycles(state.pointer)
        stalls = started && cycles == lastCycles ? stalls + 1 : 0
        lastCycles = cycles
        return stalls >= 2
    }

    private func tearDown() {
        if let proc {
            if started { AudioDeviceStop(aggregate, proc) }
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        proc = nil; aggregate = 0; tap = 0; started = false
    }
}

/// Makes reality match the latest specs, off the main thread.
final class Engine {
    var onErrors: (([String: String]) -> Void)?

    private let queue = DispatchQueue(label: "local.mac-shmixer.engine", qos: .userInitiated)
    private let lock = NSLock()
    private var wanted: [String: ChainSpec] = [:]
    private var scheduled = false
    private var states: [String: RenderBox] = [:]
    // Used only on `queue`.
    private var chains: [String: Chain] = [:]
    private var failures: [String: (at: Date, message: String)] = [:]

    func apply(_ specs: [String: ChainSpec]) {
        let needsSchedule = lock.withLock { () -> Bool in
            wanted = specs
            defer { scheduled = true }
            return !scheduled
        }
        if needsSchedule { queue.async { self.reconcile() } }
    }

    func checkHealth() {
        queue.async {
            for (key, chain) in self.chains where chain.isStalled() {
                log.error("Audio stalled for \(key, privacy: .public); rebuilding")
                self.chains[key] = nil
            }
            self.reconcile()
        }
    }

    func rebuildAll() {
        queue.async { self.chains.removeAll(); self.failures.removeAll(); self.reconcile() }
    }

    func shutDown() {
        lock.withLock { wanted = [:] }
        queue.sync { chains.removeAll() }
    }

    func peak(_ key: String) -> Float {
        guard let box = lock.withLock({ states[key] }) else { return 0 }
        return RenderStateTakePeak(box.pointer)
    }

    func inputPeak(_ key: String) -> Float {
        guard let box = lock.withLock({ states[key] }) else { return 0 }
        return RenderStateTakeInputPeak(box.pointer)
    }

    private func reconcile() {
        let specs = lock.withLock { () -> [String: ChainSpec] in scheduled = false; return wanted }
        for key in chains.keys where specs[key] == nil { chains[key] = nil }
        failures = failures.filter { specs[$0.key] != nil }

        for (key, spec) in specs {
            if let chain = chains[key], chain.spec == spec || chain.update(spec) { continue }
            chains[key] = nil // on any failure the app goes back to playing normally
            if let failure = failures[key], failure.at.timeIntervalSinceNow > -5 { continue }
            do {
                chains[key] = try Chain(spec)
                failures[key] = nil
            } catch {
                log.error("\(key, privacy: .public): \(String(describing: error), privacy: .public)")
                failures[key] = (Date(), String(describing: error))
            }
        }
        lock.withLock { states = chains.mapValues(\.state) }
        let messages = failures.mapValues(\.message)
        DispatchQueue.main.async { self.onErrors?(messages) }
    }
}
