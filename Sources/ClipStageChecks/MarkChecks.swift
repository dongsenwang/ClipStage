import AppKit
import ClipStageCore
import ClipStageKit
import ClipStageStore
import Foundation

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
}
