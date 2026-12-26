// Drive the actual panel on a private pasteboard and temporary repository only.
import AppKit
import ClipStageCore
import ClipStageKit
import ClipStageStore
import PDFKit
import QuickLookUI
import Translation
import Vision
import CoreImage

extension CaptureLanguages {
  package static func verifyTranslationRoutes() throws {
    if #available(macOS 26, *) {
      let candidates = CaptureTranslation.supportedTargets([
        Locale.Language(identifier: "en-US"), Locale.Language(identifier: "zh-Hant-TW")
      ])
      guard CaptureTranslation.map(.installed) == .installed,
        CaptureTranslation.map(.supported) == .needsDownload,
        CaptureTranslation.map(.unsupported) == .unsupported,
        CaptureTranslation.failure(TranslationError.notInstalled) == .needsDownload,
        CaptureTranslation.failure(TranslationError.unsupportedLanguagePairing) == .unsupported,
        CaptureTranslation.failure(TranslationError.internalError) == .failed,
        candidates == ["zh-Hant", "en"] else { throw CocoaError(.fileReadUnknown) }
      print("PASS translation availability, error guidance and target filtering")
    }
  }
}


extension MainPanel {
  package func clickTestRow(_ index: Int, count: Int = 1, movement: CGFloat = 0) throws {
    guard poller.board.name != .general, list.rows.indices.contains(index) else {
      throw CocoaError(.fileReadNoPermission)
    }
    contentView?.layoutSubtreeIfNeeded()
    let table = list.table
    let row = table.rect(ofRow: index)
    let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
    func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: NSPoint(x: point.x + (type == .leftMouseDown ? 0 : movement), y: point.y), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
          context: nil, eventNumber: 1, clickCount: count, pressure: 1)
      else { throw CocoaError(.fileReadUnknown) }
      return event
    }
    let down = try mouse(.leftMouseDown)
    if movement < 4 { NSApp.postEvent(try mouse(.leftMouseUp), atStart: true) }
    if movement > 0 { NSApp.postEvent(try mouse(.leftMouseDragged), atStart: true) }
    table.mouseDown(with: down)
  }

  private func waitForDesignState(_ label: String, until ready: () -> Bool) throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    while !ready() {
      guard ProcessInfo.processInfo.systemUptime < deadline else {
        print("FAIL", label)
        throw CocoaError(.fileReadUnknown)
      }
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
  }

  func verifyClickPreference() throws {
    let key = PasteTriggerMode.key
    let legacy = PasteTriggerMode.legacyKey
    let saved = defaults.object(forKey: key)
    let savedLegacy = defaults.object(forKey: legacy)
    defer {
      defaults.set(saved, forKey: key)
      defaults.set(savedLegacy, forKey: legacy)
      refreshPasteTrigger()
    }
    func mode(_ value: PasteTriggerMode) {
      defaults.set(value.rawValue, forKey: key)
      refreshPasteTrigger()
      contentView?.layoutSubtreeIfNeeded()
    }
    defaults.removeObject(forKey: key)
    defaults.removeObject(forKey: legacy)
    guard pasteTrigger == .confirm else { throw CocoaError(.fileReadUnknown) }
    defaults.set(true, forKey: legacy)
    guard pasteTrigger == .doubleClick else { throw CocoaError(.fileReadUnknown) }
    defaults.set(false, forKey: legacy)
    defaults.set("auto", forKey: key)
    guard pasteTrigger == .doubleClick else { throw CocoaError(.fileReadUnknown) }

    mode(.confirm)
    let generation = poller.board.changeCount
    let expected = list.rows[1]
    let floatFrame = workspace.float.frame
    try clickTestRow(1, movement: 3)
    guard !workspace.paste.isHidden, isVisible, current?.id == expected.id,
          poller.board.changeCount != generation, poller.board.string(forType: .string) == expected.text
    else { print("FAIL confirmation click"); throw CocoaError(.fileReadUnknown) }

    mode(.doubleClick)
    let beforeDoubleClick = poller.board.changeCount
    try clickTestRow(1)
    guard workspace.paste.isHidden, workspace.float.frame == floatFrame,
          isVisible, current?.id == expected.id, poller.board.changeCount != beforeDoubleClick,
          poller.board.string(forType: .string) == expected.text
    else { print("FAIL double-click mode layout or single click"); throw CocoaError(.fileReadUnknown) }
    try clickTestRow(1, count: 2)
    guard !isVisible, poller.board.string(forType: .string) == expected.text
    else { print("FAIL double-click paste"); throw CocoaError(.fileReadUnknown) }

    toggle()
    print("PASS two paste trigger modes, footer layout and legacy migration")
  }

  package func exerciseClipboardMatrix(expectedTarget: NSRunningApplication, openers: [() -> Void]) throws {
    let board = poller.board
    guard board.name != .general, openers.count == 3 else { throw CocoaError(.fileWriteNoPermission) }
    let saved = defaults.object(forKey: PasteTriggerMode.key)
    defer { close(); defaults.set(saved, forKey: PasteTriggerMode.key); refreshPasteTrigger() }
    if isVisible { close() }
    let phrase = "clipboard matrix text"
    let text = try ClipPayload(kind: "text", text: phrase, assets: [("public.utf8-plain-text", Data(phrase.utf8))])
      .save(store, source: nil)
    guard let cg = CGContext(data: nil, width: 12, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    else { throw CocoaError(.fileReadUnknown) }
    let image = try ClipPayload.image(cg).save(store, source: nil)
    let urls = ["matrix-a.png", "matrix-b"].map { URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent($0) }
    let files = try urls.map { url in
      try ClipPayload(kind: "files", text: url.path, assets: [("public.file-url", Data(url.absoluteString.utf8))])
        .save(store, source: nil)
    }
    guard let cropped = cg.cropping(to: CGRect(x: 0, y: 0, width: 6, height: 6))
    else { throw CocoaError(.fileReadUnknown) }
    let secondImage = try ClipPayload.image(cropped).save(store, source: nil)
    let combinations = [[text], [image], files, [image, text, files[0]], [image, secondImage]]
    let originalHistory = try store.activeClips(limit: 100)

    func keys(_ type: NSEvent.EventType, _ code: UInt16) throws -> NSEvent {
      guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
      else { throw CocoaError(.fileReadUnknown) }
      return event
    }

    for mode in PasteTriggerMode.allCases {
      defaults.set(mode.rawValue, forKey: PasteTriggerMode.key)
      refreshPasteTrigger()
      for (entry, open) in openers.enumerated() {
        for (kind, combo) in combinations.enumerated() {
          let label = "\(mode.rawValue) entry \(entry) selection \(kind)"
          guard PasteboardWriter.copyRecognitionResult("matrix sentinel", to: board)
          else { throw CocoaError(.fileWriteUnknown) }
          let openingChange = board.changeCount
          open()
          guard isVisible, targetApp?.processIdentifier == expectedTarget.processIdentifier,
                board.changeCount == openingChange
          else { print("FAIL matrix open", label); throw CocoaError(.fileReadUnknown) }
          search.stringValue = "no-matrix-result"
          filter()
          search.stringValue = ""
          filter()
          guard board.changeCount == openingChange else {
            print("FAIL matrix search", label); throw CocoaError(.fileReadUnknown)
          }
          let ids = Set(combo.map(\.id))
          let indices = list.rows.indices.filter { ids.contains(list.rows[$0].id) }
          guard let first = indices.first, indices.count == combo.count else { throw CocoaError(.fileReadUnknown) }
          if indices.count == 1 {
            list.table.scrollRowToVisible(first)
            try clickTestRow(first)
          } else {
            list.select(first)
            for index in indices.dropFirst() {
              let table = list.table
              table.scrollRowToVisible(index)
              contentView?.layoutSubtreeIfNeeded()
              table.layoutSubtreeIfNeeded()
              let row = table.rect(ofRow: index)
              let point = NSPoint(x: row.midX, y: row.midY)
              guard table.visibleRect.contains(point), let click = NSEvent.mouseEvent(with: .leftMouseDown,
                location: table.convert(point, to: nil), modifierFlags: .command, timestamp: 0,
                windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
              else { print("FAIL matrix row visibility", label); throw CocoaError(.fileReadUnknown) }
              sendEvent(click)
            }
          }
          if kind >= 3 {
            guard board.changeCount == openingChange, board.string(forType: .string) == "matrix sentinel"
            else { print("FAIL invalid selection sync", label); throw CocoaError(.fileReadUnknown) }
            func assertRejected(_ action: () throws -> Void) throws {
              try action()
              guard isVisible, board.changeCount == openingChange, !list.table.exporting
              else { print("FAIL invalid selection action", label); throw CocoaError(.fileReadUnknown) }
            }
            try assertRejected { copyOnly() }
            try assertRejected { paste() }
            let table = list.table
            table.scrollRowToVisible(first)
            let row = table.rect(ofRow: first)
            let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point,
              modifierFlags: [], timestamp: 0, windowNumber: windowNumber, context: nil,
              eventNumber: 0, clickCount: 1, pressure: 1),
              let action = table.menu(for: event)?.items.first?.action, action == #selector(paste)
            else { throw CocoaError(.fileReadUnknown) }
            try assertRejected { NSApp.sendAction(action, to: self, from: table) }
            try assertRejected { try clickTestRow(first, count: 2) }
            try assertRejected { try clickTestRow(first, movement: 4) }
            close()
            continue
          }
          guard board.changeCount != openingChange, board.types?.contains(PasteboardPoller.marker) == true,
                isVisible
          else { print("FAIL matrix selection", label); throw CocoaError(.fileReadUnknown) }
          switch kind {
          case 0:
            guard board.string(forType: .string) == phrase else { throw CocoaError(.fileReadUnknown) }
          case 1:
            guard Set(board.pasteboardItems?.first?.types ?? []) == [.png, PasteboardPoller.marker]
            else { throw CocoaError(.fileReadUnknown) }
          case 2:
            let expected = urls.map(\.absoluteString).sorted()
            let actual = board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) }.sorted()
            let beforeDrag = board.changeCount
            let writers = list.table.writersForSelection?().compactMap { $0 as? NSURL }
            guard actual == expected, writers?.compactMap(\.absoluteString).sorted() == expected,
                  board.changeCount == beforeDrag + 1,
                  board.pasteboardItems?.compactMap({ $0.string(forType: .fileURL) }).sorted() == expected
            else { throw CocoaError(.fileReadUnknown) }
          default: break
          }
          poller.poll(source: "test")
          guard try store.activeClips(limit: 100) == originalHistory else { throw CocoaError(.fileReadUnknown) }
          if isVisible { close() }
        }
      }
    }

    defaults.set(PasteTriggerMode.confirm.rawValue, forKey: PasteTriggerMode.key)
    openers[0]()
    let rows = list.rows
    guard let previous = rows.firstIndex(where: { $0.id == text.id }), previous > 0
    else { throw CocoaError(.fileReadUnknown) }
    list.select(previous - 1)
    focusHistoryList()
    sendEvent(try keys(.keyDown, 125))
    guard current?.id == text.id, board.string(forType: .string) == phrase
    else { print("FAIL arrow clipboard sync"); throw CocoaError(.fileReadUnknown) }
    print("PASS clipboard matrix: 2 trigger modes × 3 entry routes × 5 selections and invalid action guards, plus arrow sync")
  }

  package func verifyHistoryStress() throws {
    let board = poller.board
    guard board.name != .general else { throw CocoaError(.fileWriteNoPermission) }
    if isVisible { close() }
    defer { close() }
    toggle()
    search.stringValue = "missing-chaos-fixture"
    filter()
    focusHistoryList()
    let change = board.changeCount
    func press(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
      else { throw CocoaError(.fileReadUnknown) }
      sendEvent(event)
    }
    let shortcuts: [(UInt16, NSEvent.ModifierFlags)] = [
      (125, []), (126, []), (125, .shift), (36, []), (49, []), (0, .command),
      (18, .command), (35, .command), (51, .command), (6, .command), (31, .command), (36, .option),
    ]
    for (code, flags) in shortcuts {
      try press(code, flags)
      guard current == nil, !quickLookActive, board.changeCount == change, isVisible
      else { print("FAIL empty history shortcut", code); throw CocoaError(.fileReadUnknown) }
    }
    invertSelection()
    for _ in 0..<10 {
      toggleMini()
      guard let mini, mini.files.document == nil else { throw CocoaError(.fileReadUnknown) }
      mini.previous.run()
      mini.next.run()
      mini.pasteButton.run()
      toggleMini()
      guard current == nil, board.changeCount == change else { throw CocoaError(.fileReadUnknown) }
    }
    for _ in 0..<4 {
      search.stringValue = "stale-debounce"
      controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
      close()
      toggle()
    }
    search.stringValue = "missing-chaos-fixture"
    controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
    filters.selectedSegment = 1
    filter()
    RunLoop.main.run(until: Date().addingTimeInterval(0.18))
    guard list.rows.isEmpty, filters.selectedSegment == 1 else { throw CocoaError(.fileReadUnknown) }

    let prompt = "clipstage-chaos-text-" + String(repeating: "🙂\u{200B}A", count: 6_000)
    let long = try ClipPayload(kind: "text", text: prompt,
      assets: [("public.utf8-plain-text", Data(prompt.utf8))]).save(store, source: nil)
    reload()
    filters.selectedSegment = 0
    search.stringValue = "clipstage-chaos-text-"
    filter()
    guard current?.id == long.id else { throw CocoaError(.fileReadUnknown) }
    for _ in 0..<3 {
      demote()
      guard current == nil else { throw CocoaError(.fileReadUnknown) }
      focusHistoryList()
      try press(6, .command)
      guard current?.id == long.id else { throw CocoaError(.fileReadUnknown) }
    }
    try clickTestRow(0)
    guard board.string(forType: .string) == prompt else { throw CocoaError(.fileReadUnknown) }

    var stale = long
    stale.title = "stale duplicate"
    list.show([long, stale, long], select: long.id)
    guard list.rows == [long], list.table.numberOfRows == 1, current?.id == long.id
    else { throw CocoaError(.fileReadUnknown) }
    busy = true
    toggle()
    busy = false
    guard isVisible else { throw CocoaError(.fileReadUnknown) }
    print("PASS duplicate history IDs keep first row; busy panel rejects toggle")

    let table = list.table
    let row = table.rect(ofRow: 0)
    let point = table.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
    guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
      timestamp: 0, windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
      let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: windowNumber, context: nil, characters: "\u{1b}",
      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
    else { throw CocoaError(.fileReadUnknown) }
    let beforeDrag = board.changeCount
    NSApp.postEvent(escape, atStart: true)
    table.mouseDown(with: down)
    guard !table.exporting, isVisible, board.changeCount == beforeDrag
    else { throw CocoaError(.fileReadUnknown) }
    print("PASS empty history shortcuts, ten mini cycles, stale search, batch undo, Unicode, drag Esc")
  }

  package func verifyHistoryRangeAndMarquee() throws {
    let board = poller.board
    guard board.name != .general else { throw CocoaError(.fileWriteNoPermission) }
    let saved = defaults.object(forKey: PasteTriggerMode.key)
    let table = list.table
    let beforeGeneral = NSPasteboard.general.changeCount
    var exported = false
    table.startDrag = { _, _ in exported = true }
    defer {
      table.startDrag = nil
      close()
      defaults.set(saved, forKey: PasteTriggerMode.key)
      refreshPasteTrigger()
    }
    let prefix = "clipstage-range-marquee-"
    for index in 0..<5 {
      let text = prefix + String(index)
      _ = try ClipPayload(kind: "text", text: text,
                          assets: [("public.utf8-plain-text", Data(text.utf8))]).save(store, source: nil)
    }
    func open(_ mode: PasteTriggerMode) throws {
      if isVisible { close() }
      defaults.set(mode.rawValue, forKey: PasteTriggerMode.key)
      refreshPasteTrigger()
      toggle()
      search.stringValue = prefix
      filter()
      contentView?.layoutSubtreeIfNeeded()
      list.layoutSubtreeIfNeeded()
      table.layoutSubtreeIfNeeded()
      guard list.rows.count == 5 else { throw CocoaError(.fileReadUnknown) }
    }
    func key(_ type: NSEvent.EventType, _ code: UInt16) throws -> NSEvent {
      guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
      else { throw CocoaError(.fileReadUnknown) }
      return event
    }
    func mouse(_ type: NSEvent.EventType, _ point: NSPoint, flags: NSEvent.ModifierFlags) throws -> NSEvent {
      guard let event = NSEvent.mouseEvent(with: type, location: table.convert(point, to: nil),
        modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw CocoaError(.fileReadUnknown) }
      return event
    }
    func point(_ index: Int, x: CGFloat = 80) -> NSPoint { .init(x: x, y: table.rect(ofRow: index).midY) }
    func text(in range: ClosedRange<Int>) -> String {
      range.compactMap { list.rows[$0].text }.joined(separator: "\n")
    }
    func drag(from start: NSPoint, to end: NSPoint, flags: NSEvent.ModifierFlags,
              cancel: Bool = false, directlyToTable: Bool = false) throws {
      guard table.visibleRect.contains(start), table.visibleRect.contains(end) else {
        print("FAIL marquee fixture bounds", start, end, table.visibleRect)
        throw CocoaError(.fileReadUnknown)
      }
      if cancel {
        NSApp.postEvent(try key(.keyDown, 53), atStart: true)
      } else {
        NSApp.postEvent(try mouse(.leftMouseUp, end, flags: flags), atStart: true)
      }
      NSApp.postEvent(try mouse(.leftMouseDragged, end, flags: flags), atStart: true)
      let down = try mouse(.leftMouseDown, start, flags: flags)
      if directlyToTable { table.mouseDown(with: down) } else { sendEvent(down) }
    }

    for mode in [PasteTriggerMode.confirm, .doubleClick] {
      try open(mode)
      try clickTestRow(0)
      try sendEvent(mouse(.leftMouseDown, point(3), flags: .shift))
      guard table.selectedRowIndexes == IndexSet(integersIn: 0...3),
            board.string(forType: .string) == text(in: 0...3) else {
        print("FAIL shift extension", mode.rawValue); throw CocoaError(.fileReadUnknown)
      }
      try sendEvent(mouse(.leftMouseDown, point(1), flags: .shift))
      guard table.selectedRowIndexes == [0, 1], table.selectionAnchor == 0,
            board.string(forType: .string) == text(in: 0...1) else {
        print("FAIL shift contraction", mode.rawValue); throw CocoaError(.fileReadUnknown)
      }
    }

    for mode in PasteTriggerMode.allCases {
      try open(mode)
      try clickTestRow(0)
      try sendEvent(mouse(.leftMouseDown, point(1), flags: .command))
      let beforeDoubleClick = board.changeCount
      let expectedDoubleClick = text(in: 0...1)
      try clickTestRow(1)
      guard isVisible, table.selectedRowIndexes == [0, 1], board.changeCount == beforeDoubleClick
      else { print("FAIL first click collapsed multi-selection"); throw CocoaError(.fileReadUnknown) }
      try clickTestRow(1, count: 2)
      guard !isVisible, board.string(forType: .string) == expectedDoubleClick
      else { print("FAIL selected row double-click lost a batch item"); throw CocoaError(.fileReadUnknown) }
    }

    try open(.doubleClick)
    try clickTestRow(0)
    try sendEvent(mouse(.leftMouseDown, point(1), flags: .command))
    try clickTestRow(1)
    try waitForDesignState("single click collapses multi-selection after the double-click interval") {
      table.selectedRowIndexes == [1]
    }
    guard isVisible, board.string(forType: .string) == list.rows[1].text else { throw CocoaError(.fileReadUnknown) }
    selectAllHistory()
    guard table.selectedRowIndexes == IndexSet(integersIn: 0...4),
          board.string(forType: .string) == text(in: 0...4) else { throw CocoaError(.fileReadUnknown) }
    list.select(0)
    invertSelection()
    guard table.selectedRowIndexes == IndexSet(integersIn: 1...4),
          board.string(forType: .string) == text(in: 1...4) else { throw CocoaError(.fileReadUnknown) }
    print("PASS double-click preserves selection, single click collapses after the system interval")

    try open(.confirm)
    let last = table.rect(ofRow: 4)
    let empty = NSPoint(x: 42, y: last.maxY + 8)
    guard table.row(at: empty) == -1 else { throw CocoaError(.fileReadUnknown) }
    try drag(from: empty, to: point(2, x: 120), flags: [])
    guard isVisible, table.marqueeRect == nil,
          table.selectedRowIndexes == IndexSet(integersIn: 2...4),
          board.string(forType: .string) == text(in: 2...4) else {
      print("FAIL empty area marquee", table.selectedRowIndexes); throw CocoaError(.fileReadUnknown)
    }
    try drag(from: point(1), to: point(3, x: 120), flags: .option)
    guard isVisible, table.marqueeRect == nil, table.selectedRowIndexes == [1, 2, 3],
          board.string(forType: .string) == text(in: 1...3) else {
      print("FAIL Option marquee"); throw CocoaError(.fileReadUnknown)
    }
    let rightEdge = table.rect(ofRow: 0).maxX - 8
    // The synthetic coordinate can overlap the overlay scroller. Exercise the table's trailing zone directly.
    try drag(from: point(0, x: rightEdge), to: point(2), flags: [], directlyToTable: true)
    guard isVisible, table.marqueeRect == nil, table.selectedRowIndexes == [0, 1, 2],
          board.string(forType: .string) == text(in: 0...2), !exported else {
      print("FAIL trailing margin marquee", isVisible, table.marqueeRect as Any, table.selectedRowIndexes,
            board.string(forType: .string) == text(in: 0...2), exported)
      throw CocoaError(.fileReadUnknown)
    }
    let beforeCancel = board.changeCount
    try drag(from: point(1), to: point(3, x: 120), flags: .option, cancel: true)
    guard isVisible, table.marqueeRect == nil, table.selectedRowIndexes == [0, 1, 2],
          board.changeCount == beforeCancel else { throw CocoaError(.fileReadUnknown) }

    try open(.doubleClick)
    try drag(from: point(1), to: point(2, x: 120), flags: .option)
    let beforeRelease = board.changeCount
    sendEvent(try key(.flagsChanged, 58))
    guard isVisible, table.marqueeRect == nil, table.selectedRowIndexes == [1, 2],
          board.changeCount == beforeRelease, board.string(forType: .string) == text(in: 1...2),
          !exported, NSPasteboard.general.changeCount == beforeGeneral
    else { print("FAIL marquee selection or clipboard isolation"); throw CocoaError(.fileReadUnknown) }
    print("PASS Shift click anchor, marquee hit testing, cancel and export isolation")
  }

  private func verifyMarksLane(_ render: (NSWindow, String) throws -> Void) throws {
    let bytes = Data("marked lane fixture".utf8)
    let type = NSPasteboard.PasteboardType.string.rawValue
    let ids = try ["marks-ui-1", "marks-ui-2"].map { fingerprint in
      try store.ingest(kind: "text", title: "Marked fixture", text: "marked lane fixture",
                       assets: [(type, bytes)], fingerprint: fingerprint, sourceBundle: nil,
                       contentHash: "marks-ui-key", smart: false).id
    }
    try store.setPinned(ids[0], true)
    reload()
    toggleMark()
    guard list.rows.count == 2, list.rows.allSatisfy(\.isMarked),
          list.rows.contains(where: { $0.isMarked && $0.pinned }) else { throw CocoaError(.fileReadUnknown) }
    let before = poller.board.changeCount
    lanes.selectedSegment = 1
    switchLane()
    guard list.rows.count == 1, list.rows.first?.isMarked == true,
          poller.board.changeCount == before else { throw CocoaError(.fileReadUnknown) }
    try render(self, "marks")
    demote()
    guard list.rows.isEmpty, try store.recordClips().isEmpty else { throw CocoaError(.fileReadUnknown) }
    lanes.selectedSegment = 0
    switchLane()
    guard list.rows.count == 2, list.rows.allSatisfy({ !$0.isMarked }) else { throw CocoaError(.fileReadUnknown) }
    try store.reset()
    reload()
    clearMarkUndo()
    print("PASS Marks lane, duplicate badges, browse isolation and permanent unmark")
  }

  private func verifyInlineBookmarks(_ render: (NSWindow, String) throws -> Void) throws {
    let table = list.table
    let board = poller.board
    let type = NSPasteboard.PasteboardType.string.rawValue
    let originalStartDrag = table.startDrag
    var exported = false
    table.startDrag = { _, _ in exported = true }
    defer { table.startDrag = originalStartDrag }
    for i in 0..<3 {
      let text = "Inline bookmark fixture \(i + 1)"
      let row = try store.ingest(kind: "text", title: text, text: text, assets: [(type, Data(text.utf8))],
                                 fingerprint: text, sourceBundle: nil, contentHash: nil, smart: false)
      if i == 0 { try store.setPinned(row.id, true) }
    }
    reload()
    contentView?.layoutSubtreeIfNeeded()
    let selected: IndexSet = [1, 2]
    table.selectRowIndexes(selected, byExtendingSelection: false)
    table.setSelectionAnchor(1)
    let pinned = list.rows[0]
    let before = board.changeCount
    let liveGeneration = NSPasteboard.general.changeCount

    func cell() throws -> HistoryCell {
      table.layoutSubtreeIfNeeded()
      guard let view = table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? HistoryCell else {
        throw CocoaError(.fileReadUnknown)
      }
      view.layoutSubtreeIfNeeded()
      return view
    }
    func performGesture(count: Int = 1, flags: NSEvent.ModifierFlags = [], drag: Bool = false) throws {
      let view = try cell()
      let frame = view.bookmark.frame
      let start = view.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
      let end = drag ? NSPoint(x: start.x - 35, y: start.y + 8) : start
      func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
        guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
          eventNumber: 1, clickCount: count, pressure: 1) else { throw CocoaError(.fileReadUnknown) }
        return event
      }
      NSApp.postEvent(try event(.leftMouseUp, end), atStart: true)
      if drag { NSApp.postEvent(try event(.leftMouseDragged, end), atStart: true) }
      sendEvent(try event(.leftMouseDown, start))
    }

    let hollow = try cell()
    guard hollow.bookmark.accessibilityLabel() == L("标记此条"),
          !hollow.badge.isHidden, !hollow.bookmark.frame.intersects(hollow.badge.frame),
          !hollow.heading.frame.intersects(hollow.bookmark.frame) else { throw CocoaError(.fileReadUnknown) }
    try performGesture(flags: [.option, .shift], drag: true)
    guard try store.markCount() == 0, table.marqueeRect == nil, !exported else { throw CocoaError(.fileReadUnknown) }

    try performGesture(flags: .command)
    guard try store.markCount() == 1, list.rows.first?.id == pinned.id,
          list.rows.first?.isMarked == true, try cell().bookmark.accessibilityLabel() == L("取消此条标记")
    else { throw CocoaError(.fileReadUnknown) }
    try render(self, "inline-bookmarks")
    try performGesture(count: 2)
    guard try store.markCount() == 1 else { throw CocoaError(.fileReadUnknown) }
    try performGesture()
    guard try store.markCount() == 0, list.rows.first?.isMarked == false,
          table.selectedRowIndexes == selected, table.selectionAnchor == 1,
          board.changeCount == before, NSPasteboard.general.changeCount == liveGeneration,
          !exported, table.marqueeRect == nil, isVisible else { throw CocoaError(.fileReadUnknown) }

    lanes.selectedSegment = 1
    switchLane()
    undoUnmark()
    guard try store.markCount() == 1, list.rows.first?.isMarked == true else { throw CocoaError(.fileReadUnknown) }
    guard makeFirstResponder(search), let searchEditor = search.currentEditor(), firstResponder === searchEditor
    else { throw CocoaError(.fileReadUnknown) }
    try performGesture()
    guard try store.markCount() == 0, list.rows.isEmpty, try store.recordClips().isEmpty,
          board.changeCount == before, firstResponder === table else { throw CocoaError(.fileReadUnknown) }
    guard let undo = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                     context: nil, characters: "z", charactersIgnoringModifiers: "z",
                                     isARepeat: false, keyCode: 6) else { throw CocoaError(.fileReadUnknown) }
    sendEvent(undo)
    guard try store.markCount() == 1, list.rows.first?.isMarked == true, board.changeCount == before
    else { throw CocoaError(.fileReadUnknown) }
    print("PASS inline bookmark click moves search focus to list and Command-Z restores mark")
    try store.reset()
    clearMarkUndo()
    lanes.selectedSegment = 0
    switchLane()
    print("PASS inline bookmark symbols, clicks, undo and pasteboard, drag, marquee and selection isolation")
  }

  private func verifyMarkSafety() throws {
    let type = NSPasteboard.PasteboardType.string.rawValue
    let originalLimit = defaults.object(forKey: "markLimit")
    let originalHistoryLimit = limit
    let originalConfirm = confirmUnmark
    defer {
      defaults.set(originalLimit, forKey: "markLimit")
      limit = originalHistoryLimit
      confirmUnmark = originalConfirm
      lanes.selectedSegment = 0
      switchLane()
      clearMarkUndo()
    }
    defaults.set(10, forKey: "markLimit")
    limit = 20
    for i in 0..<11 {
      let text = "Batch mark fixture \(i)"
      try store.ingest(kind: "text", title: text, text: text, assets: [(type, Data(text.utf8))],
                       fingerprint: text, sourceBundle: nil, contentHash: nil, smart: false)
    }
    let url = store.dbURL.deletingLastPathComponent().appendingPathComponent("missing-mark-file")
    let file = try store.ingest(kind: "files", title: "Missing file fixture", text: url.path,
                                assets: [("public.file-url", Data(url.absoluteString.utf8))],
                                fingerprint: "missing-file-fixture", sourceBundle: nil, contentHash: nil, smart: false)
    try store.addMark(for: file.id, limit: 10, hash: { $0.contentHash })
    reload()
    list.table.selectRowIndexes(IndexSet(list.rows.indices.filter { list.rows[$0].kind == "text" }), byExtendingSelection: false)
    toggleMark()
    guard try store.markCount() == 10, list.rows.filter({ $0.kind == "text" && !$0.isMarked }).count == 2 else {
      throw CocoaError(.fileReadUnknown)
    }
    lanes.selectedSegment = 1
    switchLane()
    guard search.placeholderString?.hasPrefix(L("搜索标记")) == true,
          list.table.menu?.items.first(where: { $0.action == #selector(pin) })?.isHidden == true,
          let missing = list.rows.firstIndex(where: { $0.kind == "files" }) else { throw CocoaError(.fileReadUnknown) }
    list.select(missing)
    guard workspace.info.stringValue == L("原文件已移动或删除") else { throw CocoaError(.fileReadUnknown) }
    let board = poller.board
    guard PasteboardWriter.write([(type, Data("before browsing marks".utf8))], to: board)
    else { throw CocoaError(.fileWriteUnknown) }
    let generation = board.changeCount
    copyOnly()
    paste()
    guard board.changeCount == generation, isVisible else { throw CocoaError(.fileReadUnknown) }
    toggleMini()
    guard let compact = mini, board.changeCount == generation
    else { print("FAIL mini entry copied a missing marked file"); throw CocoaError(.fileReadUnknown) }
    compact.pasteButton.run()
    guard isVisible, board.changeCount == generation else { throw CocoaError(.fileReadUnknown) }
    compact.step(missing == 0 ? 1 : -1)
    guard current?.kind == "text", let markedText = current?.text else { throw CocoaError(.fileReadUnknown) }
    toggleMini()
    toggleMini()
    guard let reopened = mini, board.changeCount == generation, board.string(forType: .string) == "before browsing marks"
    else { print("FAIL mini navigation or re-entry copied a mark"); throw CocoaError(.fileReadUnknown) }
    reopened.pasteButton.run()
    guard !isVisible, board.string(forType: .string) == markedText,
          board.types?.contains(PasteboardPoller.marker) == false
    else { print("FAIL explicit mini mark paste"); throw CocoaError(.fileReadUnknown) }
    toggle()
    print("PASS mini Marks browsing, missing-file rejection and explicit single-item paste")

    list.table.selectRowIndexes([0, 1], byExtendingSelection: false)
    var confirmations = 0
    confirmUnmark = { _ in confirmations += 1; return false }
    demote()
    guard confirmations == 1, try store.markCount() == 10 else { throw CocoaError(.fileReadUnknown) }
    confirmUnmark = { _ in confirmations += 1; return true }
    let before = try store.marks()
    demote()
    guard confirmations == 2, try store.markCount() == 8 else { throw CocoaError(.fileReadUnknown) }
    undoUnmark()
    guard try store.marks() == before else { throw CocoaError(.fileReadUnknown) }
    undoUnmark()
    guard try store.markCount() == 10 else { throw CocoaError(.fileReadUnknown) }
    try store.reset()
    print("PASS mark bulk limit, missing file feedback, contextual menu, confirmation and one-step undo")
  }

  private func miniReturn(_ code: UInt16, _ flags: NSEvent.ModifierFlags, repeated: Bool = false) throws {
    let key = code == 76 ? "\u{3}" : "\r"
    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
      characters: key, charactersIgnoringModifiers: key, isARepeat: repeated, keyCode: code)
    else { throw CocoaError(.fileReadUnknown) }
    sendEvent(event)
  }

  private func verifyMiniPasteFormats() throws {
    let board = poller.board
    let text = "Mini rich text"
    let rich = Data(#"{\rtf1\ansi\b Mini rich text}"#.utf8)
    let row = try ClipPayload(kind: "rtf", text: text, assets: [
      ("public.utf8-plain-text", Data(text.utf8)), ("public.rtf", rich),
    ]).save(store, source: nil)
    try store.addMark(for: row.id, limit: 10)
    for lane in [0, 1] {
      lanes.selectedSegment = lane
      switchLane()
      for flags: NSEvent.ModifierFlags in [[], .shift] {
        guard current?.kind == "rtf" else { throw CocoaError(.fileReadUnknown) }
        board.clearContents()
        toggleMini()
        guard board.data(forType: .rtf) == (lane == 0 ? rich : nil)
        else { print("FAIL mini entry sync", lane); throw CocoaError(.fileReadUnknown) }
        let generation = board.changeCount
        let code: UInt16 = lane == 0 ? 36 : 76
        try miniReturn(code, flags, repeated: true)
        guard isVisible, board.changeCount == generation else { throw CocoaError(.fileReadUnknown) }
        try miniReturn(code, flags)
        guard !isVisible, board.changeCount != generation, board.string(forType: .string) == text,
              board.data(forType: .rtf) == (flags.isEmpty ? rich : nil),
              board.types?.contains(PasteboardPoller.marker) == (lane == 0)
        else { print("FAIL mini rich/plain paste", lane, code, flags); throw CocoaError(.fileReadUnknown) }
        toggle()
      }
    }
    try store.reset()
    lanes.selectedSegment = 0
    switchLane()
    print("PASS mini Return preserves RTF, Shift-Return strips formatting and repeated keys do nothing")
  }

  private func verifySmartActions() throws {
    let board = poller.board
    let type = NSPasteboard.PasteboardType.string.rawValue
    let samples: [(SmartTextAction, String, String)] = [
      (.formatJSON, #"{"a":[1]}"#, "{\n  \"a\": [\n    1\n  ]\n}"),
      (.trim, "  Abc \n", "Abc"),
      (.uppercase, "Abc", "ABC"),
      (.lowercase, "Abc", "abc"),
    ]
    guard let menu = list.table.menu,
          let entry = menu.items.first(where: { $0.identifier?.rawValue == "history.smartActions" }),
          let items = entry.submenu?.items.filter({ $0.action != nil }),
          items.count == SmartTextAction.allCases.count * 2 else { throw CocoaError(.fileReadUnknown) }
    func invoke(_ item: NSMenuItem) throws {
      guard let selector = item.action, NSApp.sendAction(selector, to: item.target, from: item)
      else { throw CocoaError(.fileReadUnknown) }
    }
    for lane in [0, 1] {
      for (action, raw, expected) in samples {
        try store.reset()
        let bytes = Data(raw.utf8)
        let original = try ClipPayload(kind: "text", text: raw, assets: [(type, bytes)]).save(store, source: nil)
        if lane == 1 {
          try store.addMark(for: original.id, limit: 10)
          try store.hardDelete(original.id)
        }
        lanes.selectedSegment = lane
        switchLane()
        menuNeedsUpdate(menu)
        let marks = try store.marks()
        let before = try store.activeClips(limit: 20)
        guard !entry.isHidden, let source = current, source.text == raw,
              let index = SmartTextAction.allCases.firstIndex(of: action) else { throw CocoaError(.fileReadUnknown) }
        try invoke(items[index])
        guard board.string(forType: .string) == expected, board.types?.contains(PasteboardPoller.marker) == true,
              try store.activeClips(limit: 20) == before else { throw CocoaError(.fileReadUnknown) }
        let generation = board.changeCount
        try invoke(items[index + SmartTextAction.allCases.count])
        let rows = try store.activeClips(limit: 20)
        guard rows.count == before.count + 1, rows.first?.text == expected, Array(rows.dropFirst()) == before,
              try store.marks() == marks, try store.assets(for: source.id).first?.1 == bytes,
              board.changeCount == generation else { throw CocoaError(.fileReadUnknown) }
      }
    }
    // Invalid JSON must leave both destinations and the selected snapshot untouched.
    let generation = board.changeCount
    let before = try store.activeClips(limit: 20)
    let marks = try store.marks()
    for copy in [true, false] {
      do {
        try runSmartAction(.formatJSON, copy: copy)
        throw CocoaError(.fileReadUnknown)
      } catch SmartTextAction.Failure.invalidJSONContainer {}
    }
    guard board.changeCount == generation, try store.activeClips(limit: 20) == before,
          try store.marks() == marks else { throw CocoaError(.fileReadUnknown) }
    print("PASS Invalid JSON leaves clipboard, history and detached mark unchanged")
    lanes.selectedSegment = 0
    try store.reset()
    switchLane()
    print("PASS Smart Actions copy marked results and save separate history rows without rewriting source")
  }

  package func exerciseDesign(_ render: (NSWindow, String) throws -> Void) throws {
    guard poller.board.name != .general else { throw CocoaError(.fileWriteNoPermission) }
    let payload = "clipstage-qr-check"
    guard let symbol = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(payload.utf8)])?.outputImage
    else { throw CocoaError(.fileReadUnknown) }
    let extent = symbol.extent.insetBy(dx: -5, dy: -5)
    let padded = symbol.composited(over: CIImage(color: .white).cropped(to: extent))
      .transformed(by: .init(scaleX: 10, y: 10))
    guard let qrImage = CIContext().createCGImage(padded, from: padded.extent)
    else { throw CocoaError(.fileReadUnknown) }
    let qr = VNDetectBarcodesRequest()
    qr.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: qrImage).perform([qr])
    let codes = (qr.results ?? []).compactMap { $0.payloadStringValue }
    let combined = CaptureEditor.recognitionResult("OCR", codes: codes)
    guard codes == [payload], combined == "OCR\n\n" + L("二维码") + "\n" + payload,
      PasteboardWriter.copyRecognitionResult(combined, to: poller.board),
      poller.board.string(forType: .string) == combined,
      poller.board.types?.contains(PasteboardPoller.marker) == true else { throw CocoaError(.fileReadUnknown) }
    print("PASS Vision QR and OCR private board")
    try store.reset()
    toggle()
    guard allowsToolTipsWhenApplicationIsInactive,
          [workspace.longShot, workspace.camera, workspace.windowShot, workspace.above, workspace.mini,
           workspace.prefs, workspace.viewer, workspace.pin, workspace.bookmark, workspace.trash, workspace.copy]
            .allSatisfy({ $0.toolTip?.contains(" · ") == true }) else { throw CocoaError(.fileReadUnknown) }
    toggleMini()
    guard mini?.window?.allowsToolTipsWhenApplicationIsInactive == true,
          [mini?.above, mini?.previous, mini?.next].allSatisfy({ $0?.toolTip?.contains(" · ") == true })
    else { throw CocoaError(.fileReadUnknown) }
    toggleMini()
    lanes.selectedSegment = 1
    switchLane()
    guard workspace.trash.toolTip == ToolHints.text("取消标记", shortcut: "⌘⌫") else { throw CocoaError(.fileReadUnknown) }
    lanes.selectedSegment = 0
    switchLane()
    print("PASS inactive history and mini tooltips and Marks removal wording")
    try verifyMarksLane(render)
    try verifyInlineBookmarks(render)
    try verifyMarkSafety()
    try verifyMiniPasteFormats()
    try verifySmartActions()
    try render(self, "empty")
    poller.pausedByUser = true
    workspace.update()
    try render(self, "paused")
    poller.pausedByUser = false
    guard
      let cg = CGContext(
        data: nil, width: 4096, height: 2160, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.fileReadUnknown) }
    cg.setFillColor(NSColor.systemIndigo.cgColor)
    cg.fill(.init(x: 0, y: 0, width: 4096, height: 2160))
    cg.setFillColor(NSColor.white.cgColor)
    cg.fill(.init(x: 512, y: 320, width: 1450, height: 1520))
    cg.setFillColor(NSColor.systemMint.cgColor)
    cg.fill(.init(x: 2100, y: 320, width: 1450, height: 1520))
    guard let image = cg.makeImage() else { throw CocoaError(.fileReadUnknown) }
    let imageRow = try ClipPayload.image(image).save(store, source: "app.ClipStage")
    reload()
    try waitForDesignState("decoded main preview") {
      workspace.cachedImagePreview(for: imageRow) != nil
    }
    guard let previewImage = workspace.photo.image,
          previewImage === workspace.cachedImagePreview(for: imageRow), previewImage.size.width <= 2048
    else { throw CocoaError(.fileReadUnknown) }
    workspace.update()
    guard workspace.photo.image === previewImage else { throw CocoaError(.fileReadUnknown) }
    search.stringValue = "no-image-cache-result"
    filter()
    guard workspace.photo.image == nil, workspace.cachedImagePreview(for: imageRow) === previewImage
    else { throw CocoaError(.fileReadUnknown) }
    search.stringValue = ""
    filter()
    guard workspace.photo.image === previewImage else { throw CocoaError(.fileReadUnknown) }
    close()
    guard workspace.photo.image == nil, workspace.cachedImagePreview(for: imageRow) == nil
    else { print("FAIL cache release on close"); throw CocoaError(.fileReadUnknown) }
    toggle()
    search.stringValue = "no-image-cache-result"
    filter()
    RunLoop.main.run(until: Date().addingTimeInterval(0.06))
    guard workspace.photo.image == nil, workspace.cachedImagePreview(for: imageRow) == nil
    else { print("FAIL stale image update"); throw CocoaError(.fileReadUnknown) }
    search.stringValue = ""
    filter()
    try waitForDesignState("decoded preview after reopen") {
      workspace.cachedImagePreview(for: imageRow) != nil
    }
    print("PASS asynchronous image preview, cache reuse, cancellation and release on close")
    try render(self, "image")
    let centerPoint = NSPoint(x: workspace.photo.frame.midX, y: workspace.photo.frame.midY)
    guard
      workspace.hitTest(workspace.convert(centerPoint, to: workspace.superview)) === workspace.photo
    else {
      print("FAIL photo hit test")
      throw CocoaError(.fileReadUnknown)
    }
    defaults.set("ja-JP", forKey: "ocrLanguage")
    defaults.set("fr", forKey: "translationTarget")
    guard CaptureLanguages.recognition(defaults) == ["ja-JP"],
      CaptureLanguages.target(defaults, source: "en") == "fr"
    else { throw CocoaError(.fileReadUnknown) }
    defaults.removeObject(forKey: "ocrLanguage")
    defaults.removeObject(forKey: "translationTarget")
    print("PASS OCR and translation setting routes")
    guard let brand = workspace.brand.image?.tiffRepresentation,
          brand == clipStageAppIcon().tiffRepresentation,
          workspace.brand.frame.width == 26
    else { print("FAIL shared app icon"); throw CocoaError(.fileReadUnknown) }
    let generalBeforeDrag = NSPasteboard.general.changeCount
    guard let pictureIndex = list.rows.firstIndex(where: { $0.kind == "image" })
    else { throw CocoaError(.fileReadUnknown) }
    list.select(pictureIndex)
    guard let writer = list.table.writersForSelection?().first as? NSURL,
          writer.isFileURL, writer.host == nil, writer.pathExtension == "png",
          let path = writer.path,
          let png = try store.assets(for: list.rows[pictureIndex].id).first(where: { $0.0 == "public.png" })?.1,
          try Data(contentsOf: URL(fileURLWithPath: path)) == png,
          try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600,
          try FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: path)
            .deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700,
          poller.board.data(forType: .png) == png,
          NSPasteboard.general.changeCount == generalBeforeDrag
    else { print("FAIL native image drag"); throw CocoaError(.fileReadUnknown) }
    let area = CGRect(x: -1200, y: 40, width: 1100, height: 800)
    let outside = CGRect(x: 3000, y: -300, width: 1800, height: 500)
    guard ScreenRecovery.clamp(outside, to: area) == CGRect(x: -1200, y: 40, width: 1100, height: 500)
    else { throw CocoaError(.fileReadUnknown) }
    let originalFrame = frame
    workspace.above.run()
    guard staysAbove else { throw CocoaError(.fileReadUnknown) }
    workspace.mini.run()
    guard let compact = mini, frame.width == 284, compact.preview.image != nil else {
      print("FAIL mini bounds", frame.size, mini?.preview.image != nil)
      throw CocoaError(.fileReadUnknown)
    }
    try render(self, "mini-image")
    let imageGeneration = poller.board.changeCount
    try miniReturn(36, .shift)
    guard isVisible, mini === compact, poller.board.changeCount == imageGeneration
    else { print("FAIL mini Shift-Return pasted an image"); throw CocoaError(.fileReadUnknown) }
    guard let photo = current else { throw CocoaError(.fileReadUnknown) }
    hoverDetail.present(photo)
    guard let photoDetail = hoverDetail.detail, photoDetail.isVisible,
      (hoverDetail.body?.documentView as? NSImageView)?.image?.size.width == 4096
    else { throw CocoaError(.fileReadUnknown) }
    try render(photoDetail, "hover-image")
    hoverDetail.dismiss()
    let originalViewer = viewer
    let viewers = Stages(store: store, defaults: defaults)
    viewers.board = poller.board
    viewer = { row in viewers.show(row, viewer: true) }
    compact.preview.run()
    toggleMini()
    workspace.viewer.run()
    guard viewers.count == 2, viewers.windows[0].frame != viewers.windows[1].frame,
      viewers.windows[0].scroll.documentView is NSImageView, isVisible,
      frame.size == originalFrame.size
    else { throw CocoaError(.fileReadUnknown) }
    let layer = viewers.windows[1]
    guard layer.styleMask.contains(.fullSizeContentView), layer.slider.window === layer,
      layer.slider.accessibilityIdentifier() == "stage.opacity" else { throw CocoaError(.fileReadUnknown) }
    guard let yellow = layer.standardWindowButton(.miniaturizeButton) else { throw CocoaError(.fileReadUnknown) }
    layer.contentView?.layoutSubtreeIfNeeded()
    let center = layer.slider.convert(layer.slider.bounds, to: nil)
    guard var root = layer.contentView else { throw CocoaError(.fileReadUnknown) }
    while let parent = root.superview { root = parent }
    let point = root.convert(NSPoint(x: center.midX, y: center.midY), from: nil)
    let offset = abs(yellow.convert(yellow.bounds, to: nil).midY - center.midY)
    guard yellow.isEnabled, offset <= 4, root.hitTest(point) === layer.slider else {
      print("FAIL viewer controls", yellow.isEnabled, offset, root.hitTest(point) as Any)
      throw CocoaError(.fileReadUnknown)
    }
    print("PASS viewer miniaturize enabled and slider hit test")
    layer.slider.doubleValue = 0.6
    layer.opacity()
    guard abs(layer.alphaValue - 0.6) < 0.01, layer.scroll.alphaValue == 1 else { throw CocoaError(.fileReadUnknown) }
    layer.slider.doubleValue = 1
    layer.opacity()
    try render(layer, "image-viewer")
    layer.topButton.performClick(nil)
    guard layer.level == .normal, layer.isVisible, viewers.windows[0].isFloatingPanel else {
      throw CocoaError(.fileReadUnknown)
    }
    layer.topButton.performClick(nil)
    let initialScale = layer.scroll.magnification
    layer.setContentSize(.init(width: 470, height: 330))
    layer.contentView?.layoutSubtreeIfNeeded()
    let reduced = layer.scroll.magnification
    guard reduced < initialScale else {
      print("FAIL resize", initialScale, reduced)
      throw CocoaError(.fileReadUnknown)
    }
    try render(layer, "image-resized")
    layer.scroll.magnification = reduced * 2
    layer.setContentSize(.init(width: 860, height: 560))
    layer.contentView?.layoutSubtreeIfNeeded()
    guard abs(layer.scroll.magnification - initialScale * 2) < 0.02 else {
      print("FAIL relative zoom")
      throw CocoaError(.fileReadUnknown)
    }
    print("PASS image fits resize and preserves manual magnification")
    guard let zoom = layer.zoomControls else { throw CocoaError(.fileReadUnknown) }
    try zoom.verifyScale()
    func stageZoomKey(_ key: String, flags: NSEvent.ModifierFlags = .command) throws {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: layer.windowNumber, context: nil, characters: key,
        charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0),
        layer.performKeyEquivalent(with: event)
      else { print("FAIL stage zoom key", key); throw CocoaError(.fileReadUnknown) }
    }
    try stageZoomKey("+", flags: [.command, .shift])
    guard abs(layer.scroll.magnification - 1.25) < 0.001 else { throw CocoaError(.fileReadUnknown) }
    try stageZoomKey("-")
    guard abs(layer.scroll.magnification - 1) < 0.001 else { throw CocoaError(.fileReadUnknown) }
    try stageZoomKey("=")
    try stageZoomKey("0")
    guard layer.scroll.magnification == 1 else { throw CocoaError(.fileReadUnknown) }
    zoom.setScale(exp2(zoom.slider.minValue))
    let floor = layer.scroll.magnification
    try stageZoomKey("-")
    guard abs(layer.scroll.magnification - floor) < 0.001,
          abs(zoom.slider.doubleValue - zoom.slider.minValue) < 0.001,
          zoom.percent.title == String(format: "%.0f%%", floor * 100)
    else { print("FAIL stage keyboard zoom floor"); throw CocoaError(.fileReadUnknown) }
    try stageZoomKey("0")
    guard zoom.convert(zoom.bounds, to: nil).maxY <= layer.scroll.convert(layer.scroll.bounds, to: nil).minY + 1,
          zoom.convert(zoom.bounds, to: nil).maxY < center.minY else {
      print("FAIL overlapping stage controls"); throw CocoaError(.fileReadUnknown)
    }
    print("PASS stage center zoom, live magnification sync, shortcuts and opacity separation")
    viewers.closeAll()
    toggleAbove()
    viewer = originalViewer
    print("PASS pinned history, thumbnail, restore and independent image windows")
    let editor = CaptureEditor(
      image, region: .init(x: 0, y: 0, width: 900, height: 440), allowScroll: true, board: poller.board)
    var reselected = false
    editor.reselect = { reselected = true }
    editor.orderFrontRegardless()
    var submissions = 0
    editor.submit = { _, _ in submissions += 1 }
    for repeated in [true, false] {
      guard let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: editor.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36)
      else { throw CocoaError(.fileReadUnknown) }
      editor.sendEvent(enter)
      guard submissions == (repeated ? 0 : 1) else { throw CocoaError(.fileReadUnknown) }
    }
    editor.submit = { _, _ in }
    print("PASS repeated Return cannot submit a second capture")
    try render(editor, "editor")
    try editor.verifyMarkupToolbar(render)
    try editor.verifyEditorKeys()
    try editor.verifyZoomDrawing()
    try verifyPermissionCard(render)
    guard SettingsWindow.keyLabel(49, " ") == "Space", SettingsWindow.keyLabel(122, nil) == "F1",
      SettingsWindow.keyLabel(123, nil) == "←"
    else { throw CocoaError(.fileReadUnknown) }
    for i in 0..<72 { viewers.saveFrame([0, 0, 0.5, 0.5], key: "stage.synthetic-\(i).0") }
    guard defaults.stringArray(forKey: "recentStageFrames")?.count == 64,
      defaults.object(forKey: "stage.synthetic-0.0") == nil
    else { throw CocoaError(.fileReadUnknown) }
    guard
      let down = NSEvent.mouseEvent(
        with: .leftMouseDown, location: .init(x: 100, y: 110), modifierFlags: [], timestamp: 0,
        windowNumber: editor.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
      let up = NSEvent.mouseEvent(
        with: .leftMouseUp, location: .init(x: 100, y: 110), modifierFlags: [], timestamp: 0,
        windowNumber: editor.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
    else { throw CocoaError(.fileReadUnknown) }
    editor.canvas.mode = .counter
    for _ in 0..<3 {
      editor.canvas.mouseDown(with: down)
      editor.canvas.mouseUp(with: up)
    }
    guard editor.canvas.edits.compactMap(\.ordinal) == [1,2,3] else { throw CocoaError(.fileReadUnknown) }
    editor.canvas.undoEdit()
    editor.canvas.redoEdit()
    guard editor.canvas.edits.last?.ordinal == 3 else { throw CocoaError(.fileReadUnknown) }
    editor.canvas.undoEdit()
    editor.canvas.mouseDown(with: down)
    editor.canvas.mouseUp(with: up)
    guard editor.canvas.edits.compactMap(\.ordinal) == [1,2,4], !editor.canvas.canRedo
    else { throw CocoaError(.fileReadUnknown) }
    editor.canvas.edits.removeAll()
    try verifySpotlight()
    print("PASS counter ordinals and spotlight pixels")
    for mode in [MarkupCanvas.Mode.box, .oval, .arrow, .pen, .mosaic, .spotlight] {
      editor.canvas.mode = mode
      editor.canvas.mouseDown(with: down)
      editor.canvas.mouseUp(with: up)
      guard editor.canvas.edits.isEmpty else { throw CocoaError(.fileReadUnknown) }
    }
    guard
      let p3 = CGContext(
        data: nil, width: 120, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.displayP3)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    else { throw CocoaError(.fileReadUnknown) }
    let canvas = MarkupCanvas(p3)
    canvas.edits = [
      .init(
        mode: .box, points: [.init(x: 10, y: 12), .init(x: 91, y: 63)], color: .systemRed, weight: 3
      )
    ]
    guard try canvas.flattened().colorSpace?.name == CGColorSpace.displayP3 else {
      throw CocoaError(.fileReadUnknown)
    }
    try verifyAutoScroll(render)
    var samplesTaken = 0
    var committed = false
    let hud = ScrollRecorder(rect: frame, defaults: defaults) {
      samplesTaken += 1
      return p3
    }
    hud.complete = { committed = $0 != nil }
    hud.start()
    hud.requestStop()
    RunLoop.main.run(until: Date().addingTimeInterval(0.22))
    guard samplesTaken == 1 && committed else {
      hud.abort()
      throw CocoaError(.fileReadUnknown)
    }
    print("PASS special keys, frame cap, no-op markup, P3 and stop without resampling")
    editor.canvas.edits = [
      .init(
        mode: .arrow, points: [.init(x: 840, y: 940), .init(x: 2500, y: 1420)], color: .systemRed,
        weight: 18)
    ]
    editor.refresh()
    try render(editor, "editor-marked")
    let annotated = try editor.canvas.flattened()
    guard annotated.width == image.width, annotated.height == image.height else {
      throw CocoaError(.fileWriteUnknown)
    }
    func undoKey(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
      guard
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
          windowNumber: editor.windowNumber, context: nil, characters: "z",
          charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)
      else { throw CocoaError(.fileReadUnknown) }
      return event
    }
    editor.sendEvent(try undoKey(.command))
    guard editor.canvas.edits.isEmpty, editor.redoButton.isEnabled, !reselected else {
      throw CocoaError(.fileReadUnknown)
    }
    guard try editor.performKeyEquivalent(with: undoKey([.command, .shift])),
      editor.canvas.edits.count == 1
    else { throw CocoaError(.fileReadUnknown) }
    editor.undoButton.performClick(nil)
    guard editor.canvas.edits.isEmpty, editor.reselectButton.isEnabled else {
      throw CocoaError(.fileReadUnknown)
    }
    editor.sendEvent(try undoKey(.command))
    guard !reselected else { throw CocoaError(.fileReadUnknown) }
    editor.reselectButton.performClick(nil)
    guard reselected else { throw CocoaError(.fileReadUnknown) }
    print("PASS keyboard undo, redo, toolbar undo and reselect")
    editor.performClose(nil)
    guard !editor.isVisible else { throw CocoaError(.fileReadUnknown) }
    print("PASS 4096px editor, original dimensions, undo")
    try store.reset()

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let fixtures = ["Brief.pdf", "Reference.png", "Missing.pdf"].map {
      folder.appendingPathComponent($0)
    }
    let page = NSTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 360))
    page.backgroundColor = .white
    page.textContainerInset = .init(width: 28, height: 28)
    let title = NSMutableAttributedString(
      string: "ClipStage   /   Design brief\n\n",
      attributes: [
        .font: NSFont.systemFont(ofSize: 26, weight: .bold), .foregroundColor: NSColor.systemIndigo,
      ])
    title.append(
      NSAttributedString(
        string:
          "01     Preview the original document.\n\n02     Compare two versions side by side.\n\n03     Copy the selected file.",
        attributes: [
          .font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black,
        ]))
    page.textStorage?.setAttributedString(title)
    var media = page.bounds
    guard let pdf = CGContext(fixtures[0] as CFURL, mediaBox: &media, nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    pdf.beginPDFPage(nil)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: false)
    title.draw(in: media.insetBy(dx: 34, dy: 40))
    NSGraphicsContext.restoreGraphicsState()
    pdf.endPDFPage()
    pdf.closePDF()
    guard PDFDocument(url: fixtures[0])?.string?.contains("Design brief") == true else {
      print("FAIL pdf fixture")
      throw CocoaError(.fileReadUnknown)
    }
    guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: fixtures[1])
    _ = try ClipPayload.image(image).save(store, source: "synthetic")
    let samples = [
      ("Color", "#12ABEF"),
      ("Terminal", "swift build -c release --product ClipStage"),
      ("Safari", "https://developer.apple.com/design/human-interface-guidelines/"),
      ("Finder", fixtures.map(\.path).joined(separator: "\n")),
      (
        "Notes",
        String(repeating: "Release notes  ·  Layout and keyboard navigation\n\n", count: 80)
      ),
      (
        "TextEdit",
        "ClipStage  /  0.1.0\n\n⌥⌘V    History\n⌥⌘S    Capture area\n\nHistory                20 items\nRetention              3 days"
      ),
      (
        "Notes",
        "ClipStage  /  0.2.0\n\n⌥⌘V    History\n⌥⌘S    Capture area\n⌥⌘W   Capture window\n\nHistory                40 items\nRetention              7 days"
      ),
    ]
    for (source, value) in samples {
      let files = source == "Finder"
      let assets: [(String, Data)] =
        files
        ? value.split(separator: "\n").enumerated().map {
          (
            $0.offset == 0 ? "public.file-url" : "\($0.offset):public.file-url",
            Data(URL(fileURLWithPath: String($0.element)).absoluteString.utf8)
          )
        } : [("public.utf8-plain-text", Data(value.utf8))]
      _ = try ClipPayload(kind: files ? "files" : "text", text: value, assets: assets).save(
        store, source: "com.apple." + source)
    }
    reload()
    let generationBefore = NSPasteboard.general.changeCount
    guard let colorIndex = list.rows.firstIndex(where: { $0.text == "#12ABEF" }),
          let fileIndex = list.rows.firstIndex(where: { $0.kind == "files" }),
          let link = list.rows.firstIndex(where: { $0.isLink }) else { throw CocoaError(.fileReadUnknown) }
    let textRows = IndexSet([colorIndex, link])
    list.table.selectRowIndexes(textRows, byExtendingSelection: false)
    let textWriters = list.table.writersForSelection?() ?? []
    let dragText = textRows.compactMap { list.rows[$0].text }.joined(separator: "\n")
    guard textWriters.count == 1, (textWriters.first as? NSString) as String? == dragText,
          poller.board.string(forType: .string) == dragText, NSPasteboard.general.changeCount == generationBefore
    else { print("FAIL combined text drag"); throw CocoaError(.fileReadUnknown) }
    let dragBoardChange = poller.board.changeCount
    list.select(fileIndex)
    var draggedItems = 0
    var nativeDragImage = false
    list.table.startDrag = { items, down in
      draggedItems = items.count
      nativeDragImage = down.type == .leftMouseDown && items.allSatisfy {
        $0.imageComponents?.first?.contents is NSImage
      }
    }
    defer { list.table.startDrag = nil }
    try clickTestRow(fileIndex, movement: 4)
    list.table.startDrag = nil
    list.table.endedDragging()
    guard nativeDragImage, draggedItems == fixtures.count, list.table.selectedRowIndexes == [fileIndex],
          isVisible, poller.board.changeCount == dragBoardChange + 1,
          poller.board.pasteboardItems?.compactMap({ $0.string(forType: .fileURL) }) == fixtures.map(\.absoluteString),
          NSPasteboard.general.changeCount == generationBefore
    else { print("FAIL single-row drag tracking"); throw CocoaError(.fileReadUnknown) }
    list.select(link)
    guard workspace.info.stringValue.contains("developer.apple.com"),
          let destination = workspace.text.textStorage?.attribute(.link, at: 0, effectiveRange: nil) as? URL,
          destination.absoluteString == list.rows[link].text else { print("FAIL full URL"); throw CocoaError(.fileReadUnknown) }
    list.select(colorIndex)
    hoverDetail.present(list.rows[colorIndex])
    guard let colorPreview = hoverDetail.detail, hoverDetail.body?.text.subviews.contains(where: {
      $0 is ColorSwatch && !$0.isHidden
    }) == true else { print("FAIL swatch"); throw CocoaError(.fileReadUnknown) }
    try render(colorPreview, "color-preview")
    hoverDetail.dismiss()
    filter()
    print("PASS shared app icon, native drag images, combined text drag, screen clamp and swatch")
    try verifyClickPreference()
    let table = list.table
    func event(_ i: Int, _ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
      let rect = table.rect(ofRow: i)
      guard let e = NSEvent.mouseEvent(with: type,
        location: table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil),
        modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw CocoaError(.fileReadUnknown) }
      return e
    }
    list.select(0)
    table.mouseDown(with: try event(1, .leftMouseDown, .command))
    sendEvent(try event(2, .leftMouseDown, .control))
    sendEvent(try event(1, .leftMouseDown, .control))
    let menu = table.menu(for: try event(0, .rightMouseDown, []))
    guard isVisible, table.selectedRowIndexes == [0,2],
      menu?.items.filter({ $0.isSeparatorItem }).count == 2,
      menu?.items.first?.action == #selector(paste),
      menu?.items.first?.title == workspace.paste.title,
      menu?.items.last?.title == String(format: L("删除选定（%d 项）"), 2),
      menu?.items.contains(where: { $0.action == #selector(invertSelection) }) == true
    else { print("FAIL multiselect",table.selectedRowIndexes, menu?.items.last?.title ?? "nil"); throw CocoaError(.fileReadUnknown) }
    try render(self, "multi-selection")
    invertSelection()
    guard table.selectedRowIndexes == IndexSet(integersIn: list.rows.indices).subtracting([0,2])
    else { throw CocoaError(.fileReadUnknown) }
    _ = table.menu(for: try event(0, .rightMouseDown, []))
    guard table.selectedRowIndexes == [0] else { throw CocoaError(.fileReadUnknown) }
    func historyKey(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws {
      let chars = [0: "a", 6: "z", 8: "c", 19: "é", 35: "p", 51: "\u{7f}", 49: " ", 53: "\u{1b}", 36: "\r", 125: "\u{f701}"][Int(code)] ?? "\u{f700}"
      guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
        characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
      else { throw CocoaError(.fileReadUnknown) }
      sendEvent(key)
    }
    makeFirstResponder(search)
    try historyKey(49, [])
    guard !quickLookActive else { throw CocoaError(.fileReadUnknown) }
    search.stringValue = ""
    filter()
    list.select(0)
    makeFirstResponder(table)
    workspace.first = list.rows[0]
    try historyKey(49, [])
    guard quickLookPanel?.isVisible == true, quickLookRowID == list.rows[0].id,
          firstResponder === table, let preview = quickLookPanel, preview.allowsToolTipsWhenApplicationIsInactive else { print("FAIL preview open"); throw CocoaError(.fileReadUnknown) }
    guard preview.accessibilityIdentifier() == "history.quickLook" else { throw CocoaError(.fileReadUnknown) }
    try render(preview, "space-preview")
    try historyKey(125, [])
    guard quickLookRowID == list.rows[1].id else { print("FAIL preview next"); throw CocoaError(.fileReadUnknown) }
    try historyKey(126, [])
    guard quickLookRowID == list.rows[0].id else { throw CocoaError(.fileReadUnknown) }
    try historyKey(125, .shift)
    guard quickLookActive, table.selectedRowIndexes == [0,1] else { throw CocoaError(.fileReadUnknown) }
    try historyKey(53, [])
    guard !quickLookActive, isVisible, workspace.first?.id == list.rows[0].id, firstResponder === table
    else { print("FAIL preview escape"); throw CocoaError(.fileReadUnknown) }
    workspace.first = nil
    let beforePreviewReturn = poller.board.changeCount
    try historyKey(49, [])
    try historyKey(36, [])
    guard isVisible, !quickLookActive, poller.board.changeCount == beforePreviewReturn else { throw CocoaError(.fileReadUnknown) }
    try historyKey(49, [])
    try historyKey(49, [])
    guard !quickLookActive else { throw CocoaError(.fileReadUnknown) }
    try historyKey(49, [])
    filter()
    guard !quickLookActive else { throw CocoaError(.fileReadUnknown) }
    try historyKey(49, [])
    guard let child = quickLookPanel else { throw CocoaError(.fileReadUnknown) }
    close()
    guard !child.isVisible, child.parent == nil, !quickLookActive else { throw CocoaError(.fileReadUnknown) }
    toggle()
    list.select(0)
    makeFirstResponder(table)
    let priorStage = stage
    var stagedAfterDismissal = false
    stage = { [weak self] _ in stagedAfterDismissal = self?.quickLookActive == false }
    try historyKey(49, [])
    guard quickLookActive else { throw CocoaError(.fileReadUnknown) }
    try historyKey(36, .option)
    stage = priorStage
    guard stagedAfterDismissal else { throw CocoaError(.fileReadUnknown) }
    if !isVisible { toggle() }
    list.select(0)
    makeFirstResponder(table)
    print("PASS space preview focus, selection, escape, return and cleanup")
    try historyKey(125, .shift)
    try historyKey(125, .shift)
    guard table.selectedRowIndexes == [0,1,2] else { throw CocoaError(.fileReadUnknown) }
    try historyKey(126, .shift)
    guard table.selectedRowIndexes == [0,1] else { throw CocoaError(.fileReadUnknown) }
    try historyKey(0, .command)
    guard table.numberOfSelectedRows == list.rows.count,
      menu?.items.contains(where: { $0.action == #selector(selectAllHistory) }) == true
    else { throw CocoaError(.fileReadUnknown) }
    list.select(0)
    makeFirstResponder(search)
    guard let field = search.currentEditor() else { throw CocoaError(.fileReadUnknown) }
    let originalRows = try store.activeClips(limit: limit)
    field.string = "search"
    try historyKey(35, .command)
    try historyKey(51, .command)
    guard try store.activeClips(limit: limit) == originalRows else { throw CocoaError(.fileReadUnknown) }
    field.string = "ClipStage"
    field.selectedRange = NSRange(location: 0, length: 0)
    try historyKey(0, .command)
    guard field.selectedRange.length == 9, table.numberOfSelectedRows == 1 else { print("FAIL search select"); throw CocoaError(.fileReadUnknown) }
    field.string = ""
    let beforeSearchShortcut = poller.board.changeCount
    try historyKey(19, .command)
    guard isVisible, poller.board.changeCount == beforeSearchShortcut else { throw CocoaError(.fileReadUnknown) }
    filter()
    let second = list.rows[1].text
    makeFirstResponder(table)
    try historyKey(49, [])
    guard quickLookActive else { throw CocoaError(.fileReadUnknown) }
    try historyKey(19, .command)
    guard !quickLookActive, !isVisible, poller.board.string(forType: .string) == second else { throw CocoaError(.fileReadUnknown) }
    toggle()
    makeFirstResponder(table)
    let indices = IndexSet(list.rows.indices.filter { list.rows[$0].kind == "text" }.prefix(2))
    table.selectRowIndexes(indices, byExtendingSelection: false)
    let joined = indices.compactMap { list.rows[$0].text }.joined(separator: "\n")
    try historyKey(49, [])
    guard quickLookActive else { throw CocoaError(.fileReadUnknown) }
    try historyKey(36, .shift)
    guard !quickLookActive, indices.count == 2, !isVisible, poller.board.string(forType: .string) == joined,
      poller.board.types?.contains(PasteboardPoller.marker) == true else { throw CocoaError(.fileReadUnknown) }
    toggle()
    search.stringValue = "no-such-result"
    controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    guard !list.rows.isEmpty else { throw CocoaError(.fileReadUnknown) }
    try waitForDesignState("search debounce") {
      list.rows.isEmpty
    }
    search.stringValue = ""
    filter()
    let hit = HistoryListView.highlighted("Title", body: "Title\nNeEdLe needle", query: "needle")
    guard hit.string.contains("NeEdLe"), hit.attribute(.backgroundColor, at: hit.length - 1, effectiveRange: nil) != nil
    else { throw CocoaError(.fileReadUnknown) }
    print("PASS search highlighting, physical digit, list shortcuts, search focus and debounce")
    print("PASS select all and shift range growth and reversal")
    print("PASS multi-selection, contextual menu, inversion and viewer opacity")
    try render(self, "history")
    appearance = NSAppearance(named: .aqua)
    try render(self, "history-light")
    appearance = nil
    if let last = rows.last {
      try store.demoteToRecord(last.id)
      showRecords()
      if let sheet = attachedSheet {
        try render(sheet, "records")
        let buttons = sheet.contentView?.subviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews)
        let actions = buttons?.compactMap { $0 as? Button }
        guard let done = actions?.first(where: { $0.accessibilityIdentifier() == "action.完成" }),
              let restore = actions?.first(where: { $0.accessibilityIdentifier() == "action.放出" }),
              let history = sheet.contentView?.subviews.compactMap({ $0 as? HistoryListView }).first,
              let index = history.rows.firstIndex(where: { $0.id == last.id })
        else { throw CocoaError(.fileReadUnknown) }
        history.select(index)
        guard let copied = try store.repeatExact(last.fingerprint) else { throw CocoaError(.fileReadUnknown) }
        restore.performClick(nil)
        guard !history.rows.contains(where: { $0.id == last.id }),
              rows.first(where: { $0.id == last.id }) == copied,
              sheet.contentView?.subviews.compactMap({ $0 as? NSTextField }).contains(where: {
                $0.stringValue == L("记录已变动，请重新选择")
              }) == true else { throw CocoaError(.fileReadUnknown) }
        print("PASS stale record action refreshes the sheet without claiming a restore")
        try store.demoteToRecord(last.id)
        done.performClick(nil)
        try waitForDesignState("records sheet completion") { attachedSheet == nil }
      }
      reload()
    }
    guard search.currentEditor() != nil else {
      print("FAIL no search focus")
      throw CocoaError(.fileReadUnknown)
    }
    list.select(3)
    func awaitPreview(_ files: FilePreview, _ type: AnyClass) throws {
      let deadline = Date().addingTimeInterval(2)
      while files.document == nil && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      }
      guard files.document?.isKind(of: type) == true else {
        print("FAIL file content", files.index, files.current?.lastPathComponent ?? "-")
        throw CocoaError(.fileReadUnknown)
      }
      RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }
    guard let fileRow = current, fileRow.kind == "files", list.rows[2].kind != "files"
    else { throw CocoaError(.fileReadUnknown) }
    let previewAssets = try store.assets(for: fileRow.id)
    let detached = FilePreview(frame: workspace.files.frame)
    detached.display(fileRow, assets: previewAssets)
    detached.step(1)
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    guard detached.document == nil, detached.window == nil else { throw CocoaError(.fileReadUnknown) }
    workspace.addSubview(detached)
    try awaitPreview(detached, QLPreviewView.self)
    detached.removeFromSuperview()
    guard detached.document == nil, detached.window == nil else { throw CocoaError(.fileReadUnknown) }
    detached.clear()

    let malformed = ["zero.txt", "damaged.pdf", "damaged.png", "gone.txt"].map { folder.appendingPathComponent($0) }
    try Data().write(to: malformed[0])
    try Data("%PDF-broken".utf8).write(to: malformed[1])
    try Data([0x89, 0x50, 0x4e, 0x47]).write(to: malformed[2])
    let badAssets = malformed.enumerated().map {
      ("\($0.offset):public.file-url", Data($0.element.absoluteString.utf8))
    }
    let stressFiles = FilePreview(frame: workspace.files.frame)
    workspace.addSubview(stressFiles)
    stressFiles.display(fileRow, assets: badAssets)
    for index in malformed.indices {
      if index > 0 { stressFiles.step(1) }
      RunLoop.main.run(until: Date().addingTimeInterval(0.16))
      guard stressFiles.current == malformed[index] else { throw CocoaError(.fileReadUnknown) }
    }
    guard stressFiles.document == nil else { throw CocoaError(.fileReadUnknown) }
    stressFiles.removeFromSuperview()
    print("PASS zero-byte file, damaged PDF and PNG, missing path and stale preview cleanup")

    workspace.files.step(1)
    try awaitPreview(workspace.files, QLPreviewView.self)
    guard let mainQuick = workspace.files.document as? QLPreviewView,
          mainQuick.window === self, mainQuick.previewItem?.previewItemURL == fixtures[1],
          !mainQuick.shouldCloseWithWindow else { throw CocoaError(.fileReadUnknown) }
    toggleMini()
    guard let fileMini = mini, workspace.window == nil, workspace.files.document == nil,
          mainQuick.window == nil, mainQuick.previewItem == nil else { throw CocoaError(.fileReadUnknown) }
    for _ in 0..<2 {
      fileMini.previous.run()
      guard current?.kind != "files", fileMini.files.document == nil else {
        throw CocoaError(.fileReadUnknown)
      }
      fileMini.next.run()
      guard current?.id == fileRow.id, workspace.files.current == nil, workspace.files.document == nil
      else { throw CocoaError(.fileReadUnknown) }
      fileMini.files.step(1)
      try awaitPreview(fileMini.files, QLPreviewView.self)
    }
    toggleMini()
    guard mini == nil, fileMini.files.document == nil, workspace.window === self,
          current?.id == fileRow.id else { throw CocoaError(.fileReadUnknown) }
    try awaitPreview(workspace.files, PDFView.self)
    list.select(2)
    guard workspace.files.document == nil else { throw CocoaError(.fileReadUnknown) }
    list.select(3)
    try awaitPreview(workspace.files, PDFView.self)
    toggleMini()
    guard let closingMini = mini else { throw CocoaError(.fileReadUnknown) }
    closingMini.files.step(1)
    try awaitPreview(closingMini.files, QLPreviewView.self)
    close()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    guard !isVisible, mini == nil, closingMini.files.document == nil, workspace.files.document == nil
    else { throw CocoaError(.fileReadUnknown) }
    toggle()
    list.select(3)
    try awaitPreview(workspace.files, PDFView.self)
    print("PASS direct close with live Quick Look in mini preview")
    print("PASS Quick Look lifecycle across detached views and repeated mini history navigation")
    guard (workspace.files.document as? PDFView)?.document?.string?.contains("Design brief") == true
    else { throw CocoaError(.fileReadUnknown) }
    let notes = folder.appendingPathComponent("Notes.txt")
    try "ClipStage sample notes".write(to: notes, atomically: true, encoding: .utf8)
    let noteAssets = [("0:public.file-url", Data(notes.absoluteString.utf8))]
    func checkFileCopy(_ expected: String) throws {
      guard poller.board.string(forType: .string) == expected,
            poller.board.types?.contains(PasteboardPoller.marker) != true
      else {
        print("FAIL file selection copy", expected)
        throw CocoaError(.fileReadUnknown)
      }
    }
    func selectPDF(_ files: FilePreview) throws -> String {
      guard let reader = files.document as? PDFView,
            let selection = reader.document?.findString("Design brief", withOptions: []).first,
            let expected = selection.string, !expected.isEmpty
      else { throw CocoaError(.fileReadUnknown) }
      reader.setCurrentSelection(selection, animate: false)
      return expected
    }
    focusHistoryList()
    let mainPDFSelection = try selectPDF(workspace.files)
    try historyKey(8, .command)
    try checkFileCopy(mainPDFSelection)
    workspace.files.display(fileRow, assets: noteAssets)
    try awaitPreview(workspace.files, NSScrollView.self)
    guard let notesView = (workspace.files.document as? NSScrollView)?.documentView as? PreviewText,
          notesView.string == "ClipStage sample notes", notesView.isSelectable, !notesView.isEditable
    else { throw CocoaError(.fileReadUnknown) }
    notesView.setSelectedRange(NSRange(location: 0, length: 9))
    makeFirstResponder(notesView)
    try historyKey(8, .command)
    try checkFileCopy("ClipStage")
    let sourceStore = try Store(databaseURL: folder.appendingPathComponent("source-selection.sqlite"))
    let sourcePoller = PasteboardPoller(poller.board, defaults: defaults)
    sourcePoller.onCopy = { payload, source in _ = try? payload.save(sourceStore, source: source) }
    for (ext, identifier) in [("js", "javascript17"), ("mjs", "module17"), ("ts", "typescript17")] {
      let source = folder.appendingPathComponent("Demo.\(ext)")
      let body = "const \(identifier) = 17;"
      try body.write(to: source, atomically: true, encoding: .utf8)
      workspace.files.display(fileRow, assets: [("0:public.file-url", Data(source.absoluteString.utf8))])
      try awaitPreview(workspace.files, NSScrollView.self)
      guard let text = (workspace.files.document as? NSScrollView)?.documentView as? PreviewText,
            text.string == body, text.isSelectable, !text.isEditable,
            makeFirstResponder(text) else { print("FAIL source text and focus", ext, workspace.files.isHidden); throw CocoaError(.fileReadUnknown) }
      text.setSelectedRange(NSRange(location: "const ".utf16.count, length: identifier.utf16.count))
      try historyKey(8, .command)
      try checkFileCopy(identifier)
      sourcePoller.poll(source: "test")
      guard try sourceStore.activeClips(limit: 100).contains(where: { $0.text == identifier })
      else { print("FAIL source recapture", ext, poller.board.string(forType: .string) ?? "-"); throw CocoaError(.fileReadUnknown) }
    }
    let transportStream = folder.appendingPathComponent("Binary.ts")
    try Data([0x47, 0x40, 0x00, 0x10]).write(to: transportStream)
    workspace.files.display(fileRow, assets: [("0:public.file-url", Data(transportStream.absoluteString.utf8))])
    try awaitPreview(workspace.files, QLPreviewView.self)
    workspace.files.clear()
    print("PASS JS, MJS and TS source selections enter history while binary TS uses Quick Look")
    workspace.files.display(fileRow, assets: previewAssets)
    try awaitPreview(workspace.files, PDFView.self)
    print("PASS MainPanel Cmd-C copies UTF-8 file and PDF selections as plain text")
    try render(self, "files")
    let savedSelection = current?.id
    let generation = poller.board.changeCount
    let hoverPoint = list.table.rect(ofRow: 2)
    guard
      let move = NSEvent.mouseEvent(
        with: .mouseMoved,
        location: list.table.convert(.init(x: hoverPoint.midX, y: hoverPoint.midY), to: nil),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
    else { throw CocoaError(.fileReadUnknown) }
    hoverDetail.mouseMoved(with: move)
    RunLoop.main.run(until: Date().addingTimeInterval(0.45))
    guard let detail = hoverDetail.detail, let scroll = hoverDetail.body,
      scroll.text.string == list.rows[2].text, scroll.text.frame.height > scroll.contentSize.height,
      current?.id == savedSelection, generation == poller.board.changeCount
    else {
      print(
        "FAIL hover", isVisible, attachedSheet == nil, list.rows.count, hoverDetail.detail != nil,
        hoverDetail.body?.text.frame.height ?? 0)
      throw CocoaError(.fileReadUnknown)
    }
    try render(detail, "hover-text")
    hoverDetail.mouseExited(with: move)
    RunLoop.main.run(until: Date().addingTimeInterval(0.26))
    guard hoverDetail.detail == nil else { throw CocoaError(.fileReadUnknown) }
    print("PASS hover full text and original image, exit, unchanged selection and pasteboard")
    guard workspace.files.current?.lastPathComponent == "Brief.pdf" else {
      throw CocoaError(.fileReadUnknown)
    }
    viewer = { row in viewers.show(row, viewer: true) }
    workspace.viewer.run()
    list.select(2)
    try render(self, "long")
    toggleMini()
    try render(self, "mini-text")
    mini?.preview.run()
    mini?.next.run()
    guard viewers.count == 2, viewers.windows[0].row.kind == "files",
      let fileBody = viewers.windows[0].scroll.documentView as? FilePreview,
      fileBody.current?.lastPathComponent == "Brief.pdf",
      (viewers.windows[1].scroll.documentView as? NSTextView)?.string.contains("Release notes")
        == true,
      current?.id != viewers.windows[1].row.id
    else { throw CocoaError(.fileReadUnknown) }
    try awaitPreview(fileBody, PDFView.self)
    let stagePDFSelection = try selectPDF(fileBody)
    guard let fileCopyEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
      timestamp: 0, windowNumber: viewers.windows[0].windowNumber, context: nil, characters: "c",
      charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8),
      viewers.windows[0].performKeyEquivalent(with: fileCopyEvent)
    else { throw CocoaError(.fileReadUnknown) }
    try checkFileCopy(stagePDFSelection)
    print("PASS StageWindow Cmd-C prioritizes PDF selection over copying the original file")
    try render(viewers.windows[0], "files-viewer")
    let oldWidth = fileBody.document?.frame.width ?? 0
    viewers.windows[0].setContentSize(.init(width: 560, height: 360))
    viewers.windows[0].contentView?.layoutSubtreeIfNeeded()
    guard let fileWidth = fileBody.document?.frame.width, fileWidth < oldWidth, fileWidth > 400
    else {
      print("FAIL file resize", oldWidth, fileBody.frame)
      throw CocoaError(.fileReadUnknown)
    }
    try render(viewers.windows[0], "files-resized")
    fileBody.step(1)
    try awaitPreview(fileBody, QLPreviewView.self)
    guard (fileBody.document as? QLPreviewView)?.previewItem?.previewItemURL == fixtures[1] else {
      throw CocoaError(.fileReadUnknown)
    }
    try render(viewers.windows[0], "quicklook-file")
    fileBody.step(1)
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    guard fileBody.document == nil, fileBody.current?.lastPathComponent == "Missing.pdf" else {
      throw CocoaError(.fileReadUnknown)
    }
    print("PASS PDFKit original document, Quick Look item switch, missing file clears old preview")
    // Restore the whole group, then lose a non-previewed file while the floating window is open.
    let board = poller.board
    try FileManager.default.copyItem(at: fixtures[0], to: fixtures[2])
    guard let fileStage = viewers.show(fileRow) else { throw CocoaError(.fileReadUnknown) }
    fileStage.copyAll()
    guard board.pasteboardItems?.compactMap({ $0.string(forType: .fileURL) }) == fixtures.map(\.absoluteString),
          board.types?.contains(PasteboardPoller.marker) == true
    else { print("FAIL floating copy of valid files"); throw CocoaError(.fileReadUnknown) }
    try FileManager.default.removeItem(at: fixtures[2])
    guard PasteboardWriter.write([("public.utf8-plain-text", Data("keep clipboard".utf8))], to: board)
    else { throw CocoaError(.fileWriteUnknown) }
    let fileGeneration = board.changeCount
    viewers.toast.dismiss()
    fileStage.copyAll()
    guard board.changeCount == fileGeneration, viewers.toast.isVisible
    else { print("FAIL floating copy after a file disappeared"); throw CocoaError(.fileReadUnknown) }
    fileStage.close()
    viewers.toast.dismiss()
    guard viewers.windows[0].performKeyEquivalent(with: fileCopyEvent), viewers.toast.isVisible,
          board.changeCount == fileGeneration, board.string(forType: .string) == "keep clipboard"
    else { print("FAIL viewer Cmd-C with missing file"); throw CocoaError(.fileReadUnknown) }
    print("PASS floating and viewer file copy preserves valid groups and rejects missing members without writing")
    try render(viewers.windows[1], "text-viewer")
    let textStage = viewers.windows[1]
    textStage.copyPlainText()
    guard poller.board.string(forType: .string) == textStage.row.text,
          poller.board.types?.contains(PasteboardPoller.marker) == true,
          poller.board.types?.contains(.rtf) == false else { throw CocoaError(.fileReadUnknown) }
    let oldTextWidth = textStage.scroll.text.frame.width
    textStage.setContentSize(.init(width: 440, height: 320))
    textStage.contentView?.layoutSubtreeIfNeeded()
    guard textStage.slider.frame.width >= 64, textStage.scroll.text.frame.width < oldTextWidth else {
      print("FAIL text resize")
      throw CocoaError(.fileReadUnknown)
    }
    print("PASS PDF and text adjust to viewport")
    guard let compact = mini, let currentIndex = list.rows.firstIndex(where: { $0.id == current?.id }),
          currentIndex > 0, list.rows[currentIndex - 1].kind == "text"
    else { throw CocoaError(.fileReadUnknown) }
    let miniOrder = list.rows.map(\.id)
    let activeBeforeMini = try store.activeClips(limit: 100)
    compact.previous.run()
    let expectedMini = list.rows[currentIndex - 1]
    guard current?.id == expectedMini.id, poller.board.string(forType: .string) == expectedMini.text,
          poller.board.types?.contains(PasteboardPoller.marker) == true,
          compact.pasteButton.accessibilityIdentifier() == "mini.paste"
    else { print("FAIL mini navigation clipboard"); throw CocoaError(.fileReadUnknown) }
    poller.poll(source: "test")
    guard try store.activeClips(limit: 100) == activeBeforeMini, list.rows.map(\.id) == miniOrder
    else { throw CocoaError(.fileReadUnknown) }
    guard let selection = textStage.scroll.documentView as? NSTextView,
      let copyEvent = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: textStage.windowNumber, context: nil, characters: "c",
        charactersIgnoringModifiers: "c",
        isARepeat: false, keyCode: 8)
    else { throw CocoaError(.fileReadUnknown) }
    selection.setSelectedRange(NSRange(location: 0, length: 7))
    guard textStage.performKeyEquivalent(with: copyEvent),
      poller.board.string(forType: .string) == "Release",
      poller.board.types?.contains(PasteboardPoller.marker) != true
    else { throw CocoaError(.fileReadUnknown) }
    poller.poll(source: "test")
    guard try store.activeClips(limit: 100).contains(where: { $0.text == "Release" }) else {
      throw CocoaError(.fileReadUnknown)
    }
    print("PASS native text selection Cmd-C enters history on isolated board")
    viewers.windows[0].close()
    guard viewers.count == 1, viewers.windows[0].isVisible else {
      throw CocoaError(.fileReadUnknown)
    }
    viewers.closeAll()
    compact.pasteButton.run()
    guard !isVisible, poller.board.string(forType: .string) == expectedMini.text
    else { print("FAIL mini paste button"); throw CocoaError(.fileReadUnknown) }
    toggle()
    for flags: NSEvent.ModifierFlags in [[], .shift] {
      guard let index = list.rows.firstIndex(where: { $0.id == expectedMini.id })
      else { throw CocoaError(.fileReadUnknown) }
      list.table.selectRowIndexes(IndexSet([index, min(index + 1, list.rows.count - 1)]), byExtendingSelection: false)
      toggleMini()
      guard list.table.numberOfSelectedRows == 1, let row = current
      else { throw CocoaError(.fileReadUnknown) }
      try historyKey(123, [])
      let shown = current ?? row
      try historyKey(36, flags)
      guard !isVisible, poller.board.types?.contains(PasteboardPoller.marker) == true,
            shown.kind != "text" || poller.board.string(forType: .string) == shown.text
      else { print("FAIL mini return paste"); throw CocoaError(.fileReadUnknown) }
      toggle()
    }
    print("PASS mini navigation sync, order, paste button and Return routes")
    viewer = originalViewer
    print("PASS independent file and text snapshots, navigation and close")
    search.stringValue = "no-such-result"
    filter()
    try render(self, "no-match")
    guard list.selected == nil, !workspace.resetFilters.isHidden else { throw CocoaError(.fileReadUnknown) }
    filters.selectedSegment = 2
    workspace.resetFilters.performClick(nil)
    guard search.stringValue.isEmpty, filters.selectedSegment == 0, workspace.resetFilters.isHidden,
          list.selected != nil, firstResponder === table else { print("FAIL reset filters"); throw CocoaError(.fileReadUnknown) }
    print("PASS quick look modified actions, search editing isolation and reset filters")
    let removed = Set(list.rows.prefix(2).map(\.id))
    guard removed.count == 2 else { throw CocoaError(.fileReadUnknown) }
    list.table.selectRowIndexes([0, 1], byExtendingSelection: false)
    focusHistoryList()
    try historyKey(51, .command)
    guard removed.isDisjoint(with: Set(list.rows.map(\.id))) else { throw CocoaError(.fileReadUnknown) }
    makeFirstResponder(search)
    search.selectText(nil)
    try historyKey(6, .command)
    guard removed.isDisjoint(with: Set(list.rows.map(\.id))) else { throw CocoaError(.fileReadUnknown) }
    focusHistoryList()
    let responder = firstResponder
    let keyWindow = NSApp.keyWindow
    try historyKey(6, .command)
    let selectionAfterUndo = Set(list.table.selectedRowIndexes.map { list.rows[$0].id })
    guard selectionAfterUndo == removed, firstResponder === responder,
          NSApp.keyWindow === keyWindow, toast.isVisible
    else { print("FAIL removal undo or toast focus", selectionAfterUndo.count, removed.count, selectionAfterUndo == removed, firstResponder === responder, NSApp.keyWindow === keyWindow, toast.isVisible); throw CocoaError(.fileReadUnknown) }
    RunLoop.main.run(until: Date().addingTimeInterval(1.6))
    guard !toast.isVisible else { print("FAIL toast lifetime"); throw CocoaError(.fileReadUnknown) }
    print("PASS batch removal undo, search isolation and toast dismissal")
    workspace.choose()
    let original = workspace.first?.id
    workspace.exchange()
    guard list.selected?.id == original else { throw CocoaError(.fileReadUnknown) }
    workspace.exchange()
    guard workspace.first != nil, workspace.first?.id != list.selected?.id else {
      throw CocoaError(.fileReadUnknown)
    }
    appearance = NSAppearance(named: .darkAqua)
    setContentSize(minSize)
    try render(self, "compact-dark")
    appearance = NSAppearance(named: .accessibilityHighContrastAqua)
    try render(self, "contrast")
    appearance = nil
    workspace.choose()
    print("PASS synthetic multi-item search, empty result, file list, A/B selection")
  }
}

