import AppKit
import VentraCore
import Observation

/// Live fan readings and chip temperature (polled every second, no root) plus
/// the user's settings, which go to the root helper.
@MainActor
@Observable
final class FanViewModel {
  enum Mode: String, CaseIterable, Identifiable, Codable {
    /// Firmware picks the speed.
    case auto
    /// Hold the rpm from the slider or field.
    case manual
    /// Follow the chip temperature along `curve`.
    case curve

    var id: Self { self }
    var label: String {
      switch self {
      case .auto: "Auto"
      case .manual: "Manual"
      case .curve: "Temp curve"
      }
    }
  }

  struct Control: Equatable, Codable {
    var mode: Mode = .auto
    /// Manual: the user's rpm. Curve: the rpm the curve currently asks for.
    var rpm: Double = 0
  }

  enum HelperStatus: Equatable {
    case notInstalled
    case checking
    case installing
    case connected
    case outdated(String)
    case failed(String)
  }

  static let step: Double = 100
  static let debounce: Duration = .milliseconds(400)
  private static let curveDefaultsKey = "fanCurve"
  private static let controlsDefaultsKey = "fanControls"

  private(set) var fans: [Fan] = []
  private(set) var controls: [Int: Control] = [:]
  /// The hottest sensor right now.
  private(set) var temperature: Double?
  /// `temperature` averaged over ~8 s: what the curve follows, so a short
  /// spike on one core does not drive the fan.
  private(set) var smoothedTemperature: Double?
  private(set) var readError: String?
  private(set) var writeError: String?
  private(set) var helperStatus: HelperStatus = .checking

  /// The temperature curve shared by every fan in curve mode. Saved across launches.
  private(set) var curve: FanCurve {
    didSet {
      if let data = try? JSONEncoder().encode(curve) {
        UserDefaults.standard.set(data, forKey: Self.curveDefaultsKey)
      }
    }
  }

  /// The user's choice for each fan not left in auto, restored at launch.
  /// Only user actions change it: quitting puts the fans back to auto but
  /// keeps the choice.
  @ObservationIgnored private var savedControls: [Int: Control] {
    didSet {
      if let data = try? JSONEncoder().encode(savedControls) {
        UserDefaults.standard.set(data, forKey: Self.controlsDefaultsKey)
      }
    }
  }

  private let smc: SMC?
  private let reader: FanService?
  @ObservationIgnored private var chip: ChipTemperature?
  private let helper = HelperClient()
  @ObservationIgnored private var pendingWrites: [Int: Task<Void, Never>] = [:]
  @ObservationIgnored private var smoothers: [Int: CurveSmoother] = [:]
  /// The rpm last sent per fan in curve mode, so unchanged targets send nothing.
  @ObservationIgnored private var curveSent: [Int: Double] = [:]
  @ObservationIgnored private var lastPoll: Date?
  @ObservationIgnored private var tempSmoother = TemperatureSmoother(timeConstant: 8)
  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var wakeObserver: NSObjectProtocol?

  init() {
    let saved = UserDefaults.standard.data(forKey: Self.curveDefaultsKey)
      .flatMap { try? JSONDecoder().decode(FanCurve.self, from: $0) }
    // Keep the invariant setCurveLow/High maintain: low + 5 <= high inside 30...105.
    curve = saved.flatMap { $0.lowTemp >= 30 && $0.highTemp <= 105 && $0.highTemp - $0.lowTemp >= 5 ? $0 : nil }
      ?? .standard
    savedControls = UserDefaults.standard.data(forKey: Self.controlsDefaultsKey)
      .flatMap { try? JSONDecoder().decode([Int: Control].self, from: $0) } ?? [:]
    do {
      let smc = try SMC()
      self.smc = smc
      reader = FanService(smc: smc)
    } catch {
      smc = nil
      reader = nil
      readError = "\(error)"
    }
    startPolling()
    observeWake()
    // Right after boot the helper can be slow to answer: give it a few tries.
    Task { await checkHelper(attempts: 5) }
  }

  var canControl: Bool { helperStatus == .connected }

  func control(for fan: Int) -> Control { controls[fan] ?? Control() }

  // MARK: User actions

  func setMode(_ mode: Mode, fan: Int) {
    controls[fan, default: Control()].mode = mode
    saveControl(fan: fan)
    pendingWrites[fan]?.cancel()
    smoothers[fan] = nil
    curveSent[fan] = nil
    switch mode {
    case .auto: pendingWrites[fan] = Task { await send(fan: fan) }
    case .manual: scheduleWrite(fan: fan)
    case .curve: applyCurve(elapsed: 0)
    }
  }

  /// Sets a fan's manual rpm, clamped to its range, and returns the value kept.
  @discardableResult
  func setRPM(_ rpm: Double, fan: Int) -> Double {
    guard let f = fans.first(where: { $0.id == fan }), rpm.isFinite else { return control(for: fan).rpm }
    // The slider already moves in 100 rpm steps; typed values are only clamped.
    controls[fan, default: Control()].rpm = f.clamp(rpm.rounded())
    saveControl(fan: fan)
    scheduleWrite(fan: fan)
    return control(for: fan).rpm
  }

  static let curveTempRange: ClosedRange<Double> = 30...105
  static let curveMinGap: Double = 5

  /// Sets the curve's low temperature, clamped to 30…(high − 5) °C.
  @discardableResult
  func setCurveLow(_ temp: Double) -> Double {
    guard temp.isFinite else { return curve.lowTemp }
    curve.lowTemp = min(max(temp.rounded(), Self.curveTempRange.lowerBound), curve.highTemp - Self.curveMinGap)
    applyCurve(elapsed: 0)
    return curve.lowTemp
  }

