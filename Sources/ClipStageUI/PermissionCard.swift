import AppKit
import ClipStageKit

@MainActor final class PermissionDragTile: NSView, NSDraggingSource {
  var didDrop: () -> Void = {}
  let canDrag = Bundle.main.bundleURL.pathExtension.lowercased() == "app"
  private let appIcon: NSImage = {
    if let url = Bundle.main.url(forResource: "ClipStage", withExtension: "icns"),
       let image = NSImage(contentsOf: url) { return image }
    // SwiftPM self-tests run outside an application bundle.
    if Bundle.main.bundleURL.pathExtension != "app",
       let image = NSImage(contentsOfFile: "Resources/Brand/AppIcon.svg") { return image }
    return NSApp.applicationIconImage
  }()
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 10
    layer?.borderWidth = 1
    let icon = NSImageView(image: appIcon)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.frame = NSRect(x: 12, y: 8, width: 28, height: 28)
    let name = caption("ClipStage", 16, .semibold)
    name.frame = NSRect(x: 50, y: 10, width: 118, height: 24)
    addSubview(icon)
    addSubview(name)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityIdentifier("permission.dragTile")
    setAccessibilityLabel(canDrag ? L("拖动 ClipStage 到权限列表") : "ClipStage")
    setAccessibilityHelp(L(canDrag ? "拖到系统设置列表，再打开对应权限" : "当前未运行应用包，无法拖拽，请打开系统设置"))
    setAccessibilityEnabled(canDrag)
  }
  required init?(coder: NSCoder) { nil }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    layer?.borderColor = NSColor.separatorColor.cgColor
  }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  override var mouseDownCanMoveWindow: Bool { false }
  override func mouseDown(with event: NSEvent) {}
  func payload() -> NSPasteboardItem {
    let item = NSPasteboardItem()
    item.setString(Bundle.main.bundleURL.absoluteString, forType: .fileURL)
    return item
  }
  override func mouseDragged(with event: NSEvent) {
    guard canDrag else { return }
    let item = NSDraggingItem(pasteboardWriter: payload())
    item.setDraggingFrame(NSRect(x: 12, y: 8, width: 28, height: 28), contents: appIcon)
    beginDraggingSession(with: [item], event: event, source: self)
  }
  func finishDrop(_ operation: NSDragOperation) {
    if !operation.isEmpty { didDrop() }
  }
  func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
    finishDrop(operation)
  }
  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? .copy : []
  }
}

