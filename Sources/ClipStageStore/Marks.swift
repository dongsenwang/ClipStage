import Foundation
import GRDB
import ImageIO
import UniformTypeIdentifiers
import ClipStageCore

extension Store {
    package enum MarkResult: Equatable {
        case added, alreadyMarked, full
    }

    package struct RemovedMark {
        fileprivate var row: ClipRow
        fileprivate let key: String
        fileprivate let markedAt: Double
        fileprivate let assets: [(String, Data)]
        fileprivate let thumbnail: Data?
    }

    package func marks() throws -> [ClipRow] {
        try db.read {
            try Row.fetchAll($0, sql: "SELECT * FROM mark ORDER BY markedAt DESC, rowid DESC").compactMap(Self.decode)
        }
    }

    package func markCount() throws -> Int {
        try db.read { try Self.markCount($0) }
    }

    private static func markCount(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mark") ?? 0
    }

    // Build 10 could backfill a clip without updating the associated mark.
    private static let markContentHash = """
        COALESCE(NULLIF(mark.contentHash, ''),
                 (SELECT NULLIF(clip.contentHash, '') FROM clip WHERE clip.fingerprint = mark.fingerprint))
        """

    static func backfillMarkHash(_ db: Database, fingerprint: String, digest: String) throws {
        guard !digest.isEmpty else { return }
        // Keep the original unique key, snapshot ID and timestamp.
        try db.execute(sql: """
            UPDATE mark SET contentHash = ?
            WHERE fingerprint = ? AND NULLIF(contentHash, '') IS NULL
            """, arguments: [digest, fingerprint])
    }

    package func markedKeys() throws -> Set<String> {
        try db.read {
            try Set(String.fetchAll($0, sql: """
                SELECT dedupKey FROM mark UNION SELECT fingerprint FROM mark
                UNION SELECT \(Self.markContentHash) FROM mark WHERE \(Self.markContentHash) IS NOT NULL
                """))
        }
    }

    @discardableResult
    package func addMark(for clipID: String, limit: Int,
                         hash: (ClipPayload) -> String? = { _ in nil }) throws -> MarkResult {
        try writeMark { db, markID in
            guard let record = try Row.fetchOne(db, sql: "SELECT * FROM clip WHERE id = ?", arguments: [clipID]),
                  var clip = Self.decode(record) else { throw CocoaError(.fileReadNoSuchFile) }
            if try Self.hasMark(db, clip) { return .alreadyMarked }

            let assets: [(String, Data)] = try Row.fetchAll(
                db, sql: "SELECT type,data FROM asset WHERE clipId = ?", arguments: [clipID]
            ).map { ($0["type"], $0["data"]) }
            try validateSize(assets)
            if clip.contentHash?.isEmpty != false {
                clip.contentHash = hash(ClipPayload(kind: clip.kind, text: clip.text, assets: assets))
                if let digest = clip.contentHash {
                    try db.execute(sql: "UPDATE clip SET contentHash=? WHERE id=?", arguments: [digest, clip.id])
                    try Self.backfillMarkHash(db, fingerprint: clip.fingerprint, digest: digest)
                }
                if try Self.hasMark(db, clip) { return .alreadyMarked }
            }
            return try persistMark(db, id: markID, row: clip, assets: assets, limit: limit)
        }
    }

    /// A floating window owns these bytes even after its history row disappears.
    @discardableResult
    package func addMark(snapshot row: ClipRow, assets: [(String, Data)], limit: Int) throws -> MarkResult {
        try writeMark { db, markID in
            if try Self.hasMark(db, row) { return .alreadyMarked }
            guard !assets.isEmpty else { throw CocoaError(.fileReadUnknown) }
            try validateSize(assets)
            return try persistMark(db, id: markID, row: row, assets: assets, limit: limit, detached: true)
        }
    }

    private func writeMark(_ operation: (Database, String) throws -> MarkResult) throws -> MarkResult {
        let id = UUID().uuidString
        do {
            return try db.write { try operation($0, id) }
        } catch {
            discardThumbnails([id])
            throw error
        }
    }

    private func persistMark(_ db: Database, id: String, row: ClipRow,
                             assets: [(String, Data)], limit: Int, detached: Bool = false) throws -> MarkResult {
        guard try Self.markCount(db) < limit else { return .full }
        try checkMarkCapacity(db, addedBytes: assets.reduce(0) { $0 + $1.1.count })
        let thumbnail: Data?
        if detached {
            thumbnail = (try? thumbnailData(row)) ?? Self.snapshotThumbnail(kind: row.kind, assets: assets)
        } else {
            thumbnail = try thumbnailData(row)
        }
        let snapshot = RemovedMark(row: row, key: row.markKey, markedAt: Date().timeIntervalSince1970,
                                   assets: assets, thumbnail: thumbnail)
        try insertMark(db, id: id, snapshot: snapshot)
        try checkMarkCapacity(db, addedBytes: 0)
        return .added
    }

