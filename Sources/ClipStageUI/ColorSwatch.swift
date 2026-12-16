import AppKit
import ClipStageCore

@MainActor final class ColorSwatch: NSView {
  var color: NSColor? { didSet { needsDisplay = true; isHidden = color == nil } }
  override func draw(_ dirtyRect: NSRect) {
    guard let color else { return }
    let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
    color.setFill()
    shape.fill()
    NSColor.labelColor.withAlphaComponent(0.65).setStroke()
    shape.stroke()
  }
  func show(_ value: String) {
    color = ColorValue.parse(value).map {
      NSColor(srgbRed: CGFloat($0.red)/255, green: CGFloat($0.green)/255, blue: CGFloat($0.blue)/255, alpha: $0.alpha)
    }
    setAccessibilityElement(color != nil)
    setAccessibilityRole(.image)
    setAccessibilityLabel(L("颜色预览"))
  }
}
