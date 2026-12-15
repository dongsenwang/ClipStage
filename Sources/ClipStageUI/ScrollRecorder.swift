// Leave the original app in control of wheel and trackpad events. Only the small HUD takes clicks.
import AppKit
import ClipStageKit

@MainActor final class ScrollRecorder: NSPanel {
  private var worker: Task<Void, Never>?
  private let preview = NSImageView()
  private var stopRequested = false
  private var border: NSPanel?
  private let status = caption("", 13, .medium)
  var complete: (CGImage?) -> Void = { _ in }
  var sample: () async throws -> CGImage
  init(rect: CGRect, sample: @escaping () async throws -> CGImage) {
    self.sample = sample
    super.init(
      contentRect: .init(x: 0, y: 0, width: 590, height: 64), styleMask: .nonactivatingPanel,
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
    let done = Button("完成") { [weak self] in self?.requestStop() }
    done.bezelColor = .controlAccentColor
    preview.widthAnchor.constraint(equalToConstant: 58).isActive = true
    preview.heightAnchor.constraint(equalToConstant: 42).isActive = true
    preview.imageScaling = .scaleProportionallyUpOrDown
    let controls = stack([
      preview, status, NSView(), Button("取消") { [weak self] in self?.abort() }, done,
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
  func requestStop() { stopRequested = true }
  func abort() {
    worker?.cancel()
    worker = nil
    finish(nil)
  }
  private func finish(_ image: CGImage?) {
    border?.orderOut(nil)
    border = nil
    orderOut(nil)
    complete(image)
  }
  func start() {
    border?.orderFrontRegardless()
    orderFrontRegardless()
    worker = Task { [weak self] in
      guard let self else { return }
      do {
        let initial = try await sample()
        guard !Task.isCancelled else { return }
        let stitch = try LongCapture(initial)
        preview.image = NSImage(cgImage: initial, size: .zero)
        let start = ContinuousClock.now
        var idle = 0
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
          try await Task.sleep(for: .milliseconds(idle >= 8 ? 180 : 55))
          if try await commitOnRequest() { return }
          let image = try await sample()
          try Task.checkCancellation()
          if try await commitOnRequest() { return }
          let state = try await stitch.append(image)
          if try await commitOnRequest() { return }
          let h = await stitch.height
          let dimensions = "\(initial.width) × \(h)"
          idle = state == .unchanged ? idle + 1 : 0
          switch state {
          case .advance:
            preview.image = NSImage(cgImage: image, size: .zero)
            status.stringValue = L("正在拼接") + "    " + dimensions
            status.textColor = .labelColor
          case .unchanged:
            if h == initial.height {
              status.stringValue = L("已锁定窗口，向下滚动")
              status.textColor = .labelColor
            } else {
              status.stringValue = L("正在拼接") + "    " + dimensions
              status.textColor = .labelColor
            }
          case .uncertain:
            status.stringValue = L("重叠不足，请向上回滚再慢慢向下")
            status.textColor = .systemOrange
          case .limit:
            status.stringValue = L("已达长度上限")
            stopRequested = true
          }
          let timedOut = start.duration(to: .now) >= .seconds(300)
          if timedOut {
            stopRequested = true
            status.stringValue = L("已达时长上限")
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
