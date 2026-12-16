import AppKit

@MainActor package enum ScreenRecovery {
  static func clamp(_ rect: CGRect, to area: CGRect) -> CGRect {
    let width = min(rect.width, area.width), height = min(rect.height, area.height)
    return CGRect(x: max(area.minX, min(rect.minX, area.maxX - width)),
                  y: max(area.minY, min(rect.minY, area.maxY - height)), width: width, height: height)
  }
  private static var pending: Task<Void, Never>?
  package static func schedule() {
    pending?.cancel()
    pending = Task {
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      for window in NSApp.windows where window.isVisible && !window.isMiniaturized {
        guard window is MainPanel || window is StageWindow || window is PermissionCard || window is SettingsWindow,
              let area = (window.screen ?? cursorScreen())?.visibleFrame else { continue }
        let next = clamp(window.frame, to: area)
        if next != window.frame { window.setFrame(next, display: true) }
        (window as? MainPanel)?.positionQuickLook()
      }
    }
  }
}
