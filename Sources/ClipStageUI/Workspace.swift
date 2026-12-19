// A persistent selection connects the history list to the preview and the two comparison slots.
import AppKit
import ImageIO
import ClipStageKit
import ClipStageStore

enum Ink {
  static let paper = NSColor.textBackgroundColor
  static let rail = NSColor.windowBackgroundColor
  static let accent = NSColor.controlAccentColor
  static let selected = NSColor.controlAccentColor.withAlphaComponent(0.16)
  static let muted = NSColor.secondaryLabelColor
}
@MainActor func caption(_ title: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular)
  -> NSTextField
{
  let field = NSTextField(labelWithString: L(title))
  field.font = .systemFont(ofSize: size, weight: weight)
  field.lineBreakMode = .byTruncatingTail
  field.maximumNumberOfLines = 1
  return field
}
@MainActor func tool(_ name: String, _ label: String, _ run: @escaping () -> Void) -> Button {
  let b = Button("", run)
  b.languageKey = label
  b.image = NSImage(systemSymbolName: name, accessibilityDescription: L(label))
  b.imagePosition = .imageOnly
  b.bezelStyle = .accessoryBarAction
  b.isBordered = false
  b.setToolHint(label)
  b.setAccessibilityIdentifier("tool." + name)
  b.setAccessibilityLabel(L(label))
  b.widthAnchor.constraint(equalToConstant: 28).isActive = true
  b.heightAnchor.constraint(equalToConstant: 28).isActive = true
  b.contentTintColor = .labelColor
  return b
}
final class PreviewText: NSTextView {
  var board: NSPasteboard?
  override func copy(_ sender: Any?) { copySelection() }

  @discardableResult func copySelection() -> Bool {
    guard let board, selectedRange().length > 0 else { return false }
    let value = (string as NSString).substring(with: selectedRange())
    return Self.copy(value, to: board)
  }

