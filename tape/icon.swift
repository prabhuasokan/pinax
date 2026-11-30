// Draws Tape's app icon into an .iconset folder. build.sh runs it: swift icon.swift <out.iconset>
import AppKit

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: s, y: s)

    // Body
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(white: 0.20, alpha: 1), ending: NSColor(white: 0.07, alpha: 1))!.draw(in: body, angle: -90)

    // Waveform
    let heights: [CGFloat] = [70, 130, 210, 150, 290, 360, 240, 330, 420, 300, 190, 260, 150, 90]
    let bw: CGFloat = 22, gap: CGFloat = 18
    let total = CGFloat(heights.count) * bw + CGFloat(heights.count - 1) * gap
    var x = 512 - total / 2
    for (i, h) in heights.enumerated() {
        let inside = (4...10).contains(i)
        NSColor(white: 1, alpha: inside ? 0.95 : 0.3).setFill()
        NSBezierPath(roundedRect: NSRect(x: x, y: 512 - h / 2, width: bw, height: h), xRadius: bw / 2, yRadius: bw / 2).fill()
        x += bw + gap
    }

    // Yellow trim frame around the middle bars
    let left = 512 - total / 2 + 4 * (bw + gap) - 44
    let right = 512 - total / 2 + 10 * (bw + gap) + bw + 44
    let frame = NSRect(x: left, y: 272, width: right - left, height: 480)
    let path = NSBezierPath(roundedRect: frame, xRadius: 34, yRadius: 34)
    path.append(NSBezierPath(roundedRect: frame.insetBy(dx: 30, dy: 14), xRadius: 8, yRadius: 8))
    path.windingRule = .evenOdd
    NSColor(red: 1, green: 0.78, blue: 0.13, alpha: 1).setFill()
    path.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! draw(base * scale).write(to: URL(fileURLWithPath: out).appendingPathComponent(name))
    }
}
