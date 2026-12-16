// Recheck TCC state after returning from the relevant System Settings pane.
import AppKit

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

    package var settingsURL: URL {
        switch self {
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        }
    }
}