extension CaptureEditor {
  func verifyMarkupToolbar(_ render: (NSWindow, String) throws -> Void) throws {
    guard allowsToolTipsWhenApplicationIsInactive, let root = contentView, tools.count == MarkupCanvas.Mode.allCases.count,
          tools.count == Self.labels.count, tools.count == Self.icons.count,
          tools.allSatisfy({ $0.image != nil }), segments.count == 3 else { throw CocoaError(.fileReadUnknown) }
    let saved = frame
    defer { setFrame(saved, display: true); refresh() }
    for width: CGFloat in [750, 880] {
      setContentSize(.init(width: width, height: root.bounds.height))
      refresh()
      root.layoutSubtreeIfNeeded()
      let rects = segments.map { $0.convert($0.bounds, to: root) }
      let buttons = segments.flatMap { $0.arrangedSubviews }.filter { !$0.isHidden }
      let frames = buttons.map { $0.convert($0.alignmentRect(forFrame: $0.bounds), to: root) }
      guard longButton.accessibilityLabel() == L("滚动长图"), longButton.toolTip != nil,
            tools.enumerated().allSatisfy({ index, button in
              button.accessibilityLabel() == L(button.languageKey)
                && button.toolTip == ToolHints.text(button.languageKey, detail: "在截图上绘制此标注", shortcut: String(index + 1))
            }),
            segments.last?.arrangedSubviews.last?.accessibilityLabel() == L("完成"),
            overflow.accessibilityLabel() == L("更多操作"), overflow.toolTip == ToolHints.text("更多操作"),
            segments.allSatisfy({ $0.spacing == 3 }),
            tools[0].convert(tools[0].bounds, to: root).minX >= 78,
            rects[0].maxX <= rects[1].minX, rects[1].maxX <= rects[2].minX,
            rects[2].maxX <= root.bounds.width - 11,
            zip(frames, frames.dropFirst()).allSatisfy({ $0.maxX <= $1.minX }),
            tools.allSatisfy({ !$0.isHidden && $0.alignmentRect(forFrame: $0.bounds).width == 28 }),
            !longButton.isHidden, overflow.isHidden == (width == 880),
            width == 880 ? overflowMenu().items.isEmpty :
              (longButton.alignmentRect(forFrame: longButton.bounds).width == 28 && Set(overflowMenu().items.map(\.title)) == [L("分享"), L("翻译")])
      else { print("FAIL toolbar", width, rects, frames); throw CocoaError(.fileReadUnknown) }
      try render(self, "editor-\(Int(width))")
    }
    let still = CaptureEditor(canvas.original, region: region, allowScroll: false, board: board, defaults: defaults)
    still.setContentSize(.init(width: 750, height: 300))
    still.refresh()
    still.contentView?.layoutSubtreeIfNeeded()
    guard still.longButton.isHidden, still.segments[1].bounds.width == 28,
          still.overflowMenu().items.count == 2 else { throw CocoaError(.fileReadUnknown) }
    print("PASS 750/880 editor toolbar and overflow")
  }
}

