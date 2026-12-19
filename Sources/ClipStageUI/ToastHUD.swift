import AppKit

@MainActor package final class ToastHUD {
  private var panel: NSPanel?
  private var timer: Timer?
  package var isVisible: Bool { panel?.isVisible == true }

  package init() {}

  package func show(_ message: String, near window: NSWindow? = nil) {
    dismiss()
    guard let area = (window?.screen ?? cursorScreen())?.visibleFrame else { return }
    let label = NSTextField(labelWithString: message)
    label.font = .systemFont(ofSize: 12, weight: .semibold)
    label.textColor = .labelColor
    let size = NSSize(width: ceil(label.fittingSize.width) + 28, height: 30)
    let frame = ScreenRecovery.clamp(
      CGRect(x: (window?.frame.midX ?? area.midX) - size.width / 2, y: (window?.frame.minY ?? area.midY) + 44,
             width: size.width, height: size.height), to: area)
    let hud = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
    hud.isOpaque = false
    hud.backgroundColor = .clear
    hud.hasShadow = true
    hud.ignoresMouseEvents = true
    hud.hidesOnDeactivate = false
    hud.level = .statusBar
    hud.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary]
    hud.setAccessibilityIdentifier("feedback.toast")
    let body = surface(size.height / 2)
    body.appearance = window?.effectiveAppearance
    label.frame = CGRect(x: 14, y: (size.height - label.fittingSize.height) / 2,
                         width: size.width - 28, height: label.fittingSize.height)
    body.addSubview(label)
    hud.contentView = body
    panel = hud
    hud.orderFrontRegardless()
    NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
      .announcement: message,
      .priority: NSAccessibilityPriorityLevel.medium.rawValue,
    ])
    timer = Timer(timeInterval: 1.2, repeats: false) { [weak self, weak hud] _ in
      Task { @MainActor in
        guard let self, let hud, self.panel === hud else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          self.dismiss()
          return
        }
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.16
          hud.animator().alphaValue = 0
        } completionHandler: { [weak self, weak hud] in
          Task { @MainActor in
            guard let self, let hud, self.panel === hud else { return }
            self.dismiss()
          }
        }
      }
    }
    if let timer { RunLoop.main.add(timer, forMode: .common) }
  }

  package func dismiss() {
    timer?.invalidate()
    timer = nil
    panel?.orderOut(nil)
    panel = nil
  }
}