@MainActor package final class PermissionCard: NSPanel {
  private static var active: PermissionCard?
  private let granted: () -> Bool
  private var timer: Timer?
  private var dockAttempts = 0
  private(set) var checking = false
  let arrow = NSImageView()
  let message = caption("", 13, .medium)
  let settingsButton = Button("打开系统设置") {}
  let tile = PermissionDragTile(frame: NSRect(x: 56, y: 14, width: 396, height: 44))
  private var trackSettings = false
  private var sawSettings = false
  package override var canBecomeKey: Bool { false }
  package override var canBecomeMain: Bool { false }

  package static func open(_ permission: Perm) {
    active?.close()
    guard NSWorkspace.shared.open(permission.settingsURL), !permission.isGranted else { return }
    let card = PermissionCard(permission) { permission.isGranted }
    active = card
    card.trackSettings = true
    card.present()
  }
  init(_ permission: Perm, granted: @escaping () -> Bool) {
    self.granted = granted
    super.init(contentRect: NSRect(x: 0, y: 0, width: 468, height: Bundle.main.bundleURL.pathExtension.lowercased() == "app" ? 114 : 148),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    level = .floating
    isFloatingPanel = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    hidesOnDeactivate = false
    isMovableByWindowBackground = true
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    let root = surface(18)
    contentView = root
    tile.didDrop = { [weak self] in self?.close() }
    let extra: CGFloat = tile.canDrag ? 0 : 34
    tile.frame.origin.y += extra
    arrow.image = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: nil)
    arrow.setAccessibilityElement(false)
    arrow.symbolConfiguration = .init(pointSize: 18, weight: .medium)
    arrow.contentTintColor = .systemBlue
    arrow.frame = NSRect(x: 56, y: 72 + extra, width: 22, height: 22)
    let prompt = permission == .screenRecording
      ? "将 ClipStage 拖到上方列表以允许录屏" : "将 ClipStage 拖到上方列表以允许辅助功能"
    message.stringValue = L(tile.canDrag ? prompt : "当前未运行应用包，无法拖拽，请打开系统设置")
    settingsButton.run = { NSWorkspace.shared.open(permission.settingsURL) }
    settingsButton.frame = NSRect(x: 56, y: 12, width: 396, height: 28)
    settingsButton.setAccessibilityElement(true)
    settingsButton.setAccessibilityIdentifier("permission.openSettings")
    settingsButton.setAccessibilityHelp(L(permission == .screenRecording ? "屏幕录制" : "辅助功能"))
    settingsButton.isHidden = tile.canDrag
    settingsButton.setAccessibilityElement(!tile.canDrag)
    message.alignment = .left
    message.frame = NSRect(x: 84, y: 71 + extra, width: 368, height: 24)
    let dismiss = tool("xmark.circle.fill", "关闭") { [weak self] in self?.close() }
    dismiss.frame = NSRect(x: 14, y: 22 + extra, width: 28, height: 28)
    for view in [arrow, message, tile, dismiss, settingsButton] as [NSView] { root.addSubview(view) }
  }
  func present(dock: Bool = true) {
    timer?.invalidate()
    if let area = cursorScreen()?.visibleFrame ?? NSScreen.main?.visibleFrame {
      setFrameOrigin(.init(x: area.midX - frame.width / 2, y: area.minY + area.height * 0.16))
    }
    dockAttempts = dock ? 3 : 0
    guard !granted() else { close(); return }
    dockIfPossible()
    orderFrontRegardless()
    checking = true
    let next = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self else { timer.invalidate(); return }
        self.check()
      }
    }
    next.tolerance = 0.2
    timer = next
    RunLoop.main.add(next, forMode: .common)
  }
  private func check() {
    if granted() { close(); return }
    if trackSettings {
      let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences"
      if front { sawSettings = true }
      if sawSettings && (!front || !Self.settingsWindowIsVisible()) { close(); return }
    }
    dockIfPossible()
  }
  private static func settingsWindowIsVisible() -> Bool {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first,
          let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return false }
    return windows.contains { $0[kCGWindowOwnerPID as String] as? Int32 == app.processIdentifier &&
      $0[kCGWindowLayer as String] as? Int == 0 }
  }
  private func dockIfPossible() {
    guard dockAttempts > 0 else { return }
    dockAttempts -= 1
    guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first,
      let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] else { return }
    let candidates = windows.compactMap { info -> CGRect? in
      guard info[kCGWindowOwnerPID as String] as? Int32 == process.processIdentifier,
            info[kCGWindowLayer as String] as? Int == 0,
            let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
      return CGRect(dictionaryRepresentation: bounds)
    }
    guard let target = Self.dockFrame(windows: candidates, mainHeight: CGDisplayBounds(CGMainDisplayID()).height,
      areas: NSScreen.screens.map { $0.visibleFrame }, size: frame.size) else { return }
    setFrameOrigin(target.origin)
    dockAttempts = 0
  }

  nonisolated static func dockFrame(windows: [CGRect], mainHeight: CGFloat, areas: [CGRect], size: CGSize) -> CGRect? {
    // Quartz uses the top left of the primary display, independent of screen enumeration.
    let candidates = windows.filter { $0.width >= 32 && $0.height >= 32 && !$0.isInfinite }
    guard let window = candidates.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
    let cocoa = CGRect(x: window.minX, y: mainHeight - window.maxY, width: window.width, height: window.height)
    func overlap(_ area: CGRect) -> CGFloat {
      let part = area.intersection(cocoa)
      return part.isNull ? 0 : part.width * part.height
    }
    guard let area = areas.max(by: { overlap($0) < overlap($1) }), overlap(area) > 0 else { return nil }
    let x = max(area.minX, min(cocoa.midX - size.width / 2, area.maxX - size.width))
    let y = max(area.minY, min(cocoa.minY - size.height - 8, area.maxY - size.height))
    return CGRect(origin: CGPoint(x: x, y: y), size: size)
  }
  package override func close() {
    timer?.invalidate()
    timer = nil
    checking = false
    if Self.active === self { Self.active = nil }
    super.close()
  }
}
