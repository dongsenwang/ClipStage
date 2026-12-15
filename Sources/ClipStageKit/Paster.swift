// Activation is asynchronous. Never send a paste to an unconfirmed foreground process.
import AppKit
import Carbon

@MainActor package enum Paster {
    package static func captureTarget() -> NSRunningApplication? { NSWorkspace.shared.frontmostApplication }
    #if !STORE_BUILD
        // Translate the Command layer of the active keyboard layout, including Dvorak-QWERTY.
        package static func pasteKey(for source:TISInputSource) -> CGKeyCode? {
            guard let raw = TISGetInputSourceProperty(source,kTISPropertyUnicodeKeyLayoutData) else {return nil}
            let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
            guard let bytes = CFDataGetBytePtr(data) else {return nil}
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            let keyboard = UInt32(LMGetKbdType())
            for code in UInt16(0)...UInt16(127) {
                var dead:UInt32 = 0
                var count = 0
                var chars = [UniChar](repeating:0,count:4)
                let status = UCKeyTranslate(layout,code,UInt16(kUCKeyActionDown),UInt32(cmdKey >> 8),
                    keyboard,OptionBits(kUCKeyTranslateNoDeadKeysMask),&dead,chars.count,&count,&chars)
                if status == noErr && count == 1 && (chars[0] == 118 || chars[0] == 86) {return code}
            }
            return nil
        }
        package static func paste(
            into target: NSRunningApplication?, generation: Int, board: NSPasteboard = .general, activate: Bool = true
        ) async -> Bool {
            guard AXIsProcessTrusted(), let target, target != .current, !target.isTerminated else { return false }
            if activate { target.activate() }
            for _ in 0..<50 {
                guard board.changeCount == generation, !Task.isCancelled else { return false }
                if captureTarget()?.processIdentifier == target.processIdentifier && !NSApp.isActive {
                    guard let source = CGEventSource(stateID: .combinedSessionState) else { return false }
                    source.setLocalEventsFilterDuringSuppressionState(
                        [.permitLocalMouseEvents, .permitSystemDefinedEvents],
                        state: .eventSuppressionStateSuppressionInterval)
                    guard let layout = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let key = pasteKey(for:layout) else { return false }
                    let flags: CGEventFlags = .maskCommand
                    guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
                    else { return false }
                    down.flags = flags
                    up.flags = flags
                    guard captureTarget()?.processIdentifier == target.processIdentifier, !NSApp.isActive,
                        !target.isTerminated, board.changeCount == generation
                    else { return false }
                    // A late focus switch must never redirect a paste into an unrelated app.
                    down.postToPid(target.processIdentifier)
                    // Always release to the same PID, including on cancellation.
                    try? await Task.sleep(for:.milliseconds(15))
                    if !target.isTerminated { up.postToPid(target.processIdentifier) }
                    return true
                }
                guard activate else { return false }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return false }
            }
            return false
        }
    #endif
}