@MainActor private func verifySpotlight() throws {
  guard let ctx = CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { throw CocoaError(.fileReadUnknown) }
  ctx.setFillColor(gray: 1, alpha: 1)
  ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
  guard let image = ctx.makeImage() else { throw CocoaError(.fileReadUnknown) }
  let view = MarkupCanvas(image)
  view.edits = [
    .init(mode: .box, points: [.init(x: 15, y: 10), .init(x: 40, y: 65)], color: .red, weight: 6),
    .init(mode: .spotlight, points: [.init(x: 50, y: 10), .init(x: 110, y: 50)], color: .red, weight: 2),
    .init(mode: .spotlight, points: [.init(x: 70, y: 10), .init(x: 130, y: 50)], color: .red, weight: 2),
    .init(mode: .box, points: [.init(x: 140, y: 10), .init(x: 155, y: 65)], color: .red, weight: 6),
  ]
  let output = NSBitmapImageRep(cgImage: try view.flattened())
  guard !view.isFlipped, let snapshot = view.bitmapImageRepForCachingDisplay(in: view.bounds)
  else { throw CocoaError(.fileReadUnknown) }
  view.cacheDisplay(in: view.bounds, to: snapshot)
  for bitmap in [output, snapshot] {
    func red(_ x: Int, _ y: Int) -> CGFloat {
      bitmap.colorAt(x: x * bitmap.pixelsWide / 160, y: y * bitmap.pixelsHigh / 120)?
        .usingColorSpace(.sRGB)?.redComponent ?? -1
    }
    guard red(15, 90) > 0.85, red(140, 90) > 0.85, red(90, 90) > 0.9, (0.3...0.55).contains(red(90, 30))
    else { print("FAIL spotlight", red(15,90), red(90,90), red(90,30)); throw CocoaError(.fileReadUnknown) }
  }
}

