// Address this checkout's live application by executable path, never by a generic process name.
import AppKit

let root = FileManager.default.currentDirectoryPath + "/build/"
let installed = "/Applications/ClipStage.app/Contents/MacOS/ClipStage"
let expected = FileManager.default.fileExists(atPath: "/Applications/ClipStage.app")
    ? installed : root + "Preview/ClipStage.app/Contents/MacOS/ClipStage"
let operation = CommandLine.arguments.last
let ids = ["app.clipstage.mac", "app.clipstage.store"]
func instances() -> [NSRunningApplication] {
    ids.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        .filter { !$0.isTerminated && $0.executableURL?.lastPathComponent == "ClipStage" }
}
func waitFor(_ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(10)
    repeat {
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        if condition() { return true }
    } while Date() < deadline
    return false
}

if operation == "quit" {
    let running = instances()
    guard running.allSatisfy({ $0.executableURL?.path.hasPrefix(root) == true || $0.executableURL?.path == installed }) else {
        print("ClipStage is open outside this checkout. No applications were closed.")
        exit(1)
    }
    for app in running where !app.isTerminated {
        guard app.terminate() else { exit(1) }
    }
    guard waitFor({ instances().isEmpty }) else {
        print("The previous session did not quit normally. Update stopped.")
        exit(1)
    }
} else if operation == "verify" {
    guard waitFor({
        let active = instances()
        return active.count == 1 && active[0].isFinishedLaunching && active[0].executableURL?.path == expected
    }) else { exit(1) }
    print("Verified one ClipStage process at \(expected)")
} else { exit(2) }
