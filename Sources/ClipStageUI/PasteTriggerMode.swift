import Foundation

enum PasteTriggerMode: String, CaseIterable {
  case confirm, doubleClick, auto

  static let key = "pasteTriggerMode"
  static let legacyKey = "singleClickPaste"

  static func read(_ defaults: UserDefaults) -> Self {
    if let value = defaults.string(forKey: key), let mode = Self(rawValue: value) { return mode }
    return defaults.bool(forKey: legacyKey) ? .auto : .confirm
  }

  var title: String {
    switch self {
    case .confirm: return "确认按钮"
    case .doubleClick: return "双击直达"
    case .auto: return "一键自动"
    }
  }
}
