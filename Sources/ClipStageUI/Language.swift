// Apply a per-app choice without changing AppleLanguages or the contents of copied data.
import AppKit

@MainActor package enum Language {
    package static let choices = ["system", "zh-Hans", "en"]
    static let key = "interfaceLanguage"
    static let changed = Notification.Name("ClipStage.languageChanged")
    static var bundle = Bundle.main
    static var selection = "system"
    static var tag = ""
    static let relative = RelativeDateTimeFormatter()
    static func resolve(_ value: String, preferred: [String]) -> String {
        if choices.dropFirst().contains(value) { return value }
        for raw in preferred {
            switch Locale(identifier: raw).language.languageCode?.identifier {
            case "zh": return "zh-Hans"
            case "en": return "en"
            default: continue
            }
        }
        return "en"
    }
    @discardableResult package static func load(_ defaults: UserDefaults) -> Bool {
        let value = defaults.string(forKey: key) ?? "system"
        let next = resolve(value, preferred: Locale.preferredLanguages)
        let difference = tag != next || value != selection
        selection = choices.contains(value) ? value : "system"
        guard difference else { return false }
        tag = next
        relative.locale = Locale(identifier: tag)
        let folder = Bundle.main.url(forResource: tag, withExtension: "lproj")
        bundle = folder.flatMap(Bundle.init(url:)) ?? Bundle.main
        NotificationCenter.default.post(name: changed, object: nil)
        return true
    }
}

@MainActor package func L(_ key: String) -> String {
    Language.bundle.localizedString(forKey: key, value: key, table: nil)
}
