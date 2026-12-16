// Row identifiers survive sorting, filtering and promotion.
import AppKit
import ClipStageStore
import ImageIO
import ClipStageKit

@MainActor final class HistoryListView: NSScrollView {
  private let thumbnails: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 80
    cache.totalCostLimit = 8 * 1024 * 1024
    return cache
  }()
  var changed: () -> Void = {}
  let table = HistoryTable()
  private(set) var rows = [ClipRow]()
  private var rowByID = [String: ClipRow]()
  private var query = ""

  static func highlighted(_ title: String, body: String?, query: String) -> NSAttributedString {
    var display = title
    if !query.isEmpty, !display.localizedCaseInsensitiveContains(query), let body,
       let match = body.range(of: query, options: .caseInsensitive, locale: .current) {
      let start = body.index(match.lowerBound, offsetBy: -8, limitedBy: body.startIndex) ?? body.startIndex
      display = (start == body.startIndex ? "" : "…") + String(body[start...].prefix(180))
        .replacingOccurrences(of: "\n", with: " ")
    }
    let result = NSMutableAttributedString(string: display)
    guard !query.isEmpty else { return result }
    var cursor = display.startIndex
    while cursor < display.endIndex, let hit = display.range(of: query, options: .caseInsensitive,
      range: cursor..<display.endIndex, locale: .current), hit.upperBound > cursor {
      result.addAttributes([.backgroundColor: NSColor.systemYellow, .foregroundColor: NSColor.black],
                           range: NSRange(hit, in: display))
      cursor = hit.upperBound
    }
    return result
  }
  var selected: ClipRow? {
    rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
  }
  func dragWriters(for row: Int) -> [NSPasteboardWriting] {
    guard rows.indices.contains(row) else { return [] }
    let clip = rows[row]
    let data = assets(clip.id)
    switch clip.kind {
    case "image":
      guard let png = data.first(where: { $0.0.hasSuffix("public.png") })?.1,
            let url = try? PNGExport.materialize(png) else { return [] }
      return [URL(fileURLWithPath: url.path) as NSURL]
    case "files":
      return PasteboardWriter.nativeFileURLs(data)
    default:
      guard let bytes = PasteboardWriter.plainText([data])?.first?.1 ?? clip.text.map({ Data($0.utf8) }),
            let value = String(data: bytes, encoding: .utf8) else { return [] }
      return [value as NSString]
    }
  }

  var assets: (String) -> [(String, Data)] = { _ in [] }
  private lazy var source = DragSource(tableView: table) {
    [weak self] table, _, index, id in
    guard let row = self?.rowByID[id] else { return NSView() }
    let key = NSUserInterfaceItemIdentifier("history")
    let cell = table.makeView(withIdentifier: key, owner: nil) as? HistoryCell ?? HistoryCell()
    if cell.identifier == nil {
      cell.identifier = key
      let icon = NSImageView(frame: NSRect(x: 10, y: 13, width: 28, height: 28))
      cell.addSubview(icon)
      cell.addSubview(cell.swatch)
      cell.imageView = icon
      cell.addSubview(cell.heading)
      cell.addSubview(cell.note)
      cell.badge.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: L("已置顶"))?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
      cell.badge.contentTintColor = Ink.accent
      cell.addSubview(cell.badge)
      cell.addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
          owner: cell, userInfo: nil))
      cell.textField = cell.heading
    }
    cell.loading?.cancel()
    cell.imageView?.image = NSImage(
      systemSymbolName: row.symbol, accessibilityDescription: row.kind)
    cell.badge.isHidden = !row.pinned
    cell.needsLayout = true
    if let path = row.thumbPath, let cache = self?.thumbnails {
      if let image = cache.object(forKey: path as NSString) {
        cell.imageView?.image = image
      } else {
        cell.loading = Task { [weak cell] in
          let bitmap = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)
            else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(
              source, 0,
              [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 64,
              ] as CFDictionary)
          }.value
          guard !Task.isCancelled, let bitmap, let cell else { return }
          let image = NSImage(cgImage: bitmap, size: .zero)
          cache.setObject(image, forKey: path as NSString, cost: bitmap.height * bitmap.bytesPerRow)
          cell.imageView?.image = image
        }
      }
    }
    cell.imageView?.contentTintColor =
      row.kind == "image" ? nil : (row.isLink ? .systemTeal : Ink.accent)
    let title =
      row.kind == "files"
      ? (row.text ?? "").split(separator: "\n").map {
        URL(fileURLWithPath: String($0)).lastPathComponent
      }
      .joined(separator: ", ") : row.shortTitle
    cell.swatch.show(row.kind == "text" ? row.text ?? row.title : "")
    cell.imageView?.isHidden = !cell.swatch.isHidden
    cell.note.stringValue = row.detail
    cell.heading.font = .systemFont(ofSize: 13, weight: .medium)
    cell.heading.attributedStringValue = HistoryListView.highlighted(title.isEmpty ? row.title : title,
      body: row.text, query: self?.query ?? "")
    cell.note.textColor = Ink.muted
    cell.note.font = .systemFont(ofSize: 11.5)
    cell.setAccessibilityLabel(cell.heading.stringValue + " " + row.detail)
    cell.chosen = table.selectedRowIndexes.contains(index)
    return cell
  }
  convenience init() {
    self.init(frame: .zero)
    let column = NSTableColumn(identifier: .init("clip"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.headerView = nil
    table.rowHeight = 54
    table.delegate = self
    table.setDraggingSourceOperationMask(.copy, forLocal: false)
    table.setDraggingSourceOperationMask([], forLocal: true)
    table.writersForRow = { [weak self] row in self?.dragWriters(for: row) ?? [] }
    source.owner = self
    table.style = .plain
    table.allowsMultipleSelection = true
    table.selectionHighlightStyle = .none
    table.setAccessibilityIdentifier("clips.list")
    table.setAccessibilityLabel(L("剪贴板历史"))
    table.setAccessibilityHelp(L("拖动可导出选中的条目"))
    table.intercellSpacing = .init(width: 0, height: 2)
    table.backgroundColor = .clear
    drawsBackground = false
    hasVerticalScroller = true
    documentView = table
  }
  override func tile() {
    super.tile()
    guard documentView === table, table.frame.height < contentSize.height else { return }
    table.setFrameSize(.init(width: table.frame.width, height: contentSize.height))
  }

  func show(_ items: [ClipRow], select id: String? = nil, query: String = "") {
    let queryChanged = self.query != query
    self.query = query
    table.resetSelectionAnchor()
    let prior = rowByID
    rows = items
    rowByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
    snapshot.appendSections([0])
    snapshot.appendItems(items.map(\.id))
    snapshot.reloadItems(
      items.compactMap { item in
        guard let previous = prior[item.id], queryChanged || previous != item else { return nil }
        return item.id
      })
    source.apply(snapshot, animatingDifferences: false)
    tile()
    if !items.isEmpty { select(items.firstIndex { $0.id == id } ?? 0) }
  }
  func select(_ n: Int) {
    guard !rows.isEmpty else { return }
    let i = min(rows.count - 1, max(0, n))
    table.selectRowIndexes([i], byExtendingSelection: false)
    table.setSelectionAnchor(i)
    table.scrollRowToVisible(i)
  }
}

private final class HistoryCell: NSTableCellView {
  var loading: Task<Void, Never>?
  let badge = NSImageView()
  let swatch = ColorSwatch(frame: NSRect(x: 10, y: 13, width: 28, height: 28))
  private var hovered = false { didSet { needsDisplay = true } }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  var chosen = false { didSet { needsDisplay = true } }
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard chosen || hovered else { return }
    (chosen ? Ink.selected : NSColor.labelColor.withAlphaComponent(0.06)).setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 1), xRadius: 8, yRadius: 8).fill()
    guard chosen else { return }
    Ink.accent.setFill()
    NSBezierPath(roundedRect: .init(x: 4, y: 13, width: 3, height: 28), xRadius: 1.5, yRadius: 1.5)
      .fill()
  }
  let heading = caption("")
  let note = caption("", 11)
  override func layout() {
    super.layout()
    badge.frame = .init(x: bounds.width - 28, y: 29, width: 14, height: 14)
    heading.frame = .init(
      x: 50, y: 27, width: max(0, bounds.width - (badge.isHidden ? 64 : 82)), height: 19)
    note.frame = .init(x: 50, y: 8, width: max(0, bounds.width - 64), height: 17)
  }
}
private final class HistoryMarquee: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    Ink.accent.withAlphaComponent(0.14).setFill()
    bounds.fill()
    Ink.accent.withAlphaComponent(0.78).setStroke()
    NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
  }
}

