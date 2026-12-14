import Darwin

/// Macs Ventra has been checked on (read, manual control and temp curve).
/// Keep in step with the Compatibility table in README.md.
public enum TestedHardware {
  public static let models: Set<String> = [
    "Mac14,7",  // MacBook Pro 13" (2022), M2, macOS 27.2.1
  ]

  /// This Mac's model identifier, e.g. "Mac14,7" (`sysctl hw.model`).
  public static var currentModel: String? {
    var size = 0
    guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
    return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }

  public static func isTested(_ model: String?) -> Bool {
    model.map(models.contains) ?? false
  }
}
