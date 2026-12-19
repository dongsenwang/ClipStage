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
    @discardableResult package static func write(_ assets: [(String, Data)], to board: NSPasteboard = .general, markSource: Bool = true)
        -> Bool
    {
        let files = fileURLs(assets)
        if files.count == assets.count, !files.isEmpty {
            let urls = nativeFileURLs(files)
            guard urls.count == files.count else { return false }
            board.clearContents()
            // Add the marker to the current write without creating a non-file item.
            return board.writeObjects(urls)
                && (!markSource || board.setString("", forType: PasteboardPoller.marker))
        }
        let pngItems = Set(assets.compactMap { key, _ in
            let (index, type) = split(key)
            return type == .png ? index : nil
        })
        var groups = [Int: NSPasteboardItem]()
        for (key, data) in assets {
            let (index, type) = split(key)
            guard PasteboardPoller.formats.contains(type),
                  type != .tiff || !pngItems.contains(index) else { continue }
            let item = groups[index] ?? NSPasteboardItem()
            guard item.setData(data, forType: type) else { return false }
            groups[index] = item
        }
        let objects = groups.keys.sorted().compactMap { groups[$0] }
        guard let first = objects.first, !markSource || first.setString("", forType: PasteboardPoller.marker) else { return false }
        board.clearContents()
        return board.writeObjects(objects)
    }
}

extension PasteboardWriter {
    package typealias Assets = [(String, Data)]

    // Preserve representations within each item, renumbering across stored clips.
    private static func combined(_ clips: [Assets]) -> Assets {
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
                let html = items.first { split($0.0).1 == .html }?.1
                guard let value = plain.flatMap({ String(data: $0, encoding: .utf8) })
                    ?? rich.flatMap({ NSAttributedString(rtf: $0, documentAttributes: nil)?.string })
                    ?? html.flatMap({ NSAttributedString(html: $0, documentAttributes: nil)?.string })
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

    package static func nativeFileURLs(_ assets: Assets) -> [NSURL] {
        fileURLs(assets).compactMap { _, bytes in
            guard let raw = String(data: bytes, encoding: .utf8),
                  let url = URL(string: raw) else { return nil }
            return URL(fileURLWithPath: url.path) as NSURL
        }
    }

    package enum SelectionKind: Equatable {
        case files, text, image

        package init?(_ kind: String) {
            switch kind {
            case "files": self = .files
            case "text", "rtf", "html": self = .text
            case "image": self = .image
            default: return nil
            }
        }
    }

    package enum SelectionError: Error {
        case mixedKinds, multipleImages
    }

    package static func selectionKind(_ kinds: [String]) throws -> SelectionKind {
        guard let first = kinds.first.flatMap(SelectionKind.init),
              kinds.allSatisfy({ SelectionKind($0) == first }) else { throw SelectionError.mixedKinds }
        if first == .image, kinds.count > 1 { throw SelectionError.multipleImages }
        return first
    }

    package static func batch(_ clips: [Assets], kind: SelectionKind, plain: Bool = false) throws -> Assets {
        switch kind {
        case .files where !plain:
            let files = clips.map(fileURLs)
            if !files.isEmpty, files.allSatisfy({ !$0.isEmpty }) { return combined(files) }
        case .text:
            if !plain, clips.count == 1, let clip = clips.first, !clip.isEmpty { return clip }
            if let text = plainText(clips) { return text }
        case .image where !plain:
            if clips.count == 1, let png = clips.first?.first(where: { split($0.0).1 == .png }) {
                return [(NSPasteboard.PasteboardType.png.rawValue, png.1)]
            }
        default: break
        }
        throw CocoaError(.fileReadUnknown)
    }
}
