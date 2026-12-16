// Dedicated QA processes exercise foreground routing without reading a system clipboard.
#if (DEBUG && !STORE_BUILD) || DEVICE_CHECK
  import AppKit
  import Carbon
  import ClipStageKit
  import ClipStageStore
  import ScreenCaptureKit
  import Vision
  import ClipStageUI

  @MainActor enum DeviceCheck {
    static var window: NSWindow?
    static var monitor: Any?
    static func receive() {
      let args = CommandLine.arguments
      guard args.count == 4, args[2].hasPrefix("ClipStageTest-"),
        args[3].hasPrefix("ClipStageTest-")
      else {
        exit(1)
      }
      let input = NSPasteboard(name: .init(args[2]))
      let reply = NSPasteboard(name: .init(args[3]))
      let win = NSWindow(
        contentRect: .init(x: 0, y: 0, width: 460, height: 260), styleMask: .titled,
        backing: .buffered,
        defer: false)
      window = win
      win.title = "ClipStage · Test Receiver"
      let label = NSTextField(labelWithString: "ClipStage Test")
      label.frame = .init(x: 30, y: 95, width: 380, height: 50)
      label.font = .preferredFont(forTextStyle: .title1)
      let scroll = NSScrollView(frame: .init(x: 0, y: 0, width: 460, height: 260))
      let page = NSView(frame: .init(x: 0, y: 0, width: 460, height: 1300))
      for i in 0..<47 {
        let row = NSTextField(
          labelWithString: String(
            format: "%02d    Sample  •  %05d     ClipStage    /   %d", i, (i * 7529) % 98765, i * 17
          ))
        row.font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        row.frame = .init(x: 16, y: 1260 - i * 27, width: 420, height: 23)
        page.addSubview(row)
      }
      let fixture = NSView(frame: .init(x: 118, y: 80, width: 224, height: 100))
      fixture.wantsLayer = true
      fixture.layer?.backgroundColor = NSColor.systemOrange.cgColor
      scroll.documentView = page
      win.contentView?.addSubview(scroll)
      scroll.contentView.scroll(to: .init(x: 0, y: 1040))
      Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
        MainActor.assumeIsolated {
          if input.string(forType: .string) == "show-selection" {
            if fixture.superview == nil { win.contentView?.addSubview(fixture) }
            return
          }
          fixture.removeFromSuperview()
          guard let value = NSPasteboard(name: .init(args[2])).string(forType: .string),
            value.hasPrefix("scroll-"), let offset = Int(value.dropFirst(7))
          else { return }
          scroll.contentView.scroll(to: .init(x: 0, y: 1040 - offset))
          scroll.reflectScrolledClipView(scroll.contentView)
        }
      }
      win.backgroundColor = .systemIndigo
      if let screen = NSScreen.screens.max(by: { $0.backingScaleFactor < $1.backingScaleFactor }) {
        win.setFrameOrigin(
          .init(x: screen.visibleFrame.midX - 230, y: screen.visibleFrame.midY - 144))
      } else {
        win.center()
      }
      NSApp.activate(ignoringOtherApps: true)
      win.makeKeyAndOrderFront(nil)
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        guard event.charactersIgnoringModifiers?.lowercased() == "v",
          event.modifierFlags.contains(.command)
        else { return event }
        if let bytes = input.data(forType: .png), NSImage(data: bytes) != nil {
          reply.clearContents()
          reply.setData(bytes, forType: .png)
          return nil
        }
        guard let text = input.string(forType: .string) else { return event }
        win.contentView?.addSubview(label)
        label.stringValue = text
        reply.clearContents()
        reply.setString(text, forType: .string)
        return nil
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 25) { NSApp.terminate(nil) }
    }
    static func run() async {
      let prior = NSWorkspace.shared.frontmostApplication
      let input = NSPasteboard(name: .init("ClipStageTest-" + UUID().uuidString))
      let reply = NSPasteboard(name: .init("ClipStageTest-" + UUID().uuidString))
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let process = Process()
      process.executableURL = Bundle.main.executableURL
      process.arguments = ["--receiver", input.name.rawValue, reply.name.rawValue]
      var pass = false
      do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let store = try Store(databaseURL: dir.appendingPathComponent("device.sqlite"))
        let suite = UUID().uuidString
        guard let prefs = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadUnknown) }
        defer { prefs.removePersistentDomain(forName: suite) }
        let session = Session(store, input, prefs, domain: suite)
        #if STORE_BUILD
          let sample = "ClipStage Sandbox QA"
          input.clearContents()
          guard input.setString(sample, forType: .string) else {
            print("FAIL write sample")
            throw CocoaError(.fileWriteUnknown)
          }
          session.poller.poll(source: "test")
          guard try store.activeClips(limit: 1).first?.text == sample else {
            print("FAIL capture")
            throw CocoaError(.fileReadUnknown)
          }
          session.panel.toggle()
          guard session.panel.isVisible else { throw CocoaError(.fileReadUnknown) }
          session.panel.paste()
          guard !session.panel.isVisible, input.string(forType: .string) == sample,
            input.types?.contains(PasteboardPoller.marker) == true
          else {
            print("FAIL copy marker", session.panel.isVisible)
            throw CocoaError(.fileReadUnknown)
          }
          print("PASS Store copy-only path on private pasteboard")
        #else
          try process.run()
          try await Task.sleep(for: .milliseconds(800))
          guard let target = NSRunningApplication(processIdentifier: process.processIdentifier)
          else {
            throw CocoaError(.fileReadUnknown)
          }
          var ocrFixture: CGImage?
          if CGPreflightScreenCaptureAccess() {
            let content = try await SCShareableContent.excludingDesktopWindows(
              true, onScreenWindowsOnly: true)
            guard
              let window = content.windows.first(where: {
                $0.owningApplication?.processID == process.processIdentifier && $0.windowLayer == 0
              })
            else { throw CocoaError(.fileReadUnknown) }
            let image = try await ScreenCapture.capture(.zero, window: window, content: content)
            let filter = SCContentFilter(desktopIndependentWindow: window)
            guard image.width == Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
            else {
              throw CocoaError(.fileReadUnknown)
            }
            print(
              "PASS isolated SCK window", image.width, image.height, "screens",
              NSScreen.screens.count
            )
            input.clearContents()
            input.setString("show-selection", forType: .string)
            try await Task.sleep(for: .milliseconds(250))
            try await CaptureSession(defaults: prefs, board: input).verifySelection(window, content: content)
            input.clearContents()
            try await Task.sleep(for: .milliseconds(180))
            let shot = try ClipPayload.image(image)
            guard PasteboardWriter.write(shot.assets, to: input),
              input.data(forType: .png) == shot.assets.first?.1
            else { throw CocoaError(.fileWriteUnknown) }
            print("PASS PNG round trip")
            if AXIsProcessTrusted() {
              target.activate()
              let sent = await Paster.paste(
                into: target, generation: input.changeCount, board: input)
              for _ in 0..<30 where reply.data(forType: .png) == nil {
                try await Task.sleep(for: .milliseconds(30))
              }
              guard sent, reply.data(forType: .png) == shot.assets.first?.1 else {
                throw CocoaError(.fileReadUnknown)
              }
              print("PASS receiver decoded PNG on directed Cmd-V")
            }
            ocrFixture = image
            let frame = CGRect(
              x: window.frame.minX,
              y: (NSScreen.screens.first?.frame.maxY ?? 0) - window.frame.maxY,
              width: window.frame.width, height: window.frame.height)
            let region = frame.insetBy(dx: 32, dy: 45)
            let before = try await ScreenCapture.isolated(region, frame: frame, window: window)
            let cover = NSPanel(
              contentRect: region, styleMask: [.borderless, .nonactivatingPanel],
              backing: .buffered, defer: false)
            cover.backgroundColor = .systemRed
            cover.level = .floating
            cover.ignoresMouseEvents = true
            cover.orderFrontRegardless()
            defer { cover.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(180))
            let after = try await ScreenCapture.isolated(region, frame: frame, window: window)
            guard try ClipPayload.image(before).assets[0].1 == ClipPayload.image(after).assets[0].1
            else {
              print("FAIL foreground overlay changed crop")
              throw CocoaError(.fileReadUnknown)
            }
            print("PASS fully covered window crop", before.width, before.height)
            let cropStitch = try LongCapture(before)
            let stitch = try LongCapture(image)
            for position in [68, 140, 199, 280] {
              input.clearContents()
              input.setString("scroll-" + String(position), forType: .string)
              try await Task.sleep(for: .milliseconds(300))
              let next = try await ScreenCapture.capture(.zero, window: window, content: content)
              let crop = try await ScreenCapture.isolated(region, frame: frame, window: window)
              print("Crop sample", position, try await cropStitch.append(crop))
              let state = try await stitch.append(next)
              print("Scroll sample", position, state)
            }
            let result = try await stitch.finish()
            cover.orderOut(nil)
            let cropped = try await cropStitch.finish()
            guard cropped.height == before.height + Int(280 * CGFloat(filter.pointPixelScale))
            else {
              print("FAIL covered stitching", cropped.height)
              throw CocoaError(.fileReadUnknown)
            }
            try ClipPayload.image(cropped).assets[0].1.write(
              to: URL(fileURLWithPath: "build/scroll-covered.png"))
            print("PASS covered scroll", cropped.width, cropped.height)
            let expected = image.height + Int(280 * CGFloat(filter.pointPixelScale))
            guard result.height == expected else {
              print("FAIL stitched height", result.height, expected)
              throw CocoaError(.fileReadUnknown)
            }
            try ClipPayload.image(result).assets[0].1.write(
              to: URL(fileURLWithPath: "build/scroll-device-retina.png"))
            print("PASS live NSScrollView + SCK", result.width, result.height)
          } else {
            print("SKIP screen access unavailable")
          }
          guard AXIsProcessTrusted() else { throw CocoaError(.fileReadNoPermission) }
          let hot = HotKeyCenter.shared
          hot.install()
          let id = hot.register(
            keyCode: UInt32(kVK_ANSI_J),
            modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey)
          ) {
            session.panel.toggle()
          }
          guard id != 0 else { throw CocoaError(.fileReadUnknown) }
          defer { hot.unregister(id) }
          for i in 1...5 {
            target.activate()
            try await Task.sleep(for: .milliseconds(150))
            guard Paster.captureTarget()?.processIdentifier == target.processIdentifier else {
              print("FAIL receiver not active")
              throw CocoaError(.fileReadUnknown)
            }
            let sample = "ClipStage-\(i)"
            input.clearContents()
            input.setString(sample, forType: .string)
            session.poller.poll(source: "test")
            let useDoubleClick = i > 2
            prefs.set(useDoubleClick ? "doubleClick" : "confirm", forKey: "pasteTriggerMode")
            session.panel.refreshPasteTrigger()
            if useDoubleClick {
              input.clearContents()
              input.setString("Top row", forType: .string)
              session.poller.poll(source: "test")
            }
            for pressed in [true, false] {
              let event = CGEvent(
                keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_J), keyDown: pressed)
              event?.flags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
              event?.post(tap: .cghidEventTap)
            }
            for _ in 0..<50 {
              if session.panel.isVisible && session.panel.isKeyWindow { break }
              try await Task.sleep(for: .milliseconds(30))
            }
            try await Task.sleep(for: .milliseconds(300))
            guard session.panel.isVisible, session.panel.isKeyWindow else {
              print(
                "FAIL panel not visible", session.panel.isVisible, session.panel.isKeyWindow,
                NSApp.isActive,
                Paster.captureTarget()?.processIdentifier == target.processIdentifier)
              throw CocoaError(.fileReadUnknown)
            }
            if useDoubleClick {
              try session.panel.clickTestRow(1, count: 2)
            } else {
              guard
                let event = NSEvent.keyEvent(
                  with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                  windowNumber: session.panel.windowNumber, context: nil, characters: "\r",
                  charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
              else { throw CocoaError(.fileReadUnknown) }
              session.panel.sendEvent(event)
            }
            guard !session.panel.isVisible, input.string(forType: .string) == sample else {
              print(
                "FAIL click fixture", i, "visible", session.panel.isVisible, "match",
                input.string(forType: .string) == sample)
              throw CocoaError(.fileReadUnknown)
            }
            let sent = await Paster.paste(into: target, generation: input.changeCount, board: input)
            try await Task.sleep(for: .milliseconds(170))
            guard sent, reply.string(forType: .string) == sample else {
              print("FAIL receipt", i, sent)
              throw CocoaError(.fileReadUnknown)
            }
            print(
              "PASS hotkey, foreground and receiver Cmd-V",
              useDoubleClick ? "second-row double-click" : "return",
              i)
          }
          if let fixture = ocrFixture {
            if CommandLine.arguments.contains("--ocr") {
              prefs.set("en-US", forKey: "ocrLanguage")
              let languages = CaptureLanguages.recognition(prefs)
              let recognized = try await Task.detached {
                let request = VNRecognizeTextRequest()
                request.recognitionLanguages = languages
                try VNImageRequestHandler(cgImage: fixture).perform([request])
                return request.results?.contains(where: {
                  $0.topCandidates(1).first?.string.lowercased().contains("sample") == true
                }) == true
              }.value
              guard recognized else { throw CocoaError(.fileReadUnknown) }
              print("PASS Vision OCR configured en-US")
            }
          }
        #endif
        pass = true
      } catch { print("FAIL", error.localizedDescription) }
      if process.isRunning { process.terminate() }
      input.releaseGlobally()
      reply.releaseGlobally()
      try? FileManager.default.removeItem(at: dir)
      prior?.activate()
      exit(pass ? 0 : 1)
    }
  }
#endif
