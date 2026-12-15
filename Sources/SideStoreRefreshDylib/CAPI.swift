import Foundation
import SideStoreRefreshLoader

public typealias RenewalCallback = @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void

final class CallbackHub: @unchecked Sendable {
    static let shared = CallbackHub()

    private let lock = NSLock()
    private var callback: RenewalCallback?
    private var context: UnsafeMutableRawPointer?

    func set(callback: RenewalCallback?, context: UnsafeMutableRawPointer?) {
        lock.lock()
        self.callback = callback
        self.context = context
        lock.unlock()
    }

    func emit(_ event: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(event),
              let data = try? JSONSerialization.data(withJSONObject: event, options: []),
              let text = String(data: data, encoding: .utf8)
        else { return }

        lock.lock()
        let callback = self.callback
        let context = self.context
        lock.unlock()
        guard let callback else { return }
        text.withCString { callback($0, context) }
    }
}

private final class RenewalCoordinator: @unchecked Sendable {
    static let shared = RenewalCoordinator()
    let gate = TwoFactorGate()
    let device = MinimuxerSession()
}

private func decodeRequest(_ pointer: UnsafePointer<CChar>?) -> RenewalRequest? {
    guard let pointer else { return nil }
    let data = Data(String(cString: pointer).utf8)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try? decoder.decode(RenewalRequest.self, from: data)
}

@_cdecl("sidestore_refresh_init")
public func sidestore_refresh_init(
    _ callback: RenewalCallback?,
    _ context: UnsafeMutableRawPointer?
) {
    sidestore_refresh_loader_anchor()
    CallbackHub.shared.set(callback: callback, context: context)
}

@_cdecl("sidestore_refresh_login")
public func sidestore_refresh_login(_ requestJSON: UnsafePointer<CChar>?) -> Int32 {
    guard let request = decodeRequest(requestJSON) else {
        CallbackHub.shared.emit([
            "event": "login_result",
            "ok": false,
            "error": "Invalid login JSON.",
        ])
        return -1
    }
    let coordinator = RenewalCoordinator.shared
    let service = RenewalService(gate: coordinator.gate, device: coordinator.device)
    Task {
        await coordinator.gate.cancel()
        await service.login(request) { event in
            CallbackHub.shared.emit(event)
        }
    }
    return 0
}

@_cdecl("sidestore_refresh_submit_two_factor")
public func sidestore_refresh_submit_two_factor(_ responseJSON: UnsafePointer<CChar>?) -> Int32 {
    guard let responseJSON,
          let data = String(cString: responseJSON).data(using: .utf8),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else {
        CallbackHub.shared.emit([
            "event": "two_factor_error",
            "error": "Invalid two-factor response JSON.",
        ])
        return -1
    }
    do {
        let response = try TwoFactorGate.response(from: object)
        let gate = RenewalCoordinator.shared.gate
        Task { await gate.respond(response) }
        return 0
    } catch {
        CallbackHub.shared.emit([
            "event": "two_factor_error",
            "error": String(describing: error),
        ])
        return -1
    }
}

@_cdecl("sidestore_refresh_start")
public func sidestore_refresh_start(_ requestJSON: UnsafePointer<CChar>?) -> Int32 {
    guard let request = decodeRequest(requestJSON) else {
        CallbackHub.shared.emit([
            "event": "refresh_result",
            "ok": false,
            "error": "Invalid refresh JSON.",
        ])
        return -1
    }
    let coordinator = RenewalCoordinator.shared
    let service = RenewalService(gate: coordinator.gate, device: coordinator.device)
    Task {
        await service.refresh(request) { event in
            CallbackHub.shared.emit(event)
        }
    }
    return 0
}
