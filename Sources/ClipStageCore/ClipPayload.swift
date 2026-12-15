// Shared clipboard model. Platform adapters provide type identifiers and bytes in item order.
import Foundation

package struct ClipPayload: Sendable {
    package let kind: String
    package let text: String?
    package let assets: [(String, Data)]
    package init(kind: String, text: String?, assets: [(String, Data)]) {
        self.kind = kind
        self.text = text
        self.assets = assets
    }
    package var fingerprint: String {
        Fingerprint.digest(assets: assets)
    }
    package var title: String {
        let raw = String((text ?? kind).unicodeScalars.prefix(180))
        return raw.components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(
            in: .whitespacesAndNewlines)
    }
}
