// Connect menu, hotkeys and system lifecycle to the same user actions.
import AppKit
import ClipStageKit
import ClipStageStore
import ClipStageUI
#if DEBUG || DEVICE_CHECK
import ScreenCaptureKit
#endif

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var session: Session?
    private let instance = SingleInstance()

    @objc func reopenSettings(_ notification: Notification) {
        session?.settings.show()
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) { ScreenRecovery.schedule() }
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if (DEBUG && !STORE_BUILD) || DEVICE_CHECK
            if CommandLine.arguments.contains("--receiver") {
                DeviceCheck.receive()
                return
            }
            if CommandLine.arguments.contains("--device-check") {
                Task { await DeviceCheck.run() }
                return
            }
        #endif
        do {
            let demo = CommandLine.arguments.contains("--self-test")
            let dir =
                demo
                ? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                : URL.applicationSupportDirectory.appendingPathComponent("ClipStage")
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if !demo, try !instance.claim(in: dir, delegate: self) {
                NSApp.terminate(nil)
                return
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            let store = try Store(databaseURL: dir.appendingPathComponent("clipstage.sqlite"))
            if demo {
                let board = NSPasteboard.withUniqueName()
                let domain = UUID().uuidString
                guard let prefs = UserDefaults(suiteName: domain) else { exit(1) }
                defer {
                    board.releaseGlobally()
                    prefs.removePersistentDomain(forName: domain)
                    try? FileManager.default.removeItem(at: dir)
                }
                #if DEVICE_CHECK
                if CommandLine.arguments.contains("--qa-reopen") {
                    guard try instance.claim(in:dir,delegate:self) else { exit(0) }
                    let live = Session(store,board,prefs, domain: domain)
                    session = live
                    print("READY")
                    fflush(stdout)
                    let deadline = Date().addingTimeInterval(12)
                    while Date() < deadline && !live.settings.isVisible {
                        RunLoop.main.run(until:Date().addingTimeInterval(0.08))
                    }
                    guard live.settings.isVisible else {print("FAIL reopen");exit(1)}
                    print("PASS duplicate process reopened settings")
                    live.settings.close()
                    exit(0)
                }
                #endif
                let test = Session(store, board, prefs, domain: domain)
                if CommandLine.arguments.contains("--idle") {
                    prefs.set(true, forKey: "guided")
                    if CommandLine.arguments.contains("--light") {
                        prefs.set(true, forKey: "textOnly")
                        prefs.set(true, forKey: "historyKeysOnly")
                        test.configure()
                    }
                    test.shortcuts.execute = { _ in }
                    test.start()
                    print("READY")
                    fflush(stdout)
                    let seconds = min(86400,max(8,Int(ProcessInfo.processInfo.environment["CLIPSTAGE_TEST_SECONDS"] ?? "") ?? 8))
                    if CommandLine.arguments.contains("--panel") { test.panel.toggle() }
                    RunLoop.main.run(until: Date().addingTimeInterval(Double(seconds)))
                    test.poller.stop()
                } else {
                    try test.smoke()
                }
                DispatchQueue.main.async { NSApp.terminate(nil) }
            } else {
                let live = Session(store, .general, .standard, domain: Bundle.main.bundleIdentifier ?? "app.clipstage.mac")
                session = live
                live.start()
            }
        } catch {
            if CommandLine.arguments.contains("--self-test") {
                print("FAIL", error)
                exit(1)
            }
            report(error)
            NSApp.terminate(nil)
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        session?.settings.show()
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) { session?.recheck() }
}
@MainActor final class Session: NSObject {
    let store: Store
    let defaults: UserDefaults
    let preferenceDomain: PreferenceDomain
    let board: NSPasteboard
    var limit = 20
    var days = 3
    private var history: MainPanel?
    private var lastExternalApp: NSRunningApplication?
    private var currentFrontmostApp: () -> NSRunningApplication? = Paster.captureTarget

    private func rememberExternalApp(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != NSRunningApplication.current.processIdentifier,
              !app.isTerminated else { return }
        lastExternalApp = app
    }

    private func resolvePasteTarget() -> NSRunningApplication? {
        rememberExternalApp(currentFrontmostApp())
        guard let lastExternalApp, !lastExternalApp.isTerminated else { return nil }
        return lastExternalApp
    }

