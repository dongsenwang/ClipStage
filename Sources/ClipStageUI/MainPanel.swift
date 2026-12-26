// Nonactivating history panel remembers the destination before taking keyboard focus.
import AppKit
import ClipStageCore
import ClipStageKit
import ClipStageStore

@MainActor package final class MainPanel: NSPanel, NSSearchFieldDelegate {
  package override var canBecomeKey: Bool { true }
  let store: Store
  let poller: PasteboardPoller
  let defaults: UserDefaults
  let search = NSSearchField()
  let list = HistoryListView()
  let lanes = NSSegmentedControl(labels: ["历史", "标记"].map(L), trackingMode: .selectOne,
                                  target: nil, action: nil)
  var showingMarks: Bool { lanes.selectedSegment == 1 }
  let filters = NSSegmentedControl(
    labels: ["全部", "文本", "图片", "文件", "链接"].map(L), trackingMode: .selectOne, target: nil,
    action: nil)
  package var longCapture: () -> Void = {}
  package var capture: (Bool) -> Void = { _ in }
  package var pair: (ClipRow, ClipRow) -> Void = { _, _ in }
  lazy var workspace = Workspace(self)
  var records = Button("记录", {})
  package private(set) var targetApp: NSRunningApplication?
  package var pasteTargetProvider: () -> NSRunningApplication? = Paster.captureTarget
  private var openingTime: TimeInterval?
  private var openingID = UUID()
  var busy = false
  package var blocksGlobalHotkeys: Bool { busy || attachedSheet != nil || NSApp.modalWindow != nil }
  private(set) var quickLookPanel: NSPanel?
  private(set) var quickLookRowID: String?
  var quickLookActive: Bool { quickLookPanel != nil }

  func closeQuickLook(focus: Bool = true) {
    guard let preview = quickLookPanel else { return }
    quickLookPanel = nil
    quickLookRowID = nil
    ((preview.contentView as? DetailScroll)?.documentView as? FilePreview)?.clear()
    removeChildWindow(preview)
    preview.orderOut(nil)
    preview.contentView = nil
    if focus && isVisible { makeFirstResponder(list.table) }
  }

  func syncQuickLook() {
    guard let preview = quickLookPanel else { return }
    guard let row = list.selected, isVisible else { closeQuickLook(focus: false); return }
    guard row.id != quickLookRowID else { return }
    do {
      let assets = try store.assets(for: row.id)
      ((preview.contentView as? DetailScroll)?.documentView as? FilePreview)?.clear()
      let body = DetailScroll(frame: .init(origin: .zero, size: preview.frame.size))
      preview.contentView = body
      body.display(row, assets: assets, board: poller.board)
      quickLookRowID = row.id
    } catch { closeQuickLook(); report(error) }
  }

  private func quickLookFrame() -> CGRect? {
    guard let area = (screen ?? cursorScreen())?.visibleFrame else { return nil }
    return ScreenRecovery.clamp(CGRect(x: frame.midX - 340, y: frame.midY - 250, width: 680, height: 500), to: area)
  }
  func positionQuickLook() {
    guard let preview = quickLookPanel, let rect = quickLookFrame() else { return }
    preview.setFrame(rect, display: true)
  }
  private func toggleQuickLook() {
    if quickLookActive { closeQuickLook(); return }
    guard list.selected != nil, let rect = quickLookFrame() else { return }
    let preview = HistoryQuickLook(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
    preview.hasShadow = true
    preview.allowsToolTipsWhenApplicationIsInactive = true
    preview.level = level
    preview.hidesOnDeactivate = false
    preview.isReleasedWhenClosed = false
    preview.setAccessibilityIdentifier("history.quickLook")
    preview.setAccessibilityLabel(L("空格快览"))
    quickLookPanel = preview
    addChildWindow(preview, ordered: .above)
    syncQuickLook()
    quickLookPanel?.orderFront(nil)
  }

  lazy var hoverDetail = HoverDetail(self)
  var mini: MiniPanel?
  let toast = ToastHUD()
  var pasteTrigger: PasteTriggerMode { PasteTriggerMode.read(defaults) }
  private static let selectionModifiers: NSEvent.ModifierFlags = [.command, .control, .shift]

  private var removedMarks: [Store.RemovedMark] = []
  var pngSave: PNGFileSave.Handler = PNGFileSave.chooseDestination
  package var marksChanged: () -> Void = {}
  var confirmUnmark: (String) -> Bool = confirm

  package func clearMarkUndo() { removedMarks.removeAll() }

  var selectedHistory: [ClipRow] {
    list.table.selectedRowIndexes.compactMap { list.rows.indices.contains($0) ? list.rows[$0] : nil }
  }

  package func refreshPasteTrigger() {
    list.table.cancelPendingSingleClick()
    workspace.update()
  }

  private var removedBatches = [[Store.Removal]]()
  var staysAbove = false
  var regularSize = NSSize.zero
  var regularMinimum = NSSize.zero
  var regularMaximum = NSSize.zero
  private var pendingSearch: Task<Void, Never>?
  private var searchIndex = [String]()
  var rows = [ClipRow]() {
    didSet { searchIndex = rows.map { ($0.text ?? $0.title).localizedLowercase } }
  }
  package var viewer: (ClipRow) -> Void = { _ in }
  package var stage: (ClipRow) -> Void = { _ in }
  package var settings: () -> Void = {}
  package var prepare: () -> Void = {}
  package var maintain: () -> Void = {}
  package var limit = 20
  package var days = 3
  package init(store: Store, poller: PasteboardPoller, defaults: UserDefaults) {
    self.defaults = defaults
    self.store = store
    self.poller = poller
    super.init(
      contentRect: .init(x: 0, y: 0, width: 880, height: 560),
      styleMask: NSPanel.clipPanelStyle,
      backing: .buffered,
      defer: false)
    allowsToolTipsWhenApplicationIsInactive = true
    useCompactTitlebar("ClipStage.history")
    minSize = .init(width: 760, height: 440)
    hasShadow = true
    isReleasedWhenClosed = false
    level = .floating
    collectionBehavior = [.stationary, .moveToActiveSpace, .fullScreenAuxiliary]
    isFloatingPanel = true
    hidesOnDeactivate = false
    isMovableByWindowBackground = true
    backgroundColor = .clear
    isOpaque = false
    // The preview needs an opaque surface. Vibrancy can erase secondary labels in dark appearance.
    let base = HistorySurface(frame: .zero)
    base.wantsLayer = true
    base.layer?.cornerRadius = 14
    base.layer?.cornerCurve = .continuous
    base.layer?.masksToBounds = true
    contentView = base
    search.delegate = self
    search.placeholderString = L("搜索历史") + "  ⌘F"
    lanes.selectedSegment = 0
    lanes.target = self
    lanes.action = #selector(switchLane)
    lanes.setAccessibilityIdentifier("history.lanes")
    lanes.setAccessibilityLabel(L("历史与标记"))
    filters.selectedSegment = 0
    filters.target = self
    filters.action = #selector(filter)
    hoverDetail.track(list.table)
    list.table.writersForSelection = { [weak self] in self?.dragSelection() ?? [] }
    list.table.target = self
    list.table.action = #selector(clickHistory(_:))
    list.table.doubleAction = #selector(doubleClickHistory(_:))
    list.table.modifierSelectionCommitted = { [weak self] in self?.syncExplicitSelection() }
    list.table.marqueeCommitted = { [weak self] in self?.syncExplicitSelection() }
    let menu = NSMenu()
    for (title, action) in [
      ("粘贴 ↩", #selector(paste)), ("在新视窗中打开", #selector(openViewer)), ("钉为对比层", #selector(openStage)),
      ("置顶或取消", #selector(pin)), ("标记或取消标记", #selector(toggleMark)), ("全选", #selector(selectAllHistory)), ("反选", #selector(invertSelection)), ("删除选定（%d 项）", #selector(demote)),
    ] {
      if action == #selector(selectAllHistory) || action == #selector(demote) { menu.addItem(.separator()) }
      menu.addItem(withTitle: L(title), action: action, keyEquivalent: "").target = self
    }
    addHistoryActions(to: menu)
    list.table.menu = menu
    records.run = { [weak self] in self?.showRecords() }
    guard let root = contentView else { return }
    workspace.frame = root.bounds
    workspace.autoresizingMask = [.width, .height]
    root.addSubview(workspace)
    list.changed = { [weak self] in self?.workspace.update() }
    list.toggleBookmark = { [weak self] id in
      guard let self, let row = list.rows.first(where: { $0.id == id }) else { return }
      toggleMarks([row], preserveSelection: true)
    }
  }
  // AppKit also changes selection during search, reload and keyboard navigation.
  @objc private func clickHistory(_ table: NSTableView) {
    guard list.table.committedClickRow != nil else { return }
    syncExplicitSelection()
  }
  @objc private func doubleClickHistory(_ table: NSTableView) {
    guard let clicked = list.table.committedClickRow, table.isRowSelected(clicked),
          isVisible, attachedSheet == nil, workspace.first == nil else { return }
    paste()
  }

  func copyOnly() {
    let rows = selectedHistory
    guard !rows.isEmpty else { return }
    do {
      try writeSelection(rows)
      close()
      toast.show(L("已复制"), near: self)
    } catch { reportSelectionError(error) }
  }
  private func writeSelection(_ rows: [ClipRow]) throws {
    let kind = try PasteboardWriter.selectionKind(rows.map(\.kind))
    let assets = try selectionAssets(rows, kind: kind)
    try writeToClipboard(assets, markSource: !showingMarks || rows.count != 1)
  }

  private func selectionAssets(_ rows: [ClipRow], kind: PasteboardWriter.SelectionKind,
                               plain: Bool = false) throws -> PasteboardWriter.Assets {
    let assets = try rows.map { try store.assets(for: $0.id) }
    if showingMarks && kind == .files && assets.contains(where: { !Self.markFilesAvailable($0) }) {
      throw MarkSelectionError.missingFile
    }
    return try PasteboardWriter.batch(assets, kind: kind, plain: plain)
  }

  private func writeToClipboard(_ assets: PasteboardWriter.Assets, markSource: Bool = true) throws {
    guard PasteboardWriter.write(assets, to: poller.board, markSource: markSource) else { throw CocoaError(.fileWriteUnknown) }
  }

  private enum MarkSelectionError: Error { case missingFile }

  static func markFilesAvailable(_ assets: PasteboardWriter.Assets) -> Bool {
    let urls = PasteboardWriter.nativeFileURLs(assets)
    return !urls.isEmpty && urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path ?? "") }
  }

  private func reportSelectionError(_ error: Error) {
    switch error {
    case MarkSelectionError.missingFile:
      toast.show(L("原文件已移动或删除"), near: self)
    case PasteboardWriter.SelectionError.mixedKinds:
      toast.show(L("请选择同一类型的条目"), near: self)
    case PasteboardWriter.SelectionError.multipleImages:
      toast.show(L("暂存图片一次只能操作一张"), near: self)
    default: report(error)
    }
  }

  private func syncExplicitSelection() {
    guard !showingMarks, mini == nil, isVisible, attachedSheet == nil,
          NSApp.modalWindow == nil, !busy, !list.table.exporting else { return }
    let selected = selectedHistory
    guard !selected.isEmpty else { return }
    do { try writeSelection(selected) }
    catch is PasteboardWriter.SelectionError {}
    catch { report(error) }
  }

  private func dragSelection() -> [NSPasteboardWriting] {
    let rows = selectedHistory
    guard !rows.isEmpty else { return [] }
    do {
      let kind = try PasteboardWriter.selectionKind(rows.map(\.kind))
      let assets = try selectionAssets(rows, kind: kind, plain: kind == .text)
      let writers: [NSPasteboardWriting]
      switch kind {
      case .files:
        writers = PasteboardWriter.nativeFileURLs(assets)
      case .image:
        guard let png = assets.first?.1 else { throw CocoaError(.fileReadUnknown) }
        writers = [try PNGExport.materialize(png) as NSURL]
      case .text:
        guard let bytes = assets.first?.1, let value = String(data: bytes, encoding: .utf8)
        else { throw CocoaError(.fileReadUnknown) }
        writers = [value as NSString]
      }
      if !showingMarks { try writeToClipboard(assets) }
      return writers
    } catch {
      reportSelectionError(error)
      return []
    }
  }

  package func showFromSettings() {
    if isVisible {
      targetApp = pasteTargetProvider()
      makeKeyAndOrderFront(nil)
      workspace.update()
    } else {
      toggle()
    }
  }
  package func compareFromStage(_ row: ClipRow) {
    if mini != nil { toggleMini() }
    if !isVisible { toggle() }
    workspace.startPair(row)
  }
  package func toggle() {
    guard !blocksGlobalHotkeys else { return }
    if isMiniaturized {
      deminiaturize(nil)
      makeKeyAndOrderFront(nil)
      return
    }
    if isVisible {
      close()
      return
    }
    targetApp = pasteTargetProvider()
    workspace.first = nil
    poller.isPanelOpen = true
    search.stringValue = ""
    filters.selectedSegment = 0
    poller.poll(source: Paster.captureTarget()?.bundleIdentifier)
    prepare()
    reload(ifChanged: true)
    if rows.isEmpty { workspace.update() }
    place(self)
    alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0
    openingID = UUID()
    openingTime = ProcessInfo.processInfo.systemUptime
    makeKeyAndOrderFront(nil)
    workspace.update()
    if !isKeyWindow { makeKey() }
    makeFirstResponder(search)
    poller.restart()
    NSAnimationContext.runAnimationGroup {
      $0.duration = 0.12
      animator().alphaValue = 1
    }
  }
  package override func resignKey() {
    list.table.cancelPendingSingleClick()
    super.resignKey()
    guard !list.table.exporting, !isMiniaturized, !(NSApp.keyWindow is StageWindow), !staysAbove, mini == nil, !blocksGlobalHotkeys,
      isVisible, poller.isPanelOpen
    else { return }
    // A nonactivating panel can temporarily resign while the field editor is being installed.
    // Defer dismissal until AppKit has completed focus transfer; never follow an app switch.
    let ticket = openingID
    DispatchQueue.main.async { [weak self] in
      guard let self, !list.table.exporting, !isMiniaturized, !(NSApp.keyWindow is StageWindow), openingID == ticket, !staysAbove,
        mini == nil, !isKeyWindow, isVisible, !blocksGlobalHotkeys
      else {
        return
      }
      if let opened = openingTime, ProcessInfo.processInfo.systemUptime - opened < 0.3,
        NSEvent.pressedMouseButtons == 0, NSApp.keyWindow == nil,
        let targetApp, Paster.captureTarget()?.processIdentifier == targetApp.processIdentifier
      {
        openingTime = nil
        makeKey()
        if isKeyWindow {
          makeFirstResponder(search)
          return
        }
      }
      close()
    }
  }
  package override func close() {
    list.table.cancelPendingSingleClick()
    closeQuickLook(focus: false)
    pendingSearch?.cancel()
    pendingSearch = nil
    hoverDetail.dismiss()
    openingID = UUID()
    openingTime = nil
    toast.dismiss()
    poller.isPanelOpen = false
    poller.restart()
    if mini != nil { toggleMini(restoringPreview: false) }
    orderOut(nil)
    // Keep the shell for instant reopen, never retain a hidden page of clipboard content.
    workspace.first = nil
    rows.removeAll()
    list.show([])
    workspace.files.clear()
    workspace.releaseImagePreviews()
    workspace.text.string = ""
    search.stringValue = ""
  }
  package func reload(ifChanged: Bool = false) {
    reload(ifChanged: ifChanged, preserveSelection: false)
  }

  package func refreshMarksFromStage() {
    // A closed panel must stay empty until toggle() resets its search and scope.
    guard poller.isPanelOpen else { return }
    reload(ifChanged: true, preserveSelection: true)
  }

  private func reload(ifChanged: Bool = false, preserveSelection: Bool) {
    do {
      let (active, recordCount) = try store.snapshot(limit: limit)
      let keys = try store.markedKeys()
      let fresh = try (showingMarks ? store.marks() : active).map { row in
        var row = row
        row.isMarked = keys.contains(row.markKey) || keys.contains(row.fingerprint)
        return row
      }
      records.title = String(format: L("记录 %d 条"), recordCount)
      records.toolTip = String(format: L("记录 %d 条 · 最多 %d 天，超限提前清理"), recordCount, days)
      if ifChanged && rows == fresh { return }
      let selected = list.table.selectedRowIndexes
      let keep = !preserveSelection && ifChanged && selected.count > 1
        ? Set(selected.compactMap { list.rows.indices.contains($0) ? list.rows[$0].id : nil }) : []
      rows = fresh
      applyFilter(preserveSelection: preserveSelection)
      if !keep.isEmpty {
        let matching = IndexSet(list.rows.indices.filter { keep.contains(list.rows[$0].id) })
        list.table.selectRowIndexes(matching, byExtendingSelection: false)
      }
    } catch { report(error) }
  }
  package func controlTextDidChange(_ obj: Notification) {
    pendingSearch?.cancel()
    pendingSearch = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
      self?.filter()
    }
  }
  package func focusHistoryList() { makeFirstResponder(list.table) }
  func resetFilters() {
    search.stringValue = ""
    filters.selectedSegment = 0
    filter()
    makeFirstResponder(list.table)
  }
  @objc func filter() { applyFilter(preserveSelection: false) }

  private func applyFilter(preserveSelection: Bool) {
    closeQuickLook(focus: false)
    pendingSearch?.cancel()
    pendingSearch = nil
    hoverDetail.dismiss()
    let scope = HistoryScope(rawValue: filters.selectedSegment) ?? .all
    let query = search.stringValue.localizedLowercase
    let result = rows.enumerated().compactMap { i, row -> ClipRow? in
      guard scope.matches(kind: row.kind, title: row.title, text: nil, query: ""),
        query.isEmpty || searchIndex[i].contains(query) else { return nil }
      return row
    }
    let selected = mini == nil ? nil : current?.id
    let preferred = selected.flatMap { id in result.first(where: { $0.id == id }) }
      ?? (showingMarks ? result.first : result.max { $0.lastCopiedAt < $1.lastCopiedAt })
    list.show(result, select: preferred?.id, query: query, preserveSelection: preserveSelection)
    workspace.update()
  }
  package override func sendEvent(_ event: NSEvent) {
    let selectionKeys = event.modifierFlags.intersection(Self.selectionModifiers)
    if event.type == .keyDown {
      let editing = firstResponder as? NSTextView
      if editing?.hasMarkedText() == true || (event.keyCode == 49 && editing != nil) {
        super.sendEvent(event)
        return
      }
    }
    if [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown].contains(event.type) {
      let escape = event.type == .keyDown && event.keyCode == 53 && hoverDetail.detail != nil && !quickLookActive
      hoverDetail.dismiss()
      if escape { return }
    }
    if event.type == .leftMouseDown, attachedSheet == nil, mini == nil, list.table.isBookmarkHit(event) {
      list.table.mouseDown(with: event)
      return
    }
    if event.type == .leftMouseDown,
       !selectionKeys.isEmpty || event.modifierFlags.contains(.option), attachedSheet == nil, mini == nil {
      let point = list.table.convert(event.locationInWindow, from: nil)
      if list.table.visibleRect.contains(point) {
        list.table.mouseDown(with: event)
        return
      }
    }
    if event.type == .keyDown {
      let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      if modifiers == .command, event.keyCode == 8, attachedSheet == nil,
         (search.currentEditor() == nil || firstResponder !== search.currentEditor()) {
        let quickFiles = (quickLookPanel?.contentView as? DetailScroll)?.documentView as? FilePreview
        let files = quickFiles ?? mini?.files ?? workspace.files
        if files.copySelection() || (firstResponder === workspace.text && workspace.text.copySelection()) {
          toast.show(L("已复制"), near: self)
          return
        }
      }
      if modifiers == .command, event.keyCode == 0, let field = search.currentEditor(), firstResponder === field {
        field.selectAll(nil)
        return
      }
      if let mini, attachedSheet == nil {
        if modifiers.isEmpty {
          switch event.keyCode {
          case 123, 126: mini.step(-1); return
          case 124, 125: mini.step(1); return
          default: break
          }
        }
        if (modifiers.isEmpty || modifiers == .shift) && [36, 76].contains(event.keyCode) {
          if !event.isARepeat { pasteMiniSelection(plain: modifiers == .shift) }
          return
        }
      }
      if modifiers.isEmpty && event.isARepeat && [36, 76, 53].contains(event.keyCode) { return }
      let wasPreviewing = quickLookActive
      if pendingSearch != nil && (firstResponder === list.table || [36, 76, 125, 126].contains(event.keyCode)) {
        filter()
      }
      if firstResponder === list.table {
        let digitKeys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        if modifiers == .command,
          let number = digitKeys.firstIndex(of: event.keyCode).map({ $0 + 1 })
            ?? event.charactersIgnoringModifiers.flatMap({ $0.count == 1 ? Int($0) : nil }),
          (1...9).contains(number) {
          guard !event.isARepeat, list.rows.indices.contains(number - 1) else { return }
          closeQuickLook()
          list.select(number - 1)
          paste()
          return
        }
        if modifiers == .shift && [36, 76].contains(event.keyCode) {
          if !event.isARepeat {
            closeQuickLook()
            pasteSelection(plain: true)
          }
          return
        }
        if modifiers == .command, event.keyCode == 6, attachedSheet == nil {
          if !event.isARepeat { showingMarks ? undoUnmark() : undoRemoval() }
          return
        }
        if modifiers == .command && event.keyCode == 0 {
          selectAllHistory()
          return
        }
        if modifiers == .shift && [125, 126].contains(event.keyCode) {
          let before = list.table.selectedRowIndexes
          list.table.extendSelection(by: event.keyCode == 125 ? 1 : -1)
          if list.table.selectedRowIndexes != before { syncExplicitSelection() }
          return
        }
      }
      if modifiers == [.command, .shift] {
        if event.keyCode == 46, firstResponder === list.table, attachedSheet == nil {
          if !event.isARepeat { toggleMark() }
          return
        }
        if event.keyCode == 35 {
          toggleAbove()
          return
        }
        if event.keyCode == 37 {
          longCapture()
          return
        }
        if event.keyCode == 8 {
          workspace.choose()
          return
        }
        if event.keyCode == 7 {
          workspace.exchange()
          return
        }
      }
      if modifiers == .command {
        switch event.keyCode {
        case 3:
          closeQuickLook(focus: false)
          if mini != nil { toggleMini() }
          makeFirstResponder(search)
          search.selectText(nil)
          return
        case 31:
          openViewer()
          return
        case 46:
          toggleMini()
          return
        case 35, 51:
          guard firstResponder === list.table, attachedSheet == nil else {
            super.sendEvent(event)
            return
          }
          if !event.isARepeat {
            if event.keyCode == 35 { pin() } else { demote() }
          }
          return
        case 40:
          clear()
          return
        case 43:
          preferences()
          return
        default: break
        }
      }
      guard modifiers.isEmpty || (modifiers == .option && [36, 76].contains(event.keyCode)) else {
        super.sendEvent(event)
        return
      }
      if wasPreviewing && modifiers.isEmpty && [36, 76, 53].contains(event.keyCode) {
        closeQuickLook()
        return
      }
      switch event.keyCode {
      case 49 where firstResponder === list.table && attachedSheet == nil:
        if !event.isARepeat { toggleQuickLook() }
        return
      case 125, 126:
        let before = list.table.selectedRowIndexes
        list.select(list.table.selectedRow + (event.keyCode == 125 ? 1 : -1))
        if list.table.selectedRowIndexes != before { syncExplicitSelection() }
        return
      case 36, 76:
        if event.modifierFlags.contains(.option) {
          closeQuickLook()
          openStage()
        } else if workspace.first != nil && list.table.numberOfSelectedRows < 2 {
          workspace.choose()
        } else {
          paste()
        }
        return
      case 53:
        if workspace.first != nil {
          workspace.first = nil
          workspace.update()
          return
        }
        if search.stringValue.isEmpty {
          close()
        } else {
          search.stringValue = ""
          filter()
        }
        return
      default: break
      }
    }
    super.sendEvent(event)
  }
  var current: ClipRow? {
    list.selected
  }
  func preferences() {
    close()
    settings()
  }
  @objc func switchLane() {
    search.placeholderString = L(showingMarks ? "搜索标记" : "搜索历史") + "  ⌘F"
    search.stringValue = ""
    filters.selectedSegment = 0
    closeQuickLook(focus: false)
    hoverDetail.dismiss()
    list.table.cancelPendingSingleClick()
    workspace.first = nil
    reload()
  }

  @objc func toggleMark() { toggleMarks(selectedHistory, preserveSelection: false) }

  private func toggleMarks(_ selected: [ClipRow], preserveSelection: Bool) {
    guard !selected.isEmpty else { return }
    if selected.allSatisfy(\.isMarked) {
      unmark(selected, preserveSelection: preserveSelection)
      return
    }
    let configured = defaults.object(forKey: "markLimit") as? Int ?? 50
    var added = 0
    var full = false
    defer {
      reload(preserveSelection: preserveSelection)
      if added > 0 { marksChanged() }
    }
    do {
      for row in selected where !row.isMarked {
        switch try store.addMark(for: row.id, limit: min(200, max(10, configured)), hash: { $0.contentHash }) {
        case .added: added += 1
        case .alreadyMarked: break
        case .full: full = true
        }
      }
      if full {
        let message = selected.count > 1
          ? String(format: L("已标记 %d 条，其余因达上限未标记"), added)
          : L("已达标记上限，请先取消旧标记")
        toast.show(message, near: self)
      }
    } catch is StorageRejection {
      toast.show(L("存储空间不足或条目过大，请先取消旧标记或调整存储设置"), near: self)
    } catch { report(error) }
  }

  private func unmark(_ selected: [ClipRow], preserveSelection: Bool = false) {
    if selected.count > 1 {
      let title = String(format: L("确认取消 %d 项标记？"), selected.count)
      busy = true
      let confirmed = confirmUnmark(title)
      busy = false
      guard confirmed else { return }
    }
    do {
      let removed = showingMarks ? try store.removeMarks(ids: selected.map(\.id)) : try store.removeMarks(for: selected)
      guard !removed.isEmpty else { return }
      removedMarks = removed
      marksChanged()
      reload(preserveSelection: preserveSelection)
      toast.show(L("已取消标记 · 在标记栏按 ⌘Z 撤销"), near: self)
    } catch { report(error) }
  }

  func undoUnmark() {
    guard !removedMarks.isEmpty else { return }
    do {
      try store.restoreMarks(removedMarks)
      removedMarks.removeAll()
      marksChanged()
      reload()
      toast.show(L("已撤销取消标记"), near: self)
    } catch is StorageRejection {
      toast.show(L("存储空间不足或条目过大，请先取消旧标记或调整存储设置"), near: self)
    } catch { report(error) }
  }

  @objc func pin() {
    guard !showingMarks, let row = current else { return }
    do {
      try store.setPinned(row.id, !row.pinned)
      maintain()
      reload()
      if let index = list.rows.firstIndex(where: { $0.id == row.id }) { list.select(index) }
      toast.show(L(row.pinned ? "已取消置顶" : "已置顶"), near: self)
    } catch { report(error) }
  }
  @objc func selectAllHistory() {
    makeFirstResponder(list.table)
    list.table.selectAll(nil)
    list.table.setSelectionAnchor(list.table.selectedRowIndexes.first)
    syncExplicitSelection()
  }
  @objc func invertSelection() {
    let indexes = IndexSet(integersIn: list.rows.indices).subtracting(list.table.selectedRowIndexes)
    list.table.selectRowIndexes(indexes, byExtendingSelection: false)
    list.table.setSelectionAnchor(indexes.first)
    syncExplicitSelection()
  }
  @objc func demote() {
    let selected = list.table.selectedRowIndexes.compactMap { list.rows.indices.contains($0) ? list.rows[$0] : nil }
    guard !selected.isEmpty else { return }
    if showingMarks { unmark(selected); return }
    let ids = selected.map(\.id)
    do {
      let moved = try store.demoteToRecord(ids)
      guard !moved.isEmpty else { reload(); return }
      removedBatches.append(moved)
      if removedBatches.count > 20 { removedBatches.removeFirst() }
      maintain()
      reload()
      toast.show(L("已移入记录 · ⌘Z 撤销"), near: self)
    } catch { report(error) }
  }

  private func undoRemoval() {
    do {
      while let batch = removedBatches.last {
        let restored = try store.restoreFromRecord(batch)
        removedBatches.removeLast()
        guard !restored.isEmpty else { continue }
        maintain()
        reload()
        let ids = Set(restored)
        let matching = IndexSet(list.rows.indices.filter { ids.contains(list.rows[$0].id) })
        if let first = matching.first {
          list.table.selectRowIndexes(matching, byExtendingSelection: false)
          list.table.scrollRowToVisible(first)
        }
        toast.show(L("已撤销移除"), near: self)
        return
      }
    } catch { report(error) }
  }
  @objc func openStage() {
    if let row = current {
      if !staysAbove && mini == nil { close() }
      stage(row)
    }
  }
  func clear() {
    busy = true
    defer { busy = false }
    if confirm(L("将未置顶历史移入记录？超限的旧记录将永久删除。")) { mutate { try store.clearActive() } }
  }
  func mutate(_ operation: () throws -> Void) {
    do {
      try operation()
      maintain()
      reload()
    } catch { report(error) }
  }
  @objc package func paste() { pasteSelection(plain: false) }

  func pasteMiniSelection(plain: Bool = false) {
    guard current != nil else { return }
    list.select(list.table.selectedRow)
    pasteSelection(plain: plain)
  }

  private func pasteSelection(plain: Bool) {
    let rows = selectedHistory
    guard !rows.isEmpty else { return }
    do {
      let kind = try PasteboardWriter.selectionKind(rows.map(\.kind))
      if plain, kind != .text { NSSound.beep(); return }
      try writeToClipboard(selectionAssets(rows, kind: kind, plain: plain), markSource: !showingMarks || rows.count != 1)
      let board = poller.board
      let target = targetApp
      #if !STORE_BUILD
        let generation = board.changeCount
      #endif
      close()
      guard board.name == .general else { return }
      #if STORE_BUILD
        target?.activate()
      #else
        Task { [weak self] in
          guard let self, !isVisible, board.changeCount == generation else { return }
          if await Paster.paste(into: target, generation: generation, board: board) { return }
          if !isVisible, board.changeCount == generation {
            let alert = NSAlert()
            alert.messageText = L("已复制，请按 ⌘V")
            alert.addButton(withTitle: L("好"))
            if !Perm.accessibility.isGranted {
              if defaults.bool(forKey: "pastePermissionHintShown") {
                target?.activate()
                return
              }
              defaults.set(true, forKey: "pastePermissionHintShown")
              alert.informativeText = L("授权辅助功能后可自动粘贴")
              alert.addButton(withTitle: L("去授权"))
            }
            if alert.runModal() == .alertSecondButtonReturn {
              PermissionCard.open(.accessibility)
            }
          }
        }
      #endif
    } catch { reportSelectionError(error) }
  }
}

private final class HistorySurface: NSView {
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    layer?.borderWidth = 1
    layer?.borderColor =
      (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.08))
      .cgColor
  }
}

private final class HistoryQuickLook: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}
