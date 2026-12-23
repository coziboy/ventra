import VentraCore
import SwiftUI

@main
struct VentraApp: App {
  @State private var model = FanViewModel()

  var body: some Scene {
    MenuBarExtra("Ventra", systemImage: "fan") {
      ContentView(model: model)
    }
    .menuBarExtraStyle(.window)
  }
}

struct ContentView: View {
  let model: FanViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        Text("\(model.fans.count) fan\(model.fans.count == 1 ? "" : "s") detected")
          .font(.title3.bold())
        Spacer()
        Text(model.temperature.map { String(format: "Chip %.0f °C", $0) } ?? "Chip –")
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }

      if !TestedHardware.isTested(TestedHardware.currentModel) {
        Text("Not yet tested on this Mac (\(TestedHardware.currentModel ?? "unknown model")). It may work; see Compatibility in the README and please report how it goes.")
          .font(.caption)
          .foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }

      if let error = model.readError {
        Text(error).font(.caption).foregroundStyle(.red)
      }

      ForEach(model.fans) { fan in
        FanRowView(fan: fan, model: model)
        Divider()
      }

      if model.controls.values.contains(where: { $0.mode == .curve }) {
        CurveSettingsView(model: model)
        Divider()
      }

      if let error = model.writeError {
        Text(error).font(.caption).foregroundStyle(.red)
      }

      LoginItemView()

      HStack {
        helperFooter
        Spacer()
        Button("Quit") { model.quit() }
      }
    }
    .padding()
    .frame(width: 320)
  }

  @ViewBuilder private var helperFooter: some View {
    switch model.helperStatus {
    case .notInstalled:
      Button("Install helper") { model.installHelper() }
    case .checking:
      Text("Helper: checking…").font(.caption)
    case .installing:
      Text("Helper: installing…").font(.caption)
    case .connected:
      Label("Helper connected", systemImage: "checkmark.circle").font(.caption)
    case .outdated(let version):
      Button("Update helper (v\(version))") { model.installHelper() }
    case .failed(let message):
      VStack(alignment: .leading) {
        Text("Helper: \(message)").font(.caption).foregroundStyle(.red).lineLimit(3)
        Button("Reinstall helper") { model.installHelper() }
      }
    }
  }
}

/// The "Start at login" checkbox, plus what to do when macOS blocks it.
struct LoginItemView: View {
  @State private var loginItem = LoginItem()

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Toggle("Start at login", isOn: Binding(get: { loginItem.isOn }, set: { loginItem.set($0) }))
        .toggleStyle(.checkbox)
      if loginItem.needsApproval {
        Text("Allow Ventra in System Settings → General → Login Items.")
          .font(.caption)
          .foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
        Button("Open Login Items") { loginItem.openSettings() }
      }
      if let error = loginItem.error {
        Text("Start at login: \(error)").font(.caption).foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    // The setting can change in System Settings: re-read it whenever the menu opens.
    .onAppear { loginItem.refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
      loginItem.refresh()
    }
  }
}

/// The shared temperature curve: minimum speed at or below the low
/// temperature, maximum at or above the high one, linear in between.
struct CurveSettingsView: View {
  let model: FanViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Temperature curve").font(.headline)
      HStack {
        Text("Min speed at or below")
        Spacer()
        NumberField(value: model.curve.lowTemp, width: 44) { model.setCurveLow($0) }
        Text("°C")
      }
      HStack {
        Text("Max speed at or above")
        Spacer()
        NumberField(value: model.curve.highTemp, width: 44) { model.setCurveHigh($0) }
        Text("°C")
      }
      if let smoothed = model.smoothedTemperature {
        Text(String(format: "Following %.0f °C (chip temperature averaged over ~8 s)", smoothed))
          .font(.caption)
          .monospacedDigit()
      }
      Text("30–105 °C, at least 5 °C apart. The fan speeds up at once and slows down gradually.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
