import AppKit
import CoreAudio

/// One process that Core Audio knows about.
struct AudioProcess {
    let object: AudioObjectID
    let pid: pid_t
    let playing: Bool

    static func all() -> [AudioProcess] {
        HAL.objects(HAL.system, HAL.address(kAudioHardwarePropertyProcessObjectList)).compactMap { object in
            guard let pid = HAL.value(object, HAL.address(kAudioProcessPropertyPID), pid_t(0)),
                  pid != getpid() else { return nil }
            let playing = HAL.value(object, HAL.address(kAudioProcessPropertyIsRunningOutput), UInt32(0)) == 1
            return AudioProcess(object: object, pid: pid, playing: playing)
        }
    }
}

/// The app a process belongs to, as a person would name it.
struct AppIdentity {
    let key: String
    let name: String
    let icon: NSImage
    let tint: NSColor

    init(key: String, name: String, icon: NSImage) {
        self.key = key
        self.name = name
        self.icon = icon
        tint = icon.vividColor
    }

    /// Browsers and Electron apps play sound from helper processes, so follow those to the real app.
    static func resolve(_ pid: pid_t) -> AppIdentity {
        let own = NSRunningApplication(processIdentifier: pid)
        if let own, own.activationPolicy == .regular { return from(own) }

        let parent = responsible(for: pid)
        if parent > 1, parent != pid, let app = NSRunningApplication(processIdentifier: parent), app.bundleURL != nil {
            return from(app)
        }

        var buffer = [CChar](repeating: 0, count: 4096)
        let path = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
        if let range = path.range(of: ".app/") {
            let url = URL(fileURLWithPath: String(path[..<range.lowerBound]) + ".app")
            return from(url, id: Bundle(url: url)?.bundleIdentifier)
        }
        if let own, own.bundleURL?.pathExtension == "app" { return from(own) }

        let tool = path.isEmpty ? "Process \(pid)" : (path as NSString).lastPathComponent
        if tool == "systemsoundserverd" {
            return AppIdentity(key: "exec:" + tool, name: "System Sounds",
                               icon: NSImage(named: NSImage.computerName) ?? NSImage())
        }
        return AppIdentity(key: "exec:" + tool, name: tool, icon: NSWorkspace.shared.icon(for: .unixExecutable))
    }

    private static func from(_ app: NSRunningApplication) -> AppIdentity {
        let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "Unknown"
        return AppIdentity(key: app.bundleIdentifier ?? name, name: name, icon: app.icon ?? NSImage())
    }

    private static func from(_ url: URL, id: String?) -> AppIdentity {
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        return AppIdentity(key: id ?? name, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
    }

    private static let responsibleFunction: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    private static func responsible(for pid: pid_t) -> pid_t { responsibleFunction?(pid) ?? pid }
}

extension NSImage {
    /// The icon's most characteristic colour, kept bright enough to read on light and dark panels.
    var vividColor: NSColor {
        let side = 24
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return .controlAccentColor }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()

        var bins = [(weight: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat)](repeating: (0, 0, 0, 0), count: 12)
        for x in 0..<side {
            for y in 0..<side {
                guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
                let w = c.saturationComponent * c.saturationComponent * c.brightnessComponent
                guard w > 0.08 else { continue }
                let i = min(11, Int(c.hueComponent * 12))
                bins[i].weight += w
                bins[i].r += c.redComponent * w; bins[i].g += c.greenComponent * w; bins[i].b += c.blueComponent * w
            }
        }
        guard let best = bins.max(by: { $0.weight < $1.weight }), best.weight > 4 else { return .systemGray }
        let c = NSColor(deviceRed: best.r / best.weight, green: best.g / best.weight, blue: best.b / best.weight, alpha: 1)
        return NSColor(deviceHue: c.hueComponent, saturation: min(0.85, max(0.5, c.saturationComponent)),
                       brightness: min(0.9, max(0.7, c.brightnessComponent)), alpha: 1)
    }
}
