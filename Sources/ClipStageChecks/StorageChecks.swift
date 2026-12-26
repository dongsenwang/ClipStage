import Foundation
import ClipStageCore
import ClipStageKit
import ClipStageStore
import GRDB

func checkStorageGuard() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try checkStaleRecords(in: folder)
    let url = folder.appendingPathComponent("guard.sqlite")
    let store = try Store(databaseURL: url)
    func add(_ i: Int, bytes: Int = 32) throws -> ClipRow {
        let data = Data(repeating: UInt8(i), count: bytes)
        return try ClipPayload(kind: "test", text: nil, assets: [("fixture", data)]).save(store, source: nil)
    }
    let pin = try add(0)
    try store.setPinned(pin.id, true)
    var rows = [ClipRow]()
    for i in 1...42 {
        let row = try add(i)
        rows.append(row)
        if i == 1 { try store.thumbnail(Data([1]), id: row.id) }
        try store.applyRetention(activeCount: 1)
        if i >= 40 {
            check(try store.recordCount() == min(i - 1, 40), "记录层输入 \(i - 1) 条边界")
        }
    }
    let first = rows[0].id
    check(try store.assets(for: first).isEmpty &&
          !FileManager.default.fileExists(atPath: store.thumbs.appendingPathComponent(first+".png").path),
          "最旧记录资产及缩略图一并清理")
    let active = try store.activeClips(limit: 100)
    check(active.first?.id == pin.id && active.first?.pinned == true && active.first?.deletedAt == nil,
          "淘汰保护最早置顶条目")
    let records = try store.recordClips()
    check(active.map(\.id) == [pin.id, rows[41].id]
          && Set(records.map(\.id)) == Set(rows[1...40].map(\.id)),
          "保留策略保护置顶和最新活跃项，记录超额时淘汰最旧条目")
    store.limits.recordCount = 2
    try store.applyRetention(activeCount: 1)
    check(try store.recordCount() == 2, "可配置记录上限")
    try store.reset()
    store.limits.assetBytes = 10
    store.limits.entryBytes = 15
    do { _ = try add(1, bytes: 11); check(false, "单资产应拒收") }
    catch StorageRejection.asset { check(true, "单资产超限拒收") }
    do {
        _ = try ClipPayload(kind: "test", text: nil, assets: [("a", Data(count: 10)),("b",Data(count: 6))]).save(store,source:nil)
        check(false, "单条应拒收")
    } catch StorageRejection.entry { check(true, "多资产总量超限拒收") }
    check(try store.activeClips(limit: 10).isEmpty, "拒收不产生残行")
    store.limits.enabled = false
    _ = try add(1, bytes: 16)
    check(try store.activeClips(limit: 10).count == 1, "关闭守卫允许超过自定义阈值")
    try store.reset()
    let protected = try add(2, bytes: 65536)
    try store.setPinned(protected.id, true)
    let old = try add(3, bytes: 65536)
    try store.demoteToRecord(old.id)
    let newer = try add(4, bytes: 65536)
    try store.demoteToRecord(newer.id)
    store.limits = StorageLimits()
    let mib = StorageLimits.mib
    check(store.limits.hardBytes == 500*mib && store.limits.warning(at: 200*mib)
        && !store.limits.warning(at: 200*mib - 1), "默认软硬限和提醒边界")
    let used = try store.usedBytes()
    store.limits.softBytes = used
    store.limits.hardBytes = used + 8192
    check(store.limits.warning(at: used), "注入小阈值触发软提醒")
    _ = try add(5, bytes: 49152)
    check(try store.assets(for:old.id).isEmpty && !store.assets(for:newer.id).isEmpty
          && store.usedBytes() <= store.limits.hardBytes, "硬限只淘汰必要的最旧记录")
    do { _ = try add(6, bytes: 262144); check(false, "无法腾挪应拒收") }
    catch StorageRejection.database {
        check(try !store.assets(for:newer.id).isEmpty && store.activeClips(limit:10).first?.id == protected.id,
              "硬限拒收事务回滚并保护置顶")
    }
    let inspect = try DatabaseQueue(path: url.path)
    check(try inspect.read { db in try Int.fetchOne(db,sql:"SELECT COUNT(*) FROM asset WHERE clipId NOT IN (SELECT id FROM clip)") == 0 },
          "容量淘汰无孤立资产")
}

