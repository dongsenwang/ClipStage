import AppKit
import Vision

package enum CaptureLanguages {
  static let ocr = [
    "zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR", "fr-FR", "de-DE", "es-ES", "it-IT", "pt-BR",
  ]
  static let targets = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "it", "pt"]
  package static func recognition(_ defaults: UserDefaults) -> [String] {
    let value = defaults.string(forKey: "ocrLanguage") ?? ""
    return ocr.contains(value) ? [value] : ["zh-Hans", "en-US"]
  }
  static func target(_ defaults: UserDefaults, source: String) -> String {
    let value = defaults.string(forKey: "translationTarget") ?? ""
    return targets.contains(value) ? value : source.hasPrefix("zh") ? "en" : "zh-Hans"
  }
}

extension SettingsWindow {
  func choice(_ key: String, _ icon: String, _ label: String, choices: [(String, String)]) -> NSView
  {
    let control = NSPopUpButton(frame: .zero, pullsDown: false)
    control.identifier = .init(key)
    control.setAccessibilityIdentifier("settings." + key)
    control.setAccessibilityLabel(L(label))
    for (value, title) in choices {
      control.addItem(withTitle: title)
      control.lastItem?.representedObject = value
    }
    let selected =
      key == "pollInterval" ? String(intervalMilliseconds) : defaults.string(forKey: key) ?? ""
    control.selectItem(at: choices.firstIndex { $0.0 == selected } ?? 0)
    control.target = self
    control.action = #selector(selectChoice(_:))
    return settingLine(icon, label, control)
  }
  @objc private func selectChoice(_ sender: NSPopUpButton) {
    guard let key = sender.identifier?.rawValue,
      let value = sender.selectedItem?.representedObject as? String
    else { return }
    if key == "pollInterval", let ms = Double(value) {
      defaults.set(ms / 1000, forKey: key)
    } else {
      defaults.set(value, forKey: key)
    }
    changed()
  }
  private var intervalMilliseconds: Int {
    let seconds = defaults.double(forKey: "pollInterval")
    return seconds.isFinite && seconds > 0 ? Int(min(1, max(0.08, seconds)) * 1000) : 500
  }
  func intervalChoice() -> NSView {
    let times = Set([250, 500, 1000, intervalMilliseconds]).sorted()
    return choice(
      "pollInterval", "timer", "后台采集间隔", choices: times.map { (String($0), "\($0) ms") })
  }
  func languageChoices() -> [NSView] {
    let locale = Locale(identifier: Language.tag)
    func names(_ values: [String]) -> [(String, String)] {
      values.map { ($0, locale.localizedString(forIdentifier: $0) ?? $0) }
    }
    let supported =
      (try? VNRecognizeTextRequest().supportedRecognitionLanguages()) ?? CaptureLanguages.ocr
    let ocr = choice(
      "ocrLanguage", "text.viewfinder", "识别语言",
      choices: [("", L("简体中文与英文"))] + names(CaptureLanguages.ocr.filter { supported.contains($0) }))
    let translation = choice(
      "translationTarget", "character.bubble", "翻译为",
      choices: [("", L("自动中英互译"))] + names(CaptureLanguages.targets))
    if #available(macOS 26, *) {
    } else {
      translation.subviews.compactMap { $0 as? NSPopUpButton }.first?.isEnabled = false
    }
    let hint = caption("翻译需要 macOS 26 和已安装的语言包", 12)
    hint.textColor = Ink.muted
    return [ocr, translation, hint]
  }
}
