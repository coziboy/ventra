import VentraCore
import Foundation

// Ventra's root helper: a LaunchDaemon that exposes only setTarget/setAuto
// over XPC. It clamps every rpm itself (FanService.setManual clamps to the
// SMC's min…max) and puts every fan back to auto when the app's connection
// goes away (quit, crash, kill -9) or when launchd stops the helper.

func log(_ message: String) {
  FileHandle.standardError.write(Data("ventra-helper: \(message)\n".utf8))
}

/// Serialises every SMC write on one queue.
final class FanController: @unchecked Sendable {
  let queue = DispatchQueue(label: "dev.andreas.ventra.helper.smc")
  private let service: FanService?

  init() {
    do {
      service = FanService(smc: try SMC())
    } catch {
      log("cannot open SMC: \(error)")
      service = nil
    }
  }

  func run(_ body: @escaping @Sendable (FanService) throws -> Void, reply: @escaping @Sendable (String?) -> Void) {
    queue.async { [service] in
      guard let service else { return reply("helper could not open the SMC") }
      do {
        try body(service)
        reply(nil)
      } catch {
        log("\(error)")
        reply("\(error)")
      }
    }
  }

  func restoreAuto(reason: String) {
    queue.sync { [service] in
      do {
        try service?.setAllAuto()
        log("all fans back to auto (\(reason))")
      } catch {
        log("restoring auto failed (\(reason)): \(error)")
      }
    }
  }
}

final class HelperService: NSObject, VentraHelperProtocol {
  private let controller: FanController

  init(controller: FanController) { self.controller = controller }

  func setTarget(fan: Int, rpm: Double, reply: @escaping @Sendable (String?) -> Void) {
    controller.run({ try $0.setManual(fan: fan, rpm: rpm) }, reply: reply)
  }

  func setAuto(fan: Int, reply: @escaping @Sendable (String?) -> Void) {
    controller.run({ try $0.setAuto(fan: fan) }, reply: reply)
  }

  func version(reply: @escaping @Sendable (String) -> Void) {
    reply(VentraHelper.version)
  }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
  private let controller: FanController
  private let lock = NSLock()
  private var openConnections = 0

  init(controller: FanController) { self.controller = controller }

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    connection.exportedInterface = VentraHelper.interface()
    connection.exportedObject = HelperService(controller: controller)
    // Watchdog: once the last client is gone, nobody is steering the fans.
    connection.invalidationHandler = { [weak self] in self?.connectionClosed() }
    lock.withLock { openConnections += 1 }
    connection.resume()
    return true
  }

  private func connectionClosed() {
    let remaining = lock.withLock {
      openConnections -= 1
      return openConnections
    }
    if remaining == 0 { controller.restoreAuto(reason: "last client disconnected") }
  }
}

let controller = FanController()
let delegate = ListenerDelegate(controller: controller)
let listener = NSXPCListener(machServiceName: VentraHelper.machServiceName)
listener.delegate = delegate

// launchctl bootout (uninstall) sends SIGTERM: hand the fans back first.
signal(SIGTERM, SIG_IGN)
let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigterm.setEventHandler {
  controller.restoreAuto(reason: "SIGTERM")
  exit(0)
}
sigterm.resume()

listener.resume()
log("listening on \(VentraHelper.machServiceName), version \(VentraHelper.version)")
dispatchMain()
