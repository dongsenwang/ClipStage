import Foundation
import ImageIO
import UniformTypeIdentifiers

// Resolve the same representation for a bookmark thumbnail and a later PNG export.
package struct StoredImage {
    let source: CGImageSource
    package let data: Data
    package let isPNG: Bool

    package init(assets: [(String, Data)]) throws {
        let png = assets.first { $0.0 == "public.png" || $0.0.hasSuffix(":public.png") }
        if let bytes = png?.1, let source = Self.pngSource(bytes) {
            self.source = source
            data = bytes
            isPNG = true
            return
        }
        // Different pasteboard items may be unrelated pictures.
        let prefix = png.map { $0.0.dropLast("public.png".count) }
        guard let tiff = assets.first(where: { key, _ in
            if let prefix { return key == prefix + "public.tiff" }
            return key == "public.tiff" || key.hasSuffix(":public.tiff")
        }), let source = Self.imageSource(tiff.1, type: .tiff) else { throw CocoaError(.fileReadCorruptFile) }
        self.source = source
        data = tiff.1
        isPNG = false
    }

    static func pngSource(_ data: Data) -> CGImageSource? {
        // ImageIO may report .complete even after the terminal IEND chunk is lost.
        guard data.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]) else { return nil }
        return imageSource(data, type: .png)
    }

    private static func imageSource(_ data: Data, type: UTType) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == type.identifier,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) != nil
        else { return nil }
        return source
    }
}
