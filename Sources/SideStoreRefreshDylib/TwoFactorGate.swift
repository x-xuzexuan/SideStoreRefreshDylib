import Foundation
import SideSign

actor TwoFactorGate {
    private var continuation: CheckedContinuation<TwoFactorResponse, Error>?

    func waitForUser(
        _ request: TwoFactorRequest,
        emit: @escaping @Sendable ([String: Any]) -> Void
    ) async throws -> TwoFactorResponse {
        emit(Self.event(for: request))
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation?.resume(throwing: RenewalError.twoFactor("A newer challenge replaced the previous one."))
            self.continuation = continuation
        }
    }

    func respond(_ response: TwoFactorResponse) {
        continuation?.resume(returning: response)
        continuation = nil
    }

    func fail(_ error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func cancel() {
        continuation?.resume(returning: .cancel)
        continuation = nil
    }

    static func response(from json: [String: Any]) throws -> TwoFactorResponse {
        guard let type = json["type"] as? String else {
            throw RenewalError.twoFactor("Missing response type.")
        }
        switch type {
        case "code":
            guard let code = json["code"] as? String, !code.isEmpty else {
                throw RenewalError.twoFactor("Missing code.")
            }
            return .verificationCode(code)
        case "trustedDevice":
            return .requestTrustedDevice
        case "sms":
            guard let phoneID = json["phone_id"] as? String, !phoneID.isEmpty else {
                throw RenewalError.twoFactor("Missing phone_id.")
            }
            return .requestSMS(phoneID: phoneID)
        case "voice":
            guard let phoneID = json["phone_id"] as? String, !phoneID.isEmpty else {
                throw RenewalError.twoFactor("Missing phone_id.")
            }
            return .requestVoice(phoneID: phoneID)
        case "cancel":
            return .cancel
        default:
            throw RenewalError.twoFactor("Unknown response type \(type).")
        }
    }

    private static func phones(_ numbers: [TrustedPhoneNumber]) -> [[String: String]] {
        numbers.map { ["id": $0.id, "number": $0.number] }
    }

    private static func event(for request: TwoFactorRequest) -> [String: Any] {
        switch request {
        case .selectDeliveryMethod(let preferred, let numbers):
            return [
                "event": "two_factor_request",
                "mode": "selectDeliveryMethod",
                "preferred": preferred.rawValue,
                "phone_numbers": phones(numbers),
            ]
        case .trustedDevice(let error):
            return [
                "event": "two_factor_request",
                "mode": "trustedDevice",
                "error": nullable(error),
            ]
        case .sms(let numbers, let activeID, let error):
            return [
                "event": "two_factor_request",
                "mode": "sms",
                "active_id": activeID,
                "phone_numbers": phones(numbers),
                "error": nullable(error),
            ]
        case .voice(let numbers, let activeID, let error):
            return [
                "event": "two_factor_request",
                "mode": "voice",
                "active_id": activeID,
                "phone_numbers": phones(numbers),
                "error": nullable(error),
            ]
        }
    }

    private static func nullable(_ value: String?) -> Any {
        if let value { return value }
        return NSNull()
    }
}
