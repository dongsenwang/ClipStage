import AppKit
import ClipStageKit

@MainActor final class PermissionDragTile: NSView, NSDraggingSource {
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
    setAccessibilityIdentifier("permission.dragTile")
    setAccessibilityLabel(canDrag ? L("拖动 ClipStage 到权限列表") : "ClipStage")
    setAccessibilityHelp(L(canDrag ? "拖到系统设置列表，再打开对应权限" : "当前未运行应用包，无法拖拽，请打开系统设置"))
    setAccessibilityEnabled(canDrag)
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
    guard canDrag else { return }
    let item = NSDraggingItem(pasteboardWriter: payload())
    item.setDraggingFrame(NSRect(x: 14, y: 8, width: 48, height: 48), contents: appIcon)
    beginDraggingSession(with: [item], event: event, source: self)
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
  let tile = PermissionDragTile(frame: NSRect(x: 100, y: 54, width: 200, height: 64))
  package override var canBecomeKey: Bool { false }
  package override var canBecomeMain: Bool { false }

  package static func open(_ permission: Perm) {
    active?.close()
    guard NSWorkspace.shared.open(permission.settingsURL), !permission.isGranted else { return }
    let card = PermissionCard(permission) { permission.isGranted }
    active = card
    card.present()
  }
  init(_ permission: Perm, granted: @escaping () -> Bool) {
    self.granted = granted
    super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 202),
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
    arrow.image = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: nil)
    arrow.setAccessibilityElement(false)
    arrow.symbolConfiguration = .init(pointSize: 26, weight: .medium)
    arrow.contentTintColor = .systemBlue
    arrow.frame = NSRect(x: 180, y: 160, width: 40, height: 34)
    let prompt = permission == .screenRecording
      ? "将 ClipStage 拖到上方列表以允许录屏" : "将 ClipStage 拖到上方列表以允许辅助功能"
    message.stringValue = L(tile.canDrag ? prompt : "当前未运行应用包，无法拖拽，请打开系统设置")
    settingsButton.run = { NSWorkspace.shared.open(permission.settingsURL) }
    settingsButton.frame = NSRect(x: 90, y: 10, width: 220, height: 32)
    settingsButton.setAccessibilityElement(true)
    settingsButton.setAccessibilityIdentifier("permission.openSettings")
    settingsButton.setAccessibilityHelp(L(permission == .screenRecording ? "屏幕录制" : "辅助功能"))
    message.alignment = .center
    message.frame = NSRect(x: 6, y: 128, width: 388, height: 24)
    let dismiss = tool("xmark.circle.fill", "关闭") { [weak self] in self?.close() }
    dismiss.frame = NSRect(x: 12, y: 160, width: 28, height: 28)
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
    dockIfPossible()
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
