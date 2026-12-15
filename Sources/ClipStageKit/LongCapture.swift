import ClipStageCore
// Serialize stitching off the UI thread. Only keep the committed strips and last full viewport.
import CoreGraphics
import Foundation

package actor LongCapture {
  private let workingSpace: CGColorSpace
  private var previous: CGImage
  private var signature: [UInt8]
  private var strips: [CGImage] = []
  private var start = 0
  package private(set) var height: Int
  static let columns = 64
  static func lines(_ image: CGImage) throws -> [UInt8] {
    guard
      let c = CGContext(
        data: nil, width: columns, height: image.height, bitsPerComponent: 8, bytesPerRow: columns,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0), let data = c.data
    else { throw CocoaError(.fileReadUnknown) }
    c.interpolationQuality = .low
    c.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: image.height))
    return Array(
      UnsafeBufferPointer(
        start: data.assumingMemoryBound(to: UInt8.self), count: columns * image.height))
  }
  package init(_ image: CGImage) throws {
    workingSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name:CGColorSpace.sRGB)!
    previous = image
    signature = try Self.lines(image)
    height = image.height
  }
  package func append(_ next: CGImage) throws -> ScrollMatch.Result {
    let w = previous.width
    let h = previous.height
    guard next.width == w, next.height == h else { return .uncertain }
    let lines = try Self.lines(next)
    let result = ScrollMatch.estimate(signature, lines, width: Self.columns)
    guard case .advance(let delta) = result else { return result }
    guard height + delta <= 32000, (height + delta) * w <= 48_000_000, strips.count < 400 else {
      return .limit
    }
    // The cut is inside the shared middle, so a stationary header/footer is included only once.
    let body = ScrollMatch.movingRows(signature, lines, width: Self.columns)
    let end = max(start + 1, (body.lowerBound + body.upperBound + delta) / 2)
    guard end <= body.upperBound, end - delta >= body.lowerBound else { return .uncertain }
    guard let slice = previous.cropping(to: .init(x: 0, y: start, width: w, height: end - start)),
      let buffer = canvas(w, end - start)
    else { throw CocoaError(.fileWriteUnknown) }
    buffer.draw(slice, in: CGRect(x: 0, y: 0, width: w, height: end - start))
    guard let copy = buffer.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    strips.append(copy)
    start = end - delta
    previous = next
    signature = lines
    height += delta
    return result
  }
  private func canvas(_ w: Int, _ h: Int) -> CGContext? {
    CGContext(
      data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
      space: workingSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  }
  package func finish() throws -> CGImage {
    if strips.isEmpty { return previous }
    let w = previous.width
    guard let context = canvas(w, height),
      let last = previous.cropping(
        to: .init(x: 0, y: start, width: w, height: previous.height - start))
    else { throw CocoaError(.fileWriteUnknown) }
    var top = height
    for part in strips + [last] {
      top -= part.height
      context.draw(part, in: .init(x: 0, y: top, width: w, height: part.height))
    }
    guard top == 0, let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    return image
  }
}
