import ServiceManagement

/// Registers TaskMenu as a login item. Settings talks to this instead of
/// `SMAppService` directly, so the `--testing-window` launch and unit tests
/// can drive the "Launch at login" switch without registering the build
/// they run as a real login item.
@MainActor
protocol LaunchAtLoginServicing: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openSystemSettingsLoginItems()
}

/// The real login item: `SMAppService.mainApp`.
@MainActor
final class SystemLaunchAtLoginService: LaunchAtLoginServicing {
    var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
