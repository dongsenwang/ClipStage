// Capture a stable pasteboard generation. Never inspect payloads of marked copies.
import AppKit
import ClipStageCore
import ClipStageStore
import ImageIO

package typealias ClipPayload = ClipStageCore.ClipPayload

extension ClipStageCore.ClipPayload {
    package static func encodeScreenshot(_ image: CGImage) async throws -> (Self, String) {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let payload = try Self.image(image)
            let digest = try Fingerprint.digest(assets: payload.assets) { try Task.checkCancellation() }
            return (payload, digest)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }

    package static func image(_ image: CGImage) throws -> Self {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return .init(
            kind: "image", text: "PNG  ·  \(image.width) × \(image.height)", assets: [("public.png", data)])
    }
}

@MainActor package final class PasteboardPoller {
    package static let marker = NSPasteboard.PasteboardType("com.clipstage.from")
    package static let formats: [NSPasteboard.PasteboardType] = [.string, .rtf, .html, .png, .tiff, .fileURL]
    package var enabled = Set(formats.map(\.rawValue))
    package var ignored = Set<String>()
    package var patterns = [String]()
    package var onCopy: (ClipPayload, String?) -> Void = { _, _ in }
    package var isPanelOpen = false
    package let board: NSPasteboard
    private var last: Int
    private var timer: Timer?
    private let defaults: UserDefaults
    package private(set) var idleInterval = 0.5
    package var pausedByUser = false
    private var paused = true
    private var skip = false
    private var boostUntil = Date.distantPast
    private let denied: () -> Bool
    package private(set) var accessDenied = false
    package var polling: Bool { timer?.isValid == true }
    private var conversion: Task<Void, Never>?
    package init(_ board: NSPasteboard = .general, defaults: UserDefaults, denied: (() -> Bool)? = nil) {
        self.denied = denied ?? {
            if #available(macOS 15.4, *) { return board.accessBehavior == .alwaysDeny }
            return false
        }
        self.defaults = defaults
        self.board = board
        last = board.changeCount
    }
    package func start() {
        guard !pausedByUser else { return }
        last = board.changeCount
        paused = false
        restart()
    }
    package func cancelConversion() {
        conversion?.cancel()
        conversion = nil
    }
    package func stop() {
        paused = true
        cancelConversion()
        timer?.invalidate()
        timer = nil
    }
    package func ignoreNextEvent() { skip = true }
    package func restart() {
        guard !paused else { return }
        let idle = defaults.double(forKey: "pollInterval")
        idleInterval = idle == 0 ? 0.5 : min(1, max(0.08, idle))
        schedule()
    }
    private func checkAccess() -> Bool {
        let wasDenied = accessDenied
        accessDenied = denied()
        // A copy made while access was denied has no trustworthy source attribution.
        if wasDenied && !accessDenied { last = board.changeCount }
        if accessDenied {
            timer?.invalidate()
            timer = nil
            conversion?.cancel()
        }
        return !accessDenied
    }
    private func schedule() {
        guard !paused, !pausedByUser, checkAccess() else { return }
        let delay = isPanelOpen || Date() < boostUntil ? min(0.12, idleInterval) : idleInterval
        if timer?.timeInterval == delay { return }
        timer?.invalidate()
        let next = Timer(timeInterval: delay, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.checkAccess() else { return }
                if self.board.changeCount != self.last {
                    self.poll(source: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
                } else if !self.isPanelOpen && self.timer?.timeInterval == self.idleInterval {
                    return
                }
                self.schedule()
            }
        }
        next.tolerance = delay * (delay >= 0.5 ? 0.2 : 0.1)
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }
    package func poll(source: String?) {
        guard !pausedByUser, checkAccess() else { return }
        let generation = board.changeCount
        guard generation != last else { return }
        cancelConversion()
        last = generation
        boostUntil = Date().addingTimeInterval(2)
        if skip { skip = false; return }
        guard !ignored.contains(source ?? "") else { return }
        let types = Set(board.types ?? [])
        guard !types.contains(Self.marker), ClipClassifier.ignoredTypes.isDisjoint(with: types.map(\.rawValue))
        else { return }
        guard !enabled.isDisjoint(with: types.map(\.rawValue)),
            let items = board.pasteboardItems, !items.isEmpty
        else { return }
        let all = Set(items.flatMap { $0.types.map(\.rawValue) })
        guard all.isDisjoint(with: ClipClassifier.ignoredTypes), !all.contains(Self.marker.rawValue) else { return }
        let shapes = items.map {
            ClipClassifier.ItemShape(types: Set($0.types.map(\.rawValue)), plainText: $0.types.contains(.string) ? $0.string(forType: .string) : nil)
        }
        guard
            case .accept(let accepted) = ClipClassifier.classify(shapes, enabled: enabled, ignoreRegexps: patterns)
        else { return }
        let word = !all.isDisjoint(with: ["com.microsoft.link.source", "com.microsoft.object.link"])
        let allowed = word ? accepted.intersection([NSPasteboard.PasteboardType.string.rawValue]) : accepted
        var assets = [(String, Data)]()
        var texts = [String]()
        var paths = [String]()
        // Resolve all file URLs before asking a provider for any rich data or previews.
        if allowed.contains(NSPasteboard.PasteboardType.fileURL.rawValue), enabled.contains("public.file-url") {
            for item in items where item.types.contains(.fileURL) {
                guard let value = item.string(forType: .fileURL), let url = URL(string: value), url.isFileURL,
                      (url.host ?? "").isEmpty || url.host == "localhost",
                      let bytes = item.data(forType: .fileURL) else { continue }
                let key = paths.isEmpty ? "public.file-url" : "\(paths.count):public.file-url"
                paths.append(url.path)
                assets.append((key, bytes))
            }
            if !paths.isEmpty {
                guard board.changeCount == generation else { return }
                onCopy(.init(kind: "files", text: paths.joined(separator: "\n"), assets: assets), source)
                return
            }
        }
        for (i, item) in items.enumerated() {
            let shape = shapes[i]
            guard case .accept = ClipClassifier.classify([shape], enabled: enabled) else { continue }
            var hasPNG = false
            for type in Self.formats where type != .fileURL && shape.types.contains(type.rawValue)
                && allowed.contains(type.rawValue) && enabled.contains(type.rawValue) {
                if type == .tiff && hasPNG { continue }
                guard let data = item.data(forType: type), !data.isEmpty else { continue }
                if type == .png { hasPNG = true }
                if type == .string, let value = shape.plainText { texts.append(value) }
                // v1 asset keys are unique per clip. Preserve item boundaries and Finder order.
                assets.append((i == 0 ? type.rawValue : "\(i):\(type.rawValue)", data))
            }
        }
        guard board.changeCount == generation, !assets.isEmpty else { return }
        let kinds = Set(assets.map { PasteboardWriter.split($0.0).1 })
        var text = texts.isEmpty ? nil : texts.joined(separator: "\n")
        let kind: String
        if !kinds.contains(.png), let tiff = assets.first(where: { PasteboardWriter.split($0.0).1 == .tiff }) {
            let worker = Task.detached(priority: .utility) { () -> ClipPayload? in
                guard !Task.isCancelled, let decoder = CGImageSourceCreateWithData(tiff.1 as CFData, nil),
                      let image = CGImageSourceCreateImageAtIndex(decoder, 0, nil), !Task.isCancelled
                else { return nil }
                return try? ClipPayload.image(image)
            }
            conversion = Task { [weak self, assets, enabled, patterns] in
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard let self, let result, !Task.isCancelled, !self.pausedByUser,
                      self.checkAccess(), self.enabled == enabled, self.patterns == patterns,
                      !self.ignored.contains(source ?? ""), self.last == generation,
                      self.board.changeCount == generation else { return }
                let pngKey = String(tiff.0.dropLast("public.tiff".count)) + "public.png"
                self.onCopy(.init(kind: "image", text: result.text,
                    assets: assets + [(pngKey, result.assets[0].1)]), source)
            }
            return
        }
        if let data = assets.first(where: { PasteboardWriter.split($0.0).1 == .png })?.1 {
            guard let decoder = CGImageSourceCreateWithData(data as CFData, nil),
                let props = CGImageSourceCopyPropertiesAtIndex(decoder, 0, nil) as? [CFString: Any],
                let width = props[kCGImagePropertyPixelWidth] as? Int,
                let height = props[kCGImagePropertyPixelHeight] as? Int
            else { return }
            text = "PNG  ·  \(width) × \(height)"
            kind = "image"
        } else if kinds.contains(.rtf) {
            kind = "rtf"
        } else if kinds.contains(.html) {
            kind = "html"
        } else {
            kind = "text"
        }
        if text == nil, let raw = assets.first?.1 {
            text =
                kind == "rtf"
                ? NSAttributedString(rtf: raw, documentAttributes: nil)?.string : String(data: raw, encoding: .utf8)
            if let text,
                case .ignore = ClipClassifier.classify(
                    [.init(types: ["public.utf8-plain-text"], plainText: text)],
                    enabled: ["public.utf8-plain-text"], ignoreRegexps: patterns)
            {
                return
            }
        }
        onCopy(.init(kind: kind, text: text, assets: assets), source)
    }
}
