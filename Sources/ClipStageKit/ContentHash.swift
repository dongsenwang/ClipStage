import AppKit
import ClipStageCore
import ClipStageStore
import ImageIO

extension ClipPayload {
    // Keep the exact asset fingerprint independent of this versioned, optional key.
    package var contentHash: String? { normalizedContent().hash }

    func normalizedContent() -> (hash: String?, image: CGImage?) {
        guard !Task.isCancelled, !assets.isEmpty, Set(assets.map(\.0)).count == assets.count else { return (nil, nil) }
        var parts = [(String, Data)]()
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
                case "public.html": value = ContentEligibility.inlineHTML(bytes)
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
            var hash: String?
            var image: CGImage?
            for (type, bytes) in assets {
                guard type == "public.png" || type == "public.tiff",
                      let normalized = ContentEligibility.imageDigest(bytes), hash == nil || hash == normalized.hash
                else { return (nil, nil) }
                hash = normalized.hash
                if type == "public.png" || assets.count == 1 { image = normalized.image }
            }
            return (hash, image)
        default: return (nil, nil)
        }
        let hash = try? Fingerprint.digest(assets: parts) { try Task.checkCancellation() }
        return (hash, nil)
    }
}
