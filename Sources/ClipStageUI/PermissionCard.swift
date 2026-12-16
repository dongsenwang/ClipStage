import AppKit
import ClipStageKit

@MainActor final class PermissionDragTile: NSView, NSDraggingSource {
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
    layer?.cornerRadius = 14
    let icon = NSImageView(image: appIcon)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.frame = NSRect(x: 14, y: 8, width: 48, height: 48)
    let name = caption("ClipStage", 16, .semibold)
    name.frame = NSRect(x: 76, y: 21, width: 118, height: 24)
    addSubview(icon)
    addSubview(name)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(L("拖动 ClipStage 到权限列表"))
  }
  required init?(coder: NSCoder) { nil }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor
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
    guard Bundle.main.bundleURL.pathExtension == "app" else { return }
    let item = NSDraggingItem(pasteboardWriter: payload())
    item.setDraggingFrame(NSRect(x: 14, y: 8, width: 48, height: 48), contents: appIcon)
    beginDraggingSession(with: [item], event: event, source: self)
  }
  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? .copy : []
  }
}

@MainActor final class PermissionCard: NSPanel {
  private static var active: PermissionCard?
  private let granted: () -> Bool
  private var timer: Timer?
  private var dockAttempts = 0
  private(set) var checking = false
  let tile = PermissionDragTile(frame: NSRect(x: 100, y: 16, width: 200, height: 64))
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  static func open(_ permission: Perm) {
    active?.close()
    guard NSWorkspace.shared.open(permission.settingsURL), !permission.isGranted else { return }
    let card = PermissionCard(permission) { permission.isGranted }
    active = card
    card.present()
  }
  init(_ permission: Perm, granted: @escaping () -> Bool) {
    self.granted = granted
    super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 164),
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
    let root = surface(20)
    contentView = root
    let arrow = NSImageView(image: NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: nil)!)
    arrow.symbolConfiguration = .init(pointSize: 26, weight: .medium)
    arrow.contentTintColor = .systemBlue
    arrow.frame = NSRect(x: 180, y: 122, width: 40, height: 34)
    let message = caption(permission == .screenRecording
      ? "将 ClipStage 拖到上方列表以允许录屏" : "将 ClipStage 拖到上方列表以允许辅助功能", 13, .medium)
    message.alignment = .center
    message.frame = NSRect(x: 6, y: 90, width: 388, height: 24)
    let dismiss = tool("xmark.circle.fill", "关闭") { [weak self] in self?.close() }
    dismiss.frame = NSRect(x: 12, y: 122, width: 28, height: 28)
    for view in [arrow, message, tile, dismiss] as [NSView] { root.addSubview(view) }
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
    dockIfPossible()
  }
  private func dockIfPossible() {
    guard dockAttempts > 0 else { return }
    dockAttempts -= 1
    guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first,
      let top = NSScreen.screens.first?.frame.maxY,
      let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] else { return }
    for info in windows where info[kCGWindowOwnerPID as String] as? Int32 == process.processIdentifier {
      guard info[kCGWindowLayer as String] as? Int == 0,
        let bounds = info[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 300, rect.height > 200 else { continue }
      let bottom = top - rect.maxY
      guard let area = NSScreen.screens.first(where: {
        $0.frame.contains(CGPoint(x: rect.midX, y: top - rect.midY))
      })?.visibleFrame else { continue }
      setFrameOrigin(.init(x: max(area.minX, min(rect.midX - frame.width/2, area.maxX - frame.width)),
        y: max(area.minY, min(bottom - frame.height - 8, area.maxY - frame.height))))
      dockAttempts = 0
      return
    }
  }
  override func close() {
    timer?.invalidate()
    timer = nil
    checking = false
    if Self.active === self { Self.active = nil }
    super.close()
  }
}
