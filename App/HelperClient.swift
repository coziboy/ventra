import VentraCore
import Foundation

enum HelperError: Error, LocalizedError {
  case remote(String)
  case timedOut

  var errorDescription: String? {
    switch self {
    case .remote(let message): message
    case .timedOut: "the helper did not answer"
    }
  }
}

/// Resumes a continuation once, whichever of the XPC reply or error handler fires first.
private final class Once<T: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<T, Error>?

  init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

  func resume(_ result: Result<T, Error>) {
    let c: CheckedContinuation<T, Error>? = lock.withLock {
      defer { continuation = nil }
      return continuation
    }
    c?.resume(with: result)
  }
}

/// The app's one long-lived connection to the root helper. Keeping it open
/// matters: when it closes, the helper's watchdog puts every fan back to auto.
@MainActor
final class HelperClient {
  private var connection: NSXPCConnection?

  private func proxy(_ onError: @escaping @Sendable (Error) -> Void) -> VentraHelperProtocol? {
    if connection == nil {
      let c = NSXPCConnection(machServiceName: VentraHelper.machServiceName, options: .privileged)
      c.remoteObjectInterface = VentraHelper.interface()
      c.invalidationHandler = { [weak self] in
        Task { @MainActor in self?.connection = nil }
      }
      c.resume()
      connection = c
    }
    return connection?.remoteObjectProxyWithErrorHandler(onError) as? VentraHelperProtocol
  }

  private func call<T: Sendable>(
    timeout: Duration = .seconds(3),
    _ body: (VentraHelperProtocol, @escaping @Sendable (Result<T, Error>) -> Void) -> Void
  ) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      let once = Once(continuation)
      // Whichever comes first: reply, connection error, or timeout.
      Task {
        try? await Task.sleep(for: timeout)
        once.resume(.failure(HelperError.timedOut))
      }
      guard let proxy = proxy({ once.resume(.failure($0)) }) else {
        return once.resume(.failure(HelperError.remote("no helper connection")))
      }
      body(proxy) { once.resume($0) }
    }
  }

  func version() async throws -> String {
    try await call { proxy, done in proxy.version { done(.success($0)) } }
  }

  func setTarget(fan: Int, rpm: Double) async throws {
    try await call { proxy, done in
      proxy.setTarget(fan: fan, rpm: rpm) { done($0.map { .failure(HelperError.remote($0)) } ?? .success(())) }
    }
  }

  func setAuto(fan: Int) async throws {
    try await call { proxy, done in
      proxy.setAuto(fan: fan) { done($0.map { .failure(HelperError.remote($0)) } ?? .success(())) }
    }
  }
}
