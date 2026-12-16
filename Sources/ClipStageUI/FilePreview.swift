import AppKit
import ClipStageStore
import PDFKit
import QuickLookUI

// Keep the original file references. Preview only the active item, never launch another app.
@MainActor final class FilePreview: NSView {
  private let name = caption("", 12, .medium)
  private let message = caption("文件已移走或没有读取权限", 13)
  private lazy var previous = tool("chevron.left", "上一个文件") { [weak self] in self?.step(-1) }
  private lazy var next = tool("chevron.right", "下一个文件") { [weak self] in self?.step(1) }
  private var urls = [URL]()
  private(set) var index = 0
  private(set) var document: NSView?
  private var pending: Task<Void, Never>?
  private var revision = UUID()
  var current: URL? { urls.indices.contains(index) ? urls[index] : nil }

  override init(frame: NSRect) {
    super.init(frame: frame)
    message.alignment = .center
    message.textColor = Ink.muted
    [name, previous, next, message].forEach { addSubview($0) }
    setAccessibilityIdentifier("files.preview")
  }
  required init?(coder: NSCoder) { nil }
  override func layout() {
    super.layout()
    let w = bounds.width
    previous.frame = NSRect(x: 4, y: 4, width: 28, height: 28)
    next.frame = NSRect(x: w - 32, y: 4, width: 28, height: 28)
    name.alignment = .center
    name.lineBreakMode = .byTruncatingMiddle
    name.frame = NSRect(x: 36, y: 8, width: max(0, w - 72), height: 20)
    message.frame = NSRect(x: 4, y: bounds.midY, width: max(0, w - 8), height: 22)
    document?.frame = documentRect
  }
  private var documentRect: CGRect {
    NSRect(x: 0, y: 36, width: bounds.width, height: max(0, bounds.height - 36))
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if let window, newWindow !== window { releaseDocument() }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil, current != nil, document == nil { step(0) }
  }

  private func releaseDocument() {
    revision = UUID()
    pending?.cancel()
    pending = nil
    guard let view = document else { return }
    // Relinquish ownership before Quick Look teardown can call back into the view tree.
    document = nil
    if let quick = view as? QLPreviewView, let window, quick.window === window {
      quick.previewItem = nil
      quick.close()
    }
    view.removeFromSuperview()
  }

  func clear() {
    releaseDocument()
    name.stringValue = ""
    name.toolTip = nil
    urls = []
    index = 0
    message.isHidden = true
  }
  func display(_ row: ClipRow, assets: [(String, Data)]) {
    let ordered = assets.sorted { left, right in
      func ordinal(_ name: String) -> Int { Int(name.prefix(while: { $0.isNumber })) ?? 0 }
      return ordinal(left.0) < ordinal(right.0)
    }
    let links = ordered.compactMap { type, data -> URL? in
      guard type.hasSuffix("public.file-url"), let value = String(data: data, encoding: .utf8),
        let url = URL(string: value), url.isFileURL,
        (url.host ?? "").isEmpty || url.host == "localhost"
      else { return nil }
      return url
    }
    let items =
      links.isEmpty && assets.isEmpty
      ? (row.text ?? "").split(separator: "\n").filter { $0.hasPrefix("/") }.map {
        URL(fileURLWithPath: String($0))
      } : links
    if items == urls, current != nil {
      if document == nil, pending == nil, window?.isVisible == true { step(0) }
      return
    }
    clear()
    urls = items
    step(0)
  }
  func step(_ delta: Int) {
    guard urls.indices.contains(index + delta) else {
      if urls.isEmpty { message.isHidden = false }
      return
    }
    let files = urls
    let position = index + delta
    clear()
    urls = files
    index = position
    let url = files[index]
    name.stringValue = "\(index+1) / \(files.count)   ·   \(url.lastPathComponent)"
    name.toolTip = url.path
    previous.isEnabled = index > 0
    next.isEnabled = index + 1 < files.count
    guard window != nil else { return }
    let ticket = revision
    pending = Task { [weak self] in
      // Avoid touching every file when moving quickly through history with the keyboard.
      do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
      let readable = await Task.detached(priority: .userInitiated) {
        FileManager.default.isReadableFile(atPath: url.path)
      }.value
      guard !Task.isCancelled, let self, revision == ticket else { return }
      pending = nil
      guard window?.isVisible == true else { return }
      guard readable else {
        message.isHidden = false
        return
      }
      let view: NSView
      if url.pathExtension.lowercased() == "pdf", let pdf = PDFDocument(url: url), !pdf.isLocked {
        let reader = PDFView(frame: documentRect)
        reader.displayMode = .singlePageContinuous
        reader.document = pdf
        reader.autoScales = true
        view = reader
      } else if let quick = QLPreviewView(frame: documentRect, style: .normal) {
        quick.autostarts = false
        quick.shouldCloseWithWindow = false
        view = quick
      } else {
        message.isHidden = false
        return
      }
      document = view
      addSubview(view)
      (view as? QLPreviewView)?.previewItem = url as NSURL
      needsLayout = true
    }
  }
}
