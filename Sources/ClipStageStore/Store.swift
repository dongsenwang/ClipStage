// GRDB 读写与记录层过期策略，供应用和隔离自检共用。
import Foundation
import GRDB
import ClipStageCore

package struct ClipRow: Equatable {
    package var id: String
    package var kind: String            // text | rtf | image | files
    package var preview: String?
    package var title: String
    package var text: String?
    package var createdAt: Double       // unix seconds
    package var lastCopiedAt: Double
    package var copyCount: Int
    package var pinned: Bool
    package var deletedAt: Double?
    package var fingerprint: String
    package var sourceBundle: String?
    package var thumbPath: String?
    package var isMarked = false
    package var contentHash: String? = nil
    package var markKey: String { contentHash.flatMap { $0.isEmpty ? nil : $0 } ?? fingerprint }
}


package final class Store {

    package var limits = StorageLimits()
    let db: DatabaseQueue
    package var dbURL: URL { URL(fileURLWithPath: db.path) }

    /// 由调用方选择数据库，避免自检清空用户的正式剪贴板历史。
    package init(databaseURL: URL) throws {
        var config = Configuration()
        config.journalMode = .wal
        db = try DatabaseQueue(path: databaseURL.path, configuration: config)
        try Self.migrator.migrate(db)
    }

    package static let migrator: DatabaseMigrator = {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS clip(
              id TEXT PRIMARY KEY,
              kind TEXT NOT NULL,
              title TEXT NOT NULL,
              text TEXT,
              createdAt DOUBLE NOT NULL,
              lastCopiedAt DOUBLE NOT NULL,
              copyCount INTEGER NOT NULL DEFAULT 1,
              pinned INTEGER NOT NULL DEFAULT 0,
              deletedAt DOUBLE,
              fingerprint TEXT NOT NULL,
              sourceBundle TEXT,
              thumbPath TEXT
            );
            CREATE UNIQUE INDEX IF NOT EXISTS clip_fp ON clip(fingerprint);
            CREATE INDEX IF NOT EXISTS clip_order ON clip(lastCopiedAt DESC);
            CREATE TABLE IF NOT EXISTS asset(
              clipId TEXT NOT NULL,
              type TEXT NOT NULL,
              data BLOB NOT NULL,
              PRIMARY KEY(clipId, type)
            );
            CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            """)
        }
        // 原始骨架的 v1 已有用户可运行，追加迁移以保留旧库。
        m.registerMigration("v2-preview") { db in
            if try !db.columns(in: "clip").contains(where: { $0.name.lowercased() == "preview" }) {
                try db.execute(sql: "ALTER TABLE clip ADD COLUMN preview TEXT")
            }
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS clip_records ON clip(deletedAt) WHERE deletedAt IS NOT NULL;
                UPDATE clip SET pinned = 0 WHERE deletedAt IS NOT NULL;
                """)
        }
        m.registerMigration("v3-active-index") { db in
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS clip_active ON clip(lastCopiedAt) WHERE pinned = 0 AND deletedAt IS NULL")
        }
        m.registerMigration("v4-content-hash") { db in
            if try !db.columns(in: "clip").contains(where: { $0.name.lowercased() == "contenthash" }) {
                try db.execute(sql: "ALTER TABLE clip ADD COLUMN contentHash TEXT")
            }
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS clip_content ON clip(contentHash) WHERE contentHash IS NOT NULL;
                """)
        }
        m.registerMigration("v5-marks") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS mark(
                  id TEXT PRIMARY KEY NOT NULL, dedupKey TEXT UNIQUE NOT NULL, markedAt DOUBLE NOT NULL,
                  kind TEXT NOT NULL, title TEXT NOT NULL, preview TEXT, text TEXT, createdAt DOUBLE NOT NULL,
                  lastCopiedAt DOUBLE NOT NULL, copyCount INTEGER NOT NULL, pinned INTEGER NOT NULL,
                  deletedAt DOUBLE, fingerprint TEXT NOT NULL, sourceBundle TEXT, thumbPath TEXT, contentHash TEXT
                );
                CREATE TABLE IF NOT EXISTS mark_asset(
                  markId TEXT NOT NULL REFERENCES mark(id) ON DELETE CASCADE,
                  type TEXT NOT NULL, data BLOB NOT NULL, PRIMARY KEY(markId, type)
                );
                """)
        }
        m.registerMigration("v6-mark-content-hash") { db in
            // Preserve Build 10's derived association before the original history row can expire.
            try db.execute(sql: """
                UPDATE mark
                SET contentHash = (
                    SELECT NULLIF(clip.contentHash, '') FROM clip WHERE clip.fingerprint = mark.fingerprint
                )
                WHERE NULLIF(mark.contentHash, '') IS NULL AND EXISTS (
                    SELECT 1 FROM clip WHERE clip.fingerprint = mark.fingerprint
                    AND NULLIF(clip.contentHash, '') IS NOT NULL
                )
                """)
        }
        m.registerMigration("v7-ambiguous-content") { db in
            try invalidateAmbiguousHashes(db)
        }
        return m
    }()

    // MARK: - Queries

    /// 置顶不占普通名额，最近复制的记录优先。
    package func activeClips(limit: Int) throws -> [ClipRow] {
        try db.read { try Self.activeClips($0, limit: limit) }
    }

    package func snapshot(limit: Int) throws -> (active: [ClipRow], recordCount: Int) {
        try db.read { db in
            (try Self.activeClips(db, limit: limit), try Self.recordCount(db))
        }
    }

    private static func activeClips(_ db: Database, limit: Int) throws -> [ClipRow] {
        try Row.fetchAll(db, sql: """
            SELECT * FROM clip WHERE deletedAt IS NULL AND (pinned = 1 OR id IN (
                SELECT id FROM clip WHERE pinned = 0 AND deletedAt IS NULL
                ORDER BY lastCopiedAt DESC, rowid DESC LIMIT ?))
            ORDER BY pinned DESC, lastCopiedAt DESC, rowid DESC
            """, arguments: [max(0, limit)]).compactMap(Self.decode)
    }

    package func previewPNG(id: String, fingerprint: String) async throws -> Data? {
        try await db.read { db in
            try Data.fetchOne(db, sql: """
                SELECT data FROM (
                  SELECT asset.type, asset.data FROM asset JOIN clip ON clip.id = asset.clipId
                    WHERE clip.id = ?1 AND clip.fingerprint = ?2
                  UNION ALL
                  SELECT mark_asset.type, mark_asset.data FROM mark_asset JOIN mark ON mark.id = mark_asset.markId
                    WHERE mark.id = ?1 AND mark.fingerprint = ?2
                ) WHERE type = 'public.png' OR type GLOB '*:public.png'
                ORDER BY length(type), type LIMIT 1
                """, arguments: [id, fingerprint])
        }
    }

    package func recordClips() throws -> [ClipRow] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM clip WHERE deletedAt IS NOT NULL AND pinned = 0 ORDER BY deletedAt DESC").compactMap(Self.decode)
        }
    }

    package func assets(for clipId: String) throws -> [(String, Data)] {
        try db.read { db in
            try Row.fetchAll(db, sql: "SELECT type, data FROM asset WHERE clipId = ?1 UNION ALL SELECT type, data FROM mark_asset WHERE markId = ?1", arguments: [clipId])
                .map { ($0["type"], $0["data"]) }
        }
    }

    static func decode(_ row: Row) -> ClipRow? {
        func value<T: DatabaseValueConvertible>(_ column: String) -> T? {
            let raw: (any DatabaseValueConvertible)? = row[column]
            return raw.flatMap { T.fromDatabaseValue($0.databaseValue) }
        }
        guard let id: String = value("id"), !id.isEmpty,
              let kind: String = value("kind"), let title: String = value("title"),
              let createdAt: Double = value("createdAt"), createdAt.isFinite,
              let lastCopiedAt: Double = value("lastCopiedAt"), lastCopiedAt.isFinite,
              let copyCount: Int = value("copyCount"), let pinned: Int = value("pinned"),
              let fingerprint: String = value("fingerprint") else { return nil }
        return ClipRow(id: id, kind: kind, preview: value("preview"), title: title, text: value("text"),
                       createdAt: createdAt, lastCopiedAt: lastCopiedAt, copyCount: copyCount,
                       pinned: pinned != 0, deletedAt: value("deletedAt"), fingerprint: fingerprint,
                       sourceBundle: value("sourceBundle"), thumbPath: value("thumbPath"), contentHash: value("contentHash"))
    }

    // MARK: - Mutations

    // An exact hit needs no decoding. Ingest rechecks inside its write transaction.
    package func repeatExact(_ fingerprint: String) throws -> ClipRow? {
        try db.write { db in
            try Self.repeatExact(db, fingerprint, Date().timeIntervalSince1970)
        }
    }

    private static func repeatExact(_ db: Database, _ fingerprint: String, _ now: Double) throws -> ClipRow? {
        guard let id = try String.fetchOne(db, sql: "SELECT id FROM clip WHERE fingerprint = ?", arguments: [fingerprint])
        else { return nil }
        try db.execute(sql: "UPDATE clip SET lastCopiedAt = ?, copyCount = copyCount + 1, deletedAt = NULL WHERE id = ?",
                       arguments: [now, id])
        return try fetch(db, id)
    }

    /// 记录一次复制；同指纹则累加次数并顶到最前。
    @discardableResult
    package func ingest(kind: String, title: String, preview: String? = nil, text: String?, assets: [(String, Data)],
                fingerprint: String, sourceBundle: String?, contentHash: String?, smart: Bool) throws -> ClipRow {
        try validateSize(assets)
        var victims = [String]()
        let saved = try db.write { db in
            let now = Date().timeIntervalSince1970
            if let exact = try Self.repeatExact(db, fingerprint, now) { return exact }
            let clipId: String
            if smart, let contentHash, let existing = try String.fetchOne(db, sql: """
                SELECT id FROM clip WHERE contentHash = ?
                ORDER BY deletedAt IS NULL DESC, lastCopiedAt DESC, rowid DESC LIMIT 1
                """, arguments: [contentHash]) {
                // Keep identity and pin, replace the entire representation atomically.
                clipId = existing
                try db.execute(sql: """
                    UPDATE clip SET kind=?, title=?, preview=?, text=?, fingerprint=?, sourceBundle=?,
                      lastCopiedAt=?, copyCount=copyCount+1, deletedAt=NULL WHERE id=?
                    """, arguments: [kind, title, preview, text, fingerprint, sourceBundle, now, existing])
                try db.execute(sql: "DELETE FROM asset WHERE clipId=?", arguments: [existing])
            } else {
                clipId = UUID().uuidString
                try db.execute(sql: """
                    INSERT INTO clip(id, kind, title, preview, text, createdAt, lastCopiedAt, copyCount,
                                     pinned, fingerprint, sourceBundle, contentHash)
                    VALUES(?,?,?,?,?,?,?,1,0,?,?,?)
                    """, arguments: [clipId, kind, title, preview, text, now, now, fingerprint, sourceBundle, contentHash])
            }
            for (type, data) in assets {
                try db.execute(sql: "INSERT OR REPLACE INTO asset(clipId, type, data) VALUES(?,?,?)",
                               arguments: [clipId, type, data])
            }
            victims = try enforceCapacity(db)
            return try Self.fetch(db, clipId)
        }
        discardThumbnails(victims)
        return saved
    }

    private static func fetch(_ db: Database, _ id: String) throws -> ClipRow {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM clip WHERE id = ?", arguments: [id]),
              let clip = decode(row) else {
            throw DatabaseError(message: "写入后无法读取剪贴板记录")
        }
        return clip
    }

    /// 删除 = 下放到“记录”（不立即物理删除），3 天后由 purge 清理。
    package func demoteToRecord(_ clipId: String) throws {
        try demoteToRecord([clipId])
    }

    package func demoteToRecord(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        try db.write { db in
            let update = try db.makeStatement(sql: "UPDATE clip SET deletedAt = ?, pinned = 0 WHERE id = ? AND deletedAt IS NULL")
            for id in ids { try update.execute(arguments: [now, id]) }
        }
    }

    /// Restore only existing records. Repeated or stale IDs leave active history untouched.
    @discardableResult
    package func restoreFromRecord(_ ids: [String], pinned: Set<String> = []) throws -> [String] {
        guard !ids.isEmpty else { return [] }
        let now = Date().timeIntervalSince1970
        return try db.write { db in
            let update = try db.makeStatement(sql: """
                UPDATE clip SET deletedAt = NULL, lastCopiedAt = ?, pinned = ?
                WHERE id = ? AND deletedAt IS NOT NULL
                """)
            var restored = [String]()
            for id in ids {
                try update.execute(arguments: [now, pinned.contains(id) ? 1 : 0, id])
                if db.changesCount > 0 { restored.append(id) }
            }
            return restored
        }
    }

    /// 放出：从记录回到活跃区（清空删除标记，刷新时间）。
    package func promoteFromRecord(_ clipId: String) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE clip SET deletedAt = NULL, lastCopiedAt = ? WHERE id = ?",
                           arguments: [Date().timeIntervalSince1970, clipId])
        }
    }

    package func setPinned(_ clipId: String, _ pinned: Bool) throws {
        try db.write { db in try db.execute(sql: "UPDATE clip SET pinned = ? WHERE id = ? AND deletedAt IS NULL", arguments: [pinned ? 1 : 0, clipId]) }
    }

    package func clearActive() throws {
        try db.write { db in try db.execute(sql: "UPDATE clip SET deletedAt = ? WHERE pinned = 0 AND deletedAt IS NULL", arguments: [Date().timeIntervalSince1970]) }
    }

    package func clearRecords() throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM kv WHERE key = 'contentHash.v1'")
            try db.execute(sql: "DELETE FROM asset WHERE clipId IN (SELECT id FROM clip WHERE deletedAt IS NOT NULL AND pinned = 0)")
            try db.execute(sql: "DELETE FROM clip WHERE deletedAt IS NOT NULL AND pinned = 0")
        }
        // 仅在用户主动清理时回收空页，避免普通采集触发整库重写。
        try reclaimStorage()
    }

    private func reclaimStorage() throws {
        try removeOrphans()
        try db.vacuum()
        _ = try db.writeWithoutTransaction { try $0.checkpoint(.truncate) }
    }

    package func databaseSizeBytes() throws -> Int64 {
        _ = try db.writeWithoutTransaction { try $0.checkpoint(.passive) }
        return try Int64(dbURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }

    package func hardDelete(_ id: String) throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM asset WHERE clipId = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM clip WHERE id = ?", arguments: [id])
        }
    }

    /// 保留策略落库：活跃 20（新→旧），其余 3 天内留在记录，超期物理删除；置顶豁免。
    package func applyRetention(activeCount: Int = 20, days: Int = 3, now: Date = Date(), refill: Bool = false) throws {
        let policy = RetentionPolicy(activeCount: activeCount, recordRetentionDays: days, now: now)
        let nowTS = now.timeIntervalSince1970
        let cutoff = policy.cutoff.timeIntervalSince1970
        var victims = [String]()
        try db.write { db in
            victims = try String.fetchAll(db, sql: "SELECT id FROM clip WHERE pinned=0 AND deletedAt < ? AND thumbPath IS NOT NULL", arguments: [cutoff])
            try db.execute(sql: """
                UPDATE clip SET deletedAt = ? WHERE rowid IN (
                  SELECT rowid FROM clip WHERE pinned = 0 AND deletedAt IS NULL
                  ORDER BY lastCopiedAt DESC, rowid DESC LIMIT -1 OFFSET ?)
                """, arguments: [nowTS, policy.activeLimit])
            try db.execute(sql: """
                DELETE FROM asset WHERE clipId IN (SELECT id FROM clip WHERE pinned = 0 AND deletedAt < ?)
                """, arguments: [cutoff])
            try db.execute(sql: "DELETE FROM clip WHERE pinned = 0 AND deletedAt < ?", arguments: [cutoff])
            if refill {
                try db.execute(sql: """
                    UPDATE clip SET deletedAt = NULL WHERE rowid IN (
                      SELECT rowid FROM clip WHERE pinned = 0 AND deletedAt >= ?
                      ORDER BY lastCopiedAt DESC, rowid DESC
                      LIMIT MAX(0, ? - (SELECT COUNT(*) FROM clip WHERE pinned = 0 AND deletedAt IS NULL)))
                    """, arguments: [cutoff, policy.activeLimit])
            }
            if limits.enabled && limits.recordCount > 0 {
                let surplus = try String.fetchAll(db, sql: """
                    SELECT id FROM clip WHERE deletedAt IS NOT NULL AND pinned=0
                    ORDER BY lastCopiedAt DESC, rowid DESC LIMIT -1 OFFSET ?
                    """, arguments: [limits.recordCount])
                for id in surplus { try Self.evict(db, id: id) }
                victims += surplus
            }
        }
        discardThumbnails(victims)
    }

}

