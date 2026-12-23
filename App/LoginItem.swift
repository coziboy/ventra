import Observation
import ServiceManagement

/// "Start at login": registers the app itself as a macOS login item (no admin
/// prompt). macOS owns the setting, and the user can also change it in System
/// Settings, so it is read back from there and never stored by Ventra.
@MainActor
@Observable
final class LoginItem {
  private(set) var status = SMAppService.mainApp.status
  private(set) var error: String?

  /// On also while macOS waits for the user's approval: the app is registered.
  var isOn: Bool { status == .enabled || status == .requiresApproval }
  var needsApproval: Bool { status == .requiresApproval }

  func refresh() { status = SMAppService.mainApp.status }

  func set(_ on: Bool) {
    error = nil
    do {
      if on {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      self.error = error.localizedDescription
    }
    refresh()
    // Registering an item the user turned off in System Settings throws, but
    // the approval hint already says what to do.
    if needsApproval { error = nil }
  }

  func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
