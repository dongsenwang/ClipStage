import AppKit
import ClipStageKit

// Reuse the live selection. Only detached viewers own a snapshot of the original payload.
@MainActor final class MiniPanel: NSView {
  unowned let panel: MainPanel
  let preview = Button("") {}
  private let excerpt = NSTextField(wrappingLabelWithString: "")
  let files = FilePreview(frame: .zero)
  let position = caption("", 11, .medium)
  let source = caption("", 11.5, .medium)
  let separator = NSBox()
  lazy var above = tool("macwindow.on.rectangle", "主面板置顶") { [weak self] in
    self?.panel.toggleAbove()
  }
  lazy var pasteButton = Button("粘贴 ↩") { [weak self] in
    guard let self, panel.current != nil else { return }
    panel.list.select(panel.list.table.selectedRow)
    panel.paste()
  }
  lazy var previous = tool("chevron.left", "上一条") { [weak self] in self?.step(-1) }
  lazy var next = tool("chevron.right", "下一条") { [weak self] in self?.step(1) }
  init(_ panel: MainPanel) {
    self.panel = panel
    super.init(frame: .zero)
    files.board = panel.poller.board
    panel.allowsToolTipsWhenApplicationIsInactive = true
    autoresizingMask = [.width, .height]
    let expand = tool("arrow.up.left.and.arrow.down.right", "展开主面板") { [weak panel] in
      panel?.toggleMini()
    }
    panel.hoverDetail.track(preview)
    preview.run = { [weak panel] in panel?.openViewer() }
    preview.setAccessibilityIdentifier("mini.preview")
    preview.isBordered = false
    preview.imageScaling = .scaleProportionallyUpOrDown
    source.textColor = Ink.muted
    separator.boxType = .separator
    addSubview(separator)
    addSubview(source)
    position.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    preview.alignment = .left
    preview.cell?.wraps = true
    preview.lineBreakMode = .byWordWrapping
    preview.font = .preferredFont(forTextStyle: .body)
    position.textColor = Ink.muted
    pasteButton.setAccessibilityIdentifier("mini.paste")
    pasteButton.toolTip = L("粘贴当前条目")
    pasteButton.setAccessibilityHelp(L("粘贴当前条目"))
    let bar = stack([previous, position, next, pasteButton, above, expand])
    bar.spacing = 4
    addSubview(bar)
    bar.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
      bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
      bar.heightAnchor.constraint(equalToConstant: 28),
    ])
    bar.distribution = .equalSpacing
    position.setContentHuggingPriority(.required, for: .horizontal)
    excerpt.textColor = .labelColor
    excerpt.font = .systemFont(ofSize: 13.5)
    excerpt.lineBreakMode = .byWordWrapping
    excerpt.maximumNumberOfLines = 6
    addSubview(excerpt)
    addSubview(preview)
    addSubview(files)
    wantsLayer = true
    layer?.backgroundColor = Ink.rail.cgColor
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    layer?.backgroundColor = Ink.rail.cgColor
  }
  required init?(coder: NSCoder) { nil }
  override func layout() {
    super.layout()
    source.lineBreakMode = .byTruncatingTail
    source.frame = .init(x: 80, y: bounds.height - 27, width: bounds.width - 92, height: 16)
    separator.frame = .init(x: 0, y: 41, width: bounds.width, height: 0.5)
    preview.frame = .init(x: 12, y: 50, width: bounds.width - 24, height: bounds.height - 90)
    files.frame = preview.frame
    excerpt.frame = preview.frame
  }
  func step(_ delta: Int) {
    let index = panel.list.table.selectedRow + delta
    guard panel.list.rows.indices.contains(index) else { return }
    panel.list.select(index)
    if !panel.showingMarks { syncClipboard() }
  }

  func syncClipboard() {
    guard let row = panel.current else { return }
    do {
      let assets = try panel.store.assets(for: row.id)
      guard PasteboardWriter.write(assets, to: panel.poller.board, markSource: !panel.showingMarks) else {
        throw CocoaError(.fileWriteUnknown)
      }
      panel.toast.show(L("当前条目已复制"), near: panel)
    } catch { report(error) }
  }
  func refresh() {
    source.stringValue =
      panel.current.map { row in
        L(row.kind == "files" ? "文件" : row.kind == "image" ? "图片" : row.isLink ? "链接" : "文本")
          + "   ·   " + row.detail
      } ?? L("预览")
    let i = panel.list.table.selectedRow
    let total = panel.list.rows.count
    position.stringValue = "\(max(0,i + 1)) / \(total)"
    previous.isEnabled = i > 0
    next.isEnabled = i >= 0 && i + 1 < total
    files.isHidden = panel.current?.kind != "files"
    preview.isHidden = !files.isHidden
    if let row = panel.current, row.kind == "files" {
      files.display(row, assets: (try? panel.store.assets(for: row.id)) ?? [])
    } else {
      files.clear()
    }
    preview.image = panel.workspace.photo.image
    preview.alignment = preview.image == nil ? .left : .center
    preview.imagePosition = preview.image == nil ? .noImage : .imageOnly
    let label: String
    if let row = panel.current {
      if row.kind == "files" {
        label = (row.text ?? "").split(separator: "\n").prefix(4).map {
          URL(fileURLWithPath: String($0)).lastPathComponent
        }.joined(separator: "\n")
      } else {
        let value = row.text ?? row.title
        let prefix = value.prefix(98)
        label = String(prefix) + (prefix.endIndex < value.endIndex ? "…" : "")
      }
    } else {
      label = panel.workspace.hint.stringValue
    }
    preview.title = ""
    excerpt.stringValue = label
    excerpt.isHidden = preview.image != nil || !files.isHidden
    preview.isEnabled = panel.current != nil
    pasteButton.isEnabled = panel.current != nil
    pasteButton.isHidden = panel.pasteTrigger != .confirm
    preview.setToolHint("在新视窗中打开")
    preview.setAccessibilityLabel(L("在新视窗中打开") + " " + label)
  }
}

