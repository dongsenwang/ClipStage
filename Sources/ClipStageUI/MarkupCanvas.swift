// Keep vector edits in source pixels. Only flatten when exporting or accepting the screenshot.
import AppKit

@MainActor final class MarkupCanvas: NSView {
  enum Mode: Int, CaseIterable { case box, oval, sticker, arrow, pen, mosaic, text, counter, spotlight }
  struct Edit {
    let mode: Mode
    var points: [CGPoint]
    let color: NSColor
    let weight: CGFloat
    var label = ""
    var ordinal: Int?
    var feather: CGFloat? = 0
  }
  let original: CGImage
  var mode = Mode.box
  var ink = NSColor.systemRed
  var edits: [Edit] = []
  var modified: () -> Void = {}
  private var draft: Edit?
  private var undone: [Edit] = []
  var canUndo: Bool { draft != nil || !edits.isEmpty }
  var canRedo: Bool { draft == nil && !undone.isEmpty }
  private var counterSeed = 1
  private func commit(_ edit: Edit) {
    var edit = edit
    if edit.mode == .counter {
      edit.ordinal = counterSeed
      counterSeed += 1
    }
    undone.removeAll()
    edits.append(edit)
    needsDisplay = true
    modified()
  }
  private let bitmap: NSImage
  init(_ image: CGImage) {
    original = image
    let size = NSSize(width: image.width, height: image.height)
    bitmap = NSImage(cgImage: image, size: size)
    super.init(frame: NSRect(origin: .zero, size: size))
    setAccessibilityLabel(L("截图标注"))
  }
  required init?(coder: NSCoder) { nil }
  override func resetCursorRects() { addCursorRect(visibleRect, cursor: .crosshair) }
  override func mouseDown(with event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    let scale = max(0.1, enclosingScrollView?.magnification ?? 1)
    var edit = Edit(mode: mode, points: [p], color: ink, weight: 3 / scale)
    if mode == .text || mode == .sticker {
      let alert = NSAlert()
      alert.messageText = L(mode == .text ? "添加文字" : "添加表情")
      let input = NSTextField(frame: .init(x: 0, y: 0, width: 300, height: 26))
      input.stringValue = mode == .sticker ? "👍" : ""
      alert.accessoryView = input
      alert.window.initialFirstResponder = input
      alert.addButton(withTitle: L("确认"))
      alert.addButton(withTitle: L("取消"))
      guard alert.runModal() == .alertFirstButtonReturn, !input.stringValue.isEmpty else { return }
      edit.label = input.stringValue
    } else {
      draft = edit
      needsDisplay = true
      return
    }
    commit(edit)
  }
  override func mouseDragged(with event: NSEvent) {
    guard var edit = draft else { return }
    let p = convert(event.locationInWindow, from: nil)
    if edit.mode != .pen && edit.points.count > 1 {
      edit.points[1] = p
    } else {
      edit.points.append(p)
    }
    draft = edit
    needsDisplay = true
  }
  override func mouseUp(with event: NSEvent) {
    guard draft != nil else { return }
    mouseDragged(with: event)
    defer {
      draft = nil
      needsDisplay = true
    }
    guard let edit = draft, let start = edit.points.first, let end = edit.points.last else {
      return
    }
    switch edit.mode {
    case .counter: break
    case .pen:
      guard edit.points.contains(where: { hypot($0.x - start.x, $0.y - start.y) >= 1 }) else {
        return
      }
    case .arrow:
      guard hypot(end.x - start.x, end.y - start.y) >= 1 else { return }
    default:
      let rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
        .standardized.intersection(bounds)
      guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return }
    }
    draft = nil
    commit(edit)
  }
  func undoEdit() {
    if draft != nil {
      draft = nil
      needsDisplay = true
      modified()
      return
    }
    guard let edit = edits.popLast() else { return }
    undone.append(edit)
    needsDisplay = true
    modified()
  }
  func redoEdit() {
    guard draft == nil, let edit = undone.popLast() else { return }
    edits.append(edit)
    needsDisplay = true
    modified()
  }
  override func draw(_ dirtyRect: NSRect) {
    bitmap.draw(in: bounds)
    // NSView and flattened() both use the unflipped source-pixel coordinate space.
    let layers = edits + (draft.map { [$0] } ?? [])
    var holes: CGPath?
    for focus in layers where focus.mode == .spotlight {
      guard let a = focus.points.first, let b = focus.points.last else { continue }
      let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized.intersection(bounds)
      guard !rect.isEmpty else { continue }
      let oval = CGPath(ellipseIn: rect, transform: nil)
      // Union first so even-odd filling doesn't shade the intersection of two holes.
      holes = holes?.union(oval) ?? oval
    }
    if let holes {
      NSGraphicsContext.saveGraphicsState()
      let shade = NSBezierPath(rect: bounds)
      shade.windingRule = .evenOdd
      shade.append(NSBezierPath(cgPath: holes))
      NSColor.black.withAlphaComponent(0.60).setFill()
      shade.fill()
      NSGraphicsContext.restoreGraphicsState()
    }
    for edit in layers {
      guard let a = edit.points.first, let b = edit.points.last else { continue }
      let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
        .intersection(bounds)
      let path: NSBezierPath
      edit.color.setStroke()
      switch edit.mode {
      case .spotlight:
        guard !rect.isEmpty else { continue }
        let rim = NSBezierPath(ovalIn: rect)
        rim.lineWidth = max(1, edit.weight / 2)
        rim.stroke()
        continue
      case .counter:
        let number = String(edit.ordinal ?? counterSeed)
        let rgb = edit.color.usingColorSpace(.sRGB) ?? .black
        let light = rgb.redComponent * 0.299 + rgb.greenComponent * 0.587 + rgb.blueComponent * 0.114
        let attributes: [NSAttributedString.Key: Any] = [
          .font: NSFont.monospacedDigitSystemFont(ofSize: edit.weight * 5, weight: .bold),
          .foregroundColor: light > 0.55 ? NSColor.black : NSColor.white,
        ]
        let size = number.size(withAttributes: attributes)
        let radius = max(edit.weight * 5, size.width / 2 + edit.weight)
        let badge = NSBezierPath(ovalIn: CGRect(x: b.x - radius, y: b.y - radius,
                                               width: radius * 2, height: radius * 2))
        edit.color.setFill()
        badge.fill()
        number.draw(at: CGPoint(x: b.x - size.width / 2, y: b.y - size.height / 2), withAttributes: attributes)
        continue
      case .box: path = NSBezierPath(rect: rect)
      case .oval: path = NSBezierPath(ovalIn: rect)
      case .arrow, .pen:
        path = NSBezierPath()
        path.move(to: a)
        for p in edit.points.dropFirst() { path.line(to: p) }
        if edit.mode == .arrow {
          let angle = atan2(b.y - a.y, b.x - a.x)
          for delta in [-0.48, 0.48] {
            path.move(to: b)
            path.line(
              to: .init(
                x: b.x - cos(angle + delta) * edit.weight * 5,
                y: b.y - sin(angle + delta) * edit.weight * 5))
          }
        }
      case .mosaic:
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { continue }
        // Paint opaque tiles over every pixel, including partially covered edge tiles.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        let side = max(10, ceil(edit.weight * 4))
        let cut = CGRect(
          x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        let cols = Int(ceil(rect.width / side))
        let rows = Int(ceil(rect.height / side))
        if let slice = original.cropping(to: cut),
          let small = CGContext(
            data: nil, width: cols, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
            space: workingSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        {
          small.interpolationQuality = .high
          small.draw(slice, in: CGRect(x: 0, y: 0, width: cols, height: rows))
          if let cg = small.makeImage(), let target = NSGraphicsContext.current?.cgContext {
            NSColor.black.setFill()
            rect.fill()
            target.interpolationQuality = .none
            target.draw(cg, in: rect)
          }
        }
        NSGraphicsContext.restoreGraphicsState()
        continue
      case .text, .sticker:
        edit.label.draw(
          at: a,
          withAttributes: [
            .foregroundColor: edit.color,
            .font: NSFont.systemFont(
              ofSize: edit.weight * (edit.mode == .text ? 6 : 11), weight: .semibold),
          ])
        continue
      }
      path.lineWidth = edit.weight
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      path.stroke()
    }
  }
  private var workingSpace: CGColorSpace {
    if let space = original.colorSpace, space.model == .rgb { return space }
    return CGColorSpace(name: CGColorSpace.sRGB)!
  }
  func flattened() throws -> CGImage {
    if edits.isEmpty { return original }
    guard
      let context = CGContext(
        data: nil, width: original.width, height: original.height,
        bitsPerComponent: 8, bytesPerRow: 0, space: workingSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    draw(bounds)
    guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    return image
  }
}
