// Draws the app icon. Usage: swift icon.swift <folder.iconset>
import AppKit

let folder = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let transform = NSAffineTransform()
    transform.scale(by: CGFloat(pixels) / 1024)
    transform.concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(red: 0.36, green: 0.30, blue: 0.95, alpha: 1),
               ending: NSColor(red: 0.10, green: 0.68, blue: 0.90, alpha: 1))!.draw(in: tile, angle: 60)
    for (x, level) in [(312.0, 0.35), (512.0, 0.75), (712.0, 0.5)] {
        NSColor.white.withAlphaComponent(0.3).setFill()
        NSBezierPath(roundedRect: NSRect(x: x - 22, y: 270, width: 44, height: 484), xRadius: 22, yRadius: 22).fill()
        NSColor.white.setFill()
        let y = 270 + 484 * level
        NSBezierPath(roundedRect: NSRect(x: x - 22, y: 270, width: 44, height: y - 270), xRadius: 22, yRadius: 22).fill()
        NSBezierPath(ovalIn: NSRect(x: x - 62, y: y - 62, width: 124, height: 124)).fill()
    }
    return rep.representation(using: .png, properties: [:])!
}
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size)@2x.png"))
}
