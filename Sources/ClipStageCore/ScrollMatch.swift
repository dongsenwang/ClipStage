// Match horizontal scan lines without any platform-specific screen or image types.
import Foundation

package enum ScrollMatch {
  package enum Result: Equatable { case unchanged, advance(Int), uncertain, limit }
  // Locate the moving viewport. Ignore the scrollbar and isolated noise at the edges.
  // Keep the cut inside this same interval so tall toolbars appear only once.
  package static func movingRows(_ old: [UInt8], _ new: [UInt8], width: Int) -> Range<Int> {
    guard width >= 16, old.count == new.count else { return 0..<0 }
    let h = old.count / width
    func changed(_ y: Int) -> Bool {
      var n = 0
      for x in 2..<(width - 2) {
        let i = y * width + x
        if abs(Int(old[i]) - Int(new[i])) > 6 {
          n += 1
          if n >= max(2, width / 24) { return true }
        }
      }
      return false
    }
    var top = 0
    var bottom = h
    while top < bottom && !changed(top) { top += 1 }
    while bottom > top && !changed(bottom - 1) { bottom -= 1 }
    return top..<bottom
  }

  package static func estimate(_ old: [UInt8], _ new: [UInt8], width: Int) -> Result {
    guard width >= 16, old.count == new.count, old.count % width == 0 else { return .uncertain }
    let h = old.count / width
    guard h >= 64 else { return .uncertain }
    if old.withUnsafeBytes({ a in
      new.withUnsafeBytes { b in
        memcmp(a.baseAddress!, b.baseAddress!, old.count) == 0
      }
    }) {
      return .unchanged
    }
    let rows = movingRows(old, new, width: width)
    if rows.isEmpty { return .unchanged }
    let overlap = max(32, rows.count / 5)
    let maxShift = rows.count - overlap
    guard maxShift > 0 else { return .uncertain }
    if let exact = exactOffset(old, new, width, rows, maxShift) { return exact }
    // Translucent title bars, rounded corners and scroll indicators can change
    // even though they are fixed. Exclude those margins for the noisy pass.
    let interior = rows.clamped(to: (h / 10)..<(h - h / 10))
    guard interior.count >= 32 else { return .uncertain }
    let step = max(1, interior.count / 140)
    var best = Double.infinity
    var runner = Double.infinity
    var shift = 0
    for offset in 0...min(maxShift, interior.count - max(32, interior.count / 5)) {
      var sum = 0
      var count = 0
      var features = 0
      let begin = interior.lowerBound
      let end = interior.upperBound - offset
      for y in stride(from: begin, to: end, by: step) {
        let a = (y + offset) * width
        let b = y * width
        var error = 0
        var variation = 0
        for x in stride(from: 2, to: width - 2, by: 2) {
          error += min(32, abs(Int(old[a + x]) - Int(new[b + x])))
          variation += abs(Int(old[a + x]) - Int(old[a + x - 1]))
        }
        if variation > 24 { features += 1 }
        sum += error
        count += 1
      }
      guard count > 0, features >= max(3, count / 14) else { continue }
      let score = Double(sum) / Double(count * (width / 2 - 2))
      if score < best {
        runner = best
        best = score
        shift = offset
      } else if score < runner {
        runner = score
      }
    }
    if shift == 0 && best < 0.45 { return .unchanged }
    guard shift > 0, best < 2.2, runner > best * 1.16 + 0.06 else { return .uncertain }
    return .advance(shift)
  }

  // Fast path: a distinctive scan line locates candidate shifts. Verify the *entire*
  // common body, not just the hash, before skipping the more tolerant comparison.
  private static func exactOffset(
    _ old: [UInt8], _ new: [UInt8], _ width: Int, _ rows: Range<Int>, _ maxShift: Int
  ) -> Result? {
    old.withUnsafeBytes { a in
      new.withUnsafeBytes { b in
        guard let lhs = a.baseAddress, let rhs = b.baseAddress else { return nil }
        let top = rows.lowerBound
        let bottom = rows.upperBound
        var row = top
        while row < bottom - maxShift {
          let i = row * width
          if (1..<width).contains(where: { abs(Int(new[i + $0]) - Int(new[i])) > 20 }) { break }
          row += 1
        }
        guard row < bottom - maxShift else { return nil }
        let ref = rhs.advanced(by: row * width)
        var found: Int?
        for d in 0...maxShift where memcmp(lhs.advanced(by: (row + d) * width), ref, width) == 0 {
          if found != nil { return nil }
          found = d
        }
        guard let d = found, d > 0,
          memcmp(
            lhs.advanced(by: (top + d) * width), rhs.advanced(by: top * width),
            (bottom - top - d) * width) == 0
        else { return nil }
        return .advance(d)
      }
    }
  }
}
