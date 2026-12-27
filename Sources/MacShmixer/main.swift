import AppKit
import CoreAudio
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let mixer = Mixer()
    private let popover = NSPopover()
    private var item: NSStatusItem!
    private var diagnostics: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "mac-shmixer"
        item.button?.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "mac-shmixer")
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])

        let host = NSHostingController(rootView: PanelView(mixer: mixer))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        mixer.start()

        if let path = Options.value("--log") { startDiagnostics(path) }
        if Options.has("--open") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.toggle() } }
    }

    func applicationWillTerminate(_ notification: Notification) { mixer.stop() }

    /// Opening the app again (Spotlight, Finder) shows the panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !popover.isShown { toggle() }
        return false
    }

    @objc private func toggle() {
        if popover.isShown { return popover.performClose(nil) }
        guard let button = item.button else { return }
        mixer.panelOpen = true
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) { mixer.panelOpen = false }

    /// Writes one line per second about each app, to check that the audio path works.
    private func startDiagnostics(_ path: String) {
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let file = FileHandle(forWritingAtPath: path) else { return }
        diagnostics = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [mixer] _ in
            var line = "permission=\(mixer.permission) output=\(mixer.output?.name ?? "-") login=\(mixer.opensAtLogin)"
            for row in mixer.rows {
                line += String(format: " | %@ playing=%d vol=%.2f in=%.4f %@%@", row.id, row.playing ? 1 : 0,
                               row.settings.volume, mixer.engine.inputPeak(row.id),
                               mixer.panelOpen ? String(format: "meter=%.2f", mixer.level(row.id).value)
                                   : String(format: "out=%.4f", mixer.engine.peak(row.id)), row.error.map { " error=" + $0 } ?? "")
            }
            file.write(Data((line + "\n").utf8))
        }
    }
}

enum Options {
    static func has(_ name: String) -> Bool { CommandLine.arguments.contains(name) }
    static func value(_ name: String) -> String? {
        guard let i = CommandLine.arguments.firstIndex(of: name), i + 1 < CommandLine.arguments.count else { return nil }
        return CommandLine.arguments[i + 1]
    }
}

/// Draws the panel with sample apps into a PNG, for checking the design.
func drawSample(to path: String) {
    func row(_ app: String, _ volume: Double, playing: Bool = true, muted: Bool = false, device: String? = nil) -> AppRow {
        let name = ((app as NSString).lastPathComponent as NSString).deletingPathExtension
        let identity = AppIdentity(key: name, name: name, icon: NSWorkspace.shared.icon(forFile: app))
        return AppRow(identity: identity, objects: [], playing: playing,
                      settings: AppSettings(volume: volume, muted: muted, deviceUID: device))
    }
    let devices = [
        OutputDevice(object: 1, id: "a", name: "MacBook Pro Speakers", transport: kAudioDeviceTransportTypeBuiltIn, sampleRate: 48000),
        OutputDevice(object: 2, id: "b", name: "AirPods Pro", transport: kAudioDeviceTransportTypeBluetooth, sampleRate: 48000),
    ]
    let rows = [
        row("/System/Applications/Music.app", 0.54), row("/System/Applications/Podcasts.app", 0.3, device: "b"),
        row("/Applications/Safari.app", 1), row("/System/Applications/FaceTime.app", 0.8, muted: true),
        row("/System/Applications/TV.app", 0.7, playing: false),
    ]
    let mixer = Mixer(sampleRows: rows, devices: devices, levels: ["Music": 0.7, "Podcasts": 0.5, "Safari": 0.6],
                      colour: Options.has("--colour"))
    let dark = Options.has("--dark")
    let host = NSHostingView(rootView: PanelView(mixer: mixer)
        .background(Color(nsColor: dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.96, alpha: 1))))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date() + 0.5)
    let size = host.bounds.size
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if let path = Options.value("--draw-sample") {
    drawSample(to: path)
    exit(0)
}
let delegate = AppDelegate()
app.delegate = delegate
app.run()
