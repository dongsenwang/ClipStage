// Quartz uses a top-left origin. AppKit uses the lower-left corner of the primary display.
import AppKit
import ScreenCaptureKit

@MainActor package enum ScreenCapture {
  package static func pixels(_ rect: CGRect, in frame: CGRect, width: Int, height: Int) -> CGRect {
    let local = frame.intersection(rect)
    guard !local.isNull else { return .zero }
    let sx = CGFloat(width) / frame.width
    let sy = CGFloat(height) / frame.height
    // Flip y before cropping: CGImage starts at the top, NSScreen at the bottom.
    return CGRect(
      x: (local.minX - frame.minX) * sx, y: (frame.maxY - local.maxY) * sy,
      width: local.width * sx, height: local.height * sy
    ).integral
  }
  // A desktop-independent source excludes other windows, including overlays and our HUD.
  // Never fall back to the desktop when the source disappears.
  package static func isolated(_ rect: CGRect, frame: CGRect, window: SCWindow) async throws
    -> CGImage
  {
    guard frame.contains(rect), !rect.isEmpty else { throw CocoaError(.fileReadUnknown) }
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let scale = CGFloat(filter.pointPixelScale)
    let size = filter.contentRect.size
    guard abs(size.width - frame.width) <= 1, abs(size.height - frame.height) <= 1 else {
      throw CocoaError(.fileReadUnknown)
    }
    let full = try await shot(filter, size: size, scale: scale)
    if frame == rect { return full }
    let crop = pixels(rect, in: frame, width: full.width, height: full.height)
    guard let image = full.cropping(to: crop) else { throw CocoaError(.fileReadUnknown) }
    return image
  }
  package static func capture(_ selection: CGRect, window: SCWindow?, content: SCShareableContent)
    async throws
    -> CGImage
  {
    if let window {
      let filter = SCContentFilter(desktopIndependentWindow: window)
      let scale = CGFloat(filter.pointPixelScale)
      return try await shot(filter, size: filter.contentRect.size, scale: scale)
    }
    let screens = NSScreen.screens.filter { $0.frame.intersects(selection) }
    guard let scale = screens.map(\.backingScaleFactor).max(), selection.width > 0,
      selection.height > 0
    else {
      throw CocoaError(.fileReadUnknown)
    }
    let width = Int(ceil(selection.width * scale))
    let height = Int(ceil(selection.height * scale))
    let mine = content.applications.filter { $0.processID == getpid() }
    if screens.count == 1, let screen = screens.first,
      let id = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber,
      let display = content.displays.first(where: { $0.displayID == id.uint32Value })
    {
      let filter = SCContentFilter(
        display: display, excludingApplications: mine, exceptingWindows: [])
      let r = selection.intersection(screen.frame)
      let cfg = SCStreamConfiguration()
      cfg.sourceRect = CGRect(
        x: r.minX - screen.frame.minX, y: screen.frame.maxY - r.maxY, width: r.width,
        height: r.height)
      cfg.width = max(1, Int((r.width * scale).rounded()))
      cfg.height = max(1, Int((r.height * scale).rounded()))
      cfg.captureResolution = .best
      cfg.showsCursor = false
      return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name:CGColorSpace.displayP3)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.fileReadUnknown) }
    for screen in screens {
      guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber,
        let display = content.displays.first(where: { $0.displayID == id.uint32Value })
      else { throw CocoaError(.fileReadUnknown) }
      let filter = SCContentFilter(
        display: display, excludingApplications: mine, exceptingWindows: [])
      let frame = screen.frame
      let image = try await shot(filter, size: frame.size, scale: screen.backingScaleFactor)
      let crop = pixels(selection, in: frame, width: image.width, height: image.height)
      guard let part = image.cropping(to: crop) else { throw CocoaError(.fileReadUnknown) }
      if screens.count == 1 { return part }
      let overlap = frame.intersection(selection)
      context.draw(
        part,
        in: .init(
          x: (overlap.minX - selection.minX) * scale, y: (overlap.minY - selection.minY) * scale,
          width: overlap.width * scale, height: overlap.height * scale))
    }
    guard let result = context.makeImage() else { throw CocoaError(.fileReadUnknown) }
    return result
  }
  static func shot(_ filter: SCContentFilter, size: CGSize, scale: CGFloat) async throws -> CGImage
  {
    let cfg = SCStreamConfiguration()
    cfg.width = max(1,Int((size.width * scale).rounded()))
    cfg.height = max(1,Int((size.height * scale).rounded()))
    cfg.showsCursor = false
    cfg.captureResolution = .best
    cfg.ignoreShadowsSingleWindow = true
    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
  }
}
