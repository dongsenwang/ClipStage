// Decode only a bounded preview for history cells.
import AppKit
import ClipStageStore
import ImageIO

extension ClipPayload {
    package func save(_ store: Store, source: String?, digest: String? = nil) throws -> ClipRow {
        let row = try store.ingest(
            kind: kind, title: title, preview: text.map { String($0.prefix(500)) }, text: text, assets: assets,
            fingerprint: digest ?? fingerprint, sourceBundle: source)
        if kind == "image", row.thumbPath == nil,
            let png = assets.first(where: { $0.0.hasSuffix("public.png") })?.1,
            let source = CGImageSourceCreateWithData(png as CFData, nil),
            let thumb = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 512]
                    as CFDictionary),
            let data = NSBitmapImageRep(cgImage: thumb).representation(using: .png, properties: [:])
        {
            try store.thumbnail(data, id: row.id)
        }
        return row
    }
}
