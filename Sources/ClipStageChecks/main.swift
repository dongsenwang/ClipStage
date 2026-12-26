import ClipStageStore
import ClipStageKit
import Foundation
import ClipStageCore

// 无 XCTest 环境（仅 CommandLineTools）下的自校验入口：断言失败即非零退出。
var failures = 0
func check(_ ok: Bool, _ name: String) {
    if ok { print("PASS  \(name)") } else { failures += 1; print("FAIL  \(name)") }
}

check(ColorValue.parse("#ABC") == ColorValue.parse("#aabbcc") && ColorValue.parse("#ABC")?.red == 170, "HEX 三位展开")
check(ColorValue.parse("#ff008080")?.alpha == 128.0 / 255, "HEX 透明度")
check(ColorValue.parse("rgb(0, 12, 255)")?.blue == 255, "RGB 分量")
check(ColorValue.parse("rgba(12,34,56,.25)")?.alpha == 0.25, "RGBA 小数透明度")
check(["123456", "202612160001", "ffffff", "#ab", "#12345g", "rgb(256,0,0)", "rgba(1,2,3,2)",
       "rgb(1,2,3) unrelated", "rgb(1,,3)", "#1234"].allSatisfy { ColorValue.parse($0) == nil }, "排除订单号及无效色值")
