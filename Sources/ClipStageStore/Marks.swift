import Foundation
import GRDB

extension Store {
    package enum MarkResult: Equatable {
        case added, alreadyMarked, full
    }

    package func marks() throws -> [ClipRow] {
        try db.read {
            try Row.fetchAll($0, sql: "SELECT * FROM mark ORDER BY markedAt DESC, rowid DESC").compactMap(Self.decode)
        }
    }

    package func markedKeys() throws -> Set<String> {
        try db.read { try Set(String.fetchAll($0, sql: "SELECT dedupKey FROM mark")) }
    }

    @discardableResult
    package func addMark(for clipID: String, limit: Int) throws -> MarkResult {
        let markID = UUID().uuidString
        let thumbnail = thumbs.appendingPathComponent(markID + ".png")
        do {
            return try db.write { db in
                guard let record = try Row.fetchOne(db, sql: "SELECT * FROM clip WHERE id = ?", arguments: [clipID]),
                      let clip = Self.decode(record) else { throw CocoaError(.fileReadNoSuchFile) }
                if try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM mark WHERE dedupKey = ?)",
                                     arguments: [clip.markKey]) == true { return .alreadyMarked }
                if try (Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mark") ?? 0) >= limit { return .full }
                var thumbnailPath: String?
                if let path = clip.thumbPath, FileManager.default.fileExists(atPath: path) {
                    let data = try Data(contentsOf: URL(fileURLWithPath: path))
                    try data.write(to: thumbnail, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: thumbnail.path)
                    thumbnailPath = thumbnail.path
                }
                try db.execute(sql: """
                    INSERT INTO mark(id, dedupKey, markedAt, kind, title, preview, text, createdAt,
                                     lastCopiedAt, copyCount, pinned, deletedAt, fingerprint, sourceBundle,
                                     thumbPath, contentHash)
                    SELECT ?, ?, ?, kind, title, preview, text, createdAt, lastCopiedAt, copyCount, 0, NULL,
                           fingerprint, sourceBundle, ?, contentHash FROM clip WHERE id = ?
                    """, arguments: [markID, clip.markKey, Date().timeIntervalSince1970, thumbnailPath, clipID])
                try db.execute(sql: """
                    INSERT INTO mark_asset(markId, type, data) SELECT ?, type, data FROM asset WHERE clipId = ?
                    """, arguments: [markID, clipID])
                return .added
            }
        } catch {
            discardThumbnails([markID])
            throw error
        }
    }

    package func removeMarks(ids: [String]) throws {
        try removeMarks(matching: "id", values: ids)
    }

    package func removeMark(key: String) throws {
        try removeMarks(matching: "dedupKey", values: [key])
    }

    private func removeMarks(matching column: String, values: [String]) throws {
        let removed = try db.write { db in
            var removed = [String]()
            for value in values {
                if let id = try String.fetchOne(db, sql: "SELECT id FROM mark WHERE \(column) = ?", arguments: [value]) {
                    try db.execute(sql: "DELETE FROM mark_asset WHERE markId = ?", arguments: [id])
                    try db.execute(sql: "DELETE FROM mark WHERE id = ?", arguments: [id])
                    removed.append(id)
                }
            }
            return removed
        }
        discardThumbnails(removed)
    }
}
