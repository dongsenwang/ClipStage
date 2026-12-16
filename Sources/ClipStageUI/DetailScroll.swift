import AppKit
import ClipStageStore

private final class StageImage: NSImageView {
  override func mouseDown(with event: NSEvent) {
    if event.clickCount == 2 {
      enclosingScrollView?.magnification = 1
    } else {
      super.mouseDown(with: event)
    }
  }
}

// Floating, detached and hover previews share one full-content renderer.
@MainActor final class DetailScroll: NSScrollView {
  let text = PreviewText()
  private var fittedScale: CGFloat?
  private var adapting = false

  override func setFrameSize(_ newSize: NSSize) {
    let previous = frame.size
    let center = CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
    let atTop = abs(contentView.bounds.maxY - (documentView?.bounds.maxY ?? 0)) < 2
    super.setFrameSize(newSize)
    guard !adapting, previous != newSize, newSize.width > 1, newSize.height > 1 else { return }
    adapting = true
    defer { adapting = false }
    if let image = documentView as? StageImage, fittedScale != nil {
      adaptImage(image, center: center, top: atTop)
    } else if let files = documentView as? FilePreview {
      files.setFrameSize(contentSize)
      files.needsLayout = true
    } else if let body = documentView as? NSTextView {
      body.minSize = NSSize(width: 0, height: contentSize.height)
      body.setFrameSize(
        .init(width: contentSize.width, height: max(contentSize.height, body.frame.height)))
      body.sizeToFit()
    }
  }
  private func adaptImage(_ view: NSImageView, center: CGPoint? = nil, top: Bool = true) {
    let size = view.frame.size
    guard size.width > 0, size.height > 0, contentSize.width > 0, contentSize.height > 0 else {
      return
    }
    let long = size.height > size.width * 1.4
    let widthRatio = contentSize.width / size.width
    let fit = max(
      minMagnification,
      min(maxMagnification, long ? widthRatio : min(widthRatio, contentSize.height / size.height)))
    let relative = fittedScale.map { magnification / $0 } ?? 1
    fittedScale = fit
    let scale = min(maxMagnification, max(minMagnification, fit * relative))
    let focal = center ?? CGPoint(x: size.width / 2, y: size.height / 2)
    setMagnification(scale, centeredAt: focal)
    var viewport = contentView.bounds
    viewport.origin = CGPoint(x: focal.x - viewport.width / 2, y: focal.y - viewport.height / 2)
    if long && top { viewport.origin.y = view.isFlipped ? 0 : size.height - viewport.height }
    contentView.scroll(to: contentView.constrainBoundsRect(viewport).origin)
    reflectScrolledClipView(contentView)
  }
  func display(_ row: ClipRow, assets: [(String, Data)], board: NSPasteboard) {
    let scroll = self
    text.board = board
    autohidesScrollers = true
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = true
    scroll.backgroundColor = .textBackgroundColor
    if row.kind == "files" {
      scroll.hasVerticalScroller = false
      let files = FilePreview(frame: CGRect(origin: .zero, size: scroll.contentSize))
      files.autoresizingMask = [.width, .height]
      scroll.documentView = files
      files.display(row, assets: assets)
    } else if row.kind == "image",
      let data = assets.first(where: { $0.0.hasSuffix("public.png") })?.1,
      let image = NSImage(data: data), image.size.width.isFinite, image.size.height.isFinite,
      image.size.width > 0, image.size.height > 0
    {
      scroll.contentView = CenteredClip(frame: scroll.contentView.frame)
      let view = StageImage(image: image)
      view.frame.size = image.size
      scroll.documentView = view
      scroll.hasHorizontalScroller = true
      scroll.allowsMagnification = true
      scroll.minMagnification = 0.005
      scroll.maxMagnification = 8
      adaptImage(view)
    } else {
      text.frame.size = scroll.contentSize
      text.minSize = NSSize(width: 0, height: scroll.contentSize.height)
      text.maxSize = NSSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      text.autoresizingMask = [.width]
      text.isVerticallyResizable = true
      text.textContainer?.widthTracksTextView = true
      text.textContainerInset = .init(width: 14, height: 10)
      text.isEditable = false
      text.isSelectable = true
      text.drawsBackground = false
      text.string = row.text ?? row.title
      let style = NSMutableParagraphStyle()
      style.lineSpacing = row.codeStyle ? 3 : 4
      text.textStorage?.addAttribute(
        .paragraphStyle, value: style, range: NSRange(location: 0, length: text.string.utf16.count))
      text.font =
        row.codeStyle
        ? .monospacedSystemFont(ofSize: 12.5, weight: .regular) : .systemFont(ofSize: 13.5)
      text.textColor = .labelColor
      if let data = assets.first(where: { $0.0.hasSuffix("public.rtf") })?.1,
        let rich = NSAttributedString(rtf: data, documentAttributes: nil), rich.length > 0
      {
        let readable = NSMutableAttributedString(attributedString: rich)
        let full = NSRange(location: 0, length: rich.length)
        readable.removeAttribute(.backgroundColor, range: full)
        readable.addAttribute(.foregroundColor, value: NSColor.textColor, range: full)
        text.textStorage?.setAttributedString(readable)
      } else if row.isLink, let url = URL(string: text.string),
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
      {
        text.textStorage?.addAttribute(
          .link, value: url, range: NSRange(location: 0, length: text.string.utf16.count))
      }
      let chip = ColorSwatch(frame: CGRect(x: 8, y: 6, width: 26, height: 26))
      chip.show(text.string)
      if !chip.isHidden {
        text.textContainerInset = NSSize(width: 40, height: 12)
        text.addSubview(chip)
      }
      scroll.documentView = text
      text.sizeToFit()
      text.scrollToBeginningOfDocument(nil)
    }
  }
}
