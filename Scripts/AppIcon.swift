// Rasterize the Split Stage SVG master at each native size in sRGB.
import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: swift Scripts/AppIcon.swift output.iconset\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
guard let source = NSImage(contentsOf: root.appendingPathComponent("Resources/Brand/AppIcon.svg")),
      let space = CGColorSpace(name: CGColorSpace.sRGB) else { exit(1) }
source.cacheMode = .never
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        guard let bitmap = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { exit(1) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: NSRect(x: 0, y: 0, width: n, height: n))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = bitmap.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { exit(1) }
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try data.write(to: output.appendingPathComponent(name))
        if n == 1024 {
            try data.write(to: output.deletingLastPathComponent().appendingPathComponent("AppIcon-1024.png"))
        }
    }
}
