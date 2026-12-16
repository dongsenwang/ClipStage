import Foundation

package struct ColorValue: Equatable {
    package let red, green, blue: Int
    package let alpha: Double

    package static func parse(_ input: String) -> Self? {
        guard input.utf8.prefix(129).count <= 128 else { return nil }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("#") {
            let hex = value.dropFirst()
            guard [3, 6, 8].contains(hex.count), hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
            let expanded = hex.count == 3 ? hex.map { String(repeating: String($0), count: 2) }.joined() : String(hex)
            guard let n = UInt32(expanded, radix: 16) else { return nil }
            let rgb = expanded.count == 8 ? n >> 8 : n
            return Self(red: Int(rgb >> 16), green: Int(rgb >> 8 & 255), blue: Int(rgb & 255),
                        alpha: expanded.count == 8 ? Double(n & 255) / 255 : 1)
        }
        let rgba = value.hasPrefix("rgba(")
        guard (rgba || value.hasPrefix("rgb(")), value.last == ")" else { return nil }
        let parts = value.dropFirst(rgba ? 5 : 4).dropLast().split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == (rgba ? 4 : 3) else { return nil }
        let channels = parts.prefix(3).compactMap { part -> Int? in
            guard part.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(part), n <= 255 else { return nil }
            return n
        }
        guard channels.count == 3 else { return nil }
        var alpha = 1.0
        if rgba {
            guard parts[3].utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
                  let n = Double(parts[3]), (0...1).contains(n) else { return nil }
            alpha = n
        }
        return Self(red: channels[0], green: channels[1], blue: channels[2], alpha: alpha)
    }
}

package enum LinkTitle {
    package static func short(_ input: String) -> String? {
        guard input.utf8.prefix(8193).count <= 8192, HistoryScope.isLink(input),
              !input.contains(where: { $0.isWhitespace }), let url = URL(string: input),
              let host = url.host, !host.isEmpty else { return nil }
        guard let last = url.path(percentEncoded: true).split(separator: "/").last else { return host }
        let segment = String(last).removingPercentEncoding ?? String(last)
        guard ![".", ".."].contains(segment),
              segment.rangeOfCharacter(from: .controlCharacters) == nil else { return host }
        return host + " / " + segment
    }
}