extension SettingsWindow {
  package func verifyShortcutIssues() throws {
    guard board.name != .general else { throw CocoaError(.fileWriteNoPermission) }
    let (key, mods) = shortcuts.binding(0)
    guard shortcuts.issue(1, key: key, mods: mods, available: { true }) == .duplicate,
          shortcuts.issue(0, key: 123, mods: mods, available: { false }) == .unavailable,
          shortcuts.issue(0, key: 123, mods: mods, available: { true }) == nil
    else { throw CocoaError(.fileReadUnknown) }
    page = 1
    conflictIndex = 1
    shortcutIssue = .duplicate
    refresh()
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    guard let contentView else { throw CocoaError(.fileReadUnknown) }
    let controls = descendants(contentView)
    let action = L(actions[1]) + " · "
    guard controls.contains(where: { $0.accessibilityLabel() == action + L("快捷键")
      && $0.accessibilityValue() != nil && $0.accessibilityHelp() != nil }),
      controls.contains(where: { $0.accessibilityLabel() == action + L("快捷键冲突")
        && $0.accessibilityValue() as? String == L(Shortcuts.Issue.duplicate.rawValue)
        && $0.accessibilityHelp() != nil }),
      controls.contains(where: { $0.accessibilityLabel() == action + L("恢复默认") })
    else { print("FAIL shortcut AX"); throw CocoaError(.fileReadUnknown) }
    endRecording()
    guard conflictIndex == nil, shortcutIssue == nil else { throw CocoaError(.fileReadUnknown) }
    conflictIndex = 0
    shortcutIssue = .unavailable
    guard shortcutSummary == Shortcuts.Issue.unavailable.rawValue else { throw CocoaError(.fileReadUnknown) }
    show(2)
    title = "stale"
    recheck()
    guard title == L(Self.pages[2]) else { throw CocoaError(.fileReadUnknown) }
    show(0)
    guard conflictIndex == nil, shortcutIssue == nil else { throw CocoaError(.fileReadUnknown) }
    print("PASS shortcut conflict categories, cleanup and accessibility")
  }
}

