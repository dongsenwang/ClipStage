// Reuse a decoded image when creating its bounded history preview.
import AppKit
import ClipStageStore
import ImageIO

extension ClipPayload {
    package func save(_ store: Store, source: String?, digest: String? = nil, smart: Bool = true) throws -> ClipRow {
        try store.validateSize(assets)
        let exact = digest ?? fingerprint
        if let hit = try store.repeatExact(exact) { return hit }
        return try persist(store, source, exact, smart, normalizedContent())
    }

    @MainActor package func savePrepared(_ store: Store, source: String?, digest: String? = nil, smart: Bool) async throws -> ClipRow {
        try store.validateSize(assets)
        let exact: String
        if let digest { exact = digest }
        else { exact = await Task.detached(priority: .userInitiated) { fingerprint }.value }
        try Task.checkCancellation()
        if let hit = try store.repeatExact(exact) { return hit }
        let worker = Task.detached(priority: .userInitiated) { normalizedContent() }
        let normalized = await withTaskCancellationHandler {
            await worker.value
        } onCancel: { worker.cancel() }
        // A reset explicitly invalidates the entire queued write, not just the optional hash.
        try Task.checkCancellation()
        return try persist(store, source, exact, smart, normalized)
    }

    private func persist(_ store: Store, _ source: String?, _ exact: String, _ smart: Bool,
                         _ normalized: (hash: String?, image: CGImage?)) throws -> ClipRow {
        let row = try store.ingest(
            kind: kind, title: title, preview: text.map { String($0.prefix(500)) }, text: text, assets: assets,
            fingerprint: exact, sourceBundle: source, contentHash: normalized.hash, smart: smart)
        if kind == "image", row.thumbPath == nil, let thumb = thumbnail(normalized.image),
            let data = NSBitmapImageRep(cgImage: thumb).representation(using: .png, properties: [:])
        {
            try store.thumbnail(data, id: row.id)
        }
        return row
    }

    private func thumbnail(_ decoded: CGImage?) -> CGImage? {
        if let decoded {
            let scale = min(1, 512 / Double(max(decoded.width, decoded.height)))
            let w = max(1, Int(Double(decoded.width) * scale))
            let h = max(1, Int(Double(decoded.height) * scale))
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: w, height: h))
            return ctx.makeImage()
        }
        guard let png = assets.first(where: { $0.0.hasSuffix("public.png") })?.1,
              let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 512
        ] as CFDictionary)
    }
}
