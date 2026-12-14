import VentraCore
import SwiftUI

/// One fan: live rpm, its range, a mode picker, and in manual mode a slider
/// plus a number field kept in sync.
struct FanRowView: View {
  let fan: Fan
  let model: FanViewModel

  private var control: FanViewModel.Control { model.control(for: fan.id) }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Fan \(fan.id + 1)").font(.headline)
        Spacer()
        Text("\(Int(fan.actualRPM)) rpm").monospacedDigit()
      }
      Text("\(Int(fan.minRPM))–\(Int(fan.maxRPM)) rpm · SMC mode \(fan.mode.isManual ? "manual" : "auto")")
        .font(.caption)
        .foregroundStyle(.secondary)

      Picker(
        "Mode",
        selection: Binding(get: { control.mode }, set: { model.setMode($0, fan: fan.id) })
      ) {
        ForEach(FanViewModel.Mode.allCases) { Text($0.label).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .disabled(!model.canControl)

      switch control.mode {
      case .auto:
        EmptyView()
      case .manual:
        HStack {
          if fan.maxRPM > fan.minRPM {
            Slider(
              value: Binding(get: { control.rpm }, set: { _ = model.setRPM($0, fan: fan.id) }),
              in: fan.minRPM...fan.maxRPM,
              step: FanViewModel.step)
          }
          NumberField(value: control.rpm) { model.setRPM($0, fan: fan.id) }
        }
        .disabled(!model.canControl)
      case .curve:
        Text("Curve target \(Int(control.rpm)) rpm")
          .font(.caption)
          .monospacedDigit()
      }
    }
  }
}

/// A number field that keeps its own text while you type and applies it on
/// Return or when focus leaves, then shows the value the model kept (clamped,
/// as `commit` returns it: `value` itself may still be stale at that moment).
/// It follows outside changes (the slider) unless you have typed something
/// that is not applied yet, even while it keeps focus.
struct NumberField: View {
  let value: Double
  var width: CGFloat = 64
  /// Applies a typed value and returns the value the model kept (after clamping).
  let commit: (Double) -> Double

  @State private var text = ""
  /// The text this field last showed for `value`; differing text is an unapplied edit.
  @State private var shown = ""
  @FocusState private var focused: Bool

  var body: some View {
    TextField("", text: $text)
      .focused($focused)
      .frame(width: width)
      .multilineTextAlignment(.trailing)
      .monospacedDigit()
      .onAppear { show(value) }
      .onChange(of: value) { _, new in
        if text == shown { show(new) }
      }
      .onSubmit(apply)
      .onChange(of: focused) { _, isFocused in
        if !isFocused { apply() }
      }
  }

  private func show(_ v: Double) {
    shown = String(Int(v.rounded()))
    text = shown
  }

  private func apply() {
    guard text != shown else { return }
    // Show what the model kept (clamped), or restore the last value if the text is not a number.
    // Digits only: values are whole numbers, and "." or "," may be a thousands separator.
    let typed = Double(text.filter { $0.isASCII && $0.isNumber })
    show(typed.map(commit) ?? value)
  }
}
