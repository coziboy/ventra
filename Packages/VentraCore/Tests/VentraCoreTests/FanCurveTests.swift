import Foundation
import Testing
@testable import VentraCore

@Suite struct FanCurveTests {
  let curve = FanCurve(lowTemp: 50, highTemp: 90)

  @Test func curveIsFlatOutsideItsRangeAndLinearInside() {
    #expect(curve.rpm(forTemp: 30, minRPM: 1200, maxRPM: 7200) == 1200)
    #expect(curve.rpm(forTemp: 50, minRPM: 1200, maxRPM: 7200) == 1200)
    #expect(curve.rpm(forTemp: 70, minRPM: 1200, maxRPM: 7200) == 4200)
    #expect(curve.rpm(forTemp: 90, minRPM: 1200, maxRPM: 7200) == 7200)
    #expect(curve.rpm(forTemp: 110, minRPM: 1200, maxRPM: 7200) == 7200)
  }

  @Test func degenerateCurveIsAStep() {
    let step = FanCurve(lowTemp: 80, highTemp: 80)
    #expect(step.rpm(forTemp: 79, minRPM: 1200, maxRPM: 7200) == 1200)
    #expect(step.rpm(forTemp: 80, minRPM: 1200, maxRPM: 7200) == 7200)
  }

  @Test func hottestIgnoresImplausibleReadings() {
    #expect(ChipTemperature.hottest([0, -0.0, 48.2, 68.8, 55, 400]) == 68.8)
    #expect(ChipTemperature.hottest([0, 0]) == nil)
  }

  @Test func readsHottestFromSMC() {
    let smc = FakeSMC()
    func flt(_ v: Double) -> SMCValue { try! SMCValue.encode(v, as: SMCValue.flt) }
    smc.values["Tp01"] = flt(61.5)
    smc.values["Tg0f"] = flt(70.25)
    smc.values["Te04"] = flt(0)
    let temp = ChipTemperature(smc: smc, sensors: [FourCC("Tp01"), FourCC("Tg0f"), FourCC("Te04")])
    #expect(temp.read() == 70.25)
  }

  @Test func smootherRisesAtOnceAndFallsSlowly() {
    var s = CurveSmoother(fallPerSecond: 150, step: 100)
    #expect(s.next(target: 2040, elapsed: 1) == 2000)
    #expect(s.next(target: 5000, elapsed: 1) == 5000)
    #expect(s.next(target: 1200, elapsed: 1) == 4900)  // 5000 - 150, rounded up to the step
    #expect(s.next(target: 1200, elapsed: 2) == 4600)
    #expect(s.next(target: 4580, elapsed: 1) == 4600)  // within a step: holds
  }

  @Test func temperatureSmootherDampsSpikes() {
    var t = TemperatureSmoother(timeConstant: 8)
    #expect(t.next(50, elapsed: 1) == 50)  // first reading passes through
    let spike = t.next(85, elapsed: 1)  // one-second spike
    #expect(spike > 50 && spike < 55)
    // A sustained step is ~63% through after one time constant.
    var s = TemperatureSmoother(timeConstant: 8)
    _ = s.next(50, elapsed: 1)
    var v = 0.0
    for _ in 0..<8 { v = s.next(90, elapsed: 1) }
    #expect(abs(v - (50 + 40 * (1 - exp(-1.0)))) < 0.01)
  }
}
