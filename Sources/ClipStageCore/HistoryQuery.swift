// Platform-independent query semantics shared by list and keyboard navigation.
import Foundation

package enum HistoryScope: Int, CaseIterable {
    case all, text, image, files, links
    package static func isLink(_ title: String) -> Bool {
        let lower = title.prefix(8).lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://")
    }
    package func matches(kind: String, title: String, text: String?, query: String) -> Bool {
        switch self {
        case .text: guard ["text", "rtf", "html"].contains(kind) else { return false }
        case .image: guard kind == "image" else { return false }
        case .files: guard kind == "files" else { return false }
        case .links: guard Self.isLink(title) else { return false }
        case .all: break
        }
        return query.isEmpty || (text ?? title).localizedCaseInsensitiveContains(query)
    }
}
