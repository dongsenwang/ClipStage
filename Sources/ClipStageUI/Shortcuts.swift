// Register Carbon shortcuts even if the settings window has never been created.
import AppKit
import Carbon
import ClipStageKit

@MainActor package final class Shortcuts {
    let defaults: UserDefaults
    package var execute: (Int) -> Void = { _ in }
    package private(set) var conflicts = Set<Int>()
    package init(_ defaults: UserDefaults) { self.defaults = defaults }
    func binding(_ i: Int) -> (UInt32, UInt32) {
        let key = defaults.object(forKey: "key\(i)") as? Int ?? [9, 1, 13, 4][i]
        let mods = defaults.object(forKey: "mods\(i)") as? Int ?? (cmdKey | optionKey)
        return (UInt32(key), UInt32(mods))
    }
    package func bind() {
        let center = HotKeyCenter.shared
        center.unregisterAll()
        conflicts.removeAll()
        let count = defaults.bool(forKey: "historyKeysOnly") ? 1 : 4
        for i in 0..<count {
            let (key, mods) = binding(i)
            if center.register(keyCode: key, modifiers: mods, handler: { [weak self] in self?.execute(i) }) == 0 {
                conflicts.insert(i)
            }
        }
    }
}
