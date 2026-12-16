// Sample and inject from one loop. The HUD owns the selected region and mode.
import AppKit
import ClipStageKit
import ClipStageCore

@MainActor final class ScrollRecorder: NSPanel {
  func updateStatus(for state: ScrollMatch.Result, initialHeight: Int, height: Int, dimensions: String) {
    status.textColor = .labelColor
    switch state {
    case .advance:
      status.stringValue = L("正在拼接") + "    " + dimensions
    case .unchanged:
      if mode == .awaitingPermission {
        status.stringValue = L("等待辅助功能授权")
      } else if mode == .auto {
        status.stringValue = L("正在自动滚动")
      } else if height == initialHeight && status.stringValue != L("当前区域不可滚动或已到底部") {
        status.stringValue = L("已锁定窗口，向下滚动")
      } else if height != initialHeight {
        status.stringValue = L("正在拼接") + "    " + dimensions
      }
    case .uncertain:
      status.stringValue = L("重叠不足，请向上回滚再慢慢向下")
      status.textColor = .systemOrange
    case .limit:
      status.stringValue = L("已达长度上限")
    }
  }

  private var worker: Task<Void, Never>?
  private let preview = NSImageView()
  private var stopRequested = false
  private var border: NSPanel?
  enum Mode { case manual, auto, awaitingPermission }
  private(set) var mode = Mode.manual
  private var monitor: Any?
  private var localMonitor: Any?
  private let defaults: UserDefaults
  private let region: CGRect
  private let granted: () -> Bool
  private let inject: ((Double) -> Bool)?
  private var targetPID: pid_t?
  private var mouseOrigin = CGPoint.zero
  private var pace: ScrollPace
  private var modeRevision = 0
  private static let scrollTag: Int64 = 0x43535447
  let selector = NSSegmentedControl()
  var listenerCount: Int { (monitor == nil ? 0 : 1) + (localMonitor == nil ? 0 : 1) }
  let status = caption("", 13, .medium)
  var complete: (CGImage?) -> Void = { _ in }
  var sample: () async throws -> CGImage
  init(rect: CGRect, defaults: UserDefaults = .standard,
       granted: @escaping () -> Bool = { Perm.accessibility.isGranted },
       inject: ((Double) -> Bool)? = nil, sample: @escaping () async throws -> CGImage) {
    self.defaults = defaults
    region = rect
    self.granted = granted
    self.inject = inject
    pace = ScrollPace(height: rect.height)
    self.sample = sample
    super.init(
      contentRect: .init(x: 0, y: 0, width: 680, height: 64), styleMask: .nonactivatingPanel,
      backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    isOpaque = false
    backgroundColor = .clear
    level = .screenSaver
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    isMovableByWindowBackground = true
    let area =
      NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) })?
      .visibleFrame
      ?? rect
    let origin = CGPoint(
      x: min(max(area.minX, rect.midX - frame.width / 2), area.maxX - frame.width),
      y: rect.maxY + 72 < area.maxY ? rect.maxY + 8 : max(area.minY, rect.minY - 72))
    setFrameOrigin(origin)
    let root = surface(14)
    contentView = root
    status.stringValue = L("已锁定窗口，向下滚动")
    selector.segmentCount = 2
    selector.setLabel(L("手动滚动"), forSegment: 0)
    selector.setLabel(L("智能自动滚动"), forSegment: 1)
    selector.selectedSegment = 0
    selector.setImage(NSImage(systemSymbolName: "hand.point.up", accessibilityDescription: nil), forSegment: 0)
    selector.setImage(NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil), forSegment: 1)
    selector.segmentStyle = .texturedRounded
    selector.target = self
    selector.action = #selector(chooseScrollMode)
    selector.setAccessibilityIdentifier("hud.scrollMode")
    selector.setAccessibilityLabel(L("滚动模式"))
    status.setAccessibilityIdentifier("hud.status")
    status.setAccessibilityElement(true)
    let done = Button("完成") { [weak self] in self?.requestStop() }
    done.bezelColor = .controlAccentColor
    preview.widthAnchor.constraint(equalToConstant: 58).isActive = true
    preview.heightAnchor.constraint(equalToConstant: 42).isActive = true
    preview.imageScaling = .scaleProportionallyUpOrDown
    let controls = stack([
      preview, selector, status, flexibleGap(), Button("取消") { [weak self] in self?.abort() }, done,
    ])
    controls.frame = root.bounds.insetBy(dx: 14, dy: 9)
    root.addSubview(controls)
    let outline = NSPanel(
      contentRect: rect.insetBy(dx: -2, dy: -2), styleMask: .nonactivatingPanel, backing: .buffered,
      defer: false)
    outline.isOpaque = false
    outline.backgroundColor = .clear
    outline.ignoresMouseEvents = true
    outline.hidesOnDeactivate = false
    outline.level = .floating
    outline.collectionBehavior = collectionBehavior
    outline.hasShadow = false
    outline.contentView?.wantsLayer = true
    outline.contentView?.layer?.borderWidth = 2
    outline.contentView?.layer?.borderColor = NSColor.systemGreen.cgColor
    border = outline
  }
  @objc func chooseScrollMode() {
    guard selector.selectedSegment == 1 else { setMode(.manual); return }
    if granted() { setMode(.auto); return }
    let alert = NSAlert()
    alert.messageText = L("自动滚动需要辅助功能权限")
    alert.addButton(withTitle: L("去授权"))
    alert.addButton(withTitle: L("取消"))
    alert.beginSheetModal(for: self) { [weak self] response in
      guard let self, isVisible, !stopRequested else { return }
      if response == .alertFirstButtonReturn {
        setMode(.awaitingPermission)
        PermissionCard.open(.accessibility)
      } else { setMode(.manual) }
    }
  }

  func setMode(_ next: Mode) {
    guard next != .auto || granted() else { return }
    clearListeners()
    modeRevision += 1
    mode = next
    selector.selectedSegment = next == .manual ? 0 : 1
    selector.setAccessibilityValue(selector.label(forSegment: selector.selectedSegment))
    if next != .awaitingPermission { defaults.set(next == .auto, forKey: "scrollAutoMode") }
    switch next {
    case .manual: status.stringValue = L("已锁定窗口，向下滚动")
    case .awaitingPermission: status.stringValue = L("等待辅助功能授权")
    case .auto:
      pace = ScrollPace(height: region.height)
      status.stringValue = L("正在自动滚动")
      mouseOrigin = NSEvent.mouseLocation
      monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .scrollWheel, .keyDown]) { [weak self] event in
        MainActor.assumeIsolated { self?.interrupt(event) }
      }
      localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] event in
        MainActor.assumeIsolated { self?.interrupt(event) }
        return event
      }
    }
  }

  private func interrupt(_ event: NSEvent) {
    guard mode == .auto else { return }
    if event.type == .keyDown && event.keyCode == 53 { requestStop(); return }
    if event.type == .scrollWheel && event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.scrollTag {
      setMode(.manual)
    }
    if event.type == .mouseMoved {
      let current = NSEvent.mouseLocation
      if hypot(current.x - mouseOrigin.x, current.y - mouseOrigin.y) >= 16 { setMode(.manual) }
    }
  }

  private func sendScroll() -> Bool {
    guard let targetPID, targetPID != ProcessInfo.processInfo.processIdentifier,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID,
          !frame.contains(CGPoint(x: region.midX, y: region.midY)) else { return false }
    return Self.scroll(pace.step, region: region)
  }

  private static func scroll(_ step: Double, region: CGRect) -> Bool {
    guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                              wheel1: -Int32(step.rounded()), wheel2: 0, wheel3: 0) else { return false }
    let height = CGDisplayBounds(CGMainDisplayID()).height
    event.location = CGPoint(x: region.midX, y: height - region.midY)
    event.setIntegerValueField(.eventSourceUserData, value: scrollTag)
    event.post(tap: .cghidEventTap)
    return true
  }

  private func clearListeners() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    monitor = nil
    localMonitor = nil
  }
  deinit {
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let localMonitor { NSEvent.removeMonitor(localMonitor) }
  }
  func requestStop() { stopRequested = true; clearListeners() }
  func abort() {
    worker?.cancel()
    worker = nil
    finish(nil)
  }
  private func finish(_ image: CGImage?) {
    clearListeners()
    worker = nil
    border?.orderOut(nil)
    border = nil
    orderOut(nil)
    complete(image)
  }
  func start() {
    guard worker == nil else { return }
    targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
    border?.orderFrontRegardless()
    orderFrontRegardless()
    if defaults.bool(forKey: "scrollAutoMode") && granted() { setMode(.auto) }
    worker = Task { [weak self] in
      guard let self else { return }
      do {
        let initial = try await sample()
        guard !Task.isCancelled else { return }
        let stitch = try LongCapture(initial)
        preview.image = NSImage(cgImage: initial, size: .zero)
        let start = ContinuousClock.now
        var idle = 0
        var uncertainCount = 0
        @MainActor func commit() async throws {
          let result = try await stitch.finish()
          try Task.checkCancellation()
          finish(result)
        }
        @MainActor func commitOnRequest() async throws -> Bool {
          guard stopRequested else { return false }
          try await commit()
          return true
        }
        while !Task.isCancelled {
          if try await commitOnRequest() { return }
          if mode == .awaitingPermission && granted() { setMode(.auto) }
          if mode == .auto && !granted() { setMode(.manual) }
          let revision = modeRevision
          if mode == .auto {
            // On the lazy-load grace cycle, sample again before injecting another wheel event.
            if pace.waitMS != 400 {
              let sent = inject?(pace.step) ?? sendScroll()
              if !sent { setMode(.manual) }
            }
          }
          try await Task.sleep(for: .milliseconds(mode == .auto ? pace.waitMS : idle >= 8 ? 180 : 55))
          if try await commitOnRequest() { return }
          let image = try await sample()
          try Task.checkCancellation()
          if try await commitOnRequest() { return }
          let state = try await stitch.append(image)
          if try await commitOnRequest() { return }
          let h = await stitch.height
          let dimensions = "\(initial.width) × \(h)"
          let timedOut = start.duration(to: .now) >= .seconds(300)
          if state != .uncertain { uncertainCount = 0 }
          if mode == .auto && revision == modeRevision && !timedOut {
            switch pace.observe(state, sampleHeight: initial.height) {
            case .stationary:
              setMode(.manual)
              status.stringValue = L("当前区域不可滚动或已到底部")
              status.textColor = .labelColor
              continue
            case .edge:
              try await commit()
              return
            case .uncertain:
              uncertainCount += 1
              if uncertainCount < 4 {
                status.stringValue = L("重叠不足，已减慢自动滚动")
                status.textColor = .labelColor
                continue
              }
              setMode(.manual)
            case .proceed, .limit: break
            }
          }
          idle = state == .unchanged ? idle + 1 : 0
          if case .advance = state { preview.image = NSImage(cgImage: image, size: .zero) }
          updateStatus(for: state, initialHeight: initial.height, height: h, dimensions: dimensions)
          if state == .limit || timedOut { requestStop() }
          if timedOut {
            status.stringValue = L("已达时长上限")
            status.textColor = .labelColor
          }
          if stopRequested {
            if timedOut || state == .uncertain || state == .limit {
              let warning = NSAlert()
              warning.messageText = L("仅保留已成功拼接的部分？")
              warning.informativeText = status.stringValue
              warning.addButton(withTitle: L("完成"))
              warning.addButton(withTitle: L("取消"))
              warning.window.level = .screenSaver
              if warning.runModal() != .alertFirstButtonReturn {
                finish(nil)
                return
              }
            }
            try await commit()
            return
          }
        }
      } catch {
        if !Task.isCancelled {
          finish(nil)
          report(error)
        }
      }
    }
  }
}
