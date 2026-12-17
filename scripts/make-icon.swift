// Draws Resources/AppIcon.icns. Run `make icon` after changing it.
import AppKit

let out = CommandLine.arguments[1]
let set = NSTemporaryDirectory() + "AppIcon.iconset"
try? FileManager.default.removeItem(atPath: set)
try! FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)

func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()

    let box = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: box, xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.55, green: 0.36, blue: 0.96, alpha: 1),
               ending: NSColor(red: 0.31, green: 0.18, blue: 0.72, alpha: 1))!.draw(in: shape, angle: -90)

    // Zipper
    NSColor.white.setFill()
    for i in 0..<7 {
        let x: CGFloat = i % 2 == 0 ? 448 : 516
        NSBezierPath(roundedRect: NSRect(x: x, y: 846 - CGFloat(i) * 56, width: 60, height: 36),
                     xRadius: 10, yRadius: 10).fill()
    }
    let pull = NSBezierPath(roundedRect: NSRect(x: 447, y: 366, width: 130, height: 130), xRadius: 34, yRadius: 34)
    pull.append(NSBezierPath(roundedRect: NSRect(x: 487, y: 400, width: 50, height: 50), xRadius: 14, yRadius: 14).reversed)
    pull.fill()

    let style = NSMutableParagraphStyle(); style.alignment = .center
    ("RAR" as NSString).draw(in: NSRect(x: 100, y: 130, width: 824, height: 215), withAttributes: [
        .font: NSFont.systemFont(ofSize: 170, weight: .heavy), .foregroundColor: NSColor.white, .paragraphStyle: style,
    ])
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! png(size).write(to: URL(fileURLWithPath: "\(set)/icon_\(size)x\(size).png"))
    try! png(size * 2).write(to: URL(fileURLWithPath: "\(set)/icon_\(size)x\(size)@2x.png"))
}
let p = try! Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set, "-o", out])
p.waitUntilExit()
exit(p.terminationStatus)
