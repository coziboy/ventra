import Foundation

/// A fan's mode as the SMC reports it.
public enum FanMode: Equatable, Sendable, CustomStringConvertible {
  /// 0: firmware picks the speed.
  case auto
  /// 1: holds the target we set.
  case manual
  /// 3 on Apple Silicon: thermalmonitord manages it ("system" mode). Behaves like auto.
  case system
  case other(Int)

  init(raw: Int) {
    switch raw {
    case 0: self = .auto
    case 1: self = .manual
    case 3: self = .system
    default: self = .other(raw)
    }
  }

  public var isManual: Bool { self == .manual }

  public var description: String {
    switch self {
    case .auto: "auto (0)"
    case .manual: "manual (1)"
    case .system: "system (3)"
    case .other(let raw): "unknown (\(raw))"
    }
  }
}

/// One fan's live readings.
public struct Fan: Equatable, Sendable, Identifiable {
  public let id: Int
  public var actualRPM: Double
  public var minRPM: Double
  public var maxRPM: Double
  public var targetRPM: Double
  public var mode: FanMode

  public init(id: Int, actualRPM: Double, minRPM: Double, maxRPM: Double, targetRPM: Double, mode: FanMode) {
    self.id = id
    self.actualRPM = actualRPM
    self.minRPM = minRPM
    self.maxRPM = maxRPM
    self.targetRPM = targetRPM
    self.mode = mode
  }

  /// `rpm` clamped to this fan's min…max.
  public func clamp(_ rpm: Double) -> Double { FanService.clamp(rpm, min: minRPM, max: maxRPM) }
}

public enum FanError: Error, Equatable, CustomStringConvertible {
  case noSuchFan(Int, count: Int)
  case modeRejected(fan: Int, detail: String)
  case invalidRPM(Double)

  public var description: String {
    switch self {
    case .noSuchFan(let f, let n): "no fan \(f) (this Mac has \(n))"
    case .modeRejected(let f, let d): "fan \(f) would not enter manual mode: \(d)"
    case .invalidRPM(let r): "\(r) is not a valid rpm"
    }
  }
}

/// What `setManual` did, for the CLI's gate report.
public struct ManualReport: Sendable, CustomStringConvertible {
  public var modeKey: String
  public var usedFtst: Bool
  public var modeAttempts: Int
  public var requestedRPM: Double
  public var writtenRPM: Double
  public var readBackMode: FanMode
  public var readBackTarget: Double

  public var description: String {
    """
    mode key \(modeKey), Ftst unlock \(usedFtst ? "used" : "not needed"), \
    \(modeAttempts) mode write(s); target \(Int(writtenRPM)) rpm\
    \(writtenRPM != requestedRPM ? " (clamped from \(Int(requestedRPM)))" : ""); \
    read back: mode \(readBackMode), target \(Int(readBackTarget)) rpm
    """
  }
}

/// Fan reads and writes on top of an SMC connection.
///
/// Write sequence (after exelban/stats and agoodkind/macos-smc-fan):
/// 1. Write the mode key (`F<n>md` if the SMC has it, else `F<n>Md`) = 1 and poll it
///    until it reads back as 1 (it lags by ~200 ms on an M2).
/// 2. If rejected or not 1, and `Ftst` exists: write `Ftst` = 1, wait, then retry
///    the mode write every 100 ms until it sticks or the deadline passes.
/// 3. Write `F<n>Tg`, clamped to `F<n>Mn`…`F<n>Mx`.
/// Back to auto: mode = 0, target = 0; once no fan is manual, `Ftst` = 0.
public final class FanService: @unchecked Sendable {
  public struct Timing: Sendable {
    public var ftstSettle: TimeInterval
    public var retryDelay: TimeInterval
    public var modeDeadline: TimeInterval
    /// How long a mode write may take to read back. On an M2 (macOS 27) the
    /// SMC still reports the old mode about 70 ms later and the new one by 220 ms.
    public var readbackWindow: TimeInterval

    public init(
      ftstSettle: TimeInterval, retryDelay: TimeInterval, modeDeadline: TimeInterval,
      readbackWindow: TimeInterval
    ) {
      self.ftstSettle = ftstSettle
      self.retryDelay = retryDelay
      self.modeDeadline = modeDeadline
      self.readbackWindow = readbackWindow
    }

    public static let hardware = Timing(ftstSettle: 0.5, retryDelay: 0.1, modeDeadline: 10, readbackWindow: 1.5)
  }

  private let smc: SMCKeyAccess
  private let timing: Timing
  private let sleep: @Sendable (TimeInterval) -> Void
  private let lock = NSLock()
  private var modeKeyLowercase: Bool?

  public init(
    smc: SMCKeyAccess,
    timing: Timing = .hardware,
    sleep: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
  ) {
    self.smc = smc
    self.timing = timing
    self.sleep = sleep
  }

  public static func clamp(_ rpm: Double, min lo: Double, max hi: Double) -> Double {
    guard hi >= lo else { return rpm }
    return Swift.min(Swift.max(rpm, lo), hi)
  }

  // MARK: Reading (no root needed)

  public func fanCount() throws -> Int {
    Int(try smc.read(FourCC("FNum")).doubleValue())
  }

  public func fans() throws -> [Fan] {
    try (0..<fanCount()).map(fan)
  }

  public func fan(_ index: Int) throws -> Fan {
    func value(_ suffix: String) throws -> Double {
      try smc.read(Self.key(index, suffix)).doubleValue()
    }
    return Fan(
      id: index,
      actualRPM: try value("Ac"),
      minRPM: try value("Mn"),
      maxRPM: try value("Mx"),
      targetRPM: (try? value("Tg")) ?? 0,
      mode: FanMode(raw: Int((try? smc.read(modeKey(index)).doubleValue()) ?? 0)))
  }

