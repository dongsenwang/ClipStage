import Foundation

package struct ScrollPace: Sendable {
  package enum Decision: Equatable { case proceed, uncertain, edge, stationary, limit }
  private let height: Double
  package private(set) var step: Double
  package private(set) var waitMS = 100
  package private(set) var consecutiveUnchanged = 0
  package private(set) var probeCount = 0
  package private(set) var hasAdvanced = false

  package init(height: Double) {
    self.height = max(1, height)
    step = min(self.height * 0.8, max(24, self.height * 0.27))
  }

  package mutating func observe(_ result: ScrollMatch.Result, sampleHeight: Int) -> Decision {
    probeCount += 1
    waitMS = 100
    if result != .unchanged { consecutiveUnchanged = 0 }
    switch result {
    case .advance(let delta):
      hasAdvanced = true
      let ratio = Double(delta) / Double(max(1, sampleHeight))
      let correction = min(1.5, max(0.5, 0.27 / max(0.01, ratio)))
      adjust(step * (0.65 + 0.35 * correction))
      return .proceed
    case .unchanged:
      consecutiveUnchanged += 1
      if !hasAdvanced { return consecutiveUnchanged >= 2 ? .stationary : .proceed }
      if consecutiveUnchanged == 2 { waitMS = 400 }
      return consecutiveUnchanged >= 3 ? .edge : .proceed
    case .uncertain:
      adjust(step * 0.65)
      waitMS = 180
      return .uncertain
    case .limit:
      return .limit
    }
  }

  private mutating func adjust(_ value: Double) {
    step = min(height * 0.8, max(24, value))
  }
}