final class HistoryTable: NSTableView {
  func exportWriters() -> [(Int, NSPasteboardWriting)] {
    let exports = selectedRowIndexes.map { row in (row, writersForRow?(row) ?? []) }
    let text = exports.compactMap { _, writers in writers.count == 1 ? writers.first as? NSString : nil }
    if exports.count > 1, let first = exports.first, text.count == exports.count {
      return [(first.0, text.map { $0 as String }.joined(separator: "\n") as NSString)]
    }
    return exports.flatMap { row, writers in writers.map { (row, $0) } }
  }

  var writersForRow: ((Int) -> [NSPasteboardWriting])?
  private(set) var committedClickRow: Int?
  var startDrag: (([NSDraggingItem], NSEvent) -> Void)?
  var modifierSelectionCommitted: (() -> Void)?
  var marqueeCommitted: (() -> Void)?
  var preservesSelectionForDoubleClick: (() -> Bool)?
  private var pendingSingleClick: Timer?
  private var marquee: HistoryMarquee?
  var marqueeRect: NSRect? { marquee?.frame }
  private(set) var selectionAnchor: Int?
  private var rangeCursor: Int?

  func cancelPendingSingleClick() {
    pendingSingleClick?.invalidate()
    pendingSingleClick = nil
  }

  private func sendClickAction(_ action: Selector?, row: Int) {
    committedClickRow = row
    defer { committedClickRow = nil }
    if let action { sendAction(action, to: target) }
  }

