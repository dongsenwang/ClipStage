// Store a sandbox-scoped reference only after the user chooses an export directory.
import Foundation

package enum ExportFolder {
    package static func select(_ url: URL, defaults: UserDefaults) throws {
        #if STORE_BUILD
            defaults.set(
                try url.bookmarkData(
                    options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil),
                forKey: "folderBookmark")
        #endif
        defaults.set(url.path, forKey: "folder")
    }
    package static func save(_ png: Data, defaults: UserDefaults) throws {
        guard let path = defaults.string(forKey: "folder") else { return }
        #if STORE_BUILD
            guard let data = defaults.data(forKey: "folderBookmark") else {
                throw CocoaError(.fileWriteNoPermission)
            }
            var stale = false
            let url = try URL(
                resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil,
                bookmarkDataIsStale: &stale)
            guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileWriteNoPermission) }
            defer { url.stopAccessingSecurityScopedResource() }
            if stale { try select(url, defaults: defaults) }
        #else
            let url = URL(fileURLWithPath: path)
        #endif
        try png.write(to: url.appendingPathComponent("ClipStage-\(UUID().uuidString).png"), options: .atomic)
    }
}
