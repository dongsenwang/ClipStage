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
    package var readData: (NSPasteboardItem, NSPasteboard.PasteboardType) -> Data? = { $0.data(forType: $1) }
    package private(set) var accessDenied = false
    package var polling: Bool { timer?.isValid == true }
    package private(set) var conversion: Task<Void, Never>?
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
        let limits = StorageLimits(defaults: defaults)
        var size = 0
        // NSPasteboardItem has no preflight byte count. Check each materialized
        // representation before decoding it or asking for another UTI.
        func read(_ item: NSPasteboardItem, _ type: NSPasteboard.PasteboardType) throws -> Data? {
            guard item.types.contains(type), let bytes = readData(item, type), !bytes.isEmpty else { return nil }
            guard limits.accepts(bytes.count, after: size) else { throw CocoaError(.fileReadTooLarge) }
            size += bytes.count
            return bytes
        }
        let word = !all.isDisjoint(with: ["com.microsoft.link.source", "com.microsoft.object.link"])
        var snapshot = items.map { Snapshot(types: Set($0.types.map(\.rawValue))) }
        do {
            for (i, item) in items.enumerated() {
                if !word, enabled.contains("public.file-url"), let bytes = try read(item, .fileURL) {
                    if bytes.count <= 65536, let value = String(data: bytes, encoding: .utf8), let url = URL(string: value),
                       url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" {
                        snapshot[i].file = bytes
                        continue
                    }
                }
                if enabled.contains("public.utf8-plain-text") || !patterns.isEmpty {
                    snapshot[i].plain = try read(item, .string)
                }
            }
            if size <= 65536, !patterns.isEmpty, snapshot.contains(where: { $0.plain != nil }) {
                let shapes = snapshot.map { item in
                    ClipClassifier.ItemShape(types: item.types,
                        plainText: item.plain.flatMap { String(data: $0, encoding: .utf8) })
                }
                guard case .accept = ClipClassifier.classify(shapes, enabled: enabled, ignoreRegexps: patterns)
                else { return }
            }
            if !snapshot.contains(where: { $0.file != nil }), !word {
                for (i, item) in items.enumerated() {
                    var hasPNG = false
                    for type in Self.formats where type != .fileURL && type != .string && enabled.contains(type.rawValue) {
                        if type == .tiff && hasPNG { continue }
                        guard let bytes = try read(item, type) else { continue }
                        if type == .png { hasPNG = true }
                        snapshot[i].rich.append((type.rawValue, bytes))
                    }
                }
            }
        } catch { return }
        guard board.changeCount == generation, size > 0 else { return }
        let parse = { @Sendable [snapshot, enabled, patterns, size] in
            Self.parse(snapshot, enabled: enabled, patterns: patterns, limits: limits, size: size)
        }
        if size <= 65536 && snapshot.allSatisfy({ $0.rich.isEmpty }) {
            if let payload = parse(), board.changeCount == generation { onCopy(payload, source) }
            return
        }
        let worker = Task.detached(priority: .utility, operation: parse)
        conversion = Task { [weak self, enabled, patterns] in
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard let self, let result, !Task.isCancelled, !self.pausedByUser,
                  self.checkAccess(), self.enabled == enabled, self.patterns == patterns,
                  !self.ignored.contains(source ?? ""), self.last == generation,
                  self.board.changeCount == generation else { return }
            self.onCopy(result, source)
        }
    }

    private struct Snapshot: Sendable {
        let types: Set<String>
        var file: Data?
        var plain: Data?
        var rich = [(String, Data)]()

        // Each item can omit plain text independently. Never render HTML during capture.
        var fallbackText: String? {
            if let rtf = rich.first(where: { $0.0 == "public.rtf" })?.1,
               let value = NSAttributedString(rtf: rtf, documentAttributes: nil)?.string {
                return value
            }
            return rich.first(where: { $0.0 == "public.html" }).flatMap { String(data: $0.1, encoding: .utf8) }
        }
    }

    private nonisolated static func parse(_ items: [Snapshot], enabled: Set<String>, patterns: [String],
                                          limits: StorageLimits, size: Int) -> ClipPayload? {
        guard !Task.isCancelled else { return nil }
        let shapes = items.map { item in
            ClipClassifier.ItemShape(types: item.types, plainText: item.plain.flatMap { String(data: $0, encoding: .utf8) })
        }
        guard case .accept = ClipClassifier.classify(shapes, enabled: enabled, ignoreRegexps: patterns),
              !Task.isCancelled else { return nil }
        var assets = [(String, Data)]()
        var paths = [String]()
        for item in items {
            guard let bytes = item.file, let value = String(data: bytes, encoding: .utf8),
                  let url = URL(string: value), url.isFileURL,
                  (url.host ?? "").isEmpty || url.host == "localhost" else { continue }
            let key = paths.isEmpty ? "public.file-url" : "\(paths.count):public.file-url"
            paths.append(url.path)
            assets.append((key, bytes))
        }
        if !paths.isEmpty { return .init(kind: "files", text: paths.joined(separator: "\n"), assets: assets) }
        var texts = [String]()
        var usedFallback = false
        var rich = [String: (String, Data)]()
        for (i, item) in items.enumerated() {
            guard !Task.isCancelled else { return nil }
            guard case .accept(let types) = ClipClassifier.classify([shapes[i]], enabled: enabled) else { continue }
            let prefix = i == 0 ? "" : "\(i):"
            if enabled.contains("public.utf8-plain-text"), types.contains("public.utf8-plain-text"),
               let data = item.plain, let value = shapes[i].plainText {
                texts.append(value)
                assets.append((prefix + "public.utf8-plain-text", data))
            } else if let value = item.fallbackText, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                texts.append(value)
                usedFallback = true
            }
            for (type, bytes) in item.rich {
                if rich[type] == nil { rich[type] = (prefix, bytes) }
                assets.append((prefix + type, bytes))
            }
        }
        guard !assets.isEmpty, !Task.isCancelled else { return nil }
        if usedFallback || texts.count != items.count,
           ClipClassifier.matchesIgnoreRule(texts, patterns: patterns) { return nil }
        if let (prefix, bytes) = rich["public.png"] ?? rich["public.tiff"] {
            guard let decoder = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
            if rich["public.png"] == nil {
                guard let image = CGImageSourceCreateImageAtIndex(decoder, 0, nil), !Task.isCancelled,
                      let normalized = try? ClipPayload.image(image),
                      limits.accepts(normalized.assets[0].1.count, after: size) else { return nil }
                assets.append((prefix + "public.png", normalized.assets[0].1))
            }
            guard let props = CGImageSourceCopyPropertiesAtIndex(decoder, 0, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int,
                  let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
            return .init(kind: "image", text: "PNG  ·  \(width) × \(height)", assets: assets)
        }
        let kind = rich["public.rtf"] != nil ? "rtf" : rich["public.html"] != nil ? "html" : "text"
        guard !texts.isEmpty else { return nil }
        return .init(kind: kind, text: texts.joined(separator: "\n"), assets: assets)
    }
}
