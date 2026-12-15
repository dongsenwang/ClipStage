import Foundation

package struct PreferenceDomain {
    private let defaults: UserDefaults
    private let name: String

    package init(_ defaults: UserDefaults, name: String) {
        self.defaults = defaults
        self.name = name
    }

    package func reset() {
        defaults.removePersistentDomain(forName: name)
    }
}
