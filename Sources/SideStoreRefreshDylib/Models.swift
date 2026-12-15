import Foundation
import Security

enum RenewalError: LocalizedError, CustomStringConvertible {
    case invalidRequest(String)
    case notAuthenticated
    case noTeam
    case appIDNotFound(String)
    case invalidProfile(String)
    case keychain(OSStatus)
    case twoFactor(String)
    case device(String)

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .invalidRequest(let message): return message
        case .notAuthenticated: return "No saved Apple session. Run login first."
        case .noTeam: return "No matching Apple Developer team was found."
        case .appIDNotFound(let bundleID):
            return "The Apple Developer team has no App ID for \(bundleID). Run a full install/resign once before using refresh-only renewal."
        case .invalidProfile(let message): return "Apple returned an unusable provisioning profile: \(message)"
        case .keychain(let status): return "Keychain error: \(status)"
        case .twoFactor(let message): return "Two-factor authentication failed: \(message)"
        case .device(let message): return "Device connection failed: \(message)"
        }
    }
}

struct RenewalRequest: Decodable {
    // Login
    var appleID: String?
    var password: String?
    var savePassword: Bool?

    // Shared / session settings
    var teamID: String?
    var keychainService: String?
    var anisetteServer: String?
    var xcodeVersion: String?

    // Refresh target
    var bundleID: String?
    var udid: String?
    var deviceName: String?
    var deviceType: String?

    // Device connection
    var pairingFileContent: String?
    var pairingFilePath: String?
    var mountPath: String?

    // Refresh behavior
    var install: Bool?
}

final class KeychainStore {
    private let service: String

    init(service: String) {
        self.service = service
    }

    func read(_ key: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw RenewalError.keychain(status) }
        return result as? Data
    }

    func write(_ data: Data, for key: String) throws {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            throw RenewalError.keychain(updateStatus)
        }

        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw RenewalError.keychain(addStatus) }
    }

    func write(_ string: String, for key: String) throws {
        try write(Data(string.utf8), for: key)
    }

    func readString(_ key: String) throws -> String? {
        guard let data = try read(key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete(_ key: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw RenewalError.keychain(status)
        }
    }
}
