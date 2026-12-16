// Isolated pasteboard round trips, scaled crop coordinates and real SQLite stress tests.
import AppKit
import Carbon
import ClipStageCore
import ClipStageKit
import ClipStageStore

@MainActor func integration() async throws {
  check(
    HistoryScope.links.matches(
      kind: "text", title: "HTTPS://EXAMPLE.ORG", text: nil, query: "example"),
    "链接过滤忽略大小写")
  check(
    !HistoryScope.image.matches(kind: "text", title: "picture", text: nil, query: ""), "图片筛选排除文字")
  #if !STORE_BUILD
    for (name, expected) in [("US", 9), ("Dvorak", 47), ("Colemak", 9), ("French", 9)] {
      let query =
        [kTISPropertyInputSourceID as String: "com.apple.keylayout." + name] as CFDictionary
      if let sources = TISCreateInputSourceList(query, true)?.takeRetainedValue()
        as? [TISInputSource], let layout = sources.first
      {
        let key = Paster.pasteKey(for: layout)
        check(key == UInt16(expected), "键盘布局 " + name + " ⌘V " + String(describing: key))
      } else {
        print("SKIP unavailable keyboard layout " + name)
      }
    }
  #endif
  let domain = UUID().uuidString
  let other = UUID().uuidString
  guard let prefs = UserDefaults(suiteName: domain), let control = UserDefaults(suiteName: other)
  else { throw CocoaError(.fileReadUnknown) }
  defer {
    prefs.removePersistentDomain(forName: domain)
    control.removePersistentDomain(forName: other)
  }
  prefs.set(true, forKey: "resetProbe")
  control.set(true, forKey: "resetProbe")
  PreferenceDomain(prefs, name: domain).reset()
  check(!prefs.bool(forKey: "resetProbe") && control.bool(forKey: "resetProbe"), "仅重置指定偏好域")
  let board = NSPasteboard.withUniqueName()
  do {
    let one = [("public.utf8-plain-text", Data("一".utf8))]
    let link = [("public.utf8-plain-text", Data("https://example.org".utf8))]
    let merged = try PasteboardWriter.batch([link, one])
    check(merged.count == 1 && PasteboardWriter.write(merged[0], to: board)
      && board.string(forType: .string) == "https://example.org\n一"
      && board.types?.contains(PasteboardPoller.marker) == true, "批量文本链接按列表顺序合并并标记")
    let urls = ["file:///b", "file:///a", "file:///c"]
    let fileBatch = try PasteboardWriter.batch([[("1:public.file-url", Data(urls[1].utf8)),
      ("public.file-url", Data(urls[0].utf8))], [("public.file-url", Data(urls[2].utf8))]])
    check(fileBatch.count == 1 && PasteboardWriter.write(fileBatch[0], to: board)
      && board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) } == urls, "批量文件重新编号并保序")
    let attachmentText = ("public.utf8-plain-text", Data("File description".utf8))
    let annotatedFile = [("public.file-url", Data(urls[0].utf8)), attachmentText]
    let annotatedFiles = try PasteboardWriter.batch([annotatedFile,
      [("public.file-url", Data(urls[1].utf8)), attachmentText]])
    let annotatedMedia = try PasteboardWriter.batch([annotatedFile, [("public.png", Data([1, 2]))]])
    check(annotatedFiles.count == 1 && PasteboardWriter.write(annotatedFiles[0], to: board)
      && board.pasteboardItems?.map({ $0.string(forType: .fileURL) }) == Array(urls.prefix(2))
      && annotatedMedia.count == 1 && PasteboardWriter.write(annotatedMedia[0], to: board)
      && board.pasteboardItems?.count == 2
      && board.pasteboardItems?.last?.string(forType: .fileURL)?.hasSuffix(".png") == true,
      "附带文本的文件与文件或图片均合并成单次文件批次")
    let image = [("public.png", Data([1,2]))]
    let rtf = ("public.rtf", Data(#"{\rtf1\ansi hello}"#.utf8))
    let stripped = PasteboardWriter.plainText([[rtf], one + [rtf]]) ?? []
    check(PasteboardWriter.write(stripped, to: board) && board.string(forType: .string) == "hello\n一"
      && board.types?.contains(.rtf) == false && board.types?.contains(PasteboardPoller.marker) == true,
      "纯文本多选去格式并附来源标记")
    check(PasteboardWriter.plainText([one, image]) == nil, "无文字时不部分覆盖剪贴板")
    let multi = try PasteboardWriter.batch([image, image])
    check(multi.count == 1 && PasteboardWriter.write(multi[0], to: board), "多图一次写入")
    let exported = board.pasteboardItems?.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) } ?? []
    check(exported.count == 2 && Set(exported).count == 2, "重复图片导出路径独立")
    check(try exported.allSatisfy { try Data(contentsOf: $0) == image[0].1 }, "临时 PNG 字节完整")
    func permissions(_ url: URL) throws -> Int? {
      try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }
    check(try exported.count == 2 && exported.allSatisfy {
      try permissions($0) == 0o600 && permissions($0.deletingLastPathComponent()) == 0o700
    }, "私有目录与导出文件权限")
    let mixedMedia = try PasteboardWriter.batch([[("public.file-url", Data(urls[0].utf8))], image,
      [("public.file-url", Data(urls[1].utf8))]])
    check(mixedMedia.count == 1 && PasteboardWriter.write(mixedMedia[0], to: board), "图片文件一次写入")
    let ordered = board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) } ?? []
    check(ordered.count == 3 && ordered.first == urls[0] && ordered.last == urls[1] &&
      URL(string: ordered[1])?.pathExtension == "png", "混合文件按选区顺序")
    check(try PasteboardWriter.batch([image]).first?.first?.0 == "public.png", "单图保留 PNG")
    let steps = try PasteboardWriter.batch([image, one, image])
    check(steps.count == 3 && steps[1].first?.1 == one.first?.1 && steps.allSatisfy {
      PasteboardWriter.write($0, to: board) && board.types?.contains(PasteboardPoller.marker) == true
    }, "批量混合逐项标记")
    check(PasteboardWriter.write(PasteboardWriter.combined(steps), to: board)
      && board.pasteboardItems?.count == 3, "批量复制保留混合项")
  }
  check(PasteboardWriter.copyRecognitionResult("OCR 译文", to: board)
    && board.string(forType: .string) == "OCR 译文"
    && board.types?.contains(PasteboardPoller.marker) == true, "识别与翻译复制到指定板")
  board.clearContents()
  defer { board.releaseGlobally() }
  var denied = true
  let poller = PasteboardPoller(board, defaults: prefs, denied: { denied })
  poller.start()
  check(poller.accessDenied && !poller.polling, "拒绝剪贴板访问时停表")
  denied = false
  poller.restart()
  check(!poller.accessDenied && poller.polling, "恢复授权后复检重启")
  denied = true
  poller.poll(source: nil)
  check(!poller.polling, "剪贴板未变化时撤权仍停表")
  denied = false
  prefs.set(0.25, forKey: "pollInterval")
  poller.start()
  check(poller.idleInterval == 0.25, "采集间隔读取隔离的设置")
  prefs.set(2.0, forKey: "pollInterval")
  poller.restart()
  check(poller.idleInterval == 1, "采集间隔上限")
  poller.stop()
  var results: [ClipPayload] = []
  poller.onCopy = { item, _ in results.append(item) }
  func publish(_ objects: [NSPasteboardItem], source: String = "test") {
    board.clearContents()
    check(board.writeObjects(objects), "独立剪贴板写入")
    poller.poll(source: source)
  }
  func item(_ value: String, _ type: NSPasteboard.PasteboardType = .string) -> NSPasteboardItem {
    let o = NSPasteboardItem()
    o.setString(value, forType: type)
    return o
  }
  for marker in [
    "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
    "org.nspasteboard.AutoGeneratedType",
    "com.agilebits.onepassword",
  ] {
    publish([item("private"), item("", .init(marker))])
    check(results.isEmpty, "整板拒绝 " + marker)
  }
  poller.patterns = ["^secret"]
  poller.ignored = ["ignored"]
  publish([item("secret")])
  publish([item("   ")])
  publish([item("private")], source: "ignored")
  poller.ignoreNextEvent()
  publish([item("skip")])
  check(results.isEmpty, "忽略正则、空白、应用、单次跳过")
  poller.pausedByUser = true
  publish([item("do not record")])
  poller.pausedByUser = false
  poller.start()
  poller.poll(source: "test")
  poller.stop()
  check(results.isEmpty, "暂停采集并恢复时不补录")
  for marker in [
    PasteboardPoller.marker, NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
  ] {
    poller.ignoreNextEvent()
    publish([item("marked"), item("", marker)])
    publish([item("next generation")])
    check(results.count == 1 && results.first?.text == "next generation", "标记写入消耗单次跳过")
    results.removeAll()
  }
  let mixed = item("file:///sample/report.pdf", .fileURL)
  mixed.setString("report.pdf", forType: .string)
  mixed.setData(Data([1, 2, 3]), forType: .tiff)
  publish([mixed])
  check(
    results.last?.kind == "files" && results.last?.text == "/sample/report.pdf"
      && results.last?.assets.count == 1, "Finder 文件优先于同项名称和 TIFF 图标")
  results.removeAll()
  let word = item("visible")
  word.setString("bookmark", forType: .init("com.microsoft.link.source"))
  word.setString("rich", forType: .rtf)
  publish([word])
  check(results.last?.kind == "text" && results.last?.assets.count == 1, "Word 链接仅回写纯文本")
  publish([item("a"), item("b")])
  check(results.last?.text == "a\nb", "多条文本合并")
  let urls = (1...3).map { "file:///sample/\($0).txt" }
  publish(urls.map { item($0, .fileURL) })
  guard let files = results.last else { return check(false, "无文件") }
  check(files.kind == "files" && files.assets.count == 3, "三个文件合为一条")
  for _ in 0..<5 {
    check(PasteboardWriter.write(files.assets, to: board), "回写文件")
    poller.poll(source: "test")
    check(
      board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) } == urls
        && results.count == 3,
      "顺序不变，连续回写无回环")
  }
  guard
    let canvas = CGContext(
      data: nil, width: 500, height: 340, bitsPerComponent: 8, bytesPerRow: 500,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
  else { throw CocoaError(.fileReadUnknown) }
  let frame = CGRect(x: -500, y: 120, width: 500, height: 340)
  let point = CGPoint(x: -260, y: 240)
  let card = CGRect(x: 120, y: 40, width: 300, height: 200)
  canvas.setFillColor(gray: 1, alpha: 1)
  canvas.fill(CGRect(origin: .zero, size: frame.size))
  if let image = canvas.makeImage() {
    check(RegionDetector(image)?.region(at: point, in: frame) == frame, "无分隔线回退整窗")
  }
  canvas.setFillColor(gray: 0.3, alpha: 1)
  canvas.fill(card)
  guard let image = canvas.makeImage(), let detector = RegionDetector(image) else {
    throw CocoaError(.fileReadUnknown)
  }
  check(
    detector.region(at: point, in: frame) == card.offsetBy(dx: frame.minX, dy: frame.minY),
    "负坐标窗口识别内部区域")
  check(detector.region(at: .zero, in: frame).isEmpty, "窗口外不吸附")
  let small = CGRect(x: 164, y: 102, width: 114, height: 44)
  canvas.setFillColor(gray: 0.78, alpha: 1)
  canvas.fill(small)
  if let nested = canvas.makeImage(), let regions = RegionDetector(nested) {
    for dx in [4, 57, 110] {
      let spot = CGPoint(x: frame.minX + small.minX + CGFloat(dx), y: frame.minY + small.minY + 5)
      check(
        regions.region(at: spot, in: frame) == small.offsetBy(dx: frame.minX, dy: frame.minY),
        "小块靠边定位 \(dx)")
    }
  }
  guard
    let wide = CGContext(
      data: nil, width: 3200, height: 1800, bitsPerComponent: 8, bytesPerRow: 3200,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
  else { throw CocoaError(.fileReadUnknown) }
  wide.setFillColor(gray: 0.95, alpha: 1)
  wide.fill(.init(x: 0, y: 0, width: 3200, height: 1800))
  wide.setFillColor(gray: 0.85, alpha: 1)
  wide.fill(CGRect(x: 731, y: 0, width: 1, height: 1800))
  if let large = wide.makeImage(), let detector = RegionDetector(large) {
    let f = CGRect(x: -1600, y: 25, width: 1600, height: 900)
    let column = detector.region(at: .init(x: -700, y: 200), in: f)
    check(abs(column.minX - (f.minX + 366)) < 0.51, "Retina 单像素浅色分隔线")
  }
  let r = ScreenCapture.pixels(
    .init(x: -90, y: 60, width: 21, height: 15),
    in: .init(x: -100, y: -20, width: 100, height: 100),
    width: 200, height: 200)
  check(r == CGRect(x: 20, y: 10, width: 42, height: 30), "负屏幕原点、2x、上下翻转")
  check(
    ScreenCapture.pixels(
      .init(x: 90, y: 90, width: 20, height: 20), in: .init(x: 0, y: 0, width: 100, height: 100),
      width: 100,
      height: 100) == CGRect(x: 90, y: 0, width: 10, height: 10), "跨屏裁剪边界")
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: dir) }
  let url = dir.appendingPathComponent("db.sqlite")
  let store = try Store(databaseURL: url)
  let saved = try files.save(store, source: nil)
  check(
    try PasteboardWriter.write(store.assets(for: saved.id), to: board)
      && board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) } == urls,
    "SQLite 多文件完整往返")
  try store.reset()
  guard
    let image = CGContext(
      data: nil, width: 1024, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
      .makeImage()
  else { return check(false, "图像构造失败") }
  let picture = try ClipPayload.image(image)
  let imageBytes = picture.assets[0].1
  let legacy = NSPasteboard.PasteboardType("NSFilenamesPboardType")
  let fileChange = board.changeCount
  let nativePaths = ["/sample.pdf", "/sample 2.txt"]
  check(PasteboardWriter.write([
    ("public.file-url", Data("file://localhost/sample.pdf".utf8)),
    ("1:public.file-url", Data("file:///sample%202.txt".utf8)),
  ], to: board)
    && board.pasteboardItems?.map { $0.string(forType: .fileURL) }
       == nativePaths.map { URL(fileURLWithPath: $0).absoluteString }
    && (board.propertyList(forType: legacy) as? [String]) == nativePaths
    && board.types?.contains(PasteboardPoller.marker) == true,
    "原生文件 URL 规范化并保留完整路径列表，无额外标记条目")
  check(board.changeCount == fileChange + 1, "标记文件批次只增加一次 changeCount")
  check(PasteboardWriter.write(picture.assets, to: board)
    && board.data(forType: .png) == imageBytes && board.data(forType: .tiff) != nil
    && board.pasteboardItems?.count == 1
    && Set(board.pasteboardItems?.first?.types ?? []) == [.png, .tiff, PasteboardPoller.marker],
    "单图仅提供 PNG、TIFF 与内部标记")
  guard let secondImage = image.cropping(to: CGRect(x: 0, y: 0, width: 512, height: 128)) else {
    throw CocoaError(.fileReadUnknown)
  }
  let secondPicture = try ClipPayload.image(secondImage)
  let rawFiles = nativePaths.map { ("public.file-url", Data(URL(fileURLWithPath: $0).absoluteString.utf8)) }
  let text = [("public.utf8-plain-text", Data("between".utf8))]
  let withNote = rawFiles.prefix(1) + text
  let automatic = try PasteboardWriter.batch([picture.assets, Array(withNote), text, secondPicture.assets], automatic: true)
  func writesImage(_ assets: PasteboardWriter.Assets, expected: Data) -> Bool {
    PasteboardWriter.write(assets, to: board) && board.data(forType: .png) == expected
      && Set(board.pasteboardItems?.first?.types ?? []) == [.png, .tiff, PasteboardPoller.marker]
  }
  check(automatic.count == 4
    && writesImage(automatic[0], expected: imageBytes)
    && PasteboardWriter.write(automatic[1], to: board) && board.pasteboardItems?.count == 1
    && board.string(forType: .fileURL) == URL(fileURLWithPath: nativePaths[0]).absoluteString
    && PasteboardWriter.write(automatic[2], to: board) && board.string(forType: .string) == "between"
    && writesImage(automatic[3], expected: secondPicture.assets[0].1),
    "自动粘贴按选区顺序发送内存图片、原生文件和文字")
  let autoImages = try PasteboardWriter.batch([secondPicture.assets, picture.assets], automatic: true)
  check(autoImages.count == 2 && writesImage(autoImages[0], expected: secondPicture.assets[0].1)
    && writesImage(autoImages[1], expected: imageBytes), "自动粘贴多图逐条写入 PNG 和 TIFF")
  let allFiles = try PasteboardWriter.batch([Array(withNote), [rawFiles[1]]], automatic: true)
  check(allFiles.count == 1 && PasteboardWriter.write(allFiles[0], to: board)
    && (board.propertyList(forType: legacy) as? [String]) == nativePaths, "自动粘贴纯文件保留原生批次")
  let framed = withUnsafeBytes(of: UInt64(imageBytes.count).bigEndian) { Data($0) } + imageBytes
  check(
    picture.fingerprint == Fingerprint.digest(types: ["public.png"], payload: framed), "流式哈希兼容旧库")
  func waitForCopy(_ count: Int) async throws {
    for _ in 0..<200 {
      if results.count > count { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw CocoaError(.fileReadUnknown)
  }
  let beforePNG = results.count
  publish([itemWithPNG(picture.assets[0].1)])
  check(results.count == beforePNG, "直接 PNG 属性解析异步返回")
  try await waitForCopy(beforePNG)
  check(results.last?.fingerprint == picture.fingerprint, "PNG 采集指纹稳定")
  guard let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation else { throw CocoaError(.fileReadUnknown) }
  let dual = itemWithPNG(imageBytes)
  dual.setData(tiff, forType: .tiff)
  let beforeDual = results.count
  publish([dual])
  try await waitForCopy(beforeDual)
  check(results.last?.assets.count == 1 && results.last?.assets.first?.0 == "public.png", "已有 PNG 时不重复采集 TIFF")
  func tiffItem() -> NSPasteboardItem {
    let value = NSPasteboardItem()
    value.setData(tiff, forType: .tiff)
    return value
  }
  let baseline = results.count
  publish([tiffItem()])
  check(results.count == baseline, "TIFF 转码不阻塞采集返回")
  for _ in 0..<200 where results.count == baseline { try await Task.sleep(for: .milliseconds(10)) }
  check(results.count == baseline + 1 && results.last?.assets.last?.0 == "public.png", "后台归一化 TIFF 为 PNG")
  publish([tiffItem()])
  board.clearContents()
  board.setString("new", forType: .string)
  try await Task.sleep(for: .milliseconds(200))
  check(results.count == baseline + 1, "拒收旧剪贴板代次的后台图片")
  let beforeRich = results.count
  publish([item(#"{\rtf1\ansi example}"#, .rtf)])
  check(results.count == beforeRich, "RTF 解析异步返回")
  try await waitForCopy(beforeRich)
  check(results.last?.kind == "rtf" && results.last?.text == "example", "后台提取 RTF 文本")
  let large = String(repeating: "a", count: 65537)
  let beforeLarge = results.count
  publish([item(large)])
  check(results.count == beforeLarge, "大文本异步返回")
  try await waitForCopy(beforeLarge)
  check(results.last?.text == large, "后台大文本内容完整")
  let beforeStale = results.count
  publish([itemWithPNG(imageBytes)])
  publish([item(#"{\rtf1\ansi stale}"#, .rtf)])
  publish([item("current")])
  try await Task.sleep(for: .milliseconds(200))
  check(results.count == beforeStale + 1 && results.last?.text == "current", "新代次取消旧 PNG 与 RTF")
  let beforeLimit = results.count
  var reads = 0
  poller.readData = { object, type in
    reads += 1
    return object.data(forType: type)
  }
  prefs.set(1, forKey: "assetLimitMiB")
  let fileWithText = item("file:///sample/image.jpg", .fileURL)
  fileWithText.setString(String(repeating: "a", count: StorageLimits.mib + 1), forType: .string)
  publish([fileWithText])
  check(reads == 1 && results.last?.text == "/sample/image.jpg", "有效文件 URL 不读取同项超大文本")
  results.removeLast()
  reads = 0
  let oversize = item(String(repeating: "b", count: StorageLimits.mib + 1))
  oversize.setData(imageBytes, forType: .png)
  publish([oversize])
  check(reads == 1 && results.count == beforeLimit, "单资产超限立即停止后续读取")
  prefs.set(1, forKey: "entryLimitMiB")
  reads = 0
  let chunk = String(repeating: "c", count: 600000)
  publish([item(chunk), item(chunk), item("skip")])
  try await Task.sleep(for: .milliseconds(100))
  check(reads == 2 && results.count == beforeLimit, "整条超限立即中止且不回调")
  prefs.removeObject(forKey: "assetLimitMiB")
  prefs.removeObject(forKey: "entryLimitMiB")
  let imageRow = try picture.save(store, source: nil)
  let thumb = try store.activeClips(limit: 20).first?.thumbPath ?? ""
  check(
    NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: thumb)))?.pixelsWide == 512,
    "缩略图限制为 512 px")
  func mode(_ path: String) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
  }
  check(try mode(store.thumbs.path) == 0o700 && mode(thumb) == 0o600, "缩略图目录及文件权限")
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.thumbs.path)
  try store.thumbnail(Data(contentsOf: URL(fileURLWithPath: thumb)), id: imageRow.id)
  check(try mode(store.thumbs.path) == 0o700 && mode(thumb) == 0o600, "修正既有缩略图目录权限")
  try store.hardDelete(imageRow.id)
  try store.removeOrphans()
  check(!FileManager.default.fileExists(atPath: thumb), "删除图片无残留缩略图")
  func add(_ n: Int) throws -> ClipRow {
    let text = "entry-\(n)"
    return try ClipPayload(
      kind: "text", text: text, assets: [("public.utf8-plain-text", Data(text.utf8))]
    )
    .save(store, source: nil)
  }
  for n in 0..<500 {
    _ = try add(n)
    try store.applyRetention()
  }
  let bytes = try store.databaseSizeBytes()
  check(
    try store.activeClips(limit: 999).count == 20 && store.recordCount() == 40
      && bytes < 30_000_000,
    "500 条文本，20 活跃 + 40 记录，数据库 \(bytes) B")
  let reopened = try Store(databaseURL: url)
  try reopened.applyRetention(now: Date().addingTimeInterval(4 * 86400))
  check(
    try reopened.recordCount() == 0 && reopened.activeClips(limit: 999).count == 20,
    "重开数据库推进四天，保留 20 活跃")
  let pin = try add(501)
  try store.setPinned(pin.id, true)
  for n in 502...541 { _ = try add(n) }
  try store.applyRetention()
  let rows = try store.activeClips(limit: 999)
  check(rows.count == 21 && rows.first?.id == pin.id, "再写 40 条后置顶不占名额")
  try store.applyRetention(activeCount: 5)
  try store.applyRetention(activeCount: 20)
  check(try store.activeClips(limit: 100).count == 6, "普通维护不召回记录")
  try store.applyRetention(activeCount: 20, refill: true)
  check(try store.activeClips(limit: 100) == rows, "扩容按复制时间召回且置顶不占名额")
  try store.demoteToRecord([pin.id, rows[1].id])
  let moved = try store.recordClips().filter { $0.id == pin.id || $0.id == rows[1].id }
  check(moved.count == 2 && moved.allSatisfy { !$0.pinned && $0.deletedAt != nil }
    && moved.first?.deletedAt == moved.last?.deletedAt, "批量移入记录并取消置顶")
  let restored = try store.restoreFromRecord([pin.id, rows[1].id, rows[1].id, "missing"], pinned: [pin.id])
  let afterRestore = try store.activeClips(limit: 100)
  check(restored == [pin.id, rows[1].id]
    && afterRestore.first?.id == pin.id && afterRestore.first?.pinned == true
    && afterRestore.contains { $0.id == rows[1].id && $0.deletedAt == nil && $0.copyCount == rows[1].copyCount },
    "批量撤销恢复活动状态、原置顶与复制计数，跳过重复和不存在的 ID")
  check(try store.restoreFromRecord(restored).isEmpty && store.activeClips(limit: 100) == afterRestore,
    "重复撤销不修改已活动的条目")
  try store.demoteToRecord(restored)
  let revived = try add(501)
  check(
    revived.id == pin.id && revived.copyCount == 2 && revived.deletedAt == nil && !revived.pinned,
    "删除置顶后重新复制复活"
  )
  try store.applyRetention(activeCount: 5)
  try store.applyRetention(activeCount: 20, now: Date().addingTimeInterval(4 * 86400), refill: true)
  check(try store.recordCount() == 0 && store.activeClips(limit: 100).count == 5, "扩容不召回过期记录")
}
func itemWithPNG(_ data: Data) -> NSPasteboardItem {
  let o = NSPasteboardItem()
  o.setData(data, forType: .png)
  return o
}