check(LinkTitle.short("https://example.org/a/Hello%20World/?key=test#x") == "example.org / Hello World", "离线标题仅显示主机和末段")
check(LinkTitle.short("https://example.org/") == "example.org", "根链接显示主机")
check(["file:///a", "http://", "order 123", "https://a.test/ x"].allSatisfy { LinkTitle.short($0) == nil }, "排除无效链接")
do {
    check(try SmartTextAction.trim.apply(to: " \n Keep  spaces \t") == "Keep  spaces", "智能动作只去除首尾空白")
    check(try SmartTextAction.uppercase.apply(to: "abc Déjà") == "ABC DÉJÀ", "智能动作 Unicode 大写")
    check(try SmartTextAction.lowercase.apply(to: "ABC DÉJÀ") == "abc déjà", "智能动作 Unicode 小写")
    let source = #"{"key":[1,{"quoted":"\n"}],"number":9007199254740993,"empty":[]}"#
    let pretty = try SmartTextAction.formatJSON.apply(to: source)
    check(pretty.contains("\n  \"key\": [") && pretty.contains("9007199254740993") &&
          pretty.contains(#""quoted": "\n""#) && pretty.contains(#""empty": []"#), "JSON 缩进保留数值、转义与空数组")
    check(try SmartTextAction.formatJSON.apply(to: "[1,2]") == "[\n  1,\n  2\n]", "JSON 根数组格式化")
    let repeated = #"{"x":"},\"[,\\","x":"\u7231","z":[{},[]]}"#
    let formatted = try SmartTextAction.formatJSON.apply(to: repeated)
    let secondPass = try SmartTextAction.formatJSON.apply(to: formatted)
    check(formatted.contains(#""x": "},\"[,\\","#) && formatted.contains(#""x": "\u7231""#)
          && secondPass == formatted, "JSON 重复键、转义和空容器二次格式化不变")
    for invalid in ["{", "true", "[1,]", #"{"key":1,}"#, "[1e500,]", "[01e500]", "[1e+]", "[1e500 2]",
                    #"{"n":1e500,"s":"\q"}"#] {
        do {
            _ = try SmartTextAction.formatJSON.apply(to: invalid)
            check(false, "非法 JSON 应被拒绝")
        } catch SmartTextAction.Failure.invalidJSONContainer {
            check(true, "拒绝非法 JSON 或根标量")
        }
    }
    do {
        let number = try SmartTextAction.formatJSON.apply(to: #"[-1.23e+500,{"n":1E999,"s":"1e500"}]"#)
        check(number == "[\n  -1.23e+500,\n  {\n    \"n\": 1E999,\n    \"s\": \"1e500\"\n  }\n]",
              "JSON 数字超出浮点范围仍保留原始写法")
    } catch { check(false, "JSON 数字超出浮点范围仍保留原始写法") }
    // About 205 KiB compact, over 50 MiB when indented.
    let expanded = String(repeating: "[", count: 256) + String(repeating: "0,", count: 104_000)
        + "0" + String(repeating: "]", count: 256)
    do {
        _ = try SmartTextAction.formatJSON.apply(to: expanded)
        check(false, "拒绝缩进膨胀过大的 JSON")
    } catch SmartTextAction.Failure.formattedJSONTooLarge { check(true, "拒绝缩进膨胀过大的 JSON") }
} catch { check(false, "智能动作异常 \(error)") }

let enabled: Set<String> = ["public.utf8-plain-text", "public.png", "public.file-url", "public.rtf"]
check(ClipClassifier.classify([.init(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], plainText: "s")], enabled: enabled) == .ignore(reason: "concealed"), "ConcealedType 拒绝")
check(ClipClassifier.classify([.init(types: ["public.utf8-plain-text"], plainText: "  \n ")], enabled: enabled) == .ignore(reason: "no-enabled-type"), "空白文本拒绝")
do {
    let d = ClipClassifier.classify([.init(types: ["public.utf8-plain-text", "dyn.abc"], plainText: "hello"), .init(types: ["public.rtf", "com.microsoft.ole.source.0"])], enabled: enabled)
    if case let .accept(t) = d {
        check(t.contains("public.utf8-plain-text") && t.contains("public.rtf") && !t.contains("dyn.abc") && !t.contains("com.microsoft.ole.source.0"), "多 item 合并 + 噪声类型剔除")
    } else { check(false, "多 item 合并（应 accept）") }
}
check(ClipClassifier.classify([.init(types: ["public.utf8-plain-text"], plainText: "x")], enabled: enabled, ignoredApps: ["com.1password.1password"], sourceBundleID: "com.1password.1password") == .ignore(reason: "ignored-app"), "忽略 App 生效")
check(Fingerprint.digest(types: ["public.rtf","public.utf8-plain-text"], payload: Data("a".utf8)) == "8cb887598a38dd8eef2878862c3106a9dbbf373fe9f89d64c881036548fa4335", "SHA-256 跨进程基准向量")
check(Fingerprint.digest(types: ["public.rtf","public.utf8-plain-text"], payload: Data("a".utf8)) == Fingerprint.digest(types: ["public.utf8-plain-text","public.rtf"], payload: Data("a".utf8)), "指纹与类型顺序无关")

// 固定跨进程测试向量，避免退回 Swift 随机种子的 Hasher。
let payload = Data("abc".utf8)
let expected = "265360000a94c002389516ff31c0aa24334cab88058bdb6888a38e87c2e60617"
check(Fingerprint.digest(types: ["b", "a"], payload: payload) == expected, "SHA256 固定向量")
check(Fingerprint.digest(types: ["a", "b"], payload: payload) == expected, "落库指纹与类型顺序无关")
check(Fingerprint.digest(types: ["a", "b"], payload: Data("abd".utf8)) != expected, "内容变化产生新指纹")

// 对真实 SQLite 文件执行破坏性用例，任何情况下都不打开正式库。
let unordered = [("b", Data("yz".utf8)), ("a", Data("x".utf8))]
let vector = "626e189c8539bb8ad76a608cfc82bc686048e4117faa8d1e140040206905fa20"
check(Fingerprint.digest(assets: unordered) == vector && Fingerprint.digest(assets: unordered.reversed()) == vector, "乱序多资产固定指纹")
var checkpoints = 0
do {
    _ = try Fingerprint.digest(assets: [("png", Data(count: 3 << 20))]) {
        checkpoints += 1
        if checkpoints == 3 { throw CancellationError() }
    }
    check(false, "指纹应中途取消")
} catch { check(error is CancellationError && checkpoints == 3, "大图指纹分块取消") }
let plain = "public.utf8-plain-text"
check(ClipClassifier.classify([.init(types: [plain], plainText: "test")], enabled: [plain], ignoreRegexps: ["[", "^test$"]) == .ignore(reason: "regexp"), "非法正则不阻断后续规则")
check(ClipClassifier.classify([.init(types: ["public.png"])], enabled: ["public.png"], ignoreRegexps: [".*"]) == .accept(types: ["public.png"]), "无文本时不匹配正则")
do {
    let mixed = ClipClassifier.ItemShape(types: [plain, "public.png"], plainText: " \n\t")
    check(ClipClassifier.classify([mixed], enabled: enabled) == .accept(types: ["public.png"]),
          "同项空白文本只剔除文本格式，保留图片")
    check(ClipClassifier.classify([.init(types: [plain, "public.rtf"], plainText: " \n")], enabled: [plain])
          == .ignore(reason: "no-enabled-type"), "未启用的 RTF 不能让空白文本通过")
    let pairs: [ClipClassifier.ItemShape] = [.init(types: [plain], plainText: "public"),
                                            .init(types: [plain], plainText: "secret")]
    check(ClipClassifier.classify(pairs, enabled: [plain], ignoreRegexps: ["[", "^secret$"]) == .ignore(reason: "regexp"),
          "非法规则之后的完整匹配仍能拒绝末项")
    check(ClipClassifier.classify(pairs, enabled: [plain], ignoreRegexps: ["^public\\nsecret$"]) == .ignore(reason: "regexp"),
          "保留跨项换行拼接的忽略规则")
}

func checkDatabase() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer {
        do { try FileManager.default.removeItem(at: folder) }
        catch { check(false, "临时库清理失败：\(error)") }
    }
    let store = try Store(databaseURL: folder.appendingPathComponent("test.sqlite"))
    func insert(_ i: Int) throws -> ClipRow {
        let text = "item-\(i)"
        let data = Data(repeating: UInt8(i), count: 32768)
        return try ClipPayload(kind: "image", text: text, assets: [("public.png", data)]).save(store, source: nil)
    }
    let rows = try (0..<25).map(insert)
    let duplicate = try insert(3)
    check(duplicate.id == rows[3].id && duplicate.copyCount == 2, "真实库指纹去重")
    let clock = Date()
    try store.applyRetention(now: clock)
    func counts(_ active: Int, _ records: Int) throws -> Bool {
        try store.activeClips(limit: 100).count == active && store.recordClips().count == records
    }
    check(try counts(20, 5), "真实库活跃 20 / 记录 5")
    let snapshot = try store.snapshot(limit: 100)
    check(snapshot.active == (try store.activeClips(limit: 100)) && snapshot.recordCount == 5
        && snapshot.active.first?.id == duplicate.id, "快照同时读取最近复制排序、活跃项与记录数")
    try store.setPinned(duplicate.id, true)
    let pinned = try store.snapshot(limit: 0)
    check(pinned.active.map(\.id) == [duplicate.id] && pinned.recordCount == snapshot.recordCount,
          "快照限额为零时仍返回置顶项与记录数")
    try store.setPinned(duplicate.id, false)
    try store.demoteToRecord(duplicate.id)
    check(try counts(19, 6), "下放到记录层")
    guard let record = try store.recordClips().first(where: { $0.id == duplicate.id }),
          try store.promoteFromRecord(record) else { return check(false, "按记录快照放出") }
    check(try counts(20, 5), "从记录层放出")
    let victim = try store.recordClips()[0].id
    try store.thumbnail(Data([1]), id: victim)
    try store.thumbnail(Data([2]), id: duplicate.id)
    let keep = store.thumbs.appendingPathComponent(duplicate.id + ".png")
    let before = try store.databaseSizeBytes()
    try store.clearRecords()
    check(!FileManager.default.fileExists(atPath: store.thumbs.appendingPathComponent(victim + ".png").path)
        && FileManager.default.fileExists(atPath: keep.path), "清记录只移除孤儿缩略图")
    check(try counts(20, 0) && store.databaseSizeBytes() < before, "清空记录并回收数据库空间")
    try store.setPinned(duplicate.id, true)
    try store.demoteToRecord(duplicate.id)
    check(try store.recordClips().first?.id == duplicate.id, "手动删除置顶项后可见")
    guard let stamp = try store.recordClips().first?.deletedAt else { return check(false, "缺少下放时间") }
    try store.clearActive()
    check(try store.recordClips().first { $0.id == duplicate.id }?.deletedAt == stamp, "清空活跃区不重置旧记录时间")
    let cutoff = Date(timeIntervalSince1970: stamp + 3 * 86400)
    try store.applyRetention(now: cutoff)
    check(try !store.assets(for: duplicate.id).isEmpty, "恰满三天仍保留")
    try store.applyRetention(now: cutoff.addingTimeInterval(1))
    check(try store.assets(for: duplicate.id).isEmpty && !store.recordClips().contains { $0.id == duplicate.id }, "超期一秒删除记录和资产")
    try store.applyRetention(now: cutoff.addingTimeInterval(86400))
    check(try counts(0, 0), "第四天清理全部过期记录")
    let fresh = try insert(30)
    try store.thumbnail(Data([3]), id: fresh.id)
    try store.reset()
    check(try FileManager.default.contentsOfDirectory(atPath: store.thumbs.path).isEmpty, "全清同步移除缩略图")
}
do { try checkMarks() } catch { check(false, "标记测试异常：\(error)") }
do { try checkStorageGuard() } catch { check(false, "存储守卫测试异常：\(error)") }
do { try checkContentDedup() } catch { check(false, "内容去重测试异常：\(error)") }
do { try checkDatabase() } catch { check(false, "数据库自检异常：\(error)") }

do { try await integration() } catch { check(false,"集成测试异常：\(error)") }
do {try await checkScroll()} catch {check(false,"滚动截图测试失败 \(error)")}
print(failures == 0 ? "\nALL CHECKS PASSED" : "\n\(failures) CHECK(S) FAILED")
exit(failures == 0 ? 0 : 1)
