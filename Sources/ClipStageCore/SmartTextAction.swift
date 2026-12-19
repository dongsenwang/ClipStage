import Foundation

package enum SmartTextAction: CaseIterable {
    case formatJSON
    case trim
    case uppercase
    case lowercase

    package enum Failure: Error {
        case invalidJSONContainer
    }

    package func apply(to text: String) throws -> String {
        switch self {
        case .formatJSON:
            guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
                  JSONSerialization.isValidJSONObject(object) else {
                throw Failure.invalidJSONContainer
            }
            return try Self.indentJSON(text)
        case .trim: return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .uppercase: return text.uppercased()
        case .lowercase: return text.lowercased()
        }
    }

    // Only change inter-token whitespace. Re-serialization can round large numbers
    // and discard repeated keys or the original spelling of escapes.
    private static func indentJSON(_ text: String) throws -> String {
        let input = Array(text.utf8)
        var output = [UInt8]()
        output.reserveCapacity(input.count)
        var depth = 0
        var previous: UInt8?
        var inString = false
        var escaped = false
        func newline() {
            output.append(10)
            output.append(contentsOf: repeatElement(32, count: depth * 2))
        }
        for byte in input {
            if inString {
                output.append(byte)
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { inString = false; previous = byte }
                continue
            }
            if [UInt8(9), 10, 13, 32].contains(byte) { continue }
            switch byte {
            case 125, 93: // } ]
                guard previous != 44 else { throw Failure.invalidJSONContainer }
                depth -= 1
                if previous != (byte == 125 ? 123 : 91) { newline() }
            default:
                if previous == 123 || previous == 91 || previous == 44 { newline() }
            }
            output.append(byte)
            switch byte {
            case 123, 91: depth += 1
            case 58: output.append(32)
            case 34: inString = true
            default: break
            }
            previous = byte
        }
        return String(decoding: output, as: UTF8.self)
    }

}