  static func copy(_ value: String, to board: NSPasteboard) -> Bool {
    PasteboardWriter.write([("public.utf8-plain-text", Data(value.utf8))], to: board, markSource: false)
  }
}
@MainActor final class Workspace: NSView {
  override var isFlipped: Bool { true }
  unowned let panel: MainPanel
  let title = caption("ClipStage", 16, .semibold)
  let brand = NSImageView()
  let type = caption("", 14, .semibold)
  let info = caption("", 12)
  let count = caption("", 12, .medium)
  let text = PreviewText()
  let scroll = NSScrollView()
  let photo = NSImageView()
  private let imagePreviews: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 12
    cache.totalCostLimit = 24 * 1024 * 1024
    return cache
  }()
  private var imagePreviewTask: Task<Void, Never>?
  private var imagePreviewKey: String?

  private func imageKey(_ row: ClipRow) -> String { row.id + ":" + row.fingerprint }

  func cachedImagePreview(for row: ClipRow) -> NSImage? {
    imagePreviews.object(forKey: imageKey(row) as NSString)
  }

  private func clearImagePreview() {
    imagePreviewTask?.cancel()
    imagePreviewTask = nil
    imagePreviewKey = nil
    photo.image = nil
    photo.isHidden = true
  }

  func releaseImagePreviews() {
    clearImagePreview()
    imagePreviews.removeAllObjects()
  }

  private nonisolated static func decodePreview(
    from load: @escaping @Sendable () -> CGImageSource?
  ) async -> CGImage? {
    let decoder = Task.detached(priority: .userInitiated) { () -> CGImage? in
      guard !Task.isCancelled, let source = load() else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: 2048,
      ] as CFDictionary)
    }
    return await withTaskCancellationHandler {
      await decoder.value
    } onCancel: {
      decoder.cancel()
    }
  }

  private func showImagePreview(_ row: ClipRow) {
    let key = imageKey(row)
    guard key != imagePreviewKey else { return }
    clearImagePreview()
    scroll.isHidden = true
    imagePreviewKey = key
    photo.isHidden = false
    if let cached = cachedImagePreview(for: row) {
      photo.image = cached
      return
    }
    let store = panel.store
    let id = row.id
    let fingerprint = row.fingerprint
    let thumbPath = row.thumbPath
    imagePreviewTask = Task { [weak self] in
      if let thumbPath {
        let thumb = await Self.decodePreview {
          CGImageSourceCreateWithURL(URL(fileURLWithPath: thumbPath) as CFURL, nil)
        }
        guard !Task.isCancelled, self?.imagePreviewKey == key else { return }
        if let thumb { self?.displayPreview(thumb) }
      }
      guard !Task.isCancelled else { return }
      let data = try? await store.previewPNG(id: id, fingerprint: fingerprint)
      guard !Task.isCancelled else { return }
      let bitmap: CGImage?
      if let data {
        bitmap = await Self.decodePreview {
          CGImageSourceCreateWithData(data as CFData, nil)
        }
      } else {
        bitmap = nil
      }
      guard !Task.isCancelled, let self, imagePreviewKey == key else { return }
      if let bitmap {
        let image = displayPreview(bitmap)
        imagePreviews.setObject(image, forKey: key as NSString, cost: bitmap.bytesPerRow * bitmap.height)
      } else if photo.image == nil, let current = panel.current, imageKey(current) == key {
        photo.isHidden = true
        showTextPreview(current)
      }
    }
  }

  @discardableResult private func displayPreview(_ bitmap: CGImage) -> NSImage {
    let image = NSImage(cgImage: bitmap, size: .zero)
    photo.image = image
    panel.mini?.refresh()
    return image
  }
  let files = FilePreview(frame: .zero)
  let hint = caption("", 14, .medium)
  let subhint = caption("", 12)
  let mark = NSImageView()
  lazy var resetFilters = Button("重置筛选") { [weak self] in self?.panel.resetFilters() }
  let destination = caption("", 12)
  lazy var swap = tool("arrow.left.arrow.right", "交换 A 和 B") { [weak self] in self?.exchange() }
  func exchange() {
    guard let a = first, let b = panel.list.selected, a.id != b.id,
      let index = panel.list.rows.firstIndex(where: { $0.id == a.id })
    else { return }
    first = b
    panel.list.select(index)
    update()
  }
  var first: ClipRow?
  lazy var above = tool("macwindow.on.rectangle", "主面板置顶") { [weak self] in
    self?.panel.toggleAbove()
  }
  lazy var mini = tool("pip.enter", "缩略模式") { [weak self] in
    self?.panel.toggleMini()
  }
  lazy var viewer = tool("macwindow.badge.plus", "在新视窗中打开") { [weak self] in
    self?.panel.openViewer()
  }
  lazy var longShot = tool("arrow.up.and.down.square", "滚动长图") { [weak self] in
    self?.panel.longCapture()
  }
  lazy var camera = tool("camera.viewfinder", "区域截图") { [weak self] in self?.panel.capture(false) }
  lazy var windowShot = tool("macwindow", "窗口截图") { [weak self] in self?.panel.capture(true) }
  lazy var prefs = tool("gearshape", "设置") { [weak self] in self?.panel.preferences() }
  lazy var pin = tool("pin", "置顶或取消") { [weak self] in self?.panel.pin() }
  lazy var bookmark = tool("bookmark", "标记或取消标记") { [weak self] in self?.panel.toggleMark() }
  lazy var trash = tool("trash", "删除") { [weak self] in self?.panel.demote() }
  lazy var copy = tool("doc.on.doc", "复制") { [weak self] in self?.panel.copyOnly() }
  lazy var invert = Button("反选") { [weak self] in self?.panel.invertSelection() }
  lazy var removeSelected = Button("删除选定（%d 项）") { [weak self] in self?.panel.demote() }
  lazy var clear = tool("ellipsis.circle", "更多操作") { [weak self] in self?.more() }
  lazy var cancel = tool("xmark.circle.fill", "取消对比") { [weak self] in
    self?.first = nil
    self?.update()
  }
  lazy var compare = Button("选择对比项") { [weak self] in self?.choose() }
  lazy var float = Button("悬浮 ⌥↩") { [weak self] in self?.panel.openStage() }
  lazy var paste = Button("粘贴 ↩") { [weak self] in self?.panel.paste() }
  init(_ owner: MainPanel) {
    panel = owner
    super.init(frame: .zero)
    owner.search.setAccessibilityIdentifier("history.search")
    owner.search.setAccessibilityLabel(L("搜索历史"))
    owner.filters.setAccessibilityIdentifier("history.filters")
    owner.filters.setAccessibilityLabel(L("筛选类型"))
    text.setAccessibilityIdentifier("history.preview")
    compare.toolTip = L("选择对比项") + "  ⌘⇧C"
    brand.image = clipStageAppIcon()
    brand.imageScaling = .scaleProportionallyUpOrDown
    for item in [info, count, subhint, destination] { item.textColor = Ink.muted }
    mark.contentTintColor = Ink.accent
    mark.imageScaling = .scaleProportionallyUpOrDown
    #if STORE_BUILD
      paste.title = L("复制 ↩")
    #endif
    paste.primaryStyle()
    paste.controlSize = .large
    float.controlSize = .large
    compare.controlSize = .large
    owner.search.controlSize = .large
    owner.search.font = .systemFont(ofSize: 15)
    owner.filters.segmentDistribution = .fillEqually
    owner.records.isBordered = false
    owner.records.alignment = .left
    owner.records.cell?.lineBreakMode = .byTruncatingTail
    owner.records.image = NSImage(
      systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
    owner.records.imagePosition = .imageLeading
    owner.records.contentTintColor = Ink.accent
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    text.board = panel.poller.board
    files.board = panel.poller.board
    text.isEditable = false
    text.isSelectable = true
    text.drawsBackground = false
    text.isVerticallyResizable = true
    text.autoresizingMask = [.width]
    text.textContainer?.widthTracksTextView = true
    text.textContainer?.lineFragmentPadding = 0
    text.setAccessibilityLabel(L("预览"))
    scroll.documentView = text
    photo.imageScaling = .scaleProportionallyUpOrDown
    photo.isEnabled = true
    photo.addGestureRecognizer(
      NSClickGestureRecognizer(target: owner, action: #selector(MainPanel.openViewer)))
    photo.toolTip = L("在新视窗中打开")
    viewer.image = NSImage(systemSymbolName: "macwindow.badge.plus", accessibilityDescription: nil)
    viewer.imagePosition = .imageOnly
    viewer.setAccessibilityIdentifier("history.openViewer")
    viewer.setToolHint("在新视窗中打开", shortcut: "⌘O")
    mini.setToolHint("缩略模式", shortcut: "⌘M")
    above.setToolHint("主面板置顶", shortcut: "⇧⌘P")
    prefs.setToolHint("设置", shortcut: "⌘,")
    pin.setToolHint("置顶或取消", shortcut: "⌘P")
    above.setAccessibilityIdentifier("history.keepAbove")
    info.font = .systemFont(ofSize: 11.5)
    count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    count.textColor = .secondaryLabelColor
    let brandGroup = stack([brand, title])
    brandGroup.spacing = 8
    brand.widthAnchor.constraint(equalToConstant: 26).isActive = true
    brand.heightAnchor.constraint(equalToConstant: 26).isActive = true
    let actions = stack([longShot, camera, windowShot, toolbarDivider(), above, mini, prefs])
    actions.spacing = 5
    let top = stack([brandGroup, owner.search, actions])
    top.spacing = 16
    owner.search.setContentHuggingPriority(.defaultLow, for: .horizontal)
    owner.search.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    brandGroup.setContentHuggingPriority(.required, for: .horizontal)
    invert.controlSize = .small
    removeSelected.controlSize = .small
    removeSelected.contentTintColor = .systemRed
    let recordsGroup = stack([owner.records, flexibleGap(), invert, removeSelected, clear])
    recordsGroup.spacing = 4
    railWidth = recordsGroup.widthAnchor.constraint(equalToConstant: divide - 26)
    railWidth?.isActive = true
    owner.records.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    destination.setContentCompressionResistancePriority(.init(100), for: .horizontal)
    destination.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let pasteSlot = NSView()
    pasteSlot.addSubview(paste)
    paste.translatesAutoresizingMaskIntoConstraints = false
    #if STORE_BUILD
      let wideTitle = String(format: L("复制 %d 项 ↩"), 9999)
    #else
      let wideTitle = String(format: L("粘贴 %d 项 ↩"), 9999)
    #endif
    let pasteWidth = ceil((wideTitle as NSString).size(withAttributes: [.font: paste.font ?? NSFont.systemFont(ofSize: 13)]).width) + 22
    NSLayoutConstraint.activate([
      pasteSlot.widthAnchor.constraint(equalToConstant: max(64, pasteWidth)),
      pasteSlot.heightAnchor.constraint(equalToConstant: 28),
      paste.leadingAnchor.constraint(equalTo: pasteSlot.leadingAnchor),
      paste.trailingAnchor.constraint(equalTo: pasteSlot.trailingAnchor),
      paste.centerYAnchor.constraint(equalTo: pasteSlot.centerYAnchor),
    ])
    let bottom = stack([
      recordsGroup, compare, swap, cancel, destination, flexibleGap(), float, pasteSlot,
    ])
    bottom.spacing = 6
    for item in [compare, float, paste] { item.controlSize = .regular }
    for v: NSView in [
      owner.lanes, owner.filters, owner.list, type, info, viewer, pin, bookmark, copy, trash, scroll, photo, files, mark,
      hint, subhint, resetFilters, count, top, bottom,
    ] { addSubview(v) }
    top.translatesAutoresizingMaskIntoConstraints = false
    bottom.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 82),
      top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      top.topAnchor.constraint(equalTo: topAnchor),
      top.heightAnchor.constraint(equalToConstant: 40),
      bottom.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
      bottom.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
      bottom.bottomAnchor.constraint(equalTo: bottomAnchor),
      bottom.heightAnchor.constraint(equalToConstant: 48),
    ])
  }
  private var railWidth: NSLayoutConstraint?
  required init?(coder: NSCoder) { nil }
  private var divide: CGFloat { min(340, max(288, floor(bounds.width * 0.36))) }
  override func draw(_ dirtyRect: NSRect) {
    Ink.paper.setFill()
    bounds.fill()
    Ink.rail.setFill()
    NSRect(x: 0, y: 52, width: divide, height: max(0, bounds.height - 100)).fill()
    NSColor.separatorColor.setFill()
    for y in [CGFloat(52), bounds.height - 48] {
      NSRect(x: 0, y: y, width: bounds.width, height: 0.5).fill()
    }
    NSRect(x: divide, y: 52, width: 0.5, height: max(0, bounds.height - 100)).fill()
    NSRect(x: divide, y: 108, width: max(0, bounds.width - divide), height: 0.5).fill()
  }
  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    let d = divide
    if railWidth?.constant != d - 26 { railWidth?.constant = d - 26 }
    let x = d + 18
    let area = w - x - 18
    func put(_ v: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
      v.frame = NSRect(x: x, y: y, width: max(0, width), height: max(0, height))
    }
    put(panel.filters, 10, 62, d - 20, 26)
    put(panel.lanes, 10, h - 82, d - 20, 25)
    put(panel.list, 4, 96, d - 8, h - 184)
    put(type, x, 60, area - 164, 20)
    put(info, x, 82, area - 164, 17)
    for (i, item) in [viewer, pin, bookmark, copy, trash].enumerated() {
      put(item, w - 176 + CGFloat(i) * 32, 66, 28, 28)
    }
    put(scroll, x, 124, area, h - 216)
    text.frame.size.width = scroll.contentSize.width
    put(photo, x, 120, area, h - 208)
    put(files, x, 120, area, h - 208)
    put(count, x, h - 79, area, 18)
    put(resetFilters, d + (w - d) / 2 - 70, h / 2 + 54, 140, 30)
    put(mark, d + (w - d) / 2 - 24, h / 2 - 64, 48, 48)
    for (index, field) in [hint, subhint].enumerated() {
      field.alignment = .center
      put(field, x, h / 2 + CGFloat(index * 24), area, 22)
    }
    needsDisplay = true
  }
  func more() {
    let menu = NSMenu()
    menu.addItem(withTitle: L("清空历史"), action: #selector(clearHistory), keyEquivalent: "").target =
      self
    menu.popUp(positioning: nil, at: .zero, in: clear)
  }
  @objc func clearHistory() { panel.clear() }
  func startPair(_ row: ClipRow) {
    first = row
    if let i = panel.list.rows.firstIndex(where: { $0.id != row.id }) { panel.list.select(i) }
    update()
  }
  func choose() {
    guard let row = panel.list.selected else { return }
    if let a = first, a.id != row.id {
      first = nil
      panel.close()
      panel.pair(a, row)
    } else {
      startPair(row)
    }
  }
  private func showTextPreview(_ row: ClipRow) {
    let value = row.text ?? row.title
    let style = NSMutableParagraphStyle()
    style.lineSpacing = row.codeStyle ? 3 : 4
    text.textStorage?.setAttributedString(
      .init(
        string: value,
        attributes: [
          .font: row.codeStyle
            ? NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
            : NSFont.systemFont(ofSize: 13.5),
          .foregroundColor: NSColor.labelColor,
          .paragraphStyle: style,
        ]))
    if row.isLink, let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
      text.textStorage?.addAttribute(.link, value: url, range: NSRange(location: 0, length: value.utf16.count))
    }
    scroll.isHidden = false
    text.scrollToBeginningOfDocument(nil)
    count.stringValue = String(format: L("%d 个字符"), value.count)
  }

  func update() {
    defer { panel.mini?.refresh(); panel.syncQuickLook() }
    if let a = first, !panel.rows.contains(where: { $0.id == a.id }) { first = nil }
    let row = panel.list.selected
    let selectedCount = panel.list.table.numberOfSelectedRows
    let title = String(format: L(panel.showingMarks ? "取消标记（%d 项）" : "删除选定（%d 项）"), selectedCount)
    removeSelected.title = title
    removeSelected.setAccessibilityLabel(title)
    removeSelected.isEnabled = selectedCount > 0
    invert.isEnabled = !panel.list.rows.isEmpty
    let menu = panel.list.table.menu
    menu?.items.first(where: { $0.action == #selector(MainPanel.pin) })?.isHidden = panel.showingMarks
    menu?.items.last?.title = title
    menu?.items.last?.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.systemRed])
    #if STORE_BUILD
      paste.title = selectedCount > 1 ? String(format: L("复制 %d 项 ↩"), selectedCount) : L("复制 ↩")
    #else
      paste.title = selectedCount > 1 ? String(format: L("粘贴 %d 项 ↩"), selectedCount) : L("粘贴 ↩")
    #endif
    paste.isHidden = panel.pasteTrigger != .confirm
    menu?.items.first?.title = paste.title
    paste.setAccessibilityLabel(paste.title)
    let empty = row == nil
    for item in [pin, trash, copy, compare, float, paste] { item.isEnabled = !empty }
    for item in [type, info, viewer, pin, bookmark, trash, copy, count] { item.isHidden = empty }
    pin.isHidden = empty || panel.showingMarks
    bookmark.image = NSImage(systemSymbolName: row?.isMarked == true ? "bookmark.fill" : "bookmark",
                             accessibilityDescription: L("标记或取消标记"))
    bookmark.setToolHint("标记或取消标记", shortcut: "⇧⌘M")
    let deleteLabel = panel.showingMarks ? "取消标记" : "删除"
    trash.setToolHint(deleteLabel, shortcut: "⌘⌫")
    trash.setAccessibilityLabel(L(deleteLabel))
    longShot.setToolHint("滚动长图", shortcut: "⇧⌘L")
    camera.setToolHint("区域截图", shortcut: panel.defaults.string(forKey: "name1") ?? "⌥⌘S")
    windowShot.setToolHint("窗口截图", shortcut: panel.defaults.string(forKey: "name2") ?? "⌥⌘W")
    for item in [hint, subhint, mark] { item.isHidden = !empty }
    cancel.isHidden = first == nil
    swap.isHidden = first == nil || first?.id == row?.id
    swap.isEnabled = first.map { a in panel.list.rows.contains(where: { $0.id == a.id }) } ?? false
    compare.title = L(first == nil ? "选择对比项" : "并排对比")
    compare.setAccessibilityLabel(compare.title)
    compare.toolTip = (first?.title ?? L("选择对比项")) + "  ⌘⇧C"
    compare.isEnabled = !empty && first?.id != row?.id
    if row?.kind != "image" || imagePreviewKey == nil { scroll.isHidden = true }
    let showsFiles = panel.mini == nil && window?.isVisible == true
    if showsFiles {
      files.isHidden = row?.kind != "files"
      if files.isHidden { files.clear() }
    }
    if row?.kind != "image" { clearImagePreview() }
    let filtered = !panel.search.stringValue.isEmpty || panel.filters.selectedSegment != 0
    resetFilters.isHidden = !filtered || !panel.list.rows.isEmpty
    hint.stringValue = L(panel.rows.isEmpty && !filtered ? "剪贴板历史为空" : "没有匹配的内容")
    subhint.stringValue = L(panel.rows.isEmpty && !filtered ? "复制文本、图片或文件，或点击上方截图" : "更换关键词或筛选类型")
    if panel.showingMarks && panel.rows.isEmpty && !filtered {
      hint.stringValue = L("暂无标记")
      subhint.stringValue = L("可在历史中标记要保留的条目")
    }
    if !panel.showingMarks && panel.poller.pausedByUser {
      hint.stringValue = L("暂停采集")
      subhint.stringValue = L("在设置的采集页恢复")
    }
    if #available(macOS 15.4, *), !panel.showingMarks, panel.poller.board.accessBehavior == .alwaysDeny {
      hint.stringValue = L("已拒绝")
      subhint.stringValue = L("请在系统设置中允许剪贴板访问")
    }
    mark.image = NSImage(
      systemSymbolName: panel.rows.isEmpty ? "doc.on.clipboard" : "magnifyingglass",
      accessibilityDescription: nil)
    guard let row else {
      text.string = ""
      return
    }
    let kind =
      row.isLink
      ? "链接"
      : (["files": "文件", "image": "图片", "text": "文本", "rtf": "RTF", "html": "HTML"][row.kind]
        ?? "文本")
    type.stringValue = L(kind) + (row.pinned ? "   ·   " + L("已置顶") : "")
    info.stringValue = row.isLink ? row.shortTitle : row.detail
    pin.image = NSImage(
      systemSymbolName: row.pinned ? "pin.fill" : "pin", accessibilityDescription: L("置顶或取消"))
    if panel.showingMarks && row.kind == "files" {
      let assets = (try? panel.store.assets(for: row.id)) ?? []
      if !MainPanel.markFilesAvailable(assets) {
        info.stringValue = L("原文件已移动或删除")
      }
    }
    pin.accentOpacity = row.pinned ? 0.16 : 0
    pin.contentTintColor = row.pinned ? Ink.accent : .labelColor
    let value = row.text ?? row.title
    if row.kind == "files" {
      text.string = ""
      if showsFiles {
        files.display(row, assets: (try? panel.store.assets(for: row.id)) ?? [])
      }
    } else if row.kind == "image" {
      showImagePreview(row)
      count.stringValue = row.title
    } else {
      showTextPreview(row)
    }
    if row.kind == "files" {
      count.stringValue = String(format: L("%d 个文件"), value.split(separator: "\n").count)
    }
    if let a = first {
      count.stringValue =
        a.id == row.id
        ? L("请选择另一条内容作为 B")
        : "A   " + String(a.shortTitle.prefix(21)) + "    ⇄    B   "
          + String(row.shortTitle.prefix(21))
      count.textColor = Ink.accent
    } else {
      count.textColor = Ink.muted
    }
    destination.stringValue = panel.poller.accessDenied ? L("剪贴板访问被拒，采集已暂停")
      : first == nil && panel.poller.pausedByUser ? L("暂停采集") : ""
    compare.bezelColor = first == nil ? nil : .controlAccentColor
    paste.bezelColor = first == nil ? .controlAccentColor : nil
    paste.toolTip = [panel.targetApp?.localizedName, L("列表中按 ⇧↩ 使用纯文本，⌘1–9 使用第 1 至 9 项")]
      .compactMap { $0 }.joined(separator: "\n")
  }
}
