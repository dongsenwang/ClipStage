// Recheck TCC state after returning from the relevant System Settings pane.
import AppKit
import ScreenCaptureKit

package enum Perm {
    case accessibility, screenRecording

    package var isGranted: Bool {
        switch self {
        case .accessibility:
            #if STORE_BUILD
                return false
            #else
                return AXIsProcessTrusted()
            #endif
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        }
    }

    /// 触发系统弹窗（accessibility 用；用户已明确拒绝过则不会再弹，需引导去设置）
    package func promptIfPossible() {
        switch self {
        case .accessibility:
            #if STORE_BUILD
                return
            #else
                _ = AXIsProcessTrustedWithOptions(
                    [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            #endif
        case .screenRecording:
            // 更可靠的做法：真正调一次 SCShareableContent，让系统弹窗并给出可读错误
            Task { _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        }
    }

    package var settingsURL: URL {
        switch self {
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        }
    }
}
