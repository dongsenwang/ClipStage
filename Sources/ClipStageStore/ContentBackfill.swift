import Foundation
import GRDB
import ClipStageCore

extension Store {
    // Stable IDs survive VACUUM. Never merge or rewrite assets during migration.
    package func backfillBatch(limit: Int = 8, hash: (ClipPayload) -> String?) throws -> Bool {
        guard limit > 0 else { return false }
        let ids = try db.read { db in
            try String.fetchAll(db, sql: """
                SELECT id FROM clip WHERE contentHash IS NULL AND id >
                COALESCE((SELECT value FROM kv WHERE key='contentHash.v1'), '')
                ORDER BY id LIMIT ?
                """, arguments: [limit])
        }
        for id in ids {
            try Task.checkCancellation()
            let snapshot: (String, ClipPayload)? = try db.read { db in
                guard let row = try Row.fetchOne(db, sql: """
                    SELECT kind,text,fingerprint FROM clip WHERE id=? AND contentHash IS NULL
                    """, arguments: [id]) else { return nil }
                let assets: [(String, Data)] = try Row.fetchAll(db, sql: "SELECT type,data FROM asset WHERE clipId=?",
                                                            arguments: [id]).map { ($0["type"], $0["data"]) }
                return (row["fingerprint"], ClipPayload(kind: row["kind"], text: row["text"], assets: assets))
            }
            guard let (fingerprint, payload) = snapshot else { continue }
            let digest = hash(payload)
            try Task.checkCancellation()
            try db.write { db in
                try db.execute(sql: "UPDATE clip SET contentHash=? WHERE id=? AND fingerprint=? AND contentHash IS NULL",
                               arguments: [digest, id, fingerprint])
                guard db.changesCount == 1 else { return }
                if let digest { try Self.backfillMarkHash(db, fingerprint: fingerprint, digest: digest) }
                try db.execute(sql: "INSERT OR REPLACE INTO kv(key,value) VALUES('contentHash.v1',?)", arguments: [id])
            }
        }
        return ids.count == limit
    }
}

extension Store {
    static func invalidateAmbiguousHashes(_ db: Database) throws {
        // With both image formats, old builds hashed only the PNG. Its TIFF companion
        // may be an independent external image. Read and verify one original at a time.
        let candidates = try Row.fetchAll(db, sql: """
            SELECT clip.id, asset.type, 0 AS bookmark, clip.contentHash AS oldHash
            FROM clip JOIN asset ON clip.id = asset.clipId
            WHERE clip.contentHash IS NOT NULL AND (asset.type = 'public.html' OR
                (asset.type = 'public.tiff' AND EXISTS(
                    SELECT 1 FROM asset png WHERE png.clipId = clip.id AND png.type = 'public.png')))
            UNION ALL
            SELECT mark.id, mark_asset.type, 1, COALESCE(NULLIF(mark.contentHash, ''), mark.dedupKey)
            FROM mark JOIN mark_asset ON mark.id = mark_asset.markId
            WHERE (mark.contentHash IS NOT NULL OR mark.dedupKey != mark.fingerprint)
              AND (mark_asset.type = 'public.html' OR
                (mark_asset.type = 'public.tiff' AND EXISTS(
                    SELECT 1 FROM mark_asset png WHERE png.markId = mark.id AND png.type = 'public.png')))
            """)
        for row in candidates {
            let id = try row.decode(DatabaseValue.self, forColumn: "id")
            let type = try row.decode(String.self, forColumn: "type")
            let bookmark = try row.decode(Bool.self, forColumn: "bookmark")
            let reliable = try autoreleasepool {
                let sql = bookmark ? "SELECT data FROM mark_asset WHERE markId=? AND type=?"
                                   : "SELECT data FROM asset WHERE clipId=? AND type=?"
                guard let bytes = try Data.fetchOne(db, sql: sql, arguments: [id, type]) else { return false }
                if type == "public.html" { return ContentEligibility.inlineHTML(bytes) != nil }
                guard let digest = ContentEligibility.imageDigest(bytes) else { return false }
                return try row.decode(DatabaseValue.self, forColumn: "oldHash") == digest.hash.databaseValue
            }
            guard !reliable else { continue }
            if bookmark {
                // A legacy duplicate may already own the exact key. Both snapshots
                // still match by fingerprint, but each needs a distinct unique key.
                try db.execute(sql: """
                    UPDATE mark SET contentHash = NULL, dedupKey = CASE WHEN EXISTS(
                        SELECT 1 FROM mark other WHERE other.id != mark.id AND other.dedupKey = mark.fingerprint
                    ) THEN 'exact:' || hex(id) ELSE fingerprint END WHERE id = ?
                    """, arguments: [id])
            } else {
                try db.execute(sql: "UPDATE clip SET contentHash = NULL WHERE id = ?", arguments: [id])
            }
        }
    }
}
