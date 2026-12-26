import AppKit
import ClipStageKit
import ClipStageStore
import GRDB

@MainActor func checkContentDedup() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let plain = ("public.utf8-plain-text", Data("hello".utf8))
    let html = ("public.html", Data("<b>hello</b>".utf8))
    let rtf = ("public.rtf", Data(#"{\rtf1 hello}"#.utf8))
    func payload(_ kind: String, _ assets: [(String, Data)]) -> ClipPayload {
        ClipPayload(kind: kind, text: "hello", assets: assets)
    }
    let text = payload("text", [plain])
    let rich = payload("rtf", [rtf])
    let web = payload("html", [html])
    for version in ["v1", "v2-preview", "v4-content-hash", "v5-marks"] {
        let url = dir.appendingPathComponent("untracked-" + version)
        let db = try DatabaseQueue(path: url.path)
        try Store.migrator.migrate(db, upTo: version)
        try db.write { db in
            try db.execute(sql: "INSERT INTO clip(id,kind,title,text,createdAt,lastCopiedAt,fingerprint) VALUES('old','text','hello','hello',1,1,?)",
                           arguments: [text.fingerprint])
            try db.execute(sql: "INSERT INTO asset VALUES('old',?,?)", arguments: [plain.0,plain.1])
            if version != "v1" { try db.execute(sql: "UPDATE clip SET preview='preserved'") }
            try db.execute(sql: "DROP TABLE grdb_migrations")
        }
        try db.close()
        let migrated = try Store(databaseURL: url)
        let reopened = try Store(databaseURL: url)
        let row = try text.save(reopened, source: nil)
        check(try row.id == "old" && row.copyCount == 2 && row.preview == (version == "v1" ? nil : "preserved")
            && migrated.activeClips(limit: 10).count == 1 && migrated.assets(for: row.id).first?.1 == plain.1,
            version + " 无迁移记录重复打开保留原数据")
    }
    for version in ["v1", "v2-preview", "v3-active-index"] {
        let url = dir.appendingPathComponent(version)
        let db = try DatabaseQueue(path: url.path)
        try Store.migrator.migrate(db, upTo: version)
        try db.write { db in
            for (id, item) in [("a",text), ("b",rich)] {
                try db.execute(sql: "INSERT INTO clip(id,kind,title,text,createdAt,lastCopiedAt,fingerprint) VALUES(?,?,?,?,1,1,?)",
                               arguments: [id,item.kind,item.title,item.text,item.fingerprint])
                try db.execute(sql: "INSERT INTO asset VALUES(?,?,?)", arguments: [id,item.assets[0].0,item.assets[0].1])
            }
        }
        try db.close()
        let store = try Store(databaseURL: url)
        let before = try store.activeClips(limit: 10)
        check(before.count == 2 && Set(before.map(\.fingerprint)) == [text.fingerprint, rich.fingerprint],
              version + " 升级保留行数和指纹")
        let first = try store.backfillBatch(limit: 1) { $0.contentHash }
        let reopened = try Store(databaseURL: url)
        let second = try reopened.backfillBatch(limit: 1) { $0.contentHash }
        let expected = before.map { row in
            var row = row
            row.contentHash = row.kind == "text" ? text.contentHash : rich.contentHash
            return row
        }
        check(try first && second && !reopened.backfillBatch(limit: 1) { $0.contentHash }
              && reopened.activeClips(limit: 10) == expected, version + " 回填断点续跑写入哈希但不合并旧行")
        let exact = try text.save(store, source: nil)
        check(exact.id == "a" && exact.copyCount == 2, version + " 精确命中优先")
        let fallback = try web.save(reopened, source: nil)
        check(fallback.id == "a" && fallback.copyCount == 3, version + " 回填后跨格式复用")
        try store.clearActive()
        try store.clearRecords()
        let inspect = try DatabaseQueue(path: url.path)
        func clean() throws -> Bool {
            try inspect.read { db in
                try Int.fetchOne(db, sql: "SELECT (SELECT COUNT(*) FROM asset)+(SELECT COUNT(*) FROM kv)+(SELECT COUNT(*) FROM clip)") == 0
                    && String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok"
                    && Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master WHERE name='clip_content' AND sql LIKE '%WHERE contentHash IS NOT NULL%'") == 1
            }
        }
        check(try clean(), version + " 清记录后资产、水位和索引一致")
        _ = try text.save(store, source: nil)
        try inspect.write { try $0.execute(sql: "INSERT INTO kv VALUES('probe','x')") }
        try store.reset()
        check(try clean(), version + " 重置后无残留")
    }

    let badURL = dir.appendingPathComponent("malformed-rows")
    let malformedStore = try Store(databaseURL: badURL)
    let badDB = try DatabaseQueue(path: badURL.path)
    try badDB.write { db in
        try db.execute(sql: """
            INSERT INTO clip(id,kind,title,createdAt,lastCopiedAt,copyCount,fingerprint,deletedAt)
            VALUES('active-good','text','good',1,1,1,'good-a',NULL),
                  ('active-bad','text','bad','invalid',2,1,'bad-a',NULL),
                  ('record-good','text','good',1,1,1,'good-r',3),
                  ('record-bad','text','bad',1,1,x'FFFF','bad-r',3)
            """)
    }
    check(try malformedStore.activeClips(limit: 10).map(\.id) == ["active-good"],
          "活跃历史跳过无法解码的值")
    check(try malformedStore.recordClips().map(\.id) == ["record-good"],
          "记录层跳过无法解码的值")
    do {
        _ = try malformedStore.repeatExact("bad-a")
        check(false, "坏行精确回读返回可处理的错误")
    } catch is DatabaseError {
        check(true, "坏行精确回读返回可处理的错误")
    }

    let store = try Store(databaseURL: dir.appendingPathComponent("new"))
    let a = try text.save(store, source: "A")
    let b = try rich.save(store, source: "B")
    check(try a.id == b.id && b.copyCount == 2 && store.assets(for:b.id).first?.1 == rtf.1, "RTF 合并保留原始字节")
    let c = try web.save(store, source: "C")
    check(try c.id == a.id && c.copyCount == 3 && store.assets(for:c.id).first?.1 == html.1, "HTML 合并保留原始字节")
    let disabled = try Store(databaseURL: dir.appendingPathComponent("disabled"))
    let raw = try rich.save(disabled, source: nil, smart: false)
    let match = try web.save(disabled, source: nil, smart: true)
    check(raw.id == match.id && match.copyCount == 2, "关闭期间双写后重新启用")
    let separate = try text.save(store, source: nil, smart: false)
    let third = try rich.save(store, source: nil, smart: false)
    check(Set([c.id,separate.id,third.id]).count == 3, "关闭智能去重后分离包装")
    let changed = payload("text", [(plain.0,Data("Hello".utf8))])
    check(try changed.save(store, source: nil).copyCount == 1, "不同正文不合并")
    check(payload("text", [(plain.0,Data(" hello\r\n".utf8))]).contentHash == text.contentHash, "首尾空白归一")
    let mixed = payload("rtf", [html,plain,rtf])
    let vector = "49fbf4e7fff19bd2f6595321fbdfc0d6582c7632478c901962a976a5328bb828"
    let x = try mixed.save(store, source: nil, smart: false)
    let y = try payload("rtf", [rtf,html,plain]).save(store, source: nil)
    check(x.id == y.id && y.copyCount == 2 && x.fingerprint == vector && y.fingerprint == vector, "生产路径混合资产乱序固定向量")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    check(try PasteboardWriter.write(store.assets(for:x.id), to:board) && board.data(forType:.html) == html.1
          && board.data(forType:.rtf) == rtf.1, "原始富文本逐字节回贴")
    func picture(_ rgba: [UInt8], _ format: NSBitmapImageRep.FileType) throws -> ClipPayload {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
        guard let pixels = rep.bitmapData else { throw CocoaError(.fileWriteUnknown) }
        for x in 0..<4 { for y in 0..<4 {
            for i in 0..<4 { pixels[y * rep.bytesPerRow + x * 4 + i] = rgba[i] }
        } }
        guard let data = rep.representation(using: format, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return payload("image", [(format == .png ? "public.png" : "public.tiff", data)])
    }
    let png = try picture([255,0,0,255], .png), tiff = try picture([255,0,0,255], .tiff)
    let blue = try picture([0,0,255,255], .png)
    check(png.contentHash != nil && png.contentHash == tiff.contentHash && blue.contentHash != png.contentHash,
          "跨格式同像素合并，不同颜色分离")
    check(try png.save(store, source:nil).id == tiff.save(store, source:nil).id, "图片规范化落库复用")
    let link = payload("html", [(html.0,Data("<a href='one'>hello</a>".utf8))])
    check(link.contentHash == nil, "带链接富文本保留精确语义")
    let invalid = payload("image", [("public.png",Data([1,2]))])
    check(try invalid.contentHash == nil && invalid.save(store, source:nil).copyCount == 1, "解码失败按精确指纹保存")
    let files = payload("files", [("public.file-url", Data("file:///tmp/A%20B".utf8))])
    let local = payload("files", [("public.file-url", Data("file://localhost/tmp/A%20B".utf8))])
    check(files.contentHash != nil && files.contentHash == local.contentHash, "本地文件 URL 按路径归一")
    try checkDedupBoundaries(in: dir)
}
