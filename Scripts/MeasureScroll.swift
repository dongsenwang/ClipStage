// Compile alongside ScrollMatch.swift with -O. Exercises identical, noisy and moving viewports.
import Foundation

@main struct MeasureScroll {
    static func main() {
        let h = 2160
        let w = 64
        var random: UInt64 = 33
        let page: [UInt8] = (0..<(w * h * 2)).map { _ in
            random = random &* 6_364_136_223_846_793_005 &+ 1
            return UInt8(truncatingIfNeeded: random >> 32)
        }
        let before = Array(page.prefix(w * h))
        for delta in [0, 125, 714, 1250] {
            let after = Array(page[(delta * w)..<(delta * w + w * h)])
            var values: [Double] = []
            for _ in 0..<15 {
                let start = DispatchTime.now().uptimeNanoseconds
                let result = ScrollMatch.estimate(before, after, width: w)
                values.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                precondition(result == (delta == 0 ? .unchanged : .advance(delta)))
            }
            print(delta, values.sorted()[7], "ms")
        }
    }
}