private func checkStaleRecords(in folder: URL) throws {
    let url = folder.appendingPathComponent("stale.sqlite")
    let store = try Store(databaseURL: url)
    let writer = try Store(databaseURL: url)
    let plain = ClipPayload(kind: "text", text: "same", assets: [("public.utf8-plain-text", Data("same".utf8))])
    let html = ClipPayload(kind: "html", text: "same", assets: [("public.html", Data("<b>same</b>".utf8))])
    let other = ClipPayload(kind: "text", text: "other", assets: [("public.utf8-plain-text", Data("other".utf8))])
    func displayedRecord(_ id: String) throws -> ClipRow {
        guard let row = try store.recordClips().first(where: { $0.id == id }) else { throw CocoaError(.fileReadUnknown) }
        return row
    }

    // Keep the sheet's old selection while a second connection processes a copy.
    let original = try plain.save(store, source: nil)
    try store.demoteToRecord(original.id)
    let displayed = try displayedRecord(original.id)
    let refreshed = try html.save(writer, source: nil)
    try writer.setPinned(refreshed.id, true)
    let deleted = try store.deleteRecord(displayed)
    check(try !deleted && refreshed.id == displayed.id && store.activeClips(limit: 1).first?.pinned == true
          && store.assets(for: refreshed.id).first?.1 == html.assets[0].1,
          "记录面板旧选区不能彻底删除已跨格式复活并置顶的内容")

    try store.reset()
    let first = try plain.save(store, source: nil)
    let second = try other.save(store, source: nil)
    try store.setPinned(first.id, true)
    let batch = try store.demoteToRecord([first.id, second.id])
    let stale = try displayedRecord(first.id)
    _ = try plain.save(writer, source: nil)
    try writer.clearActive()
    let newRecord = try displayedRecord(first.id)
    let restored = try store.restoreFromRecord(batch)
    check(try restored == [second.id] && store.recordClips() == [newRecord]
          && store.activeClips(limit: 2).map(\.id) == [second.id],
          "批量撤销只恢复同一次移除，不把上次置顶状态带入新记录")
    check(try !store.promoteFromRecord(stale) && store.recordClips() == [newRecord], "过期放出不能恢复重新下放的同 ID 内容")

    check(try !store.deleteRecord(stale) && store.recordClips() == [newRecord],
          "旧记录不能删除重新下放的同 ID 内容")
    try store.thumbnail(Data([1]), id: first.id)
    let thumb = store.thumbs.appendingPathComponent(first.id + ".png")
    check(try store.deleteRecord(newRecord) && store.assets(for: first.id).isEmpty
          && !FileManager.default.fileExists(atPath: thumb.path) && !store.deleteRecord(newRecord),
          "当前记录可彻底删除，资产、缩略图同步回收，重复删除无效")

    try store.reset()
    let old = try plain.save(store, source: nil)
    try store.demoteToRecord(old.id)
    let previous = try displayedRecord(old.id)
    guard try writer.promoteFromRecord(previous) else { throw CocoaError(.fileReadUnknown) }
    try writer.demoteToRecord(old.id)
    let shown = try store.recordClips()
    check(try shown.first?.copyCount == previous.copyCount && shown.first?.fingerprint == previous.fingerprint
          && !store.clearRecords(ifUnchanged: [previous]) && store.recordClips() == shown,
          "放出后再移除，即使数量、内容和复制次数不变也拒绝过期的清空确认")
    let later = try other.save(writer, source: nil)
    try writer.demoteToRecord(later.id)
    let cleared = try store.clearRecords(ifUnchanged: shown)
    check(try !cleared && store.recordCount() == 2 && store.assets(for: later.id).count == 1 && shown.count == 1,
          "确认清空期间记录列表发生变化时不删除未展示的数据")
    let current = try store.recordClips()
    check(try store.clearRecords(ifUnchanged: current) && store.recordCount() == 0
          && store.assets(for: old.id).isEmpty && store.assets(for: later.id).isEmpty,
          "刷新后确认清空可删除当前记录及资产")

    // Force removeOrphans() to fail after the database transaction commits.
    let blocked = folder.appendingPathComponent("blocked")
    try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
    let cleanup = try Store(databaseURL: blocked.appendingPathComponent("cleanup.sqlite"))
    let item = try plain.save(cleanup, source: nil)
    try cleanup.demoteToRecord(item.id)
    try Data([1]).write(to: blocked.appendingPathComponent("thumbs"))
    var committed = false
    do {
        try cleanup.clearRecords(ifUnchanged: cleanup.recordClips())
    } catch is Store.RecordCleanupFailure { committed = true }
      catch { committed = false }
    check(try committed && cleanup.recordCount() == 0 && cleanup.assets(for: item.id).isEmpty,
          "清空后回收空间失败可与删除失败区分，已提交的删除仍然有效")
}
