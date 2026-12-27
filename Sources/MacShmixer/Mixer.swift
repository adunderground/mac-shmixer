import AppKit
import AudioToolbox
import Combine
import ServiceManagement

struct AppSettings: Codable, Equatable {
    var volume: Double = 1
    var muted = false
    var deviceUID: String?

    var isDefault: Bool { self == AppSettings() }
}

struct AppRow: Identifiable {
    let identity: AppIdentity
    var objects: [AudioObjectID]
    var playing: Bool
    var settings: AppSettings
    var error: String?
    var id: String { identity.key }
}

/// A single level, separate from the rest so that meters redraw without redrawing the panel.
final class Level: ObservableObject {
    @Published var value: Double = 0

    func push(_ peak: Float) {
        // Decibels read more like loudness than raw peaks do: -48 dB is empty, 0 dB is full.
        let db = 20 * log10(max(Double(peak), 1e-6))
        let next = max(min(max((db + 48) / 48, 0), 1), value - 0.045)
        if abs(next - value) > 0.002 { value = next }
    }
}

final class Mixer: ObservableObject {
    @Published private(set) var rows: [AppRow] = []
    @Published private(set) var devices: [OutputDevice] = []
    @Published private(set) var output: OutputDevice?
    @Published private(set) var masterVolume: Double = 1
    @Published private(set) var masterMuted = false
    @Published private(set) var masterAdjustable = false
    @Published private(set) var permission = AudioPermission.Status.unknown
    @Published private(set) var opensAtLogin = false
    @Published var colourPerApp = UserDefaults.standard.bool(forKey: "colourPerApp") {
        didSet { UserDefaults.standard.set(colourPerApp, forKey: "colourPerApp") }
    }

    var panelOpen = false { didSet { panelChanged() } }

    let engine = Engine()
    private var saved: [String: AppSettings] = [:]
    private var levels: [String: Level] = [:]
    private var identities: [pid_t: AppIdentity] = [:]
    private var heard: Set<String> = []
    private var lastPlayed: [String: Date] = [:]
    private var systemListeners: [Listener] = []
    private var processListeners: [AudioObjectID: [Listener]] = [:]
    private var outputListeners: [Listener] = []
    private var refreshQueued = false
    private var pulse: Timer?
    private var meterTimer: Timer?

