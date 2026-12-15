import AppKit
import ClipStageCore
import ImageIO

extension ClipPayload {
    // Keep the exact asset fingerprint independent of this versioned, optional key.
    package var contentHash: String? { normalizedContent().hash }

    func normalizedContent() -> (hash: String?, image: CGImage?) {
        guard !Task.isCancelled, !assets.isEmpty, Set(assets.map(\.0)).count == assets.count else { return (nil, nil) }
        var parts = [(String, Data)]()
        var image: CGImage?
        switch kind {
        case "text", "html", "rtf":
            // Multiple pasteboard items must not collapse into one joined string.
            var canonical: String?
            for (type, bytes) in assets {
                let value: String?
                switch type {
                case "public.utf8-plain-text": value = String(data: bytes, encoding: .utf8)
                case "public.rtf":
                    guard let rich = NSAttributedString(rtf: bytes, documentAttributes: nil),
                          !rich.containsAttachments(in: NSRange(location: 0, length: rich.length))
                    else { return (nil, nil) }
                    var linked = false
                    rich.enumerateAttribute(.link, in: NSRange(location: 0, length: rich.length)) { link, _, _ in
                        if link != nil { linked = true }
                    }
                    guard !linked else { return (nil, nil) }
                    value = rich.string
                case "public.html": value = Self.inlineHTML(bytes)
                default: return (nil, nil)
                }
                guard let plain = value?.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !plain.isEmpty, canonical == nil || canonical == plain else { return (nil, nil) }
                canonical = plain
            }
            guard let canonical else { return (nil, nil) }
            parts = [("text.v1", Data(canonical.utf8))]
        case "files":
            for (key, bytes) in assets {
                let fields = key.split(separator: ":", omittingEmptySubsequences: false)
                guard fields.last == "public.file-url", fields.count <= 2,
                      let index = fields.count == 1 ? 0 : Int(fields[0]), index >= 0,
                      let raw = String(data: bytes, encoding: .utf8),
                      let url = URL(string: raw), url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
                      url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil, url.path.hasPrefix("/") else { return (nil, nil) }
                parts.append(("file.v1.\(index)", Data(url.path.utf8)))
            }
            guard Set(parts.map(\.0)).count == parts.count else { return (nil, nil) }
        case "image":
            guard assets.allSatisfy({ ["public.png","public.tiff"].contains($0.0) }),
                  let data = (assets.first { $0.0 == "public.png" } ?? assets.first)?.1,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) == 1,
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int,
                  let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0,
                  w <= 16_777_216 / h, (props[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
                  let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil), decoded.bitsPerComponent <= 8, !Task.isCancelled,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                     bytesPerRow: w*4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return (nil, nil) }
            ctx.setBlendMode(.copy)
            ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let pixels = ctx.data, !Task.isCancelled else { return (nil, nil) }
            image = decoded
            parts = [("rgba.v1.\(w)x\(h)", Data(bytes: pixels, count: w*h*4))]
        default: return (nil, nil)
        }
        let hash = try? Fingerprint.digest(assets: parts) { try Task.checkCancellation() }
        return (hash, image)
    }

    // Only inert formatting. Never load a document, external styles or remote resources.
    private static func inlineHTML(_ data: Data) -> String? {
        guard var s = String(data: data, encoding: .utf8) else { return nil }
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</?(html|body|b|i|u|strong|em|span|font|pre|code)>",
                                   with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div)>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<(p|div)>", with: "", options: .regularExpression)
        guard !s.contains("<"), !s.contains(">") else { return nil }
        return s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
    }
}
