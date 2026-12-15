import Foundation
import ClipStageCore
import ClipStageKit
import ClipStageStore
import GRDB

func checkStorageGuard() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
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
    let candidates = ([pin] + rows).enumerated().map { index, row in
        RetentionPolicy.Candidate(id: UUID(uuidString: row.id)!, createdAt: Date(timeIntervalSince1970: row.createdAt),
            pinned: index == 0, lastCopiedAt: Date(timeIntervalSince1970: row.lastCopiedAt), sequence: Int64(index))
    }
    let reference = RetentionPolicy(activeCount: 1).decide(candidates)
    let records = try store.recordClips()
    check(Set(active.map(\.id)) == Set(reference.tier.filter { $0.value == .active }.map { $0.key.uuidString })
          && Set(records.map(\.id)) == Set(reference.tier.filter { $0.value == .record }.map { $0.key.uuidString }),
          "SQL 与领域基准对拍活跃、置顶及记录淘汰")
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