  private func handleClick(on row: Int, count: Int) {
    if preservesSelectionForDoubleClick?() == true, numberOfSelectedRows > 1, isRowSelected(row) {
      if count == 2 {
        sendClickAction(doubleAction, row: row)
        return
      }
      if count == 1 {
        let selection = selectedRowIndexes
        let timer = Timer(timeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            self.pendingSingleClick = nil
            guard self.window?.isVisible == true, !self.exporting, self.selectedRowIndexes == selection else { return }
            self.selectRowIndexes([row], byExtendingSelection: false)
            self.sendClickAction(self.action, row: row)
          }
        }
        pendingSingleClick = timer
        RunLoop.main.add(timer, forMode: .common)
        return
      }
    }
    selectRowIndexes([row], byExtendingSelection: false)
    sendClickAction(count == 2 ? doubleAction : action, row: row)
  }

  private func trackSelectedDrag(_ down: NSEvent, clicked: Int) {
    guard let window else { return }
    if !isRowSelected(clicked) { selectRowIndexes([clicked], byExtendingSelection: false) }
    setSelectionAnchor(clicked)
    while let event = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
      let dx = event.locationInWindow.x - down.locationInWindow.x
      let dy = event.locationInWindow.y - down.locationInWindow.y
      if event.type == .leftMouseUp {
        guard hypot(dx, dy) < 4 else { return }
        handleClick(on: clicked, count: down.clickCount)
        return
      }
      guard hypot(dx, dy) >= 4 else { continue }
      let items = exportWriters().map { index, writer in
        let item = NSDraggingItem(pasteboardWriter: writer)
        let rowFrame = rect(ofRow: index)
        let image = NSImage(size: rowFrame.size)
        if let snapshot = bitmapImageRepForCachingDisplay(in: rowFrame) {
          cacheDisplay(in: rowFrame, to: snapshot)
          image.addRepresentation(snapshot)
        }
        item.setDraggingFrame(rowFrame, contents: image)
        return item
      }
      guard !items.isEmpty else { return }
      beganDragging()
      if let startDrag { startDrag(items, down) }
      else { beginDraggingSession(with: items, event: down, source: self) }
      return
    }
  }

  override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? .copy : []
  }
  override func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
    endedDragging()
  }
  func setSelectionAnchor(_ row: Int?) {
    selectionAnchor = row
    rangeCursor = nil
  }

  func resetSelectionAnchor() {
    cancelPendingSingleClick()
    setSelectionAnchor(nil)
  }

  override func selectRowIndexes(_ indexes: IndexSet, byExtendingSelection extend: Bool) {
    cancelPendingSingleClick()
    super.selectRowIndexes(indexes, byExtendingSelection: extend)
    setSelectionAnchor(selectedRow >= 0 ? selectedRow : nil)
  }

  private var anchorRow: Int {
    if let selectionAnchor, (0..<numberOfRows).contains(selectionAnchor) { return selectionAnchor }
    return max(0, selectedRow)
  }

  private func selectRange(to row: Int) {
    let anchor = anchorRow
    let range = min(anchor, row)...max(anchor, row)
    selectRowIndexes(IndexSet(integersIn: range), byExtendingSelection: false)
    selectionAnchor = anchor
    rangeCursor = row
  }

  func extendSelection(by delta: Int) {
    guard numberOfRows > 0 else { return }
    let end = min(numberOfRows - 1, max(0, (rangeCursor ?? anchorRow) + delta))
    selectRange(to: end)
    scrollRowToVisible(end)
  }

  private func updateMarquee(from origin: NSPoint, to point: NSPoint) {
    let rect = NSRect(x: min(origin.x, point.x), y: min(origin.y, point.y),
                      width: max(1, abs(point.x - origin.x)), height: max(1, abs(point.y - origin.y)))
    if let marquee {
      marquee.frame = rect
      marquee.needsDisplay = true
    } else {
      let view = HistoryMarquee(frame: rect)
      view.setAccessibilityElement(false)
      addSubview(view, positioned: .above, relativeTo: nil)
      marquee = view
    }
    let rows = rows(in: rect)
    let hits = IndexSet((rows.location..<NSMaxRange(rows)).filter { self.rect(ofRow: $0).intersects(rect) })
    if hits != selectedRowIndexes { selectRowIndexes(hits, byExtendingSelection: false) }
  }

  private func trackMarquee(_ down: NSEvent, clicked: Int) {
    guard let window else { return }
    let origin = convert(down.locationInWindow, from: nil)
    let previous = selectedRowIndexes
    let previousAnchor = selectionAnchor
    var drag: NSEvent?
    var completed = false
    defer {
      let active = marquee != nil
      marquee?.removeFromSuperview()
      marquee = nil
      if completed && active {
        setSelectionAnchor(selectedRowIndexes.first)
        if !selectedRowIndexes.isEmpty { marqueeCommitted?() }
      } else if active {
        selectRowIndexes(previous, byExtendingSelection: false)
        setSelectionAnchor(previousAnchor)
      }
    }
    while window.isVisible {
      guard let event = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged, .keyDown],
        until: Date().addingTimeInterval(0.04), inMode: .eventTracking, dequeue: true) else {
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return }
        if let drag {
          _ = autoscroll(with: drag)
          updateMarquee(from: origin, to: convert(drag.locationInWindow, from: nil))
        }
        continue
      }
      if event.type == .keyDown {
        if event.keyCode == 53 { return }
        continue
      }
      if event.type == .leftMouseUp {
        if marquee != nil {
          updateMarquee(from: origin, to: convert(event.locationInWindow, from: nil))
          completed = true
        } else if clicked >= 0 {
          // A click in the trailing margin still behaves like a click on the row.
          if down.modifierFlags.contains(.option) {
            selectRowIndexes([clicked], byExtendingSelection: false)
          } else {
            handleClick(on: clicked, count: down.clickCount)
          }
        }
        return
      }
      let dx = event.locationInWindow.x - down.locationInWindow.x
      let dy = event.locationInWindow.y - down.locationInWindow.y
      guard marquee != nil || hypot(dx, dy) >= 4 else { continue }
      drag = event
      if !visibleRect.contains(convert(event.locationInWindow, from: nil)) {
        _ = autoscroll(with: event)
      }
      updateMarquee(from: origin, to: convert(event.locationInWindow, from: nil))
    }
  }

  // Use the initiating event, not global modifier state left by the panel shortcut.
  private(set) var exporting = false
  func beganDragging() {
    cancelPendingSingleClick()
    exporting = true
  }
  func endedDragging() { exporting = false }
  override func mouseDown(with event: NSEvent) {
    cancelPendingSingleClick()
    window?.makeFirstResponder(self)
    guard event.type == .leftMouseDown else { super.mouseDown(with: event); return }
    let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
    let point = convert(event.locationInWindow, from: nil)
    let clicked = row(at: point)
    if flags.contains(.option) {
      trackMarquee(event, clicked: clicked)
      return
    }
    if clicked >= 0 && !flags.intersection([.command, .control, .shift]).isEmpty {
      let before = selectedRowIndexes
      if flags.contains(.shift) {
        selectRange(to: clicked)
      } else {
        if isRowSelected(clicked) { deselectRow(clicked) }
        else { selectRowIndexes([clicked], byExtendingSelection: true) }
        setSelectionAnchor(clicked)
      }
      if selectedRowIndexes != before { modifierSelectionCommitted?() }
      return
    }
    let trailing = clicked >= 0 && point.x >= rect(ofRow: clicked).maxX - 16
    if flags.isEmpty && (clicked < 0 || trailing) {
      trackMarquee(event, clicked: clicked)
      return
    }
    if flags.isEmpty && clicked >= 0 {
      trackSelectedDrag(event, clicked: clicked)
      return
    }
    super.mouseDown(with: event)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    cancelPendingSingleClick()
    let index = row(at: convert(event.locationInWindow, from: nil))
    guard index >= 0 else { return nil }
    guard event.type != .leftMouseDown || !event.modifierFlags.contains(.control) else { return nil }
    if !isRowSelected(index) {
      selectRowIndexes([index], byExtendingSelection: false)
      setSelectionAnchor(index)
    }
    return super.menu(for: event)
  }
}
extension HistoryListView: NSTableViewDelegate {
  func tableViewSelectionDidChange(_ notification: Notification) {
    table.enumerateAvailableRowViews { view, index in
      (view.view(atColumn: 0) as? HistoryCell)?.chosen = self.table.selectedRowIndexes.contains(index)
    }
    changed()
  }
}

private final class DragSource: NSTableViewDiffableDataSource<Int, String> {
  weak var owner: HistoryListView?
  @MainActor @objc func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
    owner?.dragWriters(for: row).first
  }
  @MainActor @objc func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                                 willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
    owner?.table.beganDragging()
  }
  @MainActor @objc func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                                 endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    owner?.table.endedDragging()
  }
}
