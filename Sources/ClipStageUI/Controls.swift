// Shared native controls and screen-relative placement.
import AppKit
import ClipStageCore
import ClipStageStore
import os

@MainActor func clipStageAppIcon() -> NSImage {
  if let url = Bundle.main.url(forResource: "ClipStage", withExtension: "icns"),
     let image = NSImage(contentsOf: url) { return image }
  // SwiftPM self-tests run outside an application bundle.
  if Bundle.main.bundleURL.pathExtension != "app",
     let image = NSImage(contentsOfFile: "Resources/Brand/AppIcon.svg") { return image }
  return NSApplication.shared.applicationIconImage
}
@MainActor package func report(_ error: Error) {
  Logger(subsystem: "app.clipstage.mac", category: "app").error(
    "Operation failed: \(error.localizedDescription,privacy:.private)")
  let alert = NSAlert()
  alert.messageText = L(error is Store.RecordCleanupFailure ? "记录已清空，但回收存储空间失败" : "操作失败")
  alert.informativeText = error.localizedDescription
  alert.runModal()
}
@MainActor package func confirm(_ title: String) -> Bool {
  let alert = NSAlert()
  alert.messageText = title
  alert.addButton(withTitle: L("取消"))
  alert.addButton(withTitle: L("确认"))
  return alert.runModal() == .alertSecondButtonReturn
}
@MainActor package final class Button: NSButton {
  var run: () -> Void = {}
  var languageKey = ""
  private var hint: (title: String, detail: String?, shortcut: String?)?
  func setToolHint(_ title: String, detail: String? = nil, shortcut: String? = nil) {
    hint = (title, detail, shortcut)
    toolTip = ToolHints.text(title, detail: detail, shortcut: shortcut)
  }
  func primaryStyle() {
    isBordered = false
    wantsLayer = true
    layer?.cornerRadius = 13
    layer?.backgroundColor = NSColor.controlAccentColor.cgColor
    contentTintColor = .white
    font = .systemFont(ofSize: 13, weight: .semibold)
    heightAnchor.constraint(equalToConstant: 26).isActive = true
    widthAnchor.constraint(greaterThanOrEqualToConstant: max(64, intrinsicContentSize.width + 22))
      .isActive = true
  }
  var accentOpacity: CGFloat = 0 { didSet { highlightTool() } }
  private var hovering = false
  private var hoverArea: NSTrackingArea?
  package override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea {
      removeTrackingArea(hoverArea)
      self.hoverArea = nil
    }
    guard !isBordered, imagePosition == .imageOnly else { return }
    let area = NSTrackingArea(
      rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways], owner: self,
      userInfo: nil)
    addTrackingArea(area)
    hoverArea = area
  }
  package override func mouseEntered(with event: NSEvent) {
    hovering = true
    highlightTool()
    super.mouseEntered(with: event)
  }
  package override func mouseExited(with event: NSEvent) {
    hovering = false
    highlightTool()
    super.mouseExited(with: event)
  }
  package override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    highlightTool()
  }
  private func highlightTool() {
    guard !isBordered, imagePosition == .imageOnly else { return }
    wantsLayer = true
    layer?.cornerRadius = 6
    layer?.cornerCurve = .continuous
    layer?.backgroundColor =
      (accentOpacity > 0
      ? NSColor.controlAccentColor.withAlphaComponent(accentOpacity)
      : NSColor.labelColor.withAlphaComponent(hovering && isEnabled ? 0.06 : 0)).cgColor
  }

  @objc private func relabel() {
    if let hint { toolTip = ToolHints.text(hint.title, detail: hint.detail, shortcut: hint.shortcut) }
    if languageKey.isEmpty { return }
    if imagePosition != .imageOnly { title = L(languageKey) }
    setAccessibilityLabel(L(languageKey))
  }
  package convenience init(_ title: String, _ action: @escaping () -> Void) {
    self.init(frame: .zero)
    languageKey = title
    NotificationCenter.default.addObserver(
      self, selector: #selector(relabel), name: Language.changed, object: nil)
    self.title = L(title)
    if !title.isEmpty {
      setAccessibilityIdentifier("action." + title)
      setAccessibilityLabel(L(title))
    }
    run = action
    bezelStyle = .rounded
    target = self
    self.action = #selector(fire)
    sizeToFit()
  }
  @objc func fire() { run() }
}
@MainActor func stack(_ views: [NSView], vertical: Bool = false) -> NSStackView {
  let view = NSStackView(views: views)
  view.orientation = vertical ? .vertical : .horizontal
  view.spacing = vertical ? 16 : 8
  view.alignment = vertical ? .leading : .centerY
  return view
}
@MainActor func surface(_ radius: CGFloat) -> PanelSurface {
  let view = PanelSurface()
  view.material = .hudWindow
  view.blendingMode = .behindWindow
  view.state = .active
  view.wantsLayer = true
  view.layer?.cornerRadius = radius
  view.layer?.cornerCurve = .continuous
  view.layer?.masksToBounds = true
  view.updateBorder()
  return view
}
@MainActor func cursorScreen() -> NSScreen? {
  NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
}
@MainActor func place(_ window: NSWindow) {
  guard let frame = cursorScreen()?.visibleFrame else { return }
  window.setFrameOrigin(
    .init(
      x: frame.midX - window.frame.width / 2,
      y: frame.minY + (frame.height - window.frame.height) * 0.62))
}
extension ClipRow {
  var shortTitle: String {
    if isLink, let link = LinkTitle.short(text ?? title) { return link }
    return String((text ?? title).prefix(180).split(whereSeparator: { $0.isNewline }).first ?? title[...])
      .trimmingCharacters(in: .whitespaces)
  }
  var symbol: String {
    switch kind {
    case "files": return "folder"
    case "image": return "photo"
    default: return isLink ? "link" : "doc.on.doc"
    }
  }
  var isLink: Bool { HistoryScope.isLink(title) }
  @MainActor var detail: String {
    let time =
      abs(Date().timeIntervalSince1970 - lastCopiedAt) < 1
      ? L("刚刚")
      : Language.relative.localizedString(
        for: Date(timeIntervalSince1970: lastCopiedAt), relativeTo: Date())
    return [sourceBundle?.split(separator: ".").last.map(String.init), time, "×\(copyCount)"]
      .compactMap { $0 }
      .joined(separator: "  ·  ")
  }
}

