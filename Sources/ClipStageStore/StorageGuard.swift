import Foundation
import GRDB

package struct StorageLimits: Sendable {
    package static let mib = 1_048_576
    package var enabled = true
    package var recordCount = 40
    package var assetBytes = 20 * mib
    package var entryBytes = 50 * mib
    package var softBytes = 200 * mib
    package var hardBytes = 500 * mib

    package init() {}
    package init(defaults: UserDefaults) {
        enabled = defaults.object(forKey: "storageGuard") as? Bool ?? true
        recordCount = max(0, defaults.object(forKey: "recordLimit") as? Int ?? 40)
        func bytes(_ key: String, _ fallback: Int) -> Int {
            guard let n = defaults.object(forKey: key) as? Int, n >= 0, n <= Int.max / Self.mib
            else { return fallback }
            return n * Self.mib
        }
        assetBytes = bytes("assetLimitMiB", assetBytes)
        entryBytes = bytes("entryLimitMiB", entryBytes)
        softBytes = bytes("softLimitMiB", softBytes)
        hardBytes = bytes("hardLimitMiB", hardBytes)
    }

    package func accepts(_ bytes: Int, after total: Int) -> Bool {
        !enabled || ((assetBytes == 0 || bytes <= assetBytes) && (entryBytes == 0 || bytes <= entryBytes - total))
    }

    package func warning(at bytes: Int) -> Bool {
        enabled && softBytes > 0 && bytes >= softBytes
    }
}

package enum StorageRejection: String, LocalizedError {
    case asset, entry, database
    package var errorDescription: String? { "ClipStage storage limit (\(rawValue))" }
    func reject() throws -> Never {
        NSLog("ClipStage storage rejection: %@", rawValue)
        throw self
    }
}

extension Store {
    package func validateSize(_ assets: [(String, Data)]) throws {
        guard limits.enabled else { return }
        var total = 0
        for (_, data) in assets {
            if limits.assetBytes > 0 && data.count > limits.assetBytes { try StorageRejection.asset.reject() }
            if limits.entryBytes > 0 && data.count > limits.entryBytes - total { try StorageRejection.entry.reject() }
            total += data.count
        }
    }

    // WAL-aware logical pages. Deleted pages are reusable without vacuuming on a copy.
    static func usedBytes(_ db: Database) throws -> Int {
        let pages = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
        let free = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
        let size = try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0
        return (pages - free) * size
    }

    package func usedBytes() throws -> Int { try db.read(Self.usedBytes) }

    static func evict(_ db: Database, id: String) throws {
        try db.execute(sql: """
            DELETE FROM asset WHERE clipId IN
              (SELECT id FROM clip WHERE id=? AND pinned=0 AND deletedAt IS NOT NULL)
            """, arguments: [id])
        try db.execute(sql: "DELETE FROM clip WHERE id=? AND pinned=0 AND deletedAt IS NOT NULL", arguments: [id])
    }

    // Called after replacement/insertion but before commit. Rejection rolls back all victims.
    func enforceCapacity(_ db: Database) throws -> [String] {
        guard limits.enabled, limits.hardBytes > 0 else { return [] }
        var victims = [String]()
        while try Self.usedBytes(db) > limits.hardBytes {
            guard let id = try String.fetchOne(db, sql: """
                SELECT id FROM clip WHERE deletedAt IS NOT NULL AND pinned=0
                ORDER BY lastCopiedAt ASC, rowid ASC LIMIT 1
                """) else { try StorageRejection.database.reject() }
            try Self.evict(db, id: id)
            victims.append(id)
        }
        return victims
    }

    func discardThumbnails(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let fm = FileManager.default
        guard (try? thumbs.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return }
        for id in ids where UUID(uuidString: id) != nil {
            let file = thumbs.appendingPathComponent(id + ".png")
            if fm.fileExists(atPath: file.path) { try? fm.removeItem(at: file) }
        }
    }
}
