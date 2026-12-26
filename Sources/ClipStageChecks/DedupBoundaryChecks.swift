import AppKit
import ClipStageKit
import ClipStageStore
import GRDB
import ImageIO

@MainActor func checkDedupBoundaries(in directory: URL) throws {
    func html(_ source: String) -> ClipPayload {
        ClipPayload(kind: "html", text: source, assets: [("public.html", Data(source.utf8))])
    }
    func plain(_ value: String) -> ClipPayload {
        ClipPayload(kind: "text", text: value, assets: [("public.utf8-plain-text", Data(value.utf8))])
    }
    let store = try Store(databaseURL: directory.appendingPathComponent("boundaries"))
    let entity = html("<b>a&nbsp;b</b>"), literal = plain("a&nbsp;b")
    let web = try entity.save(store, source: nil)
    let text = try literal.save(store, source: nil)
    check(try web.id != text.id && store.assets(for: web.id).first?.1 == entity.assets[0].1,
          "HTML 实体与字面纯文本分别保留原始资产")
    check(try entity.save(store, source: nil).copyCount == 2, "复杂 HTML 仍按精确指纹去重")
    for source in ["&#38;", "&#x26;", "&copy", "a<div>b</div>", "a<P>b</P>", "a<pre>b</pre>", "<PRE>a</PRE>b"] {
        check(html(source).contentHash == nil, "实体或块边界不可靠时跳过智能去重 \(source)")
    }
    for source in ["<p>a   b</p>", "a <b> b</b>", "a\nb", "a\tb", "a\r\nb"] {
        check(html(source).contentHash == nil, "HTML 可折叠空白不能等同字面纯文本 \(source.debugDescription)")
    }
    check(html("a<br> b").contentHash == nil, "HTML 换行后的折叠空格不匹配纯文本缩进")
    check(html("<p>a </p><p>b</p>").contentHash == nil, "HTML 段末的折叠空格不匹配纯文本尾空格")
    check(html("<b>a</b><br>b").contentHash == plain("a\nb").contentHash, "显式换行仍能匹配纯文本")
    let escaped = html("<p>&lt;&amp;nbsp;&quot;&gt;</p>")
    check(escaped.contentHash != nil && escaped.contentHash == plain("<&nbsp;\">").contentHash,
          "简单 HTML 与支持的实体只解码一次")

    // Mirror TIFF-only capture: preserve the original bytes alongside the generated page-zero PNG.
    func image(_ red: CGFloat) throws -> CGImage {
        guard let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        ctx.setFillColor(red: red, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        guard let picture = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return picture
    }
    func capturedTIFF(_ pages: [CGFloat]) throws -> ClipPayload {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.tiff" as CFString, pages.count, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        for red in pages { CGImageDestinationAddImage(destination, try image(red), nil) }
        guard CGImageDestinationFinalize(destination),
              let source = CGImageSourceCreateWithData(data, nil),
              let first = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        let png = try ClipPayload.image(first)
        return ClipPayload(kind: "image", text: png.text, assets: [("public.tiff", data as Data)] + png.assets)
    }
    let first = try capturedTIFF([1, 0]), second = try capturedTIFF([1, 0.5])
    let original = try first.save(store, source: nil)
    let other = try second.save(store, source: nil)
    check(try first.contentHash == nil && original.id != other.id
          && store.assets(for: original.id).contains { $0.1 == first.assets[0].1 },
          "多页 TIFF 首帧相同、后续页不同必须分开保留")
    let single = try capturedTIFF([1])
    let png = ClipPayload(kind: "image", text: single.text, assets: [single.assets[1]])
    check(try single.contentHash != nil && single.save(store, source: nil).id == png.save(store, source: nil).id,
          "单页 TIFF 搭配转码 PNG 仍按相同像素合并")
    let separate = try capturedTIFF([0.5])
    let separatePNG = ClipPayload(kind: "image", text: nil, assets: [separate.assets[1]])
    let mismatched = try ClipPayload(kind: "image", text: nil,
                                     assets: [capturedTIFF([0]).assets[0], separate.assets[1]])
    check(mismatched.contentHash == nil, "TIFF 与 PNG 像素不一致时保留精确指纹")

    // Seed the previous schema, including a detached bookmark and a duplicate exact key.
    let url = directory.appendingPathComponent("v6-ambiguous")
    let db = try DatabaseQueue(path: url.path)
    try Store.migrator.migrate(db, upTo: "v6-mark-content-hash")
    let detached = html("x<pre>y</pre>")
    let matching = try capturedTIFF([0.75])
    guard let oldDetached = plain("xy").contentHash, let oldMismatch = separatePNG.contentHash,
          let safeImage = matching.contentHash,
          let oldHTML = literal.contentHash, let oldImage = png.contentHash, let safe = escaped.contentHash
    else { throw CocoaError(.fileReadUnknown) }
    try db.write { db in
        for (id, item, hash) in [("entity", entity, oldHTML), ("pages", first, oldImage), ("simple", escaped, safe),
                                 ("mixed", mismatched, oldMismatch), ("match", matching, safeImage)] {
            try db.execute(sql: """
                INSERT INTO clip(id,kind,title,createdAt,lastCopiedAt,fingerprint,contentHash)
                VALUES(?,?,?,1,1,?,?)
                """, arguments: [id, item.kind, item.title, item.fingerprint, hash])
            try db.execute(sql: """
                INSERT INTO mark(id,kind,title,createdAt,lastCopiedAt,copyCount,markedAt,pinned,fingerprint,contentHash,dedupKey)
                VALUES(?,?,?,1,1,1,1,0,?,?,?)
                """, arguments: [id + "-mark", item.kind, item.title, item.fingerprint, hash, hash])
            for (key, bytes) in item.assets {
                try db.execute(sql: "INSERT INTO asset VALUES(?,?,?)", arguments: [id, key, bytes])
                try db.execute(sql: "INSERT INTO mark_asset VALUES(?,?,?)", arguments: [id + "-mark", key, bytes])
            }
        }
        // Some old snapshots only have the derived key.
        try db.execute(sql: "UPDATE mark SET contentHash = NULL WHERE id IN ('mixed-mark','match-mark')")
        try db.execute(sql: """
            INSERT INTO mark(id,kind,title,createdAt,lastCopiedAt,copyCount,markedAt,pinned,fingerprint,dedupKey)
            VALUES('duplicate','html','duplicate',1,1,1,1,0,?,?)
            """, arguments: [entity.fingerprint, entity.fingerprint])
        try db.execute(sql: "INSERT INTO mark_asset VALUES('duplicate','public.html',?)", arguments: [entity.assets[0].1])
        try db.execute(sql: """
            INSERT INTO mark(id,kind,title,createdAt,lastCopiedAt,copyCount,markedAt,pinned,fingerprint,contentHash,dedupKey)
            VALUES('detached','html','detached',1,1,1,1,0,?,?,?)
            """, arguments: [detached.fingerprint, oldDetached, oldDetached])
        try db.execute(sql: "INSERT INTO mark_asset VALUES('detached','public.html',?)", arguments: [detached.assets[0].1])
        // SQLite's TEXT affinity can still hold an old binary ID.
        try db.execute(sql: """
            INSERT INTO mark(id,kind,title,createdAt,lastCopiedAt,copyCount,markedAt,pinned,fingerprint,contentHash,dedupKey)
            VALUES(x'FFFF','html','binary',1,1,1,1,0,'binary-fingerprint','old-hash','old-hash')
            """)
        try db.execute(sql: "INSERT INTO mark_asset VALUES(x'FFFF','public.html',?)", arguments: [entity.assets[0].1])
    }
    try db.close()
    _ = try Store(databaseURL: url)
    let upgraded = try Store(databaseURL: url)
    while try upgraded.backfillBatch(hash: { $0.contentHash }) {}
    let keys = try upgraded.markedKeys()
    check(keys.contains("binary-fingerprint") && !keys.contains("old-hash"), "异常二进制 ID 也能按原 SQLite 值升级")
    check(keys.contains(safeImage) && keys.contains(mismatched.fingerprint) && !keys.contains(oldMismatch),
          "升级核对旧 TIFF 像素，保留匹配的标记键并解除错误关联")
    check(try separatePNG.save(upgraded, source: nil).id != "mixed"
          && upgraded.assets(for: "mixed").contains { $0.1 == mismatched.assets[0].1 }
          && upgraded.assets(for: "mixed-mark").contains { $0.1 == mismatched.assets[0].1 },
          "旧库同尺寸异色双格式图片和标记不能被单独复制的 PNG 覆盖")
    check(try upgraded.markCount() == 8 && keys.contains(safe) && keys.contains(entity.fingerprint)
          && keys.contains(detached.fingerprint) && !keys.contains(oldDetached)
          && keys.contains(first.fingerprint) && !keys.contains(oldHTML) && !keys.contains(oldImage),
          "升级重开清除不安全标记关联，保留安全摘要和重复指纹快照")
    check(try literal.save(upgraded, source: nil).id != "entity" && png.save(upgraded, source: nil).id != "pages"
          && upgraded.assets(for: "entity").first?.1 == entity.assets[0].1
          && upgraded.assets(for: "pages").contains { $0.1 == first.assets[0].1 },
          "升级重开后新纯文本和 PNG 不能覆盖旧 HTML、多页 TIFF")
    check(try upgraded.assets(for: "entity-mark").first?.1 == entity.assets[0].1
          && upgraded.assets(for: "pages-mark").contains { $0.1 == first.assets[0].1 }
          && upgraded.assets(for: "duplicate").first?.1 == entity.assets[0].1
          && upgraded.assets(for: "detached").first?.1 == detached.assets[0].1,
          "升级保留所有标记资产")
}
