// Register Carbon shortcuts even if the settings window has never been created.
import AppKit
import Carbon
import ClipStageKit

@MainActor package final class Shortcuts {
    let defaults: UserDefaults
    package var execute: (Int) -> Void = { _ in }
    enum Issue: String {
        case duplicate = "已分配给其他 ClipStage 操作"
        case unavailable = "系统或其他应用可能已占用"
    }
    private(set) var issues = [Int: Issue]()
    package var conflicts: Set<Int> { Set(issues.keys) }
    var didBind: () -> Void = {}
    func issue(_ i: Int, key: UInt32, mods: UInt32, available: () -> Bool) -> Issue? {
        if (0..<4).contains(where: { $0 != i && binding($0) == (key, mods) }) { return .duplicate }
        return available() ? nil : .unavailable
    }
    package init(_ defaults: UserDefaults) { self.defaults = defaults }
    func binding(_ i: Int) -> (UInt32, UInt32) {
        let key = defaults.object(forKey: "key\(i)") as? Int ?? [9, 1, 13, 4][i]
        let mods = defaults.object(forKey: "mods\(i)") as? Int ?? (cmdKey | optionKey)
        return (UInt32(key), UInt32(mods))
    }
    package func bind() {
        let center = HotKeyCenter.shared
        center.unregisterAll()
        issues.removeAll()
        let count = defaults.bool(forKey: "historyKeysOnly") ? 1 : 4
        for i in 0..<count {
            let (key, mods) = binding(i)
            if (0..<i).contains(where: { binding($0) == (key, mods) }) {
                issues[i] = .duplicate
            } else if center.register(keyCode: key, modifiers: mods, handler: { [weak self] in self?.execute(i) }) == 0 {
                issues[i] = .unavailable
            }
        }
        didBind()
    }
}