    private static let volume = HAL.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput)
    private static let mute = HAL.address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)

    init() {
        if let data = UserDefaults.standard.data(forKey: "apps"),
           let decoded = try? JSONDecoder().decode([String: AppSettings].self, from: data) { saved = decoded }
    }

    /// Sample content, for drawing the panel without touching any audio.
    init(sampleRows: [AppRow], devices: [OutputDevice], levels: [String: Double], colour: Bool) {
        rows = sampleRows
        self.devices = devices
        output = devices.first
        masterVolume = 0.65
        masterAdjustable = true
        permission = .granted
        colourPerApp = colour
        for (key, value) in levels { level(key).value = value }
    }

    func start() {
        engine.onErrors = { [weak self] errors in
            guard let self else { return }
            for i in self.rows.indices where self.rows[i].error != errors[self.rows[i].id] {
                self.rows[i].error = errors[self.rows[i].id]
            }
        }
        systemListeners = [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices,
                           kAudioHardwarePropertyDefaultOutputDevice].map {
            Listener(HAL.system, HAL.address($0)) { [weak self] in self?.setNeedsRefresh() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
            self?.engine.rebuildAll()
        }
        // Listeners do the real work. This catches missed events, stalled audio and permission changes.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.refresh()
            self?.engine.checkHealth()
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        pulse = timer

        setUpLogin()
        refresh()
        if permission == .unknown { requestPermission() }
    }

    func stop() { engine.shutDown() }

    func level(_ key: String) -> Level {
        if let level = levels[key] { return level }
        let level = Level()
        levels[key] = level
        return level
    }

    // MARK: Changes made in the panel

    func change(_ key: String, _ edit: (inout AppSettings) -> Void) {
        guard let i = rows.firstIndex(where: { $0.id == key }) else { return }
        edit(&rows[i].settings)
        saved[key] = rows[i].settings.isDefault ? nil : rows[i].settings
        save()
        applyToEngine()
    }

    func resetAll() {
        saved = [:]
        save()
        for i in rows.indices { rows[i].settings = AppSettings() }
        applyToEngine()
    }

    func setMasterVolume(_ value: Double) {
        guard let output else { return }
        masterVolume = value
        HAL.set(output.object, Self.volume, Float32(value))
        if value > 0, masterMuted { setMasterMuted(false) }
    }

    func setMasterMuted(_ muted: Bool) {
        guard let output, HAL.isSettable(output.object, Self.mute) else { return }
        masterMuted = muted
        HAL.set(output.object, Self.mute, UInt32(muted ? 1 : 0))
    }

    func selectOutput(_ device: OutputDevice) {
        HAL.set(HAL.system, HAL.address(kAudioHardwarePropertyDefaultOutputDevice), device.object)
        setNeedsRefresh()
    }

    func requestPermission() {
        if permission == .denied {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
        } else {
            AudioPermission.request { [weak self] in self?.refresh() }
        }
    }

    func setOpensAtLogin(_ on: Bool) {
        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
        catch { log.error("Login item: \(error.localizedDescription, privacy: .public)") }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func setUpLogin() {
        // On by default, but only ever switched on once so that turning it off sticks.
        if Bundle.main.bundlePath.hasPrefix("/Applications/"), !UserDefaults.standard.bool(forKey: "loginConfigured") {
            UserDefaults.standard.set(true, forKey: "loginConfigured")
            setOpensAtLogin(true)
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: "apps")
    }

    // MARK: Following the system

    private func setNeedsRefresh() {
        guard !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.refreshQueued = false
            self?.refresh()
        }
    }

    func refresh() {
        let status = AudioPermission.status
        if status != permission { permission = status }
        refreshDevices()
        refreshRows()
        applyToEngine()
    }

    private func refreshDevices() {
        let found = OutputDevice.all()
        if found != devices { devices = found }
        let defaultID = OutputDevice.defaultID()
        let current = found.first { $0.object == defaultID }
        if current != output || (outputListeners.isEmpty && current != nil) {
            output = current
            outputListeners = []
            if let current {
                outputListeners = [Self.volume, Self.mute, HAL.address(kAudioDevicePropertyNominalSampleRate)].map {
                    Listener(current.object, $0) { [weak self] in self?.setNeedsRefresh() }
                }
            }
        }
        guard let current else { masterAdjustable = false; return }
        let adjustable = HAL.isSettable(current.object, Self.volume)
        if adjustable != masterAdjustable { masterAdjustable = adjustable }
        let volume = Double(HAL.value(current.object, Self.volume, Float32(1)) ?? 1)
        if abs(volume - masterVolume) > 0.001 { masterVolume = volume }
        let muted = HAL.value(current.object, Self.mute, UInt32(0)) == 1
        if muted != masterMuted { masterMuted = muted }
    }

    private func refreshRows() {
        let processes = AudioProcess.all()
        let pids = Set(processes.map(\.pid)), objects = Set(processes.map(\.object))
        identities = identities.filter { pids.contains($0.key) }
        processListeners = processListeners.filter { objects.contains($0.key) }

        var groups: [String: AppRow] = [:]
        for process in processes {
            if processListeners[process.object] == nil {
                processListeners[process.object] = [kAudioProcessPropertyIsRunning, kAudioProcessPropertyIsRunningOutput].map {
                    Listener(process.object, HAL.address($0)) { [weak self] in self?.setNeedsRefresh() }
                }
            }
            let identity = identities[process.pid] ?? AppIdentity.resolve(process.pid)
            identities[process.pid] = identity
            let key = identity.key
            if key == Bundle.main.bundleIdentifier { continue }
            groups[key, default: AppRow(identity: identity, objects: [], playing: false, settings: saved[key] ?? AppSettings())]
                .objects.append(process.object)
            if process.playing { groups[key]!.playing = true }
        }

        for (key, row) in groups where row.playing { heard.insert(key); lastPlayed[key] = Date() }
        heard.formIntersection(groups.keys)
        let errors = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.error) })
        let next = groups.values
            .filter { heard.contains($0.id) || !$0.settings.isDefault }
            .map { row -> AppRow in
                var row = row
                row.objects.sort()
                row.error = errors[row.id] ?? nil
                return row
            }
            .sorted { $0.identity.name.localizedCaseInsensitiveCompare($1.identity.name) == .orderedAscending }

        let same = next.count == rows.count && zip(next, rows).allSatisfy {
            $0.id == $1.id && $0.objects == $1.objects && $0.playing == $1.playing && $0.settings == $1.settings
        }
        if !same { rows = next }
    }

    private func applyToEngine() {
        // Without permission macOS hands us silence, so taking over an app would only mute it.
        guard permission == .granted, let output else { return engine.apply([:]) }
        var specs: [String: ChainSpec] = [:]
        for row in rows {
            let target = devices.first { $0.id == row.settings.deviceUID } ?? output
            let rerouted = target.id != output.id
            let active = row.settings.muted || row.settings.volume < 0.999 || rerouted
            let recent = row.playing || (lastPlayed[row.id]?.timeIntervalSinceNow ?? -.infinity) > -3
            guard active || (panelOpen && recent) else { continue }
            // Squaring makes the slider feel even: halfway sounds about half as loud.
            let gain = row.settings.muted ? 0 : Float(row.settings.volume * row.settings.volume)
            specs[row.id] = ChainSpec(objects: row.objects, deviceUID: target.id, sampleRate: target.sampleRate,
                                      gain: gain, active: active, running: recent)
        }
        engine.apply(specs)
    }

    private func panelChanged() {
        meterTimer?.invalidate()
        meterTimer = nil
        refresh()
        guard panelOpen else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            for row in self.rows { self.level(row.id).push(self.engine.peak(row.id)) }
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }
}
