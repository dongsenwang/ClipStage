// Draw both comparison panes at each native icon size, with a shared alignment line.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        guard
            let buffer = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: buffer)
        else { exit(1) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
        func shape(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: radius, yRadius: radius)
                .fill()
        }
        let blue = NSColor(srgbRed: 0.11, green: 0.28, blue: 0.75, alpha: 1)
        let sky = NSColor(srgbRed: 0.49, green: 0.87, blue: 1, alpha: 1)
        shape(100, 100, 824, 824, 190, blue)
        shape(222, 316, 410, 420, 65, sky)
        shape(392, 254, 410, 420, 65, .white)
        shape(464, 468, 266, 46, 23, blue)
        shape(464, 366, 158, 46, 23, blue)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = buffer.representation(using: .png, properties: [:]) else { exit(1) }
        try data.write(
            to: output.appendingPathComponent("icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"))
    }
}
