// Draws the Orchestrator Lab icon: the app icon with an orange "LAB" band,
// so the Lab and the daily driver are told apart in the Dock and ⌘-Tab.
// Usage: swift scripts/lab-icon.swift <Orchestrator.icns> <out.icns>
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let base = NSImage(contentsOfFile: args[1]) else {
    FileHandle.standardError.write(Data("usage: lab-icon.swift <in.icns> <out.icns>\n".utf8))
    exit(1)
}
let out = URL(fileURLWithPath: args[2])
let iconset = out.deletingPathExtension().appendingPathExtension("iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    base.draw(in: NSRect(x: 0, y: 0, width: s, height: s))
    // Band across the lower part of the icon's rounded square (Big Sur
    // icons inset the square ~10% from the canvas edge).
    let band = NSRect(x: s * 0.1, y: s * 0.14, width: s * 0.8, height: s * 0.2)
    NSColor(srgbRed: 0.93, green: 0.45, blue: 0.13, alpha: 1).setFill()
    NSBezierPath(roundedRect: band, xRadius: s * 0.04, yRadius: s * 0.04).fill()
    let font = NSFont.systemFont(ofSize: s * 0.14, weight: .heavy)
    let text = NSAttributedString(string: "LAB", attributes: [
        .font: font, .foregroundColor: NSColor.white, .kern: s * 0.012,
    ])
    let size = text.size()
    text.draw(at: NSPoint(x: band.midX - size.width / 2, y: band.midY - size.height / 2))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for pt in [16, 32, 128, 256, 512] {
    try render(pt).write(to: iconset.appendingPathComponent("icon_\(pt)x\(pt).png"))
    try render(pt * 2).write(to: iconset.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try iconutil.run()
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
exit(iconutil.terminationStatus)
