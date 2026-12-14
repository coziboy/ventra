import VentraCore
import Foundation

/// Installs the bundled helper as a LaunchDaemon with one admin prompt
/// (osascript "with administrator privileges").
enum HelperInstaller {
  static var isInstalled: Bool {
    FileManager.default.fileExists(atPath: VentraHelper.installedPlistPath)
      && FileManager.default.fileExists(atPath: VentraHelper.installedBinaryPath)
  }

  static func install() async throws {
    let bundle = Bundle.main
    let helper = bundle.bundleURL.appending(path: "Contents/Helpers/\(VentraHelper.machServiceName)").path
    guard let plist = bundle.path(forResource: VentraHelper.machServiceName, ofType: "plist") else {
      throw HelperError.remote("the app bundle has no helper plist")
    }
    guard FileManager.default.fileExists(atPath: helper) else {
      throw HelperError.remote("the app bundle has no helper binary")
    }
    let label = VentraHelper.label
    let binDest = VentraHelper.installedBinaryPath
    let plistDest = VentraHelper.installedPlistPath
    // bootout first so reinstalling works; launchd refuses a daemon unless
    // its plist is root:wheel 644 and its binary root:wheel 755.
    let script = [
      "/bin/launchctl bootout system/\(label) 2>/dev/null && /bin/sleep 1",
      "/bin/mkdir -p /Library/PrivilegedHelperTools",
      // rm before cp: overwriting a signed binary in place can get it killed at launch.
      "/bin/rm -f \(quote(binDest))",
      // -X: don't copy extended attributes, so a downloaded app's quarantine
      // flag does not follow the helper into /Library.
      "/bin/cp -X \(quote(helper)) \(quote(binDest))",
      "/usr/sbin/chown root:wheel \(quote(binDest))",
      "/bin/chmod 755 \(quote(binDest))",
      "/bin/cp -X \(quote(plist)) \(quote(plistDest))",
      "/usr/sbin/chown root:wheel \(quote(plistDest))",
      "/bin/chmod 644 \(quote(plistDest))",
      "/bin/launchctl bootstrap system \(quote(plistDest))",
    ]
    // The first step may fail (nothing loaded yet); every later one must succeed.
    let shell = script[0] + "; " + script.dropFirst().joined(separator: " && ")
    try await runAsAdmin(shell)
  }

  /// Single-quotes a path for /bin/sh.
  static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

  private static func runAsAdmin(_ shell: String) async throws {
    let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let source = "do shell script \"\(escaped)\" with administrator privileges"
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/osascript")
    process.arguments = ["-e", source]
    let stderr = Pipe()
    process.standardError = stderr
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
      process.terminationHandler = { p in
        let message = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if p.terminationStatus == 0 {
          c.resume()
        } else {
          c.resume(throwing: HelperError.remote(message.isEmpty ? "install failed" : message.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
      }
      do { try process.run() } catch { c.resume(throwing: error) }
    }
  }
}