extension CaptureEditor {
  func verifyEditorKeys() throws {
    func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: windowNumber, context: nil, characters: chars,
        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
      else { throw CocoaError(.fileReadUnknown) }
      return event
    }
    for (i, code) in [18,19,20,21,23,22,26,28,25].enumerated() {
      sendEvent(try key(UInt16(code), String(i + 1)))
      guard canvas.mode.rawValue == i, tools[i].state == .on else { throw CocoaError(.fileReadUnknown) }
    }
    sendEvent(try key(29, "0", .command))
    sendEvent(try key(24, "+", .command))
    guard scroll.magnification > 1 else { throw CocoaError(.fileReadUnknown) }
    sendEvent(try key(27, "-", .command))
    guard abs(scroll.magnification - 1) < 0.01 else { throw CocoaError(.fileReadUnknown) }
    let original = saveButton.run
    var saves = 0
    saveButton.run = { saves += 1 }
    defer { saveButton.run = original; select(.box) }
    sendEvent(try key(1, "s", .command))
    guard saves == 1, saveButton.toolTip?.contains("⌘S") == true,
      redoButton.toolTip?.contains("⇧⌘Z") == true else { throw CocoaError(.fileReadUnknown) }
    let input = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
    contentView?.addSubview(input)
    defer { input.removeFromSuperview(); makeFirstResponder(nil) }
    guard makeFirstResponder(input) else { throw CocoaError(.fileReadUnknown) }
    sendEvent(try key(18, "1"))
    _ = performKeyEquivalent(with: try key(1, "s", .command))
    guard saves == 1, canvas.mode == .spotlight else { throw CocoaError(.fileReadUnknown) }
    print("PASS editor digit tools, save shortcut and text focus isolation")
  }
}

