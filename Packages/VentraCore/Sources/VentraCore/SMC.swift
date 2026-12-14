import Foundation
import IOKit

public enum SMCError: Error, Equatable, CustomStringConvertible {
  case serviceNotFound
  case openFailed(kern_return_t)
  case callFailed(key: String, kern_return_t)
  case smcResult(key: String, UInt8)
  case keyNotFound(String)
  case notPrivileged

  public var description: String {
    switch self {
    case .serviceNotFound: "AppleSMC service not found"
    case .openFailed(let kr): "could not open AppleSMC (0x\(String(UInt32(bitPattern: kr), radix: 16)))"
    case .callFailed(let key, let kr): "SMC call for \(key) failed (0x\(String(UInt32(bitPattern: kr), radix: 16)))"
    case .smcResult(let key, let r): "SMC rejected \(key) (result 0x\(String(r, radix: 16)))"
    case .keyNotFound(let key): "SMC key \(key) not found"
    case .notPrivileged: "writing SMC keys needs root"
    }
  }
}

/// The raw `SMCKeyData_t` struct the AppleSMC user client takes, as an
/// 80-byte buffer with explicit offsets, so no Swift layout guess is involved.
///
/// Offsets (C layout): key 0, vers 4, pLimitData 12, keyInfo.dataSize 28,
/// keyInfo.dataType 32, keyInfo.dataAttributes 36, result 40, status 41,
/// data8 (command) 42, data32 44, bytes[32] 48.
struct SMCKeyData {
  static let size = 80
  static let bytesOffset = 48
  static let maxBytes = 32

  var raw = [UInt8](repeating: 0, count: size)

  var key: UInt32 {
    get { load32(0) }
    set { store32(newValue, at: 0) }
  }
  var dataSize: UInt32 {
    get { load32(28) }
    set { store32(newValue, at: 28) }
  }
  var dataType: UInt32 {
    get { load32(32) }
    set { store32(newValue, at: 32) }
  }
  var result: UInt8 { raw[40] }
  var data32: UInt32 {
    get { load32(44) }
    set { store32(newValue, at: 44) }
  }
  var command: UInt8 {
    get { raw[42] }
    set { raw[42] = newValue }
  }
  var bytes: [UInt8] {
    get { Array(raw[Self.bytesOffset..<Self.bytesOffset + Self.maxBytes]) }
    set {
      for i in 0..<Self.maxBytes { raw[Self.bytesOffset + i] = i < newValue.count ? newValue[i] : 0 }
    }
  }

  // The struct's integer fields are native-endian (little-endian on arm64);
  // only the `bytes` payload carries big-endian or float data per key type.
  private func load32(_ offset: Int) -> UInt32 {
    UInt32(raw[offset]) | UInt32(raw[offset + 1]) << 8 | UInt32(raw[offset + 2]) << 16 | UInt32(raw[offset + 3]) << 24
  }
  private mutating func store32(_ v: UInt32, at offset: Int) {
    for i in 0..<4 { raw[offset + i] = UInt8(truncatingIfNeeded: v >> (i * 8)) }
  }
}

/// Size and type the SMC reports for a key.
public struct SMCKeyInfo: Equatable, Sendable {
  public let size: Int
  public let type: FourCC
}

/// Something that reads and writes SMC keys. `SMC` talks to hardware;
/// tests use a fake.
public protocol SMCKeyAccess: AnyObject, Sendable {
  func keyInfo(_ key: FourCC) throws -> SMCKeyInfo
  func read(_ key: FourCC) throws -> SMCValue
  func write(_ key: FourCC, _ value: SMCValue) throws
}

/// A connection to the AppleSMC user client. Thread-safe: every call holds a lock.
public final class SMC: SMCKeyAccess, @unchecked Sendable {
  private enum Command: UInt8 {
    case readBytes = 5
    case writeBytes = 6
    case readIndex = 8
    case readKeyInfo = 9
  }

  private static let kernelIndex: UInt32 = 2
  private static let resultKeyNotFound: UInt8 = 0x84

  private let lock = NSLock()
  private var connection: io_connect_t = 0
  private var infoCache: [FourCC: SMCKeyInfo] = [:]

  public init() throws {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
    guard service != 0 else { throw SMCError.serviceNotFound }
    defer { IOObjectRelease(service) }
    var conn: io_connect_t = 0
    let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
    guard kr == KERN_SUCCESS else { throw SMCError.openFailed(kr) }
    connection = conn
  }

  deinit {
    if connection != 0 { IOServiceClose(connection) }
  }

  public func keyInfo(_ key: FourCC) throws -> SMCKeyInfo {
    lock.lock()
    defer { lock.unlock() }
    return try keyInfoLocked(key)
  }

  public func read(_ key: FourCC) throws -> SMCValue {
    lock.lock()
    defer { lock.unlock() }
    let info = try keyInfoLocked(key)
    var input = SMCKeyData()
    input.key = key.rawValue
    input.dataSize = UInt32(info.size)
    input.command = Command.readBytes.rawValue
    let out = try call(input, key: key)
    return SMCValue(type: info.type, bytes: Array(out.bytes.prefix(info.size)))
  }

  public func write(_ key: FourCC, _ value: SMCValue) throws {
    lock.lock()
    defer { lock.unlock() }
    let info = try keyInfoLocked(key)
    var input = SMCKeyData()
    input.key = key.rawValue
    input.dataSize = UInt32(info.size)
    input.command = Command.writeBytes.rawValue
    var payload = value.bytes
    payload += [UInt8](repeating: 0, count: max(0, info.size - payload.count))
    input.bytes = Array(payload.prefix(info.size))
    _ = try call(input, key: key)
  }

  /// Every key the SMC exposes, in index order (`#KEY` holds the count).
  public func allKeys() throws -> [FourCC] {
    let count = Int(try read(FourCC("#KEY")).doubleValue())
    lock.lock()
    defer { lock.unlock() }
    return try (0..<count).map { index in
      var input = SMCKeyData()
      input.command = Command.readIndex.rawValue
      input.data32 = UInt32(index)
      return FourCC(rawValue: try call(input, key: FourCC("#KEY")).key)
    }
  }

  private func keyInfoLocked(_ key: FourCC) throws -> SMCKeyInfo {
    if let cached = infoCache[key] { return cached }
    var input = SMCKeyData()
    input.key = key.rawValue
    input.command = Command.readKeyInfo.rawValue
    let out = try call(input, key: key)
    let info = SMCKeyInfo(size: Int(out.dataSize), type: FourCC(rawValue: out.dataType))
    guard info.size > 0 else { throw SMCError.keyNotFound(key.description) }
    infoCache[key] = info
    return info
  }

  private func call(_ input: SMCKeyData, key: FourCC) throws -> SMCKeyData {
    var output = SMCKeyData()
    var outSize = SMCKeyData.size
    let kr = input.raw.withUnsafeBytes { inBuf in
      output.raw.withUnsafeMutableBytes { outBuf in
        IOConnectCallStructMethod(
          connection, Self.kernelIndex,
          inBuf.baseAddress, SMCKeyData.size,
          outBuf.baseAddress, &outSize)
      }
    }
    if kr == kIOReturnNotPrivileged { throw SMCError.notPrivileged }
    guard kr == KERN_SUCCESS else { throw SMCError.callFailed(key: key.description, kr) }
    if output.result == Self.resultKeyNotFound { throw SMCError.keyNotFound(key.description) }
    guard output.result == 0 else { throw SMCError.smcResult(key: key.description, output.result) }
    return output
  }
}
