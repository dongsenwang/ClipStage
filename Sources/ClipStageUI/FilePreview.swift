import AppKit
import ClipStageStore
import Darwin
import PDFKit
import QuickLookUI
import UniformTypeIdentifiers

// Keep the original file references. Preview only the active item, never launch another app.
@MainActor final class FilePreview: NSView {
  private let name = caption("", 12, .medium)
  private let message = caption("文件已移走或没有读取权限", 13)
  private lazy var previous = tool("chevron.left", "上一个文件") { [weak self] in self?.step(-1) }
  private lazy var next = tool("chevron.right", "下一个文件") { [weak self] in self?.step(1) }
  private var urls = [URL]()
  private(set) var index = 0
  private(set) var document: NSView?
  var board: NSPasteboard?

  func copySelection() -> Bool {
    guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor else { return false }
    if let text = (document as? NSScrollView)?.documentView as? PreviewText {
      return text.copySelection()
    }
    guard let board, let selection = (document as? PDFView)?.currentSelection?.string,
          !selection.isEmpty else { return false }
    return PreviewText.copy(selection, to: board)
  }

  private nonisolated static func readText(_ url: URL) -> String? {
    let limit = 2 * 1024 * 1024
    let ext = url.pathExtension.lowercased()
    guard ext != "pdf" else { return nil }
    // JavaScript UTIs may also be executable. The .ts extension can be either
    // TypeScript source or a transport stream, so validate its bytes below.
    if !["js", "mjs", "cjs", "ts", "mts", "cts", "tsx"].contains(ext),
       let type = UTType(filenameExtension: ext), !type.conforms(to: .text),
       [UTType.pdf, .image, .audiovisualContent, .archive, .executable].contains(where: { type.conforms(to: $0) }) {
      return nil
    }
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
          values.isRegularFile == true, let size = values.fileSize, size <= limit else { return nil }
    let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_size <= limit else { return nil }
    guard let data = try? handle.read(upToCount: limit + 1),
          data.count <= limit, !data.contains(0) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  private func textDocument(_ value: String) -> NSScrollView {
    let scroll = NSScrollView(frame: documentRect)
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    let text = PreviewText(frame: CGRect(origin: .zero, size: scroll.contentSize))
    text.board = board
    text.isEditable = false
    text.isSelectable = true
    text.isVerticallyResizable = true
    text.autoresizingMask = [.width]
    text.textContainer?.widthTracksTextView = true
    text.textContainerInset = NSSize(width: 10, height: 8)
    text.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
    text.string = value
    scroll.documentView = text
    return scroll
  }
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
      let (readable, plainText) = await Task.detached(priority: .userInitiated) {
        let readable = FileManager.default.isReadableFile(atPath: url.path)
        return (readable, readable ? Self.readText(url) : nil)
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
      } else if let plainText {
        view = textDocument(plainText)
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
