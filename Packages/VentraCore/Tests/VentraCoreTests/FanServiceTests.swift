import Foundation
import Testing
@testable import VentraCore

/// An in-memory SMC with one Apple Silicon-style fan.
final class FakeSMC: SMCKeyAccess, @unchecked Sendable {
  var values: [String: SMCValue]
  /// Mode writes that fail before Ftst=1 is set.
  var requireFtst: Bool
  var privileged = true
  var writes: [String] = []
  /// Reads of the mode key that still return the old value after a write,
  /// like the real SMC's ~200 ms lag.
  var modeReadLag = 0
  private var staleModeReads = 0
  private var staleMode: SMCValue?

  init(modeKey: String = "F0Md", requireFtst: Bool = false, hasFtst: Bool = true) {
    self.requireFtst = requireFtst
    func flt(_ v: Double) -> SMCValue { try! SMCValue.encode(v, as: SMCValue.flt) }
    values = [
      "FNum": SMCValue(type: SMCValue.ui8, bytes: [1]),
      "F0Ac": flt(1200), "F0Mn": flt(1200), "F0Mx": flt(6000), "F0Tg": flt(1200),
      modeKey: SMCValue(type: SMCValue.ui8, bytes: [0]),
    ]
    if hasFtst { values["Ftst"] = SMCValue(type: SMCValue.ui8, bytes: [0]) }
  }

  func number(_ key: String) -> Double { try! values[key]!.doubleValue() }

  func keyInfo(_ key: FourCC) throws -> SMCKeyInfo {
    guard let v = values[key.description] else { throw SMCError.keyNotFound(key.description) }
    return SMCKeyInfo(size: v.bytes.count, type: v.type)
  }

  func read(_ key: FourCC) throws -> SMCValue {
    guard let v = values[key.description] else { throw SMCError.keyNotFound(key.description) }
    if isMode(key.description), staleModeReads > 0, let stale = staleMode {
      staleModeReads -= 1
      return stale
    }
    return v
  }

  private func isMode(_ name: String) -> Bool { name.hasSuffix("Md") || name.hasSuffix("md") }

  func write(_ key: FourCC, _ value: SMCValue) throws {
    guard privileged else { throw SMCError.notPrivileged }
    let name = key.description
    guard values[name] != nil else { throw SMCError.keyNotFound(name) }
    if isMode(name) {
      staleMode = values[name]
      staleModeReads = modeReadLag
    }
    if isMode(name), requireFtst, value.bytes == [1], values["Ftst"]?.bytes != [1] {
      throw SMCError.smcResult(key: name, 0x82)
    }
    writes.append("\(name)=\(Int(try value.doubleValue()))")
    values[name] = value
  }
}

private let instant = FanService.Timing(ftstSettle: 0, retryDelay: 0.01, modeDeadline: 0.05, readbackWindow: 0.05)

@Suite struct FanServiceTests {
  @Test func clampKeepsRPMInRange() {
    #expect(FanService.clamp(9000, min: 1200, max: 6000) == 6000)
    #expect(FanService.clamp(100, min: 1200, max: 6000) == 1200)
    #expect(FanService.clamp(3000, min: 1200, max: 6000) == 3000)
    // A nonsense range (max < min) is left alone instead of trapping.
    #expect(FanService.clamp(3000, min: 6000, max: 0) == 3000)
  }

  @Test func listsFans() throws {
    let service = FanService(smc: FakeSMC(), timing: instant, sleep: { _ in })
    let fans = try service.fans()
    #expect(fans == [Fan(id: 0, actualRPM: 1200, minRPM: 1200, maxRPM: 6000, targetRPM: 1200, mode: .auto)])
  }

  @Test func directModeWrite() throws {
    let smc = FakeSMC()
    let report = try FanService(smc: smc, timing: instant, sleep: { _ in }).setManual(fan: 0, rpm: 4000)
    #expect(!report.usedFtst)
    #expect(report.modeKey == "F0Md")
    #expect(smc.writes == ["F0Md=1", "F0Tg=4000"])
    #expect(report.readBackMode == .manual)
    #expect(report.readBackTarget == 4000)
  }

  @Test func lateModeReadbackIsAccepted() throws {
    let smc = FakeSMC(hasFtst: false)
    smc.modeReadLag = 2
    let report = try FanService(smc: smc, timing: instant, sleep: { _ in }).setManual(fan: 0, rpm: 4000)
    #expect(report.modeAttempts == 1)
    #expect(report.readBackMode == .manual)
  }

  @Test func ftstUnlockWhenModeIsRejected() throws {
    let smc = FakeSMC(requireFtst: true)
    let report = try FanService(smc: smc, timing: instant, sleep: { _ in }).setManual(fan: 0, rpm: 4000)
    #expect(report.usedFtst)
    #expect(smc.writes == ["Ftst=1", "F0Md=1", "F0Tg=4000"])
  }

  @Test func lowercaseModeKeyIsPreferred() throws {
    let smc = FakeSMC(modeKey: "F0md")
    let report = try FanService(smc: smc, timing: instant, sleep: { _ in }).setManual(fan: 0, rpm: 3000)
    #expect(report.modeKey == "F0md")
  }

  @Test func targetIsClamped() throws {
    let smc = FakeSMC()
    let report = try FanService(smc: smc, timing: instant, sleep: { _ in }).setManual(fan: 0, rpm: 99_999)
    #expect(report.writtenRPM == 6000)
    #expect(smc.number("F0Tg") == 6000)
  }

  @Test func autoResetsModeTargetAndFtst() throws {
    let smc = FakeSMC(requireFtst: true)
    let service = FanService(smc: smc, timing: instant, sleep: { _ in })
    try service.setManual(fan: 0, rpm: 4000)
    try service.setAuto(fan: 0)
    #expect(smc.number("F0Md") == 0)
    #expect(smc.number("F0Tg") == 0)
    #expect(smc.number("Ftst") == 0)
  }

  @Test func autoWaitsForLateReadbackBeforeClearingFtst() throws {
    let smc = FakeSMC(requireFtst: true)
    let service = FanService(smc: smc, timing: instant, sleep: { _ in })
    try service.setManual(fan: 0, rpm: 4000)
    smc.modeReadLag = 2
    try service.setAuto(fan: 0)
    #expect(smc.number("Ftst") == 0)
  }

  @Test func rejectedWithoutFtstThrows() {
    let smc = FakeSMC(requireFtst: true, hasFtst: false)
    #expect(throws: FanError.self) {
      try FanService(smc: smc, timing: instant, sleep: { _ in }).setManual(fan: 0, rpm: 4000)
    }
  }

  @Test func unprivilegedWriteSaysSo() {
    let smc = FakeSMC()
    smc.privileged = false
    #expect(throws: SMCError.notPrivileged) {
      try FanService(smc: smc, timing: instant, sleep: { _ in }).setManual(fan: 0, rpm: 4000)
    }
  }

  @Test func nonFiniteRPMIsRejected() {
    let smc = FakeSMC()
    #expect(throws: FanError.self) {
      try FanService(smc: smc, timing: instant, sleep: { _ in }).setManual(fan: 0, rpm: .nan)
    }
    #expect(smc.writes.isEmpty)
  }

  @Test func unknownFanThrows() {
    #expect(throws: FanError.noSuchFan(3, count: 1)) {
      try FanService(smc: FakeSMC(), timing: instant, sleep: { _ in }).setManual(fan: 3, rpm: 4000)
    }
  }
}
