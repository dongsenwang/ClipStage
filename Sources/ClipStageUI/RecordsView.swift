// Destructive record operations are separate from reversible history deletion.
import AppKit

extension MainPanel {
  func showRecords() {
    let sheet = NSPanel(
      contentRect: .init(x: 0, y: 0, width: 570, height: 402), styleMask: .titled,
      backing: .buffered,
      defer: false)
    sheet.title = L("记录")
    sheet.contentView = SettingsSurface(frame: .zero)
    let history = HistoryListView()
    history.frame = .init(x: 12, y: 54, width: 546, height: 300)
    let message = caption("从记录删除后无法恢复", 13, .medium)
    message.frame = .init(x: 22, y: 363, width: 510, height: 22)
    let banner = NSView(frame: .init(x: 12, y: 359, width: 546, height: 32))
    banner.wantsLayer = true
    banner.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.12).cgColor
    banner.layer?.cornerRadius = 7
    sheet.contentView?.addSubview(banner)
    sheet.contentView?.addSubview(message)
    func update() {
      do {
        history.show(try store.recordClips())
        message.stringValue = L(history.rows.isEmpty ? "暂无记录" : "从记录删除后无法恢复")
      } catch { report(error) }
    }
    update()
    let bar = stack([
      Button("放出") { [self] in
        if let id = history.selected?.id {
          mutate { try store.promoteFromRecord(id) }
          update()
          message.stringValue = L("记录已恢复")
        }
      },
      Button("彻底删除") { [self] in
        if let id = history.selected?.id, confirm(L("彻底删除？")) {
          mutate { try store.hardDelete(id) }
          update()
        }
      },
      Button("清空记录") { [self] in
        if confirm(L("清空记录？")) {
          mutate { try store.clearRecords() }
          update()
        }
      }, flexibleGap(),
      Button("完成") { [weak sheet] in if let sheet { sheet.sheetParent?.endSheet(sheet, returnCode: .OK) } },
    ])
    for v in bar.arrangedSubviews[1...2] { (v as? NSButton)?.contentTintColor = .systemRed }
    bar.spacing = 8
    bar.translatesAutoresizingMaskIntoConstraints = false
    bar.distribution = .fill
    for view in bar.arrangedSubviews where view is NSButton {
      view.setContentHuggingPriority(.required, for: .horizontal)
    }
    for i in [1, 2] {
      if let button = bar.arrangedSubviews[i] as? NSButton {
        button.attributedTitle = NSAttributedString(
          string: button.title, attributes: [.foregroundColor: NSColor.systemRed])
      }
    }
    sheet.contentView?.addSubview(history)
    sheet.contentView?.addSubview(bar)
    if let root = sheet.contentView {
      NSLayoutConstraint.activate([
        bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
        bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
        bar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        bar.heightAnchor.constraint(equalToConstant: 30),
      ])
    }
    busy = true
    beginSheet(sheet) { [weak self] _ in
      self?.busy = false
      self?.reload()
    }
  }
}
