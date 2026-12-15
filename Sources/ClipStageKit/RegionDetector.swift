// Detect sustained separators around the pointer in a bounded, window-only bitmap.
// No text recognition, AX access, disk cache or background sampling.
import CoreGraphics
import Foundation

package struct RegionDetector: Sendable {
  let width: Int, height: Int
  let gray: [UInt8]
  package init?(_ image: CGImage) {
    // Preserve one-pixel separators on Retina displays. Bound a single cached map to 16 MiB.
    let scale = min(1, 4096 / CGFloat(max(image.width, image.height)))
    let w = Int(CGFloat(image.width) * scale)
    let h = Int(CGFloat(image.height) * scale)
    guard w >= 40, h >= 40,
      let buffer = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0), let ptr = buffer.data
    else { return nil }
    buffer.interpolationQuality = .medium
    buffer.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    width = w
    height = h
    gray = Array(UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: UInt8.self), count: w * h))
  }
  package func region(at point: CGPoint, in frame: CGRect) -> CGRect {
    guard frame.contains(point) else { return .zero }
    let sx = frame.width / CGFloat(width)
    let sy = frame.height / CGFloat(height)
    let x = min(width - 1, Int((point.x - frame.minX) / sx))
    let y = min(height - 1, Int((frame.maxY - point.y) / sy))
    func boundary(_ direction: Int, vertical: Bool) -> Int {
      let start = vertical ? x : y
      let center = vertical ? y : x
      let limit = vertical ? width : height
      let span = vertical ? height : width
      let pixelsPerPoint = 1 / (vertical ? sy : sx)
      let radius = min(96, max(18, Int(24 * pixelsPerPoint)))
      let stride = vertical ? 1 : width
      let other = vertical ? width : 1
      var line = direction < 0 ? start : start + 1
      // At a corner almost all evidence lies on one side of the cursor.
      // Require a sustained edge of one polarity, not a change in a single glyph.
      func contrast(_ v: Int) -> Int {
        let i = line * stride + v * other
        return Int(gray[i]) - Int(gray[i - stride])
      }
      while line > 0 && line < limit {
        // Text behind a panel can interrupt a real edge at the exact pointer row.
        // Probe both half-lines separately, then check dense support for plausible edges.
        for side in [-1, 1] {
          let length = min(radius, side < 0 ? center + 1 : span - center)
          if length < radius * 3 / 4 { continue }
          var vote = 0
          for k in 0..<7 {
            let diff = contrast(center + side * (k * length / 7))
            if diff >= 6 { vote += 1 } else if diff <= -6 { vote -= 1 }
          }
          guard abs(vote) >= 4 else { continue }
          let sign = vote < 0 ? -1 : 1
          var hits = 0
          for step in 0..<length {
            if contrast(center + step * side) * sign >= 6 { hits += 1 }
          }
          if hits * 10 >= 7 * length { return line }
        }
        line += direction
      }
      return direction < 0 ? 0 : limit
    }
    let l = boundary(-1, vertical: true)
    let r = boundary(1, vertical: true)
    let t = boundary(-1, vertical: false)
    let b = boundary(1, vertical: false)
    let rect = CGRect(
      x: frame.minX + CGFloat(l) * sx, y: frame.maxY - CGFloat(b) * sy,
      width: CGFloat(r - l) * sx, height: CGFloat(b - t) * sy
    ).intersection(frame)
    guard rect.width >= 36, rect.height >= 24,
      rect.width < frame.width * 0.96 || rect.height < frame.height * 0.96
    else { return frame }
    return rect
  }
}
