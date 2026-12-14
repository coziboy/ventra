import Foundation

/// A four-character SMC code (a key such as `F0Ac`, or a type such as `flt `),
/// stored big-endian the way the SMC expects it.
public struct FourCC: Hashable, Sendable, CustomStringConvertible {
  public let rawValue: UInt32

  public init(rawValue: UInt32) { self.rawValue = rawValue }

  public init(_ string: String) {
    precondition(string.utf8.count == 4, "FourCC needs exactly 4 ASCII characters: \(string)")
    self.rawValue = string.utf8.reduce(0) { $0 << 8 | UInt32($1) }
  }

  public var description: String {
    let bytes = (0..<4).map { UInt8(truncatingIfNeeded: rawValue >> (24 - $0 * 8)) }
    return String(decoding: bytes, as: UTF8.self)
  }
}

public enum SMCValueError: Error, Equatable, CustomStringConvertible {
  case unsupportedType(String)
  case sizeMismatch(type: String, expected: Int, got: Int)

  public var description: String {
    switch self {
    case .unsupportedType(let t): "unsupported SMC type '\(t)'"
    case .sizeMismatch(let t, let e, let g): "SMC type '\(t)' needs \(e) bytes, got \(g)"
    }
  }
}

/// A raw SMC value: the type the SMC reports for the key plus its bytes.
/// Decoding and encoding always follow the reported type, never a guess.
public struct SMCValue: Equatable, Sendable {
  public let type: FourCC
  public let bytes: [UInt8]

  public init(type: FourCC, bytes: [UInt8]) {
    self.type = type
    self.bytes = bytes
  }

  public static let flt = FourCC("flt ")
  public static let fpe2 = FourCC("fpe2")
  public static let ui8 = FourCC("ui8 ")
  public static let ui16 = FourCC("ui16")
  public static let ui32 = FourCC("ui32")

  /// The value as a number.
  /// - `flt`: IEEE-754 float, little-endian (Apple Silicon).
  /// - `fpe2`: unsigned fixed point, 14.2 bits, big-endian (Intel fans).
  /// - `ui8`/`ui16`/`ui32`: unsigned integers, big-endian.
  public func doubleValue() throws -> Double {
    switch type {
    case Self.flt:
      try requireSize(4)
      let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
      return Double(Float(bitPattern: bits))
    case Self.fpe2:
      try requireSize(2)
      return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
    case Self.ui8:
      try requireSize(1)
      return Double(bytes[0])
    case Self.ui16:
      try requireSize(2)
      return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
    case Self.ui32:
      try requireSize(4)
      return Double(bytes[0..<4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
    default:
      throw SMCValueError.unsupportedType(type.description)
    }
  }

  /// Encodes `value` for a key of the given type (the inverse of `doubleValue`).
  /// Integer types round and clamp to their range.
  public static func encode(_ value: Double, as type: FourCC) throws -> SMCValue {
    func uint(_ max: Double) -> UInt64 { UInt64(Swift.min(Swift.max(value.rounded(), 0), max)) }
    switch type {
    case flt:
      let bits = Float(value).bitPattern
      return SMCValue(type: type, bytes: (0..<4).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) })
    case fpe2:
      let raw = UInt16(Swift.min(Swift.max((value * 4).rounded(), 0), Double(UInt16.max)))
      return SMCValue(type: type, bytes: [UInt8(raw >> 8), UInt8(raw & 0xFF)])
    case ui8:
      return SMCValue(type: type, bytes: [UInt8(uint(255))])
    case ui16:
      let v = uint(65535)
      return SMCValue(type: type, bytes: [UInt8(v >> 8), UInt8(v & 0xFF)])
    case ui32:
      let v = uint(Double(UInt32.max))
      return SMCValue(type: type, bytes: (0..<4).map { UInt8(truncatingIfNeeded: v >> (24 - $0 * 8)) })
    default:
      throw SMCValueError.unsupportedType(type.description)
    }
  }

  private func requireSize(_ n: Int) throws {
    guard bytes.count >= n else {
      throw SMCValueError.sizeMismatch(type: type.description, expected: n, got: bytes.count)
    }
  }
}
