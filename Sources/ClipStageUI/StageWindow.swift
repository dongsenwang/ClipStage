// Floating comparison windows deliberately survive Space changes and app deactivation.
import AppKit
import ClipStageCore
import ClipStageKit
import ClipStageStore

private final class Handle: NSView {
  override var mouseDownCanMoveWindow: Bool { true }
  override func mouseDown(with event: NSEvent) {
    guard window?.isMovable == true else { return }
    if event.clickCount == 2 {
      (window as? StageWindow)?.fold()
    } else {
      window?.performDrag(with: event)
    }
  }
}
@MainActor package final class Stages {
  package var count: Int { windows.count }
  weak var replacing: StageWindow?
  package var selectPartner: (ClipRow) -> Void = { _ in }
  package var board: NSPasteboard = .general
  package var marksChanged: () -> Void = {}
  var pngSave: PNGFileSave.Handler = PNGFileSave.chooseDestination
  let toast = ToastHUD()
  var windows = [StageWindow]()
  let store: Store
  let defaults: UserDefaults
  package init(store: Store, defaults: UserDefaults = .standard) {
    self.store = store
    self.defaults = defaults
  }
  func saveFrame(_ value: [Double], key: String) {
    let index = "recentStageFrames"
    var recent =
      defaults.stringArray(forKey: index)
      ?? defaults.dictionaryRepresentation().keys.filter {
        $0.hasPrefix("stage.") && $0.split(separator: ".").count == 3
      }.sorted()
    recent.removeAll { $0 == key }
    recent.insert(key, at: 0)
    for old in recent.dropFirst(64) where old.hasPrefix("stage.") {
      defaults.removeObject(forKey: old)
    }
    defaults.set(Array(recent.prefix(64)), forKey: index)
    defaults.set(value, forKey: key)
  }
  @discardableResult package func show(_ row: ClipRow, viewer: Bool = false) -> StageWindow? {
    do {
      let assets = try store.assets(for: row.id)
      guard !assets.isEmpty else { return nil }
      var snapshot = row
      if row.kind == "image", row.contentHash?.isEmpty != false {
        snapshot.contentHash = ClipPayload(kind: row.kind, text: row.text, assets: assets).contentHash
      }
      let stage = StageWindow(snapshot, assets, self, viewer: viewer)
      windows.append(stage)
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        && !CommandLine.arguments.contains("--self-test")
      {
        let origin = stage.frame.origin
        stage.setFrameOrigin(.init(x: origin.x, y: origin.y - 6))
        stage.alphaValue = 0
        stage.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.12
          stage.animator().setFrameOrigin(origin)
          stage.animator().alphaValue = stage.slider.doubleValue
        }
      } else {
        stage.orderFrontRegardless()
      }
      return stage
    } catch {
      report(error)
      return nil
    }
  }
  package func compare(_ a: ClipRow, _ b: ClipRow) {
    let existing = replacing?.row.id == a.id ? replacing : nil
    replacing = nil
    guard let left = existing ?? show(a) else { return }
    guard let right = show(b) else {
      if existing == nil { left.close() }
      return
    }
    left.partner?.close()
    left.partner = right
    right.partner = left
    left.setSlot("A")
    right.setSlot("B")
    pair(right, overlay: false)
  }
  package func verifyPair(_ render: (NSWindow, String) throws -> Void) throws {
    guard windows.count == 2, let first = windows.first, let second = windows.last,
      first.partner === second,
      first.frame.maxX <= second.frame.minX + 1
    else { throw CocoaError(.fileReadUnknown) }
    first.topButton.performClick(nil)
    guard first.level == .normal, !first.isFloatingPanel, first.isVisible, second.isFloatingPanel
    else { throw CocoaError(.fileReadUnknown) }
    try render(first, "stage-unpinned")
    first.topButton.performClick(nil)
    guard first.level == .floating, first.isFloatingPanel else {
      throw CocoaError(.fileReadUnknown)
    }
    print("PASS independently unpin and repin without closing")
    try render(first, "stage-a")
    try render(second, "stage-b")
    first.swap()
    guard first.frame.minX >= second.frame.maxX - 1 else { throw CocoaError(.fileReadUnknown) }
    first.pair(true)
    guard first.frame == second.frame, first.alphaValue == 0.5 else {
      throw CocoaError(.fileReadUnknown)
    }
    first.lock()
    guard !first.isMovable else { throw CocoaError(.fileReadUnknown) }
    first.lock()
    let priorLanguage = defaults.object(forKey: Language.key)
    let priorAppearances = [first.appearance, second.appearance]
    defer {
      defaults.set(priorLanguage, forKey: Language.key)
      Language.load(defaults)
      first.appearance = priorAppearances[0]
      second.appearance = priorAppearances[1]
    }
    for (language, appearance) in [("en", NSAppearance.Name.darkAqua), ("zh-Hans", .aqua), ("en", .darkAqua)] {
      defaults.set(language, forKey: Language.key)
      Language.load(defaults)
      for stage in [first, second] {
        stage.appearance = NSAppearance(named: appearance)
        stage.contentView?.layoutSubtreeIfNeeded()
        let scroll = stage.scroll
        if scroll.allowsMagnification {
          let priorScale = scroll.magnification
          for bound in [scroll.minMagnification, scroll.maxMagnification] {
            scroll.magnification = bound
            guard abs(scroll.magnification - bound) < 0.001 else { throw CocoaError(.fileReadUnknown) }
          }
          scroll.magnification = priorScale
        }
      }
      guard first.partner === second, first.frame == second.frame, first.alphaValue == 0.5
      else { throw CocoaError(.fileReadUnknown) }
    }
    print("PASS pair tile, swap, overlay, opacity, lock and appearance/language stress")
  }
  package func refreshBookmarkButtons() {
    let images = windows.filter { $0.row.kind == "image" && !$0.viewer }
    guard !images.isEmpty, let keys = try? store.markedKeys() else { return }
    for window in images { window.refreshBookmark(keys) }
  }
  private func verifyPNGRepresentations(_ png: Data) throws {
    guard let bitmap = NSBitmapImageRep(data: png), let tiff = bitmap.tiffRepresentation else {
      throw CocoaError(.fileReadUnknown)
    }
    let truncated = Data(png.dropLast(12))
    let invalid: [PasteboardWriter.Assets] = [
      [], [("public.png", Data())], [("public.png", Data([1, 2, 3]))], [("public.png", truncated)],
      [("public.png", tiff)], [("2:public.png", truncated), ("3:public.tiff", tiff)],
    ]
    for assets in invalid {
      do {
        _ = try PNGFileSave.data(from: assets)
        print("FAIL unusable PNG accepted for deferred export")
        throw CocoaError(.fileWriteUnknown)
      } catch let error as CocoaError where error.code == .fileReadCorruptFile {}
    }
    let fallback = try PNGFileSave.data(from: [("2:public.png", truncated), ("2:public.tiff", tiff)])
    guard try PNGFileSave.data(from: [("2:public.tiff", tiff), ("2:public.png", png)]) == png,
          fallback.prefix(8) == Data([137, 80, 78, 71, 13, 10, 26, 10]),
          let converted = NSBitmapImageRep(data: fallback), converted.pixelsWide == bitmap.pixelsWide,
          converted.pixelsHigh == bitmap.pixelsHigh else { throw CocoaError(.fileReadCorruptFile) }
    print("PASS deferred export rejects damaged PNG, keeps valid bytes and converts only same-item TIFF")
  }
  package func verifyDeferredScreenshotSave(_ row: ClipRow, panel: MainPanel) throws {
    guard board.name != .general, let window = show(row) else { throw CocoaError(.fileWriteNoPermission) }
    guard window.allowsToolTipsWhenApplicationIsInactive,
          [window.imageBookmark, window.saveImageButton, window.moreButton, window.lockButton]
            .allSatisfy({ $0.toolTip?.contains(" · ") == true }) else { throw CocoaError(.fileReadUnknown) }
    print("PASS floating image tooltips remain enabled when inactive")
    guard let png = window.assets.first(where: { $0.0 == "public.png" })?.1,
          let original = NSBitmapImageRep(data: png) else { throw CocoaError(.fileReadCorruptFile) }
    try verifyPNGRepresentations(png)
    let originalSaver = pngSave
    let originalPanelSaver = panel.pngSave
    defer { pngSave = originalSaver; panel.pngSave = originalPanelSaver; window.close() }
    var exported: Data?
    let destination = store.dbURL.deletingLastPathComponent().appendingPathComponent("deferred-check.png")
    pngSave = { data, _ in
      try data.write(to: destination, options: .atomic)
      let bytes = try Data(contentsOf: destination)
      guard let decoded = NSBitmapImageRep(data: bytes), decoded.pixelsWide == original.pixelsWide,
            decoded.pixelsHigh == original.pixelsHigh else { throw CocoaError(.fileReadCorruptFile) }
      exported = bytes
    }
    panel.pngSave = pngSave
    let initialMarks = try store.markCount()
    panel.reload()
    guard let index = panel.list.rows.firstIndex(where: { $0.id == row.id }) else { throw CocoaError(.fileReadUnknown) }
    panel.list.select(index)
    panel.saveSelectedPNG()
    guard exported == png, try store.markCount() == initialMarks else { throw CocoaError(.fileReadUnknown) }
    panel.toggleMark()
    guard try store.markCount() == initialMarks + 1 else { throw CocoaError(.fileReadUnknown) }

    try store.demoteToRecord(row.id)
    try store.clearRecords()
    guard try store.assets(for: row.id).isEmpty,
          let historyMark = try store.marks().first(where: { $0.markKey == row.markKey }),
          try PNGFileSave.data(from: store.assets(for: historyMark.id)) == png else {
      throw CocoaError(.fileReadUnknown)
    }
    panel.lanes.selectedSegment = 1
    panel.switchLane()
    guard let markedIndex = panel.list.rows.firstIndex(where: { $0.id == historyMark.id }) else {
      throw CocoaError(.fileReadUnknown)
    }
    panel.list.select(markedIndex)
    exported = nil
    panel.saveSelectedPNG()
    guard exported == png else { throw CocoaError(.fileReadUnknown) }

    window.toggleImageMark()
    guard try store.markCount() == initialMarks else { throw CocoaError(.fileReadUnknown) }
    window.toggleImageMark()
    guard try store.markCount() == initialMarks + 1,
          let recreated = try store.marks().first(where: { $0.markKey == row.markKey }),
          let thumbnail = recreated.thumbPath, FileManager.default.fileExists(atPath: thumbnail),
          try PNGFileSave.data(from: store.assets(for: recreated.id)) == png else {
      throw CocoaError(.fileReadUnknown)
    }

    exported = nil
    window.saveImagePNG()
    guard exported == png else { throw CocoaError(.fileReadUnknown) }
    print("PASS History, Marks and floating PNG callbacks round-trip original bytes and dimensions on temporary disk")
    guard let savedViewer = show(recreated, viewer: true),
          savedViewer.scroll.documentView is NSImageView else { throw CocoaError(.fileReadUnknown) }
    savedViewer.copyAll()
    savedViewer.close()
    guard board.data(forType: .png) == png else { throw CocoaError(.fileReadUnknown) }
    window.toggleImageMark()
    guard try store.markCount() == initialMarks else { throw CocoaError(.fileReadUnknown) }
    // Another writer can add a mark while this button still shows the saved-state toggle off.
    try store.addMark(snapshot: window.row, assets: window.assets, limit: initialMarks + 1)
    window.toggleImageMark()
    guard try store.markCount() == initialMarks + 1,
          window.imageBookmark.accessibilityLabel() == L("取消标记") else { throw CocoaError(.fileReadUnknown) }
    window.toggleImageMark()
    guard try store.markCount() == initialMarks else { throw CocoaError(.fileReadUnknown) }
    print("PASS stale floating Save to Marks action preserves an existing bookmark")
    try verifyMarkRefresh(window, panel: panel, initialMarks: initialMarks)
    panel.lanes.selectedSegment = 0
    panel.switchLane()
    panel.close()
    print("PASS Deferred PNG export, independent marking and regenerated thumbnail after history removal")
  }

  private func verifyMarkRefresh(_ window: StageWindow, panel: MainPanel, initialMarks: Int) throws {
    panel.close()
    let text = "floating selection fixture"
    let clip = try ClipPayload(kind: "text", text: text, assets: [("public.utf8-plain-text", Data(text.utf8))])
      .save(store, source: nil)
    try store.addMark(for: clip.id, limit: initialMarks + 1)
    panel.toggle()
    guard panel.showingMarks, let selected = panel.current, selected.text == text else {
      throw CocoaError(.fileReadUnknown)
    }
    window.toggleImageMark()
    let kept = panel.current?.id == selected.id && panel.list.rows.contains(where: { $0.markKey == window.row.markKey })
    if !kept { print("FAIL floating bookmark moved the single selection") }
    panel.filters.selectedSegment = HistoryScope.image.rawValue
    panel.filter()
    panel.close()
    window.toggleImageMark()
    let cleared = panel.rows.isEmpty && panel.list.rows.isEmpty
    if !cleared { print("FAIL floating bookmark repopulated the closed panel") }
    panel.toggle()
    let reset = panel.filters.selectedSegment == HistoryScope.all.rawValue
      && panel.list.rows.contains(where: { $0.id == selected.id })
    if !reset { print("FAIL reopened Marks still filtered despite All scope") }
    guard kept, cleared, reset else { throw CocoaError(.fileReadUnknown) }
    print("PASS floating bookmark keeps selection, leaves closed panel empty and reopens with all marks")
    window.toggleImageMark()
    guard let index = panel.list.rows.firstIndex(where: { $0.markKey == window.row.markKey }) else {
      throw CocoaError(.fileReadUnknown)
    }
    panel.list.select(index)
    window.toggleImageMark()
    guard panel.current == nil, panel.list.rows.contains(where: { $0.id == selected.id }) else {
      throw CocoaError(.fileReadUnknown)
    }
    print("PASS removing the selected mark from its stage does not target a different row")
    try store.removeMark(key: selected.markKey)
  }

  package func closeAll() { for stage in windows { stage.close() } }
  func requestPartner(_ front: StageWindow) {
    replacing = front
    selectPartner(front.row)
  }
  func pair(_ front: StageWindow, overlay: Bool) {
    guard let other = front.partner ?? windows.last(where: { $0 !== front }),
      let area = front.screen?.visibleFrame
    else {
      requestPartner(front)
      return
    }
    if front.partner == nil {
      front.partner = other
      other.partner = front
      other.setSlot("A")
      front.setSlot("B")
    }
    let (left, right) = area.divided(atDistance: area.width / 2, from: .minXEdge)
    let atLeft = front.slot.stringValue == "A"
    other.setFrame(overlay ? front.frame : (atLeft ? right : left), display: true)
    other.slider.doubleValue = 1
    other.opacity()
    other.orderFrontRegardless()
    if !overlay { front.setFrame(atLeft ? left : right, display: true) }
    front.slider.doubleValue = overlay ? 0.5 : 1
    front.opacity()
    front.orderFrontRegardless()
  }
}
@MainActor package final class StageWindow: NSPanel {
  package override var canBecomeKey: Bool { true }
  package override var canBecomeMain: Bool { false }
  let row: ClipRow
  let assets: [(String, Data)]
  weak var partner: StageWindow?
  weak var manager: Stages?
  let slider = NSSlider(value: 1, minValue: 0.12, maxValue: 1, target: nil, action: nil)
  private var text: PreviewText { scroll.text }
  lazy var topButton = Button("取消置顶") { [weak self] in
    guard let self else { return }
    setOnTop(!isFloatingPanel)
  }
  private func setOnTop(_ active: Bool) {
    isFloatingPanel = active
    level =
      active
      ? (manager?.defaults.bool(forKey: "above") == true ? .screenSaver : .floating) : .normal
    collectionBehavior =
      active
      ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
      : [.managed, .participatesInCycle]
    let key = active ? "取消置顶" : "窗口置顶"
    topButton.languageKey = key
    topButton.title = L(key)
    topButton.image = NSImage(
      systemSymbolName: active ? "pin.slash" : "macwindow.on.rectangle",
      accessibilityDescription: nil)
    topButton.imagePosition = .imageLeading
    topButton.controlSize = .small
    topButton.toolTip = L(key)
    topButton.setAccessibilityLabel(L(key))
    topButton.setAccessibilityIdentifier("stage.toggleAbove")
    topButton.contentTintColor = active ? .controlAccentColor : .labelColor
  }
  let slot = caption("", 12, .bold)
  func setSlot(_ value: String) {
    slot.isHidden = value.isEmpty
    slot.stringValue = value
    slot.textColor = .white
    slot.wantsLayer = true
    slot.layer?.cornerRadius = 6
    slot.layer?.backgroundColor = (value == "A" ? NSColor.systemBlue : NSColor.systemIndigo).cgColor
  }
  private var imageMarked = false
  lazy var imageBookmark = tool("bookmark", "保存进标记列") { [weak self] in self?.toggleImageMark() }
  lazy var saveImageButton = tool("square.and.arrow.down", "另存为 PNG…") { [weak self] in self?.saveImagePNG() }

  func refreshBookmark(_ keys: Set<String>) {
    imageMarked = keys.contains(row.markKey) || keys.contains(row.fingerprint)
    let label = L(imageMarked ? "取消标记" : "保存进标记列")
    imageBookmark.image = NSImage(systemSymbolName: imageMarked ? "bookmark.fill" : "bookmark",
                                  accessibilityDescription: label)
    imageBookmark.setToolHint(imageMarked ? "取消标记" : "保存进标记列")
    imageBookmark.setAccessibilityLabel(label)
  }

  func toggleImageMark() {
    guard row.kind == "image", let manager else { return }
    do {
      if imageMarked {
        let removed = try manager.store.removeMarks(for: [row])
        if !removed.isEmpty { manager.toast.show(L("已取消标记"), near: self) }
      } else {
        let limit = manager.defaults.object(forKey: "markLimit") as? Int ?? 50
        let result = try manager.store.addMark(snapshot: row, assets: assets, limit: min(200, max(10, limit)))
        switch result {
        case .full:
          manager.toast.show(L("已达标记上限，请先取消旧标记"), near: self)
          return
        case .alreadyMarked:
          manager.toast.show(L("已在标记列中"), near: self)
        case .added:
          manager.toast.show(L("已保存进标记列"), near: self)
        }
      }
      manager.refreshBookmarkButtons()
      manager.marksChanged()
    } catch is StorageRejection {
      manager.toast.show(L("存储空间不足或条目过大，请先取消旧标记或调整存储设置"), near: self)
    } catch { report(error) }
  }

  func saveImagePNG() {
    guard row.kind == "image", let manager else { return }
    do { try manager.pngSave(PNGFileSave.data(from: assets), self) }
    catch { report(error) }
  }

  lazy var moreButton = tool("ellipsis.circle", "更多操作") { [weak self] in self?.showMore() }
  private func showMore() {
    let menu = NSMenu()
    var items = ["在新视窗中打开", row.kind == "image" ? "缩放" : "切换等宽字体", "交换 A 和 B", "更换对比项", "锁定", "复制纯文本"]
    if row.kind == "image" {
      items += [imageMarked ? "取消标记" : "保存进标记列", "另存为 PNG…"]
    }
    for (index, name) in items.enumerated() where !(index == 1 && row.kind == "files") {
      if index == 5 && !assets.contains(where: {
        ["public.utf8-plain-text", "public.rtf"].contains(String($0.0.split(separator: ":").last ?? ""))
      }) { continue }
      let item = menu.addItem(
        withTitle: L(name), action: #selector(performMore(_:)), keyEquivalent: "")
      item.target = self
      item.tag = index
      if (index == 4 && fixed) || (index == 1 && mono) { item.state = .on }
    }
    menu.popUp(positioning: nil, at: .init(x: 0, y: moreButton.bounds.maxY), in: moreButton)
  }
  @objc private func performMore(_ item: NSMenuItem) {
    switch item.tag {
    case 0: manager?.show(row, viewer: true)
    case 1:
      if row.kind == "image" {
        scroll.magnification = scroll.magnification >= 4 ? 1 : scroll.magnification * 2
      } else {
        fontToggle()
      }
    case 2: swap()
    case 3: manager?.requestPartner(self)
    case 4: lock()
    case 5: copyPlainText()
    case 6: toggleImageMark()
    case 7: saveImagePNG()
    default: break
    }
  }
  lazy var lockButton = tool("lock.open", "锁定") { [weak self] in self?.lock() }
  func swap() {
    guard let partner else {
      manager?.requestPartner(self)
      return
    }
    let previous = slot.stringValue
    setSlot(partner.slot.stringValue)
    partner.setSlot(previous)
    if frame == partner.frame { partner.pair(true) } else { pair(false) }
  }
  let scroll = DetailScroll()
  private(set) var zoomControls: ZoomControls?
  let viewer: Bool
  private var expanded: NSRect?
  private var fixed = false
  private var mono = false
  init(_ row: ClipRow, _ assets: [(String, Data)], _ group: Stages, viewer: Bool) {
    self.viewer = viewer
    self.row = row
    self.assets = assets
    manager = group
    super.init(
      contentRect: .init(
        x: 0, y: 0, width: viewer ? min(860, cursorScreen()?.visibleFrame.width ?? 860) : 640,
        height: viewer ? min(560, (cursorScreen()?.visibleFrame.height ?? 600) - 40) : 340),
      styleMask: NSPanel.clipPanelStyle, backing: .buffered,
      defer: false)
    minSize = viewer ? .init(width: 410, height: 200) : .init(width: 520, height: 40)
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    setOnTop(true)
    title =
      viewer
      ? "ClipStage · "
        + L(row.kind == "files" ? "文件" : row.kind == "image" ? "图片" : row.isLink ? "链接" : "文本") : ""
    allowsToolTipsWhenApplicationIsInactive = true
    useCompactTitlebar(viewer ? "ClipStage.viewer" : "ClipStage.stage")
    isMovableByWindowBackground = true
    backgroundColor = .clear
    isOpaque = false
    animationBehavior = .none
    let root = surface(14)
    hasShadow = true
    contentView = root
    let handle = Handle()
    handle.frame = .init(x: 0, y: root.bounds.height - 40, width: root.bounds.width, height: 40)
    handle.autoresizingMask = [.width, .minYMargin]
    slot.alignment = .center
    setSlot("")
    slot.heightAnchor.constraint(equalToConstant: 20).isActive = true
    slot.widthAnchor.constraint(equalToConstant: 20).isActive = true
    let label = NSTextField(labelWithString: row.shortTitle)
    label.font = .preferredFont(forTextStyle: .headline)
    label.textColor = .labelColor
    label.setContentHuggingPriority(.defaultLow, for: .horizontal)
    label.maximumNumberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let icon = NSImageView(
      image: NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil) ?? NSImage())
    slider.isContinuous = true
    slider.target = self
    slider.action = #selector(opacity)
    slider.widthAnchor.constraint(equalToConstant: 64).isActive = true
    slider.doubleValue = group.defaults.object(forKey: "opacity") as? Double ?? 1
    slider.toolTip = L("不透明度")
    slider.setAccessibilityIdentifier("stage.opacity")
    slider.setAccessibilityLabel(L("不透明度"))
    let format =
      row.kind == "image"
      ? tool("plus.magnifyingglass", "缩放") { [weak self] in
        guard let self else { return }
        self.scroll.magnification =
          self.scroll.magnification >= 4 ? 1 : self.scroll.magnification * 2
      } : tool("textformat", "切换等宽字体") { [weak self] in self?.fontToggle() }
    let summary = caption("", 12, .medium)
    summary.stringValue =
      row.kind == "files"
      ? String(format: L("%d 个文件"), (row.text ?? "").split(separator: "\n").count)
      : row.kind == "image"
        ? (row.text ?? row.title) : String(format: L("%d 个字符"), (row.text ?? "").count)
    summary.textColor = Ink.muted
    summary.setContentCompressionResistancePriority(.init(200), for: .horizontal)
    format.isHidden = row.kind == "files"
    let imageActions: [NSView] = row.kind == "image" && !viewer ? [imageBookmark, saveImageButton] : []
    if !imageActions.isEmpty, let keys = try? group.store.markedKeys() { refreshBookmark(keys) }
    let bar = stack(
      viewer
        ? [
          icon, label, summary, slot, flexibleGap(), slider, topButton,
          tool("doc.on.doc", "复制") { [weak self] in self?.copyAll() }, format,
          tool("rectangle.split.2x1", "并排") { [weak self] in self?.pair(false) },
        ]
        : [
          slot, icon, label, flexibleGap(),
          tool("doc.on.doc", "复制") { [weak self] in self?.copyAll() },
          tool("rectangle.split.2x1", "并排") { [weak self] in self?.pair(false) },
          tool("square.on.square", "叠加") { [weak self] in self?.pair(true) },
          slider, topButton,
        ] + imageActions + [moreButton])
    bar.spacing = 5
    bar.translatesAutoresizingMaskIntoConstraints = false
    handle.addSubview(bar)
    NSLayoutConstraint.activate([
      bar.leadingAnchor.constraint(equalTo: handle.leadingAnchor, constant: 80),
      bar.trailingAnchor.constraint(equalTo: handle.trailingAnchor, constant: -10),
      bar.centerYAnchor.constraint(equalTo: handle.centerYAnchor),
    ])
    let footer: CGFloat = row.kind == "image" ? 36 : 0
    scroll.frame = NSRect(x: 0, y: footer, width: root.bounds.width, height: root.bounds.height - 40 - footer)
    scroll.autoresizingMask = [.width, .height]
    scroll.display(row, assets: assets, board: group.board)
    mono = row.codeStyle
    root.addSubview(scroll)
    if footer > 0 {
      let controls = ZoomControls(scroll)
      zoomControls = controls
      controls.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(controls)
      NSLayoutConstraint.activate([
        controls.centerXAnchor.constraint(equalTo: root.centerXAnchor),
        controls.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        controls.heightAnchor.constraint(equalToConstant: footer),
      ])
    }
    root.addSubview(handle)
    if viewer {
      handle.translatesAutoresizingMaskIntoConstraints = false
      scroll.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        handle.topAnchor.constraint(equalTo: root.topAnchor),
        handle.heightAnchor.constraint(equalToConstant: 40),
        handle.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        handle.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        scroll.topAnchor.constraint(equalTo: handle.bottomAnchor),
        scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -footer),
      ])
    }
    place(self)
    if !viewer, let screen = cursorScreen(),
      let values = group.defaults.array(forKey: key(screen)) as? [Double],
      values.count == 4
    {
      let area = screen.visibleFrame
      let rect = NSRect(
        x: area.minX + values[0] * area.width, y: area.minY + values[1] * area.height,
        width: values[2] * area.width, height: values[3] * area.height)
      setFrame(constrainFrameRect(rect, to: screen), display: false)
    } else if !viewer, let prev = group.windows.last, prev.screen == screen {
      setFrame(constrainFrameRect(prev.frame.offsetBy(dx: 24, dy: -24), to: screen), display: false)
    }
    if viewer {
      slider.doubleValue = 1
      if let area = screen?.visibleFrame, let prev = group.windows.last {
        let x = prev.frame.minX + 32
        let y = prev.frame.maxY - 32 - frame.height
        setFrameOrigin(
          .init(
            x: x + frame.width > area.maxX ? area.minX + 16 : x,
            y: y < area.minY ? area.maxY - frame.height : y))
      }
    }
    opacity()
  }
  private func key(_ screen: NSScreen) -> String {
    "stage.\(row.id).\(screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber ?? 0)"
  }
  func fold() {
    if viewer {
      zoom(nil)
      return
    }
    if let original = expanded {
      setFrame(original, display: true)
      expanded = nil
      zoomControls?.isHidden = false
    } else {
      zoomControls?.isHidden = true
      expanded = frame
      setFrame(
        .init(x: frame.minX, y: frame.maxY - 40, width: frame.width, height: 40), display: true)
    }
  }
  func lock() {
    fixed.toggle()
    lockButton.image = NSImage(
      systemSymbolName: fixed ? "lock.fill" : "lock.open", accessibilityDescription: L("锁定"))
    lockButton.contentTintColor = fixed ? Ink.accent : .labelColor
    isMovable = !fixed
    isMovableByWindowBackground = !fixed
    if fixed { styleMask.remove(.resizable) } else { styleMask.insert(.resizable) }
  }
  func fontToggle() {
    mono.toggle()
    text.font =
      mono ? .monospacedSystemFont(ofSize: 12.5, weight: .regular) : .systemFont(ofSize: 13.5)
  }
  func pair(_ overlay: Bool) { manager?.pair(self, overlay: overlay) }
  func copyPlainText() {
    guard let board = manager?.board, let text = PasteboardWriter.plainText([assets]),
      PasteboardWriter.write(text, to: board) else { NSSound.beep(); return }
    manager?.toast.show(L("已复制"), near: self)
  }
  func copyAll() {
    guard let manager else { NSSound.beep(); return }
    if row.kind == "files", !MainPanel.markFilesAvailable(assets) {
      manager.toast.show(L("原文件已移动或删除"), near: self)
      return
    }
    guard PasteboardWriter.write(assets, to: manager.board) else { NSSound.beep(); return }
    manager.toast.show(L("已复制"), near: self)
  }
  @objc func opacity() {
    alphaValue = max(0.12, slider.doubleValue)
    scroll.alphaValue = slider.doubleValue / alphaValue
  }
  package override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if attachedSheet == nil, !(firstResponder is NSText), zoomControls?.handleKeyEquivalent(event) == true {
      return true
    }
    if event.modifierFlags.contains(.command) {
      switch event.keyCode {
      case 13:
        close()
        return true
      case 2:
        manager?.show(row, viewer: viewer)
        return true
      case 8:
        let copied = (scroll.documentView as? FilePreview)?.copySelection() == true
          || (scroll.documentView === text && text.copySelection())
        if copied { manager?.toast.show(L("已复制"), near: self) } else { copyAll() }
        return true
      default: break
      }
    }
    return super.performKeyEquivalent(with: event)
  }
  package override func close() {
    if !viewer, let screen {
      let area = screen.visibleFrame
      let r = expanded ?? frame
      manager?.saveFrame(
        [
          (r.minX - area.minX) / area.width, (r.minY - area.minY) / area.height,
          r.width / area.width,
          r.height / area.height,
        ], key: key(screen))
    }
    (scroll.documentView as? FilePreview)?.clear()
    partner?.setSlot("")
    partner?.partner = nil
    partner = nil
    manager?.windows.removeAll { $0 === self }
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      orderOut(nil)
      return
    }
    NSAnimationContext.runAnimationGroup {
      $0.duration = 0.12
      animator().alphaValue = 0
    } completionHandler: {
      self.orderOut(nil)
    }
  }
}