  /// Sets the curve's high temperature, clamped to (low + 5)…105 °C.
  @discardableResult
  func setCurveHigh(_ temp: Double) -> Double {
    guard temp.isFinite else { return curve.highTemp }
    curve.highTemp = max(min(temp.rounded(), Self.curveTempRange.upperBound), curve.lowTemp + Self.curveMinGap)
    applyCurve(elapsed: 0)
    return curve.highTemp
  }

  func installHelper() {
    helperStatus = .installing
    Task {
      do {
        try await HelperInstaller.install()
        await checkHelper()
      } catch {
        helperStatus = .failed(error.localizedDescription)
      }
    }
  }

  /// Every controlled fan back to auto, then quit.
  func quit() {
    Task {
      pollTask?.cancel()
      for (fan, control) in controls where control.mode != .auto {
        try? await helper.setAuto(fan: fan)
      }
      NSApp.terminate(nil)
    }
  }

  // MARK: Private

  private func saveControl(fan: Int) {
    let control = control(for: fan)
    savedControls[fan] = control.mode == .auto ? nil : control
  }

  /// Sends the saved manual speeds once the helper is connected. Curve fans
  /// send on the next poll.
  private func sendSavedControls() async {
    curveSent.removeAll()
    for (fan, control) in controls where control.mode == .manual && savedControls[fan] != nil {
      await send(fan: fan)
    }
  }

  private func scheduleWrite(fan: Int) {
    pendingWrites[fan]?.cancel()
    pendingWrites[fan] = Task {
      try? await Task.sleep(for: Self.debounce)
      guard !Task.isCancelled else { return }
      await send(fan: fan)
    }
  }

  private func send(fan: Int) async {
    guard canControl else { return }
    let control = control(for: fan)
    do {
      switch control.mode {
      case .auto: try await helper.setAuto(fan: fan)
      case .manual, .curve: try await helper.setTarget(fan: fan, rpm: control.rpm)
      }
      writeError = nil
    } catch {
      writeError = "Fan \(fan + 1): \(error.localizedDescription)"
      curveSent[fan] = nil  // retry on the next poll
    }
  }

  /// For every fan in curve mode: temperature → curve → smoothing → helper,
  /// sending only when the rounded target changes.
  private func applyCurve(elapsed: TimeInterval) {
    guard let temperature = smoothedTemperature else { return }
    for fan in fans where control(for: fan.id).mode == .curve {
      let raw = curve.rpm(forTemp: temperature, minRPM: fan.minRPM, maxRPM: fan.maxRPM)
      var smoother = smoothers[fan.id] ?? CurveSmoother(step: Self.step)
      let target = fan.clamp(smoother.next(target: raw, elapsed: elapsed))
      smoothers[fan.id] = smoother
      controls[fan.id, default: Control()].rpm = target
      if curveSent[fan.id] != target, canControl {
        curveSent[fan.id] = target
        Task { await send(fan: fan.id) }
      }
    }
  }

  private func checkHelper(attempts: Int = 1) async {
    guard HelperInstaller.isInstalled else {
      helperStatus = .notInstalled
      return
    }
    helperStatus = .checking
    for attempt in 1...attempts {
      do {
        let version = try await helper.version()
        helperStatus = version == VentraHelper.version ? .connected : .outdated(version)
        await sendSavedControls()
        return
      } catch {
        if attempt == attempts {
          helperStatus = .failed(error.localizedDescription)
        } else {
          try? await Task.sleep(for: .seconds(2))
        }
      }
    }
  }

  private func startPolling() {
    guard let reader, let smc else { return }
    pollTask = Task {
      // Finding the temperature sensors lists every SMC key: do it once, off the main actor.
      chip = await Task.detached { try? ChipTemperature(smc: smc) }.value
      while !Task.isCancelled {
        let chip = chip
        let (fans, temp) = await Task.detached { (Result { try reader.fans() }, chip?.read()) }.value
        apply(fans, temperature: temp)
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  private func apply(_ result: Result<[Fan], Error>, temperature: Double?) {
    let now = Date()
    let elapsed = lastPoll.map { now.timeIntervalSince($0) } ?? 1
    lastPoll = now
    self.temperature = temperature
    smoothedTemperature = temperature.map { tempSmoother.next($0, elapsed: elapsed) }
    switch result {
    case .success(let fans):
      self.fans = fans
      readError = nil
      for fan in fans where controls[fan.id] == nil {
        if let saved = savedControls[fan.id] {
          // The user's last choice. If the helper is not connected yet,
          // checkHelper sends it once it is.
          controls[fan.id] = Control(mode: saved.mode, rpm: fan.clamp(saved.rpm))
          if saved.mode == .manual { scheduleWrite(fan: fan.id) }
          continue
        }
        // First sight, nothing saved: mirror what the SMC is doing now.
        controls[fan.id] = Control(
          mode: fan.mode.isManual ? .manual : .auto,
          rpm: fan.clamp(((fan.mode.isManual ? fan.targetRPM : fan.actualRPM) / Self.step).rounded() * Self.step))
      }
    case .failure(let error):
      readError = "\(error)"
    }
    applyCurve(elapsed: elapsed)
  }

  /// Firmware may drop manual mode across sleep: re-send settings on wake.
  private func observeWake() {
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        try? await Task.sleep(for: .seconds(2))
        self.curveSent.removeAll()  // curve fans resend on the next poll
        for (fan, control) in self.controls where control.mode == .manual {
          await self.send(fan: fan)
        }
      }
    }
  }
}
