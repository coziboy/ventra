import Foundation

/// The root helper's whole XPC surface: set one fan's target, or hand it back
/// to the firmware. There is deliberately no generic "write key" call.
@objc public protocol VentraHelperProtocol {
  /// Puts `fan` in manual mode at `rpm`, clamped by the helper to the fan's
  /// min…max. Replies with nil on success, or an error message.
  func setTarget(fan: Int, rpm: Double, reply: @escaping @Sendable (String?) -> Void)

  /// Returns `fan` to auto. Replies with nil on success, or an error message.
  func setAuto(fan: Int, reply: @escaping @Sendable (String?) -> Void)

  /// The helper's version, so the app can tell when the installed helper is stale.
  func version(reply: @escaping @Sendable (String) -> Void)
}

public enum VentraHelper {
  /// Must match the `MachServices` key in the LaunchDaemon plist, the
  /// `NSXPCListener` name in the helper and the app's connection name.
  public static let machServiceName = "dev.andreas.ventra.helper"
  public static let label = machServiceName
  public static let version = "1"
  public static let installedBinaryPath = "/Library/PrivilegedHelperTools/\(machServiceName)"
  public static let installedPlistPath = "/Library/LaunchDaemons/\(machServiceName).plist"

  public static func interface() -> NSXPCInterface {
    NSXPCInterface(with: VentraHelperProtocol.self)
  }
}
