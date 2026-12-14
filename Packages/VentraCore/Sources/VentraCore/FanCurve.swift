import Foundation

/// Reads the chip temperature: the hottest of the SoC's CPU (`Tp*`),
/// efficiency-core (`Te*`) and GPU (`Tg*`) sensors. The keys differ per chip
/// generation, so they are discovered once by listing the SMC's keys.
public final class ChipTemperature: @unchecked Sendable {
  public static let sensorPrefixes = ["Tp", "Te", "Tg"]
  /// Readings outside this range are unused or broken sensors (0.0, -0.0, junk).
  public static let plausible: ClosedRange<Double> = 1...130

  private let smc: SMCKeyAccess
  public let sensors: [FourCC]

  /// Lists the SMC's keys (a one-time cost of ~1700 calls) and keeps the
  /// float sensors with a known prefix.
  public convenience init(smc: SMC) throws {
    let keys = try smc.allKeys().filter { key in
      Self.sensorPrefixes.contains { key.description.hasPrefix($0) }
        && (try? smc.keyInfo(key).type) == SMCValue.flt
    }
    self.init(smc: smc, sensors: keys)
  }

  public init(smc: SMCKeyAccess, sensors: [FourCC]) {
    self.smc = smc
    self.sensors = sensors
  }

  /// The hottest plausible reading in °C, or nil when no sensor reads sensibly.
  public func read() -> Double? {
    Self.hottest(sensors.compactMap { try? smc.read($0).doubleValue() })
  }

  public static func hottest(_ readings: [Double]) -> Double? {
    readings.filter { plausible.contains($0) }.max()
  }
}

/// A linear temperature → rpm curve: `minRPM` at or below `lowTemp`,
/// `maxRPM` at or above `highTemp`, a straight line in between.
public struct FanCurve: Codable, Equatable, Sendable {
  public var lowTemp: Double
  public var highTemp: Double

  public init(lowTemp: Double, highTemp: Double) {
    self.lowTemp = lowTemp
    self.highTemp = highTemp
  }

  /// Quiet at idle, full speed well before the chip's ~100 °C throttle point.
  public static let standard = FanCurve(lowTemp: 55, highTemp: 90)

  public func rpm(forTemp temp: Double, minRPM: Double, maxRPM: Double) -> Double {
    guard highTemp > lowTemp else { return temp >= highTemp ? maxRPM : minRPM }
    let t = Swift.min(Swift.max((temp - lowTemp) / (highTemp - lowTemp), 0), 1)
    return minRPM + t * (maxRPM - minRPM)
  }
}

/// Turns raw curve targets into calm fan commands: rises at once, falls at
/// most `fallPerSecond`, and rounds to `step` so tiny changes send nothing.
public struct CurveSmoother: Sendable {
  public var fallPerSecond: Double
  public var step: Double
  public private(set) var current: Double?

  public init(fallPerSecond: Double = 150, step: Double = 100) {
    self.fallPerSecond = fallPerSecond
    self.step = step
  }

  /// The next rpm to hold, given the curve's raw target and the seconds since the last call.
  public mutating func next(target: Double, elapsed: TimeInterval) -> Double {
    let rounded = (target / step).rounded() * step
    guard let previous = current else {
      current = rounded
      return rounded
    }
    let value = rounded >= previous ? rounded : Swift.max(rounded, previous - fallPerSecond * elapsed)
    current = (value / step).rounded(.up) * step
    return current!
  }

  public mutating func reset() { current = nil }
}

/// Exponential moving average of the chip temperature, so a one-second spike
/// on a single core does not drive the curve. After `timeConstant` seconds a
/// step change is ~63% through; after 3× it is ~95% through.
public struct TemperatureSmoother: Sendable {
  public var timeConstant: TimeInterval
  public private(set) var value: Double?

  public init(timeConstant: TimeInterval = 8) {
    self.timeConstant = timeConstant
  }

  /// Folds in a reading taken `elapsed` seconds after the previous one.
  public mutating func next(_ reading: Double, elapsed: TimeInterval) -> Double {
    guard let previous = value, timeConstant > 0 else {
      value = reading
      return reading
    }
    let alpha = 1 - exp(-max(elapsed, 0) / timeConstant)
    value = previous + alpha * (reading - previous)
    return value!
  }

  public mutating func reset() { value = nil }
}