  /// The mode key this SMC uses for `index`: lowercase `F<n>md` on some chips, `F<n>Md` on others.
  public func modeKey(_ index: Int) -> FourCC {
    lock.lock()
    defer { lock.unlock() }
    if modeKeyLowercase == nil {
      modeKeyLowercase = (try? smc.keyInfo(Self.key(0, "md"))) != nil
    }
    return Self.key(index, modeKeyLowercase! ? "md" : "Md")
  }

  /// Whether this SMC has the `Ftst` unlock key.
  public var hasFtst: Bool { hasKey(FourCC("Ftst")) }

  // MARK: Writing (root)

  @discardableResult
  public func setManual(fan index: Int, rpm: Double) throws -> ManualReport {
    guard rpm.isFinite else { throw FanError.invalidRPM(rpm) }
    let current = try checkedFan(index)
    let modeKey = modeKey(index)
    var report = ManualReport(
      modeKey: modeKey.description, usedFtst: false, modeAttempts: 0,
      requestedRPM: rpm, writtenRPM: current.clamp(rpm),
      readBackMode: current.mode, readBackTarget: current.targetRPM)

    if current.mode != .manual {
      try enterManual(index, modeKey: modeKey, report: &report)
    }

    let tgKey = Self.key(index, "Tg")
    let tgType = try smc.keyInfo(tgKey).type
    try smc.write(tgKey, SMCValue.encode(report.writtenRPM, as: tgType))

    report.readBackMode = readMode(modeKey)
    report.readBackTarget = (try? smc.read(tgKey).doubleValue()) ?? -1
    return report
  }

  public func setAuto(fan index: Int) throws {
    _ = try checkedFan(index)
    let modeKey = modeKey(index)
    try writeNumber(0, to: modeKey)
    try? writeNumber(0, to: Self.key(index, "Tg"))
    waitUntilNotManual(modeKey)
    if try fans().allSatisfy({ !$0.mode.isManual }) {
      try resetFtst()
    }
  }

  /// Every fan back to auto, and `Ftst` cleared. Keeps going past errors and
  /// throws the first one at the end.
  public func setAllAuto() throws {
    var firstError: Error?
    for index in 0..<((try? fanCount()) ?? 0) {
      do {
        try writeNumber(0, to: modeKey(index))
        try? writeNumber(0, to: Self.key(index, "Tg"))
        waitUntilNotManual(modeKey(index))
      } catch {
        firstError = firstError ?? error
      }
    }
    do { try resetFtst() } catch { firstError = firstError ?? error }
    if let firstError { throw firstError }
  }

  // MARK: Private

  private func enterManual(_ index: Int, modeKey: FourCC, report: inout ManualReport) throws {
    var lastError = "mode did not read back as 1"
    var notPrivileged = false
    func attempt() -> Bool {
      report.modeAttempts += 1
      do {
        try writeNumber(1, to: modeKey)
      } catch {
        notPrivileged = (error as? SMCError) == .notPrivileged
        lastError = "\(error)"
        return false
      }
      var waited: TimeInterval = 0
      while true {
        let mode = readMode(modeKey)
        if mode == .manual { return true }
        lastError = "mode read back as \(mode) after \(String(format: "%.1f", waited)) s"
        if waited >= timing.readbackWindow { return false }
        sleep(timing.retryDelay)
        waited += timing.retryDelay
      }
    }

    if attempt() { return }
    if notPrivileged { throw SMCError.notPrivileged }

    guard hasKey(FourCC("Ftst")) else {
      throw FanError.modeRejected(fan: index, detail: "\(lastError); no Ftst key to unlock with")
    }
    report.usedFtst = true
    do {
      try writeNumber(1, to: FourCC("Ftst"))
    } catch {
      throw FanError.modeRejected(fan: index, detail: "Ftst=1 failed: \(error)")
    }
    sleep(timing.ftstSettle)

    var waited: TimeInterval = 0
    while waited < timing.modeDeadline {
      if attempt() { return }
      sleep(timing.retryDelay)
      waited += timing.retryDelay
    }
    try? resetFtst()
    throw FanError.modeRejected(fan: index, detail: "\(lastError) after Ftst unlock")
  }

  /// A mode write reads back late (~200 ms on an M2): wait for auto to show,
  /// so later reads (the Ftst check, the next setManual) see the new mode.
  private func waitUntilNotManual(_ key: FourCC) {
    var waited: TimeInterval = 0
    while readMode(key) == .manual, waited < timing.readbackWindow {
      sleep(timing.retryDelay)
      waited += timing.retryDelay
    }
  }

  private func resetFtst() throws {
    guard hasKey(FourCC("Ftst")) else { return }
    try writeNumber(0, to: FourCC("Ftst"))
  }

  private func checkedFan(_ index: Int) throws -> Fan {
    let count = try fanCount()
    guard (0..<count).contains(index) else { throw FanError.noSuchFan(index, count: count) }
    return try fan(index)
  }

  private func readMode(_ key: FourCC) -> FanMode {
    FanMode(raw: Int((try? smc.read(key).doubleValue()) ?? -1))
  }

  private func hasKey(_ key: FourCC) -> Bool { (try? smc.keyInfo(key)) != nil }

  private func writeNumber(_ value: Double, to key: FourCC) throws {
    let type = try smc.keyInfo(key).type
    try smc.write(key, SMCValue.encode(value, as: type))
  }

  static func key(_ fan: Int, _ suffix: String) -> FourCC { FourCC("F\(fan)\(suffix)") }
}
