import AppKit

private final class GroupCard: NSView {
  var danger = false
  override func draw(_ dirtyRect: NSRect) {
    let shape = NSBezierPath(
      roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
    NSColor.controlBackgroundColor.setFill()
    shape.fill()
    (danger ? NSColor.systemRed.withAlphaComponent(0.55) : NSColor.separatorColor).setStroke()
    shape.lineWidth = danger ? 1 : 0.5
    shape.stroke()
  }
}

extension SettingsWindow {
  private func card(_ rows: [NSView], danger: Bool = false) -> NSView {
    let card = GroupCard()
    card.danger = danger
    var contents = [NSView]()
    for (i, row) in rows.enumerated() {
      if i > 0 {
        let rule = NSBox()
        rule.boxType = .separator
        rule.widthAnchor.constraint(equalToConstant: 570).isActive = true
        contents.append(rule)
      }
      contents.append(row)
    }
    let group = stack(contents, vertical: true)
    group.spacing = 6
    group.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(group)
    NSLayoutConstraint.activate([
      card.widthAnchor.constraint(equalToConstant: 600),
      group.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 15),
      group.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -15),
      group.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
      group.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
    ])
    return card
  }
  func assemble(_ rows: [NSView]) {
    let heading = caption(page == 6 ? "开始使用 ClipStage" : Self.pages[page], 20, .semibold)
    let subtitle = caption(
      [
        "自定义历史容量和启动方式", actions.indices.contains(where: { issue(at: $0) != nil }) ? shortcutSummary : "点击组合键重新录制，按 Esc 取消", "选择截图完成后的操作", "控制哪些内容会进入历史", "设置新悬浮窗的显示方式",
        "超限或过期的旧记录将永久删除", "按需授权。未开启自动粘贴时，可用 ⌘V 手动粘贴。",
      ][page], 12)
    subtitle.textColor = Ink.muted
    let head = stack([heading, subtitle], vertical: true)
    head.spacing = 4
    var blocks: [NSView] = [head]
    switch page {
    case 0:
      blocks += [
        card(Array(rows.prefix(4))), card(Array(rows.dropFirst(4).dropLast())), rows.last!,
      ]
    case 2:
      blocks += [
        card(Array(rows.prefix(4))), card(Array(rows.dropFirst(4).dropLast())), rows.last!,
      ]
    case 3:
      blocks += [card(Array(rows.prefix(4))), card(Array(rows.dropFirst(4)))]
    case 5 where rows.count == 6:
      let storage = stack([rows[0], flexibleGap(), rows[3]])
      storage.widthAnchor.constraint(equalToConstant: 570).isActive = true
      blocks.append(card([storage, rows[1], rows[2]]))
      let warning = caption("危险区域", 13, .semibold)
      warning.textColor = .systemRed
      let note = caption("永久删除的内容无法恢复", 12)
      note.textColor = Ink.muted
      let actions = stack([warning, flexibleGap(), rows[4], rows[5]])
      actions.widthAnchor.constraint(equalToConstant: 570).isActive = true
      for case let button as NSButton in rows.suffix(2) {
        button.attributedTitle = NSAttributedString(
          string: button.title, attributes: [.foregroundColor: NSColor.systemRed])
      }
      blocks.append(card([actions, note], danger: true))
    case 6:
      blocks += [card(Array(rows.dropLast())), rows.last!]
    default: blocks.append(card(rows))
    }
    if page != 6 {
      let footer = stack([flexibleGap(), historyButton])
      footer.widthAnchor.constraint(equalToConstant: 600).isActive = true
      blocks.append(footer)
    }
    let body = stack(blocks, vertical: true)
    body.spacing = 13
    body.translatesAutoresizingMaskIntoConstraints = false
    let top = frame.maxY
    let available = (screen ?? cursorScreen())?.visibleFrame
    let desired = ceil(body.fittingSize.height) + 44
    let height = min(desired, max(220, (available?.height ?? 800) - 130))
    let root = SettingsSurface(frame: NSRect(x: 0, y: 0, width: 640, height: desired))
    root.addSubview(body)
    NSLayoutConstraint.activate([
      body.centerXAnchor.constraint(equalTo: root.centerXAnchor),
      body.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
    ])
    if desired > height {
      let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: height))
      scroll.hasVerticalScroller = true
      scroll.documentView = root
      scroll.contentView.scroll(to: .init(x: 0, y: desired - height))
      contentView = scroll
    } else {
      contentView = root
    }
    contentMinSize = NSSize(width: 640, height: height)
    setContentSize(NSSize(width: 640, height: height))
    if let area = available {
      setFrameOrigin(.init(x: frame.minX, y: max(area.minY, min(top, area.maxY) - frame.height)))
    }
    root.layoutSubtreeIfNeeded()
  }
}