    var panel: MainPanel {
        if let history { return history }
        let panel = MainPanel(store: store, poller: poller, defaults: defaults)
        panel.limit = limit
        panel.days = days
        panel.longCapture = { [weak self] in self?.perform(6) }
        panel.capture = { [weak self] window in self?.perform(window ? 2 : 1) }
        panel.pair = { [weak self] a, b in self?.stages.compare(a, b) }
        panel.viewer = { [weak self] row in self?.stages.show(row, viewer: true) }
        panel.stage = { [weak self] row in self?.stages.show(row) }
        panel.settings = { [weak self] in self?.settings.show() }
        panel.maintain = { [weak self] in self?.retainHistory() }
        panel.marksChanged = { [weak self] in self?.stageManager?.refreshBookmarkButtons() }
        panel.prepare = { [weak self] in self?.retainHistory(clean: false) }
        panel.pasteTargetProvider = { [weak self] in self?.resolvePasteTarget() }
        history = panel
        return panel
    }
    let poller: PasteboardPoller
    let shortcuts: Shortcuts
    private var preferences: SettingsWindow?
    private let storageToast = ToastHUD()
    private var lastCapacityNotice = Date.distantPast
    func recheck() {
        poller.restart()
        preferences?.recheck()
    }
    @objc func recheckClipboard(_ note: Notification) {
        rememberExternalApp(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        if poller.accessDenied { poller.restart() }
    }
    var settings: SettingsWindow {
        if let preferences { return preferences }
        let settings = SettingsWindow(store: store, defaults: defaults, shortcuts: shortcuts)
        settings.useBoard(board)
        settings.openHistory = { [weak self] in
            self?.panel.showFromSettings()
        }
        settings.didChooseLanguage = { [weak self] in self?.refreshLanguage() }
        settings.increasedLimit = { [weak self] in self?.configure(refill: true) }
        settings.changed = { [weak self] in self?.configure() }
        settings.reset = { [weak self] in
            guard let self else { return }
            cancelEncodings()
            history?.clearMarkUndo()
            stages.closeAll()
            if board.name == .general, LoginItem.isEnabled { do { try LoginItem.set(false) } catch { report(error) } }
            preferenceDomain.reset()
            shortcuts.bind()
            refreshLanguage()
        }
        preferences = settings
        return settings
    }
    private var stageManager: Stages?
    var stages: Stages {
        if let stageManager { return stageManager }
        let manager = Stages(store: store, defaults: defaults)
        manager.board = board
        manager.selectPartner = { [weak self] row in self?.panel.compareFromStage(row) }
        manager.marksChanged = { [weak self] in self?.history?.refreshMarksFromStage() }
        stageManager = manager
        return manager
    }
    lazy var notice = CaptureNotice()
    private var captureController: CaptureSession?
    var capture: CaptureSession {
        if let captureController { return captureController }
        let controller = CaptureSession(defaults: defaults, board: board)
        controller.denied = { [weak self] in
            guard let self else { return }
            settings.show(6)
            if board.name == .general && !CommandLine.arguments.contains("--self-test") {
                PermissionCard.open(.screenRecording)
            }
        }
        controller.received = { [weak self] image, pin in self?.screenshot(image, pin: pin) }
        captureController = controller
        return controller
    }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    var suspended = Set<Int>()
    var maintenance: Task<Void, Never>?
    private var pendingCopies = [UUID: Task<Void, Never>]()
    private var latestCopy: Task<Void, Never>?
    private var encoding: Task<Void, Never>?
    private var pendingEncodings = [UUID: Task<Void, Never>]()
    private func cancelEncodings() {
        // Cancel even tasks whose queue wait has not started yet.
        poller.cancelConversion()
        for task in pendingCopies.values { task.cancel() }
        for task in pendingEncodings.values { task.cancel() }
        copyBatch = nil
    }
    // Each queue shares an expected generation only until an external writer intervenes.
    final class CaptureBatch {
        var expected: Int
        init(_ generation:Int) { expected = generation }
    }
    private var copyBatch: CaptureBatch?
    init(_ store: Store, _ board: NSPasteboard, _ defaults: UserDefaults, domain: String) {
        preferenceDomain = PreferenceDomain(defaults, name: domain)
        self.store = store
        self.board = board
        self.defaults = defaults
        poller = PasteboardPoller(board, defaults: defaults)
        shortcuts = Shortcuts(defaults)
        super.init()
        Language.load(defaults)
        defaults.register(defaults: [
            "storageGuard": true, "smartDedup": true, "limit": 20, "markLimit": 50, "days": 3, "autoStage": true, "autoCopy": true, "menu": true, "opacity": 1.0,
            "type0": true, "type1": true, "type2": true, "type3": true, "type4": true,
            "ignored": [
                "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
                "org.keepassxc.keepassxc", "com.apple.Passwords", "com.lastpass.LastPass",
            ],
        ])
        shortcuts.execute = { [weak self] action in self?.performShortcut(action) }
        poller.onCopy = { [weak self] payload, source in
            guard let self else { return }
            do { try store.validateSize(payload.assets) } catch { return }
            let smart = defaults.bool(forKey: "smartDedup")
            if board.name == .general && (!pendingCopies.isEmpty || payload.kind != "text" || payload.assets.contains(where: { $0.1.count > 65536 })) {
                let predecessor = latestCopy
                let id = UUID()
                let task = Task { [weak self] in
                    defer { self?.pendingCopies[id] = nil }
                    await predecessor?.value
                    guard let self, !Task.isCancelled else { return }
                    do {
                        _ = try await payload.savePrepared(self.store, source: source, smart: smart)
                        self.schedule()
                    } catch is CancellationError { return }
                    catch StorageRejection.database { self.showCapacityNotice() }
                    catch is StorageRejection { return }
                    catch { report(error) }
                }
                pendingCopies[id] = task
                latestCopy = task
                return
            }
            do {
                _ = try payload.save(store, source: source, smart: smart)
                schedule()
            } catch StorageRejection.database { showCapacityNotice() }
            catch is StorageRejection { return }
            catch { report(error) }
        }
        item.button?.image = NSImage(
            systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "ClipStage")
        item.button?.target = self
        item.button?.action = #selector(click)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        rebuildMenu()
        configure()
    }
    @objc func refreshLanguage() {
        guard Language.load(defaults) else { return }
        rebuildMenu()
        editCommands()
        preferences?.refreshLanguage()
        if history?.isVisible != true { history = nil }
        captureController?.refreshLanguage()
        item.button?.toolTip = shortcuts.conflicts.isEmpty ? "ClipStage" : L("快捷键冲突")
    }
    func rebuildMenu() {
        menu.removeAllItems()
        for (i, name) in ["打开历史", "区域截图", "窗口截图", "关闭全部对比层", "设置", "退出"].enumerated() {
            if i == 3 {
                let long = menu.addItem(withTitle: L("滚动长图"), action: #selector(command), keyEquivalent: "")
                long.target = self
                long.tag = 6
            }
            if i == 4 { menu.addItem(.separator()) }
            let entry = menu.addItem(withTitle: L(name), action: #selector(command), keyEquivalent: "")
            entry.tag = i
            entry.target = self
        }
    }
    func smoke() throws {
        try CaptureLanguages.verifyTranslationRoutes()
        func render(_ window: NSWindow, _ name: String) throws {
            guard CommandLine.arguments.contains("--render"), let view = window.contentView else { return }
            view.layoutSubtreeIfNeeded()
            if ["history", "mini-image", "stage-a", "editor", "image-viewer"].contains(name) || name.hasPrefix("settings-") {
                for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                    guard let button = window.standardWindowButton(kind), button.isEnabled, !button.isHidden else {
                        print("FAIL window buttons", name, kind.rawValue)
                        throw CocoaError(.fileReadUnknown)
                    }
                }
                print("PASS window buttons", name)
            }
            #if DEBUG || DEVICE_CHECK
            // PDFKit and Quick Look draw out of process or into composited layers.
            // Restrict capture to this synthetic test window. Never fall back to the desktop.
            let chrome = CommandLine.arguments.contains("--window-chrome")
                && ["history", "mini-image", "stage-a", "editor", "settings-0"].contains(name)
            if chrome || ["files","files-viewer","quicklook-file"].contains(name), board.name != .general,
               window.isVisible, CGPreflightScreenCaptureAccess() {
                var completed = false
                let capture = Task { @MainActor in
                    defer { completed = true }
                    try await Task.sleep(for:.milliseconds(350))
                    let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
                    guard let source = content.windows.first(where:{
                      $0.windowID == CGWindowID(window.windowNumber) && $0.owningApplication?.processID == getpid()
                    }) else {return}
                    let image = try await ScreenCapture.capture(.zero,window:source,content:content)
                    try Task.checkCancellation()
                    try ClipPayload.image(image).assets[0].1.write(to:URL(fileURLWithPath:"build/" + name + "-live.png"))
                    print("PASS synthetic window capture",name)
                }
                let deadline = Date().addingTimeInterval(3)
                while !completed && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.04)) }
                capture.cancel()
            }
            #endif
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: "build/" + name + ".png"))
        }
        guard history == nil, preferences == nil, stageManager == nil, captureController == nil else {
            throw CocoaError(.fileReadUnknown)
        }
        defaults.set(true, forKey: "textOnly")
        configure()
        guard poller.enabled == ["public.utf8-plain-text"] else { throw CocoaError(.fileReadUnknown) }
        defaults.removeObject(forKey: "textOnly")
        configure()
        guard poller.enabled.contains("public.png") else { throw CocoaError(.fileReadUnknown) }
        if board.name != .general {
            let previous = store.limits
            var restricted = previous
            restricted.enabled = true
            restricted.hardBytes = 1
            store.limits = restricted
            board.clearContents()
            board.setString("capacity rejection fixture", forType: .string)
            poller.poll(source: nil)
            store.limits = previous
            guard storageToast.isVisible, try store.activeClips(limit: 1).isEmpty else {
                throw CocoaError(.fileReadUnknown)
            }
            storageToast.dismiss()
            print("PASS capacity rejection displays capture feedback and leaves history empty")
        }
        power(Notification(name:sleepEvents[1]))
        power(Notification(name:wakeEvents[0]))
        guard suspended.isEmpty else {throw CocoaError(.fileReadUnknown)}
        power(Notification(name:sleepEvents[2]))
        power(Notification(name:sleepEvents[0]))
        power(Notification(name:wakeEvents[0]))
        guard suspended == [2] else {throw CocoaError(.fileReadUnknown)}
        power(Notification(name:wakeEvents[2]))
        guard suspended.isEmpty else {throw CocoaError(.fileReadUnknown)}
        print("PASS unpaired wake and inactive session guard")
        print("PASS idle modules lazy and text-only preference restores formats")
        poller.start()
        board.clearContents()
        board.setString("ClipStage Test", forType: .string)
        poller.poll(source: "test")
        poller.stop()
        guard let row = try store.activeClips(limit: 20).first, row.text == "ClipStage Test" else {
            throw CocoaError(.fileReadUnknown)
        }
        HotKeyCenter.shared.install()
        shortcuts.bind()
        print("Hotkey conflicts:", shortcuts.conflicts.sorted())
        HotKeyCenter.shared.unregisterAll()
        panel.toggle()
        guard panel.isVisible else { throw CocoaError(.fileReadUnknown) }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 100),
                             styleMask: [.titled], backing: .buffered, defer: false)
        panel.beginSheet(sheet)
        performShortcut(0)
        performShortcut(1)
        panel.toggle()
        let stayedAttached = panel.isVisible && panel.attachedSheet === sheet
        panel.endSheet(sheet)
        sheet.orderOut(nil)
        guard stayedAttached else { throw CocoaError(.fileReadUnknown) }
        print("PASS global history and capture shortcuts preserve attached sheet")
        try render(panel, "history")
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags) throws {
            guard
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)
            else { throw CocoaError(.fileReadUnknown) }
            panel.sendEvent(event)
        }
        try key(35,[.command,.option])
        guard try store.activeClips(limit:20).first?.pinned == false else {throw CocoaError(.fileReadUnknown)}
        panel.focusHistoryList()
        try key(35, .command)
        guard try store.activeClips(limit: 20).first?.pinned == true else { throw CocoaError(.fileReadUnknown) }
        try key(51, .command)
        guard try store.recordCount() == 1, let record = try store.recordClips().first,
              record.id == row.id, try store.promoteFromRecord(record) else { throw CocoaError(.fileReadUnknown) }
        panel.reload()
        try key(36, .option)
        guard !panel.isVisible, stages.count == 1 else { throw CocoaError(.fileReadUnknown) }
        stages.closeAll()
        for _ in 0..<5 {
            panel.toggle()
            try key(36, [])
            poller.poll(source: "test")
            guard !panel.isVisible, board.string(forType: .string) == row.text,
                try store.activeClips(limit: 20).first?.copyCount == 1
            else { throw CocoaError(.fileReadUnknown) }
        }
        print("PASS panel key events: pin, demote, restore, open stage, five isolated returns")
        guard let window = stages.show(row), window.isVisible else { throw CocoaError(.fileReadUnknown) }
        try render(window, "stage")
        stages.closeAll()
        guard let moved = stages.show(row) else { throw CocoaError(.fileReadUnknown) }
        moved.setFrame(moved.frame.insetBy(dx: -22, dy: -15).offsetBy(dx: 12, dy: 12), display: true)
        let expected = moved.frame
        moved.close()
        guard let restored = stages.show(row), abs(restored.frame.minX - expected.minX) < 1,
            abs(restored.frame.minY - expected.minY) < 1, abs(restored.frame.width - expected.width) < 1,
            abs(restored.frame.height - expected.height) < 1
        else { throw CocoaError(.fileReadUnknown) }
        stages.closeAll()
        print("PASS stage frame restoration")
        try settings.verifyShortcutIssues()
        for i in 0...6 {
            settings.show(i)
            try render(settings, "settings-\(i)")
        }
        if Bundle.main.bundleURL.pathExtension == "app" {
            settings.show(0)
            let defaultTitle = menu.items.first?.title
            for (tag, expected) in [("en", "Open History"), ("zh-Hans", "打开历史")] {
                settings.chooseLanguage(tag)
                guard menu.items.first?.title == expected, defaults.string(forKey: "interfaceLanguage") == tag
                else { throw CocoaError(.fileReadUnknown) }
                try render(settings, "language-" + tag)
            }
            settings.chooseLanguage("system")
            guard menu.items.first?.title == defaultTitle else { throw CocoaError(.fileReadUnknown) }
            print("PASS language en, zh-Hans, system and menu refresh")
        }
        if board.name != .general {
            defaults.set(true, forKey: "resetProbe")
            settings.reset()
            guard !defaults.bool(forKey: "resetProbe") else { throw CocoaError(.fileWriteUnknown) }
            print("PASS isolated settings reset")
        }
        settings.show(0)
        settings.historyButton.performClick(nil)
        guard !settings.isVisible, panel.isVisible else { throw CocoaError(.fileReadUnknown) }
        panel.close()
        print("PASS settings return to history")
        if CommandLine.arguments.contains("--render") {
            try capture.verifyOverlay(render)
            try panel.verifyHistoryStress()
            try panel.exerciseDesign(render)
            try panel.verifyHistoryRangeAndMarquee()
            guard let external = NSWorkspace.shared.runningApplications.first(where: {
                $0.processIdentifier != NSRunningApplication.current.processIdentifier && !$0.isTerminated
                    && $0.activationPolicy == .regular
            }) ?? NSWorkspace.shared.runningApplications.first(where: {
                $0.processIdentifier != NSRunningApplication.current.processIdentifier && !$0.isTerminated
            }) else { throw CocoaError(.fileReadUnknown) }
            recheckClipboard(Notification(name: NSWorkspace.didActivateApplicationNotification,
                userInfo: [NSWorkspace.applicationUserInfoKey: external]))
            let savedFrontmost = currentFrontmostApp
            currentFrontmostApp = { .current }
            let menuAction = NSMenuItem()
            menuAction.tag = 0
            try panel.exerciseClipboardMatrix(expectedTarget: external, openers: [
                { self.perform(0) },
                { self.command(menuAction) },
                { self.settings.show(0); self.settings.historyButton.performClick(nil) },
            ])
            currentFrontmostApp = savedFrontmost
            try stages.verifyPair(render)
            stages.closeAll()
        }
        if board.name != .general {
            defaults.set(false,forKey:"autoStage")
            defaults.set(true,forKey:"autoCopy")
            func sample(_ width:Int) throws -> CGImage {
                guard let ctx = CGContext(data:nil,width:width,height:32,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.displayP3)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),let image = ctx.makeImage() else {throw CocoaError(.fileReadUnknown)}
                return image
            }
            func drain() throws {
                var finished = false
                Task { await encoding?.value; finished = true }
                let deadline = Date().addingTimeInterval(3)
                while !finished && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.03)) }
                guard finished else {throw CocoaError(.fileReadUnknown)}
            }
            let beforeCaptureMarks = try store.markCount()
            let first = try sample(64), second = try sample(71)
            screenshot(first,pin:false)
            screenshot(second,pin:false)
            try drain()
            guard try board.data(forType:.png) == ClipPayload.image(second).assets[0].1 else {
                print("FAIL queue generation");throw CocoaError(.fileReadUnknown)
            }
            screenshot(first,pin:false)
            board.clearContents()
            board.setString("external",forType:.string)
            try drain()
            guard board.string(forType:.string) == "external" else {throw CocoaError(.fileReadUnknown)}
            screenshot(first, pin: false)
            screenshot(second, pin: false)
            cancelEncodings()
            try drain()
            guard board.string(forType: .string) == "external" else { throw CocoaError(.fileWriteUnknown) }
            print("PASS cancelled encoding queue preserves board")
            print("PASS two queued screenshots, external change preserved")
            guard try store.markCount() == beforeCaptureMarks,
                  let image = try store.activeClips(limit: limit).first(where: { $0.kind == "image" }) else {
                throw CocoaError(.fileReadUnknown)
            }
            print("PASS screenshots do not automatically enter Marks")
            if CommandLine.arguments.contains("--render") {
                try stages.verifyDeferredScreenshotSave(image, panel: panel)
            }
        }
        print("PASS menu, isolated poll → database → panel → stage, seven preferences pages")
    }
    func configure(refill: Bool = false) {
        store.limits = StorageLimits(defaults: defaults)
        let oldLimit = limit
        limit = min(100, max(5, defaults.integer(forKey: "limit")))
        days = min(30, max(1, defaults.integer(forKey: "days")))
        history?.limit = limit
        history?.days = days
        history?.refreshPasteTrigger()
        if poller.pausedByUser != defaults.bool(forKey: "paused") {
            poller.pausedByUser = defaults.bool(forKey: "paused")
            if poller.pausedByUser { poller.stop() } else if suspended.isEmpty { poller.start() }
        }
        poller.enabled = Set(
            zip(PasteboardPoller.formats, [0, 1, 2, 3, 3, 4]).compactMap {
                defaults.bool(forKey: "type\($1)") ? $0.rawValue : nil
            })
        if defaults.bool(forKey: "textOnly") {
            poller.enabled = [NSPasteboard.PasteboardType.string.rawValue]
        }
        poller.ignored = Set(defaults.stringArray(forKey: "ignored") ?? [])
        poller.restart()
        poller.patterns = defaults.stringArray(forKey: "patterns") ?? []
        item.isVisible = defaults.bool(forKey: "menu")
        retainHistory(refill: refill && limit > oldLimit)
    }
    func editCommands() {
        let edit = NSMenu()
        for (title, selector, key) in [
            ("剪切", #selector(NSText.cut(_:)), "x"), ("复制", #selector(NSText.copy(_:)), "c"),
            ("粘贴", #selector(NSText.paste(_:)), "v"), ("全选", #selector(NSText.selectAll(_:)), "a"),
        ] {
            edit.addItem(withTitle: L(title), action: selector, keyEquivalent: key)
        }
        let main = NSMenu()
        main.addItem(withTitle: "ClipStage", action: nil, keyEquivalent: "").submenu = NSMenu()
        main.addItem(withTitle: L("编辑"), action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }
    func start() {
        if board.name == .general {
            Task.detached(priority: .utility) { [store] in
                do {
                    while try store.backfillBatch(hash: { $0.contentHash }) {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                } catch is CancellationError {
                    return
                } catch {
                    NSLog("ClipStage: content hash backfill interrupted; will resume on next launch")
                }
            }
        }
        editCommands()
        NotificationCenter.default.addObserver(
            self, selector: #selector(localeChanged(_:)), name: NSLocale.currentLocaleDidChangeNotification,
            object: nil)
        HotKeyCenter.shared.install()
        shortcuts.bind()
        poller.start()
        rememberExternalApp(currentFrontmostApp())
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(recheckClipboard(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for name in sleepEvents + wakeEvents {
            center.addObserver(self, selector: #selector(power), name: name, object: nil)
        }
        Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.retainHistory() }
        }
        if !shortcuts.conflicts.isEmpty {
            item.isVisible = true
            item.button?.toolTip = L("快捷键冲突")
        }
        if !defaults.bool(forKey: "guided") {
            defaults.set(true, forKey: "guided")
            settings.show(6)
        } else if !shortcuts.conflicts.isEmpty {
            settings.show(1)
        }
    }
    @objc func localeChanged(_ note: Notification) { refreshLanguage() }
    let sleepEvents = [
        NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
        NSWorkspace.sessionDidResignActiveNotification,
    ]
    let wakeEvents = [
        NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
        NSWorkspace.sessionDidBecomeActiveNotification,
    ]
    @objc func power(_ note: Notification) {
        if let i = sleepEvents.firstIndex(of: note.name) {
            captureController?.interrupt()
            suspended.insert(i)
            poller.stop()
        }
        if let i = wakeEvents.firstIndex(of: note.name) {
            let wasSuspended = !suspended.isEmpty
            // Waking the machine also clears stale display sleep, never an inactive login session.
            if i == 2 { suspended.removeAll() }
            else if i == 0 { suspended.subtract([0,1]) }
            else { suspended.remove(i) }
            if wasSuspended && suspended.isEmpty {
                retainHistory()
                poller.start()
            }
        }
    }
    private func showCapacityNotice() {
        let now = Date()
        guard now.timeIntervalSince(lastCapacityNotice) >= 5 else { return }
        lastCapacityNotice = now
        storageToast.show(L("存储空间不足，本次复制未收录。请取消旧标记或调整存储设置"),
                          near: history.flatMap { $0.isVisible ? $0 : nil })
    }
    func schedule() {
        maintenance?.cancel()
        maintenance = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.retainHistory(clean: false)
        }
    }
    func retainHistory(clean: Bool = true, refill: Bool = false) {
        do {
            try store.applyRetention(activeCount: limit, days: days, refill: refill)
            if clean { try store.removeOrphans() }
            if let history, history.isVisible { history.reload(ifChanged:true) }
        } catch { report(error) }
    }
    func screenshot(_ image: CGImage, pin: Bool) {
        let generation = board.changeCount
        let batch: CaptureBatch
        if let current = copyBatch, current.expected == generation { batch = current }
        else { batch = CaptureBatch(generation); copyBatch = batch }
        let previous = encoding
        let id = UUID()
        let task = Task { [weak self] in
            defer { self?.pendingEncodings[id] = nil }
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            do {
                let (payload, digest) = try await ClipPayload.encodeScreenshot(image)
                guard !Task.isCancelled else { return }
                let row = try await payload.savePrepared(store, source: Bundle.main.bundleIdentifier, digest: digest, smart: defaults.bool(forKey: "smartDedup"))
                schedule()
                let stage = pin || defaults.bool(forKey: "autoStage") ? stages.show(row) : nil
                let copy = defaults.bool(forKey: "autoCopy") && batch.expected == board.changeCount
                if copy && !PasteboardWriter.write(payload.assets, to: board) {
                    throw CocoaError(.fileWriteUnknown)
                }
                if copy { batch.expected = board.changeCount }
                if board.name != .general { return }
                notice.present(payload, stage: stage, copied: copy)
                if let png = payload.assets.first?.1 { try ExportFolder.save(png, defaults: defaults) }
            } catch is CancellationError {
                return
            } catch { if !Task.isCancelled { report(error) } }
        }
        encoding = task
        pendingEncodings[id] = task
    }
    @objc func click() {
        if NSApp.currentEvent?.type == .rightMouseUp, let button = item.button {
            menu.popUp(positioning: nil, at: .zero, in: button)
        } else {
            perform(0)
        }
    }
    @objc func command(_ sender: NSMenuItem) { perform(sender.tag) }
    func performShortcut(_ action: Int) {
        guard NSApp.modalWindow == nil,
              !NSApp.windows.contains(where: { $0.isVisible && $0.attachedSheet != nil }),
              history?.blocksGlobalHotkeys != true else { return }
        perform(action)
    }
    func perform(_ action: Int) {
        switch action {
        case 0: panel.toggle()
        case 1, 2, 6:
            history?.close()
            capture.begin(window: action == 2, scrolling: action == 6)
        case 3: stageManager?.closeAll()
        case 4: settings.show()
        default: NSApp.terminate(nil)
        }
    }
}
