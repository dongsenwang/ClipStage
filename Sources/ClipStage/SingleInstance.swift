// Reserve the live session before opening SQLite or registering any menu item, hotkey or poller.
import AppKit
import Darwin

@MainActor final class SingleInstance {
    private var descriptor: Int32 = -1
    private static let reopen = Notification.Name("app.clipstage.reopenSettings")
    #if DEVICE_CHECK
    private static let identifiers = [Bundle.main.bundleIdentifier ?? "app.clipstage.qa"]
    #else
    private static let identifiers = ["app.clipstage.mac", "app.clipstage.store"]
    #endif

    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }

    private func existingOwner() -> NSRunningApplication? {
        let current = NSRunningApplication.current
        return Self.identifiers.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .filter { !$0.isTerminated && $0.processIdentifier != current.processIdentifier }
            .first { other in
                if let a = other.launchDate, let b = current.launchDate, a != b { return a < b }
                return other.processIdentifier < current.processIdentifier
            }
    }

    func claim(in directory: URL, delegate: AppDelegate) throws -> Bool {
        // Also recognize older builds and the sandbox flavor, whose data directories differ.
        if let other = existingOwner() {
            _ = other.activate()
            // Sandbox-compatible notification carries only the PID as a string.
            DistributedNotificationCenter.default().postNotificationName(
                Self.reopen, object: String(other.processIdentifier), userInfo: nil, deliverImmediately: true)
            return false
        }
        // flock is released by the kernel on exit, including crashes. Never unlink a live lock.
        let path = directory.appendingPathComponent("instance.lock").path
        let fd = Darwin.open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            Darwin.close(fd)
            if error == EWOULDBLOCK { return false }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        descriptor = fd
        DistributedNotificationCenter.default().addObserver(
            delegate, selector: #selector(AppDelegate.reopenSettings(_:)), name: Self.reopen,
            object: String(getpid()), suspensionBehavior: .deliverImmediately)
        return true
    }
}
