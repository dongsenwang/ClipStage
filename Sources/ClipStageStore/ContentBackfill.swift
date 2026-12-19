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