    private static func hasMark(_ db: Database, _ row: ClipRow) throws -> Bool {
        try Bool.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM mark WHERE dedupKey IN (?, ?) OR fingerprint = ? OR \(markContentHash) = ?)
            """, arguments: [row.markKey, row.fingerprint, row.fingerprint, row.contentHash.flatMap { $0.isEmpty ? nil : $0 }]) == true
    }

    private func checkMarkCapacity(_ db: Database, addedBytes: Int) throws {
        if limits.enabled, limits.hardBytes > 0, try Self.usedBytes(db) > limits.hardBytes - addedBytes {
            try StorageRejection.database.reject()
        }
    }

    private func thumbnailData(_ row: ClipRow) throws -> Data? {
        guard let path = row.thumbPath, FileManager.default.fileExists(atPath: path) else { return nil }
        return try Data(contentsOf: URL(fileURLWithPath: path))
    }

    private static func snapshotThumbnail(kind: String, assets: [(String, Data)]) -> Data? {
        guard kind == "image" else { return nil }
        for (type, data) in assets {
            let format = type.split(separator: ":").last
            guard format == "public.png" || format == "public.tiff",
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 512,
                  ] as CFDictionary) else { continue }
            let png = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, thumbnail, nil)
            if CGImageDestinationFinalize(destination) { return png as Data }
        }
        return nil
    }

    private func insertMark(_ db: Database, id: String, snapshot: RemovedMark) throws {
        let row = snapshot.row
        var thumbnailPath: String?
        if let data = snapshot.thumbnail {
            let url = thumbs.appendingPathComponent(id + ".png")
            try FileManager.default.createDirectory(at: thumbs, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            thumbnailPath = url.path
        }
        try db.execute(sql: """
            INSERT INTO mark(id, dedupKey, markedAt, kind, title, preview, text, createdAt, lastCopiedAt,
                             copyCount, pinned, deletedAt, fingerprint, sourceBundle, thumbPath, contentHash)
            VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, NULL, ?, ?, ?, ?)
            """, arguments: [id, snapshot.key, snapshot.markedAt, row.kind, row.title, row.preview, row.text,
                              row.createdAt, row.lastCopiedAt, row.copyCount, row.fingerprint,
                              row.sourceBundle, thumbnailPath, row.contentHash])
        for (type, data) in snapshot.assets {
            try db.execute(sql: "INSERT INTO mark_asset(markId,type,data) VALUES(?,?,?)", arguments: [id, type, data])
        }
    }

    @discardableResult
    package func removeMarks(ids: [String]) throws -> [RemovedMark] {
        try removeMarks(matching: "id IN (SELECT value FROM json_each(?))",
                        arguments: [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)])
    }

    package func removeMark(key: String) throws {
        _ = try removeMarks(matching: "dedupKey = ? OR fingerprint = ? OR \(Self.markContentHash) = ?", arguments: [key, key, key])
    }

    @discardableResult
    package func removeMarks(for rows: [ClipRow]) throws -> [RemovedMark] {
        let keys = Set(rows.flatMap { [$0.markKey, $0.fingerprint] })
        return try removeMarks(matching: """
            dedupKey IN (SELECT value FROM json_each(?1)) OR fingerprint IN (SELECT value FROM json_each(?1))
            OR \(Self.markContentHash) IN (SELECT value FROM json_each(?1))
            """, arguments: [String(decoding: try JSONEncoder().encode(keys), as: UTF8.self)])
    }

    private func removeMarks(matching predicate: String, arguments: StatementArguments) throws -> [RemovedMark] {
        let removed = try db.write { db in
            try Row.fetchAll(db, sql: """
                SELECT mark.*, \(Self.markContentHash) AS effectiveHash FROM mark WHERE \(predicate)
                """, arguments: arguments).map { record in
                guard var row = Self.decode(record) else { throw CocoaError(.fileReadCorruptFile) }
                row.contentHash = record["effectiveHash"]
                let assets: [(String, Data)] = try Row.fetchAll(
                    db, sql: "SELECT type,data FROM mark_asset WHERE markId = ?", arguments: [row.id]
                ).map { ($0["type"], $0["data"]) }
                let snapshot = RemovedMark(row: row, key: record["dedupKey"], markedAt: record["markedAt"],
                                           assets: assets, thumbnail: try thumbnailData(row))
                try db.execute(sql: "DELETE FROM mark_asset WHERE markId = ?", arguments: [row.id])
                try db.execute(sql: "DELETE FROM mark WHERE id = ?", arguments: [row.id])
                return snapshot
            }
        }
        discardThumbnails(removed.map(\.row.id))
        return removed
    }

    package func restoreMarks(_ removed: [RemovedMark]) throws {
        var inserted = [String]()
        do {
            try db.write { db in
                for var snapshot in removed {
                    // Backfill may have finished while this mark was off the table.
                    // Resolve the hash before deduplication and persist it with the snapshot.
                    if snapshot.row.contentHash?.isEmpty != false {
                        snapshot.row.contentHash = try String.fetchOne(db,
                            sql: "SELECT NULLIF(contentHash, '') FROM clip WHERE fingerprint = ?",
                            arguments: [snapshot.row.fingerprint])
                    }
                    guard try !Self.hasMark(db, snapshot.row) else { continue }
                    try validateSize(snapshot.assets)
                    inserted.append(snapshot.row.id)
                    try insertMark(db, id: snapshot.row.id, snapshot: snapshot)
                }
                if !inserted.isEmpty { try checkMarkCapacity(db, addedBytes: 0) }
            }
        } catch {
            discardThumbnails(inserted)
            throw error
        }
    }
}