extension Store {
    package func recordCount() throws -> Int {
        try db.read { try Self.recordCount($0) }
    }

    private static func recordCount(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM clip WHERE deletedAt IS NOT NULL AND pinned = 0") ?? 0
    }
}
extension Store {
    package func reset() throws {
        try db.write { try $0.execute(sql:"DELETE FROM mark_asset; DELETE FROM mark; DELETE FROM asset; DELETE FROM clip; DELETE FROM kv;") }
        try reclaimStorage()
    }
}

extension Store {
    package var thumbs: URL { dbURL.deletingLastPathComponent().appendingPathComponent("thumbs",isDirectory:true) }
    package func thumbnail(_ data:Data,id:String) throws {
        guard UUID(uuidString:id) != nil else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: thumbs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: thumbs.path)
        let url = thumbs.appendingPathComponent(id+".png")
        try data.write(to:url,options:.atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try db.write { try $0.execute(sql:"UPDATE clip SET thumbPath = ? WHERE id = ?",arguments:[url.path,id]) }
    }
    package func removeOrphans() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath:thumbs.path) else { return }
        try db.write { db in
            let keep = try Set(String.fetchAll(db, sql: """
                SELECT id FROM clip WHERE thumbPath IS NOT NULL
                UNION SELECT id FROM mark WHERE thumbPath IS NOT NULL
                """))
            for url in try fm.contentsOfDirectory(at: thumbs, includingPropertiesForKeys: nil)
                where url.pathExtension == "png" {
                let id = url.deletingPathExtension().lastPathComponent
                if UUID(uuidString: id) != nil && !keep.contains(id) { try fm.removeItem(at: url) }
            }
        }
    }
}
