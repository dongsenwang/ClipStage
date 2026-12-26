import ClipStageCore
import Foundation
import ImageIO

// The v7 migration from v6 and new captures must agree on which formats are unambiguous.
package enum ContentEligibility {
    // Only inert formatting. Never load a document, external styles or remote resources.
    package static func inlineHTML(_ data: Data) -> String? {
        guard var s = String(data: data, encoding: .utf8),
              s.range(of: "&(?!lt;|gt;|quot;|amp;)", options: .regularExpression) == nil
        else { return nil }
        s = s.replacingOccurrences(of: "(?i)</?(html|body|b|i|u|strong|em|span|font|code)>",
                                   with: "", options: .regularExpression)
        // Raw whitespace can collapse across inline tags. Keep explicit line breaks distinct.
        guard !s.contains("  "), s.rangeOfCharacter(from: CharacterSet(charactersIn: "\t\r\n\u{C}")) == nil
        else { return nil }
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</(p|div)>", with: "\n", options: .regularExpression)
        // Dropping an opening block after inline text would join two distinct lines.
        guard s.range(of: "(?i)[^\\n]<(p|div)>", options: .regularExpression) == nil else { return nil }
        s = s.replacingOccurrences(of: "(?i)<(p|div)>", with: "", options: .regularExpression)
        guard !s.contains("<"), !s.contains(">"), !s.contains(" \n"), !s.contains("\n ") else { return nil }
        return s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&")
    }

    private static func singleImage(_ data: Data) -> (source: CGImageSource, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0, w <= 16_777_216 / h,
              (props[kCGImagePropertyDepth] as? Int ?? 8) <= 8,
              (props[kCGImagePropertyOrientation] as? Int ?? 1) == 1 else { return nil }
        return (source, w, h)
    }

    // A PNG generated from a TIFF represents only its first page. Check each original too.
    package static func imageDigest(_ data: Data) -> (hash: String, image: CGImage)? {
        guard !Task.isCancelled, let (source, w, h) = singleImage(data),
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil), decoded.bitsPerComponent <= 8,
              !Task.isCancelled, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                  bytesPerRow: w*4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.setBlendMode(.copy)
        ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let pixels = ctx.data, !Task.isCancelled else { return nil }
        let parts = [("rgba.v1.\(w)x\(h)", Data(bytes: pixels, count: w*h*4))]
        guard let hash = try? Fingerprint.digest(assets: parts, checkpoint: { try Task.checkCancellation() })
        else { return nil }
        return (hash, decoded)
    }
}
