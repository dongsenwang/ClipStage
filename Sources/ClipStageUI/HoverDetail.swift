import AppKit
import ClipStageStore

// Only the pointer requests this surface. It never changes the table's paste target.
@MainActor final class HoverDetail: NSResponder {
  weak var owner: MainPanel?
  private var pending: Timer?
  private var candidate: String?
  private(set) var detail: NSPanel?
  private(set) var body: DetailScroll?
  init(_ owner: MainPanel) {
    self.owner = owner
    super.init()
  }
  required init?(coder: NSCoder) { nil }
  func track(_ view: NSView) {
    view.addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
        owner: self, userInfo: nil))
  }
  override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseMoved(with event: NSEvent) {
    guard let owner, !owner.quickLookActive, owner.isVisible, owner.attachedSheet == nil else { return }
    if let detail, event.window === detail {
      pending?.invalidate()
      return
    }
    let table = owner.list.table
    let i = table.row(at: table.convert(event.locationInWindow, from: nil))
    let row =
      owner.mini != nil
      ? owner.current : (owner.list.rows.indices.contains(i) ? owner.list.rows[i] : nil)
    guard let row else {
      dismiss()
      return
    }
    if candidate == row.id, detail != nil {
      pending?.invalidate()
      return
    }
    if candidate == row.id, pending?.isValid == true { return }
    dismiss()
    candidate = row.id
    pending = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.present(row) }
    }
  }
  override func mouseExited(with event: NSEvent) {
    pending?.invalidate()
    guard detail != nil else {
      candidate = nil
      return
    }
    pending = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.dismiss() }
    }
  }
  func dismiss() {
    pending?.invalidate()
    pending = nil
    candidate = nil
    if let detail {
      (body?.documentView as? FilePreview)?.clear()
      detail.parent?.removeChildWindow(detail)
      detail.orderOut(nil)
    }
    detail = nil
    body = nil
  }
  func present(_ row: ClipRow) {
    guard let owner, !owner.quickLookActive, owner.isVisible, owner.attachedSheet == nil,
      owner.list.rows.contains(where: { $0.id == row.id }), let area = owner.screen?.visibleFrame
    else { return }
    dismiss()
    let mini = owner.mini != nil
    let list = owner.list
    let edge = owner.convertToScreen(list.convert(list.bounds, to: nil)).maxX
    let width = min(area.width, max(260, mini ? 516 : owner.frame.maxX - edge - 16))
    let height = min(area.height, max(150, mini ? 400 : owner.frame.height - 138))
    guard width >= 200, height >= 100 else { return }
    var x = mini ? owner.frame.maxX + 6 : edge + 8
    if mini && x + width > area.maxX { x = owner.frame.minX - width - 6 }
    let y = mini ? owner.frame.maxY - height : owner.frame.minY + 68
    let rect = CGRect(
      x: max(area.minX, min(area.maxX - width, x)), y: max(area.minY, min(area.maxY - height, y)),
      width: width, height: height)
    let panel = NSPanel(
      contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.allowsToolTipsWhenApplicationIsInactive = true
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = owner.level
    let root = surface(12)
    root.strokeOpacity = 0.14
    panel.hasShadow = true
    panel.contentView = root
    let heading = caption("详细预览", 13, .semibold)
    heading.frame = NSRect(x: 16, y: height - 31, width: 96, height: 20)
    let info = caption("", 12)
    info.textColor = Ink.muted
    info.stringValue = row.detail
    info.frame = NSRect(x: 116, y: height - 31, width: width - 168, height: 20)
    let open = tool("macwindow.badge.plus", "在新视窗中打开") { [weak self, weak owner] in
      self?.dismiss()
      owner?.viewer(row)
    }
    open.frame = NSRect(x: width - 39, y: height - 36, width: 28, height: 28)
    let scroll = DetailScroll(frame: NSRect(x: 0, y: 0, width: width, height: height - 44))
    let assets =
      (row.kind == "image" || row.kind == "rtf" || row.kind == "files")
      ? (try? owner.store.assets(for: row.id)) ?? [] : []
    scroll.display(row, assets: assets, board: owner.poller.board)
    scroll.text.isSelectable = false
    [heading, info, open, scroll].forEach { root.addSubview($0) }
    let line = NSBox(frame: .init(x: 0, y: height - 44, width: width, height: 0.5))
    line.boxType = .separator
    root.addSubview(line)
    track(root)
    candidate = row.id
    detail = panel
    body = scroll
    owner.addChildWindow(panel, ordered: .above)
    panel.orderFrontRegardless()
  }
}
