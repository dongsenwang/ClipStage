// The editor owns a frozen image. No history, pasteboard or export side effect until a user action.
import AppKit
import ClipStageKit
import NaturalLanguage
import Translation
import Vision

@MainActor final class CaptureEditor: NSPanel, NSWindowDelegate {
  static let labels = ["矩形", "椭圆", "表情", "箭头", "画笔", "马赛克", "文字", "步骤编号", "聚光灯"]
  static let icons = ["rectangle", "circle", "face.smiling", "arrow.up.right", "pencil",
    "checkerboard.rectangle", "textformat", "number.circle",
    NSImage(systemSymbolName: "spotlight", accessibilityDescription: nil) == nil ? "circle.lefthalf.filled" : "spotlight"]
  private let allowScroll: Bool
  private(set) var segments = [NSStackView]()
  private var collapsible = [Button]()
  private lazy var compactWidth = longButton.widthAnchor.constraint(equalToConstant: 28)
  lazy var overflow: Button = tool("ellipsis.circle", "更多操作") { [weak self] in
    guard let self else { return }
    overflowMenu().popUp(positioning: nil, at: .init(x: 0, y: overflow.bounds.maxY), in: overflow)
  }
  func overflowMenu() -> NSMenu {
    let menu = NSMenu()
    for button in collapsible where button.isHidden {
      let item = menu.addItem(withTitle: L(button.languageKey), action: #selector(runCommand(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = button
    }
    return menu
  }
  @objc private func runCommand(_ item: NSMenuItem) {
    guard let button = item.representedObject as? Button, button.isEnabled else { return }
    button.run()
  }
  func windowDidResize(_ notification: Notification) { updateToolbar() }
  private func updateToolbar() {
    guard let root = contentView, !segments.isEmpty else { return }
    let compact = root.bounds.width < 860
    longButton.isHidden = !allowScroll
    longButton.setAccessibilityElement(allowScroll)
    longButton.setAccessibilityLabel(L("滚动长图"))
    longButton.isBordered = !compact
    longButton.imagePosition = compact ? .imageOnly : .imageLeading
    longButton.title = compact ? "" : L("滚动长图")
    compactWidth.isActive = compact && allowScroll
    let fold = root.bounds.width < (allowScroll ? 790 : 760)
    for button in collapsible {
      button.isHidden = fold
      button.setAccessibilityElement(!fold)
    }
    overflow.isHidden = !fold
    overflow.setAccessibilityElement(fold)
  }
  override var canBecomeKey: Bool { true }
  let canvas: MarkupCanvas
  let scroll = MagnifyingScrollView()
  lazy var zoomControls = ZoomControls(scroll)
  var submit: (CGImage, Bool) -> Void = { _, _ in }
  var cancel: () -> Void = {}
  var record: () -> Void = {}
  var reselect: (() -> Void)? { didSet { refresh() } }
  lazy var reselectButton = Button("重新选区") { [weak self] in self?.returnToSelection() }
  lazy var redoButton = tool("arrow.uturn.forward", "重做") { [weak self] in self?.canvas.redoEdit() }
  let region: CGRect
  let status = caption("", 12)
  var tools = [Button]()
  lazy var undoButton = tool("arrow.uturn.backward", "撤销") { [weak self] in self?.undoStep() }
  lazy var longButton = Button("滚动长图") { [weak self] in self?.record() }
  lazy var saveButton = tool("square.and.arrow.down", "另存为") { [weak self] in self?.save() }
  lazy var shareButton = tool("square.and.arrow.up", "分享") { [weak self] in self?.share() }
  let board: NSPasteboard
  let defaults: UserDefaults
  init(_ image: CGImage, region: CGRect, allowScroll: Bool, board: NSPasteboard, defaults: UserDefaults = .standard) {
    self.allowScroll = allowScroll
    self.board = board
    self.defaults = defaults
    self.region = region
    canvas = MarkupCanvas(image)
    let area =
      NSScreen.screens.first(where: { $0.frame.contains(.init(x: region.midX, y: region.midY)) })?
      .visibleFrame ?? cursorScreen()?.visibleFrame ?? region
    let size = NSSize(
      width: min(area.width, max(800, region.width)),
      height: min(area.height, max(360, region.height + 96)))
    super.init(
      contentRect: .init(origin: .zero, size: size),
      styleMask: NSPanel.clipPanelStyle, backing: .buffered, defer: false)
    allowsToolTipsWhenApplicationIsInactive = true
    useCompactTitlebar("ClipStage.editor")
    isReleasedWhenClosed = false
    level = .statusBar
    hidesOnDeactivate = false
    isMovableByWindowBackground = true
    minSize = .init(width: 750, height: 260)
    isOpaque = false
    backgroundColor = .clear
    contentView = surface(14)
    setFrameOrigin(
      .init(
        x: max(area.minX, min(area.maxX - size.width, region.midX - size.width / 2)),
        y: max(area.minY, min(area.maxY - size.height, region.midY - size.height / 2))))
    guard let root = contentView else { return }
    hasShadow = true
    scroll.contentView = CenteredClip(frame: scroll.contentView.frame)
    scroll.documentView = canvas
    canvas.wantsLayer = true
    canvas.layer?.shadowOpacity = 0.2
    canvas.layer?.shadowRadius = 4
    scroll.allowsMagnification = true
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.minMagnification = 0.02
    scroll.maxMagnification = 8
    scroll.backgroundColor = .underPageBackgroundColor
    for mode in MarkupCanvas.Mode.allCases {
      let i = mode.rawValue
      let button = tool(Self.icons[i], Self.labels[i]) { [weak self] in self?.select(mode) }
      button.setToolHint(Self.labels[i], detail: "在截图上绘制此标注", shortcut: String(i + 1))
      tools.append(button)
    }
    let color = NSColorWell()
    color.color = canvas.ink
    color.colorWellStyle = .minimal
    color.isBordered = false
    color.target = self
    color.action = #selector(tint)
    color.setAccessibilityLabel(L("标注颜色"))
    color.setAccessibilityIdentifier("markup.color")
    color.heightAnchor.constraint(equalToConstant: 24).isActive = true
    color.widthAnchor.constraint(equalToConstant: 24).isActive = true
    saveButton.setToolHint("另存为", shortcut: "⌘S")
    let pin = tool("pin", "钉为对比层") { [weak self] in self?.accept(true) }
    let recognize = tool("text.viewfinder", "提取文字和二维码") { [weak self] in self?.recognize(false) }
    let translate = tool("character.bubble", "翻译") { [weak self] in self?.recognize(true) }
    let confirm = Button("完成") { [weak self] in self?.accept(false) }
    confirm.primaryStyle()
    confirm.setAccessibilityLabel(L("完成"))
    let inset = NSView()
    inset.widthAnchor.constraint(equalToConstant: 66).isActive = true
    longButton.isHidden = !allowScroll
    longButton.image = NSImage(
      systemSymbolName: "arrow.up.and.down.square", accessibilityDescription: L("滚动长图"))
    longButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
    collapsible = [shareButton, translate]
    segments = [
      stack([inset] + tools + [color, undoButton, redoButton]),
      stack([recognize, translate, longButton]),
      stack([saveButton, pin, shareButton, overflow, confirm]),
    ]
    for segment in segments { segment.spacing = 3 }
    let bar = stack([segments[0], flexibleGap(), toolbarDivider(), segments[1],
                     flexibleGap(), toolbarDivider(), segments[2]])
    delegate = self
    bar.spacing = 3
    bar.heightAnchor.constraint(equalToConstant: 40).isActive = true
    let zoom = stack([
      reselectButton, status, flexibleGap(), zoomControls,
      Button("适应窗口") { [weak self] in self?.fit() },
    ])
    zoom.heightAnchor.constraint(equalToConstant: 36).isActive = true
    let layout = stack([bar, scroll, zoom], vertical: true)
    layout.spacing = 0
    layout.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(layout)
    NSLayoutConstraint.activate(
      [
        layout.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
        layout.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
        layout.topAnchor.constraint(equalTo: root.topAnchor, constant: 0),
        layout.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
      ] + layout.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: layout.widthAnchor) })
    canvas.modified = { [weak self] in self?.refresh() }
    select(.box)
    refresh()
    root.layoutSubtreeIfNeeded()
    fit()
  }
  override func close() {
    stopWork()
    cancel()
    super.close()
  }
  func refresh() {
    updateToolbar()
    reselectButton.isHidden = reselect == nil
    reselectButton.isEnabled = canvas.edits.isEmpty
    reselectButton.toolTip = L("撤销所有标注后可重新选区")
    undoButton.isEnabled = canvas.canUndo || reselect != nil
    undoButton.setToolHint(canvas.canUndo ? "撤销" : "重新选区", shortcut: canvas.canUndo ? "⌘Z" : nil)
    redoButton.isEnabled = canvas.canRedo
    redoButton.setToolHint("重做", shortcut: "⇧⌘Z")
    longButton.isEnabled = canvas.edits.isEmpty
    longButton.toolTip = L("标注前启动滚动长图")
    status.stringValue =
      "\(canvas.original.width) × \(canvas.original.height) px    ·    "
      + L(canvas.edits.isEmpty ? "拖动标注 · Esc 取消" : "⌘Z 撤销 · ↩ 完成")
  }
  func fit() {
    let size = scroll.contentSize
    let fit = max(
      scroll.minMagnification,
      min(1, (size.width - 16) / canvas.frame.width, (size.height - 16) / canvas.frame.height)
    )
    scroll.fitScale = fit
    zoomControls.setScale(fit)
    let clip = scroll.contentView
    clip.scroll(to: clip.constrainBoundsRect(clip.bounds).origin)
    scroll.reflectScrolledClipView(clip)
  }
  func select(_ mode: MarkupCanvas.Mode) {
    canvas.mode = mode
    for (i, b) in tools.enumerated() {
      b.contentTintColor = i == mode.rawValue ? .controlAccentColor : .labelColor
      b.accentOpacity = i == mode.rawValue ? 0.22 : 0
      b.state = i == mode.rawValue ? .on : .off
    }
  }
  @objc func tint(_ well: NSColorWell) { canvas.ink = well.color }
  private func returnToSelection() {
    guard canvas.edits.isEmpty, attachedSheet == nil else { return }
    reselect?()
  }
  private func undoStep() {
    if canvas.canUndo { canvas.undoEdit() } else { returnToSelection() }
  }
  private func handleShortcut(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, attachedSheet == nil, !(firstResponder is NSText) else { return false }
    let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
    let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
    if zoomControls.handleKeyEquivalent(event) { return true }
    if flags.isEmpty {
      let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
      if let n = codes.firstIndex(of: event.keyCode).map({ $0 + 1 }) ?? Int(key),
         (1...9).contains(n), let mode = MarkupCanvas.Mode(rawValue: n - 1) {
        select(mode)
        return true
      }
    }
    if flags == .command && (key == "s" || (key.isEmpty && event.keyCode == 1)) {
      if !event.isARepeat { saveButton.run() }
      return true
    }
    guard key == "z" || (key.isEmpty && event.keyCode == 6) else { return false }
    if flags == [.command, .shift] {
      canvas.redoEdit()
      return true
    }
    if flags == .command && canvas.canUndo {
      canvas.undoEdit()
      return true
    }
    return false
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    handleShortcut(event) || super.performKeyEquivalent(with: event)
  }
  override func sendEvent(_ event: NSEvent) {
    if handleShortcut(event) { return }
    guard attachedSheet == nil, !(firstResponder is NSText) else {
      super.sendEvent(event)
      return
    }
    if event.type == .keyDown {
      switch event.keyCode {
      case 53:
        cancel()
        return
      case 36, 76:
        if !event.isARepeat { accept(false) }
        return
      default: break
      }
    }
    super.sendEvent(event)
  }
  func accept(_ pin: Bool) {
    do { submit(try canvas.flattened(), pin) } catch { report(error) }
  }
  func save() {
    let picker = NSSavePanel()
    picker.allowedContentTypes = [.png]
    picker.nameFieldStringValue = "ClipStage.png"
    picker.beginSheetModal(for: self) { [weak self] response in
      guard response == .OK, let url = picker.url, let self else { return }
      do {
        let data = try ClipPayload.image(canvas.flattened()).assets[0].1
        try data.write(to: url, options: .atomic)
        status.stringValue = L("已保存")
      } catch { report(error) }
    }
  }
  func share() {
    do {
      let image = NSImage(cgImage: try canvas.flattened(), size: .zero)
      let anchor = shareButton.isHidden ? overflow : shareButton
      NSSharingServicePicker(items: [image]).show(
        relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    } catch { report(error) }
  }
  private var recognition: Task<Void, Never>?
  static func recognitionResult(_ text: String, codes: [String]) -> String {
    guard !codes.isEmpty else { return text }
    let section = ([L("二维码")] + codes).joined(separator: "\n")
    return text.isEmpty ? section : text + "\n\n" + section
  }

  private var barcodeRequest: VNDetectBarcodesRequest?
  private var activeRequest: VNRecognizeTextRequest?
  func stopWork() {
    barcodeRequest?.cancel()
    activeRequest?.cancel()
    recognition?.cancel()
  }
  private func presentTranslationGuide(_ state: CaptureTranslation, source: String) {
    guard isVisible, !Task.isCancelled else { return }
    let alert = NSAlert()
    alert.messageText = L("翻译")
    switch state {
    case .needsDownload:
      alert.informativeText = L("请前往「系统设置 → 通用 → 语言与地区 → 翻译语言」，下载原文和目标语言后重试。")
    case .unsupported:
      alert.informativeText = L("系统不支持当前语言组合。请在 ClipStage 设置的「截图」中更换翻译目标。")
    case .legacy:
      alert.informativeText = L("翻译需要 macOS 26 和已安装的语言包")
    case .failed:
      alert.informativeText = L("翻译暂时不可用，请稍后重试或复制原文。")
    case .installed: return
    }
    alert.addButton(withTitle: L("完成"))
    alert.addButton(withTitle: L("复制原文"))
    alert.beginSheetModal(for: self) { [weak self] response in
      guard response == .alertSecondButtonReturn, let self, isVisible else { return }
      PasteboardWriter.copyRecognitionResult(source, to: self.board)
    }
  }
  func recognize(_ translate: Bool) {
    guard recognition == nil else { return }
    status.stringValue = L("正在识别…")
    recognition = Task { [weak self] in
      guard let self else { return }
      defer {
        barcodeRequest = nil
        activeRequest = nil
        recognition = nil
        refresh()
      }
      do {
        let image = try canvas.flattened()
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = CaptureLanguages.recognition(defaults)
        activeRequest = request
        let barcode = VNDetectBarcodesRequest()
        barcode.symbologies = [.qr]
        barcodeRequest = barcode
        let (source, codes) = try await Task.detached(priority: .userInitiated) {
          let requests: [VNRequest] = translate ? [request] : [request, barcode]
          try VNImageRequestHandler(cgImage: image).perform(requests)
          let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
          let codes = (barcode.results ?? []).compactMap { $0.payloadStringValue }.filter { !$0.isEmpty }
          return (text, codes)
        }.value
        guard isVisible, !Task.isCancelled else { return }
        var result = Self.recognitionResult(source, codes: codes)
        if translate && !source.isEmpty {
          guard let language = NLLanguageRecognizer.dominantLanguage(for: source)?.rawValue else {
            presentTranslationGuide(.unsupported, source: source)
            return
          }
          let target = CaptureLanguages.target(defaults, source: language)
          if target != language {
            let state = await CaptureTranslation.check(source: language, target: target)
            guard isVisible, !Task.isCancelled else { return }
            guard state == .installed, #available(macOS 26, *) else {
              presentTranslationGuide(state, source: source)
              return
            }
            do {
              let session = TranslationSession(installedSource: .init(identifier: language),
                                               target: .init(identifier: target))
              result = try await session.translate(source).targetText
            } catch {
              if !isVisible || Task.isCancelled || error is CancellationError
                || TranslationError.alreadyCancelled ~= error { return }
              presentTranslationGuide(CaptureTranslation.failure(error), source: source)
              return
            }
          }
        }
        guard isVisible, !Task.isCancelled else { return }
        let alert = NSAlert()
        alert.messageText = L(translate ? "翻译" : "提取文字和二维码")
        let area = NSTextView.scrollableTextView()
        area.frame.size = .init(width: 380, height: 220)
        let field = area.documentView as? NSTextView
        field?.string = result.isEmpty ? L(translate ? "未识别到文字" : "未识别到文字或二维码") : result
        field?.isEditable = false
        alert.accessoryView = area
        alert.addButton(withTitle: L("完成"))
        if !result.isEmpty { alert.addButton(withTitle: L("复制")) }
        alert.beginSheetModal(for: self) { [weak self] response in
          guard response == .alertSecondButtonReturn, let self, isVisible else { return }
          PasteboardWriter.copyRecognitionResult(result, to: board)
        }
      } catch { if isVisible && !Task.isCancelled { report(error) } }
    }
  }
}
