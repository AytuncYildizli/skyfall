import Foundation
import ServiceManagement

/// Skyfall as a login item. macOS holds the truth: the person can change it
/// in System Settings too.
public enum LoginItem {
    public enum Status: Sendable {
        case on, off
        /// Switched off in System Settings, which is where it goes back on.
        case needsApproval
    }

    public static var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    public static func set(_ on: Bool) throws {
        if on {
            guard status == .off else { return }
            try SMAppService.mainApp.register()
        } else {
            guard status != .off else { return }
            try SMAppService.mainApp.unregister()
        }
    }

    public static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
