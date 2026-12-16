// Share one global drag rectangle across all display overlays.
import AppKit
import ClipStageKit
import ScreenCaptureKit

@MainActor package final class CaptureSession {
  private var overlays = [CaptureOverlay]()
  var origin: NSPoint?
  var selection = NSRect.zero
  var windowMode = false
  var highlight: SCWindow?
  var content: SCShareableContent?
  private var orderedWindows = [SCWindow]()
  private var lastPoint = CGPoint.zero
  private var pendingClick = false
  private var detector: RegionDetector?
  private var detectedID: CGWindowID?
  private var loadingID: CGWindowID?
  var hover: Task<Void, Never>?
  private var captureTask: Task<Void, Never>?
  private var queryTimeout: Task<Void, Never>?
  private var editor: CaptureEditor?
  private var recorder: ScrollRecorder?
  var longMode = false
  var needsWindow = false
  private var target: NSRunningApplication?
  package var received: (CGImage, Bool) -> Void = { _, _ in }
  package var denied: () -> Void = {}
  private let defaults: UserDefaults
  private let board: NSPasteboard
  package init(defaults: UserDefaults, board: NSPasteboard) {
    self.defaults = defaults
    self.board = board
  }
  package func begin(window: Bool, scrolling: Bool = false) {
    if let recorder {
      recorder.orderFrontRegardless()
      return
    }
    if let editor {
      editor.makeKeyAndOrderFront(nil)
      return
    }
    guard captureTask == nil else { return }
    longMode = scrolling
    if !overlays.isEmpty {
      windowMode = window
      origin = nil
      move()
      return
    }
    target = NSWorkspace.shared.frontmostApplication
    windowMode = window
    // A permission query may outlive cancellation. Release the slot independently.
    queryTimeout = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(15)) } catch { return }
      guard !Task.isCancelled, let self else { return }
      cancel()
      failure(URLError(.timedOut))
    }
    captureTask = Task { [weak self] in
      do {
        try Task.checkCancellation()
        let source = try await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        guard !Task.isCancelled, let self else { return }
        clearCapture()
        content = source
        orderWindows()
        overlays = NSScreen.screens.map { CaptureOverlay($0, self) }
        overlays.forEach { $0.orderFrontRegardless() }
        (overlays.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? overlays.first)?
          .makeKey()
        move()
      } catch {
        guard !Task.isCancelled, let self else { return }
        cancel()
        failure(error)
      }
    }
  }
  package func verifyOverlay(_ render: (NSWindow, String) throws -> Void) throws {
    guard let screen = cursorScreen(), overlays.isEmpty else { throw CocoaError(.fileReadUnknown) }
    let panel = CaptureOverlay(screen, self)
    overlays = [panel]
    begin(window: true)
    guard overlays.count == 1, windowMode else { throw CocoaError(.fileReadUnknown) }
    selection = screen.frame.insetBy(dx: screen.frame.width / 4, dy: screen.frame.height / 4)
    windowMode = false
    try render(panel, "overlay")
    let anchor = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
    press(at: anchor)
    drag(to: CGPoint(x: anchor.x - 107, y: anchor.y + 51))
    guard selection.size == CGSize(width: 107, height: 51) else {
      throw CocoaError(.fileReadUnknown)
    }
    resetSelection()
    guard origin == nil, selection.isEmpty else { throw CocoaError(.fileReadUnknown) }
    guard
      let esc = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: panel.windowNumber,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53
      )
    else { throw CocoaError(.fileReadUnknown) }
    panel.sendEvent(esc)
    guard overlays.isEmpty, selection.isEmpty else { throw CocoaError(.fileReadUnknown) }
    print("PASS overlay repeat and Escape")
  }
  #if DEBUG || DEVICE_CHECK
    // Limit the probe to the fixture's window. AppKit hit testing exercises the transparent interior.
    package func verifySelection(_ window: SCWindow, content source: SCShareableContent)
      async throws
    {
      let bounds = rect(window)
      let center = CGPoint(x: bounds.midX, y: bounds.midY)
      guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) else {
        throw CocoaError(.fileReadUnknown)
      }
      let panel = CaptureOverlay(screen, self)
      panel.setFrame(bounds, display: true)
      content = source
      orderedWindows = [window]
      overlays = [panel]
      selection = bounds
      panel.orderFrontRegardless()
      defer {
        editor?.cancel()
        cancel()
      }
      try await Task.sleep(for: .milliseconds(170))
      guard NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == panel.windowNumber
      else {
        print("FAIL transparent overlay hit")
        throw CocoaError(.fileReadUnknown)
      }
      func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
        guard
          let e = NSEvent.mouseEvent(
            with: type, location: panel.convertPoint(fromScreen: point), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { throw CocoaError(.fileReadUnknown) }
        panel.sendEvent(e)
      }
      try send(.leftMouseDown, center)
      try send(.leftMouseUp, center)
      for _ in 0..<70 where editor == nil { try await Task.sleep(for: .milliseconds(30)) }
      guard let output = editor, output.region.contains(center), output.canvas.original.width > 0
      else {
        print("FAIL click did not produce an editor")
        throw CocoaError(.fileReadUnknown)
      }
      let expected = CGRect(x: bounds.minX + 118, y: bounds.minY + 80, width: 224, height: 100)
      guard output.region == expected else {
        print("FAIL inner region expected", expected, "got", output.region)
        throw CocoaError(.fileReadUnknown)
      }
      print(
        "PASS native overlay hit and immediate inner-region click", output.canvas.original.width,
        output.canvas.original.height)
      output.cancel()
    }
  #endif
  func failure(_ error: Error) {
    if Perm.screenRecording.isGranted { report(error) } else { denied() }
  }
  func rect(_ window: SCWindow) -> CGRect {
    let r = window.frame
    return .init(
      x: r.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - r.maxY, width: r.width,
      height: r.height)
  }
  private func orderWindows() {
    // SCShareableContent enumeration is not a hit test. Use the visible front-to-back order.
    let info =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    let ids = info.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
    let rank = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
    orderedWindows = (content?.windows ?? []).filter {
      $0.windowLayer == 0 && $0.owningApplication?.processID != getpid()
        && $0.frame.width > 1 && $0.frame.height > 1
    }.sorted { (rank[$0.windowID] ?? Int.max) < (rank[$1.windowID] ?? Int.max) }
  }
  private func hit(_ point: CGPoint) -> SCWindow? {
    orderedWindows.first { rect($0).contains(point) }
  }
  func move(at point: CGPoint = NSEvent.mouseLocation) {
    guard !pendingClick else { return }
    lastPoint = point
    let win = hit(point)
    if windowMode || win?.windowID != loadingID {
      hover?.cancel()
      loadingID = nil
    }
    highlight = win
    guard let win else {
      selection = .zero
      redraw()
      return
    }
    let frame = rect(win)
    selection = frame
    if !windowMode, detectedID == win.windowID, let detector {
      selection = detector.region(at: point, in: frame)
    }
    redraw()
    guard !windowMode, detectedID != win.windowID, loadingID == nil, let content else { return }
    loadingID = win.windowID
    hover = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(35))
        let image = try await ScreenCapture.capture(.zero, window: win, content: content)
        try Task.checkCancellation()
        let result = await Task.detached(priority: .userInitiated) { RegionDetector(image) }.value
        guard !Task.isCancelled, let self, highlight?.windowID == win.windowID else {
          return
        }
        loadingID = nil
        detectedID = win.windowID
        detector = result
        if origin == nil { move(at: lastPoint) } else if pendingClick { commitClick() }
      } catch {
        if !Task.isCancelled, let self {
          loadingID = nil
          if pendingClick { commitClick() }
        }
      }
    }
  }
  func redraw() { overlays.forEach { $0.contentView?.needsDisplay = true } }
  func press(at point: CGPoint) {
    guard !pendingClick else { return }
    needsWindow = false
    move(at: point)
    origin = point
  }
  func release(at point: CGPoint) {
    guard origin != nil, !pendingClick else { return }
    drag(to: point)
    if let highlight, !windowMode, loadingID == highlight.windowID {
      pendingClick = true
      return
    }
    commitClick()
  }
  private func commitClick() {
    pendingClick = false
    if let highlight, !windowMode, detectedID == highlight.windowID, let detector, let origin {
      selection = detector.region(at: origin, in: rect(highlight))
    }
    guard !selection.isEmpty else {
      origin = nil
      move(at: lastPoint)
      return
    }
    finish()
  }
  func resetSelection() {
    pendingClick = false
    origin = nil
    needsWindow = false
    move()
  }
  func drag(to end: CGPoint) {
    guard let origin, !windowMode else { return }
    guard highlight == nil || hypot(end.x - origin.x, end.y - origin.y) > 3 else { return }
    hover?.cancel()
    loadingID = nil
    selection =
      CGRect(x: origin.x, y: origin.y, width: end.x - origin.x, height: end.y - origin.y)
      .standardized
    highlight = nil
    redraw()
  }
  private func clearCapture() {
    queryTimeout?.cancel()
    queryTimeout = nil
    captureTask = nil
  }
  func cancel() {
    captureTask?.cancel()
    clearCapture()
    hover?.cancel()
    hover = nil
    pendingClick = false
    orderedWindows.removeAll()
    needsWindow = false
    detector = nil
    detectedID = nil
    loadingID = nil
    overlays.forEach { $0.orderOut(nil) }
    overlays.removeAll()
    origin = nil
    highlight = nil
    selection = .zero
    content = nil
  }
  func edit(
    _ image: CGImage, region: CGRect, sample: (() async throws -> CGImage)?,
    allowReselect: Bool = true
  ) {
    let panel = CaptureEditor(image, region: region, allowScroll: sample != nil, board: board, defaults: defaults)
    editor = panel
    panel.cancel = { [weak self] in
      self?.editor?.stopWork()
      self?.editor?.orderOut(nil)
      self?.editor = nil
    }
    if allowReselect {
      panel.reselect = { [weak self, weak panel] in
        guard let self, panel === editor else { return }
        panel?.cancel()
        begin(window: false)
      }
    }
    panel.submit = { [weak self] output, pin in
      self?.editor?.cancel()
      self?.received(output, pin)
    }
    if let sample {
      panel.record = { [weak self] in
        self?.editor?.cancel()
        self?.startLong(region, sample)
      }
    }
    panel.makeKeyAndOrderFront(nil)
  }
  private func startLong(_ region: CGRect, _ sample: @escaping () async throws -> CGImage) {
    target?.activate()
    let hud = ScrollRecorder(rect: region, defaults: defaults, sample: sample)
    recorder = hud
    hud.complete = { [weak self] result in
      self?.recorder = nil
      if let result { self?.edit(result, region: region, sample: nil, allowReselect: false) }
    }
    hud.start()
  }
  package func refreshLanguage() {
    editor?.refresh()
    overlays.forEach { $0.contentView?.needsDisplay = true }
  }
  package func interrupt() {
    recorder?.abort()
    cancel()
  }
  func finish() {
    let region = selection
    let win = highlight
    guard let source = content, !region.isEmpty else {
      cancel()
      return
    }
    let owner = win ?? hit(CGPoint(x: region.midX, y: region.midY))
    var isolated: (() async throws -> CGImage)?
    if let owner, rect(owner).contains(region) {
      let frame = rect(owner)
      isolated = { try await ScreenCapture.isolated(region, frame: frame, window: owner) }
      if let pid = owner.owningApplication?.processID {
        target = NSRunningApplication(processIdentifier: pid)
      }
    }
    if longMode && isolated == nil {
      NSSound.beep()
      origin = nil
      selection = .zero
      needsWindow = true
      redraw()
      return
    }
    cancel()
    if longMode, let isolated {
      startLong(region, isolated)
      return
    }
    captureTask = Task { [weak self] in
      do {
        try Task.checkCancellation()
        let image: CGImage
        if win != nil, let isolated {
          image = try await isolated()
        } else {
          image = try await ScreenCapture.capture(region, window: nil, content: source)
        }
        guard !Task.isCancelled, let self else { return }
        clearCapture()
        edit(image, region: region, sample: isolated)
      } catch {
        guard !Task.isCancelled, let self else { return }
        cancel()
        failure(error)
      }
    }
  }
}
private final class Shade: NSView {
  override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
  override func draw(_ dirtyRect: NSRect) {
    guard let panel = window as? CaptureOverlay, let session = panel.session else { return }
    NSColor.black.withAlphaComponent(0.25).setFill()
    bounds.fill()
    let r = session.selection.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
    let label =
      session.needsWindow
      ? L("请在同一个窗口内框选滚动区域")
      : (session.longMode ? L("滚动长图") + "    " : "") + L(session.windowMode ? "点按窗口" : "点选内容区或拖动框选")
        + "     "
        + L("空格切换模式 · Esc 取消")
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.preferredFont(forTextStyle: .headline), .foregroundColor: NSColor.white,
    ]
    let size = label.size(withAttributes: attrs)
    let badge = CGRect(
      x: bounds.midX - size.width / 2 - 16, y: bounds.height - 100, width: size.width + 32,
      height: 36)
    func instructions() {
      NSColor.black.withAlphaComponent(0.82).setFill()
      NSBezierPath(roundedRect: badge, xRadius: 18, yRadius: 18).fill()
      label.draw(
        at: .init(x: badge.minX + 16, y: badge.midY - size.height / 2), withAttributes: attrs)
    }
    guard !r.isEmpty, r.intersects(bounds) else {
      instructions()
      return
    }
    // Fully transparent parts of borderless panels pass clicks to the underlying app.
    NSColor.black.withAlphaComponent(0.015).setFill()
    r.fill(using: .copy)
    if !badge.intersects(r) || session.origin == nil { instructions() }
    NSColor.controlAccentColor.setStroke()
    let outline = NSBezierPath(rect: r)
    outline.lineWidth = 2
    outline.stroke()
    let scale =
      NSScreen.screens.filter { $0.frame.intersects(session.selection) }.map(\.backingScaleFactor)
      .max()
      ?? panel.backingScaleFactor
    let mode = session.highlight == nil ? "" : L(session.windowMode ? "窗口截图" : "自动选区")
    let caption =
      " \(mode)  \(Int((r.width*scale).rounded())) × \(Int((r.height*scale).rounded())) "
    caption.draw(
      at: .init(x: max(0, min(bounds.maxX - 260, r.minX)), y: max(0, r.minY - 22)),
      withAttributes: [
        .foregroundColor: NSColor.white, .backgroundColor: NSColor.black,
        .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .medium),
      ])
  }
}
private final class CaptureOverlay: NSPanel {
  weak var session: CaptureSession?
  override var canBecomeKey: Bool { true }
  init(_ screen: NSScreen, _ owner: CaptureSession) {
    session = owner
    super.init(
      contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    isOpaque = false
    backgroundColor = .clear
    level = .screenSaver
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    acceptsMouseMovedEvents = true
    contentView = Shade(frame: .zero)
    setFrame(screen.frame, display: false)
  }
  override func sendEvent(_ event: NSEvent) {
    guard let session else { return }
    switch event.type {
    case .mouseMoved:
      if session.origin == nil { session.move(at: convertPoint(toScreen: event.locationInWindow)) }
    case .leftMouseDown: session.press(at: convertPoint(toScreen: event.locationInWindow))
    case .leftMouseDragged: session.drag(to: convertPoint(toScreen: event.locationInWindow))
    case .leftMouseUp: session.release(at: convertPoint(toScreen: event.locationInWindow))
    case .rightMouseDown: session.cancel()
    case .keyDown:
      if event.keyCode == 53 { session.cancel() }
      if event.keyCode == 6 && event.modifierFlags.contains(.command) {
        session.resetSelection()
      }
      if event.keyCode == 36 && !session.selection.isEmpty { session.finish() }
      if event.keyCode == 49 && session.origin == nil {
        session.windowMode.toggle()
        session.move()
      }
    default: super.sendEvent(event)
    }
  }
}
