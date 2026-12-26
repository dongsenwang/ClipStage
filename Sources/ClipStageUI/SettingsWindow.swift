// Preferences are applied immediately. System permissions remain user-controlled.
import AppKit
import Carbon
import ClipStageKit
import ClipStageStore

@MainActor package final class SettingsWindow: NSWindow, NSToolbarDelegate {
  static let pages = ["通用", "快捷键", "截图", "采集", "对比层", "数据", "权限"]
  let symbols = [
    "gear", "keyboard", "camera.viewfinder", "doc.on.doc", "rectangle.on.rectangle",
    "externaldrive",
    "lock.shield",
  ]
  let actions = ["打开历史", "区域截图", "窗口截图", "关闭全部对比层"]
  let defaults: UserDefaults
  let store: Store
  var page = 0
  var monitor: Any?
  private var shortcutButtons = [Int: NSButton]()
  var conflictIndex: Int?
  var shortcutIssue: Shortcuts.Issue?
  func clearShortcutIssue() {
    conflictIndex = nil
    shortcutIssue = nil
  }
  func issue(at index: Int) -> Shortcuts.Issue? {
    if conflictIndex == index, let shortcutIssue { return shortcutIssue }
    return shortcuts.issues[index]
  }
  var shortcutSummary: String {
    actions.indices.compactMap { issue(at: $0)?.rawValue }.first ?? "全局热键 · 无需授权"
  }
  func restoreShortcut(_ index: Int) {
    endRecording()
    for key in ["key", "mods", "name"] { defaults.removeObject(forKey: key + String(index)) }
    shortcuts.bind()
    refresh()
  }
  package var increasedLimit: () -> Void = {}
  package lazy var historyButton = Button("返回主面板") { [weak self] in
    self?.close()
    self?.openHistory()
  }
  package var openHistory: () -> Void = {}
  var board: NSPasteboard = .general
  package func useBoard(_ board: NSPasteboard) { self.board = board }
  let shortcuts: Shortcuts
  package var didChooseLanguage: () -> Void = {}
  package var changed: () -> Void = {}
  package var reset: () -> Void = {}
  package init(store: Store, defaults: UserDefaults = .standard, shortcuts: Shortcuts) {
    self.shortcuts = shortcuts
    self.store = store
    self.defaults = defaults
    super.init(
      contentRect: .init(x: 0, y: 0, width: 640, height: 440), styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    shortcuts.didBind = { [weak self] in
      guard let self else { return }
      clearShortcutIssue()
      if isVisible && (page == 1 || page == 6) { refresh() }
    }
    let bar = NSToolbar(identifier: "preferences")
    bar.delegate = self
    bar.displayMode = .iconAndLabel
    titleVisibility = .hidden
    toolbarStyle = .unifiedCompact
    toolbar = bar
    center()
  }
  package func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    Self.pages.map { .init($0) }
  }
  package func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarAllowedItemIdentifiers(toolbar)
  }
  package func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier]
  {
    toolbarAllowedItemIdentifiers(toolbar)
  }
  package func toolbar(
    _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    guard let index = Self.pages.firstIndex(of: id.rawValue) else { return nil }
    let item = NSToolbarItem(itemIdentifier: id)
    item.label = L(id.rawValue)
    item.toolTip = item.label
    item.image = NSImage(systemSymbolName: symbols[index], accessibilityDescription: item.label)
    item.target = self
    item.tag = index
    item.action = #selector(selectPage)
    return item
  }
  @objc func selectPage(_ item: NSToolbarItem) {
    endRecording()
    page = item.tag
    refresh()
  }
  package func show(_ index: Int = 0) {
    endRecording()
    page = index
    refresh()
    NSApp.activate(ignoringOtherApps: true)
    makeKeyAndOrderFront(nil)
  }
  package func recheck() { if isVisible { endRecording(); refresh() } }
  func settingLine(_ symbol: String, _ title: String, _ control: NSView) -> NSView {
    let icon = NSImageView(
      image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
    icon.contentTintColor = Ink.accent
    icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
    let line = stack([icon, caption(title, 13, .medium), flexibleGap(), control])
    line.widthAnchor.constraint(equalToConstant: 570).isActive = true
    line.heightAnchor.constraint(greaterThanOrEqualToConstant: 27).isActive = true
    return line
  }
  private func pasteTriggerPreference() -> NSView {
    #if STORE_BUILD
      let title = "复制触发方式"
    #else
      let title = "粘贴触发方式"
    #endif
    let control = NSPopUpButton()
    control.addItems(withTitles: PasteTriggerMode.allCases.map { L($0.title) })
    control.selectItem(at: PasteTriggerMode.allCases.firstIndex(of: PasteTriggerMode.read(defaults)) ?? 0)
    control.setAccessibilityLabel(L(title))
    control.setAccessibilityIdentifier("general.pasteTriggerMode")
    control.target = self
    control.action = #selector(changePasteTrigger)
    return settingLine("cursorarrow.click", title, control)
  }

  @objc private func changePasteTrigger(_ control: NSPopUpButton) {
    guard PasteTriggerMode.allCases.indices.contains(control.indexOfSelectedItem) else { return }
    defaults.set(PasteTriggerMode.allCases[control.indexOfSelectedItem].rawValue, forKey: PasteTriggerMode.key)
    changed()
  }

  func preference(_ symbol: String, _ key: String, _ title: String) -> NSView {
    let control = NSSwitch()
    control.identifier = .init(key)
    control.setAccessibilityLabel(L(title))
    control.setAccessibilityIdentifier("general." + key)
    control.state = defaults.bool(forKey: key) ? .on : .off
    control.target = self
    control.action = #selector(changePreference)
    return settingLine(symbol, title, control)
  }
  @objc func changePreference(_ control: NSSwitch) {
    guard let key = control.identifier?.rawValue else { return }
    if key == "storageGuard", control.state == .on,
       !confirm(L("开启存储容量守卫？超限的旧记录将永久删除。")) {
      control.state = .off
      return
    }
    defaults.set(control.state == .on, forKey: key)
    if key == "historyKeysOnly" { shortcuts.bind() }
    changed()
    if key == "textOnly" || key == "storageGuard" { refresh() }
  }
  func languageControl() -> NSView {
    let control = NSSegmentedControl(
      labels: [L("跟随系统"), "简体中文", "English"], trackingMode: .selectOne, target: self,
      action: #selector(languageSelected))
    control.setAccessibilityIdentifier("settings.language")
    control.setAccessibilityLabel(L("界面语言"))
    control.selectedSegment = Language.choices.firstIndex(of: Language.selection) ?? 0
    return settingLine("globe", "界面语言", control)
  }
  @objc private func languageSelected(_ sender: NSSegmentedControl) {
    guard Language.choices.indices.contains(sender.selectedSegment) else { return }
    chooseLanguage(Language.choices[sender.selectedSegment])
  }
  package func chooseLanguage(_ value: String) {
    guard Language.choices.contains(value) else { return }
    if value == "system" {
      defaults.removeObject(forKey: Language.key)
    } else {
      defaults.set(value, forKey: Language.key)
    }
    didChooseLanguage()
  }
  package func refreshLanguage() {
    for item in toolbar?.items ?? [] {
      item.label = L(item.itemIdentifier.rawValue)
      item.toolTip = item.label
    }
    if isVisible { endRecording(); refresh() }
  }
  func toggle(_ key: String, _ title: String) -> NSButton {
    let b = NSButton(checkboxWithTitle: L(title), target: self, action: #selector(updateToggle))
    b.setAccessibilityIdentifier("settings." + key)
    b.identifier = .init(key)
    b.state = defaults.bool(forKey: key) ? .on : .off
    if key.hasPrefix("type"), defaults.bool(forKey: "textOnly") {
      b.isEnabled = false
      b.state = key == "type0" ? .on : .off
    }
    return b
  }
  @objc func updateToggle(_ b: NSButton) {
    if let key = b.identifier?.rawValue {
      defaults.set(b.state == .on, forKey: key)
      if key == "historyKeysOnly" { shortcuts.bind() }
      changed()
      if key == "textOnly" || key == "storageGuard" { refresh() }
    }
  }
  func slider(_ key: String, _ label: String, _ range: ClosedRange<Double>) -> NSView {
    let control = NSSlider(
      value: defaults.double(forKey: key), minValue: range.lowerBound, maxValue: range.upperBound,
      target: self, action: #selector(slide))
    control.setAccessibilityIdentifier("settings." + key)
    control.setAccessibilityLabel(L(label))
    control.identifier = .init(key)
    control.isContinuous = false
    control.widthAnchor.constraint(equalToConstant: key == "markLimit" ? 155 : 240).isActive = true
    let value: String
    switch key {
    case "opacity": value = "\(Int(control.doubleValue*100))%"
    case "markLimit":
      value = String(format: L("已标记 %d / 上限 %d"), (try? store.markCount()) ?? 0, control.integerValue)
    default: value = String(control.integerValue)
    }
    let n = caption(value, 13, .medium)
    n.alignment = .right
    n.widthAnchor.constraint(equalToConstant: key == "markLimit" ? 131 : 46).isActive = true
    return settingLine(
      key == "limit" ? "square.stack" : key == "days" ? "calendar" : "circle.lefthalf.filled",
      label,
      stack([control, n]))
  }
  @objc func slide(_ s: NSSlider) {
    guard let key = s.identifier?.rawValue else { return }
    let increase = key == "limit" && Int(s.doubleValue.rounded()) > defaults.integer(forKey: key)
    defaults.set(key == "opacity" ? s.doubleValue : s.doubleValue.rounded(), forKey: key)
    if increase { increasedLimit() } else { changed() }
    refresh()
  }
  func login() -> NSView {
    let b = NSSwitch()
    b.target = self
    b.action = #selector(setLogin)
    b.setAccessibilityIdentifier("login.enabled")
    b.setAccessibilityLabel(L("开机自启"))
    b.state = LoginItem.isEnabled ? .on : .off
    return settingLine(
      "power", "开机自启", stack([Button("系统登录项") { LoginItem.openSystemSettings() }, b]))
  }
  @objc func setLogin(_ b: NSSwitch) {
    do { try LoginItem.set(b.state == .on) } catch { report(error) }
    if b.state == .on && !LoginItem.isEnabled { LoginItem.openSystemSettings() }
    refresh()
  }
  func choose(_ apps: Bool) {
    let picker = NSOpenPanel()
    picker.canChooseDirectories = !apps
    picker.canChooseFiles = apps
    picker.allowsMultipleSelection = apps
    if apps { picker.allowedContentTypes = [.applicationBundle] }
    guard picker.runModal() == .OK else { return }
    if apps {
      let ids = picker.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
      defaults.set(
        Array(Set((defaults.stringArray(forKey: "ignored") ?? []) + ids)).sorted(),
        forKey: "ignored")
    } else {
      if let url = picker.url {
        do { try ExportFolder.select(url, defaults: defaults) } catch { report(error) }
      }
    }
    changed()
    refresh()
  }
  func editor(_ key: String, _ title: String) -> NSView {
    let field = NSTextView.scrollableTextView()
    field.widthAnchor.constraint(equalToConstant: 468).isActive = true
    field.heightAnchor.constraint(equalToConstant: 64).isActive = true
    field.borderType = .noBorder
    field.wantsLayer = true
    field.layer?.cornerRadius = 6
    field.layer?.masksToBounds = true
    field.layer?.borderColor = NSColor.separatorColor.cgColor
    field.layer?.borderWidth = 1
    let text = field.documentView as? NSTextView
    text?.isRichText = false
    text?.isAutomaticQuoteSubstitutionEnabled = false
    text?.textContainerInset = .init(width: 6, height: 5)
    text?.string = defaults.stringArray(forKey: key)?.joined(separator: "\n") ?? ""
    text?.setAccessibilityLabel(L(title))
    let save = Button("保存") {}
    save.setAccessibilityIdentifier("save." + key)
    save.widthAnchor.constraint(equalToConstant: 88).isActive = true
    save.run = { [weak self, weak text, weak save] in
      let values = text?.string.split(separator: "\n").map(String.init) ?? []
      do {
        if key == "patterns" { for value in values { _ = try NSRegularExpression(pattern: value) } }
        self?.defaults.set(values, forKey: key)
        self?.changed()
        save?.title = "✓ " + L("已保存")
        save?.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak save] in
          save?.title = L("保存")
          save?.isEnabled = true
        }
      } catch { report(error) }
    }
    let add = Button("添加应用") { [weak self] in self?.choose(true) }
    add.widthAnchor.constraint(equalToConstant: 88).isActive = true
    let actions = stack(key == "ignored" ? [save, add] : [save], vertical: true)
    actions.spacing = 6
    let line = stack([field, actions])
    line.spacing = 14
    let box = stack([caption(title, 13, .medium), line], vertical: true)
    box.spacing = 6
    return box
  }
  func settingRow(_ symbol: String, _ title: String, _ detail: String, _ action: NSView) -> NSView {
    let icon = NSImageView(
      image: NSImage(systemSymbolName: symbol, accessibilityDescription: L(title)) ?? NSImage())
    icon.contentTintColor = Ink.accent
    icon.widthAnchor.constraint(equalToConstant: 26).isActive = true
    let note = caption(detail, 12)
    note.textColor = Ink.muted
    let labels = stack([caption(title, 14, .medium), note], vertical: true)
    labels.spacing = 3
    let line = stack([icon, labels, flexibleGap(), action])
    line.widthAnchor.constraint(equalToConstant: 570).isActive = true
    return line
  }
  func permission(_ title: String, _ p: Perm) -> NSView {
    let granted = p.isGranted
    let b = Button(granted ? "已授权" : "去授权") {
      PermissionCard.open(p)
    }
    if granted { badge(b) } else { b.primaryStyle() }
    return settingRow(
      p == .accessibility ? "keyboard" : "camera.viewfinder", title,
      p == .accessibility ? "自动粘贴到刚才使用的应用" : "仅在你主动截图时读取屏幕", b)
  }
  private func badge(_ button: Button) {
    button.isBordered = false
    button.wantsLayer = true
    button.layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.13).cgColor
    button.layer?.cornerRadius = 11
    button.attributedTitle = NSAttributedString(
      string: "● " + L("已授权"),
      attributes: [
        .foregroundColor: NSColor.systemGreen,
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
      ])
    button.widthAnchor.constraint(equalToConstant: max(86, button.intrinsicContentSize.width + 18))
      .isActive = true
    button.heightAnchor.constraint(equalToConstant: 23).isActive = true
  }
  func guide() -> [NSView] {
    var status = "系统管理"
    if #available(macOS 15.4, *) {
      switch board.accessBehavior {
      case .alwaysDeny: status = "已拒绝"
      case .alwaysAllow: status = "已授权"
      default: status = "按系统提示授权"
      }
    }
    var indicator: NSView = caption(status, 12, .medium)
    if status == "已授权" {
      let show = Button("已授权") { [weak self] in self?.show(3) }
      badge(show)
      indicator = show
    }
    let clipboard = settingRow("doc.on.clipboard", "剪贴板历史", "仅本机保存，可在采集页暂停或排除应用", indicator)
    var rows: [NSView] = [clipboard]
    #if !STORE_BUILD
      rows.append(permission("辅助功能", .accessibility))
    #endif
    rows.append(permission("屏幕录制", .screenRecording))
    rows.append(
      settingRow(
        "command", "快捷键", shortcutSummary,
        Button("快捷键") { [weak self] in self?.show(1) }))
    rows.append(login())
    let start = historyButton
    start.bezelColor = .controlAccentColor
    start.controlSize = .large
    let bar = stack([Button("稍后再说") { [weak self] in self?.close() }, flexibleGap(), start])
    bar.widthAnchor.constraint(equalToConstant: 570).isActive = true
    rows.append(bar)
    return rows
  }
  func refresh() {
    shortcutButtons.removeAll()
    historyButton.removeFromSuperview()
    historyButton.title = L("返回主面板")
    title = L(Self.pages[page])
    toolbar?.selectedItemIdentifier = .init(Self.pages[page])
    var views = [NSView]()
    switch page {
    case 0:
      views = [
        languageControl(), login(), preference("menubar.rectangle", "menu", "显示菜单栏图标"),
        pasteTriggerPreference(),
        preference("leaf", "textOnly", "轻量常驻 · 后台仅采集纯文本"),
        preference("keyboard", "historyKeysOnly", "仅注册历史快捷键"),
        slider("limit", "历史条数", 5...100),
        slider("markLimit", "标记上限", 10...200),
        slider("days", "记录保留天数", 1...30), caption("截图、拼接、对比和文字识别按需启动", 12),
      ]
    case 1:
      for i in actions.indices {
        let shortcut = defaults.string(forKey: "name\(i)") ?? ["⌥⌘V", "⌥⌘S", "⌥⌘W", "⌥⌘H"][i]
        let b = Button(shortcut) {}
        shortcutButtons[i] = b
        b.isEnabled = i == 0 || !defaults.bool(forKey: "historyKeysOnly")
        b.run = { [weak self, weak b] in self?.record(i, b) }
        b.widthAnchor.constraint(greaterThanOrEqualToConstant: 88).isActive = true
        let symbol = [
          "clock.arrow.circlepath", "camera.viewfinder", "macwindow", "xmark.rectangle",
        ][i]
        b.setAccessibilityLabel(L(actions[i]) + " · " + L("快捷键"))
        b.setAccessibilityValue(shortcut)
        b.setAccessibilityHelp(L("点击组合键重新录制，按 Esc 取消"))
        if let issue = issue(at: i) {
          let reset = Button("恢复默认") { [weak self] in self?.restoreShortcut(i) }
          reset.setAccessibilityLabel(L(actions[i]) + " · " + L("恢复默认"))
          let row = settingRow(symbol, actions[i], issue.rawValue, stack([b, reset]))
          let note = (row as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSStackView }.first?
            .arrangedSubviews.compactMap { $0 as? NSTextField }.last
          note?.textColor = .systemRed
          note?.setAccessibilityLabel(L(actions[i]) + " · " + L("快捷键冲突"))
          note?.setAccessibilityValue(L(issue.rawValue))
          note?.setAccessibilityHelp(L("请重新录制或恢复默认快捷键"))
          views.append(row)
        } else {
          views.append(settingLine(symbol, actions[i], b))
        }
      }
      if defaults.bool(forKey: "historyKeysOnly") { views.append(caption("仅注册历史快捷键")) }
    case 2:
      let path = NSTextField(labelWithString: defaults.string(forKey: "folder") ?? L("不另存"))
      path.lineBreakMode = .byTruncatingMiddle
      path.widthAnchor.constraint(lessThanOrEqualToConstant: 550).isActive = true
      views = [
        preference("pin", "autoStage", "截图后自动钉为对比层"),
        preference("doc.on.doc", "autoCopy", "截图后复制到剪贴板"), path,
        stack([
          Button("选择保存位置") { [weak self] in self?.choose(false) },
          Button("不另存") { [weak self] in
            self?.defaults.removeObject(forKey: "folder")
            self?.defaults.removeObject(forKey: "folderBookmark")
            self?.refresh()
          },
        ]),
      ]
      views += languageChoices()
    case 3:
      views = [
        intervalChoice(),
        preference("square.on.square", "smartDedup", "跨应用智能去重"),
        preference("pause.circle", "paused", "暂停采集"),
        preference("leaf", "textOnly", "轻量常驻 · 后台仅采集纯文本"),
        stack(
          ["文本", "RTF", "HTML", "图片", "文件"].enumerated().map {
            toggle("type\($0.offset)", $0.element)
          }),
        editor("ignored", "忽略应用 ID（每行一个）"),
        editor("patterns", "忽略正则仅对纯文本生效（每行一个）"),
      ]
    case 4:
      views = [
        preference("macwindow.on.rectangle", "above", "压过全屏"), slider("opacity", "不透明度", 0.05...1),
      ]
    case 5:
      do {
        views = [
          NSTextField(
            labelWithString: L("数据库大小") + "  "
              + ByteCountFormatter.string(
                fromByteCount: try store.databaseSizeBytes(), countStyle: .file))
        ]
        let usage = try store.usedBytes()
        let limits = store.limits
        let state = !limits.enabled ? "守卫已关闭" : limits.warning(at: usage) ? "已达容量提醒线" : "守卫已开启"
        let info = NSTextField(labelWithString: L(state) + " · " + L("有效占用") + " "
          + ByteCountFormatter.string(fromByteCount: Int64(usage), countStyle: .binary))
        if limits.enabled && limits.recordCount > 0 {
          info.stringValue += " · " + String(format: L("记录上限 %d 条"), limits.recordCount)
        }
        info.textColor = limits.warning(at: usage) ? .systemOrange : .secondaryLabelColor
        views.append(preference("externaldrive.badge.checkmark", "storageGuard", "存储容量守卫"))
        views.append(info)
        for (i, name) in ["清空历史", "清空记录", "重置全部"].enumerated() {
          views.append(
            Button(name) { [weak self] in
              guard let self, confirm(L(["将未置顶历史移入记录？超限的旧记录将永久删除。", "清空记录？", "永久清除历史、记录和标记，并恢复默认设置？"][i])) else {
                return
              }
              do {
                if i == 0 {
                  try store.clearActive()
                } else if i == 1 {
                  try store.clearRecords()
                } else {
                  try store.reset()
                  reset()
                }
                changed()
                refresh()
              } catch {
                if error is Store.RecordCleanupFailure { changed(); refresh() }
                report(error)
              }
            })
        }
      } catch { report(error) }
    default: views = guide()
    }
    assemble(views)
  }
  static func keyLabel(_ code: UInt16, _ raw: String?) -> String {
    let special: [UInt16: String] = [
      49: "Space", 36: "↩", 76: "⌤", 48: "⇥", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓",
      126: "↑", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
    ]
    if let value = special[code] { return value }
    let functionKeys: [UInt16] = [
      122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]
    if let i = functionKeys.firstIndex(of: code) { return "F" + String(i + 1) }
    guard let raw, !raw.isEmpty,
      raw.unicodeScalars.allSatisfy({
        !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .privateUse
      })
    else { return "#" + String(code) }
    return raw.uppercased()
  }
  func record(_ i: Int, _ button: NSButton?) {
    endRecording()
    HotKeyCenter.shared.unregisterAll()
    refresh()
    let active = shortcutButtons[i] ?? button
    active?.title = L("按下快捷键…")
    active?.setAccessibilityValue(L("按下快捷键…"))
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      var rejected: Shortcuts.Issue?
      defer {
        endRecording()
        if let rejected {
          conflictIndex = i
          shortcutIssue = rejected
        }
        refresh()
      }
      let flags = event.modifierFlags
      guard event.keyCode != 53, !flags.intersection([.command, .option, .control]).isEmpty else {
        return nil
      }
      var mods = 0
      var name = ""
      for (flag, carbon, glyph) in [
        (NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
        (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘"),
      ] where flags.contains(flag) {
        mods |= carbon
        name += glyph
      }
      let code = UInt32(event.keyCode)
      rejected = shortcuts.issue(i, key: code, mods: UInt32(mods)) {
        HotKeyCenter.shared.register(keyCode: code, modifiers: UInt32(mods), handler: {}) != 0
      }
      if rejected != nil {
        NSSound.beep()
        return nil
      }
      defaults.set(Int(code), forKey: "key\(i)")
      defaults.set(mods, forKey: "mods\(i)")
      defaults.set(
        name + Self.keyLabel(event.keyCode, event.charactersIgnoringModifiers), forKey: "name\(i)")
      return nil
    }
  }
  func endRecording() {
    clearShortcutIssue()
    if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
      shortcuts.bind()
    }
  }
  package override func resignKey() {
    super.resignKey()
    if monitor != nil {
      endRecording()
      refresh()
    }
  }
  package override func close() {
    endRecording()
    super.close()
  }
}

final class SettingsSurface: NSView {
  override func draw(_ rect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    rect.fill()
  }
}