extension ZoomControls {
  func verifyScale() throws {
    guard let scroll, scroll.allowsMagnification else { throw CocoaError(.fileReadUnknown) }
    let originalFit = scroll.fitScale
    defer { scroll.fitScale = originalFit }
    guard let minus = arrangedSubviews.first as? Button else { throw CocoaError(.fileReadUnknown) }
    for (fit, expectedFloor) in [(CGFloat(0.6), CGFloat(0.2)), (0.08, 0.08)] {
      scroll.fitScale = fit
      let floor = max(scroll.minMagnification, expectedFloor)
      guard abs(exp2(slider.minValue) - floor) < 0.001 else { throw CocoaError(.fileReadUnknown) }
      setScale(floor)
      minus.performClick(nil)
      guard abs(scroll.magnification - floor) < 0.001,
            abs(slider.doubleValue - slider.minValue) < 0.001,
            percent.title == String(format: "%.0f%%", floor * 100)
      else { print("FAIL zoom button floor", fit); throw CocoaError(.fileReadUnknown) }
    }
    slider.doubleValue = -1
    slide()
    guard abs(scroll.magnification - 0.5) < 0.001 else { throw CocoaError(.fileReadUnknown) }
    setScale(2)
    let before = scroll.contentView.bounds
    slider.doubleValue = log2(2.5)
    slide()
    let after = scroll.contentView.bounds
    guard abs(scroll.magnification - 2.5) < 0.001,
          abs(before.midX - after.midX) < 2, abs(before.midY - after.midY) < 2
    else { print("FAIL centered zoom", before, after); throw CocoaError(.fileReadUnknown) }
    scroll.magnification = 2
    slider.doubleValue = 0
    percent.title = ""
    // Reproduce the synchronization callbacks after a live AppKit magnification update.
    scroll.onMagnificationChanged?()
    guard abs(slider.doubleValue - 1) < 0.001, percent.title == "200%" else {
      print("FAIL zoom sync", slider.doubleValue, percent.title)
      throw CocoaError(.fileReadUnknown)
    }
    slider.doubleValue = 0
    NotificationCenter.default.post(name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
    guard abs(slider.doubleValue - 1) < 0.001 else { throw CocoaError(.fileReadUnknown) }
    NotificationCenter.default.post(name: Language.changed, object: nil)
    guard percent.title == "200%" else { throw CocoaError(.fileReadUnknown) }
    percent.run()
    guard scroll.magnification == 1 else { throw CocoaError(.fileReadUnknown) }
  }
}

extension CaptureEditor {
  func verifyZoomDrawing() throws {
    try zoomControls.verifyScale()
    defer { canvas.edits.removeAll(); select(.box); refresh(); fit() }
    canvas.mode = .box
    let originalInk = canvas.ink
    defer { canvas.ink = originalInk }
    canvas.ink = .red
    for scale: CGFloat in [0.5, 2] {
      scroll.magnification = scale
      let origin = CGPoint(x: canvas.visibleRect.midX, y: canvas.visibleRect.midY)
      func event(_ type: NSEvent.EventType, _ delta: CGFloat) throws -> NSEvent {
        let location = canvas.convert(CGPoint(x: origin.x + delta, y: origin.y + delta), to: nil)
        guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
          windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { throw CocoaError(.fileReadUnknown) }
        return event
      }
      canvas.mouseDown(with: try event(.leftMouseDown, 0))
      canvas.mouseUp(with: try event(.leftMouseUp, 40))
      let image = try canvas.flattened()
      let pixel = NSBitmapImageRep(cgImage: image).colorAt(x: Int(origin.x), y: image.height - Int(origin.y + 20))
      guard image.width == canvas.original.width, image.height == canvas.original.height,
            let point = canvas.edits.last?.points.first, hypot(point.x-origin.x, point.y-origin.y) < 0.01,
            (pixel?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.7
      else { print("FAIL zoom drawing", scale, origin, pixel as Any); throw CocoaError(.fileReadUnknown) }
      canvas.edits.removeAll()
    }
    print("PASS editor zoom coordinates and exported pixels")
  }
}

@MainActor private func verifyPermissionCard(_ render: (NSWindow, String) throws -> Void) throws {
  var granted = false
  let card = PermissionCard(.screenRecording) { granted }
  defer { card.close() }
  card.present(dock: false)
  let before = NSPasteboard.general.changeCount
  let payload = card.tile.payload()
  guard card.isVisible, card.checking, !card.canBecomeKey, card.collectionBehavior.contains(.canJoinAllSpaces),
    payload.types == [.fileURL], payload.string(forType: .fileURL) == Bundle.main.bundleURL.absoluteString,
    NSPasteboard.general.changeCount == before else { throw CocoaError(.fileReadUnknown) }
  let left = CGRect(x: -1440, y: 0, width: 1440, height: 900)
  let above = CGRect(x: 0, y: 900, width: 1440, height: 900)
  let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
  let windows = [CGRect(x: 50, y: 30, width: 120, height: 90),
                 CGRect(x: -1200, y: 100, width: 800, height: 400),
                 CGRect(x: 0, y: 0, width: 1, height: 500000)]
  guard PermissionCard.dockFrame(windows: windows, mainHeight: 900, areas: [above, left, primary],
          size: card.frame.size)?.origin == CGPoint(x: -1034, y: 392 - card.frame.height),
        PermissionCard.dockFrame(windows: [CGRect(x: 300, y: -800, width: 600, height: 400)],
          mainHeight: 900, areas: [left, primary, above], size: card.frame.size)?.origin == CGPoint(x: 366, y: 1292 - card.frame.height),
        !card.arrow.isAccessibilityElement(), card.tile.accessibilityIdentifier() == "permission.dragTile",
        card.tile.accessibilityLabel() != nil, card.tile.accessibilityHelp() != nil,
        card.settingsButton.accessibilityLabel() == L("打开系统设置"),
        card.frame.width == 468, card.frame.height == (card.tile.canDrag ? 114 : 148),
        card.settingsButton.isEnabled, card.settingsButton.isAccessibilityElement() == !card.tile.canDrag,
        card.tile.canDrag == (Bundle.main.bundleURL.pathExtension.lowercased() == "app"),
        card.tile.canDrag || card.message.stringValue == L("当前未运行应用包，无法拖拽，请打开系统设置")
  else { print("FAIL permission docking or accessibility"); throw CocoaError(.fileReadUnknown) }
  print("PASS permission card negative coordinates, fallback and accessibility")
  try render(card, "permission-card")
  card.tile.finishDrop([])
  guard card.isVisible else { throw CocoaError(.fileReadUnknown) }
  card.tile.finishDrop(.copy)
  guard !card.isVisible, !card.checking else { throw CocoaError(.fileReadUnknown) }
  card.present(dock: false)
  granted = true
  RunLoop.current.run(until: Date().addingTimeInterval(1.5))
  guard !card.isVisible, !card.checking else { throw CocoaError(.fileReadUnknown) }
  print("PASS permission card file URL and automatic dismissal")
}

@MainActor private func verifyAutoScroll(_ render: (NSWindow, String) throws -> Void) throws {
  let domain = UUID().uuidString
  guard let prefs = UserDefaults(suiteName: domain) else { throw CocoaError(.fileReadUnknown) }
  defer { prefs.removePersistentDomain(forName: domain) }
  var offset = 0
  var injections = 0
  let hud = ScrollRecorder(rect: CGRect(x: 200, y: 200, width: 256, height: 300), defaults: prefs,
    granted: { true }, inject: { _ in
      injections += 1
      offset = min(offset + 80, 160)
      return true
    }) {
      var data = Data()
      for y in offset..<offset + 300 {
        for x in 0..<256 {
          let pixel = UInt8(truncatingIfNeeded: y * 71 + x / 9 * 73 + y * (x / 17) * 37)
          data.append(contentsOf: [pixel, pixel, pixel, 255])
        }
      }
      guard let provider = CGDataProvider(data: data as CFData),
            let image = CGImage(width: 256, height: 300, bitsPerComponent: 8, bitsPerPixel: 32,
              bytesPerRow: 1024, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
      else { throw CocoaError(.fileReadUnknown) }
      return image
    }
  defer { if hud.isVisible { hud.abort() } }
  var output: CGImage?
  hud.complete = { output = $0 }
  hud.start()
  guard hud.mode == .manual, hud.listenerCount == 0,
        hud.selector.accessibilityIdentifier() == "hud.scrollMode",
        hud.status.accessibilityIdentifier() == "hud.status" else { throw CocoaError(.fileReadUnknown) }
  hud.updateStatus(for: .uncertain, initialHeight: 300, height: 320, dimensions: "256 × 320")
  guard hud.status.textColor == .systemOrange else { throw CocoaError(.fileReadUnknown) }
  hud.updateStatus(for: .limit, initialHeight: 300, height: 320, dimensions: "256 × 320")
  guard hud.status.stringValue == L("已达长度上限"), hud.status.textColor == .labelColor
  else { print("FAIL scroll warning color reset"); throw CocoaError(.fileReadUnknown) }
  hud.updateStatus(for: .advance(20), initialHeight: 300, height: 320, dimensions: "256 × 320")
  try render(hud, "hud-manual")
  hud.setMode(.auto)
  try render(hud, "hud-auto")
  let deadline = Date().addingTimeInterval(3)
  while output == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
  guard output?.height == 460, injections == 4, hud.listenerCount == 0, !hud.isVisible else {
    print("FAIL auto scroll", output?.height as Any, injections, hud.listenerCount)
    throw CocoaError(.fileReadUnknown)
  }
  print("PASS scroll HUD modes, closed loop and listener cleanup")
}
