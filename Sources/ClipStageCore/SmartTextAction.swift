import Foundation

package enum SmartTextAction: CaseIterable {
    case formatJSON
    case trim
    case uppercase
    case lowercase

    package enum Failure: Error {
        case invalidJSONContainer
        case formattedJSONTooLarge
    }

    package func apply(to text: String) throws -> String {
        switch self {
        case .formatJSON: return try Self.indentJSON(text)
        case .trim: return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .uppercase: return text.uppercased()
        case .lowercase: return text.lowercased()
        }
    }

    // Foundation can reject a valid literal such as 1e500 when converting it to
    // NSNumber. Retry with complete JSON numbers replaced only in the validation
    // buffer. Keep delimiters, whitespace and quoted strings for syntax checking.
    private static func validate(_ input: [UInt8]) throws {
        func valid(_ bytes: [UInt8]) -> Bool {
            guard let object = try? JSONSerialization.jsonObject(with: Data(bytes)) else { return false }
            return JSONSerialization.isValidJSONObject(object)
        }
        if valid(input) { return }
        var copy = input
        var index = 0
        var replaced = false
        while index < input.count {
            let byte = input[index]
            index += 1
            if byte == 34 {
                while index < input.count {
                    let next = input[index]
                    index += 1
                    if next == 34 { break }
                    if next == 92 { index += 1 }
                }
            } else if byte == 45 || (48...57).contains(byte) {
                let start = index - 1
                number: while index < input.count {
                    switch input[index] {
                    case 43, 45, 46, 48...57, 69, 101: index += 1
                    default: break number
                    }
                }
                // Even the shortest overflowing exponent (1e309) takes five bytes.
                guard index - start >= 5 else { continue }
                let literal = String(decoding: input[start..<index], as: UTF8.self)
                guard literal.wholeMatch(of: #/-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?/#) != nil
                else { throw Failure.invalidJSONContainer }
                copy[start] = 48
                for i in (start + 1)..<index { copy[i] = 32 }
                replaced = true
            }
        }
        guard replaced, valid(copy) else { throw Failure.invalidJSONContainer }
    }

    // Measure before allocating. Small nested arrays can grow hundreds of times
    // larger on the main thread, even on the copy-only path with no store guard.
    private static func indentJSON(_ text: String) throws -> String {
        let input = Array(text.utf8)
        try validate(input)
        var size = 0
        try visitJSON(input) { _, indent in
            size += 1 + (indent.map { $0 + 1 } ?? 0)
            guard size <= 50 * 1_048_576 else { throw Failure.formattedJSONTooLarge }
        }
        var output = [UInt8]()
        output.reserveCapacity(size)
        try visitJSON(input) { byte, indent in
            if let indent {
                output.append(10)
                output.append(contentsOf: repeatElement(32, count: indent))
            }
            output.append(byte)
        }
        return String(decoding: output, as: UTF8.self)
    }

    // Only change inter-token whitespace. Re-serialization can round large numbers
    // and discard repeated keys or the original spelling of escapes.
    private static func visitJSON(_ input: [UInt8], emit: (UInt8, Int?) throws -> Void) throws {
        var depth = 0
        var previous: UInt8?
        var inString = false
        var escaped = false
        for byte in input {
            if inString {
                try emit(byte, nil)
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { inString = false; previous = byte }
                continue
            }
            var indent: Int?
            switch byte {
            case 9, 10, 13, 32: continue
            case 125, 93: // } ]
                guard previous != 44, depth > 0 else { throw Failure.invalidJSONContainer }
                depth -= 1
                if previous != (byte == 125 ? 123 : 91) { indent = depth * 2 }
            default:
                if previous == 123 || previous == 91 || previous == 44 { indent = depth * 2 }
            }
            try emit(byte, indent)
            switch byte {
            case 123, 91: depth += 1
            case 58: try emit(32, nil)
            case 34: inString = true
            default: break
            }
            previous = byte
        }
    }
}
