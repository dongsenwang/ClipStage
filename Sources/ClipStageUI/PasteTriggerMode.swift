import Foundation

enum PasteTriggerMode: String, CaseIterable {
  case confirm, doubleClick

  static let key = "pasteTriggerMode"
  static let legacyKey = "singleClickPaste"

  static func read(_ defaults: UserDefaults) -> Self {
    if let value = defaults.string(forKey: key) {
      if value == "auto" { return .doubleClick }
      if let mode = Self(rawValue: value) { return mode }
    }
    return defaults.bool(forKey: legacyKey) ? .doubleClick : .confirm
  }

  var title: String {
    switch self {
    case .confirm: return "确认按钮"
    case .doubleClick: return "双击直达"
    }
  }
}
