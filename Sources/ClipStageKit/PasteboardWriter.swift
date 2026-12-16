// One item per file, with the marker attached before publishing to avoid a second write.
import AppKit

@MainActor package enum PasteboardWriter {
    @discardableResult package static func copyRecognitionResult(_ text: String, to board: NSPasteboard) -> Bool {
        write([(NSPasteboard.PasteboardType.string.rawValue, Data(text.utf8))], to: board)
    }

    static func split(_ key: String) -> (Int, NSPasteboard.PasteboardType) {
        let parts = key.split(separator: ":", maxSplits: 1)
        if parts.count == 2, let n = Int(parts[0]) { return (n, .init(String(parts[1]))) }
        return (0, .init(key))
    }
    @discardableResult package static func write(_ assets: [(String, Data)], to board: NSPasteboard = .general)
        -> Bool
    {
        let files = fileURLs(assets)
        if files.count == assets.count, !files.isEmpty {
            let urls = files.compactMap { String(data: $0.1, encoding: .utf8).flatMap(URL.init(string:)) }
            guard urls.count == files.count else { return false }
            let metadata = NSPasteboardItem()
            guard metadata.setString("", forType: PasteboardPoller.marker) else { return false }
            board.clearContents()
            return board.writeObjects(urls.map { $0 as NSURL } + [metadata as NSPasteboardWriting])
        }
        var groups = [Int: NSPasteboardItem]()
        for (key, data) in assets {
            let (index, type) = split(key)
            guard PasteboardPoller.formats.contains(type) else { continue }
            let item = groups[index] ?? NSPasteboardItem()
            guard item.setData(data, forType: type) else { return false }
            groups[index] = item
        }
        let objects = groups.keys.sorted().compactMap { groups[$0] }
        guard let first = objects.first, first.setString("", forType: PasteboardPoller.marker) else { return false }
        if objects.count == 1, let png = first.data(forType: .png),
           let image = NSBitmapImageRep(data: png) {
            if first.data(forType: .tiff) == nil, let tiff = image.tiffRepresentation {
                first.setData(tiff, forType: .tiff)
            }
            if first.string(forType: .fileURL) == nil, let url = try? PNGExport.materialize(png) {
                first.setString(url.absoluteString, forType: .fileURL)
            }
        }
        board.clearContents()
        return board.writeObjects(objects)
    }
}

extension PasteboardWriter {
    package typealias Assets = [(String, Data)]

    // Preserve representations within each item, renumbering across stored clips.
    package static func combined(_ clips: [Assets]) -> Assets {
        var result: Assets = []
        var next = 0
        for clip in clips {
            let groups = Dictionary(grouping: clip) { split($0.0).0 }
            for index in groups.keys.sorted() {
                for (key, data) in groups[index] ?? [] {
                    result.append(("\(next):\(split(key).1.rawValue)", data))
                }
                next += 1
            }
        }
        return result
    }

    // Reject the entire selection if any item has no usable text representation.
    package static func plainText(_ clips: [Assets]) -> Assets? {
        var lines = [String]()
        for clip in clips {
            let groups = Dictionary(grouping: clip) { split($0.0).0 }
            guard !groups.isEmpty else { return nil }
            for index in groups.keys.sorted() {
                let items = groups[index] ?? []
                let plain = items.first { split($0.0).1 == .string }?.1
                let rich = items.first { split($0.0).1 == .rtf }?.1
                guard let value = plain.flatMap({ String(data: $0, encoding: .utf8) })
                    ?? rich.flatMap({ NSAttributedString(rtf: $0, documentAttributes: nil)?.string })
                else { return nil }
                lines.append(value)
            }
        }
        guard !lines.isEmpty else { return nil }
        return [(NSPasteboard.PasteboardType.string.rawValue, Data(lines.joined(separator: "\n").utf8))]
    }

    package static func fileURLs(_ assets: Assets) -> Assets {
        assets.filter { key, bytes in
            guard split(key).1 == .fileURL, let raw = String(data: bytes, encoding: .utf8), let url = URL(string: raw) else { return false }
            return url.isFileURL && !url.path.isEmpty && ((url.host ?? "").isEmpty || url.host == "localhost")
        }.sorted { split($0.0).0 < split($1.0).0 }
    }

    package static func batch(_ clips: [Assets]) throws -> [Assets] {
        guard clips.count > 1 else { return clips }
        let all = combined(clips)
        if all.allSatisfy({ split($0.0).1 == .string }) {
            let lines = all.compactMap { String(data: $0.1, encoding: .utf8) }
            if lines.count == all.count {
                return [[(NSPasteboard.PasteboardType.string.rawValue, Data(lines.joined(separator: "\n").utf8))]]
            }
        }
        let media = clips.map { clip -> Assets? in
            let files = fileURLs(clip)
            if !files.isEmpty && clip.allSatisfy({ split($0.0).1 == .fileURL }) {
                return files.count == clip.count ? files : nil
            }
            let png = clip.filter { split($0.0).1 == .png }.sorted { split($0.0).0 < split($1.0).0 }
            return png.isEmpty ? nil : png
        }
        if media.allSatisfy({ $0 != nil }) {
            let urls = try media.compactMap { $0 }.flatMap { clip in
                try clip.map { key, bytes in
                    if split(key).1 == .fileURL { return bytes }
                    return Data(try PNGExport.materialize(bytes).absoluteString.utf8)
                }
            }
            return [urls.enumerated().map { ("\($0.offset):public.file-url", $0.element) }]
        }
        return clips
    }
}