extension MainPanel {
  func toggleAbove() {
    staysAbove.toggle()
    updateLevel()
  }
  func updateLevel() {
    let active = staysAbove
    level = active || mini == nil ? .floating : .normal
    collectionBehavior =
      active
      ? [.stationary, .canJoinAllSpaces, .fullScreenAuxiliary]
      : [.stationary, .moveToActiveSpace, .fullScreenAuxiliary]
    for button in [workspace.above, mini?.above].compactMap({ $0 }) {
      button.languageKey = active ? "取消主面板置顶" : "主面板置顶"
      button.image = NSImage(
        systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: nil)
      button.accentOpacity = active ? 0.16 : 0
      button.contentTintColor = active ? Ink.accent : .labelColor
      button.setToolHint(button.languageKey, detail: "切换主面板的浮动层级", shortcut: "⇧⌘P")
      button.setAccessibilityLabel(L(button.languageKey))
    }
  }
  func toggleMini(restoringPreview: Bool = true) {
    hoverDetail.dismiss()
    let anchor = CGPoint(x: frame.minX, y: frame.maxY)
    let size: NSSize
    if let mini {
      mini.files.clear()
      mini.removeFromSuperview()
      self.mini = nil
      maxSize = regularMaximum
      minSize = regularMinimum
      size = regularSize

    } else {
      regularSize = frame.size
      regularMinimum = minSize
      regularMaximum = maxSize
      closeQuickLook(focus: false)
      workspace.first = nil
      list.select(list.table.selectedRow)
      workspace.update()
      makeFirstResponder(nil)
      workspace.files.clear()
      workspace.removeFromSuperview()
      size = .init(width: 284, height: 196)
      minSize = size
      maxSize = .init(width: 500, height: 420)
      let view = MiniPanel(self)
      mini = view
      view.frame = contentView?.bounds ?? .zero
      contentView?.addSubview(view)
      view.refresh()
    }
    var rect = NSRect(
      x: anchor.x, y: anchor.y - size.height, width: size.width, height: size.height)
    if let area = screen?.visibleFrame {
      rect.origin.x = max(area.minX, min(rect.minX, area.maxX - size.width))
      rect.origin.y = max(area.minY, min(rect.minY, area.maxY - size.height))
    }
    setFrame(rect, display: true)
    if mini == nil, let root = contentView {
      workspace.frame = root.bounds
      root.addSubview(workspace)
      if restoringPreview { workspace.update() }
    }
    updateLevel()
    if let mini, isVisible { mini.syncClipboard() }
    if restoringPreview, mini == nil, isVisible { makeFirstResponder(search) }
  }
  @objc func openViewer() {
    guard let row = current else { return }
    viewer(row)
  }
}
