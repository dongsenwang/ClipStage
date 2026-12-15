// Pixel-exact reconstruction of an artificial page, including a fixed bar on each end.
import AppKit
import ClipStageCore
import ClipStageKit

func checkScroll() async throws {
  let w = 256
  let h = 300
  func page(_ start: Int, _ height: Int, _ fixed: Bool = false) -> CGImage? {
    var bytes = [UInt8]()
    for y in 0..<height {
      let row = fixed && y < 26 ? y : fixed && y >= height - 24 ? 900 + y - height : y + start
      for x in 0..<w {
        let z = UInt8(truncatingIfNeeded: row * 71 + x / 9 * 73 + row * (x / 17) * 37)
        bytes += [z, z, z, 255]
      }
    }
    guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
    return CGImage(
      width: w, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
      provider: provider,
      decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }
  for fixed in [false, true] {
    guard let first = page(0, h, fixed) else { throw CocoaError(.fileReadUnknown) }
    let stitch = try LongCapture(first)
    check(try await stitch.append(first) == .unchanged, "静止画面不重复")
    for (start, delta) in [(79, 79), (199, 120), (216, 17), (347, 131)] {
      guard let frame = page(start, h, fixed) else { throw CocoaError(.fileReadUnknown) }
      check(try await stitch.append(frame) == .advance(delta), "滚动增量 \(delta) px")
    }
    let output = try await stitch.finish()
    let reference = page(0, h + 347, fixed)
    check(
      output.height == h + 347
        && output.dataProvider?.data as Data? == reference?.dataProvider?.data as Data?,
      fixed ? "固定首尾栏逐像素一致" : "长图逐像素一致")
    if let wrong = page(0, h + 1) {
      check(try await stitch.append(wrong) == .uncertain, "尺寸变化停止拼接")
    }
  }
  var random: UInt64 = 7
  let data: [UInt8] = (0..<(w * 1100)).map { _ in
    random = random &* 6_364_136_223_846_793_005 &+ 1
    return UInt8(truncatingIfNeeded: random >> 32)
  }
  func viewport(_ start: Int, _ top: Int, _ bottom: Int, _ height: Int = 400) throws -> CGImage {
    var pixels = [UInt8]()
    for y in 0..<height {
      let i = (y < top ? y : (y >= height - bottom ? 1100 + y - height : start + y)) * w
      for c in data[i..<i + w] { pixels += [c, c, c, 255] }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
      let frame = CGImage(
        width: w, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw CocoaError(.fileReadUnknown) }
    return frame
  }
  for (top, bottom, delta) in [(113, 55, 90), (0, 0, 290), (145, 0, 68), (0, 140, 114)] {
    let stitch = try LongCapture(viewport(0, top, bottom))
    for index in 1...2 {
      check(
        try await stitch.append(viewport(delta * index, top, bottom)) == .advance(delta),
        "固定栏 \(top)/\(bottom) 位移 \(delta)")
    }
    let result = try await stitch.finish()
    let reference = try viewport(0, top, bottom, 400 + 2 * delta)
    check(
      result.dataProvider?.data as Data? == reference.dataProvider?.data as Data?, "固定栏或快速滚动逐像素重建")
  }
  let recover = try LongCapture(viewport(0, 0, 0))
  check(try await recover.append(viewport(410, 0, 0)) == .uncertain, "无重叠时拒绝拼接")
  check(try await recover.append(viewport(120, 0, 0)) == .advance(120), "回滚后从已确认位置继续")
  let blank = [UInt8](repeating: 255, count: 64 * 300)
  check(ScrollMatch.estimate(blank, blank.map { _ in 220 }, width: 64) == .uncertain, "无纹理场景不猜测位移")
}
