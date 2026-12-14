import VentraCore
import Foundation

// ventra-cli: list | set <fan> <rpm> | auto <fan> | auto-all
// Reading works as any user; set/auto need root (sudo).

let usage = """
  usage: ventra-cli list
         ventra-cli set <fan> <rpm>   (root)
         ventra-cli auto <fan>        (root)
         ventra-cli auto-all          (root)
         ventra-cli temp              chip temperature (hottest CPU/GPU sensor)
         ventra-cli keys [prefix]     list SMC keys, e.g. keys F
         ventra-cli probe <fan> <rpm> (root) step-by-step write diagnostics
  """

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("error: \(message)\n".utf8))
  exit(1)
}

func list(_ service: FanService) throws {
  let fans = try service.fans()
  print("\(fans.count) fan\(fans.count == 1 ? "" : "s") detected (mode key \(service.modeKey(0)), Ftst \(service.hasFtst ? "present" : "absent"))")
  for f in fans {
    print(
      "fan \(f.id): actual \(Int(f.actualRPM)) rpm, min \(Int(f.minRPM)), max \(Int(f.maxRPM)), "
        + "target \(Int(f.targetRPM)), mode \(f.mode)")
  }
}

func keys(_ smc: SMC, prefix: String) throws {
  for key in try smc.allKeys() where key.description.hasPrefix(prefix) {
    guard let info = try? smc.keyInfo(key) else { print("\(key)  (no info)"); continue }
    let value = try? smc.read(key)
    let number = (try? value?.doubleValue()).flatMap { $0 }.map { String($0) } ?? "-"
    let hex = value?.bytes.map { String(format: "%02x", $0) }.joined() ?? "unreadable"
    print("\(key)  \(info.type)  size \(info.size)  \(number)  [\(hex)]")
  }
}

/// Raw, unhelped write steps with readbacks, to see what the firmware does.
func probe(_ smc: SMC, _ service: FanService, fan: Int, rpm: Double) {
  let modeKey = service.modeKey(fan)
  let tgKey = FourCC("F\(fan)Tg")
  let start = Date()
  func state(_ label: String) {
    let f = try? service.fan(fan)
    let rawMode = (try? smc.read(modeKey))?.bytes ?? []
    print(String(format: "%6.2fs %@: mode raw %@, target %d, actual %d", Date().timeIntervalSince(start),
      label, rawMode.description, Int(f?.targetRPM ?? -1), Int(f?.actualRPM ?? -1)))
  }
  func write(_ key: FourCC, _ v: Double) {
    do {
      let info = try smc.keyInfo(key)
      try smc.write(key, SMCValue.encode(v, as: info.type))
      print("write \(key)=\(v) (\(info.type), \(info.size) bytes): ok")
    } catch { print("write \(key)=\(v): \(error)") }
  }
  state("before")
  write(modeKey, 1)
  for t in [0.0, 0.2, 0.5, 1, 2] { Thread.sleep(forTimeInterval: t == 0 ? 0 : 0.3 * t); state("after mode") }
  write(tgKey, rpm)
  for _ in 0..<6 { Thread.sleep(forTimeInterval: 1); state("after target") }
  print("-- mode write retried every 100 ms for 3 s")
  for _ in 0..<30 { write(modeKey, 1); Thread.sleep(forTimeInterval: 0.1) }
  write(tgKey, rpm)
  for _ in 0..<4 { Thread.sleep(forTimeInterval: 1); state("after retries") }
  print("-- restoring auto")
  try? service.setAllAuto()
  state("restored")
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { fail(usage) }

do {
  let service = FanService(smc: try SMC())
  switch (command, args.count) {
  case ("list", 1):
    try list(service)

  case ("set", 3):
    guard let fan = Int(args[1]), let rpm = Double(args[2]) else { fail(usage) }
    do {
      let report = try service.setManual(fan: fan, rpm: rpm)
      print("set fan \(fan): \(report)")
      print("watch it with: ventra-cli list   (restore with: sudo ventra-cli auto \(fan))")
    } catch {
      // Don't leave the fan half-switched (Ftst or mode set, no target).
      try? service.setAuto(fan: fan)
      throw error
    }

  case ("auto", 2):
    guard let fan = Int(args[1]) else { fail(usage) }
    try service.setAuto(fan: fan)
    print("fan \(fan) back to auto")
    try list(service)

  case ("auto-all", 1):
    try service.setAllAuto()
    print("all fans back to auto")
    try list(service)

  case ("temp", 1):
    let chip = try ChipTemperature(smc: try SMC())
    let temp = chip.read().map { String(format: "%.1f °C", $0) } ?? "no readable sensor"
    print("chip temperature: \(temp) (hottest of \(chip.sensors.count) sensors)")

  case ("keys", 1), ("keys", 2):
    try keys(try SMC(), prefix: args.count == 2 ? args[1] : "")

  case ("probe", 3):
    guard let fan = Int(args[1]), let rpm = Double(args[2]) else { fail(usage) }
    let smc = try SMC()
    probe(smc, FanService(smc: smc), fan: fan, rpm: rpm)

  default:
    fail(usage)
  }
} catch SMCError.notPrivileged {
  fail("this command writes to the SMC and needs root: run it with sudo")
} catch {
  fail("\(error)")
}
