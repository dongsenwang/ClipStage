// Use the system login item manager for the signed application bundle.
import ServiceManagement

package enum LoginItem {
    package static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    package static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
    package static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