@MainActor func flexibleGap() -> NSView {
  let gap = NSView()
  gap.setContentHuggingPriority(.init(1), for: .horizontal)
  gap.setContentCompressionResistancePriority(.init(1), for: .horizontal)
  gap.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
  return gap
}
@MainActor func toolbarDivider() -> NSView {
  let line = NSBox()
  line.boxType = .separator
  line.heightAnchor.constraint(equalToConstant: 16).isActive = true
  line.widthAnchor.constraint(equalToConstant: 1).isActive = true
  return line
}
@MainActor final class PanelSurface: NSVisualEffectView {
  var strokeOpacity: CGFloat = 0.12 { didSet { updateBorder() } }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateBorder()
  }
  func updateBorder() {
    let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    layer?.borderWidth = 1
    layer?.borderColor =
      (dark
      ? NSColor.white.withAlphaComponent(strokeOpacity) : NSColor.black.withAlphaComponent(0.08))
      .cgColor
  }
}
final class CenteredClip: NSClipView {
  override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
    var result = super.constrainBoundsRect(proposedBounds)
    guard let doc = documentView else { return result }
    if result.width > doc.frame.width { result.origin.x = doc.frame.midX - result.width / 2 }
    if result.height > doc.frame.height { result.origin.y = doc.frame.midY - result.height / 2 }
    return result
  }
}
extension ClipRow {
  var codeStyle: Bool {
    let id = sourceBundle?.lowercased() ?? ""
    return ["terminal", "iterm", "wezterm", "ghostty", "alacritty", "vscode", "xcode", "jetbrains"]
      .contains { id.contains($0) }
  }
}

extension NSPanel {
  static var clipPanelStyle: NSWindow.StyleMask {
    [.nonactivatingPanel, .titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
  }
  func useCompactTitlebar(_ identifier: String) {
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    toolbarStyle = .unifiedCompact
    toolbar = NSToolbar(identifier: .init(identifier))
    titlebarSeparatorStyle = .none
  }
}
