import AppKit
import ClipStageCore
import ClipStageKit
import ClipStageStore
import Foundation
import GRDB

@MainActor func checkMarks() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let databaseURL = folder.appendingPathComponent("marks.sqlite")
    let store = try Store(databaseURL: databaseURL)
    let plain = NSPasteboard.PasteboardType.string.rawValue
    let bytes = Data("marked fixture".utf8)
    let original = try store.ingest(kind: "text", title: "First", text: "marked fixture", assets: [(plain, bytes)],
                                    fingerprint: "fp1", sourceBundle: nil, contentHash: "same", smart: false)
    let duplicate = try store.ingest(kind: "text", title: "Second", text: "marked fixture", assets: [(plain, bytes)],
                                     fingerprint: "fp2", sourceBundle: nil, contentHash: "same", smart: false)
    let legacy = try store.ingest(kind: "text", title: "Legacy", text: "other", assets: [(plain, Data("other".utf8))],
                                  fingerprint: "legacy", sourceBundle: nil, contentHash: "", smart: false)
    try store.thumbnail(Data([1, 2, 3]), id: original.id)
    check(try store.addMark(for: original.id, limit: 1) == .added, "标记复制独立快照")
    check(try store.addMark(for: duplicate.id, limit: 1) == .alreadyMarked, "同内容已标记时不受上限拦截")
    check(legacy.markKey == legacy.fingerprint, "旧条目空内容哈希回退到指纹")
    check(try store.addMark(for: legacy.id, limit: 1) == .full, "达到上限拦截且不驱逐")
    check(try store.addMark(for: legacy.id, limit: 2) == .added, "有空位允许新增标记")
    check(try store.addMark(for: duplicate.id, limit: 1) == .alreadyMarked && store.marks().count == 2,
          "调低上限保留已有标记")
    let keys = try store.markedKeys()
    check(keys.contains(original.markKey) && keys.contains(duplicate.markKey), "同内容条目同步亮起")
    let marked = try store.marks()
    guard marked.count == 2, let snapshot = marked.last, let thumb = snapshot.thumbPath else {
        return check(false, "标记倒序完整返回及独立缩略图")
    }
    check(marked.first?.markKey == legacy.markKey && snapshot.title == original.title && snapshot.id != original.id,
          "标记倒序完整返回及独立编号")
    try store.clearActive()
    var limits = StorageLimits()
    limits.enabled = true
    limits.recordCount = 1
    store.limits = limits
    try store.applyRetention(now: Date())
    check(try store.recordClips().count == 1 && store.marks().count == 2, "记录容量驱逐不触及标记")
    try store.applyRetention(now: Date().addingTimeInterval(4 * 86400))
    try store.clearRecords()
    let reopened = try Store(databaseURL: databaseURL)
    let assets = try reopened.assets(for: snapshot.id)
    check(try reopened.marks().count == 2 && assets.first?.1 == bytes
          && Data(contentsOf: URL(fileURLWithPath: thumb)) == Data([1, 2, 3]),
          "重开数据库保留标记、资产与缩略图")
    check(try reopened.assets(for: original.id).isEmpty, "原历史已清理而快照仍可用")

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    let poller = PasteboardPoller(board, defaults: defaults)
    var captures = 0
    poller.onCopy = { _, _ in captures += 1 }
    poller.start()
    defer { poller.stop() }
    check(PasteboardWriter.write(assets, to: board, markSource: false), "单条标记写入剪贴板")
    poller.poll(source: nil)
    check(captures == 1, "单条标记回入历史采集")
    let batch = try PasteboardWriter.batch([assets, assets], kind: .text)
    check(PasteboardWriter.write(batch, to: board), "批量标记保留来源标记")
    poller.poll(source: nil)
    check(captures == 1, "批量标记不回入历史采集")
    try reopened.removeMark(key: original.markKey)
    let remaining = try reopened.markedKeys()
    check(!remaining.contains(original.markKey) && !remaining.contains(duplicate.markKey), "取消标记使同内容条目同步消失")
    check(try reopened.assets(for: snapshot.id).isEmpty && !FileManager.default.fileExists(atPath: thumb),
          "取消标记删除资产与缩略图")
    try reopened.removeMarks(ids: [marked[0].id])
    check(try reopened.marks().isEmpty, "按编号彻底取消标记")
    let old = try reopened.ingest(kind: "text", title: "Before backfill", text: "late hash",
                                  assets: [(plain, Data("late hash".utf8))], fingerprint: "old-fingerprint",
                                  sourceBundle: nil, contentHash: nil, smart: false)
    let html = try reopened.ingest(kind: "html", title: "Before backfill HTML", text: "late hash",
                                   assets: [("public.html", Data("<b>late hash</b>".utf8))],
                                   fingerprint: "legacy-html-fingerprint", sourceBundle: nil, contentHash: nil,
                                   smart: false)
    try reopened.addMark(for: old.id, limit: 10)
    check(try reopened.marks().first?.contentHash == nil, "旧标记最初只有指纹")
    while try reopened.backfillBatch(limit: 1, hash: { $0.contentHash }) {}
    let siblings = try reopened.activeClips(limit: 10).filter { $0.id == old.id || $0.id == html.id }
    guard let backfilled = siblings.first(where: { $0.id == old.id }),
          let backfilledHTML = siblings.first(where: { $0.id == html.id }),
          let hash = backfilled.contentHash, backfilledHTML.contentHash == hash else {
        return check(false, "跨格式历史回填为同一哈希")
    }
    check(try reopened.marks().first?.contentHash == hash, "历史回填同事务更新旧标记哈希")
    let mapped = try reopened.markedKeys()
    check(siblings.allSatisfy { mapped.contains($0.markKey) }, "先标记后回填，纯文本和 HTML 同时映射到标记")
    check(try reopened.addMark(for: html.id, limit: 10, hash: { $0.contentHash }) == .alreadyMarked
          && reopened.markCount() == 1, "回填后标记 HTML 不重复写入")

    // Recreate a persisted Build 10 state: clip hashes exist but the mark hash was never filled.
    let legacyConnection = try DatabaseQueue(path: databaseURL.path)
    try legacyConnection.write { db in
        try db.execute(sql: "UPDATE mark SET contentHash = NULL")
        try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v6-mark-content-hash'")
    }
    try legacyConnection.close()
    let legacyMapped = try reopened.markedKeys()
    check(siblings.allSatisfy { legacyMapped.contains($0.markKey) }, "构建 10 遗留快照沿历史指纹映射同内容")
    check(try reopened.addMark(for: html.id, limit: 10, hash: { $0.contentHash }) == .alreadyMarked
          && reopened.markCount() == 1, "构建 10 遗留快照拦截跨格式重复标记")
    let upgraded = try Store(databaseURL: databaseURL)
    check(try upgraded.marks().first?.contentHash == hash, "升级时固化构建 10 遗留快照的哈希")
    try upgraded.hardDelete(old.id)
    check(try upgraded.markedKeys().contains(backfilledHTML.markKey), "原历史条目清理后跨格式映射仍有效")
    try upgraded.removeMarks(for: [backfilledHTML])
    let afterUnmark = try reopened.markedKeys()
    check(try reopened.markCount() == 0 && siblings.allSatisfy {
        !afterUnmark.contains($0.markKey) && !afterUnmark.contains($0.fingerprint)
    }, "取消 HTML 标记后，纯文本和 HTML 同时取消映射")
    try reopened.addMark(for: html.id, limit: 10, hash: { $0.contentHash })
    check(try reopened.marks().first?.contentHash == hash, "快照保存内容哈希")

    let unfilled = try reopened.ingest(kind: "text", title: "Compute on mark", text: "unfilled",
                                       assets: [(plain, Data("unfilled".utf8))], fingerprint: "unfilled",
                                       sourceBundle: nil, contentHash: nil, smart: false)
    try reopened.addMark(for: unfilled.id, limit: 10, hash: { $0.contentHash })
    let beforeUndo = try reopened.marks()
    check(beforeUndo.first?.contentHash != nil, "标记主动补算空哈希")
    let removed = try reopened.removeMarks(ids: [beforeUndo[1].id])
    try reopened.restoreMarks(removed)
    check(try reopened.marks() == beforeUndo, "撤销恢复原标记编号、资产和时间顺序")

    let oversized = try reopened.ingest(kind: "image", title: "Too large", text: nil,
                                        assets: [("public.png", Data(repeating: 9, count: 80_000))],
                                        fingerprint: "too-large", sourceBundle: nil, contentHash: nil, smart: false)
    limits.assetBytes = 50_000
    reopened.limits = limits
    do {
        try reopened.addMark(for: oversized.id, limit: 10)
        check(false, "标记前拒绝超单资产上限")
    } catch StorageRejection.asset {
        check(try reopened.markCount() == 2, "标记前拒绝超单资产上限")
    }
    limits.assetBytes = 100_000
    limits.hardBytes = try reopened.usedBytes() + 40_000
    reopened.limits = limits
    do {
        try reopened.addMark(for: oversized.id, limit: 10)
        check(false, "预估超过硬上限拒绝标记")
    } catch StorageRejection.database {
        check(try reopened.markCount() == 2 && reopened.recordClips().isEmpty,
              "预估超过硬上限拒绝标记且无副作用")
    }

    reopened.limits = StorageLimits()
    guard let context = CGContext(data: nil, width: 800, height: 400, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let image = context.makeImage() else { throw CocoaError(.fileReadUnknown) }
    let created = try ClipPayload.image(image).save(reopened, source: nil)
    guard let detached = try reopened.activeClips(limit: 20).first(where: { $0.id == created.id }),
          let originalThumbnail = detached.thumbPath else { throw CocoaError(.fileReadUnknown) }
    let detachedAssets = try reopened.assets(for: detached.id)
    try reopened.thumbnail(Data([1, 2, 3]), id: detached.id)
    try reopened.addMark(snapshot: detached, assets: detachedAssets, limit: 3)
    guard let cached = try reopened.marks().first(where: { $0.fingerprint == detached.fingerprint }),
          let cachedPath = cached.thumbPath else { throw CocoaError(.fileReadUnknown) }
    let rebuilt = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: cachedPath)))
    check(rebuilt?.pixelsWide == 512 && rebuilt?.pixelsHigh == 256, "悬浮保存不沿用损坏的历史缩略图")
    try reopened.removeMarks(ids: [cached.id])
    try FileManager.default.removeItem(atPath: originalThumbnail)
    try reopened.addMark(for: detached.id, limit: 3)
    guard let fromHistory = try reopened.marks().first(where: { $0.fingerprint == detached.fingerprint }) else {
        throw CocoaError(.fileReadUnknown)
    }
    let historyThumbnail = try fromHistory.thumbPath.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
    check(historyThumbnail.flatMap { NSBitmapImageRep(data: $0) }?.pixelsWide == 512,
          "从历史延迟标记时也能从完整原图恢复缺失缩略图")
    try reopened.removeMarks(ids: [fromHistory.id])
    try reopened.thumbnail(Data([1, 2, 3]), id: detached.id)
    try reopened.hardDelete(detached.id)
    try reopened.removeOrphans()
    check(!FileManager.default.fileExists(atPath: originalThumbnail),
          "延迟保存夹具的原历史缩略图已回收")
    do {
        try reopened.addMark(snapshot: detached, assets: [("public.png", Data())], limit: 3)
        check(false, "空图片不能创建不可用的悬浮标记")
        try reopened.removeMarks(for: [detached])
    } catch let error as CocoaError where error.code == .fileReadCorruptFile {
        check(try reopened.markCount() == 2, "空图片不能创建不可用的悬浮标记")
    }
    check(try reopened.addMark(snapshot: detached, assets: detachedAssets, limit: 2) == .full,
          "悬浮快照在历史删除后仍遵守标记数量上限")
    check(try reopened.addMark(snapshot: detached, assets: detachedAssets, limit: 3) == .added
        && reopened.addMark(snapshot: detached, assets: detachedAssets, limit: 3) == .alreadyMarked,
          "悬浮快照独立保存并去重，重复不占新增名额")
    if let mark = try reopened.marks().first(where: { $0.fingerprint == detached.fingerprint }),
       let thumbnail = mark.thumbPath {
        let permissions = try FileManager.default.attributesOfItem(atPath: thumbnail)[.posixPermissions] as? Int
        let bitmap = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: thumbnail)))
        check(try reopened.assets(for: mark.id).first?.1 == detachedAssets.first?.1,
              "与历史解耦的悬浮标记保留完整资产")
        check(permissions == 0o600 && bitmap?.pixelsWide == 512 && bitmap?.pixelsHigh == 256,
              "悬浮标记重建 512 像素缩略图并以 0600 保存")
    } else { check(false, "悬浮标记和重建的缩略图可读取") }

}
